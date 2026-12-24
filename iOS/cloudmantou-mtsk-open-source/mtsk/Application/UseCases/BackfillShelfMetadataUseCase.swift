import Foundation

/// 书架里的书原本没有封面（或作者），之后详情页拿到了：补上并缓存封面。
/// 只补空缺，不覆盖已有值；用户自己设过封面的书不动封面。书名也不动（可能被用户改过）。
struct BackfillShelfMetadataUseCase {
    let progressRepository: any ProgressRepositoryProtocol
    let bookExtraRepository: any BookExtraRepositoryProtocol
    let saveReadingProgressUseCase: SaveReadingProgressUseCase

    /// - Returns: 书架条目是否被更新。
    @discardableResult
    func execute(bookID: String, coverURL: String?, author: String?) async -> Bool {
        guard let entry = try? await progressRepository.fetch(bookID: bookID), entry.isInBookshelf else {
            return false
        }
        let extra = try? await bookExtraRepository.fetch(bookID: bookID)
        let hasCustomCover = Self.clean(extra?.customCover) != nil
        let newCover = Self.clean(coverURL)
        let wantsCover = !hasCustomCover && Self.clean(entry.coverURL) == nil && newCover != nil
        let newAuthor = Self.clean(author).flatMap { Self.isUnknownAuthor($0) ? nil : $0 }
        let wantsAuthor = Self.isUnknownAuthor(entry.author) && newAuthor != nil
        guard wantsCover || wantsAuthor else { return false }

        do {
            // 复用保存进度的构造逻辑（含封面下载缓存）；位置、书名、时间戳一律沿用原条目，
            // 书架排序不会因为补资料而变动。
            let updated = try await saveReadingProgressUseCase.buildEntry(
                bookID: entry.bookID,
                bookTitle: entry.bookTitle,
                bookAuthor: wantsAuthor ? newAuthor : nil,
                coverURL: wantsCover ? newCover : nil,
                chapterURL: entry.chapterURL,
                chapterTitle: entry.chapterTitle,
                offset: entry.offset,
                locator: entry.locator,
                isInBookshelf: entry.isInBookshelf,
                updatedAt: entry.updatedAt,
                shouldCacheCover: wantsCover
            )
            // 下载封面期间用户可能已经继续阅读并保存了新位置：只把补到的封面/作者
            // 合并到保存前重新读取的最新条目上，绝不用旧位置覆盖新进度。
            guard let latest = try await progressRepository.fetch(bookID: bookID), latest.isInBookshelf else {
                return false
            }
            let merged = ReadingProgressEntry(
                bookID: latest.bookID,
                bookTitle: latest.bookTitle,
                author: wantsAuthor && Self.isUnknownAuthor(latest.author) ? updated.author : latest.author,
                coverURL: wantsCover && Self.clean(latest.coverURL) == nil ? updated.coverURL : latest.coverURL,
                coverLocalPath: wantsCover && Self.clean(latest.coverURL) == nil ? updated.coverLocalPath : latest.coverLocalPath,
                chapterURL: latest.chapterURL,
                chapterTitle: latest.chapterTitle,
                offset: latest.offset,
                createdAt: latest.createdAt,
                updatedAt: latest.updatedAt,
                locator: latest.locator,
                isInBookshelf: latest.isInBookshelf
            )
            guard merged != latest else { return false }
            try await progressRepository.save(merged)
            return true
        } catch {
            return false
        }
    }

    private static func clean(_ value: String?) -> String? {
        guard let value = value?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else { return nil }
        return value
    }

    private static func isUnknownAuthor(_ value: String) -> Bool {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == "未知作者"
    }
}
