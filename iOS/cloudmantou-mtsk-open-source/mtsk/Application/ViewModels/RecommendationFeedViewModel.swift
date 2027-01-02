import Foundation
import Combine

extension SearchBookItem {
    /// 缺失元数据合并回条目：只补缺失字段，不覆盖已有值。
    fileprivate func mergingMissingFields(
        cover: String?,
        desc: String?,
        category: String?,
        status: String?,
        lastChapterTitle: String?
    ) -> SearchBookItem {
        SearchBookItem(
            sourceID: sourceID,
            sourceName: sourceName,
            sourceType: sourceType,
            weight: weight,
            bookName: bookName,
            author: author,
            detailUrl: detailUrl,
            detailRequestUrl: detailRequestUrl,
            url: url,
            cover: trimmedNonEmptyString(self.cover) ?? trimmedNonEmptyString(cover) ?? self.cover,
            desc: trimmedNonEmptyString(self.desc) ?? trimmedNonEmptyString(desc) ?? self.desc,
            category: trimmedNonEmptyString(self.category) ?? trimmedNonEmptyString(category) ?? self.category,
            status: trimmedNonEmptyString(self.status) ?? trimmedNonEmptyString(status) ?? self.status,
            lastChapterTitle: trimmedNonEmptyString(self.lastChapterTitle) ?? trimmedNonEmptyString(lastChapterTitle) ?? self.lastChapterTitle,
            wordCount: wordCount,
            origins: origins,
            infoHtml: infoHtml
        )
    }

    /// 替换封面（用于把缩略图地址升级为超清大图）。
    func withCover(_ newCover: String?) -> SearchBookItem {
        SearchBookItem(
            sourceID: sourceID,
            sourceName: sourceName,
            sourceType: sourceType,
            weight: weight,
            bookName: bookName,
            author: author,
            detailUrl: detailUrl,
            detailRequestUrl: detailRequestUrl,
            url: url,
            cover: newCover ?? cover,
            desc: desc,
            category: category,
            status: status,
            lastChapterTitle: lastChapterTitle,
            wordCount: wordCount,
            origins: origins,
            infoHtml: infoHtml
        )
    }

    func mergingMissingMetadata(from other: SearchBookItem) -> SearchBookItem {
        mergingMissingFields(
            cover: other.cover,
            desc: other.desc,
            category: other.category,
            status: other.status,
            lastChapterTitle: other.lastChapterTitle
        )
    }
}

/// 全源搜索推荐页的数据编排：画像 → 关键词规划 → 全源聚合搜索（流式）→ 端侧排序。
/// 所有计算都在本机完成；画像与不感兴趣记录只写 UserDefaults，不上传。
@MainActor
final class RecommendationFeedViewModel: ObservableObject {
    @Published private(set) var feed: [RecommendedBook] = []
    @Published private(set) var isWorking = false
    @Published private(set) var statusText = ""
    @Published private(set) var lastError: String?
    @Published private(set) var profile: UserTasteProfile?
    @Published var enabled: Bool = BookRecommendationPreference.isEnabled
    @Published var hasSeenConsent: Bool = BookRecommendationPreference.hasSeenConsent
    @Published private(set) var dismissedIDs: Set<String> = BookRecommendationPreference.dismissedBookIDs
    @Published private(set) var feedbackSnapshot: RecommendationFeedback = RecommendationFeedbackStore.load()
    @Published private(set) var bookshelfIndex = RecommendationBookshelfIndex()

    private var confirmedBookshelfIndex = RecommendationBookshelfIndex()
    private var pendingBookshelfAdds: [UUID: SearchBookItem] = [:]
    private var suppressesFilterPublish = false

    @Published var mediaFilter: RecommendationMediaFilter = .all {
        didSet {
            guard oldValue != mediaFilter else { return }
            if mediaFilter != .all && mediaFilter != .text && channelFilter != .all && channelFilter != .ranking {
                suppressesFilterPublish = true
                channelFilter = .all
                suppressesFilterPublish = false
            }
            guard !suppressesFilterPublish else { return }
            // 筛选变化重置分页回首屏，新结果从第一页看起；若主管线在跑则记录最后有效待检意图，
            // 否则在本地排完后按需定向补召回一次。
            paging.reset()
            let targetMedia = mediaFilter
            let targetChannel = channelFilter
            if isWorking, activeTargetedRefillScopeKey == nil {
                pendingPostPipelineDeficitCheck = (targetMedia != .all || targetChannel != .all)
                    ? .filter(media: targetMedia, channel: targetChannel)
                    : nil
                publishFeed()
            } else {
                let actionGeneration = filterActionGeneration
                publishFeed { [weak self] in
                    guard let self, self.filterActionGeneration == actionGeneration else { return }
                    self.triggerFilterDeficitRefillIfNeeded(media: targetMedia, channel: targetChannel)
                }
            }
        }
    }

    @Published var channelFilter: RecommendationChannelFilter = .all {
        didSet {
            guard oldValue != channelFilter, !suppressesFilterPublish else { return }
            paging.reset()
            let targetMedia = mediaFilter
            let targetChannel = channelFilter
            if isWorking, activeTargetedRefillScopeKey == nil {
                pendingPostPipelineDeficitCheck = (targetMedia != .all || targetChannel != .all)
                    ? .filter(media: targetMedia, channel: targetChannel)
                    : nil
                publishFeed()
            } else {
                let actionGeneration = filterActionGeneration
                publishFeed { [weak self] in
                    guard let self, self.filterActionGeneration == actionGeneration else { return }
                    self.triggerFilterDeficitRefillIfNeeded(media: targetMedia, channel: targetChannel)
                }
            }
        }
    }

    @Published var explorationPreset: RecommendationExplorationPreset = BookRecommendationPreference.explorationPreset {
        didSet {
            guard oldValue != explorationPreset else { return }
            BookRecommendationPreference.explorationPreset = explorationPreset
            guard !suppressesFilterPublish else { return }
            paging.reset()
            let preset = explorationPreset
            if isWorking, activeTargetedRefillScopeKey == nil {
                if mediaFilter == .all || mediaFilter == .text, channelFilter == .all {
                    pendingPostPipelineDeficitCheck = .preset(preset)
                }
                publishFeed()
            } else {
                let actionGeneration = filterActionGeneration
                publishFeed { [weak self] in
                    guard let self, self.filterActionGeneration == actionGeneration else { return }
                    self.triggerPresetDeficitRefillIfNeeded(preset: preset)
                }
            }
        }
    }

    /// 列表分页：首屏一页、滚到底放行下一页（hero 8 本不参与）。
    /// 换一批/刷新/筛选变化重置；「不感兴趣」不重置，可见条数不变自动补位。
    @Published private(set) var paging = RecommendationFeedPaging()

    var visibleFeed: [RecommendedBook] {
        Array(feed.prefix(paging.visibleCount(totalCount: feed.count)))
    }

    var hasMoreFeed: Bool {
        paging.hasMore(totalCount: feed.count)
    }

    func loadMoreFeed() {
        paging.loadMore(totalCount: feed.count)
    }

    private let searchBooksUseCase: SearchBooksUseCase
    private let fetchSearchHistoryUseCase: FetchSearchHistoryUseCase
    private let readingStatsRepository: any ReadingStatsRepositoryProtocol
    private let logger: AppLogger
    private let sourceRepository: SourceRepositoryProtocol
    private let historyViewModel: ReadingHistoryViewModel
    private let bookmarkRepository: (any BookmarkRepositoryProtocol)?
    private let annotationRepository: (any BookAnnotationRepositoryProtocol)?
    private let categoryRepository: (any BookCategoryRepositoryProtocol)?
    /// explore 榜单召回复用发现页链路（入口解析 + bookWorld 请求），
    /// 未注入时整路跳过，关键词召回语义不变；普通发现页行为不受影响。
    private let fetchSourceBookWorldUseCase: FetchSourceBookWorldUseCase?
    private let discoverEntryResolver: DiscoverEntryResolver?
    private let promoteBookToBookshelfUseCase: PromoteBookToBookshelfUseCase?
    /// 视口按需静默补全缺简介条目（只走 `persistsRuntimeState: false` 预览通道，不碰阅读进度与运行时缓存）。
    private let fetchBookDetailUseCase: FetchBookDetailUseCase?

    /// 每路召回采样的书源数上限：书源不多时全跑（见 sampleWindow 阈值），
    /// 书源很多时只跑排序靠前的一窗并随「换一批」轮换，避免全源 × 多路
    /// 的请求量随书源数线性膨胀。60 源 × 每源头部 12 本足够排序与配额（单路另有 200 封顶）。
    static let sourcesPerRoute = 60
    static let itemsPerSource = 12
    /// 发现分类 / 榜单定向召回源数上限（每源最多 2 个高匹配入口，顺序请求不并发冲击单源）。
    private static let discoverRecallSourceLimit = 8

    private var candidates: [String: SearchBookItem] = [:]
    /// 已合并条目的签名（来源数 + 元数据完整度）：进度回调给的是累积结果，
    /// 未变化的条目跳过重合并，避免每 0.35 秒把整个候选池重走一遍。
    private var mergedSignatures: [String: Int] = [:]
    /// 本会话已回填本地分类的键，避免逐条重复写库。
    private var backfilledCategoryKeys: Set<String> = []
    private var lastPublishAt: TimeInterval = 0
    private var pendingPublishTask: Task<Void, Never>?
    private var cachedFeedback: RecommendationFeedback?
    private var cachedFeedbackAt: TimeInterval = 0
    /// 候选的召回通道（个性化优先于热门/探索），供配额混排与探索理由标注。
    private var candidateLanes: [String: RecommendationLane] = [:]
    private var runtimeKinds: [String: String] = [:]
    private var batchSeed = 0
    private var keywordRotation = 0
    private var loadedOnce = false
    /// 当前 feed 是否为上次快照占位（后台刷新替换前需按现存书源过滤）。
    private var showingSnapshot = false
    private var runID = 0
    private var activeTask: Task<Void, Never>?
    private var primaryLane: RecommendationLane = .popular
    /// 榜单召回命中的书（feedbackKey）：计入热门通道，理由标注榜单来源。
    private var rankingKeys: Set<String> = []
    /// 榜单召回原始名次（feedbackKey → 1-based rank，取最优名次）。
    private var rankingRanks: [String: Int] = [:]
    /// 纯会话内存态：从推荐页进入详情的计时上下文（严禁触碰 reading_progress / LastActualReadingStore）。
    private struct PendingDetailSession {
        let entry: RecommendedBook
        let openedAt: Date
        let baselineSignals: SourceExecutionSignalsStore.Signals
        var hadPositiveAction: Bool = false
    }
    private var pendingDetailSession: PendingDetailSession?
    /// 后台排序发布闸门与在途任务：新发布取消旧计算，过期结果不回主线程上屏。
    private var publishGate = RecommendationPublishGate()
    private var publishTask: Task<Void, Never>?
    /// 空闲预取的延迟任务与上次尝试时间（失败不连环重试，见预取策略）。
    private var prefetchTask: Task<Void, Never>?
    private var lastPrefetchAttemptAt: Date?
    /// 上次管线完整完成时间：进页时距今超过新鲜期才自动刷新。
    /// 被取消/早退的管线不写此时间，返回页面时按新鲜期重新判定。
    private var lastPipelineCompletedAt: Date?
    /// 当前 feed/快照对应的启用源集指纹与源数：新鲜期与源集绑定，
    /// 进页轻量校验发现源集变化/候选失效/空 feed 时取消新鲜补刷。
    private var feedSourceSetFingerprint: String?
    private var lastKnownValidSourceCount: Int?
    private var freshnessValidationTask: Task<Void, Never>?
    /// 当前管线来源：离页/进后台只取消页面发起的管线，空闲预取受其门控不取消。
    private enum PipelineOrigin { case page, prefetch }
    private var pipelineOrigin: PipelineOrigin = .page
    /// 本会话上一批已展示书键（纯内存，点击「换一批」/下拉刷新记录，让新一批真正换出新面孔）。
    private var sessionSeenKeys: Set<String> = []
    /// 本会话已执行过缺池补召回的筛选/档位键，避免无对应书源时反复触发请求。
    private var refilledScopesThisSession: Set<String> = []
    /// 当前正在运行的定向补召回范围键（非 nil 表示 `activeTask` 是定向补召回而非主管线，切新筛选时可直接替换）。
    private var activeTargetedRefillScopeKey: String?
    /// 主管线运行期间用户切换筛选或探索档位时暂存的最后有效待检意图：
    /// 不抢占主管线，待同一代次主管线正常收尾（非取消、非离页、非新重载）后以最终 `feed` 复判一次。
    private enum PendingPostPipelineDeficitCheck: Equatable {
        case filter(media: RecommendationMediaFilter, channel: RecommendationChannelFilter)
        case preset(RecommendationExplorationPreset)
    }
    private var pendingPostPipelineDeficitCheck: PendingPostPipelineDeficitCheck?
    /// 筛选/档位异步发布回调代次：离页、重载、清档或启动新补召回后自增，阻止旧代次迟到回调误触发补召回。
    private var filterActionGeneration: Int = 0
    /// 快照期后台自动补刷抑制流式中间发布：等全路收齐一次性原子更新，不打断当前阅读视口。
    private var suppressesStreamingPublish = false

