// Explorer's Task View can hand foreground to an empty WASDK window between desktops.
#pragma once

#include <windows.h>

#include <string_view>

namespace atrium {

inline constexpr std::wstring_view kTaskViewWasdk = L"XamlExplorerHostIslandWindow_WASDK";

constexpr bool IsTaskViewClass(std::wstring_view cls)
{
    return cls == L"XamlExplorerHostIslandWindow" || cls == kTaskViewWasdk || cls == L"MultitaskingViewFrame";
}

struct TaskViewFocus {
    RECT display{};
    ULONGLONG handoffUntil = 0;

    bool Active() const { return !IsRectEmpty(&display); }

    void Update(std::wstring_view cls, bool visibleShell, bool topmost, const RECT& bounds, const RECT& monitor, ULONGLONG now)
    {
        if (visibleShell && IsTaskViewClass(cls) && topmost && !IsRectEmpty(&monitor) && bounds.left <= monitor.left && bounds.top <= monitor.top &&
            bounds.right >= monitor.right && bounds.bottom >= monitor.bottom) {
            display = monitor;
            handoffUntil = 0;
            return;
        }
        // The empty host also exists on an idle desktop. Only bridge an existing session on this display,
        // with a fixed deadline from the first handoff sample (#614 observed gaps up to 681 ms).
        if (visibleShell && cls == kTaskViewWasdk && IsRectEmpty(&bounds) && Active() && EqualRect(&display, &monitor)) {
            if (!handoffUntil)
                handoffUntil = now + 900;
            if (now < handoffUntil)
                return;
        }
        *this = {};
    }
};

} // namespace atrium
