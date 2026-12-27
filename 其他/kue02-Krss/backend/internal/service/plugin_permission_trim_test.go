package service_test

import (
	"context"
	"strings"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

// 下发给前端的权限词裁剪（Contributions 轨）+ 一次聚合调用只查一次授权仓储。
//
// 被测：service.Contributions（backend/internal/service/plugin_service.go）与
// service.AreaContributions（backend/internal/service/plugin_grants.go）。
// 口径与 Views（backend/internal/service/plugin_view_service.go）对齐：
//   - 外部插件：Permissions 必须是「声明 ∩ 已授权」的规范词（裁空白、丢空、去重、
//     entries:full 蕴含 entries:read、一个词都不剩就 nil）—— 前端 bridge 用 new Set(permissions)
//     精确匹配，带空白或没授权的词会让沙箱面板静默 permission denied / 越权；
//   - 内置插件：不裁剪（内部权限 settings 故意不在词表里，裁了就静默 permission denied）；
//   - 动作级 RequirePermissions 缺授权 ⇒ 整条贡献剔除（现状，不回归）。

// permTrimPlugin 进程内假插件：同时实现 ContributionsProvider 与 AreaContributionsProvider。
type permTrimPlugin struct {
	meta          plugin.Meta
	contributions []plugin.Contribution
	areas         []plugin.AreaContribution
	views         []plugin.View
}

func (p *permTrimPlugin) Meta() plugin.Meta                            { return p.meta }
func (p *permTrimPlugin) Actions() []plugin.Action                     { return nil }
func (p *permTrimPlugin) SettingsSections() []plugin.SettingsSection   { return nil }
func (p *permTrimPlugin) EntryProcessors() []plugin.EntryProcessor     { return nil }
func (p *permTrimPlugin) FetchClassifiers() []plugin.FetchClassifier   { return nil }
func (p *permTrimPlugin) Contributions() []plugin.Contribution         { return p.contributions }
func (p *permTrimPlugin) AreaContributions() []plugin.AreaContribution { return p.areas }
func (p *permTrimPlugin) Views() []plugin.View                         { return p.views }

// countingGrantRepo 内嵌真仓储 + 覆写 List 计数：一次聚合调用里同一个插件查了几次授权。
// effectivePermissions 每调一次就是一次 List —— 逐条贡献各算一次 effective 等于把同一个插件
// 的授权读 N 遍。
type countingGrantRepo struct {
	repository.PluginGrantRepository
	listCalls int
}

func (r *countingGrantRepo) List(ctx context.Context, pluginID string) ([]repository.PluginGrant, error) {
	r.listCalls++
	return r.PluginGrantRepository.List(ctx, pluginID)
}

// permTrimFixture 真注册表 + 真 service + 真授权仓储（内存 SQLite），插件是进程内假插件。
type permTrimFixture struct {
	reg     *plugin.Registry
	plugins service.PluginService
	grants  service.PluginGrantsService
	repo    *countingGrantRepo
}

func newPermTrimFixture(t *testing.T, plugins ...*permTrimPlugin) *permTrimFixture {
	t.Helper()
	reg := plugin.NewRegistry()
	for _, p := range plugins {
		for _, item := range p.areas {
			// 夹具先过宿主归一校验：否则「被剔除」可能只是写法不合法，而不是权限门在起作用。
			require.Empty(t, plugin.AreaContributionProblem(item), "夹具贡献 %q 必须先过宿主归一校验", item.ID)
		}
		require.NoError(t, reg.Register(p))
	}
	repo := &countingGrantRepo{PluginGrantRepository: repository.NewPluginGrantRepository(testutil.NewTestDB(t))}
	svc := service.NewPluginService(reg, newFakePluginRepo(), newSettingsStub(), service.WithPluginGrantRepo(repo))
	grants, ok := svc.(service.PluginGrantsService)
	require.True(t, ok, "service 必须实现 PluginGrantsService")
	return &permTrimFixture{reg: reg, plugins: svc, grants: grants, repo: repo}
}

// grant 走用户在插件页保存授权的那条真路径（只能授 manifest 声明过的词）。
// 保存授权自己也要 List（读当前授权 + 回读结果），所以顺手把计数归零。
func (f *permTrimFixture) grant(t *testing.T, pluginID string, capabilities ...string) {
	t.Helper()
	_, err := f.grants.SetPluginGrants(context.Background(), pluginID, capabilities, nil, nil, "user")
	require.NoError(t, err)
	f.repo.listCalls = 0
}

// permTrimContribution 一条非富面板贡献（必须带 action，否则宿主归一化就丢了）。
func permTrimContribution(id string, surface plugin.Surface, requirePermissions ...string) plugin.Contribution {
	return plugin.Contribution{
		ID:                 id,
		Surface:            surface,
		Action:             id,
		Label:              id,
		Selection:          plugin.SelectionNone,
		RequirePermissions: requirePermissions,
	}
}

// permTrimArea 入口动作型区域贡献。
func permTrimArea(id string, area plugin.Area, requirePermissions ...string) plugin.AreaContribution {
	return plugin.AreaContribution{
		ID:                 id,
		Area:               area,
		Title:              plugin.Plain(id),
		Action:             id,
		RequirePermissions: requirePermissions,
	}
}

func contributionIDs(items []plugin.Contribution) []string {
	out := make([]string, 0, len(items))
	for _, item := range items {
		out = append(out, item.ID)
	}
	return out
}

func contributionByID(t *testing.T, items []plugin.Contribution, id string) plugin.Contribution {
	t.Helper()
	for _, item := range items {
		if item.ID == id {
			return item
		}
	}
	require.FailNowf(t, "贡献不在下发结果里", "id=%s 实际=%v", id, contributionIDs(items))
	return plugin.Contribution{}
}

// TestPluginService_Contributions_PermissionsTrimmedToGranted Contributions 轨下发的权限词
// 是「声明 ∩ 已授权」的规范词；动作级门与 builtin 口径保持现状。
func TestPluginService_Contributions_PermissionsTrimmedToGranted(t *testing.T) {
	ctx := context.Background()

	t.Run("已授权 ⇒ 只下发裁后的规范词（不带空白、不含没授权的词）", func(t *testing.T) {
		p := &permTrimPlugin{
			meta: plugin.Meta{ID: "ext-trim", Name: "外部裁词",
				Permissions: []string{
					plugin.PermissionEntriesRead,
					"  " + plugin.PermissionThemeWrite + "\t", // 带空白的声明词
					plugin.PermissionNetwork,                  // 声明了但不给授权
				}},
			contributions: []plugin.Contribution{
				permTrimContribution("open", plugin.SurfaceEntryContextMenu),
			},
		}
		f := newPermTrimFixture(t, p)
		f.grant(t, "ext-trim", plugin.PermissionEntriesRead, plugin.PermissionThemeWrite)

		items := f.plugins.Contributions(ctx)[plugin.SurfaceEntryContextMenu]
		require.Equal(t, []string{"open"}, contributionIDs(items))
		require.Equal(t, []string{plugin.PermissionEntriesRead, plugin.PermissionThemeWrite},
			items[0].Permissions, "只下发已授权的规范词，声明顺序不变")
		for _, perm := range items[0].Permissions {
			require.Equal(t, strings.TrimSpace(perm), perm, "下发词不许带空白（前端 bridge 是精确匹配）")
		}
	})

	t.Run("一条都没授权 ⇒ Permissions 为 nil（贡献本身仍在）", func(t *testing.T) {
		p := &permTrimPlugin{
			meta: plugin.Meta{ID: "ext-none", Name: "外部零授权",
				Permissions: []string{plugin.PermissionEntriesRead}},
			contributions: []plugin.Contribution{
				permTrimContribution("open", plugin.SurfaceEntryContextMenu),
			},
		}
		f := newPermTrimFixture(t, p) // 接了授权仓储，但一条授权都没给

		items := f.plugins.Contributions(ctx)[plugin.SurfaceEntryContextMenu]
		require.Equal(t, []string{"open"}, contributionIDs(items), "没声明所需能力的贡献不受授权门影响")
		require.Nil(t, items[0].Permissions, "一个词都不剩 ⇒ 不下发 permissions")
	})

	t.Run("只授 entries:full ⇒ entries:read 仍下发（蕴含）", func(t *testing.T) {
		p := &permTrimPlugin{
			meta: plugin.Meta{ID: "ext-full", Name: "外部全文",
				Permissions: []string{plugin.PermissionEntriesRead, plugin.PermissionEntriesFull}},
			contributions: []plugin.Contribution{
				permTrimContribution("open", plugin.SurfaceEntryContextMenu),
			},
		}
		f := newPermTrimFixture(t, p)
		f.grant(t, "ext-full", plugin.PermissionEntriesFull)

		items := f.plugins.Contributions(ctx)[plugin.SurfaceEntryContextMenu]
		require.Equal(t, []string{"open"}, contributionIDs(items))
		require.Equal(t, []string{plugin.PermissionEntriesRead, plugin.PermissionEntriesFull},
			items[0].Permissions, "entries:full 蕴含 entries:read：声明的 read 词也要下发")
	})

	t.Run("动作级 RequirePermissions 缺授权 ⇒ 整条剔除", func(t *testing.T) {
		p := &permTrimPlugin{
			meta: plugin.Meta{ID: "ext-gate", Name: "外部动作门",
				Permissions: []string{plugin.PermissionEntriesRead, plugin.PermissionThemeWrite}},
			contributions: []plugin.Contribution{
				permTrimContribution("plain", plugin.SurfaceEntryContextMenu),
				permTrimContribution("gated", plugin.SurfaceEntryContextMenu, plugin.PermissionThemeWrite),
			},
		}
		f := newPermTrimFixture(t, p)
		f.grant(t, "ext-gate", plugin.PermissionEntriesRead) // theme.write 没给

		items := f.plugins.Contributions(ctx)[plugin.SurfaceEntryContextMenu]
		require.Equal(t, []string{"plain"}, contributionIDs(items), "缺授权的动作级贡献整条不渲染")
		require.Equal(t, []string{plugin.PermissionEntriesRead},
			contributionByID(t, items, "plain").Permissions)

		// 补上缺的那项就出现：证明剔除来自授权门，不是宿主归一化丢的。
		f.grant(t, "ext-gate", plugin.PermissionEntriesRead, plugin.PermissionThemeWrite)
		items = f.plugins.Contributions(ctx)[plugin.SurfaceEntryContextMenu]
		require.ElementsMatch(t, []string{"plain", "gated"}, contributionIDs(items))
	})

	t.Run("builtin（含内部权限 settings）⇒ Permissions 不被裁", func(t *testing.T) {
		p := &permTrimPlugin{
			meta: plugin.Meta{ID: "builtin-panel", Name: "内置面板", Builtin: true,
				Permissions: []string{plugin.PermissionSettings, plugin.PermissionEntriesRead}},
			contributions: []plugin.Contribution{
				permTrimContribution("open", plugin.SurfaceEntryContextMenu),
			},
		}
		f := newPermTrimFixture(t, p) // 内置插件不做逐条授权

		items := f.plugins.Contributions(ctx)[plugin.SurfaceEntryContextMenu]
		require.Equal(t, []string{"open"}, contributionIDs(items))
		require.Equal(t, []string{plugin.PermissionSettings, plugin.PermissionEntriesRead},
			items[0].Permissions, "内置插件的贡献原样下发：settings 不在词表里，裁了就静默 permission denied")
	})
}

// TestPluginService_AreaContributions_BuiltinKeepsInternalPermission Area 轨 builtin 不裁剪：
// 声明了内部权限 settings 的内置插件，贡献的 Permissions 仍含 settings。
func TestPluginService_AreaContributions_BuiltinKeepsInternalPermission(t *testing.T) {
	ctx := context.Background()
	p := &permTrimPlugin{
		meta: plugin.Meta{ID: "builtin-settings", Name: "内置设置", Builtin: true,
			Permissions: []string{plugin.PermissionSettings, plugin.PermissionEntriesRead}},
		areas: []plugin.AreaContribution{
			permTrimArea("open", plugin.AreaEntryContextMenu),
		},
	}
	f := newPermTrimFixture(t, p)

	res := f.grants.AreaContributions(ctx)
	require.Len(t, res.Areas, 1)
	require.Equal(t, "builtin-settings:open", res.Areas[0].ID)
	require.Equal(t, []string{plugin.PermissionSettings, plugin.PermissionEntriesRead},
		res.Areas[0].Permissions, "builtin 的 effective 只有词表里的词 ⇒ 按它裁会把 settings 误裁掉")
}

// TestPluginService_Aggregate_GrantsQueriedOncePerPlugin 一次聚合调用里每个插件只查一次授权仓储。
func TestPluginService_Aggregate_GrantsQueriedOncePerPlugin(t *testing.T) {
	ctx := context.Background()
	p := &permTrimPlugin{
		meta: plugin.Meta{ID: "ext-many", Name: "外部多条",
			Permissions: []string{plugin.PermissionEntriesRead, plugin.PermissionThemeWrite}},
		contributions: []plugin.Contribution{
			permTrimContribution("one", plugin.SurfaceEntryContextMenu, plugin.PermissionEntriesRead),
			permTrimContribution("two", plugin.SurfaceEntryContextMenu, plugin.PermissionThemeWrite),
			permTrimContribution("three", plugin.SurfaceEntryListToolbar),
		},
		areas: []plugin.AreaContribution{
			permTrimArea("a1", plugin.AreaEntryContextMenu, plugin.PermissionEntriesRead),
			permTrimArea("a2", plugin.AreaEntryContextMenu, plugin.PermissionThemeWrite),
			permTrimArea("a3", plugin.AreaEntryListActions),
		},
	}
	f := newPermTrimFixture(t, p)
	f.grant(t, "ext-many", plugin.PermissionEntriesRead, plugin.PermissionThemeWrite)
	require.Equal(t, 0, f.repo.listCalls, "授权后计数已归零")

	res := f.grants.AreaContributions(ctx)
	require.Len(t, res.Areas, 3, "三条贡献都要过门（缓存不能少发）")
	require.Equal(t, 1, f.repo.listCalls, "同一插件的多条贡献只查一次授权")

	f.repo.listCalls = 0
	all := f.plugins.Contributions(ctx)
	require.Len(t, all[plugin.SurfaceEntryContextMenu], 2)
	require.Len(t, all[plugin.SurfaceEntryListToolbar], 1)
	require.Equal(t, 1, f.repo.listCalls, "同一插件的多条贡献只查一次授权")
}

// TestPluginService_Views_MultipleViewsPerPlugin 视图轨：同一插件的多个视图。
//
// 第一个子用例钉「一次 Views 调用里每个插件只查一次授权仓储」—— 改动前每个视图各查一次
// （实测 2 次），缓存被误删就会红。
// 第二个子用例是形状网：Views 的既有用例全是单视图，这里补上「同一插件两个视图」，两个视图都要
// 拿到裁剪后的权限词、且互不共享底层数组。实测这一条在改动前的实现上也通过（注册表给每个视图
// 各自新建切片，不存在共享数组），所以它不是回归证据，而是防止以后有人把 Permissions 改成共享切片。
func TestPluginService_Views_MultipleViewsPerPlugin(t *testing.T) {
	ctx := context.Background()
	newFixture := func(t *testing.T) *permTrimFixture {
		t.Helper()
		p := &permTrimPlugin{
			meta: plugin.Meta{ID: "ext-views", Name: "外部多视图",
				Permissions: []string{plugin.PermissionEntriesRead, plugin.PermissionThemeWrite}},
			views: []plugin.View{
				{ID: "v1", Label: "视图一", Kind: plugin.ViewKindDeclarative},
				{ID: "v2", Label: "视图二", Kind: plugin.ViewKindDeclarative},
			},
		}
		f := newPermTrimFixture(t, p)
		f.grant(t, "ext-views", plugin.PermissionEntriesRead, plugin.PermissionThemeWrite)
		require.Equal(t, 0, f.repo.listCalls, "授权后计数已归零")
		return f
	}
	want := []string{plugin.PermissionEntriesRead, plugin.PermissionThemeWrite}

	t.Run("同一插件的多个视图只查一次授权", func(t *testing.T) {
		f := newFixture(t)
		views := f.plugins.Views(ctx)
		require.Len(t, views, 2, "两个视图都要下发（缓存不能少发）")
		require.Equal(t, 1, f.repo.listCalls, "同一插件的多个视图只查一次授权")
	})

	t.Run("两个视图各自拿到裁剪后的权限词，互不串", func(t *testing.T) {
		f := newFixture(t)
		views := f.plugins.Views(ctx)
		require.Len(t, views, 2)
		require.Equal(t, want, views[0].Permissions)
		require.Equal(t, want, views[1].Permissions)

		// 改一个视图的权限词不能串到另一个视图上（不共享底层数组）。
		views[0].Permissions[0] = "mutated"
		require.Equal(t, want, views[1].Permissions, "两个视图的权限词切片不能共享底层数组")
	})
}
