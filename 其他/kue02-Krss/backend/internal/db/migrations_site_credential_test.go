package db_test

import (
	"testing"

	"krss/backend/internal/db"

	_ "modernc.org/sqlite"

	"github.com/stretchr/testify/require"
)

// TestMigrate_PluginCookiesToSiteCredentials 迁移 46：按插件存的站点 Cookie 复制到按站点存。
//
//	旧：plugin.bilicomments.bili_cookie / plugin.zhihucomments.zhihu_cookie
//	新：site.bilibili.cookie / site.zhihu.cookie（旧键留着不删，回滚还用得着）
//
// 边界：没配过不造空键；目标键已存在不覆盖（用户可能已在新界面填过）；重复跑幂等。
func TestMigrate_PluginCookiesToSiteCredentials(t *testing.T) {
	conn, err := db.Open(":memory:")
	require.NoError(t, err)
	t.Cleanup(func() { conn.Close() })

	_, err = conn.Exec(`INSERT INTO settings (key, value, updated_at) VALUES
		('plugin.bilicomments.bili_cookie','SESSDATA=old','2026-01-01T00:00:00Z'),
		('plugin.zhihucomments.zhihu_cookie','ZHIHU=old','2026-01-01T00:00:00Z')`)
	require.NoError(t, err)

	// db.Open 已跑过全量迁移；补插旧键后再跑一次验证迁移逻辑与幂等。
	require.NoError(t, db.Migrate(conn))

	var biliCookie string
	require.NoError(t, conn.QueryRow(`SELECT value FROM settings WHERE key = 'site.bilibili.cookie'`).Scan(&biliCookie))
	require.Equal(t, "SESSDATA=old", biliCookie)

	var zhihuCookie string
	require.NoError(t, conn.QueryRow(`SELECT value FROM settings WHERE key = 'site.zhihu.cookie'`).Scan(&zhihuCookie))
	require.Equal(t, "ZHIHU=old", zhihuCookie)

	// 旧键不删。
	var oldValue string
	require.NoError(t, conn.QueryRow(`SELECT value FROM settings WHERE key = 'plugin.bilicomments.bili_cookie'`).Scan(&oldValue))
	require.Equal(t, "SESSDATA=old", oldValue)

	// 幂等：再跑两次不报错、值不变，且新键不重复。
	require.NoError(t, db.Migrate(conn))
	require.NoError(t, db.Migrate(conn))
	require.NoError(t, conn.QueryRow(`SELECT value FROM settings WHERE key = 'site.bilibili.cookie'`).Scan(&biliCookie))
	require.Equal(t, "SESSDATA=old", biliCookie)
	var count int
	require.NoError(t, conn.QueryRow(`SELECT COUNT(*) FROM settings WHERE key = 'site.bilibili.cookie'`).Scan(&count))
	require.Equal(t, 1, count)
}

// TestMigrate_PluginCookiesToSiteCredentials_NoOldKeys 没配过不造空键。
func TestMigrate_PluginCookiesToSiteCredentials_NoOldKeys(t *testing.T) {
	conn, err := db.Open(":memory:")
	require.NoError(t, err)
	t.Cleanup(func() { conn.Close() })

	require.NoError(t, db.Migrate(conn))

	var count int
	require.NoError(t, conn.QueryRow(`SELECT COUNT(*) FROM settings WHERE key LIKE 'site.%'`).Scan(&count))
	require.Zero(t, count)
}
