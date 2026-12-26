import Foundation

enum PluginExportFormat: Sendable {
    case jsonArray
    case ruleLink

    var fileExtension: String {
        switch self {
        case .jsonArray: "json"
        case .ruleLink: "txt"
        }
    }
}

enum PluginImportExport {
    static func ruleLink(for plugin: Plugin) -> String {
        KazumiRuleLink.encode(json: plugin.toJSON().serialized(pretty: false))
    }

    static func json(for plugins: [Plugin], pretty: Bool = true) -> String {
        JSONValue.array(plugins.map { $0.toJSON() }).serialized(pretty: pretty)
    }

    static func importResult(for input: String, existing: [Plugin]) -> PluginImportSummary {
        let parsed = PluginImportParser.parse(input)
        let installed = Dictionary(
            existing.map { (pluginNameKey($0.name), $0) },
            uniquingKeysWith: { _, latest in latest }
        )
        let replaced = parsed.plugins.compactMap { installed[pluginNameKey($0.name)]?.name }
        return PluginImportSummary(
            plugins: parsed.plugins,
            failures: parsed.failures,
            duplicateCount: parsed.duplicateCount,
            replacedNames: replaced
        )
    }
}

struct PluginImportSummary: Sendable {
    var plugins: [Plugin]
    var failures: [String]
    var duplicateCount: Int
    var replacedNames: [String]

    var isEmpty: Bool { plugins.isEmpty }
}
