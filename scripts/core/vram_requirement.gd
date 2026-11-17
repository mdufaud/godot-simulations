class_name VramRequirement
extends Resource
## VRAM the whole process holds while one demo runs at one quality tier, engine
## render targets included, measured by tools/vram_probe.sh: a fixed part plus a part
## per window pixel, so the value holds at any window size.

@export var demo_key := ""
@export var tier := 0
@export var fixed_bytes := 0
@export var bytes_per_pixel := 0.0
@export var adapter := ""
@export var measured_on := ""


func bytes_at(window_size: Vector2i) -> int:
	return fixed_bytes + int(bytes_per_pixel * window_size.x * window_size.y)
