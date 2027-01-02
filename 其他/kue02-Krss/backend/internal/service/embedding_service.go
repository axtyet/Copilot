package service

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"math"
	"net/http"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/internal/service/ai"
	"krss/backend/pkg/logger"
)

// 语义检索（issue #23）：embedding 向量化 + 后台索引 + 语义搜索 / 找相似。
//
// 设计要点（详见 docs/dev/设计-语义检索-embedding选型-20261231.md）：
//   - 向量存储走 modernc.org/sqlite 内置的 sqlite-vec（vec0 虚拟表 vec_entries，同库同文件，无 CGO）；
//   - embedding 走唯一的 OpenAI 兼容 /embeddings 客户端（覆盖 OpenAI / 百炼 / 硅基流动 / Ollama / LM Studio / TEI）；
//     场景 ai.scene_embedding 只接受 openai / compatible 提供商，留空 = 不启用，不会拿聊天模型去调 embeddings；
//   - 留空时若插件系统里选中了 embedding 类型的 Provider（插件契约 embedding.generate），回退用它；
//   - 失败自动降级：搜索接口由 handler 回退关键词并标 degraded；入库与后台 worker 失败只记账 / 退避重试，不阻塞；
//   - 换模型 / 维度变化 = 全量重建（不同模型向量不能混用，硬约束）。

// 场景 / 参数键（keyAISceneEmbedding、keyAIEmbeddingScopeDays 等）与设置服务共用 settings_service.go 里的常量；
// 这里只补 embedding 派生的索引元数据键。
const (
	keyAIEmbeddingModel     = "ai.embedding_model"
	keyAIEmbeddingDim       = "ai.embedding_dim"
	keyAIEmbeddingProviders = "ai.providers"
)

const (
	// DefaultEmbeddingScopeDays 默认只向量化最近 90 天的条目（0 = 不限）。
	DefaultEmbeddingScopeDays = 90
	// DefaultEmbeddingMaxEntries 向量总量上限（防呆：20k × 1024 维约 85MB 库文件）。
	DefaultEmbeddingMaxEntries = 20000
	// DefaultEmbeddingBatchSize 每次 /embeddings 调用的条数（DashScope text-embedding-v4 单次最多 10 行）。
	DefaultEmbeddingBatchSize = 10
	// MaxEmbeddingBatchSize 单批上限（OpenAI 支持更大，但没必要；避免单次请求 body / 超时过大）。
	MaxEmbeddingBatchSize = 64
	// DefaultEmbeddingMinSimilarity 语义搜索最低相似度（0 = 不过滤）。
	DefaultEmbeddingMinSimilarity = 0.30
	embeddingQueryCacheTTL        = 5 * time.Minute
	embeddingQueryCacheSize       = 32
	embeddingMaxKNN               = 200
	embeddingQueueCap             = 50000
	defaultEmbeddingSweepInterval = time.Minute
	defaultEmbeddingReqTimeout    = 60 * time.Second
)

// defaultEmbeddingRetryDelays 重试退避档位：1/2/4/8 分钟，共 5 次尝试（首次 + 4 次退避重试）。
var defaultEmbeddingRetryDelays = []time.Duration{
	time.Minute, 2 * time.Minute, 4 * time.Minute, 8 * time.Minute,
}

// embeddingReindexConcurrency 限制正文 / 摘要变更触发的异步重嵌入 goroutine 并发。
const embeddingReindexConcurrency = 32

var embeddingReindexSem = make(chan struct{}, embeddingReindexConcurrency)

// EntryEmbeddingEnqueuer 入库路径把新条目投递进语义索引队列的窄接口。
// refresh_service.saveEntries / feed_service.Add / 同步源入库在保存后调用。
type EntryEmbeddingEnqueuer interface {
	EnqueueEntries(ctx context.Context, feedID int64, hashes []string)
}

// SemanticSearchParams 语义搜索参数（范围过滤与关键词搜索同口径）。
type SemanticSearchParams struct {
	Query       string
	Limit       int
	Offset      int
	FeedID      *int64
	UnreadOnly  bool
	StarredOnly bool
	// PublishedAfter 可选时间下界（发布时间，缺失时落 created_at）：下推到 vec0 元数据过滤，
	// 避免出范围条目占用 KNN 名额（MCP search_semantic 的 days 参数走这里）。
	PublishedAfter *time.Time
}

// SemanticSearchHit 一条语义命中：条目 + 相似度（1 - cosine 距离，越大越像）。
type SemanticSearchHit struct {
	Entry model.Entry
	Score float64
}

// SemanticSearchResult 语义检索结果。
type SemanticSearchResult struct {
	Hits  []SemanticSearchHit
	Total int
}

// EmbeddingStatus 语义索引状态（设置页状态卡 + 诊断用）。
type EmbeddingStatus struct {
	Configured    bool    `json:"configured"`
	Ready         bool    `json:"ready"`
	Source        string  `json:"source,omitempty"`
	ProviderName  string  `json:"providerName,omitempty"`
	Model         string  `json:"model,omitempty"`
	Dim           int     `json:"dim"`
	Embedded      int     `json:"embedded"`
	Failed        int     `json:"failed"`
	Pending       int     `json:"pending"`
	LimitReached  bool    `json:"limitReached"`
	NeedsRebuild  bool    `json:"needsRebuild"`
	Running       bool    `json:"running"`
	ScopeDays     int     `json:"scopeDays"`
	MaxEntries    int     `json:"maxEntries"`
	BatchSize     int     `json:"batchSize"`
	TextChars     int     `json:"textChars"`
	QueryPrefix   string  `json:"queryPrefix"`
	DocPrefix     string  `json:"docPrefix"`
	MinSimilarity float64 `json:"minSimilarity"`
	LastError     string  `json:"lastError,omitempty"`
	LastErrorAt   string  `json:"lastErrorAt,omitempty"`
	Reason        string  `json:"reason,omitempty"`
	Message       string  `json:"message,omitempty"`
}

// EmbeddingRebuildResult 重建索引的即时结果（后续向量化在后台继续）。
type EmbeddingRebuildResult struct {
	Queued int    `json:"queued"`
	Dim    int    `json:"dim"`
	Model  string `json:"model"`
}

// EmbeddingUnavailableError 语义检索不可用（带机器可读原因码，handler 据此回退 / 前端据此提示）。
type EmbeddingUnavailableError struct {
	Reason  string
	Message string
}

func (e *EmbeddingUnavailableError) Error() string {
	if e.Message != "" {
		return e.Message
	}
	return "semantic search unavailable: " + e.Reason
}

// EmbeddingErrorReason 取语义检索错误的机器可读原因码；不是 EmbeddingUnavailableError 时返回空串。
func EmbeddingErrorReason(err error) string {
	var unavailable *EmbeddingUnavailableError
	if errors.As(err, &unavailable) {
		return unavailable.Reason
	}
	return ""
}

func embeddingUnavailable(reason, message string) error {
	return &EmbeddingUnavailableError{Reason: reason, Message: message}
}

// embeddingEntryTimestamp 写入 vec0 元数据的时间戳：优先 published_at，缺失时回落 created_at（与范围查询口径一致）。
func embeddingEntryTimestamp(entry model.Entry) int64 {
	if entry.PublishedAt != nil && !entry.PublishedAt.IsZero() {
		return entry.PublishedAt.Unix()
	}
	if !entry.CreatedAt.IsZero() {
		return entry.CreatedAt.Unix()
	}
	return 0
}

// EmbeddingServiceDeps 语义检索服务依赖。
// EmbeddingSummarySource 取条目最近一条 AI 摘要正文（可选依赖；未装配时嵌入文本只含标题+正文）。
type EmbeddingSummarySource interface {
	LatestSummary(ctx context.Context, entryID int64) (string, error)
}

type EmbeddingServiceDeps struct {
	Repo          repository.EmbeddingRepository
	Entries       repository.EntryRepository
	Settings      repository.SettingsRepository
	Summaries     EmbeddingSummarySource
	HTTPClientFor func(ctx context.Context, baseURL string) *http.Client
	SweepInterval time.Duration
	// DisableSweep 关掉定时兜底扫描（仅保留显式 Enqueue / Backfill 入队）；单测用，生产不传。
	DisableSweep   bool
	RetryDelays    []time.Duration
	RequestTimeout time.Duration
	Now            func() time.Time
}

