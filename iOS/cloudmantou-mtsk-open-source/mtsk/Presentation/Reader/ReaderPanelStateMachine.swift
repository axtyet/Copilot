import SwiftUI

/// 面板三段状态机：逻辑打开的面板（`active`）、实际挂在视图树里的面板（`rendered`）、
/// 是否处于展示态（`isVisible`）。
///
/// 在线与本地阅读器此前各维护一份相同的转换逻辑（手工同步清理时长就是证据），
/// 这里收敛为纯状态转换：动画事务仍由调用方用 `withAnimation` 包裹，面板的导航栈、
/// 业务副作用（目录重置、统计埋点等）留给各自页面。
///
/// 关面板时先只把 `isVisible` 置 false 播放退出过渡，等动画走完再用代次令牌确认
/// 期间没有重开，才卸载 `rendered`；直接摘除子树的话，退出过渡没有对象可演。
struct ReaderPanelTransitionState<Panel: Equatable> {
    private(set) var active: Panel?
    private(set) var rendered: Panel?
    private(set) var isVisible = false
    private(set) var transitionID = 0

    /// 底栏进度行是否收起：只看逻辑上的面板开合，不等 `rendered` 卸载。
    /// 关闭时 `applyClose()` 一执行就恢复展开，避免进度行等退场清理才延迟出现。
    var retractsProgressRow: Bool { active != nil }

    /// 退场后保留多久再卸载 `rendered`：与面板/全屏目录退场动画时长对齐，减弱动态效果时更短。
    /// 普通面板与 `ReaderPanelMotion.close` 弹簧尾部对齐；全屏目录走 `AppMotion.drawer`（内置主题缓入缓出 0.25s / 减弱 0.12s）。
    static func cleanupDelayNanoseconds(reduceMotion: Bool, isFullScreen: Bool = false) -> UInt64 {
        if isFullScreen {
            return reduceMotion ? 150_000_000 : 300_000_000
        }
        return reduceMotion
            ? ReaderPanelMotion.reducedRetirementDelayNanoseconds
            : ReaderPanelMotion.retirementDelayNanoseconds
    }

    /// 打开动画：全屏目录统一走 `AppMotion.navigation`；面板互切保留短 overlay，其余用 `ReaderPanelMotion.open` 弹簧。
    func openingAnimation(reduceMotion: Bool, isFullScreen: Bool = false) -> Animation {
        if isFullScreen {
            return AppMotion.navigation(reduceMotion: reduceMotion)
        }
        return rendered != nil && isVisible
            ? AppMotion.overlay(reduceMotion: reduceMotion)
            : ReaderPanelMotion.open(reduceMotion: reduceMotion)
    }

    /// 关闭动画：全屏目录走缓入缓出的 `AppMotion.drawer`，一路离开不拖尾
    /// （强缓出曲线用于退场时，最后一小段会贴着屏边慢慢挪出，看起来像停住）；其他面板走 `ReaderPanelMotion.close` 弹簧。
    func closingAnimation(reduceMotion: Bool, isFullScreen: Bool = false) -> Animation {
        if isFullScreen {
            return AppMotion.drawer(reduceMotion: reduceMotion)
        }
        return ReaderPanelMotion.close(reduceMotion: reduceMotion)
    }

    mutating func applyOpen(_ target: Panel) {
        transitionID += 1
        active = target
        rendered = target
        isVisible = true
    }

    /// 开始退场。返回本次代次令牌，延迟清理时用它确认没有被新的打开覆盖。
    @discardableResult
    mutating func applyClose() -> Int {
        transitionID += 1
        isVisible = false
        active = nil
        return transitionID
    }

    func shouldRetireRendered(token: Int) -> Bool {
        token == transitionID && active == nil
    }

    mutating func retireRendered() {
        rendered = nil
    }

    /// 交互式退出已经完成（跟手拖动松手并滑出）：不等退场动画，直接全部清空。
    mutating func finishImmediately() {
        transitionID += 1
        isVisible = false
        active = nil
        rendered = nil
    }

    /// 核对代次令牌并在仍有效时同步卸载 `rendered` 与清空导航路径。
    /// 若期间已有新面板打开或旧令牌失效，既不卸载新面板也不清空其导航路径。
    @discardableResult
    mutating func retireIfMatching(
        token: Int,
        navigation: inout ReaderPanelNavigation<Panel>
    ) -> Bool {
        guard shouldRetireRendered(token: token) else { return false }
        retireRendered()
        navigation.clear()
        return true
    }

