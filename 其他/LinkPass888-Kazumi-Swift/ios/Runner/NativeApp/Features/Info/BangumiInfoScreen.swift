import Photos
import SwiftUI
import UIKit

struct BangumiInfoScreen: View {
    var bangumiID: Int
    var zoomNamespace: Namespace.ID?
    var opensSourcesOnEntry = false

    @State private var didHandleEntrySources = false
    @State private var controller: InfoController?
    @State private var didFailToLoad = false
    @State private var isShowingSources = false
    @State private var selectedTab: InfoTab = .overview
    @State private var startPlayingButtonHeight: CGFloat = 0
    @State private var collectMenuHeight: CGFloat = 36
    @State private var toastMessage: String?
    @State private var pendingTimelineItem: BangumiItem?
    @State private var returnToSourcesAfterPlayer = false
    @State private var didPushPlayerFromHere = false
    @State private var depthBeforePlayer = 0
    @State private var sourceNavigationRevision: UInt = 0
    @State private var containerSize: CGSize = .zero
    @State private var titleHeight: CGFloat = 0
    @State private var scrollTopOffset: CGFloat = 0
    @State private var didCaptureScrollTop = false
    @State private var barTitleModel = BangumiInfoBarTitleModel()
    @State private var isVerticalBar = false

    private var isWideTier: Bool {
        containerSize.width >= 700 && containerSize.height >= 600
    }

    private var isShortTier: Bool {
        containerSize.width >= 700 && containerSize.height < 600
    }

    private var threeColumn: Bool {
        containerSize.width >= 860 && !dynamicTypeSize.isAccessibilitySize
    }

    private var threeColumnWidth: CGFloat {
        max(0, (containerSize.width - 80) / 3)
    }

    private var navigationDepth: Int {
        router.popularPath.count + router.timelinePath.count
            + router.collectPath.count + router.myPath.count
    }

    @Environment(AppEnvironment.self) private var environment
    @Environment(LibraryStore.self) private var library
    @Environment(AppRouter.self) private var router
    @Environment(SettingsStore.self) private var settings
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var isActiveSourcesEntry: Bool {
        router.selectedDestination == .popular && router.popularPath.last == .bangumiSources(bangumiID: bangumiID)
    }

