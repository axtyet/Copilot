//
//  ReplaySourceWorkflowUseCase.swift
//  mtsk
//
//  Created by Codex on 2026/4/20.
//

import Foundation

struct SourceWorkflowStageMetrics: Codable, Hashable {
    let recordsCount: Int?
    let firstTitle: String?
    let secondTitle: String?
    let firstURL: String?
    let secondURL: String?
    let contentLength: Int?
    let firstTwoURLContinuity: String?
}

struct SourceWorkflowStageResult: Codable, Hashable, Identifiable {
    var id: String { stage }

    let stage: String
    let outcome: SourceExecutionOutcome
    let failureGroup: String?
    let message: String?
    let report: SourceRunReport?
    let metrics: SourceWorkflowStageMetrics?

    init(
        stage: String,
        outcome: SourceExecutionOutcome,
        failureGroup: String? = nil,
        message: String?,
        report: SourceRunReport?,
        metrics: SourceWorkflowStageMetrics?
    ) {
        self.stage = stage
        self.outcome = outcome
        self.failureGroup = failureGroup
        self.message = message
        self.report = report
        self.metrics = metrics
    }
}

enum SourceReplayFailureCategory: String, Codable, Hashable, CaseIterable {
    case externalBlocked = "external_blocked"
    case interactiveVerification = "interactive_verification"
    case webViewRequired = "webview_required"
    case timeout
    case http
    case requestConstruction = "request_construction"
    case androidBridge = "android_bridge"
    case javascript
    case crypto
    case selector
    case charset
    case missingURL = "missing_url"
    case emptyResult = "empty_result"
    case unknown

    static func classify(stage: SourceWorkflowStageResult) -> Self {
        let text = [stage.failureGroup, stage.message]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .joined(separator: " ")
            .lowercased()

        let interactiveHints = ["startbrowserawait", "getverificationcode", "人工验证", "人工登录"]
        if interactiveHints.contains(where: text.contains) {
            return .interactiveVerification
        }
        if [
            "webview", "浏览器依赖", "网页脚本", "document.", "doc.createelement",
            "document.body", "document.documentelement"
        ].contains(where: text.contains) {
            return .webViewRequired
        }

        let blockedHints = [
            "http 401", "http 403", "http 429", "forbidden", "captcha", "challenge",
            "cloudflare", "cf-ray", "access denied", "blocked", "需要登录", "登录后",
            "验证码", "访问受限", "付费章节", "需要购买", "payaction"
        ]
        if stage.outcome == .blocked || blockedHints.contains(where: text.contains) {
            return .externalBlocked
        }
        if ["timeout", "timed out", "超时"].contains(where: text.contains) {
            return .timeout
        }
        let androidBridgeHints = [
            "packages.android", "packages.cn.hutool", "packages.io.legado",
            "base64.encodetostring", "digestutil", "strresponse"
        ]
        if androidBridgeHints.contains(where: text.contains) {
            return .androidBridge
        }
        if ["rsa", "aes", "des", "crypto", "signature", "encrypt", "decrypt", "签名", "加密"]
            .contains(where: text.contains) {
            return .crypto
        }
        if ["requestinfo 无法构造请求", "requestinfo", "无法构造请求", "invalid request"]
            .contains(where: text.contains) {
            return .requestConstruction
        }
        if ["javascript", "script", "js 失效", "js异常", "脚本"].contains(where: text.contains) {
            return .javascript
        }
        if ["charset", "encoding", "编码", "字符集"].contains(where: text.contains) {
            return .charset
        }
        if ["http ", "http:", "https:", "network", "网络", "urlsession", "dns", "连接"]
            .contains(where: text.contains) {
            return .http
        }
        if ["jsonpath", "xpath", "css", "selector", "选择器", "解析规则", "解析失败"]
            .contains(where: text.contains) {
            return .selector
        }
        if ["empty", "为空", "返回空", "没有结果", "无结果"].contains(where: text.contains) {
            return .emptyResult
        }
        if ["chapterlisturl", "detailurl", "chapter url", "链接缺失", "url 缺失", "缺少链接"]
            .contains(where: text.contains) {
            return .missingURL
        }
        return .unknown
    }
}

