import SwiftUI
import UIKit

struct PlayerPanelKeyboardHeight: ViewModifier {
    @Binding var height: CGFloat

    private var screenHeight: CGFloat {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
        return scene?.screen.bounds.height ?? 0
    }

    func body(content: Content) -> some View {
        content
            .onReceive(
                NotificationCenter.default.publisher(
                    for: UIResponder.keyboardWillChangeFrameNotification
                )
            ) { note in
                guard let frame = note.userInfo?[UIResponder.keyboardFrameEndUserInfoKey] as? CGRect
                else { return }
                height = frame.maxY >= screenHeight - 1
                    ? frame.height
                    : 0
            }
            .onReceive(
                NotificationCenter.default.publisher(
                    for: UIResponder.keyboardWillHideNotification
                )
            ) { _ in
                height = 0
            }
    }
}

private struct PlayerPanelAccentTint: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.tint(KazumiPalette.accent(for: colorScheme))
    }
}

struct PlayerPanelContentHeightKey: PreferenceKey {
    static let defaultValue: CGFloat = 0

    static func reduce(value: inout CGFloat, nextValue: () -> CGFloat) {
        value = max(value, nextValue())
    }
}

extension View {
    func playerPanelContentHeight(_ height: CGFloat?) -> some View {
        preference(key: PlayerPanelContentHeightKey.self, value: height ?? 0)
    }
}

struct PlayerCenteredPanel<Content: View>: View {
    var screenWidth: CGFloat
    var initialContentHeight: CGFloat
    var onClose: () -> Void
    @ViewBuilder var content: () -> Content

    @Environment(\.colorScheme) private var colorScheme
    @State private var appeared = false
    @State private var keyboardHeight: CGFloat = 0
    @State private var contentHeight: CGFloat?

    var body: some View {
        GeometryReader { proxy in
            let panelWidth = min(
                max(screenWidth * 0.6, 300),
                min(640, max(0, proxy.size.width - 32))
            )
            let availableHeight = max(0, proxy.size.height - keyboardHeight)
            let heightCap: CGFloat = if keyboardHeight > 0 {
                max(0, availableHeight - 32)
            } else if proxy.size.height >= proxy.size.width {
                min(availableHeight * 0.66, 600)
            } else {
                min(availableHeight * 0.88, 600)
            }
            let desiredHeight = contentHeight ?? initialContentHeight
            let panelHeight = min(max(desiredHeight, 180), max(heightCap, 0))

            ZStack {
                Button {
                    onClose()
                } label: {
                    Color.clear
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(String(localized: "关闭面板"))

                content()
                    .modifier(PlayerPanelAccentTint())
                    .frame(width: panelWidth, height: panelHeight)
                    .background(KazumiPalette.groupedBackground(for: colorScheme))
                    .clipShape(RoundedRectangle(cornerRadius: KazumiPalette.cardCornerRadius, style: .continuous))
                    .shadow(color: .black.opacity(0.35), radius: 24, y: 8)
                    .scaleEffect(appeared ? 1 : 0.96)
                    .offset(y: -keyboardHeight / 2)
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .opacity(appeared ? 1 : 0)
            .animation(.easeOut(duration: 0.25), value: keyboardHeight)
            .animation(.easeOut(duration: 0.25), value: contentHeight)
            .onPreferenceChange(PlayerPanelContentHeightKey.self) { height in
                contentHeight = height > 0 ? height : nil
            }
        }
        .modifier(PlayerPanelKeyboardHeight(height: $keyboardHeight))
        .onAppear {
            withAnimation(.easeOut(duration: 0.2)) {
                appeared = true
            }
        }
    }
}


struct PlayerCenteredPanelHeader: View {
    var title: String
    var onClose: () -> Void
    var onBack: (() -> Void)? = nil

    var body: some View {
        ZStack {
            Text(title)
                .font(.headline)
                .foregroundStyle(Color.primary)
                .lineLimit(1)
                .padding(.horizontal, 56)
            HStack(spacing: 0) {
                if let onBack {
                    Button {
                        onBack()
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.system(size: 17, weight: .semibold))
                            .foregroundStyle(Color.primary)
                            .frame(width: 44, height: 44)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("返回")
                }
                Spacer(minLength: 0)
                Button {
                    onClose()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 17, weight: .regular))
                        .foregroundStyle(Color.primary)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("关闭")
            }
            .padding(.horizontal, 8)
        }
        .frame(height: 44)
    }
}

struct PlayerDrawerHeader: View {
    var title: String
    var onClose: () -> Void
    var onBack: (() -> Void)? = nil

