class_name Fractal3DPresets extends RefCounted
## Curated presets of the 3D fractal demo, in menu order.

const ALL: Array[Fractal3DPreset] = [
	preload("res://resources/fractal_3d/presets/apollonian_gasket.tres"),
	preload("res://resources/fractal_3d/presets/apollonian_bubbles.tres"),
	preload("res://resources/fractal_3d/presets/apollonian_dense.tres"),
	preload("res://resources/fractal_3d/presets/apollonian_coral.tres"),
	preload("res://resources/fractal_3d/presets/menger_tunnels.tres"),
	preload("res://resources/fractal_3d/presets/menger_deep.tres"),
	preload("res://resources/fractal_3d/presets/kleinian_labyrinth.tres"),
	preload("res://resources/fractal_3d/presets/kleinian_seahorse.tres"),
	preload("res://resources/fractal_3d/presets/kleinian_organic.tres"),
	preload("res://resources/fractal_3d/presets/mandelbox_classic.tres"),
	preload("res://resources/fractal_3d/presets/mandelbox_box_city.tres"),
	preload("res://resources/fractal_3d/presets/mandelbox_folded.tres"),
	preload("res://resources/fractal_3d/presets/amazing_flyover.tres"),
	preload("res://resources/fractal_3d/presets/amazing_craters.tres"),
	preload("res://resources/fractal_3d/presets/amazing_dunes.tres"),
]


static func of_type(fractal_type: int) -> Array[Fractal3DPreset]:
	return ALL.filter(func(preset: Fractal3DPreset) -> bool: return preset.fractal_type == fractal_type)
