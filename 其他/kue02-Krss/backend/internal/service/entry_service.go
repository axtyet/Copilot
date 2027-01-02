//go:generate mockgen -source=$GOFILE -destination=mock/$GOFILE -package=mock
package service

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"sort"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/pkg/logger"
)

type EntryListParams struct {
	FeedID      *int64
	FolderID    *int64
	ContentType *string
	// ViewID 按「保存筛选视图」取条目（filters.kind = view）：作用域与条件都来自视图
	ViewID     *int64
	UnreadOnly bool
	// ReadOnly 仅取已读条目（与 UnreadOnly 互斥）。
	ReadOnly     bool
	StarredOnly  bool
	HasThumbnail bool
	// IncludeMuted 为 true 时把被规则静音的条目也列出来（默认隐藏）。
	IncludeMuted bool
	// MutedOnly 只看被规则静音的条目（「已静音」视图）。
	MutedOnly bool
	// FoldedOnly 只看被规则折叠的条目（列表底部「查看折叠」）。
	FoldedOnly bool
	// PublishedBefore 只取发布时间早于该时刻的条目（MCP mark_all_read 等时间范围筛选用）。
	PublishedBefore *time.Time
	// PublishedAfter 只取发布时间晚于该时刻的条目（与 PublishedBefore 组成区间）。
	PublishedAfter *time.Time
	// IncludeFolded 为 true 时把被规则折叠的条目也列出来（默认隐藏）。
	IncludeFolded bool
	// BeforeID / AfterID 按条目自增 ID 范围过滤（e.id < / e.id >）。
	BeforeID *int64
	AfterID  *int64
	// Order 排序："" 默认（published_at DESC, id DESC）；"id_asc" / "id_desc" 按条目 ID。
	Order string
	// FullContent 为 true 时 content 不截断（走全文；图片视图/视图求值本就截断参数为 0）。
	FullContent bool
	Limit       int
	Offset      int
}

// EntrySearchParams 搜索增强的参数（service 层自有的类型，避免把 repository 类型暴露到 handler）。
type EntrySearchParams struct {
	Keyword     string
	Limit       int
	Offset      int
	FeedID      *int64
	UnreadOnly  bool
	StarredOnly bool
	// PrioritizeTitle 标题命中优先（搜索接口传 true）。
	PrioritizeTitle bool
}

// EntrySearchHit 单条命中：条目 + 命中片段。
type EntrySearchHit struct {
	Entry   model.Entry
	Snippet string
}

// EntrySearchResult 检索结果：当前页命中 + 命中总数。
type EntrySearchResult struct {
	Hits  []EntrySearchHit
	Total int
	// ProviderHits 插件扩展来源补充命中（search.provider）；本地搜索失败不影响这里。
	ProviderHits []plugin.SearchHit
}

// ViewMatchedFeed 「保存筛选视图」当前命中的订阅聚合：某订阅在这个视图下当前有多少条内容。
// 侧栏把视图展开成「智能文件夹」时，用它列出「这个视图当前匹配到的订阅源」。
type ViewMatchedFeed struct {
	FeedID    int64
	FeedTitle string
	Count     int
}

type EntryService interface {
	List(ctx context.Context, params EntryListParams) ([]model.Entry, error)
	// Count 与 List 同口径的总条数（不分页），供列表「共 N 条」标识。
	Count(ctx context.Context, params EntryListParams) (int, error)
	// ListIDs 与 List 同口径的条目 ID 列表（按 e.id 升序），供按状态批量操作圈定目标。
	ListIDs(ctx context.Context, params EntryListParams) ([]int64, error)
	// Search 关键词检索（FTS5），供搜索弹窗用
	Search(ctx context.Context, keyword string, limit int) ([]model.Entry, error)
	// SearchEntries 搜索增强（Issue #10）：基于 search_text 纯文本列检索，支持分页/范围/相关度与片段。
	SearchEntries(ctx context.Context, params EntrySearchParams) (EntrySearchResult, error)
	GetByID(ctx context.Context, id int64) (model.Entry, error)
	// GetByIDs 按请求顺序返回存在的条目（忽略缺失/非法 id）。
	GetByIDs(ctx context.Context, ids []int64) ([]model.Entry, error)
	MarkAsRead(ctx context.Context, id int64, read bool) error
	MarkManyAsRead(ctx context.Context, ids []int64, read bool) error
	MarkAsStarred(ctx context.Context, id int64, starred bool) error
	// MarkManyAsStarred 批量置/清星标（同步源 outbox 正常入队）。
	MarkManyAsStarred(ctx context.Context, ids []int64, starred bool) error
	// MarkOpened 记录一次详情打开：同一自然日内重复打开只计一次，跨天再次打开才 +1。
	MarkOpened(ctx context.Context, id int64) (openCount int, openedAt time.Time, err error)
	// MarkReadComplete 标记读完（同时标已读，幂等）。
	MarkReadComplete(ctx context.Context, id int64) error
	// MarkInterested 置/清「感兴趣」（true 同时标已读、清不感兴趣；false 仅撤销）。
	MarkInterested(ctx context.Context, id int64, value bool) error
	// MarkNotInterested 置/清「不感兴趣」（true 同时标已读、清感兴趣；false 仅撤销）。
	MarkNotInterested(ctx context.Context, id int64, value bool) error
	// MarkMoreLike 「多看这类」：true 置 more_like=1、已读，清感兴趣/不感兴趣；false 仅撤销 more_like。返回最终 moreLike 状态。
	MarkMoreLike(ctx context.Context, id int64, value bool) (bool, error)
	// Unmute 取消单条条目的静音（规则写上去的标记由用户手动反悔）：清 muted/filter_id 并退回未读。
	Unmute(ctx context.Context, id int64) error
	MarkAllAsRead(ctx context.Context, feedID *int64, folderID *int64, contentType *string) error
	// MarkAllAsReadScoped 按当前列表筛选口径标已读（星标 / 已静音 / 保存筛选视图），
	// 保证「按钮显示多少未读」与「实际标掉多少」是同一口径。
	MarkAllAsReadScoped(ctx context.Context, params EntryListParams) error
	GetUnreadCounts(ctx context.Context) (map[int64]int, error)
	// GetStarredCount 星标数；contentType 为空串 = 全部内容类型。
	GetStarredCount(ctx context.Context, contentType string) (int, error)
	// ListViewMatchedFeeds 按「保存筛选视图」聚合当前命中的订阅（智能文件夹展开用）。
	// 只返回 count>0 的订阅；contentType 为 nil = 不按内容类型过滤。
	ListViewMatchedFeeds(ctx context.Context, viewID int64, contentType *string) ([]ViewMatchedFeed, error)
	// ClearReadabilityCache clears all readable_content from entries
	ClearReadabilityCache(ctx context.Context) (int64, error)
	// ClearEntryCache deletes read and unstarred entries (preserves starred and unread entries)
	ClearEntryCache(ctx context.Context) (int64, error)
	// WithPlugins 装上插件注册表（55-21：条目详情读取时跑阅读期处理器）。
	// builder 形状照 RefreshService.WithPlugins：main.go 构造处一行接上，不传 = 老行为。
	WithPlugins(registry *plugin.Registry) EntryService
	// WithEntryProcessorTimeout 覆盖单个阅读期处理器的超时（默认 2s；测试用短超时）。
	WithEntryProcessorTimeout(timeout time.Duration) EntryService
	// WithCacheSettings 装上缓存清理设置来源（1123）：清理时按保留期计算时间门槛。
	// builder 形状同 WithPlugins：main.go 构造处一行接上，不传 = 用默认保留期。
	WithCacheSettings(settings SettingsService) EntryService
	// WithAIQuality 装上质量打分库（issue #12 阶段二）：筛选视图里质量类字段的求值来源。
	// 不传 = 质量条件一律按「未打分 → 不匹配」处理。
	WithAIQuality(repo repository.EntryAIQualityRepository) EntryService
	// WithPipeline 装上流水线编排器（P4-5：阅读期 entry.enrich 阶段并入读路径）。不传 = 不跑。
	WithPipeline(runner *PipelineRunner) EntryService
	// WithPluginDataCleaner 装上条目级插件数据清理器（P4-1 级联：条目批量删除后清残留）。
	WithPluginDataCleaner(cleaner PluginDataEntryCleaner) EntryService
	// WithSyncSourceOutbox 装上同步源状态回写 outbox：用户显式已读/未读、星标/取消星标入队回写。
	// builder 形状同其它 With*：不传 = 老行为。
	WithSyncSourceOutbox(outbox EntrySyncOutbox) EntryService
	// ListPodcastProgress 全部播客单集收听进度（issue #13）。
	ListPodcastProgress(ctx context.Context) ([]model.PodcastProgress, error)
	// SavePodcastProgress 写入单集收听进度（position/duration 均为秒，>= 0）。
	SavePodcastProgress(ctx context.Context, entryID int64, position, duration float64) error
}

