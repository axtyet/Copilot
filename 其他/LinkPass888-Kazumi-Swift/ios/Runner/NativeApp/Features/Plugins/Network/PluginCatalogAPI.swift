import Foundation

struct PluginCatalogAPI: Sendable {
    let client: RulesRepoClient

    init(client: RulesRepoClient = .shared) {
        self.client = client
    }

    func getPluginList() async throws -> [PluginHTTPItem] {
        let raw = try await client.getText(KazumiEndpoints.pluginShopIndex)
        let result = try PluginCatalogParser.parse(raw)
        if result.skippedItems > 0 {
            KazumiLog.plugin.warning("Plugin: skipped \(result.skippedItems) invalid rule catalog item(s)")
        }
        return result.items
    }

    func getPlugin(name: String) async throws -> Plugin {
        let raw = try await client.getText(KazumiEndpoints.pluginShop + name + ".json")
        let decoded = try JSONValue.decode(raw)
        guard decoded.objectValue != nil else {
            throw CatalogError.invalidItem
        }
        return Plugin(json: decoded)
    }
}
