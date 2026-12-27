import Foundation

/// 目录保留自动选源顺序。选择器按类型展示，置顶组沿用类型顺序和各类型内的原顺序。
struct DiscoverSourceCatalog {
    enum Kind: String, CaseIterable {
        case pinned, text, comic, audio, video
    }

    let sources: [SourceSummary]
    private var byKind: [Kind: [SourceSummary]] = [:]
    private var positions: [String: (kind: Kind, index: Int, rank: Int)] = [:]

    func summary(for alias: String) -> SourceSummary? {
        guard let position = positions[alias] else { return nil }
        return byKind[position.kind]?[position.index]
    }

    init(_ sources: [SourceSummary]) {
        self.sources = sources
        for source in sources {
            let type = source.sourceType.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            guard let kind = Kind(rawValue: type), kind != .pinned else { continue }
            byKind[kind, default: []].append(source)
        }
        var rank = 0
        for kind in Kind.allCases {
            for (index, source) in (byKind[kind] ?? []).enumerated() {
                positions[source.alias] = (kind, index, rank)
                rank += 1
            }
        }
    }

    struct Listing {
        private(set) var groups: [Kind: [SourceSummary]]
        private(set) var pinned: Set<String>
        let query: String
        private let catalog: DiscoverSourceCatalog

        init(catalog: DiscoverSourceCatalog, pinned: Set<String>, query: String = "") {
            self.catalog = catalog
            self.pinned = pinned
            self.query = query
            let options: String.CompareOptions = [.caseInsensitive, .diacriticInsensitive]
            let locale = Locale.current
            let keyword = query.trimmingCharacters(in: .whitespacesAndNewlines)
                .folding(options: options, locale: locale)
            if keyword.isEmpty && pinned.isEmpty {
                groups = catalog.byKind
                return
            }
            groups = [:]
            for kind in Kind.allCases {
                for source in catalog.byKind[kind] ?? [] {
                    if !keyword.isEmpty {
                        let matches = [source.name, source.sourceURL, source.alias].contains {
                            $0.folding(options: options, locale: locale).contains(keyword)
                        }
                        guard matches else { continue }
                    }
                    groups[pinned.contains(source.alias) ? .pinned : kind, default: []].append(source)
                }
            }
        }

        /// 只移动当前可见结果中的一行，搜索隐藏的置顶项仍保留在偏好中。
        mutating func setPinned(_ value: Bool, alias: String) -> Bool {
            guard pinned.contains(alias) != value, let position = catalog.positions[alias] else { return false }
            let from: Kind = value ? position.kind : .pinned
            let to: Kind = value ? .pinned : position.kind
            guard let index = groups[from]?.firstIndex(where: { $0.alias == alias }) else { return false }
            let source = groups[from, default: []].remove(at: index)
            if groups[from]?.isEmpty == true { groups[from] = nil }
            let insertion = groups[to]?.firstIndex {
                (catalog.positions[$0.alias]?.rank ?? Int.max) > position.rank
            } ?? groups[to]?.count ?? 0
            groups[to, default: []].insert(source, at: insertion)
            if value { pinned.insert(alias) } else { pinned.remove(alias) }
            return true
        }
    }
}
