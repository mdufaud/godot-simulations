// Hand-drawn wave train: the one owner of where a front is, how fast, how high, and of what it paints.
// The host declares
//   sampler2D drawn_profile   column s/H, row age; (dx/H, dy/H, foam, roller)
//   sampler2D drawn_travel    three blocks side by side: (arrival s, still depth m, heading), (lane m, open share, highest wave here in m of open sea height, swell height here over that of the open sea), (highest wave for the small waves of the train; past this square, over drawn_params[2].y metres: open share, arrival s, heading z)
//   vec4 drawn_params[5]      see OceanSurfConfig.pack()
//   vec4 drawn_waves[DRAWN_TRAIN]   (jitter s, open sea height m, seed, 1 for a small wave); wave i starts at i periods, for ever
#define DRAWN_TRAIN 32
// Waves that can reach one place at one time: the last front, one behind it, two ahead of it.
#define DRAWN_NEAR 4
// Height over depth of a wave that no longer breaks: Dally, Dean and Dalrymple 1985.
#define DRAWN_STABLE 0.5
#define DRAWN_SLIDE_M_S 2.5
// Share of the open sea height between no foam and all of it.
const vec2 DRAWN_FOAM_OPEN = vec2(0.6, 0.9);
#define DRAWN_S_MIN -20.0
#define DRAWN_S_SPAN 30.0
// Texels of the profile where the tip of the folding lip lies, ages 0.48 to 0.72.
const float DRAWN_TIPS[4] = float[4](
	360.0 / 511.0 * DRAWN_S_SPAN + DRAWN_S_MIN, 361.0 / 511.0 * DRAWN_S_SPAN + DRAWN_S_MIN,
	362.0 / 511.0 * DRAWN_S_SPAN + DRAWN_S_MIN, 367.0 / 511.0 * DRAWN_S_SPAN + DRAWN_S_MIN);

float drawn_hash(vec2 p) {
	vec3 q = fract(vec3(p.xyx) * 0.1031);
	q += dot(q, q.yzx + 33.33);
	return fract((q.x + q.y) * q.z);
}

float drawn_noise(vec2 p) {
	vec2 cell = floor(p);
	vec2 f = fract(p);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(drawn_hash(cell), drawn_hash(cell + vec2(1.0, 0.0)), f.x),
		mix(drawn_hash(cell + vec2(0.0, 1.0)), drawn_hash(cell + vec2(1.0)), f.x), f.y);
}

// Share of a foam of this age (0..1) that is still thrown, thick and tumbling.
float drawn_young(float foam_age) {
	return 1.0 - smoothstep(0.06, 0.32, foam_age);
}

// Share of the foam that a roller is making new here: what lies behind it only ages.
float drawn_renewed(float roller) {
	return smoothstep(0.08, 0.45, roller);
}

// Foam tumbles as long as the front that made it is there, a second at most; then it is lace on the water.
float drawn_tumbling(float age) {
	return 1.0 - smoothstep(0.04, 0.2, age);
}

struct DrawnField {
	float arrival;
	float depth;
	vec2 heading;
	// Metres along the crest, followed from the open sea: it bends with the fronts.
	float lane;
	float open;
};

float drawn_speed(float depth) {
	// OceanSurfConfig.speed_m_s().
	float deep = max(depth, 0.0) + drawn_params[0].y;
	float x = 6.2831853 / drawn_params[4].y * sqrt(deep / 9.81);
	return drawn_params[0].x * sqrt(9.81 * deep) / (1.0 + 0.21 * x * x * x);
}

vec2 drawn_uv(vec2 p) {
	float texel = 0.5 / float(textureSize(drawn_travel, 0).y);
	return clamp(p / drawn_params[0].z + 0.5, vec2(texel), vec2(1.0 - texel));
}

// One of the three blocks of the travel map at `uv` of the map.
vec4 drawn_block(vec2 uv, float block) {
	return textureLod(drawn_travel, vec2((uv.x + block) / 3.0, uv.y), 0.0);
}