    var body: some View {
        Group {
            if let controller {
                content(controller)
            } else if didFailToLoad {
                failedView
            } else {
                ProgressView()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(KazumiPalette.background(for: colorScheme).ignoresSafeArea())
        .navigationBarTitleDisplayMode(.inline)
        .kazumiZoomDestination(id: bangumiID, namespace: zoomNamespace)
        .task {
            if controller == nil {
                await load()
            }
        }
        .onChange(of: router.externalModalDismissalRevision) { _, _ in
            if opensSourcesOnEntry { didHandleEntrySources = true }
            isShowingSources = false
        }
        .onChange(of: router.externalNavigationRevision) { _, _ in
            returnToSourcesAfterPlayer = false
            didPushPlayerFromHere = false
            pendingTimelineItem = nil
            controller?.closeSourceSearch()
        }
        .onChange(of: bangumiID) { _, _ in
            controller = nil
            didFailToLoad = false
        }
    }

    private var failedView: some View {
        VStack(spacing: 14) {
            Image(systemName: "wifi.exclamationmark")
                .font(.system(size: 34, weight: .regular))
                .foregroundStyle(KazumiPalette.secondaryText(for: colorScheme))
            Text("详情没能加载")
                .font(.body.weight(.semibold))
            Text("网络好像不太顺，点一下重新加载。")
                .font(.subheadline)
                .foregroundStyle(KazumiPalette.secondaryText(for: colorScheme))
                .multilineTextAlignment(.center)
            Button {
                didFailToLoad = false
                Task { await load() }
            } label: {
                Text("重新加载")
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 20)
                    .padding(.vertical, 10)
                    .background(Capsule(style: .continuous).fill(KazumiPalette.accent(for: colorScheme)))
                    .foregroundStyle(KazumiPalette.onAccent(for: colorScheme))
            }
            .buttonStyle(.plain)
            .padding(.top, 4)
        }
        .padding(.horizontal, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    // MARK: - 内容

    private func content(_ controller: InfoController) -> some View {
        ZStack(alignment: .bottomTrailing) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        if threeColumn {
                            title(controller)
                            HStack(alignment: .top, spacing: 24) {
                                coverColumn(controller)
                                infoColumn(controller, coverHeight: threeColumnWidth / Self.bigCoverAspectRatio)
                                    .frame(width: threeColumnWidth, alignment: .topLeading)
                                tabColumn(controller, proxy: proxy)
                                    .frame(width: threeColumnWidth, alignment: .topLeading)
                            }
                        } else if isWideTier {
                            title(controller)
                            HStack(alignment: .top, spacing: 24) {
                                hero(controller)
                                    .frame(width: wideLeftColumnWidth, alignment: .topLeading)
                                tabColumn(controller, proxy: proxy)
                            }
                        } else {
                            VStack(alignment: .leading, spacing: 12) {
                                title(controller)
                                hero(controller)
                            }
                            tabColumn(controller, proxy: proxy)
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.bottom, contentBottomPadding)
                }
                .scrollIndicators(.hidden)
                .containerRelativeFrame(.horizontal)
                .scrollEdgeEffectStyle(.soft, for: .top)
                .onScrollGeometryChange(for: CGFloat.self) { geometry in
                    geometry.contentOffset.y
                } action: { _, scrolled in
                    if !didCaptureScrollTop {
                        scrollTopOffset = scrolled
                        didCaptureScrollTop = true
                    }
                    let height = titleHeight > 0 ? titleHeight : 28
                    barTitleModel.update((scrolled - scrollTopOffset) / height)
                }
            }

            startPlayingButton
        }
        .overlay(alignment: .top) { toastView }
        .onGeometryChange(for: CGSize.self) { proxy in
            proxy.size
        } action: { size in
            containerSize = size
        }
        .animation(.easeOut(duration: 0.2), value: toastMessage)
        .modifier(VerticalBarProbe { isVerticalBar = $0 })
        .toolbar {
            ToolbarItem(placement: .principal) {
                if !isVerticalBar {
                    BangumiInfoBarTitle(title: controller.item.displayName, model: barTitleModel)
                }
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                moreMenu(controller)
            }
        }
        .sheet(isPresented: $isShowingSources) {
            let current = controller
            SourceSheet(
                controller: current,
                onPlay: { pluginName, result in
                    guard router.pendingExternalLink == nil, isShowingSources,
                          !opensSourcesOnEntry || isActiveSourcesEntry else { return }
                    SourceSheetCoordinator.shared.cacheController(current)
                    sourceNavigationRevision = router.externalNavigationRevision
                    isShowingSources = false
                    returnToSourcesAfterPlayer = false
                    didPushPlayerFromHere = true
                    depthBeforePlayer = navigationDepth
                    let point = resumePoint(for: current.item.id, pluginName: pluginName)
                    router.push(
                        .player(
                            bangumiID: current.item.id,
                            episode: point?.episode ?? 1,
                            source: PlaybackSource(
                                pluginName: pluginName,
                                itemName: result.name,
                                detailURL: result.src,
                                directMediaURL: MediaUtility.isMediaURL(result.src) ? result.src : nil
                            ),
                            resumeRoad: point?.road,
                            resumeFromHistory: true,
                            resumeRule: nil
                        )
                    )
                },
                onOpenRuleShop: {
                    guard router.pendingExternalLink == nil,
                          !opensSourcesOnEntry || (isShowingSources && isActiveSourcesEntry) else { return }
                    sourceNavigationRevision = router.externalNavigationRevision
                    isShowingSources = false
                    returnToSourcesAfterPlayer = true
                    depthBeforePlayer = navigationDepth
                    router.push(.pluginShop)
                }
            )
        }
        .onAppear {
            guard opensSourcesOnEntry, !didHandleEntrySources,
                  router.pendingExternalLink == nil, isActiveSourcesEntry else { return }
            didHandleEntrySources = true
            SheetTiming.begin()
            SheetTiming.markReady()
            isShowingSources = true
        }
        .onChange(of: navigationDepth) { _, newDepth in
            guard sourceNavigationRevision == router.externalNavigationRevision,
                  router.pendingExternalLink == nil,
                  newDepth <= depthBeforePlayer else { return }
            let reopenSources = didPushPlayerFromHere
                && SourceSheetCoordinator.shared.consumeShouldReopenSourcesOnReturn(for: bangumiID)
            let shouldOpen = returnToSourcesAfterPlayer || reopenSources
            returnToSourcesAfterPlayer = false
            didPushPlayerFromHere = false
            guard shouldOpen else { return }
            SheetTiming.begin()
            SheetTiming.markReady()
            isShowingSources = true
        }
        .confirmationDialog(
            "添加到时间表",
            isPresented: Binding(
                get: { pendingTimelineItem != nil },
                set: { if !$0 { pendingTimelineItem = nil } }
            ),
            titleVisibility: .visible
        ) {
            Button("标记为在看并添加") {
                guard let item = pendingTimelineItem else { return }
                pendingTimelineItem = nil
                markWatchingAndEnableTimeline(item)
            }
            Button("取消", role: .cancel) { pendingTimelineItem = nil }
        } message: {
            Text("时间表只放「在看」的番。要标记为在看，再添加到时间表吗？")
        }
    }

