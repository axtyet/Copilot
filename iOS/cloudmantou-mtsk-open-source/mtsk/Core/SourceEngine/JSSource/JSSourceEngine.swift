//
//  JSSourceEngine.swift
//  mtsk
//
//  Android `JsSourceEngine` 的 iOS 对应：执行单文件 JS 书源（mainJs）里的一个顶层函数。
//  契约：docs/LEGADO_MAINJS_CONTRACT.md 第 3 节；绑定名探针结论见第 10 节。
//
//  执行路径沿用非冻结的 `LegadoAccessActionService` 跑登录脚本的先例：
//  `LegadoRuleAnalyzer.evaluateLegadoJS(script:…, executionContext: .baseSource)`。
//  不改任何冻结文件。`.baseSource` 里 `java === source`，并自带 `baseUrl`、`cookie`、`cache`，
//  但没有 `key`、`page`、`url`、`sourceApi` 之类的阶段参数，所以每次调用把整份脚本包进一个
//  立即执行函数，参数作为形参传入：
//
//      (function (key, page, sourceApi) {
//        <mainJs>
//        ;return <调用尾巴>
//      }).call(this, "书名", 1, source)
//
//  形参就是局部绑定，和 Android 把参数绑进 scope 等价；脚本里再 `var key`、`var source = {…}`
//  也安全（后者只遮住局部，`sourceApi` 仍指向运行时书源）。每次调用新建上下文，互不污染。
//

import Foundation

struct JSSourceEngine {
    enum CallResult: Equatable {
        /// 脚本没有这个顶层函数。
        case missing
        /// 返回 null 或 undefined。
        case null
        /// 字符串原样；其余值是脚本自己 `JSON.stringify` 出的文本（尊重 toJSON 与 getter）。
        case text(String)

        var exists: Bool { self != .missing }
    }

    struct Argument {
        let name: String
        let value: Any?
        /// 为真时参数不是 JSON 字面量，而是引用 `.baseSource` 里同名的全局对象（`book`、`chapter`）。
        let isGlobalReference: Bool

        init(_ name: String, _ value: Any?) {
            self.name = name
            self.value = value
            self.isGlobalReference = false
        }

        private init(globalReference name: String) {
            self.name = name
            self.value = nil
            self.isGlobalReference = true
        }

        /// 传脚本里那个带 `getVariable` / `putVariable` 的 `book` 或 `chapter` 对象本身
        /// （Android 的 `getBookInfo(book)`、`getContent(chapter, book, …)` 传的就是同一个对象）。
        static func global(_ name: String) -> Argument {
            Argument(globalReference: name)
        }
    }

    /// 允许按引用传入的全局对象。
    private static let referenceableGlobals: Set<String> = ["book", "chapter"]

    /// 一次调用的结果，加上脚本执行完后 `book` / `chapter` 对象的字符串快照。
    /// 脚本可以直接改这两个对象（例如 `book.type = 32`、`book.infoHtml = …`），调用方要读回来。
    struct Outcome {
        let result: CallResult
        let book: [String: String]
        let chapter: [String: String]
    }

    private let makeAnalyzer: () -> LegadoRuleAnalyzer
    private let timeout: TimeInterval

    init(
        makeAnalyzer: @escaping () -> LegadoRuleAnalyzer,
        timeout: TimeInterval = AppEnvironment.current.javaScriptTimeout
    ) {
        self.makeAnalyzer = makeAnalyzer
        self.timeout = timeout
    }

    init(
        htmlXPathParser: HTMLXPathParser,
        jsonPathParser: JSONPathParser,
        javaScriptRuntime: JSRuntime,
        urlNormalizer: URLNormalizer,
        timeout: TimeInterval = AppEnvironment.current.javaScriptTimeout
    ) {
        self.init(
            makeAnalyzer: {
                LegadoRuleAnalyzer(
                    htmlXPathParser: htmlXPathParser,
                    jsonPathParser: jsonPathParser,
                    javaScriptRuntime: javaScriptRuntime,
                    urlNormalizer: urlNormalizer
                )
            },
            timeout: timeout
        )
    }

