//
//  JSONPathParser.swift
//  mtsk
//
//  Created by Codex on 2026/3/19.
//

import Foundation

/// Converts a JsonPath value the same way Android's JsonSmart-backed
/// `AnalyzeByJSonPath` does at its string getter boundary. Typed values stay
/// untouched while a getter is chaining; this helper is only for final
/// `getString`/`getStringList` materialization.
func androidJSONPathStringValue(_ value: Any?) -> String {
    switch value {
    case nil, is NSNull:
        return ""
    case let string as String:
        return string
    case let number as NSNumber:
        if CFGetTypeID(number) == CFBooleanGetTypeID() {
            return number.boolValue ? "true" : "false"
        }
        return androidJSONSmartNumberString(number)
    case let bool as Bool:
        return bool ? "true" : "false"
    case let array as [Any]:
        return array.map(androidJSONPathResultItemString).joined(separator: "\n")
    case let array as NSArray:
        return array.map(androidJSONPathResultItemString).joined(separator: "\n")
    case let dictionary as NSDictionary where JSONSourceObjectOrder.keys(for: dictionary) != nil:
        return androidJSONPathMapDescription(dictionary)
    case let dictionary as [String: Any]:
        return androidJSONPathMapDescription(dictionary)
    case let dictionary as NSDictionary:
        return androidJSONPathMapDescription(dictionary)
    default:
        return String(describing: value)
    }
}

private func androidJSONPathResultItemString(_ value: Any) -> String {
    if value is NSNull { return "null" }
    // Kotlin joins the outer result list; a nested json-smart JSONArray
    // contributes its compact JSON toString rather than another newline join.
    if value is NSArray || value is [Any] {
        return androidJSONSmartJSONDescription(value)
    }
    return androidJSONPathStringValue(value)
}

private func androidJSONPathMapDescription(_ dictionary: NSDictionary) -> String {
    let entries: [(String, Any)]
    if let keys = JSONSourceObjectOrder.keys(for: dictionary) {
        entries = keys.compactMap { key in dictionary[key].map { (key, $0) } }
    } else {
        var unordered: [(String, Any)] = []
        let enumerator = dictionary.keyEnumerator()
        while let key = enumerator.nextObject() {
            let name = key as? String ?? String(describing: key)
            if let value = dictionary[key] { unordered.append((name, value)) }
        }
        entries = unordered
    }
    return "{\(entries.map { key, value in "\(key)=\(androidJSONPathMapValueDescription(value))" }.joined(separator: ", "))}"
}

private func androidJSONPathMapDescription(_ dictionary: [String: Any]) -> String {
    "{\(dictionary.map { key, value in "\(key)=\(androidJSONPathMapValueDescription(value))" }.joined(separator: ", "))}"
}

private func androidJSONPathMapValueDescription(_ value: Any) -> String {
    if value is NSNull { return "null" }
    if let dictionary = value as? NSDictionary,
       JSONSourceObjectOrder.keys(for: dictionary) != nil {
        return androidJSONPathMapDescription(dictionary)
    }
    if let dictionary = value as? [String: Any] {
        return androidJSONPathMapDescription(dictionary)
    }
    if let dictionary = value as? NSDictionary {
        return androidJSONPathMapDescription(dictionary)
    }
    if value is NSArray || value is [Any] { return androidJSONSmartJSONDescription(value) }
    return androidJSONPathStringValue(value)
}

private func androidJSONSmartJSONDescription(_ value: Any) -> String {
    if value is NSNull { return "null" }
    if let text = value as? String {
        guard let data = try? JSONSerialization.data(withJSONObject: text, options: [.fragmentsAllowed]),
              let encoded = String(data: data, encoding: .utf8) else { return "\"\(text)\"" }
        return encoded
    }
    if let number = value as? NSNumber {
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "true" : "false" }
        return androidJSONSmartNumberString(number)
    }
    if let array = value as? NSArray {
        return "[\(array.map(androidJSONSmartJSONDescription).joined(separator: ","))]"
    }
    if let array = value as? [Any] {
        return "[\(array.map(androidJSONSmartJSONDescription).joined(separator: ","))]"
    }
    if let dictionary = value as? NSDictionary,
       JSONSourceObjectOrder.keys(for: dictionary) != nil {
        let entries = JSONSourceObjectOrder.keys(for: dictionary)!.compactMap { key in
            dictionary[key].map { (key, $0) }
        }
        return "{\(entries.map { key, child in "\(androidJSONSmartJSONDescription(key)):\(androidJSONSmartJSONDescription(child))" }.joined(separator: ","))}"
    }
    if let dictionary = value as? [String: Any] {
        return "{\(dictionary.map { key, child in "\(androidJSONSmartJSONDescription(key)):\(androidJSONSmartJSONDescription(child))" }.joined(separator: ","))}"
    }
    if let dictionary = value as? NSDictionary {
        let entries = dictionary.compactMap { key, child -> (String, Any)? in
            guard let key = key as? String else { return nil }
            return (key, child)
        }
        return "{\(entries.map { key, child in "\(androidJSONSmartJSONDescription(key)):\(androidJSONSmartJSONDescription(child))" }.joined(separator: ","))}"
    }
    return androidJSONSmartJSONDescription(String(describing: value))
}

