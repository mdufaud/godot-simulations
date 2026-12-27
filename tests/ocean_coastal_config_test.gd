extends "res://tests/test_case.gd"

const Config := preload("res://scripts/ocean/ocean_coastal_config.gd")


func _initialize() -> void:
	var config := _valid_config()
	_check(config.validate().is_empty(), "default populated coastal config is invalid")
	config.domain_m = NAN
	_check(not config.validate().is_empty(), "NaN domain was accepted")
	config = _valid_config()
	config.gravity_m_s2 = INF
	_check(not config.validate().is_empty(), "infinite gravity was accepted")
	config = _valid_config()
	config.offshore_depth_m = -1.0
	_check(not config.validate().is_empty(), "negative offshore depth was accepted")
	config = _valid_config()
	config.bathymetry_elevation_m[3] = NAN
	_check(not config.validate().is_empty(), "non-finite bathymetry was accepted")
	config = _valid_config()
	config.bathymetry_elevation_m.resize(5)
	_check(not config.validate().is_empty(), "mismatched bathymetry was accepted")
	config = _valid_config()
	config.grid_sizes_cells = [192, 256, 384, 768]
	_check(not config.validate().is_empty(), "resolution beyond the kernel capacity was accepted")
	config = _valid_config()
	config.drag_coefficient = -0.1
	_check(not config.validate().is_empty(), "negative drag was accepted")
	config = _valid_config()
	config.sponge_width_m = config.domain_m
	_check(not config.validate().is_empty(), "sponge larger than the active domain was accepted")
	config = _valid_config()
	config.max_backlog_s = config.macro_step_s * 0.5
	_check(not config.validate().is_empty(), "a backlog shorter than a macro step was accepted")
	config = _valid_config()
	_check(config.resolution_cells(1) == 384, "simulated coast changed its resolution")
	_finish("ocean_coastal_config")


func _valid_config() -> Config:
	var config := Config.new()
	config.selected_resolution_cells = 192
	config.bathymetry_elevation_m.resize(192 * 192)
	config.bathymetry_elevation_m.fill(-16.0)
	return config
