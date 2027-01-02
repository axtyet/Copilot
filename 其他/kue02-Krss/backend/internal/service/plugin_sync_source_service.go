package service

import (
	"context"
	"database/sql"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"sync"
	"time"

	"github.com/mmcdole/gofeed"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/pkg/logger"
)

// 同步源服务（sync.source）：让插件充当订阅/条目的外部同步源（如自托管 Miniflux）。
//
// 职责：
//   - 选中插件解析：读 plugin.provider.sync.source，核对插件存在/启用/已授权 sync.source/注册了能力；
//   - pull 循环：带游标调用插件能力（sync.source，宿主能力派发走 5 分钟长预算），只在 Done 时持久化游标；
//   - ReplaceFeeds 全量对账：按远端 feed key 关联本地 feed；同名文件夹自动创建；URL 冲突跳过并记 warning；
//     远端标记为 rss 的同 URL 既有订阅可被接管（改 source_type='plugin' 并保留既有条目）；远端缺失的删除；
//   - entry 入库：转成 gofeed.Item 走与 RSS 同一套 itemToEntry + 入库管道（规则/质量/阅读判定/图标），
//     按远端 key 映射、hash/URL 收养既有条目、尊重 tombstone；远端 read/starred 应用（有 pending outbox 时跳过不回声）；
//   - outbox：用户显式已读/未读/星标操作入队，去抖（默认 500ms）批量 push；失败保留重试；期间用户再改状态以最新为准；
//   - 单飞：pull 与 push 各自单飞；手动触发期间重复点返回 started=false；串行落库避免 SQLite 争用。
const (
	// SyncSourceProviderKind 同步源 Provider 类型（ProviderService 的 kind）。
	SyncSourceProviderKind = "sync.source"

	syncSourceCapabilityTimeout = 4 * time.Minute // 单次能力调用 ctx 超时（< SDK 5 分钟长预算）
	syncSourceMaxPulls          = 500             // 单轮拉取最大页数（防插件游标不前进死循环）
	syncSourceOutboxBatchSize   = 200
	syncSourceOutboxMaxRounds   = 20
	syncSourceDefaultDebounce   = 500 * time.Millisecond
	syncSourceAutoCooldown      = 10 * time.Second
	// syncSourceFeedsCooldown 轻量订阅元数据同步（op=feeds）的短去重窗口：
	// 调度轮询 / 窗口 focus / 编辑前预检共用，避免连发；窗口内直接跳过（前端仍会 refetch 本地 feeds）。
	syncSourceFeedsCooldown = 5 * time.Second
	// syncSourceFeedsInvokeTimeout 单次轻量元数据能力调用的默认上限（调用方未带 deadline 时兜底）。
	syncSourceFeedsInvokeTimeout = 30 * time.Second
	syncSourceTombstoneMsg       = "tombstone" // 仅文档：CreateOrUpdateSkippingTombstones 返回 false 即墓碑命中
	// syncSourceBatchRefreshTimeout 批量转换后范围刷新的总超时（68 个源按并发上限可能需要数分钟）。
	syncSourceBatchRefreshTimeout = 15 * time.Minute
	// syncSourceBatchRefreshRetryInterval 已有刷新占用全局闸门时的排队重试间隔。
	syncSourceBatchRefreshRetryInterval = time.Second
)

// 同步源状态/触发错误（handler 映射：未配置 400，其余 409）。
var (
	ErrSyncSourceNotConfigured     = errors.New("未配置同步源")
	ErrSyncSourceDisabled          = errors.New("同步源插件未启用")
	ErrSyncSourceNotAuthorized     = errors.New("同步源插件未获授权 sync.source")
	ErrSyncSourceCapabilityMissing = errors.New("同步源插件未注册 sync.source 能力")
	// ErrFeedNotManaged 本地订阅当前不由任何同步源插件托管（或已脱离），不能执行托管转换。
	ErrFeedNotManaged = errors.New("该订阅当前不由同步源插件托管")
	// ErrFeedManagedByOtherPlugin 本地订阅由其它同步源插件托管，当前插件不能脱离它。
	ErrFeedManagedByOtherPlugin = errors.New("该订阅由其它同步源插件托管，无法转换")
)

// SyncSourceStatus GET /api/sync-source/status 的响应体（字段名是前端契约，不可改）。
type SyncSourceStatus struct {
	Configured    bool   `json:"configured"`
	PluginID      string `json:"pluginId"`
	ProviderID    string `json:"providerId"`
	Label         string `json:"label"`
	Enabled       bool   `json:"enabled"`
	Reason        string `json:"reason"`
	Syncing       bool   `json:"syncing"`
	LastSyncAt    string `json:"lastSyncAt"`
	LastAttemptAt string `json:"lastAttemptAt"`
	LastError     string `json:"lastError"`
	LastWarning   string `json:"lastWarning"`
	// LastFeedsSyncAt / LastFeedsError 轻量订阅元数据同步的独立状态（不覆盖上面整轮同步字段）。
	LastFeedsSyncAt string `json:"lastFeedsSyncAt"`
	LastFeedsError  string `json:"lastFeedsError"`
	PendingChanges  int    `json:"pendingChanges"`
}

// SyncRunSummary 一轮同步的实际结果（按本地 feed 聚合，供刷新结果展示）。
type SyncRunSummary struct {
	Ran     bool
	New     map[int64]int
	Updated map[int64]int
}

// FeedsSyncResult 一次轻量订阅元数据同步（op=feeds）的结果。
// Synced=true 表示本次请求完成（或加入完成）了一次元数据同步；false 时 Reason 说明跳过/失败原因。
type FeedsSyncResult struct {
	Synced          bool   `json:"synced"`
	LastFeedsSyncAt string `json:"lastFeedsSyncAt"`
	Reason          string `json:"reason,omitempty"`
}

// SyncSourceRunner 刷新链路 / 调度器用到的窄接口（避免互依成环）。
type SyncSourceRunner interface {
	SyncIfConfigured(ctx context.Context) (SyncRunSummary, error)
}

// SyncSourceFeedsRunner 轻量订阅元数据同步的窄接口（调度器常驻轮询用）。
type SyncSourceFeedsRunner interface {
	SyncFeedsIfConfigured(ctx context.Context) (FeedsSyncResult, error)
}

// EntrySyncOutbox 用户显式状态操作的入队口（EntryService 依赖它，不依赖完整同步源服务）。
type EntrySyncOutbox interface {
	EnqueueEntryAction(ctx context.Context, entryID int64, action string)
	EnqueueEntriesAction(ctx context.Context, entryIDs []int64, action string)
	// EnqueueReadForScope 按列表筛选口径批量入队 read（调用方必须在本地把条目置已读之前调用，
	// 筛选 SQL 以 entries.read = 0 为前置条件，与 MarkAllAsRead / MarkAllAsReadScoped 对齐）。
	EnqueueReadForScope(ctx context.Context, filter repository.EntryListFilter)
}

// SyncSourceService 同步源通用设施对外接口。
type SyncSourceService interface {
	SyncSourceRunner
	SyncSourceFeedsRunner
	EntrySyncOutbox
	Status(ctx context.Context) (SyncSourceStatus, error)
	// TriggerSync 异步触发一轮同步：已在跑返回 (false, nil)；返回 (true, nil) 表示已启动。
	TriggerSync(ctx context.Context) (bool, error)
	IsSyncing() bool
	// SyncFeedsNow 按需立即执行一次轻量订阅元数据同步并等待完成（短超时由调用方 ctx 控制）；
	// 已有整轮同步/转换/outbox 在跑或处于 cooldown 时不阻塞，返回 Synced=false + Reason。
	SyncFeedsNow(ctx context.Context) (FeedsSyncResult, error)
	// FlushOutbox 立即推送该插件的待回写队列（去抖回调也用这个）。
	FlushOutbox(ctx context.Context, pluginID string) error
	// AddPolicy 新增订阅路由策略（通用同步源写网关入口）。
	AddPolicy(ctx context.Context) (SyncSourceAddPolicy, error)
	// ConvertFeedToLocal 宿主原生单条转换：把本地 feed id 当前对应的同步源托管订阅脱离为普通 RSS。
	// 仅本地事务，不访问/不取消远端订阅；重复转换已转换的订阅幂等返回。
	ConvertFeedToLocal(ctx context.Context, feedID int64) (model.Feed, error)
	// ConvertAllManagedFeedsToLocal 宿主原生批量转换：单事务把该插件托管的全部订阅脱离为普通 RSS。
	ConvertAllManagedFeedsToLocal(ctx context.Context, pluginID string) (ConvertAllToLocalResult, error)
	// ConvertManagedFeedToLocal 兼容带归属校验的单条转换（仅本地事务，不访问远端）。
	ConvertManagedFeedToLocal(ctx context.Context, feedID int64, ownerPluginID string) (model.Feed, error)
	// ManagedFeedCounts 按同步源插件统计当前有效托管订阅数（供插件卡片按钮/状态展示）。
	ManagedFeedCounts(ctx context.Context) (map[string]int, error)
}

// ConvertAllToLocalResult 批量转换为本地订阅的结果（handler 负责把 FeedIDs 转成字符串 JSON）。
type ConvertAllToLocalResult struct {
	PluginID  string
	Converted int
	FeedIDs   []int64
}

// SyncSourceDeps 同步源服务的依赖（main.go 装配）。
type SyncSourceDeps struct {
	Plugins   PluginService
	Providers ProviderService
	Registry  *plugin.Registry
	Settings  repository.SettingsRepository
	Sync      repository.PluginSyncRepository
	Feeds     repository.FeedRepository
	Folders   repository.FolderRepository
	Entries   repository.EntryRepository
	Refresh   RefreshService
	// Icons 可选：同步源远端图标落盘（统一走 IconService 存储与校验）。
	Icons IconService
	// Embedding 语义索引入队器（issue #23）；nil = 不投递。
	Embedding EntryEmbeddingEnqueuer
}

// SyncSourceOption 可调参数（主要给测试缩短去抖 / 冷却 / 超时）。
type SyncSourceOption func(*syncSourceService)

// WithSyncSourceFlushDebounce 改 push 去抖窗口。
func WithSyncSourceFlushDebounce(d time.Duration) SyncSourceOption {
	return func(s *syncSourceService) {
		if d > 0 {
			s.flushDebounce = d
		}
	}
}

// WithSyncSourceAutoCooldown 改自动同步（刷新后 / 调度器）去重窗口。
func WithSyncSourceAutoCooldown(d time.Duration) SyncSourceOption {
	return func(s *syncSourceService) {
		if d >= 0 {
			s.autoCooldown = d
		}
	}
}

// WithSyncSourceFeedsCooldown 改轻量订阅元数据同步（op=feeds）的去重窗口。
func WithSyncSourceFeedsCooldown(d time.Duration) SyncSourceOption {
	return func(s *syncSourceService) {
		if d >= 0 {
			s.feedsCooldown = d
		}
	}
}

// WithSyncSourceInvokeTimeout 改单次能力调用超时。
func WithSyncSourceInvokeTimeout(d time.Duration) SyncSourceOption {
	return func(s *syncSourceService) {
		if d > 0 {
			s.invokeTimeout = d
		}
	}
}

