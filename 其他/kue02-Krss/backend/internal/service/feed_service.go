//go:generate mockgen -source=$GOFILE -destination=mock/$GOFILE -package=mock
package service

import (
	"bytes"
	"context"
	"database/sql"
	"errors"
	"fmt"
	"io"
	"math"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/mmcdole/gofeed"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/config"
	"krss/backend/internal/hashutil"
	"krss/backend/internal/repository"
	"krss/backend/internal/urlutil"
	"krss/backend/pkg/logger"
	"krss/backend/pkg/network"
	"krss/backend/pkg/sanitizer"
)

const feedTimeout = 30 * time.Second
const maxFeedSummaryPromptReminderLength = 2000

type FeedService interface {
	Add(ctx context.Context, feedURL string, folderID *int64, titleOverride string, feedType string) (model.Feed, error)
	// AddMCP 新建一条 MCP 订阅（16 批）：落一条普通 feed 行（source_type='mcp'），
	// 并**立刻拉一次首批条目** —— 这是本项目两条入库路径里的第二条，不能被绕过。
	AddMCP(ctx context.Context, input MCPFeedAddInput) (model.Feed, error)
	AddWithoutFetch(ctx context.Context, feedURL string, folderID *int64, titleOverride string, feedType string) (model.Feed, bool, error)
	Preview(ctx context.Context, feedURL string) (FeedPreview, error)
	List(ctx context.Context, folderID *int64) ([]model.Feed, error)

	// Update 改标题/文件夹/摘要提示；sortOrder 非 nil 时一并写拖动排序（迁移 39）。
	// 只传 sortOrder（title 为空）时视为「纯拖动排序」：只改 sort_order，
	// 不走「空标题=恢复默认名」（52-3）与移动文件夹的逻辑。
	Update(ctx context.Context, id int64, title string, folderID *int64, summaryPromptReminder *string, sortOrder *int64) (model.Feed, error)
	// UpdateFeed 统一编辑入口（PUT /feeds/:id）：托管订阅先远端后本地，本地 RSS/MCP 沿用原逻辑。
	UpdateFeed(ctx context.Context, input FeedUpdateInput) (model.Feed, error)
	// MoveToFolder 只挪文件夹、不动标题（52-5 自动分组用）。
	// 为什么不复用 Update：Update 的语义是「空标题=恢复默认名」（52-3），
	// 而分组时标题原样保留 —— 走 Update 会白白重抓一次，还可能覆盖用户起的名字。
	MoveToFolder(ctx context.Context, id int64, folderID *int64) (model.Feed, error)
	UpdateType(ctx context.Context, id int64, feedType string) error
	// UpdateURL 改订阅地址（RSSHub 实例换域名等场景）。
	// 目标地址已被别的订阅占用时返回 *FeedURLConflictError（前端据此弹「确认合并」）。
	UpdateURL(ctx context.Context, id int64, feedURL string) (model.Feed, error)
	// MergePreview 预览「把这个订阅换成某个地址」会发生什么：目标是谁、两边各有几条/几条星标
	MergePreview(ctx context.Context, sourceID int64, targetURL string) (FeedMergePreview, error)
	// MergeInto 把 source 订阅并入 target（条目改归属、去重、补分类，然后删掉 source）
	MergeInto(ctx context.Context, sourceID, targetID int64) (FeedMergeResult, error)
	// GetStats 订阅条目统计（编辑订阅弹窗顶部统计条）：最新条目时间、近 28 天日均、过去 4 周曲线。
	// feed 不存在返回 ErrNotFound。
	GetStats(ctx context.Context, id int64) (FeedStats, error)
	// UpdateAIOverrides 单独设置某个订阅的自动翻译/自动摘要/正文打开方式/质量打分。
	// 布尔字段是 TriStateBool，正文打开方式是 TriStateString：不修改 / 清空覆盖（跟随全局）/ 写入具体值。
	UpdateAIOverrides(ctx context.Context, id int64, autoTranslate, autoSummary TriStateBool, articleMode TriStateString, qualityAutoScore TriStateBool) (model.Feed, error)
	// UpdateProxyOverride 单独设置某个订阅的代理覆盖（迁移 26）：跟随上级 / 走代理 / 直连
	UpdateProxyOverride(ctx context.Context, id int64, update ProxyOverrideUpdate) (model.Feed, error)
	// UpdateIconBadgeOverrides 单独设置某个订阅的订阅图标角标覆盖（迁移 91）：nil = 清除覆盖、全部跟随全局。
	UpdateIconBadgeOverrides(ctx context.Context, id int64, overrides *model.FeedIconBadgeOverrides) (model.Feed, error)
	// UpdateMCPConfig 改 MCP 订阅的取数配置（16-14 编辑模式）：连接/工具-资源/参数/映射/分页/标题/文件夹。
	// 只允许 source_type='mcp' 的源；不立刻重拉（向导里预览门禁已经验过），下次刷新按新配置取。
	UpdateMCPConfig(ctx context.Context, id int64, input MCPFeedAddInput) (model.Feed, error)
	Delete(ctx context.Context, id int64) error
	DeleteBatch(ctx context.Context, ids []int64) error
	// WithQualityAutoScorer 装上「入库后自动质量打分」器（issue #12 阶段二）。
	WithQualityAutoScorer(scorer QualityAutoScorer) FeedService
	// WithReadingDecisionScorer 装上「入库后阅读判定」器（阅读判定层 v1 §1.3）。
	WithReadingDecisionScorer(scorer ReadingDecisionScorer) FeedService
	// WithPipeline 装上流水线编排器（P4-5）。
	WithPipeline(runner *PipelineRunner) FeedService
	// WithPluginDataCleaner 装上条目级插件数据清理器（P4-1 级联：合并订阅删掉重复条目后清残留）。
	WithPluginDataCleaner(cleaner PluginDataEntryCleaner) FeedService
	// WithSyncSourceFeedGateway 装上同步源托管订阅写网关（可选；nil = 本地 RSS/MCP 行为不变）。
	WithSyncSourceFeedGateway(gateway SyncSourceFeedGateway) FeedService
}

type FeedPreview struct {
	URL         string
	Title       string
	Description *string
	SiteURL     *string
	ImageURL    *string
	ItemCount   *int
	LastUpdated *string
	// Entries 是订阅前「试看」用的前几条条目（不落库），
	// 用于添加订阅时按所选视图渲染真实效果。
	Entries []model.Entry
	// SuggestedType 根据 feed 内容猜测的内容类型（issue #13）：多数条目带音频 enclosure 时
	// 建议 "podcast"（添加订阅页据此默认选中播客视图）；其余为空，沿用现有选择。
	SuggestedType string
}

// TriStateBool 三态布尔，用于「不修改 / 跟随全局 / 开 / 关」这类订阅级覆盖：
//   - Set=false：保持原值不变（「不修改」）
//   - Set=true 且 Value=nil：清空覆盖（跟随全局）
//   - Set=true 且 Value!=nil：写入具体值
type TriStateBool struct {
	Set   bool
	Value *bool
}

// Keep 表示「不修改」。
func KeepTriState() TriStateBool { return TriStateBool{} }

// SetTriState 表示「写入具体值」。
func SetTriState(v bool) TriStateBool { return TriStateBool{Set: true, Value: &v} }

// ClearTriState 表示「清空覆盖 = 跟随全局」。
func ClearTriState() TriStateBool { return TriStateBool{Set: true, Value: nil} }

// TriStateString 是字符串枚举版三态：不修改 / 清空覆盖（跟随全局）/ 写入具体值。
type TriStateString struct {
	Set   bool
	Value *string
}

// KeepTriStateString 表示「不修改」。
func KeepTriStateString() TriStateString { return TriStateString{} }

// SetTriStateString 表示「写入具体值」。
func SetTriStateString(v string) TriStateString { return TriStateString{Set: true, Value: &v} }

// ClearTriStateString 表示「清空覆盖 = 跟随全局」。
func ClearTriStateString() TriStateString { return TriStateString{Set: true, Value: nil} }

// MCPFeedAddInput 新建 MCP 订阅的入参（建源向导最后一步传进来的那份配置）。
// UpdateMCPConfig 复用它（忽略 FeedType）：编辑模式回填的连接/工具-资源/参数/映射/分页/标题/文件夹。
type MCPFeedAddInput struct {
	ServerID    int64
	Kind        string
	ToolName    string
	ResourceURI string
	Arguments   map[string]any
	Limit       int
	Mapping     model.MCPFieldMapping
	Pagination  *model.MCPPagination
	Tier        string
	KeyLevel    string
	Title       string
	FolderID    *int64
	FeedType    string
}

// FeedUpdateInput 统一编辑订阅（PUT /feeds/:id）的入参。
// URL 为 nil = 不改地址；SyncFields 为 nil = 不改额外字段；非 nil（含空 map）= 回传覆盖。
type FeedUpdateInput struct {
	ID                    int64
	Title                 string
	FolderID              *int64
	SummaryPromptReminder *string
	SortOrder             *int64
	URL                   *string
	SyncFields            map[string]string
}

type feedService struct {
	feeds         repository.FeedRepository
	folders       repository.FolderRepository
	entries       repository.EntryRepository
	icons         IconService
	settings      SettingsService
	clientFactory *network.ClientFactory
	anubis        AnubisSolver
	filters       FilterService
	// mcp 16 批（入向）：可选依赖 —— 不传就建不了 MCP 订阅，RSS 路径完全不受影响。
	mcp MCPService
	// qualityScorer 阶段二：入库后对新条目异步质量打分。可选依赖 —— nil = 不自动打分。
	qualityScorer QualityAutoScorer
	// decisionScorer 阅读判定层 v1：入库后对新条目异步阅读判定。可选依赖 —— nil = 不判定。
	decisionScorer ReadingDecisionScorer
	// pipeline P4-5：入库前流水线编排器（entry.enrich / entry.classify）。可选依赖 —— nil = 不跑。
	pipeline *PipelineRunner
	// dataCleaner 条目删除后清理残留的条目级插件数据（P4-1 级联）；nil = 不清理（老行为）。
	dataCleaner PluginDataEntryCleaner
	// syncFeeds 同步源托管订阅写网关（可选）；nil = 不启用托管订阅路由，本地 RSS/MCP 行为不变。
	syncFeeds SyncSourceFeedGateway
	// embeddingEnqueuer 语义检索（issue #23）：Add / AddMCP 新条目入库后投递向量化队列；nil = 不投递。
	embeddingEnqueuer EntryEmbeddingEnqueuer
}

// NewFeedService 建订阅服务。mcpService 是可选依赖（变参，16 批加进来）——
// 既有调用点与测试一行不用改。
func NewFeedService(feeds repository.FeedRepository, folders repository.FolderRepository, entries repository.EntryRepository, icons IconService, settings SettingsService, clientFactory *network.ClientFactory, anubisSolver AnubisSolver, filters FilterService, mcpService ...MCPService) FeedService {
	svc := &feedService{feeds: feeds, folders: folders, entries: entries, icons: icons, settings: settings, clientFactory: clientFactory, anubis: anubisSolver, filters: filters}
	for _, m := range mcpService {
		svc.mcp = m
	}
	return svc
}

// WithQualityAutoScorer 装上「入库后自动质量打分」器（issue #12 阶段二）。
// builder 形状：既有调用点零改动，nil = 不自动打分。
func (s *feedService) WithEmbeddingEnqueuer(enqueuer EntryEmbeddingEnqueuer) FeedService {
	s.embeddingEnqueuer = enqueuer
	return s
}

func (s *feedService) WithQualityAutoScorer(scorer QualityAutoScorer) FeedService {
	s.qualityScorer = scorer
	return s
}

// WithReadingDecisionScorer 装上「入库后阅读判定」器（阅读判定层 v1 §1.3）。
// builder 形状同 WithQualityAutoScorer：既有调用点零改动，nil = 不判定。
func (s *feedService) WithReadingDecisionScorer(scorer ReadingDecisionScorer) FeedService {
	s.decisionScorer = scorer
	return s
}

// WithPipeline 装上流水线编排器（P4-5：入库前 enrich / classify 阶段）。builder 同 WithQualityAutoScorer。
func (s *feedService) WithPipeline(runner *PipelineRunner) FeedService {
	s.pipeline = runner
	return s
}

// runIngestPipeline 入库前跑 enrich / classify 流水线阶段（P4-5）。插件失败 / panic 由编排器隔离。
func (s *feedService) runIngestPipeline(ctx context.Context, feed model.Feed, entry model.Entry) model.Entry {
	if s.pipeline == nil {
		return entry
	}
	entry = s.pipeline.RunEntry(ctx, plugin.StageEntryEnrich, feed, entry)
	entry = s.pipeline.RunEntry(ctx, plugin.StageEntryClassify, feed, entry)
	return entry
}

