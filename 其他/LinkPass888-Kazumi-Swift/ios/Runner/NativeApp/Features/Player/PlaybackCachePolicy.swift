import Foundation
import Network

enum LowMemoryMode: String, CaseIterable, Identifiable {
    case auto
    case always
    case never

    var id: String { rawValue }

    var label: String {
        switch self {
        case .auto: String(localized: "跟随网络")
        case .always: String(localized: "始终开启")
        case .never: String(localized: "始终关闭")
        }
    }

    var detail: String {
        switch self {
        case .auto: String(localized: "移动数据自动开启，Wi-Fi 自动关闭")
        case .always: String(localized: "所有网络均减少缓存，降低内存占用")
        case .never: String(localized: "使用完整缓存，移动数据下也不自动开启")
        }
    }

    func status(isMetered: Bool) -> String {
        switch self {
        case .auto:
            isMetered ? String(localized: "已自动开启 · 移动数据下减少缓存") : String(localized: "已自动关闭 · 非移动网络使用完整缓存")
        case .always:
            String(localized: "已手动开启 · 所有网络均减少缓存")
        case .never:
            isMetered ? String(localized: "已手动关闭 · 移动数据使用完整缓存") : String(localized: "已手动关闭 · 使用完整缓存")
        }
    }

    func isEnabled(isMetered: Bool, isLocalPlayback: Bool) -> Bool {
        switch self {
        case .auto: isMetered && !isLocalPlayback
        case .always: true
        case .never: false
        }
    }
}

@MainActor
final class MeteredNetworkMonitor {
    static let shared = MeteredNetworkMonitor()

    private let monitor = NWPathMonitor()
    private let queue = DispatchQueue(label: "kazumi.metered-network")
    private(set) var isMetered = false

    private init() {
        monitor.pathUpdateHandler = { [weak self] path in
            let metered = path.isExpensive || path.isConstrained
            guard path.status == .satisfied else { return }
            Task { @MainActor in
                guard let self, self.isMetered != metered else { return }
                self.isMetered = metered
                self.onChange?()
            }
        }
        monitor.start(queue: queue)
    }

    var onChange: (() -> Void)?
}

enum PlaybackCachePolicy {
    static let fullBytes = 192 * 1024 * 1024
    static let fullBackBytes = 64 * 1024 * 1024
    static let lowMemoryBytes = 16 * 1024 * 1024
    static let lowMemoryBackBytes = 4 * 1024 * 1024

    static func bytes(mode: LowMemoryMode, isMetered: Bool, isLocalPlayback: Bool) -> Int {
        mode.isEnabled(isMetered: isMetered, isLocalPlayback: isLocalPlayback)
            ? lowMemoryBytes
            : fullBytes
    }

    static func backBytes(forForwardBytes forwardBytes: Int) -> Int {
        forwardBytes <= lowMemoryBytes ? lowMemoryBackBytes : fullBackBytes
    }
}
