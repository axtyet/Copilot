//go:generate mockgen -source=$GOFILE -destination=mock/$GOFILE -package=mock
package service

import (
	"context"
	"encoding/json"
	"fmt"
	"math"
	"net/http"
	"net/url"
	"sort"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"golang.org/x/sync/errgroup"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/localsummary"
	"krss/backend/internal/repository"
	"krss/backend/internal/service/ai"
	"krss/backend/pkg/logger"
	"krss/backend/pkg/network"
)

// TranslateBlockResult represents a translated block result.
type TranslateBlockResult struct {
	Index int    `json:"index"`
	HTML  string `json:"html"`
	// Fallback：这个块是免费通道失败后由模型兜底译出来的（前端据此提示）
	Fallback bool
	// UsedChannel：免费通道实际命中的通道（如 google / youdao），仅服务端用来
	// 记录真实服务名，不推给前端。
	UsedChannel string `json:"-"`
}

// TranslateBlockInfo represents original block info.
type TranslateBlockInfo struct {
	Index         int
	HTML          string
	NeedTranslate bool
}

// BatchArticleInput represents input for batch translation.
type BatchArticleInput struct {
	ID      string
	Title   string
	Summary string
}

// BatchTranslateResult represents a single article's translation result.
type BatchTranslateResult struct {
	ID      string  `json:"id"`
	Title   *string `json:"title"`
	Summary *string `json:"summary"`
	Cached  bool    `json:"cached,omitempty"`
	// Provider / Model：这条标题/摘要实际用的提供商与模型（免费通道只有 Provider）。
	// 前端据此在列表「摘要」徽标完成态显示「提供商（· 模型）」。
	Provider string `json:"provider,omitempty"`
	Model    string `json:"model,omitempty"`
}

// AIService provides AI-related operations like summarization and translation.
type AIService interface {
	// GetCachedSummary returns a cached summary if available.
	GetCachedSummary(ctx context.Context, entryID int64, isReadability bool) (*model.AISummary, error)
	// Summarize generates a summary using AI streaming.
	// Returns channels for text chunks and errors.
	Summarize(ctx context.Context, entryID int64, content, title string, isReadability bool) (<-chan string, <-chan error, error)
	// SummarizeLocal 不调用模型，用本地 TF-IDF + TextRank 生成抽取式摘要并落缓存/状态；
	// 未配置模型或模型调用失败时由 handler 兜底使用。
	SummarizeLocal(ctx context.Context, entryID int64, content, title string, isReadability bool) (string, error)
	// SaveSummary saves a summary to cache.
	SaveSummary(ctx context.Context, entryID int64, isReadability bool, summary string) error
	// GetSummaryStatuses 批量取 AI 摘要生成状态（摘要中/已完成/失败 + 失败原因、模型提供商），供列表徽章展示。
	GetSummaryStatuses(ctx context.Context, entryIDs []int64, isReadability bool) (map[int64]model.AISummaryStatus, error)
	// FinishSummary 收尾摘要状态：errMsg 为空写 done，否则写 failed。
	FinishSummary(ctx context.Context, entryID int64, isReadability bool, errMsg string) error
	// GetEntryBriefs 批量读条目页「一句话摘要」缓存（只读，绝不触发生成）。
	GetEntryBriefs(ctx context.Context, entryIDs []int64) (map[int64]model.EntryBrief, error)
	// WarmEntryBrief 确保某条的一句话摘要已生成并落缓存：
	// 已就绪返回 alreadyReady=true；否则起后台任务（single-flight）返回 false。
	// 条目没有可总结的文字时也返回 true（不生成、不占位）。
	WarmEntryBrief(ctx context.Context, entryID int64) (alreadyReady bool, err error)
	// RegenerateEntryBrief 清掉旧缓存并重新生成（右键「重写一句话摘要」）。
	RegenerateEntryBrief(ctx context.Context, entryID int64) (queued bool, err error)
	// ClearAllBriefs 清空全部一句话摘要缓存（随「清空 AI 缓存」一起调用）。
	ClearAllBriefs(ctx context.Context) (int64, error)
	// GetSummaryLanguage returns the configured summary language.
	GetSummaryLanguage(ctx context.Context) string

	// GetCachedTranslation returns a cached translation if available.
	GetCachedTranslation(ctx context.Context, entryID int64, isReadability bool) (*model.AITranslation, error)
	// GetCachedTranslations 批量取整篇译文（54-1）：只读缓存、绝不触发翻译。
	// 列表卡片要「在外面就看到译文」，而列表里不能开 SSE（同源 6 条并发，见 §2.50），
	// 所以走这条只读的口子 —— 译文多半已由滚动预载 `WarmTranslation` 落库。
	// 返回 entryID → 译文 HTML；没缓存过的条目不出现在结果里。
	GetCachedTranslations(ctx context.Context, entryIDs []int64, isReadability bool) (map[int64]string, error)
	// GetTranslationStatuses 批量取逐条翻译状态（translating/done/failed + 失败原因），
	// 供列表展示「翻译中 / 已完成 / 失败」。只返回有状态行的条目。
	GetTranslationStatuses(ctx context.Context, entryIDs []int64, isReadability bool) (map[int64]model.AITranslationStatus, error)
	// TranslateBlocks parses HTML into blocks and translates them in parallel.
	// Returns block info, a channel of results (in completion order), and an error channel.
	TranslateBlocks(ctx context.Context, entryID int64, content, title string, isReadability bool) ([]TranslateBlockInfo, <-chan TranslateBlockResult, <-chan error, error)
	// WarmTranslation 只负责「把译文算出来落缓存」，不往客户端推任何东西（50-1）。
	// 预载用它取代流式请求：SSE 是长连接，浏览器同源 HTTP/1.1 只有 6 条并发，
	// 预载各占一条会把普通请求（设置、其他条目）全部堵在门外（实测第 6 条时卡 45.6s）。
	// 返回 alreadyCached=true 表示之前就翻好了；false 表示这次刚起后台任务。
	WarmTranslation(ctx context.Context, entryID int64, content, title string, isReadability bool) (alreadyCached bool, err error)
	// SaveTranslation saves a translation to cache.
	SaveTranslation(ctx context.Context, entryID int64, isReadability bool, content string) error
	// TranslateBatch translates multiple articles' titles and summaries.
	// Returns a channel of results and an error channel.
	TranslateBatch(ctx context.Context, articles []BatchArticleInput) (<-chan BatchTranslateResult, <-chan error, error)
	// ClearAllCache deletes all AI cache data (summaries, translations, list translations).
	// Returns the number of deleted records for each type.
	ClearAllCache(ctx context.Context) (summaries, translations, listTranslations int64, err error)

	// JudgeQuality 对一篇文章做质量打分/分类（issue #12）：可按场景配置走 TypeSafe（Jev）
	// 或普通模型提供商的 Complete()。只计算、不落库，落库由调用方（质量打分 handler）用
	// EntryAIQualityRepository 完成，因为这里拿不到 entryID。
	JudgeQuality(ctx context.Context, title, content string) (*QualityScore, error)

	// JudgeReadingDecision 对一篇文章做阅读判定（阅读判定层 v1 §1.3）：按「推荐 · 阅读判定」场景
	// 解析 TypeSafe 提供商；场景未配置（空）或非 TypeSafe 时返回 (nil, nil)（fail open，不判定）。
	// 只计算、不落库。learned 为行为学到的偏好短句（推荐视图 v1 · P），作为补充信号传入。
	JudgeReadingDecision(ctx context.Context, title, content, learned string) (*ReadingDecisionScore, error)
	// ReadingDecisionSceneReady 报告阅读判定场景是否就绪（「推荐 · 阅读判定」场景配了 TypeSafe 提供商；画像非空由触发侧再判）。
	ReadingDecisionSceneReady(ctx context.Context) bool
	// JudgeIntent 判定「这篇内容是否符合这段意图描述（含排除边界）」：场景 quality 配 TypeSafe 时
	// 走 Jev noul 问题（≥0.6 命中），否则回退普通聊天模型 Complete + YES/NO 解析。失败/超时 = err，
	// 规则侧按不命中处理（fail open）。confidence 取模型给的置信度，没有则回落到判定电平。
	JudgeIntent(ctx context.Context, title, content, intentText string) (matched bool, confidence float64, err error)

	// Complete 与 ModelName 让过滤规则侧复用同一套 AI 配置（AI 条件判定、自然语言建规则）。
	Complete(ctx context.Context, systemPrompt, content string) (string, error)
	// CompleteRecommendProfile 用「推荐 · 画像生成」场景的聊天模型做阅读画像归纳；
	// 场景为空时跟随当前使用（与其它聊天场景一致）。
	CompleteRecommendProfile(ctx context.Context, systemPrompt, content string) (string, error)
	ModelName(ctx context.Context) string

	// PodcastTranslationCapabilities 报告字幕翻译可用能力（fast 免费通道 / ai 模型）。
	PodcastTranslationCapabilities(ctx context.Context) (fast bool, aiReady bool, model string)
	// TranslatePodcastSubtitles 翻译整份播客字幕（模式 fast=免费极速/单遍，polished=AI 语境精翻）。
	TranslatePodcastSubtitles(ctx context.Context, req PodcastSubtitleTranslationRequest, onProgress func(PodcastSubtitleTranslationProgress)) (*PodcastSubtitleTranslationResult, error)

	// GetTTSConfig 返回「语音合成代理」要用的配置。providerID 为空时用当前「使用中」
	// 提供商的 baseURL/密钥；非空时用 ai.providers 中对应那条（云端 TTS 指定服务商）。
	// TTS 模型与音色读 ai.tts_model / ai.tts_voice；模型缺省按上游 host 区分：
	// 官方端点走 Realtime 默认模型，其余兼容服务默认 tts-1；音色默认 alloy。
	// 只解析配置、不发请求；endpoint 代理层拿到它自己打 {baseURL}/audio/speech 或 Realtime。
	GetTTSConfig(ctx context.Context, providerID string) (TTSConfig, error)

	// QualitySceneReady 报告「质量打分场景」当前是否解析得到可用提供商（TypeSafe 或普通模型）。
	// 入库自动打分（issue #12 阶段二）据此在「场景没配好」时直接跳过，不逐条抛错。
	QualitySceneReady(ctx context.Context) bool

	// WithEntryBriefRepository 装配「一句话摘要」缓存仓储。
	WithEntryBriefRepository(repo repository.AIEntryBriefRepository) AIService
	// WithRouteResolver 装配「按域解析代理」路由器（ProxySourceService 实现），
	// 让 AI 出网始终遵循域名代理规则，而不只看 ai.use_proxy。
	WithRouteResolver(resolver AIProxyRouteResolver) AIService
	// SetClientFactory 装配网络客户端工厂（按域规则 / smart 建客户端）。
	SetClientFactory(factory *network.ClientFactory) AIService
}

// TTSConfig 是语音合成代理所需的已解析配置（不含请求内容）。
type TTSConfig struct {
	BaseURL string
	APIKey  string
	Model   string
	Voice   string
}

type aiService struct {
	summaryRepo         repository.AISummaryRepository
	translationRepo     repository.AITranslationRepository
	listTranslationRepo repository.AIListTranslationRepository
	settingsRepo        repository.SettingsRepository
	entryRepo           repository.EntryRepository
	feedRepo            repository.FeedRepository
	rateLimiter         *ai.RateLimiter
	// clientFactory：走「设置 → 网络」里配的代理（免 key 翻译通道要用；为 nil 时退回默认客户端）
	clientFactory *network.ClientFactory
	// routeResolver：按目标域解析代理规则（ProxySourceService 实现）。有它时域名规则始终生效，
	// 不再只由 ai.use_proxy 决定是否走代理。
	routeResolver AIProxyRouteResolver
	// 预载落缓存（WarmTranslation）的 single-flight 表：key = entryID|可读|语言。
	// 没有它，预载滚动路过同一条目会重复翻好几遍（每遍都是真金白银的模型/通道调用）。
	// 一句话摘要（WarmEntryBrief）也共用这张表，key 前缀 brief|。
	warmMu       sync.Mutex
	warmInFlight map[string]struct{}
	// entryBriefRepo 条目页「一句话摘要」缓存（迁移 49）；为 nil 时该功能视为未启用。
	entryBriefRepo repository.AIEntryBriefRepository
}

// AIProxyRouteResolver 按目标域解析应使用的代理（由 ProxySourceService 实现）。
// 域名规则命中「直连」时返回 ok=true 且 URL 为空，表示该域显式直连、优先于全局 / ai.use_proxy。
type AIProxyRouteResolver interface {
	ProxyURLForHost(ctx context.Context, host string, feedID int64) (string, bool)
}

// WithRouteResolver 装配按域解析代理的路由器，返回自身便于链式装配。
func (s *aiService) WithRouteResolver(resolver AIProxyRouteResolver) AIService {
	s.routeResolver = resolver
	return s
}

// WithEntryBriefRepository 装配「一句话摘要」缓存仓储，返回自身便于链式装配。
func (s *aiService) WithEntryBriefRepository(repo repository.AIEntryBriefRepository) AIService {
	s.entryBriefRepo = repo
	return s
}

// SetClientFactory 装配网络客户端工厂，返回自身便于链式装配。
func (s *aiService) SetClientFactory(factory *network.ClientFactory) AIService {
	s.clientFactory = factory
	return s
}

// NewAIService creates a new AI service.
func NewAIService(
	summaryRepo repository.AISummaryRepository,
	translationRepo repository.AITranslationRepository,
	listTranslationRepo repository.AIListTranslationRepository,
	settingsRepo repository.SettingsRepository,
	rateLimiter *ai.RateLimiter,
) AIService {
	return NewAIServiceWithFeedContext(summaryRepo, translationRepo, listTranslationRepo, settingsRepo, rateLimiter, nil, nil)
}

func NewAIServiceWithFeedContext(
	summaryRepo repository.AISummaryRepository,
	translationRepo repository.AITranslationRepository,
	listTranslationRepo repository.AIListTranslationRepository,
	settingsRepo repository.SettingsRepository,
	rateLimiter *ai.RateLimiter,
	entryRepo repository.EntryRepository,
	feedRepo repository.FeedRepository,
	clientFactory ...*network.ClientFactory,
) AIService {
	var factory *network.ClientFactory
	if len(clientFactory) > 0 {
		factory = clientFactory[0]
	}
	return &aiService{
		summaryRepo:         summaryRepo,
		translationRepo:     translationRepo,
		listTranslationRepo: listTranslationRepo,
		settingsRepo:        settingsRepo,
		entryRepo:           entryRepo,
		feedRepo:            feedRepo,
		rateLimiter:         rateLimiter,
		clientFactory:       factory,
	}
}

func (s *aiService) GetCachedSummary(ctx context.Context, entryID int64, isReadability bool) (*model.AISummary, error) {
	language := s.GetSummaryLanguage(ctx)
	return s.summaryRepo.Get(ctx, entryID, isReadability, language)
}

// summarySceneMode 返回摘要场景的特殊模式：""（跟随/指定模型）、"free"（免费翻译 + 本地规则）、
// "local"（只用本地规则）。这两个模式都不调用 AI 模型，由 SummarizeLocal 统一兜底执行。
func (s *aiService) summarySceneMode(ctx context.Context) string {
	if s.settingsRepo == nil {
		return ""
	}
	st, err := s.settingsRepo.Get(ctx, keyAISceneSummary)
	if err != nil || st == nil {
		return ""
	}
	switch strings.TrimSpace(st.Value) {
	case "free", "local":
		return strings.TrimSpace(st.Value)
	default:
		return ""
	}
}

// sceneSettingValue 读取某个场景键的原始值（用于判断翻译场景是否显式选了 free）。
func (s *aiService) sceneSettingValue(ctx context.Context, key string) string {
	if s.settingsRepo == nil {
		return ""
	}
	st, err := s.settingsRepo.Get(ctx, key)
	if err != nil || st == nil {
		return ""
	}
	return strings.TrimSpace(st.Value)
}

// loadEntryForFullContent 回库取条目，供「回库补全正文」与后续元信息（feedID / 摘要提示词）
// 复用同一次查询，避免一次摘要 / 翻译里重复 GetByID（P3-1）。
// entryRepo 未配置、entryID 非法或查询失败返回 nil（调用方按旧行为回退）。
func (s *aiService) loadEntryForFullContent(ctx context.Context, entryID int64) *model.Entry {
	if s.entryRepo == nil || entryID <= 0 {
		return nil
	}
	entry, err := s.entryRepo.GetByID(ctx, entryID)
	if err != nil {
		logger.Warn("ai resolve full content failed, fallback to request content", "module", "service", "action", "fetch", "resource", "ai", "result", "degraded", "entry_id", entryID, "error", err)
		return nil
	}
	return &entry
}

// feedIDFromEntry 取已加载条目的订阅 id；条目没取到（entryRepo 缺失 / 查询失败）返回 0。
func feedIDFromEntry(entry *model.Entry) int64 {
	if entry == nil {
		return 0
	}
	return entry.FeedID
}