    // MARK: - 顶栏

    private func title(_ controller: InfoController) -> some View {
        Text(controller.item.displayName)
            .font(.title.weight(.bold))
            .foregroundStyle(.primary)
            .lineLimit(2)
            .frame(maxWidth: .infinity, alignment: .leading)
            .onGeometryChange(for: CGFloat.self) { proxy in
                proxy.size.height
            } action: { height in
                titleHeight = height
            }

    }

    private func tabColumn(
        _ controller: InfoController,
        proxy: ScrollViewProxy
    ) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            tabStrip(controller)
            tabContent(controller, onExpandComment: { id in
                withAnimation(.easeOut(duration: 0.2)) {
                    proxy.scrollTo(id, anchor: .center)
                }
            })
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
    }

    private var contentBottomPadding: CGFloat {
        max(96, startPlayingButtonHeight + 34)
    }

    private func moreMenu(_ controller: InfoController) -> some View {
        Menu {
            Button {
                copyTitle(controller)
            } label: {
                Label("复制标题", systemImage: "doc.on.doc")
            }
            Button {
                saveCover(controller)
            } label: {
                Label("保存封面", systemImage: "square.and.arrow.down")
            }
            Button {
                openExternally(controller)
            } label: {
                Label("外部打开", systemImage: "safari")
            }
        } label: {
            Image(systemName: "ellipsis")
        }
        .tint(.primary)
        .accessibilityLabel("更多")
    }
}

// MARK: - 顶栏标题进度

@MainActor
@Observable
final class BangumiInfoBarTitleModel {
    private(set) var progress: CGFloat = 0
    private var lastWritten: CGFloat = -1

    func update(_ raw: CGFloat) {
        let clamped = min(max(raw, 0), 1)
        let quantized = (clamped * 100).rounded() / 100
        guard quantized != lastWritten else { return }
        lastWritten = quantized
        progress = quantized
    }
}

private struct BangumiInfoBarTitle: View {
    let title: String
    var model: BangumiInfoBarTitleModel

    var body: some View {
        Text(title)
            .font(.headline)
            .lineLimit(1)
            .opacity(model.progress)
            .accessibilityHidden(model.progress < 0.5)
    }
}

// MARK: - 封面 + 条目信息

