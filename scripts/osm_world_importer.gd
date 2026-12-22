extends Node3D
## Loads OSM once, indexes compact features by sector, and builds only nearby sectors.
## Buildings are merged per sector; roads are split into short segments per sector.

@export_file("*.json") var osm_file := "res://data/albayda_wardama.osm.json"
@export var sector_size := 160.0
@export var origin_lat := 32.76272
@export var origin_lon := 21.75506
@export var default_building_height := 7.0
@export var road_width := 5.0
@export_range(1, 5, 1) var load_radius := 1
@export_range(1, 5, 1) var unload_margin := 1
@export var enable_building_collision := false

var _player: Node3D
var _node_positions: Dictionary = {}
var _features_by_sector: Dictionary = {}
var _loaded_sectors: Dictionary = {}
var _building_material: StandardMaterial3D
var _road_material: StandardMaterial3D
var _import_finished := false
var _update_clock := 0.0
var _status_label: Label

func _ready() -> void:
	_create_status_ui()
	_player = get_node_or_null("../Player") as Node3D
	_build_materials()
	call_deferred("_import_city")

func _process(delta: float) -> void:
	if not _import_finished or _player == null:
		return
	_update_clock += delta
	if _update_clock < 0.4:
		return
	_update_clock = 0.0
	_update_sector_streaming()

func _create_status_ui() -> void:
	var layer := CanvasLayer.new()
	layer.name = "ImportStatusLayer"
	add_child(layer)
	_status_label = Label.new()
	_status_label.name = "ImportStatus"
	_status_label.position = Vector2(22, 22)
	_status_label.add_theme_font_size_override("font_size", 20)
	_status_label.add_theme_color_override("font_color", Color(1, 1, 1))
	_status_label.add_theme_color_override("font_shadow_color", Color(0, 0, 0, 0.9))
	_status_label.add_theme_constant_override("shadow_offset_x", 2)
	_status_label.add_theme_constant_override("shadow_offset_y", 2)
	_status_label.text = "تهيئة عالم البيضاء..."
	layer.add_child(_status_label)

func _set_status(message: String) -> void:
	if is_instance_valid(_status_label):
		_status_label.text = message

func _build_materials() -> void:
	_building_material = StandardMaterial3D.new()
	_building_material.albedo_color = Color(0.72, 0.69, 0.62)
	_building_material.roughness = 1.0
	_building_material.cull_mode = BaseMaterial3D.CULL_DISABLED
	_road_material = StandardMaterial3D.new()
	_road_material.albedo_color = Color(0.16, 0.17, 0.18)
	_road_material.roughness = 1.0

func _import_city() -> void:
	_set_status("جاري فتح بيانات المدينة...")
	if not FileAccess.file_exists(osm_file):
		_set_status("لم يتم العثور على ملف بيانات المدينة.")
		push_warning("OSM file not found: " + osm_file)
		return
	var file := FileAccess.open(osm_file, FileAccess.READ)
	if file == null:
		push_error("Could not open OSM data file.")
		return

	_set_status("جاري قراءة ملف OSM (قد يستغرق ذلك بعض الوقت)...")
	var parsed: Variant = JSON.parse_string(file.get_as_text())
	file.close()
	if typeof(parsed) != TYPE_DICTIONARY or not parsed.has("elements"):
		_set_status("ملف OSM غير صالح أو ناقص.")
		push_error("Invalid OSM JSON structure.")
		return

	var elements: Array = parsed["elements"]
	var node_count := 0
	for element in elements:
		if element.get("type", "") != "node":
			continue
		var node_id := int(element.get("id", 0))
		var node_position := _geo_to_local(
			float(element.get("lat", origin_lat)),
			float(element.get("lon", origin_lon))
		)
		_node_positions[node_id] = node_position
		var node_tags: Dictionary = element.get("tags", {})
		if _is_named_place(node_tags):
			_add_feature(_sector_id(node_position), {
				"kind": "poi",
				"point": node_position,
				"tags": node_tags.duplicate()
			})
		node_count += 1
		if node_count % 12000 == 0:
			_set_status("فهرسة الإحداثيات: %d عقدة..." % node_count)
			await get_tree().process_frame

	var building_count := 0
	var road_segment_count := 0
	var processed_ways := 0
	for element in elements:
		if element.get("type", "") != "way":
			continue
		processed_ways += 1
		var tags: Dictionary = element.get("tags", {})
		var refs: Array = element.get("nodes", [])
		if tags.has("building"):
			var polygon := _way_points(refs)
			if polygon.size() >= 4:
				var building_center := _average(polygon)
				_add_feature(_sector_id(building_center), {
					"kind": "building",
					"points": polygon,
					"tags": tags.duplicate()
				})
				if _is_named_place(tags):
					_add_feature(_sector_id(building_center), {
						"kind": "poi",
						"point": building_center,
						"tags": tags.duplicate()
					})
				building_count += 1
		elif tags.has("highway"):
			var points := _way_points(refs)
			for i in range(points.size() - 1):
				var a: Vector3 = points[i]
				var b: Vector3 = points[i + 1]
				if a.distance_squared_to(b) < 0.25:
					continue
				var midpoint := (a + b) * 0.5
				_add_feature(_sector_id(midpoint), {
					"kind": "road",
					"points": PackedVector3Array([a, b]),
					"road_type": str(tags.get("highway", "residential"))
				})
				road_segment_count += 1
		elif _is_named_place(tags):
			var place_points := _way_points(refs)
			if not place_points.is_empty():
				var place_center := _average(place_points)
				_add_feature(_sector_id(place_center), {
					"kind": "poi",
					"point": place_center,
					"tags": tags.duplicate()
				})
		if processed_ways % 1500 == 0:
			_set_status("تحليل الطرق والمباني: %d من المسارات..." % processed_ways)
			await get_tree().process_frame

	_node_positions.clear()
	parsed = null
	elements.clear()
	_import_finished = true
	var summary := "اكتمل فهرس المدينة\nالعقد: %d | المباني: %d\nمقاطع الطرق: %d | القطاعات: %d" % [node_count, building_count, road_segment_count, _features_by_sector.size()]
	_set_status(summary)
	print(summary)
	_update_sector_streaming()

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

