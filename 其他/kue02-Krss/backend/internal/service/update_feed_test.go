package service_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"runtime"
	"sync/atomic"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/config"
	"krss/backend/internal/db"
	"krss/backend/internal/selfupdate"
	"krss/backend/internal/service"
	"krss/backend/pkg/network"
)

// feedReleaseJSON 与后端 feedRelease 结构对齐（测试侧用 map 构造，避免暴露内部类型）。
func feedReleaseJSON(version, tag, htmlURL, notesHTML string, manifest map[string]any, assets []map[string]any) map[string]any {
	return map[string]any{
		"tag":           tag,
		"version":       version,
		"name":          version,
		"htmlUrl":       htmlURL,
		"publishedAt":   "2026-12-25T10:00:00Z",
		"notesMarkdown": "release notes",
		"notesHtml":     notesHTML,
		"manifest":      manifest,
		"assets":        assets,
	}
}

func feedDocumentJSON(t *testing.T, channel string, latest map[string]any, releases []map[string]any) []byte {
	doc := map[string]any{
		"channel":  channel,
		"repo":     config.AppRepo,
		"latest":   latest,
		"releases": releases,
	}
	raw, err := json.Marshal(doc)
	require.NoError(t, err)
	return raw
}

// TestUpdateService_Check_FeedStable_PriorityZeroAPI：feed 成功时绝不打 GitHub API。
func TestUpdateService_Check_FeedStable_PriorityZeroAPI(t *testing.T) {
	version := "1.4.7"
	assetName := "krss-1.4.7-linux-" + runtime.GOARCH + ".tar.gz"
	pkg := buildUpdateTarball(t, fakeUpdateBinary(version, "feed1111", "2026-12-25T10:00:00Z", "stable", db.SchemaVersion))
	manifest := staticManifest(t, staticManifestOpts{
		channel: "stable", version: version, commit: "feed1111",
		builtAt: "2026-12-25T10:00:00Z", schema: db.SchemaVersion,
		assetName: assetName, pkg: pkg,
	})
	var manifestMap map[string]any
	require.NoError(t, json.Unmarshal(manifest, &manifestMap))

	var feedHits, apiHits int32
	assetURL := "/stable/" + assetName
	feed := feedDocumentJSON(t, "stable",
		feedReleaseJSON(version, "v"+version, "https://github.com/x/y/releases/tag/v"+version,
			"<p>feed notes</p>", manifestMap, []map[string]any{{
				"name": assetName, "url": assetURL, "size": len(pkg), "arch": runtime.GOARCH,
			}}),
		[]map[string]any{
			feedReleaseJSON(version, "v"+version, "https://github.com/x/y/releases/tag/v"+version,
				"<p>feed notes</p>", manifestMap, []map[string]any{{
					"name": assetName, "url": assetURL, "size": len(pkg), "arch": runtime.GOARCH,
				}}),
		})

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/stable.json":
			atomic.AddInt32(&feedHits, 1)
			_, _ = w.Write(feed)
		case assetURL:
			_, _ = w.Write(pkg)
		default:
			atomic.AddInt32(&apiHits, 1)
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(srv.Close)

	settings := newSettingsRepoStub()
	svc := service.NewUpdateService(
		network.NewClientFactoryForTest(srv.Client()),
		service.WithUpdateFeedURL(srv.URL),
		service.WithUpdateAPIBase(srv.URL),
		service.WithUpdateSettingsRepo(settings),
		service.WithUpdateMode("managed"),
		service.WithUpdateArch(runtime.GOARCH),
		service.WithUpdateCurrentVersion("1.4.6"),
		service.WithUpdateCurrentBuild("old0001", "2026-12-01T00:00:00Z", "stable"),
	)

	info, err := svc.Check(context.Background())
	require.NoError(t, err)
	require.Equal(t, "stable", info.Channel)
	require.True(t, info.HasUpdate)
	require.Equal(t, version, info.LatestVersion)
	require.Equal(t, "<p>feed notes</p>", info.ReleaseNotesHTML)
	require.Equal(t, int32(1), atomic.LoadInt32(&feedHits))
	require.Equal(t, int32(0), atomic.LoadInt32(&apiHits), "feed 成功时不得打 GitHub API")
}

