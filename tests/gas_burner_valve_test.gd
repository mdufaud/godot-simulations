extends SceneTree

var _failed := 0


func _check(ok: bool, what: String) -> void:
	if not ok:
		_failed += 1
		print("FAIL: %s" % what)


func _run_for(valve: GasBurnerValve, sensor_k: float, seconds: float, dt := 0.05) -> void:
	for i in int(round(seconds / dt)):
		valve.update(sensor_k, dt)


func _initialize() -> void:
	var valve := GasBurnerValve.new()
	_check(valve.validate() == "", "defaults validate")
	_check(not valve.is_open(), "starts closed")

	valve.relight()
	_check(valve.state == GasBurnerValve.State.IGNITING and valve.is_open(), "relight opens in grace")
	_run_for(valve, 2000.0, 0.1)
	_check(valve.state == GasBurnerValve.State.OPEN, "proved flame -> open")

	_run_for(valve, 300.0, valve.dropout_s * 0.5)
	_check(valve.state == GasBurnerValve.State.DROPPING and valve.is_open(), "cold sensor -> dropping, gas still on")
	_run_for(valve, 300.0, valve.dropout_s * 0.6)
	_check(valve.state == GasBurnerValve.State.CLOSED and not valve.is_open(), "closed after dropout_s")
	_run_for(valve, 2000.0, 5.0)
	_check(valve.state == GasBurnerValve.State.CLOSED, "hot sensor alone does not reopen")

	valve.relight()
	_run_for(valve, 300.0, valve.ignition_grace_s * 0.5)
	_check(valve.state == GasBurnerValve.State.IGNITING, "grace holds with cold sensor")
	_run_for(valve, 300.0, valve.ignition_grace_s * 0.6)
	_check(valve.state == GasBurnerValve.State.CLOSED, "failed ignition closes after grace")

	valve.relight()
	_run_for(valve, 300.0, valve.ignition_grace_s * 0.5)
	_run_for(valve, 2000.0, 0.1)
	_check(valve.state == GasBurnerValve.State.OPEN, "flame proved inside grace")
	_run_for(valve, 300.0, 0.1)
	_check(valve.state == GasBurnerValve.State.DROPPING, "dropout starts")
	_run_for(valve, 2000.0, 0.1)
	_check(valve.state == GasBurnerValve.State.OPEN, "flame back above threshold+hysteresis -> open")

	var flap := GasBurnerValve.new()
	flap.relight()
	_run_for(flap, 2000.0, 0.1)
	var inside_band := flap.sensor_threshold_k + flap.sensor_hysteresis_k * 0.5
	flap.update(flap.sensor_threshold_k - 1.0, 0.05)
	_check(flap.state == GasBurnerValve.State.DROPPING, "dip below threshold drops")
	var reopened := false
	for i in 100:
		flap.update(inside_band, 0.001)
		reopened = reopened or flap.state == GasBurnerValve.State.OPEN
	_check(not reopened, "reading inside the hysteresis band does not reopen")
	_run_for(flap, inside_band, flap.dropout_s)
	_check(flap.state == GasBurnerValve.State.CLOSED, "band reading does not rescue a dropping flame")

	var bad := GasBurnerValve.new()
	bad.dropout_s = -1.0
	_check(bad.validate() != "", "negative dropout rejected")
	bad = GasBurnerValve.new()
	bad.ignition_grace_s = 0.0
	_check(bad.validate() != "", "zero grace rejected")
	bad = GasBurnerValve.new()
	bad.sensor_threshold_k = 0.0
	_check(bad.validate() != "", "zero threshold rejected")

	if _failed == 0:
		print("TEST PASS gas_burner_valve")
	quit(_failed)