// syncIngestPipeline 同步源复用的入库管道（由 *refreshService 实现，同包私有方法）。
type syncIngestPipeline interface {
	prepareSyncEntry(ctx context.Context, feedID int64, item *gofeed.Item) model.Entry
	postProcessSaved(ctx context.Context, feed model.Feed, newCount, updatedCount int, newEntries []model.Entry, siteURL, imageURL string)
}

// capabilityInvoker / pluginPermissionChecker PluginService 的可选能力（类型断言，避免往
// 共享接口上加方法逼所有 mock 跟着改）。
type capabilityInvoker interface {
	InvokeCapability(ctx context.Context, pluginID, key string, payload json.RawMessage) (plugin.CapabilityResult, error)
}

type pluginPermissionChecker interface {
	PermissionGranted(ctx context.Context, pluginID, perm string) bool
}

type syncSourceService struct {
	deps   SyncSourceDeps
	ingest syncIngestPipeline

	flushDebounce time.Duration
	autoCooldown  time.Duration
	feedsCooldown time.Duration
	invokeTimeout time.Duration

	runMu      sync.Mutex
	syncing    bool
	converting bool
	// feedsSyncing / feedsDone / lastFeedsAttempt 轻量元数据同步的单飞与去重状态（由 runMu 保护）。
	feedsSyncing     bool
	feedsDone        chan struct{}
	lastFeedsAttempt time.Time
	autoMu           sync.Mutex
	lastAuto         time.Time
	flushMu          sync.Mutex
	flushing         bool
	flushDone        chan struct{}
	timerMu          sync.Mutex
	timer            *time.Timer
	// opMu 串行化实际同步执行与转换（转换期间与同步单飞互斥）；convertMu 串行化并发转换请求。
	opMu      sync.Mutex
	convertMu sync.Mutex
}

// NewSyncSourceService 构造同步源服务。
func NewSyncSourceService(deps SyncSourceDeps, opts ...SyncSourceOption) SyncSourceService {
	s := &syncSourceService{
		deps:          deps,
		flushDebounce: syncSourceDefaultDebounce,
		autoCooldown:  syncSourceAutoCooldown,
		feedsCooldown: syncSourceFeedsCooldown,
		invokeTimeout: syncSourceCapabilityTimeout,
	}
	if ing, ok := deps.Refresh.(syncIngestPipeline); ok {
		s.ingest = ing
	}
	for _, opt := range opts {
		opt(s)
	}
	return s
}

// syncTarget 一次解析出来的同步源目标态。
type syncTarget struct {
	Configured    bool
	PluginID      string
	ProviderID    string
	Label         string
	Exists        bool
	PluginEnabled bool
	Authorized    bool
	HasCapability bool
	// MetadataSync 插件 manifest sync.metadataSync 声明是否支持 op=feeds 轻量元数据同步。
	MetadataSync bool
	Reason       string
}

func (t syncTarget) usable() bool {
	return t.Configured && t.Exists && t.PluginEnabled && t.Authorized && t.HasCapability
}

func (s *syncSourceService) resolve(ctx context.Context) syncTarget {
	var target syncTarget
	if s.deps.Settings == nil {
		target.Reason = "未配置同步源"
		return target
	}
	setting, err := s.deps.Settings.Get(ctx, providerSettingKey(SyncSourceProviderKind))
	if err != nil || setting == nil || strings.TrimSpace(setting.Value) == "" {
		// 单同步源无需用户显式选择：ProviderService 在该类目仅有一个可用 Provider 时直接生效。
		if s.deps.Providers == nil {
			target.Reason = "未配置同步源"
			return target
		}
		selected, selErr := s.deps.Providers.SelectedProvider(ctx, SyncSourceProviderKind)
		if selErr != nil || selected == nil {
			target.Reason = "未配置同步源"
			return target
		}
		target.Configured = true
		target.PluginID = strings.TrimSpace(selected.PluginID)
		target.ProviderID = strings.TrimSpace(selected.ID)
		target.Label = target.PluginID
	} else {
		var ref plugin.ProviderRef
		if err := json.Unmarshal([]byte(setting.Value), &ref); err != nil || strings.TrimSpace(ref.PluginID) == "" || strings.TrimSpace(ref.ID) == "" {
			target.Reason = "未配置同步源"
			return target
		}
		if strings.TrimSpace(ref.Kind) != SyncSourceProviderKind {
			target.Reason = "同步源选择类型不匹配"
			return target
		}
		target.Configured = true
		target.PluginID = strings.TrimSpace(ref.PluginID)
		target.ProviderID = strings.TrimSpace(ref.ID)
		target.Label = target.PluginID
	}
	// 走 ProviderService.SelectedProvider 解析当前选择（与 Provider 注册表同一口径）；
	// 选中项消失/停用时仍保留原因给状态页，便于前端引导用户去插件页处理。
	if s.deps.Providers != nil {
		selected, selErr := s.deps.Providers.SelectedProvider(ctx, SyncSourceProviderKind)
		if selErr != nil {
			target.Reason = "读取同步源选择失败"
			return target
		}
		if selected == nil {
			if s.deps.Registry != nil {
				if _, ok := s.deps.Registry.Meta(target.PluginID); !ok {
					target.Reason = "同步源插件未安装"
					return target
				}
				target.Exists = true
				if !s.deps.Registry.Enabled(target.PluginID) {
					target.Reason = "同步源插件已停用"
					return target
				}
				target.PluginEnabled = true
				target.Reason = "同步源 Provider 不可用"
				return target
			}
			target.Reason = "同步源插件未安装"
			return target
		}
		target.PluginID = strings.TrimSpace(selected.PluginID)
		target.ProviderID = strings.TrimSpace(selected.ID)
		target.Label = target.PluginID
	}
	if s.deps.Registry != nil {
		if _, ok := s.deps.Registry.Meta(target.PluginID); !ok {
			target.Reason = "同步源插件未安装"
			return target
		}
		target.Exists = true
		for _, entry := range s.deps.Registry.Providers() {
			if entry.PluginID == target.PluginID && entry.Desc.ID == target.ProviderID {
				if strings.TrimSpace(entry.Desc.Label) != "" {
					target.Label = entry.Desc.Label
				}
				break
			}
		}
		target.PluginEnabled = s.deps.Registry.Enabled(target.PluginID)
		if !target.PluginEnabled {
			target.Reason = "同步源插件已停用"
			return target
		}
		target.HasCapability = s.deps.Registry.HasCapability(target.PluginID, plugin.CapabilityKeySyncSource)
		if meta, ok := s.deps.Registry.Meta(target.PluginID); ok && meta.Sync != nil {
			target.MetadataSync = meta.Sync.MetadataSync
		}
	} else {
		target.Exists = true
		target.PluginEnabled = true
		target.HasCapability = true
		// 单测常不装配真实注册表（沿用 HasCapability=true 的占位语义），此时轻量能力按可用处理；
		// 生产装配注册表时只认 manifest 的 sync.metadataSync 显式声明。
		target.MetadataSync = true
	}
	if checker, ok := s.deps.Plugins.(pluginPermissionChecker); ok {
		target.Authorized = checker.PermissionGranted(ctx, target.PluginID, plugin.PermissionSyncSource)
	} else {
		target.Authorized = true
	}
	if !target.Authorized {
		target.Reason = "插件未获授权 sync.source"
		return target
	}
	if !target.HasCapability {
		target.Reason = "插件未注册 sync.source 能力"
		return target
	}
	return target
}

// Status 返回当前同步源状态（未配置时也返回 200 结构，reason 说明原因）。
func (s *syncSourceService) Status(ctx context.Context) (SyncSourceStatus, error) {
	target := s.resolve(ctx)
	status := SyncSourceStatus{
		Configured: target.Configured,
		PluginID:   target.PluginID,
		ProviderID: target.ProviderID,
		Label:      target.Label,
		Enabled:    target.usable(),
		Reason:     target.Reason,
		Syncing:    s.IsSyncing(),
	}
	if !target.Configured || s.deps.Sync == nil {
		return status, nil
	}
	state, err := s.deps.Sync.GetState(ctx, target.PluginID)
	if err != nil {
		return status, err
	}
	status.LastSyncAt = state.LastSyncAt
	status.LastAttemptAt = state.LastAttemptAt
	status.LastError = state.LastError
	status.LastWarning = state.LastWarning
	status.LastFeedsSyncAt = state.LastFeedsSyncAt
	status.LastFeedsError = state.LastFeedsError
	pending, err := s.deps.Sync.CountOutbox(ctx, target.PluginID)
	if err != nil {
		return status, err
	}
	status.PendingChanges = pending
	return status, nil
}

// IsSyncing 当前是否有 pull 在跑（单飞标志）。
func (s *syncSourceService) IsSyncing() bool {
	s.runMu.Lock()
	defer s.runMu.Unlock()
	return s.syncing
}

func (s *syncSourceService) isConverting() bool {
	s.runMu.Lock()
	defer s.runMu.Unlock()
	return s.converting
}

func (s *syncSourceService) tryBeginSync() bool {
	s.runMu.Lock()
	defer s.runMu.Unlock()
	if s.syncing || s.converting || s.feedsSyncing {
		return false
	}
	s.syncing = true
	return true
}

func (s *syncSourceService) endSync() {
	s.runMu.Lock()
	s.syncing = false
	s.runMu.Unlock()
}

// TriggerSync 手动触发一轮同步（异步；已在跑返回 started=false）。
func (s *syncSourceService) TriggerSync(ctx context.Context) (bool, error) {
	target := s.resolve(ctx)
	if err := syncTargetError(target); err != nil {
		return false, err
	}
	if !s.tryBeginSync() {
		return false, nil
	}
	pluginID := target.PluginID
	go func() {
		defer s.endSync()
		runCtx := context.Background()
		if _, err := s.runSync(runCtx, pluginID); err != nil {
			logger.Warn("同步源手动同步失败", "module", "plugin_sync", "pluginId", pluginID, "error", err.Error())
		}
	}()
	return true, nil
}

func syncTargetError(target syncTarget) error {
	if !target.Configured {
		return ErrSyncSourceNotConfigured
	}
	if !target.Exists || !target.PluginEnabled {
		return ErrSyncSourceDisabled
	}
	if !target.Authorized {
		return ErrSyncSourceNotAuthorized
	}
	if !target.HasCapability {
		return ErrSyncSourceCapabilityMissing
	}
	return nil
}

// SyncIfConfigured 同步执行一轮同步（自动路径：全局刷新结束后、单 feed 刷新插件源、调度器）。
// 未配置/不可用静默跳过；自动路径带去重窗口，避免刷新与调度器同一轮连跑两次。
func (s *syncSourceService) SyncIfConfigured(ctx context.Context) (SyncRunSummary, error) {
	var summary SyncRunSummary
	target := s.resolve(ctx)
	if !target.Configured {
		return summary, nil
	}
	if !target.usable() {
		logger.Warn("同步源当前不可用，跳过自动同步", "module", "plugin_sync", "pluginId", target.PluginID, "reason", target.Reason)
		return summary, nil
	}
	s.autoMu.Lock()
	if !s.lastAuto.IsZero() && time.Since(s.lastAuto) < s.autoCooldown {
		s.autoMu.Unlock()
		return summary, nil
	}
	s.autoMu.Unlock()
	if !s.tryBeginSync() {
		return summary, nil
	}
	defer s.endSync()
	s.autoMu.Lock()
	s.lastAuto = time.Now()
	s.autoMu.Unlock()
	return s.runSync(ctx, target.PluginID)
}

