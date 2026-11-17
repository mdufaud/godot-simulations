shader_type spatial;
// Front-to-back raymarch of the smoke density through the domain box. The proxy
// has no rotation, so object space differs from world space by a translation.
render_mode unshaded, blend_mix, cull_front, depth_draw_never, depth_test_disabled;

#include "res://shaders/volume/volume_filtering.gdshaderinc"

uniform sampler3D density_tex : filter_linear, repeat_disable;
// Optical depth toward the sun (r) and the zenith (g), interpolated before exp().
uniform sampler3D light_tex : filter_linear, repeat_disable;
// Density-weighted albedo of the sources: dye / density is the local smoke colour.
uniform sampler3D dye_tex : filter_linear, repeat_disable;
// Flow-carried detail lattices: xyz rest displacement m, w blend weight.
uniform sampler3D rest1_tex : filter_linear, repeat_disable;
uniform sampler3D rest2_tex : filter_linear, repeat_disable;
// The lattices have one texel per few cells and may overhang the grid.
uniform vec3 rest_uv_scale = vec3(1.0);
// Density removed at the noise trough (the most a sample loses); 0 disables the detail.
uniform float detail_threshold_density = 0.0;
uniform float detail_wavelength_m = 0.6;
uniform sampler2D depth_texture : hint_depth_texture, filter_nearest;
uniform sampler2D jitter_noise : filter_nearest, repeat_enable;
uniform vec3 volume_extent = vec3(1.0);
uniform float cell_size_m = 0.1;
uniform float march_step_cells = 0.75;
uniform float edge_fade_m = 1.0;
// A uniform bound on purpose: a literal one gets the march unrolled.
uniform int march_budget = 1024;
uniform float extinction_per_m = 6.0;
uniform float scattering_albedo = 0.9;
uniform float phase_g = 0.35;
uniform vec3 smoke_color : source_color = vec3(0.85);
uniform vec3 sun_direction = vec3(0.0, 1.0, 0.0);
uniform vec3 sun_radiance = vec3(1.0);
uniform vec3 ambient_radiance = vec3(0.3);
// One row per omni or spot light (SmokeRenderer.pack_light), object space.
uniform sampler2D light_table : filter_nearest, repeat_disable;
uniform int light_count = 0;

// Multiple scattering (Wrenninge 2015): octave i sees the smoke OCTAVE_EXTINCTION^i
// as thick, weighs OCTAVE_WEIGHT^i and scatters with a phase OCTAVE_PHASE^i as
// eccentric. Weights are normalized so unshadowed smoke keeps its single-scatter
// brightness: the octaves only lift the shadowed core.
const int OCTAVES = 3;
const float OCTAVE_EXTINCTION = 0.5;
const float OCTAVE_WEIGHT = 0.5;
const float OCTAVE_PHASE = 0.5;
// Cubic B-spline density and dye where the trilinear density says there is smoke.
const bool CUBIC_FILTER = true;
const bool JITTER = true;
const float CUBIC_MIN_DENSITY = 1e-4;
const float CUBIC_MIN_TRANSMITTANCE = 0.02;
// The remap fades out between these multiples of the threshold density.
const float DETAIL_FADE_LO = 2.0;
const float DETAIL_FADE_HI = 6.0;
// Largest share of the local density the noise may remove (above 1 cuts holes).
const float DETAIL_RELATIVE_MAX = 1.7;

vec3 detail_gradient(vec3 cell) {
	uvec3 v = uvec3(ivec3(floor(cell)) + 32768);
	v = v * 1664525u + 1013904223u;
	v.x += v.y * v.z;
	v.y += v.z * v.x;
	v.z += v.x * v.y;
	v ^= v >> 16u;
	v.x += v.y * v.z;
	v.y += v.z * v.x;
	v.z += v.x * v.y;
	return vec3(v) * (2.0 / 4294967295.0) - 1.0;
}

