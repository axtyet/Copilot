package db_test

import (
	"database/sql"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/db"
)

// 迁移 81：同步源四张表与关键约束（映射随 feed/entry 级联删除，feed_id/entry_id 全局唯一映射）。
func TestMigrate_SyncSourceTables(t *testing.T) {
	conn, err := db.Open(":memory:")
	require.NoError(t, err)
	t.Cleanup(func() { conn.Close() })

	for _, table := range []string{"plugin_sync_state", "plugin_sync_feeds", "plugin_sync_entries", "plugin_sync_outbox", "plugin_sync_detached_feeds"} {
		var name string
		require.NoError(t, conn.QueryRow(`SELECT name FROM sqlite_master WHERE type = 'table' AND name = ?`, table).Scan(&name))
		require.Equal(t, table, name)
	}

	var version int
	require.NoError(t, conn.QueryRow(`PRAGMA user_version`).Scan(&version))
	require.Equal(t, db.SchemaVersion, version)
	require.GreaterOrEqual(t, version, 81)

	// 级联：删除 feed 后 feed 映射与 entry 映射及 outbox 一并清掉。
	_, err = conn.Exec(`INSERT INTO feeds (id, title, url, created_at, updated_at) VALUES (10, 'f', 'https://example.com/f', 'now', 'now')`)
	require.NoError(t, err)
	_, err = conn.Exec(`INSERT INTO entries (id, feed_id, hash, url, created_at, updated_at) VALUES (20, 10, 'h', 'https://example.com/1', 'now', 'now')`)
	require.NoError(t, err)
	_, err = conn.Exec(`INSERT INTO plugin_sync_feeds (plugin_id, remote_feed_key, feed_id, created_at) VALUES ('mf', 'rf', 10, 'now')`)
	require.NoError(t, err)
	_, err = conn.Exec(`INSERT INTO plugin_sync_entries (plugin_id, remote_entry_key, entry_id, feed_id, created_at) VALUES ('mf', 're', 20, 10, 'now')`)
	require.NoError(t, err)
	_, err = conn.Exec(`INSERT INTO plugin_sync_outbox (plugin_id, entry_id, kind, action, created_at, updated_at) VALUES ('mf', 20, 'status', 'read', 'now', 'now')`)
	require.NoError(t, err)
	_, err = conn.Exec(`INSERT INTO plugin_sync_detached_feeds (plugin_id, remote_feed_key, feed_id, detached_at) VALUES ('mf', 'rf-detached', 10, 'now')`)
	require.NoError(t, err)
	_, err = conn.Exec(`DELETE FROM feeds WHERE id = 10`)
	require.NoError(t, err)
	for _, table := range []string{"plugin_sync_feeds", "plugin_sync_entries", "plugin_sync_outbox", "plugin_sync_detached_feeds"} {
		var count int
		require.NoError(t, conn.QueryRow(`SELECT COUNT(*) FROM `+table).Scan(&count))
		require.Equal(t, 0, count, table+" 必须随 feed 级联清空")
	}

	// 唯一约束：一个本地 feed 只能映射到一个远端 feed key。
	_, err = conn.Exec(`INSERT INTO feeds (id, title, url, created_at, updated_at) VALUES (11, 'f2', 'https://example.com/f2', 'now', 'now')`)
	require.NoError(t, err)
	_, err = conn.Exec(`INSERT INTO plugin_sync_feeds (plugin_id, remote_feed_key, feed_id, created_at) VALUES ('mf', 'rf1', 11, 'now')`)
	require.NoError(t, err)
	_, err = conn.Exec(`INSERT INTO plugin_sync_feeds (plugin_id, remote_feed_key, feed_id, created_at) VALUES ('other', 'rf2', 11, 'now')`)
	require.Error(t, err)
}

