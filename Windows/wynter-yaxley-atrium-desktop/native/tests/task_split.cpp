#include "shell/task_split.h"
#include "shell/task_model_impl.h"

#include <gtest/gtest.h>

#include <map>

using namespace atrium;

namespace {

HWND W(uintptr_t n) { return reinterpret_cast<HWND>(n); }

std::vector<TaskItem> Split(const std::vector<TaskItem>& items, const std::map<HWND, uint64_t>& order)
{
    return SplitTaskWindows(items, [&](HWND w) { return order.at(w); }, [](HWND w) { return L"window " + std::to_wstring(reinterpret_cast<uintptr_t>(w)); });
}

} // namespace

TEST(TaskSplitTest, PreviewOrderSurvivesActivationAndPerMonitorFiltering)
{
    TaskWindowOrder order;
    const HWND a = W(10), b = CreateWindowExW(0, L"STATIC", L"", 0, 0, 0, 0, 0, HWND_MESSAGE, nullptr, nullptr, nullptr), c = W(30);
    ASSERT_NE(b, nullptr);
    order.Observe(a);
    order.Activate(b);
    order.Observe(b);
    order.Observe(c);
    order.Activate(c);
    order.Observe(c);
    order.Observe(b);
    order.Observe(a);
    order.EndScan({a, b, c});
    auto display = [&](std::vector<HWND> windows) {
        std::ranges::sort(windows, {}, [&](HWND window) { return order.First(window); });
        return windows;
    };
    EXPECT_GT(order.Active(c), order.Active(b));
    EXPECT_EQ(display({c, b, a}), (std::vector<HWND>{a, b, c}));
    EXPECT_EQ(display({c, a}), (std::vector<HWND>{a, c}));
    order.Activate(b);
    EXPECT_GT(order.Active(b), order.Active(c));
    EXPECT_EQ(display({b, c, a}), (std::vector<HWND>{a, b, c}));
    order.EndScan({a, c});
    EXPECT_EQ(display({b, c, a}), (std::vector<HWND>{a, b, c})) << "a live window returning from another desktop keeps its position";
    DestroyWindow(b);
    order.EndScan({a, c});
    EXPECT_EQ(order.First(b), 0u);
    order.Observe(b);
    EXPECT_EQ(display({b, c, a}), (std::vector<HWND>{a, c, b}));
}

TEST(TaskSplitTest, WindowKeysRoundTrip)
{
    const std::wstring key = WindowItemKey(L"c:\\apps\\editor.exe", W(0x1A2B));
    EXPECT_EQ(AppKeyOf(key), L"c:\\apps\\editor.exe");
    EXPECT_EQ(WindowOfKey(key), W(0x1A2B));
    EXPECT_EQ(AppKeyOf(L"microsoft.windows.explorer"), L"microsoft.windows.explorer");
    EXPECT_EQ(WindowOfKey(L"microsoft.windows.explorer"), nullptr);
}

TEST(TaskSplitTest, AppsWithOneWindowOrNoneStayAsTheyAre)
{
    TaskItem pin{.key = L"pin", .name = L"Pinned", .pinned = true, .pinIndex = 0};
    TaskItem one{.key = L"one", .name = L"One", .windows = {W(1)}, .badge = 2};
    const auto out = Split({pin, one}, {{W(1), 1}});
    ASSERT_EQ(out.size(), 2u);
    EXPECT_EQ(out[0].key, L"pin");
    EXPECT_EQ(out[1].key, L"one");
    EXPECT_EQ(out[1].name, L"One");
    EXPECT_EQ(out[1].badge, 2);
}

TEST(TaskSplitTest, EachWindowFollowsTheFirstInTheOrderTheyCame)
{
    // Most recently active first, as the model lists them: 30 is in front.
    TaskItem app{.key = L"app", .name = L"App", .pinned = true, .pinIndex = 3, .windows = {W(30), W(10), W(20)}, .active = true, .badge = 5};
    TaskItem next{.key = L"next", .windows = {W(40)}};
    const auto out = Split({app, next}, {{W(10), 3}, {W(20), 7}, {W(30), 9}, {W(40), 1}});
    ASSERT_EQ(out.size(), 4u);
    EXPECT_EQ(out[0].key, L"app");
    EXPECT_EQ(out[0].windows, std::vector<HWND>{W(10)});
    EXPECT_EQ(out[1].key, WindowItemKey(L"app", W(20)));
    EXPECT_EQ(out[2].key, WindowItemKey(L"app", W(30)));
    EXPECT_EQ(out[3].key, L"next");
    for (int i = 0; i < 3; ++i) {
        EXPECT_TRUE(out[size_t(i)].pinned);
        EXPECT_EQ(out[size_t(i)].pinIndex, 3);
        EXPECT_EQ(out[size_t(i)].active, i == 2) << i; // only the window in front
        EXPECT_EQ(out[size_t(i)].badge, i == 0 ? 5 : 0) << i;
    }
    EXPECT_EQ(out[0].name, L"window 10");
    EXPECT_EQ(out[2].name, L"window 30");
}

TEST(TaskSplitTest, AttentionStaysWithTheWindowThatAsks)
{
    TaskItem app{.key = L"app", .windows = {W(1), W(2)}, .attention = true, .flashing = {W(2)}};
    auto out = Split({app}, {{W(1), 1}, {W(2), 2}});
    ASSERT_EQ(out.size(), 2u);
    EXPECT_FALSE(out[0].attention);
    EXPECT_TRUE(out[1].attention);
    EXPECT_EQ(out[1].flashing, std::vector<HWND>{W(2)});
    // The app as a whole (its tray icon flashing): its first icon.
    app.flashing.clear();
    out = Split({app}, {{W(1), 1}, {W(2), 2}});
    EXPECT_TRUE(out[0].attention);
    EXPECT_FALSE(out[1].attention);
}
