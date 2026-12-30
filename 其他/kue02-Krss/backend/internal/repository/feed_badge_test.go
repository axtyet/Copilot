package repository_test

import (
	"context"
	"sync"
	"testing"

	"github.com/kue02/krss/sdk/model"
	"github.com/stretchr/testify/require"

	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
)

func TestFeedRepository_IconBadgeFieldsRoundTrip(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewFeedRepository(db)
	ctx := context.Background()

	created, err := repo.Create(ctx, model.Feed{Title: "Badge Feed", URL: "https://example.com/badge.xml"})
	require.NoError(t, err)
	require.Nil(t, created.IconBadgeOverrides)
	require.Empty(t, created.PluginBadges)

	enabled := false
	scope := model.FeedBadgeScopeBoth
	require.NoError(t, repo.UpdateIconBadgeOverrides(ctx, created.ID, &model.FeedIconBadgeOverrides{
		Enabled:    &enabled,
		Scope:      &scope,
		Visibility: map[string]string{"view": model.FeedBadgeVisibilityHide},
	}))
	require.NoError(t, repo.UpdatePluginBadges(ctx, created.ID, []string{"gh:repo", "gh:repo", ""}))
	states := map[string]model.FeedBadgeState{
		"gh:repo":       {Label: "仓库有更新", Description: "刚刚推送了代码", Revision: "r1", ChangedAt: "2026-12-29T12:00:00Z"},
		"sync:miniflux": {ChangedAt: "2026-12-29T12:01:00Z"},
	}
	require.NoError(t, repo.UpdateBadgeStates(ctx, created.ID, states))

	got, err := repo.GetByID(ctx, created.ID)
	require.NoError(t, err)
	require.NotNil(t, got.IconBadgeOverrides)
	require.NotNil(t, got.IconBadgeOverrides.Enabled)
	require.False(t, *got.IconBadgeOverrides.Enabled)
	require.NotNil(t, got.IconBadgeOverrides.Scope)
	require.Equal(t, model.FeedBadgeScopeBoth, *got.IconBadgeOverrides.Scope)
	require.Equal(t, map[string]string{"view": model.FeedBadgeVisibilityHide}, got.IconBadgeOverrides.Visibility)
	require.Equal(t, []string{"gh:repo"}, got.PluginBadges)
	require.Equal(t, states, got.BadgeStates)

	// 列表查询同样带出列
	list, err := repo.List(ctx, nil)
	require.NoError(t, err)
	require.Len(t, list, 1)
	require.Equal(t, []string{"gh:repo"}, list[0].PluginBadges)
	require.Equal(t, states, list[0].BadgeStates)

	// nil 覆盖 / 空徽标列表 = 清除
	require.NoError(t, repo.UpdateIconBadgeOverrides(ctx, created.ID, nil))
	require.NoError(t, repo.UpdatePluginBadges(ctx, created.ID, nil))
	require.NoError(t, repo.UpdateBadgeStates(ctx, created.ID, nil))
	got, err = repo.GetByID(ctx, created.ID)
	require.NoError(t, err)
	require.Nil(t, got.IconBadgeOverrides)
	require.Empty(t, got.PluginBadges)
	require.Empty(t, got.BadgeStates)
}

// MergePluginBadgeStates：保留 sync:* 宿主记录、清掉不在本次集合内的旧插件键；
// 内容/版本三者全等且原 ChangedAt 非空时沿用旧变化时间。
func TestMergePluginBadgeStates_PreservesSyncAndDropsOld(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewFeedRepository(db)
	ctx := context.Background()

	created, err := repo.Create(ctx, model.Feed{Title: "Badge Feed", URL: "https://example.com/merge.xml"})
	require.NoError(t, err)
	oldRepo := model.FeedBadgeState{Label: "仓库有更新", Description: "刚刚推送了代码", Revision: "r1", ChangedAt: "2026-01-01T00:00:00Z"}
	oldSync := model.FeedBadgeState{ChangedAt: "2026-01-02T00:00:00Z"}
	require.NoError(t, repo.UpdateBadgeStates(ctx, created.ID, map[string]model.FeedBadgeState{
		"gh:repo":       oldRepo,
		"sync:miniflux": oldSync,
		"old:gone":      {ChangedAt: "2025-12-01T00:00:00Z"},
	}))

	now := "2026-12-29T12:00:00Z"
	merged, changed, err := repo.MergePluginBadgeStates(ctx, created.ID, map[string]model.FeedBadgeState{
		"gh:repo": {Label: "仓库有更新", Description: "刚刚推送了代码", Revision: "r1"},
	}, now)
	require.NoError(t, err)
	require.True(t, changed)
	require.Equal(t, oldRepo, merged["gh:repo"], "内容/版本不变沿用旧 ChangedAt")
	require.Equal(t, oldSync, merged["sync:miniflux"], "sync 宿主记录必须保留")
	_, stale := merged["old:gone"]
	require.False(t, stale, "旧插件键被删除")

	got, err := repo.GetByID(ctx, created.ID)
	require.NoError(t, err)
	require.Equal(t, oldRepo, got.BadgeStates["gh:repo"])
	require.Equal(t, oldSync, got.BadgeStates["sync:miniflux"])
	_, stale = got.BadgeStates["old:gone"]
	require.False(t, stale)
}

