package service

import (
	"context"
	"crypto/sha1"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
)

// newBundleTestService 起一个带真设置仓储的最小插件服务：市场指向 marketURL。
func newBundleTestService(t *testing.T, marketURL string, client *http.Client) *pluginService {
	t.Helper()
	db := testutil.NewTestDB(t)
	return newBundleTestServiceOnDB(t, db, marketURL, client)
}

func newBundleTestServiceOnDB(t *testing.T, db *sql.DB, marketURL string, client *http.Client) *pluginService {
	t.Helper()
	registry := plugin.NewRegistry()
	svc := NewPluginService(
		registry,
		repository.NewPluginRepository(db),
		repository.NewSettingsRepository(db),
		WithPluginMarket(marketURL, client),
		WithPluginTopic("off"),
	)
	return svc.(*pluginService)
}

// bundleRegistryServer 起一个返回给定插件与包清单的假 registry；成员链接指向本 registry。
func bundleRegistryServer(t *testing.T, plugins []map[string]any, bundles []map[string]any) *httptest.Server {
	t.Helper()
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		body, _ := json.Marshal(map[string]any{"version": 1, "plugins": plugins, "bundles": bundles})
		_, _ = w.Write(body)
	}))
	t.Cleanup(ts.Close)
	return ts
}

func TestFetchPluginMarket_ParsesBundles(t *testing.T) {
	var ts *httptest.Server
	ts = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		entry := map[string]any{
			"id": "bark", "name": "Bark", "version": "1.0.0", "platforms": map[string]any{},
		}
		bundle := map[string]any{
			"id": "combo", "name": "组合包", "description": "常用组合",
			"plugins": []any{map[string]any{"url": ts.URL + "#bark"}},
		}
		body, _ := json.Marshal(map[string]any{"version": 1, "plugins": []map[string]any{entry}, "bundles": []map[string]any{bundle}})
		_, _ = w.Write(body)
	}))
	t.Cleanup(ts.Close)
	svc := newBundleTestService(t, ts.URL+"/registry.json", ts.Client())
	items, err := svc.Market(context.Background())
	require.NoError(t, err)

	var bundle *MarketItem
	for i := range items {
		if items[i].Kind == "bundle" {
			bundle = &items[i]
		}
	}
	require.NotNil(t, bundle, "清单里的插件包应被解析出来")
	require.Equal(t, "combo", bundle.BundleID)
	require.Equal(t, "组合包", bundle.Name)
	require.Len(t, bundle.Plugins, 1)
	require.Equal(t, ts.URL+"#bark", bundle.Plugins[0].URL)
}

func TestPluginBundleImport_MarketAndRemove(t *testing.T) {
	reg := bundleRegistryServer(t,
		[]map[string]any{{"id": "bark", "name": "Bark", "version": "1.0.0", "platforms": map[string]any{}}},
		nil)
	bundleSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte(`{"id":"starter","name":"开箱即用","description":"常用组合","plugins":[{"url":"` + reg.URL + `#bark"}]}`))
	}))
	defer bundleSrv.Close()

	svc := newBundleTestService(t, reg.URL+"/registry.json", reg.Client())
	ctx := context.Background()
	item, err := svc.ImportBundle(ctx, bundleSrv.URL+"/bundle.json")
	require.NoError(t, err)
	require.True(t, strings.HasPrefix(item.ID, "imported:"), item.ID)
	require.True(t, strings.HasSuffix(item.ID, ":starter"), item.ID)
	require.Equal(t, "bundle", item.Kind)

	items, err := svc.Market(ctx)
	require.NoError(t, err)
	require.Len(t, items, 2, "官方/registry 插件 1 个 + 导入包 1 个")
	found := false
	for _, it := range items {
		if it.ID == item.ID {
			found = true
		}
	}
	require.True(t, found, "导入包应进入市场清单")

	require.NoError(t, svc.RemoveImportedBundle(ctx, bundleSrv.URL+"/bundle.json"))
	items, err = svc.Market(ctx)
	require.NoError(t, err)
	for _, it := range items {
		require.NotEqual(t, item.ID, it.ID)
	}
}