    /// 交互式退场完成时立即清空面板与导航路径（并使旧代次失效）。
    mutating func finishImmediately(clearing navigation: inout ReaderPanelNavigation<Panel>) {
        finishImmediately()
        navigation.clear()
    }

    /// 在主执行域延迟核对代次并清理已退场面板与导航路径。
    /// 每次唤醒时通过 `Binding` 读取最新状态，不捕获旧状态副本覆盖新面板。
    @MainActor
    @discardableResult
    static func scheduleRetirement(
        token: Int,
        reduceMotion: Bool,
        isFullScreen: Bool = false,
        state: Binding<ReaderPanelTransitionState<Panel>>,
        navigation: Binding<ReaderPanelNavigation<Panel>>
    ) -> Task<Void, Never> {
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: cleanupDelayNanoseconds(reduceMotion: reduceMotion, isFullScreen: isFullScreen))
            guard !Task.isCancelled else { return }
            var currentState = state.wrappedValue
            var currentNavigation = navigation.wrappedValue
            guard currentState.retireIfMatching(token: token, navigation: &currentNavigation) else { return }
            state.wrappedValue = currentState
            navigation.wrappedValue = currentNavigation
        }
    }
}

/// 阅读器全屏目录的统一退出意图：区分「返回当前正文」与「选择有效目标跳转」，并由单次意图锁防连点二次退场。
enum ReaderCatalogExitIntent: Equatable, Sendable {
    /// 点返回按钮、跟手滑退完成或取消返回：保持原阅读进度，不调用选章。
    case returnToCurrent
    /// 点有效章节、书签或笔记：退场与目标准备并行，不等待网络。
    case selectTarget
}

/// UIKit 动画器完成回调的终点语义（与 `UIViewAnimatingPosition` 解耦以便纯 Swift 单测覆盖）。
enum ReaderCatalogTransitionEndpoint: Equatable, Sendable {
    case start
    case end
    case current
}

/// 阅读器全屏目录原生 UIKit 转场会话状态机（C1 / C2）：
/// - 打开时一次性解析并锁定 `lockedDirection` 与 `sessionID`，会话结束前配置变更不改当前会话方向；
/// - 同一会话内只接受第一条有效退出意图（`returnToCurrent` / `selectTarget`），防止快速连点或二次退场；
/// - 仅在动画器真实完成回调核对终点（`.end`）、`sessionID`、`closeToken` 与预期状态全部一致时才允许卸载目录；
/// - 交互拖动取消回到 `.start` 时保持目录挂载与原状态，不写进度、不卸载。
struct ReaderCatalogTransitionSession: Equatable, Sendable {
    enum Phase: Equatable, Sendable {
        case idle
        case opening
        case presented
        case interactiveDismiss
        case exiting(intent: ReaderCatalogExitIntent, closeToken: Int)
    }

    private(set) var sessionID: Int = 0
    private(set) var lockedDirection: ReaderCatalogDismissDirection = .defaultDirection
    private(set) var phase: Phase = .idle

    var isOpenOrOpening: Bool {
        switch phase {
        case .opening, .presented, .interactiveDismiss:
            return true
        case .idle, .exiting:
            return false
        }
    }

    var isExiting: Bool {
        if case .exiting = phase { return true }
        return false
    }

    var isInteractiveDismissing: Bool {
        phase == .interactiveDismiss
    }

    var activeExitIntent: ReaderCatalogExitIntent? {
        if case let .exiting(intent, _) = phase { return intent }
        return nil
    }

    var activeCloseToken: Int? {
        if case let .exiting(_, token) = phase { return token }
        return nil
    }

    /// 打开新目录会话：递增 `sessionID` 并锁定本次解析出的方向。
    /// 若上一次目录仍在退场中就被立刻重开，旧退场会话的 `sessionID` / `closeToken` 自动失效。
    @discardableResult
    mutating func beginOpen(direction: ReaderCatalogDismissDirection) -> Int {
        sessionID += 1
        lockedDirection = direction
        phase = .opening
        return sessionID
    }

    /// 打开动画完成回调：仅当 `sessionID` 匹配、处于 `.opening` 且到达 `.end` 时进入 `.presented`。
    @discardableResult
    mutating func completeOpen(sessionID incomingID: Int, endpoint: ReaderCatalogTransitionEndpoint) -> Bool {
        guard incomingID == sessionID, phase == .opening, endpoint == .end else {
            return false
        }
        phase = .presented
        return true
    }

