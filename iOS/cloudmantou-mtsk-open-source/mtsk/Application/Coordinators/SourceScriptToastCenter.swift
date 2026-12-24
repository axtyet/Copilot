//
//  SourceScriptToastCenter.swift
//  mtsk
//
//  书源脚本 java.toast / java.longToast 的呈现出口（对标 Android
//  `appCtx.toastOnUi`）。JSRuntime 只负责投递（每条都已写入运行日志），
//  这里决定是否显示：
//  - 只显示前台书源的提示。前台范围由正在操作该书源的页面登记（目前是
//    登录表单）；后台搜索、书源检测等不在范围内，只留日志，避免刷屏。
//  - 同一文案短时间内只显示一次；排队上限固定，新提示到来时把当前提示
//    缩短到最短可读时长，让结论性提示（如“登录成功”）及时出现。
//  - 呈现宿主可叠放（根视图 + 登录弹窗），只有最上层宿主渲染，
//    弹窗关闭后未显示完的提示回到根视图继续显示。
//

import Combine
import Foundation

@MainActor
final class SourceScriptToastCenter: ObservableObject {
    struct Toast: Identifiable, Equatable {
        let id: UUID
        let message: String
        let isLong: Bool
    }

    /// Android Toast.LENGTH_SHORT / LENGTH_LONG。
    static let shortDuration: TimeInterval = 2
    static let longDuration: TimeInterval = 3.5
    static let minimumVisibleDuration: TimeInterval = 1.2
    static let duplicateWindow: TimeInterval = 4
    static let maxPending = 3

    @Published private(set) var current: Toast?
    @Published private(set) var activeHostID: UUID?
    private(set) var pending: [Toast] = []

    private var foregroundScopes: [UUID: String] = [:]
    private var hostStack: [UUID] = []
    private var lastShownAt: [String: Date] = [:]
    private var currentShownAt: Date?
    private var advanceTask: Task<Void, Never>?
    private let now: () -> Date

    init(now: @escaping () -> Date = Date.init) {
        self.now = now
    }

    /// 与 JSRuntime 绑定书源身份的规则一致：bookSourceUrl 优先，空则用书源名。
    nonisolated static func scopeKey(bookSourceUrl: String, bookSourceName: String) -> String {
        let url = bookSourceUrl.trimmingCharacters(in: .whitespacesAndNewlines)
        return url.isEmpty ? bookSourceName.trimmingCharacters(in: .whitespacesAndNewlines) : url
    }

    // MARK: - Foreground scopes

    func beginForegroundScope(sourceKey: String) -> UUID {
        let token = UUID()
        foregroundScopes[token] = sourceKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return token
    }

    /// 范围结束只停止接收新提示，已接收的提示照常显示完。
    func endForegroundScope(_ token: UUID) {
        foregroundScopes.removeValue(forKey: token)
    }

    // MARK: - Presentation hosts

    func registerHost() -> UUID {
        let id = UUID()
        hostStack.append(id)
        activeHostID = id
        return id
    }

    func unregisterHost(_ id: UUID) {
        hostStack.removeAll { $0 == id }
        activeHostID = hostStack.last
    }

    // MARK: - Posting

    /// 返回 true 表示已显示或进入队列。
    @discardableResult
    func post(_ request: JSRuntime.ToastRequest) -> Bool {
        guard let sourceKey = request.sourceKey?.trimmingCharacters(in: .whitespacesAndNewlines),
              !sourceKey.isEmpty,
              foregroundScopes.values.contains(sourceKey) else {
            return false
        }
        let message = request.message.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !message.isEmpty, !isDuplicate(message) else { return false }

        let toast = Toast(id: UUID(), message: message, isLong: request.isLong)
        guard current != nil else {
            show(toast)
            return true
        }
        pending.append(toast)
        if pending.count > Self.maxPending {
            pending.removeFirst(pending.count - Self.maxPending)
        }
        let visible = currentShownAt.map { now().timeIntervalSince($0) } ?? 0
        scheduleAdvance(after: max(Self.minimumVisibleDuration - visible, 0))
        return true
    }

    /// 结束当前提示并显示下一条（计时器到期时调用）。
    func dismissCurrent() {
        advanceTask?.cancel()
        advanceTask = nil
        current = nil
        currentShownAt = nil
        guard !pending.isEmpty else { return }
        show(pending.removeFirst())
    }

    private func isDuplicate(_ message: String) -> Bool {
        if current?.message == message || pending.contains(where: { $0.message == message }) {
            return true
        }
        guard let last = lastShownAt[message] else { return false }
        return now().timeIntervalSince(last) < Self.duplicateWindow
    }

    private func show(_ toast: Toast) {
        let shownAt = now()
        current = toast
        currentShownAt = shownAt
        lastShownAt = lastShownAt.filter { shownAt.timeIntervalSince($0.value) < Self.duplicateWindow }
        lastShownAt[toast.message] = shownAt
        scheduleAdvance(after: toast.isLong ? Self.longDuration : Self.shortDuration)
    }

    private func scheduleAdvance(after seconds: TimeInterval) {
        advanceTask?.cancel()
        advanceTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.dismissCurrent()
        }
    }
}
