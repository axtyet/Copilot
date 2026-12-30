//
//  LegadoSourceDebugSession.swift
//  mtsk
//
//  Legado-compatible book source debug session driven by the WebSocket
//  endpoint ws://127.0.0.1:<port>/bookSourceDebug.
//
//  Wire protocol (mirrors legado's BookSourceDebugWebSocket):
//    client → { "tag": "<bookSourceUrl>", "key": "<debugKey>" }
//    server → plain text log lines prefixed with "[mm:ss.SSS] "
//  Debug key semantics:
//    absolute URL  → 详情页 + 目录 + 正文 链式调试
//    "xxx::url"    → 发现页 (url 部分) 调试
//    "++url"       → 目录 + 正文 链式调试
//    "--url"       → 仅正文页调试
//    other         → 搜索调试
//

import Foundation

/// Minimal surface used by debug sessions to talk to a WebSocket connection.
protocol LegadoWebSocketConnectionProtocol: AnyObject {
    var path: String? { get }
    var isOpen: Bool { get }
    func sendText(_ text: String)
    func sendPing()
    func close(code: UInt16, reason: String)
}

enum LegadoSourceDebugSessionError: LocalizedError {
    case invalidPayload
    case missingTag
    case missingKey
    case sourceNotFound(String)

    var errorDescription: String? {
        switch self {
        case .invalidPayload:
            return "数据必须为Json格式"
        case .missingTag:
            return "tag不能为空"
        case .missingKey:
            return "key不能为空"
        case .sourceNotFound(let tag):
            return "未找到书源:\(tag)"
        }
    }
}

/// Drives one debug session over a WebSocket connection.
final class LegadoSourceDebugSession: @unchecked Sendable {
    private let connection: LegadoWebSocketConnectionProtocol
    private let repository: SourceRepositoryProtocol
    private let workflow: SourceReadingWorkflow
    private let logger: AppLogger?

    private let stateLock = NSLock()
    private var startTime = Date()
    private var isRunning = false

    init(
        connection: LegadoWebSocketConnectionProtocol,
        repository: SourceRepositoryProtocol,
        workflow: SourceReadingWorkflow,
        logger: AppLogger?
    ) {
        self.connection = connection
        self.repository = repository
        self.workflow = workflow
        self.logger = logger
    }

    func handle(_ text: String) {
        stateLock.lock()
        guard !isRunning else {
            stateLock.unlock()
            send("[调试进行中]")
            return
        }
        isRunning = true
        stateLock.unlock()

        Task {
            do {
                try await run(text: text)
            } catch {
                let message: String
                if let debugError = error as? LegadoSourceDebugSessionError {
                    message = debugError.errorDescription ?? error.localizedDescription
                } else {
                    message = error.sourceRuleDiagnosticMessage
                }
                send(message)
                finish(with: -1)
            }
        }
    }

    // MARK: - Session lifecycle

