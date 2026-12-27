#include "ocean_coast_kernels.hpp"

#include <cmath>
#include <vector>

#include <godot_cpp/core/math.hpp>
#include <godot_cpp/variant/packed_int32_array.hpp>
#include <godot_cpp/variant/packed_vector4_array.hpp>
#include <godot_cpp/variant/vector2.hpp>
#include <godot_cpp/variant/vector2i.hpp>

namespace pp
{

namespace
{

namespace Math = godot::Math;
using godot::Vector2;
using Field = std::vector<float>;
using Headings = std::vector<Vector2>;
using Cells = std::vector<int32_t>;

constexpr double tau = 6.2831853071795864769252867666;
constexpr double pi = 3.1415926535897932384626433833;

size_t at(int64_t index)
{
    return static_cast<size_t>(index);
}

double read(const Field &field, int64_t index)
{
    return field[at(index)];
}

void write(Field &field, int64_t index, double value)
{
    field[at(index)] = static_cast<float>(value);
}

Field field_of(int64_t size)
{
    return Field(at(size), 0.0F);
}

// The numbers of OceanDrawnWaves and OceanSurfConfig, and the solvers over their square map.
struct Waves
{
    explicit Waves(const godot::Dictionary &state)
        : n(state["cells"]), domain_m(state["domain_m"]), far_scale(state["far_scale"]), far_join_m(state["far_join_m"]),
          uprush_m(state["uprush_m"]), slender_share(state["slender_share"]), shelter_blur_m(state["shelter_blur_m"]),
          crossing_fade_m(state["crossing_fade_m"]), stem_m(state["stem_m"]), goda_a(state["goda_a"]),
          goda_slope(state["goda_slope"]), goda_max_slope(state["goda_max_slope"]), slope_reach(state["slope_reach_cells"]),
          ray_memory_m(state["ray_memory_m"]), landed_share(state["landed_share"]), rise_share(state["rise_share"]),
          fall_share(state["fall_share"]), decay(state["decay"]), stable_height(state["stable_height"]),
          aside_share(state["aside_share"]), peel_share(state["peel_share"]), lane_sweeps(state["lane_sweeps"]),
          max_impacts(state["max_impacts"]), impact_lead(state["impact_lead_m"]),
          eikonal_passes(state["eikonal_passes"]), sea_directions(state["sea_directions"]), sea_jobs(state["sea_jobs"]),
          sea_half_rad(state["sea_half_rad"]), period_s(state["period_s"]), speed_factor(state["speed_factor"]),
          speed_offset_m(state["speed_depth_offset_m"]), height_m(state["height_m"]), small_every(state["small_every"]),
          small_height_m(state["small_height_m"]), spreading_s(state["spreading_s"]), broken(state["broken_height_per_depth"]),
          handover_deep_m(state["handover_deep_m"]), heading(state["heading"]), crossing_rad(state["crossing_rad"]),
          ray_bounds(state["ray_bounds"]), lane_levels(state["lane_levels"]), count(n * n)
    {
    }

    int64_t n;
    double domain_m;
    int64_t far_scale;
    double far_join_m, uprush_m, slender_share, shelter_blur_m, crossing_fade_m, stem_m;
    double goda_a, goda_slope, goda_max_slope;
    int64_t slope_reach;
    double ray_memory_m, landed_share, rise_share, fall_share, decay, stable_height, aside_share, peel_share;
    int64_t lane_sweeps, max_impacts, impact_lead;
    int64_t eikonal_passes, sea_directions, sea_jobs;
    double sea_half_rad;
    double period_s, speed_factor, speed_offset_m, height_m;
    int64_t small_every;
    double small_height_m, spreading_s, broken, handover_deep_m;
    Vector2 heading, crossing_rad, ray_bounds;
    godot::PackedInt32Array lane_levels;
    int64_t count;

    // Every level of the lanes keeps two cells a side, and the wide map starts on a whole cell.
    [[nodiscard]] bool usable() const
    {
        if (n < 8 || far_scale < 1 || n % far_scale != 0 || sea_jobs < 1 || sea_directions < 1 || lane_levels.is_empty())
            return false;
        for (const int32_t level : lane_levels)
            if (level < 1 || n / level < 2)
                return false;
        return true;
    }

    // Linear dispersion after Fenton and McKee 1990: OceanSurfConfig.speed_m_s() and drawn_speed() of the shaders.
    [[nodiscard]] double speed(double depth_m) const
    {
        const double depth = Math::max(depth_m, 0.0) + speed_offset_m;
        const double x = tau / period_s * std::sqrt(depth / 9.81);
        return speed_factor * std::sqrt(9.81 * depth) / (1.0 + 0.21 * x * x * x);
    }

    // Energy of the sea that travels `angle` off its main heading, over that of the main heading:
    // cos^2s(angle / 2) of Mitsuyasu (Goda 2010).
    [[nodiscard]] double spreading(double angle) const { return std::pow(std::cos(0.5 * angle), 2.0 * spreading_s); }

    [[nodiscard]] double sea_angle(int64_t direction) const
    {
        return sea_half_rad * ((static_cast<double>(direction) + 0.5) / static_cast<double>(sea_directions) * 2.0 - 1.0);
    }

