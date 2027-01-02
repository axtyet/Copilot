import SwiftUI

/// 双栏设置页右栏里，没有对应 `AppRoute` 的二级设置页。
enum SettingsDetailPage: Hashable {
    case bangumiSync
    case webDAV
    case deepLinks
    case thirdPartyLicenses
    case licenseText(LicenseDocument)
    case rulesRepository
}

/// 双栏右栏里的一个条目。
enum SettingsDetailEntry: Hashable {
    case route(AppRoute)
    case page(SettingsDetailPage)
}

extension SettingsDetailEntry {
    /// 双栏模式下显示在 `< | >` 胶囊右侧的二级页标题。
    /// 外层原生导航栏不再读取子页的 `.navigationTitle`，标题统一由这里提供。
    var splitTitle: String {
        switch self {
        case .route(let route):
            switch route {
            case .changelog:
                return String(localized: "更新日志")
            case .logs:
                return String(localized: "运行日志")
            case .danmakuShield:
                return String(localized: "弹幕屏蔽")
            case .about:
                return String(localized: "关于")
            case .download:
                return String(localized: "下载管理")
            case .pluginList:
                return String(localized: "规则管理")
            case .pluginShop:
                return String(localized: "规则仓库")
            case .pluginEditor(let ruleID):
                if let ruleID, !ruleID.isEmpty { return ruleID }
                return String(localized: "新建规则")
            case .pluginTest:
                return String(localized: "规则测试")
            case .syncBackup:
                return String(localized: "同步设置")
            case .storage:
                return String(localized: "存储与日志")
            case .settings:
                return String(localized: "设置")
            case .notificationSettings:
                return String(localized: "通知设置")
            case .playerSettings:
                return String(localized: "播放设置")
            case .danmakuSettings:
                return String(localized: "弹幕设置")
            case .themeSettings:
                return String(localized: "外观与界面")
            case .networkSettings:
                return String(localized: "网络设置")
            case .updateSettings:
                return String(localized: "更新设置")
            case .downloadSettings:
                return String(localized: "下载设置")
            default:
                return ""
            }
        case .page(let page):
            switch page {
            case .bangumiSync:
                return String(localized: "追番同步")
            case .webDAV:
                return String(localized: "多设备同步")
            case .deepLinks:
                return String(localized: "深链")
            case .thirdPartyLicenses:
                return String(localized: "第三方许可证")
            case .licenseText(let document):
                return document.title
            case .rulesRepository:
                return String(localized: "自定义规则仓库")
            }
        }
    }
}

/// 双栏右栏当前所在位置：某个分类的根页（`entry == nil`）或该分类下的二级页（`entry != nil`）。
struct SettingsDetailLocation: Hashable {
    var category: SettingsCategory.Destination
    var entry: SettingsDetailEntry? = nil
}

/// 宽屏双栏设置页里右栏自己的二级跳转入口。
/// 注入后，设置详情页把二级页交给外层 `SettingsScreen` 的轻量历史栈（不嵌套 `NavigationStack`）；
/// 未注入时（窄屏单栏、播放器内设置等）继续走外层 `router.push` 或原有的 `NavigationLink`。
struct SettingsDetailPush {
    let pushEntry: @MainActor (SettingsDetailEntry) -> Void
    var pop: @MainActor () -> Void = {}

    @MainActor
    func push(_ route: AppRoute) {
        pushEntry(.route(route))
    }

    @MainActor
    func push(_ page: SettingsDetailPage) {
        pushEntry(.page(page))
    }
}

private struct SettingsDetailPushKey: EnvironmentKey {
    static var defaultValue: SettingsDetailPush? { nil }
}

extension EnvironmentValues {
    var settingsDetailPush: SettingsDetailPush? {
        get { self[SettingsDetailPushKey.self] }
        set { self[SettingsDetailPushKey.self] = newValue }
    }
}

/// 宽屏双栏模式下页面标题由外层原生导航栏的 `.principal` 显示（二级页显示在 `< | >` 胶囊右侧，
/// 根页不显示标题），所以这里不再给页面设置 `.navigationTitle`，避免覆盖外层的空标题。
/// 未注入双栏入口时（窄屏单栏、播放器内）保持原有导航标题与显示模式不变。
private struct SettingsDetailNavigationTitleModifier: ViewModifier {
    let title: LocalizedStringKey
    let displayMode: NavigationBarItem.TitleDisplayMode

    @Environment(\.settingsDetailPush) private var settingsDetailPush

    @ViewBuilder
    func body(content: Content) -> some View {
        if settingsDetailPush == nil {
            content
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(displayMode)
        } else {
            content
        }
    }
}

extension View {
    func settingsDetailNavigationTitle(
        _ title: LocalizedStringKey,
        _ displayMode: NavigationBarItem.TitleDisplayMode = .large
    ) -> some View {
        modifier(SettingsDetailNavigationTitleModifier(title: title, displayMode: displayMode))
    }
}

/// 双栏模式下不把 `.searchable` 挂到外层唯一的原生导航栏（否则搜索框会盖到双栏/左栏顶部），
/// 由页面自己提供内嵌搜索栏（如运行日志）；窄屏单栏保持原有的 `.searchable`。
private struct SettingsDetailSearchableModifier: ViewModifier {
    @Binding var text: String
    let prompt: LocalizedStringKey

    @Environment(\.settingsDetailPush) private var settingsDetailPush

    @ViewBuilder
    func body(content: Content) -> some View {
        if settingsDetailPush == nil {
            content.searchable(text: $text, prompt: prompt)
        } else {
            content
        }
    }
}

extension View {
    func settingsDetailSearchable(
        text: Binding<String>,
        prompt: LocalizedStringKey
    ) -> some View {
        modifier(SettingsDetailSearchableModifier(text: text, prompt: prompt))
    }
}

/// 双栏右栏的二级页面视图（没有 `AppRoute` 的那几个）。
struct SettingsDetailPageView: View {
    let page: SettingsDetailPage

    var body: some View {
        switch page {
        case .bangumiSync:
            BangumiSyncScreen()
        case .webDAV:
            WebDAVScreen()
        case .deepLinks:
            DeepLinksScreen()
        case .thirdPartyLicenses:
            ThirdPartyLicensesScreen()
        case .licenseText(let document):
            LicenseTextScreen(document: document)
        case .rulesRepository:
            RulesRepositoryScreen()
        }
    }
}