    /// 由装配层显式注入所需依赖，避免 ViewModel 直接依赖整个 DependencyContainer（M02 模块边界）。
    init(
        searchBooksUseCase: SearchBooksUseCase,
        fetchSearchHistoryUseCase: FetchSearchHistoryUseCase,
        readingStatsRepository: any ReadingStatsRepositoryProtocol,
        logger: AppLogger,
        sourceRepository: SourceRepositoryProtocol,
        progressRepository: ReadingHistoryRepositoryProtocol,
        localBookLibrary: LocalBookLibrary,
        bookmarkRepository: (any BookmarkRepositoryProtocol)? = nil,
        annotationRepository: (any BookAnnotationRepositoryProtocol)? = nil,
        categoryRepository: (any BookCategoryRepositoryProtocol)? = nil,
        fetchSourceBookWorldUseCase: FetchSourceBookWorldUseCase? = nil,
        discoverEntryResolver: DiscoverEntryResolver? = nil,
        promoteBookToBookshelfUseCase: PromoteBookToBookshelfUseCase? = nil,
        fetchBookDetailUseCase: FetchBookDetailUseCase? = nil
    ) {
        self.searchBooksUseCase = searchBooksUseCase
        self.fetchSearchHistoryUseCase = fetchSearchHistoryUseCase
        self.readingStatsRepository = readingStatsRepository
        self.logger = logger
        self.sourceRepository = sourceRepository
        self.bookmarkRepository = bookmarkRepository
        self.annotationRepository = annotationRepository
        self.categoryRepository = categoryRepository
        self.fetchSourceBookWorldUseCase = fetchSourceBookWorldUseCase
        self.discoverEntryResolver = discoverEntryResolver
        self.promoteBookToBookshelfUseCase = promoteBookToBookshelfUseCase
        self.fetchBookDetailUseCase = fetchBookDetailUseCase
        self.historyViewModel = ReadingHistoryViewModel(
            progressRepository: progressRepository,
            sourceRepository: sourceRepository,
            localBookLibrary: localBookLibrary
        )
    }

    // MARK: - 生命周期与用户操作

    func onAppear() {
        if loadedOnce {
            // 已加载过：管线在跑不重复起；距上次完整完成未满新鲜期直接看
            // 现有 feed（快照/上次结果），不重跑；过期或上次被离页取消
            // 未完整完成才补刷（搜索缓存+召回预算使补刷成本有界）。
            guard !isWorking else { return }
            if let completedAt = lastPipelineCompletedAt {
                // 未来完成时间（时钟回拨）不算新鲜，与快照 isFresh 同一钳制。
                let age = Date().timeIntervalSince(completedAt)
                if age >= -RecommendationFeedSnapshot.clockSkewTolerance,
                   age < RecommendationFeedSnapshot.freshInterval {
                    // 时间新鲜仍须轻量校验内容有效性（feed 非空、候选来源
                    // 仍启用、源集未变）：停用旧源/新增新源/修剪后为空时
                    // 取消新鲜状态补刷，不让失效快照或空页占满新鲜期。
                    // 校验只读本地书源表，不发搜索请求，正常路径仍 0 请求。
                    scheduleFreshnessValidation()
                    return
                }
            }
            // 内存 feed 仍在且快照新鲜（预取刚落盘等）同样先校验再决定；
            // 快照筛选与当前不一致时是子集，不算新鲜、照常补刷。
            if !feed.isEmpty,
               let snapshot = RecommendationFeedSnapshotStore.load(),
               snapshot.isFresh(mediaFilter: mediaFilter) {
                scheduleFreshnessValidation(snapshotSavedAt: snapshot.savedAt)
                return
            }
            reload(advanceKeyword: false)
            return
        }
        loadedOnce = true
        // 快照新鲜（<30 分钟且筛选一致）：只展示不跑管线，但仍做轻量
        // 一致性修剪（已删/停用源、已读/不感兴趣），不让新鲜路径把
        // 失效条目原样展示满新鲜期。手动刷新/换一批仍可重跑。
        if restoreFeedSnapshot(), !feed.isEmpty,
           let snapshot = RecommendationFeedSnapshotStore.load(),
           snapshot.isFresh(mediaFilter: mediaFilter) {
            // 先修剪校验、后确认新鲜：全量修剪后为空或源集已变时不写
            // 完成时间并补刷，避免空页被新鲜期短路长期展示。
            feedSourceSetFingerprint = snapshot.sourceSetFingerprint
            logger.log("[recommend] snapshot fresh, validate before skip feed=\(feed.count)", category: "diagnostic")
            scheduleFreshnessValidation(snapshotSavedAt: snapshot.savedAt)
            return
        }
        reload(advanceKeyword: false)
    }

    /// 离页/进后台：取消页面发起的管线，不在后台继续烧流量与 CPU；
    /// 空闲预取管线受其门控（Wi-Fi/间隔）不在此取消。已展示 feed 保留，
    /// 返回时 onAppear 按新鲜期决定是否补刷。
    func pageDidDisappear() {
        // 离页前立刻刷出缓冲中的曝光批次与已补全快照，并取消在途的视口预览补全请求与待决补召回意图。
        flushPendingExposures()
        cancelMetadataEnrichments(flushSnapshot: true)
        pendingPostPipelineDeficitCheck = nil
        filterActionGeneration &+= 1
        // 新鲜校验未完成就离页：取消校验，返回时重新校验，不在后台补刷。
        freshnessValidationTask?.cancel()
        freshnessValidationTask = nil
        guard pipelineOrigin == .page, activeTask != nil else { return }
        logger.log("[recommend] page disappear, cancel pipeline", category: "diagnostic")
        activeTask?.cancel()
        pendingPublishTask?.cancel()
        pendingPublishTask = nil
    }

    /// App 启动后空闲预取：延迟避开冷启动竞争，到点按保守条件判定
    /// （授权/互斥/30 分钟间隔/Wi-Fi 非计费，见 RecommendationPrefetchPolicy），
    /// 满足才预跑同一条管线，结果落 feed 快照，进页先显。
    /// 与手动/进页刷新共用 reload 的取消与 runID 代次，天然互斥不重复管线；
    /// 个性化关闭不预取（冷启动榜单只在用户主动进页时生成）。
    func scheduleIdlePrefetch() {
        guard prefetchTask == nil else { return }
        prefetchTask = Task { [weak self] in
            try? await Task.sleep(
                nanoseconds: UInt64(RecommendationPrefetchPolicy.startupDelay * 1_000_000_000)
            )
            guard let self, !Task.isCancelled else { return }
            self.prefetchTask = nil
            self.runIdlePrefetchIfNeeded()
        }
    }

    private func runIdlePrefetchIfNeeded() {
        let pathInfo = NetworkPathGenerationMonitor.shared.currentPathInfo
        let network = RecommendationPrefetchPolicy.network(
            isSatisfied: pathInfo?.signature.isSatisfied,
            interfaceMask: pathInfo?.signature.interfaceMask,
            isExpensive: pathInfo?.isExpensive ?? false
        )
        let decision = RecommendationPrefetchPolicy.decide(
            personalizationEnabled: enabled,
            pipelineRunning: isWorking || activeTask != nil,
            alreadyLoaded: loadedOnce,
            snapshotSavedAt: RecommendationFeedSnapshotStore.load()?.savedAt,
            lastAttemptAt: lastPrefetchAttemptAt,
            network: network
        )
        logger.log("[recommend] prefetch decision=\(decision) network=\(network)", category: "diagnostic")
        guard decision == .prefetch else { return }
        lastPrefetchAttemptAt = Date()
        // 与进页同一路径：先显快照播种候选池，再跑管线；loadedOnce 置位后
        // 用户中途进页不会再起第二条管线，直接看预取的流式结果。
        loadedOnce = true
        _ = restoreFeedSnapshot()
        reload(advanceKeyword: false, origin: .prefetch)
    }

    /// 先显后刷：秒显上次 feed 快照（过期也只作占位，刷新照常），
    /// 候选池同步播种，快照期点「不感兴趣」走同一 publishFeed 重排。
    /// 个性化已关闭时不展示带口味理由的旧快照并删除。
    @discardableResult
    private func restoreFeedSnapshot() -> Bool {
        guard feed.isEmpty, let snapshot = RecommendationFeedSnapshotStore.load() else { return false }
        if snapshot.personalized && !enabled {
            RecommendationFeedSnapshotStore.clear()
            return false
        }
        let filtered = snapshot.filtered(
            validSourceIDs: nil, dismissedIDs: dismissedIDs, excludedTitles: []
        )
        guard !filtered.entries.isEmpty else { return false }
        for entry in filtered.entries {
            candidates[entry.item.id] = entry.item
            candidateLanes[entry.item.id] = entry.lane
        }
        feed = filtered.entries.map(\.recommendedBook)
        showingSnapshot = true
        logger.log("[recommend] snapshot restored feed=\(feed.count) fresh=\(snapshot.isFresh(mediaFilter: mediaFilter)) stale=\(snapshot.isStale()) personalized=\(snapshot.personalized) filter=\(snapshot.mediaFilterRaw ?? "legacy")", category: "diagnostic")
        return true
    }

