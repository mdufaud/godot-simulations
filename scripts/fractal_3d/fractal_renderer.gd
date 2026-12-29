class_name FractalRenderer extends RefCounted

## Seconds the view scale takes to follow the free distance, in log space: that
## distance jumps each time an edge crosses the view.
const VIEW_SCALE_SMOOTH_S := 1.0

var material: ShaderMaterial
var post_material: ShaderMaterial
var _accumulator: FractalAccumulator
var _view_scale := 0.0


func setup(fractal_box: MeshInstance3D, post_process: ColorRect,
		world_environment: WorldEnvironment) -> void:
	material = fractal_box.get_active_material(0) as ShaderMaterial
	if not material:
		material = fractal_box.material_override as ShaderMaterial
	post_material = post_process.material as ShaderMaterial
	if not GpuPreflight.available():
		return
	_accumulator = FractalAccumulator.new()
	material.set_shader_parameter("depth_log_min", FractalAccumulator.DEPTH_LOG_MIN)
	material.set_shader_parameter("depth_log_range", FractalAccumulator.DEPTH_LOG_RANGE)
	var compositor := Compositor.new()
	compositor.compositor_effects = [_accumulator]
	world_environment.compositor = compositor


func stop() -> void:
	if _accumulator == null:
		return
	RenderingServer.call_on_render_thread(_accumulator.free_render)
	_accumulator = null


## One more frame of the average that builds the view: see [method FractalAccumulator.advance].
func accumulate(eye: PackedFloat64Array, basis: Basis, fov: float, ray_share: float, look: int,
		window: int, follow: bool) -> void:
	if material == null or _accumulator == null:
		return
	material.set_shader_parameter("pixel_jitter", _accumulator.advance(eye, basis,
		tan(deg_to_rad(fov) * 0.5), ray_share, look, window, follow))


func push_params(params: Dictionary) -> void:
	for key in params:
		if key == "iterations" or key == "max_steps":
			continue
		material.set_shader_parameter(key, params[key])


## Camera orbit rows of the relative raymarch, and the smallest feature that
## orbit still places (world units).
func push_reference(reference: FractalReference, lod_floor: float) -> void:
	if material == null:
		return
	material.set_shader_parameter("ref_a", reference.a)
	material.set_shader_parameter("ref_b", reference.b)
	material.set_shader_parameter("ref_c", reference.c)
	material.set_shader_parameter("ref_d", reference.d)
	material.set_shader_parameter("ref_e", reference.e)
	material.set_shader_parameter("lod_floor", lod_floor)


## [param height_px] is the height of the drawn buffer in real pixels: the visible rect stays at
## the project size when the window stretches the canvas.
func push_quality(height_px: int, viewport_guard: ViewportGuard, quality: FractalAdaptiveQuality,
		fov: float) -> void:
	if material == null:
		return
	material.set_shader_parameter("iterations", quality.iterations)
	material.set_shader_parameter("max_steps", quality.steps)
	material.set_shader_parameter("ao_samples", quality.ao_samples())
	material.set_shader_parameter("pixel_tolerance", quality.pixel_tolerance())
	# Without the accumulator nothing spreads fewer rays over the view: the viewport scales instead.
	var viewport_scale := 1.0 if _accumulator != null else quality.scale
	viewport_guard.set_render_scale(Viewport.SCALING_3D_MODE_FSR, viewport_scale)
	material.set_shader_parameter("ray_share", quality.scale / viewport_scale)
	var internal_height := maxf(height_px * viewport_scale, 1.0)
	var pixel_angle := 2.0 * tan(deg_to_rad(fov) * 0.5) / internal_height
	material.set_shader_parameter("pixel_angle", pixel_angle)


## Fog reach and colours of a close view follow [param free_distance], the free
## distance in view (world units); they stay put while it is unknown (not positive).
func follow_view_scale(free_distance: float, delta: float) -> void:
	if material == null or free_distance <= 0.0:
		return
	_view_scale = free_distance if _view_scale <= 0.0 \
		else exp(lerpf(log(free_distance), log(_view_scale), exp(-delta / VIEW_SCALE_SMOOTH_S)))
	material.set_shader_parameter("view_scale", _view_scale)


## After a cut: the next frame takes its scale as it is.
func reset_view_scale() -> void:
	_view_scale = 0.0


func set_post(values: Dictionary, enabled: bool) -> void:
	if post_material == null:
		return
	var factor := 1.0 if enabled else 0.0
	for key in values:
		post_material.set_shader_parameter(key, values[key] * factor)
