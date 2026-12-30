import Foundation

enum LegadoRuleDelimiter: String, CaseIterable, Equatable {
    case fallback = "||"
    case parallel = "&&"
    case interleave = "%%"
    case replacement = "##"

    static let combination: [LegadoRuleDelimiter] = [.parallel, .fallback, .interleave]
}

enum LegadoRuleScanMode: Equatable {
    case rule
    case code
}

/// The Android implementation selects combination operators inside the
/// concrete backend and getter, rather than applying one global grammar to
/// every source rule. Keep this context explicit so JSONPath/XPath can omit
/// operators that their `getString` implementations do not consume.
enum LegadoRuleGetterKind: Equatable {
    case string
    case stringList
    case element
    case elements
}

/// The parts of Android `AnalyzeRule`'s SourceRule lifecycle that differ by
/// getter. Keeping this explicit prevents the chain executor from silently
/// applying string-only stages to element getters.
struct LegadoSourceRuleLifecycleProfile: Equatable {
    let appliesMakeUpRule: Bool
    let appliesReplacement: Bool
    let preservesObjectResult: Bool

    static let string = LegadoSourceRuleLifecycleProfile(
        appliesMakeUpRule: true,
        appliesReplacement: true,
        preservesObjectResult: true
    )
    static let stringList = string
    static let element = string
    /// Android `AnalyzeRule.getElements()` intentionally performs `putRule`
    /// only. It does not call `makeUpRule(result)` or apply `##` replacement.
    static let elements = LegadoSourceRuleLifecycleProfile(
        appliesMakeUpRule: false,
        appliesReplacement: false,
        preservesObjectResult: true
    )

    static func profile(for getter: LegadoRuleGetterKind) -> Self {
        switch getter {
        case .string: return .string
        case .stringList: return .stringList
        case .element: return .element
        case .elements: return .elements
        }
    }
}

enum LegadoRuleBackend: Equatable {
    case jsoup
    case xpath
    case jsonPath
    case regex
    case javaScript
}

/// Syntax ownership for the rule text consumed by a backend.  Android keeps
/// some prefixes on `SourceRule.rule` until the concrete backend receives it
/// (notably `@CSS:`), while other prefixes are consumed by `SourceRule` itself.
/// Keeping that distinction in the IR prevents evaluators from guessing a
/// prefix a second time.
enum LegadoBackendSyntax: Equatable {
    case automatic
    case legadoJSoup
    case css
    case xpath
    case jsonPath
    case javaScript
    case regex
}

/// SourceRule's explicit Android mode.  The mode belongs to the source-rule
/// lifecycle, not to the response content: a JSON response can still be
/// consumed by a JSoup rule and a string result can be consumed by JSONPath.
enum LegadoSourceRuleMode: String, Equatable {
    case defaultJSoup
    case jsonPath
    case xpath
    case javaScript
    case regex

    var backend: LegadoRuleBackend {
        switch self {
        case .defaultJSoup: return .jsoup
        case .jsonPath: return .jsonPath
        case .xpath: return .xpath
        case .javaScript: return .javaScript
        case .regex: return .regex
        }
    }
}

/// Hints supplied by the SourceRule lifecycle. `defaultJSoup` is deliberately
/// not represented here: Android's `Mode.Default` still auto-selects JSON when
/// the active AnalyzeRule content is JSON. Only an explicit `@CSS:`/`@@` rule
/// is a forced JSoup request.
enum LegadoSourceRuleModeHint: Equatable {
    case javaScript
    case regex
    case forcedJSoup
    case xpath
    case jsonPath
}

enum LegadoContentKind: Equatable {
    case html
    case json
    case object
    case unknown

    var isJSON: Bool {
        self == .json || self == .object
    }

    static func detect(_ value: Any) -> LegadoContentKind {
        switch value {
        case is NSDictionary, is NSArray, is [String: Any], is [Any]:
            return .object
        case let string as String:
            let trimmed = string.trimmingCharacters(in: .whitespacesAndNewlines)
            guard ((trimmed.hasPrefix("{") && trimmed.hasSuffix("}"))
                || (trimmed.hasPrefix("[") && trimmed.hasSuffix("]"))),
                  let data = trimmed.data(using: .utf8),
                  (try? JSONSerialization.jsonObject(with: data)) != nil else {
                return .html
            }
            return .json
        default:
            return .unknown
        }
    }
}

/// Identifies how the current AnalyzeRule content entered the getter. Android
/// gives bare fields on a Rhino NativeObject direct key/value lookup;
/// ordinary dictionaries produced by JSON or JavaScript continue through the
/// normal SourceRule chain. This marker is therefore explicit instead of
/// inferred from the Swift value's shape.
enum LegadoContentOrigin: String, Equatable {
    case normal
    case nativeObject
}

/// A JavaScriptCore return value can carry provenance that is not represented
/// by Foundation's NSDictionary/NSArray bridge.  Keep that marker alongside
/// the bridged value until the SourceRule evaluator turns it into a node.
/// This prevents JSON provider maps from being mistaken for Rhino
/// NativeObjects merely because JavaScriptCore materialized both as
/// NSDictionary.
struct LegadoJavaScriptOutput {
    let value: Any
    let contentOrigin: LegadoContentOrigin
}

