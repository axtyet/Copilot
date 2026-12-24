//
//  ArchiveManager.swift
//  mtsk
//
//  Archive decompression support for legado book source JS extensions
//  Supports: ZIP, RAR, 7Z extraction
//

import Foundation
import Compression
import zlib
#if canImport(LibArchiveKit)
import LibArchiveKit
#endif

/// Manages archive extraction for book source operations
/// Mirrors legado's archive JS extension API
final class ArchiveManager: @unchecked Sendable {
    static let shared = ArchiveManager()

    /// Caps for archives reached from book-source JavaScript, which is
    /// untrusted input. Per-entry size matches
    /// `LibArchiveReader.extractPublication`; the total is lower because the
    /// JS APIs hand whole entries back in memory.
    struct Limits: Equatable, Sendable {
        let maximumBytes: Int64
        let maximumEntryBytes: Int64
        let maximumEntries: Int

        static let bookSource = Limits(
            maximumBytes: 256 * 1024 * 1024,
            maximumEntryBytes: 64 * 1024 * 1024,
            maximumEntries: 10_000
        )
    }

    private let fileManager = FileManager.default
    private let tempDirectory: URL
    private let limits: Limits

    init(limits: Limits = .bookSource) {
        self.limits = limits
        self.tempDirectory = fileManager.temporaryDirectory.appendingPathComponent("mtsk_archives", isDirectory: true)
        try? fileManager.createDirectory(at: tempDirectory, withIntermediateDirectories: true, attributes: nil)
    }

    // MARK: - Public API (called from JS runtime)

    /// Extract text content from a ZIP archive.
    /// - Parameters:
    ///   - path: local file path to the ZIP archive
    ///   - entryName: optional entry name within the archive to extract
    ///   - charsetName: optional charset name for text entries
    /// - Returns: extracted text content
    func getZipStringContent(path: String, entryName: String? = nil, charsetName: String? = nil) -> String {
        let textEntries = getZipByteArrayEntries(path: path, entryName: entryName)
        guard !textEntries.isEmpty else {
            return ""
        }

        var result = ""
        for entryData in textEntries {
            if let text = decodedText(entryData, charsetName: charsetName) {
                result += "\(text)\n"
            }
        }
        return result.isEmpty ? "" : String(result.dropLast())
    }

    /// Extract byte content from a ZIP archive entry.
    /// - Parameters:
    ///   - path: local file path to the ZIP archive
    ///   - entryName: optional entry name within the archive to extract
    /// - Returns: extracted bytes, or nil when unavailable.
    func getZipByteArrayContent(path: String, entryName: String? = nil) -> Data? {
        guard let data = getZipByteArrayEntries(path: path, entryName: entryName).first else {
            return nil
        }
        return data
    }

    private func getZipByteArrayEntries(path: String, entryName: String?) -> [Data] {
        #if canImport(LibArchiveKit)
        if let archiveURL = localArchiveURL(from: path, preferredExtension: "zip") {
            defer { removeTemporaryArchiveIfNeeded(archiveURL) }
            do {
                let entries = try extractBytesFromLibArchive(
                    path: archiveURL.path,
                    entryName: entryName,
                    password: nil
                )
                if !entries.isEmpty {
                    return entries
                }
            } catch {
                // A tripped limit is final: the fallback would re-expand the bomb.
                if Self.isLimitExceeded(error) { return [] }
            }
        }
        #endif

        guard let data = archiveData(from: path) else {
            return []
        }
        return (try? extractZipByteEntries(data: data, entryName: entryName)) ?? []
    }

    /// Extract text content from a RAR archive
    /// - Parameters:
    ///   - path: local file path to the RAR archive
    ///   - entryName: optional entry name within the archive to extract
    ///   - charsetName: optional charset name for text entries
    /// - Returns: extracted text content
    func getRarStringContent(path: String, entryName: String? = nil, charsetName: String? = nil) -> String {
        getRarStringContent(path: path, entryName: entryName, charsetName: charsetName, password: nil)
    }

