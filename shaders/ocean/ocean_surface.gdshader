// FFT ocean surface. Displacement/normal/foam come from OceanSolver's compute
// pipeline through Texture2DArrayRD (one layer per cascade). Lighting model
// follows the Atlas GDC-2019 talk (GGX + wave-flank SSS), filtering mixes
// bicubic B-spline (magnified, fights pixelation) with bilinear (minified).
// Screen-space refraction is depth-guarded: a refracted sample landing in
// front of the surface falls back to the unrefracted one (anti-ghosting fix).

shader_type spatial;
#include "res://shaders/ocean/ocean_deformation.gdshaderinc"
#include "res://shaders/ocean/ocean_water.gdshaderinc"
#define OCEAN_LIGHT_FIELD
#include "res://shaders/ocean/ocean_sky_radiance.gdshaderinc"
// Reading hint_screen_texture/hint_depth_texture moves this material into the
// transparent pass, which does not write depth by default: waves stopped
// occluding each other (horizon and other waves visible through every crest).
// depth_draw_always restores self-occlusion; the depth_texture we sample only
// holds the opaque pass, so the refraction guard is unaffected.
render_mode world_vertex_coords, cull_disabled, depth_draw_always;

#define REFLECTANCE 0.02
#define MAX_CASCADES 3
#define GLINT_OCTAVES 4

uniform vec4 water_color : source_color = vec4(0.013, 0.062, 0.098, 1.0);
uniform vec4 foam_color : source_color = vec4(0.71, 0.78, 0.81, 1.0);
uniform float normal_strength : hint_range(0.0, 2.0) = 1.0;
uniform float foam_strength : hint_range(0.0, 3.0) = 1.0;
uniform float sss_strength : hint_range(0.0, 3.0) = 1.0;
uniform vec2 wind_direction = vec2(1.0, 0.0);
uniform float sun_disk_radius = 0.00436;
uniform float sun_glitter_strength = 1.0;
uniform float sky_reflection_strength = 1.0;
// Clear-water absorption per metre, red first; the look scales it by turbidity.
uniform vec3 water_absorption_per_m = vec3(0.35, 0.07, 0.03);
uniform float water_turbidity = 1.0;
// Grey particle scattering per metre of path at turbidity 1.
uniform float particle_scatter_per_m = 0.12;
uniform float capillary_slope_variance = 0.01;
// Slope variance of the micro normal map at unit strength.
uniform float micro_texture_variance = 0.1;
uniform vec3 underwater_fog_color : source_color = vec3(0.05, 0.19, 0.24);
uniform float underwater_fog_density = 0.03;
// Simulation clock pushed by the controller, so freeze/time_scale also stop
// the micro-relief and foam breakup instead of only the FFT field.
uniform float sim_time = 0.0;
uniform float clipmap_cell = 0.25;
uniform float clipmap_half_extent = 8.0;
uniform float clipmap_ring_levels = 8.0;
uniform vec3 cascade_wavelengths = vec3(48.0, 7.5, 0.72);
uniform int debug_view = 0;
uniform int geometry_cascade = -1;
uniform bool foam_feedback_enabled = true;
uniform int num_cascades = 3;
uniform vec4 map_scales[MAX_CASCADES]; // xy = uv scale (1/tile), z = displacement scale, w = normal scale
uniform sampler2DArray displacements : filter_linear, repeat_enable;
uniform sampler2DArray normals : filter_linear, repeat_enable;
uniform sampler2DArray derivatives : filter_linear, repeat_enable;
uniform bool fft_surface = true;
uniform bool local_waves_enabled = false;
uniform sampler2D wake_field : filter_linear, repeat_disable;
uniform vec2 wake_center = vec2(0.0);
uniform float wake_domain = 64.0;
#ifdef OCEAN_SIM
uniform bool swe_mode = false;
uniform sampler2D swe_foam : filter_linear, repeat_disable;
// cover * metres the foam was carried since it was laid.
uniform sampler2D swe_drift : filter_linear, repeat_disable;
// (cover, its share, reach in metres) of the filter of a coarse mesh.
varying vec3 swe_mesh_cover;
#endif
uniform sampler2D shore_field : filter_linear, repeat_disable;
uniform sampler2D shore_breaker : filter_linear, repeat_disable;
uniform float shore_domain = 160.0;
// Camera-centred near-field foam coverage. Each layer has its own domain and
// the layers are blended radially so the coverage remains world anchored.
uniform sampler2DArray foam_near_a : filter_linear_mipmap_anisotropic, repeat_disable;
uniform sampler2DArray foam_near_b : filter_linear_mipmap_anisotropic, repeat_disable;
uniform vec2 foam_near_center = vec2(0.0);
uniform vec3 foam_domains = vec3(256.0, 1024.0, 4096.0);
uniform float foam_near_index = 0.0;
uniform bool foam_near_enabled = false;
// Locally generated seamless detail used by shore and interaction foam.
uniform sampler2D foam_pattern : filter_linear_mipmap_anisotropic, repeat_enable, hint_default_white;
uniform sampler2D micro_normal : hint_normal, filter_linear_mipmap_anisotropic, repeat_enable;
// Ripple octaves only the sun glint sees: tile size and share of the capillary variance.
uniform vec4 glint_tiles_m = vec4(31.0, 12.7, 4.9, 0.9);
uniform vec4 glint_weights = vec4(0.35, 0.35, 0.2, 0.1);
uniform float significant_height_m = 2.0;
uniform vec2 micro_normal_scales = vec2(0.085, 0.23);
uniform float micro_normal_strength = 0.42;
uniform float micro_normal_fade_start = 70.0;
uniform float micro_normal_fade_end = 360.0;
uniform float detail_distance_m = 1500.0;
uniform float ultra_detail = 0.0;
uniform bool foam_milk_wide = true;
uniform vec2 coast_whitecap_wind_m_s;
uniform sampler2D cloud_reflection : filter_linear, repeat_disable, hint_default_black;
uniform bool cloud_reflection_enabled = true;
// Per-pixel tap counts, set by the quality tier.
uniform int cloud_taps = 16;
uniform int glint_octaves = GLINT_OCTAVES;
// Four jittered taps per ripple layer instead of the sampler's footprint alone.
uniform bool micro_supersample = true;
// P0-C.3: exponential aerial convergence of the far water toward the sky
// (per look; 6e-4 overcast, ~2.5e-4 tropical, 1/m).
uniform float aerial_density = 0.00025;

uniform sampler2D depth_texture : hint_depth_texture, filter_linear;
uniform sampler2D screen_texture : hint_screen_texture, filter_linear_mipmap;
uniform float refraction_strength = 0.05;
uniform vec4 color_shallow : source_color = vec4(0.1, 0.32, 0.36, 1.0);
// Which side of the interface the viewer is on. Driven by the controller's
// water-height probe: FRONT_FACING can NOT answer this, see fragment().
uniform bool camera_underwater = false;

varying vec2 world_uv;
varying vec2 interaction_world_xz;
varying float wave_height;
#ifdef OCEAN_SIM
// Height without the heaps of foam, and speed of these heaps: painted where the mesh lifts them.
varying vec2 heap_flow;
#endif
varying float foam_factor;
// 0 where the near lace is resolved, 1 once the pattern has stepped up an octave.
varying float foam_far;
varying float fresnel;
varying float crest_factor;
varying float sun_alpha;
varying vec3 glint_normal;
varying float glint_weight;
varying float crest_thickness;
varying vec3 geometry_weights;
varying vec3 spectral_displacement;
uniform vec3 cascade_slope_variance = vec3(0.0);
// Gusts: relative swing of the short-wave slope, and the speed the patches travel at.
uniform float gust_amplitude = 0.0;
uniform float gust_speed_m_s = 0.0;

// Short-wave slope factor of the gust over a point: patches of 80 to 400 m,
// stretched along the wind, the small ones running through the large ones.
float gust_factor(vec2 wind_space, float time_s) {
	vec2 moved = wind_space - vec2(gust_speed_m_s * time_s, 0.0);
	float large = ocean_value_noise(moved / vec2(400.0, 260.0));
	float small = ocean_value_noise((moved - vec2(0.3 * gust_speed_m_s * time_s, 0.0))
		/ vec2(130.0, 80.0) + large * 1.5 + 19.0);
	return 1.0 + gust_amplitude * clamp((large + small - 1.0) * 2.5, -1.0, 1.0);
}

float cascade_wavelength(int index) {
	return index == 0 ? cascade_wavelengths.x
		: (index == 1 ? cascade_wavelengths.y : cascade_wavelengths.z);
}

#ifdef OCEAN_SIM
uniform sampler2D drawn_profile : filter_linear, repeat_disable;
uniform sampler2D drawn_travel : filter_linear, repeat_disable;
uniform vec4 drawn_params[5];
uniform vec4 drawn_waves[32];
#include "res://shaders/ocean/ocean_drawn_wave.gdshaderinc"
#include "res://shaders/ocean/ocean_drawn_lumps.gdshaderinc"
// Share of the wave's (push, height) that this mesh can still carry.
varying vec2 drawn_mesh;
#endif

#ifdef OCEAN_SIM
// (sea weight, surface, still depth, depth of the water). The solver holds weight 1 on the outer ring of its
// window, so beyond it the sea is simply open.
vec4 swe_state(vec2 world) {
	if (max(abs(world.x), abs(world.y)) >= shore_domain * 0.5) {
		return vec4(1.0, 0.0, 100.0, 100.0);
	}
	vec4 sea = ocean_shore_roll(shore_breaker, world, shore_domain);
	return vec4(sea.x, sea.y, -sea.w, max(sea.y - sea.w, 0.0));
}

