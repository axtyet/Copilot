import SwiftUI
import UIKit

struct PlayerEpisodesPane: View {
    var controller: PlayerController
    var episodes: PlayerEpisodePanelModel
    var isFullscreen: Bool
    var centersCurrentEpisode = false
    var onSwitchEpisode: (Int) -> Void
    var onPersistProgress: () -> Void
    var onPrepareForNewEpisode: () -> Void
    var onDownloadsQueued: (Int) -> Void
    var onReturnToSources: () -> Void

    @Environment(AppEnvironment.self) private var environment
    @Environment(SettingsStore.self) private var settings
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let total = controller.episodes.count
        let pageSize = 100
        let pages = max(1, (total + pageSize - 1) / pageSize)
        let currentPage = min(episodes.episodeGridPage, max(0, pages - 1))
        let lo = currentPage * pageSize
        let hi = min(total, lo + pageSize)
        let pageSelection = SystemMenuButton.Selection(options: (0 ..< pages).map { page in
            let a = page * pageSize + 1
            let b = min(total, (page + 1) * pageSize)
            return SystemMenuButton.Selection.Option(
                title: String(localized: "\(String(describing: a))–\(String(describing: b)) 集"),
                isSelected: episodes.episodeGridPage == page
            ) {
                episodes.episodeGridPage = page
            }
        })
        let pageTitle = String(localized: "\(String(describing: lo + 1))–\(String(describing: hi)) 集")
        let pageAccessibilityLabel = String(
            localized: "快速跳转，现在显示第 \(String(describing: lo + 1)) 到 \(String(describing: hi)) 集"
        )
        let showsSecondaryToolbar = isFullscreen
            ? (total > 0 || controller.roads.count > 1 || pages > 1)
            : (pages > 1 || episodes.isChoosingDownloads)

        VStack(spacing: 0) {
            if showsSecondaryToolbar {
                HStack(spacing: 8) {
                    if isFullscreen && (controller.roads.count > 1 || Self.selectedRoadHasNoName(controller)) {
                        roadMenu()
                    }
                    if pages > 1 && !episodes.isChoosingDownloads {
                        Group {
                            if isFullscreen {
                                SystemMenuButton(
                                    selection: pageSelection,
                                    title: pageTitle,
                                    symbol: "",
                                    accessibilityLabel: pageAccessibilityLabel,
                                    tint: KazumiPalette.accent(for: colorScheme),
                                    showsChevron: true,
                                    menuTint: KazumiPalette.accent(for: colorScheme),
                                    capsuleBackgroundColor: UIColor.white.withAlphaComponent(0.08),
                                    capsule: true
                                )
                            } else {
                                SwiftSelectionMenuButton(
                                    selection: pageSelection,
                                    title: pageTitle,
                                    accessibilityLabel: pageAccessibilityLabel
                                )
                                .fixedSize(horizontal: true, vertical: false)
                            }
                        }
                        .frame(height: 44)
                    }
                    Spacer(minLength: 0)
                    if episodes.isChoosingDownloads {
                        downloadSelectionActions()
                    } else if isFullscreen && total > 0 {
                        downloadEntryButton()
                    }
                }
                .padding(.horizontal, 16)
                .frame(height: 44)
            }

            if controller.isOfflineEpisodeList {
                Text("在线列表没加载出来，只显示已下载的")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 16)
                    .padding(.bottom, 8)
            }

