class_name FirePresentation extends Node3D
## Everything the fire demo puts on screen: the volume raymarcher's bindings, the
## half-resolution volume pass and the screen-space water surface.
##
## Holds no simulation state — it reads the solver's textures and the SPH position
## texture and owns the Texture3DRD wrappers around them, which is why it also owns
## their teardown. The host must assign [member solver], [member fire_volume]
## and [member camera] before [method start]; [member water] is optional.
##
##     var presentation := FirePresentation.new()
##     presentation.solver = solver
##     presentation.water = water
##     presentation.fire_volume = $FireVolume
##     presentation.camera = player.get_camera()
##     add_child(presentation)
##     presentation.start()

const BLUE_NOISE: Texture2D = preload("res://resources/fire/blue_noise_64.png")
const SPARK_WIND_DRAG := 2.0 ## 1/s
## Smoke look (see [method apply_smoke_look]). Glow fades in over 800..1200 K, the Draper point and the
## temperature emission is visible bright; visible_floor is the one owner of the sample and tile thresholds.
const SMOKE_GLOW_FROM_K := 800.0
const SMOKE_GLOW_FULL_K := 1200.0
const SMOKE_VISIBLE_FLOOR := 0.01
const SMOKE_TILE_SKIP_RATIO := 0.5
const SMOKE_COLD_DETAIL := 0.6
const SMOKE_UPSAMPLE_RADIUS := 1.5
const LIGHT_ENERGY_MAX := 8.0
const LIGHT_SMOOTH_RATE_PER_S := 8.0

var solver: FireGpuSolver
var water: FireWater
var fire_volume: MeshInstance3D
var camera: Camera3D
var fire_light: OmniLight3D
## Light energy per unit of the solver's light_power, up to LIGHT_ENERGY_MAX; the default is the established campfire's (per watt).
var light_energy_per_power := 3.2e-5
## The light rides the barycentre of that power instead of keeping the host's pose.
var light_follows_radiation := false
## The scene light only, never the smoke's: range factor, energy factor and omni attenuation (0 keeps the host's).
var light_range_scale := 1.0
var light_ground_gain := 1.0
var light_attenuation := 0.0
var sparks: GPUParticles3D

var volume_material: ShaderMaterial
var fluid_renderer: ScreenSpaceFluidRenderer
var texture_bound := false
var temporal_interpolation := false

## Lot H kill switch: when false the raymarcher ignores the water plane again
## and fire behind the water draws unattenuated (the pre-lot behaviour).
var water_depth_composite := true
## Lot J: hearth-light scatter into smoke. The gain scales colour*energy into
## the term; taps (0/1/2) live on the material. 0 gain = exactly the legacy look.
var smoke_light_gain := 0.06
## Fraction of the hearth light the omni dips by (multi-sine, lot J).
var flicker_amount := 0.12
## Margin the display proxy keeps around the resident tiles; scales with the cell size.
var proxy_margin_m := 1.6
## Raymarcher temperature reconstruction (see [method set_temperature_filter]); on for every demo.
var temperature_filter := 1

var _volume_texture: Texture3DRD
var _previous_volume_texture: Texture3DRD
var _indir_texture: Texture3DRD
var _previous_indir_texture: Texture3DRD
var _visual_activity_texture: Texture3DRD
var _previous_visual_activity_texture: Texture3DRD
var _rest_textures: Array[Texture3DRD] = []

var _volume_half_res := false
var _half_res: HalfResVolumePass
var _released := false
var _smooth_light_energy := 0.0
var _smooth_light_range := 8.0
var _water_surface_active := false


func start() -> void:
	assert(solver != null, "FirePresentation: solver required")
	assert(fire_volume != null and camera != null, "FirePresentation: fire_volume and camera required")
	volume_material = fire_volume.material_override as ShaderMaterial
	if volume_material:
		_setup_volume_material()
	if water != null:
		_setup_fluid_renderer()
	_setup_half_res_volume()


## Binds the solver's textures on the first frame they exist, then tracks the
## display proxy, which follows the resident tiles.
func update_volume() -> void:
	if not texture_bound:
		_bind_textures()
	if volume_material:
		_set_volume_proxy(solver.display_clip_box(proxy_margin_m))
		volume_material.set_shader_parameter("jitter_phase",
			fposmod(float(Engine.get_frames_drawn()) * 0.6180339887, 1.0))


