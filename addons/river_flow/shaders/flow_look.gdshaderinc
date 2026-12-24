#ifndef FLOW_LOOK
#define FLOW_LOOK
// Shared by plate and sheet: lit water body, foam in river coordinates, sun on both. A host with its own water defines
// FLOW_HOST_BODY and declares the colours, water_body() and light() between this file and flow_surface.
// ALBEDO holds what the sun lights (scatter, foam), EMISSION what passes through or mirrors.
uniform sampler2D screen_texture : hint_screen_texture, repeat_disable, filter_linear_mipmap;
uniform sampler2D depth_texture : hint_depth_texture, repeat_disable, filter_nearest;
uniform sampler2D flow_field : filter_linear, repeat_disable;
uniform sampler2D flow_field_before : filter_linear, repeat_disable;
uniform float progress = 1.0;
uniform vec2 field_origin_m;
uniform vec2 field_size_m;
uniform sampler2D pattern : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D foam_filaments : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D foam_bubbles : filter_linear_mipmap_anisotropic, repeat_enable;
uniform sampler2D micro_normal : filter_linear_mipmap_anisotropic, repeat_enable;
uniform vec2 domain_origin_m;
uniform vec2 domain_size_m;
#ifndef FLOW_HOST_BODY
uniform vec3 sky_horizon : source_color = vec3(0.70, 0.80, 0.90);
uniform vec3 sky_zenith : source_color = vec3(0.32, 0.50, 0.76);
uniform vec3 shore_color : source_color = vec3(0.34, 0.60, 0.53);
uniform vec3 shallow_color : source_color = vec3(0.08, 0.42, 0.45);
uniform vec3 deep_color : source_color = vec3(0.02, 0.20, 0.27);
uniform vec3 foam_color : source_color = vec3(0.76, 0.81, 0.81);
uniform vec3 absorption = vec3(1.30, 0.48, 0.40);
#endif
uniform vec3 foam_shade : source_color = vec3(0.40, 0.60, 0.65);
uniform vec3 churned_color : source_color = vec3(0.36, 0.55, 0.60);
// What white water gives off on its own follows the day.
uniform float daylight = 1.0;
const float FLOW_PERIOD_S = 1.4;
// The water has no end to show: it fades out before the host domain does. Zero where other water carries on.
uniform float edge_fade_m = 2.0;

varying vec3 world_position;
varying vec3 world_normal;
#ifndef FLOW_HOST_BODY
varying vec3 glint_normal;
#endif
// 1 where the water is a falling sheet, lit from either side.
varying float thin_light;

float linear_depth(vec2 uv, mat4 inverse_projection) {
	vec4 view = inverse_projection * vec4(uv * 2.0 - 1.0, texture(depth_texture, uv).r, 1.0);
	return -view.z / view.w;
}

vec4 field_at(vec2 point) {
	vec2 uv = (point - field_origin_m) / field_size_m;
	return mix(textureLod(flow_field_before, uv, 0.0), textureLod(flow_field, uv, 0.0), progress);
}

// Bumps of the field, breathing. The crest of a fall reads it too, so both edges move together.
float surface_offset(vec2 point, float time) {
	float breath = textureLod(pattern, point * 0.35 + vec2(time * 0.11, -time * 0.17), 3.0).r - 0.5;
	float bump = field_at(point).a;
	// Where a fall lands the water heaves, quick and high.
	float heave = textureLod(pattern, point * 0.15 + vec2(-time * 0.13, time * 0.11), 3.0).r - 0.5;
	return bump * (1.0 + 0.35 * breath + 1.8 * heave * smoothstep(0.06, 0.15, bump));
}

// Seconds each of the two flow-map phases has drifted, and the blend weight of the second.
vec3 flow_phases(float time) {
	float a = fract(time / FLOW_PERIOD_S);
	return vec3((a - 0.5) * FLOW_PERIOD_S, (fract(a + 0.5) - 0.5) * FLOW_PERIOD_S, abs(1.0 - 2.0 * a));
}