    // Every inner cell, in the order of one of the four diagonal sweeps.
    template <typename Visit>
    void sweep(int64_t pass, Visit visit) const
    {
        const bool z_back = (pass & 2) != 0;
        const bool x_back = (pass & 1) != 0;
        for (int64_t i = 1; i < n - 1; ++i)
        {
            const int64_t z = z_back ? n - 1 - i : i;
            for (int64_t j = 1; j < n - 1; ++j)
                visit(z * n + (x_back ? n - 1 - j : j));
        }
    }

    [[nodiscard]] Vector2 gradient(const Field &field, int64_t x, int64_t z) const
    {
        const int64_t index = Math::clamp(z, int64_t{1}, n - 2) * n + Math::clamp(x, int64_t{1}, n - 2);
        return {static_cast<float>(read(field, index + 1) - read(field, index - 1)),
                static_cast<float>(read(field, index + n) - read(field, index - n))};
    }

    [[nodiscard]] Headings headings_of(const Field &time) const
    {
        Headings headings(at(count));
        for (int64_t z = 0; z < n; ++z)
            for (int64_t x = 0; x < n; ++x)
                headings[at(z * n + x)] = gradient(time, x, z).normalized();
        return headings;
    }

    // Fast sweeping of |grad tau| = 1/c with a plane wave on the upwind edges; `slowness` is the time across one cell.
    [[nodiscard]] Field eikonal(const Field &slowness, double cell, double origin, double offshore) const
    {
        const int64_t wide = n + 2;
        Field time(at(wide * wide), 1.0e9F);
        std::vector<char> fixed(at(count), 0);
        const double ray_x = heading.x;
        const double ray_y = heading.y;
        for (int64_t z = 0; z < n; ++z)
            for (int64_t x = 0; x < n; ++x)
                if ((x == 0 && ray_x > 1.0e-6) || (x == n - 1 && ray_x < -1.0e-6) || (z == 0 && ray_y > 1.0e-6)
                    || (z == n - 1 && ray_y < -1.0e-6))
                {
                    fixed[at(z * n + x)] = 1;
                    write(time, (z + 1) * wide + x + 1,
                          (ray_x * (origin + static_cast<double>(x) * cell) + ray_y * (origin + static_cast<double>(z) * cell))
                              / offshore);
                }
        for (int64_t pass = 0; pass < eikonal_passes; ++pass)
            for (int64_t order = 0; order < 4; ++order)
                for (int64_t i = 0; i < n; ++i)
                {
                    const int64_t z = (order & 2) == 0 ? i : n - 1 - i;
                    for (int64_t j = 0; j < n; ++j)
                    {
                        const int64_t x = (order & 1) == 0 ? j : n - 1 - j;
                        const int64_t source = z * n + x;
                        if (fixed[at(source)] != 0)
                            continue;
                        const int64_t here = (z + 1) * wide + x + 1;
                        const double a = Math::min(read(time, here - 1), read(time, here + 1));
                        const double b = Math::min(read(time, here - wide), read(time, here + wide));
                        const double s = read(slowness, source);
                        const double difference = a - b;
                        const double value = std::abs(difference) < s
                                                 ? 0.5 * (a + b + std::sqrt(2.0 * s * s - difference * difference))
                                                 : Math::min(a, b) + s;
                        if (value < read(time, here))
                            write(time, here, value);
                    }
                }
        Field result = field_of(count);
        for (int64_t z = 0; z < n; ++z)
            for (int64_t x = 0; x < n; ++x)
                result[at(z * n + x)] = time[at((z + 1) * wide + x + 1)];
        return result;
    }

    [[nodiscard]] Field seen_from(const Field &open, const Vector2 &ray) const
    {
        const double ray_x = ray.x;
        const double ray_y = ray.y;
        const double weight_x = std::abs(ray_x) / (std::abs(ray_x) + std::abs(ray_y));
        const int64_t step_x = ray_x >= 0.0 ? 1 : -1;
        const int64_t step_z = ray_y >= 0.0 ? 1 : -1;
        Field visible = open;
        for (int64_t i = 0; i < n; ++i)
        {
            const int64_t z = step_z > 0 ? i : n - 1 - i;
            for (int64_t j = 0; j < n; ++j)
            {
                const int64_t x = step_x > 0 ? j : n - 1 - j;
                const int64_t left = x - step_x;
                const int64_t back = z - step_z;
                const double a = left >= 0 && left < n ? read(visible, z * n + left) : 1.0;
                const double b = back >= 0 && back < n ? read(visible, back * n + x) : 1.0;
                write(visible, z * n + x, Math::min(read(open, z * n + x), Math::lerp(b, a, weight_x)));
            }
        }
        return visible;
    }

    // Share of the energy of a directional sea that reaches each place past the land. `open` is the share of water.
    [[nodiscard]] Field exposure(const Field &open) const
    {
        double total = 0.0;
        for (int64_t direction = 0; direction < sea_directions; ++direction)
            total += spreading(sea_angle(direction));
        Field energy;
        for (int64_t job = 0; job < sea_jobs; ++job)
        {
            Field sum = field_of(count);
            for (int64_t direction = job; direction < sea_directions; direction += sea_jobs)
            {
                const double share = spreading(sea_angle(direction)) / total;
                const Field visible = seen_from(open, heading.rotated(static_cast<float>(sea_angle(direction))));
                for (int64_t index = 0; index < count; ++index)
                    write(sum, index, read(sum, index) + share * read(visible, index));
            }
            if (job == 0)
                energy = std::move(sum);
            else
                for (int64_t index = 0; index < count; ++index)
                    write(energy, index, read(energy, index) + read(sum, index));
        }
        return energy;
    }

