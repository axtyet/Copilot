package service

import (
	"context"
	"encoding/json"
	"strings"
	"sync"
	"time"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/pkg/sanitizer"
)

// 外部记忆（memory Provider）宿主侧服务：只读召回、进程内 TTL 缓存、确定性词项匹配与小幅情境加分。
// 契约：未配置 / 失败 / 超时 / 响应 Error 非空 → 静默降级返回空快照，不影响推荐；不写回画像 / 偏好 / 约束 / 条目状态。

const (
	externalMemoryDefaultTTL = 300 * time.Second
	externalMemoryMinTTL     = 30 * time.Second
	externalMemoryMaxTTL     = 3600 * time.Second
	externalMemoryTimeout    = 2 * time.Second
	externalMemoryLimit      = 20
	// externalMemoryMinMatchScore 低于此分值不视为命中；externalMemoryFullBonusScore 达到后给满 0.08。
	externalMemoryMinMatchScore  = 1.5
	externalMemoryFullBonusScore = 3.0
)

// ExternalMemorySnapshot 一次召回的只读记忆快照（进程内缓存，不持久化）。
type ExternalMemorySnapshot struct {
	Items      []plugin.MemoryItem
	FetchedAt  time.Time
	ExpiresAt  time.Time
	ProviderID string
	Connected  bool
	LastError  string
}

// ExternalMemoryHit 单条条目命中外部记忆的结果。
type ExternalMemoryHit struct {
	Bonus  float64
	Label  string
	ID     string
	Source string
}

// memoryProviderSource 解析当前选中的 memory Provider（窄接口，由 ProviderService 实现）。
type memoryProviderSource interface {
	SelectedProvider(ctx context.Context, kind string) (*plugin.ProviderRef, error)
}

// ExternalMemoryService 外部记忆召回与打分接口。
type ExternalMemoryService interface {
	// Recall 返回当前有效快照；未配置或失败返回空快照（Connected=false）。走缓存复用。
	Recall(ctx context.Context) ExternalMemorySnapshot
	// Peek 只读取进程内当前快照：不调用 Provider、不写缓存（诊断等只读路径用）。
	Peek(ctx context.Context) ExternalMemorySnapshot
	// Refresh 强制重新召回并返回最新快照。
	Refresh(ctx context.Context) ExternalMemorySnapshot
	// BonusFor 对单条条目做确定性匹配，返回情境加分（封顶 recommendExternalMemoryMaxBonus）与理由标签。
	BonusFor(entry model.Entry, tags []repository.EntryTag, snap ExternalMemorySnapshot) ExternalMemoryHit
	// Status 返回面向设置页的状态（未配置 / 已连接 / 上次召回 / 缓存到期 / 条目数 / 错误）。
	Status(ctx context.Context) ExternalMemoryStatus
}

// ExternalMemoryStatus 面向设置页的外部记忆状态。
type ExternalMemoryStatus struct {
	Configured     bool                        `json:"configured"`
	Provider       *ExternalMemoryProviderInfo `json:"provider"`
	Connected      bool                        `json:"connected"`
	LastRecallAt   string                      `json:"lastRecallAt,omitempty"`
	CacheExpiresAt string                      `json:"cacheExpiresAt,omitempty"`
	ItemCount      int                         `json:"itemCount"`
	LastError      string                      `json:"lastError"`
}

// ExternalMemoryProviderInfo 当前选中 Provider 的摘要。
type ExternalMemoryProviderInfo struct {
	Kind     string `json:"kind"`
	PluginID string `json:"pluginId"`
	ID       string `json:"id"`
	Label    string `json:"label"`
	Selected bool   `json:"selected"`
}

type externalMemoryService struct {
	providers memoryProviderSource
	now       func() time.Time
	// invoker 能力派发替身；生产默认包级 ProviderInvokerFn()，测试可注入 fake。
	invoker ProviderInvoker
	// userID 返回当前登录用户名（单用户本地部署；可取到时填进 MemoryRequest.UserID）。
	userID func(context.Context) string

	mu       sync.Mutex
	snapshot ExternalMemorySnapshot
}

