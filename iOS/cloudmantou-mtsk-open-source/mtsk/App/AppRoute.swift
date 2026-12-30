//
//  AppRoute.swift
//  mtsk
//
//  Created by Codex on 2026/9/10.
//

import Foundation

enum AppRoute: Hashable, Codable, Sendable {
    case siteManager
    case sourceDetail(alias: String)
    case meSettings(initialDestination: MeDestination? = nil)
    case readingHistory
    case cloudBackup
    case lanReading
    case wifiTransfer
    case announcement
    case about
    case shelfGroups
    case drawerMenuEditor
    case downloadManagement(book: DownloadManagementBook? = nil)
    case search(query: String? = nil, scopeID: String? = nil)
    case discoverSourcePicker
    case bookDetail(sourceID: String, detailURL: String, bookID: String? = nil)
    case chapterList(sourceID: String, detailURL: String, bookID: String? = nil)
    case reader(bookID: String, sourceID: String, locator: ReaderLocator? = nil)
    // 以下是根栈内二级页面在 iOS 16.x（path 驱动）上的值注册入口：
    // 这些系统上页面内的隐藏 NavigationLink 与 NavigationStack 混用不受支持，
    // 二级 push 改为由 `RootNavigationCoordinator.push` 追加到根路径，由根路由统一渲染。
    case discoverCollectionList(entry: DiscoverFilterEntry)
    case readerSourceSwitch(item: BookshelfItemViewData)
    case historyTrialReader(item: ReadingHistoryItem)
    case historyDetail(item: ReadingHistoryItem)
    case readingStats
    /// 设置页内的二级页面（iOS 16.x path 驱动根栈上的值注册入口）。
    case meDestination(MeDestination)
    case meExtra(MeExtraRoute)

    private enum CodingKeys: String, CodingKey {
        case kind
        case alias
        case meDestination
        case extraRoute
        case query
        case scopeID
        case sourceID
        case detailURL
        case bookID
        case downloadBook
        case locator
        case entry
        case item
    }

    private enum Kind: String, Codable {
        case siteManager
        case sourceDetail
        case meSettings
        case readingHistory
        case cloudBackup
        case lanReading
        case wifiTransfer
        case announcement
        case about
        case shelfGroups
        case drawerMenuEditor
        case downloadManagement
        case search
        case discoverSourcePicker
        case bookDetail
        case chapterList
        case reader
        case discoverCollectionList
        case readerSourceSwitch
        case historyTrialReader
        case historyDetail
        case readingStats
        case meRouteDestination
        case meExtra
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let kind = try container.decode(Kind.self, forKey: .kind)
        switch kind {
        case .siteManager:
            self = .siteManager
        case .sourceDetail:
            let alias = try container.decode(String.self, forKey: .alias)
            self = .sourceDetail(alias: alias)
        case .meSettings:
            let rawDestination = try container.decodeIfPresent(String.self, forKey: .meDestination)
            let decodedDestination = Self.decodeMeDestination(rawDestination)
            if decodedDestination == .cloudBackup {
                self = .cloudBackup
            } else if decodedDestination == .about {
                self = .about
            } else {
                self = .meSettings(initialDestination: decodedDestination)
            }
        case .readingHistory:
            self = .readingHistory
        case .cloudBackup:
            self = .cloudBackup
        case .lanReading:
            self = .lanReading
        case .wifiTransfer:
            self = .wifiTransfer
        case .announcement:
            self = .announcement
        case .about:
            self = .about
        case .shelfGroups:
            self = .shelfGroups
        case .drawerMenuEditor:
            self = .drawerMenuEditor
        case .downloadManagement:
            let book = try container.decodeIfPresent(DownloadManagementBook.self, forKey: .downloadBook)
            self = .downloadManagement(book: book)
        case .search:
            let query = try container.decodeIfPresent(String.self, forKey: .query)
            let scopeID = try container.decodeIfPresent(String.self, forKey: .scopeID)
            self = .search(query: query, scopeID: scopeID)
        case .discoverSourcePicker:
            self = .discoverSourcePicker
        case .bookDetail:
            let sourceID = try container.decode(String.self, forKey: .sourceID)
            let detailURL = try container.decode(String.self, forKey: .detailURL)
            let bookID = try container.decodeIfPresent(String.self, forKey: .bookID)
            self = .bookDetail(sourceID: sourceID, detailURL: detailURL, bookID: bookID)
        case .chapterList:
            let sourceID = try container.decode(String.self, forKey: .sourceID)
            let detailURL = try container.decode(String.self, forKey: .detailURL)
            let bookID = try container.decodeIfPresent(String.self, forKey: .bookID)
            self = .chapterList(sourceID: sourceID, detailURL: detailURL, bookID: bookID)
        case .reader:
            let bookID = try container.decode(String.self, forKey: .bookID)
            let sourceID = try container.decode(String.self, forKey: .sourceID)
            let locator = try container.decodeIfPresent(ReaderLocator.self, forKey: .locator)
            self = .reader(bookID: bookID, sourceID: sourceID, locator: locator)
        case .discoverCollectionList:
            let entry = try container.decode(DiscoverFilterEntry.self, forKey: .entry)
            self = .discoverCollectionList(entry: entry)
        case .readerSourceSwitch:
            let item = try container.decode(BookshelfItemViewData.self, forKey: .item)
            self = .readerSourceSwitch(item: item)
        case .historyTrialReader:
            let item = try container.decode(ReadingHistoryItem.self, forKey: .item)
            self = .historyTrialReader(item: item)
        case .historyDetail:
            let item = try container.decode(ReadingHistoryItem.self, forKey: .item)
            self = .historyDetail(item: item)
        case .readingStats:
            self = .readingStats
        case .meRouteDestination:
            self = .meDestination(try Self.decodeRaw(MeDestination.self, from: container, forKey: .meDestination, label: "设置页目的地"))
        case .meExtra:
            self = .meExtra(try Self.decodeRaw(MeExtraRoute.self, from: container, forKey: .extraRoute, label: "设置页二级页面"))
        }
    }

