import Foundation
import Observation

final class AsyncSessionOwner: @unchecked Sendable {
    private let lock = NSLock()
    private let token = UUID()
    private var version = 0
    private var isClosed = false

    struct Session: Sendable {
        let owner: UUID
        let version: Int
    }

    func begin() -> Session? {
        lock.lock()
        defer { lock.unlock() }
        guard !isClosed else { return nil }
        version += 1
        return Session(owner: token, version: version)
    }

    func isActive(_ session: Session) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return !isClosed && session.owner == token && session.version == version
    }

    func cancel() {
        lock.lock()
        if !isClosed { version += 1 }
        lock.unlock()
    }

    func close() {
        lock.lock()
        guard !isClosed else {
            lock.unlock()
            return
        }
        isClosed = true
        version += 1
        lock.unlock()
    }
}

@MainActor
@Observable
final class PluginSearchService {
    private(set) var responses: [PluginSearchResponse] = []
    private(set) var statuses: [String: PluginSearchStatus] = [:]
    @ObservationIgnored private var responsesByPlugin: [String: [SearchItem]] = [:]

    private let plugins: PluginsController
    private let engine: RuleEngine
    private var cancelToken = RuleCancelToken()
    private var querySessions: [String: AsyncSessionOwner] = [:]
    private var activeSearchTask: Task<Void, Never>?

    private struct SourceSearchTimeoutError: Error {}

    private var searchGeneration = 0

    private static let sourceTimeout: TimeInterval = 15
    private static let maxConcurrentSearches = 6

    init(plugins: PluginsController, engine: RuleEngine = RuleEngine()) {
        self.plugins = plugins
        self.engine = engine
    }

    func status(for pluginName: String) -> PluginSearchStatus? {
        statuses[pluginName]
    }

    func responses(for pluginName: String) -> [SearchItem] {
        _ = responses
        return responsesByPlugin[pluginName] ?? []
    }

    func querySource(_ keyword: String, pluginName: String) async {
        guard let plugin = plugins.plugin(named: pluginName) else { return }
        resetCancelTokenIfNeeded()
        removeResponse(for: pluginName)
        statuses[pluginName] = .pending
        await queryPlugin(plugin, keyword: keyword)
    }

    func applyHarvestedSearchResult(pluginName: String, html: String) async -> Bool {
        guard let plugin = plugins.plugin(named: pluginName) else { return false }
        let config = RuleExecutionConfig(plugin: plugin)
        guard let result = await engine.tryParseHarvestedSearch(config, raw: html) else { return false }
        statuses[pluginName] = .success
        plugins.validityTracker.markSearchValid(pluginName)
        setResponse(result)
        return true
    }

