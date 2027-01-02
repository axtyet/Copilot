//go:generate mockgen -source=$GOFILE -destination=mock/$GOFILE -package=mock
package service

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math/rand/v2"
	"net/http"
	"net/url"
	"strings"
	"sync"
	"time"

	"github.com/mmcdole/gofeed"
	"golang.org/x/sync/semaphore"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/config"
	"krss/backend/internal/repository"
	"krss/backend/pkg/logger"
	"krss/backend/pkg/network"
)

// refreshTimeout / maxConcurrentRefresh / maxConcurrentPerHost 是**默认值**，
// 实际取值走 设置 → 高级 的「拉取」四项（每轮刷新开始时读一次，改完下一轮生效）。
// 历史：超时 30s→15s（健康源 1~3s 就回，极少数冷缓存/被限流的源会一路挂到超时，
// 5、6 个这样的源就把整轮拖到 2 分钟）；同主机并发 1→6（自己的 RSSHub 上挂几十个源时，
// 串行等于把最慢几个源的耗时相加：实测 79 源串行 >15min，3 → 25~45s）。
const refreshTimeout = DefaultRefreshTimeoutSeconds * time.Second

const (
	maxConcurrentRefresh = DefaultRefreshConcurrency
	maxConcurrentPerHost = DefaultRefreshPerHostConcurrency
)

// 抓取重试（22-4，用户：「要做重试」）。
// 瞬断（EOF / 超时 / 连接重置）和对端 5xx / 429 是 RSS 抓取的常态（本机日志里 503、
// Client.Timeout 都是成天出现的），失败一次就记一次连续失败太冤 —— 同一个源在同一轮里
// 最多试 fetchMaxAttempts 次，相邻两次之间按 fetchRetryBackoffs 退避。
// 注意：解析失败（parse error）不重试 —— 同一份 body 再解一遍结果一样，重试只是浪费。
const fetchMaxAttempts = 3

var fetchRetryBackoffs = []time.Duration{time.Second, 3 * time.Second}

// 连续失败降频（22-4，用户：「要做连续失败降频」）。
// backoffBase 失败 1 次后等多久再抓，每多连败一次翻一倍，顶到 backoffMax 封顶。
// 5min 起：默认 15min 一轮 ⇒ 连败 1~2 次还每轮都试（瞬断不惩罚），第 3 次起开始跳轮。
const (
	backoffBase = 5 * time.Minute
	backoffMax  = 6 * time.Hour
)

// 定时刷新的自适应降频（迁移 41）：RSS 源连续 no_change_streak 轮「抓到但内容无变化」，
// 有效间隔按 2^streak 指数放大（streak 封顶 maxAdaptiveStreakShift=2，即最多放大到 4 倍），
// 默认全局 15min 时最长 60min；maxAdaptiveInterval=24h 仅在大全局间隔时兜底封顶。
// 之所以收紧到 4 倍：原 16 倍（默认 4h）让安静源真发文后要等 1~4h 才被拉到，延迟明显。
// MCP 源不参与降频，只按连接配置的刷新间隔。
const (
	maxAdaptiveStreakShift = 2
	maxAdaptiveInterval    = 24 * time.Hour
)

// 单源抓取前的随机起始抖动（打散同一瞬间的并发峰值）。
// 仅当整批源较多（>= perFeedJitterMinBatch）时启用，避免小批与测试被拖慢；
// perFeedJitterFn 可注入/可关（测试里设成返回 0 即可）。
var (
	perFeedStartJitterMax = 2 * time.Second
	perFeedJitterMinBatch = 20
	perFeedJitterFn       = func(max time.Duration) time.Duration {
		if max <= 0 {
			return 0
		}
		return time.Duration(rand.Int64N(int64(max) + 1))
	}
)

// backoffForFailCount 连败 n 次后要等多久才允许再抓（n<=0 返回 0）。
func backoffForFailCount(n int) time.Duration {
	if n <= 0 {
		return 0
	}
	backoff := backoffBase
	for i := 1; i < n && backoff < backoffMax; i++ {
		backoff *= 2
		if backoff > backoffMax {
			backoff = backoffMax
		}
	}
	return backoff
}

// shouldBackoffRefresh 这个源这轮要不要跳过（只用于定时刷新；手动刷新永远直接抓）。
func shouldBackoffRefresh(feed model.Feed, now time.Time) bool {
	if feed.RefreshFailCount <= 0 || feed.RefreshLastFailAt == nil {
		return false
	}
	return now.Before(feed.RefreshLastFailAt.Add(backoffForFailCount(feed.RefreshFailCount)))
}

// sleepContext 退避等待：ctx 取消就提前返回 false（调用方直接收手，不记额外失败）。
func sleepContext(ctx context.Context, d time.Duration) bool {
	if d <= 0 {
		return true
	}
	timer := time.NewTimer(d)
	defer timer.Stop()
	select {
	case <-ctx.Done():
		return false
	case <-timer.C:
		return true
	}
}

// fetchRuntimeConfig 一轮刷新用的运行参数快照（来自设置）。
type fetchRuntimeConfig struct {
	Concurrency        int
	PerHostConcurrency int
	Timeout            time.Duration
	// IntervalMinutes 全局刷新间隔（分钟），供到期门（applyIntervalGate）推算各源的有效间隔。
	IntervalMinutes int
}

// defaultFetchRuntime 设置读不到时的兜底（与编译期默认值一致）。
func defaultFetchRuntime() fetchRuntimeConfig {
	return fetchRuntimeConfig{
		Concurrency:        maxConcurrentRefresh,
		PerHostConcurrency: maxConcurrentPerHost,
		Timeout:            refreshTimeout,
		IntervalMinutes:    DefaultRefreshIntervalMinutes,
	}
}

// loadFetchRuntime 从设置读一次运行参数；读失败就用默认值（不因为设置读失败而刷不了）。
func (s *refreshService) loadFetchRuntime(ctx context.Context) fetchRuntimeConfig {
	cfg := defaultFetchRuntime()
	if s.settings == nil {
		return cfg
	}
	fs, err := s.settings.GetFetchSettings(ctx)
	if err != nil || fs == nil {
		if err != nil {
			logger.Warn("load fetch settings failed, using defaults", "module", "service", "action", "get", "resource", "settings", "result", "failed", "error", err)
		}
		return cfg
	}
	if fs.Concurrency > 0 {
		cfg.Concurrency = fs.Concurrency
	}
	if fs.PerHostConcurrency > 0 {
		cfg.PerHostConcurrency = fs.PerHostConcurrency
	}
	if fs.TimeoutSeconds > 0 {
		cfg.Timeout = time.Duration(fs.TimeoutSeconds) * time.Second
	}
	if fs.IntervalMinutes > 0 {
		cfg.IntervalMinutes = fs.IntervalMinutes
	}
	s.mu.Lock()
	s.fetchCfg = cfg
	s.mu.Unlock()
	return cfg
}

// fetchRuntime 取当前运行参数；从没加载过（比如单源刷新入口）就先读一次设置。
func (s *refreshService) fetchRuntime(ctx context.Context) fetchRuntimeConfig {
	s.mu.Lock()
	cfg := s.fetchCfg
	s.mu.Unlock()
	if cfg.Concurrency == 0 || cfg.Timeout == 0 {
		return s.loadFetchRuntime(ctx)
	}
	return cfg
}

// hostRateLimiter manages per-host concurrency and rate limits.
type hostRateLimiter struct {
	mu          sync.Mutex
	semaphores  map[string]*semaphore.Weighted
	lastRequest map[string]time.Time
	getInterval func(host string) time.Duration
	// perHost 同主机并发上限（来自设置，构造时传入）
	perHost int
}

func newHostRateLimiter(getInterval func(host string) time.Duration, perHost int) *hostRateLimiter {
	if perHost <= 0 {
		perHost = maxConcurrentPerHost
	}
	return &hostRateLimiter{
		semaphores:  make(map[string]*semaphore.Weighted),
		lastRequest: make(map[string]time.Time),
		getInterval: getInterval,
		perHost:     perHost,
	}
}

// acquireSemaphore acquires the per-host semaphore to ensure serial execution for the same host.
// This does NOT occupy global concurrency slots, allowing different hosts to queue in parallel.
func (h *hostRateLimiter) acquireSemaphore(ctx context.Context, host string) error {
	h.mu.Lock()
	sem, ok := h.semaphores[host]
	if !ok {
		sem = semaphore.NewWeighted(int64(h.perHost))
		h.semaphores[host] = sem
	}
	h.mu.Unlock()

	return sem.Acquire(ctx, 1)
}

// releaseSemaphore releases the per-host semaphore.
func (h *hostRateLimiter) releaseSemaphore(host string) {
	h.mu.Lock()
	if sem, ok := h.semaphores[host]; ok {
		sem.Release(1)
	}
	h.mu.Unlock()
}

