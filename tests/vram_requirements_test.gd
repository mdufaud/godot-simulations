extends "res://tests/test_case.gd"
## Value gate for the VRAM requirement table (tools/vram_probe.sh write=1): every
## registered demo is measured at every tier it has, the entries are sane, and the
## warning arithmetic holds with a forced budget. Headless: reading the real budget
## needs a GPU, so VramBudget is filled by hand here.

const GAME_MANAGER := preload("res://scripts/autoload/game_manager.gd")
const MIB := 1048576


func _initialize() -> void:
	_check_table_coverage()
	_check_warning_arithmetic()
	_finish("vram_requirements")


func _check_table_coverage() -> void:
	var table := VramRequirementTable.load_default()
	_check(table != null, "missing %s: run tools/vram_probe.sh write=1" % VramRequirementTable.PATH)
	if table == null:
		return
	var error := table.validate()
	_check(error.is_empty(), "table: %s" % error)
	var manager: Node = GAME_MANAGER.new()
	var keys := {}
	for demo in GAME_MANAGER.DEMOS:
		keys[demo.key] = true
		var tiered: bool = manager.settings.has(GAME_MANAGER.quality_key(demo.key))
		for tier in SimQualityProfile.tier_count() if tiered else 1:
			var entry := table.find(demo.key, tier)
			_check(entry != null and entry.tier == tier,
				"%s tier %d not measured: run tools/vram_probe.sh write=1 %s" % [demo.key, tier, demo.key])
			if entry != null:
				_check(entry.bytes_at(Vector2i(1280, 720)) > 0, "%s tier %d needs no VRAM" % [demo.key, tier])
	manager.free()
	for entry in table.entries:
		_check(keys.has(entry.demo_key), "table entry for unregistered demo %s" % entry.demo_key)


func _check_warning_arithmetic() -> void:
	var table := VramRequirementTable.new()
	var entry := VramRequirement.new()
	entry.demo_key = "probe_demo"
	entry.tier = 2
	entry.fixed_bytes = 100 * MIB
	entry.bytes_per_pixel = 10.0
	table.entries.append(entry)
	_check(table.bytes_for("probe_demo", 2, Vector2i(100, 100)) == 100 * MIB + 100000,
		"need = fixed + bytes_per_pixel * window pixels")
	_check(table.bytes_for("other_demo", 2, Vector2i(100, 100)) == -1, "unmeasured demo reads -1")
	var duplicate := VramRequirement.new()
	duplicate.demo_key = "probe_demo"
	duplicate.tier = 2
	table.entries.append(duplicate)
	_check(not table.validate().is_empty(), "duplicate entries pass validate()")
	table.entries.pop_back()

	var saved: VramRequirementTable = VramBudget._table
	VramBudget._table = table
	var vram := VramBudget.new()
	vram.budget_bytes = 50 * MIB
	_check(vram.warning_for("probe_demo", 2, Vector2i(100, 100)).is_empty(), "unknown budget warns")
	vram.known = true
	_check(vram.warning_for("probe_demo", 2, Vector2i(100, 100)).begins_with("High needs"),
		"a tier over the budget does not warn")
	vram.budget_bytes = 200 * MIB
	_check(vram.warning_for("probe_demo", 2, Vector2i(100, 100)).is_empty(), "a tier within budget warns")
	_check(vram.warning_for("other_demo", 2, Vector2i(100, 100)).is_empty(), "an unmeasured demo warns")
	vram.usage_bytes = 195 * MIB
	_check(vram.warning_for("probe_demo", 2, Vector2i(100, 100)).begins_with("VRAM nearly full"),
		"a nearly full card does not warn")
	VramBudget._table = saved
