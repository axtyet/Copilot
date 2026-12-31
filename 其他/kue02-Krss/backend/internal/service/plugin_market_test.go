package service

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"fmt"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/pkg/network"
)

const sampleRegistry = `{
  "version": 1,
  "generatedAt": "2026-12-02",
  "plugins": [
    {"id":"bark","name":"Bark 推送","description":"推送到手机","version":"1.1.0",
     "platforms":{"darwin-arm64":{"url":"https://example.com/bark.zip","sha256":"abc","size":12}}},
    {"id":"rsshub","name":"RSSHub","description":"实例适配","version":"1.0.0","platforms":{}}
  ]
}`

func TestFetchPluginMarket(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(sampleRegistry))
	}))
	defer ts.Close()
	items, err := FetchPluginMarket(context.Background(), ts.Client(), ts.URL)
	require.NoError(t, err)
	require.Len(t, items, 2)
	require.Equal(t, "bark", items[0].ID)
	require.Equal(t, "1.1.0", items[0].Version)
	require.Equal(t, "https://example.com/bark.zip", items[0].Platforms["darwin-arm64"].URL)
}

// registry.json 地址固定，代理/CDN 会缓存旧副本 → 索引里的 sha256 与真实包对不上。
// 必须每次回源，所以请求头要带 no-cache。
func TestFetchPluginMarket_RequestsNoCache(t *testing.T) {
	var gotCache, gotPragma string
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		gotCache = r.Header.Get("Cache-Control")
		gotPragma = r.Header.Get("Pragma")
		_, _ = w.Write([]byte(sampleRegistry))
	}))
	defer ts.Close()
	_, err := FetchPluginMarket(context.Background(), ts.Client(), ts.URL)
	require.NoError(t, err)
	require.Equal(t, "no-cache", gotCache)
	require.Equal(t, "no-cache", gotPragma)
}

func TestFetchPluginMarket_Non200(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusInternalServerError)
	}))
	defer ts.Close()
	_, err := FetchPluginMarket(context.Background(), ts.Client(), ts.URL)
	require.ErrorIs(t, err, ErrPluginMarketUnavailable)
}

func TestDownloadAndVerify_OK(t *testing.T) {
	payload := []byte("PK\x03\x04fake-zip")
	sum := sha256.Sum256(payload)
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write(payload)
	}))
	defer ts.Close()
	got, err := downloadAndVerify(context.Background(), ts.Client(), MarketPlatform{URL: ts.URL, SHA256: hex.EncodeToString(sum[:])}, true)
	require.NoError(t, err)
	require.Equal(t, payload, got)
}

// 官方包（requireChecksum=true）缺 sha256 必须拒绝：否则索引被替换 = 远程执行任意二进制。
func TestDownloadAndVerify_RequireChecksumMissing(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte("PK\\x03\\x04fake-zip"))
	}))
	defer ts.Close()
	_, err := downloadAndVerify(context.Background(), ts.Client(), MarketPlatform{URL: ts.URL}, true)
	require.ErrorIs(t, err, ErrPluginMarketChecksum)
}

// 非官方源（requireChecksum=false）没有 sha256 时按旧行为放行。
func TestDownloadAndVerify_OptionalChecksum(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte("PK\\x03\\x04fake-zip"))
	}))
	defer ts.Close()
	got, err := downloadAndVerify(context.Background(), ts.Client(), MarketPlatform{URL: ts.URL}, false)
	require.NoError(t, err)
	require.Equal(t, []byte("PK\\x03\\x04fake-zip"), got)
}

func TestDownloadAndVerify_ChecksumMismatch(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte("data"))
	}))
	defer ts.Close()
	_, err := downloadAndVerify(context.Background(), ts.Client(), MarketPlatform{URL: ts.URL, SHA256: "deadbeef"}, true)
	require.ErrorIs(t, err, ErrPluginMarketChecksum)
}

func TestDownloadAndVerify_NoURL(t *testing.T) {
	_, err := downloadAndVerify(context.Background(), http.DefaultClient, MarketPlatform{}, true)
	require.ErrorIs(t, err, ErrPluginMarketNoPlatform)
}

