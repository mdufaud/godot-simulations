// Density-preserving detail erosion of a participating medium, shared by the volume raymarchers.

// A carve value close to Gaussian with standard deviation noise_std turned into a level uniform
// on [0, 1], which threshold_remap's mean relies on. tanh form of the normal CDF, error under 2e-3.
float detail_level(float carve, float noise_std) {
	float z = -carve / noise_std;
	return 0.5 + 0.5 * tanh(0.7978846 * (z + 0.044715 * z * z * z));
}

// Subtractive threshold: a level in [0, t_eff] is taken off the density and the rest rescaled so
// the mean over the uniform level is the raw density. t_eff is at most relative_max of the density,
// so below 1 what is left stays positive. The remap fades out between core_fade multiples of t_max.
float threshold_remap(float rho, float level, float t_max, float relative_max, vec2 core_fade) {
	float t_eff = min(t_max, relative_max * rho);
	float cut = (rho - level * t_eff) * rho / max(rho - 0.5 * t_eff, 1e-6);
	return mix(cut, rho, smoothstep(core_fade.x, core_fade.y, rho / t_max));
}
