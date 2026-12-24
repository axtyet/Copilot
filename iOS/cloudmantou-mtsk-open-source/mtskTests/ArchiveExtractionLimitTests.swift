import Foundation
import Testing
import zlib
#if canImport(LibArchiveKit)
import LibArchiveKit
#endif
@testable import mtsk

/// Archives reached from book-source JavaScript are untrusted: decoding must
/// stop at `ArchiveManager.Limits` no matter what the archive headers claim.
@Suite(.serialized)
struct ArchiveExtractionLimitTests {
    private let tightLimits = ArchiveManager.Limits(
        maximumBytes: 256 * 1024,
        maximumEntryBytes: 128 * 1024,
        maximumEntries: 8
    )
    /// Inflates to 32x the per-entry cap from a couple of KiB on disk.
    private let bombContent = Data(repeating: 0x41, count: 4 * 1024 * 1024)
    #if canImport(LibArchiveKit)
    private var libArchiveLimits: LibArchiveLimits {
        LibArchiveLimits(
            maximumBytes: tightLimits.maximumBytes,
            maximumEntryBytes: tightLimits.maximumEntryBytes,
            maximumEntries: tightLimits.maximumEntries
        )
    }
    #endif

    @Test func zipBombEntryIsRejectedWithoutFallbackOrLeftovers() throws {
        let archiveURL = try writeArchive(
            Self.makeZip(entries: [ZipEntry(name: "bomb.txt", content: bombContent)])
        )
        defer { try? FileManager.default.removeItem(at: archiveURL) }
        let manager = ArchiveManager(limits: tightLimits)

        #expect(manager.getZipByteArrayContent(path: archiveURL.path, entryName: "bomb.txt") == nil)
        #expect(manager.getZipStringContent(path: archiveURL.path).isEmpty)
        #expect(manager.unzipFile(path: archiveURL.path).isEmpty)
        #expect(try leftoverExtractionDirectories(for: archiveURL).isEmpty)
    }

    @Test func zipEntryLyingAboutItsSizeIsCappedByDecodedBytes() throws {
        let archiveData = Self.makeZip(
            entries: [ZipEntry(name: "small.txt", content: bombContent, declaredSize: 16)]
        )
        let archive = try #require(ZIPArchive(data: archiveData))

        #expect(throws: ArchiveLimitExceeded.self) {
            _ = try archive.extractData(at: 0, maximumBytes: tightLimits.maximumEntryBytes)
        }

