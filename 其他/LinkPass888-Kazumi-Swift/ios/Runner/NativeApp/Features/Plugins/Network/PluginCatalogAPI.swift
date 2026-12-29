import Foundation

struct PluginCatalogAPI: Sendable {
    let client: RulesRepoClient

    init(client: RulesRepoClient = .shared) {
        self.client = client
    }

    func getPluginList(from source: PluginCatalogSource) async throws -> [PluginHTTPItem] {
        let raw = try await client.getText(source.indexURL)
        let result = try PluginCatalogParser.parse(raw)
        if result.skippedItems > 0 {
            KazumiLog.plugin.warning("Plugin: skipped \(result.skippedItems) invalid rule catalog item(s)")
        }
        return result.items.map { item in
            var copy = item
            copy.sourceName = source.name
            copy.sourceURL = source.url
            return copy
        }
    }

    func getPlugin(name: String, from source: PluginCatalogSource) async throws -> Plugin {
        let raw = try await client.getText(source.shopBaseURL + name + ".json")
        let decoded = try JSONValue.decode(raw)
        guard decoded.objectValue != nil else {
            throw CatalogError.invalidItem
        }
        return Plugin(json: decoded)
    }
}
