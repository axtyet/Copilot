import Foundation
import Testing
@testable import mtsk

@Suite("Bookshelf shelf ordering")
struct BookshelfShelfOrderingTests {
    private var utcCalendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        return calendar
    }

    private func date(_ seconds: TimeInterval) -> Date {
        Date(timeIntervalSince1970: seconds)
    }

    private func online(_ id: String, created: TimeInterval, updated: TimeInterval) -> BookshelfItemViewData {
        BookshelfItemViewData(
            bookID: id,
            sourceID: "source",
            detailURL: nil,
            title: id,
            author: "",
            coverURL: nil,
            localCoverPath: nil,
            progressText: "",
            chapterURL: "",
            chapterTitle: "",
            chapterIndex: 0,
            isUpdatePaused: false,
            createdAt: date(created),
            updatedAt: date(updated)
        )
    }

    private func local(_ id: String, imported: TimeInterval, lastRead: TimeInterval? = nil) -> LocalBook {
        var book = LocalBook(
            id: id,
            title: id,
            author: "",
            format: .txt,
            chapters: [],
            navigation: [],
            coverPath: nil,
            importedAt: date(imported)
        )
        book.lastReadAt = lastRead.map { date($0) }
        return book
    }

    @Test func mergesOnlineAndLocalByActiveTime() {
        let entries = BookshelfShelfOrdering.ordered(
            online: [online("o1", created: 100, updated: 300), online("o2", created: 400, updated: 200)],
            local: [local("l1", imported: 100, lastRead: 400), local("l2", imported: 250)],
            mode: .readingTime,
            calendar: utcCalendar
        )
        #expect(entries.map(\.id) == ["local:l1", "online:o1", "local:l2", "online:o2"])
    }

    @Test func mergesByCreatedTimeAndKeepsOnlineOrderOnTie() {
        let entries = BookshelfShelfOrdering.ordered(
            online: [online("o1", created: 100, updated: 100), online("o2", created: 400, updated: 400)],
            local: [local("l1", imported: 100), local("l2", imported: 250)],
            mode: .addedTime,
            calendar: utcCalendar
        )
        #expect(entries.map(\.id) == ["online:o2", "local:l2", "online:o1", "local:l1"])
    }

    @Test func pinnedOrderSpansOnlineAndLocal() {
        let entries = BookshelfShelfOrdering.ordered(
            online: [online("o1", created: 10, updated: 10), online("o2", created: 300, updated: 300)],
            local: [local("l1", imported: 20), local("l2", imported: 400)],
            mode: .readingTime,
            pinned: [BookshelfPinStore.localKey("l1"), "o1"],
            calendar: utcCalendar
        )
        // 置顶按置顶先后跨类型排列；未置顶按阅读时间倒序。
        #expect(entries.map(\.id) == ["local:l1", "online:o1", "local:l2", "online:o2"])
    }

    @Test func newlyImportedLocalBookDefaultMixedSortsToTop() {
        let entries = BookshelfShelfOrdering.ordered(
            online: [online("o1", created: 1_000, updated: 1_000)],
            local: [local("new", imported: 2_000)],
            mode: .mixed,
            calendar: utcCalendar
        )
        #expect(entries.first?.id == "local:new")
    }

    @Test func togglePinMovesBookToFrontAndRemovesExisting() {
        #expect(BookshelfPinStore.toggle("b", in: ["a", "b"]) == ["a"])
        #expect(BookshelfPinStore.toggle("c", in: ["a", "b"]) == ["c", "a", "b"])
        #expect(BookshelfPinStore.toggle("a", in: ["a"]) == [])
    }
}
