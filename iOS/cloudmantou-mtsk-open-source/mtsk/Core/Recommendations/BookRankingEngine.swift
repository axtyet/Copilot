import Foundation

/// 排序权重：预测与价值分离，改权重即可调推荐性格，无需改引擎逻辑。
/// 默认值沿用历史权重（题材 3.0 / 作者 1.4 / 媒介 0.9），新增项量级刻意压在口味信号之下，
/// 负反馈则显著大于对应正信号（借鉴负反馈权重碾压正反馈的策略）。
struct BookRankingWeights: Equatable, Sendable {
    var genre: Double = 3.0
    var author: Double = 1.4
    var media: Double = 0.9
    var originCount: Double = 0.12
    var jitterPersonalized: Double = 0.25
    var jitterPlain: Double = 0.05
    /// 元数据完整度（封面 / 简介 / 分类 / 作者 / 章节字数）满分加成。
    var quality: Double = 0.6
    /// 连载 / 完结状态与字数区间的新鲜度加成上限。
    var freshness: Double = 0.5
    /// 书源换源评分每分加成（封顶见引擎内 clamp）。
    var sourceScore: Double = 0.08
    /// 曝光未点每次的衰减步长（封顶 1.2，14 天冷却恢复）。
    var exposurePenaltyStep: Double = 0.35
    /// 书源体验加成（由客观 `SourceCred` 归一化到 -1...1 后乘系数）。
    var sourceExperience: Double = 0.45
    /// 榜单原始名次衰减热度上限（替代假 `item.weight`）。
    var rankingHeat: Double = 0.9
    /// 细分流派匹配加成。
    var subtag: Double = 0.85
    /// 一级频道匹配加成。
    var channel: Double = 0.45
    /// 不感兴趣的作者 / 题材 / 细分类级负权重（30 天疲劳衰减）。
    var negativeAuthor: Double = 2.2
    var negativeGenre: Double = 1.6
    var negativeSubtag: Double = 1.1
    /// 详情秒退惩罚（14 天轻度冷却）。
    var quickBouncePenalty: Double = 0.9
    /// 「换一批」会话内已上屏书的轻度临时降权（纯内存不落盘，确保换一批真正换新面孔）。
    var sessionSeenPenalty: Double = 0.85
    /// 同作者 / 同书源第 N 本的乘数衰减底数与下限。
    var authorDiversityDecay: Double = 0.6
    var authorDiversityFloor: Double = 0.25
    var sourceDiversityDecay: Double = 0.75
    var sourceDiversityFloor: Double = 0.4

    static let `default` = BookRankingWeights()
}

