import Foundation

/// 决定 App 冷启动完成时「启动后继续上次阅读（autoRead）」是否触发，以及恢复哪一本书。
enum AutoResumeLastReadingPolicy {
    static let userDefaultsKey = "autoRead"

    enum Target: Equatable {
        case online(ReadingProgressEntry)
        case local(bookID: String)
    }

    static func shouldResume(
        isEnabled: Bool,
        isUITesting: Bool,
        hasPendingExternalNavigation: Bool,
        hasActiveRoute: Bool
    ) -> Bool {
        guard isEnabled, !isUITesting, !hasPendingExternalNavigation, !hasActiveRoute else {
            return false
        }
        return true
    }

    /// 仅基于「最后一次实际进入阅读」的记录决定启动续读目标：
    /// - 无实际阅读记录（如仅加入书架、安装示例书、导入/恢复备份）返回 `nil`；
    /// - 若记录对应的在线书或本地书已被移除，返回 `nil`（静默留在书架，不误打开其他未读过的书）。
    static func selectTarget(
        lastActualReading: LastActualReadingRecord?,
        onlineEntry: ReadingProgressEntry?,
        availableLocalBookIDs: Set<String>
    ) -> Target? {
        guard let record = lastActualReading,
              !record.bookID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        if record.isLocal {
            guard availableLocalBookIDs.contains(record.bookID) else {
                return nil
            }
            return .local(bookID: record.bookID)
        }
        guard let onlineEntry,
              onlineEntry.bookID == record.bookID,
              !onlineEntry.chapterURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return nil
        }
        return .online(onlineEntry)
    }

    /// 兼容旧签名：对比线上阅读进度（含小说/漫画/有声）与本地书最后阅读时间，返回最近阅读的目标。
    /// 排序规则与 `ReadingWidgetPublisher.latest` 保持一致。
    static func selectTarget(
        online: ReadingProgressEntry?,
        localBookID: String?,
        localLastReadAt: Date?
    ) -> Target? {
        if let localBookID, !localBookID.isEmpty,
           let localDate = localLastReadAt,
           localDate >= (online?.updatedAt ?? .distantPast) {
            return .local(bookID: localBookID)
        }
        if let online, !online.bookID.isEmpty, !online.chapterURL.isEmpty {
            return .online(online)
        }
        return nil
    }
}