// entryProcessorTimeout 单个阅读期处理器的超时（插件运行时安全）。
// 铁律：一个插件不许拖住正文 —— 每个插件单独给这么久，超时就跳过，继续下一个。
const entryProcessorTimeout = 2 * time.Second

type entryService struct {
	entries repository.EntryRepository
	feeds   repository.FeedRepository
	folders repository.FolderRepository
	// filters 只读用途：把「保存筛选视图」（filters.kind = view）的作用域与条件套到列表上
	filters repository.FilterRepository
	// plugins 阅读期处理器来源（55-21）；nil = 老行为（详情原样返回）。
	plugins *plugin.Registry
	// processorTimeout 单个处理器的超时；默认 entryProcessorTimeout，测试可改小。
	processorTimeout time.Duration
	// settings 缓存清理设置来源（1123）；nil = 用默认保留期（30/180 天）。
	settings SettingsService
	// aiQuality 质量打分类字段来源（issue #12 阶段二）；nil = 质量条件按未打分处理。
	aiQuality repository.EntryAIQualityRepository
	// pipeline P4-5 流水线编排器；nil = 阅读期不跑流水线阶段。
	pipeline *PipelineRunner
	// dataCleaner 条目删除后清理残留的条目级插件数据（P4-1 级联）；nil = 不清理（老行为）。
	dataCleaner PluginDataEntryCleaner
	// syncOutbox 同步源状态回写队列；nil = 没有同步源（老行为）。
	syncOutbox EntrySyncOutbox
}

func NewEntryService(
	entries repository.EntryRepository,
	feeds repository.FeedRepository,
	folders repository.FolderRepository,
	filters repository.FilterRepository,
) EntryService {
	return &entryService{
		entries:          entries,
		feeds:            feeds,
		folders:          folders,
		filters:          filters,
		processorTimeout: entryProcessorTimeout,
	}
}

// WithPlugins 装上插件注册表（55-21：条目详情读取时跑阅读期处理器）。
// 用 builder 而不是加构造参数：既有 10+ 处测试调用点零改动，nil 就是老行为。
func (s *entryService) WithPlugins(registry *plugin.Registry) EntryService {
	s.plugins = registry
	return s
}

// WithEntryProcessorTimeout 覆盖单个阅读期处理器的超时（默认 2s）。
// 主要给测试用：真等 2s 太慢，短超时就能验证「卡住的插件不拖住正文」。
func (s *entryService) WithEntryProcessorTimeout(timeout time.Duration) EntryService {
	if timeout > 0 {
		s.processorTimeout = timeout
	}
	return s
}

// WithCacheSettings 装上缓存清理设置来源（1123）：不传 = 清理时用默认保留期。
func (s *entryService) WithCacheSettings(settings SettingsService) EntryService {
	s.settings = settings
	return s
}

// WithAIQuality 装上质量打分库（issue #12 阶段二）：筛选视图里质量类字段的求值来源。
func (s *entryService) WithAIQuality(repo repository.EntryAIQualityRepository) EntryService {
	s.aiQuality = repo
	return s
}

// WithPipeline 装上流水线编排器（P4-5：阅读期 entry.enrich 并入读路径）。
func (s *entryService) WithPipeline(runner *PipelineRunner) EntryService {
	s.pipeline = runner
	return s
}

// WithPluginDataCleaner 装上条目级插件数据清理器（P4-1 级联：条目批量删除后清残留）。
// builder 形状同其他 With*：既有调用点零改动，nil = 不清理。
func (s *entryService) WithPluginDataCleaner(cleaner PluginDataEntryCleaner) EntryService {
	s.dataCleaner = cleaner
	return s
}

// WithSyncSourceOutbox 装上同步源状态回写 outbox。
func (s *entryService) WithSyncSourceOutbox(outbox EntrySyncOutbox) EntryService {
	s.syncOutbox = outbox
	return s
}

