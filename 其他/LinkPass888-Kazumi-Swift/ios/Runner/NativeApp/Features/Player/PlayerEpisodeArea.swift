//
//  PlayerEpisodeArea.swift
//  Kazumi
//
//  从 PlayerScreen.swift 抽出：下方选集 / 评论区外壳与顶部操作栏。
//  PlayerScreen 只传 controller、选集与评论状态、标题、追番状态和动作回调；
//  评论加载、切集、落进度、换源面板与追番逻辑仍由 PlayerScreen 处理。
//

import SwiftUI

/// 选集区：
/// - 手机竖屏下栏顶部展示 `40pt`「标题＋换源/追番/下载」紧凑条；
/// - 宽屏非全屏（Duo 展开 / iPad / 手机横屏 / 桌面窗口）顶部预留安全间距并就近放置「换源/换线、追番、缓存剧集」胶囊行，下方紧跟「选集 / 评论」分段栏与内容。
struct PlayerEpisodeArea: View {
    var controller: PlayerController
    var episodes: PlayerEpisodePanelModel
    var commentsModel: PlayerCommentsModel
    var title: String
    var isWideSplitLayout: Bool
    var isFullscreen: Bool
    var containerTopInset: CGFloat
    var currentCollectType: CollectType
    var collectSymbolName: String
    var onCommentsTabSelected: () -> Void
    var onApplyCommentsSort: () -> Void
    var onSelectCommentEpisode: (Int) -> Void
    var onReloadComments: () -> Void
    var onSwitchEpisode: (Int) -> Void
    var onPersistProgress: () -> Void
    var onPrepareForNewEpisode: () -> Void
    var onDownloadsQueued: (Int) -> Void
    var onReturnToSources: () -> Void
    var onApplyCollectType: (CollectType) -> Void
    var onPresentSourceSwitcher: (String) -> Void

    @Environment(AppEnvironment.self) private var environment
    @Environment(\.colorScheme) private var colorScheme

    /// 从评论区进下载多选时先记一笔：等 detailTab 切到选集、面板
    /// 真正落进视图树（onChange 触发）后再置选择态，见
    /// beginDownloadSelection。
    @State private var pendingDownloadSelection = false

