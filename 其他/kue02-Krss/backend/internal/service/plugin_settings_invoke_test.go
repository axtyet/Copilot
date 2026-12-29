package service_test

import (
	"context"
	"encoding/json"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/service"
)

// settingsResultAction 同时实现 plugin.Action 与 plugin.Invoker：返回固定的 InvokeResult，
// 用来模拟 settings 动作产出 hostOps 结果或记录注入的上下文字段。
type settingsResultAction struct {
	id     string
	result plugin.InvokeResult
	got    *plugin.InvokeRequest
}

func (a *settingsResultAction) ID() string             { return a.id }
func (a *settingsResultAction) Label() string          { return "settings 动作" }
func (a *settingsResultAction) Fields() []plugin.Field { return nil }
func (a *settingsResultAction) Execute(context.Context, plugin.ActionRequest) error {
	return nil
}
func (a *settingsResultAction) Invoke(_ context.Context, req plugin.InvokeRequest) (plugin.InvokeResult, error) {
	if a.got != nil {
		*a.got = req
	}
	return a.result, nil
}

// recordingFeedHost 是 PluginFeedHost 的测试替身：记录写调用、按配置返回错误。
type recordingFeedHost struct {
	feeds   []model.Feed
	updated []struct {
		ID  int64
		URL string
	}
	merged   []struct{ Src, Tgt int64 }
	listErr  error
	writeErr error
}

func (h *recordingFeedHost) List(context.Context, *int64) ([]model.Feed, error) {
	return h.feeds, h.listErr
}

func (h *recordingFeedHost) UpdateURL(_ context.Context, id int64, feedURL string) (model.Feed, error) {
	h.updated = append(h.updated, struct {
		ID  int64
		URL string
	}{ID: id, URL: feedURL})
	return model.Feed{ID: id}, h.writeErr
}

func (h *recordingFeedHost) MergeInto(_ context.Context, sourceID, targetID int64) (service.FeedMergeResult, error) {
	h.merged = append(h.merged, struct{ Src, Tgt int64 }{Src: sourceID, Tgt: targetID})
	return service.FeedMergeResult{}, h.writeErr
}

// settingsPlugin 是带 Meta.Settings 的插件替身（动作本身另挂在 Actions 上供 LookupAction 命中）。
type settingsPlugin struct {
	meta          plugin.Meta
	actions       []plugin.Action
	contributions []plugin.Contribution
}

