// The water of a plate and, with SHEET, of the sheet that continues it past its lip: one surface, one look.
#include "flow_look.gdshaderinc"

// Level, lip level and critical depth of the reach, as flow_reach.gd draws them.
instance uniform vec3 surface_state;
// DRAWDOWN_DEPTHS and LIP_DEPTH_SHARE of flow_reach.gd.
uniform float drawdown_depths;
uniform float lip_depth_share;
// Water looked through over which a shore fades in: more hides the triangles of a coarse ground.
uniform float shore_soft_m = 0.07;

varying float past_m;
varying float depth_m;
varying vec2 read_from;
#ifdef SHEET
varying vec3 flight_normal;
varying float drop_m;
varying float thickness_m;
varying float age_s;
varying float clear_m;
varying float path_m;
varying float struck;
// Metres along the lip, in the world: the channel's own shrink where it meets the lip aslant.
varying float breadth_m;

// Across the fall, level; its whole height.
instance uniform vec3 sheet_shape;
uniform sampler2D fall_streaks : filter_linear_mipmap_anisotropic, repeat_enable;

// 1 for a fall whose water has time to gather in large masses.
float tall() {
	return smoothstep(4.0, 14.0, sheet_shape.z);
}

// The body of a fall: masses of water going down with it, by metres across and seconds since the lip. Never less than
// none: the sheet lies on the rock, a hollow would sink into it.
float masses(vec2 at) {
	float small = (textureLod(pattern, at * vec2(0.13, 0.5), 3.5).r - 0.5) * 1.8
			+ (textureLod(pattern, at * vec2(0.29, 1.1) + vec2(0.3, 0.7), 3.5).r - 0.5) * 1.1;
	// Down a tall fall they draw out, or they line up as rungs.
	float drawn_out = (textureLod(pattern, at * vec2(0.21, 0.13), 3.0).r - 0.5) * 1.6
			+ (textureLod(pattern, at * vec2(0.37, 0.19) + vec2(0.3, 0.7), 3.0).r - 0.5) * 1.1;
	return clamp(0.5 + mix(small, drawn_out, tall()), 0.0, 1.0);
}

// Height fallen since the lip, in critical depths.
float fallen() {
	return drop_m / max(surface_state.z, 0.02);
}

// How far they stand out, as much as the water is thick; none on the crest, which belongs to the plate too.
float relief_m() {
	return 1.2 * min(thickness_m, 0.35) * smoothstep(0.0, 2.0, fallen());
}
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
	return smoothstep(0.0, 0.05, depth_m);
}

void vertex() {
	// UV: metres past the lip (never positive), bed height. VERTEX.y holds the grade.
	read_from = CUSTOM3.zw;
	float offset = surface_offset(read_from, TIME);
	float here = drawdown(UV.x);
#ifdef SHEET
	vec3 away = mix(CUSTOM1.xyz, CUSTOM0.xyz, progress);
	drop_m = max(-away.y, 0.0);
	// The bumps of the field belong to the lip: carried down, a trough would sink the thin sheet into the bed.
	VERTEX.y += here + offset * (1.0 - smoothstep(0.0, 1.0, fallen()));
#else
	VERTEX.y += here + offset;
#endif
	past_m = UV.x;
	depth_m = max(VERTEX.y - UV.y, 0.0);
	world_normal = NORMAL / max(NORMAL.y, 0.1);
#ifdef SHEET
	// The sheet's vertices are its lip's: everything below row 0 is an offset from the plate's own edge.
	VERTEX += away;
	thickness_m = mix(CUSTOM1.w, CUSTOM0.w, progress);
	flight_normal = CUSTOM2.xyz;
	struck = CUSTOM2.w;
	clear_m = CUSTOM3.x;
	path_m = CUSTOM3.y;
	// One clock for the whole width, or strands shear where the rock holds the water back.
	float leaving = sqrt(9.81 * surface_state.z) / lip_depth_share;
	age_s = path_m / (0.5 * (leaving + min(sqrt(leaving * leaving + 19.62 * drop_m), 9.0)));
	breadth_m = dot(read_from, sheet_shape.xy);
	VERTEX += flight_normal * masses(vec2(breadth_m, age_s - TIME)) * relief_m();
#endif
	world_position = VERTEX;
#ifdef FLOW_HOST_VERTEX
	FLOW_HOST_VERTEX
#endif
}