// Migration 83: outbox 拆 status / star 两维度独立排队。
// 模拟 82 旧库（outbox 无 kind 列、PK (plugin_id, entry_id)）升级 83：旧行保留并按 action 归 kind；
// 二次 Migrate 幂等；同条目两 kind 可共存；条目删除时 outbox 随行级联清理。
func TestMigrate_OutboxSplitKindUpgrade(t *testing.T) {
	conn, err := db.Open(":memory:")
	require.NoError(t, err)
	t.Cleanup(func() { conn.Close() })

	_, err = conn.Exec(`INSERT INTO feeds (id, title, url, created_at, updated_at) VALUES (10, 'f', 'https://example.com/f', 'now', 'now')`)
	require.NoError(t, err)
	_, err = conn.Exec(`INSERT INTO entries (id, feed_id, hash, url, created_at, updated_at) VALUES
		(20, 10, 'h1', 'https://example.com/1', 'now', 'now'),
		(21, 10, 'h2', 'https://example.com/2', 'now', 'now')`)
	require.NoError(t, err)

	// 退回 82 旧 schema：outbox 无 kind 列、PK 为 (plugin_id, entry_id)。
	_, err = conn.Exec(`DROP TABLE plugin_sync_outbox`)
	require.NoError(t, err)
	_, err = conn.Exec(`
		CREATE TABLE plugin_sync_outbox (
			plugin_id  TEXT NOT NULL,
			entry_id   INTEGER NOT NULL,
			action     TEXT NOT NULL,
			created_at TEXT NOT NULL,
			updated_at TEXT NOT NULL,
			attempts   INTEGER NOT NULL DEFAULT 0,
			last_error TEXT NOT NULL DEFAULT '',
			PRIMARY KEY (plugin_id, entry_id),
			FOREIGN KEY (entry_id) REFERENCES entries(id) ON DELETE CASCADE
		)`)
	require.NoError(t, err)
	_, err = conn.Exec(`INSERT INTO plugin_sync_outbox (plugin_id, entry_id, action, created_at, updated_at, attempts, last_error) VALUES
		('mf', 20, 'read', 'now', 'now', 1, 'old err'),
		('mf', 21, 'star', 'now', 'now', 0, '')`)
	require.NoError(t, err)
	_, err = conn.Exec(`PRAGMA user_version = 82`)
	require.NoError(t, err)

	// 升级到 83。
	require.NoError(t, db.Migrate(conn))

	var version int
	require.NoError(t, conn.QueryRow(`PRAGMA user_version`).Scan(&version))
	require.Equal(t, db.SchemaVersion, version)

	// 旧行保留，且按 action 归到对应 kind。
	type outboxRow struct {
		entryID  int64
		kind     string
		action   string
		attempts int
		lastErr  string
	}
	rows, err := conn.Query(`SELECT entry_id, kind, action, attempts, last_error FROM plugin_sync_outbox ORDER BY entry_id`)
	require.NoError(t, err)
	var upgraded []outboxRow
	for rows.Next() {
		var r outboxRow
		require.NoError(t, rows.Scan(&r.entryID, &r.kind, &r.action, &r.attempts, &r.lastErr))
		upgraded = append(upgraded, r)
	}
	rows.Close()
	require.Len(t, upgraded, 2)
	require.Equal(t, int64(20), upgraded[0].entryID)
	require.Equal(t, "status", upgraded[0].kind)
	require.Equal(t, "read", upgraded[0].action)
	require.Equal(t, 1, upgraded[0].attempts)
	require.Equal(t, "old err", upgraded[0].lastErr)
	require.Equal(t, int64(21), upgraded[1].entryID)
	require.Equal(t, "star", upgraded[1].kind)
	require.Equal(t, "star", upgraded[1].action)

	// 同条目补一条 status 维度：两 kind 共存，不撞三元组主键。
	_, err = conn.Exec(`INSERT INTO plugin_sync_outbox (plugin_id, entry_id, kind, action, created_at, updated_at, attempts, last_error) VALUES
		('mf', 21, 'status', 'read', 'now', 'now', 0, '')`)
	require.NoError(t, err)
	var count21 int
	require.NoError(t, conn.QueryRow(`SELECT COUNT(*) FROM plugin_sync_outbox WHERE entry_id = 21`).Scan(&count21))
	require.Equal(t, 2, count21)

	// 二次 Migrate 幂等：不报错、行数不变。
	require.NoError(t, db.Migrate(conn))
	var total int
	require.NoError(t, conn.QueryRow(`SELECT COUNT(*) FROM plugin_sync_outbox`).Scan(&total))
	require.Equal(t, 3, total)

	// 级联：删除 entry 20，其 outbox 行一并清掉；entry 21 的两行保留。
	_, err = conn.Exec(`DELETE FROM entries WHERE id = 20`)
	require.NoError(t, err)
	var count20 int
	require.NoError(t, conn.QueryRow(`SELECT COUNT(*) FROM plugin_sync_outbox WHERE entry_id = 20`).Scan(&count20))
	require.Equal(t, 0, count20)
	require.NoError(t, conn.QueryRow(`SELECT COUNT(*) FROM plugin_sync_outbox WHERE entry_id = 21`).Scan(&count21))
	require.Equal(t, 2, count21)
}

