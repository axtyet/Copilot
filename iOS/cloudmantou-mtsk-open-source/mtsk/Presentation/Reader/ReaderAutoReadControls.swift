import SwiftUI
import Combine
#if canImport(UIKit)
import UIKit
#endif

struct ReaderAutoReadControls: View {
    @ObservedObject var session: ReaderAutoReadSession
    let onStart: () -> Void

    var body: some View {
        if session.phase != .idle && !session.controlsCollapsed {
            HStack(spacing: 0) {
                switch session.phase {
                case .idle:
                    EmptyView()
                case .finished:
                    status("已读完")
                case .waitingForChapter:
                    ProgressView()
                        .controlSize(.small)
                        .padding(.leading, 12)
                    status("正在加载下一章")
                    control("暂停自动阅读", image: "pause.fill", id: "pause", action: session.pause)
                case .chapterFailed:
                    status("下一章加载失败")
                    control("重试下一章", image: "arrow.clockwise", id: "retry", action: onStart)
                case .running, .paused:
                    let paused = session.phase == .paused
                    control(paused ? "继续自动阅读" : "暂停自动阅读",
                            image: paused ? "play.fill" : "pause.fill",
                            id: paused ? "resume" : "pause",
                            action: paused ? onStart : session.pause)
                    control("减慢", image: "minus", id: "slower") {
                        session.adjustPace(by: -ReaderAutoReadPace.step)
                    }
                    .disabled(session.pace == ReaderAutoReadPace.range.lowerBound)
                    Text("\(session.pace)%")
                        .font(.footnote.monospacedDigit())
                        .accessibilityLabel("自适应速度")
                        .accessibilityValue("\(session.pace)%")
                        .accessibilityIdentifier("reader.autoRead.pace")
                    control("加快", image: "plus", id: "faster") {
                        session.adjustPace(by: ReaderAutoReadPace.step)
                    }
                    .disabled(session.pace == ReaderAutoReadPace.range.upperBound)
                }
                control("收起自动阅读控制栏", image: "chevron.down", id: "collapse", action: session.collapseControls)
                control("结束自动阅读", image: "xmark", id: "stop", action: session.end)
            }
            .foregroundStyle(.primary)
            .padding(.horizontal, 4)
            .appGlass(in: Capsule())
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("reader.autoRead.controls")
        }
    }

    private func status(_ title: LocalizedStringKey) -> some View {
        Text(title)
            .font(.footnote)
            .padding(.leading, 10)
    }

    private func control(_ title: LocalizedStringKey, image: String, id: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: image)
                .font(.system(size: 15, weight: .semibold))
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(Text(title))
        .accessibilityIdentifier("reader.autoRead.\(id)")
    }
}

/// 局部常亮状态记录：保留进入阅读页前的系统常亮值，并在离开时仅当未被其他页面接管修改才恢复。
struct ReaderIdleTimerState: Equatable {
    private(set) var previousValue: Bool?
    private(set) var lastWrittenValue: Bool?

    mutating func apply(keepScreenOn: Bool, isAdvancing: Bool, currentSystemValue: Bool) -> Bool {
        if previousValue == nil {
            previousValue = currentSystemValue
        }
        let target = ReaderAutoReadSession.shouldDisableIdleTimer(
            keepScreenOn: keepScreenOn,
            isAdvancing: isAdvancing
        )
        lastWrittenValue = target
        return target
    }

    mutating func restoreIfUnchanged(currentSystemValue: Bool) -> Bool? {
        let previous = previousValue
        let lastWritten = lastWrittenValue
        previousValue = nil
        lastWrittenValue = nil
        guard let previous, let lastWritten, currentSystemValue == lastWritten else {
            return nil
        }
        return previous
    }
}

/// 「阅读时屏幕常亮」的限时选项：开启「屏幕常亮」开关时这些选项不生效；
/// 关闭开关后按所选分钟数在阅读器中倒计时保持屏幕常亮，到点恢复系统自动锁屏。
enum ReaderTimedKeepScreenOn {
    static let storageKey = "reader.keepScreenOn.minutes"
    static let minuteChoices = [3, 5, 10]

    static func normalizedMinutes(_ value: Int) -> Int {
        minuteChoices.contains(value) ? value : 0
    }
}

/// 限时常亮的倒计时状态（纯值逻辑，便于测试）。
struct ReaderTimedKeepAwakeCountdown: Equatable {
    private(set) var remainingSeconds = 0

    var isActive: Bool { remainingSeconds > 0 }

    mutating func start(minutes: Int) {
        remainingSeconds = ReaderTimedKeepScreenOn.normalizedMinutes(minutes) * 60
    }

    mutating func stop() {
        remainingSeconds = 0
    }

    /// 推进一秒；返回倒计时是否恰好在本秒归零。
    @discardableResult
    mutating func tick() -> Bool {
        guard remainingSeconds > 0 else { return false }
        remainingSeconds -= 1
        return remainingSeconds == 0
    }
}

/// 限时常亮的倒计时驱动：只在 `isActive` 变化时发布，避免每秒刷新阅读器视图。
@MainActor
final class ReaderTimedKeepAwakeTimer: ObservableObject {
    @Published private(set) var isActive = false
    private var countdown = ReaderTimedKeepAwakeCountdown()
    private var task: Task<Void, Never>?

