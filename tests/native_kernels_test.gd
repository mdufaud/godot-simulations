extends "res://tests/test_case.gd"
## The C++ kernels (addons/physics_native) against results known without them: identities,
## exact volumes, orbits computed with 80 digits.

const MATH := preload("res://scripts/ambient_fluid/ambient_fluid_math.gd")
const CONTROLLER := preload("res://scripts/demos/ambient_fluid_controller.gd")
const PROFILES: Array[AmbientFluidProfile3D] = [
	preload("res://resources/ambient_fluid/sphere_bem.tres"),
	preload("res://resources/ambient_fluid/body_bem.tres"),
	preload("res://resources/ambient_fluid/plate_bem.tres"),
]
const KERNELS: Array[StringName] = [&"AmbientFluidKernels", &"FractalKernels", &"PlanetKernels",
	&"SmokeKernels"]
## Step, c as two double-doubles, then the exact points 60, 90 and 120 of the orbit of 0. In plain float64
## the burning ship one is off by more than 1 before its end.
const ORBITS := [
	[FractalDD.Step.QUADRATIC, [-0.467, 3.0e-17, 0.606, -2.0e-17], [Vector2(-0.9900878296523413, 0.31413355674466037),
		Vector2(-0.6037173040261296, 0.16738224416745417), Vector2(-1.547126592607816, 3.121560834876632)]],
	[FractalDD.Step.BURNING_SHIP, [-0.9, 3.0e-17, -0.693, -2.0e-17], [Vector2(-0.4046364642001754, -0.6094852953943606),
		Vector2(-0.8755738168936907, -0.6889927259421222), Vector2(-0.7474386112992478, -0.19647507997855787)]],
	[FractalDD.Step.TRICORN, [0.316, 3.0e-17, -0.792, -2.0e-17], [Vector2(-0.3946923125534526, -0.008900407688670068),
		Vector2(-0.17303195754216386, -0.18344651226368494), Vector2(5.2329127414310515, -1.1572982819505644)]],
]

var _rng := RandomNumberGenerator.new()


func _initialize() -> void:
	for kernel in KERNELS:
		_check(ClassDB.class_exists(kernel), "%s is not loaded: run native/build.sh" % kernel)
	if _failures == 0:
		_rng.seed = 20261022
		_test_matrices()
		_test_matrix_size_guards()
		_test_clip()
		_test_surface_wrench()
		_test_fractal_orbit()
		_test_planet_unpack()
		_test_smoke_voxelize()
	_finish("native_kernels")


func _random_array(size: int, span: float) -> PackedFloat64Array:
	var values := PackedFloat64Array()
	values.resize(size)
	for index in size:
		values[index] = _rng.randf_range(-span, span)
	return values


func _random_vector(span: float) -> Vector3:
	return Vector3(_rng.randf_range(-span, span), _rng.randf_range(-span, span),
		_rng.randf_range(-span, span))


# The kernels are bound straight to ClassDB, so a caller can bypass the GDScript
# size checks: mismatched sizes must come back empty, not read past the buffer.
func _test_matrix_size_guards() -> void:
	var kernels: Object = ClassDB.instantiate(&"AmbientFluidKernels")
	var short_matrix := PackedFloat64Array([1.0, 2.0, 3.0, 4.0, 5.0])
	_check((kernels.matrix_vector_multiply(short_matrix, _random_array(6, 1.0)) as PackedFloat64Array).is_empty(),
		"matrix_vector_multiply accepted a 5-element matrix for a 6-vector")
	_check((kernels.matrix_inverse(PackedFloat64Array([1.0]), 6, 1.0e-12) as PackedFloat64Array).is_empty(),
		"matrix_inverse accepted a 1-element matrix of size 6")
	_check((kernels.matrix_inverse(_random_array(36, 1.0), -6, 1.0e-12) as PackedFloat64Array).is_empty(),
		"matrix_inverse accepted a negative size")
	var short_surface: Dictionary = kernels.surface_wrench(PackedVector3Array([Vector3.ONE]),
		PackedVector3Array([Vector3.UP]), PackedFloat64Array([1.0]), _random_array(2, 1.0),
		998.0, 0.001, PI * 0.5, 1.0, PackedFloat64Array(), PackedVector3Array())
	_check(int(short_surface.attached_faces) == 0
		and (short_surface.pressure as PackedFloat64Array) == PackedFloat64Array([0, 0, 0, 0, 0, 0]),
		"surface_wrench accepted a 2-element generalized velocity")


