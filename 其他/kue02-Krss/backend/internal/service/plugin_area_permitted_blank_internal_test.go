package service

import (
	"context"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
)

// areaPermitted 的空串防线（backend/internal/service/plugin_grants.go 的 areaPermitted）。
//
// 为什么必须是白盒：宿主归一（sdk/plugin/area.go 的 NormalizeAreaContributions →
// validateAreaContribution）会把「裁完是空串」的能力词判成非法并整条丢弃，
// Registry.AllAreaContributions 每次读都过一遍归一 —— 也就是说走 AreaContributions
// 这条公开路径，areaPermitted 永远拿不到空串，这道防线在端到端里不可达。
// 这里直接调 areaPermitted，把它当纯防御性代码钉住：裁完是空串 ⇒ 一律按「没授权」处理，不放宽。
//
// 授权行走真仓储（内存 SQLite 的 plugin_grants 表），不用假 grants。

const areaPermittedProbePluginID = "probe-blank-perm"

// newAreaPermittedProbe 真 service + 真授权仓储；granted 直接写进 plugin_grants 表
// （授权页那条 SetPluginGrants 路径要求插件先在注册表里声明，这里只测门本身）。
func newAreaPermittedProbe(t *testing.T, granted ...string) *pluginService {
	t.Helper()
	repo := repository.NewPluginGrantRepository(testutil.NewTestDB(t))
	svc, ok := NewPluginService(plugin.NewRegistry(), nil, nil, WithPluginGrantRepo(repo)).(*pluginService)
	require.True(t, ok, "NewPluginService 必须返回 *pluginService")
	if len(granted) > 0 {
		now := time.Now().UTC().Format(time.RFC3339)
		rows := make([]repository.PluginGrant, 0, len(granted))
		for _, perm := range granted {
			rows = append(rows, repository.PluginGrant{
				PluginID:  areaPermittedProbePluginID,
				Kind:      repository.PluginGrantKindCapability,
				Value:     perm,
				Source:    repository.PluginGrantSourceUser,
				GrantedAt: now,
				GrantedBy: "user",
			})
		}
		require.NoError(t, repo.Sync(context.Background(), areaPermittedProbePluginID, rows))
	}
	return svc
}

// probeMeta 外部插件（非内置 ⇒ 授权门真的会被问）。
func probeMeta() plugin.Meta {
	return plugin.Meta{
		ID:          areaPermittedProbePluginID,
		Name:        "空串防线探针",
		Permissions: []string{plugin.PermissionThemeWrite},
	}
}

func TestAreaPermitted_BlankPermissionNeverSatisfied(t *testing.T) {
	ctx := context.Background()
	svc := newAreaPermittedProbe(t, plugin.PermissionThemeWrite) // theme.write 已授权

	t.Run("permissionAllowed 对空词返回 false", func(t *testing.T) {
		require.False(t, permissionAllowed(map[string]bool{plugin.PermissionThemeWrite: true}, ""),
			"空词不算任何已授权能力（plugin_grants.go 注释声称的口径）")
		require.False(t, permissionAllowed(map[string]bool{plugin.PermissionEntriesFull: true}, ""),
			"entries:full 的蕴含也不救空词")
	})

	t.Run("贡献级纯空白词仍然不放行", func(t *testing.T) {
		item := plugin.AreaContribution{
			ID:                 areaPermittedProbePluginID + ":open",
			Area:               plugin.AreaEntryContextMenu,
			Action:             "open",
			RequirePermissions: []string{"   "},
		}
		require.False(t, svc.areaPermitted(ctx, probeMeta(), item),
			"裁完是空串的词按「没授权」处理，哪怕该插件别的能力全授了")
	})

	t.Run("行内动作纯空白词仍然不放行", func(t *testing.T) {
		item := plugin.AreaContribution{
			ID:   areaPermittedProbePluginID + ":browse",
			Area: plugin.AreaEntryListActions,
			Query: &plugin.DataSource{
				Action: "search",
				Item:   plugin.ItemSpec{Component: plugin.ComponentListItem},
				Actions: []plugin.RowAction{
					{ID: "apply", RequirePermissions: []string{" \t "}},
				},
			},
		}
		require.False(t, svc.areaPermitted(ctx, probeMeta(), item),
			"行内动作的空串同样不放行")
	})

	t.Run("对照组：带空白的合法词在已授权时放行", func(t *testing.T) {
		item := plugin.AreaContribution{
			ID:                 areaPermittedProbePluginID + ":open",
			Area:               plugin.AreaEntryContextMenu,
			Action:             "open",
			RequirePermissions: []string{"  " + plugin.PermissionThemeWrite + "\t"},
		}
		require.True(t, svc.areaPermitted(ctx, probeMeta(), item),
			"证明夹具真的授上了权：裁剪后的合法词必须放行")
	})

	t.Run("对照组：带空白的合法词在没授权时仍然剔除", func(t *testing.T) {
		ungranted := newAreaPermittedProbe(t) // 一条授权都没有
		item := plugin.AreaContribution{
			ID:                 areaPermittedProbePluginID + ":open",
			Area:               plugin.AreaEntryContextMenu,
			Action:             "open",
			RequirePermissions: []string{" " + plugin.PermissionThemeWrite + " "},
		}
		require.False(t, ungranted.areaPermitted(ctx, probeMeta(), item),
			"裁剪不放宽：没授权就是没授权")
	})
}