/// Context used while resolving a SourceRule's Android mode. It keeps
/// content-derived state separate from an explicit mode hint.
struct LegadoSourceRuleParseContext: Equatable {
    let contentKind: LegadoContentKind
    /// Android's AnalyzeRule.isJSON is sticky across result/provider changes.
    /// An optional value keeps legacy callers that only provide contentKind
    /// source-compatible while stateful AnalyzeRule callers provide the oracle.
    let analyzeRuleIsJSON: Bool?
    let regexModeActive: Bool
    let allInOne: Bool
    let modeHint: LegadoSourceRuleModeHint?

    init(
        contentKind: LegadoContentKind = .unknown,
        analyzeRuleIsJSON: Bool? = nil,
        regexModeActive: Bool = false,
        allInOne: Bool = false,
        modeHint: LegadoSourceRuleModeHint? = nil
    ) {
        self.contentKind = contentKind
        self.analyzeRuleIsJSON = analyzeRuleIsJSON
        self.regexModeActive = regexModeActive
        self.allInOne = allInOne
        self.modeHint = modeHint
    }

    init(content: Any, regexModeActive: Bool = false, allInOne: Bool = false, modeHint: LegadoSourceRuleModeHint? = nil) {
        let detected = LegadoContentKind.detect(content)
        self.init(
            contentKind: detected,
            analyzeRuleIsJSON: detected.isJSON,
            regexModeActive: regexModeActive,
            allInOne: allInOne,
            modeHint: modeHint
        )
    }
}

/// SourceRule-level IR.  It owns lifecycle syntax (`@put`, mode hints and
/// replacement) while `LegadoRuleExpression` remains limited to backend
/// combination operators.
struct LegadoSourceRuleIR: Equatable {
    let mode: LegadoSourceRuleMode
    /// JSON can also be inferred from the current document. That must not
    /// reinterpret a literal object key such as "meta.name" as a path.
    let hasExplicitJSONPath: Bool
    var usesNativeProperty: Bool { mode != .javaScript && !hasExplicitJSONPath }

    let activatesRegexMode: Bool
    let rawRule: String
    /// The backend-facing rule after SourceRule annotations and owned mode
    /// prefixes have been consumed.
    let backendRule: String
    let backendSyntax: LegadoBackendSyntax
    let putAnnotations: [LegadoPutAnnotation]
    let inlineExpressions: [LegadoInlineExpression]
    let replacement: LegadoReplacement?
}

/// Public façade for parsing Android SourceRule lifecycle syntax.
struct LegadoSourceRuleParser {
    private let parser: LegadoRuleParser

    init(parser: LegadoRuleParser = LegadoRuleParser()) {
        self.parser = parser
    }

    func parse(
        _ rawRule: String,
        mode: LegadoSourceRuleMode? = nil
    ) -> LegadoSourceRuleIR {
        parser.parseSourceRule(rawRule, mode: mode)
    }

    func parse(
        _ rawRule: String,
        context: LegadoSourceRuleParseContext
    ) -> LegadoSourceRuleIR {
        parser.parseSourceRule(rawRule, context: context)
    }

    func parseChain(
        _ rawRule: String,
        context: LegadoSourceRuleParseContext = LegadoSourceRuleParseContext()
    ) -> [LegadoSourceRuleIR] {
        parser.parseSourceRuleChain(rawRule, context: context)
    }
}

struct LegadoRuleOperatorProfile: Equatable {
    let delimiters: [LegadoRuleDelimiter]
    let scanMode: LegadoRuleScanMode

    init(
        delimiters: [LegadoRuleDelimiter],
        scanMode: LegadoRuleScanMode = .rule
    ) {
        self.delimiters = delimiters
        self.scanMode = scanMode
    }
}

enum LegadoRuleOperatorProfiles {
    static let jsoupString = LegadoRuleOperatorProfile(
        delimiters: LegadoRuleDelimiter.combination
    )
    static let jsoupStringList = jsoupString
    static let jsoupElement = jsoupString
    static let jsoupElements = jsoupString

    static let xpathString = LegadoRuleOperatorProfile(
        delimiters: [.parallel, .fallback]
    )
    static let xpathStringList = LegadoRuleOperatorProfile(
        delimiters: LegadoRuleDelimiter.combination
    )
    static let xpathElement = xpathStringList
    static let xpathElements = xpathStringList

    static let jsonString = LegadoRuleOperatorProfile(
        delimiters: [.parallel, .fallback],
        scanMode: .code
    )
    static let jsonStringList = LegadoRuleOperatorProfile(
        delimiters: LegadoRuleDelimiter.combination,
        scanMode: .code
    )
    static let jsonElement = LegadoRuleOperatorProfile(
        delimiters: [],
        scanMode: .code
    )
    static let jsonElements = LegadoRuleOperatorProfile(
        delimiters: LegadoRuleDelimiter.combination,
        scanMode: .code
    )

    static func profile(
        backend: LegadoRuleBackend,
        getter: LegadoRuleGetterKind
    ) -> LegadoRuleOperatorProfile {
        switch (backend, getter) {
        case (.jsoup, .string): return jsoupString
        case (.jsoup, .stringList): return jsoupStringList
        case (.jsoup, .element): return jsoupElement
        case (.jsoup, .elements): return jsoupElements
        case (.xpath, .string): return xpathString
        case (.xpath, .stringList): return xpathStringList
        case (.xpath, .element): return xpathElement
        case (.xpath, .elements): return xpathElements
        case (.jsonPath, .string): return jsonString
        case (.jsonPath, .stringList): return jsonStringList
        case (.jsonPath, .element): return jsonElement
        case (.jsonPath, .elements): return jsonElements
        case (.regex, _), (.javaScript, _):
            return LegadoRuleOperatorProfile(delimiters: [], scanMode: .code)
        }
    }
}