// EmbeddingService 语义检索服务接口（EntryHandler / AIHandler / MCP / 插件宿主数据 API 共用）。
type EmbeddingService interface {
	EntryEmbeddingEnqueuer
	// Start 启动后台 worker（入库队列消费 + pending 兜底扫描）；ctx 取消即退出。
	Start(ctx context.Context)
	// Stop 停止后台 worker（可重复调用）。
	Stop()
	Status(ctx context.Context) EmbeddingStatus
	// Rebuild 换模型 / 手工重建：探测维度 → 重建 vec 表 → 清空元数据 → 回填范围内条目。
	Rebuild(ctx context.Context) (EmbeddingRebuildResult, error)
	// Backfill 把范围内缺失的条目入队；retryFailed=true 时把失败项也重试一遍。
	Backfill(ctx context.Context, days int, retryFailed bool) (int, error)
	Search(ctx context.Context, params SemanticSearchParams) (SemanticSearchResult, error)
	// Similar 找与某条相似的条目（目标条目未嵌入时按需现算一次并落索引）。
	Similar(ctx context.Context, entryID int64, limit int) (SemanticSearchResult, error)
	EnqueueEntryIDs(ids []int64) int
}

type embeddingSettings struct {
	raw           map[string]string
	scene         string
	scopeDays     int
	maxEntries    int
	batchSize     int
	textChars     int
	queryPrefix   string
	docPrefix     string
	minSimilarity float64
	storedModel   string
	storedDim     int
}

type embeddingBackend struct {
	source       string // ai | plugin
	providerID   string
	providerName string
	model        string // AI：配置的模型；plugin：空（实际模型由响应返回）
	embed        func(ctx context.Context, inputs []string, purpose plugin.EmbeddingPurpose) (vectors [][]float32, model string, tokens int, err error)
}

type embeddingQueryCacheEntry struct {
	vector     []float32
	expiresAt  time.Time
	accessedAt time.Time
}

type embeddingService struct {
	repo           repository.EmbeddingRepository
	entries        repository.EntryRepository
	settings       repository.SettingsRepository
	summaries      EmbeddingSummarySource
	httpClientFor  func(ctx context.Context, baseURL string) *http.Client
	sweepInterval  time.Duration
	disableSweep   bool
	retryDelays    []time.Duration
	requestTimeout time.Duration
	now            func() time.Time

	// opMu 串行化「向量表结构变更 / 批量写入」与 on-demand 找相似写向量，避免重建时并发写坏表。
	opMu sync.Mutex

	mu          sync.Mutex
	queue       []int64
	queued      map[int64]struct{}
	force       map[int64]struct{}
	attempts    map[int64]int
	running     bool
	closed      bool
	lastError   string
	lastErrorAt time.Time
	staleReason string
	queryCache  map[string]embeddingQueryCacheEntry
	// sweepCheckCursor sweep 轮转核对已 ok 条目内容哈希的游标（防止异常路径漏掉变更）。
	sweepCheckCursor int64

	wake    chan struct{}
	cancel  context.CancelFunc
	wg      sync.WaitGroup
	started bool
}

// NewEmbeddingService 构造语义检索服务（未 Start 时只可调用 Status / Rebuild / Backfill 入队 / Search / Similar）。
func NewEmbeddingService(deps EmbeddingServiceDeps) EmbeddingService {
	sweep := deps.SweepInterval
	if sweep <= 0 {
		sweep = defaultEmbeddingSweepInterval
	}
	retryDelays := deps.RetryDelays
	if len(retryDelays) == 0 {
		retryDelays = defaultEmbeddingRetryDelays
	}
	timeout := deps.RequestTimeout
	if timeout <= 0 {
		timeout = defaultEmbeddingReqTimeout
	}
	now := deps.Now
	if now == nil {
		now = time.Now
	}
	return &embeddingService{
		repo:           deps.Repo,
		entries:        deps.Entries,
		settings:       deps.Settings,
		summaries:      deps.Summaries,
		httpClientFor:  deps.HTTPClientFor,
		sweepInterval:  sweep,
		disableSweep:   deps.DisableSweep,
		retryDelays:    retryDelays,
		requestTimeout: timeout,
		now:            now,
		queued:         make(map[int64]struct{}),
		force:          make(map[int64]struct{}),
		attempts:       make(map[int64]int),
		queryCache:     make(map[string]embeddingQueryCacheEntry),
		wake:           make(chan struct{}, 1),
	}
}

// summaryText 取条目最近一条 AI 摘要正文；未装配摘要源或读取失败时返回空串（fail-open，不影响主文本）。
func (s *embeddingService) summaryText(ctx context.Context, entryID int64) string {
	if s.summaries == nil {
		return ""
	}
	text, err := s.summaries.LatestSummary(ctx, entryID)
	if err != nil {
		return ""
	}
	return strings.TrimSpace(text)
}

// ---- 设置读取 ----

func parseSettingInt(raw map[string]string, key string, def, minVal, maxVal int) int {
	value, ok := raw[key]
	if !ok || strings.TrimSpace(value) == "" {
		return def
	}
	parsed, err := strconv.Atoi(strings.TrimSpace(value))
	if err != nil {
		return def
	}
	if parsed < minVal {
		parsed = minVal
	}
	if maxVal > 0 && parsed > maxVal {
		parsed = maxVal
	}
	return parsed
}

func parseSettingFloat(raw map[string]string, key string, def, minVal, maxVal float64) float64 {
	value, ok := raw[key]
	if !ok || strings.TrimSpace(value) == "" {
		return def
	}
	parsed, err := strconv.ParseFloat(strings.TrimSpace(value), 64)
	if err != nil || math.IsNaN(parsed) || math.IsInf(parsed, 0) {
		return def
	}
	if parsed < minVal {
		parsed = minVal
	}
	if parsed > maxVal {
		parsed = maxVal
	}
	return parsed
}

func (s *embeddingService) loadSettings(ctx context.Context) (embeddingSettings, error) {
	items, err := s.settings.GetByPrefix(ctx, "ai.")
	if err != nil {
		return embeddingSettings{}, fmt.Errorf("load ai settings: %w", err)
	}
	raw := make(map[string]string, len(items))
	for _, item := range items {
		raw[item.Key] = item.Value
	}
	scopeDays := parseSettingInt(raw, keyAIEmbeddingScopeDays, DefaultEmbeddingScopeDays, 0, 36500)
	maxEntries := parseSettingInt(raw, keyAIEmbeddingMaxEntries, DefaultEmbeddingMaxEntries, 100, 200000)
	batchSize := parseSettingInt(raw, keyAIEmbeddingBatchSize, DefaultEmbeddingBatchSize, 1, MaxEmbeddingBatchSize)
	textChars := parseSettingInt(raw, keyAIEmbeddingTextChars, DefaultEmbeddingTextChars, 200, 8000)
	minSimilarity := parseSettingFloat(raw, keyAIEmbeddingMinSimilarity, DefaultEmbeddingMinSimilarity, 0, 1)
	storedDim := parseSettingInt(raw, keyAIEmbeddingDim, 0, 0, 65536)
	return embeddingSettings{
		raw:           raw,
		scene:         strings.TrimSpace(raw[keyAISceneEmbedding]),
		scopeDays:     scopeDays,
		maxEntries:    maxEntries,
		batchSize:     batchSize,
		textChars:     textChars,
		queryPrefix:   raw[keyAIEmbeddingQueryPrefix],
		docPrefix:     raw[keyAIEmbeddingDocPrefix],
		minSimilarity: minSimilarity,
		storedModel:   strings.TrimSpace(raw[keyAIEmbeddingModel]),
		storedDim:     storedDim,
	}, nil
}

// effectivePrefixes 查询 / 文档前缀：设置里显式填了就用设置的，否则按模型名给预设
// （nomic-embed-text 需要 search_query: / search_document:；bge-m3 等不需要）。
func (s *embeddingService) effectivePrefixes(settings embeddingSettings, model string) (query, doc string) {
	query = settings.queryPrefix
	doc = settings.docPrefix
	presetQuery, presetDoc := "", ""
	if strings.Contains(strings.ToLower(model), "nomic-embed") {
		presetQuery, presetDoc = "search_query: ", "search_document: "
	}
	if strings.TrimSpace(query) == "" {
		query = presetQuery
	}
	if strings.TrimSpace(doc) == "" {
		doc = presetDoc
	}
	return query, doc
}

func scopeSince(days int, now time.Time) time.Time {
	if days <= 0 {
		return time.Time{}
	}
	return now.AddDate(0, 0, -days)
}

// ---- 后端解析（AI 场景 / 插件 Provider） ----

