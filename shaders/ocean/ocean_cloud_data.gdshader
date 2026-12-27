shader_type spatial;
render_mode unshaded, cull_disabled, blend_mix, depth_draw_never, depth_test_disabled, fog_disabled, shadows_disabled;

#include "res://shaders/ocean/cloud_density.gdshaderinc"
uniform vec3 top_color : source_color = vec3(0.94, 0.98, 1.0);
uniform vec3 base_color : source_color = vec3(0.32, 0.43, 0.55);
uniform vec3 rim_color : source_color = vec3(1.0, 0.95, 0.78);
uniform vec3 flash_pos = vec3(0.0, 400.0, 0.0);
uniform float flash_intensity = 0.0;
uniform float rim_strength = 0.8;
uniform float light_scale = 1.0;
uniform float sun_intensity = 2.7;
uniform float cloud_far = 45000.0;
uniform int march_steps = 192;
uniform vec2 viewport_size = vec2(640.0, 360.0);
uniform mat4 inverse_projection;
uniform mat4 inverse_view;

float sun_optical_depth(vec3 p, vec3 to_sun) {
	float depth = 0.0;
	float travelled = 0.0;
	float segment = 60.0;
	for (int i = 0; i < 3; i++) {
		vec3 q = p + to_sun * (travelled + segment * 0.5);
		depth += cloud_density_at(q, max(50.0, segment * 1.2)) * segment;
		travelled += segment;
		segment *= 2.8;
	}
	return depth * CLOUD_EXTINCTION * density;
}

float henyey_greenstein(float mu, float g) {
	return (1.0 - g * g) / pow(1.0 + g * g - 2.0 * g * mu, 1.5);
}

vec3 world_ray(vec2 uv) {
	uv.y = 1.0 - uv.y;
	vec4 view = inverse_projection * vec4(uv * 2.0 - 1.0, 1.0, 1.0);
	view.xyz /= max(view.w, 1e-5);
	return normalize((inverse_view * vec4(view.xyz, 0.0)).xyz);
}

void vertex() {
	POSITION = vec4(VERTEX.xy, 1.0, 1.0);
}

