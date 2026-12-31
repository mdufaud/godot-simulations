shader_type spatial;
render_mode unshaded, blend_mix, depth_draw_never, cull_back;

uniform sampler2D screen_tex : hint_screen_texture, filter_linear_mipmap, repeat_disable;
// Offset as a fraction of the shell's apparent radius.
uniform float bend = 0.1;
uniform float glint = 0.0;
// Longest refraction shift, in screen heights: a wide shell would drag the sky over the horizon band.
uniform float max_shift = 0.01;
uniform sampler2D depth_tex : hint_depth_texture, filter_nearest;
// The dust marched in the half-res pass reads the main render's distances instead of its own empty depth.
uniform sampler2D scene_distance_tex : filter_nearest, repeat_disable;
uniform bool external_scene_depth = false;
// Refraction is dropped where the shifted sample lands on a surface this many times nearer or farther: it would drag sky over the horizon band.
uniform float depth_ratio_max = 1.1;
instance uniform float progress : hint_range(0.0, 1.0) = 0.0;
// Small blasts: a brief thin brightening on the rim and a stronger distortion.
instance uniform float rim_glow = 0.0;
instance uniform float distortion = 1.0;

// Big blasts: no refraction, only the compressed-air band and the condensation cloud behind it.
uniform bool big = false;
uniform float band_share = 0.2;
uniform float band_alpha = 0.0;
uniform float highlight_alpha = 0.0;
uniform vec2 cloud_shares = vec2(0.7, 0.95);
uniform float cloud_extinction = 0.0;
uniform float ground_fade_m = 1.0;
instance uniform float shell_strength = 0.0;
instance uniform float cloud_strength = 0.0;
instance uniform float cloud_tear = 0.0;
instance uniform float core_share_m = 0.0;
instance uniform vec3 sun_dir = vec3(0.0, 1.0, 0.0);

// Big blasts: the dust bank at the foot of the front, a full-screen pass marched in metres about the detonation point.
uniform bool dust_pass = false;
uniform float dust_nose_m = 90.0;
uniform vec2 dust_height_m = vec2(150.0, 280.0);
uniform float dust_extinction_per_m = 0.0;
uniform float dust_billow_m = 200.0;
uniform float dust_puff_m = 400.0;
uniform float dust_climb_mps = 0.0;
// Radius of the ring the billow noise is laid on, so that it travels with the front.
uniform float dust_noise_radius_m = 2000.0;
uniform vec3 dust_lit_color : source_color = vec3(0.74, 0.66, 0.52);
uniform vec3 dust_shade_color : source_color = vec3(0.45, 0.41, 0.36);
uniform vec3 dust_glow_color : source_color = vec3(1.0, 0.6, 0.3);
uniform float dust_glow_s = 1.0;
uniform float dust_glow_reach_m = 1500.0;
// Dust thins out towards the lens over this range.
uniform vec2 dust_lens_fade_m = vec2(0.0, 1.0);
// Age over which the raised dust near the lens starts to thin.
uniform vec2 dust_late_s = vec2(4.5, 6.0);
instance uniform float dust_front_m = 0.0;
instance uniform float dust_tail_m = 1.0;
instance uniform float dust_age_s = 0.0;
instance uniform float dust_strength = 0.0;
instance uniform float dust_height_scale = 1.0;

// Tiling inverted cellular noise, puff_cells puffs across: round lobes with creases between them.
uniform sampler3D puff_noise : filter_linear, repeat_enable, hint_default_white;
uniform float puff_cells = 6.0;

const mat3 OCTAVE_TURN = mat3(vec3(0.00, 0.80, 0.60), vec3(-0.80, 0.36, -0.48), vec3(-0.60, -0.48, 0.64));

varying float v_radius_uv;
varying vec3 v_dir;
varying float v_height_m;
// Lens, ground height and ball radius in the unit sphere's space.
varying vec3 v_eye;
varying float v_ground;
varying float v_core;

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

