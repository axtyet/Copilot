import CoolapkKit
import SwiftUI
import UIKit

public struct SwipeDeckView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.zoomNamespace) private var zoomNamespace
    @Environment(\.oledPureBlack) private var oledPureBlack
    @Environment(\.colorScheme) private var colorScheme
    @State private var viewModel = SwipeDeckViewModel()
    @State private var dragProgress: CGFloat = 0
    @State private var isHorizontalDragging = false
    @State private var canDragCardFromStart = false
    @State private var lastDragEndedAt: Date = .distantPast
    @State private var shareFileURL: URL?

    public init() {}

    private func clampedPhase(maxIndex: Int) -> CGFloat {
        let base = CGFloat(min(max(0, viewModel.currentIndex), maxIndex))
        let raw = base + dragProgress
        if raw < 0 {
            return max(-0.26, raw * 0.35)
        }
        let maxF = CGFloat(maxIndex)
        if raw > maxF {
            return min(maxF + 0.26, maxF + (raw - maxF) * 0.35)
        }
        return raw
    }

    public var body: some View {
        ZStack {
            LinearGradient(
                colors: oledPureBlack && colorScheme == .dark
                ? [Color.black, Color.black]
                : [
                    Color(.systemGroupedBackground),
                    appState.settings.accentColor.opacity(0.06),
                    Color(.systemGroupedBackground)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()

            if viewModel.isLoading && viewModel.cards.isEmpty {
                VStack(spacing: 14) {
                    ProgressView()
                    Text("正在聚合全站图文动态…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else if let error = viewModel.errorMessage, viewModel.cards.isEmpty {
                ContentUnavailableView {
                    Label("暂无图集动态", systemImage: "rectangle.stack.badge.exclamationmark")
                } description: {
                    Text(error)
                } actions: {
                    Button("重新抽取") {
                        Task { await reloadDeck(force: true) }
                    }
                    .buttonStyle(.borderedProminent)
                }
            } else if viewModel.cards.isEmpty {
                ContentUnavailableView("正在准备推荐卡片", systemImage: "rectangle.stack")
            } else {
                GeometryReader { geo in
                    let cardWidth = min(max(geo.size.width - 42, 272), 404)
                    let cardHeight = min(max(geo.size.height - 28, 430), max(450, geo.size.height * 0.90))
                    let mediaHeight = min(floor(cardHeight * 0.75), max(240, cardHeight - 136))
                    let maxIdx = max(0, viewModel.cards.count - 1)
                    let currentCard = viewModel.cards[safe: viewModel.currentIndex]
                    let stagePhase = clampedPhase(maxIndex: maxIdx)
                    let centerSlot = min(maxIdx, max(0, Int(round(stagePhase))))
                    let lowSlot = max(0, centerSlot - 2)
                    let highSlot = min(maxIdx, centerSlot + 2)
                    let visibleSlots = lowSlot <= highSlot ? Array(lowSlot...highSlot) : []
                    let visibleItems: [(index: Int, card: SwipeFeedCard)] = visibleSlots.compactMap { idx in
                        guard viewModel.cards.indices.contains(idx) else { return nil }
                        return (idx, viewModel.cards[idx])
                    }
                    let mediaHitZone = CGRect(x: 12, y: 10, width: max(120, cardWidth - 24), height: max(120, mediaHeight - 10))
                    let stride = max(210, cardWidth * 0.78)

                    ZStack {
                        ForEach(visibleItems, id: \.card.id) { entry in
                            let index = entry.index
                            let card = entry.card
                            let isFront = !isHorizontalDragging && abs(CGFloat(index) - stagePhase) < 0.20

                            SwipeFeedCardItemView(
                                card: card,
                                isFrontCard: isFront,
                                cardWidth: cardWidth,
                                cardHeight: cardHeight,
                                mediaHeight: mediaHeight,
                                onOpenFeed: {
                                    guard !isHorizontalDragging,
                                          Date().timeIntervalSince(lastDragEndedAt) > 0.20 else { return }
                                    openFeedDetail(card.feed, transitionID: "swipe-card-\(card.id)")
                                },
                                onOpenComments: {
                                    guard !isHorizontalDragging,
                                          Date().timeIntervalSince(lastDragEndedAt) > 0.20 else { return }
                                    openFeedDetail(card.feed, transitionID: "swipe-card-\(card.id)", scrollToComments: true)
                                },
                                onOpenAuthor: {
                                    guard !isHorizontalDragging,
                                          Date().timeIntervalSince(lastDragEndedAt) > 0.20,
                                          !card.feed.uid.isEmpty else { return }
                                    appState.push(.user(
                                        uid: card.feed.uid,
                                        initialUsername: card.feed.username,
                                        initialAvatar: card.feed.avatar,
                                        transitionID: "swipe-avatar-\(card.feed.id)-\(card.id)"
                                    ))
                                },
                                onOpenTopic: { firstTag in
                                    guard !isHorizontalDragging,
                                          Date().timeIntervalSince(lastDragEndedAt) > 0.20 else { return }
                                    if !firstTag.url.isEmpty {
                                        appState.openRawLink(firstTag.url)
                                    } else {
                                        appState.push(.topic(tag: firstTag.title))
                                    }
                                },
                                onToggleLike: {
                                    Task { await viewModel.toggleLike(for: card.id, appState: appState) }
                                },
                                onShareFile: { url in
                                    shareFileURL = url
                                }
                            )
                            .allowsHitTesting(abs(CGFloat(index) - stagePhase) < 0.25)
                            .modifier(SwipeCoverFlowMotionModifier(
                                phase: stagePhase,
                                slot: index,
                                cardWidth: cardWidth
                            ))
                        }
                        .frame(width: cardWidth, height: cardHeight)
                        .offset(y: -4)
                        .coordinateSpace(name: "SwipeCardStageSpace")
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .simultaneousGesture(
                        DragGesture(minimumDistance: 12, coordinateSpace: .named("SwipeCardStageSpace"))
                            .onChanged { value in
                                guard !viewModel.cards.isEmpty else { return }
                                if !isHorizontalDragging && !canDragCardFromStart {
                                    if let card = currentCard,
                                       card.feed.mediaItems.count > 1,
                                       mediaHitZone.contains(value.startLocation) {
                                        canDragCardFromStart = false
                                        return
                                    }
                                    let dx = value.translation.width
                                    let dy = value.translation.height
                                    if abs(dx) > max(12, abs(dy) * 1.15) {
                                        canDragCardFromStart = true
                                        isHorizontalDragging = true
                                    }
                                }

                                guard canDragCardFromStart else { return }
                                dragProgress = -value.translation.width / stride
                            }
                            .onEnded { value in
                                let wasDragging = canDragCardFromStart
                                canDragCardFromStart = false
                                guard wasDragging else {
                                    isHorizontalDragging = false
                                    return
                                }

                                let dx = value.translation.width
                                let predictedDx = value.predictedEndTranslation.width
                                let base = viewModel.currentIndex
                                var target = base
                                if dx < -48 || predictedDx < -120 {
                                    target = min(maxIdx, base + 1)
                                } else if dx > 48 || predictedDx > 120 {
                                    target = max(0, base - 1)
                                }

                                lastDragEndedAt = Date()
                                withAnimation(.interpolatingSpring(stiffness: 240, damping: 28)) {
                                    viewModel.currentIndex = target
                                    dragProgress = 0
                                    isHorizontalDragging = false
                                }
                                Task {
                                    try? await Task.sleep(for: .milliseconds(260))
                                    guard !Task.isCancelled else { return }
                                    preheatUpcomingCards(from: target)
                                    await viewModel.loadMoreIfNeeded(appState: appState)
                                }
                            }
                    )
                }
            }
        }
        .navigationTitle("刷动态")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarColorScheme(colorScheme, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Menu {
                    Picker("聚合范围", selection: $viewModel.sourceMode) {
                        ForEach(SwipeDeckSourceMode.allCases) { mode in
                            Text(mode.rawValue).tag(mode)
                        }
                    }
                } label: {
                    Label("筛选聚合范围", systemImage: "line.3.horizontal.decrease")
                        .foregroundStyle(viewModel.sourceMode != .all ? Color.accentColor : Color.primary)
                }
                .accessibilityLabel("筛选聚合范围：\(viewModel.sourceMode.rawValue)")
            }

            ToolbarItemGroup(placement: .topBarTrailing) {
                if viewModel.currentIndex > 0 {
                    Button {
                        stepDeck(by: -1)
                    } label: {
                        Image(systemName: "arrow.uturn.backward")
                    }
                    .accessibilityLabel("上一条")
                }

                Button {
                    Task { await reloadDeck(force: true) }
                } label: {
                    if viewModel.isLoading || viewModel.isLoadingMore {
                        ProgressView()
                    } else {
                        Image(systemName: "shuffle")
                    }
                }
                .accessibilityLabel("换一批")
            }
        }
        .sheet(item: Binding(
            get: { shareFileURL.map { SwipeShareFileItem(url: $0) } },
            set: { if $0 == nil { shareFileURL = nil } }
        )) { item in
            SwipeShareActivityView(items: [item.url])
        }
        .task(id: "\(appState.isSessionBootstrapped)|\(appState.settings.onboardingCompleted)|\(appState.sessionVersion)|\(viewModel.sourceMode.rawValue)") {
            guard appState.isSessionBootstrapped, appState.settings.onboardingCompleted else { return }
            await viewModel.reload(appState: appState, force: viewModel.cards.isEmpty)
            preheatUpcomingCards(from: viewModel.currentIndex)
        }
        .onChange(of: viewModel.sourceMode) { _, _ in
            guard appState.isSessionBootstrapped, appState.settings.onboardingCompleted else { return }
            Task { await reloadDeck(force: true) }
        }
        .onChange(of: appState.swipeDoubleTapTrigger) { _, _ in
            Task { await reloadDeck(force: true) }
        }
    }

    private func reloadDeck(force: Bool) async {
        dragProgress = 0
        isHorizontalDragging = false
        canDragCardFromStart = false
        await viewModel.reload(appState: appState, force: force)
    }

    private func stepDeck(by delta: Int) {
        let maxIdx = max(0, viewModel.cards.count - 1)
        let target = max(0, min(maxIdx, viewModel.currentIndex + delta))
        withAnimation(.interpolatingSpring(stiffness: 240, damping: 28)) {
            viewModel.currentIndex = target
            dragProgress = 0
        }
        preheatUpcomingCards(from: target)
        Task { await viewModel.loadMoreIfNeeded(appState: appState) }
    }

    private func preheatUpcomingCards(from index: Int) {
        let start = index + 1
        let end = min(viewModel.cards.count, index + 5)
        guard start < end else { return }
        var avatars: [String] = []
        var covers: [String] = []
        for card in viewModel.cards[start..<end] {
            if !card.feed.avatar.isEmpty {
                avatars.append(card.feed.avatar)
            }
            if let first = card.feed.mediaItems.first {
                let target = first.thumbnailUrl.isEmpty ? first.sourceUrl : first.thumbnailUrl
                if !target.isEmpty { covers.append(target) }
            }
        }
        Task(priority: .background) {
            if !avatars.isEmpty {
                await ImagePipeline.shared.preheat(urls: avatars, maxPixelSize: 240)
            }
            if !covers.isEmpty {
                await ImagePipeline.shared.preheat(urls: covers, maxPixelSize: 960)
            }
        }
    }

    private func openFeedDetail(_ feed: FeedItem, transitionID: String, scrollToComments: Bool = false) {
        let targetID = feed.effectiveFeedID
        guard !feed.isDeleted, !targetID.isEmpty else {
            appState.showToast("该动态已被删除或不存在")
            return
        }
        appState.push(.feed(
            id: targetID,
            initial: targetID == feed.id ? feed : nil,
            transitionID: transitionID,
            scrollToComments: scrollToComments
        ))
    }
}

private struct SwipeCoverFlowMotionModifier: ViewModifier, @MainActor Animatable {
    var phase: CGFloat
    let slot: Int
    let cardWidth: CGFloat

    var animatableData: CGFloat {
        get { phase }
        set { phase = newValue }
    }

    func body(content: Content) -> some View {
        let t = CGFloat(slot) - phase
        let absT = abs(t)
        let sign: CGFloat = t >= 0 ? 1 : -1

        let edgeClearance = max(225, cardWidth * 0.68)
        let stackStep = max(120, cardWidth * 0.36)
        let transitionSpread = CGFloat(sin(min(1.0, Double(absT)) * .pi)) * cardWidth * 0.16
        let baseX: CGFloat = absT <= 1.0
            ? (t * edgeClearance)
            : (sign * (edgeClearance + (absT - 1.0) * stackStep))
        let x = baseX + sign * transitionSpread
        let y = absT * 5.0
        let scale = max(0.76, 1.0 - min(1.5, absT) * 0.15)
        let angle = max(-62.0, min(62.0, Double(-t) * 54.0))
        let opacity = max(0.0, 1.0 - max(0.0, Double(absT) - 1.25) * 0.85)
        let zIdx = 100.0 - Double(absT) * 20.0

        content
            .scaleEffect(scale)
            .rotation3DEffect(.degrees(angle), axis: (x: 0, y: 1, z: 0), perspective: 0.48)
            .offset(x: x, y: y)
            .opacity(opacity)
            .zIndex(zIdx)
    }
}

private struct SwipeFeedCardItemView: View {
    let card: SwipeFeedCard
    let isFrontCard: Bool
    let cardWidth: CGFloat
    let cardHeight: CGFloat
    let mediaHeight: CGFloat
    let onOpenFeed: () -> Void
    let onOpenComments: () -> Void
    let onOpenAuthor: () -> Void
    let onOpenTopic: (FeedRelationEntity) -> Void
    let onToggleLike: () -> Void
    let onShareFile: (URL) -> Void

    @Environment(AppState.self) private var appState
    @Environment(\.zoomNamespace) private var zoomNamespace
    @Environment(\.oledPureBlack) private var oledPureBlack
    @Environment(\.colorScheme) private var colorScheme
    @State private var photoDeckPhase: CGFloat = 0
    @State private var transitionSeed = UUID().uuidString
    @State private var singleDetectedRatio: CGFloat?

    var body: some View {
        let feed = card.feed
        let items = feed.mediaItems

        VStack(spacing: 0) {
            // Top ~67%: Image / Orbital stacked images container
            ZStack(alignment: .center) {
                if items.count > 1 {
                    PhotoStackCardView(
                        items: items,
                        deckPhase: $photoDeckPhase,
                        transitionSeed: transitionSeed,
                        enableZoomSource: true,
                        disableHDR: appState.settings.disableHDR,
                        cardHeight: max(210, mediaHeight - 24),
                        maxAdaptiveHeight: max(210, mediaHeight - 24),
                        cornerRadius: 20,
                        adaptiveContentMode: false,
                        adaptivePerItemAspect: true,
                        initialWidth: max(180, cardWidth - 24),
                        showFloatingControls: isFrontCard,
                        onTapCard: { idx in
                            appState.openMedia(items, at: idx, sourcePrefix: "media-\(transitionSeed)")
                        },
                        onShareFile: onShareFile,
                        contextMenuBuilder: { item, idx in
                            MediaActionsContextMenu(
                                item: item,
                                onViewFull: {
                                    appState.openMedia(items, at: idx, sourcePrefix: "media-\(transitionSeed)")
                                },
                                onShareFile: onShareFile
                            )
                        }
                    )
                    .padding(.horizontal, 12)
                    .padding(.top, 10)
                } else if let first = items.first {
                    singlePortraitMedia(item: first)
                        .padding(.horizontal, 12)
                        .padding(.top, 10)
                }

            }
            .frame(height: mediaHeight)

            // Bottom area: Concise feed metadata + drag-friendly area
            VStack(alignment: .leading, spacing: 6) {
                HStack(alignment: .top, spacing: 8) {
                    Button(action: onOpenAuthor) {
                        AvatarView(url: feed.avatar, size: 30)
                            .applyZoomSource(
                                id: "swipe-avatar-\(feed.id)-\(card.id)",
                                in: zoomNamespace,
                                cornerRadius: 15
                            )
                    }
                    .buttonStyle(.plain)

                    VStack(alignment: .leading, spacing: 1) {
                        Text(feed.username.isEmpty ? "匿名酷友" : feed.username)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text([Formatting.relativeTime(feed.dateline, fallback: feed.datelineText), feed.deviceTitle]
                            .filter { !$0.isEmpty }
                            .joined(separator: " · "))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .onTapGesture(perform: onOpenFeed)

                    if let firstTag = feed.relationEntities.first {
                        Button {
                            onOpenTopic(firstTag)
                        } label: {
                            Text(TopicItem.cleanTitle(firstTag.title))
                                .font(.caption2.weight(.medium))
                                .padding(.horizontal, 8)
                                .padding(.vertical, 4)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                                .foregroundStyle(Color.accentColor)
                                .lineLimit(1)
                        }
                        .buttonStyle(.plain)
                    }
                }

                VStack(alignment: .leading, spacing: 3) {
                    if !feed.messageTitle.isEmpty {
                        EmojiBundleStore.richEmojiText(
                            feed.messageTitle,
                            emojiPointSize: 17,
                            showEmoji: appState.settings.showEmoji,
                            enableLinks: false
                        )
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    }
                    if !card.plainSummary.isEmpty {
                        EmojiBundleStore.richEmojiText(
                            feed.message.isEmpty ? card.plainSummary : feed.message,
                            emojiPointSize: 15,
                            showEmoji: appState.settings.showEmoji,
                            enableLinks: false
                        )
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(feed.messageTitle.isEmpty ? 2 : 1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(perform: onOpenFeed)

                Spacer(minLength: 0)

                HStack(spacing: 8) {
                    Button(action: onToggleLike) {
                        HStack(spacing: 4) {
                            Image(systemName: feed.isLiked ? "hand.thumbsup.fill" : "hand.thumbsup")
                            Text(feed.likeNum > 0 ? Formatting.count(feed.likeNum) : "赞")
                                .monospacedDigit()
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(feed.isLiked ? Color.accentColor : Color.primary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(
                            feed.isLiked ? Color.accentColor.opacity(0.14) : Color(.tertiarySystemFill),
                            in: Capsule()
                        )
                    }
                    .buttonStyle(.plain)

                    Button(action: onOpenComments) {
                        HStack(spacing: 4) {
                            Image(systemName: "bubble.right")
                            Text(feed.replyNum > 0 ? Formatting.count(feed.replyNum) : "评论")
                                .monospacedDigit()
                        }
                        .font(.caption.weight(.medium))
                        .foregroundStyle(.primary)
                        .padding(.horizontal, 11)
                        .padding(.vertical, 6)
                        .background(Color(.tertiarySystemFill), in: Capsule())
                    }
                    .buttonStyle(.plain)

                    let isBookmarked = appState.historyAndFav.isFavoritedAnywhere(feed)
                    Button {
                        appState.favoritePickerFeed = feed
                    } label: {
                        Image(systemName: isBookmarked ? "star.fill" : "star")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(isBookmarked ? Color.orange : Color.primary)
                            .frame(width: 30, height: 28)
                            .background(
                                isBookmarked ? Color.orange.opacity(0.14) : Color(.tertiarySystemFill),
                                in: Circle()
                            )
                    }
                    .buttonStyle(.plain)

                    Spacer(minLength: 0)
                }
            }
            .padding(.horizontal, 14)
            .padding(.top, 6)
            .padding(.bottom, 12)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(width: cardWidth, height: cardHeight)
        .c001CardStyle(cornerRadius: 28)
        .background {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
                .shadow(color: .black.opacity(0.06), radius: 8, x: 0, y: 3)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 28, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.75)
        }
        .applyZoomSource(id: "swipe-card-\(card.id)", in: zoomNamespace, cornerRadius: 28)
    }

    @ViewBuilder
    private func singlePortraitMedia(item: FeedMedia) -> some View {
        let cachedImg = ImagePipeline.cachedAnyImageSync(urlString: item.sourceUrl)
            ?? ImagePipeline.cachedAnyImageSync(urlString: item.thumbnailUrl)
        let cachedRatio: CGFloat? = {
            if let size = cachedImg?.image.size, size.height > 0 {
                return size.width / size.height
            }
            return nil
        }()
        let rawRatio = singleDetectedRatio
            ?? cachedRatio
            ?? MediaGridView.inferredAspectRatio(from: item.sourceUrl)
            ?? MediaGridView.inferredAspectRatio(from: item.thumbnailUrl)
            ?? 1.25
        let clampedRatio = max(0.45, min(rawRatio, 2.4))
        let maxW = max(180, cardWidth - 24)
        let maxH = max(200, mediaHeight - 16)
        let naturalH = maxW / clampedRatio
        let targetH = min(maxH, max(120, naturalH))
        let targetW = min(maxW, max(140, targetH * clampedRatio))
        let isLong = rawRatio < 0.44
        let showLive = item.isLivePhoto
            || ImagePipeline.cachedLiveFlagSync(urlString: item.sourceUrl)
            || ImagePipeline.cachedLiveFlagSync(urlString: item.thumbnailUrl)
        let showHDR = item.isHdr
            || ImagePipeline.cachedHDRFlagSync(urlString: item.sourceUrl)
            || ImagePipeline.cachedHDRFlagSync(urlString: item.thumbnailUrl)
        let displayURL = item.resolvedThumbnailURL(alwaysLoadOriginal: appState.settings.alwaysLoadOriginalImages)

        ZStack(alignment: .topTrailing) {
            RemoteImageView(url: displayURL, maxPixelSize: 960, contentMode: .fill) { size in
                guard size.width > 0, size.height > 0 else { return }
                let ratio = size.width / size.height
                if let existing = singleDetectedRatio, abs(existing - ratio) < 0.01 { return }
                var tx = Transaction(animation: nil)
                tx.disablesAnimations = true
                withTransaction(tx) {
                    singleDetectedRatio = ratio
                }
            }
            .frame(width: targetW, height: targetH)
            .clipped()
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.06), lineWidth: 0.5)
            }
            .applyZoomSource(id: "swipe-single-\(transitionSeed)-0", in: zoomNamespace, cornerRadius: 20)
            .overlay {
                NativeMediaContextMenuOverlay(
                    item: item,
                    disableHDR: appState.settings.disableHDR,
                    cornerRadius: 20,
                    onTap: {
                        appState.openMedia([item], at: 0, sourcePrefix: "swipe-single-\(transitionSeed)")
                    },
                    onShareFile: onShareFile
                )
            }

            if showLive || showHDR || item.isGif || isLong {
                HStack(spacing: 4) {
                    if showLive {
                        HStack(spacing: 2) {
                            Image(systemName: "livephoto")
                            Text("Live")
                        }
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 3)
                        .glassEffect(.regular, in: .capsule)
                    }
                    if showHDR {
                        Text("HDR")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .glassEffect(.regular, in: .capsule)
                    }
                    if item.isGif {
                        Text("GIF")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .glassEffect(.regular, in: .capsule)
                    }
                    if isLong {
                        Text("长图")
                            .font(.caption2.weight(.semibold))
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .glassEffect(.regular, in: .capsule)
                    }
                }
                .padding(10)
                .allowsHitTesting(false)
                .opacity(isFrontCard ? 1 : 0)
                .animation(.easeInOut(duration: 0.32), value: isFrontCard)
            }
        }
    }
}

private struct SwipeShareFileItem: Identifiable {
    let id = UUID()
    let url: URL
}

private struct SwipeShareActivityView: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ uiViewController: UIActivityViewController, context: Context) {}
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
