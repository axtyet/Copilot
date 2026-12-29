import Foundation

struct PluginHTTPItem: Hashable, Sendable, Identifiable {
    var name: String
    var version: String
    var useNativePlayer: Bool
    var author: String
    var lastUpdate: Int
    var antiCrawlerEnabled: Bool
    var sourceName: String
    var sourceURL: String

    var id: String { pluginNameKey(name) }

    init(
        name: String,
        version: String,
        useNativePlayer: Bool,
        author: String,
        lastUpdate: Int,
        antiCrawlerEnabled: Bool = false,
        sourceName: String = "",
        sourceURL: String = ""
    ) {
        self.name = name
        self.version = version
        self.useNativePlayer = useNativePlayer
        self.author = author
        self.lastUpdate = lastUpdate
        self.antiCrawlerEnabled = antiCrawlerEnabled
        self.sourceName = sourceName
        self.sourceURL = sourceURL
    }

    init(json: [String: JSONValue]) throws {
        guard let name = json["name"]?.stringValue,
              let version = json["version"]?.stringValue,
              let useNativePlayer = json["useNativePlayer"]?.boolValue,
              let author = json["author"]?.stringValue else {
            throw CatalogError.invalidItem
        }
        let antiCrawlerEnabled: Bool
        if let config = json["antiCrawlerConfig"]?.objectValue {
            antiCrawlerEnabled = config["enabled"]?.boolValue ?? false
        } else {
            antiCrawlerEnabled = json["antiCrawlerEnabled"]?.boolValue ?? false
        }
        self.init(
            name: name,
            version: version,
            useNativePlayer: useNativePlayer,
            author: author,
            lastUpdate: json["lastUpdate"]?.intValue ?? 0,
            antiCrawlerEnabled: antiCrawlerEnabled
        )
    }
}

extension PluginHTTPItem {
    var updatedDateText: String? {
        guard let updateDate else { return nil }
        let isThisYear = Calendar.current.component(.year, from: updateDate)
            == Calendar.current.component(.year, from: Date())
        return SystemDateText.date(updateDate, includeYear: !isThisYear)
    }

    private var updateDate: Date? {
        guard lastUpdate > 0 else { return nil }
        var seconds = lastUpdate
        if seconds > 100_000_000_000 { seconds /= 1000 }
        return Date(timeIntervalSince1970: TimeInterval(seconds))
    }
}

struct PluginCatalogParseResult: Sendable {
    var items: [PluginHTTPItem]
    var skippedItems: Int
}

enum CatalogError: Error, LocalizedError, Sendable {
    case rootMustBeArray
    case invalidItem
    case noValidItems

    var errorDescription: String? {
        switch self {
        case .rootMustBeArray: "Rule catalog root must be a JSON array"
        case .invalidItem: "Invalid rule catalog item"
        case .noValidItems: "Rule catalog contains no valid items"
        }
    }
}

enum PluginCatalogParser {
    static func parse(_ raw: String) throws -> PluginCatalogParseResult {
        let root = try JSONValue.decode(raw)
        guard let list = root.arrayValue else { throw CatalogError.rootMustBeArray }
        var items: [PluginHTTPItem] = []
        var skipped = 0
        for value in list {
            guard let object = value.objectValue else {
                skipped += 1
                continue
            }
            do {
                items.append(try PluginHTTPItem(json: object))
            } catch {
                skipped += 1
            }
        }
        if !list.isEmpty && items.isEmpty {
            throw CatalogError.noValidItems
        }
        return PluginCatalogParseResult(items: items, skippedItems: skipped)
    }
}
