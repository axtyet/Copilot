//
//  XBSRelatedWordProvider.swift
//  mtsk
//
//  搜索框的联想词：从启用的、配了 `relatedWord` 的原生香色书源里取前几个并行请求，合并去重。
//  香色 App 里联想词跟着当前书源走；这里是聚合搜索，没有「当前书源」，所以按书源列表顺序取前 3 个，
//  每个限时，慢源不拖住输入。只是输入提示，任何失败都当作没有联想词。
//

import Foundation

struct XBSRelatedWordProvider: Sendable {
    /// 启用书源的搜索候选（不带规则）；只有选中的那几个才用 `loadSource` 解出完整规则。
    let sources: @Sendable () async -> [SearchSourceCandidate]
    let loadSource: @Sendable (SearchSourceCandidate) async -> StoredSource?
    let registry: any XBSSourceProviding
    let kernel: XBSKernelService
    var maximumSources = 3
    var maximumWords = 10
    var timeoutNanoseconds: UInt64 = 4_000_000_000

    func words(for keyword: String) async -> [String] {
        let keyword = keyword.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !keyword.isEmpty, keyword.count <= 100 else { return [] }
        var candidates: [(XBSSource, NormalizedBookSource)] = []
        for candidate in await sources() where SourceRuntimeEngine.isNativeXiangse(candidate.ruleEngine) {
            // 1084 源里大多只写了 `{actionID, parserID}` 占位，发不出请求；只有真配了的才占名额。
            guard let source = await registry.xbsSource(alias: candidate.alias),
                  source.action(.relatedWord)?.isConfigured == true,
                  let stored = await loadSource(candidate) else { continue }
            candidates.append((source, stored.normalized))
            if candidates.count >= maximumSources { break }
        }
        guard !candidates.isEmpty else { return [] }

        let kernel = kernel
        let timeout = timeoutNanoseconds
        let perSource: [[String]] = await withTaskGroup(of: (Int, [String]).self) { group in
            for (index, candidate) in candidates.enumerated() {
                group.addTask {
                    let words = await Self.withTimeout(timeout) {
                        try await kernel.relatedWords(source: candidate.0, normalized: candidate.1, keyword: keyword)
                    }
                    return (index, words ?? [])
                }
            }
            var results = Array(repeating: [String](), count: candidates.count)
            for await (index, words) in group { results[index] = words }
            return results
        }
        var seen = Set<String>()
        return Array(perSource.joined().filter { $0 != keyword && seen.insert($0).inserted }.prefix(maximumWords))
    }

    /// 到点就返回，不等工作做完：书源脚本在 JavaScriptCore 里同步执行，取消不了，
    /// 任务组退出时会一直等它。这里只让输入提示按时交回，跑超时的脚本在后台自己结束。
    private static func withTimeout<T: Sendable>(_ nanoseconds: UInt64, _ work: @escaping @Sendable () async throws -> T) async -> T? {
        let gate = TimeoutGate<T>()
        return await withCheckedContinuation { continuation in
            gate.install(continuation)
            Task.detached { gate.finish(try? await work()) }
            Task.detached {
                try? await Task.sleep(nanoseconds: nanoseconds)
                gate.finish(nil)
            }
        }
    }
}

/// 先到者交回结果，之后的忽略。
private final class TimeoutGate<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T?, Never>?

    func install(_ continuation: CheckedContinuation<T?, Never>) {
        lock.lock(); self.continuation = continuation; lock.unlock()
    }

    func finish(_ value: T?) {
        lock.lock()
        let pending = continuation
        continuation = nil
        lock.unlock()
        pending?.resume(returning: value)
    }
}