    /// 新鲜期轻量校验：只读本地启用书源表 + 阅读历史，不发搜索请求。
    /// 修剪失效条目后按纯函数判定：有效才确认新鲜状态（正常路径仍
    /// 0 请求）；为空/来源失效/源集变化则清新鲜状态并走既有有界管线
    /// 补刷一次（召回预算/缓存不变，不无限重试——补刷结果再进页时
    /// 重新校验，源集未变且 feed 有效即恢复新鲜短路）。
    private func scheduleFreshnessValidation(snapshotSavedAt: Date? = nil) {
        guard freshnessValidationTask == nil, !isWorking else { return }
        freshnessValidationTask = Task { [weak self] in
            await self?.validateFreshness(snapshotSavedAt: snapshotSavedAt)
            self?.freshnessValidationTask = nil
        }
    }

    private func validateFreshness(snapshotSavedAt: Date?) async {
        let validIDs = await pruneFeedToValidSources()
        guard !Task.isCancelled, !isWorking else { return }
        let currentFingerprint = validIDs.map {
            RecommendationSourceSetFingerprint.make(sourceIDs: $0)
        }
        let decision = RecommendationFeedFreshness.decision(
            feedSourceIDs: feed.map(\.item.sourceID),
            validSourceIDs: validIDs,
            savedFingerprint: feedSourceSetFingerprint,
            currentFingerprint: currentFingerprint
        )
        logger.log("[recommend] freshness validate decision=\(decision) feed=\(feed.count) sources=\(validIDs?.count ?? -1)", category: "diagnostic")
        switch decision {
        case .valid:
            feedSourceSetFingerprint = currentFingerprint
            if let snapshotSavedAt {
                lastPipelineCompletedAt = snapshotSavedAt
            }
            showingSnapshot = false
        case .unverifiable:
            // 书源表读取失败：不凭空失效、不确认新完成时间，下次进页再校验。
            if let snapshotSavedAt, lastPipelineCompletedAt == nil {
                lastPipelineCompletedAt = snapshotSavedAt
            }
        case .emptyFeed, .invalidSources, .sourceSetChanged:
            lastPipelineCompletedAt = nil
            if feed.isEmpty {
                // 空 feed 的旧快照已无展示价值，清除避免下次进页再占位。
                RecommendationFeedSnapshotStore.clear()
                showingSnapshot = false
            }
            reload(advanceKeyword: false)
        }
    }

    /// 一致性修剪：书源已删/停用、已读/已在书架、不感兴趣的条目
    /// 不展示、不进候选池。快照占位与新鲜校验共用；管线开始时也调用
    /// （管线随后照常搜索）。返回当前启用源集（读取失败为 nil），
    /// 并更新已知源集指纹供落快照绑定。修剪不延长新鲜期。
    @discardableResult
    private func pruneFeedToValidSources() async -> Set<String>? {
        if historyViewModel.items.isEmpty {
            await historyViewModel.load(limit: 200)
        }
        let validIDs = (try? await sourceRepository.fetchSearchCandidates())
            .map { Set($0.map(\.alias)) }
        if let validIDs {
            lastKnownValidSourceCount = validIDs.count
        }
        // 等待期间任务被取消（离页/手动刷新接管）则放弃修剪，
        // 不误伤接管方即将发布的新结果。
        guard !Task.isCancelled else { return validIDs }
        let excluded = Set(historyViewModel.items.map { BookRankingEngine.normalized($0.title) })
        let kept = feed.filter { entry in
            if let validIDs, !validIDs.contains(entry.item.sourceID) { return false }
            let title = BookRankingEngine.normalized(entry.item.bookName)
            if excluded.contains(title) || dismissedIDs.contains(title) { return false }
            if dismissedIDs.contains(entry.item.id)
                || dismissedIDs.contains(entry.item.searchResultID) { return false }
            return true
        }
        guard kept.count != feed.count else { return validIDs }
        feed = kept
        let keepIDs = Set(kept.map(\.item.id))
        candidates = candidates.filter { keepIDs.contains($0.key) }
        candidateLanes = candidateLanes.filter { keepIDs.contains($0.key) }
        logger.log("[recommend] feed pruned feed=\(feed.count)", category: "diagnostic")
        return validIDs
    }

    /// 保存当前 feed 为下次进页快照；空 feed 默认不清旧快照（搜索失败时保留占位），
    /// 用户主动清空（如不感兴趣到空）时传 clearIfEmpty 同步删除。
    private func saveFeedSnapshot(clearIfEmpty: Bool = false) {
        guard channelFilter == .all else { return }
        guard !feed.isEmpty else {
            if clearIfEmpty { RecommendationFeedSnapshotStore.clear() }
            return
        }
        // 连同当前媒体筛选一起存：feed 是筛选子集，恢复时靠它判定
        // 能否当完整 feed 新鲜展示（见 RecommendationFeedSnapshot.isFresh）。
        RecommendationFeedSnapshotStore.save(RecommendationFeedSnapshot(
            feed: feed, lanes: candidateLanes, personalized: enabled,
            mediaFilter: mediaFilter,
            sourceSetFingerprint: feedSourceSetFingerprint
        ))
    }

    func refresh() {
        reload(advanceKeyword: false, isUserInitiated: true)
    }

    func nextBatch() {
        recordCurrentBatchAsSeen()
        reload(advanceKeyword: true, isUserInitiated: true)
    }

    /// 供推荐页原生下拉刷新调用：推进新一批并等待本次管线收尾（离页取消时自然结束）。
    func refreshAndWait() async {
        recordCurrentBatchAsSeen()
        reload(advanceKeyword: true, isUserInitiated: true)
        await activeTask?.value
    }

    private func recordCurrentBatchAsSeen() {
        if sessionSeenKeys.count > 120 {
            sessionSeenKeys.removeAll()
        }
        for entry in feed.prefix(24) {
            sessionSeenKeys.insert(BookRankingEngine.feedbackKey(for: entry.item))
        }
        refilledScopesThisSession.removeAll()
    }

    func enablePersonalization() {
        BookRecommendationPreference.hasSeenConsent = true
        BookRecommendationPreference.isEnabled = true
        hasSeenConsent = true
        enabled = true
        keywordRotation = 0
        reload(advanceKeyword: false, isUserInitiated: true)
    }

    func declinePersonalization() {
        BookRecommendationPreference.hasSeenConsent = true
        BookRecommendationPreference.isEnabled = false
        hasSeenConsent = true
        enabled = false
        discardPendingExposures()
        reload(advanceKeyword: false, isUserInitiated: true)
    }

    func clearProfile() {
        BookRecommendationPreference.clearProfile()
        // 本地分类缓存一并清空（经仓库层异步执行，不阻塞清除与回退榜单）。
        if let categoryRepository {
            Task { try? await categoryRepository.clearAll() }
        }
        enabled = false
        profile = nil
        dismissedIDs = []
        feedbackSnapshot = .empty
        suppressesFilterPublish = true
        channelFilter = .all
        explorationPreset = .balanced
        suppressesFilterPublish = false
        showingSnapshot = false
        keywordRotation = 0
        cachedFeedback = nil
        discardPendingExposures()
        cancelMetadataEnrichments(flushSnapshot: false)
        attemptedEnrichmentIDs.removeAll()
        sessionSeenKeys.removeAll()
        refilledScopesThisSession.removeAll()
        pendingPostPipelineDeficitCheck = nil
        filterActionGeneration &+= 1
        exposedKeysThisSession = []
        rankingRanks = [:]
        pendingDetailSession = nil
        reload(advanceKeyword: false, isUserInitiated: true)
    }

    private func rebuildBookshelfIndex() {
        bookshelfIndex = pendingBookshelfAdds.isEmpty
            ? confirmedBookshelfIndex
            : confirmedBookshelfIndex.merging(pendingBookshelfAdds.values)
    }

    func updateBookshelfStatus(from books: [BookshelfItemViewData]) {
        var index = RecommendationBookshelfIndex()
        for book in books {
            index.insert(
                bookID: book.bookID,
                title: book.title,
                originalTitle: book.originalTitle,
                author: book.author,
                detailURL: book.detailURL
            )
        }
        confirmedBookshelfIndex = index
        rebuildBookshelfIndex()
    }

    func isInBookshelf(_ item: SearchBookItem) -> Bool {
        bookshelfIndex.contains(item)
    }

    /// 快捷加入书架：复用 `PromoteBookToBookshelfUseCase`（绝不写 `LastActualReadingStore`，不覆盖已有阅读进度）。
    /// 已确认索引与在途写入分离，按操作身份重建，确保并发失败或期间书架刷新都不会误删其他书的身份键。
    @discardableResult
    func addToBookshelf(_ entry: RecommendedBook) async -> Bool {
        let item = entry.item
        guard !isInBookshelf(item), let promoteBookToBookshelfUseCase else { return false }
        let operationID = UUID()
        pendingBookshelfAdds[operationID] = item
        rebuildBookshelfIndex()
        do {
            _ = try await promoteBookToBookshelfUseCase.execute(
                bookID: item.id,
                bookTitle: item.bookName,
                author: item.author ?? "",
                coverURL: item.cover ?? "",
                coverLocalPath: nil,
                listenChapterURL: "",
                listenChapterTitle: "",
                sourceID: item.sourceID
            )
            pendingBookshelfAdds.removeValue(forKey: operationID)
            confirmedBookshelfIndex.insert(item)
            rebuildBookshelfIndex()
            if enabled {
                RecommendationFeedbackStore.recordClick(key: BookRankingEngine.feedbackKey(for: item))
                feedbackSnapshot = RecommendationFeedbackStore.load()
                cachedFeedback = nil
            }
            return true
        } catch {
            pendingBookshelfAdds.removeValue(forKey: operationID)
            rebuildBookshelfIndex()
            logger.log("[recommend] quick add to bookshelf failed: \(error.localizedDescription)", category: "bookshelf", level: .warning)
            return false
        }
    }

    /// 分级负反馈：区分「已读过 / 不看本书」与「少推此类题材流派 / 少推此作者」，避免一刀切误伤。
    func dismiss(_ entry: RecommendedBook, reason: RecommendationDismissReason = .notThisBook) {
        BookRecommendationPreference.dismiss(entry.item.id)
        BookRecommendationPreference.dismiss(entry.item.searchResultID)
        BookRecommendationPreference.dismiss(BookRankingEngine.normalized(entry.item.bookName))
        dismissedIDs = BookRecommendationPreference.dismissedBookIDs
        if enabled {
            switch reason {
            case .alreadyRead, .notThisBook:
                break
            case .lessLikeGenre:
                RecommendationFeedbackStore.recordNegative(
                    author: nil,
                    genre: entry.genre,
                    subtags: entry.scoreBreakdown?.subtags ?? []
                )
            case .lessLikeAuthor:
                RecommendationFeedbackStore.recordNegative(
                    author: entry.item.author,
                    genre: nil,
                    subtags: []
                )
            }
            feedbackSnapshot = RecommendationFeedbackStore.load()
        }
        cachedFeedback = nil
        // 分页不重置：可见条数保持，后续条目补位进当前页。
        publishFeed { [weak self] in
            self?.saveFeedSnapshot(clearIfEmpty: true)
        }
    }

