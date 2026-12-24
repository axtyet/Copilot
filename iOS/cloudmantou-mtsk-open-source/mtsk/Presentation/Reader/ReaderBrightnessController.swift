import Combine
import Foundation
import SwiftUI
#if canImport(UIKit)
import UIKit
#endif

/// 全局阅读亮度偏好键与钳制规则，供在线阅读器、本地阅读器及备份恢复共用。
enum ReaderBrightnessPreferences {
    static let followsSystemKey = "reader.brightness.followsSystem"
    static let manualBrightnessKey = "reader.brightness.manualValue"

    static let minManualBrightness: Double = 0.05
    static let minSystemBrightness: Double = 0.0
    static let maxBrightness: Double = 1.0
    static let defaultFallbackBrightness: Double = 0.5

    static func clampedManual(_ value: Double) -> Double {
        guard value.isFinite else { return defaultFallbackBrightness }
        return min(max(value, minManualBrightness), maxBrightness)
    }

    static func clampedSystem(_ value: Double) -> Double {
        guard value.isFinite else { return defaultFallbackBrightness }
        return min(max(value, minSystemBrightness), maxBrightness)
    }

    static func followsSystem(defaults: UserDefaults = .standard) -> Bool {
        guard defaults.object(forKey: followsSystemKey) != nil else { return true }
        return defaults.bool(forKey: followsSystemKey)
    }

    static func setFollowsSystem(_ follows: Bool, defaults: UserDefaults = .standard) {
        defaults.set(follows, forKey: followsSystemKey)
    }

    static func storedManualBrightness(defaults: UserDefaults = .standard) -> Double? {
        guard defaults.object(forKey: manualBrightnessKey) != nil else { return nil }
        let raw = defaults.double(forKey: manualBrightnessKey)
        guard raw.isFinite else { return nil }
        return clampedManual(raw)
    }

    static func setManualBrightness(_ value: Double, defaults: UserDefaults = .standard) {
        defaults.set(clampedManual(value), forKey: manualBrightnessKey)
    }
}

@MainActor
protocol ReaderBrightnessScreenAdapter: AnyObject {
    var currentBrightness: Double? { get }
    func setBrightness(_ value: Double)
    func matchesNotificationObject(_ object: Any?) -> Bool
    func bindCurrentScreenIfNeeded()
    func releaseBoundScreen()
}

extension ReaderBrightnessScreenAdapter {
    func bindCurrentScreenIfNeeded() {}
    func releaseBoundScreen() {}
}

#if canImport(UIKit)
@MainActor
final class UIKitReaderBrightnessScreenAdapter: ReaderBrightnessScreenAdapter {
    private weak var boundScreen: UIScreen?
    private var hasBoundScreen = false

    static var currentWindowScreen: UIScreen? {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        let foregroundWindows = scenes
            .filter { $0.activationState == .foregroundActive }
            .flatMap(\.windows)
        if let screen = (foregroundWindows.first { $0.isKeyWindow } ?? foregroundWindows.first)?.screen {
            return screen
        }
        let connectedWindows = scenes.flatMap(\.windows)
        return (connectedWindows.first { $0.isKeyWindow } ?? connectedWindows.first)?.screen ?? UIScreen.main
    }

    func bindCurrentScreenIfNeeded() {
        guard !hasBoundScreen, let screen = Self.currentWindowScreen else { return }
        boundScreen = screen
        hasBoundScreen = true
    }

    func releaseBoundScreen() {
        boundScreen = nil
        hasBoundScreen = false
    }

    private var targetScreen: UIScreen? {
        if hasBoundScreen {
            guard let screen = boundScreen else { return nil }
            let isConnected = screen === UIScreen.main || UIApplication.shared.connectedScenes.contains {
                ($0 as? UIWindowScene)?.screen === screen
            }
            return isConnected ? screen : nil
        }
        return Self.currentWindowScreen
    }

    var currentBrightness: Double? {
        guard let screen = targetScreen else { return nil }
        return ReaderBrightnessPreferences.clampedSystem(Double(screen.brightness))
    }

    func setBrightness(_ value: Double) {
        guard let screen = targetScreen else { return }
        screen.brightness = CGFloat(ReaderBrightnessPreferences.clampedSystem(value))
    }

