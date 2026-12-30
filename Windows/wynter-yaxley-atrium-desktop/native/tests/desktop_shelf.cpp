#include "shell/desktop_shelf.h"

#include <gtest/gtest.h>

#include <shobjidl.h>
#include <winrt/base.h>

#include <algorithm>
#include <atomic>
#include <filesystem>
#include <fstream>
#include <string>
#include <vector>

namespace atrium {

namespace {

struct TempShelfDir {
    std::filesystem::path root;

    explicit TempShelfDir(const wchar_t* tag)
    {
        root = std::filesystem::temp_directory_path() / (std::wstring(L"atrium-shelf-test-") + tag + L"-" + std::to_wstring(GetCurrentProcessId()));
        std::error_code ec;
        std::filesystem::remove_all(root, ec);
        std::filesystem::create_directories(root, ec);
    }

    ~TempShelfDir()
    {
        std::error_code ec;
        std::filesystem::remove_all(root, ec);
    }

    TempShelfDir(const TempShelfDir&) = delete;
    TempShelfDir& operator=(const TempShelfDir&) = delete;
};

struct ShelfNotifyWindow {
    HWND hwnd = nullptr;
    ATOM atom = 0;
    HINSTANCE instance = GetModuleHandleW(nullptr);
    static constexpr UINT kMsg = WM_APP + 50;
    std::atomic<int> notifications{0};

    ShelfNotifyWindow()
    {
        WNDCLASSEXW wc{sizeof(wc)};
        wc.lpfnWndProc = &Proc;
        wc.hInstance = instance;
        wc.lpszClassName = L"AtriumShelfNotifyTest";
        atom = RegisterClassExW(&wc);
        hwnd = CreateWindowExW(WS_EX_TOOLWINDOW, wc.lpszClassName, L"", WS_POPUP, 0, 0, 0, 0, nullptr, nullptr, instance, this);
    }

    ~ShelfNotifyWindow()
    {
        if (hwnd)
            DestroyWindow(hwnd);
        if (atom)
            UnregisterClassW(reinterpret_cast<LPCWSTR>(static_cast<ULONG_PTR>(atom)), instance);
    }

    ShelfNotifyWindow(const ShelfNotifyWindow&) = delete;
    ShelfNotifyWindow& operator=(const ShelfNotifyWindow&) = delete;