// resolveFullSourceContent 用已回库的条目补全请求正文，避免前端列表预览截断后的
// 正文（如 2000 字符）被直接送进摘要 / 翻译（issue #32）。
//
// 规则：
//   - entry == nil（entryRepo 未配置 / entryID 非法 / 查询失败）→ 原样返回 reqContent；
//   - 阅读模式且 readable_content 非空 → 用 readable_content；否则用 entry.content；
//     库源都为空 → 原样返回 reqContent；
//   - reqContent 为空 → 用库里的源正文；
//   - reqContent 是库源前缀 → 用库源全文；
//   - 否则原样返回 reqContent（自动翻译流程传入的是译文 HTML，不是原文前缀，必须保留）。
//
// 前提（P3-2）：任何非空的「库源前缀」都视为列表截断预览（含极短前缀，如 "<"），
// 没有最小长度或截断标记校验 —— 当前调用方只会传列表预览、手动全文或译文，
// 不存在「只想摘要开头一段」的诉求；若未来有此类调用方需改走独立入口。
// 另外若列表快照之后 DB 正文被刷新覆盖，旧前缀不再匹配时会回退 reqContent（即旧行为）。
func resolveFullSourceContent(entry *model.Entry, isReadability bool, reqContent string) string {
	if entry == nil {
		return reqContent
	}
	dbSrc := ""
	if isReadability && entry.ReadableContent != nil && strings.TrimSpace(*entry.ReadableContent) != "" {
		dbSrc = *entry.ReadableContent
	} else if entry.Content != nil && strings.TrimSpace(*entry.Content) != "" {
		dbSrc = *entry.Content
	}
	if dbSrc == "" {
		return reqContent
	}
	if reqContent == "" {
		return dbSrc
	}
	// 全等已被 HasPrefix 包含，无需单独判断（P3-4）。
	if strings.HasPrefix(dbSrc, reqContent) {
		return dbSrc
	}
	return reqContent
}

func (s *aiService) Summarize(ctx context.Context, entryID int64, content, title string, isReadability bool) (<-chan string, <-chan error, error) {
	language := s.GetSummaryLanguage(ctx)
	entry := s.loadEntryForFullContent(ctx, entryID)
	content = resolveFullSourceContent(entry, isReadability, content)
	// 摘要场景选了「只用免费」或「只用本地规则」时不走模型调用；返回错误让 handler
	// 按既有兜底路径调用 SummarizeLocal（它会按模式决定要不要先走免费翻译）。
	if mode := s.summarySceneMode(ctx); mode != "" {
		return nil, nil, fmt.Errorf("summary scene uses %s mode without AI model", mode)
	}
	// Get AI configuration（50 批 1.2：摘要场景可用单独的提供商配置）
	cfg, err := s.getAIConfigForScene(ctx, SceneSummary)
	if err != nil {
		_ = s.summaryRepo.UpsertStatus(ctx, entryID, isReadability, language, "failed", err.Error(), "", "")
		return nil, nil, err
	}

	// Create provider（复用这次已回库的 entry 取 feedID，不再重复 GetByID）
	provider, err := s.newAIProviderForFeed(ctx, feedIDFromEntry(entry), cfg)
	if err != nil {
		logger.Warn("ai provider create failed", "module", "service", "action", "fetch", "resource", "ai", "result", "failed", "provider", cfg.Provider, "model", cfg.Model, "error", err)
		_ = s.summaryRepo.UpsertStatus(ctx, entryID, isReadability, language, "failed", err.Error(), providerDisplayName(cfg), cfg.Model)
		return nil, nil, fmt.Errorf("create provider: %w", err)
	}

	// Wait for rate limiter
	if err := s.rateLimiter.Wait(ctx); err != nil {
		logger.Warn("ai rate limit wait failed", "module", "service", "action", "fetch", "resource", "ai", "result", "failed", "error", err)
		_ = s.summaryRepo.UpsertStatus(ctx, entryID, isReadability, language, "failed", err.Error(), providerDisplayName(cfg), cfg.Model)
		return nil, nil, fmt.Errorf("rate limit: %w", err)
	}

	// 记「摘要中」并记下所用模型提供商（供列表徽章悬停展示）。
	if statusErr := s.summaryRepo.UpsertStatus(ctx, entryID, isReadability, language, "translating", "", providerDisplayName(cfg), cfg.Model); statusErr != nil {
		logger.Warn("ai summary status write failed", "module", "service", "action", "summarize", "resource", "ai", "result", "failed", "entry_id", entryID, "status", "translating", "error", statusErr)
	}

	// Get language setting
	// Build system prompt（复用已回库的 entry，避免 getSummaryPromptReminder 再查一次）
	systemPrompt := s.buildSummarizeSystemPromptForEntry(ctx, entry, title)

	// Convert HTML to plain text to save tokens
	plainText := ai.HTMLToText(content)

	// Wrap input with <input> tags
	wrappedInput := ai.WrapInput(plainText)

	// Start streaming
	textCh, errCh := provider.SummarizeStream(ctx, systemPrompt, wrappedInput)
	logger.Info("ai summarize stream started", "module", "service", "action", "fetch", "resource", "ai", "result", "ok", "entry_id", entryID, "provider", cfg.Provider, "model", cfg.Model)

	return textCh, errCh, nil
}

// LocalSummaryProvider / LocalSummaryModel：本地基础摘要写入状态表的来源标识。
const (
	LocalSummaryProvider = "本地规则"
	LocalSummaryModel    = "TF-IDF + TextRank"
	LocalBriefModel      = "规则提炼"
)

// 摘要「只用免费」模式下的免费翻译预算：控制单次摘要的请求数、并发与总耗时，
// 避免长文把免费通道占满（自动翻译也可能同时在用同一通道）。
const (
	summaryFreeTranslateChunkRunes  = 800
	summaryFreeTranslateMaxRunes    = 4000
	summaryFreeTranslateTimeout     = 15 * time.Second
	summaryFreeTranslateConcurrency = 2
	// freeTranslateGlobalConcurrency：摘要「只用免费」、正文翻译、列表批量翻译共享的进程级免费通道并发额度
	// （与 ai 包每通道在飞上限 3 对齐），避免各路径各自限额在极端情况下叠加打满免费通道。
	freeTranslateGlobalConcurrency = 3
	// freeTranslateGateWaitTimeout：抢不到全局额度时最多等待这么久，超时快速失败。
	// 不能无限等：WarmTranslation 的后台任务用 context.Background()，额度打满时若无限排队会挂死。
	freeTranslateGateWaitTimeout = 5 * time.Second
)

// translateFreeTextChannelsWithChannel 抽成变量：生产走插件通道轮询，
// service 层单测可替换成桩，验证成功/失败/分块拼接与不回落模型；读写由 freeTranslateStubMu 保护。
var (
	translateFreeTextChannelsWithChannel  = translateFreeTextChannelsMixed
	translateFreeTextsChannelsWithChannel = translateFreeTextsChannelsMixed
	freeTranslateStubMu                   sync.RWMutex
	freeTranslateSlots                    = make(chan struct{}, freeTranslateGlobalConcurrency)
)

// reserveFreeTranslateSlot 抢占一个全局免费翻译并发槽：ctx 取消或等待超时都会放弃，
// 保证后台预载（context.Background）也不会无限排队。
func reserveFreeTranslateSlot(ctx context.Context) error {
	// 先非阻塞抢一次，避免槽位与超时定时器同时就绪时 select 随机选到 timer.C 的伪 busy。
	select {
	case freeTranslateSlots <- struct{}{}:
		return nil
	default:
	}
	timer := time.NewTimer(freeTranslateGateWaitTimeout)
	defer timer.Stop()
	select {
	case freeTranslateSlots <- struct{}{}:
		return nil
	case <-ctx.Done():
		return ctx.Err()
	case <-timer.C:
		return fmt.Errorf("free translate concurrency busy (limit %d)", freeTranslateGlobalConcurrency)
	}
}

// translateFreeTextGated 是 service 层所有免费翻译调用的统一入口：先抢占全局并发额度，
// 再调用免费通道调度器；摘要、正文块、列表批量共用同一份额度，失败/取消时立刻释放。
func translateFreeTextGated(ctx context.Context, client *http.Client, channels []string, text, targetLang string) (string, string, error) {
	if err := reserveFreeTranslateSlot(ctx); err != nil {
		return "", "", err
	}
	defer func() { <-freeTranslateSlots }()
	freeTranslateStubMu.RLock()
	fn := translateFreeTextChannelsWithChannel
	freeTranslateStubMu.RUnlock()
	return fn(ctx, client, channels, text, targetLang)
}

// translateFreeTextsGated 批量版入口：与单段翻译共用同一份全局并发额度与测试桩。
func translateFreeTextsGated(ctx context.Context, client *http.Client, channels []string, texts []string, targetLang string) ([]string, string, error) {
	if err := reserveFreeTranslateSlot(ctx); err != nil {
		return nil, "", err
	}
	defer func() { <-freeTranslateSlots }()
	freeTranslateStubMu.RLock()
	fn := translateFreeTextsChannelsWithChannel
	freeTranslateStubMu.RUnlock()
	return fn(ctx, client, channels, texts, targetLang)
}

// translateSegmentsIndividuallyGated 逐段翻译网关版本：分隔符被翻译器改写时逐段重试，
// 每段同样走全局并发额度。
func translateSegmentsIndividuallyGated(ctx context.Context, client *http.Client, channels []string, blockHTML string, segments []string, targetLang string) (string, bool) {
	if len(segments) == 0 {
		return "", false
	}
	parts := make([]string, len(segments))
	for i, seg := range segments {
		text := strings.TrimSpace(seg)
		if text == "" {
			parts[i] = ""
			continue
		}
		out, _, err := translateFreeTextGated(ctx, client, channels, text, targetLang)
		if err != nil {
			return "", false
		}
		parts[i] = strings.TrimSpace(out)
	}
	return ai.ApplySegmentedTranslation(blockHTML, parts)
}

// summarizeViaProvider 走选中的 summary Provider 生成一句话摘要；未选中或失败返回 ok=false。
func (s *aiService) summarizeViaProvider(ctx context.Context, entryID int64, title, content, language string) (string, bool) {
	inv := ProviderInvokerFn()
	if !inv.HasSelected(ctx, plugin.ProviderKindSummary) {
		return "", false
	}
	res, err := inv.Invoke(ctx, plugin.ProviderKindSummary, plugin.SummaryRequest{Title: title, Content: content, Language: language})
	if err != nil {
		logger.Warn("summary provider failed, fallback local", "module", "service", "action", "summary", "error", err)
		return "", false
	}
	resp := plugin.SummaryResponse{}
	if len(res.Payload) > 0 {
		if jerr := json.Unmarshal(res.Payload, &resp); jerr != nil {
			logger.Warn("summary provider payload decode failed", "module", "service", "action", "summary", "error", jerr)
			return "", false
		}
	}
	if strings.TrimSpace(resp.Error) != "" {
		return "", false
	}
	out := strings.TrimSpace(resp.Summary)
	if out == "" {
		return "", false
	}
	return out, true
}

func (s *aiService) SummarizeLocal(ctx context.Context, entryID int64, content, title string, isReadability bool) (string, error) {
	language := s.GetSummaryLanguage(ctx)
	entry := s.loadEntryForFullContent(ctx, entryID)
	content = resolveFullSourceContent(entry, isReadability, content)
	// 选中 summary Provider 时先走插件生成；未选中 / 失败回落本地规则摘要（零回归）。
	if summary, ok := s.summarizeViaProvider(ctx, entryID, title, content, language); ok {
		if err := s.SaveSummary(ctx, entryID, isReadability, summary); err != nil {
			return "", err
		}
		return summary, nil
	}
	plain := strings.TrimSpace(ai.HTMLToText(content))
	summaryTitle := title
	// 摘要场景「只用免费」：先复用已缓存译文，否则用免费通道翻译再交给本地规则；
	// 翻译不可用/失败时仍用原文走本地规则，绝不调用收费模型。
	if s.summarySceneMode(ctx) == "free" {
		translatedBody := false
		if s.translationRepo != nil {
			if cached, err := s.translationRepo.Get(ctx, entryID, isReadability, language); err == nil && cached != nil {
				if translatedPlain := strings.TrimSpace(ai.HTMLToText(cached.Content)); translatedPlain != "" {
					plain = translatedPlain
					translatedBody = true
				}
			}
		}
		if s.listTranslationRepo != nil {
			if listTr, err := s.listTranslationRepo.Get(ctx, entryID, language); err == nil && listTr != nil {
				if translatedTitle := strings.TrimSpace(listTr.Title); translatedTitle != "" {
					summaryTitle = translatedTitle
				}
			}
		}
		bodyToTranslate := ""
		if !translatedBody {
			bodyToTranslate = plain
		}
		newTitle, newBody, changed := s.translateSummaryFreeFields(ctx, entryID, feedIDFromEntry(entry), summaryTitle, bodyToTranslate, language)
		summaryTitle = newTitle
		if changed {
			plain = newBody
		}
	}
	summary := strings.TrimSpace(localsummary.Summarize(plain, summaryTitle))
	if summary == "" {
		return "", fmt.Errorf("local summary: content is empty")
	}
	if err := s.SaveSummary(ctx, entryID, isReadability, summary); err != nil {
		return "", err
	}
	if statusErr := s.summaryRepo.UpsertStatus(ctx, entryID, isReadability, language, "done", "", LocalSummaryProvider, LocalSummaryModel); statusErr != nil {
		logger.Warn("local summary status write failed", "module", "service", "action", "summarize", "resource", "ai", "result", "failed", "entry_id", entryID, "error", statusErr)
	}
	logger.Info("local summary generated", "module", "service", "action", "summarize", "resource", "ai", "result", "ok", "entry_id", entryID, "length", len([]rune(summary)))
	return summary, nil
}

// translateSummaryFreeFields 用免费翻译通道翻译摘要输入（标题 + 正文纯文本），不调用任何 AI 模型。
// 已是目标语言/空文本会跳过；正文最多翻译前 summaryFreeTranslateMaxRunes 字；没有免费通道、
// 超时或翻译失败时返回原文，让本地规则继续兜底。返回值 changed 只表示正文是否被替换为译文。
func (s *aiService) translateSummaryFreeFields(ctx context.Context, entryID, feedID int64, title, body, targetLang string) (string, string, bool) {
	newTitle := title
	newBody := body
	changed := false
	channels := s.getFreeTranslateChannels(ctx)
	if len(channels) == 0 {
		return newTitle, newBody, false
	}
	ctx = WithTranslateEntryContext(ctx, entryID, feedID)
	ctx, cancel := context.WithTimeout(ctx, summaryFreeTranslateTimeout)
	defer cancel()
	client := s.httpClientForTranslateFeed(ctx, feedID)
	if trimmedTitle := strings.TrimSpace(title); trimmedTitle != "" && !subtitleAlreadyInTargetLanguage(trimmedTitle, targetLang) {
		if translated, err := translatePlainTextFree(ctx, client, channels, trimmedTitle, targetLang); err == nil && strings.TrimSpace(translated) != "" {
			newTitle = strings.TrimSpace(translated)
		} else if err != nil {
			logger.Warn("free translate summary title failed, keeping original", "module", "service", "action", "summarize", "resource", "ai", "result", "degraded", "entry_id", entryID, "error", err)
		}
	}
	bodyForTranslation, truncated := truncateFreeSummaryBody(strings.TrimSpace(body))
	if bodyForTranslation != "" && !subtitleAlreadyInTargetLanguage(bodyForTranslation, targetLang) {
		chunks := len(splitFreeTranslateChunks(bodyForTranslation, summaryFreeTranslateChunkRunes))
		if translated, err := translatePlainTextFree(ctx, client, channels, bodyForTranslation, targetLang); err == nil && strings.TrimSpace(translated) != "" {
			newBody = strings.TrimSpace(translated)
			changed = true
			logger.Info("free translated summary body", "module", "service", "action", "summarize", "resource", "ai", "result", "ok", "entry_id", entryID, "chunks", chunks, "runes", len([]rune(bodyForTranslation)), "truncated", truncated)
		} else if err != nil {
			logger.Warn("free translate summary body failed, falling back to original text", "module", "service", "action", "summarize", "resource", "ai", "result", "degraded", "entry_id", entryID, "chunks", chunks, "runes", len([]rune(bodyForTranslation)), "truncated", truncated, "error", err)
		}
	}
	return newTitle, newBody, changed
}

// truncateFreeSummaryBody 把摘要正文限制在免费翻译预算内，避免长文发起几十次免费请求。
func truncateFreeSummaryBody(text string) (string, bool) {
	runes := []rune(text)
	if len(runes) <= summaryFreeTranslateMaxRunes {
		return text, false
	}
	return strings.TrimSpace(string(runes[:summaryFreeTranslateMaxRunes])), true
}

// translatePlainTextFree 把长纯文本切成免费通道能承受的块（Google 走 GET，URL 不能太长），
// 最多 2 路并发按顺序拼回；任意一块失败或返回空译文都返回错误，由调用方决定是否退回原文。
func translatePlainTextFree(ctx context.Context, client *http.Client, channels []string, text, targetLang string) (string, error) {
	chunks := splitFreeTranslateChunks(text, summaryFreeTranslateChunkRunes)
	if len(chunks) == 0 {
		return "", nil
	}
	results := make([]string, len(chunks))
	g, gctx := errgroup.WithContext(ctx)
	g.SetLimit(summaryFreeTranslateConcurrency)
	for i, chunk := range chunks {
		i, chunk := i, chunk
		g.Go(func() error {
			translated, _, err := translateFreeTextGated(gctx, client, channels, chunk, targetLang)
			if err != nil {
				return err
			}
			translated = strings.TrimSpace(translated)
			if translated == "" {
				return fmt.Errorf("free translate returned empty text for chunk %d/%d", i+1, len(chunks))
			}
			results[i] = translated
			return nil
		})
	}
	if err := g.Wait(); err != nil {
		return "", err
	}
	return strings.Join(results, "\n"), nil
}

