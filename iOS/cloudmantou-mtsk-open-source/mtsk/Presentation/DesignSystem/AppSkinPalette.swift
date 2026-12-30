import SwiftUI
import UIKit

/// 皮肤色板里的一个颜色。基础皮肤（经典 / 纸墨）直接引用改动前的原始常量，保证像素一致；
/// 以后导入的主题再加可序列化的取值方式（十六进制、深浅两色）。
enum AppSkinColorRef {
    /// SwiftUI 颜色；UIKit 侧经 `UIColor(color)` 转换。
    case color(Color)
    /// UIKit 动态色；SwiftUI 侧经 `Color(uiColor:)` 转换。
    case ui(UIColor)
    /// 两侧各自给定（两套写法本来就不同的颜色，例如朱砂）。
    case both(Color, UIColor)
    /// SwiftUI 层级样式（`.primary` / `.secondary` / `.tertiary`），只能当 ShapeStyle 用。
    case hierarchical(AppSkinHierarchy)
    /// 不覆盖（例如经典的根视图 `.tint(nil)`）。
    case none
}

enum AppSkinHierarchy: Sendable {
    case primary, secondary, tertiary
}

/// 色板里的语义角色。
///
/// 规则：一个角色 = 一对（经典值, 纸墨值）。只要两边有一边不同，就是另一个角色，
/// 即使名字看起来差不多。`ink*` 开头的是纸墨原色，只在纸墨布局变体里读取，两张表取值相同。
enum AppSkinColorRole: Int, CaseIterable, Sendable {
    /// 主题清单里用的名字就是枚举成员名（例如 `pageCanvas`），改名等于破坏已发布的主题。
    var name: String { String(describing: self) }
    static let byName: [String: AppSkinColorRole] = Dictionary(uniqueKeysWithValues: allCases.map { ($0.name, $0) })

    // MARK: 纸墨原色（只在 `.ink` 布局变体里使用）
    case inkCanvas, inkSurface, inkFill
    case inkText, inkTextSecondary, inkTextTertiary
    case inkHairline, inkOutline
    case inkAccent, inkAccentSoft, inkDanger
    // 抽屉色板：墨色渐变上下色、分组卡片、卡片描边、行分隔线与文字。
    case inkDrawerTop, inkDrawerBottom, inkDrawerCard, inkDrawerStroke, inkDrawerHairline, inkDrawerText
    case inkChromeForeground, inkChromePaperBar, inkChromeGlassTint, inkChromeWell, inkChromeRim

    // MARK: 跨皮肤页面色
    /// 整页底色（经典 `systemGroupedBackground`）。
    case groupedCanvas
    /// 整页底色（经典 `systemBackground`）。
    case pageCanvas
    /// 卡片 / 行底色（经典 `systemBackground`）。
    case cardSurface
    /// 输入框、标签等填充（经典 `secondarySystemBackground`）。
    case fieldFill
    /// 文字（经典 `Color.primary` / `.secondary` / `tertiaryLabel`）。
    case primaryText, secondaryText, tertiaryText
    /// 文字的 ShapeStyle 写法（经典是层级样式 `.primary` 等，和 `Color.primary` 不完全等价）。
    case primaryStyle, secondaryStyle, tertiaryStyle
    /// 卡片描边 / 分隔线（经典 `AppPalette.hairline`）。
    case separator
    /// 根视图 `.tint`（经典不覆盖）。
    case appTint
    /// UIKit 标签色（经典 `Color(.label)` 等，和 `Color.primary` 分开）。
    case labelText, secondaryLabelText
    /// 三级填充（经典 `tertiarySystemFill`）：加载占位块、禁用的批量按钮。
    case tertiaryFill
    /// 加载占位的扫光高光。
    case placeholderShimmer

    // MARK: 页面专用
    /// 发现页分类文字 / 分隔点（经典 `XiangseStyle.filterText` / `filterDot`）。
    case filterText, filterDot
    /// 发现页书源选择器里「当前书源」卡片底。
    case sourcePickerCurrentFill
    /// 站点管理：标签描边、批量按钮中性 / 删除底色、检测通过色、浮动条描边。
    case siteChipOutline, siteBatchNeutral, siteBatchDestructive, siteCheckActive, siteFloatingOutline

