## Simple 4-state AI for the deer: IDLE -> WALK wander, SCARED alert -> FLEE from player.
extends CharacterBody3D

enum State { IDLE, WALK, SCARED, FLEE }

const ANIM_IDLE := &"dog_dog_squat"
const ANIM_WALK := &"dog_walk"
const ANIM_RUN := &"dog_run"

@export_group("Movement")
@export var walk_speed: float = 1.4
@export var run_speed: float = 6.5
@export var turn_speed: float = 5.0
@export var wander_radius: float = 12.0
@export var field_radius: float = 24.0
## Real walkable ground mesh (auto-finds ../ground). Terrain/hills are ignored.
@export var ground_node: MeshInstance3D
## Keeps the deer this many meters inside the edges of ground_node.
@export var edge_margin: float = 2.0

@export_group("Player Scare")
@export var player_node: Node3D
@export var detect_radius: float = 7.5
@export var sprint_detect_bonus: float = 3.0
@export var safe_distance: float = 16.0
@export var alert_delay: float = 0.35
@export var min_flee_time: float = 2.0

@export_group("Idle & Wander Timers")
@export var idle_time_min: float = 3.0
@export var idle_time_max: float = 7.0
@export var max_walk_time: float = 8.0

@onready var anim_player: AnimationPlayer = $deer/AnimationPlayer

var state: State = State.IDLE
var _home_pos: Vector3 = Vector3.ZERO
var _target_pos: Vector3 = Vector3.ZERO
var _flee_dir: Vector3 = Vector3.ZERO
var _timer: float = 0.0
var _current_anim: StringName = &""
var _rng := RandomNumberGenerator.new()
var _bounds_rect := Rect2()
var _has_ground_bounds: bool = false
var _ground_top_y: float = 0.0


func _ready() -> void:
	_rng.randomize()
	_home_pos = global_position
	if player_node == null:
		player_node = get_tree().get_first_node_in_group("Player") as Node3D
	if player_node == null:
		player_node = get_node_or_null("../LeonCharacter") as Node3D
	if ground_node == null:
		ground_node = get_node_or_null("../ground") as MeshInstance3D
	_update_ground_bounds()
	_enter_state(State.IDLE)


func _physics_process(delta: float) -> void:
	if not is_on_floor():
		velocity += get_gravity() * delta
	else:
		velocity.y = 0.0

	_timer -= delta
	var to_player := Vector3.ZERO
	var player_dist := INF
	var detect := detect_radius

	if player_node != null and is_instance_valid(player_node):
		to_player = global_position - player_node.global_position
		to_player.y = 0.0
		player_dist = to_player.length()
		if _is_player_fast():
			detect += sprint_detect_bonus

	# React immediately if player gets too close while calm
	if (state == State.IDLE or state == State.WALK) and player_dist < detect:
		_flee_dir = _pick_flee_dir(to_player)
		_enter_state(State.FLEE if alert_delay <= 0.0 else State.SCARED)

	match state:
		State.IDLE:
			_stop_horizontal(delta)
			if _timer <= 0.0:
				_target_pos = _pick_wander_target()
				_enter_state(State.WALK)

		State.WALK:
			var to_target := _target_pos - global_position
			to_target.y = 0.0
			if to_target.length() < 0.8 or _timer <= 0.0:
				_enter_state(State.IDLE)
			else:
				_move_dir(to_target.normalized(), walk_speed, delta)
				if is_on_wall():
					_target_pos = _pick_wander_target()

		State.SCARED:
			_stop_horizontal(delta)
			_face_dir(_flee_dir, delta * 1.4)
			if _timer <= 0.0:
				_enter_state(State.FLEE)

		State.FLEE:
			# Turn sharply inward/along the real ground edge so the deer never runs off
			_steer_away_from_bounds(delta)

			_move_dir(_flee_dir, run_speed, delta)

			if is_on_wall():
				var n := get_wall_normal()
				n.y = 0.0
				if n.length_squared() > 0.01:
					_flee_dir = _flee_dir.bounce(n.normalized()).normalized()
				else:
					_flee_dir = _flee_dir.rotated(Vector3.UP, PI * 0.5)

			if _timer <= 0.0 and player_dist >= safe_distance:
				_enter_state(State.IDLE)

	move_and_slide()
	_clamp_to_ground()


func _enter_state(new_state: State) -> void:
	state = new_state
	match state:
		State.IDLE:
			_timer = _rng.randf_range(idle_time_min, idle_time_max)
			_play_anim(ANIM_IDLE, 0.25, 1.0)
		State.WALK:
			_timer = max_walk_time
			_play_anim(ANIM_WALK, 0.2, 1.0)
		State.SCARED:
			_timer = alert_delay
			_play_anim(ANIM_IDLE, 0.1, 1.0)
		State.FLEE:
			_timer = min_flee_time
			_play_anim(ANIM_RUN, 0.15, 1.15)