    func matchesNotificationObject(_ object: Any?) -> Bool {
        guard let notifiedScreen = object as? UIScreen else { return true }
        guard let activeScreen = targetScreen else { return false }
        return notifiedScreen === activeScreen
    }
}
#else
@MainActor
final class FallbackReaderBrightnessScreenAdapter: ReaderBrightnessScreenAdapter {
    var currentBrightness: Double? { ReaderBrightnessPreferences.defaultFallbackBrightness }
    func setBrightness(_ value: Double) {}
    func matchesNotificationObject(_ object: Any?) -> Bool { true }
}
#endif

/// 全局阅读亮度协调器：统一维护在线与本地阅读器的系统亮度监听、手动亮度覆盖、外部调整识别及退出恢复。
/// 使用引用计数会话支持常规 iPhone 与同屏 iPad 多窗口场景，避免重复监听与恢复冲突。
@MainActor
final class ReaderBrightnessCoordinator: ObservableObject {
    static let shared = ReaderBrightnessCoordinator()

    @Published private(set) var followsSystemBrightness: Bool
    @Published private(set) var displayedBrightness: Double

    private static let echoWindowSeconds: TimeInterval = 0.6
    private static let echoTolerance: Double = 0.012

    private let defaults: UserDefaults
    private let screen: any ReaderBrightnessScreenAdapter
    private let notificationCenter: NotificationCenter
    private let brightnessNotificationName: Notification.Name
    private let now: () -> TimeInterval

    private var activeSessions: Set<UUID> = []
    private var sessionScenePhases: [UUID: ScenePhase] = [:]
    private var externalBrightness: Double?
    private var isOverridingScreenBrightness = false
    private var didSuspendOverrideForBackground = false
    private var pendingAppWrite: (value: Double, expiresAt: TimeInterval)?
    private var brightnessObserver: NSObjectProtocol?

