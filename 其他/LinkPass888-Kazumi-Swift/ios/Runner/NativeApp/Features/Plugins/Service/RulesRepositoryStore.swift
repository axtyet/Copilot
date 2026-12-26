import Foundation
import os

struct RulesRepository: Identifiable, Equatable, Sendable, Codable {
    let id: String
    let url: String
    var name: String?
    var ruleCount: Int?

    var displayName: String {
        if let name, !name.isEmpty { return name }
        return URL(string: url)?.host ?? url
    }
}

@Observable
@MainActor
final class RulesRepositoryStore {
    static let builtInName = "KazumiRules"
    static let builtInURL = "https://raw.githubusercontent.com/Predidit/KazumiRules/main/index.json"

    private static let storageKey = "customRulesRepositories"
    private static let activeURLKey = "activeCustomRulesRepositoryURL"
    private static let builtInSentinel = "__builtin__"

    private(set) var custom: [RulesRepository]
    private(set) var activeCustomURL: String?

    init() {
        let loaded = Self.load()
        custom = loaded
        if let stored = UserDefaults.standard.string(forKey: Self.activeURLKey) {
            if stored == Self.builtInSentinel {
                activeCustomURL = nil
            } else if loaded.contains(where: { $0.url == stored }) {
                activeCustomURL = stored
            } else {
                activeCustomURL = loaded.first?.url
            }
        } else {
            activeCustomURL = loaded.first?.url
        }
    }

    func activate() {
        syncActive()
    }

    var active: RulesRepository? {
        guard let activeCustomURL else { return nil }
        return custom.first { $0.url == activeCustomURL }
    }

    func selectBuiltIn() {
        activeCustomURL = nil
        persist()
    }

    func select(_ repository: RulesRepository) {
        guard custom.contains(where: { $0.url == repository.url }) else { return }
        activeCustomURL = repository.url
        persist()
    }

    func add(_ repository: RulesRepository) {
        custom.removeAll { $0.url == repository.url }
        custom.insert(repository, at: 0)
        activeCustomURL = repository.url
        persist()
    }

    func remove(_ repository: RulesRepository) {
        custom.removeAll { $0.id == repository.id }
        if activeCustomURL == repository.url {
            activeCustomURL = custom.first?.url
        }
        persist()
    }

    func updatePreview(name: String?, ruleCount: Int?, for url: String) {
        guard let index = custom.firstIndex(where: { $0.url == url }) else { return }
        custom[index].name = name
        custom[index].ruleCount = ruleCount
        persist()
    }

    // MARK: 设置备份

    static func backupJSON() -> [JSONValue] {
        load().map { repository in
            var object: [String: JSONValue] = ["url": .string(repository.url)]
            if let name = repository.name, !name.isEmpty { object["name"] = .string(name) }
            if let ruleCount = repository.ruleCount { object["ruleCount"] = .int(ruleCount) }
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
            add(RulesRepository(id: url, url: url, name: name, ruleCount: ruleCount))
            added += 1
        }
        return added
    }

    // MARK: 落盘

    private func persist() {
        syncActive()
        UserDefaults.standard.set(activeCustomURL ?? Self.builtInSentinel, forKey: Self.activeURLKey)
        guard let data = try? JSONEncoder().encode(custom) else { return }
        UserDefaults.standard.set(data, forKey: Self.storageKey)
    }

    private func syncActive() {
        KazumiEndpoints.setCustomPluginShop(active?.url)
    }

    private static func load() -> [RulesRepository] {
        guard let data = UserDefaults.standard.data(forKey: storageKey),
              let list = try? JSONDecoder().decode([RulesRepository].self, from: data) else {
            if let legacy = KazumiEndpoints.customPluginShop {
                return [RulesRepository(id: legacy, url: legacy)]
            }
            return []
        }
        return list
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
            return Result(name: parsed.host ?? url, ruleCount: catalog.items.count)
        } catch {
            throw Failure.notARepository
        }
    }
}
