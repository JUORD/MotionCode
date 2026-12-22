@tool
extends EditorScript
## Run from the Godot editor: File > Run.
## Converts data/albayda_wardama.osm.json into merged sector scenes.
## This is an editor-time import step; the large OSM file is never parsed on Android at runtime.

const INPUT_PATH := "res://data/albayda_wardama.osm.json"
const OUTPUT_DIR := "res://world/sectors"
const ORIGIN_LAT := 32.763
const ORIGIN_LON := 21.755
const METERS_PER_DEGREE := 111320.0
const SECTOR_SIZE := 160.0
const DEFAULT_BUILDING_HEIGHT := 6.0
const ROAD_Y := 0.035

var _nodes: Dictionary = {}
var _sectors: Dictionary = {}
var _building_material: StandardMaterial3D
var _road_material: StandardMaterial3D
var _ground_material: StandardMaterial3D
var _processed_buildings := 0
var _processed_roads := 0

func _run() -> void:
    print("Al Bayda 3D: starting OSM import...")
    var file := FileAccess.open(INPUT_PATH, FileAccess.READ)
    if file == null:
        push_error("OSM file not found: " + INPUT_PATH)
        return

    var parsed: Variant = JSON.parse_string(file.get_as_text())
    file.close()
    if typeof(parsed) != TYPE_DICTIONARY or not parsed.has("elements"):
        push_error("Invalid OSM JSON: missing elements array.")
        return

    _building_material = StandardMaterial3D.new()
    _building_material.albedo_color = Color(0.72, 0.69, 0.62)
    _building_material.roughness = 1.0
    _road_material = StandardMaterial3D.new()
    _road_material.albedo_color = Color(0.19, 0.21, 0.23)
    _road_material.roughness = 1.0
    _ground_material = StandardMaterial3D.new()
    _ground_material.albedo_color = Color(0.34, 0.39, 0.31)
    _ground_material.roughness = 1.0

    var elements: Array = parsed["elements"]
    for element in elements:
        if element.get("type", "") == "node":
            _nodes[int(element["id"])] = _geo_to_world(float(element["lat"]), float(element["lon"]))

    print("OSM nodes indexed: ", _nodes.size())
    for element in elements:
        if element.get("type", "") != "way":
            continue
        var tags: Dictionary = element.get("tags", {})
        var ids: Array = element.get("nodes", [])
        if tags.has("building"):
            _add_building(ids, tags)
        if tags.has("highway"):
            _add_road(ids, tags)

    _save_all_sectors()
    print("OSM import complete. Buildings: ", _processed_buildings,
        " Roads: ", _processed_roads, " Sectors: ", _sectors.size())

func _geo_to_world(lat: float, lon: float) -> Vector3:
    var x := (lon - ORIGIN_LON) * METERS_PER_DEGREE * cos(deg_to_rad(ORIGIN_LAT))
    var z := -(lat - ORIGIN_LAT) * METERS_PER_DEGREE
    return Vector3(x, 0.0, z)

func _sector_id(position: Vector3) -> Vector2i:
    return Vector2i(floori(position.x / SECTOR_SIZE), floori(position.z / SECTOR_SIZE))

func _sector_key(id: Vector2i) -> String:
    return str(id.x) + "_" + str(id.y)

func _get_sector(id: Vector2i) -> Dictionary:
    var key := _sector_key(id)
    if not _sectors.has(key):
        var building_tool := SurfaceTool.new()
        building_tool.begin(Mesh.PRIMITIVE_TRIANGLES)
        var road_tool := SurfaceTool.new()
        road_tool.begin(Mesh.PRIMITIVE_TRIANGLES)
        _sectors[key] = {
            "id": id,
            "buildings": building_tool,
            "roads": road_tool,
            "has_buildings": false,
            "has_roads": false
        }
    return _sectors[key]

func _add_building(ids: Array, tags: Dictionary) -> void:
    if ids.size() < 4 or ids.front() != ids.back():
        return
    var points: Array[Vector3] = []
    for node_id in ids:
        if not _nodes.has(int(node_id)):
            return
        points.append(_nodes[int(node_id)])
    if points.size() < 4:
        return
    # Remove OSM's duplicated closing vertex before polygon triangulation.
    if points.front().distance_squared_to(points.back()) < 0.001:
        points.pop_back()
    if points.size() < 3:
        return

    var center := Vector3.ZERO
    for p in points:
        center += p
    center /= float(points.size())
    var sector_id := _sector_id(center)
    var sector := _get_sector(sector_id)
    var local_points := PackedVector2Array()
    var base_points: Array[Vector3] = []
    var origin := Vector3(sector_id.x * SECTOR_SIZE, 0.0, sector_id.y * SECTOR_SIZE)
    for p in points:
        var local := p - origin
        base_points.append(local)
        local_points.append(Vector2(local.x, local.z))

    var height := DEFAULT_BUILDING_HEIGHT
    if tags.has("height"):
        height = maxf(3.0, minf(45.0, String(tags["height"]).replace(" m", "").to_float()))
    elif tags.has("building:levels"):
        height = clampf(String(tags["building:levels"]).to_float() * 3.0, 3.0, 45.0)

    var tool: SurfaceTool = sector["buildings"]
    var top_indices := Geometry2D.triangulate_polygon(local_points)
    for i in range(0, top_indices.size(), 3):
        var a: Vector2 = local_points[top_indices[i]]
        var b: Vector2 = local_points[top_indices[i + 1]]
        var c: Vector2 = local_points[top_indices[i + 2]]
        _add_triangle(tool, Vector3(a.x, height, a.y), Vector3(c.x, height, c.y), Vector3(b.x, height, b.y))

    for i in range(base_points.size() - 1):
        var a3: Vector3 = base_points[i]
        var b3: Vector3 = base_points[i + 1]
        var a_top := a3 + Vector3.UP * height
        var b_top := b3 + Vector3.UP * height
        _add_triangle(tool, a3, b3, b_top)
        _add_triangle(tool, a3, b_top, a_top)

    sector["has_buildings"] = true
    _processed_buildings += 1

