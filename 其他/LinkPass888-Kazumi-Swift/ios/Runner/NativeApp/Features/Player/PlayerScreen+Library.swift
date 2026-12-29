import AVFoundation
import AVKit
import MediaPlayer
import SwiftUI
import UIKit

extension PlayerScreen {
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

    var currentCollectType: CollectType {
        CollectType(rawValue: environment.library.entry(for: bangumiID)?.type ?? 0) ?? .none
    }

    func applyCollectType(_ type: CollectType) {
        let previousType = currentCollectType
        guard type != previousType else { return }
        noteInteraction()
        let syncEnabled = settings.bangumiSyncEnable
        let showToast = settings.bangumiImmediateSyncToastEnable
        Task {
            if environment.library.entry(for: bangumiID) == nil, type != .none {
                guard await addToLibrary(type) else {
                    showCollectToast(String(localized: "拿不到番剧信息，没能加入收藏"))
                    return
                }
            } else {
                applyLocalCollect(type)
            }
            let statusText = type == .none
                ? String(localized: "已取消追番")
                : String(localized: "已标为\(String(describing: type.title))")
            if syncEnabled, type != .none {
                let result = await environment.bangumiSync.pushCollectible(
                    bangumiID: bangumiID,
                    type: type,
                    revertingTo: previousType
                )
                switch result {
                case let .failed(reason, revertTo):
                    applyLocalCollect(revertTo ?? previousType)
                    showCollectToast(String(localized: "同步到 Bangumi 失败（\(reason)），已取消本次状态修改"))
                case let .uncertain(hint):
                    showCollectToast(hint)
                case .synced:
                    let syncText = String(localized: "已同步到 Bangumi")
                    showCollectToast(showToast ? "\(statusText) · \(syncText)" : statusText)
                case .superseded:
                    break
                }
            } else if syncEnabled, type == .none {
                let hint = String(localized: "Bangumi 不支持在 App 内取消追番，请到网站删除")
                showCollectToast("\(statusText) · \(hint)")
            } else {
                showCollectToast(statusText)
            }
        }
    }

    func showCollectToast(_ message: String) {
        gesture.hudToastSerial &+= 1
        surface.hudToastMessage = message
    }

    func applyLocalCollect(_ type: CollectType) {
        if var entry = environment.library.entry(for: bangumiID) {
            entry.type = type.rawValue
            entry.updatedAt = Date()
            environment.library.upsert(entry)
        } else if type != .none {
            return
        }
        if type == .none {
            environment.library.remove(bangumiID: bangumiID)
            BangumiTimelineStore.shared.dropIfNotWatching(bangumiID, collectType: .none)
        }
    }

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
                totalEpisodes: item.eps > 0 ? item.eps : (controller?.episodes.count ?? 0),
                currentEpisode: controller?.currentEpisode ?? 0,
                addedAt: Date(),
                updatedAt: Date()
            )
        )
        BangumiTimelineStore.shared.dropIfNotWatching(bangumiID, collectType: type)
        return true
    }

    func startSleepTimer(minutes: Int) {
        noteInteraction()
        PlayerSleepTimerStore.shared.start(minutes: minutes)
        surface.hudToastMessage = String(localized: "定时关闭：\(String(describing: minutes)) 分钟后暂停并退出播放页")
    }

    func cancelSleepTimer() {
        PlayerSleepTimerStore.shared.cancel()
    }

    func handleSleepTimerExpired() async {
        guard menu.isPlayerScreenOnScreen else { return }
        surface.pause()
        if SourceSheetCoordinator.shared.isPresented {
            SourceSheetCoordinator.shared.dismiss()
            try? await Task.sleep(for: .milliseconds(400))
            guard menu.isPlayerScreenOnScreen else { return }
        }
        UIApplication.shared.sendAction(
            #selector(UIResponder.resignFirstResponder),
            to: nil,
            from: nil,
            for: nil
        )
        dismiss()
    }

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

    var showsDesktopVolume: Bool {
        #if targetEnvironment(macCatalyst)
        return true
        #else
        return pointer.hasDetectedPointer
        #endif
    }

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
