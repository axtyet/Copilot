import Foundation
import Observation

enum PluginUpdateAvailability: Sendable {
    case unknown
    case notInCatalog
    case latest
    case updatable
}

enum PluginCatalogItemStatus: Sendable {
    case install
    case installed
    case update
}

enum PluginUpdateResult: Sendable {
    case updated
    case requiresNewerClient
    case failed
    case notNewer
}

struct PluginBatchUpdateResult: Sendable {
    var candidates: Int
    var updated: Int
    var requiresNewerClient: Int
    var failed: Int
    var notNewer: Int

    var hasNoCandidates: Bool { candidates == 0 }
}

enum PluginControllerError: Error, LocalizedError, Sendable {
    case catalogNotLoaded
    case persistence(String)

    var errorDescription: String? {
        switch self {
        case .catalogNotLoaded: String(localized: "规则目录尚未加载")
        case .persistence(let message): message
        }
    }
}

private struct CatalogSourceFailure: Error, LocalizedError, Sendable {
    let message: String
    var errorDescription: String? { message }
}

@MainActor
@Observable
final class PluginsController {
    typealias CatalogLoader = @Sendable (PluginCatalogSource) async throws -> [PluginHTTPItem]
    typealias PluginLoader = @Sendable (String, PluginCatalogSource) async throws -> Plugin

    static var defaultFileURL: URL {
        AppStoragePaths.rulesRoot
            .appending(path: "v2", directoryHint: .isDirectory)
            .appending(path: "plugins.json")
    }

    private static let catalogMaxAge: TimeInterval = 5 * 60
    private static let maxConcurrentRuleDownloads = 4

    private(set) var pluginList: [Plugin] = [] {
        didSet { rebuildPluginsIndex() }
    }
    private(set) var pluginHTTPList: [PluginHTTPItem] = []
    let validityTracker = PluginValidityTracker()

    @ObservationIgnored private var pluginsByName: [String: Plugin] = [:]
    private var catalogByName: [String: PluginHTTPItem] = [:]
    private var catalogRefreshedAt: Date?
    private var catalogSources: [PluginCatalogSource]?
    @ObservationIgnored private var inFlightCatalogTask: Task<[PluginHTTPItem], Error>?
    @ObservationIgnored private var inFlightCatalogSources: [PluginCatalogSource]?

    private let fileURL: URL
    private let catalogLoader: CatalogLoader
    private let pluginLoader: PluginLoader
    private let errorReporter: @Sendable (String, Error) -> Void
    @ObservationIgnored private var mutations: Task<Void, Never> = Task {}

    init(
        fileURL: URL = PluginsController.defaultFileURL,
        catalogLoader: @escaping CatalogLoader = { source in try await PluginCatalogAPI().getPluginList(from: source) },
        pluginLoader: @escaping PluginLoader = { name, source in try await PluginCatalogAPI().getPlugin(name: name, from: source) },
        errorReporter: (@Sendable (String, Error) -> Void)? = nil
    ) {
        self.fileURL = fileURL
        self.catalogLoader = catalogLoader
        self.pluginLoader = pluginLoader
        self.errorReporter = errorReporter ?? { message, error in
            KazumiLog.plugin.error("\(message, privacy: .public): \(error.localizedDescription, privacy: .public)")
        }
    }

    func load() {
        pluginList = []
        if FileManager.default.fileExists(atPath: fileURL.path(percentEncoded: false)) {
            do {
                let text = try String(contentsOf: fileURL, encoding: .utf8)
                let decoded = try JSONValue.decode(text)
                var loaded = (decoded.arrayValue ?? []).map(Plugin.init(json:))
                var repairedCount = 0
                for index in loaded.indices where loaded[index].repairMangledQueryNumbers() {
                    repairedCount += 1
                }
                pluginList = loaded
                if repairedCount > 0 {
                    KazumiLog.plugin.info("Plugin: repaired mangled numeric query values in \(repairedCount) rule(s)")
                    do {
                        try self.persist()
                    } catch {
                        self.errorReporter("Plugin: failed to persist repaired rules", error)
                    }
                }
                KazumiLog.plugin.info("Plugin: Current Plugin number: \(self.pluginList.count)")
            } catch {
                errorReporter("Plugin: failed to read rule file", error)
            }
        } else {
            migrateLegacyPlugins()
        }
    }

