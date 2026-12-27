// Look of the foam of the drawn waves: one field, one threshold. The lace belongs to the water, carried in
// two phases that start anew in turn; the tumbling front takes the same field smaller and ever renewed.
// The host provides ocean_drawn_lumps, foam_field(), foam_shape(), foam_heap() and ocean_value_noise().
uniform sampler2D foam_holes : filter_linear_mipmap_anisotropic, repeat_enable;

// (age at which the foam here opens into a hole, evenly spread over 0..1; its change per metre).
// Two turned tiles hide the repeat.
vec2 foam_hole_birth(vec2 p, vec2 dx, vec2 dy) {
	p += (vec2(ocean_value_noise(p / 13.0), ocean_value_noise(p / 13.0 + 31.0)) - 0.5) * 3.0;
	// Bubble holes are never circles: bend their outlines at two sizes.
	p += (vec2(ocean_value_noise(p * 1.4), ocean_value_noise(p * 1.4 + 11.0)) - 0.5) * 0.3
		+ (vec2(ocean_value_noise(p * 4.5 + 3.0), ocean_value_noise(p * 4.5 + 23.0)) - 0.5) * 0.07;
	vec2 a = textureGrad(foam_holes, p / 32.0, dx / 32.0, dy / 32.0).rg;
	vec2 b = textureGrad(foam_holes, DRAWN_TURN * p / 32.0 + 0.37, DRAWN_TURN * dx / 32.0, DRAWN_TURN * dy / 32.0).rg;
	return mix(a, b, smoothstep(0.44, 0.56, ocean_value_noise(p / 7.0 + 5.0)));
}

struct DrawnFoam {
	float opacity;
	vec3 tone;
	vec2 relief;
};

struct DrawnFoamInput {
	// Where the lace comes from in each phase, and the share of the second.
	vec2 lace_a;
	vec2 lace_b;
	float share_b;
	DrawnTurns turns;
	vec2 dx;
	vec2 dy;
	// Those of the tumbling foam: down the slope near the sand, on the breaker further out.
	vec2 slope_dx;
	vec2 slope_dy;
	vec2 roll_dx;
	vec2 roll_dy;
	float cover;
	float age;
	float heaped;
	float water_depth;
	float pixel_m;
	float distance_m;
	// Towards the sun, in the (lane, ahead) frame of the front and in the world.
	vec2 sun_roll;
	vec2 sun_world;
	float big;
	// Height on the front of the breaker, 0 at its foot: the roll shades its own belly.
	float lifted;
};

// Heaps shaded by a second reading of them towards the sun.
uniform bool foam_sun_lumps = true;
const float DRAWN_TURN_SCALE = 2.4;
// Foam left on salt water loses its area by e in this time: Monahan and Zietlow 1969.
const float FOAM_DECAY_S = 3.85;

struct DrawnLace {
	// foam_field() and foam_hole_birth(), both as departures from their mean.
	vec3 field;
	vec2 hole;
};

void drawn_lace_add(inout DrawnLace lace, float share, vec2 p, vec2 dx, vec2 dy, float young, float pixel_m) {
	if (share < 0.01) {
		return;
	}
	vec3 field = foam_field(p, dx, dy, young, pixel_m);
	vec2 hole = foam_hole_birth(p, dx, dy);
	lace.field += share * vec3(field.x, share * field.y, field.z - 1.0);
	lace.hole += share * vec2(hole.x - 0.5, share * hole.y);
}