    /// Extract text content from a RAR archive with an optional password.
    func getRarStringContent(path: String, entryName: String? = nil, charsetName: String? = nil, password: String?) -> String {
        let textEntries = getRarByteArrayEntries(path: path, entryName: entryName, password: password)
        guard !textEntries.isEmpty else {
            return ""
        }

        var result = ""
        for entryData in textEntries {
            if let text = decodedText(entryData, charsetName: charsetName) {
                result += "\(text)\n"
            }
        }
        return result.isEmpty ? "" : String(result.dropLast())
    }

    /// Extract byte content from a RAR archive entry.
    /// - Parameters:
    ///   - path: local file path to the RAR archive
    ///   - entryName: optional entry name within the archive to extract
    ///   - password: optional archive password
    /// - Returns: extracted bytes, or nil when unavailable.
    func getRarByteArrayContent(path: String, entryName: String? = nil, password: String? = nil) -> Data? {
        guard let data = getRarByteArrayEntries(path: path, entryName: entryName, password: password).first else {
            return nil
        }
        return data
    }

    private func getRarByteArrayEntries(path: String, entryName: String?, password: String?) -> [Data] {
        #if canImport(LibArchiveKit)
        guard let archiveURL = localArchiveURL(from: path, preferredExtension: "rar") else {
            return []
        }
        defer { removeTemporaryArchiveIfNeeded(archiveURL) }
        return (try? extractBytesFromLibArchive(path: archiveURL.path, entryName: entryName, password: password)) ?? []
        #else
        return []
        #endif
    }

    /// Extract text content from a 7Z archive
    /// - Parameters:
    ///   - path: local file path to the 7Z archive
    ///   - entryName: optional entry name within the archive to extract
    ///   - charsetName: optional charset name for text entries
    /// - Returns: extracted text content
    func get7zStringContent(path: String, entryName: String? = nil, charsetName: String? = nil) -> String {
        get7zStringContent(path: path, entryName: entryName, charsetName: charsetName, password: nil)
    }

    /// Extract text content from a 7Z archive through libarchive.
    func get7zStringContent(path: String, entryName: String? = nil, charsetName: String? = nil, password: String?) -> String {
        let textEntries = get7zByteArrayEntries(path: path, entryName: entryName, password: password)
        guard !textEntries.isEmpty else {
            return ""
        }

        var result = ""
        for entryData in textEntries {
            if let text = decodedText(entryData, charsetName: charsetName) {
                result += "\(text)\n"
            }
        }
        return result.isEmpty ? "" : String(result.dropLast())
    }

    /// Extract byte content from a 7Z archive entry.
    /// - Parameters:
    ///   - path: local file path to the 7Z archive
    ///   - entryName: optional entry name within the archive to extract
    ///   - password: optional archive password
    /// - Returns: extracted bytes, or nil when unavailable.
    func get7zByteArrayContent(path: String, entryName: String? = nil, password: String? = nil) -> Data? {
        guard let data = get7zByteArrayEntries(path: path, entryName: entryName, password: password).first else {
            return nil
        }
        return data
    }

    /// 7Z goes through libarchive alone, as in Legado on Android
    /// (`LibArchiveUtils`), with no second decoder to retry it. ZIP keeps a
    /// fallback for GBK entry names, but 7Z stores names as UTF-16, so an
    /// archive libarchive cannot read or match is not one a retry would fix.
    private func get7zByteArrayEntries(path: String, entryName: String?, password: String?) -> [Data] {
        #if canImport(LibArchiveKit)
        guard let archiveURL = localArchiveURL(from: path, preferredExtension: "7z") else {
            return []
        }
        defer { removeTemporaryArchiveIfNeeded(archiveURL) }
        return (try? extractBytesFromLibArchive(path: archiveURL.path, entryName: entryName, password: password)) ?? []
        #else
        return []
        #endif
    }

