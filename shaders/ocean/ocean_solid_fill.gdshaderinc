// Sky fill on the island and its rocks: the sky's brightness as a soft blue-grey,
// not its full colour.
vec4 ocean_solid_fill(vec3 zenith, vec3 horizon, float strength) {
	float level = dot(mix(zenith, horizon, 0.3), vec3(0.2126, 0.7152, 0.0722)) * strength * 1.4;
	return vec4(level * vec3(0.9, 0.98, 1.14), 0.7);
}