// Zero mean over the texture.
float puff(vec3 p) {
	return 0.47 - textureLod(puff_noise, p / puff_cells, 0.0).r;
}

// Four octaves of puffs, mean 0.67 and spread 0.14; an octave fades out as its puffs shrink to [param footprint], in units of p.
float billows(vec3 p, float footprint) {
	float sum = 0.0;
	float amp = 1.0;
	float freq = 1.0;
	for (int i = 0; i < 4; i++) {
		float keep = clamp(1.0 / (freq * footprint) - 1.0, 0.0, 1.0);
		if (keep <= 0.0) {
			break;
		}
		p = OCTAVE_TURN * p;
		sum += amp * keep * puff(p * freq + vec3(5.3 * float(i)));
		amp *= 0.62;
		freq *= 2.1;
	}
	return 0.67 + 0.68 * sum;
}

float cloud_density(vec3 p, float footprint) {
	// The radius is ragged, so the cloud's limb is no clean circle.
	float r = length(p) + 0.12 * puff(p * 5.0 + vec3(21.0)) + 0.1 * puff(p * 2.2 + vec3(37.0));
	float radial = smoothstep(cloud_shares.x, mix(cloud_shares.x, cloud_shares.y, 0.7), r)
		* (1.0 - smoothstep(cloud_shares.y - 0.07, cloud_shares.y, r));
	float above = smoothstep(v_ground, v_ground + 0.04, p.y);
	if (radial * above <= 0.0) {
		return 0.0;
	}
	vec3 q = p * vec3(4.5, 5.2, 4.5);
	// The torn cloud is warped into wisps.
	if (cloud_tear > 0.0) {
		q += cloud_tear * 1.8 * vec3(puff(p * 3.1 + vec3(7.0)), puff(p * 3.1 + vec3(13.0)), puff(p * 3.1 + vec3(29.0)));
	}
	float patches = 0.5 + puff(OCTAVE_TURN * p * 1.9 + vec3(3.0));
	// Regions of large masses among regions of small tufts.
	float large = smoothstep(-0.04, 0.04, puff(p * 1.4 + vec3(11.0)));
	float field = 0.0;
	if (large > 0.0) {
		// Blurred finest octaves: round masses.
		field += large * billows(q * 0.5, footprint * 9.0);
	}
	if (large < 1.0) {
		field += (1.0 - large) * billows(q * 2.1, footprint * 10.0);
	}
	float cover = mix(0.61, 0.68, cloud_tear) + 0.03 * (1.0 - 2.0 * large);
	float shape = smoothstep(cover, cover + mix(0.1, 0.4, cloud_tear), 0.68 * field + 0.32 * patches) * mix(1.0, 0.45, cloud_tear);
	return shape * radial * above * mix(1.0, 0.12, smoothstep(0.1, 0.7, p.y));
}

float dust_density(vec3 p, float ground_y, float footprint) {
	float r = length(p.xz);
	float d = r - dust_front_m;
	float h = p.y - ground_y;
	if (d >= dust_nose_m || d <= -dust_tail_m || h < 0.0) {
		return 0.0;
	}
	vec2 dir = p.xz / max(r, 1.0);
	vec3 q = vec3(dir.x * (dust_noise_radius_m + d), h - dust_climb_mps * dust_age_s, dir.y * (dust_noise_radius_m + d));
	float swell = smoothstep(-0.25, 0.25, puff(vec3(q.x, 0.0, q.z) / dust_puff_m + vec3(17.0)));
	float behind = clamp(-d / dust_tail_m, 0.0, 1.0);
	float ahead = clamp(d / dust_nose_m, 0.0, 1.0);
	float top = mix(dust_height_m.x, dust_height_m.y, swell) * dust_height_scale * mix(1.0, 0.45, behind) * sqrt(1.0 - 0.8 * ahead * ahead);
	float level = h / top;
	if (level >= 1.5) {
		return 0.0;
	}
	float billow = billows(q / dust_billow_m, footprint / dust_billow_m) - 0.65;
	float body = smoothstep(0.0, 0.18, 1.0 - level + min(billow, 0.22) * 2.2 * clamp(level + 0.2, 0.0, 1.0));
	float nose = 1.0 - smoothstep(0.2, 1.0, ahead - billow);
	float tail = 1.0 - smoothstep(0.25, 1.0, behind - billow * 0.5);
	return body * nose * tail * mix(1.0, 0.45, behind) * clamp(0.7 + 2.5 * billow, 0.1, 1.2);
}

