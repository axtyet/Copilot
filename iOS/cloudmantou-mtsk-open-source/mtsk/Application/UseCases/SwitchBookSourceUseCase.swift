//
//  SwitchBookSourceUseCase.swift
//  mtsk
//
//  Created by Codex on 2026/9/10.
//

import Foundation
import OSLog

protocol SwitchBookSourceUseCaseProtocol {
    func matchCandidates(
        title: String,
        author: String?,
        currentSourceID: String,
        expectedSourceType: String?,
        forceRefresh: Bool
    ) async throws -> [AlternativeSource]

    /// 流式版本：每个书源返回后用累积结果重新匹配并回调（对标 legado ChangeBookSourceViewModel
    /// 的 searchDataFlow，搜到一个显示一个）。返回值是最终候选列表。
    func matchCandidates(
        title: String,
        author: String?,
        currentSourceID: String,
        expectedSourceType: String?,
        forceRefresh: Bool,
        onProgress: @escaping @Sendable (CandidateSearchProgress) -> Void
    ) async throws -> [AlternativeSource]

    /// 禁用候选对应的书源（对标 legado 换源菜单"禁用书源"）。
    func disableCandidateSource(_ candidate: AlternativeSource) async throws

    /// 按书源 ID 禁用书源（用于未命中/需验证书源列表）。
    func disableSource(id sourceID: String) async throws

    /// 单源快速重新搜索，返回该源匹配结果或未命中记录。
    func retrySingleSource(
        sourceID: String,
        title: String,
        author: String?,
        currentSourceID: String,
        expectedSourceType: String?
    ) async throws -> SingleSourceRetryResult

    /// 写入最新候选与未命中快照（写入前在主线程同步校验有效性，防止取消后污染旧缓存）。
    @discardableResult
    func storeCandidatesSnapshot(
        _ candidates: [AlternativeSource],
        unmatchedSources: [UnmatchedSwitchSource],
        title: String,
        author: String?,
        currentSourceID: String,
        expectedSourceType: String?,
        shouldStore: (@MainActor @Sendable () -> Bool)?
    ) async -> Bool

    func prepareSwitch(
        candidate: AlternativeSource,
        currentDetail: BookDetailModel?,
        currentChapter: ChapterItem?,
        currentChapterIndex: Int?,
        currentOffset: Double,
        precheckContent: Bool,
        expectedSourceType: String
    ) async throws -> PreparedSourceSwitch
}

/// 换源偏好（对标 legado changeSourceCheckAuthor，默认严格校验作者）。
enum SourceSwitchPreferences {
    static let relaxAuthorMatchKey = "sourceSwitch.relaxAuthorMatch"

    static var requireAuthorMatch: Bool {
        !UserDefaults.standard.bool(forKey: relaxAuthorMatchKey)
    }
}

/// 换源搜索中未命中的启用书源（可能因 CF 盾、需登录、网络错误或无结果导致）。
struct UnmatchedSwitchSource: Identifiable, Codable, Equatable, Sendable {
    let sourceID: String
    let sourceName: String
    let failed: Bool
    var isBlocked: Bool = false
    let message: String?
    var canOpenOriginWebPage: Bool? = nil

    var id: String { sourceID }
}

struct SingleSourceRetryResult: Sendable {
    let sourceID: String
    let matchedCandidates: [AlternativeSource]
    let unmatchedSource: UnmatchedSwitchSource?
    let wasCancelled: Bool
}

/// 换源候选搜索进度。`completedSources` 是已返回（成功或失败）的书源数。
struct CandidateSearchProgress: Equatable, Sendable {
    let candidates: [AlternativeSource]
    let completedSources: Int
    let failedSources: Int
    var snapshotDate: Date? = nil
    var unmatchedSources: [UnmatchedSwitchSource] = []
}

extension SwitchBookSourceUseCaseProtocol {
    func disableCandidateSource(_ candidate: AlternativeSource) async throws {
        throw ReaderError.storageFailure("当前环境不支持禁用书源")
    }

    func disableSource(id sourceID: String) async throws {
        throw ReaderError.storageFailure("当前环境不支持禁用书源")
    }

    func retrySingleSource(
        sourceID: String,
        title: String,
        author: String?,
        currentSourceID: String,
        expectedSourceType: String?
    ) async throws -> SingleSourceRetryResult {
        SingleSourceRetryResult(sourceID: sourceID, matchedCandidates: [], unmatchedSource: nil, wasCancelled: false)
    }

    @discardableResult
    func storeCandidatesSnapshot(
        _ candidates: [AlternativeSource],
        unmatchedSources: [UnmatchedSwitchSource],
        title: String,
        author: String?,
        currentSourceID: String,
        expectedSourceType: String?,
        shouldStore: (@MainActor @Sendable () -> Bool)?
    ) async -> Bool {
        false
    }

    /// 默认实现：不支持流式的实现（含测试替身）一次性返回最终结果。
    func matchCandidates(
        title: String,
        author: String?,
        currentSourceID: String,
        expectedSourceType: String?,
        forceRefresh: Bool,
        onProgress: @escaping @Sendable (CandidateSearchProgress) -> Void
    ) async throws -> [AlternativeSource] {
        let result = try await matchCandidates(
            title: title,
            author: author,
            currentSourceID: currentSourceID,
            expectedSourceType: expectedSourceType,
            forceRefresh: forceRefresh
        )
        onProgress(CandidateSearchProgress(candidates: result, completedSources: 0, failedSources: 0))
        return result
    }
}

/// 换源某个阶段超时。每个阶段独立计时，错误信息直接说明卡在哪一步。
struct SourceSwitchStageTimeoutError: LocalizedError, Sendable {
    let stage: String
    let seconds: TimeInterval

    var errorDescription: String? {
        "\(stage)超时（\(Int(seconds)) 秒）"
    }
}

enum SourceSwitchStageTimeout {
    static let detail: TimeInterval = 30
    static let chapterList: TimeInterval = 45
    static let content: TimeInterval = 30
}

func withSwitchStageTimeout<T: Sendable>(
    stage: String,
    seconds: TimeInterval,
    operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    // 任务组会等子任务全部结束才返回；卡在同步 JS / 网络里的阶段不会响应取消，
    // 那样阶段超时形同虚设。改成到点直接放行，抛下卡住的工作。
    do {
        return try await withSearchSourceTimeout(seconds: seconds, operation: operation)
    } catch is SearchSourceTimeoutError {
        throw SourceSwitchStageTimeoutError(stage: stage, seconds: seconds)
    }
}

private func candidateResponseTimes(from reports: [SourceRunReport]) -> [String: Int] {
    var times: [String: Int] = [:]
    for report in reports where report.success {
        times[report.sourceID] = report.elapsedMs
    }
    return times
}

private func unmatchedSeverityRank(_ item: UnmatchedSwitchSource) -> Int {
    if item.isBlocked { return 2 }
    if item.failed { return 1 }
    return 0
}

/// `[empty]` 表示站点响应正常但未搜到结果，不应计入失败书源数，也不能触发全失败历史快照回退。
private func isSourceFailureReport(_ report: SourceRunReport) -> Bool {
    guard !report.success else { return false }
    let rawMessage = report.message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    return !rawMessage.hasPrefix("[empty]")
}

