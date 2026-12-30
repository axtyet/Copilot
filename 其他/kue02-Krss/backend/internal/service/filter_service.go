//go:generate mockgen -source=$GOFILE -destination=mock/$GOFILE -package=mock
package service

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/pkg/logger"
	"krss/backend/pkg/network"
)

// 规则的 last_error 用前缀区分来源：只清掉「上一次属于自己」的那条，别互相覆盖。
const (
	webhookErrorPrefix = "webhook 投递失败："
	aiErrorPrefix      = "AI 判定："
	// pluginErrorPrefix 插件动作失败写进 last_error 的前缀（与 webhook / 推送同机制：成功清、失败记）。
	pluginErrorPrefix = "插件动作失败："
)

var (
	ErrFilterNotFound = errors.New("filter not found")
	ErrInvalidFilter  = errors.New("invalid filter")
	// ErrAIUnavailable：AI 未配置（自然语言建规则要用）；ErrAIDraftInvalid：模型输出没法用。
	ErrAIUnavailable  = errors.New("ai unavailable")
	ErrAIDraftInvalid = errors.New("ai draft invalid")
	ErrEntryNotFound  = errors.New("entry not found")
)

// 命中审计只保留最近这么多条（防止超大实例把审计表养肥）
const filterMatchRetention = 5000

// FilterWriteParams 新建/编辑规则的入参（Handler 校验后进来）。
type FilterWriteParams struct {
	Name      string `json:"name"`
	Enabled   *bool  `json:"enabled"`
	Position  *int   `json:"position"`
	Kind      string `json:"kind"`
	ScopeType string `json:"scopeType"`
	ScopeID   *int64 `json:"scopeId"`
	// ScopeIDs 多选订阅（scope_type=feed；空 = 用 ScopeID 的单个）。用户 11-16：规则范围里订阅可多选。
	ScopeIDs []int64 `json:"scopeIds"`
	// ScopeView 内容类型视图范围（scope_type=view）：内置内容类型 key（article/picture/...）或 plugin:<plugin>:<id>。
	ScopeView string `json:"scopeView"`
	// EntryIDs 预览专用：非空时只评测这些条目（不扫描订阅列表），最多 previewSelectedMaxEntries 条。
	EntryIDs []int64 `json:"entryIds,omitempty"`
	// ContentTypes 视图只在哪些内容类型下显示（空 = 都显示）。用户 11-5。
	ContentTypes []string `json:"contentTypes"`
	// Icon 视图自定义图标：`builtin:<key>` / `emoji:<字符>` / `data:image/...`（用户 11-5）。
	Icon       string                  `json:"icon"`
	Conditions []model.FilterCondition `json:"conditions"`
	Actions    model.FilterActions     `json:"actions"`
}

// FilterPreviewItem 预览里的一条命中。
type FilterPreviewItem struct {
	ID          int64               `json:"id"`
	Title       string              `json:"title"`
	FeedTitle   string              `json:"feedTitle"`
	PublishedAt *time.Time          `json:"publishedAt"`
	Actions     model.FilterActions `json:"actions"`
	// MatchedConditions 这条命中的条件（逐条命中原因；keepOnly 未命中被静音的条目为空）。
	MatchedConditions []model.FilterCondition `json:"matchedConditions,omitempty"`
	// Matched / InScope 手动选条目预览的逐条结果：是否命中（会执行动作）与是否在规则范围内。
	Matched bool `json:"matched"`
	InScope bool `json:"inScope"`
}

// FilterPreviewResult 干跑结果：扫了多少条、命中哪些、各动作会影响多少条。
type FilterPreviewResult struct {
	Scanned       int `json:"scanned"`
	MatchedCount  int `json:"matchedCount"`
	MuteCount     int `json:"muteCount"`
	FoldCount     int `json:"foldCount"`
	MarkReadCount int `json:"markReadCount"`
	StarCount     int `json:"starCount"`
	// AI 条件的预览口径：预览会真正发起 Jev 判定（一次最多新判 previewAIJudgeMaxCalls 条样本），
	// 判成的进缓存、再点秒出；这里把样本统计与未判原因摊开给界面。
	AISampleTotal int                 `json:"aiSampleTotal"`
	AIJudged      int                 `json:"aiJudged"`
	AINew         int                 `json:"aiNew"`
	AICached      int                 `json:"aiCached"`
	AIUnjudged    int                 `json:"aiUnjudged"`
	AISkipReasons []string            `json:"aiSkipReasons,omitempty"`
	Matched       []FilterPreviewItem `json:"matched"`
	// Results 手动选择条目预览时按所选顺序返回逐条结果（含未命中）；订阅扫描预览为空。
	Results []FilterPreviewItem `json:"results,omitempty"`
}

// EntryContext 一条条目在求值时可用的全部事实。
type EntryContext struct {
	// ID 条目 id（AI 条件按它做判定缓存）
	ID           int64
	Title        string
	Content      string
	Author       string
	URL          string
	PublishedAt  *time.Time
	FeedTitle    string
	FeedURL      string
	FeedType     string
	FolderName   string
	HasThumbnail bool
	Read         bool
	Starred      bool
	// 以下为 issue #12 阶段二的 AI 质量打分类字段（来自 entry_ai_quality）。
	// QualityScored=false 表示这条还没打分：质量类条件一律视为不匹配。
	QualityScored bool
	QualityScore  int
	AICategory    string
	AIIsAd        bool
	AIIsClickbait bool
}

// AIVerdictFunc 由调用方注入的 AI 判定：field 区分 relevance / intent，value 是主题或意图句。
// 返回 (是否命中, 这次到底判没判成)。nil 或 ok=false 都按「不命中」处理 —— 引擎不猜。
type AIVerdictFunc func(entry EntryContext, field, value string) (bool, bool)

type FilterService interface {
	List(ctx context.Context) ([]model.Filter, error)
	Create(ctx context.Context, params FilterWriteParams) (model.Filter, error)
	Update(ctx context.Context, id int64, params FilterWriteParams) (model.Filter, error)
	Delete(ctx context.Context, id int64, revert bool) (int64, error)
	Preview(ctx context.Context, params FilterWriteParams, limit int) (FilterPreviewResult, error)
	// ClearAIJudgements 清空 AI 条件判定缓存（entry_ai_judgements：intent / ai_relevance），返回清掉条数。
	// 范围只有预览用的 AI 条件判定缓存，不含阅读判定缓存 entry_ai_decision。
	ClearAIJudgements(ctx context.Context) (int64, error)
	// CountViewMatches 数每条「视图」（filters.kind = view）当前命中的条目数 —— 侧栏「收藏 / 视图」的数量角标用。
	// contentType 非 nil 时只数该内容类型（与列表跟进当前内容类型的行为一致）。
	CountViewMatches(ctx context.Context, contentType *string) (map[int64]int, error)
	// ApplyToEntries 对「本次刚入库的新条目」执行规则：首个命中即停，命中即写标记 + 审计 + 计数。
	ApplyToEntries(ctx context.Context, feed model.Feed, entries []model.Entry) (int, error)
	// ApplyToHistory 手动回溯：把规则链补跑到某条规则作用域内的历史条目上（幂等）。
	ApplyToHistory(ctx context.Context, filterID int64, limit int) (scanned int, applied int, err error)
	// ReapplyQualityRules 打分完成后对「这批已成功打分的条目」把含 ai_quality_* 条件的规则动作完整补跑一次。
	// 入库时质量条件尚无分：ApplyToEntries 会跳过所有质量规则（避免 keepOnly 把新条目全部静音、误发 webhook）；
	// 异步打分完成后用它补跑。语义：首个生效的质量规则决定条目，完整执行其动作（含 webhook / 插件），
	// 不命中 + keepOnly 退化为静音；用 entryID+ruleID 已命中集合去重，重复调用返回 applied=0、不重发外发动作。
	ReapplyQualityRules(ctx context.Context, entryIDs []int64) (int, error)
	// Revert 把某条规则静音过的条目恢复（muted 清掉，被它标已读的退回未读）。
	Revert(ctx context.Context, filterID int64) (int64, error)
	// RevertImpact 撤销前的影响清单（用户 11-23）：列出这条规则当前还管着的条目与当初的动作。
	RevertImpact(ctx context.Context, filterID int64, limit int) ([]repository.RevertImpactEntry, error)
	// RevertSelected 只撤销勾选的条目（entryIDs 为空 = 全部，保持老行为）；
	// includeStarred 决定连「规则加过的星」一起撤（11-3 的待拍板项，默认不撤）。
	RevertSelected(ctx context.Context, filterID int64, entryIDs []int64, includeStarred bool) (int64, error)
	ListMatches(ctx context.Context, filterID int64, limit int) ([]model.FilterMatch, error)
	// ParseNaturalLanguage 用 AI 把一句人话翻成规则草稿（不落库；由编辑器确认后再保存）。
	ParseNaturalLanguage(ctx context.Context, text string) (FilterDraft, error)
	// CreateException 条目级「豁免这类内容」：建一条顺序最靠前、只做反向动作的例外规则，
	// 并把这一条立刻放回未读流。
	CreateException(ctx context.Context, entryID int64) (model.Filter, error)
}

type filterService struct {
	filters repository.FilterRepository
	entries repository.EntryRepository
	feeds   repository.FeedRepository
	folders repository.FolderRepository
	ai      AICompleter
	webhook FilterWebhookSender
	plugins *plugin.Registry
	// quality 阶段二：质量打分类条件的求值来源（entry_ai_quality）。nil = 没接，
	// 质量类字段按「未打分 → 不匹配」处理（与打分前一致）。
	quality  repository.EntryAIQualityRepository
	governor *aiJudgeGovernor
}

// FilterServiceDeps 依赖（AI 与 webhook 可为 nil：没有就分别是「AI 条件判不成」与「webhook 不可用」）。
type FilterServiceDeps struct {
	Filters repository.FilterRepository
	Entries repository.EntryRepository
	Feeds   repository.FeedRepository
	Folders repository.FolderRepository
	AI      AICompleter
	Webhook FilterWebhookSender
	// Plugins 插件注册表（55 批）：nil = 本实例没接插件（测试里常见），dispatch 直接跳过。
	Plugins *plugin.Registry
	// Quality 质量打分库（issue #12 阶段二）：可选，nil = 质量类条件一律不匹配。
	Quality repository.EntryAIQualityRepository
}

