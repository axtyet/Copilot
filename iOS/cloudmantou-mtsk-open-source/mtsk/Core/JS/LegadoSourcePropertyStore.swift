import Foundation

/// Java properties used by book sources. The native store holds serialized
/// values so no JavaScript object or callback crosses scopes or runs under
/// this lock.
final class LegadoSourcePropertyStore: @unchecked Sendable {
    static let shared = LegadoSourcePropertyStore()

    struct WriteResult {
        enum Status: Int {
            case exceededCapacity = -1
            case conflict = 0
            case updated = 1
        }

        let status: Status
        let previous: String?
    }

    private static let maximumValueBytes = 64 * 1024
    private static let maximumStoreBytes = 4 * 1024 * 1024

    private let lock = NSLock()
    private var scopes: [Data: [Data: String]] = [:]
    private var cost = 0

    func value(scope: String, key: String) -> String? {
        let scope = Data(scope.utf8)
        let key = Data(key.utf8)
        lock.lock()
        defer { lock.unlock() }
        return scopes[scope]?[key]
    }

    func write(scope: String, key: String, value: String?, expected: String?, conditional: Bool) -> WriteResult {
        let valueBytes = value?.utf8.count ?? 0
        guard valueBytes <= Self.maximumValueBytes else {
            return WriteResult(status: .exceededCapacity, previous: nil)
        }
        let scope = Data(scope.utf8)
        let key = Data(key.utf8)
        let entryCost = scope.count + key.count + 64
        lock.lock()
        defer { lock.unlock() }
        let previous = scopes[scope]?[key]
        if conditional {
            let matches = previous.flatMap { previous in
                expected.map { previous.utf8.elementsEqual($0.utf8) }
            } ?? (previous == nil && expected == nil)
            if !matches { return WriteResult(status: .conflict, previous: previous) }
        }
        let oldCost = previous.map { entryCost + $0.utf8.count } ?? 0
        let newCost = value == nil ? 0 : entryCost + valueBytes
        guard cost - oldCost + newCost <= Self.maximumStoreBytes else {
            return WriteResult(status: .exceededCapacity, previous: previous)
        }
        if let value {
            scopes[scope, default: [:]][key] = value
        } else {
            scopes[scope]?[key] = nil
            if scopes[scope]?.isEmpty == true { scopes.removeValue(forKey: scope) }
        }
        cost = cost - oldCost + newCost
        return WriteResult(status: .updated, previous: previous)
    }
}