// TestUpdateService_Check_FeedFailureFallsBackToAPI：feed 不可达时回退 GitHub API。
func TestUpdateService_Check_FeedFailureFallsBackToAPI(t *testing.T) {
	var feedHits, apiHits int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/stable.json":
			atomic.AddInt32(&feedHits, 1)
			http.NotFound(w, r)
		case "/repos/kue02/Krss/releases":
			atomic.AddInt32(&apiHits, 1)
			_, _ = w.Write([]byte(`[{"tag_name":"v1.4.7","name":"v1.4.7","html_url":"https://github.com/x/y/releases/tag/v1.4.7","published_at":"2026-12-25T10:00:00Z","body_html":"<p>api notes</p>","draft":false,"prerelease":false,"assets":[]}]`))
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(srv.Close)

	settings := newSettingsRepoStub()
	svc := service.NewUpdateService(
		network.NewClientFactoryForTest(srv.Client()),
		service.WithUpdateFeedURL(srv.URL),
		service.WithUpdateAPIBase(srv.URL),
		service.WithUpdateSettingsRepo(settings),
		service.WithUpdateMode("managed"),
		service.WithUpdateArch(runtime.GOARCH),
		service.WithUpdateCurrentVersion("1.4.6"),
		service.WithUpdateCurrentBuild("old0001", "2026-12-01T00:00:00Z", "stable"),
	)

	info, err := svc.Check(context.Background())
	require.NoError(t, err)
	require.True(t, info.HasUpdate)
	require.Equal(t, "v1.4.7", info.LatestVersion)
	require.Equal(t, int32(1), atomic.LoadInt32(&feedHits))
	require.Equal(t, int32(1), atomic.LoadInt32(&apiHits))
}

// TestUpdateService_Check_FeedDev：dev feed 按 manifest 判定更新。
func TestUpdateService_Check_FeedDev(t *testing.T) {
	version := "1.4.8-dev.46+def5678"
	assetName := "krss-" + version + "-linux-" + runtime.GOARCH + ".tar.gz"
	pkg := buildUpdateTarball(t, fakeUpdateBinary(version, "def5678", "2026-12-26T03:00:00Z", "dev", db.SchemaVersion))
	manifest := staticManifest(t, staticManifestOpts{
		channel: "dev", version: version, commit: "def5678",
		builtAt: "2026-12-26T03:00:00Z", schema: db.SchemaVersion,
		assetName: assetName, pkg: pkg,
	})
	var manifestMap map[string]any
	require.NoError(t, json.Unmarshal(manifest, &manifestMap))

	feed := feedDocumentJSON(t, "dev",
		feedReleaseJSON(version, "v"+version, "https://github.com/x/y/releases/tag/v"+version,
			"<p>dev feed</p>", manifestMap, []map[string]any{{
				"name": assetName, "url": "/dev/" + assetName, "size": len(pkg), "arch": runtime.GOARCH,
			}}),
		nil)

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/dev.json" {
			_, _ = w.Write(feed)
			return
		}
		http.NotFound(w, r)
	}))
	t.Cleanup(srv.Close)

	settings := newSettingsRepoStub()
	require.NoError(t, settings.Set(context.Background(), "update.channel", "dev"))
	svc := service.NewUpdateService(
		network.NewClientFactoryForTest(srv.Client()),
		service.WithUpdateFeedURL(srv.URL),
		service.WithUpdateAPIBase(srv.URL),
		service.WithUpdateSettingsRepo(settings),
		service.WithUpdateMode("managed"),
		service.WithUpdateArch(runtime.GOARCH),
		service.WithUpdateCurrentVersion("1.4.6"),
		service.WithUpdateCurrentBuild("old0001", "2026-12-01T00:00:00Z", "stable"),
	)

	info, err := svc.Check(context.Background())
	require.NoError(t, err)
	require.Equal(t, "dev", info.Channel)
	require.True(t, info.HasUpdate)
	require.Equal(t, version, info.LatestVersion)
}

// stableReleaseList 构造 GitHub 稳定通道列表响应（含一个 manifest 附件）。
func stableReleaseList(baseURL, manifest []byte, version string) []byte {
	raw, _ := json.Marshal([]map[string]any{{
		"tag_name":    "v" + version,
		"name":        "v" + version,
		"html_url":    "https://github.com/x/y/releases/tag/v" + version,
		"published_at": "2026-12-25T10:00:00Z",
		"body_html":   "<p>api notes</p>",
		"draft":       false,
		"prerelease":  false,
		"assets": []map[string]any{{
			"name": "manifest.json", "browser_download_url": string(baseURL) + "/manifest.json", "size": len(manifest),
		}},
	}})
	return raw
}