// NewExternalMemoryService 造外部记忆服务；providers 为 nil 时恒为空快照（零回归）。
func NewExternalMemoryService(providers memoryProviderSource) ExternalMemoryService {
	return &externalMemoryService{providers: providers, now: time.Now, invoker: ProviderInvokerFn()}
}

// WithInvoker 注入能力派发替身（测试用；生产走包级 ProviderInvokerFn）。
func (s *externalMemoryService) WithInvoker(inv ProviderInvoker) ExternalMemoryService {
	if inv != nil {
		s.invoker = inv
	}
	return s
}

// WithUserIDSource 注入当前用户名来源；返回空串时 MemoryRequest.UserID 留空。
func (s *externalMemoryService) WithUserIDSource(src func(context.Context) string) ExternalMemoryService {
	if src != nil {
		s.userID = src
	}
	return s
}

func (s *externalMemoryService) Recall(ctx context.Context) ExternalMemorySnapshot {
	if s == nil {
		return ExternalMemorySnapshot{}
	}
	// 先确认当前选中的 Provider：未选/已清除/已切换时必须立即让旧快照失效，不能在 TTL 内继续复用陈旧记忆。
	ref, ok := s.selectedProviderRef(ctx)
	if !ok {
		s.storeSnapshot(ExternalMemorySnapshot{})
		return ExternalMemorySnapshot{}
	}
	s.mu.Lock()
	cached := s.snapshot
	s.mu.Unlock()
	if cached.ProviderID == ref.ID && !cached.ExpiresAt.IsZero() && s.now().Before(cached.ExpiresAt) {
		return cached
	}
	return s.recallOnce(ctx, false)
}

// Peek 只读进程内当前快照：不派发 Provider、不写缓存；缓存空/过期/已切换或清除 Provider 时返回空。
func (s *externalMemoryService) Peek(ctx context.Context) ExternalMemorySnapshot {
	if s == nil {
		return ExternalMemorySnapshot{}
	}
	ref, ok := s.selectedProviderRef(ctx)
	if !ok {
		return ExternalMemorySnapshot{}
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.snapshot.ProviderID != "" && s.snapshot.ProviderID != ref.ID {
		return ExternalMemorySnapshot{}
	}
	return s.snapshot
}

func (s *externalMemoryService) Refresh(ctx context.Context) ExternalMemorySnapshot {
	return s.recallOnce(ctx, true)
}

func (s *externalMemoryService) selectedProviderRef(ctx context.Context) (*plugin.ProviderRef, bool) {
	if s == nil || s.providers == nil {
		return nil, false
	}
	ref, err := s.providers.SelectedProvider(ctx, plugin.ProviderKindMemory)
	if err != nil || ref == nil {
		return nil, false
	}
	return ref, true
}

func (s *externalMemoryService) recallOnce(ctx context.Context, force bool) ExternalMemorySnapshot {
	if s == nil {
		return ExternalMemorySnapshot{}
	}
	ref, ok := s.selectedProviderRef(ctx)
	if !ok {
		s.storeSnapshot(ExternalMemorySnapshot{})
		return ExternalMemorySnapshot{}
	}
	s.mu.Lock()
	if !force && s.snapshot.ProviderID == ref.ID && !s.snapshot.ExpiresAt.IsZero() && s.now().Before(s.snapshot.ExpiresAt) {
		cached := s.snapshot
		s.mu.Unlock()
		return cached
	}
	s.mu.Unlock()

	req := plugin.MemoryRequest{
		ProviderID: ref.ID,
		Limit:      externalMemoryLimit,
		Context:    map[string]string{"view": "recommend"},
	}
	if s.userID != nil {
		req.UserID = strings.TrimSpace(s.userID(ctx))
	}
	callCtx, cancel := context.WithTimeout(ctx, externalMemoryTimeout)
	defer cancel()
	res, err := s.invoker.Invoke(callCtx, plugin.ProviderKindMemory, req)
	if err != nil {
		out := ExternalMemorySnapshot{ProviderID: ref.ID, Connected: false, LastError: err.Error(), FetchedAt: s.now()}
		s.storeSnapshot(out)
		return out
	}
	var mem plugin.MemoryResponse
	if len(res.Payload) > 0 {
		if jsonErr := json.Unmarshal(res.Payload, &mem); jsonErr != nil {
			out := ExternalMemorySnapshot{ProviderID: ref.ID, Connected: false, LastError: "response parse failed: " + jsonErr.Error(), FetchedAt: s.now()}
			s.storeSnapshot(out)
			return out
		}
	}
	if strings.TrimSpace(mem.Error) != "" {
		out := ExternalMemorySnapshot{ProviderID: ref.ID, Connected: false, LastError: mem.Error, FetchedAt: s.now()}
		s.storeSnapshot(out)
		return out
	}
	ttl := externalMemoryDefaultTTL
	if mem.CacheTTLSeconds > 0 {
		ttl = time.Duration(mem.CacheTTLSeconds) * time.Second
		if ttl < externalMemoryMinTTL {
			ttl = externalMemoryMinTTL
		}
		if ttl > externalMemoryMaxTTL {
			ttl = externalMemoryMaxTTL
		}
	}
	out := ExternalMemorySnapshot{
		Items:      mem.Items,
		FetchedAt:  s.now(),
		ExpiresAt:  s.now().Add(ttl),
		ProviderID: ref.ID,
		Connected:  true,
	}
	s.storeSnapshot(out)
	return out
}

func (s *externalMemoryService) storeSnapshot(snap ExternalMemorySnapshot) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.snapshot = snap
}

