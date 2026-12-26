//
//  DiskSnapshotStore.swift
//  mtsk
//
//  通用「最近一份快照」磁盘缓存：任何模块需要“先展示上次结果、后台再校验”时可直接复用，
//  不必各自实现按 key 落盘、按来源分区、指纹失效与容量淘汰。
//  默认放在 Caches 下（系统可随时清理）；读写失败只当缓存未命中。
//

import CryptoKit
import Foundation

/// 一条落盘快照：一个 key 一份最近成功的载荷，附分区、指纹与保存时间。
struct SnapshotRecord<Payload: Codable & Sendable>: Codable, Sendable {
    let key: String
    let partition: String
    let fingerprint: String
    let savedAt: Date
    let payload: Payload
}

actor DiskSnapshotStore<Payload: Codable & Sendable> {
    private let directory: URL
    private let maxRecordCount: Int
    private let maxTotalBytes: Int
    private var fileManager: FileManager { .default }

    /// - Parameters:
    ///   - namespace: 未显式给 `directory` 时在 Caches 下使用的子目录名。
    ///   - directory: 直接指定存储目录（测试或特殊场景）；给了就不再用 `namespace`。
    ///   - maxRecordCount / maxTotalBytes: 超出后按文件修改时间淘汰最旧的记录。
    init(
        namespace: String,
        directory: URL? = nil,
        maxRecordCount: Int = 96,
        maxTotalBytes: Int = 16 * 1024 * 1024
    ) {
        if let directory {
            self.directory = directory
        } else {
            let fileManager = FileManager.default
            let caches = fileManager.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? fileManager.temporaryDirectory
            self.directory = caches.appendingPathComponent(namespace, isDirectory: true)
        }
        self.maxRecordCount = max(maxRecordCount, 1)
        self.maxTotalBytes = max(maxTotalBytes, 1)
    }

    /// 读取后校验 key、分区与指纹；任一不匹配都视为失效并删掉文件，避免旧规则/旧登录态被复用。
    func record(forKey key: String, partition: String, fingerprint: String) -> SnapshotRecord<Payload>? {
        let url = fileURL(key: key, partition: partition)
        guard let data = try? Data(contentsOf: url),
              let record = try? JSONDecoder().decode(SnapshotRecord<Payload>.self, from: data) else {
            return nil
        }
        guard record.key == key,
              record.partition == partition,
              record.fingerprint == fingerprint else {
            try? fileManager.removeItem(at: url)
            return nil
        }
        return record
    }

    func save(
        _ payload: Payload,
        forKey key: String,
        partition: String,
        fingerprint: String,
        savedAt: Date
    ) {
        let record = SnapshotRecord(
            key: key,
            partition: partition,
            fingerprint: fingerprint,
            savedAt: savedAt,
            payload: payload
        )
        guard let data = try? JSONEncoder().encode(record) else { return }
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: fileURL(key: key, partition: partition), options: [.atomic])
            pruneIfNeeded()
        } catch {
            // 快照只是体验优化，落盘失败不影响业务正常加载。
        }
    }

    /// 删除某个分区（如某个书源）的全部快照；其他分区不受影响。
    func removeAll(partition: String) {
        guard let files = try? fileManager.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil) else {
            return
        }
        let prefix = Self.partitionPrefix(partition)
        for file in files where file.lastPathComponent.hasPrefix(prefix) {
            try? fileManager.removeItem(at: file)
        }
    }

    // MARK: - 文件位置与容量

    private static func digest(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    private static func partitionPrefix(_ partition: String) -> String {
        String(digest(partition).prefix(16)) + "-"
    }

    private func fileURL(key: String, partition: String) -> URL {
        let partitionKey = String(Self.digest(partition).prefix(16))
        let keyDigest = String(Self.digest(key).prefix(32))
        return directory.appendingPathComponent("\(partitionKey)-\(keyDigest).json", isDirectory: false)
    }

    private func pruneIfNeeded() {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: directory,
            includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        let entries: [(url: URL, modified: Date, size: Int)] = urls.compactMap { url in
            guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else {
                return nil
            }
            return (url, values.contentModificationDate ?? .distantPast, values.fileSize ?? 0)
        }
        var count = entries.count
        var bytes = entries.reduce(0) { $0 + $1.size }
        guard count > maxRecordCount || bytes > maxTotalBytes else { return }
        for entry in entries.sorted(by: { $0.modified < $1.modified }) {
            guard count > maxRecordCount || bytes > maxTotalBytes else { break }
            try? fileManager.removeItem(at: entry.url)
            count -= 1
            bytes -= entry.size
        }
    }
}