// WithPluginDataCleaner 装上条目级插件数据清理器（P4-1 级联：合并订阅删掉重复条目后清残留）。
// builder 形状同其他 With*：既有调用点零改动，nil = 不清理。
func (s *feedService) WithPluginDataCleaner(cleaner PluginDataEntryCleaner) FeedService {
	s.dataCleaner = cleaner
	return s
}

// WithSyncSourceFeedGateway 装上同步源托管订阅写网关；nil = 不启用（本地 RSS/MCP 行为不变）。
func (s *feedService) WithSyncSourceFeedGateway(gateway SyncSourceFeedGateway) FeedService {
	s.syncFeeds = gateway
	return s
}

func (s *feedService) Add(ctx context.Context, feedURL string, folderID *int64, titleOverride string, feedType string) (model.Feed, error) {
	trimmedURL := strings.TrimSpace(feedURL)
	if !isValidURL(trimmedURL) {
		return model.Feed{}, ErrInvalid
	}
	// 同步源托管订阅路由：策略开启时先交插件在远端创建，本地只落 plugin 托管订阅（不抓取）。
	if s.syncFeeds != nil {
		policy, err := s.syncFeeds.AddPolicy(ctx)
		if err != nil {
			return model.Feed{}, err
		}
		if policy.Active {
			return s.addManagedFeed(ctx, trimmedURL, folderID, titleOverride, feedType, policy)
		}
	}
	if existing, err := s.feeds.FindByURL(ctx, trimmedURL); err != nil {
		return model.Feed{}, fmt.Errorf("check feed url: %w", err)
	} else if existing != nil {
		return model.Feed{}, &FeedConflictError{ExistingFeed: *existing}
	}
	if folderID != nil {
		folder, err := s.folders.GetByID(ctx, *folderID)
		if err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				return model.Feed{}, ErrNotFound
			}
			return model.Feed{}, fmt.Errorf("check folder: %w", err)
		}
		if folder.Type != feedType {
			logger.Warn("feed type mismatch with folder type", "module", "service", "action", "create", "resource", "feed", "result", "failed", "folder_id", *folderID, "folder_type", folder.Type, "feed_type", feedType)
			return model.Feed{}, ErrInvalid
		}
	}

	fetched, fetchErr := s.fetchFeed(ctx, trimmedURL)
	if fetchErr != nil {
		logger.Warn("feed fetch failed", "module", "service", "action", "fetch", "resource", "feed", "result", "failed", "host", network.ExtractHost(trimmedURL), "error", fetchErr)
		// Fetch failed, create feed with error message
		// 52-2：抓不通时不再把整条地址当名称，给可读名（主站域名 / 路由尾段）
		finalTitle := strings.TrimSpace(titleOverride)
		if finalTitle == "" {
			finalTitle = fallbackFeedTitle(trimmedURL, "")
		}
		errMsg := fetchErr.Error()
		feed := model.Feed{
			FolderID:     folderID,
			Title:        finalTitle,
			URL:          trimmedURL,
			Type:         feedType,
			ErrorMessage: &errMsg,
		}
		created, err := s.feeds.Create(ctx, feed)
		if err != nil {
			return model.Feed{}, err
		}
		publishFeedEvent(plugin.EventFeedCreated, created)
		return created, nil
	}

	finalTitle := strings.TrimSpace(titleOverride)
	if finalTitle == "" {
		finalTitle = strings.TrimSpace(fetched.title)
	}
	if finalTitle == "" {
		// 52-2：feed 自身没有 title 时同样给可读名，不要退化成整条订阅地址
		finalTitle = fallbackFeedTitle(trimmedURL, fetched.siteURL)
	}

	feed := model.Feed{
		FolderID:     folderID,
		Title:        finalTitle,
		URL:          trimmedURL,
		SiteURL:      optionalString(fetched.siteURL),
		Description:  optionalString(fetched.description),
		Type:         feedType,
		ETag:         optionalString(fetched.etag),
		LastModified: optionalString(fetched.lastModified),
	}

	created, err := s.feeds.Create(ctx, feed)
	if err != nil {
		logger.Error("feed create failed", "module", "service", "action", "create", "resource", "feed", "result", "failed", "host", network.ExtractHost(trimmedURL), "error", err)
		return model.Feed{}, err
	}

	logger.Info("feed created", "module", "service", "action", "create", "resource", "feed", "result", "ok", "feed_id", created.ID, "feed_title", created.Title, "host", network.ExtractHost(created.URL))
	// 先发 feed.created 再发首批条目的 entry.created，保证订阅者收到条目事件时已知道这个订阅。
	publishFeedEvent(plugin.EventFeedCreated, created)

	// 异步补图标：不阻塞新增订阅的返回；稍后由图标队列下载并回填 icon_path。
	if s.icons != nil {
		siteURL := ""
		if created.SiteURL != nil {
			siteURL = *created.SiteURL
		}
		if siteURL == "" {
			siteURL = trimmedURL // Use feed URL as fallback for favicon
		}
		s.icons.EnqueueIconFetch(created.ID, fetched.imageURL, siteURL)
	}

	// Save entries from the fetched feed
	dynamicTime := hasDynamicTime(fetched.items)
	newEntries := make([]model.Entry, 0, len(fetched.items))
	for _, item := range fetched.items {
		entry := itemToEntry(created.ID, item, dynamicTime)
		if entry.URL == nil || *entry.URL == "" {
			continue
		}
		entry = s.runIngestPipeline(ctx, created, entry)
		written, err := s.entries.CreateOrUpdateSkippingTombstones(ctx, entry)
		if err != nil {
			logger.Warn("entry create failed", "module", "service", "action", "create", "resource", "entry", "result", "failed", "feed_id", created.ID, "feed_title", created.Title, "host", network.ExtractHost(*entry.URL), "error", err)
			continue
		}
		if !written {
			// 命中墓碑（清理缓存时删过这篇）：不再当成新条目。
			continue
		}
		newEntries = append(newEntries, entry)
		PluginEventBusFn().Publish(plugin.EventEntryCreated, plugin.EventEntryCreatedPayload{Feed: sanitizeFeedForEvent(created), Entry: entry})
	}

	// 规则引擎挂在入库之后：新订阅的第一批条目也要过一遍
	// （这是本项目仅有的第二条入库路径，另一条在 refresh_service.saveEntries）。
	if len(newEntries) > 0 && s.filters != nil {
		if applied, err := s.filters.ApplyToEntries(ctx, created, newEntries); err != nil {
			logger.Warn("apply filters failed", "module", "service", "action", "apply", "resource", "filter", "result", "failed", "feed_id", created.ID, "error", err)
		} else if applied > 0 {
			logger.Info("filters applied on new entries", "module", "service", "action", "apply", "resource", "filter", "result", "ok", "feed_id", created.ID, "applied", applied)
		}
	}

	// 入库后自动质量打分（issue #12 阶段二）：异步、不阻塞建源主流程，两条入库路径都要接。
	if len(newEntries) > 0 && s.qualityScorer != nil {
		s.qualityScorer.ScoreNewEntriesAsync(ctx, created, newEntries)
	}

	// 入库后阅读判定（阅读判定层 v1 §1.3）：异步、不阻塞建源主流程，两条入库路径都要接。
	if len(newEntries) > 0 && s.decisionScorer != nil {
		s.decisionScorer.ScoreNewEntriesAsync(ctx, created, newEntries)
	}

	// 语义检索（issue #23）：新条目入库后投递向量化队列（异步、失败不影响建源）。
	if len(newEntries) > 0 && s.embeddingEnqueuer != nil {
		s.embeddingEnqueuer.EnqueueEntries(ctx, created.ID, entryHashes(newEntries))
	}

	return created, nil
}

// AddMCP 新建 MCP 订阅（16 批）。与 Add() 的差别只在「怎么取第一批」：
// Add 走 HTTP+gofeed，这里走 MCP 服务；之后的入库 + 规则引擎部分与 Add 完全同构。
func (s *feedService) AddMCP(ctx context.Context, input MCPFeedAddInput) (model.Feed, error) {
	if s.mcp == nil {
		return model.Feed{}, fmt.Errorf("%w: MCP 服务未初始化", ErrInvalid)
	}
	config := model.MCPFeedConfig{
		ServerID:    model.SnowflakeID(input.ServerID),
		Kind:        input.Kind,
		ToolName:    input.ToolName,
		ResourceURI: input.ResourceURI,
		Arguments:   input.Arguments,
		Limit:       input.Limit,
		Mapping:     input.Mapping,
		Pagination:  input.Pagination,
		Tier:        input.Tier,
		KeyLevel:    input.KeyLevel,
	}
	rawConfig, err := BuildMCPFeedConfig(config)
	if err != nil {
		return model.Feed{}, err
	}

	feedURL := MCPFeedURL(config)
	if existing, err := s.feeds.FindByURL(ctx, feedURL); err != nil {
		return model.Feed{}, fmt.Errorf("check mcp feed url: %w", err)
	} else if existing != nil {
		return model.Feed{}, &FeedConflictError{ExistingFeed: *existing}
	}

	feedType := input.FeedType
	if feedType == "" {
		feedType = "article"
	}
	if input.FolderID != nil {
		folder, err := s.folders.GetByID(ctx, *input.FolderID)
		if err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				return model.Feed{}, ErrNotFound
			}
			return model.Feed{}, fmt.Errorf("check folder: %w", err)
		}
		if folder.Type != feedType {
			return model.Feed{}, ErrInvalid
		}
	}

	title := strings.TrimSpace(input.Title)
	if title == "" {
		title = defaultMCPFeedTitle(config)
	}

	created, err := s.feeds.Create(ctx, model.Feed{
		FolderID:   input.FolderID,
		Title:      title,
		URL:        feedURL,
		Type:       feedType,
		SourceType: model.FeedSourceMCP,
		MCPConfig:  &rawConfig,
	})
	if err != nil {
		logger.Error("mcp feed create failed", "module", "service", "action", "create", "resource", "feed", "result", "failed", "mcp_server_id", config.ServerID.Int64(), "error", err)
		return model.Feed{}, err
	}
	logger.Info("mcp feed created", "module", "service", "action", "create", "resource", "feed", "result", "ok",
		"feed_id", created.ID, "feed_title", created.Title, "mcp_server_id", config.ServerID.Int64(), "kind", config.Kind)
	// 先发 feed.created 再发首批条目事件。
	publishFeedEvent(plugin.EventFeedCreated, created)

	// 首批条目：立刻拉一次（这条路径与刷新路径共用 MCPService.FetchFeedItems）。
	// 取数失败不吞：写进该源的 error_message（界面行内红字），订阅行照样建出来。
	result, fetchErr := s.mcp.FetchFeedItems(ctx, created)
	if fetchErr != nil {
		errMsg := fetchErr.Error()
		_ = s.feeds.UpdateErrorMessage(ctx, created.ID, &errMsg)
		created.ErrorMessage = &errMsg
		logger.Warn("mcp feed first fetch failed", "module", "service", "action", "fetch", "resource", "feed", "result", "failed",
			"feed_id", created.ID, "mcp_server_id", config.ServerID.Int64(), "error", fetchErr)
		return created, nil
	}

	newEntries := make([]model.Entry, 0, len(result.Items))
	dynamicTime := hasDynamicTime(result.Items)
	for _, item := range result.Items {
		entry := itemToEntry(created.ID, item, dynamicTime)
		if entry.URL == nil || *entry.URL == "" {
			continue
		}
		entry = s.runIngestPipeline(ctx, created, entry)
		written, err := s.entries.CreateOrUpdateSkippingTombstones(ctx, entry)
		if err != nil {
			logger.Warn("entry create failed", "module", "service", "action", "create", "resource", "entry", "result", "failed", "feed_id", created.ID, "error", err)
			continue
		}
		if !written {
			// 命中墓碑（清理缓存时删过这篇）：不再当成新条目。
			continue
		}
		newEntries = append(newEntries, entry)
		PluginEventBusFn().Publish(plugin.EventEntryCreated, plugin.EventEntryCreatedPayload{Feed: sanitizeFeedForEvent(created), Entry: entry})
	}

	// 规则引擎挂在入库之后（与 Add 同一处）：MCP 订阅的第一批条目也要过一遍
	if len(newEntries) > 0 && s.filters != nil {
		if applied, err := s.filters.ApplyToEntries(ctx, created, newEntries); err != nil {
			logger.Warn("apply filters failed", "module", "service", "action", "apply", "resource", "filter", "result", "failed", "feed_id", created.ID, "error", err)
		} else if applied > 0 {
			logger.Info("filters applied on new entries", "module", "service", "action", "apply", "resource", "filter", "result", "ok", "feed_id", created.ID, "applied", applied)
		}
	}

	// 入库后自动质量打分（issue #12 阶段二）：异步、不阻塞建源主流程，两条入库路径都要接。
	if len(newEntries) > 0 && s.qualityScorer != nil {
		s.qualityScorer.ScoreNewEntriesAsync(ctx, created, newEntries)
	}

	// 入库后阅读判定（阅读判定层 v1 §1.3）：异步、不阻塞建源主流程，两条入库路径都要接。
	if len(newEntries) > 0 && s.decisionScorer != nil {
		s.decisionScorer.ScoreNewEntriesAsync(ctx, created, newEntries)
	}

	// 语义检索（issue #23）：新条目入库后投递向量化队列（异步、失败不影响建源）。
	if len(newEntries) > 0 && s.embeddingEnqueuer != nil {
		s.embeddingEnqueuer.EnqueueEntries(ctx, created.ID, entryHashes(newEntries))
	}

	return created, nil
}

