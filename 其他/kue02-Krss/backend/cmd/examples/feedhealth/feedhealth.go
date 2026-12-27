// Package feedhealth 示例插件「订阅源健康检查」。
//
// 它与任何具体主题无关，只做一件事：证明 K0 的宿主通用设施够用一个真实插件用 ——
//
//   - 设置页一个入口（统一形状的 area 贡献，宿主渲染）；
//   - 异步列表（宿主负责输入框 → 调动作 → loading / empty / error / 结果，插件只回 {items,total}）；
//   - 行内动作（重新探测：结果就地替换那一行；详情：宿主开模态框，内容是声明式组件树）；
//   - 三态（loading / empty / error 的文案与图标由贡献声明，渲染由宿主做）；
//   - 中英 i18n（字典在 plugin.json，宿主下发；动态文案插件按 req.Lang 选）；
//   - 宿主代抓（插件不碰网络：sdk.Host.Net → 宿主按白名单、逐域名授权、限速、审计代抓）。
//
// 它是**外部插件**（独立进程），不在宿主内置。
package feedhealth

import (
	"context"
	_ "embed"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/kue02/krss/sdk"
	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
)

//go:embed plugin.json
var manifestRaw []byte

// Manifest 插件包里的 plugin.json。宿主读磁盘上同一份文件；插件自己 embed 同一份，
// 所以字典、area 贡献、声明的域名只有**一个出处**，不会两处各写一遍然后走样。
type Manifest struct {
	ID          string                       `json:"id"`
	Name        string                       `json:"name"`
	Version     string                       `json:"version"`
	Transport   string                       `json:"transport"`
	Entrypoint  string                       `json:"entrypoint"`
	Permissions []string                     `json:"permissions"`
	Network     *plugin.NetworkConfig        `json:"network"`
	Areas       []plugin.AreaContribution    `json:"areas"`
	I18n        map[string]map[string]string `json:"i18n"`
}

// LoadManifest 解析 embed 进来的 plugin.json。
func LoadManifest() (Manifest, error) {
	var out Manifest
	if err := json.Unmarshal(manifestRaw, &out); err != nil {
		return Manifest{}, fmt.Errorf("feed-health: plugin.json 解析失败: %w", err)
	}
	return out, nil
}

var manifest = func() Manifest {
	out, err := LoadManifest()
	if err != nil {
		panic(err)
	}
	return out
}()

const (
	// maxFeeds 一次检查最多探测几个订阅源（别把宿主代抓当爬虫用）。
	maxFeeds = 20
	// maxConcurrent 同时探测几个。
	maxConcurrent = 8
	// probeTimeout 单个订阅源的探测上限（宿主代抓自己还有 20s 上限）。
	probeTimeout = 6 * time.Second
	// checkBudget 一次整表检查的总预算。宿主 → 插件的动作调用有 15s 传输上限
	// （sdk/plugin/remote.go 的 remoteRequestTimeout），插件必须在这个时间内答话，
	// 否则宿主按「插件没有响应」报 502 —— 慢订阅源再慢也不能把整次检查拖过线。
	checkBudget = 11 * time.Second
	// noteLimit 错误原话最多留多少字符（别把整页 HTML 塞进列表）。
	noteLimit = 120
)

// 探测结论。
const (
	outcomeOK          = "ok"
	outcomeWarn        = "warn"
	outcomeError       = "error"
	outcomeDenied      = "denied"
	outcomeRateLimited = "ratelimited"
)

// probe 一次探测的结果（详情模态框用）。
type probe struct {
	FeedID      int64
	URL         string
	Outcome     string
	Status      int
	ContentType string
	Size        int64
	Elapsed     time.Duration
	Items       int
	Note        string
	CheckedAt   time.Time
}

// Plugin 订阅源健康检查插件。
type Plugin struct {
	host *sdk.Host
	mu   sync.Mutex
	last map[int64]probe
}

// New 造插件实例（宿主 spawn 时用；宿主通道从环境变量读）。
func New() plugin.Plugin { return NewWithHost(sdk.NewHost()) }

// NewWithHost 指定宿主通道（测试用：把 KRSS_PLUGIN_API 指到假的宿主上）。
func NewWithHost(host *sdk.Host) *Plugin {
	return &Plugin{host: host, last: make(map[int64]probe)}
}