        let archiveURL = try writeArchive(archiveData)
        defer { try? FileManager.default.removeItem(at: archiveURL) }
        let manager = ArchiveManager(limits: tightLimits)
        #expect(manager.getZipByteArrayContent(path: archiveURL.path, entryName: "small.txt") == nil)
        #expect(manager.unzipFile(path: archiveURL.path).isEmpty)
    }

    @Test func archiveEntryCountIsCapped() throws {
        let entries = (0..<20).map { ZipEntry(name: "part\($0).txt", content: Data("p\($0)".utf8)) }
        let archiveURL = try writeArchive(Self.makeZip(entries: entries))
        defer { try? FileManager.default.removeItem(at: archiveURL) }
        let manager = ArchiveManager(limits: tightLimits)

        #expect(manager.getZipStringContent(path: archiveURL.path).isEmpty)
        #expect(manager.unzipFile(path: archiveURL.path).isEmpty)
        #expect(try leftoverExtractionDirectories(for: archiveURL).isEmpty)
    }

    @Test func archivesWithinLimitsStillExtract() throws {
        let archiveURL = try writeArchive(Self.makeZip(entries: [
            ZipEntry(name: "chapter.txt", content: Data("正文内容".utf8)),
            ZipEntry(name: "notes.txt", content: Data(repeating: 0x42, count: 64 * 1024))
        ]))
        defer { try? FileManager.default.removeItem(at: archiveURL) }
        let manager = ArchiveManager(limits: tightLimits)

        #expect(manager.getZipStringContent(path: archiveURL.path, entryName: "chapter.txt") == "正文内容")
        let directory = manager.unzipFile(path: archiveURL.path)
        defer { if !directory.isEmpty { try? FileManager.default.removeItem(atPath: directory) } }
        #expect(!directory.isEmpty)
        let extracted = try String(
            contentsOf: URL(fileURLWithPath: directory).appendingPathComponent("chapter.txt"),
            encoding: .utf8
        )
        #expect(extracted == "正文内容")
    }

    @Test func libArchiveReaderEnforcesLimitsOnDecodedBytes() throws {
        #if canImport(LibArchiveKit)
        let archiveURL = try writeArchive(
            Self.makeZip(entries: [ZipEntry(name: "bomb.txt", content: bombContent)])
        )
        defer { try? FileManager.default.removeItem(at: archiveURL) }
        let limits = LibArchiveLimits(
            maximumBytes: tightLimits.maximumBytes,
            maximumEntryBytes: tightLimits.maximumEntryBytes,
            maximumEntries: tightLimits.maximumEntries
        )

        do {
            _ = try LibArchiveReader.shared.readEntries(archivePath: archiveURL.path, limits: limits)
            Issue.record("Expected limitExceeded from readEntries")
        } catch let error as LibArchiveError {
            guard case .limitExceeded = error else {
                Issue.record("Expected limitExceeded, got \(error)")
                return
            }
        }

        let destination = FileManager.default.temporaryDirectory
            .appendingPathComponent("mtsk-archive-limit-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: destination) }
        #expect(throws: LibArchiveError.self) {
            try LibArchiveReader.shared.extract(archivePath: archiveURL.path, to: destination, limits: limits)
        }
        #expect(try LibArchiveReader.shared.readEntries(archivePath: archiveURL.path).first?.data.count == bombContent.count)
        #else
        Issue.record("LibArchiveKit package is not linked")
        #endif
    }

    /// 7Z decodes through libarchive alone, LZMA2 and BZip2 included. Each
    /// archive declares 16 bytes for an entry that inflates to `bombContent`,
    /// with `bombContent`'s CRC. libarchive decodes into a fixed 64 KiB buffer
    /// and hands back no more than the declared size, then rejects the entry:
    /// its CRC fails, or the BZip2 stream outlasts the size. Reaching that
    /// verdict costs decode time (the rest of the packed stream), not memory.
    @Test(arguments: SevenZipBomb.allCases)
    func sevenZipEntryLyingAboutItsSizeIsRejected(_ bomb: SevenZipBomb) throws {
        #if canImport(LibArchiveKit)
        let archiveURL = try writeArchive(try sevenZipBombArchive(bomb, declaredSize: 16), pathExtension: "7z")
        defer { try? FileManager.default.removeItem(at: archiveURL) }

        // Under the 128 KiB entry cap this is a read failure, not
        // limitExceeded, so libarchive handed back less than the cap.
        for limits in [nil, libArchiveLimits] {
            let error = #expect(throws: LibArchiveError.self) {
                _ = try LibArchiveReader.shared.readEntries(archivePath: archiveURL.path, limits: limits)
            }
            if case .readFailed? = error { continue }
            Issue.record("Expected a read failure, got \(String(describing: error))")
        }

        let manager = ArchiveManager(limits: tightLimits)
        #expect(manager.get7zStringContent(path: archiveURL.path, entryName: "chapter.txt").isEmpty)
        #expect(manager.get7zStringContent(path: archiveURL.path, entryName: "nonexistent").isEmpty)
        #expect(manager.un7zFile(path: archiveURL.path).isEmpty)
        #expect(try leftoverExtractionDirectories(for: archiveURL).isEmpty)
        #else
        Issue.record("LibArchiveKit package is not linked")
        #endif
    }

    /// Declaring their real size, the same bombs decode in full without
    /// limits, which shows libarchive has each codec, and trip the entry cap
    /// with them.
    @Test(arguments: SevenZipBomb.allCases)
    func sevenZipBombIsCappedByDecodedBytes(_ bomb: SevenZipBomb) throws {
        #if canImport(LibArchiveKit)
        let archiveURL = try writeArchive(try sevenZipBombArchive(bomb), pathExtension: "7z")
        defer { try? FileManager.default.removeItem(at: archiveURL) }

        let entries = try LibArchiveReader.shared.readEntries(archivePath: archiveURL.path)
        #expect(entries.map(\.name) == ["chapter.txt"])
        #expect(entries.first?.data == bombContent)
        #expect(throws: LibArchiveError.limitExceeded("Archive exceeds extraction limits")) {
            _ = try LibArchiveReader.shared.readEntries(archivePath: archiveURL.path, limits: libArchiveLimits)
        }

        let manager = ArchiveManager(limits: tightLimits)
        #expect(manager.get7zStringContent(path: archiveURL.path, entryName: "chapter.txt").isEmpty)
        #expect(manager.un7zFile(path: archiveURL.path).isEmpty)
        #expect(try leftoverExtractionDirectories(for: archiveURL).isEmpty)
        #else
        Issue.record("LibArchiveKit package is not linked")
        #endif
    }

    /// libarchive parses an encoded header as it decodes it, within the size
    /// the header declares, so one that inflates far past that is rejected.
    @Test func sevenZipEncodedHeaderLyingAboutItsSizeIsRejected() throws {
        #if canImport(LibArchiveKit)
        let archive = Self.makeSevenZipWithEncodedHeader(
            packedHeader: try #require(Data(base64Encoded: Self.lzma2BombBase64)),
            method: .lzma2,
            declaredSize: 16
        )
        let archiveURL = try writeArchive(archive, pathExtension: "7z")
        defer { try? FileManager.default.removeItem(at: archiveURL) }

        #expect(throws: LibArchiveError.self) {
            _ = try LibArchiveReader.shared.readEntries(archivePath: archiveURL.path, limits: libArchiveLimits)
        }
        let manager = ArchiveManager(limits: tightLimits)
        #expect(manager.get7zStringContent(path: archiveURL.path).isEmpty)
        #expect(manager.un7zFile(path: archiveURL.path).isEmpty)
        #expect(try leftoverExtractionDirectories(for: archiveURL).isEmpty)
        #else
        Issue.record("LibArchiveKit package is not linked")
        #endif
    }

    /// In a solid folder, libarchive decodes a skipped entry into its scratch
    /// buffer to reach the next one. Those bytes are never kept, so no limit
    /// counts them; extracting everything does keep them and trips the cap.
    @Test func sevenZipEntryAfterSkippedSolidEntryStillExtracts() throws {
        let chapter = "7z正文内容"
        let archiveURL = try writeArchive(
            try solidSevenZipArchive(bombThen: Data(chapter.utf8)),
            pathExtension: "7z"
        )
        defer { try? FileManager.default.removeItem(at: archiveURL) }
        let manager = ArchiveManager(limits: tightLimits)

        #expect(manager.get7zStringContent(path: archiveURL.path, entryName: "chapter.txt") == chapter)
        #expect(manager.un7zFile(path: archiveURL.path).isEmpty)
        #expect(try leftoverExtractionDirectories(for: archiveURL).isEmpty)
    }

    /// LZMA2 decodes in libarchive, and an exact declared size must not trip it.
    @Test func sevenZipWithinLimitsStillExtractsThroughLibArchive() throws {
        let text = String(repeating: "正文内容", count: 8 * 1024)
        let content = Data(text.utf8)
        let archiveURL = try writeArchive(
            Self.makeSevenZip(name: "chapter.txt", content: content, packed: Self.storedLZMA2(content), method: .lzma2),
            pathExtension: "7z"
        )
        defer { try? FileManager.default.removeItem(at: archiveURL) }
        let manager = ArchiveManager(limits: tightLimits)

        #expect(manager.get7zStringContent(path: archiveURL.path, entryName: "chapter.txt") == text)
        let directory = manager.un7zFile(path: archiveURL.path)
        defer { if !directory.isEmpty { try? FileManager.default.removeItem(atPath: directory) } }
        #expect(!directory.isEmpty)
        let extracted = try String(
            contentsOf: URL(fileURLWithPath: directory).appendingPathComponent("chapter.txt"),
            encoding: .utf8
        )
        #expect(extracted == text)
    }

    // MARK: - Fixtures

    /// A 7Z compression method as the header names it.
    private struct SevenZipMethod {
        let id: [UInt8]
        var properties: [UInt8] = []

        static let deflate = SevenZipMethod(id: [0x04, 0x01, 0x08])
        static let bzip2 = SevenZipMethod(id: [0x04, 0x02, 0x02])
        /// 8 MiB dictionary, as in `lzma2BombBase64`.
        static let lzma2 = SevenZipMethod(id: [0x21], properties: [0x16])
    }

    enum SevenZipBomb: CaseIterable {
        case deflate, bzip2, lzma2
    }

    /// Raw LZMA2 (`xz --format=raw --lzma2=preset=6`) of `bombContent`.
    private static let lzma2BombBase64 =
        "//8RAWxdACDv+7/+o7Fe5fg/sqomVfhocEFwFQ+N/R5MG4pCtxn0aRhxrmYjiopNL6MN2X+m44wjEVPgWRjFdYrid/i2lH8MasDedElk" +
        "4ulcU7IE2PdEDKtfDW1G6eXDdoi3llestk3haR1v+0uIEGxCy4g/XACP0E6vJiiUcR89jyThcJ6nI1/sKMuF0ZWYin4qkfIndfcZwAaY" +
        "TZj92K/VkA/EJVP49ZE2MQWlsO5vwXBNRwzRkRGqrWAdus6xJxhcWYbpZlJYvul2rFnk5VsFCPnH2q38+1IrdM0eWyBC+d1TPfgpZAk7" +
        "gMsqbN+1O/DEvS5fqg8+S2ZCkBMO/xCT+HF4WfgLzf+VKEYPqfx83vuaMC5WwI+F84OBwGXEJVP49ZE2MQWlsO5vwXBNRwzRkRGqrWAd" +
        "us6xJxhcWYbpZlJYvul2rFnk5VsFCPnH2q38+1IrdM0eWyBC+d1TPfgpZAk7gMsqbN+1O/DEvEgn5lif/xABKwDsc1On/b6ufDEan7eN" +
        "MW5wnqcjX+woy4XRlZiKfiqR8id19xnABphNmP3Yr9WQD8QlU/j1kTYxBaWw7m/BcE1HDNGREaqtYB26zrEnGFxZhulmUli+6XasWeTl" +
        "WwUI+cfarfz7Uit0zR5bIEL53VM9+ClkCTuAyyps37U78MS9Ll+qDz5LZkKQEw7/EJP4cXhZ+AvN/5UoRg+p/Hze+5owLlbAj4Xzg4HA" +
        "ZcQlU/j1kTYxBaWw7m/BcE1HDNGREaqtYB26zrEnGFxZhulmUli+6XasWeTlWwUI+cfarfz7Uit0zR5bIEL53VM9+ClkCTuAyyps37U7" +
        "8MS9Ll+qDz5LZkKQEw7/EJP4cXhZ+AvN/5UoRg+p/Hze+5owLlbAj4Xzg4HAZcQlUQ8/soAB3AAFAEHqpi0AAA=="
    /// `bzip2 -9` of `bombContent`.
    private static let bzip2BombBase64 = "QlpoOTFBWSZTWfcJbEUAICIMAIAEIAAACCAAMMwFSepxAYBQBgHi7kinChIe4S2IoA=="

    /// `bombContent` packed with `bomb`'s method; `declaredSize` defaults to the real size.
    private func sevenZipBombArchive(_ bomb: SevenZipBomb, declaredSize: UInt64? = nil) throws -> Data {
        let method: SevenZipMethod
        let packed: Data
        switch bomb {
        case .deflate:
            method = .deflate
            packed = try (bombContent as NSData).compressed(using: .zlib) as Data
        case .bzip2:
            method = .bzip2
            packed = try #require(Data(base64Encoded: Self.bzip2BombBase64))
        case .lzma2:
            method = .lzma2
            packed = try #require(Data(base64Encoded: Self.lzma2BombBase64))
        }
        return Self.makeSevenZip(
            name: "chapter.txt",
            content: bombContent,
            packed: packed,
            method: method,
            declaredSize: declaredSize
        )
    }

    /// "bomb.bin" (`bombContent`) then "chapter.txt" in one solid LZMA2
    /// folder: the bomb's chunks without their end marker, then `chapter` stored.
    private func solidSevenZipArchive(bombThen chapter: Data) throws -> Data {
        var packed = try #require(Data(base64Encoded: Self.lzma2BombBase64))
        try #require(packed.last == 0x00)
        packed.removeLast()
        packed.append(contentsOf: [0x02, UInt8((chapter.count - 1) >> 8), UInt8((chapter.count - 1) & 0xff)])
        packed.append(chapter)
        packed.append(0x00)
        return Self.makeSevenZip(
            entries: [(name: "bomb.bin", content: bombContent), (name: "chapter.txt", content: chapter)],
            packed: packed,
            method: .lzma2
        )
    }

    private struct ZipEntry {
        let name: String
        let content: Data
        /// Uncompressed size written to the headers; defaults to the real one.
        var declaredSize: UInt32?
    }

    private func writeArchive(_ data: Data, pathExtension: String = "zip") throws -> URL {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mtsk-archive-limit-\(UUID().uuidString)")
            .appendingPathExtension(pathExtension)
        try data.write(to: url, options: .atomic)
        return url
    }

    /// `ArchiveManager` names extraction directories `<uuid>_<archive name>`.
    private func leftoverExtractionDirectories(for archiveURL: URL) throws -> [String] {
        let tempDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("mtsk_archives", isDirectory: true)
        let suffix = "_" + archiveURL.deletingPathExtension().lastPathComponent
        return try FileManager.default.contentsOfDirectory(atPath: tempDirectory.path)
            .filter { $0.hasSuffix(suffix) }
    }

    /// Builds a ZIP with raw-DEFLATE (method 8) entries and real CRC-32s.
    private static func makeZip(entries: [ZipEntry]) -> Data {
        var data = Data()
        var centralDirectory = Data()
        for entry in entries {
            let nameData = Data(entry.name.utf8)
            // NSData's .zlib is raw DEFLATE (RFC 1951), which is what ZIP stores.
            let compressed = (try? (entry.content as NSData).compressed(using: .zlib) as Data) ?? Data()
            let crc = entry.content.withUnsafeBytes { buffer -> UInt32 in
                UInt32(crc32(0, buffer.bindMemory(to: Bytef.self).baseAddress, uInt(buffer.count)))
            }
            let uncompressedSize = entry.declaredSize ?? UInt32(entry.content.count)
            let localHeaderOffset = UInt32(data.count)

            data.appendUInt32LE(0x0403_4b50)
            data.appendUInt16LE(20)
            data.appendUInt16LE(0x0800)
            data.appendUInt16LE(8)
            data.appendUInt16LE(0)
            data.appendUInt16LE(0)
            data.appendUInt32LE(crc)
            data.appendUInt32LE(UInt32(compressed.count))
            data.appendUInt32LE(uncompressedSize)
            data.appendUInt16LE(UInt16(nameData.count))
            data.appendUInt16LE(0)
            data.append(nameData)
            data.append(compressed)

            centralDirectory.appendUInt32LE(0x0201_4b50)
            centralDirectory.appendUInt16LE(20)
            centralDirectory.appendUInt16LE(20)
            centralDirectory.appendUInt16LE(0x0800)
            centralDirectory.appendUInt16LE(8)
            centralDirectory.appendUInt16LE(0)
            centralDirectory.appendUInt16LE(0)
            centralDirectory.appendUInt32LE(crc)
            centralDirectory.appendUInt32LE(UInt32(compressed.count))
            centralDirectory.appendUInt32LE(uncompressedSize)
            centralDirectory.appendUInt16LE(UInt16(nameData.count))
            centralDirectory.appendUInt16LE(0)
            centralDirectory.appendUInt16LE(0)
            centralDirectory.appendUInt16LE(0)
            centralDirectory.appendUInt16LE(0)
            centralDirectory.appendUInt32LE(0)
            centralDirectory.appendUInt32LE(localHeaderOffset)
            centralDirectory.append(nameData)
        }

        let centralDirectoryOffset = UInt32(data.count)
        data.append(centralDirectory)
        data.appendUInt32LE(0x0605_4b50)
        data.appendUInt16LE(0)
        data.appendUInt16LE(0)
        data.appendUInt16LE(UInt16(entries.count))
        data.appendUInt16LE(UInt16(entries.count))
        data.appendUInt32LE(UInt32(centralDirectory.count))
        data.appendUInt32LE(centralDirectoryOffset)
        data.appendUInt16LE(0)
        return data
    }

    /// Builds a 7Z holding one entry, `packed` by `method`, with an
    /// uncompressed header. The CRC always covers `content`; `declaredSize` is
    /// the unpack size written to the header and defaults to the real one.
    private static func makeSevenZip(
        name: String,
        content: Data,
        packed: Data,
        method: SevenZipMethod,
        declaredSize: UInt64? = nil
    ) -> Data {
        makeSevenZip(entries: [(name: name, content: content)], packed: packed, method: method, declaredSize: declaredSize)
    }

    /// Builds a 7Z whose entries share one solid folder, `packed` by `method`.
    private static func makeSevenZip(
        entries: [(name: String, content: Data)],
        packed: Data,
        method: SevenZipMethod,
        declaredSize: UInt64? = nil
    ) -> Data {
        let unpackSize = declaredSize ?? UInt64(entries.reduce(0) { $0 + $1.content.count })
        var header = Data([0x01, 0x04])                            // Header, MainStreamsInfo
        header.append(sevenZipFolder(packSize: packed.count, method: method, unpackSize: unpackSize))
        header.append(0x08)                                         // SubStreamsInfo
        if entries.count > 1 {
            header.append(0x0d)                                     // NumUnPackStream
            header.appendSevenZipNumber(UInt64(entries.count))
            header.append(0x09)                                     // Size, for all streams but the last
            for entry in entries.dropLast() {
                header.appendSevenZipNumber(UInt64(entry.content.count))
            }
        }
        header.append(contentsOf: [0x0a, 0x01])                    // CRC: all defined
        for entry in entries {
            header.appendUInt32LE(checksum(of: entry.content))
        }
        header.append(contentsOf: [0x00, 0x00, 0x05])              // FilesInfo
        header.appendSevenZipNumber(UInt64(entries.count))
        let names = entries.reduce(into: Data()) { names, entry in
            names.append(contentsOf: entry.name.utf16.flatMap { [UInt8($0 & 0xff), UInt8($0 >> 8)] } + [0, 0])
        }
        header.append(0x11)                                         // Name
        header.appendSevenZipNumber(UInt64(names.count + 1))
        header.append(0x00)                                         // names inline
        header.append(names)
        header.append(0x15)                                         // Attributes: all defined, inline
        header.appendSevenZipNumber(UInt64(2 + 4 * entries.count))
        header.append(contentsOf: [0x01, 0x00])
        for _ in entries {
            header.appendUInt32LE(0x81a4_8020)                     // regular file, mode 0644
        }
        header.append(contentsOf: [0x00, 0x00])
        return makeSevenZipContainer(packed: packed, header: header)
    }

    /// Builds a 7Z whose header is itself `packedHeader`, decoded by `method`.
    private static func makeSevenZipWithEncodedHeader(
        packedHeader: Data,
        method: SevenZipMethod,
        declaredSize: UInt64
    ) -> Data {
        var header = Data([0x17])                                  // EncodedHeader
        header.append(sevenZipFolder(packSize: packedHeader.count, method: method, unpackSize: declaredSize))
        header.append(0x00)
        return makeSevenZipContainer(packed: packedHeader, header: header)
    }

    /// PackInfo and UnPackInfo for one packed stream decoded by `method`.
    private static func sevenZipFolder(packSize: Int, method: SevenZipMethod, unpackSize: UInt64) -> Data {
        var data = Data([0x06, 0x00, 0x01, 0x09])                    // PackInfo: at 0, 1 stream, sizes
        data.appendSevenZipNumber(UInt64(packSize))
        data.append(contentsOf: [0x00, 0x07, 0x0b, 0x01, 0x00, 0x01])  // UnPackInfo: 1 inline folder, 1 coder
        data.append(UInt8(method.id.count) | (method.properties.isEmpty ? 0 : 0x20))
        data.append(contentsOf: method.id)
        if !method.properties.isEmpty {
            data.appendSevenZipNumber(UInt64(method.properties.count))
            data.append(contentsOf: method.properties)
        }
        data.append(0x0c)                                             // CodersUnPackSize
        data.appendSevenZipNumber(unpackSize)
        data.append(0x00)
        return data
    }

    private static func makeSevenZipContainer(packed: Data, header: Data) -> Data {
        var startHeader = Data()
        startHeader.appendUInt64LE(UInt64(packed.count))
        startHeader.appendUInt64LE(UInt64(header.count))
        startHeader.appendUInt32LE(checksum(of: header))

        var data = Data([0x37, 0x7a, 0xbc, 0xaf, 0x27, 0x1c, 0x00, 0x04])
        data.appendUInt32LE(checksum(of: startHeader))
        data.append(startHeader)
        data.append(packed)
        data.append(header)
        return data
    }

    /// LZMA2 made of uncompressed chunks, as 7-Zip writes incompressible data.
    private static func storedLZMA2(_ content: Data) -> Data {
        var data = Data()
        var offset = 0
        while offset < content.count {
            let chunk = content.subdata(in: offset..<min(offset + 0x10000, content.count))
            data.append(offset == 0 ? 0x01 : 0x02)                 // the first chunk resets the dictionary
            data.append(UInt8((chunk.count - 1) >> 8))
            data.append(UInt8((chunk.count - 1) & 0xff))
            data.append(chunk)
            offset += chunk.count
        }
        data.append(0x00)
        return data
    }

    private static func checksum(of data: Data) -> UInt32 {
        data.withUnsafeBytes { buffer in
            UInt32(crc32(0, buffer.bindMemory(to: Bytef.self).baseAddress, uInt(buffer.count)))
        }
    }
}

private extension Data {
    mutating func appendUInt64LE(_ value: UInt64) {
        appendUInt32LE(UInt32(truncatingIfNeeded: value))
        appendUInt32LE(UInt32(truncatingIfNeeded: value >> 32))
    }

    /// 7Z's variable-length NUMBER: the count of leading one bits in the
    /// first byte gives how many little-endian bytes follow it.
    mutating func appendSevenZipNumber(_ value: UInt64) {
        let extraBytes = (0..<8).first { value < UInt64(1) << (7 * ($0 + 1)) } ?? 8
        append(UInt8(0xff) << (8 - extraBytes) | UInt8(truncatingIfNeeded: value >> (8 * extraBytes)))
        for index in 0..<extraBytes {
            append(UInt8(truncatingIfNeeded: value >> (8 * index)))
        }
    }
}