            if case .failed(let message) = controller.phase {
                PlayerEpisodeFailureView(message: message, controller: controller, onReturnToSources: onReturnToSources)
            } else if total == 0 {
                Text("暂无选集")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        LazyVGrid(
                            columns: [GridItem(.adaptive(minimum: 64), spacing: 8)],
                            spacing: 8
                        ) {
                            ForEach(lo ..< hi, id: \.self) { index in
                                Button {
                                    let number = index + 1
                                    if episodes.isChoosingDownloads {
                                        let lite = environment.downloads.liteStatus(
                                            recordKey: Self.downloadRecordKey(controller),
                                            number: number
                                        )
                                        guard lite != .downloaded, lite != .queued, !lite.isDownloading else { return }
                                        if episodes.downloadSelection.contains(number) {
                                            episodes.downloadSelection.remove(number)
                                        } else {
                                            episodes.downloadSelection.insert(number)
                                        }
                                    } else {
                                        if controller.isOfflineEpisodeList,
                                           !(controller.episodes.indices.contains(index) && !controller.episodes[index].isEmpty) {
                                            return
                                        }
                                        onSwitchEpisode(number)
                                    }
                                } label: {
                                    episodeGridCell(index: index)
                                }
                                .buttonStyle(PlayerPressStyle())
                                .contextMenu {
                                    if !episodes.isChoosingDownloads, (settings.bangumiSyncEnable || settings.bangumiAutoMarkWatched) {
                                        Button {
                                            Task {
                                                await environment.bangumiProgress.markManually(
                                                    subjectID: controller.bangumiID,
                                                    episodeNumber: index + 1
                                                )
                                            }
                                        } label: {
                                            Label(String(localized: "标为已看 (Bangumi)"), systemImage: "checkmark.circle")
                                        }
                                    }
                                }
                                .id(index)
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 10)
                    }
                    .onAppear {
                        guard centersCurrentEpisode, total > 0 else { return }
                        let target = max(0, min(total - 1, controller.currentEpisode - 1))
                        Task { @MainActor in
                            try? await Task.sleep(for: .milliseconds(80))
                            proxy.scrollTo(target, anchor: .center)
                        }
                    }
                }
            }
        }
        .onChange(of: controller.selectedRoad) {
            episodes.downloadSelection.removeAll()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onAppear {
            if total > 0 {
                let page = max(0, (controller.currentEpisode - 1) / pageSize)
                episodes.episodeGridPage = page
            }
        }
    }

    private func episodeGridCell(index: Int) -> some View {
        let number = index + 1
        let isCurrent = number == controller.currentEpisode
        let isSelected = episodes.isChoosingDownloads && episodes.downloadSelection.contains(number)
        let lite = environment.downloads.liteStatus(recordKey: Self.downloadRecordKey(controller), number: number)
        let missing = controller.isOfflineEpisodeList
            && !(controller.episodes.indices.contains(index) && !controller.episodes[index].isEmpty)
        let solid = isCurrent && !episodes.isChoosingDownloads ? true : isSelected

        return Text("\(number)")
            .font(.subheadline.monospacedDigit().weight(solid || (isCurrent && episodes.isChoosingDownloads) ? .semibold : .regular))
            .foregroundStyle(cellForeground(solid: solid, isCurrent: isCurrent, lite: lite))
            .frame(maxWidth: .infinity, minHeight: 44)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(cellFill(solid: solid))
            )
            .overlay(alignment: .topTrailing) {
                let markColor = cellForeground(solid: solid, isCurrent: isCurrent, lite: lite)
                switch lite {
                case .downloaded:
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(markColor)
                        .padding(4)
                case .downloading:
                    Image(systemName: "arrow.down.circle.dotted")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(markColor)
                        .padding(4)
                case .queued:
                    Image(systemName: "clock")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(markColor)
                        .padding(4)
                case .failed:
                    Image(systemName: "exclamationmark.circle")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(markColor)
                        .padding(4)
                default:
                    EmptyView()
                }
            }
            .overlay {
                if case .downloading(let progress) = lite {
                    let fraction = max(0.02, min(1, progress))
                    let ringColor = cellForeground(solid: solid, isCurrent: isCurrent, lite: lite)
                    EdgeProgressRing(fraction: fraction, cornerRadius: 10)
                        .stroke(
                            ringColor,
                            style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round)
                        )
                        .padding(1)
                        .animation(.easeOut(duration: 0.25), value: fraction)
                }
            }
            .overlay(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .stroke(cellStroke(solid: solid, isCurrent: isCurrent), lineWidth: isCurrent && episodes.isChoosingDownloads ? 1.5 : 0.5)
            )
            .opacity(missing ? 0.45 : 1)
            .contentShape(Rectangle())
    }

    private func cellFill(solid: Bool) -> Color {
        if solid { return KazumiPalette.accent(for: colorScheme) }
        return isFullscreen ? KazumiPalette.glassSurface : Color(.secondarySystemBackground)
    }

    private func cellForeground(
        solid: Bool,
        isCurrent: Bool,
        lite: DownloadLiteStatus
    ) -> Color {
        if solid { return KazumiPalette.onAccent(for: colorScheme) }
        if isCurrent { return KazumiPalette.accent(for: colorScheme) }
        return .primary
    }

    private func cellStroke(solid: Bool, isCurrent: Bool) -> Color {
        if solid { return .clear }
        if isCurrent && episodes.isChoosingDownloads { return KazumiPalette.accent(for: colorScheme) }
        return Color(.separator)
    }

    // MARK: - 下载

    private func downloadEntryButton() -> some View {
        Button {
            withAnimation(.easeOut(duration: 0.18)) {
                episodes.isChoosingDownloads = true
                episodes.downloadSelection.removeAll()
            }
        } label: {
            Image(systemName: "arrow.down.circle")
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(KazumiPalette.accent(for: colorScheme))
                .frame(width: 44, height: 32)
                .background(
                    Capsule(style: .continuous)
                        .fill(KazumiPalette.glassSurface)
                )
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PlayerPressStyle())
        .accessibilityLabel(String(localized: "下载剧集"))
    }

    private func downloadSelectionActions() -> some View {
        let recordKey = Self.downloadRecordKey(controller)
        let downloaded = environment.downloads.downloadedNumbers(recordKey: recordKey)
        let selectable = max(0, controller.episodes.count - downloaded.count)
        let allSelected = selectable > 0 && episodes.downloadSelection.count >= selectable

        return HStack(spacing: 4) {
            Button("取消") {
                withAnimation(.easeOut(duration: 0.18)) {
                    episodes.isChoosingDownloads = false
                    episodes.downloadSelection.removeAll()
                }
            }
            .buttonStyle(PlayerPressStyle())
            .font(.system(size: 14))
            .foregroundStyle(.primary)
            .frame(height: 44)

            Button(allSelected ? "取消全选" : "全选") {
                if allSelected {
                    episodes.downloadSelection.removeAll()
                } else {
                    episodes.downloadSelection = Set(1 ... max(1, controller.episodes.count))
                        .subtracting(downloaded)
                }
            }
            .buttonStyle(PlayerPressStyle())
            .font(.system(size: 14))
            .foregroundStyle(KazumiPalette.accent(for: colorScheme))
            .frame(minWidth: 56, minHeight: 44)
            .disabled(selectable == 0)

            Button {
                startSelectedDownloads()
            } label: {
                Text(episodes.downloadSelection.isEmpty ? "下载" : String(localized: "下载 \(String(describing: episodes.downloadSelection.count)) 集"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(KazumiPalette.onAccent(for: colorScheme))
                    .padding(.horizontal, 12)
                    .frame(height: 32)
                    .background(
                        Capsule(style: .continuous)
                            .fill(KazumiPalette.accent(for: colorScheme))
                    )
                    .frame(height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PlayerPressStyle())
            .disabled(episodes.downloadSelection.isEmpty)
            .opacity(episodes.downloadSelection.isEmpty ? 0.4 : 1)
            .accessibilityLabel(String(localized: "下载选中的 \(String(describing: episodes.downloadSelection.count)) 集"))
        }
    }

    static func downloadRecordKey(_ controller: PlayerController) -> String {
        DownloadRecord.key(
            bangumiID: controller.bangumiID,
            pluginName: controller.effectivePluginName,
            road: controller.selectedRoad
        )
    }

    private func startSelectedDownloads() {
        let roadIndex = controller.selectedRoad
        guard controller.roads.indices.contains(roadIndex) else { return }
        let pages = controller.roads[roadIndex].data
        let items: [(number: Int, title: String, pageURL: String)] = episodes.downloadSelection.sorted().compactMap { number in
            let index = number - 1
            guard pages.indices.contains(index) else { return nil }
            let title = controller.episodes.indices.contains(index) ? controller.episodes[index] : ""
            return (number, title, pages[index])
        }
        guard !items.isEmpty else { return }

        let cachedSubject = BangumiSubjectCache.shared.item(for: controller.bangumiID)
        let libraryEntry = environment.library.entry(for: controller.bangumiID)
        let historyRecord = environment.library.record(for: controller.bangumiID)
        let resolvedTitle = [
            cachedSubject?.displayName,
            libraryEntry?.displayName,
            historyRecord?.bangumiName,
            controller.source?.itemName,
        ].compactMap { $0 }.first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty } ?? ""
        environment.downloads.enqueue(
            bangumiID: controller.bangumiID,
            title: resolvedTitle,
            coverURL: "",
            pluginName: controller.effectivePluginName,
            road: roadIndex,
            itemSource: controller.source?.detailURL ?? "",
            episodes: items
        )
        onDownloadsQueued(items.count)
        withAnimation(.easeOut(duration: 0.18)) {
            episodes.isChoosingDownloads = false
            episodes.downloadSelection.removeAll()
        }
    }

    @ViewBuilder
    private func roadMenu() -> some View {
        let selection = SystemMenuButton.Selection(
            options: controller.roads.enumerated().map { index, road in
                .init(
                    title: Self.roadItemTitle(road),
                    isSelected: index == controller.selectedRoad
                ) {
                    guard index != controller.selectedRoad else { return }
                    onPersistProgress()
                    onPrepareForNewEpisode()
                    Task { await controller.selectRoad(index) }
                }
            }
        )
        let title = controller.roads.indices.contains(controller.selectedRoad)
            ? Self.roadName(controller.roads[controller.selectedRoad])
            : String(localized: "线路")
        Group {
            if isFullscreen {
                let accent = KazumiPalette.accent(for: colorScheme)
                SystemMenuButton(
                    selection: selection,
                    title: title,
                    symbol: "",
                    accessibilityLabel: String(localized: "选择线路"),
                    tint: accent,
                    showsChevron: true,
                    menuTint: accent,
                    capsuleBackgroundColor: UIColor.white.withAlphaComponent(0.08),
                    capsule: true
                )
            } else {
                SwiftSelectionMenuButton(
                    selection: selection,
                    title: title,
                    accessibilityLabel: String(localized: "选择线路")
                )
            }
        }
        .frame(height: 44)
    }

    private static func selectedRoadHasNoName(_ controller: PlayerController) -> Bool {
        guard controller.roads.indices.contains(controller.selectedRoad) else { return true }
        return controller.roads[controller.selectedRoad].name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
    }

    static func roadName(_ road: Road) -> String {
        let name = road.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "线路" : name
    }

    static func roadItemTitle(_ road: Road) -> String {
        let name = roadName(road)
        return road.data.isEmpty ? name : String(localized: "\(String(describing: name)) · \(String(describing: road.data.count)) 集")
    }
}

struct PlayerEpisodeFailureView: View {
    var message: String
    var controller: PlayerController
    var onReturnToSources: () -> Void

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        VStack(spacing: 12) {
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            HStack(spacing: 10) {
                Button {
                    Task { await controller.retry() }
                } label: {
                    Text("重试")
                        .foregroundStyle(KazumiPalette.onAccent(for: colorScheme))
                }
                .buttonStyle(.borderedProminent)

                Button("返回选源") {
                    onReturnToSources()
                }
                    .buttonStyle(.bordered)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .tint(KazumiPalette.accent(for: colorScheme))
    }
}
