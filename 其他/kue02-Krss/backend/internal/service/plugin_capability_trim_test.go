package service_test

import (
	"context"
	"encoding/json"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

// capability 门禁（service.InvokeCapability）与 area 门禁（service.AreaContributions）
// 对「能力词带前后空白」必须同一口径：area 侧（plugin_grants.go 的 areaPermitted）先裁空白再比，
// capability 侧（capabilityPermission）也必须按裁后的词认，否则同一个 manifest 里写的
// " theme.write " 在授权页显示正常、area 贡献能渲染，按 key 派发却被判「没有这个能力」。
//
// 本文件自带夹具（capTrimPlugin / capTrimFixture），不依赖 plugin_area_grants_test.go 的辅助类型。

// capTrimPlugin 进程内假插件：主动注册能力 key（原样登记，可以带空白）+ 可选区域贡献。
type capTrimPlugin struct {
	meta  plugin.Meta
	keys  []string
	areas []plugin.AreaContribution
	views []plugin.View
	calls []plugin.CapabilityRequest
}

func (p *capTrimPlugin) Meta() plugin.Meta                            { return p.meta }
func (p *capTrimPlugin) Actions() []plugin.Action                     { return nil }
func (p *capTrimPlugin) SettingsSections() []plugin.SettingsSection   { return nil }
func (p *capTrimPlugin) EntryProcessors() []plugin.EntryProcessor     { return nil }
func (p *capTrimPlugin) FetchClassifiers() []plugin.FetchClassifier   { return nil }
func (p *capTrimPlugin) AreaContributions() []plugin.AreaContribution { return p.areas }
func (p *capTrimPlugin) Views() []plugin.View                         { return p.views }

func (p *capTrimPlugin) RegisterCapabilities(_ context.Context, r *plugin.CapabilityRegistrar) error {
	for _, key := range p.keys {
		key := key
		if err := r.Register(key, func(_ context.Context, req plugin.CapabilityRequest) (plugin.CapabilityResult, error) {
			p.calls = append(p.calls, req)
			return plugin.CapabilityResult{Payload: json.RawMessage(`{"ok":true}`)}, nil
		}); err != nil {
			return err
		}
	}
	return nil
}

// capTrimFixture 真注册表 + 真 service + 真授权仓储（内存 SQLite），插件是进程内假插件。
type capTrimFixture struct {
	svc service.PluginGrantsService
}

// newCapTrimFixture withGrants=false ⇒ 不接授权仓储（退回「声明即放行」）。
func newCapTrimFixture(t *testing.T, withGrants bool, plugins ...*capTrimPlugin) *capTrimFixture {
	t.Helper()
	reg := plugin.NewRegistry()
	for _, p := range plugins {
		for _, item := range p.areas {
			// 夹具先过宿主归一校验：否则「被剔除」可能只是写法不合法，而不是权限门在起作用。
			require.Empty(t, plugin.AreaContributionProblem(item), "夹具贡献 %q 必须先过宿主归一校验", item.ID)
		}
		require.NoError(t, reg.Register(p))
	}
	var opts []service.PluginServiceOption
	if withGrants {
		opts = append(opts, service.WithPluginGrantRepo(repository.NewPluginGrantRepository(testutil.NewTestDB(t))))
	}
	svc, ok := service.NewPluginService(reg, newFakePluginRepo(), newSettingsStub(), opts...).(service.PluginGrantsService)
	require.True(t, ok, "service 必须实现 PluginGrantsService")
	return &capTrimFixture{svc: svc}
}

// grant 走用户在插件页保存授权的那条真路径（只能授 manifest 声明过的词）。
func (f *capTrimFixture) grant(t *testing.T, pluginID string, capabilities ...string) {
	t.Helper()
	_, err := f.svc.SetPluginGrants(context.Background(), pluginID, capabilities, nil, nil, "user")
	require.NoError(t, err)
}

// views 走视图下发的那条真路径（service.Views，不直连注册表）。
func (f *capTrimFixture) views(t *testing.T) []plugin.View {
	t.Helper()
	svc, ok := f.svc.(service.PluginService)
	require.True(t, ok, "service 必须实现 PluginService")
	return svc.Views(context.Background())
}

// capTrimActionArea 入口动作型贡献：所需能力词写在贡献自身。
func capTrimActionArea(id string, area plugin.Area, action string, requirePermissions ...string) plugin.AreaContribution {
	return plugin.AreaContribution{
		ID:                 id,
		Area:               area,
		Title:              plugin.Plain(id),
		Action:             action,
		RequirePermissions: requirePermissions,
	}
}

// capTrimAreaIDs 这次下发里有哪些贡献（宿主归一后的 id = "<pluginID>:<localId>"）。
func capTrimAreaIDs(res service.PluginAreasResult) []string {
	out := make([]string, 0, len(res.Areas))
	for _, item := range res.Areas {
		out = append(out, item.ID)
	}
	return out
}

// TestPluginService_InvokeCapability_WhitespaceKeyMatchesAreaGate 带空白的 capability key
// 与 area 门禁得到一致判定（放行 / 拒绝都按裁后的词）。
func TestPluginService_InvokeCapability_WhitespaceKeyMatchesAreaGate(t *testing.T) {
	ctx := context.Background()
	padded := "  " + plugin.PermissionThemeWrite + "\t"

	newPlugin := func() *capTrimPlugin {
		return &capTrimPlugin{
			meta: plugin.Meta{ID: "ext-ws", Name: "外部空白 key",
				Permissions: []string{plugin.PermissionThemeWrite}},
			// 插件按带空白的 key 登记能力；manifest 里的区域贡献也写带空白的词。
			keys:  []string{padded},
			areas: []plugin.AreaContribution{capTrimActionArea("open", plugin.AreaEntryContextMenu, "open", padded)},
		}
	}

	t.Run("没授权：两道门都拒绝", func(t *testing.T) {
		p := newPlugin()
		f := newCapTrimFixture(t, true, p)

		require.Empty(t, capTrimAreaIDs(f.svc.AreaContributions(ctx)), "area 门禁：没授权不渲染")
		_, err := f.svc.InvokeCapability(ctx, "ext-ws", padded, json.RawMessage(`{}`))
		require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted,
			"capability 门禁：带空白的 key 按裁后的词判「声明了但没授权」，与 area 门禁一致")
		require.Empty(t, p.calls, "未授权不能派发到插件")
	})

	t.Run("已授权：两道门都放行", func(t *testing.T) {
		p := newPlugin()
		f := newCapTrimFixture(t, true, p)
		f.grant(t, "ext-ws", plugin.PermissionThemeWrite)

		require.Equal(t, []string{"ext-ws:open"}, capTrimAreaIDs(f.svc.AreaContributions(ctx)),
			"area 门禁：已授权就渲染")
		res, err := f.svc.InvokeCapability(ctx, "ext-ws", padded, json.RawMessage(`{"id":7}`))
		require.NoError(t, err, "capability 门禁：已授权就放行（修复前这里报「插件没有这个能力」）")
		require.JSONEq(t, `{"ok":true}`, string(res.Payload))
		require.Len(t, p.calls, 1)
		require.Equal(t, padded, p.calls[0].Key, "派发仍用注册表登记的原样 key（注册表按 key 精确匹配，不改）")
		require.JSONEq(t, `{"id":7}`, string(p.calls[0].Payload))
	})

	t.Run("带空白但插件没按原样登记：仍是未知能力", func(t *testing.T) {
		// 注册表按 key 精确匹配（sdk/plugin/registry.go 的 HasCapability / DispatchCapability），
		// 本次只统一「权限词裁剪」口径，不放宽「谁实现了什么」的匹配 —— 插件登记的是裁过的词，
		// 调用方传带空白的 key 依然 404。
		p := &capTrimPlugin{
			meta: plugin.Meta{ID: "ext-trim", Name: "外部裁过词",
				Permissions: []string{plugin.PermissionThemeWrite}},
			keys: []string{plugin.PermissionThemeWrite},
		}
		f := newCapTrimFixture(t, true, p)
		f.grant(t, "ext-trim", plugin.PermissionThemeWrite)

		_, err := f.svc.InvokeCapability(ctx, "ext-trim", padded, nil)
		require.ErrorIs(t, err, service.ErrPluginCapabilityUnknown)
		require.Empty(t, p.calls)
	})
}

