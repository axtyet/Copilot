package service

import (
	"context"
	"net/http"
	"net/http/httptest"
	"sync/atomic"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
)

// ---- 纯函数：reviewedURLForRegistry ----

func TestReviewedURLForRegistry(t *testing.T) {
	cases := map[string]string{
		"https://raw.githubusercontent.com/kue02/krss-plugins/main/registry.json": "https://raw.githubusercontent.com/kue02/krss-plugins/main/reviewed.json",
		"https://example.com/plugins/registry.json":                               "https://example.com/plugins/reviewed.json",
		"https://example.com/owner/repo/main/registry.json":                       "https://example.com/owner/repo/main/reviewed.json",
	}
	for in, want := range cases {
		require.Equal(t, want, reviewedURLForRegistry(in))
	}
	require.Empty(t, reviewedURLForRegistry(""))
}

// KRSS_PLUGIN_REVIEWED_URL 显式覆盖优先于官方 registry 同目录推导。
func TestReviewedListURL_EnvOverride(t *testing.T) {
	override := "http://127.0.0.1:19190/reviewed.json"
	t.Setenv("KRSS_PLUGIN_REVIEWED_URL", override)
	svc := &pluginService{marketURL: "https://raw.githubusercontent.com/kue02/krss-plugins/main/registry.json"}
	require.Equal(t, override, svc.reviewedListURL(), "显式覆盖优先")

	t.Setenv("KRSS_PLUGIN_REVIEWED_URL", "")
	require.Equal(t, "https://raw.githubusercontent.com/kue02/krss-plugins/main/reviewed.json", svc.reviewedListURL(), "未设置时按官方源同目录推导")
}

// ---- 纯函数：解析 ----

func TestParseReviewedList(t *testing.T) {
	raw := []byte(`{"version":1,"plugins":[
		{"repo":"alice/foo","id":"foo","versions":["1.0.0","1.1.0"]},
		{"repo":"","id":"bar","versions":["1.0.0"]},
		{"repo":"bob/empty","id":"","versions":["1.0.0"]}
	],"bundles":[
		{"repo":"alice/foo","id":"combo"},
		{"repo":"","id":"x"},
		{"repo":"bob/empty","id":""}
	]}`)
	entries, bundles, err := parseReviewedList(raw)
	require.NoError(t, err)
	require.Len(t, entries, 1, "repo 为空 / id 为空的条目被忽略")
	require.Equal(t, "alice/foo", entries[0].Repo)
	require.Len(t, bundles, 1, "包条目同样忽略空 repo / 空 id")
	require.Equal(t, "combo", bundles[0].ID)

	_, _, err = parseReviewedList([]byte("{not json"))
	require.Error(t, err)

	// version 非 1：按错误降级（fetch 层记 warn + 空清单），不接受未知版本。
	_, _, err = parseReviewedList([]byte(`{"version":2,"plugins":[]}`))
	require.ErrorIs(t, err, errUnsupportedReviewedVersion)
	_, _, err = parseReviewedList([]byte(`{"version":0,"plugins":[]}`))
	require.ErrorIs(t, err, errUnsupportedReviewedVersion)
}

// ---- 纯函数：匹配规则 ----

func TestReviewedMatches(t *testing.T) {
	entries := []reviewedEntry{
		{Repo: "alice/foo", ID: "foo", Versions: []string{"1.0.0", "1.1.0"}},
	}

	// 全命中
	require.True(t, reviewedMatches(entries, "alice/foo", "foo", "1.0.0"))
	// repo 大小写不敏感
	require.True(t, reviewedMatches(entries, "Alice/Foo", "foo", "1.1.0"))
	// 版本不匹配
	require.False(t, reviewedMatches(entries, "alice/foo", "foo", "1.2.0"))
	// id 不匹配（只按 repo 不算命中）
	require.False(t, reviewedMatches(entries, "alice/foo", "other", "1.0.0"))
	// repo 不匹配
	require.False(t, reviewedMatches(entries, "alice/bar", "foo", "1.0.0"))
	// repo 为空 = 未审核
	require.False(t, reviewedMatches(entries, "", "foo", "1.0.0"))
	// id 为空 = 未审核
	require.False(t, reviewedMatches(entries, "alice/foo", "", "1.0.0"))
	// 空清单
	require.False(t, reviewedMatches(nil, "alice/foo", "foo", "1.0.0"))
}

