package db_test

import (
	"database/sql"
	"testing"

	"krss/backend/internal/db"

	"github.com/stretchr/testify/require"
	_ "modernc.org/sqlite"
)

// TestMigrate_RecommendFeedbackColumns 迁移 65：entries 四列（幂等 + 默认值）。
func TestMigrate_RecommendFeedbackColumns(t *testing.T) {
	database, err := sql.Open("sqlite", "file:entriesrecommend?mode=memory&cache=shared&_pragma=foreign_keys(1)")
	require.NoError(t, err)
	defer database.Close()

	require.NoError(t, db.Migrate(database))
	// 重复执行必须幂等（addColumnIfMissing 先查后加）。
	require.NoError(t, db.Migrate(database))

	rows, err := database.Query(`PRAGMA table_info(entries)`)
	require.NoError(t, err)
	defer rows.Close()

	expected := map[string]string{
		"not_interested": "INTEGER",
		"read_completed": "INTEGER",
		"opened_at":      "DATETIME",
		"open_count":     "INTEGER",
	}
	found := make(map[string]string, len(expected))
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
		found[name] = ctype
	}
	require.NoError(t, rows.Err())

	for name, ctype := range expected {
		require.Contains(t, found, name, "entries 缺少列 %s", name)
		require.Equal(t, ctype, found[name], "列 %s 类型不符", name)
	}

	// 写一行缺省值，确认四列默认生效（先补一条满足外键的订阅）。
	_, err = database.Exec(`INSERT INTO feeds (id, title, url, type, created_at, updated_at) VALUES (1, 'f', 'u', 'article', ?, ?)`, "2026-12-23T00:00:00Z", "2026-12-23T00:00:00Z")
	require.NoError(t, err)
	_, err = database.Exec(`INSERT INTO entries (feed_id, hash, title, url, created_at, updated_at) VALUES (1, 'h1', 't', 'u', ?, ?)`, "2026-12-23T00:00:00Z", "2026-12-23T00:00:00Z")
	require.NoError(t, err)
	var (
		notInterested, readCompleted, openCount int
		openedAt                                sql.NullString
	)
	require.NoError(t, database.QueryRow(
		`SELECT not_interested, read_completed, open_count, opened_at FROM entries WHERE hash = 'h1'`,
	).Scan(&notInterested, &readCompleted, &openCount, &openedAt))
	require.Zero(t, notInterested)
	require.Zero(t, readCompleted)
	require.Zero(t, openCount)
	require.False(t, openedAt.Valid, "opened_at 默认应为 NULL")
}

// TestMigrate_EntryDecisionTopicColumn 迁移 66：entry_ai_decision.topic。
func TestMigrate_EntryDecisionTopicColumn(t *testing.T) {
	database, err := sql.Open("sqlite", "file:decisiontopic?mode=memory&cache=shared&_pragma=foreign_keys(1)")
	require.NoError(t, err)
	defer database.Close()

	require.NoError(t, db.Migrate(database))
	require.NoError(t, db.Migrate(database))

	rows, err := database.Query(`PRAGMA table_info(entry_ai_decision)`)
	require.NoError(t, err)
	defer rows.Close()
	found := map[string]string{}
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
		found[name] = ctype
	}
	require.NoError(t, rows.Err())
	require.Contains(t, found, "topic")
	require.Equal(t, "TEXT", found["topic"])

	_, err = database.Exec(`INSERT INTO entry_ai_decision (entry_id) VALUES (42)`)
	require.NoError(t, err)
	var topic string
	require.NoError(t, database.QueryRow(`SELECT topic FROM entry_ai_decision WHERE entry_id = 42`).Scan(&topic))
	require.Empty(t, topic)
}

// TestMigrate_EntryInterestedColumn 迁移 67：entries.interested（幂等 + 默认 0）。
func TestMigrate_EntryInterestedColumn(t *testing.T) {
	database, err := sql.Open("sqlite", "file:entriesinterested?mode=memory&cache=shared&_pragma=foreign_keys(1)")
	require.NoError(t, err)
	defer database.Close()

	require.NoError(t, db.Migrate(database))
	require.NoError(t, db.Migrate(database))

	rows, err := database.Query(`PRAGMA table_info(entries)`)
	require.NoError(t, err)
	defer rows.Close()
	found := map[string]string{}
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
		found[name] = ctype
	}
	require.NoError(t, rows.Err())
	require.Contains(t, found, "interested")
	require.Equal(t, "INTEGER", found["interested"])

	_, err = database.Exec(`INSERT INTO feeds (id, title, url, type, created_at, updated_at) VALUES (1, 'f', 'u', 'article', ?, ?)`, "2026-12-23T00:00:00Z", "2026-12-23T00:00:00Z")
	require.NoError(t, err)
	_, err = database.Exec(`INSERT INTO entries (feed_id, hash, title, url, created_at, updated_at) VALUES (1, 'h1', 't', 'u', ?, ?)`, "2026-12-23T00:00:00Z", "2026-12-23T00:00:00Z")
	require.NoError(t, err)
	var interested int
	require.NoError(t, database.QueryRow(`SELECT interested FROM entries WHERE hash = 'h1'`).Scan(&interested))
	require.Zero(t, interested)
}
