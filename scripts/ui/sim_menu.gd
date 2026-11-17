class_name SimMenu
extends Control
## Shared control panel for every simulation demo. A gear button (top-right) opens
## a translucent, touch-friendly options panel with collapsible category sections,
## a live FPS readout, a factory-reset button and a Back button. Debug toggles live
## in an always-visible icon strip under the gear (add_debug_toggle), and demo
## actions (fire, pour, throw, reset) in a bottom-right strip (add_action /
## add_action_toggle) so they stay usable while the options panel is open. Every
## value widget persists to UserSettings and restores on load; actions never do.

signal panel_toggled(open: bool)
signal settings_reset

@export var title: String = "":
	set(value):
		title = value
		if is_node_ready():
			_title_label.text = value

@onready var _back_button: Button = $TopRight/BackButton
@onready var _gear_button: Button = $TopRight/GearButton
@onready var _debug_strip: VBoxContainer = $TopRight/DebugStrip
@onready var _action_lane: ScrollContainer = $BottomRight
@onready var _action_bar: GridContainer = $BottomRight/ActionBar
@onready var _panel: PanelContainer = $Panel
@onready var _header: HBoxContainer = $Panel/VBox/Header
@onready var _title_label: Label = $Panel/VBox/Header/TitleLabel
@onready var _close_button: Button = $Panel/VBox/Header/CloseButton
@onready var _fps_label: Label = $FPSLabel
@onready var _content: VBoxContainer = $Panel/VBox/Scroll/Margin/Content
@onready var _reset_button: Button = $Panel/VBox/Footer/ResetButton

## Widgets are appended to _current (open group), else _section_body (open section),
## else _content.
var _current: Control = null
var _section_body: Control = null

## Section under which widget values are stored. Defaults to the running demo key.
@export var persist_id: String = ""

## Scene the Back button loads. Empty falls back to the GameManager autoload.
@export_file("*.tscn") var back_scene: String = ""

## The UserSettings autoload, looked up once. Null when the project does not have it,
## in which case widget values simply do not persist.
var _settings: Node = null

## persist key -> {node, cb, kind, default}. Keys are "<section>/<label>".
var _entries: Dictionary = {}
var _section: String = "General"
var _restored := false
var _reset_dialog: ConfirmationDialog = null
var _actions: Array[Button] = []
var _action_shortcuts: Dictionary = {}
var _action_layout_key := ""
var _layout_check_frame := 0
var _panel_moved := false
var _dragging_panel := false
var _drag_offset := Vector2.ZERO
var _mouse_controller: Node = null
var _vram_label: Label = null
var _vram_check_s := 0.0

const ACTION_BUTTON_SIZE := Vector2(56.0, 56.0)
const VRAM_CHECK_PERIOD_S := 1.0
const AZERTY_ACTION_KEYS := "&é\"'(-è_ç"

# Cached styleboxes so SimMenu's flat look doesn't inherit the chunky main-menu theme.
var _sb_section: StyleBoxFlat
var _sb_section_hover: StyleBoxFlat
var _sb_section_open: StyleBoxFlat
var _sb_track: StyleBoxFlat
var _sb_fill: StyleBoxFlat
var _sb_empty: StyleBoxEmpty


func _flat(color: Color, radius: int, mh: int, mv: int) -> StyleBoxFlat:
	var sb := StyleBoxFlat.new()
	sb.bg_color = color
	sb.set_corner_radius_all(radius)
	sb.content_margin_left = mh
	sb.content_margin_right = mh
	sb.content_margin_top = mv
	sb.content_margin_bottom = mv
	return sb


func _build_styles() -> void:
	_sb_section = _flat(Color(0.14, 0.17, 0.22, 0.85), 6, 10, 7)
	_sb_section_hover = _flat(Color(0.19, 0.23, 0.30, 0.95), 6, 10, 7)
	_sb_section_open = _flat(Color(0.18, 0.24, 0.33, 1.0), 6, 10, 7)
	_sb_section_open.border_width_left = 3
	_sb_section_open.border_color = Color(0.32, 0.6, 0.95, 1.0)
	# 2px top/bottom content margin gives the otherwise-flat track a slim visible band.
	_sb_track = _flat(Color(0.24, 0.27, 0.33, 1.0), 2, 0, 2)
	_sb_fill = _flat(Color(0.30, 0.56, 0.92, 1.0), 2, 0, 2)
	_sb_empty = StyleBoxEmpty.new()


