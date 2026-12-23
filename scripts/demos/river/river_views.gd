extends RefCounted
# Camera poses of each scene and how far the orbit target may travel.

const Scenes := preload("river_scenes.gd")
const BOUNDS_M := [Vector2(18.0, 30.0), Vector2(10.0, 22.0), Vector2(18.0, 22.0), Vector2(22.0, 22.0)]
# Distance, pitch and yaw around the channel's middle.
const STEEP := {
	"default": Vector3(20.0, -50.0, 20.0), "near": Vector3(10.0, -30.0, 20.0), "top": Vector3(34.0, -88.0, 0.0),
	"far": Vector3(48.0, -50.0, 20.0), "low": Vector3(12.0, -14.0, 215.0), "low_down": Vector3(14.0, -24.0, 35.0),
}
# Orbit target, then distance, pitch and yaw.
const CASCADE := {
	"default": [Vector3(0.0, 2.0, 0.0), Vector3(30.0, -32.0, 160.0)],
	"pool": [Vector3(0.0, 0.8, -6.0), Vector3(14.0, -18.0, 170.0)],
	"lips_main": [Vector3(-4.0, 5.3, 12.0), Vector3(13.0, -20.0, 165.0)],
	"lips_side": [Vector3(-4.0, 4.8, 11.0), Vector3(16.0, -14.0, 115.0)],
	"tributary": [Vector3(9.0, 4.0, 2.0), Vector3(12.0, -22.0, 215.0)],
	"top": [Vector3(0.0, 2.0, 0.0), Vector3(42.0, -80.0, 180.0)],
	"low": [Vector3(-3.0, 1.0, -3.0), Vector3(7.0, 5.0, 175.0)],
}
const MEANDER := {
	"default": [Vector3(-0.5, 0.0, 5.0), Vector3(12.0, -20.0, -32.0)],
	"near": [Vector3(-0.9, 0.0, 5.5), Vector3(9.0, -18.0, -25.0)],
	"wide": [Vector3(0.0, 0.0, 0.0), Vector3(48.0, -38.0, 32.0)],
	"rocks": [Vector3(1.5, 0.0, 8.0), Vector3(7.0, -42.0, -30.0)],
}


static func keep_in_bounds(orbit: OrbitCamera, index: int, terrain: RefCounted) -> void:
	var bounds: Vector2 = BOUNDS_M[index]
	orbit.target.x = clampf(orbit.target.x, -bounds.x, bounds.x)
	orbit.target.z = clampf(orbit.target.z, -bounds.y, bounds.y)
	if index == Scenes.MEANDER or index == Scenes.STEEP:
		orbit.target.y = terrain.sample_height(Vector2(orbit.target.x, orbit.target.z), 0.65 if index == Scenes.MEANDER else 0.06) + 0.1


static func apply(orbit: OrbitCamera, index: int, terrain: RefCounted, view: String, preset: RiverPreset) -> void:
	var target := Vector3.ZERO
	var pose: Vector3
	match index:
		Scenes.STEEP:
			target = Vector3(0.0, terrain.sample_height(Vector2.ZERO, preset.water_level_m), 0.0)
			pose = STEEP.get(view, STEEP["default"])
		Scenes.CASCADE:
			var found: Array = CASCADE.get(view, CASCADE["default"])
			target = found[0] + Vector3(0.0, preset.water_level_m, 0.0)
			pose = found[1]
		Scenes.WATERFALL:
			var found := _waterfall(terrain, view, preset)
			target = found[0]
			pose = found[1]
		_:
			var found: Array = MEANDER.get(view, MEANDER["default"])
			target = found[0]
			target.y = RiverLandscape.water_height(Vector2(target.x, target.z), 0.65) + 0.1
			pose = found[1]
	orbit.target = target
	orbit.distance = pose.x
	orbit.pitch = pose.y
	orbit.yaw = pose.z
	orbit._update_transform()


static func _waterfall(terrain: RefCounted, view: String, preset: RiverPreset) -> Array:
	var crest: float = terrain.CREST_Z_M
	var level := preset.water_level_m
	var impact: float = crest - (terrain.run_m() if not terrain.is_vertical() else preset.speed_m_s * sqrt(2.0 * terrain.HEIGHT_M / 9.81))
	match view:
		"lip", "near", "lip_top":
			return [Vector3(0.0, 5.4 + level, crest - 0.6), Vector3(7.5, -45.0 if view == "lip_top" else -18.0, 168.0)]
		"impact":
			return [Vector3(0.0, 0.6 + level, impact - 0.6), Vector3(8.0, -16.0, 168.0)]
		"front":
			return [Vector3(0.0, 3.0 + level, (crest + impact) * 0.5), Vector3(10.0, -12.0, 180.0)]
		# Inside the gorge: farther round, the camera would sit in its wall.
		"side", "underside":
			return [Vector3(0.0, 3.3 + level, crest - 1.0), Vector3(6.5, -14.0 if view == "side" else 8.0, 145.0)]
		"top":
			return [Vector3(0.0, 5.7 + level, crest - 0.2), Vector3(8.0, -58.0, 90.0)]
		"impact_top":
			return [Vector3(0.0, level, impact + 0.25), Vector3(7.0, -58.0, 155.0)]
	var distance := maxf(21.0 if view == "wide" else 16.0, Vector2(terrain.run_m(), terrain.HEIGHT_M).length() * 1.3)
	return [Vector3(0.0, 3.0 + level, (crest + impact) * 0.5), Vector3(distance, -16.0, 168.0)]