func update_water_surface() -> void:
	if water == null:
		return
	var active := water.initialized and water.particles_active
	if active != _water_surface_active:
		_water_surface_active = active
		_push_water_composite_flag()
	if water.initialized:
		fluid_renderer.update(water.sph_position_tex_rid(), water.particles_active)


func _push_water_composite_flag() -> void:
	set_volume_parameter("water_composite_on",
		_water_surface_active and water_depth_composite)


func set_water_depth_composite(on: bool) -> void:
	water_depth_composite = on
	_push_water_composite_flag()


func set_upsample_parameter(name: String, value: Variant) -> void:
	if _half_res != null:
		_half_res.set_upsample_parameter(name, value)


## Debug views of the volume marcher: 1 = peak temperature, 2 = reaction field,
## 3 = blue contribution (see the shader's debug_mode).
func set_debug_view(mode: int) -> void:
	set_volume_parameter("debug_mode", mode)


## Drives the hearth light and the sparks off the solver's reduced stats.
func update_effects(stats: Dictionary, delta: float) -> void:
	if sparks != null:
		sparks.emitting = stats["max_reaction"] > 0.1
		# Drag toward the wind as a constant acceleration, so sparks leave with the
		# blown flame instead of hanging over an empty burner.
		(sparks.process_material as ParticleProcessMaterial).gravity = \
			Vector3(0.0, -3.0, 0.0) + solver.wind * SPARK_WIND_DRAG
	if fire_light == null:
		return

	var light_blend := 1.0 - exp(-LIGHT_SMOOTH_RATE_PER_S * delta)
	var power: float = stats["light_power"]
	var energy_target := minf(power * light_energy_per_power, LIGHT_ENERGY_MAX)
	var temp_norm := clampf(
		(stats["max_temperature"] - solver.ambient_temperature)
			/ (solver.display_temperature - solver.ambient_temperature),
		0.0, 1.0
	)

	_smooth_light_energy = lerpf(_smooth_light_energy, energy_target, light_blend)
	_smooth_light_range = lerpf(_smooth_light_range, 8.0 + energy_target / LIGHT_ENERGY_MAX * 14.0, light_blend)
	if light_follows_radiation and power > 0.0:
		fire_light.global_position = fire_light.global_position.lerp(stats["radiated_center"], light_blend)

	fire_light.light_energy = _smooth_light_energy * light_ground_gain
	fire_light.omni_range = _smooth_light_range * light_range_scale
	if light_attenuation > 0.0:
		fire_light.omni_attenuation = light_attenuation

	# Planck-like mapping: dull red embers through to near-white at peak.
	var light_color := Color(1.0, 0.55, 0.15)
	if temp_norm > 0.7:
		light_color = light_color.lerp(Color(1.0, 0.9, 0.7), (temp_norm - 0.7) / 0.3)
	elif temp_norm < 0.3:
		light_color = light_color.lerp(Color(0.8, 0.3, 0.1), 1.0 - temp_norm / 0.3)
	fire_light.light_color = light_color

	# Multi-sine dip (lot J): three incommensurate frequencies beat into the
	# 8-15 Hz band a campfire flickers at, dipping only (a flame brightens
	# smoothly and gutters suddenly).
	var t := Time.get_ticks_msec() * 0.001
	var sines := 0.55 * sin(t * 7.3) + 0.3 * sin(t * 13.7 + 1.7) \
		+ 0.15 * sin(t * 23.1 + 0.4)
	var flicker := 1.0 - flicker_amount * clampf(0.5 + 0.5 * sines, 0.0, 1.0)
	var energy := _smooth_light_energy * flicker
	fire_light.light_energy = energy * light_ground_gain

	# The volumetric smoke sees the same flickering light the scene does.
	set_volume_parameter("fire_light_pos", fire_light.global_position)
	set_volume_parameter("fire_light_rgb",
		light_color * (energy * smoke_light_gain))


## Puts the hearth light back where a fresh fire starts, so a fuel switch or a
## reset does not fade down from the old flame's brightness.
func reset_light() -> void:
	_smooth_light_energy = 0.0
	_smooth_light_range = 8.0


