//
//  LoginUiV2.swift
//  mtsk
//
//  Android `io.legado.app.model.login.LoginUiV2`, `RowUi`, `FlexChildStyle`,
//  and `LoginUiScriptEvaluator` 的 iOS 对应实现。
//  负责登录界面 V2 契约校验、行排版元数据、状态机动作派发及脚本环境求值。
//

import Foundation

// MARK: - FlexChildStyle

struct FlexChildStyle: Codable, Equatable, Hashable, Sendable {
    var layout_flexGrow: Float = 0
    var layout_flexShrink: Float = 1
    var layout_alignSelf: String = "auto"
    var layout_flexBasisPercent: Float = -1
    var layout_wrapBefore: Bool = false
    var layout_justifySelf: String = "auto"

    static let defaultStyle = FlexChildStyle()

    private enum CodingKeys: String, CodingKey {
        case layout_flexGrow
        case layout_flexShrink
        case layout_alignSelf
        case layout_flexBasisPercent
        case layout_wrapBefore
        case layout_justifySelf
    }

    init(
        layout_flexGrow: Float = 0,
        layout_flexShrink: Float = 1,
        layout_alignSelf: String = "auto",
        layout_flexBasisPercent: Float = -1,
        layout_wrapBefore: Bool = false,
        layout_justifySelf: String = "auto"
    ) {
        self.layout_flexGrow = layout_flexGrow
        self.layout_flexShrink = layout_flexShrink
        self.layout_alignSelf = layout_alignSelf
        self.layout_flexBasisPercent = layout_flexBasisPercent
        self.layout_wrapBefore = layout_wrapBefore
        self.layout_justifySelf = layout_justifySelf
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        if let floatVal = try? container.decodeIfPresent(Float.self, forKey: .layout_flexGrow) {
            self.layout_flexGrow = floatVal
        } else if let strVal = try? container.decodeIfPresent(String.self, forKey: .layout_flexGrow),
                  let floatVal = Float(strVal.trimmingCharacters(in: .whitespaces)) {
            self.layout_flexGrow = floatVal
        }

        if let floatVal = try? container.decodeIfPresent(Float.self, forKey: .layout_flexShrink) {
            self.layout_flexShrink = floatVal
        } else if let strVal = try? container.decodeIfPresent(String.self, forKey: .layout_flexShrink),
                  let floatVal = Float(strVal.trimmingCharacters(in: .whitespaces)) {
            self.layout_flexShrink = floatVal
        }

        self.layout_alignSelf = (try? container.decodeIfPresent(String.self, forKey: .layout_alignSelf)) ?? "auto"

        if let floatVal = try? container.decodeIfPresent(Float.self, forKey: .layout_flexBasisPercent) {
            self.layout_flexBasisPercent = floatVal
        } else if let strVal = try? container.decodeIfPresent(String.self, forKey: .layout_flexBasisPercent),
                  let floatVal = Float(strVal.trimmingCharacters(in: .whitespaces)) {
            self.layout_flexBasisPercent = floatVal
        }

        if let boolVal = try? container.decodeIfPresent(Bool.self, forKey: .layout_wrapBefore) {
            self.layout_wrapBefore = boolVal
        } else if let strVal = try? container.decodeIfPresent(String.self, forKey: .layout_wrapBefore) {
            self.layout_wrapBefore = strVal.trimmingCharacters(in: .whitespaces).lowercased() == "true"
        }

        self.layout_justifySelf = (try? container.decodeIfPresent(String.self, forKey: .layout_justifySelf)) ?? "auto"
    }

    func alignSelf() -> Int {
        switch layout_alignSelf {
        case "auto": return -1
        case "flex_start": return 0
        case "flex_end": return 1
        case "center": return 2
        case "baseline": return 3
        case "stretch": return 4
        default: return -1
        }
    }
}

// MARK: - RowUi

struct RowUi: Codable, Equatable, Hashable, Sendable {
    var name: String = ""
    var type: String = "text"
    var action: String? = nil
    var chars: [String]? = nil
    var `default`: String? = nil
    var viewName: String? = nil
    var style: FlexChildStyle? = nil
    var key: String? = nil
    var hint: String? = nil
    var value: String? = nil
    var options: [String]? = nil
    var countdown: Int? = nil