    /// 在「口味偏好」面板手动屏蔽某个作者 / 题材 / 细分流派。
    func muteTaste(author: String? = nil, genre: String? = nil, subtag: String? = nil) {
        guard enabled else { return }
        RecommendationFeedbackStore.recordNegative(
            author: author,
            genre: genre,
            subtags: subtag.map { [$0] } ?? []
        )
        feedbackSnapshot = RecommendationFeedbackStore.load()
        cachedFeedback = nil
        paging.reset()
        publishFeed()
    }

    /// 在「口味偏好」面板恢复已屏蔽的作者 / 题材 / 细分流派。
    func unmuteTaste(author: String? = nil, genre: String? = nil, subtag: String? = nil) {
        RecommendationFeedbackStore.removeNegative(author: author, genre: genre, subtag: subtag)
        feedbackSnapshot = RecommendationFeedbackStore.load()
        cachedFeedback = nil
        paging.reset()
        publishFeed()
    }

    /// 本次会话已计曝光的书，避免流式重排反复计数；换一批 / 刷新后重新计。
    private var exposedKeysThisSession: Set<String> = []
    /// 待合并落盘的曝光键缓冲与防抖任务：滚动期间每 1.5s 批量写一次 UserDefaults，避免逐行同步编解码导致滑动卡顿。
    private var pendingExposureKeys: [String] = []
    private var exposureFlushTask: Task<Void, Never>?