    init(
        defaults: UserDefaults = .standard,
        screen: (any ReaderBrightnessScreenAdapter)? = nil,
        notificationCenter: NotificationCenter = .default,
        brightnessNotificationName: Notification.Name? = nil,
        now: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }
    ) {
        self.defaults = defaults
        #if canImport(UIKit)
        let resolvedScreen = screen ?? UIKitReaderBrightnessScreenAdapter()
        let resolvedNotificationName = brightnessNotificationName ?? UIScreen.brightnessDidChangeNotification
        #else
        let resolvedScreen = screen ?? FallbackReaderBrightnessScreenAdapter()
        let resolvedNotificationName = brightnessNotificationName ?? Notification.Name("ReaderBrightnessDidChangeNotification")
        #endif
        self.screen = resolvedScreen
        self.notificationCenter = notificationCenter
        self.brightnessNotificationName = resolvedNotificationName
        self.now = now

        let followsSystem = ReaderBrightnessPreferences.followsSystem(defaults: defaults)
        self.followsSystemBrightness = followsSystem
        let initialScreen = resolvedScreen.currentBrightness ?? ReaderBrightnessPreferences.defaultFallbackBrightness
        if followsSystem {
            self.displayedBrightness = initialScreen
        } else {
            self.displayedBrightness = ReaderBrightnessPreferences.storedManualBrightness(defaults: defaults)
                ?? ReaderBrightnessPreferences.clampedManual(initialScreen)
        }
    }

    deinit {
        if let brightnessObserver {
            notificationCenter.removeObserver(brightnessObserver)
        }
    }

    private var hasForegroundSession: Bool {
        sessionScenePhases.values.contains { $0 != .background }
    }

    func activate(sessionID: UUID, scenePhase: ScenePhase = .active) {
        if activeSessions.contains(sessionID) {
            handleScenePhaseChange(sessionID: sessionID, phase: scenePhase)
            return
        }

        let wasEmpty = activeSessions.isEmpty
        if wasEmpty {
            screen.bindCurrentScreenIfNeeded()
            followsSystemBrightness = ReaderBrightnessPreferences.followsSystem(defaults: defaults)
            startObservingBrightnessIfNeeded()
        }

        activeSessions.insert(sessionID)
        sessionScenePhases[sessionID] = scenePhase

        let current = screen.currentBrightness ?? ReaderBrightnessPreferences.defaultFallbackBrightness
        if followsSystemBrightness {
            displayedBrightness = current
            return
        }

        if wasEmpty {
            externalBrightness = current
            if scenePhase == .background {
                isOverridingScreenBrightness = false
                didSuspendOverrideForBackground = true
                displayedBrightness = current
            } else {
                applyStoredManualBrightness(fallback: current, currentScreenBrightness: current)
            }
        } else if didSuspendOverrideForBackground && scenePhase == .active {
            externalBrightness = current
            applyStoredManualBrightness(fallback: current, currentScreenBrightness: current)
        } else if !isOverridingScreenBrightness {
            displayedBrightness = current
        } else {
            displayedBrightness = ReaderBrightnessPreferences.storedManualBrightness(defaults: defaults)
                ?? displayedBrightness
        }
    }

    func deactivate(sessionID: UUID) {
        guard activeSessions.remove(sessionID) != nil else { return }
        sessionScenePhases.removeValue(forKey: sessionID)

        if activeSessions.isEmpty {
            stopObservingBrightness()
            restoreExternalBrightnessIfOverriding()
            didSuspendOverrideForBackground = false
            externalBrightness = nil
            pendingAppWrite = nil
            screen.releaseBoundScreen()
        } else if !hasForegroundSession && !followsSystemBrightness && isOverridingScreenBrightness {
            restoreExternalBrightnessIfOverriding()
            didSuspendOverrideForBackground = true
        }
    }

    func setFollowsSystemBrightness(_ follows: Bool) {
        guard follows != followsSystemBrightness else { return }
        ReaderBrightnessPreferences.setFollowsSystem(follows, defaults: defaults)
        followsSystemBrightness = follows

        guard !activeSessions.isEmpty else { return }

        let current = screen.currentBrightness
        if follows {
            if isOverridingScreenBrightness, let externalBrightness {
                let restored = ReaderBrightnessPreferences.clampedSystem(externalBrightness)
                writeBrightnessToScreen(restored, currentScreenBrightness: current)
                displayedBrightness = restored
            } else if let current {
                displayedBrightness = current
            }
            isOverridingScreenBrightness = false
            didSuspendOverrideForBackground = false
        } else {
            let baseline = current ?? displayedBrightness
            externalBrightness = baseline
            if hasForegroundSession {
                applyStoredManualBrightness(fallback: baseline, currentScreenBrightness: current)
            } else {
                isOverridingScreenBrightness = false
                didSuspendOverrideForBackground = true
                displayedBrightness = resolveOrSeedManualBrightness(fallback: baseline)
            }
        }
    }

    func setManualBrightness(_ value: Double) {
        guard !followsSystemBrightness else { return }
        let clamped = ReaderBrightnessPreferences.clampedManual(value)
        ReaderBrightnessPreferences.setManualBrightness(clamped, defaults: defaults)
        displayedBrightness = clamped

        guard !activeSessions.isEmpty, hasForegroundSession else { return }

        let current = screen.currentBrightness
        if externalBrightness == nil {
            externalBrightness = current
        }
        isOverridingScreenBrightness = true
        didSuspendOverrideForBackground = false
        writeBrightnessToScreen(clamped, currentScreenBrightness: current)
    }

    func handleScenePhaseChange(sessionID: UUID, phase: ScenePhase) {
        guard activeSessions.contains(sessionID) else { return }
        sessionScenePhases[sessionID] = phase

        switch phase {
        case .inactive:
            // 控制中心/通知中心下拉会触发 inactive，此时保持当前亮度避免闪烁或覆盖。
            break
        case .background:
            guard !hasForegroundSession else { return }
            if !followsSystemBrightness && isOverridingScreenBrightness {
                restoreExternalBrightnessIfOverriding()
                didSuspendOverrideForBackground = true
            }
        case .active:
            let current = screen.currentBrightness
            if followsSystemBrightness {
                if let current {
                    displayedBrightness = current
                }
            } else if didSuspendOverrideForBackground {
                if let current {
                    externalBrightness = current
                }
                let fallback = current ?? displayedBrightness
                applyStoredManualBrightness(fallback: fallback, currentScreenBrightness: current)
            } else if !isOverridingScreenBrightness, let current {
                // 本次会话中用户曾通过控制中心调整亮度，回前台时同步外部值而非强行覆盖。
                displayedBrightness = current
                externalBrightness = current
            }
        @unknown default:
            break
        }
    }

    func handleSystemBrightnessDidChange(notificationObject: Any? = nil) {
        guard !activeSessions.isEmpty,
              screen.matchesNotificationObject(notificationObject),
              let current = screen.currentBrightness else {
            return
        }

        if let pending = pendingAppWrite {
            if now() > pending.expiresAt {
                pendingAppWrite = nil
            } else if abs(pending.value - current) <= Self.echoTolerance {
                // 同一回声窗口内可能连续到达多条相同值通知，保留窗口直至过期或外部值变化。
                return
            } else {
                pendingAppWrite = nil
            }
        }

        if !followsSystemBrightness,
           isOverridingScreenBrightness,
           hasForegroundSession,
           !didSuspendOverrideForBackground,
           abs(displayedBrightness - current) <= Self.echoTolerance {
            // 连续拖动后的延迟通知若仍停留在当前手动亮度上，不视作用户外部调节。
            return
        }

        displayedBrightness = current
        if !followsSystemBrightness {
            externalBrightness = current
            if hasForegroundSession && !didSuspendOverrideForBackground {
                isOverridingScreenBrightness = false
            }
        }
    }

    private func applyStoredManualBrightness(fallback: Double, currentScreenBrightness: Double?) {
        let target = resolveOrSeedManualBrightness(fallback: fallback)
        isOverridingScreenBrightness = true
        didSuspendOverrideForBackground = false
        displayedBrightness = target
        writeBrightnessToScreen(target, currentScreenBrightness: currentScreenBrightness)
    }

    private func restoreExternalBrightnessIfOverriding() {
        if isOverridingScreenBrightness, let externalBrightness {
            writeBrightnessToScreen(
                ReaderBrightnessPreferences.clampedSystem(externalBrightness),
                currentScreenBrightness: screen.currentBrightness
            )
        }
        isOverridingScreenBrightness = false
    }

    private func resolveOrSeedManualBrightness(fallback: Double) -> Double {
        if let stored = ReaderBrightnessPreferences.storedManualBrightness(defaults: defaults) {
            return stored
        }
        let seeded = ReaderBrightnessPreferences.clampedManual(fallback)
        ReaderBrightnessPreferences.setManualBrightness(seeded, defaults: defaults)
        return seeded
    }

    private func writeBrightnessToScreen(_ target: Double, currentScreenBrightness: Double?) {
        if let currentScreenBrightness, abs(currentScreenBrightness - target) < 0.001 {
            return
        }
        pendingAppWrite = (value: target, expiresAt: now() + Self.echoWindowSeconds)
        screen.setBrightness(target)
    }

    private func startObservingBrightnessIfNeeded() {
        guard brightnessObserver == nil else { return }
        brightnessObserver = notificationCenter.addObserver(
            forName: brightnessNotificationName,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            MainActor.assumeIsolated {
                self?.handleSystemBrightnessDidChange(notificationObject: notification.object)
            }
        }
    }

    private func stopObservingBrightness() {
        if let brightnessObserver {
            notificationCenter.removeObserver(brightnessObserver)
            self.brightnessObserver = nil
        }
    }
}