// TestPluginService_InvokeCapability_WhitespaceDoesNotWidenInvalidKeys 裁空白不放宽：
// 裁完仍不是能力词的 key（空串 / 纯空白 / 非法字符 / 自造词）一律仍然拒绝。
func TestPluginService_InvokeCapability_WhitespaceDoesNotWidenInvalidKeys(t *testing.T) {
	ctx := context.Background()
	keys := []string{
		" theme.apply ",   // 自造词（裁后仍不在词表）
		"\ttheme.apply\n", // 同上，换空白字符
		"   ",             // 纯空白：裁完是空串
		" theme.write! ",  // 非法字符
		" theme.writ ",    // 少一截尾巴的词（裁后仍不是能力词）
	}
	p := &capTrimPlugin{
		meta: plugin.Meta{ID: "ext-bad", Name: "外部非法词",
			Permissions: []string{plugin.PermissionThemeWrite, plugin.PermissionEntriesRead, plugin.PermissionExport}},
		keys: keys,
	}
	f := newCapTrimFixture(t, true, p)
	// 该授的都授了：证明拒绝来自「词不合法」，不是「没授权」。
	f.grant(t, "ext-bad", plugin.PermissionThemeWrite, plugin.PermissionEntriesRead, plugin.PermissionExport)

	for _, key := range keys {
		_, err := f.svc.InvokeCapability(ctx, "ext-bad", key, nil)
		require.ErrorIs(t, err, service.ErrPluginCapabilityUnknown, "裁空白后仍不是能力词 ⇒ 仍然拒绝：%q", key)
	}
	require.Empty(t, p.calls, "非法 key 一个都不能派发到插件")
}

