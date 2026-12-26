import Foundation
import SwiftUI
import Synchronization
import UIKit

struct KazumiThemeColor: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let seed: UInt32
    let lightPrimary: UInt32
    let darkPrimary: UInt32

    static let standard = KazumiThemeColor(
        id: "default",
        title: String(localized: "默认"),
        seed: 0xFF4CAF50,
        lightPrimary: 0xFF3B6939,
        darkPrimary: 0xFFA1D39A
    )

    static let all: [KazumiThemeColor] = [
        .standard,
        KazumiThemeColor(
            id: "teal",
            title: String(localized: "青色"),
            seed: 0xFF009688,
            lightPrimary: 0xFF006A60,
            darkPrimary: 0xFF82D5C8
        ),
        KazumiThemeColor(
            id: "blue",
            title: String(localized: "蓝色"),
            seed: 0xFF2196F3,
            lightPrimary: 0xFF36618E,
            darkPrimary: 0xFFA0CAFD
        ),
        KazumiThemeColor(
            id: "indigo",
            title: String(localized: "靛蓝色"),
            seed: 0xFF3F51B5,
            lightPrimary: 0xFF515B92,
            darkPrimary: 0xFFBAC3FF
        ),
        KazumiThemeColor(
            id: "violet",
            title: String(localized: "紫罗兰色"),
            seed: 0xFF6750A4,
            lightPrimary: 0xFF65558F,
            darkPrimary: 0xFFCFBDFE
        ),
        KazumiThemeColor(
            id: "pink",
            title: String(localized: "粉红色"),
            seed: 0xFFE91E63,
            lightPrimary: 0xFF8E4957,
            darkPrimary: 0xFFFFB2BE
        ),
        KazumiThemeColor(
            id: "yellow",
            title: String(localized: "黄色"),
            seed: 0xFFFFEB3B,
            lightPrimary: 0xFF685F12,
            darkPrimary: 0xFFD4C871
        ),
        KazumiThemeColor(
            id: "orange",
            title: String(localized: "橙色"),
            seed: 0xFFFF9800,
            lightPrimary: 0xFF855318,
            darkPrimary: 0xFFFDB975
        ),
        KazumiThemeColor(
            id: "deepOrange",
            title: String(localized: "深橙色"),
            seed: 0xFFFF5722,
            lightPrimary: 0xFF8F4C38,
            darkPrimary: 0xFFFFB5A0
        ),
        KazumiThemeColor(
            id: "iosBlue",
            title: String(localized: "系统蓝"),
            seed: 0xFF007AFF,
            lightPrimary: 0xFF007AFF,
            darkPrimary: 0xFF0A84FF
        ),
        KazumiThemeColor(
            id: "iosGreen",
            title: String(localized: "系统绿"),
            seed: 0xFF34C759,
            lightPrimary: 0xFF34C759,
            darkPrimary: 0xFF30D158
        ),
        KazumiThemeColor(
            id: "iosIndigo",
            title: String(localized: "系统靛蓝"),
            seed: 0xFF5856D6,
            lightPrimary: 0xFF5856D6,
            darkPrimary: 0xFF5E5CE6
        ),
        KazumiThemeColor(
            id: "iosOrange",
            title: String(localized: "系统橙"),
            seed: 0xFFFF9500,
            lightPrimary: 0xFFFF9500,
            darkPrimary: 0xFFFF9F0A
        ),
        KazumiThemeColor(
            id: "iosPink",
            title: String(localized: "系统粉"),
            seed: 0xFFFF2D55,
            lightPrimary: 0xFFFF2D55,
            darkPrimary: 0xFFFF375F
        ),
        KazumiThemeColor(
            id: "iosPurple",
            title: String(localized: "系统紫"),
            seed: 0xFFAF52DE,
            lightPrimary: 0xFFAF52DE,
            darkPrimary: 0xFFBF5AF2
        ),
        KazumiThemeColor(
            id: "iosRed",
            title: String(localized: "系统红"),
            seed: 0xFFFF3B30,
            lightPrimary: 0xFFFF3B30,
            darkPrimary: 0xFFFF453A
        ),
        KazumiThemeColor(
            id: "iosTeal",
            title: String(localized: "系统青"),
            seed: 0xFF30B0C7,
            lightPrimary: 0xFF30B0C7,
            darkPrimary: 0xFF40C8E0
        ),
        KazumiThemeColor(
            id: "iosCyan",
            title: String(localized: "系统天蓝"),
            seed: 0xFF32ADE6,
            lightPrimary: 0xFF32ADE6,
            darkPrimary: 0xFF64D2FF
        ),
        KazumiThemeColor(
            id: "iosMint",
            title: String(localized: "系统薄荷"),
            seed: 0xFF00C7BE,
            lightPrimary: 0xFF00C7BE,
            darkPrimary: 0xFF63E6BE
        ),
        KazumiThemeColor(
            id: "iosYellow",
            title: String(localized: "系统黄"),
            seed: 0xFFFFCC00,
            lightPrimary: 0xFFFFCC00,
            darkPrimary: 0xFFFFD60A
        ),
    ]

    // MARK: - 强调色前景色

    func onPrimary(dark: Bool) -> UInt32 {
        let tones = Self.onPrimaryTones[id] ?? Self.onPrimaryTones[KazumiThemeColor.standard.id]
        guard let tones else { return dark ? 0xFF000000 : 0xFFFFFFFF }
        return dark ? tones.dark : tones.light
    }

    private static let onPrimaryTones: [String: (light: UInt32, dark: UInt32)] = [
        "default": (light: 0xFFFFFFFF, dark: 0xFF0A390F),
        "teal": (light: 0xFFFFFFFF, dark: 0xFF003731),
        "blue": (light: 0xFFFFFFFF, dark: 0xFF003258),
        "indigo": (light: 0xFFFFFFFF, dark: 0xFF222C61),
        "violet": (light: 0xFFFFFFFF, dark: 0xFF36275D),
        "pink": (light: 0xFFFFFFFF, dark: 0xFF561D2A),
        "yellow": (light: 0xFFFFFFFF, dark: 0xFF363100),
        "orange": (light: 0xFFFFFFFF, dark: 0xFF4A2800),
        "deepOrange": (light: 0xFFFFFFFF, dark: 0xFF561F0F),
        "iosBlue": (light: 0xFFFFFFFF, dark: 0xFFFFFFFF),
        "iosGreen": (light: 0xFF000000, dark: 0xFF000000),
        "iosIndigo": (light: 0xFFFFFFFF, dark: 0xFFFFFFFF),
        "iosOrange": (light: 0xFF000000, dark: 0xFF000000),
        "iosPink": (light: 0xFFFFFFFF, dark: 0xFFFFFFFF),
        "iosPurple": (light: 0xFFFFFFFF, dark: 0xFFFFFFFF),
        "iosRed": (light: 0xFFFFFFFF, dark: 0xFFFFFFFF),
        "iosTeal": (light: 0xFF000000, dark: 0xFF000000),
        "iosCyan": (light: 0xFF000000, dark: 0xFF000000),
        "iosMint": (light: 0xFF000000, dark: 0xFF000000),
        "iosYellow": (light: 0xFF000000, dark: 0xFF000000),
    ]

    // MARK: - ARGB 工具

    static func swiftUIColor(_ argb: UInt32) -> Color {
        Color(uiColor: color(argb))
    }

    static func named(_ id: String) -> KazumiThemeColor {
        if let match = all.first(where: { $0.id == id }) {
            return match
        }
        if let argb = parseARGB(id), let match = all.first(where: { $0.seed == argb }) {
            return match
        }
        return Self.standard
    }

    private static func parseARGB(_ text: String) -> UInt32? {
        var value = text.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if value.hasPrefix("#") { value.removeFirst() }
        if value.hasPrefix("0x") { value.removeFirst(2) }
        guard value.count == 6 || value.count == 8 else { return nil }
        guard let parsed = UInt32(value, radix: 16) else { return nil }
        return value.count == 6 ? 0xFF00_0000 | parsed : parsed
    }

    @MainActor
    static var current: KazumiThemeColor = .standard

    private static let oledEnhanceStorage = Mutex(false)
    static var oledEnhance: Bool {
        get { oledEnhanceStorage.withLock { $0 } }
        set { oledEnhanceStorage.withLock { $0 = newValue } }
    }

    static func color(_ argb: UInt32) -> UIColor {
        UIColor(
            red: CGFloat((argb >> 16) & 0xFF) / 255,
            green: CGFloat((argb >> 8) & 0xFF) / 255,
            blue: CGFloat(argb & 0xFF) / 255,
            alpha: CGFloat((argb >> 24) & 0xFF) / 255
        )
    }
}