func _layout_panel() -> void:
	var vp := get_viewport_rect().size
	_panel.set_anchors_preset(Control.PRESET_TOP_LEFT)
	_panel.size = Vector2(minf(440.0, vp.x - 116.0), minf(600.0, vp.y - 80.0))
	if not _panel_moved:
		_panel.position = Vector2(20.0, 60.0)
	_clamp_panel_position()


func _clamp_panel_position() -> void:
	var margin := Vector2(20.0, 20.0)
	var limit := (get_viewport_rect().size - _panel.size - margin).max(margin)
	_panel.position = _panel.position.clamp(margin, limit)


func _on_header_gui_input(event: InputEvent) -> void:
	if event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		_dragging_panel = event.pressed
		_drag_offset = _panel.get_global_transform().affine_inverse() \
			* (_header.get_global_transform() * event.position)
		_header.accept_event()


func _layout_action_lane() -> void:
	var top_strip: Control = $TopRight
	var top: float = top_strip.position.y + top_strip.size.y + 12.0
	var vp_size := get_viewport_rect().size
	var available_height := maxf(120.0, vp_size.y - top - 20.0)
	# One column while it fits, two as soon as it overflows: a clipped lane hides actions
	# with no affordance, so spilling sideways beats scrolling.
	var max_width := maxf(56.0, vp_size.x - 40.0)
	_action_bar.columns = 1
	if _action_bar.get_combined_minimum_size().y > available_height and max_width >= 118.0:
		_action_bar.columns = 2

	var action_width := 56.0 if _action_bar.columns == 1 else 118.0
	action_width = minf(action_width, max_width)
	_action_lane.offset_left = -action_width - 20.0
	_action_lane.offset_right = -20.0
	var action_height := _action_bar.get_combined_minimum_size().y
	var lane_height := minf(maxf(120.0, action_height), available_height)
	_action_lane.offset_top = -lane_height - 20.0
	# Still taller than the lane after two columns: keep it scrollable and start at the top.
	_action_lane.vertical_scroll_mode = ScrollContainer.SCROLL_MODE_DISABLED \
		if action_height <= lane_height else ScrollContainer.SCROLL_MODE_SHOW_NEVER
	_action_lane.scroll_vertical = 0


func _host() -> Node:
	if _current != null:
		return _current
	if _section_body != null:
		return _section_body
	return _content


func _ready() -> void:
	set_focus_behavior_recursive(Control.FOCUS_BEHAVIOR_DISABLED)
	_build_styles()
	_title_label.text = title
	_gear_button.pressed.connect(_on_gear_pressed)
	_close_button.pressed.connect(_on_close_pressed)
	_reset_button.pressed.connect(_on_reset_pressed)
	_back_button.pressed.connect(_on_back_pressed)
	_header.gui_input.connect(_on_header_gui_input)
	_panel.resized.connect(_clamp_panel_position)
	# Fat, grabbable scrollbar for touch; drag-to-scroll still works too. Content keeps a
	# 30px right margin (tscn) so the bar sits in its own lane, not over the sliders.
	($Panel/VBox/Scroll as ScrollContainer).get_v_scroll_bar().custom_minimum_size.x = 22
	_layout_panel()
	_layout_action_lane.call_deferred()
	get_viewport().size_changed.connect(_layout_panel)
	get_viewport().size_changed.connect(_layout_action_lane)
	_settings = get_node_or_null("/root/UserSettings")
	var manager := get_node_or_null("/root/GameManager")
	if persist_id.is_empty() and manager != null:
		persist_id = str(manager.current_demo)
	if persist_id.is_empty():
		var current_scene := get_tree().current_scene
		if current_scene != null:
			persist_id = current_scene.scene_file_path.get_file().get_basename()
	_add_fps_limit()
	_build_vram_label()
	_restore_all.call_deferred()


## Widgets are built from the controller's _ready(), which runs after ours, so the
## first restore is deferred. Anything registered later restores immediately.
func _restore_all() -> void:
	_restored = true
	for key in _entries:
		_restore_one(key)


func _restore_one(key: String) -> void:
	# An anonymous menu (no GameManager demo, standalone scene) must not share one
	# state bucket with every other anonymous menu, so it never persists.
	if persist_id.is_empty() or _settings == null \
			or not _settings.has_sim_value(persist_id, key):
		return
	var stored: Variant = _settings.get_sim_value(persist_id, key, null)
	var entry: Dictionary = _entries[key]
	_apply_value(entry, stored)


