class_name FractalDE
## CPU distance estimators of shaders/fractal_3d/fractal_3d.gdshader (distance
## only, no trap), in float64: the flight of FreeFlyCamera and the collision
## bound stay exact down to scales a float32 position cannot hold. The maps
## themselves are in the C++ FractalKernels: do NOT let them diverge from the
## GLSL or from FractalReference (the same maps, taken relative to the camera).
## fractal_type: 0 Apollonian, 1 Menger (infinite), 2 Kleinian (Jos Leys),
## 3 Mandelbox (Tom Lowe), 4 Amazing Surface (Kali's Amazing Surf: the Mandelbox
## kernel with the y axis unfolded, rotated each step and c.x and c.z swapped; it
## reads "mbox_rotation", a Basis from [method amazing_rotation]).
##
## params: "iterations" is the base count, "detail_iterations" what the shader
## may add where the features are larger than a pixel; the estimators here run
## them all, the shader's level-of-detail cut only drops sub-pixel features.

const APOLLONIAN_MAX_ITERATIONS := 64
const MENGER_MAX_ITERATIONS := 26
const KLEIN_MAX_ITERATIONS := 64
const MBOX_MAX_ITERATIONS := 64
## Squared radius of z past which a Mandelbox point has escaped.
const MBOX_BAILOUT_R2 := 1e4
## Smallest |scale| the Mandelbox estimator accepts: at 1 and under the orbit
## stops expanding and the distance estimate is meaningless.
const MBOX_MIN_SCALE := 1.05
## Fold limit of an unfolded axis: the fold leaves the coordinate untouched.
const UNFOLDED_LIMIT := 1e30
## Amazing Surface min radius, from minR05 in [0.01, 0.9] (min radius = minR05^0.25;
## the sphere fold's fixed radius is 1).
const AMAZING_MIN_RADIUS := 0.31622776601683794
const AMAZING_MAX_RADIUS := 0.9740037464252967
## Amazing Surface |scale| range: from about 1.3 up the set is dust (a fraction of a percent of the
## points survive 64 iterations), and under 1.08 the escape blend no longer spans the radius jump of
## one iteration, so the distance estimate gets steep.
const AMAZING_MIN_SCALE := 1.08
const AMAZING_MAX_SCALE := 1.25
## Squared move of z over two iterations under which the Apollonian orbit sits
## on its 2-cycle: the point is in a void and further iterations add nothing.
const CYCLE_EPSILON2 := 1e-10

static var _native := Native.kernel(&"FractalKernels")


static func mbox_clamp_scale(scale: float, amazing := false) -> float:
	var low := AMAZING_MIN_SCALE if amazing else MBOX_MIN_SCALE
	return clampf(absf(scale), low, AMAZING_MAX_SCALE if amazing else INF) * (-1.0 if scale < 0.0 else 1.0)


static func amazing_min_radius(radius: float) -> float:
	return clampf(radius, AMAZING_MIN_RADIUS, AMAZING_MAX_RADIUS)


## Rotation of an Amazing Surface step, computed once so every estimator uses the same float32 values.
static func amazing_rotation(x_deg: float, y_deg: float, z_deg: float) -> Basis:
	return Basis.from_euler(Vector3(deg_to_rad(x_deg), deg_to_rad(y_deg), deg_to_rad(z_deg)))


## Row-major elements of a rotation, as the estimators and the C++ kernel apply it.
static func rotation_rows(rotation: Basis) -> PackedFloat64Array:
	return PackedFloat64Array([rotation.x.x, rotation.y.x, rotation.z.x,
		rotation.x.y, rotation.y.y, rotation.z.y,
		rotation.x.z, rotation.y.z, rotation.z.z])


## Weight of the first escaped step's estimate: the escape radius is crossed
## at 0 and the estimate of the next step takes over, so the distance has no
## jump where the escape count changes. The next radius is at least |scale| - 1
## times the bailout radius past it, hence the half-width.
static func mbox_escape_blend(radius: float, scale: float) -> float:
	return clampf((radius / sqrt(MBOX_BAILOUT_R2) - 1.0) / (0.5 * (absf(scale) - 1.0)), 0.0, 1.0)


static func evaluate(p: Vector3, params: Dictionary) -> float:
	return evaluate_at(p.x, p.y, p.z, params)


static func evaluate_at(x: float, y: float, z: float, params: Dictionary) -> float:
	var fractal_type: int = params.get("fractal_type", 0)
	var iterations: int = params.get("iterations", 12)
	var detail_iterations: int = params.get("detail_iterations", 0)
	var scale: float = params.get("apollonian_scale", 1.3)
	var klein_r: float = params.get("klein_r", 1.95859103011179)
	var klein_i: float = params.get("klein_i", 0.0112785606117658)
	var klein_box_x: float = params.get("klein_box_x", 1.0)
	var klein_box_z: float = params.get("klein_box_z", 1.0)
	var mbox_scale := mbox_clamp_scale(params.get("mbox_scale", -1.5), fractal_type == 4)
	var mbox_fold_limit: float = params.get("mbox_fold_limit", 1.0)
	var mbox_min_radius: float = params.get("mbox_min_radius", 0.5)
	var mbox_fixed_radius: float = params.get("mbox_fixed_radius", 1.0)
	var rotation := PackedFloat64Array()
	if fractal_type == 4:
		mbox_min_radius = amazing_min_radius(mbox_min_radius)
		mbox_fixed_radius = 1.0
		rotation = rotation_rows(params.get("mbox_rotation", Basis.IDENTITY))
	return _native.evaluate_at(x, y, z, fractal_type, iterations, detail_iterations,
		scale, klein_r, klein_i, klein_box_x, klein_box_z, mbox_scale, mbox_fold_limit,
		mbox_min_radius, mbox_fixed_radius, rotation)


static func _fract(x: float) -> float:
	return x - floor(x)
