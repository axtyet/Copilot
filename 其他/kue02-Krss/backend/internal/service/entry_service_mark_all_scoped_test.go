package service_test

import (
	"context"
	"testing"
	"time"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/service"

	"github.com/stretchr/testify/require"
)

// 保存筛选视图：MarkAllAsReadScoped 走 listByView 同口径，只标视图命中的未读。
func TestEntryService_MarkAllAsReadScoped_ViewMarksOnlyMatchedUnread(t *testing.T) {
	fixture := newFilterFixture(t)
	ctx := context.Background()
	published := time.Now()

	feed := fixture.seedFeed(t, "Feed", "article")
	matched := fixture.seedEntry(t, feed.ID, "scoped-view-1", "小众软件 工具更新", &published)
	other := fixture.seedEntry(t, feed.ID, "scoped-view-2", "其他新闻", &published)

	view := fixture.create(t, service.FilterWriteParams{
		Name:       "小众软件视图",
		Kind:       model.FilterKindView,
		ScopeType:  model.FilterScopeAll,
		Conditions: []model.FilterCondition{{Field: model.FilterFieldTitle, Operator: model.FilterOpContains, Value: "小众软件"}},
	})

	svc := newEntryServiceForViews(fixture)
	require.NoError(t, svc.MarkAllAsReadScoped(ctx, service.EntryListParams{ViewID: &view.ID}))

	require.True(t, fixture.reload(t, matched.ID).Read, "命中视图的未读应被标已读")
	require.False(t, fixture.reload(t, other.ID).Read, "未命中视图的未读不得被误标")
}

// 星标 / 已静音：服务层按同口径过滤；星标含被静音的星标，推荐视图的 contentType 归一为 nil。
func TestEntryService_MarkAllAsReadScoped_StarredAndMutedFilters(t *testing.T) {
	fixture := newFilterFixture(t)
	ctx := context.Background()
	published := time.Now()

	feed := fixture.seedFeed(t, "Feed", "article")
	starred := fixture.seedEntry(t, feed.ID, "scoped-star-1", "普通星标", &published)
	plain := fixture.seedEntry(t, feed.ID, "scoped-star-2", "普通未读", &published)
	mutedStarred := fixture.seedEntry(t, feed.ID, "scoped-star-3", "静音星标", &published)
	mutedPlain := fixture.seedEntry(t, feed.ID, "scoped-star-4", "静音未读", &published)

	_, err := fixture.db.Exec(`UPDATE entries SET starred = 1 WHERE id IN (?, ?)`, starred.ID, mutedStarred.ID)
	require.NoError(t, err)
	_, err = fixture.db.Exec(`UPDATE entries SET muted = 1 WHERE id IN (?, ?)`, mutedStarred.ID, mutedPlain.ID)
	require.NoError(t, err)

	svc := newEntryServiceForViews(fixture)
	recommended := "recommended"
	require.NoError(t, svc.MarkAllAsReadScoped(ctx, service.EntryListParams{
		ContentType: &recommended,
		StarredOnly: true,
	}))
	require.True(t, fixture.reload(t, starred.ID).Read)
	require.True(t, fixture.reload(t, mutedStarred.ID).Read, "星标口径包含静音星标")
	require.False(t, fixture.reload(t, plain.ID).Read, "普通未读不得被星标标读误标")
	require.False(t, fixture.reload(t, mutedPlain.ID).Read, "未星标的静音条目不属星标范围")

	_, err = fixture.db.Exec(`UPDATE entries SET read = 0`)
	require.NoError(t, err)
	require.NoError(t, svc.MarkAllAsReadScoped(ctx, service.EntryListParams{MutedOnly: true}))
	require.True(t, fixture.reload(t, mutedStarred.ID).Read)
	require.True(t, fixture.reload(t, mutedPlain.ID).Read)
	require.False(t, fixture.reload(t, starred.ID).Read)
	require.False(t, fixture.reload(t, plain.ID).Read)
}
