package repository_test

import (
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"testing"
	"time"

	"github.com/kue02/krss/sdk/model"
	"github.com/stretchr/testify/require"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
)

func seedEmbeddingEntry(t *testing.T, db *sql.DB, feedID int64, url, title string, publishedAt *time.Time) int64 {
	t.Helper()
	entryRepo := repository.NewEntryRepository(db)
	sum := sha256.Sum256([]byte(url))
	hash := hex.EncodeToString(sum[:])
	entry := model.Entry{
		FeedID:      feedID,
		Title:       &title,
		URL:         &url,
		Hash:        hash,
		PublishedAt: publishedAt,
	}
	require.NoError(t, entryRepo.CreateOrUpdate(context.Background(), entry))
	ids, err := entryRepo.GetIDsByHashes(context.Background(), feedID, []string{hash})
	require.NoError(t, err)
	require.NotZero(t, ids[hash])
	return ids[hash]
}

func TestEmbeddingRepository_VecTableLifecycleSaveSearchUpdate(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEmbeddingRepository(db)
	ctx := context.Background()

	// 初始没有向量表。
	dim, err := repo.VecTableDim(ctx)
	require.NoError(t, err)
	require.Zero(t, dim)

	feed1 := testutil.SeedFeed(t, db, model.Feed{Title: "Feed 1", URL: "https://e1.example/feed"})
	feed2 := testutil.SeedFeed(t, db, model.Feed{Title: "Feed 2", URL: "https://e2.example/feed"})
	pub1 := time.Now().Add(-time.Hour).UTC().Truncate(time.Second)
	pub2 := time.Now().Add(-30 * time.Minute).UTC().Truncate(time.Second)
	pub3 := time.Now().UTC().Truncate(time.Second)
	e1 := seedEmbeddingEntry(t, db, feed1, "https://e1.example/1", "猫粮怎么选", &pub1)
	e2 := seedEmbeddingEntry(t, db, feed1, "https://e1.example/2", "猫咪罐头测评", &pub2)
	e3 := seedEmbeddingEntry(t, db, feed2, "https://e2.example/3", "Go 语言并发编程", &pub3)

	require.Error(t, repo.CreateVecTable(ctx, 0), "dim<=0 should be rejected")
	require.NoError(t, repo.CreateVecTable(ctx, 4))
	dim, err = repo.VecTableDim(ctx)
	require.NoError(t, err)
	require.Equal(t, 4, dim)

	// 维度不匹配的写入直接拒绝。
	require.Error(t, repo.SaveVector(ctx, repository.EmbeddingRecord{EntryID: e1, Model: "m1", Dim: 4, ContentHash: "h1", Status: "ok"}, []float32{1, 0}, feed1, pub1.Unix()))

	require.NoError(t, repo.SaveVector(ctx, repository.EmbeddingRecord{EntryID: e1, Model: "m1", Dim: 4, ContentHash: "h1", Status: "ok"}, []float32{1, 0, 0, 0}, feed1, pub1.Unix()))
	require.NoError(t, repo.SaveVector(ctx, repository.EmbeddingRecord{EntryID: e2, Model: "m1", Dim: 4, ContentHash: "h2", Status: "ok"}, []float32{0.9, 0.1, 0, 0}, feed1, pub2.Unix()))
	require.NoError(t, repo.SaveVector(ctx, repository.EmbeddingRecord{EntryID: e3, Model: "m1", Dim: 4, ContentHash: "h3", Status: "ok"}, []float32{0, 1, 0, 0}, feed2, pub3.Unix()))

	vec, err := repo.GetVector(ctx, e1)
	require.NoError(t, err)
	require.Len(t, vec, 4)
	require.InDelta(t, 1.0, vec[0], 1e-6)

	rec, err := repo.Get(ctx, e1)
	require.NoError(t, err)
	require.NotNil(t, rec)
	require.Equal(t, "m1", rec.Model)
	require.Equal(t, 4, rec.Dim)
	require.Equal(t, "h1", rec.ContentHash)
	require.Equal(t, "ok", rec.Status)

	// 全量 KNN：k=2 应该先命中 e1（距离≈0）再 e2。
	matches, err := repo.Search(ctx, []float32{1, 0, 0, 0}, 2, nil, nil)
	require.NoError(t, err)
	require.Len(t, matches, 2)
	require.Equal(t, e1, matches[0].EntryID)
	require.Less(t, matches[0].Distance, 0.001)
	require.Equal(t, e2, matches[1].EntryID)
	require.GreaterOrEqual(t, matches[1].Distance, matches[0].Distance)

	// metadata 过滤下推：feed_id。
	feed2ID := feed2
	matches, err = repo.Search(ctx, []float32{0, 1, 0, 0}, 5, &feed2ID, nil)
	require.NoError(t, err)
	require.Len(t, matches, 1)
	require.Equal(t, e3, matches[0].EntryID)

	// metadata 范围过滤：published_at >= pub3-1s 只剩 e2（30 分钟前？不，e3 与 e2 都晚于 pub1+...）。
	after := pub2.Unix()
	matches, err = repo.Search(ctx, []float32{1, 0, 0, 0}, 5, nil, &after)
	require.NoError(t, err)
	require.Len(t, matches, 2)
	for _, m := range matches {
		require.NotEqual(t, e1, m.EntryID)
	}

	// 重算：vec0 不支持 INSERT OR REPLACE，重复保存必须走 UPDATE 成功。
	require.NotPanics(t, func() {
		err = repo.SaveVector(ctx, repository.EmbeddingRecord{EntryID: e1, Model: "m1", Dim: 4, ContentHash: "h1-new", Status: "ok"}, []float32{0, 0, 1, 0}, feed1, pub1.Unix())
	})
	require.NoError(t, err)
	vec, err = repo.GetVector(ctx, e1)
	require.NoError(t, err)
	require.InDelta(t, 1.0, vec[2], 1e-6)
	rec, err = repo.Get(ctx, e1)
	require.NoError(t, err)
	require.Equal(t, "h1-new", rec.ContentHash)

	counts, err := repo.Counts(ctx)
	require.NoError(t, err)
	require.Equal(t, 3, counts.Embedded)
	require.Zero(t, counts.Failed)

	// DeleteVector 同时清元数据与向量。
	require.NoError(t, repo.DeleteVector(ctx, e2))
	rec, err = repo.Get(ctx, e2)
	require.NoError(t, err)
	require.Nil(t, rec)
	vec, err = repo.GetVector(ctx, e2)
	require.NoError(t, err)
	require.Nil(t, vec)
	counts, err = repo.Counts(ctx)
	require.NoError(t, err)
	require.Equal(t, 2, counts.Embedded)

	// Drop + 重建不同维度。
	require.NoError(t, repo.DropVecTable(ctx))
	dim, err = repo.VecTableDim(ctx)
	require.NoError(t, err)
	require.Zero(t, dim)
	require.NoError(t, repo.CreateVecTable(ctx, 3))
	dim, err = repo.VecTableDim(ctx)
	require.NoError(t, err)
	require.Equal(t, 3, dim)
}

