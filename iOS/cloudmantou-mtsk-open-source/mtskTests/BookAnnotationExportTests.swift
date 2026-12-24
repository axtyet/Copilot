import Foundation
import Testing
import UniformTypeIdentifiers
@testable import mtsk

@Suite("划线与笔记导出")
struct BookAnnotationExportTests {
    @Test func emptyEntriesDoNotCreateDocument() {
        let document = BookExportService.makeAnnotationDocument(bookTitle: "书", author: nil, entries: [])
        #expect(document == nil)
    }

    @Test func equivalentOnlineAndLocalAnnotationsProduceIdenticalFiles() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let title = " 山/海:卷一 "
        let author = " 作者 "
        let quote = "首行\r\n次行📚"
        func entry(bookID: String, sourceID: String, chapterURL: String) -> BookAnnotationEntry {
            BookAnnotationEntry(
                bookID: bookID, sourceID: sourceID, chapterURL: chapterURL, chapterTitle: "序",
                utf16Location: 12, utf16Length: quote.utf16.count, quoteText: quote, noteText: " 读后感\n第二行 "
            )
        }
        let online = entry(bookID: "online", sourceID: "source", chapterURL: "https://example.org/1")
        let local = entry(bookID: "local", sourceID: "", chapterURL: "chapter1.xhtml")
        let onlineFile = try #require(BookExportService.makeAnnotationDocument(
            bookTitle: title, author: author, entries: [online], generatedAt: date
        ))
        let localFile = try #require(BookExportService.makeAnnotationDocument(
            bookTitle: title, author: author, entries: [local], generatedAt: date
        ))
        let expected = BookAnnotationExportFormatter.markdown(
            bookTitle: title, author: author, entries: [online], generatedAt: date
        )
        let expectedData = try #require(expected.data(using: .utf8))
        #expect(onlineFile.data == expectedData)
        #expect(localFile.data == onlineFile.data)
        #expect(expected.hasPrefix("# 山/海:卷一 · 划线与笔记\n\n**作者：** 作者\n**共 1 条**"))
        #expect(expected.hasSuffix("\n\n## 序\n\n> 首行\n> 次行📚\n\n读后感\n第二行\n"))
        #expect(onlineFile.suggestedFilename == "《山-海-卷一》划线与笔记.md")
        #expect(localFile.suggestedFilename == onlineFile.suggestedFilename)
        #expect(onlineFile.contentType == (UTType(filenameExtension: "md") ?? .plainText))
        #expect(localFile.contentType == onlineFile.contentType)
    }

    @Test func preservesOrderAndGroupsAdjacentEntriesByChapter() throws {
        let entries = [
            BookAnnotationEntry(bookID: "a", chapterIndex: 0, utf16Location: 0, utf16Length: 1,
                                quoteText: "甲", noteText: " \n "),
            BookAnnotationEntry(bookID: "a", chapterIndex: 0, utf16Location: 2, utf16Length: 1,
                                quoteText: "乙", noteText: "批注"),
            BookAnnotationEntry(bookID: "a", chapterTitle: "尾声", chapterIndex: 1,
                                utf16Location: 0, utf16Length: 1, quoteText: "丙")
        ]
        let document = try #require(BookExportService.makeAnnotationDocument(
            bookTitle: " \n ", author: nil, entries: entries
        ))
        let text = try #require(String(data: document.data, encoding: .utf8))
        #expect(document.suggestedFilename == "《未命名书籍》划线与笔记.md")
        #expect(text.hasPrefix("# 未命名书籍 · 划线与笔记\n\n**共 3 条**"))
        #expect(text.hasSuffix("\n\n## 第 1 章\n\n> 甲\n\n> 乙\n\n批注\n\n## 尾声\n\n> 丙\n"))
    }

    @Test func singleEntryExportContainsOnlyTargetEntry() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let first = BookAnnotationEntry(
            id: "note-1", bookID: "book-1", sourceID: "src-1",
            chapterURL: "https://example.org/c1", chapterTitle: "第一章 风起", chapterIndex: 0,
            utf16Location: 4, utf16Length: 8,
            quoteText: "标记甲：山雨欲来", noteText: "独有批注甲"
        )
        let second = BookAnnotationEntry(
            id: "note-2", bookID: "book-1", sourceID: "src-1",
            chapterURL: "https://example.org/c2", chapterTitle: "第二章 归途", chapterIndex: 1,
            utf16Location: 10, utf16Length: 8,
            quoteText: "标记乙：江水东流", noteText: "独有批注乙"
        )

        let singleDoc = try #require(BookExportService.makeAnnotationDocument(
            bookTitle: "红笺记", author: "墨客", entries: [first], generatedAt: date
        ))
        let singleMarkdown = try #require(String(data: singleDoc.data, encoding: .utf8))
        #expect(singleMarkdown.contains("**共 1 条**"))
        #expect(singleMarkdown.contains("标记甲：山雨欲来"))
        #expect(singleMarkdown.contains("独有批注甲"))
        #expect(!singleMarkdown.contains("标记乙：江水东流"))
        #expect(!singleMarkdown.contains("独有批注乙"))

        let allDoc = try #require(BookExportService.makeAnnotationDocument(
            bookTitle: "红笺记", author: "墨客", entries: [first, second], generatedAt: date
        ))
        let allMarkdown = try #require(String(data: allDoc.data, encoding: .utf8))
        #expect(allMarkdown.contains("**共 2 条**"))
        #expect(allMarkdown.contains("标记甲：山雨欲来"))
        #expect(allMarkdown.contains("独有批注甲"))
        #expect(allMarkdown.contains("标记乙：江水东流"))
        #expect(allMarkdown.contains("独有批注乙"))
    }

    @Test func multilineChineseQuoteAndNotePreserveLineBreaks() throws {
        let date = Date(timeIntervalSince1970: 1_700_000_000)
        let entry = BookAnnotationEntry(
            id: "note-cn", bookID: "book-cn", sourceID: "local",
            chapterURL: "chapter-3.xhtml", chapterTitle: "第三章 · 江南烟雨", chapterIndex: 2,
            utf16Location: 0, utf16Length: 24,
            quoteText: "暮春三月，江南草长。\r\n杂花生树，群莺乱飞。\n风烟俱净。",
            noteText: "第一段读后感：意境清远。\n第二段补充：前后呼应「山海」意象。\n第三段保留空行后的收束。"
        )
        let doc = try #require(BookExportService.makeAnnotationDocument(
            bookTitle: "江南札记", author: "青衫", entries: [entry], generatedAt: date
        ))
        let text = try #require(String(data: doc.data, encoding: .utf8))
        #expect(text.contains("# 江南札记 · 划线与笔记"))
        #expect(text.contains("**作者：** 青衫"))
        #expect(text.contains("**共 1 条**"))
        #expect(text.contains("## 第三章 · 江南烟雨\n\n> 暮春三月，江南草长。\n> 杂花生树，群莺乱飞。\n> 风烟俱净。\n\n第一段读后感：意境清远。\n第二段补充：前后呼应「山海」意象。\n第三段保留空行后的收束。\n"))
    }
}