// ---- 轻量订阅元数据同步（op=feeds） ----
//
// 与整轮 pull 完全独立：只调用插件 op=feeds 拉完整订阅清单（含 Fields）并复用 reconcileFeeds 对账；
// 不调用 entry 入库、不消费/推进 cursor、不写 entry 映射、不推 outbox，也不修改 lastSyncAt/lastError 等主状态。
// 仅写独立状态 last_feeds_sync_at / last_feeds_error（迁移 87）。与整轮同步/转换/outbox 互斥且不排队：
// 任一进行中直接跳过（TryLock，不阻塞）；自动与按需路径共用短 cooldown 去重。

const (
	feedsSyncReasonUnsupported = "unsupported"
	feedsSyncReasonBusy        = "busy"
	feedsSyncReasonCooldown    = "cooldown"
	feedsSyncReasonInProgress  = "in_progress"
	feedsSyncReasonJoined      = "joined"
	feedsSyncReasonError       = "error"
)

// SyncFeedsIfConfigured 自动路径轻量元数据同步（调度器 60s 轮询）：未配置/不可用/插件不支持时静默跳过。
func (s *syncSourceService) SyncFeedsIfConfigured(ctx context.Context) (FeedsSyncResult, error) {
	target := s.resolve(ctx)
	if !target.Configured {
		return FeedsSyncResult{}, nil
	}
	if !target.usable() {
		logger.Warn("同步源当前不可用，跳过轻量元数据同步", "module", "plugin_sync", "pluginId", target.PluginID, "reason", target.Reason)
		return FeedsSyncResult{}, nil
	}
	if !target.MetadataSync {
		return FeedsSyncResult{Synced: false, Reason: feedsSyncReasonUnsupported}, nil
	}
	return s.syncFeeds(ctx, target, false)
}

// SyncFeedsNow 按需路径轻量元数据同步（POST /api/sync-source/sync-feeds）：
// 立即执行并等待完成；单飞（并发请求加入进行中的那一次）、短 cooldown、与整轮/转换/outbox 互斥不阻塞。
func (s *syncSourceService) SyncFeedsNow(ctx context.Context) (FeedsSyncResult, error) {
	target := s.resolve(ctx)
	if err := syncTargetError(target); err != nil {
		return FeedsSyncResult{}, err
	}
	if !target.MetadataSync {
		return FeedsSyncResult{
			Synced:          false,
			LastFeedsSyncAt: s.currentLastFeedsSyncAt(ctx, target.PluginID),
			Reason:          feedsSyncReasonUnsupported,
		}, nil
	}
	return s.syncFeeds(ctx, target, true)
}

func (s *syncSourceService) currentLastFeedsSyncAt(ctx context.Context, pluginID string) string {
	if s.deps.Sync == nil || pluginID == "" {
		return ""
	}
	state, err := s.deps.Sync.GetState(ctx, pluginID)
	if err != nil {
		return ""
	}
	return state.LastFeedsSyncAt
}

// beginFeedsSyncClaim 尝试占用轻量同步单飞位。
// 返回 (started, joined, inFlight, reason)：joined=true 表示已有一轮轻量同步在跑（inFlight 在其结束时关闭）。
func (s *syncSourceService) beginFeedsSyncClaim(now time.Time) (bool, bool, chan struct{}, string) {
	s.runMu.Lock()
	if s.feedsSyncing {
		done := s.feedsDone
		s.runMu.Unlock()
		return false, true, done, feedsSyncReasonInProgress
	}
	if s.syncing || s.converting {
		s.runMu.Unlock()
		return false, false, nil, feedsSyncReasonBusy
	}
	if !s.lastFeedsAttempt.IsZero() && now.Sub(s.lastFeedsAttempt) < s.feedsCooldown {
		s.runMu.Unlock()
		return false, false, nil, feedsSyncReasonCooldown
	}
	s.feedsSyncing = true
	s.feedsDone = make(chan struct{})
	s.lastFeedsAttempt = now
	done := s.feedsDone
	s.runMu.Unlock()

	// 与 outbox push 互斥：若此刻 flush 已开始，撤销占用并直接跳过（不等待）。
	s.flushMu.Lock()
	flushing := s.flushing
	s.flushMu.Unlock()
	if flushing {
		s.endFeedsSync(done)
		return false, false, nil, feedsSyncReasonBusy
	}
	return true, false, nil, ""
}

func (s *syncSourceService) endFeedsSync(done chan struct{}) {
	s.runMu.Lock()
	if s.feedsSyncing && s.feedsDone == done {
		s.feedsSyncing = false
		s.feedsDone = nil
		close(done)
	}
	s.runMu.Unlock()
}

func (s *syncSourceService) isFeedsSyncing() bool {
	s.runMu.Lock()
	defer s.runMu.Unlock()
	return s.feedsSyncing
}

func (s *syncSourceService) syncFeeds(ctx context.Context, target syncTarget, onDemand bool) (FeedsSyncResult, error) {
	pluginID := target.PluginID
	started, joined, inFlight, reason := s.beginFeedsSyncClaim(time.Now())
	if joined {
		if !onDemand {
			return FeedsSyncResult{LastFeedsSyncAt: s.currentLastFeedsSyncAt(ctx, pluginID), Reason: feedsSyncReasonInProgress}, nil
		}
		// 按需请求加入正在跑的那一次轻量同步：短等待它完成（受调用方 ctx 限制），不另起并发。
		select {
		case <-inFlight:
			return FeedsSyncResult{
				Synced:          true,
				LastFeedsSyncAt: s.currentLastFeedsSyncAt(ctx, pluginID),
				Reason:          feedsSyncReasonJoined,
			}, nil
		case <-ctx.Done():
			return FeedsSyncResult{LastFeedsSyncAt: s.currentLastFeedsSyncAt(ctx, pluginID), Reason: feedsSyncReasonInProgress}, nil
		}
	}
	if !started {
		return FeedsSyncResult{LastFeedsSyncAt: s.currentLastFeedsSyncAt(ctx, pluginID), Reason: reason}, nil
	}
	done := s.feedsDone
	defer s.endFeedsSync(done)

	// 不排队、不抢锁：整轮同步 / 转换若已占 opMu，直接跳过返回 busy。
	if !s.opMu.TryLock() {
		return FeedsSyncResult{LastFeedsSyncAt: s.currentLastFeedsSyncAt(ctx, pluginID), Reason: feedsSyncReasonBusy}, nil
	}
	defer s.opMu.Unlock()
	return s.runFeedsSyncLocked(ctx, pluginID), nil
}

// runFeedsSyncLocked 实际执行一次轻量元数据同步（调用方已持有 opMu 与 feedsSyncing 单飞位）。
func (s *syncSourceService) runFeedsSyncLocked(ctx context.Context, pluginID string) FeedsSyncResult {
	if s.deps.Sync == nil {
		logger.Warn("同步源轻量元数据同步失败", "module", "plugin_sync", "pluginId", pluginID, "error", "同步源仓储未装配")
		return FeedsSyncResult{Synced: false, Reason: feedsSyncReasonError}
	}
	invoker, ok := s.deps.Plugins.(capabilityInvoker)
	if !ok {
		logger.Warn("同步源轻量元数据同步失败", "module", "plugin_sync", "pluginId", pluginID, "error", "插件服务不支持能力派发")
		return FeedsSyncResult{Synced: false, Reason: feedsSyncReasonError}
	}
	state, err := s.deps.Sync.GetState(ctx, pluginID)
	if err != nil {
		logger.Warn("同步源轻量元数据同步失败", "module", "plugin_sync", "pluginId", pluginID, "error", err.Error())
		return FeedsSyncResult{Synced: false, Reason: feedsSyncReasonError}
	}
	fail := func(msg string) FeedsSyncResult {
		logger.Warn("同步源轻量元数据同步失败", "module", "plugin_sync", "pluginId", pluginID, "error", msg)
		state.LastFeedsError = msg
		state.UpdatedAt = nowRFC3339()
		// 调用方 ctx 可能正是因超时被取消（按需接口 8s 上限）：记录独立错误用不带取消的短 ctx，
		// 否则失败状态会因 context canceled 写不进去。
		saveCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 3*time.Second)
		defer cancel()
		if saveErr := s.deps.Sync.SaveState(saveCtx, state); saveErr != nil {
			logger.Warn("记录轻量元数据同步错误失败", "module", "plugin_sync", "pluginId", pluginID, "error", saveErr.Error())
		}
		return FeedsSyncResult{Synced: false, LastFeedsSyncAt: state.LastFeedsSyncAt, Reason: feedsSyncReasonError}
	}

	iconHashes := s.localRemoteIconHashes(ctx, pluginID)
	payload, err := json.Marshal(plugin.SyncRequest{Op: plugin.SyncOpFeeds, IconHashes: iconHashes})
	if err != nil {
		return fail("构造轻量元数据同步请求失败: " + err.Error())
	}
	callCtx := ctx
	if _, hasDeadline := ctx.Deadline(); !hasDeadline {
		var cancel context.CancelFunc
		callCtx, cancel = context.WithTimeout(ctx, syncSourceFeedsInvokeTimeout)
		defer cancel()
	}
	result, err := invoker.InvokeCapability(callCtx, pluginID, plugin.CapabilityKeySyncSource, payload)
	if err != nil {
		return fail("同步源 feeds 调用失败: " + err.Error())
	}
	var resp plugin.SyncResponse
	if len(result.Payload) > 0 {
		if err := json.Unmarshal(result.Payload, &resp); err != nil {
			return fail("同步源 feeds 响应解析失败: " + err.Error())
		}
	}
	if resp.Error != nil {
		msg := strings.TrimSpace(resp.Error.Message)
		if msg == "" {
			msg = "插件返回错误"
		}
		return fail("同步源 feeds 返回错误: " + msg)
	}
	// 完整性契约：只接受显式非 nil 的 feeds 数组（空数组 = 远端确实没有订阅）；
	// 缺字段 / null / 异常响应绝不进入 reconcileFeeds，避免误删本地订阅。
	if resp.Feeds == nil || resp.Feeds.Feeds == nil {
		return fail("同步源 feeds 响应缺少 feeds 字段")
	}
	var warnings []string
	warn := func(format string, args ...interface{}) {
		if len(warnings) < 50 {
			warnings = append(warnings, fmt.Sprintf(format, args...))
		}
	}
	if err := s.reconcileFeeds(ctx, pluginID, resp.Feeds.Feeds, warn); err != nil {
		return fail("轻量元数据对账失败: " + err.Error())
	}
	now := nowRFC3339()
	state.LastFeedsSyncAt = now
	state.LastFeedsError = ""
	state.UpdatedAt = now
	if err := s.deps.Sync.SaveState(ctx, state); err != nil {
		logger.Warn("同步源轻量元数据同步状态保存失败", "module", "plugin_sync", "pluginId", pluginID, "error", err.Error())
		return FeedsSyncResult{Synced: false, LastFeedsSyncAt: state.LastFeedsSyncAt, Reason: feedsSyncReasonError}
	}
	for _, w := range warnings {
		logger.Warn("同步源轻量元数据同步警告", "module", "plugin_sync", "pluginId", pluginID, "warning", w)
	}
	return FeedsSyncResult{Synced: true, LastFeedsSyncAt: now}
}

