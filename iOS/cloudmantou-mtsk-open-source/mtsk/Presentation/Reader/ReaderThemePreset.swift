//
//  ReaderThemePreset.swift
//  mtsk
//
//  Created by Codex on 2026/5/5.
//

import SwiftUI

struct ReaderThemeOption: Identifiable, Equatable {
    let id: String
    let title: String
    let textColor: Color
    let subTextColor: Color
    let fallbackBackgroundColor: Color
    let isDark: Bool
    let storageIndex: Int
    let shouldTileImage: Bool
    var customImageFileName: String? = nil
    var customBundledImageName: String? = nil
    var backgroundStyle: ReaderBackgroundStyle? = nil
    var isCustom = false
    /// 背景图叠在底色上的浓度（0.1…1）。nil 表示按默认：深色主题压到 `defaultDarkImageOpacity`，浅色主题原样。
    var imageOpacity: Double? = nil

    /// 基础配色沿用原有纸张效果，装饰纸纹和带图片的自定义背景需要 Pro。
    var requiresProWallpaper: Bool {
        customImageFileName != nil || customBundledImageName != nil || Self.decorativeTextureIDs.contains(id)
    }

    private static let decorativeTextureIDs: Set<String> = ["theme_bg5", "theme_bg7", "theme_bg8"]

    /// 深色主题下背景图的默认浓度：图案被底色吃掉一半，正文不会被高对比纹理干扰。
    static let defaultDarkImageOpacity = 0.5

    var effectiveImageOpacity: Double {
        min(max(imageOpacity ?? (isDark ? Self.defaultDarkImageOpacity : 1), 0.1), 1)
    }

    static func == (lhs: ReaderThemeOption, rhs: ReaderThemeOption) -> Bool {
        lhs.id == rhs.id && lhs.title == rhs.title && lhs.textColor == rhs.textColor
            && lhs.subTextColor == rhs.subTextColor && lhs.fallbackBackgroundColor == rhs.fallbackBackgroundColor
            && lhs.backgroundStyle == rhs.backgroundStyle && lhs.customImageFileName == rhs.customImageFileName
            && lhs.customBundledImageName == rhs.customBundledImageName
            && lhs.isDark == rhs.isDark && lhs.imageOpacity == rhs.imageOpacity
    }

