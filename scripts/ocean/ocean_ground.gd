class_name OceanGround
extends RefCounted
## Ground over a grid: a Callable (xs, zs) -> heights in metres, row z then x, for any thread.


## False when native/build.sh was never run: there are no coasts then.
static func available() -> bool:
	return ClassDB.class_exists(&"OceanCoastKernels")


## The C++ of the coasts: native/src/ocean_coast_*.cpp.
static func kernel() -> Object:
	return Native.kernel(&"OceanCoastKernels")


## The grid of a ground known point by point: func(world: Vector2) -> float.
static func of_points(sampler: Callable) -> Callable:
	return func(xs: PackedFloat32Array, zs: PackedFloat32Array) -> PackedFloat32Array:
		var rows: Array[PackedFloat32Array] = []
		rows.resize(zs.size())
		var sample := func(z: int) -> void:
			var row := PackedFloat32Array()
			row.resize(xs.size())
			for x in xs.size():
				row[x] = sampler.call(Vector2(xs[x], zs[z]))
			rows[z] = row
		WorkerThreadPool.wait_for_group_task_completion(WorkerThreadPool.add_group_task(sample, zs.size()))
		var heights := PackedFloat32Array()
		for row in rows:
			heights.append_array(row)
		return heights


## `size` cells of `cell_m`, the first one centred on `origin_m`, along either axis.
static func axis(size: int, cell_m: float, origin_m: float) -> PackedFloat32Array:
	var values := PackedFloat32Array()
	values.resize(size)
	for index in size:
		values[index] = origin_m + index * cell_m
	return values
