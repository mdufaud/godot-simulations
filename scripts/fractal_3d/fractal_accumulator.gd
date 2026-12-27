class_name FractalAccumulator extends CompositorEffect
## Anti-aliasing of a still 3D fractal view: averages successive frames of the
## colour buffer, before glow and tonemapping, while the host offsets the rays of
## each frame inside the pixel by the jitter [method advance] returns.
##
## The host puts the effect in its Compositor, calls [method advance] once per
## frame with a hash of everything the image depends on, and queues
## [method free_render] on the render thread when it leaves.

const SHADER_PATH := "res://shaders/fractal_3d/accumulate.comp"
## Steps of the R2 low-discrepancy sequence.
const JITTER_STEP := Vector2(0.7548776662466927, 0.5698402909980532)

var _samples := 0
var _state := 0

# Render thread only.
var _rd: RenderingDevice
var _shader := RID()
var _pipeline := RID()
var _history := RID()
var _history_size := Vector2i.ZERO
var _set := RID()
var _set_color := RID()
var _weight := 1.0


func _init() -> void:
	effect_callback_type = CompositorEffect.EFFECT_CALLBACK_TYPE_POST_TRANSPARENT
	RenderingServer.call_on_render_thread(_init_render)


## Counts one more frame of the view [param state] identifies and returns its ray
## offset in pixels: zero on the first frame, which replaces the history. The
## average spans [param window] frames at most.
func advance(state: int, window: int) -> Vector2:
	_samples = 1 if state != _state else mini(_samples + 1, 1 << 20)
	_state = state
	RenderingServer.call_on_render_thread(_set_weight_render.bind(1.0 / mini(_samples, window)))
	var index := float(_samples - 1)
	return Vector2(fposmod(0.5 + index * JITTER_STEP.x, 1.0) - 0.5,
		fposmod(0.5 + index * JITTER_STEP.y, 1.0) - 0.5)


func free_render() -> void:
	if _rd == null:
		return
	if _set.is_valid() and _rd.uniform_set_is_valid(_set):
		_rd.free_rid(_set)
	for rid: RID in [_history, _pipeline, _shader]:
		if rid.is_valid():
			_rd.free_rid(rid)
	_set = RID()
	_history = RID()
	_pipeline = RID()
	_shader = RID()


func _set_weight_render(weight: float) -> void:
	_weight = weight


func _init_render() -> void:
	_rd = GpuPreflight.device("FractalAccumulator")
	if _rd == null:
		return
	var spirv := ShaderCache.compile(_rd, "fractal_accumulate",
		FileAccess.get_file_as_string(SHADER_PATH))
	if not spirv.compile_error_compute.is_empty():
		push_error("accumulate.comp compile error:\n%s" % spirv.compile_error_compute)
		return
	_shader = _rd.shader_create_from_spirv(spirv)
	_pipeline = _rd.compute_pipeline_create(_shader)


func _render_callback(_callback_type: int, render_data: RenderData) -> void:
	if not _pipeline.is_valid():
		return
	var buffers := render_data.get_render_scene_buffers() as RenderSceneBuffersRD
	if buffers == null:
		return
	var size := buffers.get_internal_size()
	var color := buffers.get_color_texture()
	if size.x <= 0 or size.y <= 0 or not color.is_valid():
		return
	var weight := _weight
	if size != _history_size or color != _set_color or not _rd.uniform_set_is_valid(_set):
		_bind_render(size, color)
		weight = 1.0

	var push := PackedInt32Array([size.x, size.y]).to_byte_array()
	push.append_array(PackedFloat32Array([weight, 0.0]).to_byte_array())
	var list := _rd.compute_list_begin()
	_rd.compute_list_bind_compute_pipeline(list, _pipeline)
	_rd.compute_list_bind_uniform_set(list, _set, 0)
	_rd.compute_list_set_push_constant(list, push, push.size())
	_rd.compute_list_dispatch(list, ceili(size.x / 8.0), ceili(size.y / 8.0), 1)
	_rd.compute_list_end()


func _bind_render(size: Vector2i, color: RID) -> void:
	if _set.is_valid() and _rd.uniform_set_is_valid(_set):
		_rd.free_rid(_set)
	if size != _history_size:
		if _history.is_valid():
			_rd.free_rid(_history)
		var format := RDTextureFormat.new()
		format.width = size.x
		format.height = size.y
		format.format = RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT
		format.usage_bits = RenderingDevice.TEXTURE_USAGE_STORAGE_BIT
		_history = _rd.texture_create(format, RDTextureView.new(), [])
		_history_size = size
	var uniforms: Array[RDUniform] = []
	for texture: RID in [color, _history]:
		var uniform := RDUniform.new()
		uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
		uniform.binding = uniforms.size()
		uniform.add_id(texture)
		uniforms.append(uniform)
	_set = _rd.uniform_set_create(uniforms, _shader, 0)
	_set_color = color
