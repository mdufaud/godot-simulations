uniform sampler3D worley_tex : filter_linear, repeat_enable;
// Smooth footprints: few octaves, so no speck is smaller than a cloud.
uniform sampler2D weather_tex : filter_linear, repeat_enable;
uniform vec2 wind_offset = vec2(0.0);
uniform float coverage = 0.7;
uniform float density = 0.7;
uniform float storm_mood = 0.0;
uniform vec3 sun_direction = vec3(0.0, 0.55, -0.8);
uniform float cloud_base = 600.0;
uniform float cloud_top = 1700.0;
uniform float cloud_shadow_strength = 0.0;

// Far smaller than the Earth so the deck meets the sea horizon near 25 km.
const float CLOUD_PLANET_RADIUS_M = 520000.0;
const float CLOUD_WEATHER_M = 11000.0;
const float CLOUD_EXTINCTION = 0.055;
// Depth the lumps of a closed ceiling can hang below its base.
const float CLOUD_HANG_M = 320.0;
// Depth the billows of any base can reach below the condensation level.
const float CLOUD_RELIEF_M = 110.0;

// A storm lowers the ceiling below the height lightning starts from.
float cloud_base_height() {
	return cloud_base * mix(1.0, 0.43, smoothstep(0.0, 0.65, storm_mood));
}

float cloud_top_height() {
	return cloud_top * mix(1.0, 0.65, storm_mood);
}

// Distance along a ray to the curved shell `height` above the sea, -1 if missed.
float cloud_shell_distance(float origin_y, float ray_y, float height) {
	float a = max(1.0 - ray_y * ray_y, 1e-6) / (2.0 * CLOUD_PLANET_RADIUS_M);
	float c = origin_y - height;
	float discriminant = ray_y * ray_y - 4.0 * a * c;
	if (discriminant < 0.0) {
		return -1.0;
	}
	float root = sqrt(discriminant);
	// Citardauq form: the textbook roots cancel for near-vertical rays.
	float q = -0.5 * (ray_y + (ray_y >= 0.0 ? root : -root));
	float first = q / a;
	float second = abs(q) > 1e-6 ? c / q : first;
	float near_root = min(first, second);
	return near_root > 0.0 ? near_root : max(first, second);
}

// A crowded or closed layer hangs lumps under its base; a flat one reads as slabs.
float cloud_base_lumps() {
	return max(smoothstep(0.05, 0.5, storm_mood), smoothstep(0.4, 0.62, coverage));
}

float cloud_stratus() {
	return smoothstep(0.0, 0.85, storm_mood);
}

// Round-topped billow about zero: the raw inverted distance peaks in cones.
float cloud_billow(vec3 q) {
	float away = 1.0 - textureLod(worley_tex, q, 0.0).r;
	return 0.29 - away * away;
}

// Billows of two sizes under a ceiling: x the large cells, y the small ones.
vec2 cloud_storm_cells(vec2 xz) {
	vec2 p = xz - wind_offset;
	return vec2(cloud_billow(vec3(p / 4200.0, 0.4)), cloud_billow(vec3(p.yx / 1700.0 + 0.31, 0.7)) * 0.65
		+ cloud_billow(vec3(p / 750.0 + 0.11, 0.85)) * 0.5);
}

// Billows hanging under a base, in metres and positive downwards, from a third
// of a kilometre to thirty metres.
float cloud_base_relief(vec3 q, float grain_m) {
	float relief = cloud_billow(q / 1900.0 + 0.37) * 170.0;
	if (grain_m < 80.0) {
		relief += cloud_billow(q.zxy / 620.0 + 0.19) * 85.0;
	}
	if (grain_m < 20.0) {
		relief += cloud_billow(q.yzx / 210.0 + 0.83) * 40.0;
	}
	return relief;
}

// A low sun keeps a lane of clear sky towards itself, far out over the sea, so
// its disc shows above the horizon. 0 elsewhere.
float cloud_sun_lane(vec2 xz, float height_m) {
	float low = (1.0 - smoothstep(0.07, 0.12, sun_direction.y))
		* (1.0 - smoothstep(0.2, 0.6, storm_mood));
	if (low <= 0.0) {
		return 0.0;
	}
	vec2 toward = normalize(sun_direction.xz);
	float along = dot(xz, toward);
	float side = abs(dot(xz, vec2(-toward.y, toward.x))) / max(along, 1.0);
	// Ragged in height too, or the lane reads as a doorway cut in the deck.
	side += cloud_billow(vec3(xz.x / 2300.0, height_m / 700.0, xz.y / 2300.0)) * 0.22;
	return low * smoothstep(3500.0, 6500.0, along) * (1.0 - smoothstep(0.02, 0.2, side));
}

