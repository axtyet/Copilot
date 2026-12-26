import SwiftUI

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
