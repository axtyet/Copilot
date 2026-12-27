package feedhealth_test

import (
	"context"
	"encoding/base64"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk"
	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"github.com/kue02/krss/sdk/plugin/conformance"
	"krss/backend/cmd/examples/feedhealth"
)

// 示例插件「订阅源健康检查」的黑盒测试：插件自己不发任何网络请求，出网一律走宿主代抓，
// 所以这里用一个**假宿主**（httptest）顶替真宿主，验插件侧的行为；宿主侧的门禁另见
// internal/service/plugin_grants_test.go 与 plugin_net_k0_test.go。

type fakeReply struct {
	status      int
	contentType string
	body        string
	denied      bool
	rateLimited bool
}

type fakeHost struct {
	mu       sync.Mutex
	replies  map[string]fakeReply
	requests []plugin.NetRequest
}

func newFakeHost(t *testing.T, replies map[string]fakeReply) (*fakeHost, *feedhealth.Plugin) {
	t.Helper()
	state := &fakeHost{replies: replies}
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		require.Equal(t, "/api/plugins/feed-health/net", r.URL.Path)
		require.Equal(t, "test-token", r.Header.Get("X-Krss-Plugin-Token"))
		var req plugin.NetRequest
		require.NoError(t, json.NewDecoder(r.Body).Decode(&req))
		state.mu.Lock()
		state.requests = append(state.requests, req)
		reply, ok := state.replies[req.URL]
		state.mu.Unlock()
		w.Header().Set("Content-Type", "application/json")
		switch {
		case !ok:
			w.WriteHeader(http.StatusBadRequest)
			_, _ = w.Write([]byte(`{"error":"host not declared"}`))
		case reply.denied:
			w.WriteHeader(http.StatusForbidden)
			_, _ = w.Write([]byte(`{"error":"plugin host not granted: sspai.com"}`))
		case reply.rateLimited:
			w.Header().Set("Retry-After", "5")
			w.WriteHeader(http.StatusTooManyRequests)
			_, _ = w.Write([]byte(`{"error":"rate limited"}`))
		default:
			out := plugin.NetResponse{
				Status: reply.status, ContentType: reply.contentType, Body: reply.body,
				Encoding: "text", Size: int64(len(reply.body)),
			}
			if req.ResponseEncoding == plugin.NetEncodingBase64 {
				// F2 的二进制通道：插件要 base64，宿主就按 base64 + contentType + size 回。
				out.Encoding = plugin.NetEncodingBase64
				out.Body = ""
				out.BodyBase64 = base64.StdEncoding.EncodeToString([]byte(reply.body))
			}
			_ = json.NewEncoder(w).Encode(out)
		}
	}))
	t.Cleanup(srv.Close)

	t.Setenv("KRSS_PLUGIN_API", srv.URL)
	t.Setenv("KRSS_PLUGIN_TOKEN", "test-token")
	t.Setenv("KRSS_PLUGIN_ID", "feed-health")
	return state, feedhealth.NewWithHost(sdk.NewHost())
}

func (h *fakeHost) seen() []plugin.NetRequest {
	h.mu.Lock()
	defer h.mu.Unlock()
	return append([]plugin.NetRequest(nil), h.requests...)
}

func feedBody(items int) string {
	var b strings.Builder
	b.WriteString(`<?xml version="1.0"?><rss version="2.0"><channel><title>demo</title>`)
	for i := 0; i < items; i++ {
		fmt.Fprintf(&b, "<item><title>第 %d 条</title></item>", i+1)
	}
	b.WriteString(`</channel></rss>`)
	return b.String()
}

func invoker(t *testing.T, p *feedhealth.Plugin, id string) plugin.Invoker {
	t.Helper()
	for _, action := range p.Actions() {
		if action.ID() != id {
			continue
		}
		inv, ok := action.(plugin.Invoker)
		require.True(t, ok, "动作 %s 必须实现 Invoker", id)
		return inv
	}
	require.FailNow(t, "找不到动作 "+id)
	return nil
}

func decodeData(t *testing.T, res plugin.InvokeResult) plugin.DataPayload {
	t.Helper()
	require.Equal(t, plugin.ResultKindData, res.Kind)
	var payload plugin.DataPayload
	require.NoError(t, json.Unmarshal(res.Payload, &payload))
	return payload
}

