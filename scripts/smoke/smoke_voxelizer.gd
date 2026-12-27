class_name SmokeVoxelizer
extends RefCounted
## Solid fraction of closed triangle meshes on the smoke grid, by parity: rays
## along +x through each (y, z) column, sorted hits paired inside/outside, covered
## length accumulated per cell. Odd hit counts drop their last hit, so an open mesh
## never floods the rest of its row. Computed by the C++ SmokeKernels.

static var _native := Native.kernel(&"SmokeKernels")


## [param faces]: world-space triangle soup (Mesh.get_faces() transformed).
## Returns one value per cell, x fastest, in [0, 1].
static func voxelize(faces: PackedVector3Array, origin_m: Vector3, cell_m: float,
		dims: Vector3i, rays_per_axis: int) -> PackedFloat32Array:
	return _native.voxelize(faces, origin_m, cell_m, dims, rays_per_axis)
