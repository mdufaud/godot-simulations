class_name HalfResVolumePass extends Node
## Marches a raymarched volume mesh at half the linear resolution — a quarter of the
## rays — and puts it back on screen with a depth-aware upsample.
##
## The volume mesh stays where it is in the world; what moves is which camera may
## see it. On its own visual layer the main camera skips it and a half-res
## SubViewport camera draws it instead, so nothing about the march changes except
## how many fragments run it. The one thing a SubViewport cannot have is the main
## render's depth buffer, which the ray stops against: VolumeSceneDistance publishes
## it as a texture (see that class for the one-frame lag this implies). The volume
## shader must declare `scene_distance_tex` and `external_scene_depth` and read the
## former instead of its depth texture while the latter is on. Depth fog follows the
## camera's environment, so the volume is fogged as in the main pass; volumetric fog
## is not copied.
##
## The host assigns every field below, then:
##
##     var half_res := HalfResVolumePass.new()
##     half_res.volume = $Volume
##     half_res.volume_material = $Volume.material_override
##     half_res.camera = camera
##     half_res.main_viewport = get_viewport()
##     add_child(half_res)
##     half_res.start()
##     half_res.set_enabled(true)   # then half_res.update() once per frame

const UPSAMPLE_SHADER := "res://shaders/volume/volume_upsample.gdshader"
const VolumeSceneDistance = preload("res://scripts/volume/volume_scene_distance.gd")

var volume: GeometryInstance3D
var volume_material: ShaderMaterial
var camera: Camera3D
## The viewport the camera renders into: the pass runs at half of its internal size.
var main_viewport: Viewport
## Visual layer the volume moves to while the pass is on. Bits 2/4/8 belong to
## ScreenSpaceFluidRenderer's prepasses.
var layer := 16
## Render priority of the composite quad; 1 sits above a water composite.
var composite_priority := 1

var _enabled := false
var _vp: SubViewport
var _cam: Camera3D
var _composite: MeshInstance3D
var _composite_mat: ShaderMaterial
var _scene_distance: CompositorEffect
var _scene_distance_tex: Texture2DRD
var _vp_size := Vector2i.ZERO
var _external_depth_bound := false
var _released := false


func start() -> void:
	assert(volume != null and volume_material != null, "HalfResVolumePass: volume and volume_material required")
	assert(camera != null and main_viewport != null, "HalfResVolumePass: camera and main_viewport required")
	_vp = SubViewport.new()
	_vp.own_world_3d = false
	_vp.transparent_bg = true
	_vp.use_hdr_2d = true
	_vp.msaa_3d = Viewport.MSAA_DISABLED
	_vp.positional_shadow_atlas_size = 0
	_vp.render_target_update_mode = SubViewport.UPDATE_DISABLED
	_vp.size = Vector2i(2, 2)
	add_child(_vp)
	_cam = Camera3D.new()
	_cam.cull_mask = layer
	var env := Environment.new()
	env.background_mode = Environment.BG_COLOR
	env.background_color = Color(0, 0, 0, 0)
	_cam.environment = env
	_vp.add_child(_cam)
	_cam.current = true

	_composite_mat = ShaderMaterial.new()
	_composite_mat.shader = load(UPSAMPLE_SHADER)
	_composite_mat.set_shader_parameter("volume_tex", _vp.get_texture())
	_composite_mat.render_priority = composite_priority
	var quad := QuadMesh.new()
	quad.size = Vector2(2.0, 2.0)
	quad.material = _composite_mat
	_composite = MeshInstance3D.new()
	_composite.mesh = quad
	_composite.custom_aabb = AABB(Vector3(-1e4, -1e4, -1e4), Vector3(2e4, 2e4, 2e4))
	_composite.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	_composite.visible = false
	add_child(_composite)

	_scene_distance = VolumeSceneDistance.new()
	_scene_distance.enabled = false
	var compositor := camera.compositor if camera.compositor != null else Compositor.new()
	var effects := compositor.compositor_effects
	effects.append(_scene_distance)
	compositor.compositor_effects = effects
	camera.compositor = compositor


func is_enabled() -> bool:
	return _enabled


func viewport() -> SubViewport:
	return _vp


