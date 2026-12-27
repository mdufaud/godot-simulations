#include "ocean_coast_kernels.hpp"

#include <algorithm>
#include <array>
#include <cmath>
#include <limits>
#include <vector>

#include <godot_cpp/core/class_db.hpp>
#include <godot_cpp/core/math.hpp>
#include <godot_cpp/variant/packed_color_array.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector3.hpp>

namespace pp
{

namespace
{

namespace Math = godot::Math;
using godot::Vector2;
using godot::Vector3;

constexpr double tau = 6.2831853071795864769252867666;
constexpr double pi = 3.1415926535897932384626433833;

// OceanSceneConfig.Coast without NONE.
enum class Coast : int64_t
{
    rocky_island = 1,
    cove,
    sand_island,
    crescent,
    twins
};

struct Headland
{
    Vector2 from;
    Vector2 to;
    double half_width_m;
};

double length(const Vector2 &v)
{
    return v.length();
}

double apart(const Vector2 &a, const Vector2 &b)
{
    return a.distance_to(b);
}

// Geometry2D::get_closest_point_to_segment.
Vector2 closest_on(const Vector2 &point, const Vector2 &a, const Vector2 &b)
{
    const Vector2 p = point - a;
    const Vector2 n = b - a;
    const float l2 = n.length_squared();
    if (l2 < 1e-20F)
        return a;
    const float d = n.dot(p) / l2;
    if (d <= 0.0F)
        return a;
    if (d >= 1.0F)
        return b;
    return a + n * d;
}

// The height of the bare land and where it is rock. The numbers come from OceanIsland, OceanCoast and OceanCoastProfile.
struct Land
{
    explicit Land(const godot::Dictionary &state)
        : coast(static_cast<Coast>(static_cast<int64_t>(state["coast"]))), noise(state["noise"]), relief_m(state["relief_m"]),
          relief_width_m(state["relief_width_m"]), beach_slope(state["beach_slope"]), face_m(state["face_m"]),
          terrace_slope(state["terrace_slope"]), terrace_m(state["terrace_m"]), outer_slope(state["outer_slope"]),
          deep_m(state["deep_m"]), meeting_m(state["meeting_m"]), cliff_slope(state["cliff_slope"]),
          cliff_reach_m(state["cliff_reach_m"]), cove_curve_m(state["cove_curve_m"]), cove_center(state["cove_center_m"]),
          cove_half(state["cove_half_m"]), island_radius(state["island_radius_m"]), island_slope(state["island_slope"]),
          back_beach_m(state["back_beach_m"]), shelf_radius_m(state["shelf_radius_m"]), shelf_depth_m(state["shelf_depth_m"]),
          shelf_blend_m(state["shelf_blend_m"]), center_rise_m(state["center_rise_m"]), dean_a(state["dean_a"]),
          shore_slope(state["shore_slope"]), deepen_from_m(state["deepen_from_m"]), deepen_slope(state["deepen_slope"]),
          deepen_round_m(state["deepen_round_m"]), max_depth_m(state["max_depth_m"]), land_radius_m(state["land_radius_m"])
    {
        const godot::Array lands = state["headlands"];
        for (int64_t i = 0; i < lands.size(); ++i)
        {
            const godot::Array land = lands[i];
            headlands.push_back({land[0], land[1], land[2]});
        }
    }

    Coast coast;
    godot::Ref<godot::FastNoiseLite> noise;
    double relief_m, relief_width_m;
    double beach_slope, face_m, terrace_slope, terrace_m, outer_slope, deep_m, meeting_m, cliff_slope, cliff_reach_m, cove_curve_m;
    Vector2 cove_center, cove_half, island_radius;
    double island_slope, back_beach_m, shelf_radius_m, shelf_depth_m, shelf_blend_m, center_rise_m;
    double dean_a, shore_slope, deepen_from_m, deepen_slope, deepen_round_m, max_depth_m;
    double land_radius_m;
    std::vector<Headland> headlands;

