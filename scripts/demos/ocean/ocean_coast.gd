class_name OceanCoast
extends OceanIsland
## The other coasts of the demo: the numbers and rocks of each, its shape is in OceanCoastKernels. The swell comes from -x.

enum Kind { COVE, SAND_ISLAND, CRESCENT, TWINS }

const BEACH_SLOPE := 1.0 / 10.0
const FACE_M := 5.0
const TERRACE_SLOPE := 1.0 / 38.0
const TERRACE_M := 40.0
const OUTER_SLOPE := 1.0 / 14.0
const DEEP_M := 9.0
const MEETING_M := 24.0
const CLIFF_SLOPE := 0.55
const CLIFF_REACH_M := 9.0
const COVE_CURVE_M := 60.0
const COVE_CENTER_M := Vector2(68.0, 0.0)
const COVE_HALF_M := Vector2(38.0, 74.0)
# Seaward end, landward end, half width of the two headlands that close the cove.
const HEADLANDS := [[Vector2(-10.0, -80.0), Vector2(70.0, -74.0), 13.0], [Vector2(2.0, 76.0), Vector2(70.0, 72.0), 15.0]]
const MESH_CELL_M := 0.4
const MESH_FINE_M := Vector2(75.0, 95.0)
const MESH_REACH_M := 900.0
# x, z, width m, yaw, tilt, share of the width sunk into the bed.
const ROCKS := {
	Kind.COVE: [
		[37.0, 15.0, 1.9, 0.4, 0.2, 0.35], [39.0, 17.5, 0.9, 2.1, -0.3, 0.4],
		[34.5, -13.0, 1.2, 1.2, 0.35, 0.4], [33.5, 27.0, 2.6, 5.2, -0.2, 0.3],
		[36.0, 30.0, 0.8, 3.3, 0.3, 0.45], [31.6, 40.0, 3.4, 0.9, -0.2, 0.3],
		[-19.0, -81.0, 13.0, 0.4, 0.1, 0.9], [-3.0, -71.0, 11.0, 2.1, -0.15, 0.9], [14.0, -67.0, 9.0, 1.2, 0.2, 0.8],
		[-8.0, 77.0, 14.0, 5.2, -0.1, 0.9], [9.0, 65.0, 10.0, 3.3, 0.15, 0.9], [24.0, 59.0, 8.0, 0.9, -0.2, 0.8],
		[-30.0, -72.0, 5.0, 2.7, 0.2, 0.4], [-19.0, 66.0, 4.5, 1.7, 0.2, 0.4],
	],
	Kind.SAND_ISLAND: [
		[-37.0, 21.0, 6.5, 0.4, 0.2, 0.2], [-42.0, 27.0, 4.2, 2.1, -0.3, 0.2], [-33.5, 28.0, 4.6, 1.2, 0.3, 0.15],
		[-41.5, -27.0, 7.5, 5.2, -0.2, 0.2], [-35.0, -33.0, 5.0, 3.3, 0.3, 0.2], [-47.0, -20.5, 3.6, 0.9, -0.2, 0.2],
		[-30.0, 12.0, 1.6, 2.7, 0.25, 0.3], [-24.0, 17.0, 2.4, 1.7, 0.2, 0.3], [-20.0, -22.0, 3.2, 0.2, 0.2, 0.3],
	],
	Kind.CRESCENT: [
		[-30.0, 4.0, 5.0, 0.4, 0.2, 0.2], [-14.0, 16.0, 3.0, 2.1, -0.3, 0.2], [-10.0, -14.0, 4.0, 1.2, 0.3, 0.2],
		[-44.0, -34.0, 6.5, 5.2, -0.2, 0.2], [-46.0, 36.0, 3.4, 0.9, 0.2, 0.2],
	],
	Kind.TWINS: [
		[-12.0, 0.0, 4.5, 0.4, 0.2, 0.2], [2.0, 5.0, 2.6, 2.1, -0.3, 0.2], [-38.0, 44.0, 6.0, 1.2, 0.3, 0.2],
		[-36.0, -30.0, 3.8, 5.2, -0.2, 0.2],
	],
}

var kind := Kind.COVE


func _init(coast_kind: Kind = Kind.COVE) -> void:
	kind = coast_kind
	_solid_rock_width_m = 0.8


func _settings() -> Dictionary:
	return super().merged({
		coast = OceanSceneConfig.Coast.COVE + kind, headlands = HEADLANDS,
		beach_slope = BEACH_SLOPE, face_m = FACE_M, terrace_slope = TERRACE_SLOPE, terrace_m = TERRACE_M,
		outer_slope = OUTER_SLOPE, deep_m = DEEP_M, meeting_m = MEETING_M, cliff_slope = CLIFF_SLOPE,
		cliff_reach_m = CLIFF_REACH_M, cove_curve_m = COVE_CURVE_M, cove_center_m = COVE_CENTER_M, cove_half_m = COVE_HALF_M,
	}, true)


func _place_rocks() -> void:
	# The cliff scan is a hollow shell and the rock face a flat slab: the third shape is a squashed boulder.
	var shapes: Array[PackedScene] = [BOULDER_ROCK, DESERT_ROCK, BOULDER_ROCK]
	var placed: Array = ROCKS[kind]
	for index in placed.size():
		var rock: Array = placed[index]
		var point := Vector2(rock[0], rock[1])
		var stretch := Vector3(1.35, 0.9, 0.75) if index % 3 == 2 else Vector3(1.0, 1.4, 1.0)
		_add_rock(shapes[index % 3], "Rock%d" % index, point, rock[2], rock[3],
			_height_at(point) - rock[2] * rock[5] * 0.3, stretch, rock[4])


# One mesh, fine around the shore and coarser out to the horizon.
func _bake_surfaces() -> void:
	_surfaces.append(_surface.callv(OceanGround.kernel().grid_surface(_settings(), _axis(MESH_FINE_M.x), _axis(MESH_FINE_M.y))))


static func _axis(fine_m: float) -> PackedFloat32Array:
	var values := PackedFloat32Array([0.0])
	var step := MESH_CELL_M
	while values[values.size() - 1] < MESH_REACH_M:
		if values[values.size() - 1] > fine_m:
			step *= 1.07
		values.append(values[values.size() - 1] + step)
	var all := PackedFloat32Array()
	for i in range(values.size() - 1, 0, -1):
		all.append(-values[i])
	all.append_array(values)
	return all
