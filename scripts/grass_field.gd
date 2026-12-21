@tool
## Generates a chunked, frustum-culled, 2-tier LOD MultiMesh grass field over a flat top surface.
## Bakes macro noise & random tint into INSTANCE_CUSTOM (zero vertex/fragment texture fetches)
## and excludes grass under static prop footprints.
extends Node3D

@export_group("Surface & Layout")
## Optional ground MeshInstance3D whose top AABB face defines the grass area and height.
@export var target_ground: MeshInstance3D
## Fallback XZ coverage size used when target_ground is not assigned.
@export var area_size: Vector2 = Vector2(53.4, 48.8)
## Size of each frustum-culled MultiMesh chunk in meters.
@export_range(4.0, 32.0, 1.0) var chunk_size: float = 12.0
## Grass tufts per square meter on the top surface.
@export_range(0.5, 30.0, 0.5) var clumps_per_sq_meter: float = 14.0
## World-space scale for baked dry-grass patch noise.
@export_range(2.0, 60.0, 1.0) var noise_scale: float = 18.0
## Deterministic seed for grass placement.
@export var scatter_seed: int = 1337
## Static prop nodes whose XZ footprints skip grass placement (prevents clipping & wasted overdraw).
@export var exclude_nodes: Array[Node3D] = []
## Negative values hug grass closer inside prop overhang/edges (e.g. barn eaves or round tank).
@export_range(-2.0, 2.0, 0.05) var exclude_margin: float = -0.35
## Set true in the Inspector to regenerate chunks immediately.
@export var rebuild_now: bool = false:
	set(value):
		if value and is_inside_tree():
			rebuild()

@export_group("Clump Geometry")
@export_range(0.15, 1.5, 0.02) var blade_height: float = 0.41
@export_range(0.02, 0.25, 0.005) var blade_width: float = 0.125
@export_range(0.02, 0.35, 0.01) var tuft_spread: float = 0.20
@export_range(0.4, 1.5, 0.05) var scale_min: float = 0.78
@export_range(0.5, 2.0, 0.05) var scale_max: float = 1.42

@export_group("Performance & Culling")
## Distance where grass blades begin shrinking smoothly to 0 height.
@export_range(5.0, 100.0, 1.0) var fade_start: float = 9.0
## Distance where grass blades reach 0 height (chunks cull slightly past this).
@export_range(10.0, 150.0, 1.0) var fade_end: float = 36.0
## Distance where chunks swap from 5-blade (15 tris) to 3-blade wider LOD (9 tris).
@export_range(6.0, 60.0, 1.0) var lod_distance: float = 18.0

@export_group("Material & Interaction")
## ShaderMaterial using res://models/gass/grass.gdshader (created automatically if empty).
@export var grass_material: ShaderMaterial
## Player node whose global_position bends nearby grass blades.
@export var player_node: Node3D

var _chunks_root: Node3D
var _total_instances: int = 0
var _chunk_count: int = 0
var _skipped_by_props: int = 0
var _tris_near_clump: int = 0
var _tris_far_clump: int = 0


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
	mat.set_shader_parameter("mid_color", Color(0.108, 0.1501, 0.0395, 1.0))
	mat.set_shader_parameter("color2", Color(0.3144, 0.3214, 0.1185, 1.0))
	mat.set_shader_parameter("dry_tint", Color(0.42, 0.37, 0.16, 1.0))
	mat.set_shader_parameter("root_ao", 0.58)
	mat.set_shader_parameter("normal_up_blend", 0.85)
	mat.set_shader_parameter("backlight_strength", 0.38)
	mat.set_shader_parameter("wind_strength", 0.11)
	mat.set_shader_parameter("wind_speed", 1.2)
	mat.set_shader_parameter("wind_scale", 0.1)
	mat.set_shader_parameter("fade_start", fade_start)
	mat.set_shader_parameter("fade_end", fade_end)
	grass_material = mat


func get_stats() -> Dictionary:
	return {
		"chunks": _chunk_count,
		"instances": _total_instances,
		"skipped_by_props": _skipped_by_props,
		"tris_near_clump": _tris_near_clump,
		"tris_far_clump": _tris_far_clump,
		"total_near_tris": _total_instances * _tris_near_clump,
		"total_far_tris": _total_instances * _tris_far_clump,
	}


