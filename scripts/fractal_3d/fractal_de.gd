class_name FractalDE
## CPU distance estimators of shaders/fractal_3d/fractal_3d.gdshader (distance
## only, no trap), in float64: the flight of FreeFlyCamera and the collision
## bound stay exact down to scales a float32 position cannot hold.
## Do NOT diverge from the GLSL, from FractalReference (the same maps, taken
## relative to the camera) or from FractalKernels (the C++ port, bit-identical).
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
	if Native.enabled and _native != null and _native.has_method(&"evaluate_at"):
		return _native.evaluate_at(x, y, z, fractal_type, iterations, detail_iterations,
			scale, klein_r, klein_i, klein_box_x, klein_box_z, mbox_scale, mbox_fold_limit,
			mbox_min_radius, mbox_fixed_radius, rotation)

	match fractal_type:
		0:
			return _apollonian(x, y, z, iterations, detail_iterations, scale)
		1:
			return _menger(x, y, z, iterations + detail_iterations)
		2:
			return _jos_kleinian(x, y, z, iterations + detail_iterations, klein_r, klein_i,
				klein_box_x, klein_box_z)
		_:
			return _mandelbox(x, y, z, iterations + detail_iterations, mbox_scale,
				mbox_fold_limit, mbox_min_radius, mbox_fixed_radius, rotation)


static func _apollonian(x: float, y: float, z: float, iterations: int,
		detail_iterations: int, scale: float) -> float:
	var s := 1.0
	var x1 := x + 1.0
	var y1 := y + 1.0
	var z1 := z + 1.0
	var x2 := x - 1.0
	var y2 := y - 1.0
	var z2 := z - 1.0
	var total := mini(iterations + detail_iterations, APOLLONIAN_MAX_ITERATIONS)

	for i in total:
		# Left on the parity of the base count, whose estimate it keeps.
		if i >= iterations and ((i - iterations) & 1) == 0:
			var dx := x - x2
			var dy := y - y2
			var dz := z - z2
			if dx * dx + dy * dy + dz * dz < CYCLE_EPSILON2:
				break
		x2 = x1
		y2 = y1
		z2 = z1
		x1 = x
		y1 = y
		z1 = z
		x = -1.0 + 2.0 * _fract(0.5 * x + 0.5)
		y = -1.0 + 2.0 * _fract(0.5 * y + 0.5)
		z = -1.0 + 2.0 * _fract(0.5 * z + 0.5)
		var r2 := maxf(x * x + y * y + z * z, 1e-9)
		var k := scale / r2
		x *= k
		y *= k
		z *= k
		s *= k

	return 0.25 * absf(y) / absf(s)


static func _menger(x: float, y: float, z: float, iterations: int) -> float:
	var d := -1e10
	var s := 1.0
	var total := mini(iterations, MENGER_MAX_ITERATIONS)

	for i in total:
		var ax := fposmod(x * s, 2.0) - 1.0
		var ay := fposmod(y * s, 2.0) - 1.0
		var az := fposmod(z * s, 2.0) - 1.0
		s *= 3.0
		var rx := absf(1.0 - 3.0 * absf(ax))
		var ry := absf(1.0 - 3.0 * absf(ay))
		var rz := absf(1.0 - 3.0 * absf(az))
		var c := (minf(maxf(rx, ry), minf(maxf(ry, rz), maxf(rz, rx))) - 1.0) / s
		d = maxf(d, c)

	return d


static func _jos_kleinian(x: float, y: float, z: float, iterations: int, a: float, b: float,
		bx: float, bz: float) -> float:
	var lx := x + 1.0
	var ly := y + 1.0
	var lz := z + 1.0
	var llx := x - 1.0
	var lly := y - 1.0
	var llz := z - 1.0
	var df := 1.0
	var f := signf(b)
	var total := mini(iterations, KLEIN_MAX_ITERATIONS)

	for i in total:
		x += b / a * y
		x = fposmod(x + bx, 2.0 * bx) - bx
		z = fposmod(z + bz, 2.0 * bz) - bz
		x -= b / a * y
		if y >= a * 0.5 + f * (2.0 * a - 1.95) / 4.0 * signf(x + b * 0.5) \
				* (1.0 - exp(-(7.2 - (1.95 - a) * 15.0) * absf(x + b * 0.5))):
			x = -b - x
			y = a - y
			z = -z
		var ir := 1.0 / maxf(x * x + y * y + z * z, 1e-12)
		x *= -ir
		y *= -ir
		z *= -ir
		x = -b - x
		y = a + y
		df *= maxf(1.0, ir)
		var ex := x - llx
		var ey := y - lly
		var ez := z - llz
		if ex * ex + ey * ey + ez * ez < 1e-5:
			break
		llx = lx
		lly = ly
		llz = lz
		lx = x
		ly = y
		lz = z

	var top := minf(y, a - y)
	return minf(top, 0.3) / maxf(df, 2.0)


static func _mandelbox(x: float, y: float, z: float, iterations: int, scale: float,
		fold_limit: float, min_radius: float, fixed_radius: float,
		rotation: PackedFloat64Array) -> float:
	var px := x
	var py := y
	var pz := z
	var dr := 1.0
	var m2 := min_radius * min_radius
	var f2 := fixed_radius * fixed_radius
	var total := mini(iterations, MBOX_MAX_ITERATIONS)
	var second := false
	var dist_first := 0.0
	var blend := 1.0
	var amazing := not rotation.is_empty()
	var limit_y := UNFOLDED_LIMIT if amazing else fold_limit

	for i in total:
		x = clampf(x, -fold_limit, fold_limit) * 2.0 - x
		y = clampf(y, -limit_y, limit_y) * 2.0 - y
		z = clampf(z, -fold_limit, fold_limit) * 2.0 - z
		var r2 := x * x + y * y + z * z
		var k := 1.0
		if r2 < m2:
			k = f2 / m2
		elif r2 < f2:
			k = f2 / r2
		x *= k
		y *= k
		z *= k
		dr *= k
		if amazing:
			var sx := scale * x
			var sy := scale * y
			var sz := scale * z
			x = rotation[0] * sx + rotation[1] * sy + rotation[2] * sz + pz
			y = rotation[3] * sx + rotation[4] * sy + rotation[5] * sz + py
			z = rotation[6] * sx + rotation[7] * sy + rotation[8] * sz + px
		else:
			x = scale * x + px
			y = scale * y + py
			z = scale * z + pz
		dr = dr * absf(scale) + 1.0
		if x * x + y * y + z * z > MBOX_BAILOUT_R2:
			if second:
				break
			var radius := sqrt(x * x + y * y + z * z)
			dist_first = radius / absf(dr)
			blend = mbox_escape_blend(radius, scale)
			if blend >= 1.0:
				break
			second = true

	var dist := sqrt(x * x + y * y + z * z) / absf(dr)
	return lerpf(dist, dist_first, blend) if second else dist


static func _fract(x: float) -> float:
	return x - floor(x)