DrawnFoam drawn_foam_look(DrawnFoamInput f) {
	DrawnFoam foam;
	float young = drawn_young(f.age);
	float sharp = 1.0 - smoothstep(0.2, 0.8, f.pixel_m);
	// Patterns are mixed before the threshold, at equal contrast: never two foams one over the other.
	vec2 phases = vec2(1.0 - f.share_b, f.share_b);
	float alike = exp(-pow(length(f.lace_a - f.lace_b) / 0.112, 1.3));
	phases /= sqrt(dot(phases, phases) + 2.0 * alike * phases.x * phases.y);
	vec2 parts = normalize(vec2(1.0 - f.heaped, f.heaped));
	DrawnLace lace = DrawnLace(vec3(0.0), vec2(0.0));
	drawn_lace_add(lace, parts.x * phases.x, f.lace_a, f.dx, f.dy, young, f.pixel_m);
	drawn_lace_add(lace, parts.x * phases.y, f.lace_b, f.dx, f.dy, young, f.pixel_m);
	if (f.heaped > 0.01) {
		float scale = drawn_params[4].x;
		vec2 dx = mix(f.slope_dx, f.roll_dx / scale, f.big) * DRAWN_TURN_SCALE;
		vec2 dy = mix(f.slope_dy, f.roll_dy / scale, f.big) * DRAWN_TURN_SCALE;
		bool far = f.big > 0.5;
		DrawnTurn turn = far ? f.turns.far : f.turns.near;
		float pixel = f.pixel_m * DRAWN_TURN_SCALE / mix(1.0, scale, f.big);
		float seen = smoothstep(0.0, 0.25, abs(f.big - 0.5)) * parts.y;
		drawn_lace_add(lace, seen * turn.weights.x, turn.a * DRAWN_TURN_SCALE, dx, dy, young, pixel);
		drawn_lace_add(lace, seen * turn.weights.y, turn.b * DRAWN_TURN_SCALE, dx, dy, young, pixel);
	}
	lace.field.z += 1.0;
	vec2 shape = foam_shape(f.cover * (1.0 - f.age) * (1.0 - 0.2 * smoothstep(0.06, 0.4, f.age)), young, lace.field);
	float seconds = f.age * mix(drawn_params[3].x, drawn_params[3].y, 0.5);
	// Thick rafts outlive the thin foam between them.
	float level = 1.0 - exp(-seconds / FOAM_DECAY_S) + (1.0 - f.cover) * 0.45
		- 0.9 * lace.field.x * smoothstep(0.05, 0.3, f.age);
	float solid = mix(smoothstep(-0.16, 0.1, (lace.hole.x + 0.5 - level) / clamp(lace.hole.y, 0.6, 8.0)),
		1.0 - clamp(level, 0.0, 1.0), smoothstep(0.5, 1.5, f.pixel_m * lace.hole.y));
	vec2 grain_at = f.share_b > 0.5 ? f.lace_b : f.lace_a;
	float grain = (ocean_value_noise(grain_at * 58.0) * 0.6 + ocean_value_noise(grain_at * 31.0 + 7.0) * 0.4 - 0.5)
		* (1.0 - smoothstep(4.0, 6.0, f.distance_m)) * (1.0 - smoothstep(0.02, 0.05, length(f.dx)))
		* (1.0 - f.heaped) * abs(2.0 * f.share_b - 1.0);
	float thickness = shape.x * mix(mix(0.12, 0.03, smoothstep(0.2, 0.6, f.age)), 1.0, solid) * mix(0.8, 1.3, young)
		* mix(0.7, 1.0, smoothstep(0.02, 0.15, f.water_depth));
	foam.tone = vec3(mix(0.8, 1.03, smoothstep(0.1, 1.0, shape.y)) * (1.0 + grain * 0.22));
	foam.relief = vec2(0.0);
	if (f.heaped > 0.01) {
		float lumps = drawn_lumps(f.turns, f.big, vec2(0.0), f.slope_dx, f.slope_dy, vec2(0.0), f.roll_dx, f.roll_dy);
		float towards_sun = foam_sun_lumps ? drawn_lumps(f.turns, f.big, f.sun_world * 0.08, f.slope_dx, f.slope_dy, f.sun_roll * 0.2, f.roll_dx, f.roll_dy) : lumps;
		float detail = clamp(lace.field.z * 0.5, 0.0, 1.0);
		// Froth is white wherever there is any: only the pits between heaps are dark, and they open onto water.
		float body = smoothstep(0.1, 0.6, lumps + f.cover * 1.3 - 1.15) * mix(0.8, 2.0, smoothstep(0.1, 0.6, lumps))
			* mix(0.3, 1.7, detail);
		float lit = smoothstep(0.12, 0.75, lumps * 0.6 + clamp(0.5 + (lumps - towards_sun) * 2.2, 0.0, 1.0) * 0.4);
		// Where the heaps thin out at the front, the lace goes on to the toe.
		body = max(body, 0.8 * thickness * (1.0 - smoothstep(0.35, 0.9, f.cover)));
		thickness = mix(thickness, body, f.heaped);
		foam.tone = mix(foam.tone, mix(vec3(0.66, 0.74, 0.80), vec3(1.04), lit * mix(0.5, 1.0, f.lifted))
			* mix(0.84, 1.1, detail), f.heaped);
		foam.relief = -f.sun_world * clamp((lumps - towards_sun) * 0.8, -0.2, 0.2) * f.heaped * sharp
			* (1.0 - smoothstep(0.08, 0.4, f.pixel_m));
	}
	foam.opacity = 1.0 - exp(-2.2 * max(thickness * (1.0 + grain * 0.35), 0.0));
	return foam;
}