    /// 调用 `mainJs` 里名为 `function` 的顶层函数。
    ///
    /// `book`、`chapter` 是 Android 里同名对象的字符串快照；非空时它们在脚本里是带
    /// `getVariable` / `putVariable` 的对象（空字典时全局不存在）。
    func call(
        _ function: String,
        arguments: [Argument] = [],
        source: LegadoBookSource,
        book: [String: String] = [:],
        chapter: [String: String] = [:],
        batchContext: BatchContentContext? = nil
    ) async throws -> CallResult {
        try await callWithContext(
            function, arguments: arguments, source: source, book: book, chapter: chapter, batchContext: batchContext
        ).result
    }

    /// 同 `call`，并返回脚本执行完后 `book` / `chapter` 的快照。
    func callWithContext(
        _ function: String,
        arguments: [Argument] = [],
        source: LegadoBookSource,
        book: [String: String] = [:],
        chapter: [String: String] = [:],
        batchContext: BatchContentContext? = nil,
        isolatedChapter: (runtime: JSRuntime, variables: [String: String])? = nil
    ) async throws -> Outcome {
        guard source.isJsSource, let mainJs = source.mainJs else {
            throw ReaderError.invalidSource("mainJs 为空,不是JS源")
        }
        for argument in arguments where argument.isGlobalReference {
            // 全局 book / chapter 只在字典非空时存在，引用一个不存在的全局会得到 ReferenceError。
            let dictionary = argument.name == "book" ? book : chapter
            if dictionary.isEmpty {
                throw ReaderError.invalidSource("调用 \(function) 需要非空的 \(argument.name) 上下文")
            }
        }
        let script = try Self.makeScript(mainJs: mainJs, function: function, arguments: arguments)
        let key = arguments.first { $0.name == "key" }?.value as? String
        let page = (arguments.first { $0.name == "page" }?.value as? Int) ?? 1
        var extras: [String: Any] = [:]
        if let batchContext {
            extras["batchContext"] = batchContext
        }
        let scope = isolatedChapter.map { _ in
            LegadoRuleScopeContext(sourceID: source.bookSourceUrl, bookID: book["bookUrl"],
                                   chapterID: "review-" + UUID().uuidString)
        }
        let params = LegadoRuntimeParams(
            key: key,
            page: page,
            baseURL: source.bookSourceUrl,
            book: book,
            chapter: chapter,
            filters: [:],
            source: source,
            extras: extras, ruleScope: scope
        )
        let makeAnalyzer = self.makeAnalyzer
        return try await JSSourceExecution.run(timeout: timeout) {
            // 段评可能与正文预取并发。变量只在本次执行内可写，超时后也由执行线程负责清理。
            if let isolatedChapter, let id = scope?.chapterScopeID {
                isolatedChapter.runtime.replaceLegadoVariables(sourceKey: id, values: isolatedChapter.variables)
            }
            defer {
                if let id = scope?.chapterScopeID { isolatedChapter?.runtime.resetLegadoVariableScope(sourceKey: id) }
            }
            let output = try makeAnalyzer().evaluateLegadoJS(
                script: script,
                result: nil,
                params: params,
                executionContext: .baseSource
            )
            // evaluateLegadoJS 结束时已把脚本对 book / chapter 的改动同步回模型对象。
            return Outcome(
                result: try Self.decode(output),
                book: params.book,
                chapter: params.chapter
            )
        }
    }

    /// 在批量正文上下文中调用 JS 源的 `getContentBatch(chapters, book)` 函数。
    /// 函数缺失时返回 `CallResult.missing`（`result.exists == false`），由调用方退回单章流程。
    func callContentBatch(
        batchContext: BatchContentContext,
        chapters: [ChapterItem],
        source: LegadoBookSource,
        book: [String: String] = [:]
    ) async throws -> CallResult {
        let chaptersPayload: [[String: Any]] = chapters.map { chapter in
            var dict: [String: Any] = [
                "title": chapter.title,
                "url": chapter.url,
                "index": chapter.index,
                "isVolume": chapter.isVolume
            ]
            if let baseUrl = chapter.baseUrl { dict["baseUrl"] = baseUrl }
            if let bookUrl = chapter.bookUrl { dict["bookUrl"] = bookUrl }
            if !chapter.ruleVariables.isEmpty { dict["variable"] = chapter.ruleVariables }
            return dict
        }
        var effectiveBook = book
        if effectiveBook["bookUrl"] == nil || effectiveBook["bookUrl"]?.isEmpty == true {
            let resolvedBookUrl = batchContext.bookUrl.trimmingCharacters(in: .whitespacesAndNewlines)
            effectiveBook["bookUrl"] = !resolvedBookUrl.isEmpty ? resolvedBookUrl : source.bookSourceUrl
        }
        return try await call(
            "getContentBatch",
            arguments: [
                Argument("chapters", chaptersPayload),
                .global("book")
            ],
            source: source,
            book: effectiveBook,
            chapter: [:],
            batchContext: batchContext
        )
    }