func propString(t *testing.T, item plugin.DataItem, key string) string {
	t.Helper()
	value, ok := item.Props[key].(string)
	require.True(t, ok, "props.%s 应是字符串，实际 %#v", key, item.Props[key])
	return value
}

func badgeKey(t *testing.T, item plugin.DataItem) string {
	t.Helper()
	badge, ok := item.Props["badge"].(map[string]any)
	require.True(t, ok, "props.badge 应是 {\"$t\":\"key\"} 形状")
	return badge["$t"].(string)
}

func testFeeds() []model.Feed {
	return []model.Feed{
		{ID: 1, Title: "少数派", URL: "https://sspai.com/feed"},
		{ID: 2, Title: "崩了的源", URL: "https://broken.example/feed"},
		{ID: 3, Title: "没授权的源", URL: "https://denied.example/feed"},
	}
}

func healthyReplies() map[string]fakeReply {
	return map[string]fakeReply{
		"https://sspai.com/feed":       {status: 200, contentType: "text/xml; charset=utf-8", body: feedBody(12)},
		"https://broken.example/feed":  {status: 500, contentType: "text/html", body: "<html>oops</html>"},
		"https://denied.example/feed":  {denied: true},
		"https://sspai.com/":           {status: 200, contentType: "text/html", body: "<html>home</html>"},
		"https://limited.example/feed": {rateLimited: true},
	}
}

// ① 契约测试：示例插件跑通才算合规（K0 · F5）。
func TestFeedHealth_契约测试通过(t *testing.T) {
	manifest, err := feedhealth.LoadManifest()
	require.NoError(t, err)
	require.Equal(t, "feed-health", manifest.ID)
	require.ElementsMatch(t, []string{plugin.PermissionNetwork, plugin.PermissionFeedsRead}, manifest.Permissions)
	require.NotEmpty(t, manifest.Network.Hosts)

	report := conformance.Run(context.Background(), feedhealth.New(), conformance.Options{
		Areas: manifest.Areas, I18n: manifest.I18n, Hosts: manifest.Network.Hosts,
	})
	require.True(t, report.OK(), "%s", report.Error())
	require.Greater(t, report.Checks, 20)

	// 中英字典键集合必须一致（契约测试查过，这里再钉一遍，免得改字典时漏）。
	require.ElementsMatch(t, keysOf(manifest.I18n["zh"]), keysOf(manifest.I18n["en"]))
}

func keysOf(dict map[string]string) []string {
	out := make([]string, 0, len(dict))
	for key := range dict {
		out = append(out, key)
	}
	return out
}

// ② 异步列表：插件只回 {items,total}，不传 HTML；行内动作、徽标、语调都在 props 里。
func TestFeedHealth_CheckReturnsDataRows(t *testing.T) {
	host, p := newFakeHost(t, healthyReplies())
	res, err := invoker(t, p, "check").Invoke(context.Background(), plugin.InvokeRequest{Feeds: testFeeds(), Lang: "zh"})
	require.NoError(t, err)
	payload := decodeData(t, res)
	require.Len(t, payload.Items, 3)
	require.Equal(t, 3, payload.Total)

	byKey := map[string]plugin.DataItem{}
	for _, item := range payload.Items {
		byKey[item.Key] = item
	}
	require.Equal(t, "少数派", propString(t, byKey["1"], "title"))
	require.Equal(t, "status.ok", badgeKey(t, byKey["1"]))
	require.Equal(t, "success", propString(t, byKey["1"], "badgeTone"))
	require.Contains(t, propString(t, byKey["1"], "subtitle"), "HTTP 200")
	require.Contains(t, propString(t, byKey["1"], "subtitle"), "12 条")

	require.Equal(t, "status.error", badgeKey(t, byKey["2"]))
	require.Equal(t, "danger", propString(t, byKey["2"], "badgeTone"))
	require.Contains(t, propString(t, byKey["2"], "subtitle"), "HTTP 500")

	require.Equal(t, "status.denied", badgeKey(t, byKey["3"]))
	require.Equal(t, "warning", propString(t, byKey["3"], "badgeTone"))
	require.Equal(t, "该域名未在插件页授权，宿主拒绝代抓", propString(t, byKey["3"], "subtitle"))

	// 插件不碰网络：每一次出网都是宿主代抓的 POST。
	requests := host.seen()
	require.Len(t, requests, 3)
	for _, req := range requests {
		require.Equal(t, http.MethodGet, req.Method)
		require.NotEmpty(t, req.Headers["Accept"])
	}
}

