import SwiftUI

extension PlayerSurfaceModel {
    var showsLoadingHUD: Bool {
        if isSeeking || isStalled { return true }
        return isLoadingFirstFrame
    }

    var playbackLoadingInfo: String? {
        if isSeeking {
            return String(localized: "正在跳转…")
        }
        if isStalled {
            return String(localized: "正在缓冲…")
        }
        if isLoadingFirstFrame {
            return downloadSpeed > 0
                ? String(localized: "正在缓冲…")
                : String(localized: "正在连接播放源…")
        }
        return nil
    }
}

struct PlayerLoadingHUDOverlay: View {
    var surface: PlayerSurfaceModel
    var isPlayPauseHUDVisible: Bool
    var hasPlaybackURL: Bool

    @ViewBuilder
    var body: some View {
        if surface.showsLoadingHUD,
           !isPlayPauseHUDVisible,
           surface.errorMessage == nil,
           hasPlaybackURL {
            PlayerLoadingCenterLine {
                PlayerLoadingHUD(
                    bytesPerSecond: surface.downloadSpeed,
                    info: surface.playbackLoadingInfo,
                    reservesSpeedLine: false
                )
            }
            .transition(.opacity)
        }
    }
}

struct PlayerLoadingCenterLine<Content: View>: View {
    @ViewBuilder var content: () -> Content

    var body: some View {
        let resolved = content()
        return GeometryReader { proxy in
            resolved
                .frame(maxWidth: .infinity)
                .padding(.top, proxy.size.height / 2 - PlayerLoadingHUD.circleHeight / 2)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        .allowsHitTesting(false)
    }
}

struct PlayerHUDQuarterContainer<Content: View>: View {
    var interactive: Bool = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        let resolved = content()
        return GeometryReader { proxy in
            resolved
                .position(x: proxy.size.width / 2, y: proxy.size.height / 4)
        }
        .allowsHitTesting(interactive)
    }
}

struct PlayerHUDCenterContainer<Content: View>: View {
    var interactive: Bool = false
    @ViewBuilder var content: () -> Content

    var body: some View {
        let resolved = content()
        return GeometryReader { proxy in
            resolved
                .position(x: proxy.size.width / 2, y: proxy.size.height / 2)
        }
        .allowsHitTesting(interactive)
    }
}

struct PlayerGestureHUDView: View {
    var hud: GestureHUDValue

