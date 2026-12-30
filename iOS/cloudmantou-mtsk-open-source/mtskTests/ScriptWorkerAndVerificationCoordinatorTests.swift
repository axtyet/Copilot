import Foundation
import XCTest
@testable import mtsk

final class ScriptWorkerAndVerificationCoordinatorTests: XCTestCase {
    func testRuntimeDeadlineReportsTimeoutInsteadOfCancellation() async throws {
        let current = AppEnvironment.current
        let environment = AppEnvironment(
            buildFlavor: current.buildFlavor,
            maxSearchConcurrency: current.maxSearchConcurrency,
            maxChapterPageCount: current.maxChapterPageCount,
            requestTimeout: current.requestTimeout,
            javaScriptTimeout: 0.1
        )
        let runtime = JSRuntime(environment: environment, cryptoBridge: CryptoBridge())
        do {
            _ = try await runtime.evaluate(
                script: "const end = Date.now() + 350; while (Date.now() < end) {} 'done';",
                config: [:], params: [:], result: nil
            )
            XCTFail("Expected a script timeout")
        } catch ReaderError.jsTimeout {
            // The timer owns the error even when cancellation wakes the worker.
        }
    }

    func testScriptWorkerPoolRunsOnDedicatedLargeStackThreadAndPropagatesCancellation() async throws {
        let pool = ScriptWorkerPool(maxWorkers: 2, stackSize: ScriptWorkerPool.defaultStackSize, idleTimeout: 2)

        let info = try await pool.run { () -> (isWorker: Bool, isMain: Bool, stackSize: Int) in
            (ScriptWorkerPool.isOnWorkerThread, Thread.isMainThread, Thread.current.stackSize)
        }
        XCTAssertTrue(info.isWorker)
        XCTAssertFalse(info.isMain)
        XCTAssertGreaterThanOrEqual(info.stackSize, ScriptWorkerPool.defaultStackSize)

        // 取消外层 Swift Task 时，工作线程内的监听回调与取消标记必须立即感知。
        let started = DispatchSemaphore(value: 0)
        let observedCancel = DispatchSemaphore(value: 0)
        let task = Task {
            try await pool.run {
                let waitGate = DispatchSemaphore(value: 0)
                let id = ScriptWorkerPool.addCurrentCancellationObserver {
                    observedCancel.signal()
                    waitGate.signal()
                }
                defer { ScriptWorkerPool.removeCurrentCancellationObserver(id) }
                started.signal()
                _ = waitGate.wait(timeout: .now() + .seconds(5))
                try ScriptWorkerPool.checkCurrentCancellation()
                return "unexpected"
            }
        }

        XCTAssertEqual(started.wait(timeout: .now() + .seconds(2)), .success)
        task.cancel()
        XCTAssertEqual(observedCancel.wait(timeout: .now() + .seconds(2)), .success)

        do {
            _ = try await task.value
            XCTFail("Expected CancellationError")
        } catch is CancellationError {
            // 预期结果
        }
    }