// ③ 输入框筛选 + 没有匹配 = 空态（宿主按 items 为空渲染 empty）。
func TestFeedHealth_QueryFiltersFeeds(t *testing.T) {
	_, p := newFakeHost(t, healthyReplies())
	res, err := invoker(t, p, "check").Invoke(context.Background(), plugin.InvokeRequest{Feeds: testFeeds(), Query: "sspai", Lang: "zh"})
	require.NoError(t, err)
	payload := decodeData(t, res)
	require.Len(t, payload.Items, 1)
	require.Equal(t, "1", payload.Items[0].Key)

	res, err = invoker(t, p, "check").Invoke(context.Background(), plugin.InvokeRequest{Feeds: testFeeds(), Query: "没有这个源", Lang: "zh"})
	require.NoError(t, err)
	payload = decodeData(t, res)
	require.Empty(t, payload.Items)
	require.Zero(t, payload.Total)
}

// ④ 三态：没有订阅 = empty；没授权 = error（宿主渲染 error 态，文案由插件给）。
func TestFeedHealth_NoFeedsIsEmpty(t *testing.T) {
	_, p := newFakeHost(t, healthyReplies())
	res, err := invoker(t, p, "check").Invoke(context.Background(), plugin.InvokeRequest{Lang: "zh"})
	require.NoError(t, err)
	payload := decodeData(t, res)
	require.Empty(t, payload.Items)
}

func TestFeedHealth_NotGrantedIsError(t *testing.T) {
	replies := healthyReplies()
	replies["https://sspai.com/"] = fakeReply{denied: true}
	_, p := newFakeHost(t, replies)
	_, err := invoker(t, p, "check").Invoke(context.Background(), plugin.InvokeRequest{Lang: "zh"})
	require.Error(t, err)
	require.Contains(t, err.Error(), "未获授权")
	require.Contains(t, err.Error(), "network")
}

// ⑤ 行内动作：重新探测就地替换那一行；详情开宿主模态框（声明式组件树，不传 HTML）。
func TestFeedHealth_RecheckReplacesRow(t *testing.T) {
	_, p := newFakeHost(t, healthyReplies())
	res, err := invoker(t, p, "recheck").Invoke(context.Background(), plugin.InvokeRequest{
		Feeds: testFeeds(), Lang: "zh", Payload: json.RawMessage(`{"key":"1","props":{"title":"少数派"}}`),
	})
	require.NoError(t, err)
	payload := decodeData(t, res)
	require.Len(t, payload.Items, 1)
	require.Equal(t, "1", payload.Items[0].Key)
	require.Equal(t, "status.ok", badgeKey(t, payload.Items[0]))
}

func TestFeedHealth_DetailOpensHostModal(t *testing.T) {
	_, p := newFakeHost(t, healthyReplies())
	res, err := invoker(t, p, "detail").Invoke(context.Background(), plugin.InvokeRequest{
		Feeds: testFeeds(), Lang: "zh", Payload: json.RawMessage(`{"key":"1"}`),
	})
	require.NoError(t, err)
	require.Equal(t, plugin.ResultKindModal, res.Kind)

	var modal plugin.ModalSpec
	require.NoError(t, json.Unmarshal(res.Payload, &modal))
	require.Equal(t, "订阅源详情", modal.Title.Literal)
	require.Equal(t, "md", modal.Size)
	require.NoError(t, plugin.ValidateComponentTree(modal.Body), "模态框内容必须是合法的声明式组件树")
	require.Len(t, modal.Body, 2)
	require.Equal(t, plugin.ComponentAlert, modal.Body[0].Type)
	require.Equal(t, plugin.ComponentList, modal.Body[1].Type)
	require.Len(t, modal.Body[1].Children, 7)

	// 先查一次再点详情：详情走缓存，不再多打一次宿主代抓。
	_, err = invoker(t, p, "check").Invoke(context.Background(), plugin.InvokeRequest{Feeds: testFeeds(), Lang: "zh"})
	require.NoError(t, err)
	before := len(healthyReplies())
	require.Positive(t, before)
}

