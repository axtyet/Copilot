package service

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"strings"
	"sync"
	"time"
	"unicode"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/service/ai"
	"krss/backend/pkg/logger"
)

// AI 条件（P3）与自然语言建规则共用的成本护栏。
//
// 判定是整条规则链里唯一「按条花钱」的地方，所以刻意做成：宁可漏判并把原因写在规则的
// last_error 上，也不让一次刷新把钱包掏空。护栏按判定路径区分：
//   - 聊天模型路径（ai_relevance，以及质量场景没配 TypeSafe 时回退聊天模型的 intent）：
//     正文短于 aiJudgeMinChars 不判；单次运行最多 aiJudgeMaxCallsPerRun 次新判定（吃缓存的不算）；
//     进程内滑动窗口 aiJudgeWindow 内最多 aiJudgeMaxCallsPerWindow 次。
//   - Jev 路径（质量场景 TypeSafe 时的 intent）：一次 noul 问题成本远低于聊天补全，
//     不再套 400 字门槛（仅标题与正文都为空才不判），额度也放宽到 100 / 1000。
const (
	aiJudgeMinChars          = 400
	aiJudgeMaxCallsPerRun    = 5
	aiJudgeMaxCallsPerWindow = 60
	// Jev（质量场景 TypeSafe）路径的额度：一次只问一个 noul 问题，按条花的成本远小于聊天模型。
	aiJudgeJevMaxCallsPerRun    = 100
	aiJudgeJevMaxCallsPerWindow = 1000
	// 预览专用：一次预览最多判定前这么多条含 AI 条件的样本（走 Jev 时很便宜）。
	// 固定取前 N 条样本：同条件再点预览全部命中缓存、秒出；改条件后重新取前 N 条真判。
	previewAIJudgeMaxCalls = 40
	// 预览「手动选择条目」模式：只评选手动勾选的条目，不套 40 条订阅扫描样本上限，但最多 50 条。
	previewSelectedMaxEntries = 50
	aiJudgeWindow             = 10 * time.Minute
	aiJudgeTimeout            = 20 * time.Second
	aiJudgeMaxContentRunes    = 2000
)

// AICompleter 过滤器侧需要的 AI 能力：一段补全 + 当前模型名 + 意图判定。
// 由 AIService 实现（见 ai_service.go 的 Complete / ModelName / JudgeIntent）。
type AICompleter interface {
	Complete(ctx context.Context, systemPrompt, content string) (string, error)
	ModelName(ctx context.Context) string
	JudgeIntent(ctx context.Context, title, content, intentText string) (matched bool, confidence float64, err error)
}

// intentJudgeMode 可选能力：实现它就能告诉过滤引擎「intent 判定当前是否走 Jev（质量场景 TypeSafe）」，
// 让护栏按路径分别套用正文门槛与额度。AIService 实现了 IntentUsesJev；测试假实现不实现时按聊天路径处理。
type intentJudgeMode interface {
	IntentUsesJev(ctx context.Context) bool
}

// aiJudgeGovernor 进程内滑动窗口限速（聊天 / Jev 各一个桶）。刻意不做成全局变量
// （项目规矩：依赖注入，不要全局状态），由 NewFilterService 建一个、随服务实例存活。
type aiJudgeGovernor struct {
	mu   sync.Mutex
	chat []time.Time
	jev  []time.Time
}

func (g *aiJudgeGovernor) allow(now time.Time, jev bool) bool {
	g.mu.Lock()
	defer g.mu.Unlock()

	limit := aiJudgeMaxCallsPerWindow
	bucket := &g.chat
	if jev {
		limit = aiJudgeJevMaxCallsPerWindow
		bucket = &g.jev
	}

	cutoff := now.Add(-aiJudgeWindow)
	kept := make([]time.Time, 0, len(*bucket)+1)
	for _, stamp := range *bucket {
		if stamp.After(cutoff) {
			kept = append(kept, stamp)
		}
	}
	*bucket = kept

	if len(*bucket) >= limit {
		return false
	}
	*bucket = append(*bucket, now)
	return true
}

// aiJudgeBudget 一次运行（一次入库批次 / 一次回溯）共享的 AI 判定额度。
// 之所以共享：额度是「这一轮最多问几次模型」的成本护栏，不该按规则条数翻倍。
// 聊天与 Jev 分开计（两条路径成本差一个量级）。
type aiJudgeBudget struct {
	mu       sync.Mutex
	chatLeft int
	jevLeft  int
	// preview：预览专用额度（一次最多判定前 previewLimit 条样本）；
	// 用完时报「超出本次预览样本上限」，与入库/回溯的额度原因分开。
	preview      bool
	previewLimit int
}

