//
//  PlayerScreen+Services.swift
//  Kazumi
//
//  从 PlayerScreen.swift 机械搬移：进度落盘与续播、
//  NowPlaying 与远程命令、HUD 闪现、系统音量、选集
//  切换与换源、指针悬停、硬件键盘。
//

import AVFoundation
import AVKit
import MediaPlayer
import SwiftUI
import UIKit

extension PlayerScreen {
    func persistProgress(_ controller: PlayerController) {
        persistWatchProgress(
            library: environment.library,
            privateMode: settings.privateMode,
            controller: controller,
            position: surface.currentTime,
            duration: surface.duration
        )
        // 「自动标记看过」的消费端：看到 90% 就在 Bangumi 上把这集标成看过。
        // 隐身模式不标 —— 用户按下隐身就是不想在服务器留下痕迹。
        guard !settings.privateMode else { return }
        environment.bangumiProgress.onPosition(
            subjectID: controller.bangumiID,
            episodeNumber: controller.currentEpisode,
            position: surface.currentTime,
            duration: surface.duration
        )
    }

    /// 进入播放器时按「自动跳转」设置恢复同一集的播放位置。
    /// 只有存的正是当前这一集才续播，换集不迁跳（保留现有行为）。
    func resumeIfNeeded(library: LibraryStore, controller: PlayerController) {
        guard settings.playResume else { return }
        // 按「这条规则 + 这部番」取记录，不是跨规则取最新那份（Fuck 4875）：
        // 详情页 / 推荐页是按这条规则算出集数和线路的，位置也得是这条规则记下的；
        // 拿最新那份一比规则名不一样就整个 bail，这条源存的进度就用不上了。
        // 没带源进来时（历史页进）记录本身就是那个源，按番剧号取。
        // 历史卡片进来时源还没重建，用卡片上带的那条规则名。
        let pluginName = controller.effectivePluginName
        let record = pluginName.isEmpty
            ? library.record(for: controller.bangumiID)
            : library.record(for: controller.bangumiID, pluginName: pluginName)
        guard let record else { return }
        guard record.episodeNumber == controller.currentEpisode else { return }
        guard record.progressSeconds > 1 else { return }
        // 存在结尾 5 秒内的一律当已看完，不续播（避免一进去就结束）。
        if record.durationSeconds > 0, record.progressSeconds >= record.durationSeconds - 5 {
            return
        }
        surface.pendingResumeTime = record.progressSeconds
    }

    // MARK: - 正在播放（控制中心 / 锁屏 / 灵动岛）

    /// 当前这一集在控制中心里叫什么、封面用哪张。
    /// 追番列表里有就用它，否则退到观看记录，再退到播放源里的条目名。
    func nowPlayingMeta(_ controller: PlayerController) -> (title: String, artwork: String) {
        let library = environment.library
        if let entry = library.entry(for: controller.bangumiID), !entry.displayName.isEmpty {
            return (entry.displayName, entry.imageURL)
        }
        if let record = library.record(for: controller.bangumiID), !record.bangumiName.isEmpty {
            return (record.bangumiName, record.imageURL)
        }
        if let name = controller.source?.itemName, !name.isEmpty {
            return (name, "")
        }
        return ("Kazumi", "")
    }

