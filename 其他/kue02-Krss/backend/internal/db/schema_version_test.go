package db_test

import (
	"database/sql"
	"errors"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/db"
)

// 新库启动后要把 schema 版本写进 PRAGMA user_version（= db.SchemaVersion）。
func TestOpen_StampsSchemaVersion(t *testing.T) {
	dbPath := filepath.Join(t.TempDir(), "krss.db")
	conn, err := db.Open(dbPath)
	require.NoError(t, err)
	defer conn.Close()

	var version int
	require.NoError(t, conn.QueryRow(`PRAGMA user_version`).Scan(&version))
	require.Equal(t, db.SchemaVersion, version)
}

// 数据库结构版本比二进制新（比如用户从开发版切回旧稳定版）时必须拒绝启动，
// 否则旧代码会按旧 schema 读写一个已经升级过的库。
func TestOpen_RejectsNewerSchemaVersion(t *testing.T) {
	dbPath := filepath.Join(t.TempDir(), "krss.db")
	conn, err := db.Open(dbPath)
	require.NoError(t, err)
	require.NoError(t, conn.Close())

	raw, err := sql.Open("sqlite", dbPath)
	require.NoError(t, err)
	_, err = raw.Exec(`PRAGMA user_version = 999`)
	require.NoError(t, err)
	require.NoError(t, raw.Close())

	_, err = db.Open(dbPath)
	require.Error(t, err)

	var tooNew *db.SchemaTooNewError
	require.True(t, errors.As(err, &tooNew), "want *SchemaTooNewError, got %v", err)
	require.Equal(t, 999, tooNew.DBVersion)
	require.Equal(t, db.SchemaVersion, tooNew.BinaryVersion)
}

// 老库（user_version=0）照常迁移并补盖版本戳；重复 Open 幂等。
func TestOpen_OldDbWithoutVersionIsStamped(t *testing.T) {
	dbPath := filepath.Join(t.TempDir(), "krss.db")
	conn, err := db.Open(dbPath)
	require.NoError(t, err)
	_, err = conn.Exec(`PRAGMA user_version = 0`)
	require.NoError(t, err)
	require.NoError(t, conn.Close())

	conn, err = db.Open(dbPath)
	require.NoError(t, err)
	defer conn.Close()

	var version int
	require.NoError(t, conn.QueryRow(`PRAGMA user_version`).Scan(&version))
	require.Equal(t, db.SchemaVersion, version)
}

// 历史迁移 88 不可回收：已跑过 88 的旧库必须能升级到当前版本，且遗留的 share_links 表被 Migration 90 清理。
func TestOpen_MigratesFromLegacyShareLinksVersion(t *testing.T) {
	dbPath := filepath.Join(t.TempDir(), "krss.db")
	conn, err := db.Open(dbPath)
	require.NoError(t, err)
	require.NoError(t, conn.Close())

	raw, err := sql.Open("sqlite", dbPath)
	require.NoError(t, err)
	_, err = raw.Exec(`CREATE TABLE share_links (id INTEGER PRIMARY KEY, token TEXT NOT NULL UNIQUE, target_type TEXT NOT NULL, target_id INTEGER NOT NULL)`)
	require.NoError(t, err)
	_, err = raw.Exec(`PRAGMA user_version = 88`)
	require.NoError(t, err)
	require.NoError(t, raw.Close())

	conn, err = db.Open(dbPath)
	require.NoError(t, err)
	defer conn.Close()

	var version int
	require.NoError(t, conn.QueryRow(`PRAGMA user_version`).Scan(&version))
	require.Equal(t, db.SchemaVersion, version)
	require.GreaterOrEqual(t, version, 90)

	var count int
	require.NoError(t, conn.QueryRow(`SELECT count(*) FROM sqlite_master WHERE type='table' AND name='share_links'`).Scan(&count))
	require.Zero(t, count)
}
