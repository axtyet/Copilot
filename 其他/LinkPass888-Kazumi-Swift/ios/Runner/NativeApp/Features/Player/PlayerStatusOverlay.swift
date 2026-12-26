import SwiftUI

struct PlayerErrorOverlay: View {
    var message: String
    var controller: PlayerController
    var surface: PlayerSurfaceModel
    var onReturnToSources: () -> Void

    var body: some View {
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
        if case .failed(let message) = controller.phase, isFullscreen {
            return AnyView(
                PlayerErrorContent(message: message, controller: controller, surface: surface, onReturnToSources: onReturnToSources)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            )
        }
        return AnyView(PlayerLoadingCenterLine {
        VStack(spacing: 10) {
            switch controller.phase {
            case .idle, .searchingSource, .resolvingChapters, .parsingMedia:
                PlayerLoadingHUD(info: phaseTitle(controller.phase), reservesSpeedLine: false)
                if showsEpisodeLoadingLine(controller.phase) {
                    Text(String(localized: "正在加载第 \(String(describing: controller.currentEpisode)) 集"))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.7))
                }
                if controller.isEpisodeIncomplete {
                    Text("本集下载未完成，正在尝试在线播放")
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.85))
                }
            case .failed:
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

    private func showsEpisodeLoadingLine(_ phase: PlayerController.Phase) -> Bool {
        switch phase {
        case .idle, .resolvingChapters, .parsingMedia: true
        case .searchingSource, .ready, .failed: false
        }
    }

    private func showsLogLine(_ phase: PlayerController.Phase) -> Bool {
        phase != .searchingSource
    }
}