    // Three running-sum box passes per axis, approximating a Gaussian.
    [[nodiscard]] Field blur(const Field &field, double sigma_cells) const
    {
        const int64_t reach = Math::max(
            static_cast<int64_t>(std::round((std::sqrt(1.0 + 4.0 * sigma_cells * sigma_cells) - 1.0) * 0.5)), int64_t{1});
        const double norm = 1.0 / static_cast<double>(2 * reach + 1);
        Field source = field;
        for (int64_t axis = 0; axis < 2; ++axis)
        {
            const int64_t stride = axis == 0 ? 1 : n;
            const int64_t line_stride = axis == 0 ? n : 1;
            for (int64_t pass = 0; pass < 3; ++pass)
            {
                Field target = field_of(count);
                for (int64_t line = 0; line < n; ++line)
                {
                    const int64_t start = line * line_stride;
                    const int64_t last = start + (n - 1) * stride;
                    double sum = 0.0;
                    for (int64_t offset = -reach; offset <= reach; ++offset)
                        sum += read(source, start + Math::clamp(offset, int64_t{0}, n - 1) * stride);
                    for (int64_t i = 0; i < n; ++i)
                    {
                        write(target, start + i * stride, sum * norm);
                        sum += read(source, Math::min(start + (i + reach + 1) * stride, last))
                               - read(source, Math::max(start + (i - reach) * stride, start));
                    }
                }
                source = std::move(target);
            }
        }
        return source;
    }

    // Lets each peak of the field fall off by `falloff` a cell around it.
    void spread(Field &field, double falloff) const
    {
        const double across = falloff * std::sqrt(2.0);
        for (int64_t z = 1; z < n - 1; ++z)
            for (int64_t x = 1; x < n - 1; ++x)
            {
                const int64_t i = z * n + x;
                write(field, i,
                      Math::max(read(field, i),
                                Math::max(Math::max(read(field, i - 1), read(field, i - n)) - falloff,
                                          Math::max(read(field, i - n - 1), read(field, i - n + 1)) - across)));
            }
        for (int64_t z = n - 2; z > 0; --z)
            for (int64_t x = n - 2; x > 0; --x)
            {
                const int64_t i = z * n + x;
                write(field, i,
                      Math::max(read(field, i),
                                Math::max(Math::max(read(field, i + 1), read(field, i + n)) - falloff,
                                          Math::max(read(field, i + n + 1), read(field, i + n - 1)) - across)));
            }
    }

    [[nodiscard]] std::vector<char> mask(const Cells &solids) const
    {
        std::vector<char> solid(at(count), 0);
        for (const int32_t index : solids)
            solid[at(index)] = 1;
        return solid;
    }

    // Rounds the kink of the fronts where the two halves of a wave bent by a shoal meet again (Miles 1977).
    void join_fronts(Field &time, const Field &depth, const Cells &walls, double cell) const
    {
        const std::vector<char> solid = mask(walls);
        Field stem = field_of(count);
        for (int64_t z = 2; z < n - 2; ++z)
            for (int64_t x = 2; x < n - 2; ++x)
            {
                const int64_t i = z * n + x;
                if (read(depth, i) < 0.5 || solid[at(i - 2)] + solid[at(i + 2)] + solid[at(i - 2 * n)] + solid[at(i + 2 * n)] > 0)
                    continue;
                const double turn = Math::max(
                    std::abs(double{gradient(time, x - 1, z).angle_to(gradient(time, x + 1, z))}),
                    std::abs(double{gradient(time, x, z - 1).angle_to(gradient(time, x, z + 1))}));
                if (turn > double{crossing_rad.x} * 2.0 && 0.5 * turn < std::sqrt(3.0 * height_m / read(depth, i)))
                    stem[at(i)] = 1.0F;
            }
        spread(stem, cell / stem_m);
        const Field smooth = blur(time, 0.5 * stem_m / cell);
        for (int64_t i = 0; i < count; ++i)
            if (stem[at(i)] > 0.0F)
            {
                const double border = static_cast<double>(border_cells(i % n, i / n)) * cell;
                write(time, i,
                      Math::lerp(read(time, i), read(smooth, i),
                                 Math::smoothstep(0.0, 0.6, read(stem, i)) * Math::smoothstep(4.0, stem_m, border)));
            }
    }

    [[nodiscard]] int64_t border_cells(int64_t x, int64_t z) const
    {
        return Math::min(Math::min(x, z), Math::min(n - 1 - x, n - 1 - z));
    }

