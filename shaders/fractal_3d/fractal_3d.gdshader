shader_type spatial;
render_mode world_vertex_coords, unshaded, cull_front, depth_draw_always;
// Raymarch inside a large box, in camera-relative coordinates: a point is its
// offset from the camera, carried through the estimator next to the camera's
// own orbit (ref_a..ref_e, iterated in float64 by FractalReference). Float32
// then resolves a fixed fraction of the ray length at any depth, where a world
// position stops at 1e-7. Distance estimators are established formulas
// (iq/Apollonian & Menger, Jos Leys & Knighty/JosKleinian), not invented.
// Do not diverge from scripts/fractal_3d/fractal_de.gd (absolute, float64) and
// fractal_reference.gd (this offset form, CPU mirror).

// 0 Apollonian, 1 Menger (infinite), 2 Kleinian (Jos Leys), 3 Mandelbox (Tom Lowe),
// 4 Amazing Surface (Kali's Amazing Surf: the Mandelbox kernel with y unfolded, rotated by
// mbox_rotation each step, c.x and c.z swapped, fixed radius 1)
uniform int fractal_type : hint_range(0, 4) = 0;
uniform int iterations : hint_range(2, 40) = 12;
// Extra iterations past `iterations`, each run only where its features are
// larger than a pixel: detail keeps appearing while flying in, at no cost far away.
uniform int detail_iterations : hint_range(0, 64) = 0;
// Camera orbit rows, one per iteration: see FractalReference.
uniform vec4 ref_a[65];
uniform vec4 ref_b[65];
uniform vec4 ref_c[65];
uniform vec4 ref_d[65];
uniform vec4 ref_e[65];
// Smallest feature the float64 camera orbit still places, in world units.
uniform float lod_floor = 1e-12;

uniform int max_steps : hint_range(30, 1200) = 480;
uniform float max_dist : hint_range(5.0, 200.0) = 60.0;
// Relative epsilon factor: hit tolerance = epsilon*t. Fine near, coarse far.
uniform float epsilon : hint_range(0.00002, 0.01) = 0.0001;
uniform float pixel_angle = 0.0026;
uniform float pixel_tolerance = 0.08;
// Offset of the rays inside their pixel, in pixels: see FractalAccumulator.
uniform vec2 pixel_jitter = vec2(0.0);
// Rays per pixel and per side: under 1 the view is drawn in the top left corner of the
// buffer, and FractalAccumulator spreads it back. pixel_angle stays that of the full view, so
// the shapes do not depend on it.
uniform float ray_share : hint_range(0.1, 1.0) = 1.0;
uniform float depth_log_min = -44.0;
uniform float depth_log_range = 52.0;
uniform int ao_samples : hint_range(0, 5) = 5;

// --- Apollonian ---
uniform float apollonian_scale : hint_range(1.0, 2.5) = 1.3;

// --- Kleinian (Jos Leys & Knighty — shadertoy.com/view/XlVXzh, Fragmentarium
// "Knighty Collection/JosKleinian.frag") ---
// Kleinian group limit set. Fundamental domain is the slab 0 < y < klein_r
// wrapped in x/z: the camera is enclosed between fractal floor and ceiling by
// construction, tunnels extend forever horizontally.
uniform float klein_r : hint_range(1.8, 1.96) = 1.95859103011179;
uniform float klein_i : hint_range(-0.2, 0.2) = 0.0112785606117658;
uniform float klein_box_x : hint_range(0.3, 2.0) = 1.0;
uniform float klein_box_z : hint_range(0.3, 2.0) = 1.0;

// --- Mandelbox (Tom Lowe): box fold, sphere fold, scale and translate by the
// sample point. |scale| must stay above 1. Needs min_radius < fixed_radius. ---
uniform float mbox_scale : hint_range(-3.0, 3.0) = -1.5;
uniform float mbox_min_scale = 1.05;
uniform float mbox_fold_limit : hint_range(0.1, 3.0) = 1.0;
uniform float mbox_min_radius : hint_range(0.05, 2.0) = 0.5;
uniform float mbox_fixed_radius : hint_range(0.1, 4.0) = 1.0;
uniform mat3 mbox_rotation = mat3(1.0);

// --- Color ---
uniform int palette : hint_range(0, 4) = 0;
uniform float color_speed : hint_range(0.0, 3.0) = 0.3;
uniform float color_offset : hint_range(0.0, 1.0) = 0.0;
// Free distance in view, in world units: sets the reach of the fog, and in a close view the
// colours come from the iterations drawn at that scale.
uniform float view_scale = 1.0;

// With world_vertex_coords, VERTEX is world-space in vertex() but VIEW-space in
// fragment(). Ray direction needs the world position, so pass it via a varying —
// otherwise rotating the camera does not rotate the image.
varying vec3 world_pos;