    func testVerificationCoordinatorCoalescesSameSourceAndRejectsDifferentSource() async {
        let coordinator = SourceBrowserVerificationCoordinator()
        let presenterEntered = DispatchSemaphore(value: 0)
        let releasePresenter = DispatchSemaphore(value: 0)

        final class CounterBox: @unchecked Sendable {
            private let lock = NSLock()
            private var value = 0
            func increment() -> Int {
                lock.lock()
                defer { lock.unlock() }
                value += 1
                return value
            }
            var count: Int {
                lock.lock()
                defer { lock.unlock() }
                return value
            }
        }
        let presentCount = CounterBox()

        let presenter: @MainActor (SourceBrowserVerificationRequest) async -> SourceBrowserVerificationOutcome = { request in
            _ = presentCount.increment()
            presenterEntered.signal()
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    _ = releasePresenter.wait(timeout: .now() + .seconds(5))
                    continuation.resume()
                }
            }
            return SourceBrowserVerificationOutcome(body: "<html>ok:\(request.sourceKey)</html>", action: .confirm)
        }

        let sourceARequest1 = SourceBrowserVerificationRequest(
            sourceKey: "https://source-a.example",
            sourceName: "书源A",
            url: "https://source-a.example/search?q=1",
            title: "CF验证",
            verificationEnable: true,
            refetchAfterSuccess: true,
            userAgent: nil
        )
        let sourceARequest2 = SourceBrowserVerificationRequest(
            sourceKey: "https://source-a.example",
            sourceName: "书源A",
            url: "https://source-a.example/search?q=1",
            title: "CF验证",
            verificationEnable: true,
            refetchAfterSuccess: true,
            userAgent: nil
        )
        let sourceBRequest = SourceBrowserVerificationRequest(
            sourceKey: "https://source-b.example",
            sourceName: "书源B",
            url: "https://source-b.example/search?q=1",
            title: "CF验证",
            verificationEnable: true,
            refetchAfterSuccess: true,
            userAgent: nil
        )

        let leaderTask = Task.detached(priority: .userInitiated) {
            coordinator.verifySynchronously(sourceARequest1, timeout: 5, present: presenter)
        }

        XCTAssertEqual(presenterEntered.wait(timeout: .now() + .seconds(2)), .success)

        // 异源并发：立即返回 busyWithOtherSource，不重复弹窗也不返回空正文。
        let otherResult = await Task.detached(priority: .userInitiated) {
            coordinator.verifySynchronously(sourceBRequest, timeout: 5, present: presenter)
        }.value
        XCTAssertEqual(otherResult, .busyWithOtherSource(activeSourceName: "书源A"))

        // 同源并发：合并等待同一窗口，验证完成后共享结果。
        let coalescedTask = Task.detached(priority: .userInitiated) {
            // 首次取消检查在分配角色前。等同源请求进入会话等待后才允许弹窗结束。
            var preflight = true
            return coordinator.verifySynchronously(
                sourceARequest2,
                timeout: 5,
                isCancelled: {
                    if !preflight { releasePresenter.signal() }
                    preflight = false
                    return false
                },
                present: presenter
            )
        }

        let leaderResult = await leaderTask.value
        let coalescedResult = await coalescedTask.value

        let expectedOutcome = SourceBrowserVerificationOutcome(
            body: "<html>ok:https://source-a.example</html>",
            action: .confirm
        )
        XCTAssertEqual(leaderResult, .completed(expectedOutcome))
        XCTAssertEqual(coalescedResult, .coalesced(expectedOutcome, leaderURL: sourceARequest1.url))
        XCTAssertEqual(presentCount.count, 1)
    }

    func testVerificationCoordinatorRespectsForegroundAuthExclusion() async {
        let coordinator = SourceBrowserVerificationCoordinator()
        let request = SourceBrowserVerificationRequest(
            sourceKey: "https://source-c.example",
            sourceName: "书源C",
            url: "https://source-c.example/check",
            title: "CF验证",
            verificationEnable: true,
            refetchAfterSuccess: true,
            userAgent: nil
        )

        let result = await Task.detached(priority: .userInitiated) {
            coordinator.verifySynchronously(
                request,
                timeout: 2,
                canPresentForeground: { false },
                present: { _ in
                    XCTFail("Presenter must not run while foreground login sheet is active")
                    return .cancelled
                }
            )
        }.value

        XCTAssertEqual(result, .busyWithOtherSource(activeSourceName: nil))
    }

    func testJSRuntimeStartBrowserAwaitThrowsOnDifferentSourceConflictInsteadOfEmptyBody() async throws {
        let coordinator = SourceBrowserVerificationCoordinator()
        let runtime = JSRuntime(
            environment: .current,
            cryptoBridge: CryptoBridge(),
            verificationCoordinator: coordinator
        )
        let presenterEntered = DispatchSemaphore(value: 0)
        let releasePresenter = DispatchSemaphore(value: 0)
        runtime.verificationBrowserPresenter = { _ in
            presenterEntered.signal()
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    _ = releasePresenter.wait(timeout: .now() + .seconds(5))
                    continuation.resume()
                }
            }
            return SourceBrowserVerificationOutcome(body: "<html>verified</html>", action: .confirm)
        }

        let sourceAConfig: [String: Any] = ["bookSourceUrl": "https://cf-a.example", "bookSourceName": "源A"]
        let sourceBConfig: [String: Any] = ["bookSourceUrl": "https://cf-b.example", "bookSourceName": "源B"]

        let leaderTask = Task {
            try await ScriptWorkerPool.shared.run {
                try runtime.evaluateSync(
                    script: "var r = _nativeStartBrowserAwait('https://cf-a.example/1', 'CF', true, ''); return r.body();",
                    config: sourceAConfig,
                    params: [:],
                    result: nil
                ) as? String
            }
        }

        XCTAssertEqual(presenterEntered.wait(timeout: .now() + .seconds(2)), .success)

        // 异源调用必须抛出明确错误，而不是返回空字符串诱发书源脚本死循环重试。
        do {
            _ = try await ScriptWorkerPool.shared.run {
                try runtime.evaluateSync(
                    script: "var r = _nativeStartBrowserAwait('https://cf-b.example/1', 'CF', true, ''); return r.body();",
                    config: sourceBConfig,
                    params: [:],
                    result: nil
                )
            }
            XCTFail("Expected different-source startBrowserAwait to throw JS error")
        } catch ReaderError.javaScriptExecutionFailed(let message) {
            XCTAssertTrue(message.contains("正在进行验证"), "Unexpected message: \(message)")
        }

        releasePresenter.signal()
        let leaderBody = try await leaderTask.value
        XCTAssertEqual(leaderBody, "<html>verified</html>")
    }

    func testScriptWorkerPoolSpawnsAdditionalWorkerWhenBurstArrivesDuringIdleWake() async throws {
        let pool = ScriptWorkerPool(maxWorkers: 2, stackSize: ScriptWorkerPool.defaultStackSize, idleTimeout: 2)
        // 先预热 1 条空闲工作线程
        let warmup = try await pool.run { ScriptWorkerPool.isOnWorkerThread }
        XCTAssertTrue(warmup)

        // 同时提交 1 个阻塞任务和 1 个快速任务，必须启用第 2 条线程而不能卡在阻塞任务后。
        let firstStarted = DispatchSemaphore(value: 0)
        let releaseFirst = DispatchSemaphore(value: 0)
        let firstTask = Task {
            try await pool.run {
                firstStarted.signal()
                _ = releaseFirst.wait(timeout: .now() + .seconds(5))
                return "first"
            }
        }
        let secondTask = Task {
            try await pool.run { "second" }
        }

        let secondResult = try await secondTask.value
        XCTAssertEqual(secondResult, "second")
        releaseFirst.signal()
        let firstResult = try await firstTask.value
        XCTAssertEqual(firstResult, "first")
        _ = firstStarted
    }

    func testVerificationCoordinatorHoldsSlotUntilCancelledPresenterFinishesDismissal() async {
        let coordinator = SourceBrowserVerificationCoordinator()
        let presenterEntered = DispatchSemaphore(value: 0)
        let allowDismissFinish = DispatchSemaphore(value: 0)
        let cancellation = ScriptExecutionCancellation()

        let presenter: @MainActor (SourceBrowserVerificationRequest) async -> SourceBrowserVerificationOutcome = { _ in
            presenterEntered.signal()
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
                DispatchQueue.global(qos: .userInitiated).async {
                    _ = allowDismissFinish.wait(timeout: .now() + .seconds(5))
                    continuation.resume()
                }
            }
            return .cancelled
        }

        let requestA = SourceBrowserVerificationRequest(
            sourceKey: "https://dismiss-a.example",
            sourceName: "源A",
            url: "https://dismiss-a.example/1",
            title: "CF",
            verificationEnable: true,
            refetchAfterSuccess: true,
            userAgent: nil
        )
        let requestB = SourceBrowserVerificationRequest(
            sourceKey: "https://dismiss-b.example",
            sourceName: "源B",
            url: "https://dismiss-b.example/1",
            title: "CF",
            verificationEnable: true,
            refetchAfterSuccess: true,
            userAgent: nil
        )

        let leaderTask = Task.detached(priority: .userInitiated) {
            coordinator.verifySynchronously(
                requestA,
                timeout: 5,
                isCancelled: { cancellation.isCancelled },
                present: presenter
            )
        }

        XCTAssertEqual(presenterEntered.wait(timeout: .now() + .seconds(2)), .success)
        cancellation.cancel()

        let leaderOutcome = await leaderTask.value
        XCTAssertEqual(leaderOutcome, .cancelled)

        // 退场尚未完成前，新请求必须看到 busy，避免撞上 UIKit dismiss 动画导致静默丢弹窗。
        let duringDismiss = await Task.detached(priority: .userInitiated) {
            coordinator.verifySynchronously(requestB, timeout: 1, present: { _ in
                SourceBrowserVerificationOutcome(body: "ok", action: .confirm)
            })
        }.value
        XCTAssertEqual(duringDismiss, .busyWithOtherSource(activeSourceName: "源A"))

        // 退场结束后，新请求应正常拉起并完成。
        allowDismissFinish.signal()
        try? await Task.sleep(nanoseconds: 100_000_000)

        let afterDismiss = await Task.detached(priority: .userInitiated) {
            coordinator.verifySynchronously(requestB, timeout: 2, present: { _ in
                SourceBrowserVerificationOutcome(body: "ok", action: .confirm)
            })
        }.value
        XCTAssertEqual(
            afterDismiss,
            .completed(SourceBrowserVerificationOutcome(body: "ok", action: .confirm))
        )
    }
}