void fragment() {
	// UV2: metres across, along. COLOR: channel weight, share cut off.
	vec2 coords = UV2;
	float falling = 0.0;
	// Lit by the pixel: by the vertex, every swell showed its lattice.
	float here = surface_offset(read_from, TIME);
	vec2 slope = vec2(surface_offset(read_from + vec2(0.2, 0.0), TIME), surface_offset(read_from + vec2(0.0, 0.2), TIME)) - here;
	vec3 geometry = normalize(world_normal - vec3(slope.x, 0.0, slope.y) / 0.2);
#ifdef SHEET
	// From the plate's look at the crest to the falling one, by the height fallen.
	falling = smoothstep(0.0, 2.5, fallen());
	// Turned over some height: at once, the light drew the crest as a ruled line.
	geometry = normalize(mix(geometry, normalize(flight_normal), smoothstep(0.0, 1.8, fallen())));
	if (!FRONT_FACING) {
		geometry = -geometry;
	}
	coords.y += path_m;
#endif
	vec4 field = field_at(read_from) * (1.0 - falling);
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
	// Of the water body: roughness, specular, then what the host lights with.
	vec4 finish = vec4(1.0, 0.0, 0.0, 0.0);
#ifdef SHEET
	// Nothing shows through a fall once it has left its crest, and it mirrors nothing.
	float opaque = smoothstep(0.0, 0.35, drop_m);
	float mirror_max = 0.0;
	if (opaque < 1.0)
#else
	// The surface tips over as it nears a lip and stops mirroring the sky.
	float mirror_max = POOL_MIRROR_MAX * smoothstep(0.0, 1.0, -past_m);
#endif
	{
		// The bed blurs before its edge comes, or the lip draws a line through the water.
		float blur = surface_state.z > 0.0 ? smoothstep(-0.9, -0.3, past_m) : 0.0;
		water_body(VERTEX, normal, tilt, SCREEN_UV, depth, blur, TIME, CAMERA_POSITION_WORLD, VIEW_MATRIX, PROJECTION_MATRIX,
				INV_PROJECTION_MATRIX, mirror_max, lit, through, thickness, finish);
	}
	// Little water going over is paler.
	vec3 pouring_color = mix(shore_color, mix(deep_color, shallow_color, 0.45), mix(0.65, 1.0, smoothstep(0.1, 0.35, surface_state.z)));
	float covered = 0.75 * smoothstep(-0.7, 0.0, past_m);
#ifdef SHEET
	covered += 0.25 * opaque;
#else
	lit = mix(lit, pouring_color, covered);
#endif
	through *= 1.0 - covered;
#ifndef SHEET
	// Full of air under its foam, water is milky however deep it stands.
	float aerated = 0.7 * smoothstep(0.02, 0.6, field.b);
	lit = mix(lit, churned_color, aerated);
	through *= 1.0 - aerated;
#endif
	vec2 foam = foam_cover(field.b, coords, COLOR.r, field.rg, TIME);
	float cover = foam.x;
	float tone = foam.y;
	float glow = 0.0;
#ifndef FLOW_HOST_BODY
	glint_normal = normalize((VIEW_MATRIX * vec4(geometry + vec3(sparkle.x, 0.0, sparkle.y), 0.0)).xyz);
#ifdef SHEET
	// Broken water has no facet left to glint.
	glint_normal *= 1.0 - smoothstep(0.0, 0.4, fallen());
#endif
#endif
	thin_light = falling;
	vec3 shading = normalize((VIEW_MATRIX * vec4(normalize(mix(normal, geometry, foam.x)), 0.0)).xyz);
#ifdef SHEET
	// Straight down at the water's own speed, long strands in a thin fall, short clumps in a full one. Never the scale of
	// `age` by the discharge: it holds the time, and the pattern would race while the discharge changes.
	float age = age_s - TIME;
	float full = smoothstep(0.1, 0.35, surface_state.z);
	float broad = texture(pattern, vec2(breadth_m * 0.16, age * 0.6)).r;
	float strands = texture(fall_streaks, vec2(breadth_m * 0.42, age * 0.9)).r;
	float clumps = texture(fall_streaks, vec2(breadth_m * 0.42 + 0.37, age * 2.2 + 0.19)).r;
	// The higher the fall the larger its masses. Two lengths that never meet again, or the same one comes down the fall
	// every few metres.
	float ropes = mix(texture(fall_streaks, vec2(breadth_m * 0.19 + 0.13, age * 0.95)).r,
			texture(fall_streaks, vec2(breadth_m * 0.23 + 0.61, age * 0.59 + 0.4)).r, smoothstep(0.4, 0.6, broad));
	clumps = mix(clumps, ropes * 0.75 + clumps * 0.4, tall());
	strands = mix(strands, ropes * 0.75 + strands * 0.4, tall());
	float mass = masses(vec2(breadth_m, age));
	float body = relief_m();
	float value = mix(strands, clumps, full) * 1.1 + (broad - 0.5) * 0.6 + (mass - 0.5) * min(body * 2.0, 0.5);
	// Falling water turns white by itself, the deeper the later, but never waits for the foot.
	float onset = (texture(pattern, vec2(breadth_m * 0.45, 0.37)).r - 0.5) * 0.9;
	float churned = smoothstep(0.05, 0.7 + 0.7 * surface_state.z, drop_m * (1.0 + onset));
	float level = mix(0.75, 0.06, churned);
	// Down a tall fall it closes into one white body; between two whites only their tone still tells the clumps.
	float white = smoothstep(level, level + 0.34, value + 0.5 * smoothstep(6.0, 14.0, drop_m));
	// White on its way into the water as it stands there, heaving.
	float over = clear_m - surface_offset(world_position.xz, TIME);
	float foot = (1.0 - smoothstep(0.05, 0.9, over + (value - 0.4) * 0.9)) * opaque;
	float falling_cover = max(white, foot);
	float falling_tone = max(white * smoothstep(level - 0.1, level + 0.65, value + 0.12), foot * 0.95)
			* (0.72 + 0.56 * texture(foam_bubbles, vec2(breadth_m * 0.9, age * 3.2)).r);
	// Torn white where a rock stands in the way, and trailing below it.
	float trail = smoothstep(0.75 - 0.6 * struck, 0.95 - 0.6 * struck, value) * smoothstep(0.0, 0.3, struck)
			* smoothstep(0.0, 0.5, fallen());
	cover = max(mix(foam.x, falling_cover, opaque), trail);
	tone = max(mix(foam.y, falling_tone, opaque), trail * 0.9);
	glow = 0.22 * opaque;
	// Between its white it is churned water, paler the farther it fell.
	vec3 churning = mix(churned_color, foam_shade * 1.45, 0.75 * smoothstep(1.0, 8.0, drop_m));
	lit = mix(lit, mix(pouring_color, churning, churned), covered);

	// The relief of the masses, sloped across the fall and down it.
	vec3 dpx = dFdx(VERTEX);
	vec3 dpy = dFdy(VERTEX);
	vec3 r1 = cross(dpy, shading);
	vec3 r2 = cross(shading, dpx);
	float det = dot(dpx, r1);
	float area = sign(det) / max(abs(det), 1.0e-9);
	vec3 across_slope = (dFdx(breadth_m) * r1 + dFdy(breadth_m) * r2) * area;
	vec3 down_slope = (dFdx(age_s) * r1 + dFdy(age_s) * r2) * area;
	shading = normalize(shading - across_slope * (masses(vec2(breadth_m + 0.1, age)) - mass) * body / 0.1
			- down_slope * (masses(vec2(breadth_m, age + 0.04)) - mass) * body / 0.04);
	// Foam scatters light from every side: lit as if it faced the sky.
	shading = normalize(mix(shading, (VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz, foot));
	// Whole from rock to rock; once in the water below it is that water.
	float alpha = clamp(thickness_m / WHOLE_M, 0.0, 1.0) * mix(over_lip(), smoothstep(0.0, 0.04, depth_m), opaque)
			* domain_fade();
	// It goes into the white water below strand by strand.
	alpha *= mix(1.0, smoothstep(-0.12, -0.04, over + (value - 0.4) * 0.1), falling);
	// Its sides fray, the more the farther it fell.
	float side_m = COLOR.b * 2.0;
	float frayed = min(0.05 * drop_m, 0.45) * (1.0 - clamp(mix(value, ropes * 1.6, 0.5), 0.0, 1.0));
	alpha *= mix(1.0, smoothstep(0.0, 0.5, side_m - frayed), smoothstep(0.3, 2.0, drop_m));
#else
	// No shore fade near the lip, or the crest rock draws a line across it, nor where it is white all over.
	float whole = max(smoothstep(-0.3, -0.1, past_m), smoothstep(0.85, 1.0, field.b));
	float alpha = domain_fade() * (1.0 - COLOR.g) * mix(clamp(depth_m / WHOLE_M, 0.0, 1.0), over_lip(), smoothstep(-0.5, -0.1, past_m))
			* max(smoothstep(0.0, shore_soft_m, thickness), whole);
#endif
	NORMAL = shading;
	ALBEDO = mix(lit, mix(foam_shade, foam_color, tone), cover);
	// Light passing through a falling sheet keeps its shaded side from turning grey.
	EMISSION = through * (1.0 - cover) + foam_shade * cover * glow * daylight;
	ROUGHNESS = mix(finish.x, 1.0, cover);
	SPECULAR = finish.y * (1.0 - cover);
	ALPHA = alpha;
	// No depth where there is no water.
	if (alpha < 0.004) {
		discard;
	}
#ifdef FLOW_HOST_FINISH
	FLOW_HOST_FINISH
#endif
}