    // MARK: 阅读器外框（文字 / 漫画 / 本地书共用）
    case chromeBackground, chromeControl, chromeInactive, chromeIcon, chromeSecondaryText
    case chromeAccent, chromeHairline, chromeSubtleFill, chromeWell, chromeFloatingButton
    /// 「前景色 × 透明度」的前景基色（经典白色）。
    case chromeForeground
    /// 阅读设置面板底与面板内控件底（经典深灰实色；纸墨透明 / 淡墨）。
    case readerPanelBackground, readerPanelControl
}

/// 一套皮肤的完整色板。构造时把每个角色解析成 SwiftUI / UIKit 颜色缓存起来，
/// 热路径（表格 cell、封面）每次取色只是一次数组下标。
final class AppSkinPalette: @unchecked Sendable {
    private let refs: [AppSkinColorRef]
    private let colors: [Color]
    private let uiColors: [UIColor]
    private let styles: [AnyShapeStyle]

    /// `make` 用穷举 `switch` 写，漏一个角色编译就不过。
    init(_ make: (AppSkinColorRole) -> AppSkinColorRef) {
        let refs = AppSkinColorRole.allCases.map(make)
        self.refs = refs
        colors = refs.map(Self.resolveColor)
        uiColors = refs.map(Self.resolveUIColor)
        styles = refs.map(Self.resolveStyle)
    }

    /// 在基础色板上覆盖部分角色（导入主题用）。
    convenience init(base: AppSkinPalette, overrides: [AppSkinColorRole: AppSkinColorRef]) {
        self.init { role in overrides[role] ?? base.refs[role.rawValue] }
    }

    subscript(role: AppSkinColorRole) -> Color { colors[role.rawValue] }
    func ui(_ role: AppSkinColorRole) -> UIColor { uiColors[role.rawValue] }
    func style(_ role: AppSkinColorRole) -> AnyShapeStyle { styles[role.rawValue] }
    /// `.none` 返回 nil，其它与下标相同。
    func optional(_ role: AppSkinColorRole) -> Color? {
        if case .none = refs[role.rawValue] { return nil }
        return colors[role.rawValue]
    }

    static var active: AppSkinPalette { AppTheme.current.palette }

    private static func resolveColor(_ ref: AppSkinColorRef) -> Color {
        switch ref {
        case let .color(color), let .both(color, _): return color
        case let .ui(color): return Color(uiColor: color)
        case let .hierarchical(level):
            switch level {
            case .primary: return .primary
            case .secondary: return .secondary
            case .tertiary: return Color(uiColor: .tertiaryLabel)
            }
        case .none: return .clear
        }
    }

    private static func resolveUIColor(_ ref: AppSkinColorRef) -> UIColor {
        switch ref {
        case let .ui(color), let .both(_, color): return color
        case let .color(color): return UIColor(color)
        case let .hierarchical(level):
            switch level {
            case .primary: return .label
            case .secondary: return .secondaryLabel
            case .tertiary: return .tertiaryLabel
            }
        case .none: return .clear
        }
    }

    private static func resolveStyle(_ ref: AppSkinColorRef) -> AnyShapeStyle {
        switch ref {
        case let .hierarchical(level):
            switch level {
            case .primary: return AnyShapeStyle(.primary)
            case .secondary: return AnyShapeStyle(.secondary)
            case .tertiary: return AnyShapeStyle(.tertiary)
            }
        default: return AnyShapeStyle(resolveColor(ref))
        }
    }
}

extension Color {
    /// 当前皮肤色板里的颜色：`.background(Color.skin(.pageCanvas))`。
    static func skin(_ role: AppSkinColorRole) -> Color { AppSkinPalette.active[role] }
}

// MARK: - 两套基础色板

