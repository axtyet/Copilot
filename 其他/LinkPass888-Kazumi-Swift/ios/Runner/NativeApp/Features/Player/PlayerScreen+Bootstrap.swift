//
//  PlayerScreen+Bootstrap.swift
//  Kazumi
//
//  从 PlayerScreen.swift 机械搬移：五弹窗面板层与内容、播放
//  启动、一起看绑定、PiP 构建、前后台策略与代理刷新。
//

import AVFoundation
import AVKit
import MediaPlayer
import SwiftUI
import UIKit

extension PlayerScreen {
    /// 五弹窗面板层：playbackScaffold ZStack 同级 overlay，与
    /// 选集抽屉同一呈现方式。全屏打开用选集式右侧抽屉，非全屏
    /// 居中六成宽面板；形态按打开那一刻定格。抽成独立视图是
    /// 免得 playbackScaffold 表达式太长类型检查超时。
    @ViewBuilder
    var sheetPanelLayer: some View {
        if let sheet = menu.activeSheet {
            if sheetPresentedInFullscreen {
                PlayerSheetDrawer(
                    surfaceWidth: surfaceWidth,
                    fullscreenBottomPadding: fullscreenBottomPadding,
                    controlTrailingPadding: controlTrailingPadding,
                    isClosing: sheetClosing,
                    onClose: { closeSheet() }
                ) {
                    sheetContent(sheet, isFullscreenDrawer: true)
                }
            } else {
                PlayerCenteredPanel(
                    screenWidth: windowSize.width > 0 ? windowSize.width : containerSize.width,
                    initialContentHeight: centeredPanelInitialHeight(sheet),
                    onClose: { closeSheet() }
                ) {
                    sheetContent(sheet, isFullscreenDrawer: false)
                }
            }
        }
    }

    /// 居中面板初始期望高度（内容 preference 到达前用，免得
    /// 第一帧撑满再缩）：按各弹窗打开那一刻的内容量估，
    /// 之后内容按状态经 playerPanelContentHeight 修正，
    /// 面板取期望与上限较小者（见 PlayerCenteredPanel）。
    func centeredPanelInitialHeight(_ sheet: PlayerSheet) -> CGFloat {
        switch sheet {
        case .danmakuSettings:
            // 完整版内容远超上限，直接到上限内部滚动。
            600
        case .danmakuSource:
            // 标题 + 检索行，空列表；出结果后内容自己报高。
            200
        case .airPlay:
            // 默认 AirPlay 方式卡 + 设备区 + 两条限制说明。
            440
        case .syncPlay:
            SyncplayManager.shared.isConnected ? 360 : 540
        case .videoInfo:
            // 标题 + 媒体地址行 + 9 行信息。
            528
        }
    }

    /// 各种弹窗页面的内容。抽成方法是因为原来这段 switch 直接
    /// 写在修饰符链里，链一长编译器的类型检查就超时了。
    /// 内容一律不带 NavigationStack：面板挂播放页 overlay，
    /// 内层导航容器嵌进外层 NavigationStack(path:) 的
    /// destination 后与外层栈冲突，点菜单项直接把播放页 pop
    /// 掉（LP 2026-12-11 真机症状）；标题行自绘，关闭走
    /// 回调，不用 dismiss。
    @ViewBuilder
    func sheetContent(_ sheet: PlayerSheet, isFullscreenDrawer: Bool) -> some View {
        switch sheet {
        case .danmakuSettings:
            VStack(spacing: 0) {
                // 标题行自绘：抽屉标题居左、关闭居右，与选集抽屉
                // 顶行一致；居中面板标题居中、关闭居右，复刻原
                // 导航栏外观（LP 2026-12-11）。
                if isFullscreenDrawer {
                    PlayerDrawerHeader(
                        title: String(localized: "弹幕设置"),
                        onClose: { closeSheet() }
                    )
                } else {
                    PlayerCenteredPanelHeader(
                        title: String(localized: "弹幕设置"),
                        onClose: { closeSheet() }
                    )
                }
                // 全屏抽屉里的弹幕设置精简：只留关键词屏蔽与外观
                // 自定义（LP 2026-12-11）；非全屏保持完整。
                DanmakuSettingsScreen(
                    isSlim: isFullscreenDrawer,
                    inPlayerPanel: true
                )
            }
            .environment(settings)
            .environment(environment.router)
            // 完整版弹幕设置内容远超居中面板上限，报一个够大
            // 的期望高度让面板到上限内部滚动；也免得切弹窗时
            // 外壳还留着上一个弹窗报的高度。抽屉不读，无影响。
            .playerPanelContentHeight(10_000)
        case .danmakuSource:
            DanmakuSourceSheet(
                initialKeyword: danmakuInitialKeyword,
                currentEpisode: controller?.currentEpisode ?? episode,
                onGlass: isFullscreenDrawer,
                onSelectEpisode: applyManualDanmaku,
                onClose: { closeSheet() }
            )
        case .airPlay:
            PlayerCastSheetView(surface: surface, mediaURL: controllerURLString, onGlass: isFullscreenDrawer, onClose: { closeSheet() })
        case .syncPlay:
            SyncPlaySheet(
                settings: settings,
                isPresented: Binding(
                    get: { menu.activeSheet == .syncPlay },
                    set: { if !$0 { closeSheet() } }
                ),
                surface: surface,
                onGlass: isFullscreenDrawer
            )
        case .videoInfo:
            PlayerVideoInfoSheet(
                surface: surface,
                menu: menu,
                mediaURL: controllerURLString,
                superResolutionTitle: settings.playbackSuperResolutionMode.title,
                onGlass: isFullscreenDrawer,
                onClose: { closeSheet() }
            )
        }
    }