    /// 把这一集的剧名、集数、封面、进度交给系统。
    /// 系统拿它画控制中心和锁屏那张卡；灵动岛上 Apple Music 那个样子也由它决定。
    func syncNowPlaying() {
        guard let controller else { return }
        // 起播后再校一次音频会话：mpv 的音频输出会自己重设类别，
        // 一旦它盖成混音，系统就不会把我们当「正在播放」。
        // 注意这里**会写**：被盖成混音时要改类别，改不动就退一次会话再上，
        // 只在真的被盖掉时才发生，不是每次都写。
        PlayerAudioSession.shared.reapplyIfNeeded()
        // 还没拿到片源（时长 0）且没在播时不写：控制中心不该挂一张 00:00 的空卡片。
        guard surface.duration > 0 || surface.isPlaying else { return }
        // 「正在播放」这个位置是不是我们的？`isOtherAudioPlaying` 为 true 就说明
        // 会话还攥在别的 App 手里：卡能画出来，但点它不会回到这个 App
        // （LP 4976 第 2 条要查的就是这个）。只在变了的时候写，不每 2 秒刷一行。
        let otherAudioPlaying = AVAudioSession.sharedInstance().isOtherAudioPlaying
        if lastOtherAudioPlaying != otherAudioPlaying {
            lastOtherAudioPlaying = otherAudioPlaying
            KazumiLogBuffer.player("音频会话：别的 App 占着=\(otherAudioPlaying ? "是" : "否")")
        }
        let meta = nowPlayingMeta(controller)
        NowPlayingCenter.shared.update(
            title: meta.title,
            episode: controller.currentEpisode,
            episodeTitle: nil,
            artworkURL: meta.artwork,
            duration: surface.duration,
            elapsed: surface.currentTime,
            isPlaying: surface.isPlaying,
            // 真实倍速（含长按的临时倍速）：系统按这个速率自己往前推进度，
            // 写 1.0 的话 2 倍速下偏差每秒涨 1 秒，纠偏写入会从每 2 秒变成每 1.5 秒。
            //
            // 卡住（缓冲）那几秒要归零：`isPlaying` 这时仍然是 true
            // （`MPVPlayerContainer` 里「没暂停却没走，意图还在就算在播」，界面靠
            // `isStalled` 转圈），不归零的话系统照倍速自己往前推，恢复后要等一次
            // 1.5 秒纠偏才拉回来，卡片上就是「跑快了再跳回去」（LP 4925 第 2 条）。
            // `isPlaying` 不动：它一 false，`playbackState` 跟着变 paused，
            // 卡片上那颗按钮也变了 —— 那不是我们要的。
            rate: surface.isStalled ? 0 : Double(surface.desiredRate),
            // 队列长度（LP 5038）：系统靠「第几项 / 一共几项」把锁屏那两颗箭头
            // 当队列操作处理（main 经 audio_service 一直带着这个值）。
            episodeCount: controller.episodes.count
        )
    }

    /// 控制中心那几颗键接到画面上。只接一次；重复接会叠起来。
    func configureNowPlayingCommands() {
        let center = NowPlayingCenter.shared
        let surface = self.surface
        center.onPlay = { [surface] in surface.play() }
        center.onPause = { [surface] in surface.pause() }
        center.onSeek = { [surface] position in
            surface.pendingResumeTime = nil
            surface.seek(to: position)
        }
        // 上一集 / 下一集**不在这里接**（LP 5033 / 5042）。
        //
        // 这个方法跑在 `.task` 里，启动那一瞬 `controller` 还是 nil（`bootstrapPlaybackIfNeeded`
        // 之后才创建）。`[weak controller]` 抓到的是「当时这个值」——nil，而且永远是 nil：
        // 真机日志里就是「遥控：收到下一集」紧接着「遥控：下一集拿不到播放控制器/集列表」，
        // 点几次都是这两行。播放/暂停那几颗用的是 `surface`，它从页面一出生就在，所以它们好使。
        // 接在 `controller = created` 之后（`bindEpisodeRemoteCommands`）。
        // 盒子接好就把指令注册上（Fuck 4881）：注册原来只在 `update()` 里发生，
        // 而 `update()` 被 `syncNowPlaying()` 的 `duration > 0 || isPlaying` 挡着——
        // 播放页刚打开、还没起播那一段，那几颗键是没注册的。
        center.configureRemoteCommands()
    }

    /// 上一集 / 下一集：**必须在 `controller` 创建之后接**（LP 5042）。
    /// 那时候 `created` 是个实打实的强引用，弱捕获才拿得到东西。
    func bindEpisodeRemoteCommands(_ controller: PlayerController) {
        let center = NowPlayingCenter.shared
        let surface = self.surface
        center.onNext = { [weak controller, surface] in
            guard let controller else {
                KazumiLogBuffer.player("遥控：下一集播放控制器已经没了")
                return
            }
            guard !controller.episodes.isEmpty else {
                KazumiLogBuffer.player("遥控：下一集集列表还是空的")
                return
            }
            guard controller.currentEpisode < controller.episodes.count else {
                KazumiLogBuffer.player("遥控：已经是最后一集（\(controller.currentEpisode)/\(controller.episodes.count)）")
                return
            }
            KazumiLogBuffer.player("遥控：切到第 \(controller.currentEpisode + 1) 集")
            surface.prepareForNewEpisode()
            let target = controller.currentEpisode + 1
            Task { await controller.selectEpisode(target) }
        }
        center.onPrevious = { [weak controller, surface] in
            guard let controller else {
                KazumiLogBuffer.player("遥控：上一集播放控制器已经没了")
                return
            }
            guard !controller.episodes.isEmpty else {
                KazumiLogBuffer.player("遥控：上一集集列表还是空的")
                return
            }
            guard controller.currentEpisode > 1 else {
                KazumiLogBuffer.player("遥控：已经是第一集")
                return
            }
            KazumiLogBuffer.player("遥控：切回第 \(controller.currentEpisode - 1) 集")
            surface.prepareForNewEpisode()
            let target = controller.currentEpisode - 1
            Task { await controller.selectEpisode(target) }
        }
    }

