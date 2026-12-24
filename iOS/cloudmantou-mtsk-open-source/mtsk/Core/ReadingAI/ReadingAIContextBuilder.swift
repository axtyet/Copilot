//
//  ReadingAIContextBuilder.swift
//  mtsk
//
//  端侧 AI 查词 + 防剧透 PR6：这里是"绝不读取未读内容"这条硬约束的唯一落脚点——
//  纯函数，不碰网络、不碰数据库、不碰 FoundationModels。调用方（UIKit 选区菜单、
//  阅读器"前情回顾"入口）把已经在屏幕上/已经读过的文本原样传进来，这里只负责：
//  1) 截断到选区位置为止，物理上不可能带出选区之后的文字；
//  2) 控制喂给端侧模型的字符数，不把半本书塞进 prompt。
//

import Foundation

enum ReadingAIContextBuilder {
    /// 查词场景默认上下文长度：够模型判断语境，又不会让 prompt 过长拖慢端侧推理。
    static let defaultMaxContextCharacters = 600
    /// 前情回顾场景：每一章允许摘的字数上限（会从好几章拼起来，单章不能太长）。
    static let defaultMaxRecapCharactersPerChapter = 1200

    /// 截取"选区（含）之前"的文本，再从头部截断到 `maxCharacters` 以内——
    /// 只保留离选区最近的部分，模型最需要的是紧邻上下文，不是开头。
    /// `uptoUTF16Offset` 按 UTF-16 code unit 计（和 NSRange 的 location 系一致），
    /// 越界或非正值时分别钳到文本首尾，不抛错、不崩溃。
    static func boundedPrecedingContext(
        fullText: String,
        uptoUTF16Offset: Int,
        maxCharacters: Int = defaultMaxContextCharacters
    ) -> String {
        guard maxCharacters > 0 else { return "" }
        let ns = fullText as NSString
        let safeEnd = min(max(uptoUTF16Offset, 0), ns.length)
        guard safeEnd > 0 else { return "" }
        let end = safeEnd == ns.length ? safeEnd : ns.rangeOfComposedCharacterSequence(at: safeEnd).location
        let start = max(0, end - maxCharacters)
        guard start < end else { return "" }
        let cluster = ns.rangeOfComposedCharacterSequence(at: start)
        let boundary = cluster.location == start ? start : NSMaxRange(cluster)
        return ns.substring(with: NSRange(location: boundary, length: end - boundary))
    }

    /// 前情回顾该包含哪几章：当前章 + 往前最多 `lookbackChapters` 章，钳在 `[0, currentChapterIndex]`
    /// 以内——这个范围本身就保证了"永远不会碰到当前章之后的章节"，调用方按这个范围去查
    /// 本地已缓存的章节内容，没缓存的章节直接跳过（绝不为了回顾去抓新章节）。
    static func recapChapterIndexRange(currentChapterIndex: Int, lookbackChapters: Int) -> ClosedRange<Int> {
        let safeCurrent = max(currentChapterIndex, 0)
        let safeLookback = max(lookbackChapters, 0)
        let start = max(safeCurrent - safeLookback, 0)
        return start...safeCurrent
    }

    /// 单章摘要前的截断：和查词一样走字符上限，但前情回顾要的是"这章讲了什么"，
    /// 开头信息密度通常更高，所以保留头部而不是尾部（和 `boundedPrecedingContext` 相反）。
    static func boundedChapterExcerpt(
        _ chapterText: String,
        readThroughUTF16Offset: Int? = nil,
        maxCharacters: Int = defaultMaxRecapCharactersPerChapter
    ) -> String {
        guard maxCharacters > 0 else { return "" }
        let ns = chapterText as NSString
        let end = min(maxCharacters, max(0, readThroughUTF16Offset ?? ns.length))
        guard end < ns.length else { return chapterText }
        return ns.substring(to: ns.rangeOfComposedCharacterSequence(at: end).location)
    }
}