func _collect_exclusion_rects() -> Array[Rect2]:
	var rects: Array[Rect2] = []
	for node in exclude_nodes:
		if node == null or not is_instance_valid(node):
			continue
		var aabb := _calc_world_aabb(node)
		if aabb.size.length_squared() < 0.001:
			continue
		var m := exclude_margin
		# Avoid negative margin inverting tiny props
		var mx := maxf(m, -aabb.size.x * 0.25)
		var mz := maxf(m, -aabb.size.z * 0.25)
		var rx := aabb.position.x - mx
		var rz := aabb.position.z - mz
		var rw := maxf(0.0, aabb.size.x + mx * 2.0)
		var rd := maxf(0.0, aabb.size.z + mz * 2.0)
		if rw > 0.0 and rd > 0.0:
			rects.append(Rect2(rx, rz, rw, rd))
	return rects


func _calc_world_aabb(node: Node) -> AABB:
	var result := AABB()
	if node is MeshInstance3D:
		var mi := node as MeshInstance3D
		if mi.mesh != null:
			result = mi.global_transform * mi.get_aabb()
	for c in node.get_children():
		var ca := _calc_world_aabb(c)
		if ca.size.length_squared() > 0.0:
			if result.size.length_squared() == 0.0:
				result = ca
			else:
				result = result.merge(ca)
	return result


func _is_excluded(wx: float, wz: float, rects: Array[Rect2]) -> bool:
	var p := Vector2(wx, wz)
	for r in rects:
		if r.has_point(p):
			return true
	return false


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

	var near_mesh := _build_near_clump_mesh()
	var far_mesh := _build_far_clump_mesh()
	var excl_rects := _collect_exclusion_rects()

	# Sample macro dry-patch noise ONCE per tuft on CPU into INSTANCE_CUSTOM.r
	var noise := FastNoiseLite.new()
	noise.noise_type = FastNoiseLite.TYPE_PERLIN
	noise.seed = scatter_seed
	noise.frequency = 0.03 * (18.0 / maxf(noise_scale, 0.001))

	var rng := RandomNumberGenerator.new()
	rng.seed = scatter_seed

	_total_instances = 0
	_chunk_count = 0
	_skipped_by_props = 0
	var vis_end := fade_end + chunk_size * 0.75
	var max_h := blade_height * scale_max
	var world_offset_origin := global_position

	for row in range(rows):
		for col in range(cols):
			var c_min_x := local_min.x + col * chunk_size
			var c_min_z := local_min.y + row * chunk_size
			var c_max_x := minf(c_min_x + chunk_size, local_max.x)
			var c_max_z := minf(c_min_z + chunk_size, local_max.y)
			var cw := c_max_x - c_min_x
			var cd := c_max_z - c_min_z
			var target_count := maxi(1, int(round(cw * cd * clumps_per_sq_meter)))

			var chunk_center := Vector3((c_min_x + c_max_x) * 0.5, surface_y, (c_min_z + c_max_z) * 0.5)
			var chunk_world_center := world_offset_origin + chunk_center
			var half_w := cw * 0.5
			var half_d := cd * 0.5

			# Stride 16 floats per instance: 12 transform + 4 custom_data (noise, rand, 0, 0)
			var buf := PackedFloat32Array()
			buf.resize(target_count * 16)
			var kept := 0

			for i in range(target_count):
				var lx := rng.randf_range(-half_w, half_w)
				var lz := rng.randf_range(-half_d, half_d)
				var wx := chunk_world_center.x + lx
				var wz := chunk_world_center.z + lz
				if excl_rects.size() > 0 and _is_excluded(wx, wz, excl_rects):
					_skipped_by_props += 1
					continue

				var yaw := rng.randf_range(0.0, TAU)
				var tilt_x := rng.randf_range(-0.14, 0.14)
				var tilt_z := rng.randf_range(-0.14, 0.14)
				var s_xz := rng.randf_range(scale_min, scale_max)
				var s_y := s_xz * rng.randf_range(0.82, 1.22)

				var basis := Basis.from_euler(Vector3(tilt_x, yaw, tilt_z))
				basis = basis.scaled(Vector3(s_xz, s_y, s_xz))

				var n_val := clampf(noise.get_noise_2d(wx, wz) * 0.5 + 0.5, 0.0, 1.0)
				var r_val := fposmod(sin(wx * 12.9898 + wz * 78.233) * 43758.5453, 1.0)

				var b := kept * 16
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
				buf[b + 12] = n_val
				buf[b + 13] = r_val
				buf[b + 14] = 0.0
				buf[b + 15] = 0.0
				kept += 1

			if kept == 0:
				continue
			if kept < target_count:
				buf.resize(kept * 16)

			var pad := 0.8
			var bounds := AABB(
				Vector3(-half_w - pad, -0.2, -half_d - pad),
				Vector3(cw + pad * 2.0, max_h + 0.5, cd + pad * 2.0)
			)

			# Near LOD (0 .. lod_distance): 5 curved blades (15 tris)
			var mm_near := MultiMesh.new()
			mm_near.transform_format = MultiMesh.TRANSFORM_3D
			mm_near.use_custom_data = true
			mm_near.mesh = near_mesh
			mm_near.instance_count = kept
			mm_near.buffer = buf

			var mmi_near := MultiMeshInstance3D.new()
			mmi_near.name = "Chunk_%d_%d_Near" % [col, row]
			mmi_near.position = chunk_center
			mmi_near.multimesh = mm_near
			mmi_near.material_override = grass_material
			mmi_near.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			mmi_near.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
			mmi_near.visibility_range_begin = 0.0
			mmi_near.visibility_range_end = lod_distance
			mmi_near.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_DISABLED
			mmi_near.custom_aabb = bounds
			_chunks_root.add_child(mmi_near)

			# Far LOD (lod_distance .. vis_end): 3 wider blades (9 tris)
			var mm_far := MultiMesh.new()
			mm_far.transform_format = MultiMesh.TRANSFORM_3D
			mm_far.use_custom_data = true
			mm_far.mesh = far_mesh
			mm_far.instance_count = kept
			mm_far.buffer = buf

			var mmi_far := MultiMeshInstance3D.new()
			mmi_far.name = "Chunk_%d_%d_Far" % [col, row]
			mmi_far.position = chunk_center
			mmi_far.multimesh = mm_far
			mmi_far.material_override = grass_material
			mmi_far.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
			mmi_far.gi_mode = GeometryInstance3D.GI_MODE_DISABLED
			mmi_far.visibility_range_begin = lod_distance
			mmi_far.visibility_range_end = vis_end
			mmi_far.visibility_range_fade_mode = GeometryInstance3D.VISIBILITY_RANGE_FADE_DISABLED
			mmi_far.custom_aabb = bounds
			_chunks_root.add_child(mmi_far)

			_total_instances += kept
			_chunk_count += 1