func NewFilterService(deps FilterServiceDeps) FilterService {
	return &filterService{
		filters:  deps.Filters,
		entries:  deps.Entries,
		feeds:    deps.Feeds,
		folders:  deps.Folders,
		ai:       deps.AI,
		webhook:  deps.Webhook,
		plugins:  deps.Plugins,
		quality:  deps.Quality,
		governor: &aiJudgeGovernor{},
	}
}

func (s *filterService) List(ctx context.Context) ([]model.Filter, error) {
	return s.filters.List(ctx)
}

func (s *filterService) Create(ctx context.Context, params FilterWriteParams) (model.Filter, error) {
	if err := ValidateFilterParams(params); err != nil {
		return model.Filter{}, err
	}
	kind := normalizeKind(params.Kind)
	if err := s.validateFilterScope(params); err != nil {
		return model.Filter{}, err
	}
	scopeID, scopeIDs, scopeView := normalizeFilterScope(params)
	filter := model.Filter{
		Name:         strings.TrimSpace(params.Name),
		Enabled:      true,
		Position:     0,
		Kind:         kind,
		ScopeType:    params.ScopeType,
		ScopeID:      scopeID,
		ScopeIDs:     scopeIDs,
		ScopeView:    scopeView,
		ContentTypes: normalizeViewContentTypes(params.ContentTypes),
		Icon:         normalizeViewIcon(params.Kind, params.Icon),
		Conditions:   params.Conditions,
		Actions:      effectiveActions(params.Kind, params.Actions),
	}
	if filter.ScopeType == "" {
		filter.ScopeType = model.FilterScopeAll
	}
	if params.Enabled != nil {
		filter.Enabled = *params.Enabled
	}
	if params.Position != nil {
		filter.Position = *params.Position
	} else {
		// 新规则排在最后（首个命中即停 → 越靠前优先级越高）
		existing, err := s.filters.List(ctx)
		if err == nil {
			filter.Position = len(existing)
		}
	}
	created, err := s.filters.Create(ctx, filter)
	if err != nil {
		return model.Filter{}, err
	}
	logger.Info("filter created", "module", "service", "action", "create", "resource", "filter", "result", "ok", "filter_id", created.ID)
	publishFilterEvent(plugin.EventFilterCreated, created)
	return created, nil
}

func (s *filterService) Update(ctx context.Context, id int64, params FilterWriteParams) (model.Filter, error) {
	if err := ValidateFilterParams(params); err != nil {
		return model.Filter{}, err
	}
	current, err := s.filters.GetByID(ctx, id)
	if err != nil {
		return model.Filter{}, ErrFilterNotFound
	}
	newKind := normalizeKind(params.Kind)
	if err := s.validateFilterScope(params); err != nil {
		return model.Filter{}, err
	}
	scopeID, scopeIDs, scopeView := normalizeFilterScope(params)
	current.Name = strings.TrimSpace(params.Name)
	current.Kind = newKind
	current.ScopeType = params.ScopeType
	if current.ScopeType == "" {
		current.ScopeType = model.FilterScopeAll
	}
	current.ScopeID = scopeID
	current.ScopeIDs = scopeIDs
	current.ScopeView = scopeView
	current.ContentTypes = normalizeViewContentTypes(params.ContentTypes)
	current.Icon = normalizeViewIcon(params.Kind, params.Icon)
	current.Conditions = params.Conditions
	current.Actions = effectiveActions(params.Kind, params.Actions)
	if params.Enabled != nil {
		current.Enabled = *params.Enabled
	}
	if params.Position != nil {
		current.Position = *params.Position
	}
	if err := s.filters.Update(ctx, current); err != nil {
		return model.Filter{}, err
	}
	logger.Info("filter updated", "module", "service", "action", "update", "resource", "filter", "result", "ok", "filter_id", id)
	updated, err := s.filters.GetByID(ctx, id)
	if err == nil {
		publishFilterEvent(plugin.EventFilterUpdated, updated)
	}
	return updated, err
}

// contentTypeWhitelist 视图能绑的内容类型（与 handler 的参数白名单同一套语义）。
var contentTypeWhitelist = map[string]struct{}{
	"article": {}, "picture": {}, "notification": {}, "social": {}, "video": {}, "podcast": {},
}

// normalizeViewContentTypes 视图的「只在哪些内容类型下显示」：只留白名单内、去重；空 = 都显示。
func normalizeViewContentTypes(types []string) []string {
	if len(types) == 0 {
		return nil
	}
	seen := make(map[string]struct{}, len(types))
	out := make([]string, 0, len(types))
	for _, item := range types {
		value := strings.TrimSpace(item)
		if _, ok := contentTypeWhitelist[value]; !ok {
			continue
		}
		if _, dup := seen[value]; dup {
			continue
		}
		seen[value] = struct{}{}
		out = append(out, value)
	}
	if len(out) == 0 {
		return nil
	}
	return out
}

// normalizeViewIcon 图标只在视图上有意义（规则行不显示图标）；
// 只认三种前缀，别把任意字符串塞进库里当图标——前端渲染不认识就白板。
func normalizeViewIcon(kind string, icon string) string {
	if normalizeKind(kind) != model.FilterKindView {
		return ""
	}
	value := strings.TrimSpace(icon)
	switch {
	case value == "":
		return ""
	case strings.HasPrefix(value, "builtin:"), strings.HasPrefix(value, "emoji:"):
		return value
	case strings.HasPrefix(value, "data:image/"):
		// 上传图标：与头像同一套（前端 128px 缩放后的 data URL），限长防超大数据入库
		if len(value) > 200_000 {
			return ""
		}
		return value
	default:
		return ""
	}
}

// filterHasAICondition 规则自身是否带 AI 条件（intent / ai_relevance）；决定是否建 aiJudgeRun。
func filterHasAICondition(filter model.Filter) bool {
	return hasAICondition(filter.Conditions)
}

// filterHasQualityCondition 规则自身是否带质量打分条件（ai_quality_*）。
func filterHasQualityCondition(filter model.Filter) bool {
	return hasQualityCondition(filter.Conditions)
}

// normalizeFilterScope 按范围类型整理落库字段：
//   - view（内容类型视图）只存 scope_view（内置类型 key 或 plugin:<plugin>:<id>），清空旧的 scope_id/scope_ids；
//   - all 清空三者；feed/folder 清空 scope_view，保留单选 + 多选 id。
func normalizeFilterScope(params FilterWriteParams) (scopeID *int64, scopeIDs []int64, scopeView string) {
	switch params.ScopeType {
	case "", model.FilterScopeAll:
		return nil, nil, ""
	case model.FilterScopeView:
		return nil, nil, strings.TrimSpace(params.ScopeView)
	default:
		return params.ScopeID, normalizeScopeIDs(params.ScopeIDs), ""
	}
}

// validateFilterScope 校验内容类型视图范围：内置 key 必须合法；plugin:<plugin>:<id> 必须是启用中、
// 声明式且 query.types 能映射到内容类型的插件视图（视图已停用/卸载时 fail-closed，拒绝保存与预览）。
func (s *filterService) validateFilterScope(params FilterWriteParams) error {
	if params.ScopeType != model.FilterScopeView {
		return nil
	}
	if !validScopeViewKey(params.ScopeView, s.plugins) {
		return ErrInvalidFilter
	}
	return nil
}

// normalizeScopeIDs 多选订阅集合：去重、丢掉非法值；空集合 = 「没多选」（回落到单个 scope_id）。
func normalizeScopeIDs(ids []int64) []int64 {
	if len(ids) == 0 {
		return nil
	}
	seen := make(map[int64]struct{}, len(ids))
	out := make([]int64, 0, len(ids))
	for _, id := range ids {
		if id <= 0 {
			continue
		}
		if _, ok := seen[id]; ok {
			continue
		}
		seen[id] = struct{}{}
		out = append(out, id)
	}
	if len(out) == 0 {
		return nil
	}
	return out
}

// normalizeKind 空值按 rule 处理（老数据与不带 kind 的调用都当规则）。
func normalizeKind(kind string) string {
	if kind == model.FilterKindView {
		return model.FilterKindView
	}
	return model.FilterKindRule
}

// effectiveActions 视图不执行任何动作（它只筛条目），存库前一律清空 —— 免得看着像会写数据。
func effectiveActions(kind string, actions model.FilterActions) model.FilterActions {
	if normalizeKind(kind) == model.FilterKindView {
		return model.FilterActions{}
	}
	return actions
}

// Delete 删除规则。revert=true 时顺带把这条规则静音的条目恢复未读。
func (s *filterService) Delete(ctx context.Context, id int64, revert bool) (int64, error) {
	filterSnapshot, err := s.filters.GetByID(ctx, id)
	if err != nil {
		return 0, ErrFilterNotFound
	}
	var reverted int64
	if revert {
		var err error
		reverted, err = s.Revert(ctx, id)
		if err != nil {
			return 0, err
		}
	}
	if err := s.filters.Delete(ctx, id); err != nil {
		return 0, err
	}
	publishFilterEvent(plugin.EventFilterDeleted, filterSnapshot)
	logger.Info("filter deleted", "module", "service", "action", "delete", "resource", "filter", "result", "ok", "filter_id", id, "reverted", reverted)
	return reverted, nil
}