func nowRFC3339() string {
	return time.Now().UTC().Format(time.RFC3339)
}

type syncFeedAccum struct {
	newCount   int
	updatedCnt int
	newEntries []model.Entry
	iconURL    string
}

// runSync 一轮完整同步（调用方已持有单飞标志）。
func (s *syncSourceService) runSync(ctx context.Context, pluginID string) (SyncRunSummary, error) {
	// 与「转换为本地订阅」互斥：同一时刻只允许一轮同步或一次转换进入真实工作阶段。
	s.opMu.Lock()
	defer s.opMu.Unlock()
	summary := SyncRunSummary{Ran: true, New: map[int64]int{}, Updated: map[int64]int{}}
	if s.deps.Sync == nil {
		return summary, errors.New("同步源仓储未装配")
	}
	invoker, ok := s.deps.Plugins.(capabilityInvoker)
	if !ok {
		return summary, errors.New("插件服务不支持能力派发")
	}
	state, err := s.deps.Sync.GetState(ctx, pluginID)
	if err != nil {
		return summary, err
	}
	state.LastAttemptAt = nowRFC3339()
	state.UpdatedAt = state.LastAttemptAt
	if err := s.deps.Sync.SaveState(ctx, state); err != nil {
		return summary, err
	}

	var warnings []string
	warn := func(format string, args ...interface{}) {
		msg := fmt.Sprintf(format, args...)
		if len(warnings) < 50 {
			warnings = append(warnings, msg)
		}
	}
	touched := map[int64]*syncFeedAccum{}
	acc := func(feedID int64) *syncFeedAccum {
		a := touched[feedID]
		if a == nil {
			a = &syncFeedAccum{}
			touched[feedID] = a
		}
		return a
	}

	// 同步开始前快照已有映射（remote key → 本地 entry id）：用于区分「既有别名刷新」与
	// 「本轮新挂到既有本地 entry 的别名」，避免跨页重复条目被误判成新别名。
	priorLinks, err := s.deps.Sync.ListEntryLinks(ctx, pluginID)
	if err != nil {
		return summary, err
	}
	priorLink := make(map[string]int64, len(priorLinks))
	for _, link := range priorLinks {
		priorLink[link.RemoteEntryKey] = link.EntryID
	}

	iconHashes := s.localRemoteIconHashes(ctx, pluginID)
	nextCursor, pullErr := s.pullLoop(ctx, pluginID, invoker, state.Cursor, iconHashes, warn, acc, priorLink)
	// 已入库的条目无论本轮最终成败都要走完后处理（记录刷新结果、规则、质量、图标）。
	s.postProcessTouched(ctx, touched, &summary)
	// 批量入库汇总：本轮触及的条目在 postProcessTouched 之前已落库；部分失败也要把已入库条数报出。
	s.publishSyncSourceBulkChanged(touched)
	if pullErr != nil {
		state.LastError = pullErr.Error()
		state.LastWarning = strings.Join(warnings, "；")
		state.UpdatedAt = nowRFC3339()
		_ = s.deps.Sync.SaveState(ctx, state)
		return summary, pullErr
	}
	state.Cursor = nextCursor
	state.LastSyncAt = nowRFC3339()
	state.LastError = ""
	state.LastWarning = strings.Join(warnings, "；")
	state.UpdatedAt = nowRFC3339()
	if err := s.deps.Sync.SaveState(ctx, state); err != nil {
		return summary, err
	}
	// pull 结束后把 outbox 里攒的变更推一轮（pull 期间去抖回调用会被合并到这里）。
	// runSync 仍持有单飞标志，这里要走内部入口跳过 IsSyncing 守卫，否则这一轮永远不执行；
	// flushMu 仍然保证与其它 flush 互斥。
	if err := s.flushOutboxNow(ctx, pluginID); err != nil {
		logger.Warn("同步源 outbox 推送失败", "module", "plugin_sync", "pluginId", pluginID, "error", err.Error())
	}
	return summary, nil
}

// pullLoop 拉取循环：只在 Done=true 时返回新游标；游标必须推进，否则判契约违规。
func (s *syncSourceService) pullLoop(
	ctx context.Context,
	pluginID string,
	invoker capabilityInvoker,
	startCursor string,
	iconHashes map[string]string,
	warn func(string, ...interface{}),
	acc func(int64) *syncFeedAccum,
	priorLink map[string]int64,
) (string, error) {
	cursor := startCursor
	for round := 0; round < syncSourceMaxPulls; round++ {
		payload, err := json.Marshal(plugin.SyncRequest{Op: plugin.SyncOpPull, Cursor: cursor, IconHashes: iconHashes})
		if err != nil {
			return "", err
		}
		pageCtx, cancel := context.WithTimeout(ctx, s.invokeTimeout)
		result, err := invoker.InvokeCapability(pageCtx, pluginID, plugin.CapabilityKeySyncSource, payload)
		cancel()
		if err != nil {
			return "", fmt.Errorf("同步源 pull 调用失败: %w", err)
		}
		var resp plugin.SyncResponse
		if len(result.Payload) > 0 {
			if err := json.Unmarshal(result.Payload, &resp); err != nil {
				return "", fmt.Errorf("同步源 pull 响应解析失败: %w", err)
			}
		}
		if resp.Pull == nil {
			return "", errors.New("同步源 pull 响应缺少 pull 字段")
		}
		pull := resp.Pull
		if pull.ReplaceFeeds {
			if err := s.reconcileFeeds(ctx, pluginID, pull.Feeds, warn); err != nil {
				return "", err
			}
		}
		if err := s.ingestEntries(ctx, pluginID, pull.Entries, warn, acc, priorLink); err != nil {
			return "", err
		}
		if pull.Done {
			return pull.NextCursor, nil
		}
		if pull.NextCursor == "" || pull.NextCursor == cursor {
			return "", errors.New("同步源 pull 契约违规：未完成但游标未推进")
		}
		cursor = pull.NextCursor
	}
	return "", fmt.Errorf("同步源 pull 超过最大轮次 %d", syncSourceMaxPulls)
}

// syncEntryToItem 把远端条目字段映射到 gofeed.Item：GUID 固定用远端 key，保证 hash 稳定。
func syncEntryToItem(e plugin.SyncEntry) *gofeed.Item {
	item := &gofeed.Item{
		GUID:  strings.TrimSpace(e.Key),
		Title: strings.TrimSpace(e.Title),
		Link:  strings.TrimSpace(e.URL),
	}
	if strings.TrimSpace(e.Content) != "" {
		item.Content = e.Content
	}
	if strings.TrimSpace(e.Author) != "" {
		item.Author = &gofeed.Person{Name: strings.TrimSpace(e.Author)}
	}
	if t, ok := parseSyncTime(e.PublishedAt); ok {
		item.PublishedParsed = &t
	}
	if strings.TrimSpace(e.ThumbnailURL) != "" {
		item.Image = &gofeed.Image{URL: strings.TrimSpace(e.ThumbnailURL)}
	}
	if strings.TrimSpace(e.EnclosureURL) != "" {
		item.Enclosures = []*gofeed.Enclosure{{
			URL:  strings.TrimSpace(e.EnclosureURL),
			Type: strings.TrimSpace(e.EnclosureType),
		}}
	}
	return item
}

func parseSyncTime(raw string) (time.Time, bool) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return time.Time{}, false
	}
	for _, layout := range []string{time.RFC3339Nano, time.RFC3339, "2006-01-02 15:04:05", "2006-01-02T15:04:05"} {
		if t, err := time.Parse(layout, raw); err == nil {
			return t.UTC(), true
		}
	}
	return time.Time{}, false
}

