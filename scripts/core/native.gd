class_name Native
extends RefCounted
## The C++ kernels of addons/physics_native/physics_native.gdextension: the only version of what they compute.
## The library is not in git: native/build.sh makes it, and tests/run_tests.sh keeps it up to date.


## A new instance of the kernel class `name`, or null when the extension is not loaded.
static func kernel(name: StringName) -> Object:
	if ClassDB.class_exists(name):
		return ClassDB.instantiate(name)
	push_error("%s is not loaded: run native/build.sh" % name)
	return null
