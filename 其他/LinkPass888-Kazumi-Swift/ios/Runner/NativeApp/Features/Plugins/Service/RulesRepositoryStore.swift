import Foundation
import os

struct RulesRepository: Identifiable, Equatable, Sendable, Codable {
    let id: String
    let url: String
    var name: String?
    var ruleCount: Int?
    var isEnabled: Bool
    var isNameCustom: Bool

    init(
        id: String,
        url: String,
        name: String? = nil,
        ruleCount: Int? = nil,
        isEnabled: Bool = true,
        isNameCustom: Bool = false
    ) {
        self.id = id
        self.url = url
        self.name = name
        self.ruleCount = ruleCount
        self.isEnabled = isEnabled
        self.isNameCustom = isNameCustom
    }

    private enum CodingKeys: String, CodingKey {
        case id
        case url
        case name
        case ruleCount
        case isEnabled
        case isNameCustom
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(String.self, forKey: .id)
        url = try container.decode(String.self, forKey: .url)
        name = try container.decodeIfPresent(String.self, forKey: .name)
        ruleCount = try container.decodeIfPresent(Int.self, forKey: .ruleCount)
        isEnabled = try container.decodeIfPresent(Bool.self, forKey: .isEnabled) ?? true
        isNameCustom = try container.decodeIfPresent(Bool.self, forKey: .isNameCustom) ?? false
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(url, forKey: .url)
        try container.encodeIfPresent(name, forKey: .name)
        try container.encodeIfPresent(ruleCount, forKey: .ruleCount)
        try container.encode(isEnabled, forKey: .isEnabled)
        try container.encode(isNameCustom, forKey: .isNameCustom)
    }

    var displayName: String {
        if let name, !name.isEmpty { return name }
        return RulesRepositoryNaming.githubSlug(from: url) ?? URL(string: url)?.host ?? url
    }
}

enum RulesRepositoryNaming {
    static let builtInName = "KazumiRules"
    static let builtInURL = "https://raw.githubusercontent.com/Predidit/KazumiRules/main/index.json"
    private static let numberPrefix = "自定义仓库"

    static func githubSlug(from urlString: String) -> String? {
        guard let components = URLComponents(string: urlString),
              let host = components.host?.lowercased() else { return nil }
        let segments = components.path.split(separator: "/").map(String.init)
        switch host {
        case "github.com", "www.github.com":
            guard segments.count >= 2 else { return nil }
            return "\(segments[0])/\(segments[1])"
        case "raw.githubusercontent.com":
            guard segments.count >= 2 else { return nil }
            return "\(segments[0])/\(segments[1])"
        default:
            return nil
        }
    }

    static func defaultName(for urlString: String, existingNames: Set<String>) -> String {
        if let slug = githubSlug(from: urlString) {
            return slug
        }
        var index = 1
        while existingNames.contains("\(numberPrefix)\(index)") {
            index += 1
        }
        return "\(numberPrefix)\(index)"
    }
}

@Observable
@MainActor
final class RulesRepositoryStore {
    static let builtInName = RulesRepositoryNaming.builtInName
    static let builtInURL = RulesRepositoryNaming.builtInURL

    private static let storageKey = "customRulesRepositories"
    private static let legacyActiveURLKey = "activeCustomRulesRepositoryURL"
    private static let builtInEnabledKey = "builtInRulesRepositoryEnabled"
    private static let enabledURLsKey = "enabledRulesRepositoryURLs"
    private static let builtInSentinel = "__builtin__"

    private(set) var custom: [RulesRepository]
    private(set) var builtInEnabled: Bool

