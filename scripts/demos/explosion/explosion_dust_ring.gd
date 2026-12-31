class_name ExplosionDustRing extends Node3D

const Puffs := preload("res://scripts/demos/explosion/explosion_dust_puffs.gd")
const SHADER := preload("res://shaders/explosion/shock_ring.gdshader")
## The dust bank at the foot of a big blast's front: rounded nose ahead of the front radius, tail behind it, puffs of unequal height.
const NOSE_M := 110.0
const TAIL_M := Vector2(300.0, 750.0)
## The tail reaches its full length over this much travel of the front.
const TAIL_GROWTH_M := 1600.0
const HEIGHT_M := Vector2(175.0, 245.0)
const EXTINCTION_PER_M := 0.015
const BILLOW_M := 260.0
const PUFF_M := 380.0
const CLIMB_MPS := 22.0
const NOISE_RADIUS_M := 2000.0
const LIT_COLOR := Color(0.83, 0.76, 0.62)
const SHADE_COLOR := Color(0.52, 0.48, 0.42)
const GLOW_COLOR := Color(1.0, 0.6, 0.3)
const GLOW_S := 1.0
const GLOW_REACH_M := 1500.0
const LENS_FADE_M := Vector2(250.0, 1200.0)
## Visual layer of the dust and of the condensation cloud, which are marched at half resolution; 16 is the fire volume's.
const HALF_RES_LAYER := 32
## Over the fire volume's half-res composite, which has priority 1.
const COMPOSITE_PRIORITY := 2
const UPSAMPLE_RADIUS := 1.5
## The dust rises over the first range, then settles, thins and is gone by the end of the second.
## Puffs across one tile of the noise the dust and the condensation cloud are shaped with, and its texels per side.
const PUFF_CELLS := 6
const PUFF_TEXELS := 96
const APPEAR_S := Vector2(0.3, 1.0)
const FADE_S := Vector2(5.0, 9.0)
const SETTLED_HEIGHT_SHARE := 0.55

## World direction towards the sun the dust is lit from.
static var sun_dir := Vector3.UP

static var _screen_mesh: QuadMesh
static var _puff_noise: NoiseTexture3D

var system: ExplosionSystem

var _rings: Array[Dictionary] = []
# One pass for the dust and the cloud, on while a bank lives: the bank outlives the cloud.
var _half_res: HalfResVolumePass


func start() -> void:
	assert(system != null)
	# The texture bakes on a thread: ask for it before the first blast.
	puff_noise()
	system.detonated.connect(_on_detonated)


## Follows the charge's front law on the ground under the charge; a new big blast replaces the old dust.
func _on_detonated(origin: Vector3, charge: ExplosionCharge, _carry_velocity: Vector3) -> void:
	if ExplosionFx.is_small_blast(charge):
		Puffs.burst(self, Vector3(origin.x, 0.1, origin.z), charge)
		return
	var speed_mps := system.blast_speed_mps(charge)
	if speed_mps <= 0.0 or charge.blast_radius_m <= charge.final_radius_m():
		return
	clear()
	var bank := MeshInstance3D.new()
	bank.mesh = _shared_screen_mesh()
	bank.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	# The vertex stage covers the screen wherever the node stands: never cull it.
	bank.custom_aabb = AABB(Vector3.ONE * -1e5, Vector3.ONE * 2e5)
	bank.position = origin
	bank.set_instance_shader_parameter("core_share_m", charge.final_radius_m())
	add_child(bank)
	var ring := {bank = bank, charge = charge, speed_mps = speed_mps, t_s = 0.0}
	_rings.append(ring)
	_place(ring)
	_show_half_res(bank)


func _process(delta: float) -> void:
	var dt := system.step_s(delta)
	for i in range(_rings.size() - 1, -1, -1):
		var ring := _rings[i]
		ring.t_s += dt
		if ring.t_s >= FADE_S.y:
			_free_ring(i)
		else:
			_place(ring)
	if _half_res != null:
		_half_res.update()


