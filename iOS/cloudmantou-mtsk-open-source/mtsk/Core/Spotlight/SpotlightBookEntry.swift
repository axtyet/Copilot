//
//  SpotlightBookEntry.swift
//  mtsk
//
//  Spotlight 搜索 PR5：把"书架/本地书库里的一本书"归纳成系统搜索索引要用的最小信息
//  集合——纯数据 + 纯函数，不碰 CoreSpotlight、不碰磁盘/网络。真正生成 CSSearchableItem、
//  调用系统索引 API 的部分在 SpotlightBookIndexer 里；点击搜索结果后把 identifier 解回
//  书籍 ID 的逆运算也在这里，方便单测覆盖两端对称。
//

import Foundation

/// 一条可以直接喂给 CSSearchableItemAttributeSet 的最小信息集合。
struct SpotlightBookEntry: Equatable {
    let identifier: String
    let title: String
    let contentDescription: String?
    let keywords: [String]
    /// 本地已经存在的封面文件路径；没有缓存/下载过就是 nil，这里不触发下载，
    /// 索引永远只用"现成有什么"，不为了搜索而额外产生网络请求。
    let thumbnailFilePath: String?
}

/// Spotlight 条目的唯一标识符编解码：书架书用在线前缀，本地导入书用本地前缀，
/// 点击系统搜索结果回调时据此判断这本书是在线书架书还是本地导入书。
enum SpotlightBookIdentifier {
    /// 两类书统一挂在同一个 domain 下：一次 `deleteSearchableItems(withDomainIdentifiers:)`
    /// 就能把上一轮索引全部清空再重建，不用分别跟踪增删。
    static let domainIdentifier = "com.mtsk.spotlight.books"
    private static let onlinePrefix = "mtsk.spotlight.online."
    private static let localPrefix = "mtsk.spotlight.local."

    static func online(_ bookID: String) -> String { onlinePrefix + bookID }
    static func local(_ localBookID: String) -> String { localPrefix + localBookID }

    static func onlineBookID(from identifier: String) -> String? {
        guard identifier.hasPrefix(onlinePrefix) else { return nil }
        let bookID = String(identifier.dropFirst(onlinePrefix.count))
        return bookID.isEmpty ? nil : bookID
    }

    static func localBookID(from identifier: String) -> String? {
        guard identifier.hasPrefix(localPrefix) else { return nil }
        let bookID = String(identifier.dropFirst(localPrefix.count))
        return bookID.isEmpty ? nil : bookID
    }
}

enum SpotlightBookEntryBuilder {
    private static let placeholderTitle = String(localized: "未命名书籍")

    /// `progressText` 直接传书架已经算好的摘要（如"看到：第12章 · 34%"），不重算一遍。
    static func online(
        bookID: String,
        title: String,
        author: String,
        progressText: String,
        cachedCoverPath: String?
    ) -> SpotlightBookEntry {
        make(
            identifier: SpotlightBookIdentifier.online(bookID),
            title: title, author: author, extraDescription: nil,
            progressText: progressText, coverFilePath: cachedCoverPath
        )
    }

    /// 本地导入书额外带一个"本地导入"标签，和在线书区分开，避免搜索结果里分不清是哪一种。
    static func local(
        bookID: String,
        title: String,
        author: String,
        progressText: String,
        coverFilePath: String?
    ) -> SpotlightBookEntry {
        make(
            identifier: SpotlightBookIdentifier.local(bookID),
            title: title, author: author, extraDescription: String(localized: "本地导入"),
            progressText: progressText, coverFilePath: coverFilePath
        )
    }

    private static func make(
        identifier: String,
        title: String,
        author: String,
        extraDescription: String?,
        progressText: String,
        coverFilePath: String?
    ) -> SpotlightBookEntry {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedAuthor = author.trimmingCharacters(in: .whitespacesAndNewlines)
        let descriptionParts = [trimmedAuthor, extraDescription, progressText.trimmingCharacters(in: .whitespacesAndNewlines)]
            .compactMap { $0 }
            .filter { !$0.isEmpty }
        return SpotlightBookEntry(
            identifier: identifier,
            title: trimmedTitle.isEmpty ? placeholderTitle : trimmedTitle,
            contentDescription: descriptionParts.isEmpty ? nil : descriptionParts.joined(separator: " · "),
            keywords: [trimmedTitle, trimmedAuthor].filter { !$0.isEmpty },
            thumbnailFilePath: coverFilePath
        )
    }
}
