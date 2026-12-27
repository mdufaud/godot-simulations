shader_type spatial;
#include "res://shaders/ocean/ocean_solid_fill.gdshaderinc"
#define OCEAN_LIGHT_FIELD
#include "res://shaders/ocean/ocean_sky_radiance.gdshaderinc"
render_mode diffuse_burley, specular_schlick_ggx;

uniform sampler2D albedo_map : source_color, hint_default_white, filter_linear_mipmap, repeat_enable;
uniform sampler2D normal_map : hint_normal, filter_linear_mipmap, repeat_enable;
uniform sampler2D roughness_map : hint_roughness_g, filter_linear_mipmap, repeat_enable;
uniform vec3 sky_zenith : source_color = vec3(0.055, 0.18, 0.43);
uniform vec3 sky_horizon : source_color = vec3(0.95, 0.43, 0.18);
uniform float sky_energy = 1.35;

varying vec2 rock_world_xz;

void vertex() {
	rock_world_xz = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xz;
}

void fragment() {
	ALBEDO = texture(albedo_map, UV).rgb * mix(0.6, 1.0, ocean_cloud_shadow(rock_world_xz));
	NORMAL_MAP = texture(normal_map, UV).rgb;
	ROUGHNESS = texture(roughness_map, UV).g;
	IRRADIANCE = ocean_solid_fill(sky_zenith, sky_horizon, sky_energy);
}