func (p *settingsPlugin) Meta() plugin.Meta                          { return p.meta }
func (p *settingsPlugin) Actions() []plugin.Action                   { return p.actions }
func (p *settingsPlugin) Contributions() []plugin.Contribution       { return p.contributions }
func (p *settingsPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (p *settingsPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (p *settingsPlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }

func newSettingsInvokeService(t *testing.T, p *settingsPlugin, feedHost service.PluginFeedHost, opts ...service.PluginServiceOption) service.PluginService {
	t.Helper()
	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(p))
	base := []service.PluginServiceOption{service.WithPluginFeedHost(feedHost)}
	base = append(base, opts...)
	return service.NewPluginService(reg, newFakePluginRepo(), newSettingsStub(), base...)
}

// fakeFeedStats 是 PluginFeedStatsReader 的测试替身：按 feed id 返回固定条目数/星标数。
type fakeFeedStats struct {
	stats map[int64]struct{ Entries, Starred int64 }
}

func (f *fakeFeedStats) FeedEntryStats(_ context.Context, feedID int64) (int64, int64, error) {
	s := f.stats[feedID]
	return s.Entries, s.Starred, nil
}

// TestPluginInvoke_FeedsReadStats settings.section 动作声明 feeds:read 且宿主接了统计能力时，按 feed id 填 FeedStats。
func TestPluginInvoke_FeedsReadStats(t *testing.T) {
	ctx := context.Background()
	var got plugin.InvokeRequest
	action := &settingsResultAction{id: "instance.preview", got: &got}
	feedHost := &recordingFeedHost{feeds: []model.Feed{{ID: 1, Title: "A"}, {ID: 2, Title: "B"}}}
	stats := &fakeFeedStats{stats: map[int64]struct{ Entries, Starred int64 }{
		1: {Entries: 12, Starred: 3},
		2: {Entries: 40, Starred: 5},
	}}
	p := &settingsPlugin{
		meta: plugin.Meta{
			ID: "rsshub", Name: "RSSHub",
			Permissions: []string{"feeds:read"},
			Settings: &plugin.SettingsSchema{Groups: []plugin.SchemaGroup{{
				ID: "instance", Title: "实例",
				Actions: []plugin.SchemaAction{{ID: "instance.preview", Permissions: []string{"feeds:read"}}},
			}}},
		},
		actions: []plugin.Action{action},
	}
	svc := newSettingsInvokeService(t, p, feedHost, service.WithPluginFeedStats(stats))

	_, err := svc.Invoke(ctx, "rsshub", "instance.preview", plugin.InvokeRequest{Surface: plugin.SurfaceSettingsSection})
	require.NoError(t, err)
	require.Equal(t, plugin.FeedStat{Entries: 12, Starred: 3}, got.FeedStats["1"])
	require.Equal(t, plugin.FeedStat{Entries: 40, Starred: 5}, got.FeedStats["2"])
}

// TestPluginInvoke_FeedsReadFullInjection settings.section 动作声明 feeds:read 时注入**全量 feeds**（不受 selection 限制）。
func TestPluginInvoke_FeedsReadFullInjection(t *testing.T) {
	ctx := context.Background()
	var got plugin.InvokeRequest
	action := &settingsResultAction{id: "instance.preview", got: &got}
	feedHost := &recordingFeedHost{feeds: []model.Feed{{ID: 1, Title: "A"}, {ID: 2, Title: "B"}}}
	p := &settingsPlugin{
		meta: plugin.Meta{
			ID: "rsshub", Name: "RSSHub",
			Permissions: []string{"feeds:read"},
			Settings: &plugin.SettingsSchema{Groups: []plugin.SchemaGroup{{
				ID: "instance", Title: "实例",
				Actions: []plugin.SchemaAction{{ID: "instance.preview", Permissions: []string{"feeds:read"}}},
			}}},
		},
		actions: []plugin.Action{action},
	}
	svc := newSettingsInvokeService(t, p, feedHost)

	_, err := svc.Invoke(ctx, "rsshub", "instance.preview", plugin.InvokeRequest{Surface: plugin.SurfaceSettingsSection})
	require.NoError(t, err)
	require.Len(t, got.Feeds, 2, "settings 动作应拿到全量 feeds")
	require.Equal(t, int64(1), got.Feeds[0].ID)
	require.Equal(t, int64(2), got.Feeds[1].ID)
}

// TestPluginInvoke_HostOpsExecutes hostOps 声明 feeds:write 后由宿主白名单执行并回执 {ok,applied,errors}。
func TestPluginInvoke_HostOpsExecutes(t *testing.T) {
	ctx := context.Background()
	payload, err := json.Marshal(map[string]any{"ops": []map[string]any{
		{"op": "feed.updateUrl", "feedId": 7, "url": "https://new.example/rss"},
		{"op": "feed.merge", "sourceFeedId": 3, "targetFeedId": 4},
	}})
	require.NoError(t, err)
	action := &settingsResultAction{id: "instance.apply", result: plugin.InvokeResult{Kind: "hostOps", Payload: payload}}
	feedHost := &recordingFeedHost{}
	p := &settingsPlugin{
		meta: plugin.Meta{
			ID: "rsshub", Name: "RSSHub",
			Permissions: []string{"feeds:read", "feeds:write"},
			Settings: &plugin.SettingsSchema{Groups: []plugin.SchemaGroup{{
				ID: "instance", Title: "实例",
				Actions: []plugin.SchemaAction{{ID: "instance.apply", Result: "hostOps", Permissions: []string{"feeds:write"}}},
			}}},
		},
		actions: []plugin.Action{action},
	}
	svc := newSettingsInvokeService(t, p, feedHost)

	result, err := svc.Invoke(ctx, "rsshub", "instance.apply", plugin.InvokeRequest{Surface: plugin.SurfaceSettingsSection})
	require.NoError(t, err)
	require.Equal(t, "hostOps", result.Kind)
	require.Len(t, feedHost.updated, 1)
	require.Equal(t, int64(7), feedHost.updated[0].ID)
	require.Equal(t, "https://new.example/rss", feedHost.updated[0].URL)
	require.Len(t, feedHost.merged, 1)
	require.Equal(t, int64(3), feedHost.merged[0].Src)
	require.Equal(t, int64(4), feedHost.merged[0].Tgt)

	var receipt struct {
		OK      bool     `json:"ok"`
		Applied int      `json:"applied"`
		Errors  []string `json:"errors"`
	}
	require.NoError(t, json.Unmarshal(result.Payload, &receipt))
	require.True(t, receipt.OK)
	require.Equal(t, 2, receipt.Applied)
	require.Empty(t, receipt.Errors)
}

// TestPluginInvoke_HostOpsForbidden 未声明 feeds:write 的动作返回 hostOps 必须被拒绝（v2 §九-6 负例）。
func TestPluginInvoke_HostOpsForbidden(t *testing.T) {
	ctx := context.Background()
	payload, err := json.Marshal(map[string]any{"ops": []map[string]any{
		{"op": "feed.updateUrl", "feedId": 7, "url": "https://new.example/rss"},
	}})
	require.NoError(t, err)
	action := &settingsResultAction{id: "instance.apply", result: plugin.InvokeResult{Kind: "hostOps", Payload: payload}}
	feedHost := &recordingFeedHost{}
	p := &settingsPlugin{
		meta: plugin.Meta{
			ID: "rsshub", Name: "RSSHub",
			// 插件级有 feeds:write，但**动作级**没声明 —— 权限门按动作级 RequirePermissions 判，必须拒。
			Permissions: []string{"feeds:read", "feeds:write"},
			Settings: &plugin.SettingsSchema{Groups: []plugin.SchemaGroup{{
				ID: "instance", Title: "实例",
				Actions: []plugin.SchemaAction{{ID: "instance.apply", Result: "hostOps"}},
			}}},
		},
		actions: []plugin.Action{action},
	}
	svc := newSettingsInvokeService(t, p, feedHost)

	_, err = svc.Invoke(ctx, "rsshub", "instance.apply", plugin.InvokeRequest{Surface: plugin.SurfaceSettingsSection})
	require.Error(t, err)
	require.ErrorIs(t, err, service.ErrPluginHostOpsForbidden)
	require.Empty(t, feedHost.updated, "被拒绝时不得执行任何写操作")
	require.Empty(t, feedHost.merged)
}