// ingestEntries 把一页远端条目入库：映射/收养、墓碑、入库管道、按本地 entry 聚合远端状态应用。
func (s *syncSourceService) ingestEntries(
	ctx context.Context,
	pluginID string,
	entries []plugin.SyncEntry,
	warn func(string, ...interface{}),
	acc func(int64) *syncFeedAccum,
	priorLink map[string]int64,
) error {
	if len(entries) == 0 {
		return nil
	}
	links, ex, err := s.activeFeedLinks(ctx, pluginID)
	if err != nil {
		return err
	}
	feedLinkByKey := make(map[string]repository.PluginSyncFeedLink, len(links))
	for _, link := range links {
		feedLinkByKey[link.RemoteFeedKey] = link
	}
	now := nowRFC3339()

	priorEntryIDs := make(map[int64]bool, len(priorLink))
	for _, eid := range priorLink {
		priorEntryIDs[eid] = true
	}

	// entry 聚合状态：newAlias 表示本轮有新别名挂到「同步前已有映射」的本地 entry。
	type entryState struct {
		entryID  int64
		newAlias bool
	}
	states := make([]entryState, 0, len(entries))
	stateIndex := make(map[int64]int)

	for _, remote := range entries {
		key := strings.TrimSpace(remote.Key)
		if key == "" {
			warn("远端条目缺少 key，已跳过")
			continue
		}
		entryURL := strings.TrimSpace(remote.URL)
		if entryURL == "" {
			warn("远端条目 %s 缺少 url，已跳过", key)
			continue
		}
		feedKey := strings.TrimSpace(remote.FeedKey)
		// 已脱离同步源的远端订阅条目：不再入库、不再建映射，静默跳过（不算异常 warning）。
		if _, detached := ex.byKey[feedKey]; detached {
			continue
		}
		feedLink, ok := feedLinkByKey[feedKey]
		if !ok {
			warn("条目 %s 引用了未知远端订阅 %s，已跳过", key, feedKey)
			continue
		}
		feed, err := s.deps.Feeds.GetByID(ctx, feedLink.FeedID)
		if err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				warn("条目 %s 对应本地订阅 %d 已不存在，已跳过", key, feedLink.FeedID)
				continue
			}
			return fmt.Errorf("读取本地订阅 %d 失败: %w", feedLink.FeedID, err)
		}

		item := syncEntryToItem(remote)
		var entry model.Entry
		if s.ingest != nil {
			entry = s.ingest.prepareSyncEntry(ctx, feed.ID, item)
		} else {
			entry = itemToEntry(feed.ID, item, false)
		}
		if entry.URL == nil || strings.TrimSpace(*entry.URL) == "" {
			warn("条目 %s 构造后缺少 url，已跳过", key)
			continue
		}

		// 1) 先按远端 key 查映射；2) 没映射再按 (feed_id, hash, url) 查可收养的本地条目。
		var oldEntry *model.Entry
		var targetEntryID int64
		link, err := s.deps.Sync.GetEntryLink(ctx, pluginID, key)
		if err != nil {
			return err
		}
		if link != nil {
			existing, gerr := s.deps.Entries.GetByID(ctx, link.EntryID)
			if gerr == nil {
				oldEntry = &existing
				targetEntryID = existing.ID
			} else if errors.Is(gerr, sql.ErrNoRows) {
				_ = s.deps.Sync.DeleteEntryLink(ctx, pluginID, key)
			} else {
				return fmt.Errorf("读取映射条目 %d 失败: %w", link.EntryID, gerr)
			}
		}
		if link == nil {
			existing, gerr := s.deps.Entries.GetExistingEntry(ctx, feed.ID, entry.Hash, *entry.URL)
			if gerr != nil && !errors.Is(gerr, sql.ErrNoRows) {
				return fmt.Errorf("查询可收养条目失败: %w", gerr)
			}
			if gerr == nil && existing != nil {
				oldEntry = existing
				targetEntryID = existing.ID
			}
		}

		written, err := s.deps.Entries.CreateOrUpdateSkippingTombstones(ctx, entry)
		if err != nil {
			return fmt.Errorf("入库条目 %s 失败: %w", key, err)
		}
		if !written {
			// 墓碑命中：跳过，不建映射。
			continue
		}
		if targetEntryID == 0 {
			ids, err := s.deps.Entries.GetIDsByHashes(ctx, feed.ID, []string{entry.Hash})
			if err != nil {
				return fmt.Errorf("定位新条目 %s 失败: %w", key, err)
			}
			targetEntryID = ids[entry.Hash]
			if targetEntryID == 0 {
				warn("条目 %s 入库后未找到本地 id，已跳过映射", key)
				continue
			}
		}

		// 多对一：不再因同一本地 entry 已有其它远端映射而跳过；直接 upsert 映射并记录本次远端状态。
		newAlias := priorEntryIDs[targetEntryID] && priorLink[key] != targetEntryID
		if err := s.deps.Sync.UpsertEntryLink(ctx, pluginID, key, targetEntryID, feed.ID, remote.Read, remote.Starred, now); err != nil {
			return err
		}

		accum := acc(feed.ID)
		contentChanged := oldEntry == nil || !entryContentEqual(*oldEntry, entry)
		if oldEntry == nil {
			accum.newCount++
			entry.ID = targetEntryID
			accum.newEntries = append(accum.newEntries, entry)
		} else if contentChanged {
			accum.updatedCnt++
		}
		// 仅新增或内容变化时入队；远端状态未变的老条目每轮同步不再重复投递（worker 本身也有 queued 去重）。
		if s.deps.Embedding != nil && entry.Hash != "" && contentChanged {
			s.deps.Embedding.EnqueueEntries(ctx, feed.ID, []string{entry.Hash})
		}

		if idx, ok := stateIndex[targetEntryID]; ok {
			states[idx].newAlias = states[idx].newAlias || newAlias
		} else {
			stateIndex[targetEntryID] = len(states)
			states = append(states, entryState{entryID: targetEntryID, newAlias: newAlias})
		}
	}

	// 远端 read/starred 聚合应用：有 pending outbox 的条目不回声（用户本地意图优先）。
	if len(states) == 0 {
		return nil
	}
	ids := make([]int64, 0, len(states))
	for _, st := range states {
		ids = append(ids, st.entryID)
	}
	pending, err := s.deps.Sync.PendingOutboxEntryIDs(ctx, pluginID, ids)
	if err != nil {
		return err
	}

	for _, st := range states {
		links, err := s.deps.Sync.ListEntryLinksByEntryID(ctx, pluginID, st.entryID)
		if err != nil {
			return err
		}
		if len(links) == 0 || pending[st.entryID] {
			continue
		}
		// 读：所有别名都已读才算已读；星标：任一别名星标即星标。
		aggRead := true
		aggStar := false
		for _, l := range links {
			aggRead = aggRead && l.RemoteRead
			aggStar = aggStar || l.RemoteStarred
		}
		local, err := s.deps.Entries.GetByID(ctx, st.entryID)
		if errors.Is(err, sql.ErrNoRows) {
			continue
		}
		if err != nil {
			return fmt.Errorf("读取本地条目 %d 失败: %w", st.entryID, err)
		}

		if st.newAlias {
			// 新别名加入既有映射的本地 entry：以本地当前状态为准，不被新别名覆盖；
			// 聚合与本地不一致的维度入队本地状态 outbox，由 flush 扇出到全部别名收敛（自愈路径）。
			if aggRead != local.Read {
				action := plugin.SyncActionUnread
				if local.Read {
					action = plugin.SyncActionRead
				}
				if _, err := s.deps.Sync.EnqueueOutbox(ctx, pluginID, st.entryID, action, now); err != nil {
					return err
				}
			}
			if aggStar != local.Starred {
				action := plugin.SyncActionUnstar
				if local.Starred {
					action = plugin.SyncActionStar
				}
				if _, err := s.deps.Sync.EnqueueOutbox(ctx, pluginID, st.entryID, action, now); err != nil {
					return err
				}
			}
			continue
		}

		if aggRead != local.Read {
			if err := s.deps.Entries.UpdateReadStatus(ctx, st.entryID, aggRead); err != nil {
				return fmt.Errorf("应用远端已读状态失败: %w", err)
			}
		}
		if aggStar != local.Starred {
			if err := s.deps.Entries.UpdateStarredStatus(ctx, st.entryID, aggStar); err != nil {
				return fmt.Errorf("应用远端星标状态失败: %w", err)
			}
		}
	}
	return nil
}

// publishSyncSourceBulkChanged 一轮同步拉取结束后发一次 entries.bulk_changed 汇总事件：
// Count = 本轮新增 + 更新的条目数；本轮未触及任何条目时不发（周期自动同步的空轮不产生噪音）。
// 本路径沿用既有语义：不逐条投递 entry.created / entry.updated，仅靠本汇总事件告知订阅者。
func (s *syncSourceService) publishSyncSourceBulkChanged(touched map[int64]*syncFeedAccum) {
	var total int
	for _, accum := range touched {
		total += accum.newCount + accum.updatedCnt
	}
	if total <= 0 {
		return
	}
	publishEntriesBulkChanged("sync_source_pull", total, "sync_source")
}

// postProcessTouched 对本次同步触及的本地订阅走完既有后处理管道（刷新结果、规则、质量、图标）。
func (s *syncSourceService) postProcessTouched(ctx context.Context, touched map[int64]*syncFeedAccum, summary *SyncRunSummary) {
	for feedID, accum := range touched {
		summary.New[feedID] = accum.newCount
		summary.Updated[feedID] = accum.updatedCnt
		if s.ingest == nil {
			continue
		}
		feed, err := s.deps.Feeds.GetByID(ctx, feedID)
		if err != nil {
			continue
		}
		if accum.newCount > 0 || accum.updatedCnt > 0 {
			s.markSyncBadgeChanged(ctx, feed)
		}
		siteURL := ""
		if feed.SiteURL != nil {
			siteURL = *feed.SiteURL
		}
		s.ingest.postProcessSaved(ctx, feed, accum.newCount, accum.updatedCnt, accum.newEntries, siteURL, accum.iconURL)
	}
}

// markSyncBadgeChanged 在同步源拉到新条目/更新条目时刷新这条订阅的「同步源」徽标变化时间。
// 前端按 changedAt 把最新变化的徽标排到最前；sync 徽标是一次性动态，被用户看过消费后沉底，下一次条目更新会再次置顶。
// 补丁走仓库层按 key 更新，与插件动态状态的合并写回串行互斥，互不覆盖。
func (s *syncSourceService) markSyncBadgeChanged(ctx context.Context, feed model.Feed) {
	if s.deps.Sync == nil || s.deps.Feeds == nil || feed.ID == 0 {
		return
	}
	link, err := s.deps.Sync.GetFeedLinkByFeedID(ctx, feed.ID)
	if err != nil || link == nil || strings.TrimSpace(link.PluginID) == "" {
		return
	}
	changedAt := time.Now().UTC().Format(time.RFC3339Nano)
	if err := s.deps.Feeds.UpdateSyncBadgeChangedAt(ctx, feed.ID, "sync:"+link.PluginID, changedAt); err != nil {
		logger.Warn("mark sync badge changed failed", "module", "service", "action", "update", "resource", "feed_badge", "feed_id", feed.ID, "plugin", link.PluginID, "error", err)
	}
}

// waitFlushIdle 等正在进行的 outbox 推送结束（转换前确保没有并发 push 写回）。
func (s *syncSourceService) waitFlushIdle(ctx context.Context) error {
	for {
		s.flushMu.Lock()
		if !s.flushing {
			s.flushMu.Unlock()
			return nil
		}
		done := s.flushDone
		s.flushMu.Unlock()
		if done == nil {
			continue
		}
		select {
		case <-done:
		case <-ctx.Done():
			return ctx.Err()
		}
	}
}

// syncExclusions 当前插件已脱离同步源的订阅索引：按 remote key 与本地 feed id。
type syncExclusions struct {
	byKey  map[string]repository.PluginSyncDetachedFeed
	byFeed map[int64]repository.PluginSyncDetachedFeed
}

func (s *syncSourceService) loadExclusions(ctx context.Context, pluginID string) (syncExclusions, error) {
	ex := syncExclusions{
		byKey:  make(map[string]repository.PluginSyncDetachedFeed),
		byFeed: make(map[int64]repository.PluginSyncDetachedFeed),
	}
	items, err := s.deps.Sync.ListDetachedFeeds(ctx, pluginID)
	if err != nil {
		return ex, err
	}
	for _, item := range items {
		ex.byKey[item.RemoteFeedKey] = item
		ex.byFeed[item.FeedID] = item
	}
	return ex, nil
}

// activeFeedLinks 读取有效托管映射：过滤已脱离订阅（防漏删/遗留映射）并顺手清掉悬挂映射。
func (s *syncSourceService) activeFeedLinks(ctx context.Context, pluginID string) ([]repository.PluginSyncFeedLink, syncExclusions, error) {
	ex, err := s.loadExclusions(ctx, pluginID)
	if err != nil {
		return nil, ex, err
	}
	raw, err := s.deps.Sync.ListFeedLinks(ctx, pluginID)
	if err != nil {
		return nil, ex, err
	}
	links := make([]repository.PluginSyncFeedLink, 0, len(raw))
	for _, link := range raw {
		_, byKey := ex.byKey[link.RemoteFeedKey]
		_, byFeed := ex.byFeed[link.FeedID]
		if byKey || byFeed {
			if err := s.deps.Sync.DeleteFeedLink(ctx, pluginID, link.RemoteFeedKey); err != nil {
				return nil, ex, err
			}
			continue
		}
		links = append(links, link)
	}
	return links, ex, nil
}

// ConvertFeedToLocal 宿主原生单条转换：由宿主入口直接调用，不需要插件贡献或 hostOps。
// owner 自动取自当前托管映射；已经转换完成的本地订阅重复调用幂等成功。
func (s *syncSourceService) ConvertFeedToLocal(ctx context.Context, feedID int64) (model.Feed, error) {
	return s.convertManagedFeedToLocal(ctx, feedID, "")
}

