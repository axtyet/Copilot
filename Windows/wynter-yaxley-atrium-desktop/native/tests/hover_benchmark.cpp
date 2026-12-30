// Steady-state taskbar magnification. Count ordinary C++ allocations on this thread only.
#include "render/bar_painter.h"
#include "render/hover_wave.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <new>

namespace {
thread_local size_t g_allocations = 0;
}

void* operator new(size_t bytes)
{
    if (void* p = std::malloc(bytes ? bytes : 1)) {
        ++g_allocations;
        return p;
    }
    throw std::bad_alloc();
}

void operator delete(void* p) noexcept { std::free(p); }
void operator delete(void* p, size_t) noexcept { std::free(p); }

namespace {

// Sweep across 32 icons and back, leaving the bar between sweeps.
bool Sweep(atrium::BarScene& scene, atrium::HoverWave& wave)
{
    double sum = 0;
    for (int frame = 0; frame < 1000; ++frame) {
        const int x = frame % 200;
        scene.pointerX = x < 180 ? static_cast<float>(x < 90 ? x : 180 - x) * 16.f : -1.f;
        wave.Update(scene, 1000.0 / 120);
        for (int icon = 0; icon < 32; ++icon)
            sum += wave.Scale(22.f + 44.f * icon, 44.f);
    }
    return sum > 32000 && sum < 32000 * scene.magnify;
}

} // namespace

int main()
{
    atrium::BarScene scene;
    scene.pointerY = 20;
    scene.magnify = 1.7f;
    scene.magnifyRange = 96;
    atrium::HoverWave wave;
    if (!Sweep(scene, wave))
        return 1;

    std::array<double, 9> samples{};
    size_t most = 0;
    for (double& ms : samples) {
        const auto start = std::chrono::steady_clock::now();
        const size_t before = g_allocations;
        if (!Sweep(scene, wave))
            return 1;
        most = std::max(most, g_allocations - before);
        ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - start).count();
    }
    std::ranges::sort(samples);
    std::printf("Metric hover_1000_frames_ms=%.5f\nMetric hover_1000_frames_allocations=%zu\n", samples[samples.size() / 2], most);
    return most == 0 ? 0 : 1;
}
