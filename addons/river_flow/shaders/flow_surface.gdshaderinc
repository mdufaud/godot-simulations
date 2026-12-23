// The water of a plate and, with SHEET, of the sheet that continues it past its lip: one surface, one look.
#include "flow_look.gdshaderinc"

// Level, lip level and critical depth of the reach, as flow_reach.gd draws them.
instance uniform vec3 surface_state;
// DRAWDOWN_DEPTHS and LIP_DEPTH_SHARE of flow_reach.gd.
uniform float drawdown_depths;
uniform float lip_depth_share;

varying float past_m;
varying float depth_m;
#ifdef SHEET
varying vec2 lip_point;
varying vec3 flight_normal;
// Height fallen since the lip, in critical depths.
varying float fallen;
varying float drop_m;
varying float thickness_m;
varying float age_s;
varying float clear_m;
varying float path_m;
varying float struck;

uniform sampler2D fall_streaks : filter_linear_mipmap_anisotropic, repeat_enable;

#endif
const float POOL_MIRROR_MAX = 0.65;
// Depth or thickness from which water is whole: no water, nothing drawn.
const float WHOLE_M = 0.008;

float drawdown(float past) {
	float length_m = max(drawdown_depths * surface_state.z, 0.1);
	float rest = 1.0 - min(-past / length_m, 1.0);
	return surface_state.y + (surface_state.x - surface_state.y) * (1.0 - rest * rest);
}

// Opacity of the water going over a lip, thin beside the banks: the one rule for the plate's edge and the sheet.
float over_lip() {
	return smoothstep(0.0, 0.35, depth_m / max(lip_depth_share * surface_state.z, 0.02));
}

void vertex() {
	// UV: metres past the lip (never positive), bed height. VERTEX.y holds the grade.
	vec2 point = VERTEX.xz;
	float offset = surface_offset(point, TIME);
	float here = drawdown(UV.x);
#ifdef SHEET
	vec3 away = mix(CUSTOM1.xyz, CUSTOM0.xyz, progress);
	drop_m = max(-away.y, 0.0);
	fallen = drop_m / max(surface_state.z, 0.02);
	// The bumps of the field belong to the lip: carried down, a trough would sink the thin sheet into the bed.
	VERTEX.y += here + offset * (1.0 - smoothstep(0.0, 1.0, fallen));
#else
	VERTEX.y += here + offset;
#endif
	past_m = UV.x;
	depth_m = max(VERTEX.y - UV.y, 0.0);
	vec2 slope = vec2(surface_offset(point + vec2(0.15, 0.0), TIME), surface_offset(point + vec2(0.0, 0.15), TIME)) - offset;
	world_normal = normalize(NORMAL / max(NORMAL.y, 0.1) - vec3(slope.x, 0.0, slope.y) / 0.15);
#ifdef SHEET
	// The sheet's vertices are its lip's: everything below row 0 is an offset from the plate's own edge.
	lip_point = point;
	VERTEX += away;
	thickness_m = mix(CUSTOM1.w, CUSTOM0.w, progress);
	flight_normal = CUSTOM2.xyz;
	struck = CUSTOM2.w;
	clear_m = CUSTOM3.x;
	path_m = CUSTOM3.y;
	// One clock for the whole width, or strands shear where the rock holds the water back.
	float leaving = sqrt(9.81 * surface_state.z) / lip_depth_share;
	age_s = path_m / (0.5 * (leaving + min(sqrt(leaving * leaving + 19.62 * drop_m), 9.0)));
#endif
	world_position = VERTEX;
}