    // 1 where the heading jumps between two places of open water, falling to 0 around them.
    [[nodiscard]] Field find_crossings(const Headings &headings, const Cells &solids, double cell) const
    {
        const std::vector<char> solid = mask(solids);
        Field crossing = field_of(count);
        for (int64_t z = 1; z < n - 1; ++z)
            for (int64_t x = 1; x < n - 1; ++x)
            {
                const int64_t i = z * n + x;
                if (solid[at(i)] + solid[at(i - 1)] + solid[at(i + 1)] + solid[at(i - n)] + solid[at(i + n)] > 0)
                    continue;
                const double turn = Math::max(std::abs(double{headings[at(i)].angle_to(headings[at(i + 1)])}),
                                              std::abs(double{headings[at(i)].angle_to(headings[at(i + n)])}));
                write(crossing, i, Math::smoothstep(double{crossing_rad.x}, double{crossing_rad.y}, turn / std::sqrt(cell)));
            }
        spread(crossing, cell / crossing_fade_m);
        return crossing;
    }

    // Cells of the solids too wide for a wave to pass as if they were not there.
    [[nodiscard]] Cells find_wide(const Cells &solids, const Field &depth, double cell) const
    {
        std::vector<char> left = mask(solids);
        Cells wide;
        const int64_t steps[4] = {-1, 1, -n, n};
        for (const int32_t start : solids)
        {
            if (left[at(start)] == 0)
                continue;
            left[at(start)] = 0;
            Cells body{start};
            int64_t low_x = n;
            int64_t low_z = n;
            int64_t high_x = 0;
            int64_t high_z = 0;
            double deepest = 0.0;
            for (size_t next = 0; next < body.size(); ++next)
            {
                const int64_t index = body[next];
                low_x = Math::min(low_x, index % n);
                low_z = Math::min(low_z, index / n);
                high_x = Math::max(high_x, index % n);
                high_z = Math::max(high_z, index / n);
                deepest = Math::max(deepest, read(depth, index));
                for (const int64_t step : steps)
                    if (index + step >= 0 && index + step < count && left[at(index + step)] != 0)
                    {
                        left[at(index + step)] = 0;
                        body.push_back(static_cast<int32_t>(index + step));
                    }
            }
            const double width = static_cast<double>(Math::max(high_x - low_x, high_z - low_z) + 1) * cell;
            if (width > slender_share * speed(deepest) * period_s)
                wide.insert(wide.end(), body.begin(), body.end());
        }
        return wide;
    }

    // Inside a rock the arrival goes on from its shore, so fronts are not pinched against it.
    void fill_solids(Field &time, const Cells &solids, const Field &depth, double cell) const
    {
        for (const int32_t index : solids)
            time[at(index)] = 1.0e9F;
        for (int pass = 0; pass < 12; ++pass)
            for (const int32_t solid : solids)
            {
                const int64_t i = solid;
                const double nearest = Math::min(Math::min(read(time, i - 1), read(time, i + 1)),
                                                 Math::min(read(time, i - n), read(time, i + n)));
                write(time, i, Math::min(read(time, i), nearest + cell / speed(read(depth, i))));
            }
    }

    // Height of the swell over that of the open sea: the root of the energy that finds its way here.
    // By Snell's law a bed turns a front by acos(speed / speed offshore) at most, towards the shore only: bent
    // further, around land, a front only carries what the sea sends that far off its heading.
    [[nodiscard]] Field open_share(const Field &water, const Field &depth, const Headings &headings, const Field &crossing,
                                   double cell) const
    {
        Field open = exposure(water);
        if (cell < shelter_blur_m)
            open = blur(open, shelter_blur_m / cell);
        const double offshore = speed(read(depth, count / 2));
        Field bend = field_of(count);
        for (int64_t i = 0; i < count; ++i)
        {
            const Vector2 uphill = -gradient(depth, i % n, i / n);
            write(bend, i,
                  Math::acos(Math::min(speed(read(depth, i)) / offshore, 1.0))
                      * Math::smoothstep(0.0, 0.5, double{headings[at(i)].dot(uphill.normalized())}));
        }
        // A wave feels the bed over a good part of its length.
        bend = blur(bend, 0.25 * offshore * period_s / cell);
        for (int64_t i = 0; i < count; ++i)
        {
            const double turned = std::abs(double{headings[at(i)].angle_to(heading)}) - read(bend, i);
            write(open, i,
                  std::sqrt(Math::clamp(read(open, i) * spreading(Math::max(turned, 0.0)), 0.0, 1.0))
                      * (1.0 - Math::smoothstep(0.0, 1.0, read(crossing, i))));
        }
        return open;
    }

    struct Far
    {
        Field time;
        Field open;
        Headings headings;
    };

    [[nodiscard]] int64_t far_first() const { return (n - n / far_scale) / 2; }

