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
