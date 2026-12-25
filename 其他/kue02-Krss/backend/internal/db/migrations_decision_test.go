package db_test

import (
	"database/sql"
	"testing"

	"krss/backend/internal/db"

	"github.com/stretchr/testify/require"
	_ "modernc.org/sqlite"
)

// TestMigrate_EntryAIDecisionTable 迁移 50：entry_ai_decision 表结构与重复执行幂等。
func TestMigrate_EntryAIDecisionTable(t *testing.T) {
	database, err := sql.Open("sqlite", "file:entrydecision?mode=memory&cache=shared&_pragma=foreign_keys(1)")
	require.NoError(t, err)
	defer database.Close()

	require.NoError(t, db.Migrate(database))
	// 重复执行必须幂等（建表 IF NOT EXISTS + 加列先查后加）。
	require.NoError(t, db.Migrate(database))

	rows, err := database.Query(`PRAGMA table_info(entry_ai_decision)`)
	require.NoError(t, err)
	defer rows.Close()

	expected := map[string]string{
		"entry_id":     "INTEGER",
		"want":         "REAL",
		"skip_prob":    "REAL",
		"confidence":   "REAL",
		"model":        "TEXT",
		"profile_hash": "TEXT",
		"decided_at":   "DATETIME",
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
		require.Contains(t, found, name, "entry_ai_decision 缺少列 %s", name)
		require.Equal(t, ctype, found[name], "列 %s 类型不符", name)
	}

	// 写入一行再读回，确认列可用、默认值生效。
	_, err = database.Exec(`INSERT INTO entry_ai_decision (entry_id) VALUES (?)`, 42)
	require.NoError(t, err)
	var (
		want, skipProb, confidence float64
		model, profileHash         string
	)
	require.NoError(t, database.QueryRow(
		`SELECT want, skip_prob, confidence, model, profile_hash FROM entry_ai_decision WHERE entry_id = ?`, 42,
	).Scan(&want, &skipProb, &confidence, &model, &profileHash))
	require.InDelta(t, 0, want, 1e-9)
	require.InDelta(t, 0, skipProb, 1e-9)
	require.InDelta(t, 0, confidence, 1e-9)
	require.Empty(t, model)
	require.Empty(t, profileHash)
}