const int APOLLONIAN_MAX_ITERATIONS = 64;
const int MENGER_MAX_ITERATIONS = 26;
const int KLEIN_MAX_ITERATIONS = 64;
const int MBOX_MAX_ITERATIONS = 64;
// Squared radius of z past which a Mandelbox point has escaped.
const float MBOX_BAILOUT_R2 = 1e4;
// Fold limit of an unfolded axis, and the Amazing Surface min radius and scale ranges (FractalDE).
const float MBOX_UNFOLDED_LIMIT = 1e30;
const float AMAZING_MIN_RADIUS = 0.31622776601683794;
const float AMAZING_MAX_RADIUS = 0.9740037464252967;
const float AMAZING_MIN_SCALE = 1.08;
const float AMAZING_MAX_SCALE = 1.25;
const float MBOX_TRAP_NEAR = 1.0;
const float MBOX_TRAP_SPAN = 3.5;
// Radius over which an orbit on its way out stops weighing on the colour of a close view, and
// the radii one palette unit spans there.
const float MBOX_RADIUS_CAP = 8.0;
const float MBOX_RADIUS_SPAN = 3.0;
const float MBOX_DEPTH_SPAN = 6.0;
const float MBOX_DEPTH_WEIGHT = 0.3;
// Amazing Surface orbits dip to 1..6 across the presets, and the palette is read once over that range.
const float AMAZING_TRAP_NEAR = 1.0;
const float AMAZING_TRAP_SPAN = 5.0;
const float AMAZING_DEPTH_WEIGHT = 0.1;
const float AMAZING_PALETTE_CYCLES = 1.0;
const float AMAZING_SPEC = 0.15;
const float AMAZING_RIM = 0.2;
// dr * lod at which the Mandelbox kernel stops: the skin is off by the bailout radius over dr,
// so it takes 100 to place it within a pixel. The Mandelbox starts from 1, the shape its presets
// show from afar, and reaches it as its features under this size come into view.
const float MBOX_LOD_CUT = 100.0;
const float MBOX_FINE_LOD = 0.01;
const float MBOX_FINE_CUT = 10.0;
// A Mandelbox point that never escaped is on the set: its distance is this
// share of the pixel footprint (lod), which is under the hit tolerance.
const float MBOX_SURFACE_FRACTION = 0.02;
// Feature size from which float32 places an absolute point well enough: the
// offset forms cost up to twice as much and only pay under it.
const float ABSOLUTE_LOD = 5e-5;
// Share of the distance estimate marched per step, per fractal type: the largest that
// loses no piece. Kleinian spheres get holes from 1.0, the Mandelbox from 1.5.
const float MARCH_STEP[5] = {1.5, 0.75, 0.75, 1.0, 1.5};
// Largest stride in multiples of that step: auto-relaxed sphere tracing (Balint and Valasek
// 2018, after Keinert et al. 2014). Only the Kleinian crawls enough along its surfaces to gain.
const float MARCH_RELAX[5] = {1.0, 1.0, 2.0, 1.0, 1.0};
const float SLOPE_MEMORY = 0.4;
// Bisections from the last point outside the set to the one that hit it.
const int MBOX_REFINE_STEPS = 10;
// Amazing Surface bisects up to this many times, stopping once the bracket is under this share of the hit tolerance.
const int AMAZING_REFINE_STEPS = 32;
const float AMAZING_REFINE_FRACTION = 0.05;
// s * lod from which a Menger detail level starts closing its holes.
const float MENGER_FADE_FROM = 0.2;
// Smallest feature an extra iteration is spent on, in pixels.
const float DETAIL_PIXELS = 2.0;
// Centre and width of the colour bell, in octaves of magnification * lod.
const float SCALE_OCTAVE = -5.5;
const float SCALE_OCTAVE_SPAN = 2.0;
// View scales between which the colours pass from the base iterations to the ones in view.
const float CLOSE_VIEW_FROM = 0.1;
const float CLOSE_VIEW_FULL = 0.003;
const float FOG_DENSITY = 0.03;
// View scale under which the fog closes in with the view.
const float FOG_SCALE = 0.3;
// Optical depth at which the fog hides everything: rays stop there.
const float FOG_OPAQUE = 7.0;
// True distance over the estimate, per fractal type: how much shorter than the free length the
// estimators read. Shadows and occlusion compare the two.
const float ESTIMATE_GAIN[5] = {4.0, 1.0, 2.0, 1.0, 1.0};
const float AMBIENT = 0.3;
const float SKY_AMBIENT = 0.08;
const float SUN = 0.95;
// Shadows and occlusion reach a share of the ray length: from inside these closed spaces a
// longer reach puts everything in the dark.
const float SHADOW_REACH = 0.6;
const float SHADOW_HARDNESS = 12.0;
const int SHADOW_STEPS = 24;
const float AO_NEAREST = 0.01;
const float AO_FARTHEST = 0.16;
const float AO_DARKEST = 0.25;