    void PumpFor(DWORD ms) const
    {
        const ULONGLONG deadline = GetTickCount64() + ms;
        for (;;) {
            MSG msg{};
            while (PeekMessageW(&msg, hwnd, 0, 0, PM_REMOVE)) {
                TranslateMessage(&msg);
                DispatchMessageW(&msg);
            }
            const ULONGLONG now = GetTickCount64();
            if (now >= deadline)
                break;
            MsgWaitForMultipleObjects(0, nullptr, FALSE, static_cast<DWORD>(std::min<ULONGLONG>(25, deadline - now)), QS_ALLINPUT);
        }
    }

private:
    static LRESULT CALLBACK Proc(HWND h, UINT m, WPARAM w, LPARAM l)
    {
        if (m == WM_NCCREATE) {
            const auto* cs = reinterpret_cast<const CREATESTRUCTW*>(l);
            SetWindowLongPtrW(h, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(cs->lpCreateParams));
            return TRUE;
        }
        auto* self = reinterpret_cast<ShelfNotifyWindow*>(GetWindowLongPtrW(h, GWLP_USERDATA));
        if (self && m == kMsg) {
            self->notifications.fetch_add(1, std::memory_order_relaxed);
            return 0;
        }
        return DefWindowProcW(h, m, w, l);
    }
};

void WriteEmptyFile(const std::filesystem::path& p)
{
    std::ofstream f(p, std::ios::binary | std::ios::trunc);
    f << "x";
}

void SaveShortcut(const std::filesystem::path& link, const std::filesystem::path& target)
{
    winrt::com_ptr<IShellLinkW> shell;
    ASSERT_HRESULT_SUCCEEDED(CoCreateInstance(CLSID_ShellLink, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(shell.put())));
    ASSERT_HRESULT_SUCCEEDED(shell->SetPath(target.c_str()));
    ASSERT_HRESULT_SUCCEEDED(shell.as<IPersistFile>()->Save(link.c_str(), TRUE));
}

} // namespace

TEST(DesktopShelfTest, ShortcutsAddedWhileActiveKeepTheirOwnPathsAndIcons)
{
    TempShelfDir tmp(L"shortcuts");
    const auto dir = tmp.root / L"desktop";
    std::filesystem::create_directories(dir);
    const auto script = tmp.root / L"example.bat";
    WriteEmptyFile(script);
    wchar_t exe[MAX_PATH]{};
    ASSERT_NE(GetModuleFileNameW(nullptr, exe, MAX_PATH), 0u);
    ShelfNotifyWindow win;
    ASSERT_NE(win.hwnd, nullptr);
    DesktopShelf shelf(win.hwnd, ShelfNotifyWindow::kMsg, {dir.wstring()});
    shelf.SetActivity(DesktopShelf::Activity::Active, 48);
    const auto start = GetTickCount64();
    while (!shelf.Read() && GetTickCount64() - start < 3000)
        win.PumpFor(10);
    ASSERT_TRUE(shelf.Read());
    // The same two cases as Explorer's Send to Desktop. Neither link is executed.
    const auto batchLink = dir / L"Script.lnk", appLink = dir / L"Application.lnk";
    ASSERT_NO_FATAL_FAILURE(SaveShortcut(batchLink, script));
    ASSERT_NO_FATAL_FAILURE(SaveShortcut(appLink, exe));
    const auto added = GetTickCount64();
    std::vector<ShelfItem> items;
    do {
        win.PumpFor(25);
        items = shelf.Latest();
    } while ((items.size() != 2 || !items[0].icon || !items[1].icon) && GetTickCount64() - added < 5000);
    ASSERT_EQ(items.size(), 2u);
    for (const auto& item : items) {
        EXPECT_EQ(item.kind, ShelfKind::App);
        EXPECT_EQ(item.path, (dir / (item.name + L".lnk")).wstring());
        ASSERT_TRUE(item.icon);
        EXPECT_FALSE(item.icon->Empty());
    }
}

TEST(DesktopShelfTest, WorkerObservesTempDirectoryAndStopsCleanly)
{
    TempShelfDir tmp(L"worker");
    const std::filesystem::path dir1 = tmp.root / L"desk";
    std::filesystem::create_directories(dir1);
    WriteEmptyFile(dir1 / L"initial.txt");

    ShelfNotifyWindow win;
    ASSERT_NE(win.hwnd, nullptr);
    {
        DesktopShelf shelf(win.hwnd, ShelfNotifyWindow::kMsg, {dir1.wstring()});
        shelf.SetActivity(DesktopShelf::Activity::Active, 32);

        // Wait for both the names and the icon. The next scan must reuse this trailing icon.
        auto waitForIcon = [&](int before, const wchar_t* name) {
            const ULONGLONG deadline = GetTickCount64() + 5000;
            while (GetTickCount64() < deadline) {
                win.PumpFor(20);
                if (win.notifications.load() >= before + 2 &&
                    std::ranges::any_of(shelf.Latest(), [&](const ShelfItem& it) { return it.name == name && it.icon; }))
                    return true;
            }
            return false;
        };
        ASSERT_TRUE(waitForIcon(0, L"initial.txt"));
        const int beforeNotes = win.notifications.load();
        WriteEmptyFile(dir1 / L"added.txt");
        EXPECT_TRUE(waitForIcon(beforeNotes, L"added.txt")) << "A cached last item must not suppress the new icon notification";
        ASSERT_FALSE(shelf.Latest().empty());
        std::weak_ptr<const IconImage> first = shelf.Latest().front().icon;
        ASSERT_FALSE(first.expired());
        shelf.SetActivity(DesktopShelf::Activity::Parked, 48);
        EXPECT_FALSE(first.expired());
        shelf.SetActivity(DesktopShelf::Activity::Active, 32);
        ASSERT_FALSE(shelf.Latest().empty());
        EXPECT_EQ(shelf.Latest().front().icon, first.lock());

        shelf.SetActivity(DesktopShelf::Activity::Unused, 32);
        EXPECT_FALSE(shelf.Read());
        EXPECT_TRUE(shelf.Latest().empty());
        const ULONGLONG deadline = GetTickCount64() + 5000;
        while (!first.expired() && GetTickCount64() < deadline)
            win.PumpFor(10);
        EXPECT_TRUE(first.expired());
        const int beforeRestart = win.notifications.load();
        shelf.SetActivity(DesktopShelf::Activity::Active, 32);
        EXPECT_TRUE(waitForIcon(beforeRestart, L"initial.txt"));
    }
}

} // namespace atrium