// defaultMCPFeedTitle 没填标题时的默认名：MCP · 工具名（资源则用资源名/uri 尾段）。
func defaultMCPFeedTitle(config model.MCPFeedConfig) string {
	name := config.ToolName
	if config.Kind == "resource" {
		name = config.ResourceURI
		if index := strings.LastIndex(name, "/"); index >= 0 && index+1 < len(name) {
			name = name[index+1:]
		}
	}
	name = strings.TrimSpace(name)
	if name == "" {
		name = "订阅"
	}
	return "MCP · " + name
}

// AddWithoutFetch creates a feed record without fetching content.
// Returns (feed, isNew, error). isNew is true if a new feed was created.
func (s *feedService) AddWithoutFetch(ctx context.Context, feedURL string, folderID *int64, titleOverride string, feedType string) (model.Feed, bool, error) {
	trimmedURL := strings.TrimSpace(feedURL)
	if !isValidURL(trimmedURL) {
		return model.Feed{}, false, ErrInvalid
	}
	if existing, err := s.feeds.FindByURL(ctx, trimmedURL); err != nil {
		return model.Feed{}, false, fmt.Errorf("check feed url: %w", err)
	} else if existing != nil {
		return *existing, false, nil // Feed already exists, not an error
	}
	// 同步源托管订阅路由（OPML 导入同样走插件分支）。
	if s.syncFeeds != nil {
		policy, err := s.syncFeeds.AddPolicy(ctx)
		if err != nil {
			return model.Feed{}, false, err
		}
		if policy.Active {
			created, err := s.addManagedFeed(ctx, trimmedURL, folderID, titleOverride, feedType, policy)
			return created, true, err
		}
	}
	if folderID != nil {
		folder, err := s.folders.GetByID(ctx, *folderID)
		if err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				return model.Feed{}, false, ErrNotFound
			}
			return model.Feed{}, false, fmt.Errorf("check folder: %w", err)
		}
		if folder.Type != feedType {
			logger.Warn("feed type mismatch with folder type", "module", "service", "action", "create", "resource", "feed", "result", "failed", "folder_id", *folderID, "folder_type", folder.Type, "feed_type", feedType)
			return model.Feed{}, false, ErrInvalid
		}
	}

	finalTitle := strings.TrimSpace(titleOverride)
	if finalTitle == "" {
		// 52-2：OPML 导入没带标题时同样给可读名
		finalTitle = fallbackFeedTitle(trimmedURL, "")
	}

	feed := model.Feed{
		FolderID: folderID,
		Title:    finalTitle,
		URL:      trimmedURL,
		Type:     feedType,
	}

	created, err := s.feeds.Create(ctx, feed)
	if err != nil {
		logger.Error("feed create without fetch failed", "module", "service", "action", "create", "resource", "feed", "result", "failed", "host", network.ExtractHost(trimmedURL), "error", err)
		return model.Feed{}, false, err
	}

	logger.Info("feed created without fetch", "module", "service", "action", "create", "resource", "feed", "result", "ok", "feed_id", created.ID, "feed_title", created.Title, "host", network.ExtractHost(created.URL))
	publishFeedEvent(plugin.EventFeedCreated, created)
	return created, true, nil
}

// addManagedFeed 同步源托管订阅新建：先调插件在远端创建，成功后本地落 plugin 源订阅并建立映射。
// 远端失败不残留本地行；映射建立失败 best-effort 删掉刚建的本地订阅。本地不抓取、不拉图标、不入库条目。
func (s *feedService) addManagedFeed(ctx context.Context, trimmedURL string, folderID *int64, titleOverride, feedType string, policy SyncSourceAddPolicy) (model.Feed, error) {
	if policy.UnavailableReason != "" {
		return model.Feed{}, &SyncSourceError{Code: plugin.SyncErrorCodeDisabled, Message: policy.UnavailableReason}
	}
	var folder *model.Folder
	var folderName *string
	if folderID != nil {
		loaded, err := s.folders.GetByID(ctx, *folderID)
		if err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				return model.Feed{}, ErrNotFound
			}
			return model.Feed{}, fmt.Errorf("check folder: %w", err)
		}
		folder = &loaded
		if err := s.syncFeeds.ValidateManagedFolder(ctx, policy.PluginID, folder); err != nil {
			return model.Feed{}, err
		}
		name := folder.Name
		folderName = &name
	}

	if existing, err := s.feeds.FindByURL(ctx, trimmedURL); err != nil {
		return model.Feed{}, fmt.Errorf("check feed url: %w", err)
	} else if existing != nil {
		return model.Feed{}, &FeedConflictError{ExistingFeed: *existing}
	}

	remote, err := s.syncFeeds.CreateRemoteFeed(ctx, policy, plugin.SyncFeedCreateRequest{
		URL:    trimmedURL,
		Title:  strings.TrimSpace(titleOverride),
		Folder: folderName,
	})
	if err != nil {
		return model.Feed{}, err
	}

	title := strings.TrimSpace(remote.Feed.Title)
	if title == "" {
		title = strings.TrimSpace(titleOverride)
	}
	if title == "" {
		title = fallbackFeedTitle(trimmedURL, remote.Feed.SiteURL)
	}
	remoteURL := strings.TrimSpace(remote.Feed.URL)
	if remoteURL == "" {
		remoteURL = trimmedURL
	}
	// 类型跟随所选文件夹：文件夹类型非空时采用 folder.Type，避免订阅在所选文件夹不可见；
	// 未选文件夹或文件夹无类型时退回请求类型，再缺省 article。
	finalType := feedType
	if folder != nil && strings.TrimSpace(folder.Type) != "" {
		finalType = folder.Type
	}
	if finalType == "" {
		finalType = "article"
	}

	created, err := s.feeds.Create(ctx, model.Feed{
		FolderID:    folderID,
		Title:       title,
		URL:         remoteURL,
		SiteURL:     optionalString(remote.Feed.SiteURL),
		Description: optionalString(remote.Feed.Description),
		Type:        finalType,
		SourceType:  model.FeedSourcePlugin,
		SyncFields:  cloneStringMap(remote.Feed.Fields),
	})
	if err != nil {
		logger.Error("managed feed local create failed after remote create", "module", "service", "action", "create", "resource", "feed", "result", "failed", "plugin_id", remote.PluginID, "remote_key", remote.Feed.Key, "remote_url", remoteURL, "error", err)
		return model.Feed{}, err
	}
	if err := s.syncFeeds.LinkManagedFeed(ctx, remote.PluginID, remote.Feed.Key, created.ID); err != nil {
		_ = s.feeds.Delete(ctx, created.ID)
		logger.Warn("managed feed link failed after local create; remote subscription may remain until next reconcile", "module", "service", "action", "create", "resource", "feed", "result", "failed", "feed_id", created.ID, "plugin_id", remote.PluginID, "remote_key", remote.Feed.Key, "error", err)
		return model.Feed{}, err
	}
	logger.Info("managed feed created", "module", "service", "action", "create", "resource", "feed", "result", "ok", "feed_id", created.ID, "feed_title", created.Title, "plugin_id", remote.PluginID)
	publishFeedEvent(plugin.EventFeedCreated, created)
	return created, nil
}

// cloneStringMap 深拷贝额外字段 map（避免共享远端返回的切片/ map 被后续修改影响）。
func cloneStringMap(m map[string]string) map[string]string {
	if m == nil {
		return nil
	}
	out := make(map[string]string, len(m))
	for k, v := range m {
		out[k] = v
	}
	return out
}

// stringMapsEqual 比较两个字段映射（nil 与空 map 等价），用于判断托管订阅请求是否试图改远端字段。
func stringMapsEqual(a, b map[string]string) bool {
	if len(a) != len(b) {
		return false
	}
	for k, v := range a {
		if bv, ok := b[k]; !ok || bv != v {
			return false
		}
	}
	return true
}

// managedFeedUnavailableActionError 在同步源插件停用/不可用时补全动作说明（保留底层动态插件名与错误码）。
func managedFeedUnavailableActionError(err error, action string) error {
	var syncErr *SyncSourceError
	if errors.As(err, &syncErr) {
		return &SyncSourceError{
			Code:    syncErr.Code,
			Message: fmt.Sprintf("%s，%s；请先启用并恢复同步源插件后重试", syncErr.Message, action),
		}
	}
	return err
}

func (s *feedService) Preview(ctx context.Context, feedURL string) (FeedPreview, error) {
	trimmedURL := strings.TrimSpace(feedURL)
	if !isValidURL(trimmedURL) {
		return FeedPreview{}, ErrInvalid
	}

	fetched, err := s.fetchFeed(ctx, trimmedURL)
	if err != nil {
		logger.Warn("feed preview failed", "module", "service", "action", "fetch", "resource", "feed", "result", "failed", "host", network.ExtractHost(trimmedURL), "error", err)
		return FeedPreview{}, err
	}

	logger.Debug("feed preview fetched", "module", "service", "action", "fetch", "resource", "feed", "result", "ok", "host", network.ExtractHost(trimmedURL))

	title := strings.TrimSpace(fetched.title)
	if title == "" {
		// 52-2：预览卡上也别显示整条地址（添加时用户看到的就是这一行）
		title = fallbackFeedTitle(trimmedURL, fetched.siteURL)
	}
	preview := FeedPreview{
		URL:           trimmedURL,
		Title:         title,
		Description:   optionalString(fetched.description),
		SiteURL:       optionalString(fetched.siteURL),
		ImageURL:      optionalString(fetched.imageURL),
		ItemCount:     fetched.itemCount,
		LastUpdated:   optionalString(fetched.lastUpdated),
		Entries:       buildPreviewEntries(fetched.items),
		SuggestedType: suggestFeedType(fetched.items),
	}

	return preview, nil
}

// previewEntryLimit 试看条目数：够看清该视图长什么样即可，不追求完整。
const previewEntryLimit = 4

// buildPreviewEntries 把刚抓到的 feed 条目转成预览用条目（不写库）。
func buildPreviewEntries(items []*gofeed.Item) []model.Entry {
	if len(items) == 0 {
		return nil
	}

	dynamicTime := hasDynamicTime(items)
	limit := len(items)
	if limit > previewEntryLimit {
		limit = previewEntryLimit
	}

	entries := make([]model.Entry, 0, limit)
	for _, item := range items[:limit] {
		entries = append(entries, itemToEntry(0, item, dynamicTime))
	}
	return entries
}

func (s *feedService) List(ctx context.Context, folderID *int64) ([]model.Feed, error) {
	feeds, err := s.feeds.List(ctx, folderID)
	if err != nil {
		logger.Error("feed list failed", "module", "service", "action", "list", "resource", "feed", "result", "failed", "folder_id", folderID, "error", err)
		return nil, err
	}
	return feeds, nil
}

func (s *feedService) UpdateFeed(ctx context.Context, input FeedUpdateInput) (model.Feed, error) {
	feed, err := s.feeds.GetByID(ctx, input.ID)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return model.Feed{}, ErrNotFound
		}
		return model.Feed{}, fmt.Errorf("get feed: %w", err)
	}
	if !feed.IsPluginSource() {
		return s.Update(ctx, input.ID, input.Title, input.FolderID, input.SummaryPromptReminder, input.SortOrder)
	}
	if s.syncFeeds == nil {
		return model.Feed{}, &SyncSourceError{Code: plugin.SyncErrorCodeUpstream, Message: "宿主未接同步源订阅写能力"}
	}
	return s.updateManagedFeed(ctx, feed, input)
}

