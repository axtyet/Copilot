package service_test

import (
	"context"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/service"
)

// navigateAction 固定回一条带导航目标的结果，用例据此断言宿主侧清洗后的回执。
type navigateAction struct {
	id     string
	result plugin.InvokeResult
}

func (a *navigateAction) ID() string             { return a.id }
func (a *navigateAction) Label() string          { return "navigate" }
func (a *navigateAction) Fields() []plugin.Field { return nil }
func (a *navigateAction) Execute(context.Context, plugin.ActionRequest) error {
	return nil
}
func (a *navigateAction) Invoke(_ context.Context, _ plugin.InvokeRequest) (plugin.InvokeResult, error) {
	return a.result, nil
}

// navigatePlugin 在 invokePlugin 基础上声明视图，供视图归属校验用例。
type navigatePlugin struct {
	invokePlugin
	views []plugin.View
}

func (p *navigatePlugin) Views() []plugin.View { return p.views }

func newNavigateService(t *testing.T, p *navigatePlugin) service.PluginService {
	t.Helper()
	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(p))
	return service.NewPluginService(reg, newFakePluginRepo(), newSettingsStub())
}

func TestPluginService_InvokeNavigate(t *testing.T) {
	ctx := context.Background()

	base := func(result plugin.InvokeResult, views []plugin.View) *navigatePlugin {
		action := &navigateAction{id: "open", result: result}
		return &navigatePlugin{
			invokePlugin: invokePlugin{
				meta:    plugin.Meta{ID: "demo", Name: "Demo", Builtin: true},
				actions: []plugin.Action{action},
				contributions: []plugin.Contribution{{
					ID: "demo-open", Surface: plugin.SurfaceEntryContextMenu, Action: "open",
					Label: "用 Demo 打开", Selection: plugin.SelectionSingle,
				}},
			},
			views: views,
		}
	}

	t.Run("entryId 目标原样下发", func(t *testing.T) {
		p := base(plugin.InvokeResult{Navigate: &plugin.NavigateTarget{EntryID: "1024"}}, nil)
		svc := newNavigateService(t, p)

		result, err := svc.Invoke(ctx, "demo", "open", plugin.InvokeRequest{
			Surface:   plugin.SurfaceEntryContextMenu,
			Selection: plugin.Selection{EntryIDs: []int64{1024}},
		})
		require.NoError(t, err)
		require.NotNil(t, result.Navigate)
		require.Equal(t, "1024", result.Navigate.EntryID)
		require.Empty(t, result.Navigate.ViewID)
		require.False(t, result.Navigate.Settings)
	})

	t.Run("settings: true 原样下发", func(t *testing.T) {
		p := base(plugin.InvokeResult{Navigate: &plugin.NavigateTarget{Settings: true}}, nil)
		svc := newNavigateService(t, p)

		result, err := svc.Invoke(ctx, "demo", "open", plugin.InvokeRequest{
			Surface:   plugin.SurfaceEntryContextMenu,
			Selection: plugin.Selection{EntryIDs: []int64{1024}},
		})
		require.NoError(t, err)
		require.NotNil(t, result.Navigate)
		require.True(t, result.Navigate.Settings)
	})

	t.Run("本插件声明过的 viewId 保留", func(t *testing.T) {
		views := []plugin.View{{ID: "stats", Label: "统计", Kind: "declarative"}}
		p := base(plugin.InvokeResult{Navigate: &plugin.NavigateTarget{ViewID: "stats"}}, views)
		svc := newNavigateService(t, p)

		result, err := svc.Invoke(ctx, "demo", "open", plugin.InvokeRequest{
			Surface:   plugin.SurfaceEntryContextMenu,
			Selection: plugin.Selection{EntryIDs: []int64{1024}},
		})
		require.NoError(t, err)
		require.NotNil(t, result.Navigate)
		require.Equal(t, "stats", result.Navigate.ViewID)
	})

	t.Run("越权 / 未知 viewId 被丢掉，其余目标保留", func(t *testing.T) {
		views := []plugin.View{{ID: "stats", Label: "统计", Kind: "declarative"}}
		p := base(
			plugin.InvokeResult{Navigate: &plugin.NavigateTarget{ViewID: "other-plugin:secret", EntryID: "1024"}},
			views,
		)
		svc := newNavigateService(t, p)

		result, err := svc.Invoke(ctx, "demo", "open", plugin.InvokeRequest{
			Surface:   plugin.SurfaceEntryContextMenu,
			Selection: plugin.Selection{EntryIDs: []int64{1024}},
		})
		require.NoError(t, err)
		require.NotNil(t, result.Navigate)
		require.Empty(t, result.Navigate.ViewID, "未知 / 越权视图不进宿主路由")
		require.Equal(t, "1024", result.Navigate.EntryID)
	})

	t.Run("视图归属丢掉后三类全空 ⇒ navigate 置 nil", func(t *testing.T) {
		p := base(plugin.InvokeResult{Navigate: &plugin.NavigateTarget{ViewID: "ghost"}}, nil)
		svc := newNavigateService(t, p)

		result, err := svc.Invoke(ctx, "demo", "open", plugin.InvokeRequest{
			Surface:   plugin.SurfaceEntryContextMenu,
			Selection: plugin.Selection{EntryIDs: []int64{1024}},
		})
		require.NoError(t, err)
		require.Nil(t, result.Navigate)
	})

	t.Run("空导航目标与旧插件不保留 navigate", func(t *testing.T) {
		p := base(plugin.InvokeResult{Message: "ok"}, nil)
		svc := newNavigateService(t, p)

		result, err := svc.Invoke(ctx, "demo", "open", plugin.InvokeRequest{
			Surface:   plugin.SurfaceEntryContextMenu,
			Selection: plugin.Selection{EntryIDs: []int64{1024}},
		})
		require.NoError(t, err)
		require.Nil(t, result.Navigate)
	})
}