/// 端侧排序引擎：候选来自全部已启用书源的全源搜索结果，不联网抓正文。
/// 无画像 / 用户关闭个性化时，退化为稳定的热度榜单排序（质量 / 新鲜度 / 去重仍生效）。
enum BookRankingEngine {
    /// - Parameter runtimeKinds: 运行期按书记录的类型（BookRuntimeKindStore），key 为 `SearchBookItem.id`，
    ///   value 为 comic / audio / video 等；用于修正聚合源里漫画、听书条目 sourceType 仍是 text 的情况。
    /// - Parameter feedback: 曝光 / 负反馈 / 书源评分快照；未授权个性化时传 `.empty`。
    /// 取消语义：分段检查 Task.isCancelled（去重/打分/打散各阶段），
    /// 取消后及时停 CPU 并返回 []；调用方（后台发布）以取消标记 +
    /// 发布代次丢弃结果，未取消时结果语义与旧实现完全一致。
    static func rank(
        candidates: [SearchBookItem],
        profile: UserTasteProfile?,
        excludedTitles: Set<String>,
        dismissedIDs: Set<String>,
        mediaFilter: RecommendationMediaFilter = .all,
        channelFilter: RecommendationChannelFilter = .all,
        seed: Int = 0,
        limit: Int = 40,
        runtimeKinds: [String: String] = [:],
        feedback: RecommendationFeedback = .empty,
        weights: BookRankingWeights = .default,
        lanes: [String: RecommendationLane] = [:],
        quota: RecommendationMixQuota = .default,
        /// explore 榜单召回命中的书（feedbackKey 集合）：计入热门通道配额，
        /// 理由标注榜单来源；跨源去重后按书名+作者仍可命中。
        rankingKeys: Set<String> = [],
        /// 榜单原始名次（feedbackKey → 1-based rank），用于真热度衰减 `1 / log2(rank + 1)`。
        rankingRanks: [String: Int] = [:],
        /// 书源客观信誉分（alias → 0~100 `SourceCred`），用于去重代表源选优与体验分加权。
        sourceCredScores: [String: Double] = [:],
        /// 实测镜像组映射（alias → groupID），去重时同镜像组只计 1 个独立站点。
        mirrorGroupByAlias: [String: String] = [:],
        /// 本会话上一批已展示书键（feedbackKey 集合）：仅作轻度临时降权让「换一批」出新面孔，不落盘不永久屏蔽。
        sessionSeenKeys: Set<String> = [],
        now: Date = Date()
    ) -> [RecommendedBook] {
        guard !Task.isCancelled else { return [] }

        // 1. Filter（前置归一化书名排除 + 去重后媒介筛选与 ID 不感兴趣）
        let prefiltered = prefilteredCandidates(
            candidates, excludedTitles: excludedTitles, dismissedIDs: dismissedIDs
        )
        guard !Task.isCancelled else { return [] }

        // 2. Deduplicator & Hydrator（代表源按元数据 + SourceCred 选优，合并同书通道归属并去镜像算独立站点数）
        let deduped = deduplicated(prefiltered, lanes: lanes, sourceCredScores: sourceCredScores)
        let effectiveLanes = deduped.resolvedLanes
        let hydrated = hydrate(
            deduped.items,
            runtimeKinds: runtimeKinds,
            mediaFilter: mediaFilter,
            channelFilter: channelFilter,
            excludedTitles: excludedTitles,
            dismissedIDs: dismissedIDs,
            rankingKeys: rankingKeys,
            rankingRanks: rankingRanks,
            mirrorGroupByAlias: mirrorGroupByAlias
        )
        guard !Task.isCancelled else { return [] }

        // 3. Scorers（输出结构化 ScoreBreakdown，彻底移除假 `item.weight` 热度）
        let personalized = profile.map { !$0.isEmpty } ?? false
        let activeGenreWeights: [String: Double] = {
            if let standard = profile?.standardGenreWeights, !standard.isEmpty { return standard }
            return profile?.genreWeights ?? [:]
        }()
        let usesStandardGenres = !(profile?.standardGenreWeights?.isEmpty ?? true)
        let maxGenre = max(1.0, activeGenreWeights.values.max() ?? 1.0)
        let maxChannel = max(1.0, profile?.channelWeights?.values.max() ?? 1.0)
        let maxSubtag = max(1.0, profile?.subtagWeights?.values.max() ?? 1.0)
        let maxAuthor = max(1.0, profile?.authorWeights.values.max() ?? 1.0)
        let maxMedia = max(1.0, profile?.mediaWeights.values.max() ?? 1.0)
        let legacyFallbackTitle = profile?.representativeTitles.first

        var scoredUnsorted: [RecommendedBook] = []
        scoredUnsorted.reserveCapacity(hydrated.count)
        for (index, entry) in hydrated.enumerated() {
            if index % 128 == 0, Task.isCancelled { return [] }
            scoredUnsorted.append(
                scoreCandidate(
                    entry,
                    profile: profile,
                    personalized: personalized,
                    usesStandardGenres: usesStandardGenres,
                    maxGenre: maxGenre,
                    maxChannel: maxChannel,
                    maxSubtag: maxSubtag,
                    maxAuthor: maxAuthor,
                    maxMedia: maxMedia,
                    legacyFallbackTitle: legacyFallbackTitle,
                    seed: seed,
                    feedback: feedback,
                    weights: weights,
                    sourceCredScores: sourceCredScores,
                    sessionSeenKeys: sessionSeenKeys,
                    now: now
                )
            )
        }
        guard !Task.isCancelled else { return [] }
        let scored = scoredUnsorted.sorted { $0.score > $1.score }

        // 4. Diversity & Quota Selector
        // 有通道配额时直接把保留了每通道头部 `limit` 本的 `capped` 送入 `applyQuotaMix`：
        // 避免先做全局 `limit * 2` 截断把无口味加分的探索候选裁掉（此前导致「多换口味 50%」被压到 ~20%）。
        let diversified = applyDiversityDecay(scored, weights: weights)
        guard !Task.isCancelled else { return [] }
        let capped = cappedPool(diversified, limit: limit, lanes: effectiveLanes)
        let result: [RecommendedBook]
        if !effectiveLanes.isEmpty {
            let familiarGenres = familiarGenreSet(from: profile)
            result = applyQuotaMix(capped, lanes: effectiveLanes, quota: quota, limit: limit, familiarGenres: familiarGenres)
        } else {
            result = selectScattered(capped, limit: limit)
        }
        return Task.isCancelled ? [] : result
    }

    private struct HydratedCandidate {
        let item: SearchBookItem
        let kind: RecommendationMediaKind
        let taxonomy: ContentTaxonomyResult
        let uniqueOriginCount: Int
        let listRank: Int?
        let isRankingHit: Bool
    }

    private static func hydrate(
        _ deduplicatedItems: [SearchBookItem],
        runtimeKinds: [String: String],
        mediaFilter: RecommendationMediaFilter,
        channelFilter: RecommendationChannelFilter,
        excludedTitles: Set<String>,
        dismissedIDs: Set<String>,
        rankingKeys: Set<String>,
        rankingRanks: [String: Int],
        mirrorGroupByAlias: [String: String]
    ) -> [HydratedCandidate] {
        var result: [HydratedCandidate] = []
        result.reserveCapacity(deduplicatedItems.count)
        for item in deduplicatedItems {
            let kind = RecommendationMediaResolver.kind(for: item, runtimeType: runtimeKinds[item.id])
            guard mediaFilter.matches(kind) else { continue }
            let title = normalized(item.bookName)
            if excludedTitles.contains(title) { continue }
            if dismissedIDs.contains(item.id) || dismissedIDs.contains(item.searchResultID) || dismissedIDs.contains(title) {
                continue
            }
            let key = feedbackKey(for: item)
            let isRankingHit = rankingKeys.contains(key) || rankingRanks[key] != nil
            let taxonomy = ContentTaxonomy.classify(category: item.category, description: item.desc, sourceType: item.sourceType)
            if channelFilter != .all,
               !channelFilter.matches(channels: Set(taxonomy.channels.keys), isRankingHit: isRankingHit) {
                continue
            }
            let uniqueOrigins = uniqueOriginCount(for: item, mirrorGroupByAlias: mirrorGroupByAlias)
            result.append(HydratedCandidate(
                item: item,
                kind: kind,
                taxonomy: taxonomy,
                uniqueOriginCount: uniqueOrigins,
                listRank: rankingRanks[key],
                isRankingHit: isRankingHit
            ))
        }
        return result
    }

    /// 去镜像后的独立站点数：同一镜像组的多个源只计 1 站，防镜像站刷高热度。
    static func uniqueOriginCount(for item: SearchBookItem, mirrorGroupByAlias: [String: String]) -> Int {
        guard !mirrorGroupByAlias.isEmpty else { return max(1, item.originCount) }
        let aliases = item.origins.isEmpty ? [item.sourceID] : item.origins
        var unique = Set<String>()
        for alias in aliases {
            unique.insert(mirrorGroupByAlias[alias] ?? "alias:\(alias)")
        }
        return max(1, unique.count)
    }

