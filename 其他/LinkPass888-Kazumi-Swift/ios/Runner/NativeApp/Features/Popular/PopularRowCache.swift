import Foundation

@MainActor
final class PopularRowCache {
    static let shared = PopularRowCache()

    private struct Payload: Codable, Sendable {
        var savedAt: Date
        var items: [PopularPoster]
        var enrichedIDs: Set<Int>?
        var seasonIdentity: String?
    }

    private let directory: URL?
    private let decoder = JSONDecoder()
    private var memory: [String: Payload] = [:]

    init(directory: URL? = nil) {
        self.directory = directory
    }

    private var root: URL {
        directory ?? AppEnvironment.storageRoot.appending(path: "popular")
    }

    func items(for key: String) -> [PopularPoster]? {
        guard let payload = load(key), !payload.items.isEmpty else { return nil }
        return payload.items
    }

    func enrichedIDs(for key: String) -> Set<Int> {
        load(key)?.enrichedIDs ?? []
    }

    func savedAt(for key: String) -> Date? {
        load(key)?.savedAt
    }

    func store(
        _ items: [PopularPoster],
        for key: String,
        enrichedIDs: Set<Int> = [],
        seasonIdentity: String? = nil,
        savedAt: Date = Date()
    ) {
        guard !items.isEmpty else { return }
        let payload = Payload(
            savedAt: savedAt,
            items: items,
            enrichedIDs: enrichedIDs.isEmpty ? nil : enrichedIDs,
            seasonIdentity: seasonIdentity
        )
        memory[key] = payload
        writeToDisk(payload, for: key)
    }

    func seasonIdentity(for key: String) -> String? {
        load(key)?.seasonIdentity
    }

    func updateEnrichedItems(_ updatedItems: [PopularPoster], enrichedIDs: Set<Int>, for key: String) {
        guard var payload = load(key), !updatedItems.isEmpty else { return }
        let byID = Dictionary(updatedItems.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        payload.items = payload.items.map { byID[$0.id] ?? $0 }
        let merged = (payload.enrichedIDs ?? []).union(enrichedIDs)
        payload.enrichedIDs = merged.isEmpty ? nil : merged
        memory[key] = payload
        writeToDisk(payload, for: key)
    }

    private static let diskWrites = DispatchQueue(label: "Kazumi.PopularRowCache.write", qos: .utility)

    private func writeToDisk(_ payload: Payload, for key: String) {
        let targetDirectory = root
        let url = fileURL(key)
        Self.diskWrites.async {
            try? FileManager.default.createDirectory(at: targetDirectory, withIntermediateDirectories: true)
            guard let data = try? JSONEncoder().encode(payload) else { return }
            try? data.write(to: url, options: .atomic)
        }
    }

    func waitForPendingWrites() async {
        await withCheckedContinuation { continuation in
            Self.diskWrites.async {
                continuation.resume()
            }
        }
    }

    // MARK: - 内部

    private func load(_ key: String) -> Payload? {
        if let cached = memory[key] { return cached }
        guard let data = try? Data(contentsOf: fileURL(key)),
              let payload = try? decoder.decode(Payload.self, from: data)
        else { return nil }
        memory[key] = payload
        return payload
    }

    private func fileURL(_ key: String) -> URL {
        let safe = key.replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        return root.appending(path: "\(safe).json")
    }
}

extension PopularRowCache {
    static func key(_ name: String, source: String, extra: String? = nil) -> String {
        var key = "\(name)-\(source)"
        if let extra, !extra.isEmpty { key += "-\(extra)" }
        return key
    }

    static var currentSource: String {
        let routes = BangumiAcceleration.routes
        return "\(routes.timeline.rawValue)-\(routes.search.rawValue)"
    }

    static var fallbackSources: [String] {
        var sources = [currentSource]
        for timeline in BangumiServiceClass.timeline.routes {
            for search in BangumiServiceClass.search.routes {
                let source = "\(timeline.rawValue)-\(search.rawValue)"
                if !sources.contains(source) { sources.append(source) }
            }
        }
        sources.append(contentsOf: ["mirror", "direct"])
        return sources
    }

    static func currentSeasonTag(now: Date = Date()) -> String {
        let calendar = Calendar(identifier: .gregorian)
        let year = calendar.component(.year, from: now)
        let month = calendar.component(.month, from: now)
        let quarter = (month - 1) / 3 + 1
        return "\(year)-Q\(quarter)"
    }

    static func previousSeasonTag(now: Date = Date()) -> String {
        let calendar = Calendar(identifier: .gregorian)
        let previous = calendar.date(byAdding: .month, value: -3, to: now) ?? now
        return currentSeasonTag(now: previous)
    }

    static func seasonTag(forTimelineSeasonStart start: String) -> String? {
        let parts = start.split(separator: "-")
        guard parts.count >= 2, let year = Int(parts[0]), let month = Int(parts[1]),
              (1...12).contains(month)
        else { return nil }
        let quarterMonth = month % 12 + 1
        let quarterYear = month == 12 ? year + 1 : year
        let quarter = (quarterMonth - 1) / 3 + 1
        return "\(quarterYear)-Q\(quarter)"
    }
}
