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
//    "++url"       → 仅目录页调试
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
    private let runner: SourceActionRunning
    private let logger: AppLogger?

    private let stateLock = NSLock()
    private var startTime = Date()
    private var isRunning = false

    init(
        connection: LegadoWebSocketConnectionProtocol,
        repository: SourceRepositoryProtocol,
        runner: SourceActionRunning,
        logger: AppLogger?
    ) {
        self.connection = connection
        self.repository = repository
        self.runner = runner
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
        let normalized = source.normalized

        stateLock.lock()
        startTime = Date()
        stateLock.unlock()

        let trimmedKey = key.trimmingCharacters(in: .whitespacesAndNewlines)
        if isAbsoluteURL(trimmedKey) {
            send("⇒开始访问详情页:\(trimmedKey)")
            await debugDetailChain(source: normalized, detailURL: trimmedKey)
        } else if trimmedKey.contains("::") {
            let components = trimmedKey.components(separatedBy: "::")
            let url = components.count > 1 ? components[1] : ""
            send("⇒开始访问发现页:\(url)")
            await debugExploreChain(source: normalized, url: url)
        } else if trimmedKey.hasPrefix("++") {
            let url = String(trimmedKey.dropFirst(2))
            send("⇒开始访问目录页:\(url)")
            await debugTocChain(source: normalized, tocURL: url)
        } else if trimmedKey.hasPrefix("--") {
            let url = String(trimmedKey.dropFirst(2))
            send("⇒开始访问正文页:\(url)")
            await debugContentChain(source: normalized, chapterURL: url)
        } else {
            send("⇒开始搜索关键字:\(trimmedKey)")
            await debugSearchChain(source: normalized, keyword: trimmedKey)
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

    private func debugSearchChain(source: NormalizedBookSource, keyword: String) async {
        send("︾开始解析搜索页")
        do {
            let (items, _) = try await runner.runSearch(source: source, keyword: keyword, page: 1)
            if let first = items.first {
                send("︽搜索页解析完成")
                send("◇书籍总数:\(items.count)")
                let detailURL = first.detailUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                if !detailURL.isEmpty {
                    send("⇒开始访问详情页:\(detailURL)")
                    await debugDetailChain(source: source, detailURL: detailURL, book: Self.bookContext(from: first))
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

    private func debugExploreChain(source: NormalizedBookSource, url: String) async {
        send("︾开始解析发现页")
        do {
            let (items, _) = try await runner.runBookWorld(
                source: source,
                category: url,
                filterKey: nil,
                filterValue: nil,
                extraFilters: [:],
                actionOverride: nil,
                pageIndex: 1
            )
            if let first = items.first {
                send("︽发现页解析完成")
                send("◇书籍总数:\(items.count)")
                let detailURL = first.detailUrl.trimmingCharacters(in: .whitespacesAndNewlines)
                if !detailURL.isEmpty {
                    send("⇒开始访问详情页:\(detailURL)")
                    await debugDetailChain(source: source, detailURL: detailURL, book: Self.bookContext(from: first))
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

    /// JS 源（mainJs）的函数拿到的是 `book` 对象，各阶段要带着同一本书的字段（Android 的 Debug 在阶段间传同一个
    /// Book）。声明式书源保持原来每个阶段只给最小字典，调试行为不变。
    private func carriesBookContext(_ source: NormalizedBookSource) -> Bool {
        source.legadoSource?.isJsSource == true
    }

    static func bookContext(from item: SearchBookItem) -> [String: String] {
        var context: [String: String] = ["name": item.bookName, "bookName": item.bookName]
        func put(_ key: String, _ value: String?) {
            if let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { context[key] = value }
        }
        put("author", item.author)
        put("coverUrl", item.cover)
        put("intro", item.desc)
        put("kind", item.category)
        put("wordCount", item.wordCount)
        put("latestChapterTitle", item.lastChapterTitle)
        put("infoHtml", item.infoHtml)
        return context
    }

    private func debugDetailChain(
        source: NormalizedBookSource,
        detailURL: String,
        book carried: [String: String] = [:]
    ) async {
        send("︾开始解析详情页")
        var book: [String: String] = carriesBookContext(source) ? carried : [:]
        book["bookUrl"] = detailURL
        book["url"] = detailURL
        do {
            let (detail, _) = try await runner.runBookDetail(source: source, inputURL: detailURL, book: book)
            let tocURL = detail.chapterListUrl?.trimmingCharacters(in: .whitespacesAndNewlines)
            if let tocURL, !tocURL.isEmpty {
                send("︽详情页解析完成")
                if !detail.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    send("◇书名:\(detail.title)")
                }
                send("⇒开始访问目录页:\(tocURL)")
                var next = book
                if carriesBookContext(source) {
                    next["name"] = detail.displayTitle
                    next["bookName"] = detail.displayTitle
                    next["tocUrl"] = tocURL
                    for (key, value) in [("author", detail.author), ("coverUrl", detail.cover), ("intro", detail.desc),
                                         ("kind", detail.category), ("latestChapterTitle", detail.lastChapterTitle),
                                         ("infoHtml", detail.infoHtml)] {
                        if let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { next[key] = value }
                    }
                }
                await debugTocChain(source: source, tocURL: tocURL, book: next)
            } else {
                send("︽详情页解析完成,但缺少目录链接", state: 1000)
            }
        } catch {
            send(error.sourceRuleDiagnosticMessage, state: -1)
        }
    }

    private func debugTocChain(
        source: NormalizedBookSource,
        tocURL: String,
        book carried: [String: String] = [:]
    ) async {
        send("︾开始解析目录页")
        var book: [String: String] = carriesBookContext(source) ? carried : [:]
        book["tocUrl"] = tocURL
        book["chapterListUrl"] = tocURL
        do {
            let (chapters, _) = try await runner.runChapterList(
                source: source,
                inputURL: tocURL,
                book: book,
                runPreUpdateJs: true
            )
            let readable = chapters.filter { !$0.isVolume }
            send("︽目录页解析完成")
            send("◇章节总数:\(readable.count)")
            if let first = readable.first {
                let url = first.url.trimmingCharacters(in: .whitespacesAndNewlines)
                if !url.isEmpty {
                    send("⇒开始访问正文页:\(url)")
                    await debugContentChain(
                        source: source,
                        chapterURL: url,
                        chapterTitle: first.title,
                        chapterVariables: first.ruleVariables,
                        book: book
                    )
                } else {
                    send("≡章节缺少链接", state: -1)
                }
            } else {
                send("≡目录为空", state: -1)
            }
        } catch {
            send(error.sourceRuleDiagnosticMessage, state: -1)
        }
    }

    private func debugContentChain(
        source: NormalizedBookSource,
        chapterURL: String,
        chapterTitle: String? = nil,
        chapterVariables: [String: String] = [:],
        book carried: [String: String] = [:]
    ) async {
        send("︾开始解析正文页")
        do {
            let (content, _) = try await runner.runChapterContent(
                source: source,
                inputURL: chapterURL,
                maxPageCount: 3,
                nextChapterURL: nil,
                chapterTitle: chapterTitle,
                book: carriesBookContext(source) ? carried : [:],
                chapterVariables: chapterVariables
            )
            let cleanLength = content.cleanContent.trimmingCharacters(in: .whitespacesAndNewlines).count
            send("︽正文页解析完成")
            send("◇正文长度:\(cleanLength)")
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