// 插件尚未发布：下载地址 404（可能还带着 Cloudflare HTML 错误页）时必须给出人话原因，不能把 HTML 塞给用户。
func TestDownloadAndVerify_UnpublishedFriendlyError(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html")
		w.WriteHeader(http.StatusNotFound)
		_, _ = w.Write([]byte("<!DOCTYPE html><html><head><title>Example | 404: Not Found</title></head><body>not found</body></html>"))
	}))
	defer ts.Close()
	_, err := downloadAndVerify(context.Background(), ts.Client(), MarketPlatform{URL: ts.URL, SHA256: "deadbeef"}, true)
	require.ErrorIs(t, err, ErrPluginMarketUnavailable)
	require.ErrorIs(t, err, ErrPluginMarketNotPublished)
	require.Contains(t, err.Error(), "尚未发布")
	require.Contains(t, err.Error(), "404")
	require.NotContains(t, err.Error(), "<!DOCTYPE")
	require.NotContains(t, err.Error(), "<html")
}

// 下载源自身返回 5xx（例如 Cloudflare 502 HTML 页）时只报状态码原因，不透传 HTML。
func TestDownloadAndVerify_Upstream5xxFriendlyError(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html")
		w.WriteHeader(http.StatusBadGateway)
		_, _ = w.Write([]byte("<!DOCTYPE html><html><head><title>example.com | 502: Bad gateway</title></head><body>bad gateway</body></html>"))
	}))
	defer ts.Close()
	_, err := downloadAndVerify(context.Background(), ts.Client(), MarketPlatform{URL: ts.URL, SHA256: "deadbeef"}, true)
	require.ErrorIs(t, err, ErrPluginMarketUnavailable)
	require.Contains(t, err.Error(), "HTTP 502")
	require.NotContains(t, err.Error(), "<!DOCTYPE")
	require.NotContains(t, err.Error(), "Bad gateway")
}

// 下载源挂住不响应：单候选限时到点就报「超时」，不能一直拖到反向代理先 502。
func TestDownloadAndVerify_TimeoutFriendlyError(t *testing.T) {
	timeouts := pluginDownloadTimeouts{Attempt: 80 * time.Millisecond, Total: 300 * time.Millisecond}
	release := make(chan struct{})
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		select {
		case <-release:
		case <-r.Context().Done():
		}
	}))
	defer func() {
		close(release)
		ts.Close()
	}()
	start := time.Now()
	_, err := downloadAndVerifyWithTimeouts(context.Background(), ts.Client(), MarketPlatform{URL: ts.URL, SHA256: "deadbeef"}, true, timeouts)
	require.ErrorIs(t, err, ErrPluginMarketUnavailable)
	require.Contains(t, err.Error(), "超时")
	require.Less(t, time.Since(start), 2*time.Second)
}

// 慢速但持续有字节的大包不能被单候选固定 25s 总时长误杀：每次读到数据就续期，超过单候选超时仍成功。
func TestDownloadAndVerify_SlowButProgressingSucceeds(t *testing.T) {
	timeouts := pluginDownloadTimeouts{Attempt: 80 * time.Millisecond, Total: 2 * time.Second}
	payload := make([]byte, 0, 20*1024)
	for i := 0; i < 20; i++ {
		payload = append(payload, []byte(fmt.Sprintf("chunk-%02d-%s\n", i, strings.Repeat("x", 1000)))...)
	}
	sum := sha256.Sum256(payload)
	want := hex.EncodeToString(sum[:])
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		flusher, _ := w.(http.Flusher)
		for i := 0; i < 20; i++ {
			chunk := payload[i*len(payload)/20 : (i+1)*len(payload)/20]
			_, _ = w.Write(chunk)
			if flusher != nil {
				flusher.Flush()
			}
			time.Sleep(25 * time.Millisecond)
		}
	}))
	defer ts.Close()
	raw, err := downloadAndVerifyWithTimeouts(context.Background(), ts.Client(), MarketPlatform{URL: ts.URL, SHA256: want}, true, timeouts)
	require.NoError(t, err)
	require.Equal(t, payload, raw)
}

type downloadTestTransport func(*http.Request) (*http.Response, error)

func (f downloadTestTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	return f(req)
}

