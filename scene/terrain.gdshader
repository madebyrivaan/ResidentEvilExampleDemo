shader_type spatial;

uniform sampler2D noise_tex;
uniform float hill_height : hint_range(0.0, 100.0) = 25.0;
uniform float flat_radius : hint_range(0.0, 200.0) = 40.0;
uniform float hill_start_radius : hint_range(0.0, 300.0) = 150.0;
uniform vec3 ground_color : source_color = vec3(0.12, 0.16, 0.10);

void vertex() {
	// Read noise value (0.0 to 1.0)
	float noise_val = texture(noise_tex, UV).r;
	
	// Create a mask: 0.0 inside flat_radius, smoothly rising to 1.0 at hill_start_radius
	float dist = length(VERTEX.xz);
	float edge_mask = smoothstep(flat_radius, hill_start_radius, dist);
	
	// Displace the vertex Y position upward
	VERTEX.y += noise_val * hill_height * edge_mask;
}

void fragment() {
	ALBEDO = ground_color;
	ROUGHNESS = 0.95;
}