func TestImportedBundle_MarksUnavailableWhenFetchFails(t *testing.T) {
	bundleSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		w.WriteHeader(http.StatusInternalServerError)
	}))
	defer bundleSrv.Close()

	svc := newBundleTestService(t, "", bundleSrv.Client())
	ctx := context.Background()

	// 导入时拉取失败：返回错误，不写入导入列表。
	_, err := svc.ImportBundle(ctx, bundleSrv.URL+"/bundle.json")
	require.ErrorIs(t, err, ErrPluginBundleUnavailable)

	// 已记住的链接拉取失败时，列表链路降级为占位条目（带原因 + 可移除）。
	require.NoError(t, svc.settings.Set(ctx, importedBundlesSettingKey, `["`+bundleSrv.URL+`/bundle.json"]`))
	item := svc.loadImportedBundle(ctx, bundleSrv.URL+"/bundle.json")
	require.NotEmpty(t, item.Error)
	require.True(t, item.Imported)
	require.True(t, item.SourceRemovable)
}

func TestFetchCommunityPlugins_BundleDiscovery(t *testing.T) {
	reg := bundleRegistryServer(t, nil, nil)
	rawSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/alice/demo/main/bundle.json" {
			_, _ = w.Write([]byte(`{"id":"starter","name":"社区组合","description":"社区发现","author":"alice","plugins":[{"url":"` + reg.URL + `#bark"}]}`))
			return
		}
		w.WriteHeader(http.StatusNotFound)
	}))
	defer rawSrv.Close()
	topic := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
		_, _ = w.Write([]byte(`{"items":[{"full_name":"alice/demo","name":"demo","description":"repo","html_url":"https://github.com/alice/demo","default_branch":"main"}]}`))
	}))
	defer topic.Close()

	svc := newBundleTestService(t, reg.URL, reg.Client())
	svc.topicURL = topic.URL
	svc.marketRawBase = rawSrv.URL + "/"

	items, err := svc.SearchMarket(context.Background(), "社区组合")
	require.NoError(t, err)
	var bundle *MarketItem
	for i := range items {
		if items[i].ID == "alice/demo" {
			bundle = &items[i]
		}
	}
	require.NotNil(t, bundle)
	require.Equal(t, "bundle", bundle.Kind)
	require.Equal(t, "community", bundle.Tier)
	require.Len(t, bundle.Plugins, 1)
	require.Equal(t, reg.URL+"#bark", bundle.Plugins[0].URL)
}

func TestNormalizeBundleManifest_RejectsLegacyIDMember(t *testing.T) {
	// 旧 {id} 形态：解析时直接判非法，不按当前市场清单猜来源。
	_, err := parseBundleManifestBytes([]byte(`{"id":"combo","name":"组合","plugins":[{"id":"bark"}]}`))
	require.ErrorIs(t, err, ErrPluginBundleInvalid)

	// 非 http(s) 链接。
	_, err = normalizeBundleManifest(bundleManifest{
		ID:   "combo",
		Name: "组合",
		Plugins: []BundleMember{{URL: "ftp://example.com/registry.json#bark"}},
	})
	require.ErrorIs(t, err, ErrPluginBundleInvalid)

	// 缺 fragment。
	_, err = normalizeBundleManifest(bundleManifest{
		ID:   "combo",
		Name: "组合",
		Plugins: []BundleMember{{URL: "https://example.com/registry.json"}},
	})
	require.ErrorIs(t, err, ErrPluginBundleInvalid)

	// 空链接。
	_, err = normalizeBundleManifest(bundleManifest{
		ID:   "combo",
		Name: "组合",
		Plugins: []BundleMember{{}},
	})
	require.ErrorIs(t, err, ErrPluginBundleInvalid)
}

