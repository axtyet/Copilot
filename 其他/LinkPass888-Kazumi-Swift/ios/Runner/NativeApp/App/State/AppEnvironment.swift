import Foundation
import Observation
import UIKit

@MainActor
@Observable
final class AppEnvironment {
    struct StartupFailure: Identifiable, Sendable {
        let id = UUID()
        let message: String
    }

    struct LaunchResult {
        let environment: AppEnvironment
        let failure: StartupFailure?
    }

    let settings: SettingsStore
    let downloadDirectory: DownloadDirectoryStore
    let library: LibraryStore
    let router: AppRouter
    let plugins: PluginsController
    let pluginSearch: PluginSearchService
    let updates: AppUpdateService
    let bangumiSync: BangumiSyncEngine
    let bangumiProgress: BangumiProgressService
    @MainActor let downloads: DownloadCenter

    @ObservationIgnored private var notificationRefreshTask: Task<Void, Never>?
    @ObservationIgnored private var needsAnotherNotificationRefresh = false
    @ObservationIgnored private var watchingChangeDebounceTask: Task<Void, Never>?
    @ObservationIgnored private var lastNotificationRefreshAt: Date?

    private init(settings: SettingsStore, library: LibraryStore, router: AppRouter) {
        self.settings = settings
        let downloadDirectory = DownloadDirectoryStore(defaults: .standard)
        self.downloadDirectory = downloadDirectory
        self.library = library
        self.router = router
        let plugins = PluginsController()
        plugins.load()
        self.plugins = plugins
        self.pluginSearch = PluginSearchService(plugins: plugins)
        self.updates = AppUpdateService()
        self.bangumiSync = BangumiSyncEngine(settings: settings, library: library)
        self.bangumiProgress = BangumiProgressService(settings: settings)
        let store = downloadDirectory
        self.downloads = MainActor.assumeIsolated {
            DownloadCenter(directory: store, plugins: plugins, settings: settings)
        }
        library.onWatchingChanged = { [weak self] in
            self?.scheduleWatchingNotificationRefresh()
        }
    }

    static func makeAtLaunch() -> LaunchResult {
        do {
            let rootExists = FileManager.default.fileExists(
                atPath: storageRoot.path(percentEncoded: false)
            )
            if rootExists {
                Task.detached(priority: .utility) {
                    try? AppEnvironment.prepareStorageDirectories()
                }
            } else {
                try AppEnvironment.prepareStorageDirectories()
            }
            let settings = SettingsStore()
            let library = LibraryStore()
            let router = AppRouter(defaultStartupPage: settings.defaultStartupPage)
            let environment = AppEnvironment(settings: settings, library: library, router: router)
            Task { @MainActor in
                await library.loadAsync()
            }
            return LaunchResult(environment: environment, failure: nil)
        } catch {
            KazumiLog.storage.error("存储初始化失败：\(error.localizedDescription, privacy: .public)")
            let environment = AppEnvironment(
                settings: SettingsStore(defaults: UserDefaults(suiteName: "kazumi.ephemeral") ?? .standard),
                library: LibraryStore(),
                router: AppRouter()
            )
            return LaunchResult(
                environment: environment,
                failure: StartupFailure(message: error.localizedDescription)
            )
        }
    }

    nonisolated static func prepareStorageDirectories() throws {
        let manager = FileManager.default
        let support = try manager.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        let root = support.appending(path: "Kazumi", directoryHint: .isDirectory)
        let directories = [
            root,
            root.appending(path: "rules", directoryHint: .isDirectory),
            root.appending(path: "cache", directoryHint: .isDirectory),
            root.appending(path: "images", directoryHint: .isDirectory),
            root.appending(path: "snapshots", directoryHint: .isDirectory),
            downloadRoot,
        ]
        for directory in directories where !manager.fileExists(atPath: directory.path(percentEncoded: false)) {
            try manager.createDirectory(at: directory, withIntermediateDirectories: true)
        }
    }