# --- Persistence (no-ops without the UserSettings autoload or an identity) -----

func _persist(key: String, value: Variant) -> void:
	if _settings != null and not persist_id.is_empty():
		_settings.set_sim_value(persist_id, key, value)


func _persisted(key: String, default_val: Variant) -> Variant:
	if _settings == null or persist_id.is_empty():
		return default_val
	return _settings.get_sim_value(persist_id, key, default_val)


## Stored value the widget under [param section]/[param label] would restore to,
## or [param default] when nothing was persisted. Owners of expensive launch
## state (a rebuild-heavy setter behind a persisted slider) read this before
## building, so the deferred restore finds the widget already at its value and
## its change signal never fires.
func stored_value(section: String, label: String, default: Variant) -> Variant:
	return _persisted("%s/%s" % [section, label], default)


## Persists [param value] under [param section]/[param label] with no widget behind it,
## for scene-owned state the user should still find again on the next launch.
func store_value(section: String, label: String, value: Variant) -> void:
	_persist("%s/%s" % [section, label], value)


## Drops the persisted value of the widget [param node]: the next launch starts
## it from what the scene sets.
func forget_value(node: Control) -> void:
	if _settings == null or persist_id.is_empty():
		return
	for key in _entries:
		if _entries[key].node == node:
			_settings.erase_sim_value(persist_id, key)


## Push a value into a widget, re-emitting so the callback runs (mirrors the kinds).
func _apply_value(entry: Dictionary, value: Variant) -> void:
	var node: Control = entry.node
	match entry.kind:
		"slider":
			node.value = float(value)  # emits value_changed -> callback + label
		"toggle":
			node.button_pressed = bool(value)  # emits toggled -> callback
		"option":
			var index := int(value)
			if index >= 0 and index < node.item_count and index != node.selected:
				node.select(index)
				entry.cb.call(index)
		"color":
			var color: Color = value
			if color != node.color:
				node.color = color
				entry.cb.call(color)


func _register(label_text: String, node: Control, cb: Callable, kind: String,
		default_val: Variant, persist: bool = true) -> String:
	var base := "%s/%s" % [_section, label_text]
	var key := base
	var suffix := 2
	while _entries.has(key):
		key = "%s#%d" % [base, suffix]
		suffix += 1
	# Non-persisting widgets are excluded from the store entirely: their value
	# is owned by the scene (a preset, a simulation state), not the user, so a
	# stale saved value must never override it on load.
	if persist:
		_entries[key] = {node = node, cb = cb, kind = kind, default = default_val}
		if _restored:
			_restore_one(key)
	return key


func _process(delta: float) -> void:
	var fps_text := "%d" % Engine.get_frames_per_second()
	if _fps_label.text != fps_text:
		_fps_label.text = fps_text
	_vram_check_s -= delta
	if _vram_check_s <= 0.0:
		_vram_check_s = VRAM_CHECK_PERIOD_S
		_update_vram_warning()
	# The action lane only needs to react to viewport resizes and visibility
	# flips; checking a few times per second is plenty and keeps _process cheap.
	_layout_check_frame += 1
	if _layout_check_frame % 4 != 0:
		return
	var vp_size := get_viewport_rect().size
	var layout_key := "%d:%d:%s" % [int(vp_size.x), int(vp_size.y), _visible_action_signature()]
	if layout_key != _action_layout_key:
		_action_layout_key = layout_key
		_update_action_shortcuts()
		_layout_action_lane.call_deferred()


## Under the FPS counter: shown while the running demo's tier needs more VRAM than
## this process may use, or while the card is nearly full.
func _build_vram_label() -> void:
	_vram_label = Label.new()
	_vram_label.position = _fps_label.position + Vector2(0.0, 34.0)
	_vram_label.mouse_filter = Control.MOUSE_FILTER_IGNORE
	_vram_label.add_theme_font_size_override("font_size", 16)
	_vram_label.add_theme_color_override("font_color", Color(1.0, 0.62, 0.2))
	_vram_label.add_theme_color_override("font_outline_color", Color.BLACK)
	_vram_label.add_theme_constant_override("outline_size", 4)
	_vram_label.visible = false
	add_child(_vram_label)


