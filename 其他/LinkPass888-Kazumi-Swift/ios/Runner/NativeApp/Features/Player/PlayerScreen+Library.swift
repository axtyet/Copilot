//
//  PlayerScreen+Library.swift
//  Kazumi
//
//  从 PlayerScreen.swift 机械搬移：收藏、定时关闭、弹幕
//  来源、菜单与选集面板开关、倍速与拖动进度。
//

import AVFoundation
import AVKit
import MediaPlayer
import SwiftUI
import UIKit

extension PlayerScreen {
    /// 顶栏那颗的符号＝当前状态（Colo 3984）。
    var collectSymbolName: String {
        switch currentCollectType {
        case .none: "plus"
        case .watching: "heart.fill"
        case .wish: "star.fill"
        case .onHold: "hourglass"
        case .watched: "checkmark"
        case .dropped: "heart.slash.fill"
        }
    }

    /// 这部番现在的收藏状态（收藏库里没有就是未收藏）。
    var currentCollectType: CollectType {
        CollectType(rawValue: environment.library.entry(for: bangumiID)?.type ?? 0) ?? .none
    }

    /// 改收藏状态：本地先改，画面立刻跟上；「自动同步追番」开着时再把这次改动
    /// 放到后台推给 Bangumi，推失败就把本地改回原样，并给出和以前一样的失败提示。
    func applyCollectType(_ type: CollectType) {
        let previousType = currentCollectType
        guard type != previousType else { return }
        noteInteraction()
        let syncEnabled = settings.bangumiSyncEnable
        let showToast = settings.bangumiImmediateSyncToastEnable
        Task {
            // 先落本地。收藏库里没有这部番时，要先把条目建出来才谈得上改状态。
            if environment.library.entry(for: bangumiID) == nil, type != .none {
                guard await addToLibrary(type) else {
                    // 拿不到番剧信息就不假装加过（跟同步失败同一条口径）。
                    surface.toastMessage = String(localized: "拿不到番剧信息，没能加入收藏")
                    return
                }
            } else {
                applyLocalCollect(type)
            }
            if syncEnabled, type != .none {
                let pushed = await environment.bangumiSync.pushCollectible(
                    bangumiID: bangumiID,
                    type: type
                )
                guard pushed else {
                    let reason = environment.bangumiSync.lastError ?? String(localized: "网络或服务异常")
                    applyLocalCollect(previousType)
                    surface.toastMessage = String(localized: "同步到 Bangumi 失败（\(reason)），已取消本次状态修改")
                    return
                }
            }
            if syncEnabled, type == .none {
                surface.toastMessage = String(localized: "Bangumi 不支持在 App 内取消追番，请到网站删除")
            }
            if syncEnabled, showToast, type != .none {
                surface.toastMessage = "已同步到 Bangumi"
            }
            // 收藏状态那句只走 HUD 那条线（LP 4668）；顶部那条只留给同步进度 / 结果。
            // 两处都写就会弹两次（LP 4742）。
            surface.hudToastMessage = type == .none ? String(localized: "已取消追番") : String(localized: "已标为\(String(describing: type.title))")
        }
    }

    /// 只改本地收藏库里的状态，并同步时间表。
    func applyLocalCollect(_ type: CollectType) {
        if var entry = environment.library.entry(for: bangumiID) {
            entry.type = type.rawValue
            entry.updatedAt = Date()
            environment.library.upsert(entry)
        } else if type != .none {
            // 本来就没收藏、要改成的也不是未追：交给 addToLibrary 建条目。
            return
        }
        if type == .none {
            environment.library.remove(bangumiID: bangumiID)
            BangumiTimelineStore.shared.dropIfNotWatching(bangumiID, collectType: .none)
        }
    }

