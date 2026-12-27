package service_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"runtime"
	"sync/atomic"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/db"
	"krss/backend/internal/service"
	"krss/backend/pkg/network"
)

// TestUpdateService_FeedSuccessDoesNotWipeAPIETag：
// API 路径成功后，feed 路径成功不得清空持久化的 ETag/LastBody（回退 API 下次仍能带 If-None-Match）。
func TestUpdateService_FeedSuccessDoesNotWipeAPIETag(t *testing.T) {
	dataDir := t.TempDir()
	version := "1.4.7"
	assetName := "krss-1.4.7-linux-" + runtime.GOARCH + ".tar.gz"
	pkg := buildUpdateTarball(t, fakeUpdateBinary(version, "etagkeep", "2026-12-25T10:00:00Z", "stable", db.SchemaVersion))
	manifest := staticManifest(t, staticManifestOpts{
		channel: "stable", version: version, commit: "etagkeep",
		builtAt: "2026-12-25T10:00:00Z", schema: db.SchemaVersion,
		assetName: assetName, pkg: pkg,
	})
	var manifestMap map[string]any
	require.NoError(t, json.Unmarshal(manifest, &manifestMap))

	var ifNoneMatch string
	var srvA *httptest.Server //nolint:staticcheck // 处理函数内引用 srvA.URL，不能合并声明与赋值
	srvA = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/repos/kue02/Krss/releases":
			ifNoneMatch = r.Header.Get("If-None-Match")
			if ifNoneMatch != "" {
				w.WriteHeader(http.StatusNotModified)
				return
			}
			w.Header().Set("ETag", `"etag-1"`)
			_, _ = w.Write(stableReleaseList([]byte(srvA.URL), manifest, version))
		case "/manifest.json":
			_, _ = w.Write(manifest)
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(srvA.Close)

	feed := feedDocumentJSON(t, "stable",
		feedReleaseFull(version, "v"+version, "https://github.com/x/y/releases/tag/v"+version,
			"<p>feed</p>", manifestMap, []map[string]any{{
				"name": assetName, "url": srvA.URL + "/stable/" + assetName, "size": len(pkg), "arch": runtime.GOARCH,
			}}, false, false),
		nil)
	srvB := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/stable.json" {
			_, _ = w.Write(feed)
			return
		}
		http.NotFound(w, r)
	}))
	t.Cleanup(srvB.Close)

	newAPISvc := func() service.UpdateService {
		return service.NewUpdateService(
			network.NewClientFactoryForTest(srvA.Client()),
			service.WithUpdateAPIBase(srvA.URL),
			service.WithUpdateDataDir(dataDir),
			service.WithUpdateSettingsRepo(newSettingsRepoStub()),
			service.WithUpdateMode("managed"),
			service.WithUpdateArch(runtime.GOARCH),
			service.WithUpdateCurrentVersion("1.4.6"),
			service.WithUpdateCurrentBuild("old0001", "2026-12-01T00:00:00Z", "stable"),
		)
	}

	// 1) API 路径成功，持久化 ETag。
	_, err := newAPISvc().Check(context.Background())
	require.NoError(t, err)

	// 2) feed 路径成功（不带 API ETag）。
	feedSvc := service.NewUpdateService(
		network.NewClientFactoryForTest(srvB.Client()),
		service.WithUpdateFeedURL(srvB.URL),
		service.WithUpdateAPIBase(srvB.URL),
		service.WithUpdateDataDir(dataDir),
		service.WithUpdateSettingsRepo(newSettingsRepoStub()),
		service.WithUpdateMode("managed"),
		service.WithUpdateArch(runtime.GOARCH),
		service.WithUpdateCurrentVersion("1.4.6"),
		service.WithUpdateCurrentBuild("old0001", "2026-12-01T00:00:00Z", "stable"),
	)
	_, err = feedSvc.Check(context.Background())
	require.NoError(t, err)

	// 3) 新实例回到 API：必须仍带上次持久化的 ETag，不能被 feed 成功清空。
	_, err = newAPISvc().Check(context.Background())
	require.NoError(t, err)
	require.Equal(t, `"etag-1"`, ifNoneMatch)
}

// TestUpdateService_NoManifestRelease_PersistsETag：这版 release 没有 manifest 时，API 列表 ETag/body 仍要持久化。
func TestUpdateService_NoManifestRelease_PersistsETag(t *testing.T) {
	dataDir := t.TempDir()
	list := []byte(`[{"tag_name":"v1.4.7","name":"v1.4.7","html_url":"https://github.com/x/y/releases/tag/v1.4.7","published_at":"2026-12-25T10:00:00Z","body_html":"<p>no manifest</p>","draft":false,"prerelease":false,"assets":[]}]`)

	var ifNoneMatch string
	var listHits int32
	srvA := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/repos/kue02/Krss/releases" {
			ifNoneMatch = r.Header.Get("If-None-Match")
			atomic.AddInt32(&listHits, 1)
			if ifNoneMatch != "" {
				w.WriteHeader(http.StatusNotModified)
				return
			}
			w.Header().Set("ETag", `"etag-2"`)
			_, _ = w.Write(list)
			return
		}
		http.NotFound(w, r)
	}))
	t.Cleanup(srvA.Close)

	newSvc := func() service.UpdateService {
		return service.NewUpdateService(
			network.NewClientFactoryForTest(srvA.Client()),
			service.WithUpdateAPIBase(srvA.URL),
			service.WithUpdateDataDir(dataDir),
			service.WithUpdateSettingsRepo(newSettingsRepoStub()),
			service.WithUpdateMode("managed"),
			service.WithUpdateArch(runtime.GOARCH),
			service.WithUpdateCurrentVersion("1.4.6"),
			service.WithUpdateCurrentBuild("old0001", "2026-12-01T00:00:00Z", "stable"),
		)
	}

	// 这版没有 manifest（assets 为空），但 API 列表 ETag/body 必须持久化。
	_, err := newSvc().Check(context.Background())
	require.NoError(t, err)
	require.Equal(t, int32(1), atomic.LoadInt32(&listHits))

	// 新实例：304 回放，复用持久化的 ETag。
	_, err = newSvc().Check(context.Background())
	require.NoError(t, err)
	require.Equal(t, `"etag-2"`, ifNoneMatch)
	require.Equal(t, int32(2), atomic.LoadInt32(&listHits))
}
