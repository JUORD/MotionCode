extends Node3D
## Sector streaming foundation.
## Real city sectors will be generated from map data in a later stage.
## Each sector scene should contain merged, material-batched geometry.

@export var sector_size_m: float = 160.0
@export_range(1, 5, 1) var load_radius_in_sectors: int = 1
@export_range(1, 8, 1) var unload_margin: int = 2

@onready var player: Node3D = get_node_or_null("Player")

var loaded_sectors: Dictionary = {}
var update_timer: float = 0.0
const UPDATE_INTERVAL: float = 0.5

func _process(delta: float) -> void:
    update_timer += delta
    if update_timer < UPDATE_INTERVAL:
        return
    update_timer = 0.0
    _update_sector_streaming()

func _update_sector_streaming() -> void:
    if player == null:
        return

    var center := _world_to_sector(player.global_position)

    for x in range(center.x - load_radius_in_sectors, center.x + load_radius_in_sectors + 1):
        for z in range(center.y - load_radius_in_sectors, center.y + load_radius_in_sectors + 1):
            var sector_id := Vector2i(x, z)
            if not loaded_sectors.has(sector_id):
                _load_sector(sector_id)

    var remove_list: Array[Vector2i] = []
    for sector_id in loaded_sectors.keys():
        var distance := maxi(absi(sector_id.x - center.x), absi(sector_id.y - center.y))
        if distance > load_radius_in_sectors + unload_margin:
            remove_list.append(sector_id)

    for sector_id in remove_list:
        _unload_sector(sector_id)

func _world_to_sector(world_position: Vector3) -> Vector2i:
    return Vector2i(
        floori(world_position.x / sector_size_m),
        floori(world_position.z / sector_size_m)
    )

func _load_sector(sector_id: Vector2i) -> void:
    var path := "res://world/sectors/%d_%d.tscn" % [sector_id.x, sector_id.y]
    if not ResourceLoader.exists(path):
        return

    var packed := load(path) as PackedScene
    if packed == null:
        return

    var sector := packed.instantiate()
    add_child(sector)
    sector.position = Vector3(sector_id.x * sector_size_m, 0.0, sector_id.y * sector_size_m)
    loaded_sectors[sector_id] = sector

func _unload_sector(sector_id: Vector2i) -> void:
    var sector: Node = loaded_sectors.get(sector_id)
    if is_instance_valid(sector):
        sector.queue_free()
    loaded_sectors.erase(sector_id)