// MergePluginBadgeStates：改名 / 改描述 / 改版本任一种变化都刷新 ChangedAt（revision 不变也刷新）。
func TestMergePluginBadgeStates_RefreshesOnAnyChange(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewFeedRepository(db)
	ctx := context.Background()
	created, err := repo.Create(ctx, model.Feed{Title: "Badge Feed", URL: "https://example.com/change.xml"})
	require.NoError(t, err)

	seed := map[string]model.FeedBadgeState{
		"gh:repo":       {Label: "旧标题", Description: "旧说明", Revision: "r1", ChangedAt: "2026-01-01T00:00:00Z"},
		"sync:miniflux": {ChangedAt: "2026-01-02T00:00:00Z"},
	}
	require.NoError(t, repo.UpdateBadgeStates(ctx, created.ID, seed))

	now := "2026-12-29T12:00:00Z"
	cases := []struct {
		name  string
		state model.FeedBadgeState
	}{
		{name: "仅 Label 变化", state: model.FeedBadgeState{Label: "新标题", Description: "旧说明", Revision: "r1"}},
		{name: "仅 Description 变化", state: model.FeedBadgeState{Label: "旧标题", Description: "新说明", Revision: "r1"}},
		{name: "仅 Revision 变化", state: model.FeedBadgeState{Label: "旧标题", Description: "旧说明", Revision: "r2"}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			merged, changed, err := repo.MergePluginBadgeStates(ctx, created.ID, map[string]model.FeedBadgeState{"gh:repo": tc.state}, now)
			require.NoError(t, err)
			require.True(t, changed)
			require.Equal(t, now, merged["gh:repo"].ChangedAt, "变化时刷新 ChangedAt")
			require.Equal(t, tc.state.Label, merged["gh:repo"].Label)
			require.Equal(t, tc.state.Description, merged["gh:repo"].Description)
			require.Equal(t, tc.state.Revision, merged["gh:repo"].Revision)
			require.Equal(t, seed["sync:miniflux"], merged["sync:miniflux"], "sync 记录保留")
		})
	}
}

// MergePluginBadgeStates：合并结果与当前完全一致时不写库（changed=false），旧 ChangedAt 保留。
func TestMergePluginBadgeStates_NoChangeSkipsWrite(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewFeedRepository(db)
	ctx := context.Background()
	created, err := repo.Create(ctx, model.Feed{Title: "Badge Feed", URL: "https://example.com/nochange.xml"})
	require.NoError(t, err)
	seed := map[string]model.FeedBadgeState{
		"gh:repo":       {Label: "标题", Description: "说明", Revision: "r1", ChangedAt: "2026-01-01T00:00:00Z"},
		"sync:miniflux": {ChangedAt: "2026-01-02T00:00:00Z"},
	}
	require.NoError(t, repo.UpdateBadgeStates(ctx, created.ID, seed))

	merged, changed, err := repo.MergePluginBadgeStates(ctx, created.ID, map[string]model.FeedBadgeState{
		"gh:repo": {Label: "标题", Description: "说明", Revision: "r1"},
	}, "2026-12-29T12:00:00Z")
	require.NoError(t, err)
	require.False(t, changed)
	require.Equal(t, seed["gh:repo"].ChangedAt, merged["gh:repo"].ChangedAt)

	// 空插件集合：只保留 sync:*，旧插件键被清掉属于变化，需要写库。
	merged, changed, err = repo.MergePluginBadgeStates(ctx, created.ID, nil, "2026-12-29T12:01:00Z")
	require.NoError(t, err)
	require.True(t, changed)
	_, hasPlugin := merged["gh:repo"]
	require.False(t, hasPlugin)
	require.Equal(t, seed["sync:miniflux"], merged["sync:miniflux"])

	// feed 不存在：无变化、无错误。
	_, changed, err = repo.MergePluginBadgeStates(ctx, 999999, map[string]model.FeedBadgeState{"x:y": {}}, "2026-12-29T12:02:00Z")
	require.NoError(t, err)
	require.False(t, changed)
}

