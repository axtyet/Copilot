import SwiftUI
import MediaPlayer
import AVFoundation

struct GestureHUDValue: Equatable {
    enum Kind { case brightness, volume }

    var kind: Kind
    var value: Double

    var symbol: String {
        let level = max(0, min(1, value))
        switch kind {
        case .brightness:
            return level <= 0.5 ? "sun.min.fill" : "sun.max.fill"
        case .volume:
            if level <= 0 { return "speaker.slash.fill" }
            if level <= 1.0 / 3.0 { return "speaker.wave.1.fill" }
            if level <= 2.0 / 3.0 { return "speaker.wave.2.fill" }
            return "speaker.wave.3.fill"
        }
    }

    var symbolColor: Color {
        switch kind {
        case .brightness: return Color(red: 1.0, green: 0.8, blue: 0.0)
        case .volume: return Color(red: 0.0, green: 0.7529, blue: 0.9098)
        }
    }
}

enum DragAxis {
    case seek
    case brightness
    case volume
    case ignored
}

@MainActor
final class PlayerVolumeControl {
    static let shared = PlayerVolumeControl()

    weak var slider: UISlider?

    private(set) var isWriting = false

    var current: Double {
        if let slider = liveSlider() { return Double(slider.value) }
        return Double(AVAudioSession.sharedInstance().outputVolume)
    }

    func sliderForKeys() -> UISlider? {
        liveSlider()
    }

    func set(_ value: Double) {
        guard let slider = liveSlider() else { return }
        let clamped = Float(min(1, max(0, value)))
        slider.value = clamped
        isWriting = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(300))
            isWriting = false
        }
        slider.sendActions(for: .valueChanged)
        slider.sendActions(for: .touchUpInside)
    }

    private func liveSlider() -> UISlider? {
        if let slider, slider.window != nil { return slider }
        slider = nil
        guard let found = Self.searchSlider() else { return nil }
        slider = found
        return found
    }

    static func searchSlider() -> UISlider? {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
        for window in windows {
            if let view = findVolumeView(in: window), let slider = findSlider(in: view) {
                return slider
            }
        }
        guard !didInstallFallbackView else { return nil }
        for window in windows where window.isKeyWindow {
            didInstallFallbackView = true
            let view = MPVolumeView(frame: CGRect(x: -20, y: -20, width: 1, height: 1))
            view.alpha = 0.01
            window.addSubview(view)
            return findSlider(in: view)
        }
        return nil
    }

    private static var didInstallFallbackView = false

    private static func findVolumeView(in view: UIView) -> MPVolumeView? {
        if let volume = view as? MPVolumeView { return volume }
        for child in view.subviews {
            if let found = findVolumeView(in: child) { return found }
        }
        return nil
    }

    private static func findSlider(in view: UIView) -> UISlider? {
        if let slider = view as? UISlider { return slider }
        for child in view.subviews {
            if let found = findSlider(in: child) { return found }
        }
        return nil
    }
}

struct SystemVolumeHost: UIViewRepresentable {
    func makeUIView(context: Context) -> MPVolumeView {
        let view = MPVolumeView(frame: CGRect(x: 0, y: 0, width: 1, height: 1))
        view.alpha = 0.01
        for delay in [0, 0.15, 0.4, 0.9] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) {
                _ = PlayerVolumeControl.searchSlider()
            }
        }
        return view
    }

    func updateUIView(_ uiView: MPVolumeView, context: Context) {}
}