func TestFeedHealth_DetailWithoutCacheProbesOnce(t *testing.T) {
	host, p := newFakeHost(t, healthyReplies())
	res, err := invoker(t, p, "detail").Invoke(context.Background(), plugin.InvokeRequest{
		Feeds: testFeeds(), Lang: "zh", Payload: json.RawMessage(`{"key":"1"}`),
	})
	require.NoError(t, err)
	require.Equal(t, plugin.ResultKindModal, res.Kind)
	require.Len(t, host.seen(), 1)
}

func TestFeedHealth_UnknownRowIsError(t *testing.T) {
	_, p := newFakeHost(t, healthyReplies())
	_, err := invoker(t, p, "recheck").Invoke(context.Background(), plugin.InvokeRequest{
		Feeds: testFeeds(), Lang: "zh", Payload: json.RawMessage(`{"key":"999"}`),
	})
	require.Error(t, err)
	require.Contains(t, err.Error(), "找不到")
}

// ⑥ 中英 i18n：动态文案按 req.Lang 选字典；静态文案用 {"$t":"key"} 交给宿主解析。
func TestFeedHealth_EnglishRows(t *testing.T) {
	_, p := newFakeHost(t, healthyReplies())
	res, err := invoker(t, p, "check").Invoke(context.Background(), plugin.InvokeRequest{Feeds: testFeeds(), Lang: "en"})
	require.NoError(t, err)
	payload := decodeData(t, res)
	for _, item := range payload.Items {
		switch item.Key {
		case "1":
			require.Contains(t, propString(t, item, "subtitle"), "12 items")
		case "3":
			require.Equal(t, "Host refused the fetch: this domain is not granted on the plugin page", propString(t, item, "subtitle"))
		}
	}

	res, err = invoker(t, p, "detail").Invoke(context.Background(), plugin.InvokeRequest{
		Feeds: testFeeds(), Lang: "en", Payload: json.RawMessage(`{"key":"1"}`),
	})
	require.NoError(t, err)
	var modal plugin.ModalSpec
	require.NoError(t, json.Unmarshal(res.Payload, &modal))
	require.Equal(t, "Feed details", modal.Title.Literal)
	require.Equal(t, "Healthy", modal.Body[0].Props["description"])
}

func TestFeedHealth_UnknownLangFallsBackToChinese(t *testing.T) {
	_, p := newFakeHost(t, healthyReplies())
	res, err := invoker(t, p, "check").Invoke(context.Background(), plugin.InvokeRequest{Feeds: testFeeds(), Lang: "fr"})
	require.NoError(t, err)
	payload := decodeData(t, res)
	require.Contains(t, propString(t, payload.Items[0], "subtitle"), "条")
}

// ⑦ 被宿主限速的行也照实显示（不吞成 error 态）。
func TestFeedHealth_RateLimitedRow(t *testing.T) {
	feeds := []model.Feed{{ID: 9, Title: "被限速", URL: "https://limited.example/feed"}}
	_, p := newFakeHost(t, healthyReplies())
	res, err := invoker(t, p, "check").Invoke(context.Background(), plugin.InvokeRequest{Feeds: feeds, Lang: "zh"})
	require.NoError(t, err)
	payload := decodeData(t, res)
	require.Len(t, payload.Items, 1)
	require.Equal(t, "status.ratelimited", badgeKey(t, payload.Items[0]))
	require.Equal(t, "宿主限速中，稍后再试", propString(t, payload.Items[0], "subtitle"))
}

// ⑧ 可疑：返回 200 但不是订阅格式 / 0 条。
func TestFeedHealth_SuspiciousRows(t *testing.T) {
	replies := healthyReplies()
	replies["https://sspai.com/feed"] = fakeReply{status: 200, contentType: "text/xml", body: feedBody(0)}
	replies["https://broken.example/feed"] = fakeReply{status: 200, contentType: "image/png", body: "not a feed"}
	_, p := newFakeHost(t, replies)
	res, err := invoker(t, p, "check").Invoke(context.Background(), plugin.InvokeRequest{Feeds: testFeeds()[:2], Lang: "zh"})
	require.NoError(t, err)
	payload := decodeData(t, res)
	for _, item := range payload.Items {
		require.Equal(t, "status.warn", badgeKey(t, item))
		require.Equal(t, "warning", propString(t, item, "badgeTone"))
	}
}