    // The same map of the land alone, without rocks, far_scale times as wide and as coarse.
    [[nodiscard]] Far bake_far(Field depth, const Field &near_depth, double offshore, double start_s) const
    {
        const double scale = static_cast<double>(far_scale);
        const double cell = domain_m / static_cast<double>(n) * scale;
        const double origin = 0.5 * cell - 0.5 * domain_m * scale;
        const int64_t first = far_first();
        Field water = field_of(count);
        Field slowness = field_of(count);
        for (int64_t z = 0; z < n; ++z)
            for (int64_t x = 0; x < n; ++x)
            {
                const int64_t i = z * n + x;
                if (Math::min(x, z) >= first && Math::max(x, z) < n - first)
                {
                    depth[at(i)] = 0.0F;
                    for (int64_t row = 0; row < far_scale; ++row)
                    {
                        const int64_t from = ((z - first) * far_scale + row) * n + (x - first) * far_scale;
                        for (int64_t near = from; near < from + far_scale; ++near)
                            write(depth, i, read(depth, i) + read(near_depth, near) / static_cast<double>(far_scale * far_scale));
                    }
                }
                // Dry land alone shelters: a shoal is no reason for less foam.
                write(water, i, Math::smoothstep(-0.3, 0.0, read(depth, i)));
                write(slowness, i, cell / speed(read(depth, i)));
            }
        Far far;
        far.time = eikonal(slowness, cell, origin, offshore);
        for (int64_t i = 0; i < count; ++i)
            write(far.time, i, read(far.time, i) - start_s);
        join_fronts(far.time, depth, {}, cell);
        far.headings = headings_of(far.time);
        far.open = open_share(water, depth, far.headings, find_crossings(far.headings, {}, cell), cell);
        // The uprush carries onto the sand what the sea has beside it.
        Field ashore = far.open;
        spread(ashore, cell / uprush_m);
        for (int64_t i = 0; i < count; ++i)
            write(far.open, i, Math::lerp(read(ashore, i), read(far.open, i), read(water, i)));
        return far;
    }

    // 0 where the near map stands alone, 1 on its border.
    [[nodiscard]] double far_part(int64_t x, int64_t z, double cell) const
    {
        return 1.0 - Math::smoothstep(0.0, far_join_m, static_cast<double>(border_cells(x, z)) * cell);
    }

    [[nodiscard]] double far_at(const Field &field, int64_t x, int64_t z) const
    {
        const double first = static_cast<double>(far_first());
        const double u = (static_cast<double>(x) + 0.5) / static_cast<double>(far_scale) - 0.5 + first;
        const double v = (static_cast<double>(z) + 0.5) / static_cast<double>(far_scale) - 0.5 + first;
        const int64_t i = static_cast<int64_t>(v) * n + static_cast<int64_t>(u);
        return Math::lerp(Math::lerp(read(field, i), read(field, i + 1), Math::fposmod(u, 1.0)),
                          Math::lerp(read(field, i + n), read(field, i + n + 1), Math::fposmod(u, 1.0)),
                          Math::fposmod(v, 1.0));
    }

    [[nodiscard]] static double bilinear(const Field &field, int64_t size, int64_t x, int64_t z, int64_t onto)
    {
        const double ratio = static_cast<double>(size) / static_cast<double>(onto);
        const double u = (static_cast<double>(x) + 0.5) * ratio - 0.5;
        const double v = (static_cast<double>(z) + 0.5) * ratio - 0.5;
        const int64_t x0 = Math::clamp(static_cast<int64_t>(u), int64_t{0}, size - 2);
        const int64_t z0 = Math::clamp(static_cast<int64_t>(v), int64_t{0}, size - 2);
        const int64_t i = z0 * size + x0;
        const double along = u - static_cast<double>(x0);
        return Math::lerp(Math::lerp(read(field, i), read(field, i + 1), along),
                          Math::lerp(read(field, i + size), read(field, i + size + 1), along), v - static_cast<double>(z0));
    }

    // Metres along the crest, everywhere: the coordinate whose gradient is nearest to one metre per metre across
    // the heading. Followed along the rays instead, it stretches where a coast bends them.
    [[nodiscard]] Field solve_lanes(const Headings &headings, const Field &weights, double cell) const
    {
        Field lane;
        int64_t size = 0;
        for (const int32_t step : lane_levels)
        {
            const int64_t level = step;
            const int64_t next = n / level;
            const double stride = cell * static_cast<double>(level);
            Headings along(at(next * next));
            Field weight = field_of(next * next);
            Field start = field_of(next * next);
            for (int64_t z = 0; z < next; ++z)
                for (int64_t x = 0; x < next; ++x)
                {
                    const int64_t i = z * next + x;
                    Vector2 mean;
                    double total = 0.0;
                    for (int64_t dz = 0; dz < level; ++dz)
                        for (int64_t dx = 0; dx < level; ++dx)
                        {
                            const int64_t fine = (z * level + dz) * n + x * level + dx;
                            mean += headings[at(fine)] * weights[at(fine)];
                            total += read(weights, fine);
                        }
                    along[at(i)] = mean.orthogonal().normalized() * static_cast<float>(-stride);
                    write(weight, i, total);
                    write(start, i, size == 0 ? (static_cast<double>(z) + 0.5) * stride - domain_m * 0.5 : bilinear(lane, size, x, z, next));
                }
            lane = std::move(start);
            size = next;
            for (int64_t sweep_index = 0; sweep_index < lane_sweeps; ++sweep_index)
                for (int64_t z = 1; z < size - 1; ++z)
                    for (int64_t x = 1; x < size - 1; ++x)
                    {
                        const int64_t i = z * size + x;
                        const double here_w = read(weight, i);
                        const double east = here_w + read(weight, i + 1);
                        const double west = here_w + read(weight, i - 1);
                        const double south = here_w + read(weight, i + size);
                        const double north = here_w + read(weight, i - size);
                        const double along_x = along[at(i)].x;
                        const double along_y = along[at(i)].y;
                        const double fit = (east * (read(lane, i + 1) - 0.5 * (along_x + double{along[at(i + 1)].x}))
                                            + west * (read(lane, i - 1) + 0.5 * (along_x + double{along[at(i - 1)].x}))
                                            + south * (read(lane, i + size) - 0.5 * (along_y + double{along[at(i + size)].y}))
                                            + north * (read(lane, i - size) + 0.5 * (along_y + double{along[at(i - size)].y})))
                                           / (east + west + south + north);
                        write(lane, i, read(lane, i) + 1.6 * (fit - read(lane, i)));
                    }
        }
        Field result = field_of(count);
        for (int64_t z = 0; z < n; ++z)
            for (int64_t x = 0; x < n; ++x)
                write(result, z * n + x, bilinear(lane, size, x, z, n));
        return result;
    }