var errEmbeddingSceneUnset = errors.New("embedding scene is not configured")

// aiEmbeddingConfigFromSettings 解析 ai.scene_embedding：只接受 provider:<id>[#<model>]，
// 且目标提供商必须是 openai / compatible。留空 = 未配置（不跟随当前使用）。
func aiEmbeddingConfigFromSettings(settings embeddingSettings) (ai.EmbeddingConfig, string, error) {
	val := strings.TrimSpace(settings.scene)
	if val == "" {
		return ai.EmbeddingConfig{}, "", errEmbeddingSceneUnset
	}
	after, ok := strings.CutPrefix(val, "provider:")
	if !ok {
		return ai.EmbeddingConfig{}, "", fmt.Errorf("语义检索场景只接受 provider:<id>[#<model>]，当前值 %q 无效", val)
	}
	id, modelOverride := splitSceneProvider(after)
	if id == "" {
		return ai.EmbeddingConfig{}, "", errEmbeddingSceneUnset
	}
	var saved []AIProviderConfig
	if raw := settings.raw[keyAIEmbeddingProviders]; raw != "" {
		_ = json.Unmarshal([]byte(raw), &saved)
	}
	for _, item := range saved {
		if item.ID != id || item.Provider == "" {
			continue
		}
		model := strings.TrimSpace(item.Model)
		if modelOverride != "" {
			model = modelOverride
		}
		cfg := ai.EmbeddingConfig{
			Provider:     item.Provider,
			ProviderName: item.Name,
			APIKey:       item.APIKey,
			BaseURL:      item.BaseURL,
			Model:        model,
		}
		if !ai.SupportsEmbeddingProvider(item.Provider) {
			name := item.Name
			if name == "" {
				name = item.Provider
			}
			return cfg, item.ID, fmt.Errorf("%w：%s 是 %s 类型，语义检索只接受 OpenAI 或兼容接口（OpenAI-compatible）", ai.ErrEmbeddingProviderUnsupported, name, item.Provider)
		}
		if err := cfg.Validate(); err != nil {
			return cfg, item.ID, fmt.Errorf("embedding 提供商 %q 配置不完整：%w", displayProviderName(item), err)
		}
		return cfg, item.ID, nil
	}
	return ai.EmbeddingConfig{}, id, fmt.Errorf("embedding 场景指向的提供商 %q 已不存在，请重新选择", id)
}

func displayProviderName(item AIProviderConfig) string {
	if strings.TrimSpace(item.Name) != "" {
		return item.Name
	}
	if strings.TrimSpace(item.Provider) != "" {
		return item.Provider
	}
	return item.ID
}

// resolveBackend 解析当前生效的向量化后端：
//  1. ai.scene_embedding 已配置 → 用它（解析失败返回 backend=nil + 可读错误）；
//  2. 否则插件系统选中了 embedding Provider → 插件；
//  3. 都没有 → errEmbeddingSceneUnset（未配置）。
func (s *embeddingService) resolveBackend(ctx context.Context, settings embeddingSettings) (*embeddingBackend, error) {
	if settings.scene != "" {
		cfg, providerID, err := aiEmbeddingConfigFromSettings(settings)
		if err != nil {
			if errors.Is(err, errEmbeddingSceneUnset) {
				return nil, err
			}
			return nil, err
		}
		providerName := cfg.ProviderName
		if providerName == "" {
			providerName = cfg.Provider
		}
		return &embeddingBackend{
			source:       "ai",
			providerID:   providerID,
			providerName: providerName,
			model:        cfg.Model,
			embed: func(callCtx context.Context, inputs []string, _ plugin.EmbeddingPurpose) ([][]float32, string, int, error) {
				client := http.DefaultClient
				if s.httpClientFor != nil {
					if c := s.httpClientFor(callCtx, cfg.BaseURL); c != nil {
						client = c
					}
				}
				callCfg := cfg
				callCfg.HTTPClient = client
				res, err := ai.Embed(callCtx, callCfg, inputs)
				if err != nil {
					return nil, "", 0, err
				}
				out := make([][]float32, len(res.Vectors))
				for i, vector := range res.Vectors {
					row := make([]float32, len(vector))
					for j, value := range vector {
						row[j] = float32(value)
					}
					out[i] = row
				}
				return out, res.Model, res.PromptTokens, nil
			},
		}, nil
	}

	inv := ProviderInvokerFn()
	if inv.HasSelected(ctx, plugin.ProviderKindEmbedding) {
		return &embeddingBackend{
			source:       "plugin",
			providerName: "插件 Provider",
			embed: func(callCtx context.Context, inputs []string, purpose plugin.EmbeddingPurpose) ([][]float32, string, int, error) {
				res, err := inv.Invoke(callCtx, plugin.ProviderKindEmbedding, plugin.EmbeddingRequest{
					Inputs:  inputs,
					Purpose: purpose,
				})
				if err != nil {
					return nil, "", 0, err
				}
				var resp plugin.EmbeddingResponse
				if !decodeProviderPayload(res.Payload, &resp) {
					return nil, "", 0, fmt.Errorf("embedding 插件返回了无法解析的结果")
				}
				if strings.TrimSpace(resp.Error) != "" {
					return nil, "", 0, fmt.Errorf("embedding 插件报错：%s", strings.TrimSpace(resp.Error))
				}
				if len(resp.Vectors) != len(inputs) {
					return nil, "", 0, fmt.Errorf("embedding 插件返回 %d 条向量，期望 %d 条", len(resp.Vectors), len(inputs))
				}
				dim := 0
				for i, vector := range resp.Vectors {
					if len(vector) == 0 {
						return nil, "", 0, fmt.Errorf("embedding 插件第 %d 条向量为空", i)
					}
					if dim == 0 {
						dim = len(vector)
					} else if len(vector) != dim {
						return nil, "", 0, fmt.Errorf("embedding 插件返回的向量维度不一致（%d vs %d）", len(vector), dim)
					}
					for _, value := range vector {
						if math.IsNaN(float64(value)) || math.IsInf(float64(value), 0) {
							return nil, "", 0, fmt.Errorf("embedding 插件返回的向量包含非法数值")
						}
					}
				}
				model := strings.TrimSpace(resp.Model)
				if model == "" {
					model = "plugin"
				}
				return resp.Vectors, model, 0, nil
			},
		}, nil
	}
	return nil, errEmbeddingSceneUnset
}

// resolvedModel 当前生效后端的模型名：AI 来自配置；插件取上次成功调用记录的模型（首次未知）。
func (s *embeddingService) resolvedModel(settings embeddingSettings, backend *embeddingBackend) string {
	if backend.source == "ai" {
		return backend.model
	}
	return settings.storedModel
}

// modelKey 写入 entry_embeddings.model 的模型键（插件首次运行前用 "plugin" 占位）。
func (s *embeddingService) modelKey(settings embeddingSettings, backend *embeddingBackend) string {
	if model := s.resolvedModel(settings, backend); model != "" {
		return model
	}
	if backend.source == "plugin" {
		return "plugin"
	}
	return backend.model
}

// staleReasonLocked 判断当前索引是否与生效后端不一致（需要重建，绝不混用不同模型的向量）。
// 返回 vecDim 与 stale 原因（空 = 一致）。
func (s *embeddingService) staleReasonFor(ctx context.Context, settings embeddingSettings, backend *embeddingBackend) (vecDim int, stale string, err error) {
	vecDim, err = s.repo.VecTableDim(ctx)
	if err != nil {
		return 0, "", err
	}
	s.mu.Lock()
	sticky := s.staleReason
	s.mu.Unlock()
	if sticky != "" {
		return vecDim, sticky, nil
	}
	if vecDim > 0 && settings.storedDim > 0 && vecDim != settings.storedDim {
		return vecDim, fmt.Sprintf("向量索引维度（%d）与已记录维度（%d）不一致，需要重建索引", vecDim, settings.storedDim), nil
	}
	if backend.source == "ai" && settings.storedModel != "" && settings.storedModel != backend.model {
		return vecDim, fmt.Sprintf("embedding 模型已从 %s 更换为 %s，需要重建索引", settings.storedModel, backend.model), nil
	}
	if vecDim > 0 && settings.storedModel == "" && settings.storedDim == 0 {
		return vecDim, "检测到残留的向量索引（缺少模型记录），需要重建索引", nil
	}
	return vecDim, "", nil
}

func (s *embeddingService) setStale(reason string) {
	s.mu.Lock()
	s.staleReason = reason
	s.mu.Unlock()
}

