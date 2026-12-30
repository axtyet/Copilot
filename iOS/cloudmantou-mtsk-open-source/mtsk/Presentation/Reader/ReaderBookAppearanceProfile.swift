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
        var wallpaperIndex: Int?
        var wallpaperCustomID: String?

        init(
            themeIndex: Int,
            customThemeID: String? = nil,
            layout: ReaderLayoutPreferences,
            wallpaperIndex: Int? = nil,
            wallpaperCustomID: String? = nil
        ) {
            self.themeIndex = themeIndex
            self.customThemeID = customThemeID
            self.layout = layout
            self.wallpaperIndex = wallpaperIndex
            self.wallpaperCustomID = wallpaperCustomID
        }
    }

    var enabled: Bool
    var mode: Mode
    var day: Variant
    var night: Variant
    /// 日夜共用的壁纸索引；nil 表示无壁纸（只显示配色主题底色）。
    var wallpaperIndex: Int?
    /// 自定义壁纸的 UUID，跨设备恢复时用于重新匹配本机索引。
    var wallpaperCustomID: String?
    /// 非 nil 表示该方案已使用「独立壁纸槽」；旧方案为 nil，解析时按旧变体索引推导。
    var wallpaperVersion: Int?
    func wallpaperIndex(for isDark: Bool) -> Int? {
        (wallpaperVersion ?? 0) >= 2 ? self[isDark].wallpaperIndex : wallpaperIndex
    }

    /// 首次分开选择时，把共用壁纸复制到两个时段，再修改目标时段。
    mutating func separateWallpapers() {
        guard (wallpaperVersion ?? 0) < 2 else { return }
        day.wallpaperIndex = wallpaperIndex
        night.wallpaperIndex = wallpaperIndex
        day.wallpaperCustomID = wallpaperCustomID
        night.wallpaperCustomID = wallpaperCustomID
        wallpaperIndex = nil
        wallpaperCustomID = nil
        wallpaperVersion = 2
    }


    private enum CodingKeys: String, CodingKey {
        case enabled, mode, day, night, layout
        case wallpaperIndex, wallpaperCustomID, wallpaperVersion
    }

    private struct RawVariant: Codable {
        var themeIndex: Int
        var customThemeID: String?
        var layout: ReaderLayoutPreferences?
        var wallpaperIndex: Int?
        var wallpaperCustomID: String?
    }

    init(
        enabled: Bool,
        mode: Mode,
        day: Variant,
        night: Variant,
        wallpaperIndex: Int? = nil,
        wallpaperCustomID: String? = nil,
        wallpaperVersion: Int? = nil
    ) {
        self.enabled = enabled
        self.mode = mode
        self.day = day
        self.night = night
        self.wallpaperIndex = wallpaperIndex
        self.wallpaperCustomID = wallpaperCustomID
        self.wallpaperVersion = wallpaperVersion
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
        day = Variant(
            themeIndex: rawDay.themeIndex,
            customThemeID: rawDay.customThemeID,
            layout: rawDay.layout ?? fallbackLayout,
            wallpaperIndex: rawDay.wallpaperIndex,
            wallpaperCustomID: rawDay.wallpaperCustomID
        )
        night = Variant(
            themeIndex: rawNight.themeIndex,
            customThemeID: rawNight.customThemeID,
            layout: rawNight.layout ?? fallbackLayout,
            wallpaperIndex: rawNight.wallpaperIndex,
            wallpaperCustomID: rawNight.wallpaperCustomID
        )
        wallpaperIndex = try container.decodeIfPresent(Int.self, forKey: .wallpaperIndex)
        wallpaperCustomID = try container.decodeIfPresent(String.self, forKey: .wallpaperCustomID)
        wallpaperVersion = try container.decodeIfPresent(Int.self, forKey: .wallpaperVersion)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(enabled, forKey: .enabled)
        try container.encode(mode, forKey: .mode)
        try container.encode(day, forKey: .day)
        try container.encode(night, forKey: .night)
        try container.encodeIfPresent(wallpaperIndex, forKey: .wallpaperIndex)
        try container.encodeIfPresent(wallpaperCustomID, forKey: .wallpaperCustomID)
        try container.encodeIfPresent(wallpaperVersion, forKey: .wallpaperVersion)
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
    var wallpaperFellBack: Bool = false
    /// 默认作用域（未启用单书 / 全局方案时）的日 / 夜自定义配色主题与自定义壁纸回退标记。
    var standardDayFellBack: Bool = false
    var standardNightFellBack: Bool = false
    var standardWallpaperFellBack: Bool = false

    var hasFallback: Bool {
        dayFellBack || nightFellBack || wallpaperFellBack
            || standardDayFellBack || standardNightFellBack || standardWallpaperFellBack
    }

    var noticeMessage: String? {
        var parts: [String] = []
        switch (dayFellBack, nightFellBack) {
        case (true, true):
            parts.append(String(localized: "全局白天和夜间自定义背景在本机未找到对应资源，已自动回退为默认预设"))
        case (true, false):
            parts.append(String(localized: "全局白天自定义背景在本机未找到对应资源，已自动回退为默认预设"))
        case (false, true):
            parts.append(String(localized: "全局夜间自定义背景在本机未找到对应资源，已自动回退为默认预设"))
        case (false, false):
            break
        }
        if wallpaperFellBack {
            parts.append(String(localized: "全局自定义壁纸在本机未找到对应资源，已自动回退为无壁纸"))
        }
        if standardDayFellBack {
            parts.append(String(localized: "默认日间自定义配色主题在本机未找到对应资源，已自动回退为默认预设"))
        }
        if standardNightFellBack {
            parts.append(String(localized: "默认夜间自定义配色主题在本机未找到对应资源，已自动回退为默认预设"))
        }
        if standardWallpaperFellBack {
            parts.append(String(localized: "默认自定义壁纸在本机未找到对应资源，已自动回退为无壁纸"))
        }
        return parts.isEmpty ? nil : parts.joined(separator: "；")
    }
}
