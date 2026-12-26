import Foundation

/// 全源搜索推荐的关键词规划：优先用端侧画像的题材 / 作者 / 代表书名，其次搜索历史，最后内置热门词兜底。
/// 「换一批」通过 rotation 轮换关键词，避免每次都搜同一批词。
enum RecommendationKeywordPlanner {
    static let fallbackKeywords = ["玄幻", "都市", "悬疑"]
    static let maxKeywords = 4

    static func plan(profile: UserTasteProfile?, historyKeywords: [String], rotation: Int) -> [String] {
        var ordered: [String] = []
        if let profile, !profile.isEmpty {
            ordered.append(contentsOf: profile.topGenres.prefix(2))
            if let author = profile.authorWeights.sorted(by: { $0.value > $1.value }).first?.key, !author.isEmpty {
                ordered.append(author)
            }
            if let title = profile.representativeTitles.first, !title.isEmpty {
                ordered.append(title)
            }
        }
        ordered.append(contentsOf: historyKeywords)
        ordered.append(contentsOf: fallbackKeywords)

        var seen = Set<String>()
        var unique: [String] = []
        for raw in ordered {
            let keyword = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !keyword.isEmpty else { continue }
            let key = keyword.lowercased()
            guard seen.insert(key).inserted else { continue }
            unique.append(keyword)
        }
        guard !unique.isEmpty else { return fallbackKeywords }
        let count = unique.count
        let shift = ((rotation % count) + count) % count
        let rotated = Array(unique[shift...] + unique[..<shift])
        return Array(rotated.prefix(maxKeywords))
    }
}