func (s *embeddingService) setLastError(err error) {
	if err == nil {
		return
	}
	s.mu.Lock()
	s.lastError = err.Error()
	s.lastErrorAt = s.now()
	s.mu.Unlock()
}

func (s *embeddingService) clearLastError() {
	s.mu.Lock()
	s.lastError = ""
	s.lastErrorAt = time.Time{}
	s.mu.Unlock()
}

func (s *embeddingService) setRunning(running bool) {
	s.mu.Lock()
	s.running = running
	s.mu.Unlock()
}

// ---- 状态 ----

func (s *embeddingService) Status(ctx context.Context) EmbeddingStatus {
	status := EmbeddingStatus{
		ScopeDays:     DefaultEmbeddingScopeDays,
		MaxEntries:    DefaultEmbeddingMaxEntries,
		BatchSize:     DefaultEmbeddingBatchSize,
		TextChars:     DefaultEmbeddingTextChars,
		MinSimilarity: DefaultEmbeddingMinSimilarity,
	}
	s.mu.Lock()
	status.Running = s.running
	lastErr, lastErrAt := s.lastError, s.lastErrorAt
	s.mu.Unlock()
	if !lastErrAt.IsZero() {
		status.LastError = lastErr
		status.LastErrorAt = lastErrAt.UTC().Format(time.RFC3339)
	}

	settings, err := s.loadSettings(ctx)
	if err != nil {
		status.Reason = "error"
		status.Message = err.Error()
		return status
	}
	status.ScopeDays = settings.scopeDays
	status.MaxEntries = settings.maxEntries
	status.BatchSize = settings.batchSize
	status.TextChars = settings.textChars
	status.QueryPrefix = settings.queryPrefix
	status.DocPrefix = settings.docPrefix
	status.MinSimilarity = settings.minSimilarity

	counts, countsErr := s.repo.Counts(ctx)
	if countsErr == nil {
		status.Embedded = counts.Embedded
		status.Failed = counts.Failed
		if status.LastError == "" && counts.LastError != "" {
			status.LastError = counts.LastError
			if counts.LastErrorAt != nil {
				status.LastErrorAt = counts.LastErrorAt.UTC().Format(time.RFC3339)
			}
		}
	}

	backend, resolveErr := s.resolveBackend(ctx, settings)
	if backend == nil {
		if resolveErr != nil && !errors.Is(resolveErr, errEmbeddingSceneUnset) {
			status.Configured = true
			status.Reason = "invalid_config"
			status.Message = resolveErr.Error()
		}
		return status
	}
	status.Configured = true
	status.Source = backend.source
	status.ProviderName = backend.providerName
	status.Model = s.resolvedModel(settings, backend)
	if status.Model == "" && backend.source == "plugin" {
		status.Model = "plugin"
	}
	status.Dim = settings.storedDim

	vecDim, stale, staleErr := s.staleReasonFor(ctx, settings, backend)
	if vecDim > 0 {
		status.Dim = vecDim
	}
	if staleErr != nil {
		status.Reason = "error"
		status.Message = staleErr.Error()
		return status
	}
	if resolveErr != nil {
		status.Reason = "invalid_config"
		status.Message = resolveErr.Error()
		return status
	}
	if stale != "" {
		status.NeedsRebuild = true
		status.Reason = "stale"
		status.Message = stale
		return status
	}
	if countsErr == nil && counts.Embedded > 0 && vecDim == 0 {
		status.NeedsRebuild = true
		status.Reason = "stale"
		status.Message = "向量索引表缺失，需要重建索引"
		return status
	}

	status.Ready = true
	since := scopeSince(settings.scopeDays, s.now())
	if ids, err := s.repo.ListScopeEntryIDs(ctx, since, settings.maxEntries); err == nil {
		status.Pending = max(0, len(ids)-status.Embedded)
		status.LimitReached = len(ids) >= settings.maxEntries
	}
	return status
}

// ---- 队列与后台 worker ----

// EnqueueEntries 入库路径调用：把一批 (feedID, hash) 解析成条目 id 后非阻塞入队。
func (s *embeddingService) EnqueueEntries(ctx context.Context, feedID int64, hashes []string) {
	if len(hashes) == 0 {
		return
	}
	idsByHash, err := s.entries.GetIDsByHashes(ctx, feedID, hashes)
	if err != nil {
		logger.Warn("resolve entry ids for embedding failed", "module", "service", "action", "embedding_enqueue", "feed_id", feedID, "error", err)
		return
	}
	ids := make([]int64, 0, len(idsByHash))
	for _, id := range idsByHash {
		if id > 0 {
			ids = append(ids, id)
		}
	}
	s.EnqueueEntryIDs(ids)
}

// EnqueueEntryIDs 非阻塞入队，返回实际新增的条数。
func (s *embeddingService) EnqueueEntryIDs(ids []int64) int {
	if len(ids) == 0 {
		return 0
	}
	added := 0
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return 0
	}
	for _, id := range ids {
		if id <= 0 {
			continue
		}
		if _, ok := s.queued[id]; ok {
			continue
		}
		if len(s.queue) >= embeddingQueueCap {
			break
		}
		s.queue = append(s.queue, id)
		s.queued[id] = struct{}{}
		added++
	}
	s.mu.Unlock()
	if added > 0 {
		s.signalWake()
	}
	return added
}

func (s *embeddingService) signalWake() {
	select {
	case s.wake <- struct{}{}:
	default:
	}
}

// Start 启动后台 worker。
func (s *embeddingService) Start(ctx context.Context) {
	s.mu.Lock()
	if s.started || s.closed {
		s.mu.Unlock()
		return
	}
	s.started = true
	runCtx, cancel := context.WithCancel(ctx)
	s.cancel = cancel
	s.wg.Add(1)
	s.mu.Unlock()
	go s.loop(runCtx)
}

// Stop 停止后台 worker 并等待退出。
func (s *embeddingService) Stop() {
	s.mu.Lock()
	if s.closed {
		s.mu.Unlock()
		return
	}
	s.closed = true
	cancel := s.cancel
	s.mu.Unlock()
	if cancel != nil {
		cancel()
	}
	s.wg.Wait()
}

func (s *embeddingService) loop(ctx context.Context) {
	defer s.wg.Done()
	ticker := time.NewTicker(s.sweepInterval)
	defer ticker.Stop()
	if !s.disableSweep {
		s.sweep(ctx)
	}
	s.drain(ctx)
	for {
		select {
		case <-ctx.Done():
			return
		case <-s.wake:
			s.drain(ctx)
		case <-ticker.C:
			if !s.disableSweep {
				s.sweep(ctx)
			}
			s.drain(ctx)
		}
	}
}

// sweep 兜底扫描：入库投递丢失（队列满 / 进程重启）时把范围内缺失的条目补入队。
// enforceMaxEntries 把向量总量压回 maxEntries 以内：优先按发布时间 / 创建时间淘汰最旧的非星标条目；
// 星标条目豁免（全部为星标时允许暂时超出上限，不清用户主动保留的内容）。
func (s *embeddingService) enforceMaxEntries(ctx context.Context, maxEntries int) {
	if maxEntries <= 0 {
		return
	}
	for {
		counts, err := s.repo.Counts(ctx)
		if err != nil {
			return
		}
		excess := counts.Embedded - maxEntries
		if excess <= 0 {
			return
		}
		limit := min(excess, 200)
		ids, err := s.repo.ListEvictableEntryIDs(ctx, limit)
		if err != nil || len(ids) == 0 {
			return
		}
		deleted := 0
		for _, id := range ids {
			if err := s.repo.DeleteVector(ctx, id); err != nil {
				continue
			}
			s.clearRetry(id)
			deleted++
		}
		if deleted == 0 {
			return
		}
	}
}

