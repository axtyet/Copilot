package service_test

import (
	"context"
	"encoding/json"
	"errors"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

// entryCardTestPlugin test-only 假插件：注册 entry.card.decorate 能力，返回预置应答；记录收到的请求。
type entryCardTestPlugin struct {
	meta plugin.Meta
	resp plugin.EntryCardDecorateResponse
	err  error
	got  *plugin.EntryCardDecorateRequest
}

func (p *entryCardTestPlugin) Meta() plugin.Meta                          { return p.meta }
func (p *entryCardTestPlugin) Actions() []plugin.Action                  { return nil }
func (p *entryCardTestPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (p *entryCardTestPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (p *entryCardTestPlugin) FetchClassifiers() []plugin.FetchClassifier  { return nil }
func (p *entryCardTestPlugin) Contributions() []plugin.Contribution      { return nil }

func (p *entryCardTestPlugin) RegisterCapabilities(_ context.Context, r *plugin.CapabilityRegistrar) error {
	return r.Register(plugin.PermissionEntryCardDecorate, func(_ context.Context, req plugin.CapabilityRequest) (plugin.CapabilityResult, error) {
		if p.got != nil {
			var decoded plugin.EntryCardDecorateRequest
			if len(req.Payload) > 0 {
				_ = json.Unmarshal(req.Payload, &decoded)
			}
			*p.got = decoded
		}
		if p.err != nil {
			return plugin.CapabilityResult{}, p.err
		}
		raw, err := json.Marshal(p.resp)
		if err != nil {
			return plugin.CapabilityResult{}, err
		}
		return plugin.CapabilityResult{Payload: raw}, nil
	})
}

func newEntryCardService(t *testing.T, entries map[int64]model.Entry, plugins ...*entryCardTestPlugin) service.PluginService {
	t.Helper()
	registry := plugin.NewRegistry()
	for _, p := range plugins {
		require.NoError(t, registry.Register(p))
	}
	repo := invokeEntryRepo{entries: entries}
	return service.NewPluginService(registry, newFakePluginRepo(), newSettingsStub(), service.WithInvokeRepos(&repo, nil, nil))
}

// TestEntryCardDecorations_Blur 正常路径：插件返回 blur，条目 id / FeedID 原样透传，结果落到出参。
func TestEntryCardDecorations_Blur(t *testing.T) {
	ctx := context.Background()
	var got plugin.EntryCardDecorateRequest
	p := &entryCardTestPlugin{
		meta: plugin.Meta{ID: "r18guard", Name: "R18 Guard", Builtin: true},
		got:  &got,
		resp: plugin.EntryCardDecorateResponse{Decorations: map[string]plugin.EntryCardDecoration{
			"10": {Kind: plugin.EntryCardDecorationBlur},
			"11": {Kind: plugin.EntryCardDecorationBlur},
		}},
	}
	svc := newEntryCardService(t, map[int64]model.Entry{
		10: {ID: 10, FeedID: 1},
		11: {ID: 11, FeedID: 2},
	}, p)

	out, err := svc.EntryCardDecorations(ctx, []int64{10, 11, 12})
	require.NoError(t, err)
	require.Len(t, out, 2)
	require.Equal(t, plugin.EntryCardDecoration{Kind: plugin.EntryCardDecorationBlur}, out[10])
	require.Equal(t, plugin.EntryCardDecoration{Kind: plugin.EntryCardDecorationBlur}, out[11])

	require.Len(t, got.Entries, 2, "查不到的 12 不该交给插件")
	require.Equal(t, int64(10), got.Entries[0].ID)
	require.Equal(t, int64(1), got.Entries[0].FeedID)
	require.Equal(t, int64(11), got.Entries[1].ID)
	require.Equal(t, int64(2), got.Entries[1].FeedID)
}

// TestEntryCardDecorations_MultiplePluginsMerge 多插件结果按 entryId 合并（先到先得，冲突不覆盖）。
func TestEntryCardDecorations_MultiplePluginsMerge(t *testing.T) {
	ctx := context.Background()
	a := &entryCardTestPlugin{
		meta: plugin.Meta{ID: "plugin-a", Name: "A", Builtin: true},
		resp: plugin.EntryCardDecorateResponse{Decorations: map[string]plugin.EntryCardDecoration{
			"10": {Kind: plugin.EntryCardDecorationBlur},
		}},
	}
	b := &entryCardTestPlugin{
		meta: plugin.Meta{ID: "plugin-b", Name: "B", Builtin: true},
		resp: plugin.EntryCardDecorateResponse{Decorations: map[string]plugin.EntryCardDecoration{
			"11": {Kind: plugin.EntryCardDecorationBlur},
		}},
	}
	svc := newEntryCardService(t, map[int64]model.Entry{10: {ID: 10, FeedID: 1}, 11: {ID: 11, FeedID: 1}}, a, b)

	out, err := svc.EntryCardDecorations(ctx, []int64{10, 11})
	require.NoError(t, err)
	require.Len(t, out, 2)
	require.Equal(t, plugin.EntryCardDecorationBlur, out[10].Kind)
	require.Equal(t, plugin.EntryCardDecorationBlur, out[11].Kind)
}

// TestEntryCardDecorations_ErrorSkipped 插件报错不阻断其它插件与主流程。
func TestEntryCardDecorations_ErrorSkipped(t *testing.T) {
	ctx := context.Background()
	failing := &entryCardTestPlugin{
		meta: plugin.Meta{ID: "broken", Name: "Broken", Builtin: true},
		err:  errors.New("boom"),
	}
	ok := &entryCardTestPlugin{
		meta: plugin.Meta{ID: "ok", Name: "OK", Builtin: true},
		resp: plugin.EntryCardDecorateResponse{Decorations: map[string]plugin.EntryCardDecoration{
			"10": {Kind: plugin.EntryCardDecorationBlur},
		}},
	}
	svc := newEntryCardService(t, map[int64]model.Entry{10: {ID: 10, FeedID: 1}}, failing, ok)

	out, err := svc.EntryCardDecorations(ctx, []int64{10})
	require.NoError(t, err)
	require.Len(t, out, 1)
	require.Equal(t, plugin.EntryCardDecorationBlur, out[10].Kind)
}

// TestEntryCardDecorations_UnknownKindIgnored 只接受 blur，其它 kind 一律忽略。
func TestEntryCardDecorations_UnknownKindIgnored(t *testing.T) {
	ctx := context.Background()
	p := &entryCardTestPlugin{
		meta: plugin.Meta{ID: "r18guard", Name: "R18 Guard", Builtin: true},
		resp: plugin.EntryCardDecorateResponse{Decorations: map[string]plugin.EntryCardDecoration{
			"10": {Kind: "hide"},
			"11": {Kind: plugin.EntryCardDecorationBlur},
		}},
	}
	svc := newEntryCardService(t, map[int64]model.Entry{10: {ID: 10, FeedID: 1}, 11: {ID: 11, FeedID: 1}}, p)

	out, err := svc.EntryCardDecorations(ctx, []int64{10, 11})
	require.NoError(t, err)
	require.Len(t, out, 1)
	require.Equal(t, plugin.EntryCardDecorationBlur, out[11].Kind)
}

// TestEntryCardDecorations_EmptyInput 空 / nil 输入返回非 nil 空 map，不调插件。
func TestEntryCardDecorations_EmptyInput(t *testing.T) {
	ctx := context.Background()
	var got plugin.EntryCardDecorateRequest
	p := &entryCardTestPlugin{
		meta: plugin.Meta{ID: "r18guard", Name: "R18 Guard", Builtin: true},
		got:  &got,
		resp: plugin.EntryCardDecorateResponse{Decorations: map[string]plugin.EntryCardDecoration{
			"10": {Kind: plugin.EntryCardDecorationBlur},
		}},
	}
	svc := newEntryCardService(t, map[int64]model.Entry{10: {ID: 10, FeedID: 1}}, p)

	out, err := svc.EntryCardDecorations(ctx, nil)
	require.NoError(t, err)
	require.NotNil(t, out)
	require.Empty(t, out)

	out, err = svc.EntryCardDecorations(ctx, []int64{})
	require.NoError(t, err)
	require.NotNil(t, out)
	require.Empty(t, out)

	require.Empty(t, got.Entries, "空输入不该触发能力调用")
}

// TestEntryCardDecorations_DisabledSkipped 停用插件不参与聚合。
func TestEntryCardDecorations_DisabledSkipped(t *testing.T) {
	ctx := context.Background()
	p := &entryCardTestPlugin{
		meta: plugin.Meta{ID: "r18guard", Name: "R18 Guard", Builtin: true},
		resp: plugin.EntryCardDecorateResponse{Decorations: map[string]plugin.EntryCardDecoration{
			"10": {Kind: plugin.EntryCardDecorationBlur},
		}},
	}
	registry := plugin.NewRegistry()
	require.NoError(t, registry.Register(p))
	require.True(t, registry.SetEnabled("r18guard", false))
	repo := invokeEntryRepo{entries: map[int64]model.Entry{10: {ID: 10, FeedID: 1}}}
	svc := service.NewPluginService(registry, newFakePluginRepo(), newSettingsStub(), service.WithInvokeRepos(&repo, nil, nil))

	out, err := svc.EntryCardDecorations(ctx, []int64{10})
	require.NoError(t, err)
	require.Empty(t, out)
}

// TestEntryCardDecorations_ExternalNotGrantedSkipped 外部插件未授权该能力词 ⇒ 跳过；授权后参与聚合。
func TestEntryCardDecorations_ExternalNotGrantedSkipped(t *testing.T) {
	ctx := context.Background()
	db := testutil.NewTestDB(t)
	grantRepo := repository.NewPluginGrantRepository(db)
	p := &entryCardTestPlugin{
		meta: plugin.Meta{ID: "ext-r18", Name: "Ext R18", Builtin: false, Permissions: []string{plugin.PermissionEntryCardDecorate}},
		resp: plugin.EntryCardDecorateResponse{Decorations: map[string]plugin.EntryCardDecoration{
			"10": {Kind: plugin.EntryCardDecorationBlur},
		}},
	}
	registry := plugin.NewRegistry()
	require.NoError(t, registry.Register(p))
	repo := invokeEntryRepo{entries: map[int64]model.Entry{10: {ID: 10, FeedID: 1}}}

	svc := service.NewPluginService(registry, newFakePluginRepo(), newSettingsStub(),
		service.WithInvokeRepos(&repo, nil, nil), service.WithPluginGrantRepo(grantRepo))

	out, err := svc.EntryCardDecorations(ctx, []int64{10})
	require.NoError(t, err)
	require.Empty(t, out, "未授权的外部插件必须跳过")

	// 显式授权后再调：该插件参与聚合。
	require.NoError(t, grantRepo.Sync(ctx, "ext-r18", []repository.PluginGrant{
		{PluginID: "ext-r18", Kind: repository.PluginGrantKindCapability, Value: plugin.PermissionEntryCardDecorate, Source: repository.PluginGrantSourceUser},
	}))
	out, err = svc.EntryCardDecorations(ctx, []int64{10})
	require.NoError(t, err)
	require.Len(t, out, 1)
	require.Equal(t, plugin.EntryCardDecorationBlur, out[10].Kind)
}

// TestEntryCardDecorations_Dedup 重复 id 与非正数 id 先在入口层去重 / 剔除。
func TestEntryCardDecorations_Dedup(t *testing.T) {
	ctx := context.Background()
	var got plugin.EntryCardDecorateRequest
	p := &entryCardTestPlugin{
		meta: plugin.Meta{ID: "r18guard", Name: "R18 Guard", Builtin: true},
		got:  &got,
		resp: plugin.EntryCardDecorateResponse{Decorations: map[string]plugin.EntryCardDecoration{
			"10": {Kind: plugin.EntryCardDecorationBlur},
		}},
	}
	svc := newEntryCardService(t, map[int64]model.Entry{10: {ID: 10, FeedID: 1}}, p)

	out, err := svc.EntryCardDecorations(ctx, []int64{10, 10, 0, -5})
	require.NoError(t, err)
	require.Len(t, out, 1)
	require.Len(t, got.Entries, 1)
	require.Equal(t, int64(10), got.Entries[0].ID)
}

// TestEntryCardDecorations_TruncatedToLimit 超过上限的 id 截断到 200，不报错。
func TestEntryCardDecorations_TruncatedToLimit(t *testing.T) {
	ctx := context.Background()
	var got plugin.EntryCardDecorateRequest
	p := &entryCardTestPlugin{
		meta: plugin.Meta{ID: "r18guard", Name: "R18 Guard", Builtin: true},
		got:  &got,
		resp: plugin.EntryCardDecorateResponse{Decorations: map[string]plugin.EntryCardDecoration{}},
	}
	entries := map[int64]model.Entry{}
	ids := make([]int64, 0, 201)
	for i := int64(1); i <= 201; i++ {
		ids = append(ids, i)
		entries[i] = model.Entry{ID: i, FeedID: 1}
	}
	svc := newEntryCardService(t, entries, p)

	out, err := svc.EntryCardDecorations(ctx, ids)
	require.NoError(t, err)
	require.NotNil(t, out)
	require.Len(t, got.Entries, 200, "交给插件的条目数不得超过上限")
}