func (p *Plugin) Meta() plugin.Meta {
	return plugin.Meta{
		ID:          manifest.ID,
		Name:        manifest.Name,
		Version:     manifest.Version,
		Description: "逐个探测订阅源是否可达、返回码、耗时与条目数（K0 示例插件：证明宿主通用设施够用）。",
		Transport:   plugin.TransportHTTP,
		Permissions: manifest.Permissions,
	}
}

func (p *Plugin) Actions() []plugin.Action {
	return []plugin.Action{checkAction{p}, recheckAction{p}, detailAction{p}}
}

func (p *Plugin) SettingsSections() []plugin.SettingsSection { return nil }
func (p *Plugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (p *Plugin) FetchClassifiers() []plugin.FetchClassifier { return nil }

// AreaContributions 统一形状的界面贡献（与 plugin.json 同一份）。
func (p *Plugin) AreaContributions() []plugin.AreaContribution { return manifest.Areas }

// t 按语言取字典里的文案：缺失键回落成 key 本身（与宿主解析 {"$t":"key"} 的口径一致）。
func t(lang, key string) string {
	if dict, ok := manifest.I18n[lang]; ok {
		if text, ok := dict[key]; ok && strings.TrimSpace(text) != "" {
			return text
		}
	}
	if text, ok := manifest.I18n["zh"][key]; ok && strings.TrimSpace(text) != "" {
		return text
	}
	return key
}

func langOf(raw string) string {
	if lang := plugin.NormalizeLang(raw); lang != "" {
		return lang
	}
	return "zh"
}

// ---------------------------------------------------------------- 动作

// checkAction 数据源查询：按输入框筛选订阅源，逐个让宿主代抓。
type checkAction struct{ p *Plugin }

func (a checkAction) ID() string    { return "check" }
func (a checkAction) Label() string { return "检查订阅源健康" }
func (a checkAction) Fields() []plugin.Field {
	return []plugin.Field{{Key: "query", Label: "筛选（名称或域名）", Type: "text"}}
}

// Execute 规则引擎直接调用：没有界面上下文与订阅列表，做不了事（界面直调走 Invoke）。
func (a checkAction) Execute(context.Context, plugin.ActionRequest) error {
	return errors.New("feed-health: check 只能在设置页的界面里调用")
}

func (a checkAction) Invoke(ctx context.Context, req plugin.InvokeRequest) (plugin.InvokeResult, error) {
	lang := langOf(req.Lang)
	if len(req.Feeds) == 0 {
		// 拿不到订阅：要么没有订阅，要么 feeds:read 没授权。用一次代抓探测区分：
		// 宿主拒了（未授权）就报错让宿主渲染 error 态，否则就是真的没有订阅（empty 态）。
		if err := a.p.probeGrant(ctx, lang); err != nil {
			return plugin.InvokeResult{}, err
		}
		return dataResult(nil)
	}
	feeds := matchFeeds(req.Feeds, req.Query)
	if len(feeds) > maxFeeds {
		feeds = feeds[:maxFeeds]
	}
	ctx, cancel := context.WithTimeout(ctx, checkBudget)
	defer cancel()
	return dataResult(a.p.probeAll(ctx, feeds, lang))
}

// recheckAction 行内动作：重新探测被点的那一行，结果就地替换。
type recheckAction struct{ p *Plugin }

func (a recheckAction) ID() string    { return "recheck" }
func (a recheckAction) Label() string { return "重新探测" }
func (a recheckAction) Fields() []plugin.Field {
	return nil
}

func (a recheckAction) Execute(context.Context, plugin.ActionRequest) error {
	return errors.New("feed-health: recheck 只能在设置页的界面里调用")
}

func (a recheckAction) Invoke(ctx context.Context, req plugin.InvokeRequest) (plugin.InvokeResult, error) {
	lang := langOf(req.Lang)
	feed, err := feedFromPayload(req, lang)
	if err != nil {
		return plugin.InvokeResult{}, err
	}
	return dataResult([]plugin.DataItem{a.p.probeOne(ctx, feed, lang)})
}

// detailAction 行内动作：打开宿主模态框，内容是声明式组件树（不传 HTML）。
type detailAction struct{ p *Plugin }

func (a detailAction) ID() string    { return "detail" }
func (a detailAction) Label() string { return "详情" }
func (a detailAction) Fields() []plugin.Field {
	return nil
}

func (a detailAction) Execute(context.Context, plugin.ActionRequest) error {
	return errors.New("feed-health: detail 只能在设置页的界面里调用")
}

func (a detailAction) Invoke(ctx context.Context, req plugin.InvokeRequest) (plugin.InvokeResult, error) {
	lang := langOf(req.Lang)
	feed, err := feedFromPayload(req, lang)
	if err != nil {
		return plugin.InvokeResult{}, err
	}
	res, ok := a.p.cached(feed.ID)
	if !ok {
		res = a.p.probe(ctx, feed)
		a.p.remember(res)
	}
	modal := plugin.ModalSpec{
		Title: plugin.Plain(t(lang, "detail.title")),
		Icon:  "info",
		Size:  "md",
		Body: []plugin.ComponentNode{
			{Type: plugin.ComponentAlert, Props: map[string]any{
				"tone":        toneOf(res.Outcome),
				"title":       t(lang, "detail.summary"),
				"description": statusText(res, lang),
			}},
			{Type: plugin.ComponentList, Children: []plugin.ComponentNode{
				kvNode(t(lang, "detail.url"), res.URL),
				kvNode(t(lang, "detail.status"), orNone(res.Status > 0, fmt.Sprintf("HTTP %d", res.Status), lang)),
				kvNode(t(lang, "detail.contentType"), orNone(res.ContentType != "", res.ContentType, lang)),
				kvNode(t(lang, "detail.size"), orNone(res.Size > 0, humanSize(res.Size), lang)),
				kvNode(t(lang, "detail.elapsed"), fmt.Sprintf("%d ms", res.Elapsed.Milliseconds())),
				kvNode(t(lang, "detail.items"), orNone(res.Outcome == outcomeOK || res.Outcome == outcomeWarn, strconv.Itoa(res.Items), lang)),
				kvNode(t(lang, "detail.checkedAt"), res.CheckedAt.Local().Format("2006-01-02 15:04:05")),
			}},
		},
	}
	raw, err := json.Marshal(modal)
	if err != nil {
		return plugin.InvokeResult{}, err
	}
	return plugin.InvokeResult{Kind: plugin.ResultKindModal, Payload: raw}, nil
}

// ---------------------------------------------------------------- 取数与探测

func dataResult(items []plugin.DataItem) (plugin.InvokeResult, error) {
	if items == nil {
		items = []plugin.DataItem{}
	}
	raw, err := json.Marshal(plugin.DataPayload{Items: items, Total: len(items)})
	if err != nil {
		return plugin.InvokeResult{}, err
	}
	return plugin.InvokeResult{Kind: plugin.ResultKindData, Payload: raw}, nil
}

// matchFeeds 按输入框内容筛订阅源（名称或域名，不分大小写）；空查询 = 全部。
func matchFeeds(feeds []model.Feed, query string) []model.Feed {
	query = strings.ToLower(strings.TrimSpace(query))
	out := make([]model.Feed, 0, len(feeds))
	for _, feed := range feeds {
		if query == "" ||
			strings.Contains(strings.ToLower(feed.Title), query) ||
			strings.Contains(strings.ToLower(feed.URL), query) {
			out = append(out, feed)
		}
	}
	return out
}

// feedFromPayload 从行内动作的 payload（被点那一行的 {key, props}）找回订阅源。
func feedFromPayload(req plugin.InvokeRequest, lang string) (model.Feed, error) {
	if len(req.Feeds) == 0 {
		return model.Feed{}, errors.New(t(lang, "err.noFeeds"))
	}
	var payload struct {
		Key string `json:"key"`
	}
	if len(req.Payload) > 0 {
		if err := json.Unmarshal(req.Payload, &payload); err != nil {
			return model.Feed{}, errors.New(t(lang, "err.feedNotFound"))
		}
	}
	id, err := strconv.ParseInt(strings.TrimSpace(payload.Key), 10, 64)
	if err != nil {
		return model.Feed{}, errors.New(t(lang, "err.feedNotFound"))
	}
	for _, feed := range req.Feeds {
		if feed.ID == id {
			return feed, nil
		}
	}
	return model.Feed{}, errors.New(t(lang, "err.feedNotFound"))
}

// probeGrant 订阅列表为空时探一下「宿主让不让代抓」：拒了就是未授权（error 态），其它情况当没有订阅。
func (p *Plugin) probeGrant(ctx context.Context, lang string) error {
	hosts := plugin.NormalizeHosts(nil)
	if manifest.Network != nil {
		hosts = plugin.NormalizeHosts(manifest.Network.Hosts)
	}
	if len(hosts) == 0 {
		return errors.New(t(lang, "err.noHosts"))
	}
	ctx, cancel := context.WithTimeout(ctx, probeTimeout)
	defer cancel()
	_, err := p.host.Net(ctx, plugin.NetRequest{URL: "https://" + hosts[0] + "/", Method: "GET"})
	if err == nil {
		return nil
	}
	var hostErr *sdk.HostError
	if errors.As(err, &hostErr) && hostErr.NotGranted() {
		return errors.New(t(lang, "err.notGranted"))
	}
	return nil
}

func (p *Plugin) probeAll(ctx context.Context, feeds []model.Feed, lang string) []plugin.DataItem {
	rows := make([]plugin.DataItem, len(feeds))
	sem := make(chan struct{}, maxConcurrent)
	var wg sync.WaitGroup
	for i, feed := range feeds {
		wg.Add(1)
		go func(i int, feed model.Feed) {
			defer wg.Done()
			sem <- struct{}{}
			defer func() { <-sem }()
			rows[i] = p.probeOne(ctx, feed, lang)
		}(i, feed)
	}
	wg.Wait()
	return rows
}

func (p *Plugin) probeOne(ctx context.Context, feed model.Feed, lang string) plugin.DataItem {
	res := p.probe(ctx, feed)
	p.remember(res)
	return plugin.DataItem{
		Key: strconv.FormatInt(feed.ID, 10),
		Props: map[string]any{
			"title":     titleOf(feed),
			"subtitle":  subtitleOf(res, lang),
			"badge":     map[string]any{"$t": "status." + res.Outcome},
			"badgeTone": toneOf(res.Outcome),
		},
	}
}

// probe 让宿主代抓一次订阅源并判读结果。插件自己不发任何网络请求。
func (p *Plugin) probe(ctx context.Context, feed model.Feed) probe {
	res := probe{FeedID: feed.ID, URL: feed.URL, Outcome: outcomeError, CheckedAt: time.Now()}
	if strings.TrimSpace(feed.URL) == "" {
		res.Note = "empty url"
		return res
	}
	callCtx, cancel := context.WithTimeout(ctx, probeTimeout)
	defer cancel()
	start := time.Now()
	resp, err := p.host.Net(callCtx, plugin.NetRequest{
		URL:    feed.URL,
		Method: "GET",
		// FeedID 让宿主按该订阅生效的代理出网（与 RSS 抓取同一套解析）。
		FeedID: feed.ID,
		// 订阅源是 XML / JSON（application/xml 等），不在宿主的「文本类」白名单里：
		// 走 F2 的二进制通道，宿主按 base64 + contentType + size 回，插件自己解码。
		ResponseEncoding: plugin.NetEncodingBase64,
		Headers:          map[string]string{"Accept": "application/rss+xml, application/atom+xml, application/xml, text/xml;q=0.9, application/json;q=0.8, */*;q=0.7"},
	})
	res.Elapsed = time.Since(start)
	if err != nil {
		var hostErr *sdk.HostError
		switch {
		case errors.As(err, &hostErr) && hostErr.NotGranted():
			res.Outcome = outcomeDenied
			res.Note = hostErr.Reason
		case errors.As(err, &hostErr) && hostErr.RateLimited():
			res.Outcome = outcomeRateLimited
			res.Note = hostErr.Reason
		default:
			res.Outcome = outcomeError
			res.Note = truncate(err.Error(), noteLimit)
		}
		return res
	}
	res.Status = resp.Status
	res.ContentType = resp.ContentType
	res.Size = resp.Size
	body, decodeErr := decodeBody(resp)
	if decodeErr != nil {
		res.Outcome = outcomeError
		res.Note = truncate("base64: "+decodeErr.Error(), noteLimit)
		return res
	}
	res.Items = countItems(body)
	switch {
	case resp.Status < 200 || resp.Status >= 300:
		res.Outcome = outcomeError
		res.Note = fmt.Sprintf("HTTP %d", resp.Status)
	case !looksLikeFeed(resp.ContentType):
		res.Outcome = outcomeWarn
		res.Note = t("zh", "row.notFeed")
	case res.Items == 0:
		res.Outcome = outcomeWarn
		res.Note = "0"
	default:
		res.Outcome = outcomeOK
	}
	return res
}

func (p *Plugin) remember(res probe) {
	p.mu.Lock()
	defer p.mu.Unlock()
	p.last[res.FeedID] = res
}

func (p *Plugin) cached(feedID int64) (probe, bool) {
	p.mu.Lock()
	defer p.mu.Unlock()
	res, ok := p.last[feedID]
	return res, ok
}

// ---------------------------------------------------------------- 文案与格式

func titleOf(feed model.Feed) string {
	if title := strings.TrimSpace(feed.Title); title != "" {
		return title
	}
	return feed.URL
}

func subtitleOf(res probe, lang string) string {
	switch res.Outcome {
	case outcomeOK, outcomeWarn:
		return fmt.Sprintf("HTTP %d · %d ms · %d %s", res.Status, res.Elapsed.Milliseconds(), res.Items, t(lang, "unit.items"))
	case outcomeDenied:
		return t(lang, "row.denied")
	case outcomeRateLimited:
		return t(lang, "row.rateLimited")
	default:
		if strings.TrimSpace(res.Note) != "" {
			return res.Note
		}
		return t(lang, "status.error")
	}
}

// statusText 详情模态框顶部提示条里的一句话。
func statusText(res probe, lang string) string {
	if res.Outcome == outcomeWarn && res.Note != "" && res.Note != "0" {
		return res.Note
	}
	return t(lang, "status."+res.Outcome)
}

func toneOf(outcome string) string {
	switch outcome {
	case outcomeOK:
		return "success"
	case outcomeWarn:
		return "warning"
	case outcomeDenied, outcomeRateLimited:
		return "warning"
	default:
		return "danger"
	}
}

func kvNode(label, value string) plugin.ComponentNode {
	return plugin.ComponentNode{
		Type:  plugin.ComponentListItem,
		Props: map[string]any{"title": label, "subtitle": value},
	}
}

func orNone(ok bool, value, lang string) string {
	if !ok || strings.TrimSpace(value) == "" {
		return t(lang, "detail.none")
	}
	return value
}

func humanSize(size int64) string {
	switch {
	case size >= 1<<20:
		return fmt.Sprintf("%.1f MB", float64(size)/(1<<20))
	case size >= 1<<10:
		return fmt.Sprintf("%.1f KB", float64(size)/(1<<10))
	default:
		return fmt.Sprintf("%d B", size)
	}
}

func truncate(value string, limit int) string {
	value = strings.TrimSpace(value)
	if len(value) <= limit {
		return value
	}
	return value[:limit] + "…"
}

// decodeBody 取响应体：宿主按 base64 回二进制响应（F2 的二进制通道）；文本响应直接用。
func decodeBody(resp plugin.NetResponse) (string, error) {
	if resp.Encoding != plugin.NetEncodingBase64 {
		return resp.Body, nil
	}
	raw, err := base64.StdEncoding.DecodeString(resp.BodyBase64)
	if err != nil {
		return "", err
	}
	return string(raw), nil
}

// countItems 数订阅正文里的条目：JSON Feed 数 items 数组，RSS/Atom 数 <item> / <entry>。
// 粗略但够「有没有内容」的判断。
func countItems(body string) int {
	if trimmed := strings.TrimSpace(body); strings.HasPrefix(trimmed, "{") {
		var doc struct {
			Items []json.RawMessage `json:"items"`
		}
		if json.Unmarshal([]byte(trimmed), &doc) == nil {
			return len(doc.Items)
		}
	}
	lower := strings.ToLower(body)
	return strings.Count(lower, "<item") + strings.Count(lower, "<entry")
}

func looksLikeFeed(contentType string) bool {
	lower := strings.ToLower(contentType)
	for _, marker := range []string{"xml", "rss", "atom", "json", "text/"} {
		if strings.Contains(lower, marker) {
			return true
		}
	}
	return false
}