// 官方直连挂住超时、镜像返回 404 时不能误报「尚未发布」（镜像 404 不代表作者没发这个版本）。
func TestDownloadAndVerify_Mirror404AfterOfficialTimeoutDoesNotSayUnpublished(t *testing.T) {
	timeouts := pluginDownloadTimeouts{Attempt: 40 * time.Millisecond, Total: 300 * time.Millisecond}
	prevMirrors := runtimeMirrorPrefixes.Load()
	setRuntimeMirrorPrefixes([]string{"https://mirror.test"})
	t.Cleanup(func() {
		runtimeMirrorPrefixes.Store(prevMirrors)
	})
	client := &http.Client{Transport: downloadTestTransport(func(req *http.Request) (*http.Response, error) {
		if strings.Contains(req.URL.Host, "github.com") {
			<-req.Context().Done()
			return nil, req.Context().Err()
		}
		return &http.Response{
			StatusCode: http.StatusNotFound,
			Header:     make(http.Header),
			Body:       io.NopCloser(strings.NewReader("not found")),
			Request:    req,
		}, nil
	})}
	_, err := downloadAndVerifyWithTimeouts(context.Background(), client, MarketPlatform{
		URL:    "https://github.com/kue02/krss-plugins/releases/download/x/missing.zip",
		SHA256: "deadbeef",
	}, true, timeouts)
	require.ErrorIs(t, err, ErrPluginMarketUnavailable)
	require.Contains(t, err.Error(), "超时")
	require.NotContains(t, err.Error(), "尚未发布")
}

func TestMarketState(t *testing.T) {
	items := []MarketItem{{ID: "bark", Version: "1.1.0"}, {ID: "rsshub", Version: "1.0.0"}}
	installed := []plugin.CatalogItem{
		{Meta: plugin.Meta{ID: "bark", Version: "1.0.0"}},   // 旧版本 → 可更新
		{Meta: plugin.Meta{ID: "rsshub", Version: "1.0.0"}}, // 同版本 → 无更新
	}
	out := marketState(items, installed)
	require.True(t, out[0].Installed)
	require.Equal(t, "1.0.0", out[0].InstalledVersion)
	require.True(t, out[0].UpdateAvailable)
	require.True(t, out[1].Installed)
	require.False(t, out[1].UpdateAvailable)
}

func TestFetchPluginMarket_DefaultTierOfficial(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(sampleRegistry))
	}))
	defer ts.Close()
	items, err := FetchPluginMarket(context.Background(), ts.Client(), ts.URL)
	require.NoError(t, err)
	require.Equal(t, "official", items[0].Tier)
}

func TestFetchCommunityPlugins_ReadsRegistryAndFallsBack(t *testing.T) {
	topic := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		require.Equal(t, "application/vnd.github+json", r.Header.Get("Accept"))
		_, _ = w.Write([]byte(`{"items":[
			{"full_name":"alice/krss-plugin-foo","name":"krss-plugin-foo","description":"社区插件","html_url":"https://github.com/alice/krss-plugin-foo","default_branch":"main","stargazers_count":3},
			{"full_name":"bob/krss-plugin-raw","name":"krss-plugin-raw","description":"没有 registry","html_url":"https://github.com/bob/krss-plugin-raw","default_branch":"master"},
			{"full_name":"","name":"bad"}
		]}`))
	}))
	defer topic.Close()
	raw := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/alice/krss-plugin-foo/main/registry.json" {
			_, _ = w.Write([]byte(`{"version":1,"plugins":[{"id":"wxpusher","name":"WxPusher","version":"0.1.0","platforms":{"darwin-arm64":{"url":"https://github.com/alice/krss-plugin-foo/releases/download/v0.1.0/wxpusher.zip","sha256":"abc"}}}]}`))
			return
		}
		w.WriteHeader(http.StatusNotFound)
	}))
	defer raw.Close()

	items, err := FetchCommunityPlugins(context.Background(), topic.Client(), topic.URL, raw.URL)
	require.NoError(t, err)
	require.Len(t, items, 2)

	require.Equal(t, "wxpusher", items[0].ID, "有 registry.json 的仓库用 registry 里的插件条目")
	require.Equal(t, "community", items[0].Tier)
	require.Equal(t, "alice/krss-plugin-foo", items[0].Repo)
	require.Equal(t, raw.URL+"/alice/krss-plugin-foo/main/registry.json", items[0].Source)
	require.Equal(t, "https://github.com/alice/krss-plugin-foo", items[0].Homepage, "registry 没写 homepage 时回落到仓库地址")
	require.Equal(t, raw.URL+"/alice/krss-plugin-foo/main/README.md", items[0].ReadmeURL, "registry 没写 readme 时回落仓库 README")
	require.Len(t, items[0].Platforms, 1)

	require.Equal(t, "bob/krss-plugin-raw", items[1].ID, "没有 registry.json 的仓库退化为仓库级条目，仍可见")
	require.Equal(t, "community", items[1].Tier)
	require.Equal(t, "bob/krss-plugin-raw", items[1].Repo)
	require.Empty(t, items[1].Platforms)
	require.Equal(t, raw.URL+"/bob/krss-plugin-raw/master/README.md", items[1].ReadmeURL)
}