// Share of an iteration in the colour of a close view: a bell over the iterations whose
// features span some 10 to 200 pixels, so the colours change gradually along a dive.
float scale_weight(float magnification, float lod) {
	float octaves = (log2(max(magnification * lod, 1e-30)) - SCALE_OCTAVE) / SCALE_OCTAVE_SPAN;
	return exp(-octaves * octaves);
}

vec2 drawn_share(vec2 size) {
	return ceil(size * ray_share) / size;
}

void vertex() {
	world_pos = VERTEX;
	vec4 clip = PROJECTION_MATRIX * VIEW_MATRIX * vec4(VERTEX, 1.0);
	clip.xy = (clip.xy + clip.w) * drawn_share(VIEWPORT_SIZE) - clip.w;
	POSITION = clip;
}


vec3 cospal(float t, vec3 a, vec3 b, vec3 c, vec3 d) {
	return a + b * cos(6.28318 * (c * t + d));
}

vec3 palette_color(int idx, float t) {
	if (idx == 0) // Nacre: iridescent green <-> magenta
		return cospal(t, vec3(0.5, 0.5, 0.5), vec3(0.45, 0.45, 0.5), vec3(1.0, 0.9, 1.1), vec3(0.30, 0.55, 0.15));
	if (idx == 1) // Rainbow
		return cospal(t, vec3(0.5), vec3(0.5), vec3(1.0), vec3(0.0, 0.33, 0.67));
	if (idx == 2) // Fire / thermal
		return cospal(t, vec3(0.5, 0.35, 0.2), vec3(0.5, 0.35, 0.2), vec3(1.0, 1.0, 1.0), vec3(0.0, 0.1, 0.2));
	if (idx == 3) // Ocean / ice
		return cospal(t, vec3(0.2, 0.5, 0.6), vec3(0.3, 0.4, 0.5), vec3(1.0, 1.0, 1.0), vec3(0.4, 0.2, 0.6));
	return cospal(t, vec3(0.6, 0.5, 0.2), vec3(0.4, 0.4, 0.2), vec3(1.0, 1.0, 0.5), vec3(0.0, 0.15, 0.3)); // Gold
}

// ---- Distance estimators, at the camera plus `d`. ----
// trap, when tracked: x = iterations run (Mandelbox kernel), y = distance to the box centre
// (same), z = closest approach of the orbit to the origin over the base iterations,
// w = mean orbit radius over the iterations drawn at the scale of the view.
// lod = world size under which a feature is not worth an iteration (one pixel
// of the ray reaching the point). Every estimator only adds surface per
// iteration, so a coarser lod never moves the surfaces already there.

// k w - K Z for an inversion of radius^2 `radius2`, w = Z + d, without
// subtracting two near-equal vectors: d' = radius2 (d |Z|^2 - Z (2 Z.d + d.d)) / (|Z|^2 |w|^2).
vec3 inverted_offset(vec3 ref, float ref_r2, vec3 d, float r2, float radius2) {
	return radius2 * (d * ref_r2 - ref * (2.0 * dot(ref, d) + dot(d, d))) / (ref_r2 * r2);
}

// Absolute form, at the world point z (FractalDE), without the orbit trap.
float de_apollonian_absolute(vec3 z, float lod) {
	float s = 1.0;
	int total = min(iterations + detail_iterations, APOLLONIAN_MAX_ITERATIONS);
	vec3 z1 = z + 1.0;
	vec3 z2 = z - 1.0;
	for (int i = 0; i < APOLLONIAN_MAX_ITERATIONS; i++) {
		if (i >= total) break;
		if (i >= iterations) {
			if (s * lod > 1.0) break;
			vec3 dz = z - z2;
			if (((i - iterations) & 1) == 0 && dot(dz, dz) < 1e-10) break;
		}
		z2 = z1;
		z1 = z;
		z -= 2.0 * floor(0.5 * z + 0.5);
		float k = apollonian_scale / max(dot(z, z), 1e-9);
		z *= k;
		s *= k;
	}
	// Signed like the offset form.
	return 0.25 * z.y / max(s, 1e-30);
}

float de_apollonian(vec3 d, float lod, bool track_trap, out vec4 trap) {
	float s = 1.0;
	trap = vec4(1e10);
	vec2 radii = vec2(0.0, 1e-6);
	int total = min(iterations + detail_iterations, APOLLONIAN_MAX_ITERATIONS);
	vec3 z1 = ref_e[0].xyz + d + 1.0;
	vec3 z2 = z1 - 2.0;
	int last = 0;
	for (int i = 0; i < APOLLONIAN_MAX_ITERATIONS; i++) {
		if (i >= total) break;
		vec3 z = ref_e[i].xyz + d;
		if (i >= iterations) {
			if (abs(s) * lod > 1.0) break;
			// Away from the set the orbit settles on a 2-cycle: nothing more to
			// find. Left on the parity of the base count, whose estimate it keeps.
			vec3 dz = z - z2;
			if (((i - iterations) & 1) == 0 && dot(dz, dz) < 1e-10) break;
		}
		z2 = z1;
		z1 = z;
		// Fold: the offset only changes by the cell the point lands in.
		vec3 folded = ref_a[i].xyz;
		d -= 2.0 * floor(0.5 * (folded + d) + 0.5);
		vec3 w = folded + d;
		float r2 = max(dot(w, w), 1e-9);
		if (track_trap) {
			float radius = sqrt(r2);
			if (i < iterations) trap.z = min(trap.z, radius);
			radii += vec2(radius, 1.0) * scale_weight(s, lod);
		}
		d = inverted_offset(folded, ref_a[i].w, d, r2, apollonian_scale);
		s *= apollonian_scale / r2;
		last = i + 1;
	}
	trap.w = radii.x / radii.y;
	// Signed across the surface: calc_normal needs the slope, scene_d folds it.
	return 0.25 * (ref_e[last].y + d.y) / max(abs(s), 1e-30);
}

