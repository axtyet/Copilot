import SwiftUI

/// Unified HUD toast banner used across root notifications, site manager, and script toasts.
struct AppToastBanner: View {
    let message: String
    var lineLimit: Int = 6

    var body: some View {
        Text(message)
            .appChromeFont(size: 14, weight: .medium)
            .foregroundStyle(.white)
            .multilineTextAlignment(.center)
            .lineLimit(lineLimit)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .modifier(AppToastBackdrop())
            .appAnnounces(message)
    }
}

/// Toast 底：新版（hudMaterial == .ultraThin）统一走 appGlass，叠主题墨色；经典保持实色。
private struct AppToastBackdrop: ViewModifier {
    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: AppRadius.medium, style: .continuous)
        if AppSkinTokens.active.hudMaterial == .ultraThin {
            content.appGlass(
                in: shape,
                tint: AppPalette.hudBackground,
                fallback: AppPalette.hudBackground,
                opaqueFallback: AppPalette.hudBackground,
                tintOpacity: 0.6
            )
        } else {
            content.background(shape.fill(AppPalette.hudBackground))
        }
    }
}

private struct AppToastModifier: ViewModifier {
    let message: String?
    var bottomPadding: CGFloat = 28

    func body(content: Content) -> some View {
        content.overlay(alignment: .bottom) {
            if let message, !message.isEmpty {
                AppToastBanner(message: message)
                    .padding(.horizontal, AppSpacing.extraLarge)
                    .padding(.bottom, bottomPadding)
                    .allowsHitTesting(false)
                    .transition(.opacity.combined(with: .move(edge: .bottom)))
            }
        }
        .animation(AppMotion.standard, value: message)
    }
}

extension View {
    /// Presents a transient bottom HUD toast with unified styling and motion.
    func appToast(message: String?, bottomPadding: CGFloat = 28) -> some View {
        modifier(AppToastModifier(message: message, bottomPadding: bottomPadding))
    }
}
