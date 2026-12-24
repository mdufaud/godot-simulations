extends RefCounted
# One scene described for the steady water: its reaches, rocks and domain. configure() pours a preset in.

const Reach := preload("res://addons/river_flow/flow_reach.gd")
const SOURCE_REACH_M := 4.0


# Shared with the reaches' callables, so they never hold the layout itself.
class Flow extends RefCounted:
	var speed_m_s := 0.85
	var level_m := 0.06


var flow := Flow.new()
var reaches: Array = []
var rocks: Array[PackedVector3Array] = []
var domain := Rect2()


func configure(preset: RiverPreset) -> void:
	flow.speed_m_s = preset.speed_m_s
	flow.level_m = preset.water_level_m
	_apply()


func _apply() -> void:
	pass