private func makeUnmatchedSwitchSources(
    from reports: [SourceRunReport],
    matchedCandidates: [AlternativeSource],
    currentSourceID: String,
    sourceURLByID: [String: String] = [:]
) -> [UnmatchedSwitchSource] {
    let matchedIDs = Set(matchedCandidates.map(\.sourceID))
    var entries: [String: UnmatchedSwitchSource] = [:]
    for report in reports {
        let sourceID = report.sourceID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !sourceID.isEmpty, sourceID != currentSourceID, !matchedIDs.contains(sourceID) else { continue }
        let displayName = report.sourceName.trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedName = displayName.isEmpty ? sourceID : displayName
        let rawMessage = report.message?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""

        // 搜索内核会给失败报告加上 [blocked] / [empty] / [fail] 前缀：
        // [empty] 表示站点正常但没搜到结果，不应标为失败或排到故障书源前面。
        let isEmptyResult = !report.success && rawMessage.hasPrefix("[empty]")
        let isBlocked = !report.success && rawMessage.hasPrefix("[blocked]")
        let isFailure = !report.success && !isEmptyResult

        let strippedMessage: String = {
            for prefix in ["[blocked]", "[fail]", "[empty]"] where rawMessage.hasPrefix(prefix) {
                return rawMessage.dropFirst(prefix.count).trimmingCharacters(in: .whitespacesAndNewlines)
            }
            return rawMessage
        }()

        let summaryMessage: String? = {
            if isBlocked {
                if !strippedMessage.isEmpty {
                    return "需要验证/登录 · \(String(strippedMessage.prefix(48)))"
                }
                if let code = report.responseStatusCode, code >= 400 {
                    return "HTTP \(code) · 需要过验证或登录"
                }
                return "需要过验证或登录 · 长按可打开原网页"
            }
            if isFailure {
                if let code = report.responseStatusCode, code >= 400 {
                    if !strippedMessage.isEmpty {
                        return "HTTP \(code) · \(String(strippedMessage.prefix(48)))"
                    }
                    return "HTTP \(code)（可能需要过验证或登录）"
                }
                if !strippedMessage.isEmpty {
                    return String(strippedMessage.prefix(60))
                }
                return "搜索失败（可能需要过验证或登录）"
            }
            return nil
        }()

        let item = UnmatchedSwitchSource(
            sourceID: sourceID,
            sourceName: resolvedName,
            failed: isFailure,
            isBlocked: isBlocked,
            message: summaryMessage,
            canOpenOriginWebPage: sourceURLByID[sourceID].map {
                SourceSwitchAuthLauncher.canOpenOriginWebPage(sourceURL: $0)
            }
        )
        if let existing = entries[sourceID] {
            if unmatchedSeverityRank(item) > unmatchedSeverityRank(existing) {
                entries[sourceID] = item
            }
        } else {
            entries[sourceID] = item
        }
    }
    return entries.values.sorted { lhs, rhs in
        let lhsRank = unmatchedSeverityRank(lhs)
        let rhsRank = unmatchedSeverityRank(rhs)
        if lhsRank != rhsRank { return lhsRank > rhsRank }
        return lhs.sourceName.localizedStandardCompare(rhs.sourceName) == .orderedAscending
    }
}

private func fallbackUnmatchedSwitchSources(
    from summaries: [SourceSummary],
    filter: SearchSourceTypeFilter,
    matchedCandidates: [AlternativeSource],
    currentSourceID: String
) -> [UnmatchedSwitchSource] {
    let matchedIDs = Set(matchedCandidates.map(\.sourceID))
    return summaries
        .filter { summary in
            summary.isEnabled
                && summary.alias != currentSourceID
                && !matchedIDs.contains(summary.alias)
                && filter.matches(sourceType: summary.sourceType)
        }
        .map { summary in
            UnmatchedSwitchSource(
                sourceID: summary.alias,
                sourceName: summary.name.isEmpty ? summary.alias : summary.name,
                failed: false,
                message: nil
            )
        }
        .sorted { $0.sourceName.localizedStandardCompare($1.sourceName) == .orderedAscending }
}

private final class CandidateProgressObserver: SearchProgressObserver, @unchecked Sendable {
    private let title: String
    private let author: String?
    private let currentSourceID: String
    private let requireAuthorMatch: Bool
    private let sourceURLByID: [String: String]
    private let customOrderByID: [String: Int]
    private let onProgress: @Sendable (CandidateSearchProgress) -> Void

    init(
        title: String,
        author: String?,
        currentSourceID: String,
        requireAuthorMatch: Bool,
        sourceURLByID: [String: String] = [:],
        customOrderByID: [String: Int] = [:],
        onProgress: @escaping @Sendable (CandidateSearchProgress) -> Void
    ) {
        self.title = title
        self.author = author
        self.currentSourceID = currentSourceID
        self.requireAuthorMatch = requireAuthorMatch
        self.sourceURLByID = sourceURLByID
        self.customOrderByID = customOrderByID
        self.onProgress = onProgress
    }

    func searchProgressUpdated(_ items: [SearchBookItem], reports: [SourceRunReport]) async {}

    func searchProgressUpdated(_ items: [SearchBookItem], rawItems: [SearchBookItem], reports: [SourceRunReport]) async {
        let candidates = makeAlternativeSources(
            from: rawItems,
            currentSourceID: currentSourceID,
            preferredTitle: title,
            preferredAuthor: author,
            requireAuthorMatch: requireAuthorMatch,
            responseTimes: candidateResponseTimes(from: reports),
            customOrders: customOrderByID
        )
        let unmatched = makeUnmatchedSwitchSources(
            from: reports,
            matchedCandidates: candidates,
            currentSourceID: currentSourceID,
            sourceURLByID: sourceURLByID
        )
        onProgress(CandidateSearchProgress(
            candidates: candidates,
            completedSources: reports.count,
            failedSources: reports.filter(isSourceFailureReport).count,
            unmatchedSources: unmatched
        ))
    }

    func searchFinished(isEmpty: Bool, hasMore: Bool) async {}
    func searchCancelled(reason: String?) async {}
}

