import Foundation

/// Chapter identity stays available while audio buffers, before a word range exists.
struct ReadAloudChapterPosition: Equatable {
    let bookID: String
    let sourceID: String
    let chapterID: String
    let chapterIndex: Int
}

enum ReadAloudReadingPosition {
    /// Page and speech coordinates both refer to the displayed chapter's UTF-16 text.
    static func offset(chapterID: String, pageChapterID: String?, pageOffset: Int,
                       pageText: String, text: String, savedChapterID: String, savedOffset: Int) -> Int? {
        let length = text.utf16.count
        guard length > 0 else { return nil }
        if chapterID == pageChapterID {
            // A restored/repaginating page can carry a provisional zero even
            // though its visible quote is already in the middle of the chapter.
            if pageOffset <= 0, !pageText.isEmpty {
                let body = text as NSString
                let range = body.range(of: pageText)
                if range.location != NSNotFound, range.location > 0,
                   body.range(of: pageText, options: .backwards).location == range.location {
                    return range.location
                }
            }
            return min(max(pageOffset, 0), length - 1)
        }
        // A newly restored reader can receive the listen tap before its page callback.
        // Prefer the visible quote, then the saved anchor for this chapter only.
        if !pageText.isEmpty {
            let range = (text as NSString).range(of: pageText)
            if range.location != NSNotFound { return range.location }
        }
        if chapterID == savedChapterID { return min(max(savedOffset, 0), length - 1) }
        return nil
    }

    static func needsChoice(listeningChapter: Int, listeningOffset: Int,
                            readingChapter: Int, readingOffset: Int, pageLength: Int) -> Bool {
        guard listeningChapter == readingChapter else { return true }
        // A stored listening position inside the current page can resume directly.
        let end = readingOffset + max(pageLength, 1)
        return listeningOffset < readingOffset || listeningOffset >= end
    }
}

/// 听书时阅读器该不该跟着朗读走（拉回朗读位置）。
///
/// 只有「朗读自己推进到了别的章」才该跟过去；朗读还停在同一章、阅读器却在别的章，
/// 说明是用户自己翻过去的（目录跳转、上一章/下一章按钮等），这时应进入自由浏览，
/// 只有点底部「原进度」才回到朗读位置——否则一翻章就被拉回来，等于不能自己翻书。
enum ReadAloudFollowPolicy {
    enum Decision: Equatable {
        /// 朗读所在的章已经在显示，不用动。
        case alreadyVisible
        /// 朗读推进到了新的一章（或刚起播），阅读器跳过去。
        case jumpToSpeech
        /// The requested chapter is still loading; later word callbacks are not user navigation.
        case awaitingChapter
        /// 朗读没换章而阅读器离开了：用户自己翻的，进入自由浏览，不拉回。
        case enterBrowsing
    }

    static func decide(
        speechChapterID: String,
        speechChapterIndex: Int,
        currentChapterID: String,
        visibleChapterIndex: Int,
        previousHandledSpeechChapterIndex: Int?,
        pendingSpeechChapterIndex: Int? = nil
    ) -> Decision {
        if speechChapterID == currentChapterID || speechChapterIndex == visibleChapterIndex {
            return .alreadyVisible
        }
        if pendingSpeechChapterIndex == speechChapterIndex {
            return .awaitingChapter
        }
        if previousHandledSpeechChapterIndex == speechChapterIndex {
            return .enterBrowsing
        }
        return .jumpToSpeech
    }
}