    /// Unzip a file to a directory
    /// - Parameter path: local file path to the ZIP archive
    /// - Returns: path to the extraction directory, or empty string on failure
    func unzipFile(path: String) -> String {
        unzipFile(path: path, password: nil)
    }

    /// Unzip a file to a directory with an optional password (加密 ZIP 只有 libarchive 能解)。
    func unzipFile(path: String, password: String?) -> String {
        #if canImport(LibArchiveKit)
        do {
            if let extracted = try extractArchiveWithLibArchive(path: path, preferredExtension: "zip", password: password) {
                return extracted
            }
        } catch {
            return ""
        }
        #endif

        guard let data = fileManager.contents(atPath: path) else {
            return ""
        }

        let archiveName = (path as NSString).lastPathComponent.replacingOccurrences(of: ".zip", with: "")
        let destDir = tempDirectory.appendingPathComponent(UUID().uuidString + "_\(archiveName)", isDirectory: true)

        do {
            try fileManager.createDirectory(at: destDir, withIntermediateDirectories: true, attributes: nil)
            try extractZip(data: data, to: destDir)
            return destDir.path
        } catch {
            try? fileManager.removeItem(at: destDir)
            return ""
        }
    }

    /// Unrar a file to a directory
    /// - Parameter path: local file path to the RAR archive
    /// - Returns: path to the extraction directory, or empty string on failure
    func unrarFile(path: String) -> String {
        unrarFile(path: path, password: nil)
    }

    /// Extract a RAR archive through libarchive with an optional password.
    func unrarFile(path: String, password: String?) -> String {
        #if canImport(LibArchiveKit)
        return (try? extractArchiveWithLibArchive(path: path, preferredExtension: "rar", password: password)) ?? ""
        #else
        return ""
        #endif
    }

    /// Un7z a file to a directory
    /// - Parameter path: local file path to the 7Z archive
    /// - Returns: path to the extraction directory, or empty string on failure
    func un7zFile(path: String) -> String {
        un7zFile(path: path, password: nil)
    }

    /// Un7z a file to a directory through libarchive alone, like
    /// `get7zByteArrayEntries`.
    func un7zFile(path: String, password: String?) -> String {
        #if canImport(LibArchiveKit)
        return (try? extractArchiveWithLibArchive(path: path, preferredExtension: "7z", password: password)) ?? ""
        #else
        return ""
        #endif
    }

    /// Extract all files from an archive to a directory
    /// - Parameter path: local file path to the archive
    /// - Returns: path to the extraction directory
    func unArchiveFile(path: String) -> String {
        let ext = (path as NSString).pathExtension.lowercased()
        switch ext {
        case "zip":
            return unzipFile(path: path)
        case "rar":
            return unrarFile(path: path)
        case "7z":
            return un7zFile(path: path)
        default:
            return ""
        }
    }

    /// Download and extract a remote ZIP archive.
    func downloadAndExtract(url: String, entryName: String? = nil) -> String {
        getZipStringContent(path: url, entryName: entryName, charsetName: nil)
    }

    /// Get a text file from a folder path
    /// - Parameter folderPath: path to a directory
    /// - Returns: concatenated text content of .txt files in the folder
    func getTxtInFolder(folderPath: String) -> String {
        var content = ""
        let folderURL = URL(fileURLWithPath: folderPath)

        guard let enumerator = fileManager.enumerator(at: folderURL, includingPropertiesForKeys: [.isRegularFileKey]) else {
            return ""
        }

        while let fileURL = enumerator.nextObject() as? URL {
            if fileURL.pathExtension.lowercased() == "txt" {
                if let data = fileManager.contents(atPath: fileURL.path),
                   let text = decodedText(data, charsetName: nil) {
                    content += text + "\n"
                }
            }
        }

        return content
    }

    // MARK: - Private Helpers