func _update_vram_warning() -> void:
	var manager := get_node_or_null("/root/GameManager")
	if manager == null or str(manager.current_demo).is_empty():
		return
	var demo_key := str(manager.current_demo)
	var text := VramBudget.query().warning_for(demo_key, manager.demo_quality_tier(demo_key),
		get_window().size)
	_vram_label.text = text
	_vram_label.visible = not text.is_empty()


func _is_touch_ui() -> bool:
	return OS.has_feature("mobile") or OS.get_environment("FORCE_TOUCH_UI") == "1"


func _is_pc() -> bool:
	return OS.has_feature("pc") and not _is_touch_ui()


func _visible_action_signature() -> String:
	var signature := ""
	for button in _actions:
		signature += "1" if button.visible else "0"
	return signature


func _update_action_shortcuts() -> void:
	var visible_index := 0
	for button in _actions:
		var label: Label = _action_shortcuts.get(button)
		if button.visible:
			if label != null:
				label.visible = visible_index < 9
				label.text = str(visible_index + 1) if visible_index < 9 else ""
			visible_index += 1
		elif label != null:
			label.visible = false


func _input(event: InputEvent) -> void:
	if event.is_action_pressed("ui_cancel"):
		toggle_panel()
		get_viewport().set_input_as_handled()
		return
	if not _dragging_panel:
		return
	if event is InputEventMouseMotion:
		_panel_moved = true
		_panel.position = get_global_transform_with_canvas().affine_inverse() \
			* event.position - _drag_offset
		_clamp_panel_position()
		get_viewport().set_input_as_handled()
	elif event is InputEventMouseButton and event.button_index == MOUSE_BUTTON_LEFT:
		_dragging_panel = event.pressed
		get_viewport().set_input_as_handled()


func _unhandled_input(event: InputEvent) -> void:
	if not _is_pc() or not (event is InputEventKey):
		return
	var key_event := event as InputEventKey
	if not key_event.pressed or key_event.echo or key_event.alt_pressed \
			or key_event.ctrl_pressed or key_event.meta_pressed or key_event.shift_pressed:
		return
	var action_index := _action_index_from_key(key_event)
	if action_index < 0:
		return
	var visible_index := 0
	for button in _actions:
		if not button.visible:
			continue
		if visible_index == action_index:
			if not button.disabled:
				if button.toggle_mode:
					button.button_pressed = not button.button_pressed
				button.pressed.emit()
			get_viewport().set_input_as_handled()
			return
		visible_index += 1


func _action_index_from_key(event: InputEventKey) -> int:
	if event.physical_keycode >= KEY_1 and event.physical_keycode <= KEY_9:
		return event.physical_keycode - KEY_1
	if event.keycode >= KEY_1 and event.keycode <= KEY_9:
		return event.keycode - KEY_1
	if event.unicode > 0:
		return AZERTY_ACTION_KEYS.find(String.chr(event.unicode))
	return -1


func _on_gear_pressed() -> void:
	toggle_panel()


func _on_close_pressed() -> void:
	if _panel.visible:
		toggle_panel()


## Show/hide the options panel (also driven by the gear button). Emits panel_toggled.
func toggle_panel() -> void:
	_dragging_panel = false
	_panel.visible = not _panel.visible
	if _panel.visible:
		move_to_front()
		add_to_group("open_sim_menu")
		_clamp_panel_position()
		_mouse_controller = get_tree().get_first_node_in_group("captured_mouse")
		if _mouse_controller != null:
			_mouse_controller.release_mouse()
	else:
		remove_from_group("open_sim_menu")
		if is_instance_valid(_mouse_controller):
			_mouse_controller.capture_mouse()
		_mouse_controller = null
	panel_toggled.emit(_panel.visible)


func is_panel_open() -> bool:
	return _panel.visible


func _on_back_pressed() -> void:
	if not back_scene.is_empty():
		get_tree().change_scene_to_file(back_scene)
		return
	var manager := get_node_or_null("/root/GameManager")
	if manager == null:
		push_error("SimMenu: nowhere to go back to (set back_scene, or add the GameManager autoload)")
		return
	manager.go_to_menu()


# --- Factory reset -------------------------------------------------------------

func _on_reset_pressed() -> void:
	if _reset_dialog == null:
		_reset_dialog = ConfirmationDialog.new()
		_reset_dialog.title = "Reset settings"
		_reset_dialog.dialog_text = "Reset all settings to factory defaults?"
		_reset_dialog.confirmed.connect(_do_reset)
		add_child(_reset_dialog)
	_reset_dialog.popup_centered()


