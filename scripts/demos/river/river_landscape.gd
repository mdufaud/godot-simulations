class_name RiverLandscape
extends "res://scripts/demos/river/river_terrain.gd"

const DOMAIN_M := Vector2(48.0, 108.0)
const SLOPE := 0.003
const DROP_CENTERS_M := Vector3(14.0, 6.0, -3.0)
const DROP_HEIGHTS_M := Vector3(0.35, 0.55, 0.35)
const DROP_HALF_WIDTH_M := 1.4
# The surface comes down a drop more gently than its bed.
const WATER_DROP_HALF_WIDTH_M := 2.6

func _init() -> void:
	domain_m = DOMAIN_M
	surface_slope = SLOPE


func sample_bed(point: Vector2) -> float:
	return bed_height(point)


func sample_height(point: Vector2, level_m: float) -> float:
	return water_height(point, level_m)


func channel_center_x(z: float) -> float:
	return center_x(z)


func channel_half_width(z: float) -> float:
	return half_width(z)


static func center_x(z: float) -> float:
	return 3.8 * sin(z * 0.075) + 1.1 * sin(z * 0.17 + 0.6)


static func half_width(z: float) -> float:
	return 3.0 + 0.6 * cos(z * 0.12) + 1.3 * exp(-pow((z + 15.0) / 11.0, 2.0))


static func bed_height(point: Vector2) -> float:
	var edge := absf(point.x - center_x(point.y)) - half_width(point.y)
	var bank := smoothstep(-1.3, 5.5, edge)
	var noise := 0.13 * sin(point.x * 0.55 + sin(point.y * 0.2))
	noise += 0.08 * sin(point.y * 0.81 + point.x * 0.36)
	var hillside := 1.0 - exp(-maxf(edge - 6.0, 0.0) * 0.08)
	return channel_height(point.y, point.x) - 0.64 + bank * 2.05 + noise * (0.2 + bank) + hillside * 3.2


static func channel_height(z: float, x: float = 0.0, half_width_m: float = DROP_HALF_WIDTH_M) -> float:
	var height := z * SLOPE
	for index in 3:
		var center := drop_center(x, index)
		height += DROP_HEIGHTS_M[index] * smoothstep(center - half_width_m, center + half_width_m, z)
	return height


static func drop_center(x: float, index: int) -> float:
	return DROP_CENTERS_M[index] + 0.65 * sin(x * 0.72 + index * 0.87) + 0.27 * sin(x * 1.38 + index * 0.5)


static func water_height(point: Vector2, level_m: float) -> float:
	return channel_height(point.y, point.x, WATER_DROP_HALF_WIDTH_M) + level_m


func reference_velocity(point: Vector2) -> Vector2:
	var derivative := 3.8 * 0.075 * cos(point.y * 0.075)
	derivative += 1.1 * 0.17 * cos(point.y * 0.17 + 0.6)
	var tangent := Vector2(-derivative, -1.0).normalized()
	var width := half_width(point.y)
	var lateral := absf(point.x - center_x(point.y)) / width
	return tangent * (3.6 / width) * lerpf(1.0, 0.3, smoothstep(0.55, 1.25, lateral))