func TestEmbeddingRepository_FailedSkippedCountsAndLists(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEmbeddingRepository(db)
	ctx := context.Background()
	require.NoError(t, repo.CreateVecTable(ctx, 3))

	feed := testutil.SeedFeed(t, db, model.Feed{Title: "Feed", URL: "https://e.example/feed"})
	now := time.Now().UTC()
	e1 := seedEmbeddingEntry(t, db, feed, "https://e.example/1", "一", &now)
	e2 := seedEmbeddingEntry(t, db, feed, "https://e.example/2", "二", &now)
	e3 := seedEmbeddingEntry(t, db, feed, "https://e.example/3", "三", &now)

	// e1 失败、e2 跳过；都不算 ok。
	require.NoError(t, repo.MarkFailed(ctx, e1, "m1", 0, "h1", "上游 429"))
	require.NoError(t, repo.MarkSkipped(ctx, e2, "m1", "h2"))
	counts, err := repo.Counts(ctx)
	require.NoError(t, err)
	require.Zero(t, counts.Embedded)
	require.Equal(t, 1, counts.Failed)
	require.Equal(t, "上游 429", counts.LastError)
	require.NotNil(t, counts.LastErrorAt)

	rec, err := repo.Get(ctx, e2)
	require.NoError(t, err)
	require.NotNil(t, rec)
	require.Equal(t, "skipped", rec.Status)

	// e3 成功后再 MarkFailed：保留已有 ok 记录与向量（旧内容仍可检索）。
	require.NoError(t, repo.SaveVector(ctx, repository.EmbeddingRecord{EntryID: e3, Model: "m1", Dim: 3, ContentHash: "h3", Status: "ok"}, []float32{1, 0, 0}, feed, now.Unix()))
	require.NoError(t, repo.MarkFailed(ctx, e3, "m1", 3, "h3-new", "临时失败"))
	counts, err = repo.Counts(ctx)
	require.NoError(t, err)
	require.Equal(t, 1, counts.Embedded)
	require.Equal(t, 1, counts.Failed)
	rec, err = repo.Get(ctx, e3)
	require.NoError(t, err)
	require.Equal(t, "ok", rec.Status)
	require.Equal(t, "h3", rec.ContentHash)

	// ListMissing：e1（failed 但 model 一致）不算缺；e2（skipped）不算缺；指定别的模型才命中。
	ids, err := repo.ListMissingEntryIDs(ctx, "m1", time.Time{}, 10)
	require.NoError(t, err)
	require.Empty(t, ids)
	ids, err = repo.ListMissingEntryIDs(ctx, "m2", time.Time{}, 10)
	require.NoError(t, err)
	require.ElementsMatch(t, []int64{e1, e2, e3}, ids)

	// ListFailedEntryIDs 只列失败。
	failed, err := repo.ListFailedEntryIDs(ctx, time.Time{}, 10)
	require.NoError(t, err)
	require.Equal(t, []int64{e1}, failed)

	// Scope 列表按发布时间倒序 + 范围过滤。
	old := now.AddDate(0, 0, -120)
	eOld := seedEmbeddingEntry(t, db, feed, "https://e.example/old", "旧条目", &old)
	ids, err = repo.ListScopeEntryIDs(ctx, now.AddDate(0, 0, -90), 10)
	require.NoError(t, err)
	require.NotContains(t, ids, eOld)
	require.Len(t, ids, 3)

	// DeleteAllVectors 清空元数据（vec_entries 由调用方 Drop/重建）。
	require.NoError(t, repo.DeleteAllVectors(ctx))
	rec, err = repo.Get(ctx, e1)
	require.NoError(t, err)
	require.Nil(t, rec)
}

