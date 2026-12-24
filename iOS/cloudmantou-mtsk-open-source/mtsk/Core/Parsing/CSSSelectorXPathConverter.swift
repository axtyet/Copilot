//
//  CSSSelectorXPathConverter.swift
//  mtsk
//
//  Created by Codex on 2026/5/5.
//

import Foundation

struct CSSSelectorXPathConverter {
    func xpath(for rawSelector: String) -> String {
        let selector = rawSelector.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !selector.isEmpty else { return "//*" }
        if selector.hasPrefix("/") {
            return normalizeJQueryPseudoXPath(selector)
        }
        if isChildrenSelector(selector) {
            return "(//*[not(self::html) and not(self::body)])[1]/*"
        }
        // Android Legado's legacy selector grammar treats
        // `class.foo bar baz` as one element carrying all three classes.
        // A normal CSS tokenizer would interpret the spaces as descendant
        // combinators, which silently drops the matching element on iOS.
        if let legacyClassXPath = legacyClassSelectorXPath(selector) {
            return legacyClassXPath
        }

        let groups = splitSelectorGroups(selector)
        let xpaths = groups.map(xpathForSingleSelector)
            .map { $0.isEmpty ? "//*" : $0 }
        return xpaths.isEmpty ? "//*" : xpaths.joined(separator: " | ")
    }

    private func legacyClassSelectorXPath(_ selector: String) -> String? {
        let tokens = selector.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard let first = tokens.first, first.lowercased().hasPrefix("class."), tokens.count > 1 else {
            return nil
        }
        var classNames = [String(first.dropFirst(6))]
        classNames.append(contentsOf: tokens.dropFirst())
        classNames = classNames
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        guard !classNames.isEmpty,
              classNames.allSatisfy({ !$0.contains(where: { "#[]>()+~".contains($0) }) }) else {
            return nil
        }
        let predicates = classNames.map(classPredicate)
        return "//*[\(predicates.joined(separator: "]["))]"
    }

    func relativeXPath(for selector: String) -> String {
        let xpath = xpath(for: selector)
        if xpath.hasPrefix("//") {
            return String(xpath.dropFirst(2))
        }
        if xpath.hasPrefix("/") {
            return String(xpath.dropFirst())
        }
        return xpath
    }

    private func isChildrenSelector(_ selector: String) -> Bool {
        ["children", "child", ">"].contains(selector)
    }

    private func xpathForSingleSelector(_ selector: String) -> String {
        var chain = tokenizeCSSSelector(selector)
        guard !chain.isEmpty else { return "//*" }
        let resultPositionPredicate: String?
        if let lastIndex = chain.indices.last {
            var lastValue = chain[lastIndex].value
            resultPositionPredicate = extractTrailingPositionPredicate(from: &lastValue)
            chain[lastIndex] = CSSSelectorToken(value: lastValue, combinator: chain[lastIndex].combinator)
        } else {
            resultPositionPredicate = nil
        }

        var xpath = ""
        for (index, token) in chain.enumerated() {
            let segment = xpathSegment(for: token.value)
            if index == 0 {
                xpath += "//\(segment)"
            } else {
                switch token.combinator {
                case .descendant:
                    xpath += "//\(segment)"
                case .directChild:
                    xpath += "/\(segment)"
                case .adjacentSibling:
                    xpath += "/following-sibling::*[1]/self::\(segment)"
                case .generalSibling:
                    xpath += "/following-sibling::\(segment)"
                }
            }
        }
        if let resultPositionPredicate {
            return "(\(xpath))[\(resultPositionPredicate)]"
        }
        return xpath
    }

    private enum CSSCombinator {
        case descendant
        case directChild
        case adjacentSibling
        case generalSibling
    }

    private struct CSSSelectorToken {
        let value: String
        let combinator: CSSCombinator
    }

