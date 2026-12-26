import Foundation

final class PluginValidityTracker: @unchecked Sendable {
    private let lock = NSLock()
    private var searchValidPlugins: Set<String> = []

    func markSearchValid(_ pluginName: String) {
        lock.lock()
        searchValidPlugins.insert(pluginNameKey(pluginName))
        lock.unlock()
    }

    func isSearchValid(_ pluginName: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        return searchValidPlugins.contains(pluginNameKey(pluginName))
    }

    func reset() {
        lock.lock()
        searchValidPlugins.removeAll()
        lock.unlock()
    }
}
