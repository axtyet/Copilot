import Foundation

enum HardwareDecodeMode: String, CaseIterable, Identifiable, Sendable {
    case videotoolbox
    case videotoolboxCopy = "videotoolbox-copy"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .videotoolbox: String(localized: "直通")
        case .videotoolboxCopy: String(localized: "非直通")
        }
    }
}