    // Horns and hollows of a beach face: they part each uprush into tongues, where a smooth slope stops it along one line.
    [[nodiscard]] double shore_relief(const Vector2 &point, double height_m) const
    {
        const double face = Math::smoothstep(-0.7, -0.1, height_m) * (1.0 - Math::smoothstep(0.8, 1.6, height_m));
        if (face <= 0.0)
            return 0.0;
        return face * relief_m * double{noise->get_noise_2dv(point / static_cast<float>(relief_width_m))};
    }

    // Depth this far out from the water line: steep face, terrace where the broken waves run, outer slope.
    [[nodiscard]] double beach_depth(double seaward) const
    {
        if (seaward < face_m)
            return seaward * beach_slope;
        const double past = seaward - face_m;
        return face_m * beach_slope + Math::min(past, terrace_m) * terrace_slope + Math::max(past - terrace_m, 0.0) * outer_slope;
    }

    [[nodiscard]] double headlands_at(const Vector2 &p) const
    {
        const double x = p.x;
        const double y = p.y;
        double nearest = std::numeric_limits<double>::infinity();
        for (const Headland &land : headlands)
            nearest = Math::min(nearest, apart(p, closest_on(p, land.from, land.to)) - land.half_width_m);
        return nearest + 1.6 * std::sin(x / 6.0 + 0.7) + 1.2 * std::sin(y / 4.3 + x / 9.0);
    }

    [[nodiscard]] double rocky_weight(const Vector2 &p) const
    {
        const double x = p.x;
        const double y = p.y;
        if (coast == Coast::rocky_island)
        {
            const Vector2 ellipse = p / island_radius;
            const double north = -double{ellipse.y} / Math::max(length(ellipse), 0.001);
            return Math::smoothstep(0.44, 0.58, north);
        }
        if (coast != Coast::cove)
            return 0.0;
        // Outside the cove the rock goes straight down to the deep.
        const double bent = 6.0 * std::sin(x / 13.0) + 4.0 * std::sin(y / 11.0);
        const double outside = Math::max(Math::smoothstep(74.0, 92.0, x),
                                         Math::smoothstep(76.0, 104.0, std::abs(y) + bent) * Math::smoothstep(-55.0, 25.0, x + bent));
        return Math::max(1.0 - Math::smoothstep(0.0, cliff_reach_m, headlands_at(p)), outside);
    }

    // Berm and low dune.
    [[nodiscard]] double open_beach(double seaward, const Vector2 &p) const
    {
        const double x = p.x;
        const double y = p.y;
        if (seaward > 0.0)
        {
            const double bars =
                1.0 + 0.07 * std::sin(x / 9.0 + y / 31.0) * std::sin(y / 14.0) * Math::smoothstep(8.0, 25.0, seaward);
            return -Math::min(beach_depth(seaward) * bars, deep_m);
        }
        const double inland = -seaward;
        double height = Math::min(Math::min(inland * beach_slope, 1.25) + 0.02 * Math::max(inland - 15.0, 0.0), 1.9);
        const double dune = std::exp(-std::pow((inland - 30.0 - 4.0 * std::sin(y / 29.0)) / 9.0, 2.0));
        height += dune * (1.8 + 0.7 * std::sin(y / 11.0) * std::sin(y / 27.0 + 1.0) + 0.3 * std::sin(y / 4.3 + inland / 6.0));
        return height + 0.035 * std::sin(inland * 1.7 + 2.0 * std::sin(y / 3.1)) * Math::smoothstep(9.0, 16.0, inland);
    }

    [[nodiscard]] double cliff(double seaward, const Vector2 &p) const
    {
        const double x = p.x;
        const double y = p.y;
        if (seaward > 0.0)
            return -Math::min(seaward * cliff_slope, deep_m);
        const double inland = -seaward;
        return Math::min(inland * 0.8, 4.0)
               + Math::smoothstep(3.0, 16.0, inland)
                     * (4.5 + 1.6 * std::sin(x / 7.0 + 1.0) * std::sin(y / 6.0) + 0.6 * std::sin(x / 2.7) * std::sin(y / 3.1));
    }