// splitFreeTranslateChunks 按段落优先切块，单段超长再按 rune 硬切，保证块大小 ≤ maxRunes。
func splitFreeTranslateChunks(text string, maxRunes int) []string {
	if maxRunes <= 0 {
		maxRunes = 1600
	}
	normalized := strings.ReplaceAll(strings.ReplaceAll(text, "\r\n", "\n"), "\r", "\n")
	paragraphs := strings.Split(normalized, "\n")
	var chunks []string
	current := make([]rune, 0, maxRunes)
	flush := func() {
		if len(current) > 0 {
			chunks = append(chunks, strings.TrimSpace(string(current)))
			current = current[:0]
		}
	}
	for _, paragraph := range paragraphs {
		runes := []rune(strings.TrimSpace(paragraph))
		if len(runes) == 0 {
			continue
		}
		if len(runes) > maxRunes {
			flush()
			for start := 0; start < len(runes); start += maxRunes {
				end := start + maxRunes
				if end > len(runes) {
					end = len(runes)
				}
				chunk := strings.TrimSpace(string(runes[start:end]))
				if chunk != "" {
					chunks = append(chunks, chunk)
				}
			}
			continue
		}
		if len(current)+1+len(runes) <= maxRunes {
			if len(current) > 0 {
				current = append(current, '\n')
			}
			current = append(current, runes...)
			continue
		}
		flush()
		current = append(current, runes...)
	}
	flush()
	return chunks
}

func (s *aiService) buildSummarizeSystemPrompt(ctx context.Context, entryID int64, title string) string {
	return s.buildSummarizeSystemPromptForEntry(ctx, s.loadSummaryPromptEntry(ctx, entryID), title)
}

// buildSummarizeSystemPromptForEntry 用已加载的条目拼摘要系统提示词（不重复查库）。
func (s *aiService) buildSummarizeSystemPromptForEntry(ctx context.Context, entry *model.Entry, title string) string {
	return ai.GetSummarizePrompt(title, s.GetSummaryLanguage(ctx), s.getSummaryPromptReminderForEntry(ctx, entry))
}

// loadSummaryPromptEntry 供 buildSummarizeSystemPrompt 单独使用时取条目；
// entryRepo 或 feedRepo 未装配时直接返回 nil（与旧逻辑一致：没有订阅提醒可读）。
func (s *aiService) loadSummaryPromptEntry(ctx context.Context, entryID int64) *model.Entry {
	if s.entryRepo == nil || s.feedRepo == nil {
		return nil
	}
	entry, err := s.entryRepo.GetByID(ctx, entryID)
	if err != nil {
		logger.Warn("ai summarize load entry failed", "module", "service", "action", "fetch", "resource", "ai", "result", "failed", "entry_id", entryID, "error", err)
		return nil
	}
	return &entry
}

// getSummaryPromptReminderForEntry 读条目所属订阅配置的「摘要提示词补充」。
func (s *aiService) getSummaryPromptReminderForEntry(ctx context.Context, entry *model.Entry) string {
	if entry == nil || s.feedRepo == nil {
		return ""
	}

	feed, err := s.feedRepo.GetByID(ctx, entry.FeedID)
	if err != nil {
		logger.Warn("ai summarize load feed failed", "module", "service", "action", "fetch", "resource", "ai", "result", "failed", "entry_id", entry.ID, "feed_id", entry.FeedID, "error", err)
		return ""
	}

	if feed.SummaryPromptReminder == nil {
		return ""
	}

	return strings.TrimSpace(*feed.SummaryPromptReminder)
}

func (s *aiService) SaveSummary(ctx context.Context, entryID int64, isReadability bool, summary string) error {
	language := s.GetSummaryLanguage(ctx)
	if err := s.summaryRepo.Save(ctx, entryID, isReadability, language, summary); err != nil {
		logger.Warn("ai summary save failed", "module", "service", "action", "save", "resource", "ai", "result", "failed", "entry_id", entryID, "error", err)
		return err
	}
	logger.Info("ai summary saved", "module", "service", "action", "save", "resource", "ai", "result", "ok", "entry_id", entryID, "readability", isReadability)
	// 语义检索（issue #23）：摘要落库后通知向量化重算（未装配时零回归）。
	notifyEntryContentChanged(ctx, entryID)
	return nil
}

// FinishSummary 收尾摘要状态（done / failed）。提供商/模型按当前摘要场景配置回写。
func (s *aiService) FinishSummary(ctx context.Context, entryID int64, isReadability bool, errMsg string) error {
	language := s.GetSummaryLanguage(ctx)
	provider, modelName := "", ""
	if s.summarySceneMode(ctx) != "" {
		provider, modelName = LocalSummaryProvider, LocalSummaryModel
	} else if cfg, err := s.getAIConfigForScene(ctx, SceneSummary); err == nil {
		provider, modelName = providerDisplayName(cfg), cfg.Model
	}
	status := "done"
	if errMsg != "" {
		status = "failed"
	}
	return s.summaryRepo.UpsertStatus(ctx, entryID, isReadability, language, status, errMsg, provider, modelName)
}

// GetSummaryStatuses 批量取摘要状态；有缓存摘要但没状态行的，按 done 处理（兼容老数据）。
func (s *aiService) GetSummaryStatuses(ctx context.Context, entryIDs []int64, isReadability bool) (map[int64]model.AISummaryStatus, error) {
	language := s.GetSummaryLanguage(ctx)
	statuses, err := s.summaryRepo.GetStatusBatch(ctx, entryIDs, isReadability, language)
	if err != nil {
		logger.Warn("ai summary status batch lookup failed", "module", "service", "action", "fetch", "resource", "ai", "result", "failed", "error", err)
		return nil, err
	}
	for _, id := range entryIDs {
		if _, ok := statuses[id]; ok {
			continue
		}
		if cached, lookupErr := s.summaryRepo.Get(ctx, id, isReadability, language); lookupErr == nil && cached != nil && cached.Summary != "" {
			statuses[id] = model.AISummaryStatus{Status: "done"}
		}
	}
	return statuses, nil
}

const (
	// entryBriefMaxInputRunes 送进模型的一句话摘要正文上限（社交帖通常全量，长文取开头）。
	entryBriefMaxInputRunes = 1500
	// entryBriefMaxRunesZh 中文一句话的硬上限（目标 ≤40，硬上限 60 字）。
	entryBriefMaxRunesZh = 60
	// entryBriefMaxRunesOther 其它语言按「≤25 词」放宽到 200 字符。
	entryBriefMaxRunesOther = 200
	// entryBriefTimeout 单条一句话摘要的模型调用超时。
	entryBriefTimeout = 90 * time.Second
	// briefTranslationWaitTimeout 一句话摘要等待同条译文的上限：翻译还在跑时先等它，
	// 拿到译文再用译文生成（目标语言直接出）；等不到或翻译失败则回退源内容，不能卡死。
	briefTranslationWaitTimeout  = 45 * time.Second
	briefTranslationPollInterval = 250 * time.Millisecond
)

// isZhBriefLanguage 判断一句话摘要是否按中文长度口径截断。
func isZhBriefLanguage(language string) bool {
	return strings.HasPrefix(strings.ToLower(strings.TrimSpace(language)), "zh")
}

// truncateBriefInput 按 rune 截断输入正文，避免长文把上下文撑爆。
func truncateBriefInput(s string, max int) string {
	if max <= 0 {
		return s
	}
	runes := []rune(s)
	if len(runes) <= max {
		return s
	}
	return string(runes[:max])
}

// cleanEntryBrief 清洗模型输出为一行干净的一句话：
// 去特殊 token / 控制字符、去代码栅栏与引用包裹、去掉「摘要：」等前缀、合并换行、
// 过滤提示词泄漏，并按语言硬上限截断（优先断在句末标点，其次逗号）。
// 返回空串表示这条输出不可用（调用方会重试一次，仍空则记失败）。
func cleanEntryBrief(raw, language string) string {
	s := strings.TrimSpace(ai.SanitizeModelOutput(strings.TrimSpace(raw)))
	if s == "" || ai.IsCorruptTranslationOutput(s) {
		return ""
	}
	// 去掉整段被 ``` 包住的情况
	s = strings.TrimSpace(strings.Trim(s, "`"))
	// 换行 / 连续空白并成单空格
	s = strings.Join(strings.Fields(s), " ")
	// 去掉整句被引号包裹
	s = strings.Trim(s, "\"'“”‘’「」『』")
	// 去掉常见前缀
	for _, prefix := range []string{
		"一句话摘要：", "一句话摘要:", "一句话总结：", "一句话总结:",
		"一句话：", "一句话:", "摘要：", "摘要:", "总结：", "总结:",
		"Summary:", "Brief:", "TL;DR:", "TLDR:",
	} {
		if strings.HasPrefix(strings.ToLower(s), strings.ToLower(prefix)) {
			s = strings.TrimSpace(s[len(prefix):])
			break
		}
	}
	// 明确表示没有可总结内容
	if strings.EqualFold(s, "NONE") || strings.EqualFold(s, "N/A") {
		return ""
	}
	// 再次去掉清理后残留的首尾引号
	s = strings.Trim(s, "\"'“”‘’「」『』 ")
	limit := entryBriefMaxRunesOther
	if isZhBriefLanguage(language) {
		limit = entryBriefMaxRunesZh
	}
	return strings.TrimSpace(truncateBriefOutput(s, limit))
}

// truncateBriefOutput 超过硬上限时按标点断句，避免从句子中间生硬截断。
func truncateBriefOutput(s string, limit int) string {
	runes := []rune(s)
	if len(runes) <= limit {
		return s
	}
	head := runes[:limit]
	// 1) 优先断在句末标点
	for i := len(head) - 1; i >= limit/3; i-- {
		switch head[i] {
		case '。', '！', '？', '.', '!', '?', '；', ';':
			return strings.TrimSpace(string(head[:i+1]))
		}
	}
	// 2) 其次断在逗号 / 顿号
	for i := len(head) - 1; i >= limit/2; i-- {
		switch head[i] {
		case '，', ',', '、':
			return strings.TrimRight(strings.TrimSpace(string(head[:i])), "，,、 ")
		}
	}
	// 3) 兜底硬截断
	return strings.TrimRight(strings.TrimSpace(string(head)), "，,、；;：: ")
}

func (s *aiService) clearEntryBriefInFlight(key string) {
	s.warmMu.Lock()
	delete(s.warmInFlight, key)
	s.warmMu.Unlock()
}

// GetEntryBriefs 批量读条目页「一句话摘要」缓存：只读，绝不触发生成。
func (s *aiService) GetEntryBriefs(ctx context.Context, entryIDs []int64) (map[int64]model.EntryBrief, error) {
	if s.entryBriefRepo == nil {
		return nil, fmt.Errorf("entry brief repository is not configured")
	}
	language := s.GetSummaryLanguage(ctx)
	return s.entryBriefRepo.GetBatch(ctx, entryIDs, language)
}

// WarmEntryBrief 确保某条的一句话摘要就绪；未就绪则起后台任务。
func (s *aiService) WarmEntryBrief(ctx context.Context, entryID int64) (bool, error) {
	if s.entryBriefRepo == nil {
		return false, fmt.Errorf("entry brief repository is not configured")
	}
	language := s.GetSummaryLanguage(ctx)
	if cached, err := s.entryBriefRepo.Get(ctx, entryID, language); err == nil && cached != nil && cached.Status == "ready" && strings.TrimSpace(cached.Brief) != "" {
		return true, nil
	}
	return s.startEntryBrief(ctx, entryID, language)
}

// RegenerateEntryBrief 清掉旧缓存并重新生成（右键「重写一句话摘要」）。
func (s *aiService) RegenerateEntryBrief(ctx context.Context, entryID int64) (bool, error) {
	if s.entryBriefRepo == nil {
		return false, fmt.Errorf("entry brief repository is not configured")
	}
	if err := s.entryBriefRepo.DeleteByEntryID(ctx, entryID); err != nil {
		return false, err
	}
	language := s.GetSummaryLanguage(ctx)
	alreadyReady, err := s.startEntryBrief(ctx, entryID, language)
	return !alreadyReady, err
}

// waitForBriefTranslation 等某条条目当前模式（原文 / 阅读全文）的翻译落库。
//
// 只在「翻译状态为 translating」时轮询等待；没有状态、已失败或已过等待上限都返回空串，
// 由调用方回退源内容。已经是 done 且缓存有内容时立刻返回译文。
func (s *aiService) waitForBriefTranslation(ctx context.Context, entryID int64, isReadability bool, language string) string {
	if s.translationRepo == nil {
		return ""
	}
	waitCtx, cancel := context.WithTimeout(ctx, briefTranslationWaitTimeout)
	defer cancel()
	for {
		if cached, err := s.translationRepo.Get(waitCtx, entryID, isReadability, language); err == nil && cached != nil && strings.TrimSpace(cached.Content) != "" {
			return cached.Content
		}
		statuses, err := s.translationRepo.GetStatusBatch(waitCtx, []int64{entryID}, isReadability, language)
		if err != nil {
			return ""
		}
		status, ok := statuses[entryID]
		// 没有进行中的翻译（未开始 / 已失败 / 状态缺失）就交给回退逻辑，不在这里干等。
		if !ok || status.Status != "translating" {
			return ""
		}
		select {
		case <-waitCtx.Done():
			return ""
		case <-time.After(briefTranslationPollInterval):
		}
	}
}

// resolveEntryBriefSource 按「翻译完成 → 全文 → 源内容」选一句话摘要的输入：
//   - 如果有翻译（优先阅读全文的译文，其次源内容的译文），直接用译文 + 列表译文标题，
//     这样摘要天然是目标语言；
//   - 没译文但有已抓取的阅读全文，用全文（更完整）；
//   - 否则用条目的源标题/源内容。
func (s *aiService) resolveEntryBriefSource(ctx context.Context, entry model.Entry, language string) (title, content string) {
	if entry.Title != nil {
		title = strings.TrimSpace(*entry.Title)
	}
	translatedTitle := ""
	if s.listTranslationRepo != nil {
		if listTr, err := s.listTranslationRepo.Get(ctx, entry.ID, language); err == nil && listTr != nil {
			translatedTitle = strings.TrimSpace(listTr.Title)
		}
	}

	hasReadable := entry.ReadableContent != nil && strings.TrimSpace(*entry.ReadableContent) != ""
	modes := make([]bool, 0, 2)
	if hasReadable {
		modes = append(modes, true)
	}
	modes = append(modes, false)
	for _, isReadability := range modes {
		if translated := strings.TrimSpace(s.waitForBriefTranslation(ctx, entry.ID, isReadability, language)); translated != "" {
			if translatedTitle != "" {
				title = translatedTitle
			}
			return title, translated
		}
	}

	if hasReadable {
		return title, *entry.ReadableContent
	}
	if entry.Content != nil {
		return title, *entry.Content
	}
	return title, ""
}