func TestReviewedMatchesBundle(t *testing.T) {
	entries := []reviewedBundleEntry{
		{Repo: "alice/foo", ID: "combo"},
	}
	require.True(t, reviewedMatchesBundle(entries, "alice/foo", "combo"))
	// repo 大小写不敏感，id 精确匹配
	require.True(t, reviewedMatchesBundle(entries, "Alice/Foo", "combo"))
	require.False(t, reviewedMatchesBundle(entries, "alice/foo", "other"))
	require.False(t, reviewedMatchesBundle(entries, "alice/bar", "combo"))
	require.False(t, reviewedMatchesBundle(entries, "", "combo"))
	require.False(t, reviewedMatchesBundle(entries, "alice/foo", ""))
	require.False(t, reviewedMatchesBundle(nil, "alice/foo", "combo"))
}

// ---- 纯函数：repoFromSource ----

func TestRepoFromSource(t *testing.T) {
	cases := map[string]string{
		"https://raw.githubusercontent.com/alice/foo/main/registry.json": "alice/foo",
		"https://raw.githubusercontent.com/alice/foo/main/plugin.json":   "alice/foo",
		"https://github.com/alice/foo":                                   "alice/foo",
		"https://github.com/alice/foo/tree/main/":                        "alice/foo",
		"https://github.com/alice/foo/issues":                            "alice/foo",
		"https://example.com/owner/repo/main/registry.json":              "owner/repo",
		"https://example.com/owner/repo/branch/reviewed.json":            "owner/repo",
		"https://example.com/owner/repo/branch/":                         "owner/repo",
		"https://example.com/registry.json":                              "",
		"not a url":                                                      "",
		"":                                                               "",
	}
	for in, want := range cases {
		require.Equal(t, want, repoFromSource(in), "source=%q", in)
	}
}

// ---- 服务级：拉取 / 降级 / 已安装比对 ----

type reviewSettingsStub struct{ data map[string]model.Setting }

func newReviewSettingsStub() *reviewSettingsStub {
	return &reviewSettingsStub{data: make(map[string]model.Setting)}
}
func (s *reviewSettingsStub) Get(_ context.Context, key string) (*model.Setting, error) {
	if v, ok := s.data[key]; ok {
		vv := v
		return &vv, nil
	}
	return nil, nil
}
func (s *reviewSettingsStub) Set(_ context.Context, key, value string) error {
	s.data[key] = model.Setting{Key: key, Value: value, UpdatedAt: time.Now().UTC()}
	return nil
}
func (s *reviewSettingsStub) SetMany(_ context.Context, values map[string]string) error {
	for k, v := range values {
		s.data[k] = model.Setting{Key: k, Value: v, UpdatedAt: time.Now().UTC()}
	}
	return nil
}
func (s *reviewSettingsStub) GetByPrefix(_ context.Context, prefix string) ([]model.Setting, error) {
	var out []model.Setting
	for _, v := range s.data {
		if len(v.Key) >= len(prefix) && v.Key[:len(prefix)] == prefix {
			out = append(out, v)
		}
	}
	return out, nil
}
func (s *reviewSettingsStub) Delete(_ context.Context, key string) error {
	delete(s.data, key)
	return nil
}
func (s *reviewSettingsStub) DeleteByPrefix(_ context.Context, prefix string) (int64, error) {
	var n int64
	for k := range s.data {
		if len(k) >= len(prefix) && k[:len(prefix)] == prefix {
			delete(s.data, k)
			n++
		}
	}
	return n, nil
}

type reviewPluginRepo struct{ states map[string]bool }