    var body: some View {
        let value = max(0, min(1, hud.value))
        return HStack(spacing: 8) {
            Image(systemName: hud.symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(hud.symbolColor)
                .contentTransition(.symbolEffect(.replace))

            ZStack(alignment: .leading) {
                Rectangle()
                    .fill(.white.opacity(0.3))
                Rectangle()
                    .fill(.white)
                    .frame(width: 120 * value)
            }
            .frame(width: 120, height: 8)
            .clipShape(Capsule())

            Text("\(Int((value * 100).rounded()))")
                .font(.system(size: 13, weight: .semibold).monospacedDigit())
                .foregroundStyle(.white)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(minHeight: 32)
        .playerGlass(in: Capsule(style: .continuous))
        .shadow(color: .black.opacity(0.28), radius: 8, y: 2)
        .allowsHitTesting(false)
        .transition(.opacity)
    }
}

struct PlayerSeekHUDView: View {
    var seconds: Int
    var targetText: String?

    var body: some View {
        HStack(spacing: 8) {
            if let targetText {
                Text(targetText)
                    .font(.system(size: 16, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
                Text(seconds > 0 ? "+\(seconds)s" : "\(seconds)s")
                    .font(.system(size: 13, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.75))
            } else {
                Text(seconds > 0 ? "+\(seconds)s" : "\(seconds)s")
                    .font(.system(size: 16, weight: .semibold).monospacedDigit())
                    .foregroundStyle(.white)
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 8)
        .frame(minHeight: 32)
        .playerGlass(in: Capsule(style: .continuous))
        .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .transition(.opacity)
    }
}

struct PlayerPlayPauseBubble: View {
    var symbol: String

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.system(size: 12, weight: .semibold))
            Text(symbol == "play.fill" ? "暂停" : "播放")
                .font(.footnote.weight(.medium))
        }
        .foregroundStyle(.primary)
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .playerGlass(in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .allowsHitTesting(false)
        .transition(.opacity)
    }
}

struct PlayerTemporarySpeedCapsule: View {
    var rate: Float

    var body: some View {
        Text(PlaybackSpeed.label(Double(rate)))
            .font(.system(size: 13, weight: .semibold).monospacedDigit())
            .foregroundStyle(.white)
            .padding(.horizontal, 12)
            .frame(minWidth: 52, minHeight: 32)
            .playerGlass(in: Capsule(style: .continuous))
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

enum PlayerToastSlot {
    case top
    case hud
}

extension PlayerSurfaceModel {
    func hideToast(_ message: String, slot: PlayerToastSlot) async {
        try? await Task.sleep(for: .seconds(2))
        guard !Task.isCancelled else { return }
        switch slot {
        case .top:
            if toastMessage == message { toastMessage = nil }
        case .hud:
            if hudToastMessage == message { hudToastMessage = nil }
        }
    }
}

struct PlayerToastBubble: View {
    var message: String

    var body: some View {
        Text(message)
            .font(.footnote.weight(.medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .fill(.ultraThinMaterial)
            )
    }
}

struct PlayerHUDToastBubble: View {
    var message: String

    var body: some View {
        Text(message)
            .font(.footnote.weight(.medium))
            .foregroundStyle(.primary)
            .padding(.horizontal, 16)
            .padding(.vertical, 10)
            .playerGlass(in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

struct PlayerTopToastView: View {
    var surface: PlayerSurfaceModel

    @ViewBuilder
    var body: some View {
        if let message = surface.toastMessage {
            PlayerToastBubble(message: message)
                .padding(.top, 8)
                .task(id: message) { await surface.hideToast(message, slot: .top) }
        }
    }
}

struct PlayerSkipSecondsDialog: View {
    var controls: PlayerControlModel

    @Environment(SettingsStore.self) private var settings
    @State private var keyboardHeight: CGFloat = 0

    @ViewBuilder
    var body: some View {
        if controls.isEditingSkipSeconds {
            ZStack {
                Color.black.opacity(0.4)
                    .ignoresSafeArea()
                    .onTapGesture { dismissDialog() }
                VStack(spacing: 14) {
                    Text("跳过秒数")
                        .font(.headline)
                    HStack(spacing: 8) {
                        TextField("秒", text: Binding(get: { controls.skipSecondsInput }, set: { controls.skipSecondsInput = $0 }))
                            .keyboardType(.decimalPad)
                            .textFieldStyle(.roundedBorder)
                            .multilineTextAlignment(.leading)
                        Text("秒")
                            .foregroundStyle(.secondary)
                    }
                    if let error = controls.skipSecondsError {
                        Text(error)
                            .font(.caption)
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    HStack(spacing: 12) {
                        Button("取消") { dismissDialog() }
                            .buttonStyle(.bordered)
                        Spacer(minLength: 0)
                        Button("确定") { commit() }
                            .buttonStyle(.borderedProminent)
                            .tint(KazumiPalette.accent(for: .dark))
                            .foregroundStyle(KazumiPalette.onAccent(for: .dark))
                    }
                }
                .padding(20)
                .frame(maxWidth: 320)
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(.regularMaterial)
                )
                .padding(40)
                .offset(y: -keyboardHeight / 2)
                .animation(.easeOut(duration: 0.25), value: keyboardHeight)
            }
            .modifier(PlayerPanelKeyboardHeight(height: $keyboardHeight))
            .transition(.opacity)
        }
    }

    private func dismissDialog() {
        withAnimation(.easeOut(duration: 0.15)) {
            controls.isEditingSkipSeconds = false
        }
    }

    private func commit() {
        let normalized = controls.skipSecondsInput
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "。", with: ".")
            .replacingOccurrences(of: ",", with: ".")
        guard let rawValue = Double(normalized), rawValue.isFinite else {
            controls.skipSecondsError = String(localized: "请输入数字")
            return
        }
        let value = Int(rawValue.rounded(.toNearestOrAwayFromZero))
        guard value > 0 else {
            controls.skipSecondsError = String(localized: "请输入大于0的数字")
            return
        }
        settings.buttonSkipTime = value
        dismissDialog()
    }
}