    // Height of a swell here over its height in the deepest water: linear shoaling at constant energy flux.
    [[nodiscard]] double shoaling(double depth_m) const
    {
        const double omega = tau / period_s;
        const double deep_k = omega * omega / 9.81;
        double k = deep_k;
        for (int i = 0; i < 30; ++i)
            k = 0.5 * (k + deep_k / std::tanh(k * depth_m));
        const double kd = k * depth_m;
        const double group_speed = 0.5 * (1.0 + 2.0 * kd / std::sinh(Math::min(2.0 * kd, 60.0))) * omega / k;
        return std::sqrt(9.81 / (2.0 * omega) / group_speed);
    }

    [[nodiscard]] double goda_height(double depth_m, double slope) const
    {
        const double deep_length = 9.81 * period_s * period_s / tau;
        return goda_a * deep_length
               * (1.0
                  - std::exp(-1.5 * pi * depth_m / deep_length
                             * (1.0 + goda_slope * std::pow(Math::clamp(slope, 0.0, goda_max_slope), 4.0 / 3.0))));
    }

    // Upwind neighbours of a cell and how much later it is reached than each.
    struct Upwind
    {
        int64_t side_x, side_z;
        double late_x, late_z, total;
    };

    [[nodiscard]] Upwind upwind(const Field &time, int64_t i) const
    {
        const int64_t side_x = time[at(i - 1)] < time[at(i + 1)] ? i - 1 : i + 1;
        const int64_t side_z = time[at(i - n)] < time[at(i + n)] ? i - n : i + n;
        const double late_x = Math::max(read(time, i) - read(time, side_x), 0.0);
        const double late_z = Math::max(read(time, i) - read(time, side_z), 0.0);
        return {side_x, side_z, late_x, late_z, late_x + late_z};
    }

    // Swell height of every cell over that of the open sea.
    [[nodiscard]] Field solve_swell(const Field &time, const Field &depth, const Headings &headings, const Field &crossing) const
    {
        const double cell = domain_m / static_cast<double>(n);
        Field table = field_of(256);
        for (int64_t step = 0; step < 256; ++step)
            write(table, step, shoaling(Math::max(static_cast<double>(step) * 0.1, 0.3)));
        const double open_sea = shoaling(read(depth, count / 2));
        Field gathered = field_of(count);
        for (int64_t pass = 0; pass < 4; ++pass)
            sweep(pass, [&](int64_t i) {
                const Upwind from = upwind(time, i);
                if (from.total < 1.0e-9)
                    return;
                double widening = (double{headings[at(i + 1)].x} - double{headings[at(i - 1)].x} + double{headings[at(i + n)].y}
                                   - double{headings[at(i - n)].y})
                                  * 0.5 / cell;
                widening = Math::clamp(widening, -0.03, 0.03) * (1.0 - read(crossing, i));
                const double along =
                    cell / Math::max(std::abs(double{headings[at(i)].x}) + std::abs(double{headings[at(i)].y}), 1.0);
                write(gathered, i,
                      (read(gathered, from.side_x) * from.late_x + read(gathered, from.side_z) * from.late_z) / from.total
                              * std::exp(-along / ray_memory_m)
                          - 0.5 * widening * along);
            });
        Field swell = field_of(count);
        for (int64_t i = 0; i < count; ++i)
            write(swell, i,
                  read(table, Math::clamp(static_cast<int64_t>(read(depth, i) * 10.0), int64_t{0}, int64_t{255})) / open_sea
                      * Math::clamp(std::exp(read(gathered, i)), double{ray_bounds.x}, double{ray_bounds.y}));
        return swell;
    }