// Calm large ripples carried by the current; the finer octave mostly feeds the sparkles.
vec2 ripple_tilt(vec2 velocity, float time, out vec2 sparkle) {
	vec3 phase = flow_phases(time);
	vec2 first = world_position.xz - velocity * phase.x;
	vec2 second = world_position.xz - velocity * phase.y + vec2(3.7, 6.1);
	vec2 slow = vec2(time * 0.017, -time * 0.011);
	vec2 broad = mix(texture(micro_normal, first * 0.16 + slow, 1.0).rg, texture(micro_normal, second * 0.16 + slow, 1.0).rg, phase.z) - 0.5;
	vec2 fine = mix(texture(micro_normal, first * 0.47 - slow).rg, texture(micro_normal, second * 0.47 - slow).rg, phase.z) - 0.5;
	float energy = 0.20 + 0.08 * min(length(velocity), 2.5);
	sparkle = (broad + fine * 2.0) * energy * 2.0;
	return (broad + fine * 0.12) * energy;
}

float foam_value(vec2 river, vec2 flat_uv, float channel, float speed) {
	float value = 0.0;
	if (channel < 1.0) {
		value = texture(foam_filaments, flat_uv * 0.34).r * 0.7 + texture(pattern, flat_uv * 0.21).r * 0.3;
	}
	if (channel > 0.0) {
		// Drawn out along the current, more when it is fast.
		float slow = texture(foam_filaments, river * vec2(0.42, 0.42 / 2.6)).r;
		float fast = texture(foam_filaments, river * vec2(0.42, 0.42 / 5.0)).r;
		float torn = texture(pattern, river * vec2(0.45, 0.09)).r;
		value = mix(value, mix(slow, fast, smoothstep(0.4, 1.8, speed)) * 0.7 + torn * 0.3, channel);
	}
	return value;
}

// coords: metres across and along the channel. Returns opacity and the lit tone (0 shade, 1 white).
vec2 foam_cover(float foam, vec2 coords, float channel, vec2 velocity, float time) {
	float amount = smoothstep(0.04, 0.95, foam);
	if (amount <= 0.0) {
		return vec2(0.0);
	}
	vec3 phase = flow_phases(time);
	float speed = length(velocity);
	vec2 p = world_position.xz;
	float first = foam_value(coords - vec2(0.0, speed * phase.x), p - velocity * phase.x, channel, speed);
	float second = foam_value(coords - vec2(-0.43, speed * phase.y + 1.9), p - velocity * phase.y + vec2(1.9, -0.43), channel, speed);
	// Contrast lost by the blend is restored around the mean.
	float keep = inversesqrt(phase.z * phase.z + (1.0 - phase.z) * (1.0 - phase.z));
	float value = (mix(first, second, phase.z) - 0.4) * keep + 0.4;
	float edge = max(fwidth(value), 0.03);
	float cut = mix(0.86, 0.14, amount * sqrt(amount));
	float solid = smoothstep(cut - edge, cut + edge, value);
	float soft = smoothstep(cut - 0.14 - edge, cut + edge, value);
	float alpha = max(solid, soft * 0.6) * smoothstep(0.03, 0.5, foam);
	float bubbles = texture(foam_bubbles, (coords - vec2(0.0, speed * phase.x)) * vec2(0.8, 0.55)).r;
	float tone = solid * clamp(0.55 + (value - cut) * 0.6 + (bubbles - 0.4) * 0.5, 0.0, 1.0);
	return vec2(alpha, tone);
}

float domain_fade() {
	vec2 inside = min(world_position.xz - domain_origin_m, domain_origin_m + domain_size_m - world_position.xz);
	return edge_fade_m > 0.0 ? smoothstep(0.1, edge_fade_m, min(inside.x, inside.y)) : 1.0;
}

