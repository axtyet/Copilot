//
//  BookExportService.swift
//  mtsk
//
//  Created by Codex on 2026/5/10.
//

import Foundation
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum ReaderExportFormat: String, CaseIterable, Identifiable {
    case txt
    case epub

    var id: String { rawValue }

    var title: String {
        switch self {
        case .txt:
            return "TXT"
        case .epub:
            return "EPUB"
        }
    }

    var fileExtension: String {
        switch self {
        case .txt:
            return "txt"
        case .epub:
            return "epub"
        }
    }

    var contentType: UTType {
        switch self {
        case .txt:
            return .plainText
        case .epub:
            return UTType(filenameExtension: "epub") ?? .data
        }
    }
}

struct ReaderExportDocument: FileDocument {
    static var readableContentTypes: [UTType] {
        [.plainText, UTType(filenameExtension: "epub") ?? .data]
    }

    let data: Data
    let suggestedFilename: String
    let contentType: UTType

    init(data: Data, suggestedFilename: String, contentType: UTType) {
        self.data = data
        self.suggestedFilename = suggestedFilename
        self.contentType = contentType
    }

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else {
            throw ReaderError.storageFailure("导出文件为空。")
        }
        self.data = data
        self.suggestedFilename = configuration.file.filename ?? "reader-export.txt"
        self.contentType = Self.readableContentTypes.first ?? .data
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: data)
    }
}

struct BookExportChapter: Hashable {
    let title: String
    let content: String
}

struct BookExportArchiveEntry: Hashable {
    let filename: String
    let data: Data
}

enum BookExportService {
    /// 笔记按传入顺序导出。空列表由阅读页面提示，不创建空文件。
    static func makeAnnotationDocument(
        bookTitle: String,
        author: String?,
        entries: [BookAnnotationEntry],
        generatedAt: Date = Date()
    ) -> ReaderExportDocument? {
        guard !entries.isEmpty else { return nil }
        let markdown = BookAnnotationExportFormatter.markdown(
            bookTitle: bookTitle, author: author, entries: entries, generatedAt: generatedAt
        )
        return ReaderExportDocument(
            data: Data(markdown.utf8),
            suggestedFilename: BookAnnotationExportFormatter.suggestedFilename(bookTitle: bookTitle),
            contentType: UTType(filenameExtension: "md") ?? .plainText
        )
    }

    static func makeDocument(
        format: ReaderExportFormat,
        bookTitle: String,
        author: String?,
        chapterTitle: String,
        content: String,
        coverData: Data? = nil,
        coverMediaType: String? = nil
    ) -> ReaderExportDocument {
        makeDocument(
            format: format,
            bookTitle: bookTitle,
            author: author,
            chapters: [
                BookExportChapter(title: chapterTitle, content: content)
            ],
            coverData: coverData,
            coverMediaType: coverMediaType
        )
    }

    static func makeDocument(
        format: ReaderExportFormat,
        bookTitle: String,
        author: String?,
        chapters: [BookExportChapter],
        coverData: Data? = nil,
        coverMediaType: String? = nil
    ) -> ReaderExportDocument {
        let title = cleanTitle(bookTitle, fallback: "未命名书籍")
        let exportChapters = chapters.isEmpty
            ? [BookExportChapter(title: "未命名章节", content: "")]
            : chapters
        let baseName = safeFileName(title)
        let data: Data

        switch format {
        case .txt:
            data = makeTXT(bookTitle: title, author: author, chapters: exportChapters)
        case .epub:
            data = makeEPUB(
                bookTitle: title,
                author: author,
                chapters: exportChapters,
                coverData: coverData,
                coverMediaType: coverMediaType
            )
        }

        return ReaderExportDocument(
            data: data,
            suggestedFilename: "\(baseName).\(format.fileExtension)",
            contentType: format.contentType
        )
    }

    static func makeArchive(
        entries: [BookExportArchiveEntry],
        suggestedFilename: String
    ) -> ReaderExportDocument {
        var usedNames = Set<String>()
        let zipEntries = entries.enumerated().map { index, entry in
            let fileName = uniqueArchiveName(
                preferredName: entry.filename,
                fallbackName: "book-\(index + 1).txt",
                usedNames: &usedNames
            )
            return StoredZip.Entry(name: fileName, data: entry.data)
        }
        return ReaderExportDocument(
            data: StoredZip.make(entries: zipEntries),
            suggestedFilename: safeFileName(suggestedFilename.replacingOccurrences(of: ".zip", with: "")) + ".zip",
            contentType: UTType(filenameExtension: "zip") ?? .data
        )
    }