// ConvertManagedFeedToLocal 带归属校验的单条转换（兼容旧调用/测试：ownerPluginID 必须与映射一致）。
func (s *syncSourceService) ConvertManagedFeedToLocal(ctx context.Context, feedID int64, ownerPluginID string) (model.Feed, error) {
	return s.convertManagedFeedToLocal(ctx, feedID, strings.TrimSpace(ownerPluginID))
}

func (s *syncSourceService) convertManagedFeedToLocal(ctx context.Context, feedID int64, ownerPluginID string) (model.Feed, error) {
	if s.deps.Sync == nil || s.deps.Feeds == nil {
		return model.Feed{}, errors.New("同步源存储未装配")
	}
	unlock, err := s.beginConvert(ctx)
	if err != nil {
		return model.Feed{}, err
	}
	defer unlock()

	feed, err := s.deps.Feeds.GetByID(ctx, feedID)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return model.Feed{}, ErrNotFound
		}
		return model.Feed{}, fmt.Errorf("读取订阅失败: %w", err)
	}
	// 幂等：已经转换完成的本地 RSS 再次调用直接成功，不再触碰数据。
	// 宿主原生入口没有插件归属参数：存在脱离记录（任意插件）即视为已转换，重复点击幂等。
	if feed.SourceType == model.FeedSourceRSS {
		detached, derr := s.deps.Sync.GetDetachedFeedByFeedID(ctx, feed.ID)
		if derr != nil {
			return model.Feed{}, fmt.Errorf("查询同步源脱离记录: %w", derr)
		}
		if detached != nil && (ownerPluginID == "" || detached.PluginID == ownerPluginID) {
			return feed, nil
		}
		return model.Feed{}, ErrFeedNotManaged
	}
	if feed.SourceType != model.FeedSourcePlugin {
		return model.Feed{}, ErrFeedNotManaged
	}
	link, err := s.deps.Sync.GetFeedLinkByFeedID(ctx, feed.ID)
	if err != nil {
		return model.Feed{}, fmt.Errorf("查询同步源订阅映射: %w", err)
	}
	if link == nil {
		return model.Feed{}, ErrFeedNotManaged
	}
	if ownerPluginID != "" && link.PluginID != ownerPluginID {
		return model.Feed{}, ErrFeedManagedByOtherPlugin
	}
	if err := s.deps.Sync.DetachFeedToLocal(ctx, link.PluginID, feed.ID, nowRFC3339()); err != nil {
		switch {
		case errors.Is(err, repository.ErrSyncFeedOwnershipMismatch):
			return model.Feed{}, ErrFeedManagedByOtherPlugin
		case errors.Is(err, repository.ErrSyncFeedNotManaged):
			return model.Feed{}, ErrFeedNotManaged
		default:
			return model.Feed{}, fmt.Errorf("转换本地订阅失败: %w", err)
		}
	}
	updated, err := s.deps.Feeds.GetByID(ctx, feed.ID)
	if err != nil {
		return model.Feed{}, fmt.Errorf("读取转换后的订阅失败: %w", err)
	}
	// 转换成功后触发一次本地 RSS 刷新（异步；失败只记日志，不回滚已完成的转换）。
	if s.deps.Refresh != nil {
		id := updated.ID
		go func() {
			rctx, cancel := context.WithTimeout(context.Background(), syncSourceMutationTimeout)
			defer cancel()
			if err := s.deps.Refresh.RefreshFeed(rctx, id); err != nil {
				logger.Warn("转换后的订阅本地刷新失败", "module", "plugin_sync", "action", "convert", "resource", "feed", "feed_id", id, "error", err.Error())
			}
		}()
	}
	return updated, nil
}

// ConvertAllManagedFeedsToLocal 宿主原生批量转换：一次事务把该插件当前托管的全部订阅
// 脱离为本地 RSS（逐条复用单条脱离逻辑），任一条失败整体回滚、不丢订阅。
// 与单条转换共用 convertMu/opMu/converting：等待进行中的同步与 outbox flush 完成，
// 期间阻止新同步启动；全程零远端请求。成功后异步触发一次范围刷新（RefreshFeeds），
// 由刷新服务统一的并发上限与同主机限流控制，避免批量转换后一次打爆来源站。
func (s *syncSourceService) ConvertAllManagedFeedsToLocal(ctx context.Context, pluginID string) (ConvertAllToLocalResult, error) {
	if s.deps.Sync == nil || s.deps.Feeds == nil {
		return ConvertAllToLocalResult{}, errors.New("同步源存储未装配")
	}
	pluginID = strings.TrimSpace(pluginID)
	if pluginID == "" {
		return ConvertAllToLocalResult{}, ErrInvalid
	}
	unlock, err := s.beginConvert(ctx)
	if err != nil {
		return ConvertAllToLocalResult{}, err
	}
	defer unlock()

	feedIDs, err := s.deps.Sync.DetachAllFeedsToLocal(ctx, pluginID, nowRFC3339())
	if err != nil {
		switch {
		case errors.Is(err, repository.ErrSyncFeedOwnershipMismatch):
			return ConvertAllToLocalResult{}, ErrFeedManagedByOtherPlugin
		case errors.Is(err, repository.ErrSyncFeedNotManaged):
			return ConvertAllToLocalResult{}, ErrFeedNotManaged
		default:
			return ConvertAllToLocalResult{}, fmt.Errorf("批量转换本地订阅失败: %w", err)
		}
	}
	result := ConvertAllToLocalResult{
		PluginID:  pluginID,
		Converted: len(feedIDs),
		FeedIDs:   feedIDs,
	}
	if len(feedIDs) > 0 && s.deps.Refresh != nil {
		s.refreshConvertedFeedsAsync(feedIDs)
	}
	return result, nil
}

// ManagedFeedCounts 按插件统计当前有效托管订阅数（已脱离的不计入）。
func (s *syncSourceService) ManagedFeedCounts(ctx context.Context) (map[string]int, error) {
	if s.deps.Sync == nil {
		return map[string]int{}, nil
	}
	counts, err := s.deps.Sync.CountFeedLinksByPlugin(ctx)
	if err != nil {
		return nil, fmt.Errorf("统计托管订阅失败: %w", err)
	}
	if counts == nil {
		counts = map[string]int{}
	}
	return counts, nil
}

// beginConvert 获取转换独占权：串行化所有转换（convertMu），等待正在运行的同步/flush
// 释放 opMu，同时置 converting 阻止新同步启动。返回的 release 必须 defer 调用。
func (s *syncSourceService) beginConvert(ctx context.Context) (func(), error) {
	s.convertMu.Lock()
	s.runMu.Lock()
	s.converting = true
	s.runMu.Unlock()
	release := func() {
		s.runMu.Lock()
		s.converting = false
		s.runMu.Unlock()
		s.convertMu.Unlock()
	}
	s.opMu.Lock()
	if err := s.waitFlushIdle(ctx); err != nil {
		s.opMu.Unlock()
		release()
		return nil, err
	}
	return func() {
		s.opMu.Unlock()
		release()
	}, nil
}

// refreshConvertedFeedsAsync 批量转换完成后的本地刷新：用刷新服务的范围刷新入口
// （共享全局刷新闸门 + 并发上限 + 同主机限流），一次覆盖全部已转换订阅。
// 若此刻已有刷新在跑，按 1s 间隔排队等待全局闸门释放（最多等到总超时），不另开并发抓取；
// 非闸门错误只记日志（定时刷新会接着抓取）。
func (s *syncSourceService) refreshConvertedFeedsAsync(feedIDs []int64) {
	ids := append([]int64(nil), feedIDs...)
	go func() {
		deadline := time.Now().Add(syncSourceBatchRefreshTimeout)
		for {
			remaining := time.Until(deadline)
			if remaining <= 0 {
				logger.Warn("批量转换后的本地刷新排队超时", "module", "plugin_sync", "action", "convert_all", "resource", "feed", "count", len(ids))
				return
			}
			rctx, cancel := context.WithTimeout(context.Background(), remaining)
			err := s.deps.Refresh.RefreshFeeds(rctx, ids)
			cancel()
			if err == nil {
				return
			}
			if errors.Is(err, ErrAlreadyRefreshing) {
				wait := time.Until(deadline)
				if wait <= 0 {
					continue
				}
				if wait > syncSourceBatchRefreshRetryInterval {
					wait = syncSourceBatchRefreshRetryInterval
				}
				time.Sleep(wait)
				continue
			}
			logger.Warn("批量转换后的本地刷新失败", "module", "plugin_sync", "action", "convert_all", "resource", "feed", "count", len(ids), "error", err.Error())
			return
		}
	}()
}