    /// 进页面时把播放器建起来（原来直接写在 `.task` 闭包里）。
    ///
    /// 搬出来是因为那个闭包太大了：编译器的类型检查在那里超时（413 行）。
    /// 逻辑一行没改。
    func bootstrapPlaybackIfNeeded() async {
        guard controller == nil else { return }
        SourceSheetCoordinator.shared.shouldReopenSourcesOnReturn = false
        // 先把两个 store 取成局部常量：闭包会长期挂在 surface 上，
        // 这样试不会把整个 View（含 @Environment 包装器）一起捕获。
        let settingsStore = settings
        let library = environment.library
        danmaku.danmakuEnabled = settingsStore.danmakuEnabled
        applyAudioSessionPolicy()
        playback.playbackRate = Float(settingsStore.playSpeed)
        // 默认视频比例：设置页选的那一档作为这次播放的起点，
        // 播放器里再改只影响这一次（与原版一样不写回设置）。
        playback.aspectRatioMode = settingsStore.defaultAspectRatio
        let created = PlayerController(
            bangumiID: bangumiID,
            episode: episode,
            source: source,
            plugins: environment.plugins,
            library: library,
            resumeRoad: resumeRoad,
            resumeFromHistory: resumeFromHistory,
            resumeRule: resumeRule,
            // 离线播放（Colo 5174）：这集在本地有文件就直接放它。
            // 按番剧 + 规则名查，不管线路：下的时候是哪条线路、现在进的是哪条，
            // 对用户来说都是「这集我下过」。
            localFile: { number in
                return environment.downloads.localURL(
                    bangumiID: bangumiID,
                    pluginName: source?.pluginName ?? resumeRule ?? "",
                    number: number
                )
            },
            // 在线列表抓不到时退回这份下载记录：只列已下载的集。
            downloadedNumbers: {
                environment.downloads.downloadedNumbers(
                    bangumiID: bangumiID,
                    pluginName: source?.pluginName ?? resumeRule ?? ""
                )
            },
            // 本集加进了下载但还没下完：走在线解析时画面要说一句（Camo 5208）。
            episodeIncomplete: { number in
                environment.downloads.isEpisodeIncomplete(
                    bangumiID: bangumiID,
                    pluginName: source?.pluginName ?? resumeRule ?? "",
                    number: number
                )
            }
        )
        controller = created
        // 上一集 / 下一集必须在拿到 controller **之后**接：早接一步抓到的是 nil（LP 5042）。
        bindEpisodeRemoteCommands(created)
        // 默认倍速：就绪 / 重新起播时由画面模型再补一次（AVPlayer 会回到 1.0）。
        let startSpeed = Float(settingsStore.playSpeed)
        surface.setPlaybackRate(startSpeed)
        // 自动连播：正常播完后根据设置决定是否切到下一集。
        // 起播稳定后把嗅探用的 WebView 放掉（LP 4938 Step 2）：媒体地址已经解析到、
        // mpv 已经在放，那个隐藏页面就没有存在的必要了。WKWebView 只要还活着，它的
        // WebContent 子进程就还在，跟 mpv、画中画控制器一起向系统认领媒体路由——
        // 切后台那一秒三方抢路由，灵动岛 / 锁屏点击就失效。
        // 回调由 `PlayerSurfaceModel` 在「首帧之后又过了 0.15 秒」那一刻发一次
        // （见 `onPlaybackStarted`）；不写在 SwiftUI 的 `.onChange` 里，那串 modifier
        // 已经长到编译器的类型检查会超时。
        //
        // 必须挂在这里、不能挂在上面 `applyAudioSessionPolicy()` 里：那一步跑在
        // `controller = created` **之前**，闭包弱引用抓到的是当时还是 nil 的那个值，
        // 回调等于永远是空的（2026-10-30 模拟器上就是这么一次都没释放）。
        surface.onPlaybackStarted = { [weak created] in
            created?.releaseSourceWebView()
            // mpv 的 `ao_audiounit` 在音频流初始化那一刻可能会重设会话，
            // 起播稳定后立即校准一次（确认 `.playback` / `.moviePlayback` 与多声道设置）。
            PlayerAudioSession.shared.reapplyIfNeeded()
            updateIdleTimer()
            if let ep = created?.currentEpisode, surface.duration > 0 {
                SyncplayManager.shared.onLocalEpisode(title: "EP\(ep)", duration: surface.duration)
            }
            if settingsStore.backgroundAutoPiP,
               pictureInPicture?.hasOngoingPictureInPicture != true,
               isForegroundActive {
                makePictureInPictureController(settingsStore: settingsStore)
            }
        }
        surface.onFinish = { [weak created] surface in
            guard let created else { return }
            // 播完先落一次进度：结尾 5 秒内会归零，当作「已看完」的边界。
            persistWatchProgress(
                library: library,
                privateMode: settingsStore.privateMode,
                controller: created,
                position: surface.currentTime,
                duration: surface.duration
            )
            guard settingsStore.autoPlayNext else { return }
            guard created.currentEpisode < created.episodes.count else {
                // 已是末集：停下来并给一句提示，不静默什么都不做。
                surface.toastMessage = String(localized: "已经是最新一集")
                return
            }
            let next = created.currentEpisode + 1
            surface.prepareForNewEpisode()
            Task { await created.selectEpisode(next) }
        }
        resumeIfNeeded(library: library, controller: created)
        // 后台自动画中画：设置开着才把控制器建出来，并提前把图层挂进窗口。
        // 系统的「自动画中画」要求内联图层在切后台**之前**就存在；等退后台
        // 那一刻再建，`isPictureInPicturePossible` 往往一直是 false。
        if settingsStore.backgroundAutoPiP {
            makePictureInPictureController(settingsStore: settingsStore)
        }
        setupSyncplayBindings()
        await created.start()
    }