func _do_reset() -> void:
	for key in _entries:
		var entry: Dictionary = _entries[key]
		_apply_value(entry, entry.default)
	settings_reset.emit()
	# Wipe persisted values last, after the per-widget writes triggered above.
	if _settings != null and not persist_id.is_empty():
		_settings.clear_sim(persist_id)


# --- Sections & layout ---------------------------------------------------------

## Global FPS cap shown on every demo panel, above the demo sections. The value lives
## in GameManager.settings (app-wide, auto-persisted), not the per-demo widget store,
## so it is shared across demos and survives a per-demo factory reset.
func _add_fps_limit() -> void:
	var manager := get_node_or_null("/root/GameManager")
	var default_val := 60.0
	if manager != null:
		default_val = float(manager.get_setting("fps_limit", 60))
	var on_changed := func(value: float) -> void:
		if manager != null:
			manager.set_setting("fps_limit", int(round(value)))
	add_slider("FPS limit", 30.0, 120.0, default_val, on_changed, false, 1.0)


## Collapsible category. Widgets added after this land in the section body until the
## next add_section(). Open/closed state is remembered per demo (default collapsed).
func add_section(text: String) -> Button:
	_section = text
	_current = null
	var open_key := "__open/" + text
	var open := bool(_persisted(open_key, false))

	var header := Button.new()
	header.toggle_mode = true
	header.button_pressed = open
	header.text = ("▾ " if open else "▸ ") + text
	header.alignment = HORIZONTAL_ALIGNMENT_LEFT
	header.custom_minimum_size.y = 40
	header.add_theme_font_size_override("font_size", 17)
	header.add_theme_stylebox_override("normal", _sb_section)
	header.add_theme_stylebox_override("hover", _sb_section_hover)
	header.add_theme_stylebox_override("pressed", _sb_section_open)
	header.add_theme_stylebox_override("hover_pressed", _sb_section_open)
	header.add_theme_stylebox_override("focus", _sb_empty)
	_content.add_child(header)

	var body := VBoxContainer.new()
	body.add_theme_constant_override("separation", 6)
	body.visible = open
	_content.add_child(body)
	_section_body = body

	header.toggled.connect(func(on: bool) -> void:
		body.visible = on
		header.text = ("▾ " if on else "▸ ") + text
		_persist(open_key, on)
	)
	return header


func add_separator() -> void:
	var sep := HSeparator.new()
	sep.add_theme_constant_override("separation", 10)
	_host().add_child(sep)


func add_label(text: String) -> Label:
	var label := Label.new()
	label.text = text
	_host().add_child(label)
	return label


## [param apply_on_release]: while the grabber is dragged, only the value label
## follows; [param cb] runs once on release (and immediately for clicks, keys and
## restores). For callbacks that rebuild something heavy — resizing render
## targets, regenerating a field, a synchronous GPU readback — which would
## otherwise run on every one of the ~100 ticks of a drag.
func add_slider(label_text: String, min_val: float, max_val: float, default_val: float,
		cb: Callable, persist: bool = true, step_val: float = 0.0,
		apply_on_release: bool = false) -> HSlider:
	var hbox := HBoxContainer.new()
	hbox.add_theme_constant_override("separation", 8)
	hbox.custom_minimum_size.y = 30
	_host().add_child(hbox)

	var label := Label.new()
	label.text = label_text
	label.custom_minimum_size.x = 96
	hbox.add_child(label)

	var slider := HSlider.new()
	slider.min_value = min_val
	slider.max_value = max_val
	slider.step = step_val if step_val > 0.0 else (max_val - min_val) / 100.0
	slider.value = default_val
	slider.scrollable = false
	slider.custom_minimum_size = Vector2(60, 18)
	slider.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	slider.size_flags_vertical = Control.SIZE_SHRINK_CENTER
	slider.add_theme_stylebox_override("slider", _sb_track)
	slider.add_theme_stylebox_override("grabber_area", _sb_fill)
	slider.add_theme_stylebox_override("grabber_area_highlight", _sb_fill)
	hbox.add_child(slider)

	var value_label := Label.new()
	value_label.text = _slider_value_text(slider.value, slider.step)
	value_label.custom_minimum_size.x = 52
	value_label.horizontal_alignment = HORIZONTAL_ALIGNMENT_RIGHT
	hbox.add_child(value_label)

	if apply_on_release:
		# Slider has no is-dragging getter; drag_started/ended bracket the drag.
		slider.drag_started.connect(func() -> void: slider.set_meta(&"_sim_dragging", true))
		slider.drag_ended.connect(func(changed: bool) -> void:
			slider.remove_meta(&"_sim_dragging")
			if changed:
				cb.call(slider.value)
		)
	slider.value_changed.connect(func(value: float) -> void:
		if not (apply_on_release and slider.has_meta(&"_sim_dragging")):
			cb.call(value)
		value_label.text = _slider_value_text(value, slider.step)
	)
	var key := _register(label_text, slider, cb, "slider", default_val, persist)
	if persist:
		slider.value_changed.connect(func(value: float) -> void:
			_persist(key, value)
		)
	return slider