func _average(points: PackedVector3Array) -> Vector3:
	var center := Vector3.ZERO
	for point in points:
		center += point
	return center / float(maxi(points.size(), 1))

func _sector_id(position: Vector3) -> Vector2i:
	return Vector2i(floori(position.x / sector_size), floori(position.z / sector_size))

func _add_feature(id: Vector2i, feature: Dictionary) -> void:
	if not _features_by_sector.has(id):
		_features_by_sector[id] = []
	var bucket: Array = _features_by_sector[id]
	bucket.append(feature)

func _update_sector_streaming() -> void:
	var center := _sector_id(_player.global_position)
	for x in range(center.x - load_radius, center.x + load_radius + 1):
		for z in range(center.y - load_radius, center.y + load_radius + 1):
			var id := Vector2i(x, z)
			if _features_by_sector.has(id) and not _loaded_sectors.has(id):
				_build_sector(id)

	var to_remove: Array[Vector2i] = []
	for key in _loaded_sectors.keys():
		var id: Vector2i = key
		var distance := maxi(absi(id.x - center.x), absi(id.y - center.y))
		if distance > load_radius + unload_margin:
			to_remove.append(id)
	for id in to_remove:
		var sector: Node3D = _loaded_sectors[id]
		if is_instance_valid(sector):
			sector.queue_free()
		_loaded_sectors.erase(id)

func _build_sector(id: Vector2i) -> void:
	var building_tool := SurfaceTool.new()
	building_tool.begin(Mesh.PRIMITIVE_TRIANGLES)
	var road_tool := SurfaceTool.new()
	road_tool.begin(Mesh.PRIMITIVE_TRIANGLES)

	var features: Array = _features_by_sector[id]
	var has_buildings := false
	var has_roads := false
	var poi_features: Array = []
	for feature in features:
		if feature["kind"] == "building":
			has_buildings = _add_building(building_tool, feature["points"], feature["tags"], id) or has_buildings
		elif feature["kind"] == "road":
			has_roads = _add_road(road_tool, feature["points"], str(feature["road_type"]), id) or has_roads
		else:
			poi_features.append(feature)

	var sector := Node3D.new()
	sector.name = "OSM_Sector_%d_%d" % [id.x, id.y]
	sector.position = Vector3(id.x * sector_size, 0.0, id.y * sector_size)
	add_child(sector)
	if has_buildings:
		var merged_building_mesh := _add_mesh_instance(sector, building_tool, _building_material, "Buildings")
		if enable_building_collision and merged_building_mesh != null:
			var building_body := StaticBody3D.new()
			building_body.name = "MergedBuildingCollision"
			var building_collision := CollisionShape3D.new()
			building_collision.shape = merged_building_mesh.create_trimesh_shape()
			building_body.add_child(building_collision)
			sector.add_child(building_body)
	if has_roads:
		_add_mesh_instance(sector, road_tool, _road_material, "Roads")
	for poi in poi_features:
		_add_poi_label(sector, poi, id)
	_loaded_sectors[id] = sector