    /// 收藏库里还没有这部番时，从播放器把它加进去。
    ///
    /// 播放器手上只有番剧 ID（名字、封面都在来源那边），所以缺的字段向 Bangumi 取一次，
    /// 字段跟详情页 `applyCollect(_:_:)` 建条目那一套完全一致——两处加的必须是同一种条目。
    func addToLibrary(_ type: CollectType) async -> Bool {
        guard let item = await BangumiAPI.info(id: bangumiID) else { return false }
        environment.library.upsert(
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
                // 收藏库总集数按 Bangumi 本篇话数存（OP/ED 不算），不用来源集数列表的条数；
                // 话数未知（0）时才退回来源条数，至少留个总数。
                totalEpisodes: item.eps > 0 ? item.eps : (controller?.episodes.count ?? 0),
                currentEpisode: controller?.currentEpisode ?? 0,
                addedAt: Date(),
                updatedAt: Date()
            )
        )
        BangumiTimelineStore.shared.dropIfNotWatching(bangumiID, collectType: type)
        return true
    }

    /// 到点暂停并退出播放页（LP 2026-12-12 改定案，不退出 App）。
    /// 定时器是一次性的 Task，改定或取消都要把上一个收掉。
    ///
    /// 会话判定：定时器属于定它那次播放会话。它捕获的是本页实例的
    /// menu 模型（每个播放页一份）与世代号，到点先核对世代号还是
    /// 当前这轮、且本页实例还在屏上（onAppear/onDisappear 维护
    /// isPlayerScreenOnScreen），两样都对才暂停并 dismiss。已经
    /// 手动退回详情/首页、被别的页面盖住、或重新进了另一个播放页
    /// 时，旧定时器到点只清自己的状态，不动当前页面——新播放页是
    /// 另一份 menu，它的标志与世代号都与旧定时器无关。
    ///
    /// 退出走与手动返回同一条路：pause 后 dismiss，历史落盘、
    /// 弹幕与 Syncplay 断开、PiP 拆卸、方向锁释放、控制层状态
    /// 清理全在 onDisappear 里照常跑，这里不重复写进度，也不拿
    /// 旧位置盖新进度。后台音频播放中到点同样成立：进程还在跑，
    /// 睡眠到点照常暂停并 pop，回前台停在详情页。
    func startSleepTimer(minutes: Int) {
        noteInteraction()
        menu.sleepTimerTask?.cancel()
        let seconds = Double(minutes * 60)
        menu.sleepTimerGeneration &+= 1
        let generation = menu.sleepTimerGeneration
        menu.sleepTimerEnd = Date().addingTimeInterval(seconds)
        menu.sleepTimerChosenMinutes = minutes
        let menu = menu
        let surface = surface
        let dismiss = dismiss
        menu.sleepTimerTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled, menu.sleepTimerGeneration == generation else { return }
            menu.sleepTimerEnd = nil
            menu.sleepTimerChosenMinutes = nil
            menu.sleepTimerTask = nil
            // 本页实例已不在屏上：只清状态，不误退当前页面。
            guard menu.isPlayerScreenOnScreen else { return }
            surface.pause()
            // 换源面板挂在根层、盖在播放页上时 onDisappear 不会来，
            // 标志仍为真；先把面板关掉等动画走完再退页，免得在
            // 面板底下 pop、面板回调还抓着已销毁的播放页。
            if SourceSheetCoordinator.shared.isPresented {
                SourceSheetCoordinator.shared.dismiss()
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled,
                      menu.sleepTimerGeneration == generation,
                      menu.isPlayerScreenOnScreen else { return }
            }
            // 弹幕输入/面板输入框可能还占着第一响应者，先收键盘
            // 再退页，免得键盘留在详情页上。
            UIApplication.shared.sendAction(
                #selector(UIResponder.resignFirstResponder),
                to: nil,
                from: nil,
                for: nil
            )
            dismiss()
        }
        surface.hudToastMessage = String(localized: "定时关闭：\(String(describing: minutes)) 分钟后暂停并退出播放页")
    }

    func cancelSleepTimer() {
        // 世代号先抬：万一取消与到点同拍，旧任务醒来也对不上号。
        menu.sleepTimerGeneration &+= 1
        menu.sleepTimerTask?.cancel()
        menu.sleepTimerTask = nil
        menu.sleepTimerEnd = nil
        menu.sleepTimerChosenMinutes = nil
    }

    /// 片头片尾跳过胶囊的右边距与底边距：
    /// 右缘紧贴右侧垂直居中的截图按钮热区左缘（`controlTrailingPadding + toolbarHitSize`，与相机图标留约 10pt 视觉间距），
    /// 彻底错开截图按钮所在的垂直列，既不重叠也不拉得过远。
    var skipPillTrailingInset: CGFloat {
        controlTrailingPadding + toolbarHitSize
    }

    var skipPillBottomInset: CGFloat {
        let usesWide = surfaceWidth >= 600 || (isFullscreen && !usesInlineFullscreen)
        let activeBarHeight = usesWide ? PlayerTransportMetrics.landscapeContentHeight : PlayerTransportMetrics.portraitHeight
        if controlsShown {
            return activeBarHeight + (isFullscreen ? fullscreenBottomPadding : 0) + 12
        }
        return (isFullscreen ? fullscreenBottomPadding : 16)
    }

    /// 当前这一集的媒体地址（解析出来才有）。
    var controllerURLString: String? {
        guard let text = controller?.playbackURL, !text.isEmpty else { return nil }
        return text
    }

    func handleDanmakuButton() {
        if danmaku.danmakuEnabled {
            danmaku.danmakuEnabled = false
            return
        }
        if controller?.danmakuStatus == .loading {
            surface.hudToastMessage = String(localized: "弹幕正在加载")
            return
        }
        if let comments = controller?.danmakuComments, !comments.isEmpty {
            danmaku.danmakuEnabled = true
            return
        }
        openSheet(.danmakuSource)
    }

    var danmakuInitialKeyword: String {
        let library = environment.library
        if let entry = library.entry(for: bangumiID), !entry.displayName.isEmpty {
            return entry.displayName
        }
        if let record = library.record(for: bangumiID), !record.bangumiName.isEmpty {
            return record.bangumiName
        }
        return source?.itemName ?? ""
    }

    func applyManualDanmaku(
        _ episode: DanmakuEpisode,
        animeID: Int,
        animeEpisodes: [DanmakuEpisode]
    ) async -> String? {
        guard let controller else {
            return String(localized: "播放器已关闭")
        }
        switch await controller.loadDanmaku(
            episodeID: episode.episodeID,
            animeID: animeID,
            animeEpisodes: animeEpisodes
        ) {
        case .loaded:
            danmaku.danmakuEnabled = true
            return nil
        case .empty:
            return nil
        case .failed(let message):
            danmaku.danmakuEnabled = false
            return message
        }
    }

    func pinControlsWhileMenuOpen() {
        showControls()
        menu.menuOpen = true
        menu.probeSawMenu = false
        menu.menuOpenedAt = Date()
        menu.probeLastSeen = Date()
        menu.hideGeneration &+= 1
    }

    func closeMenu() {
        menu.menuOpen = false
        menu.probeSawMenu = false
    }

    // MARK: - 播放条

    /// 桌面端（Mac Catalyst 或检测到外接指针设备）展示独立静音与音量滑块（§8）。
    var showsDesktopVolume: Bool {
        #if targetEnvironment(macCatalyst)
        return true
        #else
        return pointer.hasDetectedPointer
        #endif
    }

    /// 宽栏底栏是否内联展示超分按钮：桌面端全屏且宽度 `< 720pt` 时收进「更多」，严守底栏单行 `≤ 8` 项与 `600pt` 下弹幕框净宽 `≥ 180pt`（§6 F1）。
    var showsInlineSuperResolution: Bool {
        guard surfaceWidth >= 600 || (isFullscreen && !usesInlineFullscreen) else { return false }
        if showsDesktopVolume && isFullscreen && surfaceWidth > 0 && surfaceWidth < 720 {
            return false
        }
        return true
    }

    func openEpisodesPanel() {
        showControls()
        pinControlsWhileMenuOpen()
        withAnimation(.easeOut(duration: 0.12)) {
            episodes.showsEpisodesPanel = true
        }
    }

    func closeEpisodesPanel() {
        withAnimation(.easeOut(duration: 0.12)) {
            episodes.showsEpisodesPanel = false
        }
        closeMenu()
    }

    func applySpeed(_ rate: Float) {
        playback.playbackRate = rate
        surface.setPlaybackRate(rate)
        // 倍速指示跟长按倍速胶囊同一条线（画面 1/4 处），LP 4668。
        surface.hudToastMessage = PlaybackSpeed.label(Double(rate))
    }

    func onScrub(_ editing: Bool) {
        if editing {
            controls.scrubValue = surface.currentTime
            controls.isScrubbing = true
        } else {
            surface.seek(to: controls.scrubValue)
            controls.isScrubbing = false
        }
        PlayerHaptics.tap()
    }

    func timeText(_ value: Double) -> String {
        guard value.isFinite, value >= 0 else { return "00:00" }
        let total = Int(value)
        let hours = total / 3600
        let minutes = (total % 3600) / 60
        let seconds = total % 60
        if hours > 0 {
            return String(format: "%d:%02d:%02d", hours, minutes, seconds)
        }
        return String(format: "%02d:%02d", minutes, seconds)
    }

    // MARK: - 进度与续播

}