    // A beach that curves into two headlands, with a ridge behind that closes the view.
    [[nodiscard]] double cove(const Vector2 &p) const
    {
        const double y = p.y;
        const Vector2 past = (p - cove_center).abs() - cove_half;
        const double beach = length(past.max(Vector2{})) + Math::min(Math::max(double{past.x}, double{past.y}), 0.0)
                             + 1.3 * std::sin(y / 23.0) + 0.6 * std::sin(y / 7.9 + 2.0);
        const double heads = headlands_at(p);
        const double near = Math::max(cove_curve_m - std::abs(beach - heads), 0.0) / cove_curve_m;
        const double seaward = Math::min(beach, heads) - near * near * cove_curve_m * 0.25;
        return Math::lerp(open_beach(seaward, p), cliff(seaward, p), rocky_weight(p));
    }

    // Metres outside the shore line, negative inland, to a height: beach, shelf, and a hill behind.
    [[nodiscard]] double isle_profile(double seaward, const Vector2 &p) const
    {
        const double x = p.x;
        const double y = p.y;
        if (seaward > 0.0)
            return -Math::min(beach_depth(seaward), deep_m);
        const double inland = -seaward;
        const double hill = Math::smoothstep(14.0, 38.0, inland);
        return Math::min(inland / 11.0, 1.4) + 0.05 * Math::max(inland - 15.0, 0.0)
               + hill * (6.5 + 2.2 * std::sin(x / 7.0 + 1.0) * std::sin(y / 6.0) + 0.7 * std::sin(x / 2.7) * std::sin(y / 3.1));
    }

    [[nodiscard]] static double arm(const Vector2 &from, double angle)
    {
        return apart(from, Vector2::from_angle(static_cast<float>(angle)) * 46.0F) - 13.0 - 2.0 * std::sin(5.0 * angle);
    }

    // The nearer of two shores, without a crease in the sea bed half way between them.
    [[nodiscard]] double smooth_min(double a, double b) const
    {
        const double near = Math::max(meeting_m - std::abs(a - b), 0.0) / meeting_m;
        return Math::min(a, b) - near * near * meeting_m * 0.25 * Math::smoothstep(0.0, meeting_m * 0.5, Math::min(a, b));
    }

    [[nodiscard]] double isle_shore(const Vector2 &p) const
    {
        if (coast == Coast::sand_island)
        {
            const Vector2 from = p - Vector2(16.0F, 0.0F);
            const double angle = from.angle();
            // Every angle meets at the centre: the coves die out before it.
            const double far = length(from);
            return far - 43.0
                   - Math::smoothstep(2.0, 20.0, far)
                         * (5.0 * std::sin(2.0 * angle + 0.6) + 3.5 * std::sin(3.0 * angle + 2.0) + 1.6 * std::sin(5.0 * angle + 0.5));
        }
        if (coast == Coast::crescent)
        {
            const Vector2 from = (p - Vector2(8.0F, 0.0F)).rotated(-0.25F);
            const double angle = from.angle();
            return smooth_min(arm(from, Math::clamp(angle > 1.0 - pi ? angle : angle + tau, 0.0, 2.0)),
                              arm(from, Math::clamp(angle < pi - 1.0 ? angle : angle - tau, -2.0, 0.0)));
        }
        return smooth_min(apart(p, Vector2(2.0F, 36.0F)) - 24.0 - 3.0 * std::sin(double{p.angle()} * 3.0),
                          apart(p, Vector2(8.0F, -34.0F)) - 19.0);
    }

    [[nodiscard]] static double wobble(double phase, double a, double b, double seed_rad)
    {
        return 0.6 * std::sin(phase * a + seed_rad) + 0.4 * std::sin(phase * b + seed_rad * 2.7);
    }

