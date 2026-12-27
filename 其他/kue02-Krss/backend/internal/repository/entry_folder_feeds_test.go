package repository_test

import (
	"context"
	"testing"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"

	"github.com/stretchr/testify/require"
)

// TestEntryRepository_ListFeedIDsByFolderSubtree 推荐视图按文件夹过滤时，要拿到整棵子树（含孙级）里的订阅。
func TestEntryRepository_ListFeedIDsByFolderSubtree(t *testing.T) {
	db := testutil.NewTestDB(t)
	repo := repository.NewEntryRepository(db)
	ctx := context.Background()

	root := testutil.SeedFolder(t, db, "Root", nil, "article")
	child := testutil.SeedFolder(t, db, "Child", &root, "article")
	grand := testutil.SeedFolder(t, db, "Grand", &child, "article")
	other := testutil.SeedFolder(t, db, "Other", nil, "article")

	feedRoot := testutil.SeedFeed(t, db, model.Feed{Title: "FR", URL: "fr", FolderID: &root})
	feedChild := testutil.SeedFeed(t, db, model.Feed{Title: "FC", URL: "fc", FolderID: &child})
	feedGrand := testutil.SeedFeed(t, db, model.Feed{Title: "FG", URL: "fg", FolderID: &grand})
	_ = testutil.SeedFeed(t, db, model.Feed{Title: "FO", URL: "fo", FolderID: &other})
	_ = testutil.SeedFeed(t, db, model.Feed{Title: "NoFolder", URL: "nf"})

	lister, ok := repo.(interface {
		ListFeedIDsByFolderSubtree(context.Context, int64) ([]int64, error)
	})
	require.True(t, ok, "具体仓储应实现文件夹子树订阅查询")
	ids, err := lister.ListFeedIDsByFolderSubtree(ctx, root)
	require.NoError(t, err)
	require.ElementsMatch(t, []int64{feedRoot, feedChild, feedGrand}, ids)
}