    enum RowType {
        static let text = "text"
        static let password = "password"
        static let button = "button"
        static let label = "label"
        static let toggle = "toggle"
        static let select = "select"
    }

    private enum CodingKeys: String, CodingKey {
        case name, type, action, chars, `default`, viewName, style, key, hint, value, options, countdown
    }

    init(
        name: String = "",
        type: String = "text",
        action: String? = nil,
        chars: [String]? = nil,
        `default`: String? = nil,
        viewName: String? = nil,
        style: FlexChildStyle? = nil,
        key: String? = nil,
        hint: String? = nil,
        value: String? = nil,
        options: [String]? = nil,
        countdown: Int? = nil
    ) {
        self.name = name
        self.type = type
        self.action = action
        self.chars = chars
        self.`default` = `default`
        self.viewName = viewName
        self.style = style
        self.key = key
        self.hint = hint
        self.value = value
        self.options = options
        self.countdown = countdown
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.name = (try? container.decodeIfPresent(String.self, forKey: .name)) ?? ""
        self.type = (try? container.decodeIfPresent(String.self, forKey: .type)) ?? "text"
        self.action = try? container.decodeIfPresent(String.self, forKey: .action)
        self.chars = try? container.decodeIfPresent([String].self, forKey: .chars)

        if let str = try? container.decodeIfPresent(String.self, forKey: .default) {
            self.`default` = str
        } else if let num = try? container.decodeIfPresent(Double.self, forKey: .default) {
            self.`default` = Self.numberString(num)
        } else if let b = try? container.decodeIfPresent(Bool.self, forKey: .default) {
            self.`default` = b ? "true" : "false"
        } else {
            self.`default` = nil
        }

        self.viewName = try? container.decodeIfPresent(String.self, forKey: .viewName)
        self.style = try? container.decodeIfPresent(FlexChildStyle.self, forKey: .style)
        self.key = try? container.decodeIfPresent(String.self, forKey: .key)
        self.hint = try? container.decodeIfPresent(String.self, forKey: .hint)

        if let str = try? container.decodeIfPresent(String.self, forKey: .value) {
            self.value = str
        } else if let b = try? container.decodeIfPresent(Bool.self, forKey: .value) {
            self.value = b ? "true" : "false"
        } else if let num = try? container.decodeIfPresent(Double.self, forKey: .value) {
            self.value = Self.numberString(num)
        } else {
            self.value = nil
        }

        self.options = try? container.decodeIfPresent([String].self, forKey: .options)

        if let intVal = try? container.decodeIfPresent(Int.self, forKey: .countdown) {
            self.countdown = intVal
        } else if let str = try? container.decodeIfPresent(String.self, forKey: .countdown),
                  let intVal = Int(str.trimmingCharacters(in: .whitespaces)) {
            self.countdown = intVal
        } else {
            self.countdown = nil
        }
    }

    func effectiveStyle() -> FlexChildStyle {
        style ?? .defaultStyle
    }

    func isValid() -> Bool {
        if name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return false
        }
        if let cd = countdown, cd < 0 {
            return false
        }
        switch type {
        case RowType.text, RowType.password:
            guard let k = key, !k.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            return true
        case RowType.label:
            return true
        case RowType.select:
            guard let k = key, !k.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            guard let opts = options, !opts.isEmpty else { return false }
            return true
        case RowType.toggle:
            guard let k = key, !k.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            if let v = value, v != "true" && v != "false" { return false }
            if let a = action, a.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return false }
            return true
        case RowType.button:
            guard let a = action, !a.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
            return true
        default:
            return false
        }
    }

    /// Avoid trapping on valid JSON numbers outside Int's range.
    private static func numberString(_ number: Double) -> String {
        if let integer = Int(exactly: number) { return String(integer) }
        return String(number)
    }

    var isInput: Bool {
        [RowType.text, RowType.password, RowType.toggle, RowType.select].contains(type)
    }
}