private func androidJSONSmartNumberString(_ number: NSNumber) -> String {
    let type = String(cString: number.objCType)
    return ["f", "d"].contains(type) ? String(number.doubleValue) : number.stringValue
}

/// Android `AnalyzeByJSonPath.getStringList` keeps a list result as one
/// string per item and wraps scalar results in a one-item list. Null/missing
/// results are represented by an empty list after the getter catches the
/// JsonPath read failure.
func androidJSONPathStringList(_ value: Any?) -> [String] {
    guard let value, !(value is NSNull) else { return [] }
    switch value {
    case let array as [Any]:
        return array.map(androidJSONPathStringValue)
    case let array as NSArray:
        return array.map(androidJSONPathStringValue)
    default:
        return [androidJSONPathStringValue(value)]
    }
}

struct JSONPathParser {
    /// Preserve JSON text member order for a leading deep-scan filter.
    /// NSDictionary enumeration is not JSON source order. Jayway's `.[?()]`
    /// shorthand is a deep scan, and Shuqi relies on the root's featured
    /// object preceding the later data array. All values still come from
    /// JSONSerialization; this scanner records keys, not a second JSON parser.
    func read(at path: String, inJSON text: String) -> Any? {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else { return nil }
        let normalized = normalizedPath(path)
        guard !hasUnbalancedBrackets(normalized) else { return nil }
        let tokens = tokenize(normalized)
        guard case let .recursiveFilter(filter)? = tokens.first else {
            let result = read(at: path, in: object)
            if JSONSourceObjectOrder.containsDictionary(in: result ?? NSNull()),
               let objectKeys = JSONSourceObjectOrder.keys(in: data) {
                JSONSourceObjectOrder.register(objectKeys, in: object)
            }
            return result
        }
        guard let objectKeys = JSONSourceObjectOrder.keys(in: data),
              JSONSourceObjectOrder.register(objectKeys, in: object) else {
            return read(at: path, in: object)
        }
        var objectIndex = 0
        var selected: [Any] = []
        func visit(_ value: Any) {
            if let dictionary = value as? NSDictionary {
                guard objectIndex < objectKeys.count else { return }
                let keys = objectKeys[objectIndex]
                objectIndex += 1
                if matches(filter, node: dictionary) { selected.append(dictionary) }
                for key in keys { if let child = dictionary[key] { visit(child) } }
            } else if let array = value as? NSArray {
                array.forEach(visit)
            }
        }
        visit(object)
        guard objectIndex == objectKeys.count else { return read(at: path, in: object) }
        return descend(tokens: tokens.dropFirst(), currentNodes: selected)
    }
    /// Reads a JSONPath while preserving Jayway/Android's result shape.
    /// Definite paths return the single matched value; indefinite paths keep
    /// the collection even when it contains only one match.
    func read(at path: String, in object: Any) -> Any? {
        let normalized = normalizedPath(path)
        guard !normalized.isEmpty else { return object }
        guard !hasUnbalancedBrackets(normalized) else { return nil }
        let tokens = tokenize(normalized)
        guard !tokens.isEmpty else { return nil }
        let nodes = descend(tokens: tokens[...], currentNodes: [object])
        guard !nodes.isEmpty else { return nil }
        return isIndefinitePath(tokens) ? nodes : nodes[0]
    }

    func value(at path: String, in object: Any) -> Any? {
        // Keep the historical low-level contract used by ParserExecutor:
        // callers of `value` ask for the first matched node. Legado's
        // AnalyzeRule getters use `read` when they need Android's
        // definite/indefinite result shape instead.
        let normalized = normalizedPath(path)
        guard !normalized.isEmpty else { return object }
        guard !hasUnbalancedBrackets(normalized) else { return nil }
        let tokens = tokenize(normalized)
        guard !tokens.isEmpty else { return nil }
        return descend(tokens: tokens[...], currentNodes: [object]).first
    }