    private func archiveData(from input: String) -> Data? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }

        if let url = URL(string: text), url.isFileURL {
            return try? Data(contentsOf: url)
        }
        if fileManager.fileExists(atPath: text) {
            return fileManager.contents(atPath: text)
        }
        if text.lowercased().hasPrefix("http://") || text.lowercased().hasPrefix("https://") {
            return downloadArchiveData(from: text)
        }
        return hexData(from: text)
    }

    private func downloadArchiveData(from urlString: String) -> Data? {
        guard let archiveURL = URL(string: urlString) else {
            return nil
        }

        let semaphore = DispatchSemaphore(value: 0)
        let lock = NSLock()
        var resultData: Data?
        var resultError: Error?
        let task = URLSession.shared.dataTask(with: archiveURL) { data, _, error in
            lock.lock()
            resultData = data
            resultError = error
            lock.unlock()
            semaphore.signal()
        }
        task.resume()
        if semaphore.wait(timeout: .now() + .seconds(60)) == .timedOut {
            task.cancel()
            return nil
        }

        lock.lock()
        defer { lock.unlock() }
        guard resultError == nil else { return nil }
        return resultData
    }

    private func hexData(from text: String) -> Data? {
        let compact = text
            .replacingOccurrences(of: "\\s+", with: "", options: .regularExpression)
        guard compact.count > 1, compact.count % 2 == 0,
              compact.range(of: #"^[0-9a-fA-F]+$"#, options: .regularExpression) != nil else {
            return nil
        }
        var data = Data()
        var index = compact.startIndex
        while index < compact.endIndex {
            let next = compact.index(index, offsetBy: 2)
            guard let byte = UInt8(compact[index..<next], radix: 16) else {
                return nil
            }
            data.append(byte)
            index = next
        }
        return data
    }

    private func localArchiveURL(from input: String, preferredExtension: String) -> URL? {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if let url = URL(string: text), url.isFileURL {
            return url
        }
        if fileManager.fileExists(atPath: text) {
            return URL(fileURLWithPath: text)
        }
        guard let data = archiveData(from: input) else {
            return nil
        }
        let tempURL = tempDirectory
            .appendingPathComponent(UUID().uuidString)
            .appendingPathExtension(preferredExtension)
        try? data.write(to: tempURL, options: [.atomic])
        return tempURL
    }

    private func removeTemporaryArchiveIfNeeded(_ url: URL) {
        let tempPath = tempDirectory.standardizedFileURL.path
        let path = url.standardizedFileURL.path
        guard path.hasPrefix(tempPath + "/") else { return }
        try? fileManager.removeItem(at: url)
    }

    #if canImport(LibArchiveKit)
    private var libArchiveLimits: LibArchiveLimits {
        LibArchiveLimits(
            maximumBytes: limits.maximumBytes,
            maximumEntryBytes: limits.maximumEntryBytes,
            maximumEntries: limits.maximumEntries
        )
    }

    private func extractBytesFromLibArchive(
        path: String,
        entryName: String?,
        password: String?
    ) throws -> [Data] {
        let entries = try LibArchiveReader.shared.readEntries(
            archivePath: path,
            password: nonBlank(password),
            limits: libArchiveLimits
        ) { name in
            if let targetName = entryName {
                return self.entryMatches(name, targetName: targetName)
            }
            return self.isTextArchiveEntry(name)
        }
        if let targetName = entryName {
            return entries
                .filter { self.entryMatches($0.name, targetName: targetName) }
                .compactMap { $0.data }
        }

        return entries.compactMap(\.data)
    }

    private func extractZipByteEntries(data: Data, entryName: String?) throws -> [Data] {
        guard let archive = ZIPArchive(data: data) else {
            return []
        }

        var budget = ExtractionBudget(limits)
        var outputs: [Data] = []
        for index in 0..<archive.count {
            try budget.admitEntry()
            guard let entry = archive[index] else {
                continue
            }
            let name = entry.filename
            if let targetName = entryName {
                if name == targetName || name.contains(targetName) {
                    guard let entryData = try extractZipEntry(archive, at: index, budget: &budget) else { continue }
                    outputs.append(entryData)
                }
                continue
            }
            if isTextArchiveEntry(name), let entryData = try extractZipEntry(archive, at: index, budget: &budget) {
                outputs.append(entryData)
            }
        }
        return outputs
    }

    /// - Returns: the extraction directory, or `nil` when a fallback decoder may retry.
    /// - Throws: only when an extraction limit tripped, which no fallback may retry.
    private func extractArchiveWithLibArchive(path: String, preferredExtension: String, password: String?) throws -> String? {
        guard let archiveURL = localArchiveURL(from: path, preferredExtension: preferredExtension) else {
            return nil
        }
        defer { removeTemporaryArchiveIfNeeded(archiveURL) }
        return try extractArchiveWithLibArchive(archiveURL: archiveURL, password: password)
    }

    private func extractArchiveWithLibArchive(archiveURL: URL, password: String?) throws -> String? {
        let archiveName = archiveURL.deletingPathExtension().lastPathComponent
        let destDir = tempDirectory.appendingPathComponent(UUID().uuidString + "_\(archiveName)", isDirectory: true)
        do {
            try fileManager.createDirectory(at: destDir, withIntermediateDirectories: true, attributes: nil)
            try LibArchiveReader.shared.extract(
                archivePath: archiveURL.path,
                to: destDir,
                password: nonBlank(password),
                limits: libArchiveLimits
            )
            return destDir.path
        } catch {
            try? fileManager.removeItem(at: destDir)
            if Self.isLimitExceeded(error) { throw error }
            return nil
        }
    }
    #endif

    private func nonBlank(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    private func entryMatches(_ name: String, targetName: String) -> Bool {
        name == targetName || name.hasSuffix("/\(targetName)") || name.contains(targetName)
    }

    private func isTextArchiveEntry(_ name: String) -> Bool {
        let ext = (name as NSString).pathExtension.lowercased()
        return ["txt", "json", "xml", "html", "htm"].contains(ext)
    }

    private func extractZip(data: Data, to destination: URL) throws {
        guard let archive = ZIPArchive(data: data) else {
            throw NSError(domain: "ArchiveManager", code: 2, userInfo: [NSLocalizedDescriptionKey: "Invalid ZIP archive"])
        }

        var budget = ExtractionBudget(limits)
        for index in 0..<archive.count {
            try budget.admitEntry()
            guard let entry = archive[index] else { continue }
            let outputURL = try safeDestination(for: entry.filename, under: destination)
            if entry.filename.hasSuffix("/") {
                try fileManager.createDirectory(at: outputURL, withIntermediateDirectories: true, attributes: nil)
                continue
            }
            guard let entryData = try extractZipEntry(archive, at: index, budget: &budget) else { continue }
            try fileManager.createDirectory(at: outputURL.deletingLastPathComponent(), withIntermediateDirectories: true, attributes: nil)
            try entryData.write(to: outputURL, options: [.atomic])
        }
    }

    private func extractZipEntry(_ archive: ZIPArchive, at index: Int, budget: inout ExtractionBudget) throws -> Data? {
        guard let data = try archive.extractData(at: index, maximumBytes: limits.maximumEntryBytes) else {
            return nil
        }
        try budget.consume(Int64(data.count))
        return data
    }

    private static func isLimitExceeded(_ error: Error) -> Bool {
        if error is ArchiveLimitExceeded {
            return true
        }
        #if canImport(LibArchiveKit)
        if let error = error as? LibArchiveError, case .limitExceeded(_) = error {
            return true
        }
        #endif
        return false
    }

    /// Running totals for one archive pass through a fallback decoder.
    private struct ExtractionBudget {
        let limits: Limits
        private var entries = 0
        private var totalBytes: Int64 = 0

        init(_ limits: Limits) {
            self.limits = limits
        }

        mutating func admitEntry() throws {
            entries += 1
            guard entries <= limits.maximumEntries else {
                throw ArchiveLimitExceeded()
            }
        }

        mutating func consume(_ byteCount: Int64) throws {
            totalBytes += byteCount
            guard byteCount <= limits.maximumEntryBytes, totalBytes <= limits.maximumBytes else {
                throw ArchiveLimitExceeded()
            }
        }
    }

    private func safeDestination(for entryName: String, under directory: URL) throws -> URL {
        let outputURL = directory.appendingPathComponent(entryName).standardizedFileURL
        let root = directory.standardizedFileURL.path
        guard outputURL.path == root || outputURL.path.hasPrefix(root + "/") else {
            throw NSError(domain: "ArchiveManager", code: 3, userInfo: [NSLocalizedDescriptionKey: "Unsafe ZIP entry path"])
        }
        return outputURL
    }

    private func decodedText(_ data: Data, charsetName: String?) -> String? {
        if let encoding = stringEncoding(named: charsetName) {
            return String(data: data, encoding: encoding)
        }
        if let text = String(data: data, encoding: .utf8) {
            return text
        }
        let gb18030Encoding = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            )
        )
        if let text = String(data: data, encoding: gb18030Encoding) {
            return text
        }
        return String(data: data, encoding: .isoLatin1)
    }

    private func stringEncoding(named rawName: String?) -> String.Encoding? {
        guard let rawName else { return nil }
        let normalized = rawName
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "_", with: "-")
            .lowercased()
        guard !normalized.isEmpty else { return nil }

        switch normalized {
        case "utf-8", "utf8":
            return .utf8
        case "gbk", "gb2312", "gb-2312", "gb18030", "gb-18030":
            return String.Encoding(
                rawValue: CFStringConvertEncodingToNSStringEncoding(
                    CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
                )
            )
        case "big5", "big-5":
            return String.Encoding(
                rawValue: CFStringConvertEncodingToNSStringEncoding(
                    CFStringEncoding(CFStringEncodings.big5.rawValue)
                )
            )
        case "iso-8859-1", "latin1", "latin-1":
            return .isoLatin1
        case "us-ascii", "ascii":
            return .ascii
        case "utf-16", "utf16", "unicode":
            return .utf16
        case "utf-16le", "utf16le":
            return .utf16LittleEndian
        case "utf-16be", "utf16be":
            return .utf16BigEndian
        default:
            let cfEncoding = CFStringConvertIANACharSetNameToEncoding(rawName as CFString)
            guard cfEncoding != kCFStringEncodingInvalidId else {
                return nil
            }
            return String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cfEncoding))
        }
    }

    /// Clear the temp directory
    func clearTempDirectory() {
        try? fileManager.removeItem(at: tempDirectory)
        try? fileManager.createDirectory(at: tempDirectory, withIntermediateDirectories: true, attributes: nil)
    }
}