struct SourceReplayDiagnostics: Codable, Hashable {
    let firstFailureStage: String?
    let firstFailureOutcome: SourceExecutionOutcome?
    let firstFailureGroup: String?
    let firstFailureCategory: SourceReplayFailureCategory?
    let failedStages: [String]
    let blockedStages: [String]

    init(stages: [SourceWorkflowStageResult]) {
        let failed = stages.filter { $0.outcome != .success }
        let firstFailure = failed.first
        self.firstFailureStage = firstFailure?.stage
        self.firstFailureOutcome = firstFailure?.outcome
        self.firstFailureGroup = firstFailure?.failureGroup
        self.firstFailureCategory = firstFailure.map(SourceReplayFailureCategory.classify(stage:))
        self.failedStages = failed.map(\.stage)
        self.blockedStages = stages.filter { $0.outcome == .blocked }.map(\.stage)
    }

    init(
        firstFailureStage: String?,
        firstFailureOutcome: SourceExecutionOutcome?,
        firstFailureGroup: String?,
        firstFailureCategory: SourceReplayFailureCategory?,
        failedStages: [String],
        blockedStages: [String]
    ) {
        self.firstFailureStage = firstFailureStage
        self.firstFailureOutcome = firstFailureOutcome
        self.firstFailureGroup = firstFailureGroup
        self.firstFailureCategory = firstFailureCategory
        self.failedStages = failedStages
        self.blockedStages = blockedStages
    }

    static func timeout(stage: String = "unknown") -> Self {
        SourceReplayDiagnostics(
            firstFailureStage: stage,
            firstFailureOutcome: .fail,
            firstFailureGroup: "校验超时",
            firstFailureCategory: .timeout,
            failedStages: [stage],
            blockedStages: []
        )
    }
}

struct SourceWorkflowReplayReport: Codable, Hashable {
    let requestedSourceAlias: String
    let resolvedSourceAlias: String
    let sourceAlias: String
    let sourceName: String
    let keyword: String
    let stages: [SourceWorkflowStageResult]

    var diagnostics: SourceReplayDiagnostics {
        SourceReplayDiagnostics(stages: stages)
    }

    var overallOutcome: SourceExecutionOutcome {
        if stages.contains(where: { $0.outcome == .fail }) {
            return .fail
        }
        if stages.contains(where: { $0.outcome == .blocked }) {
            return .blocked
        }
        return .success
    }
}

struct ReplaySourceWorkflowUseCase {
    private static let standardStages = ["search", "detail", "list", "content"]

    private let sourceRepository: SourceRepositoryProtocol
    private let runner: SourceActionRunning

    init(sourceRepository: SourceRepositoryProtocol, runner: SourceActionRunning) {
        self.sourceRepository = sourceRepository
        self.runner = runner
    }

