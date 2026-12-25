//
//  PlayerScreen+Actions.swift
//  Kazumi
//
//  从 PlayerScreen.swift 机械搬移：控制层显隐判定与遮罩
//  口径、锁屏与截图、点按/双击、超分与长按倍速、面板
//  开关、音频会话与空闲计时。
//

import AVFoundation
import AVKit
import MediaPlayer
import SwiftUI
import UIKit

extension PlayerScreen {
    var controllerPhase: PlayerController.Phase {
        controller?.phase ?? .idle
    }

    var isPlaybackFailed: Bool {
        if case .failed = controller?.phase { return true }
        if surface.errorMessage != nil { return true }
        return false
    }

    var controlsShown: Bool {
        guard !feedback.isLocked else { return false }
        return controls.controlsVisible || pinsControls
    }

    var pinsControls: Bool {
        switch controllerPhase {
        case .failed:
            return true
        case .idle, .searchingSource, .resolvingChapters, .parsingMedia:
            return true
        case .ready:
            return false
        }
    }

    /// 非全屏顶栏离安全区上沿的距离（§4 D3：保持 6）。
    static let playerTopInset: CGFloat = 6
    /// 竖屏底栏最高内容到底边的距离，底渐变按它收边。
    static let portraitBottomShadowContent: CGFloat = 36
    /// 宽栏两层底栏最高内容到底边的距离。
    static let landscapeBottomShadowContent: CGFloat = 76

    /// 顶条只往上多画这么多点：画在屏幕外，专门吃「跟窗口顶之间那几个点」的缝。
    static let maskTopOvershoot: CGFloat = 16

    /// 屏幕最底下留给系统手势的那一条（home 指示条）。
    static let bottomSystemStrip: CGFloat = 24

    /// 竖向拖动起手的安全区：窗口最上 / 最下这么宽的一段不认。
    static let gestureEdgeGuard: CGFloat = 40

    /// 方向锁定的死区：手指先走这么多点，才决定这一路是调进度还是调亮度/音量。
    /// 10pt 太小，单击时手指的自然抖动就会起手成拖动；24pt 与长按的位移容差一致。
    static let directionLockThreshold: CGFloat = 24

    static func maskFadeLengths(
        videoHeight: CGFloat,
        topBarHeight: CGFloat,
        isFullscreen: Bool,
        usesWideTransport: Bool
    ) -> (top: CGFloat, bottom: CGFloat) {
        guard videoHeight > 0 else { return (0, 0) }
        let bottomBar: CGFloat = (usesWideTransport ? PlayerTransportMetrics.landscapeContentHeight : PlayerTransportMetrics.portraitHeight)
            + (isFullscreen ? 12 : 0)
        if !isFullscreen && !usesWideTransport {
            let fade = max(
                0,
                min(72, min(max(64, videoHeight * 0.33), videoHeight * 0.45))
                    - Self.playerTopInset
            )
            // 顶遮罩往下探得有点多，收 10pt（LP 2026-12-12）；底遮罩
            // 仍按原 fade 算，不跟着缩。
            return (max(0, fade - 10), min(fade, Self.portraitBottomShadowContent + 6))
        }
        var top = max(0, min(96, videoHeight * 0.25) - Self.playerTopInset)
        var bottom = min(
            min(180, videoHeight * 0.42),
            Self.landscapeBottomShadowContent + (isFullscreen ? 18 : 6)
        )
        let available = videoHeight - topBarHeight - bottomBar
        if available > 0, top + bottom > available {
            let scale = available / (top + bottom)
            top *= scale
            bottom *= scale
        }
        // 同上：顶遮罩收 10pt，缩放之后再减，实际少探的正好 10pt。
        return (max(0, top - 10), bottom)
    }

    /// 锁上 / 解开。锁上顺手把控制层收掉，只留解锁那一颗浮 1.2 秒。
    func toggleSurfaceLock() {
        if feedback.isLocked {
            feedback.isLocked = false
            feedback.cancelUnlockAffordance()
            // 解开就露一下控制层，让人看清刚才锁的是哪里。
            showControlsBriefly()
        } else {
            feedback.isLocked = true
            menu.hideGeneration &+= 1
            withAnimation(.easeOut(duration: 0.2)) { controls.controlsVisible = false }
            // 锁上后只留解锁那一颗浮 1.2 秒再收回（与其它按钮浮现
            // 同长）：控制层一收它跟着 0.2 秒就没了（真机反馈消失
            // 太快），人还没看清锁没锁上、想反悔也找不到钮。
            // 收回后点画面照常唤出。
            feedback.showUnlockAffordance()
        }
    }

