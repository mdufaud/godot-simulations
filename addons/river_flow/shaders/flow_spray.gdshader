shader_type spatial;
render_mode blend_mix, depth_draw_never, cull_disabled, diffuse_lambert_wrap, specular_disabled, shadows_disabled;

uniform sampler2D pattern : filter_linear_mipmap, repeat_enable;
uniform sampler2D depth_texture : hint_depth_texture, repeat_disable, filter_nearest;

varying float kind;
varying float share;
varying float random;
varying float water;
varying float plume;

void vertex() {
	kind = INSTANCE_CUSTOM.y;
	share = INSTANCE_CUSTOM.z;
	random = INSTANCE_CUSTOM.w;
	water = COLOR.r;
	plume = COLOR.g;
	float size = kind < 0.5 ? mix(0.25, 0.5, random) * (0.8 + 0.4 * share) : mix(1.1, 2.0, random) * (0.6 + 0.9 * share) * plume;
	if (INSTANCE_CUSTOM.x < 0.0) {
		size = 0.0;
	}
	MODELVIEW_MATRIX = VIEW_MATRIX * mat4(INV_VIEW_MATRIX[0], INV_VIEW_MATRIX[1], INV_VIEW_MATRIX[2], MODEL_MATRIX[3]);
	// Before the sheet it rises from, which would cut it in a straight line.
	MODELVIEW_MATRIX[3].xyz -= normalize(MODELVIEW_MATRIX[3].xyz) * size * 0.6;
	VERTEX *= size;
}

void fragment() {
	vec2 p = UV * 2.0 - 1.0;
	float round_off = max(1.0 - dot(p, p), 0.0);
	float alpha;
	float softness;
	if (kind < 0.5) {
		// Torn from the middle outwards into upright threads, never a disc.
		vec2 drift = vec2(random * 7.0, random * 3.0 + share * 0.25);
		float noise = texture(pattern, UV * vec2(1.3, 0.7) + drift).r * 0.6 + texture(pattern, UV * vec2(3.4, 2.2) - drift).r * 0.4;
		float torn = clamp((noise - 0.5) * 2.4 + 0.65, 0.0, 1.0) * round_off;
		float erosion = mix(0.2, 0.8, share);
		alpha = smoothstep(erosion - 0.1, erosion + 0.4, torn) * 0.45 * smoothstep(0.0, 0.15, share) * (1.0 - smoothstep(0.6, 1.0, share));
		softness = 0.2;
	} else {
		// A puff torn by slow noise, not a disc.
		float churn = texture(pattern, UV * 0.35 + random * 5.0 + vec2(0.0, share * 0.12)).r * 0.65
				+ texture(pattern, UV * 0.8 - random * 3.0 + share * 0.2).r * 0.35;
		float puff = 1.0 - smoothstep(0.1, 1.0, length(p) + (churn - 0.45) * 1.1);
		alpha = puff * 0.36 / (plume * plume) * smoothstep(0.0, 0.2, share) * (1.0 - smoothstep(0.35, 1.0, share));
		softness = 0.9;
	}
	vec4 scene = INV_PROJECTION_MATRIX * vec4(SCREEN_UV * 2.0 - 1.0, texture(depth_texture, SCREEN_UV).r, 1.0);
	alpha *= clamp((VERTEX.z - scene.z / scene.w) / softness, 0.0, 1.0);
	// Soft against the water too, and gone near the camera.
	alpha *= smoothstep(0.02, 0.35, (INV_VIEW_MATRIX * vec4(VERTEX, 1.0)).y - water);
	alpha *= smoothstep(kind < 0.5 ? 1.0 : 3.0, kind < 0.5 ? 3.0 : 7.0, -VERTEX.z);
	// Lit like a horizontal foam patch turned a little to the eye, so it never outshines the foam.
	NORMAL = normalize((VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz + VIEW * 0.6);
	ALBEDO = vec3(0.80, 0.86, 0.88);
	EMISSION = ALBEDO * 0.2;
	ROUGHNESS = 1.0;
	ALPHA = alpha;
}
