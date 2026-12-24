//
//  ComicReadingProgress.swift
//  mtsk
//
//  PR-5：漫画阅读位置模型。书籍/章节身份沿用公共进度体系（书架行共用），
//  页内位置独立存放，绝不复用 paragraphIndex/textOffset（耳朵/眼睛独立原则
//  同理适用于漫画：文字 locator 与漫画页序号互不覆盖）。
//

import Foundation

/// 漫画阅读位置（持久化载荷，PR-5）。
struct ComicReaderLocator: Sendable, Equatable, Codable, Identifiable {
    var id: String { "\(bookID)::\(chapterID)::\(pageIndex)" }

    let bookID: String
    let sourceID: String
    let chapterID: String
    let chapterURL: String
    let chapterTitle: String
    let chapterIndex: Int
    let pageIndex: Int
    let pageCount: Int
    /// 页内相对位置 0...1（长图滚动比例；单页模式恒为 0）。
    let progressInPage: Float
    let mode: String
    let updatedAt: Date
}

/// 章节身份匹配强度。只有 `strong`（URL/ID 命中）才允许恢复页内位置：
/// 弱匹配可能是不同书源拆页/合页差异，页序号都不能信，更不能信页内比例。
enum ComicProgressMatchStrength: Equatable {
    /// URL 或章节 ID 命中：身份可靠。
    case strong
    /// 仅标题或序号命中：位置不可信。
    case weak
}

/// 重定位结果。调用方不得再用「章节序号有没有变」推断可靠性 ——
/// 目录里插入/删除章节会让同一章的序号迁移（例如 5 → 6），
/// 但 URL 命中依然是强匹配，页内位置必须照常恢复。
struct ComicProgressResolution: Equatable {
    let chapterIndex: Int
    let pageIndex: Int
    /// 页内位置（长图滚动比例）。只有「身份强匹配 **且** 页序号未被钳制」
    /// 时才沿用历史值 —— 换了一张图，旧比例没有意义。
    let progressInPage: Float
    let strength: ComicProgressMatchStrength

    var isStrongMatch: Bool { strength == .strong }
}

/// 换源后漫画进度重定位（PR-5）：按 URL > ID > 标题 > 序号匹配章节，
/// 只有身份可靠匹配才恢复图片位置，否则退回匹配章节首页。
/// 页序号按新章节页数钳制（页数未知时调用方传 nil → 页序号归零）。
enum ComicProgressMigration {
    static func resolve(
        chapters: [ComicChapterDescriptor],
        progress: ComicReaderLocator,
        pageCounts: [Int: Int] = [:]
    ) -> ComicProgressResolution {
        let readable = chapters
        guard !readable.isEmpty else {
            return ComicProgressResolution(
                chapterIndex: 0, pageIndex: 0, progressInPage: 0, strength: .weak
            )
        }
        let normalizedTargetURL = normalizedChapterURLMatchText(progress.chapterURL)
        var match: ComicChapterDescriptor?
        var isStrongMatch = false
        if !progress.chapterURL.isEmpty, !normalizedTargetURL.isEmpty {
            match = readable.first {
                normalizedChapterURLMatchText($0.url) == normalizedTargetURL
            }
            if match != nil { isStrongMatch = true }
        }
        if match == nil, !progress.chapterID.isEmpty {
            match = readable.first { $0.id == progress.chapterID }
            if match != nil { isStrongMatch = true }
        }
        if match == nil, !progress.chapterTitle.isEmpty {
            match = readable.first { $0.title == progress.chapterTitle }
        }
        if match == nil {
            match = readable.first { $0.index == progress.chapterIndex }
        }
        guard let target = match else {
            // 全失效：首章首页（调用方保证目录非空，此处防御）。
            let first = readable.sorted { $0.index < $1.index }.first!
            return ComicProgressResolution(
                chapterIndex: first.index, pageIndex: 0, progressInPage: 0, strength: .weak
            )
        }
        // 弱匹配（仅通过标题或序号匹配）默认回退首页第 0 页，防止不同书源拆页合页差异导致页码错位
        guard isStrongMatch else {
            return ComicProgressResolution(
                chapterIndex: target.index, pageIndex: 0, progressInPage: 0, strength: .weak
            )
        }
        let pageCount = pageCounts[target.index] ?? Int.max
        let resolvedPage = min(max(progress.pageIndex, 0), max(pageCount - 1, 0))
        // 页序号被钳制说明落在别的图上了，旧比例不再对应当前图片。
        let resolvedProgress = resolvedPage == progress.pageIndex
            ? max(0, min(1, progress.progressInPage))
            : 0
        return ComicProgressResolution(
            chapterIndex: target.index,
            pageIndex: resolvedPage,
            progressInPage: resolvedProgress,
            strength: .strong
        )
    }
}
