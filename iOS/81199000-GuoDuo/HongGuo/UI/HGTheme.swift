import SwiftUI

/// 夜晚：冷炭底；白天：浅灰白底；单一红色强调（红果）。所有颜色/圆角从这里取，不在页面里写死。
/// 颜色按当前外观（白天 / 夜晚）自动取对应的一套。
enum HGTheme {
    static let background = dynamic(light: UIColor(red: 0.96, green: 0.96, blue: 0.97, alpha: 1), dark: UIColor(red: 0.06, green: 0.06, blue: 0.07, alpha: 1))
    static let surface = dynamic(light: .white, dark: UIColor(red: 0.11, green: 0.11, blue: 0.12, alpha: 1))
    static let surfaceHigh = dynamic(light: UIColor(red: 0.90, green: 0.90, blue: 0.92, alpha: 1), dark: UIColor(red: 0.16, green: 0.16, blue: 0.18, alpha: 1))
    /// 奈飞首页滚动后顶栏的底色
    static let headerBar = dynamic(light: UIColor(white: 0.98, alpha: 1), dark: UIColor(white: 0.137, alpha: 1))
    static let accent = Color(red: 0.93, green: 0.23, blue: 0.27)
    static let textPrimary = dynamic(light: UIColor(white: 0.07, alpha: 1), dark: UIColor(white: 0.96, alpha: 1))
    static let textSecondary = dynamic(light: UIColor(white: 0.38, alpha: 1), dark: UIColor(white: 0.62, alpha: 1))
    /// 玻璃面板里的选项块：选中 = 实心反色块（夜晚白底黑字、白天黑底白字），未选 = 薄片
    static let tileOnFill = dynamic(light: UIColor(white: 0.10, alpha: 0.88), dark: UIColor(white: 1, alpha: 0.92))
    static let tileOnText = dynamic(light: UIColor(white: 1, alpha: 1), dark: UIColor(white: 0, alpha: 1))
    static let tileOffFill = dynamic(light: UIColor(white: 0, alpha: 0.06), dark: UIColor(white: 1, alpha: 0.10))
    static let tileOffStroke = dynamic(light: UIColor(white: 0, alpha: 0.08), dark: UIColor(white: 1, alpha: 0.08))
    static let textTertiary = dynamic(light: UIColor(white: 0.58, alpha: 1), dark: UIColor(white: 0.42, alpha: 1))
    /// 设置类列表：苹果「设置」同款分组底色 / 行底色 / 开关绿 / 图标灰块
    static let groupedBackground = Color(uiColor: .systemGroupedBackground)
    static let groupedRow = Color(uiColor: .secondarySystemGroupedBackground)
    static let toggleOn = Color(uiColor: .systemGreen)
    static let settingIconFill = Color(uiColor: .systemGray)
    /// 设置图标块只用这 5 个系统色（苹果设置同款），按分组定色，不一行一个色
    static let settingGray = Color(uiColor: .systemGray)
    static let settingBlue = Color(uiColor: .systemBlue)
    static let settingOrange = Color(uiColor: .systemOrange)
    static let settingGreen = Color(uiColor: .systemGreen)
    static let settingRed = Color(uiColor: .systemRed)
    /// 选集里看完的集
    static let watchedText = dynamic(light: UIColor(white: 0.68, alpha: 1), dark: UIColor(white: 0.48, alpha: 1))
    static let watchedFill = surface.opacity(0.6)
    static let radius: CGFloat = 10
    static let radiusSmall: CGFloat = 6

    private static func dynamic(light: UIColor, dark: UIColor) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? dark : light })
    }
}

/// 外观：跟随系统 / 白天 / 夜晚（默认夜晚）。只设在窗口上，窗口下所有界面（含已弹出的页面）一起变。
enum HGAppearance: String, CaseIterable, Identifiable {
    case system, light, dark

    static let key = "hg.appearance.v1"
    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: "跟随系统"
        case .light: "白天"
        case .dark: "夜晚"
        }
    }
    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .system: .unspecified
        case .light: .light
        case .dark: .dark
        }
    }

    /// 当前实际外观（跟随系统时取系统）：给不跟窗口走的局部界面（如播放页弹出的玻璃面板）对齐用
    @MainActor static func resolvedScheme(_ raw: String) -> ColorScheme {
        switch HGAppearance(rawValue: raw) ?? .dark {
        case .light: return .light
        case .dark: return .dark
        case .system:
            let s = (UIApplication.shared.connectedScenes.first as? UIWindowScene)?.screen.traitCollection.userInterfaceStyle
            return s == .light ? .light : .dark
        }
    }

    @MainActor static func applyToWindows(_ raw: String) {
        let style = (HGAppearance(rawValue: raw) ?? .dark).interfaceStyle
        for case let scene as UIWindowScene in UIApplication.shared.connectedScenes {
            for window in scene.windows where window.overrideUserInterfaceStyle != style {
                window.overrideUserInterfaceStyle = style
            }
        }
    }
}

struct HGCover: View {
    let url: URL?
    var body: some View {
        // 本地缓存（HGImageCache）：翻回来 / 重开 App 不再重新加载
        Color.clear
            .overlay { HGCachedImage(url: url) { Rectangle().fill(HGTheme.surfaceHigh).overlay(Image(systemName: "film").foregroundStyle(HGTheme.textTertiary)) } }
            .aspectRatio(3 / 4, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: HGTheme.radius, style: .continuous))
    }
}

struct HGSeriesCard: View {
    let series: HGSeries
    var subtitle: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HGCover(url: series.coverURL)
                .overlay(alignment: .bottomTrailing) {
                    if let n = series.episode_count, n > 0 {
                        Text("\(n) 集").font(.caption2.weight(.semibold)).monospacedDigit()
                            .padding(.horizontal, 6).padding(.vertical, 3)
                            .background(.black.opacity(0.55), in: Capsule())
                            .foregroundStyle(HGTheme.textPrimary).padding(6)
                    }
                }
            Text(series.series_title).font(.subheadline.weight(.medium)).foregroundStyle(HGTheme.textPrimary).lineLimit(2)
            if let subtitle { Text(subtitle).font(.caption).foregroundStyle(HGTheme.textSecondary).lineLimit(1) }
        }
    }
}

struct HGErrorView: View {
    let message: String
    let retry: () -> Void
    var body: some View {
        VStack(spacing: 12) {
            Image(systemName: "wifi.exclamationmark").font(.title2).foregroundStyle(HGTheme.textTertiary)
            Text(message).font(.footnote).foregroundStyle(HGTheme.textSecondary).multilineTextAlignment(.center)
            Button("重试", action: retry).buttonStyle(.bordered).tint(HGTheme.accent)
        }
        .padding(32).frame(maxWidth: .infinity)
    }
}