    // Lowers the stage so that it never drops faster than `rates` (above, below onset) towards the coast,
    // nor faster than aside_share along the crest.
    void rise_in_time(Field &stage, const Field &time, const Field &depth, double onset, double landed, const Vector2 &rates) const
    {
        const double cell = domain_m / static_cast<double>(n);
        const double aside = aside_share / onset * cell;
        const int64_t beside[4] = {-1, 1, -n, n};
        const double above = rates.x;
        const double below = rates.y;
        for (int64_t pass = 0; pass < 4; ++pass)
            sweep(pass, [&](int64_t i) {
                double most = read(stage, i);
                if (most <= landed)
                    return;
                const double here = read(time, i);
                const double cell_s = cell / speed(read(depth, i));
                const int64_t side_x = time[at(i + 1)] > time[at(i - 1)] ? i + 1 : i - 1;
                const int64_t side_z = time[at(i + n)] > time[at(i - n)] ? i + n : i - n;
                const double ahead_x = Math::max(read(time, side_x) - here, 0.0);
                const double ahead_z = Math::max(read(time, side_z) - here, 0.0);
                const double total = ahead_x + ahead_z;
                if (total > 1.0e-9)
                {
                    const double later =
                        Math::max((read(stage, side_x) * ahead_x + read(stage, side_z) * ahead_z) / total, landed);
                    if (later < most)
                        most = Math::min(most, later * std::exp((later >= onset ? above : below) * (ahead_x * ahead_x + ahead_z * ahead_z) / total));
                }
                for (const int64_t step : beside)
                {
                    const double next = Math::max(read(stage, i + step), landed);
                    if (next >= most)
                        continue;
                    const double along = (read(time, i + step) - here) / cell_s;
                    if (along < -0.7)
                        continue;
                    most = Math::min(most, next * std::exp((next >= onset ? above : below) * std::abs(along) * cell_s
                                                           + aside * std::sqrt(Math::max(1.0 - along * along, 0.0))));
                }
                write(stage, i, most);
            });
    }

