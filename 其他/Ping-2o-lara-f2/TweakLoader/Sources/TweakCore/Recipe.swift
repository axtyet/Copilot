// Declarative lara recipes. No script runtime.
import Foundation

public struct LoaderError: LocalizedError {
    public let errorDescription: String?
    public init(_ message: String) { errorDescription = message }
}

/// Each setting is also the key used in a Cyanide @param declaration.
public enum Setting: String, CaseIterable, Codable, Sendable {
    case accent, compact, dark, radius, scale, hideLabels, grayscale, columns, bounce
    case flakes, speed, snowColor, lift, rotation, reverse, gravity, tilt

    public enum Control: Equatable, Sendable {
        case toggle, color, slider(ClosedRange<Double>, Double)
    }

    public var control: Control {
        switch self {
        case .accent, .snowColor: return .color
        case .flakes: return .slider(10...200, 5)
        case .speed: return .slider(0.25...3, 0.25)
        case .lift: return .slider(5...24, 1)
        case .rotation: return .slider(30...180, 5)
        case .gravity: return .slider(4...24, 1)
        case .tilt: return .slider(-15...15, 1)
        case .radius: return .slider(0...30, 0.5)
        case .scale: return .slider(0.3...1.5, 0.05)
        case .columns: return .slider(2...6, 1)
        default: return .toggle
        }
    }

    public func valuesEqual(_ lhs: String, _ rhs: String) -> Bool {
        switch control {
        case .slider: return Double(lhs) == Double(rhs)
        case .color: return lhs.lowercased() == rhs.lowercased()
        case .toggle: return lhs == rhs
        }
    }

    public func validate(_ input: String) throws {
        guard input.utf8.count <= 32 else { throw LoaderError("Value too long.") }
        switch control {
        case .toggle:
            if ["true", "false"].contains(input) { return }
        case .color:
            if input.range(of: "^#[A-Fa-f0-9]{6}$", options: .regularExpression) != nil,
               input.utf8.count == 7 { return }
        case .slider(let range, _):
            if let n = Double(input), range.contains(n), self != .columns || n.rounded() == n { return }
        }
        throw LoaderError("Invalid value for \(rawValue).")
    }
}

public struct Parameter: Identifiable, Equatable, Sendable {
    public let id: Setting
    public let label: String
    public let initial: String

    public init(_ line: String) throws {
        let fields = line.components(separatedBy: "|")
        guard fields.count == 4, !line.contains(where: \.isNewline),
              let key = Setting(rawValue: fields[1]), fields[0] == "@param:" + key.control.type,
              !fields[2].trimmingCharacters(in: .whitespaces).isEmpty,
              fields[2].count <= 48, fields[3].utf8.count <= 32 else {
            throw LoaderError("Invalid control declaration: \(line.prefix(72))")
        }
        try key.validate(fields[3])
        id = key
        label = fields[2]
        initial = fields[3]
    }
}

public struct Recipe: Identifiable, Encodable, Equatable, Sendable {
    public let version: Int
    public let id: String
    public let name: String
    public let author: String
    public let summary: String
    public let params: [String]
    public let controls: [Parameter]

    private enum CodingKeys: String, CodingKey { case version, id, name, author, summary, params }
    private struct Document: Codable {
        let version: Int
        let id, name, author, summary: String
        let params: [String]
    }

    public init(id: String, name: String, author: String, summary: String, params: [String]) throws {
        try self.init(document: Document(version: 1, id: id, name: name, author: author, summary: summary, params: params))
        _ = try encoded()
    }

    public static func catalog(_ data: Data) throws -> [Self] {
        let documents = try JSONDecoder().decode([Document].self, from: data)
        return try documents.map { try Self(document: $0) }
    }

    public init(data: Data) throws {
        guard data.count <= 32768 else { throw LoaderError("Tweak files are limited to 32 KB.") }
        try self.init(document: JSONDecoder().decode(Document.self, from: data))
    }

    private init(document doc: Document) throws {
        guard doc.version == 1 else { throw LoaderError("Only recipe version 1 is supported.") }
        guard doc.id.utf8.count <= 96, !doc.id.contains(where: \.isNewline),
              doc.id.range(of: "^[a-z0-9]+([.-][a-z0-9]+)+$", options: .regularExpression) != nil,
              [doc.name, doc.author, doc.summary].allSatisfy({
                  !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !$0.contains(where: \.isNewline)
              }), doc.name.count <= 48, doc.author.count <= 48, doc.summary.count <= 160,
              (1...9).contains(doc.params.count) else {
            throw LoaderError("Check the tweak ID, name, author, summary and control count.")
        }
        let parsed = try doc.params.map(Parameter.init)
        guard Set(parsed.map(\.id)).count == parsed.count else { throw LoaderError("Duplicate setting.") }
        version = doc.version
        id = doc.id
        name = doc.name
        author = doc.author
        summary = doc.summary
        params = doc.params
        controls = parsed
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(self)
        guard data.count <= 32768 else { throw LoaderError("Formatted recipe exceeds 32 KB.") }
        return data
    }
}

