class_name VramBudget
extends RefCounted
## VRAM this process may still use on the GPU Godot renders with, from
## VK_EXT_memory_budget through the physics_native VulkanMemoryBudget class (the
## budget already discounts what other applications hold). Unknown without Vulkan,
## without the native library or without the extension; callers never warn then.
##
##     var vram := VramBudget.query()
##     if vram.known and need_bytes > vram.free_bytes():
##         ...

## Forces a budget in MiB (tests and warning captures); usage then comes from the
## RenderingDevice's own allocation counter.
const FORCE_ENV := "PHYSICS_TEST_VRAM_BUDGET_MIB"
const MIB := 1048576
## Usage above this share of the budget warns even without a table entry.
const NEARLY_FULL := 0.95

static var _native: Object = ClassDB.instantiate(&"VulkanMemoryBudget") \
	if ClassDB.class_exists(&"VulkanMemoryBudget") else null
static var _table: VramRequirementTable = VramRequirementTable.load_default()

var known := false
## Device-local memory on the card; 0 when unknown or forced.
var heap_bytes := 0
var budget_bytes := 0
var usage_bytes := 0
var adapter := ""


func free_bytes() -> int:
	return maxi(budget_bytes - usage_bytes, 0)


static func query() -> VramBudget:
	var status := VramBudget.new()
	status.adapter = RenderingServer.get_video_adapter_name()
	var rd := RenderingServer.get_rendering_device()
	if rd == null:
		return status
	var forced := OS.get_environment(FORCE_ENV)
	if forced.is_valid_int():
		status.known = true
		status.budget_bytes = int(forced) * MIB
		status.usage_bytes = rd.get_memory_usage(RenderingDevice.MEMORY_TOTAL)
		return status
	if _native == null or RenderingServer.get_current_rendering_driver_name() != "vulkan":
		return status
	var result: Dictionary = _native.query(
		rd.get_driver_resource(RenderingDevice.DRIVER_RESOURCE_TOPMOST_OBJECT, RID(), 0),
		rd.get_driver_resource(RenderingDevice.DRIVER_RESOURCE_PHYSICAL_DEVICE, RID(), 0))
	if result.is_empty():
		return status
	status.known = true
	status.heap_bytes = result.heap_bytes
	status.budget_bytes = result.budget_bytes
	status.usage_bytes = result.usage_bytes
	return status


## Bytes the demo needs at this tier and window size (tier < 0: a demo without
## quality tiers), or -1 when it was never measured.
static func need_bytes(demo_key: String, tier: int, window_size: Vector2i) -> int:
	return -1 if _table == null else _table.bytes_for(demo_key, maxi(tier, 0), window_size)


## True when the demo at this tier needs more than this process may use. The table
## holds process totals, so they compare with the budget, not with what is free.
func exceeds(demo_key: String, tier: int, window_size: Vector2i) -> bool:
	return known and need_bytes(demo_key, tier, window_size) > budget_bytes


## One line for the running demo, or "" when nothing is wrong or the budget is unknown.
func warning_for(demo_key: String, tier: int, window_size: Vector2i) -> String:
	if not known:
		return ""
	if exceeds(demo_key, tier, window_size):
		var tier_name := SimQualityProfile.tier_name(tier) if tier >= 0 else "This demo"
		return "%s needs ~%s of VRAM, %s available: lower the quality tier." % [tier_name,
			format_size(need_bytes(demo_key, tier, window_size)), format_size(budget_bytes)]
	if usage_bytes > budget_bytes * NEARLY_FULL:
		return "VRAM nearly full: %s used of %s available." % [format_size(usage_bytes),
			format_size(budget_bytes)]
	return ""


static func format_size(bytes: int) -> String:
	if bytes < 1024 * MIB:
		return "%d MiB" % (bytes / MIB)
	return "%.1f GiB" % (bytes / float(1024 * MIB))
