package service_test

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"sync"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/internal/service"
)

// 本文件走宿主 + 服务层真链路扫挂 cli-json 插件：manifest 落盘 → Ensure 注册 → 授权/启用门禁 →
// 派发命令 → 取回翻译结果；不 mock 子进程（脚本真拉起、真执行）。

type fakeGrantRepo struct {
	mu      sync.Mutex
	grants  []repository.PluginGrant
	consent map[string]string
}

func (r *fakeGrantRepo) List(_ context.Context, pluginID string) ([]repository.PluginGrant, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	var out []repository.PluginGrant
	for _, g := range r.grants {
		if g.PluginID == pluginID {
			out = append(out, g)
		}
	}
	return out, nil
}
func (r *fakeGrantRepo) ListAll(context.Context) ([]repository.PluginGrant, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.grants, nil
}
func (r *fakeGrantRepo) Sync(_ context.Context, pluginID string, grants []repository.PluginGrant) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	kept := r.grants[:0]
	for _, g := range r.grants {
		if g.PluginID != pluginID {
			kept = append(kept, g)
		}
	}
	r.grants = append(kept, grants...)
	return nil
}
func (r *fakeGrantRepo) SyncWithConsent(_ context.Context, pluginID string, grants []repository.PluginGrant, consent *string) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	kept := r.grants[:0]
	for _, g := range r.grants {
		if g.PluginID != pluginID {
			kept = append(kept, g)
		}
	}
	r.grants = append(kept, grants...)
	if consent != nil {
		r.consent[pluginID] = *consent
	}
	return nil
}
func (r *fakeGrantRepo) DeleteAll(_ context.Context, pluginID string) (int64, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	var n int64
	kept := r.grants[:0]
	for _, g := range r.grants {
		if g.PluginID == pluginID {
			n++
		} else {
			kept = append(kept, g)
		}
	}
	r.grants = kept
	delete(r.consent, pluginID)
	return n, nil
}
func (r *fakeGrantRepo) SetConsent(_ context.Context, pluginID, consentJSON string) error {
	r.mu.Lock()
	defer r.mu.Unlock()
	r.consent[pluginID] = consentJSON
	return nil
}
func (r *fakeGrantRepo) GetConsent(_ context.Context, pluginID string) (string, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	return r.consent[pluginID], nil
}
func (r *fakeGrantRepo) States(context.Context) ([]repository.PluginGrantState, error) {
	r.mu.Lock()
	defer r.mu.Unlock()
	out := make([]repository.PluginGrantState, 0, len(r.consent))
	for id, c := range r.consent {
		out = append(out, repository.PluginGrantState{PluginID: id, Consent: c})
	}
	return out, nil
}

// writeCLIJSONPlugin 在 pluginsDir 下落盘一个 translate 契约的 cli-json 插件。
func writeCLIJSONPlugin(t *testing.T, pluginsDir, id string, enabled bool) {
	t.Helper()
	dir := filepath.Join(pluginsDir, id)
	require.NoError(t, os.MkdirAll(dir, 0o755))
	manifest := `{
  "id": "` + id + `",
  "name": "CLI 翻译示例",
  "version": "0.1.0",
  "transport": "cli-json",
  "permissions": ["translate.text"],
  "cli": {
    "contract": "translate",
    "command": "./translate.sh",
    "timeoutMs": 5000,
    "provider": {"id": "demo", "label": "本地 CLI 示例"}
  }
}`
	require.NoError(t, os.WriteFile(filepath.Join(dir, "plugin.json"), []byte(manifest), 0o644))
	script := "#!/bin/sh\ncat >/dev/null\nprintf '{\"texts\":[\"译文\"]}\\n'\n"
	require.NoError(t, os.WriteFile(filepath.Join(dir, "translate.sh"), []byte(script), 0o755))
}

