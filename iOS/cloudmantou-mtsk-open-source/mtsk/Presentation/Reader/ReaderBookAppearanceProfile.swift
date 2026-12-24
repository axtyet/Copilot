import Foundation

struct ReaderBookAppearanceScope: Equatable, Sendable {
    let bookID: String
    let systemIsDark: Bool

    static func onlineBookID(_ bookID: String) -> String { "online-book::" + bookID }
}

struct ReaderBookAppearanceProfile: Codable, Equatable, Sendable {
    enum Mode: String, Codable, CaseIterable, Sendable {
        case system, day, night

        var title: String {
            switch self {
            case .system: return String(localized: "跟随系统")
            case .day: return String(localized: "固定白天")
            case .night: return String(localized: "固定夜间")
            }
        }

        func isDark(systemIsDark: Bool) -> Bool {
            switch self {
            case .system: return systemIsDark
            case .day: return false
            case .night: return true
            }
        }
    }

    struct Variant: Codable, Equatable, Sendable {
        var themeIndex: Int
        var customThemeID: String?
        var layout: ReaderLayoutPreferences

        init(themeIndex: Int, customThemeID: String? = nil, layout: ReaderLayoutPreferences) {
            self.themeIndex = themeIndex
            self.customThemeID = customThemeID
            self.layout = layout
        }
    }

    var enabled: Bool
    var mode: Mode
    var day: Variant
    var night: Variant

    private enum CodingKeys: String, CodingKey {
        case enabled, mode, day, night, layout
    }

    private struct RawVariant: Codable {
        var themeIndex: Int
        var customThemeID: String?
        var layout: ReaderLayoutPreferences?
    }

    init(enabled: Bool, mode: Mode, day: Variant, night: Variant) {
        self.enabled = enabled
        self.mode = mode
        self.day = day
        self.night = night
    }

    /// 兼容旧包仅包含 `day.layout` 或仅包含 `night.layout`（优先使用 `day.layout`，再回退顶层或 `night.layout`）。
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        enabled = try container.decode(Bool.self, forKey: .enabled)
        mode = try container.decode(Mode.self, forKey: .mode)
        let rawDay = try container.decode(RawVariant.self, forKey: .day)
        let rawNight = try container.decode(RawVariant.self, forKey: .night)
        let topLayout = try container.decodeIfPresent(ReaderLayoutPreferences.self, forKey: .layout)
        guard let fallbackLayout = rawDay.layout ?? topLayout ?? rawNight.layout else {
            throw DecodingError.dataCorruptedError(
                forKey: .day,
                in: container,
                debugDescription: "Missing day/night layout in ReaderBookAppearanceProfile"
            )
        }
        day = Variant(themeIndex: rawDay.themeIndex, customThemeID: rawDay.customThemeID, layout: rawDay.layout ?? fallbackLayout)
        night = Variant(themeIndex: rawNight.themeIndex, customThemeID: rawNight.customThemeID, layout: rawNight.layout ?? fallbackLayout)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(mode, forKey: .mode)
        try container.encode(day, forKey: .day)
        try container.encode(night, forKey: .night)
    }

    subscript(isDark: Bool) -> Variant {
        get { isDark ? night : day }
        set {
            if isDark { night = newValue }
            else { day = newValue }
        }
    }

    /// 白天与夜间共用同一套排版（以白天 `day.layout` 为准），日夜方案仅区分背景配色。
    var unifiedLayout: ReaderLayoutPreferences {
        get { day.layout }
        set {
            day.layout = newValue
            night.layout = newValue
        }
    }
}

struct ReaderBookAppearanceDraft: Identifiable, Sendable {
    enum ScopeTab: String, CaseIterable, Identifiable, Sendable {
        case global
        case book

        var id: String { rawValue }

        var title: String {
            switch self {
            case .global: return String(localized: "全部书籍")
            case .book: return String(localized: "仅当前书")
            }
        }
    }

    let bookID: String?
    let systemIsDark: Bool
    let globalProfileAtOpen: ReaderBookAppearanceProfile?
    var globalProfile: ReaderBookAppearanceProfile
    let bookProfileAtOpen: ReaderBookAppearanceProfile?
    var bookProfile: ReaderBookAppearanceProfile
    var initialTab: ScopeTab

    var id: String { bookID ?? "global" }
}

struct BackupGlobalAppearanceRestoreFallback: Equatable, Sendable {
    var dayFellBack: Bool = false
    var nightFellBack: Bool = false

    var hasFallback: Bool { dayFellBack || nightFellBack }

    var noticeMessage: String? {
        switch (dayFellBack, nightFellBack) {
        case (true, true):
            return String(localized: "全局白天和夜间自定义背景在本机未找到对应资源，已自动回退为默认预设")
        case (true, false):
            return String(localized: "全局白天自定义背景在本机未找到对应资源，已自动回退为默认预设")
        case (false, true):
            return String(localized: "全局夜间自定义背景在本机未找到对应资源，已自动回退为默认预设")
        case (false, false):
            return nil
        }
    }
}
