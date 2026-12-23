// Where the water stands, for the ground and rocks it wets: metres per texel, far below where there is none.
uniform sampler2D water_levels : filter_linear, repeat_disable;
uniform vec2 water_origin_m;
uniform vec2 water_size_m = vec2(1.0);

const float WET_BAND_M = 0.3;

float water_level(vec3 position) {
	vec2 uv = (position.xz - water_origin_m) / water_size_m;
	// Across a lip the level steps down: the face between takes the lower water, never a height in between.
	vec4 near = textureGather(water_levels, uv);
	float low = min(min(near.x, near.y), min(near.z, near.w));
	float high = max(max(near.x, near.y), max(near.z, near.w));
	return high - low > 0.5 ? low : texture(water_levels, uv).r;
}

// Albedo factor of wet rock and ground: a light film at the waterline, darker with the depth under the surface.
float wet_darkening(float wet, float height) {
	return mix(1.0, mix(0.8, 0.6, smoothstep(0.0, 1.5, -height)), wet);
}