/// An archive grew past `ArchiveManager.Limits` while being decoded.
struct ArchiveLimitExceeded: Error {}

// MARK: - Simple ZIP Support

/// ZIP archive reader for stored and deflated entries.
final class ZIPArchive {
    private let data: Data
    var count: Int {
        entries.count
    }

    struct Entry {
        let filename: String
        let compressedSize: UInt32
        let uncompressedSize: UInt32
        let localHeaderOffset: UInt32
        let compressionMethod: UInt16
        let generalPurposeFlags: UInt16
    }

    private var entries: [Entry] = []

    init?(data: Data) {
        self.data = data

        guard data.count > 4 else { return nil }

        guard let eocdOffset = Self.findEndOfCentralDirectory(in: data),
              let entryCount = Self.uint16(at: eocdOffset + 10, in: data),
              let centralDirectoryOffset = Self.uint32(at: eocdOffset + 16, in: data) else {
            return nil
        }

        var cursor = Int(centralDirectoryOffset)
        for _ in 0..<Int(entryCount) {
            guard cursor + 46 <= data.count,
                  Self.uint32(at: cursor, in: data) == 0x0201_4b50,
                  let flags = Self.uint16(at: cursor + 8, in: data),
                  let method = Self.uint16(at: cursor + 10, in: data),
                  let compressedSize = Self.uint32(at: cursor + 20, in: data),
                  let uncompressedSize = Self.uint32(at: cursor + 24, in: data),
                  let fileNameLength = Self.uint16(at: cursor + 28, in: data),
                  let extraFieldLength = Self.uint16(at: cursor + 30, in: data),
                  let fileCommentLength = Self.uint16(at: cursor + 32, in: data),
                  let localHeaderOffset = Self.uint32(at: cursor + 42, in: data) else {
                return nil
            }

            let nameStart = cursor + 46
            let nameEnd = nameStart + Int(fileNameLength)
            guard nameEnd <= data.count else { return nil }

            let filename = Self.decodeFilename(data.subdata(in: nameStart..<nameEnd), flags: flags)
            if !filename.isEmpty {
                entries.append(
                    Entry(
                        filename: filename,
                        compressedSize: compressedSize,
                        uncompressedSize: uncompressedSize,
                        localHeaderOffset: localHeaderOffset,
                        compressionMethod: method,
                        generalPurposeFlags: flags
                    )
                )
            }

            cursor = nameEnd + Int(extraFieldLength) + Int(fileCommentLength)
        }
    }