    [[nodiscard]] double profile_depth(double seaward) const
    {
        const double x = Math::max(seaward, 0.0);
        double result = dean_a * std::pow(x, 2.0 / 3.0);
        const double past = (x - deepen_from_m) / deepen_round_m;
        result += deepen_slope * deepen_round_m * (past > 20.0 ? past : std::log(1.0 + std::exp(past)));
        return Math::min(result, max_depth_m);
    }

    // Keeps the beach near the water line and replaces it offshore. `phase` runs along the shore: the polar angle.
    [[nodiscard]] double profile_shape(double height_m, double seaward, double phase) const
    {
        if (seaward <= 0.0)
            return height_m;
        const double irregular =
            seaward * (1.0 + 0.14 * wobble(phase, 3.0, 7.0, 1.3) + 0.06 * wobble(phase, 11.0, 17.0, 4.1));
        return Math::lerp(Math::max(height_m, -shore_slope * seaward), -profile_depth(irregular),
                          Math::smoothstep(6.0, 20.0, seaward));
    }

    [[nodiscard]] double center_elevation(const Vector2 &p) const
    {
        return center_rise_m * (1.0 - Math::smoothstep(0.15, 0.65, length(p / island_radius)));
    }

    [[nodiscard]] double shelf_height(const Vector2 &p, double terrain_m, double coast_radius_m) const
    {
        const double past_coast = length(p) - coast_radius_m;
        if (past_coast <= 0.0)
            return terrain_m;
        const double u = Math::clamp(past_coast / Math::max(shelf_radius_m - coast_radius_m, 1.0), 0.0, 1.0);
        const double apron = -shelf_depth_m * (u + u * u - u * u * u);
        return Math::lerp(terrain_m, apron, Math::smoothstep(0.0, shelf_blend_m, past_coast));
    }

    [[nodiscard]] double rocky_island(const Vector2 &p) const
    {
        const double x = p.x;
        const double y = p.y;
        const Vector2 ellipse = p / island_radius;
        const double angle = std::atan2(double{ellipse.y}, double{ellipse.x});
        double coast_radius = 1.0 + 0.035 * std::sin(angle * 3.0 + 0.7);
        coast_radius += 0.018 * std::sin(angle * 7.0 - 1.1);
        const double inward = (coast_radius - length(ellipse)) * 29.0;
        const double beach = Math::clamp(inward * island_slope, -shelf_depth_m, back_beach_m);
        const double rocky = Math::clamp(inward * 0.72, -shelf_depth_m, 3.0);
        const double weight = rocky_weight(p);
        double height = Math::lerp(beach, rocky, weight);
        const double dry = Math::smoothstep(0.4, 4.0, inward);
        height += dry * (0.065 * std::sin(x * 0.38 + y * 0.17) + 0.04 * std::sin(y * 0.72 - x * 0.16));
        const double coast_radius_m = length(p) * coast_radius / Math::max(length(ellipse), 0.0001);
        const double shelf = shelf_height(p, height + center_elevation(p), coast_radius_m);
        return profile_shape(shelf, length(p) - coast_radius_m, std::atan2(y, x)) + (1.0 - weight) * shore_relief(p, shelf);
    }

    [[nodiscard]] double height(const Vector2 &p) const
    {
        if (coast == Coast::rocky_island)
            return rocky_island(p);
        const double smooth = coast == Coast::cove ? cove(p) : isle_profile(isle_shore(p), p);
        return smooth + (1.0 - rocky_weight(p)) * shore_relief(p, smooth);
    }

    // The land and the bed around it: OceanIsland is only drawn within land_radius_m.
    [[nodiscard]] double bed(const Vector2 &p) const
    {
        if (coast == Coast::rocky_island && double{p.length_squared()} > land_radius_m * land_radius_m)
            return -max_depth_m;
        return height(p);
    }
};

struct Mesh
{
    explicit Mesh(int64_t vertex_count)
    {
        vertices.resize(vertex_count);
        normals.resize(vertex_count);
        colors.resize(vertex_count);
    }