func set_slider_value(slider: HSlider, value: float) -> void:
	slider.set_value_no_signal(value)
	var value_label := slider.get_parent().get_child(2) as Label
	value_label.text = _slider_value_text(slider.value, slider.step)


func _slider_value_text(value: float, step_val: float) -> String:
	if step_val >= 1.0:
		return "%d" % int(round(value))
	return "%.3f" % value if step_val < 0.01 else "%.2f" % value


func add_toggle(label_text: String, default_val: bool, cb: Callable, persist: bool = true) -> CheckButton:
	var toggle := CheckButton.new()
	toggle.text = label_text
	toggle.button_pressed = default_val
	# Flat row: keep the on/off switch graphic, drop the chunky button box.
	for s in ["normal", "hover", "pressed", "hover_pressed", "focus"]:
		toggle.add_theme_stylebox_override(s, _sb_empty)
	toggle.toggled.connect(cb)
	_host().add_child(toggle)
	var key := _register(label_text, toggle, cb, "toggle", default_val, persist)
	if persist:
		toggle.toggled.connect(func(on: bool) -> void:
			_persist(key, on)
		)
	return toggle


## Debug/visualisation toggle placed in the always-visible icon strip under the gear,
## outside the options panel (for on-device debugging). `icon` is a short glyph.
func add_debug_toggle(icon: String, tooltip: String, default_val: bool, cb: Callable,
		persist: bool = true) -> Button:
	var button := Button.new()
	button.toggle_mode = true
	button.text = icon
	button.tooltip_text = tooltip
	button.button_pressed = default_val
	button.custom_minimum_size = Vector2(56, 56)
	button.add_theme_font_size_override("font_size", 24)
	button.toggled.connect(cb)
	_debug_strip.add_child(button)

	var prev_section := _section
	_section = "Debug"
	var key := _register(tooltip, button, cb, "toggle", default_val, persist)
	_section = prev_section
	if persist:
		button.toggled.connect(func(on: bool) -> void:
			_persist(key, on)
		)
	_layout_action_lane.call_deferred()
	return button


## Icon + caption pill for the action strip. The caption is a child label rather than
## a second text line because Button renders its own text on one line.
func _make_action_button(icon: String, label_text: String) -> Button:
	var button := Button.new()
	button.custom_minimum_size = ACTION_BUTTON_SIZE
	button.tooltip_text = label_text
	button.clip_contents = true

	var box := Control.new()
	box.set_anchors_preset(Control.PRESET_FULL_RECT)
	box.mouse_filter = Control.MOUSE_FILTER_IGNORE
	button.add_child(box)

	var glyph := Label.new()
	glyph.name = "ActionIcon"
	glyph.text = icon
	glyph.set_anchors_preset(Control.PRESET_TOP_WIDE)
	glyph.offset_top = 0.0
	glyph.offset_bottom = 25.0
	glyph.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	glyph.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	glyph.add_theme_font_size_override("font_size", 18)
	box.add_child(glyph)

	var caption := Label.new()
	caption.name = "ActionCaption"
	caption.text = label_text
	caption.set_anchors_preset(Control.PRESET_TOP_WIDE)
	caption.offset_top = 26.0
	caption.offset_bottom = 54.0
	caption.autowrap_mode = TextServer.AUTOWRAP_WORD_SMART
	caption.horizontal_alignment = HORIZONTAL_ALIGNMENT_CENTER
	caption.vertical_alignment = VERTICAL_ALIGNMENT_CENTER
	caption.add_theme_font_size_override("font_size", 10)
	box.add_child(caption)

	if _is_pc():
		var shortcut := Label.new()
		shortcut.mouse_filter = Control.MOUSE_FILTER_IGNORE
		shortcut.position = Vector2(5.0, 2.0)
		shortcut.size = Vector2(16.0, 14.0)
		shortcut.add_theme_font_size_override("font_size", 10)
		shortcut.add_theme_color_override("font_color", Color(0.75, 0.8, 0.9, 0.9))
		button.add_child(shortcut)
		_action_shortcuts[button] = shortcut

	_action_bar.add_child(button)
	_actions.append(button)
	_layout_action_lane.call_deferred()
	return button


