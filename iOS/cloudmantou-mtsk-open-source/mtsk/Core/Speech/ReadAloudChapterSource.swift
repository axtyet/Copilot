//
//  ReadAloudChapterSource.swift
//  mtsk
//
//  Created by Claude on 2026/9/19.
//

import Foundation

/// 可朗读的章节正文（PR-D）。
struct ReadAloudChapter: Sendable {
    let index: Int
    let title: String
    /// 整章原文（cleanContent 级别）。
    let text: String
    /// 章节身份（speech-resume）：恢复听书进度时按 URL > ID > title > index 定位。
    let sourceID: String
    let chapterID: String
    let chapterURL: String

    init(
        index: Int,
        title: String,
        text: String,
        sourceID: String = "",
        chapterID: String = "",
        chapterURL: String = ""
    ) {
        self.index = index
        self.title = title
        self.text = text
        self.sourceID = sourceID
        self.chapterID = chapterID
        self.chapterURL = chapterURL
    }
}

/// 朗读会话的书籍上下文：Session 持有它，而不是持有 ReaderViewModel。
struct ReadAloudBookContext: Sendable {
    let bookID: String
    let bookTitle: String
    let author: String
    let coverURL: String
    let coverSourceID: String?
    let coverLocalPath: String?

    init(
        bookID: String,
        bookTitle: String,
        author: String,
        coverURL: String,
        coverSourceID: String? = nil,
        coverLocalPath: String? = nil
    ) {
        self.bookID = bookID
        self.bookTitle = bookTitle
        self.author = author
        self.coverURL = coverURL
        self.coverSourceID = coverSourceID
        self.coverLocalPath = coverLocalPath
    }
}

/// 繁简转换策略（硬化：与 Reader fanjianMode 同值域，0保持原文/1简体/2繁体）。
/// 自动下一章与起始章走同一策略，避免字形中途切换。
enum ReadAloudTextTransform: Int, Sendable {
    case original = 0
    case simplified = 1
    case traditional = 2
}

enum ReadAloudTextConverter {
    /// 与阅读器同一词库变换，保证听书与阅读字形一致。
    static func convert(_ text: String, mode: ReadAloudTextTransform) -> String {
        guard mode != .original, !text.isEmpty else { return text }
        return ChineseConverter.convert(text, mode: mode.rawValue)
    }
}

/// 指定章节的正文为空；连续播报可以继续查找后面的章节。
enum ReadAloudChapterSourceError: Error, LocalizedError {
    case emptyChapter(index: Int, title: String)

    var errorDescription: String? {
        switch self {
        case .emptyChapter(_, let title):
            return "章节“\(title)”正文为空，无法朗读"
        }
    }
}
/// 章节来源协议（硬化 P0-1/P1）：`nil` 只表示“确实没有该章节”，
/// 失败一律 `throw`，Session 接住后进 failed（可重试），永不误判为全书播完。
protocol ReadAloudChapterSource: Sendable {
    func chapter(at index: Int) async throws -> ReadAloudChapter?
    func nextReadableChapter(after index: Int) async throws -> ReadAloudChapter?
    func previousReadableChapter(before index: Int) async throws -> ReadAloudChapter?
    /// 整书可读章节目录（播放器“目录”用；默认空，Repository 源提供真实目录）。
    var chapterList: [(index: Int, title: String)] { get }
}

extension ReadAloudChapterSource {
    var chapterList: [(index: Int, title: String)] { [] }
}

/// 独立仓库章节源（硬化 P0-1）：启动时复制目录快照 + 抓取闭包，
/// 不持有 ReaderStore、不调用 goToNextChapter、不反写阅读器 currentChapter。
/// ReaderView/ReaderStore 释放后，Session 仍能自己 fetch 下一章；
/// 耳朵听第 30 章、眼睛回看第 28 章互不干扰。
struct RepositoryReadAloudChapterSource: ReadAloudChapterSource, @unchecked Sendable {
    /// 与 Reader 正常正文加载同构的抓取描述（硬化）：nextChapterURL 跳过卷、
    /// bookContext/chapterTitle 与 `fetchContent(for:)` 完全一致，书源内核执行环境等价。
    struct ChapterDescriptor: Sendable {
        let index: Int
        let title: String
        let isVolume: Bool
        let sourceID: String
        let chapterID: String
        let chapterURL: String
        let nextChapterURL: String?
        let chapterTitle: String
        let bookContext: [String: String]
        let chapterVariables: [String: String]