// Signed field of the deck in metres, positive inside; negative values are a
// bound on the distance to the nearest cloud. `p.y` is the altitude above the
// curved sea, `grain_m` the smallest feature worth drawing.
// Every cloud is one dome over a footprint on a common flat base, displaced by
// less than its own thickness, so nothing can float free of it.
float cloud_deck_field(vec3 p, float grain_m) {
	float base_m = cloud_base_height();
	float thickness = cloud_top_height() - base_m;
	float y = p.y - base_m;
	vec2 xz = p.xz - wind_offset;
	float stratus = cloud_stratus();
	float wide = textureLod(weather_tex, xz / (CLOUD_WEATHER_M * 3.1) + 0.37, 0.0).r;
	float cell = textureLod(weather_tex, xz / CLOUD_WEATHER_M, 0.0).r;
	float threshold = mix(0.78, 0.36, clamp(coverage, 0.0, 1.0));
	float excess = mix(cell, wide, 0.35) - threshold;
	excess = mix(excess, 0.4, smoothstep(0.35, 1.0, storm_mood));
	float lane = cloud_sun_lane(p.xz, p.y);
	excess -= lane * 0.45;
	if (excess <= -0.16) {
		return excess * 900.0 - 40.0;
	}
	// Billows drag the footprint sideways with height: cauliflower flanks, and a
	// warped body stays in one piece.
	vec3 q = vec3(xz.x, y, xz.y);
	// Part of the drag reaches the base too, or its outline is a smooth disc.
	float bend = mix(0.4, 1.0, smoothstep(0.0, 260.0, y)) * (1.0 - stratus);
	if (bend > 0.0) {
		vec2 warp = vec2(cloud_billow(q / 2300.0), cloud_billow(q.zxy / 2300.0 + 0.47)) * 400.0;
		if (grain_m < 45.0) {
			// Turns fast with height, or a flank stands as one straight wall.
			vec3 tall = q * vec3(1.0, 1.4, 1.0) / 950.0;
			warp += vec2(cloud_billow(tall.yzx + 0.21), cloud_billow(tall + 0.77)) * 155.0;
		}
		// The map is flat: without a small sideways octave a near flank is extruded
		// straight up and shows as vertical smears.
		if (grain_m < 15.0) {
			warp += vec2(cloud_billow(q / 340.0 + 0.41), cloud_billow(q.zxy / 340.0 + 0.93)) * 35.0;
		}
		xz += warp * bend;
		excess = mix(textureLod(weather_tex, xz / CLOUD_WEATHER_M, 0.0).r, wide, 0.35) - threshold;
		excess = mix(excess, 0.4, smoothstep(0.35, 1.0, storm_mood)) - lane * 0.45;
	}
	if (excess <= -0.04) {
		return excess * 900.0 - 40.0;
	}
	// Round and steep at the rim: flanks of a heap, not the edge of a lens.
	float rim = smoothstep(-0.04, 0.2, excess);
	rim *= 2.0 - rim;
	float heap_large = cloud_billow(vec3(xz / 3100.0, 0.25));
	float heap_small = cloud_billow(vec3(xz.yx / 1250.0 + 0.5, 0.6));
	float size = mix(0.45, 0.85, smoothstep(0.35, 0.75, wide));
	float top = thickness * rim * clamp(size + heap_large * 0.8 + heap_small * 0.4, 0.15, 1.0);
	top = mix(top, thickness, stratus * rim);
	// Slivers thinner than this would read as floating scraps.
	top -= 150.0 * (1.0 - stratus);
	float floor_y = y;
	// Nothing hangs below the base where no column stands above it: it would float
	// as a thin sheet or a string of beads. Far lumps under a storm would read as
	// a range of hills on the horizon.
	float column = smoothstep(0.0, 220.0, top);
	float hang = cloud_base_lumps() * column
		* (1.0 - 0.8 * smoothstep(0.6, 1.0, storm_mood) * smoothstep(15.0, 60.0, grain_m));
	if (hang > 0.0) {
		vec2 cells = cloud_storm_cells(p.xz);
		floor_y += (cells.x * 1.1 + cells.y * 0.8 + 0.25) * CLOUD_HANG_M * hang;
	}
	if (y < 300.0 && column > 0.0) {
		floor_y += cloud_base_relief(q, grain_m) * clamp(top / 250.0, 0.35, 1.0) * column * (1.0 - stratus);
	}
	float field = min(min(top - y, floor_y), top);
	if (field < -0.3 * max(top, 0.0) - 40.0) {
		return field;
	}
	float lumps = cloud_billow(q / 2100.0 + 0.13) * 0.65;
	if (grain_m < 90.0) {
		lumps += cloud_billow(q.zxy / 900.0 + 0.71) * 0.24;
	}
	if (grain_m < 40.0) {
		// The small sizes only carve: added outside the surface they leave beads.
		lumps += min(cloud_billow(q.yzx / 420.0 + 0.29) - 0.12, 0.0) * 0.14;
	}
	if (grain_m < 16.0) {
		lumps += min(cloud_billow(q / 170.0 + 0.57) - 0.12, 0.0) * 0.06;
	}
	// Cauliflower strongest on tops and flanks; thin clouds keep enough of it
	// not to read as smooth discs.
	// Never more than the column is tall, or the billows tear islands off it.
	float amplitude = min(clamp(0.7 * top + 60.0, 0.0, 320.0), max(top, 0.0) * 0.8)
		* mix(0.45, 1.0, smoothstep(0.0, 160.0, y));
	return field + lumps * amplitude * mix(1.0, 0.45, stratus);
}