// waitForInterval waits until the configured interval has passed since the last request.
// This should be called AFTER acquiring the per-host semaphore to ensure serial waiting.
func (h *hostRateLimiter) waitForInterval(ctx context.Context, host string, force bool) error {
	if force {
		return nil
	}
	interval := h.getInterval(host)
	if interval <= 0 {
		return nil
	}

	h.mu.Lock()
	lastReq, exists := h.lastRequest[host]
	h.mu.Unlock()

	if exists {
		elapsed := time.Since(lastReq)
		if elapsed < interval {
			waitTime := interval - elapsed
			select {
			case <-ctx.Done():
				return ctx.Err()
			case <-time.After(waitTime):
			}
		}
	}
	return nil
}

// recordRequest records the current time as the last request time for the host.
func (h *hostRateLimiter) recordRequest(host string) {
	h.mu.Lock()
	h.lastRequest[host] = time.Now()
	h.mu.Unlock()
}

// processParsedFeed handles the common logic after successfully parsing a feed.
// It clears error messages, updates ETag/LastModified, saves entries, and fetches icons.
func (s *refreshService) processParsedFeed(ctx context.Context, feed model.Feed, parsed *gofeed.Feed, resp *http.Response) error {
	// Clear error message on successful refresh
	feed.ErrorMessage = nil
	_ = s.feeds.UpdateErrorMessage(ctx, feed.ID, nil)

	// Update feed ETag and LastModified (only update non-empty values)
	newETag := strings.TrimSpace(resp.Header.Get("ETag"))
	newLastModified := strings.TrimSpace(resp.Header.Get("Last-Modified"))
	if newETag != "" || newLastModified != "" {
		if newETag != "" {
			feed.ETag = &newETag
		}
		if newLastModified != "" {
			feed.LastModified = &newLastModified
		}
		if _, err := s.feeds.Update(ctx, feed); err != nil {
			logger.Warn("update feed etag failed", "module", "service", "action", "update", "resource", "feed", "result", "failed", "feed_id", feed.ID, "feed_title", feed.Title, "error", err)
		}
	}

	imageURL := ""
	if parsed.Image != nil {
		imageURL = strings.TrimSpace(parsed.Image.URL)
	}
	s.saveAndPostProcess(ctx, feed, parsed.Items, parsed.Link, imageURL)
	return nil
}

// saveAndPostProcess 是「抓取分叉点之后」的那一段共用管道：
// saveEntries（去重 / FTS / 未读）→ 刷新结果记账 → 规则引擎 → siteURL 回填 → 图标。
// RSS 与 MCP（16 批）两条取数路径最终都汇到这里 —— 所以分叉点在 saveEntries() **之前**，
// 之后的一切一行没改。
func (s *refreshService) saveAndPostProcess(ctx context.Context, feed model.Feed, items []*gofeed.Item, siteURL string, imageURL string) {
	newCount, updatedCount, newEntries := s.saveEntries(ctx, feed.ID, items)
	s.postProcessSaved(ctx, feed, newCount, updatedCount, newEntries, siteURL, imageURL)
}

// postProcessSaved 入库后的统一后处理（刷新结果、规则、质量打分、阅读判定、siteURL 回填、图标入队）。
// 同步源（sync.source）入库复用同一份后处理，保证两条入库链路行为一致。
func (s *refreshService) postProcessSaved(ctx context.Context, feed model.Feed, newCount, updatedCount int, newEntries []model.Entry, siteURL string, imageURL string) {
	s.recordFeedResult(RefreshFeedResult{
		FeedID:   feed.ID,
		Title:    feed.Title,
		IconPath: iconPathOf(feed),
		New:      newCount,
		Updated:  updatedCount,
	})
	if newCount > 0 || updatedCount > 0 {
		logger.Info("feed refreshed", "module", "service", "action", "refresh", "resource", "feed", "result", "ok", "feed_id", feed.ID, "feed_title", feed.Title, "new", newCount, "updated", updatedCount)
	}

	// 规则引擎挂在入库之后：只对本次新增的条目按顺序跑一遍（首个命中即停），只改标记。
	// 仅新条目生效 —— 已存在的条目走更新分支时不回头改，避免「刷新一次就被追改一遍」。
	if len(newEntries) > 0 && s.filters != nil {
		if applied, err := s.filters.ApplyToEntries(ctx, feed, newEntries); err != nil {
			logger.Warn("apply filters failed", "module", "service", "action", "apply", "resource", "filter", "result", "failed", "feed_id", feed.ID, "error", err)
		} else if applied > 0 {
			logger.Info("filters applied on new entries", "module", "service", "action", "apply", "resource", "filter", "result", "ok", "feed_id", feed.ID, "applied", applied)
		}
	}

	// 入库后自动质量打分（issue #12 阶段二）：异步、不阻塞刷新主流程。
	// 仅当 qualityAutoScore=true 且质量打分场景能解析到可用提供商时才会真的打分；
	// 打分字段（质量/分类/广告/标题党）在打分完成前视为未命中（过滤规则注释见 filter_service）。
	if len(newEntries) > 0 && s.qualityScorer != nil {
		s.qualityScorer.ScoreNewEntriesAsync(ctx, feed, newEntries)
	}

	// 入库后阅读判定（阅读判定层 v1 §1.3）：异步、不阻塞刷新主流程。
	// 场景未就绪 / 画像为空时 fail open（不写表、不报错、不阻塞入库）。
	if len(newEntries) > 0 && s.decisionScorer != nil {
		s.decisionScorer.ScoreNewEntriesAsync(ctx, feed, newEntries)
	}

	// Backfill siteURL if empty (for feeds added before siteURL was implemented)
	if (feed.SiteURL == nil || *feed.SiteURL == "") && siteURL != "" {
		newSiteURL := strings.TrimSpace(siteURL)
		if newSiteURL != "" {
			_ = s.feeds.UpdateSiteURL(ctx, feed.ID, newSiteURL)
			feed.SiteURL = &newSiteURL
		}
	}

	// 每次刷新都让图标服务重新判断一次，但改成异步投递：
	// 1) 没有图标时照旧补一个；
	// 2) 已有通用 favicon 但插件（如 GitHub 头像）认领了这条订阅时，插件头像会替换它。
	// FetchAndSaveIconForFeed 内部对「已是目标头像」会直接命中缓存文件，不会重复下载。
	// 图标下载不再阻塞刷新热路径（async 队列去重 + 有界 + 可优雅关闭）。
	if s.icons != nil {
		s.icons.EnqueueIconFetch(feed.ID, imageURL, siteURL)
	}
	s.recordFeedSuccess(ctx, feed.ID)
}

// refreshMCPFeed 是 16 批的取数分叉：MCP 订阅不拉 HTTP、不解析 RSS，
// 而是「连服务 → 调工具/读资源 → 按映射生成条目」，然后走同一条入库管道。
// 取数/映射失败一律写进该源的 error_message（界面上的行内红字），**不许静默出空条目**。
func (s *refreshService) refreshMCPFeed(ctx context.Context, feed model.Feed) error {
	if s.mcp == nil {
		errMsg := "MCP 服务未初始化"
		_ = s.feeds.UpdateErrorMessage(ctx, feed.ID, &errMsg)
		s.recordFeedFailure(ctx, feed.ID)
		return errors.New(errMsg)
	}
	result, err := s.mcp.FetchFeedItems(ctx, feed)
	if err != nil {
		errMsg := err.Error()
		_ = s.feeds.UpdateErrorMessage(ctx, feed.ID, &errMsg)
		s.recordFeedFailure(ctx, feed.ID)
		logger.Warn("mcp feed refreshed failed", "module", "service", "action", "refresh", "resource", "feed", "result", "failed", "feed_id", feed.ID, "error", err)
		return err
	}

	// 成功：清掉上次的错误，再走共用管道（去重 / FTS / 规则引擎 / 翻译标记一行不改）
	_ = s.feeds.UpdateErrorMessage(ctx, feed.ID, nil)
	feed.ErrorMessage = nil
	// MCP 没有条件请求、也没有站点图标：siteURL / imageURL 留空。
	s.saveAndPostProcess(ctx, feed, result.Items, "", "")
	logger.Info("mcp feed refreshed", "module", "service", "action", "refresh", "resource", "feed", "result", "ok",
		"feed_id", feed.ID, "feed_title", feed.Title, "items", len(result.Items), "tier", result.Tier, "key_level", result.KeyLevel)
	return nil
}