    /// 固定三条：番名、当前集、按下快门时的播放进度。番名本身已有季度时不重复拆季。
    var screenshotKeywords: [String] {
        let rawTitle = danmakuInitialKeyword.trimmingCharacters(in: .whitespacesAndNewlines)
        let title = rawTitle.isEmpty ? "Bangumi \(bangumiID)" : rawTitle
        let episodeNumber = controller?.currentEpisode ?? episode
        return [title, "第\(episodeNumber)集", timeText(surface.currentTime)]
    }

    /// 截图：抓帧 → 存相册 → 闪一下取景框，存好/没存好都要说一句（LP 4709）。
    ///
    /// 抓帧走 mpv 的 `screenshot-to-file`（原始分辨率、不含字幕和 OSD，LP 4695），
    /// 出的是临时文件；这里再把文件交给相册那条路，存完删掉。
    ///
    /// 取景框**按下去就播**，不等抓帧：mpv 要回最近的关键帧重新解码，网络流上
    /// 这一下是秒级的（回执到了才算成），不先给个反应的话，从按下到有结果之间
    /// 屏幕几十秒没动静，就是 LP 说的「没任何提示」。失败了照样出错误提示。
    func takeScreenshot() {
        noteInteraction()
        showControlsBriefly()
        feedback.flashScreenshot()
        let keywords = settings.screenshotKeywordsEnabled ? screenshotKeywords : []
        environment.router.externalNavigationDeferralCount += 1
        Task { @MainActor in
            defer { environment.router.externalNavigationDeferralCount -= 1 }
            let captured = await surface.captureFrame()
            guard let url = captured.url else {
                // 抓帧自己会给一句能直接给用户看的话（哪种方式、多少毫秒、什么尺寸），
                // 拿不到就拿它当 toast，别再只说「没抓到画面」。
                surface.toastMessage = captured.note.isEmpty ? "截图失败：没抓到画面" : captured.note
                return
            }
            let failure = await PlayerScreenshot.save(pngAt: url, keywords: keywords)
            // 临时文件不再需要；存成功也是它自己那份了。
            try? FileManager.default.removeItem(at: url)
            if let failure {
                surface.toastMessage = failure
            } else {
                // 存成功也要说话（LP 4709）：取景框闪一下只是快门，没人知道到底存没存进去。
                // 跟倍速/收藏/定时关闭同一条线（LP 4668）——这是动作结果，不是说明。
                surface.hudToastMessage = String(localized: "已保存到相册")
            }
        }
    }

    /// 双击分区（LP 2026-11-06 改回分区，2026-12-12 手势设置）：
    /// 双击快进/快退开时左 30% 快退、中 40% 播放/暂停、右 30% 快进；
    /// 关时两侧触发区归双击播放/暂停，全宽都是播放/暂停。
    /// 双击播放/暂停关时，播放/暂停那部分不触发（两侧快进/快退不受影响）。
    /// 即时反馈复用 1/4 线上那条浮层，不另画。
    func handleSurfaceDoubleTap(at x: CGFloat, width: CGFloat) {
        // 锁着时双击也不生效：这把锁就是防误触的（LP 2026-10-28 第 4 条）。
        guard !feedback.isLocked else { return }
        let seconds = settings.doubleTapSkipTime
        let ratio = width > 0 ? x / width : 0.5
        if settings.doubleTapSkipGestureEnabled, ratio < 0.3 {
            surface.seek(to: max(0, surface.currentTime - Double(seconds)))
            flashSeekHUD(-seconds)
        } else if settings.doubleTapSkipGestureEnabled, ratio > 0.7 {
            surface.skipForward(seconds: Double(seconds))
            flashSeekHUD(seconds)
        } else {
            guard settings.doubleTapPlayPauseGestureEnabled else { return }
            surface.togglePlay()
            flashPlayPauseHUD()
        }
        showControlsBriefly()
    }

