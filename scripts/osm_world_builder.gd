extends Node3D
## Builds nearby city sectors from an OSM JSON export.
## Geometry is merged into one building mesh and one road mesh per sector.

@export_file("*.json") var osm_file := "res://data/albayda_wardama.osm.json"
@export var sector_size_m := 400.0
@export_range(1, 4, 1) var load_radius := 1
@export_range(1, 6, 1) var unload_margin := 1
@export var update_interval := 1.0
@export var building_default_height := 7.0
@export var road_default_width := 5.0

const ORIGIN_LAT := 32.780
const ORIGIN_LON := 21.770
const METERS_PER_DEGREE := 111320.0

var _nodes: Dictionary = {}
var _sectors: Dictionary = {}
var _loaded: Dictionary = {}
var _player: Node3D
var _elapsed := 0.0
var _ready_to_stream := false
var _building_material: StandardMaterial3D
var _road_material: StandardMaterial3D

func _ready() -> void:
	_player = get_parent().get_node_or_null("Player") as Node3D
	_building_material = StandardMaterial3D.new()
	_building_material.albedo_color = Color(0.72, 0.70, 0.65)
	_building_material.roughness = 1.0
	_road_material = StandardMaterial3D.new()
	_road_material.albedo_color = Color(0.19, 0.20, 0.21)
	_road_material.roughness = 1.0
	call_deferred("_load_osm_data")

func _process(delta: float) -> void:
	if not _ready_to_stream or _player == null:
		return
	_elapsed += delta
	if _elapsed < update_interval:
		return
	_elapsed = 0.0
	_update_loaded_sectors()

func _load_osm_data() -> void:
	if not FileAccess.file_exists(osm_file):
		push_warning("OSM file not found: " + osm_file)
		return
	var file := FileAccess.open(osm_file, FileAccess.READ)
	if file == null:
		push_error("Could not open OSM data file.")
		return
	var raw := file.get_as_text()
	file.close()
	var parsed: Variant = JSON.parse_string(raw)
	raw = ""
	if not parsed is Dictionary or not parsed.has("elements"):
		push_error("Invalid OSM JSON: expected an elements array.")
		return

	var elements: Array = parsed["elements"]
	for element in elements:
		if element is Dictionary and element.get("type", "") == "node":
			var node_id := int(element.get("id", 0))
			var position := _geo_to_local(float(element.get("lat", 0.0)), float(element.get("lon", 0.0)))
			_nodes[node_id] = position

	for element in elements:
		if not element is Dictionary or element.get("type", "") != "way":
			continue
		var tags: Dictionary = element.get("tags", {})
		var is_building := tags.has("building") and str(tags["building"]) != "no"
		var is_road := tags.has("highway")
		if not is_building and not is_road:
			continue
		var refs: Array = element.get("nodes", [])
		if refs.size() < 2:
			continue
		var points := PackedVector3Array()
		for ref_id in refs:
			if _nodes.has(int(ref_id)):
				var p: Vector2 = _nodes[int(ref_id)]
				points.append(Vector3(p.x, 0.0, p.y))
		if points.size() < 2:
			continue
		var center := Vector2.ZERO
		for point in points:
			center += Vector2(point.x, point.z)
		center /= float(points.size())
		var sector_id := Vector2i(floori(center.x / sector_size_m), floori(center.y / sector_size_m))
		if not _sectors.has(sector_id):
			_sectors[sector_id] = {"buildings": [], "roads": []}
		var item := {"points": points, "tags": tags}
		if is_building and points.size() >= 4 and points[0].distance_squared_to(points[points.size() - 1]) < 0.01:
			_sectors[sector_id]["buildings"].append(item)
		elif is_road:
			_sectors[sector_id]["roads"].append(item)

	_nodes.clear()
	_nodes = {}
	_ready_to_stream = true
	_update_loaded_sectors()
	print("OSM ready. Sectors indexed: ", _sectors.size())

func _geo_to_local(latitude: float, longitude: float) -> Vector2:
	var x := (longitude - ORIGIN_LON) * METERS_PER_DEGREE * cos(deg_to_rad(ORIGIN_LAT))
	var z := -(latitude - ORIGIN_LAT) * METERS_PER_DEGREE
	return Vector2(x, z)

func _update_loaded_sectors() -> void:
	var center := Vector2i(floori(_player.global_position.x / sector_size_m), floori(_player.global_position.z / sector_size_m))
	for x in range(center.x - load_radius, center.x + load_radius + 1):
		for z in range(center.y - load_radius, center.y + load_radius + 1):
			var id := Vector2i(x, z)
			if _sectors.has(id) and not _loaded.has(id):
				_build_sector(id)
	var to_remove: Array[Vector2i] = []
	for id in _loaded.keys():
		var distance := maxi(absi(id.x - center.x), absi(id.y - center.y))
		if distance > load_radius + unload_margin:
			to_remove.append(id)
	for id in to_remove:
		var sector: Node = _loaded[id]
		if is_instance_valid(sector):
			sector.queue_free()
		_loaded.erase(id)