func refresh_temporal_blend() -> void:
	set_volume_parameter("temporal_blend",
		solver.interpolation_alpha() if temporal_interpolation else 1.0)


func set_temporal_interpolation(on: bool) -> void:
	temporal_interpolation = on
	refresh_temporal_blend()
	if on and solver.initialized:
		RenderingServer.call_on_render_thread(solver.capture_interpolation_state_render)


## Temperature reconstruction in the raymarcher: 0 = trilinear, 1 = tricubic B-spline.
func set_temperature_filter(mode: int) -> void:
	temperature_filter = clampi(mode, 0, 1)
	set_volume_parameter("temperature_filter", temperature_filter)


## Cold-smoke look of the fire demo: glow fades out below the Draper point, the scrolling world noise gives way to flow-anchored erosion below the billow fade,
## tile skipping stays conservative against the sample gate, jitter is static and the half-res upsample
## narrows the upsample tent from radius 2 to 1.5. Every one of these defaults to off in the shader, so a host that does not
## call this (the explosion demo) renders as before; the nuclear scene borrows the upsample radius alone.
func apply_smoke_look() -> void:
	set_volume_parameter("glow_visible_from_k", SMOKE_GLOW_FROM_K)
	set_volume_parameter("glow_visible_full_k", SMOKE_GLOW_FULL_K)
	set_volume_parameter("visible_floor", SMOKE_VISIBLE_FLOOR)
	set_volume_parameter("tile_skip_ratio", SMOKE_TILE_SKIP_RATIO)
	set_volume_parameter("cold_detail", SMOKE_COLD_DETAIL)
	set_volume_parameter("animated_jitter", false)
	set_upsample_parameter("filter_radius", SMOKE_UPSAMPLE_RADIUS)


func set_volume_parameter(name: String, value: Variant) -> void:
	if volume_material != null:
		volume_material.set_shader_parameter(name, value)


## Pushes the billow look to the material; off writes billow_mode alone.
func apply_billow(billow: FireBillowConfig, cell_size_m: float) -> void:
	if billow == null or billow.mode == 0:
		set_volume_parameter("billow_mode", 0)
		set_volume_parameter("billow_rest", false)
		set_volume_parameter("cold_erosion_soot", 0.0)
		set_volume_parameter("cold_opacity_gain", 1.0)
		return
	set_volume_parameter("billow_mode", billow.mode)
	set_volume_parameter("billow_strength", billow.strength)
	set_volume_parameter("billow_cool", billow.crevice_cooling_fraction)
	set_volume_parameter("billow_soot", billow.crevice_soot_gain)
	set_volume_parameter("billow_wavelength_m", billow.wavelength_cells * cell_size_m)
	set_volume_parameter("billow_stretch_y", billow.vertical_stretch)
	set_volume_parameter("billow_cell_gain", billow.cell_gain)
	set_volume_parameter("billow_rise_m", billow.rise_m)
	set_volume_parameter("billow_rise_base", billow.rise_base)
	set_volume_parameter("billow_anchor", billow.anchor)
	set_volume_parameter("cold_erosion_soot", billow.cold_erosion_soot)
	set_volume_parameter("cold_wavelength_m", billow.cold_wavelength_cells * cell_size_m)
	set_volume_parameter("cold_opacity_gain", billow.cold_opacity_gain)
	set_volume_parameter("cold_relief_m", billow.cold_relief_cells * cell_size_m)
	var span_k := solver.display_temperature - solver.ambient_temperature
	set_volume_parameter("billow_fade_start", clampf((billow.fade_start_k - solver.ambient_temperature) / span_k, 0.0, 1.0))
	set_volume_parameter("billow_fade_full", clampf((billow.fade_full_k - solver.ambient_temperature) / span_k, 0.0, 1.0))
	var rest_built := solver != null and solver.rest_active()
	if billow.rest_active() and not rest_built:
		push_warning("FirePresentation: billow reset_s is set but the solver has no rest lattices (enable them before init_render)")
	set_volume_parameter("billow_rest", billow.rest_active() and rest_built)


func set_water_render_scale(value: float) -> void:
	if fluid_renderer != null:
		fluid_renderer.set_render_scale(value)


func set_water_radius(value: float) -> void:
	fluid_renderer.set_radius(value)