func TestPluginCLIJSON_EnsureAndInvoke(t *testing.T) {
	pluginsDir := t.TempDir()
	writeCLIJSONPlugin(t, pluginsDir, "cli-demo", true)
	repo := newFakePluginRepo()
	repo.states["cli-demo"] = true

	reg := plugin.NewRegistry()
	host := service.NewPluginHost(reg, repo, pluginsDir)
	require.NoError(t, host.Ensure(context.Background()))

	svc := service.NewPluginService(reg, repo, newSettingsStub(),
		service.WithPluginHost(host), service.WithPluginGrantRepo(&fakeGrantRepo{consent: map[string]string{}})).(service.PluginGrantsService)

	// 真授权路径：显式授予 translate.text。
	_, err := svc.SetPluginGrants(context.Background(), "cli-demo", []string{plugin.PermissionTranslateText}, nil, nil, "user")
	require.NoError(t, err)

	items := reg.Catalog()
	var item *plugin.CatalogItem
	for i := range items {
		if items[i].ID == "cli-demo" {
			item = &items[i]
		}
	}
	require.NotNil(t, item)
	require.True(t, item.Enabled)
	require.Equal(t, plugin.TransportCLIJSON, item.Transport)

	// Provider 目录能看到 translate 通道。
	var translateProvider *plugin.ProviderDescriptor
	for _, entry := range reg.Providers() {
		if entry.Desc.Kind == plugin.ProviderKindTranslate {
			d := entry.Desc
			translateProvider = &d
		}
	}
	require.NotNil(t, translateProvider)
	require.Equal(t, "demo", translateProvider.ID)

	payload, _ := json.Marshal(plugin.TranslateRequest{Texts: []string{"hello"}, TargetLang: "zh"})
	res, err := svc.InvokeCapability(context.Background(), "cli-demo", plugin.PermissionTranslateText, payload)
	require.NoError(t, err)
	var out plugin.TranslateResponse
	require.NoError(t, json.Unmarshal(res.Payload, &out))
	require.Equal(t, []string{"译文"}, out.Texts)

	// 诊断快照：最近一次调用成功、无错误原因。
	state, ok := host.CLIJSONState("cli-demo")
	require.True(t, ok)
	require.True(t, state.LastOK)
	require.Empty(t, state.LastError)
	require.Equal(t, plugin.CliJSONContractTranslate, state.Contract)
}

func TestPluginCLIJSON_DisabledRejected(t *testing.T) {
	pluginsDir := t.TempDir()
	writeCLIJSONPlugin(t, pluginsDir, "cli-off", false)
	repo := newFakePluginRepo()
	repo.states["cli-off"] = false

	reg := plugin.NewRegistry()
	host := service.NewPluginHost(reg, repo, pluginsDir)
	require.NoError(t, host.Ensure(context.Background()))

	svc := service.NewPluginService(reg, repo, newSettingsStub(), service.WithPluginHost(host)).(service.PluginGrantsService)
	payload, _ := json.Marshal(plugin.TranslateRequest{Texts: []string{"x"}, TargetLang: "zh"})
	_, err := svc.InvokeCapability(context.Background(), "cli-off", plugin.PermissionTranslateText, payload)
	require.ErrorIs(t, err, service.ErrPluginDisabled)
}

func TestPluginCLIJSON_GrantDenied(t *testing.T) {
	pluginsDir := t.TempDir()
	writeCLIJSONPlugin(t, pluginsDir, "cli-deny", true)
	repo := newFakePluginRepo()
	repo.states["cli-deny"] = true

	reg := plugin.NewRegistry()
	host := service.NewPluginHost(reg, repo, pluginsDir)
	require.NoError(t, host.Ensure(context.Background()))

	// 授权仓储为空：插件虽启用，但 translate.text 未授权 → 调用被门禁拦下。
	svc := service.NewPluginService(reg, repo, newSettingsStub(),
		service.WithPluginHost(host), service.WithPluginGrantRepo(&fakeGrantRepo{consent: map[string]string{}})).(service.PluginGrantsService)
	payload, _ := json.Marshal(plugin.TranslateRequest{Texts: []string{"x"}, TargetLang: "zh"})
	_, err := svc.InvokeCapability(context.Background(), "cli-deny", plugin.PermissionTranslateText, payload)
	require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)
}

// writeCLIJSONCustomPlugin 落盘任意 cli-json manifest + 脚本（favorite / sync 契约 e2e 用）。
func writeCLIJSONCustomPlugin(t *testing.T, pluginsDir, id, manifest, scriptName, scriptBody string) {
	t.Helper()
	dir := filepath.Join(pluginsDir, id)
	require.NoError(t, os.MkdirAll(dir, 0o755))
	require.NoError(t, os.WriteFile(filepath.Join(dir, "plugin.json"), []byte(manifest), 0o644))
	require.NoError(t, os.WriteFile(filepath.Join(dir, scriptName), []byte(scriptBody), 0o755))
}

