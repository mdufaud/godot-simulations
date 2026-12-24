extends RefCounted
# What hides the foot of each fall: one emitter of splashes and mist along its landing lines.

const ProcessShader := preload("shaders/flow_spray_process.gdshader")
const DrawShader := preload("shaders/flow_spray.gdshader")
const MAX_POINTS := 64
const COLUMN_M := preload("flow_grid.gd").CELL_M
const SPLASHES_PER_M := 9.0
const MIST_PER_M := 4.0
const MAX_PARTICLES := 110
# How much larger the mist of a tall fall is, and the heights between which it grows.
const TALL_PLUME := 2.6
const TALL_M := Vector2(5.0, 30.0)


static func build(parent: Node3D, falls: Array, bed: Callable, pattern: Texture2D) -> void:
	var draw := ShaderMaterial.new()
	draw.shader = DrawShader
	draw.render_priority = 2
	draw.set_shader_parameter("pattern", pattern)
	var quad := QuadMesh.new()
	quad.material = draw
	for fall: Dictionary in falls:
		var points := PackedVector3Array()
		var length := 0.0
		for line: PackedVector2Array in fall.landing:
			for i in line.size():
				points.append(Vector3(line[i].x, maxf(bed.call(line[i]) + 0.05, fall.level), line[i].y))
				length += line[i].distance_to(line[i - 1]) if i > 0 else 0.0
		if points.size() > 1:
			parent.add_child(_emitter(points, length, fall, quad, true))
		# Along the whole line where the sheet breaks on rock: splashes only, mist would sit on the rock as a blob.
		var hits: PackedVector3Array = fall.hits
		if hits.size() > 1:
			parent.add_child(_emitter(hits, hits.size() * COLUMN_M, fall, quad, false))


static func _emitter(points: PackedVector3Array, length: float, fall: Dictionary, quad: Mesh, misty: bool) -> GPUParticles3D:
	var bounds := AABB(points[0], Vector3.ZERO)
	for point in points:
		bounds = bounds.expand(point)
	var splashes := ceili(length * SPLASHES_PER_M)
	var plume := lerpf(1.0, TALL_PLUME, smoothstep(TALL_M.x, TALL_M.y, fall.drop_m))
	var mist := ceili(length * MIST_PER_M * plume) if misty else 0
	# Longer lines are thinned along their whole length.
	var stride := ceili(float(points.size()) / MAX_POINTS)
	var kept := PackedVector3Array()
	for i in range(0, points.size(), stride):
		kept.append(points[i])
	var process := ShaderMaterial.new()
	process.shader = ProcessShader
	process.set_shader_parameter("points", kept)
	process.set_shader_parameter("point_count", kept.size())
	process.set_shader_parameter("forward", Vector3(fall.direction.x, 0.0, fall.direction.y))
	process.set_shader_parameter("strength", fall.strength)
	process.set_shader_parameter("plume", plume)
	process.set_shader_parameter("level", fall.level)
	process.set_shader_parameter("splashes", ceili(MAX_PARTICLES * float(splashes) / maxi(splashes + mist, MAX_PARTICLES))
			if splashes + mist > MAX_PARTICLES else splashes)
	var particles := GPUParticles3D.new()
	particles.amount = clampi(splashes + mist, 2, MAX_PARTICLES)
	particles.lifetime = 600.0
	particles.explosiveness = 1.0
	particles.preprocess = 3.0
	particles.fixed_fps = 60
	particles.local_coords = false
	particles.process_material = process
	particles.draw_pass_1 = quad
	particles.visibility_aabb = bounds.grow(8.0)
	particles.cast_shadow = GeometryInstance3D.SHADOW_CASTING_SETTING_OFF
	return particles