    private static func scoreCandidate(
        _ entry: HydratedCandidate,
        profile: UserTasteProfile?,
        personalized: Bool,
        usesStandardGenres: Bool,
        maxGenre: Double,
        maxChannel: Double,
        maxSubtag: Double,
        maxAuthor: Double,
        maxMedia: Double,
        legacyFallbackTitle: String?,
        seed: Int,
        feedback: RecommendationFeedback,
        weights: BookRankingWeights,
        sourceCredScores: [String: Double],
        sessionSeenKeys: Set<String>,
        now: Date
    ) -> RecommendedBook {
        let item = entry.item
        let kind = entry.kind
        let taxonomy = entry.taxonomy
        let genreMatches = ContentTaxonomy.legacyGenres(from: taxonomy)
        let genre = taxonomy.genres.first?.genre.rawValue ?? genreMatches.first?.name
        let legacyGenre = genreMatches.first?.name
        var reason = String(localized: "来自全源热门榜单")
        var hasPersonalizedReason = false
        var matchedSubtag: String?

        // TasteScorer
        var taste = 0.0
        if personalized, let profile {
            var weightedGenre = 0.0
            var bestMatchedGenreKey: String?
            var bestMatchedGenreContribution = 0.0
            if usesStandardGenres, let standardWeights = profile.standardGenreWeights {
                for match in taxonomy.genres {
                    let key = match.genre.rawValue
                    if let weight = standardWeights[key] {
                        let contribution = match.confidence * (weight / maxGenre)
                        weightedGenre += contribution
                        if contribution > bestMatchedGenreContribution {
                            bestMatchedGenreContribution = contribution
                            bestMatchedGenreKey = key
                        }
                    }
                }
            } else {
                for match in genreMatches {
                    if let weight = profile.genreWeights[match.name] {
                        let contribution = match.confidence * (weight / maxGenre)
                        weightedGenre += contribution
                        if contribution > bestMatchedGenreContribution {
                            bestMatchedGenreContribution = contribution
                            bestMatchedGenreKey = match.name
                        }
                    }
                }
            }
            let genreHit = min(1.0, weightedGenre)
            taste += genreHit * weights.genre

            if let channelWeights = profile.channelWeights, !channelWeights.isEmpty {
                let bestChannelHit = taxonomy.channels.compactMap { channel, conf -> Double? in
                    guard let w = channelWeights[channel.rawValue] else { return nil }
                    return conf * (w / maxChannel)
                }.max() ?? 0
                taste += bestChannelHit * weights.channel
            }

            if let subtagWeights = profile.subtagWeights, !subtagWeights.isEmpty {
                var bestSubtagScore = 0.0
                for tag in taxonomy.subtags {
                    if let w = subtagWeights[tag], w / maxSubtag > bestSubtagScore {
                        bestSubtagScore = w / maxSubtag
                        matchedSubtag = tag
                    }
                }
                taste += bestSubtagScore * weights.subtag
            }

            // 性向 / CP 隔离：命中用户偏好取向时加权；未读过纯爱/百合/女尊时轻度降权避免串推。
            if !taxonomy.orientations.isEmpty {
                let orientationWeights = profile.orientationWeights ?? [:]
                let maxOrientation = max(orientationWeights.values.max() ?? 0, 0.0001)
                let matchedOrientationWeight = taxonomy.orientations.compactMap { orientationWeights[$0.rawValue] }.max()
                if let matchedOrientationWeight {
                    taste += (matchedOrientationWeight / maxOrientation) * weights.channel
                } else if taxonomy.orientations.contains(where: \.requiresExplicitPreference) {
                    taste -= 0.35
                }
            }

            var authorHit = 0.0
            if let author = item.author, let weight = profile.authorWeights[author] {
                authorHit = weight / maxAuthor
                taste += authorHit * weights.author
            }
            if let mediaKey = mediaKey(for: kind), let weight = profile.mediaWeights[mediaKey] {
                taste += (weight / maxMedia) * weights.media
            }

            let genreAnchorTitle = representativeTitle(
                forGenres: [bestMatchedGenreKey, genre, legacyGenre],
                profile: profile,
                legacyFallback: legacyFallbackTitle
            )
            let authorAnchorTitle = representativeTitle(
                forAuthor: item.author,
                profile: profile,
                legacyFallback: legacyFallbackTitle
            )

            if let matchedSubtag {
                let genreText = genre.map { " / \($0)" } ?? ""
                if let anchor = genreAnchorTitle {
                    reason = String(localized: "与你常读的《\(anchor)》同属 · \(matchedSubtag)\(genreText)")
                } else {
                    reason = String(localized: "贴合你的偏好 · \(matchedSubtag)\(genreText)")
                }
                hasPersonalizedReason = true
            } else if genreHit > 0.15, let displayGenre = bestMatchedGenreKey ?? genre {
                if let anchor = genreAnchorTitle {
                    reason = String(localized: "与你常读的《\(anchor)》同题材 · \(displayGenre)")
                } else {
                    reason = String(localized: "贴合你的口味 · \(displayGenre)")
                }
                hasPersonalizedReason = true
            } else if authorHit > 0.15, let author = trimmedNonEmptyString(item.author) {
                if let anchor = authorAnchorTitle {
                    reason = String(localized: "你读过《\(anchor)》作者的作品")
                } else {
                    reason = String(localized: "你常读的作者 · \(author)")
                }
                hasPersonalizedReason = true
            } else if let genre {
                reason = String(localized: "探索新题材 · \(genre)")
            }
        } else if let genre {
            reason = String(localized: "热门 · \(genre)")
        }

        // TrueHeatScorer（已彻底移除假 `item.weight` 热度）
        var trueHeat = log1p(Double(max(1, entry.uniqueOriginCount))) * weights.originCount
        if let rank = entry.listRank, rank > 0 {
            trueHeat += (1.0 / log2(Double(rank) + 1.0)) * weights.rankingHeat
        }
        if entry.isRankingHit, !hasPersonalizedReason {
            if let rank = entry.listRank, rank > 0 {
                reason = genre.map { String(localized: "书源\($0)榜 Top \(rank)") }
                    ?? String(localized: "书源榜单 Top \(rank)")
            } else {
                reason = genre.map { String(localized: "书源榜单 · \($0)") }
                    ?? String(localized: "书源榜单")
            }
        }

        // SourceExperienceScorer
        var sourceExperience = 0.0
        if let cred = sourceCredScores[item.sourceID] {
            sourceExperience += ((cred - 50.0) / 50.0) * weights.sourceExperience
        }
        if let sourceScore = feedback.sourceScores[item.sourceID] {
            sourceExperience += Double(max(-5, min(5, sourceScore))) * weights.sourceScore
        }

        // MetadataFreshnessScorer
        let metadataFreshness = qualityScore(item) * weights.quality + freshnessScore(item) * weights.freshness

        // NegativeFeedbackScorer（同时核对 21 类与旧 11 桶键，确保旧降权记录与新面板都能生效）
        let sessionSeen = (!sessionSeenKeys.isEmpty && sessionSeenKeys.contains(feedbackKey(for: item)))
            ? weights.sessionSeenPenalty : 0
        let negative = exposurePenalty(item, feedback: feedback, weights: weights, now: now)
            + negativePenalty(item, genre: genre, legacyGenre: legacyGenre, subtags: taxonomy.subtags, feedback: feedback, weights: weights, now: now)
            + quickBouncePenalty(item, feedback: feedback, weights: weights, now: now)
            + sessionSeen

        let jitter = stableJitter(item.id, seed: seed) * (personalized ? weights.jitterPersonalized : weights.jitterPlain)
        let total = taste + trueHeat + sourceExperience + metadataFreshness + jitter - negative

        if entry.uniqueOriginCount > 1 {
            reason += String(localized: " · \(entry.uniqueOriginCount) 个书源可读")
        }
        let breakdown = BookScoreBreakdown(
            taste: taste,
            trueHeat: trueHeat,
            sourceExperience: sourceExperience,
            metadataFreshness: metadataFreshness,
            negativePenalty: negative,
            matchedSubtag: matchedSubtag,
            listRank: entry.listRank,
            uniqueOriginCount: entry.uniqueOriginCount,
            subtags: taxonomy.subtags
        )
        return RecommendedBook(
            item: item,
            score: total,
            reason: reason,
            genre: legacyGenre ?? genre,
            mediaKind: kind,
            scoreBreakdown: breakdown
        )
    }