float detail_gradient_noise(vec3 q) {
	vec3 i = floor(q);
	vec3 f = q - i;
	vec3 u = f * f * f * (f * (f * 6.0 - 15.0) + 10.0);
	float g000 = dot(detail_gradient(i), f);
	float g100 = dot(detail_gradient(i + vec3(1.0, 0.0, 0.0)), f - vec3(1.0, 0.0, 0.0));
	float g010 = dot(detail_gradient(i + vec3(0.0, 1.0, 0.0)), f - vec3(0.0, 1.0, 0.0));
	float g110 = dot(detail_gradient(i + vec3(1.0, 1.0, 0.0)), f - vec3(1.0, 1.0, 0.0));
	float g001 = dot(detail_gradient(i + vec3(0.0, 0.0, 1.0)), f - vec3(0.0, 0.0, 1.0));
	float g101 = dot(detail_gradient(i + vec3(1.0, 0.0, 1.0)), f - vec3(1.0, 0.0, 1.0));
	float g011 = dot(detail_gradient(i + vec3(0.0, 1.0, 1.0)), f - vec3(0.0, 1.0, 1.0));
	float g111 = dot(detail_gradient(i + vec3(1.0, 1.0, 1.0)), f - vec3(1.0, 1.0, 1.0));
	return mix(mix(mix(g000, g100, u.x), mix(g010, g110, u.x), u.y),
		mix(mix(g001, g101, u.x), mix(g011, g111, u.x), u.y), u.z);
}

// Signed fbm in about [-1, 1]: three octaves, each on a rotated lattice. The coarsest
// wavelength is floored at two march steps ds and an octave finer than that fades out,
// so no octave is narrower than the march can resolve.
float detail_signed(vec3 p, float ds) {
	const mat3 rot = mat3(vec3(0.36, 0.48, -0.8), vec3(-0.8, 0.6, 0.0), vec3(0.48, 0.64, 0.6));
	float wavelength = max(detail_wavelength_m, 2.0 * ds);
	vec3 q = p / wavelength;
	float sum = 0.0;
	float amp = 1.0;
	float norm = 0.0;
	for (int i = 0; i < 3; i++) {
		float fade = smoothstep(ds, 2.0 * ds, wavelength * pow(0.5, float(i)));
		sum += amp * fade * detail_gradient_noise(q + vec3(17.3, 9.1, 31.7) * float(i));
		norm += amp;
		q = rot * q * 2.0;
		amp *= 0.5;
	}
	return clamp(sum / (0.6 * norm), -1.0, 1.0);
}

// Two lattices blended with the variance-preserving rule (Neyret 2003); before any
// weight exists it is the static lattice.
float detail_carve(vec3 p, vec3 d1, vec3 d2, vec2 w, float ds) {
	float norm = length(w);
	if (norm < 1e-4) {
		return detail_signed(p, ds);
	}
	float n = 0.0;
	if (w.x > 1e-3 * norm) {
		n += w.x * detail_signed(p + d1, ds);
	}
	if (w.y > 1e-3 * norm) {
		n += w.y * detail_signed(p + d2, ds);
	}
	return clamp(n / norm, -1.0, 1.0);
}

// The carve value is close to Gaussian (std DETAIL_NOISE_STD, measured on the lattices at
// every tier's step); its normal CDF turns it into a level uniform on [0, 1], which
// threshold_remap's mean relies on. tanh form of the normal CDF, error under 2e-3.
const float DETAIL_NOISE_STD = 0.205;

float detail_level(float carve) {
	float z = -carve / DETAIL_NOISE_STD;
	return 0.5 + 0.5 * tanh(0.7978846 * (z + 0.044715 * z * z * z));
}

