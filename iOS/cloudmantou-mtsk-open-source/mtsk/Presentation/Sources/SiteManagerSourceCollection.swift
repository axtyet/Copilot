import Foundation

/// A list projection shares the source buffer and copies only integer offsets.
/// Each summary excludes rules; filters and sections additionally reuse the
/// same summary buffer rather than copying it for every projection.
struct SiteManagerSourceCollection: RandomAccessCollection {
    typealias Index = Int

    let sourceBuffer: [SourceSummary]
    private let sourceIndices: [Int]

    init(_ sources: [SourceSummary]) {
        sourceBuffer = sources
        sourceIndices = Array(sources.indices)
    }

    private init(sourceBuffer: [SourceSummary], sourceIndices: [Int]) {
        self.sourceBuffer = sourceBuffer
        self.sourceIndices = sourceIndices
    }

    var startIndex: Int { sourceIndices.startIndex }
    var endIndex: Int { sourceIndices.endIndex }

    subscript(position: Int) -> SourceSummary {
        sourceBuffer[sourceIndices[position]]
    }

    func filtering(
        state: SiteReplicaStateFilter,
        format: SiteReplicaFormatFilter = .all,
        group: SiteReplicaGroupFilter = .all,
        query: String
    ) -> Self {
        let trimmedQuery = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard state != .all || format != .all || group != .all || !trimmedQuery.isEmpty else { return self }
        let normalizedQuery = trimmedQuery.folding(
            options: [.caseInsensitive, .diacriticInsensitive], locale: .current
        )
        let indices = sourceIndices.filter { index in
            let source = sourceBuffer[index]
            switch state {
            case .all: break
            case .enabled: if !source.isEnabled { return false }
            case .disabled: if source.isEnabled { return false }
            }
            if let wanted = format.format, source.format != wanted { return false }
            switch group {
            case .all: break
            case .ungrouped: if !SourceGroupTags.parse(source.group).isEmpty { return false }
            case .group(let name): if !SourceGroupTags.parse(source.group).contains(name) { return false }
            }
            guard !normalizedQuery.isEmpty else { return true }
            return [source.name, source.sourceURL, source.alias].contains { value in
                value.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
                    .contains(normalizedQuery)
            }
        }
        return Self(sourceBuffer: sourceBuffer, sourceIndices: indices)
    }

    /// 分节：TOP（置顶）/ 小说 / 漫画 / 音频 / 视频；本页新导入的书源排在本分区第一项，
    /// 其余按手动顺序（customOrder 升序），旧数据同值时权重降序、名称升序兜底。
    func sectionModels(pinnedTopIDs: Set<String>, highlightedIDs: Set<String> = []) -> [SiteManagerSectionModel] {
        var groups = Array(repeating: [Int](), count: 5)
        for index in sourceIndices {
            let source = sourceBuffer[index]
            if pinnedTopIDs.contains(source.id) { groups[0].append(index); continue }
            let group: Int
            switch SiteReplicaType(sourceTypeValue: source.sourceType) {
            case .text: group = 1
            case .comic: group = 2
            case .audio: group = 3
            case .video: group = 4
            }
            groups[group].append(index)
        }
        let titles = SiteManagerSectionIndex.titles
        return groups.enumerated().map { group, indices in
            let sortedIndices = indices.sorted { lhs, rhs in
                let left = sourceBuffer[lhs], right = sourceBuffer[rhs]
                let leftHighlighted = highlightedIDs.contains(left.id), rightHighlighted = highlightedIDs.contains(right.id)
                if leftHighlighted != rightHighlighted { return leftHighlighted }
                return SourceManualOrderPolicy.isOrderedBefore(
                    (customOrder: left.customOrder, weight: left.weight, name: left.name),
                    (customOrder: right.customOrder, weight: right.weight, name: right.name)
                )
            }
            return SiteManagerSectionModel(
                title: titles[group],
                sources: Self(sourceBuffer: sourceBuffer, sourceIndices: sortedIndices)
            )
        }
    }
}

/// 书源管理页一次求值所需的全部派生数据，按 `owner + revision + 筛选条件` 缓存复用：
/// 输入法打字、提示条、检测进度等无关状态变化时不会重新过滤、分节或计数。
@MainActor
final class SiteManagerProjectionCache {
    struct Snapshot {
        /// 按启用状态 / 格式 / 分组 / 搜索过滤后的书源。
        let filteredSources: SiteManagerSourceCollection
        let sections: [SiteManagerSectionModel]
        /// 当前范围（启用状态 / 搜索 / 分组，不叠加格式本身）的各格式书源数，用于分段文案与候选项。
        let formatCounts: [SourceFormat: Int]
        /// 全库各格式书源数，不受任何筛选影响：决定格式筛选行是否显示，
        /// 选中只含单一格式的分组或搜索结果时控件不会整行消失。
        let libraryFormatCounts: [SourceFormat: Int]

        var displayedSiteCount: Int {
            filteredSources.count
        }
    }
    private struct Key: Equatable {
        let owner: ObjectIdentifier
        let revision: Int
        let state: SiteReplicaStateFilter
        let format: SiteReplicaFormatFilter
        let group: SiteReplicaGroupFilter
        let query: String
        let pinned: Set<String>
        let newlyImported: Set<String>
    }
    private var key: Key?
    private var value: Snapshot?

    func snapshot(owner: ObjectIdentifier, revision: Int, sources: [SourceSummary],
                  state: SiteReplicaStateFilter, format: SiteReplicaFormatFilter = .all,
                  group: SiteReplicaGroupFilter = .all,
                  query: String, pinned: Set<String>,
                  newlyImported: Set<String> = []) -> Snapshot {
        let newKey = Key(owner: owner, revision: revision, state: state, format: format, group: group,
                         query: query, pinned: pinned, newlyImported: newlyImported)
        if key == newKey, let value { return value }
        let allSources = SiteManagerSourceCollection(sources)
        let filtered = allSources.filtering(state: state, format: format, group: group, query: query)
        var formatCounts: [SourceFormat: Int] = [:]
        for source in allSources.filtering(state: state, group: group, query: query) {
            formatCounts[source.format, default: 0] += 1
        }
        var libraryFormatCounts: [SourceFormat: Int] = [:]
        for source in sources {
            libraryFormatCounts[source.format, default: 0] += 1
        }
        let snapshot = Snapshot(
            filteredSources: filtered,
            sections: filtered.sectionModels(pinnedTopIDs: pinned, highlightedIDs: newlyImported),
            formatCounts: formatCounts,
            libraryFormatCounts: libraryFormatCounts
        )
        key = newKey; value = snapshot
        return snapshot
    }
}
