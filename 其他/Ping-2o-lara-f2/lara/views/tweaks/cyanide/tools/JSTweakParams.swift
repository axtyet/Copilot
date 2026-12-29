//
//  JSTweakParams.swift
//  lara
//
//  @param parser / compiler for QuickLoader and RepoTweaks scripts.
//  Logic ported from Cyanide's QuickLoader.m / RepoTweaks.m (AGPL-3.0).
//

import Foundation

nonisolated enum JSTweakParamType: String {
    case toggle = "switch"
    case text = "text"
    case color = "color"
    case slider = "slider"
    case number = "number"
}

nonisolated struct JSTweakParam: Identifiable, Hashable {
    let id = UUID()
    let type: JSTweakParamType
    let name: String
    let label: String
    let defaultValue: String
    let range: String

    var rangeMin: Double? {
        guard !range.isEmpty else { return nil }
        let parts = range.split(separator: "-")
        if parts.count == 2, let lo = Double(parts[0].trimmingCharacters(in: .whitespaces)) { return lo }
        if let dash = range.firstIndex(of: "-"), dash != range.startIndex {
            let lo = String(range[..<dash]).trimmingCharacters(in: .whitespaces)
            return Double(lo)
        }
        return nil
    }

    var rangeMax: Double? {
        guard !range.isEmpty else { return nil }
        let parts = range.split(separator: "-")
        if parts.count == 2, let hi = Double(parts[1].trimmingCharacters(in: .whitespaces)) { return hi }
        if let dash = range.firstIndex(of: "-") {
            let hi = String(range[range.index(after: dash)...]).trimmingCharacters(in: .whitespaces)
            return Double(hi)
        }
        return nil
    }
}

nonisolated enum JSTweakParams {
    static func validIdentifier(_ name: String) -> Bool {
        guard let first = name.unicodeScalars.first else { return false }
        let letters = CharacterSet.letters
        if !letters.contains(first) && first != "_" && first != "$" { return false }
        let allowed = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_$")
        return name.unicodeScalars.allSatisfy { allowed.contains($0) }
    }

    static func jsStringLiteral(_ value: String) -> String {
        if let data = try? JSONSerialization.data(withJSONObject: [value], options: []),
           let array = String(data: data, encoding: .utf8),
           array.hasPrefix("["), array.hasSuffix("]"), array.count >= 2 {
            let start = array.index(after: array.startIndex)
            let end = array.index(before: array.endIndex)
            return String(array[start..<end])
        }
        return "\"\""
    }

    static func jsNumberLiteral(_ value: String) -> String {
        let number = Double(value) ?? 0.0
        if !number.isFinite { return "0" }
        return String(format: "%.12g", number)
    }

    static func boolValue(_ value: String) -> Bool {
        let v = value.lowercased().trimmingCharacters(in: .whitespaces)
        return v == "true" || v == "1" || v == "yes" || v == "on"
    }

    static func parse(_ script: String) -> [JSTweakParam] {
        var out: [JSTweakParam] = []
        var seen = Set<String>()
        for rawLine in script.components(separatedBy: "\n") {
            guard rawLine.contains("@param:") else { continue }
            let parts = rawLine.components(separatedBy: "|")
            guard parts.count >= 4 else { continue }
            guard let typeRange = parts[0].range(of: "@param:") else { continue }
            let typeText = parts[0][typeRange.upperBound...].trimmingCharacters(in: .whitespaces)
            let name = parts[1].trimmingCharacters(in: .whitespaces)
            guard validIdentifier(name), !seen.contains(name) else { continue }
            guard let type = JSTweakParamType(rawValue: typeText.lowercased()) else { continue }
            let label = parts[2].trimmingCharacters(in: .whitespaces)
            let defaultValue = parts[3].trimmingCharacters(in: .whitespaces)
            let range = parts.count > 4 ? parts[4].trimmingCharacters(in: .whitespaces) : ""
            seen.insert(name)
            out.append(JSTweakParam(type: type, name: name, label: label.isEmpty ? name : label,
                                    defaultValue: defaultValue, range: range))
        }
        return out
    }

    static func defaultValues(for params: [JSTweakParam], existing: [String: String]) -> [String: String] {
        var values = existing
        for p in params where values[p.name] == nil {
            values[p.name] = p.defaultValue
        }
        return values
    }

    static func compile(script: String, values input: [String: String]) -> (code: String, values: [String: String]) {
        var values = input
        let params = parse(script)
        var final = "//Variables injected by lara\n"
        for p in params {
            var current = values[p.name] ?? p.defaultValue
            if current.isEmpty && p.type != .text && p.type != .color {
                current = p.defaultValue
            }
            values[p.name] = current
            switch p.type {
            case .toggle:
                final += "var \(p.name) = \(boolValue(current) ? "true" : "false");\n"
            case .text, .color:
                final += "var \(p.name) = \(jsStringLiteral(current));\n"
            case .slider, .number:
                final += "var \(p.name) = \(jsNumberLiteral(current));\n"
            }
        }
        final += "// --------------------------------------\n\n"
        final += script
        return (final, values)
    }
}