func _sector_local(point: Vector3, id: Vector2i) -> Vector3:
	return Vector3(point.x - id.x * sector_size, point.y, point.z - id.y * sector_size)

func _add_building(tool: SurfaceTool, source_points: PackedVector3Array, tags: Dictionary, id: Vector2i) -> bool:
	var points := source_points
	if points.size() > 3 and points[0].distance_squared_to(points[points.size() - 1]) < 0.01:
		points.remove_at(points.size() - 1)
	if points.size() < 3:
		return false

	var height := default_building_height
	if tags.has("height"):
		height = maxf(3.0, str(tags["height"]).replace(" m", "").to_float())
	elif tags.has("building:levels"):
		height = clampf(str(tags["building:levels"]).to_float(), 1.0, 30.0) * 3.0

	var polygon := PackedVector2Array()
	for point in points:
		polygon.append(Vector2(point.x, point.z))
	var triangles := Geometry2D.triangulate_polygon(polygon)
	if triangles.size() < 3:
		return false

	for i in range(0, triangles.size(), 3):
		var a: Vector3 = points[triangles[i]]
		var b: Vector3 = points[triangles[i + 1]]
		var c: Vector3 = points[triangles[i + 2]]
		_add_triangle(tool,
			_sector_local(Vector3(a.x, height, a.z), id),
			_sector_local(Vector3(b.x, height, b.z), id),
			_sector_local(Vector3(c.x, height, c.z), id))

	for i in range(points.size()):
		var a: Vector3 = points[i]
		var b: Vector3 = points[(i + 1) % points.size()]
		var a0 := _sector_local(a, id)
		var b0 := _sector_local(b, id)
		var a1 := a0 + Vector3.UP * height
		var b1 := b0 + Vector3.UP * height
		_add_triangle(tool, a0, b0, b1)
		_add_triangle(tool, a0, b1, a1)
	return true

func _add_road(tool: SurfaceTool, points: PackedVector3Array, kind: String, id: Vector2i) -> bool:
	if points.size() < 2:
		return false
	var width := road_width
	if kind in ["motorway", "trunk", "primary"]:
		width = 8.0
	elif kind in ["secondary", "tertiary"]:
		width = 6.0
	elif kind in ["footway", "path", "cycleway"]:
		width = 1.5

	var a: Vector3 = points[0]
	var b: Vector3 = points[1]
	var direction := Vector2(b.x - a.x, b.z - a.z)
	if direction.length_squared() < 0.01:
		return false
	var side := Vector3(-direction.normalized().y, 0.025, direction.normalized().x) * width * 0.5
	var al := _sector_local(a - side, id)
	var ar := _sector_local(a + side, id)
	var bl := _sector_local(b - side, id)
	var br := _sector_local(b + side, id)
	# Winding is reversed so road faces point upward (+Y).
	_add_triangle(tool, al, br, bl)
	_add_triangle(tool, al, ar, br)
	return true


func _is_named_place(tags: Dictionary) -> bool:
	if not (tags.has("name") or tags.has("name:ar")):
		return false
	return tags.has("amenity") or tags.has("shop") or tags.has("tourism") \
		or tags.has("leisure") or tags.has("historic") or tags.has("office") \
		or tags.has("building") or tags.has("place")

func _add_poi_label(parent: Node3D, feature: Dictionary, id: Vector2i) -> void:
	var tags: Dictionary = feature.get("tags", {})
	var label_text := str(tags.get("name:ar", tags.get("name", tags.get("name:en", ""))))
	if label_text.is_empty():
		return
	var label := Label3D.new()
	label.name = "PlaceLabel"
	label.text = label_text
	label.font_size = 32
	label.pixel_size = 0.01
	label.billboard = BaseMaterial3D.BILLBOARD_ENABLED
	label.no_depth_test = true
	label.outline_size = 6
	label.position = _sector_local(feature["point"], id) + Vector3.UP * 3.0
	label.visibility_range_end = 70.0
	label.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_SELF
	parent.add_child(label)

func _add_triangle(tool: SurfaceTool, a: Vector3, b: Vector3, c: Vector3) -> void:
	tool.add_vertex(a)
	tool.add_vertex(b)
	tool.add_vertex(c)

func _add_mesh_instance(parent: Node3D, tool: SurfaceTool, material: Material, mesh_name: String) -> ArrayMesh:
	tool.generate_normals()
	var mesh := tool.commit() as ArrayMesh
	if mesh == null or mesh.get_surface_count() == 0:
		return null
	mesh.surface_set_material(0, material)
	var instance := MeshInstance3D.new()
	instance.name = mesh_name
	instance.mesh = mesh
	parent.add_child(instance)
	return mesh