    init() {
        let loaded = Self.load()
        let defaults = UserDefaults.standard
        var repos = loaded
        let resolvedBuiltIn: Bool
        if let data = defaults.data(forKey: Self.enabledURLsKey),
           let enabledURLs = try? JSONDecoder().decode([String].self, from: data) {
            if defaults.object(forKey: Self.builtInEnabledKey) == nil {
                resolvedBuiltIn = true
            } else {
                resolvedBuiltIn = defaults.bool(forKey: Self.builtInEnabledKey)
            }
            for index in repos.indices {
                repos[index].isEnabled = enabledURLs.contains(repos[index].url)
            }
        } else {
            let legacyActive = defaults.string(forKey: Self.legacyActiveURLKey)
            if legacyActive == Self.builtInSentinel {
                resolvedBuiltIn = true
                for index in repos.indices { repos[index].isEnabled = false }
            } else if let legacyActive, repos.contains(where: { $0.url == legacyActive }) {
                resolvedBuiltIn = false
                for index in repos.indices { repos[index].isEnabled = repos[index].url == legacyActive }
            } else if legacyActive == nil, let first = repos.first {
                resolvedBuiltIn = false
                for index in repos.indices { repos[index].isEnabled = repos[index].url == first.url }
            } else {
                resolvedBuiltIn = true
                for index in repos.indices { repos[index].isEnabled = false }
            }
        }
        builtInEnabled = resolvedBuiltIn
        custom = Self.normalizedNames(repos)
        persist()
    }

    func activate() {
        syncSources()
    }

    // MARK: 启用状态

    func isEnabled(_ repository: RulesRepository) -> Bool {
        custom.first { $0.url == repository.url }?.isEnabled ?? false
    }

    func setBuiltInEnabled(_ enabled: Bool) {
        builtInEnabled = enabled
        persist()
    }

    func toggleBuiltIn() {
        builtInEnabled.toggle()
        persist()
    }

    func setEnabled(_ enabled: Bool, for repository: RulesRepository) {
        guard let index = custom.firstIndex(where: { $0.url == repository.url }) else { return }
        custom[index].isEnabled = enabled
        persist()
    }

    func toggle(_ repository: RulesRepository) {
        guard let index = custom.firstIndex(where: { $0.url == repository.url }) else { return }
        custom[index].isEnabled.toggle()
        persist()
    }

    // MARK: 增删改

    func add(_ repository: RulesRepository) {
        var repo = repository
        repo.isEnabled = true
        let trimmedName = repo.name?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmedName.isEmpty {
            repo.isNameCustom = false
            repo.name = defaultName(for: repo.url, excludingURL: repo.url)
        } else {
            repo.name = trimmedName
            repo.isNameCustom = true
        }
        custom.removeAll { $0.url == repo.url }
        custom.insert(repo, at: 0)
        persist()
    }

    func remove(_ repository: RulesRepository) {
        custom.removeAll { $0.id == repository.id }
        persist()
    }

    func rename(_ repository: RulesRepository, to newName: String) {
        guard let index = custom.firstIndex(where: { $0.url == repository.url }) else { return }
        let trimmed = newName.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty {
            custom[index].isNameCustom = false
            custom[index].name = defaultName(for: custom[index].url, excludingURL: custom[index].url)
        } else {
            custom[index].isNameCustom = true
            custom[index].name = trimmed
        }
        persist()
    }

    func defaultName(for urlString: String, excludingURL: String? = nil) -> String {
        if let slug = RulesRepositoryNaming.githubSlug(from: urlString) {
            return slug
        }
        var used = Set(custom.filter { $0.url != excludingURL }.compactMap { $0.name })
        used.insert(Self.builtInName)
        return RulesRepositoryNaming.defaultName(for: urlString, existingNames: used)
    }

    // MARK: 设置备份

    static func backupJSON() -> [JSONValue] {
        let store = RulesRepositoryStore()
        return store.custom.map { repository in
            var object: [String: JSONValue] = ["url": .string(repository.url)]
            if let name = repository.name, !name.isEmpty { object["name"] = .string(name) }
            if let ruleCount = repository.ruleCount { object["ruleCount"] = .int(ruleCount) }
            object["enabled"] = .bool(repository.isEnabled)
            object["isNameCustom"] = .bool(repository.isNameCustom)
            return .object(object)
        }
    }

