import Foundation

/// 推荐页统一的媒介识别结果：文字 / 漫画 / 听书 / 视频。
enum RecommendationMediaKind: String, Equatable, Sendable {
    case text
    case comic
    case audio
    case video
}

/// 聚合源的 `sourceType` 往往只是书源级默认值（例如 text），漫画 / 听书是按书在脚本里改写 `book.type` 的。
/// 这里把「运行期类型（BookRuntimeKindStore） > 条目声明的 comic/audio/video > 书源名 / 分类 / 书名 / 简介关键词 > 声明类型兜底」
/// 收敛成统一媒介类型，供推荐筛选、媒介加权与卡片角标共用，修掉聚合源漫画、听书识别不出来的问题。
enum RecommendationMediaResolver {
    static func kind(for item: SearchBookItem, runtimeType: String? = nil) -> RecommendationMediaKind {
        kind(
            sourceType: item.sourceType,
            category: item.category,
            desc: item.desc,
            bookName: item.bookName,
            sourceName: item.sourceName,
            runtimeType: runtimeType,
            urlContext: [item.detailUrl, item.url, item.detailRequestUrl, item.sourceID].compactMap { $0 }.joined(separator: " ")
        )
    }

    static func kind(
        sourceType: String?,
        category: String?,
        desc: String?,
        bookName: String?,
        sourceName: String?,
        runtimeType: String? = nil,
        urlContext: String? = nil
    ) -> RecommendationMediaKind {
        // 1. 脚本按书声明的运行期类型最准确（聚合源漫画 / 听书就靠它）。
        if let runtime = normalized(runtimeType) { return runtime }

        let declared = normalized(sourceType)
        // 2. 条目本身已经明确声明成漫画 / 听书 / 视频时直接采用。
        if let declared, declared == .comic || declared == .audio || declared == .video {
            return declared
        }

        // 3. 聚合源默认 text 但分类 / 简介 / 书源名带媒介线索时，以线索为准。
        let context = [category, bookName, sourceName, desc, urlContext]
            .compactMap { $0 }
            .joined(separator: " ")
            .lowercased()
        if containsAny(context, comicKeywords) { return .comic }
        if containsAny(context, audioKeywords) { return .audio }
        if containsAny(context, videoKeywords) { return .video }
        return declared ?? .text
    }

    static func normalized(_ raw: String?) -> RecommendationMediaKind? {
        let value = (raw ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !value.isEmpty else { return nil }
        if value == "comic" || value == "manga" || value == "漫画" || value == "条漫" { return .comic }
        if value == "audio" || value == "audiobook" || value == "听书" || value == "有声" || value == "音频" { return .audio }
        if value == "video" || value == "短剧" || value == "视频" { return .video }
        if value == "text" || value == "novel" || value == "小说" || value == "文字" { return .text }
        return nil
    }

    static func label(_ kind: RecommendationMediaKind) -> String {
        switch kind {
        case .text: return String(localized: "文字")
        case .comic: return String(localized: "漫画")
        case .audio: return String(localized: "听书")
        case .video: return String(localized: "视频")
        }
    }

    static func symbol(_ kind: RecommendationMediaKind) -> String {
        switch kind {
        case .text: return "text.book.closed"
        case .comic: return "photo.on.rectangle"
        case .audio: return "headphones"
        case .video: return "play.rectangle"
        }
    }

    private static let comicKeywords = ["漫画", "条漫", "漫改", "彩漫", "韩漫", "日漫", "国漫", "comic", "manga", "/comic"]
    private static let audioKeywords = ["听书", "有声书", "有声小说", "有声", "音频", "广播剧", "评书", "相声", "播音", "演播", "主播", "电台", "audio", "/audio", "listen", ".mp3"]
    private static let videoKeywords = ["短剧", "视频", "影视"]

    private static func containsAny(_ text: String, _ keywords: [String]) -> Bool {
        keywords.contains { text.contains($0) }
    }
}
