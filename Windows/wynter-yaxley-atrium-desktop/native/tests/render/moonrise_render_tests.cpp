#include "warp_harness.h"

#include "ui/moonrise.h"
#include "ui/surface.h"

namespace atrium::render_test {
namespace {

TEST(MoonriseRenderTest, SeaFollowsAllDockEdgesAndFadesWithoutGaps)
{
    const Gpu gpu = Gpu::ForWarp();
    constexpr int kLength = 840, kDepth = 72;
    MoonSeaTuning tuning;
    tuning.samples = tuning.specularDensity = 72;
    MoonSeaModel sea;
    sea.Begin(1000, 19556, tuning);
    sea.AddSplash(360, 4050, 5105);
    for (auto edge : {MoonEdge::Bottom, MoonEdge::Top, MoonEdge::Left, MoonEdge::Right}) {
        SCOPED_TRACE(static_cast<int>(edge));
        const bool horizontal = edge == MoonEdge::Bottom || edge == MoonEdge::Top;
        const int w = horizontal ? kLength : kDepth, h = horizontal ? kDepth : kLength;
        auto target = CreateWarpD2dTarget(gpu, w, h);
        Surface surface(GetModuleHandleW(nullptr), L"Atrium Sea Test", false);
        target.d2d->SetTarget(target.target.get());
        const auto paint = [&](float opacity) {
            Canvas canvas(surface, target.d2d.get(), 1.5f);
            target.d2d->BeginDraw();
            target.d2d->Clear();
            canvas.BeginGroup(opacity, 1, 0, 0);
            PaintMoonSea(canvas, sea, edge, w / canvas.scale, h / canvas.scale, 4110);
            canvas.EndGroup();
            winrt::check_hresult(target.d2d->EndDraw());
            return ReadbackBgra(gpu, target.texture.get());
        };
        const auto full = paint(1);
        const auto low = paint(0.6f);
        const auto alpha = [&](const BgraImage& image, int along, int depth) {
            const int pixel = edge == MoonEdge::Bottom || edge == MoonEdge::Right ? kDepth - depth - 1 : depth;
            return horizontal ? image.At(along, pixel).a : image.At(pixel, along).a;
        };
        EXPECT_LT(alpha(full, 2, 0), alpha(full, kLength / 2, 0));
        EXPECT_LT(alpha(full, kLength - 3, 0), alpha(full, kLength / 2, 0));
        // A joined strip must cover the whole edge, including sample boundaries.
        for (int x = 64; x < kLength - 64; ++x) {
            ASSERT_GT(alpha(low, x, 0), 0) << x;
            ASSERT_LT(alpha(low, x, 0), alpha(full, x, 0)) << x;
            ASSERT_EQ(alpha(full, x, kDepth / 2), 0) << x;
        }
    }
}

} // namespace
} // namespace atrium::render_test