    func string(at path: String, in object: Any) -> String? {
        let value = read(at: path, in: object)
        guard value != nil else { return nil }
        return androidJSONPathStringValue(value)
    }

    /// Returns a JSON list result without wrapping scalar/object results.
    /// A definite path that points at an array still returns that underlying
    /// array, while a definite scalar path returns `nil`.
    func array(at path: String, in object: Any) -> [Any]? {
        guard let value = read(at: path, in: object) else { return nil }
        if let array = value as? [Any] {
            return array
        }
        if let array = value as? NSArray {
            return array.map { $0 }
        }
        return nil
    }

    private enum Token: Equatable {
        case key(String)
        case index(Int)
        case wildcard
        case recursiveKey(String)
        case recursiveWildcard
        case recursiveFilter(FilterExpression)
        case slice(start: Int?, end: Int?, step: Int?)
        case union([Token])
        case filter(FilterExpression)
    }

    private indirect enum FilterExpression: Equatable {
        case comparison(leftPath: [Token], op: FilterOperator, right: FilterOperand)
        case exists(path: [Token])
        case and([FilterExpression])
        case or([FilterExpression])
    }

    private enum FilterOperator: String, Equatable {
        case equal = "="
        case notEqual = "!="
        case regexMatch = "=~"
        case greaterThan = ">"
        case greaterThanOrEqual = ">="
        case lessThan = "<"
        case lessThanOrEqual = "<="
    }

    private enum FilterOperand: Equatable {
        case path([Token])
        case string(String)
        case number(Double)
        case bool(Bool)
        case null
        case regex(pattern: String, options: String)
    }

    private func isIndefinitePath(_ tokens: [Token]) -> Bool {
        tokens.contains { token in
            switch token {
            case .wildcard, .recursiveKey, .recursiveWildcard, .recursiveFilter, .slice, .filter:
                return true
            case .union:
                return true
            case .key, .index:
                return false
            }
        }
    }

    private func normalizedPath(_ raw: String) -> String {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // ★ 对标 Jayway `PathCompiler.compile`（json-path 2.10.0 字节码实测）：
        // 路径首字符不是 `$`(36) 也不是 `@`(64) 时，编译的是 `"$." + path`。
        // 所以 `.title` 实际是 `$..title`（深扫描），`.[0]` 是 `$..[0]`，
        // 而 `data.state[*]` 只是 `$.data.state[*]`。
        // 真实书源：南极（搜索 bookList 是 `data.state[*]`，字段写 `.title` / `.author`，
        // 名字在 `items[*]` 里，只有深扫描才取得到）。
        if !path.hasPrefix("$") && !path.hasPrefix("@") { path = "$." + path }
        if path.hasPrefix("$..") {
            path.removeFirst()
        } else if path.hasPrefix("$.") {
            path.removeFirst(2)
        } else if path == "$" {
            return ""
        } else if path.hasPrefix("$") {
            path.removeFirst()
        }
        return path
    }

    /// Reject malformed bracket expressions instead of letting the tokenizer
    /// silently return the valid prefix. Android/Jayway treats a path such as
    /// `$.items[` as an invalid read, not as the shorter `$.items` path.
    private func hasUnbalancedBrackets(_ path: String) -> Bool {
        var depth = 0
        var quote: Character?
        var escaped = false

        for character in path {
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

            if character == "\"" || character == "'" {
                quote = character
            } else if character == "[" {
                depth += 1
            } else if character == "]" {
                guard depth > 0 else { return true }
                depth -= 1
            }
        }

        return depth != 0 || quote != nil
    }

