@tool
extends EditorScript
## Run this script from Godot's Script Editor using Run.
## Creates merged, material-separated city sector scenes from OSM JSON.

const INPUT_PATH := "res://data/albayda_wardama.osm.json"
const OUTPUT_DIR := "res://world/sectors"
## Place the player near central Al Bayda at world coordinate (0, 0, 0).
const ORIGIN_LAT := 32.76272
const ORIGIN_LON := 21.75506
const METERS_PER_DEG_LAT := 111320.0
const METERS_PER_DEG_LON := 93600.0
const SECTOR_SIZE := 160.0

var node_positions: Dictionary = {}
var sectors: Dictionary = {}
var building_material: StandardMaterial3D
var road_material: StandardMaterial3D
var place_records: Array[Dictionary] = []

func _run() -> void:
	print("Al Bayda importer: reading OSM data...")
	if not FileAccess.file_exists(INPUT_PATH):
		push_error("Missing " + INPUT_PATH)
		return
	var file := FileAccess.open(INPUT_PATH, FileAccess.READ)
	if file == null:
		push_error("Cannot open OSM JSON file.")
		return
	var parsed = JSON.parse_string(file.get_as_text())
	file.close()
	if typeof(parsed) != TYPE_DICTIONARY or not parsed.has("elements"):
		push_error("Invalid OSM JSON structure.")
		return

	building_material = StandardMaterial3D.new()
	building_material.albedo_color = Color(0.76, 0.73, 0.67)
	building_material.roughness = 1.0
	road_material = StandardMaterial3D.new()
	road_material.albedo_color = Color(0.22, 0.23, 0.25)
	road_material.roughness = 1.0

	var elements: Array = parsed["elements"]
	for element in elements:
		if element.get("type", "") != "node":
			continue
		var id := int(element.get("id", 0))
		var node_world := _geo_to_world(float(element["lat"]), float(element["lon"]))
		node_positions[id] = node_world
		var tags: Dictionary = element.get("tags", {})
		if _is_place(tags):
			var record := _make_place(id, tags, node_world)
			place_records.append(record)
			var sector_id := _sector_id(node_world)
			_get_sector(sector_id)["metadata"].append(record)

	print("Indexed ", node_positions.size(), " OSM nodes. Building merged geometry...")
	var processed := 0
	for element in elements:
		if element.get("type", "") == "way":
			_process_way(element)
		processed += 1
		if processed % 20000 == 0:
			print("Processed ", processed, " / ", elements.size())

	_write_sectors()
	print("Import complete. Sectors created: ", sectors.size(), " | Places: ", place_records.size())

func _geo_to_world(lat: float, lon: float) -> Vector3:
	return Vector3((lon - ORIGIN_LON) * METERS_PER_DEG_LON, 0.0, (ORIGIN_LAT - lat) * METERS_PER_DEG_LAT)

func _sector_id(point: Vector3) -> Vector2i:
	return Vector2i(floori(point.x / SECTOR_SIZE), floori(point.z / SECTOR_SIZE))

func _get_sector(id: Vector2i) -> Dictionary:
	if not sectors.has(id):
		var buildings := SurfaceTool.new()
		buildings.begin(Mesh.PRIMITIVE_TRIANGLES)
		var roads := SurfaceTool.new()
		roads.begin(Mesh.PRIMITIVE_TRIANGLES)
		sectors[id] = {
			"buildings": buildings,
			"roads": roads,
			"has_buildings": false,
			"has_roads": false,
			"metadata": []
		}
	return sectors[id]

func _is_place(tags: Dictionary) -> bool:
	return tags.has("name") or tags.has("amenity") or tags.has("shop") or tags.has("tourism") or tags.has("leisure")

func _make_place(osm_id: int, tags: Dictionary, point: Vector3) -> Dictionary:
	return {
		"osm_id": osm_id,
		"name": str(tags.get("name:ar", tags.get("name", ""))),
		"type": str(tags.get("amenity", tags.get("shop", tags.get("tourism", tags.get("leisure", "place"))))),
		"position": [point.x, point.z]
	}

func _process_way(way: Dictionary) -> void:
	var tags: Dictionary = way.get("tags", {})
	var refs: Array = way.get("nodes", [])
	if refs.size() < 2:
		return
	var points: Array[Vector3] = []
	var sum := Vector3.ZERO
	for ref in refs:
		var ref_id := int(ref)
		if not node_positions.has(ref_id):
			return
		var point: Vector3 = node_positions[ref_id]
		points.append(point)
		sum += point
	var center := sum / float(points.size())
	var is_building := tags.has("building") and str(tags.get("building")) != "no"
	var is_road := tags.has("highway")
	if is_building and points.size() >= 4:
		var sector_id := _sector_id(center)
		var sector := _get_sector(sector_id)
		var origin := Vector3(sector_id.x * SECTOR_SIZE, 0.0, sector_id.y * SECTOR_SIZE)
		var local_points: Array[Vector3] = []
		for point in points:
			local_points.append(point - origin)
		_add_building(sector["buildings"], local_points, tags)
		sector["has_buildings"] = true
	if is_road:
		var road_type := str(tags.get("highway", "road"))
		for i in range(points.size() - 1):
			var a: Vector3 = points[i]
			var b: Vector3 = points[i + 1]
			if a.distance_squared_to(b) < 0.25:
				continue
			var midpoint := (a + b) * 0.5
			var sector_id := _sector_id(midpoint)
			var sector := _get_sector(sector_id)
			var origin := Vector3(sector_id.x * SECTOR_SIZE, 0.0, sector_id.y * SECTOR_SIZE)
			_add_road(sector["roads"], [a - origin, b - origin], road_type)
			sector["has_roads"] = true
	if _is_place(tags):
		var record := _make_place(int(way.get("id", 0)), tags, center)
		place_records.append(record)
		_get_sector(_sector_id(center))["metadata"].append(record)

