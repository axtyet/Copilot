package db_test

import (
	"database/sql"
	"testing"

	"krss/backend/internal/db"

	"github.com/stretchr/testify/require"
	_ "modernc.org/sqlite"
)

// 迁移 47：feeds 增加 quality_auto_score 列（订阅级三态覆盖，issue #12 阶段三 A）。
func TestMigrate_FeedsQualityAutoScoreColumn(t *testing.T) {
	database, err := sql.Open("sqlite", "file:qualityautoscore?mode=memory&cache=shared&_pragma=foreign_keys(1)")
	require.NoError(t, err)
	defer database.Close()

	require.NoError(t, db.Migrate(database))

	rows, err := database.Query(`PRAGMA table_info(feeds)`)
	require.NoError(t, err)
	defer rows.Close()

	found := false
	for rows.Next() {
		var (
			cid       int
			name      string
			ctype     string
			notnull   int
			dfltValue sql.NullString
			pk        int
		)
		require.NoError(t, rows.Scan(&cid, &name, &ctype, &notnull, &dfltValue, &pk))
		if name == "quality_auto_score" {
			found = true
			require.Equal(t, "INTEGER", ctype)
			require.Equal(t, 0, notnull, "quality_auto_score 必须允许 NULL")
		}
	}
	require.NoError(t, rows.Err())
	require.True(t, found, "feeds 表应包含 quality_auto_score 列")
}