    @MainActor
    func execute(sourceAlias: String, keyword: String) async throws -> SourceWorkflowReplayReport {
        let requestedAlias = sourceAlias.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let stored = try await sourceRepository.resolveExecutionSource(alias: sourceAlias) else {
            throw ReaderError.sourceNotFound(sourceAlias)
        }
        let normalized = stored.normalized

        var stages: [SourceWorkflowStageResult] = []
        let trimmedKeyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKeyword.isEmpty else {
            throw ReaderError.emptySearchKeyword
        }

        var detailURL: String?
        var pickedItem: SearchBookItem?
        do {
            let (items, report) = try await runner.runSearch(source: normalized, keyword: trimmedKeyword)
            if let first = items.first {
                detailURL = first.detailUrl
                pickedItem = first
                stages.append(
                    SourceWorkflowStageResult(
                        stage: "search",
                        outcome: .success,
                        message: "items=\(items.count)",
                        report: report,
                        metrics: SourceWorkflowStageMetrics(
                            recordsCount: items.count,
                            firstTitle: items.first?.bookName,
                            secondTitle: items.dropFirst().first?.bookName,
                            firstURL: items.first?.detailUrl,
                            secondURL: items.dropFirst().first?.detailUrl,
                            contentLength: nil,
                            firstTwoURLContinuity: nil
                        )
                    )
                )
            } else {
                stages.append(
                    SourceWorkflowStageResult(
                        stage: "search",
                        outcome: .fail,
                        failureGroup: "搜索失效",
                        message: "search 返回为空",
                        report: report,
                        metrics: SourceWorkflowStageMetrics(
                            recordsCount: items.count,
                            firstTitle: nil,
                            secondTitle: nil,
                            firstURL: nil,
                            secondURL: nil,
                            contentLength: nil,
                            firstTwoURLContinuity: nil
                        )
                    )
                )
                return finalize(stored: stored, requestedAlias: requestedAlias, keyword: trimmedKeyword, stages: stages)
            }
        } catch {
            stages.append(
                SourceWorkflowStageResult(
                    stage: "search",
                    outcome: SourceExecutionOutcomeClassifier.classify(error),
                    failureGroup: failureGroup(for: error, fallback: "搜索失效"),
                    message: error.sourceRuleDiagnosticMessage,
                    report: nil,
                    metrics: nil
                )
            )
            return finalize(stored: stored, requestedAlias: requestedAlias, keyword: trimmedKeyword, stages: stages)
        }

        guard let resolvedDetailURL = detailURL else {
            stages.append(SourceWorkflowStageResult(stage: "detail", outcome: .fail, failureGroup: "搜索失效", message: "缺少 detailUrl", report: nil, metrics: nil))
            return finalize(stored: stored, requestedAlias: requestedAlias, keyword: trimmedKeyword, stages: stages)
        }

        var chapterListURL: String?
        var bookContext = SourceProbeBookContext.search(pickedItem)
        do {
            let (detail, report) = try await runner.runBookDetail(
                source: normalized,
                inputURL: resolvedDetailURL,
                book: bookContext
            )
            if let listURL = detail.chapterListUrl?.trimmingCharacters(in: .whitespacesAndNewlines), !listURL.isEmpty {
                chapterListURL = listURL
                bookContext = SourceProbeBookContext.catalog(bookContext, detail: detail, chapterListURL: listURL)
                bookContext["tocHtml"] = trimmedNonEmptyString(detail.tocHtml)
                stages.append(
                    SourceWorkflowStageResult(
                        stage: "detail",
                        outcome: .success,
                        message: nil,
                        report: report,
                        metrics: SourceWorkflowStageMetrics(
                            recordsCount: nil,
                            firstTitle: detail.title,
                            secondTitle: nil,
                            firstURL: listURL,
                            secondURL: nil,
                            contentLength: nil,
                            firstTwoURLContinuity: nil
                        )
                    )
                )
            } else {
                stages.append(
                    SourceWorkflowStageResult(
                        stage: "detail",
                        outcome: .fail,
                        failureGroup: "目录失效",
                        message: "detail 缺少 chapterListUrl",
                        report: report,
                        metrics: SourceWorkflowStageMetrics(
                            recordsCount: nil,
                            firstTitle: detail.title,
                            secondTitle: nil,
                            firstURL: nil,
                            secondURL: nil,
                            contentLength: nil,
                            firstTwoURLContinuity: nil
                        )
                    )
                )
                return finalize(stored: stored, requestedAlias: requestedAlias, keyword: trimmedKeyword, stages: stages)
            }
        } catch {
            stages.append(
                SourceWorkflowStageResult(
                    stage: "detail",
                    outcome: SourceExecutionOutcomeClassifier.classify(error),
                    failureGroup: failureGroup(for: error, fallback: "目录失效"),
                    message: error.sourceRuleDiagnosticMessage,
                    report: nil,
                    metrics: nil
                )
            )
            return finalize(stored: stored, requestedAlias: requestedAlias, keyword: trimmedKeyword, stages: stages)
        }

        guard let resolvedChapterListURL = chapterListURL else {
            stages.append(SourceWorkflowStageResult(stage: "list", outcome: .fail, failureGroup: "目录失效", message: "缺少 chapterListUrl", report: nil, metrics: nil))
            return finalize(stored: stored, requestedAlias: requestedAlias, keyword: trimmedKeyword, stages: stages)
        }

        var chapterURL: String?
        var chapterTitle: String?
        var nextChapterURL: String?
        var chapterVariables: [String: String] = [:]
        do {
            let (chapters, report) = try await runner.runChapterList(
                source: normalized,
                inputURL: resolvedChapterListURL,
                book: bookContext,
                runPreUpdateJs: true
            )
            let readableChapters = chapters.filter { !$0.isVolume }
            if let first = readableChapters.first {
                chapterURL = first.url
                chapterTitle = first.title
                chapterVariables = first.ruleVariables
                if let base = first.baseUrl ?? first.detailUrl {
                    bookContext["chapterBaseUrl"] = base
                }
                if let bookUrl = first.bookUrl {
                    bookContext["bookUrl"] = bookUrl
                }
                let secondChapter = readableChapters.dropFirst().first
                nextChapterURL = secondChapter?.url
                let firstURL = first.url
                let secondURL = secondChapter?.url
                stages.append(
                    SourceWorkflowStageResult(
                        stage: "list",
                        outcome: .success,
                        message: "chapters=\(chapters.count)",
                        report: report,
                        metrics: SourceWorkflowStageMetrics(
                            recordsCount: chapters.count,
                            firstTitle: first.title,
                            secondTitle: secondChapter?.title,
                            firstURL: firstURL,
                            secondURL: secondURL,
                            contentLength: nil,
                            firstTwoURLContinuity: chapterURLContinuity(firstURL: firstURL, secondURL: secondURL)
                        )
                    )
                )
            } else {
                stages.append(
                    SourceWorkflowStageResult(
                        stage: "list",
                        outcome: .fail,
                        failureGroup: "目录失效",
                        message: "chapterList 返回为空",
                        report: report,
                        metrics: SourceWorkflowStageMetrics(
                            recordsCount: chapters.count,
                            firstTitle: nil,
                            secondTitle: nil,
                            firstURL: nil,
                            secondURL: nil,
                            contentLength: nil,
                            firstTwoURLContinuity: nil
                        )
                    )
                )
                return finalize(stored: stored, requestedAlias: requestedAlias, keyword: trimmedKeyword, stages: stages)
            }
        } catch {
            stages.append(
                SourceWorkflowStageResult(
                    stage: "list",
                    outcome: SourceExecutionOutcomeClassifier.classify(error),
                    failureGroup: failureGroup(for: error, fallback: "目录失效"),
                    message: error.sourceRuleDiagnosticMessage,
                    report: nil,
                    metrics: nil
                )
            )
            return finalize(stored: stored, requestedAlias: requestedAlias, keyword: trimmedKeyword, stages: stages)
        }

        guard let resolvedChapterURL = chapterURL else {
            stages.append(SourceWorkflowStageResult(stage: "content", outcome: .fail, failureGroup: "目录失效", message: "缺少 chapter url", report: nil, metrics: nil))
            return finalize(stored: stored, requestedAlias: requestedAlias, keyword: trimmedKeyword, stages: stages)
        }

        do {
            let (content, report) = try await runner.runChapterContent(
                source: normalized,
                inputURL: resolvedChapterURL,
                maxPageCount: 3,
                nextChapterURL: nextChapterURL,
                chapterTitle: chapterTitle,
                book: bookContext,
                chapterVariables: chapterVariables
            )
            let hasContent = !content.cleanContent.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            stages.append(
                SourceWorkflowStageResult(
                    stage: "content",
                    outcome: hasContent ? .success : .fail,
                    failureGroup: hasContent ? nil : "正文失效",
                    message: hasContent ? nil : "content 为空",
                    report: report,
                    metrics: SourceWorkflowStageMetrics(
                        recordsCount: nil,
                        firstTitle: content.title,
                        secondTitle: nil,
                        firstURL: resolvedChapterURL,
                        secondURL: nil,
                        contentLength: content.cleanContent.trimmingCharacters(in: .whitespacesAndNewlines).count,
                        firstTwoURLContinuity: nil
                    )
                )
            )
        } catch {
            stages.append(
                SourceWorkflowStageResult(
                    stage: "content",
                    outcome: SourceExecutionOutcomeClassifier.classify(error),
                    failureGroup: failureGroup(for: error, fallback: "正文失效"),
                    message: error.sourceRuleDiagnosticMessage,
                    report: nil,
                    metrics: nil
                )
            )
        }

        return finalize(stored: stored, requestedAlias: requestedAlias, keyword: trimmedKeyword, stages: stages)
    }

