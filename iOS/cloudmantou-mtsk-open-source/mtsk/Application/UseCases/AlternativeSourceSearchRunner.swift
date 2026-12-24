//
//  AlternativeSourceSearchRunner.swift
//  mtsk
//
//  换源候选搜索的共用执行器：阅读器 / 详情页 / 目录页各持一个，
//  统一流式进度、取消（保留已收到结果）和失败透传，不再各写一份。
//

import Foundation

@MainActor
final class AlternativeSourceSearchRunner {
    private var task: Task<[AlternativeSource], Error>?
    private var activeID: UUID?
    private var sessionID = UUID()
    private var activeRetryID: UUID?
    private var retryTask: Task<Bool, Never>?
    private var activeRetryStateHandler: (@MainActor (String?) -> Void)?

    var isRunning: Bool { task != nil }

    /// 运行一次候选搜索。`onProgress` 在主线程回调，只在运行期间有效。
    /// 返回最终候选；被取消时抛出 `CancellationError`，调用方保留已流式收到的结果。
    func run(
        useCase: any SwitchBookSourceUseCaseProtocol,
        title: String,
        author: String?,
        currentSourceID: String,
        expectedSourceType: String?,
        forceRefresh: Bool,
        onProgress: @escaping @MainActor (CandidateSearchProgress) -> Void
    ) async throws -> [AlternativeSource] {
        cancel()
        let id = UUID()
        activeID = id
        let newTask = Task<[AlternativeSource], Error> { [weak self] in
            try await useCase.matchCandidates(
                title: title,
                author: author,
                currentSourceID: currentSourceID,
                expectedSourceType: expectedSourceType,
                forceRefresh: forceRefresh,
                onProgress: { [weak self] progress in
                    Task { @MainActor [weak self] in
                        guard self?.activeID == id else { return }
                        onProgress(progress)
                    }
                }
            )
        }
        task = newTask
        defer {
            if activeID == id { task = nil; activeID = nil }
        }
        let result = try await withTaskCancellationHandler {
            try await newTask.value
        } onCancel: {
            newTask.cancel()
        }
        try Task.checkCancellation()
        guard activeID == id else { throw CancellationError() }
        return result
    }

    /// 极简单飞单源重试（对标 Legado ChangeBookSourceViewModel.startSearch(origin)）：
    /// 同一时间只保留最新一次单源重搜，前一个直接取消；结果返回后仅按 sourceID 局部替换当前列表并同步刷新缓存。
    @discardableResult
    func retrySingleSource(
        sourceID: String,
        useCase: any SwitchBookSourceUseCaseProtocol,
        title: String,
        author: String?,
        currentSourceID: String,
        expectedSourceType: String?,
        expectedBookKey: String,
        currentBookKey: @escaping @MainActor () -> String?,
        disabledSourceIDs: @escaping @MainActor () -> Set<String>,
        readCurrentState: @escaping @MainActor () -> (candidates: [AlternativeSource], unmatched: [UnmatchedSwitchSource]),
        applyMergedState: @escaping @MainActor (_ candidates: [AlternativeSource], _ unmatched: [UnmatchedSwitchSource]) -> Void,
        onRetryingChanged: @escaping @MainActor (_ sourceID: String?) -> Void
    ) async -> Bool {
        guard task == nil,
              !disabledSourceIDs().contains(sourceID),
              currentBookKey() == expectedBookKey else {
            return false
        }

        retryTask?.cancel()
        let expectedSessionID = sessionID
        let retryID = UUID()
        activeRetryID = retryID
        activeRetryStateHandler = onRetryingChanged
        onRetryingChanged(sourceID)

        let innerTask = Task<Bool, Never> { @MainActor [weak self] in
            guard let self else { return false }
            defer {
                if self.activeRetryID == retryID {
                    let handler = self.activeRetryStateHandler
                    self.activeRetryID = nil
                    self.retryTask = nil
                    self.activeRetryStateHandler = nil
                    handler?(nil)
                }
            }

            let result: SingleSourceRetryResult
            do {
                result = try await useCase.retrySingleSource(
                    sourceID: sourceID,
                    title: title,
                    author: author,
                    currentSourceID: currentSourceID,
                    expectedSourceType: expectedSourceType
                )
            } catch {
                return false
            }

            guard !Task.isCancelled,
                  !result.wasCancelled,
                  self.sessionID == expectedSessionID,
                  self.activeRetryID == retryID,
                  currentBookKey() == expectedBookKey,
                  !disabledSourceIDs().contains(sourceID) else {
                return false
            }

            let live = readCurrentState()
            let disabled = disabledSourceIDs()
            var mergedCandidates = live.candidates.filter { $0.sourceID != sourceID && !disabled.contains($0.sourceID) }
            var seen = Set(mergedCandidates.map(\.id))
            for candidate in result.matchedCandidates where !disabled.contains(candidate.sourceID) {
                if seen.insert(candidate.id).inserted {
                    mergedCandidates.append(candidate)
                }
            }
            var mergedUnmatched = live.unmatched.filter { $0.sourceID != sourceID && !disabled.contains($0.sourceID) }
            if result.matchedCandidates.isEmpty, let unmatched = result.unmatchedSource {
                mergedUnmatched.insert(unmatched, at: 0)
            }

            applyMergedState(mergedCandidates, mergedUnmatched)

            _ = await useCase.storeCandidatesSnapshot(
                mergedCandidates,
                unmatchedSources: mergedUnmatched,
                title: title,
                author: author,
                currentSourceID: currentSourceID,
                expectedSourceType: expectedSourceType,
                shouldStore: { [weak self] in
                    guard let self else { return false }
                    guard self.sessionID == expectedSessionID else { return false }
                    guard self.activeRetryID == retryID else { return false }
                    guard currentBookKey() == expectedBookKey else { return false }
                    return !disabledSourceIDs().contains(sourceID)
                }
            )
            return !result.matchedCandidates.isEmpty
        }

        retryTask = innerTask
        return await withTaskCancellationHandler {
            await innerTask.value
        } onCancel: {
            Task { @MainActor [weak self] in
                guard let self, self.activeRetryID == retryID else { return }
                innerTask.cancel()
            }
        }
    }

    func cancel() {
        sessionID = UUID()
        task?.cancel()
        task = nil
        activeID = nil
        let hadActiveRetry = activeRetryID != nil
        let retryHandler = activeRetryStateHandler
        retryTask?.cancel()
        retryTask = nil
        activeRetryID = nil
        activeRetryStateHandler = nil
        if hadActiveRetry {
            retryHandler?(nil)
        }
    }
}