    // MARK: - 上一集 / 下一集

    func previousEpisode() {
        guard let controller else { return }
        // 章节还没抓回来时不报「已经是第一集」，否则正常加载会被误报成边界。
        guard !controller.episodes.isEmpty else { return }
        guard controller.currentEpisode > 1 else {
            surface.toastMessage = String(localized: "已经是第一集")
            return
        }
        persistProgress(controller)
        surface.prepareForNewEpisode()
        let target = controller.currentEpisode - 1
        Task { await controller.selectEpisode(target) }
    }

    func nextEpisode() {
        guard let controller else { return }
        guard !controller.episodes.isEmpty else { return }
        guard controller.currentEpisode < controller.episodes.count else {
            surface.toastMessage = "已经是最新一集"
            return
        }
        persistProgress(controller)
        surface.prepareForNewEpisode()
        let target = controller.currentEpisode + 1
        Task { await controller.selectEpisode(target) }
    }

    // MARK: - 提示

    /// 双击两侧：闪一下秒数。
    func flashSeekHUD(_ seconds: Int) {
        withAnimation(.easeOut(duration: 0.2)) {
            gesture.gestureHUD = nil
            gesture.playPauseHUD = nil
            gesture.seekHUD = seconds
        }
        scheduleHUDHide(after: 1.2)
    }

    /// 双击中间：把刚切过去的状态画出来。暂停着就一直留着，播起来才淡出。
    /// 符号跟左下角那颗按钮读同一个状态：在播画 pause.fill、暂停画 play.fill，
    /// 两处不一致就是这里写反了（LP 2174）。
    ///
    /// 符号不动，文字翻过来（LP 2026-10-29 4800/4802）：三角那颗配「暂停」、
    /// 两条竖线那颗配「播放」。
    func flashPlayPauseHUD() {
        withAnimation(.easeOut(duration: 0.2)) {
            gesture.gestureHUD = nil
            gesture.seekHUD = nil
            gesture.playPauseHUD = surface.isPlaying ? "pause.fill" : "play.fill"
        }
        scheduleHUDHide()
    }

    /// 音量浮层**只有这一条路径**：手势竖滑和音量键都走这里，画的都是 `gestureOverlay`
    /// 同一条横条、同一个位置、同一份玻璃（LP 2026-11-06）。
    func showVolumeHUD(_ value: Double) {
        let clamped = max(0, min(1, value))
        // 记下来给自己去重：两个观察源会重复报同一个值。
        volume.lastShownVolume = clamped
        gesture.gestureHUD = GestureHUDValue(kind: .volume, value: clamped)
    }

    /// 音量键只当触发器：值直接读当前音量（按键已经把它写进去了），
    /// 画出跟手势一模一样的那条。自己写音量引起的回声不算按键。
    ///
    /// **两个来源都要挂**（LP 2026-11-08 第 3 条：加载 / 缓冲 / 暂停时按音量键不出浮层）：
    /// * `AVAudioSession.outputVolume`——出声时最准；
    /// * MPVolumeView 的滑杆——那几个阶段会话音量不一定报变化，系统却把按键记在
    ///   媒体音量上，滑杆会动。
    /// 所以这个监听挂在页面出现时就装，不与「有没有拿到播放地址」「在不在播」绑。
    func observeSystemVolume() {
        volume.volumeObserver?.invalidate()
        volume.volumeObserver = nil
        volume.volumeSliderObserver?.invalidate()
        volume.volumeSliderObserver = nil
        volume.lastShownVolume = -1
        volume.isObservingVolume = true
        volume.volumeObserver = AVAudioSession.sharedInstance().observe(\.outputVolume, options: [.new]) { session, _ in
            let value = Double(session.outputVolume)
            Task { @MainActor in self.publishVolumeHUD(value) }
        }
        observeVolumeSlider()
    }