void fragment() {
	// UV2: metres across, along. COLOR: channel weight, share cut off.
	vec3 geometry = normalize(world_normal);
	vec2 read_at = world_position.xz;
	vec2 coords = UV2;
	float falling = 0.0;
	float lip_m = past_m;
#ifdef SHEET
	// From the plate's look at the crest to the falling one, by the height fallen.
	falling = smoothstep(0.0, 2.5, fallen);
	geometry = normalize(mix(geometry, normalize(flight_normal), smoothstep(0.0, 0.5, fallen)));
	if (!FRONT_FACING) {
		geometry = -geometry;
	}
	read_at = lip_point;
	coords.y += path_m;
	lip_m = path_m;
#endif
	vec4 field = field_at(read_at) * (1.0 - falling);
	vec2 sparkle;
	vec2 tilt = ripple_tilt(field.rg, TIME, sparkle);
	vec3 normal = normalize(geometry + vec3(tilt.x, 0.0, tilt.y));
	// Near a lip the water is no deeper than what pours over it.
	float lip_depth = min(depth_m, lip_depth_share * surface_state.z);
	float depth = surface_state.z > 0.0 ? mix(depth_m, lip_depth, smoothstep(-0.7, -0.2, past_m)) : depth_m;
	depth = mix(depth, 0.5, falling);
	vec3 lit = vec3(0.0);
	vec3 through = vec3(0.0);
	float thickness = 0.0;
#ifdef SHEET
	// Nothing shows through a fall once it has left its crest, and it mirrors nothing.
	float opaque = smoothstep(0.0, 0.35, drop_m);
	// Seen from behind, a sheet is looked through: its reflected ray would fetch a sky that is not there.
	float mirror_max = FRONT_FACING ? POOL_MIRROR_MAX : 0.0;
	if (opaque < 1.0)
#else
	float mirror_max = POOL_MIRROR_MAX;
#endif
	{
		water_body(VERTEX, normal, tilt, SCREEN_UV, depth, TIME, CAMERA_POSITION_WORLD, VIEW_MATRIX, PROJECTION_MATRIX,
				INV_PROJECTION_MATRIX, mirror_max, lit, through, thickness);
	}
	vec2 foam = foam_cover(field.b, coords, COLOR.r, field.rg, TIME);
	float cover = foam.x;
	float tone = foam.y;
	float glow = 0.0;
	bend_light = exp(-pow(lip_m / 0.05, 2.0)) * (0.5 + 0.5 * texture(pattern, vec2(UV2.x * 0.12, TIME * 0.05)).r);
	glint_normal = normalize((VIEW_MATRIX * vec4(geometry + vec3(sparkle.x, 0.0, sparkle.y), 0.0)).xyz);
#ifdef SHEET
	// Broken water has no facet left to glint.
	glint_normal *= 1.0 - smoothstep(0.0, 0.4, fallen);
#endif
	thin_light = falling;
	vec3 shading = normalize((VIEW_MATRIX * vec4(normalize(mix(normal, geometry, foam.x)), 0.0)).xyz);
#ifdef SHEET
	// Threads and streamers ride at the water's own speed, gathered in families that wander a little.
	float age = age_s - TIME;
	float broad = texture(pattern, vec2(UV2.x * 0.16, age * 0.35)).r;
	float across = UV2.x + (broad - 0.5) * 0.1 * opaque;
	vec2 streamer_uv = vec2(across * 0.42, age * 0.9);
	float streamer = texture(fall_streaks, streamer_uv, -0.7).r;
	float thread = texture(fall_streaks, vec2(across * 1.45 + 0.37, age * 1.7 + 0.19), -0.7).r;
	float value = streamer * 0.65 + thread * 0.45 + (broad - 0.5) * 0.5;
	// Falling water turns white by itself, the deeper the later, but never waits for the foot.
	float onset = (texture(pattern, vec2(UV2.x * 0.45, 0.37)).r - 0.5) * 0.9;
	float churned = smoothstep(0.05, 0.7 + 0.7 * surface_state.z, drop_m * (1.0 + onset));
	float level = mix(0.75, 0.06, churned);
	float white = smoothstep(level, level + 0.34, value);
	// White again on its way into the water, so the junction is lost in foam.
	float foot = (1.0 - smoothstep(0.05, 0.9, clear_m + (value - 0.4) * 0.9)) * opaque;
	float falling_cover = max(white, foot);
	float falling_tone = max(white * smoothstep(level - 0.1, level + 0.65, value + 0.12), foot * 0.95)
			* (0.72 + 0.56 * texture(foam_bubbles, vec2(across * 0.9, age * 1.6)).r);
	// Torn white where a rock stands in the way, and trailing below it.
	float trail = smoothstep(0.75 - 0.6 * struck, 0.95 - 0.6 * struck, value) * smoothstep(0.0, 0.3, struck)
			* smoothstep(0.0, 0.5, fallen);
	cover = max(mix(foam.x, falling_cover, opaque), trail);
	tone = max(mix(foam.y, falling_tone, opaque), trail * 0.9);
	glow = 0.14 * opaque;
	// Between its white it is churned water, paler the farther it fell.
	lit = mix(lit, mix(mix(deep_color, shallow_color, 0.45), churned_color, churned), opaque);
	through *= 1.0 - opaque;

	// Strand relief, sloped across the fall (screen derivatives of a textured height dot it).
	vec3 dpx = dFdx(VERTEX);
	vec3 dpy = dFdy(VERTEX);
	vec3 r1 = cross(dpy, shading);
	vec3 r2 = cross(shading, dpx);
	float det = dot(dpx, r1);
	vec3 across_slope = (dFdx(UV2.x) * r1 + dFdy(UV2.x) * r2) * sign(det) / max(abs(det), 1.0e-9);
	float rise = texture(fall_streaks, streamer_uv + vec2(0.012, 0.0), 0.5).r - texture(fall_streaks, streamer_uv, 0.5).r;
	shading = normalize(shading - across_slope * rise * 1.4 * opaque);
	// Foam scatters light from every side: lit as if it faced the sky.
	shading = normalize(mix(shading, (VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz, foot));
	// Whole from rock to rock; once in the water below it is that water.
	float alpha = clamp(thickness_m / WHOLE_M, 0.0, 1.0) * mix(over_lip(), smoothstep(0.0, 0.04, depth_m), opaque)
			* mix(1.0, smoothstep(-0.3, -0.12, clear_m), falling) * domain_fade();
#else
	// The shore fade stops short of the lip, or the crest rock draws a line across it.
	float alpha = domain_fade() * (1.0 - COLOR.g) * mix(clamp(depth_m / WHOLE_M, 0.0, 1.0), over_lip(), smoothstep(-0.5, -0.1, past_m))
			* max(smoothstep(0.0, 0.07, thickness), smoothstep(-0.3, -0.1, past_m));
#endif
	NORMAL = shading;
	ALBEDO = mix(lit, mix(foam_shade, foam_color, tone), cover);
	// Light passing through a falling sheet keeps its shaded side from turning grey.
	EMISSION = through * (1.0 - cover) + foam_shade * cover * glow;
	ROUGHNESS = 1.0;
	SPECULAR = 0.0;
	ALPHA = alpha;
	// No depth where there is no water.
	if (alpha < 0.004) {
		discard;
	}
}
