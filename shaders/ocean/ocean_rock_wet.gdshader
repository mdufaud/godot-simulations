shader_type spatial;
#include "res://shaders/ocean/ocean_deformation.gdshaderinc"
render_mode blend_mix, depth_draw_never, diffuse_burley, specular_schlick_ggx;

#include "res://shaders/ocean/ocean_water.gdshaderinc"
uniform sampler2D water_state : hint_default_black, filter_linear, repeat_disable;
uniform sampler2D water_shape : hint_default_black, filter_linear, repeat_disable;
uniform sampler2D water_cover : hint_default_black, filter_linear, repeat_disable;
uniform sampler2D water_far_bed : hint_default_black, filter_linear, repeat_disable;
uniform vec4 water_window = vec4(0.0, 0.0, 256.0, 1.0);
uniform float water_far_domain_m = 0.0;

varying vec3 rock_world_position;
varying vec3 rock_world_normal;

void vertex() {
	rock_world_position = (MODEL_MATRIX * vec4(VERTEX, 1.0)).xyz;
	rock_world_normal = normalize(MODEL_NORMAL_MATRIX * NORMAL);
}

void fragment() {
	vec2 outward = rock_world_normal.xz / max(length(rock_world_normal.xz), 0.01);
	OceanWater own = ocean_water_at(water_state, water_shape, water_cover, water_window,
		water_far_bed, water_far_domain_m, rock_world_position.xz);
	// The water standing at the foot of the face, two cells out.
	OceanWater foot = ocean_water_at(water_state, water_shape, water_cover, water_window,
		water_far_bed, water_far_domain_m, rock_world_position.xz + outward * max(water_window.w, 0.25) * 2.0);
	float live_wet = ocean_water_is_dry(foot, foot.eta) ? 0.0
		: 1.0 - smoothstep(-0.05, 0.18, rock_world_position.y - foot.eta);
	float retained_wet = max(
		own.wetness * (1.0 - smoothstep(0.3, 0.8, rock_world_position.y - own.bed)),
		foot.wetness * (1.0 - smoothstep(0.1, 0.5, rock_world_position.y - max(foot.eta, foot.bed))));
	float wet = max(live_wet, retained_wet);
	if (wet < 0.001) { discard; }
	// Foam belongs to the water around a rock: the stone only darkens.
	ALBEDO = vec3(0.012, 0.01, 0.008);
	ROUGHNESS = 0.5;
	SPECULAR = 0.12;
	// The sky's full colour painted the wet rock cyan.
	IRRADIANCE = vec4(0.45, 0.47, 0.5, 1.0);
	ALPHA = wet * 0.3;
}
