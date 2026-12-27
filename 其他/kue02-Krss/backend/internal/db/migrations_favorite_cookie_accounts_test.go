package db_test

import (
	"encoding/json"
	"testing"

	"github.com/stretchr/testify/require"
	_ "modernc.org/sqlite"

	"krss/backend/internal/db"
)

// TestMigrate_FavoriteCookieAccounts 迁移 80：旧站点凭证键里的收藏登录账号归并到收藏模型
// favorite.cookie_accounts，并把 cookie 补齐到统一凭证层规范键 site.<site>.credentials。
// 旧键保留不删；重复跑幂等（marker 只跑一次）。
func TestMigrate_FavoriteCookieAccounts(t *testing.T) {
	conn, err := db.Open(":memory:")
	require.NoError(t, err)
	t.Cleanup(func() { conn.Close() })

	_, err = conn.Exec(`INSERT INTO settings (key, value, updated_at) VALUES
		('site.x.cookies', '[{"id":"ck_x1","cookie":"AUTH_TOKEN=x1"},{"id":"ck_x2","cookie":"AUTH_TOKEN=x2"}]', '2026-01-01T00:00:00Z'),
		('site.zhihu.cookie', 'z_c0=single', '2026-01-01T00:00:00Z'),
		('plugin.bilicomments.bili_cookie', 'SESSDATA=legacy', '2026-01-01T00:00:00Z');
		DELETE FROM settings WHERE key = 'migration.favorite_cookie_accounts'`)
	require.NoError(t, err)

	require.NoError(t, db.Migrate(conn))

	var raw string
	require.NoError(t, conn.QueryRow(`SELECT value FROM settings WHERE key = 'favorite.cookie_accounts'`).Scan(&raw))
	var accounts []struct {
		Site    string `json:"site"`
		Cookie  string `json:"cookie"`
		Source  string `json:"source"`
		Primary bool   `json:"primary"`
	}
	require.NoError(t, json.Unmarshal([]byte(raw), &accounts))
	require.Len(t, accounts, 4)

	bySite := map[string][]string{}
	for _, account := range accounts {
		bySite[account.Site] = append(bySite[account.Site], account.Cookie)
	}
	require.Equal(t, []string{"AUTH_TOKEN=x1", "AUTH_TOKEN=x2"}, bySite["x"])
	require.Equal(t, []string{"z_c0=single"}, bySite["zhihu"])
	require.Equal(t, []string{"SESSDATA=legacy"}, bySite["bilibili"])

	// 统一凭证层规范键补齐 cookie 字段（bilibili 来自 legacy 插件键）。
	var credRaw string
	require.NoError(t, conn.QueryRow(`SELECT value FROM settings WHERE key = 'site.bilibili.credentials'`).Scan(&credRaw))
	var creds map[string]string
	require.NoError(t, json.Unmarshal([]byte(credRaw), &creds))
	require.Equal(t, "SESSDATA=legacy", creds["cookie"])

	// 旧键保留，回退读取仍可用。
	var legacy string
	require.NoError(t, conn.QueryRow(`SELECT value FROM settings WHERE key = 'plugin.bilicomments.bili_cookie'`).Scan(&legacy))
	require.Equal(t, "SESSDATA=legacy", legacy)

	// 幂等：再跑两次不报错、记录数不变。
	require.NoError(t, db.Migrate(conn))
	require.NoError(t, db.Migrate(conn))
	require.NoError(t, conn.QueryRow(`SELECT value FROM settings WHERE key = 'favorite.cookie_accounts'`).Scan(&raw))
	accounts = nil
	require.NoError(t, json.Unmarshal([]byte(raw), &accounts))
	require.Len(t, accounts, 4)
}
