import SwiftUI

@MainActor
@Observable
final class SkipSegmentPillModel {
    enum Mode: Equatable {
        case countdown
        case undo
    }

    static let countdownSeconds: Double = 5
    static let undoSeconds: Double = 5

    @ObservationIgnored var segments: SkipSegments = .empty
    @ObservationIgnored var position: Double = 0
    @ObservationIgnored var duration: Double = 0
    @ObservationIgnored var isScrubbing = false
    @ObservationIgnored var isPlaybackReady = false

    private(set) var kind: SkipKind?
    private(set) var range: SkipRange?
    private(set) var mode: Mode = .countdown
    private(set) var countdownRemaining: Double = SkipSegmentPillModel.countdownSeconds

    @ObservationIgnored private(set) var seekTarget: Double?

    var isVisible: Bool { kind != nil }

    var countdownFraction: Double {
        countdownRemaining / SkipSegmentPillModel.countdownSeconds
    }

    @ObservationIgnored private var shownAt = Date()
    @ObservationIgnored private var cancelled: SkipRange?
    @ObservationIgnored private var skipped: SkipRange?
    @ObservationIgnored private var lastSegments: SkipSegments?

    func consumeSeekTarget() -> Double? {
        defer { seekTarget = nil }
        return seekTarget
    }

    // MARK: - 动作

    func skipNow() {
        guard let kind, let range else { return }
        performSkip(kind: kind, range: range, auto: false)
    }

    func cancel() {
        if let range { cancelled = range }
        hide()
    }

    func undo() {
        guard let range else { return }
        cancelled = range
        seekTarget = range.start
        hide()
    }

    // MARK: - 状态推进

    func update() {
        let segments = self.segments
        if segments != lastSegments {
            lastSegments = segments
            cancelled = nil
            skipped = nil
            hide()
        }
        if segments.isEmpty { return }
        guard isPlaybackReady else {
            hide()
            return
        }

        if isScrubbing {
            hide()
            return
        }

        if mode == .undo {
            if Date().timeIntervalSince(shownAt) > Self.undoSeconds
                || position < (range?.start ?? .infinity)
            {
                hide()
            }
            return
        }

        if let kind, let range {
            let active = segments.activeAt(position)
            if active?.range.isSame(range) != true {
                let upcoming = segments.upcomingAt(position, lead: Self.countdownSeconds)
                if upcoming == nil || !upcoming!.range.isSame(range) {
                    hide()
                    return
                }
            }
            if position >= range.start {
                if skipped?.isSame(range) != true && cancelled?.isSame(range) != true {
                    performSkip(kind: kind, range: range, auto: true)
                }
                return
            }
            let remaining = min(max(range.start - position, 0), Self.countdownSeconds)
            if countdownRemaining != remaining {
                countdownRemaining = remaining
            }
            return
        }

        guard let upcoming = segments.upcomingAt(position, lead: Self.countdownSeconds) else {
            guard let activeNow = segments.activeAt(position) else { return }
            if cancelled?.isSame(activeNow.range) == true || skipped?.isSame(activeNow.range) == true {
                return
            }
            guard position - activeNow.range.start <= Self.countdownSeconds else { return }
            show(activeNow.kind, activeNow.range)
            return
        }
        if cancelled?.isSame(upcoming.range) == true || skipped?.isSame(upcoming.range) == true {
            return
        }
        show(upcoming.kind, upcoming.range)
    }

    private func show(_ kind: SkipKind, _ range: SkipRange) {
        self.kind = kind
        self.range = range
        mode = .countdown
        shownAt = Date()
        countdownRemaining = Self.countdownSeconds
    }

    private func hide() {
        if kind != nil { kind = nil }
        if range != nil { range = nil }
        if mode != .countdown { mode = .countdown }
        if countdownRemaining != Self.countdownSeconds {
            countdownRemaining = Self.countdownSeconds
        }
    }

    private func performSkip(kind: SkipKind, range: SkipRange, auto: Bool) {
        skipped = range
        seekTarget = range.end
        if auto {
            self.kind = kind
            self.range = range
            mode = .undo
            shownAt = Date()
        } else {
            hide()
        }
    }
}

// MARK: - 弹窗

struct SkipSegmentPillView: View {
    let model: SkipSegmentPillModel

    init(model: SkipSegmentPillModel) {
        self.model = model
    }

    var body: some View {
        Group {
            if let kind = model.kind {
                switch model.mode {
                case .countdown:
                    countdownPill(kind: kind)
                case .undo:
                    undoPill(kind: kind)
                }
            }
        }
        .animation(.easeOut(duration: 0.22), value: model.isVisible)
        .animation(.easeOut(duration: 0.22), value: model.mode)
    }

    private var cardPadding: EdgeInsets { EdgeInsets(top: 10, leading: 14, bottom: 10, trailing: 14) }

    private func countdownPill(kind: SkipKind) -> some View {
        pillCard {
            VStack(spacing: 10) {
                HStack(spacing: 4) {
                    Image(systemName: "forward.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Self.foreground)
                    Text(String(localized: "即将跳过\(String(describing: kind.label))"))
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(Self.foreground)
                    countdownRing
                }
                HStack(spacing: 12) {
                    pillAction(String(localized: "跳过"), prominent: true) { model.skipNow() }
                    pillAction("取消") { model.cancel() }
                }
            }
        }
    }

    private func undoPill(kind: SkipKind) -> some View {
        pillCard {
            VStack(spacing: 10) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.counterclockwise")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Self.foreground)
                    Text(String(localized: "已跳过\(String(describing: kind.label))"))
                        .font(.footnote.weight(.bold))
                        .foregroundStyle(Self.foreground)
                }
                pillAction(String(localized: "撤销"), prominent: true) { model.undo() }
            }
        }
    }

    private func pillCard<Content: View>(@ViewBuilder content: () -> Content) -> some View {
        content()
            .padding(cardPadding)
            .kazumiGlassCard()
    }

    private func pillAction(
        _ title: String,
        prominent: Bool = false,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Text(title)
                .font(.footnote.weight(.bold))
                .foregroundStyle(Self.foreground)
                .padding(.horizontal, 14)
                .frame(minHeight: 32)
                .background(
                    Capsule(style: .continuous)
                        .fill(Self.foreground.opacity(prominent ? 0.22 : 0.12))
                )
                .frame(minHeight: 36)
                .contentShape(Rectangle())
        }
        .buttonStyle(PlayerPressStyle())
    }

    private var countdownRing: some View {
        ZStack {
            Image(systemName: "goforward")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(Self.foreground)
            Text("\(Int(model.countdownRemaining.rounded(.up)))")
                .font(.system(size: 12, weight: .semibold).monospacedDigit())
                .foregroundStyle(Self.foreground)
        }
        .frame(width: 26, height: 26)
    }

    private static let foreground = Color.white.opacity(0.95)
}