bool drawn_outside(vec2 p) {
	return max(abs(p.x), abs(p.y)) > 0.5 * drawn_params[0].z - 1.0;
}

// (open share, arrival s, heading) of the wide map. Past it the sea goes on as one plane swell.
vec4 drawn_far(vec2 p, float depth) {
	float texel = 0.5 / float(textureSize(drawn_travel, 0).y);
	vec2 uv = clamp(p / drawn_params[2].y + 0.5, vec2(texel), vec2(1.0 - texel));
	vec3 far = drawn_block(uv, 2.0).yzw;
	far.y += dot(p - (uv - 0.5) * drawn_params[2].y, drawn_params[4].zw) / drawn_speed(depth);
	return vec4(far.xy, sqrt(max(1.0 - far.z * far.z, 0.0)), far.z);
}

// Whether a front may be white here: what finds its way behind land comes without foam, and makes none.
float drawn_foams(vec2 p, float depth) {
	return smoothstep(DRAWN_FOAM_OPEN.x, DRAWN_FOAM_OPEN.y, drawn_far(p, depth).x);
}

// (arrival s, still depth m, heading).
vec4 drawn_due(vec2 p) {
	vec4 due = drawn_block(drawn_uv(p), 0.0);
	if (drawn_outside(p)) {
		vec4 far = drawn_far(p, due.y);
		due = vec4(far.y, due.y, far.zw);
	}
	return due;
}

DrawnField drawn_field(vec2 p) {
	vec4 due = drawn_due(p);
	vec2 uv = drawn_uv(p);
	vec4 far = drawn_block(uv, 1.0);
	DrawnField field;
	field.arrival = due.x;
	field.depth = due.y;
	field.heading = normalize(due.zw + vec2(1e-6, 0.0));
	vec2 swell = drawn_params[4].zw;
	field.lane = far.x + dot(p - (uv - 0.5) * drawn_params[0].z, vec2(-swell.y, swell.x));
	field.open = clamp(drawn_outside(p) ? drawn_far(p, due.y).x : far.y, 0.0, 1.0);
	return field;
}

// (metres of `p` ahead of the front that set out `since` ago; at that front: the highest wave, still depth, swell).
// Age and size belong to the front: read under each point, a foot over a slope breaks before its crest.
vec4 drawn_front(DrawnField field, vec2 p, float since, bool small) {
	vec2 front = vec2(drawn_speed(field.depth) * (field.arrival - since), field.depth);
	for (int i = 0; i < 2; i++) {
		vec2 due = drawn_due(p - field.heading * front.x).xy;
		front = vec2(front.x + drawn_speed(due.y) * (due.x - since), due.y);
	}
	vec2 uv = drawn_uv(p - field.heading * front.x);
	vec2 far = drawn_block(uv, 1.0).zw;
	if (small) {
		far.x = drawn_block(uv, 2.0).x;
	}
	return vec4(front.x, far.x, front.y, far.y);
}

// How late this part of a crest runs, in seconds.
float drawn_delay(float lane, float seed) {
	return (drawn_noise(vec2(lane / 47.0 + seed, seed * 3.7)) - 0.5) * drawn_params[1].w
		+ (drawn_noise(vec2(lane / 9.0 - seed, seed)) - 0.5) * drawn_params[3].w;
}

// Full stretches of crest between lower ones, the same from the open sea to the sand: what breaks was
// already the highest part of the swell. They slide along the crest as it comes in, like the groups of a
// short-crested sea: the end of a roller peels aside instead of running straight in.
float drawn_strength(float lane, float arrival, float seed) {
	lane += arrival * (fract(seed * 1.7) < 0.5 ? DRAWN_SLIDE_M_S : -DRAWN_SLIDE_M_S);
	float stretch = drawn_noise(vec2(lane / drawn_params[0].w + seed * 7.3, seed * 1.9));
	float group = drawn_noise(vec2(lane / (4.0 * drawn_params[0].w) - seed * 3.1, seed * 5.3));
	return mix(0.35, 1.0, smoothstep(0.3, 0.6, stretch)) * (0.75 + 0.25 * group);
}