func newAIJudgeBudget() *aiJudgeBudget {
	return &aiJudgeBudget{chatLeft: aiJudgeMaxCallsPerRun, jevLeft: aiJudgeJevMaxCallsPerRun}
}

func newPreviewAIJudgeBudget() *aiJudgeBudget {
	return &aiJudgeBudget{chatLeft: previewAIJudgeMaxCalls, jevLeft: previewAIJudgeMaxCalls, preview: true, previewLimit: previewAIJudgeMaxCalls}
}

// newPreviewSelectedAIJudgeBudget 手动选择条目预览：选了就真判，不套 40 条订阅扫描样本上限，
// 上限按所选条目数（previewSelectedMaxEntries=50）给。
func newPreviewSelectedAIJudgeBudget() *aiJudgeBudget {
	return &aiJudgeBudget{chatLeft: previewSelectedMaxEntries, jevLeft: previewSelectedMaxEntries, preview: true, previewLimit: previewSelectedMaxEntries}
}

func (b *aiJudgeBudget) previewSampleLimit() int {
	if b != nil && b.preview && b.previewLimit > 0 {
		return b.previewLimit
	}
	return previewAIJudgeMaxCalls
}

// take 拿一次新判定额度。返回 (是否允许, 是否因本次预算耗尽被拦)：
// 预算耗尽与 10 分钟滑动窗口限速是两回事，原因要分开报。
func (b *aiJudgeBudget) take(now time.Time, governor *aiJudgeGovernor, jev bool) (bool, bool) {
	b.mu.Lock()
	defer b.mu.Unlock()
	left := &b.chatLeft
	if jev {
		left = &b.jevLeft
	}
	if *left <= 0 {
		return false, true
	}
	if governor != nil && !governor.allow(now, jev) {
		return false, false
	}
	*left--
	return true, true
}

// aiJudgeRun 一次规则执行内的 AI 判定状态：**按规则**统计跳过与失败（原因要写回正确的规则）。
// 未判定原因分开计数：空正文 / 聊天路径正文过短 / 预览无缓存 / 聊天额度 / Jev 额度 / 调用失败。
type aiJudgeRun struct {
	service        *filterService
	ctx            context.Context
	budget         *aiJudgeBudget
	cacheOnly      bool
	jevMode        *bool
	empty          int
	short          int
	cacheMiss      int
	limitedChat    int
	limitedJev     int
	limitedPreview int
	failed         int
	failures       []string
	// newJudged / cacheHits：本次运行里「新发起并成功判定」与「命中判定缓存」的样本数（预览统计用）。
	newJudged int
	cacheHits int
	// previewSampled：预览里已经进入判定的样本数（含缓存命中与未判），固定取前 N 条，后续条目直接计入 limitedPreview。
	previewSampled int
}

func (s *filterService) newAIJudgeRun(ctx context.Context, budget *aiJudgeBudget, cacheOnly bool) *aiJudgeRun {
	if budget == nil {
		budget = newAIJudgeBudget()
	}
	return &aiJudgeRun{service: s, ctx: ctx, budget: budget, cacheOnly: cacheOnly}
}

// intentUsesJev 当前 intent 判定是否走 Jev（质量场景 TypeSafe）路径；一轮运行只解析一次。
func (r *aiJudgeRun) intentUsesJev() bool {
	if r.jevMode == nil {
		jev := false
		if mode, ok := r.service.ai.(intentJudgeMode); ok {
			jev = mode.IntentUsesJev(r.ctx)
		}
		r.jevMode = &jev
	}
	return *r.jevMode
}

