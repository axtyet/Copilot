import Foundation

/// "Off on these Wi-Fi networks" (Settings): the names, and what iOS does
/// by itself with them. Foundation only, so it is tested without a VPN;
/// OnDemand (VPNController.swift) hands the rules to iOS, which follows
/// them with the app closed. The app cannot read the Wi-Fi's name (that
/// takes an entitlement), so people write it.
enum WiFiOff {
    static let key = "wifiOff"
    /// The longest Wi-Fi name, in bytes (IEEE 802.11).
    static let longest = 32

    static var names: [String] {
        get { UserDefaults.standard.stringArray(forKey: key) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: key) }
    }

    enum Refused: Error, Equatable {
        case empty, tooLong, listed
    }

    /// The list with name added at the end. Names keep their case: iOS
    /// compares them as they are.
    static func adding(_ name: String, to names: [String]) -> Result<[String], Refused> {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        if name.isEmpty { return .failure(.empty) }
        if name.utf8.count > longest { return .failure(.tooLong) }
        if !Set(spellings(name)).isDisjoint(with: names) { return .failure(.listed) }
        return .success(names + [name])
    }

    /// A name and, when it has an apostrophe, the name with the other kind:
    /// an iPhone's hotspot is "Ann’s iPhone", which people write with '.
    static func spellings(_ name: String) -> [String] {
        let straight = name.replacingOccurrences(of: "\u{2019}", with: "'")
        let curly = name.replacingOccurrences(of: "'", with: "\u{2019}")
        return straight == curly ? [name] : [straight, curly]
    }

    /// What iOS does by itself while Linker is on.
    enum Rule: Equatable {
        /// Turn the VPN off on these Wi-Fi networks.
        case disconnect([String])
        /// Turn it on when something needs the network.
        case connect
    }

    /// The rules, in the order iOS tries them (the first that matches wins):
    /// off on the listed networks, on everywhere else. "Always on" and the
    /// kill switch need only the second; with none of the three, iOS does
    /// nothing by itself.
    static func rules(off names: [String], alwaysOn: Bool, killSwitch: Bool) -> [Rule] {
        if names.isEmpty { return alwaysOn || killSwitch ? [.connect] : [] }
        return [.disconnect(names.flatMap(spellings)), .connect]
    }
}
