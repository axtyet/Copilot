import Foundation

struct RuleEngine: Sendable {
    private let requestExecutor: any RuleRequestExecutor
    private let apiStrategy: ApiRuleStrategy
    private let xpathStrategy: XPathRuleStrategy
    private let logFailures: Bool

    init(
        requestExecutor: (any RuleRequestExecutor)? = nil,
        apiStrategy: ApiRuleStrategy = ApiRuleStrategy(),
        xpathStrategy: XPathRuleStrategy = XPathRuleStrategy(),
        logFailures: Bool = true
    ) {
        self.requestExecutor = requestExecutor ?? RuleHTTPClient.shared
        self.apiStrategy = apiStrategy
        self.xpathStrategy = xpathStrategy
        self.logFailures = logFailures
    }

    func search(
        _ config: RuleExecutionConfig,
        keyword: String,
        cancelToken: RuleCancelToken? = nil,
        includeFragments: Bool = false
    ) async throws -> RuleSearchTrace {
        let request: PreparedRuleRequest
        do {
            request = config.searchMode == .api
                ? try apiStrategy.prepareRequest(config.searchApiConfig.request, variables: ["keyword": .string(keyword)])
                : try xpathStrategy.prepareSearchRequest(config, keyword: keyword)
        } catch {
            logFailure(config, "search request preparation", error)
            throw RuleError.searchFailed(plugin: config.pluginName, cause: describe(error))
        }

        let raw: String
        var failureBody: String?
        do {
            raw = try await execute(
                request,
                config: config,
                phase: "search request",
                cancelToken: cancelToken,
                wrap: { error in
                    if let networkError = error as? NetworkError,
                       case .badResponse(_, let body, _) = networkError {
                        failureBody = body
                    }
                    return RuleError.searchFailed(plugin: config.pluginName, cause: describe(error))
                }
            )
        } catch let error as RuleError {
            if isCaptchaChallengeResponse(error, body: failureBody, config: config) {
                throw RuleError.captchaRequired(plugin: config.pluginName)
            }
            throw error
        }

        do {
            let parsed = config.searchMode == .api
                ? try apiStrategy.parseSearch(raw, config: config.searchApiConfig, includeFragments: includeFragments)
                : try xpathStrategy.parseSearch(raw, config: config, includeFragments: includeFragments)
            if parsed.items.isEmpty {
                throw RuleError.noResult(plugin: config.pluginName)
            }
            logDiagnostics(config, "search", parsed.diagnostics)
            return RuleSearchTrace(
                rawResponse: raw,
                response: PluginSearchResponse(pluginName: config.pluginName, data: parsed.items),
                matchedFragments: parsed.matchedFragments,
                diagnostics: parsed.diagnostics
            )
        } catch let error as RuleError {
            throw error
        } catch {
            if isCancellation(error) { throw error }
            logFailure(config, "search response parsing", error)
            throw RuleError.searchFailed(plugin: config.pluginName, cause: describe(error))
        }
    }