    /// 播放中快进/双击唤出时浮现 1.2 秒再淡出；暂停状态直接走全局「控制栏消失时间」倒数后隐藏。
    func showControlsBriefly() {
        guard surface.isPlaying else {
            showControls()
            return
        }
        showControls()
        // 先作废按设置计时的那一条，免得两套计时同时跑。
        menu.hideGeneration &+= 1
        let generation = menu.hideGeneration
        Task {
            try? await Task.sleep(for: .seconds(Self.briefControlsDuration))
            guard !Task.isCancelled, surface.isPlaying else { return }
            guard generation == menu.hideGeneration, canHideControls else { return }
            withAnimation(.easeOut(duration: 0.2)) { controls.controlsVisible = false }
        }
    }

    /// 点画面只切控制层显示（原版：短按显隐，不暂停）；播放/暂停在播放键上。
    func handleSurfaceTap() {
        // 锁着时点画面只唤出解锁那颗：不显控制层、不切换播放（LP 2026-10-28 第 4 条）。
        if feedback.isLocked {
            feedback.showUnlockAffordance()
            return
        }
        // 长按刚松手时系统会补一次短按，挡掉，别把控制层又切一遍。
        if let longPressAt = gesture.lastLongPressAt, Date().timeIntervalSince(longPressAt) < 0.4 {
            gesture.lastLongPressAt = nil
            return
        }
        // 弹幕输入框还开着时，点空白先收键盘，不动控制栏（Colo 2026-10-27）。
        if danmakuFieldFocused {
            danmakuFieldFocused = false
            return
        }
        if controls.controlsVisible {
            withAnimation(.easeOut(duration: 0.2)) {
                controls.controlsVisible = false
            }
        } else {
            showControls()
        }
    }

    /// 长按临时加速：原版按住期间用 `defaultShortcutForwardPlaySpeed`（默认 2.0），
    /// 松手恢复按下前的速度，不写回设置。
    /// 切超分档位：只改本次应用会话（着色器由容器按新路径重新挂上，当场生效），
    /// 再在 1/4 那条线上提示一句「超分辨率 · 质量」（Colo 2026-10-28）。
    func applySuperResolution(_ mode: SuperResolutionMode) {
        settings.playbackSuperResolutionMode = mode
        noteInteraction()
        let text = mode == .off ? String(localized: "超分辨率 · 关闭") : String(localized: "超分辨率 · \(String(describing: mode.title))")
        feedback.flashSuperResolution(text)
    }

    func beginTemporarySpeed() {
        // 已经在临时倍速里就什么都不做：起点只记一次，
        // 重复调用会把 2x 记成起点，松手就回不到原来的速度。
        guard settings.longPressSpeedGestureEnabled, !playback.isTemporarySpeed else { return }
        playback.isTemporarySpeed = true
        playback.rateBeforeTemporarySpeed = playback.playbackRate
        PlayerHaptics.bump()
        surface.setPlaybackRate(Float(settings.longPressSpeed))
    }

    func endTemporarySpeed() {
        guard playback.isTemporarySpeed else { return }
        playback.isTemporarySpeed = false
        surface.setPlaybackRate(playback.rateBeforeTemporarySpeed)
    }

    // MARK: - 控制栏自动隐藏

    var canHideControls: Bool {
        controls.controlsVisible && controllerPhase == .ready && !controls.isScrubbing && !controls.isEditingSkipSeconds
            && !danmakuFieldFocused && menu.activeSheet == nil && !menu.menuOpen
    }

    /// 从菜单里开页面：菜单自己还要收一下，同一拍里改 presentation 会被吞掉，
    /// 所以等一拍再开（「更多里的选项点了没反应」里的一半）。
    /// 收起键盘：弹幕设置里有输入框，右上角那颗关闭要先把键盘收掉再关弹窗，
    /// 不然键盘会留在屏上下次进来还弹着（Colo 2026-10-27）。
    func dismissKeyboard() {
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
    }

