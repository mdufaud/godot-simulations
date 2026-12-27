// The only decoder of the coast water textures and the fades of the open sea over it.
// Usable from .gdshader and .comp.
// state: eta m (world Y), u, v m/s, thickness m
// shape: d eta/dx, d eta/dz, d eta/dt m/s, bed m
// cover: open sea weight, long wave eta m, foam 0..1, wetness 0..1
// window: origin xz (window centre), domain m, cell m. Textures: linear, clamp to edge.
// far_bed: bed heights of the host over far_domain_m around the world origin, open sea beyond.
const float OCEAN_WATER_DEEP_M = -1000.0;
// Below this thickness a cell of the simulation holds no water.
const float OCEAN_WATER_DRY_M = 0.0005;

struct OceanWater {
	float weight;
	float eta;
	float long_eta;
	vec2 velocity;
	float thickness;
	vec2 slope;
	float eta_rate;
	float bed;
	float foam;
	float wetness;
};

vec2 ocean_water_uv(vec2 world, vec4 window) {
	return (world - window.xy) / window.z + 0.5;
}

OceanWater ocean_water_at(sampler2D state_map, sampler2D shape_map, sampler2D cover_map, vec4 window,
		sampler2D far_bed, float far_domain_m, vec2 world) {
	vec2 uv = ocean_water_uv(world, window);
	vec4 state = textureLod(state_map, uv, 0.0);
	vec4 shape = textureLod(shape_map, uv, 0.0);
	vec4 cover = textureLod(cover_map, uv, 0.0);
	OceanWater water;
	water.weight = cover.x;
	water.eta = state.x;
	water.long_eta = cover.y;
	water.velocity = state.yz;
	water.thickness = state.w;
	water.slope = shape.xy;
	water.eta_rate = shape.z;
	water.bed = shape.w;
	water.foam = cover.z;
	water.wetness = cover.w;
	// The outer ring holds weight 1; only the bed differs outside the window.
	if (any(greaterThan(abs(uv - 0.5), vec2(0.5)))) {
		water.bed = max(abs(world.x), abs(world.y)) < far_domain_m * 0.5
			? textureLod(far_bed, world / far_domain_m + 0.5, 0.0).r : OCEAN_WATER_DEEP_M;
	}
	return water;
}

// Share of its choppiness the open sea keeps over a shoal and where the simulation rules.
float ocean_water_chop(float weight, float thickness) {
	return weight * smoothstep(0.1, 1.4, thickness);
}

// Short waves riding on the coast water die in shallow and in breaking water.
float ocean_water_short_fade(float thickness, float foam) {
	return smoothstep(0.1, 1.4, thickness) * (1.0 - 0.7 * foam);
}

// height: the blended surface there.
bool ocean_water_is_dry(OceanWater water, float height) {
	return water.thickness <= OCEAN_WATER_DRY_M && (water.weight < 0.5 || height <= water.bed);
}