func newReviewPluginRepo() *reviewPluginRepo { return &reviewPluginRepo{states: make(map[string]bool)} }
func (r *reviewPluginRepo) List(_ context.Context) ([]repository.PluginState, error) {
	out := make([]repository.PluginState, 0, len(r.states))
	for id, enabled := range r.states {
		out = append(out, repository.PluginState{ID: id, Enabled: enabled})
	}
	return out, nil
}
func (r *reviewPluginRepo) Upsert(_ context.Context, id string, enabled bool) error {
	r.states[id] = enabled
	return nil
}
func (r *reviewPluginRepo) Delete(_ context.Context, id string) error {
	delete(r.states, id)
	return nil
}

type reviewFakePlugin struct{ meta plugin.Meta }

func (p reviewFakePlugin) Meta() plugin.Meta                          { return p.meta }
func (p reviewFakePlugin) Actions() []plugin.Action                   { return nil }
func (p reviewFakePlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (p reviewFakePlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (p reviewFakePlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }

func newReviewService(reg *plugin.Registry, settings repository.SettingsRepository, pluginRepo repository.PluginRepository, marketURL string) *pluginService {
	return &pluginService{
		registry:  reg,
		plugins:   pluginRepo,
		settings:  settings,
		marketURL: marketURL,
	}
}

// 清单可拉取时：已安装插件按已安装版本 + 回退解析的 repo 命中审核。
func TestCatalog_ReviewedMatches_InstalledFallbackRepo(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/reviewed.json" {
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"version":1,"plugins":[{"repo":"alice/foo","id":"demo","versions":["1.0.0"]}]}`))
			return
		}
		w.WriteHeader(http.StatusNotFound)
	}))
	defer ts.Close()

	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(reviewFakePlugin{meta: plugin.Meta{ID: "demo", Name: "Demo", Version: "1.0.0"}}))

	settings := newReviewSettingsStub()
	// 旧安装：只持久化了 source，没有 repo 键 → 从 source URL 回退解析 owner/repo。
	require.NoError(t, settings.Set(context.Background(), "plugin.demo.source", "https://github.com/alice/foo"))
	svc := newReviewService(reg, settings, newReviewPluginRepo(), ts.URL+"/registry.json")

	items, err := svc.Catalog(context.Background())
	require.NoError(t, err)
	require.Len(t, items, 1)
	require.Equal(t, "alice/foo", items[0].Repo, "旧安装从 source 回退解析 repo")
	require.Equal(t, "community", items[0].Tier)
	require.True(t, items[0].Reviewed, "repo + id + 版本同时命中应为已审核")
}

// 版本不匹配：清单里有同 repo/id，但已安装版本不在 versions 内 → 未审核。
func TestCatalog_ReviewedFalse_VersionMismatch(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/reviewed.json" {
			_, _ = w.Write([]byte(`{"version":1,"plugins":[{"repo":"alice/foo","id":"demo","versions":["1.0.0"]}]}`))
			return
		}
		w.WriteHeader(http.StatusNotFound)
	}))
	defer ts.Close()

	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(reviewFakePlugin{meta: plugin.Meta{ID: "demo", Name: "Demo", Version: "1.2.0"}}))
	settings := newReviewSettingsStub()
	require.NoError(t, settings.Set(context.Background(), "plugin.demo.source", "https://github.com/alice/foo"))
	svc := newReviewService(reg, settings, newReviewPluginRepo(), ts.URL+"/registry.json")

	items, err := svc.Catalog(context.Background())
	require.NoError(t, err)
	require.Len(t, items, 1)
	require.False(t, items[0].Reviewed, "版本不在清单内应为未审核")
}

// 清单拉取失败：按空清单降级，市场 / 已安装列表照常可用，全部视为未审核。
func TestLoadReviewed_DegradesOnFailure(t *testing.T) {
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusInternalServerError)
	}))
	defer ts.Close()

	svc := newReviewService(plugin.NewRegistry(), newReviewSettingsStub(), newReviewPluginRepo(), ts.URL+"/registry.json")
	list := svc.loadReviewed(context.Background())
	require.True(t, list.failed, "失败应标记 failed")
	require.Empty(t, list.entries, "降级为空清单")

	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(reviewFakePlugin{meta: plugin.Meta{ID: "demo", Name: "Demo", Version: "1.0.0"}}))
	settings := newReviewSettingsStub()
	require.NoError(t, settings.Set(context.Background(), "plugin.demo.source", "https://github.com/alice/foo"))
	svc2 := newReviewService(reg, settings, newReviewPluginRepo(), ts.URL+"/registry.json")
	items, err := svc2.Catalog(context.Background())
	require.NoError(t, err)
	require.Len(t, items, 1)
	require.False(t, items[0].Reviewed, "清单不可用时按未审核降级")
}

// 市场条目审核回填：插件按 repo+id+版本比对，包按 community + repo + 原始包 id 比对。
func TestAnnotateMarketReviewed(t *testing.T) {
	list := reviewedList{
		entries: []reviewedEntry{
			{Repo: "alice/foo", ID: "demo", Versions: []string{"1.0.0"}},
		},
		bundleEntries: []reviewedBundleEntry{
			{Repo: "alice/foo", ID: "combo"},
		},
	}
	items := []MarketItem{
		{ID: "demo", Repo: "alice/foo", Version: "1.0.0"},
		{ID: "demo-old", Repo: "alice/foo", Version: "0.9.0"},
		{ID: "other", Repo: "bob/bar", Version: "1.0.0"},
		{Kind: "bundle", ID: "thirdparty:abc123:combo", BundleID: "combo", Repo: "alice/foo", Tier: tierCommunity},
		{Kind: "bundle", ID: "combo", BundleID: "combo", Repo: "alice/foo", Tier: tierOfficial},
		{Kind: "bundle", ID: "combo", BundleID: "other", Repo: "alice/foo", Tier: tierCommunity},
	}
	annotateMarketReviewed(items, list)
	require.True(t, items[0].Reviewed)
	require.False(t, items[1].Reviewed)
	require.False(t, items[2].Reviewed)
	require.True(t, items[3].Reviewed, "community 包命中 repo + 原始 id")
	require.False(t, items[4].Reviewed, "官方包不参与包审核")
	require.False(t, items[5].Reviewed, "包原始 id 不匹配")
}

// ---- 纯函数：tier 判定口径（P2-4 空 tier 统一）----

func TestTierPredicates(t *testing.T) {
	// 官方严格路径：official 与空 / 未标注 tier。
	require.True(t, isOfficialTier("official"))
	require.True(t, isOfficialTier(""))
	require.True(t, isOfficialTier(" Official "))
	require.False(t, isOfficialTier("community"))
	require.False(t, isOfficialTier("thirdparty"))

	// 签名豁免：仅 community / local / builtin；空 tier 与官方源不豁免。
	require.True(t, isSignatureExemptTier("community"))
	require.True(t, isSignatureExemptTier("local"))
	require.True(t, isSignatureExemptTier("builtin"))
	require.True(t, isSignatureExemptTier("thirdparty")) // 旧口径归一为 community
	require.False(t, isSignatureExemptTier("official"))
	require.False(t, isSignatureExemptTier(""))
}

// 无已安装社区插件时，Catalog 通用链路冷缓存不出网（不拉 reviewed.json）。
func TestCatalog_NoCommunityPlugin_DoesNotFetchReviewed(t *testing.T) {
	var hits int32
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		atomic.AddInt32(&hits, 1)
		w.WriteHeader(http.StatusInternalServerError)
	}))
	defer ts.Close()

	reg := plugin.NewRegistry()
	// 未持久化 source ⇒ tier 按本地（local），不属于需要审核判定的社区条目。
	require.NoError(t, reg.Register(reviewFakePlugin{meta: plugin.Meta{ID: "local-demo", Name: "Local", Version: "1.0.0"}}))
	svc := newReviewService(reg, newReviewSettingsStub(), newReviewPluginRepo(), ts.URL+"/registry.json")

	items, err := svc.Catalog(context.Background())
	require.NoError(t, err)
	require.Len(t, items, 1)
	require.Equal(t, tierLocal, items[0].Tier)
	require.False(t, items[0].Reviewed)
	require.Zero(t, atomic.LoadInt32(&hits), "无社区插件时不应拉取审核清单")
}