    func openSheet(_ sheet: PlayerSheet) {
        showControls()
        sheetPresentedInFullscreen = isFullscreen
        // 打开弹幕设置/弹幕检索不再自动暂停（LP 2026-12-11：会和手动
        // 暂停冲突）。播放状态完全由用户手动控制，关面板也不自动恢复。
        Task { @MainActor in
            // 等菜单收起动画一拍再挂面板层，免得菜单与面板同拍
            // 抢触摸（「更多里的选项点了没反应」里的一半）。
            try? await Task.sleep(for: .milliseconds(220))
            sheetClosing = false
            menu.activeSheet = sheet
        }
    }

    /// 关面板：收键盘 + 置空 activeSheet。非全屏居中面板直接
    /// 消失；全屏抽屉先滑出（与选集菜单同一套 0.12 秒
    /// easeOut，黑幕同步淡出），动画完再置空摘掉面板层。
    /// 所有关闭入口（黑幕、右上角 X、面板内程序化关闭）都汇
    /// 到这里，滑出只有一条路；退出播放页走 onDisappear 直接
    /// 置空，不等动画。控制层计时在 activeSheet 的 onChange
    /// 里统一处理。
    func closeSheet() {
        guard !sheetClosing else { return }
        dismissKeyboard()
        guard sheetPresentedInFullscreen, let sheet = menu.activeSheet else {
            menu.activeSheet = nil
            return
        }
        sheetClosing = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(120))
            // 期间页面已退出（onDisappear 置空）或已换了别的面板，
            // 就别再动 activeSheet；sheetClosing 照常复位。
            if menu.activeSheet == sheet {
                menu.activeSheet = nil
            }
            sheetClosing = false
        }
    }

    /// 音频会话：播放器一打开就是 .playback。
    ///
    /// 系统只把「播放类别」的 app 当成正在播放的播放器；不是这个类别，
    /// 控制中心、锁屏、灵动岛都不会有那张卡片（LP 4491 就是这里）。
    /// 静音键管的是铃声和提示音，不该管视频音量——Apple Music 也一样。
    /// 「切后台继续出声」是另一件事，由 scenePhase 那边决定要不要暂停。
    /// 来电中断和拔耳机也挂在同一处，见 `PlayerAudioSession`。
    func applyAudioSessionPolicy() {
        PlayerAudioSession.shared.surface = surface
        PlayerAudioSession.shared.activate()
    }

    /// 离开播放器：退回默认类别，别让整个 App 一直占着播放位。
    func restoreAudioSessionAfterPlayer() {
        PlayerAudioSession.shared.surface = nil
        PlayerAudioSession.shared.restore()
    }

    func sceneMatchesPlayer(_ scene: UIScene?) -> Bool {
        guard let scene else { return false }
        if let playerScene = surface.engine?.playerScene {
            return scene === playerScene
        }
        return true
    }

    var isForegroundActive: Bool {
        if let scene = surface.engine?.playerScene {
            return scene.activationState == .foregroundActive
        }
        return sceneIsActive && UIApplication.shared.applicationState != .background
    }

    /// 屏幕常亮：只在「真的在播」且 App 在前台时开；暂停、缓冲、播完、退后台、离开播放器全部恢复默认，
    /// 免得暂停一晚上屏幕还亮着。锁手势不影响——那时内核照样在播，就照样常亮。
    func updateIdleTimer() {
        let active = isForegroundActive
        let keepAwake = surface.isPlaying && active
        if UIApplication.shared.isIdleTimerDisabled != keepAwake {
            UIApplication.shared.isIdleTimerDisabled = keepAwake
            KazumiLogBuffer.player("屏幕常亮: keepAwake=\(keepAwake) (isPlaying=\(surface.isPlaying), active=\(active))")
        }
    }

    /// 按「控制栏消失时间」设置重新计时；不能隐藏时 `.task(id:)` 会直接返回。
    func scheduleControlsHide() {
        menu.hideGeneration &+= 1
    }

    func showControls() {
        if !controls.controlsVisible {
            withAnimation(.easeOut(duration: 0.2)) {
                controls.controlsVisible = true
            }
        }
        scheduleControlsHide()
    }

    /// 任何一次控件交互都算「有操作」，重新计时。
    func noteInteraction() {
        showControls()
    }

}