    /// 打散前的候选池封顶：头部 `limit × 8` 本足够打散与补位；
    /// 有通道信息时再并入每通道头部 `limit` 本，保证配额探索位不被高分通道挤出池外。
    /// 保持原排序顺序（按 diversified 下标归并），不改变相对名次语义。
    static func cappedPool(
        _ diversified: [RecommendedBook],
        limit: Int,
        lanes: [String: RecommendationLane]
    ) -> [RecommendedBook] {
        let headCount = max(limit, limit * 8)
        guard diversified.count > headCount else { return diversified }
        var keep = Set(diversified.prefix(headCount).map(\.item.id))
        if !lanes.isEmpty {
            var perLane: [RecommendationLane: Int] = [:]
            for entry in diversified {
                let lane = lanes[entry.item.id] ?? .popular
                let taken = perLane[lane] ?? 0
                if taken < limit {
                    keep.insert(entry.item.id)
                    perLane[lane] = taken + 1
                }
            }
        }
        return diversified.filter { keep.contains($0.item.id) }
    }

    /// 多样性打散：同一题材连续不超过 2 本，避免整页被单一题材刷屏；同时保证不重复、不丢候选。
    /// 逐项选择时带剩余量前瞻：优先取排序最靠前、且选后剩余候选仍存在
    /// 「连续不超过 2 本」补全方案者，避免前段贪心耗尽某题材、尾部被迫连续
    /// （如 AAAAAABBBBBB 旧实现输出尾部连续 4 本 B）。只要可行排列存在即输出
    /// 连续不超过 2 本；不可行（如单题材）时退回原贪心，候选全部保留到 limit。
    /// 题材为空视为通配分隔，不计连续。internal 供固定顺序回归测试直接构造。
    static func selectScattered(_ diversified: [RecommendedBook], limit: Int) -> [RecommendedBook] {
        var pending: [RecommendedBook] = []
        var seen = Set<String>()
        for candidate in diversified where seen.insert(candidate.item.id).inserted {
            pending.append(candidate)
        }
        var result: [RecommendedBook] = []
        var lastGenre = ""
        var streak = 0
        while result.count < limit, !pending.isEmpty {
            // 取消检查点：返回已选部分，rank 阶段检查会统一转 []。
            if Task.isCancelled { return result }
            let slots = min(limit - result.count, pending.count)
            var remaining: [String: Int] = [:]
            for candidate in pending { remaining[candidate.genre ?? "", default: 0] += 1 }
            var index: Int?
            var triedGenres = Set<String>()
            for (offset, candidate) in pending.enumerated() {
                let genre = candidate.genre ?? ""
                guard triedGenres.insert(genre).inserted else { continue }
                if genre == lastGenre, !genre.isEmpty, streak >= 2 { continue }
                var afterPick = remaining
                afterPick[genre] = (afterPick[genre] ?? 0) - 1
                let nextStreak = genre.isEmpty ? 0 : (genre == lastGenre ? streak + 1 : 1)
                if canCompleteScattered(afterPick, slots: slots - 1, lastGenre: genre, streak: nextStreak) {
                    index = offset
                    break
                }
            }
            if index == nil {
                // 无可行补全（剩余题材分布本身不可打散）：退回原贪心，保证不丢候选。
                if streak >= 2, !lastGenre.isEmpty,
                   let alternative = pending.firstIndex(where: { ($0.genre ?? "") != lastGenre }) {
                    index = alternative
                } else {
                    index = 0
                }
            }
            let candidate = pending.remove(at: index ?? 0)
            result.append(candidate)
            let genre = candidate.genre ?? ""
            if genre.isEmpty {
                lastGenre = ""
                streak = 0
            } else if genre == lastGenre {
                streak += 1
            } else {
                lastGenre = genre
                streak = 1
            }
        }
        return result
    }

