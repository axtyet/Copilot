import Testing
@testable import mtsk

@Suite("ReadingDataHealth book root URL classification")
struct ReadingDataHealthTests {
    @Test func chapterPathsAreNotClassifiedAsBookRootURLs() {
        let chapterURLs = [
            "https://example.com/123/456.html",
            "https://example.com/123/456",
            "https://example.com/chapter/123",
            "https://example.com/chap/456.html",
            "https://example.com/read/99",
            "https://example.com/section/12/34",
            "https://example.com/book/123/456"
        ]
        for url in chapterURLs {
            #expect(!ReadingDataHealth.looksLikeBookRootURL(url), "Expected chapter URL not to match book root: \(url)")
        }
    }

    @Test func bookRootAndCatalogURLsStillMatch() {
        let rootURLs = [
            "https://example.com/book/123",
            "https://example.com/novel/456.html",
            "https://example.com/read/book/123",
            "https://example.com/read/book/123/catalog",
            "https://example.com/123",
            "https://example.com/book/123/catalog",
            "https://www.example.com/123_456/index.html"
        ]
        for url in rootURLs {
            #expect(ReadingDataHealth.looksLikeBookRootURL(url), "Expected book root URL to match: \(url)")
        }
    }

    @Test func persistedChapterCachePreservesComicAndRejectsEphemeralMediaStreams() {
        let chapterURL = "https://example.com/comic/101/ep1"
        let comicHTML = #"<img src="https://cdn.example.com/p1.jpg"><img src="https://cdn.example.com/p2.jpg">"#
        let comicMarker = "\(XBSKernelService.comicManifestMarker)https://cdn.example.com/p1.jpg"
        let videoStreamURL = "https://cdn.example.com/live/ep1.m3u8?token=abc"

        #expect(ReadingDataHealth.isValidPersistedChapterCache(cleanContent: "", rawContent: comicHTML, chapterURL: chapterURL))
        #expect(ReadingDataHealth.isValidPersistedChapterCache(cleanContent: "", rawContent: comicMarker, chapterURL: chapterURL))
        #expect(!ReadingDataHealth.isValidPersistedChapterCache(cleanContent: videoStreamURL, rawContent: videoStreamURL, chapterURL: chapterURL))
        #expect(!ChapterContentCachePolicy.ephemeralMedia.persistsToDisk)
        #expect(ChapterContentCachePolicy.comic.persistsToDisk)
        #expect(ChapterContentCachePolicy.text.persistsToDisk)
    }

    @Test func progressRepairChecksOnlyProgressStructure() {
        let validProgress = ReadingProgressEntry(
            bookID: "src::https://example.com/book/123",
            bookTitle: "测试作品",
            author: "作者",
            coverURL: "",
            coverLocalPath: "",
            chapterURL: "https://example.com/chapter/456",
            chapterTitle: "第10集",
            offset: 120,
            createdAt: .distantPast,
            updatedAt: .distantPast,
            isInBookshelf: true
        )
        #expect(!ReadingDataHealth.needsProgressRepair(validProgress))

        let brokenRootProgress = ReadingProgressEntry(
            bookID: "src::https://example.com/book/123",
            bookTitle: "测试作品",
            author: "作者",
            coverURL: "",
            coverLocalPath: "",
            chapterURL: "https://example.com/book/123",
            chapterTitle: "测试作品",
            offset: 0,
            createdAt: .distantPast,
            updatedAt: .distantPast,
            isInBookshelf: true
        )
        #expect(ReadingDataHealth.needsProgressRepair(brokenRootProgress))
    }
}
