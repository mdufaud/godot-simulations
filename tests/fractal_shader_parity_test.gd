extends "res://tests/test_case.gd"
## The distance estimators of fractal_3d.gdshader against FractalDE, for every
## preset: the shader's own functions run on the GPU in a canvas shader that
## writes the float32 bits of each distance into an RGBA8 pixel. Covers the
## absolute forms, and the camera-relative ones next to a surface.
##
## godot -s res://tests/fractal_shader_parity_test.gd -- shader=/path/to/other.gdshader

const SAMPLES := 64
const ABSOLUTE_LOD := 1e-3
const OFFSET_LOD := 1e-12
## Largest error allowed, as a share of the size of the sampled neighbourhood.
const TOLERANCE := 1e-5
## Shares the clamp of never-escaped Mandelbox points in the shader.
const CLAMP_SHARE := 0.0201

var _shader_path := "res://shaders/fractal_3d/fractal_3d.gdshader"
var _viewport: SubViewport
var _material := ShaderMaterial.new()
var _reference := FractalReference.new()
var _rng := RandomNumberGenerator.new()
## Points compared per fractal type and form: next to an Amazing Surface that needs more
## iterations than the kernel has, every point of a view can sit on the set.
var _compared: Dictionary = {}


func _initialize() -> void:
	for arg in OS.get_cmdline_user_args():
		if arg.begins_with("shader="):
			_shader_path = arg.trim_prefix("shader=")
	_run.call_deferred()


func _run() -> void:
	_rng.seed = 20261228
	_material.shader = _probe_shader()
	_viewport = SubViewport.new()
	_viewport.size = Vector2i(SAMPLES, 2)
	_viewport.transparent_bg = true
	var rect := ColorRect.new()
	rect.size = _viewport.size
	rect.material = _material
	_viewport.add_child(rect)
	root.add_child(_viewport)
	await process_frame

	for preset in Fractal3DPresets.ALL:
		var params := preset.params()
		var eye := PackedFloat64Array([preset.camera_position_m.x, preset.camera_position_m.y,
			preset.camera_position_m.z])
		params["detail_iterations"] = 0
		await _compare(preset, "absolute", eye, 1.0, ABSOLUTE_LOD, params)
		params["detail_iterations"] = Fractal3DPreset.DETAIL_ITERATIONS
		for size: float in [1e-2, 1e-5]:
			await _compare(preset, "offset", _near_surface(preset, size, params), size, OFFSET_LOD, params)
	for case: String in _compared:
		_check(_compared[case] >= SAMPLES, "%s: only %d points outside the set" % [case, _compared[case]])
	_finish("fractal_shader_parity")


func _probe_shader() -> Shader:
	var code := FileAccess.get_file_as_string(_shader_path)
	code = code.left(code.find("void fragment()"))
	var vertex := code.find("void vertex()")
	code = code.erase(vertex, code.find("\n}\n", vertex) + 3 - vertex)
	code = code.replace("varying vec3 world_pos;", "")
	var body := code.find("\n", code.find("render_mode"))
	var shader := Shader.new()
	shader.code = "shader_type canvas_item;\nrender_mode unshaded, blend_disabled;\n" + code.substr(body) + """
uniform vec3 offsets[%d];
uniform float test_lod;

void fragment() {
	uint bits = floatBitsToUint(scene_signed(offsets[int(FRAGCOORD.x)], test_lod, 0));
	COLOR = vec4(uvec4(bits, bits >> 8u, bits >> 16u, bits >> 24u) & uvec4(255u)) / 255.0;
}
""" % SAMPLES
	return shader


## The point [param size] short of a surface, along the preset's view and turned
## a little further each time that ray finds none.
func _near_surface(preset: Fractal3DPreset, size: float, params: Dictionary) -> PackedFloat64Array:
	var from := preset.camera_position_m
	for turn in 40:
		var direction := Basis.from_euler(Vector3(deg_to_rad(preset.camera_pitch_deg - 1.7 * turn),
			deg_to_rad(preset.camera_yaw_deg + 2.3 * turn), 0.0)) * Vector3.FORWARD
		var t := 0.0
		while t < preset.max_distance_m:
			var free := FractalDE.evaluate_at(from.x + direction.x * t, from.y + direction.y * t,
				from.z + direction.z * t, params)
			if free < 0.02 * size:
				t -= size
				return PackedFloat64Array([from.x + direction.x * t, from.y + direction.y * t,
					from.z + direction.z * t])
			t += 0.5 * free
	_check(false, "%s: no view ray reaches a surface" % preset.display_name)
	return PackedFloat64Array([from.x, from.y, from.z])


func _compare(preset: Fractal3DPreset, form: String, eye: PackedFloat64Array, size: float,
		lod: float, params: Dictionary) -> void:
	var offsets := PackedVector3Array()
	for i in SAMPLES:
		offsets.append(size * Vector3(_rng.randf_range(-1.0, 1.0), _rng.randf_range(-1.0, 1.0),
			_rng.randf_range(-1.0, 1.0)))
	_reference.update(eye[0], eye[1], eye[2], params)
	for key: String in params:
		_material.set_shader_parameter(key, params[key])
	for row: String in ["a", "b", "c", "d", "e"]:
		_material.set_shader_parameter("ref_" + row, _reference.get(row))
	_material.set_shader_parameter("offsets", offsets)
	_material.set_shader_parameter("test_lod", lod)
	_viewport.render_target_update_mode = SubViewport.UPDATE_ONCE
	await RenderingServer.frame_post_draw
	var distances := _viewport.get_texture().get_image().get_data().slice(0, SAMPLES * 4).to_float32_array()

	var errors: Array[float] = []
	for i in SAMPLES:
		if preset.fractal_type >= Fractal3DPreset.Type.MANDELBOX and distances[i] <= CLAMP_SHARE * lod:
			continue
		var expected := FractalDE.evaluate_at(eye[0] + offsets[i].x, eye[1] + offsets[i].y,
			eye[2] + offsets[i].z, params)
		var got := absf(distances[i]) if preset.fractal_type == Fractal3DPreset.Type.APOLLONIAN \
			else float(distances[i])
		errors.append(absf(got - expected) / size)
	errors.sort()
	var label := "%s %s at %s" % [preset.display_name, form, String.num_scientific(size)]
	var case := "%s %s" % [Fractal3DPreset.Type.keys()[preset.fractal_type], form]
	_compared[case] = _compared.get(case, 0) + errors.size()
	if errors.is_empty():
		return
	print("PARITY %s: %d points, median error %.5f%%, worst %.5f%%" % [label, errors.size(),
		100.0 * errors[errors.size() / 2], 100.0 * errors[-1]])
	_check(errors[-1] <= TOLERANCE, "%s: the shader is off by %.5f%% of the view" % [label, 100.0 * errors[-1]])