// UpdateSyncBadgeChangedAt：只补丁单个 sync:* 键的 ChangedAt，保留该键其它字段与其它插件键；feed 不存在静默返回。
func TestUpdateSyncBadgeChangedAt_PreservesOtherFields(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewFeedRepository(db)
	ctx := context.Background()
	created, err := repo.Create(ctx, model.Feed{Title: "Badge Feed", URL: "https://example.com/syncpatch.xml"})
	require.NoError(t, err)
	require.NoError(t, repo.UpdateBadgeStates(ctx, created.ID, map[string]model.FeedBadgeState{
		"sync:miniflux": {Label: "同步源", Description: "Miniflux 托管", Revision: "r9", ChangedAt: "2026-01-01T00:00:00Z"},
		"gh:repo":       {Label: "仓库更新", Description: "推送了代码", Revision: "r1", ChangedAt: "2026-01-02T00:00:00Z"},
	}))

	require.NoError(t, repo.UpdateSyncBadgeChangedAt(ctx, created.ID, "sync:miniflux", "2026-12-29T12:00:00Z"))
	got, err := repo.GetByID(ctx, created.ID)
	require.NoError(t, err)
	syncState := got.BadgeStates["sync:miniflux"]
	require.Equal(t, "2026-12-29T12:00:00Z", syncState.ChangedAt)
	require.Equal(t, "同步源", syncState.Label)
	require.Equal(t, "Miniflux 托管", syncState.Description)
	require.Equal(t, "r9", syncState.Revision)
	require.Equal(t, model.FeedBadgeState{Label: "仓库更新", Description: "推送了代码", Revision: "r1", ChangedAt: "2026-01-02T00:00:00Z"}, got.BadgeStates["gh:repo"])

	// 相同 ChangedAt 不产生额外写入；feed 不存在静默返回 nil。
	require.NoError(t, repo.UpdateSyncBadgeChangedAt(ctx, created.ID, "sync:miniflux", "2026-12-29T12:00:00Z"))
	require.NoError(t, repo.UpdateSyncBadgeChangedAt(ctx, 999999, "sync:miniflux", "2026-12-29T12:00:00Z"))
}

// 并发：多 goroutine 同时对同一 feed 合并插件状态与补丁 sync 状态，最终 sync:* 不被覆盖、插件键正确。
func TestMergePluginBadgeStates_ConcurrentNoOverwrite(t *testing.T) {
	db := testutil.NewTestDB(t)
	// 单连接避免 SQLite shared-cache 写锁争用；串行化主要由仓库内互斥锁保证。
	db.SetMaxOpenConns(1)
	repo := repository.NewFeedRepository(db)
	ctx := context.Background()
	created, err := repo.Create(ctx, model.Feed{Title: "Badge Feed", URL: "https://example.com/concurrent.xml"})
	require.NoError(t, err)
	require.NoError(t, repo.UpdateBadgeStates(ctx, created.ID, map[string]model.FeedBadgeState{
		"gh:repo":       {Label: "仓库更新", Description: "推送了代码", Revision: "r1", ChangedAt: "2026-01-01T00:00:00Z"},
		"sync:miniflux": {Label: "同步源", ChangedAt: "2026-01-02T00:00:00Z"},
	}))

	const workers = 16
	var wg sync.WaitGroup
	errs := make(chan error, workers*2)
	for i := 0; i < workers; i++ {
		wg.Add(2)
		go func(i int) {
			defer wg.Done()
			_, _, err := repo.MergePluginBadgeStates(ctx, created.ID, map[string]model.FeedBadgeState{
				"gh:repo": {Label: "仓库更新", Description: "推送了代码", Revision: "r1"},
			}, "2026-12-29T12:00:00Z")
			if err != nil {
				errs <- err
			}
		}(i)
		go func() {
			defer wg.Done()
			if err := repo.UpdateSyncBadgeChangedAt(ctx, created.ID, "sync:miniflux", "2026-12-29T12:01:00Z"); err != nil {
				errs <- err
			}
		}()
	}
	wg.Wait()
	close(errs)
	for e := range errs {
		require.NoError(t, e)
	}

	got, err := repo.GetByID(ctx, created.ID)
	require.NoError(t, err)
	require.Equal(t, "仓库更新", got.BadgeStates["gh:repo"].Label)
	require.Equal(t, "推送了代码", got.BadgeStates["gh:repo"].Description)
	require.Equal(t, "r1", got.BadgeStates["gh:repo"].Revision)
	require.NotEmpty(t, got.BadgeStates["gh:repo"].ChangedAt)
	require.Equal(t, "同步源", got.BadgeStates["sync:miniflux"].Label, "sync 键其它字段不被覆盖")
	require.Equal(t, "2026-12-29T12:01:00Z", got.BadgeStates["sync:miniflux"].ChangedAt)
}
