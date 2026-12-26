import SwiftUI

struct PlayerEpisodesDrawer: View {
    var controller: PlayerController
    var episodes: PlayerEpisodePanelModel
    var surfaceWidth: CGFloat
    var isFullscreen: Bool
    var fullscreenBottomPadding: CGFloat
    var controlTrailingPadding: CGFloat
    var onSwitchEpisode: (Int) -> Void
    var onPersistProgress: () -> Void
    var onPrepareForNewEpisode: () -> Void
    var onDownloadsQueued: (Int) -> Void
    var onReturnToSources: () -> Void

    var body: some View {
        let available = max(surfaceWidth, 360)
        let panelWidth = min(available * 0.9, min(max(available / 3, 320), 420))
        let panelShape = RoundedRectangle(cornerRadius: 28, style: .continuous)
        return PlayerEpisodesPane(
            controller: controller,
            episodes: episodes,
            isFullscreen: isFullscreen,
            centersCurrentEpisode: true,
            onSwitchEpisode: onSwitchEpisode,
            onPersistProgress: onPersistProgress,
            onPrepareForNewEpisode: onPrepareForNewEpisode,
            onDownloadsQueued: onDownloadsQueued,
            onReturnToSources: onReturnToSources
        )
            .tint(KazumiPalette.accent(for: .dark))
            .environment(\.colorScheme, .dark)
            .preferredColorScheme(.dark)
            .frame(width: panelWidth)
            .frame(maxHeight: .infinity)
            .background {
                GlassBackdrop()
                    .clipShape(panelShape)
            }
            .clipShape(panelShape)
            .shadow(color: .black.opacity(0.32), radius: 18, y: 6)
            .padding(.top, isFullscreen ? fullscreenBottomPadding : 16)
            .padding(.bottom, isFullscreen ? fullscreenBottomPadding : 16)
            .padding(.trailing, isFullscreen ? controlTrailingPadding : 16)
    }
}
