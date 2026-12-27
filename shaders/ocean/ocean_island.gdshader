shader_type spatial;
#include "res://shaders/ocean/ocean_deformation.gdshaderinc"
#define OCEAN_LIGHT_FIELD
#define OCEAN_CAUSTICS
#include "res://shaders/ocean/ocean_sky_radiance.gdshaderinc"
#include "res://shaders/ocean/ocean_solid_fill.gdshaderinc"
#include "res://shaders/ocean/ocean_bed_light.gdshaderinc"
render_mode diffuse_burley, specular_schlick_ggx;

uniform sampler2D sand_albedo : source_color, hint_default_white, filter_linear_mipmap, repeat_enable;
uniform sampler2D rock_albedo : source_color, hint_default_white, filter_linear_mipmap, repeat_enable;
uniform vec3 sand_color : source_color = vec3(0.86, 0.76, 0.57);
uniform vec3 sky_zenith : source_color = vec3(0.055, 0.18, 0.43);
uniform vec3 sky_horizon : source_color = vec3(0.95, 0.43, 0.18);
uniform sampler2D cloud_reflection : hint_default_black, filter_linear, repeat_disable;
uniform bool cloud_reflection_enabled = true;
uniform float sky_energy = 1.35;
#include "res://shaders/ocean/ocean_water.gdshaderinc"
uniform sampler2D water_state : hint_default_black, filter_linear, repeat_disable;
uniform sampler2D water_shape : hint_default_black, filter_linear, repeat_disable;
uniform sampler2D water_cover : hint_default_black, filter_linear, repeat_disable;
uniform sampler2D water_far_bed : hint_default_black, filter_linear, repeat_disable;
uniform vec4 water_window = vec4(0.0, 0.0, 256.0, 1.0);
uniform float water_far_domain_m = 0.0;

varying vec3 world_position;
varying vec3 world_normal;
varying float sand_coverage;
varying float bed_scatter;

float hash(vec2 point) {
	return fract(sin(dot(point, vec2(127.1, 311.7))) * 43758.5453);
}

float noise(vec2 point) {
	vec2 cell = floor(point);
	vec2 f = fract(point);
	f = f * f * (3.0 - 2.0 * f);
	return mix(mix(hash(cell), hash(cell + vec2(1.0, 0.0)), f.x),
		mix(hash(cell + vec2(0.0, 1.0)), hash(cell + vec2(1.0)), f.x), f.y);
}

void vertex() {
	world_position = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	world_normal = normalize(MODEL_NORMAL_MATRIX * NORMAL);
	sand_coverage = COLOR.r;
}