// MARK: - LoginUiV2

enum LoginUiV2 {
    static let marker = "{\"version\":2}"
    static let MARKER = marker

    private static let knownCommands: Set<String> = ["state", "error", "login", "close"]

    static func isV2(_ loginUi: String?) -> Bool {
        guard let text = loginUi?.trimmingCharacters(in: .whitespacesAndNewlines),
              text.hasPrefix("{"),
              let data = text.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let version = obj["version"] else {
            return false
        }
        if let intVal = version as? Int {
            return intVal == 2
        }
        if let numVal = version as? NSNumber {
            return numVal.intValue == 2
        }
        if let strVal = version as? String {
            return Int(strVal.trimmingCharacters(in: .whitespaces)) == 2
        }
        return false
    }

    static func parseRender(_ json: String?) -> [RowUi]? {
        guard let text = json?.trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty,
              let data = text.data(using: .utf8),
              let rawObj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rowsArray = rawObj["rows"] as? [Any],
              !rowsArray.isEmpty else {
            return nil
        }

        guard let rowsData = try? JSONSerialization.data(withJSONObject: rowsArray),
              let rows = try? JSONDecoder().decode([RowUi].self, from: rowsData),
              !rows.isEmpty,
              rows.allSatisfy({ $0.isValid() }) else {
            return nil
        }

        let keys = rows.filter {
            $0.type == RowUi.RowType.text ||
            $0.type == RowUi.RowType.password ||
            $0.type == RowUi.RowType.select ||
            $0.type == RowUi.RowType.toggle
        }.compactMap(\.key)

        let actions = rows.filter {
            $0.type == RowUi.RowType.button || $0.type == RowUi.RowType.toggle
        }.compactMap(\.action)

        if keys.count != Set(keys).count || actions.count != Set(actions).count {
            return nil
        }

        return rows
    }

    struct ActionResult: Equatable, Sendable {
        var stateJson: String? = nil
        var error: [String: String]? = nil
        var loginJson: String? = nil
        var close: Bool = false
        var unknownKeys: [String] = []
        var malformed: Bool = false

        init(
            stateJson: String? = nil,
            error: [String: String]? = nil,
            loginJson: String? = nil,
            close: Bool = false,
            unknownKeys: [String] = [],
            malformed: Bool = false
        ) {
            self.stateJson = stateJson
            self.error = error
            self.loginJson = loginJson
            self.close = close
            self.unknownKeys = unknownKeys
            self.malformed = malformed
        }
    }

    static func parseActionResult(_ json: String?) -> ActionResult {
        guard let raw = json?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return ActionResult()
        }
        guard let data = raw.data(using: .utf8),
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            return ActionResult(malformed: true)
        }

        var stateJson: String? = nil
        if let stateVal = obj["state"], !(stateVal is NSNull) {
            guard let dict = stateVal as? [String: Any],
                  let encoded = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys, .withoutEscapingSlashes]),
                  let text = String(data: encoded, encoding: .utf8) else {
                return ActionResult(malformed: true)
            }
            stateJson = text
        }

        var errors: [String: String]? = nil
        if let errorVal = obj["error"], !(errorVal is NSNull) {
            guard let errDict = errorVal as? [String: Any] else {
                return ActionResult(malformed: true)
            }
            var mapped: [String: String] = [:]
            for (k, v) in errDict {
                if let s = v as? String {
                    mapped[k] = s
                } else if let n = v as? NSNumber {
                    mapped[k] = n.stringValue
                } else {
                    return ActionResult(malformed: true)
                }
            }
            errors = mapped
        }

        var loginJson: String? = nil
        if let loginVal = obj["login"], !(loginVal is NSNull) {
            guard let dict = loginVal as? [String: Any],
                  let encoded = try? JSONSerialization.data(withJSONObject: dict, options: [.sortedKeys, .withoutEscapingSlashes]),
                  let text = String(data: encoded, encoding: .utf8) else {
                return ActionResult(malformed: true)
            }
            loginJson = text
        }

        var closeValue = false
        if let closeVal = obj["close"], !(closeVal is NSNull) {
            guard let num = closeVal as? NSNumber,
                  CFGetTypeID(num) == CFBooleanGetTypeID() else {
                return ActionResult(malformed: true)
            }
            closeValue = num.boolValue
        }

        let unknown = obj.keys.filter { !knownCommands.contains($0) }.sorted()

        return ActionResult(
            stateJson: stateJson,
            error: errors,
            loginJson: loginJson,
            close: closeValue,
            unknownKeys: unknown,
            malformed: false
        )
    }

    static func resolveFieldValue(renderValue: String?, sessionInput: String?, stored: String?) -> String? {
        renderValue ?? sessionInput ?? stored
    }
}