        init(
            index: Int,
            title: String,
            isVolume: Bool,
            sourceID: String,
            chapterID: String = "",
            chapterURL: String,
            nextChapterURL: String? = nil,
            chapterTitle: String,
            bookContext: [String: String] = [:],
            chapterVariables: [String: String] = [:]
        ) {
            self.index = index
            self.title = title
            self.isVolume = isVolume
            self.sourceID = sourceID
            self.chapterID = chapterID
            self.chapterURL = chapterURL
            self.nextChapterURL = nextChapterURL
            self.chapterTitle = chapterTitle
            self.bookContext = bookContext
            self.chapterVariables = chapterVariables
        }
    }

    let context: ReadAloudBookContext
    let chapters: [ChapterDescriptor]
    let textTransform: ReadAloudTextTransform
    /// 章节正文抓取（通常由 ReaderStore.fetchChapterContentUseCase 注入；测试用 stub）。
    /// 非 @Sendable 闭包：结构体以 @unchecked Sendable 承载，避免对内核用例提 Sendable 要求。
    let fetchText: (ChapterDescriptor) async throws -> String
    var preservesSourceOffsets: Bool = false

    var chapterList: [(index: Int, title: String)] {
        chapters.filter { !$0.isVolume }.map { ($0.index, $0.title) }
    }

    private func load(_ descriptor: ChapterDescriptor) async throws -> ReadAloudChapter? {
        let raw = try await fetchText(descriptor)
        let text = ReadAloudTextConverter.convert(
            preservesSourceOffsets ? raw : raw.trimmingCharacters(in: .whitespacesAndNewlines),
            mode: textTransform
        )
        // 只有加载成功且正文确实为空才使用此错误。网络及鉴权错误由 fetchText 继续抛出。
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw ReadAloudChapterSourceError.emptyChapter(index: descriptor.index, title: descriptor.title)
        }
        return ReadAloudChapter(
            index: descriptor.index,
            title: descriptor.title,
            text: text,
            sourceID: descriptor.sourceID,
            chapterID: descriptor.chapterID,
            chapterURL: descriptor.chapterURL
        )
    }

    /// speech-resume：按 URL > ID > title > index 在最新目录里定位听书进度章节。
    /// 目录更新、前插新章后仍能恢复到正确章节；都失效时回退第一可读章节。
    func resolveResumeDescriptor(for progress: ReadAloudProgressEntry) -> ChapterDescriptor? {
        let readable = chapters.filter { !$0.isVolume }
        guard !readable.isEmpty else { return nil }
        let normalizedTargetURL = normalizedChapterURLMatchText(progress.chapterURL)
        if !progress.chapterURL.isEmpty, !normalizedTargetURL.isEmpty,
           let hit = readable.first(where: {
               normalizedChapterURLMatchText($0.chapterURL) == normalizedTargetURL
           }) {
            return hit
        }
        if !progress.chapterID.isEmpty,
           let hit = readable.first(where: { $0.chapterID == progress.chapterID }) {
            return hit
        }
        if !progress.chapterTitle.isEmpty,
           let hit = readable.first(where: { $0.title == progress.chapterTitle }) {
            return hit
        }
        if let hit = readable.first(where: { $0.index == progress.chapterIndex }) {
            return hit
        }
        return readable.sorted { $0.index < $1.index }.first
    }

    func chapter(at index: Int) async throws -> ReadAloudChapter? {
        guard let descriptor = chapters.first(where: { $0.index == index }), !descriptor.isVolume else {
            return nil
        }
        return try await load(descriptor)
    }

    func nextReadableChapter(after index: Int) async throws -> ReadAloudChapter? {
        let candidates = chapters
            .filter { $0.index > index && !$0.isVolume }
            .sorted { $0.index < $1.index }
        for descriptor in candidates {
            try Task.checkCancellation()
            do {
                return try await load(descriptor)
            } catch ReadAloudChapterSourceError.emptyChapter {
                continue
            }
        }
        return nil
    }

    func previousReadableChapter(before index: Int) async throws -> ReadAloudChapter? {
        let candidates = chapters
            .filter { $0.index < index && !$0.isVolume }
            .sorted { $0.index < $1.index }
        guard let descriptor = candidates.last else {
            return nil // 确实没有上一章
        }
        return try await load(descriptor)
    }
}
