// The one sky colour model: the sky shader draws it, the water reflects it and
// hazes into it. Define OCEAN_LIGHT_FIELD for the cloud shadow lookup and
// OCEAN_CAUSTICS for the refracted-sun pattern on submerged solids, and
// OCEAN_CLOUD_LAYER_ONLY for the cloud composite, which needs no sky.
// Colour (rgb) and coverage (a) the sky composite draws for one texel of the
// cloud raymarch seen along `ray`.
vec4 ocean_cloud_layer(vec4 march) {
	return vec4(march.rgb / max(march.a, 0.025), clamp(march.a, 0.0, 1.0));
}

#ifndef OCEAN_CLOUD_LAYER_ONLY
uniform vec3 zenith_color : source_color = vec3(0.055, 0.18, 0.43);
uniform vec3 horizon_color : source_color = vec3(0.95, 0.43, 0.18);
uniform vec3 haze_color : source_color = vec3(0.82, 0.3, 0.13);
uniform vec3 sun_color : source_color = vec3(1.0, 0.78, 0.42);
uniform vec3 sun_direction = vec3(0.0, 0.14, -0.99);
uniform float sun_radius = 0.0057;
uniform float energy = 1.35;
uniform float storm_mood = 0.0;
uniform float gradient_height = 0.34;
uniform float haze_strength = 0.38;
uniform float sun_disk_energy = 9.0;
uniform float sun_halo_energy = 1.5;
uniform vec3 sun_glow_color : source_color = vec3(1.0, 0.42, 0.14);
uniform float sun_glow_strength = 0.0;

// Low-sun afterglow: a warm band hugging the horizon on the sun's side.
float sun_glow_weight(vec3 direction) {
	vec2 flat_direction = normalize(direction.xz + vec2(1e-5, 0.0));
	vec2 flat_sun = normalize(sun_direction.xz + vec2(1e-5, 0.0));
	float toward = max(0.5 + 0.5 * dot(flat_direction, flat_sun), 0.0);
	return pow(toward, 4.0) * exp(-max(direction.y, 0.0) * 4.5)
		* sun_glow_strength * (1.0 - storm_mood);
}

// How much of the direct sun gets through the overcast deck.
float ocean_sun_visibility() {
	return 1.0 - smoothstep(0.68, 0.94, storm_mood);
}

vec3 ocean_sky_radiance(vec3 direction, float disk_weight) {
	float up = clamp(direction.y, -0.08, 1.0);
	float gradient = smoothstep(0.015, gradient_height, clamp(up, 0.0, 1.0));
	vec3 color = mix(horizon_color, zenith_color, gradient);
	float horizon_haze = exp(-abs(direction.y) * 11.0);
	color = mix(color, haze_color, horizon_haze * haze_strength);
	float glow = sun_glow_weight(normalize(direction));
	color = mix(color, sun_glow_color, clamp(glow, 0.0, 0.85)) + sun_glow_color * glow * 0.5;
	float sun_dot = clamp(dot(normalize(direction), normalize(sun_direction)), -1.0, 1.0);
	float angular = acos(sun_dot);
	float disk = 1.0 - smoothstep(sun_radius * 0.7, sun_radius, angular);
	float mie = exp(-angular * mix(18.0, 55.0, clamp(sun_direction.y * 2.0, 0.0, 1.0)));
	float corona = exp(-angular * 5.0) * sun_glow_strength;
	color += sun_color * (disk * disk_weight * sun_disk_energy
		+ (mie + corona) * sun_halo_energy) * ocean_sun_visibility();
	return color * energy;
}

#ifdef OCEAN_LIGHT_FIELD
uniform sampler2D cloud_shadow_texture : hint_default_white, filter_linear, repeat_disable;
uniform vec2 cloud_shadow_center = vec2(0.0);
uniform float cloud_shadow_extent = 256.0;

float ocean_cloud_shadow(vec2 world_xz) {
	vec2 uv = (world_xz - cloud_shadow_center) / cloud_shadow_extent + 0.5;
	float edge = max(abs(uv.x - 0.5), abs(uv.y - 0.5));
	float transmittance = textureLod(cloud_shadow_texture, clamp(uv, vec2(0.0), vec2(1.0)), 0.0).r;
	return mix(transmittance, 1.0, smoothstep(0.35, 0.5, edge));
}
#endif

#ifdef OCEAN_CAUSTICS
uniform sampler2DArray caustic_slopes : filter_linear, repeat_enable;
uniform vec4 caustic_scales[3];
uniform bool caustics_enabled = false;
uniform int caustic_reads = 0;
uniform float water_turbidity = 1.0;
#endif
#endif