    func tryParseHarvestedSearch(_ config: RuleExecutionConfig, raw: String) async -> PluginSearchResponse? {
        if raw.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return nil }
        if config.searchMode == .api || config.usePost { return nil }
        do {
            let parsed = try self.xpathStrategy.parseSearch(raw, config: config, includeFragments: false)
            if parsed.items.isEmpty { return nil }
            self.logDiagnostics(config, "harvested search", parsed.diagnostics)
            return PluginSearchResponse(pluginName: config.pluginName, data: parsed.items)
        } catch {
            if self.logFailures {
                KazumiLog.plugin.info(
                    "Plugin: \(config.pluginName, privacy: .public) harvested page not parseable, falling back to re-search"
                )
            }
            return nil
        }
    }

    func queryChapters(
        _ config: RuleExecutionConfig,
        source: String,
        cancelToken: RuleCancelToken? = nil
    ) async throws -> RuleChapterTrace {
        let request: PreparedRuleRequest
        do {
            request = config.chapterMode == .api
                ? try apiStrategy.prepareRequest(config.chapterApiConfig.request, variables: ["source": .string(source)])
                : try xpathStrategy.prepareChapterRequest(config, source: source)
        } catch {
            logFailure(config, "chapter request preparation", error)
            throw RuleError.chapterFailed(plugin: config.pluginName, cause: describe(error))
        }

        let raw = try await execute(
            request,
            config: config,
            phase: "chapter request",
            cancelToken: cancelToken,
            wrap: { RuleError.chapterFailed(plugin: config.pluginName, cause: describe($0)) }
        )

        do {
            let parsed = config.chapterMode == .api
                ? try apiStrategy.parseChapters(
                    raw,
                    config: config.chapterApiConfig,
                    source: source,
                    baseUrl: config.baseUrl
                )
                : try xpathStrategy.parseChapters(raw, config: config)
            if parsed.roads.isEmpty {
                if logFailures {
                    KazumiLog.plugin.warning(
                        "Plugin: \(config.pluginName, privacy: .public) chapter parsed to 0 roads, raw \(raw.count, privacy: .public) bytes, source \(source, privacy: .public)"
                    )
                }
                throw RuleError.chapterFailed(plugin: config.pluginName, cause: nil)
            }
            logDiagnostics(config, "chapter", parsed.diagnostics)
            return RuleChapterTrace(
                rawResponse: raw,
                roads: parsed.roads,
                diagnostics: parsed.diagnostics
            )
        } catch let error as RuleError {
            throw error
        } catch {
            if isCancellation(error) { throw error }
            logFailure(config, "chapter response parsing", error)
            throw RuleError.chapterFailed(plugin: config.pluginName, cause: describe(error))
        }
    }

    // MARK: - Internals

    private func execute(
        _ request: PreparedRuleRequest,
        config: RuleExecutionConfig,
        phase: String,
        cancelToken: RuleCancelToken?,
        wrap: (Error) -> RuleError
    ) async throws -> String {
        if let cancelToken, cancelToken.isCancelled { throw NetworkError.cancelled }
        do {
            return try await requestExecutor.execute(request, config: config)
        } catch {
            if isCancellation(error) { throw error }
            logFailure(config, phase, error)
            throw wrap(error)
        }
    }

    private func isCancellation(_ error: Error) -> Bool {
        guard let networkError = error as? NetworkError else { return false }
        return networkError.isCancellation
    }

    private func isCaptchaChallengeResponse(_ error: RuleError, body: String?, config: RuleExecutionConfig) -> Bool {
        guard config.searchMode == .xpath, config.antiCrawlerConfig.enabled else { return false }
        guard case .searchFailed = error, let body else { return false }
        if body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
        return xpathStrategy.detectsCaptchaChallenge(body, config: config.antiCrawlerConfig)
    }

    private func logDiagnostics(_ config: RuleExecutionConfig, _ phase: String, _ diagnostics: [String]) {
        guard logFailures, !diagnostics.isEmpty else { return }
        let preview = diagnostics.prefix(3).joined(separator: "; ")
        KazumiLog.plugin.warning(
            "Plugin: \(config.pluginName, privacy: .public) \(phase, privacy: .public) skipped \(diagnostics.count) node(s): \(preview, privacy: .public)"
        )
    }

    private func logFailure(_ config: RuleExecutionConfig, _ phase: String, _ error: Error) {
        guard logFailures else { return }
        KazumiLog.plugin.warning(
            "Plugin: \(config.pluginName, privacy: .public) \(phase, privacy: .public) failed: \(describe(error), privacy: .public)"
        )
    }

    private func describe(_ error: Error) -> String {
        if let localized = error as? LocalizedError, let description = localized.errorDescription {
            return description
        }
        return String(describing: error)
    }
}