struct LegadoRuleParsingContext: Equatable {
    let backend: LegadoRuleBackend
    let getter: LegadoRuleGetterKind

    var profile: LegadoRuleOperatorProfile {
        LegadoRuleOperatorProfiles.profile(backend: backend, getter: getter)
    }
}

struct LegadoRuleScanResult: Equatable {
    let parts: [String]
    let delimiter: LegadoRuleDelimiter?
}

enum LegadoRulePrefix: String, Equatable {
    case css
    case xpath
    case json
    case javascript
    case regex
}

struct LegadoPutAnnotation: Equatable {
    let key: String
    let value: String?
    /// Preserve source syntax for @put values. Android's putRule evaluates
    /// bare values as rules but callers commonly use quoted values as
    /// literals. Keep this metadata out of semantic equality so existing
    /// parser-shape assertions remain focused on the public key/value IR.
    let wasExplicitlyQuoted: Bool

    init(key: String, value: String?, wasExplicitlyQuoted: Bool = false) {
        self.key = key
        self.value = value
        self.wasExplicitlyQuoted = wasExplicitlyQuoted
    }

    static func == (lhs: LegadoPutAnnotation, rhs: LegadoPutAnnotation) -> Bool {
        lhs.key == rhs.key && lhs.value == rhs.value
    }
}

struct LegadoInlineExpression: Equatable {
    let raw: String
    let body: String
}

struct LegadoRuleAtom: Equatable {
    let raw: String
    let prefix: LegadoRulePrefix?
    let putAnnotations: [LegadoPutAnnotation]
    let inlineExpressions: [LegadoInlineExpression]
}

struct LegadoReplacement: Equatable {
    let pattern: String
    let replacement: String
    let replaceFirst: Bool
}

/// The result of Android's `SourceRule.makeUpRule` replacement split. Android
/// uses a literal `String.split("##")` after all `@get`/`{{...}}` fragments
/// have been materialized; empty segments are significant and a fourth (or
/// later) segment only toggles `replaceFirst`.
struct LegadoAndroidReplacementComponents: Equatable {
    let rule: String
    let replacement: LegadoReplacement?
}

/// A SourceRule after Android's makeUpRule phase. The backend receives the
/// post-`##` rule while replacement is applied to the typed result only after
/// backend evaluation.
struct LegadoMaterializedSourceRule: Equatable {
    let backendRule: String
    let replacement: LegadoReplacement?
    let didExpand: Bool
}

/// Keep the Android suffix contract, including empty segments. Inside
/// JS, only a delimiter outside a literal or comment starts the suffix.
func legadoAndroidReplacementComponents(
    _ rawRule: String,
    javaScript: Bool = false
) -> LegadoAndroidReplacementComponents {
    guard let first = rawRule.range(of: "##") else {
        return LegadoAndroidReplacementComponents(rule: rawRule, replacement: nil)
    }
    let start: String.Index
    if javaScript {
        guard let marker = LegadoScriptScanner.boundary(.replacement, in: rawRule, from: rawRule.startIndex) else {
            return LegadoAndroidReplacementComponents(rule: rawRule, replacement: nil)
        }
        start = marker
    } else {
        start = first.lowerBound
    }
    let parts = rawRule[rawRule.index(start, offsetBy: 2)...].components(separatedBy: "##")
    return LegadoAndroidReplacementComponents(
        rule: rawRule[..<start].trimmingCharacters(in: .whitespacesAndNewlines),
        replacement: LegadoReplacement(
            pattern: parts[0],
            replacement: parts.count > 1 ? parts[1] : "",
            replaceFirst: parts.count > 2
        )
    )
}

indirect enum LegadoRuleExpression: Equatable {
    case atom(LegadoRuleAtom)
    case fallback([LegadoRuleExpression])
    case parallel([LegadoRuleExpression])
    case interleave([LegadoRuleExpression])
    case replacement(LegadoRuleExpression, LegadoReplacement)
}

/// Android Legado's RuleAnalyzer is a stateful delimiter scanner rather than a
/// conventional precedence parser. It finds the first legal top-level
/// delimiter and then continues splitting on that delimiter only. This type
/// intentionally exposes that behavior without evaluating any rule backend.
struct LegadoRuleScanner {
    func scan(
        _ rawRule: String,
        profile: LegadoRuleOperatorProfile
    ) -> LegadoRuleScanResult {
        scan(rawRule, separators: profile.delimiters, mode: profile.scanMode)
    }

    func scan(
        _ rawRule: String,
        context: LegadoRuleParsingContext
    ) -> LegadoRuleScanResult {
        scan(rawRule, profile: context.profile)
    }