// Surface of a swell of unit height long before it breaks, `due` seconds ahead of its crest: as wide as
// the sea between two crests, and with a trough.
float drawn_swell(float due) {
	float phase = abs(due) / drawn_params[4].y;
	float crest = phase < 0.5 ? cos(3.14159265 * phase) : 0.0;
	return crest * crest - 0.45 * max(1.0 - phase, 0.0);
}

// Start in seconds, height, seed of wave `index` of the endless train.
vec4 drawn_wave(int index) {
	vec4 wave = drawn_waves[((index % DRAWN_TRAIN) + DRAWN_TRAIN) % DRAWN_TRAIN];
	return vec4(wave.x + float(index) * drawn_params[4].y, wave.yzw);
}

// Last wave whose front is due at a place by `since_start`, jitter and delay aside.
int drawn_latest(float since_start) {
	return int(floor(since_start / drawn_params[4].y));
}

// Age of the cross-section against 2.4 times the highest wave a place carries over this one.
float drawn_age(float r) {
	float age = mix(1.0, 0.9, smoothstep(0.0, 0.45, r));
	age = mix(age, 0.85, clamp((r - 0.45) / 0.55, 0.0, 1.0));
	age = mix(age, 0.70, clamp((r - 1.0) / 0.65, 0.0, 1.0));
	age = mix(age, 0.60, clamp((r - 1.65) / 0.35, 0.0, 1.0));
	age = mix(age, 0.50, clamp((r - 2.0) / 0.4, 0.0, 1.0));
	age = mix(age, 0.35, clamp((r - 2.4) / 0.7, 0.0, 1.0));
	age = mix(age, 0.20, clamp((r - 3.1) / 1.6, 0.0, 1.0));
	return age;
}

struct DrawnPoint {
	DrawnField field;
	vec2 shift;
	float height;
	float foam;
	float roller;
	float crest;
	// Age and height in metres of the wave that breaks here.
	float age;
	float size;
	// Place on the nearest front: along the crest, ahead of the front.
	vec2 roll;
};

vec4 drawn_section(float u, float age) {
	return textureLod(drawn_profile, vec2(((clamp(u, DRAWN_S_MIN, DRAWN_S_MIN + DRAWN_S_SPAN) - DRAWN_S_MIN)
		/ DRAWN_S_SPAN * 511.0 + 0.5) / 512.0, (age * 127.0 + 0.5) / 128.0), 0.0);
}

// Column of the cross-section that the wave has pushed to `seen`. The section folds: halve, never iterate.
float drawn_unshifted(float seen, float age, float share) {
	// The profile moves its columns by -1.30 to 1.92 wave heights.
	float low = seen - 1.93 * share;
	float high = seen + 1.31 * share;
	// Where the lip folds over, several columns are seen at one place: the first is the highest, on this side of the tip.
	if (age > 0.48 && age < 0.72) {
		for (int i = 0; i < 4; i++) {
			float tip = DRAWN_TIPS[i];
			if (tip > low && tip < high) {
				if (tip + drawn_section(tip, age).r * share < seen) {
					low = tip;
				} else {
					high = tip;
				}
			}
		}
	}
	for (int i = 0; i < 8; i++) {
		float middle = 0.5 * (low + high);
		if (middle + drawn_section(middle, age).r * share < seen) {
			low = middle;
		} else {
			high = middle;
		}
	}
	return 0.5 * (low + high);
}