func (s *embeddingService) sweep(ctx context.Context) {
	if ctx.Err() != nil {
		return
	}
	settings, err := s.loadSettings(ctx)
	if err != nil {
		return
	}
	backend, err := s.resolveBackend(ctx, settings)
	if err != nil || backend == nil {
		return
	}
	if _, stale, err := s.staleReasonFor(ctx, settings, backend); err != nil || stale != "" {
		return
	}
	since := scopeSince(settings.scopeDays, s.now())
	// 清理孤儿 / 出范围 / 已静音的向量：硬删条目、scope 收紧、取消星标后不在索引里留旧向量。
	if staleIDs, staleErr := s.repo.ListStaleVectorEntryIDs(ctx, since); staleErr == nil {
		for _, id := range staleIDs {
			_ = s.repo.DeleteVector(ctx, id)
			s.clearRetry(id)
		}
	}
	modelKey := s.modelKey(settings, backend)
	s.reconcileChangedEntries(ctx, settings, modelKey)
	// 超出 maxEntries 时按时间淘汰最旧的非星标向量，防止存量只增不减（P2-3）。
	s.enforceMaxEntries(ctx, settings.maxEntries)
	counts, err := s.repo.Counts(ctx)
	if err != nil {
		return
	}
	remaining := settings.maxEntries - counts.Embedded
	if remaining <= 0 {
		return
	}
	limit := min(remaining, settings.batchSize*4)
	ids, err := s.repo.ListMissingEntryIDs(ctx, modelKey, since, limit)
	if err != nil || len(ids) == 0 {
		return
	}
	s.EnqueueEntryIDs(ids)
}

// reconcileChangedEntries sweep 兜底核对：事件钩子丢失（队列满 / 重启窗口）时，
// 轮转检查已 ok 的条目当前文本哈希是否与索引记录一致；不一致则删旧向量并入队重算。
func (s *embeddingService) reconcileChangedEntries(ctx context.Context, settings embeddingSettings, modelKey string) {
	const batch = 50
	ids, err := s.repo.ListVerifiedEntryIDs(ctx, modelKey, s.sweepCheckCursor, batch)
	if err != nil || len(ids) == 0 {
		s.sweepCheckCursor = 0
		return
	}
	if len(ids) < batch {
		s.sweepCheckCursor = 0
	} else {
		s.sweepCheckCursor = ids[len(ids)-1]
	}
	var changed []int64
	for _, id := range ids {
		if ctx.Err() != nil {
			return
		}
		entry, err := s.entries.GetByID(ctx, id)
		if err != nil {
			continue
		}
		text := BuildEmbeddingTextWithSummary(entry, s.summaryText(ctx, id), settings.textChars)
		hash := hashEmbeddingText(text)
		rec, err := s.repo.Get(ctx, id)
		if err != nil || rec == nil || rec.Status != "ok" || rec.Model != modelKey || rec.ContentHash == hash {
			continue
		}
		if err := s.repo.DeleteVector(ctx, id); err != nil {
			continue
		}
		s.clearRetry(id)
		changed = append(changed, id)
	}
	if len(changed) > 0 {
		s.EnqueueEntryIDs(changed)
	}
}

func (s *embeddingService) takeBatch(size int) []int64 {
	if size <= 0 {
		size = DefaultEmbeddingBatchSize
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if len(s.queue) == 0 {
		return nil
	}
	n := min(size, len(s.queue))
	batch := make([]int64, n)
	copy(batch, s.queue[:n])
	s.queue = s.queue[n:]
	for _, id := range batch {
		delete(s.queued, id)
	}
	return batch
}

func (s *embeddingService) drain(ctx context.Context) {
	for {
		if ctx.Err() != nil {
			return
		}
		settings, err := s.loadSettings(ctx)
		if err != nil {
			s.setLastError(err)
			return
		}
		backend, err := s.resolveBackend(ctx, settings)
		if err != nil || backend == nil {
			// 未配置 / 配置不完整：保留队列，等下一轮 sweep（配置好后自动继续）。
			if err != nil && !errors.Is(err, errEmbeddingSceneUnset) {
				s.setLastError(err)
			}
			return
		}
		if _, stale, staleErr := s.staleReasonFor(ctx, settings, backend); staleErr != nil {
			s.setLastError(staleErr)
			return
		} else if stale != "" {
			s.setLastError(errors.New(stale))
			return
		}
		counts, err := s.repo.Counts(ctx)
		if err != nil {
			s.setLastError(err)
			return
		}
		if counts.Embedded >= settings.maxEntries {
			return
		}
		ids := s.takeBatch(settings.batchSize)
		if len(ids) == 0 {
			return
		}
		s.setRunning(true)
		s.processBatch(ctx, settings, backend, ids)
		s.setRunning(false)
	}
}

func (s *embeddingService) takeForce(id int64) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	if _, ok := s.force[id]; ok {
		delete(s.force, id)
		return true
	}
	return false
}

func (s *embeddingService) markForce(id int64) {
	s.mu.Lock()
	s.force[id] = struct{}{}
	s.mu.Unlock()
}

func (s *embeddingService) clearRetry(id int64) {
	s.mu.Lock()
	delete(s.attempts, id)
	delete(s.force, id)
	s.mu.Unlock()
}

// callEmbed 带前缀与超时地调一次后端向量化。
func (s *embeddingService) callEmbed(ctx context.Context, backend *embeddingBackend, settings embeddingSettings, purpose plugin.EmbeddingPurpose, inputs []string) (vectors [][]float32, model string, tokens int, err error) {
	modelName := s.resolvedModel(settings, backend)
	queryPrefix, docPrefix := s.effectivePrefixes(settings, modelName)
	prefix := docPrefix
	if purpose == plugin.EmbeddingPurposeQuery {
		prefix = queryPrefix
	}
	prefixed := make([]string, len(inputs))
	for i, text := range inputs {
		prefixed[i] = prefix + text
	}
	callCtx, cancel := context.WithTimeout(ctx, s.requestTimeout)
	defer cancel()
	vectors, model, tokens, err = backend.embed(callCtx, prefixed, purpose)
	if err != nil {
		return nil, "", 0, err
	}
	if len(vectors) != len(inputs) {
		return nil, "", 0, fmt.Errorf("embedding 返回 %d 条向量，期望 %d 条", len(vectors), len(inputs))
	}
	dim := 0
	for i, vector := range vectors {
		if len(vector) == 0 {
			return nil, "", 0, fmt.Errorf("embedding 第 %d 条向量为空", i)
		}
		if dim == 0 {
			dim = len(vector)
		} else if len(vector) != dim {
			return nil, "", 0, fmt.Errorf("embedding 返回的向量维度不一致（%d vs %d）", len(vector), dim)
		}
	}
	return vectors, model, tokens, nil
}

// isRetryableEmbeddingError 429 / 5xx / 408 / 网络错误可重试；4xx 配置错误与参数错误不重试。
func isRetryableEmbeddingError(err error) bool {
	if err == nil {
		return false
	}
	if errors.Is(err, ai.ErrEmbeddingProviderUnsupported) || errors.Is(err, ai.ErrMissingModel) || errors.Is(err, ai.ErrMissingBaseURL) {
		return false
	}
	if errors.Is(err, ErrNoProviderSelected) {
		return false
	}
	var httpErr *ai.EmbeddingHTTPError
	if errors.As(err, &httpErr) {
		return httpErr.StatusCode == http.StatusTooManyRequests ||
			httpErr.StatusCode == http.StatusRequestTimeout ||
			httpErr.StatusCode >= 500
	}
	if errors.Is(err, context.DeadlineExceeded) {
		return true
	}
	if errors.Is(err, context.Canceled) {
		return false
	}
	// 其余（连接拒绝 / DNS / 超时等网络层错误）可重试。
	return true
}

type embeddingBatchItem struct {
	entry model.Entry
	text  string
	hash  string
}