// runEntryProcessors 阅读期处理（55 批）：插件对某类订阅源的特别优化落在这一层。
// 铁律：处理器出错只记日志、返回原条目 —— 阅读体验不能被一个插件搞坏；
// 也不写库（读路径 Pure），入库数据永远保持源站原样。
func (s *entryService) runEntryProcessors(ctx context.Context, entry model.Entry) model.Entry {
	if s.plugins == nil && s.pipeline == nil {
		return entry
	}
	feed, err := s.feeds.GetByID(ctx, entry.FeedID)
	if err != nil {
		// 订阅源取不到（刚被删 / 数据不齐）：不认路，原样返回。
		return entry
	}
	if s.plugins != nil {
		for _, processor := range s.plugins.EntryProcessors() {
			// 父 ctx 已取消（用户离开 / 请求断开）：立即停手，别再调后面的插件。
			if ctx.Err() != nil {
				break
			}
			if !processor.Matches(feed, entry) {
				continue
			}
			// 每个插件单独限时：单个插件卡住/超时只跳过它，继续下一个，绝不拖住正文。
			procCtx, cancel := context.WithTimeout(ctx, s.processorTimeout)
			processed, err := processor.Process(procCtx, entry)
			cancel()
			if err != nil {
				logger.Warn("entry processor failed", "module", "service", "action", "process", "resource", "entry", "result", "failed", "processor", processor.ID(), "entry_id", entry.ID, "error", err)
				continue
			}
			entry = processed
		}
	}
	// P4-5：阅读期流水线 entry.enrich 阶段（编排器内部已做超时 / panic / 错误隔离）。
	if s.pipeline != nil {
		entry = s.pipeline.RunEntry(ctx, plugin.StageEntryEnrich, feed, entry)
	}
	return entry
}

// SearchProviderHits 只取插件搜索扩展来源（search.provider）的补充命中，不跑本地 FTS。
// 供语义搜索分支使用，让语义档也保留插件来源补充（P2-5）。
func (s *entryService) SearchProviderHits(ctx context.Context, keyword string) []plugin.SearchHit {
	if strings.TrimSpace(keyword) == "" {
		return nil
	}
	bridge := pluginExtBridge()
	if bridge == nil {
		return nil
	}
	hits, err := bridge.SearchQuery(ctx, keyword)
	if err != nil {
		return nil
	}
	return hits
}

// Search 关键词检索（FTS5）。
func (s *entryService) Search(ctx context.Context, keyword string, limit int) ([]model.Entry, error) {
	if strings.TrimSpace(keyword) == "" {
		return []model.Entry{}, nil
	}
	entries, err := s.entries.Search(ctx, keyword, limit)
	if err != nil {
		logger.Error("search entries", "module", "service", "action", "search", "resource", "entry", "result", "failed", "error", err)
		return nil, err
	}
	return entries, nil
}

// SearchEntries 搜索增强（Issue #10）：委托 repository.SearchEntries，把 repo 类型映射成 service 类型。
func (s *entryService) SearchEntries(ctx context.Context, params EntrySearchParams) (EntrySearchResult, error) {
	repoResult, err := s.entries.SearchEntries(ctx, repository.SearchParams{
		Keyword:         params.Keyword,
		Limit:           params.Limit,
		Offset:          params.Offset,
		FeedID:          params.FeedID,
		UnreadOnly:      params.UnreadOnly,
		StarredOnly:     params.StarredOnly,
		PrioritizeTitle: params.PrioritizeTitle,
	})
	if err != nil {
		logger.Error("search entries", "module", "service", "action", "search", "resource", "entry", "result", "failed", "error", err)
		return EntrySearchResult{}, err
	}

	result := EntrySearchResult{
		Hits:  make([]EntrySearchHit, len(repoResult.Hits)),
		Total: repoResult.Total,
	}
	for i, hit := range repoResult.Hits {
		result.Hits[i] = EntrySearchHit{Entry: hit.Entry, Snippet: hit.Snippet}
	}
	// 插件搜索扩展来源（search.provider）：失败 / 超时的插件已在桥接内跳过，这里不阻断本地结果。
	if bridge := pluginExtBridge(); bridge != nil {
		if hits, err := bridge.SearchQuery(ctx, params.Keyword); err == nil {
			result.ProviderHits = hits
		}
	}
	return result, nil
}

func (s *entryService) List(ctx context.Context, params EntryListParams) ([]model.Entry, error) {
	// Validate feedID exists if provided
	if params.FeedID != nil {
		_, err := s.feeds.GetByID(ctx, *params.FeedID)
		if err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				return nil, ErrNotFound
			}
			return nil, err
		}
	}

	// Validate folderID exists if provided
	if params.FolderID != nil {
		_, err := s.folders.GetByID(ctx, *params.FolderID)
		if err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				return nil, ErrNotFound
			}
			return nil, err
		}
	}

	// Set default limit
	// Allow up to 101 for internal hasMore check (handler requests limit+1)
	limit := params.Limit
	if limit <= 0 {
		limit = 50
	}
	if limit > 101 {
		limit = 101
	}

	// 「保存筛选视图」：作用域与条件都来自视图，其余列表参数（未读/内容类型/星标/静音口径）照旧生效
	if params.ViewID != nil {
		return s.listByView(ctx, *params.ViewID, params, limit)
	}

	contentTruncate := repository.ListContentTruncate
	// 图片视图要完整正文里的全部图片（多图叠加张数 / 逐张展开 / 灯箱底部缩略图条），
	// 截断到 2000 字符会让 2000 字之后的图片静默漏掉；与保存筛选视图路径
	// （listByView 的 ContentTruncate=0）同口径。
	// 图片视图的列表请求总是带 hasThumbnail=true（PictureMasonry 的 useEntriesInfinite）：
	// 选「全部 / 文件夹 / 星标（仅当前视图）」时有 contentType=picture，但点某个订阅时
	// selectionToParams 只带 feedId、不带 contentType，必须靠 hasThumbnail 识别，
	// 否则按订阅看图片视图仍会被截断。
	if params.HasThumbnail || params.FullContent || (params.ContentType != nil && *params.ContentType == "picture") {
		contentTruncate = 0
	}

	filter := repository.EntryListFilter{
		FeedID:          params.FeedID,
		FolderID:        params.FolderID,
		ContentType:     params.ContentType,
		UnreadOnly:      params.UnreadOnly,
		ReadOnly:        params.ReadOnly,
		StarredOnly:     params.StarredOnly,
		HasThumbnail:    params.HasThumbnail,
		IncludeMuted:    params.IncludeMuted,
		MutedOnly:       params.MutedOnly,
		FoldedOnly:      params.FoldedOnly,
		PublishedBefore: params.PublishedBefore,
		PublishedAfter:  params.PublishedAfter,
		IncludeFolded:   params.IncludeFolded,
		BeforeID:        params.BeforeID,
		AfterID:         params.AfterID,
		Order:           params.Order,
		Limit:           limit,
		Offset:          params.Offset,
		ContentTruncate: contentTruncate,
	}

	entries, err := s.entries.List(ctx, filter)
	if err != nil {
		logger.Error("entry list failed", "module", "service", "action", "list", "resource", "entry", "result", "failed", "error", err)
		return nil, err
	}
	entries = s.applyRankPipeline(ctx, entries)
	logger.Debug("entry list", "module", "service", "action", "list", "resource", "entry", "result", "ok", "count", len(entries))
	return entries, nil
}