    /// 绑定一起看（Syncplay）本地广播与远端指令。
    func setupSyncplayBindings() {
        let playerSurface = surface
        surface.onPlayStateBroadcast = { isPaused, pos, isSeek in
            if isSeek {
                SyncplayManager.shared.onLocalSeek(to: pos, paused: isPaused)
            } else if isPaused {
                SyncplayManager.shared.onLocalPause(position: pos)
            } else {
                SyncplayManager.shared.onLocalPlay(position: pos)
            }
        }

        SyncplayManager.shared.onRemotePlay = { [weak playerSurface] user, pos in
            guard let playerSurface else { return }
            if playerSurface.isPaused {
                playerSurface.play()
            }
            if abs(playerSurface.currentTime - pos) > 2.0 && pos > 0 {
                playerSurface.seek(to: pos)
            }
            playerSurface.toastMessage = String(localized: "\(user) 开始了播放")
        }

        SyncplayManager.shared.onRemotePause = { [weak playerSurface] user, pos in
            guard let playerSurface else { return }
            if !playerSurface.isPaused {
                playerSurface.pause()
            }
            if abs(playerSurface.currentTime - pos) > 2.0 && pos > 0 {
                playerSurface.seek(to: pos)
            }
            playerSurface.toastMessage = String(localized: "\(user) 暂停了播放")
        }

        SyncplayManager.shared.onRemoteSeek = { [weak playerSurface] user, pos in
            guard let playerSurface else { return }
            playerSurface.seek(to: pos)
            let s = Int(pos.rounded())
            let mm = s / 60
            let ss = s % 60
            let clockStr = String(format: "%02d:%02d", mm, ss)
            playerSurface.toastMessage = String(localized: "\(user) 跳转到了 \(clockStr)")
        }
    }

