extends Node3D
## Builds a first-pass city mesh from an Overpass/OSM JSON export.
## Geometry is batched by 160 m sector; individual buildings are not Nodes.
## This importer is intentionally a prototype: collision, terrain and true sector streaming follow later.

@export_file("*.json") var osm_file := "res://data/albayda_wardama.osm.json"
@export var sector_size := 160.0
@export var origin_lat := 32.780
@export var origin_lon := 21.770
@export var default_building_height := 7.0
@export var road_width := 5.0

var _node_positions: Dictionary = {}
var _sector_builders: Dictionary = {}
var _building_material: StandardMaterial3D
var _road_material: StandardMaterial3D

func _ready() -> void:
	_build_materials()
	call_deferred("_import_city")

func _build_materials() -> void:
	_building_material = StandardMaterial3D.new()
	_building_material.albedo_color = Color(0.72, 0.69, 0.62)
	_building_material.roughness = 1.0
	_road_material = StandardMaterial3D.new()
	_road_material.albedo_color = Color(0.16, 0.17, 0.18)
	_road_material.roughness = 1.0

func _import_city() -> void:
	if not FileAccess.file_exists(osm_file):
		push_warning("OSM file not found: " + osm_file)
		return
	var file := FileAccess.open(osm_file, FileAccess.READ)
	if file == null:
		push_error("Could not open OSM data file.")
		return
	var parsed = JSON.parse_string(file.get_as_text())
	file.close()
	if typeof(parsed) != TYPE_DICTIONARY or not parsed.has("elements"):
		push_error("Invalid OSM JSON structure.")
		return

	var elements: Array = parsed["elements"]
	# First pass: coordinate index. Keep only compact Vector3 values.
	var processed := 0
	for element in elements:
		if element.get("type", "") == "node":
			var p := _geo_to_local(float(element.get("lat", origin_lat)), float(element.get("lon", origin_lon)))
			_node_positions[int(element.get("id", 0))] = p
		processed += 1
		if processed % 5000 == 0:
			await get_tree().process_frame

	# Second pass: construct merged building and road surfaces.
	var building_count := 0
	var road_count := 0
	for element in elements:
		if element.get("type", "") != "way":
			continue
		var tags: Dictionary = element.get("tags", {})
		var refs: Array = element.get("nodes", [])
		if tags.has("building"):
			var polygon := _way_points(refs)
			if polygon.size() >= 3:
				_add_building(polygon, tags)
				building_count += 1
		elif tags.has("highway"):
			var points := _way_points(refs)
			if points.size() >= 2:
				_add_road(points, str(tags.get("highway", "residential")))
				road_count += 1
		processed += 1
		if processed % 1500 == 0:
			await get_tree().process_frame

	_finalize_sectors()
	print("OSM import complete. Buildings: ", building_count, " Roads: ", road_count, " Sectors: ", _sector_builders.size())

func _geo_to_local(lat: float, lon: float) -> Vector3:
	var x := (lon - origin_lon) * 111320.0 * cos(deg_to_rad(origin_lat))
	var z := -(lat - origin_lat) * 111320.0
	return Vector3(x, 0.0, z)

func _way_points(refs: Array) -> PackedVector3Array:
	var points := PackedVector3Array()
	for ref in refs:
		var key := int(ref)
		if _node_positions.has(key):
			points.append(_node_positions[key])
	return points

func _sector_id(position: Vector3) -> Vector2i:
	return Vector2i(floori(position.x / sector_size), floori(position.z / sector_size))

func _get_builder(position: Vector3) -> Dictionary:
	var id := _sector_id(position)
	if not _sector_builders.has(id):
		var buildings := SurfaceTool.new()
		buildings.begin(Mesh.PRIMITIVE_TRIANGLES)
		var roads := SurfaceTool.new()
		roads.begin(Mesh.PRIMITIVE_TRIANGLES)
		_sector_builders[id] = {"buildings": buildings, "roads": roads}
	return _sector_builders[id]

func _sector_local(p: Vector3, id: Vector2i) -> Vector3:
	return Vector3(p.x - id.x * sector_size, p.y, p.z - id.y * sector_size)