// reconcileFeeds ReplaceFeeds=true 的全量对账：建/更新/接管/删除本地订阅，写映射。
func (s *syncSourceService) reconcileFeeds(ctx context.Context, pluginID string, remoteFeeds []plugin.SyncFeed, warn func(string, ...interface{})) error {
	now := nowRFC3339()
	links, ex, err := s.activeFeedLinks(ctx, pluginID)
	if err != nil {
		return err
	}
	linkByKey := make(map[string]repository.PluginSyncFeedLink, len(links))
	for _, link := range links {
		linkByKey[link.RemoteFeedKey] = link
	}
	seen := make(map[string]bool, len(remoteFeeds))

	for _, remote := range remoteFeeds {
		key := strings.TrimSpace(remote.Key)
		if key == "" {
			warn("远端订阅缺少 key，已跳过")
			continue
		}
		// 已脱离同步源的同 remote key：完全忽略，不 apply、不接管、不重建映射；
		// 即使远端 URL/标题/字段发生变化也不影响已转换的本地订阅。
		if _, detached := ex.byKey[key]; detached {
			continue
		}
		if seen[key] {
			warn("远端订阅 key %s 重复，后出现的已跳过", key)
			continue
		}
		remoteURL := strings.TrimSpace(remote.URL)
		if remoteURL == "" {
			warn("远端订阅 %s 缺少 url，已跳过", key)
			continue
		}
		remoteURL = s.dedupeFeedURL(remoteURL)
		folderID, err := s.ensureFolder(ctx, remote.Folder)
		if err != nil {
			return err
		}

		if link, ok := linkByKey[key]; ok {
			feed, gerr := s.deps.Feeds.GetByID(ctx, link.FeedID)
			if gerr == nil {
				okUpdate, uerr := s.applyRemoteFeed(ctx, &feed, remote, remoteURL, folderID, warn)
				if uerr != nil {
					return uerr
				}
				if okUpdate {
					if _, err := s.deps.Feeds.Update(ctx, feed); err != nil {
						return fmt.Errorf("更新本地订阅 %d 失败: %w", feed.ID, err)
					}
				}
				seen[key] = true
				continue
			}
			if !errors.Is(gerr, sql.ErrNoRows) {
				return gerr
			}
			// 本地 feed 已不存在：清掉悬挂映射后按新订阅处理。
			_ = s.deps.Sync.DeleteFeedLink(ctx, pluginID, key)
			delete(linkByKey, key)
		}

		existing, err := s.deps.Feeds.FindByURL(ctx, remoteURL)
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			return err
		}
		if existing != nil {
			// 已脱离同步源的本地订阅：同 URL 的新 remote key 也不得接管（按冲突跳过）。
			detached, derr := s.deps.Sync.GetDetachedFeedByFeedID(ctx, existing.ID)
			if derr != nil {
				return derr
			}
			if detached != nil {
				warn("远端订阅 %s 与已脱离同步源的本地订阅 %d URL 冲突，已跳过", key, existing.ID)
				continue
			}
		}
		if existing == nil {
			feed := model.Feed{
				Title:       syncFeedTitle(remote, remoteURL),
				URL:         remoteURL,
				SiteURL:     nonEmptyStringPtr(remote.SiteURL),
				Description: nonEmptyStringPtr(remote.Description),
				FolderID:    folderID,
				Type:        syncFeedType(remote.Type),
				SourceType:  model.FeedSourcePlugin,
				SyncFields:  cloneStringMap(remote.Fields),
			}
			created, cerr := s.deps.Feeds.Create(ctx, feed)
			if cerr != nil {
				// 并发下唯一约束撞车等：记 warning 跳过，不拖垮整轮对账。
				warn("创建远端订阅 %s 失败: %v", key, cerr)
				continue
			}
			s.applyRemoteIcon(ctx, &created, remote, true, warn)
			if err := s.deps.Sync.UpsertFeedLink(ctx, pluginID, key, created.ID, now); err != nil {
				return err
			}
			seen[key] = true
			continue
		}

		otherLink, err := s.deps.Sync.GetFeedLinkByFeedID(ctx, existing.ID)
		if err != nil {
			return err
		}
		if otherLink != nil {
			warn("远端订阅 %s 与已归属同步源 %s 的本地订阅冲突，已跳过", key, otherLink.PluginID)
			continue
		}
		if existing.SourceType == model.FeedSourceRSS || existing.SourceType == "" {
			// 接管既有 RSS 订阅：改 source_type='plugin'，保留既有条目与本地展示设置。
			existing.SourceType = model.FeedSourcePlugin
			okUpdate, uerr := s.applyRemoteFeed(ctx, existing, remote, remoteURL, folderID, warn)
			if uerr != nil {
				return uerr
			}
			if okUpdate {
				if _, err := s.deps.Feeds.Update(ctx, *existing); err != nil {
					return fmt.Errorf("接管本地订阅 %d 失败: %w", existing.ID, err)
				}
			}
			if err := s.deps.Sync.UpsertFeedLink(ctx, pluginID, key, existing.ID, now); err != nil {
				return err
			}
			seen[key] = true
			continue
		}
		warn("远端订阅 %s 与本地非 RSS 订阅 %d（source_type=%s）URL 冲突，已跳过", key, existing.ID, existing.SourceType)
	}

	// 远端缺失的订阅：删除本地 feed（级联清理条目、映射与 outbox）。
	for _, link := range links {
		if seen[link.RemoteFeedKey] {
			continue
		}
		if err := s.deps.Feeds.Delete(ctx, link.FeedID); err != nil {
			return fmt.Errorf("删除远端已移除的本地订阅 %d 失败: %w", link.FeedID, err)
		}
		if err := s.deps.Sync.DeleteFeedLink(ctx, pluginID, link.RemoteFeedKey); err != nil {
			return err
		}
	}
	return nil
}

// dedupeFeedURL 归一同 URL 变体（去首尾空白；URL 唯一约束按原串比较，避免大小写域名造成重复）。
func (s *syncSourceService) dedupeFeedURL(raw string) string {
	return strings.TrimSpace(raw)
}

// applyRemoteFeed 把远端订阅字段应用到本地 feed；URL 变更撞到他 feed 的 UNIQUE 时跳过该 feed 并记 warning。
func (s *syncSourceService) applyRemoteFeed(ctx context.Context, feed *model.Feed, remote plugin.SyncFeed, remoteURL string, folderID *int64, warn func(string, ...interface{})) (bool, error) {
	if remoteURL != feed.URL {
		conflict, err := s.deps.Feeds.FindByURL(ctx, remoteURL)
		if err != nil && !errors.Is(err, sql.ErrNoRows) {
			return false, err
		}
		if conflict != nil && conflict.ID != feed.ID {
			warn("远端订阅 %s 的 URL 与本地订阅 %d 冲突，已跳过该订阅", strings.TrimSpace(remote.Key), conflict.ID)
			return false, nil
		}
		feed.URL = remoteURL
	}
	if title := strings.TrimSpace(remote.Title); title != "" {
		feed.Title = title
	}
	if site := strings.TrimSpace(remote.SiteURL); site != "" {
		feed.SiteURL = &site
	}
	if desc := strings.TrimSpace(remote.Description); desc != "" {
		feed.Description = &desc
	}
	// 额外字段：远端返回非 nil（含空 map）即整体覆盖；nil 保留本地既有值。
	if remote.Fields != nil {
		feed.SyncFields = cloneStringMap(remote.Fields)
	}
	feed.FolderID = folderID
	s.applyRemoteIcon(ctx, feed, remote, false, warn)
	return true, nil
}

// localRemoteIconHashes 汇总宿主侧当前已落盘的远端图标哈希（key = 远端 feed key），
// 随 pull 请求下发给插件，避免每轮重复拉取/传输未变化的图标。
func (s *syncSourceService) localRemoteIconHashes(ctx context.Context, pluginID string) map[string]string {
	if s.deps.Sync == nil || s.deps.Feeds == nil || s.deps.Icons == nil {
		return nil
	}
	links, _, err := s.activeFeedLinks(ctx, pluginID)
	if err != nil || len(links) == 0 {
		return nil
	}
	out := make(map[string]string, len(links))
	for _, link := range links {
		feed, gerr := s.deps.Feeds.GetByID(ctx, link.FeedID)
		if gerr != nil || feed.IconPath == nil || strings.TrimSpace(*feed.IconPath) == "" {
			continue
		}
		if hash := s.deps.Icons.RemoteIconHash(*feed.IconPath); hash != "" {
			out[link.RemoteFeedKey] = hash
		}
	}
	if len(out) == 0 {
		return nil
	}
	return out
}

// applyRemoteIcon 处理同步源随订阅下发的远端图标：校验/落盘/防覆盖/清理回落 favicon。
// 图标失败只记 warning，绝不阻断订阅与条目同步。
func (s *syncSourceService) applyRemoteIcon(ctx context.Context, feed *model.Feed, remote plugin.SyncFeed, allowFallback bool, warn func(string, ...interface{})) {
	key := strings.TrimSpace(remote.Key)
	remoteHash := strings.ToLower(strings.TrimSpace(remote.IconHash))
	iconData := strings.TrimSpace(remote.IconData)
	current := ""
	if feed.IconPath != nil {
		current = strings.TrimSpace(*feed.IconPath)
	}

	if iconData != "" {
		if s.deps.Icons == nil {
			return
		}
		data, err := base64.StdEncoding.DecodeString(iconData)
		if err != nil {
			warn("远端订阅 %s 的图标数据编码无效，已忽略", key)
			if allowFallback {
				s.ensureFallbackIcon(ctx, feed)
			}
			return
		}
		filename, err := s.deps.Icons.SaveRemoteIcon(feed.ID, remoteHash, remote.IconMimeType, data)
		if err != nil {
			logger.Warn("同步源远端图标被拒绝", "module", "plugin_sync", "feed_key", key, "error", err.Error())
			warn("远端订阅 %s 的图标无效或超出限制，已保留原图标/回落 favicon", key)
			if allowFallback {
				s.ensureFallbackIcon(ctx, feed)
			}
			return
		}
		if filename != current {
			if err := s.setFeedIconPath(ctx, feed, filename); err != nil {
				warn("更新远端订阅 %s 的图标失败: %v", key, err)
			}
		}
		return
	}

	if remoteHash != "" {
		// 插件声明宿主已持有该哈希（未重复携带数据）：本地文件名匹配就保留；不匹配保持原图标等下一轮补发。
		if remoteIconHashFromName(current) == remoteHash {
			return
		}
		return
	}

	// 远端当前没有图标（或本轮未取到）：清掉此前同步的远端图标，回落 favicon 兜底。
	if current != "" && isRemoteIconPath(current) {
		if err := s.setFeedIconPath(ctx, feed, ""); err != nil {
			warn("清理远端订阅 %s 的旧图标失败: %v", key, err)
			return
		}
		s.ensureFallbackIcon(ctx, feed)
		return
	}
	if allowFallback {
		s.ensureFallbackIcon(ctx, feed)
	}
}

func (s *syncSourceService) setFeedIconPath(ctx context.Context, feed *model.Feed, path string) error {
	if feed == nil {
		return nil
	}
	if feed.ID > 0 && s.deps.Feeds != nil {
		if err := s.deps.Feeds.UpdateIconPath(ctx, feed.ID, path); err != nil {
			return err
		}
	}
	if path == "" {
		feed.IconPath = nil
	} else {
		p := path
		feed.IconPath = &p
	}
	return nil
}

func (s *syncSourceService) ensureFallbackIcon(ctx context.Context, feed *model.Feed) {
	if s.deps.Icons == nil || feed == nil || feed.ID <= 0 {
		return
	}
	if feed.IconPath != nil && strings.TrimSpace(*feed.IconPath) != "" {
		return
	}
	siteURL := ""
	if feed.SiteURL != nil {
		siteURL = strings.TrimSpace(*feed.SiteURL)
	}
	if siteURL == "" {
		siteURL = strings.TrimSpace(feed.URL)
	}
	s.deps.Icons.EnqueueIconFetch(feed.ID, "", siteURL)
}

// ensureFolder 按名创建/复用文件夹（空名 → 根目录 nil；文件夹类型 article）。
func (s *syncSourceService) ensureFolder(ctx context.Context, rawName string) (*int64, error) {
	name := strings.TrimSpace(rawName)
	if name == "" {
		return nil, nil
	}
	folder, err := s.deps.Folders.FindByName(ctx, name, nil)
	if err != nil && !errors.Is(err, sql.ErrNoRows) {
		return nil, err
	}
	if folder != nil {
		id := folder.ID
		return &id, nil
	}
	created, err := s.deps.Folders.Create(ctx, name, nil, "article")
	if err != nil {
		return nil, fmt.Errorf("创建文件夹 %q 失败: %w", name, err)
	}
	id := created.ID
	return &id, nil
}

func syncFeedTitle(remote plugin.SyncFeed, fallbackURL string) string {
	if title := strings.TrimSpace(remote.Title); title != "" {
		return title
	}
	return fallbackFeedTitle(fallbackURL, strings.TrimSpace(remote.SiteURL))
}

func syncFeedType(raw string) string {
	switch t := strings.TrimSpace(raw); t {
	case "article", "picture", "video", "podcast", "notification":
		return t
	default:
		return "article"
	}
}

func nonEmptyStringPtr(raw string) *string {
	trimmed := strings.TrimSpace(raw)
	if trimmed == "" {
		return nil
	}
	return &trimmed
}