// startEntryBrief 起一条一句话摘要生成任务（single-flight）。
// 配了模型走模型；没配模型、模型创建失败、调用失败或输出为空时，自动回退本地规则摘要。
func (s *aiService) startEntryBrief(ctx context.Context, entryID int64, language string) (bool, error) {
	if s.entryRepo == nil {
		return false, fmt.Errorf("entry repository is not configured")
	}
	entry, err := s.entryRepo.GetByID(ctx, entryID)
	if err != nil {
		return false, err
	}
	title := ""
	if entry.Title != nil {
		title = strings.TrimSpace(*entry.Title)
	}
	rawContent := ""
	if entry.Content != nil {
		rawContent = *entry.Content
	}
	plain := strings.TrimSpace(ai.HTMLToText(rawContent))
	readablePlain := ""
	if entry.ReadableContent != nil {
		readablePlain = strings.TrimSpace(ai.HTMLToText(*entry.ReadableContent))
	}
	if title == "" && plain == "" && readablePlain == "" {
		// 纯图片 / 无文字条目：不生成也不占位
		return true, nil
	}

	key := fmt.Sprintf("brief|%d|%s", entryID, language)
	s.warmMu.Lock()
	if s.warmInFlight == nil {
		s.warmInFlight = make(map[string]struct{})
	}
	if _, running := s.warmInFlight[key]; running {
		s.warmMu.Unlock()
		return false, nil
	}
	s.warmInFlight[key] = struct{}{}
	s.warmMu.Unlock()

	go func() {
		// 成功落盘时在锁内把 single-flight 标记一并摘掉（见下），避免「刚保存完
		// 立刻点重写」时旧标记还没清、把新任务挡回去。
		cleared := false
		defer func() {
			if !cleared {
				s.clearEntryBriefInFlight(key)
			}
		}()

		bg := context.Background()
		mode := s.summarySceneMode(bg)
		// 先等翻译（如果正在翻）：有译文就用译文生成，摘要直接是目标语言；
		// 没有翻译在跑就立刻按「全文 → 源内容」回退，不拖慢普通条目。
		briefTitle, briefRaw := s.resolveEntryBriefSource(bg, entry, language)
		briefPlain := truncateBriefInput(strings.TrimSpace(ai.HTMLToText(briefRaw)), entryBriefMaxInputRunes)
		if briefTitle == "" && briefPlain == "" {
			if statusErr := s.entryBriefRepo.UpsertStatus(bg, entryID, language, "failed", "empty brief input", LocalSummaryProvider, LocalBriefModel); statusErr != nil {
				logger.Warn("entry brief status write failed", "module", "service", "action", "brief", "resource", "ai", "result", "failed", "entry_id", entryID, "status", "failed", "error", statusErr)
			}
			return
		}

		runCtx, cancel := context.WithTimeout(bg, entryBriefTimeout)
		defer cancel()

		// 本地规则兜底与模型路径使用同一份纯文本输入（已去 HTML、截断到上限），
		// 避免把整篇原始 HTML 交给本地规则导致长文噪声与开销失控。
		briefSource := briefPlain
		// 摘要场景「只用免费」：一句话摘要也先走免费翻译再交给本地规则。
		if mode == "free" {
			newTitle, newPlain, changed := s.translateSummaryFreeFields(runCtx, entryID, entry.FeedID, briefTitle, briefPlain, language)
			briefTitle = newTitle
			if changed {
				briefPlain = truncateBriefInput(newPlain, entryBriefMaxInputRunes)
				briefSource = briefPlain
			}
		}

		providerName, modelName := LocalSummaryProvider, LocalBriefModel
		brief := ""

		if mode != "" {
			// 「只用免费」/「只用本地规则」都不调用 AI 模型，直接走后面的本地规则。
			logger.Info("entry brief scene uses local rules without AI model", "module", "service", "action", "brief", "resource", "ai", "result", "ok", "entry_id", entryID, "mode", mode)
		} else {
			// 先尝试配置好的模型；任何一步失败都留给后面本地规则兜底。
			cfg, cfgErr := s.getAIConfigForScene(runCtx, SceneSummary)
			if cfgErr == nil {
				provider, provErr := s.newAIProviderForFeed(runCtx, entry.FeedID, cfg)
				if provErr != nil {
					logger.Warn("entry brief provider create failed, fallback to local", "module", "service", "action", "brief", "resource", "ai", "result", "degraded", "entry_id", entryID, "error", provErr)
				} else {
					providerName, modelName = providerDisplayName(cfg), cfg.Model
					if statusErr := s.entryBriefRepo.UpsertStatus(runCtx, entryID, language, "translating", "", providerName, modelName); statusErr != nil {
						logger.Warn("entry brief status write failed", "module", "service", "action", "brief", "resource", "ai", "result", "failed", "entry_id", entryID, "status", "translating", "error", statusErr)
					}
					if rateErr := s.rateLimiter.Wait(runCtx); rateErr != nil {
						logger.Warn("entry brief rate limit wait failed, fallback to local", "module", "service", "action", "brief", "resource", "ai", "result", "degraded", "entry_id", entryID, "error", rateErr)
					} else {
						prompt := ai.GetBriefPrompt(briefTitle, language)
						input := ai.WrapInput(briefPlain)
						raw, completeErr := provider.Complete(runCtx, prompt, input)
						if completeErr == nil {
							brief = cleanEntryBrief(raw, language)
						}
						if completeErr == nil && brief == "" {
							// 空 / 提示词泄漏 / 超短：用更严格的提示重试一次
							strictPrompt := prompt + "\n\nIMPORTANT: Your previous output was empty, invalid, or not one sentence. Output ONLY one plain-text sentence within the length limit. No quotes, no prefix, no line breaks."
							retryRaw, retryErr := provider.Complete(runCtx, strictPrompt, input)
							if retryErr != nil {
								completeErr = retryErr
							} else {
								brief = cleanEntryBrief(retryRaw, language)
							}
						}
						if completeErr != nil {
							logger.Warn("entry brief model generation failed, fallback to local", "module", "service", "action", "brief", "resource", "ai", "result", "degraded", "entry_id", entryID, "error", completeErr)
							brief = ""
						}
					}
				}
			} else {
				logger.Info("entry brief model not configured, using local rules", "module", "service", "action", "brief", "resource", "ai", "result", "ok", "entry_id", entryID)
			}
		}

		if brief == "" {
			if local := strings.TrimSpace(localsummary.Brief(briefTitle, briefSource, language)); local != "" {
				brief = local
				providerName, modelName = LocalSummaryProvider, LocalBriefModel
			}
		}
		if brief == "" {
			if statusErr := s.entryBriefRepo.UpsertStatus(bg, entryID, language, "failed", "empty brief", providerName, modelName); statusErr != nil {
				logger.Warn("entry brief status write failed", "module", "service", "action", "brief", "resource", "ai", "result", "failed", "entry_id", entryID, "status", "failed", "error", statusErr)
			}
			return
		}

		s.warmMu.Lock()
		saveErr := s.entryBriefRepo.Save(bg, entryID, language, brief, providerName, modelName)
		delete(s.warmInFlight, key)
		cleared = true
		s.warmMu.Unlock()
		if saveErr != nil {
			logger.Warn("entry brief save failed", "module", "service", "action", "brief", "resource", "ai", "result", "failed", "entry_id", entryID, "error", saveErr)
			return
		}
		logger.Info("entry brief saved", "module", "service", "action", "brief", "resource", "ai", "result", "ok", "entry_id", entryID, "language", language, "provider", providerName, "model", modelName)
	}()

	return false, nil
}

// ClearAllBriefs 清空全部一句话摘要缓存。
func (s *aiService) ClearAllBriefs(ctx context.Context) (int64, error) {
	if s.entryBriefRepo == nil {
		return 0, nil
	}
	n, err := s.entryBriefRepo.DeleteAll(ctx)
	if err != nil {
		return 0, fmt.Errorf("clear entry briefs: %w", err)
	}
	return n, nil
}

// freeTranslateTimeout：免 key 通道单块翻译的超时（这些端点很快，不该像模型那样等很久）
const freeTranslateTimeout = 20 * time.Second

// httpClientForTranslate 翻译用的 HTTP 客户端：优先用带代理的工厂，没有就用默认客户端。
// entryID > 0 时按「这条条目所属订阅」生效的代理（订阅 → 文件夹父级链 → 全局）；
// 拿不到条目信息时退回全局那份，行为与改造前一致。
func (s *aiService) httpClientForTranslate(ctx context.Context, entryID int64) *http.Client {
	// 免费翻译目标主机不固定（多通道），交给 aiHTTPClientFor 在「目标未知」分支用
	// 按域路由的 transport 逐请求解析：域名代理规则始终生效。
	return s.httpClientForTranslateFeed(ctx, s.feedIDForEntry(ctx, entryID))
}

// httpClientForTranslateFeed 同 httpClientForTranslate，但直接用已知 feedID（调用方已回库取过条目时复用）。
func (s *aiService) httpClientForTranslateFeed(ctx context.Context, feedID int64) *http.Client {
	client, _ := s.aiHTTPClientFor(ctx, nil, feedID, freeTranslateTimeout)
	return client
}

// feedIDForEntry 由条目反查订阅 id（免费翻译通道要按来源取代理）；查不到返回 0（= 走全局）。
func (s *aiService) feedIDForEntry(ctx context.Context, entryID int64) int64 {
	if entryID <= 0 || s.entryRepo == nil {
		return 0
	}
	entry, err := s.entryRepo.GetByID(ctx, entryID)
	if err != nil {
		return 0
	}
	return entry.FeedID
}

// aiProxyEnabled 读「AI 调用是否走代理」（含智能代理），默认 false（默认直连）。
func (s *aiService) aiProxyEnabled(ctx context.Context) bool {
	st, err := s.settingsRepo.Get(ctx, "ai.use_proxy")
	if err != nil || st == nil || st.Value == "" {
		return false
	}
	return st.Value == "true"
}

// aiDirectClient 返回「显式直连」客户端：Transport.Proxy=nil，
// 即使用户开了全局代理 / ai.use_proxy，也不覆盖某域「显式直连」的声明。
func aiDirectClient(timeout time.Duration) *http.Client {
	return &http.Client{Transport: &http.Transport{Proxy: nil}, Timeout: timeout}
}

// aiDefinitelyDirect 报告目标域是否被域名规则「显式声明为直连」。
// 只有拿到 routeResolver、解析成功且 URL 为空才算直连；解析不到规则一律 false。
func (s *aiService) aiDefinitelyDirect(ctx context.Context, target *url.URL) bool {
	if s.routeResolver == nil || target == nil || target.Hostname() == "" {
		return false
	}
	proxyURL, ok := s.routeResolver.ProxyURLForHost(ctx, target.Hostname(), 0)
	return ok && proxyURL == ""
}

// aiHTTPClient 按域名规则为 AI 出网选客户端（feedID=0，AI 调用无订阅上下文）。
func (s *aiService) aiHTTPClient(ctx context.Context, target *url.URL, timeout time.Duration) *http.Client {
	client, _ := s.aiHTTPClientFor(ctx, target, 0, timeout)
	return client
}

// aiHTTPClientFor 是核心选路逻辑，同时返回「本次代理说明」用于错误提示
// （"direct" 或代理 host:port）。优先级：
//  1. 域名规则命中代理 → 用工厂客户端（内部按域解析，含 smart）；
//  2. 域名规则显式直连 → 显式直连（压过全局 / ai.use_proxy）；
//  3. 目标域未知（免费翻译多主机、provider 默认基址）→ 用工厂的按域路由 transport 逐请求解析；
//  4. 其余（无规则 / 未配 routeResolver）→ 旧逻辑：ai.use_proxy 开且工厂在则走工厂，否则默认直连。
//
// EmbeddingHTTPClient 语义检索（issue #23）调 /embeddings 时复用 AI 出网策略
// （ai.use_proxy / 直连路由判定 / SmartTransport），与聊天补全走同一套代理口径。
func (s *aiService) EmbeddingHTTPClient(ctx context.Context, baseURL string) *http.Client {
	var target *url.URL
	if parsed, err := url.Parse(strings.TrimSpace(baseURL)); err == nil {
		target = parsed
	}
	client, _ := s.aiHTTPClientFor(ctx, target, 0, 0)
	return client
}

func (s *aiService) aiHTTPClientFor(ctx context.Context, target *url.URL, feedID int64, timeout time.Duration) (*http.Client, string) {
	host := ""
	if target != nil {
		host = target.Hostname()
	}
	if s.routeResolver != nil && s.clientFactory != nil {
		if host == "" {
			return s.clientFactory.NewHTTPClientForFeed(ctx, feedID, timeout), "route"
		}
		if s.aiDefinitelyDirect(ctx, target) {
			return aiDirectClient(timeout), "direct"
		}
		if proxyURL, ok := s.routeResolver.ProxyURLForHost(ctx, host, feedID); ok && proxyURL != "" {
			return s.clientFactory.NewHTTPClientForFeed(ctx, feedID, timeout), proxyDisplay(proxyURL)
		}
	}
	if s.aiProxyEnabled(ctx) && s.clientFactory != nil {
		return s.clientFactory.NewHTTPClientForFeed(ctx, feedID, timeout), "proxy"
	}
	return &http.Client{Timeout: timeout}, "direct"
}

// aiProxyLabel 返回本次出网走「直连」还是代理 host:port，用于 TypeSafe 错误提示。
func (s *aiService) aiProxyLabel(ctx context.Context, target *url.URL, feedID int64) string {
	host := ""
	if target != nil {
		host = target.Hostname()
	}
	if s.routeResolver != nil && host != "" {
		if s.aiDefinitelyDirect(ctx, target) {
			return "direct"
		}
		if proxyURL, ok := s.routeResolver.ProxyURLForHost(ctx, host, feedID); ok && proxyURL != "" {
			return proxyDisplay(proxyURL)
		}
	}
	if s.aiProxyEnabled(ctx) && s.clientFactory != nil {
		return "proxy"
	}
	return "direct"
}

// proxyDisplay 把代理 URL（可能带 smart: 前缀）压成错误提示用的 host:port。
func proxyDisplay(raw string) string {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return "direct"
	}
	raw = strings.TrimPrefix(raw, "smart:")
	if u, err := url.Parse(raw); err == nil && u.Host != "" {
		return u.Host
	}
	return raw
}

// aiTargetURL 取 provider 配置的 baseURL（TypeSafe 为空则回退默认基址）用于按域选代理。
// 其余 provider 基址为空时返回 nil，让「目标未知」分支用按域路由 transport 逐请求解析。
func aiTargetURL(cfg ai.Config) *url.URL {
	base := strings.TrimSpace(cfg.BaseURL)
	if base == "" && cfg.Provider == ai.ProviderTypeSafe {
		base = ai.DefaultTypeSafeBaseURL
	}
	if base == "" {
		return nil
	}
	u, err := url.Parse(base)
	if err != nil {
		return nil
	}
	return u
}

// newAIProvider 构造模型提供商：按目标域选 HTTP 客户端（域名规则始终生效；
// timeout=0 不设客户端超时，靠 ctx 控制；含 smart: 智能代理）。
func (s *aiService) newAIProvider(ctx context.Context, entryID int64, cfg ai.Config) (ai.Provider, error) {
	return s.newAIProviderForFeed(ctx, s.feedIDForEntry(ctx, entryID), cfg)
}

// newAIProviderForFeed 同 newAIProvider，但直接用已知 feedID（调用方已回库取过条目时复用，避免重复 GetByID）。
func (s *aiService) newAIProviderForFeed(ctx context.Context, feedID int64, cfg ai.Config) (ai.Provider, error) {
	client, _ := s.aiHTTPClientFor(ctx, aiTargetURL(cfg), feedID, 0)
	cfg.HTTPClient = client
	return ai.NewProvider(cfg)
}

// isModelFallbackEnabled 读「免费通道失败时是否自动切回模型」（默认开）。
func (s *aiService) isModelFallbackEnabled(ctx context.Context) bool {
	setting, err := s.settingsRepo.Get(ctx, "ai.fallback_to_model")
	if err != nil || setting == nil || setting.Value == "" {
		return true
	}
	return setting.Value != "false"
}

// getFreeTranslateChannels 读「翻译通道」设置，返回按顺序轮询的插件翻译通道列表：
// 优先读 ai.translate_channels（JSON 数组，尊重用户勾选与顺序）；若它没有有效值则用旧
// 单值 ai.translate_channel（只保留该单值，不再自动补充其它通道）。
// 配置里的通道再按当前目录（已启用 + 已授权 translate.text + 已声明 translate kind）过滤；
// 仅当两个键都从未保存过（全新安装）才默认勾选目录里全部可用通道。
// 目录未装配（测试 / 极简部署）时不做可用性过滤，全新安装也不给默认通道。
// 返回空表示不走插件通道，翻译直接用配置的模型。
func (s *aiService) getFreeTranslateChannels(ctx context.Context) []string {
	var configured []string
	hasChannelsKey := false
	if setting, err := s.settingsRepo.Get(ctx, "ai.translate_channels"); err == nil && setting != nil {
		hasChannelsKey = true
		if strings.TrimSpace(setting.Value) != "" {
			if err := json.Unmarshal([]byte(setting.Value), &configured); err != nil {
				logger.Warn("ai translate channels parse failed", "module", "service", "action", "fetch", "resource", "ai", "result", "failed", "error", err)
				configured = nil
			}
		}
	}
	legacy := ""
	hasLegacyKey := false
	if setting, err := s.settingsRepo.Get(ctx, "ai.translate_channel"); err == nil && setting != nil {
		hasLegacyKey = true
		legacy = setting.Value
	}
	channels := ai.EffectiveTranslateChannels(configured, legacy)
	catalog := pluginTranslateProviders(ctx)
	if len(catalog) == 0 {
		return channels
	}
	available := make(map[string]bool, len(catalog))
	for _, p := range catalog {
		available[p.Channel] = true
	}
	if len(channels) == 0 {
		if !hasChannelsKey && !hasLegacyKey {
			// 全新安装：从未保存过通道设置 → 默认勾选全部当前可用插件翻译通道
			out := make([]string, 0, len(catalog))
			for _, p := range catalog {
				out = append(out, p.Channel)
			}
			return out
		}
		return nil
	}
	filtered := make([]string, 0, len(channels))
	for _, c := range channels {
		if available[c] {
			filtered = append(filtered, c)
		}
	}
	return filtered
}

func (s *aiService) GetSummaryLanguage(ctx context.Context) string {
	setting, err := s.settingsRepo.Get(ctx, "ai.summary_language")
	if err != nil || setting == nil || setting.Value == "" {
		return "zh-CN" // default
	}
	return setting.Value
}

// AIScene AI 的使用场景（50 批 1.2 分场景模型）：各场景可单独指定用哪份提供商配置。
type AIScene string

const (
	// SceneDefault 跟随「当前使用」的那份提供商（= 旧行为，也是所有场景键未配置时的兜底）。
	SceneDefault AIScene = ""
	// SceneTranslate 翻译（块翻译 / 列表翻译 / 预载）。
	SceneTranslate AIScene = "translate"
	// SceneSummary 摘要。
	SceneSummary AIScene = "summary"
	// SceneAutomation 自动化：AI 条件判定 + 用文字创建规则（后端同一个 Complete()）。
	SceneAutomation AIScene = "automation"
	// SceneQuality 文章质量打分（issue #12）：只能选普通模型提供商或 TypeSafe（typesafe）。
	SceneQuality AIScene = "quality"
	// SceneRecommendProfile 推荐 · 画像生成：从阅读记录归纳画像，只走聊天补全（禁 typesafe）。
	SceneRecommendProfile AIScene = "recommend_profile"
	// SceneRecommendJudge 推荐 · 阅读判定：按画像给条目判 want/skip，只接受 TypeSafe（jev）。
	// 与「质量打分」彻底解耦，空 = 不判定（不跟随当前使用）。
	SceneRecommendJudge AIScene = "recommend_judge"
	// SceneEmbedding 语义检索 · 向量化（issue #23）：只接受 openai / compatible 提供商，
	// 空 = 不启用语义检索（不跟随当前使用，避免把聊天模型发去 /embeddings）。
	SceneEmbedding AIScene = "embedding"
)

