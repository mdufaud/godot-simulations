class_name RiverPreset extends Resource
# What the river demo changes: the discharge (speed and level) and how the water looks.

@export var display_name: String = "Natural Flow"
@export_range(0.0, 4.0, 0.01) var speed_m_s: float = 0.85
@export_range(-0.2, 0.65, 0.01) var water_level_m: float = 0.06
@export_range(0.0, 1.0, 0.01) var clarity: float = 0.82
@export_range(0.0, 2.0, 0.01) var foam_amount: float = 0.65


func validate() -> String:
	if not is_finite(speed_m_s) or speed_m_s < 0.0 or speed_m_s > 4.0:
		return "River speed must be between 0 and 4 m/s"
	if not is_finite(water_level_m) or water_level_m < -0.2 or water_level_m > 0.65:
		return "River level must be between -0.2 and 0.65 m"
	if not is_finite(clarity) or clarity < 0.0 or clarity > 1.0:
		return "River clarity must be between 0 and 1"
	if not is_finite(foam_amount) or foam_amount < 0.0 or foam_amount > 2.0:
		return "River foam amount must be between 0 and 2"
	return ""