#endif
#ifdef OCEAN_SIM
// Cover of the solver as it is drawn. A front fills its cells one after the other: the contour of a thin
// cover jumps from cell to cell, that of half a cover glides.
float foam_shown(float cover) {
	return smoothstep(0.14, 0.6, cover);
}

// (cover, cover * age) spread over a cell each way: through one bilinear tap a front speeds up and slows
// down once per cell.
vec4 foam_laid(vec2 world) {
	float reach = 0.5 * shore_domain / float(textureSize(swe_foam, 0).x);
	return 0.25 * (ocean_shore_roll(swe_foam, world + vec2(reach, reach), shore_domain)
		+ ocean_shore_roll(swe_foam, world + vec2(-reach, reach), shore_domain)
		+ ocean_shore_roll(swe_foam, world + vec2(reach, -reach), shore_domain)
		+ ocean_shore_roll(swe_foam, world - vec2(reach, reach), shore_domain));
}

// No foam has no age: read as new it outlines the patch.
float foam_laid_age(vec4 laid) {
	return mix(1.0, clamp(laid.y / max(laid.x, 1e-4), 0.0, 1.0), smoothstep(0.0, 0.02, laid.x));
}

// Where the lace seen at `world` comes from, in both phases of the drift, and the share of the second.
struct FoamHome {
	vec2 a;
	vec2 b;
	float share_b;
};

// SHORE_DRIFT_PERIOD_S of the solver, whose state is shown half a step late.
const float FOAM_DRIFT_PERIOD_S = 2.4;

FoamHome foam_home(vec2 world) {
	vec4 drift = ocean_shore_roll(swe_drift, world, shore_domain);
	FoamHome home;
	home.a = world - drift.xy;
	home.b = world - drift.zw;
	home.share_b = smoothstep(0.0, 0.5, abs(fract((sim_time - 0.017) / FOAM_DRIFT_PERIOD_S) - 0.5));
	return home;
}

// Speed of the tumbling foam: at the front that of a bore over this depth, or of the water itself in the
// uprush. As it ages it falls back to the speed of the water, that of the lace it turns into.
float foam_front_speed(vec2 world, vec2 heading, float depth, float age) {
	float reach = 1.5 * shore_domain / float(textureSize(shore_field, 0).x);
	vec2 flow = 0.25 * (ocean_shore_roll(shore_field, world + vec2(reach, reach), shore_domain).yz
		+ ocean_shore_roll(shore_field, world + vec2(-reach, reach), shore_domain).yz
		+ ocean_shore_roll(shore_field, world + vec2(reach, -reach), shore_domain).yz
		+ ocean_shore_roll(shore_field, world - vec2(reach, reach), shore_domain).yz);
	float going = dot(flow, heading);
	return mix(max(going, 0.8 * sqrt(9.81 * clamp(depth, 0.0, 2.0))), going, smoothstep(0.03, 0.14, age));
}
#endif

void vertex() {
	// Geomorph (GPU Gems 2 ch. 2): the outer 30% of every clipmap level slides
	// its odd vertices onto the next-coarser lattice, so both sides of each 2:1
	// boundary sample the displacement at identical world positions and cracks
	// are zero by construction. Distance fades alone cannot do this: metre-tall
	// gaps opened wherever storm swell met coarse cells, rendering as dark
	// triangular fins.
	vec2 mesh_center = MODEL_MATRIX[3].xz;
	vec2 p = VERTEX.xz - mesh_center;
	float cheb = max(abs(p.x), abs(p.y));
	float k = clamp(ceil(log2(max(cheb, 1.0) / clipmap_half_extent) - 0.001),
		0.0, clipmap_ring_levels);
	float cell = clipmap_cell * exp2(k);
	float morph = k < clipmap_ring_levels - 0.5
		? smoothstep(0.7, 1.0, cheb / (clipmap_half_extent * exp2(k))) : 0.0;
	vec2 grid = p / cell;
	VERTEX.xz = mesh_center + mix(p, (grid - mod(grid, 2.0)) * cell, morph);
	vec4 view_position = VIEW_MATRIX * vec4(VERTEX, 1.0);
	float view_distance = max(-view_position.z, 0.1);
	float pixel_world_size = 2.0 * view_distance / max(
		VIEWPORT_SIZE.y * abs(PROJECTION_MATRIX[1][1]), 1.0);

	world_uv = VERTEX.xz;
	// Cascades fade by the footprint of what samples them, never by their tile
	// length: the vertex lattice here, the pixel in fragment().
	vec3 displacement = vec3(0.0);
	geometry_weights = vec3(0.0);
	for (int i = 0; i < num_cascades; i++) {
		if (geometry_cascade >= 0 && i != geometry_cascade) {
			continue;
		}
#ifdef OCEAN_SIM
		if (i == 0) {
			continue;
		}
#endif
		vec4 scales = map_scales[i];
		float wavelength = cascade_wavelength(i);
		// The morph carries the cell to the next level's at the ring edge: no cracks.
		float contribution = 1.0 - smoothstep(wavelength * 0.18,
			wavelength * 0.48, cell * (1.0 + morph));
		// Below ~0.5% the cascade moves vertices by millimetres: skip the
		// texture fetch entirely (outer clipmap rings, dead cascades).
		if (contribution < 0.005) {
			continue;
		}
		geometry_weights[i] = contribution;
		displacement += textureLod(displacements, vec3(world_uv * scales.xy, float(i)), 0.0).xyz
			* scales.z * contribution;
	}
	spectral_displacement = displacement;
	if (local_waves_enabled) {
		vec2 position = world_uv + displacement.xz;
		displacement.y += ocean_local_sample(wake_field, wake_center, wake_domain, position).x;
	}
#ifdef OCEAN_SIM
	if (swe_mode) {
		vec4 sea = swe_state(world_uv);
		DrawnPoint wave = drawn_eval(world_uv, sim_time);
		float mesh_cell = cell * (1.0 + morph);
		drawn_mesh = 1.0 - smoothstep(vec2(1.0, 6.0), vec2(3.0, 20.0), vec2(mesh_cell));
		wave.shift *= drawn_mesh.x;
		wave.height *= drawn_mesh.y;
		vec3 ripple = displacement;
		displacement.xz = ripple.xz * ocean_water_chop(sea.x, sea.w) + wave.shift * sea.x;
		vec2 at = world_uv + displacement.xz;
		sea = swe_state(at);
		// A mesh coarser than the simulation sees a steep front as teeth: filter to the cell.
		float texel = shore_domain / float(textureSize(shore_breaker, 0).x);
		float spread = cell * (1.0 + morph);
		float coarse = smoothstep(2.0 * texel, 4.0 * texel, spread);
		float reach = spread * coarse;
		swe_mesh_cover = vec3(0.0, 0.0, reach);
		if (reach > 0.0) {
			sea = vec4(0.0);
			for (int y = -1; y <= 1; y++) {
				for (int x = -1; x <= 1; x++) {
					vec2 tap = at + vec2(float(x), float(y)) * reach;
					float share = float((2 - abs(x)) * (2 - abs(y))) / 16.0;
					sea += swe_state(tap) * share;
					swe_mesh_cover.x += ocean_shore_roll(swe_foam, tap, shore_domain).x * share;
				}
			}
			swe_mesh_cover.y = coarse;
		}
		float fade = ocean_water_short_fade(sea.w, ocean_shore_roll(swe_foam, at, shore_domain).x);
		displacement.y = mix(sea.y, wave.height, sea.x) + ripple.y * fade;
		// The solver's bore is a smooth step: give its foam the body of a tumbling one.
		vec4 laid = foam_laid(at);
		float laid_age = foam_laid_age(laid);
		heap_flow = vec2(displacement.y, foam_front_speed(at, wave.field.heading, sea.w, laid_age));
		float heaped = drawn_heaped(foam_shown(laid.x), laid_age, wave.roller, sea.x) * mix(min(sea.w * 0.8, 1.0), wave.roller, sea.x);
		if (heaped > 0.01) {
			vec2 footprint = vec2(max(cell, 0.1), 0.0);
			// Down the face of a front the metres run along the slope.
			DrawnTurns turns = drawn_turns(at - wave.field.heading * heap_flow.x, wave.field.heading, heap_flow.y,
				wave.roll, drawn_speed(wave.field.depth), sim_time);
			float lumps = drawn_lumps(turns, sea.x * smoothstep(0.02, 0.3, wave.roller), vec2(0.0), footprint, footprint.yx, vec2(0.0), footprint, footprint.yx);
			displacement.y += heaped * 2.0 * drawn_params[2].x * mix(1.0 / drawn_params[4].x, 1.0, sea.x)
				* (lumps - 0.45);
		}
	}
#endif
	VERTEX += displacement;
	interaction_world_xz = world_uv + displacement.xz;
	wave_height = displacement.y;
}

/** Filter weights for a cubic B-spline. */
vec4 cubic_weights(float a) {
	float a2 = a * a;
	float a3 = a2 * a;
	float w0 = -a3 + a2 * 3.0 - a * 3.0 + 1.0;
	float w1 = a3 * 3.0 - a2 * 6.0 + 4.0;
	float w2 = -a3 * 3.0 + a2 * 3.0 + a * 3.0 + 1.0;
	float w3 = a3;
	return vec4(w0, w1, w2, w3) / 6.0;
}