## Drops the display bindings so the solver may free and rebuild its textures.
func unbind_textures() -> void:
	_clear_volume_rids()
	fire_volume.visible = false
	texture_bound = false


func set_volume_taa(on: bool) -> void:
	if _half_res != null:
		_half_res.set_taa(on)


## The half-resolution volume viewport, for GPU timing; null before the pass exists.
func volume_viewport() -> SubViewport:
	return _half_res.viewport() if _half_res != null else null


func set_half_res(on: bool) -> void:
	if _half_res == null:
		return
	_volume_half_res = on
	_half_res.set_enabled(on)


func update_half_res() -> void:
	if _half_res != null:
		_half_res.update()


## Idempotent: the host calls this before it frees the solver, and _exit_tree
## covers the paths that never reach the host.
func release() -> void:
	if _released:
		return
	_released = true
	if _half_res != null:
		_half_res.release()
	_clear_volume_rids()


func _exit_tree() -> void:
	release()


## Tile indirection constants the raymarcher needs. Re-pushed on every bind: the
## atlas can change under a pool-budget switch, which rebuilds the solver.
func _push_grid_params() -> void:
	volume_material.set_shader_parameter("atlas_cells", Vector3(solver.atlas_cells()))
	volume_material.set_shader_parameter("atlas_tiles", solver.atlas_tiles())
	volume_material.set_shader_parameter("virtual_tiles", FireTilePool.VTILES)
	volume_material.set_shader_parameter("tile_shift", FireTilePool.TILE_SHIFT)
	volume_material.set_shader_parameter("tile_slot_max", FireTilePool.SLOT_MAX)


func _bind_textures() -> void:
	_volume_texture = Texture3DRD.new()
	_volume_texture.texture_rd_rid = solver.get_display_tex_rid()
	_previous_volume_texture = Texture3DRD.new()
	_previous_volume_texture.texture_rd_rid = solver.get_previous_display_tex_rid()
	if volume_material:
		volume_material.set_shader_parameter("volume_tex", _volume_texture)
		volume_material.set_shader_parameter("volume_tex_prev", _previous_volume_texture)
		# The display field is an atlas of resident tiles, so the shader also needs
		# the map from virtual tile to atlas slot to read it.
		_indir_texture = Texture3DRD.new()
		_indir_texture.texture_rd_rid = solver.indirection_bytes_rid()
		volume_material.set_shader_parameter("indir_tex", _indir_texture)
		_previous_indir_texture = Texture3DRD.new()
		_previous_indir_texture.texture_rd_rid = solver.previous_indirection_bytes_rid()
		volume_material.set_shader_parameter("indir_tex_prev", _previous_indir_texture)
		_visual_activity_texture = Texture3DRD.new()
		_visual_activity_texture.texture_rd_rid = solver.get_visual_activity_tex_rid()
		volume_material.set_shader_parameter("visual_activity_tex", _visual_activity_texture)
		_previous_visual_activity_texture = Texture3DRD.new()
		_previous_visual_activity_texture.texture_rd_rid = \
			solver.get_previous_visual_activity_tex_rid()
		volume_material.set_shader_parameter("visual_activity_tex_prev",
			_previous_visual_activity_texture)
		_rest_textures.clear()
		for index in 2:
			var rest_rid := solver.get_rest_tex_rid(index)
			if rest_rid.is_valid():
				var rest_texture := Texture3DRD.new()
				rest_texture.texture_rd_rid = rest_rid
				_rest_textures.append(rest_texture)
				volume_material.set_shader_parameter("rest%d_tex" % (index + 1), rest_texture)
		_push_grid_params()
	fire_volume.visible = true
	texture_bound = true


func _clear_volume_rids() -> void:
	for texture in [_volume_texture, _previous_volume_texture, _indir_texture,
			_previous_indir_texture, _visual_activity_texture,
			_previous_visual_activity_texture] + _rest_textures:
		if texture != null:
			texture.texture_rd_rid = RID()