func TestMigration84AddsFeedSyncFields(t *testing.T) {
	conn, err := db.Open(":memory:")
	require.NoError(t, err)
	t.Cleanup(func() { conn.Close() })

	var cols []string
	rows, err := conn.Query(`PRAGMA table_info(feeds)`)
	require.NoError(t, err)
	for rows.Next() {
		var cid int
		var name, typ string
		var notnull int
		var dflt any
		var pk int
		require.NoError(t, rows.Scan(&cid, &name, &typ, &notnull, &dflt, &pk))
		cols = append(cols, name)
	}
	rows.Close()
	require.Contains(t, cols, "sync_fields")

	_, err = conn.Exec(`INSERT INTO feeds (id, title, url, created_at, updated_at) VALUES (30, 'f', 'https://example.com/f', 'now', 'now')`)
	require.NoError(t, err)
	var raw sql.NullString
	require.NoError(t, conn.QueryRow(`SELECT sync_fields FROM feeds WHERE id = 30`).Scan(&raw))
	require.False(t, raw.Valid)

	_, err = conn.Exec(`UPDATE feeds SET sync_fields = '{"k":"v"}' WHERE id = 30`)
	require.NoError(t, err)
	require.NoError(t, conn.QueryRow(`SELECT sync_fields FROM feeds WHERE id = 30`).Scan(&raw))
	require.True(t, raw.Valid)
	require.JSONEq(t, `{"k":"v"}`, raw.String)

	require.NoError(t, db.Migrate(conn))
}