// verdict 取「这条内容是否命中这条 AI 条件」：field=ai_relevance 判主题相关，field=intent 判意图符合。
// ok=false 表示这次没判成（未配置 / 调用失败 / 正文过短或为空 / 额度用尽 / 预览只吃缓存）——
// 调用方按「不命中」处理，并把原因写进规则的 last_error，绝不静默吞掉。
func (r *aiJudgeRun) verdict(entry EntryContext, field, value string) (bool, bool) {
	value = strings.TrimSpace(value)
	if r == nil || r.service == nil || value == "" {
		return false, false
	}
	// 预览固定样本窗口：只判前 N 条含 AI 条件的条目；同条件再点预览全走缓存（秒出），
	// 改条件后重新取前 N 条真判。超出窗口的条目按「超出本次预览样本上限」计未判。
	if r.budget != nil && r.budget.preview {
		if r.previewSampled >= r.budget.previewSampleLimit() {
			r.limitedPreview++
			return false, false
		}
		r.previewSampled++
	}
	if r.service.ai == nil {
		r.record("AI 未配置：先在 设置 → AI 里填好 provider / API key / model")
		return false, false
	}

	// 缓存键必须按判定类型分开：intent 带前缀/分隔，不能和 ai_relevance 的主题哈希撞键。
	hash := aiJudgementHash(field, value)
	if entry.ID > 0 {
		cached, found, err := r.service.filters.GetAIJudgement(r.ctx, entry.ID, hash)
		if err == nil && found {
			r.cacheHits++
			return cached, true
		}
		if err != nil {
			r.record("读取 AI 判定缓存失败：" + err.Error())
			return false, false
		}
	}

	jev := field == model.FilterFieldIntent && r.intentUsesJev()
	if jev {
		// Jev 路径不再套 400 字门槛：只要标题与正文（HTMLToText 去标签后）都为空才不判。
		if strings.TrimSpace(entry.Title) == "" && strings.TrimSpace(ai.HTMLToText(entry.Content)) == "" {
			r.empty++
			return false, false
		}
	} else if len([]rune(judgeContent(entry))) < aiJudgeMinChars {
		// 聊天模型回退路径保留 400 字护栏（补全按 token 计费，短正文不值得问）。
		r.short++
		return false, false
	}
	if r.cacheOnly {
		r.cacheMiss++
		return false, false
	}

	now := time.Now()
	if r.budget == nil {
		r.limitedPreview++
		return false, false
	}
	allowed, budgetExhausted := r.budget.take(now, r.service.governor, jev)
	if !allowed {
		switch {
		case budgetExhausted && r.budget.preview:
			r.limitedPreview++
		case jev:
			r.limitedJev++
		default:
			r.limitedChat++
		}
		return false, false
	}

	callCtx, cancel := context.WithTimeout(r.ctx, aiJudgeTimeout)
	defer cancel()

	matched, callErr := r.callAI(callCtx, entry, field, value)
	if callErr != nil {
		r.record("AI 判定调用失败：" + callErr.Error())
		return false, false
	}
	r.newJudged++

	if entry.ID > 0 {
		if err := r.service.filters.SaveAIJudgement(r.ctx, entry.ID, hash, matched, r.service.ai.ModelName(r.ctx), now); err != nil {
			logger.Warn("save ai judgement failed", "module", "service", "action", "save", "resource", "filter", "result", "failed", "entry_id", entry.ID, "error", err)
		}
	}
	return matched, true
}

// callAI 按判定类型走对应模型接口：intent 走 JudgeIntent，其余走 relevance 的 Complete + YES/NO。
func (r *aiJudgeRun) callAI(ctx context.Context, entry EntryContext, field, value string) (bool, error) {
	if field == model.FilterFieldIntent {
		matched, _, err := r.service.ai.JudgeIntent(ctx, entry.Title, entry.Content, value)
		return matched, err
	}
	text := judgeContent(entry)
	raw, err := r.service.ai.Complete(ctx, ai.GetRelevanceJudgePrompt(value), ai.WrapInput(text))
	if err != nil {
		return false, err
	}
	answer, ok := parseRelevanceAnswer(raw)
	if !ok {
		return false, fmt.Errorf("AI 判定无法解析（模型回答：%s）", truncateRunes(strings.TrimSpace(raw), 40))
	}
	return answer, nil
}

// AIJudgementHashForTest 暴露 aiJudgementHash 给黑盒测试，校验两类判定缓存键不串。
func AIJudgementHashForTest(field, value string) string { return aiJudgementHash(field, value) }

// aiJudgementHash 判定缓存键：intent 带类型前缀与分隔符，避免与 ai_relevance 主题哈希串键。
func aiJudgementHash(field, value string) string {
	if field == model.FilterFieldIntent {
		return questionHash("intent\x00" + value)
	}
	return questionHash(value)
}

func (r *aiJudgeRun) record(message string) {
	// 调用失败单独计数，不再混进额度用尽的数字里（否则 last_error 会把「失败」说成「到上限」）。
	r.failed++
	if len(r.failures) >= 3 || containsString(r.failures, message) {
		return
	}
	r.failures = append(r.failures, message)
}

// skippedTotal 这一轮没判成的条目总数（预览的 AIUnjudged 口径）。
func (r *aiJudgeRun) skippedTotal() int {
	if r == nil {
		return 0
	}
	return r.empty + r.short + r.cacheMiss + r.limitedChat + r.limitedJev + r.limitedPreview + r.failed
}