// saveEntries saves parsed feed items to the database.
// Returns the count of new and updated entries, plus the newly created ones
// （规则引擎只处理「刚入库的新条目」，因此把新条目一并回传）。
//
// 22-4：「更新」只数**内容真变了**的条目 —— 先按「入库会撞到的那一行」把旧值取出来，
// 比标题/链接/正文/缩略图/作者五项（已读态、发布时间不算：前者刷新不写，后者 COALESCE 本来就保留旧的）。
// 写还是照写（CreateOrUpdate 原样调，保证 legacy hash 升级与 updated_at 语义不变），变的只是计数口径。
func (s *refreshService) saveEntries(ctx context.Context, feedID int64, items []*gofeed.Item) (newCount, updatedCount int, newEntries []model.Entry) {
	dynamicTime := hasDynamicTime(items)
	embedHashes := make([]string, 0, len(items))
	for _, item := range items {
		entry := itemToEntry(feedID, item, dynamicTime)
		if entry.URL == nil || *entry.URL == "" {
			continue
		}
		entry = s.runIngestPipeline(ctx, feedID, entry)

		old, err := s.entries.GetExistingEntry(ctx, feedID, entry.Hash, *entry.URL)
		if err != nil {
			logger.Warn("load existing entry failed", "module", "service", "action", "get", "resource", "entry", "result", "failed", "error", err)
			continue
		}

		if written, err := s.entries.CreateOrUpdateSkippingTombstones(ctx, entry); err != nil {
			logger.Warn("save entry failed", "module", "service", "action", "save", "resource", "entry", "result", "failed", "error", err)
			continue
		} else if !written {
			// 命中墓碑：这篇文章清理时已被删掉，别再插回去（否则会以未读回流）。
			continue
		}

		if old == nil {
			newCount++
			newEntries = append(newEntries, entry)
			if entry.Hash != "" {
				embedHashes = append(embedHashes, entry.Hash)
			}
			s.publishEntryCreated(ctx, feedID, entry)
		} else if !entryContentEqual(*old, entry) {
			updatedCount++
			if entry.Hash != "" {
				embedHashes = append(embedHashes, entry.Hash)
			}
			// 内容真变化：投递 entry.updated（与 entry.created 同构载荷）。
			s.publishEntryEvent(ctx, plugin.EventEntryUpdated, feedID, entry)
		}
	}
	if s.embeddingEnqueuer != nil && len(embedHashes) > 0 {
		s.embeddingEnqueuer.EnqueueEntries(ctx, feedID, embedHashes)
	}
	return
}

// publishEntryCreated 投递 entry.created 事件（新条目入库后；异步、不阻塞入库）。
// 总线未装配时不额外取订阅（零回归）。
func (s *refreshService) publishEntryCreated(ctx context.Context, feedID int64, entry model.Entry) {
	s.publishEntryEvent(ctx, plugin.EventEntryCreated, feedID, entry)
}

// publishEntryEvent 投递 entry.created / entry.updated 事件（载荷同构：{feed, entry}）。
func (s *refreshService) publishEntryEvent(ctx context.Context, eventName string, feedID int64, entry model.Entry) {
	bus := PluginEventBusFn()
	if !bus.Active() {
		return
	}
	var feed model.Feed
	if f, err := s.feeds.GetByID(ctx, feedID); err == nil {
		feed = f
	}
	feed = sanitizeFeedForEvent(feed)
	if eventName == plugin.EventEntryUpdated {
		bus.Publish(plugin.EventEntryUpdated, plugin.EventEntryUpdatedPayload{Feed: sanitizeFeedForEvent(feed), Entry: entry})
		return
	}
	bus.Publish(plugin.EventEntryCreated, plugin.EventEntryCreatedPayload{Feed: sanitizeFeedForEvent(feed), Entry: entry})
}

// fetchRequestPipeline 咨询 fetch.request 阶段插件：改写 URL / 请求头，或跳过本次抓取。
// 无流水线编排器时返回零值、不跳过（沿用既有抓取行为，零回归）。
func (s *refreshService) fetchRequestPipeline(ctx context.Context, feed model.Feed) (plugin.FetchRequestOverride, bool) {
	if s.pipeline == nil {
		return plugin.FetchRequestOverride{}, false
	}
	return s.pipeline.RunFetchRequest(ctx, feed)
}

// fetchResponsePipeline 咨询 fetch.response 阶段插件：接受 / 拒绝这次抓取。
// 返回 accept=nil 表示插件未表态（沿用宿主默认判定）。
func (s *refreshService) fetchResponsePipeline(ctx context.Context, feed model.Feed, statusCode int, bodyHead string) (*bool, string) {
	if s.pipeline == nil {
		return nil, ""
	}
	return s.pipeline.RunFetchResponse(ctx, feed, model.Entry{}, statusCode, bodyHead)
}

// runIngestPipeline 入库前跑 enrich / classify 流水线阶段（P4-5）。
// 插件失败 / panic 由编排器隔离；这里只把条目往下传，绝不因插件问题中断入库。
func (s *refreshService) runIngestPipeline(ctx context.Context, feedID int64, entry model.Entry) model.Entry {
	if s.pipeline == nil {
		return entry
	}
	var feed model.Feed
	if f, err := s.feeds.GetByID(ctx, feedID); err == nil {
		feed = f
	}
	entry = s.pipeline.RunEntry(ctx, plugin.StageEntryEnrich, feed, entry)
	req := s.pipeline.RunContext(ctx, plugin.StageEntryClassify, feed, entry)
	entry = req.Entry

	// 选中 classify Provider：补充标签 / 保留建议，写入流水线载荷供下游阶段与事件读取；
	// 不落新库字段（宿主暂无条目标签列），失败 / 未选回落内置 classify 阶段结果。
	if res, ok := classifyEntryWithProvider(ctx, feed, entry); ok {
		if req.Payload == nil {
			req.Payload = map[string]json.RawMessage{}
		}
		if tags, err := json.Marshal(res.Tags); err == nil {
			req.Payload[classifyTagsPayloadKey] = tags
		}
		if keep, err := json.Marshal(res.Keep); err == nil {
			req.Payload[classifyKeepPayloadKey] = keep
		}
	}
	return entry
}

// prepareSyncEntry 同步源条目走与 RSS 同一套构造 + 入库前流水线（enrich / classify）。
func (s *refreshService) prepareSyncEntry(ctx context.Context, feedID int64, item *gofeed.Item) model.Entry {
	entry := itemToEntry(feedID, item, hasDynamicTime([]*gofeed.Item{item}))
	return s.runIngestPipeline(ctx, feedID, entry)
}

// entryContentEqual 刷新口径下的「内容一样」：入库会重写的五项全等就算没变。
func entryContentEqual(oldEntry, newEntry model.Entry) bool {
	return strPtrEq(oldEntry.Title, newEntry.Title) &&
		strPtrEq(oldEntry.URL, newEntry.URL) &&
		strPtrEq(oldEntry.Content, newEntry.Content) &&
		strPtrEq(oldEntry.ThumbnailURL, newEntry.ThumbnailURL) &&
		strPtrEq(oldEntry.Author, newEntry.Author) &&
		strPtrEq(oldEntry.EnclosureURL, newEntry.EnclosureURL) &&
		strPtrEq(oldEntry.EnclosureType, newEntry.EnclosureType) &&
		intPtrEq(oldEntry.DurationSeconds, newEntry.DurationSeconds) &&
		transcriptSourcesEqual(oldEntry.TranscriptSources, newEntry.TranscriptSources)
}

func transcriptSourcesEqual(a, b []model.PodcastTranscriptSource) bool {
	if len(a) != len(b) {
		return false
	}
	for i := range a {
		if a[i] != b[i] {
			return false
		}
	}
	return true
}

func strPtrEq(a, b *string) bool {
	if a == nil || b == nil {
		return a == nil && b == nil
	}
	return *a == *b
}

var ErrAlreadyRefreshing = errors.New("refresh already in progress")

// RefreshStatus holds the current state of the feed refresh process.
type RefreshStatus struct {
	IsRefreshing    bool
	LastRefreshedAt *time.Time
	// Total / Completed 是本次刷新的进度（供界面显示「还剩几个源」用）。
	// 仅在刷新进行中有效，空闲时均为 0。
	Total     int
	Completed int
	// StartedAt 本轮刷新开始时间（仅刷新中有效）—— 前端悬浮浮层算「已跑时长」用。
	StartedAt *time.Time
	// Trigger 最近一轮刷新是谁触发的：manual（点了刷新/强制拉取）或 auto（定时器）。
	// 用户 12-17：自动刷新的结果不要弹框，改记进「自动刷新历史」。
	Trigger string `json:"trigger,omitempty"`
}

