package db_test

import (
	"database/sql"
	"encoding/json"
	"testing"

	"krss/backend/internal/db"

	"github.com/stretchr/testify/require"
	_ "modernc.org/sqlite"
)

// 迁移 42：老用户已经存过 appearance.content_types（不含 video），升级后要补上 video，
// 让「视频视图」能进侧栏；且只能补一次——用户之后自己关掉不会被再次打开。
func TestMigrate_AppearanceAddVideo(t *testing.T) {
	database, err := sql.Open("sqlite", "file:appearancevideo?mode=memory&cache=shared&_pragma=foreign_keys(1)")
	require.NoError(t, err)
	defer database.Close()

	_, err = database.Exec(`
		CREATE TABLE settings (key TEXT PRIMARY KEY, value TEXT NOT NULL, updated_at TEXT NOT NULL);
	`)
	require.NoError(t, err)
	_, err = database.Exec(
		`INSERT INTO settings (key, value, updated_at) VALUES ('appearance.content_types', ?, '2025-01-01T00:00:00Z')`,
		`["article","picture","social","notification"]`,
	)
	require.NoError(t, err)

	require.NoError(t, db.Migrate(database))

	readTypes := func() []string {
		var raw string
		require.NoError(t, database.QueryRow(
			`SELECT value FROM settings WHERE key = 'appearance.content_types'`,
		).Scan(&raw))
		var list []string
		require.NoError(t, json.Unmarshal([]byte(raw), &list))
		return list
	}

	// 42 补 video、63 补 favorites、68 末尾补 podcast、69 最前补 recommended、93 在 favorites 前补 allview（各自只跑一次）。
	require.Equal(t, []string{"recommended", "article", "picture", "social", "video", "notification", "allview", "favorites", "podcast"}, readTypes())

	// 用户把视频关掉，再次启动（迁移已记录）不能被重新加回来。
	_, err = database.Exec(
		`UPDATE settings SET value = ? WHERE key = 'appearance.content_types'`,
		`["article","picture","social","notification"]`,
	)
	require.NoError(t, err)
	require.NoError(t, db.Migrate(database))
	require.Equal(t, []string{"article", "picture", "social", "notification"}, readTypes())
}