func (s *embeddingService) processBatch(ctx context.Context, settings embeddingSettings, backend *embeddingBackend, ids []int64) {
	modelKey := s.modelKey(settings, backend)
	items := make([]embeddingBatchItem, 0, len(ids))
	for _, id := range ids {
		entry, err := s.entries.GetByID(ctx, id)
		if err != nil {
			if errors.Is(err, sql.ErrNoRows) {
				_ = s.repo.DeleteVector(ctx, id)
				s.clearRetry(id)
			} else {
				logger.Warn("load entry for embedding failed", "module", "service", "action", "embedding", "entry_id", id, "error", err)
			}
			continue
		}
		if entry.Muted {
			_ = s.repo.DeleteVector(ctx, id)
			s.clearRetry(id)
			continue
		}
		text := BuildEmbeddingTextWithSummary(entry, s.summaryText(ctx, id), settings.textChars)
		hash := hashEmbeddingText(text)
		force := s.takeForce(id)
		rec, err := s.repo.Get(ctx, id)
		if err == nil && rec != nil && !force && rec.Status == "ok" && rec.Model == modelKey && rec.ContentHash == hash {
			// 文本未变化且模型一致：跳过重复计费。
			s.clearRetry(id)
			continue
		}
		if strings.TrimSpace(text) == "" {
			_ = s.repo.MarkSkipped(ctx, id, modelKey, hash)
			s.clearRetry(id)
			continue
		}
		items = append(items, embeddingBatchItem{entry: entry, text: text, hash: hash})
	}
	if len(items) == 0 {
		return
	}
	texts := make([]string, len(items))
	for i, item := range items {
		texts[i] = item.text
	}
	vectors, returnedModel, _, err := s.callEmbed(ctx, backend, settings, plugin.EmbeddingPurposeDocument, texts)
	if err != nil {
		s.handleBatchFailure(ctx, modelKey, items, err)
		return
	}
	returnedKey := strings.TrimSpace(returnedModel)
	if returnedKey == "" {
		returnedKey = modelKey
	}
	// 插件返回的模型与已记录模型不一致：不同模型向量不能混用，标记需要重建并停止写入。
	if backend.source == "plugin" && settings.storedModel != "" && returnedKey != settings.storedModel {
		reason := fmt.Sprintf("embedding 模型已从 %s 变为 %s，需要重建索引", settings.storedModel, returnedKey)
		s.setStale(reason)
		s.setLastError(errors.New(reason))
		requeue := make([]int64, 0, len(items))
		for _, item := range items {
			requeue = append(requeue, item.entry.ID)
		}
		// 放回队首（无强制位：重建会重置索引后重新入队）。
		s.mu.Lock()
		var front []int64
		for _, id := range requeue {
			if _, ok := s.queued[id]; !ok {
				front = append(front, id)
				s.queued[id] = struct{}{}
			}
		}
		s.queue = append(front, s.queue...)
		s.mu.Unlock()
		return
	}
	dim := len(vectors[0])

	s.opMu.Lock()
	vecDim, dimErr := s.repo.VecTableDim(ctx)
	if dimErr != nil {
		s.opMu.Unlock()
		s.handleBatchFailure(ctx, modelKey, items, dimErr)
		return
	}
	if vecDim == 0 {
		if err := s.repo.CreateVecTable(ctx, dim); err != nil {
			s.opMu.Unlock()
			s.failItems(ctx, modelKey, items, fmt.Errorf("create vector index: %w", err))
			return
		}
		vecDim = dim
	}
	if vecDim != dim {
		s.opMu.Unlock()
		reason := fmt.Sprintf("embedding 维度（%d）与向量索引维度（%d）不一致，需要重建索引", dim, vecDim)
		s.setStale(reason)
		s.setLastError(errors.New(reason))
		s.requeueIDs(items)
		return
	}
	for i, item := range items {
		publishedAt := embeddingEntryTimestamp(item.entry)
		rec := repository.EmbeddingRecord{
			EntryID:     item.entry.ID,
			Model:       returnedKey,
			Dim:         dim,
			ContentHash: item.hash,
			Status:      "ok",
		}
		if err := s.repo.SaveVector(ctx, rec, vectors[i], item.entry.FeedID, publishedAt); err != nil {
			logger.Warn("save entry embedding failed", "module", "service", "action", "embedding", "entry_id", item.entry.ID, "error", err)
			s.setLastError(err)
			continue
		}
		s.clearRetry(item.entry.ID)
	}
	// 首次成功调用后记录模型与维度（此后模型变化才会被识别为需要重建）。
	updates := map[string]string{}
	if settings.storedModel == "" || settings.storedModel != returnedKey {
		updates[keyAIEmbeddingModel] = returnedKey
	}
	if settings.storedDim != dim {
		updates[keyAIEmbeddingDim] = strconv.Itoa(dim)
	}
	s.opMu.Unlock()
	if len(updates) > 0 {
		if err := s.settings.SetMany(ctx, updates); err != nil {
			logger.Warn("persist embedding model/dim failed", "module", "service", "action", "embedding", "error", err)
		}
	}
	// 批处理落库后立刻压上限，避免回填/持续更新把总量顶过 maxEntries 等下一轮 sweep。
	s.enforceMaxEntries(ctx, settings.maxEntries)
	s.clearLastError()
}

func (s *embeddingService) requeueIDs(items []embeddingBatchItem) {
	s.mu.Lock()
	defer s.mu.Unlock()
	front := make([]int64, 0, len(items))
	for _, item := range items {
		id := item.entry.ID
		if _, ok := s.queued[id]; ok {
			continue
		}
		front = append(front, id)
		s.queued[id] = struct{}{}
	}
	s.queue = append(front, s.queue...)
}

func (s *embeddingService) failItems(ctx context.Context, modelKey string, items []embeddingBatchItem, err error) {
	s.setLastError(err)
	for _, item := range items {
		_ = s.repo.MarkFailed(ctx, item.entry.ID, modelKey, 0, item.hash, err.Error())
		s.clearRetry(item.entry.ID)
	}
}

// handleBatchFailure 按错误类型决定退避重试还是直接记失败。
func (s *embeddingService) handleBatchFailure(ctx context.Context, modelKey string, items []embeddingBatchItem, err error) {
	s.setLastError(err)
	if !isRetryableEmbeddingError(err) {
		s.failItems(ctx, modelKey, items, err)
		return
	}
	for _, item := range items {
		id := item.entry.ID
		s.mu.Lock()
		attempt := s.attempts[id] + 1
		s.attempts[id] = attempt
		s.mu.Unlock()
		if attempt > len(s.retryDelays) {
			_ = s.repo.MarkFailed(ctx, id, modelKey, 0, item.hash, err.Error())
			s.clearRetry(id)
			continue
		}
		delay := s.retryDelays[attempt-1]
		// 上游给了 Retry-After 时至少等它要求的冷却（封顶 60 秒），不与固定退避取小。
		var httpErr *ai.EmbeddingHTTPError
		if errors.As(err, &httpErr) && httpErr.RetryAfter > delay {
			delay = httpErr.RetryAfter
		}
		// 退避后强制重试（记录可能已因同 hash 被跳过）。
		entryID := id
		time.AfterFunc(delay, func() {
			s.mu.Lock()
			if s.closed {
				s.mu.Unlock()
				return
			}
			s.force[entryID] = struct{}{}
			s.mu.Unlock()
			s.EnqueueEntryIDs([]int64{entryID})
		})
	}
}

// ---- 重建 / 补全 ----

// Rebuild 重建语义索引：先探测一次维度（同时校验配置可用），再重建 vec0 表、清空元数据并回填。
func (s *embeddingService) Rebuild(ctx context.Context) (EmbeddingRebuildResult, error) {
	settings, err := s.loadSettings(ctx)
	if err != nil {
		return EmbeddingRebuildResult{}, embeddingUnavailable("error", err.Error())
	}
	backend, err := s.resolveBackend(ctx, settings)
	if err != nil {
		if errors.Is(err, errEmbeddingSceneUnset) {
			return EmbeddingRebuildResult{}, embeddingUnavailable("not_configured", "未配置语义检索：请先在「分场景模型 → 语义检索 · 向量化」选择 embedding 模型")
		}
		return EmbeddingRebuildResult{}, embeddingUnavailable("invalid_config", err.Error())
	}
	if backend == nil {
		return EmbeddingRebuildResult{}, embeddingUnavailable("not_configured", "未配置语义检索")
	}

	// 探测维度：不需要真实条目，先确认配置能调通再动现有索引（失败不影响旧索引）。
	probeCtx, cancel := context.WithTimeout(ctx, s.requestTimeout)
	_, docPrefix := s.effectivePrefixes(settings, s.resolvedModel(settings, backend))
	probeInputs := []string{docPrefix + "embedding dimension probe"}
	vectors, returnedModel, _, probeErr := backend.embed(probeCtx, probeInputs, plugin.EmbeddingPurposeDocument)
	cancel()
	if probeErr != nil {
		return EmbeddingRebuildResult{}, embeddingUnavailable("embed_failed", probeErr.Error())
	}
	if len(vectors) == 0 || len(vectors[0]) == 0 {
		return EmbeddingRebuildResult{}, embeddingUnavailable("embed_failed", "embedding 上游返回了空向量")
	}
	dim := len(vectors[0])
	modelKey := strings.TrimSpace(returnedModel)
	if modelKey == "" {
		modelKey = s.modelKey(settings, backend)
	}

	s.opMu.Lock()
	if err := s.repo.DropVecTable(ctx); err != nil {
		s.opMu.Unlock()
		return EmbeddingRebuildResult{}, embeddingUnavailable("error", err.Error())
	}
	if err := s.repo.CreateVecTable(ctx, dim); err != nil {
		s.opMu.Unlock()
		return EmbeddingRebuildResult{}, embeddingUnavailable("error", err.Error())
	}
	if err := s.repo.DeleteAllVectors(ctx); err != nil {
		s.opMu.Unlock()
		return EmbeddingRebuildResult{}, embeddingUnavailable("error", err.Error())
	}
	updates := map[string]string{
		keyAIEmbeddingModel: modelKey,
		keyAIEmbeddingDim:   strconv.Itoa(dim),
	}
	if err := s.settings.SetMany(ctx, updates); err != nil {
		s.opMu.Unlock()
		logger.Warn("persist embedding model/dim failed", "module", "service", "action", "embedding_rebuild", "error", err)
	}
	s.opMu.Unlock()

	s.mu.Lock()
	s.staleReason = ""
	s.queryCache = make(map[string]embeddingQueryCacheEntry)
	s.attempts = make(map[int64]int)
	s.force = make(map[int64]struct{})
	// 清掉旧队列（旧模型 / 旧内容），按当前范围重新回填。
	s.queue = nil
	s.queued = make(map[int64]struct{})
	s.mu.Unlock()
	s.clearLastError()

	since := scopeSince(settings.scopeDays, s.now())
	ids, err := s.repo.ListScopeEntryIDs(ctx, since, settings.maxEntries)
	if err != nil {
		return EmbeddingRebuildResult{}, embeddingUnavailable("error", err.Error())
	}
	s.EnqueueEntryIDs(ids)
	return EmbeddingRebuildResult{Queued: len(ids), Dim: dim, Model: modelKey}, nil
}