func _add_road(ids: Array, tags: Dictionary) -> void:
    if ids.size() < 2:
        return
    var width := 3.2
    var road_type := String(tags.get("highway", ""))
    if road_type in ["motorway", "trunk", "primary"]:
        width = 8.0
    elif road_type in ["secondary", "tertiary"]:
        width = 6.0
    elif road_type in ["service", "track", "path", "footway"]:
        width = 2.0

    for i in range(ids.size() - 1):
        var id_a := int(ids[i])
        var id_b := int(ids[i + 1])
        if not _nodes.has(id_a) or not _nodes.has(id_b):
            continue
        var a: Vector3 = _nodes[id_a]
        var b: Vector3 = _nodes[id_b]
        var direction := Vector2(b.x - a.x, b.z - a.z)
        if direction.length_squared() < 0.01:
            continue
        var side := Vector3(-direction.y, 0.0, direction.x).normalized() * (width * 0.5)
        var midpoint := (a + b) * 0.5
        var sector_id := _sector_id(midpoint)
        var sector := _get_sector(sector_id)
        var origin := Vector3(sector_id.x * SECTOR_SIZE, 0.0, sector_id.y * SECTOR_SIZE)
        var p1 := a + side - origin + Vector3.UP * ROAD_Y
        var p2 := a - side - origin + Vector3.UP * ROAD_Y
        var p3 := b - side - origin + Vector3.UP * ROAD_Y
        var p4 := b + side - origin + Vector3.UP * ROAD_Y
        var tool: SurfaceTool = sector["roads"]
        _add_triangle(tool, p1, p2, p3)
        _add_triangle(tool, p1, p3, p4)
        sector["has_roads"] = true
        _processed_roads += 1

func _add_triangle(tool: SurfaceTool, a: Vector3, b: Vector3, c: Vector3) -> void:
    tool.add_vertex(a)
    tool.add_vertex(b)
    tool.add_vertex(c)

func _save_all_sectors() -> void:
    var absolute_dir := ProjectSettings.globalize_path(OUTPUT_DIR)
    DirAccess.make_dir_recursive_absolute(absolute_dir)
    var saved := 0
    for key in _sectors.keys():
        var data: Dictionary = _sectors[key]
        var sector_root := Node3D.new()
        sector_root.name = "Sector_" + key

        # Temporary walkable floor until real elevation data is integrated.
        var ground_body := StaticBody3D.new()
        ground_body.name = "SectorGround"
        ground_body.position = Vector3(SECTOR_SIZE * 0.5, -0.2, SECTOR_SIZE * 0.5)
        sector_root.add_child(ground_body)
        ground_body.owner = sector_root
        var ground_mesh := PlaneMesh.new()
        ground_mesh.size = Vector2(SECTOR_SIZE, SECTOR_SIZE)
        var ground_instance := MeshInstance3D.new()
        ground_instance.name = "GroundVisual"
        ground_instance.mesh = ground_mesh
        ground_instance.material_override = _ground_material
        ground_body.add_child(ground_instance)
        ground_instance.owner = sector_root
        var ground_shape := CollisionShape3D.new()
        var ground_box := BoxShape3D.new()
        ground_box.size = Vector3(SECTOR_SIZE, 0.4, SECTOR_SIZE)
        ground_shape.shape = ground_box
        ground_body.add_child(ground_shape)
        ground_shape.owner = sector_root

        if data["has_buildings"]:
            data["buildings"].generate_normals()
            var building_mesh: ArrayMesh = data["buildings"].commit()
            if building_mesh != null and building_mesh.get_surface_count() > 0:
                var building_instance := MeshInstance3D.new()
                building_instance.name = "MergedBuildings"
                building_instance.mesh = building_mesh
                building_instance.material_override = _building_material
                sector_root.add_child(building_instance)
                building_instance.owner = sector_root

        if data["has_roads"]:
            data["roads"].generate_normals()
            var road_mesh: ArrayMesh = data["roads"].commit()
            if road_mesh != null and road_mesh.get_surface_count() > 0:
                var road_instance := MeshInstance3D.new()
                road_instance.name = "MergedRoads"
                road_instance.mesh = road_mesh
                road_instance.material_override = _road_material
                sector_root.add_child(road_instance)
                road_instance.owner = sector_root

        var packed := PackedScene.new()
        var pack_result := packed.pack(sector_root)
        if pack_result == OK:
            var save_path := OUTPUT_DIR + "/" + key + ".tscn"
            var save_result := ResourceSaver.save(packed, save_path)
            if save_result == OK:
                saved += 1
            else:
                push_warning("Could not save sector: " + save_path)
        else:
            push_warning("Could not pack sector: " + key)
        sector_root.free()
    print("Saved sector scenes: ", saved)
