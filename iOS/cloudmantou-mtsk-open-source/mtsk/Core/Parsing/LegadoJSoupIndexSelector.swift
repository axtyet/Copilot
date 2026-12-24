import Foundation

/// Android Legado's legacy JSoup index selector.
///
/// This is deliberately evaluated after the base Elements collection has
/// been selected.  Encoding a range as an XPath predicate is insufficient:
/// XPath node sets are returned in document order, while Android preserves
/// ElementsSingle's insertion order for descending ranges and unions.
struct LegadoJSoupIndexSelector {
    enum Item {
        case index(Int)
        case range(start: Int?, end: Int?, step: Int)
    }

    let baseRule: String
    let excluding: Bool
    let items: [Item]

    /// Parses only Android's legacy index suffixes. Explicit @CSS/@XPath and
    /// JavaScript/JSON rules remain owned by their respective backends.
    static func parse(_ rawRule: String) -> LegadoJSoupIndexSelector? {
        let rule = rawRule.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rule.isEmpty else { return nil }
        let lowered = rule.lowercased()
        guard !lowered.hasPrefix("@css:"),
              !lowered.hasPrefix("@xpath:"),
              !lowered.hasPrefix("@json:"),
              !lowered.hasPrefix("@js:"),
              !lowered.hasPrefix("<js>"),
              !rule.contains("@") else {
            return nil
        }

        if rule.last == "]",
           let open = rule.lastIndex(of: "["),
           open < rule.index(before: rule.endIndex) {
            let bodyStart = rule.index(after: open)
            let bodyEnd = rule.index(before: rule.endIndex)
            let body = String(rule[bodyStart..<bodyEnd])
            if let parsed = parseItems(body) {
                return LegadoJSoupIndexSelector(
                    baseRule: String(rule[..<open]).trimmingCharacters(in: .whitespacesAndNewlines),
                    excluding: parsed.excluding,
                    items: parsed.items
                )
            }
        }

        guard let suffix = rule.range(
            of: #"[.!]-?\d+(?::-?\d+)*$"#,
            options: .regularExpression
        ) else {
            return nil
        }
        let marker = rule[suffix].first
        let bodyStart = rule.index(after: suffix.lowerBound)
        let body = String(rule[bodyStart...])
        let values = body.split(separator: ":", omittingEmptySubsequences: false).compactMap { Int($0) }
        guard !values.isEmpty,
              values.count == body.split(separator: ":", omittingEmptySubsequences: false).count else {
            return nil
        }
        return LegadoJSoupIndexSelector(
            baseRule: String(rule[..<suffix.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines),
            excluding: marker == "!",
            items: values.map(Item.index)
        )
    }

    /// Applies Android's index set semantics to any already-selected node
    /// collection. `items` are parsed left-to-right here; Android scans the
    /// source right-to-left and then iterates its ordered set in reverse,
    /// producing the same effective order. Exclusion keeps the original
    /// Elements order.
    func apply<T>(to values: [T]) -> [T] {
        guard !values.isEmpty else { return [] }
        let selected = resolvedIndexes(count: values.count)
        if excluding {
            let excluded = Set(selected)
            return values.enumerated().compactMap { excluded.contains($0.offset) ? nil : $0.element }
        }
        return selected.compactMap { values.indices.contains($0) ? values[$0] : nil }
    }

    private func resolvedIndexes(count: Int) -> [Int] {
        guard count > 0 else { return [] }
        var result: [Int] = []
        var seen = Set<Int>()

        // ElementsSingle scans its source text from right to left, then walks
        // the stored index set in reverse. The two reversals preserve the
        // source order for both bracket and legacy index lists.
        for item in items {
            for index in expand(item, count: count) where seen.insert(index).inserted {
                result.append(index)
            }
        }
        return result
    }

    private func expand(_ item: Item, count: Int) -> [Int] {
        switch item {
        case let .index(index):
            guard index >= 0 || count >= -index else { return [] }
            let resolved = index >= 0 ? index : index + count
            return (0..<count).contains(resolved) ? [resolved] : []
        case let .range(rawStart, rawEnd, rawStep):
            var start = rawStart ?? 0
            var end = rawEnd ?? (count - 1)
            if start < 0 { start += count }
            if end < 0 { end += count }

            // Android drops a range when both endpoints are outside the same
            // side of the collection, then clamps a partially out-of-range
            // endpoint to the nearest valid element.
            if (start < 0 && end < 0) || (start >= count && end >= count) {
                return []
            }
            start = min(max(start, 0), count - 1)
            end = min(max(end, 0), count - 1)

            if start == end || rawStep >= count {
                return [start]
            }

            // Preserve Android's negative-step normalization. The common
            // reverse idiom is `[-1:0]` with the default positive step.
            let step = rawStep > 0
                ? rawStep
                : (-rawStep < count ? rawStep + count : 1)
            guard step > 0 else { return [start] }

            if end >= start {
                return stride(from: start, through: end, by: step).map { $0 }
            }
            return stride(from: start, through: end, by: -step).map { $0 }
        }
    }

    private static func parseItems(_ rawBody: String) -> (excluding: Bool, items: [Item])? {
        // ElementsSingle's scanner skips only the literal ASCII space
        // character. Tabs/newlines terminate index parsing and leave the
        // suffix to the normal CSS parser, matching Android's loop.
        var body = rawBody.replacingOccurrences(of: " ", with: "")
        guard !body.isEmpty else { return nil }
        var excluding = false
        if body.first == "!" {
            excluding = true
            body.removeFirst()
        }
        guard !body.isEmpty else { return nil }

        let items = body.split(separator: ",", omittingEmptySubsequences: false).compactMap(parseItem)
        guard !items.isEmpty,
              items.count == body.split(separator: ",", omittingEmptySubsequences: false).count else {
            return nil
        }
        return (excluding, items)
    }

    private static func parseItem(_ raw: Substring) -> Item? {
        let parts = raw.split(separator: ":", omittingEmptySubsequences: false).map(String.init)
        if parts.count == 1 {
            guard let index = parseInteger(parts[0]) else { return nil }
            return .index(index)
        }
        guard (2...3).contains(parts.count) else { return nil }
        let start = parts[0].isEmpty ? nil : parseInteger(parts[0])
        let end = parts[1].isEmpty ? nil : parseInteger(parts[1])
        guard (parts[0].isEmpty || start != nil),
              (parts[1].isEmpty || end != nil) else {
            return nil
        }
        let step = parts.count == 3
            ? (parts[2].isEmpty ? nil : parseInteger(parts[2]))
            : 1
        guard let resolvedStep = step else { return nil }
        // Android keeps an explicit zero step and normalizes it during range
        // expansion (stepX + len). Treating it as a parse error changes the
        // result of otherwise valid legacy selectors such as [0:3:0].
        return .range(start: start, end: end, step: resolvedStep)
    }

    private static func parseInteger(_ raw: String) -> Int? {
        guard raw.range(of: #"^-?\d+$"#, options: .regularExpression) != nil else {
            return nil
        }
        return Int(raw)
    }
}