    private static func makeTXT(
        bookTitle: String,
        author: String?,
        chapters: [BookExportChapter]
    ) -> Data {
        var lines = [bookTitle]
        if let author = author?.trimmingCharacters(in: .whitespacesAndNewlines), !author.isEmpty {
            lines.append("作者：\(author)")
        }
        lines.append("")
        for chapter in chapters {
            lines.append(cleanTitle(chapter.title, fallback: "未命名章节"))
            lines.append("")
            lines.append(chapter.content)
            lines.append("")
        }
        return lines.joined(separator: "\n").data(using: .utf8) ?? Data()
    }

    private static func makeEPUB(
        bookTitle: String,
        author: String?,
        chapters: [BookExportChapter],
        coverData: Data?,
        coverMediaType: String?
    ) -> Data {
        let safeTitle = escapeXML(bookTitle)
        let safeAuthor = escapeXML(author?.trimmingCharacters(in: .whitespacesAndNewlines).nonEmpty ?? "未知作者")
        let packageID = UUID().uuidString
        // 使用实际图片格式，错误页或伪造的 Content-Type 不能进入 EPUB 清单。
        let cover = normalizedCover(coverData)
        let resolvedCoverMediaType = cover?.mediaType ?? "image/png"
        let coverExtension = cover?.fileExtension ?? "png"
        let coverManifest = cover == nil
            ? ""
            : #"    <item id="cover-image" href="cover.\#(coverExtension)" media-type="\#(resolvedCoverMediaType)"/>"#
        let coverMeta = cover == nil
            ? ""
            : #"    <meta name="cover" content="cover-image"/>"#
        let manifestItems = chapters.enumerated()
            .map { index, _ in
                #"    <item id="chapter\#(index + 1)" href="chapter\#(index + 1).xhtml" media-type="application/xhtml+xml"/>"#
            }
            .joined(separator: "\n")
        let spineItems = chapters.indices
            .map { #"    <itemref idref="chapter\#($0 + 1)"/>"# }
            .joined(separator: "\n")
        let navPoints = chapters.enumerated()
            .map { index, chapter in
                let safeChapter = escapeXML(cleanTitle(chapter.title, fallback: "未命名章节"))
                return """
                    <navPoint id="chapter\(index + 1)" playOrder="\(index + 1)">
                      <navLabel><text>\(safeChapter)</text></navLabel>
                      <content src="chapter\(index + 1).xhtml"/>
                    </navPoint>
                """
            }
            .joined(separator: "\n")

        var entries = [
            StoredZip.Entry(name: "mimetype", data: Data("application/epub+zip".utf8)),
            StoredZip.Entry(
                name: "META-INF/container.xml",
                data: Data("""
                <?xml version="1.0" encoding="UTF-8"?>
                <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container">
                  <rootfiles>
                    <rootfile full-path="OEBPS/content.opf" media-type="application/oebps-package+xml"/>
                  </rootfiles>
                </container>
                """.utf8)
            ),
            StoredZip.Entry(
                name: "OEBPS/content.opf",
                data: Data("""
                <?xml version="1.0" encoding="UTF-8"?>
                <package xmlns="http://www.idpf.org/2007/opf" unique-identifier="book-id" version="2.0">
                  <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
                    <dc:identifier id="book-id">urn:uuid:\(packageID)</dc:identifier>
                    <dc:title>\(safeTitle)</dc:title>
                    <dc:creator>\(safeAuthor)</dc:creator>
                    <dc:language>zh-CN</dc:language>
                \(coverMeta)
                  </metadata>
                  <manifest>
                    <item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/>
                \(coverManifest)
                \(manifestItems)
                  </manifest>
                  <spine toc="ncx">
                \(spineItems)
                  </spine>
                </package>
                """.utf8)
            ),
            StoredZip.Entry(
                name: "OEBPS/toc.ncx",
                data: Data("""
                <?xml version="1.0" encoding="UTF-8"?>
                <ncx xmlns="http://www.daisy.org/z3986/2005/ncx/" version="2005-1">
                  <head><meta name="dtb:uid" content="urn:uuid:\(packageID)"/></head>
                  <docTitle><text>\(safeTitle)</text></docTitle>
                  <navMap>
                \(navPoints)
                  </navMap>
                </ncx>
                """.utf8)
            )
        ]
        if let cover {
            entries.append(
                StoredZip.Entry(
                    name: "OEBPS/cover.\(coverExtension)",
                    data: cover.data
                )
            )
        }
        for (index, chapter) in chapters.enumerated() {
            let safeChapter = escapeXML(cleanTitle(chapter.title, fallback: "未命名章节"))
            let paragraphs = chapter.content
                .components(separatedBy: .newlines)
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty }
                .map { "<p>\(escapeXML($0))</p>" }
                .joined(separator: "\n")
            entries.append(
                StoredZip.Entry(
                    name: "OEBPS/chapter\(index + 1).xhtml",
                    data: Data("""
                    <?xml version="1.0" encoding="UTF-8"?>
                    <!DOCTYPE html PUBLIC "-//W3C//DTD XHTML 1.1//EN" "http://www.w3.org/TR/xhtml11/DTD/xhtml11.dtd">
                    <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="zh-CN">
                      <head>
                        <title>\(safeChapter)</title>
                        <meta http-equiv="Content-Type" content="text/html; charset=utf-8"/>
                        <style type="text/css">body { line-height: 1.8; } p { margin: 0 0 1em; text-indent: 2em; }</style>
                      </head>
                      <body>
                        <h1>\(safeChapter)</h1>
                        \(paragraphs)
                      </body>
                    </html>
                    """.utf8)
                )
            )
        }
        return StoredZip.make(entries: entries)
    }

