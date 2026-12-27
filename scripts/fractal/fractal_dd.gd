class_name FractalDD extends RefCounted
## Double-double arithmetic: a value held as a float64 plus the float64 error
## its rounding left behind (hi + lo, |lo| <= ulp(hi) / 2), about 31 significant
## digits. Error-free transforms after Dekker and Knuth: they need plain
## rounding, so the C++ FractalKernels is built without FMA (-ffp-contract=off).
##
## [codeblock]
## var sum := FractalDD.add(a_hi, a_lo, b_hi, b_lo)   # [hi, lo]
## [/codeblock]

## Orbit bailout, squared: far past any escape radius the shader tests.
const ORBIT_ESCAPE2 := 1.0e10

## Orbit step: 0 z^2 + c, 2 burning ship (|x|, |y| first), 3 tricorn (conjugate).
enum Step { QUADRATIC = 0, BURNING_SHIP = 2, TRICORN = 3 }

static var _native := Native.kernel(&"FractalKernels")


static func add(a: float, a_lo: float, b: float, b_lo: float) -> PackedFloat64Array:
	var s := a + b
	var bb := s - a
	var e := (a - (s - bb)) + (b - bb)
	e += a_lo + b_lo
	var hi := s + e
	return PackedFloat64Array([hi, e - (hi - s)])


## Orbit of z0 under the [param step] map, iterated in double-double and
## returned as float32 (x, y) pairs: [param count] points at most, cut after
## the first one past the bailout.
static func orbit(step: int, z0: PackedFloat64Array, c: PackedFloat64Array,
		count: int) -> PackedFloat32Array:
	return _native.orbit(step, z0, c, count)