## Point the raymarcher at the grid the solver runs on.
func _setup_volume_material() -> void:
	var box := Vector3(solver.sim_dims()) * solver.cell_size
	volume_material.set_shader_parameter("cell_size", solver.cell_size)
	volume_material.set_shader_parameter("blue_noise_tex", BLUE_NOISE)
	_push_grid_params()
	volume_material.set_shader_parameter("virtual_origin",
		Vector3(-box.x * 0.5, 0.0, -box.z * 0.5))
	_set_volume_proxy(solver.display_clip_box(proxy_margin_m))
	# The blue reaction core fades over the height of a burner-sized domain; over
	# the virtual one it would never fade at all.
	volume_material.set_shader_parameter("blue_height", solver.dense_domain_size_m().y)
	# The volume stores temperature normalised against these, so the shader
	# needs them to turn the red channel back into kelvins.
	volume_material.set_shader_parameter("ambient_temperature", solver.ambient_temperature)
	volume_material.set_shader_parameter("display_temperature", solver.display_temperature)
	volume_material.set_shader_parameter("visible_band_k", FireGpuSolver.VISIBLE_BAND_K)
	# Matches the menu's "Smoke light taps" default (uniform defaults to 0).
	volume_material.set_shader_parameter("smoke_light_taps", 1)
	volume_material.set_shader_parameter("temperature_filter", temperature_filter)
	# Nothing to march until the solver's textures exist: an unbound sampler falls
	# back to Godot's default texture, which for the indirection volume is not even
	# the right format to read.
	fire_volume.visible = false


func _set_volume_proxy(proxy: AABB) -> void:
	var extent := proxy.size
	(fire_volume.mesh as BoxMesh).size = extent
	fire_volume.position = proxy.position + extent * 0.5
	volume_material.set_shader_parameter("box_size", extent)
	volume_material.set_shader_parameter("volume_origin", proxy.position)
	volume_material.set_shader_parameter("volume_extent", extent)


## Screen-space fluid surface over the SPH position texture, reusing the fluid
## demo's render chain (ScreenSpaceFluidRenderer) instead of per-particle sphere
## impostors, so the droplets read as one connected body of water and a clean
## puddle rather than colored balls. The renderer binds the position texture
## lazily once the queued init_render has produced the RID (see its update()).
func _setup_fluid_renderer() -> void:
	fluid_renderer = ScreenSpaceFluidRenderer.new()
	fluid_renderer.camera = camera
	fluid_renderer.particle_count = water.particle_count
	fluid_renderer.tex_width = water.sph_tex_width()
	fluid_renderer.radius = 0.05
	fluid_renderer.mode = 0
	fluid_renderer.render_scale = 1.0
	# Matches the fire grid box so the surface MultiMesh is not frustum-culled.
	var domain_size := solver.dense_domain_size_m()
	fluid_renderer.domain_aabb = AABB(Vector3(-0.5, 0.0, -0.5) * domain_size, domain_size)
	# Foam deferred: land the clean surface + puddle first.
	fluid_renderer.build_foam = false
	add_child(fluid_renderer)
	fluid_renderer.start()

	var cm := fluid_renderer.composite_material()
	cm.render_priority = 0
	cm.set_shader_parameter("sky_zenith", Color(0.08, 0.28, 0.5))
	cm.set_shader_parameter("sky_horizon", Color(0.16, 0.5, 0.8))
	cm.set_shader_parameter("sun_intensity", 0.0)
	cm.set_shader_parameter("tint_color", Color(0.06, 0.38, 0.68))
	cm.set_shader_parameter("absorption_scale", 0.25)

	# Lot H: the raymarcher composes against this very surface — same filtered
	# depth and thickness the water composite consumes, same absorption constants
	# so the extinction the fire sees behind the water matches what the scene
	# behind it gets. The flag waits for live data (see update_water_surface).
	volume_material.set_shader_parameter("water_depth_tex",
		fluid_renderer.filtered_depth_texture())
	volume_material.set_shader_parameter("water_thickness_tex",
		fluid_renderer.thickness_texture())
	volume_material.set_shader_parameter("water_absorption_scale", 0.25)


## Phase 6 item 1: march the volume at half the linear resolution (HalfResVolumePass).
func _setup_half_res_volume() -> void:
	if volume_material == null:
		return
	_half_res = HalfResVolumePass.new()
	_half_res.volume = fire_volume
	_half_res.volume_material = volume_material
	_half_res.camera = camera
	_half_res.main_viewport = get_viewport()
	add_child(_half_res)
	_half_res.start()