func _add_building(surface: SurfaceTool, points: Array[Vector3], tags: Dictionary) -> void:
	if points.size() < 4 or points[0].distance_to(points[points.size() - 1]) > 0.5:
		return
	var polygon := PackedVector2Array()
	for i in range(points.size() - 1):
		polygon.append(Vector2(points[i].x, points[i].z))
	var triangles := Geometry2D.triangulate_polygon(polygon)
	if triangles.is_empty():
		return
	var levels := int(str(tags.get("building:levels", "2")))
	var height := float(tags.get("height", maxf(3.0, float(levels) * 3.0)))
	height = clampf(height, 3.0, 60.0)
	var roof_color := Color(0.72, 0.69, 0.63)
	var wall_color := Color(0.78, 0.75, 0.69)
	for i in range(0, triangles.size(), 3):
		var a: Vector3 = points[triangles[i]] + Vector3.UP * height
		var b: Vector3 = points[triangles[i + 1]] + Vector3.UP * height
		var c: Vector3 = points[triangles[i + 2]] + Vector3.UP * height
		_add_triangle(surface, a, b, c, roof_color)
	for i in range(points.size() - 1):
		var a: Vector3 = points[i]
		var b: Vector3 = points[i + 1]
		_add_triangle(surface, a, b, b + Vector3.UP * height, wall_color)
		_add_triangle(surface, a, b + Vector3.UP * height, a + Vector3.UP * height, wall_color)

func _add_road(surface: SurfaceTool, points: Array[Vector3], road_type: String) -> void:
	var width := 4.0
	if road_type in ["motorway", "trunk", "primary"]:
		width = 8.0
	elif road_type in ["secondary", "tertiary"]:
		width = 6.0
	elif road_type in ["footway", "path", "pedestrian", "cycleway", "steps"]:
		width = 1.5
	var a := points[0]
	var b := points[1]
	var direction := Vector2(b.x - a.x, b.z - a.z)
	if direction.length_squared() < 0.01:
		return
	var side := Vector3(-direction.normalized().y, 0.0, direction.normalized().x) * width * 0.5
	_add_triangle(surface, a - side + Vector3.UP * 0.04, b - side + Vector3.UP * 0.04, b + side + Vector3.UP * 0.04, Color.WHITE)
	_add_triangle(surface, a - side + Vector3.UP * 0.04, b + side + Vector3.UP * 0.04, a + side + Vector3.UP * 0.04, Color.WHITE)

func _add_triangle(surface: SurfaceTool, a: Vector3, b: Vector3, c: Vector3, color: Color) -> void:
	surface.set_color(color)
	surface.add_vertex(a)
	surface.set_color(color)
	surface.add_vertex(b)
	surface.set_color(color)
	surface.add_vertex(c)

func _write_sectors() -> void:
	DirAccess.make_dir_recursive_absolute(ProjectSettings.globalize_path(OUTPUT_DIR))
	for sector_id in sectors:
		var data: Dictionary = sectors[sector_id]
		var root := Node3D.new()
		root.name = "Sector_%d_%d" % [sector_id.x, sector_id.y]
		if data["has_buildings"]:
			_add_mesh_instance(root, data["buildings"], building_material, "MergedBuildings")
		if data["has_roads"]:
			_add_mesh_instance(root, data["roads"], road_material, "MergedRoads")
		var packed := PackedScene.new()
		var pack_result := packed.pack(root)
		root.free()
		if pack_result != OK:
			push_error("Could not pack sector " + str(sector_id))
			continue
		var path := OUTPUT_DIR.path_join("%d_%d.tscn" % [sector_id.x, sector_id.y])
		var save_result := ResourceSaver.save(packed, path)
		if save_result != OK:
			push_error("Could not save " + path)
		_write_metadata_file(sector_id, data["metadata"])
	var places_file := FileAccess.open("res://world/city_places.json", FileAccess.WRITE)
	if places_file:
		places_file.store_string(JSON.stringify({
			"source": "© OpenStreetMap contributors",
			"origin": {"lat": ORIGIN_LAT, "lon": ORIGIN_LON},
			"places": place_records
		}))
		places_file.close()

func _add_mesh_instance(root: Node3D, surface: SurfaceTool, material: Material, node_name: String) -> void:
	surface.generate_normals()
	var mesh := surface.commit()
	if mesh == null or mesh.get_surface_count() == 0:
		return
	mesh.surface_set_material(0, material)
	var instance := MeshInstance3D.new()
	instance.name = node_name
	instance.mesh = mesh
	root.add_child(instance)
	instance.owner = root

func _write_metadata_file(sector_id: Vector2i, metadata: Array) -> void:
	var meta_path := OUTPUT_DIR.path_join("%d_%d.json" % [sector_id.x, sector_id.y])
	var meta_file := FileAccess.open(meta_path, FileAccess.WRITE)
	if meta_file:
		meta_file.store_string(JSON.stringify(metadata))
		meta_file.close()