type RefreshService interface {
	RefreshAll(ctx context.Context) error
	// ForceRefreshAll 强制拉取（用户 11-19）：忽略条件请求（etag/last-modified）与
	// 「同主机多久内不重复抓」的等待，整轮重抓。并发上限照旧（那是礼貌，不是过期判定）。
	ForceRefreshAll(ctx context.Context) error
	// RefreshAllAuto 定时器触发的一轮刷新（用户 12-17）：与手动的区别只在「来源」——
	// 前端据此决定「弹结果框」还是「记进自动刷新历史」。
	RefreshAllAuto(ctx context.Context) error
	// ForceRefreshFeeds 强制拉取指定订阅（同样的强制语义，范围由界面决定）。
	ForceRefreshFeeds(ctx context.Context, feedIDs []int64) error
	// LastRefreshResults 最近一轮刷新里每个订阅的结果（新/更新条数、失败原因）。
	LastRefreshResults() []RefreshFeedResult
	RefreshFeed(ctx context.Context, feedID int64) error
	RefreshFeeds(ctx context.Context, feedIDs []int64) error
	IsRefreshing() bool
	GetRefreshStatus() RefreshStatus
	// WithPlugins 装上插件注册表（55-17：抓取失败归类从这里拿能力）。
	// builder 形状照 WithDomainMemory：main.go 构造处一行接上，不传 = 老行为。
	WithPlugins(registry *plugin.Registry) RefreshService
	// WithQualityAutoScorer 装上「入库后自动质量打分」器（issue #12 阶段二）。
	WithQualityAutoScorer(scorer QualityAutoScorer) RefreshService
	// WithReadingDecisionScorer 装上「入库后阅读判定」器（阅读判定层 v1 §1.3）。
	WithReadingDecisionScorer(scorer ReadingDecisionScorer) RefreshService
	// WithPipeline 装上流水线编排器（P4-5）。
	WithPipeline(runner *PipelineRunner) RefreshService
	// WithSyncSource 装上同步源服务（sync.source）：全局刷新结束 / 刷新插件源订阅时触发同步，
	// 插件源订阅不再走 RSS 抓取。
	WithSyncSource(sync SyncSourceRunner) RefreshService
}

// RefreshFeedResult 单个订阅在一次刷新里的结果（用户 11-8：刷新完要能告诉用户「哪个订阅更新了多少条」）。
// New/Updated 只有在真跑过抓取时才有意义；Error 非空表示这个源这轮失败了。
// 22-4 起：Updated 只数内容真变了的条目（见 saveEntries）；Skipped 表示定时刷新里
// 因连续失败退避被跳过的源（手动刷新永远直接抓，不会有这一项）。
type RefreshFeedResult struct {
	FeedID   int64  `json:"feedId"`
	Title    string `json:"title"`
	IconPath string `json:"iconPath,omitempty"`
	New      int    `json:"new"`
	Updated  int    `json:"updated"`
	Error    string `json:"error,omitempty"`
	Skipped  bool   `json:"skipped,omitempty"`
}

type refreshService struct {
	feeds         repository.FeedRepository
	entries       repository.EntryRepository
	settings      SettingsService
	icons         IconService
	clientFactory *network.ClientFactory
	anubis        AnubisSolver
	rateLimitSvc  DomainRateLimitService
	filters       FilterService
	// mcp 16 批（入向 MCP 订阅）：可选依赖 —— 没接 MCP 服务时 RSS 路径完全不受影响。
	mcp MCPService
	// plugins 55 批：插件注册表（抓取失败分类等扩展点）。可选依赖 —— nil = 没接插件，
	// 抓取失败按 HTTP 状态码原样透传（插件化之前的老行为）。
	plugins *plugin.Registry
	// pipeline P4-5：入库前流水线编排器（entry.enrich / entry.classify）。可选依赖 —— nil = 不跑。
	pipeline *PipelineRunner
	// qualityScorer 阶段二：入库后对新条目异步质量打分。可选依赖 —— nil = 不自动打分。
	qualityScorer QualityAutoScorer
	// decisionScorer 阅读判定层 v1：入库后对新条目异步阅读判定。可选依赖 —— nil = 不判定。
	decisionScorer ReadingDecisionScorer
	// embeddingEnqueuer 语义检索（issue #23）：入库后把新条目 / 内容变化条目投递给向量化队列。可选依赖 —— nil = 不投递。
	embeddingEnqueuer EntryEmbeddingEnqueuer
	mu                sync.Mutex
	isRefreshing      bool
	lastRefreshedAt   *time.Time
	progressTotal     int
	progressDone      int
	// refreshStartedAt 本轮刷新开始时间（仅刷新中有效）—— 前端悬浮浮层算「已跑时长」用。
	refreshStartedAt *time.Time
	// lastResults：最近一次刷新（全量或按范围）里每个订阅的结果。前端刷新完拿它渲染结果弹框。
	lastResults []RefreshFeedResult
	// fetchCfg 本轮刷新的并发/超时快照（来自 设置 → 高级 → 拉取）
	fetchCfg fetchRuntimeConfig
	// lastTrigger 最近一轮刷新的来源（manual / auto）
	lastTrigger string
	// syncSource 同步源服务（sync.source）。可选依赖 —— nil = 无同步源，插件源订阅刷新直接记 0/0。
	syncSource SyncSourceRunner
}

// NewRefreshService 建刷新服务。mcp 是可选依赖（变参）：16 批加进来的 MCP 取数分叉用，
// 不传就是纯 RSS（既有调用点与测试不用改）。
func NewRefreshService(feeds repository.FeedRepository, entries repository.EntryRepository, settings SettingsService, icons IconService, clientFactory *network.ClientFactory, anubisSolver AnubisSolver, rateLimitSvc DomainRateLimitService, filters FilterService, mcpService ...MCPService) RefreshService {
	svc := &refreshService{
		feeds:         feeds,
		entries:       entries,
		settings:      settings,
		icons:         icons,
		clientFactory: clientFactory,
		anubis:        anubisSolver,
		rateLimitSvc:  rateLimitSvc,
		filters:       filters,
	}
	for _, m := range mcpService {
		svc.mcp = m
	}
	return svc
}

// WithPlugins 装上插件注册表（55 批：抓取失败归类从这里拿能力）。
// 用 builder 而不是加构造参数：既有 10+ 处测试调用点零改动，nil 就是老行为。
func (s *refreshService) WithPlugins(registry *plugin.Registry) RefreshService {
	s.plugins = registry
	return s
}

// WithPipeline 装上流水线编排器（P4-5：入库前 enrich / classify 阶段）。builder 同 WithPlugins。
func (s *refreshService) WithPipeline(runner *PipelineRunner) RefreshService {
	s.pipeline = runner
	return s
}

// WithQualityAutoScorer 装上「入库后自动质量打分」器（issue #12 阶段二）。
// 同样是 builder：既有测试调用点零改动，nil = 不自动打分。
func (s *refreshService) WithQualityAutoScorer(scorer QualityAutoScorer) RefreshService {
	s.qualityScorer = scorer
	return s
}

// WithReadingDecisionScorer 装上「入库后阅读判定」器（阅读判定层 v1 §1.3）。
// builder 形状同 WithQualityAutoScorer：既有调用点零改动，nil = 不判定。
// WithEmbeddingEnqueuer 装上语义索引入队器（issue #23）：新条目 / 内容变化条目入库后异步向量化。
func (s *refreshService) WithEmbeddingEnqueuer(enqueuer EntryEmbeddingEnqueuer) RefreshService {
	s.embeddingEnqueuer = enqueuer
	return s
}

func (s *refreshService) WithReadingDecisionScorer(scorer ReadingDecisionScorer) RefreshService {
	s.decisionScorer = scorer
	return s
}

// WithSyncSource 装上同步源服务（builder 形状同 WithPlugins，nil = 无同步源）。
func (s *refreshService) WithSyncSource(sync SyncSourceRunner) RefreshService {
	s.syncSource = sync
	return s
}

// classifyFetchFailure 让已启用的抓取分类器过一遍；空串 = 没人认，调用方按原 err 透传。
// 注册表没装（nil）或没有插件认领时返回空串 —— 与插件化之前的老行为一致。
func (s *refreshService) classifyFetchFailure(ctx context.Context, feed model.Feed, statusCode int, bodyHead []byte, fetchErr error) string {
	if s.plugins == nil {
		return ""
	}
	for _, classifier := range s.plugins.FetchClassifiers() {
		if msg := classifier.Classify(ctx, feed, statusCode, bodyHead, fetchErr); msg != "" {
			return msg
		}
	}
	return ""
}

func (s *refreshService) RefreshAll(ctx context.Context) error {
	s.mu.Lock()
	s.lastTrigger = "manual"
	s.mu.Unlock()
	return s.refreshAll(ctx, false, false)
}

// ForceRefreshAll 见接口注释。
func (s *refreshService) ForceRefreshAll(ctx context.Context) error {
	s.mu.Lock()
	s.lastTrigger = "manual"
	s.mu.Unlock()
	return s.refreshAll(ctx, true, false)
}

func (s *refreshService) RefreshAllAuto(ctx context.Context) error {
	s.mu.Lock()
	s.lastTrigger = "auto"
	s.mu.Unlock()
	return s.refreshAll(ctx, false, true)
}

