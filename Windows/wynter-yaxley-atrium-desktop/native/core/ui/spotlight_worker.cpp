#include "ui/spotlight.h"

#include "shell/recent_files.h"
#include "shell/shell_icon.h"

#include <shlobj.h>

#include <algorithm>
#include <utility>

namespace atrium {

namespace {

void Reveal(const std::wstring& path)
{
    PIDLIST_ABSOLUTE item = nullptr;
    if (SUCCEEDED(SHParseDisplayName(path.c_str(), nullptr, &item, 0, nullptr)) && item) {
        SHOpenFolderAndSelectItems(item, 0, nullptr, 0);
        CoTaskMemFree(item);
    }
}

} // namespace

void Spotlight::IconWorker(HWND ui)
{
    const HRESULT com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
    for (;;) {
        std::wstring revealPath;
        std::wstring recentAddPath;
        IconJob job;
        bool hasReveal = false;
        bool hasRecentAdd = false;
        {
            std::unique_lock lock(iconMu_);
            iconCv_.wait(lock, [this] { return iconStop_ || !revealJobs_.empty() || !recentAddJobs_.empty() || !iconJobs_.empty(); });
            if (iconStop_)
                break;
            if (!revealJobs_.empty()) {
                revealPath = std::move(revealJobs_.front());
                revealJobs_.pop_front();
                hasReveal = true;
            } else if (!recentAddJobs_.empty()) {
                recentAddPath = std::move(recentAddJobs_.front());
                recentAddJobs_.pop_front();
                hasRecentAdd = true;
            } else {
                job = std::move(iconJobs_.front());
                iconJobs_.pop_front();
            }
        }
        if (hasReveal) {
            Reveal(revealPath);
            continue;
        }
        if (hasRecentAdd) {
            recent::Add(recentAddPath);
            continue;
        }
        IconRead read{std::move(job.path), job.px, {}};
        LoadShellImage(read.path, std::max(16, read.px), read.image);
        bool postWake = false;
        {
            std::lock_guard lock(iconMu_);
            if (iconStop_)
                break;
            postWake = iconResults_.empty();
            iconResults_.push_back(std::move(read));
        }
        if (postWake)
            PostMessageW(ui, kIconMsg, 0, 0);
    }
    if (SUCCEEDED(com))
        CoUninitialize();
}

} // namespace atrium