    private func scheduleWatchingNotificationRefresh() {
        watchingChangeDebounceTask?.cancel()
        watchingChangeDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let self else { return }
            await self.refreshUpdateNotifications()
        }
    }

    func refreshUpdateNotificationsOnForegroundIfNeeded() async {
        guard settings.updateNotificationEnabled else { return }
        if let last = lastNotificationRefreshAt, Date().timeIntervalSince(last) < 1_800 {
            return
        }
        await refreshUpdateNotifications()
    }

    func settlePendingUpdateNotifications() async {
        if let debounce = watchingChangeDebounceTask {
            debounce.cancel()
            watchingChangeDebounceTask = nil
            await refreshUpdateNotifications()
            return
        }
        await notificationRefreshTask?.value
    }

    func refreshUpdateNotifications() async {
        watchingChangeDebounceTask?.cancel()
        watchingChangeDebounceTask = nil

        if let running = notificationRefreshTask {
            needsAnotherNotificationRefresh = true
            await running.value
            return
        }

        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            repeat {
                self.needsAnotherNotificationRefresh = false
                await self.performUpdateNotificationRefresh()
            } while self.needsAnotherNotificationRefresh
        }
        notificationRefreshTask = task
        await task.value
        notificationRefreshTask = nil
    }

    private func performUpdateNotificationRefresh() async {
        guard settings.updateNotificationEnabled else {
            await UpdateNotificationScheduler.shared.cancelAll()
            lastNotificationRefreshAt = Date()
            return
        }
        await library.loadAsync()
        let watching = library.entries.filter { $0.collectType == .watching }
        guard !watching.isEmpty else {
            await UpdateNotificationScheduler.shared.cancelAll()
            lastNotificationRefreshAt = Date()
            return
        }
        await BangumiAirTimeService.shared.ensureLoaded(entries: watching)
        await BangumiAirTimeService.shared.ensureAniListLoaded(watching.map(\.id))
        await UpdateNotificationScheduler.shared.reschedule(watching: watching)
        lastNotificationRefreshAt = Date()
    }

    nonisolated private static var applicationSupportRoot: URL {
        AppStoragePaths.applicationSupportRoot
    }

    nonisolated private static var documentsRoot: URL {
        (try? FileManager.default.url(
            for: .documentDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )) ?? storageRoot
    }

    nonisolated static var storageRoot: URL {
        AppStoragePaths.storageRoot
    }

    static var imageCacheRoot: URL {
        storageRoot.appending(path: "images", directoryHint: .isDirectory)
    }

    nonisolated static var downloadRoot: URL {
        documentsRoot.appending(path: "下载", directoryHint: .isDirectory)
    }

    nonisolated static var legacyDownloadRoot: URL {
        storageRoot.appending(path: "downloads", directoryHint: .isDirectory)
    }

    nonisolated static var mainDownloadRoot: URL {
        applicationSupportRoot.appending(path: "downloads", directoryHint: .isDirectory)
    }

    nonisolated static var interimDownloadRoot: URL {
        documentsRoot.appending(path: "Download", directoryHint: .isDirectory)
    }

    nonisolated static var legacyDownloadRoots: [URL] {
        [legacyDownloadRoot, mainDownloadRoot, interimDownloadRoot]
    }

    nonisolated static func legacyDownloadUsage() async -> Int64? {
        let fileManager = FileManager.default
        var bytes: Int64 = 0
        for root in legacyDownloadRoots where root.path != downloadRoot.path {
            guard let shows = try? fileManager.contentsOfDirectory(
                at: root,
                includingPropertiesForKeys: nil
            ) else { continue }
            for show in shows {
                guard let entries = try? fileManager.contentsOfDirectory(
                    at: show,
                    includingPropertiesForKeys: nil
                ) else { continue }
                for entry in entries { bytes += directorySize(entry) }
            }
        }
        return bytes > 0 ? bytes : nil
    }

    nonisolated static func clearLegacyDownloads() async {
        let fileManager = FileManager.default
        for root in legacyDownloadRoots where root.path != downloadRoot.path {
            try? fileManager.removeItem(at: root)
        }
    }

    nonisolated private static func directorySize(_ url: URL) -> Int64 {
        let fileManager = FileManager.default
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .fileSizeKey]
        if let values = try? url.resourceValues(forKeys: keys), values.isRegularFile == true {
            return Int64(values.fileSize ?? 0)
        }
        guard let walker = fileManager.enumerator(
            at: url,
            includingPropertiesForKeys: Array(keys)
        ) else { return 0 }
        var total: Int64 = 0
        for case let item as URL in walker {
            guard let values = try? item.resourceValues(forKeys: keys),
                  values.isRegularFile == true else { continue }
            total += Int64(values.fileSize ?? 0)
        }
        return total
    }

    static var rulesRoot: URL {
        AppStoragePaths.rulesRoot
    }

    static func availableDiskSpace() -> Int64 {
        let values = try? storageRoot.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? -1
    }
}
