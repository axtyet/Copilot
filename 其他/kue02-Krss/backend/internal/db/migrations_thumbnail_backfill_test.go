package db_test

import (
	"database/sql"
	"testing"

	"krss/backend/internal/db"

	"github.com/stretchr/testify/require"
	_ "modernc.org/sqlite"
)

// TestMigrate_EntryThumbnailBackfill 迁移 73：缩略图为空、正文含 <img> 的老条目按正文首图回填；
// 已有缩略图不覆盖；非法地址（data: URI）跳过；重复执行幂等。
func TestMigrate_EntryThumbnailBackfill(t *testing.T) {
	database, err := sql.Open("sqlite", "file:entriesthumbnailbackfill?mode=memory&cache=shared&_pragma=foreign_keys(1)")
	require.NoError(t, err)
	defer database.Close()
	require.NoError(t, db.Migrate(database))

	_, err = database.Exec(`INSERT INTO feeds (id, title, url, type, created_at, updated_at) VALUES (1, 'f', 'https://example.com/feed', 'article', ?, ?)`,
		"2026-12-26T00:00:00Z", "2026-12-26T00:00:00Z")
	require.NoError(t, err)

	_, err = database.Exec(`
		INSERT INTO entries (id, feed_id, hash, title, url, content, thumbnail_url, created_at, updated_at) VALUES
			(1, 1, 'h1', 't1', 'https://example.com/post-1', '<p><img src="//pic.example.com/a.jpg?x=1&amp;y=2"></p>', NULL, '2026-12-26T00:00:00Z', '2026-12-26T00:00:00Z'),
			(2, 1, 'h2', 't2', 'https://example.com/post-2', '<img src="data:image/png;base64,zzz">', '', '2026-12-26T00:00:00Z', '2026-12-26T00:00:00Z'),
			(3, 1, 'h3', 't3', 'https://example.com/post-3', '<img src="//pic.example.com/c.jpg">', 'https://existing.example.com/keep.jpg', '2026-12-26T00:00:00Z', '2026-12-26T00:00:00Z'),
			(4, 1, 'h4', 't4', 'https://example.net/post-4', '<img src="/rel/d.jpg">', NULL, '2026-12-26T00:00:00Z', '2026-12-26T00:00:00Z'),
			(5, 1, 'h5', 't5', 'https://example.com/post-5', '纯文字，无图', NULL, '2026-12-26T00:00:00Z', '2026-12-26T00:00:00Z')
	`)
	require.NoError(t, err)

	// 第一次迁移即完成回填
	require.NoError(t, db.Migrate(database))

	thumb := func(id int64) sql.NullString {
		var v sql.NullString
		require.NoError(t, database.QueryRow(`SELECT thumbnail_url FROM entries WHERE id = ?`, id).Scan(&v))
		return v
	}

	// 协议相对补全 https:，&amp; 实体解码
	require.Equal(t, "https://pic.example.com/a.jpg?x=1&y=2", thumb(1).String)

	// data: URI 跳过，保持空（空串或 NULL 都算空）
	require.Empty(t, thumb(2).String)

	// 已有缩略图不被覆盖
	require.Equal(t, "https://existing.example.com/keep.jpg", thumb(3).String)

	// 相对路径按条目链接解析为绝对地址
	require.Equal(t, "https://example.net/rel/d.jpg", thumb(4).String)

	// 正文无图保持空
	require.False(t, thumb(5).Valid)

	// 重复执行幂等：已有值不变、空值仍为空
	require.NoError(t, db.Migrate(database))
	require.Equal(t, "https://pic.example.com/a.jpg?x=1&y=2", thumb(1).String)
	require.Equal(t, "https://existing.example.com/keep.jpg", thumb(3).String)
	require.Equal(t, "https://example.net/rel/d.jpg", thumb(4).String)
	require.Empty(t, thumb(2).String)
	require.False(t, thumb(5).Valid)
}
