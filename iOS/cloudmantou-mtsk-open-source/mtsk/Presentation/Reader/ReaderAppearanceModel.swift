import SwiftUI

/// 阅读外观的明暗模式：唯一决定当前是日间、夜间还是跟随系统的状态。
/// 切换它只切换所用的配色主题，不再改动壁纸；选择主题 / 壁纸也不会改写它。
enum ReaderDayNightMode: String, Codable, CaseIterable, Identifiable, Sendable {
    case day
    case night
    case system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .day: return String(localized: "日间")
        case .night: return String(localized: "夜间")
        case .system: return String(localized: "跟随系统")
        }
    }

    func isDark(systemIsDark: Bool) -> Bool {
        switch self {
        case .day: return false
        case .night: return true
        case .system: return systemIsDark
        }
    }

    var profileMode: ReaderBookAppearanceProfile.Mode {
        switch self {
        case .day: return .day
        case .night: return .night
        case .system: return .system
        }
    }
}

extension ReaderBookAppearanceProfile.Mode {
    var readerDayNightMode: ReaderDayNightMode {
        switch self {
        case .day: return .day
        case .night: return .night
        case .system: return .system
        }
    }
}

/// 配色主题：只属于一种明暗。决定正文色、次级文字色，以及没有壁纸时的底色。
struct ReaderColorTheme: Identifiable, Equatable {
    let id: String
    let title: String
    let textColor: Color
    let subTextColor: Color
    let baseColor: Color
    let isDark: Bool
    let storageIndex: Int
    /// 原「纹理 / 木质纹理」等带平铺纹的纯色主题仍需 Pro。
    let requiresPro: Bool
    let isCustom: Bool
    /// 自定义配色主题的 UUID 字符串；内置主题为 nil。
    let customThemeID: String?
    let shouldTileImage: Bool
    let backgroundStyle: ReaderBackgroundStyle?

    init(option: ReaderThemeOption, customThemeID: String? = nil) {
        self.id = option.id
        self.title = option.title
        self.textColor = option.textColor
        self.subTextColor = option.subTextColor
        self.baseColor = option.fallbackBackgroundColor
        self.isDark = option.isDark
        self.storageIndex = option.storageIndex
        self.requiresPro = option.requiresProWallpaper
        self.isCustom = option.isCustom
        self.customThemeID = customThemeID
        self.shouldTileImage = option.shouldTileImage
        self.backgroundStyle = option.backgroundStyle
    }

    /// 无壁纸时直接作为渲染外观使用。
    var option: ReaderThemeOption {
        ReaderThemeOption(
            id: id,
            title: title,
            textColor: textColor,
            subTextColor: subTextColor,
            fallbackBackgroundColor: baseColor,
            isDark: isDark,
            storageIndex: storageIndex,
            shouldTileImage: shouldTileImage,
            customImageFileName: nil,
            customBundledImageName: nil,
            backgroundStyle: backgroundStyle,
            isCustom: isCustom,
            imageOpacity: nil
        )
    }
}

extension ReaderColorTheme {
    static let dayFallbackIndex = 12
    static let nightFallbackIndex = 11

    /// 内置纯色 / 纹理主题：由现有 `ReaderThemeOption.presets` 中不带整页图片的项生成。
    static let builtIns: [ReaderColorTheme] = ReaderThemeOption.presets.compactMap { option in
        guard option.customBundledImageName == nil, option.customImageFileName == nil else { return nil }
        return ReaderColorTheme(option: option)
    }

    static func builtIn(index: Int) -> ReaderColorTheme? {
        builtIns.first { $0.storageIndex == index }
    }
}

/// 壁纸：只决定背景图，不带明暗与文字颜色。
/// 在日间 / 夜间模式下通过呈现浓度适配可读性：浅纸夜间压暗、深纸日间淡化。
struct ReaderWallpaper: Identifiable, Equatable {
    let id: String
    let title: String
    let storageIndex: Int
    /// 内置纸张资源名。
    let assetName: String?
    /// 「我的图片」落盘文件名。
    let customFileName: String?
    let style: ReaderBackgroundStyle
    /// 壁纸自身色调：true 为浅色，false 为深色。
    let isLightTone: Bool
    let isCustom: Bool
    let requiresPro: Bool
    /// 自定义壁纸的 UUID 字符串；内置壁纸为 nil。
    let customThemeID: String?