    func restart(minutes: Int) {
        task?.cancel()
        task = nil
        countdown.start(minutes: minutes)
        isActive = countdown.isActive
        guard isActive else { return }
        task = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled, let self else { return }
                self.tick()
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        countdown.stop()
        isActive = false
    }

    private func tick() {
        guard countdown.tick() else { return }
        task?.cancel()
        task = nil
        isActive = false
    }
}

/// 阅读器屏幕常亮统一接线：常亮开关、限时常亮倒计时与自动阅读翻页共用同一套空闲计时状态与进入前恢复规则。
/// 文字阅读器经 `readerAutoReadLifecycle` 接入（附带自动阅读生命周期），漫画等经 `readerKeepScreenOn` 接入。
private struct ReaderKeepAwakeModifier: ViewModifier {
    let keepScreenOn: Bool
    let keepScreenOnMinutes: Int
    let isAdvancing: Bool
    let isSuspended: Bool
    @State private var idleTimerState = ReaderIdleTimerState()
    @StateObject private var timedKeepAwake = ReaderTimedKeepAwakeTimer()

    func body(content: Content) -> some View {
        content
            .onAppear {
                syncTimedKeepAwake()
                applyIdleTimer()
            }
            .onDisappear {
                guard !isSuspended else { return }
                timedKeepAwake.stop()
                #if canImport(UIKit)
                if let restored = idleTimerState.restoreIfUnchanged(
                    currentSystemValue: UIApplication.shared.isIdleTimerDisabled
                ) {
                    UIApplication.shared.isIdleTimerDisabled = restored
                }
                #endif
            }
            .onChangeCompat(of: keepScreenOn) { _ in
                syncTimedKeepAwake()
                applyIdleTimer()
            }
            .onChangeCompat(of: keepScreenOnMinutes) { _ in
                syncTimedKeepAwake()
                applyIdleTimer()
            }
            .onChangeCompat(of: timedKeepAwake.isActive) { _ in
                applyIdleTimer()
            }
            .onChangeCompat(of: isAdvancing) { _ in
                applyIdleTimer()
            }
    }

    /// 常亮开关优先：开启时停用限时倒计时；否则按所选分钟数重新开始倒计时。
    private func syncTimedKeepAwake() {
        if keepScreenOn || keepScreenOnMinutes <= 0 {
            timedKeepAwake.stop()
        } else {
            timedKeepAwake.restart(minutes: keepScreenOnMinutes)
        }
    }

    private func applyIdleTimer() {
        #if canImport(UIKit)
        UIApplication.shared.isIdleTimerDisabled = idleTimerState.apply(
            keepScreenOn: keepScreenOn || timedKeepAwake.isActive,
            isAdvancing: isAdvancing,
            currentSystemValue: UIApplication.shared.isIdleTimerDisabled
        )
        #endif
    }
}

/// 自动阅读生命周期：常亮/限时统一走 `ReaderKeepAwakeModifier`，这里只补翻页模式切换与失活暂停。
private struct ReaderAutoReadLifecycleModifier: ViewModifier {
    @ObservedObject var session: ReaderAutoReadSession
    let keepScreenOn: Bool
    let keepScreenOnMinutes: Int
    let turnPageType: Int
    let isSuspended: Bool
    @Environment(\.scenePhase) private var scenePhase

    func body(content: Content) -> some View {
        content
            .modifier(
                ReaderKeepAwakeModifier(
                    keepScreenOn: keepScreenOn,
                    keepScreenOnMinutes: keepScreenOnMinutes,
                    isAdvancing: session.phase.isAdvancing,
                    isSuspended: isSuspended
                )
            )
            .onChangeCompat(of: turnPageType) { newType in
                session.readingModeChanged(to: newType)
            }
            .onChangeCompat(of: scenePhase) { phase in
                if phase != .active {
                    session.pause()
                }
            }
    }
}

/// 统一接线自动阅读共享生命周期（常亮及进入前状态恢复、翻页模式切换、失活暂停）。
/// `isSuspended` 为 true（例如弹出全屏排版编辑器触发底层 onDisappear）时不恢复常亮。
extension View {
    func readerAutoReadLifecycle(
        session: ReaderAutoReadSession,
        keepScreenOn: Bool,
        keepScreenOnMinutes: Int = 0,
        turnPageType: Int,
        isSuspended: Bool = false
    ) -> some View {
        modifier(
            ReaderAutoReadLifecycleModifier(
                session: session,
                keepScreenOn: keepScreenOn,
                keepScreenOnMinutes: keepScreenOnMinutes,
                turnPageType: turnPageType,
                isSuspended: isSuspended
            )
        )
    }

    /// 没有自动阅读会话的阅读器（漫画等）接线「常亮」偏好，与文字阅读器共用同一份常亮/限时逻辑与进入前恢复规则。
    func readerKeepScreenOn(_ keepScreenOn: Bool, minutes: Int = 0) -> some View {
        modifier(
            ReaderKeepAwakeModifier(
                keepScreenOn: keepScreenOn,
                keepScreenOnMinutes: minutes,
                isAdvancing: false,
                isSuspended: false
            )
        )
    }
}
