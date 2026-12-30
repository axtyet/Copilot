import Foundation

// Changing rules, as the desktop's editor does (web/src/components/
// RuleEditor.tsx): simple rules in a form, the rest (AND, OR, NOT,
// sub-rules) as text. The words and views are in Views/RuleEditorView.swift.

/// What the form edits: "DOMAIN-SUFFIX,example.com,Proxy", or "MATCH,Proxy"
/// for the final rule.
struct RuleForm: Equatable {
    var type = "DOMAIN-SUFFIX"
    var value = ""
    var policy = ""
    var noResolve = false

    var isFinal: Bool { type == "MATCH" }

    var line: String {
        var parts = [type]
        let v = value.trimmingCharacters(in: .whitespacesAndNewlines)
        if !v.isEmpty { parts.append(v) }
        parts.append(policy)
        if noResolve { parts.append("no-resolve") }
        return parts.joined(separator: ",")
    }

    var complete: Bool {
        !policy.isEmpty && (isFinal || !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
}

enum RuleEdit {
    /// The form for a rule, or nil for one it would not write back as it is
    /// (edited as text).
    static func form(_ r: RuleInfo) -> RuleForm? {
        guard r.error?.isEmpty != false, r.conditions == nil else { return nil }
        let form = RuleForm(type: r.type, value: r.value ?? "", policy: r.policy, noResolve: r.noResolve ?? false)
        let plain = { (s: String) in s.replacingOccurrences(of: " ", with: "").lowercased() }
        return plain(form.line) == plain(r.line) ? form : nil
    }

    /// What a phone's rules are usually about, most used first. Any other
    /// type can be written as text.
    private static let common = [
        "DOMAIN-SUFFIX", "DOMAIN", "DOMAIN-KEYWORD", "IP-CIDR", "GEOSITE", "GEOIP", "RULE-SET", "DST-PORT", "IP-ASN", "NETWORK", "PROTOCOL",
    ]

    /// The types the form offers, and the edited rule's own when it is
    /// another. Rule lists only when there are some.
    static func types(_ all: RuleTypes, current: String?) -> [RuleTypeInfo] {
        var names = common.filter { $0 != "RULE-SET" || !all.ruleSets.isEmpty }
        if let current, !names.contains(current) { names.append(current) }
        return names.compactMap { n in all.types.first { $0.type == n } }
    }

    /// Where a rule may move: device rules among themselves at the top, the
    /// others below them, the final rule nowhere.
    static func range(_ rules: [RuleInfo], _ index: Int) -> ClosedRange<Int> {
        guard rules.indices.contains(index), rules[index].type != "MATCH" else { return index...index }
        let devices = rules.prefix { $0.source == "device" }.count
        let last = rules.filter { $0.type != "MATCH" }.count - 1
        return index < devices ? 0...(devices - 1) : devices...max(devices, last)
    }

    /// Where a dragged rule goes. rows are the list's rows: a rule's index,
    /// or nil for one an override adds, which counts for nothing; drop is
    /// the row it was dropped before, as onMove says it. nil: it stays.
    static func target(rows: [Int?], from row: Int, drop: Int, in rules: [RuleInfo]) -> Int? {
        guard rows.indices.contains(row), let from = rows[row] else { return nil }
        let above = rows.enumerated().filter { $0.offset < drop && $0.offset != row && $0.element != nil }.count
        let allowed = range(rules, from)
        let to = min(max(above, allowed.lowerBound), allowed.upperBound)
        return to == from ? nil : to
    }
}