// updateManagedFeed 托管订阅的统一编辑：先调插件更新远端，成功后才落本地；远端失败本地任何字段都不改。
func (s *feedService) updateManagedFeed(ctx context.Context, feed model.Feed, input FeedUpdateInput) (model.Feed, error) {
	folderUnchanged := folderIDsEqual(feed.FolderID, input.FolderID)
	// 纯拖动排序：只传 sortOrder、不带标题/地址/额外字段/文件夹变更 → 只改本地排序，不触发远端。
	if strings.TrimSpace(input.Title) == "" && input.SortOrder != nil && input.URL == nil && input.SyncFields == nil && folderUnchanged {
		if err := s.feeds.UpdateSortOrder(ctx, feed.ID, *input.SortOrder); err != nil {
			logger.Error("feed sort order update failed", "module", "service", "action", "update", "resource", "feed", "result", "failed", "feed_id", feed.ID, "error", err)
			return model.Feed{}, err
		}
		return s.feeds.GetByID(ctx, feed.ID)
	}

	// 通用插件生命周期：同步源插件停用/不可用时不再向远端写入。
	// 仅本地字段（摘要提示、排序等）可更新；请求若试图改标题/URL/文件夹/同步字段则返回清晰 409。
	if err := s.syncFeeds.ManagedFeedUnavailableError(ctx, feed.ID); err != nil {
		return s.updateManagedFeedLocalOnly(ctx, feed, input, err)
	}

	var folderName *string
	folderChanged := !folderUnchanged
	if input.FolderID != nil {
		folder, err := s.folders.GetByID(ctx, *input.FolderID)
		if err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				return model.Feed{}, ErrNotFound
			}
			return model.Feed{}, fmt.Errorf("check folder: %w", err)
		}
		pluginID, err := s.syncFeeds.ManagedPluginID(ctx, feed.ID)
		if err != nil {
			return model.Feed{}, err
		}
		if err := s.syncFeeds.ValidateManagedFolder(ctx, pluginID, &folder); err != nil {
			return model.Feed{}, err
		}
		name := folder.Name
		folderName = &name
	} else if folderChanged {
		// 移到根目录：显式空串，是否支持由插件决定并回显错误。
		root := ""
		folderName = &root
	}

	var remoteURL *string
	if input.URL != nil {
		trimmed := strings.TrimSpace(*input.URL)
		parsed, perr := url.Parse(trimmed)
		if perr != nil || parsed.Host == "" || (parsed.Scheme != "http" && parsed.Scheme != "https") {
			return model.Feed{}, ErrInvalid
		}
		if trimmed != feed.URL {
			existing, err := s.feeds.FindByURL(ctx, trimmed)
			if err != nil {
				return model.Feed{}, fmt.Errorf("find feed by url: %w", err)
			}
			if existing != nil && existing.ID != feed.ID {
				return model.Feed{}, &FeedURLConflictError{Feed: *existing}
			}
			remoteURL = &trimmed
		}
	}

	title := strings.TrimSpace(input.Title)
	req := plugin.SyncFeedUpdateRequest{Title: &title, URL: remoteURL}
	if folderChanged {
		req.Folder = folderName
	}
	if input.SyncFields != nil {
		req.Fields = input.SyncFields
	}

	remote, err := s.syncFeeds.UpdateRemoteFeed(ctx, feed, req)
	if err != nil {
		return model.Feed{}, err
	}

	updated := feed
	if t := strings.TrimSpace(remote.Feed.Title); t != "" {
		updated.Title = t
	}
	if u := strings.TrimSpace(remote.Feed.URL); u != "" {
		updated.URL = u
	}
	if remote.Feed.Fields != nil {
		updated.SyncFields = cloneStringMap(remote.Feed.Fields)
	}
	if remote.Feed.SiteURL != "" {
		updated.SiteURL = optionalString(remote.Feed.SiteURL)
	}
	if remote.Feed.Description != "" {
		updated.Description = optionalString(remote.Feed.Description)
	}
	if remoteFolder := strings.TrimSpace(remote.Feed.Folder); remoteFolder != "" {
		folderID, err := s.resolveManagedFolderID(ctx, remoteFolder)
		if err != nil {
			return model.Feed{}, err
		}
		updated.FolderID = folderID
	} else {
		updated.FolderID = input.FolderID
	}
	if input.SummaryPromptReminder != nil {
		normalized, err := normalizeSummaryPromptReminder(*input.SummaryPromptReminder)
		if err != nil {
			return model.Feed{}, err
		}
		updated.SummaryPromptReminder = normalized
	}
	if _, err := s.feeds.Update(ctx, updated); err != nil {
		logger.Error("managed feed update failed", "module", "service", "action", "update", "resource", "feed", "result", "failed", "feed_id", feed.ID, "error", err)
		return model.Feed{}, err
	}
	if input.SortOrder != nil {
		if err := s.feeds.UpdateSortOrder(ctx, feed.ID, *input.SortOrder); err != nil {
			logger.Error("feed sort order update failed", "module", "service", "action", "update", "resource", "feed", "result", "failed", "feed_id", feed.ID, "error", err)
			return model.Feed{}, err
		}
	}
	saved, err := s.feeds.GetByID(ctx, feed.ID)
	if err == nil {
		publishFeedEvent(plugin.EventFeedUpdated, saved)
	}
	return saved, err
}

// updateManagedFeedLocalOnly 插件不可用时只允许更新本地字段；远端字段有变更则明确拒绝，避免半写。
func (s *feedService) updateManagedFeedLocalOnly(ctx context.Context, feed model.Feed, input FeedUpdateInput, unavailableErr error) (model.Feed, error) {
	titleChanged := strings.TrimSpace(input.Title) != strings.TrimSpace(feed.Title)
	urlChanged := input.URL != nil && strings.TrimSpace(*input.URL) != feed.URL
	folderChanged := !folderIDsEqual(feed.FolderID, input.FolderID)
	fieldsChanged := input.SyncFields != nil && !stringMapsEqual(input.SyncFields, feed.SyncFields)
	if titleChanged || urlChanged || folderChanged || fieldsChanged {
		return model.Feed{}, managedFeedUnavailableActionError(unavailableErr, "当前无法修改标题、订阅地址、文件夹或同步字段")
	}

	updated := feed
	if input.SummaryPromptReminder != nil {
		normalized, err := normalizeSummaryPromptReminder(*input.SummaryPromptReminder)
		if err != nil {
			return model.Feed{}, err
		}
		updated.SummaryPromptReminder = normalized
	}
	if _, err := s.feeds.Update(ctx, updated); err != nil {
		logger.Error("managed feed local-only update failed", "module", "service", "action", "update", "resource", "feed", "result", "failed", "feed_id", feed.ID, "error", err)
		return model.Feed{}, err
	}
	if input.SortOrder != nil {
		if err := s.feeds.UpdateSortOrder(ctx, feed.ID, *input.SortOrder); err != nil {
			logger.Error("feed sort order update failed", "module", "service", "action", "update", "resource", "feed", "result", "failed", "feed_id", feed.ID, "error", err)
			return model.Feed{}, err
		}
	}
	saved, err := s.feeds.GetByID(ctx, feed.ID)
	if err == nil {
		publishFeedEvent(plugin.EventFeedUpdated, saved)
	}
	return saved, err
}

// resolveManagedFolderID 按远端分类名解析本地顶层文件夹；不存在则按 article 建一个。
func (s *feedService) resolveManagedFolderID(ctx context.Context, name string) (*int64, error) {
	trimmed := strings.TrimSpace(name)
	if trimmed == "" {
		return nil, nil
	}
	folder, err := s.folders.FindByName(ctx, trimmed, nil)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return nil, err
	}
	if folder != nil {
		id := folder.ID
		return &id, nil
	}
	created, err := s.folders.Create(ctx, trimmed, nil, "article")
	if err != nil {
		return nil, fmt.Errorf("创建文件夹 %q 失败: %w", trimmed, err)
	}
	id := created.ID
	return &id, nil
}

func folderIDsEqual(a, b *int64) bool {
	if a == nil && b == nil {
		return true
	}
	if a == nil || b == nil {
		return false
	}
	return *a == *b
}

func (s *feedService) Update(ctx context.Context, id int64, title string, folderID *int64, summaryPromptReminder *string, sortOrder *int64) (model.Feed, error) {
	feed, err := s.feeds.GetByID(ctx, id)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return model.Feed{}, ErrNotFound
		}
		return model.Feed{}, fmt.Errorf("get feed: %w", err)
	}
	// 托管订阅不允许绕过网关直接改标题/文件夹：统一走 UpdateFeed（先远端后本地）。
	if feed.IsPluginSource() && s.syncFeeds != nil {
		return s.UpdateFeed(ctx, FeedUpdateInput{ID: id, Title: title, FolderID: folderID, SummaryPromptReminder: summaryPromptReminder, SortOrder: sortOrder})
	}

	// 纯拖动排序：前端只传 sortOrder、不带 title。只改 sort_order，
	// 不能走下面「空标题=恢复默认名」的重抓逻辑，也不动文件夹。
	if strings.TrimSpace(title) == "" && sortOrder != nil {
		if err := s.feeds.UpdateSortOrder(ctx, id, *sortOrder); err != nil {
			logger.Error("feed sort order update failed", "module", "service", "action", "update", "resource", "feed", "result", "failed", "feed_id", id, "error", err)
			return model.Feed{}, err
		}
		logger.Info("feed sort order updated", "module", "service", "action", "update", "resource", "feed", "result", "ok", "feed_id", id, "sort_order", *sortOrder)
		return s.feeds.GetByID(ctx, id)
	}

	// 52-3：名称清空 = 恢复默认名称（用户拍板：重新抓一次取 feed 标题，抓不到退域名）。
	trimmedTitle := strings.TrimSpace(title)
	if trimmedTitle == "" {
		trimmedTitle = s.defaultTitleFor(ctx, feed)
	}

	var normalizedReminder *string
	if summaryPromptReminder != nil {
		normalizedReminder, err = normalizeSummaryPromptReminder(*summaryPromptReminder)
		if err != nil {
			return model.Feed{}, err
		}
	}

	// Check if folder is actually changing (value comparison, not pointer comparison)
	folderChanged := false
	if folderID == nil && feed.FolderID != nil {
		folderChanged = true // moving from folder to no folder
	} else if folderID != nil && feed.FolderID == nil {
		folderChanged = true // moving from no folder to folder
	} else if folderID != nil && feed.FolderID != nil && *folderID != *feed.FolderID {
		folderChanged = true // moving from one folder to another
	}

	if folderID != nil && folderChanged {
		folder, err := s.folders.GetByID(ctx, *folderID)
		if err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				return model.Feed{}, ErrNotFound
			}
			return model.Feed{}, fmt.Errorf("check folder: %w", err)
		}
		if folder.Type != feed.Type {
			logger.Warn("feed type mismatch with folder type", "module", "service", "action", "update", "resource", "feed", "result", "failed", "feed_id", id, "folder_id", *folderID, "folder_type", folder.Type, "feed_type", feed.Type)
			return model.Feed{}, ErrInvalid
		}
	}
	feed.Title = trimmedTitle
	feed.FolderID = folderID
	if summaryPromptReminder != nil {
		feed.SummaryPromptReminder = normalizedReminder
	}

	updated, err := s.feeds.Update(ctx, feed)
	if err != nil {
		logger.Error("feed update failed", "module", "service", "action", "update", "resource", "feed", "result", "failed", "feed_id", id, "error", err)
		return model.Feed{}, err
	}
	if sortOrder != nil {
		if err := s.feeds.UpdateSortOrder(ctx, id, *sortOrder); err != nil {
			logger.Error("feed sort order update failed", "module", "service", "action", "update", "resource", "feed", "result", "failed", "feed_id", id, "error", err)
			return model.Feed{}, err
		}
		updated.SortOrder = int(*sortOrder)
	}
	logger.Info("feed updated", "module", "service", "action", "update", "resource", "feed", "result", "ok", "feed_id", updated.ID, "feed_title", updated.Title)
	publishFeedEvent(plugin.EventFeedUpdated, updated)
	return updated, nil
}