extension AppSkinPalette {
    /// 纸墨原色在两张表里相同：经典不读它们，导入主题选了纸墨布局变体时才会用到。
    private static func inkRaw(_ role: AppSkinColorRole) -> AppSkinColorRef? {
        switch role {
        case .inkCanvas: return .ui(InkPaperRaw.canvas)
        case .inkSurface: return .ui(InkPaperRaw.surface)
        case .inkFill: return .ui(InkPaperRaw.fill)
        case .inkText: return .ui(InkPaperRaw.ink)
        case .inkTextSecondary: return .ui(InkPaperRaw.inkSecondary)
        case .inkTextTertiary: return .ui(InkPaperRaw.inkTertiary)
        case .inkHairline: return .ui(InkPaperRaw.hairline)
        case .inkOutline: return .ui(InkPaperRaw.outline)
        case .inkAccent: return .both(InkPaperRaw.accent, InkPaperRaw.uiAccent)
        case .inkAccentSoft: return .ui(InkPaperRaw.accentSoft)
        case .inkDanger: return .ui(InkPaperRaw.danger)
        case .inkDrawerTop: return .color(InkPaperRaw.drawerTop)
        case .inkDrawerBottom: return .color(InkPaperRaw.drawerBottom)
        case .inkDrawerCard: return .color(InkPaperRaw.drawerCard)
        case .inkDrawerStroke: return .color(InkPaperRaw.drawerStroke)
        case .inkDrawerHairline: return .color(InkPaperRaw.drawerHairline)
        case .inkDrawerText: return .color(InkPaperRaw.drawerText)
        case .inkChromeForeground: return .ui(InkChromeRaw.foreground)
        case .inkChromePaperBar: return .ui(InkChromeRaw.paperBar)
        case .inkChromeGlassTint: return .ui(InkChromeRaw.glassTint)
        case .inkChromeWell: return .ui(InkChromeRaw.well)
        case .inkChromeRim: return .ui(InkChromeRaw.rim)
        default: return nil
        }
    }

    /// 经典：取值与改动前逐字相同。
    static let classic = AppSkinPalette { role in
        if let raw = inkRaw(role) { return raw }
        switch role {
        case .groupedCanvas: return .ui(.systemGroupedBackground)
        case .pageCanvas: return .ui(.systemBackground)
        case .cardSurface: return .ui(.secondarySystemGroupedBackground)
        case .fieldFill: return .ui(.secondarySystemBackground)
        case .primaryText: return .color(.primary)
        case .secondaryText: return .color(.secondary)
        case .tertiaryText: return .ui(.tertiaryLabel)
        case .primaryStyle: return .hierarchical(.primary)
        case .secondaryStyle: return .hierarchical(.secondary)
        case .tertiaryStyle: return .hierarchical(.tertiary)
        case .separator: return .color(AppPalette.hairline)
        case .appTint: return .none
        case .labelText: return .ui(.label)
        case .secondaryLabelText: return .ui(.secondaryLabel)
        case .tertiaryFill: return .ui(.tertiarySystemFill)
        case .placeholderShimmer: return .color(Color.white.opacity(0.35))
        case .filterText: return .color(XiangseStyle.filterText)
        case .filterDot: return .color(XiangseStyle.filterDot)
        case .sourcePickerCurrentFill: return .ui(.secondarySystemGroupedBackground)
        case .siteChipOutline: return .ui(.systemGray4)
        case .siteBatchNeutral: return .color(.secondary)
        case .siteBatchDestructive: return .color(AppSkinTokens.classic.readerAccent.color)
        case .siteCheckActive: return .color(.teal)
        case .siteFloatingOutline: return .color(Color.black.opacity(0.08))

        case .chromeBackground: return .color(ReadingChromeClassic.background)
        case .chromeControl: return .color(ReadingChromeClassic.controlBackground)
        case .chromeInactive: return .color(ReadingChromeClassic.inactive)
        case .chromeIcon: return .color(ReadingChromeClassic.iconTint)
        case .chromeSecondaryText: return .color(ReadingChromeClassic.secondaryText)
        // 经典阅读器强调色跟随 token 表（`XiangseStyle.readerAccent`）。
        case .chromeAccent: return .color(AppSkinTokens.classic.readerAccent.color)
        case .chromeHairline: return .color(ReadingChromeClassic.hairline)
        case .chromeSubtleFill: return .color(ReadingChromeClassic.subtleFill)
        case .chromeWell: return .color(ReadingChromeClassic.wellFill)
        case .chromeFloatingButton: return .color(ReadingChromeClassic.floatingButtonBackground)
        case .chromeForeground: return .color(.white)
        case .readerPanelBackground: return .color(Color(red: 0.16, green: 0.16, blue: 0.16))
        case .readerPanelControl: return .color(Color(red: 0.24, green: 0.24, blue: 0.24))

        case .inkCanvas, .inkSurface, .inkFill, .inkText, .inkTextSecondary, .inkTextTertiary,
             .inkHairline, .inkOutline, .inkAccent, .inkAccentSoft, .inkDanger,
             .inkDrawerTop, .inkDrawerBottom, .inkDrawerCard, .inkDrawerStroke, .inkDrawerHairline, .inkDrawerText,
             .inkChromeForeground, .inkChromePaperBar, .inkChromeGlassTint, .inkChromeWell, .inkChromeRim:
            preconditionFailure("handled by inkRaw")
        }
    }