// configuredPluginID 只读当前选中的同步源插件 id（入队口用；不可用时返回空串）。
func (s *syncSourceService) configuredPluginID(ctx context.Context) string {
	target := s.resolve(ctx)
	if !target.Configured {
		return ""
	}
	return target.PluginID
}

// EnqueueEntryAction 用户显式已读/未读/星标操作入队（仅已映射到当前同步源的条目）。
func (s *syncSourceService) EnqueueEntryAction(ctx context.Context, entryID int64, action string) {
	pluginID := s.configuredPluginID(ctx)
	if pluginID == "" {
		return
	}
	enqueued, err := s.deps.Sync.EnqueueOutbox(ctx, pluginID, entryID, action, nowRFC3339())
	if err != nil {
		logger.Warn("同步源 outbox 入队失败", "module", "plugin_sync", "pluginId", pluginID, "entryId", entryID, "error", err.Error())
		return
	}
	if enqueued {
		s.scheduleFlush(pluginID)
	}
}

// EnqueueEntriesAction 批量状态操作入队（批量已读/未读）。
func (s *syncSourceService) EnqueueEntriesAction(ctx context.Context, entryIDs []int64, action string) {
	if len(entryIDs) == 0 {
		return
	}
	pluginID := s.configuredPluginID(ctx)
	if pluginID == "" {
		return
	}
	now := nowRFC3339()
	changed := false
	for _, id := range entryIDs {
		enqueued, err := s.deps.Sync.EnqueueOutbox(ctx, pluginID, id, action, now)
		if err != nil {
			logger.Warn("同步源 outbox 入队失败", "module", "plugin_sync", "pluginId", pluginID, "entryId", id, "error", err.Error())
			continue
		}
		if enqueued {
			changed = true
		}
	}
	if changed {
		s.scheduleFlush(pluginID)
	}
}

// EnqueueReadForScope 按列表筛选口径批量入队 read（必须在本地置已读之前调用）。
func (s *syncSourceService) EnqueueReadForScope(ctx context.Context, filter repository.EntryListFilter) {
	pluginID := s.configuredPluginID(ctx)
	if pluginID == "" {
		return
	}
	affected, err := s.deps.Sync.EnqueueReadForFilter(ctx, pluginID, filter, nowRFC3339())
	if err != nil {
		logger.Warn("同步源 outbox 批量入队失败", "module", "plugin_sync", "pluginId", pluginID, "error", err.Error())
		return
	}
	if affected > 0 {
		s.scheduleFlush(pluginID)
	}
}

// scheduleFlush 去抖调度 push：同插件短时间多次操作合并成一次 push。
func (s *syncSourceService) scheduleFlush(pluginID string) {
	if pluginID == "" {
		return
	}
	s.timerMu.Lock()
	defer s.timerMu.Unlock()
	if s.timer != nil {
		s.timer.Stop()
	}
	s.timer = time.AfterFunc(s.flushDebounce, func() {
		ctx, cancel := context.WithTimeout(context.Background(), syncSourceCapabilityTimeout)
		defer cancel()
		if err := s.FlushOutbox(ctx, pluginID); err != nil {
			logger.Warn("同步源 outbox 推送失败", "module", "plugin_sync", "pluginId", pluginID, "error", err.Error())
		}
	})
}

// FlushOutbox 把该插件的待回写队列分批 push 给插件；失败保留行等待下次重试。
// pull 在跑时直接返回（pull 结束时会由 runSync 调 flushOutboxNow 再推一轮，自然合并）。
func (s *syncSourceService) FlushOutbox(ctx context.Context, pluginID string) error {
	if pluginID == "" || s.deps.Sync == nil {
		return nil
	}
	if s.IsSyncing() || s.isConverting() || s.isFeedsSyncing() {
		return nil
	}
	return s.flushOutboxNow(ctx, pluginID)
}

// flushOutboxNow 实际执行 push（不检查 IsSyncing；由 FlushOutbox 与 runSync 收尾调用）。
func (s *syncSourceService) flushOutboxNow(ctx context.Context, pluginID string) error {
	if pluginID == "" || s.deps.Sync == nil {
		return nil
	}
	invoker, ok := s.deps.Plugins.(capabilityInvoker)
	if !ok {
		return errors.New("插件服务不支持能力派发")
	}
	s.flushMu.Lock()
	if s.flushing {
		s.flushMu.Unlock()
		return nil
	}
	s.flushing = true
	done := make(chan struct{})
	s.flushDone = done
	s.flushMu.Unlock()
	// 与轻量元数据同步互斥：若占用 flushing 后发现有轻量同步刚启动，让出并直接返回（不等待）。
	if s.isFeedsSyncing() {
		s.flushMu.Lock()
		s.flushing = false
		s.flushDone = nil
		close(done)
		s.flushMu.Unlock()
		return nil
	}
	defer func() {
		s.flushMu.Lock()
		s.flushing = false
		s.flushDone = nil
		close(done)
		s.flushMu.Unlock()
	}()

	for round := 0; round < syncSourceOutboxMaxRounds; round++ {
		items, err := s.deps.Sync.ListOutbox(ctx, pluginID, syncSourceOutboxBatchSize)
		if err != nil {
			return err
		}
		if len(items) == 0 {
			return nil
		}

		// 每个父 outbox 行展开全部别名；(EntryKey, Action) 复合键归类，status / star 互不串维度。
		type pushOutcome struct {
			item    repository.PluginSyncOutboxItem
			aliases []string
		}
		outcomes := make([]pushOutcome, 0, len(items))
		changes := make([]plugin.SyncChange, 0, len(items))
		seenChange := make(map[outboxPushKey]bool, len(items))

		for _, item := range items {
			aliases, err := s.deps.Sync.ListEntryLinksByEntryID(ctx, pluginID, item.EntryID)
			if err != nil {
				return err
			}
			if len(aliases) == 0 {
				// 全部别名映射已不存在（悬挂 outbox）：清理父行。
				_ = s.deps.Sync.DeleteOutbox(ctx, pluginID, item.EntryID)
				continue
			}
			aliasKeys := make([]string, 0, len(aliases))
			seenAlias := make(map[string]bool, len(aliases))
			for _, a := range aliases {
				if seenAlias[a.RemoteEntryKey] {
					continue
				}
				seenAlias[a.RemoteEntryKey] = true
				aliasKeys = append(aliasKeys, a.RemoteEntryKey)
				key := outboxPushKey{entryKey: a.RemoteEntryKey, action: item.Action}
				if !seenChange[key] {
					seenChange[key] = true
					changes = append(changes, plugin.SyncChange{EntryKey: a.RemoteEntryKey, Action: item.Action})
				}
			}
			outcomes = append(outcomes, pushOutcome{item: item, aliases: aliasKeys})
		}
		if len(changes) == 0 {
			continue
		}

		payload, err := json.Marshal(plugin.SyncRequest{Op: plugin.SyncOpPush, Changes: changes})
		if err != nil {
			return err
		}
		pushCtx, cancel := context.WithTimeout(ctx, s.invokeTimeout)
		result, err := invoker.InvokeCapability(pushCtx, pluginID, plugin.CapabilityKeySyncSource, payload)
		cancel()
		if err != nil {
			// 调用层失败：每个父行记一次失败并保留；不删任何映射/父行。
			for _, oc := range outcomes {
				_ = s.deps.Sync.RecordOutboxFailure(ctx, pluginID, oc.item.EntryID, oc.item.Action, oc.item.Kind, err.Error())
			}
			return fmt.Errorf("同步源 push 调用失败: %w", err)
		}
		var resp plugin.SyncResponse
		if len(result.Payload) > 0 {
			if err := json.Unmarshal(result.Payload, &resp); err != nil {
				for _, oc := range outcomes {
					_ = s.deps.Sync.RecordOutboxFailure(ctx, pluginID, oc.item.EntryID, oc.item.Action, oc.item.Kind, "push 响应解析失败")
				}
				return fmt.Errorf("同步源 push 响应解析失败: %w", err)
			}
		}
		if resp.Push == nil {
			for _, oc := range outcomes {
				_ = s.deps.Sync.RecordOutboxFailure(ctx, pluginID, oc.item.EntryID, oc.item.Action, oc.item.Kind, "push 响应缺少 push 字段")
			}
			return errors.New("同步源 push 响应缺少 push 字段")
		}

		accepted := make(map[outboxPushKey]bool)
		notFound := make(map[outboxPushKey]bool)
		failed := make(map[outboxPushKey]string)
		for _, acceptedChange := range resp.Push.Accepted {
			accepted[outboxPushKey{entryKey: acceptedChange.EntryKey, action: acceptedChange.Action}] = true
		}
		for _, f := range resp.Push.Failed {
			key := outboxPushKey{entryKey: f.EntryKey, action: f.Action}
			if strings.TrimSpace(f.Code) == plugin.SyncErrorCodeNotFound {
				notFound[key] = true
				continue
			}
			errMsg := strings.TrimSpace(f.Error)
			if errMsg == "" {
				errMsg = "插件回报失败"
			}
			failed[key] = errMsg
		}
		// 插件未回报的 change 按失败处理。
		for _, ch := range changes {
			key := outboxPushKey{entryKey: ch.EntryKey, action: ch.Action}
			if accepted[key] || notFound[key] {
				continue
			}
			if _, ok := failed[key]; !ok {
				failed[key] = "插件未回报该条结果"
			}
		}

		deleted := 0
		for _, oc := range outcomes {
			converged := true
			var errMsgs []string
			for _, alias := range oc.aliases {
				key := outboxPushKey{entryKey: alias, action: oc.item.Action}
				switch {
				case accepted[key]:
					_ = s.deps.Sync.MarkEntryLinkRemoteState(ctx, pluginID, alias, oc.item.Action)
				case notFound[key]:
					// 远端条目已删除：清理该别名映射，视为该别名已收敛；其它别名继续。
					_ = s.deps.Sync.DeleteEntryLink(ctx, pluginID, alias)
				default:
					converged = false
					if msg, ok := failed[key]; ok {
						errMsgs = append(errMsgs, alias+": "+msg)
					}
				}
			}
			if converged {
				ok, err := s.deps.Sync.MarkOutboxAccepted(ctx, pluginID, oc.item.EntryID, oc.item.Action, oc.item.Kind)
				if err != nil {
					return err
				}
				if ok {
					deleted++
				}
				continue
			}
			// 还有未收敛别名：保留父 outbox，记一次失败；不删其它别名映射，也不动其它维度行。
			msg := strings.Join(errMsgs, "; ")
			if msg == "" {
				msg = "插件回报失败"
			}
			if err := s.deps.Sync.RecordOutboxFailure(ctx, pluginID, oc.item.EntryID, oc.item.Action, oc.item.Kind, msg); err != nil {
				return err
			}
		}
		if deleted == 0 {
			// 这一批没有成功删除任何行：停手，等下次触发重试，避免空转。
			return nil
		}
	}
	return nil
}

// outboxPushKey push 归类复合键：同一远端 EntryKey 的 status / star 两条 change 必须独立归类。
type outboxPushKey struct {
	entryKey string
	action   string
}
