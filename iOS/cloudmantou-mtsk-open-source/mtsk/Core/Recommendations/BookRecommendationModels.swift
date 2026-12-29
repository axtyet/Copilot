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
        RecommendationFeedbackStore.clear()
        // feed 快照含个性化理由，一键清除时同步删除，不让旧 feed 复活。
        RecommendationFeedSnapshotStore.clear()
    }
}

// MARK: - 推荐反馈（曝光 / 点击 / 负反馈，全部端侧）

/// 单本书的曝光记录：键为归一化书名 + 作者，跨书源同一本书共享一条。
struct RecommendationExposure: Codable, Equatable, Sendable {
    var count: Int = 0
    var lastExposedAt: Date = Date()
    var clicked: Bool = false
}

/// 排序引擎消费的反馈快照：曝光衰减、作者 / 题材级负权重（反馈疲劳）、书源评分。
struct RecommendationFeedback: Equatable, Sendable {
    var exposures: [String: RecommendationExposure] = [:]
    /// 作者 → 最近一次「不感兴趣」时间，30 天内降权并随时间衰减。
    var negativeAuthors: [String: Date] = [:]
    /// 题材 → 最近一次「不感兴趣」时间，同上。
    var negativeGenres: [String: Date] = [:]
    /// 书源 ID → 换源评分累积（SourceScoreStore），正负均可。
    var sourceScores: [String: Int] = [:]

    static let empty = RecommendationFeedback()
}

/// 反馈仅在用户开启个性化后记录（与画像同一授权），一键清除画像时同步清空。
enum RecommendationFeedbackStore {
    private static let key = "bs_recommendationFeedback.v1"
    /// 曝光日志上限，超出按最近曝光时间淘汰，避免无界增长。
    private static let exposureLimit = 400

    static func load() -> RecommendationFeedback {
        guard let data = UserDefaults.standard.data(forKey: key),
              let feedback = try? JSONDecoder().decode(StoredFeedback.self, from: data) else {
            return .empty
        }
        return RecommendationFeedback(
            exposures: feedback.exposures,
            negativeAuthors: feedback.negativeAuthors,
            negativeGenres: feedback.negativeGenres
        )
    }

    static func recordExposures(keys: [String], now: Date = Date()) {
        guard !keys.isEmpty else { return }
        var feedback = load()
        for key in keys {
            var record = feedback.exposures[key] ?? RecommendationExposure()
            record.count += 1
            record.lastExposedAt = now
            feedback.exposures[key] = record
        }
        if feedback.exposures.count > exposureLimit {
            let keep = feedback.exposures
                .sorted { $0.value.lastExposedAt > $1.value.lastExposedAt }
                .prefix(exposureLimit)
            feedback.exposures = Dictionary(uniqueKeysWithValues: Array(keep))
        }
        save(feedback)
    }

    static func recordClick(key: String, now: Date = Date()) {
        var feedback = load()
        var record = feedback.exposures[key] ?? RecommendationExposure()
        record.clicked = true
        record.lastExposedAt = now
        feedback.exposures[key] = record
        save(feedback)
    }

    static func recordNegative(author: String?, genre: String?, now: Date = Date()) {
        var feedback = load()
        if let author, !author.isEmpty { feedback.negativeAuthors[author] = now }
        if let genre, !genre.isEmpty { feedback.negativeGenres[genre] = now }
        save(feedback)
    }

    static func clear() {
        UserDefaults.standard.removeObject(forKey: key)
    }

    private struct StoredFeedback: Codable {
        var exposures: [String: RecommendationExposure] = [:]
        var negativeAuthors: [String: Date] = [:]
        var negativeGenres: [String: Date] = [:]
    }

    private static func save(_ feedback: RecommendationFeedback) {
        let stored = StoredFeedback(
            exposures: feedback.exposures,
            negativeAuthors: feedback.negativeAuthors,
            negativeGenres: feedback.negativeGenres
        )
        guard let data = try? JSONEncoder().encode(stored) else { return }
        UserDefaults.standard.set(data, forKey: key)
    }
}

// MARK: - 端侧用户画像

