//
//  SourceSwitchCommitModels.swift
//  mtsk
//
//  Created by Codex on 2026/9/10.
//

import Foundation

/// 换源提交模式
enum SourceSwitchCommitMode: String, Codable, Sendable {
    /// 原书未加入书架，换源经 guarded 原子事务持久化为临时进度
    /// （isInBookshelf = false），不触碰书架记录
    case transient
    /// 原书已在书架，原子替换书架中的旧书记录为新书记录
    case replaceBookshelfEntry
}

/// 换源提交请求
struct SourceSwitchCommitRequest: Equatable, Sendable {
    let previousBookID: String
    let previousProgress: ReadingProgressEntry?
    let previousExtra: BookExtraEntry?
    let prepared: PreparedSourceSwitch
    let mode: SourceSwitchCommitMode
    let overwriteTarget: Bool

    init(
        previousBookID: String,
        previousProgress: ReadingProgressEntry? = nil,
        previousExtra: BookExtraEntry? = nil,
        prepared: PreparedSourceSwitch,
        mode: SourceSwitchCommitMode,
        overwriteTarget: Bool = false
    ) {
        self.previousBookID = previousBookID
        self.previousProgress = previousProgress
        self.previousExtra = previousExtra
        self.prepared = prepared
        self.mode = mode
        self.overwriteTarget = overwriteTarget
    }
}

/// 目标书源已存在时的冲突上下文
struct SourceSwitchConflict: Identifiable, Equatable, Sendable {
    var id: String { targetBookID }
    let targetBookID: String
    let targetSourceName: String
    let bookTitle: String
    let existingChapterTitle: String?
    let existingProgressPercent: Double?
    let prepared: PreparedSourceSwitch
    let mode: SourceSwitchCommitMode
    let preservedOffset: Double?

    init(
        targetBookID: String,
        targetSourceName: String,
        bookTitle: String,
        existingChapterTitle: String? = nil,
        existingProgressPercent: Double? = nil,
        prepared: PreparedSourceSwitch,
        mode: SourceSwitchCommitMode,
        preservedOffset: Double? = nil
    ) {
        self.targetBookID = targetBookID
        self.targetSourceName = targetSourceName
        self.bookTitle = bookTitle
        self.existingChapterTitle = existingChapterTitle
        self.existingProgressPercent = existingProgressPercent
        self.prepared = prepared
        self.mode = mode
        self.preservedOffset = preservedOffset
    }
}


/// 换源提交结果
struct SourceSwitchCommitResult: Equatable, Sendable {
    let targetBookID: String
    let targetProgress: ReadingProgressEntry
    let targetExtra: BookExtraEntry?
    let didReplaceBookshelfEntry: Bool
}

/// 换源提交错误
enum SourceSwitchCommitError: Error, LocalizedError, Equatable {
    case targetAlreadyExists(String)
    case previousBookNotFound(String)
    case storageFailure(String)

    var errorDescription: String? {
        switch self {
        case .targetAlreadyExists(let id):
            return "目标书源已存在书架记录，换源已取消以防覆盖：\(id)"
        case .previousBookNotFound(let id):
            return "原书籍不存在于书架中：\(id)"
        case .storageFailure(let message):
            return "换源持久化提交失败：\(message)"
        }
    }
}