    private func migrateLegacyPlugins() {
        let legacyDirectory = fileURL.deletingLastPathComponent().deletingLastPathComponent()
        guard let entries = try? FileManager.default.contentsOfDirectory(
            at: legacyDirectory,
            includingPropertiesForKeys: nil
        ) else {
            return
        }
        var migrated: [Plugin] = []
        var migratedURLs: [URL] = []
        for url in entries where url.pathExtension == "json" {
            do {
                let decoded = try JSONValue.decode(try String(contentsOf: url, encoding: .utf8))
                migrated.append(Plugin(json: decoded))
                migratedURLs.append(url)
            } catch {
                errorReporter("Plugin: failed to migrate legacy rule \(url.lastPathComponent)", error)
            }
        }
        guard !migrated.isEmpty else { return }
        let legacyURLs = migratedURLs
        pluginList = migrated
        let snapshot = migrated
        let targetURL = fileURL
        mutations = Task { @MainActor [weak self] in
            guard let self else { return }
            switch await Self.writeInBackground(snapshot, to: targetURL) {
            case .success:
                for url in legacyURLs {
                    try? FileManager.default.removeItem(at: url)
                }
            case .failure(let error):
                self.errorReporter("Plugin: failed to persist migrated rules", error)
            }
        }
    }

    // MARK: - 查询

    private func rebuildPluginsIndex() {
        var index: [String: Plugin] = [:]
        index.reserveCapacity(pluginList.count)
        for plugin in pluginList {
            let key = pluginNameKey(plugin.name)
            if index[key] == nil {
                index[key] = plugin
            }
        }
        pluginsByName = index
    }

    func plugin(named name: String) -> Plugin? {
        _ = pluginList
        return pluginsByName[pluginNameKey(name)]
    }

    func isInstalled(_ name: String) -> Bool {
        plugin(named: name) != nil
    }

    var isCatalogFresh: Bool {
        guard let catalogSources,
              catalogSources == KazumiEndpoints.pluginShopSources,
              let refreshedAt = catalogRefreshedAt else { return false }
        return Date().timeIntervalSince(refreshedAt) < Self.catalogMaxAge
    }

    func catalogSourceName(for pluginName: String) -> String? {
        let name = catalogByName[pluginNameKey(pluginName)]?.sourceName ?? ""
        return name.isEmpty ? nil : name
    }

    func pluginStatus(_ item: PluginHTTPItem) -> PluginCatalogItemStatus {
        guard let local = plugin(named: item.name) else { return .install }
        return remoteIsNewer(local: local.version, remote: item.version) ? .update : .installed
    }

    func pluginUpdateStatus(_ plugin: Plugin) -> PluginUpdateAvailability {
        guard catalogRefreshedAt != nil else { return .unknown }
        guard let remote = catalogByName[pluginNameKey(plugin.name)] else { return .notInCatalog }
        return remoteIsNewer(local: plugin.version, remote: remote.version) ? .updatable : .latest
    }

    var updatablePluginCount: Int {
        updatablePluginNames().count
    }

    func updatablePluginNames() -> [String] {
        pluginList.compactMap { plugin in
            guard pluginUpdateStatus(plugin) == .updatable,
                  let remote = catalogByName[pluginNameKey(plugin.name)] else { return nil }
            return remote.name
        }
    }

    private func remoteIsNewer(local: String, remote: String) -> Bool {
        VersionCompare.needUpdate(local: local, remote: remote)
    }
    // MARK: - 变更（串行 + 失败回滚）

    func removePlugin(_ plugin: Plugin) async throws {
        let key = pluginNameKey(plugin.name)
        try await mutate("Plugin: failed to persist rule removal") {
            self.pluginList.removeAll { pluginNameKey($0.name) == key }
        }
    }