/// 单个阅读器视图持有的轻量亮度控制器，转发全局 `ReaderBrightnessCoordinator` 状态并管理生命周期注册。
@MainActor
final class ReaderBrightnessController: ObservableObject {
    @Published private(set) var followsSystemBrightness: Bool
    @Published private(set) var displayedBrightness: Double

    private let sessionID = UUID()
    private let coordinator: ReaderBrightnessCoordinator
    private var cancellables: Set<AnyCancellable> = []

    init(coordinator: ReaderBrightnessCoordinator = .shared) {
        self.coordinator = coordinator
        self.followsSystemBrightness = coordinator.followsSystemBrightness
        self.displayedBrightness = coordinator.displayedBrightness

        coordinator.$followsSystemBrightness
            .sink { [weak self] value in
                self?.followsSystemBrightness = value
            }
            .store(in: &cancellables)

        coordinator.$displayedBrightness
            .sink { [weak self] value in
                self?.displayedBrightness = value
            }
            .store(in: &cancellables)
    }

    deinit {
        let coordinator = self.coordinator
        let sessionID = self.sessionID
        Task { @MainActor in
            coordinator.deactivate(sessionID: sessionID)
        }
    }

    func activate(scenePhase: ScenePhase = .active) {
        coordinator.activate(sessionID: sessionID, scenePhase: scenePhase)
    }

    func deactivate() {
        coordinator.deactivate(sessionID: sessionID)
    }

    func handleScenePhaseChange(_ phase: ScenePhase) {
        coordinator.handleScenePhaseChange(sessionID: sessionID, phase: phase)
    }

    func setFollowsSystemBrightness(_ follows: Bool) {
        coordinator.setFollowsSystemBrightness(follows)
    }

    func setManualBrightness(_ value: Double) {
        coordinator.setManualBrightness(value)
    }
}