func TestEmbeddingRepository_ScopeStarredAndStaleCleanup(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEmbeddingRepository(db)
	ctx := context.Background()
	now := time.Now().UTC()

	feed := testutil.SeedFeed(t, db, model.Feed{Title: "Scope Feed", URL: "https://scope.example/feed"})
	old := now.AddDate(0, 0, -120)
	recent := now.Add(-time.Hour)
	eOld := seedEmbeddingEntry(t, db, feed, "https://scope.example/old", "旧文章", &old)
	eOldStarred := seedEmbeddingEntry(t, db, feed, "https://scope.example/old-starred", "星标旧文章", &old)
	eRecent := seedEmbeddingEntry(t, db, feed, "https://scope.example/recent", "新文章", &recent)
	_, err := db.ExecContext(ctx, `UPDATE entries SET starred = 1 WHERE id = ?`, eOldStarred)
	require.NoError(t, err)

	// 范围 = 时间窗内 或 starred：普通老条目不进范围，星标老条目保留。
	scope, err := repo.ListScopeEntryIDs(ctx, now.AddDate(0, 0, -90), 10)
	require.NoError(t, err)
	require.NotContains(t, scope, eOld)
	require.Contains(t, scope, eOldStarred)
	require.Contains(t, scope, eRecent)

	missing, err := repo.ListMissingEntryIDs(ctx, "m1", now.AddDate(0, 0, -90), 10)
	require.NoError(t, err)
	require.NotContains(t, missing, eOld)
	require.Contains(t, missing, eOldStarred)

	require.NoError(t, repo.CreateVecTable(ctx, 2))
	for _, id := range []int64{eOld, eOldStarred, eRecent} {
		require.NoError(t, repo.SaveVector(ctx, repository.EmbeddingRecord{EntryID: id, Model: "m1", Dim: 2, ContentHash: "h", Status: "ok"}, []float32{1, 0}, feed, old.Unix()))
	}
	// 普通老条目在范围外 → 应清理；星标老条目豁免；新条目正常。
	stale, err := repo.ListStaleVectorEntryIDs(ctx, now.AddDate(0, 0, -90))
	require.NoError(t, err)
	require.Contains(t, stale, eOld)
	require.NotContains(t, stale, eOldStarred)
	require.NotContains(t, stale, eRecent)

	// 星标取消后即出范围；硬删条目后留下孤儿向量也应被识别。
	_, err = db.ExecContext(ctx, `UPDATE entries SET starred = 0 WHERE id = ?`, eOldStarred)
	require.NoError(t, err)
	stale, err = repo.ListStaleVectorEntryIDs(ctx, now.AddDate(0, 0, -90))
	require.NoError(t, err)
	require.Contains(t, stale, eOldStarred)

	// 已 ok 条目轮转核对列表（从 afterID 之后升序取）。
	verified, err := repo.ListVerifiedEntryIDs(ctx, "m1", 0, 10)
	require.NoError(t, err)
	require.ElementsMatch(t, []int64{eOld, eOldStarred, eRecent}, verified)
	verified, err = repo.ListVerifiedEntryIDs(ctx, "m1", verified[0], 10)
	require.NoError(t, err)
	require.Len(t, verified, 2)

	_, err = db.ExecContext(ctx, `DELETE FROM entries WHERE id = ?`, eRecent)
	require.NoError(t, err)
	stale, err = repo.ListStaleVectorEntryIDs(ctx, time.Time{})
	require.NoError(t, err)
	require.Contains(t, stale, eRecent)
}