void fragment() {
	vec2 p = world_position.xz;
	// Ragged border: sand drifts into the rock and rock shows through the sand.
	float patchy = noise(p * 0.55) * 0.65 + noise(p * 2.3) * 0.35 - 0.5;
	float sand = smoothstep(0.25, 0.75, sand_coverage + patchy * 0.7)
		* smoothstep(0.5, 0.93, normalize(world_normal).y + patchy * 0.25);
	vec3 sample_color = texture(sand_albedo, p * 0.16).rgb;
	float texture_luminance = dot(sample_color, vec3(0.2126, 0.7152, 0.0722));
	vec3 dry_sand = sand_color * mix(0.82, 1.1, texture_luminance);
	dry_sand *= 0.94 + 0.10 * noise(p * 0.43) + 0.055 * noise(p * 17.0);
	float speckle = smoothstep(0.84, 0.94, noise(p * 42.0));
	dry_sand *= 1.0 - speckle * 0.13;
	vec3 rock = texture(rock_albedo, p * 0.24).rgb * vec3(0.86, 0.88, 0.87);
	OceanWater water = ocean_water_at(water_state, water_shape, water_cover, water_window,
		water_far_bed, water_far_domain_m, p);
	// A dry cell's eta follows the simulation bed, which the ground here can lie under.
	float above_surface = ocean_water_is_dry(water, water.eta) ? 1.0 : world_position.y - water.eta;
	bool in_window = all(lessThan(abs(p - water_window.xy), vec2(water_window.z * 0.5)));
	if (!in_window) {
		// The maps only repeat their edge out there: the sea is at rest for the sand.
		above_surface = world_position.y;
	}
	// Sand soaks up to a ragged line, never along the cells of the simulation.
	float recent_water = !in_window ? 0.0 : smoothstep(0.5, 1.0, ocean_shore_roll(water_cover, p - water_window.xy, water_window.z).w
		+ (noise(p * 2.1) * 0.6 + noise(p * 6.7) * 0.4 - 0.5) * 0.3);
	float submerged = 1.0 - smoothstep(-0.12, 0.08, above_surface);
	float wetness = max(recent_water, submerged);
	// Sun scattered sideways by the water and skylight still reach a shaded bed.
	bed_scatter = submerged * mix(0.35, 0.65, smoothstep(0.0, 1.5, -above_surface));
	float footprint = max(length(dFdx(p)), length(dFdy(p)));
	float grain_weight = sand * (1.0 - wetness) * (1.0 - smoothstep(0.015, 0.07, footprint));
	float grain_height = noise(p * 42.0) * 0.002 * grain_weight;
	vec3 normal_world = normalize(world_normal);
	vec3 dx = dFdx(world_position);
	vec3 dy = dFdy(world_position);
	vec3 r1 = cross(dy, normal_world);
	vec3 r2 = cross(normal_world, dx);
	float determinant = dot(dx, r1);
	if (abs(determinant) > 0.00000001) {
		normal_world = normalize(abs(determinant) * normal_world - sign(determinant)
			* (dFdx(grain_height) * r1 + dFdy(grain_height) * r2));
	}
	// Sand ripples under the draining film break the sun into a broad glare.
	float film_ripple = smoothstep(0.2, 0.7, recent_water) * sand;
	if (film_ripple > 0.0 && caustic_reads > 1) {
		vec2 q = p * vec2(3.1, 3.1);
		normal_world = normalize(normal_world + vec3(noise(q) + 0.5 * noise(q * 2.7) - 0.75, 0.0,
			noise(q + 31.0) + 0.5 * noise(q * 2.7 + 13.0) - 0.75) * 0.09 * film_ripple);
	}
	NORMAL = normalize((VIEW_MATRIX * vec4(normal_world, 0.0)).xyz);
	vec3 wet_sand = dry_sand * vec3(0.56, 0.53, 0.48);
	vec3 sand_albedo_value = mix(dry_sand, wet_sand, wetness);
	ALBEDO = mix(rock, sand_albedo_value, sand);
	float water_film = smoothstep(0.2, 0.7, recent_water)
		* smoothstep(-0.02, 0.08, above_surface) * sand;
	ROUGHNESS = mix(0.96, 0.84, wetness * sand);
	ROUGHNESS = mix(ROUGHNESS, 0.4, water_film);
	SPECULAR = mix(mix(0.28, 0.25, wetness * sand), sqrt(0.02 / 0.16), water_film);
	float film_fresnel = min(0.02 + 0.98 * pow(1.0 - max(dot(VIEW, NORMAL), 0.0), 5.0), 0.3)
		* water_film;
	ALBEDO *= 1.0 - film_fresnel;
	AO = 0.97;
	float cloud = ocean_cloud_shadow(p);
	float caustic = ocean_bed_light(world_position, -above_surface, footprint);
	ALBEDO *= mix(1.0, caustic, cloud) * mix(0.6, 1.0, cloud);
	vec3 reflected_view = reflect(-VIEW, NORMAL);
	vec3 reflected_world = (INV_VIEW_MATRIX * vec4(reflected_view, 0.0)).xyz;
	float sky_height = smoothstep(0.015, 0.34, reflected_world.y);
	vec3 reflected_sky = mix(sky_horizon, sky_zenith, sky_height) * sky_energy;
	if (cloud_reflection_enabled && water_film > 0.001 && reflected_view.z < -0.02) {
		vec4 cloud_clip = PROJECTION_MATRIX * vec4(reflected_view, 0.0);
		vec2 cloud_uv = cloud_clip.xy / max(cloud_clip.w, 0.0001) * 0.5 + 0.5;
		float edge = min(cloud_uv.x, 1.0 - cloud_uv.x);
		vec4 cloud = textureLod(cloud_reflection, clamp(cloud_uv, vec2(0.001), vec2(0.999)), 2.0);
		reflected_sky = mix(reflected_sky, cloud.rgb / max(cloud.a, 0.25),
			smoothstep(0.04, 0.22, cloud.a) * smoothstep(0.0, 0.16, edge)
			* smoothstep(0.0, 0.15, reflected_world.y));
	}
	RADIANCE = vec4(reflected_sky, 0.35 * water_film);
	IRRADIANCE = ocean_solid_fill(sky_zenith, sky_horizon, sky_energy);
}

// Grazing sun on grainy sand scatters back far more than a flat Lambert surface.
void light() {
	float facing = dot(NORMAL, LIGHT);
	DIFFUSE_LIGHT += clamp((facing + 0.3) / 1.3, 0.0, 1.0) * mix(ATTENUATION, 1.0, LIGHT_IS_DIRECTIONAL ? bed_scatter : 0.0)
		* LIGHT_COLOR / PI;
	float shine = 2.0 / max(pow(ROUGHNESS, 4.0), 0.002);
	float lobe = pow(max(dot(NORMAL, normalize(LIGHT + VIEW)), 0.0), shine) * (shine + 2.0) / 8.0;
	SPECULAR_LIGHT += lobe * 0.03 * max(facing, 0.0) * ATTENUATION * LIGHT_COLOR / PI;
}
