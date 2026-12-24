import CryptoKit
import Foundation

/// This is a single chapter execution checkpoint, never a complete TOC row.
struct ReaderOpeningSnapshot: Codable, Sendable {
    let chapter: ChapterItem
    let nextChapter: ChapterItem?
    let chapterListURL: String
    var bookContext: [String: String]
    let tocHTML: String?
    let ruleFingerprint: String
    var capturedAt: Date? = nil
    /// bookContext 里与 tocHTML 完全相同、已被去重的键；读取时还原，避免整页 HTML 存两份。
    var strippedContextKeys: [String]? = nil
}

actor ReaderOpeningSnapshotStore {
    static let shared = ReaderOpeningSnapshotStore()
    private let directory: URL

    init(directory: URL = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        .appendingPathComponent("ReaderOpeningSnapshots", isDirectory: true)) {
        self.directory = directory
    }

    private func file(sourceID: String, bookURL: String) -> URL {
        let key = SHA256.hash(data: Data("\(sourceID)::\(bookURL)".utf8)).map { String(format: "%02x", $0) }.joined()
        return directory.appendingPathComponent(key).appendingPathExtension("json")
    }

    func save(_ snapshot: ReaderOpeningSnapshot, bookURL: String) {
        guard !bookURL.isEmpty, !snapshot.chapter.isVolume else { return }
        var stored = snapshot
        if let html = snapshot.tocHTML, !html.isEmpty {
            let duplicated = ["tocHtml", "infoHtml"].filter { snapshot.bookContext[$0] == html }
            if !duplicated.isEmpty {
                duplicated.forEach { stored.bookContext[$0] = nil }
                stored.strippedContextKeys = duplicated
            }
        }
        guard let data = try? JSONEncoder().encode(stored) else { return }
        let target = file(sourceID: snapshot.chapter.sourceID, bookURL: bookURL)
        if let existingData = try? Data(contentsOf: target),
           let existing = try? JSONDecoder().decode(ReaderOpeningSnapshot.self, from: existingData),
           (existing.capturedAt ?? .distantPast) > (snapshot.capturedAt ?? .distantPast) { return }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: target, options: .atomic)
        // Keep checkpoints bounded independently of downloaded body caches.
        let files = (try? FileManager.default.contentsOfDirectory(at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        if files.count > 64 {
            let ordered = files.sorted {
                ((try? $0.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
                    < ((try? $1.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast)
            }
            for url in ordered.prefix(files.count - 64) { try? FileManager.default.removeItem(at: url) }
        }
    }

    func load(sourceID: String, bookURL: String, chapterURL: String, fingerprint: String) -> ReaderOpeningSnapshot? {
        guard let data = try? Data(contentsOf: file(sourceID: sourceID, bookURL: bookURL)),
              let snapshot = try? JSONDecoder().decode(ReaderOpeningSnapshot.self, from: data),
              snapshot.ruleFingerprint == fingerprint, snapshot.chapter.sourceID == sourceID,
              normalizedChapterURLMatchText(snapshot.chapter.url) == normalizedChapterURLMatchText(chapterURL)
        else { return nil }
        var restored = snapshot
        if let html = restored.tocHTML {
            for key in restored.strippedContextKeys ?? [] where restored.bookContext[key] == nil {
                restored.bookContext[key] = html
            }
            restored.strippedContextKeys = nil
        }
        return restored
    }
}

extension FetchChapterListUseCase {
    func readerOpeningSnapshot(sourceID: String, bookURL: String, chapterURL: String) async -> ReaderOpeningSnapshot? {
        guard let before = try? await sourceRepositoryForOpeningSnapshot(sourceID),
              let snapshot = await ReaderOpeningSnapshotStore.shared.load(sourceID: sourceID,
                bookURL: bookURL, chapterURL: chapterURL, fingerprint: Self.ruleFingerprint(before)),
              let after = try? await sourceRepositoryForOpeningSnapshot(sourceID),
              Self.ruleFingerprint(before) == Self.ruleFingerprint(after) else { return nil }
        return snapshot
    }

    func rememberReaderOpeningChapter(_ chapter: ChapterItem, nextChapter: ChapterItem?,
                                      chapterListURL: String, bookContext: [String: String],
                                      expectingFingerprint: String?, capturedAt: Date) async {
        guard !chapterListURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              let expectingFingerprint,
              let source = try? await sourceRepositoryForOpeningSnapshot(chapter.sourceID),
              Self.ruleFingerprint(source) == expectingFingerprint,
              let bookURL = bookContext["bookUrl"] ?? chapter.bookUrl, !bookURL.isEmpty else { return }
        let html = await ChapterListHTMLRuntimeStore.shared.get(sourceID: chapter.sourceID, chapterListURL: chapterListURL)
            ?? bookContext["tocHtml"]
        await ReaderOpeningSnapshotStore.shared.save(ReaderOpeningSnapshot(chapter: chapter,
            nextChapter: nextChapter, chapterListURL: chapterListURL, bookContext: bookContext,
            tocHTML: html, ruleFingerprint: Self.ruleFingerprint(source), capturedAt: capturedAt), bookURL: bookURL)
    }
}