    private func tokenize(_ path: String) -> [Token] {
        var tokens: [Token] = []
        var index = path.startIndex

        while index < path.endIndex {
            let ch = path[index]
            if ch.isWhitespace || ch == "$" {
                index = path.index(after: index)
                continue
            }
            if ch == "." {
                let next = path.index(after: index)
                if next < path.endIndex, path[next] == "." {
                    index = path.index(after: next)
                    if index < path.endIndex, path[index] == "*" {
                        tokens.append(.recursiveWildcard)
                        index = path.index(after: index)
                        continue
                    }
                    if index < path.endIndex, path[index] == "[" {
                        guard let close = closingBracket(in: path, from: index) else { break }
                        let inner = path[path.index(after: index)..<close].trimmingCharacters(in: .whitespacesAndNewlines)
                        if let token = bracketToken(from: String(inner)) {
                            switch token {
                            case .key(let key):
                                tokens.append(.recursiveKey(key))
                            case .wildcard:
                                tokens.append(.recursiveWildcard)
                            case .filter(let filter):
                                tokens.append(.recursiveFilter(filter))
                            case .union(let members):
                                let recursiveMembers = members.compactMap { member -> Token? in
                                    if case .key(let key) = member {
                                        return .recursiveKey(key)
                                    }
                                    return nil
                                }
                                if !recursiveMembers.isEmpty {
                                    tokens.append(.union(recursiveMembers))
                                }
                            default:
                                tokens.append(token)
                            }
                        }
                        index = path.index(after: close)
                        continue
                    }
                    let start = index
                    while index < path.endIndex, path[index] != ".", path[index] != "[" {
                        index = path.index(after: index)
                    }
                    let key = path[start..<index].trimmingCharacters(in: .whitespacesAndNewlines)
                    if !key.isEmpty {
                        tokens.append(.recursiveKey(String(key)))
                    }
                    continue
                }
                if next < path.endIndex, path[next] == "*" {
                    tokens.append(.wildcard)
                    index = path.index(after: next)
                    continue
                }
                index = next
                continue
            }
            if ch == "*" {
                tokens.append(.wildcard)
                index = path.index(after: index)
                continue
            }
            if ch == "[" {
                guard let close = closingBracket(in: path, from: index) else { break }
                let inner = path[path.index(after: index)..<close].trimmingCharacters(in: .whitespacesAndNewlines)
                if let token = bracketToken(from: String(inner)) {
                    tokens.append(token)
                }
                index = path.index(after: close)
                continue
            }
            let start = index
            while index < path.endIndex, path[index] != ".", path[index] != "[" {
                index = path.index(after: index)
            }
            let key = path[start..<index].trimmingCharacters(in: .whitespacesAndNewlines)
            if !key.isEmpty {
                tokens.append(.key(String(key)))
            }
        }
        return tokens
    }

    private func closingBracket(in path: String, from open: String.Index) -> String.Index? {
        var index = path.index(after: open)
        var depth = 1
        var quote: Character?
        while index < path.endIndex {
            let ch = path[index]
            if let currentQuote = quote {
                if ch == currentQuote {
                    quote = nil
                }
                index = path.index(after: index)
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
                index = path.index(after: index)
                continue
            }
            if ch == "[" {
                depth += 1
            } else if ch == "]" {
                depth -= 1
                if depth == 0 {
                    return index
                }
            }
            index = path.index(after: index)
        }
        return nil
    }

    private func bracketToken(from inner: String) -> Token? {
        let trimmed = inner.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed == "*" {
            return .wildcard
        }
        if trimmed.hasPrefix("?("), trimmed.hasSuffix(")") {
            let body = String(trimmed.dropFirst(2).dropLast())
            return parseFilter(body).map(Token.filter)
        }
        let unionParts = splitTopLevel(trimmed, separator: ",")
        if unionParts.count > 1 {
            let members = unionParts.compactMap { bracketToken(from: $0) }
            return members.isEmpty ? nil : .union(members)
        }
        if let index = Int(trimmed) {
            return .index(index)
        }
        if let key = quotedString(trimmed) {
            return .key(key)
        }
        if trimmed.contains(":") {
            return sliceToken(from: trimmed)
        }
        if isBareBracketKey(trimmed) {
            return .key(trimmed)
        }
        return nil
    }

    private func sliceToken(from raw: String) -> Token? {
        let pieces = raw.split(separator: ":", omittingEmptySubsequences: false)
        guard (2...3).contains(pieces.count) else { return nil }
        func intValue(_ piece: Substring) -> Int? {
            let text = piece.trimmingCharacters(in: .whitespacesAndNewlines)
            return text.isEmpty ? nil : Int(text)
        }
        return .slice(
            start: intValue(pieces[0]),
            end: intValue(pieces[1]),
            step: pieces.count > 2 ? intValue(pieces[2]) : nil
        )
    }