// Preview 干跑：不写任何数据，只回答「这条规则会命中哪些、会影响多少条」。
// CountViewMatches 数每条「视图」当前命中的条目数（侧栏数量角标）。
//
// 语义刻意与「按视图取列表」（entryService.listByView）**逐条对齐**，否则数字和点进去看到的条数会对不上：
// 候选条目同样按内容类型过滤、默认隐藏被静音的条目、上限 viewCountScanLimit；
// 判定同样用 ScopeMatches + MatchConditions（AI 条件不注入求值函数 = 判不成，浏览侧不花钱）。
// 视图是个位数，所以一次把所有候选读出来再逐条对每个视图判定，比「每个视图各查一遍」省掉多次全量扫描。
func (s *filterService) CountViewMatches(ctx context.Context, contentType *string) (map[int64]int, error) {
	all, err := s.filters.List(ctx)
	if err != nil {
		return nil, err
	}
	views := make([]model.Filter, 0, len(all))
	for _, filter := range all {
		if filter.Kind == model.FilterKindView {
			views = append(views, filter)
		}
	}
	counts := make(map[int64]int, len(views))
	for _, view := range views {
		// 0 命中的视图也要出现在结果里：前端把它当「没有数字」渲染，
		// 但契约上「查不到这条视图」与「命中 0 条」是两回事，别让调用方猜。
		counts[view.ID] = 0
	}
	if len(views) == 0 {
		return counts, nil
	}

	feedByID, folderNames, err := s.loadFeedContext(ctx)
	if err != nil {
		return nil, err
	}

	candidates, err := s.entries.List(ctx, repository.EntryListFilter{
		ContentType: contentType,
		Limit:       viewCountScanLimit,
		// 侧栏角标和文件夹/订阅一样显示「未读条数」：只数未读命中（用户 2026-11-23）。
		UnreadOnly: true,
		// 计数与 listByView / ListViewMatchedFeeds / Preview 同一口径：全文求值（ContentTruncate=0），
		// readable_content 省掉（buildEntryContext 不用它）。正文关键词落在 2000 字之后的条目也要计入。
		ContentTruncate: 0,
	})
	if err != nil {
		return nil, err
	}

	now := time.Now()
	qualityMap := loadEntryQualityMap(ctx, s.quality, candidates)
	for _, entry := range candidates {
		feed, ok := feedByID[entry.FeedID]
		if !ok {
			continue
		}
		entryCtx := buildEntryContext(entry, feed, folderNames, qualityMap)
		for _, view := range views {
			if !scopeMatchesFilter(view, feed, s.plugins) {
				continue
			}
			if MatchConditions(entryCtx, view.Conditions, now, nil) {
				counts[view.ID]++
			}
		}
	}

	logger.Debug("filter view counts", "module", "service", "action", "count", "resource", "filter", "result", "ok",
		"views", len(views), "scanned", len(candidates))
	return counts, nil
}

// ClearAIJudgements 清空 AI 条件判定缓存（intent / ai_relevance），返回删除的缓存条数。
// 下次预览同一条件会全部重新调用模型判定（aiNew 增加、aiCached 归零）；不写规则、不改条目状态。
func (s *filterService) ClearAIJudgements(ctx context.Context) (int64, error) {
	n, err := s.filters.ClearAIJudgements(ctx)
	if err != nil {
		return 0, err
	}
	logger.Info("ai judgements cleared", "module", "service", "action", "clear", "resource", "entry_ai_judgements", "deleted", n)
	return n, nil
}

func (s *filterService) Preview(ctx context.Context, params FilterWriteParams, limit int) (FilterPreviewResult, error) {
	// 52-6：预览不要求名称（不落库），其余校验照旧
	if err := ValidateFilterParamsBody(params); err != nil {
		return FilterPreviewResult{}, err
	}
	if err := s.validateFilterScope(params); err != nil {
		return FilterPreviewResult{}, err
	}
	selectedIDs := normalizePreviewEntryIDs(params.EntryIDs)
	if len(selectedIDs) > previewSelectedMaxEntries {
		return FilterPreviewResult{}, ErrInvalidFilter
	}
	if limit <= 0 || limit > 500 {
		limit = 200
	}
	manual := len(selectedIDs) > 0

	now := time.Now()
	result := FilterPreviewResult{Matched: make([]FilterPreviewItem, 0)}
	if manual {
		result.Results = make([]FilterPreviewItem, 0, len(selectedIDs))
	}

	feedByID, folderNames, err := s.loadFeedContext(ctx)
	if err != nil {
		return FilterPreviewResult{}, err
	}

	var entries []model.Entry
	if manual {
		// 手动选择条目预览：只评测所选条目，不扫描订阅最近 N 条。
		entries = make([]model.Entry, 0, len(selectedIDs))
		for _, id := range selectedIDs {
			entry, getErr := s.entries.GetByID(ctx, id)
			if getErr != nil {
				// 选中的条目可能刚被清理/删除：跳过，不阻断整次预览。
				continue
			}
			entries = append(entries, entry)
		}
	} else {
		// 订阅扫描预览：按规则范围取最近 limit 条（范围=内容类型视图时下推 f.type IN）。
		entries, err = s.entries.List(ctx, scopeListFilter(params, limit, s.plugins))
		if err != nil {
			return FilterPreviewResult{}, err
		}
	}

	// 预览会真发 AI 判定（走 Jev 路径成本低）：
	//   - 订阅扫描：固定取前 previewAIJudgeMaxCalls(40) 条含 AI 条件的样本；
	//   - 手动选条目：选了就判，不套 40 条扫描上限，最多 previewSelectedMaxEntries(50) 条。
	// 新判结果写进 AI 判定缓存（SaveAIJudgement），同条件再点预览全走缓存；不写 filter_matches、不改 entries 状态。
	budget := newPreviewAIJudgeBudget()
	if manual {
		budget = newPreviewSelectedAIJudgeBudget()
	}
	aiRun := s.newAIJudgeRun(ctx, budget, false)
	qualityMap := loadEntryQualityMap(ctx, s.quality, entries)
	isViewKind := normalizeKind(params.Kind) == model.FilterKindView

	for _, entry := range entries {
		feed, ok := feedByID[entry.FeedID]
		if !ok {
			continue
		}
		entryCtx := buildEntryContext(entry, feed, folderNames, qualityMap)
		inScope := scopeMatches(params.ScopeType, params.ScopeID, params.ScopeIDs, params.ScopeView, feed, s.plugins)
		if !manual && !inScope {
			continue
		}
		result.Scanned++

		var (
			matchedConditions []model.FilterCondition
			effective         model.FilterActions
			applies           bool
		)
		if inScope {
			conditionsMatched, matched := evaluateConditions(entryCtx, params.Conditions, now, aiRun.verdict)
			matchedConditions = matched
			if isViewKind {
				applies = conditionsMatched
			} else {
				effective, applies = ResolveActions(conditionsMatched, params.Actions)
			}
		}

		title := ""
		if entry.Title != nil {
			title = *entry.Title
		}
		item := FilterPreviewItem{
			ID:                entry.ID,
			Title:             title,
			FeedTitle:         feed.Title,
			PublishedAt:       entry.PublishedAt,
			Actions:           effective,
			MatchedConditions: matchedConditions,
			Matched:           applies,
			InScope:           inScope,
		}
		if manual {
			result.Results = append(result.Results, item)
		}
		if !applies {
			continue
		}
		result.MatchedCount++
		if !isViewKind {
			if effective.AffectsMute() {
				result.MuteCount++
			}
			if effective.AffectsFold() {
				result.FoldCount++
			}
			if effective.MarkRead {
				result.MarkReadCount++
			}
			if effective.Star {
				result.StarCount++
			}
		}
		if len(result.Matched) < 50 {
			result.Matched = append(result.Matched, item)
		}
	}

	// AI 条件的预览口径：样本总数 / 判成（新判 + 缓存）/ 未判，原因分项照给界面。
	result.AISampleTotal = aiRun.sampleTotal()
	result.AIJudged = aiRun.judgedTotal()
	result.AINew = aiRun.newJudged
	result.AICached = aiRun.cacheHits
	result.AIUnjudged = aiRun.skippedTotal()
	result.AISkipReasons = aiRun.reasons()

	return result, nil
}

// normalizePreviewEntryIDs 清洗手动预览所选条目 id：保留顺序、去重、丢掉非法值。
func normalizePreviewEntryIDs(ids []int64) []int64 {
	if len(ids) == 0 {
		return nil
	}
	seen := make(map[int64]struct{}, len(ids))
	out := make([]int64, 0, len(ids))
	for _, id := range ids {
		if id <= 0 {
			continue
		}
		if _, dup := seen[id]; dup {
			continue
		}
		seen[id] = struct{}{}
		out = append(out, id)
	}
	return out
}

// ApplyToHistory 手动回溯：把规则链补跑到某条规则作用域内的历史条目上。
//
// 语义与增量执行一致 —— 按 position 顺序、首个命中即停；已经归命中的那条规则管的条目跳过
// （幂等，重复点不会重复计数）。上限 limit 取该作用域内最近的若干条，避免一次拖垮实例。
func (s *filterService) ApplyToHistory(ctx context.Context, filterID int64, limit int) (scanned int, applied int, err error) {
	rule, err := s.filters.GetByID(ctx, filterID)
	if err != nil {
		return 0, 0, ErrFilterNotFound
	}
	if limit <= 0 || limit > 2000 {
		limit = 500
	}

	all, err := s.filters.List(ctx)
	if err != nil {
		return 0, 0, err
	}
	candidates := make([]model.Filter, 0, len(all))
	for _, filter := range all {
		// 视图只筛条目、不执行动作：引擎完全跳过它
		if filter.Kind == model.FilterKindView {
			continue
		}
		if !filter.Enabled || len(filter.Conditions) == 0 && filter.Actions.IsEmpty() {
			continue
		}
		candidates = append(candidates, filter)
	}
	if len(candidates) == 0 {
		return 0, 0, nil
	}

	// 扫描范围 = 这条规则的作用域（分类 / 订阅 / 全部 / 内容类型视图），含已静音/已折叠条目（它们也要能被回溯修正）
	scope := repository.EntryListFilter{Limit: limit, IncludeMuted: true, IncludeFolded: true}
	if rule.ScopeType == model.FilterScopeView && len(scopeViewContentTypes(rule.ScopeView, s.plugins)) == 0 {
		// 内容类型视图无法解析（插件停用/卸载）：fail-closed，不扫任何条目
		return 0, 0, nil
	}
	applyScopeToEntryFilter(&scope, rule.ScopeType, rule.ScopeID, rule.ScopeIDs, rule.ScopeView, s.plugins)
	entries, err := s.entries.List(ctx, scope)
	if err != nil {
		return 0, 0, err
	}

	feedByID, folderNames, err := s.loadFeedContext(ctx)
	if err != nil {
		return 0, 0, err
	}

	now := time.Now()
	qualityMap := loadEntryQualityMap(ctx, s.quality, entries)
	stats := make(map[int64]int64, len(candidates))
	// AI 判定的额度整次运行共享；跳过与失败按规则分开记（原因要写回真正带 AI 条件的那条规则）
	budget := newAIJudgeBudget()
	runs := make(map[int64]*aiJudgeRun, len(candidates))
	for _, filter := range candidates {
		if filterHasAICondition(filter) {
			runs[filter.ID] = s.newAIJudgeRun(ctx, budget, false)
		}
	}

	for _, entry := range entries {
		feed, ok := feedByID[entry.FeedID]
		if !ok {
			continue
		}
		scanned++
		entryCtx := buildEntryContext(entry, feed, folderNames, qualityMap)
		for _, filter := range candidates {
			var judge AIVerdictFunc
			if run := runs[filter.ID]; run != nil {
				judge = run.verdict
			}
			if !scopeMatchesFilter(filter, feed, s.plugins) {
				continue
			}
			// 还没打分的条目：质量条件视为不命中，直接跳过该质量规则，避免 keepOnly 在无分时误静音。
			if filterHasQualityCondition(filter) && !entryCtx.QualityScored {
				continue
			}
			effective, applies := ResolveActions(MatchConditions(entryCtx, filter.Conditions, now, judge), filter.Actions)
			if !applies {
				continue
			}
			// 幂等：已经归这条规则管的条目不再重复写（重复点回溯不该重复计数）
			if entry.FilterID != nil && *entry.FilterID == filter.ID {
				break
			}
			if err := s.entries.ApplyFilterState(ctx, entry.ID, buildFilterState(effective, filter.ID)); err != nil {
				logger.Warn("apply filter state failed", "module", "service", "action", "apply", "resource", "filter", "result", "failed", "filter_id", filter.ID, "entry_id", entry.ID, "error", err)
				break
			}
			if err := s.filters.RecordMatch(ctx, model.FilterMatch{
				FilterID:  filter.ID,
				EntryID:   entry.ID,
				Actions:   effective,
				CreatedAt: now,
			}); err != nil {
				logger.Warn("record filter match failed", "module", "service", "action", "record", "resource", "filter", "result", "failed", "filter_id", filter.ID, "entry_id", entry.ID, "error", err)
			}
			s.dispatchWebhook(ctx, filter, feed, entry, effective, now)
			// 插件动作（55 批）：同样异步，没装/停用/失败写 last_error（推送就是 bark 插件的动作）
			s.dispatchPluginActions(ctx, filter, feed, entry, effective, now)
			s.dispatchNotifyProvider(ctx, feed, entry)
			stats[filter.ID]++
			applied++
			break
		}
	}

	if err := s.filters.BumpMatchStats(ctx, stats, now); err != nil {
		logger.Warn("bump filter stats failed", "module", "service", "action", "update", "resource", "filter", "result", "failed", "error", err)
	}
	// 这一轮回溯里参与过求值的规则（含被回溯的那条）都收到自己的 AI 判定情况：
	// 带 AI 条件的写回原因，判得成的清掉上一次的 AI 报错。
	for _, filter := range candidates {
		if run := runs[filter.ID]; run != nil {
			s.recordAIRunOutcome(ctx, filter, run)
		}
	}
	if applied > 0 {
		if err := s.filters.PruneMatches(ctx, filterMatchRetention); err != nil {
			logger.Warn("prune filter matches failed", "module", "service", "action", "prune", "resource", "filter", "result", "failed", "error", err)
		}
	}
	logger.Info("filter applied to history", "module", "service", "action", "apply", "resource", "filter", "result", "ok", "filter_id", filterID, "scanned", scanned, "applied", applied)
	return scanned, applied, nil
}