// |1 - |u|| - 1 for u = cell + f (cell in 0..5, period 6) with no subtraction
// between cell-sized terms: every wall sits on an integer u, and float32
// cannot resolve a 1e-6 view against a cell-sized coordinate.
float menger_axis(float cell, float f) {
	if (cell < 0.5) return -abs(f);
	if (cell < 1.5 || cell > 4.5) return abs(f) - 1.0;
	if (cell < 2.5) return f;
	if (cell < 3.5) return 1.0 - abs(f);
	return -f;
}

float de_menger(vec3 d, float lod, bool track_trap, out vec4 trap) {
	// No bounding box: the mod() grid is periodic, so the sponge tiles all of
	// space — an infinite lattice of tunnels ("Menger Journey" style).
	float dist = -1e10;
	float s = 1.0;
	trap = vec4(1e10);
	vec2 radii = vec2(0.0, 1e-6);
	int total = min(iterations + detail_iterations, MENGER_MAX_ITERATIONS);
	for (int i = 0; i < MENGER_MAX_ITERATIONS; i++) {
		if (i >= total || (i >= iterations && s * lod > 1.0)) break;
		// A detail level closes its holes over the last octaves before its cut
		// (they are 1/s wide): popping them in at pixel size rings the view
		// with aliased pits at every cut distance.
		float closing = i >= iterations ? smoothstep(MENGER_FADE_FROM, 1.0, s * lod) : 0.0;
		vec3 f = ref_a[i].xyz + 3.0 * d * s;
		vec3 shift = round(f);
		f -= shift;
		vec3 cell = mod(ref_b[i].xyz + shift, 6.0);
		s *= 3.0;
		vec3 g = vec3(menger_axis(cell.x, f.x), menger_axis(cell.y, f.y), menger_axis(cell.z, f.z));
		if (track_trap) {
			float radius = length((cell - 6.0 * step(3.5, cell) + f) / 3.0);
			if (i < iterations) trap.z = min(trap.z, radius);
			radii += vec2(radius, 1.0) * scale_weight(s / 3.0, lod);
		}
		float c = (min(max(g.x, g.y), min(max(g.y, g.z), max(g.z, g.x))) - closing) / s;
		dist = max(dist, c);
	}
	trap.w = radii.x / radii.y;
	return dist;
}

bool klein_flips(vec2 p) {
	float a = klein_r;
	float b = klein_i;
	return p.y >= a * 0.5 + sign(b) * (2.0 * a - 1.95) / 4.0 * sign(p.x + b * 0.5)
			* (1.0 - exp(-(7.2 - (1.95 - a) * 15.0) * abs(p.x + b * 0.5)));
}

// Absolute form, at the world point z (FractalDE), without the orbit trap.
float de_jos_kleinian_absolute(vec3 z, float lod) {
	vec3 lz = z + 1.0;
	vec3 llz = z - 1.0;
	float DF = 1.0;
	float a = klein_r;
	float b = klein_i;
	int total = min(iterations + detail_iterations, KLEIN_MAX_ITERATIONS);
	vec2 box = 2.0 * vec2(klein_box_x, klein_box_z);
	for (int i = 0; i < KLEIN_MAX_ITERATIONS; i++) {
		if (i >= total || (i >= iterations && DF * lod > 1.0)) break;
		z.x += b / a * z.y;
		z.xz -= box * floor(z.xz / box + 0.5);
		z.x -= b / a * z.y;
		if (klein_flips(z.xy)) z = vec3(-b, a, 0.0) - z;
		float ir = 1.0 / max(dot(z, z), 1e-12);
		z *= -ir;
		z.x = -b - z.x;
		z.y = a + z.y;
		DF *= max(1.0, ir);
		vec3 dz = z - llz;
		if (dot(dz, dz) < 1e-5) break;
		llz = lz;
		lz = z;
	}
	return min(min(z.y, a - z.y), 0.3) / max(DF, 2.0);
}