// Subtractive threshold: a level in [0, t_eff] is taken off the density and the
// rest scaled so the mean over the uniform level is the raw density. t_eff is capped at
// DETAIL_RELATIVE_MAX of the density: thin haze is cut into holes (1 - 1 / MAX of it
// vanishes, the survivors reach 2 * MAX times the raw density; the rescale is not capped
// or the mean would drop) but not into detached flakes; a thick edge loses up to t_max and breaks into filaments. The mean
// is unchanged, so smoke_light.comp can keep reading the raw density.
float threshold_remap(float rho, float level, float t_max) {
	float t_eff = min(t_max, DETAIL_RELATIVE_MAX * rho);
	float mean_cut = t_eff <= rho ? rho - 0.5 * t_eff : rho * rho / (2.0 * t_eff);
	return max(rho - level * t_eff, 0.0) * rho / mean_cut;
}

varying vec3 pos_obj;
varying vec3 cam_obj;

void vertex() {
	pos_obj = VERTEX;
	cam_obj = (inverse(MODEL_MATRIX) * vec4(CAMERA_POSITION_WORLD, 1.0)).xyz;
}

bool box_span(vec3 ray_origin, vec3 ray_dir, vec3 lo, vec3 hi, out float t0, out float t1) {
	vec3 inv_dir = 1.0 / ray_dir;
	vec3 t_a = (lo - ray_origin) * inv_dir;
	vec3 t_b = (hi - ray_origin) * inv_dir;
	vec3 t_near = min(t_a, t_b);
	vec3 t_far = max(t_a, t_b);
	t0 = max(max(max(t_near.x, t_near.y), t_near.z), 0.0);
	t1 = min(min(t_far.x, t_far.y), t_far.z);
	return t1 > t0;
}

// Forward+ is reversed-Z: the raw depth is the NDC z.
float scene_distance(vec2 screen_uv, mat4 inv_projection, mat4 inv_view, vec3 camera_world) {
	vec4 view_pos = inv_projection * vec4(screen_uv * 2.0 - 1.0, texture(depth_texture, screen_uv).r, 1.0);
	view_pos.xyz /= view_pos.w;
	return distance((inv_view * vec4(view_pos.xyz, 1.0)).xyz, camera_world);
}

// Henyey-Greenstein relative to isotropic scattering.
float phase(float g, float cos_theta) {
	float denom = 1.0 + g * g - 2.0 * g * cos_theta;
	return (1.0 - g * g) / (denom * sqrt(denom));
}

// In-scattered radiance of the light table at p, with Godot's own range window,
// distance decay and spot cone falloff.
vec3 local_lights(vec3 p, vec3 ray_dir) {
	vec3 total = vec3(0.0);
	for (int l = 0; l < light_count; l++) {
		vec4 head = texelFetch(light_table, ivec2(0, l), 0);
		vec4 radiance = texelFetch(light_table, ivec2(1, l), 0);
		vec4 cone = texelFetch(light_table, ivec2(2, l), 0);
		vec3 to_light = head.xyz - p;
		float d = length(to_light);
		float window = d / head.w;
		window *= window;
		window = max(1.0 - window * window, 0.0);
		float falloff = window * window * pow(max(d, 1e-4), -radiance.w);
		vec3 l_dir = to_light / max(d, 1e-4);
		if (cone.w > -1.5) {
			float scos = max(dot(-l_dir, cone.xyz), cone.w);
			float rim = max(1e-4, (1.0 - scos) / (1.0 - cone.w));
			falloff *= 1.0 - pow(rim, texelFetch(light_table, ivec2(3, l), 0).x);
		}
		total += radiance.rgb * falloff * phase(phase_g, dot(l_dir, ray_dir));
	}
	return total;
}