    /// 剩余题材分布能否补全出 slots 本且同题材连续不超过 2 本（可留未选候选）。
    /// 用「每步取剩余最多且不违反连续上限的题材」模拟判定：该贪心对
    /// 连续上限重排的可行性判定是完备的（小规模穷举核对无反例）。
    private static func canCompleteScattered(
        _ counts: [String: Int],
        slots: Int,
        lastGenre: String,
        streak: Int
    ) -> Bool {
        guard slots > 0 else { return true }
        var remaining = counts
        var last = lastGenre
        var run = streak
        for _ in 0..<slots {
            var bestGenre: String?
            var bestCount = 0
            for (genre, count) in remaining where count > bestCount {
                if genre == last, !genre.isEmpty, run >= 2 { continue }
                bestGenre = genre
                bestCount = count
            }
            guard let genre = bestGenre else { return false }
            remaining[genre] = bestCount - 1
            if genre.isEmpty {
                last = ""
                run = 0
            } else if genre == last {
                run += 1
            } else {
                last = genre
                run = 1
            }
        }
        return true
    }

    /// 序列中是否存在同题材（非空）连续超过 2 本。
    private static func hasGenreStreakViolation(_ entries: [RecommendedBook]) -> Bool {
        var last = ""
        var run = 0
        for entry in entries {
            let genre = entry.genre ?? ""
            if genre.isEmpty {
                last = ""
                run = 0
            } else if genre == last {
                run += 1
                if run > 2 { return true }
            } else {
                last = genre
                run = 1
            }
        }
        return false
    }

    /// 按配额从各通道独立保序打散选入，再按比例均匀交错排列（Bresenham 进度调度）：
    /// 每通道独立选取避免高分个性化把无口味分的探索候选挤出池外；探索桶优先真非熟悉题材，
    /// 按比例交错让 50%「多换口味」或 70%「贴合口味」从首屏到末尾均匀生效而非扎堆尾部。
    private static func applyQuotaMix(
        _ pool: [RecommendedBook],
        lanes: [String: RecommendationLane],
        quota: RecommendationMixQuota,
        limit: Int,
        familiarGenres: Set<String> = []
    ) -> [RecommendedBook] {
        var buckets: [RecommendationLane: [RecommendedBook]] = [.personalized: [], .popular: [], .explore: []]
        var seenIDs = Set<String>()
        for entry in pool where seenIDs.insert(entry.item.id).inserted {
            buckets[lanes[entry.item.id] ?? .popular, default: []].append(entry)
        }
        let order: [RecommendationLane] = [.personalized, .popular, .explore]
        // 第一阶段：各通道先取目标名额（向上取整保证小列表也有探索位），不足的通道全取。
        var counts: [RecommendationLane: Int] = [:]
        for lane in order {
            let allowance = max(1, Int((Double(limit) * quota.share(for: lane)).rounded(.up)))
            counts[lane] = min(allowance, buckets[lane]?.count ?? 0)
        }
        // 第二阶段：某通道为空 / 不足留下的空位，按池中原排序从其余通道未选的剩余候选补足，
        // 直到 min(limit, seenIDs.count)，不因彼此让位提前结束。
        var selected = counts.values.reduce(0, +)
        while selected > limit {
            // 各路名额向上取整之和可能超过 limit，从名额最多的通道回收，保住小列表的探索位。
            guard let lane = order.max(by: { (counts[$0] ?? 0) < (counts[$1] ?? 0) }),
                  (counts[lane] ?? 0) > 0 else { break }
            counts[lane] = (counts[lane] ?? 0) - 1
            selected -= 1
        }
        if selected < limit {
            var seenPerLane: [RecommendationLane: Int] = [:]
            for entry in pool where selected < limit {
                let lane = lanes[entry.item.id] ?? .popular
                let position = seenPerLane[lane] ?? 0
                seenPerLane[lane] = position + 1
                // 仅在扫描到所属桶「尚未分配名额」的位置时才递增该通道名额，严格按分序补位。
                if position >= (counts[lane] ?? 0), (counts[lane] ?? 0) < (buckets[lane]?.count ?? 0) {
                    counts[lane] = (counts[lane] ?? 0) + 1
                    selected += 1
                }
            }
        }
        // 各通道独立按目标名额做题材打散选取；探索桶先从真非熟悉题材挑满，不足再补兜底。
        var pickedByLane: [RecommendationLane: [RecommendedBook]] = [:]
        for lane in order {
            let target = counts[lane] ?? 0
            guard target > 0, let bucket = buckets[lane], !bucket.isEmpty else { continue }
            if lane == .explore, !familiarGenres.isEmpty {
                let novel = bucket.filter { !isFamiliarGenre($0, in: familiarGenres) }
                let familiar = bucket.filter { isFamiliarGenre($0, in: familiarGenres) }
                if !novel.isEmpty {
                    var chosen = selectScattered(novel, limit: min(target, novel.count))
                    if chosen.count < target, !familiar.isEmpty {
                        chosen.append(contentsOf: selectScattered(familiar, limit: target - chosen.count))
                    }
                    pickedByLane[lane] = chosen
                    continue
                }
            }
            pickedByLane[lane] = selectScattered(bucket, limit: target)
        }
        // 按比例均匀交错输出：每次发射进度 `(used + 0.5) / target` 最小的通道，
        // 避免 1:1:1 轮询导致高占比通道（如 50% 探索或 70% 个性化）扎堆列表尾部。
        let totalToEmit = pickedByLane.values.reduce(0) { $0 + $1.count }
        var result: [RecommendedBook] = []
        result.reserveCapacity(totalToEmit)
        var emitted: [RecommendationLane: Int] = [:]
        while result.count < totalToEmit {
            var bestLane: RecommendationLane?
            var bestProgress = Double.greatestFiniteMagnitude
            for lane in order {
                let target = pickedByLane[lane]?.count ?? 0
                let used = emitted[lane] ?? 0
                guard used < target else { continue }
                let progress = (Double(used) + 0.5) / Double(target)
                if progress < bestProgress {
                    bestProgress = progress
                    bestLane = lane
                }
            }
            guard let lane = bestLane, let bucket = pickedByLane[lane] else { break }
            let index = emitted[lane] ?? 0
            emitted[lane] = index + 1
            var entry = bucket[index]
            if lane == .explore, !entry.reason.hasPrefix("换个口味") {
                entry = RecommendedBook(
                    item: entry.item, score: entry.score,
                    reason: exploreReason(for: entry),
                    genre: entry.genre, mediaKind: entry.mediaKind,
                    scoreBreakdown: entry.scoreBreakdown
                )
            }
            result.append(entry)
        }
        // 交错输出可能在某通道耗尽后形成同题材尾部连续；若保留已选集合
        // （即配额与数量不变）仍存在连续不超过 2 本的重排，则做同一打散修正，
        // 不可行时保持交错原样。
        if hasGenreStreakViolation(result) {
            var genreCounts: [String: Int] = [:]
            for entry in result { genreCounts[entry.genre ?? "", default: 0] += 1 }
            if canCompleteScattered(genreCounts, slots: result.count, lastGenre: "", streak: 0) {
                return selectScattered(result, limit: result.count)
            }
        }
        return result
    }