    /// 纸墨：取值与改动前逐字相同。
    static let refined = AppSkinPalette { role in
        if let raw = inkRaw(role) { return raw }
        let chromeForeground = Color(uiColor: InkChromeRaw.foreground)
        switch role {
        case .groupedCanvas, .pageCanvas: return .ui(InkPaperRaw.canvas)
        case .cardSurface: return .ui(InkPaperRaw.surface)
        case .fieldFill: return .ui(InkPaperRaw.fill)
        case .primaryText, .primaryStyle: return .ui(InkPaperRaw.ink)
        case .secondaryText, .secondaryStyle: return .ui(InkPaperRaw.inkSecondary)
        case .tertiaryText, .tertiaryStyle: return .ui(InkPaperRaw.inkTertiary)
        case .separator: return .ui(InkPaperRaw.hairline)
        case .appTint: return .both(InkPaperRaw.accent, InkPaperRaw.uiAccent)
        case .labelText: return .ui(InkPaperRaw.ink)
        case .secondaryLabelText: return .ui(InkPaperRaw.inkSecondary)
        case .tertiaryFill: return .ui(InkPaperRaw.fill)
        case .placeholderShimmer: return .color(Color.white.opacity(0.55))
        case .filterText: return .color(Color(uiColor: InkPaperRaw.ink).opacity(0.78))
        case .filterDot: return .color(Color(uiColor: InkPaperRaw.inkTertiary).opacity(0.6))
        case .sourcePickerCurrentFill: return .ui(InkPaperRaw.accentSoft)
        case .siteChipOutline: return .ui(InkPaperRaw.outline)
        case .siteBatchNeutral: return .ui(InkPaperRaw.fill)
        case .siteBatchDestructive: return .color(Color(uiColor: InkPaperRaw.danger).opacity(0.18))
        case .siteCheckActive: return .both(InkPaperRaw.accent, InkPaperRaw.uiAccent)
        case .siteFloatingOutline: return .ui(InkPaperRaw.hairline)

        case .chromeBackground, .chromeFloatingButton: return .ui(InkChromeRaw.paperBar)
        case .chromeControl, .chromeSubtleFill: return .color(chromeForeground.opacity(0.07))
        case .chromeInactive: return .color(chromeForeground.opacity(0.5))
        case .chromeIcon: return .color(chromeForeground.opacity(0.72))
        case .chromeSecondaryText: return .color(chromeForeground.opacity(0.56))
        case .chromeAccent: return .both(InkPaperRaw.accent, InkPaperRaw.uiAccent)
        case .chromeHairline: return .color(chromeForeground.opacity(0.08))
        case .chromeWell: return .ui(InkChromeRaw.well)
        case .chromeForeground: return .ui(InkChromeRaw.foreground)
        case .readerPanelBackground: return .color(.clear)
        // 原来是 `InkReader.fill`，即 `onChrome(0.06)`。
        case .readerPanelControl: return .color(chromeForeground.opacity(0.06))

        case .inkCanvas, .inkSurface, .inkFill, .inkText, .inkTextSecondary, .inkTextTertiary,
             .inkHairline, .inkOutline, .inkAccent, .inkAccentSoft, .inkDanger,
             .inkDrawerTop, .inkDrawerBottom, .inkDrawerCard, .inkDrawerStroke, .inkDrawerHairline, .inkDrawerText,
             .inkChromeForeground, .inkChromePaperBar, .inkChromeGlassTint, .inkChromeWell, .inkChromeRim:
            preconditionFailure("handled by inkRaw")
        }
    }
}

