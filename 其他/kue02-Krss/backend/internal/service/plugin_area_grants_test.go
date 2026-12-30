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

// 区域贡献（area contribution）的权限门，服务层黑盒用例。
//
// 被测门：service.AreaContributions（backend/internal/service/plugin_grants.go:612）——
// 外部插件的贡献要「所需能力词全部已授权」才下发，内置插件与没接授权仓储的部署直接放行。
// 同一道门的兄弟路径是 InvokeCapability（:577）：声明了但没授权 ⇒ ErrPluginCapabilityNotGranted。

// areaGatePlugin 进程内假插件：声明统一形状的区域贡献 + 主动注册能力（CapabilityProvider）。
type areaGatePlugin struct {
	meta      plugin.Meta
	areas     []plugin.AreaContribution
	keys      []string
	providers []plugin.ProviderDescriptor
	calls     []plugin.CapabilityRequest
}

func (p *areaGatePlugin) Meta() plugin.Meta                          { return p.meta }
func (p *areaGatePlugin) Actions() []plugin.Action                   { return nil }
func (p *areaGatePlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (p *areaGatePlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (p *areaGatePlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }
func (p *areaGatePlugin) AreaContributions() []plugin.AreaContribution {
	return p.areas
}
func (p *areaGatePlugin) Providers() []plugin.ProviderDescriptor { return p.providers }

func (p *areaGatePlugin) RegisterCapabilities(_ context.Context, r *plugin.CapabilityRegistrar) error {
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

// areaGateFixture 真注册表 + 真 service + 真授权仓储（内存 SQLite），插件是进程内假插件。
type areaGateFixture struct {
	reg *plugin.Registry
	svc service.PluginGrantsService
}

// newAreaGateFixture withGrants=false ⇒ 不接授权仓储（退回「声明即放行」）。
func newAreaGateFixture(t *testing.T, withGrants bool, plugins ...*areaGatePlugin) *areaGateFixture {
	t.Helper()
	for _, p := range plugins {
		for _, item := range p.areas {
			// 夹具先过宿主归一校验：否则「被剔除」可能只是写法不合法，而不是权限门在起作用。
			require.Empty(t, plugin.AreaContributionProblem(item), "夹具贡献 %q 必须先过宿主归一校验", item.ID)
		}
	}
	return newAreaGateFixtureUnchecked(t, withGrants, plugins...)
}

// newAreaGateFixtureUnchecked 同上，但不做「必须过宿主归一校验」的前置断言：
// 只给「宿主本来就会丢」的用例用（纯空白的能力词在归一化阶段就不合法，贡献到不了授权门）。
func newAreaGateFixtureUnchecked(t *testing.T, withGrants bool, plugins ...*areaGatePlugin) *areaGateFixture {
	t.Helper()
	reg := plugin.NewRegistry()
	for _, p := range plugins {
		require.NoError(t, reg.Register(p))
	}
	var opts []service.PluginServiceOption
	if withGrants {
		opts = append(opts, service.WithPluginGrantRepo(repository.NewPluginGrantRepository(testutil.NewTestDB(t))))
	}
	svc, ok := service.NewPluginService(reg, newFakePluginRepo(), newSettingsStub(), opts...).(service.PluginGrantsService)
	require.True(t, ok, "service 必须实现 PluginGrantsService")
	return &areaGateFixture{reg: reg, svc: svc}
}

// grant 走用户在插件页保存授权的那条真路径（只能授 manifest 声明过的词）。
func (f *areaGateFixture) grant(t *testing.T, pluginID string, capabilities ...string) {
	t.Helper()
	_, err := f.svc.SetPluginGrants(context.Background(), pluginID, capabilities, nil, nil, "user")
	require.NoError(t, err)
}

// actionArea 入口动作型贡献：所需能力词写在贡献自身。
func actionArea(id string, area plugin.Area, action string, requirePermissions ...string) plugin.AreaContribution {
	return plugin.AreaContribution{
		ID:                 id,
		Area:               area,
		Title:              plugin.Plain(id),
		Action:             action,
		RequirePermissions: requirePermissions,
	}
}

// queryArea 数据源型贡献：所需能力词可以写在行内动作上。
func queryArea(id string, area plugin.Area, queryAction string, rows ...plugin.RowAction) plugin.AreaContribution {
	return plugin.AreaContribution{
		ID:    id,
		Area:  area,
		Title: plugin.Plain(id),
		Query: &plugin.DataSource{
			Action:  queryAction,
			Item:    plugin.ItemSpec{Component: plugin.ComponentListItem},
			Actions: rows,
		},
	}
}

// areaIDs 这次下发里有哪些贡献（宿主归一后的 id = "<pluginID>:<localId>"）。
func areaIDs(res service.PluginAreasResult) []string {
	out := make([]string, 0, len(res.Areas))
	for _, item := range res.Areas {
		out = append(out, item.ID)
	}
	return out
}

// TestPluginService_AreaContributions_BuiltinNeedsNoGrant 内置插件的贡献不需要授权即可出现。
func TestPluginService_AreaContributions_BuiltinNeedsNoGrant(t *testing.T) {
	ctx := context.Background()
	p := &areaGatePlugin{
		meta: plugin.Meta{
			ID: "builtin-theme", Name: "内置主题", Builtin: true,
			I18n: map[string]map[string]string{"zh": {"title": "外观"}},
		},
		areas: []plugin.AreaContribution{
			// 声明了 meta 里没有的能力词：内置插件随二进制分发，一律视为已授予。
			actionArea("open", plugin.AreaSettingsAppearance, "open", plugin.PermissionThemeWrite),
		},
	}
	f := newAreaGateFixture(t, true, p) // 接了授权仓储，但一条授权都没给

	res := f.svc.AreaContributions(ctx)
	require.Equal(t, []string{"builtin-theme:open"}, areaIDs(res), "内置插件的贡献不需要逐条授权")
	require.Equal(t, plugin.PermissionWords(), res.Capabilities, "能力词表随结果一并下发")
	require.Equal(t, "外观", res.I18n["builtin-theme"]["zh"]["title"], "插件自带字典一并下发")
}

// TestPluginService_AreaContributions_GrantedExternal 外部插件的贡献在 requirePermissions 全部已授权时出现。
func TestPluginService_AreaContributions_GrantedExternal(t *testing.T) {
	ctx := context.Background()

	t.Run("贡献自身声明的能力词全部授权", func(t *testing.T) {
		p := &areaGatePlugin{
			meta: plugin.Meta{ID: "ext-theme", Name: "外部主题",
				Permissions: []string{plugin.PermissionEntriesRead, plugin.PermissionThemeWrite}},
			areas: []plugin.AreaContribution{
				actionArea("open", plugin.AreaEntryContextMenu, "open",
					plugin.PermissionEntriesRead, plugin.PermissionThemeWrite),
			},
		}
		f := newAreaGateFixture(t, true, p)
		f.grant(t, "ext-theme", plugin.PermissionEntriesRead, plugin.PermissionThemeWrite)

		require.Equal(t, []string{"ext-theme:open"}, areaIDs(f.svc.AreaContributions(ctx)))
	})

	t.Run("行内动作声明的能力词全部授权", func(t *testing.T) {
		p := &areaGatePlugin{
			meta: plugin.Meta{ID: "ext-store", Name: "外部商店",
				Permissions: []string{plugin.PermissionEntriesRead, plugin.PermissionThemeWrite}},
			areas: []plugin.AreaContribution{
				queryArea("browse", plugin.AreaEntryListActions, "search",
					plugin.RowAction{ID: "apply", Label: plugin.Plain("应用"),
						RequirePermissions: []string{plugin.PermissionThemeWrite}}),
			},
		}
		f := newAreaGateFixture(t, true, p)
		f.grant(t, "ext-store", plugin.PermissionEntriesRead, plugin.PermissionThemeWrite)

		require.Equal(t, []string{"ext-store:browse"}, areaIDs(f.svc.AreaContributions(ctx)))
	})

	t.Run("entries:full 蕴含 entries:read", func(t *testing.T) {
		p := &areaGatePlugin{
			meta: plugin.Meta{ID: "ext-full", Name: "外部全文",
				Permissions: []string{plugin.PermissionEntriesFull}},
			areas: []plugin.AreaContribution{
				actionArea("open", plugin.AreaEntryContextMenu, "open", plugin.PermissionEntriesRead),
			},
		}
		f := newAreaGateFixture(t, true, p)
		f.grant(t, "ext-full", plugin.PermissionEntriesFull)

		require.Equal(t, []string{"ext-full:open"}, areaIDs(f.svc.AreaContributions(ctx)))
	})
}

// TestPluginService_AreaContributions_MissingGrantDropped 同一个贡献缺某项授权就被整条剔除。
func TestPluginService_AreaContributions_MissingGrantDropped(t *testing.T) {
	ctx := context.Background()

	t.Run("贡献自身的 RequirePermissions 缺一项", func(t *testing.T) {
		p := &areaGatePlugin{
			meta: plugin.Meta{ID: "ext-theme", Name: "外部主题",
				Permissions: []string{plugin.PermissionEntriesRead, plugin.PermissionThemeWrite}},
			areas: []plugin.AreaContribution{
				actionArea("open", plugin.AreaEntryContextMenu, "open",
					plugin.PermissionEntriesRead, plugin.PermissionThemeWrite),
			},
		}
		f := newAreaGateFixture(t, true, p)
		f.grant(t, "ext-theme", plugin.PermissionEntriesRead) // 只授一项

		require.Empty(t, areaIDs(f.svc.AreaContributions(ctx)), "缺 theme.write ⇒ 整条贡献不渲染")
		// 补上缺的那项就出现：证明剔除来自授权门，不是宿主归一化丢的。
		f.grant(t, "ext-theme", plugin.PermissionEntriesRead, plugin.PermissionThemeWrite)
		require.Equal(t, []string{"ext-theme:open"}, areaIDs(f.svc.AreaContributions(ctx)))
	})

	t.Run("Query.Actions[].RequirePermissions 缺一项", func(t *testing.T) {
		p := &areaGatePlugin{
			meta: plugin.Meta{ID: "ext-store", Name: "外部商店",
				Permissions: []string{plugin.PermissionEntriesRead, plugin.PermissionThemeWrite}},
			areas: []plugin.AreaContribution{
				queryArea("browse", plugin.AreaEntryListActions, "search",
					plugin.RowAction{ID: "preview", Label: plugin.Plain("预览")},
					plugin.RowAction{ID: "apply", Label: plugin.Plain("应用"),
						RequirePermissions: []string{plugin.PermissionThemeWrite}}),
			},
		}
		f := newAreaGateFixture(t, true, p)
		f.grant(t, "ext-store", plugin.PermissionEntriesRead) // 行内动作要的 theme.write 没给

		require.Empty(t, areaIDs(f.svc.AreaContributions(ctx)),
			"行内动作缺授权 ⇒ 整条贡献不渲染（不是只藏掉那个按钮）")
		f.grant(t, "ext-store", plugin.PermissionEntriesRead, plugin.PermissionThemeWrite)
		require.Equal(t, []string{"ext-store:browse"}, areaIDs(f.svc.AreaContributions(ctx)))
	})

	t.Run("声明了但一条都没授权", func(t *testing.T) {
		p := &areaGatePlugin{
			meta: plugin.Meta{ID: "ext-theme", Name: "外部主题",
				Permissions: []string{plugin.PermissionThemeWrite}},
			areas: []plugin.AreaContribution{
				actionArea("open", plugin.AreaEntryContextMenu, "open", plugin.PermissionThemeWrite),
			},
		}
		f := newAreaGateFixture(t, true, p) // 默认全关：一条授权都没有

		require.Empty(t, areaIDs(f.svc.AreaContributions(ctx)))
	})
}

// TestPluginService_AreaContributions_NoRequirePermissions 没有 requirePermissions 的贡献不受授权影响。
func TestPluginService_AreaContributions_NoRequirePermissions(t *testing.T) {
	ctx := context.Background()
	p := &areaGatePlugin{
		meta: plugin.Meta{ID: "ext-plain", Name: "外部无门槛",
			Permissions: []string{plugin.PermissionEntriesRead}},
		areas: []plugin.AreaContribution{
			actionArea("open", plugin.AreaEntryContextMenu, "open"),
			queryArea("browse", plugin.AreaEntryListActions, "search",
				plugin.RowAction{ID: "pick", Label: plugin.Plain("选它")}),
		},
	}
	f := newAreaGateFixture(t, true, p) // 接了授权仓储，但一条授权都没给

	require.ElementsMatch(t, []string{"ext-plain:open", "ext-plain:browse"},
		areaIDs(f.svc.AreaContributions(ctx)), "没声明所需能力的贡献不受授权影响")
}

// TestPluginService_AreaContributions_WithoutGrantRepo 没接授权仓储时外部贡献放行（钉住当前行为）。
func TestPluginService_AreaContributions_WithoutGrantRepo(t *testing.T) {
	ctx := context.Background()
	p := &areaGatePlugin{
		meta: plugin.Meta{ID: "ext-theme", Name: "外部主题",
			Permissions: []string{plugin.PermissionThemeWrite}},
		areas: []plugin.AreaContribution{
			actionArea("open", plugin.AreaEntryContextMenu, "open", plugin.PermissionThemeWrite),
			// 连 meta 里没声明的词也放行：没接授权仓储 = 声明即放行。
			actionArea("export", plugin.AreaEntryListActions, "export", plugin.PermissionExport),
		},
	}
	f := newAreaGateFixture(t, false, p)

	require.ElementsMatch(t, []string{"ext-theme:open", "ext-theme:export"},
		areaIDs(f.svc.AreaContributions(ctx)), "grants == nil ⇒ 外部贡献一律放行")
}

// TestPluginService_AreaContributions_EmptyResult 一条都不合格时是空切片（与 handler 的 [] 对齐）。
func TestPluginService_AreaContributions_EmptyResult(t *testing.T) {
	ctx := context.Background()

	t.Run("贡献全被授权门剔除", func(t *testing.T) {
		p := &areaGatePlugin{
			meta: plugin.Meta{ID: "ext-theme", Name: "外部主题",
				Permissions: []string{plugin.PermissionThemeWrite}},
			areas: []plugin.AreaContribution{
				actionArea("open", plugin.AreaEntryContextMenu, "open", plugin.PermissionThemeWrite),
			},
		}
		f := newAreaGateFixture(t, true, p)

		res := f.svc.AreaContributions(ctx)
		require.NotNil(t, res.Areas, "handler 只在 nil 时补 []；service 本身就该给空切片")
		require.Empty(t, res.Areas)
		raw, err := json.Marshal(res)
		require.NoError(t, err)
		require.Contains(t, string(raw), `"areas":[]`, "下发给前端是 []，不是 null")
	})

	t.Run("没有任何插件声明贡献", func(t *testing.T) {
		p := &areaGatePlugin{meta: plugin.Meta{ID: "ext-bare", Name: "外部空白"}}
		f := newAreaGateFixture(t, true, p)

		res := f.svc.AreaContributions(ctx)
		require.NotNil(t, res.Areas)
		require.Empty(t, res.Areas)
	})
}

// TestPluginService_InvokeCapability_GrantGate 同一道门的兄弟路径：按 key 派发能力。
func TestPluginService_InvokeCapability_GrantGate(t *testing.T) {
	ctx := context.Background()
	newPlugin := func() *areaGatePlugin {
		return &areaGatePlugin{
			meta: plugin.Meta{ID: "ext-theme", Name: "外部主题",
				Permissions: []string{plugin.PermissionThemeWrite}},
			keys: []string{plugin.PermissionThemeWrite, "theme.apply"},
		}
	}

	t.Run("声明了但没授权", func(t *testing.T) {
		p := newPlugin()
		f := newAreaGateFixture(t, true, p)

		_, err := f.svc.InvokeCapability(ctx, "ext-theme", plugin.PermissionThemeWrite, json.RawMessage(`{}`))
		require.ErrorIs(t, err, service.ErrPluginCapabilityNotGranted)
		require.Empty(t, p.calls, "未授权不能派发到插件")
	})

	t.Run("授权后派发", func(t *testing.T) {
		p := newPlugin()
		f := newAreaGateFixture(t, true, p)
		f.grant(t, "ext-theme", plugin.PermissionThemeWrite)

		res, err := f.svc.InvokeCapability(ctx, "ext-theme", plugin.PermissionThemeWrite, json.RawMessage(`{"id":7}`))
		require.NoError(t, err)
		require.JSONEq(t, `{"ok":true}`, string(res.Payload))
		require.Len(t, p.calls, 1)
		require.Equal(t, "ext-theme", p.calls[0].PluginID, "插件 id 由宿主注入，插件自己填不了")
		require.Equal(t, plugin.PermissionThemeWrite, p.calls[0].Key)
		require.JSONEq(t, `{"id":7}`, string(p.calls[0].Payload))
	})

	t.Run("未知能力词被拒", func(t *testing.T) {
		p := newPlugin()
		f := newAreaGateFixture(t, true, p)
		f.grant(t, "ext-theme", plugin.PermissionThemeWrite)

		// 插件自己注册了 theme.apply，但它不是宿主能力词表里的词 ⇒ 不默认放行。
		_, err := f.svc.InvokeCapability(ctx, "ext-theme", "theme.apply", nil)
		require.ErrorIs(t, err, service.ErrPluginCapabilityUnknown)
		require.Empty(t, p.calls)
	})

	t.Run("插件没注册这个 key", func(t *testing.T) {
		p := newPlugin()
		f := newAreaGateFixture(t, true, p)

		_, err := f.svc.InvokeCapability(ctx, "ext-theme", plugin.PermissionExport, nil)
		require.ErrorIs(t, err, service.ErrPluginCapabilityUnknown)
	})

	t.Run("内置插件不需要授权", func(t *testing.T) {
		p := &areaGatePlugin{
			meta: plugin.Meta{ID: "builtin-theme", Name: "内置主题", Builtin: true},
			keys: []string{plugin.PermissionThemeWrite},
		}
		f := newAreaGateFixture(t, true, p)

		_, err := f.svc.InvokeCapability(ctx, "builtin-theme", plugin.PermissionThemeWrite, nil)
		require.NoError(t, err)
		require.Len(t, p.calls, 1)
	})

	t.Run("entries:full 蕴含 entries:read（entry.process 门）", func(t *testing.T) {
		p := &areaGatePlugin{
			meta: plugin.Meta{ID: "ext-full", Name: "外部全文",
				Permissions: []string{plugin.PermissionEntriesFull}},
			keys: []string{plugin.CapabilityKeyEntryProcess},
		}
		f := newAreaGateFixture(t, true, p)
		f.grant(t, "ext-full", plugin.PermissionEntriesFull)

		_, err := f.svc.InvokeCapability(ctx, "ext-full", plugin.CapabilityKeyEntryProcess, nil)
		require.NoError(t, err)
		require.Len(t, p.calls, 1)
	})
}

// TestPluginService_AreaContributions_WhitespacePermissionTrimmed 回归：能力词带前后空白时按裁剪后的词比对。
//
// 修复前 areaPermitted（plugin_grants.go 的 areaPermitted）拿原样的词去比 effectivePermissions，
// manifest 里写成 " theme.write " 的贡献「归一化不报错、授权页正常列出、用户勾了也永远不渲染」。
func TestPluginService_AreaContributions_WhitespacePermissionTrimmed(t *testing.T) {
	ctx := context.Background()

	t.Run("贡献级 RequirePermissions 带前后空白", func(t *testing.T) {
		p := &areaGatePlugin{
			meta: plugin.Meta{ID: "ext-ws", Name: "外部空白词",
				Permissions: []string{plugin.PermissionThemeWrite}},
			areas: []plugin.AreaContribution{
				actionArea("open", plugin.AreaEntryContextMenu, "open", "  "+plugin.PermissionThemeWrite+"\t"),
			},
		}
		f := newAreaGateFixture(t, true, p) // 前置断言：带空白的词宿主归一化认为合法

		require.Empty(t, areaIDs(f.svc.AreaContributions(ctx)), "没授权仍然剔除：裁剪不放宽")
		f.grant(t, "ext-ws", plugin.PermissionThemeWrite)
		require.Equal(t, []string{"ext-ws:open"}, areaIDs(f.svc.AreaContributions(ctx)),
			"已授权时带空白的词不再被误杀")
	})

	t.Run("行内动作 RequirePermissions 带前后空白", func(t *testing.T) {
		p := &areaGatePlugin{
			meta: plugin.Meta{ID: "ext-ws-row", Name: "外部空白词行内",
				Permissions: []string{plugin.PermissionEntriesRead, plugin.PermissionThemeWrite}},
			areas: []plugin.AreaContribution{
				queryArea("browse", plugin.AreaEntryListActions, "search",
					plugin.RowAction{ID: "apply", Label: plugin.Plain("应用"),
						RequirePermissions: []string{" " + plugin.PermissionThemeWrite + "  "}}),
			},
		}
		f := newAreaGateFixture(t, true, p)
		f.grant(t, "ext-ws-row", plugin.PermissionEntriesRead)
		require.Empty(t, areaIDs(f.svc.AreaContributions(ctx)), "行内动作要的词没授权 ⇒ 整条剔除")
		f.grant(t, "ext-ws-row", plugin.PermissionEntriesRead, plugin.PermissionThemeWrite)
		require.Equal(t, []string{"ext-ws-row:browse"}, areaIDs(f.svc.AreaContributions(ctx)),
			"授权后带空白的行内动作词不再被误杀")
	})

	// 层级说明：这条**不是** areaPermitted 的用例。纯空白的能力词在宿主归一阶段
	// （sdk/plugin/area.go 的 validateAreaContribution）就被判非法并整条丢弃，
	// 贡献永远到不了 service 的授权门 —— 这里只钉归一层的丢弃行为。
	// areaPermitted 自己的空串防线由白盒用例 plugin_area_permitted_blank_internal_test.go 覆盖。
	t.Run("纯空白词在宿主归一阶段就被丢弃（到不了授权门）", func(t *testing.T) {
		blank := actionArea("open", plugin.AreaEntryContextMenu, "open", "   ")
		require.Contains(t, plugin.AreaContributionProblem(blank), "unknown requirePermissions",
			"纯空白词在归一校验里就是非法的")
		require.Empty(t, plugin.NormalizeAreaContributions("ext-blank", []plugin.AreaContribution{blank}, nil),
			"归一阶段就把这条贡献丢了：授权门根本没被问到")

		// 对照组：带空白的**合法**词能过归一 —— 证明上面丢的是「空串」而不是「带空白」。
		kept := plugin.NormalizeAreaContributions("ext-blank", []plugin.AreaContribution{
			actionArea("ok", plugin.AreaEntryContextMenu, "open", "  "+plugin.PermissionThemeWrite+" "),
		}, nil)
		require.Len(t, kept, 1, "带空白的合法词必须活到授权门")
	})
}

// TestPluginService_AreaContributions_PermissionsFilteredToGranted 下发给前端的 Permissions
// 必须是「声明 ∩ 已授权」的规范词：裁空白 + 去重 + 丢空串，蕴含按 permissionAllowed 判。
//
// 修复前 AreaContributions 只按 areaPermitted 丢整条贡献，Permissions 原样下发 ——
// 没授权的词也给了前端（bridge 用 new Set(permissions) 精确匹配，等于越权），
// 带空白的原样词则会让沙箱面板静默 permission denied。
func TestPluginService_AreaContributions_PermissionsFilteredToGranted(t *testing.T) {
	ctx := context.Background()

	t.Run("只留已授权的规范词", func(t *testing.T) {
		p := &areaGatePlugin{
			meta: plugin.Meta{ID: "ext-perm", Name: "外部权限词",
				Permissions: []string{plugin.PermissionEntriesRead, "  " + plugin.PermissionThemeWrite + "\t"}},
			areas: []plugin.AreaContribution{
				actionArea("open", plugin.AreaEntryContextMenu, "open"),
			},
		}
		f := newAreaGateFixture(t, true, p)
		f.grant(t, "ext-perm", plugin.PermissionEntriesRead) // theme.write 没授

		res := f.svc.AreaContributions(ctx)
		require.Equal(t, []string{"ext-perm:open"}, areaIDs(res), "贡献自身没声明所需能力 ⇒ 不受授权门影响")
		require.Equal(t, []string{plugin.PermissionEntriesRead}, res.Areas[0].Permissions,
			"没授权的 theme.write 不许下发；带空白的原样词也不许下发")
	})

	t.Run("entries:full 蕴含 entries:read", func(t *testing.T) {
		p := &areaGatePlugin{
			meta: plugin.Meta{ID: "ext-full-perm", Name: "外部全文权限词",
				Permissions: []string{plugin.PermissionEntriesRead, plugin.PermissionEntriesFull}},
			areas: []plugin.AreaContribution{
				actionArea("open", plugin.AreaEntryContextMenu, "open"),
			},
		}
		f := newAreaGateFixture(t, true, p)
		f.grant(t, "ext-full-perm", plugin.PermissionEntriesFull) // 只授 full

		res := f.svc.AreaContributions(ctx)
		require.Equal(t, []string{"ext-full-perm:open"}, areaIDs(res))
		require.Equal(t, []string{plugin.PermissionEntriesRead, plugin.PermissionEntriesFull}, res.Areas[0].Permissions,
			"只授 entries:full 时 entries:read 仍要下发（蕴含）；用裸 effective[word] 会把它丢掉")
	})

	t.Run("一条都没授权 ⇒ 不下发任何权限词", func(t *testing.T) {
		p := &areaGatePlugin{
			meta: plugin.Meta{ID: "ext-none-perm", Name: "外部无授权",
				Permissions: []string{plugin.PermissionEntriesRead}},
			areas: []plugin.AreaContribution{
				actionArea("open", plugin.AreaEntryContextMenu, "open"),
			},
		}
		f := newAreaGateFixture(t, true, p)

		res := f.svc.AreaContributions(ctx)
		require.Equal(t, []string{"ext-none-perm:open"}, areaIDs(res))
		require.Nil(t, res.Areas[0].Permissions, "没授权 ⇒ 一个词都不给")
	})
}

// 插件 Provider 列表也走同一道授权门：translate 插件在 translate.text 或声明域名未授权时不出现，
// 全部授权后才出现；撤销后再次隐藏。这是通用规则，不针对 DeepL 写特判。
func TestPluginService_Providers_ExternalTranslateNeedsGrants(t *testing.T) {
	ctx := context.Background()
	p := &areaGatePlugin{
		meta: plugin.Meta{
			ID: "deepl", Name: "DeepL 翻译", Version: "0.0.1",
			Permissions: []string{plugin.PermissionTranslateText},
			Network:     &plugin.NetworkConfig{Hosts: []string{"api-free.deepl.com", "api.deepl.com"}},
		},
		providers: []plugin.ProviderDescriptor{{
			Kind:  plugin.ProviderKindTranslate,
			ID:    "deepl",
			Label: "DeepL 翻译",
			Caps:  []string{plugin.PermissionTranslateText},
		}},
	}
	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(p))
	settingsRepo := newSettingsStub()
	full := service.NewPluginService(reg, newFakePluginRepo(), settingsRepo,
		service.WithPluginGrantRepo(repository.NewPluginGrantRepository(testutil.NewTestDB(t))),
		service.WithProviderService(service.NewProviderService(reg, settingsRepo)),
	)
	runtimeSvc, ok := full.(interface {
		Providers(context.Context, string) ([]service.ProviderInfo, error)
	})
	require.True(t, ok, "service 必须实现运行时 Provider 列表")
	grants, ok := full.(service.PluginGrantsService)
	require.True(t, ok, "service 必须实现 PluginGrantsService")

	list, err := runtimeSvc.Providers(ctx, plugin.ProviderKindTranslate)
	require.NoError(t, err)
	require.Empty(t, list, "未授权 translate.text：Provider 不下发")

	_, err = grants.SetPluginGrants(ctx, "deepl", []string{plugin.PermissionTranslateText}, nil, nil, "user")
	require.NoError(t, err)
	list, err = runtimeSvc.Providers(ctx, plugin.ProviderKindTranslate)
	require.NoError(t, err)
	require.Empty(t, list, "只授权能力词、网络域名未授权：仍不下发")

	_, err = grants.SetPluginGrants(ctx, "deepl", []string{plugin.PermissionTranslateText},
		[]string{"api-free.deepl.com", "api.deepl.com"}, nil, "user")
	require.NoError(t, err)
	list, err = runtimeSvc.Providers(ctx, plugin.ProviderKindTranslate)
	require.NoError(t, err)
	require.Len(t, list, 1)
	require.Equal(t, "deepl", list[0].PluginID)
	require.Equal(t, "DeepL 翻译", list[0].Label)

	_, err = grants.SetPluginGrants(ctx, "deepl", nil,
		[]string{"api-free.deepl.com", "api.deepl.com"}, nil, "user")
	require.NoError(t, err)
	list, err = runtimeSvc.Providers(ctx, plugin.ProviderKindTranslate)
	require.NoError(t, err)
	require.Empty(t, list, "撤销能力词后再次隐藏")
}
