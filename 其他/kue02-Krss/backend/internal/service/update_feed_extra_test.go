package service_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"runtime"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/db"
	"krss/backend/internal/service"
	"krss/backend/pkg/network"
)

// feedReleaseFull 在 feedReleaseJSON 基础上补 prerelease/draft 标记（stable 通道二次过滤兜底用）。
func feedReleaseFull(version, tag, htmlURL, notesHTML string, manifest map[string]any, assets []map[string]any, prerelease, draft bool) map[string]any {
	m := feedReleaseJSON(version, tag, htmlURL, notesHTML, manifest, assets)
	m["prerelease"] = prerelease
	m["draft"] = draft
	return m
}

// TestUpdateService_Check_FeedURLTemplate_Dev：feedURL 含 {channel} 占位符，dev 通道请求 /feeds/dev.json。
func TestUpdateService_Check_FeedURLTemplate_Dev(t *testing.T) {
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
		feedReleaseFull(version, "v"+version, "https://github.com/x/y/releases/tag/v"+version,
			"<p>dev feed</p>", manifestMap, []map[string]any{{
				"name": assetName, "url": "/dev/" + assetName, "size": len(pkg), "arch": runtime.GOARCH,
			}}, false, false),
		nil)

	var feedPath string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		feedPath = r.URL.Path
		if r.URL.Path == "/feeds/dev.json" {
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
		service.WithUpdateFeedURL(srv.URL+"/feeds/{channel}.json"),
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
	require.Contains(t, feedPath, "/feeds/dev.json")
	require.Equal(t, version, info.LatestVersion)
}

// TestUpdateService_Check_FeedURLNoPlaceholder_Stable：feedURL 无占位符，stable 通道补 /stable.json。
func TestUpdateService_Check_FeedURLNoPlaceholder_Stable(t *testing.T) {
	version := "1.4.7"
	assetName := "krss-1.4.7-linux-" + runtime.GOARCH + ".tar.gz"
	pkg := buildUpdateTarball(t, fakeUpdateBinary(version, "feednp", "2026-12-25T10:00:00Z", "stable", db.SchemaVersion))
	manifest := staticManifest(t, staticManifestOpts{
		channel: "stable", version: version, commit: "feednp",
		builtAt: "2026-12-25T10:00:00Z", schema: db.SchemaVersion,
		assetName: assetName, pkg: pkg,
	})
	var manifestMap map[string]any
	require.NoError(t, json.Unmarshal(manifest, &manifestMap))

	feed := feedDocumentJSON(t, "stable",
		feedReleaseFull(version, "v"+version, "https://github.com/x/y/releases/tag/v"+version,
			"<p>np</p>", manifestMap, []map[string]any{{
				"name": assetName, "url": "/stable/" + assetName, "size": len(pkg), "arch": runtime.GOARCH,
			}}, false, false),
		nil)

	var feedPath string
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		feedPath = r.URL.Path
		if r.URL.Path == "/feeds/stable.json" {
			_, _ = w.Write(feed)
			return
		}
		http.NotFound(w, r)
	}))
	t.Cleanup(srv.Close)

	svc := service.NewUpdateService(
		network.NewClientFactoryForTest(srv.Client()),
		service.WithUpdateFeedURL(srv.URL+"/feeds"),
		service.WithUpdateAPIBase(srv.URL),
		service.WithUpdateSettingsRepo(newSettingsRepoStub()),
		service.WithUpdateMode("managed"),
		service.WithUpdateArch(runtime.GOARCH),
		service.WithUpdateCurrentVersion("1.4.6"),
		service.WithUpdateCurrentBuild("old0001", "2026-12-01T00:00:00Z", "stable"),
	)

	info, err := svc.Check(context.Background())
	require.NoError(t, err)
	require.Equal(t, "stable", info.Channel)
	require.Contains(t, feedPath, "/feeds/stable.json")
	require.Equal(t, version, info.LatestVersion)
}

// TestUpdateService_FeedStable_FiltersPrereleaseAndDraft：
// stable feed 混入预发布/草稿快照时，latest 必须从正式版集合里取，预发布/草稿不得作为稳定候选。
func TestUpdateService_FeedStable_FiltersPrereleaseAndDraft(t *testing.T) {
	assetName := "krss-1.4.7-linux-" + runtime.GOARCH + ".tar.gz"
	pkg := buildUpdateTarball(t, fakeUpdateBinary("1.4.7", "stable7", "2026-12-25T10:00:00Z", "stable", db.SchemaVersion))
	manifest := staticManifest(t, staticManifestOpts{
		channel: "stable", version: "1.4.7", commit: "stable7",
		builtAt: "2026-12-25T10:00:00Z", schema: db.SchemaVersion,
		assetName: assetName, pkg: pkg,
	})
	var manifestMap map[string]any
	require.NoError(t, json.Unmarshal(manifest, &manifestMap))

	stableAssets := []map[string]any{{
		"name": assetName, "url": "/stable/" + assetName, "size": len(pkg), "arch": runtime.GOARCH,
	}}
	releases := []map[string]any{
		feedReleaseFull("1.4.9", "v1.4.9", "https://github.com/x/y/releases/tag/v1.4.9",
			"<p>pre</p>", manifestMap, stableAssets, true, false),
		feedReleaseFull("1.4.8", "v1.4.8", "https://github.com/x/y/releases/tag/v1.4.8",
			"<p>draft</p>", manifestMap, stableAssets, false, true),
		feedReleaseFull("1.4.7", "v1.4.7", "https://github.com/x/y/releases/tag/v1.4.7",
			"<p>ok</p>", manifestMap, stableAssets, false, false),
	}
	feed := feedDocumentJSON(t, "stable", releases[2], releases)

	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/stable.json" {
			_, _ = w.Write(feed)
			return
		}
		http.NotFound(w, r)
	}))
	t.Cleanup(srv.Close)

	svc := service.NewUpdateService(
		network.NewClientFactoryForTest(srv.Client()),
		service.WithUpdateFeedURL(srv.URL),
		service.WithUpdateAPIBase(srv.URL),
		service.WithUpdateSettingsRepo(newSettingsRepoStub()),
		service.WithUpdateMode("managed"),
		service.WithUpdateArch(runtime.GOARCH),
		service.WithUpdateCurrentVersion("1.4.6"),
		service.WithUpdateCurrentBuild("old0001", "2026-12-01T00:00:00Z", "stable"),
	)

	info, err := svc.Check(context.Background())
	require.NoError(t, err)
	require.Equal(t, "stable", info.Channel)
	require.Equal(t, "1.4.7", info.LatestVersion, "预发布/草稿必须被过滤，latest 取正式版 1.4.7")
	require.True(t, info.HasUpdate)
}

// TestUpdateService_FeedDev_NoManifest：dev feed 最新版缺 manifest 时按失败处理（回退 API）。
func TestUpdateService_FeedDev_NoManifest(t *testing.T) {
	feed := feedDocumentJSON(t, "dev",
		feedReleaseFull("1.4.8-dev.46", "v1.4.8-dev.46", "https://github.com/x/y/releases/tag/v1.4.8-dev.46",
			"<p>no manifest</p>", nil, nil, false, false),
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

	_, err := svc.Check(context.Background())
	require.Error(t, err)
	require.ErrorIs(t, err, service.ErrUpdateCheckFailed)
}
