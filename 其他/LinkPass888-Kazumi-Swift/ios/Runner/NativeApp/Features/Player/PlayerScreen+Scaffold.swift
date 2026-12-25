//
//  PlayerScreen+Scaffold.swift
//  Kazumi
//
//  从 PlayerScreen.swift 机械搬移：舞台布局、安全区几何记录与
//  scaffold 外壳。转场时序、数值、条件一行未改。
//

import AVFoundation
import AVKit
import MediaPlayer
import SwiftUI
import UIKit

extension PlayerScreen {
    /// 常规宽度（iPad、Duo 内屏）：全屏就地铺开，不转屏、不强制横屏
    /// （Colo 7725 §4.2 A）。compact（手机、外屏）保持原来的横屏全屏。
    var usesInlineFullscreen: Bool { horizontalSizeClass == .regular }

    /// 键盘可能在场的三处输入：弹幕输入、五弹窗、跳秒对话框。
    /// 期间冻结容器几何记录（见 recordSafeAreaGeometry），舞台
    /// 尺寸口径不随键盘与 Home 指示条回来而变。
    var keyboardInputActive: Bool {
        danmakuFieldFocused || menu.activeSheet != nil || controls.isEditingSkipSeconds
    }

    /// 宽形态非全屏下右侧「选集 / 评论」面板自适应宽度（336–420pt，随总宽弹性缩放）。
    static func wideSidebarWidth(for totalWidth: CGFloat) -> CGFloat {
        min(max((totalWidth * 0.39).rounded(), 336), 420)
    }

    /// 宽形态非全屏左栏下方信息区保留的最小高度，确保标题与操作胶囊始终完整可见。
    static let minWideInfoHeight: CGFloat = 148
    /// 按钮短暂浮现的统一时长：控制层短暂露一下、锁上后解锁钮
    /// 浮出都用它，免得各写一个数漂移（LP 2026-12-12 定案 1.2 秒）。
    static let briefControlsDuration: TimeInterval = 1.2

    /// 非全屏且宽形态（`width > height`）改左右两栏：
    /// 左栏为「顶部 16:9 画面 ＋ 下方番剧信息与换源/追番/下载操作区」，右栏专职「选集 / 评论」。
    var isWideSplitLayout: Bool {
        !isFullscreen && containerSize.width > containerSize.height && containerSize.width > 0
    }

    /// 画面与控制层的安全区忽略范围：非全屏一律保留系统安全区（返回 `[]`），
    /// 全屏态统一忽略四边容器安全区并交由 `controlLeadingPadding` / `fullscreenBottomPadding` 精确控制边距，
    /// 避免自定义 `PlayerStageLayout` 在手机横屏全屏下被外层 `NavigationStack` 残留顶部安全区整体下推。
    var videoIgnoredSafeAreaEdges: Edge.Set {
        isFullscreen ? .all : []
    }

    /// 同一棵扁平视图树承载上下单栈、宽形态左右主副工作台与全屏态切换：
    /// `playerArea` 恒为第 0 个子视图，折叠屏开合、旋转与全屏切换全程零重建、不断流。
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

