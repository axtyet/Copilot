//
//  PlayerStatusOverlay.swift
//  Kazumi
//
//  从 PlayerScreen.swift 抽出：解析/加载状态浮层与播放失败浮层。
//  PlayerScreen 只传 controller、surface、全屏标志与返回选源回调；
//  版面、文案、重试与返回行为一行未改。
//

import SwiftUI

struct PlayerErrorOverlay: View {
    var message: String
    var controller: PlayerController
    var surface: PlayerSurfaceModel
    var onReturnToSources: () -> Void

    var body: some View {
        // 错误要整块居中（LP 5485：符号、文字、按钮原来都偏上）：
        // 1/4 那条线是给转圈的加载提示留的，出错时用它会显得没居中。
        ZStack {
            Color.black.opacity(0.55)
            PlayerErrorContent(message: message, controller: controller, surface: surface, onReturnToSources: onReturnToSources)
                .padding(.horizontal, 24)
        }
        .allowsHitTesting(true)
    }
}

struct PlayerErrorContent: View {
    var message: String
    var controller: PlayerController
    var surface: PlayerSurfaceModel
    var onReturnToSources: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 26, weight: .semibold))
                .foregroundStyle(.orange)
            Text(message)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.9))
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            HStack(spacing: 12) {
                Button("重新加载") {
                    surface.errorMessage = nil
                    Task { await controller.retry() }
                }
                .buttonStyle(.borderedProminent)
                .tint(KazumiPalette.accent(for: .dark))
                .foregroundStyle(KazumiPalette.onAccent(for: .dark))

                Button("返回选源") {
                    onReturnToSources()
                }
                .buttonStyle(.bordered)
            }
        }
    }
}

struct PlayerStatusOverlay: View {
    var controller: PlayerController
    var surface: PlayerSurfaceModel
    var isFullscreen: Bool
    var onReturnToSources: () -> Void

    var body: some View {
        // 全屏下的失败要能点（重新加载 / 看原因），所以放在 `PlayerLoadingCenterLine`
        // 外面——那一层是 `allowsHitTesting(false)` 的，只给纯提示用。
        if case .failed(let message) = controller.phase, isFullscreen {
            return AnyView(
                PlayerErrorContent(message: message, controller: controller, surface: surface, onReturnToSources: onReturnToSources)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            )
        }
        // 圈跟加载信息、集数一起从正中那条线往下排（LP 4913）。
        return AnyView(PlayerLoadingCenterLine {
        VStack(spacing: 10) {
            switch controller.phase {
            case .idle, .searchingSource, .resolvingChapters, .parsingMedia:
                // 解析阶段还没有 mpv，拿不到网速，所以只转圈（`bytesPerSecond` 默认 0）。
                PlayerLoadingHUD(info: phaseTitle(controller.phase), reservesSpeedLine: false)
                // 切集时先亮一下目标集数，代替原版的「正在加载${集标题}」
                // （原生这边只有 URL，没有集标题）。
                if showsEpisodeLoadingLine(controller.phase) {
                    Text(String(localized: "正在加载第 \(String(describing: controller.currentEpisode)) 集"))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))
                }
                // Camo 5208：本集还没下完、这轮要走在线解析，说一句。
                // 位置跟上面那行同处；起播成功或失败（phase 变化）就收。
                if controller.isEpisodeIncomplete {
                    Text("本集下载未完成，正在尝试在线播放")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.85))
                }
                // 原来这儿挂着内核日志的最后一行。LP 4810：屏蔽掉，
                // 画面上只留圈（+ 网速），日志照旧进 KazumiLogBuffer 给排查用。
            case .failed:
                // 失败提示不压在画面正中间：挪到下面「选集」那一块里
                // （平时列剧集的位置），跟页面一起推进来（LP 3286 / Colo 3287）。
                // 全屏那一份在上面单独处理（那一块不画）。
                EmptyView()
            case .ready:
                EmptyView()
            }
        }
        })
    }

    private func phaseTitle(_ phase: PlayerController.Phase) -> String {
        switch phase {
        case .idle: String(localized: "准备中…")
        case .searchingSource: String(localized: "正在查找播放源…")
        case .resolvingChapters: String(localized: "正在加载剧集列表…")
        case .parsingMedia: String(localized: "正在解析播放地址…")
        case .ready: ""
        case .failed: ""
        }
    }

    /// 「正在加载第 N 话」只在真正要播某一集时出现；查找播放源阶段还没定集数。
    private func showsEpisodeLoadingLine(_ phase: PlayerController.Phase) -> Bool {
        switch phase {
        case .idle, .resolvingChapters, .parsingMedia: true
        case .searchingSource, .ready, .failed: false
        }
    }

    /// 查找播放源阶段顶行已经是「正在查找播放源…」，不再叠一行同义的日志。
    private func showsLogLine(_ phase: PlayerController.Phase) -> Bool {
        phase != .searchingSource
    }
}