## One-shot demo action, shown in the always-visible bottom-right strip so it stays
## usable while the options panel is open. Never persisted.
func add_action(icon: String, label_text: String, cb: Callable) -> Button:
	var button := _make_action_button(icon, label_text)
	button.pressed.connect(cb)
	return button


func set_action_label(button: Button, label_text: String) -> void:
	var caption := button.find_child("ActionCaption", true, false) as Label
	if caption == null:
		return
	caption.text = label_text
	button.tooltip_text = label_text


func set_action_icon(button: Button, icon: String) -> void:
	var glyph := button.find_child("ActionIcon", true, false) as Label
	if glyph != null:
		glyph.text = icon


## Sticky action (ignite, wind, water jet). Like add_action it lives outside the panel
## and is never persisted: it starts at default_val on every launch.
func add_action_toggle(icon: String, label_text: String, default_val: bool, cb: Callable) -> Button:
	var button := _make_action_button(icon, label_text)
	button.toggle_mode = true
	button.button_pressed = default_val
	button.toggled.connect(cb)
	return button


func add_button(label_text: String, cb: Callable) -> Button:
	var button := Button.new()
	button.text = label_text
	button.custom_minimum_size.y = 40
	button.pressed.connect(cb)
	_host().add_child(button)
	return button


func add_color_picker(label_text: String, default_val: Color, cb: Callable,
		persist: bool = true) -> ColorPickerButton:
	var hbox := HBoxContainer.new()
	hbox.add_theme_constant_override("separation", 8)
	hbox.custom_minimum_size.y = 40
	_host().add_child(hbox)

	var label := Label.new()
	label.text = label_text
	label.custom_minimum_size.x = 100
	hbox.add_child(label)

	var picker := ColorPickerButton.new()
	picker.color = default_val
	picker.custom_minimum_size = Vector2(60, 32)
	picker.edit_alpha = false
	hbox.add_child(picker)

	picker.color_changed.connect(cb)
	var key := _register(label_text, picker, cb, "color", default_val, persist)
	if persist:
		picker.color_changed.connect(func(color: Color) -> void:
			_persist(key, color)
		)
	return picker


func add_progress_bar(label_text: String, max_val: float) -> ProgressBar:
	var label := Label.new()
	label.text = label_text
	_host().add_child(label)

	var bar := ProgressBar.new()
	bar.max_value = max_val
	bar.value = 0.0
	_host().add_child(bar)
	return bar


## Begin a hideable group. Widgets added after this land inside the returned
## VBoxContainer until end_group(). Toggle the container's .visible to show/hide a
## whole param group (used for per-fractal / per-solver parameter scoping).
func add_group(parent_override: Control = null) -> VBoxContainer:
	var group := VBoxContainer.new()
	group.add_theme_constant_override("separation", 6)
	if parent_override == null:
		_host().add_child(group)
	else:
		parent_override.add_child(group)
	_current = group
	return group


func end_group() -> void:
	_current = null


func add_option_button(label_text: String, items: Array, default_idx: int, cb: Callable,
		persist: bool = true) -> OptionButton:
	var hbox := HBoxContainer.new()
	hbox.add_theme_constant_override("separation", 8)
	hbox.custom_minimum_size.y = 40
	_host().add_child(hbox)

	var label := Label.new()
	label.text = label_text
	label.custom_minimum_size.x = 100
	hbox.add_child(label)

	var option := OptionButton.new()
	option.size_flags_horizontal = Control.SIZE_EXPAND_FILL
	for i in items.size():
		option.add_item(str(items[i]), i)
	if default_idx >= 0 and default_idx < items.size():
		option.select(default_idx)
	option.item_selected.connect(cb)
	hbox.add_child(option)
	var key := _register(label_text, option, cb, "option", default_idx, persist)
	if persist:
		option.item_selected.connect(func(index: int) -> void:
			_persist(key, index)
		)
	return option
