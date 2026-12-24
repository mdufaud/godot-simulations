shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled, diffuse_lambert, specular_disabled;

uniform vec3 dust_color : source_color = vec3(0.55, 0.48, 0.38);
uniform float max_alpha = 1.0;
// Zero keeps the dust lit by the scene only: dark at night, tan in sunlight.
uniform float self_glow = 0.0;
instance uniform float progress : hint_range(0.0, 1.0) = 0.0;
instance uniform float scale_m = 1.0;

const vec3 WALL_WARMTH = vec3(2.3, 1.9, 1.3);

varying vec3 v_world;
varying float v_height;

float hash(vec3 p) {
	p = fract(p * 0.3183099 + vec3(0.1, 0.2, 0.3));
	p *= 17.0;
	return fract(p.x * p.y * p.z * (p.x + p.y + p.z));
}

float vnoise(vec3 p) {
	vec3 i = floor(p);
	vec3 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(mix(hash(i), hash(i + vec3(1, 0, 0)), f.x), mix(hash(i + vec3(0, 1, 0)), hash(i + vec3(1, 1, 0)), f.x), f.y),
		mix(mix(hash(i + vec3(0, 0, 1)), hash(i + vec3(1, 0, 1)), f.x), mix(hash(i + vec3(0, 1, 1)), hash(i + vec3(1, 1, 1)), f.x), f.y), f.z);
}

void vertex() {
	v_world = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	v_height = VERTEX.y + 0.5;
}

void fragment() {
	float scale = max(scale_m, 0.1);
	vec3 q = v_world * vec3(1.2, 2.5, 1.2) / scale - vec3(0.0, 1.5 * progress, 0.0);
	float billow = vnoise(q) * 0.7 + vnoise(q * 2.1 + vec3(7.0)) * 0.3;
	float fade = pow(1.0 - progress, 1.2) * smoothstep(0.0, 0.04, progress);
	float soft = abs(dot(normalize(NORMAL), normalize(VIEW)));
	float h = v_height;
	float shape = smoothstep(0.0, 0.12, h) * (1.0 - smoothstep(0.0, 1.0, h + (billow - 0.5) * 0.6));
	shape *= mix(0.75, 1.0, billow) * mix(0.5, 1.0, soft) * smoothstep(0.0, 0.6, soft);
	ALBEDO = dust_color * (0.8 + 0.4 * billow) * WALL_WARMTH;
	EMISSION = dust_color * (0.8 + 0.4 * billow) * self_glow;
	ROUGHNESS = 1.0;
	ALPHA = clamp(shape * fade * max_alpha, 0.0, 1.0);
}
