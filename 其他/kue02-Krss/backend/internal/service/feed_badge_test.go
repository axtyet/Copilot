package service_test

import (
	"context"
	"net/http"
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/service"
	"krss/backend/pkg/network"
)

type fakeFeedBadgePlugin struct {
	fakeFeedIconPlugin
	badges []plugin.FeedBadgeSpec
	hits   []plugin.FeedBadgeHit
}

func (p fakeFeedBadgePlugin) Meta() plugin.Meta {
	return plugin.Meta{ID: p.id, Name: p.id, Builtin: true, Badges: p.badges}
}

func (p fakeFeedBadgePlugin) FeedBadges(_ context.Context, _ model.FeedBadgeContext) ([]plugin.FeedBadgeHit, error) {
	return p.hits, nil
}

// 通用 FeedBadgeProvider：按订阅返回 manifest 声明过的徽标与动态文案/版本，宿主规范成 "<pluginId>:<badgeId>"
// 并把插件动态状态交给仓库层合并（首见 changedAt 由仓库写入）；未声明 id / 超限动态文案被丢弃。
func TestIconService_RefreshProviderIcons_GenericFeedBadges(t *testing.T) {
	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(fakeFeedBadgePlugin{
		fakeFeedIconPlugin: fakeFeedIconPlugin{id: "gh", url: "https://example.com/a.png"},
		badges: []plugin.FeedBadgeSpec{
			{ID: "repo", Label: "仓库", Description: "GitHub 仓库徽标", Lifecycle: plugin.FeedBadgeLifecyclePersistent},
			{ID: "star", Label: "星标", Description: "GitHub 星标徽标", Lifecycle: plugin.FeedBadgeLifecycleOneshot},
		},
		hits: []plugin.FeedBadgeHit{
			{ID: "repo", Label: "仓库有更新", Description: "刚刚推送了代码", Revision: "abc123"},
			{ID: "undeclared"},
			{ID: "repo", Label: "重复的会被忽略"},
			{ID: "star", Label: strings.Repeat("长", 65)},
		},
	}))

	remoteIcon := "remote-0123456789abcdef.png"
	var keyUpdates [][]string
	repo := &feedRepoStub{
		listFn: func(context.Context, *int64) ([]model.Feed, error) {
			return []model.Feed{{ID: 5, Title: "GitHub", IconPath: &remoteIcon, PluginBadges: []string{"old:badge"}}}, nil
		},
		updatePluginBadgesFn: func(_ context.Context, _ int64, keys []string) error {
			keyUpdates = append(keyUpdates, append([]string(nil), keys...))
			return nil
		},
	}
	svc := service.NewIconService(t.TempDir(), repo, network.NewClientFactoryForTest(&http.Client{}), nil,
		service.WithPluginRegistry(reg))

	before := time.Now().UTC().Add(-time.Second).Format(time.RFC3339Nano)
	require.NoError(t, svc.RefreshProviderIcons(context.Background()))
	require.Equal(t, [][]string{{"gh:repo"}}, keyUpdates)

	// 合并入参只带插件文案/版本，ChangedAt 留给仓库层；内存态合并结果与仓库语义一致。
	require.NotNil(t, repo.lastMergeStates)
	hit := repo.lastMergeStates["gh:repo"]
	require.Equal(t, "仓库有更新", hit.Label)
	require.Equal(t, "刚刚推送了代码", hit.Description)
	require.Equal(t, "abc123", hit.Revision)
	require.Empty(t, hit.ChangedAt, "服务层不生成 ChangedAt")
	st := repo.badgeStates["gh:repo"]
	require.Equal(t, "仓库有更新", st.Label)
	require.Equal(t, "刚刚推送了代码", st.Description)
	require.Equal(t, "abc123", st.Revision)
	require.NotEmpty(t, st.ChangedAt)
	require.GreaterOrEqual(t, st.ChangedAt, before)
}

