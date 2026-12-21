@tool
## Generates a chunked, frustum-culled MultiMesh grass field over a flat top surface.
## Uses a low-poly procedural tuft mesh (5 fanned blades = 15 tris) for dense, natural coverage.
extends Node3D

@export_group("Surface & Layout")
## Optional ground MeshInstance3D whose top AABB face defines the grass area and height.
@export var target_ground: MeshInstance3D
## Fallback XZ coverage size used when target_ground is not assigned.
@export var area_size: Vector2 = Vector2(53.4, 48.8)
## Size of each frustum-culled MultiMesh chunk in meters.
@export_range(4.0, 32.0, 1.0) var chunk_size: float = 10.0
## Grass tufts per square meter on the top surface.
@export_range(0.5, 30.0, 0.5) var clumps_per_sq_meter: float = 14.0
## Deterministic seed for grass placement.
@export var scatter_seed: int = 1337
## Set true in the Inspector to regenerate chunks immediately.
@export var rebuild_now: bool = false:
	set(value):
		if value and is_inside_tree():
			rebuild()

@export_group("Clump Geometry")
@export_range(0.15, 1.5, 0.02) var blade_height: float = 0.34
@export_range(0.02, 0.25, 0.005) var blade_width: float = 0.064
@export_range(0.02, 0.35, 0.01) var tuft_spread: float = 0.11
@export_range(0.4, 1.5, 0.05) var scale_min: float = 0.78
@export_range(0.5, 2.0, 0.05) var scale_max: float = 1.42

@export_group("Performance & Culling")
## Distance where grass blades begin shrinking smoothly to 0 height.
@export_range(5.0, 100.0, 1.0) var fade_start: float = 24.0
## Distance where grass blades reach 0 height (chunks cull slightly past this).
@export_range(10.0, 150.0, 1.0) var fade_end: float = 36.0

@export_group("Material & Interaction")
## ShaderMaterial using res://models/gass/grass.gdshader (created automatically if empty).
@export var grass_material: ShaderMaterial
## Player node whose global_position bends nearby grass blades.
@export var player_node: Node3D

var _chunks_root: Node3D
var _total_instances: int = 0
var _chunk_count: int = 0
var _tris_per_clump: int = 0


func _ready() -> void:
	_ensure_material()
	if not Engine.is_editor_hint() and player_node == null:
		player_node = get_node_or_null("../LeonCharacter")
	rebuild()


func _process(_delta: float) -> void:
	if Engine.is_editor_hint() or grass_material == null:
		return
	if player_node != null:
		grass_material.set_shader_parameter("player_pos", player_node.global_position)


func _ensure_material() -> void:
	if grass_material != null:
		grass_material.set_shader_parameter("fade_start", fade_start)
		grass_material.set_shader_parameter("fade_end", fade_end)
		return

	var shader: Shader = load("res://models/gass/grass.gdshader")
	var mat := ShaderMaterial.new()
	mat.shader = shader
	mat.set_shader_parameter("color", Color(0.075, 0.10, 0.035, 1.0))
	mat.set_shader_parameter("mid_color", Color(0.19, 0.25, 0.085, 1.0))
	mat.set_shader_parameter("color2", Color(0.36, 0.37, 0.14, 1.0))
	mat.set_shader_parameter("dry_tint", Color(0.42, 0.37, 0.16, 1.0))
	mat.set_shader_parameter("noise_scale", 18.0)
	mat.set_shader_parameter("fade_start", fade_start)
	mat.set_shader_parameter("fade_end", fade_end)

	var fn := FastNoiseLite.new()
	fn.noise_type = FastNoiseLite.TYPE_PERLIN
	fn.frequency = 0.03
	var ntex := NoiseTexture2D.new()
	ntex.width = 128
	ntex.height = 128
	ntex.seamless = true
	ntex.generate_mipmaps = true
	ntex.noise = fn
	mat.set_shader_parameter("noise", ntex)
	grass_material = mat


func get_stats() -> Dictionary:
	return {
		"chunks": _chunk_count,
		"instances": _total_instances,
		"tris_per_clump": _tris_per_clump,
		"total_tris": _total_instances * _tris_per_clump,
	}


