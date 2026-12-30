import Foundation

/// An outbound mode a shortcut chose, kept until the tunnel and the app have each taken it: either may not be running.
enum ModeWish: String, CaseIterable {
    case tunnel, app

    static func leave(_ mode: String) throws {
        for taker in allCases { try Data(mode.utf8).write(to: taker.file(), options: .atomic) }
    }

    static func discard() {
        for taker in allCases { _ = taker.take() }
    }

    func take() -> String? {
        guard let file = try? file(), let data = try? Data(contentsOf: file) else { return nil }
        try? FileManager.default.removeItem(at: file)
        return String(decoding: data, as: UTF8.self)
    }

    func drop(unless mode: String?) {
        if let mode, let file = try? file(), (try? Data(contentsOf: file)) == Data(mode.utf8) { return }
        _ = take()
    }

    private func file() throws -> URL { try Shared.container().appendingPathComponent("mode-\(rawValue)") }
}