// 动态文案/版本不变时保留原 changedAt、不清库；变化时才刷新 changedAt；合并由仓库层完成，
// 宿主 sync:<pluginId> 状态必须保留，不再生效的旧插件状态要清掉。
func TestIconService_RefreshProviderIcons_BadgeStatesUnchangedAndChanged(t *testing.T) {
	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(fakeFeedBadgePlugin{
		fakeFeedIconPlugin: fakeFeedIconPlugin{id: "gh", url: "https://example.com/a.png"},
		badges:             []plugin.FeedBadgeSpec{{ID: "repo", Label: "仓库", Description: "仓库徽标"}},
		hits:               []plugin.FeedBadgeHit{{ID: "repo", Label: "仓库有更新", Description: "刚刚推送了代码", Revision: "r1"}},
	}))
	remoteIcon := "remote-0123456789abcdef.png"
	oldRepo := model.FeedBadgeState{Label: "仓库有更新", Description: "刚刚推送了代码", Revision: "r1", ChangedAt: "2026-01-01T00:00:00Z"}
	oldSync := model.FeedBadgeState{ChangedAt: "2026-01-02T00:00:00Z"}

	run := func(old model.FeedBadgeState, oldKeys []string) (keyUpdates [][]string, stored map[string]model.FeedBadgeState) {
		repo := &feedRepoStub{
			badgeStates: map[string]model.FeedBadgeState{
				"gh:repo":       old,
				"sync:miniflux": oldSync,
				"old:gone":      {ChangedAt: "2025-12-01T00:00:00Z"},
			},
			listFn: func(context.Context, *int64) ([]model.Feed, error) {
				return []model.Feed{{ID: 5, IconPath: &remoteIcon, PluginBadges: oldKeys}}, nil
			},
			updatePluginBadgesFn: func(_ context.Context, _ int64, keys []string) error {
				keyUpdates = append(keyUpdates, append([]string(nil), keys...))
				return nil
			},
		}
		svc := service.NewIconService(t.TempDir(), repo, network.NewClientFactoryForTest(&http.Client{}), nil, service.WithPluginRegistry(reg))
		require.NoError(t, svc.RefreshProviderIcons(context.Background()))
		return keyUpdates, repo.badgeStates
	}

	keyUpdates, stored := run(oldRepo, []string{"gh:repo", "old:gone"})
	require.Equal(t, [][]string{{"gh:repo"}}, keyUpdates, "旧插件键被清掉")
	require.Equal(t, oldRepo, stored["gh:repo"], "内容与版本不变时保留原 changedAt")
	require.Equal(t, oldSync, stored["sync:miniflux"], "宿主同步源状态必须保留")
	_, staleExists := stored["old:gone"]
	require.False(t, staleExists, "不再生效的旧插件状态要清掉")

	keyUpdates, stored = run(model.FeedBadgeState{Label: "仓库有更新", Description: "刚刚推送了代码", Revision: "r0", ChangedAt: "2026-01-01T00:00:00Z"}, []string{"gh:repo"})
	require.Empty(t, keyUpdates, "键未变不重复写 plugin_badges")
	require.Equal(t, "r1", stored["gh:repo"].Revision)
	require.NotEqual(t, "2026-01-01T00:00:00Z", stored["gh:repo"].ChangedAt, "revision 变化要刷新 changedAt")
}

// 没有任何声明 badges 的插件时，旧的残留徽标键会被清空。
func TestIconService_RefreshProviderIcons_ClearsStaleBadges(t *testing.T) {
	var updates [][]string
	remoteIcon := "remote-0123456789abcdef.png"
	repo := &feedRepoStub{
		listFn: func(context.Context, *int64) ([]model.Feed, error) {
			return []model.Feed{{ID: 6, IconPath: &remoteIcon, PluginBadges: []string{"gone:badge"}}}, nil
		},
		updatePluginBadgesFn: func(_ context.Context, _ int64, keys []string) error {
			updates = append(updates, append([]string(nil), keys...))
			return nil
		},
	}
	reg := plugin.NewRegistry()
	svc := service.NewIconService(t.TempDir(), repo, network.NewClientFactoryForTest(&http.Client{}), nil,
		service.WithPluginRegistry(reg))

	require.NoError(t, svc.RefreshProviderIcons(context.Background()))
	require.Len(t, updates, 1)
	require.Empty(t, updates[0])
}
