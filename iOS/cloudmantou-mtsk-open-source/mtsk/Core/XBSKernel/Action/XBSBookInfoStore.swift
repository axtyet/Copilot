//
//  XBSBookInfoStore.swift
//  mtsk
//
//  香色的详情、目录请求以「整本书的字典」作 `params.queryInfo`（搜索结果合并详情结果，白皮书 §4.4.2 的 FullBook），
//  脚本读里面的 `bookId`、`id` 乃至自定义字段（1084 源里 `params.queryInfo` 出现 3896 次）。
//  App 的 `SearchBookItem` 与书籍上下文只保留标准字段，所以这里按「书源 + 详情地址」另存原始字典：
//  搜索、发现的结果只放内存；打开详情后连同详情结果一起落盘，书架上的书重启后照样拿得到。
//
//  章节不需要这里：章节的额外字段随 `ChapterItem.ruleVariables` 走（见 `XBSKernelService`）。
//

import Foundation

final class XBSBookInfoStore: @unchecked Sendable {
    static let shared = XBSBookInfoStore(
        directory: FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("xbs-bookinfo", isDirectory: true)
    )

    /// 一次搜索几十个源、每源几十条，内存里留最近的这些就够。
    private let memoryLimit: Int
    private let directory: URL
    private let lock = NSLock()
    private var memory: [String: Data] = [:]
    private var order: [String] = []

    init(directory: URL, memoryLimit: Int = 4_000) {
        self.directory = directory
        self.memoryLimit = memoryLimit
    }

    /// 搜索、发现的结果：只放内存。
    func remember(_ info: [String: Any], alias: String, detailURL: String) {
        guard let data = Self.encode(info) else { return }
        lock.lock()
        defer { lock.unlock() }
        put(data, key: Self.key(alias: alias, detailURL: detailURL))
    }

    /// 打开详情后：内存与磁盘都写。
    func save(_ info: [String: Any], alias: String, detailURL: String) {
        guard let data = Self.encode(info) else { return }
        let key = Self.key(alias: alias, detailURL: detailURL)
        lock.lock()
        defer { lock.unlock() }
        put(data, key: key)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try? data.write(to: directory.appendingPathComponent(key), options: .atomic)
    }

    func info(alias: String, detailURL: String) -> [String: Any]? {
        let key = Self.key(alias: alias, detailURL: detailURL)
        lock.lock()
        let data = memory[key] ?? (try? Data(contentsOf: directory.appendingPathComponent(key)))
        lock.unlock()
        return data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
    }

    private func put(_ data: Data, key: String) {
        if memory.updateValue(data, forKey: key) == nil { order.append(key) }
        while order.count > memoryLimit {
            memory[order.removeFirst()] = nil
        }
    }

    private static func key(alias: String, detailURL: String) -> String {
        XBSDigest.md5(alias + "\n" + detailURL)
    }

    /// 只留 JSON 能表示的值（脚本返回的字典里偶尔有别的对象）。
    static func encode(_ info: [String: Any]) -> Data? {
        let clean = info.filter { JSONSerialization.isValidJSONObject([$0.value]) }
        return try? JSONSerialization.data(withJSONObject: clean, options: [.sortedKeys])
    }
}
