import Combine
import Foundation

@MainActor
final class LocalBookPagingStore: ObservableObject {
    @Published private(set) var chapters: [Int: LocalBookPublicationChapter] = [:]
    @Published private(set) var error: String?
    private let worker: LocalBookPublicationReader
    private var ticket = 0
    private var loadedTransform: ReadAloudTextTransform?
    private var loadedPDFDisplayMode: LocalPDFDisplayMode?
    init(book: LocalBook) { worker = LocalBookPublicationReader(book: book) }

    func resolveFootnote(_ note: LocalBookPublicationChapter.FootnoteData) async -> LocalBookPublicationChapter.FootnoteData? {
        try? await worker.resolveFootnote(note)
    }

    func prepareChapter(
        _ index: Int,
        transform: ReadAloudTextTransform,
        pdfDisplayMode: LocalPDFDisplayMode = .original
    ) async -> Bool {
        guard loadedTransform == transform, loadedPDFDisplayMode == pdfDisplayMode else { return false }
        if chapters[index] != nil { return true }
        guard let content = try? await worker.chapter(at: index, transform: transform, pdfDisplayMode: pdfDisplayMode),
              !Task.isCancelled, loadedTransform == transform, loadedPDFDisplayMode == pdfDisplayMode else { return false }
        chapters[index] = content
        return true
    }

    func cancelPendingLoad() {
        ticket += 1
        error = nil
    }

    func load(
        index: Int,
        count: Int,
        transform: ReadAloudTextTransform,
        pdfDisplayMode: LocalPDFDisplayMode = .original
    ) async {
        ticket += 1
        let request = ticket
        error = nil
        do {
            if loadedTransform != transform || loadedPDFDisplayMode != pdfDisplayMode {
                chapters.removeAll()
                loadedTransform = transform
                loadedPDFDisplayMode = pdfDisplayMode
            }
            if chapters[index] == nil {
                let current = try await worker.chapter(at: index, transform: transform, pdfDisplayMode: pdfDisplayMode)
                try Task.checkCancellation()
                guard ticket == request else { return }
                chapters[index] = current
            }
            for adjacent in [index + 1, index - 1] where (0..<count).contains(adjacent) {
                if chapters[adjacent] == nil,
                   let value = try? await worker.chapter(at: adjacent, transform: transform, pdfDisplayMode: pdfDisplayMode) {
                    try Task.checkCancellation()
                    guard ticket == request else { return }
                    chapters[adjacent] = value
                }
            }
            chapters = chapters.filter { abs($0.key - index) <= 1 }
        } catch is CancellationError {
        } catch {
            guard ticket == request else { return }
            self.error = error.localizedDescription
        }
    }
}
