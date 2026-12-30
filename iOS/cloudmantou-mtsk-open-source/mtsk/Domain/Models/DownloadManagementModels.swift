import Foundation

enum DownloadManagementKind: String, Codable, Hashable, Sendable {
    case novel
    case comic
}

/// 缓存载荷的来源，也是「离线意图」的唯一表示。来源跟着载荷走：
/// 小说落在 `chapter_cache.download_origin` 行上，漫画落在图片文件的扩展属性上，
/// 载荷被裁剪或整书删除时标记随文件一起消失，不会留下孤立的意图记录。
enum DownloadProvenance: Int64, Sendable {
    /// 引入显式下载之前就存在的缓存，来源不明。
    case legacy = 0
    /// 阅读时顺带写入的临时缓存。
    case temporary = 1
    /// 用户显式下载，离线可用。
    case offline = 2
}

struct DownloadManagementBook: Codable, Hashable, Sendable {
    let sourceID: String
    let detailURL: String
    let title: String
    let bookID: String?
    let kind: DownloadManagementKind

    var storageBookID: String { bookID ?? "\(sourceID)::\(detailURL)" }
    var owner: String {
        switch kind {
        case .novel: normalizedChapterURLMatchText(detailURL)
        case .comic: storageBookID
        }
    }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.kind == rhs.kind && lhs.sourceID == rhs.sourceID && lhs.owner == rhs.owner
    }

    func hash(into hasher: inout Hasher) {
        hasher.combine(kind)
        hasher.combine(sourceID)
        hasher.combine(owner)
    }
}

struct DownloadManagementSummary: Identifiable {
    var id: DownloadManagementBook { book }
    let book: DownloadManagementBook
    let sourceName: String
    let bytes: Int64
    let updatedAt: Date
    let failureCount: Int
    let downloadedCount: Int
    let canDelete: Bool
    let hasOffline: Bool
}

struct DownloadManagementCatalog {
    var items: [DownloadManagementItem]
    let isComplete: Bool
}

struct DownloadManagementItem: Identifiable {
    enum State: Equatable {
        case notDownloaded, temporary, legacy, partial, queued, running, failed, downloaded
    }

    let id: String
    let title: String
    var bytes: Int64
    var state: State
    var error: String?
    var canDelete: Bool
    var canDownload: Bool
    var hasOffline: Bool
}

struct DownloadManagementJob {
    var completed: Int
    let total: Int
}

struct DownloadManagementDeletion {
    var freedBytes: Int64 = 0
    var skipped = 0
    var failed = 0
}
