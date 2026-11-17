extends Node
## VRAM each demo needs per quality tier, for resources/vram/vram_requirements.tres.
## Driven by tools/vram_probe.sh (one process per demo and tier, private user data):
##
##   tools/vram_probe.sh                       # every demo and tier, print only
##   tools/vram_probe.sh write=1               # ... and rewrite those table entries
##   tools/vram_probe.sh check=1 smoke_demo    # re-measure, fail when the table is off
##
## Modes, picked by the user arguments after `--`:
## - list=1 (headless): one `VRAM DEMO <key> tiers=<n>` line per registered demo.
## - demo=<key> tier=<t> seconds=<s>: the demo runs for <s> at the large window size,
##   then settles at the small one. What is measured is the process total (Godot's VMA
##   allocation counter), engine render targets included: a demo shrinks or grows those
##   with its render scale and MSAA, so an empty-scene baseline would not subtract out.
##   The two sizes split the total into a fixed part and a part per window pixel.
##   Prints one `VRAM RESULT` line.
## - results=<file> write=1|check=1 (headless): writes or checks the table from the
##   RESULT lines.

const LARGE := Vector2i(2560, 1440)
const SMALL := Vector2i(1280, 720)
const SETTLE_FRAMES := 90
const CHECK_TOLERANCE := 0.15
const CHECK_FLOOR_BYTES := 16 * 1048576
const RISE_BYTES := 8 * 1048576
## Matches the --fixed-fps tools/vram_probe.sh passes.
const FPS := 30

var _args := {}


func _ready() -> void:
	for arg in OS.get_cmdline_user_args():
		var split := arg.split("=", true, 1)
		if split.size() == 2:
			_args[split[0]] = split[1]
	if _args.has("list"):
		_list()
	elif _args.has("results"):
		_table(String(_args.results), _args.get("check", "0") == "1")
	elif _args.has("demo"):
		_measure.call_deferred(String(_args.demo), int(_args.get("tier", "0")),
			float(_args.get("seconds", "10")))
	else:
		printerr("usage: vram_probe.tscn -- list=1 | demo=<key> tier=<t> | results=<file> write=1|check=1")
		get_tree().quit(2)


func _list() -> void:
	for demo in GameManager.DEMOS:
		var tiered: bool = GameManager.demo_quality_tier(demo.key) >= 0
		print("VRAM DEMO %s tiers=%d" % [demo.key, SimQualityProfile.tier_count() if tiered else 1])
	print("VRAM LIST DONE")
	get_tree().quit(0)


func _usage() -> int:
	return RenderingServer.get_rendering_device().get_memory_usage(RenderingDevice.MEMORY_TOTAL)


func _frames(count: int) -> void:
	for i in count:
		await get_tree().process_frame


func _resize(size: Vector2i) -> bool:
	get_window().size = size
	await _frames(SETTLE_FRAMES)
	return get_window().size == size


func _measure(demo_key: String, tier: int, seconds: float) -> void:
	if RenderingServer.get_rendering_device() == null:
		_fail(demo_key, tier, "no RenderingDevice")
		return
	if not await _resize(LARGE):
		_fail(demo_key, tier, "window stayed %s, wanted %s" % [get_window().size, LARGE])
		return
	if GameManager.demo_quality_tier(demo_key) >= 0:
		GameManager.set_setting(GameManager.quality_key(demo_key), tier)
	GameManager.current_demo = demo_key
	var demo := (load(GameManager.demo_scene(demo_key)) as PackedScene).instantiate()
	get_tree().root.add_child(demo)
	var frames := maxi(int(seconds * FPS), 2)
	var peak := 0
	var mid := 0
	for i in frames:
		await get_tree().process_frame
		var usage := _usage()
		peak = maxi(peak, usage)
		if i == frames / 2:
			mid = usage
	var end_large := _usage()
	if not await _resize(SMALL):
		_fail(demo_key, tier, "window stayed %s, wanted %s" % [get_window().size, SMALL])
		return
	var end_small := _usage()
	var root := get_tree().root
	var msaa := int(root.msaa_3d)
	var render_scale := root.scaling_3d_scale
	var state: Variant = demo.get("quality")
	var effective: int = state.effective if state is SimQualityState else -1
	# Freed before quitting, as the menu does: some demos abort when the engine tears
	# them down mid-run.
	demo.queue_free()
	await _frames(10)

	var pixels_large := LARGE.x * LARGE.y
	var per_pixel := maxf(float(end_large - end_small) / (pixels_large - SMALL.x * SMALL.y), 0.0)
	var fixed := maxi(peak - int(per_pixel * pixels_large), 0)
	print("VRAM RESULT demo=%s tier=%d fixed_bytes=%d bytes_per_pixel=%.4f large_mib=%.1f small_mib=%.1f rising=%d msaa=%d scale=%.2f effective_tier=%d adapter=%s" % [
		demo_key, tier, fixed, per_pixel, peak / 1048576.0, end_small / 1048576.0,
		int(end_large > mid + RISE_BYTES), msaa, render_scale, effective,
		RenderingServer.get_video_adapter_name().uri_encode()])
	print("VRAM MEASURE DONE")
	get_tree().quit(0)