    private static func cleanTitle(_ value: String, fallback: String) -> String {
        let trimmed = xmlCharacters(value).trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }

    private static func safeFileName(_ value: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\?%*|\"<>:")
        let pieces = value.components(separatedBy: invalid).joined(separator: "-")
        let trimmed = pieces.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "reader-export" : String(trimmed.prefix(80))
    }

    private static func uniqueArchiveName(
        preferredName: String,
        fallbackName: String,
        usedNames: inout Set<String>
    ) -> String {
        let trimmed = preferredName.trimmingCharacters(in: .whitespacesAndNewlines)
        let candidate = trimmed.isEmpty ? fallbackName : trimmed
        let parts = candidate.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        let base: String
        let ext: String
        if parts.count > 1, let last = parts.last, !last.isEmpty {
            ext = last
            base = parts.dropLast().joined(separator: ".").nonEmpty ?? "book"
        } else {
            base = candidate.nonEmpty ?? "book"
            ext = "txt"
        }
        let safeBase = safeFileName(base)
        var name = "\(safeBase).\(ext)"
        var suffix = 2
        while usedNames.contains(name) {
            name = "\(safeBase)-\(suffix).\(ext)"
            suffix += 1
        }
        usedNames.insert(name)
        return name
    }

    private static func escapeXML(_ value: String) -> String {
        xmlCharacters(value)
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    /// XML 1.0 Char 规则；保留换行、制表符和非 BMP 字符。
    private static func xmlCharacters(_ value: String) -> String {
        String(String.UnicodeScalarView(value.unicodeScalars.filter {
            let scalar = $0.value
            return scalar == 0x09 || scalar == 0x0A || scalar == 0x0D
                || (0x20...0xD7FF).contains(scalar)
                || (0xE000...0xFFFD).contains(scalar)
                || (0x10000...0x10FFFF).contains(scalar)
        }))
    }

    private static func normalizedCover(_ data: Data?) -> (data: Data, mediaType: String, fileExtension: String)? {
        guard let data, !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let type = CGImageSourceGetType(source) as String? else { return nil }
        switch type {
        case UTType.png.identifier: return (data, "image/png", "png")
        case UTType.jpeg.identifier: return (data, "image/jpeg", "jpg")
        case UTType.gif.identifier: return (data, "image/gif", "gif")
        default:
            // EPUB 2 的非核心图片格式先转成 PNG，保留可解码的 WebP/HEIF 封面。
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, UTType.png.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(destination, image, nil)
            guard CGImageDestinationFinalize(destination) else { return nil }
            return (output as Data, "image/png", "png")
        }
    }
}

