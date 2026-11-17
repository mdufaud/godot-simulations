class_name GasBurnerValve
extends RefCounted
## Flame-failure device of a gas burner (thermocouple supervision): the valve
## stays open while the flame sensor proves a flame, closes once the sensor has
## read cold for dropout_s, and stays closed until relight() is called.
## Pure CPU: the host feeds the flame-sensor temperature and the simulated dt.
##
##   var valve := GasBurnerValve.new()
##   valve.relight()
##   valve.update(sensor_temperature_k, dt_s)   # every simulated step
##   if valve.is_open(): inject_fuel()

enum State { CLOSED, IGNITING, OPEN, DROPPING }

var sensor_threshold_k := 1600.0
var sensor_hysteresis_k := 200.0
var dropout_s := 2.0
var ignition_grace_s := 4.0

var state := State.CLOSED
var _timer_s := 0.0


func validate() -> String:
	if sensor_threshold_k <= 0.0:
		return "sensor_threshold_k must be positive"
	if sensor_hysteresis_k < 0.0:
		return "sensor_hysteresis_k must not be negative"
	if dropout_s < 0.0:
		return "dropout_s must not be negative"
	if ignition_grace_s <= 0.0:
		return "ignition_grace_s must be positive"
	return ""


func is_open() -> bool:
	return state != State.CLOSED


func relight() -> void:
	state = State.IGNITING
	_timer_s = 0.0


func close() -> void:
	state = State.CLOSED
	_timer_s = 0.0


func update(sensor_k: float, dt_s: float) -> void:
	match state:
		State.IGNITING:
			if sensor_k >= sensor_threshold_k:
				state = State.OPEN
			else:
				_timer_s += dt_s
				if _timer_s >= ignition_grace_s:
					close()
		State.OPEN:
			if sensor_k < sensor_threshold_k:
				state = State.DROPPING
				_timer_s = 0.0
				_advance_dropout(dt_s)
		State.DROPPING:
			if sensor_k >= sensor_threshold_k + sensor_hysteresis_k:
				state = State.OPEN
			else:
				_advance_dropout(dt_s)


func state_name() -> String:
	return ["closed", "igniting", "open", "dropping"][state]


func _advance_dropout(dt_s: float) -> void:
	_timer_s += dt_s
	if _timer_s >= dropout_s:
		close()