    private func tokenizeCSSSelector(_ selector: String) -> [CSSSelectorToken] {
        var tokens: [CSSSelectorToken] = []
        var buffer = ""
        var bracketDepth = 0
        var parenDepth = 0
        var quote: Character?
        var nextCombinator: CSSCombinator = .descendant

        func flush() {
            let value = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
            if !value.isEmpty {
                tokens.append(CSSSelectorToken(value: value, combinator: nextCombinator))
                nextCombinator = .descendant
            }
            buffer = ""
        }

        for ch in selector {
            if let currentQuote = quote {
                buffer.append(ch)
                if ch == currentQuote {
                    quote = nil
                }
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
                buffer.append(ch)
                continue
            }
            switch ch {
            case "[":
                bracketDepth += 1
                buffer.append(ch)
            case "]":
                bracketDepth = max(0, bracketDepth - 1)
                buffer.append(ch)
            case "(":
                parenDepth += 1
                buffer.append(ch)
            case ")":
                parenDepth = max(0, parenDepth - 1)
                buffer.append(ch)
            case ">" where bracketDepth == 0 && parenDepth == 0:
                flush()
                nextCombinator = .directChild
            case "+" where bracketDepth == 0 && parenDepth == 0:
                flush()
                nextCombinator = .adjacentSibling
            case "~" where bracketDepth == 0 && parenDepth == 0:
                flush()
                nextCombinator = .generalSibling
            case " ", "\n", "\t", "\r":
                if bracketDepth == 0 && parenDepth == 0 {
                    flush()
                } else {
                    buffer.append(ch)
                }
            default:
                buffer.append(ch)
            }
        }
        flush()
        return tokens
    }