    /// 浅色壁纸日间原样、夜间压暗到约三成，叠在夜间主题深底色上仍能看清浅色正文。
    static let lightDayOpacity = 1.0
    static let lightNightOpacity = 0.30
    /// 深色壁纸夜间原样、日间淡化到约三成，叠在日间主题浅底色上仍能看清深色正文。
    static let darkDayOpacity = 0.30
    static let darkNightOpacity = 1.0

    func opacity(isDark: Bool) -> Double {
        if isLightTone {
            return isDark ? Self.lightNightOpacity : Self.lightDayOpacity
        }
        return isDark ? Self.darkNightOpacity : Self.darkDayOpacity
    }

    var dayOpacity: Double { opacity(isDark: false) }
    var nightOpacity: Double { opacity(isDark: true) }

    init(builtinOption option: ReaderThemeOption, assetName: String) {
        self.id = option.id
        self.title = option.title
        self.storageIndex = option.storageIndex
        self.assetName = assetName
        self.customFileName = nil
        self.style = option.backgroundStyle ?? .fill
        self.isLightTone = !option.isDark
        self.isCustom = false
        self.requiresPro = option.requiresProWallpaper
        self.customThemeID = nil
    }

    init(imported theme: ReaderImportedTheme, isLightTone: Bool) {
        self.id = theme.id.uuidString
        self.title = theme.title
        self.storageIndex = theme.storageIndex
        self.assetName = theme.bundledImageName
        self.customFileName = theme.imageFileName
        self.style = theme.style
        self.isLightTone = isLightTone
        self.isCustom = true
        self.requiresPro = true
        self.customThemeID = theme.id.uuidString
    }
}

extension ReaderWallpaper {
    /// 内置壁纸：现有 `ReaderThemeOption.presets` 中带整页纸张图的项（素纸、深宵）。
    static let builtIns: [ReaderWallpaper] = ReaderThemeOption.presets.compactMap { option in
        guard let assetName = option.customBundledImageName else { return nil }
        return ReaderWallpaper(builtinOption: option, assetName: assetName)
    }
}

/// 一个作用域（默认设置 / 全局方案 / 单书方案）的完整外观选择。
/// 明暗模式、日间 / 夜间配色主题、壁纸三者互相独立：壁纸是日夜共用的一张。
struct ReaderAppearanceSelection: Equatable, Sendable {
    var mode: ReaderDayNightMode
    var dayThemeIndex: Int
    var nightThemeIndex: Int
    var wallpaperIndex: Int?
    var wallpaperCustomID: String?
    /// false 表示来自旧版单书 / 全局方案（没有独立壁纸槽）：
    /// 解析时把旧变体主题索引归类，并只按规则推导出一张稳定的共用壁纸。
    var hasExplicitWallpaper: Bool

    init(
        mode: ReaderDayNightMode,
        dayThemeIndex: Int,
        nightThemeIndex: Int,
        wallpaperIndex: Int? = nil,
        wallpaperCustomID: String? = nil,
        hasExplicitWallpaper: Bool = true
    ) {
        self.mode = mode
        self.dayThemeIndex = dayThemeIndex
        self.nightThemeIndex = nightThemeIndex
        self.wallpaperIndex = wallpaperIndex
        self.wallpaperCustomID = wallpaperCustomID
        self.hasExplicitWallpaper = hasExplicitWallpaper
    }
}

/// 一次解析的结果：当前生效明暗、所用配色主题、叠加的壁纸（可为空）。
struct ReaderResolvedAppearance: Equatable {
    let isDark: Bool
    let palette: ReaderColorTheme
    let wallpaper: ReaderWallpaper?

    var wallpaperOpacity: Double {
        wallpaper?.opacity(isDark: isDark) ?? 0
    }

    /// 兼容现有渲染管线的组合外观：配色字段来自配色主题，图片 / 浓度来自壁纸。
    /// 无壁纸时等价于配色主题本身（id / storageIndex 与配色主题一致）。
    var option: ReaderThemeOption {
        guard let wallpaper else { return palette.option }
        return ReaderThemeOption(
            id: "\(palette.id)@\(wallpaper.id)",
            title: "\(palette.title)·\(wallpaper.title)",
            textColor: palette.textColor,
            subTextColor: palette.subTextColor,
            fallbackBackgroundColor: palette.baseColor,
            isDark: isDark,
            storageIndex: palette.storageIndex,
            shouldTileImage: wallpaper.style == .tile,
            customImageFileName: wallpaper.customFileName,
            customBundledImageName: wallpaper.assetName,
            backgroundStyle: wallpaper.style,
            isCustom: palette.isCustom || wallpaper.isCustom,
            imageOpacity: wallpaper.opacity(isDark: isDark)
        )
    }
}
