import Foundation

enum Shared {
    static let messageSession = "session"
    static let messageMemory = "memory"
    static let messageMode = "mode"
    static let noticeURL = "url"

    /// The Core's home, which the app and the packet tunnel both read.
    static func home() throws -> URL {
        let home = try container().appendingPathComponent("home", isDirectory: true)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
        return home
    }

    /// Kept short: a Unix socket address holds 103 bytes.
    static func socket() throws -> URL { try container().appendingPathComponent("c.sock") }

    static func systemDNS() -> [String] {
        var buffer = [CChar](repeating: 0, count: 512)
        guard flc_system_dns(&buffer, buffer.count) > 0 else { return [] }
        return String(cString: buffer).split(separator: ",").map(String.init)
    }

    static func container() throws -> URL {
        let group = Bundle.main.object(forInfoDictionaryKey: "AppGroup") as? String ?? ""
        for candidate in [group] + profileGroups() {
            if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: candidate) {
                return url
            }
        }
        throw CoreError("App Group \(group) is unavailable")
    }

    /// Re-signing an IPA grants the groups of the signer's profile and leaves the one in Info.plist behind.
    private static func profileGroups() -> [String] {
        guard let file = Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision"),
            let data = try? Data(contentsOf: file),
            let start = data.range(of: Data("<?xml".utf8)),
            let end = data.range(of: Data("</plist>".utf8), in: start.lowerBound..<data.endIndex),
            let plist = try? PropertyListSerialization.propertyList(
                from: data[start.lowerBound..<end.upperBound], format: nil) as? [String: Any],
            let entitlements = plist["Entitlements"] as? [String: Any]
        else { return [] }
        return (entitlements["com.apple.security.application-groups"] as? [String] ?? []).sorted()
    }
}

/// What `encodeTunnelOptions` in lib/core/ios/tunnel_options.dart wrote for the packet tunnel.
struct TunnelOptions: Decodable {
    static let key = "options"
    let mtu: Int
    let congestionController: String
    let includedRoutes: [String]
    let excludedRoutes: [String]
}

struct CoreError: LocalizedError, CustomNSError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
    var errorUserInfo: [String: Any] { [NSLocalizedDescriptionKey: errorDescription ?? ""] }
}