private enum StoredZip {
    struct Entry {
        let name: String
        let data: Data
    }

    private struct CentralDirectoryEntry {
        let name: String
        let crc: UInt32
        let size: UInt32
        let localHeaderOffset: UInt32
        let flags: UInt16
    }

    static func make(entries: [Entry]) -> Data {
        var output = Data()
        var centralEntries: [CentralDirectoryEntry] = []

        for entry in entries {
            let nameData = Data(entry.name.utf8)
            let crc = CRC32.checksum(entry.data)
            let offset = UInt32(output.count)
            let flags: UInt16 = nameData.contains(where: { $0 >= 0x80 }) ? 0x0800 : 0

            output.appendUInt32LE(0x04034b50)
            output.appendUInt16LE(20)
            output.appendUInt16LE(flags)
            output.appendUInt16LE(0)
            output.appendUInt16LE(0)
            output.appendUInt16LE(0)
            output.appendUInt32LE(crc)
            output.appendUInt32LE(UInt32(entry.data.count))
            output.appendUInt32LE(UInt32(entry.data.count))
            output.appendUInt16LE(UInt16(nameData.count))
            output.appendUInt16LE(0)
            output.append(nameData)
            output.append(entry.data)

            centralEntries.append(CentralDirectoryEntry(
                name: entry.name,
                crc: crc,
                size: UInt32(entry.data.count),
                localHeaderOffset: offset,
                flags: flags
            ))
        }

        let centralDirectoryOffset = UInt32(output.count)
        for entry in centralEntries {
            let nameData = Data(entry.name.utf8)
            output.appendUInt32LE(0x02014b50)
            output.appendUInt16LE(20)
            output.appendUInt16LE(20)
            output.appendUInt16LE(entry.flags)
            output.appendUInt16LE(0)
            output.appendUInt16LE(0)
            output.appendUInt16LE(0)
            output.appendUInt32LE(entry.crc)
            output.appendUInt32LE(entry.size)
            output.appendUInt32LE(entry.size)
            output.appendUInt16LE(UInt16(nameData.count))
            output.appendUInt16LE(0)
            output.appendUInt16LE(0)
            output.appendUInt16LE(0)
            output.appendUInt16LE(0)
            output.appendUInt32LE(0)
            output.appendUInt32LE(entry.localHeaderOffset)
            output.append(nameData)
        }

        let centralDirectorySize = UInt32(output.count) - centralDirectoryOffset
        output.appendUInt32LE(0x06054b50)
        output.appendUInt16LE(0)
        output.appendUInt16LE(0)
        output.appendUInt16LE(UInt16(centralEntries.count))
        output.appendUInt16LE(UInt16(centralEntries.count))
        output.appendUInt32LE(centralDirectorySize)
        output.appendUInt32LE(centralDirectoryOffset)
        output.appendUInt16LE(0)
        return output
    }
}

private enum CRC32 {
    private static let table: [UInt32] = (0..<256).map { value in
        var crc = UInt32(value)
        for _ in 0..<8 {
            if crc & 1 == 1 {
                crc = (crc >> 1) ^ 0xedb88320
            } else {
                crc >>= 1
            }
        }
        return crc
    }

    static func checksum(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xffffffff
        for byte in data {
            let index = Int((crc ^ UInt32(byte)) & 0xff)
            crc = (crc >> 8) ^ table[index]
        }
        return crc ^ 0xffffffff
    }
}

private extension Data {
    mutating func appendUInt16LE(_ value: UInt16) {
        append(UInt8(value & 0xff))
        append(UInt8((value >> 8) & 0xff))
    }

    mutating func appendUInt32LE(_ value: UInt32) {
        append(UInt8(value & 0xff))
        append(UInt8((value >> 8) & 0xff))
        append(UInt8((value >> 16) & 0xff))
        append(UInt8((value >> 24) & 0xff))
    }
}

private extension String {
    var nonEmpty: String? {
        isEmpty ? nil : self
    }
}