// applyRankPipeline 跑 rank 阶段：插件按权重调整条目顺序。无编排器 / 未表态时原样返回（零回归）。
func (s *entryService) applyRankPipeline(ctx context.Context, entries []model.Entry) []model.Entry {
	if s.pipeline == nil || len(entries) == 0 {
		return entries
	}
	return s.pipeline.RankEntries(ctx, model.Feed{}, entries)
}

// Count 返回与 List 同口径的命中总条数（忽略分页参数）。
// 视图走内存求值：扫描上限同为 viewScanLimit，因此最多数到这些候选里的命中数。
func (s *entryService) Count(ctx context.Context, params EntryListParams) (int, error) {
	if params.ViewID != nil {
		viewParams := params
		viewParams.Offset = 0
		viewParams.Limit = viewScanLimit
		entries, err := s.listByView(ctx, *params.ViewID, viewParams, viewScanLimit)
		if err != nil {
			return 0, err
		}
		return len(entries), nil
	}
	filter := repository.EntryListFilter{
		FeedID:          params.FeedID,
		FolderID:        params.FolderID,
		ContentType:     params.ContentType,
		UnreadOnly:      params.UnreadOnly,
		ReadOnly:        params.ReadOnly,
		StarredOnly:     params.StarredOnly,
		HasThumbnail:    params.HasThumbnail,
		IncludeMuted:    params.IncludeMuted,
		MutedOnly:       params.MutedOnly,
		FoldedOnly:      params.FoldedOnly,
		PublishedBefore: params.PublishedBefore,
		PublishedAfter:  params.PublishedAfter,
		IncludeFolded:   params.IncludeFolded,
		BeforeID:        params.BeforeID,
		AfterID:         params.AfterID,
	}
	total, err := s.entries.Count(ctx, filter)
	if err != nil {
		logger.Error("entry count failed", "module", "service", "action", "count", "resource", "entry", "result", "failed", "error", err)
		return 0, err
	}
	return total, nil
}

func (s *entryService) ListIDs(ctx context.Context, params EntryListParams) ([]int64, error) {
	if params.ViewID != nil {
		return nil, fmt.Errorf("%w: ListIDs 不支持保存筛选视图", ErrInvalid)
	}
	filter := repository.EntryListFilter{
		FeedID:          params.FeedID,
		FolderID:        params.FolderID,
		ContentType:     params.ContentType,
		UnreadOnly:      params.UnreadOnly,
		ReadOnly:        params.ReadOnly,
		StarredOnly:     params.StarredOnly,
		HasThumbnail:    params.HasThumbnail,
		IncludeMuted:    params.IncludeMuted,
		MutedOnly:       params.MutedOnly,
		FoldedOnly:      params.FoldedOnly,
		PublishedBefore: params.PublishedBefore,
		PublishedAfter:  params.PublishedAfter,
		IncludeFolded:   params.IncludeFolded,
		BeforeID:        params.BeforeID,
		AfterID:         params.AfterID,
	}
	ids, err := s.entries.ListIDs(ctx, filter)
	if err != nil {
		logger.Error("entry list ids failed", "module", "service", "action", "list", "resource", "entry", "result", "failed", "error", err)
		return nil, err
	}
	if ids == nil {
		return []int64{}, nil
	}
	return ids, nil
}

// viewScanLimit 视图最多回看这么多条再在内存里按条件筛（避免为「一个视图」改造成 SQL 条件翻译）。
// 视图本来就是「最近这些内容」的阅读入口，配未读/星标等胶囊足够收窄。
const viewScanLimit = 1000

// listByView 按「保存筛选视图」取条目：作用域 + 条件与规则引擎用的是同一套求值函数（不会两套语义）。
//
// 分页口径：作用域内先取最近 viewScanLimit 条，在内存里按条件筛完再按 offset/limit 切片。
// handler 仍然按「多要一条判断 hasMore」的惯例调用 —— 这里的 limit 已经是 limit+1。
func (s *entryService) listByView(ctx context.Context, viewID int64, params EntryListParams, limit int) ([]model.Entry, error) {
	view, err := s.filters.GetByID(ctx, viewID)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, err
	}
	if view.Kind != model.FilterKindView {
		return nil, ErrNotFound
	}

	// 视图的作用域覆盖列表里的 feedId/folderId；其余筛选参数继续生效。
	// 条件求值必须用全文（ContentTruncate=0）：用截断正文会漏掉「关键词落在 2000 字之后」的条目，
	// 表现为角标 N 条、点进去/子项却少很多（用户 2026-11-23：83 vs 11，实测 72 条正文关键词在 4500~18000 字处）。
	// 全口径统一为「全文匹配」——与 CountViewMatches、Preview、ListViewMatchedFeeds 一致。
	scope := repository.EntryListFilter{
		ContentType:     params.ContentType,
		UnreadOnly:      params.UnreadOnly,
		StarredOnly:     params.StarredOnly,
		HasThumbnail:    params.HasThumbnail,
		IncludeMuted:    params.IncludeMuted,
		MutedOnly:       params.MutedOnly,
		FoldedOnly:      params.FoldedOnly,
		Limit:           viewScanLimit,
		ContentTruncate: 0,
	}
	applyScopeToEntryFilter(&scope, view.ScopeType, view.ScopeID, view.ScopeIDs, view.ScopeView, s.plugins)

	candidates, err := s.entries.List(ctx, scope)
	if err != nil {
		logger.Error("entry list by view failed", "module", "service", "action", "list", "resource", "entry", "result", "failed", "view_id", viewID, "error", err)
		return nil, err
	}

	feedByID, folderNames, err := s.viewContext(ctx)
	if err != nil {
		return nil, err
	}

	now := time.Now()
	qualityMap := loadEntryQualityMap(ctx, s.aiQuality, candidates)
	matched := make([]model.Entry, 0, limit)
	skipped := 0
	for _, entry := range candidates {
		feed, ok := feedByID[entry.FeedID]
		if !ok {
			continue
		}
		if !scopeMatchesFilter(view, feed, s.plugins) {
			continue
		}
		entryCtx := buildEntryContext(entry, feed, folderNames, qualityMap)
		// 视图不执行动作，AI 条件自然也不该在浏览列表时花钱：这里不注入判定函数（判不成 = 不命中）
		if !MatchConditions(entryCtx, view.Conditions, now, nil) {
			continue
		}
		// 时间范围筛选（PublishedBefore）：视图路径在内存里兜底同口径过滤，published_at 缺失的条目保留。
		if params.PublishedBefore != nil && entry.PublishedAt != nil && !entry.PublishedAt.Before(*params.PublishedBefore) {
			continue
		}
		if skipped < params.Offset {
			skipped++
			continue
		}
		matched = append(matched, entry)
		if len(matched) >= limit {
			break
		}
	}

	logger.Debug("entry list by view", "module", "service", "action", "list", "resource", "entry", "result", "ok",
		"view_id", viewID, "scanned", len(candidates), "matched", len(matched))
	return matched, nil
}