float de_jos_kleinian(vec3 d, float lod, bool track_trap, out vec4 trap) {
	// JosKleinian (Jos Leys & Knighty; shadertoy XlVXzh / Fragmentarium Knighty
	// Collection). Shear + wrap + separation-line fold + sphere inversion
	// (TransA). DF uses the conservative max(1,iR) variant from the source.
	vec3 lz = ref_e[0].xyz + d + 1.0;
	vec3 llz = lz - 2.0;
	float DF = 1.0;
	float a = klein_r;
	float b = klein_i;
	trap = vec4(1e10);
	vec2 radii = vec2(0.0, 1e-6);
	int total = min(iterations + detail_iterations, KLEIN_MAX_ITERATIONS);
	int last = 0;
	for (int i = 0; i < KLEIN_MAX_ITERATIONS; i++) {
		if (i >= total || (i >= iterations && DF * lod > 1.0)) break;
		// Shear, wrap by whole cells, unshear: translations only.
		float sheared = d.x + b / a * d.y;
		sheared -= 2.0 * klein_box_x * floor((ref_a[i].x + sheared + klein_box_x) / (2.0 * klein_box_x));
		d.z -= 2.0 * klein_box_z * floor((ref_a[i].y + d.z + klein_box_z) / (2.0 * klein_box_z));
		d.x = sheared - b / a * d.y;
		// Point reflection about C / 2, on the point's own side of the line.
		bool flips = klein_flips(ref_b[i].xy + d.xy);
		bool reference_flips = ref_a[i].z > 0.5;
		if (flips && reference_flips) {
			d = -d;
		} else if (flips) {
			d = ref_c[i].xyz - d;
		} else if (reference_flips) {
			d -= ref_c[i].xyz;
		}
		// Inversion, then the mirror of x.
		vec3 v = ref_d[i].xyz;
		vec3 w = v + d;
		float r2 = max(dot(w, w), 1e-12);
		vec3 q = inverted_offset(v, ref_a[i].w, d, r2, 1.0);
		d = vec3(q.x, -q.y, -q.z);
		DF *= max(1.0, 1.0 / r2);
		last = i + 1;
		vec3 z = ref_e[last].xyz + d;
		if (track_trap) {
			float radius = length(z);
			if (i < iterations) trap.z = min(trap.z, radius);
			radii += vec2(radius, 1.0) * scale_weight(DF, lod);
		}
		if (dot(z - llz, z - llz) < 1e-5) break;
		llz = lz;
		lz = z;
	}
	trap.w = radii.x / radii.y;
	float y = min(ref_e[last].y + d.y, ref_e[last].w - d.y);
	return min(y, 0.3) / max(DF, 2.0);
}

// d + 2 (lo - up) of the box fold, from the gaps of the reference to its walls
// (gp = limit - Z, gm = limit + Z): the fold of Z + d minus the fold of Z with
// no subtraction between wall-sized terms.
float mbox_box_fold(float d, float gp, float gm) {
	float up = 0.0;
	bool z_over = gp < 0.0;
	bool w_over = d > gp;
	if (z_over) up = w_over ? d : gp;
	else if (w_over) up = d - gp;
	float lo = 0.0;
	bool z_under = gm < 0.0;
	bool w_under = d < -gm;
	if (z_under) lo = w_under ? -d : gm;
	else if (w_under) lo = -d - gm;
	return d - 2.0 * up + 2.0 * lo;
}