    private func run(text: String) async throws {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw LegadoSourceDebugSessionError.invalidPayload
        }
        guard let tag = object["tag"] as? String, !tag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LegadoSourceDebugSessionError.missingTag
        }
        guard let key = object["key"] as? String, !key.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw LegadoSourceDebugSessionError.missingKey
        }
        var storedSource = try await repository.fetchSource(bookSourceUrl: tag)
        if storedSource == nil {
            storedSource = try await repository.resolveExecutionSource(alias: tag)
        }
        guard let source = storedSource else {
            throw LegadoSourceDebugSessionError.sourceNotFound(tag)
        }

        stateLock.withLock { startTime = Date() }

        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if isAbsoluteURL(trimmedKey) {
            send("⇒开始访问详情页:\(trimmedKey)")
            await debugDetailChain(source: source, detailURL: trimmedKey)
        } else if trimmedKey.hasPrefix("++") {
            let url = String(trimmedKey.dropFirst(2))
            send("⇒开始访问目录页:\(url)")
            await debugTocChain(source: source, catalog: SourceProbeCatalog(url: url))
        } else if trimmedKey.hasPrefix("--") {
            let url = String(trimmedKey.dropFirst(2))
            send("⇒开始访问正文页:\(url)")
            await debugContentChain(source: source, catalog: nil,
                request: SourceChapterRequest(url: url, next: nil, title: nil, book: [:], variables: [:]))
        } else if let separator = trimmedKey.range(of: "::") {
            // 只切一次，保留分类请求中的 IPv6 地址和规则参数。++ / -- 直达命令优先。
            let title = trimmedKey[..<separator.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            let url = trimmedKey[separator.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            send("⇒开始访问发现页:\(url)")
            await debugExploreChain(source: source, title: title, url: url)
        } else {
            send("⇒开始搜索关键字:\(trimmedKey)")
            await debugSearchChain(source: source, keyword: trimmedKey)
        }
    }

    private func finish(with state: Int) {
        stateLock.lock()
        isRunning = false
        stateLock.unlock()
        connection.close(code: 1000, reason: "调试结束")
    }

    private func send(_ message: String, state: Int = 0) {
        stateLock.lock()
        let elapsed = Date().timeIntervalSince(startTime)
        stateLock.unlock()
        let minutes = Int(elapsed) / 60
        let seconds = Int(elapsed) % 60
        let millis = Int((elapsed - floor(elapsed)) * 1000)
        let time = String(format: "[%02d:%02d.%03d]", minutes, seconds, millis)
        connection.sendText("\(time) \(message)")
        if state == -1 || state == 1000 {
            finish(with: state)
        }
    }

    // MARK: - Debug chains (mirror legado Debug.startDebug)

    private func debugSearchChain(source: StoredSource, keyword: String) async {
        send("︾开始解析搜索页")
        do {
            let (items, _) = try await workflow.probeSearch(source: source, keyword: keyword)
            if let first = items.first {
                send("︽搜索页解析完成")
                send("◇书籍总数:\(items.count)")
                let detailURL = first.detailUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                if !detailURL.isEmpty {
                    send("⇒开始访问详情页:\(detailURL)")
                    await debugDetailChain(source: source, detailURL: detailURL, item: first)
                } else {
                    send("≡搜索结果为文件链接,跳过详情页", state: 1000)
                }
            } else {
                send("︽未获取到书籍", state: -1)
            }
        } catch {
            send(error.sourceRuleDiagnosticMessage, state: -1)
        }
    }

    private func debugExploreChain(source: StoredSource, title: String, url: String) async {
        send("︾开始解析发现页")
        do {
            // 各内核按分类键查找动作。遇到同名分类优先按配置的请求匹配，
            // 仍允许旧客户端直接发送分类键，未匹配的动态条目交给原内核处理。
            let actions = source.normalized.bookWorld
            let matches = actions.keys.filter { !url.isEmpty && trimmedNonEmptyString(actions[$0]?.requestInfo) == url }
            let key = matches.contains(title) ? title : matches.min()
            let category = key ?? (actions[url] != nil || actions[title] == nil ? url : title)
            let (items, _) = try await workflow.probeDiscovery(source: source, category: category)
            if let first = items.first {
                send("︽发现页解析完成")
                send("◇书籍总数:\(items.count)")
                let detailURL = first.detailUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                if !detailURL.isEmpty {
                    send("⇒开始访问详情页:\(detailURL)")
                    await debugDetailChain(source: source, detailURL: detailURL, item: first)
                } else {
                    send("≡发现页结果缺少详情链接", state: 1000)
                }
            } else {
                send("︽未获取到书籍", state: -1)
            }
        } catch {
            send(error.sourceRuleDiagnosticMessage, state: -1)
        }
    }

    private func debugDetailChain(source: StoredSource, detailURL: String, item: SearchBookItem? = nil) async {
        send("︾开始解析详情页")
        do {
            let probe = try await workflow.probeDetail(source: source, url: detailURL, item: item)
            guard !probe.catalog.url.isEmpty else {
                send("︽详情页解析完成,但缺少目录链接", state: 1000)
                return
            }
            send("︽详情页解析完成")
            if let title = trimmedNonEmptyString(probe.detail.title) { send("◇书名:\(title)") }
            send("⇒开始访问目录页:\(probe.catalog.url)")
            await debugTocChain(source: source, catalog: probe.catalog)
        } catch {
            send(error.sourceRuleDiagnosticMessage, state: -1)
        }
    }

    private func debugTocChain(source: StoredSource, catalog: SourceProbeCatalog) async {
        send("︾开始解析目录页")
        do {
            let (readable, _) = try await workflow.probeCatalog(source: source, context: catalog)
            send("︽目录页解析完成")
            send("◇章节总数:\(readable.count)")
            guard let request = catalog.firstRequest(in: readable) else {
                send("≡目录为空或章节缺少链接", state: -1)
                return
            }
            send("⇒开始访问正文页:\(request.url)")
            await debugContentChain(source: source, catalog: catalog, request: request)
        } catch {
            send(error.sourceRuleDiagnosticMessage, state: -1)
        }
    }

    private func debugContentChain(source: StoredSource, catalog: SourceProbeCatalog?, request: SourceChapterRequest) async {
        send("︾开始解析正文页")
        do {
            let (response, readable) = try await workflow.probeChapter(source: source, context: catalog, request: request)
            let cleanLength = response.content.cleanContent.trimmingCharacters(in: .whitespacesAndNewlines).count
            send("︽正文页解析完成")
            send("◇正文长度:\(cleanLength)")
            guard readable else {
                send("≡正文为空或不可读", state: -1)
                return
            }
            send("≡调试完成", state: 1000)
        } catch {
            send(error.sourceRuleDiagnosticMessage, state: -1)
        }
    }

    private func isAbsoluteURL(_ value: String) -> Bool {
        guard let components = URLComponents(string: value), components.scheme != nil, components.host != nil else {
            return false
        }
        let scheme = components.scheme?.lowercased()
        return scheme == "http" || scheme == "https" || scheme == "file"
    }
}
