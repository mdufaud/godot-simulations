shader_type spatial;
render_mode skip_vertex_transform, cull_disabled, depth_draw_never, blend_mix, shadows_disabled, specular_disabled, diffuse_lambert_wrap;

uniform int kind = 0;
uniform sampler2D atlas : filter_linear_mipmap, repeat_disable;
uniform sampler2D depth_texture : hint_depth_texture, filter_nearest, repeat_disable;

varying flat vec3 look;
varying flat vec2 spin;
varying flat float lifted;
varying flat float heap;
varying flat vec3 travel;

void vertex() {
	vec3 velocity = MODEL_MATRIX[0].xyz;
	look = MODEL_MATRIX[1].xyz;
	lifted = MODEL_MATRIX[2].y;
	heap = velocity.x;
	travel = (VIEW_MATRIX * vec4(MODEL_MATRIX[2].x, 0.0, MODEL_MATRIX[2].z, 0.0)).xyz;
	float size = look.x;
	vec3 center = (VIEW_MATRIX * vec4(MODEL_MATRIX[3].xyz, 1.0)).xyz;
	vec2 corner = UV - 0.5;
	float turn = look.z * TAU + (kind == 0 ? look.y * (look.z - 0.5) * 2.5 : 0.0);
	vec2 axis = vec2(cos(turn), sin(turn));
	float longer = 1.0;
	float grown = size * (kind == 2 ? mix(0.6, 1.9, look.y) : mix(0.75, 1.35, sqrt(look.y)));
	if (kind == 1) {
		vec2 seen = (VIEW_MATRIX * vec4(velocity, 0.0)).xy;
		axis = normalize(seen + vec2(1e-4, 0.0));
		longer = 1.0 + 0.16 * length(seen);
	}
	spin = axis;
	vec2 offset = axis * corner.x * grown * longer + vec2(-axis.y, axis.x) * corner.y * grown;
	VERTEX = center + vec3(offset, 0.0);
	// Pulled towards the eye, or the water it rests on cuts it along a line.
	VERTEX += normalize(-center) * min(grown * 1.1, length(center) * 0.3);
	NORMAL = vec3(0.0, 0.0, 1.0);
	COLOR.a = smoothstep(0.0, kind == 0 ? 0.06 : 0.03, look.y);
}

void fragment() {
	float pick = floor(look.z * 3.999);
	vec4 puff = texture(atlas, (UV * 0.98 + 0.01 + vec2(mod(pick, 2.0), floor(pick * 0.5))) * 0.5);
	float age = look.y;
	float alpha;
	vec3 up = normalize((VIEW_MATRIX * vec4(0.0, 1.0, 0.0, 0.0)).xyz);
	float tint = fract(look.z * 17.3);
	if (kind == 0) {
		float edge = mix(0.0, 0.55, age);
		alpha = smoothstep(edge, edge + 0.75, puff.r) * (1.0 - smoothstep(0.5, 1.0, age)) * 0.62;
		vec2 bump = -(puff.ba * 2.0 - 1.0);
		bump.y = -bump.y;
		bump = spin * bump.x + vec2(-spin.y, spin.x) * bump.y;
		// Heaps turn their belly to the shore: the whole roll is shaded as one body, not puff by puff.
		NORMAL = normalize(vec3(bump * 0.5, 0.6) + up * mix(-0.25, 0.9, lifted) + travel * mix(0.7, 0.0, lifted));
		vec3 belly = vec3(0.3, 0.41, 0.47);
		ALBEDO = mix(belly, vec3(0.82, 0.84, 0.85), smoothstep(0.3, 0.72, lifted * 0.3 + heap * 0.75));
	} else if (kind == 1) {
		alpha = puff.g * (1.0 - smoothstep(0.5, 1.0, age)) * 0.8;
		NORMAL = normalize(vec3(0.0, 0.0, 0.6) + up);
		ALBEDO = vec3(0.84, 0.88, 0.9) * mix(0.8, 1.0, tint);
	} else {
		alpha = puff.r * puff.r * 0.16 * (1.0 - age) * smoothstep(0.0, 0.2, age);
		NORMAL = normalize(vec3(0.0, 0.0, 0.5) + up);
		ALBEDO = vec3(0.85, 0.88, 0.9);
	}
	float raw = texture(depth_texture, SCREEN_UV).r;
	float behind = PROJECTION_MATRIX[3][2] / (raw + PROJECTION_MATRIX[2][2]) + VERTEX.z;
	alpha *= smoothstep(0.0, look.x * 0.4 + 0.02, behind);
	ALPHA = alpha * COLOR.a;
	ROUGHNESS = 1.0;
	SPECULAR = 0.0;
	BACKLIGHT = vec3(kind == 0 ? 0.05 : 0.35);
}
