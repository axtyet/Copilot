//
//  BookAnnotationExportFormatter.swift
//  mtsk
//
//  划线导出 PR3：把一本书的划线/笔记（BookAnnotationEntry 列表，仓库已按章节+位置排好序）
//  渲染成一份可读的 Markdown 文档，供「笔记」面板的导出按钮通过系统分享/保存面板导出。
//  纯函数，不碰数据库、不碰文件系统——方便单测覆盖格式细节，真正写文件交给调用方的
//  ReaderExportDocument（已有的 .fileExporter 基础设施，与整本导出共用）。
//

import Foundation

enum BookAnnotationExportFormatter {
    /// 渲染整本书的划线/笔记为 Markdown。`entries` 必须已按章节顺序排好
    /// （仓库查询本身就是 `ORDER BY chapter_index, utf16_location`），这里只负责分段、不重排序。
    static func markdown(
        bookTitle: String,
        author: String?,
        entries: [BookAnnotationEntry],
        generatedAt: Date = Date()
    ) -> String {
        var lines: [String] = []
        lines.append("# \(cleanedTitle(bookTitle)) · 划线与笔记")
        lines.append("")
        if let author = author?.trimmingCharacters(in: .whitespacesAndNewlines), !author.isEmpty {
            lines.append("**作者：** \(author)")
        }
        lines.append("**共 \(entries.count) 条** · 导出于 \(dateFormatter.string(from: generatedAt))")

        var lastChapterKey: String?
        for entry in entries {
            let chapterKey = "\(entry.chapterIndex)#\(entry.chapterTitle)"
            if chapterKey != lastChapterKey {
                lines.append("")
                lines.append("## \(chapterHeading(for: entry))")
                lastChapterKey = chapterKey
            }
            lines.append("")
            lines.append(contentsOf: blockquoteLines(for: entry.quoteText))
            if let note = entry.trimmedNote {
                lines.append("")
                lines.append(note)
            }
        }
        lines.append("")
        return lines.joined(separator: "\n")
    }

    /// 文件名形如「《书名》划线与笔记.md」；文件系统禁用字符替换为「-」，书名超长时截断，
    /// 不影响已经写好的整本导出（`BookExportService.safeFileName`）——两处各自独立，互不依赖。
    static func suggestedFilename(bookTitle: String) -> String {
        "《\(sanitizedFileNameComponent(cleanedTitle(bookTitle)))》划线与笔记.md"
    }

    private static func cleanedTitle(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "未命名书籍" : trimmed
    }

    private static func sanitizedFileNameComponent(_ value: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\?%*|\"<>:《》")
        let pieces = value.components(separatedBy: invalid).joined(separator: "-")
        let trimmed = pieces.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? "未命名书籍" : String(trimmed.prefix(60))
    }

    private static func chapterHeading(for entry: BookAnnotationEntry) -> String {
        let title = entry.chapterTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        return title.isEmpty ? "第 \(entry.chapterIndex + 1) 章" : title
    }

    /// Markdown 引用块要求多行文本每一行都带 "> " 前缀；划线原文偶尔跨段落会带换行，
    /// 这里逐行处理而不是整段一次性加前缀。
    private static func blockquoteLines(for quoteText: String) -> [String] {
        let normalized = quoteText.replacingOccurrences(of: "\r\n", with: "\n")
        return normalized.split(separator: "\n", omittingEmptySubsequences: false).map { line in
            "> \(line.trimmingCharacters(in: .whitespaces))"
        }
    }

    private static let dateFormatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm"
        return formatter
    }()
}