/** Bicubic B-spline filtering via 4 bilinear taps. */
// Source: GPU Gems 2, ch. 20 - Fast Third-Order Texture Filtering
vec4 texture_bicubic(in sampler2DArray sampler, in vec3 uvw) {
	vec2 dims = vec2(textureSize(sampler, 0).xy);
	vec2 dims_inv = 1.0 / dims;
	uvw.xy = uvw.xy * dims + 0.5;

	vec2 fuv = fract(uvw.xy);
	vec4 wx = cubic_weights(fuv.x);
	vec4 wy = cubic_weights(fuv.y);

	vec4 g = vec4(wx.xz + wx.yw, wy.xz + wy.yw);
	vec4 h = (vec4(wx.yw, wy.yw) / g + vec2(-1.5, 0.5).xyxy + floor(uvw.xy).xxyy) * dims_inv.xxyy;
	vec2 w = g.xz / (g.xz + g.yw);
	return mix(
		mix(texture(sampler, vec3(h.yw, uvw.z)), texture(sampler, vec3(h.xw, uvw.z)), w.x),
		mix(texture(sampler, vec3(h.yz, uvw.z)), texture(sampler, vec3(h.xz, uvw.z)), w.x), w.y);
}

vec2 texture_foam_bicubic(in sampler2DArray sampler, in vec3 uvw) {
	vec2 dims = vec2(textureSize(sampler, 0).xy);
	vec2 dims_inv = 1.0 / dims;
	uvw.xy = uvw.xy * dims + 0.5;
	vec4 wx = cubic_weights(fract(uvw.x));
	vec4 wy = cubic_weights(fract(uvw.y));
	vec4 g = vec4(wx.xz + wx.yw, wy.xz + wy.yw);
	vec4 h = (vec4(wx.yw, wy.yw) / g + vec2(-1.5, 0.5).xyxy + floor(uvw.xy).xxyy) * dims_inv.xxyy;
	vec2 w = g.xz / (g.xz + g.yw);
	return mix(
		mix(textureLod(sampler, vec3(h.yw, uvw.z), 0.0), textureLod(sampler, vec3(h.xw, uvw.z), 0.0), w.x),
		mix(textureLod(sampler, vec3(h.yz, uvw.z), 0.0), textureLod(sampler, vec3(h.xz, uvw.z), 0.0), w.x), w.y).rg;
}

vec4 texture_pixel_filtered(in sampler2DArray sampler, in vec3 uvw,
		in vec2 uv_dx, in vec2 uv_dy) {
	vec2 x = uv_dx * 0.35;
	vec2 y = uv_dy * 0.35;
	return (texture(sampler, vec3(uvw.xy + x + y, uvw.z))
		+ texture(sampler, vec3(uvw.xy + x - y, uvw.z))
		+ texture(sampler, vec3(uvw.xy - x + y, uvw.z))
		+ texture(sampler, vec3(uvw.xy - x - y, uvw.z))) * 0.25;
}

vec2 sample_foam_near_layer(int layer, vec2 world_pos, float domain, vec2 dx, vec2 dy) {
	float texel = domain / float(textureSize(foam_near_a, 0).x);
	vec2 center = floor(foam_near_center / texel) * texel;
	vec2 uv = (world_pos - center) / domain + 0.5;
	vec2 inside = step(vec2(0.0), uv) * step(uv, vec2(1.0));
	vec2 coverage = foam_near_index > 0.5
		? textureGrad(foam_near_b, vec3(uv, float(layer)), dx / domain, dy / domain).rg
		: textureGrad(foam_near_a, vec3(uv, float(layer)), dx / domain, dy / domain).rg;
	float footprint = max(length(dx), length(dy)) / texel;
	if (textureSize(normals, 0).x >= 512 && footprint < 1.0) {
		vec2 reconstructed = foam_near_index > 0.5
			? texture_foam_bicubic(foam_near_b, vec3(uv, float(layer)))
			: texture_foam_bicubic(foam_near_a, vec3(uv, float(layer)));
		coverage = mix(reconstructed, coverage, smoothstep(0.5, 1.0, footprint));
	}
	return coverage * inside.x * inside.y;
}

vec2 sample_foam_near(vec2 world_pos, vec2 dx, vec2 dy) {
	float distance_to_camera = length(world_pos - foam_near_center);
	for (int layer = 0; layer < 2; layer++) {
		float radius = foam_domains[layer] * 0.5;
		if (distance_to_camera < radius) {
			vec2 current = sample_foam_near_layer(layer, world_pos,
				foam_domains[layer], dx, dy);
			vec2 next = sample_foam_near_layer(layer + 1, world_pos,
				foam_domains[layer + 1], dx, dy);
			float transition = smoothstep(radius * 0.75, radius,
				distance_to_camera);
			return mix(current, next, transition);
		}
	}
	float outer_radius = foam_domains.z * 0.5;
	if (distance_to_camera < outer_radius) {
		return sample_foam_near_layer(2, world_pos, foam_domains.z, dx, dy);
	}
	return vec2(0.0);
}

vec2 sample_foam_mean() {
	float mip = log2(float(textureSize(foam_near_a, 0).x));
	return foam_near_index > 0.5
		? textureLod(foam_near_b, vec3(0.5, 0.5, 2.0), mip).rg
		: textureLod(foam_near_a, vec3(0.5, 0.5, 2.0), mip).rg;
}

vec4 local_surface(vec2 world) {
	return ocean_local_sample(wake_field, wake_center, wake_domain, world);
}

// Torn holes and lace as one field over the water: x = deviation, y = its spread
// once a pixel of `footprint` metres has averaged away what it cannot show,
// z = bubble lace of mean 1.
vec3 foam_field(vec2 p, vec2 dx, vec2 dy, float fine_share, float footprint) {
	// The warp's slope stays well under 1: beyond, it folds the pattern into brush strokes.
	vec2 q = p + (vec2(ocean_value_noise(p * 0.11), ocean_value_noise(p * 0.11 + 17.0)) - 0.5) * 2.2
		+ (vec2(ocean_value_noise(p * 0.47 + 5.0), ocean_value_noise(p * 0.47 + 29.0)) - 0.5) * 0.4;
	mat2 turn_big = mat2(vec2(0.765, 0.644), vec2(-0.644, 0.765));
	mat2 turn_fine = mat2(vec2(-0.589, 0.808), vec2(-0.808, -0.589));
	float mean = textureLod(foam_pattern, vec2(0.5),
		log2(float(textureSize(foam_pattern, 0).x))).b;
	float big = textureGrad(foam_pattern, turn_big * q / 13.7,
		turn_big * dx / 13.7, turn_big * dy / 13.7).b - mean;
	float fine = textureGrad(foam_pattern, turn_fine * q / 4.3 + 0.37,
		turn_fine * dx / 4.3, turn_fine * dy / 4.3).b - mean;
	float patches = ocean_value_noise(q * 0.38 + 41.0) - 0.5;
	vec3 weights = vec3(mix(0.55, 0.4, fine_share), mix(0.3, 0.65, fine_share), mix(0.75, 0.45, fine_share))
		* (1.0 - smoothstep(vec3(0.2, 0.07, 0.6), vec3(1.2, 0.4, 1.8), vec3(footprint)));
	float lace = 1.0 + fine / max(mean, 0.01) * (1.0 - smoothstep(0.07, 0.4, footprint));
	return vec3(dot(weights, vec3(big, fine, patches)),
		length(weights * vec3(0.3, 0.3, 0.21)), lace);
}

#ifdef OCEAN_SIM
float foam_heap(vec2 p) {
	return ocean_value_noise(p * 0.7 + ocean_value_noise(p * 0.31) * 3.0) * 0.65
		+ ocean_value_noise(p * 1.9 + 7.0) * 0.35;
}
#endif

// The one look of foam, open sea to sand: (opacity, thickness) from the coverage
// and its age. Holes open as it thins and ages; a fresh dense core has none.
vec2 foam_shape(float coverage, float fresh_share, vec3 field) {
	float rank = smoothstep(-2.2, 2.2, field.x / max(field.y, 1e-3));
	float width = clamp(fwidth(rank), 0.14, 0.5);
	float level = 1.0 - coverage;
	// A thin veil round each dense core; both ramps centred, so the mean holds.
	float veil = clamp(min(coverage, 1.0 - coverage), width, 3.0 * width);
	float torn = 0.6 * smoothstep(level - width, level + width, rank)
		+ 0.4 * smoothstep(level - veil, level + veil, rank);
	// Thin foam is a net of bubbles in the water, of the same mean: the sparser the
	// coverage the more of it, all of it where patches could not form.
	torn = mix(min(field.z * coverage, 1.0), torn,
		mix(0.35, 0.8, coverage) * smoothstep(0.0, 0.12, coverage));
	float resolved = smoothstep(0.03, 0.12, field.y);
	float opacity = mix(coverage, torn, resolved);
	float thickness = mix(coverage, clamp(0.15 + (rank - level) * 1.15, 0.0, 1.0), resolved);
	// The bubble lace pits only the border of the core, with small sparse holes.
	// A storm tears its foam: less of it closes up or stays milky.
	float torn_up = smoothstep(23.0, 32.0, gust_speed_m_s);
	float core = smoothstep(0.5 + 0.12 * torn_up, 0.86 + 0.1 * torn_up,
		coverage + 0.24 * (field.z - 1.0) * resolved)
		* smoothstep(0.45, 0.75, fresh_share);
	opacity = mix(opacity, 1.0, core);
	// Milky water under the filaments, where bubbles are still close to the surface.
	opacity = 1.0 - (1.0 - opacity) * (1.0 - mix(0.24, 0.08, torn_up) * smoothstep(0.06, 0.4, coverage));
	// The core is opaque, not flat: the lace under it still shows as heaps and dips.
	return vec2(opacity, mix(thickness, clamp(0.66 + 0.34 * (field.z - 1.0) * resolved, 0.0, 1.0), core));
}

