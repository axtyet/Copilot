import Foundation

/// A suspension grants one resume. All state belongs to the main actor.
/// A cancelled operation may already be executing, so use the same serial
/// queue as teardown and discard its result even if it finishes successfully.
@MainActor
final class SceneResume {
    private var pending = false
    private var work: DispatchWorkItem?
    private var generation: UInt64 = 0
    var running: Bool { work != nil }

    func invalidate(suspended: Bool = false) {
        generation &+= 1
        work?.cancel()
        work = nil
        pending = suspended
    }

    /// Grant the one resume for a suspension whose work became ready later
    /// (for example, exploit initialization finishing after backgrounding).
    func grantResume() {
        pending = true
    }

    @discardableResult
    func start(on queue: DispatchQueue, operation: @escaping @Sendable () -> Int32,
               finish: @escaping @MainActor (Int32) -> Void) -> Bool {
        guard pending, work == nil else { return false }
        pending = false
        let ticket = generation
        let item = DispatchWorkItem { @Sendable [weak self] in
            let result = operation()
            DispatchQueue.main.async {
                guard let self, self.generation == ticket else { return }
                self.work = nil
                finish(result)
            }
        }
        work = item
        queue.async(execute: item)
        return true
    }
}