    var body: some View {
        HStack(spacing: 8) {
            if let onBack {
                Button {
                    onBack()
                } label: {
                    Image(systemName: "chevron.left")
                        .font(.system(size: 17, weight: .semibold))
                        .foregroundStyle(KazumiPalette.glassPrimaryText)
                        .frame(width: 28, height: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("返回")
            }
            Text(title)
                .font(.headline)
                .foregroundStyle(KazumiPalette.glassPrimaryText)
                .lineLimit(1)
            Spacer(minLength: 0)
            Button {
                onClose()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 17, weight: .regular))
                    .foregroundStyle(KazumiPalette.glassPrimaryText)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("关闭")
        }
        .padding(.horizontal, 16)
        .frame(height: 44)
    }
}

struct PlayerSheetDrawer<Content: View>: View {
    var surfaceWidth: CGFloat
    var fullscreenBottomPadding: CGFloat
    var controlTrailingPadding: CGFloat
    var isClosing: Bool
    var onClose: () -> Void
    @ViewBuilder var content: () -> Content

    @State private var appeared = false
    @State private var keyboardHeight: CGFloat = 0

    var body: some View {
        GeometryReader { proxy in
            let available = max(surfaceWidth, 360)
            let panelWidth = min(available * 0.9, min(max(available / 3, 320), 420))
            let panelShape = RoundedRectangle(cornerRadius: 28, style: .continuous)
            let bottomPadding = keyboardHeight > 0
                ? keyboardHeight + 8
                : fullscreenBottomPadding
            let panelHeight = max(
                0,
                proxy.size.height - fullscreenBottomPadding - bottomPadding
            )

            ZStack {
                if appeared {
                    Color.black.opacity(0.28)
                        .ignoresSafeArea()
                        .transition(.opacity)
                        .onTapGesture { onClose() }
                        .accessibilityLabel(String(localized: "关闭面板"))

                    HStack(spacing: 0) {
                        Spacer(minLength: 0)
                        content()
                        .tint(KazumiPalette.accent(for: .dark))
                        .environment(\.colorScheme, .dark)
                        .preferredColorScheme(.dark)
                        .scrollContentBackground(.hidden)
                        .frame(width: panelWidth, height: panelHeight)
                        .background {
                            GlassBackdrop()
                                .clipShape(panelShape)
                        }
                        .clipShape(panelShape)
                        .shadow(color: .black.opacity(0.32), radius: 18, y: 6)
                        .padding(.top, fullscreenBottomPadding)
                        .padding(.bottom, bottomPadding)
                        .padding(.trailing, controlTrailingPadding)
                    }
                    .ignoresSafeArea(.container, edges: .all)
                    .transition(.move(edge: .trailing))
                }
            }
            .frame(width: proxy.size.width, height: proxy.size.height)
            .animation(.easeOut(duration: 0.12), value: appeared)
            .animation(.easeOut(duration: 0.25), value: keyboardHeight)
            .allowsHitTesting(!isClosing)
        }
        .ignoresSafeArea(.container, edges: .all)
        .modifier(PlayerPanelKeyboardHeight(height: $keyboardHeight))
        .onAppear {
            appeared = true
        }
        .onChange(of: isClosing) { _, closing in
            guard closing else { return }
            appeared = false
        }
    }
}