// Entry and exit distances of the ray with a*t^2 + 2*b*t + c = 0, entry past exit when it misses.
vec2 roots(float a, float b, float c) {
	float d = b * b - a * c;
	if (d < 0.0 || a < 1e-8) {
		return vec2(1.0, -1.0);
	}
	return (vec2(-b) + vec2(-1.0, 1.0) * sqrt(d)) / a;
}

// Premultiplied colour and opacity of the vapour shell, or of the dust bank, along the two stretches of a lens ray.
vec4 march(bool dust, vec3 from, vec3 dir, vec2 near_span, vec2 far_span, int steps, float min_step, float jitter, vec3 sun, float ground_y, float core,
		float pixel_rad) {
	float near_len = max(near_span.y - near_span.x, 0.0);
	float len = near_len + max(far_span.y - far_span.x, 0.0);
	float step_len = max(len / float(steps), min_step);
	vec4 sum = vec4(0.0);
	for (int i = 0; i < steps; i++) {
		float s = (float(i) + 0.35 + 0.3 * jitter) * step_len;
		if (s >= len || sum.a > 0.96) {
			break;
		}
		float t = s < near_len ? near_span.x + s : far_span.x + s - near_len;
		vec3 p = from + dir * t;
		float footprint = max(0.6 * step_len, t * pixel_rad);
		float density = dust ? dust_density(p, ground_y, footprint) * smoothstep(dust_lens_fade_m.x, dust_lens_fade_m.y, t) : cloud_density(p, footprint);
		if (dust) {
			// Late raised dust near the lens reads as flat smears across the sky: it thins over twice the reach.
			density *= mix(1.0, smoothstep(dust_lens_fade_m.y, 2.5 * dust_lens_fade_m.y, t), smoothstep(0.3, 1.0, (p.y - ground_y) / dust_height_m.x) * smoothstep(dust_late_s.x, dust_late_s.y, dust_age_s));
		}
		if (density <= 0.0) {
			continue;
		}
		// Gone behind the ball, and the dust thinned in front of it, all softly: the ball is never hidden and draws no rim.
		float along = dot(p, dir);
		float miss = length(p - dir * along);
		if (!dust) {
			// The cloud is composited over the fire volume: it keeps off the ball on the near side too.
			density *= smoothstep(0.7 * core, 1.15 * core, miss);
		} else if (along > 0.0) {
			density *= smoothstep(0.9 * core, 1.4 * core, miss);
		} else {
			density *= mix(0.45, 1.0, smoothstep(0.7 * core, 1.7 * core, miss));
		}
		float alpha;
		vec3 colour;
		if (dust) {
			alpha = 1.0 - exp(-density * dust_extinction_per_m * dust_strength * step_len);
			float high = clamp((p.y - ground_y) / dust_height_m.y, 0.0, 1.0);
			float lit = clamp((density - dust_density(p + sun * 0.24 * dust_billow_m, ground_y, footprint)) * 3.4 + 0.12 + 0.5 * high, 0.0, 1.0);
			float glow = exp(-dust_age_s / dust_glow_s) * clamp(1.0 - (length(p.xz) - core) / dust_glow_reach_m, 0.0, 1.0);
			colour = mix(dust_shade_color, dust_lit_color, lit) + dust_glow_color * glow * 0.6;
		} else {
			alpha = 1.0 - exp(-density * cloud_extinction * cloud_strength * step_len);
			float lit = clamp((density - cloud_density(p + sun * 0.028, footprint)) * 1.3 + 0.35 + 0.35 * dot(normalize(p), sun), 0.0, 1.0);
			colour = mix(vec3(0.5, 0.57, 0.68), vec3(1.6, 1.55, 1.48), lit);
		}
		sum += vec4(colour, 1.0) * alpha * (1.0 - sum.a);
	}
	return sum;
}

