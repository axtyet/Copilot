import Foundation

/// Cross-thread cancellation flag shared between the UI and the install engine.
/// A tiny object is simpler and safer to pass through escaping contexts than
/// an `@escaping () -> Bool` closure (the closure path crashed in Release).
final class CancelToken {
    private let lock = NSLock()
    private var cancelled = false
    private var abortHandler: (() -> Void)?

    /// Registers a one-shot abort action used to close the active transport so a
    /// blocking FFI call returns immediately when the user cancels.
    func setAbortHandler(_ handler: @escaping () -> Void) {
        lock.lock()
        if cancelled {
            lock.unlock()
            handler()
            return
        }
        abortHandler = handler
        lock.unlock()
    }

    func clearAbortHandler() {
        lock.lock()
        abortHandler = nil
        lock.unlock()
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let handler = abortHandler
        abortHandler = nil
        lock.unlock()
        handler?()
    }

    var isCancelled: Bool {
        lock.lock()
        defer { lock.unlock() }
        return cancelled
    }
}