    private func descend(tokens: ArraySlice<Token>, currentNodes: [Any]) -> [Any] {
        guard let head = tokens.first else {
            return currentNodes
        }
        let tail = tokens.dropFirst()
        var nextNodes: [Any] = []

        for node in currentNodes {
            switch head {
            case .key(let key):
                if key == "length()" {
                    if let array = node as? [Any] {
                        nextNodes.append(array.count)
                    } else if let entries = orderedDictionaryEntries(node) {
                        nextNodes.append(entries.count)
                    } else if let string = node as? String {
                        nextNodes.append(string.count)
                    }
                } else if let value = orderedDictionaryEntries(node)?.first(where: { $0.0 == key })?.1 {
                    nextNodes.append(value)
                } else if let array = node as? [Any], let index = normalizedIndex(Int(key), count: array.count) {
                    nextNodes.append(array[index])
                }
            case .index(let index):
                if let array = node as? [Any], let resolved = normalizedIndex(index, count: array.count) {
                    nextNodes.append(array[resolved])
                }
            case .wildcard:
                if let array = node as? [Any] {
                    nextNodes.append(contentsOf: array)
                } else if let entries = orderedDictionaryEntries(node) {
                    nextNodes.append(contentsOf: entries.map(\.1))
                }
            case .recursiveKey(let key):
                nextNodes.append(contentsOf: recursiveValues(forKey: key, in: node))
            case .recursiveWildcard:
                nextNodes.append(contentsOf: recursiveWildcardValues(in: node))
            case .recursiveFilter(let filter):
                let candidates = [node] + recursiveWildcardValues(in: node)
                nextNodes.append(contentsOf: candidates.filter {
                    $0 is NSDictionary && matches(filter, node: $0)
                })
            case .slice(let start, let end, let step):
                if let array = node as? [Any] {
                    nextNodes.append(contentsOf: slice(array, start: start, end: end, step: step))
                }
            case .union(let members):
                for member in members {
                    nextNodes.append(contentsOf: descend(tokens: [member][...], currentNodes: [node]))
                }
            case .filter(let filter):
                if let array = node as? [Any] {
                    let matchedNodes = array.filter { matches(filter, node: $0) }
                    appendFilterMatches(matchedNodes, tail: tail, to: &nextNodes)
                } else if let entries = orderedDictionaryEntries(node) {
                    // After a wildcard, each object is already an individual
                    // candidate. Match that object before falling back to the
                    // legacy object-value filter used by `$.map[?()]`.
                    if matches(filter, node: node) {
                        appendFilterMatches([node], tail: tail, to: &nextNodes)
                    } else {
                        let matchedNodes = entries.map(\.1).filter { matches(filter, node: $0) }
                        appendFilterMatches(Array(matchedNodes), tail: tail, to: &nextNodes)
                    }
                }
            }
        }
        guard !nextNodes.isEmpty else { return [] }
        return descend(tokens: tail, currentNodes: nextNodes)
    }

    /// Keep a filtered result as a collection when the next token selects an
    /// index, slice, wildcard, or union. This matches Android JSONPath paths
    /// such as `items[?(@.selected)][0].name` and
    /// `items[?(@.selected)][*].name`; ordinary property traversal still
    /// fans out across every matched object.
    private func appendFilterMatches(
        _ matches: [Any],
        tail: ArraySlice<Token>,
        to output: inout [Any]
    ) {
        guard let next = tail.first else {
            output.append(contentsOf: matches)
            return
        }
        switch next {
        case .index, .slice, .wildcard:
            output.append(matches)
        case .union(let members):
            // An index/slice/wildcard union continues to address the
            // filtered collection. A key union (for example
            // `['name','id']`) must instead visit each matched object.
            let preservesCollection = members.allSatisfy { member in
                switch member {
                case .index, .slice, .wildcard:
                    return true
                default:
                    return false
                }
            }
            if preservesCollection {
                output.append(matches)
            } else {
                output.append(contentsOf: matches)
            }
        default:
            output.append(contentsOf: matches)
        }
    }

    private func recursiveValues(forKey key: String, in node: Any) -> [Any] {
        var output: [Any] = []
        if let entries = orderedDictionaryEntries(node) {
            // Android's recursive descent is pre-order: a matching key on the
            // current object wins before nested metadata (e.g. comic
            // path_word before author/theme path_word). The former post-order
            // traversal selected a nested theme slug for 088's tocUrl.
            // Emit the current object's direct match before descending into
            // any child, independent of NSDictionary enumeration order.
            for (entryKey, value) in entries where entryKey == key {
                output.append(value)
            }
            // A matching value can itself contain further matching keys.
            for (_, value) in entries {
                output.append(contentsOf: recursiveValues(forKey: key, in: value))
            }
        } else if let array = node as? [Any] {
            for value in array {
                output.append(contentsOf: recursiveValues(forKey: key, in: value))
            }
        }
        return output
    }

    private func recursiveWildcardValues(in node: Any) -> [Any] {
        var output: [Any] = []
        if let entries = orderedDictionaryEntries(node) {
            for (_, value) in entries {
                output.append(value)
                output.append(contentsOf: recursiveWildcardValues(in: value))
            }
        } else if let array = node as? [Any] {
            for value in array {
                output.append(value)
                output.append(contentsOf: recursiveWildcardValues(in: value))
            }
        }
        return output
    }