    func scan(
        _ rawRule: String,
        separators: [LegadoRuleDelimiter] = LegadoRuleDelimiter.combination,
        mode: LegadoRuleScanMode = .rule
    ) -> LegadoRuleScanResult {
        let rule = rawRule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rule.isEmpty, !separators.isEmpty else {
            return LegadoRuleScanResult(parts: rule.isEmpty ? [] : [rule], delimiter: nil)
        }

        var state = ScanState(mode: mode)
        var index = rule.startIndex
        var firstDelimiter: LegadoRuleDelimiter?
        while index < rule.endIndex {
            if state.canSplit {
                if let firstDelimiter,
                   rule[index...].hasPrefix(firstDelimiter.rawValue) {
                    index = rule.index(index, offsetBy: firstDelimiter.rawValue.count)
                    state.resetAfterDelimiter()
                    continue
                }
                if firstDelimiter == nil,
                   let delimiter = matchingDelimiter(in: rule, at: index, separators: separators) {
                    firstDelimiter = delimiter
                    index = rule.index(index, offsetBy: delimiter.rawValue.count)
                    state.resetAfterDelimiter()
                    continue
                }
            }
            state.consume(rule[index])
            index = rule.index(after: index)
        }

        guard let delimiter = firstDelimiter else {
            return LegadoRuleScanResult(parts: [rule], delimiter: nil)
        }
        return LegadoRuleScanResult(
            parts: split(rule, on: delimiter, mode: mode),
            delimiter: delimiter
        )
    }

    private func split(
        _ rule: String,
        on delimiter: LegadoRuleDelimiter,
        mode: LegadoRuleScanMode
    ) -> [String] {
        var state = ScanState(mode: mode)
        var parts: [String] = []
        var buffer = ""
        var index = rule.startIndex

        while index < rule.endIndex {
            if state.canSplit, rule[index...].hasPrefix(delimiter.rawValue) {
                parts.append(buffer.trimmingCharacters(in: .whitespacesAndNewlines))
                buffer.removeAll(keepingCapacity: true)
                index = rule.index(index, offsetBy: delimiter.rawValue.count)
                state.resetAfterDelimiter()
                continue
            }

            let character = rule[index]
            state.consume(character)
            buffer.append(character)
            index = rule.index(after: index)
        }

        parts.append(buffer.trimmingCharacters(in: .whitespacesAndNewlines))
        return parts
    }

    private func matchingDelimiter(
        in rule: String,
        at index: String.Index,
        separators: [LegadoRuleDelimiter]
    ) -> LegadoRuleDelimiter? {
        separators.first { rule[index...].hasPrefix($0.rawValue) }
    }

    private struct ScanState {
        let mode: LegadoRuleScanMode
        var quote: Character?
        var escaped = false
        var regexLiteral = false
        var regexCharacterClassDepth = 0
        var bracketDepth = 0
        var parenthesisDepth = 0
        var braceDepth = 0
        var previousSignificantCharacter: Character?

        init(mode: LegadoRuleScanMode) {
            self.mode = mode
        }

        var canSplit: Bool {
            quote == nil
                && !escaped
                && !regexLiteral
                && bracketDepth == 0
                && parenthesisDepth == 0
                && braceDepth == 0
        }

        mutating func resetAfterDelimiter() {
            escaped = false
            previousSignificantCharacter = nil
        }

        mutating func consume(_ character: Character) {
            if escaped {
                escaped = false
                previousSignificantCharacter = character
                return
            }

            if let currentQuote = quote {
                if mode == .code {
                    if character == "\\" {
                        escaped = true
                    } else if character == currentQuote {
                        quote = nil
                    }
                } else if character == currentQuote {
                    quote = nil
                }
                if !character.isWhitespace {
                    previousSignificantCharacter = character
                }
                return
            }

            if regexLiteral {
                if character == "\\" {
                    escaped = true
                } else if character == "[" {
                    regexCharacterClassDepth += 1
                } else if character == "]" {
                    regexCharacterClassDepth = max(0, regexCharacterClassDepth - 1)
                } else if character == "/", regexCharacterClassDepth == 0 {
                    regexLiteral = false
                }
                if !character.isWhitespace {
                    previousSignificantCharacter = character
                }
                return
            }

            if character == "\\" {
                escaped = true
                previousSignificantCharacter = character
                return
            }

            if character == "'" || character == "\"" || character == "`" {
                quote = character
                previousSignificantCharacter = character
                return
            }

            if mode == .code,
               character == "/",
               canStartRegexLiteral(after: previousSignificantCharacter) {
                regexLiteral = true
                regexCharacterClassDepth = 0
                previousSignificantCharacter = character
                return
            }

            switch character {
            case "[":
                bracketDepth += 1
            case "]":
                bracketDepth = max(0, bracketDepth - 1)
            case "(":
                parenthesisDepth += 1
            case ")":
                parenthesisDepth = max(0, parenthesisDepth - 1)
            case "{":
                braceDepth += 1
            case "}":
                braceDepth = max(0, braceDepth - 1)
            default:
                break
            }
            if !character.isWhitespace {
                previousSignificantCharacter = character
            }
        }

        private func canStartRegexLiteral(after previous: Character?) -> Bool {
            guard let previous else { return true }
            return "([{=,:;!&|?+-*%^~<>".contains(previous)
        }
    }
}

/// Parse-only intermediate representation for Android Legado source rules.
/// The evaluator is deliberately not coupled to this type in Commit B.
struct LegadoRuleParser {
    private let scanner: LegadoRuleScanner

    init(scanner: LegadoRuleScanner = LegadoRuleScanner()) {
        self.scanner = scanner
    }