// ListViewMatchedFeeds 按「保存筛选视图」聚合当前命中的订阅（侧栏「智能文件夹」展开用）。
//
// 求值完全复用 listByView 的同一套函数（ScopeMatches / buildEntryContext / MatchConditions），
// 保证「展开看到的订阅列表」与「点进去看到的条目」语义一致：没命中内容的订阅不出现。
// count 是该订阅在视图内的全体命中数（与 listByView 同一口径，不随「只看未读」等临时胶囊变化）。
// 不分页 —— 这是聚合全部命中的订阅，不是翻页。返回按 count 降序、再按 feedTitle 升序（并列再按 feedId，保证稳定）。
func (s *entryService) ListViewMatchedFeeds(ctx context.Context, viewID int64, contentType *string) ([]ViewMatchedFeed, error) {
	view, err := s.filters.GetByID(ctx, viewID)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return nil, ErrNotFound
		}
		return nil, err
	}
	if view.Kind != model.FilterKindView {
		return nil, ErrNotFound
	}

	// 视图的作用域覆盖候选条目；contentType 收窄类型，其余筛选口径为零值（默认隐藏被静音的条目）。
	// 与 listByView / CountViewMatches / Preview 同口径：全文求值（ContentTruncate=0），
	// 否则正文关键词落在截断点之后的条目会从子项里消失，和角标对不上（用户 2026-11-23）。
	// 子项角标和侧栏文件夹/订阅一致，显示「未读条数」：只统计未读命中。
	scope := repository.EntryListFilter{
		ContentType:     contentType,
		Limit:           viewScanLimit,
		UnreadOnly:      true,
		ContentTruncate: 0,
	}
	applyScopeToEntryFilter(&scope, view.ScopeType, view.ScopeID, view.ScopeIDs, view.ScopeView, s.plugins)

	candidates, err := s.entries.List(ctx, scope)
	if err != nil {
		logger.Error("entry list view matched feeds failed", "module", "service", "action", "list", "resource", "entry", "result", "failed", "view_id", viewID, "error", err)
		return nil, err
	}

	feedByID, folderNames, err := s.viewContext(ctx)
	if err != nil {
		return nil, err
	}

	now := time.Now()
	qualityMap := loadEntryQualityMap(ctx, s.aiQuality, candidates)
	counts := make(map[int64]int)
	titles := make(map[int64]string)
	for _, entry := range candidates {
		feed, ok := feedByID[entry.FeedID]
		if !ok {
			continue
		}
		if !scopeMatchesFilter(view, feed, s.plugins) {
			continue
		}
		entryCtx := buildEntryContext(entry, feed, folderNames, qualityMap)
		// 视图不执行动作，AI 条件自然也不该在浏览时花钱：这里不注入判定函数（判不成 = 不命中）。
		if !MatchConditions(entryCtx, view.Conditions, now, nil) {
			continue
		}
		counts[feed.ID]++
		if _, seen := titles[feed.ID]; !seen {
			titles[feed.ID] = feed.Title
		}
	}

	feeds := make([]ViewMatchedFeed, 0, len(counts))
	for feedID, count := range counts {
		feeds = append(feeds, ViewMatchedFeed{FeedID: feedID, FeedTitle: titles[feedID], Count: count})
	}
	sort.Slice(feeds, func(i, j int) bool {
		if feeds[i].Count != feeds[j].Count {
			return feeds[i].Count > feeds[j].Count
		}
		if feeds[i].FeedTitle != feeds[j].FeedTitle {
			return feeds[i].FeedTitle < feeds[j].FeedTitle
		}
		return feeds[i].FeedID < feeds[j].FeedID
	})

	logger.Debug("entry list view matched feeds", "module", "service", "action", "list", "resource", "entry", "result", "ok",
		"view_id", viewID, "scanned", len(candidates), "feeds", len(feeds))
	return feeds, nil
}

// viewContext 视图求值要用订阅元数据与分类名（与规则引擎共用同一份上下文构造）。
func (s *entryService) viewContext(ctx context.Context) (map[int64]model.Feed, map[int64]string, error) {
	feeds, err := s.feeds.List(ctx, nil)
	if err != nil {
		return nil, nil, err
	}
	feedByID := make(map[int64]model.Feed, len(feeds))
	for _, feed := range feeds {
		feedByID[feed.ID] = feed
	}

	folderNames := make(map[int64]string)
	if s.folders != nil {
		if folders, err := s.folders.List(ctx); err == nil {
			for _, folder := range folders {
				folderNames[folder.ID] = folder.Name
			}
		}
	}
	return feedByID, folderNames, nil
}

func (s *entryService) GetByIDs(ctx context.Context, ids []int64) ([]model.Entry, error) {
	entries, err := s.entries.GetByIDs(ctx, ids)
	if err != nil {
		logger.Error("entries get by ids failed", "module", "service", "action", "fetch", "resource", "entry", "result", "failed", "error", err)
		return nil, err
	}
	if entries == nil {
		return []model.Entry{}, nil
	}
	return entries, nil
}