// The vapour along the lens ray that enters the sphere at [param from], marched only inside the shell that can hold it.
vec4 cloud(vec3 from, float jitter, float pixel_rad) {
	vec3 dir = normalize(from - v_eye);
	float to_centre = -dot(from, dir);
	float far = 2.0 * to_centre;
	float inner = cloud_shares.x - 0.07;
	vec2 hole = roots(1.0, -to_centre, dot(from, from) - inner * inner);
	vec2 near_span = vec2(0.0, hole.x < hole.y ? min(hole.x, far) : far);
	vec2 far_span = vec2(max(hole.y, 0.0), hole.x < hole.y ? far : 0.0);
	return march(false, from, dir, near_span, far_span, 72, 0.0095, jitter, sun_dir, v_ground, v_core, pixel_rad);
}

// The dust along the lens ray [param dir] from [param eye], both about the detonation point, stopped at [param reach] or at the ball.
vec4 dust_bank(vec3 eye, vec3 dir, float reach, float ground_y, float core, float jitter, float pixel_rad) {
	float top = ground_y + 1.5 * dust_height_m.y * dust_height_scale;
	float rise = abs(dir.y) < 1e-5 ? 1e-5 : dir.y;
	vec2 slab = (vec2(ground_y, top) - eye.y) / rise;
	float outer_m = dust_front_m + dust_nose_m;
	float inner_m = max(dust_front_m - dust_tail_m, 0.0);
	float a = dot(dir.xz, dir.xz);
	float b = dot(eye.xz, dir.xz);
	vec2 disc = roots(a, b, dot(eye.xz, eye.xz) - outer_m * outer_m);
	float from = max(max(disc.x, min(slab.x, slab.y)), 0.0);
	float to = min(min(disc.y, max(slab.x, slab.y)), reach);
	vec2 hole = roots(a, b, dot(eye.xz, eye.xz) - inner_m * inner_m);
	vec2 near_span = vec2(from, hole.x < hole.y ? min(to, hole.x) : to);
	vec2 far_span = vec2(max(from, hole.y), hole.x < hole.y ? to : 0.0);
	return march(true, eye, dir, near_span, far_span, 128, 0.06 * dust_billow_m, jitter, sun_dir, ground_y, core, pixel_rad);
}

void vertex() {
	// Writing POSITION anywhere replaces the built-in projection, so both branches set it.
	POSITION = dust_pass ? vec4(VERTEX.xy, 1.0, 1.0) : PROJECTION_MATRIX * (MODELVIEW_MATRIX * vec4(VERTEX, 1.0));
	v_dir = VERTEX;
	v_height_m = (MODEL_MATRIX * vec4(VERTEX, 1.0)).y - CAMERA_POSITION_WORLD.y;
	float scale_m = length(MODEL_MATRIX[0].xyz);
	v_eye = (CAMERA_POSITION_WORLD - MODEL_MATRIX[3].xyz) / scale_m;
	v_ground = -MODEL_MATRIX[3].y / scale_m;
	v_core = core_share_m / scale_m;
	vec3 centre = (MODELVIEW_MATRIX * vec4(0.0, 0.0, 0.0, 1.0)).xyz;
	v_radius_uv = min(length(MODEL_MATRIX[0].xyz) * PROJECTION_MATRIX[1][1] * 0.5 / max(-centre.z, 0.1), 1.0);
}