extension BangumiInfoScreen {
    private func hero(_ controller: InfoController) -> some View {
        let stacked = dynamicTypeSize.isAccessibilitySize
        let height = heroCoverHeight
        let wide = isWideTier
        let short = isShortTier
        let shortHeight = min(height, 260)
        return Group {
            if stacked {
                VStack(alignment: .leading, spacing: 16) {
                    let width = heroStackedCoverWidth
                    BangumiRemoteImage(url: controller.item.largeImage)
                        .frame(
                            width: width,
                            height: min(width / Self.bigCoverAspectRatio, heroStackedMaxCoverHeight)
                        )
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    infoColumn(controller, coverHeight: 0)
                }
            } else if wide {
                VStack(alignment: .leading, spacing: 16) {
                    let width = wideCoverWidth
                    BangumiRemoteImage(url: controller.item.largeImage)
                        .frame(width: width, height: width / Self.bigCoverAspectRatio)
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                    infoColumn(controller, coverHeight: 0)
                }
            } else if short {
                HStack(alignment: .top, spacing: 16) {
                    cover(
                        controller.item,
                        width: shortHeight * Self.bigCoverAspectRatio,
                        height: shortHeight
                    )
                    infoColumn(controller, coverHeight: shortHeight)
                }
            } else {
                HStack(alignment: .top, spacing: 16) {
                    cover(controller.item, width: heroCoverWidth, height: height)
                    infoColumn(controller, coverHeight: height)
                }
            }
        }
        .padding(.vertical, short ? 9 : 12)
        .padding(.horizontal, 12)
        .frame(minHeight: (stacked || wide) ? 0 : (short ? shortHeight + 18 : height + 24), alignment: .top)
        .background { backdrop(controller) }
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    private var heroStackedCoverWidth: CGFloat {
        max(84, infoRowWidth - 24)
    }

    private var heroStackedMaxCoverHeight: CGFloat {
        let screenHeight = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .first?.screen.bounds.height ?? 844
        return screenHeight * 0.3
    }

    private func backdrop(_ controller: InfoController) -> some View {
        BangumiRemoteImage(url: controller.item.largeImage, maxPixelSize: 120)
            .blur(radius: 26)
            .overlay {
                KazumiPalette.background(for: colorScheme)
                    .opacity(colorScheme == .dark ? 0.62 : 0.74)
            }
    }

    private func coverColumn(_ controller: InfoController) -> some View {
        let width = threeColumnWidth
        return BangumiRemoteImage(url: controller.item.largeImage)
            .frame(width: width, height: width / Self.bigCoverAspectRatio)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            .frame(width: width, alignment: .topLeading)
            .accessibilityLabel(controller.item.displayName)
    }

    private func cover(_ item: BangumiItem, width: CGFloat, height: CGFloat) -> some View {
        BangumiRemoteImage(url: item.largeImage)
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
    }

    private static let bigCoverAspectRatio: CGFloat = 0.67

    private static let collectMenuGap: CGFloat = 8

    private var infoRowWidth: CGFloat {
        min(max(0, containerSize.width - 32), 950)
    }

    private var wideLeftColumnWidth: CGFloat {
        min(containerSize.width * 0.38, 520)
    }

    private var wideCoverWidth: CGFloat {
        max(84, wideLeftColumnWidth - 24)
    }

    private var heroCoverWidth: CGFloat {
        max(84, (infoRowWidth - 16) / 2)
    }

    private var heroCoverHeight: CGFloat {
        heroCoverWidth / Self.bigCoverAspectRatio
    }

    private func infoColumn(_ controller: InfoController, coverHeight: CGFloat) -> some View {
        let item = controller.item
        return VStack(alignment: .leading, spacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                infoLine(label: String(localized: "放送开始"), value: item.airDate.isEmpty ? "未知" : item.airDateText)

                broadcastRow(controller)

                if let progress = updateProgress(controller) {
                    infoLine(label: String(localized: "更新进度"), value: progress)
                }

                if settings.showRating, item.ratingScore > 0 {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("评分")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                        HStack(spacing: 4) {
                            Image(systemName: "star.fill")
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(KazumiPalette.accent(for: colorScheme))
                            Text(String(format: "%.1f", item.ratingScore))
                                .font(.title3.weight(.bold))
                                .foregroundStyle(KazumiPalette.accent(for: colorScheme))
                            if item.votes > 0 {
                                Text(String(localized: "(\(item.votes) 人)"))
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                    }
                }

                if item.rank > 0 {
                    infoLine(label: "Bangumi Ranked:", value: "#\(item.rank)")
                }
            }
            .minimumScaleFactor(0.75)
            .layoutPriority(1)
            .frame(
                minHeight: max(0, coverHeight - collectMenuHeight - Self.collectMenuGap),
                alignment: .topLeading
            )

            collectMenu(controller)
                .frame(minWidth: 96, minHeight: 36, alignment: threeColumn ? .bottomLeading : .leading)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                    collectMenuHeight = height
                }
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .frame(minHeight: coverHeight, alignment: .topLeading)
    }

    private func broadcastRow(_ controller: InfoController) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("放送时间")
                .font(.footnote)
                .foregroundStyle(.secondary)

            HStack(spacing: 8) {
                weekdayMenu(controller)

                Text(verbatim: "00:00")
                    .monospacedDigit()
                    .hidden()
                    .accessibilityHidden(true)
                    .overlay(alignment: .leading) {
                        if let time = controller.airTime {
                            Text(time)
                                .foregroundStyle(KazumiPalette.accent(for: colorScheme))
                        }
                    }
                    .font(.title3.weight(.bold))
                    .lineLimit(1)

                Button {
                    toggleTimeline(controller)
                } label: {
                    Image(systemName: "calendar")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(
                            isInTimeline(controller) ? KazumiPalette.accent(for: colorScheme) : Color.secondary
                        )
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                        .padding(-13.5)
                }
                .buttonStyle(.plain)
                .accessibilityLabel(isInTimeline(controller) ? "从时间表移除" : "添加到时间表")
            }
        }
    }

    private func weekdayMenu(_ controller: InfoController) -> some View {
        let current = currentWeekday(controller)
        let original = defaultWeekday(controller)
        let isModified = current != original
        return Menu {
            ForEach(1...7, id: \.self) { weekday in
                Button {
                    BangumiTimelineStore.shared.setWeekday(weekday, for: controller.item.id)
                } label: {
                    let base = weekdayTitle(weekday)
                    let suffix = (isModified && weekday == original) ? String(localized: "（默认）") : ""
                    Text(weekday == current ? "✓ \(base)\(suffix)" : "\(base)\(suffix)")
                }
            }
        } label: {
            HStack(spacing: 2) {
                Text(weekdayTitle(current))
                    .font(.title3.weight(.bold))
                Image(systemName: "chevron.down")
                    .font(.system(size: 11, weight: .bold))
            }
            .foregroundStyle(KazumiPalette.accent(for: colorScheme))
        }
        .buttonStyle(.plain)
        .accessibilityLabel("选择放送星期")
    }
}