// Backfill 补全范围内缺失的条目（不重建表）；retryFailed 同时把失败项强制重试。
func (s *embeddingService) Backfill(ctx context.Context, days int, retryFailed bool) (int, error) {
	settings, err := s.loadSettings(ctx)
	if err != nil {
		return 0, embeddingUnavailable("error", err.Error())
	}
	backend, err := s.resolveBackend(ctx, settings)
	if err != nil || backend == nil {
		if err == nil {
			err = errEmbeddingSceneUnset
		}
		if errors.Is(err, errEmbeddingSceneUnset) {
			return 0, embeddingUnavailable("not_configured", "未配置语义检索：请先选择 embedding 模型")
		}
		return 0, embeddingUnavailable("invalid_config", err.Error())
	}
	if _, stale, staleErr := s.staleReasonFor(ctx, settings, backend); staleErr != nil {
		return 0, embeddingUnavailable("error", staleErr.Error())
	} else if stale != "" {
		return 0, embeddingUnavailable("stale", stale)
	}
	if days <= 0 {
		days = settings.scopeDays
	}
	since := scopeSince(days, s.now())
	modelKey := s.modelKey(settings, backend)
	ids, err := s.repo.ListMissingEntryIDs(ctx, modelKey, since, settings.maxEntries)
	if err != nil {
		return 0, embeddingUnavailable("error", err.Error())
	}
	if retryFailed {
		failed, err := s.repo.ListFailedEntryIDs(ctx, since, settings.maxEntries)
		if err == nil {
			for _, id := range failed {
				s.markForce(id)
			}
			ids = append(ids, failed...)
		}
	}
	added := s.EnqueueEntryIDs(ids)
	return added, nil
}

// ---- 语义搜索 / 找相似 ----

func (s *embeddingService) readyBackend(ctx context.Context, allowEmpty bool) (embeddingSettings, *embeddingBackend, error) {
	settings, err := s.loadSettings(ctx)
	if err != nil {
		return embeddingSettings{}, nil, embeddingUnavailable("error", err.Error())
	}
	backend, err := s.resolveBackend(ctx, settings)
	if err != nil || backend == nil {
		if err == nil {
			err = errEmbeddingSceneUnset
		}
		if errors.Is(err, errEmbeddingSceneUnset) {
			return settings, nil, embeddingUnavailable("not_configured", "未配置语义检索：请在「设置 → AI → 分场景模型 → 语义检索 · 向量化」选择 embedding 模型")
		}
		return settings, nil, embeddingUnavailable("invalid_config", err.Error())
	}
	vecDim, stale, staleErr := s.staleReasonFor(ctx, settings, backend)
	if staleErr != nil {
		return settings, backend, embeddingUnavailable("error", staleErr.Error())
	}
	if stale != "" {
		return settings, backend, embeddingUnavailable("stale", stale)
	}
	if vecDim == 0 {
		if !allowEmpty {
			return settings, backend, embeddingUnavailable("empty", "语义索引还没有建立：请先在设置里点「重建索引」或等待后台完成向量化")
		}
		return settings, backend, nil
	}
	if !allowEmpty {
		counts, err := s.repo.Counts(ctx)
		if err != nil {
			return settings, backend, embeddingUnavailable("error", err.Error())
		}
		if counts.Embedded == 0 {
			return settings, backend, embeddingUnavailable("empty", "语义索引还没有条目：正在后台向量化或请先在设置里点「补全缺失条目」")
		}
	}
	return settings, backend, nil
}

// queryVector 查询文本 → 向量（带 5 分钟进程内 LRU 缓存，省重复调用）。
func (s *embeddingService) queryVector(ctx context.Context, settings embeddingSettings, backend *embeddingBackend, query string) ([]float32, error) {
	modelName := s.resolvedModel(settings, backend)
	if modelName == "" {
		modelName = "plugin"
	}
	cacheKey := backend.source + "|" + modelName + "|" + query
	now := s.now()
	s.mu.Lock()
	if entry, ok := s.queryCache[cacheKey]; ok && entry.expiresAt.After(now) {
		entry.accessedAt = now
		s.queryCache[cacheKey] = entry
		s.mu.Unlock()
		return entry.vector, nil
	}
	s.mu.Unlock()

	vectors, _, _, err := s.callEmbed(ctx, backend, settings, plugin.EmbeddingPurposeQuery, []string{query})
	if err != nil {
		return nil, embeddingUnavailable("embed_failed", err.Error())
	}
	vector := vectors[0]
	s.mu.Lock()
	if len(s.queryCache) >= embeddingQueryCacheSize {
		for key, entry := range s.queryCache {
			if !entry.expiresAt.After(now) {
				delete(s.queryCache, key)
			}
		}
		if len(s.queryCache) >= embeddingQueryCacheSize {
			var oldestKey string
			var oldest time.Time
			for key, entry := range s.queryCache {
				if oldestKey == "" || entry.accessedAt.Before(oldest) {
					oldestKey = key
					oldest = entry.accessedAt
				}
			}
			if oldestKey != "" {
				delete(s.queryCache, oldestKey)
			}
		}
	}
	s.queryCache[cacheKey] = embeddingQueryCacheEntry{
		vector:     vector,
		expiresAt:  now.Add(embeddingQueryCacheTTL),
		accessedAt: now,
	}
	s.mu.Unlock()
	return vector, nil
}

// filterMatches 把向量命中回表成条目，按相似度阈值 / 已读星标 / 静音 / 排除自身过滤，保持距离顺序。
func (s *embeddingService) filterMatches(ctx context.Context, matches []repository.VecMatch, minSimilarity float64, unreadOnly, starredOnly bool, excludeID int64) ([]SemanticSearchHit, error) {
	if len(matches) == 0 {
		return nil, nil
	}
	ids := make([]int64, 0, len(matches))
	for _, m := range matches {
		if m.EntryID == excludeID {
			continue
		}
		if minSimilarity > 0 && 1-m.Distance < minSimilarity {
			continue
		}
		ids = append(ids, m.EntryID)
	}
	if len(ids) == 0 {
		return nil, nil
	}
	entries, err := s.entries.GetByIDs(ctx, ids)
	if err != nil {
		return nil, err
	}
	byID := make(map[int64]model.Entry, len(entries))
	for _, entry := range entries {
		byID[entry.ID] = entry
	}
	hits := make([]SemanticSearchHit, 0, len(ids))
	for _, m := range matches {
		if m.EntryID == excludeID {
			continue
		}
		score := 1 - m.Distance
		if minSimilarity > 0 && score < minSimilarity {
			continue
		}
		entry, ok := byID[m.EntryID]
		if !ok || entry.Muted {
			continue
		}
		if unreadOnly && entry.Read {
			continue
		}
		if starredOnly && !entry.Starred {
			continue
		}
		hits = append(hits, SemanticSearchHit{Entry: entry, Score: score})
	}
	return hits, nil
}