void fragment() {
	vec3 ro = CAMERA_POSITION_WORLD;
	vec3 rd = world_ray(SCREEN_UV);
	// Below this the sea hides the deck.
	if (rd.y < -0.03) {
		discard;
	}

	// The shell the ray enters includes what hangs under a closed ceiling.
	float base_m = cloud_base_height() - CLOUD_HANG_M * cloud_base_lumps() - CLOUD_RELIEF_M;
	float top_m = cloud_top_height();
	float t0 = 0.0;
	float t1 = 0.0;
	if (ro.y < base_m) {
		t0 = cloud_shell_distance(ro.y, rd.y, base_m);
		t1 = cloud_shell_distance(ro.y, rd.y, top_m);
	} else if (ro.y < top_m) {
		t1 = rd.y > 0.0 ? cloud_shell_distance(ro.y, rd.y, top_m)
			: cloud_shell_distance(ro.y, rd.y, base_m);
	} else {
		t0 = cloud_shell_distance(ro.y, rd.y, top_m);
		t1 = cloud_shell_distance(ro.y, rd.y, base_m);
	}
	t1 = min(t1, cloud_far);
	if (t0 < 0.0 || t1 <= t0) {
		discard;
	}

	vec3 to_sun = normalize(sun_direction);
	float mu = dot(rd, to_sun);
	float phase = 0.55 + 0.45 * mix(henyey_greenstein(mu, -0.2), henyey_greenstein(mu, 0.6), 0.5);
	float low_sun = 1.0 - smoothstep(0.08, 0.35, to_sun.y);
	float sun_reach = 1.0 - 0.85 * storm_mood;
	float jitter = fract(52.9829189 * fract(dot(FRAGCOORD.xy, vec2(0.06711056, 0.00583715))));

	// Tiers with few march steps also drop the finest billows and stride longer.
	float economy = march_steps < 100 ? 1.0 : 0.0;
	float transmittance = 1.0;
	vec3 radiance = vec3(0.0);
	float distance_sum = 0.0;
	float t = t0 + jitter * max(16.0, t0 * 0.007);
	float sun_depth = 0.0;
	float under_shade = 1.0;
	float near_sun = pow(max(mu, 0.0), 12.0);
	int lit = 0;
	float outside_t = t;
	float outside_field = 0.0;
	bool outside = false;
	for (int i = 0; i < 192; i++) {
		if (i >= march_steps || t >= t1 || transmittance < 0.04) {
			break;
		}
		// Short steps while the ray is still on the surface it sees, long ones deep
		// inside where nothing shows.
		float surface_step = max(18.0, t * 0.012) * mix(1.0, 1.6, storm_mood) * (1.0 + 1.2 * economy);
		float step_length = max(surface_step, (t1 - t) / float(march_steps - i) * 0.3)
			* (transmittance > 0.65 ? 1.0 : 3.0);
		float soft = clamp(surface_step * 1.6, 20.0, 180.0);
		vec3 offset = rd * t;
		vec3 p = ro + offset;
		p.y += dot(offset.xz, offset.xz) / (2.0 * CLOUD_PLANET_RADIUS_M);
		float field = cloud_field(p, t * 0.006 + 40.0 * economy);
		float d = cloud_coverage_of(field, soft);
		if (d <= 0.001) {
			// The next cloud must not inherit the light reaching this one.
			lit = 0;
			outside = field < -0.5 * soft;
			outside_t = t;
			outside_field = field;
			// The field bounds the distance to the cloud: stride through the air.
			t += clamp(-field * 0.55, step_length, max(step_length * 4.0, 200.0));
			continue;
		}
		if (outside) {
			// Start on the surface itself, or the stride shows as contour bands.
			outside = false;
			float along = clamp((-0.25 * soft - outside_field) / max(field - outside_field, 0.001), 0.0, 1.0);
			t = mix(outside_t, t, along) + step_length * jitter * 0.5;
			continue;
		}
		float h = clamp((p.y - cloud_base_height()) / max(top_m - cloud_base_height(), 1.0), 0.0, 1.0);
		// The light march is the dear part: thinned out deep inside, and none under
		// a full overcast.
		if (storm_mood > 0.8) {
			sun_depth = 1.5;
		} else if (lit % 3 == 0) {
			sun_depth = sun_optical_depth(p, to_sun);
		}
		if (h < 0.5 && lit % 3 == 0) {
			// Under a base the relief reads by its darker hanging cores.
			vec3 q = vec3(p.x - wind_offset.x, p.y - cloud_base_height(), p.z - wind_offset.y);
			float cores = cloud_base_relief(q, t * 0.006 + 40.0 * economy) / 110.0 * (1.0 - cloud_stratus());
			// The storm cells are flat maps: on a heap's flank they would streak.
			float closed = smoothstep(0.35, 0.85, storm_mood);
			if (closed > 0.0) {
				vec2 under = cloud_storm_cells(p.xz);
				cores += (under.x * 0.8 + under.y * 0.9) * closed;
			}
			under_shade = clamp(1.0 - cores * 0.55, 0.6, 1.35);
		}
		lit++;
		// Multiple scattering keeps thick cumulus bright.
		float beer = 0.75 * exp(-sun_depth * 0.8) + 0.25 * exp(-sun_depth * 0.1);
		float powder = mix(1.0, 1.0 - 0.45 * exp(-d * 5.0), 0.5 - 0.5 * mu);
		// The column above keeps the direct sun off a base; only the thin fringe
		// towards the sun shows a silver lining.
		// Broken by the billows, so no unbroken bright lip runs along the edge.
		float lower = smoothstep(0.02, 0.5, h) * clamp(2.0 * under_shade - 1.0, 0.0, 1.0);
		float exposed = mix(mix(0.07, 1.0, lower), 1.0, near_sun);
		vec3 color = top_color * beer * powder * phase * sun_reach * sun_intensity * exposed;
		vec3 shade = mix(base_color * 0.85, mix(base_color, top_color, 0.5),
			smoothstep(0.0, 0.7, h));
		color += shade * mix(1.05, 0.72, storm_mood);
		// A low sun lights the flat bases from underneath.
		color += rim_color * low_sun * (1.0 - smoothstep(0.0, 0.5, h))
			* (0.15 + 0.85 * pow(max(mu, 0.0), 2.0)) * exp(-sun_depth * 0.5) * 0.5 * (1.0 - storm_mood)
			* mix(1.0, under_shade * under_shade, 0.7);
		color += rim_color * pow(max(mu, 0.0), 8.0) * exp(-sun_depth * 1.5) * rim_strength * 0.2 * (1.0 - storm_mood)
			* mix(0.3, 1.0, smoothstep(0.0, 0.25, h));
		if (storm_mood > 0.0) {
			// Under a full deck the light comes through it: thin parts glow and
			// the hanging cores of the cells stay dark.
			vec2 cells = cloud_storm_cells(p.xz);
			vec3 overcast = vec3(0.092, 0.113, 0.11)
				* mix(2.0, 0.45, smoothstep(-0.2, 0.35, cells.x))
				* mix(1.45, 0.65, smoothstep(-0.2, 0.35, cells.y));
			color = mix(color, color * 0.6 + overcast / max(light_scale, 0.1), storm_mood);
		}
		color *= mix(under_shade, 1.0, smoothstep(0.2, 0.5, h));
		// Scud hangs in the deck's shadow and reads dark against it.
		color *= mix(1.0, 0.5, cloud_scud_amount() * (1.0 - smoothstep(190.0, 250.0, p.y)));
		float flash = flash_intensity * exp(-distance(p, flash_pos) / 330.0);
		color += vec3(0.72, 0.82, 1.0) * flash;
		color *= light_scale;
		float sample_alpha = 1.0 - exp(-d * step_length * CLOUD_EXTINCTION * density);
		radiance += transmittance * sample_alpha * color;
		distance_sum += transmittance * sample_alpha * t;
		transmittance *= 1.0 - sample_alpha;
		t += step_length;
	}

	float opacity = 1.0 - transmittance;
	if (opacity < 0.002) {
		discard;
	}
	// Aerial perspective: fading the layer out leaves the sky colour behind it,
	// which is the light the air in front of a far cloud scatters.
	float haze_range = mix(19000.0, 15000.0, storm_mood);
	float clear = exp(-pow(distance_sum / opacity / haze_range, 1.6));
	// A cloud in front of the sun turns the disc into a soft glow.
	float veil = (1.0 - smoothstep(0.012, 0.06, acos(clamp(mu, -1.0, 1.0)))) * (1.0 - storm_mood);
	ALBEDO = radiance / opacity + rim_color * veil * 0.8 * light_scale;
	ALPHA = clamp(opacity / 0.95, 0.0, 1.0) * mix(clear, 1.0, veil);
}