// MARK: - 追番菜单 / 信息行

extension BangumiInfoScreen {
    private func collectMenu(_ controller: InfoController) -> some View {
        let current = currentType(controller)
        return CollectStatusMenu(
            current: current,
            showsCancelItem: current != .none,
            onChange: { collect(controller, $0) }
        ) {
            HStack(spacing: 3) {
                Image(systemName: current.statusSymbol)
                    .font(.system(size: 12, weight: .semibold))
                Text(current.buttonTitle)
                    .font(.footnote.weight(.semibold))
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .bold))
            }
            .foregroundStyle(current == .none ? Color.primary : KazumiPalette.accent(for: colorScheme))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                Capsule(style: .continuous)
                    .fill(Color.primary.opacity(0.08))
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel(String(localized: "追番状态：\(current.buttonTitle)"))
    }

    private func infoLine(label: String, value: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(label)
                .font(.footnote)
                .foregroundStyle(.secondary)
            Text(value)
                .font(.title3.weight(.bold))
                .foregroundStyle(KazumiPalette.accent(for: colorScheme))
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
    }

    private func updateProgress(_ controller: InfoController) -> String? {
        let episodes = controller.episodes
        guard !episodes.isEmpty else { return nil }
        let aired = episodes.airedCount()
        guard aired > 0 else { return nil }
        return String(format: "%02d/%02d", aired, episodes.totalEpisodeCount)
    }
}


// MARK: - 标签条

