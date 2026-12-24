import SwiftUI

/// 侧边栏停靠的边。
enum DockSide: String, Codable, CaseIterable, Identifiable {
    case leading
    case trailing

    var id: String { rawValue }

    var title: String {
        switch self {
        case .leading: return "左侧"
        case .trailing: return "右侧"
        }
    }

    /// 手指「离开屏幕边缘」的方向：左侧停靠向右拖为正，右侧停靠向左拖为正。
    var outwardSign: CGFloat {
        self == .leading ? 1 : -1
    }

    var alignment: Alignment {
        self == .leading ? .leading : .trailing
    }

    /// 收起按钮上的箭头。指向墙，表示「缩回去」。
    var collapseSymbol: String {
        self == .leading ? "chevron.left" : "chevron.right"
    }
}

/// 侧边栏里的功能入口。原先散在首页右上角的四个圆按钮，现在收进侧栏。
enum DockEntry: String, Codable, CaseIterable, Identifiable {
    case globe
    case movement
    case saved
    case settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .globe: return "收藏地球"
        case .movement: return "移动方式"
        case .saved: return "收藏与历史"
        case .settings: return "设置"
        }
    }

    /// SF Symbols，挑的是 iOS 里最常见、笔画最简单的那几个，扁平色块上一眼能认。
    var symbol: String {
        switch self {
        case .globe: return "globe.asia.australia.fill"
        case .movement: return "figure.walk"
        case .saved: return "heart.fill"
        case .settings: return "gearshape.fill"
        }
    }

    var accessibilityHint: String? {
        switch self {
        case .globe: return "以地球视图浏览收藏的地点"
        case .movement: return "摇杆、GPX 轨迹与手绘路径"
        case .saved, .settings: return nil
        }
    }

    /// 图标底色。iOS 系统色、纯色，不要渐变与高光：扁平风格，也跟随深浅模式。
    var tint: Color {
        switch self {
        case .globe: return .wlocAccentDeep
        case .movement: return .green
        case .saved: return .pink
        case .settings: return .gray
        }
    }

    /// 设置入口是用户回来改这些选项的唯一路径，不允许隐藏。
    var isHideable: Bool {
        self != .settings
    }
}

/// 侧栏玻璃的材质。液态玻璃是默认；毛玻璃是兜底，万一系统玻璃在随形状变化时表现不对可以切回。
enum DockSurface: String, Codable, CaseIterable, Identifiable {
    case glass
    case frosted

    var id: String { rawValue }

    var title: String {
        switch self {
        case .glass: return "液态玻璃"
        case .frosted: return "毛玻璃"
        }
    }
}

/// 收起时把手的样子。拉出来之后两种完全一样。
enum DockHandleStyle: String, Codable, CaseIterable, Identifiable {
    /// 竖着的完整胶囊，两端是正半圆，贴着屏幕边缘。
    case capsule
    /// 水滴：把手与屏幕边缘之间有一段弯月面衔接（上一版的样子）。
    case droplet

    var id: String { rawValue }

    var title: String {
        switch self {
        case .capsule: return "胶囊"
        case .droplet: return "水滴"
        }
    }
}

/// 侧边栏的全部可调项，整份序列化成一个 JSON 字符串存进 `UserDefaults`。
///
/// 一个键、一次读写：设置页拖滑杆时侧栏实时跟着变；以后再加字段，旧数据缺的项走默认值，
/// 不会因为解码失败把用户已经调好的其余选项一起丢掉。
struct DockConfiguration: Codable, Equatable, Hashable {
    /// 各滑杆的取值范围。设置页的滑杆与 `sanitized()` 共用，不会出现「滑杆能拖到、读回来被截掉」。
    enum Limits {
        static let position: ClosedRange<Double> = 0.15...0.85
        static let reach: ClosedRange<Double> = 14...34
        static let length: ClosedRange<Double> = 56...140
        static let softness: ClosedRange<Double> = 0.4...1.6
        static let cornerScale: ClosedRange<Double> = 0.55...1
        static let idleOpacity: ClosedRange<Double> = 0.3...1
        static let fadeDelay: ClosedRange<Double> = 2...15
        static let fadedOpacity: ClosedRange<Double> = 0.05...0.6
        static let icon: ClosedRange<Double> = 34...64
        static let spacing: ClosedRange<Double> = 4...24
    }

    static let storageKey = "dock.configuration"

    var side: DockSide = .leading
    /// 把手中心在可用高度里的位置，0 顶部、1 底部。
    var verticalPosition: Double = 0.42
    /// 把手凸出屏幕边缘的距离（pt）。
    var handleReach: Double = 22
    /// 把手长度（pt）。
    var handleLength: Double = 80
    /// 收起时把手的样子：胶囊，或上一版的水滴。
    var handleStyle: DockHandleStyle = .capsule
    /// 胶囊的圆角大小。1 是最大（横向半径正好是凸出量的一半），越小顶边越平、越方；
    /// 默认 0.83 与参考图把手的圆钝角一致。只在胶囊样式下有用。
    var capsuleCornerScale: Double = 0.83
    /// 水滴样式下，把手与墙之间凹圆角的缓急；胶囊样式下，管拉出来那一下颈部的长短。
    var softness: Double = 1
    /// 刚用过时，收起的把手有多不透明。
    var idleOpacity: Double = 0.85
    /// 停手一阵后把手自动淡下去，不挡视线；碰一下就亮回来。
    var autoFade: Bool = true
    /// 停手多少秒后开始淡化。
    var fadeDelay: Double = 5
    /// 淡化之后的不透明度。
    var fadedOpacity: Double = 0.2
    /// 光条颜色，`TintPalette` 的 token 或 `#RRGGBB`。
    var barTint: String = "systemBlue"
    /// 图标外框大小（pt）。
    var iconSize: Double = 44
    /// 默认 11 pt：按参考图量出来的间距 / 图标外框 ≈ 0.244，44 pt 的图标对应 10.7。
    var iconSpacing: Double = 11
    /// 图标外面套一圈玻璃底座（参考图 2 的样子）；关掉就只剩图标本身。
    var iconFrame: Bool = true
    var surface: DockSurface = .glass
    var order: [DockEntry] = DockEntry.allCases
    var hidden: Set<DockEntry> = []

