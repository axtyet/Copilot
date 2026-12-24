import Foundation
import XCTest
@testable import mtsk

final class EPUBStructuredElementsTests: XCTestCase {
    private func makeMinimalPNGData() -> Data {
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: 24, height: 24))
        return renderer.pngData { ctx in
            UIColor.systemBlue.setFill()
            ctx.fill(CGRect(x: 0, y: 0, width: 24, height: 24))
        }
    }

    func testExtractsFootnotesTablesAndChapterImagesWhileKeepingSpeechOffsetsAligned() async throws {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("epub-struct-test-\(UUID().uuidString)", isDirectory: true)
        let contentsDir = dir.appendingPathComponent("contents", isDirectory: true)
        let imagesDir = contentsDir.appendingPathComponent("images", isDirectory: true)
        try FileManager.default.createDirectory(at: imagesDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let png = makeMinimalPNGData()
        try png.write(to: imagesDir.appendingPathComponent("fig1.png"))
        try png.write(to: imagesDir.appendingPathComponent("fig2.png"))

        let xhtml = """
        <?xml version="1.0" encoding="utf-8"?>
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops">
        <head><title>测试章</title></head>
        <body>
          <p>正文引用了一个注释<a epub:type="noteref" href="#fn1">[1]</a>。</p>
          <table>
            <caption>版本对比</caption>
            <thead><tr><th rowspan="2">引擎</th><th colspan="2">特性</th></tr>
            <tr><th>名称</th><th>版本</th></tr></thead>
            <tbody>
              <tr><td id="engine">CoreText</td><td>原生态排版</td></tr>
              <tr><td>PDFKit</td><td>切白边与重排</td></tr>
            </tbody>
          </table>
          <p><img src="images/fig1.png" alt="插图一"/></p>
          <p><img src="images/fig2.png" alt="插图二"/></p>
          <aside id="fn1" epub:type="footnote" hidden="hidden">这是第一条详细脚注说明。</aside>
        </body>
        </html>
        """
        try Data(xhtml.utf8).write(to: contentsDir.appendingPathComponent("ch1.xhtml"))

        let book = LocalBook(
            id: "epub-struct-book",
            title: "精排测试",
            author: "Tester",
            format: .epub,
            chapters: [.init(path: "ch1.xhtml", title: "测试章")],
            navigation: [.init(path: "ch1.xhtml", title: "测试章")],
            coverPath: nil,
            importedAt: Date()
        )
        let reader = LocalBookPublicationReader(book: book, directoryURL: dir)
        let uncachedSpeech = try await reader.speechText(at: 0)
        let chapter = try await reader.chapter(at: 0)

        // 1. Footnote extracted and linked with local-footnote action
        XCTAssertEqual(chapter.footnotes.count, 1)
        let note = try XCTUnwrap(chapter.footnotes.values.first)
        XCTAssertEqual(note.title, "[1]")
        XCTAssertEqual(note.body, "这是第一条详细脚注说明。")
        XCTAssertFalse(note.canNavigate)
        XCTAssertFalse(uncachedSpeech.contains("这是第一条详细脚注说明。"))
        XCTAssertTrue(chapter.mediaHTML.contains("local-footnote:\(note.id)"))

        // 2. Table extracted with caption, headers, and rows
        XCTAssertEqual(chapter.tables.count, 1)
        let table = try XCTUnwrap(chapter.tables.values.first)
        XCTAssertEqual(table.caption, "版本对比")
        XCTAssertEqual(table.headers, ["引擎", "特性 / 名称", "特性 / 版本"])
        XCTAssertEqual(table.rows.count, 2)
        XCTAssertEqual(table.rows[0], ["CoreText", "原生态排版"])
        XCTAssertTrue(chapter.mediaHTML.contains("local-table:\(table.id)"))
        XCTAssertEqual(chapter.anchors["engine"], (chapter.text as NSString).range(of: "CoreText").location)
        XCTAssertTrue(uncachedSpeech.contains("CoreText"))
        XCTAssertTrue(uncachedSpeech.contains("原生态排版"))

        // 3. Chapter images collected for gallery preview
        XCTAssertEqual(chapter.chapterImages.map(\.path), ["images/fig1.png", "images/fig2.png"])
        XCTAssertEqual(chapter.chapterImages.map(\.alt), ["插图一", "插图二"])

        // 4. Speech text stays aligned with display text (same UTF-16 length)
        let speechText = try await reader.speechText(at: 0)
        XCTAssertEqual(speechText.utf16.count, chapter.text.utf16.count)
        XCTAssertEqual(uncachedSpeech, speechText)
    }

    func testNativeEPUBOffersOriginalControlsForLocalAudioAndVideo() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let contents = dir.appendingPathComponent("contents", isDirectory: true)
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        for file in ["voice.mp3", "clip.mp4"] {
            try Data([1]).write(to: contents.appendingPathComponent(file))
        }
        let html = """
        <p>片头</p>
        <audio src='voice.mp3'></audio>
        <video><source src='clip.mp4'/></video>
        <audio src='missing.mp3'>音频说明</audio>
        <video src='https://example.invalid/movie.mp4'>视频说明</video>
        <p id='end'>片尾</p>
        """
        try Data(html.utf8).write(to: contents.appendingPathComponent("media.xhtml"))
        let book = LocalBook(id: "media", title: "Media", author: "", format: .epub,
                             chapters: [.init(path: "media.xhtml", title: "Media")], navigation: [], coverPath: nil, importedAt: Date())

        let reader = LocalBookPublicationReader(book: book, directoryURL: dir)
        let speech = try await reader.speechText(at: 0)
        let chapter = try await reader.chapter(at: 0)
        let media = ReaderInlineMedia.attachments(in: chapter.mediaHTML)
        XCTAssertEqual(media.map(\.action), ["local-epub-media", "local-epub-media"])
        XCTAssertEqual(chapter.anchors["end"], (chapter.text as NSString).range(of: "片尾").location)
        XCTAssertTrue(chapter.text.contains("音频说明"))
        XCTAssertTrue(chapter.text.contains("视频说明"))
        XCTAssertEqual(chapter.speechText, speech)
        XCTAssertEqual(chapter.text.utf16.count, speech.utf16.count)
    }

    func testExplicitNoterefResolvesANoteInAnotherXHTMLFile() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let contents = dir.appendingPathComponent("contents")
        try FileManager.default.createDirectory(at: contents, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try Data("<p>甲<a role='doc-noteref' href='notes.xhtml#fn'>①</a></p>".utf8)
            .write(to: contents.appendingPathComponent("ch.xhtml"))
        try Data("<section hidden><aside id='fn' epub:type='footnote'>独立文件里的注释</aside></section>".utf8)
            .write(to: contents.appendingPathComponent("notes.xhtml"))
        let book = LocalBook(id: "notes", title: "Test", author: "", format: .epub,
                             chapters: [.init(path: "ch.xhtml", title: "一")], navigation: [], coverPath: nil, importedAt: Date())
        let reader = LocalBookPublicationReader(book: book, directoryURL: dir)
        let chapter = try await reader.chapter(at: 0)
        let note = try XCTUnwrap(chapter.footnotes.values.first)
        XCTAssertTrue(ReaderInlineMedia.attachments(in: chapter.mediaHTML).contains { $0.action == "local-footnote:" + note.id })
        let resolved = try await reader.resolveFootnote(note)
        XCTAssertEqual(resolved?.body, "独立文件里的注释")
        XCTAssertEqual(resolved?.canNavigate, false)
        XCTAssertEqual(resolved?.targetPath, "notes.xhtml#fn")
    }
}