struct SwitchBookSourceUseCase: SwitchBookSourceUseCaseProtocol {
    private let fetchBookDetailUseCase: FetchBookDetailUseCase
    private let fetchChapterListUseCase: FetchChapterListUseCase
    private let fetchChapterContentUseCase: FetchChapterContentUseCase
    private let searchBooksUseCase: SearchBooksUseCase?
    private let sourceRepository: SourceRepositoryProtocol?
    private let candidatesCache: SourceCandidatesCache?
    private let chapterListBudget: TimeInterval
    /// When set (production container path), errors go to AppLogger and land
    /// in diagnostic exports; otherwise they fall back to Console-only OSLog.
    private let appLogger: AppLogger?
    private static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "mtsk", category: "source-switch")

    init(
        fetchBookDetailUseCase: FetchBookDetailUseCase,
        fetchChapterListUseCase: FetchChapterListUseCase,
        fetchChapterContentUseCase: FetchChapterContentUseCase,
        searchBooksUseCase: SearchBooksUseCase? = nil,
        sourceRepository: SourceRepositoryProtocol? = nil,
        appLogger: AppLogger? = nil,
        candidatesCache: SourceCandidatesCache? = nil,
        chapterListBudget: TimeInterval = SourceSwitchStageTimeout.chapterList
    ) {
        self.fetchBookDetailUseCase = fetchBookDetailUseCase
        self.fetchChapterListUseCase = fetchChapterListUseCase
        self.fetchChapterContentUseCase = fetchChapterContentUseCase
        self.searchBooksUseCase = searchBooksUseCase
        self.sourceRepository = sourceRepository
        self.appLogger = appLogger
        self.candidatesCache = candidatesCache
        self.chapterListBudget = chapterListBudget
    }

    /// 搜索前按源类型预过滤：未知/空类型回退 .all 保持旧行为。
    /// 漫画同时接受 "comic"（BookSourceKind）与 "image"（normalizedSourceType）两种写法。
    private func searchFilter(for expectedSourceType: String?) -> SearchSourceTypeFilter {
        switch normalizedSourceType(expectedSourceType) {
        case "image", "comic", "manga", "picture", "2":
            return .comic
        case "text":
            return .text
        case "audio":
            return .audio
        default:
            return .all
        }
    }

    private func logError(_ message: String) async {
        if let appLogger {
            await appLogger.log(message, category: .sourceSwitch, level: .error)
        } else {
            Self.logger.error("\(message, privacy: .public)")
        }
    }

    private func logInfo(_ message: String) async {
        if let appLogger {
            await appLogger.log(message, category: .sourceSwitch, level: .info)
        } else {
            Self.logger.info("\(message, privacy: .public)")
        }
    }

    /// 日志里只留地址开头，data: 地址的 base64 正文很长。
    private static func brief(_ url: String?) -> String {
        guard let url, !url.isEmpty else { return "nil" }
        return url.count > 140 ? String(url.prefix(140)) + "…(\(url.count))" : url
    }

    func matchCandidates(
        title: String,
        author: String?,
        currentSourceID: String,
        expectedSourceType: String? = nil,
        forceRefresh: Bool = false
    ) async throws -> [AlternativeSource] {
        try await matchCandidates(
            title: title,
            author: author,
            currentSourceID: currentSourceID,
            expectedSourceType: expectedSourceType,
            forceRefresh: forceRefresh,
            onProgress: { _ in }
        )
    }

    func matchCandidates(
        title: String,
        author: String?,
        currentSourceID: String,
        expectedSourceType: String? = nil,
        forceRefresh: Bool = false,
        onProgress: @escaping @Sendable (CandidateSearchProgress) -> Void
    ) async throws -> [AlternativeSource] {
        guard let searchBooksUseCase else { return [] }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return [] }
        let filter = searchFilter(for: expectedSourceType)
        let requireAuthorMatch = SourceSwitchPreferences.requireAuthorMatch
        let cachedSummaries: [SourceSummary]?
        if let sourceRepository {
            cachedSummaries = try? await sourceRepository.fetchSummaries()
        } else {
            cachedSummaries = nil
        }
        let sourceRevision: String?
        if candidatesCache != nil, let sources = cachedSummaries {
            let revisions = sources.filter(\.isEnabled).sorted { $0.alias < $1.alias }.map {
                "\($0.alias.count):\($0.alias):\($0.updatedAt.timeIntervalSince1970)"
            }
            sourceRevision = ReaderContentFingerprint.make(for: revisions.joined(separator: "\n"))
        } else {
            sourceRevision = nil
        }
        try Task.checkCancellation()
        if !forceRefresh,
           let hitEntry = candidatesCache?.cachedEntry(
               title: trimmedTitle,
               author: author,
               filter: filter,
               currentSourceID: currentSourceID,
               strictAuthor: requireAuthorMatch,
               sourceRevision: sourceRevision
           ) {
            let hit = hitEntry.candidates
            let cachedUnmatched: [UnmatchedSwitchSource]
            if let preserved = hitEntry.unmatchedSources {
                let matchedIDs = Set(hit.map(\.sourceID))
                cachedUnmatched = preserved.filter { $0.sourceID != currentSourceID && !matchedIDs.contains($0.sourceID) }
            } else {
                cachedUnmatched = cachedSummaries.map {
                    fallbackUnmatchedSwitchSources(
                        from: $0,
                        filter: filter,
                        matchedCandidates: hit,
                        currentSourceID: currentSourceID
                    )
                } ?? []
            }
            onProgress(CandidateSearchProgress(
                candidates: hit,
                completedSources: 0,
                failedSources: 0,
                unmatchedSources: cachedUnmatched
            ))
            return hit
        }
        let snapshot = forceRefresh ? nil : sourceRevision.flatMap { revision in
            candidatesCache?.recentSnapshot(title: trimmedTitle, author: author, filter: filter,
                                            currentSourceID: currentSourceID, strictAuthor: requireAuthorMatch,
                                            sourceRevision: revision)
        }
        if let snapshot {
            let snapshotUnmatched: [UnmatchedSwitchSource]
            if let preserved = snapshot.unmatchedSources {
                let matchedIDs = Set(snapshot.candidates.map(\.sourceID))
                snapshotUnmatched = preserved.filter { $0.sourceID != currentSourceID && !matchedIDs.contains($0.sourceID) }
            } else {
                snapshotUnmatched = cachedSummaries.map {
                    fallbackUnmatchedSwitchSources(
                        from: $0,
                        filter: filter,
                        matchedCandidates: snapshot.candidates,
                        currentSourceID: currentSourceID
                    )
                } ?? []
            }
            onProgress(CandidateSearchProgress(
                candidates: snapshot.candidates,
                completedSources: 0,
                failedSources: 0,
                snapshotDate: snapshot.savedAt,
                unmatchedSources: snapshotUnmatched
            ))
        }
        let sourceURLByID: [String: String] = (cachedSummaries ?? []).reduce(into: [:]) { map, summary in
            map[summary.alias] = summary.sourceURL
        }
        let customOrderByID: [String: Int] = (cachedSummaries ?? []).reduce(into: [:]) { map, summary in
            map[summary.alias] = summary.customOrder
        }
        let observer = CandidateProgressObserver(
            title: trimmedTitle,
            author: author,
            currentSourceID: currentSourceID,
            requireAuthorMatch: requireAuthorMatch,
            sourceURLByID: sourceURLByID,
            customOrderByID: customOrderByID,
            onProgress: onProgress
        )
        let response = try await searchBooksUseCase.execute(
            keyword: trimmedTitle,
            sourceTypeFilter: filter,
            resultFilter: .noFilter,
            observer: observer
        )
        var candidates = makeAlternativeSources(
            from: response.rawItems,
            currentSourceID: currentSourceID,
            preferredTitle: trimmedTitle,
            preferredAuthor: author,
            requireAuthorMatch: requireAuthorMatch,
            responseTimes: candidateResponseTimes(from: response.sourceReports),
            customOrders: customOrderByID
        )
        let completedSources = response.sourceReports.count
        let failedSources = response.sourceReports.filter(isSourceFailureReport).count
        if candidates.isEmpty, completedSources > 0, failedSources == completedSources, let snapshot {
            let deduplicatedUnmatched = makeUnmatchedSwitchSources(
                from: response.sourceReports,
                matchedCandidates: snapshot.candidates,
                currentSourceID: currentSourceID,
                sourceURLByID: sourceURLByID
            )
            onProgress(CandidateSearchProgress(
                candidates: snapshot.candidates,
                completedSources: completedSources,
                failedSources: failedSources,
                snapshotDate: snapshot.savedAt,
                unmatchedSources: deduplicatedUnmatched
            ))
            return snapshot.candidates
        }
        let unmatchedSources = makeUnmatchedSwitchSources(
            from: response.sourceReports,
            matchedCandidates: candidates,
            currentSourceID: currentSourceID,
            sourceURLByID: sourceURLByID
        )
        onProgress(CandidateSearchProgress(
            candidates: candidates,
            completedSources: completedSources,
            failedSources: failedSources,
            unmatchedSources: unmatchedSources
        ))
        candidates = await enrichMissingLatestChapterTitles(
            for: candidates,
            searchTitle: trimmedTitle,
            searchAuthor: author,
            completedSources: completedSources,
            failedSources: failedSources,
            unmatchedSources: unmatchedSources,
            onProgress: onProgress
        )
        if !Task.isCancelled, !candidates.isEmpty || completedSources > failedSources {
            candidatesCache?.store(
                candidates,
                title: trimmedTitle,
                author: author,
                filter: filter,
                currentSourceID: currentSourceID,
                strictAuthor: requireAuthorMatch,
                sourceRevision: sourceRevision,
                unmatchedSources: unmatchedSources
            )
        }
        return candidates
    }

    func retrySingleSource(
        sourceID: String,
        title: String,
        author: String?,
        currentSourceID: String,
        expectedSourceType: String? = nil
    ) async throws -> SingleSourceRetryResult {
        guard let searchBooksUseCase else {
            return SingleSourceRetryResult(sourceID: sourceID, matchedCandidates: [], unmatchedSource: nil, wasCancelled: false)
        }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else {
            return SingleSourceRetryResult(sourceID: sourceID, matchedCandidates: [], unmatchedSource: nil, wasCancelled: false)
        }
        let requireAuthorMatch = SourceSwitchPreferences.requireAuthorMatch
        let cachedSummaries: [SourceSummary]?
        if let sourceRepository {
            cachedSummaries = try? await sourceRepository.fetchSummaries()
        } else {
            cachedSummaries = nil
        }
        guard !Task.isCancelled else {
            return SingleSourceRetryResult(sourceID: sourceID, matchedCandidates: [], unmatchedSource: nil, wasCancelled: true)
        }
        let sourceURLByID: [String: String] = (cachedSummaries ?? []).reduce(into: [:]) { map, summary in
            map[summary.alias] = summary.sourceURL
        }
        let customOrderByID: [String: Int] = (cachedSummaries ?? []).reduce(into: [:]) { map, summary in
            map[summary.alias] = summary.customOrder
        }
        let items: [SearchBookItem]
        let report: SourceRunReport
        do {
            (items, report) = try await searchBooksUseCase.executeSingleSource(
                sourceID: sourceID,
                keyword: trimmedTitle,
                page: 1,
                resultFilter: .noFilter
            )
        } catch is CancellationError {
            return SingleSourceRetryResult(sourceID: sourceID, matchedCandidates: [], unmatchedSource: nil, wasCancelled: true)
        }
        guard !Task.isCancelled else {
            return SingleSourceRetryResult(sourceID: sourceID, matchedCandidates: [], unmatchedSource: nil, wasCancelled: true)
        }
        let matched = makeAlternativeSources(
            from: items,
            currentSourceID: currentSourceID,
            preferredTitle: trimmedTitle,
            preferredAuthor: author,
            requireAuthorMatch: requireAuthorMatch,
            responseTimes: candidateResponseTimes(from: [report]),
            customOrders: customOrderByID
        )
        if !matched.isEmpty {
            return SingleSourceRetryResult(sourceID: sourceID, matchedCandidates: matched, unmatchedSource: nil, wasCancelled: false)
        }
        let unmatched = makeUnmatchedSwitchSources(
            from: [report],
            matchedCandidates: [],
            currentSourceID: currentSourceID,
            sourceURLByID: sourceURLByID
        ).first
        return SingleSourceRetryResult(sourceID: sourceID, matchedCandidates: [], unmatchedSource: unmatched, wasCancelled: false)
    }

    @discardableResult
    func storeCandidatesSnapshot(
        _ candidates: [AlternativeSource],
        unmatchedSources: [UnmatchedSwitchSource],
        title: String,
        author: String?,
        currentSourceID: String,
        expectedSourceType: String?,
        shouldStore: (@MainActor @Sendable () -> Bool)? = nil
    ) async -> Bool {
        guard !Task.isCancelled else { return false }
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedTitle.isEmpty else { return false }
        let filter = searchFilter(for: expectedSourceType)
        let requireAuthorMatch = SourceSwitchPreferences.requireAuthorMatch
        let cachedSummaries: [SourceSummary]?
        if let sourceRepository {
            cachedSummaries = try? await sourceRepository.fetchSummaries()
        } else {
            cachedSummaries = nil
        }
        let sourceRevision: String?
        if candidatesCache != nil, let sources = cachedSummaries {
            let revisions = sources.filter(\.isEnabled).sorted { $0.alias < $1.alias }.map {
                "\($0.alias.count):\($0.alias):\($0.updatedAt.timeIntervalSince1970)"
            }
            sourceRevision = ReaderContentFingerprint.make(for: revisions.joined(separator: "\n"))
        } else {
            sourceRevision = nil
        }
        return await MainActor.run {
            guard !Task.isCancelled else { return false }
            if let shouldStore, !shouldStore() {
                return false
            }
            candidatesCache?.store(
                candidates,
                title: trimmedTitle,
                author: author,
                filter: filter,
                currentSourceID: currentSourceID,
                strictAuthor: requireAuthorMatch,
                sourceRevision: sourceRevision,
                unmatchedSources: unmatchedSources
            )
            return true
        }
    }

    func disableCandidateSource(_ candidate: AlternativeSource) async throws {
        try await disableSource(id: candidate.sourceID)
    }

    func disableSource(id sourceID: String) async throws {
        guard let sourceRepository else {
            throw ReaderError.storageFailure("当前环境不支持禁用书源")
        }
        try await sourceRepository.disableSourceByID(sourceID)
        candidatesCache?.invalidateAll()
    }

    /// The single prepare entry point.
    ///
    /// `expectedSourceType` is part of this signature on purpose: every caller must state the
    /// book's current source type so a cross-type candidate is rejected before any network work.
    /// A `BookWorkflowContext` overload used to exist here and forwarded without that value,
    /// which made the check trivially bypassable; it was removed rather than re-added.
    func prepareSwitch(
        candidate: AlternativeSource,
        currentDetail: BookDetailModel?,
        currentChapter: ChapterItem?,
        currentChapterIndex: Int? = nil,
        currentOffset: Double = 0.0,
        precheckContent: Bool = false,
        expectedSourceType: String
    ) async throws -> PreparedSourceSwitch {
        // 换源要依次跑详情、目录（可选正文）。需要登录的聚合源会逐条线路重试同步请求，
        // 每条都等满单次超时，界面就一直停在「加载中」。给整个准备过程一个总时限，
        // 到时直接放弃卡住的请求并给出可操作的提示。
        let seconds = Self.preparationTimeout(precheckContent: precheckContent)
        do {
            return try await withSearchSourceTimeout(seconds: seconds) {
                try await self.prepareSwitchUnbounded(
                    candidate: candidate,
                    currentDetail: currentDetail,
                    currentChapter: currentChapter,
                    currentChapterIndex: currentChapterIndex,
                    currentOffset: currentOffset,
                    precheckContent: precheckContent,
                    expectedSourceType: expectedSourceType
                )
            }
        } catch is SearchSourceTimeoutError {
            await logInfo("switch timeout: candidate=\(candidate.sourceID) after=\(Int(seconds))s")
            throw ReaderError.networkFailure(
                "「\(candidate.sourceName)」换源准备超过 \(Int(seconds)) 秒未完成，可能需要先登录这个书源或当前线路较慢。可以先去书源登录，或换其他书源。"
            )
        }
    }

    static let preparationTimeout: TimeInterval = 45

    static func preparationTimeout(precheckContent: Bool) -> TimeInterval {
        precheckContent ? 60 : preparationTimeout
    }

    static func remainingChapterListBudget(
        totalBudget: TimeInterval = SourceSwitchStageTimeout.chapterList,
        elapsed: TimeInterval
    ) -> TimeInterval {
        max(0, totalBudget - max(0, elapsed))
    }

    private func prepareSwitchUnbounded(
        candidate: AlternativeSource,
        currentDetail: BookDetailModel?,
        currentChapter: ChapterItem?,
        currentChapterIndex: Int?,
        currentOffset: Double,
        precheckContent: Bool,
        expectedSourceType: String
    ) async throws -> PreparedSourceSwitch {
        var reports: [SourceRunReport] = []
        await logInfo("switch start: candidate=\(candidate.sourceID) book=\(candidate.bookName) detailUrl=\(Self.brief(candidate.detailUrl)) detailRequestUrl=\(Self.brief(candidate.detailRequestUrl)) precheck=\(precheckContent)")

        // 0. Validate source type compatibility
        let currentType = normalizedSourceType(expectedSourceType)
        guard isKnownCanonicalSourceType(currentType) else {
            throw SourceSwitchError.unknownSourceType(sourceID: candidate.sourceID, rawType: expectedSourceType)
        }

        let resolvedCandidateType: String
        let candidateRawType = candidate.sourceType?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let candidateRawType, !candidateRawType.isEmpty {
            let normalized = normalizedSourceType(candidateRawType)
            if isKnownCanonicalSourceType(normalized) {
                resolvedCandidateType = normalized
            } else if let sourceRepository,
                      let stored = try await sourceRepository.resolveBookSource(alias: candidate.sourceID) {
                let repoNormalized = normalizedSourceType(stored.normalized.sourceType)
                if isKnownCanonicalSourceType(repoNormalized) {
                    resolvedCandidateType = repoNormalized
                } else if stored.source.legadoSource != nil {
                    resolvedCandidateType = "text"
                } else {
                    throw SourceSwitchError.unknownSourceType(sourceID: candidate.sourceID, rawType: candidateRawType)
                }
            } else {
                throw SourceSwitchError.unknownSourceType(sourceID: candidate.sourceID, rawType: candidateRawType)
            }
        } else {
            if let sourceRepository,
               let stored = try await sourceRepository.resolveBookSource(alias: candidate.sourceID) {
                if stored.source.legadoSource != nil {
                    resolvedCandidateType = "text"
                } else {
                    let repoNormalized = normalizedSourceType(stored.normalized.sourceType)
                    if isKnownCanonicalSourceType(repoNormalized) {
                        resolvedCandidateType = repoNormalized
                    } else {
                        throw SourceSwitchError.unknownSourceType(sourceID: candidate.sourceID, rawType: nil)
                    }
                }
            } else {
                resolvedCandidateType = "text"
            }
        }

        if currentType != resolvedCandidateType {
            throw SourceSwitchError.incompatibleSourceType(
                current: expectedSourceType,
                candidate: candidate.sourceType ?? resolvedCandidateType
            )
        }

        // 1. Build seed book context for candidate detail request (strictly isolated from old source)
        let detailRequestBook = makeCandidateDetailBookContext(
            for: candidate,
            seedTitle: trimmedNonEmptyString(currentDetail?.displayTitle) ?? candidate.sourceName,
            author: trimmedNonEmptyString(currentDetail?.author)
        )

        // 2. Fetch candidate book detail
        let rawDetail: BookDetailModel
        do {
            let detailUseCase = fetchBookDetailUseCase
            let detailBook = detailRequestBook
            let (detailModel, detailReport) = try await withSwitchStageTimeout(
                stage: "详情请求",
                seconds: SourceSwitchStageTimeout.detail
            ) {
                try await detailUseCase.execute(
                    sourceID: candidate.sourceID,
                    detailURL: candidate.detailUrl,
                    book: detailBook
                )
            }
            rawDetail = detailModel
            reports.append(detailReport)
            await logInfo("switch stage=detail ok: candidate=\(candidate.sourceID) title=\(detailModel.displayTitle) chapterListUrl=\(Self.brief(detailModel.chapterListUrl)) url=\(Self.brief(detailModel.url))")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            await logError("switch stage=detail failed: candidateID=\(candidate.sourceID) detailUrl=\(Self.brief(candidate.detailUrl)) detailRequestUrl=\(Self.brief(candidate.detailRequestUrl)) error=\(error)")
            throw SourceSwitchError.candidateDetailFailed(error.localizedDescription)
        }

        let targetDetail = mergeDetail(
            rawDetail,
            currentDetail: currentDetail,
            candidate: candidate
        )
        let effectiveDetailURL = trimmedNonEmptyString(targetDetail.url)
            ?? trimmedNonEmptyString(candidate.detailUrl)
            ?? candidate.detailUrl
        let targetBookID = "\(candidate.sourceID)::\(effectiveDetailURL)"

        // 3. Fetch candidate chapter list (TOC)
        let chapterListURL = preferredChapterListURL(for: targetDetail, fallback: candidate.detailUrl)
        guard !chapterListURL.isEmpty else {
            await logError("switch stage=chapter-list failed: candidateID=\(candidate.sourceID) error=无法确定目标目录 URL detailUrl=\(Self.brief(candidate.detailUrl))")
            throw SourceSwitchError.emptyChapterList("无法确定目标目录 URL")
        }

        let chapterRequestContext = makeCandidateTOCBookContext(
            from: targetDetail,
            url: chapterListURL,
            bookID: targetBookID,
            detailRequestUrl: chapterListURL == candidate.detailUrl ? candidate.detailRequestUrl : nil
        )

        // 懒加载：阅读器里换源只需要「开头到当前章附近」就能定位并打开正文，
        // 局部目录与回退完整目录共享同一份目录时间预算（不重复计算超时）。
        var candidateChapters: [ChapterItem] = []
        var isPartialCatalog = false
        let chapterListStart = ProcessInfo.processInfo.systemUptime
        let chapterListBudget = self.chapterListBudget
        if precheckContent {
            let anchorIndex = max(currentChapterIndex ?? currentChapter?.index ?? 0, 0)
            var opening: ([ChapterItem], SourceRunReport)?
            do {
                opening = try await withSearchSourceTimeout(seconds: chapterListBudget) { [fetchChapterListUseCase] in
                try await fetchChapterListUseCase.readerOpeningCatalogResult(
                    sourceID: candidate.sourceID,
                    chapterListURL: chapterListURL,
                    bookContext: chapterRequestContext,
                    chapterIndex: anchorIndex, followingCount: 1
                )
            }
            } catch is CancellationError {
                throw CancellationError()
            } catch is SearchSourceTimeoutError {
                let message = SourceSwitchStageTimeoutError(stage: "目录请求", seconds: chapterListBudget).localizedDescription
                await logError("switch stage=chapter-list failed: candidateID=\(candidate.sourceID) url=\(Self.brief(chapterListURL)) error=\(message)")
                throw SourceSwitchError.emptyChapterList(message)
            } catch {
                opening = nil
            }
            if let opening, !opening.0.isEmpty {
                candidateChapters = opening.0
                isPartialCatalog = opening.1.isPartialChapterList
                // 部分目录只覆盖到当前章附近：标题/章号匹配和首章回退需要完整目录，
                // 仅 URL 或序号命中时才可信，否则放弃前缀，走完整目录。
                if isPartialCatalog {
                    let method = mapChapter(
                        currentChapter: currentChapter,
                        currentChapterIndex: currentChapterIndex,
                        currentOffset: currentOffset,
                        candidateChapters: candidateChapters
                    ).method
                    if method != .urlMatch && method != .indexMatch {
                        await logInfo("switch stage=chapter-list opening discarded: candidate=\(candidate.sourceID) method=\(method.rawValue) needs full catalog")
                        candidateChapters = []
                        isPartialCatalog = false
                    }
                }
                reports.append(opening.1)
                await logInfo("switch stage=chapter-list opening: candidate=\(candidate.sourceID) chapters=\(opening.0.count) anchor=\(anchorIndex) partial=\(isPartialCatalog)")
            }
        }
        if candidateChapters.isEmpty {
            let remainingBudget = Self.remainingChapterListBudget(
                totalBudget: chapterListBudget,
                elapsed: ProcessInfo.processInfo.systemUptime - chapterListStart
            )
            guard remainingBudget > 0 else {
                let message = SourceSwitchStageTimeoutError(stage: "目录请求", seconds: chapterListBudget).localizedDescription
                await logError("switch stage=chapter-list failed: candidateID=\(candidate.sourceID) url=\(Self.brief(chapterListURL)) error=\(message)")
                throw SourceSwitchError.emptyChapterList(message)
            }
            do {
            let tocUseCase = fetchChapterListUseCase
            let (chapters, tocReport) = try await withSwitchStageTimeout(
                stage: "目录请求",
                seconds: remainingBudget
            ) {
                try await tocUseCase.execute(
                    sourceID: candidate.sourceID,
                    chapterListURL: chapterListURL,
                    forceRefresh: true,
                    refreshContext: nil,
                    bookContext: chapterRequestContext
                )
            }
            candidateChapters = chapters
            reports.append(tocReport)
            await logInfo("switch stage=chapter-list ok: candidate=\(candidate.sourceID) chapters=\(chapters.count) url=\(Self.brief(chapterListURL))")
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            await logError("switch stage=chapter-list failed: candidateID=\(candidate.sourceID) url=\(Self.brief(chapterListURL)) error=\(error)")
            throw SourceSwitchError.emptyChapterList(error.localizedDescription)
        } }

        // Enforce strict non-empty TOC invariant
        guard !candidateChapters.isEmpty else {
            await logError("switch stage=chapter-list failed: candidateID=\(candidate.sourceID) error=目标书源目录为空 url=\(Self.brief(chapterListURL))")
            throw SourceSwitchError.emptyChapterList("目标书源目录为空")
        }

        let effectiveChapterListURL = ChapterListURLResolver.resolve(
            requestedURL: chapterListURL,
            chapters: candidateChapters
        )

        // Canonicalize the prepared detail so the TOC URL has exactly one authoritative value:
        //   prepared.targetDetail.chapterListUrl == prepared.targetChapterListURL
        // Reader consumes `targetChapterListURL` directly, while Detail/TOC persist `targetDetail`
        // and later refresh from its `chapterListUrl`. Canonicalizing here is what stops Detail
        // and TOC from silently falling back to the original requested URL after a switch.
        let canonicalTargetDetail = targetDetail.withChapterListURL(effectiveChapterListURL)

        // 4. Deterministic chapter mapping (Precedence: URL > Index > Title > Fallback)
        let mappingResult = mapChapter(
            currentChapter: currentChapter,
            currentChapterIndex: currentChapterIndex,
            currentOffset: currentOffset,
            candidateChapters: candidateChapters
        )
        let mappedChapter = mappingResult.chapter

        // 5. Reader content precheck if requested
        var prefetchedContent: ChapterContentModel?
        if precheckContent {
            let mappedIndex = candidateChapters.firstIndex(where: { $0.id == mappedChapter.id }) ?? mappedChapter.index
            let nextChapterURL = candidateChapters.indices.contains(mappedIndex + 1)
                ? candidateChapters[mappedIndex + 1].url
                : nil

            var contentRequestContext = makeCandidateTOCBookContext(
                from: canonicalTargetDetail,
                url: effectiveChapterListURL,
                bookID: targetBookID
            )
            if effectiveChapterListURL == candidate.detailUrl,
               let requestURL = trimmedNonEmptyString(candidate.detailRequestUrl) {
                contentRequestContext["detailRequestUrl"] = requestURL
            }

            do {
                let contentUseCase = fetchChapterContentUseCase
                let (content, contentReport) = try await withSwitchStageTimeout(
                    stage: "正文预检",
                    seconds: SourceSwitchStageTimeout.content
                ) {
                    try await contentUseCase.execute(
                        sourceID: mappedChapter.sourceID,
                        chapterURL: mappedChapter.url,
                        nextChapterURL: nextChapterURL,
                        forceRefresh: true,
                        chapterTitle: mappedChapter.title,
                        bookContext: contentRequestContext,
                        chapterVariables: mappedChapter.ruleVariables
                    )
                }
                reports.append(contentReport)
                prefetchedContent = content
                await logInfo("switch stage=precheck ok: candidate=\(candidate.sourceID) chapter=\(mappedChapter.title) length=\(content.cleanContent.count)")
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                await logError("switch stage=precheck failed: candidateID=\(candidate.sourceID) chapter=\(mappedChapter.title) url=\(Self.brief(mappedChapter.url)) error=\(error)")
                throw SourceSwitchError.unreadableContent(error.localizedDescription)
            }
        }

        var prepared = PreparedSourceSwitch(
            targetSourceID: candidate.sourceID,
            targetBookID: targetBookID,
            targetDetailURL: effectiveDetailURL,
            targetChapterListURL: effectiveChapterListURL,
            targetDetail: canonicalTargetDetail,
            targetChapters: candidateChapters,
            mappedChapter: mappedChapter,
            mappingMethod: mappingResult.method,
            isFallbackToFirstChapter: mappingResult.isFallbackToFirstChapter,
            suggestedOffset: mappingResult.suggestedOffset,
            prefetchedContent: prefetchedContent,
            reports: reports
        )
        prepared.isPartialCatalog = isPartialCatalog
        prepared.catalogBookContext = chapterRequestContext
        return prepared
    }

    // MARK: - Deterministic Chapter Mapping

    func mapChapter(
        currentChapter: ChapterItem?,
        currentChapterIndex: Int?,
        currentOffset: Double,
        candidateChapters: [ChapterItem]
    ) -> ChapterMappingResult {
        let readableChapters = candidateChapters.filter { !$0.isVolume }
        let pool = readableChapters.isEmpty ? candidateChapters : readableChapters

        guard let currentChapter else {
            // Case 0: No active chapter provided (e.g. from Detail before reading)
            let fallback = pool.first ?? candidateChapters[0]
            let idx = candidateChapters.firstIndex(where: { $0.id == fallback.id }) ?? fallback.index
            return ChapterMappingResult(
                chapter: fallback,
                index: idx,
                method: .fallbackFirstChapter,
                isFallbackToFirstChapter: false,
                suggestedOffset: 0.0
            )
        }

        let targetIndex = currentChapterIndex ?? currentChapter.index

        // Precedence 1: Exact URL match
        if let urlMatch = pool.first(where: {
            chapterURLMatches($0.url, currentChapter.url)
            || chapterURLMatches($0.detailUrl, currentChapter.url)
            || (currentChapter.detailUrl?.isEmpty == false && (chapterURLMatches($0.url, currentChapter.detailUrl) || chapterURLMatches($0.detailUrl, currentChapter.detailUrl)))
        }) {
            let idx = candidateChapters.firstIndex(where: { $0.id == urlMatch.id }) ?? urlMatch.index
            return ChapterMappingResult(
                chapter: urlMatch,
                index: idx,
                method: .urlMatch,
                isFallbackToFirstChapter: false,
                suggestedOffset: currentOffset
            )
        }

        // Precedence 2: Exact Index match (if candidate at that index matches title or serial similarity)
        if candidateChapters.indices.contains(targetIndex) {
            let candidateAtIndex = candidateChapters[targetIndex]
            if !candidateAtIndex.isVolume {
                let currentNormalized = normalizedBookMatchText(currentChapter.title)
                let candidateNormalized = normalizedBookMatchText(candidateAtIndex.title)

                let isTitleExact = !currentNormalized.isEmpty && currentNormalized == candidateNormalized
                let isSerialMatch: Bool = {
                    if let s1 = chapterSerialNumber(from: currentChapter.title),
                       let s2 = chapterSerialNumber(from: candidateAtIndex.title) {
                        return s1 == s2
                    }
                    return false
                }()
                let isSubstringMatch = !currentNormalized.isEmpty && !candidateNormalized.isEmpty
                    && (currentNormalized.contains(candidateNormalized) || candidateNormalized.contains(currentNormalized))
                let isPureIndexMatch = currentNormalized.isEmpty && candidateNormalized.isEmpty && candidateAtIndex.index == currentChapter.index

                if isTitleExact || isSerialMatch || isSubstringMatch || isPureIndexMatch {
                    let offset = (isTitleExact || isSerialMatch) ? currentOffset : 0.0
                    return ChapterMappingResult(
                        chapter: candidateAtIndex,
                        index: targetIndex,
                        method: .indexMatch,
                        isFallbackToFirstChapter: false,
                        suggestedOffset: offset
                    )
                }
            }
        }

        // Precedence 3: Normalized title match anywhere across candidate TOC
        let currentNormalized = normalizedBookMatchText(currentChapter.title)
        if !currentNormalized.isEmpty {
            // 3a. Exact normalized title match
            if let titleMatch = pool.first(where: { normalizedBookMatchText($0.title) == currentNormalized }) {
                let idx = candidateChapters.firstIndex(where: { $0.id == titleMatch.id }) ?? titleMatch.index
                return ChapterMappingResult(
                    chapter: titleMatch,
                    index: idx,
                    method: .titleMatch,
                    isFallbackToFirstChapter: false,
                    suggestedOffset: currentOffset
                )
            }

            // 3b. Exact main title match (after stripping chapter numbering prefix)
            let currentMainTitle = chapterMainTitle(from: currentChapter.title)
            if !currentMainTitle.isEmpty,
               let mainTitleMatch = pool.first(where: { chapterMainTitle(from: $0.title) == currentMainTitle }) {
                let idx = candidateChapters.firstIndex(where: { $0.id == mainTitleMatch.id }) ?? mainTitleMatch.index
                return ChapterMappingResult(
                    chapter: mainTitleMatch,
                    index: idx,
                    method: .titleMatch,
                    isFallbackToFirstChapter: false,
                    suggestedOffset: currentOffset
                )
            }

            // 3c. Serial number match (e.g. 第12章 / 第十二章 / 12.)
            if let currentSerial = chapterSerialNumber(from: currentChapter.title),
               let serialMatch = pool.first(where: { chapterSerialNumber(from: $0.title) == currentSerial }) {
                let idx = candidateChapters.firstIndex(where: { $0.id == serialMatch.id }) ?? serialMatch.index
                return ChapterMappingResult(
                    chapter: serialMatch,
                    index: idx,
                    method: .titleMatch,
                    isFallbackToFirstChapter: false,
                    suggestedOffset: currentOffset
                )
            }

            // 3d. Substring title match
            if let partialMatch = pool.first(where: {
                let candNormalized = normalizedBookMatchText($0.title)
                return !candNormalized.isEmpty && (candNormalized.contains(currentNormalized) || currentNormalized.contains(candNormalized))
            }) {
                let idx = candidateChapters.firstIndex(where: { $0.id == partialMatch.id }) ?? partialMatch.index
                return ChapterMappingResult(
                    chapter: partialMatch,
                    index: idx,
                    method: .titleMatch,
                    isFallbackToFirstChapter: false,
                    suggestedOffset: 0.0
                )
            }
        }

        // Precedence 4: Fallback to first readable chapter
        let fallback = pool.first ?? candidateChapters[0]
        let idx = candidateChapters.firstIndex(where: { $0.id == fallback.id }) ?? fallback.index
        return ChapterMappingResult(
            chapter: fallback,
            index: idx,
            method: .fallbackFirstChapter,
            isFallbackToFirstChapter: true,
            suggestedOffset: 0.0
        )
    }

    // MARK: - Helpers

    private func mergeDetail(
        _ resolved: BookDetailModel,
        currentDetail: BookDetailModel?,
        candidate: AlternativeSource
    ) -> BookDetailModel {
        BookDetailModel(
            sourceID: candidate.sourceID,
            sourceName: candidate.sourceName,
            title: resolved.title.isEmpty ? (currentDetail?.displayTitle ?? candidate.sourceName) : resolved.title,
            bookName: resolved.bookName ?? currentDetail?.bookName ?? currentDetail?.displayTitle,
            author: resolved.author ?? currentDetail?.author,
            cover: resolved.cover ?? currentDetail?.cover,
            desc: resolved.desc ?? currentDetail?.desc,
            category: resolved.category ?? currentDetail?.category,
            status: resolved.status ?? currentDetail?.status,
            lastChapterTitle: resolved.lastChapterTitle ?? currentDetail?.lastChapterTitle,
            updateTime: resolved.updateTime ?? currentDetail?.updateTime,
            chapterListUrl: resolved.chapterListUrl ?? resolved.url ?? candidate.detailUrl,
            url: resolved.url ?? candidate.detailUrl,
            infoHtml: resolved.infoHtml
        )
    }

    private static let latestChapterEnrichLimit = 6
    private static let latestChapterEnrichConcurrency = 3
    private static let latestChapterEnrichTimeout: TimeInterval = 3.5

    /// 搜索规则未提取最新章节时，有限并发地从详情页或缓存/网络目录补齐最新章节名。
    private func enrichMissingLatestChapterTitles(
        for candidates: [AlternativeSource],
        searchTitle: String,
        searchAuthor: String?,
        completedSources: Int,
        failedSources: Int,
        unmatchedSources: [UnmatchedSwitchSource],
        onProgress: @escaping @Sendable (CandidateSearchProgress) -> Void
    ) async -> [AlternativeSource] {
        let targetIndices = Array(
            candidates.indices
                .filter { candidates[$0].displayLastChapterTitle == nil }
                .prefix(Self.latestChapterEnrichLimit)
        )
        guard !targetIndices.isEmpty, !Task.isCancelled else { return candidates }

        var enriched = candidates
        await withTaskGroup(of: (Int, String)?.self) { group in
            var nextPos = 0
            var inFlight = 0
            while nextPos < targetIndices.count || inFlight > 0 {
                if Task.isCancelled {
                    group.cancelAll()
                    break
                }
                while nextPos < targetIndices.count,
                      inFlight < Self.latestChapterEnrichConcurrency,
                      !Task.isCancelled {
                    let index = targetIndices[nextPos]
                    nextPos += 1
                    inFlight += 1
                    let candidate = enriched[index]
                    group.addTask {
                        guard let title = await resolveLatestChapterTitle(
                            for: candidate,
                            searchTitle: searchTitle,
                            searchAuthor: searchAuthor
                        ) else { return nil }
                        return (index, title)
                    }
                }
                guard inFlight > 0, let resolved = await group.next() else { break }
                inFlight -= 1
                if let (index, title) = resolved,
                   enriched[index].displayLastChapterTitle == nil {
                    enriched[index] = enriched[index].withLastChapterTitle(title)
                    onProgress(CandidateSearchProgress(
                        candidates: enriched,
                        completedSources: completedSources,
                        failedSources: failedSources,
                        unmatchedSources: unmatchedSources
                    ))
                }
            }
        }
        return enriched
    }

    private func resolveLatestChapterTitle(
        for candidate: AlternativeSource,
        searchTitle: String,
        searchAuthor: String?
    ) async -> String? {
        guard !Task.isCancelled else { return nil }
        let detailUseCase = fetchBookDetailUseCase
        let chapterListUseCase = fetchChapterListUseCase
        let seedTitle = trimmedNonEmptyString(candidate.bookName) ?? searchTitle
        let seedAuthor = trimmedNonEmptyString(candidate.author) ?? trimmedNonEmptyString(searchAuthor)
        let detailRequestBook = makeCandidateDetailBookContext(
            for: candidate,
            seedTitle: seedTitle,
            author: seedAuthor
        )
        do {
            return try await withSearchSourceTimeout(seconds: Self.latestChapterEnrichTimeout) {
                let (rawDetail, _) = try await detailUseCase.execute(
                    sourceID: candidate.sourceID,
                    detailURL: candidate.detailUrl,
                    book: detailRequestBook
                )
                if let title = rawDetail.lastChapterTitle?.nonEmptySingleLine {
                    return title
                }
                let targetDetail = mergeDetail(rawDetail, currentDetail: nil, candidate: candidate)
                let chapterListURL = preferredChapterListURL(for: targetDetail, fallback: candidate.detailUrl)
                guard !chapterListURL.isEmpty else { return nil }
                let effectiveDetailURL = trimmedNonEmptyString(targetDetail.url)
                    ?? trimmedNonEmptyString(candidate.detailUrl)
                    ?? candidate.detailUrl
                let targetBookID = "\(candidate.sourceID)::\(effectiveDetailURL)"
                let chapterRequestContext = makeCandidateTOCBookContext(
                    from: targetDetail,
                    url: chapterListURL,
                    bookID: targetBookID,
                    detailRequestUrl: chapterListURL == candidate.detailUrl ? candidate.detailRequestUrl : nil
                )
                let (chapters, _) = try await chapterListUseCase.execute(
                    sourceID: candidate.sourceID,
                    chapterListURL: chapterListURL,
                    forceRefresh: false,
                    refreshContext: nil,
                    bookContext: chapterRequestContext
                )
                let fallbackChapter = chapters.last(where: { !$0.isVolume && $0.title.nonEmptySingleLine != nil })
                    ?? chapters.last(where: { $0.title.nonEmptySingleLine != nil })
                return fallbackChapter?.title.nonEmptySingleLine
            }
        } catch {
            return nil
        }
    }

    private func makeCandidateDetailBookContext(
        for candidate: AlternativeSource,
        seedTitle: String,
        author: String?
    ) -> [String: String] {
        var book: [String: String] = [
            "bookUrl": candidate.detailUrl,
            "url": candidate.detailUrl,
            "name": seedTitle,
            "bookName": seedTitle,
            "title": seedTitle
        ]
        // 搜索结果的请求选项（如 {"type":"…"}）必须随详情请求一起带上，见 AlternativeSource.detailRequestUrl。
        if let requestURL = trimmedNonEmptyString(candidate.detailRequestUrl) {
            book["detailRequestUrl"] = requestURL
        }
        if let author = trimmedNonEmptyString(author) {
            book["author"] = author
        }
        return book
    }

    private func makeCandidateTOCBookContext(
        from detail: BookDetailModel,
        url: String,
        bookID: String,
        detailRequestUrl: String? = nil
    ) -> [String: String] {
        let title = detail.displayTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        var book = [
            "bookUrl": detail.url ?? detail.chapterListUrl ?? url,
            "tocUrl": url,
            "chapterListUrl": url,
            "bookName": title,
            "name": title,
            "title": title,
            "bookID": bookID
        ]
        // 目录地址就是搜索结果的详情地址时，同样要带上它的请求选项。
        if let requestURL = trimmedNonEmptyString(detailRequestUrl) {
            book["detailRequestUrl"] = requestURL
        }
        if let author = detail.author?.trimmingCharacters(in: .whitespacesAndNewlines), !author.isEmpty {
            book["author"] = author
        }
        if let cover = detail.cover?.trimmingCharacters(in: .whitespacesAndNewlines), !cover.isEmpty {
            book["coverUrl"] = cover
            book["cover"] = cover
        }
        // Strictly only pass candidate source's own infoHtml if returned by candidate detail
        if let infoHtml = detail.infoHtml?.trimmingCharacters(in: .whitespacesAndNewlines), !infoHtml.isEmpty {
            book["infoHtml"] = infoHtml
        }
        return book.filter { !$0.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}