func (s *entryService) GetByID(ctx context.Context, id int64) (model.Entry, error) {
	entry, err := s.entries.GetByID(ctx, id)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return model.Entry{}, ErrNotFound
		}
		return model.Entry{}, err
	}
	logger.Debug("entry get", "module", "service", "action", "fetch", "resource", "entry", "result", "ok", "entry_id", id)
	return s.runEntryProcessors(ctx, entry), nil
}

// Unmute 取消单条条目的静音：清掉规则写的 muted/filter_id，并让它回到未读流里。
// syncReadAction / syncStarAction 同步源回写动作名（与 sdk/plugin/sync.go 的常量一致）。
func syncReadAction(read bool) string {
	if read {
		return plugin.SyncActionRead
	}
	return plugin.SyncActionUnread
}

func syncStarAction(starred bool) string {
	if starred {
		return plugin.SyncActionStar
	}
	return plugin.SyncActionUnstar
}

func (s *entryService) Unmute(ctx context.Context, id int64) error {
	entry, err := s.entries.GetByID(ctx, id)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return ErrNotFound
		}
		return err
	}
	if !entry.Muted {
		return nil
	}
	if _, err := s.entries.ResetFilterState(ctx, []int64{id}, true); err != nil {
		logger.Error("entry unmute failed", "module", "service", "action", "update", "resource", "entry", "result", "failed", "entry_id", id, "error", err)
		return err
	}
	if s.syncOutbox != nil {
		s.syncOutbox.EnqueueEntryAction(ctx, id, plugin.SyncActionUnread)
	}
	logger.Info("entry unmuted", "module", "service", "action", "update", "resource", "entry", "result", "ok", "entry_id", id)
	return nil
}

func (s *entryService) MarkAsRead(ctx context.Context, id int64, read bool) error {
	// Check entry exists
	entry, err := s.entries.GetByID(ctx, id)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return ErrNotFound
		}
		return err
	}

	if err := s.entries.UpdateReadStatus(ctx, id, read); err != nil {
		logger.Error("entry update read failed", "module", "service", "action", "update", "resource", "entry", "result", "failed", "entry_id", id, "read", read, "error", err)
		return err
	}
	if s.syncOutbox != nil {
		s.syncOutbox.EnqueueEntryAction(ctx, id, syncReadAction(read))
	}
	publishEntryStateEvent(read, plugin.EventEntryRead, plugin.EventEntryUnread, []int64{id}, entry.FeedID, 0, false)
	logger.Info("entry read updated", "module", "service", "action", "update", "resource", "entry", "result", "ok", "entry_id", id, "read", read)
	return nil
}

func (s *entryService) MarkManyAsRead(ctx context.Context, ids []int64, read bool) error {
	if len(ids) == 0 {
		return nil
	}

	if err := s.entries.UpdateManyReadStatus(ctx, ids, read); err != nil {
		logger.Error("entries update read failed", "module", "service", "action", "update", "resource", "entry", "result", "failed", "count", len(ids), "read", read, "error", err)
		return err
	}
	if s.syncOutbox != nil {
		s.syncOutbox.EnqueueEntriesAction(ctx, ids, syncReadAction(read))
	}
	publishEntryStateEvent(read, plugin.EventEntryRead, plugin.EventEntryUnread, ids, 0, 0, false)
	logger.Info("entries read updated", "module", "service", "action", "update", "resource", "entry", "result", "ok", "count", len(ids), "read", read)
	return nil
}

// MarkAllAsReadScoped 按当前列表筛选口径把未读标已读：
//   - 保存筛选视图：复用 listByView 的作用域 + 条件求值（与列表/计数同口径），只标命中的未读；
//   - 星标 / 已静音等：按 EntryListFilter 走同口径 SQL（星标视图包含静音条目，与列表一致）。
func (s *entryService) MarkAllAsReadScoped(ctx context.Context, params EntryListParams) error {
	if params.FeedID != nil {
		if _, err := s.feeds.GetByID(ctx, *params.FeedID); err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				return ErrNotFound
			}
			return err
		}
	}
	if params.FolderID != nil {
		if _, err := s.folders.GetByID(ctx, *params.FolderID); err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				return ErrNotFound
			}
			return err
		}
	}

	if params.ViewID != nil {
		viewParams := params
		viewParams.UnreadOnly = true
		viewParams.Offset = 0
		entries, err := s.listByView(ctx, *params.ViewID, viewParams, viewScanLimit)
		if err != nil {
			logger.Error("entries mark all read scoped view failed", "module", "service", "action", "update", "resource", "entry", "result", "failed", "view_id", *params.ViewID, "error", err)
			return err
		}
		ids := make([]int64, 0, len(entries))
		for _, e := range entries {
			if !e.Read {
				ids = append(ids, e.ID)
			}
		}
		if err := s.MarkManyAsRead(ctx, ids, true); err != nil {
			return err
		}
		logger.Info("entries marked read scoped", "module", "service", "action", "update", "resource", "entry", "result", "ok", "view_id", *params.ViewID, "count", len(ids))
		return nil
	}

	// 推荐视图混合全部内容类型：星标 / 已静音筛选不能落到 feeds.type='recommended'（没有这种源）。
	contentType := params.ContentType
	if contentType != nil && *contentType == "recommended" {
		contentType = nil
	}
	filter := repository.EntryListFilter{
		FeedID:          params.FeedID,
		FolderID:        params.FolderID,
		ContentType:     contentType,
		UnreadOnly:      true,
		StarredOnly:     params.StarredOnly,
		MutedOnly:       params.MutedOnly,
		IncludeMuted:    params.StarredOnly || params.MutedOnly,
		PublishedBefore: params.PublishedBefore,
	}
	if s.syncOutbox != nil {
		// 必须在本地置已读之前入队：SQL 以 entries.read = 0 为前提圈定本次真正被标掉的条目。
		s.syncOutbox.EnqueueReadForScope(ctx, filter)
	}
	if err := s.entries.MarkAllAsReadScoped(ctx, filter); err != nil {
		logger.Error("entries mark all read scoped failed", "module", "service", "action", "update", "resource", "entry", "result", "failed", "starred_only", params.StarredOnly, "muted_only", params.MutedOnly, "error", err)
		return err
	}
	publishEntryStateEvent(true, plugin.EventEntryRead, plugin.EventEntryUnread, nil, int64PtrValue(params.FeedID), int64PtrValue(params.FolderID), true)
	logger.Info("entries marked read scoped", "module", "service", "action", "update", "resource", "entry", "result", "ok", "starred_only", params.StarredOnly, "muted_only", params.MutedOnly)
	return nil
}