    func updatePlugin(_ plugin: Plugin) async throws {
        try await mutate("Plugin: failed to persist rule update") {
            self.replacePlugin(plugin)
        }
    }

    func updatePlugins(_ plugins: [Plugin]) async throws {
        try await mutate("Plugin: failed to persist imported rules") {
            for plugin in plugins { self.replacePlugin(plugin) }
        }
    }

    func removePlugins(named names: Set<String>) async throws {
        let keys = Set(names.map(pluginNameKey))
        try await mutate("Plugin: failed to persist batch rule removal") {
            self.pluginList.removeAll { keys.contains(pluginNameKey($0.name)) }
        }
    }

    func move(fromOffsets source: IndexSet, toOffset destination: Int) async throws {
        let previous = pluginList
        pluginList.move(fromOffsets: source, toOffset: destination)
        let revision = reorderRevision &+ 1
        reorderRevision = revision
        do {
            try await enqueue {
                let snapshotToWrite = self.pluginList
                let targetURL = self.fileURL
                return await Self.writeInBackground(snapshotToWrite, to: targetURL)
            }
        } catch {
            if revision == reorderRevision { pluginList = previous }
            errorReporter("Plugin: failed to persist rule order", error)
            throw error
        }
    }

    private var reorderRevision = 0

    private func replacePlugin(_ plugin: Plugin) {
        let key = pluginNameKey(plugin.name)
        if let index = pluginList.firstIndex(where: { pluginNameKey($0.name) == key }) {
            pluginList[index] = plugin
        } else {
            pluginList.append(plugin)
        }
    }

    private func mutate(_ errorMessage: String, _ body: @escaping @Sendable @MainActor () -> Void) async throws {
        try await enqueue {
            let previous = self.pluginList
            body()
            let snapshot = self.pluginList
            let targetURL = self.fileURL
            let result = await Self.writeInBackground(snapshot, to: targetURL)
            if case .failure(let error) = result {
                self.pluginList = previous
                self.errorReporter(errorMessage, error)
            }
            return result
        }
    }

    private func enqueue(
        _ operation: @escaping @MainActor @Sendable () async -> Result<Void, Error>
    ) async throws {
        let previous = mutations
        let task = Task { @MainActor () -> Result<Void, Error> in
            await previous.value
            return await operation()
        }
        mutations = Task { @MainActor in
            _ = await task.value
        }
        try await task.value.get()
    }

    nonisolated private static func writeInBackground(
        _ plugins: [Plugin],
        to fileURL: URL
    ) async -> Result<Void, Error> {
        do {
            try Self.write(plugins, to: fileURL)
            return .success(())
        } catch {
            return .failure(error)
        }
    }

    @discardableResult
    nonisolated private static func write(_ plugins: [Plugin], to fileURL: URL) throws -> URL {
        let payload = JSONValue.array(plugins.map { $0.toJSON() })
        let text = payload.serialized(pretty: false)
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data(text.utf8).write(to: fileURL, options: .atomic)
        KazumiLog.plugin.info("Plugin: updated plugin file plugins.json")
        return fileURL
    }

    private func persist(_ plugins: [Plugin]? = nil) throws {
        try Self.write(plugins ?? pluginList, to: fileURL)
    }

    // MARK: - 规则目录

