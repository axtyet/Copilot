package repository_test

import (
	"context"
	"testing"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"

	"github.com/stretchr/testify/require"
)

func TestAIEntryBriefRepository_SaveGetStatusAndDelete(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewAIEntryBriefRepository(db)
	ctx := context.Background()

	feedID := testutil.SeedFeed(t, db, model.Feed{Title: "F", URL: "u"})
	entryID := testutil.SeedEntry(t, db, model.Entry{FeedID: feedID})
	otherID := testutil.SeedEntry(t, db, model.Entry{FeedID: feedID})

	// 初始没有记录
	got, err := repo.Get(ctx, entryID, "zh-CN")
	require.NoError(t, err)
	require.Nil(t, got)

	// 生成中状态：brief 为空，状态与模型可读
	err = repo.UpsertStatus(ctx, entryID, "zh-CN", "translating", "", "我的中转", "m1")
	require.NoError(t, err)
	got, err = repo.Get(ctx, entryID, "zh-CN")
	require.NoError(t, err)
	require.NotNil(t, got)
	require.Equal(t, "translating", got.Status)
	require.Equal(t, "", got.Brief)
	require.Equal(t, "我的中转", got.Provider)
	require.Equal(t, "m1", got.Model)

	// Save 覆盖为 ready，清空 error
	err = repo.Save(ctx, entryID, "zh-CN", "推荐开源自托管 RSS 阅读器 FreshRSS：支持多账号与 Fever API。", "我的中转", "m1")
	require.NoError(t, err)
	got, err = repo.Get(ctx, entryID, "zh-CN")
	require.NoError(t, err)
	require.Equal(t, "ready", got.Status)
	require.Contains(t, got.Brief, "FreshRSS")
	require.Equal(t, "", got.Error)

	// UpsertStatus 不动已有 brief
	err = repo.UpsertStatus(ctx, entryID, "zh-CN", "failed", "boom", "p", "m")
	require.NoError(t, err)
	got, _ = repo.Get(ctx, entryID, "zh-CN")
	require.Equal(t, "failed", got.Status)
	require.Equal(t, "boom", got.Error)
	require.Contains(t, got.Brief, "FreshRSS")

	// 不同语言互相独立
	err = repo.Save(ctx, entryID, "en-US", "RSS reader recommendation", "p", "m")
	require.NoError(t, err)
	gotEN, err := repo.Get(ctx, entryID, "en-US")
	require.NoError(t, err)
	require.Equal(t, "RSS reader recommendation", gotEN.Brief)

	// 批量：去重、按语言过滤
	err = repo.Save(ctx, otherID, "zh-CN", "另一条", "p", "m")
	require.NoError(t, err)
	batch, err := repo.GetBatch(ctx, []int64{entryID, otherID, entryID}, "zh-CN")
	require.NoError(t, err)
	require.Len(t, batch, 2)
	require.Contains(t, batch[otherID].Brief, "另一条")
	batchEN, err := repo.GetBatch(ctx, []int64{entryID, otherID}, "en-US")
	require.NoError(t, err)
	require.Len(t, batchEN, 1)

	// DeleteByEntryID 清掉该条所有语言
	err = repo.DeleteByEntryID(ctx, entryID)
	require.NoError(t, err)
	got, _ = repo.Get(ctx, entryID, "zh-CN")
	require.Nil(t, got)
	got, _ = repo.Get(ctx, entryID, "en-US")
	require.Nil(t, got)
	// 其它条目不受影响
	got, _ = repo.Get(ctx, otherID, "zh-CN")
	require.NotNil(t, got)

	// DeleteAll
	count, err := repo.DeleteAll(ctx)
	require.NoError(t, err)
	require.Equal(t, int64(1), count)
}
