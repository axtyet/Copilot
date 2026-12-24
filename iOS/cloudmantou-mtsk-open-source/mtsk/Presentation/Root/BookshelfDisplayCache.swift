import Foundation

/// Derived display data belongs to the bookshelf model, not SwiftUI body evaluation.
@MainActor
final class BookshelfDisplayCache {
    private struct Key: Equatable {
        let revision: UInt64
        let selection: BookshelfShelfSelection
        let mode: BookshelfSortMode
        let validGroupIDs: Set<String>?
        let calendar: Calendar
    }

    private var key: Key?
    private var result: [BookshelfItemViewData] = []

    /// 只做在线书过滤与基础排序；置顶和与本地书的合并由 `BookshelfShelfOrdering` 统一处理。
    func value(
        books: [BookshelfItemViewData],
        revision: UInt64,
        selection: BookshelfShelfSelection,
        mode: BookshelfSortMode,
        validGroupIDs: Set<String>? = nil,
        calendar: Calendar = .current
    ) -> [BookshelfItemViewData] {
        let next = Key(
            revision: revision,
            selection: selection,
            mode: mode,
            validGroupIDs: validGroupIDs,
            calendar: calendar
        )
        if key == next { return result }

        let base = books.filter { item in
            let resolvedGroupID = BookshelfCustomGroups.resolvedGroupID(item.groupID, validGroupIDs: validGroupIDs)
            switch selection {
            case .primary:
                return resolvedGroupID == nil
            case .custom(let id):
                return resolvedGroupID == id
            }
        }
        result = BookshelfShelfOrdering.sortedOnline(base, mode: mode, calendar: calendar)
        key = next
        return result
    }
}