DrawnPoint drawn_point(vec2 p, float now, bool seen) {
	DrawnPoint result;
	DrawnField field = drawn_field(p);
	result.field = field;
	result.shift = vec2(0.0);
	result.height = 0.0;
	result.foam = 0.0;
	result.roller = 0.0;
	result.crest = 0.0;
	result.age = 0.0;
	result.size = 0.0;
	result.roll = vec2(field.lane, 0.0);
	float nearest = 1e9;
	// A crest tears unevenly: without this the foam it leaves ends in straight sides.
	float ragged = drawn_noise(p / 6.0) * 0.6 + drawn_noise(p / 2.1 + 7.0) * 0.4 - 0.5;
	float foams = drawn_foams(p, field.depth);
	int latest = drawn_latest(now - field.arrival);
	for (int i = 0; i < DRAWN_NEAR; i++) {
		vec4 wave = drawn_wave(latest + 2 - i);
		float seed = wave.z;
		float since = now - wave.x - drawn_delay(field.lane, seed);
		// A swell is flat one period away from its crest, and its cross-section ends before that.
		if (abs(field.arrival - since) >= drawn_params[4].y) {
			continue;
		}
		vec4 front = drawn_front(field, p, since, wave.w > 0.5);
		float s = front.x;
		if (abs(s) < nearest) {
			nearest = abs(s);
			result.roll = vec2(field.lane + seed * 7.0, s);
		}
		float strength = drawn_strength(field.lane, field.arrival, seed);
		float full = wave.y * front.w * strength * field.open;
		// Lower and later parts of a crest break after the others, but the whole crest pulls them along.
		float peel = drawn_noise(vec2(field.lane / 21.0 + seed * 2.1, 5.0))
			+ 0.3 * drawn_noise(vec2(field.lane / 5.0 - seed, 11.0)) - 0.65;
		// Each part of a crest breaks where its own height is more than the place carries: a low one goes on whole.
		float ratio = 2.4 * front.y / max(wave.y * strength * field.open, 0.05) * clamp(1.0 + 0.6 * peel, 0.85, 1.2);
		// Past 0.87 the profile drifts back and pops; the solver owns the wave by then.
		float age = min(drawn_age(ratio), 0.87);
		float cap = mix(mix(drawn_params[1].x, drawn_params[1].y, smoothstep(0.55, 0.85, age)),
			drawn_params[1].z, smoothstep(1.1, 1.9, ratio)) * front.y * front.w;
		float height = min(full, cap);
		// A weak stretch of crest is lower, not narrower.
		float width = max(min(wave.y * front.w, cap), 0.05);
		float standing = smoothstep(0.22, 0.42, age);
		result.height += drawn_swell(field.arrival - since) * height * (1.0 - standing);
		float u = s / width;
		if (u > DRAWN_S_MIN + DRAWN_S_SPAN || u < DRAWN_S_MIN) {
			continue;
		}
		if (seen) {
			u = drawn_unshifted(u, age, height * standing / width);
			if (abs(s) <= nearest) {
				result.roll.y = u * width;
			}
		}
		vec4 profile = drawn_section(u, age);
		result.shift += field.heading * profile.r * height * standing;
		result.height += profile.g * height * standing;
		float solid = smoothstep(0.15, 0.4, height * (1.0 + ragged));
		// A broken wave stops breaking once it is lower than the stable share of the depth.
		float breaking = mix(1.0, smoothstep(0.3 * DRAWN_STABLE, 0.7 * DRAWN_STABLE, height * (1.0 + ragged) / max(front.z, 0.05)),
			smoothstep(0.7, 0.8, age));
		// Where a crest has only begun to break, or hardly does, its foam is torn: the end of a roller frays out.
		breaking *= foams * (1.0 - smoothstep(1.75, 2.35, ratio * (1.0 - 0.4 * ragged)));
		result.foam = max(result.foam, profile.b * solid * breaking);
		float roller = profile.a * solid * breaking;
		if (roller > result.roller) {
			result.roller = roller;
			result.age = age;
			result.size = height;
		}
		result.crest = max(result.crest, profile.g * smoothstep(0.3, 0.55, age)
			* (1.0 - smoothstep(0.62, 0.75, age)) * smoothstep(0.3, 0.8, height));
	}
	return result;
}

// The wave carried by the water that rests at `p`.
DrawnPoint drawn_eval(vec2 p, float now) {
	return drawn_point(p, now, false);
}

// The wave as it is seen at `world`, where the water has already moved.
DrawnPoint drawn_at_world(vec2 world, float now) {
	return drawn_point(world, now, true);
}