    /// 单条视口停留曝光回流（可见停留 ≥ 0.8s 且前台激活时调用）：
    /// 仅授权个性化时记录，批处理落盘，不触发 `@Published feed` 重算或主线程高频 I/O。
    func recordExposure(_ entry: RecommendedBook) {
        guard enabled else { return }
        let key = BookRankingEngine.feedbackKey(for: entry.item)
        guard exposedKeysThisSession.insert(key).inserted else { return }
        pendingExposureKeys.append(key)
        guard exposureFlushTask == nil else { return }
        exposureFlushTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard !Task.isCancelled else { return }
            self?.flushPendingExposures()
        }
    }

    private func flushPendingExposures() {
        exposureFlushTask?.cancel()
        exposureFlushTask = nil
        guard !pendingExposureKeys.isEmpty else { return }
        let keys = pendingExposureKeys
        pendingExposureKeys = []
        guard enabled else { return }
        RecommendationFeedbackStore.recordExposures(keys: keys)
    }

    private func discardPendingExposures() {
        exposureFlushTask?.cancel()
        exposureFlushTask = nil
        pendingExposureKeys = []
    }

    // MARK: - 视口按需静默补全简介（有界、零阅读副作用、按 token/generation 严格隔离）

    private static let maxConcurrentMetadataEnrichments = 2
    private static let maxQueuedMetadataEnrichments = 12
    private static let maxAttemptedEnrichmentIDs = 300
    private static let metadataEnrichmentTimeout: TimeInterval = 4.0

    private struct InFlightEnrichment {
        let token: UUID
        let generation: Int
        let itemID: String
        let sourceID: String
        let task: Task<Void, Never>
    }

    /// 仅由当前代次非外部取消结束的任务写入（完成/超时/跳过死源或 WebView），消除取消与重试的竞态。
    private var attemptedEnrichmentIDs: Set<String> = []
    private var pendingEnrichmentQueue: [SearchBookItem] = []
    /// 单一真相源：按唯一 `token` 追踪所有真实在途任务（含已取消但尚未退出 `defer` 的老任务），
    /// 真实并发严格 ≤ 2 且同源严格不重入；老任务退出只能清理自身 `token`，绝不误删新任务或新同源占位。
    private var inFlightEnrichments: [UUID: InFlightEnrichment] = [:]
    private var enrichmentGeneration: Int = 0
    private var pendingEnrichmentSnapshotTask: Task<Void, Never>?

    /// 推荐条目停留在视口且列表接口未返回简介时，按需静默补全一次详情元数据：
    /// 并发 ≤ 2、同源不并行、跳过死源/需 WebView/无简介规则的源、单次 ≤ 4s、离页即取消。
    func enrichMetadataIfNeeded(for entry: RecommendedBook) {
        guard fetchBookDetailUseCase != nil else { return }
        let item = entry.item
        guard trimmedNonEmptyString(item.desc) == nil,
              trimmedNonEmptyString(item.detailUrl) != nil else { return }
        if let existing = candidates[item.id], trimmedNonEmptyString(existing.desc) != nil {
            return
        }
        guard !attemptedEnrichmentIDs.contains(item.id),
              !inFlightEnrichments.values.contains(where: { $0.itemID == item.id && $0.generation == enrichmentGeneration }) else {
            return
        }
        pendingEnrichmentQueue.removeAll { $0.id == item.id }
        pendingEnrichmentQueue.append(item)
        if pendingEnrichmentQueue.count > Self.maxQueuedMetadataEnrichments {
            pendingEnrichmentQueue.removeFirst(pendingEnrichmentQueue.count - Self.maxQueuedMetadataEnrichments)
        }
        drainMetadataEnrichmentQueue()
    }

    private func drainMetadataEnrichmentQueue() {
        guard let fetchBookDetailUseCase else { return }
        while inFlightEnrichments.count < Self.maxConcurrentMetadataEnrichments {
            // LIFO：优先补全用户当前停留在屏幕上的最新条目；真实在途（含未退出的取消老任务）的同源与同 ID 均不重入。
            guard let queueIndex = pendingEnrichmentQueue.lastIndex(where: { queued in
                !inFlightEnrichments.values.contains { $0.sourceID == queued.sourceID || $0.itemID == queued.id }
            }) else {
                return
            }
            let item = pendingEnrichmentQueue.remove(at: queueIndex)
            guard !attemptedEnrichmentIDs.contains(item.id) else { continue }
            let token = UUID()
            let generation = enrichmentGeneration
            let task = Task<Void, Never> { [weak self] in
                guard let self else { return }
                await self.runMetadataEnrichment(
                    for: item,
                    token: token,
                    generation: generation,
                    useCase: fetchBookDetailUseCase
                )
            }
            inFlightEnrichments[token] = InFlightEnrichment(
                token: token,
                generation: generation,
                itemID: item.id,
                sourceID: item.sourceID,
                task: task
            )
        }
    }

    private func runMetadataEnrichment(
        for item: SearchBookItem,
        token: UUID,
        generation: Int,
        useCase: FetchBookDetailUseCase
    ) async {
        var shouldMarkAttempted = false
        defer {
            inFlightEnrichments.removeValue(forKey: token)
            if shouldMarkAttempted, generation == enrichmentGeneration {
                if attemptedEnrichmentIDs.count >= Self.maxAttemptedEnrichmentIDs {
                    attemptedEnrichmentIDs = Set(inFlightEnrichments.values.map(\.itemID))
                }
                attemptedEnrichmentIDs.insert(item.id)
            }
            // 无论正常完成还是取消退出，释放真实在途槽位后立即唤醒等待中的新任务。
            drainMetadataEnrichmentQueue()
        }
        guard !Task.isCancelled, generation == enrichmentGeneration else { return }
        if let record = SourceSearchHealthStore.shared.healthByAlias()[item.sourceID],
           SourceHealthScore.isDead(consecutiveFailures: record.consecutiveFailures) {
            shouldMarkAttempted = true
            return
        }
        let stored = try? await sourceRepository.resolveBookSource(alias: item.sourceID)
        guard !Task.isCancelled, generation == enrichmentGeneration else { return }
        guard let stored else {
            shouldMarkAttempted = true
            return
        }
        guard !Self.detailActionRequiresWebView(stored, detailURL: item.detailUrl),
              Self.detailActionMayProvideDesc(stored) else {
            shouldMarkAttempted = true
            return
        }

        let bookContext = SourceProbeBookContext.search(item)
        let timeoutNanos = UInt64(Self.metadataEnrichmentTimeout * 1_000_000_000)
        let fetchTask = Task { @MainActor in
            try? await useCase.execute(
                sourceID: item.sourceID,
                detailURL: item.detailUrl,
                book: bookContext,
                persistsRuntimeState: false
            ).0
        }
        let timeoutTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: timeoutNanos)
            fetchTask.cancel()
        }
        let detail = await withTaskCancellationHandler {
            await fetchTask.value
        } onCancel: {
            fetchTask.cancel()
            timeoutTask.cancel()
        }
        timeoutTask.cancel()
        guard !Task.isCancelled, generation == enrichmentGeneration else { return }
        shouldMarkAttempted = true
        guard let detail else { return }
        applyEnrichedMetadata(for: item.id, detail: detail)
    }

    private func applyEnrichedMetadata(for itemID: String, detail: BookDetailModel) {
        let upscaledCover = RecommendationCoverURL.upscale(detail.cover)
        if let existing = candidates[itemID] {
            let merged = existing.mergingMissingFields(
                cover: upscaledCover,
                desc: detail.desc,
                category: detail.category,
                status: detail.status,
                lastChapterTitle: detail.lastChapterTitle
            )
            if merged != existing {
                candidates[itemID] = merged
                mergedSignatures[itemID] = Self.mergeSignature(merged)
                backfillLocalCategories([merged])
            }
        }
        guard let feedIndex = feed.firstIndex(where: { $0.item.id == itemID }) else { return }
        let current = feed[feedIndex]
        let mergedItem = current.item.mergingMissingFields(
            cover: upscaledCover,
            desc: detail.desc,
            category: detail.category,
            status: detail.status,
            lastChapterTitle: detail.lastChapterTitle
        )
        guard mergedItem != current.item else { return }
        // 原位替换不重排：仅该行因 Equatable 失效局部刷新，列表位置不抖动。
        feed[feedIndex] = RecommendedBook(
            item: mergedItem,
            score: current.score,
            reason: current.reason,
            genre: current.genre,
            mediaKind: current.mediaKind,
            scoreBreakdown: current.scoreBreakdown
        )
        scheduleEnrichedSnapshotSave()
    }

    private func scheduleEnrichedSnapshotSave() {
        guard pendingEnrichmentSnapshotTask == nil else { return }
        pendingEnrichmentSnapshotTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            guard let self, !Task.isCancelled else { return }
            self.pendingEnrichmentSnapshotTask = nil
            self.saveFeedSnapshot()
        }
    }

    private func cancelMetadataEnrichments(flushSnapshot: Bool) {
        enrichmentGeneration += 1
        pendingEnrichmentQueue.removeAll()
        // 只发取消信号，保留 `inFlightEnrichments` 直到各任务 `defer` 真正退出，
        // 让尚未退出的旧网络请求继续真实计入并发 ≤ 2 与同源占位。
        for entry in inFlightEnrichments.values {
            entry.task.cancel()
        }
        let hadPendingSnapshot = pendingEnrichmentSnapshotTask != nil
        pendingEnrichmentSnapshotTask?.cancel()
        pendingEnrichmentSnapshotTask = nil
        if flushSnapshot, hadPendingSnapshot {
            saveFeedSnapshot()
        }
    }

    static func detailActionRequiresWebView(_ stored: StoredSource, detailURL: String) -> Bool {
        if detailURL.lowercased().contains("webview") { return true }
        let detail = stored.normalized.bookDetail
        if SourceSummary.Metadata.bookWorldActionRequiresWebView(detail) { return true }
        if detail.moreKeys["webView"]?.lowercased() == "true"
            || detail.moreKeys["useWebView"]?.lowercased() == "true" {
            return true
        }
        return false
    }

    static func detailActionMayProvideDesc(_ stored: StoredSource) -> Bool {
        let detail = stored.normalized.bookDetail
        if trimmedNonEmptyString(detail.desc) != nil || trimmedNonEmptyString(detail.jsParser) != nil {
            return true
        }
        if let legado = stored.normalized.legadoSource {
            if legado.isJsSource { return true }
            if trimmedNonEmptyString(legado.ruleBookInfo?.intro) != nil { return true }
        }
        return false
    }

    /// 点击回流：点过的书不再受曝光衰减惩罚，并记录纯内存详情会话用于秒退检测（不碰阅读进度）。
    func recordClick(_ entry: RecommendedBook) {
        guard enabled else { return }
        RecommendationFeedbackStore.recordClick(key: BookRankingEngine.feedbackKey(for: entry.item))
        pendingDetailSession = PendingDetailSession(
            entry: entry,
            openedAt: Date(),
            baselineSignals: SourceExecutionSignalsStore.shared.signals(for: entry.item.sourceID)
        )
    }

    /// 详情页发生正向交互（入架、打开阅读器、查看目录、换源、分享）时标记，避免误判秒退。
    func noteDetailPositiveAction() {
        pendingDetailSession?.hadPositiveAction = true
    }

    /// 详情弹层关闭返回推荐页时结算详情秒退（< 5s 且无任何正向交互、且非落点源详情报错才记轻度冷却）。
    func noteDetailReturned(now: Date = Date()) {
        guard let session = pendingDetailSession else { return }
        pendingDetailSession = nil
        guard enabled, !session.hadPositiveAction else { return }
        let currentSignals = SourceExecutionSignalsStore.shared.signals(for: session.entry.item.sourceID)
        // S3-3：若打开详情直接报错失败，仅记落点 sourceID 的详情失败账，不误杀该书本身。
        if currentSignals.detailFailure > session.baselineSignals.detailFailure {
            return
        }
        // 已拉取目录、正文或执行换源均属正向阅读探索，不判秒退。
        let hadCatalogOrContentOrSwitch =
            (currentSignals.catalogSuccess + currentSignals.catalogFailure)
                > (session.baselineSignals.catalogSuccess + session.baselineSignals.catalogFailure)
            || (currentSignals.contentSuccess + currentSignals.contentFailure)
                > (session.baselineSignals.contentSuccess + session.baselineSignals.contentFailure)
            || (currentSignals.switchWins + currentSignals.switchLosses)
                > (session.baselineSignals.switchWins + session.baselineSignals.switchLosses)
        guard !hadCatalogOrContentOrSwitch else { return }
        let dwell = now.timeIntervalSince(session.openedAt)
        guard dwell >= 0, dwell < 5.0 else { return }
        let key = BookRankingEngine.feedbackKey(for: session.entry.item)
        RecommendationFeedbackStore.recordQuickBounce(
            key: key,
            subtags: session.entry.scoreBreakdown?.subtags ?? [],
            now: now
        )
        cachedFeedback = nil
    }

    /// 推荐页视口日志：用于定位宽度溢出类布局问题。
    func logViewport(width: CGFloat, height: CGFloat, topInset: CGFloat) {
        logger.log("[recommend] viewport width=\(Int(width)) height=\(Int(height)) topInset=\(Int(topInset)) enabled=\(enabled) filter=\(mediaFilter.rawValue) feed=\(feed.count)", category: "page")
    }

    // MARK: - 搜索进度回调（由观察者转发）

    func handleSearchProgress(items: [SearchBookItem], runID: Int) {
        guard runID == self.runID else { return }
        merge(items, lane: primaryLane)
        guard !suppressesStreamingPublish else { return }
        publishFeedThrottled()
    }

    // MARK: - 缺池按需定向补召回（统一处理探索/贴合切档位与媒体/频道切筛选缺候选）

    private static let minFilteredFeedCountBeforeRefill = 12

    private func triggerPresetDeficitRefillIfNeeded(preset: RecommendationExplorationPreset) {
        guard explorationPreset == preset,
              mediaFilter == .all || mediaFilter == .text,
              channelFilter == .all else { return }
        if isWorking {
            if activeTargetedRefillScopeKey == nil {
                pendingPostPipelineDeficitCheck = .preset(preset)
            }
            return
        }
        let targetBase = max(feed.count, 20)
        let cappedBase = Double(min(60, targetBase))
        let neededExplore = Int((cappedBase * preset.quota.explore).rounded(.up))
        let actualExplore = feed.filter { $0.reason.hasPrefix("换个口味") }.count
        let exploreDeficit = actualExplore < neededExplore
        var personalizedDeficit = false
        if enabled, profile != nil {
            let neededPersonalized = Int((cappedBase * preset.quota.personalized).rounded(.up))
            let availablePersonalized = candidates.keys.reduce(into: 0) { count, id in
                if candidateLanes[id] == .personalized { count += 1 }
            }
            personalizedDeficit = availablePersonalized < neededPersonalized
        }
        guard exploreDeficit || personalizedDeficit else {
            // 本地候选池已满足新档位配比：同步落盘快照，避免 30 分钟内冷启恢复旧档位。
            saveFeedSnapshot()
            return
        }
        guard refilledScopesThisSession.insert("preset:\(preset.rawValue)").inserted else { return }
        logger.log("[recommend] preset deficit refill preset=\(preset.rawValue) explore=\(actualExplore)/\(neededExplore) personalizedDeficit=\(personalizedDeficit) feed=\(feed.count)", category: "diagnostic")
        reload(advanceKeyword: false, isUserInitiated: true)
    }

    private func triggerFilterDeficitRefillIfNeeded(
        media: RecommendationMediaFilter,
        channel: RecommendationChannelFilter
    ) {
        guard mediaFilter == media, channelFilter == channel else { return }
        guard media != .all || channel != .all else { return }
        // 主管线运行中不抢占，暂存最后有效意图待主管线正常收尾复判；
        // 若是旧筛选的定向补召回在跑，允许切新筛选直接替换之。
        if isWorking, activeTargetedRefillScopeKey == nil {
            pendingPostPipelineDeficitCheck = .filter(media: media, channel: channel)
            return
        }
        guard feed.count < Self.minFilteredFeedCountBeforeRefill else { return }
        let scopeKey = "filter:\(media.rawValue):\(channel.rawValue)"
        guard activeTargetedRefillScopeKey != scopeKey,
              !refilledScopesThisSession.contains(scopeKey) else { return }
        startTargetedRefill(scopeKey: scopeKey, mediaFilter: media, channelFilter: channel)
    }

    private func performPendingPostPipelineDeficitCheck(_ check: PendingPostPipelineDeficitCheck) {
        switch check {
        case .filter(let media, let channel):
            triggerFilterDeficitRefillIfNeeded(media: media, channel: channel)
        case .preset(let preset):
            triggerPresetDeficitRefillIfNeeded(preset: preset)
        }
    }

    private func startTargetedRefill(
        scopeKey: String,
        mediaFilter targetMedia: RecommendationMediaFilter,
        channelFilter targetChannel: RecommendationChannelFilter
    ) {
        pipelineOrigin = .page
        activeTargetedRefillScopeKey = scopeKey
        pendingPostPipelineDeficitCheck = nil
        filterActionGeneration &+= 1
        cancelMetadataEnrichments(flushSnapshot: false)
        pendingPublishTask?.cancel()
        pendingPublishTask = nil
        freshnessValidationTask?.cancel()
        freshnessValidationTask = nil
        activeTask?.cancel()
        runID += 1
        let id = runID
        activeTask = Task { [weak self] in
            await self?.runTargetedRefill(
                id: id,
                scopeKey: scopeKey,
                mediaFilter: targetMedia,
                channelFilter: targetChannel
            )
        }
    }

    private func runTargetedRefill(
        id: Int,
        scopeKey: String,
        mediaFilter targetMedia: RecommendationMediaFilter,
        channelFilter targetChannel: RecommendationChannelFilter
    ) async {
        isWorking = true
        lastError = nil
        suppressesStreamingPublish = false
        defer {
            if id == runID {
                isWorking = false
                statusText = ""
                activeTargetedRefillScopeKey = nil
                activeTask = nil
            }
        }
        let historyKeywords = fetchSearchHistoryUseCase.execute().map(\.keyword)
        // 「书源热榜」只看带榜单名次的书源榜入口，跳过普通关键词搜索避免 100% 被过滤空转。
        let routes: [RecommendationRecallRoute] = targetChannel == .ranking
            ? []
            : Array(
                RecommendationKeywordPlanner.planRoutes(
                    profile: enabled ? profile : nil,
                    historyKeywords: historyKeywords,
                    historyCount: enabled ? historyViewModel.items.count : 0,
                    rotation: keywordRotation,
                    explorationPreset: explorationPreset,
                    mediaFilter: targetMedia,
                    channelFilter: targetChannel
                ).prefix(2)
            )
        let scope = Self.searchScope(for: targetMedia)
        let exploreKeywords = routes.filter { $0.lane == .explore }.map(\.keyword)
        async let discoverItems = fetchRankingCandidates(
            rotation: batchSeed,
            exploreGenres: exploreKeywords,
            preferExplore: explorationPreset == .adventurous,
            rankingOnly: targetChannel == .ranking,
            mediaFilter: targetMedia,
            channelFilter: targetChannel
        )
        if !routes.isEmpty {
            let searchUseCase = searchBooksUseCase
            let seed = batchSeed
            await withTaskGroup(of: (route: RecommendationRecallRoute, response: SearchBooksResponse?).self) { group in
                for (routeIndex, route) in routes.enumerated() {
                    group.addTask {
                        let response = try? await searchUseCase.execute(
                            keyword: route.keyword,
                            scope: scope,
                            resultFilter: .noFilter,
                            page: 1,
                            observer: NoOpSearchProgressObserver(),
                            maxTargetSources: Self.sourcesPerRoute,
                            sourceWindowOffset: seed * Self.sourcesPerRoute + routeIndex * 17,
                            maxItemsPerSource: Self.itemsPerSource,
                            recallBudget: .standard
                        )
                        return (route, response)
                    }
                }
                for await result in group {
                    guard id == runID, !Task.isCancelled else {
                        group.cancelAll()
                        break
                    }
                    if let response = result.response {
                        merge(response.items, lane: result.route.lane)
                    }
                }
            }
        }
        guard id == runID, !Task.isCancelled else { return }
        let discoverBatches = await discoverItems
        guard id == runID, !Task.isCancelled else { return }
        mergeDiscoverRecall(discoverBatches)
        refilledScopesThisSession.insert(scopeKey)
        await publishFeedAndWait()
        logger.log("[recommend] targeted refill media=\(targetMedia.rawValue) channel=\(targetChannel.rawValue) feed=\(feed.count)", category: "diagnostic")
    }

    private static func searchScope(for mediaFilter: RecommendationMediaFilter) -> SearchScope {
        let type = sourceTypeFilter(for: mediaFilter)
        return type == .all ? .all : .type(type)
    }

    private static func sourceTypeFilter(for mediaFilter: RecommendationMediaFilter) -> SearchSourceTypeFilter {
        switch mediaFilter {
        case .all: return .all
        case .text: return .text
        case .comic: return .comic
        case .audio: return .audio
        }
    }

    private static func contentChannel(for filter: RecommendationChannelFilter) -> ContentChannel? {
        switch filter {
        case .male: return .male
        case .female: return .female
        case .acg: return .acg
        case .publishing: return .publishing
        case .all, .ranking: return nil
        }
    }

    private func mergeDiscoverRecall(_ batches: [(item: SearchBookItem, rank: Int?, lane: RecommendationLane)]) {
        guard !batches.isEmpty else { return }
        var itemsByLane: [RecommendationLane: [SearchBookItem]] = [:]
        for hit in batches {
            if let rank = hit.rank {
                let key = BookRankingEngine.feedbackKey(for: hit.item)
                rankingKeys.insert(key)
                if let existing = rankingRanks[key] {
                    rankingRanks[key] = min(existing, rank)
                } else {
                    rankingRanks[key] = rank
                }
            }
            itemsByLane[hit.lane, default: []].append(hit.item)
        }
        for lane in [RecommendationLane.personalized, .popular, .explore] {
            if let laneItems = itemsByLane[lane], !laneItems.isEmpty {
                merge(laneItems, lane: lane)
            }
        }
    }

    // MARK: - 主流程

    private func reload(advanceKeyword: Bool, origin: PipelineOrigin = .page, isUserInitiated: Bool = false) {
        pipelineOrigin = origin
        activeTargetedRefillScopeKey = nil
        pendingPostPipelineDeficitCheck = nil
        filterActionGeneration &+= 1
        // 换一批/刷新/授权变化都回到首屏分页；流式发布本身不重置已放行页数。
        paging.reset()
        flushPendingExposures()
        cancelMetadataEnrichments(flushSnapshot: false)
        exposedKeysThisSession = []
        pendingPublishTask?.cancel()
        pendingPublishTask = nil
        // 管线自己会修剪快照，新鲜路径的轻量修剪任务不再需要。
        freshnessValidationTask?.cancel()
        freshnessValidationTask = nil
        activeTask?.cancel()
        if advanceKeyword {
            keywordRotation += 1
            batchSeed += 1
        }
        runID += 1
        let id = runID
        activeTask = Task { [weak self] in
            await self?.runPipeline(id: id, isUserInitiated: isUserInitiated)
        }
    }

    private func runPipeline(id: Int, isUserInitiated: Bool) async {
        // 已有完整快照在屏且为后台自动补刷时，抑制中间流式洗牌，待全路收齐一次性原子发布。
        let deferStreamingPublish = !isUserInitiated && showingSnapshot && !feed.isEmpty
        suppressesStreamingPublish = deferStreamingPublish
        isWorking = true
        lastError = nil
        defer {
            if id == runID {
                isWorking = false
                statusText = ""
                suppressesStreamingPublish = false
                pendingPostPipelineDeficitCheck = nil
                activeTask = nil
            }
        }

        if historyViewModel.items.isEmpty {
            await historyViewModel.load(limit: 200)
        }
        guard id == runID, !Task.isCancelled else { return }
        await pruneFeedToValidSources()
        guard id == runID, !Task.isCancelled else { return }

        // 1. 端侧画像（只在用户开启个性化后构建）。
        // 输入指纹未变时复用已存画像，不重算统计聚合与题材匹配。
        if enabled {
            let engagement = await engagementSignals()
            let localCategories = await loadLocalCategories()
            let fingerprint = RecommendationProfileFingerprint.make(
                history: historyViewModel.items.map {
                    .init(
                        title: $0.title, author: $0.author, lastReadAt: $0.lastReadAt,
                        isInBookshelf: $0.isInBookshelf, progressSummary: $0.progressSummary
                    )
                },
                engagement: engagement,
                localCategories: localCategories
            )
            if let stored = BookTasteProfileStore.load(),
               stored.fingerprint == fingerprint,
               stored.genreWeights.isEmpty || stored.standardGenreWeights != nil {
                profile = stored
            } else {
                let built = await BookTasteProfileBuilder.build(
                    stats: readingStatsRepository,
                    history: historyViewModel,
                    candidates: Array(candidates.values),
                    engagement: engagement,
                    localCategories: localCategories,
                    fingerprint: fingerprint
                )
                guard id == runID, !Task.isCancelled else { return }
                profile = built
            }
        } else {
            profile = nil
        }

        // 2. 多路召回规划：个性化 / 热门 / 换口味三通道，按探索档位与冷启动分层决定配比
        let historyKeywords = fetchSearchHistoryUseCase.execute().map(\.keyword)
        let activePreset = explorationPreset
        let routes = RecommendationKeywordPlanner.planRoutes(
            profile: enabled ? profile : nil,
            historyKeywords: historyKeywords,
            historyCount: enabled ? historyViewModel.items.count : 0,
            rotation: keywordRotation,
            explorationPreset: activePreset
        )
        logger.log("[recommend] pipeline routes=\(routes.map { "\($0.lane.rawValue):\($0.keyword)" }.joined(separator: "|")) preset=\(activePreset.rawValue) personalized=\(enabled) candidates=\(candidates.count)", category: "diagnostic")
        guard let primaryRoute = routes.first else {
            lastError = String(localized: "暂无可用的推荐关键词")
            publishFeed()
            return
        }

        // 候选池修剪：只保留当前展示的条目作兜底，避免刷新/换一批跨轮累积无界增长。
        pruneCandidatesToFeed()

        // 召回开始记录所用源集指纹（榜单/关键词路启动前，只读本地表）：
        // 中间流式快照绑定开始集合，收尾再核对当前集合——召回期间新增
        // 书源时旧结果不被标记为新集合新鲜（见 RecommendationRecallSourceSetGuard）。
        let recallSourceSetGuard = await RecommendationRecallSourceSetGuard.begin(
            repository: sourceRepository
        )
        guard id == runID, !Task.isCancelled else { return }
        feedSourceSetFingerprint = recallSourceSetGuard.startFingerprint

        // 发现分类 / 榜单定向召回与关键词路并行：复用发现页入口解析 + bookWorld 链路，
        // 按偏好题材/频道/探索题材匹配 .category 与 .ranking 入口，结果按真实语义通道并入
        // （随探索档位配比动态倾斜），管线取消时结构化并发一并取消。
        let exploreRouteKeywords = routes.filter { $0.lane == .explore }.map(\.keyword)
        async let discoverRecallItems = fetchRankingCandidates(
            rotation: batchSeed,
            exploreGenres: exploreRouteKeywords,
            preferExplore: activePreset == .adventurous
        )

        // 3. 多路关键词并行召回（旧实现三路串行，真机整轮 30–40 秒）：
        // 每路带召回预算（4 秒截止/候选够 150 早停/单路封顶 200/单源
        // 超时 4 秒），主路流式发布，其余路完成即并入重排；采样窗口
        // 逐路错开覆盖不同源，保多样性。管线取消时任务组一并取消。
        primaryLane = primaryRoute.lane
        statusText = String(localized: "正在搜索「\(primaryRoute.keyword)」…")
        let observer = RecommendationSearchObserver(owner: self, runID: id)
        let searchUseCase = searchBooksUseCase
        let seed = batchSeed
        let routesStartedAt = ProcessInfo.processInfo.systemUptime
        var anyRouteSucceeded = false
        await withTaskGroup(
            of: (index: Int, route: RecommendationRecallRoute, response: SearchBooksResponse?, ms: Int).self
        ) { group in
            for (routeIndex, route) in routes.enumerated() {
                group.addTask {
                    let startedAt = ProcessInfo.processInfo.systemUptime
                    let routeObserver: SearchProgressObserver = routeIndex == 0
                        ? observer : NoOpSearchProgressObserver()
                    let response = try? await searchUseCase.execute(
                        keyword: route.keyword,
                        scope: .all,
                        resultFilter: .noFilter,
                        page: 1,
                        observer: routeObserver,
                        maxTargetSources: Self.sourcesPerRoute,
                        sourceWindowOffset: seed * Self.sourcesPerRoute + routeIndex * 17,
                        maxItemsPerSource: Self.itemsPerSource,
                        recallBudget: .standard
                    )
                    let ms = Int((ProcessInfo.processInfo.systemUptime - startedAt) * 1000)
                    return (routeIndex, route, response, ms)
                }
            }
            for await result in group {
                guard id == runID, !Task.isCancelled else {
                    group.cancelAll()
                    break
                }
                guard let response = result.response else { continue }
                anyRouteSucceeded = true
                merge(response.items, lane: result.route.lane)
                if !deferStreamingPublish {
                    await publishFeedAndWait()
                    guard id == runID, !Task.isCancelled else {
                        group.cancelAll()
                        break
                    }
                    showingSnapshot = false
                    saveFeedSnapshot()
                }
                logger.log("[recommend] search keyword=\(result.route.keyword) targets=\(response.targetSourceCount) cached=\(response.cachedSourceCount) items=\(response.items.count) feed=\(feed.count) ms=\(result.ms)", category: "diagnostic")
                if result.index == 0 {
                    logFeedSnapshot(tag: "primary")
                }
            }
        }
        guard id == runID, !Task.isCancelled else { return }
        if !anyRouteSucceeded, feed.isEmpty {
            lastError = String(localized: "推荐搜索失败，请稍后重试")
        }
        let routesMs = Int((ProcessInfo.processInfo.systemUptime - routesStartedAt) * 1000)
        logger.log("[recommend] routes done feed=\(feed.count) ms=\(routesMs)", category: "diagnostic")

        // 发现分类 / 榜单定向召回并入对应语义通道（个性化归属不被降级，仅真实榜单入口计入名次热度）。
        let discoverBatches = await discoverRecallItems
        guard id == runID, !Task.isCancelled else { return }
        if !discoverBatches.isEmpty {
            mergeDiscoverRecall(discoverBatches)
            let pCount = discoverBatches.filter { $0.lane == .personalized }.count
            let hCount = discoverBatches.filter { $0.lane == .popular }.count
            let eCount = discoverBatches.filter { $0.lane == .explore }.count
            logger.log("[recommend] discover recall items=\(discoverBatches.count) lanes=p:\(pCount),h:\(hCount),e:\(eCount) feed=\(feed.count)", category: "diagnostic")
        }
        if deferStreamingPublish || !discoverBatches.isEmpty {
            await publishFeedAndWait()
            guard id == runID, !Task.isCancelled else { return }
        }

        guard id == runID else { return }
        showingSnapshot = false
        // 收尾核对源集：只有与召回开始同一集合、且本代次未被取代/取消，
        // 才确认新鲜并把指纹写进快照。召回期间新增/停用书源或任一端
        // 读取失败时结果照常展示，但清指纹与完成时间——下次进页校验判
        // 源集变化补刷，新源不被新鲜期挡住。空 feed 同样不确认新鲜
        // （无有效源时显示空态，新增源后下次进页立即补刷）。
        let confirmation = await recallSourceSetGuard.finish(
            repository: sourceRepository,
            isCurrentGeneration: id == runID,
            isCancelled: Task.isCancelled
        )
        guard id == runID, !Task.isCancelled else { return }
        if let currentSourceCount = confirmation.currentSourceCount {
            lastKnownValidSourceCount = currentSourceCount
        }
        logger.log("[recommend] recall source-set confirm decision=\(confirmation.decision) feed=\(feed.count) sources=\(confirmation.currentSourceCount ?? -1)", category: "diagnostic")
        switch confirmation.decision {
        case .confirmed:
            feedSourceSetFingerprint = recallSourceSetGuard.startFingerprint
        case .sourceSetChanged, .unverifiable, .superseded:
            feedSourceSetFingerprint = nil
        }
        saveFeedSnapshot()
        logFeedSnapshot(tag: "final")
        if feed.isEmpty {
            lastPipelineCompletedAt = nil
            if lastKnownValidSourceCount == 0 {
                RecommendationFeedSnapshotStore.clear()
            }
        } else if confirmation.decision == .confirmed {
            lastPipelineCompletedAt = Date()
        } else {
            lastPipelineCompletedAt = nil
        }

        // 若主管线运行期间用户切换了筛选或探索档位，先确保最终 feed 已按最新条件发布，
        // 释放本代次运行态后复判一次缺池（已充足不补；缺池恰好补一次；离页或新重载代次不触发）。
        var pendingCheckToRun: PendingPostPipelineDeficitCheck?
        while let currentPending = pendingPostPipelineDeficitCheck {
            await publishFeedAndWait()
            guard id == runID, !Task.isCancelled else { return }
            guard let latestPending = pendingPostPipelineDeficitCheck else {
                pendingCheckToRun = nil
                break
            }
            pendingCheckToRun = latestPending
            if latestPending == currentPending {
                break
            }
        }
        pendingPostPipelineDeficitCheck = nil
        if let pendingCheck = pendingCheckToRun, id == runID, !Task.isCancelled {
            isWorking = false
            statusText = ""
            suppressesStreamingPublish = false
            activeTask = nil
            performPendingPostPipelineDeficitCheck(pendingCheck)
        }
    }

    /// 发现分类 / 榜单定向召回：选源限流（启用发现、非 WebView、垂类优先、健康分/镜像去重、
    /// 死源不打、窗口轮换）后，逐源复用发现页链路解析入口，由 `RecommendationRankingRecall.selectEntries`
    /// 按用户偏好题材/频道与探索题材挑出最多 2 个高匹配入口顺序拉取第一页；
    /// 仅真实 `.ranking` 入口记录榜单名次，单源失败不影响其余源，总截止 6s，priority 用 `.prefetch`。
    private func fetchRankingCandidates(
        rotation: Int,
        exploreGenres: [String] = [],
        preferExplore: Bool = false,
        rankingOnly: Bool = false,
        mediaFilter targetMedia: RecommendationMediaFilter = .all,
        channelFilter targetChannel: RecommendationChannelFilter = .all
    ) async -> [(item: SearchBookItem, rank: Int?, lane: RecommendationLane)] {
        guard let fetchSourceBookWorldUseCase, let discoverEntryResolver else { return [] }
        guard let allSummaries = try? await sourceRepository.fetchSummaries() else { return [] }
        let mediaTypeFilter = Self.sourceTypeFilter(for: targetMedia)
        let summaries = targetMedia == .all
            ? allSummaries
            : allSummaries.filter { mediaTypeFilter.matches(sourceType: $0.sourceType) }
        guard !summaries.isEmpty else { return [] }
        let health = SourceSearchHealthStore.shared.healthByAlias()
        let latencies = SourceLatencyStore.shared.latencies(for: summaries.map(\.alias))
        let taxonomyProfiles = SourceTaxonomyStore.shared.allProfiles()
        let activeProfile = enabled ? profile : nil
        let preferredGenres = activeProfile?.preferredGenres ?? []
        var preferredChannels: Set<ContentChannel> = Set(
            activeProfile?.channelWeights?.keys.compactMap { ContentChannel(rawValue: $0) } ?? []
        )
        if let explicitChannel = Self.contentChannel(for: targetChannel) {
            preferredChannels = [explicitChannel]
        }
        let preferredOrientations: Set<ContentOrientation> = Set(
            activeProfile?.orientationWeights?.keys.compactMap { ContentOrientation(rawValue: $0) } ?? []
        )
        let primaryExplore = exploreGenres.first
        let extraExplore = Array(exploreGenres.dropFirst())
        let selected = RecommendationRankingRecall.select(
            summaries.map { summary in
                let record = health[summary.alias]
                let sourceProfile = taxonomyProfiles[summary.alias]
                let isVertical = !preferredChannels.isEmpty
                    && (sourceProfile.map { prof in preferredChannels.contains { prof.matches(channel: $0) } } ?? false)
                return RecommendationRankingRecall.Candidate(
                    alias: summary.alias,
                    weight: summary.weight,
                    isDiscoverEligible: summary.isDiscoverEligible,
                    requiresWebView: summary.discoverRequiresWebView == true,
                    healthScore: SourceHealthScore.score(
                        consecutiveFailures: record?.consecutiveFailures ?? 0,
                        successRate: record?.successRate,
                        sampleCount: record?.sampleCount ?? 0,
                        latencyMs: latencies[summary.alias]
                    ),
                    isDead: SourceHealthScore.isDead(
                        consecutiveFailures: record?.consecutiveFailures ?? 0
                    ),
                    mirrorKey: RecommendationSourceSampling.mirrorKey(
                        host: RecommendationSourceSampling.host(of: summary.bookSourceUrl),
                        searchActionID: "ranking",
                        ruleEngine: nil,
                        sourceType: summary.sourceType
                    ),
                    isVerticalMatch: isVertical
                )
            },
            rotation: rotation,
            limit: Self.discoverRecallSourceLimit,
            mirrorGroups: SourceMirrorStore.shared.groups(among: summaries.map(\.alias))
        )
        guard !selected.isEmpty else { return [] }
        let repository = sourceRepository
        let useCase = fetchSourceBookWorldUseCase
        let resolver = discoverEntryResolver
        return await withTaskGroup(of: [(item: SearchBookItem, rank: Int?, lane: RecommendationLane)]?.self) { group in
            for (sourceIndex, candidate) in selected.enumerated() {
                group.addTask {
                    guard let source = try? await repository.fetchSource(alias: candidate.alias),
                          !Task.isCancelled else { return [] }
                    let resolved = await resolver.entries(for: source)
                    let picked = RecommendationRankingRecall.selectEntries(
                        resolved.map(\.entry),
                        preferredGenres: preferredGenres,
                        preferredChannels: preferredChannels,
                        preferredOrientations: preferredOrientations,
                        exploreGenre: primaryExplore,
                        additionalExploreGenres: extraExplore,
                        preferExplore: preferExplore,
                        rankingOnly: rankingOnly,
                        rotation: rotation + sourceIndex,
                        maxPerSource: 2
                    )
                    guard !picked.isEmpty else { return [] }
                    let resolvedByID = Dictionary(
                        resolved.map { ($0.entry.id, $0) },
                        uniquingKeysWith: { first, _ in first }
                    )
                    var hits: [(item: SearchBookItem, rank: Int?, lane: RecommendationLane)] = []
                    for choice in picked {
                        guard !Task.isCancelled,
                              let target = resolvedByID[choice.entryID],
                              !SourceSummary.Metadata.bookWorldActionRequiresWebView(target.action) else { continue }
                        let entry = target.entry
                        guard let output = try? await useCase.execute(
                            sourceAlias: candidate.alias,
                            category: entry.actionKey,
                            filterKey: entry.filterKey,
                            filterValue: entry.filterValue,
                            extraFilters: entry.additionalFilters,
                            preferredGroup: entry.group,
                            actionOverride: target.action,
                            pageIndex: 1,
                            allowAutoFallback: false,
                            priority: .prefetch
                        ) else { continue }
                        let items = Array(output.items.prefix(RecommendationRankingRecall.maxItemsPerSource))
                        for (offset, item) in items.enumerated() {
                            hits.append((item: item, rank: choice.isRanking ? offset + 1 : nil, lane: choice.lane))
                        }
                    }
                    return hits
                }
            }
            // 截止哨兵：到点取消未完成源，保留已收集结果，不拖住管线收尾。
            group.addTask {
                try? await Task.sleep(
                    nanoseconds: UInt64(RecommendationRankingRecall.deadline * 1_000_000_000)
                )
                return nil
            }
            var collected: [(item: SearchBookItem, rank: Int?, lane: RecommendationLane)] = []
            var finishedSources = 0
            for await batch in group {
                guard let batch else {
                    group.cancelAll()
                    break
                }
                collected.append(contentsOf: batch)
                finishedSources += 1
                if finishedSources >= selected.count {
                    group.cancelAll()
                    break
                }
            }
            return collected
        }
    }

    /// 本地分类读取（仅授权个性化时参与画像）；失败回退空表走候选池反查。
    private func loadLocalCategories() async -> [String: String] {
        guard let categoryRepository else { return [:] }
        return (try? await categoryRepository.fetchAll()) ?? [:]
    }

    /// 分类回填：搜索结果带分类即写入本地表，下次画像构建免候选池反查。
    /// 仅授权个性化时记录，与画像同一授权；写入失败静默（下次再回填）。
    /// 批量版：一轮合并只起一个任务顺序写，且同键本会话只写一次，
    /// 避免累积进度回调逐条起任务打库。
    private func backfillLocalCategories(_ items: [SearchBookItem]) {
        guard enabled, let categoryRepository else { return }
        var pending: [(key: String, category: String)] = []
        for item in items {
            guard let category = item.category?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !category.isEmpty else { continue }
            let key = BookRankingEngine.feedbackKey(for: item)
            guard backfilledCategoryKeys.insert(key).inserted else { continue }
            pending.append((key, category))
            if pending.count >= 200 { break }
        }
        guard !pending.isEmpty else { return }
        Task {
            for entry in pending {
                try? await categoryRepository.save(bookKey: entry.key, category: entry.category)
            }
        }
    }

    /// 强正信号聚合（仅授权个性化时调用）：笔记 > 书签 > 划线 > 阅读进度，按成本分级封顶。
    /// 键为归一化书名，与画像构建对齐；书架分组无历史条目字段可达，未纳入。
    private func engagementSignals() async -> [String: Double] {
        var signals: [String: Double] = [:]
        func add(_ title: String, _ value: Double, cap: Double) {
            let key = BookRankingEngine.normalized(title)
            guard !key.isEmpty else { return }
            signals[key] = min(cap, (signals[key] ?? 0) + value)
        }
        if let bookmarkRepository, let bookmarks = try? await bookmarkRepository.fetchAll() {
            for bookmark in bookmarks { add(bookmark.bookTitle, 0.15, cap: 0.6) }
        }
        if let annotationRepository, let annotations = try? await annotationRepository.fetchAll() {
            let titleByBookID = Dictionary(
                historyViewModel.items.compactMap { item in item.onlineBookID.map { ($0, item.title) } },
                uniquingKeysWith: { first, _ in first }
            )
            for annotation in annotations {
                guard let title = titleByBookID[annotation.bookID] else { continue }
                let hasNote = !(annotation.noteText?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ?? true)
                add(title, hasNote ? 0.3 : 0.1, cap: 0.9)
            }
        }
        for item in historyViewModel.items {
            // 阅读进度摘要形如「已读 45%」时按进度小幅加权，读得越深信号越强。
            if let percent = Self.progressPercent(item.progressSummary), percent > 0 {
                add(item.title, 0.3 * percent, cap: 1.2)
            }
        }
        return signals
    }

    private static func progressPercent(_ summary: String) -> Double? {
        guard let range = summary.range(of: "%") else { return nil }
        let digits = summary[..<range.lowerBound].reversed().prefix(while: { $0.isNumber || $0 == "." })
        guard let value = Double(String(digits.reversed())), value > 0 else { return nil }
        return min(1.0, value / 100.0)
    }

    /// 推荐结果快照日志：条数、媒介分布、封面来源与可解释理由，便于线上定位文案 / 封面问题。
    private func logFeedSnapshot(tag: String) {
        let kinds = Dictionary(grouping: feed, by: \.mediaKind).mapValues(\.count)
        let kindText = kinds.map { "\($0.key.rawValue):\($0.value)" }.sorted().joined(separator: ",")
        let withCover = feed.filter { !($0.item.cover ?? "").isEmpty }.count
        let withDesc = feed.filter { !($0.item.desc ?? "").isEmpty }.count
        logger.log("[recommend] snapshot tag=\(tag) feed=\(feed.count) kinds=\(kindText) withCover=\(withCover) withDesc=\(withDesc)", category: "diagnostic")
        for entry in feed.prefix(3) {
            logger.log("[recommend] top title=\(entry.item.bookName) kind=\(entry.mediaKind.rawValue) source=\(entry.item.sourceName) reason=\(entry.reason) cover=\(entry.item.cover ?? "nil")", category: "diagnostic")
        }
    }

    // MARK: - 候选合并与排序

    /// 条目签名：来源数 + 关键元数据是否齐全。累积进度里签名未变的条目
    /// 内容没有新信息，跳过重合并与类型探测。
    private static func mergeSignature(_ item: SearchBookItem) -> Int {
        var signature = item.originCount * 16
        if !(item.cover ?? "").isEmpty { signature += 1 }
        if !(item.desc ?? "").isEmpty { signature += 2 }
        if !(item.category ?? "").isEmpty { signature += 4 }
        if !(item.author ?? "").isEmpty { signature += 8 }
        return signature
    }

    private func promoteLane(for itemID: String, to lane: RecommendationLane) {
        candidateLanes[itemID] = BookRankingEngine.higherPriorityLane(candidateLanes[itemID], lane)
    }

    private func merge(_ items: [SearchBookItem], lane: RecommendationLane = .popular) {
        var changed: [SearchBookItem] = []
        for raw in items {
            let signature = Self.mergeSignature(raw)
            if mergedSignatures[raw.id] == signature, candidates[raw.id] != nil {
                promoteLane(for: raw.id, to: lane)
                continue
            }
            mergedSignatures[raw.id] = signature
            let item = raw.withCover(RecommendationCoverURL.upscale(raw.cover))
            promoteLane(for: item.id, to: lane)
            if let existing = candidates[item.id] {
                candidates[item.id] = existing.mergingMissingMetadata(from: item)
            } else {
                candidates[item.id] = item
            }
            recordRuntimeKind(for: item)
            changed.append(item)
        }
        backfillLocalCategories(changed)
    }

    /// 每轮管线开始前把候选池修剪到当前展示条目：保留兜底展示，
    /// 防止刷新/换一批跨轮累积使排序池无界增长。
    private func pruneCandidatesToFeed() {
        let keep = Set(feed.map(\.item.id))
        guard candidates.count > keep.count else { return }
        candidates = candidates.filter { keep.contains($0.key) }
        candidateLanes = candidateLanes.filter { keep.contains($0.key) }
        runtimeKinds = runtimeKinds.filter { keep.contains($0.key) }
        mergedSignatures = mergedSignatures.filter { keep.contains($0.key) }
        let keepKeys = Set(candidates.values.map { BookRankingEngine.feedbackKey(for: $0) })
        rankingKeys = rankingKeys.intersection(keepKeys)
        rankingRanks = rankingRanks.filter { keepKeys.contains($0.key) }
    }

    /// 进度期发布节流：流式结果 0.35 秒一报，整池重排不必同频；
    /// 合并到至多约 1.2 秒一排（管线运行中滚动不被重排/重绘打扰），
    /// 尾随补排保证最后一批不丢。
    private func publishFeedThrottled() {
        let now = ProcessInfo.processInfo.systemUptime
        if now - lastPublishAt >= 1.2 {
            publishFeed()
            return
        }
        guard pendingPublishTask == nil else { return }
        pendingPublishTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            guard let self, !Task.isCancelled else { return }
            self.pendingPublishTask = nil
            self.publishFeed()
        }
    }

    private func recordRuntimeKind(for item: SearchBookItem) {
        let urls: [String?] = [item.detailUrl, item.detailRequestUrl, item.url]
        guard let kind = BookRuntimeKindStore.shared.sourceType(
            sourceID: item.sourceID,
            bookID: nil,
            urls: urls
        ), !kind.isEmpty else { return }
        runtimeKinds[item.id] = kind
    }

    /// 后台排序、主线程一次性发布：主线程只捕获输入快照（候选/画像/反馈/通道），
    /// 纯函数引擎在后台算完（排序/打散/配额），回主线程时以发布代次校验，
    /// 过期计算（被更新的发布取代）直接丢弃不回写 feed。流式节流语义不变
    /// （publishFeedThrottled 仍合并到约 0.8 秒一排）。completion 只在本次
    /// 结果真正上屏后于主线程执行；被取代时不执行，取代者的输入更新。
    @discardableResult
    private func publishFeed(completion: (@MainActor () -> Void)? = nil) -> Task<Void, Never> {
        lastPublishAt = ProcessInfo.processInfo.systemUptime
        var excluded = Set(profile?.recentBookTitles ?? [])
        for item in historyViewModel.items {
            excluded.insert(BookRankingEngine.normalized(item.title))
        }
        // 反馈快照仅在授权个性化时参与排序；书源评分来自既有换源评分存储。
        // 快照短 TTL 缓存：流式重排不必每次解码 UserDefaults 里的反馈 JSON。
        var feedback = RecommendationFeedback.empty
        if enabled {
            let now = ProcessInfo.processInfo.systemUptime
            if let cachedFeedback, now - cachedFeedbackAt < 2 {
                feedback = cachedFeedback
            } else {
                feedback = RecommendationFeedbackStore.load()
                for sourceID in Set(candidates.values.map(\.sourceID)) {
                    let score = SourceScoreStore.shared.sourceScore(origin: sourceID)
                    if score != 0 { feedback.sourceScores[sourceID] = score }
                }
                cachedFeedback = feedback
                cachedFeedbackAt = now
            }
        }
        let generation = publishGate.begin()
        publishTask?.cancel()
        let inputCandidates = Array(candidates.values)
        let inputProfile = enabled ? profile : nil
        let inputDismissed = dismissedIDs
        let inputFilter = mediaFilter
        let inputChannelFilter = channelFilter
        let inputQuota = explorationPreset.quota
        let inputSeed = batchSeed
        let inputRuntimeKinds = runtimeKinds
        let inputLanes = candidateLanes
        let inputRankingKeys = rankingKeys
        let inputRankingRanks = rankingRanks
        let inputSessionSeenKeys = sessionSeenKeys
        let candidateAliases = Array(Set(inputCandidates.map(\.sourceID)))
        let liveScores = SourceIntelligenceLiveScores.scores(
            for: candidateAliases.map { SourceIntelligenceLiveScores.EntryInput(alias: $0, rawWeight: 0) },
            affinityEnabled: false
        )
        let inputSourceCred = liveScores.mapValues(\.sourceCred)
        var inputMirrorMap: [String: String] = [:]
        for (groupIndex, group) in SourceMirrorStore.shared.groups(among: candidateAliases).enumerated() {
            let gid = "m\(groupIndex)"
            for alias in group { inputMirrorMap[alias] = gid }
        }
        let task = Task.detached(priority: .userInitiated) { [weak self] in
            let ranked = BookRankingEngine.rank(
                candidates: inputCandidates,
                profile: inputProfile,
                excludedTitles: excluded,
                dismissedIDs: inputDismissed,
                mediaFilter: inputFilter,
                channelFilter: inputChannelFilter,
                seed: inputSeed,
                limit: 60,
                runtimeKinds: inputRuntimeKinds,
                feedback: feedback,
                lanes: inputLanes,
                quota: inputQuota,
                rankingKeys: inputRankingKeys,
                rankingRanks: inputRankingRanks,
                sourceCredScores: inputSourceCred,
                mirrorGroupByAlias: inputMirrorMap,
                sessionSeenKeys: inputSessionSeenKeys
            )
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard let self, self.publishGate.accepts(generation) else { return }
                // 若排序期间已有视口预览补全回写 candidates，合并缺失元数据防止旧快照覆盖新简介。
                let reconciled = ranked.map { entry -> RecommendedBook in
                    guard trimmedNonEmptyString(entry.item.desc) == nil,
                          let latest = self.candidates[entry.item.id],
                          trimmedNonEmptyString(latest.desc) != nil else { return entry }
                    return RecommendedBook(
                        item: entry.item.mergingMissingMetadata(from: latest),
                        score: entry.score,
                        reason: entry.reason,
                        genre: entry.genre,
                        mediaKind: entry.mediaKind,
                        scoreBreakdown: entry.scoreBreakdown
                    )
                }
                // 增量发布：逐位展示未变（含仅分数变化）不回写 feed，整页不
                // 失效重绘；completion 照常执行（落快照依赖的展示字段未变）。
                if RecommendationFeedPublishMerge.shouldPublish(current: self.feed, next: reconciled) {
                    self.feed = reconciled
                }
                completion?()
            }
        }
        publishTask = task
        return task
    }

    /// 管线内等待本次发布上屏（落快照/日志依赖新 feed 时用）；
    /// 若等待期间被更新的发布取代，本次完成回调不触发——以发布任务结束为准
    /// 返回，调用方靠 runID 校验决定是否继续，避免悬挂等待。
    private func publishFeedAndWait() async {
        await publishFeed().value
    }
}

/// 把 SearchBooksUseCase 的进度回调转发回 @MainActor 的视图模型；带 runID 过滤过期会话。
private final class RecommendationSearchObserver: SearchProgressObserver, @unchecked Sendable {
    private weak var owner: RecommendationFeedViewModel?
    private let runID: Int

    init(owner: RecommendationFeedViewModel, runID: Int) {
        self.owner = owner
        self.runID = runID
    }

    func searchStarted(targetSourceCount: Int) async {}

    func searchProgressUpdated(_ items: [SearchBookItem], reports: [SourceRunReport]) async {
        let owner = self.owner
        let runID = self.runID
        await owner?.handleSearchProgress(items: items, runID: runID)
    }

    func searchProgressUpdated(_ items: [SearchBookItem], rawItems: [SearchBookItem], reports: [SourceRunReport]) async {
        let owner = self.owner
        let runID = self.runID
        await owner?.handleSearchProgress(items: items, runID: runID)
    }

    func searchFinished(isEmpty: Bool, hasMore: Bool) async {}
    func searchCancelled(reason: String?) async {}
}