func (s *refreshService) refreshAll(ctx context.Context, force bool, auto bool) error {
	s.mu.Lock()
	if s.isRefreshing {
		s.mu.Unlock()
		return ErrAlreadyRefreshing
	}
	s.isRefreshing = true
	if s.lastTrigger == "" {
		s.lastTrigger = "manual"
	}
	startedAt := time.Now()
	s.refreshStartedAt = &startedAt
	s.mu.Unlock()

	defer func() {
		s.mu.Lock()
		s.isRefreshing = false
		s.refreshStartedAt = nil
		s.mu.Unlock()
	}()

	feeds, err := s.feeds.List(ctx, nil)
	if err != nil {
		logger.Error("refresh list feeds", "module", "service", "action", "list", "resource", "feed", "result", "failed", "error", err)
		return err
	}

	cfg := s.loadFetchRuntime(ctx)
	rssFeeds, pluginFeeds := partitionFeedsBySource(feeds)
	logger.Info("refresh started", "module", "service", "action", "refresh", "resource", "feed", "result", "ok", "count", len(feeds),
		"concurrency", cfg.Concurrency, "per_host_concurrency", cfg.PerHostConcurrency, "timeout_ms", cfg.Timeout.Milliseconds())
	total := len(rssFeeds)
	if len(pluginFeeds) > 0 {
		total += len(pluginFeeds)
	}
	s.resetRefreshProgress(total)
	s.resetRefreshResults()
	// 22-4：只有定时刷新走退避跳过 —— 手动是用户明确要看最新的，一个都不许跳。
	if auto {
		rssFeeds = s.applyRefreshBackoff(rssFeeds)
		// 迁移 41：再按各源「上次抓取时间 + 有效间隔」做到期门（未到期直接跳过）。
		rssFeeds = s.applyIntervalGate(ctx, rssFeeds, cfg)
	}
	s.refreshFeedsWithRateLimit(ctx, rssFeeds, force)
	// 同步源托管的订阅不走 RSS：整轮结束跑一轮同步，并把结果记进本轮刷新结果。
	if len(pluginFeeds) > 0 {
		s.syncPluginFeeds(ctx, pluginFeeds, true)
	}
	logger.Info("refresh completed", "module", "service", "action", "refresh", "resource", "feed", "result", "ok", "count", len(feeds))

	now := time.Now()
	s.mu.Lock()
	s.lastRefreshedAt = &now
	s.mu.Unlock()

	s.publishRefreshDone()
	return nil
}

// publishRefreshDone 投递 refresh.done 事件（一轮刷新结束；带统计摘要，失败也明确记账）。
func (s *refreshService) publishRefreshDone() {
	results := s.LastRefreshResults()
	var summary plugin.EventRefreshDonePayload
	summary.Total = len(results)
	for _, r := range results {
		summary.New += r.New
		summary.Updated += r.Updated
		if r.Error != "" {
			summary.Failed++
		}
	}
	summary.OK = summary.Failed == 0
	PluginEventBusFn().Publish(plugin.EventRefreshDone, summary)
}

func (s *refreshService) IsRefreshing() bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	return s.isRefreshing
}

// resetRefreshProgress 开始一次刷新前重置进度（供界面显示还剩几个源）。
func (s *refreshService) resetRefreshProgress(total int) {
	s.mu.Lock()
	s.progressTotal = total
	s.progressDone = 0
	s.mu.Unlock()
}

// recordRefreshedFeed 每刷完一个源（无论成功失败）进度加一。
func (s *refreshService) recordRefreshedFeed() {
	s.mu.Lock()
	s.progressDone++
	s.mu.Unlock()
}

func (s *refreshService) GetRefreshStatus() RefreshStatus {
	s.mu.Lock()
	defer s.mu.Unlock()
	status := RefreshStatus{
		IsRefreshing:    s.isRefreshing,
		LastRefreshedAt: s.lastRefreshedAt,
		Trigger:         s.lastTrigger,
	}
	if s.isRefreshing {
		status.Total = s.progressTotal
		status.Completed = s.progressDone
		status.StartedAt = s.refreshStartedAt
	}
	return status
}

func (s *refreshService) RefreshFeed(ctx context.Context, feedID int64) error {
	feed, err := s.feeds.GetByID(ctx, feedID)
	if err != nil {
		return err
	}
	return s.refreshFeedInternal(ctx, feed, false)
}

func (s *refreshService) RefreshFeeds(ctx context.Context, feedIDs []int64) error {
	s.mu.Lock()
	s.lastTrigger = "manual"
	s.mu.Unlock()
	return s.refreshFeeds(ctx, feedIDs, false)
}

// ForceRefreshFeeds 见接口注释。
func (s *refreshService) ForceRefreshFeeds(ctx context.Context, feedIDs []int64) error {
	s.mu.Lock()
	s.lastTrigger = "manual"
	s.mu.Unlock()
	return s.refreshFeeds(ctx, feedIDs, true)
}

func (s *refreshService) refreshFeeds(ctx context.Context, feedIDs []int64, force bool) error {
	if len(feedIDs) == 0 {
		return nil
	}

	// 与全量刷新共用同一把「正在刷新」闸门：范围刷新同样要占进度条、要写 lastRefreshedAt，
	// 否则前端轮询状态时看不到这次刷新，新增条目要等下一轮 15s 轮询才冒出来。
	s.mu.Lock()
	if s.isRefreshing {
		s.mu.Unlock()
		return ErrAlreadyRefreshing
	}
	s.isRefreshing = true
	startedAt := time.Now()
	s.refreshStartedAt = &startedAt
	s.mu.Unlock()

	defer func() {
		now := time.Now()
		s.mu.Lock()
		s.isRefreshing = false
		s.lastRefreshedAt = &now
		s.refreshStartedAt = nil
		s.mu.Unlock()
	}()

	// Get all feeds by IDs in a single query
	feeds, err := s.feeds.GetByIDs(ctx, feedIDs)
	if err != nil {
		logger.Error("get feeds by ids", "module", "service", "action", "list", "resource", "feed", "result", "failed", "error", err)
		return err
	}

	if len(feeds) == 0 {
		return nil
	}

	// 按范围刷新同样「每轮重读设置」：只在全量刷新里读会让「改完下一轮生效」在
	// 单源/分类刷新上不成立（那份快照可能来自上一轮全量，设置改了半天还没生效）。
	cfg := s.loadFetchRuntime(ctx)
	rssFeeds, pluginFeeds := partitionFeedsBySource(feeds)
	total := len(rssFeeds)
	if len(pluginFeeds) > 0 {
		total += len(pluginFeeds)
	}
	s.resetRefreshProgress(total)
	s.resetRefreshResults()
	s.refreshFeedsWithRateLimit(ctx, rssFeeds, force)
	if len(pluginFeeds) > 0 {
		s.syncPluginFeeds(ctx, pluginFeeds, true)
	}
	logger.Info("refresh completed", "module", "service", "action", "refresh", "resource", "feed", "result", "ok", "scope", "partial", "count", len(feeds),
		"concurrency", cfg.Concurrency, "per_host_concurrency", cfg.PerHostConcurrency, "timeout_ms", cfg.Timeout.Milliseconds(), "force", force)
	return nil
}

// applyRefreshBackoff 定时刷新入口的退避过滤（22-4）。
// 返回本轮真正要抓的源；被跳过的当场记一条 Skipped 结果并推进度，
// 于是进度条总数不变、结果明细里也能看到「这个源这轮没抓」。
func (s *refreshService) applyRefreshBackoff(feeds []model.Feed) []model.Feed {
	now := time.Now()
	eligible := make([]model.Feed, 0, len(feeds))
	for _, feed := range feeds {
		if !shouldBackoffRefresh(feed, now) {
			eligible = append(eligible, feed)
			continue
		}
		next := feed.RefreshLastFailAt.Add(backoffForFailCount(feed.RefreshFailCount))
		logger.Info("feed refresh backed off", "module", "service", "action", "refresh", "resource", "feed", "result", "skipped",
			"feed_id", feed.ID, "feed_title", feed.Title, "fail_count", feed.RefreshFailCount, "next_retry", next.Format(time.RFC3339))
		s.recordFeedResult(RefreshFeedResult{
			FeedID:   feed.ID,
			Title:    feed.Title,
			IconPath: iconPathOf(feed),
			Skipped:  true,
		})
		s.recordRefreshedFeed()
	}
	return eligible
}

// applyIntervalGate 定时刷新入口的到期门（迁移 41）。
// 按每个源的上次抓取时间与自身有效间隔判断是否到期：未到期就记一条 Skipped 并跳过，
// 到期（或从未抓过）才留在本轮 to-fetch 里。手动/强制刷新不经过这里。
func (s *refreshService) applyIntervalGate(ctx context.Context, feeds []model.Feed, cfg fetchRuntimeConfig) []model.Feed {
	globalInterval := time.Duration(cfg.IntervalMinutes) * time.Minute
	if globalInterval <= 0 {
		globalInterval = DefaultRefreshIntervalMinutes * time.Minute
	}
	now := time.Now()
	due := make([]model.Feed, 0, len(feeds))
	for _, feed := range feeds {
		if feed.LastFetchedAt == nil {
			due = append(due, feed)
			continue
		}
		interval := s.effectiveRefreshInterval(ctx, feed, globalInterval)
		elapsed := now.Sub(*feed.LastFetchedAt)
		if elapsed >= interval {
			due = append(due, feed)
			continue
		}
		logger.Info("feed refresh not due", "module", "service", "action", "refresh", "resource", "feed", "result", "skipped",
			"feed_id", feed.ID, "feed_title", feed.Title, "elapsed_ms", elapsed.Milliseconds(), "interval_ms", interval.Milliseconds())
		s.recordFeedResult(RefreshFeedResult{
			FeedID:   feed.ID,
			Title:    feed.Title,
			IconPath: iconPathOf(feed),
			Skipped:  true,
		})
		s.recordRefreshedFeed()
	}
	return due
}