func (s *entryService) MarkAllAsRead(ctx context.Context, feedID *int64, folderID *int64, contentType *string) error {
	// Validate feedID exists if provided
	if feedID != nil {
		_, err := s.feeds.GetByID(ctx, *feedID)
		if err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				return ErrNotFound
			}
			return err
		}
	}

	// Validate folderID exists if provided
	if folderID != nil {
		_, err := s.folders.GetByID(ctx, *folderID)
		if err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				return ErrNotFound
			}
			return err
		}
	}

	var feedIDValue any
	if feedID != nil {
		feedIDValue = *feedID
	}
	var folderIDValue any
	if folderID != nil {
		folderIDValue = *folderID
	}
	var contentTypeValue any
	if contentType != nil {
		contentTypeValue = *contentType
	}

	if s.syncOutbox != nil {
		// 与 EntryRepository.MarkAllAsRead 同口径：推荐视图走 7 天窗，其它范围不排除静音/折叠条目。
		if contentType != nil && *contentType == "recommended" {
			recommended := "recommended"
			s.syncOutbox.EnqueueReadForScope(ctx, repository.EntryListFilter{
				FeedID:      feedID,
				FolderID:    folderID,
				ContentType: &recommended,
				UnreadOnly:  true,
			})
		} else {
			s.syncOutbox.EnqueueReadForScope(ctx, repository.EntryListFilter{
				FeedID:        feedID,
				FolderID:      folderID,
				ContentType:   contentType,
				UnreadOnly:    true,
				IncludeMuted:  true,
				IncludeFolded: true,
			})
		}
	}
	if err := s.entries.MarkAllAsRead(ctx, feedID, folderID, contentType); err != nil {
		logger.Error("entries mark all read failed", "module", "service", "action", "update", "resource", "entry", "result", "failed", "feed_id", feedIDValue, "folder_id", folderIDValue, "content_type", contentTypeValue, "error", err)
		return err
	}
	publishEntryStateEvent(true, plugin.EventEntryRead, plugin.EventEntryUnread, nil, int64PtrValue(feedID), int64PtrValue(folderID), true)
	logger.Info("entries marked read", "module", "service", "action", "update", "resource", "entry", "result", "ok", "feed_id", feedIDValue, "folder_id", folderIDValue, "content_type", contentTypeValue)
	return nil
}

func (s *entryService) GetUnreadCounts(ctx context.Context) (map[int64]int, error) {
	counts, err := s.entries.GetAllUnreadCounts(ctx)
	if err != nil {
		logger.Error("entry unread counts failed", "module", "service", "action", "list", "resource", "entry", "result", "failed", "error", err)
		return nil, err
	}

	result := make(map[int64]int)
	for _, uc := range counts {
		result[uc.FeedID] = uc.Count
	}

	return result, nil
}

func (s *entryService) MarkManyAsStarred(ctx context.Context, ids []int64, starred bool) error {
	if len(ids) == 0 {
		return nil
	}
	if err := s.entries.UpdateManyStarredStatus(ctx, ids, starred); err != nil {
		logger.Error("entries update starred failed", "module", "service", "action", "update", "resource", "entry", "result", "failed", "count", len(ids), "starred", starred, "error", err)
		return err
	}
	if s.syncOutbox != nil {
		s.syncOutbox.EnqueueEntriesAction(ctx, ids, syncStarAction(starred))
	}
	logger.Info("entries starred updated", "module", "service", "action", "update", "resource", "entry", "result", "ok", "count", len(ids), "starred", starred)
	return nil
}

func (s *entryService) MarkAsStarred(ctx context.Context, id int64, starred bool) error {
	// Check entry exists
	_, err := s.entries.GetByID(ctx, id)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return ErrNotFound
		}
		return err
	}

	if err := s.entries.UpdateStarredStatus(ctx, id, starred); err != nil {
		logger.Error("entry update starred failed", "module", "service", "action", "update", "resource", "entry", "result", "failed", "entry_id", id, "starred", starred, "error", err)
		return err
	}
	if s.syncOutbox != nil {
		s.syncOutbox.EnqueueEntryAction(ctx, id, syncStarAction(starred))
	}
	publishEntryStateEvent(starred, plugin.EventEntryStarred, plugin.EventEntryUnstarred, []int64{id}, 0, 0, false)
	logger.Info("entry starred updated", "module", "service", "action", "update", "resource", "entry", "result", "ok", "entry_id", id, "starred", starred)
	return nil
}

// MarkOpened 记录一次详情打开：同一自然日内重复打开只计一次，跨天再次打开才 +1。
func (s *entryService) MarkOpened(ctx context.Context, id int64) (int, time.Time, error) {
	if _, err := s.entries.GetByID(ctx, id); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return 0, time.Time{}, ErrNotFound
		}
		return 0, time.Time{}, err
	}
	openCount, openedAt, err := s.entries.MarkOpened(ctx, id)
	if err != nil {
		logger.Error("entry mark opened failed", "module", "service", "action", "update", "resource", "entry", "result", "failed", "entry_id", id, "error", err)
		return 0, time.Time{}, err
	}
	return openCount, openedAt, nil
}

// MarkReadComplete 标记读完（同时标已读，幂等）。
func (s *entryService) MarkReadComplete(ctx context.Context, id int64) error {
	if _, err := s.entries.GetByID(ctx, id); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return ErrNotFound
		}
		return err
	}
	if err := s.entries.MarkReadComplete(ctx, id); err != nil {
		logger.Error("entry mark read-completed failed", "module", "service", "action", "update", "resource", "entry", "result", "failed", "entry_id", id, "error", err)
		return err
	}
	if s.syncOutbox != nil {
		s.syncOutbox.EnqueueEntryAction(ctx, id, plugin.SyncActionRead)
	}
	return nil
}

// MarkInterested 置/清「感兴趣」：true 同时标已读并清不感兴趣；false 仅撤销。
func (s *entryService) MarkInterested(ctx context.Context, id int64, value bool) error {
	if _, err := s.entries.GetByID(ctx, id); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return ErrNotFound
		}
		return err
	}
	if err := s.entries.SetInterested(ctx, id, value); err != nil {
		logger.Error("entry mark interested failed", "module", "service", "action", "update", "resource", "entry", "result", "failed", "entry_id", id, "value", value, "error", err)
		return err
	}
	if s.syncOutbox != nil && value {
		// SetInterested(true) 同时把条目标已读：远端状态也要跟上（不做回声，远端只认 read）。
		s.syncOutbox.EnqueueEntryAction(ctx, id, plugin.SyncActionRead)
	}
	return nil
}