/// 用户口味画像：只保存聚合后的题材 / 作者 / 媒介权重与代表性书名，不保存阅读正文或逐条轨迹。
struct UserTasteProfile: Codable, Equatable, Sendable {
    var genreWeights: [String: Double] = [:]
    var authorWeights: [String: Double] = [:]
    var mediaWeights: [String: Double] = [:]
    /// 用于生成「因为你常读《X》」这类可解释理由，最多 6 本。
    var representativeTitles: [String] = []
    /// 最近消费过的书名（最多 40 本），用于候选池反查题材与去重，不保存正文或逐条轨迹。
    var recentBookTitles: [String] = []
    var updatedAt: Date = Date()
    var version: Int = 0
    /// 构建输入指纹（RecommendationProfileFingerprint）：未变时复用已存画像不重算。
    /// 可选字段兼容旧版本已存 JSON（缺键解码为 nil，触发一次重算后补齐）。
    var fingerprint: String? = nil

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
    /// 11 个题材桶保留兼容；关键词已清理单字误判（道/剑/唐/宋/明/清），改用复合词。
    static let all: [(name: String, keywords: [String])] = [
        ("玄幻", ["玄幻", "异世", "穿越", "斗气", "魔法", "魔幻"]),
        ("仙侠", ["仙侠", "修仙", "修真", "剑修", "大道", "灵气", "飞升", "宗门"]),
        ("都市", ["都市", "现实", "职场", "商战", "校园", "青春", "婚姻", "情感"]),
        ("言情", ["言情", "爱情", "古言", "现言", "穿越言情", "甜宠", "虐恋", "女主"]),
        ("科幻", ["科幻", "未来", "星际", "机甲", "赛博", "末世", "废土"]),
        ("历史", ["历史", "架空历史", "王朝", "宫廷", "三国", "唐朝", "宋代", "明朝", "清朝"]),
        ("悬疑", ["悬疑", "推理", "惊悚", "恐怖", "犯罪", "侦探", "灵异"]),
        ("军事", ["军事", "战争", "特种", "军旅", "谍战"]),
        ("游戏", ["游戏", "网游", "电竞", "虚拟", "副本"]),
        ("动漫", ["动漫", "漫画", "二次元", "轻小说", "同人"]),
        ("出版", ["出版", "文学", "散文", "传记", "经管", "社科", "历史读物"])
    ]

    /// 多标签匹配：分类字段命中权重 1.0，简介命中降权 0.3（简介噪声大），
    /// 置信度封顶 1.0，低于 0.3 的弱命中丢弃；按置信度降序返回。
    /// 匹配结果缓存：流式重排会对同一批候选反复匹配，缓存后只算首次。
    /// 键为分类 + 简介头部，容量封顶防无界增长。
    private static let matchCacheLock = NSLock()
    private static var matchCache: [String: [(name: String, confidence: Double)]] = [:]

    static func match(category: String?, description: String? = nil) -> [(name: String, confidence: Double)] {
        let categoryText = (category ?? "").lowercased()
        // 简介只看头部：题材信号集中在开头，逐候选对全文做 70+ 次 contains
        // 是候选池变大时排序的主成本之一；截断不改变弱命中量级。
        let descriptionText = String((description ?? "").prefix(240)).lowercased()
        guard !categoryText.isEmpty || !descriptionText.isEmpty else { return [] }
        let cacheKey = categoryText + "\u{1F}" + descriptionText
        matchCacheLock.lock()
        if let cached = matchCache[cacheKey] {
            matchCacheLock.unlock()
            return cached
        }
        matchCacheLock.unlock()
        var results: [(name: String, confidence: Double)] = []
        for entry in all {
            var score = 0.0
            for keyword in entry.keywords {
                // 关键词均为小写中文常量，无需逐次 lowercased。
                if categoryText.contains(keyword) {
                    score += 1.0
                    // 分类命中已满置信度，该题材无需再扫简介。
                    if score >= 1.0 { break }
                } else if descriptionText.contains(keyword) {
                    score += 0.3
                    if score >= 1.0 { break }
                }
            }
            let confidence = min(1.0, score)
            if confidence >= 0.3 {
                results.append((entry.name, confidence))
            }
        }
        let sorted = results.sorted { $0.confidence > $1.confidence }
        matchCacheLock.lock()
        if matchCache.count >= 4096 { matchCache.removeAll(keepingCapacity: true) }
        matchCache[cacheKey] = sorted
        matchCacheLock.unlock()
        return sorted
    }

}

// MARK: - 推荐结果

struct RecommendedBook: Identifiable, Equatable, Sendable {
    let item: SearchBookItem
    let score: Double
    /// 可解释理由，直接展示在书籍卡片下方。
    let reason: String
    let genre: String?
    /// 统一后的媒介类型（文字 / 漫画 / 听书），用于角标与筛选。
    let mediaKind: RecommendationMediaKind

    var id: String { item.id }

    /// 展示相等：除分数外，行/hero 展示与点击/不感兴趣动作依赖的字段全等。
    /// 分数不展示，流式重排只改分数时行视图与整表发布都可跳过，避免整表抖动；
    /// `detailRequestUrl` / `infoHtml` 不在 `SearchBookItem.==` 内，但详情打开依赖，须单独比。
    func isDisplayEqual(to other: RecommendedBook) -> Bool {
        item == other.item
            && item.detailRequestUrl == other.item.detailRequestUrl
            && item.infoHtml == other.item.infoHtml
            && reason == other.reason
            && genre == other.genre
            && mediaKind == other.mediaKind
    }
}

/// 排序时的筛选维度：全部 / 按媒介（文字 / 漫画 / 听书）。
enum RecommendationMediaFilter: String, CaseIterable, Identifiable, Sendable {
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