func (s *feedService) MoveToFolder(ctx context.Context, id int64, folderID *int64) (model.Feed, error) {
	feed, err := s.feeds.GetByID(ctx, id)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return model.Feed{}, ErrNotFound
		}
		return model.Feed{}, fmt.Errorf("get feed: %w", err)
	}
	if feed.IsPluginSource() && s.syncFeeds != nil {
		if err := s.syncFeeds.ManagedFeedUnavailableError(ctx, id); err != nil {
			return model.Feed{}, managedFeedUnavailableActionError(err, "无法移动订阅所属文件夹")
		}
	}

	var folder *model.Folder
	if folderID != nil {
		loaded, err := s.folders.GetByID(ctx, *folderID)
		if err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				return model.Feed{}, ErrNotFound
			}
			return model.Feed{}, fmt.Errorf("check folder: %w", err)
		}
		folder = &loaded
	}

	if feed.IsPluginSource() {
		if s.syncFeeds == nil {
			return model.Feed{}, &SyncSourceError{Code: plugin.SyncErrorCodeUpstream, Message: "宿主未接同步源订阅写能力"}
		}
		var folderName *string
		if folder != nil {
			pluginID, err := s.syncFeeds.ManagedPluginID(ctx, id)
			if err != nil {
				return model.Feed{}, err
			}
			if err := s.syncFeeds.ValidateManagedFolder(ctx, pluginID, folder); err != nil {
				return model.Feed{}, err
			}
			name := folder.Name
			folderName = &name
		} else {
			root := ""
			folderName = &root
		}
		remote, err := s.syncFeeds.UpdateRemoteFeed(ctx, feed, plugin.SyncFeedUpdateRequest{Folder: folderName})
		if err != nil {
			return model.Feed{}, err
		}
		targetID := folderID
		if remoteFolder := strings.TrimSpace(remote.Feed.Folder); remoteFolder != "" {
			targetID, err = s.resolveManagedFolderID(ctx, remoteFolder)
			if err != nil {
				return model.Feed{}, err
			}
		}
		feed.FolderID = targetID
		updated, err := s.feeds.Update(ctx, feed)
		if err != nil {
			logger.Error("managed feed move failed", "module", "service", "action", "move", "resource", "feed", "result", "failed", "feed_id", id, "error", err)
			return model.Feed{}, err
		}
		logger.Info("managed feed moved", "module", "service", "action", "move", "resource", "feed", "result", "ok", "feed_id", updated.ID, "folder_id", targetID)
		publishFeedEvent(plugin.EventFeedUpdated, updated)
		return updated, nil
	}

	if folder != nil && folder.Type != feed.Type {
		logger.Warn("feed type mismatch with folder type", "module", "service", "action", "move", "resource", "feed", "result", "failed", "feed_id", id, "folder_id", *folderID, "folder_type", folder.Type, "feed_type", feed.Type)
		return model.Feed{}, ErrInvalid
	}
	feed.FolderID = folderID
	updated, err := s.feeds.Update(ctx, feed)
	if err != nil {
		logger.Error("feed move failed", "module", "service", "action", "move", "resource", "feed", "result", "failed", "feed_id", id, "error", err)
		return model.Feed{}, err
	}
	logger.Info("feed moved", "module", "service", "action", "move", "resource", "feed", "result", "ok", "feed_id", updated.ID, "folder_id", folderID)
	publishFeedEvent(plugin.EventFeedUpdated, updated)
	return updated, nil
}

// defaultTitleFor 这条订阅的「默认名称」（52-3：用户把名称清空时用它）。
// RSS 源按拍板口径**重新抓一次**取 feed 自带标题（慢 1~3 秒，准）；抓不到或 feed 没标题
// 退可读域名名。MCP 源没有 HTTP 可抓，用它自己的默认名（`MCP · 工具名`）。
// 任何分支都不会返回空 —— 空标题会把订阅行渲染成空白。
func (s *feedService) defaultTitleFor(ctx context.Context, feed model.Feed) string {
	if feed.IsMCP() {
		if config, err := ParseMCPFeedConfig(feed.MCPConfig); err == nil {
			if title := defaultMCPFeedTitle(config); title != "" {
				return title
			}
		}
		return fallbackFeedTitle(feed.URL, stringOrEmpty(feed.SiteURL))
	}

	if isValidURL(feed.URL) {
		if fetched, fetchErr := s.fetchFeed(ctx, feed.URL); fetchErr == nil {
			if title := strings.TrimSpace(fetched.title); title != "" {
				return title
			}
			return fallbackFeedTitle(feed.URL, fetched.siteURL)
		}
	}

	// 抓不通（或地址不合法）：库里已有的 site_url 优先，再退订阅地址域名
	if title := fallbackFeedTitle(feed.URL, stringOrEmpty(feed.SiteURL)); title != "" {
		return title
	}
	if current := strings.TrimSpace(feed.Title); current != "" {
		return current
	}
	return "订阅"
}

// UpdateProxyOverride 写订阅级代理覆盖（迁移 26）。
// mode：nil = 跟随文件夹链 → 全局；proxy = 走代理；direct = 直连。
// config：nil = 用全局那套代理；有值 = 这一条单独指定（密码传掩码时沿用库里那份）。
func (s *feedService) UpdateProxyOverride(ctx context.Context, id int64, update ProxyOverrideUpdate) (model.Feed, error) {
	feed, err := s.feeds.GetByID(ctx, id)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return model.Feed{}, ErrNotFound
		}
		return model.Feed{}, fmt.Errorf("get feed: %w", err)
	}

	update = normalizeProxyOverrideUpdate(update, feed.ProxyConfig)
	mode, cfg := update.Apply(feed.ProxyMode, feed.ProxyConfig)
	if err := s.feeds.UpdateProxyOverride(ctx, id, mode, cfg); err != nil {
		logger.Error("feed proxy override update failed", "module", "service", "action", "update", "resource", "proxy", "result", "failed", "feed_id", id, "error", err)
		return model.Feed{}, err
	}

	feed.ProxyMode = mode
	feed.ProxyConfig = cfg
	// 只记「档位 + 有没有单独指定」：地址与密码一律不进日志
	logger.Info("feed proxy override updated", "module", "service", "action", "update", "resource", "proxy", "result", "ok", "feed_id", id, "mode", ProxyModeToString(mode), "custom_config", cfg.Usable())
	publishFeedEvent(plugin.EventFeedUpdated, feed)
	return feed, nil
}

// UpdateIconBadgeOverrides 写订阅级「订阅图标角标」覆盖（迁移 91）；只写本地列，不触发远端同步/重抓。
func (s *feedService) UpdateIconBadgeOverrides(ctx context.Context, id int64, overrides *model.FeedIconBadgeOverrides) (model.Feed, error) {
	feed, err := s.feeds.GetByID(ctx, id)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return model.Feed{}, ErrNotFound
		}
		return model.Feed{}, fmt.Errorf("get feed: %w", err)
	}
	normalized := overrides.Normalize()
	if err := s.feeds.UpdateIconBadgeOverrides(ctx, id, normalized); err != nil {
		logger.Error("feed icon badge overrides update failed", "module", "service", "action", "update", "resource", "feed_badge_overrides", "result", "failed", "feed_id", id, "error", err)
		return model.Feed{}, err
	}
	feed.IconBadgeOverrides = normalized
	return feed, nil
}

// UpdateMCPConfig 改 MCP 订阅的取数配置（16-14 编辑模式）。
// 只允许 source_type='mcp' 的源（RSS 源调这个接口直接 400）；连接不存在也 400。
// 标题/文件夹语义与 Update 一致；mcp_config 整体替换（BuildMCPFeedConfig 同一套钳制）。
func (s *feedService) UpdateMCPConfig(ctx context.Context, id int64, input MCPFeedAddInput) (model.Feed, error) {
	feed, err := s.feeds.GetByID(ctx, id)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return model.Feed{}, ErrNotFound
		}
		return model.Feed{}, fmt.Errorf("get feed: %w", err)
	}
	if !feed.IsMCP() {
		return model.Feed{}, fmt.Errorf("%w: 只有 MCP 订阅能改取数配置", ErrInvalid)
	}
	if s.mcp == nil {
		return model.Feed{}, fmt.Errorf("%w: MCP 服务未初始化", ErrInvalid)
	}
	if _, err := s.mcp.GetServer(ctx, input.ServerID); err != nil {
		return model.Feed{}, fmt.Errorf("%w: MCP 连接不存在", ErrInvalid)
	}
	config := model.MCPFeedConfig{
		ServerID:    model.SnowflakeID(input.ServerID),
		Kind:        input.Kind,
		ToolName:    input.ToolName,
		ResourceURI: input.ResourceURI,
		Arguments:   input.Arguments,
		Limit:       input.Limit,
		Mapping:     input.Mapping,
		Pagination:  input.Pagination,
		Tier:        input.Tier,
		KeyLevel:    input.KeyLevel,
	}
	rawConfig, err := BuildMCPFeedConfig(config)
	if err != nil {
		return model.Feed{}, err
	}

	trimmedTitle := strings.TrimSpace(input.Title)
	if trimmedTitle == "" {
		return model.Feed{}, ErrInvalid
	}
	if input.FolderID != nil {
		folder, err := s.folders.GetByID(ctx, *input.FolderID)
		if err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				return model.Feed{}, ErrNotFound
			}
			return model.Feed{}, fmt.Errorf("check folder: %w", err)
		}
		if folder.Type != feed.Type {
			return model.Feed{}, ErrInvalid
		}
	}

	feed.Title = trimmedTitle
	feed.FolderID = input.FolderID
	feed.MCPConfig = &rawConfig
	updated, err := s.feeds.Update(ctx, feed)
	if err != nil {
		logger.Error("mcp feed config update failed", "module", "service", "action", "update", "resource", "feed", "result", "failed", "feed_id", id, "error", err)
		return model.Feed{}, err
	}
	logger.Info("mcp feed config updated", "module", "service", "action", "update", "resource", "feed", "result", "ok",
		"feed_id", updated.ID, "mcp_server_id", config.ServerID.Int64(), "kind", config.Kind)
	publishFeedEvent(plugin.EventFeedUpdated, updated)
	return updated, nil
}

// UpdateAIOverrides 覆盖单个订阅的自动翻译/自动摘要/正文打开方式/质量打分三态覆盖。
// 每个字段都是三态：不修改（保持原值）/ 清空覆盖（跟随全局）/ 写入具体值。
// articleMode: reader=阅读模式，rss=显示原文，site=原文网站；同时同步旧 reader_mode 列。
func (s *feedService) UpdateAIOverrides(ctx context.Context, id int64, autoTranslate, autoSummary TriStateBool, articleMode TriStateString, qualityAutoScore TriStateBool) (model.Feed, error) {
	feed, err := s.feeds.GetByID(ctx, id)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return model.Feed{}, ErrNotFound
		}
		return model.Feed{}, fmt.Errorf("get feed: %w", err)
	}

	if autoTranslate.Set {
		feed.AutoTranslate = autoTranslate.Value
	}
	if autoSummary.Set {
		feed.AutoSummary = autoSummary.Value
	}
	if articleMode.Set {
		if articleMode.Value == nil {
			feed.ArticleMode = nil
			feed.ReaderMode = nil
		} else {
			mode := strings.TrimSpace(*articleMode.Value)
			if !model.IsValidArticleMode(mode) {
				return model.Feed{}, ErrInvalid
			}
			feed.ArticleMode = &mode
			legacy := mode == model.ArticleModeReader
			feed.ReaderMode = &legacy
		}
	}
	if qualityAutoScore.Set {
		feed.QualityAutoScore = qualityAutoScore.Value
	}

	updated, err := s.feeds.Update(ctx, feed)
	if err != nil {
		logger.Error("feed ai overrides update failed", "module", "service", "action", "update", "resource", "feed", "result", "failed", "feed_id", id, "error", err)
		return model.Feed{}, err
	}
	logger.Info("feed ai overrides updated", "module", "service", "action", "update", "resource", "feed", "result", "ok", "feed_id", updated.ID)
	publishFeedEvent(plugin.EventFeedUpdated, updated)
	return updated, nil
}

// UpdateURL 改订阅地址：只换地址，不动标题/文件夹；下次刷新即走新地址。
func (s *feedService) UpdateURL(ctx context.Context, id int64, feedURL string) (model.Feed, error) {
	trimmed := strings.TrimSpace(feedURL)
	parsed, err := url.Parse(trimmed)
	if err != nil || parsed.Host == "" || (parsed.Scheme != "http" && parsed.Scheme != "https") {
		return model.Feed{}, ErrInvalid
	}

	feed, err := s.feeds.GetByID(ctx, id)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return model.Feed{}, ErrNotFound
		}
		return model.Feed{}, fmt.Errorf("get feed: %w", err)
	}
	if feed.IsPluginSource() {
		if s.syncFeeds == nil {
			return model.Feed{}, &SyncSourceError{Code: plugin.SyncErrorCodeUpstream, Message: "宿主未接同步源订阅写能力"}
		}
		if feed.URL == trimmed {
			return feed, nil
		}
		if err := s.syncFeeds.ManagedFeedUnavailableError(ctx, id); err != nil {
			return model.Feed{}, managedFeedUnavailableActionError(err, "无法修改订阅地址")
		}
		existing, err := s.feeds.FindByURL(ctx, trimmed)
		if err != nil {
			return model.Feed{}, fmt.Errorf("find feed by url: %w", err)
		}
		if existing != nil && existing.ID != id {
			return model.Feed{}, &FeedURLConflictError{Feed: *existing}
		}
		remote, err := s.syncFeeds.UpdateRemoteFeed(ctx, feed, plugin.SyncFeedUpdateRequest{URL: &trimmed})
		if err != nil {
			return model.Feed{}, err
		}
		if u := strings.TrimSpace(remote.Feed.URL); u != "" {
			feed.URL = u
		} else {
			feed.URL = trimmed
		}
		updated, err := s.feeds.Update(ctx, feed)
		if err != nil {
			logger.Error("managed feed url update failed", "module", "service", "action", "update", "resource", "feed", "result", "failed", "feed_id", id, "error", err)
			return model.Feed{}, err
		}
		logger.Info("managed feed url updated", "module", "service", "action", "update", "resource", "feed", "result", "ok", "feed_id", updated.ID)
		publishFeedEvent(plugin.EventFeedUpdated, updated)
		return updated, nil
	}
	if feed.URL == trimmed {
		return feed, nil
	}

	// RSSHub 换实例后可能和另一个订阅撞成同一个地址：这时不能默默写下去（会变成两个同源订阅），
	// 交给上层弹「确认合并」（用户 2026-09-17 要求）。
	existing, err := s.feeds.FindByURL(ctx, trimmed)
	if err != nil {
		return model.Feed{}, fmt.Errorf("find feed by url: %w", err)
	}
	if existing != nil && existing.ID != id {
		return model.Feed{}, &FeedURLConflictError{Feed: *existing}
	}

	feed.URL = trimmed
	updated, err := s.feeds.Update(ctx, feed)
	if err != nil {
		logger.Error("feed url update failed", "module", "service", "action", "update", "resource", "feed", "result", "failed", "feed_id", id, "error", err)
		return model.Feed{}, err
	}
	logger.Info("feed url updated", "module", "service", "action", "update", "resource", "feed", "result", "ok", "feed_id", updated.ID)
	publishFeedEvent(plugin.EventFeedUpdated, updated)
	return updated, nil
}