// sceneSettingKey 场景 → settings KV 键。
func sceneSettingKey(scene AIScene) string {
	switch scene {
	case SceneTranslate:
		return "ai.scene_translate"
	case SceneSummary:
		return "ai.scene_summary"
	case SceneAutomation:
		return "ai.scene_automation"
	case SceneQuality:
		return "ai.scene_quality"
	case SceneRecommendProfile:
		return "ai.scene_recommend_profile"
	case SceneRecommendJudge:
		return "ai.scene_recommend_judge"
	case SceneEmbedding:
		return "ai.scene_embedding"
	default:
		return ""
	}
}

// getAIConfigForScene 按场景取 AI 配置：
//   - 场景键为空（或解析不出）→ 平铺字段（当前使用的那份），与旧行为一致；
//   - "free" → 只用免费翻译通道（翻译场景）：返回空 Config，调用方按「免费通道可用」处理
//     （实际走不走免费通道仍由 getFreeTranslateChannels 决定，这里只是不再要求配模型）；
//     摘要场景的 free（免费翻译 + 本地规则）由摘要入口自行处理，不在这里出模型配置；
//   - "local" → 摘要场景的只用本地规则，同样由摘要入口处理，这里返回错误避免被当成模型调用；
//   - "provider:<id>" → 用已保存清单里那一份的 provider/base_url/model/api_key/request_options。
//
// 实现上只是把平铺字段换掉，`ai.request_options` 等读取逻辑保持一份。
func (s *aiService) getAIConfigForScene(ctx context.Context, scene AIScene) (ai.Config, error) {
	settings, err := s.settingsRepo.GetByPrefix(ctx, "ai.")
	if err != nil {
		return ai.Config{}, fmt.Errorf("get AI settings: %w", err)
	}
	settingsMap := make(map[string]string, len(settings))
	for _, item := range settings {
		settingsMap[item.Key] = item.Value
	}
	return getAIConfigForSceneFromMap(settingsMap, scene)
}

// getAIConfigForSceneFromMap 是 getAIConfigForScene 的纯解析部分：同一份 ai.* 设置映射可复用
// （阅读判定一次读取后直接解析，避免重复查库）。
func getAIConfigForSceneFromMap(settingsMap map[string]string, scene AIScene) (ai.Config, error) {
	var cfg ai.Config

	// P2-A：场景 provider:<id> 覆盖优先于扁平配置。指定了已保存的提供商时以它为准，
	// 不再要求扁平 ai.api_key / ai.model 非空——质量打分常只配一张 typesafe 场景卡，
	// 扁平（当前使用）那份可能是空的。清单里的密钥是原始值，可直接用于探测/调用。
	if key := sceneSettingKey(scene); key != "" {
		if after, ok := strings.CutPrefix(strings.TrimSpace(settingsMap[key]), "provider:"); ok {
			id, modelOverride := splitSceneProvider(after)
			if id != "" {
				var saved []AIProviderConfig
				if raw := settingsMap["ai.providers"]; raw != "" {
					_ = json.Unmarshal([]byte(raw), &saved)
				}
				for _, item := range saved {
					if item.ID != id || item.Provider == "" {
						continue
					}
					cfg.Provider = item.Provider
					cfg.ProviderName = item.Name
					cfg.APIKey = item.APIKey
					cfg.BaseURL = item.BaseURL
					cfg.Model = item.Model
					if modelOverride != "" {
						cfg.Model = modelOverride
					}
					if item.RequestOptions != nil {
						cfg.RequestOptions = item.RequestOptions
					} else if val := settingsMap["ai.request_options"]; val != "" {
						var ro map[string]any
						if err := json.Unmarshal([]byte(val), &ro); err == nil {
							cfg.RequestOptions = ro
						}
					}
					if cfg.Model == "" {
						return cfg, fmt.Errorf("AI model is not configured for provider %q", item.Name)
					}
					return cfg, nil
				}
				// 清单里没有这个 id（提供商被删）：按「跟随当前使用」处理，落到下方扁平逻辑
			}
		}
	}

	// 特殊模式必须在解析平铺字段之前拦截：free/local 不需要 API key / model，
	// 如果先走平铺解析，没配模型时会被误报成「AI API key is not configured」。
	if key := sceneSettingKey(scene); key != "" {
		switch strings.TrimSpace(settingsMap[key]) {
		case "free":
			if scene == SceneTranslate {
				return ai.Config{}, nil
			}
			if scene == SceneSummary {
				return ai.Config{}, fmt.Errorf("summary scene is set to free translation + local rules")
			}
			return ai.Config{}, fmt.Errorf("free mode is not supported for scene %q", scene)
		case "local":
			if scene == SceneSummary {
				return ai.Config{}, fmt.Errorf("summary scene is set to local rules only")
			}
			return ai.Config{}, fmt.Errorf("local rules mode is not supported for scene %q", scene)
		}
	}

	// Get provider
	cfg.Provider = settingsMap["ai.provider"]
	if cfg.Provider == "" {
		cfg.Provider = ai.ProviderOpenAI
	}

	// Get API key
	cfg.APIKey = settingsMap["ai.api_key"]
	if cfg.APIKey == "" {
		return cfg, fmt.Errorf("AI API key is not configured")
	}

	// Get base URL
	cfg.BaseURL = settingsMap["ai.base_url"]

	// Get model
	cfg.Model = settingsMap["ai.model"]
	if cfg.Model == "" {
		return cfg, fmt.Errorf("AI model is not configured")
	}

	// 51 批 A5：平铺字段是「当前使用」那份的镜像；当前使用不可用时平铺 model 为空，
	// 上面已经报「未配置」—— 但 activeProviderId 指向了不可用卡而平铺还留着旧值时，
	// 用场景覆盖外的路径也要兜住：activeId 在列表里但没配模型 = 未配置。
	if activeID := settingsMap["ai.active_provider_id"]; activeID != "" {
		var saved []AIProviderConfig
		if raw := settingsMap["ai.providers"]; raw != "" {
			if err := json.Unmarshal([]byte(raw), &saved); err == nil {
				for _, item := range saved {
					if item.ID == activeID {
						cfg.ProviderName = item.Name
						if item.Model == "" {
							return cfg, fmt.Errorf("AI model is not configured")
						}
					}
				}
			}
		}
	}

	if val := settingsMap["ai.request_options"]; val != "" {
		var requestOptions map[string]any
		if err := json.Unmarshal([]byte(val), &requestOptions); err != nil {
			return cfg, fmt.Errorf("parse request options: %w", err)
		}
		cfg.RequestOptions = requestOptions
	}

	// 场景覆盖（50 批 1.2）：在平铺配置解析完之后换掉指定字段。
	// 键缺失/为空/解析不出都按「跟随当前使用」处理 —— 老库零变化。
	key := sceneSettingKey(scene)
	if key == "" {
		return cfg, nil
	}
	override := settingsMap[key]
	if override == "" {
		return cfg, nil
	}
	if after, ok := strings.CutPrefix(override, "provider:"); ok {
		// provider:<id> 用默认模型；provider:<id>#<model> 在同一个提供商下挑指定模型。
		id, modelOverride := splitSceneProvider(after)
		if id == "" {
			return cfg, nil
		}
		raw := settingsMap["ai.providers"]
		if raw == "" {
			return cfg, nil
		}
		var saved []AIProviderConfig
		if err := json.Unmarshal([]byte(raw), &saved); err != nil {
			// 坏 JSON 当「没配」：退回跟随，别让整条翻译/摘要挂掉
			return cfg, nil
		}
		for _, item := range saved {
			if item.ID != id || item.Provider == "" {
				continue
			}
			cfg.Provider = item.Provider
			cfg.ProviderName = item.Name
			cfg.APIKey = item.APIKey
			cfg.BaseURL = item.BaseURL
			cfg.Model = item.Model
			if modelOverride != "" {
				cfg.Model = modelOverride
			}
			if item.RequestOptions != nil {
				cfg.RequestOptions = item.RequestOptions
			}
			if cfg.Model == "" {
				return cfg, fmt.Errorf("AI model is not configured for provider %q", item.Name)
			}
			return cfg, nil
		}
		// 清单里没有这个 id（提供商被删了）：按跟随处理，宁可用主模型也别直接失败
		return cfg, nil
	}
	return cfg, nil
}

// QualityScore 一篇文章的质量打分结果（issue #12）。
type QualityScore struct {
	Quality       int            `json:"quality"`
	Category      string         `json:"category"`
	IsAd          bool           `json:"isAd"`
	AdProb        float64        `json:"adProb"`
	IsClickbait   bool           `json:"isClickbait"`
	ClickbaitProb float64        `json:"clickbaitProb"`
	Confidence    float64        `json:"confidence"`
	Model         string         `json:"model"`
	ProviderName  string         `json:"providerName"`
	Details       map[string]any `json:"details,omitempty"`
}

const (
	qualityTruncateRunes = 6000
	qualityCallTimeout   = 30 * time.Second
	// qualityCategoryUnknown 分类为空时兜底显示。
	qualityCategoryUnknown = "未分类"
)

// qualityCategoryOptions 质量打分的固定分类选项（choice 类型 criteria：值→说明）。
var qualityCategoryOptions = map[string]string{
	"货真价实的干货": "实打实的内容，有信息量",
	"新闻资讯":    "报道发生了什么",
	"教程":      "手把手教怎么做",
	"评测":      "产品/工具的体验与对比",
	"观点评论":    "作者的主观看法",
	"推广软文":    "带营销目的软文",
}

// JudgeQuality 对一篇文章做质量打分/分类（issue #12）。只计算、不落库。
// 场景配置指向 TypeSafe 时走 Jev System One 的四个类型化问题；否则用普通提供商的 Complete()
// 发 JSON 提示词并解析兜底。正文截断约 6000 rune，单次调用 30s 超时。
// judgeQualityViaProvider 走选中的 quality Provider 打分；未选中或插件失败返回 ok=false。
// 插件返回的 Score 口径兼容 0–1 与 0–100：≤1 时线性放大到 0–100。
func (s *aiService) judgeQualityViaProvider(ctx context.Context, title, content string) (*QualityScore, bool) {
	inv := ProviderInvokerFn()
	if !inv.HasSelected(ctx, plugin.ProviderKindQuality) {
		return nil, false
	}
	res, err := inv.Invoke(ctx, plugin.ProviderKindQuality, plugin.QualityRequest{Title: title, Content: content})
	if err != nil {
		logger.Warn("quality provider failed, fallback builtin", "module", "service", "action", "quality", "error", err)
		return nil, false
	}
	resp := plugin.QualityResponse{}
	if len(res.Payload) > 0 {
		if jerr := json.Unmarshal(res.Payload, &resp); jerr != nil {
			logger.Warn("quality provider payload decode failed", "module", "service", "action", "quality", "error", jerr)
			return nil, false
		}
	}
	if strings.TrimSpace(resp.Error) != "" {
		return nil, false
	}
	score := resp.Score
	if score <= 1 {
		score = score * 100
	}
	category := strings.TrimSpace(resp.Label)
	if category == "" {
		category = qualityCategoryUnknown
	}
	return &QualityScore{
		Quality:      int(math.Round(score)),
		Category:     category,
		Confidence:   1,
		ProviderName: "plugin",
		Details:      map[string]any{"provider": "plugin", "reason": resp.Reason},
	}, true
}

func (s *aiService) JudgeQuality(ctx context.Context, title, content string) (*QualityScore, error) {
	// 选中 quality Provider 时先走插件；未选中 / 失败 / 超时回落内置模型路径（零回归）。
	if score, ok := s.judgeQualityViaProvider(ctx, title, content); ok {
		return score, nil
	}
	cfg, err := s.getAIConfigForScene(ctx, SceneQuality)
	if err != nil {
		return nil, err
	}
	trimmed := truncateRunes(strings.TrimSpace(content), qualityTruncateRunes)
	reqCtx, cancel := context.WithTimeout(ctx, qualityCallTimeout)
	defer cancel()

	if cfg.Provider == ai.ProviderTypeSafe {
		return s.judgeQualityTypeSafe(reqCtx, cfg, title, trimmed)
	}
	return s.judgeQualityModel(reqCtx, cfg, title, trimmed)
}

// judgeQualityTypeSafe 用 TypeSafe（Jev / System One）打分：一次 Ask 带一组问题。
//
// 问题按 qualityRubricDimensions 自动生成（与普通模型路径同一份 rubric）：
//   - 每个维度一个 score 问题，criteria 是该维度有序行为锚点数组（下标即 0..len-1）；
//   - quality 是整体 score 问题，criteria 是 qualityRubricOverallLevels（6 档，换算 score/5*100）；
//   - category（choice）、is_ad / is_clickbait（noul）保持原样。
//
// 最终 quality = round((加权分 + 整体分) / 2)，加权规则见 weightQualityScore；缺某维时按剩余维度归一权重；
// 若模型一个维度分都没给、只给了整体分 quality，则直接取整体分（不再与缺省的加权 0 平均）。
// 分项全部写进 Details（dimensions / weights / overall / overall_raw / legend / weighted / final）。
func (s *aiService) judgeQualityTypeSafe(ctx context.Context, cfg ai.Config, title, content string) (*QualityScore, error) {
	target := aiTargetURL(cfg)
	httpClient := s.aiHTTPClient(ctx, target, 0)
	provider, err := ai.NewTypeSafeProvider(cfg.APIKey, cfg.BaseURL, cfg.Model, httpClient)
	if err != nil {
		return nil, err
	}
	provider.SetProxyLabel(s.aiProxyLabel(ctx, target, 0))
	state := map[string]any{"title": title, "content": content}
	questions := buildQualityTypeSafeQuestions()
	resp, err := provider.Ask(ctx, state, questions)
	if err != nil {
		return nil, err
	}
	if resp == nil {
		return nil, fmt.Errorf("TypeSafe 返回空响应")
	}
	quality, confidence, details := composeQualityScore(resp.Answers)

	category := strings.TrimSpace(resp.Answers["category"].Choice)
	if category == "" {
		category = qualityCategoryUnknown
	}
	adProb := noulOf(resp.Answers["is_ad"])
	clickbaitProb := noulOf(resp.Answers["is_clickbait"])
	details["provider"] = "typesafe"
	details["answers"] = resp.Answers
	return &QualityScore{
		Quality:       quality,
		Category:      category,
		IsAd:          adProb >= 0.5,
		AdProb:        adProb,
		IsClickbait:   clickbaitProb >= 0.5,
		ClickbaitProb: clickbaitProb,
		Confidence:    confidence,
		Model:         cfg.Model,
		ProviderName:  cfg.ProviderName,
		Details:       details,
	}, nil
}

// buildQualityTypeSafeQuestions 按 rubric 生成 System One 问题集合（维度问题名 = 维度 key）。
func buildQualityTypeSafeQuestions() map[string]ai.SystemOneQuestion {
	questions := make(map[string]ai.SystemOneQuestion, len(qualityRubricDimensions)+4)
	for _, d := range qualityRubricDimensions {
		instructions := "按 rubric 给这篇文章的「" + d.Label + "」打分（0-" +
			strconv.Itoa(d.MaxScore()) + "，criteria 从低到高）"
		if d.Reverse {
			instructions += "；注意：分越高代表越差"
		}
		if d.Key == qualityDimPromotion {
			// 明确与本组另一个问题 is_ad 的分工，避免两者互相打架：
			// promotion 分越高=越不像推广，is_ad 电平越高=越像广告，是否广告以 is_ad 为准。
			instructions += "；本维度只衡量「推广程度」的轻重（分越高=越不像推广），" +
				"若需判定是不是广告/软文，以 is_ad 问题为准"
		}
		questions[d.Key] = ai.SystemOneQuestion{
			Type:         "score",
			Instructions: instructions,
			// score 的 criteria 必须是有序等级数组，数组下标即分数 0..len-1。
			Criteria: append([]string(nil), d.Anchors...),
		}
	}
	questions["quality"] = ai.SystemOneQuestion{
		Type:         "score",
		Instructions: "综合各维度，给这篇文章的整体质量打分（criteria 从低到高，0-" + strconv.Itoa(len(qualityRubricOverallLevels)-1) + "）",
		Criteria:     append([]string(nil), qualityRubricOverallLevels...),
	}
	questions["category"] = ai.SystemOneQuestion{
		Type:         "choice",
		Instructions: "这篇文章属于哪种类型",
		Criteria:     qualityCategoryOptions,
	}
	questions["is_ad"] = ai.SystemOneQuestion{
		Type: "noul",
		// noul 电平越高=越可能为真（阈值判定见 composeQualityScore：adProb>=0.5 判为广告）。
		// 用明确判定锚点 + 正例，避免模型对「推广味很重」的条目只给 0.05~0.08 的极低电平。
		Instructions: "这篇文章的「主要目的」是否是推销商品/服务/课程/优惠（含软广、带货、返利链接、优惠码）。" +
			"判高的正例：①全文围绕某产品/课程/店铺的卖点展开，并带优惠码、返利链接或下单引导；" +
			"②以测评、经验分享、干货为壳，实际目的是导购引流或加微信/私信成交；" +
			"③标题正文反复强调折扣、限时、闭眼入等促销话术。判低：纯资讯，或评测中虽附带购买链接但主体仍是信息、结论中立。" +
			"电平越高=越可能是广告；是否推广以本问题 is_ad 为准（promotion 维度只衡量推广程度，不替代本判定）。",
	}
	questions["is_clickbait"] = ai.SystemOneQuestion{
		Type: "noul",
		// noul 电平越高=越可能为真；标题党=标题用夸张/悬念/情绪化措辞诱导点击，且正文无法兑现标题承诺。
		Instructions: "这篇文章是否是标题党：标题用夸张、悬念或情绪化措辞诱导点击，且正文无法兑现标题的承诺。" +
			"判高的正例：①标题写「限时5折/闭眼入/最后一波」等夸张促销话术，正文只有空洞推销；" +
			"②标题制造悬念（如「没想到…」「看完我沉默了」）正文却不给答案；" +
			"③标题与正文主题明显不符、名不副实。判低：标题与正文一致，即使措辞生动也不算标题党。" +
			"电平越高=越像标题党；是否标题党以本问题 is_clickbait 为准。",
	}
	return questions
}