// exact > 0 runs that many iterations with no escape, cut or clamp: a field that stays smooth
// across the surface, for calc_normal. trap.x returns the count a plain call ran.
float de_mandelbox(vec3 d, float lod, bool track_trap, int exact, out vec4 trap) {
	// The first ref_d[0].x iterations carry only the offset d from the reference
	// orbit (every step has ratio >= |scale| > 1, so past the reference's escape
	// the point is absolute at no loss); 0 rows is the absolute form of FractalDE.
	bool amazing = fractal_type == 4;
	float scale_abs = amazing ? clamp(abs(mbox_scale), AMAZING_MIN_SCALE, AMAZING_MAX_SCALE) : max(abs(mbox_scale), mbox_min_scale);
	float scale = scale_abs * (mbox_scale < 0.0 ? -1.0 : 1.0);
	vec3 limit = amazing ? vec3(mbox_fold_limit, MBOX_UNFOLDED_LIMIT, mbox_fold_limit) : vec3(mbox_fold_limit);
	vec3 d0 = d;
	vec3 p = ref_e[0].xyz + d0;
	vec3 z = p;
	vec3 d0_add = amazing ? d0.zyx : d0;
	vec3 p_add = amazing ? p.zyx : p;
	int n_ref = lod > ABSOLUTE_LOD ? 0 : int(ref_d[0].x + 0.5);
	float dr = 1.0;
	float min_r = amazing ? clamp(mbox_min_radius, AMAZING_MIN_RADIUS, AMAZING_MAX_RADIUS) : mbox_min_radius;
	float m2 = min_r * min_r;
	float f2 = amazing ? 1.0 : mbox_fixed_radius * mbox_fixed_radius;
	trap = vec4(1e10);
	vec2 radii = vec2(0.0, 1e-6);
	int total = exact > 0 ? exact : min(iterations + detail_iterations, MBOX_MAX_ITERATIONS);
	int ran = 0;
	float lod_cut = amazing ? MBOX_LOD_CUT : clamp(MBOX_FINE_LOD / lod, 1.0, MBOX_LOD_CUT);
	bool escaped = false;
	bool second = false;
	float dist_first = 0.0;
	float blend = 1.0;
	for (int i = 0; i < MBOX_MAX_ITERATIONS; i++) {
		if (i >= total || (exact == 0 && i >= iterations && abs(dr) * lod > lod_cut)) break;
		ran = i + 1;
		if (i < n_ref) {
			d = vec3(mbox_box_fold(d.x, ref_a[i].x, ref_b[i].x),
				mbox_box_fold(d.y, ref_a[i].y, ref_b[i].y),
				mbox_box_fold(d.z, ref_a[i].z, ref_b[i].z));
			vec3 v = ref_c[i].xyz;
			float cross_term = 2.0 * dot(v, d) + dot(d, d);
			float below = ref_b[i].w;
			float above = ref_c[i].w;
			float a_w = below + cross_term;
			float b_w = above + cross_term;
			int zone_z = below < 0.0 ? 0 : (above >= 0.0 ? 2 : 1);
			int zone_w = a_w < 0.0 ? 0 : (b_w >= 0.0 ? 2 : 1);
			float drho = 0.0;
			if (zone_z == zone_w) drho = zone_z == 1 ? cross_term : 0.0;
			else if (zone_z == 0) drho = zone_w == 1 ? a_w : f2 - m2;
			else if (zone_z == 1) drho = zone_w == 0 ? -below : -above;
			else drho = zone_w == 1 ? b_w : m2 - f2;
			float rho = ref_a[i].w;
			float rho_w = rho + drho;
			d = f2 * (d * rho - v * drho) / (rho * rho_w);
			dr *= f2 / rho_w;
			d = scale * d;
			if (amazing) d = mbox_rotation * d;
			d = d + d0_add;
			dr = dr * abs(scale) + 1.0;
			vec3 ze = ref_e[i + 1].xyz;
			z = ze + d;
			escaped = ref_e[i + 1].w + 2.0 * dot(ze, d) + dot(d, d) > 0.0;
		} else {
			if (i == n_ref) z = ref_e[i].xyz + d;
			z = clamp(z, -limit, limit) * 2.0 - z;
			float r2 = dot(z, z);
			float k = r2 < m2 ? f2 / m2 : (r2 < f2 ? f2 / r2 : 1.0);
			z *= k;
			dr *= k;
			z = scale * z;
			if (amazing) z = mbox_rotation * z;
			z = z + p_add;
			dr = dr * abs(scale) + 1.0;
			escaped = dot(z, z) > MBOX_BAILOUT_R2;
		}
		if (track_trap) {
			float radius = length(z);
			if (i < iterations) trap.z = min(trap.z, radius);
			if (!escaped) radii += vec2(min(radius, MBOX_RADIUS_CAP), 1.0) * scale_weight(abs(dr), lod);
		}
		if (escaped && exact == 0) {
			if (second) break;
			dist_first = length(z) / abs(dr);
			blend = clamp((length(z) / sqrt(MBOX_BAILOUT_R2) - 1.0) / (0.5 * (abs(scale) - 1.0)), 0.0, 1.0);
			if (blend >= 1.0) break;
			second = true;
		}
	}
	trap.x = float(ran);
	trap.y = length(p);
	trap.w = radii.x / radii.y;
	float dist = length(z) / abs(dr);
	// A coarse skin is the level |z| = bailout after that many iterations: |z| alone slopes
	// across it. A fine one folds within a pixel, where dr has to damp |z|.
	if (exact > 0) return lod_cut >= MBOX_FINE_CUT ? dist : length(z);
	if (second) dist = mix(dist, dist_first, blend);
	// Shader only (the CPU estimators have no level of detail): a point that never escaped is clamped to the surface.
	return escaped ? dist : min(dist, MBOX_SURFACE_FRACTION * lod);
}

// trap.z = closest approach of the orbit to the origin, trap.y = distance of
// the point to the box centre: both vary smoothly across the surface.
float mbox_trap_phase(vec4 trap) {
	bool amazing = fractal_type == 4;
	float orbit = clamp((trap.z - (amazing ? AMAZING_TRAP_NEAR : MBOX_TRAP_NEAR)) / (amazing ? AMAZING_TRAP_SPAN : MBOX_TRAP_SPAN), 0.0, 1.0);
	float depth = clamp(trap.y / MBOX_DEPTH_SPAN, 0.0, 1.0);
	return mix(orbit, depth, amazing ? AMAZING_DEPTH_WEIGHT : MBOX_DEPTH_WEIGHT);
}