    void quad(int64_t index, int64_t columns)
    {
        const auto a = static_cast<int32_t>(index);
        const auto below = static_cast<int32_t>(index + columns);
        for (const int32_t corner : {a, a + 1, below, a + 1, below + 1, below})
            corners.push_back(corner);
    }

    [[nodiscard]] godot::Array packed() const
    {
        godot::PackedInt32Array indices;
        indices.resize(static_cast<int64_t>(corners.size()));
        std::copy(corners.begin(), corners.end(), indices.ptrw());
        return godot::Array::make(vertices, normals, colors, indices);
    }

    godot::PackedVector3Array vertices;
    godot::PackedVector3Array normals;
    godot::PackedColorArray colors;
    std::vector<int32_t> corners;
};

} // namespace

void OceanCoastKernels::_bind_methods()
{
    godot::ClassDB::bind_method(godot::D_METHOD("waves", "bed", "solid", "far_bed", "state"), &OceanCoastKernels::waves);
    godot::ClassDB::bind_method(godot::D_METHOD("heights", "state", "xs", "zs"), &OceanCoastKernels::heights);
    godot::ClassDB::bind_method(godot::D_METHOD("height_at", "state", "point"), &OceanCoastKernels::height_at);
    godot::ClassDB::bind_method(godot::D_METHOD("grid_surface", "state", "xs", "zs"), &OceanCoastKernels::grid_surface);
    godot::ClassDB::bind_method(
        godot::D_METHOD("relief_surface", "state", "size", "step_m", "half_m", "reach_m", "under_m", "hole_m"),
        &OceanCoastKernels::relief_surface);
    godot::ClassDB::bind_method(godot::D_METHOD("raster_rocks", "faces", "heights", "size", "domain_m"),
                                &OceanCoastKernels::raster_rocks);
    godot::ClassDB::bind_method(godot::D_METHOD("over_rocks", "land", "rocks", "size", "domain_m", "xs", "zs", "footprint_m"),
                                &OceanCoastKernels::over_rocks);
}

godot::PackedFloat32Array OceanCoastKernels::heights(const godot::Dictionary &state,
                                                     const godot::PackedFloat32Array &xs,
                                                     const godot::PackedFloat32Array &zs) const
{
    const Land land(state);
    godot::PackedFloat32Array result;
    result.resize(xs.size() * zs.size());
    float *out = result.ptrw();
    for (int64_t z = 0; z < zs.size(); ++z)
        for (int64_t x = 0; x < xs.size(); ++x)
            *out++ = static_cast<float>(land.bed({xs[x], zs[z]}));
    return result;
}

double OceanCoastKernels::height_at(const godot::Dictionary &state, const godot::Vector2 &point) const
{
    return Land(state).bed(point);
}

godot::Array OceanCoastKernels::grid_surface(const godot::Dictionary &state,
                                             const godot::PackedFloat32Array &xs,
                                             const godot::PackedFloat32Array &zs) const
{
    const Land land(state);
    const int64_t columns = xs.size();
    const int64_t rows = zs.size();
    std::vector<float> heights(static_cast<size_t>(columns * rows));
    for (int64_t z = 0; z < rows; ++z)
        for (int64_t x = 0; x < columns; ++x)
            heights[static_cast<size_t>(z * columns + x)] = static_cast<float>(land.height({xs[x], zs[z]}));
    const auto at = [&](int64_t x, int64_t z) { return double{heights[static_cast<size_t>(z * columns + x)]}; };
    Mesh mesh(columns * rows);
    Vector3 *vertices = mesh.vertices.ptrw();
    Vector3 *normals = mesh.normals.ptrw();
    godot::Color *colors = mesh.colors.ptrw();
    for (int64_t z = 0; z < rows; ++z)
    {
        const int64_t above = Math::max(z - 1, int64_t{0});
        const int64_t below = Math::min(z + 1, rows - 1);
        for (int64_t x = 0; x < columns; ++x)
        {
            const int64_t left = Math::max(x - 1, int64_t{0});
            const int64_t right = Math::min(x + 1, columns - 1);
            const int64_t index = z * columns + x;
            vertices[index] = Vector3(xs[x], heights[static_cast<size_t>(index)], zs[z]);
            normals[index] =
                Vector3(static_cast<float>(-(at(right, z) - at(left, z)) / (double{xs[right]} - double{xs[left]})), 1.0F,
                        static_cast<float>(-(at(x, below) - at(x, above)) / (double{zs[below]} - double{zs[above]})))
                    .normalized();
            colors[index] = godot::Color(static_cast<float>(1.0 - land.rocky_weight({xs[x], zs[z]})), 0.0F, 0.0F, 1.0F);
            if (x < columns - 1 && z < rows - 1)
                mesh.quad(index, columns);
        }
    }
    return mesh.packed();
}

godot::Array OceanCoastKernels::relief_surface(const godot::Dictionary &state,
                                               int64_t size,
                                               double step_m,
                                               double half_m,
                                               double reach_m,
                                               double under_m,
                                               double hole_m) const
{
    const Land land(state);
    const auto step = static_cast<float>(step_m);
    const Vector2 corner = Vector2(1.0F, 1.0F) * static_cast<float>(half_m);
    const Vector2 beside_x(static_cast<float>(reach_m), 0.0F);
    const Vector2 beside_z(0.0F, static_cast<float>(reach_m));
    const Vector2 next_step = Vector2(1.0F, 1.0F) * step;
    const auto widest = [](const Vector2 &p) { return Math::max(std::abs(double{p.x}), std::abs(double{p.y})); };
    Mesh mesh(size * size);
    Vector3 *vertices = mesh.vertices.ptrw();
    Vector3 *normals = mesh.normals.ptrw();
    godot::Color *colors = mesh.colors.ptrw();
    for (int64_t z = 0; z < size; ++z)
        for (int64_t x = 0; x < size; ++x)
        {
            const Vector2 point = Vector2(static_cast<float>(x), static_cast<float>(z)) * step - corner;
            const int64_t index = z * size + x;
            const double sunk = widest(point) < under_m ? 0.5 : 0.0;
            vertices[index] = Vector3(point.x, static_cast<float>(land.height(point) - sunk), point.y);
            const double dx = land.height(point + beside_x) - land.height(point - beside_x);
            const double dz = land.height(point + beside_z) - land.height(point - beside_z);
            normals[index] =
                Vector3(static_cast<float>(-dx / (2.0 * reach_m)), 1.0F, static_cast<float>(-dz / (2.0 * reach_m))).normalized();
            colors[index] = godot::Color(static_cast<float>(1.0 - land.rocky_weight(point)), 0.0F, 0.0F, 1.0F);
            if (x < size - 1 && z < size - 1 && !(widest(point) < hole_m && widest(point + next_step) < hole_m))
                mesh.quad(index, size);
        }
    return mesh.packed();
}

godot::PackedFloat32Array OceanCoastKernels::raster_rocks(const godot::Array &faces,
                                                          const godot::PackedFloat32Array &heights,
                                                          int64_t size,
                                                          double domain_m) const
{
    godot::PackedFloat32Array result = heights;
    if (size < 2 || result.size() != size * size)
        return result;
    float *out = result.ptrw();
    const double step_m = domain_m / static_cast<double>(size - 1);
    const double half = domain_m * 0.5;
    const auto cell = [&](double position) { return Math::clamp(static_cast<int64_t>(position), int64_t{0}, size - 1); };
    for (int64_t body = 0; body < faces.size(); ++body)
    {
        const godot::PackedVector3Array corners = faces[body];
        const Vector3 *corner = corners.ptr();
        for (int64_t i = 0; i + 2 < corners.size(); i += 3)
        {
            const std::array<double, 3> a{corner[i].x, corner[i].y, corner[i].z};
            const std::array<double, 3> b{corner[i + 1].x, corner[i + 1].y, corner[i + 1].z};
            const std::array<double, 3> c{corner[i + 2].x, corner[i + 2].y, corner[i + 2].z};
            const double denominator = (b[2] - c[2]) * (a[0] - c[0]) + (c[0] - b[0]) * (a[2] - c[2]);
            if (std::abs(denominator) < 0.000001)
                continue;
            const auto low = [&](size_t axis) { return Math::min(a[axis], Math::min(b[axis], c[axis])); };
            const auto high = [&](size_t axis) { return Math::max(a[axis], Math::max(b[axis], c[axis])); };
            const int64_t min_x = cell(std::ceil((low(0) + half) / step_m));
            const int64_t max_x = cell(std::floor((high(0) + half) / step_m));
            const int64_t min_z = cell(std::ceil((low(2) + half) / step_m));
            const int64_t max_z = cell(std::floor((high(2) + half) / step_m));
            for (int64_t z = min_z; z <= max_z; ++z)
                for (int64_t x = min_x; x <= max_x; ++x)
                {
                    const double px = static_cast<double>(x) * step_m - half;
                    const double pz = static_cast<double>(z) * step_m - half;
                    const double u = ((b[2] - c[2]) * (px - c[0]) + (c[0] - b[0]) * (pz - c[2])) / denominator;
                    const double v = ((c[2] - a[2]) * (px - c[0]) + (a[0] - c[0]) * (pz - c[2])) / denominator;
                    if (u >= -0.00001 && v >= -0.00001 && u + v <= 1.00001)
                    {
                        const double height = u * a[1] + v * b[1] + (1.0 - u - v) * c[1];
                        float &held = out[z * size + x];
                        held = static_cast<float>(Math::max(double{held}, height));
                    }
                }
        }
    }
    return result;
}

godot::PackedFloat32Array OceanCoastKernels::over_rocks(const godot::PackedFloat32Array &land,
                                                        const godot::PackedFloat32Array &rocks,
                                                        int64_t size,
                                                        double domain_m,
                                                        const godot::PackedFloat32Array &xs,
                                                        const godot::PackedFloat32Array &zs,
                                                        double footprint_m) const
{
    godot::PackedFloat32Array result = land;
    if (size < 2 || land.size() != xs.size() * zs.size() || rocks.size() != size * size)
        return result;
    float *out = result.ptrw();
    const float *held = rocks.ptr();
    const double radius = footprint_m * static_cast<double>(size - 1) / domain_m;
    const Vector2 middle = Vector2(1.0F, 1.0F) * 0.5F;
    for (int64_t z = 0; z < zs.size(); ++z)
        for (int64_t x = 0; x < xs.size(); ++x, ++out)
        {
            const Vector2 uv = (Vector2(xs[x], zs[z]) / static_cast<float>(domain_m) + middle) * static_cast<float>(size - 1);
            const int64_t min_x = Math::max(static_cast<int64_t>(std::ceil(double{uv.x} - radius)), int64_t{0});
            const int64_t max_x = Math::min(static_cast<int64_t>(std::floor(double{uv.x} + radius)), size - 1);
            const int64_t min_z = Math::max(static_cast<int64_t>(std::ceil(double{uv.y} - radius)), int64_t{0});
            const int64_t max_z = Math::min(static_cast<int64_t>(std::floor(double{uv.y} + radius)), size - 1);
            for (int64_t j = min_z; j <= max_z; ++j)
                for (int64_t i = min_x; i <= max_x; ++i)
                    if (held[j * size + i] > -999.0F)
                        *out = Math::max(*out, held[j * size + i]);
        }
    return result;
}

} // namespace pp