// How much a storm tears scud off under its base.
float cloud_scud_amount() {
	return smoothstep(0.6, 0.95, storm_mood);
}

// Low torn fragments racing well ahead of the deck.
float cloud_scud_field(vec3 p, float grain_m) {
	float away = abs(p.y - 150.0) - 75.0;
	if (away > 40.0) {
		return -away;
	}
	vec2 xz = p.xz - wind_offset * 3.0;
	float gather = textureLod(weather_tex, xz / 3600.0 + 0.63, 0.0).r - 0.47;
	if (gather <= -0.08) {
		return -40.0;
	}
	vec3 q = vec3(xz.x, p.y * 2.5, xz.y);
	float shred = cloud_billow(q / 1500.0 + 0.17) + cloud_billow(q.zxy / 560.0 + 0.53) * 0.7;
	if (grain_m < 40.0) {
		shred += cloud_billow(q.yzx / 210.0 + 0.89) * 0.45;
	}
	return (shred - 0.16 + min(gather, 0.1)) * 170.0 - max(away + 40.0, 0.0);
}

float cloud_field(vec3 p, float grain_m) {
	float field = cloud_deck_field(p, grain_m);
	float scud = cloud_scud_amount();
	if (scud > 0.0) {
		field = max(field, cloud_scud_field(p, grain_m) - (1.0 - scud) * 120.0);
	}
	return field;
}

// `soft_m` is the width of the edge: never under the ray step, or it speckles.
float cloud_coverage_of(float field, float soft_m) {
	return smoothstep(-0.5 * soft_m, 0.5 * soft_m, field);
}

float cloud_density_at(vec3 p, float soft_m) {
	return cloud_coverage_of(cloud_field(p, soft_m), soft_m);
}

float cloud_shadow_at(vec3 p) {
	if (cloud_shadow_strength <= 0.0) {
		return 1.0;
	}
	vec3 to_sun = normalize(sun_direction);
	float base_m = cloud_base_height();
	float thickness = cloud_top_height() - base_m;
	float extinction = 0.0;
	for (int i = 0; i < 6; i++) {
		float height = base_m + thickness * (float(i) + 0.5) / 6.0;
		vec3 sample_position = p + to_sun
			* max(cloud_shell_distance(p.y, max(to_sun.y, 0.02), height), 0.0);
		sample_position.y = height;
		extinction += cloud_density_at(sample_position, 120.0);
	}
	float depth = extinction * thickness / 6.0 * CLOUD_EXTINCTION * density;
	// Forward scattering lets most of a thin cloud's light through.
	return mix(1.0, exp(-depth * 0.25), cloud_shadow_strength);
}
