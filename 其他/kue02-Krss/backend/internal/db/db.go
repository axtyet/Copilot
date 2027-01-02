package db

import (
	"database/sql"
	"fmt"
	"net/url"
	"os"
	"path/filepath"

	_ "modernc.org/sqlite"
	// sqlite-vec（vec0）纯 Go 转译版随 modernc.org/sqlite 内置发布：空白导入即自动注册，
	// 无 CGO、无新依赖、无外部进程。所有 vec0 SQL 集中在 repository/embedding_repository.go。
	_ "modernc.org/sqlite/vec"
)

// SchemaVersion 是当前二进制能读写的数据库结构版本（取 migrations.go 里最后一个迁移号）。
// 每在 migrations.go 新增一个迁移，这个常量必须 +1（见 AGENTS.md）。
//
// 启动时与 SQLite 的 PRAGMA user_version 对比：user_version > SchemaVersion 说明
// 数据库已经被更新的版本（例如开发版）迁移过，当前二进制读不懂，直接拒绝启动，
// 避免旧代码把新结构写坏。回滚由容器引导器负责（恢复更新前的 DB 备份）。
const SchemaVersion = 101

// SchemaTooNewError 数据库结构版本高于当前二进制支持的版本。
type SchemaTooNewError struct {
	DBVersion     int
	BinaryVersion int
}

func (e *SchemaTooNewError) Error() string {
	return fmt.Sprintf(
		"database schema version %d is newer than this binary supports (%d): restore the backup taken before updating, or run a newer Krss",
		e.DBVersion, e.BinaryVersion,
	)
}

func Open(path string) (*sql.DB, error) {
	dir := filepath.Dir(path)
	if dir != "." {
		if err := os.MkdirAll(dir, 0o755); err != nil {
			return nil, fmt.Errorf("create db dir: %w", err)
		}
	}

	// Build DSN with pragmas to ensure all connections in the pool have them
	dsn := buildDSN(path)

	db, err := sql.Open("sqlite", dsn)
	if err != nil {
		return nil, fmt.Errorf("open db: %w", err)
	}

	// 先看库里记录的 schema 版本：比当前二进制新就拒绝启动（见 SchemaTooNewError 注释）。
	var dbVersion int
	if err := db.QueryRow(`PRAGMA user_version`).Scan(&dbVersion); err != nil {
		_ = db.Close()
		return nil, fmt.Errorf("read schema version: %w", err)
	}
	if dbVersion > SchemaVersion {
		_ = db.Close()
		return nil, &SchemaTooNewError{DBVersion: dbVersion, BinaryVersion: SchemaVersion}
	}

	if err := Migrate(db); err != nil {
		_ = db.Close()
		return nil, err
	}

	return db, nil
}

// buildDSN constructs a SQLite DSN with pragmas embedded.
// This ensures all connections in the pool have the same settings.
func buildDSN(path string) string {
	params := url.Values{}
	params.Add("_pragma", "journal_mode(WAL)")
	params.Add("_pragma", "foreign_keys(ON)")
	params.Add("_pragma", "busy_timeout(30000)")
	params.Add("_pragma", "synchronous(NORMAL)")
	return fmt.Sprintf("file:%s?%s", path, params.Encode())
}