    @discardableResult
    func restoreBackup(_ entries: [JSONValue]) -> Int {
        var added = 0
        for entry in entries.reversed() {
            guard let object = entry.objectValue,
                  let url = object["url"]?.stringValue,
                  !custom.contains(where: { $0.url == url }) else { continue }
            let name = object["name"]?.stringValue.flatMap { $0.isEmpty ? nil : $0 }
            let ruleCount = object["ruleCount"]?.intValue
            let enabled = object["enabled"]?.boolValue ?? true
            let isNameCustom = object["isNameCustom"]?.boolValue ?? false
            custom.insert(
                RulesRepository(
                    id: url,
                    url: url,
                    name: name,
                    ruleCount: ruleCount,
                    isEnabled: enabled,
                    isNameCustom: isNameCustom
                ),
                at: 0
            )
            added += 1
        }
        if added > 0 {
            custom = Self.normalizedNames(custom)
            persist()
        }
        return added
    }

    // MARK: 落盘

    private func persist() {
        let defaults = UserDefaults.standard
        defaults.set(builtInEnabled, forKey: Self.builtInEnabledKey)
        let enabledURLs = custom.filter { $0.isEnabled }.map(\.url)
        if let data = try? JSONEncoder().encode(enabledURLs) {
            defaults.set(data, forKey: Self.enabledURLsKey)
        }
        if let data = try? JSONEncoder().encode(custom) {
            defaults.set(data, forKey: Self.storageKey)
        }
        defaults.removeObject(forKey: Self.legacyActiveURLKey)
        syncSources()
        KazumiEndpoints.setCustomPluginShop(nil)
    }

    private func syncSources() {
        var sources: [PluginCatalogSource] = []
        for repository in custom where repository.isEnabled {
            sources.append(
                PluginCatalogSource(
                    url: repository.url,
                    name: repository.displayName,
                    isBuiltIn: false
                )
            )
        }
        if builtInEnabled {
            sources.append(
                PluginCatalogSource(
                    url: Self.builtInURL,
                    name: Self.builtInName,
                    isBuiltIn: true
                )
            )
        }
        KazumiEndpoints.setPluginShopSources(sources)
    }

    private static func load() -> [RulesRepository] {
        if let data = UserDefaults.standard.data(forKey: storageKey),
           let list = try? JSONDecoder().decode([RulesRepository].self, from: data) {
            return list
        }
        if let legacy = KazumiEndpoints.customPluginShop {
            return [RulesRepository(id: legacy, url: legacy)]
        }
        return []
    }

    private static func normalizedNames(_ repositories: [RulesRepository]) -> [RulesRepository] {
        var result = repositories
        var used = Set<String>([builtInName])
        for repository in result where repository.isNameCustom {
            if let name = repository.name, !name.isEmpty {
                used.insert(name)
            }
        }
        for index in result.indices where !result[index].isNameCustom {
            if let slug = RulesRepositoryNaming.githubSlug(from: result[index].url) {
                result[index].name = slug
                used.insert(slug)
            }
        }
        for index in result.indices.reversed() where !result[index].isNameCustom {
            if RulesRepositoryNaming.githubSlug(from: result[index].url) != nil { continue }
            let name = RulesRepositoryNaming.defaultName(
                for: result[index].url,
                existingNames: used
            )
            result[index].name = name
            used.insert(name)
        }
        return result
    }
}

// MARK: - 预览

enum RulesRepositoryPreview {
    struct Result: Sendable {
        var name: String
        var ruleCount: Int
    }

    enum Failure: Error {
        case connection
        case notARepository
    }

    static func fetch(url: String) async throws -> Result {
        guard let parsed = URL(string: url), parsed.scheme?.lowercased() == "https" else {
            throw Failure.notARepository
        }
        var request = URLRequest(url: parsed)
        request.timeoutInterval = 12
        request.setValue(HTTPHeaders.randomUserAgent(), forHTTPHeaderField: "user-agent")

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await KazumiNetworkPolicy.requestSession.session.data(for: request)
        } catch {
            throw Failure.connection
        }
        guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
            throw Failure.connection
        }
        guard let text = String(data: data, encoding: .utf8) else {
            throw Failure.notARepository
        }

        do {
            let catalog = try PluginCatalogParser.parse(text)
            guard !catalog.items.isEmpty else { throw Failure.notARepository }
            let name = RulesRepositoryNaming.defaultName(for: url, existingNames: [])
            return Result(name: name, ruleCount: catalog.items.count)
        } catch {
            throw Failure.notARepository
        }
    }
}
