//
//  ExploreInfoStore.swift
//  mtsk
//
//  新版发现筛选的 `infoMap`：每个书源一份「控件标题 → 当前值」，重启后保留。
//  脚本里读写的是 `infoMap[title]`，这里只负责持久化。
//

import Foundation

final class ExploreInfoStore: @unchecked Sendable {
    static let shared = ExploreInfoStore()

    private let defaults: UserDefaults
    private let lock = NSLock()
    private let prefix = "exploreInfo."

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func infoMap(forSource sourceKey: String) -> [String: String] {
        lock.lock()
        defer { lock.unlock() }
        guard let data = defaults.data(forKey: prefix + sourceKey),
              let decoded = try? JSONDecoder().decode([String: String].self, from: data) else {
            return [:]
        }
        return decoded
    }

    func save(_ infoMap: [String: String], forSource sourceKey: String) {
        lock.lock()
        defer { lock.unlock() }
        if infoMap.isEmpty {
            defaults.removeObject(forKey: prefix + sourceKey)
        } else if let data = try? JSONEncoder().encode(infoMap) {
            defaults.set(data, forKey: prefix + sourceKey)
        }
    }

    func jsonString(forSource sourceKey: String) -> String {
        let map = infoMap(forSource: sourceKey)
        guard let data = try? JSONEncoder().encode(map), let text = String(data: data, encoding: .utf8) else {
            return "{}"
        }
        return text
    }
}
