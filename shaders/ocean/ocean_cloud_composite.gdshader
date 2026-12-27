shader_type spatial;
render_mode unshaded, cull_disabled, blend_mix, depth_draw_never, depth_test_disabled, fog_disabled, shadows_disabled;

#define OCEAN_CLOUD_LAYER_ONLY
#include "res://shaders/ocean/ocean_sky_radiance.gdshaderinc"
#include "res://shaders/ocean/cloud_density.gdshaderinc"

uniform sampler2D cloud_texture : filter_linear, repeat_disable;
uniform sampler2D depth_texture : hint_depth_texture, filter_nearest;
uniform mat4 inverse_projection;
uniform mat4 inverse_view;

vec3 world_ray(vec2 uv) {
	uv.y = 1.0 - uv.y;
	vec4 view = inverse_projection * vec4(uv * 2.0 - 1.0, 1.0, 1.0);
	view.xyz /= max(view.w, 1e-5);
	return normalize((inverse_view * vec4(view.xyz, 0.0)).xyz);
}

// Cubic B-spline through four bilinear taps: the march's jitter cannot survive
// it as dots, and edges stay round instead of following the texel grid.
vec4 bicubic(sampler2D image, vec2 uv) {
	vec2 size = vec2(textureSize(image, 0));
	vec2 position = uv * size - 0.5;
	vec2 f = fract(position);
	vec2 base = floor(position);
	vec2 w0 = (1.0 - f) * (1.0 - f) * (1.0 - f) / 6.0;
	vec2 w1 = (4.0 - 6.0 * f * f + 3.0 * f * f * f) / 6.0;
	vec2 w3 = f * f * f / 6.0;
	vec2 g0 = w0 + w1;
	vec2 g1 = 1.0 - g0;
	vec2 h0 = (base - 0.5 + w1 / g0) / size;
	vec2 h1 = (base + 1.5 + w3 / g1) / size;
	return (texture(image, vec2(h0.x, h0.y)) * g0.x + texture(image, vec2(h1.x, h0.y)) * g1.x) * g0.y
		+ (texture(image, vec2(h0.x, h1.y)) * g0.x + texture(image, vec2(h1.x, h1.y)) * g1.x) * g1.y;
}

void vertex() {
	POSITION = vec4(VERTEX.xy, 1.0, 1.0);
}

void fragment() {
	vec4 cloud = bicubic(cloud_texture, SCREEN_UV);
	if (cloud.a < 0.002) {
		discard;
	}

	vec3 ray = world_ray(SCREEN_UV);
	float raw_depth = texture(depth_texture, SCREEN_UV).r;
	// Reversed Z: only the sky is 0, far mountains are barely above it.
	if (raw_depth > 0.0) {
		vec4 ndc = vec4(SCREEN_UV * 2.0 - 1.0, raw_depth, 1.0);
		vec4 view = inverse_projection * ndc;
		view.xyz /= max(view.w, 1e-5);
		vec3 scene_world = (inverse_view * vec4(view.xyz, 1.0)).xyz;
		float scene_t = distance(CAMERA_POSITION_WORLD, scene_world);
		float cloud_t = CAMERA_POSITION_WORLD.y < cloud_base_height()
			? cloud_shell_distance(CAMERA_POSITION_WORLD.y, ray.y, cloud_base_height()) : 0.0;
		if (scene_t + 6.0 < cloud_t) {
			discard;
		}
	}

	vec4 layer = ocean_cloud_layer(cloud);
	ALBEDO = layer.rgb;
	ALPHA = layer.a;
}
