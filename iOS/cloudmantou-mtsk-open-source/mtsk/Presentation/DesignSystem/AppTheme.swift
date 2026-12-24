import Foundation
import SwiftUI
import UIKit

enum ThemeDetailAction: String, Sendable {
    case startReading, toggleBookshelf, catalog

    static func templateOrder(for variant: AppSkinVariant) -> [Self] {
        switch variant {
        case .classic: return [.toggleBookshelf, .startReading]
        case .dengxia: return [.startReading, .toggleBookshelf]
        case .ink, .yelan: return [.startReading, .toggleBookshelf, .catalog]
        }
    }

    var title: String {
        switch self {
        case .startReading: return "阅读"
        case .toggleBookshelf: return "书架"
        case .catalog: return "目录"
        }
    }
}

/// 界面主题由原生模板和可选的用户覆盖项组成。
///
/// 不可变；切换主题就是换一个实例。所有 `AppSkin*.active` 都从 `AppTheme.current` 取值。
final class AppTheme: @unchecked Sendable {
    /// 内置主题用 `builtin.*`；导入主题用清单里的 `id`。
    let id: String
    let title: String
    /// 基础皮肤：没有覆盖的项都取它的值。
    let base: AppSkin
    let palette: AppSkinPalette
    let layout: AppSkinLayout
    let behavior: AppSkinBehavior
    let tokens: AppSkinTokens
    let presentationDefaults: ThemePresentationDefaults
    let presetID: String
    let detailActionOrder: [ThemeDetailAction]

    var usesDengxiaTypography: Bool {
        AppSkinLayout.keyPaths.values.contains { layout[keyPath: $0] == .dengxia }
    }
    /// 原生模板的权益要求。导入的主题还要检查 `themeImport`。
    let requiredFeature: PremiumFeature?

    init(id: String, title: String, base: AppSkin, palette: AppSkinPalette,
         layout: AppSkinLayout, behavior: AppSkinBehavior, tokens: AppSkinTokens,
         presentationDefaults: ThemePresentationDefaults? = nil,
         requiredFeature: PremiumFeature? = nil, presetID: String? = nil,
         detailActionOrder: [ThemeDetailAction]? = nil) {
        self.id = id
        self.presetID = presetID ?? id
        self.detailActionOrder = detailActionOrder ?? ThemeDetailAction.templateOrder(for: layout.bookDetail)
        self.title = title
        self.base = base
        self.palette = palette
        self.layout = layout
        self.behavior = behavior
        self.tokens = tokens
        self.presentationDefaults = presentationDefaults ?? .builtin(base)
        self.requiredFeature = requiredFeature
    }

    var isBuiltin: Bool { Self.builtinIDs.contains(id) }

    // MARK: - 内置

    static let classic = AppTheme(
        id: "builtin.classic", title: AppSkin.classic.title, base: .classic,
        palette: .classic, layout: .classic, behavior: .classic, tokens: .classic,
        presentationDefaults: .classic
    )

    static let refined = AppTheme(
        id: "builtin.refined", title: AppSkin.refined.title, base: .refined,
        palette: .refined, layout: .refined, behavior: .refined, tokens: .refined,
        presentationDefaults: .refined
    )

    static let builtins: [AppTheme] = [classic, refined, dengxia, yelan]
    private static let builtinIDs: Set<String> = Set(builtins.map(\.id))

    static func builtin(_ skin: AppSkin) -> AppTheme {
        switch skin {
        case .classic: return classic
        case .refined: return refined
        }
    }

    static func builtin(id: String) -> AppTheme? {
        builtins.first { $0.id == canonicalID(id) }
    }

    static let retiredBlackHoleID = "builtin.blackhole"

    /// 旧版本存下的主题 id → 现在的 id（「清白」已并入灯下）。
    static func canonicalID(_ id: String) -> String {
        switch id {
        case retiredClearID: return dengxiaID
        case retiredBlackHoleID: return refined.id
        default: return id
        }
    }

    // MARK: - 当前主题

    private static let storage = LockedTheme()

    /// 静态 token 也会被 UIKit 和后台读到，所以用锁（iOS 15 没有 OSAllocatedUnfairLock）。
    static var current: AppTheme {
        get { storage.read() }
        set { storage.write(newValue) }
    }

    private final class LockedTheme: @unchecked Sendable {
        private let lock = NSLock()
        private var value = AppTheme.builtin(AppSkin.persisted(in: .standard))

        func read() -> AppTheme {
            lock.lock()
            defer { lock.unlock() }
            return value
        }

        func write(_ theme: AppTheme) {
            lock.lock()
            defer { lock.unlock() }
            value = theme
        }
    }
}

extension AppTheme {
    /// 自定义/导入主题把页面底色固定为浅色或深色时（明暗两套解析同属一档），
    /// 系统状态栏的时间、信号等图标与系统控件要跟着页面底色换明暗；
    /// 页面底色随系统深浅变化的主题（含全部内置主题）返回 nil，继续跟随系统。
    var fixedColorSchemeForSystemChrome: ColorScheme? {
        let light = UITraitCollection(userInterfaceStyle: .light)
        let dark = UITraitCollection(userInterfaceStyle: .dark)
        guard let lightLuminance = MTSKLightWipeTransitionSpec.relativeLuminance(
            of: palette.ui(.pageCanvas), traitCollection: light
        ), let darkLuminance = MTSKLightWipeTransitionSpec.relativeLuminance(
            of: palette.ui(.pageCanvas), traitCollection: dark
        ) else { return nil }
        if lightLuminance < 0.5, darkLuminance < 0.5 { return .dark }
        if lightLuminance >= 0.5, darkLuminance >= 0.5 { return .light }
        return nil
    }
}
