#include "ui/moonrise.h"
#include "ui/surface.h"

#include <algorithm>
#include <array>
#include <cmath>
#include <span>

namespace atrium {
namespace {

struct SeaPainter {
    const MoonSeaModel& sea;
    MoonEdge edge;
    float contentW;
    float contentH;
    float direction = edge == MoonEdge::Bottom || edge == MoonEdge::Right ? 1.0f : -1.0f;

    struct SeaSamples {
        int n = 0;
        float len = 0;
        float edgePerp = 0;
        float perpExtent = 0;
        std::array<float, MoonSeaModel::kMaxSamples> fade{};
        std::array<float, MoonSeaModel::kMaxSamples + 1> x{};
        std::array<float, MoonSeaModel::kMaxSamples + 1> perp{};
        std::array<float, MoonSeaModel::kMaxSamples + 1> foam{};
    };

    D2D1_POINT_2F SeaPoint(float along, float perp) const
    {
        if (edge == MoonEdge::Bottom || edge == MoonEdge::Top)
            return D2D1::Point2F(along, perp);
        return D2D1::Point2F(perp, along);
    }

    float SeaSurfacePerp(float h) const
    {
        const float extent = edge == MoonEdge::Bottom || edge == MoonEdge::Top ? contentH : contentW;
        const float base = direction > 0 ? extent - 6.0f : 6.0f;
        return std::clamp(base - direction * h, 0.0f, extent);
    }

    void BuildSeaSamples(SeaSamples& s, float seconds, double now) const
    {
        for (int i = 0; i <= s.n; ++i) {
            const float along = s.len * float(i) / float(s.n);
            const MoonSeaSample sample = sea.Sample(along, seconds, now);
            s.x[i] = std::clamp(sample.x, 0.0f, s.len);
            s.perp[i] = SeaSurfacePerp(sample.height);
            s.foam[i] = sample.foam;
            if (i < s.n)
                s.fade[i] = SeaEdgeFade(s.len * (float(i) + 0.5f) / float(s.n), s.len);
        }
    }

    float SeaEdgeFade(float along, float len) const
    {
        const float fade = std::clamp(sea.Tuning().edgeFade, 0.0f, len * 0.45f);
        if (fade <= 0.01f)
            return 1.0f;
        const float u = std::clamp(std::min(along, len - along) / fade, 0.0f, 1.0f);
        return u * u * (3.0f - 2.0f * u);
    }

    // The interior of each translucent band has one tint. Keep individual
    // segments at the two fading ends, but fill the rest as a single strip.
    void DrawSeaBand(Canvas& c, const SeaSamples& s, float band, D2D1_COLOR_F color) const
    {
        const auto inner = [&](int i) { return SeaPoint(s.x[i], s.perp[i]); };
        const auto outer = [&](int i) {
            if (band == 0)
                return SeaPoint(s.len * float(i) / float(s.n), s.edgePerp);
            return SeaPoint(s.x[i], std::clamp(s.perp[i] + direction * band, 0.0f, s.perpExtent));
        };
        std::array<D2D1_POINT_2F, 2 * (MoonSeaModel::kMaxSamples + 1)> strip{};
        for (int i = 0; i < s.n;) {
            int end = i + 1;
            while (end < s.n && s.fade[end] == s.fade[i] && s.x[end] >= s.x[end - 1] && s.x[end + 1] >= s.x[end])
                ++end;
            size_t count = 0;
            for (int j = i; j <= end; ++j)
                strip[count++] = inner(j);
            for (int j = end; j >= i; --j)
                strip[count++] = outer(j);
            auto tint = color;
            tint.a *= s.fade[i];
            c.Polygon(std::span(strip.data(), count), tint, 0);
            i = end;
        }
    }

    void DrawSeaBands(Canvas& c, const SeaSamples& s) const
    {
        DrawSeaBand(c, s, 0, D2D1::ColorF(0.94f, 0.97f, 1.0f, sea.Tuning().glassOpacity));
        const int contours = std::clamp(sea.Tuning().contours, 0, 3);
        for (int k = 0; k <= contours; ++k)
            DrawSeaBand(c, s, 0.55f + 0.80f * float(k), D2D1::ColorF(0.96f, 0.99f, 1.0f, k == 0 ? 0.30f : 0.145f / float(k)));
    }

    void DrawSeaFoam(Canvas& c, const SeaSamples& s) const
    {
        const MoonSeaTuning& st = sea.Tuning();
        if (st.foamThickness <= 0.05f)
            return;
        for (int i = 0; i < s.n; ++i) {
            const float f = 0.5f * (s.foam[i] + s.foam[i + 1]);
            if (f <= st.foamThreshold)
                continue;
            const float foamBand = st.foamThickness * (0.55f + 0.65f * f);
            const float p0 = std::clamp(s.perp[i] + direction * foamBand, 0.0f, s.perpExtent);
            const float p1 = std::clamp(s.perp[i + 1] + direction * foamBand, 0.0f, s.perpExtent);
            const D2D1_POINT_2F quad[4] = {SeaPoint(s.x[i], s.perp[i]), SeaPoint(s.x[i + 1], s.perp[i + 1]), SeaPoint(s.x[i + 1], p1), SeaPoint(s.x[i], p0)};
            c.Polygon(std::span<const D2D1_POINT_2F>(quad, 4), D2D1::ColorF(0.90f, 0.98f, 1.0f, std::min(0.85f, f * 1.15f) * s.fade[i]), 0);
        }
    }

