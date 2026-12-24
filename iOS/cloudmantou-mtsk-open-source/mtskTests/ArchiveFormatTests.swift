import Foundation
import Testing
@testable import mtsk
#if canImport(LibArchiveKit)
import LibArchiveKit
#endif

struct ArchiveFormatTests {
    @Test func rarArchiveExtractsTargetTextEntry() throws {
        let archiveURL = try Self.writeTemporaryArchive(
            base64: Self.rarTextFixtureBase64,
            fileExtension: "rar"
        )
        defer { try? FileManager.default.removeItem(at: archiveURL) }

        let manager = ArchiveManager()
        let text = manager.getRarStringContent(path: archiveURL.path, entryName: "README.md")
        let textWithPasswordArgument = manager.getRarStringContent(
            path: archiveURL.path,
            entryName: "README.md",
            charsetName: nil,
            password: "unused-for-plain-rar"
        )
        let extractedDirectory = manager.unrarFile(path: archiveURL.path, password: "unused-for-plain-rar")
        defer {
            if !extractedDirectory.isEmpty {
                try? FileManager.default.removeItem(atPath: extractedDirectory)
            }
        }
        let extractedText = try String(
            contentsOf: URL(fileURLWithPath: extractedDirectory).appendingPathComponent("README.md"),
            encoding: .utf8
        )

        #expect(text.contains("A description of this package."))
        #expect(textWithPasswordArgument.contains("A description of this package."))
        #expect(extractedText.contains("A description of this package."))
    }

    @Test func sevenZipArchiveExtractsTargetTextEntry() throws {
        #if canImport(LibArchiveKit)
        let archiveURL = try Self.writeTemporaryArchive(
            base64: Self.sevenZipTextFixtureBase64,
            fileExtension: "7z"
        )
        defer { try? FileManager.default.removeItem(at: archiveURL) }

        let manager = ArchiveManager()
        let text = manager.get7zStringContent(path: archiveURL.path, entryName: "chapter.txt")
        let textWithPasswordArgument = manager.get7zStringContent(
            path: archiveURL.path,
            entryName: "chapter.txt",
            charsetName: nil,
            password: "unused-for-plain-7z"
        )
        let extractedDirectory = manager.un7zFile(path: archiveURL.path, password: "unused-for-plain-7z")
        defer {
            if !extractedDirectory.isEmpty {
                try? FileManager.default.removeItem(atPath: extractedDirectory)
            }
        }
        let extractedText = try String(
            contentsOf: URL(fileURLWithPath: extractedDirectory).appendingPathComponent("chapter.txt"),
            encoding: .utf8
        )

        #expect(text == "7z正文内容")
        #expect(textWithPasswordArgument == "7z正文内容")
        #expect(extractedText == "7z正文内容")
        #else
        Issue.record("LibArchiveKit package is not linked")
        #endif
    }

    @Test func libArchiveDecryptsZipAndClassifiesBadPassword() throws {
        #if canImport(LibArchiveKit)
        let archiveURL = try Self.writeTemporaryArchive(
            base64: Self.encryptedZipTextFixtureBase64,
            fileExtension: "zip"
        )
        defer { try? FileManager.default.removeItem(at: archiveURL) }

        let entries = try LibArchiveReader.shared.readEntries(
            archivePath: archiveURL.path,
            password: "12345678"
        )

        #expect(entries.count == 2)
        #expect(String(data: entries[0].data, encoding: .utf8)?.hasPrefix("aaaaaaaa") == true)

        do {
            _ = try LibArchiveReader.shared.readEntries(
                archivePath: archiveURL.path,
                password: "wrong-password"
            )
            Issue.record("Expected invalid passphrase")
        } catch let error as LibArchiveError {
            guard case .invalidPassphrase = error else {
                Issue.record("Expected invalidPassphrase, got \(error)")
                return
            }
        }
        #else
        Issue.record("LibArchiveKit package is not linked")
        #endif
    }