// ApplyToEntries 规则引擎的执行入口（在 saveEntries 之后、只对刚入库的新条目调用）。
func (s *filterService) ApplyToEntries(ctx context.Context, feed model.Feed, entries []model.Entry) (int, error) {
	if len(entries) == 0 {
		return 0, nil
	}

	all, err := s.filters.List(ctx)
	if err != nil {
		return 0, err
	}

	candidates := make([]model.Filter, 0, len(all))
	for _, filter := range all {
		// 视图只筛条目、不执行动作：引擎完全跳过它
		if filter.Kind == model.FilterKindView {
			continue
		}
		if !filter.Enabled || len(filter.Conditions) == 0 && filter.Actions.IsEmpty() {
			continue
		}
		// 入库阶段还没有质量分：含 ai_quality_* 条件的规则一律不执行，
		// 避免 keepOnly 把新条目全部静音、避免误发 webhook。打分完成后由 ReapplyQualityRules 补跑。
		if filterHasQualityCondition(filter) {
			continue
		}
		if !scopeMatchesFilter(filter, feed, s.plugins) {
			continue
		}
		candidates = append(candidates, filter)
	}
	if len(candidates) == 0 {
		return 0, nil
	}

	hashes := make([]string, 0, len(entries))
	for _, entry := range entries {
		if entry.Hash != "" {
			hashes = append(hashes, entry.Hash)
		}
	}
	idsByHash, err := s.entries.GetIDsByHashes(ctx, feed.ID, hashes)
	if err != nil {
		return 0, err
	}

	_, folderNames, err := s.loadFeedContext(ctx)
	if err != nil {
		return 0, err
	}

	now := time.Now()
	applied := 0
	qualityMap := loadEntryQualityMap(ctx, s.quality, entries)
	stats := make(map[int64]int64, len(candidates))
	// 入库路径同样：额度共享、原因按规则分开记
	budget := newAIJudgeBudget()
	runs := make(map[int64]*aiJudgeRun, len(candidates))
	for _, filter := range candidates {
		if filterHasAICondition(filter) {
			runs[filter.ID] = s.newAIJudgeRun(ctx, budget, false)
		}
	}

	for _, entry := range entries {
		entryID, ok := idsByHash[entry.Hash]
		if !ok {
			continue
		}
		entryCtx := buildEntryContext(entry, feed, folderNames, qualityMap)
		for _, filter := range candidates {
			var judge AIVerdictFunc
			if run := runs[filter.ID]; run != nil {
				judge = run.verdict
			}
			if !scopeMatchesFilter(filter, feed, s.plugins) {
				continue
			}
			effective, applies := ResolveActions(MatchConditions(entryCtx, filter.Conditions, now, judge), filter.Actions)
			if !applies {
				continue
			}
			if err := s.entries.ApplyFilterState(ctx, entryID, buildFilterState(effective, filter.ID)); err != nil {
				logger.Warn("apply filter state failed", "module", "service", "action", "apply", "resource", "filter", "result", "failed", "filter_id", filter.ID, "entry_id", entryID, "error", err)
				continue
			}
			if err := s.filters.RecordMatch(ctx, model.FilterMatch{
				FilterID:  filter.ID,
				EntryID:   entryID,
				Actions:   effective,
				CreatedAt: now,
			}); err != nil {
				logger.Warn("record filter match failed", "module", "service", "action", "record", "resource", "filter", "result", "failed", "filter_id", filter.ID, "entry_id", entryID, "error", err)
			}
			// webhook / 插件动作是「要出网」的动作：异步投递，结果写回规则的 last_error
			entry.ID = entryID
			PluginEventBusFn().Publish(plugin.EventFilterMatched, plugin.EventFilterMatchedPayload{
				Feed: sanitizeFeedForEvent(feed), Entry: entry, FilterID: filter.ID, Actions: sanitizeFilterActionsForEvent(effective),
			})
			s.dispatchWebhook(ctx, filter, feed, entry, effective, now)
			s.dispatchPluginActions(ctx, filter, feed, entry, effective, now)
			s.dispatchNotifyProvider(ctx, feed, entry)
			stats[filter.ID]++
			applied++
			// 首个命中即停：一条条目只由顺序最靠前的那条规则处理
			break
		}
	}

	if err := s.filters.BumpMatchStats(ctx, stats, now); err != nil {
		logger.Warn("bump filter stats failed", "module", "service", "action", "update", "resource", "filter", "result", "failed", "error", err)
	}
	// 把这一轮的 AI 判定情况写回带 AI 条件的规则（成功就清掉上一次的 AI 报错）
	for _, filter := range candidates {
		run := runs[filter.ID]
		if run == nil {
			continue
		}
		s.recordAIRunOutcome(ctx, filter, run)
	}
	if applied > 0 {
		if err := s.filters.PruneMatches(ctx, filterMatchRetention); err != nil {
			logger.Warn("prune filter matches failed", "module", "service", "action", "prune", "resource", "filter", "result", "failed", "error", err)
		}
		logger.Info("filter applied", "module", "service", "action", "apply", "resource", "filter", "result", "ok", "feed_id", feed.ID, "applied", applied)
	}
	return applied, nil
}