    /// 建（或复用）画中画控制器。
    func makePictureInPictureController(settingsStore: SettingsStore) {
        if let pictureInPicture {
            pictureInPicture.setAutomaticStartAllowed(settingsStore.backgroundAutoPiP)
            pictureInPicture.setPlaying(surface.isPlaying)
            pictureInPicture.prepare(engine: surface.engine, surface: surface)
            return
        }
        let pip = PictureInPictureController()
        let backgroundPaused = $pausedByBackground
        let playerSceneActive = $sceneIsActive
        pip.onSettlement = { [weak surface] settlement in
            guard let surface else { return }
            switch settlement {
            case .active:
                // PiP feed reads decoded frames directly; stop only the inline
                // gpu-next/CAMetalLayer output while the system window is active.
                surface.setRenderingLocked(true)
                if backgroundPaused.wrappedValue {
                    backgroundPaused.wrappedValue = false
                    if !surface.isPlaying { surface.play() }
                }
            case .backgroundFallback(let reason):
                KazumiLogBuffer.player("画中画: 后台策略收口（\(reason)）")
                applyBackgroundPlaybackPolicy(
                    surface: surface,
                    settingsStore: settingsStore,
                    backgroundPaused: backgroundPaused
                )
            case .stoppedInBackground:
                KazumiLogBuffer.player("画中画: 后台关闭小窗，按后台播放设置收口")
                applyBackgroundPlaybackPolicy(
                    surface: surface,
                    settingsStore: settingsStore,
                    backgroundPaused: backgroundPaused
                )
            case .foreground:
                surface.setRenderingLocked(false)
                let shouldResume = settingsStore.resumeOnForeground && backgroundPaused.wrappedValue
                if shouldResume {
                    backgroundPaused.wrappedValue = false
                    if !surface.isPlaying { surface.play() }
                }
                let active = isForegroundActive
                playerSceneActive.wrappedValue = active
                updateIdleTimer()
            }
        }
        pip.onActiveChanged = { [weak surface] active in
            surface?.setRenderingLocked(active)
        }
        pictureInPicture = pip
        pip.setAutomaticStartAllowed(settingsStore.backgroundAutoPiP)
        pip.setPlaying(surface.isPlaying)
        pip.prepare(engine: surface.engine, surface: surface)
    }

    func applyBackgroundPlaybackPolicy(
        surface: PlayerSurfaceModel,
        settingsStore: SettingsStore,
        backgroundPaused: Binding<Bool>
    ) {
        // No decoder switch: the fallback only locks the window renderer and,
        // when background audio is disabled, pauses with the existing resume marker.
        surface.setRenderingLocked(true)
        if !settingsStore.backgroundPlayback, surface.isPlaying {
            backgroundPaused.wrappedValue = true
            KazumiLogBuffer.player("画中画: 静默暂停来源：后台兜底")
            surface.pause()
        }
    }

    /// 切到后台只转发 transition；PiP 有资格启动时绝不在这里同步锁渲染或暂停。
    /// 控制器会在 bounded start window 最终失败、且仍在后台时发唯一政策事件。
    func handleBackground() {
        if pictureInPicture?.hasOngoingPictureInPicture == true {
            KazumiLogBuffer.player("画中画: 后台沿用当前小窗周期，不重新准备")
            pictureInPicture?.handleBackground(engine: surface.engine, surface: surface)
        } else if settings.backgroundAutoPiP {
            makePictureInPictureController(settingsStore: settings)
            pictureInPicture?.handleBackground(engine: surface.engine, surface: surface)
        } else if let pictureInPicture {
            pictureInPicture.handleBackground(engine: surface.engine, surface: surface)
        } else {
            // PiP 设置关闭，本来就没有启动窗口；直接沿用后台播放策略。
            applyBackgroundPlaybackPolicy(
                surface: surface,
                settingsStore: settings,
                backgroundPaused: $pausedByBackground
            )
        }
        if let controller { persistProgress(controller) }
    }

    /// 读一次代理交给播放内核（LP 5331）。
    ///
    /// libmpv 不认 iOS 的系统代理，所以只能由我们交给它。iOS 上 App 拿不到
    /// 代理软件（Surge 之类）在 HTTP 模式下监听的那个端口，所以这里只认
    /// 用户在设置里手填的地址和端口。
    func refreshProxy() {
        let next = settings.playerProxyURL
        guard next != proxyURL else { return }
        proxyURL = next
        KazumiLogBuffer.player(MPVDiagnostics.sanitize(
            next == nil ? String(localized: "代理：不走代理，直连") : String(localized: "代理：走 \(String(describing: next!))")
        ))
    }

    /// 回前台只转发一次；后续 didStop 在控制器里走同一收口且不再回调。
    func handleForeground() {
        if let pictureInPicture {
            pictureInPicture.handleForeground()
        } else {
            // 设置关闭时没有 PiP owner，保留原有回前台策略。
            surface.setRenderingLocked(false)
            let shouldResume = settings.resumeOnForeground && pausedByBackground
            if shouldResume {
                pausedByBackground = false
                if !surface.isPlaying { surface.play() }
            }
            logLifecycleSnapshot("handleForeground.completed")
        }
    }

    // MARK: - 播放区

}
