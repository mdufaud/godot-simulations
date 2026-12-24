shader_type particles;
render_mode disable_velocity;

uniform vec3 points[64];
uniform int point_count;
uniform vec3 forward;
uniform float strength;
// Size of the mist, 1 at the foot of a small fall.
uniform float plume = 1.0;
uniform float level;
uniform int splashes;

float draw(inout uint seed) {
	seed = seed * 1664525u + 1013904223u;
	return float(seed >> 8u) / 16777216.0;
}

// COLOR.r: height of the water it left. COLOR.g: its plume. CUSTOM: age in seconds, kind (0 splash, 1 mist), share of life, own random.
void process() {
	uint seed = RANDOM_SEED + uint(INDEX) * 7919u + uint(TIME * 1000.0);
	float kind = int(INDEX) < splashes ? 0.0 : 1.0;
	float life = kind == 0.0 ? 0.5 : 2.4 * sqrt(plume);
	COLOR = vec4(level, plume, 0.0, 1.0);
	if (RESTART) {
		CUSTOM = vec4(-draw(seed) * life, kind, 0.0, draw(seed));
		TRANSFORM[3].xyz = vec3(0.0, -1000.0, 0.0);
		VELOCITY = vec3(0.0);
	}
	float age = CUSTOM.x + DELTA;
	life *= 0.7 + 0.6 * CUSTOM.w;
	if (age >= life || (CUSTOM.x < 0.0 && age >= 0.0)) {
		age = 0.0;
		float along = draw(seed) * float(point_count - 1);
		int i = min(int(along), point_count - 2);
		vec3 a = points[i];
		vec3 b = points[i + 1];
		// Points far apart belong to different rocks: no spray hangs between them.
		vec3 at = distance(a, b) < 0.6 ? mix(a, b, fract(along)) : a;
		vec3 side = vec3(-forward.z, 0.0, forward.x);
		float spread = draw(seed) - 0.5;
		// Splashes start over a band, or they line up as beads along the foot.
		TRANSFORM[3].xyz = at + forward * (draw(seed) * (kind == 0.0 ? 0.9 : 0.3) - 0.05) + side * spread * 0.4;
		float up = draw(seed);
		float ahead = draw(seed);
		if (kind == 0.0) {
			VELOCITY = forward * (0.2 + 0.7 * ahead) + side * spread * 0.7 + vec3(0.0, (0.5 + 0.9 * up) * strength, 0.0);
		} else {
			VELOCITY = (forward * (0.1 + 0.5 * ahead) + side * spread * 0.5 + vec3(0.0, (0.2 + 0.5 * up) * strength, 0.0)) * plume;
		}
		CUSTOM.w = draw(seed);
	}
	if (age >= 0.0) {
		VELOCITY.y -= (kind == 0.0 ? 3.5 : 0.05) * DELTA;
		TRANSFORM[3].xyz += VELOCITY * DELTA;
	}
	CUSTOM.x = age;
	CUSTOM.z = clamp(age / life, 0.0, 1.0);
}
