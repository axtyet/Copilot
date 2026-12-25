//
//  PlayerEpisodesPane.swift
//  Kazumi
//
//  从 PlayerScreen.swift 抽出：选集网格、下载多选、线路菜单与剧集加载失败视图。
//  PlayerScreen 只传 controller、选集状态、全屏标志和动作回调；切集、
//  落进度、准备新集、下载提示与返回选源仍由 PlayerScreen 处理。
//

import SwiftUI
import UIKit

/// 选集面板：非全屏下方与全屏抽屉共用同一份网格和下载选择态。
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
        // 非全屏态下 `episodeAreaHeader` 已承载线路/规则快切与下载入口；此处仅在全屏抽屉、多页分块或下载多选态展示操作条。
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
                                    // 抽屉恒深色：胶囊底半透白，不要
                                    // secondarySystemBackground 黑实面
                                    // （LP 2026-12-11 定案：黑色填充改
                                    // 半透明）。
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

            // 在线列表没抓到、只剩本地这份时，顶部说一句（Colo v3 第 9 条）。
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
            // 进来就把当前集那一块翻出来，不用用户再去找
            if total > 0 {
                let page = max(0, (controller.currentEpisode - 1) / pageSize)
                episodes.episodeGridPage = page
            }
        }
    }

    /// 网格里一格：当前集主题色底 + onAccent 字（与详情页标签条同组合：深色档深主题色字、浅色档白字），其余系统底。
    private func episodeGridCell(index: Int) -> some View {
        let number = index + 1
        let isCurrent = number == controller.currentEpisode
        // 选择态里正在播改成描边，不然跟「已选」分不清（Colo 5090）。
        let isSelected = episodes.isChoosingDownloads && episodes.downloadSelection.contains(number)
        let lite = environment.downloads.liteStatus(recordKey: Self.downloadRecordKey(controller), number: number)
        // 在线列表没抓到、退回下载记录时，没下好的集是空格子（Colo v3 第 9 条）。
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
                // 已下载一颗下箭头、下载中一颗虚线下箭头、排队中一颗钟（Colo 5090 / LP 5187）。
                // 失败不再在格子上常驻：LP 5115 说那不该一直挂着，改成渲一句提示（见 failureNotice）。
                // LP 5187：符号颜色跟集数字一致，字号再大一级。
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
                    // LP 5194：下载失败给一颗感叹号。
                    Image(systemName: "exclamationmark.circle")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(markColor)
                        .padding(4)
                default:
                    EmptyView()
                }
            }
            .overlay {
                // 真的在下才给进度，排队中只有钟（Colo 5090 特意分开的两条）。
                // 进度贴着格子自己的圆角绕一圈（LP 5481）：原来那条直条压在圆角底边上，
                // 两头戳出弧线以外，跟胶囊的 R 对不上。
                if case .downloading(let progress) = lite {
                    let fraction = max(0.02, min(1, progress))
                    // 从左边正中起画、顺着边框顺时针走（LP 5499）；颜色跟格子里的数字同一个，
                    // 不用主题色——主题色在这块底上会跟集数打架。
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
            // 已下载 / 排队中的格子不让点，但颜色不变浅（LP 5187）。
            .opacity(missing ? 0.45 : 1)
            .contentShape(Rectangle())
    }

    /// 格子底：实心主题色填充保持实心；普通格全屏抽屉里半透
    /// 白（glassSurface，不要黑色实面，LP 2026-12-11 定案），
    /// 非全屏选集区照旧系统底、跟 App 外观走。
    private func cellFill(solid: Bool) -> Color {
        if solid { return KazumiPalette.accent(for: colorScheme) }
        return isFullscreen ? KazumiPalette.glassSurface : Color(.secondarySystemBackground)
    }

    /// 格子里的数字颜色：实心时 onAccent（深主题色/白，随明暗），其余跟着系统。
    /// LP 5187：已下载不再变浅，数字跟普通集一个色。
    private func cellForeground(
        solid: Bool,
        isCurrent: Bool,
        lite: DownloadLiteStatus
    ) -> Color {
        if solid { return KazumiPalette.onAccent(for: colorScheme) }
        if isCurrent { return KazumiPalette.accent(for: colorScheme) }
        return .primary
    }

    /// 描边：实心时不描；选择态里正在播描主题色，其余跟系统分隔线。
    private func cellStroke(solid: Bool, isCurrent: Bool) -> Color {
        if solid { return .clear }
        if isCurrent && episodes.isChoosingDownloads { return KazumiPalette.accent(for: colorScheme) }
        return Color(.separator)
    }

    // MARK: - 下载（LP 5084 / Colo 5090）

    /// 面板顶行最右端的下载入口：32 高的胶囊，点击区域给到 44。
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
                        // 下载入口只在全屏抽屉出现：胶囊底半透白，
                        // 不要黑色实面（LP 2026-12-11 定案）。
                        .fill(KazumiPalette.glassSurface)
                )
                // 胶囊只有 32 高，但手指该点得中 44（Colo 5090）。
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(PlayerPressStyle())
        .accessibilityLabel(String(localized: "下载剧集"))
    }

    /// 选择态的三颗按钮：取消 / 全选（取消全选）/ 下载 N 集。
    /// 线路菜单还在左边，这里不占它的位置（LP 5100）。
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
                // 两个词都占位，按钮不跳（Colo 5090）。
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

    /// 这份记录的身份：同一部番 + 同一条规则 + 同一条线路一份。
    static func downloadRecordKey(_ controller: PlayerController) -> String {
        DownloadRecord.key(
            bangumiID: controller.bangumiID,
            pluginName: controller.effectivePluginName,
            road: controller.selectedRoad
        )
    }

    /// 把勾中的集数交给下载中心。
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
            // 条目身份一起存：回放时它才是接口模式要的 vod_id（LP 5508/5512）。
            itemSource: controller.source?.detailURL ?? "",
            episodes: items
        )
        onDownloadsQueued(items.count)
        withAnimation(.easeOut(duration: 0.18)) {
            episodes.isChoosingDownloads = false
            episodes.downloadSelection.removeAll()
        }
    }

    /// 线路：多于一条时才出现，按钮上写当前实际在用的那条线路名。
    @ViewBuilder
    private func roadMenu() -> some View {
        let selection = SystemMenuButton.Selection(
            options: controller.roads.enumerated().map { index, road in
                .init(
                    title: Self.roadItemTitle(road),
                    isSelected: index == controller.selectedRoad
                ) {
                    guard index != controller.selectedRoad else { return }
                    // 换线路 = 重新解析这一集，进度按原版先落一次。
                    onPersistProgress()
                    onPrepareForNewEpisode()
                    Task { await controller.selectRoad(index) }
                }
            }
        )
        // 不预设「线路 1」：来源给什么名字就显示什么名字（cht／chs 这种照抄），
        // 也不自己编号（LP 3370 / Colo 3371）。
        let title = controller.roads.indices.contains(controller.selectedRoad)
            ? Self.roadName(controller.roads[controller.selectedRoad])
            : String(localized: "线路")
        Group {
            if isFullscreen {
                // 字和箭头取设置里的主题色（LP 7379）：横屏这颗是 UIKit 按钮，
                // 传 .accentColor 经 UIColor 桥接脱离 SwiftUI 环境，解析不出
                // AppRoot 设的主题色；显式取调色板。胶囊底半透白，不要
                // 黑色实面（LP 2026-12-11 定案，覆盖 Colo 7382 浅灰胶囊）。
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

    /// 当前这条线路有没有名字：没名字时左边要写「线路」占位（LP 5127）。
    private static func selectedRoadHasNoName(_ controller: PlayerController) -> Bool {
        guard controller.roads.indices.contains(controller.selectedRoad) else { return true }
        return controller.roads[controller.selectedRoad].name
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .isEmpty
    }

    /// 线路名照抄来源给的；来源没给名字就只写「线路」，不编号。
    static func roadName(_ road: Road) -> String {
        let name = road.name.trimmingCharacters(in: .whitespacesAndNewlines)
        return name.isEmpty ? "线路" : name
    }

    /// 菜单里那一条：线路名 · N 集（集数拿不到就不标，别写 0）。
    static func roadItemTitle(_ road: Road) -> String {
        let name = roadName(road)
        return road.data.isEmpty ? name : String(localized: "\(String(describing: name)) · \(String(describing: road.data.count)) 集")
    }
}

/// 剧集没能加载时，这句话和「重试」就放在平时列剧集的位置（LP 3286 / Colo 3287）。
/// 「返回选源」先留着：用户还能退回去挑别的来源。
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
                    // 主题色填充上的字走 onAccent（浅主题色填充配
                    // 深主题色字）；borderedProminent 默认白字，
                    // 抽屉恒深色时压浅主题色填充看不清。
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