    func refreshPluginCatalog() async throws -> [PluginHTTPItem] {
        let sources = KazumiEndpoints.pluginShopSources
        if let existing = inFlightCatalogTask {
            if inFlightCatalogSources == sources {
                return try await existing.value
            }
            _ = try? await existing.value
            return try await refreshPluginCatalog()
        }
        let loader = catalogLoader
        let task = Task<[PluginHTTPItem], Error> { @MainActor in
            let results = await Self.loadCatalog(sources: sources, loader: loader)
            self.inFlightCatalogTask = nil
            self.inFlightCatalogSources = nil
            guard sources == KazumiEndpoints.pluginShopSources else {
                return try await self.refreshPluginCatalog()
            }
            var perSource: [Int: [PluginHTTPItem]] = [:]
            var firstFailure: String?
            var successCount = 0
            for (index, result) in results.enumerated() {
                switch result {
                case .success(let items):
                    perSource[index] = items
                    successCount += 1
                case .failure(let failure):
                    if firstFailure == nil { firstFailure = failure.message }
                }
            }
            if !sources.isEmpty, successCount == 0 {
                let failure = CatalogSourceFailure(message: firstFailure ?? "规则仓库访问失败")
                self.errorReporter("Plugin: failed to refresh rule catalog", failure)
                throw failure
            }
            var catalog: [PluginHTTPItem] = []
            var seen: Set<String> = []
            for index in sources.indices {
                guard let items = perSource[index] else { continue }
                for var item in items {
                    let key = pluginNameKey(item.name)
                    guard seen.insert(key).inserted else { continue }
                    if item.sourceName.isEmpty { item.sourceName = sources[index].name }
                    if item.sourceURL.isEmpty { item.sourceURL = sources[index].url }
                    catalog.append(item)
                }
            }
            if let firstFailure, successCount > 0 {
                KazumiLog.plugin.warning(
                    "Plugin: one repository failed to refresh: \(firstFailure, privacy: .public)"
                )
            }
            self.catalogByName = Dictionary(
                catalog.map { (pluginNameKey($0.name), $0) },
                uniquingKeysWith: { _, latest in latest }
            )
            self.pluginHTTPList = catalog
            self.catalogRefreshedAt = Date()
            self.catalogSources = sources
            return catalog
        }
        inFlightCatalogTask = task
        inFlightCatalogSources = sources
        return try await task.value
    }

    private nonisolated static func loadCatalog(
        sources: [PluginCatalogSource],
        loader: @escaping CatalogLoader
    ) async -> [Result<[PluginHTTPItem], CatalogSourceFailure>] {
        guard !sources.isEmpty else { return [] }
        var results = [Result<[PluginHTTPItem], CatalogSourceFailure>?](
            repeating: nil,
            count: sources.count
        )
        await withTaskGroup(
            of: (Int, Result<[PluginHTTPItem], CatalogSourceFailure>).self
        ) { group in
            for (index, source) in sources.enumerated() {
                group.addTask {
                    do {
                        let items = try await loader(source)
                        return (index, .success(items))
                    } catch {
                        return (index, .failure(CatalogSourceFailure(message: error.localizedDescription)))
                    }
                }
            }
            for await (index, result) in group {
                results[index] = result
            }
        }
        return results.compactMap { $0 }
    }

    func ensurePluginCatalog() async throws -> [PluginHTTPItem] {
        if isCatalogFresh { return pluginHTTPList }
        return try await refreshPluginCatalog()
    }

    func checkPluginUpdatesOnStartup(enabled: Bool) async -> Int {
        guard enabled else { return 0 }
        _ = try? await refreshPluginCatalog()
        return updatablePluginNames().count
    }

    // MARK: - 更新

    @discardableResult
    func tryUpdatePlugin(named name: String) async -> PluginUpdateResult {
        if catalogByName.isEmpty || catalogRefreshedAt == nil {
            _ = try? await ensurePluginCatalog()
        }
        let catalogName = catalogByName[pluginNameKey(name)]?.name ?? name
        let attempt = await prepareUpdate(named: catalogName)
        guard case .updated = attempt.result, let plugin = attempt.plugin else {
            return attempt.result
        }
        do {
            try await mutate("Plugin: failed to persist downloaded rule \(catalogName)") {
                self.replacePlugin(plugin)
            }
            return .updated
        } catch {
            return .failed
        }
    }