    /// 交互跟手退出开始：仅在 `.presented` 或 `.opening` 阶段允许进入交互态；方向保持本次打开锁定的值。
    @discardableResult
    mutating func beginInteractiveDismiss(sessionID incomingID: Int) -> Bool {
        guard incomingID == sessionID else { return false }
        switch phase {
        case .presented, .opening:
            phase = .interactiveDismiss
            return true
        case .idle, .interactiveDismiss, .exiting:
            return false
        }
    }

    /// 交互跟手退出取消或系统中断回到起点：恢复 `.presented`，保留原目录一切状态。
    @discardableResult
    mutating func cancelInteractiveDismiss(
        sessionID incomingID: Int,
        endpoint: ReaderCatalogTransitionEndpoint = .start
    ) -> Bool {
        guard incomingID == sessionID, phase == .interactiveDismiss, endpoint == .start else {
            return false
        }
        phase = .presented
        return true
    }

    /// 尝试受理本次会话的退出意图（单次意图锁）：
    /// - 程序化退出（返回按钮 / 点章节 / 点书签 / 点笔记）与交互松手提交都经过此处；
    /// - 同一会话内若已处于 `.exiting` 或 `.idle`，直接拒绝并返回 `false`，防止快速连点二次退场；
    /// - 方向继续沿用 `lockedDirection`，绝不在退出时重新解析或反向播放。
    @discardableResult
    mutating func beginExit(intent: ReaderCatalogExitIntent, closeToken: Int) -> Bool {
        switch phase {
        case .opening, .presented, .interactiveDismiss:
            phase = .exiting(intent: intent, closeToken: closeToken)
            return true
        case .idle, .exiting:
            return false
        }
    }

    /// 动画器真实退场完成回调核对：
    /// 必须同时满足：
    /// 1. 终点为 `.end`（取消回到 `.start` 或中途停在 `.current` 绝不卸载）；
    /// 2. `sessionID` 与当前会话一致（旧会话迟到回调绝不卸载新开的目录）；
    /// 3. 当前状态为 `.exiting` 且 `closeToken` 一致。
    /// 通过后置回 `.idle`，返回已完成的退出意图供调用方同步卸载 `rendered`。
    @discardableResult
    mutating func completeExit(
        sessionID incomingID: Int,
        closeToken incomingToken: Int,
        endpoint: ReaderCatalogTransitionEndpoint
    ) -> ReaderCatalogExitIntent? {
        guard endpoint == .end,
              incomingID == sessionID,
              case let .exiting(intent, expectedToken) = phase,
              incomingToken == expectedToken else {
            return nil
        }
        phase = .idle
        return intent
    }

    /// 强制终止当前会话（如切换其他面板、阅读器关闭或外部硬重置），使一切在途回调失效。
    mutating func invalidate() {
        sessionID += 1
        phase = .idle
    }
}

extension ReaderPanelTransitionState {
    /// 打开全屏目录并原子锁定方向与会话 ID。
    @discardableResult
    mutating func openCatalog(
        _ panel: Panel,
        direction: ReaderCatalogDismissDirection,
        session: inout ReaderCatalogTransitionSession
    ) -> Int {
        applyOpen(panel)
        return session.beginOpen(direction: direction)
    }

    /// 受理一次目录退出意图（单次意图锁）：
    /// 若当前目录已处于退场中或未打开，返回 `nil` 拒绝重复退场；
    /// 否则调用 `applyClose()`（保持 `rendered` 挂载直至真实动画完成回调）并记录退出意图与令牌。
    @discardableResult
    mutating func beginCatalogExit(
        catalogPanel: Panel,
        intent: ReaderCatalogExitIntent,
        session: inout ReaderCatalogTransitionSession
    ) -> Int? {
        guard rendered == catalogPanel, session.isOpenOrOpening else {
            return nil
        }
        let closeToken = applyClose()
        guard session.beginExit(intent: intent, closeToken: closeToken) else {
            return nil
        }
        return closeToken
    }

    /// 在动画器真实完成回调中核对终点、会话 ID、令牌和预期状态后卸载目录（不使用固定 300 ms 延迟猜测）。
    @discardableResult
    mutating func completeCatalogExit(
        sessionID: Int,
        closeToken: Int,
        endpoint: ReaderCatalogTransitionEndpoint,
        session: inout ReaderCatalogTransitionSession,
        navigation: inout ReaderPanelNavigation<Panel>
    ) -> ReaderCatalogExitIntent? {
        guard let intent = session.completeExit(
            sessionID: sessionID,
            closeToken: closeToken,
            endpoint: endpoint
        ) else {
            return nil
        }
        _ = retireIfMatching(token: closeToken, navigation: &navigation)
        return intent
    }
}
