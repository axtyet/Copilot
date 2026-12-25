//
//  PlayerScreen+Observers.swift
//  Kazumi
//
//  从 PlayerScreen.swift 机械搬移：分段修饰符链（定时收回、
//  指针、桌面输入、内容、播放节拍、生命周期）与生命周期日志。
//  分段顺序与 .task(id:) 时序一行未改。
//

import AVFoundation
import AVKit
import MediaPlayer
import SwiftUI
import UIKit

extension PlayerScreen {
    /// 第五段修饰符：画面反馈与手势浮层的定时收回，全部 `.task(id:)`
    /// 按模型里的重排序号重排，离开页面系统自动取消，不再手写存 Task。
    var timedFeedbackObservers: some View {
        timedPointerObservers
        .task(id: feedback.unlockAffordanceSerial) {
            guard feedback.unlockAffordanceShown else { return }
            try? await Task.sleep(for: .seconds(Self.briefControlsDuration))
            guard !Task.isCancelled, feedback.unlockAffordanceShown else { return }
            withAnimation(.easeOut(duration: 0.2)) { feedback.unlockAffordanceShown = false }
        }
        .task(id: feedback.screenshotFlashSerial) {
            guard feedback.screenshotFlashSerial > 0 else { return }
            try? await Task.sleep(for: .seconds(0.6))
            guard !Task.isCancelled else { return }
            feedback.screenshotFlash = 0
        }
        .task(id: feedback.superResolutionHUDSerial) {
            guard feedback.superResolutionHUD != nil else { return }
            try? await Task.sleep(for: .seconds(1.4))
            guard !Task.isCancelled, feedback.superResolutionHUD != nil else { return }
            withAnimation(.easeOut(duration: 0.2)) { feedback.superResolutionHUD = nil }
        }
        .task(id: gesture.hudHideSerial) {
            guard gesture.hudHideSerial > 0 else { return }
            try? await Task.sleep(for: .seconds(gesture.hudHideDelay))
            guard !Task.isCancelled else { return }
            let keepsPausedIndicator = gesture.playPauseHUD != nil && !surface.isPlaying
            withAnimation(.easeOut(duration: 0.2)) {
                gesture.gestureHUD = nil
                gesture.seekHUD = nil
                if !keepsPausedIndicator { gesture.playPauseHUD = nil }
            }
        }
        .task(id: gesture.surfacePressSerial) {
            guard gesture.surfacePressArmed else { return }
            try? await Task.sleep(for: .milliseconds(400))
            guard !Task.isCancelled, gesture.surfacePressArmed else { return }
            gesture.lastLongPressAt = Date()
            beginTemporarySpeed()
        }
    }