    /// Keep the input order exposed by Foundation's NSDictionary when JSON
    /// came from JSONSerialization. That mirrors Android's JsonSmart
    /// LinkedHashMap traversal. Swift dictionaries are accepted as a fallback
    /// for values produced by JavaScript/native callers and retain their own
    /// iteration order without imposing an alphabetical sort.
    private func orderedDictionaryEntries(_ value: Any) -> [(String, Any)]? {
        if let dictionary = value as? NSDictionary {
            if let keys = JSONSourceObjectOrder.keys(for: dictionary) {
                return keys.compactMap { key in dictionary[key].map { (key, $0) } }
            }
            var entries: [(String, Any)] = []
            let enumerator = dictionary.keyEnumerator()
            while let key = enumerator.nextObject() {
                let name = key as? String ?? String(describing: key)
                if let child = dictionary[key] {
                    entries.append((name, child))
                }
            }
            return entries
        }
        if let dictionary = value as? [String: Any] {
            return dictionary.map { ($0.key, $0.value) }
        }
        return nil
    }

    private func normalizedIndex(_ index: Int?, count: Int) -> Int? {
        guard let index else { return nil }
        let resolved = index < 0 ? count + index : index
        return (0..<count).contains(resolved) ? resolved : nil
    }

    private func isBareBracketKey(_ text: String) -> Bool {
        guard !text.isEmpty else { return false }
        guard text.rangeOfCharacter(from: CharacterSet(charactersIn: "[]'\"?,:*")) == nil else { return false }
        return text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil
    }

    private func slice(_ array: [Any], start: Int?, end: Int?, step rawStep: Int?) -> [Any] {
        guard !array.isEmpty else { return [] }
        let step = rawStep ?? 1
        guard step != 0 else { return [] }
        let count = array.count
        func normalized(_ value: Int?, default defaultValue: Int) -> Int {
            guard let value else { return defaultValue }
            let adjusted = value < 0 ? count + value : value
            return min(max(adjusted, 0), count)
        }

        var output: [Any] = []
        if step > 0 {
            let lower = normalized(start, default: 0)
            let upper = normalized(end, default: count)
            guard lower < upper else { return [] }
            var index = lower
            while index < upper {
                output.append(array[index])
                index += step
            }
        } else {
            func normalizedReverse(_ value: Int?, default defaultValue: Int) -> Int {
                guard let value else { return defaultValue }
                let adjusted = value < 0 ? count + value : value
                return min(max(adjusted, -1), count - 1)
            }
            let lower = normalizedReverse(end, default: -1)
            var index = normalizedReverse(start, default: count - 1)
            while index > lower, array.indices.contains(index) {
                output.append(array[index])
                index += step
            }
        }
        return output
    }