float scene(vec3 d, float lod, bool track_trap, out vec4 trap) {
	if (fractal_type == 0) return de_apollonian(d, lod, track_trap, trap);
	if (fractal_type == 1) return de_menger(d, lod, track_trap, trap);
	if (fractal_type == 2) return de_jos_kleinian(d, lod, track_trap, trap);
	return de_mandelbox(d, lod, track_trap, 0, trap);
}

float scene_signed(vec3 d, float lod, int exact) {
	vec4 t;
	if (exact > 0) return de_mandelbox(d, lod, false, exact, t);
	if (lod > ABSOLUTE_LOD) {
		if (fractal_type == 0) return de_apollonian_absolute(ref_e[0].xyz + d, lod);
		if (fractal_type == 2) return de_jos_kleinian_absolute(ref_e[0].xyz + d, lod);
	}
	return scene(d, lod, false, t);
}

float scene_d(vec3 d, float lod) {
	float dist = scene_signed(d, lod, 0);
	return fractal_type == 0 ? abs(dist) : dist;
}

// Everything below is relative to the ray length t, so a view from 1e-9 of a
// surface resolves like one from 1.
float hit_epsilon(float t) {
	return max(max(epsilon, pixel_angle * pixel_tolerance) * t, 0.25 * lod_floor);
}

float pixel_lod(float t) {
	return max(pixel_angle * t * DETAIL_PIXELS, lod_floor);
}

vec3 calc_normal(vec3 p, float t, int exact) {
	// Half a pixel footprint: finer offsets sample DE noise below the pixel and
	// turn into grain on the surface. The Mandelbox kernel passes the iteration
	// count of the hit: samples stopping at different counts snap the normal.
	float e = max(max(hit_epsilon(t) * 2.0, pixel_angle * t * 0.5), lod_floor);
	float lod = pixel_lod(t);
	vec2 k = vec2(1.0, -1.0);
	return normalize(
		k.xyy * scene_signed(p + k.xyy * e, lod, exact) +
		k.yyx * scene_signed(p + k.yyx * e, lod, exact) +
		k.yxy * scene_signed(p + k.yxy * e, lod, exact) +
		k.xxx * scene_signed(p + k.xxx * e, lod, exact));
}

// Free share of a few lengths along the normal. offset in 0..1 slides the lengths between
// their neighbours: averaged over the frames of FractalAccumulator, their bands disappear.
float calc_ao(vec3 p, vec3 n, float t, float offset) {
	float lod = pixel_lod(t);
	float count = float(max(ao_samples, 1));
	float open = 0.0;
	for (int i = 0; i < 5; i++) {
		if (i >= ao_samples) break;
		float reach = t * AO_NEAREST * pow(AO_FARTHEST / AO_NEAREST, (float(i) + offset) / count);
		open += clamp(ESTIMATE_GAIN[fractal_type] * scene_d(p + n * reach, lod) / reach, 0.0, 1.0);
	}
	return ao_samples > 0 ? mix(AO_DARKEST, 1.0, open / count) : 1.0;
}

float calc_shadow(vec3 p, vec3 n, vec3 light, float t, float offset) {
	float lod = pixel_lod(t);
	float pixel = pixel_angle * t;
	vec3 from = p + n * pixel * 4.0;
	float reach = SHADOW_REACH * t;
	float along = pixel * mix(4.0, 8.0, offset);
	float lit = 1.0;
	for (int i = 0; i < SHADOW_STEPS; i++) {
		float free = max(scene_d(from + light * along, lod), 0.0);
		lit = min(lit, SHADOW_HARDNESS * ESTIMATE_GAIN[fractal_type] * free / along);
		if (lit < 0.01 || along > reach) break;
		along += clamp(free * MARCH_STEP[fractal_type], along * 0.08, reach * 0.15);
	}
	return smoothstep(0.0, 1.0, lit);
}