    static let presets: [ReaderThemeOption] = [
        ReaderThemeOption(
            id: "theme_bg1",
            title: "白色",
            textColor: lightText,
            subTextColor: lightSubText,
            fallbackBackgroundColor: Color(red: 0.96, green: 0.96, blue: 0.95),
            isDark: false,
            storageIndex: 0,
            shouldTileImage: true
        ),
        ReaderThemeOption(
            id: "theme_bg3",
            title: "浅黄",
            textColor: lightText,
            subTextColor: lightSubText,
            fallbackBackgroundColor: Color(red: 0.96, green: 0.92, blue: 0.78),
            isDark: false,
            storageIndex: 4,
            shouldTileImage: true
        ),
        ReaderThemeOption(
            id: "theme_bg4",
            title: "浅绿",
            textColor: lightText,
            subTextColor: lightSubText,
            fallbackBackgroundColor: Color(red: 0.86, green: 0.93, blue: 0.82),
            isDark: false,
            storageIndex: 5,
            shouldTileImage: true
        ),
        ReaderThemeOption(
            id: "theme_bg5",
            title: "纹理",
            textColor: lightText,
            subTextColor: lightSubText,
            fallbackBackgroundColor: Color(red: 0.95, green: 0.94, blue: 0.90),
            isDark: false,
            storageIndex: 6,
            shouldTileImage: false
        ),
        ReaderThemeOption(
            id: "theme_bg6",
            title: "深色",
            textColor: darkText,
            subTextColor: darkSubText,
            fallbackBackgroundColor: Color(red: 0.11, green: 0.12, blue: 0.13),
            isDark: true,
            storageIndex: 2,
            shouldTileImage: true
        ),
        ReaderThemeOption(
            id: "theme_bg7",
            title: "木质纹理",
            textColor: lightText,
            subTextColor: lightSubText,
            fallbackBackgroundColor: Color(red: 0.81, green: 0.65, blue: 0.45),
            isDark: false,
            storageIndex: 7,
            shouldTileImage: false
        ),
        ReaderThemeOption(
            id: "theme_bg8",
            title: "浅灰纹理",
            textColor: lightText,
            subTextColor: lightSubText,
            fallbackBackgroundColor: Color(red: 0.93, green: 0.93, blue: 0.91),
            isDark: false,
            storageIndex: 8,
            shouldTileImage: false
        ),
        ReaderThemeOption(
            id: "theme_yangpizhi",
            title: "羊皮纸",
            textColor: lightText,
            subTextColor: lightSubText,
            fallbackBackgroundColor: Color(red: 217/255, green: 194/255, blue: 149/255),
            isDark: false,
            storageIndex: 3,
            shouldTileImage: false
        ),
        ReaderThemeOption(
            id: "theme_shushi",
            title: "舒适",
            textColor: lightText,
            subTextColor: lightSubText,
            fallbackBackgroundColor: Color(red: 170/255, green: 191/255, blue: 210/255),
            isDark: false,
            storageIndex: 9,
            shouldTileImage: false
        ),
        ReaderThemeOption(
            id: "theme_huyanlv",
            title: "护眼绿",
            textColor: lightText,
            subTextColor: lightSubText,
            fallbackBackgroundColor: Color(red: 187/255, green: 214/255, blue: 191/255),
            isDark: false,
            storageIndex: 1,
            shouldTileImage: false
        ),
        ReaderThemeOption(
            id: "theme_yanhui",
            title: "烟灰",
            textColor: lightText,
            subTextColor: lightSubText,
            fallbackBackgroundColor: Color(red: 224/255, green: 223/255, blue: 219/255),
            isDark: false,
            storageIndex: 10,
            shouldTileImage: false
        ),
        ReaderThemeOption(
            id: "theme_yejian",
            title: "夜间",
            textColor: darkText,
            subTextColor: darkSubText,
            fallbackBackgroundColor: Color(red: 0.08, green: 0.09, blue: 0.10),
            isDark: true,
            storageIndex: 11,
            shouldTileImage: false
        ),
        ReaderThemeOption(
            id: "theme_baitian",
            title: "白天",
            textColor: lightText,
            subTextColor: lightSubText,
            fallbackBackgroundColor: Color(red: 0.98, green: 0.98, blue: 0.97),
            isDark: false,
            storageIndex: 12,
            shouldTileImage: false
        ),
        // 13–19、23、25 原是灯下与夜阑的整页纸张（宣纸、远山、灯下、竹纸、青瓷、红笺、夜墨、灯影、墨夜），已下线；
        // 索引不复用，选过它们的旧用户由 `option(forStorageIndex:)` 回退到保留的纸张。
        ReaderThemeOption(id: "theme_blackhole_day", title: "暖纸", textColor: paperColor(0x30271F),
            subTextColor: paperColor(0x796653), fallbackBackgroundColor: paperColor(0xF6EDE1),
            isDark: false, storageIndex: warmPaperIndex, shouldTileImage: false),
        ReaderThemeOption(id: "theme_blackhole_night", title: "深夜", textColor: paperColor(0xE4DACE),
            subTextColor: paperColor(0xA4988A), fallbackBackgroundColor: paperColor(0x181819),
            isDark: true, storageIndex: deepNightIndex, shouldTileImage: false),
        // 22、24 是夜阑保留的两张水墨山水纸：整页大图，上半页留白（纸色），下半页露出山脊、云雾和松影。
        // 纸纹都是整页大图（等比例铺满），字色、页眉色和纸配套，不会出现看不清的组合。
        paper(yelanPaperID, "素纸", index: yelanPaperIndex, image: "ReaderPaperYelanDay",
              text: (43, 38, 34), sub: (139, 129, 118), base: (252, 241, 225)),
        paper(yelanNightID, "深宵", index: yelanNightIndex, image: "ReaderPaperYelanNight",
              text: (226, 219, 208), sub: (140, 131, 120), base: (6, 8, 10), dark: true)
    ]