func _build_near_clump_mesh() -> ArrayMesh:
	var blade_yaws := [0.0, 1.28, 2.52, 3.81, 5.05]
	var blade_radii := [0.08, 0.12, 0.06, 0.11, 0.07]
	var height_mults := [1.02, 0.82, 0.94, 0.76, 0.88]
	var width_mults := [1.0, 0.92, 1.02, 0.96, 0.88]
	var leans := [0.18, 0.26, 0.16, 0.25, 0.21]
	var result := _build_tuft_mesh(blade_yaws, blade_radii, height_mults, width_mults, leans)
	_tris_near_clump = result["tris"]
	return result["mesh"]


func _build_far_clump_mesh() -> ArrayMesh:
	# 3 wider blades (9 tris) match visual volume of 5 blades at 18-36m inside fog
	var blade_yaws := [0.0, 2.094, 4.189]
	var blade_radii := [0.08, 0.10, 0.09]
	var height_mults := [1.0, 0.88, 0.93]
	var width_mults := [1.38, 1.32, 1.35]
	var leans := [0.19, 0.23, 0.17]
	var result := _build_tuft_mesh(blade_yaws, blade_radii, height_mults, width_mults, leans)
	_tris_far_clump = result["tris"]
	return result["mesh"]


func _build_tuft_mesh(
	blade_yaws: Array,
	blade_radii: Array,
	height_mults: Array,
	width_mults: Array,
	leans: Array
) -> Dictionary:
	var verts := PackedVector3Array()
	var norms := PackedVector3Array()
	var uvs := PackedVector2Array()
	var indices := PackedInt32Array()

	for b in range(blade_yaws.size()):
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

	var arrays := []
	arrays.resize(Mesh.ARRAY_MAX)
	arrays[Mesh.ARRAY_VERTEX] = verts
	arrays[Mesh.ARRAY_NORMAL] = norms
	arrays[Mesh.ARRAY_TEX_UV] = uvs
	arrays[Mesh.ARRAY_INDEX] = indices

	var mesh := ArrayMesh.new()
	mesh.add_surface_from_arrays(Mesh.PRIMITIVE_TRIANGLES, arrays)
	return {"mesh": mesh, "tris": int(indices.size() / 3)}
