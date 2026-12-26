import SwiftUI
import UIKit

enum KazumiPalette {
    @MainActor
    static func accent(for scheme: ColorScheme) -> Color {
        accent(for: scheme, theme: KazumiThemeColor.current)
    }

    @MainActor
    static var accentTint: Color {
        let theme = KazumiThemeColor.current
        return Color(uiColor: dynamicColor(light: theme.lightPrimary, dark: theme.darkPrimary))
    }

    private nonisolated static func dynamicColor(light: UInt32, dark: UInt32) -> UIColor {
        UIColor { traits in
            KazumiThemeColor.color(traits.userInterfaceStyle == .dark ? dark : light)
        }
    }

    @MainActor
    static func accent(for scheme: ColorScheme, theme: KazumiThemeColor) -> Color {
        KazumiThemeColor.swiftUIColor(scheme == .dark ? theme.darkPrimary : theme.lightPrimary)
    }

    @MainActor
    static func onAccent(for scheme: ColorScheme) -> Color {
        let theme = KazumiThemeColor.current
        return KazumiThemeColor.swiftUIColor(theme.onPrimary(dark: scheme == .dark))
    }

    static func background(for scheme: ColorScheme) -> Color {
        if scheme == .dark {
            return KazumiThemeColor.oledEnhance ? .black : Color(white: 0.07)
        }
        return .white
    }

    static func groupedBackground(for scheme: ColorScheme) -> Color {
        guard scheme == .dark else {
            return Color(red: 0.949, green: 0.949, blue: 0.969)
        }
        return KazumiThemeColor.oledEnhance ? .black : Color(white: 0.07)
    }

    static func groupedRow(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.110, green: 0.110, blue: 0.118) : .white
    }

    static func contentCardSurface(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 0.110, green: 0.110, blue: 0.118) : Color(red: 0.949, green: 0.949, blue: 0.969)
    }

    static func cardStroke(for scheme: ColorScheme) -> Color {
        if scheme == .dark {
            return Color.white.opacity(0.14)
        }
        return Color(red: 0.235, green: 0.235, blue: 0.263).opacity(0.22)
    }

    static func successText(for scheme: ColorScheme) -> Color {
        scheme == .dark
            ? Color(red: 0.188, green: 0.820, blue: 0.345)
            : Color(red: 0.106, green: 0.478, blue: 0.239)
    }

    static func cardShape(
        cornerRadius: CGFloat,
        scheme: ColorScheme,
        bordered: Bool = true
    ) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(bordered ? cardSurface(for: scheme) : groupedRow(for: scheme))
            .overlay {
                if bordered {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(cardStroke(for: scheme), lineWidth: 0.5)
                }
            }
    }

    static func contentCardShape(cornerRadius: CGFloat, scheme: ColorScheme) -> some View {
        RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            .fill(contentCardSurface(for: scheme))
    }

    static func cardSurface(for scheme: ColorScheme) -> Color {
        if scheme == .dark {
            return KazumiThemeColor.oledEnhance ? Color(white: 0.05) : Color(white: 0.12)
        }
        return .white
    }

    static func heroBackgroundTop(for scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(white: 0.12) : Color(red: 0.96, green: 0.96, blue: 0.97)
    }

    static func heroBackground(for scheme: ColorScheme) -> LinearGradient {
        let base = scheme == .dark ? Color(white: 0.05) : .white
        let elevated = heroBackgroundTop(for: scheme)
        return LinearGradient(
            colors: [elevated, base],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    static func heroFade(for scheme: ColorScheme) -> LinearGradient {
        let base = scheme == .dark ? Color(white: 0.05) : .white
        return LinearGradient(
            stops: [
                .init(color: base.opacity(0), location: 0),
                .init(color: base.opacity(0.35), location: 0.45),
                .init(color: base.opacity(0.88), location: 0.78),
                .init(color: base, location: 1),
            ],
            startPoint: .top,
            endPoint: .bottom
        )
    }

    static func secondaryText(for scheme: ColorScheme) -> Color {
        scheme == .dark ? .white.opacity(0.68) : .black.opacity(0.58)
    }

    static func tertiaryText(for scheme: ColorScheme) -> Color {
        scheme == .dark ? .white.opacity(0.45) : .black.opacity(0.38)
    }

    static var glassPrimaryText: Color { .white }
    static var glassSecondaryText: Color { .white.opacity(0.68) }

    static var glassSurface: Color { .white.opacity(0.08) }

    static func progressTrack(for scheme: ColorScheme) -> Color {
        scheme == .dark ? .white.opacity(0.16) : .black.opacity(0.10)
    }

    static let posterCornerRadius: CGFloat = 14
    static let cardCornerRadius: CGFloat = 20
    static let pillCornerRadius: CGFloat = 26
}
