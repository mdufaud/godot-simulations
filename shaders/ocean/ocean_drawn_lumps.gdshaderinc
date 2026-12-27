// Heaps of tumbling foam, read by the mesh and by the paint. The host provides ocean_value_noise().
uniform sampler2D foam_billow : filter_linear_mipmap_anisotropic, repeat_enable;

const mat2 DRAWN_TURN = mat2(vec2(0.8, 0.6), vec2(-0.6, 0.8));
const float DRAWN_LUMPS_MEAN = 0.45;

const float HEX_CONTRAST = 0.6;
const float HEX_SHARPNESS = 7.0;

// A tile drawn from its own place and angle at every node of a triangle grid, so that it never repeats:
// "Practical Real-Time Hex-Tiling", Mikkelsen 2022, after his hextile-demo (MIT).
vec2 hex_turned(vec2 v, float angle) {
	return vec2(cos(angle) * v.x + sin(angle) * v.y, cos(angle) * v.y - sin(angle) * v.x);
}

vec4 hex_tiled(sampler2D tile, vec2 st, vec2 dx, vec2 dy) {
	vec2 grid = st * 3.4641016;
	vec2 skewed = vec2(grid.x - 0.57735027 * grid.y, 1.15470054 * grid.y);
	vec2 base = floor(skewed);
	vec3 part = vec3(fract(skewed), 0.0);
	part.z = 1.0 - part.x - part.y;
	float s = step(0.0, -part.z);
	float s2 = 2.0 * s - 1.0;
	vec3 near = pow(max(vec3(-part.z * s2, s - part.y * s2, s - part.x * s2), 0.0), vec3(HEX_SHARPNESS));
	near /= near.x + near.y + near.z;
	vec2 nodes[3] = vec2[3](base + vec2(s, s), base + vec2(s, 1.0 - s), base + vec2(1.0 - s, s));
	vec4 sum = vec4(0.0);
	float total = 0.0;
	for (int i = 0; i < 3; i++) {
		if (near[i] < 0.01) {
			continue;
		}
		vec2 node = nodes[i];
		vec2 center = vec2(node.x + 0.5 * node.y, node.y / 1.15470054) / 3.4641016;
		float angle = 6.2831853 * drawn_hash(node + 0.5);
		vec2 from = vec2(drawn_hash(node + 17.3), drawn_hash(node + 41.7));
		vec4 value = textureGrad(tile, hex_turned(st - center, angle) + center + from,
			hex_turned(dx, angle), hex_turned(dy, angle));
		float weight = near[i] * mix(1.0, value.r, HEX_CONTRAST);
		sum += value * weight;
		total += weight;
	}
	return sum / max(total, 1e-5);
}

// One pattern seen through two overlapping time windows, each drawn anew while it weighs nothing.
struct DrawnTurn {
	vec2 a;
	vec2 b;
	vec2 weights;
};

// Tumbling foam as in Swash (Zicore, MIT) after the flow maps of Vlachos 2010: it goes along at `velocity`
// for one `period`, then other foam has taken its place. The weights keep the contrast, not the sum.
DrawnTurn drawn_turn(vec2 p, vec2 velocity, float now, float period) {
	float t = now / period;
	float a = fract(t) - 0.5;
	float b = fract(t + 0.5) - 0.5;
	float share = smoothstep(0.0, 0.5, abs(a));
	DrawnTurn turn;
	turn.a = p - a * period * velocity + 31.0 * fract(floor(t) * vec2(0.618034, 0.754878));
	turn.b = p - b * period * velocity + 47.0 * fract(floor(t + 0.5) * vec2(0.414214, 0.569840)) + 71.0;
	turn.weights = normalize(vec2(1.0 - share, share));
	return turn;
}

// The roller near the sand, in the world, and the open breaker, whose heaps are its own size and place.
struct DrawnTurns {
	DrawnTurn near;
	DrawnTurn far;
};

DrawnTurns drawn_turns(vec2 world, vec2 heading, float front_speed, vec2 roll, float sea_speed, float now) {
	DrawnTurns turns;
	turns.near = drawn_turn(world, heading * 1.22 * front_speed, now, 0.9);
	turns.far = drawn_turn(roll / drawn_params[4].x, vec2(0.0, 0.22 * sea_speed / drawn_params[4].x), now, 1.3);
	return turns;
}

// Cauliflower heaps 15 to 60 cm across, 0..1.
// `boil` is the share of the eddies as large as the wave, that show from far above.
float drawn_lumps_at(vec2 p, vec2 dx, vec2 dy, float boil) {
	p += (vec2(ocean_value_noise(p * 0.45), ocean_value_noise(p * 0.45 + 19.0)) - 0.5) * 0.5;
	float large = boil > 0.0 ? hex_tiled(foam_billow, p / 7.6 + 0.63, dx / 7.6, dy / 7.6).r : 0.0;
	return boil * large + (1.0 - boil) * (hex_tiled(foam_billow, p / 2.3, dx / 2.3, dy / 2.3).r * 0.7
		+ hex_tiled(foam_billow, DRAWN_TURN * p / 0.93 + 0.31, DRAWN_TURN * dx / 0.93, DRAWN_TURN * dy / 0.93).r * 0.3);
}

float drawn_lumps_of(DrawnTurn turn, vec2 offset, vec2 dx, vec2 dy, float boil) {
	return DRAWN_LUMPS_MEAN + dot(turn.weights, vec2(drawn_lumps_at(turn.a + offset, dx, dy, boil),
		drawn_lumps_at(turn.b + offset, dx, dy, boil)) - DRAWN_LUMPS_MEAN);
}

// `big` is the share of the open breaker. `near_offset` and `far_offset` look aside, towards the sun.
float drawn_lumps(DrawnTurns turns, float big, vec2 near_offset, vec2 near_dx, vec2 near_dy,
		vec2 far_offset, vec2 far_dx, vec2 far_dy) {
	float scale = 1.0 / drawn_params[4].x;
	float near = big < 1.0 ? drawn_lumps_of(turns.near, near_offset, near_dx, near_dy, 0.0) : 0.0;
	float far = big > 0.0 ? drawn_lumps_of(turns.far, far_offset * scale, far_dx * scale, far_dy * scale, 0.5) : 0.0;
	return mix(near, far, big);
}

// How much of the surface is a tumbling heap here, the same for the mesh and for the paint. Where the drawn
// wave rules (`sea`) only its roller tumbles: the foam behind it stays with the water.
float drawn_heaped(float cover, float age, float roller, float sea) {
	return mix(smoothstep(0.08, 0.45, cover) * drawn_tumbling(age), smoothstep(0.0, 0.3, roller), sea);
}
