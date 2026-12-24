import Foundation
import CryptoKit

enum ICloudBackupError: LocalizedError {
    case unavailable, invalid, accountChanged, busy, downloadPending

    var errorDescription: String? {
        switch self {
        case .unavailable: return "无法访问 iCloud Drive，请检查 Apple 账户、iCloud Drive 开关和应用的 iCloud 权限。"
        case .invalid: return "备份不完整、已损坏或超过大小限制，未开始恢复。"
        case .accountChanged: return "iCloud 账户已变化，请刷新备份列表后重试。"
        case .busy: return "另一个备份任务正在进行，请稍后重试。"
        case .downloadPending: return "备份仍在从 iCloud 下载，请稍后重试。"
        }
    }
}

/// A complete, immutable snapshot. A UUID prevents concurrent devices replacing each other.
/// Only the final package is published to iCloud; staging directories never enter the query.
enum ICloudBackupPackage {
    static let fileExtension = "mtskicloud"
    static let dataName = "data.mtskbackup"
    static let booksName = "localbooks.zip"
    static let manifestName = "snapshot.json"
    static let maximumDataBytes = 100 * 1024 * 1024
    /// Bumped when fingerprint byte layout changes so automatic-backup caches invalidate once, then restabilize.
    static let fingerprintAlgorithmVersion: UInt8 = 2
    private static let fingerprintCancellationStride = 64 * 1024

    /// The immutable name declares the optional ZIP, so upload status can be checked
    /// from metadata even on another device without downloading the manifest.
    static func uploadPayloadNames(packageName: String) -> [String] {
        packageName.hasPrefix("mtsk-data-") ? [manifestName, dataName] : [manifestName, dataName, booksName]
    }

    struct Entry: Codable, Equatable, Sendable {
        let bytes: Int64
        let sha256: String
    }

    struct Manifest: Codable, Equatable, Sendable {
        let version: Int
        let createdAt: Date
        let files: [String: Entry]
    }

    static func readBounded(_ url: URL, maximumBytes: Int) throws -> Data {
        let size = try regularFileSize(url)
        guard size <= maximumBytes else { throw ICloudBackupError.invalid }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var data = Data()
        data.reserveCapacity(size)
        while true {
            try Task.checkCancellation()
            let remaining = maximumBytes + 1 - data.count
            let chunk: Data? = try autoreleasepool {
                try handle.read(upToCount: min(256 * 1024, remaining))
            }
            guard let chunk, !chunk.isEmpty else { break }
            data.append(chunk)
            guard data.count <= maximumBytes else { throw ICloudBackupError.invalid }
        }
        guard data.count <= maximumBytes, data.count == size else { throw ICloudBackupError.invalid }
        return data
    }

    static func regularFileSize(_ url: URL) throws -> Int {
        // URL resource values may be cached across atomic replacements. Query live attributes.
        let values = try FileManager.default.attributesOfItem(atPath: url.path)
        guard values[.type] as? FileAttributeType == .typeRegular,
              let size = (values[.size] as? NSNumber)?.intValue, size >= 0 else {
            throw ICloudBackupError.invalid
        }
        return size
    }

    static func digest(_ url: URL, limit: Int64) throws -> Entry {
        guard try regularFileSize(url) <= limit else { throw ICloudBackupError.invalid }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hash = SHA256()
        var total: Int64 = 0
        while true {
            try Task.checkCancellation()
            let chunk: Data? = try autoreleasepool {
                try handle.read(upToCount: 256 * 1024)
            }
            guard let chunk, !chunk.isEmpty else { break }
            total += Int64(chunk.count)
            guard total <= limit else { throw ICloudBackupError.invalid }
            hash.update(data: chunk)
        }
        return Entry(bytes: total, sha256: hash.finalize().map { String(format: "%02x", $0) }.joined())
    }

    static func create(data: Data, booksArchive: URL?, in parent: URL, now: Date = Date()) throws -> URL {
        guard data.count <= maximumDataBytes else { throw ICloudBackupError.invalid }
        let kind = booksArchive == nil ? "data" : "books"
        let package = parent.appendingPathComponent("mtsk-\(kind)-\(UUID().uuidString).\(fileExtension)", isDirectory: true)
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        do {
            try data.write(to: package.appendingPathComponent(dataName), options: .atomic)
            var files = [dataName: try digest(package.appendingPathComponent(dataName), limit: Int64(maximumDataBytes))]
            if let booksArchive {
                let destination = package.appendingPathComponent(booksName)
                try FileManager.default.copyItem(at: booksArchive, to: destination)
                files[booksName] = try digest(destination, limit: LocalBookArchive.maximumArchiveBytes)
            }
            let manifest = Manifest(version: 1, createdAt: now, files: files)
            let encoder = JSONEncoder()
            encoder.dateEncodingStrategy = .iso8601
            try encoder.encode(manifest).write(to: package.appendingPathComponent(manifestName), options: .atomic)
            return package
        } catch {
            try? FileManager.default.removeItem(at: package)
            throw error
        }
    }

