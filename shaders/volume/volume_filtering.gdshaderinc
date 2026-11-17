// Cubic B-spline reconstruction of a 3D texture from 8 bilinear fetches
// (Sigg and Hadwiger 2005). The texture must be bound filter_linear. Pure math.

// Weights of the four taps along one axis for the fraction f in [0, 1).
void bspline_weights(vec3 f, out vec3 w0, out vec3 w1, out vec3 w2, out vec3 w3) {
	vec3 f2 = f * f;
	vec3 f3 = f2 * f;
	w0 = (1.0 - 3.0 * f + 3.0 * f2 - f3) / 6.0;
	w1 = (4.0 - 6.0 * f2 + 3.0 * f3) / 6.0;
	w2 = (1.0 + 3.0 * f + 3.0 * f2 - 3.0 * f3) / 6.0;
	w3 = f3 / 6.0;
}

vec4 sample_bspline_3d(sampler3D tex, vec3 uvw) {
	vec3 size = vec3(textureSize(tex, 0));
	vec3 coord = uvw * size;
	vec3 center = floor(coord - 0.5) + 0.5;
	vec3 w0;
	vec3 w1;
	vec3 w2;
	vec3 w3;
	bspline_weights(coord - center, w0, w1, w2, w3);
	vec3 g0 = w0 + w1;
	vec3 g1 = w2 + w3;
	vec3 h0 = (center - 1.0 + w1 / g0) / size;
	vec3 h1 = (center + 1.0 + w3 / g1) / size;
	vec4 z0 = mix(
		mix(texture(tex, vec3(h1.x, h0.y, h0.z)), texture(tex, vec3(h0.x, h0.y, h0.z)), g0.x),
		mix(texture(tex, vec3(h1.x, h1.y, h0.z)), texture(tex, vec3(h0.x, h1.y, h0.z)), g0.x),
		g1.y);
	vec4 z1 = mix(
		mix(texture(tex, vec3(h1.x, h0.y, h1.z)), texture(tex, vec3(h0.x, h0.y, h1.z)), g0.x),
		mix(texture(tex, vec3(h1.x, h1.y, h1.z)), texture(tex, vec3(h0.x, h1.y, h1.z)), g0.x),
		g1.y);
	return mix(z0, z1, g1.z);
}