extension BangumiInfoScreen {
    private func tabStrip(_ controller: InfoController) -> some View {
        ScrollView(.horizontal) {
            HStack(spacing: 6) {
                ForEach(InfoTab.allCases) { tab in
                    let isSelected = selectedTab == tab
                    Button {
                        withAnimation(.easeOut(duration: 0.18)) { selectedTab = tab }
                        Task { await loadTab(tab, controller: controller) }
                    } label: {
                        Text(tab.title)
                            .font(.subheadline.weight(.semibold))
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .foregroundStyle(
                                isSelected ? KazumiPalette.onAccent(for: colorScheme) : Color.primary
                            )
                            .background(
                                Capsule(style: .continuous)
                                    .fill(
                                        isSelected
                                            ? KazumiPalette.accent(for: colorScheme)
                                            : KazumiPalette.cardSurface(for: colorScheme)
                                    )
                            )
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 2)
            .padding(.vertical, 1)
        }
        .scrollIndicators(.hidden)
    }

    @ViewBuilder
    private func tabContent(
        _ controller: InfoController,
        onExpandComment: @escaping (String) -> Void
    ) -> some View {
        switch selectedTab {
        case .overview:
            InfoOverviewPanel(item: controller.item)
        case .comments:
            InfoCommentsPanel(
                comments: controller.comments,
                total: controller.commentsTotal,
                isLoading: controller.isLoadingComments,
                isPosting: controller.isPostingComment,
                onSend: { text in
                    await controller.postComment(text, type: currentType(controller))
                },
                onExpandComment: onExpandComment
            )
        case .characters:
            InfoCharactersPanel(
                characters: controller.characters,
                isLoading: controller.isLoadingCharacters
            )
        case .relations:
            InfoRelationsPanel(
                relations: controller.relations,
                isLoading: controller.isLoadingRelations,
                zoomNamespace: zoomNamespace
            )
        case .staff:
            InfoStaffPanel(
                staff: controller.staff,
                isLoading: controller.isLoadingStaff
            )
        }
    }
}

// MARK: - 开始播放

extension BangumiInfoScreen {
    private func resumePoint(for bangumiID: Int, pluginName: String) -> (episode: Int, road: Int)? {
        library.resumePoint(for: bangumiID, pluginName: pluginName)
    }

    private var startPlayingButton: some View {
        let latestRecord = library.record(for: bangumiID)
        return VStack(alignment: .trailing, spacing: 10) {
            if let latestRecord, latestRecord.episodeNumber > 0 {
                Button {
                    SheetTiming.begin()
                    SheetTiming.markReady()
                    isShowingSources = true
                } label: {
                    HStack(spacing: 5) {
                        Image(systemName: "arrow.triangle.2.circlepath")
                            .font(.system(size: 13, weight: .semibold))
                        Text("换源")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(.primary)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(Capsule(style: .continuous).fill(Color(.secondarySystemBackground)))
                }
                .buttonStyle(KazumiPressButtonStyle())
                .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
                .accessibilityLabel("换源")

                Button {
                    continueWatching(latestRecord)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 15, weight: .semibold))
                        Text(String(localized: "继续观看 · 第 \(latestRecord.episodeNumber) 集"))
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                    }
                    .foregroundStyle(KazumiPalette.onAccent(for: colorScheme))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(Capsule(style: .continuous).fill(KazumiPalette.accent(for: colorScheme)))
                }
                .buttonStyle(KazumiPressButtonStyle())
                .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                .accessibilityLabel(String(localized: "继续观看第 \(latestRecord.episodeNumber) 集"))
            } else {
                Button {
                    SheetTiming.begin()
                    SheetTiming.markReady()
                    isShowingSources = true
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 15, weight: .semibold))
                        Text("开始观看")
                            .font(.subheadline.weight(.semibold))
                    }
                    .foregroundStyle(KazumiPalette.onAccent(for: colorScheme))
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(Capsule(style: .continuous).fill(KazumiPalette.accent(for: colorScheme)))
                }
                .buttonStyle(KazumiPressButtonStyle())
                .shadow(color: .black.opacity(0.18), radius: 10, y: 4)
                .accessibilityLabel("开始观看")
            }
        }
        .onGeometryChange(for: CGFloat.self) { proxy in
            proxy.size.height
        } action: { height in
            startPlayingButtonHeight = height
        }
        .padding(.trailing, 18)
        .padding(.bottom, 22)
    }

    private func continueWatching(_ record: WatchRecord) {
        guard router.pendingExternalLink == nil else { return }
        if let current = controller {
            SourceSheetCoordinator.shared.cacheController(current)
        }
        sourceNavigationRevision = router.externalNavigationRevision
        returnToSourcesAfterPlayer = false
        didPushPlayerFromHere = true
        depthBeforePlayer = navigationDepth

        let cachedSource: PlaybackSource? = {
            guard let url = record.detailURL, !url.isEmpty, !record.sourceRuleName.isEmpty else { return nil }
            return PlaybackSource(
                pluginName: record.sourceRuleName,
                itemName: record.bangumiName.isEmpty ? (controller?.item.displayName ?? "") : record.bangumiName,
                detailURL: url,
                directMediaURL: MediaUtility.isMediaURL(url) ? url : nil
            )
        }()
        router.push(
            .player(
                bangumiID: bangumiID,
                episode: record.episodeNumber,
                source: cachedSource,
                resumeRoad: record.roadIndex,
                resumeFromHistory: true,
                resumeRule: record.sourceRuleName
            )
        )
    }
}

struct KazumiPressButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.96 : 1)
            .brightness(configuration.isPressed ? -0.06 : 0)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
    }
}


// MARK: - 提示

extension BangumiInfoScreen {
    @ViewBuilder
    private var toastView: some View {
        if let message = toastMessage {
            Text(message)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .background(
                    Capsule(style: .continuous)
                        .fill(.regularMaterial)
                        .shadow(color: .black.opacity(0.12), radius: 8, y: 3)
                )
                .padding(.top, 6)
                .transition(.move(edge: .top).combined(with: .opacity))
                .zIndex(100)
                .task(id: message) {
                    try? await Task.sleep(for: .seconds(2.5))
                    guard !Task.isCancelled else { return }
                    toastMessage = nil
                }
        }
    }
}

// MARK: - 加载

extension BangumiInfoScreen {
    private func load() async {
        let environment = self.environment

        if let cached = BangumiSubjectCache.shared.item(for: bangumiID) {
            let created = InfoController(item: cached, plugins: environment.plugins)
            created.applyCachedEpisodes()
            controller = created
            await refresh(created)
            return
        }

        var base = await BangumiAPI.info(id: bangumiID)
        if base == nil {
            base = await BangumiAPI.info(id: bangumiID)
        }
        guard let base else {
            didFailToLoad = true
            return
        }
        let created = InfoController(item: base, plugins: environment.plugins)
        controller = created
        await refresh(created)
    }

    private func refresh(_ controller: InfoController) async {
        async let detail: Void = controller.loadDetailIfNeeded()
        async let episodes: Void = controller.loadEpisodes()
        _ = await (detail, episodes)
        await controller.loadAirTime()
    }

