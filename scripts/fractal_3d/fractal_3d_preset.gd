class_name Fractal3DPreset extends Resource
## A 3D fractal scene: the estimator, its parameters, the march limits and the
## camera pose that frames it.
##
## Presets live in [code]resources/fractal_3d/presets/[/code].

## Values match fractal_type in the shader and in FractalDE.
enum Type { APOLLONIAN, MENGER, KLEINIAN, MANDELBOX, AMAZING_SURFACE }

## Iterations the shader may add past [member iterations] where their features
## are larger than a pixel (its per-fractal loop bounds cap the total).
const DETAIL_ITERATIONS := 64

@export var display_name := ""
@export var fractal_type: Type = Type.APOLLONIAN
@export_range(2, 40, 1) var iterations := 12
@export_range(30, 1200, 1) var max_steps := 480
@export_range(5.0, 200.0, 0.1) var max_distance_m := 60.0
@export_range(0, 4, 1) var palette := 0

@export_group("Apollonian")
@export_range(1.0, 2.5, 0.001) var apollonian_scale := 1.3

@export_group("Kleinian")
@export_range(1.8, 1.96, 0.00000000000001) var klein_r := 1.95859103011179
@export_range(-0.2, 0.2, 0.00000000000001) var klein_i := 0.0112785606117658
@export_range(0.3, 2.0, 0.0001) var klein_box_x := 1.0
@export_range(0.3, 2.0, 0.0001) var klein_box_z := 1.0

@export_group("Mandelbox and Amazing Surface")
@export_range(-3.0, 3.0, 0.001) var mbox_scale := -1.5
@export_range(0.2, 2.0, 0.001) var mbox_fold_limit := 1.0
@export_range(0.1, 0.95, 0.001) var mbox_min_radius := 0.5
@export_range(1.0, 2.0, 0.001) var mbox_fixed_radius := 1.0
## Rotation of each Amazing Surface step.
@export var mbox_rotation_deg := Vector3.ZERO

@export_group("Camera")
@export var camera_position_m := Vector3.ZERO
@export_range(-180.0, 180.0, 0.5) var camera_yaw_deg := 0.0
@export_range(-89.0, 89.0, 0.5) var camera_pitch_deg := 0.0


func validate() -> String:
	if display_name == "":
		return "display_name is missing"
	if iterations < 2 or max_steps < 30 or max_distance_m <= 0.0:
		return "iterations, max_steps and max_distance_m must be positive"
	if fractal_type >= Type.MANDELBOX and mbox_min_radius >= mbox_fixed_radius:
		return "mbox_min_radius must stay under mbox_fixed_radius"
	return ""


## The preset as the parameters of FractalDE, FractalReference and the shader,
## keyed by uniform name.
func params() -> Dictionary:
	return {
		"fractal_type": int(fractal_type),
		"iterations": iterations,
		"max_steps": max_steps,
		"max_dist": max_distance_m,
		"palette": palette,
		"apollonian_scale": apollonian_scale,
		"klein_r": klein_r,
		"klein_i": klein_i,
		"klein_box_x": klein_box_x,
		"klein_box_z": klein_box_z,
		"mbox_scale": mbox_scale,
		"mbox_min_scale": FractalDE.MBOX_MIN_SCALE,
		"mbox_fold_limit": mbox_fold_limit,
		"mbox_min_radius": mbox_min_radius,
		"mbox_fixed_radius": mbox_fixed_radius,
		"mbox_rot_x_deg": mbox_rotation_deg.x,
		"mbox_rot_y_deg": mbox_rotation_deg.y,
		"mbox_rot_z_deg": mbox_rotation_deg.z,
		"mbox_rotation": FractalDE.amazing_rotation(mbox_rotation_deg.x, mbox_rotation_deg.y,
			mbox_rotation_deg.z),
		"detail_iterations": DETAIL_ITERATIONS,
	}
