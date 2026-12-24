//
//  SpotlightBookIndexer.swift
//  mtsk
//
//  Spotlight 搜索 PR5：把书架 + 本地书库的当前内容同步进系统搜索索引（CoreSpotlight），
//  纯本机、不经服务器。书架/本地书库变化后调 scheduleReindex，短时间内连续多次调用
//  （如连续滑动删除好几本书）会合并成一次真正的索引调用，不给设备索引服务加压。
//
//  这里只做"调系统 API 的薄封装"：真正的字段取值/文案拼装在 SpotlightBookEntryBuilder
//  （纯函数，已单测覆盖）；本文件因为直接依赖 CoreSpotlight 的系统索引调用，不做单测。
//

import CoreSpotlight
import Foundation
import UniformTypeIdentifiers

@MainActor
final class SpotlightBookIndexer {
    static let shared = SpotlightBookIndexer()

    private let index: CSSearchableIndex
    private var reindexTask: Task<Void, Never>?
    private let debounceNanoseconds: UInt64

    init(index: CSSearchableIndex = .default(), debounceNanoseconds: UInt64 = 800_000_000) {
        self.index = index
        self.debounceNanoseconds = debounceNanoseconds
    }

    func scheduleReindex(bookshelfItems: [BookshelfItemViewData], localBooks: [LocalBook], coverStore: CoverStore) {
        guard CSSearchableIndex.isIndexingAvailable() else { return }
        let previous = reindexTask
        previous?.cancel()
        let delay = debounceNanoseconds
        reindexTask = Task { [weak self] in
            await previous?.value
            try? await Task.sleep(nanoseconds: delay)
            guard !Task.isCancelled else { return }
            await self?.reindex(bookshelfItems: bookshelfItems, localBooks: localBooks, coverStore: coverStore)
        }
    }

    private func reindex(bookshelfItems: [BookshelfItemViewData], localBooks: [LocalBook], coverStore: CoverStore) async {
        var entries: [SpotlightBookEntry] = []
        entries.reserveCapacity(bookshelfItems.count + localBooks.count)
        for item in bookshelfItems {
            guard !Task.isCancelled else { return }
            // 书架摘要里已经有本地缓存路径就直接用；否则只问一下封面是不是已经下载过，
            // 没有也不触发下载——索引只用现成的东西。
            var coverPath = item.localCoverPath
            if coverPath == nil {
                coverPath = await coverStore.cachedPath(forRemoteURL: item.coverURL)
            }
            entries.append(SpotlightBookEntryBuilder.online(
                bookID: item.bookID, title: item.title, author: item.author,
                progressText: item.progressText, cachedCoverPath: coverPath
            ))
        }
        for book in localBooks {
            let coverPath = book.effectiveCoverPath.flatMap {
                try? LocalBookFiles.resource($0, in: LocalBookFiles.directory(book.id)).path
            }
            entries.append(SpotlightBookEntryBuilder.local(
                bookID: book.id, title: book.title, author: book.author,
                progressText: ReadingHistoryViewModel.localProgressSummary(book: book), coverFilePath: coverPath
            ))
        }

        guard !Task.isCancelled else { return }
        await deleteExistingItems()
        guard !Task.isCancelled, !entries.isEmpty else { return }
        let items = entries.map(Self.makeSearchableItem)
        await withCheckedContinuation { continuation in
            index.indexSearchableItems(items) { _ in continuation.resume() }
        }
    }

    private func deleteExistingItems() async {
        await withCheckedContinuation { continuation in
            index.deleteSearchableItems(withDomainIdentifiers: [SpotlightBookIdentifier.domainIdentifier]) { _ in
                continuation.resume()
            }
        }
    }

    private static func makeSearchableItem(_ entry: SpotlightBookEntry) -> CSSearchableItem {
        let attributes = CSSearchableItemAttributeSet(contentType: .text)
        attributes.title = entry.title
        attributes.contentDescription = entry.contentDescription
        if !entry.keywords.isEmpty { attributes.keywords = entry.keywords }
        if let thumbnailFilePath = entry.thumbnailFilePath, FileManager.default.fileExists(atPath: thumbnailFilePath) {
            attributes.thumbnailURL = URL(fileURLWithPath: thumbnailFilePath)
        }
        return CSSearchableItem(
            uniqueIdentifier: entry.identifier,
            domainIdentifier: SpotlightBookIdentifier.domainIdentifier,
            attributeSet: attributes
        )
    }
}
