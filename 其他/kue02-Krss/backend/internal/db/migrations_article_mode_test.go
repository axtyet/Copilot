package db_test

import (
	"database/sql"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/require"
	_ "modernc.org/sqlite"

	"krss/backend/internal/db"
)

// Migration 88：87 旧库升级时按 reader_mode 回填 article_mode（1→reader、0→rss、NULL 留空），
// 重复迁移幂等且不覆盖已经写好的三态值。
func TestMigrate_ArticleModeBackfillFromLegacyReaderMode(t *testing.T) {
	path := filepath.Join(t.TempDir(), "legacy-87.db")
	raw, err := sql.Open("sqlite", "file:"+path+"?_pragma=foreign_keys(1)")
	require.NoError(t, err)
	require.NoError(t, db.Migrate(raw))

	// 模拟 87 旧库：没有 article_mode 列，user_version=87，只有旧 reader_mode 列。
	_, err = raw.Exec(`ALTER TABLE feeds DROP COLUMN article_mode`)
	require.NoError(t, err)
	_, err = raw.Exec(`PRAGMA user_version = 87`)
	require.NoError(t, err)
	_, err = raw.Exec(`
		INSERT INTO feeds (id, title, url, reader_mode, created_at, updated_at) VALUES
			(1, 'reader', 'https://example.com/1', 1, 'now', 'now'),
			(2, 'rss', 'https://example.com/2', 0, 'now', 'now'),
			(3, 'follow-global', 'https://example.com/3', NULL, 'now', 'now')
	`)
	require.NoError(t, err)
	require.NoError(t, raw.Close())

	// 重新 db.Open 触发 87→88 迁移
	conn, err := db.Open(path)
	require.NoError(t, err)
	defer conn.Close()

	var version int
	require.NoError(t, conn.QueryRow(`PRAGMA user_version`).Scan(&version))
	require.Equal(t, db.SchemaVersion, version)

	mode := func(id int64) sql.NullString {
		var v sql.NullString
		require.NoError(t, conn.QueryRow(`SELECT article_mode FROM feeds WHERE id = ?`, id).Scan(&v))
		return v
	}
	require.True(t, mode(1).Valid)
	require.Equal(t, "reader", mode(1).String)
	require.True(t, mode(2).Valid)
	require.Equal(t, "rss", mode(2).String)
	require.False(t, mode(3).Valid, "旧列为 NULL 时继续跟随全局")

	// 幂等：迁移重复执行不覆盖已写入的 article_mode
	_, err = conn.Exec(`UPDATE feeds SET article_mode = 'site' WHERE id = 1`)
	require.NoError(t, err)
	require.NoError(t, db.Migrate(conn))
	require.Equal(t, "site", mode(1).String)
	require.Equal(t, "rss", mode(2).String)
	require.False(t, mode(3).Valid)
}