// effectiveRefreshInterval 该源当前的有效刷新间隔。
//   - MCP：取连接配置的刷新间隔（未配置回落全局），且不低于全局间隔；不参与降频。
//   - RSS：全局间隔 × 2^min(no_change_streak,2)，封顶 maxAdaptiveInterval。
func (s *refreshService) effectiveRefreshInterval(ctx context.Context, feed model.Feed, globalInterval time.Duration) time.Duration {
	if feed.IsMCP() {
		interval := globalInterval
		if s.mcp != nil {
			if connInterval, ok := s.mcp.FeedRefreshInterval(ctx, feed); ok && connInterval > 0 {
				interval = connInterval
			}
		}
		if interval < globalInterval {
			interval = globalInterval
		}
		return interval
	}
	streak := feed.NoChangeStreak
	if streak <= 0 {
		return globalInterval
	}
	if streak > maxAdaptiveStreakShift {
		streak = maxAdaptiveStreakShift
	}
	interval := globalInterval * time.Duration(1<<uint(streak))
	if interval > maxAdaptiveInterval {
		interval = maxAdaptiveInterval
	}
	return interval
}

// recordFeedFetched 记录一次真正发起过的抓取（迁移 41）。
func (s *refreshService) recordFeedFetched(ctx context.Context, feedID int64, success bool, changed bool) {
	if err := s.feeds.RecordFeedFetched(ctx, feedID, time.Now().UTC(), success, changed); err != nil {
		logger.Warn("record feed fetched failed", "module", "service", "action", "update", "resource", "feed", "result", "failed", "feed_id", feedID, "error", err)
	}
}

// feedResultFor 读取本轮已为某源记录的结果（用于判定 success/changed）。第二个返回值表示是否记录过。
func (s *refreshService) feedResultFor(feedID int64) (RefreshFeedResult, bool) {
	s.mu.Lock()
	defer s.mu.Unlock()
	for _, r := range s.lastResults {
		if r.FeedID == feedID {
			return r, true
		}
	}
	return RefreshFeedResult{}, false
}

// recordFeedSuccess 抓取成功（拿到 200 解析入库，或 304 未变更）：清掉连续失败计数。
func (s *refreshService) recordFeedSuccess(ctx context.Context, feedID int64) {
	if err := s.feeds.ResetRefreshFailure(ctx, feedID); err != nil {
		logger.Warn("reset refresh failure failed", "module", "service", "action", "update", "resource", "feed", "result", "failed", "feed_id", feedID, "error", err)
	}
}

// recordFeedFailure 抓取失败（重试用完还是不行）：连续失败 +1 并打时间戳。
func (s *refreshService) recordFeedFailure(ctx context.Context, feedID int64) {
	if err := s.feeds.RecordRefreshFailure(ctx, feedID, time.Now().UTC()); err != nil {
		logger.Warn("record refresh failure failed", "module", "service", "action", "update", "resource", "feed", "result", "failed", "feed_id", feedID, "error", err)
	}
}

// resetRefreshResults / recordFeedResult / LastRefreshResults：一轮刷新的每源结果
// （并发刷新时多个 goroutine 同时写，统一走 s.mu）。
func (s *refreshService) resetRefreshResults() {
	s.mu.Lock()
	s.lastResults = nil
	s.mu.Unlock()
}

func (s *refreshService) recordFeedResult(result RefreshFeedResult) {
	s.mu.Lock()
	defer s.mu.Unlock()
	for i := range s.lastResults {
		if s.lastResults[i].FeedID == result.FeedID {
			// 同一个源在一轮里只会写一次；重试路径再写就覆盖（保留最新一次）
			s.lastResults[i] = result
			return
		}
	}
	s.lastResults = append(s.lastResults, result)
}

// LastRefreshResults 最近一轮刷新的每源结果（拷贝一份出去，别让调用方拿到内部切片）。
func (s *refreshService) LastRefreshResults() []RefreshFeedResult {
	s.mu.Lock()
	defer s.mu.Unlock()
	out := make([]RefreshFeedResult, len(s.lastResults))
	copy(out, s.lastResults)
	return out
}

// iconPathOf 结果弹框要带订阅图标；没有图标就留空（前端退化成默认 RSS 图标）。
func iconPathOf(feed model.Feed) string {
	if feed.IconPath == nil {
		return ""
	}
	return *feed.IconPath
}

// refreshFeedsWithRateLimit refreshes multiple feeds with rate limiting and concurrency control.
func (s *refreshService) refreshFeedsWithRateLimit(ctx context.Context, feeds []model.Feed, force bool) {
	cfg := s.fetchRuntime(ctx)
	globalSem := semaphore.NewWeighted(int64(cfg.Concurrency))

	hl := newHostRateLimiter(func(host string) time.Duration {
		if s.rateLimitSvc != nil {
			return s.rateLimitSvc.GetIntervalDuration(ctx, host)
		}
		return 0
	}, cfg.PerHostConcurrency)

	var wg sync.WaitGroup
	for _, feed := range feeds {
		feed := feed
		// 同步源托管的订阅不走 RSS 抓取（调用方已分流；这里再兜一层防直接误调）。
		if feed.IsPluginSource() {
			s.recordRefreshedFeed()
			continue
		}
		wg.Add(1)
		go func() {
			defer wg.Done()
			defer s.recordRefreshedFeed()

			// 迁移 41：整批源较多时给每个源加一点随机起始抖动，错开同一瞬间的并发冲击。
			if len(feeds) >= perFeedJitterMinBatch {
				if d := perFeedJitterFn(perFeedStartJitterMax); d > 0 {
					if !sleepContext(ctx, d) {
						return
					}
				}
			}

			host := network.ExtractHost(feed.URL)

			if host != "" {
				if err := hl.acquireSemaphore(ctx, host); err != nil {
					logger.Debug("refresh host acquire cancelled", "module", "service", "action", "refresh", "resource", "feed", "result", "cancelled", "host", host, "error", err)
					return
				}
				defer hl.releaseSemaphore(host)

				// 强制拉取时不等「同主机多久内不重复抓」——用户明确要求再来一次
				if err := hl.waitForInterval(ctx, host, force); err != nil {
					logger.Debug("refresh host wait cancelled", "module", "service", "action", "refresh", "resource", "feed", "result", "cancelled", "host", host, "error", err)
					return
				}
			}

			if err := globalSem.Acquire(ctx, 1); err != nil {
				logger.Debug("refresh global acquire cancelled", "module", "service", "action", "refresh", "resource", "feed", "result", "cancelled", "host", host, "error", err)
				return
			}
			defer globalSem.Release(1)

			if host != "" {
				hl.recordRequest(host)
			}

			err := s.refreshFeedInternal(ctx, feed, force)
			if err != nil {
				s.recordFeedResult(RefreshFeedResult{
					FeedID:   feed.ID,
					Title:    feed.Title,
					IconPath: iconPathOf(feed),
					Error:    err.Error(),
				})
				logger.Error("refresh feed failed", "module", "service", "action", "refresh", "resource", "feed", "result", "failed", "feed_id", feed.ID, "feed_title", feed.Title, "error", err)
			}
			// 迁移 41：记录本次真正发起过的抓取。success 以抓取无 error 且本轮确有结果记录为准
			// （覆盖 304 无变化 / 200 入库 / MCP 三类成功；4xx 回退后 return nil 的失败因未记录结果判为失败）。
			result, recorded := s.feedResultFor(feed.ID)
			success := err == nil && recorded
			changed := recorded && (result.New > 0 || result.Updated > 0)
			s.recordFeedFetched(ctx, feed.ID, success, changed)
		}()
	}

	wg.Wait()
}

// partitionFeedsBySource 把同步源插件托管的订阅从 RSS 刷新清单里分出来。
func partitionFeedsBySource(feeds []model.Feed) (rssFeeds, pluginFeeds []model.Feed) {
	rssFeeds = make([]model.Feed, 0, len(feeds))
	pluginFeeds = make([]model.Feed, 0)
	for _, feed := range feeds {
		if feed.IsPluginSource() {
			pluginFeeds = append(pluginFeeds, feed)
		} else {
			rssFeeds = append(rssFeeds, feed)
		}
	}
	return rssFeeds, pluginFeeds
}