    private func finalize(
        stored: StoredSource,
        requestedAlias: String,
        keyword: String,
        stages: [SourceWorkflowStageResult]
    ) -> SourceWorkflowReplayReport {
        let existing = Dictionary(stages.map { ($0.stage, $0) }, uniquingKeysWith: { _, latest in latest })
        let hasBlocked = stages.contains(where: { $0.outcome == .blocked })
        let fallbackOutcome: SourceExecutionOutcome = hasBlocked ? .blocked : .fail
        let upstreamFailureGroup = stages.first(where: { $0.outcome != .success })?.failureGroup
        let normalizedStages = Self.standardStages.map { stageID in
            existing[stageID] ?? SourceWorkflowStageResult(
                stage: stageID,
                outcome: fallbackOutcome,
                failureGroup: upstreamFailureGroup,
                message: "未执行（上游阶段未通过）",
                report: nil,
                metrics: nil
            )
        }
        return SourceWorkflowReplayReport(
            requestedSourceAlias: requestedAlias.isEmpty ? stored.alias : requestedAlias,
            resolvedSourceAlias: stored.alias,
            sourceAlias: stored.alias,
            sourceName: stored.source.sourceName,
            keyword: keyword,
            stages: normalizedStages
        )
    }

    private func failureGroup(for error: Error, fallback: String) -> String {
        let message = error.localizedDescription.lowercased()
        if message.contains("timeout") || message.contains("timed out") || message.contains("超时") {
            return "校验超时"
        }
        if message.contains("javascript") || message.contains("script") || message.contains("js") {
            return "JS 失效"
        }
        return fallback
    }

