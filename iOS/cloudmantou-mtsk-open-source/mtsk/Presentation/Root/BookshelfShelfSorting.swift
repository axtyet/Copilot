import Foundation

/// 书架里统一排序的一项：在线书与本地书共用同一套排序/置顶顺序。
enum BookshelfShelfEntry: Identifiable {
    case online(BookshelfItemViewData)
    case local(LocalBook)

    var id: String {
        switch self {
        case .online(let item): return "online:\(item.bookID)"
        case .local(let book): return "local:\(book.id)"
        }
    }

    var pinKey: String {
        switch self {
        case .online(let item): return item.bookID
        case .local(let book): return BookshelfPinStore.localKey(book.id)
        }
    }

    var createdAt: Date {
        switch self {
        case .online(let item): return item.createdAt
        case .local(let book): return book.importedAt
        }
    }

    var updatedAt: Date {
        switch self {
        case .online(let item): return item.updatedAt
        case .local(let book): return book.lastReadAt ?? book.importedAt
        }
    }
}

/// 书架置顶记录：按置顶先后保存书籍 ID，最近置顶的排在最前。
enum BookshelfPinStore {
    static let key = "bs_pinnedBookIDs"

    /// 本地书与在线书共用置顶表，本地书加前缀避免 ID 冲突。
    static func localKey(_ bookID: String) -> String { "local:\(bookID)" }

    static func load(_ defaults: UserDefaults = .standard) -> [String] {
        defaults.stringArray(forKey: key) ?? []
    }

    static func toggle(_ bookID: String, in ids: [String]) -> [String] {
        var next = ids.filter { $0 != bookID }
        if next.count == ids.count { next.insert(bookID, at: 0) }
        return next
    }

    /// 置顶的书按置顶顺序排在前面，其余保持原有排序。
    static func ordered<T>(_ items: [T], pinned: [String], id: (T) -> String) -> [T] {
        guard !pinned.isEmpty else { return items }
        let rank = Dictionary(pinned.enumerated().map { ($0.element, $0.offset) }, uniquingKeysWith: { first, _ in first })
        let top = items.filter { rank[id($0)] != nil }.sorted { rank[id($0)]! < rank[id($1)]! }
        return top + items.filter { rank[id($0)] == nil }
    }
}

/// 书架排序的唯一规则入口：在线书、本地书的排序字段映射、比较、稳定归并和置顶顺序都集中在这里。
/// 后续新增按书名/作者/手动排序等模式时只改这个模块和 `BookshelfSortMode`。
enum BookshelfShelfOrdering {
    /// 与在线书 `BookshelfSortMode` 完全一致的比较器；返回 true 表示 `lhs` 应排在 `rhs` 前面。
    static func precedes(_ lhs: BookshelfShelfEntry, _ rhs: BookshelfShelfEntry,
                         mode: BookshelfSortMode, calendar: Calendar = .current) -> Bool {
        switch mode {
        case .readingTime, .updateTime:
            return lhs.updatedAt > rhs.updatedAt
        case .addedTime:
            return lhs.createdAt > rhs.createdAt
        case .mixed:
            let lhsDay = calendar.startOfDay(for: lhs.updatedAt)
            let rhsDay = calendar.startOfDay(for: rhs.updatedAt)
            return lhsDay == rhsDay ? lhs.createdAt > rhs.createdAt : lhs.updatedAt > rhs.updatedAt
        }
    }

    /// 在线书基础排序（未应用置顶）。综合排序预先算好每天边界，避免比较时反复取日历。
    static func sortedOnline(_ items: [BookshelfItemViewData], mode: BookshelfSortMode,
                             calendar: Calendar = .current) -> [BookshelfItemViewData] {
        switch mode {
        case .readingTime, .updateTime:
            return items.sorted { $0.updatedAt > $1.updatedAt }
        case .addedTime:
            return items.sorted { $0.createdAt > $1.createdAt }
        case .mixed:
            let days = Dictionary(uniqueKeysWithValues: items.map {
                ($0.bookID, calendar.startOfDay(for: $0.updatedAt))
            })
            return items.sorted { lhs, rhs in
                days[lhs.bookID] == days[rhs.bookID]
                    ? lhs.createdAt > rhs.createdAt : lhs.updatedAt > rhs.updatedAt
            }
        }
    }

    static func sortedLocal(_ items: [LocalBook], mode: BookshelfSortMode,
                            calendar: Calendar = .current) -> [LocalBook] {
        items.sorted { precedes(.local($0), .local($1), mode: mode, calendar: calendar) }
    }

    /// 合并已排序的在线书与本地书，再整体应用置顶顺序（置顶跨在线/本地共用一个序列）。
    /// 两侧都已按同一比较器排序，用稳定归并避免同一时间的在线书被重排。
    static func ordered(onlineSorted: [BookshelfItemViewData], local: [LocalBook],
                        mode: BookshelfSortMode, pinned: [String] = [],
                        calendar: Calendar = .current) -> [BookshelfShelfEntry] {
        let onlineEntries = onlineSorted.map { BookshelfShelfEntry.online($0) }
        let localEntries = sortedLocal(local, mode: mode, calendar: calendar)
            .map { BookshelfShelfEntry.local($0) }
        var merged: [BookshelfShelfEntry] = []
        merged.reserveCapacity(onlineEntries.count + localEntries.count)
        var onlineIndex = 0
        var localIndex = 0
        while onlineIndex < onlineEntries.count, localIndex < localEntries.count {
            if precedes(localEntries[localIndex], onlineEntries[onlineIndex], mode: mode, calendar: calendar) {
                merged.append(localEntries[localIndex])
                localIndex += 1
            } else {
                merged.append(onlineEntries[onlineIndex])
                onlineIndex += 1
            }
        }
        if onlineIndex < onlineEntries.count { merged.append(contentsOf: onlineEntries[onlineIndex...]) }
        if localIndex < localEntries.count { merged.append(contentsOf: localEntries[localIndex...]) }
        return BookshelfPinStore.ordered(merged, pinned: pinned, id: \.pinKey)
    }

    /// 便捷入口：两侧都从原始未排序数组开始。
    static func ordered(online: [BookshelfItemViewData], local: [LocalBook],
                        mode: BookshelfSortMode, pinned: [String] = [],
                        calendar: Calendar = .current) -> [BookshelfShelfEntry] {
        ordered(onlineSorted: sortedOnline(online, mode: mode, calendar: calendar),
                local: local, mode: mode, pinned: pinned, calendar: calendar)
    }
}