func rebuild() -> void:
	_ensure_material()

	if _chunks_root != null and is_instance_valid(_chunks_root):
		_chunks_root.queue_free()
	var existing := get_node_or_null("Chunks")
	if existing != null:
		remove_child(existing)
		existing.queue_free()

	_chunks_root = Node3D.new()
	_chunks_root.name = "Chunks"
	add_child(_chunks_root)

	var local_min := Vector2(-area_size.x * 0.5, -area_size.y * 0.5)
	var local_max := Vector2(area_size.x * 0.5, area_size.y * 0.5)
	var surface_y := 0.0

	if target_ground != null and target_ground.mesh != null:
		var aabb := target_ground.get_aabb()
		var g_center := target_ground.global_position
		var top_world := Vector3(g_center.x + aabb.get_center().x, g_center.y + aabb.end.y, g_center.z + aabb.get_center().z)
		var top_local := to_local(top_world)
		surface_y = top_local.y
		local_min = Vector2(top_local.x - aabb.size.x * 0.5, top_local.z - aabb.size.z * 0.5)
		local_max = Vector2(top_local.x + aabb.size.x * 0.5, top_local.z + aabb.size.z * 0.5)

	var total_size := local_max - local_min
	var cols := maxi(1, int(ceil(total_size.x / chunk_size)))
	var rows := maxi(1, int(ceil(total_size.y / chunk_size)))

	var clump_mesh := _build_grass_clump_mesh()
	var rng := RandomNumberGenerator.new()
	rng.seed = scatter_seed

	_total_instances = 0
	_chunk_count = 0
	var vis_end := fade_end + chunk_size * 0.75
	var max_h := blade_height * scale_max

	for row in range(rows):
		for col in range(cols):
			var c_min_x := local_min.x + col * chunk_size
			var c_min_z := local_min.y + row * chunk_size
			var c_max_x := minf(c_min_x + chunk_size, local_max.x)
			var c_max_z := minf(c_min_z + chunk_size, local_max.y)
			var cw := c_max_x - c_min_x
			var cd := c_max_z - c_min_z
			var count := maxi(1, int(round(cw * cd * clumps_per_sq_meter)))

			var chunk_center := Vector3((c_min_x + c_max_x) * 0.5, surface_y, (c_min_z + c_max_z) * 0.5)
			var half_w := cw * 0.5
			var half_d := cd * 0.5

			var buf := PackedFloat32Array()
			buf.resize(count * 12)

			for i in range(count):
				var lx := rng.randf_range(-half_w, half_w)
				var lz := rng.randf_range(-half_d, half_d)
				var yaw := rng.randf_range(0.0, TAU)
				var tilt_x := rng.randf_range(-0.14, 0.14)
				var tilt_z := rng.randf_range(-0.14, 0.14)
				var s_xz := rng.randf_range(scale_min, scale_max)
				var s_y := s_xz * rng.randf_range(0.82, 1.22)

				var basis := Basis.from_euler(Vector3(tilt_x, yaw, tilt_z))
				basis = basis.scaled(Vector3(s_xz, s_y, s_xz))

				var b := i * 12
				buf[b + 0] = basis.x.x
				buf[b + 1] = basis.y.x
				buf[b + 2] = basis.z.x
				buf[b + 3] = lx
				buf[b + 4] = basis.x.y
				buf[b + 5] = basis.y.y
				buf[b + 6] = basis.z.y
				buf[b + 7] = 0.0
				buf[b + 8] = basis.x.z
				buf[b + 9] = basis.y.z
				buf[b + 10] = basis.z.z
				buf[b + 11] = lz

			var mm := MultiMesh.new()
			mm.transform_format = MultiMesh.TRANSFORM_3D
			mm.mesh = clump_mesh
			mm.instance_count = count
			mm.buffer = buf

			var mmi := MultiMeshInstance3D.new()
			mmi.name = "Chunk_%d_%d" % [col, row]
			mmi.position = chunk_center
			mmi.multimesh = mm
			mmi.material_override = grass_material
			mmi.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			mmi.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
			mmi.visibility_range_end = vis_end
			mmi.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_DISABLED
			var pad := 0.8
			mmi.custom_aabb = AABB(
				Vector3(-half_w - pad, -0.2, -half_d - pad),
				Vector3(cw + pad * 2.0, max_h + 0.5, cd + pad * 2.0)
			)

			_chunks_root.add_child(mmi)
			_total_instances += count
			_chunk_count += 1


func _build_grass_clump_mesh() -> ArrayMesh:
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var uvs := PackedVector2Array()
	var indices := PackedInt32Array()

	# 5 slender curved blades fanned outward like a natural meadow tuft (3 tris/blade = 15 tris/clump)
	var blade_yaws := [0.0, 1.28, 2.52, 3.81, 5.05]
	var blade_radii := [0.08, 0.12, 0.06, 0.11, 0.07]
	var height_mults := [1.02, 0.82, 0.94, 0.76, 0.88]
	var width_mults := [1.0, 0.92, 1.02, 0.96, 0.88]
	var leans := [0.18, 0.26, 0.16, 0.25, 0.21]

	for b in range(5):
		var yaw: float = blade_yaws[b]
		var r: float = blade_radii[b] * (tuft_spread / 0.11)
		var rot := Basis(Vector3.UP, yaw)
		var offset := rot * Vector3(0.0, 0.0, r)
		var h: float = blade_height * height_mults[b]
		var hw: float = blade_width * width_mults[b] * 0.5
		var lean: float = leans[b]

		var base_idx := verts.size()
		# UV.y = 1.0 at root, 0.0 at tip (1 quad + 1 tapered tip triangle = 3 tris)
		var p_r0 := rot * Vector3(-hw, -0.025, 0.0) + offset
		var p_r1 := rot * Vector3(hw, -0.025, 0.0) + offset
		var p_m0 := rot * Vector3(-hw * 0.62, h * 0.50, lean * 0.30) + offset
		var p_m1 := rot * Vector3(hw * 0.62, h * 0.50, lean * 0.30) + offset
		var p_tip := rot * Vector3(0.0, h, lean) + offset

		verts.append_array([p_r0, p_r1, p_m0, p_m1, p_tip])
		uvs.append_array([
			Vector2(0.0, 1.0), Vector2(1.0, 1.0),
			Vector2(0.0, 0.48), Vector2(1.0, 0.48),
			Vector2(0.5, 0.0),
		])

		var n_up := (rot * Vector3(0.0, 0.92, 0.39)).normalized()
		for _k in range(5):
			norms.append(n_up)

		indices.append_array([
			base_idx + 0, base_idx + 1, base_idx + 2,
			base_idx + 1, base_idx + 3, base_idx + 2,
			base_idx + 2, base_idx + 3, base_idx + 4,
		])

	_tris_per_clump = indices.size() / 3

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = norms
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_INDEX] = indices

	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return mesh