// ReapplyQualityRules 见接口注释。打分是异步的：入库时 ApplyToEntries 会跳过所有含 ai_quality_* 条件的规则
// （那时还没分，既不能命中、也不能被 keepOnly 退化成「全部静音」，更不能误发 webhook）。打分成功后回调这里，
// 对这批已打分条目把「含质量条件」的规则**完整执行一次**动作。
//
// 语义：
//   - 按 position 顺序、首个「生效」的质量规则决定这条条目，其余质量规则不再插手（与主引擎首个命中一致）。
//   - 动作用完整 ResolveActions：命中执行该规则全部动作（mute/markRead/star/translate/summarize/webhook/插件）；
//     不命中 + keepOnly 退化为静音（保持 keepOnly 原语义）。入库阶段已跳过质量规则，这里是首次执行，不会重复。
//   - 幂等用「entryID+ruleID 已命中集合」判定：重复调用返回 applied=0，且不再重发 webhook / 插件动作。
func (s *filterService) ReapplyQualityRules(ctx context.Context, entryIDs []int64) (int, error) {
	if len(entryIDs) == 0 || s.quality == nil {
		return 0, nil
	}
	all, err := s.filters.List(ctx)
	if err != nil {
		return 0, err
	}
	candidates := make([]model.Filter, 0, len(all))
	for _, filter := range all {
		if filter.Kind == model.FilterKindView {
			continue
		}
		if !filter.Enabled || (len(filter.Conditions) == 0 && filter.Actions.IsEmpty()) {
			continue
		}
		if !filterHasQualityCondition(filter) {
			continue
		}
		candidates = append(candidates, filter)
	}
	if len(candidates) == 0 {
		return 0, nil
	}

	feedByID, folderNames, err := s.loadFeedContext(ctx)
	if err != nil {
		return 0, err
	}

	entries := make([]model.Entry, 0, len(entryIDs))
	seen := make(map[int64]struct{}, len(entryIDs))
	for _, id := range entryIDs {
		if id <= 0 {
			continue
		}
		if _, ok := seen[id]; ok {
			continue
		}
		seen[id] = struct{}{}
		entry, getErr := s.entries.GetByID(ctx, id)
		if getErr != nil {
			logger.Warn("reapply quality load entry failed", "module", "service", "action", "load", "resource", "entry", "result", "failed", "entry_id", id, "error", getErr)
			continue
		}
		entries = append(entries, entry)
	}
	if len(entries) == 0 {
		return 0, nil
	}

	now := time.Now()
	qualityMap := loadEntryQualityMap(ctx, s.quality, entries)
	stats := make(map[int64]int64, len(candidates))
	applied := 0

	// 本次补跑前已记录过的命中（entryID+ruleID）：用于幂等，重复调用不再触发 webhook / 插件。
	alreadyMatched := make(map[int64]map[int64]struct{}, len(candidates))
	for _, filter := range candidates {
		records, listErr := s.filters.ListMatchedEntryIDs(ctx, filter.ID, 20000)
		if listErr != nil {
			logger.Warn("reapply quality load matches failed", "module", "service", "action", "load", "resource", "filter", "result", "failed", "filter_id", filter.ID, "error", listErr)
			continue
		}
		set := make(map[int64]struct{}, len(records))
		for _, record := range records {
			set[record.EntryID] = struct{}{}
		}
		alreadyMatched[filter.ID] = set
	}

	for _, entry := range entries {
		feed, ok := feedByID[entry.FeedID]
		if !ok {
			continue
		}
		entryCtx := buildEntryContext(entry, feed, folderNames, qualityMap)
		for _, filter := range candidates {
			if !scopeMatchesFilter(filter, feed, s.plugins) {
				continue
			}
			// 完整 ResolveActions：命中执行该规则全部动作（含 webhook / 插件，入库阶段已跳过，这里是首次执行）；
			// 不命中 + keepOnly 退化为静音（保持 keepOnly 原语义）。
			effective, applies := ResolveActions(MatchConditions(entryCtx, filter.Conditions, now, nil), filter.Actions)
			if !applies {
				continue
			}
			// 幂等：这条 entry 已归这条质量规则处理过，直接跳过，避免 webhook / 插件重复外发。
			if set := alreadyMatched[filter.ID]; set != nil {
				if _, done := set[entry.ID]; done {
					break
				}
			}
			if applyErr := s.entries.ApplyFilterState(ctx, entry.ID, buildFilterState(effective, filter.ID)); applyErr != nil {
				logger.Warn("reapply quality apply state failed", "module", "service", "action", "apply", "resource", "filter", "result", "failed", "filter_id", filter.ID, "entry_id", entry.ID, "error", applyErr)
				break
			}
			if recErr := s.filters.RecordMatch(ctx, model.FilterMatch{
				FilterID:  filter.ID,
				EntryID:   entry.ID,
				Actions:   effective,
				CreatedAt: now,
			}); recErr != nil {
				logger.Warn("reapply quality record match failed", "module", "service", "action", "record", "resource", "filter", "result", "failed", "filter_id", filter.ID, "entry_id", entry.ID, "error", recErr)
			}
			s.dispatchWebhook(ctx, filter, feed, entry, effective, now)
			s.dispatchPluginActions(ctx, filter, feed, entry, effective, now)
			s.dispatchNotifyProvider(ctx, feed, entry)
			stats[filter.ID]++
			applied++
			if set := alreadyMatched[filter.ID]; set != nil {
				set[entry.ID] = struct{}{}
			}
			break
		}
	}

	if len(stats) > 0 {
		if bumpErr := s.filters.BumpMatchStats(ctx, stats, now); bumpErr != nil {
			logger.Warn("reapply quality bump stats failed", "module", "service", "action", "update", "resource", "filter", "result", "failed", "error", bumpErr)
		}
	}
	if applied > 0 {
		if pruneErr := s.filters.PruneMatches(ctx, filterMatchRetention); pruneErr != nil {
			logger.Warn("reapply quality prune matches failed", "module", "service", "action", "prune", "resource", "filter", "result", "failed", "error", pruneErr)
		}
		logger.Info("filter quality rules reapplied", "module", "service", "action", "reapply", "resource", "filter", "result", "ok", "applied", applied)
	}
	return applied, nil
}

// Revert 撤销某条规则写入的标记（只影响「当前仍归这条规则」的条目）。
func (s *filterService) Revert(ctx context.Context, filterID int64) (int64, error) {
	return s.RevertSelected(ctx, filterID, nil, false)
}

// RevertImpact 见接口注释。
func (s *filterService) RevertImpact(ctx context.Context, filterID int64, limit int) ([]repository.RevertImpactEntry, error) {
	return s.filters.ListRevertImpact(ctx, filterID, limit)
}

// RevertSelected 见接口注释。
//
// 与原来的整体撤销相比只多两件事：① 只处理勾选的条目（空 = 全部，老行为不变）；
// ② includeStarred 时把「规则当初加的星」摘掉 —— ResetFilterState 只清 muted/filter_id/read，
// 不碰 starred（星标是用户自己的标记，默认不该被规则撤销带走）。
func (s *filterService) RevertSelected(ctx context.Context, filterID int64, entryIDs []int64, includeStarred bool) (int64, error) {
	matched, err := s.filters.ListMatchedEntryIDs(ctx, filterID, 20000)
	if err != nil {
		return 0, err
	}
	if len(entryIDs) > 0 {
		keep := make(map[int64]struct{}, len(entryIDs))
		for _, id := range entryIDs {
			keep[id] = struct{}{}
		}
		filtered := make([]repository.MatchedEntry, 0, len(entryIDs))
		for _, item := range matched {
			if _, ok := keep[item.EntryID]; ok {
				filtered = append(filtered, item)
			}
		}
		matched = filtered
	}
	if len(matched) == 0 {
		return 0, nil
	}

	restoreUnread := make([]int64, 0, len(matched))
	keepRead := make([]int64, 0, len(matched))
	for _, item := range matched {
		// 规则当初把条目标成已读/静音 → 撤销时要退回未读；只加星之类的不动已读位
		if item.Actions.AffectsMute() || item.Actions.AffectsFold() || item.Actions.MarkRead {
			restoreUnread = append(restoreUnread, item.EntryID)
			continue
		}
		keepRead = append(keepRead, item.EntryID)
	}

	var reverted int64
	var unstarred int
	if len(restoreUnread) > 0 {
		count, err := s.entries.ResetFilterState(ctx, restoreUnread, true)
		if err != nil {
			return reverted, err
		}
		reverted += count
	}
	if len(keepRead) > 0 {
		count, err := s.entries.ResetFilterState(ctx, keepRead, false)
		if err != nil {
			return reverted, err
		}
		reverted += count
	}

	if includeStarred {
		// 只摘「规则当初加过的星」：动作里带 unstar 的（或用户明确要撤的）才动，
		// 用户自己另外点的星不动 —— 撤销规则 ≠ 收回我的星标。
		for _, item := range matched {
			if !item.Actions.Star {
				continue
			}
			if err := s.entries.UpdateStarredStatus(ctx, item.EntryID, false); err != nil {
				logger.Warn("revert unstar failed", "module", "service", "action", "revert", "resource", "entry", "result", "failed", "entry_id", item.EntryID, "error", err)
				continue
			}
			unstarred++
		}
	}

	logger.Info("filter reverted", "module", "service", "action", "revert", "resource", "filter", "result", "ok", "filter_id", filterID, "reverted", reverted, "unstarred", unstarred)
	return reverted, nil
}

func (s *filterService) ListMatches(ctx context.Context, filterID int64, limit int) ([]model.FilterMatch, error) {
	return s.filters.ListMatches(ctx, filterID, limit)
}