    private func loadTab(_ tab: InfoTab, controller: InfoController) async {
        switch tab {
        case .overview:
            break
        case .comments:
            await controller.loadComments()
        case .characters:
            await controller.loadCharacters()
        case .relations:
            await controller.loadRelations()
        case .staff:
            await controller.loadStaff()
        }
    }
}

// MARK: - 追番 / 时间表

extension BangumiInfoScreen {
    private func currentType(_ controller: InfoController) -> CollectType {
        library.entry(for: controller.item.id)?.collectType ?? .none
    }

    private func collect(_ controller: InfoController, _ type: CollectType) {
        let previousType = currentType(controller)
        guard type != previousType else { return }
        let syncEnabled = settings.bangumiSyncEnable
        let showToast = settings.bangumiImmediateSyncToastEnable
        applyCollect(controller, type)
        if type == .none {
            if syncEnabled {
                toastMessage = String(localized: "Bangumi 不支持在 App 内取消追番，请到网站删除")
            }
            return
        }
        guard syncEnabled else { return }
        Task {
            let result = await environment.bangumiSync.pushCollectible(
                bangumiID: controller.item.id,
                type: type,
                revertingTo: previousType
            )
            switch result {
            case let .failed(reason, revertTo):
                applyCollect(controller, revertTo ?? previousType)
                toastMessage = String(localized: "同步到 Bangumi 失败（\(reason)），已取消本次状态修改")
            case let .uncertain(hint):
                toastMessage = hint
            case .synced:
                if showToast { toastMessage = String(localized: "已同步到 Bangumi") }
            case .superseded:
                break
            }
        }
    }

    private func applyCollect(_ controller: InfoController, _ type: CollectType) {
        let item = controller.item
        if type == .none {
            library.remove(bangumiID: item.id)
            BangumiTimelineStore.shared.dropIfNotWatching(item.id, collectType: CollectType.none)
            return
        }
        library.upsert(
            LibraryEntry(
                id: item.id,
                type: type.rawValue,
                name: item.name,
                nameCn: item.nameCn,
                summary: item.summary,
                airDate: item.airDate,
                imageURL: item.largeImage,
                rating: item.ratingScore,
                rank: item.rank,
                tags: item.tags.map(\.name),
                totalEpisodes: controller.episodes.totalEpisodeCount > 0
                    ? controller.episodes.totalEpisodeCount
                    : max(0, item.eps),
                currentEpisode: library.entry(for: item.id)?.currentEpisode ?? 0,
                addedAt: library.entry(for: item.id)?.addedAt ?? Date(),
                updatedAt: Date()
            )
        )
        BangumiTimelineStore.shared.dropIfNotWatching(item.id, collectType: type)
    }

    private func defaultWeekday(_ controller: InfoController) -> Int {
        if let column = TimelineWeekdayCache.weekday(of: controller.item.id) {
            return max(1, min(7, column))
        }
        return max(
            1,
            min(
                7,
                TimelineColumn.weekday(
                    bangumiWeekday: controller.item.airWeekday,
                    airTimeOf: controller.item.id
                )
            )
        )
    }

    private func currentWeekday(_ controller: InfoController) -> Int {
        let store = BangumiTimelineStore.shared
        if let entry = store.entry(for: controller.item.id), entry.weekdayCustom {
            return max(1, min(7, entry.weekday))
        }
        return defaultWeekday(controller)
    }

    private func isInTimeline(_ controller: InfoController) -> Bool {
        BangumiTimelineStore.shared.entry(for: controller.item.id)?.showInTimeline ?? false
    }

    private func toggleTimeline(_ controller: InfoController) {
        let next = !isInTimeline(controller)
        guard next else {
            BangumiTimelineStore.shared.setShowInTimeline(
                false,
                for: controller.item.id,
                weekday: currentWeekday(controller)
            )
            toastMessage = String(localized: "已从时间表移除")
            return
        }
        if currentType(controller) != .watching {
            pendingTimelineItem = controller.item
            return
        }
        enableTimeline(controller)
    }

    private func enableTimeline(_ controller: InfoController) {
        BangumiTimelineStore.shared.setShowInTimeline(
            true,
            for: controller.item.id,
            weekday: currentWeekday(controller)
        )
        toastMessage = String(localized: "已添加到时间表")
    }