func normalizeSummaryPromptReminder(raw string) (*string, error) {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return nil, nil
	}
	if utf8.RuneCountInString(trimmed) > maxFeedSummaryPromptReminderLength {
		return nil, ErrInvalid
	}
	return &trimmed, nil
}

func (s *feedService) Delete(ctx context.Context, id int64) error {
	feed, err := s.feeds.GetByID(ctx, id)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return ErrNotFound
		}
		return fmt.Errorf("get feed: %w", err)
	}
	if feed.IsPluginSource() {
		if s.syncFeeds != nil {
			if err := s.syncFeeds.ManagedFeedUnavailableError(ctx, id); err != nil {
				return managedFeedUnavailableActionError(err, "无法删除该订阅")
			}
			// 先删远端；插件停用/未授权/不可达等失败保留本地订阅，不静默丢。
			if err := s.syncFeeds.DeleteRemoteFeed(ctx, feed); err != nil {
				return err
			}
		}
	}
	if err := s.feeds.Delete(ctx, id); err != nil {
		logger.Error("feed delete failed", "module", "service", "action", "delete", "resource", "feed", "result", "failed", "feed_id", id, "error", err)
		return err
	}
	if feed.IsPluginSource() && s.syncFeeds != nil {
		// 级联兜底：显式清掉映射（FK 已级联，这里防孤儿映射）。
		if err := s.syncFeeds.UnlinkManagedFeed(ctx, id); err != nil {
			logger.Warn("managed feed unlink cleanup failed", "module", "service", "action", "delete", "resource", "feed", "feed_id", id, "error", err)
		}
	}
	// P4-1 级联：订阅删除连带级联删掉的条目，其条目级插件数据一并清掉（best-effort）。
	s.cleanupOrphanPluginData(ctx)
	publishFeedEvent(plugin.EventFeedDeleted, feed)
	logger.Info("feed deleted", "module", "service", "action", "delete", "resource", "feed", "result", "ok", "feed_id", id)
	return nil
}

func (s *feedService) UpdateType(ctx context.Context, id int64, feedType string) error {
	feed, err := s.feeds.GetByID(ctx, id)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return ErrNotFound
		}
		return fmt.Errorf("get feed: %w", err)
	}
	if err := s.feeds.UpdateType(ctx, id, feedType); err != nil {
		logger.Error("feed update type failed", "module", "service", "action", "update", "resource", "feed", "result", "failed", "feed_id", id, "type", feedType, "error", err)
		return err
	}
	feed.Type = feedType
	publishFeedEvent(plugin.EventFeedUpdated, feed)
	logger.Info("feed type updated", "module", "service", "action", "update", "resource", "feed", "result", "ok", "feed_id", id, "type", feedType)
	return nil
}

func (s *feedService) DeleteBatch(ctx context.Context, ids []int64) error {
	if len(ids) == 0 {
		return nil
	}
	feeds, err := s.feeds.GetByIDs(ctx, ids)
	if err != nil {
		return fmt.Errorf("get feeds for delete: %w", err)
	}
	// 两阶段：托管订阅先逐个删远端（失败保留本地），成功的连同本地一起删；本地 RSS/MCP 直接进本地批次。
	localIDs := make([]int64, 0, len(feeds))
	var firstRemoteErr error
	for _, feed := range feeds {
		if feed.IsPluginSource() && s.syncFeeds != nil {
			if err := s.syncFeeds.ManagedFeedUnavailableError(ctx, feed.ID); err != nil {
				if firstRemoteErr == nil {
					firstRemoteErr = managedFeedUnavailableActionError(err, "无法删除该订阅")
				}
				continue
			}
			if err := s.syncFeeds.DeleteRemoteFeed(ctx, feed); err != nil {
				if firstRemoteErr == nil {
					firstRemoteErr = err
				}
				continue
			}
		}
		localIDs = append(localIDs, feed.ID)
	}
	// Delete and check affected rows to detect missing IDs
	affected, err := s.feeds.DeleteBatch(ctx, localIDs)
	if err != nil {
		// 远端已删的托管订阅若本地删除失败，远端残留会在下一轮 pull 对账时重新拉回（自愈合），这里记可对账错误。
		logger.Error("feed batch delete failed; remote-managed feeds may already be deleted and will reconcile on next sync", "module", "service", "action", "delete", "resource", "feed", "result", "failed", "count", len(ids), "error", err)
		return err
	}
	if affected != int64(len(localIDs)) {
		logger.Warn("feed batch delete missing", "module", "service", "action", "delete", "resource", "feed", "result", "failed", "count", len(localIDs), "affected", affected)
		return ErrNotFound
	}
	if s.syncFeeds != nil {
		for _, id := range localIDs {
			if err := s.syncFeeds.UnlinkManagedFeed(ctx, id); err != nil {
				logger.Warn("managed feed unlink cleanup failed", "module", "service", "action", "delete", "resource", "feed", "feed_id", id, "error", err)
			}
		}
	}
	// P4-1 级联：批量删除连带级联删掉的条目，其条目级插件数据一并清掉（best-effort）。
	s.cleanupOrphanPluginData(ctx)
	// 只对本地确实删掉的订阅投递 feed.deleted（远端删除失败而保留的那条不算）。
	deletedIDs := make(map[int64]bool, len(localIDs))
	for _, id := range localIDs {
		deletedIDs[id] = true
	}
	for _, feed := range feeds {
		if deletedIDs[feed.ID] {
			publishFeedEvent(plugin.EventFeedDeleted, feed)
		}
	}
	logger.Info("feed batch deleted", "module", "service", "action", "delete", "resource", "feed", "result", "ok", "count", len(localIDs))
	return firstRemoteErr
}

// cleanupOrphanPluginData 清扫已删条目残留的条目级插件数据；清理器未接或扫库失败都不回滚主流程。
func (s *feedService) cleanupOrphanPluginData(ctx context.Context) {
	if s.dataCleaner == nil {
		return
	}
	if orphan, err := s.dataCleaner.DeleteOrphanPluginData(ctx); err != nil {
		logger.Warn("orphan plugin data cleanup failed", "module=service", "action=delete", "resource=plugin_data", "result=failed", "error", err)
	} else if orphan > 0 {
		logger.Debug("orphan plugin data cleaned", "module=service", "action=delete", "resource=plugin_data", "result=ok", "count", orphan)
	}
}

type feedFetch struct {
	title        string
	description  string
	siteURL      string
	imageURL     string
	lastUpdated  string
	itemCount    *int
	etag         string
	lastModified string
	items        []*gofeed.Item
}

func (s *feedService) fetchFeed(ctx context.Context, feedURL string) (feedFetch, error) {
	return s.fetchFeedWithUA(ctx, feedURL, config.DefaultUserAgent, true)
}

func (s *feedService) fetchFeedWithUA(ctx context.Context, feedURL string, userAgent string, allowFallback bool) (feedFetch, error) {
	return s.fetchFeedWithCookie(ctx, feedURL, userAgent, "", allowFallback, 0)
}

func (s *feedService) fetchFeedWithCookie(ctx context.Context, feedURL string, userAgent string, cookie string, allowFallback bool, retryCount int) (feedFetch, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, feedURL, nil)
	if err != nil {
		return feedFetch{}, ErrFeedFetch
	}
	req.Header.Set("User-Agent", userAgent)

	// Add cached Anubis cookie if available
	if cookie == "" {
		host := network.ExtractHost(feedURL)
		if cachedCookie := getCachedAnubisCookie(ctx, s.anubis, host, req.Header); cachedCookie != "" {
			cookie = cachedCookie
		}
	}

	if cookie != "" {
		req.Header.Set("Cookie", cookie)
	}

	httpClient := s.clientFactory.NewHTTPClient(ctx, feedTimeout)
	resp, err := httpClient.Do(req)
	if err != nil {
		logger.Warn("feed preview fetch failed", "module", "service", "action", "fetch", "resource", "feed", "result", "failed", "host", network.ExtractHost(feedURL), "error", err)
		return feedFetch{}, ErrFeedFetch
	}
	defer resp.Body.Close()

	// On HTTP error, try fallback UA if available
	if resp.StatusCode >= http.StatusBadRequest && allowFallback && s.settings != nil {
		fallbackUA := s.settings.GetFallbackUserAgent(ctx)
		if fallbackUA != "" {
			logger.Warn("feed preview retry with fallback ua", "module", "service", "action", "fetch", "resource", "feed", "result", "failed", "host", network.ExtractHost(feedURL), "status_code", resp.StatusCode)
			return s.fetchFeedWithCookie(ctx, feedURL, fallbackUA, cookie, false, retryCount)
		}
	}

	if resp.StatusCode >= http.StatusBadRequest {
		logger.Error("feed preview http error", "module", "service", "action", "fetch", "resource", "feed", "result", "failed", "host", network.ExtractHost(feedURL), "status_code", resp.StatusCode)
		return feedFetch{}, ErrFeedFetch
	}

	// Read body into memory for Anubis detection and RSS parsing
	body, err := io.ReadAll(resp.Body)
	if err != nil {
		logger.Warn("feed preview read failed", "module", "service", "action", "fetch", "resource", "feed", "result", "failed", "host", network.ExtractHost(feedURL), "error", err)
		return feedFetch{}, ErrFeedFetch
	}

	// Try to parse as RSS/Atom
	parser := gofeed.NewParser()
	parsed, parseErr := parser.Parse(bytes.NewReader(body))
	if parseErr != nil {
		newCookie, anubisErr := trySolveAnubisChallenge(ctx, s.anubis, body, feedURL, resp.Cookies(), req.Header.Clone(), retryCount)
		switch {
		case anubisErr == nil:
			// Retry with fresh client and same request fingerprint.
			return s.fetchFeedWithFreshClient(ctx, feedURL, userAgent, newCookie, retryCount+1)
		case errors.Is(anubisErr, errAnubisNotPage):
			// Not an Anubis page; keep original parse error handling.
		case errors.Is(anubisErr, errAnubisRejected):
			logger.Warn("feed preview upstream rejected", "module", "service", "action", "fetch", "resource", "feed", "result", "failed", "host", network.ExtractHost(feedURL))
			return feedFetch{}, fmt.Errorf("upstream rejected")
		case errors.Is(anubisErr, errAnubisRetryExceeded):
			logger.Warn("feed preview anubis persists", "module", "service", "action", "fetch", "resource", "feed", "result", "failed", "host", network.ExtractHost(feedURL), "retry_count", retryCount)
			return feedFetch{}, fmt.Errorf("anubis challenge persists after %d retries", retryCount)
		default:
			logger.Warn("feed preview anubis solve failed", "module", "service", "action", "fetch", "resource", "feed", "result", "failed", "host", network.ExtractHost(feedURL), "error", anubisErr)
			return feedFetch{}, ErrFeedFetch
		}
		logger.Error("feed preview parse failed", "module", "service", "action", "fetch", "resource", "feed", "result", "failed", "host", network.ExtractHost(feedURL), "error", parseErr)
		return feedFetch{}, ErrFeedFetch

	}

	title := strings.TrimSpace(parsed.Title)
	description := strings.TrimSpace(parsed.Description)
	siteURL := strings.TrimSpace(parsed.Link)
	imageURL := ""
	if parsed.Image != nil {
		imageURL = strings.TrimSpace(parsed.Image.URL)
	}
	lastUpdated := ""
	if parsed.UpdatedParsed != nil {
		lastUpdated = parsed.UpdatedParsed.UTC().Format(time.RFC3339)
	} else if parsed.PublishedParsed != nil {
		lastUpdated = parsed.PublishedParsed.UTC().Format(time.RFC3339)
	}
	var itemCount *int
	if parsed.Items != nil {
		count := len(parsed.Items)
		itemCount = &count
	}

	etag := strings.TrimSpace(resp.Header.Get("ETag"))
	lastModified := strings.TrimSpace(resp.Header.Get("Last-Modified"))

	return feedFetch{
		title:        title,
		description:  description,
		siteURL:      siteURL,
		imageURL:     imageURL,
		lastUpdated:  lastUpdated,
		itemCount:    itemCount,
		etag:         etag,
		lastModified: lastModified,
		items:        parsed.Items,
	}, nil
}

