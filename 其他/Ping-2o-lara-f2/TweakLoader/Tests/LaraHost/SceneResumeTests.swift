import Foundation

@main
struct SceneResumeTests {
    @MainActor static func main() async {
        let queue = DispatchQueue(label: "SceneResumeTests.serial")
        let resume = SceneResume()
        let release = DispatchSemaphore(value: 0)
        let unexpected: @MainActor (Int32) -> Void = { _ in preconditionFailure("Stale completion") }
        precondition(!resume.start(on: queue, operation: { 0 }, finish: unexpected))
        resume.invalidate(suspended: true)
        await withCheckedContinuation { started in
            precondition(resume.start(on: queue, operation: {
                dispatchPrecondition(condition: .notOnQueue(.main))
                started.resume()
                precondition(release.wait(timeout: .now() + 5) == .success)
                return 0
            }, finish: unexpected))
        }
        // The main actor remains responsive while the first operation blocks.
        precondition(resume.running)
        precondition(!resume.start(on: queue, operation: { 0 }, finish: unexpected))
        resume.invalidate(suspended: true)
        // A second interruption cancels queued work before it starts.
        precondition(resume.start(on: queue, operation: { preconditionFailure("Cancelled work ran") }, finish: unexpected))
        resume.invalidate(suspended: true)
        let result = await withCheckedContinuation { completion in
            precondition(resume.start(on: queue, operation: { -1 }) { result in
                dispatchPrecondition(condition: .onQueue(.main))
                completion.resume(returning: result)
            })
            release.signal()
        }
        precondition(result == -1 && !resume.running)
        precondition(!resume.start(on: queue, operation: { 0 }, finish: unexpected))
        // Late readiness (exploit finishing after suspension) can grant one resume.
        resume.invalidate()
        resume.grantResume()
        let granted = await withCheckedContinuation { completion in
            precondition(resume.start(on: queue, operation: { 7 }) { value in
                dispatchPrecondition(condition: .onQueue(.main))
                completion.resume(returning: value)
            })
        }
        precondition(granted == 7 && !resume.running)
        precondition(!resume.start(on: queue, operation: { 0 }, finish: unexpected))
        print("Scene resume checks passed")
    }
}
