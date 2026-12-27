shader_type particles;
render_mode disable_velocity, disable_force;

// White water thrown by a breaking front. Instance transform = (velocity, (size, age, seed), (dir, opacity), position).
#define BILLOW 0
#define DROP 1
#define MIST 2
#define TRIES 7
// The toe of a broken cross-section runs this many heights ahead of its front.
#define TOE_AHEAD 3.0

uniform int kind = 0;
uniform float sim_time;
uniform float step_s;
uniform vec4 spawn_area;
uniform vec2 wind_m_s;
uniform sampler2D drawn_profile : filter_linear, repeat_disable;
uniform sampler2D drawn_travel : filter_linear, repeat_disable;
uniform vec4 drawn_params[5];
uniform vec4 drawn_waves[32];
uniform sampler2D shore_breaker : filter_linear, repeat_disable;
uniform sampler2D swe_foam : filter_linear, repeat_disable;
uniform float shore_domain = 256.0;
uniform vec4 impacts[64];
uniform float impact_arrivals[64];
uniform int impact_count = 0;
#include "res://shaders/ocean/ocean_drawn_wave.gdshaderinc"

float rand(inout uint state) {
	state = state * 747796405u + 2891336453u;
	uint word = ((state >> ((state >> 28u) + 4u)) ^ state) * 277803737u;
	return float((word >> 22u) ^ word) / 4294967295.0;
}

const mat4 HIDDEN = mat4(vec4(0.0), vec4(0.0, 1.0, 0.0, 0.0), vec4(0.0), vec4(0.0, -500.0, 0.0, 1.0));

// One light for all the puffs of a heap: neighbours must agree, or each shows as a disc.
float heap_tone(vec3 at, vec2 direction) {
	float along = dot(at.xz, vec2(-direction.y, direction.x));
	float ahead = dot(at.xz, direction) * 0.5;
	vec2 q = vec2(along, at.y * 1.2 - ahead + sim_time * 1.5);
	return drawn_noise(q * 0.75) * 0.55 + drawn_noise(q * 1.7 + 11.0) * 0.3 + drawn_noise(q * 3.6 + 5.0) * 0.15;
}

void start() {
	USERDATA1 = vec4(0.0);
	TRANSFORM = HIDDEN;
}

