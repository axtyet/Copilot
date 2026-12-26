import Foundation

// MARK: - 隐私与偏好（全部端侧存储，不上传）

/// 「推荐书籍」的授权与反馈状态。
/// 首次进入推荐页时明示告知「仅在本机计算、不上传阅读记录」，用户主动开启后才启用个性化画像；
/// 关闭或清除画像后自动回退到静态榜单，不残留任何个人偏好。
enum BookRecommendationPreference {
    static let enabledKey = "bs_recommendationEnabled"
    static let consentSeenKey = "bs_recommendationConsentSeen"
    static let dismissedKey = "bs_recommendationDismissedBookIDs"
    static let clearedAtKey = "bs_recommendationProfileClearedAt"
    /// 清除画像时一并让画像缓存失效的时间戳。
    static let profileVersionKey = "bs_recommendationProfileVersion"

    static var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: enabledKey) }
        set { UserDefaults.standard.set(newValue, forKey: enabledKey) }
    }

    static var hasSeenConsent: Bool {
        get { UserDefaults.standard.bool(forKey: consentSeenKey) }
        set { UserDefaults.standard.set(newValue, forKey: consentSeenKey) }
    }

    static var dismissedBookIDs: Set<String> {
        get { Set(UserDefaults.standard.stringArray(forKey: dismissedKey) ?? []) }
        set { UserDefaults.standard.set(Array(newValue), forKey: dismissedKey) }
    }

    static var profileVersion: Int {
        get { UserDefaults.standard.integer(forKey: profileVersionKey) }
        set { UserDefaults.standard.set(newValue, forKey: profileVersionKey) }
    }

    static func dismiss(_ bookID: String) {
        var ids = dismissedBookIDs
        ids.insert(bookID)
        dismissedBookIDs = ids
    }

    /// 一键清除画像：关闭个性化、清掉负反馈与全部本地画像缓存，回退静态榜单。
    static func clearProfile() {
        isEnabled = false
        dismissedBookIDs = []
        UserDefaults.standard.removeObject(forKey: clearedAtKey)
        profileVersion += 1
        BookTasteProfileStore.clear()
    }
}

// MARK: - 端侧用户画像

/// 用户口味画像：只保存聚合后的题材 / 作者 / 媒介权重与代表性书名，不保存阅读正文或逐条轨迹。
struct UserTasteProfile: Codable, Equatable {
    var genreWeights: [String: Double] = [:]
    var authorWeights: [String: Double] = [:]
    var mediaWeights: [String: Double] = [:]
    /// 用于生成「因为你常读《X》」这类可解释理由，最多 6 本。
    var representativeTitles: [String] = []
    /// 最近消费过的书名（最多 40 本），用于候选池反查题材与去重，不保存正文或逐条轨迹。
    var recentBookTitles: [String] = []
    var updatedAt: Date = Date()
    var version: Int = 0

    var isEmpty: Bool {
        genreWeights.isEmpty && authorWeights.isEmpty && mediaWeights.isEmpty && recentBookTitles.isEmpty
    }

    var topGenres: [String] {
        genreWeights.sorted { $0.value > $1.value }.map(\.key)
    }
}

/// 画像仅落在本机 UserDefaults，便于清除与备份隔离；容量固定很小（几 KB）。
enum BookTasteProfileStore {
    private static let key = "bs_recommendationTasteProfile.v1"

    static func load() -> UserTasteProfile? {
        guard let data = UserDefaults.standard.data(forKey: key),
              let profile = try? JSONDecoder().decode(UserTasteProfile.self, from: data),
              profile.version == BookRecommendationPreference.profileVersion else { return nil }
        return profile
    }

    static func save(_ profile: UserTasteProfile) {
        var copy = profile
        copy.version = BookRecommendationPreference.profileVersion
        guard let data = try? JSONEncoder().encode(copy) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }
}

// MARK: - 题材归一化

/// 书源分类字段高度不统一，这里收敛到一组稳定的中文题材桶；
/// 无法识别时返回 nil，排序时退化为作者 / 简介关键词 / 热度信号，不硬塞错标签。
enum BookRecommendationGenre {
    static let all: [(name: String, keywords: [String])] = [
        ("玄幻", ["玄幻", "异世", "穿越", "修真", "斗气", "魔法", "魔幻"]),
        ("仙侠", ["仙侠", "修仙", "修真", "道", "剑", "灵气", "飞升"]),
        ("都市", ["都市", "现实", "职场", "商战", "校园", "青春", "婚姻", "情感"]),
        ("言情", ["言情", "爱情", "古言", "现言", "穿越言情", "甜宠", "虐恋", "女主"]),
        ("科幻", ["科幻", "未来", "星际", "机甲", "赛博", "末世", "废土"]),
        ("历史", ["历史", "架空历史", "王朝", "宫廷", "三国", "唐", "宋", "明", "清"]),
        ("悬疑", ["悬疑", "推理", "惊悚", "恐怖", "犯罪", "侦探", "灵异"]),
        ("军事", ["军事", "战争", "特种", "军旅", "谍战"]),
        ("游戏", ["游戏", "网游", "电竞", "虚拟", "副本"]),
        ("动漫", ["动漫", "漫画", "二次元", "轻小说", "同人"]),
        ("出版", ["出版", "文学", "小说", "散文", "传记", "经管", "社科", "历史读物"])
    ]

    static func normalize(_ raw: String?, description: String? = nil) -> String? {
        let text = [raw ?? "", description ?? ""]
            .joined(separator: " ")
            .lowercased()
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        var best: (name: String, hits: Int)?
        for entry in all {
            let hits = entry.keywords.reduce(0) { count, keyword in
                count + (text.contains(keyword.lowercased()) ? 1 : 0)
            }
            if hits > 0, (best == nil || hits > best!.hits) {
                best = (entry.name, hits)
            }
        }
        return best?.name
    }
}

// MARK: - 推荐结果

struct RecommendedBook: Identifiable, Equatable {
    let item: SearchBookItem
    let score: Double
    /// 可解释理由，直接展示在书籍卡片下方。
    let reason: String
    let genre: String?
    /// 统一后的媒介类型（文字 / 漫画 / 听书），用于角标与筛选。
    let mediaKind: RecommendationMediaKind

    var id: String { item.id }
    var mediaLabel: String { RecommendationMediaResolver.label(mediaKind) }
}

/// 排序时的筛选维度：全部 / 按媒介（文字 / 漫画 / 听书）。
enum RecommendationMediaFilter: String, CaseIterable, Identifiable {
    case all = "全部"
    case text = "文字"
    case comic = "漫画"
    case audio = "听书"

    var id: String { rawValue }

    func matches(_ kind: RecommendationMediaKind) -> Bool {
        switch self {
        case .all: return kind != .video
        case .text: return kind == .text
        case .comic: return kind == .comic
        case .audio: return kind == .audio
        }
    }
}
