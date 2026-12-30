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

func TestPluginIconHandler_ServesBundledIconAndFallsBack404(t *testing.T) {
	pluginsDir := t.TempDir()
	write := func(id, manifest, iconName, iconBody string) {
		dir := filepath.Join(pluginsDir, id)
		require.NoError(t, os.MkdirAll(dir, 0o755))
		require.NoError(t, os.WriteFile(filepath.Join(dir, "plugin.json"), []byte(manifest), 0o644))
		if iconName != "" {
			require.NoError(t, os.WriteFile(filepath.Join(dir, iconName), []byte(iconBody), 0o644))
		}
	}
	write("icon-pack", `{"id":"icon-pack","name":"带图标","version":"0.1.0","transport":"http","entrypoint":"./bin","icon":"icon.svg"}`, "icon.svg", `<svg xmlns="http://www.w3.org/2000/svg"><circle cx="6" cy="6" r="5"/></svg>`)
	write("no-file-pack", `{"id":"no-file-pack","name":"缺图标","version":"0.1.0","transport":"http","entrypoint":"./bin","icon":"missing.png"}`, "other.png", "x")
	write("legacy-name-pack", `{"id":"legacy-name-pack","name":"旧图标名","version":"0.1.0","transport":"http","entrypoint":"./bin","icon":"youtube"}`, "", "")

	db := testutil.NewTestDB(t)
	reg := plugin.NewRegistry()
	host := service.NewPluginHost(reg, repository.NewPluginRepository(db), pluginsDir)
	t.Cleanup(host.Stop)
	svc := service.NewPluginService(reg, repository.NewPluginRepository(db), repository.NewSettingsRepository(db), service.WithPluginHost(host))
	e := echo.New()
	handler.NewPluginHandler(svc).RegisterPublicRoutes(e.Group("/api"))

	rec := doJSON(e, http.MethodGet, "/api/plugin-icons/icon-pack", "")
	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	require.Contains(t, rec.Header().Get("Content-Type"), "image/svg+xml")
	require.Contains(t, rec.Body.String(), "<circle")
	require.Equal(t, "nosniff", rec.Header().Get("X-Content-Type-Options"))
	require.Contains(t, rec.Header().Get("Content-Security-Policy"), "default-src 'none'")
	require.Equal(t, "no-cache", rec.Header().Get("Cache-Control"))

	for _, id := range []string{"no-file-pack", "legacy-name-pack", "missing-pack", ".."} {
		rec = doJSON(e, http.MethodGet, "/api/plugin-icons/"+id, "")
		require.Equal(t, http.StatusNotFound, rec.Code, id+" 应回 404，让前端回落统一默认图标")
	}
}

func TestPluginIconHandler_ServesBadgeIconAndRejectsMissing(t *testing.T) {
	pluginsDir := t.TempDir()
	dir := filepath.Join(pluginsDir, "badge-pack")
	require.NoError(t, os.MkdirAll(filepath.Join(dir, "badges"), 0o755))
	manifest := `{"id":"badge-pack","name":"带角标","version":"0.1.0","transport":"http","entrypoint":"./bin","badges":[{"id":"repo","label":"仓库","description":"仓库徽标说明","icon":"badges/repo.svg"}]}`
	require.NoError(t, os.WriteFile(filepath.Join(dir, "plugin.json"), []byte(manifest), 0o644))
	require.NoError(t, os.WriteFile(filepath.Join(dir, "badges", "repo.svg"), []byte(`<svg xmlns="http://www.w3.org/2000/svg"><circle cx="4" cy="4" r="3"/></svg>`), 0o644))

	db := testutil.NewTestDB(t)
	reg := plugin.NewRegistry()
	host := service.NewPluginHost(reg, repository.NewPluginRepository(db), pluginsDir)
	t.Cleanup(host.Stop)
	svc := service.NewPluginService(reg, repository.NewPluginRepository(db), repository.NewSettingsRepository(db), service.WithPluginHost(host))
	e := echo.New()
	handler.NewPluginHandler(svc).RegisterPublicRoutes(e.Group("/api"))

	rec := doJSON(e, http.MethodGet, "/api/plugin-icons/badge-pack/badges/repo", "")
	require.Equal(t, http.StatusOK, rec.Code, rec.Body.String())
	require.Contains(t, rec.Header().Get("Content-Type"), "image/svg+xml")
	require.Equal(t, "nosniff", rec.Header().Get("X-Content-Type-Options"))
	require.Contains(t, rec.Header().Get("Content-Security-Policy"), "default-src 'none'")
	for _, path := range []string{
		"/api/plugin-icons/badge-pack/badges/missing",
		"/api/plugin-icons/missing-pack/badges/repo",
		"/api/plugin-icons/badge-pack/badges/..%2Frepo",
	} {
		rec = doJSON(e, http.MethodGet, path, "")
		require.Equal(t, http.StatusNotFound, rec.Code, path+" 应回 404")
	}
}