    /// Validate all payloads before applying the first database or local-library mutation.
    static func readManifest(_ package: URL) throws -> Manifest {
        let root = try package.resourceValues(forKeys: [.isSymbolicLinkKey, .isDirectoryKey])
        guard root.isDirectory == true, root.isSymbolicLink != true else { throw ICloudBackupError.invalid }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        let manifest = try decoder.decode(Manifest.self, from: readBounded(package.appendingPathComponent(manifestName), maximumBytes: 64 * 1024))
        guard manifest.version == 1, manifest.createdAt.timeIntervalSince1970.isFinite,
              manifest.files[dataName] != nil,
              Set(manifest.files.keys).isSubset(of: [dataName, booksName]) else { throw ICloudBackupError.invalid }
        for (name, entry) in manifest.files {
            let maximum = name == dataName ? Int64(maximumDataBytes) : LocalBookArchive.maximumArchiveBytes
            guard entry.bytes >= 0, entry.bytes <= maximum, entry.sha256.count == 64,
                  entry.sha256.allSatisfy({ "0123456789abcdef".contains($0) }) else { throw ICloudBackupError.invalid }
        }
        return manifest
    }

    static func validate(_ package: URL) throws -> Manifest {
        let manifest = try readManifest(package)
        for (name, entry) in manifest.files {
            guard try digest(package.appendingPathComponent(name), limit: entry.bytes) == entry else { throw ICloudBackupError.invalid }
        }
        return manifest
    }

