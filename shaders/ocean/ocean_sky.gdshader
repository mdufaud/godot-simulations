shader_type sky;
render_mode use_debanding;

#include "res://shaders/ocean/ocean_sky_radiance.gdshaderinc"

void sky() {
	COLOR = ocean_sky_radiance(EYEDIR, 1.0);
}