    private func parseFilter(_ raw: String) -> FilterExpression? {
        let expression = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        let orParts = splitTopLevelOperator(expression, operatorText: "||")
        if orParts.count > 1 {
            let filters = orParts.compactMap(parseFilter)
            return filters.count == orParts.count ? .or(filters) : nil
        }
        let andParts = splitTopLevelOperator(expression, operatorText: "&&")
        if andParts.count > 1 {
            let filters = andParts.compactMap(parseFilter)
            return filters.count == andParts.count ? .and(filters) : nil
        }
        for op in [">=", "<=", "!=", "==", "=~", "=", ">", "<"] {
            guard let range = rangeOfFilterOperator(op, in: expression) else { continue }
            let left = expression[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
            let right = expression[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
            let leftPath = tokenizeFilterPath(String(left))
            guard !leftPath.isEmpty, let filterOperator = filterOperator(op), let operand = filterOperand(String(right)) else {
                return nil
            }
            return .comparison(leftPath: leftPath, op: filterOperator, right: operand)
        }
        // Legado's Android JSONPath accepts existence filters such as
        // `.[?(@.bookName)]`.  They are predicates, not XPath expressions.
        let path = tokenizeFilterPath(expression)
        return path.isEmpty ? nil : .exists(path: path)
    }

    private func rangeOfFilterOperator(_ op: String, in expression: String) -> Range<String.Index>? {
        var index = expression.startIndex
        var quote: Character?
        var bracketDepth = 0
        var parenDepth = 0
        while index < expression.endIndex {
            let ch = expression[index]
            if let currentQuote = quote {
                if ch == currentQuote {
                    quote = nil
                }
                index = expression.index(after: index)
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
                index = expression.index(after: index)
                continue
            }
            if ch == "[" {
                bracketDepth += 1
                index = expression.index(after: index)
                continue
            }
            if ch == "]" {
                bracketDepth = max(bracketDepth - 1, 0)
                index = expression.index(after: index)
                continue
            }
            if ch == "(" {
                parenDepth += 1
                index = expression.index(after: index)
                continue
            }
            if ch == ")" {
                parenDepth = max(parenDepth - 1, 0)
                index = expression.index(after: index)
                continue
            }
            if bracketDepth == 0, parenDepth == 0,
               expression[index...].hasPrefix(op) {
                return index..<expression.index(index, offsetBy: op.count)
            }
            index = expression.index(after: index)
        }
        return nil
    }

    private func splitTopLevel(_ raw: String, separator: Character) -> [String] {
        var parts: [String] = []
        var buffer = ""
        var quote: Character?
        var bracketDepth = 0
        var parenDepth = 0
        var escaped = false

        for ch in raw {
            if let currentQuote = quote {
                buffer.append(ch)
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == currentQuote {
                    quote = nil
                }
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
                buffer.append(ch)
                continue
            }
            if ch == "[" {
                bracketDepth += 1
            } else if ch == "]" {
                bracketDepth = max(bracketDepth - 1, 0)
            } else if ch == "(" {
                parenDepth += 1
            } else if ch == ")" {
                parenDepth = max(parenDepth - 1, 0)
            } else if ch == separator, bracketDepth == 0, parenDepth == 0 {
                parts.append(buffer.trimmingCharacters(in: .whitespacesAndNewlines))
                buffer.removeAll(keepingCapacity: true)
                continue
            }
            buffer.append(ch)
        }
        parts.append(buffer.trimmingCharacters(in: .whitespacesAndNewlines))
        return parts
    }

    private func splitTopLevelOperator(_ raw: String, operatorText: String) -> [String] {
        var parts: [String] = []
        var buffer = ""
        var index = raw.startIndex
        var quote: Character?
        var bracketDepth = 0
        var parenDepth = 0
        var escaped = false

        while index < raw.endIndex {
            let ch = raw[index]
            if let currentQuote = quote {
                buffer.append(ch)
                if escaped {
                    escaped = false
                } else if ch == "\\" {
                    escaped = true
                } else if ch == currentQuote {
                    quote = nil
                }
                index = raw.index(after: index)
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
                buffer.append(ch)
                index = raw.index(after: index)
                continue
            }
            if ch == "[" {
                bracketDepth += 1
            } else if ch == "]" {
                bracketDepth = max(bracketDepth - 1, 0)
            } else if ch == "(" {
                parenDepth += 1
            } else if ch == ")" {
                parenDepth = max(parenDepth - 1, 0)
            }
            if bracketDepth == 0, parenDepth == 0, raw[index...].hasPrefix(operatorText) {
                parts.append(buffer.trimmingCharacters(in: .whitespacesAndNewlines))
                buffer.removeAll(keepingCapacity: true)
                index = raw.index(index, offsetBy: operatorText.count)
                continue
            }
            buffer.append(ch)
            index = raw.index(after: index)
        }
        parts.append(buffer.trimmingCharacters(in: .whitespacesAndNewlines))
        return parts
    }

    private func filterOperator(_ raw: String) -> FilterOperator? {
        switch raw {
        case "=", "==":
            return .equal
        case "!=":
            return .notEqual
        case "=~":
            return .regexMatch
        case ">":
            return .greaterThan
        case ">=":
            return .greaterThanOrEqual
        case "<":
            return .lessThan
        case "<=":
            return .lessThanOrEqual
        default:
            return nil
        }
    }

    private func tokenizeFilterPath(_ raw: String) -> [Token] {
        var path = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if path.hasPrefix("@") || path.hasPrefix("$") {
            path.removeFirst()
        }
        if path.hasPrefix(".") {
            path.removeFirst()
        }
        return tokenize(path)
    }

    private func filterOperand(_ raw: String) -> FilterOperand? {
        let value = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let regex = regexLiteral(value) {
            return .regex(pattern: regex.pattern, options: regex.options)
        }
        if let text = quotedString(value) {
            return .string(text)
        }
        if value.hasPrefix("@") || value.hasPrefix("$") {
            let path = tokenizeFilterPath(value)
            return path.isEmpty ? nil : .path(path)
        }
        if value.lowercased() == "true" {
            return .bool(true)
        }
        if value.lowercased() == "false" {
            return .bool(false)
        }
        if value.lowercased() == "null" {
            return .null
        }
        if let number = Double(value) {
            return .number(number)
        }
        return .string(value)
    }

    private func regexLiteral(_ raw: String) -> (pattern: String, options: String)? {
        guard raw.hasPrefix("/") else { return nil }
        var index = raw.index(after: raw.startIndex)
        var pattern = ""
        var escaped = false

        while index < raw.endIndex {
            let ch = raw[index]
            if escaped {
                pattern.append(ch)
                escaped = false
            } else if ch == "\\" {
                pattern.append(ch)
                escaped = true
            } else if ch == "/" {
                let options = raw[raw.index(after: index)...]
                    .trimmingCharacters(in: .whitespacesAndNewlines)
                return (pattern, options)
            } else {
                pattern.append(ch)
            }
            index = raw.index(after: index)
        }
        return nil
    }

    private func quotedString(_ raw: String) -> String? {
        guard raw.count >= 2,
              let first = raw.first,
              let last = raw.last,
              (first == "\"" || first == "'"),
              first == last else {
            return nil
        }
        let body = raw.dropFirst().dropLast()
        return String(body)
            .replacingOccurrences(of: "\\\(first)", with: String(first))
            .replacingOccurrences(of: "\\\\", with: "\\")
    }

    private func matches(_ filter: FilterExpression, node: Any) -> Bool {
        switch filter {
        case .comparison(let leftPath, let op, let right):
            let left = descend(tokens: leftPath[...], currentNodes: [node]).first
            if op == .regexMatch, case .regex(let pattern, let options) = right {
                return regexMatches(left, pattern: pattern, options: options)
            }
            let right = value(for: right, node: node)
            return compare(left, right, op: op)
        case .exists(let path):
            guard let value = descend(tokens: path[...], currentNodes: [node]).first else {
                return false
            }
            if value is NSNull {
                return false
            }
            if let bool = value as? Bool {
                return bool
            }
            if let text = value as? String {
                return !text.isEmpty
            }
            return true
        case .and(let filters):
            return filters.allSatisfy { matches($0, node: node) }
        case .or(let filters):
            return filters.contains { matches($0, node: node) }
        }
    }

    private func value(for operand: FilterOperand, node: Any) -> Any? {
        switch operand {
        case .path(let path):
            return descend(tokens: path[...], currentNodes: [node]).first
        case .string(let value):
            return value
        case .number(let value):
            return value
        case .bool(let value):
            return value
        case .null:
            return NSNull()
        case .regex:
            return nil
        }
    }

    private func compare(_ left: Any?, _ right: Any?, op: FilterOperator) -> Bool {
        switch op {
        case .equal:
            return comparableString(left) == comparableString(right)
        case .notEqual:
            return comparableString(left) != comparableString(right)
        case .greaterThan, .greaterThanOrEqual, .lessThan, .lessThanOrEqual:
            guard let lhs = numericValue(left), let rhs = numericValue(right) else {
                return false
            }
            switch op {
            case .greaterThan:
                return lhs > rhs
            case .greaterThanOrEqual:
                return lhs >= rhs
            case .lessThan:
                return lhs < rhs
            case .lessThanOrEqual:
                return lhs <= rhs
            case .equal, .notEqual, .regexMatch:
                return false
            }
        case .regexMatch:
            return false
        }
    }

    private func regexMatches(_ value: Any?, pattern: String, options rawOptions: String) -> Bool {
        let text = comparableString(value)
        var options: NSRegularExpression.Options = []
        if rawOptions.contains("i") {
            options.insert(.caseInsensitive)
        }
        if rawOptions.contains("s") {
            options.insert(.dotMatchesLineSeparators)
        }
        guard let regex = try? NSRegularExpression(pattern: pattern, options: options) else {
            return false
        }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.firstMatch(in: text, range: range) != nil
    }

    private func numericValue(_ value: Any?) -> Double? {
        switch value {
        case let number as NSNumber:
            return number.doubleValue
        case let double as Double:
            return double
        case let int as Int:
            return Double(int)
        case let text as String:
            return Double(text.trimmingCharacters(in: .whitespacesAndNewlines))
        default:
            return nil
        }
    }

    private func comparableString(_ value: Any?) -> String {
        if value == nil || value is NSNull {
            return ""
        }
        // NSNumber bridges Swift integers and booleans alike. Check its
        // CoreFoundation type before the Bool cast so numeric `1` remains
        // comparable to JSONPath's numeric literal `1`, instead of being
        // mistaken for `true` on a Swift-dictionary input.
        if let number = value as? NSNumber {
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                return number.boolValue ? "true" : "false"
            }
            return number.stringValue
        }
        if let bool = value as? Bool {
            return bool ? "true" : "false"
        }
        if let number = numericValue(value) {
            return String(number)
        }
        return stringValue(value) ?? ""
    }

    private func stringValue(_ value: Any?) -> String? {
        guard let value, !(value is NSNull) else { return nil }
        return androidJSONPathStringValue(value)
    }
}