// TestUpdateService_ETag_PersistedAcrossInstances：ETag 跨实例持久化，304 回放旧 body。
func TestUpdateService_ETag_PersistedAcrossInstances(t *testing.T) {
	dataDir := t.TempDir()
	version := "1.4.7"
	manifest := staticManifest(t, staticManifestOpts{
		channel: "stable", version: version, commit: "etag1111",
		builtAt: "2026-12-25T10:00:00Z", schema: db.SchemaVersion,
		assetName: "krss-1.4.7-linux-" + runtime.GOARCH + ".tar.gz", pkg: []byte("x"),
	})

	var listHits int32
	var ifNoneMatch string
	var srv *httptest.Server //nolint:staticcheck // 处理函数内引用 srv.URL，不能合并声明与赋值
	srv = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/repos/kue02/Krss/releases":
			atomic.AddInt32(&listHits, 1)
			if r.Header.Get("If-None-Match") != "" {
				ifNoneMatch = r.Header.Get("If-None-Match")
				w.WriteHeader(http.StatusNotModified)
				return
			}
			w.Header().Set("ETag", `"etag-abc"`)
			_, _ = w.Write(stableReleaseList([]byte(srv.URL), manifest, version))
		case "/manifest.json":
			_, _ = w.Write(manifest)
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(srv.Close)

	newSvc := func() service.UpdateService {
		return service.NewUpdateService(
			network.NewClientFactoryForTest(srv.Client()),
			service.WithUpdateAPIBase(srv.URL),
			service.WithUpdateSettingsRepo(newSettingsRepoStub()),
			service.WithUpdateDataDir(dataDir),
			service.WithUpdateMode("managed"),
			service.WithUpdateArch(runtime.GOARCH),
			service.WithUpdateCurrentVersion("1.4.6"),
			service.WithUpdateCurrentBuild("old0001", "2026-12-01T00:00:00Z", "stable"),
		)
	}

	first, err := newSvc().Check(context.Background())
	require.NoError(t, err)
	require.Equal(t, "v"+version, first.LatestVersion)
	require.Equal(t, int32(1), atomic.LoadInt32(&listHits))

	// 新实例（模拟重启）：应带上持久化的 ETag，桩回 304，复用旧 body。
	second, err := newSvc().Check(context.Background())
	require.NoError(t, err)
	require.Equal(t, "v"+version, second.LatestVersion)
	require.Equal(t, `"etag-abc"`, ifNoneMatch)
	require.Equal(t, int32(2), atomic.LoadInt32(&listHits), "304 也算一次请求，但不占主配额")
}

// TestUpdateService_RateLimit_CooldownReusesStaleWithoutNetwork：
// 冷却期 0 出网，有旧成功缓存则回放 stale 结果；无旧缓存返回带 resetAt 的 429。
func TestUpdateService_RateLimit_CooldownReusesStaleWithoutNetwork(t *testing.T) {
	dataDir := t.TempDir()
	version := "1.4.7"
	manifest := staticManifest(t, staticManifestOpts{
		channel: "stable", version: version, commit: "cool1111",
		builtAt: "2026-12-25T10:00:00Z", schema: db.SchemaVersion,
		assetName: "krss-1.4.7-linux-" + runtime.GOARCH + ".tar.gz", pkg: []byte("x"),
	})

	var apiHits int32
	mode := atomic.Int32{} // 0=success, 1=limited
	var srv *httptest.Server //nolint:staticcheck // 处理函数内引用 srv.URL，不能合并声明与赋值
	srv = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&apiHits, 1)
		switch mode.Load() {
		case 1:
			w.Header().Set("X-RateLimit-Reset", "2000000000")
			w.WriteHeader(http.StatusTooManyRequests)
			_, _ = w.Write([]byte(`{"message":"rate limited"}`))
		default:
			if r.URL.Path == "/manifest.json" {
				_, _ = w.Write(manifest)
				return
			}
			_, _ = w.Write(stableReleaseList([]byte(srv.URL), manifest, version))
		}
	}))
	t.Cleanup(srv.Close)

	newSvc := func() service.UpdateService {
		return service.NewUpdateService(
			network.NewClientFactoryForTest(srv.Client()),
			service.WithUpdateAPIBase(srv.URL),
			service.WithUpdateSettingsRepo(newSettingsRepoStub()),
			service.WithUpdateDataDir(dataDir),
			service.WithUpdateMode("managed"),
			service.WithUpdateArch(runtime.GOARCH),
			service.WithUpdateCurrentVersion("1.4.6"),
			service.WithUpdateCurrentBuild("old0001", "2026-12-01T00:00:00Z", "stable"),
		)
	}

	// 1) 先成功一次，留下持久化旧结果。
	ok, err := newSvc().Check(context.Background())
	require.NoError(t, err)
	require.Equal(t, "v"+version, ok.LatestVersion)

	// 2) 进入限流：429 写持久化冷却。
	mode.Store(1)
	_, err = newSvc().Check(context.Background())
	require.ErrorIs(t, err, service.ErrUpdateRateLimited)
	limitedHits := atomic.LoadInt32(&apiHits)

	// 3) 冷却期内新实例：绝不再打 API，直接回放旧缓存。
	stale, err := newSvc().Check(context.Background())
	require.NoError(t, err)
	require.Equal(t, "v"+version, stale.LatestVersion)
	require.Equal(t, limitedHits, atomic.LoadInt32(&apiHits), "冷却期不得再出网")
}