// Search 语义搜索：KNN 过取 → 回表过滤 → 相似度阈值 → 分页。
func (s *embeddingService) Search(ctx context.Context, params SemanticSearchParams) (SemanticSearchResult, error) {
	query := strings.TrimSpace(params.Query)
	if query == "" {
		return SemanticSearchResult{}, embeddingUnavailable("empty_query", "搜索词不能为空")
	}
	settings, backend, err := s.readyBackend(ctx, false)
	if err != nil {
		return SemanticSearchResult{}, err
	}
	qvec, err := s.queryVector(ctx, settings, backend, query)
	if err != nil {
		return SemanticSearchResult{}, err
	}
	limit := params.Limit
	if limit <= 0 {
		limit = 30
	}
	if limit > 100 {
		limit = 100
	}
	offset := params.Offset
	if offset < 0 {
		offset = 0
	}
	// 未读 / 星标不能下推到 vec0（状态会变），先 k×4 过取再回表过滤；不够就放大 k 重查（上限 200）。
	var publishedAfter *int64
	if params.PublishedAfter != nil && !params.PublishedAfter.IsZero() {
		ts := params.PublishedAfter.Unix()
		publishedAfter = &ts
	}
	k := min(max((limit+offset)*4, 20), embeddingMaxKNN)
	var filtered []SemanticSearchHit
	for {
		matches, err := s.repo.Search(ctx, qvec, k, params.FeedID, publishedAfter)
		if err != nil {
			return SemanticSearchResult{}, embeddingUnavailable("search_failed", err.Error())
		}
		filtered, err = s.filterMatches(ctx, matches, settings.minSimilarity, params.UnreadOnly, params.StarredOnly, 0)
		if err != nil {
			return SemanticSearchResult{}, embeddingUnavailable("search_failed", err.Error())
		}
		if len(filtered) >= offset+limit || len(matches) < k || k >= embeddingMaxKNN {
			break
		}
		k = min(k*2, embeddingMaxKNN)
	}
	total := len(filtered)
	if offset >= total {
		return SemanticSearchResult{Hits: []SemanticSearchHit{}, Total: total}, nil
	}
	end := min(offset+limit, total)
	return SemanticSearchResult{Hits: filtered[offset:end], Total: total}, nil
}

// Similar 找相似条目：已嵌入直接 KNN；未嵌入先按需现算一次并落索引。
func (s *embeddingService) Similar(ctx context.Context, entryID int64, limit int) (SemanticSearchResult, error) {
	entry, err := s.entries.GetByID(ctx, entryID)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return SemanticSearchResult{}, embeddingUnavailable("not_found", "条目不存在")
		}
		return SemanticSearchResult{}, embeddingUnavailable("error", err.Error())
	}
	settings, backend, err := s.readyBackend(ctx, true)
	if err != nil {
		return SemanticSearchResult{}, err
	}
	if limit <= 0 {
		limit = 10
	}
	if limit > 50 {
		limit = 50
	}

	vec, err := s.repo.GetVector(ctx, entryID)
	if err != nil {
		return SemanticSearchResult{}, embeddingUnavailable("search_failed", err.Error())
	}
	if len(vec) == 0 {
		text := BuildEmbeddingTextWithSummary(entry, s.summaryText(ctx, entryID), settings.textChars)
		if strings.TrimSpace(text) == "" {
			return SemanticSearchResult{}, embeddingUnavailable("empty_text", "这条内容没有可向量化的文字")
		}
		vectors, returnedModel, _, embedErr := s.callEmbed(ctx, backend, settings, plugin.EmbeddingPurposeDocument, []string{text})
		if embedErr != nil {
			return SemanticSearchResult{}, embeddingUnavailable("embed_failed", embedErr.Error())
		}
		vec = vectors[0]
		modelKey := strings.TrimSpace(returnedModel)
		if modelKey == "" {
			modelKey = s.modelKey(settings, backend)
		}
		if settings.storedModel != "" && modelKey != settings.storedModel {
			reason := fmt.Sprintf("embedding 模型已从 %s 变为 %s，需要重建索引", settings.storedModel, modelKey)
			s.setStale(reason)
			return SemanticSearchResult{}, embeddingUnavailable("stale", reason)
		}

		s.opMu.Lock()
		vecDim, dimErr := s.repo.VecTableDim(ctx)
		if dimErr == nil {
			if vecDim == 0 {
				dimErr = s.repo.CreateVecTable(ctx, len(vec))
			} else if vecDim != len(vec) {
				dimErr = fmt.Errorf("embedding 维度（%d）与向量索引维度（%d）不一致，需要重建索引", len(vec), vecDim)
			}
		}
		if dimErr == nil {
			publishedAt := embeddingEntryTimestamp(entry)
			dimErr = s.repo.SaveVector(ctx, repository.EmbeddingRecord{
				EntryID:     entry.ID,
				Model:       modelKey,
				Dim:         len(vec),
				ContentHash: hashEmbeddingText(text),
				Status:      "ok",
			}, vec, entry.FeedID, publishedAt)
		}
		updates := map[string]string{}
		if settings.storedModel == "" {
			updates[keyAIEmbeddingModel] = modelKey
		}
		if settings.storedDim == 0 {
			updates[keyAIEmbeddingDim] = strconv.Itoa(len(vec))
		}
		s.opMu.Unlock()
		if dimErr != nil {
			return SemanticSearchResult{}, embeddingUnavailable("search_failed", dimErr.Error())
		}
		if len(updates) > 0 {
			_ = s.settings.SetMany(ctx, updates)
		}
	}

	k := min(max(limit*4+8, 20), embeddingMaxKNN)
	matches, err := s.repo.Search(ctx, vec, k, nil, nil)
	if err != nil {
		return SemanticSearchResult{}, embeddingUnavailable("search_failed", err.Error())
	}
	filtered, err := s.filterMatches(ctx, matches, settings.minSimilarity, false, false, entryID)
	if err != nil {
		return SemanticSearchResult{}, embeddingUnavailable("search_failed", err.Error())
	}
	// 自身条目可能占掉过一个 k 名额：过滤后不足且 k 未到上限时放大重查一次。
	if len(filtered) < limit && len(matches) >= k && k < embeddingMaxKNN {
		k = min(k*2, embeddingMaxKNN)
		if matches, err = s.repo.Search(ctx, vec, k, nil, nil); err == nil {
			if filtered, err = s.filterMatches(ctx, matches, settings.minSimilarity, false, false, entryID); err != nil {
				return SemanticSearchResult{}, embeddingUnavailable("search_failed", err.Error())
			}
		}
	}
	total := len(filtered)
	if len(filtered) > limit {
		filtered = filtered[:limit]
	}
	if filtered == nil {
		filtered = []SemanticSearchHit{}
	}
	return SemanticSearchResult{Hits: filtered, Total: total}, nil
}

// ---- 内容变更钩子（抓全文 / 摘要落库后重算 embedding） ----

var (
	embeddingReindexMu sync.RWMutex
	embeddingReindexFn func(ctx context.Context, entryID int64)
)

// SetEntryEmbeddingReindexer 装配「条目内容变更 → 重算 embedding」回调（main.go 启动时调用；传 nil 复位）。
func SetEntryEmbeddingReindexer(fn func(ctx context.Context, entryID int64)) {
	embeddingReindexMu.Lock()
	embeddingReindexFn = fn
	embeddingReindexMu.Unlock()
}

// notifyEntryContentChanged 条目正文 / 摘要变化后通知语义索引重算（未装配时零回归）。
// 用独立短超时上下文，不绑定请求生命周期（异步 / 后台更稳）。
func notifyEntryContentChanged(ctx context.Context, entryID int64) {
	embeddingReindexMu.RLock()
	fn := embeddingReindexFn
	embeddingReindexMu.RUnlock()
	if fn == nil || entryID <= 0 {
		return
	}
	// 并发上限保护：大量摘要 / 正文同时落库时超出并发的事件直接跳过，
	// 由 sweep 的 hash 巡检兜底重算（不无限起 goroutine）。
	select {
	case embeddingReindexSem <- struct{}{}:
	default:
		return
	}
	go func() {
		defer func() { <-embeddingReindexSem }()
		callCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 10*time.Second)
		defer cancel()
		fn(callCtx, entryID)
	}()
}

// entryHashes 提取一批条目的入库 hash（投递向量化队列用）。
func entryHashes(entries []model.Entry) []string {
	hashes := make([]string, 0, len(entries))
	for _, entry := range entries {
		if entry.Hash != "" {
			hashes = append(hashes, entry.Hash)
		}
	}
	return hashes
}
