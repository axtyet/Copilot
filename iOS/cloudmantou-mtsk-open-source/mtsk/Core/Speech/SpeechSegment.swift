//
//  SpeechSegment.swift
//  mtsk
//
//  Created by Antigravity on 2026/9/18.
//

import Foundation

enum SpeechSegmentState: Sendable, Equatable {
    case idle
    case synthesizing
    case ready(fileURL: URL)
    case playing
    case failed(String)

    var isReady: Bool {
        if case .ready = self { return true }
        return false
    }
}

struct SpeechSegment: Identifiable, Sendable, Equatable {
    let id: String
    let chapterID: String
    let sourceParagraphIndex: Int
    /// 在整章原文中的 UTF-16 范围（与 Reader 页位置、AVSpeech Range 同一坐标系）。
    /// 不变量：`segment.text == (chapterText as NSString).substring(with: sourceUTF16Range)`。
    let sourceUTF16Range: NSRange
    let text: String
    var roleID: UUID? = nil
    var directorContext: SpeechDirectorContext? = nil
    /// Opt-in audio-tag bracket sanitization strategy (disabled by default to preserve legacy behavior).
    var sanitizeAudioTagBrackets: Bool = false
    /// 歌词式显示单元，由 Segment 正文按句子切分得到（合成 1 次，滚动 N 次）。
    var cues: [SpeechCue]
    var state: SpeechSegmentState
    var audioURL: URL?
    var estimatedDuration: TimeInterval

    var paragraphIndex: Int {
        sourceParagraphIndex
    }

    init(
        id: String,
        chapterID: String,
        sourceParagraphIndex: Int,
        sourceUTF16Range: NSRange,
        text: String,
        directorContext: SpeechDirectorContext? = nil,
        sanitizeAudioTagBrackets: Bool = false,
        cues: [SpeechCue]? = nil,
        state: SpeechSegmentState = .idle,
        audioURL: URL? = nil,
        estimatedDuration: TimeInterval = 0
    ) {
        self.id = id
        self.chapterID = chapterID
        self.sourceParagraphIndex = sourceParagraphIndex
        self.sourceUTF16Range = sourceUTF16Range
        self.text = text
        self.directorContext = directorContext
        self.sanitizeAudioTagBrackets = sanitizeAudioTagBrackets
        self.cues = cues ?? SpeechCueBuilder.makeCues(
            segmentText: text,
            baseUTF16Location: sourceUTF16Range.location,
            segmentID: id,
            chapterID: chapterID
        )
        self.state = state
        self.audioURL = audioURL
        self.estimatedDuration = estimatedDuration > 0
            ? estimatedDuration
            : max(SpeechCueTiming.cueWeight(text) / 4.2, 1.0) // ~4.2 权重/秒，含标点停顿
    }

    /// 判断 UTF-16 偏移是否落在本段（含右边界归属下一段）。
    func containsUTF16Offset(_ offset: Int) -> Bool {
        NSLocationInRange(offset, sourceUTF16Range)
    }

    static func split(
        text: String,
        chapterIndex: Int,
        chapterTitle: String = "",
        maxParagraphLength: Int = 180
    ) -> [SpeechSegment] {
        let chapterID = "ch_\(chapterIndex)"
        let nsText = text as NSString
        let paragraphs = SpeechTextSegmenter.rawParagraphs(in: nsText)
        guard !paragraphs.isEmpty else { return [] }

        var segments: [SpeechSegment] = []
        var pIdx = 0
        for paragraph in paragraphs {
            let paragraphText = nsText.substring(with: paragraph.trimmedRange)
            let graphemeCount = paragraph.trimmedGraphemeCount
            if graphemeCount > maxParagraphLength {
                let subRanges = SpeechTextSegmenter.splitRangeIntoSentences(
                    nsText: nsText,
                    range: paragraph.trimmedRange,
                    targetLength: maxParagraphLength,
                    hardMaxLength: maxParagraphLength * 2
                )
                for (subIdx, subRange) in subRanges.enumerated() {
                    segments.append(SpeechSegment(
                        id: "\(chapterID)_p_\(pIdx)_\(subIdx)",
                        chapterID: chapterID,
                        sourceParagraphIndex: pIdx,
                        sourceUTF16Range: subRange,
                        text: nsText.substring(with: subRange)
                    ))
                }
            } else {
                segments.append(SpeechSegment(
                    id: "\(chapterID)_p_\(pIdx)",
                    chapterID: chapterID,
                    sourceParagraphIndex: pIdx,
                    sourceUTF16Range: paragraph.trimmedRange,
                    text: paragraphText
                ))
            }
            pIdx += 1
        }

        return segments
    }
}