// BonusFor 确定性词项匹配：条目标题 + 摘要/正文前段 + 标签名，与记忆条目标题/摘要/正文/关键词计算加权词项重合。
// 只承认有辨识度的重合：单个泛词/日期数字/短词不触发；至少累计到 externalMemoryMinMatchScore 才给情境加分并显示理由，
// 避免「系统」「版本」「12」之类公共词把毫不相干的文章都标成来自外部记忆。
func (s *externalMemoryService) BonusFor(entry model.Entry, tags []repository.EntryTag, snap ExternalMemorySnapshot) ExternalMemoryHit {
	if len(snap.Items) == 0 {
		return ExternalMemoryHit{}
	}
	entryTokens := entryTokenSet(entry, tags)
	if len(entryTokens) == 0 {
		return ExternalMemoryHit{}
	}
	bestScore := 0.0
	bestBonus := 0.0
	bestLabel := ""
	bestID := ""
	bestSource := ""
	for _, item := range snap.Items {
		itemTokens := memoryItemTokens(item)
		if len(itemTokens) == 0 {
			continue
		}
		score := 0.0
		for tok, weight := range entryTokens {
			if _, ok := itemTokens[tok]; ok {
				score += weight
			}
		}
		if score < externalMemoryMinMatchScore {
			continue
		}
		bonus := 0.04
		if score >= externalMemoryFullBonusScore {
			bonus = 0.08
		}
		if bonus > bestBonus || (bonus == bestBonus && score > bestScore) {
			bestScore = score
			bestBonus = bonus
			bestLabel = strings.TrimSpace(item.Title)
			if bestLabel == "" {
				bestLabel = strings.TrimSpace(item.Summary)
			}
			bestID = item.ID
			bestSource = strings.TrimSpace(item.Source)
		}
	}
	if bestBonus <= 0 || bestLabel == "" {
		return ExternalMemoryHit{}
	}
	if bestBonus > recommendExternalMemoryMaxBonus {
		bestBonus = recommendExternalMemoryMaxBonus
	}
	return ExternalMemoryHit{Bonus: bestBonus, Label: bestLabel, ID: bestID, Source: bestSource}
}