func TestFetchCommunityPlugins_Non200(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusForbidden)
	}))
	defer ts.Close()
	_, err := FetchCommunityPlugins(context.Background(), ts.Client(), ts.URL, ts.URL)
	require.ErrorIs(t, err, ErrPluginMarketUnavailable)
}

func TestRawRepoFileURL(t *testing.T) {
	require.Equal(t, "https://raw.githubusercontent.com/alice/repo/main/registry.json",
		rawRepoFileURL("https://raw.githubusercontent.com/", "alice/repo", "", "registry.json"))
	require.Equal(t, "https://raw.githubusercontent.com/alice/repo/feature/x/registry.json",
		rawRepoFileURL("https://raw.githubusercontent.com", "alice/repo", "feature/x", "registry.json"))
	require.Equal(t, "https://raw.githubusercontent.com/alice/repo/main/registry.json",
		rawRepoFileURL("https://raw.githubusercontent.com", "alice/repo", "main", "registry.json"))
	for _, bad := range []string{"", "alice", "alice/", "/repo", "alice/../x", "alice/x/extra"} {
		require.Equal(t, "", rawRepoFileURL("https://raw.githubusercontent.com", bad, "main", "registry.json"), bad)
	}
	require.Equal(t, "", rawRepoFileURL("https://raw.githubusercontent.com", "alice/repo", "main/../x", "registry.json"))
}

func TestPluginService_MarketHTTPClient_PrefersFactoryAndExplicit(t *testing.T) {
	// 显式注入的客户端优先级最高（测试 / 私有源）。
	explicit := &http.Client{}
	svc := &pluginService{marketClient: explicit, netClientFactory: network.NewClientFactoryForTest(&http.Client{})}
	require.Same(t, explicit, svc.marketHTTPClient(context.Background(), time.Second))

	// 没显式注入时走统一出网工厂：工厂拿到什么就用什么（= 跟随用户代理设置）。
	injected := &http.Client{}
	svc = &pluginService{netClientFactory: network.NewClientFactoryForTest(injected)}
	require.Same(t, injected, svc.marketHTTPClient(context.Background(), time.Second))

	// 两者都没有时退回直连客户端，且不 panic。
	svc = &pluginService{}
	require.NotNil(t, svc.marketHTTPClient(context.Background(), time.Second))
}

// TestFetchPluginMarkets_MultiSourcePriority 多源合并：顺序即优先级，同 id 取先出现者，tier 由来源赋值。
func TestFetchPluginMarkets_MultiSourcePriority(t *testing.T) {
	first := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"version":1,"plugins":[
			{"id":"bark","name":"Bark（官方）","version":"1.2.0","tier":"community","platforms":{}},
			{"id":"rsshub","name":"RSSHub","version":"1.0.0","platforms":{}}
		]}`))
	}))
	defer first.Close()
	second := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"version":1,"plugins":[
			{"id":"bark","name":"Bark（社区）","version":"9.9.9","platforms":{}},
			{"id":"zhihu","name":"知乎","version":"0.1.0","platforms":{}}
		]}`))
	}))
	defer second.Close()

	items, err := FetchPluginMarkets(context.Background(), first.Client(), []string{first.URL, second.URL})
	require.NoError(t, err)
	require.Len(t, items, 3, "bark 去重，rsshub/zhihu 各一")

	byID := map[string]MarketItem{}
	for _, it := range items {
		byID[it.ID] = it
	}
	require.Equal(t, "Bark（官方）", byID["bark"].Name, "同 id 取第一个源")
	require.Equal(t, "1.2.0", byID["bark"].Version)
	require.Equal(t, "official", byID["bark"].Tier, "第一个源=official")
	require.Equal(t, first.URL, byID["bark"].Source)
	require.Equal(t, "official", byID["rsshub"].Tier)
	require.Equal(t, "community", byID["zhihu"].Tier, "第二个源=community")
	require.Equal(t, second.URL, byID["zhihu"].Source)
}