func TestNormalizeBundleManifest_DedupeAndLimits(t *testing.T) {
	// 同链接去重（base+fragment）。
	manifest := bundleManifest{
		ID:   "combo",
		Name: "组合",
		Plugins: []BundleMember{
			{URL: "https://example.com/registry.json#bark"},
			{URL: "https://example.com/registry.json#bark"},
			{URL: "https://other.example.com/registry.json#rsshub"},
		},
	}
	got, err := normalizeBundleManifest(manifest)
	require.NoError(t, err)
	require.Len(t, got.Plugins, 2)

	// 成员数为 0：非法。
	_, err = normalizeBundleManifest(bundleManifest{ID: "combo", Name: "组合"})
	require.ErrorIs(t, err, ErrPluginBundleInvalid)

	// 超过 64 个成员：非法。
	many := make([]BundleMember, 0, 65)
	for i := 0; i < 65; i++ {
		many = append(many, BundleMember{URL: "https://example.com/registry.json#p" + string(rune('a'+i%26))})
	}
	_, err = normalizeBundleManifest(bundleManifest{ID: "combo", Name: "组合", Plugins: many})
	require.ErrorIs(t, err, ErrPluginBundleInvalid)
}

func TestFetchPluginMarkets_NamespacesThirdPartyBundleIDs(t *testing.T) {
	newMarket := func() *httptest.Server {
		return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, _ *http.Request) {
			_, _ = w.Write([]byte(`{"version":1,"bundles":[{"id":"combo","name":"组合","plugins":[{"url":"https://example.com/registry.json#bark"}]}],"plugins":[]}`))
		}))
	}
	official := newMarket()
	defer official.Close()
	third := newMarket()
	defer third.Close()
	items, err := FetchPluginMarkets(context.Background(), official.Client(), []string{official.URL, third.URL})
	require.NoError(t, err)
	var bundles []MarketItem
	for _, it := range items {
		if it.Kind == "bundle" {
			bundles = append(bundles, it)
		}
	}
	require.Len(t, bundles, 2, "不同市场源的同 id 插件包都应保留")
	require.Equal(t, "official", bundles[0].Tier)
	require.Equal(t, "combo", bundles[0].ID)
	require.Equal(t, "community", bundles[1].Tier, "非官方源统一归 community")
	require.True(t, strings.HasPrefix(bundles[1].ID, "thirdparty:"), bundles[1].ID)
	require.True(t, strings.HasSuffix(bundles[1].ID, ":combo"), bundles[1].ID)
}

func TestImportedBundleItems_FetchesInParallel(t *testing.T) {
	rawSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/one.json":
			_, _ = w.Write([]byte(`{"id":"one","name":"导入一","plugins":[{"url":"https://example.com/registry.json#x"}]}`))
		case "/two.json":
			_, _ = w.Write([]byte(`{"id":"two","name":"导入二","plugins":[{"url":"https://example.com/registry.json#x"}]}`))
		default:
			w.WriteHeader(http.StatusNotFound)
		}
	}))
	defer rawSrv.Close()

	db := testutil.NewTestDB(t)
	svc := newBundleTestServiceOnDB(t, db, "", rawSrv.Client())
	ctx := context.Background()
	require.NoError(t, svc.settings.Set(ctx, importedBundlesSettingKey,
		`["`+rawSrv.URL+`/one.json","`+rawSrv.URL+`/two.json"]`))

	items := svc.importedBundleItems(ctx)
	require.Len(t, items, 2)
	ids := map[string]bool{}
	for _, it := range items {
		ids[it.ID] = true
	}
	require.True(t, ids["imported:"+sha1Prefix(rawSrv.URL+"/one.json")+":one"])
	require.True(t, ids["imported:"+sha1Prefix(rawSrv.URL+"/two.json")+":two"])
}

// sha1Prefix 复制导入命名空间取前 6 位 hex 的口径，便于测试拼 id。
func sha1Prefix(raw string) string {
	sum := sha1.Sum([]byte(raw))
	return hex.EncodeToString(sum[:6])
}

var _ = plugin.NewRegistry
