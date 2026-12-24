//
//  ReadAloudAnchor.swift
//  mtsk
//
//  听书进度的「文字锚点」。
//
//  存进度时除了整章 UTF-16 偏移，再存：偏移处开头的一小段原文（quote）、偏移之前的一小段
//  上下文（prefix）和保存时的章节长度。恢复时：
//    1. 偏移处文字与 quote 一致 → 直接用原偏移；
//    2. 否则在新文本里找 quote 的所有出现位置，用 prefix 区分重复对白，再取离原偏移最近的；
//    3. 完整 quote 找不到 → 放宽（标点前的部分、固定前缀），结果标为「近似」；
//    4. 都找不到 → 按保存时的章内百分比估算，结果标为「估算」，调用方可据此从句首重读。
//  思路来自 Readium Locator（章节 + 进度百分比 + 定位文字及前后文）和 W3C Web Annotation 的
//  TextPositionSelector + TextQuoteSelector（exact/prefix/suffix）：位置负责快，引文负责在文本
//  变化后找回来，百分比只作最后兜底——因为删掉前半章广告后，原来的 50% 已不是原来那句话。
//

import Foundation

enum ReadAloudAnchor {
    /// quote 长度（UTF-16 单元）。足够在一章里基本唯一，又不至于被标点规整误伤。
    static let length = 24
    /// 偏移之前保留的上下文长度，用来区分重复对白。
    static let prefixLength = 16
    /// 找不到完整 quote 时退而求其次使用的前缀长度。
    static let fallbackLength = 8

    /// 恢复结果的可信度，供日志和调用方决定是否保守地回退到句首。
    enum Confidence: String, Equatable, Sendable {
        /// 没有锚点（旧数据）或偏移处文字一致，沿用原偏移。
        case exact
        /// 完整 quote 在新文本里找到，且唯一或上下文吻合。
        case relocated
        /// 完整 quote 有多处且无法靠上下文区分，或只用了放宽后的前缀找到。
        case approximate
        /// 找不到文字，按章内百分比估算。
        case estimated
    }

    struct Resolution: Equatable, Sendable {
        let offset: Int
        let confidence: Confidence
    }

    // MARK: - 生成

    /// 取 `offset` 处开头的一小段原文；越界或全是空白时返回 nil。
    static func make(offset: Int, in text: String) -> String? {
        let ns = text as NSString
        guard offset >= 0, offset < ns.length else { return nil }
        let end = min(offset + length, ns.length)
        let slice = ns.substring(with: NSRange(location: offset, length: end - offset))
        return slice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : slice
    }

    /// 取 `offset` 之前的一小段上下文。
    static func makePrefix(offset: Int, in text: String) -> String? {
        let ns = text as NSString
        guard offset > 0, offset <= ns.length else { return nil }
        let start = max(offset - prefixLength, 0)
        let slice = ns.substring(with: NSRange(location: start, length: offset - start))
        return slice.isEmpty ? nil : slice
    }

    /// 从已切好的段落里取锚点（段落文本与整章偏移同一坐标系）。
    static func make(offset: Int, segments: [SpeechSegment]) -> String? {
        guard let segment = segment(containing: offset, in: segments) else { return nil }
        let local = max(offset - segment.sourceUTF16Range.location, 0)
        return make(offset: local, in: segment.text)
    }

    /// 上下文可能跨段，所以从相邻段落拼起来取。
    static func makePrefix(offset: Int, segments: [SpeechSegment]) -> String? {
        guard !segments.isEmpty else { return nil }
        let ordered = segments.sorted { $0.sourceUTF16Range.location < $1.sourceUTF16Range.location }
        var collected = ""
        for segment in ordered where segment.sourceUTF16Range.location < offset {
            let local = min(offset - segment.sourceUTF16Range.location, (segment.text as NSString).length)
            collected += (segment.text as NSString).substring(to: local)
        }
        return makePrefix(offset: (collected as NSString).length, in: collected)
    }

    private static func segment(containing offset: Int, in segments: [SpeechSegment]) -> SpeechSegment? {
        segments.first(where: { NSLocationInRange(offset, $0.sourceUTF16Range) })
            ?? segments.first(where: { $0.sourceUTF16Range.location >= offset })
    }

    // MARK: - 恢复