// MARK: - LoginUiScriptEvaluator

struct LoginUiRenderDecision<T>: Equatable, Sendable where T: Equatable & Sendable {
    let value: T?
    let shouldApply: Bool

    init(value: T?, shouldApply: Bool) {
        self.value = value
        self.shouldApply = shouldApply
    }
}

func resolveLoginUiRender<T>(
    previousValue: T?,
    result: Result<T, Error>
) -> LoginUiRenderDecision<T> where T: Equatable & Sendable {
    switch result {
    case .success(let val):
        return LoginUiRenderDecision(value: val, shouldApply: true)
    case .failure:
        return LoginUiRenderDecision(value: previousValue, shouldApply: false)
    }
}

// MARK: - LoginUiV2Evaluator

struct LoginUiV2Evaluator: Sendable {
    private let makeAnalyzer: @Sendable () -> LegadoRuleAnalyzer
    private let timeout: TimeInterval

    init(
        makeAnalyzer: @escaping @Sendable () -> LegadoRuleAnalyzer = {
            LegadoRuleAnalyzer(
                htmlXPathParser: HTMLXPathParser(),
                jsonPathParser: JSONPathParser(),
                javaScriptRuntime: JSRuntime(environment: .current, cryptoBridge: CryptoBridge()),
                urlNormalizer: URLNormalizer()
            )
        },
        timeout: TimeInterval = AppEnvironment.current.javaScriptTimeout
    ) {
        self.makeAnalyzer = makeAnalyzer
        self.timeout = timeout
    }

