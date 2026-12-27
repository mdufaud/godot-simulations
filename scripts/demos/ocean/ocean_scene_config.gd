class_name OceanSceneConfig
extends Resource
## One scene of the ocean demo: which coast, the sea and the look it starts with, and its framing.

enum Coast { NONE, ROCKY_ISLAND, COVE, SAND_ISLAND, CRESCENT, TWINS }

@export var display_name := ""
@export var coast := Coast.NONE
@export var sea_preset: OceanPreset
@export var look: OceanLookPreset
@export_group("Camera")
@export var camera_target := Vector3(0.0, 1.8, 0.0)
@export var camera_distance_m := 50.0
@export var camera_pitch_deg := -1.0
@export var camera_yaw_deg := 0.0
## The camera goes up and down with the sea like a boat: camera_target.y is then its height over the water.
@export var camera_rides_water := false


func validate() -> String:
	if display_name.is_empty() or sea_preset == null or look == null:
		return "a scene needs a name, a sea preset and a look"
	if camera_distance_m <= 0.0:
		return "camera_distance_m must be positive"
	if coast != Coast.NONE and sea_preset.surf == null:
		return "the sea preset of a coast needs a surf config"
	return ""


func create_coast() -> OceanIsland:
	match coast:
		Coast.NONE:
			return null
		Coast.ROCKY_ISLAND:
			return OceanIsland.new()
	return OceanCoast.new((coast - Coast.COVE) as OceanCoast.Kind)