    /// 原黑洞主题留下的纯色背景（暖纸 / 深夜），索引保持不变。
    static let warmPaperIndex = 20
    static let deepNightIndex = 21
    /// 夜阑主题下保留的日 / 夜阅读主题。
    static let yelanPaperID = "theme_yelan_paper"
    static let yelanNightID = "theme_yelan_night"
    static let yelanPaperIndex = 22
    static let yelanNightIndex = 24
    /// 夜阑保留的两张纸，按阅读器背景面板里的顺序。
    static let yelanPaperIDs = [yelanPaperID, yelanNightID]
    /// 已下线纸张的旧存储索引：日间（宣纸、远山、竹纸、青瓷、红笺、灯影）与夜间（灯下、夜墨、墨夜）。
    static let retiredDayPaperIndexes: Set<Int> = [13, 14, 16, 17, 18, 23]
    static let retiredNightPaperIndexes: Set<Int> = [15, 19, 25]
    /// 旧索引是否属于已下线的夜间纸张（灯下、夜墨、墨夜）；它们回退到深宵，仍可作为夜间纸张恢复。
    static func isRetiredNightPaperIndex(_ index: Int) -> Bool { retiredNightPaperIndexes.contains(index) }
    /// 旧索引是否属于已下线的日间纸张（宣纸、远山、竹纸、青瓷、红笺、灯影）；它们回退到素纸。
    static func isRetiredDayPaperIndex(_ index: Int) -> Bool { retiredDayPaperIndexes.contains(index) }

    // 保留旧背景的持久化 ID 和索引，独立于界面主题。
    private static func paperColor(_ hex: UInt32) -> Color {
        Color(red: Double(hex >> 16) / 255, green: Double((hex >> 8) & 255) / 255,
              blue: Double(hex & 255) / 255)
    }

    private static func paper(_ id: String, _ title: String, index: Int, image: String,
                              text: (Double, Double, Double), sub: (Double, Double, Double),
                              base: (Double, Double, Double), dark: Bool = false) -> ReaderThemeOption {
        func color(_ c: (Double, Double, Double)) -> Color { Color(red: c.0 / 255, green: c.1 / 255, blue: c.2 / 255) }
        return ReaderThemeOption(
            id: id, title: title, textColor: color(text), subTextColor: color(sub),
            fallbackBackgroundColor: color(base), isDark: dark, storageIndex: index, shouldTileImage: false,
            customBundledImageName: image, backgroundStyle: .fill, imageOpacity: 1
        )
    }

    static func option(forStorageIndex index: Int) -> ReaderThemeOption {
        if let preset = presets.first(where: { $0.storageIndex == index }) { return preset }
        // 已下线的旧纸张按明暗回退到保留的整页纸张，旧用户升级后仍是同类纸张而不是跳到白色。
        if retiredDayPaperIndexes.contains(index), let paper = presets.first(where: { $0.id == yelanPaperID }) {
            return paper
        }
        if retiredNightPaperIndexes.contains(index), let paper = presets.first(where: { $0.id == yelanNightID }) {
            return paper
        }
        return presets[0]
    }

    /// 这四张内置图是带透明边距和描边的 100×100 圆角色块图标，不是整页纸纹：
    /// 整页使用会把边框放大成色带，所以页面只画纯底色；选择器预览只取图标内部色块铺满预览格。
    static let framedSwatchAssetNames: Set<String> = [
        "theme_yangpizhi", "theme_shushi", "theme_huyanlv", "theme_yanhui"
    ]

    /// 内置资源是圆角色块图标（羊皮纸 / 舒适 / 护眼绿 / 烟灰）的纯色主题。
    var isFramedSwatch: Bool { !isCustom && Self.framedSwatchAssetNames.contains(customBundledImageName ?? id) }

    /// These bundled assets are framed thumbnail swatches with transparent margins, not page textures.
    /// Scaling one to fill the page blows its border up into bands, so the page uses the solid color instead.
    /// `theme_yejian` / `theme_bg6` ship a 1-bit placeholder pattern; tiled across the page it shows as visible
    /// blocks, so the dark themes also draw their solid fallback color instead of the texture.
    static let swatchOnlyAssetNames: Set<String> = framedSwatchAssetNames.union(["theme_yejian", "theme_bg6"])

    var selectedAssetName: String? {
        switch id {
        case "theme_yangpizhi", "theme_shushi", "theme_huyanlv", "theme_yanhui":
            return "\(id)_sl"
        default:
            return nil
        }
    }

    private static let lightText = Color.black.opacity(0.86)
    private static let lightSubText = Color.black.opacity(0.45)
    private static let darkText = Color(red: 0.88, green: 0.89, blue: 0.90)
    private static let darkSubText = Color.white.opacity(0.62)
}