func set_enabled(on: bool) -> void:
	if _vp == null:
		return
	_enabled = on
	volume.layers = layer if on else 1
	camera.cull_mask = (camera.cull_mask & ~layer) if on else (camera.cull_mask | layer)
	_vp.render_target_update_mode = SubViewport.UPDATE_ALWAYS if on \
		else SubViewport.UPDATE_DISABLED
	_scene_distance.enabled = on
	if not on:
		_external_depth_bound = false
		volume_material.set_shader_parameter("external_scene_depth", false)
		_composite.visible = false


func set_taa(on: bool) -> void:
	if _vp != null:
		_vp.use_taa = on


func set_upsample_parameter(name: String, value: Variant) -> void:
	if _composite_mat != null:
		_composite_mat.set_shader_parameter(name, value)


## Track the window, the global render scale and the distance texture's RID, all
## three of which can change under a running demo.
func update() -> void:
	if not _enabled:
		return
	_sync_fog()
	_cam.global_transform = camera.global_transform
	_cam.fov = camera.fov
	_cam.near = camera.near
	_cam.far = camera.far
	# Half of what the main viewport actually renders at, not half of the window:
	# the global render scale already shrinks the main render, and the composite's
	# upsample assumes the two agree.
	var internal := Vector2(main_viewport.size) * main_viewport.scaling_3d_scale
	var half := Vector2i(maxi(int(internal.x) / 2, 1), maxi(int(internal.y) / 2, 1))
	if half != _vp_size:
		_vp_size = half
		_vp.size = half
		_composite_mat.set_shader_parameter("low_res_size", Vector2(half))
	# The effect allocates its texture on the render thread, so the first frames
	# after the toggle have no distance texture at all. Binding a Texture2DRD that
	# holds no RD texture yet builds a material uniform set the pipeline rejects
	# ("Uniforms supplied for set (3) are not the same format"), and marching
	# against the sampler's white fallback would truncate every ray at 1 m — so
	# both the parameter and the external-depth switch wait for a live RID.
	var dist: RID = _scene_distance.output_rid
	if not dist.is_valid():
		return
	if _scene_distance_tex == null:
		_scene_distance_tex = Texture2DRD.new()
	if _scene_distance_tex.texture_rd_rid != dist:
		# Assigning straight over a live RID goes through texture_replace, which frees
		# the RD texture underneath it — one the effect owns and recycles. Clearing
		# first only drops the wrapper, which is all that should happen here.
		_scene_distance_tex.texture_rd_rid = RID()
		_scene_distance_tex.texture_rd_rid = dist
		volume_material.set_shader_parameter("scene_distance_tex", _scene_distance_tex)
		_composite_mat.set_shader_parameter("scene_distance_tex", _scene_distance_tex)
		_external_depth_bound = false
	if not _external_depth_bound:
		_external_depth_bound = true
		volume_material.set_shader_parameter("external_scene_depth", true)
	_composite.visible = volume.visible


## Idempotent: the host calls this before it frees what the volume samples, and
## _exit_tree covers the paths that never reach the host.
func release() -> void:
	if _released:
		return
	_released = true
	if volume_material != null:
		volume_material.set_shader_parameter("external_scene_depth", false)
	if _scene_distance_tex != null:
		_scene_distance_tex.texture_rd_rid = RID()
	if _scene_distance != null:
		if is_instance_valid(camera) and camera.compositor != null:
			var effects := camera.compositor.compositor_effects
			effects.erase(_scene_distance)
			camera.compositor.compositor_effects = effects
		RenderingServer.call_on_render_thread(_scene_distance.free_render)


func _exit_tree() -> void:
	release()


func _sync_fog() -> void:
	var source := camera.environment if camera.environment != null else camera.get_world_3d().environment
	var env := _cam.environment
	env.fog_enabled = source != null and source.fog_enabled
	if not env.fog_enabled:
		return
	env.fog_mode = source.fog_mode
	env.fog_light_color = source.fog_light_color
	env.fog_light_energy = source.fog_light_energy
	env.fog_sun_scatter = source.fog_sun_scatter
	env.fog_density = source.fog_density
	env.fog_aerial_perspective = source.fog_aerial_perspective
	env.fog_height = source.fog_height
	env.fog_height_density = source.fog_height_density
	env.fog_depth_curve = source.fog_depth_curve
	env.fog_depth_begin = source.fog_depth_begin
	env.fog_depth_end = source.fog_depth_end
