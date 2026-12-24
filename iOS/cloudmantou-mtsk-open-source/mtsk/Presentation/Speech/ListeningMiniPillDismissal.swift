//
//  ListeningMiniPillDismissal.swift
//  mtsk
//
//  听书统一 L3：悬浮胶囊的「关闭」可以撤销。
//  以前点 × 立即停止会话，误触就丢了播放状态。现在点 × 先暂停并收起胶囊、底部出撤销条；
//  几秒内点撤销恢复原样（原来在播就接着播），过时才真正停止。
//  等待期间如果用户从别处恢复了播放、或打开了播放页，就放弃这次关闭：不停止，胶囊照常出现。
//

import Combine
import Foundation

@MainActor
final class ListeningMiniPillDismissal: ObservableObject {
    static let shared = ListeningMiniPillDismissal()
    /// 默认参数在非隔离上下文求值，常量本身不需要主线程隔离。
    nonisolated static let undoWindow: TimeInterval = 4

    struct Pending: Equatable, Identifiable {
        let id: UUID
        let kind: ActiveMiniPillKind
        let bookTitle: String
    }

    @Published private(set) var pending: Pending?

    private var undoAction: (() -> Void)?
    private var commitAction: (() -> Void)?
    private var commitTask: Task<Void, Never>?
    private var abandonWatch: AnyCancellable?

    /// 这种胶囊正在等待撤销：根视图据此先不显示它。
    func isSuppressing(_ kind: ActiveMiniPillKind) -> Bool {
        pending?.kind == kind
    }

    /// 开始一次可撤销的关闭。已有一次在等待时，先把它立刻执行掉（只保留一个撤销条）。
    /// - Parameter abandonWhen: 发出 true 时放弃这次关闭（例如会话又开始出声、播放页被打开）。
    func begin(
        kind: ActiveMiniPillKind,
        bookTitle: String,
        window: TimeInterval = ListeningMiniPillDismissal.undoWindow,
        undo: @escaping () -> Void,
        commit: @escaping () -> Void,
        abandonWhen: AnyPublisher<Bool, Never>
    ) {
        commitNow()
        let id = UUID()
        pending = Pending(id: id, kind: kind, bookTitle: bookTitle)
        undoAction = undo
        commitAction = commit
        abandonWatch = abandonWhen
            .removeDuplicates()
            .filter { $0 }
            .sink { [weak self] _ in self?.abandon(id: id) }
        let nanoseconds = UInt64(max(window, 0.05) * 1_000_000_000)
        commitTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            self?.commit(id: id)
        }
    }

    func undo() {
        guard pending != nil else { return }
        let action = undoAction
        clear()
        action?()
    }

    /// 立即执行等待中的关闭（新的关闭开始时、或测试里用）。
    func commitNow() {
        guard let id = pending?.id else { return }
        commit(id: id)
    }

    private func commit(id: UUID) {
        guard pending?.id == id else { return }
        let action = commitAction
        clear()
        action?()
    }

    private func abandon(id: UUID) {
        guard pending?.id == id else { return }
        clear()
    }

    private func clear() {
        commitTask?.cancel()
        commitTask = nil
        abandonWatch = nil
        undoAction = nil
        commitAction = nil
        pending = nil
    }
}

// MARK: - 两种会话的关闭方式

extension ListeningMiniPillDismissal {
    /// 本地全屏阅读器独立呈现播放页，不会触发全局会话的呈现通知。
    func readAloudPlayerDidOpen() {
        if pending?.kind == .readAloud { clear() }
    }

    /// 朗读：先暂停（暂停本身会存进度），过时再 stop；只停同一本书的会话。
    func dismissReadAloud(_ session: ReadAloudSessionStore, window: TimeInterval = ListeningMiniPillDismissal.undoWindow) {
        let wasActive = session.isMiniPillActivelyPlaying
        let bookID = session.readAloudBookID
        if wasActive { session.pause() }
        begin(
            kind: .readAloud,
            bookTitle: session.bookTitle,
            window: window,
            undo: {
                guard wasActive, session.readAloudBookID == bookID else { return }
                session.resume()
            },
            commit: {
                guard session.readAloudBookID == bookID else { return }
                session.stop()
            },
            abandonWhen: session.$phase
                .combineLatest(session.$isFullPlayerPresented)
                .map { phase, presented in phase == .playing || presented }
                .eraseToAnyPublisher()
        )
    }

    /// 有声书：先暂停，过时再停止并保存进度；期间换了别的书（会话变了）就不动。
    func dismissAudioBook(_ store: AudioBookSessionStore, window: TimeInterval = ListeningMiniPillDismissal.undoWindow) {
        guard let viewModel = store.activeViewModel else { return }
        let wasActive = store.isMiniPillActivelyPlaying
        if wasActive { viewModel.pause() }
        begin(
            kind: .audioBook,
            bookTitle: viewModel.bookTitle,
            window: window,
            undo: { [weak viewModel] in
                guard wasActive, let viewModel, store.activeViewModel === viewModel else { return }
                viewModel.resume()
            },
            commit: { [weak viewModel] in
                guard let viewModel, store.activeViewModel === viewModel else { return }
                store.stop(savingProgress: true)
            },
            abandonWhen: viewModel.$isPlaying
                .combineLatest(store.$isFullPlayerPresented)
                .map { playing, presented in playing || presented }
                .eraseToAnyPublisher()
        )
    }
}