// fetchFeedWithFreshClient creates a new http.Client to avoid connection reuse after Anubis
func (s *feedService) fetchFeedWithFreshClient(ctx context.Context, feedURL string, userAgent string, cookie string, retryCount int) (feedFetch, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, feedURL, nil)
	if err != nil {
		return feedFetch{}, ErrFeedFetch
	}
	req.Header.Set("User-Agent", userAgent)
	if cookie != "" {
		req.Header.Set("Cookie", cookie)
	}

	// Use fresh client to avoid connection reuse
	freshClient := s.clientFactory.NewHTTPClient(ctx, feedTimeout)
	resp, err := freshClient.Do(req)
	if err != nil {
		logger.Warn("feed preview fetch failed", "module", "service", "action", "fetch", "resource", "feed", "result", "failed", "host", network.ExtractHost(feedURL), "error", err)
		return feedFetch{}, ErrFeedFetch
	}
	defer resp.Body.Close()

	if resp.StatusCode >= http.StatusBadRequest {
		logger.Error("feed preview http error", "module", "service", "action", "fetch", "resource", "feed", "result", "failed", "host", network.ExtractHost(feedURL), "status_code", resp.StatusCode)
		return feedFetch{}, ErrFeedFetch
	}

	body, err := io.ReadAll(resp.Body)
	if err != nil {
		logger.Warn("feed preview read failed", "module", "service", "action", "fetch", "resource", "feed", "result", "failed", "host", network.ExtractHost(feedURL), "error", err)
		return feedFetch{}, ErrFeedFetch
	}

	newCookie, anubisErr := trySolveAnubisChallenge(ctx, s.anubis, body, feedURL, resp.Cookies(), req.Header.Clone(), retryCount)
	switch {
	case anubisErr == nil:
		return s.fetchFeedWithFreshClient(ctx, feedURL, userAgent, newCookie, retryCount+1)
	case errors.Is(anubisErr, errAnubisNotPage):
		// Not an Anubis page; continue normal parsing.
	case errors.Is(anubisErr, errAnubisRejected):
		logger.Warn("feed preview upstream rejected", "module", "service", "action", "fetch", "resource", "feed", "result", "failed", "host", network.ExtractHost(feedURL))
		return feedFetch{}, fmt.Errorf("upstream rejected")
	case errors.Is(anubisErr, errAnubisRetryExceeded):
		logger.Warn("feed preview anubis persists", "module", "service", "action", "fetch", "resource", "feed", "result", "failed", "host", network.ExtractHost(feedURL), "retry_count", retryCount)
		return feedFetch{}, fmt.Errorf("anubis challenge persists after %d retries", retryCount)
	default:
		logger.Warn("feed preview anubis solve failed", "module", "service", "action", "fetch", "resource", "feed", "result", "failed", "host", network.ExtractHost(feedURL), "error", anubisErr)
		return feedFetch{}, ErrFeedFetch
	}

	parser := gofeed.NewParser()
	parsed, parseErr := parser.Parse(bytes.NewReader(body))
	if parseErr != nil {
		logger.Error("feed preview parse failed", "module", "service", "action", "fetch", "resource", "feed", "result", "failed", "host", network.ExtractHost(feedURL), "error", parseErr)
		return feedFetch{}, ErrFeedFetch
	}

	title := strings.TrimSpace(parsed.Title)
	description := strings.TrimSpace(parsed.Description)
	siteURL := strings.TrimSpace(parsed.Link)
	imageURL := ""
	if parsed.Image != nil {
		imageURL = strings.TrimSpace(parsed.Image.URL)
	}
	lastUpdated := ""
	if parsed.UpdatedParsed != nil {
		lastUpdated = parsed.UpdatedParsed.UTC().Format(time.RFC3339)
	} else if parsed.PublishedParsed != nil {
		lastUpdated = parsed.PublishedParsed.UTC().Format(time.RFC3339)
	}
	var itemCount *int
	if parsed.Items != nil {
		count := len(parsed.Items)
		itemCount = &count
	}

	etag := strings.TrimSpace(resp.Header.Get("ETag"))
	lastModified := strings.TrimSpace(resp.Header.Get("Last-Modified"))

	return feedFetch{
		title:        title,
		description:  description,
		siteURL:      siteURL,
		imageURL:     imageURL,
		lastUpdated:  lastUpdated,
		itemCount:    itemCount,
		etag:         etag,
		lastModified: lastModified,
		items:        parsed.Items,
	}, nil
}

// hasDynamicTime checks if all items have the same updated time (dynamic generation)
func hasDynamicTime(items []*gofeed.Item) bool {
	if len(items) < 2 {
		return false
	}
	var firstTime *time.Time
	for _, item := range items {
		if item.UpdatedParsed != nil {
			if firstTime == nil {
				firstTime = item.UpdatedParsed
			} else if !firstTime.Equal(*item.UpdatedParsed) {
				return false
			}
		}
	}
	return firstTime != nil
}

// sanitizeEntryLink 只保留带 host 的 http/https 链接：订阅源可能塞入 javascript:/data: 等危险 scheme，
// 而条目链接会被「原文网站」直接挂进 iframe、也会被外链按钮/新窗口打开。
func sanitizeEntryLink(raw string) string {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return ""
	}
	parsed, err := url.Parse(trimmed)
	if err != nil || parsed.Host == "" {
		return ""
	}
	switch strings.ToLower(parsed.Scheme) {
	case "http", "https":
		return trimmed
	default:
		return ""
	}
}

func itemToEntry(feedID int64, item *gofeed.Item, ignoreDynamicTime bool) model.Entry {
	entry := model.Entry{
		FeedID: feedID,
	}

	var title string
	if item.Title != "" {
		title = strings.TrimSpace(item.Title)
		entry.Title = &title
	}

	if link := sanitizeEntryLink(item.Link); link != "" {
		entry.URL = &link
	}

	// 音频播客（issue #13）：<enclosure type="audio/*"> 落成媒体字段与时长。
	// 有些播客条目只有 enclosure 没有 <link>：用音频地址兜底，否则整条会被下面的
	// 「URL 为空跳过」逻辑丢掉（列表里完全看不到这期节目）。
	if audioURL, audioType := extractAudioEnclosure(item); audioURL != nil {
		entry.EnclosureURL = audioURL
		entry.EnclosureType = audioType
		if entry.URL == nil || *entry.URL == "" {
			if safeAudioURL := sanitizeEntryLink(*audioURL); safeAudioURL != "" {
				entry.URL = &safeAudioURL
			}
		}
	}
	entry.DurationSeconds = extractDurationSeconds(item)
	entry.TranscriptSources = extractTranscriptSources(item)

	content := item.Content
	if content == "" {
		content = item.Description
	}
	content = strings.TrimSpace(content)
	if content != "" {
		entry.Content = &content
	}

	// Extract thumbnail from media tags
	entry.ThumbnailURL = extractThumbnail(item)

	if item.Author != nil && item.Author.Name != "" {
		author := sanitizer.SanitizeAuthor(item.Author.Name)
		if author != "" {
			entry.Author = &author
		}
	}

	entry.PublishedAt = extractPublishedAt(item, ignoreDynamicTime)
	entry.Hash = computeEntryHash(item, title, content)

	return entry
}

func computeEntryHash(item *gofeed.Item, title string, content string) string {
	if guid := strings.TrimSpace(item.GUID); guid != "" {
		return hashToHex(guid)
	}
	if link := strings.TrimSpace(item.Link); link != "" {
		return hashToHex(link)
	}
	return hashToHex(strings.TrimSpace(title) + strings.TrimSpace(content))
}

func hashToHex(input string) string {
	return hashutil.SHA256Hex(input)
}

func extractPublishedAt(item *gofeed.Item, ignoreDynamicTime bool) *time.Time {
	// 1. Try to extract from summary (SEC RSS: "Filed: 2025-12-17")
	if t := extractDateFromSummary(item.Description); t != nil {
		return t
	}

	// 2. Try standard fields
	if item.PublishedParsed != nil {
		t := item.PublishedParsed.UTC()
		return &t
	}
	if !ignoreDynamicTime && item.UpdatedParsed != nil {
		t := item.UpdatedParsed.UTC()
		return &t
	}

	// Fallback to current time when no date is available
	now := time.Now().UTC()
	return &now
}

var filedDateRegex = regexp.MustCompile(`Filed:.*?(\d{4}-\d{2}-\d{2})`)

func extractDateFromSummary(summary string) *time.Time {
	if summary == "" {
		return nil
	}
	matches := filedDateRegex.FindStringSubmatch(summary)
	if len(matches) >= 2 {
		if t, err := time.Parse("2006-01-02", matches[1]); err == nil {
			utc := t.UTC()
			return &utc
		}
	}
	return nil
}

func extractThumbnail(item *gofeed.Item) *string {
	// 1. Check item.Image
	if item.Image != nil && item.Image.URL != "" {
		url := strings.TrimSpace(item.Image.URL)
		return &url
	}

	// 2. Check enclosures for image type
	for _, enc := range item.Enclosures {
		if strings.HasPrefix(enc.Type, "image/") {
			url := strings.TrimSpace(enc.URL)
			if url != "" {
				return &url
			}
		}
	}

	// 3. Check media:content and media:thumbnail
	if media, ok := item.Extensions["media"]; ok {
		// Check media:content
		if content, ok := media["content"]; ok {
			for _, c := range content {
				url := strings.TrimSpace(c.Attrs["url"])
				if url == "" {
					continue
				}
				// Check type attribute
				if typ := c.Attrs["type"]; strings.HasPrefix(typ, "image/") {
					return &url
				}
				// Check medium attribute
				if medium := c.Attrs["medium"]; medium == "image" {
					return &url
				}
			}
		}
		// Check media:thumbnail
		if thumb, ok := media["thumbnail"]; ok {
			for _, t := range thumb {
				url := strings.TrimSpace(t.Attrs["url"])
				if url != "" {
					return &url
				}
			}
		}
	}

	// 4. 正文 HTML 首图兜底：部分订阅（如维基百科每日图片）条目没有 image / enclosure / media
	// 标签，图片只在正文里。落库口径与 itemToEntry 一致：Content 非空用 Content，否则 Description。
	content := strings.TrimSpace(item.Content)
	if content == "" {
		content = strings.TrimSpace(item.Description)
	}
	if content != "" {
		if img := urlutil.ExtractFirstImageHTML(content, item.Link); img != "" {
			return &img
		}
	}

	return nil
}

// extractAudioEnclosure 从条目里找音频 enclosure（issue #13）。
// 依次看：标准 <enclosure>（type=audio/* 或 URL 像音频）、media:content（medium=audio）。
// 返回 (url, mime)；没有音频返回 (nil, nil)。缺 type 时按 URL 后缀补一个。
func extractAudioEnclosure(item *gofeed.Item) (*string, *string) {
	for _, enc := range item.Enclosures {
		if enc == nil {
			continue
		}
		rawURL := strings.TrimSpace(enc.URL)
		if rawURL == "" {
			continue
		}
		typ := strings.ToLower(strings.TrimSpace(enc.Type))
		if strings.HasPrefix(typ, "audio/") {
			if typ == "" {
				typ = "audio/mpeg"
			}
			return &rawURL, &typ
		}
		if isLikelyAudioURL(rawURL) && (typ == "" || strings.HasPrefix(typ, "application/octet-stream")) {
			inferred := guessAudioMime(rawURL)
			return &rawURL, &inferred
		}
	}

	// 一些播客源把音频放在 media:content（medium="audio" 或 type="audio/*"）。
	if media, ok := item.Extensions["media"]; ok {
		if contents, ok := media["content"]; ok {
			for _, c := range contents {
				rawURL := strings.TrimSpace(c.Attrs["url"])
				if rawURL == "" {
					continue
				}
				typ := strings.ToLower(strings.TrimSpace(c.Attrs["type"]))
				medium := strings.ToLower(strings.TrimSpace(c.Attrs["medium"]))
				if strings.HasPrefix(typ, "audio/") || medium == "audio" || isLikelyAudioURL(rawURL) {
					if typ == "" {
						typ = guessAudioMime(rawURL)
					}
					return &rawURL, &typ
				}
			}
		}
	}
	return nil, nil
}