func TestEmbeddingRepository_ListEvictableEntryIDsOrdersOldestNonStarred(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEmbeddingRepository(db)
	ctx := context.Background()
	now := time.Now().UTC()

	feed := testutil.SeedFeed(t, db, model.Feed{Title: "Evict Feed", URL: "https://evict.example/feed"})
	old := now.AddDate(0, 0, -30)
	mid := now.AddDate(0, 0, -10)
	recent := now.Add(-time.Hour)
	eOld := seedEmbeddingEntry(t, db, feed, "https://evict.example/old", "旧", &old)
	eMid := seedEmbeddingEntry(t, db, feed, "https://evict.example/mid", "中", &mid)
	eRecent := seedEmbeddingEntry(t, db, feed, "https://evict.example/recent", "新", &recent)
	eOldStarred := seedEmbeddingEntry(t, db, feed, "https://evict.example/old-starred", "旧星标", &old)
	_, err := db.ExecContext(ctx, `UPDATE entries SET starred = 1 WHERE id = ?`, eOldStarred)
	require.NoError(t, err)

	require.NoError(t, repo.CreateVecTable(ctx, 2))
	for _, id := range []int64{eOld, eMid, eRecent, eOldStarred} {
		require.NoError(t, repo.SaveVector(ctx, repository.EmbeddingRecord{EntryID: id, Model: "m1", Dim: 2, ContentHash: "h", Status: "ok"}, []float32{1, 0}, feed, old.Unix()))
	}
	// 只淘汰非星标，按发布时间 / 创建时间从旧到新。
	evict, err := repo.ListEvictableEntryIDs(ctx, 2)
	require.NoError(t, err)
	require.Equal(t, []int64{eOld, eMid}, evict)
	evict, err = repo.ListEvictableEntryIDs(ctx, 10)
	require.NoError(t, err)
	require.Equal(t, []int64{eOld, eMid, eRecent}, evict, "星标不进入淘汰候选")
}
