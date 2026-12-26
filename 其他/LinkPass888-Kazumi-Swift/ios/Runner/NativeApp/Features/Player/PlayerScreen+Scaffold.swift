import AVFoundation
import AVKit
import MediaPlayer
import SwiftUI
import UIKit

extension PlayerScreen {
    var usesInlineFullscreen: Bool { horizontalSizeClass == .regular }

    var keyboardInputActive: Bool {
        danmakuFieldFocused || menu.activeSheet != nil || controls.isEditingSkipSeconds
    }

    static func wideSidebarWidth(for totalWidth: CGFloat) -> CGFloat {
        min(max((totalWidth * 0.39).rounded(), 336), 420)
    }

    static let minWideInfoHeight: CGFloat = 148
    static let briefControlsDuration: TimeInterval = 1.2

    var isWideSplitLayout: Bool {
        !isFullscreen && containerSize.width > containerSize.height && containerSize.width > 0
    }

    var videoIgnoredSafeAreaEdges: Edge.Set {
        isFullscreen ? .all : []
    }

    func adaptivePlayerLayout(_ controller: PlayerController) -> some View {
        PlayerStageLayout(
            isFullscreen: isFullscreen,
            isWideSplit: isWideSplitLayout,
            videoAspectRatio: max(playback.aspectRatioMode.frameAspectRatio, 0.1),
            minimumBoundsHeight: keyboardInputActive ? containerSize.height : 0
        ) {
            playerArea(controller)
                .layoutValue(key: PlayerStageRoleKey.self, value: .player)
            if !isFullscreen, isWideSplitLayout {
                PlayerWideInfoCard(
                    title: nowPlayingMeta(controller).title,
                    bangumiID: bangumiID,
                    bangumiInfo: bangumiInfo,
                    currentEpisode: controller.currentEpisode,
                    totalEpisodes: controller.episodes.count
                )
                    .layoutValue(key: PlayerStageRoleKey.self, value: .wideInfo)
            }
            if !isFullscreen {
                PlayerEpisodeArea(
                    controller: controller,
                    episodes: episodes,
                    commentsModel: commentsModel,
                    title: nowPlayingMeta(controller).title,
                    isWideSplitLayout: isWideSplitLayout,
                    isFullscreen: isFullscreen,
                    containerTopInset: containerInsets.top,
                    currentCollectType: currentCollectType,
                    collectSymbolName: collectSymbolName,
                    onCommentsTabSelected: {
                        commentsModel.ensureDefaultEpisode(currentEpisode: controller.currentEpisode, episodeCount: controller.episodes.count)
                        commentsModel.loadIfNeeded(bangumiID: bangumiID, currentEpisode: controller.currentEpisode, episodeCount: controller.episodes.count)
                    },
                    onApplyCommentsSort: { commentsModel.applySort() },
                    onSelectCommentEpisode: { episode in commentsModel.switchEpisode(episode, bangumiID: bangumiID, currentEpisode: controller.currentEpisode, episodeCount: controller.episodes.count) },
                    onReloadComments: { Task { await commentsModel.reload(bangumiID: bangumiID, currentEpisode: controller.currentEpisode, episodeCount: controller.episodes.count) } },
                    onSwitchEpisode: { episode in switchEpisode(to: episode, controller: controller) },
                    onPersistProgress: { persistProgress(controller) },
                    onPrepareForNewEpisode: { surface.prepareForNewEpisode() },
                    onDownloadsQueued: { count in
                        surface.hudToastMessage = String(localized: "已加入下载队列（\(count) 集）")
                    },
                    onReturnToSources: {
                        SourceSheetCoordinator.shared.markFailedReturnToSources(bangumiID: bangumiID)
                        dismiss()
                    },
                    onApplyCollectType: applyCollectType,
                    onPresentSourceSwitcher: { fallbackTitle in
                        presentSourceSwitcherSheet(controller, fallbackTitle: fallbackTitle)
                    }
                )
                    .layoutValue(key: PlayerStageRoleKey.self, value: .episodes)
            }
        }
    }

    func recordSafeAreaGeometry(size: CGSize, insets: EdgeInsets) {
        guard !keyboardInputActive else { return }
        let windowInsets = hostWindowSafeInsets
        let merged = EdgeInsets(
            top: max(insets.top, windowInsets.top),
            leading: max(insets.leading, windowInsets.leading),
            bottom: max(insets.bottom, windowInsets.bottom),
            trailing: max(insets.trailing, windowInsets.trailing)
        )
        containerSize = size
        containerInsets = merged
        guard !isFullscreen, size.width > 0, size.height > 0 else { return }
        if size.width > size.height {
            landscapeSafeInsetsSnapshot = merged
        } else {
            portraitSafeInsetsSnapshot = merged
        }
    }