    @discardableResult
    func tryUpdateAllPlugins(ensureCatalog: Bool = true) async throws -> PluginBatchUpdateResult {
        if ensureCatalog {
            _ = try await ensurePluginCatalog()
        } else if catalogRefreshedAt == nil {
            throw PluginControllerError.catalogNotLoaded
        }

        let candidates = updatablePluginNames()
        let attempts = await prepareUpdates(names: candidates)
        var updated: [Plugin] = []
        var result = PluginBatchUpdateResult(
            candidates: candidates.count,
            updated: 0,
            requiresNewerClient: 0,
            failed: 0,
            notNewer: 0
        )
        for attempt in attempts {
            switch attempt.result {
            case .updated:
                result.updated += 1
                if let plugin = attempt.plugin { updated.append(plugin) }
            case .requiresNewerClient:
                result.requiresNewerClient += 1
            case .failed:
                result.failed += 1
            case .notNewer:
                result.notNewer += 1
            }
        }
        if !updated.isEmpty {
            try await mutate("Plugin: failed to persist batch rule update") {
                for plugin in updated { self.replacePlugin(plugin) }
            }
        }
        return result
    }

    private struct UpdateAttempt: Sendable {
        var result: PluginUpdateResult
        var plugin: Plugin?
    }

    private func prepareUpdate(named name: String) async -> UpdateAttempt {
        let key = pluginNameKey(name)
        let source = catalogSource(forPluginKey: key)
        let remotePlugin: Plugin
        do {
            remotePlugin = try await pluginLoader(name, source)
        } catch {
            errorReporter("Plugin: failed to download rule \(name)", error)
            return UpdateAttempt(result: .failed, plugin: nil)
        }
        if remotePlugin.name.isEmpty || pluginNameKey(remotePlugin.name) != pluginNameKey(name) {
            errorReporter(
                "Plugin: rejected mismatched rule payload",
                PluginControllerError.persistence("Downloaded rule name \(remotePlugin.name) does not match \(name)")
            )
            return UpdateAttempt(result: .failed, plugin: nil)
        }
        var remote = remotePlugin
        remote.name = name
        if remote.requiresNewerClient {
            return UpdateAttempt(result: .requiresNewerClient, plugin: nil)
        }
        if let local = plugin(named: name), !remoteIsNewer(local: local.version, remote: remote.version) {
            return UpdateAttempt(result: .notNewer, plugin: nil)
        }
        return UpdateAttempt(result: .updated, plugin: remote)
    }

    private func catalogSource(forPluginKey key: String) -> PluginCatalogSource {
        let sources = KazumiEndpoints.pluginShopSources
        if let sourceURL = catalogByName[key]?.sourceURL,
           !sourceURL.isEmpty,
           let match = sources.first(where: { $0.url == sourceURL }) {
            return match
        }
        if let first = sources.first {
            return first
        }
        return PluginCatalogSource(
            url: KazumiEndpoints.officialPluginShopIndex,
            name: RulesRepositoryStore.builtInName,
            isBuiltIn: true
        )
    }

    private func prepareUpdate(index: Int, names: [String]) async -> UpdateAttempt {
        await prepareUpdate(named: names[index])
    }

    private func prepareUpdates(names: [String]) async -> [UpdateAttempt] {
        guard !names.isEmpty else { return [] }
        let maxConcurrent = Self.maxConcurrentRuleDownloads
        return await withTaskGroup(of: (Int, UpdateAttempt).self) { group in
            var results = [UpdateAttempt?](repeating: nil, count: names.count)
            var nextIndex = 0
            var inFlight = 0

            while nextIndex < names.count, inFlight < maxConcurrent {
                let index = nextIndex
                nextIndex += 1
                inFlight += 1
                group.addTask {
                    (index, await self.prepareUpdate(index: index, names: names))
                }
            }

            while inFlight > 0 {
                if let (index, attempt) = await group.next() {
                    results[index] = attempt
                }
                inFlight -= 1
                if nextIndex < names.count {
                    let index = nextIndex
                    nextIndex += 1
                    inFlight += 1
                    group.addTask {
                        (index, await self.prepareUpdate(index: index, names: names))
                    }
                }
            }
            return results.compactMap { $0 }
        }
    }
}
