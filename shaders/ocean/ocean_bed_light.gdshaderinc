// Refracted sunlight on submerged solids, over the uniforms of the OCEAN_CAUSTICS
// section of ocean_sky_radiance.gdshaderinc (include that first). Only the fine
// cascades, one of them turned: long waves draw parallel stripes, not a net.

vec2 ocean_bed_slope(vec2 point) {
	vec2 slope = textureLod(caustic_slopes, vec3(point * caustic_scales[2].xy, 2.0), 0.0).xy
		* caustic_scales[2].w;
	if (caustic_reads > 1) {
		mat2 turn = mat2(vec2(0.31, 0.95), vec2(-0.95, 0.31));
		vec2 other = turn * point * 0.43 + 11.0;
		slope += transpose(turn) * textureLod(caustic_slopes, vec3(other * caustic_scales[2].xy, 2.0), 0.0).xy
			* caustic_scales[2].w;
	}
	return slope;
}

// Sharp at the focal depth, blurred and faint beyond; bounded to 0.85 .. 1.3.
float ocean_bed_light(vec3 bed, float depth_m, float footprint_m) {
	if (!caustics_enabled || depth_m <= 0.02) {
		return 1.0;
	}
	vec2 entry = bed.xz + sun_direction.xz / max(sun_direction.y, 0.25) * depth_m * 0.6;
	float step_m = max(0.1 + 0.12 * abs(depth_m - 0.8), footprint_m * 1.5);
	vec2 base = ocean_bed_slope(entry);
	vec2 along_x = (ocean_bed_slope(entry + vec2(step_m, 0.0)) - base) / step_m;
	vec2 along_z = (ocean_bed_slope(entry + vec2(0.0, step_m)) - base) / step_m;
	float k = 2.2 * min(depth_m, 1.5);
	float determinant = (1.0 + k * along_x.x) * (1.0 + k * along_z.y) - k * k * along_x.y * along_z.x;
	float focus = tanh(1.3 * (inversesqrt(determinant * determinant + 0.12) - 0.95));
	float fade = smoothstep(0.05, 1.0, depth_m) * exp(-0.3 * water_turbidity * depth_m)
		* (1.0 - smoothstep(0.3, 1.2, footprint_m));
	return 1.0 + focus * (focus > 0.0 ? 0.3 : 0.15) * fade * ocean_sun_visibility()
		* smoothstep(0.02, 0.3, sun_direction.y);
}