#ifndef FLOW_HOST_BODY
// Ripple tilt bends the ray through the water; the bed shows through the thickness, the sky and the banks mirror.
void water_body(vec3 view_pos, vec3 normal, vec2 tilt, vec2 screen_uv, float depth_m, float blur, float time, vec3 eye,
		mat4 view_matrix, mat4 projection, mat4 inverse_projection, float mirror_max, out vec3 lit, out vec3 through, out float thickness, out vec4 finish) {
	finish = vec4(1.0, 0.0, 0.0, 0.0);
	float surface_depth = -view_pos.z;
	float scene_depth = linear_depth(screen_uv, inverse_projection);
	thickness = max(scene_depth - surface_depth, 0.0);
	// Looked at along its surface, water is as deep as the way through it: only from above does its bed show.
	float path = min(thickness, depth_m / max(abs(normalize(world_position - eye).y), 0.12) + 0.05);
	vec2 refracted = clamp(screen_uv + tilt * 0.35 * min(path, 0.8) / max(surface_depth * 0.2, 1.0), vec2(0.0), vec2(1.0));
	// Faded at the frame's border: clamped there, the offset smears the last columns into streaks.
	vec2 frame = smoothstep(vec2(0.0), vec2(0.05), screen_uv) * (1.0 - smoothstep(vec2(0.95), vec2(1.0), screen_uv));
	refracted = mix(screen_uv, refracted, frame.x * frame.y);
	if (linear_depth(refracted, inverse_projection) < surface_depth) {
		refracted = screen_uv;
	}
	vec3 behind = textureLod(screen_texture, refracted, mix(clamp(path * 1.2 + 0.7, 0.0, 2.5), 5.0, blur)).rgb;
	// Caustics on the shallow bed.
	vec2 bed = eye.xz + (world_position.xz - eye.xz) * scene_depth / surface_depth;
	float web = 1.0 - abs(texture(pattern, bed * 0.22 + time * vec2(0.021, 0.013)).r
			- texture(pattern, bed * 0.19 - time * vec2(0.017, 0.019)).r) * 3.5;
	behind *= 1.0 + pow(max(web, 0.0), 4.0) * 0.5 * (1.0 - blur) * smoothstep(0.02, 0.15, thickness) * (1.0 - smoothstep(0.2, 1.0, depth_m));
	// The added length tints calm shallows instead of leaving them white.
	vec3 transmittance = exp(-absorption * (max(path, depth_m * 0.6) + 0.08));
	vec3 scatter = mix(shore_color, shallow_color, smoothstep(0.08, 0.55, depth_m));
	scatter = mix(scatter, deep_color, smoothstep(0.55, 1.5, depth_m)) * (1.0 - transmittance);

	vec3 view_dir = normalize(-view_pos);
	vec3 view_normal = normalize((view_matrix * vec4(normal, 0.0)).xyz);
	vec3 world_ray = (transpose(view_matrix) * vec4(reflect(-view_dir, view_normal), 0.0)).xyz;
	// Water never mirrors what lies under it: a ray sent down on a slope would pick up the bed through the surface.
	world_ray.y = abs(world_ray.y);
	vec3 ray = (view_matrix * vec4(world_ray, 0.0)).xyz;
	vec3 mirrored = mix(sky_horizon, sky_zenith, smoothstep(0.0, 0.6, world_ray.y));
	vec3 probe = view_pos;
	float step_m = 0.12;
	for (int i = 0; i < 24; i++) {
		probe += ray * step_m;
		step_m *= 1.15;
		vec4 clip = projection * vec4(probe, 1.0);
		vec2 uv = clip.xy / clip.w * 0.5 + 0.5;
		if (clip.w <= 0.0 || uv != clamp(uv, vec2(0.0), vec2(1.0))) {
			break;
		}
		float gap = -probe.z - linear_depth(uv, inverse_projection);
		if (gap > 0.0 && gap < step_m * 0.8 + 0.04) {
			vec2 border = smoothstep(vec2(0.0), vec2(0.12), uv) * (1.0 - smoothstep(vec2(0.88), vec2(1.0), uv));
			mirrored = mix(mirrored, textureLod(screen_texture, uv, 0.8).rgb, border.x * border.y * 0.85);
			break;
		}
	}
	float facing = clamp(dot(view_normal, view_dir), 0.0, 1.0);
	float mirror = clamp(0.02 + 0.98 * pow(1.0 - facing, 5.0), 0.0, mirror_max);
	lit = scatter * (1.0 - mirror) * 0.75;
	through = (behind * transmittance + scatter * 0.2) * (1.0 - mirror) + mirrored * mirror;
}

void light() {
	// Wrapped a little: foam and water scatter light around their own relief.
	vec3 sun = LIGHT_COLOR / PI * ATTENUATION;
	float facing = dot(NORMAL, LIGHT);
	// Sunlight crosses a falling sheet: its far side glows instead of turning grey.
	facing = mix(facing, max(facing, -0.7 * facing), thin_light);
	DIFFUSE_LIGHT += clamp((facing + 0.25) / 1.25, 0.0, 1.0) * sun;
	vec3 half_way = normalize(VIEW + LIGHT);
	float sparkle = smoothstep(0.35, 0.8, pow(clamp(dot(glint_normal, half_way), 0.0, 1.0), 1400.0));
	SPECULAR_LIGHT += sun * sparkle * 2.2;
}
#endif
#endif