    private func chapterURLContinuity(firstURL: String?, secondURL: String?) -> String? {
        guard let first = firstURL?.trimmedNonEmpty, let second = secondURL?.trimmedNonEmpty else {
            return nil
        }
        if first == second {
            return "no"
        }
        guard let firstComponents = URLComponents(string: first),
              let secondComponents = URLComponents(string: second)
        else {
            return "unknown"
        }
        if firstComponents.host != secondComponents.host {
            return "no"
        }
        if let firstIdentity = chapterIdentity(for: firstComponents.path),
           let secondIdentity = chapterIdentity(for: secondComponents.path) {
            if firstIdentity.bookID == secondIdentity.bookID,
               firstIdentity.chapterID != secondIdentity.chapterID {
                return "yes"
            }
            return "no"
        }
        let firstParent = firstComponents.path.split(separator: "/").dropLast().joined(separator: "/")
        let secondParent = secondComponents.path.split(separator: "/").dropLast().joined(separator: "/")
        if !firstParent.isEmpty, firstParent == secondParent {
            return "yes"
        }
        return "unknown"
    }

    private func chapterIdentity(for path: String) -> (bookID: String, chapterID: String)? {
        let segments = path
            .split(separator: "/", omittingEmptySubsequences: true)
            .map(String.init)
        guard segments.count >= 2 else {
            return nil
        }
        let rawBookID = segments[segments.count - 2]
        let rawChapterPart = segments[segments.count - 1]
        let chapterFile = rawChapterPart.split(separator: ".", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? rawChapterPart
        let chapterID = chapterFile.split(separator: "_", maxSplits: 1, omittingEmptySubsequences: true).first.map(String.init) ?? chapterFile

        guard !rawBookID.isEmpty, !chapterID.isEmpty else {
            return nil
        }
        return (bookID: rawBookID, chapterID: chapterID)
    }
}

private extension String {
    var trimmedNonEmpty: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}
