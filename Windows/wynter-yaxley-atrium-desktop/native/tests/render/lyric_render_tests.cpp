#include "warp_harness.h"

#include "ui/immersive_light.h"
#include "ui/lyric_stage.h"

#include <gtest/gtest.h>

#include <chrono>
#include <cstdio>

namespace atrium::render_test {

namespace {

constexpr int kWidth = 960, kHeight = 180;

TEST(LyricRenderTest, ImmersiveLightFollowsCoverAndMusic)
{
    const Gpu gpu = Gpu::ForWarp();
    const auto target = CreateWarpD2dTarget(gpu, kWidth, kHeight);
    Surface surface(GetModuleHandleW(nullptr), L"Atrium Light Test", false);
    target.d2d->SetTarget(target.target.get());
    Canvas c(surface, target.d2d.get(), 1);
    ImmersiveLight light;
    auto render = [&](D2D1_COLOR_F color, float beat, float strength) {
        target.d2d->BeginDraw();
        target.d2d->Clear();
        light.Paint(c, {kWidth, kHeight}, {color, color, color}, {beat, beat, beat, beat}, 1500, strength);
        winrt::check_hresult(target.d2d->EndDraw());
        return ReadbackBgra(gpu, target.texture.get()).At(kWidth / 2, kHeight - 2);
    };
    const auto red = D2D1::ColorF(0xFF0000);
    const auto quiet = render(red, 0, 1);
    EXPECT_GT(quiet.r, quiet.b);
    EXPECT_GT(render(red, 1, 1).r, quiet.r);
    const auto blue = render(D2D1::ColorF(0x0000FF), 1, 1);
    EXPECT_GT(blue.b, blue.r);
    EXPECT_EQ(render(red, 1, 0).a, 0);
}

TEST(LyricRenderTest, LineWidthTracksTheSongLineStyleAndScale)
{
    LyricStage stage;
    auto lyrics = std::make_shared<Lyrics>();
    lyrics->lines.push_back({LyricLine::Kind::Sung, 0, 2000, {{0, 2000, L"one"}}});
    lyrics->lines.push_back({LyricLine::Kind::Sung, 2000, 4000, {{2000, 4000, L"a longer line"}}});
    stage.SetLyrics(lyrics);
    const float width = stage.Width(0, 1);
    ASSERT_GT(width, 0);
    EXPECT_EQ(stage.Width(1000, 1), width);
    EXPECT_GT(stage.Width(2500, 1), width);
    EXPECT_EQ(stage.Width(0, 1), width);
    stage.SetStyle({.size = 26});
    EXPECT_GT(stage.Width(0, 1), width);
    LyricStage reference;
    reference.SetLyrics(lyrics);
    reference.SetStyle({.size = 26});
    EXPECT_EQ(stage.Width(0, 1.5f), reference.Width(0, 1.5f));
    auto other = std::make_shared<Lyrics>();
    other->lines.push_back(lyrics->lines.back());
    stage.SetLyrics(other);
    EXPECT_GT(stage.Width(0, 1.5f), reference.Width(0, 1.5f));
}

TEST(LyricRenderTest, FlowAndSkylineDrawAndRestoreTheTarget)
{
    const Gpu gpu = Gpu::ForWarp();
    const auto target = CreateWarpD2dTarget(gpu, kWidth, kHeight);
    Surface surface(GetModuleHandleW(nullptr), L"Atrium Lyric Test", false);
    target.d2d->SetTarget(target.target.get());
    Canvas c(surface, target.d2d.get(), 1);
    auto lyrics = std::make_shared<Lyrics>();
    lyrics->byWord = true;
    for (int i = 0; i < 5; ++i) {
        const int t = i * 2000;
        lyrics->lines.push_back({LyricLine::Kind::Sung, t, t + 2000, {{t, t + 900, L"Test "}, {t + 900, t + 2000, L"frame"}}, L"测试"});
    }
    const LyricInk ink{{D2D1::ColorF(0xFFCCCC), D2D1::ColorF(0xDDFFDD), D2D1::ColorF(0xDDDDFF)}, 0.6f, 0.7f};
    LyricStage stage;
    stage.SetLyrics(lyrics);
    for (bool skyline : {false, true}) {
        stage.SetStyle({24, DWRITE_FONT_WEIGHT_SEMI_BOLD, true, true, skyline});
        constexpr int kWarmup = 8, kFrames = 32;
        std::chrono::steady_clock::time_point start;
        for (int i = 0; i < kWarmup + kFrames; ++i) {
            if (i == kWarmup) {
                WaitForGpuIdle(gpu);
                start = std::chrono::steady_clock::now();
            }
            c.now = 5000 + i * 32;
            target.d2d->BeginDraw();
            target.d2d->Clear();
            stage.Paint(c, 16, kWidth - 16, 70, 4400 + i * 32, true, ink);
            ASSERT_HRESULT_SUCCEEDED(target.d2d->EndDraw());
        }
        WaitForGpuIdle(gpu);
        const double ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start).count();
        std::printf("Lyrics style=%s frames=%d ms_per_frame=%.3f\n", skyline ? "skyline" : "flow", kFrames, ms / kFrames);
        winrt::com_ptr<ID2D1Image> active;
        target.d2d->GetTarget(active.put());
        EXPECT_EQ(active.get(), target.target.get());
        const auto image = ReadbackBgra(gpu, target.texture.get());
        EXPECT_GT(image.RegionMeanLuma(380, 45, 580, 90), 0.01);
        // Narrower than four em: Skyline must still accept a seek without inverting its bounds.
        c.now += 32;
        target.d2d->BeginDraw();
        stage.Paint(c, 16, 80, 70, 500, false, ink);
        ASSERT_HRESULT_SUCCEEDED(target.d2d->EndDraw());
        stage.ReleaseDevice();
        EXPECT_EQ(stage.Current(), lyrics);
        target.d2d->BeginDraw();
        target.d2d->Clear();
        c.now += 32;
        EXPECT_EQ(stage.Paint(c, 16, kWidth - 16, 70, 500, false, ink), 0);
        ASSERT_HRESULT_SUCCEEDED(target.d2d->EndDraw());
    }
}

} // namespace
} // namespace atrium::render_test
