import Foundation

enum SettingsBackup {
    static let version = 1
    static let appIdentifier = "Kazumi"

    static let credentialKeys: Set<String> = [
        "bangumiAccessToken",
        "webDavUsername",
        "webDavPasswd",
        "webDavURL",
        "proxyUrl",
        "proxyTestUrl",
        "danmakuAPIURL",
        "danmakuAPIRequestHeaders",
    ]

    struct Payload {
        var settings: [String: JSONValue]
        var rules: [JSONValue]
        var ruleSources: [JSONValue]
        var exportedAt: Date?
        var count: Int { settings.count }
        var ruleCount: Int { rules.count }
        var ruleSourceCount: Int { ruleSources.count }
    }

    enum BackupError: LocalizedError {
        case invalidJSON
        case notKazumiBackup
        case unknownVersion
        case futureVersion
        case emptySettings

        var errorDescription: String? {
            switch self {
            case .invalidJSON: String(localized: "备份内容不完整，可能复制或导出时被截断了")
            case .notKazumiBackup: String(localized: "这不是 Kazumi 的设置备份")
            case .unknownVersion: String(localized: "备份版本无法识别")
            case .futureVersion: String(localized: "备份来自更新版本的 Kazumi，请先升级应用")
            case .emptySettings: String(localized: "备份里没有设置内容")
            }
        }
    }

    static func decode(_ text: String) throws -> Payload {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8) else {
            throw BackupError.invalidJSON
        }
        let json: JSONValue
        do {
            json = try JSONValue.decode(data)
        } catch {
            throw BackupError.invalidJSON
        }
        guard json["app"].stringValue == appIdentifier else {
            throw BackupError.notKazumiBackup
        }
        guard let fileVersion = json["version"].intValue, fileVersion >= 1 else {
            throw BackupError.unknownVersion
        }
        if fileVersion > version {
            throw BackupError.futureVersion
        }
        guard let rawSettings = json["settings"].objectValue else {
            throw BackupError.emptySettings
        }
        var settings: [String: JSONValue] = [:]
        for (key, value) in rawSettings where isSupportedValue(value) {
            settings[key] = value
        }
        let rules = (json["rules"].arrayValue ?? []).filter { entry in
            guard let name = entry.objectValue?["name"]?.stringValue else { return false }
            return !name.isEmpty
        }
        let sources = (json["ruleSources"].arrayValue ?? []).filter { entry in
            guard let url = entry.objectValue?["url"]?.stringValue else { return false }
            return URL(string: url)?.scheme?.lowercased() == "https"
        }
        return Payload(
            settings: settings,
            rules: rules,
            ruleSources: sources,
            exportedAt: parseDate(json["exportedAt"].stringValue ?? "")
        )
    }

    static func encode(
        _ settings: [String: JSONValue],
        rules: [JSONValue] = [],
        ruleSources: [JSONValue] = [],
        exportedAt: Date = Date()
    ) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime]
        var object: [String: JSONValue] = [
            "app": .string(appIdentifier),
            "version": .int(version),
            "exportedAt": .string(formatter.string(from: exportedAt)),
            "settings": .object(settings),
        ]
        if !rules.isEmpty { object["rules"] = .array(rules) }
        if !ruleSources.isEmpty { object["ruleSources"] = .array(ruleSources) }
        return JSONValue.object(object).serialized(pretty: false)
    }

    private static func isSupportedValue(_ value: JSONValue) -> Bool {
        switch value {
        case .bool, .int, .double, .string:
            return true
        case .array(let items):
            return items.allSatisfy { item in
                if case .string = item { return true }
                return false
            }
        case .null, .object:
            return false
        }
    }

    private static func parseDate(_ text: String) -> Date? {
        guard !text.isEmpty else { return nil }
        let withFraction = ISO8601DateFormatter()
        withFraction.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = withFraction.date(from: text) { return date }
        let plain = ISO8601DateFormatter()
        plain.formatOptions = [.withInternetDateTime]
        return plain.date(from: text)
    }
}
