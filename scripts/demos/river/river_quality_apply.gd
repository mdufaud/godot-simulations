extends RefCounted
# What a quality tier changes in the river demo.


static func apply(values: Dictionary, viewport_guard: ViewportGuard, world: WorldEnvironment, scenery: RefCounted) -> void:
	viewport_guard.set_msaa(values.msaa)
	viewport_guard.set_taa(false)
	var environment := world.environment
	environment.ssao_enabled = values.ssao
	environment.volumetric_fog_enabled = values.volumetric_mist
	environment.volumetric_fog_density = 0.0
	environment.glow_enabled = values.surface_detail == 1.0
	environment.glow_intensity = 0.28
	environment.glow_bloom = 0.0
	environment.glow_hdr_threshold = 1.5
	scenery.set_grass_quality(values.grass_density, values.grass_distance_m, values.grass_detail, values.grass_shadows)