// MARK: - 纸墨的派生关系

extension AppSkinPalette {
    /// 纸墨基础表里，跨皮肤 / 页面 / 阅读器外框角色都是从某个 `ink*` 原色取值（有的再乘透明度）。
    /// 导入主题基于纸墨、只改了 `ink*` 时，这些角色要跟着变，否则页面底色等处还是原来的纸色。
    /// 角色 → (来源 ink 角色, 透明度系数)。和上面 `refined` 表的取值一一对应，由测试核对。
    static let refinedLinks: [AppSkinColorRole: (source: AppSkinColorRole, opacity: Double)] = [
        .groupedCanvas: (.inkCanvas, 1), .pageCanvas: (.inkCanvas, 1),
        .cardSurface: (.inkSurface, 1), .fieldFill: (.inkFill, 1),
        .primaryText: (.inkText, 1), .primaryStyle: (.inkText, 1), .labelText: (.inkText, 1),
        .secondaryText: (.inkTextSecondary, 1), .secondaryStyle: (.inkTextSecondary, 1),
        .secondaryLabelText: (.inkTextSecondary, 1),
        .tertiaryText: (.inkTextTertiary, 1), .tertiaryStyle: (.inkTextTertiary, 1),
        .separator: (.inkHairline, 1), .siteFloatingOutline: (.inkHairline, 1),
        .appTint: (.inkAccent, 1), .chromeAccent: (.inkAccent, 1), .siteCheckActive: (.inkAccent, 1),
        .sourcePickerCurrentFill: (.inkAccentSoft, 1),
        .tertiaryFill: (.inkFill, 1), .siteBatchNeutral: (.inkFill, 1),
        .siteChipOutline: (.inkOutline, 1),
        .filterText: (.inkText, 0.78), .filterDot: (.inkTextTertiary, 0.6),
        .siteBatchDestructive: (.inkDanger, 0.18),
        .chromeBackground: (.inkChromePaperBar, 1), .chromeFloatingButton: (.inkChromePaperBar, 1),
        .chromeWell: (.inkChromeWell, 1), .chromeForeground: (.inkChromeForeground, 1),
        .chromeControl: (.inkChromeForeground, 0.07), .chromeSubtleFill: (.inkChromeForeground, 0.07),
        .chromeInactive: (.inkChromeForeground, 0.5), .chromeIcon: (.inkChromeForeground, 0.72),
        .chromeSecondaryText: (.inkChromeForeground, 0.56), .chromeHairline: (.inkChromeForeground, 0.08),
        .readerPanelControl: (.inkChromeForeground, 0.06)
    ]

    /// 把主题里的 `ink*` 覆盖传给跟随它的角色（主题自己写了的角色不动）。只对纸墨基础生效。
    static func expandingInkLinks(_ overrides: [AppSkinColorRole: AppSkinColorRef],
                                  base: AppSkin) -> [AppSkinColorRole: AppSkinColorRef] {
        guard base == .refined else { return overrides }
        var result = overrides
        for (role, link) in refinedLinks where overrides[role] == nil {
            guard let source = overrides[link.source] else { continue }
            result[role] = link.opacity == 1 ? source : source.multiplyingOpacity(link.opacity)
        }
        return result
    }
}

extension AppSkinColorRef {
    /// 和 SwiftUI `Color.opacity(_:)` 一样是乘到原有透明度上。
    func multiplyingOpacity(_ factor: Double) -> AppSkinColorRef {
        switch self {
        case let .color(color): return .color(color.opacity(factor))
        case let .ui(color): return .ui(Self.scaled(color, factor))
        case let .both(color, ui): return .both(color.opacity(factor), Self.scaled(ui, factor))
        case .hierarchical, .none: return self
        }
    }

    private static func scaled(_ color: UIColor, _ factor: Double) -> UIColor {
        UIColor { traits in
            let resolved = color.resolvedColor(with: traits)
            var alpha: CGFloat = 0
            resolved.getRed(nil, green: nil, blue: nil, alpha: &alpha)
            return resolved.withAlphaComponent(alpha * CGFloat(factor))
        }
    }
}
