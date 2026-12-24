//
//  SourceScoreStore.swift
//  mtsk
//
//  换源评分（移植 Legado SourceConfig）：
//  - 每本书在某个书源上的评分（-1 差 / 0 未评 / 1 好），键为 origin + 书名 + 作者
//  - 每次改评分，把差值累加到该书源的总分，换源列表先按书评分、再按书源总分排序
//

import Foundation

final class SourceScoreStore: @unchecked Sendable {
    static let shared = SourceScoreStore()

    private let defaults: UserDefaults
    private let lock = NSLock()
    private let prefix = "sourceScore."

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
    }

    func bookScore(origin: String, name: String, author: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return defaults.integer(forKey: bookKey(origin, name, author))
    }

    func sourceScore(origin: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        return defaults.integer(forKey: sourceKey(origin))
    }

    /// `score` 是新的绝对评分。书源总分累加的是与旧评分的差值（Legado: score - preScore）。
    func setBookScore(origin: String, name: String, author: String, score: Int) {
        lock.lock()
        defer { lock.unlock() }
        let key = bookKey(origin, name, author)
        let previous = defaults.integer(forKey: key)
        let delta = previous != 0 ? score - previous : score
        defaults.set(defaults.integer(forKey: sourceKey(origin)) + delta, forKey: sourceKey(origin))
        defaults.set(score, forKey: key)
    }

    private func bookKey(_ origin: String, _ name: String, _ author: String) -> String {
        "\(prefix)book.\(origin)|\(name)|\(author)"
    }

    private func sourceKey(_ origin: String) -> String {
        "\(prefix)source.\(origin)"
    }
}