func _test_matrices() -> void:
	var worst_inverse := 0.0
	var worst_product := 0.0
	for _case in 100:
		var matrix := _random_array(MATH.MATRIX_SCALARS, 10.0)
		var vector := _random_array(MATH.MATRIX_SIZE, 10.0)
		var column := MATH.zero_matrix()
		for row in MATH.MATRIX_SIZE:
			column[row * MATH.MATRIX_SIZE] = vector[row]
		var product := MATH.matrix_vector_multiply(matrix, vector)
		var expected := MATH.matrix_multiply(matrix, column)
		for row in MATH.MATRIX_SIZE:
			worst_product = maxf(worst_product, absf(product[row] - expected[row * MATH.MATRIX_SIZE]))
		for index in MATH.MATRIX_SIZE:
			matrix[index * MATH.MATRIX_SIZE + index] += 60.0
		var identity := MATH.matrix_multiply(matrix, MATH.matrix_inverse(matrix))
		for index in MATH.MATRIX_SCALARS:
			worst_inverse = maxf(worst_inverse, absf(identity[index] - MATH.identity_matrix()[index]))
	_check(worst_product < 1.0e-12, "matrix_vector_multiply is off by %s" % worst_product)
	_check(worst_inverse < 1.0e-12, "a matrix times its inverse is off by %s" % worst_inverse)
	_check(MATH.matrix_inverse(MATH.zero_matrix()).is_empty(), "a zero matrix got an inverse")
	var broken := MATH.identity_matrix()
	broken[8] = NAN
	_check(MATH.matrix_inverse(broken).is_empty(), "a matrix with a NaN got an inverse")


## What a plane cuts off one side and the other make the whole body, face by face.
func _test_clip() -> void:
	var fixture: Node = CONTROLLER.new()
	for type_index in PROFILES.size():
		var faces: PackedVector3Array = fixture._pool_faces_for(type_index)
		var whole: Dictionary = MATH.clip_convex_mesh_below_plane(faces, Vector3.ZERO, Vector3.UP, 100.0)
		_check(whole.volume_m3 > 0.0 and is_equal_approx(whole.wetted_area_fraction, 1.0), "body %d has no volume" % type_index)
		var cuts := 0
		for _case in 100:
			var normal := _random_vector(1.0).normalized()
			var offset := _rng.randf_range(-0.5, 0.5)
			var below: Dictionary = MATH.clip_convex_mesh_below_plane(faces, Vector3.ZERO, normal, offset)
			var above: Dictionary = MATH.clip_convex_mesh_below_plane(faces, Vector3.ZERO, -normal, -offset)
			_check(absf(below.volume_m3 + above.volume_m3 - whole.volume_m3) < 1.0e-4 * whole.volume_m3,
				"body %d: the two sides of a cut do not make the volume" % type_index)
			_check(absf(below.wetted_area_fraction + above.wetted_area_fraction - 1.0) < 1.0e-4,
				"body %d: the two sides of a cut do not make the surface" % type_index)
			if below.volume_m3 > 1.0e-3 * whole.volume_m3 and above.volume_m3 > 1.0e-3 * whole.volume_m3:
				cuts += 1
				_check(normal.dot(below.centroid_m) < offset and normal.dot(above.centroid_m) > offset,
					"body %d: a cut part has its centre on the other side" % type_index)
				_check(below.waterline_points.size() >= 3, "body %d: a cut without a water line" % type_index)
		_check(cuts > 20, "body %d: only %d cuts went through it" % [type_index, cuts])
	fixture.free()


## Forces oppose the motion, scale with the density, and a body at rest feels none.
func _test_surface_wrench() -> void:
	for profile in PROFILES:
		var wrench := func(velocity: PackedFloat64Array, density: float, viscosity: float) -> Dictionary:
			return MATH.surface_wrench(profile.face_centers_m, profile.face_normals, profile.face_areas_m2,
				velocity, density, viscosity, PI * 0.5, profile.surface_length_m())
		var rest: Dictionary = wrench.call(PackedFloat64Array([0, 0, 0, 0, 0, 0]), 998.0, 0.001)
		_check(rest.attached_faces == 0 and MATH.vector_dot(rest.pressure, rest.pressure) == 0.0
			and MATH.vector_dot(rest.friction, rest.friction) == 0.0, "a body at rest is pushed")
		for _case in 50:
			var velocity := _random_array(MATH.MATRIX_SIZE, 3.0)
			var moving: Dictionary = wrench.call(velocity, 998.0, 0.001002)
			_check(MATH.vector_dot(moving.friction, velocity) < 0.0 and MATH.vector_dot(moving.pressure, velocity) < 0.0,
				"the fluid drives the body")
			_check(moving.attached_faces > 0 and moving.attached_faces < profile.face_areas_m2.size(), "the flow is not split")
			var denser: Dictionary = wrench.call(velocity, 1996.0, 0.0)
			for index in MATH.MATRIX_SIZE:
				_check(absf(denser.pressure[index] - 2.0 * moving.pressure[index]) <= 1.0e-4 * absf(denser.pressure[index]) + 1.0e-6,
					"pressure does not go with the density")