    /// Ignore the snapshot creation time when deciding whether an automatic backup is useful.
    ///
    /// Scans only top-level JSON member byte ranges and streams slices directly into SHA-256
    /// without materializing `JSONSerialization` object graphs or duplicating the payload.
    ///
    /// Intended exclusively for App-encoded `data.mtskbackup` payloads (`JSONEncoder` + `.sortedKeys`).
    /// The helper is **not** a general-purpose JSON validator: nested malformed tokens may still
    /// fingerprint successfully. Restore paths must keep using `JSONDecoder` + `BackupPackage.validated`.
    static func fingerprint(data: Data, books: [LocalBook]) throws -> String {
        try Task.checkCancellation()
        let members = try scanTopLevelJSONObjectMembers(in: data)
        try Task.checkCancellation()
        var digest = SHA256()
        digest.update(data: Data([fingerprintAlgorithmVersion]))
        let sortedKeys = members.keys.filter { $0 != "exportedAt" }.sorted()
        let keyEncoder = JSONEncoder()
        try data.withUnsafeBytes { rawBuffer in
            let base = rawBuffer.bindMemory(to: UInt8.self)
            digest.update(data: Data([0x7B])) // '{'
            var hashedBytes = 0
            for (offset, key) in sortedKeys.enumerated() {
                try Task.checkCancellation()
                if offset > 0 { digest.update(data: Data([0x2C])) } // ','
                if let encodedKey = try? keyEncoder.encode(key) {
                    digest.update(data: encodedKey)
                }
                digest.update(data: Data([0x3A])) // ':'
                if let range = members[key], let ptr = base.baseAddress {
                    let slice = UnsafeRawBufferPointer(start: ptr.advanced(by: range.lowerBound), count: range.count)
                    digest.update(bufferPointer: slice)
                    hashedBytes += range.count
                    if hashedBytes >= fingerprintCancellationStride {
                        hashedBytes = 0
                        try Task.checkCancellation()
                    }
                }
            }
            digest.update(data: Data([0x7D])) // '}'
        }
        try Task.checkCancellation()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        digest.update(data: try encoder.encode(books))
        return digest.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Parses top-level `"key": <value>` byte ranges of a JSON object in a single linear pass
    /// with O(1) payload memory overhead.
    ///
    /// Only validates enough structure for stable fingerprinting of encoder-produced payloads.
    /// Nested content is treated as an opaque byte range once brackets/strings balance.
    private static func scanTopLevelJSONObjectMembers(in data: Data) throws -> [String: Range<Int>] {
        try data.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            let count = bytes.count
            var index = 0
            var scannedSinceCancellationCheck = 0

            func noteProgress(_ amount: Int = 1) throws {
                scannedSinceCancellationCheck += amount
                if scannedSinceCancellationCheck >= fingerprintCancellationStride {
                    scannedSinceCancellationCheck = 0
                    try Task.checkCancellation()
                }
            }

            func skipWhitespace() throws {
                while index < count {
                    switch bytes[index] {
                    case 0x20, 0x09, 0x0A, 0x0D:
                        index += 1
                        try noteProgress()
                    default:
                        return
                    }
                }
            }

            func scanString() throws -> Range<Int> {
                guard index < count, bytes[index] == 0x22 else { throw ICloudBackupError.invalid }
                let start = index
                index += 1
                try noteProgress()
                while index < count {
                    let byte = bytes[index]
                    if byte == 0x22 { // '"'
                        index += 1
                        try noteProgress()
                        return start..<index
                    }
                    if byte == 0x5C { // '\'
                        index += 1
                        guard index < count else { throw ICloudBackupError.invalid }
                        index += 1
                        try noteProgress(2)
                        continue
                    }
                    if byte < 0x20 {
                        throw ICloudBackupError.invalid
                    }
                    index += 1
                    try noteProgress()
                }
                throw ICloudBackupError.invalid
            }

            func scanValue() throws -> Range<Int> {
                guard index < count else { throw ICloudBackupError.invalid }
                let start = index
                switch bytes[index] {
                case 0x22: // '"'
                    _ = try scanString()
                    return start..<index
                case 0x7B, 0x5B: // '{' or '['
                    // Nested values are opaque for fingerprinting: balance delimiters/strings only.
                    var expectedClosers: [UInt8] = [bytes[index] == 0x7B ? 0x7D : 0x5D]
                    index += 1
                    try noteProgress()
                    while index < count && !expectedClosers.isEmpty {
                        let byte = bytes[index]
                        switch byte {
                        case 0x22:
                            _ = try scanString()
                        case 0x7B:
                            expectedClosers.append(0x7D)
                            index += 1
                            try noteProgress()
                        case 0x5B:
                            expectedClosers.append(0x5D)
                            index += 1
                            try noteProgress()
                        case 0x7D, 0x5D:
                            guard expectedClosers.popLast() == byte else { throw ICloudBackupError.invalid }
                            index += 1
                            try noteProgress()
                        default:
                            index += 1
                            try noteProgress()
                        }
                    }
                    guard expectedClosers.isEmpty else { throw ICloudBackupError.invalid }
                    return start..<index
                default:
                    while index < count {
                        switch bytes[index] {
                        case 0x20, 0x09, 0x0A, 0x0D, 0x2C, 0x7D, 0x5D:
                            break
                        default:
                            index += 1
                            try noteProgress()
                            continue
                        }
                        break
                    }
                    guard index > start else { throw ICloudBackupError.invalid }
                    let token = data.subdata(in: start..<index)
                    let isBoolOrNull = token == Data("true".utf8) || token == Data("false".utf8) || token == Data("null".utf8)
                    if !isBoolOrNull {
                        let first = bytes[start]
                        guard first == 0x2D || (first >= 0x30 && first <= 0x39),
                              token.allSatisfy({ b in
                                  (b >= 0x30 && b <= 0x39) || b == 0x2D || b == 0x2B || b == 0x2E || b == 0x65 || b == 0x45
                              }) else {
                            throw ICloudBackupError.invalid
                        }
                    }
                    return start..<index
                }
            }

            try skipWhitespace()
            guard index < count, bytes[index] == 0x7B else { throw ICloudBackupError.invalid }
            index += 1
            try noteProgress()
            try skipWhitespace()

            var members: [String: Range<Int>] = [:]
            if index < count, bytes[index] == 0x7D {
                index += 1
                try noteProgress()
                try skipWhitespace()
                guard index == count else { throw ICloudBackupError.invalid }
                return members
            }

            let keyDecoder = JSONDecoder()
            while true {
                try skipWhitespace()
                let keyRange = try scanString()
                let keySlice = data.subdata(in: keyRange)
                let key = try keyDecoder.decode(String.self, from: keySlice)
                try skipWhitespace()
                guard index < count, bytes[index] == 0x3A else { throw ICloudBackupError.invalid }
                index += 1
                try noteProgress()
                try skipWhitespace()
                let valueRange = try scanValue()
                members[key] = valueRange
                try skipWhitespace()
                guard index < count else { throw ICloudBackupError.invalid }
                if bytes[index] == 0x2C { // ','
                    index += 1
                    try noteProgress()
                    continue
                }
                if bytes[index] == 0x7D { // '}'
                    index += 1
                    try noteProgress()
                    try skipWhitespace()
                    guard index == count else { throw ICloudBackupError.invalid }
                    return members
                }
                throw ICloudBackupError.invalid
            }
        }
    }
}