// loadFeedContext 取订阅元数据与分类名（条件里要用 feed 标题/类型/分类名）。
func (s *filterService) loadFeedContext(ctx context.Context) (map[int64]model.Feed, map[int64]string, error) {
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

// —— 纯函数部分（可单测） ——

// MatchConditions 求值条件链：条件之间按各自的 logic（and/or）折叠，空条件视为命中。
// ai 为 nil 时 AI 条件一律不命中（AI 条件判不成就不猜）。
func MatchConditions(entry EntryContext, conditions []model.FilterCondition, now time.Time, ai AIVerdictFunc) bool {
	matched, _ := evaluateConditions(entry, conditions, now, ai)
	return matched
}

// evaluateConditions 与 MatchConditions 同一套逻辑，额外带回「命中的条件」列表（预览逐条展示命中原因）。
func evaluateConditions(entry EntryContext, conditions []model.FilterCondition, now time.Time, ai AIVerdictFunc) (bool, []model.FilterCondition) {
	if len(conditions) == 0 {
		return true, nil
	}
	// 47-4：纯文本命中的备忘（按这次调用建一份，见 filter_text.go）
	plain := &plainTextCache{}
	result := false
	matchedConditions := make([]model.FilterCondition, 0, len(conditions))
	for index, condition := range conditions {
		value := evaluateCondition(entry, plain, condition, now, ai)
		if value {
			matchedConditions = append(matchedConditions, condition)
		}
		if index == 0 || condition.Logic == "" || condition.Logic == "and" {
			if index == 0 {
				result = value
			} else {
				result = result && value
			}
			continue
		}
		if condition.Logic == "or" {
			result = result || value
			continue
		}
		result = result && value
	}
	return result, matchedConditions
}

// ResolveActions 给出这条规则对当前条目的「实际动作」，以及是否真的生效。
// keepOnly（只保留匹配）在不命中时退化为静音 —— 这是它唯一的分支。
func ResolveActions(matched bool, actions model.FilterActions) (model.FilterActions, bool) {
	if matched {
		effective := actions
		effective.KeepOnly = false
		if effective.IsEmpty() {
			return model.FilterActions{}, false
		}
		return effective, true
	}
	if actions.KeepOnly {
		return model.FilterActions{Mute: true}, true
	}
	return model.FilterActions{}, false
}

func evaluateCondition(entry EntryContext, plain *plainTextCache, condition model.FilterCondition, now time.Time, ai AIVerdictFunc) bool {
	var matched bool
	switch condition.Field {
	case model.FilterFieldTitle:
		matched = matchText(entry.Title, func() string { return plain.titleOf(entry.Title) }, condition)
	case model.FilterFieldContent:
		matched = matchText(entry.Content, func() string { return plain.contentOf(entry.Content) }, condition)
	case model.FilterFieldAuthor:
		matched = matchText(entry.Author, func() string { return plain.authorOf(entry.Author) }, condition)
	case model.FilterFieldURL:
		matched = matchText(entry.URL, nil, condition)
	case model.FilterFieldFeedTitle:
		matched = matchText(entry.FeedTitle, nil, condition)
	case model.FilterFieldFeedURL:
		matched = matchText(entry.FeedURL, nil, condition)
	case model.FilterFieldFeedType:
		matched = matchText(entry.FeedType, nil, condition)
	case model.FilterFieldFolder:
		matched = matchText(entry.FolderName, nil, condition)
	case model.FilterFieldPublishedAt:
		matched = matchDate(entry.PublishedAt, condition, now)
	case model.FilterFieldHasThumbnail:
		matched = matchBool(entry.HasThumbnail, condition)
	case model.FilterFieldIsRead:
		matched = matchBool(entry.Read, condition)
	case model.FilterFieldIsStarred:
		matched = matchBool(entry.Starred, condition)
	case model.FilterFieldAIRelevance:
		matched = matchAIRelevance(entry, condition, ai)
	case model.FilterFieldIntent:
		matched = matchIntent(entry, condition, ai)
	case model.FilterFieldAIQualityScore:
		matched = matchQualityScore(entry, condition)
	case model.FilterFieldAICategory:
		matched = matchAICategory(entry, condition)
	case model.FilterFieldAIIsAd:
		matched = matchQualityBool(entry.QualityScored, entry.AIIsAd, condition)
	case model.FilterFieldAIIsClickbait:
		matched = matchQualityBool(entry.QualityScored, entry.AIIsClickbait, condition)
	default:
		matched = false
	}
	if condition.Negate {
		// 质量类条件对「未打分」条目视为无法判定：即便取反也不能把它变成命中，
		// 否则「非高质量」规则会把所有还没打分的文章都吞进来。语义与「未打分视为不匹配」保持一致。
		if isQualityConditionField(condition.Field) && !entry.QualityScored {
			return false
		}
		return !matched
	}
	return matched
}

// isQualityConditionField 判断是否质量类字段（这些字段的数据来源是 entry_ai_quality，未打分时无法判定）。
func isQualityConditionField(field string) bool {
	switch field {
	case model.FilterFieldAIQualityScore, model.FilterFieldAICategory, model.FilterFieldAIIsAd, model.FilterFieldAIIsClickbait:
		return true
	default:
		return false
	}
}

// matchAIRelevance AI 条件：把 value 当作主题描述交给注入的判定函数。
// 判定没做成（ok=false）按「不命中」处理 —— 原因由调用方记录到规则的 last_error，不在这里造噪音。
func matchAIRelevance(entry EntryContext, condition model.FilterCondition, ai AIVerdictFunc) bool {
	question := strings.TrimSpace(condition.Value)
	if question == "" || ai == nil {
		return false
	}
	verdict, ok := ai(entry, model.FilterFieldAIRelevance, question)
	if !ok {
		return false
	}
	return verdict
}

// matchIntent 意图条件：把 value 当作意图句交给注入的判定函数（与 relevance 同一套成本护栏/缓存机制）。
func matchIntent(entry EntryContext, condition model.FilterCondition, ai AIVerdictFunc) bool {
	intentText := strings.TrimSpace(condition.Value)
	if intentText == "" || ai == nil {
		return false
	}
	verdict, ok := ai(entry, model.FilterFieldIntent, intentText)
	if !ok {
		return false
	}
	return verdict
}

// matchQualityScore AI 质量分条件：未打分 → 不匹配；按数值比较操作符（gt/gte/lt/lte/eq）比较。
func matchQualityScore(entry EntryContext, condition model.FilterCondition) bool {
	if !entry.QualityScored {
		return false
	}
	want, err := strconv.Atoi(strings.TrimSpace(condition.Value))
	if err != nil {
		return false
	}
	switch condition.Operator {
	case model.FilterOpGreaterThan:
		return entry.QualityScore > want
	case model.FilterOpGreaterThanOrEqual:
		return entry.QualityScore >= want
	case model.FilterOpLessThan:
		return entry.QualityScore < want
	case model.FilterOpLessThanOrEqual:
		return entry.QualityScore <= want
	case model.FilterOpEqual:
		return entry.QualityScore == want
	default:
		return false
	}
}

// matchAICategory 分类条件：未打分 → 不匹配；分类是字符串，复用文本匹配（exact/contains/regex）。
func matchAICategory(entry EntryContext, condition model.FilterCondition) bool {
	if !entry.QualityScored {
		return false
	}
	return matchText(entry.AICategory, nil, condition)
}

// matchQualityBool 广告/标题党布尔条件：未打分 → 不匹配；已打分再看布尔值是否等于条件。
func matchQualityBool(scored bool, value bool, condition model.FilterCondition) bool {
	if !scored {
		return false
	}
	return matchBool(value, condition)
}

// matchText 文本类条件的求值。
//
// `plain` = 「去标签纯文本」的惰性取值（nil 表示这个字段本来就是纯文本，不用再比一次）。
// 47-4（用户 2026-10-12）：原始值没命中时再拿纯文本比一次，任一命中即算 ——
// 带空格 / 跨标签的写法（`🥰 #机场 #推广`）这才可能命中；旧规则行为不变。
func matchText(value string, plain func() string, condition model.FilterCondition) bool {
	// 「为空 / 非空」仍只看原始值（改判据会让既有规则悄悄换语义）
	switch condition.Operator {
	case model.FilterOpIsEmpty:
		return strings.TrimSpace(value) == ""
	case model.FilterOpIsNotEmpty:
		return strings.TrimSpace(value) != ""
	}

	if textMatches(value, condition) {
		return true
	}
	if plain == nil {
		return false
	}
	text := plain()
	if text == "" || text == value {
		return false
	}
	// 纯文本这一路按「压掉空白」的形态比：源里多一个空格、标签之间夹了换行或 `&nbsp;`
	// 都还能命中（条件值同样压一遍，两边口径一致）
	return textMatchesAliased(text, condition)
}

// textMatchesAliased 与 textMatches 同义，只是先把「比对双方」的空白压成单空格
// （纯文本那一路专用；正则本身不动）。
func textMatchesAliased(value string, condition model.FilterCondition) bool {
	if condition.Operator == model.FilterOpRegex {
		return textMatches(value, condition)
	}
	trimmed := condition
	trimmed.Value = collapseSpace(condition.Value)
	return textMatches(collapseSpace(value), trimmed)
}

func textMatches(value string, condition model.FilterCondition) bool {
	switch condition.Operator {
	case model.FilterOpRegex:
		pattern, err := regexp.Compile(condition.Value)
		if err != nil {
			return false
		}
		return pattern.MatchString(value)
	case model.FilterOpExact:
		return strings.EqualFold(strings.TrimSpace(value), strings.TrimSpace(condition.Value))
	default: // contains
		return strings.Contains(strings.ToLower(value), strings.ToLower(condition.Value))
	}
}

func matchDate(published *time.Time, condition model.FilterCondition, now time.Time) bool {
	if published == nil {
		return false
	}
	value := published.UTC()
	switch condition.Operator {
	case model.FilterOpIsFuture:
		return value.After(now)
	case model.FilterOpBefore:
		reference, ok := parseDateValue(condition.Value)
		return ok && value.Before(reference)
	case model.FilterOpAfter:
		reference, ok := parseDateValue(condition.Value)
		return ok && value.After(reference)
	case model.FilterOpOlderThan:
		duration, ok := parseDurationValue(condition.Value)
		return ok && now.Sub(value) > duration
	default:
		return false
	}
}

func matchBool(value bool, condition model.FilterCondition) bool {
	expected, ok := parseBoolValue(condition.Value)
	if !ok {
		return false
	}
	return value == expected
}

func parseBoolValue(raw string) (bool, bool) {
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case "true", "1", "yes", "on", "是":
		return true, true
	case "false", "0", "no", "off", "否":
		return false, true
	default:
		return false, false
	}
}

func parseDateValue(raw string) (time.Time, bool) {
	value := strings.TrimSpace(raw)
	if value == "" {
		return time.Time{}, false
	}
	for _, layout := range []string{"2006-01-02", time.RFC3339, "2006-01"} {
		if parsed, err := time.Parse(layout, value); err == nil {
			return parsed.UTC(), true
		}
	}
	return time.Time{}, false
}

// parseDurationValue 支持 30d / 12h / 90m 这类写法（d 按 24 小时折算）。
func parseDurationValue(raw string) (time.Duration, bool) {
	value := strings.ToLower(strings.TrimSpace(raw))
	if value == "" {
		return 0, false
	}
	if strings.HasSuffix(value, "d") {
		days, err := time.ParseDuration(strings.TrimSuffix(value, "d") + "h")
		if err != nil {
			return 0, false
		}
		return days * 24, true
	}
	duration, err := time.ParseDuration(value)
	if err != nil {
		return 0, false
	}
	return duration, true
}

// loadEntryQualityMap 批量取条目的质量打分记录（entry_ai_quality），供质量类过滤字段求值。
// 未打分的条目不在返回 map 里 —— 调用方据此把 QualityScored 置为 false。
// repo 为 nil 时返回 nil（质量类条件按未打分处理）。
func loadEntryQualityMap(ctx context.Context, repo repository.EntryAIQualityRepository, entries []model.Entry) map[int64]model.EntryAIQuality {
	if repo == nil || len(entries) == 0 {
		return nil
	}
	ids := make([]int64, 0, len(entries))
	seen := make(map[int64]struct{}, len(entries))
	for _, entry := range entries {
		if entry.ID <= 0 {
			continue
		}
		if _, ok := seen[entry.ID]; ok {
			continue
		}
		seen[entry.ID] = struct{}{}
		ids = append(ids, entry.ID)
	}
	if len(ids) == 0 {
		return nil
	}
	// GetBatch 内部有 200 条硬上限（多出的静默丢弃）。视图候选可达 1000/5000、回溯 2000/500，
	// 一次全传会把第 200 条之后的质量记录漏掉且无任何报错 —— 这里按 ≤200 分批再合并，保证全命中。
	const qualityBatchSize = 200
	result := make(map[int64]model.EntryAIQuality, len(ids))
	for start := 0; start < len(ids); start += qualityBatchSize {
		end := start + qualityBatchSize
		if end > len(ids) {
			end = len(ids)
		}
		batch, err := repo.GetBatch(ctx, ids[start:end])
		if err != nil {
			logger.Warn("load entry quality for filter failed", "module", "service", "action", "load", "resource", "ai_quality", "result", "failed", "error", err)
			return nil
		}
		for id, q := range batch {
			result[id] = q
		}
	}
	return result
}

