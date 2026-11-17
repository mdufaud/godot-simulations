class_name VramRequirementTable
extends Resource
## Per-demo, per-tier VRAM needs, written by `tools/vram_probe.sh write=1`. Rerun the
## probe for a demo whose GPU allocations change (`check=1` says when it is stale).

const PATH := "res://resources/vram/vram_requirements.tres"

@export var entries: Array[VramRequirement] = []


static func load_default() -> VramRequirementTable:
	if not ResourceLoader.exists(PATH):
		return null
	return load(PATH) as VramRequirementTable


## The entry for this demo and tier. A demo without quality tiers has one entry,
## used for every tier.
func find(demo_key: String, tier: int) -> VramRequirement:
	var only: VramRequirement = null
	var count := 0
	for entry in entries:
		if entry.demo_key != demo_key:
			continue
		if entry.tier == tier:
			return entry
		only = entry
		count += 1
	return only if count == 1 else null


## Bytes the demo needs at this tier and window size, or -1 when not measured.
func bytes_for(demo_key: String, tier: int, window_size: Vector2i) -> int:
	var entry := find(demo_key, tier)
	return -1 if entry == null else entry.bytes_at(window_size)


func validate() -> String:
	var seen := {}
	for entry in entries:
		if entry == null or entry.demo_key.is_empty():
			return "entry without a demo key"
		var key := "%s/%d" % [entry.demo_key, entry.tier]
		if seen.has(key):
			return "duplicate entry %s" % key
		seen[key] = true
		if entry.fixed_bytes < 0 or entry.bytes_per_pixel < 0.0:
			return "negative size in %s" % key
	return ""
