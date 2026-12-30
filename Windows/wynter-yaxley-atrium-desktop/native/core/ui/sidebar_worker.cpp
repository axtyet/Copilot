#include "ui/sidebar.h"

#include "posted.h"
#include "shell/recent_files.h"
#include "shell/shell_icon.h"

#include <shlobj.h>

#include <algorithm>
#include <utility>

namespace atrium {

void Sidebar::ShellWorker(HWND ui)
{
    const HRESULT com = CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE);
    for (;;) {
        std::function<void()> job;
        bool doRecent = false;
        size_t limit = 0;
        IconJob icon;
        {
            std::unique_lock lock(workerMu_);
            workerCv_.wait(lock, [this] { return workerStop_ || recentRequested_ || !shellJobs_.empty() || !iconJobs_.empty(); });
            if (workerStop_)
                break;
            if (!shellJobs_.empty()) {
                job = std::move(shellJobs_.front());
                shellJobs_.pop_front();
            } else if (recentRequested_) {
                recentRequested_ = false;
                doRecent = true;
                limit = recentLimit_;
            } else {
                icon = std::move(iconJobs_.front());
                iconJobs_.pop_front();
            }
        }
        if (job) {
            job();
        } else if (doRecent) {
            auto snap = std::make_unique<RecentSnapshot>(RecentSnapshot{recent::Load(limit).entries, recent::Enabled()});
            PostOwned(ui, kRecentReadyMsg, 0, std::move(snap));
        } else {
            IconRead read{std::move(icon.path), icon.px, {}};
            LoadShellImage(read.path, std::max(16, read.px), read.image);
            bool postWake = false;
            {
                std::lock_guard lock(workerMu_);
                if (workerStop_)
                    break;
                postWake = iconResults_.empty();
                iconResults_.push_back(std::move(read));
            }
            if (postWake)
                PostMessageW(ui, kIconReadyMsg, 0, 0);
        }
    }
    if (SUCCEEDED(com))
        CoUninitialize();
}

} // namespace atrium
