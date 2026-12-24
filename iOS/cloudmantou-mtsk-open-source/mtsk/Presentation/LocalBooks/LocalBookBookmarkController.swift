import Foundation

/// 本地 TXT / 重排 EPUB 的书签章节定位。
///
/// 书签本身沿用在线阅读器的 `BookmarkEntry`，这里只负责把书签里的章节路径
/// 重新对回当前本地书的章节。不能使用章节下标：重新识别 TXT 目录后章节顺序会变。
enum LocalBookBookmarkController {
    /// 按路径精确定位；路径写法不同（锚点、百分号编码、`./`）时归一化后再找；
    /// 本地 TXT 重建目录导致路径全变时，仅在章节标题唯一的情况下兜底。
    static func chapterIndex(for bookmark: BookmarkEntry, in book: LocalBook) -> Int? {
        guard book.format != .pdf else { return nil }

        if let exact = book.chapters.firstIndex(where: { $0.path == bookmark.chapterURL }) {
            return exact
        }

        let document = LocalBookFiles.documentPath(bookmark.chapterURL)
        if !document.isEmpty,
           let matched = book.chapters.firstIndex(where: { LocalBookFiles.documentPath($0.path) == document }) {
            return matched
        }

        let normalized = normalizedPath(bookmark.chapterURL)
        if !normalized.isEmpty,
           let matched = book.chapters.firstIndex(where: { normalizedPath($0.path) == normalized }) {
            return matched
        }

        let title = bookmark.chapterTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !title.isEmpty else { return nil }
        let matches = book.chapters.enumerated().filter {
            $0.element.title.trimmingCharacters(in: .whitespacesAndNewlines) == title
        }
        return matches.count == 1 ? matches[0].offset : nil
    }

    /// 去掉书签路径里的锚点、百分号编码和路径前缀，只留下可比较的文件路径。
    static func normalizedPath(_ path: String) -> String {
        let document = String(LocalBookFiles.documentPath(path))
        let decoded = document.removingPercentEncoding ?? document
        return decoded.trimmingCharacters(in: CharacterSet(charactersIn: "./"))
    }

    /// 用目标章正文重新解析书签锚点；正文为空或锚点未建立时返回 nil。
    static func resolvedOffset(for bookmark: BookmarkEntry, in chapterText: String) -> Int? {
        ReaderBookmarkController.textOffset(for: bookmark.anchor, in: chapterText)
    }
}