func _build_sector(id: Vector2i) -> void:
	var data: Dictionary = _sectors[id]
	var root := Node3D.new()
	root.name = "OSM_Sector_%d_%d" % [id.x, id.y]
	root.position = Vector3(id.x * sector_size_m, 0.0, id.y * sector_size_m)
	add_child(root)

	var buildings := SurfaceTool.new()
	buildings.begin(Mesh.PRIMITIVE_TRIANGLES)
	var roads := SurfaceTool.new()
	roads.begin(Mesh.PRIMITIVE_TRIANGLES)
	var building_count := 0
	var road_count := 0

	for item in data["buildings"]:
		_add_building(buildings, item)
		building_count += 1
	for item in data["roads"]:
		_add_road(roads, item)
		road_count += 1

	if building_count > 0:
		var mesh := buildings.commit()
		if mesh != null:
			var instance := MeshInstance3D.new()
			instance.name = "MergedBuildings"
			instance.mesh = mesh
			instance.material_override = _building_material
			root.add_child(instance)
	if road_count > 0:
		var mesh := roads.commit()
		if mesh != null:
			var instance := MeshInstance3D.new()
			instance.name = "MergedRoads"
			instance.mesh = mesh
			instance.material_override = _road_material
			root.add_child(instance)
	_loaded[id] = root

func _add_building(tool: SurfaceTool, item: Dictionary) -> void:
	var points: PackedVector3Array = item["points"]
	var tags: Dictionary = item["tags"]
	var count := points.size() - 1
	if count < 3:
		return
	var height := building_default_height
	if tags.has("height"):
		height = maxf(2.5, _numeric_prefix(str(tags["height"]), building_default_height))
	elif tags.has("building:levels"):
		height = clampf(_numeric_prefix(str(tags["building:levels"]), 2.0) * 3.0, 3.0, 60.0)
	var polygon := PackedVector2Array()
	for i in range(count):
		polygon.append(Vector2(points[i].x, points[i].z))
	var triangles := Geometry2D.triangulate_polygon(polygon)
	if triangles.is_empty():
		return
	for i in range(count):
		var a := points[i]
		var b := points[(i + 1) % count]
		var a0 := Vector3(a.x, 0.0, a.z)
		var b0 := Vector3(b.x, 0.0, b.z)
		var a1 := Vector3(a.x, height, a.z)
		var b1 := Vector3(b.x, height, b.z)
		_add_triangle(tool, a0, b0, b1)
		_add_triangle(tool, a0, b1, a1)
	for i in range(0, triangles.size(), 3):
		var a: Vector2 = polygon[triangles[i]]
		var b: Vector2 = polygon[triangles[i + 1]]
		var c: Vector2 = polygon[triangles[i + 2]]
		_add_triangle(tool, Vector3(a.x, height, a.y), Vector3(b.x, height, b.y), Vector3(c.x, height, c.y))

func _add_road(tool: SurfaceTool, item: Dictionary) -> void:
	var points: PackedVector3Array = item["points"]
	var tags: Dictionary = item["tags"]
	var width := road_default_width
	var kind := str(tags.get("highway", ""))
	if kind in ["motorway", "trunk", "primary"]:
		width = 10.0
	elif kind in ["secondary", "tertiary"]:
		width = 7.0
	elif kind in ["residential", "unclassified", "living_street"]:
		width = 5.5
	elif kind in ["service", "footway", "path", "track"]:
		width = 2.0
	for i in range(points.size() - 1):
		var a := points[i]
		var b := points[i + 1]
		var direction := Vector2(b.x - a.x, b.z - a.z)
		if direction.length_squared() < 0.01:
			continue
		direction = direction.normalized()
		var side := Vector2(-direction.y, direction.x) * width * 0.5
		var a_left := Vector3(a.x + side.x, 0.035, a.z + side.y)
		var a_right := Vector3(a.x - side.x, 0.035, a.z - side.y)
		var b_left := Vector3(b.x + side.x, 0.035, b.z + side.y)
		var b_right := Vector3(b.x - side.x, 0.035, b.z - side.y)
		_add_triangle(tool, a_left, a_right, b_right)
		_add_triangle(tool, a_left, b_right, b_left)

func _add_triangle(tool: SurfaceTool, a: Vector3, b: Vector3, c: Vector3) -> void:
	var normal := (b - a).cross(c - a).normalized()
	if normal.length_squared() < 0.5:
		return
	tool.set_normal(normal)
	tool.add_vertex(a)
	tool.set_normal(normal)
	tool.add_vertex(b)
	tool.set_normal(normal)
	tool.add_vertex(c)

func _numeric_prefix(value: String, fallback: float) -> float:
	var cleaned := ""
	for character in value:
		if character.is_valid_float() or character == "." or character == "-":
			cleaned += character
		elif not cleaned.is_empty():
			break
	var parsed := cleaned.to_float()
	return parsed if not cleaned.is_empty() else fallback