// TestPluginService_InvokeCapability_KnownKeysUnchanged 两个已知内部 capability
// （entry.process / render.decorate）行为不变：都要求 entries:read，entries:full 蕴含 entries:read。
func TestPluginService_InvokeCapability_KnownKeysUnchanged(t *testing.T) {
	ctx := context.Background()
	known := []string{plugin.CapabilityKeyEntryProcess, plugin.CapabilityKeyRenderDecorate}

	newPlugin := func() *capTrimPlugin {
		return &capTrimPlugin{
			meta: plugin.Meta{ID: "ext-internal", Name: "外部内部能力",
				Permissions: []string{plugin.PermissionEntriesRead, plugin.PermissionEntriesFull}},
			keys: known,
		}
	}

	t.Run("没授权：两个内部 key 都判未授权", func(t *testing.T) {
		p := newPlugin()
		f := newCapTrimFixture(t, true, p)

		for _, key := range known {
			_, err := f.svc.InvokeCapability(ctx, "ext-internal", key, nil)
			require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted, "%s 需要 entries:read", key)
		}
		require.Empty(t, p.calls)
	})

	t.Run("授了 entries:read：两个内部 key 都派发", func(t *testing.T) {
		p := newPlugin()
		f := newCapTrimFixture(t, true, p)
		f.grant(t, "ext-internal", plugin.PermissionEntriesRead)

		for _, key := range known {
			_, err := f.svc.InvokeCapability(ctx, "ext-internal", key, nil)
			require.NoError(t, err, "%s 行为不变", key)
		}
		require.Len(t, p.calls, 2)
	})

	t.Run("entries:full 蕴含 entries:read", func(t *testing.T) {
		p := newPlugin()
		f := newCapTrimFixture(t, true, p)
		f.grant(t, "ext-internal", plugin.PermissionEntriesFull)

		for _, key := range known {
			_, err := f.svc.InvokeCapability(ctx, "ext-internal", key, nil)
			require.NoError(t, err, "%s 由 entries:full 蕴含", key)
		}
		require.Len(t, p.calls, 2)
	})

	t.Run("带空白的内部 key 与裁后词同一口径", func(t *testing.T) {
		padded := " " + plugin.CapabilityKeyEntryProcess + " "
		p := &capTrimPlugin{
			meta: plugin.Meta{ID: "ext-internal-ws", Name: "外部空白内部能力",
				Permissions: []string{plugin.PermissionEntriesRead}},
			keys: []string{padded},
		}
		f := newCapTrimFixture(t, true, p)

		_, err := f.svc.InvokeCapability(ctx, "ext-internal-ws", padded, nil)
		require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted, "没授权仍然拒绝")

		f.grant(t, "ext-internal-ws", plugin.PermissionEntriesRead)
		_, err = f.svc.InvokeCapability(ctx, "ext-internal-ws", padded, nil)
		require.NoError(t, err, "授了 entries:read 就放行（裁空白口径与 area 门禁一致）")
		require.Len(t, p.calls, 1)
	})
}