void fragment() {
	vec2 share = drawn_share(VIEWPORT_SIZE);
	if (any(greaterThan(FRAGCOORD.xy, share * VIEWPORT_SIZE))) discard;
	vec3 jitter = vec3(pixel_jitter / share * pixel_angle * -VERTEX.z, 0.0);
	vec3 rd = normalize(world_pos - CAMERA_POSITION_WORLD + mat3(INV_VIEW_MATRIX) * jitter);

	// Nothing is closer than the camera's own free distance: the first march
	// steps need no more detail than a pixel shows at that range.
	float free_distance = max(scene_d(vec3(0.0), lod_floor), 0.0);
	float t = 0.0;
	float d = 0.0;
	bool hit = false;
	bool escaped = false;
	float t_outside = 0.0;
	float march_step = MARCH_STEP[fractal_type];
	float fog_density = FOG_DENSITY * max(1.0, FOG_SCALE / view_scale);
	float reach = min(max_dist, FOG_OPAQUE / fog_density);
	bool crossed = false;
	float radius_before = 0.0;
	float stride = 0.0;
	float slope = -1.0;
	bool relaxed = false;
	for (int i = 0; i < 1200; i++) {
		if (i >= max_steps) break;
		d = scene_d(rd * t, pixel_lod(max(t, free_distance)));
		float radius = d * march_step;
		if (relaxed && stride > radius_before + radius) {
			// The free spheres of the two ends do not touch: something may lie between.
			t += radius_before - stride;
			stride = radius_before;
			slope = -1.0;
			relaxed = false;
			continue;
		}
		float eps = hit_epsilon(t);
		if (d < eps) { hit = true; crossed = true; break; }
		if (stride > 0.0) slope = mix(slope, clamp((radius - radius_before) / stride, -1.0, 0.99), SLOPE_MEMORY);
		float relax = clamp(2.0 / (1.0 - slope), 1.0, MARCH_RELAX[fractal_type]);
		relaxed = relax > 1.0;
		t_outside = t;
		radius_before = radius;
		stride = max(radius * relax, eps * 0.5);
		t += stride;
		if (t > reach) { escaped = true; break; }
	}
	// Out of steps short of max_dist: the ray is crawling along a surface
	// (grazing tunnels), not flying through empty space, so shade what it
	// reached instead of punching a sky-coloured hole.
	if (!hit && !escaped) hit = true;
	// The Mandelbox estimate overshoots: a step can land deep inside the set,
	// where the distance is flat and has no normal. Bisect back to its skin.
	if (crossed && fractal_type >= 3) {
		float outside = t_outside;
		int refine_steps = fractal_type == 4 ? AMAZING_REFINE_STEPS : MBOX_REFINE_STEPS;
		for (int j = 0; j < refine_steps; j++) {
			if (fractal_type == 4 && t - outside < AMAZING_REFINE_FRACTION * hit_epsilon(t)) break;
			float mid = 0.5 * (outside + t);
			if (scene_d(rd * mid, pixel_lod(max(mid, free_distance))) < hit_epsilon(mid)) t = mid;
			else outside = mid;
		}
	}

	vec3 fog_color = vec3(0.02, 0.01, 0.05);
	vec3 col;
	if (hit) {
		vec3 p = rd * t;
		vec4 trap;
		scene(p, pixel_lod(t), true, trap);
		vec3 n = calc_normal(p, t, fractal_type >= 3 ? int(trap.x + 0.5) : 0);
		if (!(dot(n, n) > 0.5)) n = -rd;
		if (fractal_type == 0 || fractal_type == 3) n = faceforward(n, rd, n);
		float ot = fractal_type >= 3 ? mbox_trap_phase(trap) : clamp(trap.z * 0.6, 0.0, 1.0);
		float fres = pow(1.0 - clamp(dot(n, -rd), 0.0, 1.0), 3.0);
		bool amazing = fractal_type == 4;
		float cycles = amazing ? AMAZING_PALETTE_CYCLES : 1.2;
		float shift = (amazing ? 0.0 : fres * 0.8) + TIME * color_speed * 0.15 + color_offset;
		vec3 base = palette_color(palette, ot * cycles + shift);
		// Colours are blended, not palette positions: those would sweep through every hue between.
		float close_view = 1.0 - smoothstep(log2(CLOSE_VIEW_FULL), log2(CLOSE_VIEW_FROM), log2(view_scale));
		float fine = fractal_type >= 3 ? trap.w / MBOX_RADIUS_SPAN : trap.w;
		base = mix(base, palette_color(palette, fine * cycles + shift), close_view);

		vec3 ld = normalize(amazing ? vec3(0.7, 0.45, 0.5) : vec3(0.5, 0.8, 0.4));
		// Interleaved gradient noise, moved along with the ray jitter; steady without it.
		float offset = pixel_jitter == vec2(0.0) ? 0.5 : fract(52.9829189 * fract(dot(FRAGCOORD.xy
				+ 64.0 * pixel_jitter, vec2(0.06711056, 0.00583715))));
		float lambert = max(dot(n, ld), 0.0);
		float sun = lambert > 0.0 ? calc_shadow(p, n, ld, t, offset) : 0.0;
		float diff = AMBIENT + SKY_AMBIENT * n.y + SUN * lambert * sun;
		vec3 h = normalize(ld - rd);
		float spec = pow(max(dot(n, h), 0.0), 32.0) * (amazing ? AMAZING_SPEC : 0.5) * sun;
		float ao = calc_ao(p, n, t, offset);

		col = base * diff * ao + vec3(spec);
		col += base * fres * (amazing ? AMAZING_RIM : 0.5);                     // iridescent rim

		// Full fog, the same colour misses get: surfaces fade into the void
		// instead of ending at a darker hole at max_dist.
		float fog = 1.0 - exp(-t * fog_density);
		col = mix(col, fog_color, fog);
	} else {
		col = fog_color;
	}
	ALBEDO = col;
	// The ray length for FractalAccumulator. ALPHA keeps the box out of the depth
	// prepass, which would march every ray a second time.
	ALPHA = 1.0;
	DEPTH = clamp((log2(max(t, 1e-13)) - depth_log_min) / depth_log_range, 0.0, 1.0);
}
