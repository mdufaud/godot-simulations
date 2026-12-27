class_name OceanWhitewater
extends Node3D
## White water of the drawn waves: heaps of foam, drops and mist as GPU particles that
## look for the breaking fronts by themselves, whatever the coast.

const PROCESS_SHADER := preload("res://shaders/ocean/ocean_whitewater_process.gdshader")
const DRAW_SHADER := preload("res://shaders/ocean/ocean_whitewater.gdshader")
const ATLAS_PATH := "res://resources/ocean/whitewater_atlas.bin"
const ATLAS_SIZE_PX := 1024
## The particles are born in a box ahead of the camera, wider from high up.
const REACH_M := 42.0
const MAX_REACH_M := 80.0

var _process_materials: Array[ShaderMaterial] = []
var _particles: Array[GPUParticles3D] = []
var _full_amounts: Array[int] = []
var _last_time_s := -1.0


func build(waves: OceanDrawnWaves) -> void:
	var atlas := OceanDrawnWaves.load_mipmapped(ATLAS_PATH, ATLAS_SIZE_PX, Image.FORMAT_RGBA8, 4)
	var counts := [waves.config.puffs, waves.config.drops, waves.config.mist]
	for kind in counts.size():
		var process := ShaderMaterial.new()
		process.shader = PROCESS_SHADER
		process.set_shader_parameter("kind", kind)
		process.set_shader_parameter("drawn_profile", waves.profile_texture)
		process.set_shader_parameter("drawn_travel", waves.travel_texture)
		process.set_shader_parameter("drawn_params", waves.params())
		process.set_shader_parameter("drawn_waves", waves.train())
		process.set_shader_parameter("impacts", waves.impacts)
		process.set_shader_parameter("impact_arrivals", waves.impact_arrivals)
		process.set_shader_parameter("impact_count", waves.impacts.size())
		process.set_shader_parameter("wind_m_s", waves.config.wind_m_s)
		var draw := ShaderMaterial.new()
		draw.shader = DRAW_SHADER
		# The water is a transparent pass too and writes depth: mist last, puffs over drops.
		draw.render_priority = [2, 1, 3][kind]
		draw.set_shader_parameter("kind", kind)
		draw.set_shader_parameter("atlas", atlas)
		var quad := QuadMesh.new()
		quad.material = draw
		var particles := GPUParticles3D.new()
		particles.amount = counts[kind]
		# The shader keeps its own lives: the engine never restarts a particle.
		particles.lifetime = 36000.0
		particles.explosiveness = 1.0
		particles.fixed_fps = 0
		particles.interpolate = false
		particles.local_coords = false
		particles.process_material = process
		particles.draw_pass_1 = quad
		particles.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
		particles.custom_aabb = AABB(Vector3(-200.0, -20.0, -200.0), Vector3(400.0, 60.0, 400.0))
		add_child(particles)
		_process_materials.append(process)
		_particles.append(particles)
		_full_amounts.append(counts[kind])


func set_density(share: float) -> void:
	for index in _particles.size():
		var amount := maxi(roundi(_full_amounts[index] * share), 1)
		if _particles[index].amount != amount:
			_particles[index].amount = amount


func bind_shore(breaker: Texture2D, foam: Texture2D, domain_m: float) -> void:
	for process in _process_materials:
		process.set_shader_parameter("shore_breaker", breaker)
		process.set_shader_parameter("swe_foam", foam)
		process.set_shader_parameter("shore_domain", domain_m)


func update_state(time_s: float, camera: Camera3D) -> void:
	var step := clampf(time_s - _last_time_s, 0.0, 0.05) if _last_time_s >= 0.0 else 0.0
	_last_time_s = time_s
	var forward := -camera.global_basis.z
	var flat := Vector2(forward.x, forward.z)
	var reach := minf(REACH_M + camera.global_position.y, MAX_REACH_M)
	var focus := Vector2(camera.global_position.x, camera.global_position.z) + flat * reach * 0.8
	for process in _process_materials:
		process.set_shader_parameter("sim_time", time_s)
		process.set_shader_parameter("step_s", step)
		process.set_shader_parameter("spawn_area", Vector4(focus.x, focus.y, reach, reach))