func _play_anim(anim_name: StringName, blend: float, speed: float) -> void:
	if anim_player == null or _current_anim == anim_name:
		return
	if anim_player.has_animation(anim_name):
		_current_anim = anim_name
		anim_player.play(anim_name, blend, speed)


func _move_dir(dir: Vector3, spd: float, delta: float) -> void:
	_face_dir(dir, delta)
	velocity.x = lerpf(velocity.x, dir.x * spd, clampf(delta * 8.0, 0.0, 1.0))
	velocity.z = lerpf(velocity.z, dir.z * spd, clampf(delta * 8.0, 0.0, 1.0))


func _stop_horizontal(delta: float) -> void:
	velocity.x = move_toward(velocity.x, 0.0, delta * 14.0)
	velocity.z = move_toward(velocity.z, 0.0, delta * 14.0)


func _face_dir(dir: Vector3, delta: float) -> void:
	if dir.length_squared() < 0.001:
		return
	var target_yaw := atan2(dir.x, dir.z)
	rotation.y = lerp_angle(rotation.y, target_yaw, clampf(turn_speed * delta, 0.0, 1.0))


func _pick_wander_target() -> Vector3:
	var angle := _rng.randf_range(0.0, TAU)
	var dist := _rng.randf_range(2.5, wander_radius)
	var p := _home_pos + Vector3(cos(angle) * dist, 0.0, sin(angle) * dist)
	if _has_ground_bounds:
		p.x = clampf(p.x, _bounds_rect.position.x, _bounds_rect.end.x)
		p.z = clampf(p.z, _bounds_rect.position.y, _bounds_rect.end.y)
	return p


func _update_ground_bounds() -> void:
	if ground_node == null or ground_node.mesh == null:
		_has_ground_bounds = false
		return
	var wa := ground_node.global_transform * ground_node.get_aabb()
	var mx := minf(edge_margin, wa.size.x * 0.25)
	var mz := minf(edge_margin, wa.size.z * 0.25)
	_bounds_rect = Rect2(
		wa.position.x + mx,
		wa.position.z + mz,
		maxf(0.5, wa.size.x - mx * 2.0),
		maxf(0.5, wa.size.z - mz * 2.0)
	)
	_ground_top_y = wa.end.y
	_has_ground_bounds = true


func _steer_away_from_bounds(delta: float) -> void:
	if not _has_ground_bounds:
		var from_home := global_position - _home_pos
		from_home.y = 0.0
		if from_home.length() > field_radius:
			_flee_dir = _flee_dir.lerp(-from_home.normalized(), clampf(delta * 4.0, 0.0, 1.0)).normalized()
		return

	var pad := 3.5
	var steer := Vector3.ZERO
	if global_position.x < _bounds_rect.position.x + pad and _flee_dir.x < 0.0:
		steer.x = 1.0
	elif global_position.x > _bounds_rect.end.x - pad and _flee_dir.x > 0.0:
		steer.x = -1.0
	if global_position.z < _bounds_rect.position.y + pad and _flee_dir.z < 0.0:
		steer.z = 1.0
	elif global_position.z > _bounds_rect.end.y - pad and _flee_dir.z > 0.0:
		steer.z = -1.0

	if steer.length_squared() > 0.01:
		var reflected := (_flee_dir + steer * 1.8).normalized()
		_flee_dir = _flee_dir.lerp(reflected, clampf(delta * 8.0, 0.0, 1.0)).normalized()


func _clamp_to_ground() -> void:
	if not _has_ground_bounds:
		return
	var clamped_x := clampf(global_position.x, _bounds_rect.position.x, _bounds_rect.end.x)
	var clamped_z := clampf(global_position.z, _bounds_rect.position.y, _bounds_rect.end.y)
	if clamped_x != global_position.x:
		global_position.x = clamped_x
		velocity.x = 0.0
		_flee_dir.x = -_flee_dir.x
	if clamped_z != global_position.z:
		global_position.z = clamped_z
		velocity.z = 0.0
		_flee_dir.z = -_flee_dir.z
	if global_position.y < _ground_top_y - 0.5:
		global_position.y = _ground_top_y
		velocity.y = 0.0


func _pick_flee_dir(away_from_player: Vector3) -> Vector3:
	var base := away_from_player.normalized() if away_from_player.length_squared() > 0.001 else Vector3.FORWARD
	var jitter := _rng.randf_range(-0.45, 0.45)
	return base.rotated(Vector3.UP, jitter).normalized()


func _is_player_fast() -> bool:
	if player_node is CharacterBody3D:
		var pb := player_node as CharacterBody3D
		return Vector2(pb.velocity.x, pb.velocity.z).length() > 3.5
	return false
