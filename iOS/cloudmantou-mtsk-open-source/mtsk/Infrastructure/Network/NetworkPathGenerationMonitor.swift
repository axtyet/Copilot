import Foundation
import Network

/// Lightweight shared network-path generation monitor backed by `NWPathMonitor`.
/// Increments `generation` and notifies registered observers when connectivity
/// drops, recovers, or switches active interface families (e.g. Wi-Fi <-> cellular),
/// allowing HTTP transports to retire stale connection pools and host activity timestamps
/// without harming slow-server protection on a stable path.
final class NetworkPathGenerationMonitor: @unchecked Sendable {
    struct PathSignature: Equatable, Sendable {
        let isSatisfied: Bool
        /// Bitmask: 1 = wifi, 2 = cellular, 4 = wiredEthernet, 8 = other.
        let interfaceMask: UInt8

        static func make(from path: NWPath) -> PathSignature {
            var mask: UInt8 = 0
            if path.usesInterfaceType(.wifi) { mask |= 1 }
            if path.usesInterfaceType(.cellular) { mask |= 2 }
            if path.usesInterfaceType(.wiredEthernet) { mask |= 4 }
            if path.usesInterfaceType(.other) { mask |= 8 }
            return PathSignature(isSatisfied: path.status == .satisfied, interfaceMask: mask)
        }
    }

    static let shared = NetworkPathGenerationMonitor()

    private let lock = NSLock()
    private let queue = DispatchQueue(label: "com.mantou.mtsk.network.pathMonitor", qos: .utility)
    private let monitor: NWPathMonitor?
    private var lastSignature: PathSignature?
    /// 最近路径是否计费（热点等 NWPath.isExpensive）：不进签名相等判定，
    /// 计费翻转不该触发传输层清池，只供预取等流量敏感决策读取。
    private var lastIsExpensive = false
    private var generation: UInt64 = 0
    private var observers: [UUID: @Sendable (UInt64, Bool) -> Void] = [:]

    init(startsSystemMonitor: Bool = true) {
        if startsSystemMonitor {
            let pathMonitor = NWPathMonitor()
            self.monitor = pathMonitor
            pathMonitor.pathUpdateHandler = { [weak self] path in
                let signature = PathSignature.make(from: path)
                self?.handlePathUpdate(signature, isExpensive: path.isExpensive)
            }
            pathMonitor.start(queue: queue)
        } else {
            self.monitor = nil
        }
    }

    deinit {
        monitor?.cancel()
    }

    var currentGeneration: UInt64 {
        lock.lock()
        defer { lock.unlock() }
        return generation
    }

    /// 最近一次路径签名与计费标记；监视器尚未上报时为 nil（调用方按未知保守处理）。
    var currentPathInfo: (signature: PathSignature, isExpensive: Bool)? {
        lock.lock()
        defer { lock.unlock() }
        guard let lastSignature else { return nil }
        return (lastSignature, lastIsExpensive)
    }

    @discardableResult
    func addObserver(_ handler: @escaping @Sendable (_ generation: UInt64, _ isSatisfied: Bool) -> Void) -> UUID {
        let id = UUID()
        lock.lock()
        observers[id] = handler
        lock.unlock()
        return id
    }

    func removeObserver(_ id: UUID) {
        lock.lock()
        observers.removeValue(forKey: id)
        lock.unlock()
    }

    func notifyPathChangeForTesting(isSatisfied: Bool, interfaceMask: UInt8) {
        handlePathUpdate(PathSignature(isSatisfied: isSatisfied, interfaceMask: interfaceMask))
    }

    private func handlePathUpdate(_ signature: PathSignature, isExpensive: Bool = false) {
        let dispatch: (generation: UInt64, handlers: [@Sendable (UInt64, Bool) -> Void])?
        lock.lock()
        lastIsExpensive = isExpensive
        if let previous = lastSignature {
            if previous == signature {
                lock.unlock()
                return
            }
            lastSignature = signature
            generation &+= 1
            dispatch = (generation, Array(observers.values))
        } else {
            lastSignature = signature
            dispatch = nil
        }
        lock.unlock()

        guard let dispatch else { return }
        for handler in dispatch.handlers {
            handler(dispatch.generation, signature.isSatisfied)
        }
    }
}