// providerLabel 优先取 Provider 清单里声明的人话名称（如「Nowledge Mem」）；查不到时回落 provider id。
// 经由可选窄接口读取，不要求测试替身实现完整 ProviderService。
func (s *externalMemoryService) providerLabel(ctx context.Context, ref *plugin.ProviderRef) string {
	type providerLister interface {
		Providers(ctx context.Context, kind string) ([]ProviderInfo, error)
	}
	lister, ok := s.providers.(providerLister)
	if !ok {
		return ref.ID
	}
	items, err := lister.Providers(ctx, plugin.ProviderKindMemory)
	if err != nil {
		return ref.ID
	}
	for _, item := range items {
		if item.PluginID == ref.PluginID && item.ID == ref.ID && strings.TrimSpace(item.Label) != "" {
			return item.Label
		}
	}
	return ref.ID
}

func (s *externalMemoryService) Status(ctx context.Context) ExternalMemoryStatus {
	status := ExternalMemoryStatus{ItemCount: 0}
	if s.providers != nil {
		ref, err := s.providers.SelectedProvider(ctx, plugin.ProviderKindMemory)
		if err == nil && ref != nil {
			status.Configured = true
			status.Provider = &ExternalMemoryProviderInfo{
				Kind:     plugin.ProviderKindMemory,
				PluginID: ref.PluginID,
				ID:       ref.ID,
				Label:    s.providerLabel(ctx, ref),
				Selected: true,
			}
		}
	}
	snap := s.Recall(ctx)
	status.Connected = snap.Connected
	status.ItemCount = len(snap.Items)
	if !snap.FetchedAt.IsZero() {
		status.LastRecallAt = snap.FetchedAt.UTC().Format(time.RFC3339)
	}
	if !snap.ExpiresAt.IsZero() {
		status.CacheExpiresAt = snap.ExpiresAt.UTC().Format(time.RFC3339)
	}
	status.LastError = snap.LastError
	return status
}

// ---- 确定性词项加权（中文取二元组，其余按空白/标点切词）----
//
// 权重按辨识度分档：
//   - 长度 >=5 且非泛词的英文/数字混合词：2.0（如 tinyasr、hermes、docker）
//   - 长度 3-4 的英文词、带数字的产品名：1.0（如 nas、ui 以外的短词；单靠一个不足以触发）
//   - 2 字母非停用词、中文二元组：0.5（单靠一个不足以触发）
//   - 泛词、版本号、纯数字、日期片段直接丢弃（避免「系统」「版本」「12」造成误报）
func normalizeTokenWeights(text string) map[string]float64 {
	out := map[string]float64{}
	text = strings.ToLower(strings.TrimSpace(text))
	if text == "" {
		return out
	}
	var word strings.Builder
	var cjk []rune
	flushWord := func() {
		if word.Len() == 0 {
			return
		}
		raw := word.String()
		word.Reset()
		if weight, ok := tokenWeight(raw); ok {
			if prev, exists := out[raw]; !exists || weight > prev {
				out[raw] = weight
			}
		}
	}
	flushCJK := func() {
		cjk = nil
	}
	for _, r := range text {
		if isCJK(r) {
			flushWord()
			cjk = append(cjk, r)
			if len(cjk) == 2 {
				bg := string(cjk)
				if !genericCJKBigrams[bg] {
					if _, exists := out[bg]; !exists {
						out[bg] = 0.5
					}
				}
				cjk = cjk[1:]
			}
			continue
		}
		// ASCII 单词或标点都会打断中文连续片段，避免跨标点拼出假二元组。
		flushCJK()
		if isTokenChar(r) {
			word.WriteRune(r)
		} else {
			flushWord()
		}
	}
	flushWord()
	return out
}

// tokenWeight 给 ASCII 词定权重；返回 false 表示丢弃。
func tokenWeight(raw string) (float64, bool) {
	if raw == "" {
		return 0, false
	}
	hasDigit, hasLetter := false, false
	for _, r := range raw {
		if r >= '0' && r <= '9' {
			hasDigit = true
		}
		if r >= 'a' && r <= 'z' {
			hasLetter = true
		}
	}
	if hasDigit {
		// 纯数字 / 日期片段直接丢；版本号（v1、v2）与短编号也丢，只留 4 位以上且含字母的产品名。
		if !hasLetter || len(raw) < 4 || (raw[0] == 'v' && len(raw) <= 4) {
			return 0, false
		}
		return 1.0, true
	}
	if !hasLetter || genericEnglishTokens[raw] {
		return 0, false
	}
	switch {
	case len(raw) >= 5:
		return 2.0, true
	case len(raw) >= 3:
		return 1.0, true
	default:
		// 1 字母丢弃；2 字母（如 ui/ai/go/os/db/ml/rss）保留弱权重，单靠它不会触发。
		if len(raw) == 2 {
			return 0.5, true
		}
		return 0, false
	}
}

