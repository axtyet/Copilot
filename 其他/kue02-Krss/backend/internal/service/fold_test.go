package service_test

import (
	"context"
	"testing"
	"time"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/service"

	"github.com/stretchr/testify/require"
)

// 折叠：默认列表隐藏、FoldedOnly 才取得到；命中记 filter_id；撤销清 folded 并退回未读。
func TestFilterService_FoldedEntriesHiddenAndViewable(t *testing.T) {
	fixture := newFilterFixture(t)
	ctx := context.Background()

	feed := fixture.seedFeed(t, "折叠测试源", "article")
	folded := fixture.seedEntry(t, feed.ID, "hash-fold", "被折叠的条目", timePtr(time.Now()))
	visible := fixture.seedEntry(t, feed.ID, "hash-keep", "正常条目", timePtr(time.Now()))

	rule := fixture.create(t, service.FilterWriteParams{
		Name:       "折叠广告",
		ScopeType:  model.FilterScopeFeed,
		ScopeID:    &feed.ID,
		Conditions: []model.FilterCondition{{Field: model.FilterFieldTitle, Operator: model.FilterOpContains, Value: "被折叠"}},
		Actions:    model.FilterActions{Fold: true},
	})
	_, err := fixture.service.ApplyToEntries(ctx, feed, []model.Entry{folded, visible})
	require.NoError(t, err)

	feedID := feed.ID
	defaultList, err := fixture.entries.List(ctx, repository.EntryListFilter{FeedID: &feedID, Limit: 10})
	require.NoError(t, err)
	require.Len(t, defaultList, 1)
	require.Equal(t, visible.ID, defaultList[0].ID)

	foldedList, err := fixture.entries.List(ctx, repository.EntryListFilter{FeedID: &feedID, Limit: 10, FoldedOnly: true})
	require.NoError(t, err)
	require.Len(t, foldedList, 1)
	require.Equal(t, folded.ID, foldedList[0].ID)
	require.True(t, foldedList[0].Folded)
	require.False(t, foldedList[0].Muted)
	require.True(t, foldedList[0].Read, "折叠语义同静音：入库即已读")
	require.NotNil(t, foldedList[0].FilterID)
	require.Equal(t, rule.ID, *foldedList[0].FilterID)

	defaultCount, err := fixture.entries.Count(ctx, repository.EntryListFilter{FeedID: &feedID})
	require.NoError(t, err)
	require.Equal(t, 1, defaultCount)
	foldedCount, err := fixture.entries.Count(ctx, repository.EntryListFilter{FeedID: &feedID, FoldedOnly: true})
	require.NoError(t, err)
	require.Equal(t, 1, foldedCount)

	// 撤销规则影响：folded 清零、filter_id 置空、退回未读
	reverted, err := fixture.service.Revert(ctx, rule.ID)
	require.NoError(t, err)
	require.EqualValues(t, 1, reverted)
	restored := fixture.reload(t, folded.ID)
	require.False(t, restored.Folded)
	require.False(t, restored.Muted)
	require.Nil(t, restored.FilterID)
	require.False(t, restored.Read)
	foldedCount, err = fixture.entries.Count(ctx, repository.EntryListFilter{FeedID: &feedID, FoldedOnly: true})
	require.NoError(t, err)
	require.Equal(t, 0, foldedCount)
}

// fold 与 mute/unmute/keepOnly 互斥：同一规则同时选会被校验拦下。
func TestFilterService_FoldConflictsRejected(t *testing.T) {
	fixture := newFilterFixture(t)
	ctx := context.Background()
	feed := fixture.seedFeed(t, "冲突测试源", "article")

	for name, actions := range map[string]model.FilterActions{
		"fold+mute":     {Fold: true, Mute: true},
		"fold+unmute":   {Fold: true, Unmute: true},
		"fold+keepOnly": {Fold: true, KeepOnly: true},
	} {
		_, err := fixture.service.Create(ctx, service.FilterWriteParams{
			Name:       name,
			ScopeType:  model.FilterScopeFeed,
			ScopeID:    &feed.ID,
			Conditions: []model.FilterCondition{{Field: model.FilterFieldTitle, Operator: model.FilterOpContains, Value: "x"}},
			Actions:    actions,
		})
		require.ErrorIs(t, err, service.ErrInvalidFilter, name)
	}
}