    subscript(index: Int) -> Entry? {
        return index < entries.count ? entries[index] : nil
    }

    /// - Parameter maximumBytes: cap on the decoded entry. The header's
    ///   uncompressed size is attacker-controlled, so it is never trusted.
    /// - Throws: `ArchiveLimitExceeded` when the entry decodes past the cap.
    func extractData(at index: Int, maximumBytes: Int64) throws -> Data? {
        guard index >= 0, index < entries.count else { return nil }
        let entry = entries[index]
        guard entry.generalPurposeFlags & 0x0001 == 0 else { return nil }

        let localOffset = Int(entry.localHeaderOffset)
        guard localOffset + 30 <= data.count,
              Self.uint32(at: localOffset, in: data) == 0x0403_4b50,
              let localNameLength = Self.uint16(at: localOffset + 26, in: data),
              let localExtraLength = Self.uint16(at: localOffset + 28, in: data) else {
            return nil
        }

        let dataStart = localOffset + 30 + Int(localNameLength) + Int(localExtraLength)
        let dataEnd = dataStart + Int(entry.compressedSize)
        guard dataStart >= 0, dataEnd <= data.count, dataStart <= dataEnd else {
            return nil
        }

        let compressedData = data.subdata(in: dataStart..<dataEnd)
        switch entry.compressionMethod {
        case 0:
            guard Int64(compressedData.count) <= maximumBytes else {
                throw ArchiveLimitExceeded()
            }
            return compressedData
        case 8:
            return try Self.inflate(
                compressedData,
                expectedSize: Int(entry.uncompressedSize),
                maximumBytes: maximumBytes
            )
        default:
            return nil
        }
    }