// isLikelyAudioURL 按 URL 路径后缀判断是不是音频文件（忽略 query/fragment）。
func isLikelyAudioURL(rawURL string) bool {
	parsed, err := url.Parse(rawURL)
	if err != nil {
		return false
	}
	path := strings.ToLower(parsed.Path)
	for _, ext := range []string{".mp3", ".m4a", ".aac", ".ogg", ".oga", ".opus", ".wav", ".flac"} {
		if strings.HasSuffix(path, ext) {
			return true
		}
	}
	return false
}

func guessAudioMime(rawURL string) string {
	parsed, err := url.Parse(rawURL)
	if err != nil {
		return "audio/mpeg"
	}
	path := strings.ToLower(parsed.Path)
	switch {
	case strings.HasSuffix(path, ".m4a"), strings.HasSuffix(path, ".aac"):
		return "audio/mp4"
	case strings.HasSuffix(path, ".ogg"), strings.HasSuffix(path, ".oga"):
		return "audio/ogg"
	case strings.HasSuffix(path, ".opus"):
		return "audio/opus"
	case strings.HasSuffix(path, ".wav"):
		return "audio/wav"
	case strings.HasSuffix(path, ".flac"):
		return "audio/flac"
	default:
		return "audio/mpeg"
	}
}

// extractTranscriptSources 提取 RSS <podcast:transcript>（Podcasting 2.0）声明的字幕来源。
// gofeed 把带命名空间的标签放进 Extensions：前缀可能是 podcast，也可能是完整命名空间 URI；
// 只要包含 podcastindex / podcast 就收，避免不同解析器前缀差异。支持 VTT/SRT/JSON，
// 同一条目多格式/多语言全部保留（顺序保持 XML 出现顺序，拉取时再按优先级选）。
func extractTranscriptSources(item *gofeed.Item) []model.PodcastTranscriptSource {
	if item == nil || len(item.Extensions) == 0 {
		return nil
	}
	seen := make(map[string]struct{})
	out := make([]model.PodcastTranscriptSource, 0, 2)
	add := func(attrs map[string]string) {
		rawURL := strings.TrimSpace(attrs["url"])
		if rawURL == "" {
			return
		}
		typ := strings.ToLower(strings.TrimSpace(attrs["type"]))
		if typ == "" {
			typ = inferTranscriptTypeFromURL(rawURL)
		}
		if !isSupportedTranscriptType(typ) {
			return
		}
		if _, ok := seen[rawURL]; ok {
			return
		}
		seen[rawURL] = struct{}{}
		out = append(out, model.PodcastTranscriptSource{
			URL:      rawURL,
			Type:     typ,
			Language: strings.TrimSpace(attrs["language"]),
			Rel:      strings.ToLower(strings.TrimSpace(attrs["rel"])),
		})
	}
	for ns, children := range item.Extensions {
		lns := strings.ToLower(ns)
		if !strings.Contains(lns, "podcast") {
			continue
		}
		for name, exts := range children {
			if strings.ToLower(name) != "transcript" {
				continue
			}
			for _, ext := range exts {
				add(ext.Attrs)
			}
		}
	}
	if len(out) == 0 {
		return nil
	}
	return out
}

func inferTranscriptTypeFromURL(rawURL string) string {
	u, err := url.Parse(rawURL)
	if err != nil {
		return ""
	}
	path := strings.ToLower(u.Path)
	switch {
	case strings.HasSuffix(path, ".vtt"):
		return "text/vtt"
	case strings.HasSuffix(path, ".srt"):
		return "application/srt"
	case strings.HasSuffix(path, ".json"):
		return "application/json"
	default:
		return ""
	}
}

func isSupportedTranscriptType(typ string) bool {
	typ = strings.ToLower(strings.TrimSpace(typ))
	switch {
	case strings.Contains(typ, "vtt"),
		strings.Contains(typ, "srt"),
		strings.Contains(typ, "subrip"),
		strings.Contains(typ, "json"):
		return true
	default:
		return false
	}
}

// extractDurationSeconds 解析 itunes:duration（"HH:MM:SS" / "MM:SS" / 秒数），失败返回 nil。
func extractDurationSeconds(item *gofeed.Item) *int {
	raw := ""
	if item.ITunesExt != nil {
		raw = strings.TrimSpace(item.ITunesExt.Duration)
	}
	if raw == "" {
		if itunes, ok := item.Extensions["itunes"]; ok {
			if durations, ok := itunes["duration"]; ok && len(durations) > 0 {
				raw = strings.TrimSpace(durations[0].Value)
			}
		}
	}
	if raw == "" {
		return nil
	}
	var total float64
	parts := strings.Split(raw, ":")
	if len(parts) > 3 {
		return nil
	}
	for _, part := range parts {
		part = strings.TrimSpace(part)
		if part == "" {
			return nil
		}
		value, err := strconv.ParseFloat(part, 64)
		if err != nil || value < 0 {
			return nil
		}
		total = total*60 + value
	}
	if total < 0 || total > float64(72*3600) {
		return nil
	}
	seconds := int(total + 0.5)
	return &seconds
}

// suggestFeedType 按条目判断这个订阅更像什么类型（issue #13）：
// 多数（>50%）条目带音频 enclosure → "podcast"；否则返回空串（不干预用户选择）。
func suggestFeedType(items []*gofeed.Item) string {
	if len(items) == 0 {
		return ""
	}
	audioCount := 0
	for _, item := range items {
		if audioURL, _ := extractAudioEnclosure(item); audioURL != nil {
			audioCount++
		}
	}
	if audioCount*2 > len(items) {
		return "podcast"
	}
	return ""
}

func optionalString(value string) *string {
	trimmed := strings.TrimSpace(value)
	if trimmed == "" {
		return nil
	}
	return &trimmed
}

func isValidURL(value string) bool {
	parsed, err := url.ParseRequestURI(value)
	if err != nil {
		return false
	}
	if parsed.Scheme != "http" && parsed.Scheme != "https" {
		return false
	}
	return parsed.Host != ""
}

// FeedURLConflictError：改订阅地址时撞上另一个订阅（RSSHub 换链路后两个订阅指向同一地址）。
type FeedURLConflictError struct {
	Feed model.Feed
}

func (e *FeedURLConflictError) Error() string {
	return "feed url already used by another subscription"
}

// FeedStats：订阅条目统计（编辑订阅弹窗顶部统计条）。
// LatestEntryAt 为 nil 表示该订阅没有可解析发布时间的条目（前端显示 —）。
// WeeklyCounts 为过去 4 个 7 天桶的条目数（旧→新，索引 0 最旧、3 本周）。
type FeedStats struct {
	LatestEntryAt *string `json:"latestEntryAt"`
	EntriesPerDay float64 `json:"entriesPerDay"`
	WeeklyCounts  [4]int  `json:"weeklyCounts"`
}

// GetStats 统计订阅条目概况。口径：只看 published_at（未读/已读不计入）；
// 近 28 天日均 = 窗口内条数 / 28，四舍五入保留 1 位小数；feed 不存在返回 ErrNotFound。
func (s *feedService) GetStats(ctx context.Context, id int64) (FeedStats, error) {
	if _, err := s.feeds.GetByID(ctx, id); err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return FeedStats{}, ErrNotFound
		}
		return FeedStats{}, fmt.Errorf("get feed: %w", err)
	}
	snapshot, err := s.feeds.GetStats(ctx, id, time.Now().UTC())
	if err != nil {
		return FeedStats{}, fmt.Errorf("get feed stats: %w", err)
	}
	var latest *string
	if snapshot.LatestEntryAt != nil {
		formatted := snapshot.LatestEntryAt.UTC().Format(time.RFC3339)
		latest = &formatted
	}
	perDay := math.Round((float64(snapshot.RecentCount)/28)*10) / 10
	return FeedStats{
		LatestEntryAt: latest,
		EntriesPerDay: perDay,
		WeeklyCounts:  snapshot.WeeklyCounts,
	}, nil
}

// FeedMergeSide：弹框里一侧的情况
type FeedMergeSide struct {
	ID      int64  `json:"id"`
	Title   string `json:"title"`
	Entries int64  `json:"entries"`
	Starred int64  `json:"starred"`
}

// FeedMergePreview：合并前给用户看的两侧对比
type FeedMergePreview struct {
	Source FeedMergeSide  `json:"source"`
	Target *FeedMergeSide `json:"target"`
}

// FeedMergeResult：合并结果
type FeedMergeResult struct {
	TargetID       int64 `json:"targetId"`
	MovedEntries   int64 `json:"movedEntries"`
	DedupedEntries int64 `json:"dedupedEntries"`
}

// MergePreview 预览合并：目标地址属于哪个订阅、两边各有几条。
func (s *feedService) MergePreview(ctx context.Context, sourceID int64, targetURL string) (FeedMergePreview, error) {
	source, err := s.feeds.GetByID(ctx, sourceID)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return FeedMergePreview{}, ErrNotFound
		}
		return FeedMergePreview{}, fmt.Errorf("get source feed: %w", err)
	}

	sourceEntries, sourceStarred, err := s.entries.FeedEntryStats(ctx, sourceID)
	if err != nil {
		return FeedMergePreview{}, err
	}
	preview := FeedMergePreview{
		Source: FeedMergeSide{
			ID:      source.ID,
			Title:   source.Title,
			Entries: sourceEntries,
			Starred: sourceStarred,
		},
	}

	trimmed := strings.TrimSpace(targetURL)
	if trimmed == "" {
		return preview, nil
	}
	target, err := s.feeds.FindByURL(ctx, trimmed)
	if err != nil {
		return FeedMergePreview{}, fmt.Errorf("find target feed: %w", err)
	}
	if target == nil || target.ID == sourceID {
		return preview, nil
	}

	targetEntries, targetStarred, err := s.entries.FeedEntryStats(ctx, target.ID)
	if err != nil {
		return FeedMergePreview{}, err
	}
	preview.Target = &FeedMergeSide{
		ID:      target.ID,
		Title:   target.Title,
		Entries: targetEntries,
		Starred: targetStarred,
	}
	return preview, nil
}

// MergeInto 把 source 并入 target：**保留目标那条订阅**（用户 2026-09-17 拍板），
// 来源的条目/星标/未读状态随条目一起过去；来源有分类而目标没有时，把分类补上；最后删掉来源。
func (s *feedService) MergeInto(ctx context.Context, sourceID, targetID int64) (FeedMergeResult, error) {
	if sourceID == targetID {
		return FeedMergeResult{}, ErrInvalid
	}
	source, err := s.feeds.GetByID(ctx, sourceID)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return FeedMergeResult{}, ErrNotFound
		}
		return FeedMergeResult{}, fmt.Errorf("get source feed: %w", err)
	}
	target, err := s.feeds.GetByID(ctx, targetID)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return FeedMergeResult{}, ErrNotFound
		}
		return FeedMergeResult{}, fmt.Errorf("get target feed: %w", err)
	}

	moved, deduped, err := s.entries.MoveFeedEntries(ctx, source.ID, target.ID)
	if err != nil {
		return FeedMergeResult{}, err
	}

	// P4-1 级联：被合并删掉的重复条目，其条目级插件数据一并清掉（插件级数据不受影响）。
	// best-effort：扫库失败不回滚已完成的条目迁移，只记日志。
	s.cleanupOrphanPluginData(ctx)

	// 来源有分类、目标没有 → 把分类补过去（目标已有分类就不动，以保留的那条为准）
	carriedOver := target.FolderID == nil && source.FolderID != nil
	if carriedOver {
		target.FolderID = source.FolderID
		if _, err := s.feeds.Update(ctx, target); err != nil {
			return FeedMergeResult{}, fmt.Errorf("carry over folder: %w", err)
		}
	}

	if err := s.feeds.Delete(ctx, source.ID); err != nil {
		return FeedMergeResult{}, fmt.Errorf("delete merged feed: %w", err)
	}
	publishFeedEvent(plugin.EventFeedDeleted, source)
	if carriedOver {
		// 只在目标确实补过分类时发 feed.updated，载荷用已更新的内存快照，不再多查一次库。
		publishFeedEvent(plugin.EventFeedUpdated, target)
	}

	logger.Info("feed merged", "module=service", "action=merge", "resource=feed", "result=ok",
		"source_feed_id", source.ID, "target_feed_id", target.ID,
		"moved_entries", moved, "deduped_entries", deduped)
	return FeedMergeResult{TargetID: target.ID, MovedEntries: moved, DedupedEntries: deduped}, nil
}
