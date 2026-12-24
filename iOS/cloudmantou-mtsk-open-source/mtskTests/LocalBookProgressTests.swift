import Foundation
import Testing
@testable import mtsk

/// 书架与阅读器页脚必须显示同一个「全书进度」。
///
/// 旧实现里书架直接拿章内 `progression` 当全书百分比（0% 问题的来源），
/// 页脚则用 `(chapter + progression) / chapterCount`；两者对同一本书给出不同数字。
@Suite("Local book whole-book progress")
struct LocalBookProgressTests {
    private func book(chapters count: Int, chapterIndex: Int, progression: Double,
                      format: LocalBook.Format = .txt) -> LocalBook {
        let chapters = (0..<count).map {
            LocalBook.Chapter(path: "chapters/\($0).html", title: "第 \($0 + 1) 章")
        }
        var book = LocalBook(id: String(repeating: "a", count: 64), title: "书", author: "", format: format,
                             chapters: chapters, navigation: [], coverPath: nil, importedAt: Date())
        book.chapterIndex = chapterIndex
        book.progression = progression
        return book
    }

    /// 报告的现象：导入 TXT 后页脚有进度，外侧书架恒为 0%。
    @Test func shelfNoLongerReportsZeroForALaterChapter() {
        let reading = book(chapters: 200, chapterIndex: 100, progression: 0.5)
        // 旧书架算法：只取章内比例 → 0.5 → 50%，而它其实读到了全书一半之后。
        #expect(reading.storedWholeBookProgress > 0.49)
        #expect(reading.storedWholeBookProgress < 0.51)
        #expect(Int((reading.storedWholeBookProgress * 100).rounded()) == 50)
    }

    /// 停在第一章首页时确实是 0%，但翻到第一章中段就该有数字（旧实现里只要在第一页就很正常）。
    @Test func firstChapterFirstPageIsZeroAndLaterPagesAreNot() {
        #expect(book(chapters: 100, chapterIndex: 0, progression: 0).storedWholeBookProgress == 0)
        #expect(book(chapters: 100, chapterIndex: 0, progression: 0.5).storedWholeBookProgress == 0.005)
    }

    /// 短章书的旧表现：整本切成大量短章，章内比例永远很小，书架看起来像卡在 0%。
    @Test func manyShortChaptersAdvanceAcrossTheBook() {
        let start = book(chapters: 1_000, chapterIndex: 300, progression: 0.2)
        let later = book(chapters: 1_000, chapterIndex: 800, progression: 0.2)
        #expect(start.storedWholeBookProgress < later.storedWholeBookProgress)
        #expect(Int((start.storedWholeBookProgress * 100).rounded()) == 30)
    }

    /// 书架（已存状态）与页脚（实时状态）用同一份算法，同一位置必然同值。
    @Test func shelfAndFooterAgreeAtTheSamePosition() {
        let stored = book(chapters: 50, chapterIndex: 12, progression: 0.75)
        // 阅读器实时状态：章 12，章内 0.75，共 50 章。
        let live = stored.wholeBookProgress(chapterCount: 50, chapterProgression: 0.75, chapter: 12)
        #expect(stored.storedWholeBookProgress == live)
    }

    /// 读完全书显示 100%，不会溢出或倒退。
    @Test func endsAtOneHundredPercent() {
        let finished = book(chapters: 40, chapterIndex: 39, progression: 1)
        #expect(finished.storedWholeBookProgress == 1)
    }

    /// 脏数据不应让书架显示 NaN / 越界百分比。
    @Test func clampsOutOfRangeAndNonFiniteInput() {
        var dirty = book(chapters: 10, chapterIndex: 3, progression: 7)
        dirty.progression = .nan
        #expect(dirty.storedWholeBookProgress == 0.3)
        dirty.progression = 7
        #expect(dirty.storedWholeBookProgress == 0.4)
        dirty.chapterIndex = -5
        #expect(dirty.storedWholeBookProgress >= 0)
        dirty.chapterIndex = 999
        #expect(dirty.storedWholeBookProgress <= 1)
    }

    /// 目录为空（或章数未知）时退化为章内进度，而不是除零。
    @Test func fallsBackToChapterProgressionWithoutACatalog() {
        let single = book(chapters: 1, chapterIndex: 0, progression: 0.42)
        #expect(abs(single.storedWholeBookProgress - 0.42) < 0.0001)
        let empty = book(chapters: 0, chapterIndex: 0, progression: 0.25)
        #expect(abs(empty.storedWholeBookProgress - 0.25) < 0.0001)
    }

    /// PDF 没有章内比例，按页码折算，且不影响分页类书籍的既有语义。
    @Test func pdfUsesPageNumbers() {
        let pdf = book(chapters: 10, chapterIndex: 5, progression: 0, format: .pdf)
        #expect(abs(pdf.storedWholeBookProgress - (5.0 / 9.0)) < 0.0001)
        let singlePage = book(chapters: 1, chapterIndex: 0, progression: 0, format: .pdf)
        #expect(singlePage.storedWholeBookProgress == 0)
    }
}
