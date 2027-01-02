package db_test

import (
	"encoding/json"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/db"
)

// r18GuardPluginID 与迁移 94 写入 plugin_data 使用的插件 id（r18guard 官方插件接管 R18 装饰）。
const r18GuardPluginID = "r18guard"

// TestMigrate_R18MarkedToPlugin 迁移 94：老库里 is_r18=1 的订阅 id 按升序写入
// plugin_data(plugin_id='r18guard', collection='feeds', entry_id=0, key='marked')。
func TestMigrate_R18MarkedToPlugin(t *testing.T) {
	conn, err := db.Open(":memory:")
	require.NoError(t, err)
	t.Cleanup(func() { conn.Close() })

	// 模拟「升级前的老库」：清掉 93 的 marker，再造两条 is_r18=1 的订阅（乱序插入）。
	_, err = conn.Exec(`DELETE FROM settings WHERE key = 'migration.r18_marked_to_r18guard'`)
	require.NoError(t, err)
	_, err = conn.Exec(`INSERT INTO feeds (id, title, url, created_at, updated_at, is_r18) VALUES
		(11, 'A', 'https://a.example/rss', '2026-01-01', '2026-01-01', 1),
		(7, 'B', 'https://b.example/rss', '2026-01-01', '2026-01-01', 1),
		(9, 'C', 'https://c.example/rss', '2026-01-01', '2026-01-01', 0)`)
	require.NoError(t, err)

	require.NoError(t, db.Migrate(conn))

	var value string
	var updatedAt int64
	require.NoError(t, conn.QueryRow(
		`SELECT value, updated_at FROM plugin_data WHERE plugin_id = ? AND collection = 'feeds' AND entry_id = 0 AND key = 'marked'`,
		r18GuardPluginID,
	).Scan(&value, &updatedAt))

	var ids []string
	require.NoError(t, json.Unmarshal([]byte(value), &ids))
	require.Equal(t, []string{"7", "11"}, ids, "id 按升序写入；未标记的 9 不进列表")
	require.Greater(t, updatedAt, int64(0))

	// marker 已落下。
	var marker int
	require.NoError(t, conn.QueryRow(
		`SELECT COUNT(*) FROM settings WHERE key = 'migration.r18_marked_to_r18guard'`,
	).Scan(&marker))
	require.Equal(t, 1, marker)
}

// TestMigrate_R18MarkedToPlugin_IdempotentDoesNotOverwrite marker 防重跑；
// 即使插件后来自己改过这行数据，重复迁移也不覆盖。
func TestMigrate_R18MarkedToPlugin_IdempotentDoesNotOverwrite(t *testing.T) {
	conn, err := db.Open(":memory:")
	require.NoError(t, err)
	t.Cleanup(func() { conn.Close() })

	_, err = conn.Exec(`DELETE FROM settings WHERE key = 'migration.r18_marked_to_r18guard'`)
	require.NoError(t, err)
	_, err = conn.Exec(`INSERT INTO feeds (id, title, url, created_at, updated_at, is_r18) VALUES
		(11, 'A', 'https://a.example/rss', '2026-01-01', '2026-01-01', 1)`)
	require.NoError(t, err)
	require.NoError(t, db.Migrate(conn))

	// 插件后来改写了这条数据（插件删除了该标记）。
	_, err = conn.Exec(
		`INSERT INTO plugin_data (plugin_id, collection, entry_id, key, value, updated_at)
		 VALUES (?, 'feeds', 0, 'marked', '[]', 1700000000)
		 ON CONFLICT(plugin_id, collection, entry_id, key) DO UPDATE SET value = '[]', updated_at = 1700000000`,
		r18GuardPluginID)
	require.NoError(t, err)

	// 重复跑迁移：marker 命中，已存在的插件数据行不许被覆盖。
	require.NoError(t, db.Migrate(conn))

	var value string
	var updatedAt int64
	require.NoError(t, conn.QueryRow(
		`SELECT value, updated_at FROM plugin_data WHERE plugin_id = ? AND collection = 'feeds' AND entry_id = 0 AND key = 'marked'`,
		r18GuardPluginID,
	).Scan(&value, &updatedAt))
	require.Equal(t, "[]", value)
	require.Equal(t, int64(1700000000), updatedAt, "插件改写后的值不被迁移覆盖")
}

// TestMigrate_R18MarkedToPlugin_NoLegacyRows 新库没有任何 is_r18=1 的订阅：
// 不落 r18guard 的 plugin_data 行，marker 正常落下。
func TestMigrate_R18MarkedToPlugin_NoLegacyRows(t *testing.T) {
	conn, err := db.Open(":memory:")
	require.NoError(t, err)
	t.Cleanup(func() { conn.Close() })

	var count int
	require.NoError(t, conn.QueryRow(
		`SELECT COUNT(*) FROM plugin_data WHERE plugin_id = ?`,
		r18GuardPluginID,
	).Scan(&count))
	require.Zero(t, count)

	var marker int
	require.NoError(t, conn.QueryRow(
		`SELECT COUNT(*) FROM settings WHERE key = 'migration.r18_marked_to_r18guard'`,
	).Scan(&marker))
	require.Equal(t, 1, marker)
}