#ifdef OCEAN_SIM
#include "res://shaders/ocean/ocean_drawn_foam.gdshaderinc"
#endif

void fragment() {
#ifdef OCEAN_SIM
	bool swe_inside = swe_mode;
	// Where the solver alone rules, the drawn wave has no weight in anything painted here.
	DrawnPoint drawn;
	if (!swe_inside || swe_state(interaction_world_xz).x != 0.0
			|| max(abs(interaction_world_xz.x), abs(interaction_world_xz.y)) >= shore_domain * 0.5 - 16.0) {
		drawn = drawn_eval(world_uv, sim_time);
	} else {
		drawn = DrawnPoint(drawn_field(world_uv), vec2(0.0), 0.0, 0.0, 0.0, 0.0, 0.0, 0.0, vec2(0.0));
	}
	vec4 swe_sea = vec4(1.0, 0.0, 0.0, 100.0);
	float swe_cover = 0.0;
	float swe_fade = 1.0;
	// Share of the drawn wave too steep for a map seen from above, which holds one foam per place.
	float drawn_steep = 0.0;
	if (swe_inside) {
		swe_sea = swe_state(interaction_world_xz);
		swe_cover = mix(ocean_shore_roll(swe_foam, interaction_world_xz, shore_domain).x,
			swe_mesh_cover.x, swe_mesh_cover.y);
		// Only young foam smothers the ripples: old cover stays full long after the water shows.
		vec4 smothering = ocean_shore_roll(swe_foam, interaction_world_xz, shore_domain);
		swe_fade = smoothstep(0.1, 1.5, swe_sea.w) * (1.0 - swe_cover
			* drawn_young(smothering.y / max(smothering.x, 1e-4)));
		if (swe_sea.w <= 0.0005 && swe_sea.x < 0.5) {
			discard;
		}
	}
#endif
	float map_size = float(textureSize(normals, 0).x);
	// In fragment() VERTEX is view-space even with world_vertex_coords, and the
	// view transform is rigid: its length is the true camera-to-pixel distance.
	float dist = length(VERTEX);
	vec2 gradient = vec2(0.0);
	vec2 unresolved_gradient = vec2(0.0);
	vec2 shore_detail_gradient = vec2(0.0);
	vec3 deformation = vec3(0.0);
	vec2 height_gradient = vec2(0.0);
	float unresolved_slope_variance = 0.0;
	float peak_mask = 0.0;
	float breaking_mask = 0.0;
	float foam_history = 0.0;
	float foam_fresh = 0.0;
	vec2 world_dx = dFdx(world_uv);
	vec2 world_dy = dFdy(world_uv);
	float pixel_footprint = max(length(world_dx), length(world_dy));
	vec2 gust_axis = normalize(wind_direction);
	float gust = gust_factor(vec2(dot(world_uv, gust_axis),
		dot(world_uv, vec2(-gust_axis.y, gust_axis.x))), sim_time);
	vec2 short_slope = vec2(0.0);
	float short_weight = 0.0;
	for (int i = 0; i < num_cascades; i++) {
		if (geometry_cascade >= 0 && i != geometry_cascade) {
			continue;
		}
#ifdef OCEAN_SIM
		if (i == 0) {
			continue;
		}
#endif
		vec4 scales = map_scales[i];
		// The long waves do not feel a gust, the metre ones fully.
		float cascade_gust = mix(1.0, gust, i == 0 ? 0.0 : (i == 1 ? 0.5 : 1.0));
		vec3 coords = vec3(world_uv * scales.xy, float(i));
		float tile = 1.0 / max(scales.x, 1e-6);
		if (fft_surface) {
			vec4 differential = texture(derivatives, coords);
			float geometry_fade = geometry_weights[i];
			vec2 slope = vec2(differential.w, texture(displacements, coords).a);
			deformation += differential.xyz * scales.z * geometry_fade;
			height_gradient += slope * scales.z * geometry_fade * cascade_gust;
		}
		float wavelength = cascade_wavelength(i);
		float detail_filter = 1.0 - smoothstep(wavelength * 0.22,
			wavelength * 0.55, pixel_footprint);
		float normal_weight = detail_filter;
		float resolved_weight = max(normal_weight, geometry_weights[i]);
		unresolved_slope_variance += cascade_slope_variance[i] * cascade_gust * cascade_gust
			* max(1.0 - resolved_weight * resolved_weight, 0.0);
		// Cheap pass first: the wave physics above stays continuous to the
		// horizon, but once the cascade's shading contribution is filtered
		// away the expensive bicubic + minification + foam taps are skipped.
		if (detail_filter < 0.004) {
			continue;
		}
		float texel_size = tile / map_size;
		float minification = smoothstep(texel_size, texel_size * 4.0, pixel_footprint);
		vec4 minified = texture_pixel_filtered(normals, coords,
			world_dx * scales.xy, world_dy * scales.xy);
		vec4 normal_sample = mix(texture_bicubic(normals, coords), minified, minification);
#ifdef OCEAN_SIM
		if (swe_inside) {
			shore_detail_gradient += normal_sample.xy * scales.w * normal_strength
				* normal_weight;
		}
#endif
		if (fft_surface) {
			unresolved_gradient += normal_sample.xy * scales.w * normal_strength * cascade_gust
				* max(normal_weight - geometry_weights[i], 0.0);
		}
		gradient += normal_sample.xy * scales.w * normal_strength * detail_filter * cascade_gust;
		if (i == 2) {
			short_slope = normal_sample.xy * scales.w * normal_strength * detail_filter * cascade_gust;
			short_weight = scales.w * normal_strength * detail_filter * cascade_gust;
		}
		peak_mask = max(peak_mask, normal_sample.z * detail_filter);
		breaking_mask = max(breaking_mask,
			normal_sample.a * detail_filter);
	}
	if (fft_surface) {
		gradient = clamp(ocean_world_gradient(deformation, height_gradient, 0.08),
			vec2(-4.0), vec2(4.0)) * normal_strength;
		gradient += unresolved_gradient;
	}
	if (short_weight > 0.0) {
		// A second, turned and rescaled reading of the shortest tile at equal
		// share keeps its slope variance and breaks its repetition.
		mat2 turn = mat2(vec2(0.8, 0.6), vec2(-0.6, 0.8));
		float turned_scale = map_scales[2].x * 0.83;
		vec2 turned = textureGrad(normals, vec3(turn * world_uv * turned_scale + vec2(0.37, 0.61), 2.0),
			turn * dFdx(world_uv) * turned_scale, turn * dFdy(world_uv) * turned_scale).xy;
		gradient += ((transpose(turn) * turned * short_weight + short_slope) * sqrt(0.5) - short_slope);
	}
	if (local_waves_enabled) {
		vec2 position = interaction_world_xz;
		float epsilon = 0.25;
		gradient += vec2(local_surface(position + vec2(epsilon, 0.0)).x
				- local_surface(position - vec2(epsilon, 0.0)).x,
			local_surface(position + vec2(0.0, epsilon)).x
				- local_surface(position - vec2(0.0, epsilon)).x) / (2.0 * epsilon);
	}
#ifdef OCEAN_SIM
	if (swe_inside) {
		// A weak bore is one cell wide: unfiltered, its flank mirrors the sky as a thin line.
		float soft = max(3.0 * shore_domain / float(textureSize(shore_field, 0).x), swe_mesh_cover.z);
		vec2 sim_gradient = 0.25 * (ocean_shore_gradient(shore_field, interaction_world_xz + vec2(soft, soft), shore_domain)
			+ ocean_shore_gradient(shore_field, interaction_world_xz + vec2(-soft, soft), shore_domain)
			+ ocean_shore_gradient(shore_field, interaction_world_xz + vec2(soft, -soft), shore_domain)
			+ ocean_shore_gradient(shore_field, interaction_world_xz - vec2(soft, soft), shore_domain));
		// The normal of the total drawn displacement, never an average of slopes.
		vec3 here = vec3(drawn.shift.x, drawn.height, drawn.shift.y);
		vec3 on_x = dFdx(here);
		vec3 on_y = dFdy(here);
		float quad = world_dx.x * world_dy.y - world_dx.y * world_dy.x;
		float per_quad = abs(quad) > 1e-12 ? 1.0 / quad : 0.0;
		vec3 along_x = (on_x * world_dy.y - on_y * world_dx.y) * per_quad;
		vec3 along_z = (on_y * world_dx.x - on_x * world_dy.x) * per_quad;
		vec3 tangent_x = vec3(1.0, 0.0, 0.0) + drawn_mesh.xyx * along_x;
		vec3 tangent_z = vec3(0.0, 0.0, 1.0) + drawn_mesh.xyx * along_z;
		vec3 face_normal = cross(tangent_z, tangent_x);
		vec2 drawn_gradient = clamp(-face_normal.xz / max(face_normal.y, 0.12), vec2(-6.0), vec2(6.0));
		drawn_steep = smoothstep(0.7, 1.5, length(drawn_gradient)) * swe_sea.x;
		float ripple_fade = smoothstep(0.1, 1.4, swe_sea.w);
		float thin_fade = smoothstep(0.1, 0.6, swe_sea.w) * (1.0 - smoothstep(0.08, 0.35, length(sim_gradient)));
		gradient = mix(clamp(sim_gradient, vec2(-1.0), vec2(1.0)) + shore_detail_gradient * swe_fade * thin_fade,
			drawn_gradient + gradient * ripple_fade, swe_sea.x);
		breaking_mask *= swe_sea.x;
		peak_mask *= swe_sea.x;
	}
#endif
	// Distance de-sharpening (perf/aliasing trade): the base 250 m to 1.5 km
	// range is scaled by the quality profile or the detail-distance slider.
	float detail_distance_scale = max(detail_distance_m / 1500.0, 0.25);
	float far_sharpness = mix(1.0, 0.35,
		smoothstep(250.0 * detail_distance_scale,
			1500.0 * detail_distance_scale, dist));
	gradient *= far_sharpness;
	peak_mask *= far_sharpness;
	float far_foam_blend = 0.0;
	bool read_near_foam = foam_near_enabled && foam_feedback_enabled;
#ifdef OCEAN_SIM
	// A coast only reads it for the whitecaps of a gale.
	read_near_foam = read_near_foam && (!swe_mode || gust_speed_m_s > coast_whitecap_wind_m_s.x);
#endif
	if (read_near_foam) {
		vec2 near_coverage = sample_foam_near(world_uv, world_dx, world_dy);
		foam_history = near_coverage.r;
		foam_fresh = near_coverage.g;
		far_foam_blend = smoothstep(foam_domains.z * 0.375,
			foam_domains.z * 0.5, length(world_uv - foam_near_center));
		if (far_foam_blend > 0.0) {
			vec2 far_mean = clamp(sample_foam_mean(), vec2(0.0), vec2(1.0));
			foam_history = mix(foam_history, far_mean.r, far_foam_blend);
			foam_fresh = mix(foam_fresh, far_mean.g, far_foam_blend);
		}
	}
	crest_factor = clamp(peak_mask, 0.0, 1.0);

	vec2 wind = normalize(wind_direction);
	vec2 across = vec2(-wind.y, wind.x);
	vec2 wind_uv = vec2(dot(world_uv, wind), dot(world_uv, across));
	vec2 macro_gradient = gradient;
	vec2 micro_a_uv = wind_uv * micro_normal_scales.x
		+ vec2(sim_time * 0.006, -sim_time * 0.002);
	vec2 micro_a_dx = dFdx(wind_uv) * micro_normal_scales.x;
	vec2 micro_a_dy = dFdy(wind_uv) * micro_normal_scales.x;
	vec2 micro_a_filter_dx = micro_a_dx * 0.55;
	vec2 micro_a_filter_dy = micro_a_dy * 0.55;
	vec3 micro_a;
	if (micro_supersample) {
		micro_a = (
			texture(micro_normal, micro_a_uv + micro_a_filter_dx + micro_a_filter_dy).rgb
			+ texture(micro_normal, micro_a_uv + micro_a_filter_dx - micro_a_filter_dy).rgb
			+ texture(micro_normal, micro_a_uv - micro_a_filter_dx + micro_a_filter_dy).rgb
			+ texture(micro_normal, micro_a_uv - micro_a_filter_dx - micro_a_filter_dy).rgb) * 0.5 - 1.0;
	} else {
		micro_a = textureGrad(micro_normal, micro_a_uv, micro_a_dx * 2.0, micro_a_dy * 2.0).rgb * 2.0 - 1.0;
	}
	vec2 crossed_uv = vec2(dot(world_uv, normalize(wind + across * 0.65)),
		dot(world_uv, normalize(across - wind * 0.65)));
	vec2 micro_b_uv = crossed_uv * micro_normal_scales.y
		+ vec2(-sim_time * 0.009, sim_time * 0.004);
	vec2 micro_b_dx = dFdx(crossed_uv) * micro_normal_scales.y;
	vec2 micro_b_dy = dFdy(crossed_uv) * micro_normal_scales.y;
	vec2 micro_b_filter_dx = micro_b_dx * 0.55;
	vec2 micro_b_filter_dy = micro_b_dy * 0.55;
	vec3 micro_b;
	if (micro_supersample) {
		micro_b = (
			texture(micro_normal, micro_b_uv + micro_b_filter_dx + micro_b_filter_dy).rgb
			+ texture(micro_normal, micro_b_uv + micro_b_filter_dx - micro_b_filter_dy).rgb
			+ texture(micro_normal, micro_b_uv - micro_b_filter_dx + micro_b_filter_dy).rgb
			+ texture(micro_normal, micro_b_uv - micro_b_filter_dx - micro_b_filter_dy).rgb) * 0.5 - 1.0;
	} else {
		micro_b = textureGrad(micro_normal, micro_b_uv, micro_b_dx * 2.0, micro_b_dy * 2.0).rgb * 2.0 - 1.0;
	}
	float micro_size_px = float(textureSize(micro_normal, 0).x);
	float micro_distance_fade = 1.0 - smoothstep(
		micro_normal_fade_start * detail_distance_scale,
		micro_normal_fade_end * detail_distance_scale, dist);
	vec2 micro_size = vec2(textureSize(micro_normal, 0));
	float micro_texel_footprint = max(
		max(length(micro_a_dx), length(micro_a_dy)),
		max(length(micro_b_dx), length(micro_b_dy))) * max(micro_size.x, micro_size.y);
	float micro_pixel_fade = 1.0 - smoothstep(6.0, 18.0, micro_texel_footprint);
	float micro_unit_variance = micro_texture_variance * 1.3844;
	float micro_amplitude = micro_normal_strength * mix(1.0, 1.18, ultra_detail) * gust;
	vec2 micro_slope = (micro_a.xy + micro_b.xy * 0.62) * micro_amplitude
		* micro_distance_fade * micro_pixel_fade;
	float shore_micro = 1.0;
#ifdef OCEAN_SIM
	if (swe_inside) {
		shore_micro = mix(smoothstep(0.02, 0.4, swe_sea.w), 1.0, swe_sea.x);
		// Ripples on a steep thin face are seen stretched into bright vertical ticks.
		float steep = smoothstep(0.08, 0.35, length(ocean_shore_gradient(shore_field, interaction_world_xz,
			shore_domain)));
		shore_micro *= mix(smoothstep(0.1, 0.6, swe_sea.w) * (1.0 - steep), 1.0, swe_sea.x);
	}
#endif
	gradient += (wind * micro_slope.x + across * micro_slope.y) * shore_micro;
	// The sun glint sees the whole capillary budget as real slopes, spread over
	// ripple octaves; only what the mip chain averages out widens its lobe.
	float gust_capillary_variance = capillary_slope_variance * gust * gust;
	float ripple_scale = sqrt(gust_capillary_variance / max(micro_texture_variance, 1e-4));
	// A slow warp bends the tile grid of the long ripples out of straight lines.
	vec2 warped_uv = wind_uv + 2.0 * vec2(sin(wind_uv.y * 0.083 + 1.3) + sin(wind_uv.y * 0.037),
		sin(wind_uv.x * 0.071) + sin(wind_uv.x * 0.029 + 2.1));
	vec2 warped_dx = dFdx(warped_uv);
	vec2 warped_dy = dFdy(warped_uv);
	float lost_fraction = 0.0;
	vec2 ripple_slope = vec2(0.0);
	for (int i = 0; i < glint_octaves; i++) {
		// Each copy of the map is turned its own way so their lines never stack.
		float angle = 0.31 + 1.65 * float(i);
		mat2 turn = mat2(vec2(cos(angle), sin(angle)), vec2(-sin(angle), cos(angle)));
		float scale = 1.0 / glint_tiles_m[i];
		vec2 uv = turn * warped_uv * scale
			+ vec2(0.6, -0.8) * sim_time * 0.04 * scale * float(i + 1);
		vec2 dx = turn * warped_dx * scale;
		vec2 dy = turn * warped_dy * scale;
		float major = max(length(dx), length(dy));
		float minor = abs(dx.x * dy.y - dx.y * dy.x) / max(major, 1e-8);
		// The sampler is 4x anisotropic.
		float lod = log2(max(max(minor, major / 4.0) * micro_size_px, 1.0));
		// Facets are either drawn or folded into the lobe: a half-resolved octave
		// is only grain.
		float resolved = 1.0 - smoothstep(1.0, 3.0, lod);
		// Share of the map's slope variance its mip `lod` no longer holds.
		float mip_lost = smoothstep(0.5, 4.5, lod);
		lost_fraction += (1.0 - (1.0 - mip_lost) * resolved * resolved) * glint_weights[i];
		ripple_slope += transpose(turn) * (textureGrad(micro_normal, uv, dx, dy).rg * 2.0 - 1.0)
			* sqrt(glint_weights[i]) * resolved;
	}
	// Octaves the tier skips only widen the lobe.
	for (int i = glint_octaves; i < GLINT_OCTAVES; i++) {
		lost_fraction += glint_weights[i];
	}
	vec2 glint_gradient = macro_gradient
		+ (wind * ripple_slope.x + across * ripple_slope.y) * ripple_scale * shore_micro;
#ifdef OCEAN_SIM
	float foam_cover = 0.0;
	float foam_age = 0.0;
	// The foam's own coordinate: where it is seen minus the distance it was carried.
	FoamHome home = FoamHome(interaction_world_xz, interaction_world_xz, 0.0);
	vec2 seen_dx = dFdx(interaction_world_xz);
	vec2 seen_dy = dFdy(interaction_world_xz);
#endif
	float persistent_foam = clamp(foam_history * foam_strength, 0.0, 1.0);
	float fresh_foam = clamp(foam_fresh * foam_strength, 0.0, 1.0);
	float coverage = clamp(fresh_foam + persistent_foam, 0.0, 1.0);
	float fresh_share = fresh_foam / max(fresh_foam + persistent_foam, 1e-3);
#ifdef OCEAN_SIM
	if (swe_inside) {
		// One foam: the solver's tracer inside its window, the drawn front alone beyond.
		vec4 laid = foam_laid(interaction_world_xz);
		home = foam_home(interaction_world_xz);
		float window = 1.0 - smoothstep(shore_domain * 0.5 - 16.0, shore_domain * 0.5 - 4.0,
			max(abs(interaction_world_xz.x), abs(interaction_world_xz.y)));
		// Just outside a patch the filtered cover is not nil yet but has no age: read as new it outlines the patch.
		foam_age = mix(0.15, foam_laid_age(laid), window);
		foam_cover = mix(clamp(drawn.foam, 0.0, 1.0),
			foam_shown(mix(laid.x, swe_mesh_cover.x, swe_mesh_cover.y)), window);
		// The map learns of the foam a moment late: on the wave its own foam counts at once.
		foam_cover = max(mix(foam_cover, clamp(drawn.foam, 0.0, 1.0), drawn_steep), drawn.foam * swe_sea.x);
		foam_age = mix(foam_age, min(foam_age, 0.1), max(drawn_steep, drawn_renewed(drawn.roller) * swe_sea.x));
		// Whitecaps of the wind sea, where it still rules and in a gale only: lone specks are not a sea state.
		float caps = coverage * swe_sea.x * smoothstep(coast_whitecap_wind_m_s.x, coast_whitecap_wind_m_s.y, gust_speed_m_s);
		foam_age = mix(mix(0.5, 0.1, fresh_share), foam_age, smoothstep(0.0, 0.1, foam_cover - caps));
		foam_cover = max(foam_cover, caps);
		coverage = foam_cover * (1.0 - foam_age);
	}
#endif
	float breakup_detail = max(ultra_detail, step(512.0, map_size));
	float aeration = coverage;
	// Across-view size of a pixel on the water: what a pattern can still show.
	float pixel_width = abs(world_dx.x * world_dy.y - world_dx.y * world_dy.x)
		/ max(pixel_footprint, 1e-6);
	float storm = smoothstep(18.0, 28.0, gust_speed_m_s);
	foam_far = smoothstep(0.0, 1.5, clamp(log2(pixel_width / 0.05), 0.0, 6.0));
#ifdef OCEAN_SIM
	foam_factor = 0.0;
	vec3 foam_tone = vec3(1.0);
	float foam_milk = 0.0;
	vec2 foam_relief = vec2(0.0);
	if (swe_inside && max(abs(interaction_world_xz.x), abs(interaction_world_xz.y)) < shore_domain * 0.5) {
		// Bubbles still under the surface around young foam: gone in a second or two.
		const vec2 around[4] = vec2[4](vec2(0.8, 0.0), vec2(-0.8, 0.0), vec2(0.0, 0.8), vec2(0.0, -0.8));
		for (int tap = foam_milk_wide ? 0 : 4; tap < 5; tap++) {
			vec4 near_by = ocean_shore_roll(swe_foam, interaction_world_xz + (tap < 4 ? around[tap] : vec2(0.0)),
				shore_domain);
			foam_milk += near_by.x * drawn_young(near_by.y / max(near_by.x, 1e-4))
				* (tap < 4 ? 0.15 : (foam_milk_wide ? 0.4 : 1.0));
		}
	}
	if (foam_cover > 0.004) {
		vec2 heading = drawn.field.heading;
		vec2 sunward = sun_direction.xz / max(length(sun_direction.xz), 1e-4);
		DrawnFoamInput look;
		mat2 to_roll = mat2(vec2(-heading.y, heading.x), vec2(heading));
		look.roll_dx = mix(seen_dx, world_dx, swe_sea.x) * to_roll;
		look.roll_dy = mix(seen_dy, world_dy, swe_sea.x) * to_roll;
		look.cover = foam_cover;
		look.age = foam_age;
		look.heaped = drawn_heaped(foam_cover, foam_age, drawn.roller, swe_sea.x) * smoothstep(0.02, 0.4, foam_cover);
		look.water_depth = swe_sea.w;
		look.pixel_m = pixel_width;
		look.distance_m = dist;
		look.sun_roll = vec2(dot(sunward, vec2(-heading.y, heading.x)), dot(sunward, heading));
		look.sun_world = sunward;
		// What the roller leaves behind stays with the water, out at sea as well.
		look.big = swe_sea.x * smoothstep(0.02, 0.3, drawn.roller);
		look.lifted = mix(1.0, clamp(wave_height / max(drawn.size * 0.75, 0.3), 0.0, 1.0),
			swe_sea.x * smoothstep(0.05, 0.4, drawn.roller));
		// Read down the face, not from above: a hanging lip would draw the lace out into bars.
		vec2 climb = heading * drawn.height * swe_sea.x;
		look.lace_a = home.a - climb;
		look.lace_b = home.b - climb;
		look.share_b = home.share_b;
		look.dx = dFdx(interaction_world_xz - climb);
		look.dy = dFdy(interaction_world_xz - climb);
		vec2 on_slope = interaction_world_xz - heading * heap_flow.x;
		look.slope_dx = dFdx(on_slope);
		look.slope_dy = dFdy(on_slope);
		look.turns = drawn_turns(on_slope, heading, heap_flow.y,
			drawn.roll, drawn_speed(drawn.field.depth), sim_time);
		DrawnFoam foam = drawn_foam_look(look);
		foam_factor = foam.opacity;
		foam_tone = foam.tone;
		foam_relief = foam.relief;
	}
#else
	foam_factor = 0.0;
	float thickness = 0.0;
	float heap = 0.5;
	if (coverage > 0.004) {
		vec2 shape = foam_shape(coverage, fresh_share,
			foam_field(world_uv, world_dx, world_dy, fresh_share, pixel_width));
		foam_factor = shape.x;
		// Heaps of 0.5 to 2 m, so a dense sheet is never one flat tone.
		heap = ocean_value_noise(world_uv * 0.7 + ocean_value_noise(world_uv * 0.31) * 3.0) * 0.65
			+ ocean_value_noise(world_uv * 1.9 + 7.0) * 0.35;
		heap = mix(0.5, smoothstep(0.2, 0.8, heap), 1.0 - smoothstep(0.2, 0.8, pixel_width));
		thickness = shape.y * mix(1.0, 0.45 + 1.1 * heap, 1.0 - smoothstep(0.2, 0.8, pixel_width));
	}
	// Relief from the thickness itself, so foam catches the light.
	vec2 foam_relief = vec2(0.0);
	float dense = smoothstep(0.75, 1.0, foam_factor);
	float foam_height = foam_factor * thickness * 0.16 + dense * heap * 0.3;
	float height_dx = dFdx(foam_height);
	float height_dy = dFdy(foam_height);
	float area = world_dx.x * world_dy.y - world_dx.y * world_dy.x;
	if (breakup_detail > 0.5 && abs(area) > 1e-9) {
		foam_relief = clamp(vec2(world_dy.y * height_dx - world_dx.y * height_dy,
			world_dx.x * height_dy - world_dy.x * height_dx) / area, vec2(-0.6), vec2(0.6))
			* (1.0 - smoothstep(0.08, 0.4, pixel_footprint));
	}
#endif
#ifdef OCEAN_SIM
	gradient = mix(gradient, macro_gradient, 0.9 * foam_factor);
#else
	gradient = mix(gradient, macro_gradient, clamp(foam_factor * 0.2, 0.0, 0.8));
#endif
	vec3 world_normal = normalize(vec3(-gradient.x, 1.0, -gradient.y));
	vec3 roughness_normal = world_normal;
	vec3 normal_dx = dFdx(roughness_normal);
	vec3 normal_dy = dFdy(roughness_normal);
	float normal_variance = min(0.5 * (dot(normal_dx, normal_dx)
		+ dot(normal_dy, normal_dy)), 1.0);
	float micro_resolved = micro_distance_fade * micro_pixel_fade
		* (1.0 - smoothstep(1.0, 8.0, micro_texel_footprint));
	float total_slope_variance = cascade_slope_variance.x + cascade_slope_variance.y
		+ cascade_slope_variance.z;
#ifdef OCEAN_SIM
	total_slope_variance -= cascade_slope_variance.x;
#endif
	float slope_variance = unresolved_slope_variance * normal_strength * normal_strength
		+ (1.0 - far_sharpness * far_sharpness)
			* max(total_slope_variance - unresolved_slope_variance, 0.0)
		+ max(gust_capillary_variance - micro_unit_variance * micro_amplitude
			* micro_amplitude * micro_resolved * micro_resolved, 0.001);
	// alpha^2 = two per-axis variances, i.e. the two-axis total kept here.
	glint_normal = normalize((VIEW_MATRIX
		* vec4(-glint_gradient.x, 1.0, -glint_gradient.y, 0.0)).xyz);
	vec3 glint_dx = dFdx(glint_normal);
	vec3 glint_dy = dFdy(glint_normal);
	float glint_variance = slope_variance - max(gust_capillary_variance - micro_unit_variance
			* micro_amplitude * micro_amplitude * micro_resolved * micro_resolved, 0.001)
		+ gust_capillary_variance * lost_fraction;
	// Linear slope change across one pixel: variance d^2 / 12 per axis.
	sun_alpha = clamp(sqrt(glint_variance + min((dot(glint_dx, glint_dx)
		+ dot(glint_dy, glint_dy)) * 0.25, 0.18)), max(sun_disk_radius, 0.002), 0.7);
	glint_weight = 0.0;
	crest_thickness = 0.0;
	NORMAL = normalize((VIEW_MATRIX * vec4(world_normal, 0.0)).xyz);

	float depth_raw = texture(depth_texture, SCREEN_UV).r;
	float depth_lin = PROJECTION_MATRIX[3][2] / (depth_raw + PROJECTION_MATRIX[2][2]);
	float scene_depth = depth_lin + VERTEX.z;
	float signed_thickness = scene_depth
		* (INV_VIEW_MATRIX * vec4(VERTEX / VERTEX.z, 0.0)).y;
	float water_thickness = max(signed_thickness, 0.0);
#ifdef OCEAN_SIM
	// The lip of the uprush is finer than a solver cell: it comes from the depth under this pixel.
	if (swe_inside && swe_sea.x < 0.5) {
		vec2 going = ocean_shore_roll(shore_field, interaction_world_xz, shore_domain).yz;
		vec2 origin = mix(home.a, home.b, home.share_b);
		float torn = ocean_value_noise(origin * 7.0) * 0.65 + ocean_value_noise(origin * 23.0 + 5.0) * 0.35;
		// The sheet ends in small tongues that go with the water, a few centimetres of beach high.
		water_thickness = max(water_thickness - (1.0 - smoothstep(0.05, 0.2, swe_sea.w))
			* (0.018 * ocean_value_noise(origin * 1.6) + 0.008 * ocean_value_noise(origin * 5.3 + 3.0)), 0.0);
		// Only a sheet that carries foam has a lip: no line of its own on the sand.
		foam_factor = max(foam_factor, (1.0 - smoothstep(0.004, 0.012 + 0.03 * torn, water_thickness))
			* smoothstep(0.25, 0.7, dot(going, drawn.field.heading)) * (1.0 - smoothstep(0.08, 0.2, swe_sea.w))
			* smoothstep(0.03, 0.2, swe_cover) * mix(0.2, 0.75, smoothstep(0.25, 0.75, torn)));
	}
#endif

	// Branch on which side of the interface the CAMERA is, never on the triangle
	// winding. Seen from near water level the far sea is edge-on, so the lee
	// slope of every wave (and every displaced crack filler) is back-facing
	// while still being the top of the water: FRONT_FACING would send those to
	// the underside path, whose down-pointing normal kills the diffuse and the
	// fresnel -> long black bands and black sawtooth at the horizon.
	if (!camera_underwater) {
		float n_dot_v = clamp(dot(VIEW, NORMAL), 0.0, 1.0);
		float rms_slope = sqrt(0.5 * slope_variance);
		// Bruneton 2010: mean Fresnel of a rough sea.
		fresnel = REFLECTANCE + (1.0 - REFLECTANCE)
			* pow(1.0 - n_dot_v, 5.0 * exp(-2.69 * rms_slope))
			/ (1.0 + 22.7 * pow(rms_slope, 1.5));

		vec3 world_ray = normalize((INV_VIEW_MATRIX * vec4(-VIEW, 0.0)).xyz);
		float refraction_fade = 1.0;
#ifdef OCEAN_SIM
		// A thin sheet does not bend the view, and the screen edge has nothing to lend.
		refraction_fade = smoothstep(0.0, 0.5, water_thickness)
			* smoothstep(0.0, 0.08, min(SCREEN_UV.y, 1.0 - SCREEN_UV.y));
#endif
#ifdef OCEAN_SIM
		// Only the tilt away from flat water bends the view: the bare view normal shifted the whole bed.
		vec2 bend = NORMAL.xy - (VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xy;
#else
		vec2 bend = NORMAL.xy;
#endif
		vec2 ref_uv = SCREEN_UV + bend * refraction_strength * refraction_fade / max(dist * 0.2, 1.0);
		ref_uv = clamp(ref_uv, vec2(0.001), vec2(0.999));
		float r_raw = texture(depth_texture, ref_uv).r;
		float r_lin = PROJECTION_MATRIX[3][2] / (r_raw + PROJECTION_MATRIX[2][2]);
		// Refracted sample in front of the surface (depth closer than the
		// water plane): fall back to unrefracted (anti-ghosting guard).
		if (r_lin + VERTEX.z < 0.0) {
			ref_uv = SCREEN_UV;
			r_raw = depth_raw;
			r_lin = depth_lin;
		}
		vec3 transmission = vec3(0.0);
		vec3 bed_radiance = vec3(0.0);
		vec3 body_color = water_color.rgb;
		if (r_raw > 0.0) {
			float view_path = max(r_lin + VERTEX.z, 0.0) * dist / max(-VERTEX.z, 0.01);
			float ray_down = -world_ray.y;
			// Upward rays cross a crest, not a water column over a bed.
			float depth_m = view_path * mix(1.0, max(ray_down, 0.04), smoothstep(-0.02, 0.02, ray_down));
			float refracted_cosine = sqrt(1.0 - (1.0 - clamp(ray_down * ray_down, 0.0, 1.0)) / (1.33 * 1.33));
			// A storm stirs sand into the shallows and every sea carries bubbles under foam.
			float shallows = 0.0;
#ifdef OCEAN_SIM
			shallows = 1.0 - smoothstep(3.0, 10.0, swe_sea.z);
#endif
			float churn = smoothstep(13.0, 26.0, gust_speed_m_s);
			float murk_per_m = churn * mix(0.4, 0.6, shallows) + aeration * mix(0.15, 0.6, churn);
			transmission = exp(-((water_absorption_per_m + particle_scatter_per_m) * water_turbidity
				+ murk_per_m) * depth_m * (1.0 + 1.0 / refracted_cosine));
			// Light scattered in a thin column is turquoise, a deep one the body colour.
			body_color = mix(color_shallow.rgb, water_color.rgb, 1.0 - exp(-depth_m * 0.2));
			vec3 murk = mix(vec3(0.15, 0.13, 0.085), vec3(0.07, 0.105, 0.09),
				smoothstep(0.3, 2.5, depth_m));
			// Offshore, churned water keeps its own colour over a solid under it.
			body_color = mix(body_color, water_color.rgb, churn * (1.0 - shallows));
			body_color = mix(body_color, murk, clamp(churn * shallows * 0.85
				+ aeration * mix(0.1, 0.45, churn), 0.0, 0.9));
			bed_radiance = textureLod(screen_texture, ref_uv,
				pow(1.0 - transmission.g, 2.5) * 2.5).rgb;
		}

		vec3 reflected_view = normalize(reflect(-VIEW, NORMAL));
		vec3 reflected_world = normalize((INV_VIEW_MATRIX * vec4(reflected_view, 0.0)).xyz);
		// A rough far sea never mirrors below the horizon.
		reflected_world.y = max(reflected_world.y, 0.35 * rms_slope);
		vec3 reflected_sky = ocean_sky_radiance(normalize(reflected_world), 0.0);
		// Clouds are looked up without the micro ripples, over the spread of the
		// slopes: a rough sea mirrors a blurred sky.
		if (cloud_reflection_enabled) {
			vec3 smooth_normal = normalize(vec3(-macro_gradient.x, 1.0, -macro_gradient.y));
			vec3 axis = reflect(world_ray, smooth_normal);
			axis.y = max(axis.y, max(0.35 * rms_slope, 0.02));
			axis = normalize(axis);
			vec3 side = normalize(cross(axis, vec3(0.0, 1.0, 0.0)) + vec3(1e-5, 0.0, 0.0));
			vec3 lift = cross(side, axis);
			vec3 cloud_light = vec3(0.0);
			float cloud_cover = 0.0;
			for (int i = 0; i < cloud_taps; i++) {
				float radius = sqrt((float(i) + 0.5) / float(cloud_taps));
				float angle = float(i) * 2.399963;
				vec3 direction = normalize(axis + (side * cos(angle) * 0.6
					+ lift * sin(angle) * 1.6) * radius * rms_slope);
				vec3 in_view = (VIEW_MATRIX * vec4(direction, 0.0)).xyz;
				if (in_view.z > -0.02) {
					continue;
				}
				vec4 clip = PROJECTION_MATRIX * vec4(in_view, 0.0);
				vec2 uv = clip.xy / max(clip.w, 1e-4) * 0.5 + 0.5;
				float edge = min(min(uv.x, 1.0 - uv.x), min(uv.y, 1.0 - uv.y));
				if (edge <= 0.0) {
					continue;
				}
				vec4 layer = ocean_cloud_layer(textureLod(cloud_reflection, uv, 0.0));
				float weight = layer.a * smoothstep(0.0, 0.16, edge);
				cloud_light += layer.rgb * weight;
				cloud_cover += weight;
			}
			reflected_sky = reflected_sky * (1.0 - cloud_cover / float(cloud_taps))
				+ cloud_light / float(cloud_taps);
		}

		vec3 foam_tint = foam_color.rgb * mix(0.96, 1.04, fresh_share);
		foam_tint = clamp(foam_tint, vec3(0.0), vec3(1.0));
		ROUGHNESS = sqrt(sun_alpha);
		SPECULAR = 0.0;
#ifdef OCEAN_SIM
		// Never brighter than 0.8 before its own shading.
		foam_tint = min(foam_tint, vec3(0.8)) * foam_tone;
#else
		// A thin film scatters back less than a thick one.
		foam_tint *= mix(mix(0.72, 0.6, storm), 1.08, smoothstep(0.0, 1.0, thickness))
			// Hollows between the heaps stay grey even where full sun would clip.
			* mix(1.0, mix(0.68, 1.0, heap), dense);
#endif
#ifdef OCEAN_SIM
		// A milky layer of bubbles under the surface tints the water light turquoise.
		float milk = clamp(foam_milk, 0.0, 1.0) * 0.65;
		body_color = mix(body_color, vec3(0.4, 0.66, 0.66), milk);
		transmission *= 1.0 - milk;
#endif
		ALBEDO = mix(body_color * (1.0 - transmission), foam_tint, foam_factor);
		EMISSION = (reflected_sky * fresnel * sky_reflection_strength
			+ bed_radiance * transmission * (1.0 - fresnel)) * (1.0 - foam_factor);
		glint_weight = sun_glitter_strength * (1.0 - foam_factor);
		// Sun through a thin crest: water above the mean level, on the face turned
		// to the viewer while the sun stands behind it.
		vec2 to_camera = -world_ray.xz / max(length(world_ray.xz), 1e-4);
		float sun_ahead = clamp(dot(-to_camera, sun_direction.xz
			/ max(length(sun_direction.xz), 1e-4)), 0.0, 1.0);
		// Thin water only: the pinched, folding top of a wave, not its flank.
		float pinch = 1.0 - ((1.0 + deformation.x) * (1.0 + deformation.y)
			- deformation.z * deformation.z);
		crest_thickness = smoothstep(0.3, 0.8, wave_height / max(significant_height_m, 0.1))
			* smoothstep(0.15, 0.6, pinch)
			* smoothstep(0.06, 0.3, dot(world_normal.xz, to_camera))
			* sun_ahead * sun_ahead
			// Light only comes through a crest towards a near-level eye, and only a
			// sea with metre-high waves has wedges to light.
			* (1.0 - smoothstep(0.25, 0.6, -world_ray.y))
			* smoothstep(0.8, 2.0, significant_height_m)
			* (1.0 - 0.7 * smoothstep(60.0, 220.0, dist));
		if (dot(foam_relief, foam_relief) > 0.0) {
			NORMAL = normalize((VIEW_MATRIX * vec4(normalize(world_normal
				- vec3(foam_relief.x, 0.0, foam_relief.y)), 0.0)).xyz);
		}
#ifdef OCEAN_SIM
		// Sun through the thin top of a wave about to break.
		crest_thickness = drawn.crest * swe_sea.x * smoothstep(0.02, 0.35, dot(world_normal.xz, to_camera))
			* (0.3 + 0.7 * sun_ahead) * (1.0 - smoothstep(0.3, 0.7, -world_ray.y));
		breaking_mask = 0.0;
#endif
		// Writing FOG replaces the engine fog for this material: haze exists once.
		vec2 flat_ray = world_ray.xz / max(length(world_ray.xz), 1e-4);
		FOG = vec4(ocean_sky_radiance(vec3(flat_ray.x, 0.0, flat_ray.y), 0.0),
			1.0 - exp(-dist * aerial_density));
		if (debug_view == 1) {
			float debug_wavelength = geometry_cascade >= 0
				? cascade_wavelength(geometry_cascade) : cascade_wavelengths.x;
			float height_range = max(debug_wavelength * 0.04, 0.35);
			float height_debug = clamp(0.5 + wave_height / (height_range * 2.0),
				0.0, 1.0);
			ALBEDO = mix(vec3(0.18), vec3(0.86), height_debug);
			EMISSION = ALBEDO * 0.45;
			ROUGHNESS = 0.8;
			foam_factor = 0.0;
		} else if (debug_view == 2) {
			ALBEDO = world_normal * 0.5 + 0.5;
			EMISSION = ALBEDO * 0.4;
			ROUGHNESS = 1.0;
		} else if (debug_view == 3) {
			ALBEDO = vec3(crest_factor);
			EMISSION = ALBEDO;
			ROUGHNESS = 1.0;
		} else if (debug_view == 4) {
			ALBEDO = vec3(foam_factor);
			EMISSION = ALBEDO;
			ROUGHNESS = 1.0;
		} else if (debug_view == 5) {
			ALBEDO = vec3(smoothstep(0.0015, 0.018, foam_fresh));
			EMISSION = ALBEDO;
			ROUGHNESS = 1.0;
		} else if (debug_view == 6) {
			ALBEDO = vec3(smoothstep(0.003, 0.055, foam_history));
			EMISSION = ALBEDO;
			ROUGHNESS = 1.0;
		} else if (debug_view == 7) {
			ALBEDO = vec3(breaking_mask);
			EMISSION = ALBEDO;
			ROUGHNESS = 1.0;
		}
		if (debug_view > 0) {
			FOG = vec4(0.0);
			glint_weight = 0.0;
			crest_thickness = 0.0;
		}
	} else {
		// Viewer submerged: every fragment is the underside of the interface —
		// refracted view of the air above, grazing angles falling into total
		// internal reflection toward the water body color.
		NORMAL = -NORMAL;
		float ndv = clamp(dot(VIEW, NORMAL), 0.0, 1.0);
		vec2 ref_uv = SCREEN_UV + NORMAL.xy * refraction_strength * 4.0;
		ref_uv = clamp(ref_uv, vec2(0.001), vec2(0.999));
		vec3 above = textureLod(screen_texture, ref_uv, 0.0).rgb;
		float tir = 1.0 - smoothstep(0.35, 0.65, ndv);
		foam_factor *= 0.8; // folded crests are breaking water: show the churn
		fresnel = 0.0;      // no sun glints through the interface
		ALBEDO = mix(mix(above * color_shallow.rgb * 1.5, color_shallow.rgb * 0.6, tir),
			foam_color.rgb * 0.85, foam_factor);
			ROUGHNESS = 0.2;
			SPECULAR = 0.1;
			EMISSION = vec3(0.0);
			FOG = vec4(underwater_fog_color, 1.0 - exp(-dist * underwater_fog_density));
		}
#ifdef OCEAN_SIM
	ALPHA = 1.0;
	if (swe_inside && depth_raw > 0.0) {
		ALPHA = max(smoothstep(0.0, 0.1, water_thickness), foam_factor * smoothstep(0.0, 0.012, water_thickness));
	}
#endif
	if (debug_view == 8) {
		ALBEDO = vec3(0.0);
		EMISSION = vec3(foam_factor, clamp(dist / 2000.0, 0.0, 1.0), 1.0);
		ROUGHNESS = 1.0;
		METALLIC = 0.0;
		SPECULAR = 0.0;
	}
}

float smith_lambda(float cos_theta, float alpha) {
	float cos_sq = max(cos_theta * cos_theta, 1e-6);
	return 0.5 * (sqrt(1.0 + alpha * alpha * max(1.0 - cos_sq, 0.0) / cos_sq) - 1.0);
}

// Sea slopes are Gaussian (Cox-Munk): no heavy tail lifting the water between glints.
float slope_distribution(float cos_theta, float alpha) {
	float a_sq = alpha * alpha;
	float cos_sq = max(cos_theta * cos_theta, 1e-4);
	return exp((cos_sq - 1.0) / (cos_sq * a_sq)) / (PI * a_sq * cos_sq * cos_sq);
}

void light() {
	if (debug_view != 8) {
		float dot_nl = dot(NORMAL, LIGHT);
		float n_l = clamp(dot_nl, 0.0, 1.0);
		float glint_nl = clamp(dot(glint_normal, LIGHT), 0.0, 1.0);
		float n_v = clamp(dot(glint_normal, VIEW), 0.02, 1.0);
		float direct = ATTENUATION;
		float soft = ATTENUATION;
		if (LIGHT_IS_DIRECTIONAL) {
			float cloud = ocean_cloud_shadow(interaction_world_xz);
			direct = ATTENUATION * cloud * ocean_sun_visibility();
			soft = mix(0.4, 1.0, ATTENUATION) * mix(0.5, 1.0, cloud);
		}
		if (glint_nl > 0.0 && glint_weight > 0.0) {
			vec3 halfway = normalize(LIGHT + VIEW);
			float distribution = slope_distribution(clamp(dot(glint_normal, halfway), 0.0, 1.0), sun_alpha);
			float visibility = 1.0 / (1.0 + smith_lambda(n_v, sun_alpha) + smith_lambda(glint_nl, sun_alpha));
			float reflectance = REFLECTANCE + (1.0 - REFLECTANCE)
				* pow(1.0 - clamp(dot(VIEW, halfway), 0.0, 1.0), 5.0);
			// LIGHT_COLOR already carries PI and D carries 1 / PI.
			SPECULAR_LIGHT += min(distribution * reflectance * visibility / (4.0 * n_v), 60.0)
				* glint_weight * direct * LIGHT_COLOR;
		}
		// Sunlight filtered by the water it crosses. A low sun has no blue or green
		// left to give, so what comes through keeps the sun's own colour.
		vec3 through = mix(color_shallow.rgb * vec3(1.0, 1.0, 0.7),
			vec3(dot(color_shallow.rgb, vec3(0.2126, 0.7152, 0.0722))),
			1.0 - smoothstep(0.08, 0.35, sun_direction.y));
		SPECULAR_LIGHT += through * sss_strength * 0.8 * crest_thickness
			* (1.0 - fresnel) * (1.0 - foam_factor) * ATTENUATION * ocean_sun_visibility()
			* LIGHT_COLOR / PI;
		// Without a sun disk the body keeps a steeper slope response, the only
		// relief an overcast sea has seen from above.
		float wrapped = mix(0.38 * max(dot_nl * 0.68 + 0.32, 0.0),
			0.45 * clamp(0.35 + (dot_nl - sun_direction.y) * 2.5, 0.0, 1.0), 1.0 - ocean_sun_visibility());
		float body = wrapped * (1.0 - fresnel);
		// From afar the wave faces are what is left of the relief: lean them harder
		// about the level sea, lee darker and crest lighter.
#ifdef OCEAN_SIM
		float foam_lit = 0.45 + 0.55 * n_l;
#else
		float foam_lit = max(0.65 + 0.35 * n_l + 0.9 * foam_far * (dot_nl - sun_direction.y), 0.3);
#endif
		float foam_shade = LIGHT_IS_DIRECTIONAL ? mix(0.75, 1.0, soft) : soft;
		DIFFUSE_LIGHT += mix(body * soft, foam_lit * foam_shade, foam_factor) * LIGHT_COLOR / PI;
	}
}