// syncPluginFeeds 插件源订阅的刷新入口：触发一轮同步源同步，并把每个订阅记进本轮刷新结果。
// 不报 RSS 抓取错误（同步失败体现在同步源状态的 lastError 上）；advanceProgress=false 用于单 feed 直接刷新。
func (s *refreshService) syncPluginFeeds(ctx context.Context, feeds []model.Feed, advanceProgress bool) {
	var summary SyncRunSummary
	if s.syncSource != nil {
		got, err := s.syncSource.SyncIfConfigured(ctx)
		if err != nil {
			logger.Warn("sync source sync failed", "module", "service", "action", "sync", "resource", "plugin_sync", "result", "failed", "error", err)
		} else {
			summary = got
		}
	}
	for _, feed := range feeds {
		newCount := summary.New[feed.ID]
		updatedCount := summary.Updated[feed.ID]
		s.recordFeedResult(RefreshFeedResult{
			FeedID:   feed.ID,
			Title:    feed.Title,
			IconPath: iconPathOf(feed),
			New:      newCount,
			Updated:  updatedCount,
		})
		if advanceProgress {
			s.recordRefreshedFeed()
			s.recordFeedFetched(ctx, feed.ID, true, newCount > 0 || updatedCount > 0)
		}
	}
}

func (s *refreshService) refreshFeedInternal(ctx context.Context, feed model.Feed, force bool) error {
	// 同步源托管的订阅：不走 RSS 抓取，交给同步源服务统一拉取。
	if feed.IsPluginSource() {
		s.syncPluginFeeds(ctx, []model.Feed{feed}, false)
		return nil
	}
	// 16 批的抓取分叉点：按 feeds.source_type 分流。
	// MCP 分支没有条件请求（etag/last-modified 与 force 都不适用），取数与 RSS 完全无关。
	if feed.IsMCP() {
		return s.refreshMCPFeed(ctx, feed)
	}
	return s.refreshFeedWithUA(ctx, feed, config.DefaultUserAgent, true, force)
}

func (s *refreshService) refreshFeedWithUA(ctx context.Context, feed model.Feed, userAgent string, allowFallback bool, force bool) error {
	return s.refreshFeedWithCookie(ctx, feed, userAgent, "", allowFallback, 0, force)
}

func (s *refreshService) refreshFeedWithCookie(ctx context.Context, feed model.Feed, userAgent string, cookie string, allowFallback bool, retryCount int, force bool) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, feed.URL, nil)
	if err != nil {
		errMsg := err.Error()
		_ = s.feeds.UpdateErrorMessage(ctx, feed.ID, &errMsg)
		return err
	}
	req.Header.Set("User-Agent", userAgent)

	// Add cached Anubis cookie if available
	if cookie == "" {
		host := network.ExtractHost(feed.URL)
		if cachedCookie := getCachedAnubisCookie(ctx, s.anubis, host, req.Header); cachedCookie != "" {
			cookie = cachedCookie
		}
	}

	if cookie != "" {
		req.Header.Set("Cookie", cookie)
	}

	// Conditional GET（强制拉取时不带 —— 要的就是重新拿一份，不是 304）
	if !force && feed.ETag != nil && *feed.ETag != "" {
		req.Header.Set("If-None-Match", *feed.ETag)
	}
	if !force && feed.LastModified != nil && *feed.LastModified != "" {
		req.Header.Set("If-Modified-Since", *feed.LastModified)
	}

	// fetch.request 阶段：插件可改写 URL / 请求头，或要求跳过本次抓取（P4-5 流水线）。
	if override, skip := s.fetchRequestPipeline(ctx, feed); skip {
		logger.Debug("fetch skipped by plugin",
			"module", "service", "action", "pipeline", "stage", plugin.StageFetchRequest,
			"feed_id", feed.ID, "feed_title", feed.Title)
		_ = s.feeds.UpdateErrorMessage(ctx, feed.ID, nil)
		s.recordFeedSuccess(ctx, feed.ID)
		s.recordFeedResult(RefreshFeedResult{FeedID: feed.ID, Title: feed.Title, IconPath: iconPathOf(feed)})
		return nil
	} else if override.URL != "" || len(override.Headers) > 0 {
		if override.URL != "" {
			// 只接受 http/https 且带主机名的改写地址（真正拨号还有出网客户端的 SSRF 守卫兜底）。
			if u, err := url.Parse(strings.TrimSpace(override.URL)); err == nil &&
				(u.Scheme == "http" || u.Scheme == "https") && u.Host != "" {
				req.URL = u
				// 改写目标后不能继续带原订阅主机的 Host 头。
				req.Host = ""
			}
		}
		for name, value := range override.Headers {
			name = strings.TrimSpace(name)
			if name == "" || strings.ContainsAny(name, "\r\n") || strings.ContainsAny(value, "\r\n") {
				continue
			}
			// Host 由 URL 决定，插件不能借请求头改 Host（避免绕过同源/虚拟主机边界）。
			if strings.EqualFold(name, "Host") {
				continue
			}
			req.Header.Set(name, value)
		}
	}

	// 22-4：同一轮里最多试 fetchMaxAttempts 次 —— 瞬断（transport error）与
	// 对端过载（429 / 5xx）值得等一会儿再试一次；两次之间按 fetchRetryBackoffs 退避。
	// GET 没有 body，重试直接复用同一个 req 就行。
	// 14 批：每一试都走这条订阅**实际生效**的代理（订阅 → 文件夹父级链 → 全局，每轮现读）。
	var resp *http.Response
	var fetchErr error
	var lastBodyHead []byte // 51 批 2 / 55 批：最后一次 4xx/5xx 的正文头（抓取失败分类器用）
	for attempt := 0; attempt < fetchMaxAttempts; attempt++ {
		if attempt > 0 {
			backoff := fetchRetryBackoffs[attempt-1]
			if attempt-1 >= len(fetchRetryBackoffs) {
				backoff = fetchRetryBackoffs[len(fetchRetryBackoffs)-1]
			}
			logger.Warn("retrying feed fetch", "module", "service", "action", "refresh", "resource", "feed", "result", "retrying",
				"feed_id", feed.ID, "feed_title", feed.Title, "attempt", attempt+1, "backoff_ms", backoff.Milliseconds(), "last_error", fetchErr)
			if !sleepContext(ctx, backoff) {
				return ctx.Err()
			}
		}

		var r *http.Response
		var err error
		// 每试一次拿一个新的 client：连接复用在对端半死不活时反而会连着失败
		//（Anubis 那条路本来就是这么干的，见 refreshFeedWithFreshClient）；
		// 用 NewHTTPClientForFeed 而不是 NewHTTPClient —— 代理按来源生效（14 批）不能丢。
		r, err = s.clientFactory.NewHTTPClientForFeed(ctx, feed.ID, s.fetchRuntime(ctx).Timeout).Do(req)
		if err != nil {
			// 整轮被取消不算失败 —— 不然每次重启/超时都会给所有源各记一次连败
			if ctx.Err() != nil {
				return ctx.Err()
			}
			fetchErr = err
			continue
		}
		if r.StatusCode == http.StatusTooManyRequests || r.StatusCode >= http.StatusInternalServerError {
			// 51 批 2：先留一份正文头（错误页里常带真实失败原因，分类器要用），再丢弃重试 ——
			// 否则重试耗尽后只剩「HTTP 503」，分不清是上游挂了还是实例不通
			bodyHead, _ := io.ReadAll(io.LimitReader(r.Body, 256*1024))
			_, _ = io.Copy(io.Discard, r.Body)
			_ = r.Body.Close()
			lastBodyHead = bodyHead
			fetchErr = fmt.Errorf("HTTP %d", r.StatusCode)
			continue
		}
		resp = r
		fetchErr = nil
		break
	}
	if fetchErr != nil || resp == nil {
		// 51 批 2 / 55 批：失败归类先问插件（RSSHub 错误页归类已搬进 rsshub 插件），
		// 没人认就原样透传 —— 与「插件没装」的老行为一致。
		errMsg := s.classifyFetchFailure(ctx, feed, 0, lastBodyHead, fetchErr)
		if errMsg == "" {
			errMsg = fetchErr.Error()
		}
		_ = s.feeds.UpdateErrorMessage(ctx, feed.ID, &errMsg)
		s.recordFeedFailure(ctx, feed.ID)
		return fetchErr
	}
	defer resp.Body.Close()

	// Not modified, skip parsing but clear any previous error
	if resp.StatusCode == http.StatusNotModified {
		logger.Debug("feed not modified", "module", "service", "action", "refresh", "resource", "feed", "result", "skipped", "feed_id", feed.ID, "host", network.ExtractHost(feed.URL))
		_ = s.feeds.UpdateErrorMessage(ctx, feed.ID, nil)
		s.recordFeedSuccess(ctx, feed.ID)
		// 没变更也要出现在刷新明细里（0 新增 / 0 更新）—— 否则结果弹框里会「缺几个源」让人以为漏刷了
		s.recordFeedResult(RefreshFeedResult{FeedID: feed.ID, Title: feed.Title, IconPath: iconPathOf(feed)})
		return nil
	}

	// On HTTP error, try fallback UA if available
	if resp.StatusCode >= http.StatusBadRequest && allowFallback && s.settings != nil {
		fallbackUA := s.settings.GetFallbackUserAgent(ctx)
		if fallbackUA != "" {
			logger.Warn("retrying with fallback ua", "module", "service", "action", "refresh", "resource", "feed", "result", "failed", "feed_id", feed.ID, "feed_title", feed.Title, "status_code", resp.StatusCode)
			return s.refreshFeedWithCookie(ctx, feed, fallbackUA, cookie, false, retryCount, force)
		}
	}

	if resp.StatusCode >= http.StatusBadRequest {
		logger.Error("feed http error", "module", "service", "action", "refresh", "resource", "feed", "result", "failed", "feed_id", feed.ID, "feed_title", feed.Title, "status_code", resp.StatusCode)
		// 51 批 2 / 55 批：错误页带着真正失败原因（路由不存在/上游挂），交给插件归类，
		// 而不是只存「HTTP 404」
		var bodyHead []byte
		if body, readErr := io.ReadAll(io.LimitReader(resp.Body, 256*1024)); readErr == nil {
			bodyHead = body
		}
		errMsg := s.classifyFetchFailure(ctx, feed, resp.StatusCode, bodyHead, nil)
		if errMsg == "" {
			errMsg = fmt.Sprintf("HTTP %d", resp.StatusCode)
		}
		_ = s.feeds.UpdateErrorMessage(ctx, feed.ID, &errMsg)
		s.recordFeedFailure(ctx, feed.ID)
		return nil
	}

	// Read body into memory for Anubis detection and RSS parsing
	body, err := io.ReadAll(resp.Body)
	if err != nil {
		errMsg := err.Error()
		_ = s.feeds.UpdateErrorMessage(ctx, feed.ID, &errMsg)
		s.recordFeedFailure(ctx, feed.ID)
		return err
	}

	// fetch.response 阶段：插件可凭状态码 / 响应体摘要判定接受或拒绝这次抓取（P4-5 流水线）。
	bodyHead := string(body)
	if len(bodyHead) > 256*1024 {
		bodyHead = bodyHead[:256*1024]
	}
	if accept, reason := s.fetchResponsePipeline(ctx, feed, resp.StatusCode, bodyHead); accept != nil && !*accept {
		errMsg := strings.TrimSpace(reason)
		if errMsg == "" {
			errMsg = fmt.Sprintf("rejected by plugin (HTTP %d)", resp.StatusCode)
		}
		_ = s.feeds.UpdateErrorMessage(ctx, feed.ID, &errMsg)
		s.recordFeedFailure(ctx, feed.ID)
		return nil
	}

	parser := gofeed.NewParser()
	parsed, parseErr := parser.Parse(bytes.NewReader(body))
	if parseErr != nil {
		newCookie, anubisErr := trySolveAnubisChallenge(ctx, s.anubis, body, feed.URL, resp.Cookies(), req.Header.Clone(), retryCount)
		switch {
		case anubisErr == nil:
			// Retry with fresh client and same request fingerprint.
			return s.refreshFeedWithFreshClient(ctx, feed, userAgent, newCookie, retryCount+1, force)
		case errors.Is(anubisErr, errAnubisNotPage):
			// Not an Anubis page; keep original parse error handling.
		case errors.Is(anubisErr, errAnubisRejected):
			errMsg := "upstream rejected"
			_ = s.feeds.UpdateErrorMessage(ctx, feed.ID, &errMsg)
			s.recordFeedFailure(ctx, feed.ID)
			return errors.New(errMsg)
		case errors.Is(anubisErr, errAnubisRetryExceeded):
			errMsg := fmt.Sprintf("anubis challenge persists after %d retries", retryCount)
			_ = s.feeds.UpdateErrorMessage(ctx, feed.ID, &errMsg)
			s.recordFeedFailure(ctx, feed.ID)
			return errors.New(errMsg)
		default:
			errMsg := fmt.Sprintf("anubis solve failed: %v", anubisErr)
			_ = s.feeds.UpdateErrorMessage(ctx, feed.ID, &errMsg)
			s.recordFeedFailure(ctx, feed.ID)
			return anubisErr
		}
		errMsg := parseErr.Error()
		_ = s.feeds.UpdateErrorMessage(ctx, feed.ID, &errMsg)
		s.recordFeedFailure(ctx, feed.ID)
		return parseErr
	}

	return s.processParsedFeed(ctx, feed, parsed, resp)
}