// TestPluginCLIJSON_FavoriteBridge 收藏契约经注册表 FavoriteSourceProvider 枚举并真拉起脚本拉取收藏。
func TestPluginCLIJSON_FavoriteBridge(t *testing.T) {
	pluginsDir := t.TempDir()
	manifest := `{
	  "id": "cli-fav",
	  "name": "CLI 收藏示例",
	  "version": "0.1.0",
	  "transport": "cli-json",
	  "permissions": ["favorites.sync", "favorites.write"],
	  "cli": {
	    "contract": "favorite",
	    "command": "./fav.sh",
	    "timeoutMs": 5000,
	    "provider": {"id": "demo", "label": "演示收藏"}
	  }
	}`
	script := "#!/bin/sh\ncat >/dev/null\nprintf '{\"items\":[{\"id\":\"a1\",\"title\":\"标题\",\"url\":\"https://x/a1\"}],\"done\":true}\n'\n"
	writeCLIJSONCustomPlugin(t, pluginsDir, "cli-fav", manifest, "fav.sh", script)

	repo := newFakePluginRepo()
	repo.states["cli-fav"] = true
	reg := plugin.NewRegistry()
	host := service.NewPluginHost(reg, repo, pluginsDir)
	require.NoError(t, host.Ensure(context.Background()))

	svc := service.NewPluginService(reg, repo, newSettingsStub(),
		service.WithPluginHost(host), service.WithPluginGrantRepo(&fakeGrantRepo{consent: map[string]string{}})).(service.PluginGrantsService)
	_, err := svc.SetPluginGrants(context.Background(), "cli-fav",
		[]string{plugin.PermissionFavoritesSync, plugin.PermissionFavoritesWrite}, nil, nil, "user")
	require.NoError(t, err)

	// 注册表枚举到该收藏来源。
	var found *plugin.FavoriteSourceEntry
	for i := range reg.FavoriteSources() {
		if reg.FavoriteSources()[i].PluginID == "cli-fav" {
			found = &reg.FavoriteSources()[i]
		}
	}
	require.NotNil(t, found)
	require.Equal(t, "demo", found.Desc.ID)

	provider, desc, ok := reg.LookupFavoriteSource("cli-fav", "demo")
	require.True(t, ok)
	require.Equal(t, "demo", desc.ID)

	list, err := provider.PullFavorites(context.Background(), plugin.FavoritePullRequest{SourceID: "demo"})
	require.NoError(t, err)
	require.Len(t, list.Items, 1)
	require.Equal(t, "a1", list.Items[0].ID)
	require.True(t, list.Done)
}

// TestPluginCLIJSON_SyncBridge 同步源契约经 sync.source 能力派发，真拉起脚本返回 SyncResponse。
func TestPluginCLIJSON_SyncBridge(t *testing.T) {
	pluginsDir := t.TempDir()
	manifest := `{
	  "id": "cli-sync",
	  "name": "CLI 同步示例",
	  "version": "0.1.0",
	  "transport": "cli-json",
	  "permissions": ["sync.source"],
	  "cli": {
	    "contract": "sync",
	    "command": "./sync.sh",
	    "timeoutMs": 5000
	  }
	}`
	script := "#!/bin/sh\ncat >/dev/null\nprintf '{\"op\":\"feeds\",\"feeds\":{\"feeds\":[{\"key\":\"f1\",\"title\":\"订阅\",\"url\":\"https://x/feed\"}]}}\n'\n"
	writeCLIJSONCustomPlugin(t, pluginsDir, "cli-sync", manifest, "sync.sh", script)

	repo := newFakePluginRepo()
	repo.states["cli-sync"] = true
	reg := plugin.NewRegistry()
	host := service.NewPluginHost(reg, repo, pluginsDir)
	require.NoError(t, host.Ensure(context.Background()))

	svc := service.NewPluginService(reg, repo, newSettingsStub(),
		service.WithPluginHost(host), service.WithPluginGrantRepo(&fakeGrantRepo{consent: map[string]string{}})).(service.PluginGrantsService)
	_, err := svc.SetPluginGrants(context.Background(), "cli-sync",
		[]string{plugin.PermissionSyncSource}, nil, nil, "user")
	require.NoError(t, err)

	payload, _ := json.Marshal(plugin.SyncRequest{Op: plugin.SyncOpFeeds})
	res, err := svc.InvokeCapability(context.Background(), "cli-sync", plugin.PermissionSyncSource, payload)
	require.NoError(t, err)
	var resp plugin.SyncResponse
	require.NoError(t, json.Unmarshal(res.Payload, &resp))
	require.NotNil(t, resp.Feeds)
	require.Len(t, resp.Feeds.Feeds, 1)
	require.Equal(t, "f1", resp.Feeds.Feeds[0].Key)
}