    private func xpathSegment(for rawToken: String) -> String {
        var token = rawToken.trimmingCharacters(in: .whitespacesAndNewlines)
        let positionPredicate = extractTrailingPositionPredicate(from: &token)
        token = token.replacingOccurrences(of: #"\[-?\d+(?::[+-]?\d+){0,2}\]$"#, with: "", options: .regularExpression)
        token = token.replacingOccurrences(of: #"[.!]-?\d+(?::[+-]?\d+){0,2}$"#, with: "", options: .regularExpression)
        guard !token.isEmpty else { return "*" }

        if token.hasPrefix("class.") {
            token = "." + String(token.dropFirst(6))
        } else if token.hasPrefix("id.") {
            token = "#" + String(token.dropFirst(3))
        } else if token.hasPrefix("tag.") {
            token = String(token.dropFirst(4))
        } else if token.hasPrefix("text.") {
            // Android's getElementsContainingOwnText() only inspects text
            // owned directly by the element, not all descendant text.
            return "*[contains(normalize-space(text()), \(xpathLiteral(String(token.dropFirst(5)))))]"
        }

        let parsed = parseSegment(token)
        let tagOverride = tagOverride(for: token)
        var predicates: [String] = []
        if let id = parsed.id, !id.isEmpty {
            predicates.append("@id=\(xpathLiteral(id))")
        }
        predicates.append(contentsOf: parsed.classes.map(classPredicate))
        predicates.append(contentsOf: parsed.attributes.map(attributePredicate))
        predicates.append(contentsOf: parsed.pseudoPredicates)
        if let positionPredicate {
            predicates.append(positionPredicate)
        }

        let tag = tagOverride ?? (parsed.tag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "*" : parsed.tag)
        if predicates.isEmpty {
            return tag
        }
        return "\(tag)[\(predicates.joined(separator: "]["))]"
    }

    private func tagOverride(for token: String) -> String? {
        switch token {
        case "children", "child", ">":
            return "*"
        default:
            return nil
        }
    }

    private func extractTrailingPositionPredicate(from token: inout String) -> String? {
        if let range = token.range(of: #"\[[^\]]+\]$"#, options: .regularExpression) {
            let suffix = String(token[range])
            let body = String(suffix.dropFirst().dropLast())
            if let predicate = indexListPredicate(body) {
                token.removeSubrange(range)
                return predicate
            }
        }

        if let range = token.range(of: #"[.!]-?\d+(?::-?\d+)*$"#, options: .regularExpression) {
            let suffix = String(token[range])
            let marker = suffix.first
            let body = String(suffix.dropFirst())
            if let predicate = indexListPredicate(body, excluding: marker == "!") {
                token.removeSubrange(range)
                return predicate
            }
        }

        return nil
    }

    private func indexListPredicate(_ rawBody: String, excluding forcedExcluding: Bool = false) -> String? {
        var body = rawBody.replacingOccurrences(of: " ", with: "")
        guard !body.isEmpty else { return nil }
        var excluding = forcedExcluding
        if body.hasPrefix("!") {
            excluding = true
            body.removeFirst()
        }
        let items = body.split(separator: ",")
        let predicates = items.compactMap { indexItemPredicate(String($0)) }
        // 任一项不是索引，整个方括号就不是索引列表（Android 遇到非索引字符直接跳出、交给 CSS）。
        guard !predicates.isEmpty, predicates.count == items.count else { return nil }
        let joined = predicates.joined(separator: " or ")
        return excluding ? "not(\(joined))" : joined
    }

    private func indexItemPredicate(_ item: String) -> String? {
        if item.contains(":") {
            let parts = item.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 2, parts.count <= 3 else { return nil }
            // 每段只能是空或整数，否则不是索引而是 CSS 属性选择器：`[property="og:novel:author"]`
            // 以前被拆成三段、非数字段当缺省，成了全选区间，匹配不到时返回所有元素。
            // 对齐 Android AnalyzeByJSoup.findIndexSet：遇到数字、`-`、`:`、`,`、`!` 以外的字符即不是索引。
            guard parts.allSatisfy({ $0.isEmpty || Int($0) != nil }) else { return nil }
            let start = parts[0].isEmpty ? nil : Int(parts[0])
            let end = parts[1].isEmpty ? nil : Int(parts[1])
            let step = parts.count == 3 ? (Int(parts[2]) ?? 1) : 1
            guard step != 0 else { return nil }
            return rangePredicate(start: start, end: end, step: abs(step))
        }
        guard let index = Int(item) else { return nil }
        return positionPredicate(forZeroBasedIndex: index)
    }

    private func rangePredicate(start: Int?, end: Int?, step: Int) -> String {
        let startExpression = positionExpression(forZeroBasedIndex: start ?? 0)
        let endExpression = end.map(positionExpression(forZeroBasedIndex:)) ?? "last()"
        var predicates = ["position() >= \(startExpression)", "position() <= \(endExpression)"]
        if step > 1 {
            predicates.append("(position() - \(startExpression)) mod \(step) = 0")
        }
        return "(\(predicates.joined(separator: " and ")))"
    }

    private func positionPredicate(forZeroBasedIndex index: Int) -> String {
        "position() = \(positionExpression(forZeroBasedIndex: index))"
    }

    private func positionExpression(forZeroBasedIndex index: Int) -> String {
        if index >= 0 {
            return "\(index + 1)"
        }
        if index == -1 {
            return "last()"
        }
        return "last() - \(abs(index) - 1)"
    }

    private struct ParsedSegment {
        var tag: String
        var id: String?
        var classes: [String]
        var attributes: [CSSAttribute]
        var pseudoPredicates: [String]
    }

    private struct CSSAttribute {
        let name: String
        let op: String?
        let value: String
    }

    private func parseSegment(_ token: String) -> ParsedSegment {
        var tag = ""
        var id: String?
        var classes: [String] = []
        var attributes: [CSSAttribute] = []
        var pseudoPredicates: [String] = []
        var index = token.startIndex

        func readIdentifier() -> String {
            var output = ""
            while index < token.endIndex {
                let ch = token[index]
                if ch.isLetter || ch.isNumber || ch == "_" || ch == "-" || ch == "*" {
                    output.append(ch)
                    index = token.index(after: index)
                } else {
                    break
                }
            }
            return output
        }

        if index < token.endIndex,
           token[index] != ".",
           token[index] != "#",
           token[index] != "[",
           token[index] != ":" {
            tag = readIdentifier()
        }

        while index < token.endIndex {
            let ch = token[index]
            if ch == "." {
                index = token.index(after: index)
                let value = readIdentifier()
                if !value.isEmpty {
                    classes.append(value)
                }
                continue
            }
            if ch == "#" {
                index = token.index(after: index)
                let value = readIdentifier()
                if !value.isEmpty {
                    id = value
                }
                continue
            }
            if ch == "[" {
                if let parsed = readBracketBody(in: token, at: index) {
                    attributes.append(parseAttribute(parsed.body))
                    index = parsed.nextIndex
                } else {
                    index = token.index(after: index)
                }
                continue
            }
            if ch == ":" {
                if let parsed = readPseudo(in: token, at: index) {
                    pseudoPredicates.append(contentsOf: predicateForPseudo(name: parsed.name, argument: parsed.argument))
                    index = parsed.nextIndex
                } else {
                    index = token.index(after: index)
                }
                continue
            }
            index = token.index(after: index)
        }

        return ParsedSegment(
            tag: tag.isEmpty ? "*" : tag,
            id: id,
            classes: classes,
            attributes: attributes,
            pseudoPredicates: pseudoPredicates
        )
    }

    private func readBracketBody(
        in token: String,
        at start: String.Index
    ) -> (body: String, nextIndex: String.Index)? {
        var index = token.index(after: start)
        var quote: Character?
        var body = ""
        while index < token.endIndex {
            let ch = token[index]
            if let currentQuote = quote {
                body.append(ch)
                if ch == currentQuote {
                    quote = nil
                }
                index = token.index(after: index)
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
                body.append(ch)
                index = token.index(after: index)
                continue
            }
            if ch == "]" {
                return (body, token.index(after: index))
            }
            body.append(ch)
            index = token.index(after: index)
        }
        return nil
    }

    private func readPseudo(
        in token: String,
        at start: String.Index
    ) -> (name: String, argument: String?, nextIndex: String.Index)? {
        var index = token.index(after: start)
        var name = ""
        while index < token.endIndex {
            let ch = token[index]
            if ch.isLetter || ch == "-" {
                name.append(ch)
                index = token.index(after: index)
            } else {
                break
            }
        }
        guard !name.isEmpty else { return nil }
        guard index < token.endIndex, token[index] == "(" else {
            return (name, nil, index)
        }

        var argument = ""
        var depth = 1
        var quote: Character?
        index = token.index(after: index)
        while index < token.endIndex {
            let ch = token[index]
            if let currentQuote = quote {
                argument.append(ch)
                if ch == currentQuote {
                    quote = nil
                }
                index = token.index(after: index)
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
                argument.append(ch)
                index = token.index(after: index)
                continue
            }
            if ch == "(" {
                depth += 1
                argument.append(ch)
            } else if ch == ")" {
                depth -= 1
                if depth == 0 {
                    return (name, argument, token.index(after: index))
                }
                argument.append(ch)
            } else {
                argument.append(ch)
            }
            index = token.index(after: index)
        }
        return (name, argument, index)
    }

    private func parseAttribute(_ rawBody: String) -> CSSAttribute {
        let body = rawBody.trimmingCharacters(in: .whitespacesAndNewlines)
        let operators = ["*=", "^=", "$=", "~=", "|=", "="]
        for op in operators {
            if let range = body.range(of: op) {
                let name = body[..<range.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                let value = body[range.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                    .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
                return CSSAttribute(name: String(name), op: op, value: String(value))
            }
        }
        return CSSAttribute(name: body, op: nil, value: "")
    }

    private func attributePredicate(_ attribute: CSSAttribute) -> String {
        let name = attribute.name
        guard !name.isEmpty else { return "false()" }
        guard let op = attribute.op else { return "@\(name)" }
        let value = xpathLiteral(attribute.value)
        switch op {
        case "=":
            return "@\(name)=\(value)"
        case "*=":
            return "contains(@\(name), \(value))"
        case "^=":
            return "starts-with(@\(name), \(value))"
        case "$=":
            return "substring(@\(name), string-length(@\(name)) - string-length(\(value)) + 1) = \(value)"
        case "~=":
            return "contains(concat(' ', normalize-space(@\(name)), ' '), \(xpathLiteral(" \(attribute.value) ")))"
        case "|=":
            return "@\(name)=\(value) or starts-with(@\(name), concat(\(value), '-'))"
        default:
            return "@\(name)=\(value)"
        }
    }

    private func predicateForPseudo(name rawName: String, argument rawArgument: String?) -> [String] {
        let name = rawName.lowercased()
        let argument = normalizePseudoArgument(rawArgument ?? "")
        switch name {
        case "first":
            return ["position() = 1"]
        case "last":
            return ["position() = last()"]
        case "first-child":
            return ["count(preceding-sibling::*) = 0"]
        case "last-child":
            return ["count(following-sibling::*) = 0"]
        case "contains":
            return ["contains(., \(xpathLiteral(argument)))"]
        case "eq":
            guard let position = Int(argument) else { return [] }
            return [positionPredicate(forZeroBasedIndex: position)]
        case "gt":
            guard let position = Int(argument) else { return [] }
            if position < 0 {
                return ["position() > last() - \(abs(position))"]
            }
            return ["position() > \(position + 1)"]
        case "lt":
            guard let position = Int(argument) else { return [] }
            if position < 0 {
                return ["position() < last() - \(abs(position) - 1)"]
            }
            return ["position() < \(position + 1)"]
        case "even":
            return ["position() mod 2 = 1"]
        case "odd":
            return ["position() mod 2 = 0"]
        case "has":
            return [".//\(relativeXPath(for: argument))"]
        case "not":
            guard let predicate = negatedPredicate(for: argument) else { return [] }
            return [predicate]
        case "nth-child":
            guard let predicate = nthChildPredicate(argument) else { return [] }
            return [predicate]
        default:
            return []
        }
    }

    private func nthChildPredicate(_ rawArgument: String) -> String? {
        let argument = rawArgument.replacingOccurrences(of: " ", with: "").lowercased()
        let position = "count(preceding-sibling::*) + 1"
        if argument == "odd" {
            return "(\(position)) mod 2 = 1"
        }
        if argument == "even" {
            return "(\(position)) mod 2 = 0"
        }
        if let fixed = Int(argument) {
            return "\(position) = \(fixed)"
        }
        guard let nIndex = argument.firstIndex(of: "n") else { return nil }
        let aText = String(argument[..<nIndex])
        let bText = String(argument[argument.index(after: nIndex)...])
        let a: Int
        if aText.isEmpty || aText == "+" {
            a = 1
        } else if aText == "-" {
            a = -1
        } else if let parsed = Int(aText) {
            a = parsed
        } else {
            return nil
        }
        let b = Int(bText.isEmpty ? "0" : bText) ?? 0
        if a == 0 {
            return "\(position) = \(b)"
        }
        if a > 0 {
            return "(\(position) - \(b)) mod \(a) = 0 and \(position) >= \(max(b, 1))"
        }
        let step = abs(a)
        return "(\(position) - \(b)) mod \(step) = 0 and \(position) <= \(b)"
    }

    private func negatedPredicate(for selector: String) -> String? {
        let segment = xpathSegment(for: selector)
        guard segment != "*" else { return nil }
        let parsed = segmentParts(segment)
        guard !parsed.predicates.isEmpty else {
            return "not(self::\(parsed.tag))"
        }
        let predicate = parsed.predicates.joined(separator: " and ")
        if parsed.tag == "*" {
            return "not(\(predicate))"
        }
        return "not(self::\(parsed.tag) and \(predicate))"
    }

    private func segmentParts(_ segment: String) -> (tag: String, predicates: [String]) {
        guard let open = segment.firstIndex(of: "["),
              segment.hasSuffix("]") else {
            return (segment, [])
        }
        let tag = String(segment[..<open]).trimmingCharacters(in: .whitespacesAndNewlines)
        var predicates: [String] = []
        var index = open
        while index < segment.endIndex, segment[index] == "[" {
            let start = segment.index(after: index)
            guard let close = matchingPredicateClose(in: segment, from: index) else { break }
            predicates.append(String(segment[start..<close]))
            index = segment.index(after: close)
        }
        return (tag.isEmpty ? "*" : tag, predicates)
    }

    private func matchingPredicateClose(in text: String, from open: String.Index) -> String.Index? {
        var index = text.index(after: open)
        var depth = 1
        var quote: Character?
        while index < text.endIndex {
            let ch = text[index]
            if let currentQuote = quote {
                if ch == currentQuote {
                    quote = nil
                }
                index = text.index(after: index)
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
            } else if ch == "[" {
                depth += 1
            } else if ch == "]" {
                depth -= 1
                if depth == 0 {
                    return index
                }
            }
            index = text.index(after: index)
        }
        return nil
    }

    private func splitSelectorGroups(_ selector: String) -> [String] {
        splitTopLevel(selector, separator: ",")
    }

    private func splitTopLevel(_ text: String, separator: Character) -> [String] {
        var groups: [String] = []
        var buffer = ""
        var bracketDepth = 0
        var parenDepth = 0
        var quote: Character?
        for ch in text {
            if let currentQuote = quote {
                buffer.append(ch)
                if ch == currentQuote {
                    quote = nil
                }
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
                buffer.append(ch)
                continue
            }
            switch ch {
            case "[":
                bracketDepth += 1
                buffer.append(ch)
            case "]":
                bracketDepth = max(0, bracketDepth - 1)
                buffer.append(ch)
            case "(":
                parenDepth += 1
                buffer.append(ch)
            case ")":
                parenDepth = max(0, parenDepth - 1)
                buffer.append(ch)
            case separator where bracketDepth == 0 && parenDepth == 0:
                let value = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
                if !value.isEmpty {
                    groups.append(value)
                }
                buffer = ""
            default:
                buffer.append(ch)
            }
        }
        let value = buffer.trimmingCharacters(in: .whitespacesAndNewlines)
        if !value.isEmpty {
            groups.append(value)
        }
        return groups
    }

    private func normalizeJQueryPseudoXPath(_ rawXPath: String) -> String {
        var output = ""
        var segment = ""
        var bracketDepth = 0
        var parenDepth = 0
        var quote: Character?

        func flushSegment() {
            guard !segment.isEmpty else { return }
            output += appendJQueryPseudosToXPathStep(segment)
            segment = ""
        }

        for ch in rawXPath {
            if let currentQuote = quote {
                segment.append(ch)
                if ch == currentQuote {
                    quote = nil
                }
                continue
            }
            if ch == "\"" || ch == "'" {
                quote = ch
                segment.append(ch)
                continue
            }
            switch ch {
            case "[":
                bracketDepth += 1
                segment.append(ch)
            case "]":
                bracketDepth = max(0, bracketDepth - 1)
                segment.append(ch)
            case "(":
                parenDepth += 1
                segment.append(ch)
            case ")":
                parenDepth = max(0, parenDepth - 1)
                segment.append(ch)
            case "/" where bracketDepth == 0 && parenDepth == 0:
                flushSegment()
                output.append(ch)
            default:
                segment.append(ch)
            }
        }
        flushSegment()
        return output
    }

    private func appendJQueryPseudosToXPathStep(_ step: String) -> String {
        let token = step.trimmingCharacters(in: .whitespacesAndNewlines)
        guard token.contains(":") else { return step }
        return xpathSegment(for: token)
    }

    private func normalizePseudoArgument(_ argument: String) -> String {
        argument
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .trimmingCharacters(in: CharacterSet(charactersIn: "\"'"))
    }

    private func classPredicate(_ className: String) -> String {
        "contains(concat(' ', normalize-space(@class), ' '), \(xpathLiteral(" \(className) ")))"
    }

    private func xpathLiteral(_ value: String) -> String {
        if !value.contains("'") {
            return "'\(value)'"
        }
        if !value.contains("\"") {
            return "\"\(value)\""
        }
        let parts = value.components(separatedBy: "'").map { "'\($0)'" }
        return "concat(\(parts.joined(separator: #", "\"'\", "#)))"
    }
}
