package repository_test

import (
	"context"
	"testing"
	"time"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"

	"github.com/stretchr/testify/require"
)

// TestEntryRepository_RecommendedScopedBeforeLimit 全站候选被新订阅占满时，
// Scoped 查询要先按订阅/文件夹过滤再 LIMIT，目标订阅的较旧条目不能被截掉。
func TestEntryRepository_RecommendedScopedBeforeLimit(t *testing.T) {
	db := testutil.NewTestDB(t)
	baseRepo := repository.NewEntryRepository(db)
	repo := baseRepo.(interface {
		repository.EntryRepository
		ListRecommendedCandidatesScoped(ctx context.Context, since time.Time, limit int, feedID, folderID *int64) ([]repository.RecommendedCandidate, error)
		ListRecommendedAllScoped(ctx context.Context, since time.Time, limit int, feedID, folderID *int64) ([]repository.RecommendedCandidate, error)
	})
	ctx := context.Background()

	root := testutil.SeedFolder(t, db, "Root", nil, "article")
	child := testutil.SeedFolder(t, db, "Child", &root, "article")
	otherFolder := testutil.SeedFolder(t, db, "Other", nil, "article")
	target := testutil.SeedFeed(t, db, model.Feed{Title: "Target", URL: "target", FolderID: &child})
	noise := testutil.SeedFeed(t, db, model.Feed{Title: "Noise", URL: "noise", FolderID: &otherFolder})

	// 目标订阅先建（时间更旧），噪声订阅后建（时间更新，占满全站前 2 条）。
	for _, u := range []string{"t1", "t2", "t3"} {
		newFeedbackEntry(t, baseRepo, target, "target-"+u, "https://example.com/"+u)
	}
	for _, u := range []string{"n1", "n2"} {
		newFeedbackEntry(t, baseRepo, noise, "noise-"+u, "https://example.com/"+u)
	}

	now := time.Now()
	since := now.Add(-7 * 24 * time.Hour)

	global, err := baseRepo.ListRecommendedCandidates(ctx, since, 2)
	require.NoError(t, err)
	require.Len(t, global, 2)
	for _, cand := range global {
		require.Equal(t, noise, cand.Entry.FeedID, "全站前 2 条应被噪声订阅占满")
	}

	scoped, err := repo.ListRecommendedCandidatesScoped(ctx, since, 2, &target, nil)
	require.NoError(t, err)
	require.Len(t, scoped, 2)
	for _, cand := range scoped {
		require.Equal(t, target, cand.Entry.FeedID, "按订阅过滤应先于 LIMIT")
	}

	byFolder, err := repo.ListRecommendedCandidatesScoped(ctx, since, 10, nil, &root)
	require.NoError(t, err)
	require.Len(t, byFolder, 3)
	for _, cand := range byFolder {
		require.Equal(t, target, cand.Entry.FeedID, "文件夹子树过滤应包含子文件夹里的订阅")
	}

	// 全部档同样按范围先筛再 LIMIT；已读条目也在全部档里。
	readID := scoped[0].Entry.ID
	require.NoError(t, baseRepo.UpdateReadStatus(ctx, readID, true))
	allScoped, err := repo.ListRecommendedAllScoped(ctx, since, 10, &target, nil)
	require.NoError(t, err)
	require.Len(t, allScoped, 3)
	allGlobal, err := repo.ListRecommendedAll(ctx, since, 2)
	require.NoError(t, err)
	for _, cand := range allGlobal {
		require.Equal(t, noise, cand.Entry.FeedID)
	}
}

// TestEntryRepository_RecommendedCandidates_CarryFeedType 候选要带上订阅类型与标题，供推荐服务判断社媒豁免与「来自 XX」理由。
func TestEntryRepository_RecommendedCandidates_CarryFeedType(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEntryRepository(db)
	ctx := context.Background()

	articleFeed := testutil.SeedFeed(t, db, model.Feed{Title: "技术周刊", URL: "article-feed", Type: "article"})
	socialFeed := testutil.SeedFeed(t, db, model.Feed{Title: "社媒号", URL: "social-feed", Type: "social"})
	article := newFeedbackEntry(t, repo, articleFeed, "文章", "https://example.com/feedtype-article")
	social := newFeedbackEntry(t, repo, socialFeed, "社媒", "https://example.com/feedtype-social")

	since := time.Now().Add(-7 * 24 * time.Hour)
	candidates, err := repo.ListRecommendedCandidates(ctx, since, 500)
	require.NoError(t, err)
	byID := map[int64]repository.RecommendedCandidate{}
	for _, cand := range candidates {
		byID[cand.Entry.ID] = cand
	}
	require.Equal(t, "技术周刊", byID[article.ID].FeedTitle)
	require.Equal(t, "article", byID[article.ID].FeedType)
	require.Equal(t, "社媒号", byID[social.ID].FeedTitle)
	require.Equal(t, "social", byID[social.ID].FeedType)

	all, err := repo.ListRecommendedAll(ctx, since, 500)
	require.NoError(t, err)
	byID = map[int64]repository.RecommendedCandidate{}
	for _, cand := range all {
		byID[cand.Entry.ID] = cand
	}
	require.Equal(t, "social", byID[social.ID].FeedType)
}

// TestEntryRepository_GetFeedTypeByID 诊断打分补订阅类型用。
func TestEntryRepository_GetFeedTypeByID(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEntryRepository(db)
	lookup := repo.(interface {
		GetFeedTypeByID(ctx context.Context, feedID int64) (string, error)
	})
	ctx := context.Background()
	socialFeed := testutil.SeedFeed(t, db, model.Feed{Title: "社媒号", URL: "feedtype-lookup", Type: "social"})

	got, err := lookup.GetFeedTypeByID(ctx, socialFeed)
	require.NoError(t, err)
	require.Equal(t, "social", got)

	missing, err := lookup.GetFeedTypeByID(ctx, 999999999)
	require.NoError(t, err)
	require.Empty(t, missing)
}