    func scan(
        _ rawRule: String,
        separators: [LegadoRuleDelimiter] = LegadoRuleDelimiter.combination,
        mode: LegadoRuleScanMode = .rule
    ) -> LegadoRuleScanResult {
        scanner.scan(rawRule, separators: separators, mode: mode)
    }

    func scan(
        _ rawRule: String,
        profile: LegadoRuleOperatorProfile
    ) -> LegadoRuleScanResult {
        scanner.scan(rawRule, profile: profile)
    }

    func scan(
        _ rawRule: String,
        context: LegadoRuleParsingContext
    ) -> LegadoRuleScanResult {
        scanner.scan(rawRule, context: context)
    }

    func putAnnotations(in rawRule: String) -> [LegadoPutAnnotation] {
        collectPutAnnotations(parse(rawRule))
    }

    /// Parses SourceRule lifecycle syntax before backend-specific expression
    /// parsing.  This is deliberately separate from `parse(_:)`: the latter
    /// only models `&&`, `||` and `%%` inside one backend rule.
    func parseSourceRule(
        _ rawRule: String,
        mode explicitMode: LegadoSourceRuleMode? = nil
    ) -> LegadoSourceRuleIR {
        let context = LegadoSourceRuleParseContext(
            modeHint: explicitMode.map { modeHint(for: $0) }
        )
        return parseSourceRule(rawRule, context: context, forcedMode: explicitMode)
    }

    func parseSourceRule(
        _ rawRule: String,
        context: LegadoSourceRuleParseContext
    ) -> LegadoSourceRuleIR {
        parseSourceRule(rawRule, context: context, forcedMode: nil)
    }

    /// Mirrors AnalyzeRule.splitSourceRule's JS_PATTERN split. `<js>` blocks
    /// are non-greedy and become their own JavaScript SourceRule; `@js:` is
    /// greedy to the end of the rule and therefore has no tail SourceRule.
    func parseSourceRuleChain(
        _ rawRule: String,
        context: LegadoSourceRuleParseContext = LegadoSourceRuleParseContext()
    ) -> [LegadoSourceRuleIR] {
        var normalized = rawRule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return [] }

        var result: [LegadoSourceRuleIR] = []
        // Android's all-in-one marker is session syntax. Consume the leading
        // colon before splitting JS_PATTERN, but keep the activation signal
        // on the first IR so the evaluator can persist regex mode.
        let hasLeadingRegexMarker = context.allInOne
            && context.modeHint == nil
            && normalized.hasPrefix(":")
        if hasLeadingRegexMarker {
            normalized.removeFirst()
        }
        var currentContext = hasLeadingRegexMarker
            ? LegadoSourceRuleParseContext(
                contentKind: context.contentKind,
                regexModeActive: true,
                allInOne: context.allInOne,
                modeHint: context.modeHint
            )
            : context
        var leadingRegexActivationPending = hasLeadingRegexMarker
        var pendingLifecyclePrefix = ""

        func appendRule(_ rawRule: String, forcedMode: LegadoSourceRuleMode? = nil) {
            let effectiveRawRule = pendingLifecyclePrefix + rawRule
            pendingLifecyclePrefix = ""
            let parsedValue = parseSourceRule(effectiveRawRule, context: currentContext, forcedMode: forcedMode)
            let parsed: LegadoSourceRuleIR
            if leadingRegexActivationPending {
                parsed = LegadoSourceRuleIR(
                    mode: parsedValue.mode,
                    hasExplicitJSONPath: parsedValue.hasExplicitJSONPath,
                    activatesRegexMode: true,
                    rawRule: parsedValue.rawRule,
                    backendRule: parsedValue.backendRule,
                    backendSyntax: parsedValue.backendSyntax,
                    putAnnotations: parsedValue.putAnnotations,
                    inlineExpressions: parsedValue.inlineExpressions,
                    replacement: parsedValue.replacement
                )
                leadingRegexActivationPending = false
            } else {
                parsed = parsedValue
            }
            result.append(parsed)
            if parsed.activatesRegexMode {
                currentContext = LegadoSourceRuleParseContext(
                    contentKind: currentContext.contentKind,
                    regexModeActive: true,
                    allInOne: currentContext.allInOne,
                    modeHint: currentContext.modeHint
                )
            }
        }

        var cursor = normalized.startIndex
        while let script = LegadoScriptScanner.nextScript(in: normalized, from: cursor) {
            let prefix = normalized[cursor..<script.range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            if !prefix.isEmpty {
                let prefixIR = parseSourceRule(prefix, context: currentContext)
                if prefixIR.backendRule.isEmpty, !prefixIR.putAnnotations.isEmpty {
                    pendingLifecyclePrefix += prefix
                } else {
                    appendRule(prefix)
                }
            }
            appendRule(normalized[script.body].trimmingCharacters(in: .whitespacesAndNewlines), forcedMode: .javaScript)
            cursor = script.range.upperBound
        }
        let tail = normalized[cursor...].trimmingCharacters(in: .whitespacesAndNewlines)
        if !tail.isEmpty { appendRule(tail) }
        if !pendingLifecyclePrefix.isEmpty {
            let pending = pendingLifecyclePrefix
            pendingLifecyclePrefix = ""
            appendRule(pending)
        }
        return result
    }