// refreshFeedWithFreshClient creates a new http.Client to avoid connection reuse after Anubis
func (s *refreshService) refreshFeedWithFreshClient(ctx context.Context, feed model.Feed, userAgent string, cookie string, retryCount int, force bool) error {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, feed.URL, nil)
	if err != nil {
		errMsg := err.Error()
		_ = s.feeds.UpdateErrorMessage(ctx, feed.ID, &errMsg)
		return err
	}
	req.Header.Set("User-Agent", userAgent)
	if cookie != "" {
		req.Header.Set("Cookie", cookie)
	}

	// Use fresh client to avoid connection reuse（仍按这条订阅生效的代理）
	freshClient := s.clientFactory.NewHTTPClientForFeed(ctx, feed.ID, s.fetchRuntime(ctx).Timeout)
	resp, err := freshClient.Do(req)
	if err != nil {
		errMsg := err.Error()
		_ = s.feeds.UpdateErrorMessage(ctx, feed.ID, &errMsg)
		s.recordFeedFailure(ctx, feed.ID)
		return err
	}
	defer resp.Body.Close()

	if resp.StatusCode >= http.StatusBadRequest {
		logger.Error("feed http error", "module", "service", "action", "refresh", "resource", "feed", "result", "failed", "feed_id", feed.ID, "feed_title", feed.Title, "status_code", resp.StatusCode)
		// 51 批 2 / 55 批：Anubis 重试路径的 HTTP 错误同样交给插件归类（错误页）
		var bodyHead []byte
		if body, readErr := io.ReadAll(io.LimitReader(resp.Body, 256*1024)); readErr == nil {
			bodyHead = body
		}
		errMsg := s.classifyFetchFailure(ctx, feed, resp.StatusCode, bodyHead, nil)
		if errMsg == "" {
			errMsg = fmt.Sprintf("HTTP %d", resp.StatusCode)
		}
		_ = s.feeds.UpdateErrorMessage(ctx, feed.ID, &errMsg)
		s.recordFeedFailure(ctx, feed.ID)
		return nil
	}

	body, err := io.ReadAll(resp.Body)
	if err != nil {
		logger.Error("feed refresh read failed", "module", "service", "action", "refresh", "resource", "feed", "result", "failed", "feed_id", feed.ID, "feed_title", feed.Title, "error", err)
		errMsg := err.Error()
		_ = s.feeds.UpdateErrorMessage(ctx, feed.ID, &errMsg)
		s.recordFeedFailure(ctx, feed.ID)
		return err
	}

	newCookie, anubisErr := trySolveAnubisChallenge(ctx, s.anubis, body, feed.URL, resp.Cookies(), req.Header.Clone(), retryCount)
	switch {
	case anubisErr == nil:
		return s.refreshFeedWithFreshClient(ctx, feed, userAgent, newCookie, retryCount+1, force)
	case errors.Is(anubisErr, errAnubisNotPage):
		// Not an Anubis page; continue normal parsing.
	case errors.Is(anubisErr, errAnubisRejected):
		errMsg := "upstream rejected"
		_ = s.feeds.UpdateErrorMessage(ctx, feed.ID, &errMsg)
		s.recordFeedFailure(ctx, feed.ID)
		return errors.New(errMsg)
	case errors.Is(anubisErr, errAnubisRetryExceeded):
		errMsg := fmt.Sprintf("anubis challenge persists after %d retries", retryCount)
		_ = s.feeds.UpdateErrorMessage(ctx, feed.ID, &errMsg)
		s.recordFeedFailure(ctx, feed.ID)
		return errors.New(errMsg)
	default:
		errMsg := fmt.Sprintf("anubis solve failed: %v", anubisErr)
		_ = s.feeds.UpdateErrorMessage(ctx, feed.ID, &errMsg)
		s.recordFeedFailure(ctx, feed.ID)
		return anubisErr
	}

	parser := gofeed.NewParser()
	parsed, parseErr := parser.Parse(bytes.NewReader(body))
	if parseErr != nil {
		errMsg := parseErr.Error()
		_ = s.feeds.UpdateErrorMessage(ctx, feed.ID, &errMsg)
		s.recordFeedFailure(ctx, feed.ID)
		return parseErr
	}

	return s.processParsedFeed(ctx, feed, parsed, resp)
}

func intPtrEq(a, b *int) bool {
	if a == nil || b == nil {
		return a == nil && b == nil
	}
	return *a == *b
}