func _test_fractal_orbit() -> void:
	for orbit: Array in ORBITS:
		var points := FractalDD.orbit(orbit[0], PackedFloat64Array([0.0, 0.0, 0.0, 0.0]), PackedFloat64Array(orbit[1]), 121)
		_check(points.size() == 242, "orbit %d has %d values" % [orbit[0], points.size()])
		for index in 3:
			var step := 60 + 30 * index
			var got := Vector2(points[step * 2], points[step * 2 + 1])
			_check(got.distance_to(orbit[2][index]) < 1.0e-6, "orbit %d is at %s after %d steps, not %s" % [
				orbit[0], got, step, orbit[2][index]])
	var escaped := FractalDD.orbit(FractalDD.Step.QUADRATIC, PackedFloat64Array([0.0, 0.0, 0.0, 0.0]),
		PackedFloat64Array([2.0, 0.0, 0.0, 0.0]), 100)
	# 0, 2, 6, 38, 1446, 2090918: cut after the first point past the bailout.
	_check(escaped == PackedFloat32Array([0, 0, 2, 0, 6, 0, 38, 0, 1446, 0, 2090918, 0]), "an escaping orbit gave %s" % escaped)


func _test_smoke_voxelize() -> void:
	var cell := 0.05
	var dims := Vector3i(40, 40, 40)
	var origin := Vector3(-1.0, -1.0, -1.0)
	var box := BoxMesh.new()
	# Whole numbers of rays across y and z: upright, the volume is exact.
	box.size = Vector3(0.93, 0.6, 1.2)
	var torus := TorusMesh.new()
	torus.inner_radius = 0.3
	torus.outer_radius = 0.7
	torus.rings = 96
	torus.ring_segments = 48
	for body: Array in [[box, 0.93 * 0.6 * 1.2], [torus, 2.0 * PI * PI * 0.5 * 0.2 * 0.2]]:
		for turn: Basis in [Basis.IDENTITY, Basis.from_euler(Vector3(0.4, 1.1, -0.7))]:
			var faces: PackedVector3Array = Transform3D(turn, Vector3(0.03, -0.02, 0.01)) * (body[0] as Mesh).get_faces()
			var solid := SmokeVoxelizer.voxelize(faces, origin, cell, dims, 3)
			var volume := 0.0
			var outside := 0
			for value in solid:
				volume += value * cell * cell * cell
				outside += int(value < 0.0 or value > 1.0 + 1.0e-5)
			_check(outside == 0, "%d cells are not a share" % outside)
			_check(absf(volume / body[1] - 1.0) < 0.02, "%s fills %.4f m3, not %.4f" % [body[0].get_class(), volume, body[1]])
			if body[0] == torus:
				_check(solid[20 * 40 * 40 + 20 * 40 + 20] == 0.0, "the hole of the torus is filled")
	_check(SmokeVoxelizer.voxelize(PackedVector3Array(), origin, cell, dims, 3).size() == 64000, "no mesh gave no grid")


func _test_planet_unpack() -> void:
	var floats := PackedFloat32Array()
	floats.resize(1000 * PlanetGenerator.TRI_BYTES / 4)
	for index in floats.size():
		floats[index] = _rng.randf_range(-100.0, 100.0)
	var generator := PlanetGenerator.new()
	generator.triangle_count = 1000
	generator._tri_bytes = floats.to_byte_array()
	generator._unpack_vertices()
	var wrong := 0
	# Each vertex is 8 floats: position.xyz + pad, normal.xyz + pad.
	for index in 3000:
		var o := index * 8
		wrong += int(generator._positions[index] != Vector3(floats[o], floats[o + 1], floats[o + 2])
			or generator._normals[index] != Vector3(floats[o + 4], floats[o + 5], floats[o + 6]))
	_check(generator._positions.size() == 3000 and wrong == 0, "%d vertices were read wrong" % wrong)
