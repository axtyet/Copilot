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
            seed: 0xFF1C68BB,
            lightPrimary: 0xFF1E5FA7,
            darkPrimary: 0xFF5488BF
        ),
        KazumiThemeColor(
            id: "iosGreen",
            title: String(localized: "系统绿"),
            seed: 0xFF297C3D,
            lightPrimary: 0xFF276B38,
            darkPrimary: 0xFF559966
        ),
        KazumiThemeColor(
            id: "iosIndigo",
            title: String(localized: "系统靛蓝"),
            seed: 0xFF403EC1,
            lightPrimary: 0xFF514FC1,
            darkPrimary: 0xFF7C7AC0
        ),
        KazumiThemeColor(
            id: "iosOrange",
            title: String(localized: "系统橙"),
            seed: 0xFF946016,
            lightPrimary: 0xFF815517,
            darkPrimary: 0xFFBC8A48
        ),
        KazumiThemeColor(
            id: "iosPink",
            title: String(localized: "系统粉"),
            seed: 0xFFC91E3F,
            lightPrimary: 0xFFB5203D,
            darkPrimary: 0xFFC06576
        ),
        KazumiThemeColor(
            id: "iosPurple",
            title: String(localized: "系统紫"),
            seed: 0xFF9732CA,
            lightPrimary: 0xFF8A34B6,
            darkPrimary: 0xFF9E6EB8
        ),
        KazumiThemeColor(
            id: "iosRed",
            title: String(localized: "系统红"),
            seed: 0xFFC7271E,
            lightPrimary: 0xFFB32820,
            darkPrimary: 0xFFC06964
        ),
        KazumiThemeColor(
            id: "iosTeal",
            title: String(localized: "系统青"),
            seed: 0xFF287583,
            lightPrimary: 0xFF276672,
            darkPrimary: 0xFF5698A4
        ),
        KazumiThemeColor(
            id: "iosCyan",
            title: String(localized: "系统天蓝"),
            seed: 0xFF1D7198,
            lightPrimary: 0xFF1F6485,
            darkPrimary: 0xFF5191AF
        ),
        KazumiThemeColor(
            id: "iosMint",
            title: String(localized: "系统薄荷"),
            seed: 0xFF127C77,
            lightPrimary: 0xFF136966,
            darkPrimary: 0xFF4CA69E
        ),
        KazumiThemeColor(
            id: "iosYellow",
            title: String(localized: "系统黄"),
            seed: 0xFF826C13,
            lightPrimary: 0xFF6F5D14,
            darkPrimary: 0xFFA8933B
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
        "iosBlue": (light: 0xFFFFFFFF, dark: 0xFF0B141E),
        "iosGreen": (light: 0xFFFFFFFF, dark: 0xFF0F1A11),
        "iosIndigo": (light: 0xFFFFFFFF, dark: 0xFF0E0D1C),
        "iosOrange": (light: 0xFFFFFFFF, dark: 0xFF1E160B),
        "iosPink": (light: 0xFFFFFFFF, dark: 0xFF1D0C0F),
        "iosPurple": (light: 0xFFFFFFFF, dark: 0xFF160D1B),
        "iosRed": (light: 0xFFFFFFFF, dark: 0xFF1D0D0C),
        "iosTeal": (light: 0xFFFFFFFF, dark: 0xFF0E191B),
        "iosCyan": (light: 0xFFFFFFFF, dark: 0xFF0D171C),
        "iosMint": (light: 0xFFFFFFFF, dark: 0xFF0D1C1B),
        "iosYellow": (light: 0xFFFFFFFF, dark: 0xFF1E1A0B),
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
