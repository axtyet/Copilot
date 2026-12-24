import Foundation

/// A typed, user-facing feedback value shared by feature view models and UI.
///
/// Keeping the level separate from the message prevents successful mutations
/// from being represented as red error text while preserving the existing
/// string-based error properties for feature-specific empty/error states.
enum AppNoticeLevel: String, Equatable, Sendable {
    case success
    case info
    case warning
    case error
}

struct AppNotice: Identifiable, Equatable, Sendable {
    let level: AppNoticeLevel
    let message: String

    var id: String {
        "\(level.rawValue):\(message)"
    }

    init(level: AppNoticeLevel, message: String) {
        self.level = level
        self.message = message
    }

    static func success(_ message: String) -> AppNotice {
        AppNotice(level: .success, message: message)
    }

    static func info(_ message: String) -> AppNotice {
        AppNotice(level: .info, message: message)
    }

    static func warning(_ message: String) -> AppNotice {
        AppNotice(level: .warning, message: message)
    }

    static func error(_ message: String) -> AppNotice {
        AppNotice(level: .error, message: message)
    }
}
