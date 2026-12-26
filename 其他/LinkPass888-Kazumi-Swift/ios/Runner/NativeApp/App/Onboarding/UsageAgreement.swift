import Foundation

enum UsageAgreement {
    static let version = 1

    enum LoadState: Equatable {
        case loading
        case loaded([String])
        case failed

        var isLoaded: Bool {
            if case .loaded = self { return true }
            return false
        }
    }

    static func load() async -> LoadState {
        guard let url = Bundle.main.url(
            forResource: "statements",
            withExtension: "txt",
            subdirectory: "statements"
        ), let text = try? String(contentsOf: url, encoding: .utf8) else {
            return .failed
        }
        let paragraphs = text
            .split(separator: "\n", omittingEmptySubsequences: true)
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return paragraphs.isEmpty ? .failed : .loaded(paragraphs)
    }
}
