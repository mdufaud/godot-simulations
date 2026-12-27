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
	config.boundary_depth_m = -1.0
	_check(not config.validate().is_empty(), "negative boundary depth was accepted")
	config = _valid_config()
	config.bathymetry_elevation_m[3] = NAN
	_check(not config.validate().is_empty(), "non-finite bathymetry was accepted")
	config = _valid_config()
	config.bathymetry_elevation_m.resize(5)
	_check(not config.validate().is_empty(), "mismatched bathymetry was accepted")
	config = _valid_config()
	config.max_supported_grid = 768
	config.grid_sizes_cells = [128, 256, 384, 768]
	_check(not config.validate().is_empty(), "resolution beyond the kernel capacity was accepted")
	config = _valid_config()
	config.break_froude_end = config.break_froude_start
	_check(not config.validate().is_empty(), "unordered breaking thresholds were accepted")
	config = _valid_config()
	config.dispersive_tolerance = 0.0
	_check(not config.validate().is_empty(), "zero solve tolerance was accepted")
	config = _valid_config()
	config.sponge_width_m = config.domain_m
	_check(not config.validate().is_empty(), "sponge larger than the active domain was accepted")
	config = _valid_config()
	config.max_backlog_s = config.macro_step_s * 0.5
	_check(not config.validate().is_empty(), "a backlog shorter than a macro step was accepted")
	config = _valid_config()
	_check(config.resolution_cells(1) == 256, "physical coast changed its resolution")
	_finish("ocean_coastal_config")


func _valid_config() -> Config:
	var config := Config.new()
	config.selected_resolution_cells = 128
	config.bathymetry_elevation_m.resize(128 * 128)
	config.bathymetry_elevation_m.fill(-16.0)
	return config
