extends CharacterBody3D

@export var walk_speed: float = 4.0
@export var run_speed: float = 6.0
@export var acceleration: float = 14.0
@export var gravity: float = 18.0
@export var mouse_sensitivity: float = 0.003

@onready var camera_pivot: Node3D = $CameraPivot

var camera_pitch: float = -0.18
var run_requested: bool = false
var move_input: Vector2 = Vector2.ZERO

func _ready() -> void:
    camera_pivot.rotation.x = camera_pitch
    # Temporary keyboard testing. Touch controls will be added in the Android UI phase.

func _unhandled_input(event: InputEvent) -> void:
    if event is InputEventMouseMotion and Input.mouse_mode == Input.MOUSE_MODE_CAPTURED:
        camera_pivot.rotation.y -= event.relative.x * mouse_sensitivity
        camera_pitch = clampf(camera_pitch - event.relative.y * mouse_sensitivity, -0.85, 0.35)
        camera_pivot.rotation.x = camera_pitch
    elif event is InputEventMouseButton and event.pressed:
        Input.mouse_mode = Input.MOUSE_MODE_CAPTURED
    elif event is InputEventKey and event.pressed and event.keycode == KEY_ESCAPE:
        Input.mouse_mode = Input.MOUSE_MODE_VISIBLE

func _physics_process(delta: float) -> void:
    var input_vector := move_input

    if Input.is_key_pressed(KEY_A):
        input_vector.x = -1.0
    elif Input.is_key_pressed(KEY_D):
        input_vector.x = 1.0
    else:
        input_vector.x = move_input.x

    if Input.is_key_pressed(KEY_W):
        input_vector.y = 1.0
    elif Input.is_key_pressed(KEY_S):
        input_vector.y = -1.0
    else:
        input_vector.y = move_input.y

    var basis := camera_pivot.global_transform.basis
    var forward := -basis.z
    var right := basis.x
    forward.y = 0.0
    right.y = 0.0
    forward = forward.normalized()
    right = right.normalized()

    var direction := (right * input_vector.x + forward * input_vector.y).normalized()
    var target_speed := run_speed if run_requested or Input.is_key_pressed(KEY_SHIFT) else walk_speed

    velocity.x = move_toward(velocity.x, direction.x * target_speed, acceleration * delta)
    velocity.z = move_toward(velocity.z, direction.z * target_speed, acceleration * delta)

    if not is_on_floor():
        velocity.y -= gravity * delta
    else:
        velocity.y = 0.0

    move_and_slide()