void fragment() {
	vec3 ray_dir = normalize(pos_obj - cam_obj);
	vec3 half_size = volume_extent * 0.5;
	float t0;
	float t1;
	if (!box_span(cam_obj, ray_dir, -half_size, half_size, t0, t1)) {
		discard;
	}
	t1 = min(t1, scene_distance(SCREEN_UV, INV_PROJECTION_MATRIX, INV_VIEW_MATRIX, CAMERA_POSITION_WORLD));
	if (t1 <= t0) {
		discard;
	}
	float cos_theta = dot(normalize(sun_direction), ray_dir);
	float octave_phase[OCTAVES];
	float weight_sum = (1.0 - pow(OCTAVE_WEIGHT, float(OCTAVES))) / (1.0 - OCTAVE_WEIGHT);
	for (int o = 0; o < OCTAVES; o++) {
		octave_phase[o] = pow(OCTAVE_WEIGHT, float(o)) / weight_sum
			* phase(phase_g * pow(OCTAVE_PHASE, float(o)), cos_theta);
	}
	vec3 tint = smoke_color * scattering_albedo;
	float ds = cell_size_m * march_step_cells;
	// Static blue noise: no shimmer without temporal accumulation, and no pattern.
	float jitter = JITTER ? texelFetch(jitter_noise, ivec2(FRAGCOORD.xy) % textureSize(jitter_noise, 0), 0).r : 0.5;
	float t = t0 + ds * jitter;
	vec3 color = vec3(0.0);
	float transmittance = 1.0;
	for (int i = 0; i < march_budget && t < t1; i++) {
		vec3 p = cam_obj + ray_dir * t;
		vec3 uvw = p / volume_extent + 0.5;
		// Open sides and top fade out instead of cutting the plume at the box.
		vec3 inset = half_size - abs(p);
		float edge = min(min(inset.x, inset.z), half_size.y - p.y);
		float raw_density = texture(density_tex, uvw).r;
		vec3 raw_dye = vec3(0.0);
		bool smoky = raw_density > CUBIC_MIN_DENSITY;
		if (CUBIC_FILTER && smoky && transmittance > CUBIC_MIN_TRANSMITTANCE) {
			raw_density = max(sample_bspline_3d(density_tex, uvw).r, 1e-6);
			raw_dye = sample_bspline_3d(dye_tex, uvw).rgb;
		} else if (smoky) {
			raw_dye = texture(dye_tex, uvw).rgb;
		}
		float shaped = raw_density;
		if (detail_threshold_density > 0.0 && smoky && raw_density < DETAIL_FADE_HI * detail_threshold_density) {
			vec4 r1 = texture(rest1_tex, uvw * rest_uv_scale);
			vec4 r2 = texture(rest2_tex, uvw * rest_uv_scale);
			float trough = detail_level(detail_carve(p, r1.xyz, r2.xyz, vec2(r1.w, r2.w), ds));
			float cut = threshold_remap(raw_density, trough, detail_threshold_density);
			shaped = mix(cut, raw_density, smoothstep(DETAIL_FADE_LO, DETAIL_FADE_HI, raw_density / detail_threshold_density));
		}
		float density = shaped * smoothstep(0.0, edge_fade_m, edge);
		if (density > 1e-4) {
			vec3 albedo = tint * clamp(raw_dye / raw_density, 0.0, 1.0);
			float absorbed = 1.0 - exp(-extinction_per_m * density * ds);
			vec2 light = texture(light_tex, uvw).rg; // optical depth
			float log_sun = -light.r;
			float sun = 0.0;
			for (int o = 0; o < OCTAVES; o++) {
				sun += octave_phase[o] * exp(log_sun * pow(OCTAVE_EXTINCTION, float(o)));
			}
			// The zenith ray stands for the whole sky dome, which sees thinner smoke.
			vec3 radiance = albedo * (sun_radiance * sun + ambient_radiance * exp(-0.5 * light.g)
				+ local_lights(p, ray_dir));
			color += transmittance * absorbed * radiance;
			transmittance *= 1.0 - absorbed;
			if (transmittance < 0.01) {
				break;
			}
		}
		t += ds;
	}
	ALPHA = 1.0 - transmittance;
	if (ALPHA < 0.002) {
		discard;
	}
	ALBEDO = color / ALPHA;
}
