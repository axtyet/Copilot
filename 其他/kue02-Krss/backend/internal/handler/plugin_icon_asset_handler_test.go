package handler_test

import (
	"net/http"
	"os"
	"path/filepath"
	"testing"

	"github.com/labstack/echo/v4"
	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/handler"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

// TestPluginIconAssetHandler_ServesPackageAssetAndRejectsTraversal 包内图标资产公开只读：
// 合法 svg/png 200 并带安全头；穿越 / 编码穿越 / 绝对路径 / 坏扩展名 / symlink / 缺失 / 超限 / 非法插件 id
// 一律 404，响应体不泄漏文件系统路径。
func TestPluginIconAssetHandler_ServesPackageAssetAndRejectsTraversal(t *testing.T) {
	pluginsDir := t.TempDir()
	packDir := filepath.Join(pluginsDir, "asset-pack")
	require.NoError(t, os.MkdirAll(filepath.Join(packDir, "icons"), 0o755))
	require.NoError(t, os.WriteFile(filepath.Join(packDir, "plugin.json"),
		[]byte(`{"id":"asset-pack","name":"资产","version":"0.1.0","transport":"http","entrypoint":"./bin"}`), 0o644))

	svg := `<svg xmlns="http://www.w3.org/2000/svg"><circle cx="6" cy="6" r="5"/></svg>`
	require.NoError(t, os.WriteFile(filepath.Join(packDir, "icons", "logo.svg"), []byte(svg), 0o644))
	require.NoError(t, os.WriteFile(filepath.Join(packDir, "icons", "logo.png"), []byte("\x89PNG\r\n\x1a\n"), 0o644))
	require.NoError(t, os.WriteFile(filepath.Join(packDir, "icons", "notes.txt"), []byte("not an image"), 0o644))

	// 超 2MB 资产。
	big := make([]byte, 2<<20+1)
	require.NoError(t, os.WriteFile(filepath.Join(packDir, "icons", "big.svg"), big, 0o644))

	// 插件目录外的文件 + 目录内 symlink 指向它（必须被拒）。
	outside := filepath.Join(t.TempDir(), "outside.svg")
	require.NoError(t, os.WriteFile(outside, []byte(svg), 0o644))
	require.NoError(t, os.Symlink(outside, filepath.Join(packDir, "icons", "link.svg")))

	db := testutil.NewTestDB(t)
	reg := plugin.NewRegistry()
	host := service.NewPluginHost(reg, repository.NewPluginRepository(db), pluginsDir)
	t.Cleanup(host.Stop)
	svc := service.NewPluginService(reg, repository.NewPluginRepository(db), repository.NewSettingsRepository(db), service.WithPluginHost(host))
	e := echo.New()
	handler.NewPluginHandler(svc).RegisterPublicRoutes(e.Group("/api"))

	// 合法 svg：200 + 安全头。
	rec := doJSON(e, http.MethodGet, "/api/plugin-icons/asset-pack/assets/icons/logo.svg", "")
	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	require.Contains(t, rec.Header().Get("Content-Type"), "image/svg+xml")
	require.Equal(t, "nosniff", rec.Header().Get("X-Content-Type-Options"))
	require.Contains(t, rec.Header().Get("Content-Security-Policy"), "default-src 'none'")
	require.Equal(t, "no-cache", rec.Header().Get("Cache-Control"))

	// 合法 png：200。
	rec = doJSON(e, http.MethodGet, "/api/plugin-icons/asset-pack/assets/icons/logo.png", "")
	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	require.Contains(t, rec.Header().Get("Content-Type"), "image/png")

	// 非法 / 危险路径全部 404，且 body 不含磁盘路径。
	badPaths := []string{
		"/api/plugin-icons/asset-pack/assets/../secret.svg",   // 相对穿越
		"/api/plugin-icons/asset-pack/assets/..%2Fsecret.svg", // 编码穿越
		"/api/plugin-icons/asset-pack/assets/icons/../../etc/passwd",
		"/api/plugin-icons/asset-pack/assets//etc/passwd",       // 绝对路径
		"/api/plugin-icons/asset-pack/assets/icons/notes.txt",   // 坏扩展名
		"/api/plugin-icons/asset-pack/assets/icons/link.svg",    // symlink
		"/api/plugin-icons/asset-pack/assets/icons/missing.svg", // 缺失
		"/api/plugin-icons/asset-pack/assets/icons/big.svg",     // 超 2MB
		"/api/plugin-icons/..%2F..%2Fetc/assets/icons/logo.svg", // 插件 id 穿越
		"/api/plugin-icons/missing-pack/assets/icons/logo.svg",  // 插件不存在
	}
	for _, path := range badPaths {
		rec = doJSON(e, http.MethodGet, path, "")
		require.Equal(t, http.StatusNotFound, rec.Code, path+" 应回 404")
		require.NotContains(t, rec.Body.String(), pluginsDir, "404 响应体不得泄漏插件目录")
		require.NotContains(t, rec.Body.String(), "/Users/", "404 响应体不得泄漏绝对路径")
	}
}