    @Test func libArchiveClassifiesEncryptedSevenZipAsUnsupported() throws {
        #if canImport(LibArchiveKit)
        let archiveURL = try Self.writeTemporaryArchive(
            base64: Self.encryptedSevenZipTextFixtureBase64,
            fileExtension: "7z"
        )
        defer { try? FileManager.default.removeItem(at: archiveURL) }

        do {
            _ = try LibArchiveReader.shared.readEntries(
                archivePath: archiveURL.path,
                password: "12345678"
            )
            Issue.record("Expected unsupported encrypted 7z")
        } catch let error as LibArchiveError {
            guard case .unsupportedEncryption = error else {
                Issue.record("Expected unsupportedEncryption, got \(error)")
                return
            }
        }
        #else
        Issue.record("LibArchiveKit package is not linked")
        #endif
    }

    static let rarTextFixtureBase64 =
        "UmFyIRoHAQAzkrXlCgEFBgAFAQGAgAD3EqflHwICqAAGqACkgwIWO/FfV7UGeoAAAQlSRUFETUUubWQjIFVucmFyCgpBIGRlc2NyaXB0aW9uIG9mIHRoaXMgcGFja2FnZS4KHXdWUQMFBAA="

    static let sevenZipTextFixtureBase64 =
        "N3q8ryccAAQ6up7HEgAAAAAAAABiAAAAAAAAALuVqmgBAA03euato+aWh+WGheWuuQABBAYAAQkSAAcLAQABISEBAAwOAAgKAeH9" +
            "7yIAAAUBGQwAAAAAAAAAAAAAAAARGQBjAGgAYQBwAHQAZQByAC4AdAB4AHQAAAAZAgAAFAoBAIDhX4ab3twBFQYBACCApIEAAA=="

    static let encryptedZipTextFixtureBase64 =
        "UEsDBBQACQAIAMo0EEVH/dikHQAAAO8BAAAHABwAYmFyLnR4dFVUCQADzH3uU9J97lN1eAsAAQT1AQAABBQAAACld2smnTEmC09x" +
            "+bqahRXm+dDTscRjvYrb4NIfr1BLBwhH/dikHQAAAO8BAABQSwMEFAAJAAgA2DQQRevHk7QdAAAA7wEAAAcAHABmb28udHh0VVQJ" +
            "AAPofe5T6H3uU3V4CwABBPUBAAAEFAAAADvBwm4NuqnahQR3IuYt+0XuZd8/kBdUdfMECWs8UEsHCOvHk7QdAAAA7wEAAFBLAQIe" +
            "AxQACQAIAMo0EEVH/dikHQAAAO8BAAAHABgAAAAAAAEAAACkgQAAAABiYXIudHh0VVQFAAPMfe5TdXgLAAEE9QEAAAQUAAAAUEsB" +
            "Ah4DFAAJAAgA2DQQRevHk7QdAAAA7wEAAAcAGAAAAAAAAQAAAKSBbgAAAGZvby50eHRVVAUAA+h97lN1eAsAAQT1AQAABBQAAABQ" +
            "SwUGAAAAAAIAAgCaAAAA3AAAAAAA"

    static let encryptedSevenZipTextFixtureBase64 =
        "N3q8ryccAAOCr+qIEAAAAAAAAABhAAAAAAAAAFj/bGq5DYjQrC1ro1q75TXf0UHZAQQGAAEJEAAHCwEAAiQG8QcBClMH2WRtZJq/" +
            "DtUjAwEBBV0AAAEAAQAMCAQACAoBqGUyfgAABQEREQBiAGEAcgAuAHQAeAB0AAAAFAoBAACGNqh5sM4BFQYBACCAtIEAAA=="

    static func writeTemporaryArchive(base64: String, fileExtension pathExtension: String) throws -> URL {
        let data = try #require(Data(base64Encoded: base64))
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("mtsk-test-\(UUID().uuidString)")
            .appendingPathExtension(pathExtension)
        try data.write(to: url, options: [.atomic])
        return url
    }
}
