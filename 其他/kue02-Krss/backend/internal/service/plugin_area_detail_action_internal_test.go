package service

import (
	"testing"

	"github.com/kue02/krss/sdk/plugin"
	"github.com/stretchr/testify/require"
)

// 数据源的「查看详情」动作（query.detail.action）也必须能通过区域声明门禁：
// 宿主点行时用 surface = area、action = detail.action 直调，漏了这一支会被判
// ErrPluginSurfaceUndeclared（plugin action is not declared for this surface）。
func TestFindAreaContribution_QueryDetailAction(t *testing.T) {
	items := []plugin.AreaContribution{{
		ID:                 "icon-lab:query-demo",
		Area:               plugin.AreaSettingsGeneral,
		RequirePermissions: []string{"entries:read"},
		Query: &plugin.DataSource{
			Action: "list",
			Detail: &plugin.QueryDetail{Action: "detail"},
		},
	}}

	got, required, ok := findAreaContribution(items, plugin.Surface(plugin.AreaSettingsGeneral), "detail")
	require.True(t, ok, "query.detail.action 必须命中区域贡献")
	require.Equal(t, "icon-lab:query-demo", got.ID)
	require.Equal(t, []string{"entries:read"}, required, "详情动作沿用贡献级所需能力词")

	_, _, ok = findAreaContribution(items, plugin.Surface(plugin.AreaSettingsGeneral), "ghost")
	require.False(t, ok, "未声明的动作仍然拒绝")
}