    var hostWindowSafeInsets: EdgeInsets {
        guard let insets = hostWindow?.safeAreaInsets else { return EdgeInsets() }
        return EdgeInsets(
            top: insets.top,
            leading: insets.left,
            bottom: insets.bottom,
            trailing: insets.right
        )
    }

    var playbackScaffold: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            Group {
                if let controller {
                    adaptivePlayerLayout(controller)
                        .ignoresSafeArea(.container, edges: ignoresWindowEdges ? .all : [])
                } else {
                    ProgressView()
                        .tint(.white)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                if episodes.showsEpisodesPanel, let controller {
                    Color.black.opacity(0.28)
                        .ignoresSafeArea()
                        .transition(.opacity)
                        .onTapGesture { closeEpisodesPanel() }

                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        PlayerEpisodesDrawer(
                            controller: controller,
                            episodes: episodes,
                            surfaceWidth: surfaceWidth,
                            isFullscreen: isFullscreen,
                            fullscreenBottomPadding: fullscreenBottomPadding,
                            controlTrailingPadding: controlTrailingPadding,
                            onSwitchEpisode: { episode in switchEpisode(to: episode, controller: controller) },
                            onPersistProgress: { persistProgress(controller) },
                            onPrepareForNewEpisode: { surface.prepareForNewEpisode() },
                            onDownloadsQueued: { count in
                                surface.hudToastMessage = String(localized: "已加入下载队列（\(count) 集）")
                            },
                            onReturnToSources: {
                                SourceSheetCoordinator.shared.markFailedReturnToSources(bangumiID: bangumiID)
                                dismiss()
                            }
                        )
                    }
                    .ignoresSafeArea(.container, edges: .all)
                    .transition(.move(edge: .trailing))
                }

                sheetPanelLayer
            }
        }
        .ignoresSafeArea(.container, edges: isFullscreen ? .all : [])
        .animation(.easeOut(duration: 0.12), value: episodes.showsEpisodesPanel)
        .background(Color.black.ignoresSafeArea())
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onGeometryChange(for: CGSize.self) { $0.size } action: { windowSize = $0 }
            }
            .ignoresSafeArea()
        }
        .background {
            GeometryReader { proxy in
                Color.clear
                    .onAppear {
                        logLifecycleSnapshot("onAppear")
                        SourceSheetCoordinator.shared.shouldReopenSourcesOnReturn = false
                        recordSafeAreaGeometry(size: proxy.size, insets: proxy.safeAreaInsets)
                        updateIdleTimer()
                    }
                    .onChange(of: proxy.safeAreaInsets) { _, insets in
                        recordSafeAreaGeometry(size: proxy.size, insets: insets)
                    }
                    .onChange(of: keyboardInputActive) { _, active in
                        if !active {
                            recordSafeAreaGeometry(size: proxy.size, insets: proxy.safeAreaInsets)
                        }
                    }
                    .onChange(of: proxy.size) { _, size in
                        recordSafeAreaGeometry(size: size, insets: proxy.safeAreaInsets)
                        if !usesInlineFullscreen, size.width > size.height {
                            sawLandscape = true
                            landscapeExitArmed = false
                            landscapeExitSerial &+= 1
                        } else if !usesInlineFullscreen, isFullscreen, sawLandscape {
                            sawLandscape = false
                            landscapeExitArmed = true
                            landscapeExitSerial &+= 1
                        }
                    }
            }
        }
    }

    var scaffoldChrome: some View {
        playbackScaffold
        .statusBarHidden(isFullscreen)
        .persistentSystemOverlays(isFullscreen ? .hidden : .automatic)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.hidden, for: .navigationBar)
        .toolbar(.hidden, for: .tabBar)
        .background {
            KazumiSwipeBackEnabler(
                isEnabled: !isFullscreen
                    && !episodes.showsEpisodesPanel
                    && menu.activeSheet == nil
                    && !controls.isEditingSkipSeconds
                    && !SourceSheetCoordinator.shared.isPresented,
                excludedWindowRect: playerAreaWindowFrame
            )
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .ignoresSafeArea()
        }
        .tint(.primary)
        .overlay(alignment: .top) { PlayerTopToastView(surface: surface) }
        .overlay { PlayerSkipSecondsDialog(controls: controls) }
        .ignoresSafeArea(
            isFullscreen ? .all : .keyboard,
            edges: isFullscreen ? .all : .bottom
        )
    }

}
