class_name OceanLoadCover
extends CanvasLayer
## Holds the last image on screen while a coast runs through its first seconds, then fades to the live one.

const FADE_S := 0.35

var _picture := TextureRect.new()
var _held := false


func _init() -> void:
	layer = -1
	visible = false
	set_process(false)
	_picture.set_anchors_preset(Control.PRESET_FULL_RECT)
	_picture.expand_mode = TextureRect.EXPAND_IGNORE_SIZE
	_picture.mouse_filter = Control.MOUSE_FILTER_IGNORE
	add_child(_picture)


func hold() -> void:
	_held = true
	set_process(true)
	_picture.modulate.a = 1.0
	if visible:
		return
	var image := get_viewport().get_texture().get_image()
	if image == null:
		return
	_picture.texture = ImageTexture.create_from_image(image)
	visible = true


func release() -> void:
	_held = false


func holding() -> bool:
	return visible or _held


func _process(delta: float) -> void:
	if _held:
		return
	_picture.modulate.a -= delta / FADE_S
	if _picture.modulate.a <= 0.0 or not visible:
		visible = false
		_picture.texture = null
		set_process(false)