    private enum CodingKeys: String, CodingKey {
        case side, verticalPosition, handleReach, handleLength, handleStyle, capsuleCornerScale, softness, idleOpacity
        case autoFade, fadeDelay, fadedOpacity
        case barTint, iconSize, iconSpacing, iconFrame, surface, order, hidden
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let defaults = DockConfiguration()
        verticalPosition = try container.decodeIfPresent(Double.self, forKey: .verticalPosition) ?? defaults.verticalPosition
        handleReach = try container.decodeIfPresent(Double.self, forKey: .handleReach) ?? defaults.handleReach
        handleLength = try container.decodeIfPresent(Double.self, forKey: .handleLength) ?? defaults.handleLength
        capsuleCornerScale = try container.decodeIfPresent(Double.self, forKey: .capsuleCornerScale) ?? defaults.capsuleCornerScale
        softness = try container.decodeIfPresent(Double.self, forKey: .softness) ?? defaults.softness
        idleOpacity = try container.decodeIfPresent(Double.self, forKey: .idleOpacity) ?? defaults.idleOpacity
        autoFade = try container.decodeIfPresent(Bool.self, forKey: .autoFade) ?? defaults.autoFade
        fadeDelay = try container.decodeIfPresent(Double.self, forKey: .fadeDelay) ?? defaults.fadeDelay
        fadedOpacity = try container.decodeIfPresent(Double.self, forKey: .fadedOpacity) ?? defaults.fadedOpacity
        barTint = try container.decodeIfPresent(String.self, forKey: .barTint) ?? defaults.barTint
        iconSize = try container.decodeIfPresent(Double.self, forKey: .iconSize) ?? defaults.iconSize
        iconSpacing = try container.decodeIfPresent(Double.self, forKey: .iconSpacing) ?? defaults.iconSpacing
        iconFrame = try container.decodeIfPresent(Bool.self, forKey: .iconFrame) ?? defaults.iconFrame

        // 枚举类的项按字符串读、认不出就当没有：以后哪怕删掉某个入口或选项，
        // 也只丢这一项，不会让用户调好的其余设置跟着回到默认。
        let sideName = try container.decodeIfPresent(String.self, forKey: .side)
        side = sideName.flatMap(DockSide.init(rawValue:)) ?? defaults.side
        let surfaceName = try container.decodeIfPresent(String.self, forKey: .surface)
        surface = surfaceName.flatMap(DockSurface.init(rawValue:)) ?? defaults.surface
        let styleName = try container.decodeIfPresent(String.self, forKey: .handleStyle)
        handleStyle = styleName.flatMap(DockHandleStyle.init(rawValue:)) ?? defaults.handleStyle
        let orderNames = try container.decodeIfPresent([String].self, forKey: .order)
        order = orderNames?.compactMap(DockEntry.init(rawValue:)) ?? defaults.order
        let hiddenNames = try container.decodeIfPresent([String].self, forKey: .hidden) ?? []
        hidden = Set(hiddenNames.compactMap(DockEntry.init(rawValue:)))
        self = sanitized()
    }

    /// 从存储字符串还原。空串或损坏都回到默认，不抛错。
    init(json: String) {
        let decoded = json.data(using: .utf8).flatMap { try? JSONDecoder().decode(DockConfiguration.self, from: $0) }
        self = decoded ?? DockConfiguration()
    }

    var json: String {
        guard let data = try? JSONEncoder().encode(self) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    /// 当前要显示的入口，按用户排的顺序。
    var visibleEntries: [DockEntry] {
        order.filter { !hidden.contains($0) }
    }

    /// 把越界值夹回范围，并保证入口列表自洽。
    func sanitized() -> DockConfiguration {
        var result = self
        result.verticalPosition = Self.clamp(verticalPosition, Limits.position)
        result.handleReach = Self.clamp(handleReach, Limits.reach)
        result.handleLength = Self.clamp(handleLength, Limits.length)
        result.capsuleCornerScale = Self.clamp(capsuleCornerScale, Limits.cornerScale)
        result.softness = Self.clamp(softness, Limits.softness)
        result.idleOpacity = Self.clamp(idleOpacity, Limits.idleOpacity)
        result.fadeDelay = Self.clamp(fadeDelay, Limits.fadeDelay)
        result.fadedOpacity = Self.clamp(fadedOpacity, Limits.fadedOpacity)
        result.iconSize = Self.clamp(iconSize, Limits.icon)
        result.iconSpacing = Self.clamp(iconSpacing, Limits.spacing)

        // 顺序里重复的去掉、缺的补在最后：以后新增入口，老用户的侧栏里也会出现，不会凭空消失。
        var seen = Set<DockEntry>()
        var ordered = order.filter { seen.insert($0).inserted }
        ordered += DockEntry.allCases.filter { !seen.contains($0) }
        result.order = ordered

        result.hidden = hidden.filter { $0.isHideable }
        return result
    }

    private static func clamp(_ value: Double, _ range: ClosedRange<Double>) -> Double {
        guard value.isFinite else { return range.lowerBound }
        return min(max(value, range.lowerBound), range.upperBound)
    }
}
