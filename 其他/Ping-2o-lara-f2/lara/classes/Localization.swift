//
//  Localization.swift
//  lara
//
//  Localization helpers for lara-f2 (English default, zh-Hans / zh-Hant).
//  UI literals are localized by standard iOS Localizable.strings lookup;
//  strings passed through helpers (alerts, headers, status callbacks) use L().
//

import Foundation

/// Localized lookup against the app bundle (respects the system language or
/// the in-app language override stored in AppleLanguages).
func L(_ key: String) -> String {
    guard !key.isEmpty else { return key }
    return NSLocalizedString(key, comment: "")
}

/// Localized format helper: LF("Exploit failed (code %d)", 3).
func LF(_ key: String, _ args: CVarArg...) -> String {
    return String(format: L(key), arguments: args)
}

/// In-app language picker options. "system" follows the iOS language order.
enum AppLanguage: String, CaseIterable, Identifiable {
    case system = "system"
    case english = "en"
    case simplifiedChinese = "zh-Hans"
    case traditionalChinese = "zh-Hant"

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return L("System Default")
        case .english: return "English"
        case .simplifiedChinese: return "简体中文 (Simplified Chinese)"
        case .traditionalChinese: return "繁體中文 (Traditional Chinese)"
        }
    }

    /// Persist the language choice. Takes effect on the next app launch.
    static func apply(_ raw: String) {
        let defaults = UserDefaults.standard
        if raw == AppLanguage.system.rawValue || raw.isEmpty {
            defaults.removeObject(forKey: "AppleLanguages")
        } else {
            defaults.set([raw], forKey: "AppleLanguages")
        }
        defaults.synchronize()
    }
}

/// Localize dynamic exploit status strings coming from the C bridge
/// (static statuses via the string table; progress templates via format keys).
func localizedStatus(_ status: String) -> String {
    if status.isEmpty { return status }
    let direct = L(status)
    if direct != status { return direct }

    if status.hasPrefix("Grooming leak memory: "), status.hasSuffix(" MB held") {
        let mid = status.dropFirst("Grooming leak memory: ".count).dropLast(" MB held".count)
        if let mb = Int(mid) {
            return LF("Grooming leak memory: %d MB held", mb)
        }
    }

    if status.hasPrefix("Slide pinned 0x") {
        let hex = String(status.dropFirst("Slide pinned ".count))
        if let v = UInt64(hex, radix: 16) {
            return LF("Slide pinned 0x%llx", v)
        }
    }

    if status.hasPrefix("Slide pin: ") {
        let pattern = #"^Slide pin: ([0-9.]+)s / ([0-9.]+)s, ([0-9]+) chains, best hits ([0-9]+)$"#
        if let regex = try? NSRegularExpression(pattern: pattern),
           let match = regex.firstMatch(in: status, range: NSRange(status.startIndex..., in: status)),
           match.numberOfRanges == 5,
           let r1 = Range(match.range(at: 1), in: status),
           let r2 = Range(match.range(at: 2), in: status),
           let r3 = Range(match.range(at: 3), in: status),
           let r4 = Range(match.range(at: 4), in: status),
           let e = Double(status[r1]), let b = Double(status[r2]),
           let chains = UInt64(status[r3]), let hits = Int(status[r4]) {
            return LF("Slide pin: %.0fs / %.0fs, %llu chains, best hits %d", e, b, chains, hits)
        }
    }

    return status
}