    private static func findEndOfCentralDirectory(in data: Data) -> Int? {
        guard data.count >= 22 else { return nil }
        let minimumOffset = max(0, data.count - 22 - 0xffff)
        var offset = data.count - 22
        while offset >= minimumOffset {
            if uint32(at: offset, in: data) == 0x0605_4b50 {
                return offset
            }
            offset -= 1
        }
        return nil
    }

    private static func uint16(at offset: Int, in data: Data) -> UInt16? {
        guard offset >= 0, offset + 2 <= data.count else { return nil }
        return UInt16(data[offset]) | (UInt16(data[offset + 1]) << 8)
    }

    private static func uint32(at offset: Int, in data: Data) -> UInt32? {
        guard offset >= 0, offset + 4 <= data.count else { return nil }
        return UInt32(data[offset])
            | (UInt32(data[offset + 1]) << 8)
            | (UInt32(data[offset + 2]) << 16)
            | (UInt32(data[offset + 3]) << 24)
    }

    private static func decodeFilename(_ data: Data, flags: UInt16) -> String {
        if flags & 0x0800 != 0, let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        if let utf8 = String(data: data, encoding: .utf8) {
            return utf8
        }
        let gb18030Encoding = String.Encoding(
            rawValue: CFStringConvertEncodingToNSStringEncoding(
                CFStringEncoding(CFStringEncodings.GB_18030_2000.rawValue)
            )
        )
        return String(data: data, encoding: gb18030Encoding)
            ?? String(data: data, encoding: .isoLatin1)
            ?? ""
    }