    func queryAllSource(_ keyword: String) async {
        activeSearchTask?.cancel()
        activeSearchTask = nil
        searchGeneration += 1
        let generation = searchGeneration
        clearResponses()
        statuses.removeAll()
        resetCancelTokenIfNeeded()
        let token = cancelToken
        let snapshot = plugins.pluginList
        for plugin in snapshot {
            statuses[plugin.name] = .pending
        }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            await withTaskGroup(of: Void.self) { group in
                var nextIndex = 0
                var inFlight = 0

                while nextIndex < snapshot.count,
                      inFlight < Self.maxConcurrentSearches,
                      !Task.isCancelled,
                      !token.isCancelled,
                      generation == self.searchGeneration {
                    let plugin = snapshot[nextIndex]
                    nextIndex += 1
                    inFlight += 1
                    group.addTask {
                        await self.queryPlugin(plugin, keyword: keyword, generation: generation)
                    }
                }

                while inFlight > 0 {
                    await group.next()
                    inFlight -= 1
                    if nextIndex < snapshot.count,
                       !Task.isCancelled,
                       !token.isCancelled,
                       generation == self.searchGeneration {
                        let plugin = snapshot[nextIndex]
                        nextIndex += 1
                        inFlight += 1
                        group.addTask {
                            await self.queryPlugin(plugin, keyword: keyword, generation: generation)
                        }
                    }
                }
            }
            if self.searchGeneration == generation {
                self.activeSearchTask = nil
            }
        }
        activeSearchTask = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
    }

    private func queryPlugin(_ plugin: Plugin, keyword: String, generation: Int? = nil) async {
        let owner = querySessions[plugin.name] ?? {
            let created = AsyncSessionOwner()
            querySessions[plugin.name] = created
            return created
        }()
        guard let session = owner.begin() else { return }
        let engine = self.engine
        let config = RuleExecutionConfig(plugin: plugin)
        let token = self.cancelToken
        let timeout = Self.sourceTimeout
        do {
            let trace = try await withThrowingTaskGroup(of: RuleSearchTrace.self) { group in
                group.addTask {
                    try await engine.search(config, keyword: keyword, cancelToken: token)
                }
                group.addTask {
                    try await Task.sleep(for: .seconds(timeout))
                    throw SourceSearchTimeoutError()
                }
                defer { group.cancelAll() }
                guard let result = try await group.next() else {
                    throw CancellationError()
                }
                return result
            }
            guard !Task.isCancelled, owner.isActive(session) else { return }
            if let generation, generation != searchGeneration { return }
            if trace.response.data.isEmpty {
                statuses[plugin.name] = .noResult
            } else {
                statuses[plugin.name] = .success
                plugins.validityTracker.markSearchValid(plugin.name)
            }
            setResponse(trace.response)
        } catch is SourceSearchTimeoutError {
            guard owner.isActive(session) else { return }
            if let generation, generation != searchGeneration { return }
            KazumiLog.plugin.warning(
                "PluginSearchService: \(plugin.name, privacy: .public) timed out after \(Int(Self.sourceTimeout))s"
            )
            KazumiLogBuffer.plugin("规则检索超时（\(Int(Self.sourceTimeout)) 秒）：\(plugin.name)")
            statuses[plugin.name] = .error
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, owner.isActive(session) else { return }
            if let generation, generation != searchGeneration { return }
            handleSearchError(plugin, error: error)
        }
    }

    private func setResponse(_ response: PluginSearchResponse) {
        responses.removeAll { $0.pluginName == response.pluginName }
        responses.append(response)
        responsesByPlugin[response.pluginName] = response.data
    }

    private func removeResponse(for pluginName: String) {
        responses.removeAll { $0.pluginName == pluginName }
        responsesByPlugin.removeValue(forKey: pluginName)
    }

    private func clearResponses() {
        responses.removeAll()
        responsesByPlugin.removeAll()
    }

    private func handleSearchError(_ plugin: Plugin, error: Error) {
        switch error {
        case RuleError.captchaRequired(let name):
            KazumiLog.plugin.info("PluginSearchService: captcha required for \(name, privacy: .public)")
            statuses[name] = .captcha
        case RuleError.noResult(let name):
            KazumiLog.plugin.info("PluginSearchService: no results for \(name, privacy: .public)")
            statuses[name] = .noResult
        case RuleError.searchFailed(let name, let message):
            KazumiLog.plugin.warning("PluginSearchService: search error for \(name, privacy: .public)")
            if let message, !message.isEmpty {
                KazumiLogBuffer.plugin("规则检索失败（\(name)）：\(message)")
            } else {
                KazumiLogBuffer.plugin("规则检索失败（\(name)）")
            }
            statuses[name] = .error
        default:
            KazumiLog.plugin.warning("PluginSearchService: search error for \(plugin.name, privacy: .public)")
            KazumiLogBuffer.plugin("规则检索异常（\(plugin.name)）：\(error.localizedDescription)")
            statuses[plugin.name] = .error
        }
    }

    func cancel() {
        activeSearchTask?.cancel()
        activeSearchTask = nil
        searchGeneration += 1
        cancelToken.cancel()
        for owner in querySessions.values { owner.cancel() }
    }

    private func resetCancelTokenIfNeeded() {
        guard cancelToken.isCancelled else { return }
        cancelToken = RuleCancelToken()
    }
}
// MARK: - 验证码接管

@MainActor
extension PluginSearchService {
    func makeCaptchaFlow(for pluginName: String, keyword: String) -> CaptchaFlow? {
        guard let plugin = plugins.plugin(named: pluginName) else { return nil }
        guard plugin.antiCrawlerConfig.enabled else { return nil }
        let flow = CaptchaFlow(plugin: plugin, keyword: keyword) { [weak self] html in
            guard let self else { return }
            Task { @MainActor [weak self] in
                guard let self else { return }
                if await self.applyHarvestedSearchResult(pluginName: pluginName, html: html) { return }
                await self.querySource(keyword, pluginName: pluginName)
            }
        }
        return flow
    }

    var captchaPluginNames: [String] {
        statuses.compactMap { name, status in status == .captcha ? name : nil }
    }
}
