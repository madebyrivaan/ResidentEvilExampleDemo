shader_type spatial;
render_mode cull_disabled, depth_draw_opaque;

uniform vec3 color : source_color = vec3(0.075, 0.10, 0.035);
uniform vec3 mid_color : source_color = vec3(0.19, 0.25, 0.085);
uniform vec3 color2 : source_color = vec3(0.36, 0.37, 0.14);
uniform vec3 dry_tint : source_color = vec3(0.42, 0.37, 0.16);
uniform sampler2D noise : source_color, filter_linear_mipmap, repeat_enable;
uniform float noise_scale = 18.0;
uniform float root_ao : hint_range(0.0, 1.0) = 0.58;
uniform float normal_up_blend : hint_range(0.0, 1.0) = 0.85;
uniform float backlight_strength : hint_range(0.0, 1.0) = 0.38;

uniform float wind_strength = 0.14;
uniform float wind_speed = 1.45;
uniform float wind_scale = 0.16;

uniform float fade_start = 24.0;
uniform float fade_end = 36.0;

uniform vec3 player_pos = vec3(0.0, -9999.0, 0.0);
uniform float player_push_radius = 1.15;
uniform float player_push_strength = 0.45;

varying float v_height;
varying float v_noise;
varying float v_rand;
varying float v_tip_x;

void vertex() {
	// UV.y == 1.0 at root, 0.0 at tip
	v_height = clamp(1.0 - UV.y, 0.0, 1.0);
	v_tip_x = UV.x - 0.5;
	float bend = v_height * v_height;

	vec3 clump_world = (MODEL_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;

	// Cheap deterministic per-clump variation
	v_rand = fract(sin(dot(clump_world.xz, vec2(12.9898, 78.233))) * 43758.5453);

	// Sample color patch noise once per vertex instead of per pixel
	v_noise = textureLod(noise, clump_world.xz / max(noise_scale, 0.001), 0.0).r;

	// Smooth distance shrink before chunk visibility_range_end culls it
	float dist = distance(CAMERA_POSITION_WORLD.xz, clump_world.xz);
	float dist_fade = 1.0 - smoothstep(fade_start, fade_end, dist);
	VERTEX *= dist_fade;

	// Layered rolling wind gust + fine blade flutter (roots stay planted)
	float phase = clump_world.x * wind_scale + clump_world.z * wind_scale * 0.65;
	float gust = sin(TIME * wind_speed + phase) * 0.65 + sin(TIME * (wind_speed * 0.47) + phase * 0.55) * 0.35;
	float flutter = sin(TIME * (wind_speed * 2.4) + clump_world.z * 1.1 - clump_world.x * 0.7) * 0.25;
	vec3 world_offset = vec3(gust + flutter, 0.0, gust * 0.45 - flutter * 0.3) * (wind_strength * bend * dist_fade);

	// Slightly droop blade tip when pushed by strong gusts
	world_offset.y -= abs(gust) * wind_strength * 0.18 * bend * dist_fade;

	// Push blades gently away from the player
	vec2 to_clump = clump_world.xz - player_pos.xz;
	float player_dist = length(to_clump);
	float dy = abs(clump_world.y - player_pos.y);
	if (player_dist < player_push_radius && player_dist > 0.001 && dy < 1.8) {
		float push = 1.0 - player_dist / player_push_radius;
		push = push * push * player_push_strength * bend;
		world_offset.xz += (to_clump / player_dist) * push;
		world_offset.y -= push * 0.38;
	}

	VERTEX += (inverse(mat3(MODEL_MATRIX)) * world_offset);
}

void fragment() {
	// Fix Godot 4 backface normal inversion with cull_disabled so backfaces are never black,
	// then blend toward world-up (in view space) for cohesive meadow shading.
	vec3 n = FRONT_FACING ? NORMAL : -NORMAL;
	vec3 up_view = normalize((VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz);
	NORMAL = normalize(mix(n, up_view, normal_up_blend));

	// 3-stop natural grass gradient (dark earthy root -> olive body -> warm sunlit tip)
	vec3 lower = mix(color, mid_color, smoothstep(0.0, 0.45, v_height));
	vec3 base_grad = mix(lower, color2, smoothstep(0.35, 1.0, v_height));

	// Macro dry-grass patches + subtle per-clump brightness variation
	vec3 patch_color = mix(base_grad, dry_tint, smoothstep(0.35, 0.85, v_noise) * 0.55);
	patch_color *= mix(0.84, 1.14, v_rand);

	// Soft crease shading along blade center + strong grounded root AO
	float blade_ridge = 1.0 - abs(v_tip_x) * 0.22;
	float ao = mix(root_ao, 1.0, smoothstep(0.0, 0.72, v_height));
	ALBEDO = patch_color * ao * blade_ridge;

	// Matte roots, slightly smoother sunlit tips for realistic grass sheen
	ROUGHNESS = mix(0.92, 0.70, v_height);
	SPECULAR = 0.14;
	BACKLIGHT = patch_color * (backlight_strength * smoothstep(0.15, 1.0, v_height));
}