    /// 非全屏（状态栏与侧栏可见）时按宽高方向分槽更新安全区快照，避免旋转、折叠或全屏隐藏系统层后丢失边距。
    /// 键盘在场期间整段冻结：键盘弹起会带回 Home 指示条、改
    /// 底部容器 inset，这份记录喂给 fullscreenBottomPadding、
    /// 控制层边距与 boxAspectRatio 兜底，跟着变就会让底栏与
    /// 画面口径在键盘弹起/收起时各跳一截（LP 2026-12-11
    /// 真机：画面还是缩小一点）。键盘收完由背景 GeometryReader
    /// 的 onChange(keyboardInputActive) 补记一次当前值。
    func recordSafeAreaGeometry(size: CGSize, insets: EdgeInsets) {
        guard !keyboardInputActive else { return }
        // 全屏舞台同层忽略全部安全区后（6acae5a 起防键盘
        // 缩小），背景 GeometryReader 的 proxy.safeAreaInsets
        // 恒为零，照单全收会把 containerInsets 清零、横屏
        // 快照又因全屏不更新而一直是空的，控制层左右边距
        // 跌回 28pt 下限，灵动岛/摄像头直接挡住按钮（LP
        // 2026-12-12 真机）。舞台 bounds 保持铺满窗口不动，
        // 安全区改从 UIKit 窗口读真实值逐边取大合并，
        // 控制层、抽屉、跳过胶囊共用这份记录一起避让。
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

    /// UIKit 窗口的真实安全区，不受 SwiftUI ignoresSafeArea
    /// 影响。窗口未就绪时为零，调用方逐边取大兜底。
    var hostWindowSafeInsets: EdgeInsets {
        guard let insets = hostWindow?.safeAreaInsets else { return EdgeInsets() }
        return EdgeInsets(
            top: insets.top,
            leading: insets.left,
            bottom: insets.bottom,
            trailing: insets.right
        )
    }

    /// 画面那一半（body 的前半截）。
    ///
    /// 从 body 里拆出来的：整条修饰符链太长，编译器的类型检查会超时
    /// （`unable to type-check this expression in reasonable time`）。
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

                // 全屏右侧滑入的选集抽屉（§7 G3）：上下及右侧各留 16pt 边距、四角 28pt 连续圆角玻璃悬浮面板。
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

                // 「更多」菜单五弹窗与选集抽屉同一呈现方式：ZStack
                // 同级 overlay（LP 2026-12-11 定：用 overlay 重做，
                // 不再走透明 cover）。当年 overlay 点菜单项直接退出
                // 播放页，是五个内容全自带 NavigationStack、嵌进外层
                // NavigationStack(path:) 的 destination 后内层导航
                // 容器与外层栈冲突把播放页 pop 掉，路由 path 没同步，
                // 退出重进又压一个成双播放页。这次面板内容一律不带
                // NavigationStack（标题行自绘、子页状态切换、返回走
                // 回调），结构上没有内层栈可冲突；外壳固定 frame
                // 约束布局，overlay 同级不 inset 舞台安全区。
                sheetPanelLayer
            }
        }
        // 全屏时舞台容器本身忽略四边容器安全区：键盘弹起会让
        // Home 指示条回来、底部容器 inset 从 0 变回约 21pt，
        // scaffold 的 frame 随之矮一截，画面框按窗口比例
        // aspect-fit 跟着等比缩小——幅度小但看得见（LP
        // 2026-12-11 真机反馈：发送弹幕键盘弹起画面还是会
        // 缩小，只是幅度很小）。内层 adaptivePlayerLayout 与
        // playerArea 虽已各自忽略容器区，但 proposal 是从
        // scaffold 的 frame 往下传的，源头矮了下面补不回来。
        // 全屏把源头钉成整个窗口，键盘/系统层怎么变舞台
        // bounds 都不变；非全屏保留安全区，下方分组照旧。
        .ignoresSafeArea(.container, edges: isFullscreen ? .all : [])
        .animation(.easeOut(duration: 0.12), value: episodes.showsEpisodesPanel)
        .background(Color.black.ignoresSafeArea())
        // 竖屏全屏不做：点全屏立刻翻 isFullscreen，sawLandscape 记真的
        // 横过没有（见 toggleFullscreen），之后用户又转回竖屏，才退出全屏。
        // 只看「现在是不是竖的」会误判——转屏动画途中会报几帧中间尺寸，
        // 见一帧竖的就退全屏会把正在进行的转屏打断（LP 2026-10-25 现场；
        // @developer3 4308 的第四条）。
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
                        // 键盘期间几何记录冻结（见 recordSafeAreaGeometry）；
                        // 收完补记一次当前值，免得冻结期间的转屏/折叠
                        // 变化一直留着旧口径。
                        if !active {
                            recordSafeAreaGeometry(size: proxy.size, insets: proxy.safeAreaInsets)
                        }
                    }
                    .onChange(of: proxy.size) { _, size in
                        recordSafeAreaGeometry(size: size, insets: proxy.safeAreaInsets)
                        // 常规宽度不按宽高猜方向：不转屏，也就没有「横过以后又转回去」
                        // 这回事（Colo 7725 §4.2 A）。
                        if !usesInlineFullscreen, size.width > size.height {
                            sawLandscape = true
                            landscapeExitArmed = false
                            landscapeExitSerial &+= 1
                            // 不在这里立即重建视频输出：转屏途中尺寸会连续报
                            // 多次，每次都重建 VO 会掉帧，内核还会短暂报
                            // seeking / core-idle，界面就闪「正在跳转…」。
                            // 按钮进全屏在点下去那一刻就已按最终尺寸钉住
                            // drawable 并重建（见 toggleFullscreen）；退出
                            // 全屏和物理转屏这类尺寸变化交给容器 32ms 去抖，
                            // 尺寸停稳后只重建一次。
                        } else if !usesInlineFullscreen, isFullscreen, sawLandscape {
                            sawLandscape = false
                            // 只等一个很短的防抖：转屏动画途中会报几帧中间尺寸，
                            // 见一帧竖的就退全屏会把正在进行的转屏打断
                            // （@developer3 4308 的第四条）。一帧约 8–16ms，
                            // 120ms 盖住几帧中间尺寸就够；以前的 400ms 是固定
                            // 延迟，用户转回竖屏后还要等半天（LP 2026-12-11）。
                            // 退的时候请求的是竖屏，正是系统本来要去的方向，
                            // 加上 needsPortraitOnExit 挡着，不会来回抖。
                            landscapeExitArmed = true
                            landscapeExitSerial &+= 1
                        }
                    }
            }
        }
    }

    /// playbackScaffold 的后半截修饰符：状态栏/工具栏显隐、侧滑返回。
    /// 五弹窗面板层在 playbackScaffold 的 ZStack 里（sheetPanelLayer）。
    ///
    /// 与 playbackScaffold 分开是同一个原因：控制层拆分后整段表达式
    /// 类型检查超时（CI 0958fb3 实证，报错定位在 .toolbar 一带），
    /// 分段后修饰符应用顺序不变，行为与布局完全一致。
    var scaffoldChrome: some View {
        playbackScaffold
        .statusBarHidden(isFullscreen)
        // 全屏连 home 指示条一起藏：LP 2026-10-29 定这里保持原样（不动这一行）。
        // 「上滑退 app 要两下」改在手势那侧：画面最底下那条起手让给系统。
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
        // 播放器页面范围内把 tint 压回系统黑白：AppRoot 那句全局 .tint(accentColor)
        // 会顺着 tint 环境传到菜单行上，菜单的符号就变主题色
        // （LP 2026-10-28；Colo 4282 / @developer3）。选集、评论那几颗菜单
        // 在行上显式写了自己那份主题色，不受这句影响。
        .tint(.primary)
        .overlay(alignment: .top) { PlayerTopToastView(surface: surface) }
        .overlay { PlayerSkipSecondsDialog(controls: controls) }
        // 键盘不许动播放舞台：整页忽略键盘安全区，五弹窗与
        // 跳秒对话框各自量键盘高避让，弹幕输入走键盘上方
        // 原生附件栏（见 PlayerDanmakuField），不量键盘高。
        // 全屏必须在同一层、同一个 modifier 里把 container 与
        // keyboard 两区域一起忽略：键盘弹起强制带回 Home
        // 指示条，底边总 inset 里含约 21pt 的 container 切片；
        // 外层只忽略 .keyboard 时 frame 扩到距窗口底约 21pt
        // 处停住、并把子视图的底边 inset 上下文清掉，内层
        // scaffold 的 .container 忽略没有剩余 inset 可扩——
        // 分区域分层写的两个 ignoresSafeArea 在同一条边上不
        // 做并集，舞台就矮 21pt、画面框 aspect-fit 等比缩小
        // （LP 2026-12-11 真机两轮反馈，6acae5a 分层钉法没
        // 打中就是这个原因）。非全屏与旧口径逐字等价：只忽略
        // 键盘底边，container 照常给下方分组与右栏。
        .ignoresSafeArea(
            isFullscreen ? .all : .keyboard,
            edges: isFullscreen ? .all : .bottom
        )
    }

}