    private func parseSourceRule(
        _ rawRule: String,
        context: LegadoSourceRuleParseContext,
        forcedMode: LegadoSourceRuleMode?
    ) -> LegadoSourceRuleIR {
        let normalized = rawRule.trimmingCharacters(in: .whitespacesAndNewlines)
        var backendRule = normalized
        var putAnnotations: [LegadoPutAnnotation] = []

        let script = forcedMode == .javaScript || context.modeHint == .javaScript
            || backendRule.prefix(4).lowercased() == "@js:"
        while let annotation = nextAndroidPut(in: backendRule, javaScript: script) {
            putAnnotations.append(contentsOf: parsePutAnnotations(annotation.body))
            backendRule.removeSubrange(annotation.range)
            backendRule = backendRule.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        // Mode is a property of the backend rule after SourceRule-level
        // annotations have been removed.  A leading @put must not mask an
        // explicit @json/@xpath/@js mode.
        let mode = forcedMode ?? sourceRuleMode(for: backendRule, context: context)

        // A dynamic rule may generate more delimiters. Split it once, after
        // @get and inline expressions have supplied their values.
        let hasDeferredTemplate = backendRule.contains("{{")
            || backendRule.range(of: "@get:{", options: .caseInsensitive) != nil
        var replacement: LegadoReplacement?
        if !hasDeferredTemplate {
            let components = legadoAndroidReplacementComponents(backendRule, javaScript: mode == .javaScript)
            backendRule = components.rule
            replacement = components.replacement
        }

        let backend = normalizeBackendRule(
            backendRule,
            mode: mode,
            context: context,
            forcedMode: forcedMode
        )

        return LegadoSourceRuleIR(
            mode: mode,
            hasExplicitJSONPath: mode == .jsonPath && (
                context.modeHint == .jsonPath || backendRule.prefix(6).lowercased() == "@json:"
                    || backendRule.hasPrefix("$.") || backendRule.hasPrefix("$[") || backendRule == "$"
            ),
            activatesRegexMode: forcedMode == nil
                && context.allInOne
                && context.modeHint == nil
                && mode == .regex
                && backendRule.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(":"),
            rawRule: normalized,
            backendRule: backend.rule,
            backendSyntax: backend.syntax,
            putAnnotations: putAnnotations,
            inlineExpressions: inlineExpressions(in: backendRule),
            replacement: replacement
        )
    }

    private func normalizeBackendRule(
        _ rawRule: String,
        mode: LegadoSourceRuleMode,
        context: LegadoSourceRuleParseContext,
        forcedMode: LegadoSourceRuleMode?
    ) -> (rule: String, syntax: LegadoBackendSyntax) {
        let trimmed = rawRule.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = trimmed.lowercased()

        // SourceRule consumes these prefixes before the backend is invoked.
        if lowered.hasPrefix("@xpath:") {
            return (String(trimmed.dropFirst(7)).trimmingCharacters(in: .whitespacesAndNewlines), .xpath)
        }
        if lowered.hasPrefix("@json:") {
            return (String(trimmed.dropFirst(6)).trimmingCharacters(in: .whitespacesAndNewlines), .jsonPath)
        }
        if lowered.hasPrefix("@css:") {
            // Android's JSoup SourceRule deliberately retains @CSS: until
            // AnalyzeByJSoup strips it. The IR owns the prefix and records the
            // JSoup dialect explicitly, so the evaluator receives bare CSS.
            return (String(trimmed.dropFirst(5)).trimmingCharacters(in: .whitespacesAndNewlines), .css)
        }
        if trimmed.hasPrefix("@@") {
            return (String(trimmed.dropFirst(2)).trimmingCharacters(in: .whitespacesAndNewlines), .legadoJSoup)
        }
        if lowered.hasPrefix("@js:") {
            return (String(trimmed.dropFirst(4)).trimmingCharacters(in: .whitespacesAndNewlines), .javaScript)
        }

        if forcedMode == nil,
           context.allInOne,
           context.modeHint == nil,
           mode == .regex,
           trimmed.hasPrefix(":") {
            return (String(trimmed.dropFirst()).trimmingCharacters(in: .whitespacesAndNewlines), .regex)
        }

        switch mode {
        case .xpath: return (trimmed, .xpath)
        case .jsonPath: return (trimmed, .jsonPath)
        case .javaScript: return (trimmed, .javaScript)
        case .regex: return (trimmed, .regex)
        case .defaultJSoup: return (trimmed, .automatic)
        }
    }

    func parse(
        _ rawRule: String,
        context: LegadoRuleParsingContext
    ) -> LegadoRuleExpression {
        parse(rawRule, profile: context.profile)
    }

    func parse(
        _ rawRule: String,
        profile: LegadoRuleOperatorProfile = LegadoRuleOperatorProfile(
            delimiters: LegadoRuleDelimiter.combination
        )
    ) -> LegadoRuleExpression {
        let rule = rawRule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rule.isEmpty else {
            return .atom(makeAtom(""))
        }

        let replacementScan = scanner.scan(
            rule,
            separators: [.replacement],
            mode: profile.scanMode
        )
        if replacementScan.delimiter == .replacement,
           replacementScan.parts.count >= 2 {
            let parts = replacementScan.parts
            let replacement = LegadoReplacement(
                pattern: parts[1],
                replacement: parts.count > 2 ? parts[2] : "",
                replaceFirst: parts.count > 3
            )
            return .replacement(parseCombination(parts[0], profile: profile), replacement)
        }

        return parseCombination(rule, profile: profile)
    }

    private func parseCombination(
        _ rule: String,
        profile: LegadoRuleOperatorProfile
    ) -> LegadoRuleExpression {
        let result = scanner.scan(
            rule,
            separators: profile.delimiters,
            mode: profile.scanMode
        )
        guard let delimiter = result.delimiter else {
            return .atom(makeAtom(rule))
        }

        let atoms = result.parts.map { LegadoRuleExpression.atom(makeAtom($0)) }
        switch delimiter {
        case .fallback:
            return .fallback(atoms)
        case .parallel:
            return .parallel(atoms)
        case .interleave:
            return .interleave(atoms)
        case .replacement:
            return .atom(makeAtom(rule))
        }
    }

    private func makeAtom(_ rawRule: String) -> LegadoRuleAtom {
        var raw = rawRule.trimmingCharacters(in: .whitespacesAndNewlines)
        var putAnnotations: [LegadoPutAnnotation] = []

        while let annotation = nextTopLevelPut(in: raw) {
            putAnnotations.append(contentsOf: parsePutAnnotations(annotation.body))
            raw.removeSubrange(annotation.range)
            raw = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        }

        return LegadoRuleAtom(
            raw: raw,
            prefix: prefix(for: raw),
            putAnnotations: putAnnotations,
            inlineExpressions: inlineExpressions(in: raw)
        )
    }

    private func modeHint(for mode: LegadoSourceRuleMode) -> LegadoSourceRuleModeHint {
        switch mode {
        case .javaScript: return .javaScript
        case .regex: return .regex
        case .xpath: return .xpath
        case .jsonPath: return .jsonPath
        case .defaultJSoup: return .forcedJSoup
        }
    }

    private func sourceRuleMode(
        for rawRule: String,
        context: LegadoSourceRuleParseContext
    ) -> LegadoSourceRuleMode {
        let rule = rawRule.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = rule.lowercased()
        if context.modeHint == .javaScript {
            return .javaScript
        }
        if lowered.hasPrefix("@js:") {
            return .javaScript
        }
        if context.modeHint == .regex || (context.allInOne && rule.hasPrefix(":")) || context.regexModeActive {
            return .regex
        }
        if lowered.hasPrefix("@css:") || rule.hasPrefix("@@") || context.modeHint == .forcedJSoup {
            return .defaultJSoup
        }
        if lowered.hasPrefix("@xpath:") || context.modeHint == .xpath {
            return .xpath
        }
        if lowered.hasPrefix("@json:") || context.modeHint == .jsonPath {
            return .jsonPath
        }
        if (context.analyzeRuleIsJSON ?? context.contentKind.isJSON)
            || rule.hasPrefix("$.")
            || rule.hasPrefix("$[") {
            return .jsonPath
        }
        // Legacy callers do not always expose AnalyzeRule's allInOne flag.
        // Keep the established `:pattern` fallback so existing regex rules do
        // not regress while the stateful allInOne path is being migrated.
        if rule.hasPrefix(":") {
            return .regex
        }
        if rule.hasPrefix("/") {
            return .xpath
        }
        return .defaultJSoup
    }

    private func collectPutAnnotations(_ expression: LegadoRuleExpression) -> [LegadoPutAnnotation] {
        switch expression {
        case let .atom(atom):
            return atom.putAnnotations
        case let .fallback(branches), let .parallel(branches), let .interleave(branches):
            return branches.flatMap(collectPutAnnotations)
        case let .replacement(inner, _):
            return collectPutAnnotations(inner)
        }
    }

    private func prefix(for rawRule: String) -> LegadoRulePrefix? {
        let rule = rawRule.trimmingCharacters(in: .whitespacesAndNewlines)
        let lowered = rule.lowercased()
        if lowered.hasPrefix("@js:") || lowered.hasPrefix("<js>") {
            return .javascript
        }
        if lowered.hasPrefix("@xpath:") || rule.hasPrefix("/") {
            return .xpath
        }
        if lowered.hasPrefix("@json:") || rule.hasPrefix("$") || rule.hasPrefix(".[") {
            return .json
        }
        if lowered.hasPrefix("@css:") || rule.hasPrefix("@@") {
            return .css
        }
        if rule.hasPrefix(":") {
            return .regex
        }
        return nil
    }

    private func nextTopLevelPut(in text: String) -> (range: Range<String.Index>, body: String)? {
        var state = PutScanState()
        var index = text.startIndex
        while index < text.endIndex {
            if state.canMatch,
               text[index...].prefix(6).lowercased() == "@put:{",
               let close = matchingBrace(in: text, openingAt: text.index(index, offsetBy: 5)) {
                let end = text.index(after: close)
                let bodyStart = text.index(index, offsetBy: 6)
                return (index..<end, String(text[bodyStart..<close]))
            }
            state.consume(text[index])
            index = text.index(after: index)
        }
        return nil
    }

    /// Android's SourceRule splitter uses `@put:(\{[^}]+?\})` rather than a
    /// balanced-brace parser. Keep this compatibility path separate from the
    /// safer generic expression parser so malformed/nested annotations retain
    /// Android's first-closing-brace behavior.
    private func nextAndroidPut(in text: String, javaScript: Bool) -> (range: Range<String.Index>, body: String)? {
        var searchStart = text.startIndex
        while let marker = LegadoScriptScanner.nextPut(in: text, from: searchStart, javaScript: javaScript) {
            let bodyStart = text.index(marker, offsetBy: 6)
            guard let close = text[bodyStart...].firstIndex(of: "}") else { return nil }
            let end = text.index(after: close)
            if bodyStart != close { return (marker..<end, String(text[bodyStart..<close])) }
            searchStart = end
        }
        return nil
    }

    private func parsePutAnnotations(_ body: String) -> [LegadoPutAnnotation] {
        let objectText = "{\(body)}"
        if let data = objectText.data(using: .utf8),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            return object.keys.sorted().map { key in
                LegadoPutAnnotation(
                    key: key,
                    value: stringValue(object[key]),
                    wasExplicitlyQuoted: rawPutValue(for: key, in: body).map(isQuotedPutValue) ?? false
                )
            }
        }

        // Gson's lenient fallback still requires a complete value. Android's
        // regex may hand us a truncated nested object/string (it stops at the
        // first `}`), in which case neither strict nor lenient parsing yields
        // a put map; do not turn that malformed fragment into a partial key.
        guard isBalancedLenientPutBody(body) else { return [] }
        return splitTopLevel(body, separator: ",").compactMap { item in
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let colon = trimmed.firstIndex(of: ":") else {
                return trimmed.isEmpty ? nil : LegadoPutAnnotation(key: unquote(trimmed), value: nil)
            }
            let key = unquote(String(trimmed[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines))
            let rawValue = String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            let value = unquote(rawValue)
            return key.isEmpty ? nil : LegadoPutAnnotation(
                key: key,
                value: value,
                wasExplicitlyQuoted: isQuotedPutValue(rawValue)
            )
        }
    }

    private func rawPutValue(for key: String, in body: String) -> String? {
        splitTopLevel(body, separator: ",").compactMap { item in
            let trimmed = item.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let colon = trimmed.firstIndex(of: ":") else { return nil }
            let itemKey = unquote(String(trimmed[..<colon]).trimmingCharacters(in: .whitespacesAndNewlines))
            guard itemKey == key else { return nil }
            return String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespacesAndNewlines)
        }.first
    }