    // MARK: - Script

    /// 生成要求值的脚本。单独拿出来是为了能脱离运行时测试。
    static func makeScript(mainJs: String, function: String, arguments: [Argument]) throws -> String {
        guard isIdentifier(function) else {
            throw ReaderError.invalidSource("非法的 JS 函数名：\(function)")
        }
        var seen = Set<String>(["sourceApi"])
        for argument in arguments {
            guard isIdentifier(argument.name), seen.insert(argument.name).inserted else {
                throw ReaderError.invalidSource("非法或重复的 JS 参数名：\(argument.name)")
            }
            if argument.isGlobalReference, !referenceableGlobals.contains(argument.name) {
                throw ReaderError.invalidSource("不能按引用传入全局对象：\(argument.name)")
            }
        }
        let names = arguments.map(\.name)
        let parameters = (names + ["sourceApi"]).joined(separator: ", ")
        let literals = try arguments.map { argument in
            argument.isGlobalReference ? argument.name : try jsonLiteral(argument.value)
        } + ["source"]
        // 结果用一个字符标签起头，避免再包一层 JSON：m 缺失，n 空，s 字符串，j 其余值的 JSON。
        let program = """
        \(JSRuntime.legadoConstAdaptedScript(mainJs))
        ;(function () {
          if (typeof \(function) !== "function") return "m";
          var r = \(function)(\(names.joined(separator: ", ")));
          if (r === null || r === undefined) return "n";
          if (r instanceof String) r = r.toString();
          if (typeof r === "string") return "s" + r;
          var j;
          try { j = JSON.stringify(r); }
          catch (e) { throw new Error("JS返回值 JSON.stringify 失败: " + (e && e.message ? e.message : e)); }
          return j === undefined ? "n" : "j" + j;
        })();
        """
        // 整份脚本作为字符串交给直接 eval，而不是内联进被求值的文本。
        // `evaluateLegadoJS` 在求值前会按行改写“看起来像独立表达式”的行（补全值捕获），
        // 不看嵌套深度；对 mainJs 这种长脚本会误改，实测已把独占一行的 `"use strict"` 改失效。
        // 外层只剩一行 `return eval(…)`，那套改写对 `return ` 开头的行直接放过。
        // 字符串字面量不会被 JSRuntime 的 const 适配改写，所以上面先自己适配一次。
        // 直接 eval 里声明的变量和函数留在这个函数作用域，形参与 `this` 都可见。
        return """
        (function (\(parameters)) {
        return eval(\(try jsonLiteral(program)));
        }).call(this, \(literals.joined(separator: ", ")))
        """
    }

    static func decode(_ output: Any) throws -> CallResult {
        guard let text = output as? String, let tag = text.first else {
            throw ReaderError.javaScriptExecutionFailed("JS源没有返回可识别的结果")
        }
        switch tag {
        case "m": return .missing
        case "n": return .null
        case "s", "j": return .text(String(text.dropFirst()))
        default: throw ReaderError.javaScriptExecutionFailed("JS源返回了无法识别的结果")
        }
    }

    private static func isIdentifier(_ text: String) -> Bool {
        text.range(of: #"^[A-Za-z_$][A-Za-z0-9_$]*$"#, options: .regularExpression) != nil
    }

    static func jsonLiteral(_ value: Any?) throws -> String {
        guard let value, !(value is NSNull) else { return "null" }
        guard JSONSerialization.isValidJSONObject(value) || value is String || value is NSNumber,
              let data = try? JSONSerialization.data(
                withJSONObject: value,
                options: [.fragmentsAllowed, .withoutEscapingSlashes]
              ),
              let text = String(data: data, encoding: .utf8) else {
            throw ReaderError.invalidSource("JS 参数不是合法的 JSON 值")
        }
        // U+2028 / U+2029 在较老的 JS 引擎里不能直接出现在字符串字面量中。
        return text
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }
}