// composeQualityScore 从 System One 答案里取各维分 + 整体分，算最终质量分与 Details。
// 整体分（quality）缺失时只按加权分；各维全缺时 weighted=0、final=0。
func composeQualityScore(answers map[string]ai.SystemOneAnswer) (int, float64, map[string]any) {
	dims := qualityRubricDimensions
	raw := make(map[string]float64, len(dims))
	for _, d := range dims {
		if ans, ok := answers[d.Key]; ok && ans.Score != nil {
			raw[d.Key] = *ans.Score
		}
	}
	scores := sanitizeQualityDimensionScores(dims, raw)

	confidence := 0.0
	var overall *int
	var overallRaw *float64
	var legend map[string]any
	if ans, ok := answers["quality"]; ok {
		if ans.Confidence != nil {
			confidence = *ans.Confidence
		}
		if ans.Score != nil {
			maxScore := len(qualityRubricOverallLevels) - 1
			v := clampQuality(int(math.Round(*ans.Score / float64(maxScore) * 100)))
			overall = &v
			overallRaw = ans.Score
		}
		if len(ans.Legend) > 0 {
			legend = ans.Legend
		}
	}
	weighted, final := weightQualityScore(dims, scores, overall)
	weights, _ := rescaleQualityWeights(dims, scores)
	details := map[string]any{
		"rubric":        qualityRubricVersion,
		"dimensions":    dimensionDetailMap(scores),
		"weights":       weights,
		"dimensionsMax": 4,
		"weighted":      weighted,
		"final":         final,
	}
	if overall != nil {
		details["overall"] = *overall
		// overall_raw 保留 0..max 的原始浮点（如 3.4），legend 保留「分数→档位文案」映射，
		// 便于排查「round(score/(len-1)*100) 后的档位与 rubric 档位文案对不上」的情况。
		details["overall_raw"] = *overallRaw
	}
	if legend != nil {
		details["legend"] = legend
	}
	if len(scores) == 0 && overall != nil {
		// 一个维度分都没有、直接采用整体分的情形，标明 weighted 的来源。
		details["source"] = "overall-only"
	}
	if confidence > 0 {
		details["confidence"] = confidence
	}
	return final, confidence, details
}

// judgeQualityModel 用普通模型提供商（openai / anthropic / compatible）的 Complete() 打分。
// 提示词直接由 qualityRubric 生成（多维打分 + 理由 + 证据引文），只要求输出一个 JSON；
// 解析容错：缺维度按剩余维度归一权重、越界分数裁剪、probs 越界裁剪；
// 若模型完全不按 rubric 返回（解析失败/无任何维度分），回退旧的最小 JSON（quality 0-4 + category ...）。
func (s *aiService) judgeQualityModel(ctx context.Context, cfg ai.Config, title, content string) (*QualityScore, error) {
	provider, err := s.newAIProvider(ctx, 0, cfg)
	if err != nil {
		return nil, err
	}
	systemPrompt := qualityModelSystemPrompt()
	input := "标题：" + title + "\n正文：\n" + content
	raw, err := provider.Complete(ctx, systemPrompt, input)
	if err != nil {
		return nil, err
	}
	jsonText := extractJSONObject(raw)
	if jsonText == "" {
		return nil, fmt.Errorf("模型未返回可解析的 JSON")
	}
	var payload qualityModelPayload
	if err := json.Unmarshal([]byte(jsonText), &payload); err != nil {
		return nil, fmt.Errorf("解析质量打分 JSON 失败: %w", err)
	}

	category := strings.TrimSpace(payload.Category)
	if category == "" {
		category = qualityCategoryUnknown
	}
	adProb := payload.probOf("is_ad", payload.IsAd)
	clickbaitProb := payload.probOf("is_clickbait", payload.IsClickbait)
	details := map[string]any{
		"provider": cfg.Provider,
		"rubric":   qualityRubricVersion,
		"reason":   strings.TrimSpace(payload.Reason),
	}
	quality := 0

	scores := sanitizeQualityDimensionScores(qualityRubricDimensions, payload.dimensionScores())
	if len(scores) > 0 || payload.isRubricShaped() {
		var overall *int
		if payload.Weighted != nil {
			v := clampQuality(int(math.Round(*payload.Weighted)))
			overall = &v
			details["modelWeighted"] = v
		}
		weighted, final := weightQualityScore(qualityRubricDimensions, scores, overall)
		weights, _ := rescaleQualityWeights(qualityRubricDimensions, scores)
		details["dimensions"] = payload.dimensionDetails(scores)
		details["weights"] = weights
		details["dimensionsMax"] = 4
		details["weighted"] = weighted
		details["final"] = final
		if overall != nil {
			details["overall"] = *overall
		}
		if evidence := normalizeQualityEvidence(payload.Evidence); len(evidence) > 0 {
			details["evidence"] = evidence
		}
		quality = final
	} else {
		// 回退：旧的最小 JSON（quality 0-4）。
		quality = clampQuality(payload.Quality * 25)
		details["fallback"] = "legacy-minimal-json"
	}
	return &QualityScore{
		Quality:       quality,
		Category:      category,
		IsAd:          adProb >= 0.5,
		AdProb:        adProb,
		IsClickbait:   clickbaitProb >= 0.5,
		ClickbaitProb: clickbaitProb,
		Confidence:    0,
		Model:         cfg.Model,
		ProviderName:  cfg.ProviderName,
		Details:       details,
	}, nil
}

// qualityModelDimension 普通模型路径的单个维度输出：score + 理由。
type qualityModelDimension struct {
	Score float64 `json:"score"`
	Why   string  `json:"why"`
}

// qualityModelPayload 普通模型路径期望的 JSON（全部字段尽量容错，缺了就缺了）。
type qualityModelPayload struct {
	Dimensions  map[string]json.RawMessage `json:"dimensions"`
	Weighted    *float64                   `json:"weighted"`
	Quality     int                        `json:"quality"`
	Category    string                     `json:"category"`
	IsAd        bool                       `json:"is_ad"`
	IsClickbait bool                       `json:"is_clickbait"`
	AdProb      *float64                   `json:"ad_prob"`
	ClickbaitPr *float64                   `json:"clickbait_prob"`
	Evidence    []string                   `json:"evidence"`
	Reason      string                     `json:"reason"`
}

// dimensionScores 取各维度的数值分（接受 {"score":3}、裸数字 3、"3"，其余忽略）。
func (p qualityModelPayload) dimensionScores() map[string]float64 {
	out := make(map[string]float64, len(p.Dimensions))
	for key, rawMsg := range p.Dimensions {
		var dim qualityModelDimension
		if err := json.Unmarshal(rawMsg, &dim); err == nil {
			out[key] = dim.Score
			continue
		}
		var num float64
		if err := json.Unmarshal(rawMsg, &num); err == nil {
			out[key] = num
			continue
		}
		var str string
		if err := json.Unmarshal(rawMsg, &str); err == nil {
			if v, convErr := strconv.ParseFloat(strings.TrimSpace(str), 64); convErr == nil {
				out[key] = v
			}
		}
	}
	return out
}

// dimensionDetails 输出维度明细：数值分（已裁剪）+ 模型给的理由。
func (p qualityModelPayload) dimensionDetails(scores map[string]float64) map[string]any {
	out := make(map[string]any, len(scores))
	for key, v := range scores {
		item := map[string]any{"score": v}
		var dim qualityModelDimension
		if rawMsg, ok := p.Dimensions[key]; ok && json.Unmarshal(rawMsg, &dim) == nil {
			if why := strings.TrimSpace(dim.Why); why != "" {
				item["why"] = truncateRunes(why, qualityEvidenceRuneLimit)
			}
		}
		out[key] = item
	}
	return out
}

// isRubricShaped 模型是否按 rubric 返回（有 dimensions 字段 / weighted / evidence 之一）。
func (p qualityModelPayload) isRubricShaped() bool {
	return p.Dimensions != nil || p.Weighted != nil || len(p.Evidence) > 0
}

// probOf 取概率：优先显式 probs 字段（裁剪到 0..1），否则按布尔给 1/0。
func (p qualityModelPayload) probOf(kind string, flag bool) float64 {
	var raw *float64
	switch kind {
	case "is_ad":
		raw = p.AdProb
	case "is_clickbait":
		raw = p.ClickbaitPr
	}
	if raw != nil && !math.IsNaN(*raw) && !math.IsInf(*raw, 0) {
		return math.Max(0, math.Min(1, *raw))
	}
	if flag {
		return 1
	}
	return 0
}

// qualityModelSystemPrompt 普通模型路径的系统提示词（中文，与 TypeSafe 的 rubric 同源）。
func qualityModelSystemPrompt() string {
	keys := strings.Join(qualityDimensionKeys(), "|")
	return `你是一名严格、稳定的内容质量评审，按下面这份多维度 rubric 给一篇 RSS 文章打分（参考 LLM-Rubric 的多维拆分做法：
每个维度独立打分，再按权重合成，而不是拍脑袋给一个总分）。

` + qualityRubricPromptBlock() + `
类型 category 只能是：「货真价实的干货|新闻资讯|教程|评测|观点评论|推广软文」之一。
is_ad：是否推广/软文/带货；is_clickbait：是否标题党（标题夸大或与正文不符）。

只输出一个 JSON 对象（不要任何多余文字或代码围栏），字段如下：
{"dimensions":{"` + keys + `":{"score":0-4,"why":"一句话理由"}, ...},
 "weighted":0-100,
 "category":"...",
 "is_ad":true/false,
 "is_clickbait":true/false,
 "evidence":["逐字引文1","逐字引文2"],
 "reason":"一句话总评"}
dimensions 里上述 ` + strconv.Itoa(len(qualityRubricDimensions)) + ` 个 key 必须全部给出；正文过短或缺失时按现有材料保守打分。`
}

// noulOf 取 noul 答案（缺失当 0）。
func noulOf(ans ai.SystemOneAnswer) float64 {
	if ans.Noul != nil {
		return *ans.Noul
	}
	return 0
}

// clampQuality 把质量分夹到 0-100。
func clampQuality(v int) int {
	if v < 0 {
		return 0
	}
	if v > 100 {
		return 100
	}
	return v
}

// Complete 实现过滤器侧的 AICompleter：给「AI 条件判定」与「自然语言建规则」一段补全能力。
// 不流式、不进摘要/翻译缓存 —— 调用方自己管结果。
func (s *aiService) Complete(ctx context.Context, systemPrompt, content string) (string, error) {
	cfg, err := s.getAIConfigForScene(ctx, SceneAutomation)
	if err != nil {
		return "", err
	}
	provider, err := s.newAIProvider(ctx, 0, cfg)
	if err != nil {
		return "", err
	}
	return provider.Complete(ctx, systemPrompt, content)
}

// CompleteRecommendProfile 用「推荐 · 画像生成」场景的聊天模型归纳阅读画像（推荐视图 · 自动画像）。
// 该场景只能选普通聊天补全提供商（typesafe 会在保存侧被拦），场景为空时跟随当前使用。
func (s *aiService) CompleteRecommendProfile(ctx context.Context, systemPrompt, content string) (string, error) {
	cfg, err := s.getAIConfigForScene(ctx, SceneRecommendProfile)
	if err != nil {
		return "", err
	}
	provider, err := s.newAIProvider(ctx, 0, cfg)
	if err != nil {
		return "", err
	}
	return provider.Complete(ctx, systemPrompt, content)
}

// ModelName 当前场景配置的模型名（写进规则判定缓存，便于解释「这条是谁判的」）。
func (s *aiService) ModelName(ctx context.Context) string {
	cfg, err := s.getAIConfigForScene(ctx, SceneAutomation)
	if err != nil {
		return ""
	}
	return cfg.Model
}

// GetTTSConfig 解析语音合成代理所需的配置。复用当前「使用中」提供商的 baseURL/密钥
// （与摘要/翻译同源），TTS 的模型与音色单独读 ai.tts_model / ai.tts_voice；模型缺省按
// 上游 host 区分（官方端点 Realtime 模型，其余 tts-1），音色默认 alloy。配置不全时返回错误，
// 由 handler 映射为 501。
func (s *aiService) GetTTSConfig(ctx context.Context, providerID string) (TTSConfig, error) {
	if strings.TrimSpace(providerID) != "" {
		return s.ttsConfigForProvider(ctx, providerID)
	}
	// 未显式指定服务商时跟随「朗读」场景（AI 设置 → 按场景 → 朗读）；
	// 场景未配置时 getAIConfigForScene 自动回落到「当前使用」。
	cfg, err := s.getAIConfigForScene(ctx, SceneDefault)
	if err != nil {
		return TTSConfig{}, err
	}
	return TTSConfig{
		BaseURL: cfg.BaseURL,
		APIKey:  cfg.APIKey,
		Model:   s.settingWithDefault(ctx, "ai.tts_model", DefaultTTSModel(cfg.BaseURL)),
		Voice:   s.settingWithDefault(ctx, "ai.tts_voice", DefaultTTSVoice),
	}, nil
}

// ttsConfigForProvider 按 id 从 ai.providers 里取一条提供商作为 TTS 上游，
// 用于「云端 TTS 指定服务商」；找不到或该条缺 baseURL/密钥时报错，由 handler 映射 501。
func (s *aiService) ttsConfigForProvider(ctx context.Context, providerID string) (TTSConfig, error) {
	settings, err := s.settingsRepo.GetByPrefix(ctx, "ai.")
	if err != nil {
		return TTSConfig{}, fmt.Errorf("get AI settings: %w", err)
	}
	var raw string
	for _, st := range settings {
		if st.Key == "ai.providers" {
			raw = st.Value
			break
		}
	}
	var saved []AIProviderConfig
	if raw != "" {
		if err := json.Unmarshal([]byte(raw), &saved); err != nil {
			return TTSConfig{}, fmt.Errorf("parse AI providers: %w", err)
		}
	}
	for _, item := range saved {
		if item.ID != providerID {
			continue
		}
		if strings.TrimSpace(item.BaseURL) == "" || strings.TrimSpace(item.APIKey) == "" {
			return TTSConfig{}, fmt.Errorf("TTS provider %q is missing base URL or API key", item.Name)
		}
		return TTSConfig{
			BaseURL: item.BaseURL,
			APIKey:  item.APIKey,
			Model:   s.settingWithDefault(ctx, "ai.tts_model", DefaultTTSModel(item.BaseURL)),
			Voice:   s.settingWithDefault(ctx, "ai.tts_voice", DefaultTTSVoice),
		}, nil
	}
	return TTSConfig{}, fmt.Errorf("TTS provider %q not found", providerID)
}

// settingWithDefault 读一个 settings 键，缺失/为空/出错都退回默认值。
func (s *aiService) settingWithDefault(ctx context.Context, key, def string) string {
	st, err := s.settingsRepo.Get(ctx, key)
	if err != nil || st == nil || strings.TrimSpace(st.Value) == "" {
		return def
	}
	return st.Value
}

// QualitySceneReady 质量打分场景是否解析得到可用提供商（TypeSafe 或普通模型配置齐备）。
func (s *aiService) QualitySceneReady(ctx context.Context) bool {
	_, err := s.getAIConfigForScene(ctx, SceneQuality)
	return err == nil
}