    void DrawSeaRainbow(Canvas& c, const SeaSamples& s, float seconds) const
    {
        const MoonSeaTuning& st = sea.Tuning();
        if (st.rainbowStrength <= 0.001f || st.rainbowThickness <= 0.05f)
            return;
        auto hueColor = [](float h, float a) {
            h -= std::floor(h);
            const float r = std::clamp(std::abs(h * 6.0f - 3.0f) - 1.0f, 0.0f, 1.0f);
            const float g = std::clamp(2.0f - std::abs(h * 6.0f - 2.0f), 0.0f, 1.0f);
            const float b = std::clamp(2.0f - std::abs(h * 6.0f - 4.0f), 0.0f, 1.0f);
            return D2D1::ColorF(r, g, b, a);
        };
        for (int i = 0; i < s.n; ++i) {
            const float hue = float(i) / float(s.n) * st.rainbowCycles + seconds * st.rainbowSpeed;
            const float p0 = std::clamp(s.perp[i] + direction * st.rainbowThickness, 0.0f, s.perpExtent);
            const float p1 = std::clamp(s.perp[i + 1] + direction * st.rainbowThickness, 0.0f, s.perpExtent);
            const D2D1_POINT_2F quad[4] = {SeaPoint(s.x[i], s.perp[i]), SeaPoint(s.x[i + 1], s.perp[i + 1]), SeaPoint(s.x[i + 1], p1), SeaPoint(s.x[i], p0)};
            c.Polygon(std::span<const D2D1_POINT_2F>(quad, 4), hueColor(hue, st.rainbowStrength * s.fade[i]), 0);
        }
    }

    void DrawSeaSpecular(Canvas& c, const SeaSamples& s, float seconds, double now) const
    {
        const MoonSeaTuning& st = sea.Tuning();
        const float lLen = std::sqrt(st.lightX * st.lightX + st.lightY * st.lightY + st.lightZ * st.lightZ);
        const float vLen = std::sqrt(st.viewX * st.viewX + st.viewY * st.viewY + st.viewZ * st.viewZ);
        if (lLen <= 0.001f || vLen <= 0.001f)
            return;
        const float lx = st.lightX / lLen, ly = st.lightY / lLen, lz = st.lightZ / lLen;
        const float vx = st.viewX / vLen, vy = st.viewY / vLen, vz = st.viewZ / vLen;
        float hx = lx + vx, hy = ly + vy, hz = lz + vz;
        const float hLen = std::sqrt(hx * hx + hy * hy + hz * hz);
        if (hLen <= 0.001f)
            return;
        hx /= hLen;
        hz /= hLen;
        const int density = std::clamp(st.specularDensity, 8, MoonSeaModel::kMaxSamples);
        const float power = std::clamp(st.specularPower, 2.0f, 256.0f);
        const float threshold = std::clamp(st.specularThreshold, 0.0f, 0.95f);
        const float strength = std::clamp(st.specularStrength, 0.0f, 1.5f);
        for (int i = 0; i < density; ++i) {
            const float along = s.len * (float(i) + 0.5f) / float(density);
            const MoonSeaSample sample = sea.Sample(along, seconds, now);
            const float nLen = std::sqrt(sample.slope * sample.slope + 1.0f);
            const float nx = -sample.slope / nLen;
            const float nz = 1.0f / nLen;
            const float ndoth = std::max(0.0f, nx * hx + nz * hz);
            const float spec = std::pow(ndoth, power);
            if (spec < threshold)
                continue;
            const float alpha = std::min(0.82f, strength * spec) * SeaEdgeFade(along, s.len);
            if (alpha <= 0.002f)
                continue;
            const D2D1_POINT_2F p = SeaPoint(std::clamp(sample.x, 0.0f, s.len), SeaSurfacePerp(sample.height));
            const float patch = std::clamp(st.specularSize * (0.55f + 0.85f * spec), 0.7f, 8.0f);
            // A glint is a disc. Avoid four opacity-mask slices per highlight.
            c.Circle(p.x, p.y, patch, D2D1::ColorF(0.99f, 0.995f, 1.0f, alpha));
        }
    }

    void DrawSea(Canvas& c, double now) const
    {
        SeaSamples s;
        s.n = std::clamp(sea.Tuning().samples, 16, MoonSeaModel::kMaxSamples);
        s.len = (edge == MoonEdge::Bottom || edge == MoonEdge::Top) ? contentW : contentH;
        s.perpExtent = (edge == MoonEdge::Bottom || edge == MoonEdge::Top) ? contentH : contentW;
        s.edgePerp = edge == MoonEdge::Bottom ? contentH : edge == MoonEdge::Top ? 0.0f : edge == MoonEdge::Left ? 0.0f : contentW;
        if (s.len <= 1)
            return;
        BuildSeaSamples(s, float(now / 1000.0), now);
        DrawSeaBands(c, s);
        DrawSeaFoam(c, s);
        DrawSeaRainbow(c, s, float(now / 1000.0));
        DrawSeaSpecular(c, s, float(now / 1000.0), now);
    }
};

} // namespace

void PaintMoonSea(Canvas& canvas, const MoonSeaModel& sea, MoonEdge edge, float width, float height, double now)
{
    SeaPainter{sea, edge, width, height}.DrawSea(canvas, now);
}

} // namespace atrium
