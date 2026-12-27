package db_test

import (
	"context"
	"github.com/kue02/krss/sdk/model"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/db"
	"krss/backend/internal/repository/testutil"
)

// 迁移 46 崩溃安全：列已存在但某历史行 search_text 仍为空（例如 ALTER 已提交、回填前崩溃），
// 再次运行迁移逻辑必须把它补上；且幂等，不会重复破坏已回填的值。
func TestMigrateAddSearchText_BackfillsExistingEmptyRows(t *testing.T) {
	database := testutil.NewTestDB(t)
	ctx := context.Background()

	feedID := testutil.SeedFeed(t, database, model.Feed{Title: "F", URL: "https://example.com/f"})
	title := "历史标题词"
	content := "历史正文词"
	id := testutil.SeedEntry(t, database, model.Entry{FeedID: feedID, Title: &title, Content: &content})

	// 模拟「列已存在，但历史行 search_text 为空」的中间状态
	_, err := database.ExecContext(ctx, `UPDATE entries SET search_text = '' WHERE id = ?`, id)
	require.NoError(t, err)

	var before string
	require.NoError(t, database.QueryRowContext(ctx,
		`SELECT search_text FROM entries WHERE id = ?`, id).Scan(&before))
	require.Equal(t, "", before)

	// 再跑一次迁移逻辑：列存在也要回填空值
	require.NoError(t, db.MigrateAddSearchText(database))

	var after string
	require.NoError(t, database.QueryRowContext(ctx,
		`SELECT search_text FROM entries WHERE id = ?`, id).Scan(&after))
	require.Contains(t, after, "历史标题词")
	require.Contains(t, after, "历史正文词")

	// 幂等：再跑一次不报错，值保持
	require.NoError(t, db.MigrateAddSearchText(database))
	var again string
	require.NoError(t, database.QueryRowContext(ctx,
		`SELECT search_text FROM entries WHERE id = ?`, id).Scan(&again))
	require.Equal(t, after, again)
}