    private func isQuotedPutValue(_ value: String) -> Bool {
        guard value.count >= 2,
              let first = value.first,
              let last = value.last else {
            return false
        }
        return (first == "\"" && last == "\"") || (first == "'" && last == "'")
    }

    private func isBalancedLenientPutBody(_ body: String) -> Bool {
        var quote: Character?
        var escaped = false
        var braceDepth = 0
        var bracketDepth = 0

        for character in body {
            if let currentQuote = quote {
                if escaped {
                    escaped = false
                } else if character == "\\" {
                    escaped = true
                } else if character == currentQuote {
                    quote = nil
                }
                continue
            }

            if character == "'" || character == "\"" || character == "`" {
                quote = character
                continue
            }
            switch character {
            case "{": braceDepth += 1
            case "}":
                braceDepth -= 1
                if braceDepth < 0 { return false }
            case "[": bracketDepth += 1
            case "]":
                bracketDepth -= 1
                if bracketDepth < 0 { return false }
            default: break
            }
        }
        return quote == nil && !escaped && braceDepth == 0 && bracketDepth == 0
    }

    private func inlineExpressions(in text: String) -> [LegadoInlineExpression] {
        LegadoScriptScanner.templates(in: text).map { span in
            LegadoInlineExpression(raw: String(text[span.range]),
                                   body: text[span.body].trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private func matchingBrace(
        in text: String,
        openingAt opening: String.Index
    ) -> String.Index? {
        var state = PutScanState()
        var depth = 0
        var index = opening
        while index < text.endIndex {
            let character = text[index]
            if state.quote != nil {
                state.consume(character)
                index = text.index(after: index)
                continue
            }
            if character == "'" || character == "\"" || character == "`" {
                state.consume(character)
            } else if character == "{" {
                depth += 1
            } else if character == "}" {
                depth -= 1
                if depth == 0 {
                    return index
                }
            }
            index = text.index(after: index)
        }
        return nil
    }

    private func splitTopLevel(_ text: String, separator: Character) -> [String] {
        var state = PutScanState()
        var output: [String] = []
        var buffer = ""
        for character in text {
            if state.canMatch, character == separator {
                output.append(buffer)
                buffer.removeAll(keepingCapacity: true)
            } else {
                state.consume(character)
                buffer.append(character)
            }
        }
        output.append(buffer)
        return output
    }

    private func unquote(_ value: String) -> String {
        guard value.count >= 2,
              let first = value.first,
              let last = value.last,
              (first == "\"" && last == "\"" || first == "'" && last == "'") else {
            return value
        }
        return String(value.dropFirst().dropLast())
    }

    private func stringValue(_ value: Any?) -> String? {
        switch value {
        case let string as String:
            return string
        case let number as NSNumber:
            return number.stringValue
        case let bool as Bool:
            return bool ? "true" : "false"
        case nil, is NSNull:
            return nil
        default:
            return value.map(String.init(describing:))
        }
    }

    private struct PutScanState {
        var quote: Character?
        var escaped = false

        var canMatch: Bool { quote == nil && !escaped }

        mutating func consume(_ character: Character) {
            if escaped {
                escaped = false
                return
            }
            if let currentQuote = quote {
                if character == "\\" {
                    escaped = true
                } else if character == currentQuote {
                    quote = nil
                }
                return
            }
            if character == "'" || character == "\"" || character == "`" {
                quote = character
            }
        }
    }
}