    private static func decodeRaw<T: RawRepresentable>(_ type: T.Type, from container: KeyedDecodingContainer<CodingKeys>, forKey key: CodingKeys, label: String) throws -> T where T.RawValue == String {
        let raw = try container.decode(String.self, forKey: key)
        guard let value = T(rawValue: raw) else { throw DecodingError.dataCorruptedError(forKey: key, in: container, debugDescription: "未知的\(label)：\(raw)") }
        return value
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        switch self {
        case .siteManager:
            try container.encode(Kind.siteManager, forKey: .kind)
        case .sourceDetail(let alias):
            try container.encode(Kind.sourceDetail, forKey: .kind)
            try container.encode(alias, forKey: .alias)
        case .meSettings(let initialDestination):
            try container.encode(Kind.meSettings, forKey: .kind)
            try container.encodeIfPresent(Self.encodeMeDestination(initialDestination), forKey: .meDestination)
        case .readingHistory:
            try container.encode(Kind.readingHistory, forKey: .kind)
        case .cloudBackup:
            try container.encode(Kind.cloudBackup, forKey: .kind)
        case .lanReading:
            try container.encode(Kind.lanReading, forKey: .kind)
        case .wifiTransfer:
            try container.encode(Kind.wifiTransfer, forKey: .kind)
        case .announcement:
            try container.encode(Kind.announcement, forKey: .kind)
        case .about:
            try container.encode(Kind.about, forKey: .kind)
        case .shelfGroups:
            try container.encode(Kind.shelfGroups, forKey: .kind)
        case .drawerMenuEditor:
            try container.encode(Kind.drawerMenuEditor, forKey: .kind)
        case .downloadManagement(let book):
            try container.encode(Kind.downloadManagement, forKey: .kind)
            try container.encodeIfPresent(book, forKey: .downloadBook)
        case .search(let query, let scopeID):
            try container.encode(Kind.search, forKey: .kind)
            try container.encodeIfPresent(query, forKey: .query)
            try container.encodeIfPresent(scopeID, forKey: .scopeID)
        case .discoverSourcePicker:
            try container.encode(Kind.discoverSourcePicker, forKey: .kind)
        case .bookDetail(let sourceID, let detailURL, let bookID):
            try container.encode(Kind.bookDetail, forKey: .kind)
            try container.encode(sourceID, forKey: .sourceID)
            try container.encode(detailURL, forKey: .detailURL)
            try container.encodeIfPresent(bookID, forKey: .bookID)
        case .chapterList(let sourceID, let detailURL, let bookID):
            try container.encode(Kind.chapterList, forKey: .kind)
            try container.encode(sourceID, forKey: .sourceID)
            try container.encode(detailURL, forKey: .detailURL)
            try container.encodeIfPresent(bookID, forKey: .bookID)
        case .reader(let bookID, let sourceID, let locator):
            try container.encode(Kind.reader, forKey: .kind)
            try container.encode(bookID, forKey: .bookID)
            try container.encode(sourceID, forKey: .sourceID)
            try container.encodeIfPresent(locator, forKey: .locator)
        case .discoverCollectionList(let entry):
            try container.encode(Kind.discoverCollectionList, forKey: .kind)
            try container.encode(entry, forKey: .entry)
        case .readerSourceSwitch(let item):
            try container.encode(Kind.readerSourceSwitch, forKey: .kind)
            try container.encode(item, forKey: .item)
        case .historyTrialReader(let item):
            try container.encode(Kind.historyTrialReader, forKey: .kind)
            try container.encode(item, forKey: .item)
        case .historyDetail(let item):
            try container.encode(Kind.historyDetail, forKey: .kind)
            try container.encode(item, forKey: .item)
        case .readingStats:
            try container.encode(Kind.readingStats, forKey: .kind)
        case .meDestination(let destination):
            try container.encode(Kind.meRouteDestination, forKey: .kind); try container.encode(destination.rawValue, forKey: .meDestination)
        case .meExtra(let route):
            try container.encode(Kind.meExtra, forKey: .kind); try container.encode(route.rawValue, forKey: .extraRoute)
        }
    }

    private static func decodeMeDestination(_ rawValue: String?) -> MeDestination? {
        guard let rawValue else { return nil }
        return MeDestination(rawValue: rawValue)
    }

    private static func encodeMeDestination(_ destination: MeDestination?) -> String? {
        destination?.rawValue
    }
}