// TestFetchPluginMarkets_IgnoresSelfReportedTier registry 自报 tier 一律不认，只看来源顺序。
func TestFetchPluginMarkets_IgnoresSelfReportedTier(t *testing.T) {
	// 两个不同 host 的源，避免同 URL 被去重后只剩一份而失去对「来源顺序」的验证。
	newSrv := func(id string) *httptest.Server {
		return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
			_, _ = w.Write([]byte(`{"version":1,"plugins":[{"id":"` + id + `","version":"1.0.0","tier":"official","platforms":{}}]}`))
		}))
	}
	first := newSrv("a")
	defer first.Close()
	second := newSrv("b")
	defer second.Close()
	// a 只出现在第一个源 → official；b 只出现在第二个源 → 即便自报 official 也必须是 community。
	items, err := FetchPluginMarkets(context.Background(), first.Client(), []string{first.URL, second.URL})
	require.NoError(t, err)
	bySource := map[string]string{}
	for _, it := range items {
		bySource[it.ID] = it.Tier
	}
	require.Equal(t, "official", bySource["a"], "第一个源的插件恒为 official")
	require.Equal(t, "community", bySource["b"], "第二个源自报 official 也不认，按来源顺序记 community")
}

// TestFetchPluginMarkets_IgnoresSelfReportedRepoAndReviewed registry 自报 repo / reviewed 一律不认：
// repo 只由宿主按来源 URL 推导，reviewed 只由官方清单回填。
func TestFetchPluginMarkets_IgnoresSelfReportedRepoAndReviewed(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"version":1,"plugins":[{"id":"spoof","version":"1.0.0","tier":"official","repo":"alice/krss-plugin-reviewed","reviewed":true,"platforms":{}}]}`))
	}))
	defer ts.Close()
	items, err := FetchPluginMarkets(context.Background(), ts.Client(), []string{ts.URL + "/mallory/evil/main/registry.json"})
	require.NoError(t, err)
	require.Len(t, items, 1)
	require.Equal(t, "official", items[0].Tier, "第一个源=official")
	require.Equal(t, "mallory/evil", items[0].Repo, "repo 只由宿主按来源推导，忽略 registry 自报")
	require.False(t, items[0].Reviewed, "registry 自报 reviewed 无效，未回填前恒为 false")
}

// TestFetchPluginMarkets_AllFail 全部源失败才报错；单源失败跳过。
func TestFetchPluginMarkets_AllFail(t *testing.T) {
	bad := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusInternalServerError)
	}))
	defer bad.Close()
	_, err := FetchPluginMarkets(context.Background(), bad.Client(), []string{bad.URL})
	require.ErrorIs(t, err, ErrPluginMarketUnavailable)

	good := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(`{"version":1,"plugins":[{"id":"ok","version":"1.0.0","platforms":{}}]}`))
	}))
	defer good.Close()
	items, err := FetchPluginMarkets(context.Background(), good.Client(), []string{bad.URL, good.URL})
	require.NoError(t, err, "一个源挂了，另一个成功就继续")
	require.Len(t, items, 1)
}

// TestSplitMarketURLs 逗号分隔多源：去空白、丢空项、全空回默认。
func TestSplitMarketURLs(t *testing.T) {
	require.Equal(t, []string{DefaultPluginMarketURL}, splitMarketURLs(""))
	require.Equal(t, []string{DefaultPluginMarketURL}, splitMarketURLs("  ,  , "))
	require.Equal(t, []string{"https://a/r.json", "https://b/r.json"}, splitMarketURLs(" https://a/r.json , https://b/r.json "))
}

// TestPluginService_TierForSource 由来源反推档次。
func TestPluginService_TierForSource(t *testing.T) {
	svc := &pluginService{marketURL: "https://official/r.json,https://third/r.json"}
	require.Equal(t, "local", svc.tierForSource(""))
	require.Equal(t, "official", svc.tierForSource("https://official/r.json"))
	require.Equal(t, "community", svc.tierForSource("https://third/r.json"))
	require.Equal(t, "official", svc.tierForSource("official"))
	require.Equal(t, "builtin", svc.tierForSource("builtin"))
}

// TestNormalizeTier 旧口径 thirdparty 升级后归一为 community；其余 tier 原样保留。
func TestNormalizeTier(t *testing.T) {
	require.Equal(t, "community", normalizeTier("thirdparty"))
	require.Equal(t, "community", normalizeTier(" ThirdParty "))
	require.Equal(t, "community", normalizeTier("community"))
	require.Equal(t, "official", normalizeTier("official"))
	require.Equal(t, "local", normalizeTier(""))
	require.Equal(t, "builtin", normalizeTier("builtin"))
}

// 详情面板要展示 README：registry 里的 Markdown 原文在后端转成 HTML 一起下发，
// 前端直接挂到 parseHtml 管线上，不需要再引入 remark 生态。
func TestFetchPluginMarket_RendersReadme(t *testing.T) {
	const reg = `{"version":1,"plugins":[
      {"id":"bark","name":"Bark","version":"0.0.1","readme":"# Bark\n\n推送到手机。\n","platforms":{}},
      {"id":"rsshub","name":"RSSHub","version":"0.0.1","platforms":{}}
    ]}`
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(reg))
	}))
	defer ts.Close()

	items, err := FetchPluginMarket(context.Background(), ts.Client(), ts.URL)
	require.NoError(t, err)
	require.Len(t, items, 2)
	require.Contains(t, items[0].ReadmeHTML, "<h1>Bark</h1>")
	require.Contains(t, items[0].ReadmeHTML, "推送到手机。")
	// 没有 README 的插件留空，前端不渲染详情正文。
	require.Empty(t, items[1].ReadmeHTML)
}

func TestRenderReadme(t *testing.T) {
	require.Empty(t, renderReadme(""))
	require.Empty(t, renderReadme("   \n\t "))

	// 内联 HTML 一律丢弃（goldmark 默认不开 WithUnsafe，会替换成
	// "<!-- raw HTML omitted -->"）：README 来自远端仓库，不能当可执行标签用。
	got := renderReadme("<script>alert(1)</script>\n\n**粗体**")
	require.NotContains(t, got, "<script>")
	require.NotContains(t, got, "alert(1)")
	require.Contains(t, got, "<!-- raw HTML omitted -->")
	require.Contains(t, got, "<strong>粗体</strong>")
}

func TestFetchPluginMarket_DecoratesPlatformSizeAndCompatibility(t *testing.T) {
	reg := fmt.Sprintf(`{"version":1,"plugins":[{
      "id":"future","name":"未来插件","version":"1.0.0",
      "sdkVersion":"0.2.0","minHostVersion":"99.99.99",
      "platforms":{%q:{"url":"https://example.com/a.zip","sha256":"abc","size":34567}}
    }]}`, platformKey())
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte(reg))
	}))
	defer ts.Close()

	items, err := FetchPluginMarket(context.Background(), ts.Client(), ts.URL)
	require.NoError(t, err)
	require.Len(t, items, 1)
	require.Equal(t, int64(34567), items[0].Size, "取当前平台包大小")
	require.False(t, items[0].Compatibility.Compatible)
	require.Len(t, items[0].Compatibility.Issues, 2)
	require.Equal(t, PluginCompatSDKMinor, items[0].Compatibility.Issues[0].Code)
	require.Equal(t, PluginCompatHostTooOld, items[0].Compatibility.Issues[1].Code)
}

func TestDecorateMarketItem_MissingPlatformSizeZero(t *testing.T) {
	item := MarketItem{Platforms: map[string]MarketPlatform{"not-this-platform": {Size: 99}}}
	decorateMarketItem(&item)
	require.Zero(t, item.Size)
	require.True(t, item.Compatibility.Compatible)
	require.Empty(t, item.Compatibility.Issues)
}