func isCJK(r rune) bool {
	return r >= 0x4E00 && r <= 0x9FFF
}

func isTokenChar(r rune) bool {
	return (r >= 'a' && r <= 'z') || (r >= 'A' && r <= 'Z') || (r >= '0' && r <= '9')
}

func entryTokenSet(entry model.Entry, tags []repository.EntryTag) map[string]float64 {
	var parts []string
	if entry.Title != nil {
		parts = append(parts, *entry.Title)
	}
	if entry.Content != nil {
		// 正文是 HTML：先去标签再截前 200 字，避免 class/href/img/tag 等标签属性成为「命中词」。
		parts = append(parts, truncateText(sanitizer.StripTags(*entry.Content), 200))
	}
	if entry.Author != nil {
		parts = append(parts, *entry.Author)
	}
	for _, t := range tags {
		parts = append(parts, t.Tag.Name)
	}
	merged := strings.Join(parts, " ")
	return normalizeTokenWeights(merged)
}

// memoryItemTokens 用记忆标题（无标题才退回摘要）与声明的关键词参与匹配。
// 不把长正文 / Source / 来源标签算进来：长正文里偶然出现的 GitHub、性能、版本等词会把无关文章误标成命中。
func memoryItemTokens(item plugin.MemoryItem) map[string]float64 {
	text := strings.TrimSpace(item.Title)
	if text == "" {
		text = strings.TrimSpace(item.Summary)
	}
	merged := strings.Join([]string{text, strings.Join(item.Keywords, " ")}, " ")
	return normalizeTokenWeights(merged)
}

func truncateText(s string, n int) string {
	if len([]rune(s)) <= n {
		return s
	}
	return string([]rune(s)[:n])
}

// genericEnglishTokens 仅过滤公共功能词与软文/元数据泛词；产品名、协议名、缩写不在此列。
var genericEnglishTokens = map[string]bool{
	"about": true, "after": true, "again": true, "all": true, "also": true, "and": true,
	"any": true, "app": true, "apps": true, "are": true, "article": true, "back": true,
	"been": true, "before": true, "being": true, "best": true, "between": true, "big": true,
	"but": true, "can": true, "china": true, "chinese": true, "code": true, "community": true,
	"company": true, "content": true, "could": true, "daily": true, "data": true, "day": true,
	"design": true, "dev": true, "developer": true, "each": true, "easy": true, "english": true,
	"even": true, "every": true, "far": true, "few": true, "file": true, "files": true, "first": true,
	"for": true, "free": true, "from": true, "get": true, "global": true, "good": true, "guide": true,
	"has": true, "have": true, "her": true, "here": true, "high": true, "his": true, "how": true,
	"http": true, "https": true, "into": true, "its": true, "just": true, "last": true, "like": true,
	"list": true, "long": true, "low": true, "make": true, "many": true, "may": true, "maybe": true,
	"model": true, "models": true, "month": true, "more": true, "most": true, "much": true, "net": true,
	"network": true, "new": true, "news": true, "next": true, "note": true, "notes": true, "now": true,
	"off": true, "official": true, "often": true, "one": true, "only": true, "open": true, "org": true,
	"other": true, "our": true, "out": true, "over": true, "own": true, "per": true, "post": true,
	"product": true, "project": true, "projects": true, "release": true, "report": true, "review": true,
	"same": true, "service": true, "services": true, "she": true, "short": true, "should": true,
	"small": true, "software": true, "some": true, "still": true, "such": true, "system": true,
	"team": true, "tech": true, "technology": true, "test": true, "tests": true, "than": true, "that": true,
	"the": true, "their": true, "them": true, "then": true, "there": true, "these": true, "they": true,
	"this": true, "those": true, "through": true, "tips": true, "today": true, "too": true, "tool": true,
	"tools": true, "top": true, "tutorial": true, "two": true, "update": true, "updated": true, "use": true,
	"used": true, "user": true, "users": true, "using": true, "version": true, "very": true, "via": true,
	"com": true, "github": true, "html": true, "image": true, "images": true, "img": true, "tag": true,
	"tags": true, "url": true, "uri": true, "way": true, "week": true, "well": true, "were": true, "what": true, "when": true, "where": true,
	"which": true, "while": true, "who": true, "why": true, "will": true, "with": true, "without": true,
	"world": true, "would": true, "www": true, "year": true, "yet": true, "you": true, "your": true,
	"is": true, "to": true, "of": true, "in": true, "on": true, "at": true, "by": true, "or": true,
	"an": true, "as": true, "me": true, "my": true, "it": true, "we": true, "be": true, "do": true,
	"no": true, "so": true, "up": true, "if": true, "he": true, "id": true, "vs": true, "etc": true,
	"pm": true, "am": true, "ok": true, "pc": true,
}