    private func markWatchingAndEnableTimeline(_ item: BangumiItem) {
        let listedTotal = controller?.item.id == item.id ? (controller?.episodes.totalEpisodeCount ?? 0) : 0
        let totalEpisodes = listedTotal > 0 ? listedTotal : item.eps
        let syncEnabled = settings.bangumiSyncEnable
        guard syncEnabled else {
            applyWatchingAndEnableTimeline(item, totalEpisodes: max(0, totalEpisodes))
            return
        }
        Task {
            let result = await environment.bangumiSync.pushCollectible(
                bangumiID: item.id,
                type: .watching
            )
            switch result {
            case let .failed(reason, _):
                toastMessage = String(localized: "同步到 Bangumi 失败（\(reason)），已取消本次状态修改")
            case let .uncertain(hint):
                applyWatchingAndEnableTimeline(item, totalEpisodes: max(0, totalEpisodes))
                toastMessage = hint
            case .synced:
                applyWatchingAndEnableTimeline(item, totalEpisodes: max(0, totalEpisodes))
            case .superseded:
                break
            }
        }
    }

    private func applyWatchingAndEnableTimeline(_ item: BangumiItem, totalEpisodes: Int) {
        library.upsert(
            LibraryEntry(
                id: item.id,
                type: CollectType.watching.rawValue,
                name: item.name,
                nameCn: item.nameCn,
                summary: item.summary,
                airDate: item.airDate,
                imageURL: item.largeImage,
                rating: item.ratingScore,
                rank: item.rank,
                tags: item.tags.map(\.name),
                totalEpisodes: totalEpisodes,
                currentEpisode: library.entry(for: item.id)?.currentEpisode ?? 0,
                addedAt: library.entry(for: item.id)?.addedAt ?? Date(),
                updatedAt: Date()
            )
        )
        BangumiTimelineStore.shared.setShowInTimeline(
            true,
            for: item.id,
            weekday: TimelineWeekdayCache.weekday(of: item.id)
                ?? TimelineColumn.weekday(bangumiWeekday: item.airWeekday, airTimeOf: item.id)
        )
        toastMessage = String(localized: "已标记为在看，并添加到时间表")
    }

    private func weekdayTitle(_ weekday: Int) -> String {
        let titles = [String(localized: "周一"), String(localized: "周二"), String(localized: "周三"), String(localized: "周四"), String(localized: "周五"), String(localized: "周六"), String(localized: "周日")]
        return titles[max(1, min(7, weekday)) - 1]
    }
}

// MARK: - 更多菜单

extension BangumiInfoScreen {
    private func copyTitle(_ controller: InfoController) {
        UIPasteboard.general.string = controller.item.displayName
        toastMessage = String(localized: "标题已复制")
    }

    private func saveCover(_ controller: InfoController) {
        let urlString = controller.item.largeImage
        guard !urlString.isEmpty, let url = Self.imageURL(from: urlString) else {
            toastMessage = String(localized: "暂无封面")
            return
        }
        Task { @MainActor in
            do {
                let remote = BangumiImageRewriter.rewritten(url)
                let (data, _) = try await KazumiNetworkPolicy.requestSession.session.data(from: remote)
                if let failure = await PlayerScreenshot.save(png: data) {
                    toastMessage = failure
                } else {
                    toastMessage = String(localized: "已保存到相册")
                }
            } catch {
                toastMessage = String(localized: "封面保存失败，请重试")
            }
        }
    }

    private func openExternally(_ controller: InfoController) {
        guard let url = URL(string: "https://bangumi.tv/subject/\(controller.item.id)") else { return }
        UIApplication.shared.open(url)
    }

    private static func imageURL(from raw: String) -> URL? {
        let normalized = KazumiImageLoader.normalizedURLString(raw)
        return normalized.isEmpty ? nil : URL(string: normalized)
    }
}

#if targetEnvironment(macCatalyst)
private struct VerticalBarProbe: ViewModifier {
    let onChange: (Bool) -> Void

    func body(content: Content) -> some View {
        content.onAppear { onChange(false) }
    }
}
#else
private struct VerticalBarProbe: ViewModifier {
    let onChange: (Bool) -> Void

    @ViewBuilder func body(content: Content) -> some View {
        if #available(iOS 27.1, *) {
            content.modifier(VerticalBarProbeInner(onChange: onChange))
        } else {
            content
        }
    }
}

@available(iOS 27.1, *)
private struct VerticalBarProbeInner: ViewModifier {
    let onChange: (Bool) -> Void
    @Environment(\.toolbarVerticalEdge) private var edge

    func body(content: Content) -> some View {
        content.onChange(of: edge, initial: true) { _, newValue in
            onChange(newValue != nil)
        }
    }
}
#endif
