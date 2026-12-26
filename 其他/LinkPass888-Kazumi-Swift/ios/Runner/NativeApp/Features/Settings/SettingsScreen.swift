import SwiftUI

struct SettingsCategory: Identifiable, Hashable {
    enum Destination: Hashable {
        case player
        case danmaku
        case pluginList
        case pluginShop
        case download
        case notification
        case theme
        case syncBackup
        case network
        case update
        case logs
        case storage
        case about
    }

    let id: String
    let label: String
    let description: String
    let symbol: String
    let destination: Destination
}

struct SettingsGroup: Identifiable, Hashable {
    let id: String
    let title: String
    let categories: [SettingsCategory]
}

extension SettingsGroup {
    static let all: [SettingsGroup] = [
        SettingsGroup(
            id: "playback",
            title: String(localized: "播放"),
            categories: [
                SettingsCategory(
                    id: "player",
                    label: String(localized: "播放设置"),
                    description: String(localized: "解码、渲染与播放行为"),
                    symbol: "play.rectangle.on.rectangle",
                    destination: .player
                ),
                SettingsCategory(
                    id: "danmaku",
                    label: String(localized: "弹幕设置"),
                    description: String(localized: "弹幕来源与显示效果"),
                    symbol: "captions.bubble",
                    destination: .danmaku
                ),
            ]
        ),
        SettingsGroup(
            id: "resource",
            title: String(localized: "资源"),
            categories: [
                SettingsCategory(
                    id: "plugin",
                    label: String(localized: "规则管理"),
                    description: String(localized: "番剧资源规则"),
                    symbol: "puzzlepiece.extension",
                    destination: .pluginList
                ),
                SettingsCategory(
                    id: "download",
                    label: String(localized: "下载设置"),
                    description: String(localized: "离线下载"),
                    symbol: "arrow.down.circle",
                    destination: .download
                ),
            ]
        ),
        SettingsGroup(
            id: "application",
            title: String(localized: "应用"),
            categories: [
                SettingsCategory(
                    id: "notification",
                    label: String(localized: "通知设置"),
                    description: String(localized: "追番更新提醒"),
                    symbol: "bell",
                    destination: .notification
                ),
                SettingsCategory(
                    id: "theme",
                    label: String(localized: "外观与界面"),
                    description: String(localized: "主题、显示效果与启动页"),
                    symbol: "paintpalette",
                    destination: .theme
                ),
                SettingsCategory(
                    id: "syncBackup",
                    label: String(localized: "同步设置"),
                    description: String(localized: "追番同步与多设备同步"),
                    symbol: "icloud",
                    destination: .syncBackup
                ),
                SettingsCategory(
                    id: "network",
                    label: String(localized: "网络设置"),
                    description: String(localized: "访问加速"),
                    symbol: "globe",
                    destination: .network
                ),
            ]
        ),
        SettingsGroup(
            id: "other",
            title: String(localized: "其他"),
            categories: [
                SettingsCategory(
                    id: "update",
                    label: String(localized: "更新设置"),
                    description: String(localized: "应用与规则更新"),
                    symbol: "arrow.down.app",
                    destination: .update
                ),
                SettingsCategory(
                    id: "storage",
                    label: String(localized: "存储与日志"),
                    description: String(localized: "图片缓存与错误日志"),
                    symbol: "externaldrive",
                    destination: .storage
                ),
                SettingsCategory(
                    id: "about",
                    label: String(localized: "关于"),
                    description: String(localized: "版本与开源信息"),
                    symbol: "info.circle",
                    destination: .about
                ),
            ]
        ),
    ]
}

struct SettingsScreen: View {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(AppRouter.self) private var router

    @State private var containerSize: CGSize = .zero

    private var isWideTier: Bool {
        containerSize.width >= 700 && containerSize.height >= 600
    }

    private var isShortTier: Bool {
        containerSize.width >= 700 && containerSize.height < 600
    }

    var body: some View {
        List {
            ForEach(SettingsGroup.all) { group in
                    Section {
                        ForEach(group.categories) { category in
                            categoryRow(category)
                                .listRowBackground(KazumiPalette.groupedRow(for: colorScheme))
                        }
                    } header: {
                        Text(group.title)
                    }
                }
                #if DEBUG
                Section("开发验证") {
                    NavigationLink {
                        KazumiIntentDebugView()
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "command")
                                .font(.system(size: 18, weight: .semibold))
                                .foregroundStyle(KazumiPalette.accent(for: colorScheme))
                                .frame(width: 30)
                            Text("快捷指令验证")
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                    }
                    .accessibilityIdentifier("debug-intents")
                }
                #endif
        }
        .frame(maxWidth: 700)
        .frame(maxWidth: .infinity)
        .scrollEdgeEffectStyle(.soft, for: .top)
        .navigationTitle("设置")
        .navigationBarTitleDisplayMode(isShortTier ? .inline : .large)
        .scrollContentBackground(.hidden)
        .background(KazumiPalette.groupedBackground(for: colorScheme).ignoresSafeArea())
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { size in
            guard size.width > 0 else { return }
            containerSize = size
        }
    }

    // MARK: - 分类行

    @ViewBuilder
    private func categoryRow(_ category: SettingsCategory) -> some View {
        switch category.destination {
        case .player:
            Button { router.push(.playerSettings) } label: { tile(category) }
                .buttonStyle(.plain)
        case .danmaku:
            Button { router.push(.danmakuSettings) } label: { tile(category) }
                .buttonStyle(.plain)
        case .notification:
            Button { router.push(.notificationSettings) } label: { tile(category) }
                .buttonStyle(.plain)
        case .theme:
            Button { router.push(.themeSettings) } label: { tile(category) }
                .buttonStyle(.plain)
        case .syncBackup:
            Button { router.push(.syncBackup) } label: { tile(category) }
                .buttonStyle(.plain)
        case .network:
            Button { router.push(.networkSettings) } label: { tile(category) }
                .buttonStyle(.plain)
        case .update:
            Button { router.push(.updateSettings) } label: { tile(category) }
                .buttonStyle(.plain)
        case .download:
            Button { router.push(.downloadSettings) } label: { tile(category) }
                .buttonStyle(.plain)
        case .pluginList:
            Button { router.push(.pluginList) } label: { tile(category) }
                .buttonStyle(.plain)
        case .pluginShop:
            Button { router.push(.pluginShop) } label: { tile(category) }
                .buttonStyle(.plain)
        case .logs:
            Button { router.push(.logs) } label: { tile(category) }
                .buttonStyle(.plain)
        case .storage:
            Button { router.push(.storage) } label: { tile(category) }
                .buttonStyle(.plain)
        case .about:
            Button { router.push(.about) } label: { tile(category) }
                .buttonStyle(.plain)
        }
    }

    private func tile(_ category: SettingsCategory) -> some View {
        HStack(spacing: 12) {
            Image(systemName: category.symbol)
                .font(.system(size: 18, weight: .semibold)) // 图标尺寸：与列表其他分类图标的视觉大小对齐
                .foregroundStyle(KazumiPalette.accent(for: colorScheme))
                .frame(width: 30)
            Text(category.label)
                .font(.body)
                .foregroundStyle(.primary)
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}