func _add_building(points: PackedVector3Array, tags: Dictionary) -> void:
	var ring := points
	if ring.size() > 3 and ring[0].distance_squared_to(ring[ring.size() - 1]) < 0.001:
		ring.remove_at(ring.size() - 1)
	if ring.size() < 3:
		return
	var center := Vector3.ZERO
	for p in ring:
		center += p
	center /= float(ring.size())
	var id := _sector_id(center)
	var tool: SurfaceTool = _get_builder(center)["buildings"]
	var height := default_building_height
	if tags.has("height"):
		height = maxf(3.0, str(tags["height"]).replace(" m", "").to_float())
	elif tags.has("building:levels"):
		height = clampf(str(tags["building:levels"]).to_float(), 1.0, 30.0) * 3.0
	var local_points := PackedVector2Array()
	for p in ring:
		local_points.append(Vector2(p.x, p.z))
	var triangles := Geometry2D.triangulate_polygon(local_points)
	if triangles.size() < 3:
		return
	for i in range(0, triangles.size(), 3):
		var a := ring[triangles[i]]
		var b := ring[triangles[i + 1]]
		var c := ring[triangles[i + 2]]
		_add_triangle(tool, _sector_local(Vector3(a.x, height, a.z), id), _sector_local(Vector3(b.x, height, b.z), id), _sector_local(Vector3(c.x, height, c.z), id))
	# Extruded perimeter walls.
	for i in range(ring.size()):
		var a := ring[i]
		var b := ring[(i + 1) % ring.size()]
		var a0 := _sector_local(a, id)
		var b0 := _sector_local(b, id)
		var a1 := a0 + Vector3.UP * height
		var b1 := b0 + Vector3.UP * height
		_add_triangle(tool, a0, b0, b1)
		_add_triangle(tool, a0, b1, a1)

func _add_road(points: PackedVector3Array, kind: String) -> void:
	var width := road_width
	if kind in ["motorway", "trunk", "primary"]:
		width = 8.0
	elif kind in ["secondary", "tertiary"]:
		width = 6.0
	elif kind in ["footway", "path", "cycleway"]:
		width = 1.5
	for i in range(points.size() - 1):
		var a := points[i]
		var b := points[i + 1]
		var direction := Vector2(b.x - a.x, b.z - a.z)
		if direction.length_squared() < 0.01:
			continue
		# Split long OSM ways into sector-local segments.
		var midpoint := (a + b) * 0.5
		var id := _sector_id(midpoint)
		var tool: SurfaceTool = _get_builder(midpoint)["roads"]
		var side := Vector3(-direction.normalized().y, 0.025, direction.normalized().x) * width * 0.5
		var al := _sector_local(a - side, id)
		var ar := _sector_local(a + side, id)
		var bl := _sector_local(b - side, id)
		var br := _sector_local(b + side, id)
		_add_triangle(tool, al, bl, br)
		_add_triangle(tool, al, br, ar)

func _add_triangle(tool: SurfaceTool, a: Vector3, b: Vector3, c: Vector3) -> void:
	tool.add_vertex(a)
	tool.add_vertex(b)
	tool.add_vertex(c)

func _finalize_sectors() -> void:
	for id in _sector_builders.keys():
		var sector := Node3D.new()
		sector.name = "OSM_Sector_%d_%d" % [id.x, id.y]
		sector.position = Vector3(id.x * sector_size, 0.0, id.y * sector_size)
		add_child(sector)
		var builder: Dictionary = _sector_builders[id]
		_add_mesh_instance(sector, builder["buildings"], _building_material, "Buildings")
		_add_mesh_instance(sector, builder["roads"], _road_material, "Roads")

func _add_mesh_instance(parent: Node3D, tool: SurfaceTool, material: Material, mesh_name: String) -> void:
	var mesh := tool.commit()
	if mesh == null or mesh.get_surface_count() == 0:
		return
	mesh.surface_set_material(0, material)
	var instance := MeshInstance3D.new()
	instance.name = mesh_name
	instance.mesh = mesh
	parent.add_child(instance)