// judgedTotal 这一轮判成的样本数（新判 + 缓存命中）。
func (r *aiJudgeRun) judgedTotal() int {
	if r == nil {
		return 0
	}
	return r.newJudged + r.cacheHits
}

// sampleTotal 这一轮进过 AI 判定的样本总数（判成 + 未判）。
func (r *aiJudgeRun) sampleTotal() int {
	if r == nil {
		return 0
	}
	return r.judgedTotal() + r.skippedTotal()
}

// reasons 把这一轮未判定的原因分项列出（预览逐项展示；last_error 再合成一句）。
func (r *aiJudgeRun) reasons() []string {
	if r == nil {
		return nil
	}
	parts := append([]string{}, r.failures...)
	if r.empty > 0 {
		parts = append(parts, fmt.Sprintf("%d 条标题与正文都为空，未做 AI 判定", r.empty))
	}
	if r.short > 0 {
		parts = append(parts, fmt.Sprintf("%d 条正文短于 %d 字，未做 AI 判定", r.short, aiJudgeMinChars))
	}
	if r.cacheMiss > 0 {
		parts = append(parts, fmt.Sprintf("%d 条暂无 AI 判定缓存（本次不发起新调用）", r.cacheMiss))
	}
	if r.limitedPreview > 0 {
		limit := previewAIJudgeMaxCalls
		if r.budget != nil {
			limit = r.budget.previewSampleLimit()
		}
		parts = append(parts, fmt.Sprintf("%d 条超出本次预览样本上限（一次最多判定前 %d 条含 AI 条件的条目）", r.limitedPreview, limit))
	}
	if r.limitedChat > 0 {
		parts = append(parts, fmt.Sprintf("%d 条达到本次 AI 判定上限（单次 %d 次 / 10 分钟 %d 次），留到下次", r.limitedChat, aiJudgeMaxCallsPerRun, aiJudgeMaxCallsPerWindow))
	}
	if r.limitedJev > 0 {
		parts = append(parts, fmt.Sprintf("%d 条达到本次 AI 判定上限（单次 %d 次 / 10 分钟 %d 次），留到下次", r.limitedJev, aiJudgeJevMaxCallsPerRun, aiJudgeJevMaxCallsPerWindow))
	}
	return parts
}

// message 把这一轮的原因合成一句话（写进规则的 last_error）；没问题时返回空串。
func (r *aiJudgeRun) message() string {
	return strings.Join(r.reasons(), "；")
}

// questionHash 判定缓存的键：同一个主题描述只问一次。
func questionHash(question string) string {
	sum := sha256.Sum256([]byte(strings.TrimSpace(question)))
	return hex.EncodeToString(sum[:])
}

// judgeContent 送给模型的正文：标题 + 去标签的正文，按 rune 截断。
func judgeContent(entry EntryContext) string {
	title := strings.TrimSpace(entry.Title)
	body := strings.TrimSpace(ai.HTMLToText(entry.Content))
	if body == "" {
		body = strings.TrimSpace(entry.Author)
	}
	combined := title
	if body != "" {
		combined = title + "\n\n" + body
	}
	return truncateRunes(strings.TrimSpace(combined), aiJudgeMaxContentRunes)
}

// parseRelevanceAnswer 解析模型的 YES / NO。解析不出来就返回 ok=false（不猜）。
func parseRelevanceAnswer(raw string) (bool, bool) {
	value := strings.ToUpper(strings.TrimSpace(raw))
	value = strings.Trim(value, " \t\n\r.。！!*\"'`「」")
	if strings.HasPrefix(value, "YES") {
		return true, true
	}
	if strings.HasPrefix(value, "NO") {
		return false, true
	}
	if containsWord(value, "YES") {
		return true, true
	}
	if containsWord(value, "NO") {
		return false, true
	}
	return false, false
}

func containsWord(value, word string) bool {
	tokens := strings.FieldsFunc(value, func(r rune) bool {
		return !unicode.IsLetter(r)
	})
	for _, token := range tokens {
		if token == word {
			return true
		}
	}
	return false
}

func truncateRunes(value string, limit int) string {
	runes := []rune(value)
	if len(runes) <= limit {
		return value
	}
	return string(runes[:limit]) + "…"
}

// —— 自然语言建规则 ——