// TestUpdateService_RateLimit_NoStaleReturns429：无旧缓存时冷却期返回 429。
func TestUpdateService_RateLimit_NoStaleReturns429(t *testing.T) {
	dataDir := t.TempDir()
	var apiHits int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&apiHits, 1)
		w.Header().Set("Retry-After", "60")
		w.WriteHeader(http.StatusForbidden)
		_, _ = w.Write([]byte(`{"message":"rate limited"}`))
	}))
	t.Cleanup(srv.Close)

	newSvc := func() service.UpdateService {
		return service.NewUpdateService(
			network.NewClientFactoryForTest(srv.Client()),
			service.WithUpdateAPIBase(srv.URL),
			service.WithUpdateSettingsRepo(newSettingsRepoStub()),
			service.WithUpdateDataDir(dataDir),
			service.WithUpdateMode("managed"),
			service.WithUpdateArch(runtime.GOARCH),
			service.WithUpdateCurrentVersion("1.4.6"),
			service.WithUpdateCurrentBuild("old0001", "2026-12-01T00:00:00Z", "stable"),
		)
	}

	_, err := newSvc().Check(context.Background())
	require.ErrorIs(t, err, service.ErrUpdateRateLimited)
	firstHits := atomic.LoadInt32(&apiHits)

	// 冷却期第二次：0 出网，仍然 429（没有旧缓存可回放）。
	_, err = newSvc().Check(context.Background())
	require.ErrorIs(t, err, service.ErrUpdateRateLimited)
	require.Equal(t, firstHits, atomic.LoadInt32(&apiHits))
}

// TestUpdateService_Apply_FeedSource：从 feed 取 manifest 与资产 URL 完成安装。
func TestUpdateService_Apply_FeedSource(t *testing.T) {
	dataDir := t.TempDir()
	conn := openUpdateTestDB(t, dataDir)

	version := "1.4.7"
	assetName := "krss-1.4.7-linux-" + runtime.GOARCH + ".tar.gz"
	pkg := buildUpdateTarball(t, fakeUpdateBinary(version, "feedapply", "2026-12-25T10:00:00Z", "stable", db.SchemaVersion))
	manifest := staticManifest(t, staticManifestOpts{
		channel: "stable", version: version, commit: "feedapply",
		builtAt: "2026-12-25T10:00:00Z", schema: db.SchemaVersion,
		assetName: assetName, pkg: pkg,
	})
	var manifestMap map[string]any
	require.NoError(t, json.Unmarshal(manifest, &manifestMap))

	var assetHits int32
	assetPath := "/stable/" + assetName
	var feed []byte
	var srv *httptest.Server //nolint:staticcheck // 处理函数内引用 srv.URL，不能合并声明与赋值
	srv = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/stable.json":
			_, _ = w.Write(feed)
		case assetPath:
			atomic.AddInt32(&assetHits, 1)
			_, _ = w.Write(pkg)
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(srv.Close)

	feed = feedDocumentJSON(t, "stable",
		feedReleaseJSON(version, "v"+version, "https://github.com/x/y/releases/tag/v"+version,
			"<p>feed apply</p>", manifestMap, []map[string]any{{
				"name": assetName, "url": srv.URL + assetPath, "size": len(pkg), "arch": runtime.GOARCH,
			}}),
		nil)

	svc := service.NewUpdateService(
		network.NewClientFactoryForTest(srv.Client()),
		service.WithUpdateFeedURL(srv.URL),
		service.WithUpdateAPIBase(srv.URL),
		service.WithUpdateSettingsRepo(newSettingsRepoStub()),
		service.WithUpdateDataDir(dataDir),
		service.WithUpdateDB(conn),
		service.WithUpdateDBPath(filepath.Join(dataDir, "krss.db")),
		service.WithUpdateMode("managed"),
		service.WithUpdateArch(runtime.GOARCH),
		service.WithUpdateCurrentVersion("1.4.6"),
		service.WithUpdateCurrentBuild("old0001", "2026-12-01T00:00:00Z", "stable"),
		service.WithUpdateRestart(func() {}),
	)

	require.NoError(t, svc.Apply(context.Background(), service.UpdateApplyOptions{}))
	require.Eventually(t, func() bool {
		return selfupdate.ReadCurrentVersion(dataDir) == version
	}, 10*time.Second, 20*time.Millisecond)
	require.Greater(t, atomic.LoadInt32(&assetHits), int32(0))
}
