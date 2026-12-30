package service

import (
	"context"
	"testing"

	"github.com/mmcdole/gofeed"
	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
)

// fakePostProcessSyncRepo 只实现 postProcessTouched → markSyncBadgeChanged 链路用到的 GetFeedLinkByFeedID。
type fakePostProcessSyncRepo struct {
	repository.PluginSyncRepository
	link *repository.PluginSyncFeedLink
}

func (f *fakePostProcessSyncRepo) GetFeedLinkByFeedID(_ context.Context, _ int64) (*repository.PluginSyncFeedLink, error) {
	return f.link, nil
}

// fakePostProcessIngest 记录 postProcessSaved 是否被调用，不做真实入库后处理。
type fakePostProcessIngest struct {
	postProcessCalls int
}

func (f *fakePostProcessIngest) prepareSyncEntry(_ context.Context, _ int64, _ *gofeed.Item) model.Entry {
	return model.Entry{}
}

func (f *fakePostProcessIngest) postProcessSaved(_ context.Context, _ model.Feed, _, _ int, _ []model.Entry, _, _ string) {
	f.postProcessCalls++
}

// postProcessTouched 接线：有新条目/更新条目时走到 markSyncBadgeChanged，补丁 sync 徽标变化时间且保留插件状态；
// 零新增零更新时不刷新 sync 徽标。
func TestPostProcessTouched_MarksSyncBadgeChanged(t *testing.T) {
	db := testutil.NewTestDB(t)
	db.SetMaxOpenConns(1)
	feeds := repository.NewFeedRepository(db)
	ctx := context.Background()
	created, err := feeds.Create(ctx, model.Feed{Title: "Miniflux Feed", URL: "https://example.com/pp.xml"})
	require.NoError(t, err)
	require.NoError(t, feeds.UpdateBadgeStates(ctx, created.ID, map[string]model.FeedBadgeState{
		"gh:repo":       {Label: "仓库更新", Description: "推送了代码", Revision: "r1", ChangedAt: "2026-01-01T00:00:00Z"},
		"sync:miniflux": {Label: "同步源", ChangedAt: "2026-01-02T00:00:00Z"},
	}))

	syncRepo := &fakePostProcessSyncRepo{link: &repository.PluginSyncFeedLink{PluginID: "miniflux", FeedID: created.ID}}
	ingest := &fakePostProcessIngest{}
	svc := &syncSourceService{
		deps:   SyncSourceDeps{Feeds: feeds, Sync: syncRepo},
		ingest: ingest,
	}

	// 有新条目：sync:miniflux 的 changedAt 被刷新，gh:repo 状态原样保留。
	summary := &SyncRunSummary{New: map[int64]int{}, Updated: map[int64]int{}}
	touched := map[int64]*syncFeedAccum{created.ID: {newCount: 1}}
	svc.postProcessTouched(ctx, touched, summary)

	got, err := feeds.GetByID(ctx, created.ID)
	require.NoError(t, err)
	require.Equal(t, model.FeedBadgeState{Label: "仓库更新", Description: "推送了代码", Revision: "r1", ChangedAt: "2026-01-01T00:00:00Z"}, got.BadgeStates["gh:repo"])
	require.NotEqual(t, "2026-01-02T00:00:00Z", got.BadgeStates["sync:miniflux"].ChangedAt)
	require.Equal(t, "同步源", got.BadgeStates["sync:miniflux"].Label)
	require.Equal(t, 1, ingest.postProcessCalls)
	require.Equal(t, 1, summary.New[created.ID])

	// 零新增零更新：不刷新 sync 徽标，后处理管道仍正常走完。
	before := got.BadgeStates["sync:miniflux"].ChangedAt
	ingest.postProcessCalls = 0
	touchedIdle := map[int64]*syncFeedAccum{created.ID: {}}
	svc.postProcessTouched(ctx, touchedIdle, summary)
	got, err = feeds.GetByID(ctx, created.ID)
	require.NoError(t, err)
	require.Equal(t, before, got.BadgeStates["sync:miniflux"].ChangedAt)
	require.Equal(t, 1, ingest.postProcessCalls)
}