// FilterDraft 自然语言建规则的结果：一份能直接填进编辑器抽屉的草稿（不落库、由用户确认）。
type FilterDraft struct {
	Name       string
	ScopeType  string
	ScopeID    *int64
	Conditions []model.FilterCondition
	Actions    model.FilterActions
	// Notes 模型给出的一句话解释（编辑器里显示，帮用户判断它理解对没有）
	Notes string
	// Warnings 出结果前被修正/丢弃的东西（例如模型编了一个不存在的订阅 id）——
	// 有内容就必须在界面上显示出来，不能悄悄改。
	Warnings []string
}

// filterDraftPayload 模型输出的形状。scopeId 可能是字符串也可能是数字，先宽松收下再严格校验。
type filterDraftPayload struct {
	Name       string                  `json:"name"`
	ScopeType  string                  `json:"scopeType"`
	ScopeID    json.RawMessage         `json:"scopeId"`
	Conditions []model.FilterCondition `json:"conditions"`
	Actions    model.FilterActions     `json:"actions"`
	Notes      string                  `json:"notes"`
	WebhookURL string                  `json:"webhookUrl"`
}

// parseFilterDraft 把模型输出解析成草稿（认 fenced code block、认多余的客套话），
// 解析不出来的字段一律留空并由调用方校验 —— 模型说了不算。
func parseFilterDraft(raw string) (FilterDraft, error) {
	jsonText := extractJSONObject(raw)
	if jsonText == "" {
		return FilterDraft{}, fmt.Errorf("no json object in model output")
	}

	var payload filterDraftPayload
	if err := json.Unmarshal([]byte(jsonText), &payload); err != nil {
		return FilterDraft{}, fmt.Errorf("unmarshal draft: %w", err)
	}

	draft := FilterDraft{
		Name:       strings.TrimSpace(payload.Name),
		ScopeType:  strings.TrimSpace(payload.ScopeType),
		Conditions: payload.Conditions,
		Actions:    payload.Actions,
		Notes:      strings.TrimSpace(payload.Notes),
	}
	if draft.Actions.WebhookURL == "" {
		draft.Actions.WebhookURL = strings.TrimSpace(payload.WebhookURL)
	}
	if draft.Name == "" {
		draft.Name = "AI 规则"
	}
	if draft.ScopeType == "" {
		draft.ScopeType = model.FilterScopeAll
	}
	if draft.ScopeType == model.FilterScopeAll {
		draft.ScopeID = nil
	} else if id, ok := parseRawID(payload.ScopeID); ok {
		draft.ScopeID = &id
	}
	for index := range draft.Conditions {
		draft.Conditions[index].Field = strings.TrimSpace(draft.Conditions[index].Field)
		draft.Conditions[index].Operator = strings.TrimSpace(draft.Conditions[index].Operator)
		draft.Conditions[index].Value = strings.TrimSpace(draft.Conditions[index].Value)
		draft.Conditions[index].Logic = strings.TrimSpace(draft.Conditions[index].Logic)
		if draft.Conditions[index].Logic == "" {
			draft.Conditions[index].Logic = "and"
		}
	}
	if draft.Conditions == nil {
		draft.Conditions = []model.FilterCondition{}
	}
	return draft, nil
}

// extractJSONObject 从模型输出里抠出第一个完整 JSON 对象（容忍 ```json 围栏与前后废话）。
func extractJSONObject(raw string) string {
	text := strings.TrimSpace(raw)
	if fence := strings.Index(text, "```"); fence >= 0 {
		rest := text[fence+3:]
		if newline := strings.IndexByte(rest, '\n'); newline >= 0 {
			rest = rest[newline+1:]
		}
		if end := strings.Index(rest, "```"); end >= 0 {
			text = rest[:end]
		} else {
			text = rest
		}
		text = strings.TrimSpace(text)
	}
	start := strings.IndexByte(text, '{')
	end := strings.LastIndexByte(text, '}')
	if start < 0 || end <= start {
		return ""
	}
	return text[start : end+1]
}

// parseRawID 宽松解析 scopeId：字符串 "123"、数字 123 都收。
func parseRawID(raw json.RawMessage) (int64, bool) {
	if len(raw) == 0 {
		return 0, false
	}
	var asString string
	if err := json.Unmarshal(raw, &asString); err == nil {
		trimmed := strings.TrimSpace(asString)
		if trimmed == "" || trimmed == "null" {
			return 0, false
		}
		var id int64
		if _, err := fmt.Sscanf(trimmed, "%d", &id); err != nil || id <= 0 {
			return 0, false
		}
		return id, true
	}
	var asNumber int64
	if err := json.Unmarshal(raw, &asNumber); err == nil && asNumber > 0 {
		return asNumber, true
	}
	return 0, false
}
