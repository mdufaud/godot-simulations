#pragma once

#include <godot_cpp/classes/fast_noise_lite.hpp>
#include <godot_cpp/classes/ref_counted.hpp>
#include <godot_cpp/variant/array.hpp>
#include <godot_cpp/variant/dictionary.hpp>
#include <godot_cpp/variant/packed_float32_array.hpp>
#include <godot_cpp/variant/packed_vector3_array.hpp>
#include <godot_cpp/variant/vector2.hpp>

namespace pp
{

// The coasts of the ocean demo: their land, and what it does to the swell. Every method is safe on any thread.
class OceanCoastKernels : public godot::RefCounted
{
    GDCLASS(OceanCoastKernels, godot::RefCounted)

protected:
    static void _bind_methods();

public:
    // The map OceanDrawnWaves draws from: {travel, impacts, arrivals}, or {} when the sizes do not match.
    [[nodiscard]] godot::Dictionary waves(const godot::PackedFloat32Array &bed,
                                          const godot::PackedFloat32Array &solid,
                                          const godot::PackedFloat32Array &far_bed,
                                          const godot::Dictionary &state) const;

    // Heights of the bare land and of the bed around it, row z then x.
    [[nodiscard]] godot::PackedFloat32Array heights(const godot::Dictionary &state,
                                                    const godot::PackedFloat32Array &xs,
                                                    const godot::PackedFloat32Array &zs) const;
    // Height of the bare land at one place.
    [[nodiscard]] double height_at(const godot::Dictionary &state, const godot::Vector2 &point) const;
    // Mesh over the lines of a grid: [vertices, normals, colors, indices], red 0 where it is rock.
    [[nodiscard]] godot::Array grid_surface(const godot::Dictionary &state,
                                            const godot::PackedFloat32Array &xs,
                                            const godot::PackedFloat32Array &zs) const;
    // The same over a square of `size` vertices a side, slopes read reach_m either way: lowered within under_m, open within hole_m.
    [[nodiscard]] godot::Array relief_surface(const godot::Dictionary &state,
                                              int64_t size,
                                              double step_m,
                                              double half_m,
                                              double reach_m,
                                              double under_m,
                                              double hole_m) const;
    // `heights` raised to the triangles of `faces`.
    [[nodiscard]] godot::PackedFloat32Array raster_rocks(const godot::Array &faces,
                                                         const godot::PackedFloat32Array &heights,
                                                         int64_t size,
                                                         double domain_m) const;
    // `land` raised to the rocks within the footprint of each place.
    [[nodiscard]] godot::PackedFloat32Array over_rocks(const godot::PackedFloat32Array &land,
                                                       const godot::PackedFloat32Array &rocks,
                                                       int64_t size,
                                                       double domain_m,
                                                       const godot::PackedFloat32Array &xs,
                                                       const godot::PackedFloat32Array &zs,
                                                       double footprint_m) const;
};

} // namespace pp
