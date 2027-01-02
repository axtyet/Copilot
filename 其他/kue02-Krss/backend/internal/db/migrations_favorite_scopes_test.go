package db_test

import (
	"database/sql"
	"testing"

	"krss/backend/internal/db"

	"github.com/stretchr/testify/require"
	_ "modernc.org/sqlite"
)

func TestMigrate_FavoriteScopeItemsAndLegacySeasonNormalization(t *testing.T) {
	database, err := sql.Open("sqlite", "file:favorites_scope_items_migration?mode=memory&cache=shared&_pragma=foreign_keys(1)")
	require.NoError(t, err)
	defer database.Close()
	require.NoError(t, db.Migrate(database))

	// 模拟 Migration 71 之前的旧数据：收藏夹内合集使用 4 段范围键与
	// <folderID>:season:<sid>:<aid> 条目 ID，且同一合集也已被「收藏的合集」采集过。
	_, err = database.Exec(`
		INSERT INTO favorite_scopes (id, scope_key, source, account_key, kind, external_key, folder, title, total, loaded, next_cursor, has_more, meta, created_at, updated_at) VALUES
			(1, 'ck|bilibili_season|season:100:301:66', 'bilibili', 'ck', 'bilibili_season', 'season:100:301:66', '收藏夹A', '合集', 1, 1, '2', 0, '{}', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z'),
			(2, 'ck|bilibili_season|season:66:301', 'bilibili', 'ck', 'bilibili_season', 'season:66:301', '合集', '合集', 1, 1, '2', 0, '{}', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z');
		INSERT INTO favorites (id, source, source_item_id, title, url, cover_url, summary, content, folder, kind, kind_source, saved_at, source_meta, scope_key, created_at, updated_at) VALUES
			(11, 'bilibili', '100:season:301:701', '合集视频', 'https://www.bilibili.com/video/BV701', '', '', '', '收藏夹A', 'video', 'auto', '2026-01-01T00:00:00Z', '{}', '', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z'),
			(12, 'bilibili', 'season:301:701', '合集视频', 'https://www.bilibili.com/video/BV701', '', '', '', '合集', 'video', 'auto', '2026-01-01T00:00:00Z', '{}', 'ck|bilibili_season|season:66:301', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z');
		INSERT INTO favorite_accounts (favorite_id, account_key, source, created_at) VALUES
			(11, 'ck', 'bilibili', '2026-01-01T00:00:00Z'),
			(12, 'ck', 'bilibili', '2026-01-01T00:00:00Z');
		INSERT INTO favorite_scope_items (favorite_id, scope_key, source, created_at) VALUES
			(11, 'ck|bilibili_season|season:100:301:66', 'bilibili', '2026-01-01T00:00:00Z'),
			(12, 'ck|bilibili_season|season:66:301', 'bilibili', '2026-01-01T00:00:00Z');
	`)
	require.NoError(t, err)

	require.NoError(t, db.Migrate(database))

	var scopeCount int
	require.NoError(t, database.QueryRow(`SELECT COUNT(*) FROM favorite_scopes WHERE kind = 'bilibili_season'`).Scan(&scopeCount))
	require.Equal(t, 1, scopeCount, "旧 4 段合集范围合并为规范范围，不保留重复 scope")

	var canonicalKey string
	require.NoError(t, database.QueryRow(`SELECT scope_key FROM favorite_scopes WHERE kind = 'bilibili_season'`).Scan(&canonicalKey))
	require.Equal(t, "ck|bilibili_season|season:66:301", canonicalKey)

	var favoriteCount int
	require.NoError(t, database.QueryRow(`SELECT COUNT(*) FROM favorites WHERE source = 'bilibilifavorites.bilibili'`).Scan(&favoriteCount))
	require.Equal(t, 1, favoriteCount, "旧合集条目 ID 合并到规范条目，不产生重复收藏")

	var itemID, itemScope string
	require.NoError(t, database.QueryRow(`SELECT source_item_id, scope_key FROM favorites WHERE source = 'bilibilifavorites.bilibili'`).Scan(&itemID, &itemScope))
	require.Equal(t, "season:301:701", itemID)
	require.Equal(t, canonicalKey, itemScope)

	var linkCount int
	require.NoError(t, database.QueryRow(`SELECT COUNT(*) FROM favorite_scope_items WHERE scope_key = ?`, canonicalKey).Scan(&linkCount))
	require.Equal(t, 1, linkCount)
	require.NoError(t, database.QueryRow(`SELECT COUNT(*) FROM favorite_scopes WHERE scope_key = 'ck|bilibili_season|season:100:301:66'`).Scan(&scopeCount))
	require.Zero(t, scopeCount)
}

func TestMigrate_LegacySeasonScopeRenamedInPlace(t *testing.T) {
	database, err := sql.Open("sqlite", "file:favorites_scope_rename_migration?mode=memory&cache=shared&_pragma=foreign_keys(1)")
	require.NoError(t, err)
	defer database.Close()
	require.NoError(t, db.Migrate(database))

	_, err = database.Exec(`
		INSERT INTO favorite_scopes (id, scope_key, source, account_key, kind, external_key, folder, title, total, loaded, next_cursor, has_more, meta, created_at, updated_at) VALUES
			(7, 'ck|bilibili_season|season:100:301:66', 'bilibili', 'ck', 'bilibili_season', 'season:100:301:66', '收藏夹A', '合集', 1, 1, '2', 0, '{}', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z');
		INSERT INTO favorites (id, source, source_item_id, title, url, cover_url, summary, content, folder, kind, kind_source, saved_at, source_meta, scope_key, created_at, updated_at) VALUES
			(21, 'bilibili', 'season:301:701', '合集视频', 'https://www.bilibili.com/video/BV701', '', '', '', '收藏夹A', 'video', 'auto', '2026-01-01T00:00:00Z', '{}', 'ck|bilibili_season|season:100:301:66', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z');
		INSERT INTO favorite_accounts (favorite_id, account_key, source, created_at) VALUES
			(21, 'ck', 'bilibili', '2026-01-01T00:00:00Z');
		INSERT INTO favorite_scope_items (favorite_id, scope_key, source, created_at) VALUES
			(21, 'ck|bilibili_season|season:100:301:66', 'bilibili', '2026-01-01T00:00:00Z');
	`)
	require.NoError(t, err)

	require.NoError(t, db.Migrate(database))

	var id int64
	var scopeKey, externalKey string
	require.NoError(t, database.QueryRow(`SELECT id, scope_key, external_key FROM favorite_scopes WHERE kind = 'bilibili_season'`).Scan(&id, &scopeKey, &externalKey))
	require.Equal(t, int64(7), id, "没有冲突范围时原地重命名，保留原范围记录")
	require.Equal(t, "ck|bilibili_season|season:66:301", scopeKey)
	require.Equal(t, "season:66:301", externalKey)

	var favScope string
	require.NoError(t, database.QueryRow(`SELECT scope_key FROM favorites WHERE id = 21`).Scan(&favScope))
	require.Equal(t, scopeKey, favScope)
	var oldLinks, newLinks int
	require.NoError(t, database.QueryRow(`SELECT COUNT(*) FROM favorite_scope_items WHERE scope_key = 'ck|bilibili_season|season:100:301:66'`).Scan(&oldLinks))
	require.NoError(t, database.QueryRow(`SELECT COUNT(*) FROM favorite_scope_items WHERE scope_key = ? AND favorite_id = 21`, scopeKey).Scan(&newLinks))
	require.Zero(t, oldLinks)
	require.Equal(t, 1, newLinks)
}