public struct Entry: Identifiable, Equatable, Sendable {
    public let recipe: Recipe
    public var id: String { recipe.id }
    public let bundled: Bool
    public fileprivate(set) var enabled: Bool
    fileprivate var values: [String: String] = [:]

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.recipe == rhs.recipe && lhs.bundled == rhs.bundled && lhs.enabled == rhs.enabled &&
            lhs.recipe.controls.allSatisfy { $0.id.valuesEqual(lhs.value($0), rhs.value($0)) }
    }

    public func configuredRecipe() throws -> Recipe {
        try Recipe(id: id, name: recipe.name, author: recipe.author, summary: recipe.summary,
                   params: recipe.controls.map { $0.id.declaration(label: $0.label, value: value($0)) })
    }

    public func value(_ parameter: Parameter) -> String {
        values[parameter.id.rawValue] ?? parameter.initial
    }
}

public struct Library: Equatable, Sendable {
    public private(set) var entries: [Entry] = []
    public init() {}

    private struct Record: Codable {
        let id: String
        let source: Data?
        let enabled: Bool
        let values: [String: String]
    }

    public init(bundled: [Recipe], saved: Data? = nil) throws {
        let records = try saved.map { try JSONDecoder().decode([Record].self, from: $0) } ?? []
        var byID = [String: Record]()
        var imported = [Recipe]()
        for record in records {
            guard byID.updateValue(record, forKey: record.id) == nil else { throw LoaderError("Duplicate saved ID.") }
            if let data = record.source {
                let recipe = try Recipe(data: data)
                guard record.id == recipe.id else { throw LoaderError("Mismatched saved ID.") }
                imported.append(recipe)
            }
        }
        let all = bundled + imported
        guard all.count <= 100 else { throw LoaderError("The library holds up to 100 tweaks.") }
        guard Set(all.map(\.id)).count == all.count else { throw LoaderError("Duplicate tweak ID.") }
        for recipe in all {
            let record = byID[recipe.id]
            let builtIn = entries.count < bundled.count
            entries.append(Entry(recipe: recipe, bundled: builtIn, enabled: record?.enabled ?? false))
            for (key, value) in record?.values ?? [:] {
                guard let setting = Setting(rawValue: key) else { throw LoaderError("Unknown saved setting.") }
                try set(recipe.id, setting, value)
            }
        }
    }

    public func saved() throws -> Data {
        try JSONEncoder().encode(entries.map {
            Record(id: $0.id, source: $0.bundled ? nil : try $0.recipe.encoded(), enabled: $0.enabled, values: $0.values)
        })
    }

    public mutating func install(_ recipe: Recipe) throws {
        guard !entries.contains(where: { $0.id == recipe.id }) else {
            throw LoaderError("That ID is installed. Remove the existing copy or change the ID.")
        }
        guard entries.count < 100 else { throw LoaderError("The library holds up to 100 tweaks.") }
        entries.append(Entry(recipe: recipe, bundled: false, enabled: false))
    }

    public mutating func remove(_ id: String) {
        entries.removeAll { $0.id == id && !$0.bundled }
    }

    public mutating func enable(_ id: String, _ on: Bool) {
        if let index = entries.firstIndex(where: { $0.id == id }) { entries[index].enabled = on }
    }

    public mutating func reset(_ id: String) {
        if let index = entries.firstIndex(where: { $0.id == id }) { entries[index].values = [:] }
    }

    public mutating func set(_ id: String, _ key: Setting, _ input: String) throws {
        guard let index = entries.firstIndex(where: { $0.id == id }),
              entries[index].recipe.controls.contains(where: { $0.id == key }) else {
            throw LoaderError("Undeclared setting.")
        }
        try key.validate(input)
        entries[index].values[key.rawValue] = input
    }

    /// Later enabled entries override only the settings they declare.
    public var output: [Setting: String] {
        var result = [Setting: String]()
        for entry in entries where entry.enabled {
            for p in entry.recipe.controls { result[p.id] = entry.value(p) }
        }
        return result
    }
}

public extension Setting.Control {
    var type: String {
        switch self {
        case .toggle: "switch"
        case .color: "color"
        case .slider: "slider"
        }
    }
}

public extension Setting {
    func declaration(label: String, value: String) -> String {
        "@param:\(control.type)|\(rawValue)|\(label)|\(value)"
    }
}

func resource(_ name: String, _ ext: String) throws -> Data {
    #if SWIFT_PACKAGE
    let bundle = Bundle.module
    #else
    let bundle = Bundle.main
    #endif
    guard let url = bundle.url(forResource: name, withExtension: ext) else {
        throw LoaderError("Missing \(name).\(ext) in TweakCore.")
    }
    return try Data(contentsOf: url)
}

public extension Recipe {
    static func bundled() throws -> [Recipe] {
        try catalog(resource("Catalog", "json")) + [Recipe(data: resource("Ink", "json"))]
    }
}