// WarmTranslation 只把译文算出来落缓存，不向客户端推送（50-1）。
//
// 为什么要有它：预载原来直接用流式接口，而 SSE 是长连接 —— 浏览器对同源 HTTP/1.1
// 只给 6 条并发（判定实验：开到第 6 条时 /api/settings/ai 卡了 45.6 秒）。预载各占
// 一条、又因为是慢通道（有道逐段串行）迟迟不结束，结果设置页与其他条目全部排队。
//
// 现在预载只调它：立刻返回（202），译文在后台算，算完落进翻译缓存；
// 用户真点开时流式接口命中缓存直接返回，正文仍然只占 1 条连接。
//
// 同一 (条目, 可读模式, 语言) 同时只允许一个后台任务（single-flight），
// 否则预载滚动路过同一条目会重复翻好几遍。
func (s *aiService) WarmTranslation(ctx context.Context, entryID int64, content, title string, isReadability bool) (bool, error) {
	language := s.GetSummaryLanguage(ctx)

	// 已经翻好了就直接说 cached，不起任务
	if cached, err := s.translationRepo.Get(ctx, entryID, isReadability, language); err == nil && cached != nil && cached.Content != "" {
		// 旧缓存没有状态行时，补一条 done，让列表悬浮能看到「用的哪个服务」。
		// 已有 done+service 的不重复写，避免每次 warm 都刷库。
		needStatus := true
		if statuses, sErr := s.translationRepo.GetStatusBatch(ctx, []int64{entryID}, isReadability, language); sErr == nil {
			if st, ok := statuses[entryID]; ok && st.Status == "done" && st.Service != "" {
				needStatus = false
			}
		}
		if needStatus {
			service, provider, model := s.describeTranslateService(ctx)
			if statusErr := s.translationRepo.UpsertStatusDetail(ctx, entryID, isReadability, language, "done", "", service, provider, model); statusErr != nil {
				logger.Warn("ai warm translate status write failed", "module", "service", "action", "translate", "resource", "ai", "result", "failed", "entry_id", entryID, "status", "done", "error", statusErr)
			}
		}
		return true, nil
	}

	key := fmt.Sprintf("%d|%t|%s", entryID, isReadability, language)

	s.warmMu.Lock()
	if s.warmInFlight == nil {
		s.warmInFlight = make(map[string]struct{})
	}
	if _, running := s.warmInFlight[key]; running {
		s.warmMu.Unlock()
		return false, nil // 已经在算了，别重复起
	}
	s.warmInFlight[key] = struct{}{}
	s.warmMu.Unlock()

	// 记「翻译中」：只在这次真的起了后台任务时写（上面 already-cached / 已在算两条
	// 早退路径都不动状态）。写失败只记日志，不能挡住翻译本身。用请求 ctx。
	statService, statProvider, statModel := s.describeTranslateService(ctx)
	if err := s.translationRepo.UpsertStatusDetail(ctx, entryID, isReadability, language, "translating", "", statService, statProvider, statModel); err != nil {
		logger.Warn("ai warm translate status write failed", "module", "service", "action", "translate", "resource", "ai", "result", "failed", "entry_id", entryID, "status", "translating", "error", err)
	}

	go func() {
		defer func() {
			s.warmMu.Lock()
			delete(s.warmInFlight, key)
			s.warmMu.Unlock()
		}()

		// 用 background ctx：预载是「用户没在看」的活，不该随那次 HTTP 请求结束被取消
		ctx := context.Background()
		_, resultCh, errCh, err := s.TranslateBlocks(ctx, entryID, content, title, isReadability)
		if err != nil {
			logger.Warn("ai warm translate start failed", "module", "service", "action", "translate", "resource", "ai", "result", "failed", "entry_id", entryID, "error", err)
			// 起不来也算失败，不能把状态永远停在「翻译中」。
			if statusErr := s.translationRepo.UpsertStatusDetail(context.Background(), entryID, isReadability, language, "failed", err.Error(), statService, statProvider, statModel); statusErr != nil {
				logger.Warn("ai warm translate status write failed", "module", "service", "action", "translate", "resource", "ai", "result", "failed", "entry_id", entryID, "status", "failed", "error", statusErr)
			}
			return
		}
		// 把结果流抽干 —— TranslateBlocks 在「无错」时自己会把整篇落缓存，
		// 这里只是等它跑完，不转发给任何人。顺便记下第一处错误，供状态展示。
		firstErrMsg := ""
		fallbackSeen := false
		usedChannel := ""
		for resultCh != nil || errCh != nil {
			select {
			case result, ok := <-resultCh:
				if !ok {
					resultCh = nil
					continue
				}
				if result.Fallback {
					fallbackSeen = true
				}
				if result.UsedChannel != "" {
					usedChannel = result.UsedChannel
				}
			case err, ok := <-errCh:
				if !ok {
					errCh = nil
					continue
				}
				if err != nil {
					if firstErrMsg == "" {
						firstErrMsg = err.Error()
					}
					logger.Warn("ai warm translate block failed", "module", "service", "action", "translate", "resource", "ai", "result", "failed", "entry_id", entryID, "error", err)
				}
			}
		}
		if firstErrMsg != "" {
			if statusErr := s.translationRepo.UpsertStatusDetail(context.Background(), entryID, isReadability, language, "failed", firstErrMsg, statService, statProvider, statModel); statusErr != nil {
				logger.Warn("ai warm translate status write failed", "module", "service", "action", "translate", "resource", "ai", "result", "failed", "entry_id", entryID, "status", "failed", "error", statusErr)
			}
		} else {
			uService, uProvider, uModel := statService, statProvider, statModel
			if usedChannel != "" {
				uService, uProvider = channelDisplayName(usedChannel)
				uModel = ""
			}
			if fallbackSeen {
				if cfg, cfgErr := s.getAIConfigForScene(context.Background(), SceneTranslate); cfgErr == nil && cfg.Provider != "" {
					uService, uProvider, uModel = mergeTranslationUsage(uService, uProvider, uModel, cfg.Model, providerDisplayName(cfg), usedChannel != "", true)
				}
			}
			if statusErr := s.translationRepo.UpsertStatusDetail(context.Background(), entryID, isReadability, language, "done", "", uService, uProvider, uModel); statusErr != nil {
				logger.Warn("ai warm translate status write failed", "module", "service", "action", "translate", "resource", "ai", "result", "failed", "entry_id", entryID, "status", "done", "error", statusErr)
			}
		}
		logger.Info("ai warm translate finished", "module", "service", "action", "translate", "resource", "ai", "result", "ok", "entry_id", entryID)
	}()

	return false, nil
}

// describeTranslateService 描述当前翻译会用的服务/提供商（免费通道优先，其次模型）。
func (s *aiService) describeTranslateService(ctx context.Context) (service, provider, model string) {
	if chans := s.getFreeTranslateChannels(ctx); len(chans) > 0 {
		svc, prov := channelDisplayName(chans[0])
		return svc, prov, ""
	}
	if cfg, err := s.getAIConfigForScene(ctx, SceneTranslate); err == nil {
		return cfg.Model, providerDisplayName(cfg), cfg.Model
	}
	return "", "", ""
}

// mergeTranslationUsage 合并「免费通道实际命中」与「模型兜底」的展示值。
//   - 没有 fallback：原样返回（免费命中或纯模型都不改）；
//   - 有 fallback 且有实际命中的插件通道：通道名后追加模型（“通道 / 模型”）；
//   - 有 fallback 但没有实际命中（免费全失败）：直接用模型，**不能再拼一次**。
func mergeTranslationUsage(baseService, baseProvider, baseModel, cfgModel, cfgProviderName string, hasChannel, fallback bool) (service, provider, model string) {
	if !fallback {
		return baseService, baseProvider, baseModel
	}
	if hasChannel {
		return baseService + " / " + cfgModel, baseProvider + " / " + cfgProviderName, cfgModel
	}
	return cfgModel, cfgProviderName, cfgModel
}

// providerDisplayName 返回用户可读的提供商名：优先用户在「提供商」里起的名字，
// 没有就退回协议类型（openai/anthropic/compatible）。只用于展示。
func providerDisplayName(cfg ai.Config) string {
	if cfg.ProviderName != "" {
		return cfg.ProviderName
	}
	return cfg.Provider
}

// channelDisplayName 把插件翻译通道引用翻成用户能看懂的服务名 + 提供商；
// 目录里查不到 Label 时回退原始通道串。
func channelDisplayName(channel string) (service, provider string) {
	label := pluginTranslateChannelLabel(channel)
	return label, label
}

func (s *aiService) GetCachedTranslation(ctx context.Context, entryID int64, isReadability bool) (*model.AITranslation, error) {
	language := s.GetSummaryLanguage(ctx)
	translation, err := s.translationRepo.Get(ctx, entryID, isReadability, language)
	if err != nil {
		logger.Warn("ai translation cache lookup failed", "module", "service", "action", "fetch", "resource", "ai", "result", "failed", "entry_id", entryID, "error", err)
		return nil, err
	}
	return translation, nil
}

func (s *aiService) GetCachedTranslations(ctx context.Context, entryIDs []int64, isReadability bool) (map[int64]string, error) {
	language := s.GetSummaryLanguage(ctx)
	cached, err := s.translationRepo.GetBatch(ctx, entryIDs, isReadability, language)
	if err != nil {
		logger.Warn("ai translations batch lookup failed", "module", "service", "action", "fetch", "resource", "ai", "result", "failed", "error", err)
		return nil, err
	}
	out := make(map[int64]string, len(cached))
	for id, t := range cached {
		if t == nil || t.Content == "" {
			continue
		}
		out[id] = t.Content
	}
	return out, nil
}

// GetTranslationStatuses 批量取逐条翻译状态（translating/done/failed + 失败原因）。
// 语言口径与 GetCachedTranslations 一致（= ai.summary_language），委托仓储批量读。
func (s *aiService) GetTranslationStatuses(ctx context.Context, entryIDs []int64, isReadability bool) (map[int64]model.AITranslationStatus, error) {
	language := s.GetSummaryLanguage(ctx)
	statuses, err := s.translationRepo.GetStatusBatch(ctx, entryIDs, isReadability, language)
	if err != nil {
		logger.Warn("ai translation status batch lookup failed", "module", "service", "action", "fetch", "resource", "ai", "result", "failed", "error", err)
		return nil, err
	}
	return statuses, nil
}

func (s *aiService) SaveTranslation(ctx context.Context, entryID int64, isReadability bool, content string) error {
	language := s.GetSummaryLanguage(ctx)
	// 最后一道防线：提示词泄漏 / 脏 <input> 包裹的译文绝不落缓存（否则前端解析会触发 React #137 白屏）。
	if ai.IsCorruptTranslationOutput(content) {
		logger.Warn("ai translation rejected: corrupt output (prompt leak / stray input)", "module", "service", "action", "save", "resource", "ai", "result", "rejected", "entry_id", entryID, "readability", isReadability)
		return nil
	}
	if err := s.translationRepo.Save(ctx, entryID, isReadability, language, content); err != nil {
		logger.Warn("ai translation save failed", "module", "service", "action", "save", "resource", "ai", "result", "failed", "entry_id", entryID, "error", err)
		return err
	}
	logger.Info("ai translation saved", "module", "service", "action", "save", "resource", "ai", "result", "ok", "entry_id", entryID, "readability", isReadability)
	return nil
}

// TranslateBlocks parses HTML into blocks and translates them in parallel.
// Returns block info, a channel of results, an error channel, and any initial error.
func (s *aiService) TranslateBlocks(ctx context.Context, entryID int64, content, title string, isReadability bool) ([]TranslateBlockInfo, <-chan TranslateBlockResult, <-chan error, error) {
	entry := s.loadEntryForFullContent(ctx, entryID)
	content = resolveFullSourceContent(entry, isReadability, content)
	feedID := feedIDFromEntry(entry)
	// Parse HTML into blocks
	blocks, err := ai.ParseHTMLBlocks(content)
	if err != nil {
		logger.Warn("ai translate parse blocks failed", "module", "service", "action", "fetch", "resource", "ai", "result", "failed", "entry_id", entryID, "error", err)
		return nil, nil, nil, fmt.Errorf("parse HTML blocks: %w", err)
	}

	if len(blocks) == 0 {
		logger.Warn("ai translate no blocks", "module", "service", "action", "fetch", "resource", "ai", "result", "failed", "entry_id", entryID)
		return nil, nil, nil, fmt.Errorf("no blocks to translate")
	}

	// Build block info for caller
	blockInfos := make([]TranslateBlockInfo, len(blocks))
	for i, b := range blocks {
		blockInfos[i] = TranslateBlockInfo{
			Index:         b.Index,
			HTML:          b.HTML,
			NeedTranslate: b.NeedTranslate,
		}
	}

	// Get AI configuration（50 批 1.2：翻译场景可用单独的提供商配置）
	cfg, err := s.getAIConfigForScene(ctx, SceneTranslate)
	if err != nil {
		// 50 批 1.2：翻译场景可以单独选「免费通道」。免费通道不需要 key/模型 ——
		// 只要当前真的配了免费通道，配置缺失就不再是致命错误（每个块自己走免费翻，
		// 失败了才需要模型兜底，那时 cfg 为空会按「没有模型可兜底」真报错）。
		if len(s.getFreeTranslateChannels(ctx)) > 0 {
			logger.Warn("ai translate scene has no model config, relying on free channel", "module", "service", "action", "translate", "resource", "ai", "result", "degraded", "entry_id", entryID, "error", err)
			cfg = ai.Config{}
		} else {
			logger.Warn("ai translate get config failed", "module", "service", "action", "fetch", "resource", "ai", "result", "failed", "entry_id", entryID, "error", err)
			return nil, nil, nil, err
		}
	}

	// Get language setting
	language := s.GetSummaryLanguage(ctx)
	// 翻译通道：空 = 用配置的模型；google/youdao = 免 key 通道（场景选 free 时只用免 key 通道、不回退模型）
	freeChannels := s.getFreeTranslateChannels(ctx)
	translateFreeOnly := s.sceneSettingValue(ctx, keyAISceneTranslate) == "free"
	// 「只用免费」：没有任何免费通道时明确报错，不能悄悄落回模型或空配置。
	if translateFreeOnly && len(freeChannels) == 0 {
		needsTranslate := false
		for _, block := range blocks {
			if block.NeedTranslate {
				needsTranslate = true
				break
			}
		}
		if needsTranslate {
			return nil, nil, nil, fmt.Errorf("translate scene is set to free channels only, but no free translate channel is enabled")
		}
	}

	// Create channels
	resultCh := make(chan TranslateBlockResult)
	errCh := make(chan error, len(blocks))
	// 插件通道的客户端在这里建一次（按这条条目所属订阅取代理；一次翻译一个客户端，不是一次一块）
	freeClient := s.httpClientForTranslateFeed(ctx, feedID)
	// 条目上下文随 ctx 带进插件翻译请求（entryId / feedId）。
	freeCtx := WithTranslateEntryContext(ctx, entryID, feedID)

	// Start parallel translation
	go func() {
		defer close(resultCh)
		defer close(errCh)

		var wg sync.WaitGroup
		sem := make(chan struct{}, 3) // Limit concurrent translations

		// Collect results for caching
		var results []TranslateBlockResult
		var resultsMu sync.Mutex
		var hasError atomic.Bool
		var fallbackSeen atomic.Bool

	blockLoop:
		for _, block := range blocks {
			// Check if context is cancelled before processing each block
			if ctx.Err() != nil {
				break
			}

			if !block.NeedTranslate {
				// No translation needed, add to results for caching
				resultsMu.Lock()
				results = append(results, TranslateBlockResult{
					Index: block.Index,
					HTML:  block.HTML,
				})
				resultsMu.Unlock()
				// Don't send via channel - frontend already has original content
				continue
			}

			wg.Add(1)

			// Acquire semaphore with context cancellation support
			select {
			case sem <- struct{}{}:
			case <-ctx.Done():
				wg.Done()
				break blockLoop
			}

			go func(b ai.Block) {
				defer wg.Done()
				defer func() { <-sem }() // Release semaphore

				// 免 key 通道（Google / 有道）：只吃纯文本。
				//
				// 49-2b：带内联标记的块**不再一律甩给模型**。模型不可达时（本机 oMLX 没起）
				// 原来那些块全部失败、静默留原文 ⇒ 用户看到「标题翻了、正文没翻」。
				// 现在改成：把块里的文本节点抠出来一次翻完、再按原树回填 —— 标记（<b>/<a>/<ul>/<img>）
				// 一个不动，只换文本。这样带标记的块在只有免费通道时也能翻出来。
				fallbackFromFree := false
				if len(freeChannels) > 0 {
					// 纯文本块：整段翻 + 按外层标签包回去（保持既有行为）
					// 带标记的块：逐文本段翻 + 原树回填（标记保真）
					segments := []string(nil)
					var payload string
					if ai.BlockHasInnerMarkup(b.HTML) {
						segments = ai.SegmentTexts(b.HTML)
						payload = ai.JoinSegments(segments)
					} else {
						payload = strings.TrimSpace(ai.HTMLToText(b.HTML))
					}
					if strings.TrimSpace(payload) == "" {
						return
					}

					translatedText, usedChannel, freeErr := translateFreeTextGated(freeCtx, freeClient, freeChannels, payload, language)
					if freeErr == nil {
						var html string
						if segments != nil {
							if parts, ok := ai.SplitSegments(translatedText, len(segments)); ok {
								if applied, ok2 := ai.ApplySegmentedTranslation(b.HTML, parts); ok2 {
									html = applied
								}
							}
							if html == "" {
								// 分隔符被翻译器改写（吞掉/替换）时，绝不能把整段塞回最外层 ——
								// 那会把 <br> 折行和多段结构压成一行，还会在页面留下字面 [[KRSS_SEP]]。
								// 改为逐段单独翻译再按原树回填：不依赖分隔符，结构（含 <br>）保持原样。
								logger.Warn("segmented free translate missing separators, retrying per segment", "module", "service", "action", "translate", "resource", "ai", "result", "degraded", "entry_id", entryID, "block", b.Index, "segments", len(segments))
								if applied, ok := translateSegmentsIndividuallyGated(freeCtx, freeClient, freeChannels, b.HTML, segments, language); ok {
									html = applied
								}
							}
							if html == "" {
								// 最后兜底：清掉可能残留的分隔符再整段包壳（至少不留字面标记）
								html = ai.WrapFreeTranslation(b.HTML, ai.StripSegmentSeparators(translatedText))
							}
						} else {
							// 译文按原文外层标签包回去，段落结构（<p>/<h2>）不能丢
							html = ai.WrapFreeTranslation(b.HTML, translatedText)
						}
						result := TranslateBlockResult{Index: b.Index, HTML: html, UsedChannel: usedChannel}
						resultsMu.Lock()
						results = append(results, result)
						resultsMu.Unlock()
						select {
						case resultCh <- result:
						case <-ctx.Done():
							return
						}
						return
					}
					// 免费通道失败：配了模型 + 开了「自动切回模型」才兜底；否则按真失败处理。
					// 「只用免费」模式即使配了模型也绝不兜底，错误文案直接说明原因。
					if !s.isModelFallbackEnabled(ctx) || cfg.Provider == "" || cfg.Model == "" {
						var blockErr error
						if translateFreeOnly {
							blockErr = fmt.Errorf("translate block %d via %s: %w (只用免费模式不回退模型)", b.Index, strings.Join(freeChannels, "/"), freeErr)
						} else {
							blockErr = fmt.Errorf("translate block %d via %s: %w (且没有配置模型可以兜底)", b.Index, strings.Join(freeChannels, "/"), freeErr)
						}
						select {
						case errCh <- blockErr:
							hasError.Store(true)
						default:
						}
						return
					}
					fallbackFromFree = true
					fallbackSeen.Store(true)
					logger.Warn("free translate failed, falling back to model", "module", "service", "action", "translate", "resource", "ai", "result", "failed", "entry_id", entryID, "block", b.Index, "channels", strings.Join(freeChannels, "/"), "error", freeErr)
				}

				// Wait for rate limiter
				if err := s.rateLimiter.Wait(ctx); err != nil {
					select {
					case errCh <- fmt.Errorf("rate limit: %w", err):
						hasError.Store(true)
					default:
					}
					return
				}
				// Create provider for this goroutine
				provider, err := s.newAIProviderForFeed(ctx, feedID, cfg)
				if err != nil {
					select {
					case errCh <- fmt.Errorf("create provider: %w", err):
						hasError.Store(true)
					default:
					}
					return
				}

				// Replace media elements with placeholders to prevent AI from modifying them
				htmlForTranslation, mediaElements := ai.ReplaceMediaWithPlaceholders(b.HTML)

				// Wrap input with <input> tags
				wrappedInput := ai.WrapInput(htmlForTranslation)

				// Translate single block using non-streaming Complete
				systemPrompt := ai.GetTranslateBlockPrompt(title, language)
				translatedHTML, err := provider.Complete(ctx, systemPrompt, wrappedInput)
				if err != nil {
					select {
					case errCh <- fmt.Errorf("translate block %d: %w", b.Index, err):
						hasError.Store(true)
					default:
					}
					return
				}

				// 清洗模型特殊 token / 行首替换字符，并做「是否真的翻译成目标语言」的质量校验。
				// 无效时换更严格的 prompt 重试一次；仍无效按翻译失败处理，绝不把「□ + 原文」写进缓存。
				translatedHTML = ai.SanitizeModelOutput(translatedHTML)
				if ai.IsUntranslatedHTML(b.HTML, translatedHTML, language) || ai.IsCorruptTranslationOutput(translatedHTML) {
					logger.Warn("model translation looked untranslated, retrying with strict prompt", "module", "service", "action", "translate", "resource", "ai", "result", "retry", "entry_id", entryID, "block", b.Index)
					strictPrompt := ai.GetTranslateBlockPromptStrict(title, language)
					retryHTML, retryErr := provider.Complete(ctx, strictPrompt, wrappedInput)
					if retryErr != nil {
						select {
						case errCh <- fmt.Errorf("translate block %d: %w", b.Index, retryErr):
							hasError.Store(true)
						default:
						}
						return
					}
					retryHTML = ai.SanitizeModelOutput(retryHTML)
					if ai.IsUntranslatedHTML(b.HTML, retryHTML, language) || ai.IsCorruptTranslationOutput(retryHTML) {
						select {
						case errCh <- fmt.Errorf("translate block %d: %w", b.Index, ai.ErrUntranslatedTargetLanguage):
							hasError.Store(true)
						default:
						}
						return
					}
					translatedHTML = retryHTML
				}

				// Restore media elements from placeholders
				translatedHTML = ai.RestoreMediaFromPlaceholders(translatedHTML, mediaElements)

				// 引文块的外层容器由我们兜住：模型经常把 <div class="rsshub-quote"> 当排版噪声丢掉，
				// 丢掉之后正文里就看不出哪段是引文（点进去也没有引文样式）
				translatedHTML = ai.RestoreOuterWrapper(b.HTML, translatedHTML)

				// Send result
				result := TranslateBlockResult{
					Index:    b.Index,
					HTML:     translatedHTML,
					Fallback: fallbackFromFree,
				}
				resultsMu.Lock()
				results = append(results, result)
				resultsMu.Unlock()

				select {
				case resultCh <- result:
				case <-ctx.Done():
					return
				}
			}(block)
		}

		wg.Wait()

		// Cache complete result if no errors and not cancelled
		if !hasError.Load() && len(results) > 0 && ctx.Err() == nil {
			// Sort by index
			sort.Slice(results, func(i, j int) bool {
				return results[i].Index < results[j].Index
			})

			// Concatenate all blocks
			var fullHTML strings.Builder
			for _, r := range results {
				fullHTML.WriteString(r.HTML)
			}

			// Save to cache
			if err := s.SaveTranslation(ctx, entryID, isReadability, fullHTML.String()); err != nil {
				logger.Warn("ai translate cache save failed", "module", "service", "action", "save", "resource", "ai", "result", "failed", "entry_id", entryID, "error", err)
			}
			// 记录 done 与本次实际使用的服务：正文手动翻译（流式）也走这里，
			// 这样列表悬浮能显示「机器翻译 · Google 翻译 · Google」，不会只剩「机器翻译」。
			service, provider, modelName := s.describeTranslateService(ctx)
			// 插件通道会按顺序回退，这里用**实际命中**的通道覆盖 describeTranslateService 的预测值，
			// 避免把后一个通道的结果记成第一个通道。
			hasChannel := false
			for _, r := range results {
				if r.UsedChannel != "" {
					service, provider = channelDisplayName(r.UsedChannel)
					modelName = ""
					hasChannel = true
					break
				}
			}
			if fallbackSeen.Load() && cfg.Provider != "" {
				service, provider, modelName = mergeTranslationUsage(service, provider, modelName, cfg.Model, providerDisplayName(cfg), hasChannel, true)
			}
			if statusErr := s.translationRepo.UpsertStatusDetail(ctx, entryID, isReadability, language, "done", "", service, provider, modelName); statusErr != nil {
				logger.Warn("ai translate status write failed", "module", "service", "action", "translate", "resource", "ai", "result", "failed", "entry_id", entryID, "status", "done", "error", statusErr)
			}

		}

	}()

	return blockInfos, resultCh, errCh, nil
}