// MarkNotInterested 置/清「不感兴趣」：true 同时标已读并清感兴趣；false 仅撤销。
func (s *entryService) MarkNotInterested(ctx context.Context, id int64, value bool) error {
	if _, err := s.entries.GetByID(ctx, id); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return ErrNotFound
		}
		return err
	}
	if err := s.entries.SetNotInterested(ctx, id, value); err != nil {
		logger.Error("entry mark not-interested failed", "module", "service", "action", "update", "resource", "entry", "result", "failed", "entry_id", id, "value", value, "error", err)
		return err
	}
	if s.syncOutbox != nil && value {
		s.syncOutbox.EnqueueEntryAction(ctx, id, plugin.SyncActionRead)
	}
	return nil
}

// MarkMoreLike 「多看这类」：true 置 more_like=1、已读，清感兴趣/不感兴趣；false 仅撤销 more_like。
func (s *entryService) MarkMoreLike(ctx context.Context, id int64, value bool) (bool, error) {
	if _, err := s.entries.GetByID(ctx, id); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return false, ErrNotFound
		}
		return false, err
	}
	if err := s.entries.SetMoreLike(ctx, id, value); err != nil {
		logger.Error("entry mark more-like failed", "module", "service", "action", "update", "resource", "entry", "result", "failed", "entry_id", id, "error", err)
		return false, err
	}
	if value && s.syncOutbox != nil {
		s.syncOutbox.EnqueueEntryAction(ctx, id, plugin.SyncActionRead)
	}
	return value, nil
}

func (s *entryService) GetStarredCount(ctx context.Context, contentType string) (int, error) {
	var scope *string
	if trimmed := strings.TrimSpace(contentType); trimmed != "" {
		scope = &trimmed
	}
	count, err := s.entries.GetStarredCount(ctx, scope)
	if err != nil {
		logger.Error("entry starred count failed", "module", "service", "action", "list", "resource", "entry", "result", "failed", "error", err)
		return 0, err
	}
	logger.Debug("entry starred count", "module", "service", "action", "list", "resource", "entry", "result", "ok", "count", count)
	return count, nil
}

func (s *entryService) ClearReadabilityCache(ctx context.Context) (int64, error) {
	deleted, err := s.entries.ClearAllReadableContent(ctx)
	if err != nil {
		logger.Error("readability cache clear failed", "module", "service", "action", "clear", "resource", "entry", "result", "failed", "error", err)
		return 0, err
	}
	logger.Info("readability cache cleared", "module", "service", "action", "clear", "resource", "entry", "result", "ok", "count", deleted)
	return deleted, nil
}

func (s *entryService) ClearEntryCache(ctx context.Context) (int64, error) {
	// 1123：清理范围由设置决定。已读保留期 entryDays：0 = 清全部（老行为）；
	// 墓碑保留期 tombDays：0 = 永久保留（不让旧墓碑过期）。
	entryDays := DefaultCacheEntryRetentionDays
	tombDays := DefaultCacheTombstoneRetentionDays
	if s.settings != nil {
		if cs, err := s.settings.GetCacheSettings(ctx); err != nil {
			// 设置读失败不能拖垮清理：回退默认保留期，照常清理。
			logger.Error("read cache settings failed, use defaults", "module", "service", "action", "clear", "resource", "entry", "result", "failed", "error", err)
		} else if cs != nil {
			entryDays = cs.EntryRetentionDays
			tombDays = cs.TombstoneRetentionDays
		}
	}

	now := time.Now()
	var entryBefore, tombstoneBefore *time.Time
	if entryDays > 0 {
		t := now.AddDate(0, 0, -entryDays)
		entryBefore = &t
	}
	if tombDays > 0 {
		t := now.AddDate(0, 0, -tombDays)
		tombstoneBefore = &t
	}

	deleted, err := s.entries.DeleteReadUnstarred(ctx, entryBefore, tombstoneBefore)
	if err != nil {
		logger.Error("entry cache clear failed", "module", "service", "action", "clear", "resource", "entry", "result", "failed", "error", err)
		return 0, err
	}
	// P4-1 级联：被删条目上的条目级插件数据一并清掉（插件级数据不受影响）。
	// 清理是 best-effort：扫库失败不回滚已完成的条目删除，只记日志。
	if s.dataCleaner != nil {
		if orphan, err := s.dataCleaner.DeleteOrphanPluginData(ctx); err != nil {
			logger.Warn("orphan plugin data cleanup failed", "module", "service", "action", "clear", "resource", "plugin_data", "result", "failed", "error", err)
		} else if orphan > 0 {
			logger.Debug("orphan plugin data cleaned", "module", "service", "action", "clear", "resource", "plugin_data", "result", "ok", "count", orphan)
		}
	}
	// 不重置 feeds 的 Conditional GET：本次只清理「已读且未收藏」的条目，
	// 若清空 ETag，下一轮轮询会立刻全量回灌，被删的已读文章会以未读身份重新入库，
	// 既违背「保留已收藏和未读」的预期，也会让列表头部涌入大量条目。
	// 条目本身是硬删（不保留正文），但 DeleteReadUnstarred 会先写入极小的指纹墓碑
	// （entry_tombstones：feed_id + hash + url），之后刷新即使拿到全量 items 也会被
	// CreateOrUpdateSkippingTombstones 挡住，不会把清理过的文章重新插回来。
	logger.Info("entry cache cleared", "module", "service", "action", "clear", "resource", "entry", "result", "ok", "count", deleted)
	return deleted, nil
}

// ListPodcastProgress 全部播客单集收听进度。
func (s *entryService) ListPodcastProgress(ctx context.Context) ([]model.PodcastProgress, error) {
	return s.entries.ListPodcastProgress(ctx)
}

// SavePodcastProgress 写入单集收听进度；负值/NaN 视为无效输入。
func (s *entryService) SavePodcastProgress(ctx context.Context, entryID int64, position, duration float64) error {
	if entryID <= 0 || position < 0 || duration < 0 || position != position || duration != duration {
		return ErrInvalid
	}
	return s.entries.UpsertPodcastProgress(ctx, model.PodcastProgress{
		EntryID:   entryID,
		Position:  position,
		Duration:  duration,
		UpdatedAt: time.Now().UTC(),
	})
}