func _fail(demo_key: String, tier: int, reason: String) -> void:
	print("VRAM FAIL demo=%s tier=%d %s" % [demo_key, tier, reason])
	get_tree().quit(1)


func _parse(line: String) -> Dictionary:
	var fields := {}
	for token in line.trim_prefix("VRAM RESULT ").split(" ", false):
		var split := token.split("=", true, 1)
		if split.size() == 2:
			fields[split[0]] = split[1]
	return fields


func _table(results_path: String, check: bool) -> void:
	var file := FileAccess.open(results_path, FileAccess.READ)
	if file == null:
		print("VRAM FAIL cannot read %s" % results_path)
		get_tree().quit(1)
		return
	var table := VramRequirementTable.load_default()
	if table == null:
		table = VramRequirementTable.new()
	var failures := 0
	var today := Time.get_date_string_from_system()
	for line in file.get_as_text().split("\n", false):
		if not line.begins_with("VRAM RESULT "):
			continue
		var fields := _parse(line)
		var measured := VramRequirement.new()
		measured.demo_key = fields.demo
		measured.tier = int(fields.tier)
		measured.fixed_bytes = int(fields.fixed_bytes)
		measured.bytes_per_pixel = float(fields.bytes_per_pixel)
		measured.adapter = String(fields.adapter).uri_decode()
		measured.measured_on = today
		var existing := table.find(measured.demo_key, measured.tier)
		if existing != null and existing.tier != measured.tier:
			existing = null
		if check:
			failures += _check_entry(existing, measured)
		elif existing != null:
			table.entries[table.entries.find(existing)] = measured
		else:
			table.entries.append(measured)
	if check:
		print("VRAM CHECK %s (%d off)" % ["PASS" if failures == 0 else "FAIL", failures])
		get_tree().quit(0 if failures == 0 else 1)
		return
	table.entries.sort_custom(func(a: VramRequirement, b: VramRequirement) -> bool:
		return a.demo_key < b.demo_key or (a.demo_key == b.demo_key and a.tier < b.tier))
	var error := table.validate()
	if error.is_empty():
		DirAccess.make_dir_recursive_absolute(VramRequirementTable.PATH.get_base_dir())
		var status := ResourceSaver.save(table, VramRequirementTable.PATH)
		error = "" if status == OK else "save failed: %s" % error_string(status)
	print("VRAM WRITE %s" % ("DONE %d entries" % table.entries.size() if error.is_empty() else "FAIL " + error))
	get_tree().quit(0 if error.is_empty() else 1)


func _check_entry(existing: VramRequirement, measured: VramRequirement) -> int:
	var label := "%s tier %d" % [measured.demo_key, measured.tier]
	if existing == null:
		print("VRAM OFF %s: not in the table" % label)
		return 1
	var want := existing.bytes_at(LARGE)
	var got := measured.bytes_at(LARGE)
	var allowed := maxi(int(want * CHECK_TOLERANCE), CHECK_FLOOR_BYTES)
	if absi(got - want) <= allowed:
		return 0
	print("VRAM OFF %s: table %.1f MiB, measured %.1f MiB at %s" % [label, want / 1048576.0,
		got / 1048576.0, LARGE])
	return 1
