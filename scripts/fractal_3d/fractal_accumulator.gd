class_name FractalAccumulator extends CompositorEffect
## Builds the full resolution view of the 3D fractal from the rays of successive
## frames, before glow and tonemapping. The fractal shader draws its rays in the top
## left corner of the buffer, a share of the view per side, offset inside their pixel
## by the jitter [method advance] returns; each pixel averages the rays that land near
## its centre. A moving view is followed by reprojecting each pixel from its ray
## length, which the shader writes as depth on the log scale below: the camera move
## is taken in float64, so it holds at any zoom.
##
## The host puts the effect in its Compositor, calls [method advance] once per
## frame, and queues [method free_render] on the render thread when it leaves.

const SHADER_PATH := "res://shaders/fractal_3d/accumulate.comp"
## Steps of the R2 low-discrepancy sequence.
const JITTER_STEP := Vector2(0.7548776662466927, 0.5698402909980532)
## Depth 0 and span of the log2 ray length the fractal shader writes.
const DEPTH_LOG_MIN := -44.0
const DEPTH_LOG_RANGE := 52.0
## Weight of the samples a still view averages at most, and frames a moving one does.
const STILL_WEIGHT := 45.0
const MOVING_FRAMES := 8
## Weight a moving view keeps at least: with few rays, a pixel waits many frames for one.
const MOVING_WEIGHT := 2.7
## Mean weight a pixel receives per frame from one ray per pixel, and its slope in
## rays per pixel under that (SAMPLE_FALLOFF in the shader).
const FRAME_WEIGHT := 0.7
const SPARSE_FRAME_WEIGHT := 1.37

enum Mode { RESTART, AVERAGE, REPROJECT, COPY }

var _index := 0
var _look := 0
var _eye := PackedFloat64Array([0.0, 0.0, 0.0])
var _basis := Basis.IDENTITY

# Render thread only.
var _rd: RenderingDevice
var _shader := RID()
var _pipeline := RID()
var _sampler := RID()
var _history: Array[RID] = []
var _lengths: Array[RID] = []
var _history_size := Vector2i.ZERO
var _sets: Array[RID] = []
var _set_textures: Array[RID] = []
var _latest := 0
var _mode := Mode.RESTART
var _frames := 1
var _jitter := Vector2.ZERO
var _ray_share := 1.0
var _to_previous := Transform3D.IDENTITY
var _tan_half_fov := 1.0


func _init() -> void:
	effect_callback_type = CompositorEffect.EFFECT_CALLBACK_TYPE_POST_TRANSPARENT
	RenderingServer.call_on_render_thread(_init_render)


## Counts one more frame of [param ray_share] of the view per side, seen from
## [param eye] (float64) along [param basis], and returns the offset of its rays in
## their pixels. A changed [param look], the hash of everything else the image depends
## on, restarts the average; so does a move unless [param follow] is set. The average
## spans [param window] frames at most.
func advance(eye: PackedFloat64Array, basis: Basis, tan_half_fov: float, ray_share: float,
		look: int, window: int, follow: bool) -> Vector2:
	var moved := eye != _eye or basis != _basis
	var mode := Mode.AVERAGE
	var frames := window
	if look != _look or window <= 1 or (moved and not follow):
		mode = Mode.RESTART
		_index = 0
	else:
		_index += 1
		if moved:
			mode = Mode.REPROJECT
			frames = mini(window, MOVING_FRAMES)
	var move := Vector3(eye[0] - _eye[0], eye[1] - _eye[1], eye[2] - _eye[2])
	var to_previous := Transform3D(_basis.transposed() * basis, _basis.transposed() * move)
	_look = look
	_eye = eye.duplicate()
	_basis = basis
	var jitter := Vector2(fposmod(0.5 + _index * JITTER_STEP.x, 1.0) - 0.5,
		fposmod(0.5 + _index * JITTER_STEP.y, 1.0) - 0.5)
	RenderingServer.call_on_render_thread(
		_set_frame_render.bind(mode, frames, jitter, ray_share, to_previous, tan_half_fov))
	return jitter


func free_render() -> void:
	if _rd == null:
		return
	_free_sets_render()
	for rid: RID in _history + _lengths + [_sampler, _pipeline, _shader]:
		if rid.is_valid():
			_rd.free_rid(rid)
	_history.clear()
	_lengths.clear()
	_sampler = RID()
	_pipeline = RID()
	_shader = RID()