// buildEntryContext 把条目 + 订阅元数据摊平成求值上下文。
// quality 为本次批量取到的质量记录（可为 nil）；匹配到的条目会把质量字段填进上下文。
func buildEntryContext(entry model.Entry, feed model.Feed, folderNames map[int64]string, quality map[int64]model.EntryAIQuality) EntryContext {
	context := EntryContext{
		ID:        entry.ID,
		FeedTitle: feed.Title,
		FeedURL:   feed.URL,
		FeedType:  feed.Type,
		Read:      entry.Read,
		Starred:   entry.Starred,
	}
	if entry.Title != nil {
		context.Title = *entry.Title
	}
	if entry.Content != nil {
		context.Content = *entry.Content
	}
	if entry.Author != nil {
		context.Author = *entry.Author
	}
	if entry.URL != nil {
		context.URL = *entry.URL
	}
	context.PublishedAt = entry.PublishedAt
	context.HasThumbnail = entry.ThumbnailURL != nil && *entry.ThumbnailURL != ""
	if feed.FolderID != nil {
		context.FolderName = folderNames[*feed.FolderID]
	}
	if q, ok := quality[entry.ID]; ok {
		context.QualityScored = true
		context.QualityScore = q.Quality
		context.AICategory = q.Category
		context.AIIsAd = q.IsAd
		context.AIIsClickbait = q.IsClickbait
	}
	return context
}

// buildFilterState 把动作翻成要写到 entries 上的标记。
func buildFilterState(actions model.FilterActions, filterID int64) repository.EntryFilterState {
	state := repository.EntryFilterState{FilterID: filterID, Folded: actions.Fold}

	switch {
	case actions.Unmute:
		state.Muted = false
	case actions.AffectsMute():
		state.Muted = true
	}

	switch {
	case actions.MarkRead:
		value := true
		state.Read = &value
	case actions.MarkUnread:
		value := false
		state.Read = &value
	case state.Muted || state.Folded:
		// 静音/折叠的语义：入库即已读（不进未读计数，但可在「已静音」/「查看折叠」里回看）
		value := true
		state.Read = &value
	case actions.Unmute:
		// 取消静音：让内容重新回到未读流里
		value := false
		state.Read = &value
	}

	switch {
	case actions.Star:
		value := true
		state.Starred = &value
	case actions.Unstar:
		value := false
		state.Starred = &value
	}

	// translate / summarize：只打「打开时自动翻译 / 自动摘要」的条目标记，此刻不花 AI token
	if actions.Translate {
		value := true
		state.AutoTranslate = &value
	}
	if actions.Summarize {
		value := true
		state.AutoSummary = &value
	}

	return state
}

// hasQualityCondition 这条规则里有没有 AI 质量条件（决定打分后要不要补跑它）。
func hasQualityCondition(conditions []model.FilterCondition) bool {
	for _, condition := range conditions {
		switch condition.Field {
		case model.FilterFieldAIQualityScore, model.FilterFieldAICategory,
			model.FilterFieldAIIsAd, model.FilterFieldAIIsClickbait:
			return true
		}
	}
	return false
}

// HasAIConditionForTest 暴露 hasAICondition 给黑盒测试（与 MatchConditions 同口径）。
func HasAIConditionForTest(conditions []model.FilterCondition) bool {
	return hasAICondition(conditions)
}

// hasAICondition 这条规则里有没有 AI 条件（决定要不要把 AI 判定结果写回它）。
func hasAICondition(conditions []model.FilterCondition) bool {
	for _, condition := range conditions {
		if condition.Field == model.FilterFieldAIRelevance || condition.Field == model.FilterFieldIntent {
			return true
		}
	}
	return false
}

// recordAIRunOutcome 把这一轮 AI 判定的情况写回规则：
// 有因没判成（未配置 / 调用失败 / 正文过短 / 到上限）就记下原因，全判成了就清掉上一次的 AI 报错。
func (s *filterService) recordAIRunOutcome(ctx context.Context, filter model.Filter, run *aiJudgeRun) {
	if run == nil {
		return
	}
	if message := run.message(); message != "" {
		if err := s.filters.SetLastError(ctx, filter.ID, aiErrorPrefix+message, time.Now()); err != nil {
			logger.Warn("set filter ai error failed", "module", "service", "action", "update", "resource", "filter", "result", "failed", "filter_id", filter.ID, "error", err)
		}
		return
	}
	if filter.LastError != nil && strings.HasPrefix(*filter.LastError, aiErrorPrefix) {
		if err := s.filters.ClearLastError(ctx, filter.ID); err != nil {
			logger.Warn("clear filter ai error failed", "module", "service", "action", "update", "resource", "filter", "result", "failed", "filter_id", filter.ID, "error", err)
		}
	}
}

// dispatchWebhook 把一次命中投递给规则配的地址：异步发出、不拖慢入库。
// 成功会清掉上一次的 webhook 报错；失败把原因写回规则的 last_error（规则表上直接看得到）。
func (s *filterService) dispatchWebhook(ctx context.Context, filter model.Filter, feed model.Feed, entry model.Entry, actions model.FilterActions, at time.Time) {
	if !actions.Webhook {
		return
	}
	target := strings.TrimSpace(actions.WebhookURL)
	if target == "" {
		s.markWebhookFailure(ctx, filter, "规则没有填 webhook 地址", at)
		return
	}
	if s.webhook == nil {
		s.markWebhookFailure(ctx, filter, "服务未启用 webhook 发送器", at)
		return
	}

	payload, err := json.Marshal(FilterWebhookPayload{
		Event:     "filter.matched",
		Filter:    newWebhookRule(filter),
		Entry:     newWebhookEntry(entry, feed),
		Actions:   actions,
		MatchedAt: at.UTC().Format(time.RFC3339),
	})
	if err != nil {
		s.markWebhookFailure(ctx, filter, "构造报文失败："+err.Error(), at)
		return
	}

	// 响应一返回 ctx 就被取消，所以后台投递要脱离它（配合超时自己管生命周期）
	sendCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), filterWebhookTimeout)
	go func() {
		defer cancel()
		status, sendErr := s.webhook.Send(sendCtx, target, payload)
		if sendErr != nil {
			s.markWebhookFailure(sendCtx, filter, fmt.Sprintf("%s（HTTP %d，目标 %s）", sendErr.Error(), status, network.ExtractHost(target)), time.Now())
			return
		}
		s.clearWebhookFailure(sendCtx, filter)
	}()
}

func (s *filterService) markWebhookFailure(ctx context.Context, filter model.Filter, reason string, at time.Time) {
	if err := s.filters.SetLastError(ctx, filter.ID, webhookErrorPrefix+reason, at); err != nil {
		logger.Warn("set filter webhook error failed", "module", "service", "action", "update", "resource", "filter", "result", "failed", "filter_id", filter.ID, "error", err)
	}
	logger.Warn("filter webhook delivery failed", "module", "service", "action", "webhook", "resource", "filter", "result", "failed", "filter_id", filter.ID, "reason", reason)
}

// filterPluginActionTimeout 插件动作执行超时（与 webhook/推送同档 10s）。
const filterPluginActionTimeout = 10 * time.Second

// dispatchPluginActions 把命中派给规则引用的插件动作（55 批）。
// 与 webhook 同口径：异步执行不拖慢入库；插件没装 / 已停用 / 执行失败都写进规则 last_error，
// 成功一次清掉自己上次留的原因。registry 为 nil（没接插件）时静默跳过。
func (s *filterService) dispatchPluginActions(ctx context.Context, filter model.Filter, feed model.Feed, entry model.Entry, actions model.FilterActions, at time.Time) {
	if s.plugins == nil {
		return
	}
	for _, ref := range actions.PluginActions {
		action, ok := s.plugins.LookupAction(ref.Plugin, ref.Action)
		if !ok {
			s.markPluginFailure(ctx, filter, fmt.Sprintf("插件 %s 未安装（或没有动作 %s）", ref.Plugin, ref.Action), at)
			continue
		}
		if !s.plugins.Enabled(ref.Plugin) {
			s.markPluginFailure(ctx, filter, fmt.Sprintf("插件 %s 已停用", ref.Plugin), at)
			continue
		}
		// 响应一返回 ctx 就被取消，后台执行要脱离它（与 webhook 同一套理由）
		runCtx, cancel := context.WithTimeout(context.WithoutCancel(ctx), filterPluginActionTimeout)
		go func(ref model.PluginActionRef, action plugin.Action) {
			defer cancel()
			if err := action.Execute(runCtx, plugin.ActionRequest{
				Filter: filter, Feed: feed, Entry: entry, Config: ref.Config,
			}); err != nil {
				s.markPluginFailure(runCtx, filter, fmt.Sprintf("插件 %s 的 %s：%s", ref.Plugin, ref.Action, err.Error()), time.Now())
				return
			}
			s.clearPluginFailure(runCtx, filter)
		}(ref, action)
	}
}

// dispatchNotifyProvider 把命中条目转发给选中的 notify Provider（异步、隔离）。
// 未选中 / 失败只记日志，不影响既有 webhook 与插件动作路径（零回归）。
func (s *filterService) dispatchNotifyProvider(ctx context.Context, feed model.Feed, entry model.Entry) {
	title := ""
	if entry.Title != nil {
		title = strings.TrimSpace(*entry.Title)
	}
	body := feed.Title
	if entry.URL != nil && strings.TrimSpace(*entry.URL) != "" {
		body = strings.TrimSpace(body + " " + *entry.URL)
	}
	go func() {
		notifyWithProvider(context.WithoutCancel(ctx), title, body, entry.ID)
	}()
}

func (s *filterService) markPluginFailure(ctx context.Context, filter model.Filter, reason string, at time.Time) {
	if err := s.filters.SetLastError(ctx, filter.ID, pluginErrorPrefix+reason, at); err != nil {
		logger.Warn("set filter plugin error failed", "module", "service", "action", "update", "resource", "filter", "result", "failed", "filter_id", filter.ID, "error", err)
	}
	logger.Warn("filter plugin action failed", "module", "service", "action", "plugin", "resource", "filter", "result", "failed", "filter_id", filter.ID, "reason", reason)
}

// clearPluginFailure 只清「上一次是插件动作报的错」，不碰 AI / webhook / 推送留下的原因。
func (s *filterService) clearPluginFailure(ctx context.Context, filter model.Filter) {
	if filter.LastError == nil || !strings.HasPrefix(*filter.LastError, pluginErrorPrefix) {
		return
	}
	if err := s.filters.ClearLastError(ctx, filter.ID); err != nil {
		logger.Warn("clear filter plugin error failed", "module", "service", "action", "update", "resource", "filter", "result", "failed", "filter_id", filter.ID, "error", err)
	}
}

// clearWebhookFailure 只清掉「上一次是 webhook 报的错」，不碰 AI 判定留下的原因。
func (s *filterService) clearWebhookFailure(ctx context.Context, filter model.Filter) {
	if filter.LastError == nil || !strings.HasPrefix(*filter.LastError, webhookErrorPrefix) {
		return
	}
	if err := s.filters.ClearLastError(ctx, filter.ID); err != nil {
		logger.Warn("clear filter webhook error failed", "module", "service", "action", "update", "resource", "filter", "result", "failed", "filter_id", filter.ID, "error", err)
	}
}