    private static func inflate(_ input: Data, expectedSize: Int, maximumBytes: Int64) throws -> Data? {
        try inflate(input, expectedSize: expectedSize, maximumBytes: maximumBytes, windowBits: -MAX_WBITS)
            ?? inflate(input, expectedSize: expectedSize, maximumBytes: maximumBytes, windowBits: MAX_WBITS)
    }

    private static func inflate(_ input: Data, expectedSize: Int, maximumBytes: Int64, windowBits: Int32) throws -> Data? {
        guard !input.isEmpty else { return Data() }

        var stream = z_stream()
        guard inflateInit2_(&stream, windowBits, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else {
            return nil
        }
        defer { inflateEnd(&stream) }

        let capacityLimit = max(Int(clamping: maximumBytes), 1)
        return try input.withUnsafeBytes { inputBuffer -> Data? in
            guard let inputBase = inputBuffer.bindMemory(to: Bytef.self).baseAddress else {
                return Data()
            }

            stream.next_in = UnsafeMutablePointer<Bytef>(mutating: inputBase)
            stream.avail_in = uInt(input.count)

            // The header size only seeds the buffer; growth stops at the cap.
            var output = Data(count: min(max(expectedSize, 1024), capacityLimit))
            var status: Int32 = Z_OK

            while status == Z_OK {
                if Int(stream.total_out) >= output.count {
                    guard output.count < capacityLimit else {
                        throw ArchiveLimitExceeded()
                    }
                    output.count = min(output.count + max(output.count, 1024), capacityLimit)
                }
                let remaining = output.count - Int(stream.total_out)
                status = output.withUnsafeMutableBytes { outputBuffer -> Int32 in
                    guard let outputBase = outputBuffer.bindMemory(to: Bytef.self).baseAddress else {
                        return Z_MEM_ERROR
                    }
                    stream.next_out = outputBase.advanced(by: Int(stream.total_out))
                    stream.avail_out = uInt(remaining)
                    return zlib.inflate(&stream, Z_NO_FLUSH)
                }
            }

            guard status == Z_STREAM_END else { return nil }
            output.count = Int(stream.total_out)
            return output
        }
    }
}

// Extension to decompress using zlib
extension Data {
    func decompressed(using algorithm: compression_algorithm) throws -> Data {
        return try (self as NSData).decompressed(using: algorithm) as Data
    }
}

extension NSData {
    func decompressed(using algorithm: compression_algorithm) throws -> NSData {
        let destinationBuffer = UnsafeMutablePointer<UInt8>.allocate(capacity: count * 10)
        defer { destinationBuffer.deallocate() }

        let sourceBuffer = self.bytes.assumingMemoryBound(to: UInt8.self)
        let decompressedSize = compression_decode_buffer(destinationBuffer, count * 10, sourceBuffer, count, nil, algorithm)

        guard decompressedSize > 0 else {
            throw NSError(domain: "ArchiveManager", code: 1, userInfo: [NSLocalizedDescriptionKey: "Decompression failed"])
        }

        return NSData(bytes: destinationBuffer, length: decompressedSize)
    }
}