    var body: some View {
        VStack(spacing: 0) {
            if isWideSplitLayout {
                wideEpisodeActionBar()
                    .padding(.top, max(10, 18 - containerTopInset))
            } else {
                episodeAreaHeader()
                    .padding(.top, 6)
            }

            Picker("", selection: Binding(get: { episodes.detailTab }, set: { episodes.detailTab = $0 })) {
                ForEach(PlayerDetailTab.allCases) { tab in
                    Text(LocalizedStringKey(tab.rawValue)).tag(tab)
                }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal, 16)
            .padding(.top, 6)
            .padding(.bottom, 8)
            .onChange(of: episodes.detailTab) { _, tab in
                if tab == .comments {
                    // 用户自己切回评论，待进的下载多选作废，别等下次
                    // 切到选集时突然冒出来。
                    pendingDownloadSelection = false
                    onCommentsTabSelected()
                } else if pendingDownloadSelection {
                    pendingDownloadSelection = false
                    enterDownloadSelection()
                }
            }
            .onChange(of: commentsModel.isCommentsAscending) { _, _ in onApplyCommentsSort() }

            switch episodes.detailTab {
            case .episodes:
                PlayerEpisodesPane(
                    controller: controller,
                    episodes: episodes,
                    isFullscreen: isFullscreen,
                    onSwitchEpisode: onSwitchEpisode,
                    onPersistProgress: onPersistProgress,
                    onPrepareForNewEpisode: onPrepareForNewEpisode,
                    onDownloadsQueued: onDownloadsQueued,
                    onReturnToSources: onReturnToSources
                )
            case .comments:
                PlayerCommentsPane(
                    model: commentsModel,
                    episodeCount: controller.episodes.count,
                    onSelectEpisode: onSelectCommentEpisode,
                    onSortChanged: onApplyCommentsSort,
                    onReload: onReloadComments
                )
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(.systemBackground))
        .overlay(alignment: .leading) {
            if isWideSplitLayout {
                Rectangle()
                    .fill(Color(.separator).opacity(0.45))
                    .frame(width: 0.5)
            }
        }
        .onDisappear {
            pendingDownloadSelection = false
        }
    }

    private func wideCollectMenuButton(accent: Color) -> some View {
        Menu {
            ForEach(CollectType.enabledCases, id: \.rawValue) { type in
                Button {
                    onApplyCollectType(type)
                } label: {
                    if currentCollectType == type {
                        Label(type.buttonTitle, systemImage: "checkmark")
                    } else {
                        Label(type.buttonTitle, systemImage: type.statusSymbol)
                    }
                }
            }
            if currentCollectType != .none {
                Divider()
                Button(role: .destructive) {
                    onApplyCollectType(.none)
                } label: {
                    Label(String(localized: "取消追番"), systemImage: "trash")
                }
            }
        } label: {
            HStack(spacing: 5) {
                Image(systemName: collectSymbolName)
                    .font(.system(size: 13, weight: .semibold))
                Text(currentCollectType == .none ? String(localized: "追番") : currentCollectType.buttonTitle)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
            }
            .foregroundStyle(accent)
            .padding(.horizontal, 12)
            .frame(height: 32)
            .background(
                Capsule(style: .continuous)
                    .fill(Color(.secondarySystemBackground))
            )
            .frame(height: 36)
            .contentShape(Rectangle())
        }
        .tint(accent)
        .accessibilityLabel(String(localized: "追番状态"))
    }

    private func wideDownloadButton(accent: Color) -> some View {
        let hasEpisodes = !controller.episodes.isEmpty
        return Group {
            if episodes.isChoosingDownloads {
                Button {
                    withAnimation(.easeOut(duration: 0.18)) {
                        episodes.isChoosingDownloads = false
                        episodes.downloadSelection.removeAll()
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.down.circle.fill")
                            .font(.system(size: 13, weight: .semibold))
                        Text(String(localized: "结束多选"))
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(accent)
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(Capsule(style: .continuous).fill(Color(.secondarySystemBackground)))
                    .frame(height: 36)
                    .contentShape(Rectangle())
                }
                .buttonStyle(PlayerPressStyle())
                .accessibilityLabel(String(localized: "结束多选"))
            } else {
                Menu {
                    Button {
                        beginDownloadSelection()
                    } label: {
                        Label("选择剧集缓存", systemImage: "checklist")
                    }
                    .disabled(!hasEpisodes)

                    Button {
                        onPersistProgress()
                        environment.router.push(.download)
                    } label: {
                        Label("下载管理", systemImage: "arrow.down.circle")
                    }
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.down.circle")
                            .font(.system(size: 13, weight: .semibold))
                        Text(String(localized: "缓存剧集"))
                            .font(.system(size: 13, weight: .semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(accent)
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(Capsule(style: .continuous).fill(Color(.secondarySystemBackground)))
                    .frame(height: 36)
                    .contentShape(Rectangle())
                }
                .accessibilityLabel(String(localized: "下载剧集"))
            }
        }
    }

    /// 宽屏非全屏右栏顶部的就近操作栏：放置在「选集 / 评论」分段栏正上方，使切换线路/换源与缓存剧集紧贴选集网格且不挤占标题宽度。
    private func wideEpisodeActionBar() -> some View {
        let accent = KazumiPalette.accent(for: colorScheme)

        return HStack(spacing: 6) {
            episodeSourceAndRoadMenu(
                titleFallback: title,
                accent: accent,
                maxBadgeWidth: 200
            )
            Spacer(minLength: 4)
            wideCollectMenuButton(accent: accent)
                .fixedSize(horizontal: true, vertical: false)
            wideDownloadButton(accent: accent)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 16)
        .frame(height: 40)
    }

    /// 选集区顶部 `40pt`「状态＋换源」紧凑条（§6 F3）：
    /// 左侧展示当前番剧标题与集数定位，右侧放置「当前采集源/线路快切菜单胶囊」、「追番」与「下载」按钮。
    private func episodeAreaHeader() -> some View {
        let episodeNumber = max(1, controller.currentEpisode)
        let accent = KazumiPalette.accent(for: colorScheme)

        return HStack(spacing: 6) {
            Text("\(title) · \(String(localized: "第\(String(describing: episodeNumber))集"))")
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundStyle(.primary)
                .lineLimit(1)
                .truncationMode(.tail)
                .frame(maxWidth: .infinity, alignment: .leading)

            HStack(spacing: 4) {
                episodeSourceAndRoadMenu(titleFallback: title, accent: accent)
                episodeCollectMenuButton(accent: accent)
                episodeDownloadHeaderButton(accent: accent)
            }
            .layoutPriority(1)
        }
        .padding(.horizontal, 16)
        .frame(height: 40)
    }

    /// 1 次点击展开「线路切换 ＋ 采集规则源快切 ＋ 全部规则选源面板」菜单胶囊（§6 F3）。
    private func episodeSourceAndRoadMenu(
        titleFallback: String,
        accent: Color,
        maxBadgeWidth: CGFloat = 112
    ) -> some View {
        let currentPlugin = controller.effectivePluginName
        let currentRoadName: String? = controller.roads.indices.contains(controller.selectedRoad)
            ? PlayerEpisodesPane.roadName(controller.roads[controller.selectedRoad])
            : nil
        let badgeTitle: String = {
            let ruleLabel = currentPlugin.isEmpty ? String(localized: "换源") : currentPlugin
            if controller.roads.count > 1, let currentRoadName {
                return "\(ruleLabel) · \(currentRoadName)"
            }
            return ruleLabel
        }()

        return Menu {
            if !controller.roads.isEmpty {
                Section(String(localized: "切换线路")) {
                    ForEach(Array(controller.roads.enumerated()), id: \.offset) { index, road in
                        Button {
                            guard index != controller.selectedRoad else { return }
                            onPersistProgress()
                            episodes.downloadSelection.removeAll()
                            onPrepareForNewEpisode()
                            Task { await controller.selectRoad(index) }
                        } label: {
                            if index == controller.selectedRoad {
                                Label(PlayerEpisodesPane.roadItemTitle(road), systemImage: "checkmark")
                            } else {
                                Text(PlayerEpisodesPane.roadItemTitle(road))
                            }
                        }
                    }
                }
            }

            if !environment.plugins.pluginList.isEmpty {
                Section(String(localized: "切换采集源")) {
                    ForEach(environment.plugins.pluginList, id: \.name) { plugin in
                        Button {
                            guard plugin.name != currentPlugin else { return }
                            onPersistProgress()
                            episodes.downloadSelection.removeAll()
                            onPrepareForNewEpisode()
                            Task {
                                await controller.switchPlugin(
                                    named: plugin.name,
                                    preferredTitle: titleFallback
                                )
                            }
                        } label: {
                            if plugin.name == currentPlugin {
                                Label(plugin.name, systemImage: "checkmark")
                            } else {
                                Text(plugin.name)
                            }
                        }
                    }
                }
            }

            Section {
                Button {
                    onPresentSourceSwitcher(titleFallback)
                } label: {
                    Label(String(localized: "全部规则源对比…"), systemImage: "square.stack.3d.up")
                }
            }
        } label: {
            HStack(spacing: 4) {
                Text(badgeTitle)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Image(systemName: "chevron.down")
                    .font(.system(size: 12, weight: .semibold))
            }
            .foregroundStyle(accent)
            .padding(.horizontal, 10)
            .frame(maxWidth: maxBadgeWidth, minHeight: 32)
            .background(
                Capsule(style: .continuous)
                    .fill(Color(.secondarySystemBackground))
            )
            .frame(height: 36)
            .contentShape(Rectangle())
        }
        .tint(accent)
        .accessibilityLabel(String(localized: "切换采集源或线路，当前 \(badgeTitle)"))
    }

    /// 选集区顶部追番菜单按钮（胶囊高 `32pt`，触控高 `40pt ≥ 36pt`）。
    private func episodeCollectMenuButton(accent: Color) -> some View {
        Menu {
            ForEach(CollectType.enabledCases, id: \.rawValue) { type in
                Button {
                    onApplyCollectType(type)
                } label: {
                    if currentCollectType == type {
                        Label(type.buttonTitle, systemImage: "checkmark")
                    } else {
                        Label(type.buttonTitle, systemImage: type.statusSymbol)
                    }
                }
            }
            if currentCollectType != .none {
                Divider()
                Button(role: .destructive) {
                    onApplyCollectType(.none)
                } label: {
                    Label(String(localized: "取消追番"), systemImage: "trash")
                }
            }
        } label: {
            Image(systemName: collectSymbolName)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(accent)
                .frame(width: 36, height: 32)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color(.secondarySystemBackground))
                )
                .frame(width: 40, height: 40)
                .contentShape(Rectangle())
        }
        .tint(accent)
        .accessibilityLabel(String(localized: "追番状态"))
    }

    /// 选集区顶部下载切换按钮（胶囊高 `32pt`，触控高 `40pt ≥ 36pt`）。
    private func episodeDownloadHeaderButton(accent: Color) -> some View {
        let hasEpisodes = !controller.episodes.isEmpty
        return Group {
            if episodes.isChoosingDownloads {
                Button {
                    withAnimation(.easeOut(duration: 0.18)) {
                        episodes.isChoosingDownloads = false
                        episodes.downloadSelection.removeAll()
                    }
                } label: {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(accent)
                        .frame(width: 36, height: 32)
                        .background(Capsule(style: .continuous).fill(Color(.secondarySystemBackground)))
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PlayerPressStyle())
                .accessibilityLabel(String(localized: "结束多选"))
            } else {
                Menu {
                    Button {
                        beginDownloadSelection()
                    } label: {
                        Label("选择剧集缓存", systemImage: "checklist")
                    }
                    .disabled(!hasEpisodes)

                    Button {
                        onPersistProgress()
                        environment.router.push(.download)
                    } label: {
                        Label("下载管理", systemImage: "arrow.down.circle")
                    }
                } label: {
                    Image(systemName: "arrow.down.circle")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(accent)
                        .frame(width: 36, height: 32)
                        .background(Capsule(style: .continuous).fill(Color(.secondarySystemBackground)))
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel(String(localized: "下载剧集"))
            }
        }
    }

    /// 进下载多选：切 tab 与置选择态必须拆成两次视图更新。
    /// 从选集 tab 点时面板已在视图树里，带动画置位只插入操作条，
    /// 取消 / 全选 / 下载正常出现、格子能勾选；从评论区点时若同一
    /// 次更新里既切 tab 插入选集面板、又带动画置选择态（同时菜单
    /// 在消失、头部下载按钮换身份），真机上插入的面板没活过来：
    /// 操作条三个按钮不出现，格子点按也不勾选不切集、毫无反应
    /// （LP 2026-12-11）。先切 tab，等 detailTab 的 onChange 触发
    /// ——那时面板已落进视图树——再置选择态，走回选集 tab 那条已
    /// 验证的路径。不用 DispatchQueue.main.async 分拍：SwiftUI 可能
    /// 把两次状态变更合并回同一次更新，等于没拆。
    private func beginDownloadSelection() {
        guard !controller.episodes.isEmpty else { return }
        guard episodes.detailTab != .episodes else {
            enterDownloadSelection()
            return
        }
        pendingDownloadSelection = true
        episodes.detailTab = .episodes
    }

    private func enterDownloadSelection() {
        withAnimation(.easeOut(duration: 0.18)) {
            episodes.isChoosingDownloads = true
            episodes.downloadSelection.removeAll()
        }
    }
}