float view_depth(vec2 uv, mat4 inv_proj) {
	vec4 v = inv_proj * vec4(uv * 2.0 - 1.0, texture(depth_tex, uv).r, 1.0);
	return -v.z / v.w;
}

void fragment() {
	float jitter = fract(52.9829189 * fract(dot(FRAGCOORD.xy, vec2(0.06711056, 0.00583715))));
	// World size of a pixel per metre of distance.
	float pixel_rad = 2.0 / (PROJECTION_MATRIX[1][1] * VIEWPORT_SIZE.y);
	if (dust_pass) {
		vec4 far = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, texture(depth_tex, SCREEN_UV).r, 1.0);
		vec3 hit = far.xyz / far.w;
		vec3 dir = normalize(mat3(INV_VIEW_MATRIX) * hit);
		vec3 centre = MODEL_MATRIX[3].xyz;
		float reach = external_scene_depth ? textureLod(scene_distance_tex, SCREEN_UV, 0.0).r : length(hit);
		vec4 bank = dust_bank(CAMERA_POSITION_WORLD - centre, dir, reach, -centre.y, core_share_m, jitter, abs(pixel_rad));
		ALBEDO = bank.rgb / max(bank.a, 1e-4);
		ALPHA = bank.a;
	} else if (big) {
		float facing = clamp(dot(normalize(NORMAL), normalize(VIEW)), 0.0, 1.0);
		// Distance from the sphere's centre on screen, 1 at the limb.
		float x = sqrt(max(1.0 - facing * facing, 0.0));
		// Whole stretches of the front are nearly gone.
		float arc = smoothstep(0.3, 0.72, vnoise(v_dir * 2.3 + vec3(9.0)));
		float band = smoothstep(1.0 - band_share, 0.96, x) * (1.0 - smoothstep(0.94, 1.0, x));
		float edge = exp(-pow((x - 0.978) / max(0.006, fwidth(x)), 2.0));
		float air = shell_strength * arc * clamp(band_alpha * band * band + highlight_alpha * edge, 0.0, 1.0);
		vec4 vapour = cloud(v_dir, jitter, abs(pixel_rad));
		float alpha = vapour.a + air * (1.0 - vapour.a);
		ALBEDO = (vapour.rgb + vec3(1.2) * air * (1.0 - vapour.a)) / max(alpha, 1e-4);
		ALPHA = alpha * smoothstep(0.0, ground_fade_m, v_height_m);
	} else {
		float facing = clamp(dot(normalize(NORMAL), normalize(VIEW)), 0.0, 1.0);
		float ring = smoothstep(0.6, 0.3, facing) * smoothstep(0.0, 0.3, facing);
		float fade = pow(1.0 - progress, 1.5) * smoothstep(0.0, 0.05, progress);
		float aspect = PROJECTION_MATRIX[1][1] / PROJECTION_MATRIX[0][0];
		vec2 outward = normalize(NORMAL.xy + vec2(1e-5));
		vec2 offset = -vec2(outward.x / aspect, -outward.y) * min(bend * v_radius_uv, max_shift) * distortion * ring * fade;
		float d0 = view_depth(SCREEN_UV, INV_PROJECTION_MATRIX);
		float d1 = view_depth(SCREEN_UV + offset, INV_PROJECTION_MATRIX);
		float jump = max(d0, d1) / max(min(d0, d1), 1e-3);
		ring *= 1.0 - smoothstep(depth_ratio_max, depth_ratio_max * 1.5, jump);
		vec3 refracted = textureLod(screen_tex, SCREEN_UV + offset, 0.0).rgb;
		float flash = pow(1.0 - progress, 16.0) * ring * ring * ring;
		ALBEDO = refracted + vec3(1.0, 0.8, 0.6) * (glint * ring * ring * fade + rim_glow * flash);
		ALPHA = ring * fade;
	}
}