    // The highest wave each place can carry, in metres of open sea swell: a wave higher than that breaks.
    // Only the pace is ours: a lip falls in the time of a fall on any slope and has landed where the solver
    // takes the wave, then the wave shrinks with the bed.
    [[nodiscard]] Field solve_limit(const Field &time, const Field &depth, const Headings &headings, const Field &swell,
                                    double onset) const
    {
        const double landed = landed_share * peel_share * onset;
        const double fall_s = std::sqrt(2.0 * onset / 9.81);
        const double fall = fall_share / fall_s;
        const Vector2 rates{static_cast<float>(rise_share / fall_s), static_cast<float>(fall)};
        const double run = 2.0 * static_cast<double>(slope_reach) * domain_m / static_cast<double>(n);
        Field stage = field_of(count);
        for (int64_t z = 0; z < n; ++z)
            for (int64_t x = 0; x < n; ++x)
            {
                const int64_t i = z * n + x;
                const Vector2 reach = (headings[at(i)] * static_cast<float>(slope_reach)).round();
                const auto reach_x = static_cast<int64_t>(reach.x);
                const auto reach_z = static_cast<int64_t>(reach.y);
                const int64_t ahead = Math::clamp(z + reach_z, int64_t{0}, n - 1) * n + Math::clamp(x + reach_x, int64_t{0}, n - 1);
                const int64_t behind = Math::clamp(z - reach_z, int64_t{0}, n - 1) * n + Math::clamp(x - reach_x, int64_t{0}, n - 1);
                const double slope = (read(depth, behind) - Math::max(read(depth, ahead), 0.0)) / run;
                write(stage, i, goda_height(Math::max(read(depth, i), 0.0), slope) / read(swell, i));
                if (read(depth, i) < handover_deep_m)
                    write(stage, i, Math::min(read(stage, i), landed));
            }
        rise_in_time(stage, time, depth, onset, landed, rates);
        for (int64_t pass = 0; pass < 4; ++pass)
            sweep(pass, [&](int64_t i) {
                const Upwind from = upwind(time, i);
                if (from.total < 1.0e-9)
                    return;
                const double before = (read(stage, from.side_x) * from.late_x + read(stage, from.side_z) * from.late_z) / from.total;
                if (Math::min(before, read(stage, i)) > onset)
                    return;
                // Time from the upwind face of the cell, along the ray.
                const double late = (from.late_x * from.late_x + from.late_z * from.late_z) / from.total;
                if (before > landed)
                {
                    write(stage, i, Math::min(read(stage, i), Math::min(before, onset) * std::exp(-fall * late)));
                    return;
                }
                // Past a shoal a broken wave does not stand up again.
                const double share = broken * read(swell, i);
                const double water = Math::max(read(depth, i), 0.1);
                const double stable = std::pow(stable_height * water, 2.0);
                double height = std::pow(before * share, 2.0);
                if (height > stable)
                    height = stable + (height - stable) * std::exp(-decay * late * speed(water) / water);
                write(stage, i, std::sqrt(height) / share);
            });
        rise_in_time(stage, time, depth, onset, landed, rates);
        // The sweeps leave out the border, which stands for all the sea beyond it.
        for (int64_t i = 0; i < n; ++i)
        {
            stage[at(i)] = stage[at(i + n)];
            stage[at((n - 1) * n + i)] = stage[at((n - 2) * n + i)];
        }
        for (int64_t i = 0; i < n; ++i)
        {
            stage[at(i * n)] = stage[at(i * n + 1)];
            stage[at((i + 1) * n - 1)] = stage[at((i + 1) * n - 2)];
        }
        return stage;
    }
};

Field depth_of(const godot::PackedFloat32Array &bed)
{
    Field depth(at(bed.size()));
    const float *heights = bed.ptr();
    for (size_t i = 0; i < depth.size(); ++i)
        depth[i] = -heights[i];
    return depth;
}

} // namespace

godot::Dictionary OceanCoastKernels::waves(const godot::PackedFloat32Array &bed,
                                           const godot::PackedFloat32Array &solid,
                                           const godot::PackedFloat32Array &far_bed,
                                           const godot::Dictionary &state) const
{
    const Waves w(state);
    const int64_t n = w.n;
    if (!w.usable() || bed.size() != w.count || solid.size() != w.count || far_bed.size() != w.count)
        return {};
    const double cell = w.domain_m / static_cast<double>(n);
    const double origin = 0.5 * cell - w.domain_m * 0.5;
    const Field depth = depth_of(bed);
    const Field over_rock = depth_of(solid);
    Field water = field_of(w.count);
    Field slowness = field_of(w.count);
    Cells solids;
    for (int64_t z = 0; z < n; ++z)
        for (int64_t x = 0; x < n; ++x)
        {
            const int64_t i = z * n + x;
            write(slowness, i, cell / w.speed(read(depth, i)));
            // A rock out of the water is walked around, not crossed.
            double open_depth = read(depth, i);
            if (read(depth, i) > 0.3 && read(over_rock, i) < -0.2 && w.border_cells(x, z) > 0)
            {
                solids.push_back(static_cast<int32_t>(i));
                open_depth = read(over_rock, i);
            }
            write(water, i, Math::smoothstep(-0.3, 0.8, open_depth));
        }
    const Cells walls = w.find_wide(solids, depth, cell);
    for (const int32_t index : walls)
        write(slowness, index, read(slowness, index) * 1000.0);
    const double offshore = w.speed(read(depth, w.count / 2));
    const Waves::Far far = w.bake_far(depth_of(far_bed), depth, offshore, origin / offshore);
    Field time = w.eikonal(slowness, cell, origin, offshore);
    w.fill_solids(time, walls, depth, cell);
    for (int64_t z = 0; z < n; ++z)
        for (int64_t x = 0; x < n; ++x)
        {
            const int64_t i = z * n + x;
            write(time, i, Math::lerp(read(time, i) - origin / offshore, w.far_at(far.time, x, z), w.far_part(x, z, cell)));
        }
    w.join_fronts(time, depth, walls, cell);
    const Headings headings = w.headings_of(time);
    const Field crossing = w.find_crossings(headings, walls, cell);
    Field open = w.open_share(water, depth, headings, crossing, cell);
    Field weights = field_of(w.count);
    for (int64_t z = 0; z < n; ++z)
        for (int64_t x = 0; x < n; ++x)
        {
            const int64_t i = z * n + x;
            write(open, i, Math::lerp(read(open, i), w.far_at(far.open, x, z), w.far_part(x, z, cell)));
            // Exact where waves break, loose in the shelter of the land and offshore.
            write(weights, i,
                  0.02
                      + read(open, i) * Math::smoothstep(0.0, 0.5, read(depth, i))
                            * (1.0 - 0.9 * Math::smoothstep(5.0, 8.0, read(depth, i))));
        }
    const Field lane = w.solve_lanes(headings, weights, cell);
    const Field swell = w.solve_swell(time, depth, headings, crossing);
    const Field limit = w.solve_limit(time, depth, headings, swell, w.height_m);
    const Field small_limit = w.small_every == 0 ? limit : w.solve_limit(time, depth, headings, swell, w.small_height_m);

    godot::PackedFloat32Array travel;
    travel.resize(w.count * 12);
    float *texels = travel.ptrw();
    for (int64_t z = 0; z < n; ++z)
        for (int64_t x = 0; x < n; ++x)
        {
            const size_t i = at(z * n + x);
            const size_t j = at((z * n * 3 + x) * 4);
            const size_t block = at(n * 4);
            const float near_texel[4] = {time[i], depth[i], headings[i].x, headings[i].y};
            const float limit_texel[4] = {lane[i], open[i], limit[i], swell[i]};
            const float far_texel[4] = {small_limit[i], far.open[i], far.time[i], far.headings[i].y};
            for (size_t c = 0; c < 4; ++c)
            {
                texels[j + c] = near_texel[c];
                texels[j + block + c] = limit_texel[c];
                texels[j + 2 * block + c] = far_texel[c];
            }
        }

    // Seaward faces of the rocks, evenly thinned out.
    const std::vector<char> inside = w.mask(solids);
    Cells faces;
    for (const int32_t index : solids)
        if (inside[at(index - 1)] == 0 && read(depth, index - 1) > 0.3 && index % n > w.impact_lead + 1)
            faces.push_back(index - 1);
    const auto face_count = static_cast<int64_t>(faces.size());
    const int64_t kept = Math::min(face_count, w.max_impacts);
    godot::PackedVector4Array impacts;
    godot::PackedFloat32Array arrivals;
    for (int64_t i = 0; i < kept; ++i)
    {
        const int64_t index = faces[at(i * face_count / kept)];
        const int64_t out = index - w.impact_lead;
        impacts.push_back({static_cast<float>(origin + static_cast<double>(index % n) * cell),
                           static_cast<float>(origin + static_cast<double>(index / n) * cell), lane[at(out)], open[at(out)]});
        arrivals.push_back(static_cast<float>(read(time, out) + static_cast<double>(w.impact_lead) * cell / w.speed(read(depth, out))));
    }
    godot::Dictionary result;
    result[godot::StringName("travel")] = travel;
    result[godot::StringName("impacts")] = impacts;
    result[godot::StringName("arrivals")] = arrivals;
    return result;
}

} // namespace pp