    func evalLoginUiV2(
        source: LegadoBookSource,
        stateJson: String,
        book: [String: Any]? = nil,
        chapter: [String: Any]? = nil
    ) async throws -> String? {
        guard let loginJs = source.getLoginJs(), !loginJs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ReaderError.invalidSource("登录UI v2 缺少 loginUi/loginAction 脚本")
        }
        let script = try makeLoginUiScript(loginJs: loginJs, stateJson: stateJson, book: book, chapter: chapter)
        return try await JSSourceExecution.run(timeout: timeout) {
            try executeScript(script: script, source: source, book: book, chapter: chapter)
        }
    }

    func evalLoginActionV2(
        source: LegadoBookSource,
        action: String,
        stateJson: String,
        formJson: String,
        book: [String: Any]? = nil,
        chapter: [String: Any]? = nil
    ) async throws -> String? {
        guard let loginJs = source.getLoginJs(), !loginJs.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ReaderError.invalidSource("登录UI v2 缺少 loginUi/loginAction 脚本")
        }
        let script = try makeLoginActionScript(
            loginJs: loginJs,
            action: action,
            stateJson: stateJson,
            formJson: formJson,
            book: book,
            chapter: chapter
        )
        return try await JSSourceExecution.run(timeout: timeout) {
            try executeScript(script: script, source: source, book: book, chapter: chapter)
        }
    }

    private func makeLoginUiScript(
        loginJs: String,
        stateJson: String,
        book: [String: Any]?,
        chapter: [String: Any]?
    ) throws -> String {
        let stateLiteral = try Self.jsonLiteral(stateJson)
        let bookLiteral = try Self.jsonLiteral(book)
        let chapterLiteral = try Self.jsonLiteral(chapter)

        let program = """
        \(JSRuntime.legadoConstAdaptedScript(loginJs))
        ;(function () {
          if (typeof loginUi !== "function") return "m";
          var r = loginUi(JSON.parse(String(__loginState)));
          if (r === null || r === undefined) return "n";
          if (r instanceof String) r = r.toString();
          if (typeof r === "string") return "s" + r;
          var j;
          try { j = JSON.stringify(r); }
          catch (e) { throw new Error("JS返回值 JSON.stringify 失败: " + (e && e.message ? e.message : e)); }
          return j === undefined ? "n" : "j" + j;
        })();
        """

        return """
        (function (__loginState, book, chapter, sourceApi) {
          return eval(\(try Self.jsonLiteral(program)));
        }).call(this, \(stateLiteral), \(bookLiteral), \(chapterLiteral), source)
        """
    }

    private func makeLoginActionScript(
        loginJs: String,
        action: String,
        stateJson: String,
        formJson: String,
        book: [String: Any]?,
        chapter: [String: Any]?
    ) throws -> String {
        let actionLiteral = try Self.jsonLiteral(action)
        let stateLiteral = try Self.jsonLiteral(stateJson)
        let formLiteral = try Self.jsonLiteral(formJson)
        let bookLiteral = try Self.jsonLiteral(book)
        let chapterLiteral = try Self.jsonLiteral(chapter)

        let program = """
        \(JSRuntime.legadoConstAdaptedScript(loginJs))
        ;(function () {
          if (typeof loginAction !== "function") return "m";
          var r = loginAction(String(__loginAction), JSON.parse(String(__loginState)), JSON.parse(String(__loginForm)));
          if (r === null || r === undefined) return "n";
          if (r instanceof String) r = r.toString();
          if (typeof r === "string") return "s" + r;
          var j;
          try { j = JSON.stringify(r); }
          catch (e) { throw new Error("JS返回值 JSON.stringify 失败: " + (e && e.message ? e.message : e)); }
          return j === undefined ? "n" : "j" + j;
        })();
        """

        return """
        (function (__loginAction, __loginState, __loginForm, book, chapter, sourceApi) {
          return eval(\(try Self.jsonLiteral(program)));
        }).call(this, \(actionLiteral), \(stateLiteral), \(formLiteral), \(bookLiteral), \(chapterLiteral), source)
        """
    }

    private func executeScript(
        script: String,
        source: LegadoBookSource,
        book: [String: Any]?,
        chapter: [String: Any]?
    ) throws -> String? {
        let stringBook: [String: String] = (book ?? [:]).reduce(into: [:]) { partial, pair in
            if let str = pair.value as? String {
                partial[pair.key] = str
            } else if let num = pair.value as? NSNumber {
                partial[pair.key] = num.stringValue
            }
        }
        let stringChapter: [String: String] = (chapter ?? [:]).reduce(into: [:]) { partial, pair in
            if let str = pair.value as? String {
                partial[pair.key] = str
            } else if let num = pair.value as? NSNumber {
                partial[pair.key] = num.stringValue
            }
        }
        let params = LegadoRuntimeParams(
            key: nil,
            page: 1,
            baseURL: source.bookSourceUrl,
            book: stringBook,
            chapter: stringChapter,
            filters: [:],
            source: source,
            extras: [:]
        )
        let analyzer = makeAnalyzer()
        let output = try analyzer.evaluateLegadoJS(
            script: script,
            result: nil,
            params: params,
            executionContext: .baseSource
        )
        return try decode(output)
    }

    private func decode(_ output: Any) throws -> String? {
        guard let text = output as? String, let tag = text.first else {
            throw ReaderError.javaScriptExecutionFailed("登录脚本没有返回可识别的结果")
        }
        switch tag {
        case "m":
            throw ReaderError.javaScriptExecutionFailed("登录脚本缺少必备函数")
        case "n":
            return nil
        case "s", "j":
            return String(text.dropFirst())
        default:
            throw ReaderError.javaScriptExecutionFailed("登录脚本返回了无法识别的结果")
        }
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
        return text
            .replacingOccurrences(of: "\u{2028}", with: "\\u2028")
            .replacingOccurrences(of: "\u{2029}", with: "\\u2029")
    }
}