    /// 探索通道统一生成简洁、无重复词且不自相矛盾的理由（始终以「换个口味」开头）。
    /// 优先展示细粒度 21 大类（如「轻小说同人」而非旧桶「玄幻」），避免常读玄幻的读者在探索位看到「换个口味 · 玄幻」。
    private static func exploreReason(for entry: RecommendedBook) -> String {
        let classified = ContentTaxonomy.classify(
            category: entry.item.category,
            description: entry.item.desc,
            sourceType: entry.item.sourceType
        )
        if let genre = classified.genres.first?.genre.rawValue ?? trimmedNonEmptyString(entry.genre) {
            return String(localized: "换个口味 · \(genre)")
        }
        if let rank = entry.scoreBreakdown?.listRank, rank > 0 {
            return String(localized: "换个口味 · 书源榜单 Top \(rank)")
        }
        return String(localized: "换个口味 · 热门探索")
    }

    /// 新画像严格按题材查真实代表书（无对应代表书则返回 nil，不借用其他题材书名）；
    /// 旧版 JSON / 简化夹具无 `genreRepresentativeTitles` 时兼容回退 `representativeTitles.first`。
    private static func representativeTitle(
        forGenres candidates: [String?],
        profile: UserTasteProfile,
        legacyFallback: String?
    ) -> String? {
        if let map = profile.genreRepresentativeTitles {
            for key in candidates {
                if let key, let title = trimmedNonEmptyString(map[key]) {
                    return title
                }
            }
            return nil
        }
        return legacyFallback
    }

    private static func representativeTitle(
        forAuthor author: String?,
        profile: UserTasteProfile,
        legacyFallback: String?
    ) -> String? {
        if let map = profile.authorRepresentativeTitles {
            guard let author else { return nil }
            return trimmedNonEmptyString(map[author])
        }
        return legacyFallback
    }

    /// 用户最熟悉的 Top-2 题材集合：21 类新画像保留细粒度避免把轻小说/西方奇幻混为一谈；
    /// 旧 11 桶画像按旧桶匹配。
    private static func familiarGenreSet(from profile: UserTasteProfile?) -> Set<String> {
        guard let profile else { return [] }
        if let standard = profile.standardGenreWeights, !standard.isEmpty {
            return Set(standard.sorted { $0.value > $1.value }.prefix(2).map(\.key))
        }
        return ContentTaxonomy.expandedGenreNames(profile.topGenres.prefix(2))
    }

    private static func isFamiliarGenre(_ entry: RecommendedBook, in familiarGenres: Set<String>) -> Bool {
        let classified = ContentTaxonomy.classify(
            category: entry.item.category,
            description: entry.item.desc,
            sourceType: entry.item.sourceType
        )
        if let primary = classified.genres.first?.genre {
            if familiarGenres.contains(primary.rawValue) { return true }
            // 旧画像集合存的是 11 桶名时，核对主类所属旧桶；21 类集合不含被拆分的粗桶名。
            if familiarGenres.contains(primary.legacyBucket) { return true }
            return false
        }
        if let genre = trimmedNonEmptyString(entry.genre) {
            if familiarGenres.contains(genre) { return true }
            if let std = StandardGenre(rawValue: genre), familiarGenres.contains(std.legacyBucket) {
                return true
            }
        }
        return false
    }