    /// 把保存的位置换算到当前文本里。
    static func locate(
        offset: Int,
        anchor: String?,
        prefix: String? = nil,
        savedLength: Int? = nil,
        in text: String
    ) -> Resolution {
        guard let anchor, !anchor.isEmpty else { return Resolution(offset: offset, confidence: .exact) }
        let ns = text as NSString
        let anchorLength = (anchor as NSString).length
        let matchesAtOffset = offset >= 0 && offset + anchorLength <= ns.length
            && ns.substring(with: NSRange(location: offset, length: anchorLength)) == anchor
        let hasContext = !(prefix ?? "").isEmpty

        // 没有上下文可核对（旧数据、章首）：旧偏移处引文一致就沿用。
        if matchesAtOffset, !hasContext { return Resolution(offset: offset, confidence: .exact) }

        // 1) 完整 quote 的所有出现位置（含旧偏移处）：先比上下文，再比离原偏移的距离。
        //    旧偏移处引文一致不等于位置正确——重复对白会命中同样的文字，所以必须核对上下文。
        let full = occurrences(of: anchor, in: ns)
        if !full.isEmpty {
            let scored = full.map { Candidate(location: $0, prefixScore: prefixScore(at: $0, prefix: prefix, in: ns)) }
            let top = scored.map(\.prefixScore).max() ?? 0
            let leaders = scored.filter { $0.prefixScore == top }
            let best = pick(from: leaders.map(\.location), offset: offset, prefix: prefix, in: ns)
            // 上下文至少吻合 4 个字，且领先者唯一，才算可信；同分的多个候选无法区分，降为近似。
            let required = min((prefix ?? "").count, 4)
            let confident = leaders.count == 1 && (top >= required && (hasContext ? top > 0 : true))
            if confident || (full.count == 1 && !hasContext) {
                return Resolution(offset: best.location, confidence: best.location == offset ? .exact : .relocated)
            }
            return Resolution(offset: best.location, confidence: .approximate)
        }

        // 2) 放宽：标点之前的部分（标点被过滤规则删掉时仍能匹配）→ 固定前缀。
        let beforePunctuation = String(anchor.prefix { !$0.isPunctuation && !$0.isWhitespace })
        for candidate in [beforePunctuation, String(anchor.prefix(fallbackLength))] where candidate.count >= 3 {
            let hits = occurrences(of: candidate, in: ns)
            if !hits.isEmpty {
                let best = pick(from: hits, offset: offset, prefix: prefix, in: ns)
                return Resolution(offset: best.location, confidence: .approximate)
            }
        }

        // 3) 文字找不到（例如繁简转换后）：按保存时的章内百分比估算。
        if let savedLength, savedLength > 0, ns.length > 0 {
            let ratio = min(max(Double(offset) / Double(savedLength), 0), 1)
            let estimated = min(Int((ratio * Double(ns.length)).rounded()), max(ns.length - 1, 0))
            return Resolution(offset: estimated, confidence: .estimated)
        }
        return Resolution(offset: offset, confidence: .estimated)
    }

    /// 兼容旧调用：只要偏移。
    static func resolve(offset: Int, anchor: String?, in text: String) -> Int {
        locate(offset: offset, anchor: anchor, in: text).offset
    }

    // MARK: - 内部

    private struct Candidate {
        let location: Int
        let prefixScore: Int
    }

    private static func pick(from hits: [Int], offset: Int, prefix: String?, in text: NSString) -> Candidate {
        let scored = hits.map { Candidate(location: $0, prefixScore: prefixScore(at: $0, prefix: prefix, in: text)) }
        return scored.max { lhs, rhs in
            if lhs.prefixScore != rhs.prefixScore { return lhs.prefixScore < rhs.prefixScore }
            return abs(lhs.location - offset) > abs(rhs.location - offset)
        }!
    }

    /// 命中位置之前的文字与保存的 prefix 末尾逐字对齐的长度。
    private static func prefixScore(at location: Int, prefix: String?, in text: NSString) -> Int {
        guard let prefix, !prefix.isEmpty else { return 0 }
        let saved = Array((prefix as NSString) as String).map { $0 }
        let before = text.substring(to: location)
        let current = Array(before)
        var score = 0
        while score < saved.count, score < current.count,
              saved[saved.count - 1 - score] == current[current.count - 1 - score] {
            score += 1
        }
        return score
    }

    private static func occurrences(of needle: String, in text: NSString) -> [Int] {
        var result: [Int] = []
        var searchRange = NSRange(location: 0, length: text.length)
        while searchRange.length > 0 {
            let hit = text.range(of: needle, options: [], range: searchRange)
            guard hit.location != NSNotFound else { break }
            result.append(hit.location)
            let next = hit.location + max(hit.length, 1)
            searchRange = NSRange(location: next, length: text.length - next)
        }
        return result
    }
}