// Migration 85: 同步条目映射改为多对一（去掉 UNIQUE(entry_id)，加 remote_read/remote_starred 并回填）。
// 模拟 84 旧库升级：旧行保留、状态回填、同 entry 可挂多个远端 key、级联删除、首次重建清空游标；
// 二次 Migrate 幂等，不再重复清空游标。
func TestMigrate_SyncEntriesMultiAliasUpgrade(t *testing.T) {
	conn, err := db.Open(":memory:")
	require.NoError(t, err)
	t.Cleanup(func() { conn.Close() })

	_, err = conn.Exec(`INSERT INTO feeds (id, title, url, created_at, updated_at) VALUES (10, 'f', 'https://example.com/f', 'now', 'now')`)
	require.NoError(t, err)
	// entry 20 已读+星标，entry 21 未读未星标：用于回填校验。
	_, err = conn.Exec(`INSERT INTO entries (id, feed_id, hash, url, read, starred, created_at, updated_at) VALUES
		(20, 10, 'h1', 'https://example.com/1', 1, 1, 'now', 'now'),
		(21, 10, 'h2', 'https://example.com/2', 0, 0, 'now', 'now')`)
	require.NoError(t, err)
	_, err = conn.Exec(`INSERT INTO plugin_sync_state (plugin_id, cursor, last_sync_at, last_attempt_at, last_error, last_warning, updated_at)
		VALUES ('mf', 'old-cursor', 'now', 'now', '', '', 'now')`)
	require.NoError(t, err)

	// 退回 84 旧 schema：UNIQUE(entry_id)，无 remote_read/remote_starred 列。
	_, err = conn.Exec(`DROP TABLE plugin_sync_entries`)
	require.NoError(t, err)
	_, err = conn.Exec(`
		CREATE TABLE plugin_sync_entries (
			plugin_id        TEXT NOT NULL,
			remote_entry_key TEXT NOT NULL,
			entry_id         INTEGER NOT NULL,
			feed_id          INTEGER NOT NULL,
			created_at       TEXT NOT NULL,
			PRIMARY KEY (plugin_id, remote_entry_key),
			UNIQUE (entry_id),
			FOREIGN KEY (entry_id) REFERENCES entries(id) ON DELETE CASCADE,
			FOREIGN KEY (feed_id) REFERENCES feeds(id) ON DELETE CASCADE
		)`)
	require.NoError(t, err)
	_, err = conn.Exec(`INSERT INTO plugin_sync_entries (plugin_id, remote_entry_key, entry_id, feed_id, created_at) VALUES
		('mf', 're1', 20, 10, 'now'),
		('mf', 're2', 21, 10, 'now')`)
	require.NoError(t, err)
	_, err = conn.Exec(`PRAGMA user_version = 84`)
	require.NoError(t, err)

	// 升级到 85。
	require.NoError(t, db.Migrate(conn))

	var version int
	require.NoError(t, conn.QueryRow(`PRAGMA user_version`).Scan(&version))
	require.Equal(t, db.SchemaVersion, version)

	// 旧行保留，远端状态从 entries 回填。
	var read1, star1, read2, star2 int
	require.NoError(t, conn.QueryRow(`SELECT remote_read, remote_starred FROM plugin_sync_entries WHERE remote_entry_key = 're1'`).Scan(&read1, &star1))
	require.Equal(t, 1, read1)
	require.Equal(t, 1, star1)
	require.NoError(t, conn.QueryRow(`SELECT remote_read, remote_starred FROM plugin_sync_entries WHERE remote_entry_key = 're2'`).Scan(&read2, &star2))
	require.Equal(t, 0, read2)
	require.Equal(t, 0, star2)

	// 首次重建清空游标（一次性首轮全量拉取）。
	var cursor string
	require.NoError(t, conn.QueryRow(`SELECT cursor FROM plugin_sync_state WHERE plugin_id = 'mf'`).Scan(&cursor))
	require.Equal(t, "", cursor)

	// 多对一：同 entry 再挂一个远端 key 不再撞 UNIQUE(entry_id)。
	_, err = conn.Exec(`INSERT INTO plugin_sync_entries (plugin_id, remote_entry_key, entry_id, feed_id, created_at, remote_read, remote_starred)
		VALUES ('mf', 're3', 20, 10, 'now', 1, 1)`)
	require.NoError(t, err)
	var aliases int
	require.NoError(t, conn.QueryRow(`SELECT COUNT(*) FROM plugin_sync_entries WHERE entry_id = 20`).Scan(&aliases))
	require.Equal(t, 2, aliases)

	// 二次 Migrate 幂等：游标不再被清空（先写入一个保留值再迁移）。
	_, err = conn.Exec(`UPDATE plugin_sync_state SET cursor = 'keep-me' WHERE plugin_id = 'mf'`)
	require.NoError(t, err)
	require.NoError(t, db.Migrate(conn))
	require.NoError(t, conn.QueryRow(`SELECT cursor FROM plugin_sync_state WHERE plugin_id = 'mf'`).Scan(&cursor))
	require.Equal(t, "keep-me", cursor, "已迁移库重复 Migrate 不得再次清空游标")

	// 级联：删除 feed 10，映射与 outbox 一并清掉。
	_, err = conn.Exec(`INSERT INTO plugin_sync_outbox (plugin_id, entry_id, kind, action, created_at, updated_at) VALUES
		('mf', 20, 'status', 'read', 'now', 'now')`)
	require.NoError(t, err)
	_, err = conn.Exec(`DELETE FROM feeds WHERE id = 10`)
	require.NoError(t, err)
	var entryLinks, outboxRows int
	require.NoError(t, conn.QueryRow(`SELECT COUNT(*) FROM plugin_sync_entries`).Scan(&entryLinks))
	require.Equal(t, 0, entryLinks)
	require.NoError(t, conn.QueryRow(`SELECT COUNT(*) FROM plugin_sync_outbox`).Scan(&outboxRows))
	require.Equal(t, 0, outboxRows)
}

func TestMigration86AddsDetachedFeedTable(t *testing.T) {
	conn, err := db.Open(":memory:")
	require.NoError(t, err)
	t.Cleanup(func() { conn.Close() })

	_, err = conn.Exec(`INSERT INTO feeds (id, title, url, created_at, updated_at) VALUES (50, 'f', 'https://example.com/f', 'now', 'now')`)
	require.NoError(t, err)
	_, err = conn.Exec(`INSERT INTO plugin_sync_detached_feeds (plugin_id, remote_feed_key, feed_id, detached_at) VALUES ('mf', 'rf', 50, 'now')`)
	require.NoError(t, err)
	var count int
	require.NoError(t, conn.QueryRow(`SELECT COUNT(*) FROM plugin_sync_detached_feeds`).Scan(&count))
	require.Equal(t, 1, count)

	// 同一 feed 只能有一条脱离记录；同插件同 remote key 全局唯一。
	_, err = conn.Exec(`INSERT INTO plugin_sync_detached_feeds (plugin_id, remote_feed_key, feed_id, detached_at) VALUES ('other', 'rf2', 50, 'now')`)
	require.Error(t, err)
	require.NoError(t, db.Migrate(conn))
	var version int
	require.NoError(t, conn.QueryRow(`PRAGMA user_version`).Scan(&version))
	require.Equal(t, db.SchemaVersion, version)
}