func _set_frame_render(mode: Mode, frames: int, jitter: Vector2, ray_share: float,
		to_previous: Transform3D, tan_half_fov: float) -> void:
	_mode = mode
	_frames = frames
	_jitter = jitter
	_ray_share = ray_share
	_to_previous = to_previous
	_tan_half_fov = tan_half_fov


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
	var state := RDSamplerState.new()
	state.min_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	state.mag_filter = RenderingDevice.SAMPLER_FILTER_LINEAR
	_sampler = _rd.sampler_create(state)


func _render_callback(_callback_type: int, render_data: RenderData) -> void:
	if not _pipeline.is_valid():
		return
	var buffers := render_data.get_render_scene_buffers() as RenderSceneBuffersRD
	if buffers == null:
		return
	var size := buffers.get_internal_size()
	var textures: Array[RID] = [buffers.get_color_texture(), buffers.get_depth_texture()]
	if size.x <= 0 or size.y <= 0 or not textures[0].is_valid() or not textures[1].is_valid():
		return
	var mode := _mode
	if size != _history_size or textures != _set_textures or not _rd.uniform_set_is_valid(_sets[0]):
		_bind_render(size, textures)
		mode = Mode.RESTART

	_latest = 1 - _latest
	var floats := PackedFloat32Array()
	for axis in 3:
		var column := _to_previous.basis[axis]
		floats.append_array(PackedFloat32Array([column.x, column.y, column.z,
			_to_previous.origin[axis]]))
	var rays := (Vector2(size) * _ray_share).ceil()
	var max_weight := minf(STILL_WEIGHT,
		_frames * minf(FRAME_WEIGHT, SPARSE_FRAME_WEIGHT * _ray_share * _ray_share))
	if mode == Mode.REPROJECT:
		max_weight = maxf(max_weight, MOVING_WEIGHT)
	var push := floats.to_byte_array()
	push.append_array(PackedInt32Array([size.x, size.y, int(rays.x), int(rays.y)]).to_byte_array())
	push.append_array(PackedFloat32Array([_jitter.x, -_jitter.y, 2.0 * _tan_half_fov / size.y, max_weight,
		DEPTH_LOG_MIN, DEPTH_LOG_RANGE]).to_byte_array())
	for step: Mode in [mode, Mode.COPY]:
		var list := _rd.compute_list_begin()
		_rd.compute_list_bind_compute_pipeline(list, _pipeline)
		_rd.compute_list_bind_uniform_set(list, _sets[_latest], 0)
		var bytes := push + PackedInt32Array([step, 0]).to_byte_array()
		_rd.compute_list_set_push_constant(list, bytes, bytes.size())
		_rd.compute_list_dispatch(list, ceili(size.x / 8.0), ceili(size.y / 8.0), 1)
		_rd.compute_list_end()


func _free_sets_render() -> void:
	for uniform_set: RID in _sets:
		if _rd.uniform_set_is_valid(uniform_set):
			_rd.free_rid(uniform_set)
	_sets.clear()


## _sets[i] reads the history textures 1 - i and writes the textures i.
func _bind_render(size: Vector2i, textures: Array[RID]) -> void:
	_free_sets_render()
	if size != _history_size:
		for texture: RID in _history + _lengths:
			_rd.free_rid(texture)
		_history.clear()
		_lengths.clear()
		var format := RDTextureFormat.new()
		format.width = size.x
		format.height = size.y
		format.usage_bits = RenderingDevice.TEXTURE_USAGE_STORAGE_BIT \
			| RenderingDevice.TEXTURE_USAGE_SAMPLING_BIT
		for i in 2:
			format.format = RenderingDevice.DATA_FORMAT_R16G16B16A16_SFLOAT
			_history.append(_rd.texture_create(format, RDTextureView.new(), []))
			format.format = RenderingDevice.DATA_FORMAT_R16_SFLOAT
			_lengths.append(_rd.texture_create(format, RDTextureView.new(), []))
		_history_size = size
	for i in 2:
		_sets.append(_rd.uniform_set_create([_image(0, textures[0]), _sampled(1, textures[1]),
			_sampled(2, _history[1 - i]), _image(3, _history[i]),
			_sampled(4, _lengths[1 - i]), _image(5, _lengths[i])], _shader, 0))
	_set_textures = textures


func _image(binding: int, texture: RID) -> RDUniform:
	var uniform := RDUniform.new()
	uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_IMAGE
	uniform.binding = binding
	uniform.add_id(texture)
	return uniform


func _sampled(binding: int, texture: RID) -> RDUniform:
	var uniform := RDUniform.new()
	uniform.uniform_type = RenderingDevice.UNIFORM_TYPE_SAMPLER_WITH_TEXTURE
	uniform.binding = binding
	uniform.add_id(_sampler)
	uniform.add_id(texture)
	return uniform
