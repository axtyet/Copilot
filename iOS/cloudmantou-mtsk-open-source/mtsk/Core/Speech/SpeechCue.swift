//
//  SpeechCue.swift
//  mtsk
//
//  Created by Claude on 2026/9/18.
//

import Foundation

/// 歌词式跟随的最小显示单元：一句话（Cue）。
///
/// 系统朗读按 Cue 提交同一段中的每句话，文件型语音服务为每个 Cue 生成独立音频。
///
/// 全链路坐标统一使用 UTF-16 / NSRange，与 Reader 页位置、
/// `AVSpeechSynthesizerDelegate` 回调 Range 保持同一坐标系。
struct SpeechCue: Identifiable, Sendable, Equatable {
    let id: String
    let segmentID: String
    let chapterID: String
    /// 在整章原文中的 UTF-16 范围。
    /// 不变量：`cue.text == (chapterText as NSString).substring(with: sourceUTF16Range)`。
    let sourceUTF16Range: NSRange
    let text: String
    /// 在所属 Segment 音频中的起止时间（秒）。
    /// 云 TTS 为本地估算值；系统 TTS 由 delegate 精确驱动时可忽略此值。
    var startTime: TimeInterval?
    var endTime: TimeInterval?

    var duration: TimeInterval? {
        guard let startTime, let endTime else { return nil }
        return max(endTime - startTime, 0)
    }
}

enum SpeechCueBuilder {
    /// 句子结束标点（触发 Cue 切分）。
    private static let sentencePunctuation: Set<Character> = ["。", "！", "？", "!", "?", "；", ";", "…"]
    /// 紧跟在句末标点后的右引号/右括号，归入当前 Cue。
    private static let closingQuotes: Set<Character> = ["”", "’", "\"", "'", "」", "』", "）", ")", "】"]

    /// 单个 Cue 内允许的最大字数（按字素簇计，天生 UTF-16 安全）。
    static let maxCueGraphemes = 120

    /// 将一个 Segment 的正文切分为句子级 Cue。
    /// - Parameters:
    ///   - segmentText: Segment 正文（原文的连续子串）。
    ///   - baseUTF16Location: Segment 起点在整章原文中的 UTF-16 偏移。
    static func makeCues(
        segmentText: String,
        baseUTF16Location: Int,
        segmentID: String,
        chapterID: String
    ) -> [SpeechCue] {
        let nsText = segmentText as NSString
        let fullRange = NSRange(location: 0, length: nsText.length)
        var graphemes: [(string: String, range: NSRange)] = []
        nsText.enumerateSubstrings(in: fullRange, options: .byComposedCharacterSequences) { substr, substrRange, _, _ in
            guard let substr else { return }
            graphemes.append((substr, substrRange))
        }
        guard !graphemes.isEmpty else { return [] }

        // 字素簇索引 -> 相对 UTF-16 range
        var chunks: [Range<Int>] = []
        var chunkStart = 0
        var i = 0
        while i < graphemes.count {
            guard let char = graphemes[i].string.first, graphemes[i].string.count == 1 else {
                i += 1
                continue
            }
            let next = i + 1 < graphemes.count ? graphemes[i + 1].string.first : nil
            let endsWithPeriod = char == "." && (next == nil || next?.isWhitespace == true || next.map(closingQuotes.contains) == true)
            let isDelimiter = char.isNewline || sentencePunctuation.contains(char) || endsWithPeriod
            let overCap = (i - chunkStart + 1) >= maxCueGraphemes
            if isDelimiter || overCap {
                var splitEnd = i + 1
                if isDelimiter && !char.isNewline {
                    while splitEnd < graphemes.count,
                          let next = graphemes[splitEnd].string.first,
                          graphemes[splitEnd].string.count == 1,
                          closingQuotes.contains(next) || sentencePunctuation.contains(next) {
                        splitEnd += 1
                    }
                }
                if splitEnd > chunkStart {
                    chunks.append(chunkStart..<splitEnd)
                }
                chunkStart = splitEnd
                i = splitEnd
            } else {
                i += 1
            }
        }
        if chunkStart < graphemes.count {
            chunks.append(chunkStart..<graphemes.count)
        }

        var cues: [SpeechCue] = []
        for (cueIndex, chunk) in chunks.enumerated() {
            // 去掉首尾空白字素，range 随之收缩，保证 text == 原文子串。
            var lo = chunk.lowerBound
            var hi = chunk.upperBound
            while lo < hi, let c = graphemes[lo].string.first, c.isWhitespace || c.isNewline { lo += 1 }
            while hi > lo, let c = graphemes[hi - 1].string.first, c.isWhitespace || c.isNewline { hi -= 1 }
            guard lo < hi else { continue }
            let relLocation = graphemes[lo].range.location
            let relEnd = graphemes[hi - 1].range.location + graphemes[hi - 1].range.length
            let absRange = NSRange(
                location: baseUTF16Location + relLocation,
                length: relEnd - relLocation
            )
            let cueText = nsText.substring(with: NSRange(location: relLocation, length: relEnd - relLocation))
            guard SpeechTextSegmenter.hasSpeakableContent(cueText) else { continue }
            cues.append(SpeechCue(
                id: "\(segmentID)_cue_\(cueIndex)",
                segmentID: segmentID,
                chapterID: chapterID,
                sourceUTF16Range: absRange,
                text: cueText
            ))
        }
        return cues
    }
}

enum SpeechCueTiming {
    /// 单字权重：普通字 1.0，标点附加停顿权重（句级近似同步用）。
    static func weight(of char: Character) -> Double {
        switch char {
        case "，", ",": return 1.3
        case "、": return 1.15
        case "。", "！", "？", "!", "?": return 1.7
        case "…": return 1.45 // 两个 …… 约 +0.9
        case "；", ";": return 1.4
        case ":", "：": return 1.2
        case "“", "”", "‘", "’", "「", "」", "『", "』", "\"", "'", "（", "）", "(", ")", "《", "》", "【", "】":
            return 0.1
        default:
            if char.isWhitespace || char.isNewline { return 0 }
            if char.isASCII { return 0.35 }
            return 1.0
        }
    }

    static func cueWeight(_ text: String) -> Double {
        text.reduce(0.0) { $0 + weight(of: $1) }
    }

    /// 按权重把 `totalDuration` 分配给各 Cue，并写回起止时间。
    /// 误差不跨 Segment 累积：每个 Segment 边界重新校准到音频 0 秒。
    static func assignTimings(cues: inout [SpeechCue], totalDuration: TimeInterval) {
        guard !cues.isEmpty, totalDuration > 0 else {
            for idx in cues.indices {
                cues[idx].startTime = 0
                cues[idx].endTime = 0
            }
            return
        }
        let weights = cues.map { max(cueWeight($0.text), 0.5) }
        let totalWeight = max(weights.reduce(0, +), 0.01)
        var cursor: TimeInterval = 0
        for idx in cues.indices {
            let share = totalDuration * weights[idx] / totalWeight
            cues[idx].startTime = cursor
            cursor += share
            cues[idx].endTime = (idx == cues.indices.last) ? totalDuration : cursor
        }
    }
}
