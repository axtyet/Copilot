package db_test

import (
	"database/sql"
	"encoding/json"
	"testing"

	"krss/backend/internal/db"

	"github.com/stretchr/testify/require"
	_ "modernc.org/sqlite"
)

func TestMigrate_FavoriteAccountsCoverAndAppearance(t *testing.T) {
	database, err := sql.Open("sqlite", "file:favorites_migration?mode=memory&cache=shared&_pragma=foreign_keys(1)")
	require.NoError(t, err)
	defer database.Close()
	require.NoError(t, db.Migrate(database))

	// 模拟升级前就存在的收藏 + 站点多账号设置，并清掉账号回填/外观标记模拟老库首次升级。
	_, err = database.Exec(`
		DELETE FROM settings WHERE key IN ('migration.favorite_accounts_backfill', 'migration.appearance_add_favorites');
		INSERT INTO settings (key, value, updated_at) VALUES
			('site.bilibili.cookies', '[{"id":"ck_first","cookie":"SESSDATA=a"},{"id":"ck_second","cookie":"SESSDATA=b"}]', '2026-01-01T00:00:00Z'),
			('appearance.content_types', '["article","social"]', '2026-01-01T00:00:00Z');
		INSERT INTO favorites (id, source, source_item_id, title, url, cover_url, summary, content, folder, kind, kind_source, saved_at, source_meta, created_at, updated_at)
		VALUES (101, 'bilibili', 'fav-1', '带图收藏', 'https://example.com/1', '', '', '<p>正文</p><img src="//pic.example.com/cover.jpg">', '', 'video', 'auto', '2026-01-01T00:00:00Z', '{}', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z'),
		       (103, 'bilibili', 'fav-2', '旧音乐标注', 'https://www.bilibili.com/audio/au1', '', '', '', '', 'music', 'manual', '2026-01-01T00:00:00Z', '{}', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z');
	`)
	require.NoError(t, err)

	require.NoError(t, db.Migrate(database))

	// 1) 老收藏回填到该来源第一个账号名下
	var accountKey string
	require.NoError(t, database.QueryRow(`SELECT account_key FROM favorite_accounts WHERE favorite_id = 101`).Scan(&accountKey))
	require.Equal(t, "ck_first", accountKey)

	// 2) 空封面从正文首图回填，并把 // 协议补全、http 升级为 https
	var cover string
	require.NoError(t, database.QueryRow(`SELECT cover_url FROM favorites WHERE id = 101`).Scan(&cover))
	require.Equal(t, "https://pic.example.com/cover.jpg", cover)

	// 2.5) 旧「音乐」形态迁移为「播客」，手动标注来源保持不变
	var migratedKind, migratedSource string
	require.NoError(t, database.QueryRow(`SELECT kind, kind_source FROM favorites WHERE id = 103`).Scan(&migratedKind, &migratedSource))
	require.Equal(t, "podcast", migratedKind)
	require.Equal(t, "manual", migratedSource)

	// 3) 外观分类视图一次性补上 favorites；用户之后隐藏收藏不会被再次加回
	readTypes := func() []string {
		var raw string
		require.NoError(t, database.QueryRow(`SELECT value FROM settings WHERE key = 'appearance.content_types'`).Scan(&raw))
		var list []string
		require.NoError(t, json.Unmarshal([]byte(raw), &list))
		return list
	}
	require.Equal(t, []string{"article", "social", "favorites"}, readTypes())

	_, err = database.Exec(`UPDATE settings SET value = '["article","social"]' WHERE key = 'appearance.content_types'`)
	require.NoError(t, err)
	require.NoError(t, db.Migrate(database))
	require.Equal(t, []string{"article", "social"}, readTypes())
}

func TestMigrate_FavoriteAccountBackfillSkipsWhenNoAccount(t *testing.T) {
	database, err := sql.Open("sqlite", "file:favorites_migration_no_account?mode=memory&cache=shared&_pragma=foreign_keys(1)")
	require.NoError(t, err)
	defer database.Close()
	require.NoError(t, db.Migrate(database))

	_, err = database.Exec(`
		DELETE FROM settings WHERE key = 'migration.favorite_accounts_backfill';
		INSERT INTO favorites (id, source, source_item_id, title, url, cover_url, summary, content, folder, kind, kind_source, saved_at, source_meta, created_at, updated_at)
		VALUES (102, 'x', 'x-1', 'X 收藏', 'https://x.com/a/status/1', '', '', '', '', 'other', 'auto', '2026-01-01T00:00:00Z', '{}', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z');
	`)
	require.NoError(t, err)
	require.NoError(t, db.Migrate(database))

	var count int
	require.NoError(t, database.QueryRow(`SELECT COUNT(*) FROM favorite_accounts WHERE favorite_id = 102`).Scan(&count))
	require.Zero(t, count)
}
