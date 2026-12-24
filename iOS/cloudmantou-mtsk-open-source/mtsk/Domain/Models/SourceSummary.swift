import Foundation

/// List data only. Rules and original JSON are loaded separately for an action.
struct SourceSummary: Identifiable, Equatable, Sendable {
    var id: String { alias }
    var bookSourceUrl: String { sourceURL }
    let alias: String
    let name: String
    let sourceURL: String
    let group: String?
    var isEnabled: Bool
    let weight: Int
    let importedAt: Date
    let updatedAt: Date
    let metadata: Metadata

    var sourceType: String { metadata.sourceType }
    var format: SourceFormat { SourceFormat(rawValue: metadata.format) ?? .legado }
    var isDiscoverEligible: Bool { isEnabled && metadata.supportsDiscover }
    var lastModifyTime: String? { metadata.lastModifyTime }
    var hasCopyrightNotice: Bool { metadata.hasCopyrightNotice }

    /// Persisted alongside the existing scalar columns. No scripts or rule strings.
    struct Metadata: Codable, Equatable, Sendable {
        let sourceType: String
        let format: String
        let lastModifyTime: String?
        let hasCopyrightNotice: Bool
        let supportsDiscover: Bool

        init(_ stored: StoredSource) {
            sourceType = stored.normalized.sourceType
            format = stored.format.rawValue
            lastModifyTime = stored.source.lastModifyTime
            let description = stored.source.bookDetail.desc ?? ""
            hasCopyrightNotice = description.contains("©") || description.contains("版权")
            if let legado = stored.source.legadoSource {
                supportsDiscover = legado.isEnabled && legado.isExploreEnabled
                    && legado.exploreUrl?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
            } else {
                supportsDiscover = !stored.normalized.bookWorld.isEmpty
            }
        }
    }

    init(_ stored: StoredSource) {
        self.init(alias: stored.alias, name: stored.source.sourceName, sourceURL: stored.source.sourceUrl,
                  group: stored.source.sourceGroup?.trimmingCharacters(in: .whitespacesAndNewlines),
                  isEnabled: stored.normalized.isEnabled, weight: stored.normalized.weight,
                  importedAt: stored.importedAt, updatedAt: stored.updatedAt, metadata: Metadata(stored))
    }

    init(alias: String, name: String, sourceURL: String, group: String?, isEnabled: Bool,
         weight: Int, importedAt: Date, updatedAt: Date, metadata: Metadata) {
        self.alias = alias
        self.name = name
        self.sourceURL = sourceURL
        self.group = group?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        self.isEnabled = isEnabled
        self.weight = weight
        self.importedAt = importedAt
        self.updatedAt = updatedAt
        self.metadata = metadata
    }
}