    /// 滑杆可能晚一两拍才装进窗口（`SystemVolumeHost` 那边也会重试几次找），
    /// 这里自己补几拍：找到就挂 KVO，找不到就放弃（会话那条仍然在）。
    func observeVolumeSlider(attempt: Int = 0) {
        guard volume.isObservingVolume else { return }
        if let slider = PlayerVolumeControl.shared.sliderForKeys() {
            volume.volumeSliderObserver?.invalidate()
            volume.volumeSliderObserver = slider.observe(\.value, options: [.new]) { _, change in
                // 读 `change.newValue` 而不是滑杆：`UISlider.value` 是主线程隔离的，
                // 在 KVO 的 Sendable 闭包里直接读会报警告。
                guard let reported = change.newValue else { return }
                Task { @MainActor in self.publishVolumeHUD(Double(reported)) }
            }
            return
        }
        guard attempt < 8 else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled, self.volume.isObservingVolume else { return }
            self.observeVolumeSlider(attempt: attempt + 1)
        }
    }

    /// 一次音量变化画出来。同一个值重复到达（两个来源都报了）只画一次，
    /// 免得浮层被重排两遍、隐藏定时器互相顶掉。
    func publishVolumeHUD(_ value: Double) {
        guard !PlayerVolumeControl.shared.isWriting else { return }
        // 正在竖滑调音量：系统会把我们写进去的整步值回播一次，画出来会让横条
        // 从连续值跳成 1/16 的台阶。拖动期间一律不接回声（手势那条自己会画）。
        guard gesture.dragAxis != .volume else { return }
        let clamped = max(0, min(1, value))
        guard abs(clamped - volume.lastShownVolume) > 0.0001 else { return }
        showVolumeHUD(clamped)
        scheduleHUDHide()
    }

    /// 手指离开后淡出（默认 0.6 秒），0.2 秒 easeOut；三朵浮层共用这一个定时器。
    func scheduleHUDHide(after seconds: Double = 0.6) {
        gesture.hudHideDelay = seconds
        gesture.hudHideSerial &+= 1
    }

    // MARK: - 选集与评论

    /// 一行一集：集号在左，当前集打勾 + 主题色（不做「上次看到」推算）。
    func episodeRow(_ controller: PlayerController, index: Int) -> some View {
        let number = index + 1
        let isCurrent = number == controller.currentEpisode
        return HStack(spacing: 8) {
            Text(String(localized: "第 \(String(describing: number)) 集"))
                .font(.subheadline.monospacedDigit())
                .foregroundStyle(isCurrent ? Color.accentColor : Color.secondary)
            Spacer(minLength: 8)
            if isCurrent {
                Image(systemName: "checkmark")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Color.accentColor)
            }
        }
        .padding(.vertical, 11)
        .frame(maxWidth: .infinity, minHeight: 44)
        .contentShape(Rectangle())
    }

    func switchEpisode(to number: Int, controller: PlayerController) {
        // 点当前集是空操作（原版同样早退）；但上一次加载失败时允许重点重试。
        guard number != controller.currentEpisode || surface.errorMessage != nil else { return }
        persistProgress(controller)
        if commentsModel.commentEpisode != nil { commentsModel.commentEpisode = number }
        surface.prepareForNewEpisode()
        Task { await controller.selectEpisode(number) }
    }

    // MARK: - 选源面板与桌面端键鼠交互（§6 / §8）

    /// 从播放页内打开完整多规则选源面板，点选新源后就地切换不断栈（§6 F3）。
    func presentSourceSwitcherSheet(_ controller: PlayerController, fallbackTitle: String) {
        guard environment.router.pendingExternalLink == nil else { return }
        SheetTiming.begin()
        let infoController: InfoController
        if let existing = menu.playerSourceController, existing.item.id == bangumiID {
            infoController = existing
        } else if let shared = SourceSheetCoordinator.shared.cachedController(for: bangumiID) {
            menu.playerSourceController = shared
            infoController = shared
        } else {
            let entry = environment.library.entry(for: bangumiID)
            let item = BangumiSubjectCache.shared.item(for: bangumiID)
                ?? BangumiItem(
                    id: bangumiID,
                    name: entry?.name ?? fallbackTitle,
                    nameCn: entry?.nameCn ?? fallbackTitle
                )
            let created = InfoController(item: item, plugins: environment.plugins)
            if let cachedEpisodes = BangumiSubjectCache.shared.memoryEpisodes(for: bangumiID),
               created.episodes.isEmpty {
                created.replaceEpisodes(cachedEpisodes)
            }
            SourceSheetCoordinator.shared.cacheController(created)
            menu.playerSourceController = created
            infoController = created
        }

        SourceSheetCoordinator.shared.present(
            controller: infoController,
            onPlay: { pluginName, result in
                SourceSheetCoordinator.shared.dismiss()
                persistProgress(controller)
                episodes.downloadSelection.removeAll()
                surface.prepareForNewEpisode()
                let point = environment.library.resumePoint(for: bangumiID, pluginName: pluginName)
                let newSource = PlaybackSource(
                    pluginName: pluginName,
                    itemName: result.name,
                    detailURL: result.src,
                    directMediaURL: MediaUtility.isMediaURL(result.src) ? result.src : nil
                )
                Task {
                    await controller.switchSource(newSource, preferredRoad: point?.road)
                }
            },
            onOpenRuleShop: {
                menu.openRuleShopAfterSourceSheet = true
                SourceSheetCoordinator.shared.dismiss()
            }
        )
    }

    /// 指针在播放画面内悬浮移动唤醒控制栏；播放中指针静止满 `2.5s` 自动隐藏控制栏并隐藏光标（§8）。
    func handleSurfaceHover(_ phase: HoverPhase) {
        switch phase {
        case .active(let location):
            if !pointer.hasDetectedPointer {
                pointer.hasDetectedPointer = true
            }
            if let last = pointer.lastHoverLocation,
               hypot(location.x - last.x, location.y - last.y) < 1.0 {
                return
            }
            pointer.lastHoverLocation = location
            pointer.pointerCursorHidden = false
            if !feedback.isLocked {
                showControls()
            }
            pointer.pointerIdleHideArmed = true
            pointer.pointerIdleHideSerial &+= 1
        case .ended:
            pointer.lastHoverLocation = nil
            pointer.pointerCursorHidden = false
            pointer.pointerIdleHideArmed = false
            pointer.pointerIdleHideSerial &+= 1
        }
    }

    /// 当前有效音量（0…1）：Mac Catalyst 走 mpv 内核音量，iOS 优先读系统滑杆并回退内核音量。
    var currentEffectiveVolume: Double {
        #if targetEnvironment(macCatalyst)
        return surface.isMuted ? 0 : surface.volume
        #else
        if PlayerVolumeControl.shared.sliderForKeys() != nil {
            return surface.isMuted ? 0 : PlayerVolumeControl.shared.current
        }
        return surface.isMuted ? 0 : surface.volume
        #endif
    }

    func adjustPlayerVolume(to rawValue: Double) {
        let clamped = min(max(rawValue, 0), 1)
        #if targetEnvironment(macCatalyst)
        surface.setVolume(clamped)
        #else
        if PlayerVolumeControl.shared.sliderForKeys() != nil {
            if surface.isMuted, clamped > 0.001 {
                surface.setMuted(false)
            }
            PlayerVolumeControl.shared.set(clamped)
        } else {
            surface.setVolume(clamped)
        }
        #endif
        showVolumeHUD(clamped)
    }

    func stepPlayerVolume(by delta: Double) {
        let base = surface.isMuted ? 0 : currentEffectiveVolume
        let target = min(max(base + delta, 0), 1)
        adjustPlayerVolume(to: target)
        scheduleHUDHide()
        noteInteraction()
    }

    func togglePlayerMute() {
        surface.toggleMute()
        let display = surface.isMuted ? 0 : currentEffectiveVolume
        showVolumeHUD(display)
        scheduleHUDHide()
    }

    /// 硬件键盘快捷键（§8 H2）：弹幕输入框未聚焦且无模态弹窗时生效。
    func handlePlayerKeyPress(_ press: KeyPress) -> KeyPress.Result {
        guard !danmakuFieldFocused,
              !controls.isEditingSkipSeconds,
              menu.activeSheet == nil,
              !SourceSheetCoordinator.shared.isPresented
        else {
            return .ignored
        }

        if press.key == .escape {
            if episodes.showsEpisodesPanel {
                closeEpisodesPanel()
                return .handled
            }
            if isFullscreen {
                exitFullscreen()
                return .handled
            }
            return .ignored
        }

        guard !feedback.isLocked else { return .ignored }

        switch press.key {
        case .space:
            surface.togglePlay()
            flashPlayPauseHUD()
            showControlsBriefly()
            return .handled
        case .leftArrow:
            guard controller?.playbackURL != nil else { return .ignored }
            surface.seek(to: max(0, surface.currentTime - 5))
            flashSeekHUD(-5)
            showControlsBriefly()
            return .handled
        case .rightArrow:
            guard controller?.playbackURL != nil else { return .ignored }
            surface.skipForward(seconds: 5)
            flashSeekHUD(5)
            showControlsBriefly()
            return .handled
        case .upArrow:
            stepPlayerVolume(by: 0.05)
            return .handled
        case .downArrow:
            stepPlayerVolume(by: -0.05)
            return .handled
        default:
            return .ignored
        }
    }
}
