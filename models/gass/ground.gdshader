shader_type spatial;

uniform vec3 soil_color : source_color = vec3(0.055, 0.068, 0.025);
uniform vec3 moss_color : source_color = vec3(0.095, 0.125, 0.042);
uniform vec3 dry_soil_color : source_color = vec3(0.115, 0.110, 0.050);
uniform sampler2D noise : filter_linear_mipmap, repeat_enable;
uniform float noise_scale = 18.0;
uniform float detail_scale = 3.5;

varying vec3 v_world_pos;

void vertex() {
	v_world_pos = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
}

void fragment() {
	float macro = texture(noise, v_world_pos.xz / max(noise_scale, 0.001)).r;
	float micro = texture(noise, v_world_pos.xz / max(detail_scale, 0.001)).r;
	vec3 base = mix(soil_color, moss_color, smoothstep(0.25, 0.78, micro));
	base = mix(base, dry_soil_color, smoothstep(0.38, 0.85, macro) * 0.65);
	ALBEDO = base;
	ROUGHNESS = 0.96;
	SPECULAR = 0.0;
}