// genericCJKBigrams 过滤最常见的元数据/软文/功能泛词，避免「设计」「系统」「版本」「日报」这类词单独或两两拼凑误报。
var genericCJKBigrams = map[string]bool{
	"版本": true, "日报": true, "发布": true, "更新": true, "系统": true, "设计": true,
	"内容": true, "文章": true, "问题": true, "功能": true, "使用": true, "支持": true,
	"方法": true, "方式": true, "工具": true, "软件": true, "产品": true, "数据": true,
	"模型": true, "项目": true, "服务": true, "技术": true, "用户": true, "时间": true,
	"今天": true, "今年": true, "目前": true, "已经": true, "可以": true, "一个": true,
	"这个": true, "我们": true, "你的": true, "正在": true, "通过": true, "来自": true,
	"进行": true, "以及": true, "还是": true, "就是": true, "没有": true, "什么": true,
	"怎么": true, "为什么": true, "关于": true, "之后": true, "之前": true, "里面": true,
	"这里": true, "上面": true, "下面": true, "时候": true, "不是": true, "但是": true,
	"因为": true, "所以": true, "如果": true, "然后": true, "或者": true, "而且": true,
	"并且": true, "为了": true, "需要": true, "可能": true, "应该": true, "能够": true,
	"所有": true, "这些": true, "那些": true, "一些": true, "很多": true, "更多": true,
	"最新": true, "升级": true, "测试": true, "运行": true, "文件": true, "网络": true,
	"连接": true, "设置": true, "打开": true, "选择": true, "查看": true, "下载": true,
	"安装": true, "开始": true, "结束": true, "现在": true, "如何": true, "对于": true,
	"比较": true, "非常": true, "确实": true, "感觉": true, "知道": true, "发现": true,
	"看到": true, "出现": true, "包括": true, "主要": true, "其他": true, "另外": true,
	"同时": true, "不过": true, "还有": true, "甚至": true, "比如": true, "例如": true,
	"其中": true, "作为": true, "根据": true, "基于": true, "针对": true, "以便": true,
	"从而": true, "因此": true, "此外": true, "当前": true, "近期": true, "最近": true,
	"过去": true, "未来": true, "每天": true, "部分": true, "全部": true, "不同": true,
	"相同": true, "简单": true, "重要": true, "直接": true, "实际": true, "具体": true,
	"真正": true, "完全": true, "基本": true, "一般": true, "普通": true, "常见": true,
	"免费": true, "开源": true, "官方": true, "社区": true, "个人": true, "团队": true,
	"企业": true, "行业": true, "市场": true, "世界": true, "国内": true, "国外": true,
	"全球": true, "上的": true, "中的": true, "之一": true, "之上": true,
	"之下": true, "实测": true, "性能": true, "新版本": true,
}