func _show_half_res(bank: MeshInstance3D) -> void:
	if _half_res == null:
		var camera := get_viewport().get_camera_3d()
		if camera == null:
			return
		_half_res = HalfResVolumePass.new()
		_half_res.volume = bank
		_half_res.volume_material = bank.mesh.surface_get_material(0)
		_half_res.camera = camera
		_half_res.main_viewport = get_viewport()
		_half_res.layer = HALF_RES_LAYER
		_half_res.composite_priority = COMPOSITE_PRIORITY
		add_child(_half_res)
		_half_res.start()
		_half_res.set_upsample_parameter("filter_radius", UPSAMPLE_RADIUS)
	_half_res.volume = bank
	_half_res.set_enabled(true)


func _place(ring: Dictionary) -> void:
	var bank: MeshInstance3D = ring.bank
	var age_s: float = ring.t_s
	var radius_m: float = ring.charge.front_radius_m(age_s, ring.speed_mps)
	var settle := smoothstep(FADE_S.x, FADE_S.y, age_s)
	bank.set_instance_shader_parameter("dust_front_m", radius_m)
	bank.set_instance_shader_parameter("dust_tail_m",
		lerpf(TAIL_M.x, TAIL_M.y, clampf((radius_m - ring.charge.final_radius_m()) / TAIL_GROWTH_M, 0.0, 1.0)))
	bank.set_instance_shader_parameter("dust_age_s", age_s)
	bank.set_instance_shader_parameter("dust_strength", smoothstep(APPEAR_S.x, APPEAR_S.y, age_s) * (1.0 - settle))
	bank.set_instance_shader_parameter("dust_height_scale", lerpf(1.0, SETTLED_HEIGHT_SHARE, settle))
	bank.set_instance_shader_parameter("sun_dir", sun_dir)


func clear() -> void:
	while not _rings.is_empty():
		_free_ring(0)


func _free_ring(index: int) -> void:
	_rings[index].bank.queue_free()
	_rings.remove_at(index)
	if _rings.is_empty() and _half_res != null:
		_half_res.set_enabled(false)


static func _material() -> ShaderMaterial:
	var material := ShaderMaterial.new()
	material.shader = SHADER
	material.render_priority = 2
	var values := {dust_pass = true, dust_nose_m = NOSE_M, dust_height_m = HEIGHT_M, dust_extinction_per_m = EXTINCTION_PER_M,
		dust_billow_m = BILLOW_M, dust_puff_m = PUFF_M, dust_climb_mps = CLIMB_MPS, dust_noise_radius_m = NOISE_RADIUS_M,
		dust_lit_color = LIT_COLOR, dust_shade_color = SHADE_COLOR, dust_glow_color = GLOW_COLOR, dust_glow_s = GLOW_S,
		dust_glow_reach_m = GLOW_REACH_M, dust_lens_fade_m = LENS_FADE_M,
		puff_noise = puff_noise(), puff_cells = float(PUFF_CELLS)}
	for key: String in values:
		material.set_shader_parameter(key, values[key])
	return material


static func puff_noise() -> NoiseTexture3D:
	if _puff_noise == null:
		var noise := FastNoiseLite.new()
		noise.noise_type = FastNoiseLite.TYPE_CELLULAR
		noise.cellular_return_type = FastNoiseLite.RETURN_DISTANCE
		noise.fractal_type = FastNoiseLite.FRACTAL_NONE
		noise.frequency = float(PUFF_CELLS) / PUFF_TEXELS
		_puff_noise = NoiseTexture3D.new()
		_puff_noise.width = PUFF_TEXELS
		_puff_noise.height = PUFF_TEXELS
		_puff_noise.depth = PUFF_TEXELS
		_puff_noise.seamless = true
		_puff_noise.noise = noise
	return _puff_noise


static func _shared_screen_mesh() -> QuadMesh:
	if _screen_mesh == null:
		_screen_mesh = QuadMesh.new()
		_screen_mesh.size = Vector2(2.0, 2.0)
		_screen_mesh.flip_faces = true
		_screen_mesh.material = _material()
	return _screen_mesh