    /// 第六段修饰符：指针静止隐藏、音量悬浮收起、转回竖屏退全屏防抖。
    var timedPointerObservers: some View {
        desktopInputObservers
        .task(id: pointer.pointerIdleHideSerial) {
            guard pointer.pointerIdleHideArmed else { return }
            try? await Task.sleep(for: .milliseconds(2500))
            guard !Task.isCancelled, pointer.pointerIdleHideArmed, canHideControls else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                controls.controlsVisible = false
            }
            #if targetEnvironment(macCatalyst)
            pointer.pointerCursorHidden = true
            #endif
        }
        .task(id: pointer.volumeHoverDismissSerial) {
            guard pointer.volumeHoverDismissArmed else { return }
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, pointer.volumeHoverDismissArmed else { return }
            pointer.volumeHoverDismissArmed = false
            withAnimation(.easeOut(duration: 0.16)) {
                pointer.isHoveringVolumeControl = false
            }
        }
        .task(id: landscapeExitSerial) {
            guard landscapeExitArmed else { return }
            try? await Task.sleep(for: .milliseconds(120))
            guard !Task.isCancelled, landscapeExitArmed, isFullscreen, sawLandscape == false,
                  containerSize.width <= containerSize.height
            else { return }
            landscapeExitArmed = false
            exitFullscreen()
        }
    }

    /// 第四段修饰符：硬件键盘快捷键（`.onKeyPress`）与选源面板后续跳转（§6 / §8）。
    var desktopInputObservers: some View {
        screenLifecycleObservers
            .focusable(!danmakuFieldFocused && !controls.isEditingSkipSeconds && menu.activeSheet == nil)
            .focusEffectDisabled()
            .onKeyPress(phases: .down) { press in
                handlePlayerKeyPress(press)
            }
            .onChange(of: SourceSheetCoordinator.shared.isPresented) { _, presented in
                if !presented, menu.openRuleShopAfterSourceSheet {
                    menu.openRuleShopAfterSourceSheet = false
                    environment.router.push(.pluginShop)
                }
            }
    }

    /// 第一段修饰符：提示气泡、全屏、播放状态、进度条。
    ///
    /// 这一串拆成几段，是因为整条链放在一个表达式里，编译器的类型检查会超时
    /// （「unable to type-check this expression in reasonable time」）。
    var contentObservers: some View {
        scaffoldChrome
        // 竖屏侧滑返回：导航栏藏了之后系统的手势会失效，这里把它接回来（全屏时不认）。

        .animation(.easeOut(duration: 0.2), value: surface.toastMessage)
        .animation(.easeOut(duration: 0.2), value: surface.hudToastMessage)
        // 弹幕拉不到的时候说一句原因（Ato：对不上号 / 接口失败要说，
        // 「这集本来就没弹幕」是正常情况，安静地不显示）。
        // 「看到 90% 自动标为看过」成了也说一句，跟倍速/收藏同一处（1/4 那条线）。
        //
        // 文案永远是同一句「已标记本集看过」：以前服务端只存这句字符串，连标两集
        // 值没变，`onChange` 就不再触发——只有第一集有提示，后面全没有，
        // 而 Bangumi 上其实每集都标上了（LP 2026-11-08）。服务端现在带序号，
        // 这里再抬一次 `gesture.hudToastSerial`，让同一句也能把 2 秒重新计时。
        .onChange(of: environment.bangumiProgress.markedNotice) { _, notice in
            guard let notice else { return }
            gesture.hudToastSerial &+= 1
            surface.hudToastMessage = notice.message
            environment.bangumiProgress.clearMarkedNotice()
        }
        .onChange(of: environment.bangumiProgress.failureNotice) { _, notice in
            guard let notice else { return }
            gesture.hudToastSerial &+= 1
            surface.hudToastMessage = notice.message
            environment.bangumiProgress.clearFailureNotice()
        }
        // 下载失败说一句带原因的（LP 5115）：格子上不再挂红点，改成弹一下。
        .onChange(of: environment.downloads.failureNotice) { _, message in
            guard let message, !message.isEmpty else { return }
            surface.hudToastMessage = message
            environment.downloads.failureNotice = nil
        }
        // 进页面 / 切线路把剧集列表重新拉一遍时，上一轮的失败痕迹一并清掉，
        // 格子回到「没下过」（LP 5115）。
        .onChange(of: controller?.currentEpisode) { _, _ in
            gesture.playPauseHUD = nil
            if let controller {
                environment.downloads.clearFailures(recordKey: PlayerEpisodesPane.downloadRecordKey(controller))
            }
        }
        .onChange(of: controller?.danmakuMessage) { _, message in
            if let message, !message.isEmpty {
                // 放画面 1/4 那条线上（LP 4773），跟倍速/收藏/定时关闭同一个位置。
                surface.hudToastMessage = message
            }
        }
        .onChange(of: SyncplayManager.shared.lastToast) { _, toast in
            if let toast, !toast.isEmpty {
                surface.hudToastMessage = toast
            }
        }
        .onChange(of: menu.activeSheet) { previousSheet, sheet in
            // 弹窗关闭（面板点外/关闭按钮、程序化置 nil
            // 都走这里）：只恢复控制层自动隐藏计时。打开弹幕设置/弹幕
            // 检索不再自动暂停、关闭也不自动恢复（LP 2026-12-11）。
            if previousSheet != nil, sheet == nil {
                scheduleControlsHide()
            }
        }
        .onChange(of: controller?.danmakuStatus) { _, status in
            switch status {
            case .unavailable, .failed:
                danmaku.danmakuEnabled = false
            case .idle, .loading, .ready, .empty, nil:
                break
            }
        }
        // 退出全屏时把选集窗口收掉：它只属于横屏，留着会压在竖屏的选集区上。
        // 这里不立即重建视频输出，理由同上 onChange(of: proxy.size)：
        // 进全屏的钉住重建在 toggleFullscreen 里，退出走容器去抖只重建
        // 一次，这里立即调用只会绕过去抖、转屏途中多建几次。
        .onChange(of: isFullscreen) { _, fullscreen in
            if !fullscreen, episodes.showsEpisodesPanel {
                closeEpisodesPanel()
            }
        }
        .onChange(of: controller?.phase) { _, phase in
            if phase == .ready {
                scheduleControlsHide()
                SourceSheetCoordinator.shared.clearFailedReturnToSources()
            } else if case .failed = phase {
                SourceSheetCoordinator.shared.markFailedReturnToSources(bangumiID: bangumiID)
            }
        }
        .onChange(of: surface.errorMessage) { _, error in
            if error != nil {
                SourceSheetCoordinator.shared.markFailedReturnToSources(bangumiID: bangumiID)
            }
        }
        .onChange(of: surface.isPlaying) { _, playing in
            // 无论播放还是暂停均跟随全局倒计时隐藏控制栏；状态切换时若控制栏可见则重算倒计时。
            updateIdleTimer()
            if controls.controlsVisible {
                scheduleControlsHide()
            }
            pictureInPicture?.setPlaying(playing)
            // 用户亲手按的暂停不归「回前台自动播放」管。
            if playing {
                // 切后台那一拍我们刚 pause()，内核还会有一两个快照报「还在走」，
                // 那不是用户的意思：只有在前台真的播起来，才算「用户亲手按的暂停」
                // 作废。不然这一拍会把 pausedByBackground 洗掉，回前台就不续播了。
                if isForegroundActive { pausedByBackground = false }
                // 起播那一刻立即写一次：不然要等到下一个 2 秒节拍，
                // 万一这期间出事，控制中心一次都没写出去过。
                syncNowPlaying()
            }
        }
        .onChange(of: controls.isScrubbing) { _, scrubbing in
            if scrubbing {
                showControls()
            } else {
                scheduleControlsHide()
            }
        }
    }

    /// 第二段修饰符：250ms 节拍、切前后台、画中画设置、快进秒数输入。
    var playbackObservers: some View {
        contentObservers
        // 片头片尾弹窗：跟播放内核同一个 250ms 节拍（快照泵就是这条节拍），
        // 位置 / 时长喂进去、seek 和切集请求接出来。时间轴只查一次，
        // 用户把 AniSkip 关了就把手上这份清掉。
        .task {
            // 控制中心那几颗键只接一次：接在画面上，它们才真能暂停、切集、拖进度。
            configureNowPlayingCommands()
            // 一进页面就把代理读一次：开关本来就开着的那次播放不靠别的时机。
            refreshProxy()
            // 节拍计数只活在这个循环里：写进 @State 会让整个播放页每 250ms
            // 重新求值一次，白白增加 SwiftUI 的 body 开销。
            var nowPlayingTick = 0
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                if let controller {
                    controller.maybeLoadSkipSegments(
                        duration: surface.duration,
                        enabled: settings.aniSkipLookup
                    )
                    skipPill.segments = settings.aniSkipLookup ? controller.skipSegments : .empty
                }
                skipPill.isPlaybackReady = surface.hasStartedPlayback
                skipPill.position = surface.currentTime
                skipPill.duration = surface.duration
                skipPill.isScrubbing = controls.isScrubbing
                skipPill.update()
                // 「正在播放」每 2 秒同步一次进度：只在状态变化时写的话，
                // 拖动进度、跨集以后控制中心那条进度会停在旧位置。
                nowPlayingTick += 1
                if nowPlayingTick % 8 == 0 {
                    syncNowPlaying()
                }
                if nowPlayingTick % 4 == 0 {
                    updateIdleTimer()
                }
                if let target = skipPill.consumeSeekTarget() {
                    surface.seek(to: target)
                }
            }
        }
        // 后台播放关着就退到后台即暂停；开着则让音频会话保持可播，
        // 熄屏 / 切出去继续出声（LP 清单「后台播放」，默认关）。
        // 具体做什么拆到下面两个方法里：这个闭包自己已经很长，再往里塞
        // 编译器的类型检查会超时（「unable to type-check in reasonable time」）。
        // 保留现有 UIScene 通知订阅和处理顺序。
        // 回调标记仅表示收到通知，不表明其触发来源。
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didEnterBackgroundNotification)) { notification in
            guard sceneMatchesPlayer(notification.object as? UIScene) else { return }
            sceneIsActive = false
            logLifecycleSnapshot("UIScene.didEnterBackgroundNotification.received", scene: notification.object as? UIScene)
            // 进后台 / 锁屏一律放弃常亮；回前台且还在播再重新判断。
            updateIdleTimer()
            // 记录通知回调时的音频会话和卡片字段，不据此推断卡片点击结果。
            PlayerAudioSession.shared.logSnapshot(String(localized: "切到后台"))
            handleBackground()
        }
        .onReceive(NotificationCenter.default.publisher(for: UIScene.didActivateNotification)) { notification in
            guard sceneMatchesPlayer(notification.object as? UIScene) else { return }
            sceneIsActive = true
            logLifecycleSnapshot("UIScene.didActivateNotification.received", scene: notification.object as? UIScene)
            updateIdleTimer()
            handleForeground()
            // 回前台重新读一次代理：用户可能刚把代理工具打开/关掉。
            refreshProxy()
        }
        // 手填的代理改了也要重读：开关或地址任何一个变了都算。
        .onChange(of: settings.proxyEnabled) { _, _ in
            refreshProxy()
        }
        .onChange(of: settings.proxyUrl) { _, _ in
            refreshProxy()
        }
        .onChange(of: settings.backgroundAutoPiP) { _, enabled in
            if enabled {
                makePictureInPictureController(settingsStore: settings)
            } else {
                pictureInPicture?.setAutomaticStartAllowed(false)
            }
        }
        .onChange(of: controls.isEditingSkipSeconds) { _, editing in
            if editing {
                showControls()
            } else {
                scheduleControlsHide()
            }
        }
    }

    /// 第三段修饰符：控制栏自动隐藏、启动、定期落进度、离开页面。
    var screenLifecycleObservers: some View {
        playbackObservers
        // 自动隐藏：用 `.task(id:)` 而不是自建 Task，离开页面时系统会自己取消。
        .task(id: menu.menuOpen) {
            guard menu.menuOpen else { return }
            // 看菜单还在不在：在就不收控制栏，收了就恢复自动隐藏。
            while !Task.isCancelled && menu.menuOpen {
                try? await Task.sleep(for: .milliseconds(300))
                if SystemMenuProbe.isPresented {
                    menu.probeSawMenu = true
                    menu.probeLastSeen = Date()
                } else if menu.probeSawMenu, Date().timeIntervalSince(menu.probeLastSeen) > 1.2 {
                    // 菜单已经收了：控制栏恢复自动隐藏。
                    menu.menuOpen = false
                    menu.probeSawMenu = false
                    scheduleControlsHide()
                } else if !menu.probeSawMenu, Date().timeIntervalSince(menu.menuOpenedAt) > 45 {
                    // 探测器没认出来（换过实现就不一定认得出），留个上限，别把控制栏钉死。
                    menu.menuOpen = false
                    scheduleControlsHide()
                }
            }
        }
        .task(id: menu.hideGeneration) {
            guard canHideControls else { return }
            let seconds = Double(settings.playerControllerLayerDisappearTime) / 1000
            var remaining = seconds
            var sawMenu = false
            while true {
                try? await Task.sleep(for: .seconds(remaining))
                guard !Task.isCancelled, canHideControls else { return }
                // 系统菜单（`Menu`）开着就停在原地：它不报开合，只能看它在不在。
                if SystemMenuProbe.isPresented {
                    sawMenu = true
                    remaining = 0.4
                    continue
                }
                if sawMenu {
                    // 菜单刚关掉：重新按设置全额起算，不是接着漏下的时间收。
                    sawMenu = false
                    remaining = seconds
                    continue
                }
                withAnimation(.easeOut(duration: 0.2)) {
                    controls.controlsVisible = false
                }
                return
            }
        }
        .task {
            await bootstrapPlaybackIfNeeded()
        }
        .task(id: bangumiID) {
            await bangumiInfo.load(id: bangumiID)
        }
        // 音量键监听跟画面有没有起播无关（LP 2026-11-08 第 3 条）：只要人还在播放页，
        // 按音量键就该出那条横条。单独一条 task 装，不挂在起播流程里——
        // 那条流程在解析阶段就返回了，晚装的监听要等下一集才有。
        .task {
            observeSystemVolume()
        }
        // 音量键到 0（再按减）/ 100（再按加）那两下系统不给任何信号：
        // 值没变，`AVAudioSession.outputVolume` 与 MPVolumeView 滑杆都不报，
        // 私有那条 `AVSystemController_...` 通知在本机也不发。公开 API 没有
        // 「按了但没变」的钩子，这条就此作罢（LP 2026-11-08：做不到就不做）。
        .task {
            // 播放期间定期落一次进度；退出与播完时还会各写一次。
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(12))
                guard !Task.isCancelled else { return }
                guard let controller else { continue }
                persistProgress(controller)
            }
        }
        .onAppear {
            // 定时关闭的会话判定靠这个标志：只有本页实例还在屏上，
            // 到点才许暂停并退出（见 startSleepTimer）。
            menu.isPlayerScreenOnScreen = true
        }
        .onDisappear {
            menu.isPlayerScreenOnScreen = false
            // 面板状态不许残留到下一次进页面：activeSheet 非 nil 会
            // 关掉侧滑返回、让呈现层和页面生命周期纠缠，退出重进
            // 可能叠出两个播放页（LP 2026-12-11 真机反馈）。
            menu.activeSheet = nil
            sheetClosing = false
            if isPlaybackFailed {
                SourceSheetCoordinator.shared.markFailedReturnToSources(bangumiID: bangumiID)
            }
            // A view lifecycle callback is not evidence of a deliberate return action.
            logLifecycleSnapshot("onDisappear.beforeCardClear")
            // 保留现有清理顺序。
            NowPlayingCenter.shared.clear()
            restoreAudioSessionAfterPlayer()
            volume.volumeObserver?.invalidate()
            volume.volumeObserver = nil
            volume.volumeSliderObserver?.invalidate()
            volume.volumeSliderObserver = nil
            volume.isObservingVolume = false
            pointer.pointerCursorHidden = false
            // 离开播放器：屏幕常亮无论如何都要还回去，不能带出这个页面。
            UIApplication.shared.isIdleTimerDisabled = false
            // 先摘掉结束回调，避免关闭播放器时的 finish 又被当成「播完」触发连播。
            surface.onFinish = nil
            surface.onPlaybackStarted = nil
            surface.onPlayStateBroadcast = nil
            SyncplayManager.shared.onRemotePlay = nil
            SyncplayManager.shared.onRemotePause = nil
            SyncplayManager.shared.onRemoteSeek = nil
            SyncplayManager.shared.disconnect()
            // 长按手势若被系统取消，松手回调不会来，退出时兜一次恢复。
            endTemporarySpeed()
            // 横屏直接离开时先明确请求竖屏；只放开方向集合不会触发旋转，
            // 开着系统竖屏锁时其它页面会继续停在横屏。
            // 但手机本来就横着拿时不用转：放开方向保持横屏即可，
            // 转了也会被设备方向拽回来（先竖后横的抖动）。
            isFullscreen = false
            sawLandscape = false
            if !usesInlineFullscreen, isWindowLandscape, needsPortraitOnExit {
                requestOrientation(.portrait, releaseAfterSuccess: true)
            } else {
                releaseOrientation()
            }
            if let controller { persistProgress(controller) }
            // 画中画先拆：它的取帧任务绑定当前 mpv 引擎，
            // 必须赶在 `surface.stop()` 之前取消。
            pictureInPicture?.teardown()
            pictureInPicture = nil
            surface.stop()
            controller?.stop()
        }
    }

    /// Read-only view state plus actual scene activation states, separate from sceneIsActive.
    func logLifecycleSnapshot(_ event: String, scene: UIScene? = nil, details: String = "") {
        let state = "player=\(diagnosticPlayerID) controllerPresent=\(controller != nil)"
            + " sceneIsActive=\(sceneIsActive) isPlaying=\(surface.isPlaying)"
            + " corePaused=\(surface.corePaused) coreIdle=\(surface.coreIdle)"
            + " isReady=\(surface.isReady) position=\(surface.currentTime) duration=\(surface.duration)"
            + " pausedByBackground=\(pausedByBackground) fullscreen=\(isFullscreen)"
        PlaybackLifecycleDiagnostics.log("PlayerScreen.\(event)", scene: scene,
                                         details: details.isEmpty ? state : "\(state) \(details)")
    }

}