// TestPluginService_Views_WhitespacePermissionsMatchGrantGate 视图下发与授权门禁同一裁空白口径。
//
// 注册表注入给沙箱 bridge 的 permissions 现在是规范词（sdk/plugin/registry.go 的 AllViews /
// sanitizeViews 走 normalizeRequirePermissions：裁空白 + 去重 + 丢空串），service 这层再按
// permissionAllowed 过滤成「声明 ∩ 已授权」—— 任何一侧不裁，manifest 写 " theme.write " 的插件
// 即使已授权，下发给 bridge 的 permissions 也会被整条过滤成 nil（前端 bridge.ts 用
// new Set(permissions) 精确匹配，注入带空白的原样词等于不给权限）。
func TestPluginService_Views_WhitespacePermissionsMatchGrantGate(t *testing.T) {
	padded := "  " + plugin.PermissionThemeWrite + "\t"
	selfMade := " theme.apply "

	newPlugin := func(perms ...string) *capTrimPlugin {
		return &capTrimPlugin{
			meta:  plugin.Meta{ID: "ext-view-ws", Name: "外部空白视图", Permissions: perms},
			views: []plugin.View{{ID: "ws", Label: "空白视图", Kind: plugin.ViewKindDeclarative}},
		}
	}

	t.Run("已授权：下发裁后的规范词，不含带空白的原样词", func(t *testing.T) {
		f := newCapTrimFixture(t, true, newPlugin(padded))
		f.grant(t, "ext-view-ws", plugin.PermissionThemeWrite)

		views := f.views(t)
		require.Len(t, views, 1)
		require.Equal(t, []string{plugin.PermissionThemeWrite}, views[0].Permissions,
			"必须下发裁后的规范词（bridge 用 Set 精确匹配，注入带空白的原样词等于不给权限）")
		require.NotContains(t, views[0].Permissions, padded, "带空白的原样词不能下发")
	})

	t.Run("没授权：permissions 为 nil", func(t *testing.T) {
		f := newCapTrimFixture(t, true, newPlugin(padded))

		views := f.views(t)
		require.Len(t, views, 1)
		require.Nil(t, views[0].Permissions, "没授权 ⇒ 一个词都不给")
	})

	t.Run("裁后为空串 / 未授权的自造词不放行；同裁后词只留一次", func(t *testing.T) {
		f := newCapTrimFixture(t, true, newPlugin(padded, plugin.PermissionThemeWrite, "   ", selfMade))
		f.grant(t, "ext-view-ws", plugin.PermissionThemeWrite)

		views := f.views(t)
		require.Len(t, views, 1)
		require.Equal(t, []string{plugin.PermissionThemeWrite}, views[0].Permissions)
	})
}

// TestPluginService_Views_EntriesFullImpliesEntriesRead 只授 entries:full 时视图仍要下发 entries:read。
//
// 修复前 Views 用裸 !effective[word] 过滤，丢了 entries:full ⇒ entries:read 这条蕴含 ——
// 沙箱 bridge 拿不到 entries:read，视图能打开但读不到条目。
func TestPluginService_Views_EntriesFullImpliesEntriesRead(t *testing.T) {
	p := &capTrimPlugin{
		meta: plugin.Meta{ID: "ext-view-full", Name: "外部全文视图",
			Permissions: []string{plugin.PermissionEntriesRead, plugin.PermissionEntriesFull}},
		views: []plugin.View{{ID: "full", Label: "全文视图", Kind: plugin.ViewKindDeclarative}},
	}
	f := newCapTrimFixture(t, true, p)
	f.grant(t, "ext-view-full", plugin.PermissionEntriesFull) // 只授 full

	views := f.views(t)
	require.Len(t, views, 1)
	require.Equal(t, []string{plugin.PermissionEntriesRead, plugin.PermissionEntriesFull}, views[0].Permissions,
		"只授 entries:full 时 entries:read 仍要下发（蕴含）")
}
