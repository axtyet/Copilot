package db_test

import (
	"database/sql"
	"testing"

	"krss/backend/internal/db"

	_ "modernc.org/sqlite"

	"github.com/stretchr/testify/require"
)

const translateChannelsMarker = "migration.translate_channels_plugins"

func openMigratedTranslateDB(t *testing.T) *sql.DB {
	t.Helper()
	conn, err := db.Open(":memory:")
	require.NoError(t, err)
	// 清掉 94 marker，便于直接重跑内部迁移函数做回归断言。
	_, err = conn.Exec(`DELETE FROM settings WHERE key = ?`, translateChannelsMarker)
	require.NoError(t, err)
	return conn
}

func runTranslateChannelMigration(t *testing.T, conn *sql.DB) {
	t.Helper()
	require.NoError(t, db.MigrateTranslateChannelsToPlugins(conn))
}

func settingValue(t *testing.T, conn *sql.DB, key string) string {
	t.Helper()
	var v string
	err := conn.QueryRow(`SELECT value FROM settings WHERE key = ?`, key).Scan(&v)
	if err == sql.ErrNoRows {
		return ""
	}
	require.NoError(t, err)
	return v
}

// 旧数组里混有内置名 / 未知项 / 已有插件引用，旧单值是另一个内置名：
// 内置名映射为固定插件引用，未知项丢弃，保序去重，旧单值补进数组保持选中。
func TestMigrate_TranslateChannels_MixedLegacy(t *testing.T) {
	conn := openMigratedTranslateDB(t)
	defer conn.Close()

	_, err := conn.Exec(`INSERT INTO settings (key, value, updated_at) VALUES
		('ai.translate_channels', '["google","youdao","bogus","plugin:deepl.deepl"]', '2026-01-01T00:00:00Z'),
		('ai.translate_channel', 'bilibili', '2026-01-01T00:00:00Z')`)
	require.NoError(t, err)

	runTranslateChannelMigration(t, conn)

	require.JSONEq(t,
		`["plugin:google-translate.google","plugin:youdao-translate.youdao","plugin:deepl.deepl","plugin:bilibili-translate.bilibili"]`,
		settingValue(t, conn, "ai.translate_channels"))
	require.Equal(t, "plugin:bilibili-translate.bilibili", settingValue(t, conn, "ai.translate_channel"))
}

// 已是插件引用：原样保留、去重；旧单值已是插件引用则不动。二次跑幂等。
func TestMigrate_TranslateChannels_PluginFormatIdempotent(t *testing.T) {
	conn := openMigratedTranslateDB(t)
	defer conn.Close()

	_, err := conn.Exec(`INSERT INTO settings (key, value, updated_at) VALUES
		('ai.translate_channels', '["plugin:deepl.deepl","plugin:deepl.deepl"]', '2026-01-01T00:00:00Z'),
		('ai.translate_channel', 'plugin:google-translate.google', '2026-01-01T00:00:00Z')`)
	require.NoError(t, err)

	runTranslateChannelMigration(t, conn)

	require.JSONEq(t, `["plugin:deepl.deepl","plugin:google-translate.google"]`, settingValue(t, conn, "ai.translate_channels"))
	require.Equal(t, "plugin:google-translate.google", settingValue(t, conn, "ai.translate_channel"))

	// 幂等：再跑一次值不变。
	runTranslateChannelMigration(t, conn)
	require.JSONEq(t, `["plugin:deepl.deepl","plugin:google-translate.google"]`, settingValue(t, conn, "ai.translate_channels"))
	require.Equal(t, "plugin:google-translate.google", settingValue(t, conn, "ai.translate_channel"))
}

// 全是未知项：数组写回 []，旧单值清空。
func TestMigrate_TranslateChannels_UnknownOnly(t *testing.T) {
	conn := openMigratedTranslateDB(t)
	defer conn.Close()

	_, err := conn.Exec(`INSERT INTO settings (key, value, updated_at) VALUES
		('ai.translate_channels', '["bogus"]', '2026-01-01T00:00:00Z'),
		('ai.translate_channel', 'unknown', '2026-01-01T00:00:00Z')`)
	require.NoError(t, err)

	runTranslateChannelMigration(t, conn)

	require.JSONEq(t, `[]`, settingValue(t, conn, "ai.translate_channels"))
	require.Empty(t, settingValue(t, conn, "ai.translate_channel"))
}

// 全新安装（两个键都不存在）：不造空键，避免压掉之后的目录默认值。
func TestMigrate_TranslateChannels_EmptyWritesNothing(t *testing.T) {
	conn := openMigratedTranslateDB(t)
	defer conn.Close()

	runTranslateChannelMigration(t, conn)

	require.Empty(t, settingValue(t, conn, "ai.translate_channels"))
	require.Empty(t, settingValue(t, conn, "ai.translate_channel"))
}

// 仅有旧单值（没有数组键）：映射后写进数组保证仍选中，旧键同步更新。
func TestMigrate_TranslateChannels_OnlyLegacySingle(t *testing.T) {
	conn := openMigratedTranslateDB(t)
	defer conn.Close()

	_, err := conn.Exec(`INSERT INTO settings (key, value, updated_at) VALUES
		('ai.translate_channel', 'microsoft', '2026-01-01T00:00:00Z')`)
	require.NoError(t, err)

	runTranslateChannelMigration(t, conn)

	require.JSONEq(t, `["plugin:microsoft-translate.microsoft"]`, settingValue(t, conn, "ai.translate_channels"))
	require.Equal(t, "plugin:microsoft-translate.microsoft", settingValue(t, conn, "ai.translate_channel"))
}
