//
//  XBSSourceRegistry.swift
//  mtsk
//
//  按 alias 取香色书源的原始字典。运行器协议只传 `NormalizedBookSource`，那是有损投影，
//  香色内核要的原始字段只在 `StoredSource.rawJSON` 里。
//
//  每个书源只解析一次，按 `updatedAt` 失效：书源每次写库都会刷新它（`SQLiteSourceRepository`）。
//  命中缓存时只查版本戳（`fetchSourceStamp`），不解码整行。
//

import Foundation

/// 只要按 alias 取一条书源；单独成协议，测试不必实现整个仓库。
protocol XBSStoredSourceLookup: Sendable {
    func fetchSource(alias: String) async throws -> StoredSource?
    /// 版本戳：`updatedAt` 与规则引擎。命中缓存时只查这个，不解码整行。
    func sourceStamp(alias: String) async throws -> XBSSourceStamp?
}

struct XBSSourceStamp: Sendable, Equatable {
    let updatedAt: Date
    let ruleEngine: String?
}

extension XBSStoredSourceLookup {
    /// 缺省退回整行查询；测试替身不必单独实现。
    func sourceStamp(alias: String) async throws -> XBSSourceStamp? {
        try await fetchSource(alias: alias).map { XBSSourceStamp(updatedAt: $0.updatedAt, ruleEngine: $0.normalized.ruleEngine) }
    }
}

/// 新内核与运行器之间的接口：取不到、不是香色源、原始字典无效，都返回 nil，由调用方退回现有链路。
protocol XBSSourceProviding: Sendable {
    func xbsSource(alias: String) async -> XBSSource?
}

actor XBSSourceRegistry: XBSSourceProviding {
    private struct Entry {
        let updatedAt: Date
        let source: XBSSource?
    }

    private let lookup: any XBSStoredSourceLookup
    private var entries: [String: Entry] = [:]

    init(lookup: any XBSStoredSourceLookup) {
        self.lookup = lookup
    }

    func xbsSource(alias: String) async -> XBSSource? {
        guard let stamp = try? await lookup.sourceStamp(alias: alias) else {
            entries[alias] = nil
            return nil
        }
        guard SourceRuntimeEngine.isNativeXiangse(stamp.ruleEngine) else { return nil }
        if let entry = entries[alias], entry.updatedAt == stamp.updatedAt {
            return entry.source
        }
        guard let stored = try? await lookup.fetchSource(alias: alias),
              SourceRuntimeEngine.isNativeXiangse(stored.normalized.ruleEngine) else {
            entries[alias] = nil
            return nil
        }
        // 新内核看到的是迁移后的视图；库里的原始字典不动，现有链路照旧读它。
        let identity = SourceEnvelopeIdentity(alias: stored.alias, name: stored.source.sourceName, url: stored.source.sourceUrl)
        let source = Self.source(from: stored.rawJSON, identity: identity)
            .flatMap { XBSSource(raw: XBSSourceMigrator.customSourceModelInfo($0.raw)) }
        entries[alias] = Entry(updatedAt: stored.updatedAt, source: source)
        return source
    }

    /// 常规单源只解析一次；旧包沿用 SQLite 行的身份匹配。
    static func source(from rawJSON: String, identity: SourceEnvelopeIdentity) -> XBSSource? {
        guard let raw = try? JSONDecoder().decode([String: SourceScalar].self, from: Data(rawJSON.utf8)) else { return nil }
        if let single = XBSSource(raw: raw) { return single }
        let members = raw.compactMapValues { value -> XBSSource? in
            guard case .object(let object) = value else { return nil }
            return XBSSource(raw: object)
        }
        guard members.count == raw.count else { return nil }
        return identity.select(from: members, name: \.sourceName, url: \.sourceUrl)
    }
}

/// 现有仓库协议里已经有 `fetchSource`；版本戳只有 SQLite 仓库提供，别的实现退回整行查询。
struct XBSRepositorySourceLookup: XBSStoredSourceLookup {
    let repository: any SourceRepositoryProtocol

    func fetchSource(alias: String) async throws -> StoredSource? {
        try await repository.fetchSource(alias: alias)
    }

    func sourceStamp(alias: String) async throws -> XBSSourceStamp? {
        guard let sqlite = repository as? SQLiteSourceRepository else {
            return try await fetchSource(alias: alias).map { XBSSourceStamp(updatedAt: $0.updatedAt, ruleEngine: $0.normalized.ruleEngine) }
        }
        return try await sqlite.fetchSourceStamp(alias: alias).map { XBSSourceStamp(updatedAt: $0.updatedAt, ruleEngine: $0.ruleEngine) }
    }
}