// TranslateBatch translates multiple articles' titles and summaries concurrently.
// It first checks cache and only translates articles that don't have cached results.
func (s *aiService) TranslateBatch(ctx context.Context, articles []BatchArticleInput) (<-chan BatchTranslateResult, <-chan error, error) {
	if len(articles) == 0 {
		logger.Warn("ai batch translate empty input", "module", "service", "action", "fetch", "resource", "ai", "result", "failed")
		return nil, nil, fmt.Errorf("no articles to translate")
	}

	// Get language setting
	language := s.GetSummaryLanguage(ctx)

	// Collect entry IDs for batch cache lookup
	entryIDs := make([]int64, 0, len(articles))
	articleMap := make(map[int64]BatchArticleInput)
	for _, a := range articles {
		entryID, err := parseEntryID(a.ID)
		if err != nil {
			continue
		}
		entryIDs = append(entryIDs, entryID)
		articleMap[entryID] = a
	}

	// Batch fetch cached translations
	cachedMap, err := s.listTranslationRepo.GetBatch(ctx, entryIDs, language)
	if err != nil {
		logger.Warn("ai batch translate cache lookup failed", "module", "service", "action", "fetch", "resource", "ai", "result", "failed", "error", err)
		// Log error but continue without cache
		cachedMap = make(map[int64]*model.AIListTranslation)
	}

	// Get AI configuration (only needed if there are uncached articles)
	var cfg ai.Config
	needsTranslation := false
	for _, entryID := range entryIDs {
		if _, ok := cachedMap[entryID]; !ok {
			needsTranslation = true
			break
		}
	}

	// 翻译通道：空 = 用配置的模型；google/youdao = 免 key 通道
	// （54-10：与 TranslateBlocks 同一口径 —— 列表标题/摘要的批量翻译原来没有免费通道
	//  分支，只配了免费通道（没配模型）时这里直接 500「AI model is not configured」，
	//  于是正文能翻、标题一直是原文。见下面每个 goroutine 里的免费通道分支。）
	freeChannels := s.getFreeTranslateChannels(ctx)
	translateFreeOnly := s.sceneSettingValue(ctx, keyAISceneTranslate) == "free"
	// 「只用免费」：没有任何免费通道时明确报错（列表标题/摘要也不能回退模型）。
	if needsTranslation && translateFreeOnly && len(freeChannels) == 0 {
		return nil, nil, fmt.Errorf("translate scene is set to free channels only, but no free translate channel is enabled")
	}
	freeClient := s.httpClientForTranslate(ctx, 0)

	if needsTranslation {
		cfg, err = s.getAIConfigForScene(ctx, SceneTranslate)
		if err != nil {
			// 与 TranslateBlocks 同一条放行：只要真的配了免费通道，缺模型配置就不是致命错误
			if len(freeChannels) > 0 {
				logger.Warn("ai batch translate scene has no model config, relying on free channel", "module", "service", "action", "translate", "resource", "ai", "result", "degraded", "error", err)
				cfg = ai.Config{}
			} else {
				logger.Warn("ai batch translate get config failed", "module", "service", "action", "fetch", "resource", "ai", "result", "failed", "error", err)
				return nil, nil, err
			}
		}
	}

	// Create channels
	resultCh := make(chan BatchTranslateResult)
	errCh := make(chan error, len(articles))

	go func() {
		defer close(resultCh)
		defer close(errCh)

		var wg sync.WaitGroup
		sem := make(chan struct{}, 5) // Limit to 5 concurrent translations

	articleLoop:
		for _, entryID := range entryIDs {
			if ctx.Err() != nil {
				break
			}

			article := articleMap[entryID]

			// Check cache first
			if cached, ok := cachedMap[entryID]; ok {
				result := BatchTranslateResult{
					ID:       article.ID,
					Title:    &cached.Title,
					Summary:  &cached.Summary,
					Cached:   true,
					Provider: cached.Provider,
					Model:    cached.Model,
				}
				select {
				case resultCh <- result:
				case <-ctx.Done():
					break articleLoop
				}
				logger.Debug("ai batch translate cache hit", "module", "service", "action", "fetch", "resource", "ai", "result", "ok", "entry_id", entryID, "cache", "hit")
				continue
			}

			wg.Add(1)

			// Acquire semaphore
			select {
			case sem <- struct{}{}:
			case <-ctx.Done():
				wg.Done()
				break articleLoop
			}

			go func(a BatchArticleInput, eID int64) {
				defer wg.Done()
				defer func() { <-sem }()
				// 本条条目上下文随 ctx 带进插件翻译请求（entryId / feedId）。
				itemCtx := WithTranslateEntryContext(ctx, eID, 0)

				/**
				 * 单段文字翻译：**优先免费通道**，失败再回退模型（54-10）。
				 *
				 * 为什么不能只看模型：用户常见配置是「翻译通道 = 插件翻译」且压根没填模型
				 * （列表批量翻译原来在 getAIConfigForScene 就直接 500 了）。整篇正文走
				 * TranslateBlocks 时对免费通道有降级，标题/摘要却没有 —— 表现就是
				 * 「正文是中文、标题一直英文」。这里补上同一条免费通道。
				 *
				 * 回退规则与 TranslateBlocks 一致：
				 *   - 没配免费通道 ⇒ 只走模型；
				 *   - 免费通道失败 + 开了「自动切回模型」+ 真有模型 ⇒ 用模型兜底；
				 *   - 否则按真失败上报（前端会保留原文，不会显示半截）。
				 */
				// 记录本条实际用到的提供商/模型：列表卡片的「摘要」徽章完成态
				// 要显示它（免费通道只显示提供商，走模型则显示提供商 · 模型）。
				var usedProvider, usedModel string
				var provider ai.Provider
				providerReady := false
				getProvider := func() (ai.Provider, error) {
					if providerReady {
						return provider, nil
					}
					p, err := s.newAIProvider(ctx, 0, cfg)
					if err != nil {
						return nil, err
					}
					provider = p
					providerReady = true
					return provider, nil
				}

				translateText := func(textType, text string) (string, error) {
					if strings.TrimSpace(text) == "" {
						return "", nil
					}
					if len(freeChannels) > 0 {
						translated, usedChannel, freeErr := translateFreeTextGated(itemCtx, freeClient, freeChannels, text, language)
						if freeErr == nil {
							// 通道会按顺序回退（google → youdao），必须用实际命中的通道，
							// 不能用 freeChannels[0]，否则 Google 失败时会把有道误标成 Google。
							_, usedProvider = channelDisplayName(usedChannel)
							usedModel = ""
							return strings.TrimSpace(translated), nil
						}
						// 免费通道失败：只有「配了模型 + 开了自动切回」才兜底；只用免费模式不回退模型。
						if !s.isModelFallbackEnabled(ctx) || cfg.Provider == "" || cfg.Model == "" {
							if translateFreeOnly {
								return "", fmt.Errorf("translate %s via %s: %w (只用免费模式不回退模型)", textType, strings.Join(freeChannels, "/"), freeErr)
							}
							return "", fmt.Errorf("translate %s via %s: %w (且没有配置模型可以兜底)", textType, strings.Join(freeChannels, "/"), freeErr)
						}
						logger.Warn("free batch translate failed, falling back to model", "module", "service", "action", "translate", "resource", "ai", "result", "failed", "entry_id", eID, "text_type", textType, "channels", strings.Join(freeChannels, "/"), "error", freeErr)
					}

					// 模型路径（免费通道没配 / 免费失败后兜底）
					if err := s.rateLimiter.Wait(ctx); err != nil {
						return "", fmt.Errorf("rate limit: %w", err)
					}
					p, err := getProvider()
					if err != nil {
						return "", err
					}
					translated, err := p.Complete(ctx, ai.GetTranslateTextPrompt(textType, language), ai.WrapInput(text))
					if err != nil {
						return "", err
					}
					// 清洗模型特殊 token / 行首替换字符，并校验是否真的译成目标语言。
					// 无效时用更严格的 prompt 重试一次；仍无效按翻译失败处理（不落缓存）。
					translated = ai.SanitizeModelOutput(translated)
					if ai.IsUntranslatedText(text, translated, language) || ai.IsCorruptTranslationOutput(translated) {
						logger.Warn("model batch translation looked untranslated, retrying with strict prompt", "module", "service", "action", "translate", "resource", "ai", "result", "retry", "entry_id", eID, "text_type", textType)
						retryText, retryErr := p.Complete(ctx, ai.GetTranslateTextPromptStrict(textType, language), ai.WrapInput(text))
						if retryErr != nil {
							return "", retryErr
						}
						retryText = ai.SanitizeModelOutput(retryText)
						if ai.IsUntranslatedText(text, retryText, language) || ai.IsCorruptTranslationOutput(retryText) {
							return "", fmt.Errorf("translate %s: %w", textType, ai.ErrUntranslatedTargetLanguage)
						}
						translated = retryText
					}
					usedProvider, usedModel = providerDisplayName(cfg), cfg.Model
					return strings.TrimSpace(translated), nil
				}

				// Translate title
				var translatedTitle *string
				titleStr := ""
				if a.Title != "" {
					translated, err := translateText("title", a.Title)
					if err != nil {
						logger.Warn("ai batch translate title failed", "module", "service", "action", "translate", "resource", "ai", "result", "failed", "entry_id", eID, "error", err)
						select {
						case errCh <- fmt.Errorf("translate title for %s: %w", a.ID, err):
						default:
						}
						return
					}
					translatedTitle = &translated
					titleStr = translated
				}

				// Translate summary
				var translatedSummary *string
				summaryStr := ""
				if a.Summary != "" {
					translated, err := translateText("summary", a.Summary)
					if err != nil {
						logger.Warn("ai batch translate summary failed", "module", "service", "action", "translate", "resource", "ai", "result", "failed", "entry_id", eID, "error", err)
						select {
						case errCh <- fmt.Errorf("translate summary for %s: %w", a.ID, err):
						default:
						}
						return
					}
					translatedSummary = &translated
					summaryStr = translated
				}

				// Save to cache（连同实际用的提供商/模型一起落库，缓存命中时也能显示）
				if titleStr != "" || summaryStr != "" {
					if err := s.listTranslationRepo.Save(ctx, eID, language, titleStr, summaryStr, usedProvider, usedModel); err != nil {
						logger.Warn("ai batch translate cache save failed", "module", "service", "action", "save", "resource", "ai", "result", "failed", "entry_id", eID, "error", err)
					}
				}

				// Send result
				result := BatchTranslateResult{
					ID:       a.ID,
					Title:    translatedTitle,
					Summary:  translatedSummary,
					Provider: usedProvider,
					Model:    usedModel,
				}

				select {
				case resultCh <- result:
				case <-ctx.Done():
				}
			}(article, entryID)
		}

		wg.Wait()
	}()

	return resultCh, errCh, nil
}

func parseEntryID(id string) (int64, error) {
	var entryID int64
	_, err := fmt.Sscanf(id, "%d", &entryID)
	return entryID, err
}

func (s *aiService) ClearAllCache(ctx context.Context) (summaries, translations, listTranslations int64, err error) {
	summaries, err = s.summaryRepo.DeleteAll(ctx)
	if err != nil {
		return 0, 0, 0, fmt.Errorf("clear summaries: %w", err)
	}

	translations, err = s.translationRepo.DeleteAll(ctx)
	if err != nil {
		return summaries, 0, 0, fmt.Errorf("clear translations: %w", err)
	}

	listTranslations, err = s.listTranslationRepo.DeleteAll(ctx)
	if err != nil {
		return summaries, translations, 0, fmt.Errorf("clear list translations: %w", err)
	}

	logger.Info("ai cache cleared", "module", "service", "action", "clear", "resource", "ai", "result", "ok", "summaries", summaries, "translations", translations, "list_translations", listTranslations)
	return summaries, translations, listTranslations, nil
}