void process() {
	uint state = uint(INDEX) * 1973u + uint(sim_time * 1000.0) * 9277u + 26699u;
	rand(state);
	// (life, age, size, seed), (velocity, ground speed of the wave).
	if (USERDATA1.y >= USERDATA1.x && step_s > 0.0) {
		TRANSFORM = HIDDEN;
		for (int attempt = 0; attempt < TRIES; attempt++) {
			vec2 p = spawn_area.xy + (vec2(rand(state), rand(state)) * 2.0 - 1.0) * spawn_area.zw;
			// Each metre of rock gets its own share of the spray, however few rocks a coast has.
			int rock = attempt == 0 ? int(rand(state) * 63.99) : -1;
			if (rock >= impact_count) {
				rock = -1;
			}
			if (rock >= 0) {
				p = impacts[rock].xy + (vec2(rand(state), rand(state)) - 0.5) * 1.6;
			}
			DrawnPoint wave = drawn_eval(p, sim_time);
			vec2 at = p + wave.shift;
			vec4 sea = textureLod(shore_breaker, at / shore_domain + 0.5, 0.0);
			if (sea.x < 1.0) {
				at = p + wave.shift * sea.x;
			}
			vec2 foam = textureLod(swe_foam, at / shore_domain + 0.5, 0.0).xy;
			float bore = foam.x * drawn_young(6.0 * foam.y / max(foam.x, 1e-3))
				* smoothstep(0.4, 0.85, sea.y - max(sea.w, 0.0)) * (1.0 - smoothstep(-0.5, -0.1, sea.w));
			// Near the sand the mesh itself lifts the heaps.
			float chance = mix(bore * (kind == BILLOW ? 0.12 : 0.6), wave.roller, sea.x);
			float tall = mix(clamp(sea.y, 0.25, 1.2), wave.size, sea.x);
			float splash = smoothstep(0.58, 0.64, wave.age) * (1.0 - smoothstep(0.72, 0.8, wave.age)) * sea.x;
			float lip = (1.0 - smoothstep(0.56, 0.62, wave.age)) * sea.x;
			if (kind == BILLOW && rock < 0) {
				// Heaps only come once the lip has fallen.
				chance *= mix(1.0, smoothstep(0.6, 0.68, wave.age), sea.x);
			} else if (kind == DROP) {
				chance *= 0.25 + 0.75 * max(splash, lip * 0.35);
			} else if (kind == MIST) {
				chance *= max(lip, splash) * smoothstep(0.8, 2.0, tall);
			}
			// Bursts a metre or two wide, or the crest is one even hedge.
			vec2 heading = wave.field.heading;
			vec2 across = vec2(-heading.y, heading.x);
			float lane = wave.field.lane;
			float burst = drawn_noise(vec2(lane / 1.7, sim_time * 2.2)) * 0.65 + drawn_noise(vec2(lane / 5.5 + 9.0, sim_time * 0.9)) * 0.35;
			chance *= kind == BILLOW ? smoothstep(0.2, 0.55, burst) : smoothstep(0.35, 0.7, burst);
			// A front meeting something solid goes up, once, as it arrives.
			float blast = 0.0;
			float size_gain = 1.0;
			if (rock >= 0) {
				chance = 0.0;
				float open = impacts[rock].w;
				float depth = max(drawn_due(impacts[rock].xy).y, 0.0);
				vec2 rock_uv = impacts[rock].xy / shore_domain + 0.5;
				vec4 water = textureLod(shore_breaker, rock_uv, 0.0);
				vec2 laid = textureLod(swe_foam, rock_uv, 0.0).xy;
				// Near the sand the solver moves the front: it is there when its foam is brand new.
				float reached = laid.x * drawn_young(6.0 * laid.y / max(laid.x, 1e-3)) * smoothstep(0.1, 0.35, water.y);
				float swell = drawn_block(drawn_uv(impacts[rock].xy), 1.0).w;
				int latest = drawn_latest(sim_time - impact_arrivals[rock]);
				for (int i = 0; i < DRAWN_NEAR; i++) {
					vec4 hit = drawn_wave(latest + 1 - i);
					float force = open * drawn_strength(impacts[rock].z, impact_arrivals[rock], hit.z);
					float height = min(hit.y * force, depth * drawn_params[1].y) * swell;
					float after = sim_time - hit.x - impact_arrivals[rock] - drawn_delay(impacts[rock].z, hit.z)
						+ TOE_AHEAD * height / drawn_speed(depth) - rand(state) * 0.25;
					bool due = after > 0.0 && after < 0.45;
					if (water.x < 0.5) {
						due = i == 0 && rand(state) < reached;
						force = open;
						height = max(water.y, 0.0);
					}
					if (due) {
						chance = (kind == DROP ? 1.0 : 0.7) * force;
						tall = max(height * 0.7, 0.4);
						blast = 1.0;
						size_gain = 1.15;
					}
				}
			}
			// Tuned at 60 frames a second; the same shower at any rate.
			chance *= min(step_s * 60.0, 2.0);
			if (tall < 0.2 || (sea.w > 0.55 && rock < 0) || rand(state) > chance) {
				continue;
			}
			float c = drawn_speed(wave.field.depth);
			float y = mix(sea.y, wave.height, sea.x);
			float ahead = kind == BILLOW ? mix(1.0, 1.45, rand(state)) : mix(0.85, 1.4, rand(state));
			float up = kind == BILLOW ? mix(0.0, 0.25, rand(state))
				: mix(0.05, 0.35, rand(state)) + splash * mix(0.1, 0.75, rand(state) * rand(state));
			if (kind == MIST) {
				ahead = mix(0.5, 0.9, rand(state));
				up = mix(0.05, 0.3, rand(state));
			}
			up *= mix(0.4, 1.7, smoothstep(0.35, 0.8, burst));
			vec2 flat_v = heading * c * ahead + across * (rand(state) - 0.5) * c * 0.35;
			VELOCITY = vec3(flat_v.x, c * up, flat_v.y);
			if (blast > 0.0) {
				float rise = sqrt(2.0 * 9.81 * tall * mix(0.15, 1.9, rand(state) * rand(state)));
				vec2 aside = across * (rand(state) + rand(state) - 1.0) * 0.8 - heading * mix(-0.3, 0.45, rand(state));
				VELOCITY = vec3(aside.x * rise, rise, aside.y * rise) * (kind == MIST ? 0.45 : (kind == BILLOW ? 0.7 : 1.0));
				y = max(y, sea.y) + 0.2;
			}
			float size = mix(0.13, 0.36, pow(rand(state), 1.6)) * clamp(tall, 0.5, 4.0);
			float life = mix(0.55, 1.35, rand(state));
			if (kind == DROP) {
				size = mix(0.12, 0.5, pow(rand(state), 2.0)) * clamp(tall * 0.5, 0.5, 1.6);
				life = mix(0.5, 1.7, rand(state));
			} else if (kind == MIST) {
				size = mix(0.9, 2.2, rand(state)) * clamp(tall * 0.35, 0.25, 1.4);
				life = mix(1.4, 3.0, rand(state));
			}
			// The lip sheds fine drops only.
			if (blast < 0.5 && sea.x > 0.5) {
				size *= mix(0.12, 1.0, smoothstep(0.54, 0.62, wave.age));
			}
			USERDATA1 = vec4(life * mix(1.0, 1.25, blast), 0.0, size * size_gain, rand(state));
			USERDATA2 = vec4(heading, c, tall);
			TRANSFORM[3].xyz = vec3(at.x, y + size * 0.15, at.y);
			break;
		}
	}
	if (USERDATA1.y < USERDATA1.x) {
		float age = USERDATA1.y + step_s;
		vec3 at = TRANSFORM[3].xyz;
		vec3 v = VELOCITY;
		vec3 drift = vec3(USERDATA2.x, 0.0, USERDATA2.y) * USERDATA2.z * 0.3;
		if (kind == BILLOW) {
			v.xz = mix(v.xz, drift.xz, 1.0 - exp(-step_s / 0.4 * smoothstep(0.15, 0.4, age)));
			v.y -= 9.81 * step_s;
		} else if (kind == DROP) {
			v.xz = mix(v.xz, wind_m_s, 1.0 - exp(-step_s / 1.6));
			v.y -= 9.81 * step_s;
		} else {
			v = mix(v, vec3(wind_m_s.x, 0.15, wind_m_s.y), 1.0 - exp(-step_s / 0.7));
		}
		at += v * step_s;
		vec4 ground = textureLod(shore_breaker, at.xz / shore_domain + 0.5, 0.0);
		float level = -100.0;
		float roller = 0.0;
		if (kind != MIST) {
			DrawnPoint under = drawn_at_world(at.xz, sim_time);
			level = mix(ground.y, under.height, ground.x);
			roller = under.roller;
		}
		if (kind == BILLOW) {
			// Over clear water a heap is a ball of wool: it only lives on the foam that carries it.
			vec2 laid = textureLod(swe_foam, at.xz / shore_domain + 0.5, 0.0).xy;
			float carried = smoothstep(0.3, 0.7, laid.x) * drawn_tumbling(laid.y / max(laid.x, 1e-3));
			age += step_s * 8.0 * (1.0 - mix(carried, smoothstep(0.1, 0.5, roller), ground.x));
		}
		if (kind == BILLOW && age > 0.12 && (ground.w > 0.55 || ground.x < 0.5 && ground.y - ground.w < USERDATA1.z * 0.5)) {
			// Too thin to carry a heap: it collapses, it does not vanish.
			age += step_s * 5.0;
		} else if (kind == BILLOW && at.y < level + USERDATA1.z * 0.12) {
			at.y = level + USERDATA1.z * 0.12;
			v.y = max(v.y, 0.0);
		} else if (kind == DROP && at.y < level - 0.1 && age > 0.1) {
			age = USERDATA1.x + 1.0;
		}
		USERDATA1.y = age;
		VELOCITY = v;
		TRANSFORM = mat4(vec4(kind == BILLOW ? vec3(heap_tone(at, vec2(USERDATA2.x, USERDATA2.y))) : v, 0.0), vec4(USERDATA1.z, age / USERDATA1.x, USERDATA1.w, 0.0),
			vec4(USERDATA2.x, clamp((at.y - max(kind == MIST ? 0.0 : level - USERDATA2.w * 0.6, -0.2)) / max(USERDATA2.w, 0.3), 0.0, 1.0), USERDATA2.y, 0.0),
			vec4(at, 1.0));
	}
}