func newWebhookRule(filter model.Filter) FilterWebhookRule {
	rule := FilterWebhookRule{
		ID:        strconv.FormatInt(filter.ID, 10),
		Name:      filter.Name,
		ScopeType: filter.ScopeType,
	}
	if filter.ScopeID != nil {
		rule.ScopeID = strconv.FormatInt(*filter.ScopeID, 10)
	}
	return rule
}

func newWebhookEntry(entry model.Entry, feed model.Feed) FilterWebhookEntry {
	payload := FilterWebhookEntry{
		ID:        strconv.FormatInt(entry.ID, 10),
		FeedID:    strconv.FormatInt(feed.ID, 10),
		FeedTitle: feed.Title,
	}
	if entry.Title != nil {
		payload.Title = *entry.Title
	}
	if entry.URL != nil {
		payload.URL = *entry.URL
	}
	if entry.Author != nil {
		payload.Author = *entry.Author
	}
	if entry.PublishedAt != nil {
		payload.PublishedAt = entry.PublishedAt.UTC().Format(time.RFC3339)
	}
	return payload
}

// scopeListFilter 预览时按作用范围取最近 N 条（包含已静音条目，便于看清规则全貌）。
// viewCountScanLimit 数视图命中数时最多扫多少条候选（与列表的 viewScanLimit 同理，防一次拖垮实例）。
// 超过这个数时角标显示的是「至少这么多」，不是精确值 —— 本机库（几千条）远在上面。
const viewCountScanLimit = 5000

func scopeListFilter(params FilterWriteParams, limit int, registry *plugin.Registry) repository.EntryListFilter {
	// ContentTruncate 显式 0 = 全文：data-perf 实测 content 超 2000 字符的条目占 18.3%（487/2667），
	// 截断会漏判（buildEntryContext 用 content 全文求值）；readable_content 在 List 里本就不选（NULL 占位），无需动。
	filter := repository.EntryListFilter{Limit: limit, IncludeMuted: true, IncludeFolded: true, ContentTruncate: 0}
	applyScopeToEntryFilter(&filter, params.ScopeType, params.ScopeID, params.ScopeIDs, params.ScopeView, registry)
	return filter
}

// applyScopeToEntryFilter 把作用范围翻译成仓储列表过滤条件（feed / folder / all / 内容类型视图）。
// 内容类型视图解析为 f.type IN (...)；解析不到时留空（上层会按 fail-closed 处理或逐条 scopeMatches 兜底）。
func applyScopeToEntryFilter(filter *repository.EntryListFilter, scopeType string, scopeID *int64, scopeIDs []int64, scopeView string, registry *plugin.Registry) {
	switch scopeType {
	case model.FilterScopeFeed:
		if len(scopeIDs) > 0 {
			filter.FeedIDs = scopeIDs
		} else {
			filter.FeedID = scopeID
		}
	case model.FilterScopeFolder:
		if len(scopeIDs) > 0 {
			filter.FolderIDs = scopeIDs
		} else {
			filter.FolderID = scopeID
		}
	case model.FilterScopeView:
		if types := scopeViewContentTypes(scopeView, registry); len(types) > 0 {
			filter.ContentTypes = types
		}
	}
}

// ValidateFilterParams 校验规则入参（Handler 与 Service 共用）：含名称。
func ValidateFilterParams(params FilterWriteParams) error {
	if strings.TrimSpace(params.Name) == "" {
		return ErrInvalidFilter
	}
	if len([]rune(strings.TrimSpace(params.Name))) > 60 {
		return ErrInvalidFilter
	}
	return ValidateFilterParamsBody(params)
}

// ValidateFilterParamsBody 校验除名称以外的一切（52-6）。
// 预览是 dry-run、不落库：名称对它没有任何意义，所以空名称也该能预览
// （用户 52 批第 6 条「没有输入标题，也是可以预览的」）。条件/动作/范围的校验一条不少。
func ValidateFilterParamsBody(params FilterWriteParams) error {
	kind := params.Kind
	if kind != "" && kind != model.FilterKindRule && kind != model.FilterKindView {
		return ErrInvalidFilter
	}
	switch params.ScopeType {
	case "", model.FilterScopeAll:
	case model.FilterScopeFolder:
		// 文件夹范围：单个 scope_id 或多个 scope_ids（多选文件夹）都行，但不能一个都没有
		if len(normalizeScopeIDs(params.ScopeIDs)) == 0 && (params.ScopeID == nil || *params.ScopeID == 0) {
			return ErrInvalidFilter
		}
	case model.FilterScopeFeed:
		// 订阅范围：单个 scope_id 或多个 scope_ids 都行，但不能一个都没有
		if len(normalizeScopeIDs(params.ScopeIDs)) == 0 && (params.ScopeID == nil || *params.ScopeID == 0) {
			return ErrInvalidFilter
		}
	case model.FilterScopeView:
		// 内容类型视图：scope_view 必须是内置内容类型 key 或 plugin:<plugin>:<id> 语法；
		// 插件视图是否存在/可映射到内容类型由服务层 validateFilterScope 校验。
		if !isScopeViewKeySyntax(params.ScopeView) {
			return ErrInvalidFilter
		}
	default:
		return ErrInvalidFilter
	}
	if normalizeKind(params.Kind) == model.FilterKindView {
		// 内容类型视图范围只是按订阅类型收窄，不是嵌套保存筛选视图，视图自身也可以用。
		// 视图不执行动作、只筛条目：动作必须为空（存库时也会被清掉）。
		// 视图必须有至少一条条件，否则就等于「全部」。
		if !params.Actions.IsEmpty() {
			return ErrInvalidFilter
		}
		if len(params.Conditions) == 0 {
			return ErrInvalidFilter
		}
	} else {
		if params.Actions.IsEmpty() {
			return ErrInvalidFilter
		}
		if params.Actions.Mute && params.Actions.Unmute {
			return ErrInvalidFilter
		}
		if params.Actions.MarkRead && params.Actions.MarkUnread {
			return ErrInvalidFilter
		}
		if params.Actions.Star && params.Actions.Unstar {
			return ErrInvalidFilter
		}
		// keepOnly 已经把「不匹配的」全静音了，再叠 mute 等于整片静音（UI 互斥，API 也要拦）
		if params.Actions.Mute && params.Actions.KeepOnly {
			return ErrInvalidFilter
		}
		// fold 与 mute/unmute/keepOnly 互斥：折叠和静音都是「隐藏」，同一规则同时选两条会冲突；
		// 折叠也不与 keepOnly 组合（keepOnly 落空分支本来就会静音未匹配条目）。
		if params.Actions.Fold && (params.Actions.Mute || params.Actions.Unmute || params.Actions.KeepOnly) {
			return ErrInvalidFilter
		}
		if params.Actions.Webhook {
			if !isValidWebhookURL(params.Actions.WebhookURL) {
				return ErrInvalidFilter
			}
		}
	}
	for _, condition := range params.Conditions {
		if !containsString(model.FilterConditionFields, condition.Field) {
			return ErrInvalidFilter
		}
		if !containsString(model.FilterConditionOperators, condition.Operator) {
			return ErrInvalidFilter
		}
		// ai_relevance 只配 is_relevant（要「不相关」用取反），其余字段不许用 is_relevant
		if condition.Field == model.FilterFieldAIRelevance {
			if condition.Operator != model.FilterOpIsRelevant {
				return ErrInvalidFilter
			}
			if len([]rune(strings.TrimSpace(condition.Value))) > 200 {
				return ErrInvalidFilter
			}
		} else if condition.Operator == model.FilterOpIsRelevant {
			return ErrInvalidFilter
		}
		// intent 只配 matches（要「不符合」用取反）；matches 也只能配 intent。
		// value 非空且 ≤200 rune（意图句可写包含 + 排除边界）。
		if condition.Field == model.FilterFieldIntent {
			if condition.Operator != model.FilterOpMatches {
				return ErrInvalidFilter
			}
			valueLen := len([]rune(strings.TrimSpace(condition.Value)))
			if valueLen == 0 || valueLen > 200 {
				return ErrInvalidFilter
			}
		} else if condition.Operator == model.FilterOpMatches {
			return ErrInvalidFilter
		}
		// 数值比较操作符只用于 ai_quality_score（value 必须是整数）；ai_quality_score 也只能用它们
		if isNumericCompareOperator(condition.Operator) {
			if condition.Field != model.FilterFieldAIQualityScore {
				return ErrInvalidFilter
			}
			if _, err := strconv.Atoi(strings.TrimSpace(condition.Value)); err != nil {
				return ErrInvalidFilter
			}
		} else if condition.Field == model.FilterFieldAIQualityScore {
			return ErrInvalidFilter
		}
		if requiresValue(condition.Operator) && strings.TrimSpace(condition.Value) == "" {
			return ErrInvalidFilter
		}
		if condition.Operator == model.FilterOpRegex {
			if _, err := regexp.Compile(condition.Value); err != nil {
				return ErrInvalidFilter
			}
		}
		if condition.Logic != "" && condition.Logic != "and" && condition.Logic != "or" {
			return ErrInvalidFilter
		}
	}
	return nil
}

// isValidWebhookURL 只放行 http/https 的绝对地址（挡掉 file:// / 空主机这类会被当 SSRF 用的写法）。
func isValidWebhookURL(raw string) bool {
	parsed, err := url.Parse(strings.TrimSpace(raw))
	if err != nil {
		return false
	}
	if parsed.Scheme != "http" && parsed.Scheme != "https" {
		return false
	}
	return parsed.Host != ""
}

func requiresValue(operator string) bool {
	switch operator {
	case model.FilterOpIsEmpty, model.FilterOpIsNotEmpty, model.FilterOpIsFuture:
		return false
	default:
		return true
	}
}

// isNumericCompareOperator 数值比较操作符（目前只给 ai_quality_score 用）。
func isNumericCompareOperator(operator string) bool {
	switch operator {
	case model.FilterOpGreaterThan, model.FilterOpGreaterThanOrEqual,
		model.FilterOpLessThan, model.FilterOpLessThanOrEqual, model.FilterOpEqual:
		return true
	default:
		return false
	}
}

func containsString(values []string, target string) bool {
	for _, value := range values {
		if value == target {
			return true
		}
	}
	return false
}
