//
//  BookshelfBackgroundRefreshScheduler.swift
//  mtsk
//
//  追更提醒 PR1：按「书架更新策略」(bs_updateType) 的间隔后台检查新章，发现的新章交给
//  BookshelfUpdateNotificationService 按开关决定要不要发通知。结构照抄
//  WebDAVBackgroundSyncScheduler：注册 identifier、按设置调度、到点时跑一次并重新排下一次。
//
//  通知本身是在 BookshelfViewModel.performCatalogRefresh 里按发现结果直接发的（手动下拉和
//  这里的后台检查共用同一处逻辑），这个调度器只负责「定时唤醒 + 跑一次检查」。
//

import Foundation
#if canImport(BackgroundTasks)
import BackgroundTasks
#endif

@MainActor
final class BookshelfBackgroundRefreshScheduler {
    static let shared = BookshelfBackgroundRefreshScheduler()
    static let taskIdentifier = "com.mtsk.bookshelf.refresh"

    private var isRegistered = false

    private init() {}

    func register(container: DependencyContainer) {
        #if canImport(BackgroundTasks)
        guard !isRegistered else { return }
        isRegistered = BGTaskScheduler.shared.register(
            forTaskWithIdentifier: Self.taskIdentifier,
            using: nil
        ) { task in
            Task { @MainActor in
                self.handle(task: task, container: container)
            }
        }
        scheduleFromCurrentSettings()
        #endif
    }

    /// 设置页改了「书架更新策略」后调用；`disabled`/`onLaunch` 取消已排的任务，不再后台唤醒。
    func scheduleFromCurrentSettings() {
        #if canImport(BackgroundTasks)
        let policy = BookshelfUpdatePolicy.fromPersistedValue(UserDefaults.standard.string(forKey: "bs_updateType"))
        guard let interval = policy.backgroundRefreshInterval else {
            BGTaskScheduler.shared.cancel(taskRequestWithIdentifier: Self.taskIdentifier)
            return
        }
        schedule(after: interval)
        #endif
    }

    private func schedule(after interval: TimeInterval) {
        #if canImport(BackgroundTasks)
        let request = BGAppRefreshTaskRequest(identifier: Self.taskIdentifier)
        // 系统调度本就不精确；下限 10 分钟，避免「十分钟更新一次」在后台被无意义地频繁唤醒。
        request.earliestBeginDate = Date(timeIntervalSinceNow: max(interval, 600))
        do {
            try BGTaskScheduler.shared.submit(request)
        } catch {
            // 模拟器、低电量模式或标识符不可用都会被拒绝；非致命，前台兜底检查仍会跑。
            NSLog("Bookshelf background refresh schedule failed: \(error.localizedDescription)")
        }
        #endif
    }

    #if canImport(BackgroundTasks)
    private func handle(task: BGTask, container: DependencyContainer) {
        // 先重排下一次，避免检查本身耗时导致漏排。
        scheduleFromCurrentSettings()
        guard let refreshTask = task as? BGAppRefreshTask else {
            task.setTaskCompleted(success: false)
            return
        }
        let viewModel = container.makeBookshelfViewModel()
        var completed = false
        @MainActor func finish(_ success: Bool) {
            guard !completed else { return }
            completed = true
            refreshTask.setTaskCompleted(success: success)
        }
        let refreshWork = Task { @MainActor in
            await viewModel.load()
            guard !Task.isCancelled else {
                finish(false)
                return
            }
            let result = await viewModel.refreshAllCatalogs()
            finish(!Task.isCancelled && !result.timedOut && result.failed.isEmpty && result.cancelledCount == 0)
        }
        refreshTask.expirationHandler = {
            refreshWork.cancel()
            Task { @MainActor in
                viewModel.cancelCatalogRefresh()
                finish(false)
            }
        }
    }
    #endif
}