    static func normalized(_ title: String) -> String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "《", with: "")
            .replacingOccurrences(of: "》", with: "")
            .lowercased()
    }

    /// 曝光 / 点击记录的键：归一化书名 + 作者，跨书源同一本书共享。
    static func feedbackKey(for item: SearchBookItem) -> String {
        normalized(item.bookName) + "\u{1F}" + normalized(item.author ?? "")
    }

    /// 去重前的安全前置过滤：只剔除「归一化书名命中排除集或不感兴趣集」的条目。
    /// 同书跨源书名归一化一致，整组同进同退，与去重后按书名过滤结果等价；
    /// 无排除集时原样返回，不多扫一遍。internal 供等价性单测直接构造。
    static func prefilteredCandidates(
        _ candidates: [SearchBookItem],
        excludedTitles: Set<String>,
        dismissedIDs: Set<String>
    ) -> [SearchBookItem] {
        guard !excludedTitles.isEmpty || !dismissedIDs.isEmpty else { return candidates }
        return candidates.filter { item in
            let title = normalized(item.bookName)
            return !excludedTitles.contains(title) && !dismissedIDs.contains(title)
        }
    }

    // MARK: - 同书跨源去重

    /// 同名同作者只保留一条：优先元数据完整、客观 `SourceCred` 高者，合并 origins、缺失字段与更高优先级通道归属。
    private static func deduplicated(
        _ candidates: [SearchBookItem],
        lanes: [String: RecommendationLane] = [:],
        sourceCredScores: [String: Double] = [:]
    ) -> (items: [SearchBookItem], resolvedLanes: [String: RecommendationLane]) {
        var best: [String: SearchBookItem] = [:]
        var order: [String] = []
        var resolvedLanes = lanes
        for (index, item) in candidates.enumerated() {
            // 取消检查点：返回空由 rank 的阶段检查统一转 []。
            if index % 256 == 0, Task.isCancelled { return ([], [:]) }
            let key = feedbackKey(for: item)
            guard let existing = best[key] else {
                best[key] = item
                order.append(key)
                continue
            }
            let winner = isBetter(item, than: existing, sourceCredScores: sourceCredScores) ? item : existing
            let loser = winner.id == item.id ? existing : item
            best[key] = merging(winner, fillingFrom: loser)
            if !lanes.isEmpty,
               let promoted = higherPriorityLane(resolvedLanes[winner.id], resolvedLanes[loser.id]) {
                resolvedLanes[winner.id] = promoted
            }
        }
        return (order.compactMap { best[$0] }, resolvedLanes)
    }

    /// 通道归属合并优先级：`personalized > explore > popular`，供去重与 ViewModel 合并共用。
    static func higherPriorityLane(
        _ lhs: RecommendationLane?,
        _ rhs: RecommendationLane?
    ) -> RecommendationLane? {
        guard let lhs else { return rhs }
        guard let rhs else { return lhs }
        if lhs == .personalized || rhs == .personalized { return .personalized }
        if lhs == .explore || rhs == .explore { return .explore }
        return .popular
    }

    private static func isBetter(
        _ lhs: SearchBookItem,
        than rhs: SearchBookItem,
        sourceCredScores: [String: Double]
    ) -> Bool {
        let leftQuality = qualityScore(lhs)
        let rightQuality = qualityScore(rhs)
        if leftQuality != rightQuality { return leftQuality > rightQuality }
        if !sourceCredScores.isEmpty {
            let leftCred = sourceCredScores[lhs.sourceID] ?? SourceIntelligenceScorer.coldStartBaseline
            let rightCred = sourceCredScores[rhs.sourceID] ?? SourceIntelligenceScorer.coldStartBaseline
            if abs(leftCred - rightCred) > 0.1 { return leftCred > rightCred }
        }
        if lhs.weight != rhs.weight { return lhs.weight > rhs.weight }
        return lhs.originCount > rhs.originCount
    }

    private static func merging(_ item: SearchBookItem, fillingFrom other: SearchBookItem) -> SearchBookItem {
        func fill(_ value: String?, _ fallback: String?) -> String? {
            trimmedNonEmptyString(value) != nil ? value : fallback
        }
        return SearchBookItem(
            sourceID: item.sourceID,
            sourceName: item.sourceName,
            sourceType: item.sourceType,
            weight: item.weight,
            bookName: item.bookName,
            author: fill(item.author, other.author),
            detailUrl: item.detailUrl,
            detailRequestUrl: item.detailRequestUrl,
            url: item.url,
            cover: fill(item.cover, other.cover),
            desc: fill(item.desc, other.desc),
            category: fill(item.category, other.category),
            status: fill(item.status, other.status),
            lastChapterTitle: fill(item.lastChapterTitle, other.lastChapterTitle),
            wordCount: fill(item.wordCount, other.wordCount),
            // origins 只用于 originCount 热度信号；同书被上千源命中时无界合并
            // 会让每次去重都做大集合排序，封顶后热度量级不变。
            origins: Array(Set(item.origins + other.origins).prefix(64)).sorted(),
            infoHtml: item.infoHtml
        )
    }

    // MARK: - 质量 / 新鲜度 / 衰减

    /// 元数据完整度 0...1：封面与简介权重最高，聚合源垃圾条目通常两者皆缺。
    static func qualityScore(_ item: SearchBookItem) -> Double {
        var score = 0.0
        if trimmedNonEmptyString(item.cover) != nil { score += 0.3 }
        if trimmedNonEmptyString(item.desc) != nil { score += 0.3 }
        if trimmedNonEmptyString(item.category) != nil { score += 0.2 }
        if trimmedNonEmptyString(item.author) != nil { score += 0.1 }
        if trimmedNonEmptyString(item.lastChapterTitle) != nil || trimmedNonEmptyString(item.wordCount) != nil { score += 0.1 }
        return score
    }

    /// 新鲜度 0...1：候选无更新时间字段，以连载状态与字数区间近似——
    /// 正常连载 / 已完结加分，断更 / 暂停不加分，字数适中（50 万–600 万字）再加分。
    static func freshnessScore(_ item: SearchBookItem) -> Double {
        var score = 0.0
        let status = item.status ?? ""
        if status.contains("完结") || status.contains("完本") || status.contains("已完") {
            score += 0.6
        } else if status.contains("连载") || status.contains("更新") {
            score += 0.5
        }
        if let words = wordCountValue(item.wordCount) {
            if (500_000...6_000_000).contains(words) {
                score += 0.4
            } else if words >= 100_000 {
                score += 0.2
            }
        }
        return min(1.0, score)
    }

    /// 解析「123万字 / 45.6万 / 890000字」等字数字符串，无法解析返回 nil。
    private static func wordCountValue(_ raw: String?) -> Double? {
        guard let raw else { return nil }
        let digits = raw.filter { $0.isNumber || $0 == "." }
        guard let value = Double(digits), value > 0 else { return nil }
        return raw.contains("万") ? value * 10_000 : value
    }

    /// 曝光多次未点击逐步降权；点击过的不罚，14 天冷却后衰减恢复。
    private static func exposurePenalty(
        _ item: SearchBookItem,
        feedback: RecommendationFeedback,
        weights: BookRankingWeights,
        now: Date
    ) -> Double {
        guard let record = feedback.exposures[feedbackKey(for: item)],
              !record.clicked, record.count >= 2 else { return 0 }
        let days = max(0, now.timeIntervalSince(record.lastExposedAt) / 86_400)
        let cooldown = exp(-days / 14)
        return min(1.2, weights.exposurePenaltyStep * Double(record.count - 1)) * cooldown
    }

    /// 反馈疲劳：不感兴趣后 30 天内同作者 / 同题材 / 同细分类持续降权，强度随时间指数衰减。
    private static func negativePenalty(
        _ item: SearchBookItem,
        genre: String?,
        legacyGenre: String? = nil,
        subtags: [String] = [],
        feedback: RecommendationFeedback,
        weights: BookRankingWeights,
        now: Date
    ) -> Double {
        func fatigue(_ date: Date?) -> Double {
            guard let date else { return 0 }
            let days = max(0, now.timeIntervalSince(date) / 86_400)
            return days >= 30 ? 0 : exp(-days / 30)
        }
        var penalty = 0.0
        if let author = item.author {
            penalty += weights.negativeAuthor * fatigue(feedback.negativeAuthors[author])
        }
        let maxGenreFatigue = [genre, legacyGenre]
            .compactMap { $0 }
            .map { fatigue(feedback.negativeGenres[$0]) }
            .max() ?? 0
        penalty += weights.negativeGenre * maxGenreFatigue
        if !feedback.negativeSubtags.isEmpty {
            let maxSubtagFatigue = subtags.map { fatigue(feedback.negativeSubtags[$0]) }.max() ?? 0
            penalty += weights.negativeSubtag * maxSubtagFatigue
        }
        return penalty
    }

    /// 详情秒退冷却：14 天内轻度降权并指数衰减恢复。
    private static func quickBouncePenalty(
        _ item: SearchBookItem,
        feedback: RecommendationFeedback,
        weights: BookRankingWeights,
        now: Date
    ) -> Double {
        guard let bouncedAt = feedback.quickBounces[feedbackKey(for: item)] else { return 0 }
        let days = max(0, now.timeIntervalSince(bouncedAt) / 86_400)
        guard days < 14 else { return 0 }
        return weights.quickBouncePenalty * exp(-days / 14)
    }

    /// 作者 / 书源多样性：按已排序顺序对同作者、同书源的第 N 本乘衰减（下限保护），再重排。
    /// 负分不乘（避免惩罚被衰减放大或缩小），保持原分参与排序。
    private static func applyDiversityDecay(
        _ scored: [RecommendedBook],
        weights: BookRankingWeights
    ) -> [RecommendedBook] {
        var authorCounts: [String: Int] = [:]
        var sourceCounts: [String: Int] = [:]
        let adjusted = scored.map { entry -> RecommendedBook in
            let author = entry.item.author ?? ""
            let authorIndex = author.isEmpty ? 0 : (authorCounts[author] ?? 0)
            if !author.isEmpty { authorCounts[author] = authorIndex + 1 }
            let sourceIndex = sourceCounts[entry.item.sourceID] ?? 0
            sourceCounts[entry.item.sourceID] = sourceIndex + 1
            guard entry.score > 0, authorIndex > 0 || sourceIndex > 0 else { return entry }
            let authorFactor = max(weights.authorDiversityFloor, pow(weights.authorDiversityDecay, Double(authorIndex)))
            let sourceFactor = max(weights.sourceDiversityFloor, pow(weights.sourceDiversityDecay, Double(sourceIndex)))
            return RecommendedBook(
                item: entry.item,
                score: entry.score * authorFactor * sourceFactor,
                reason: entry.reason,
                genre: entry.genre,
                mediaKind: entry.mediaKind,
                scoreBreakdown: entry.scoreBreakdown
            )
        }
        return adjusted.sorted { $0.score > $1.score }
    }

    /// 媒介权重表（ReadingMediaType.rawValue）使用的 key；视频不参与文字 / 漫画 / 听书画像加权。
    private static func mediaKey(for kind: RecommendationMediaKind) -> String? {
        switch kind {
        case .text: return ReadingMediaType.text.rawValue
        case .comic: return ReadingMediaType.comic.rawValue
        case .audio: return ReadingMediaType.audiobook.rawValue
        case .video: return nil
        }
    }

    /// 稳定伪随机：同一本书 + 同一 seed 永远返回同一扰动，不随刷新次序抖动。
    private static func stableJitter(_ id: String, seed: Int) -> Double {
        var hash = UInt64(bitPattern: Int64(seed)) &* 1_461_499_370_155_953_265
        for scalar in id.unicodeScalars {
            hash ^= UInt64(scalar.value)
            hash = hash &* 1_461_499_370_155_953_265
        }
        return Double(hash % 10_000) / 10_000.0
    }
}
