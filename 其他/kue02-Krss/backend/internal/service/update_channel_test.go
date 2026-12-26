package service_test

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/db"
	"krss/backend/internal/selfupdate"
	"krss/backend/internal/service"
	"krss/backend/pkg/network"
)

// 假 krss-server：只实现 --version（本机可执行脚本，供安装器自检用）。
func fakeUpdateBinary(version, commit, builtAt, channel string, schema int) string {
	return fmt.Sprintf("#!/bin/sh\necho '{\"version\":%q,\"commit\":%q,\"builtAt\":%q,\"channel\":%q,\"schemaVersion\":%d}'\n",
		version, commit, builtAt, channel, schema)
}

func buildUpdateTarball(t *testing.T, binary string) []byte {
	t.Helper()
	var buf bytes.Buffer
	gw := gzip.NewWriter(&buf)
	tw := tar.NewWriter(gw)
	entries := []struct {
		name string
		body []byte
	}{
		{"krss-server", []byte(binary)},
		{"dist/index.html", []byte("<!doctype html><html></html>")},
	}
	for _, e := range entries {
		require.NoError(t, tw.WriteHeader(&tar.Header{
			Name:     e.name,
			Typeflag: tar.TypeReg,
			Mode:     0o755,
			Size:     int64(len(e.body)),
		}))
		_, err := tw.Write(e.body)
		require.NoError(t, err)
	}
	require.NoError(t, tw.Close())
	require.NoError(t, gw.Close())
	return buf.Bytes()
}

func sha256Hex(data []byte) string {
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:])
}

type staticManifestOpts struct {
	channel       string
	version       string
	commit        string
	builtAt       string
	schema        int
	arch          string
	assetName     string
	pkg           []byte
	notes         string
	assetArchName string // 覆盖 manifest 里声明的架构（测试 no_asset）
}

func staticManifest(t *testing.T, o staticManifestOpts) []byte {
	t.Helper()
	arch := o.arch
	if arch == "" {
		arch = runtime.GOARCH
	}
	if o.assetArchName != "" {
		arch = o.assetArchName
	}
	raw, err := json.Marshal(map[string]any{
		"channel":       o.channel,
		"version":       o.version,
		"commit":        o.commit,
		"builtAt":       o.builtAt,
		"schemaVersion": o.schema,
		"assets": []map[string]any{{
			"arch":   arch,
			"name":   o.assetName,
			"size":   len(o.pkg),
			"sha256": sha256Hex(o.pkg),
		}},
		"notes": o.notes,
	})
	require.NoError(t, err)
	return raw
}

// newStaticUpdateServer 起一个静态更新源：{base}/{channel}/manifest.json 与资产文件。
func newStaticUpdateServer(t *testing.T, manifests map[string][]byte, files map[string][]byte) (*httptest.Server, *int32) {
	t.Helper()
	var manifestHits int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if strings.HasSuffix(r.URL.Path, "/manifest.json") {
			atomic.AddInt32(&manifestHits, 1)
		}
		if body, ok := manifests[r.URL.Path]; ok {
			_, _ = w.Write(body)
			return
		}
		if body, ok := files[r.URL.Path]; ok {
			_, _ = w.Write(body)
			return
		}
		http.NotFound(w, r)
	}))
	t.Cleanup(srv.Close)
	return srv, &manifestHits
}

func openUpdateTestDB(t *testing.T, dataDir string) *sql.DB {
	t.Helper()
	conn, err := db.Open(filepath.Join(dataDir, "krss.db"))
	require.NoError(t, err)
	t.Cleanup(func() { _ = conn.Close() })
	return conn
}

func TestUpdateService_StaticSource_DevCheckApplyFlow(t *testing.T) {
	dataDir := t.TempDir()
	conn := openUpdateTestDB(t, dataDir)

	version := "1.4.7-dev.9+abc1234"
	assetName := "krss-" + version + "-linux-" + runtime.GOARCH + ".tar.gz"
	pkg := buildUpdateTarball(t, fakeUpdateBinary(version, "abc1234", "2026-12-25T10:00:00Z", "dev", db.SchemaVersion))
	manifest := staticManifest(t, staticManifestOpts{
		channel: "dev", version: version, commit: "abc1234",
		builtAt: "2026-12-25T10:00:00Z", schema: db.SchemaVersion,
		assetName: assetName, pkg: pkg, notes: "修复若干问题\n新增通道切换",
	})
	srv, _ := newStaticUpdateServer(t,
		map[string][]byte{
			"/dev/manifest.json": manifest,
			// 默认通道是构建通道 stable：给一个与当前 1.4.6 同版的稳定版 manifest，验证默认通道回落。
			"/stable/manifest.json": staticManifest(t, staticManifestOpts{
				channel: "stable", version: "1.4.6", commit: "old1234",
				builtAt: "2026-12-01T00:00:00Z", schema: db.SchemaVersion,
				assetName: assetName, pkg: pkg,
			}),
		},
		map[string][]byte{"/dev/" + assetName: pkg},
	)

	settings := newSettingsRepoStub()

	restarted := make(chan struct{}, 1)
	svc := service.NewUpdateService(
		network.NewClientFactoryForTest(srv.Client()),
		service.WithUpdateBaseURL(srv.URL),
		service.WithUpdateSettingsRepo(settings),
		service.WithUpdateDataDir(dataDir),
		service.WithUpdateDB(conn),
		service.WithUpdateDBPath(filepath.Join(dataDir, "krss.db")),
		service.WithUpdateMode("managed"),
		service.WithUpdateArch(runtime.GOARCH),
		service.WithUpdateCurrentVersion("1.4.6"),
		service.WithUpdateCurrentBuild("old1234", "2026-12-01T00:00:00Z", "stable"),
		service.WithUpdateRestart(func() {
			select {
			case restarted <- struct{}{}:
			default:
			}
		}),
	)

	// 默认通道 = 构建通道 stable；显式设成 dev 后走开发通道
	info, err := svc.Check(context.Background())
	require.NoError(t, err)
	require.Equal(t, "stable", info.Channel)
	require.Equal(t, "1.4.6", info.CurrentVersion)
	require.Equal(t, "old1234", info.CurrentCommit)
	require.Equal(t, "2026-12-01T00:00:00Z", info.CurrentBuiltAt)
	require.Equal(t, "seed", info.VersionSource)
	require.False(t, info.HasUpdate)

	require.NoError(t, svc.SetChannel(context.Background(), "dev"))
	require.Equal(t, "dev", settings.data["update.channel"])

	info, err = svc.Check(context.Background())
	require.NoError(t, err)
	require.Equal(t, "dev", info.Channel)
	require.True(t, info.HasUpdate)
	require.Equal(t, version, info.LatestVersion)
	require.Equal(t, "abc1234", info.LatestCommit)
	require.Equal(t, "2026-12-25T10:00:00Z", info.LatestBuiltAt)
	require.Equal(t, version, info.TargetVersion)
	require.Equal(t, db.SchemaVersion, info.TargetSchemaVersion)
	require.True(t, info.AssetAvailable)
	require.True(t, info.CanSelfUpdate)
	require.Empty(t, info.BlockedReason)
	require.Len(t, info.Assets, 1)
	require.Equal(t, runtime.GOARCH, info.Assets[0].Arch)
	require.Equal(t, sha256Hex(pkg), info.Assets[0].SHA256)
	require.Len(t, info.Releases, 1)
	require.Contains(t, info.Releases[0].NotesHTML, "新增通道切换")
	require.NotContains(t, info.Releases[0].NotesHTML, "<script")

	// 开始安装：202 返回后异步下载/校验/解包/备份/切换，最后触发重启
	require.NoError(t, svc.Apply(context.Background(), service.UpdateApplyOptions{}))
	select {
	case <-restarted:
	case <-time.After(15 * time.Second):
		t.Fatal("apply did not finish in time")
	}

	require.Equal(t, version, selfupdate.ReadCurrentVersion(dataDir))
	pending, ok, err := selfupdate.ReadPending(dataDir)
	require.NoError(t, err)
	require.True(t, ok)
	require.Equal(t, "1.4.6", pending.From)
	require.Equal(t, version, pending.To)
	require.Equal(t, 0, pending.Attempt)
	require.FileExists(t, pending.Backup)
	require.FileExists(t, selfupdate.MarkerPath(dataDir))

	st, err := svc.Status(context.Background())
	require.NoError(t, err)
	require.Equal(t, "dev", st.Channel)
	require.Equal(t, selfupdate.StateRestarting, st.State)
	require.Equal(t, 100, st.Progress)
	require.Equal(t, version, st.TargetVersion)
	require.Nil(t, st.LastResult)

	// 新版本启动成功：main 会调 MarkBootSuccess
	selfupdate.MarkBootSuccess(dataDir)
	st, err = svc.Status(context.Background())
	require.NoError(t, err)
	require.Equal(t, selfupdate.StateIdle, st.State)
	require.NotNil(t, st.LastResult)
	require.Equal(t, selfupdate.ResultOK, st.LastResult.Result)
	require.Equal(t, "1.4.6", st.LastResult.From)
	require.Equal(t, version, st.LastResult.To)

	// 用新版本身份再查一次：版本来源变成 self
	svcNew := service.NewUpdateService(
		network.NewClientFactoryForTest(srv.Client()),
		service.WithUpdateBaseURL(srv.URL),
		service.WithUpdateSettingsRepo(settings),
		service.WithUpdateDataDir(dataDir),
		service.WithUpdateDB(conn),
		service.WithUpdateMode("managed"),
		service.WithUpdateArch(runtime.GOARCH),
		service.WithUpdateCurrentVersion(version),
		service.WithUpdateCurrentBuild("abc1234", "2026-12-25T10:00:00Z", "dev"),
	)
	info, err = svcNew.Check(context.Background())
	require.NoError(t, err)
	require.False(t, info.HasUpdate)
	require.Equal(t, "self", info.VersionSource)
	require.NotNil(t, info.LastResult)
	require.Equal(t, selfupdate.ResultOK, info.LastResult.Result)
}

func TestUpdateService_Check_StaticStable_SchemaBlock(t *testing.T) {
	dataDir := t.TempDir()
	conn := openUpdateTestDB(t, dataDir) // user_version = 69

	version := "1.4.6"
	assetName := "krss-1.4.6-linux-" + runtime.GOARCH + ".tar.gz"
	pkg := buildUpdateTarball(t, fakeUpdateBinary(version, "stable1", "2026-12-01T00:00:00Z", "stable", db.SchemaVersion))

	// 目标 manifest schema 故意写旧（68 < 本地 69）→ 应被 schema_too_new 拦下
	manifest := staticManifest(t, staticManifestOpts{
		channel: "stable", version: version, commit: "stable1",
		builtAt: "2026-12-01T00:00:00Z", schema: db.SchemaVersion - 1,
		assetName: assetName, pkg: pkg,
	})
	srv, _ := newStaticUpdateServer(t,
		map[string][]byte{"/stable/manifest.json": manifest},
		map[string][]byte{"/stable/" + assetName: pkg},
	)
	settings := newSettingsRepoStub()
	require.NoError(t, settings.Set(context.Background(), "update.channel", "stable"))

	svc := service.NewUpdateService(
		network.NewClientFactoryForTest(srv.Client()),
		service.WithUpdateBaseURL(srv.URL),
		service.WithUpdateSettingsRepo(settings),
		service.WithUpdateDataDir(dataDir),
		service.WithUpdateDB(conn),
		service.WithUpdateMode("managed"),
		service.WithUpdateArch(runtime.GOARCH),
		service.WithUpdateCurrentVersion("1.4.5"),
		service.WithUpdateCurrentBuild("stable0", "2026-11-20T00:00:00Z", "stable"),
	)

	info, err := svc.Check(context.Background())
	require.NoError(t, err)
	require.Equal(t, "stable", info.Channel)
	require.True(t, info.HasUpdate)
	require.Equal(t, "1.4.6", info.TargetVersion)
	require.Equal(t, db.SchemaVersion-1, info.TargetSchemaVersion)
	require.True(t, info.AssetAvailable)
	require.False(t, info.CurrentAheadOfChannel)
	require.False(t, info.CanSelfUpdate)
	require.Equal(t, "schema_too_new", info.BlockedReason)

	// Apply 被拦下，且错误信息带原因码；不能启动安装
	err = svc.Apply(context.Background(), service.UpdateApplyOptions{})
	require.Error(t, err)
	require.True(t, errors.Is(err, service.ErrUpdateBlocked), "got %v", err)
	require.Contains(t, err.Error(), "schema_too_new")
	require.Empty(t, selfupdate.ReadCurrentVersion(dataDir))
	_, ok, _ := selfupdate.ReadPending(dataDir)
	require.False(t, ok)
}

func TestUpdateService_Check_NoDowngrade(t *testing.T) {
	dataDir := t.TempDir()
	conn := openUpdateTestDB(t, dataDir)

	// 当前跑开发版 1.4.7-dev.9，稳定通道最新只有 1.4.6：不允许降级，也不算有更新，等下一个稳定版发布
	version := "1.4.6"
	assetName := "krss-1.4.6-linux-" + runtime.GOARCH + ".tar.gz"
	pkg := buildUpdateTarball(t, fakeUpdateBinary(version, "stable1", "2026-12-01T00:00:00Z", "stable", db.SchemaVersion))
	manifest := staticManifest(t, staticManifestOpts{
		channel: "stable", version: version, commit: "stable1",
		builtAt: "2026-12-01T00:00:00Z", schema: db.SchemaVersion,
		assetName: assetName, pkg: pkg,
	})
	srv, _ := newStaticUpdateServer(t,
		map[string][]byte{"/stable/manifest.json": manifest},
		map[string][]byte{"/stable/" + assetName: pkg},
	)
	settings := newSettingsRepoStub()
	require.NoError(t, settings.Set(context.Background(), "update.channel", "stable"))

	svc := service.NewUpdateService(
		network.NewClientFactoryForTest(srv.Client()),
		service.WithUpdateBaseURL(srv.URL),
		service.WithUpdateSettingsRepo(settings),
		service.WithUpdateDataDir(dataDir),
		service.WithUpdateDB(conn),
		service.WithUpdateMode("managed"),
		service.WithUpdateArch(runtime.GOARCH),
		service.WithUpdateCurrentVersion("1.4.7-dev.9+abc1234"),
		service.WithUpdateCurrentBuild("dev0001", "2026-12-20T00:00:00Z", "dev"),
	)

	info, err := svc.Check(context.Background())
	require.NoError(t, err)
	require.Equal(t, "stable", info.Channel)
	require.False(t, info.HasUpdate, "稳定版 1.4.6 比当前开发版旧，只能等下一个稳定版")
	require.Equal(t, "1.4.6", info.TargetVersion)
	require.True(t, info.CurrentAheadOfChannel)

	err = svc.Apply(context.Background(), service.UpdateApplyOptions{})
	require.Error(t, err)
	require.True(t, errors.Is(err, service.ErrUpdateBlocked), "got %v", err)
	require.Contains(t, err.Error(), "up_to_date")
	require.Empty(t, selfupdate.ReadCurrentVersion(dataDir))
}

func TestUpdateService_Check_StaticDev_OlderThanStableIsNotUpdate(t *testing.T) {
	dataDir := t.TempDir()
	conn := openUpdateTestDB(t, dataDir)

	version := "1.4.7-dev.5+old555"
	assetName := "krss-" + version + "-linux-" + runtime.GOARCH + ".tar.gz"
	pkg := buildUpdateTarball(t, fakeUpdateBinary(version, "old555", "2026-12-25T10:00:00Z", "dev", db.SchemaVersion))
	manifest := staticManifest(t, staticManifestOpts{
		channel: "dev", version: version, commit: "old555",
		builtAt: "2026-12-25T10:00:00Z", schema: db.SchemaVersion,
		assetName: assetName, pkg: pkg,
	})
	srv, _ := newStaticUpdateServer(t,
		map[string][]byte{"/dev/manifest.json": manifest},
		map[string][]byte{"/dev/" + assetName: pkg},
	)
	settings := newSettingsRepoStub()
	require.NoError(t, settings.Set(context.Background(), "update.channel", "dev"))

	newSvc := func(builtAt string) service.UpdateService {
		return service.NewUpdateService(
			network.NewClientFactoryForTest(srv.Client()),
			service.WithUpdateBaseURL(srv.URL),
			service.WithUpdateSettingsRepo(settings),
			service.WithUpdateDataDir(dataDir),
			service.WithUpdateDB(conn),
			service.WithUpdateMode("managed"),
			service.WithUpdateArch(runtime.GOARCH),
			service.WithUpdateCurrentVersion("1.4.8"),
			service.WithUpdateCurrentBuild("stable8", builtAt, "stable"),
		)
	}

	// 当前稳定版 1.4.8 比开发通道的 1.4.7-dev.5 新：不算更新，也不允许 apply 降级。
	info, err := newSvc("2026-12-25T12:30:00Z").Check(context.Background())
	require.NoError(t, err)
	require.Equal(t, "dev", info.Channel)
	require.Equal(t, version, info.TargetVersion)
	require.False(t, info.HasUpdate)
	require.True(t, info.CurrentAheadOfChannel)

	err = newSvc("2026-12-25T12:30:00Z").Apply(context.Background(), service.UpdateApplyOptions{})
	require.Error(t, err)
	require.True(t, errors.Is(err, service.ErrUpdateBlocked), "got %v", err)
	require.Contains(t, err.Error(), "up_to_date")

	// 即使开发版构建时间更新，只要版本号仍低于当前稳定版，也不允许降级。
	info, err = newSvc("2026-12-25T09:00:00Z").Check(context.Background())
	require.NoError(t, err)
	require.False(t, info.HasUpdate)
}

func TestUpdateService_Check_StaticDev_Rules(t *testing.T) {
	version := "1.4.7-dev.20+new999"
	assetName := "krss-" + version + "-linux-" + runtime.GOARCH + ".tar.gz"
	pkg := buildUpdateTarball(t, fakeUpdateBinary(version, "new999", "2026-12-25T12:00:00Z", "dev", db.SchemaVersion))

	manifest := staticManifest(t, staticManifestOpts{
		channel: "dev", version: version, commit: "new999",
		builtAt: "2026-12-25T12:00:00Z", schema: db.SchemaVersion,
		assetName: assetName, pkg: pkg,
	})
	srv, _ := newStaticUpdateServer(t,
		map[string][]byte{"/dev/manifest.json": manifest},
		map[string][]byte{"/dev/" + assetName: pkg},
	)
	settings := newSettingsRepoStub()
	require.NoError(t, settings.Set(context.Background(), "update.channel", "dev"))

	newSvc := func(currentCommit, currentBuiltAt, arch string) service.UpdateService {
		return service.NewUpdateService(
			network.NewClientFactoryForTest(srv.Client()),
			service.WithUpdateBaseURL(srv.URL),
			service.WithUpdateSettingsRepo(settings),
			service.WithUpdateMode("managed"),
			service.WithUpdateArch(arch),
			service.WithUpdateCurrentVersion("1.4.7-dev.19+old111"),
			service.WithUpdateCurrentBuild(currentCommit, currentBuiltAt, "dev"),
		)
	}

	// 旧 commit + 旧构建时间 → 有更新
	info, err := newSvc("old111", "2026-12-24T12:00:00Z", runtime.GOARCH).Check(context.Background())
	require.NoError(t, err)
	require.True(t, info.HasUpdate)
	require.True(t, info.CanSelfUpdate)

	// commit 相同 → 不算更新（即使构建时间更新）
	info, err = newSvc("new999", "2026-12-24T12:00:00Z", runtime.GOARCH).Check(context.Background())
	require.NoError(t, err)
	require.False(t, info.HasUpdate)

	// 构建时间不晚于当前 → 不算更新
	info, err = newSvc("old111", "2026-12-26T00:00:00Z", runtime.GOARCH).Check(context.Background())
	require.NoError(t, err)
	require.False(t, info.HasUpdate)

	// 本机架构没有对应资产 → no_asset
	otherArch := "amd64"
	if runtime.GOARCH == "amd64" {
		otherArch = "arm64"
	}
	info, err = newSvc("old111", "2026-12-24T12:00:00Z", otherArch).Check(context.Background())
	require.NoError(t, err)
	require.False(t, info.AssetAvailable)
	require.False(t, info.CanSelfUpdate)
	require.Equal(t, "no_asset", info.BlockedReason)

	// 非容器托管（没有 KRSS_UPDATE_MODE=managed）→ not_managed
	unmanaged := service.NewUpdateService(
		network.NewClientFactoryForTest(srv.Client()),
		service.WithUpdateBaseURL(srv.URL),
		service.WithUpdateSettingsRepo(settings),
		service.WithUpdateCurrentVersion("1.4.6"),
		service.WithUpdateArch(runtime.GOARCH),
	)
	info, err = unmanaged.Check(context.Background())
	require.NoError(t, err)
	require.Equal(t, "not_managed", info.BlockedReason)
	require.False(t, info.CanSelfUpdate)
	require.Equal(t, "local", info.VersionSource)
}

func TestUpdateService_Check_GitHubDev(t *testing.T) {
	version := "1.4.7-dev.1234+abc1234"
	assetName := "krss-" + version + "-linux-" + runtime.GOARCH + ".tar.gz"
	pkg := buildUpdateTarball(t, fakeUpdateBinary(version, "abc1234", "2026-12-25T10:00:00Z", "dev", db.SchemaVersion))
	manifest := staticManifest(t, staticManifestOpts{
		channel: "dev", version: version, commit: "abc1234",
		builtAt: "2026-12-25T10:00:00Z", schema: db.SchemaVersion,
		assetName: assetName, pkg: pkg, notes: "dev build",
	})

	var srv *httptest.Server
	var releaseHits int32
	var listHits int32
	srv = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/repos/kue02/Krss/releases":
			// 列表里没有版本化开发版 prerelease → 回退旧版固定 tag develop。
			atomic.AddInt32(&listHits, 1)
			_, _ = w.Write([]byte("[]"))
		case "/repos/kue02/Krss/releases/tags/develop":
			atomic.AddInt32(&releaseHits, 1)
			require.Equal(t, "application/vnd.github+json", r.Header.Get("Accept"))
			_ = json.NewEncoder(w).Encode(map[string]any{
				"tag_name": "develop", "name": "develop", "prerelease": true,
				"html_url":     "https://github.com/kue02/Krss/releases/tag/develop",
				"published_at": "2026-12-25T10:00:00Z",
				"assets": []map[string]any{
					{"name": "manifest.json", "browser_download_url": srv.URL + "/assets/manifest.json", "size": len(manifest)},
					{"name": assetName, "browser_download_url": srv.URL + "/assets/" + assetName, "size": len(pkg)},
				},
			})
		case "/assets/manifest.json":
			_, _ = w.Write(manifest)
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(srv.Close)

	settings := newSettingsRepoStub()
	require.NoError(t, settings.Set(context.Background(), "update.channel", "dev"))

	svc := service.NewUpdateService(
		network.NewClientFactoryForTest(srv.Client()),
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
	require.Equal(t, "abc1234", info.LatestCommit)
	require.Equal(t, db.SchemaVersion, info.TargetSchemaVersion)
	require.True(t, info.AssetAvailable)
	require.True(t, info.CanSelfUpdate)
	require.Empty(t, info.BlockedReason)
	require.Equal(t, "https://github.com/kue02/Krss/releases/tag/develop", info.ReleaseURL)
	require.Len(t, info.Releases, 1)
	require.Contains(t, info.Releases[0].NotesHTML, "dev build")
	require.Equal(t, int32(1), atomic.LoadInt32(&listHits))
	require.Equal(t, int32(1), atomic.LoadInt32(&releaseHits))

	// 缓存生效：再查不重复请求 GitHub
	_, err = svc.Check(context.Background())
	require.NoError(t, err)
	require.Equal(t, int32(1), atomic.LoadInt32(&releaseHits))
}

func TestUpdateService_Check_GitHubDev_VersionedPrerelease(t *testing.T) {
	latestVersion := "1.4.8-dev.46+def5678"
	olderVersion := "1.4.8-dev.45+abc1234"
	assetName := "krss-" + latestVersion + "-linux-" + runtime.GOARCH + ".tar.gz"
	pkg := buildUpdateTarball(t, fakeUpdateBinary(latestVersion, "def5678", "2026-12-26T03:00:00Z", "dev", db.SchemaVersion))
	manifest := staticManifest(t, staticManifestOpts{
		channel: "dev", version: latestVersion, commit: "def5678",
		builtAt: "2026-12-26T03:00:00Z", schema: db.SchemaVersion,
		assetName: assetName, pkg: pkg,
		notes: "### Fixed\n\n- **角标修复**：[#19](https://github.com/kue02/Krss/issues/19)\n",
	})

	var srv *httptest.Server
	var listHits, legacyHits, assetManifestHits, browserAssetHits int32
	srv = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/repos/kue02/Krss/releases":
			atomic.AddInt32(&listHits, 1)
			require.Equal(t, "50", r.URL.Query().Get("per_page"))
			require.Equal(t, "application/vnd.github+json", r.Header.Get("Accept"))
			_ = json.NewEncoder(w).Encode([]map[string]any{
				{
					// 列表按创建时间倒序；故意把较旧版本排前面，验证按版本号选最新。
					"tag_name": "v" + olderVersion, "name": olderVersion, "prerelease": true,
					"html_url":     "https://github.com/kue02/Krss/releases/tag/v" + olderVersion,
					"published_at": "2026-12-26T02:00:00Z",
					"assets":       []map[string]any{{"id": 99, "name": "manifest.json", "browser_download_url": srv.URL + "/assets/old-manifest.json"}},
				},
				{
					"tag_name": "v" + latestVersion, "name": latestVersion, "prerelease": true,
					"html_url":     "https://github.com/kue02/Krss/releases/tag/v" + latestVersion,
					"published_at": "2026-12-26T03:00:00Z",
					"assets": []map[string]any{
						// browser_download_url 故意指向无法访问的 github.com：检查与下载都应改走
						// api.github.com 资产接口（本测试里是 srv.URL/repos/.../releases/assets/<id>）。
						{"id": 101, "name": "manifest.json", "browser_download_url": "https://github.com/kue02/Krss/releases/download/v" + latestVersion + "/manifest.json", "size": len(manifest)},
						{"id": 102, "name": assetName, "browser_download_url": "https://github.com/kue02/Krss/releases/download/v" + latestVersion + "/" + assetName, "size": len(pkg)},
					},
				},
				{
					"tag_name": "develop", "name": "develop", "prerelease": true,
					"html_url": "https://github.com/kue02/Krss/releases/tag/develop",
					"assets":   []map[string]any{{"name": "manifest.json", "browser_download_url": srv.URL + "/assets/legacy-manifest.json"}},
				},
				{
					"tag_name": "v1.4.7", "name": "v1.4.7", "prerelease": false,
					"html_url": "https://github.com/kue02/Krss/releases/tag/v1.4.7",
				},
			})
		case "/repos/kue02/Krss/releases/tags/develop":
			atomic.AddInt32(&legacyHits, 1)
			http.Error(w, "legacy develop should not be requested", http.StatusInternalServerError)
		case "/repos/kue02/Krss/releases/assets/101":
			atomic.AddInt32(&assetManifestHits, 1)
			require.Equal(t, "application/octet-stream", r.Header.Get("Accept"))
			_, _ = w.Write(manifest)
		case "/assets/manifest.json":
			atomic.AddInt32(&browserAssetHits, 1)
			http.Error(w, "browser_download_url must not be used for manifest", http.StatusBadGateway)
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(srv.Close)

	settings := newSettingsRepoStub()
	require.NoError(t, settings.Set(context.Background(), "update.channel", "dev"))

	svc := service.NewUpdateService(
		network.NewClientFactoryForTest(srv.Client()),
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
	require.Equal(t, latestVersion, info.LatestVersion)
	require.Equal(t, "def5678", info.LatestCommit)
	require.Equal(t, latestVersion, info.ReleaseName)
	require.Equal(t, "https://github.com/kue02/Krss/releases/tag/v"+latestVersion, info.ReleaseURL)
	// 开发版说明来自 manifest.notes 的 Markdown，必须渲染成标题 / 列表 / 加粗，不能原样露出 Markdown 源码。
	require.Contains(t, info.ReleaseNotesHTML, "<h3>Fixed</h3>")
	require.Contains(t, info.ReleaseNotesHTML, "<li><strong>角标修复</strong>")
	require.Contains(t, info.ReleaseNotesHTML, `<a href="https://github.com/kue02/Krss/issues/19">`)
	require.NotContains(t, info.ReleaseNotesHTML, "### Fixed")
	require.Equal(t, info.ReleaseNotesHTML, info.Releases[0].NotesHTML)
	require.True(t, info.CanSelfUpdate)
	require.Equal(t, int32(1), atomic.LoadInt32(&listHits))
	require.Equal(t, int32(0), atomic.LoadInt32(&legacyHits))
	require.Equal(t, int32(1), atomic.LoadInt32(&assetManifestHits))
	require.Equal(t, int32(0), atomic.LoadInt32(&browserAssetHits), "manifest 应走 API 资产接口而不是 github.com 的 browser_download_url")
	// 展示给界面的下载链接仍是浏览器可打开的 github.com 地址
	require.True(t, strings.HasPrefix(info.Assets[0].URL, "https://github.com/kue02/Krss/releases/download/"))

	// 缓存生效：再查不重复请求列表
	_, err = svc.Check(context.Background())
	require.NoError(t, err)
	require.Equal(t, int32(1), atomic.LoadInt32(&listHits))
}

func TestUpdateService_Apply_Guards(t *testing.T) {
	dataDir := t.TempDir()
	conn := openUpdateTestDB(t, dataDir) // user_version 69

	version := "1.4.7"
	assetName := "krss-1.4.7-linux-" + runtime.GOARCH + ".tar.gz"
	pkg := buildUpdateTarball(t, fakeUpdateBinary(version, "new1111", "2026-12-25T10:00:00Z", "stable", db.SchemaVersion))
	manifest := staticManifest(t, staticManifestOpts{
		channel: "stable", version: version, commit: "new1111",
		builtAt: "2026-12-25T10:00:00Z", schema: db.SchemaVersion,
		assetName: assetName, pkg: pkg,
	})
	srv, hits := newStaticUpdateServer(t,
		map[string][]byte{"/stable/manifest.json": manifest},
		map[string][]byte{"/stable/" + assetName: pkg},
	)
	settings := newSettingsRepoStub()

	// 1) 非托管模式：直接拒绝，且不打网络
	unmanaged := service.NewUpdateService(
		network.NewClientFactoryForTest(srv.Client()),
		service.WithUpdateBaseURL(srv.URL),
		service.WithUpdateSettingsRepo(settings),
		service.WithUpdateDataDir(dataDir),
		service.WithUpdateDB(conn),
		service.WithUpdateCurrentVersion("1.4.6"),
	)
	err := unmanaged.Apply(context.Background(), service.UpdateApplyOptions{})
	require.ErrorIs(t, err, service.ErrUpdateNotManaged)
	require.Equal(t, int32(0), atomic.LoadInt32(hits))

	// 2) 已是最新（静态源版本 == 当前版本）→ up_to_date
	sameManifest := staticManifest(t, staticManifestOpts{
		channel: "stable", version: "1.4.6", commit: "old0001",
		builtAt: "2026-12-01T00:00:00Z", schema: db.SchemaVersion,
		assetName: assetName, pkg: pkg,
	})
	srvSame, _ := newStaticUpdateServer(t,
		map[string][]byte{"/stable/manifest.json": sameManifest},
		map[string][]byte{"/stable/" + assetName: pkg},
	)
	upToDate := service.NewUpdateService(
		network.NewClientFactoryForTest(srvSame.Client()),
		service.WithUpdateBaseURL(srvSame.URL),
		service.WithUpdateSettingsRepo(settings),
		service.WithUpdateDataDir(dataDir),
		service.WithUpdateDB(conn),
		service.WithUpdateMode("managed"),
		service.WithUpdateArch(runtime.GOARCH),
		service.WithUpdateCurrentVersion("1.4.6"),
		service.WithUpdateCurrentBuild("old0001", "2026-12-01T00:00:00Z", "stable"),
	)
	err = upToDate.Apply(context.Background(), service.UpdateApplyOptions{})
	require.ErrorIs(t, err, service.ErrUpdateBlocked)
	require.Contains(t, err.Error(), "up_to_date")
}

func TestUpdateService_GitHub_CheckAndApplyViaAPIAssets(t *testing.T) {
	// GitHub 模式下检查与更新都不应碰 github.com：
	// manifest 走 /repos/.../releases/assets/<id>，运行包下载也走同一 API 资产接口；
	// 并且 Apply 复用刚检查成功的缓存，不再额外打一次 Release 列表（省匿名配额）。
	dataDir := t.TempDir()
	conn := openUpdateTestDB(t, dataDir)

	version := "1.4.7"
	assetName := "krss-1.4.7-linux-" + runtime.GOARCH + ".tar.gz"
	pkg := buildUpdateTarball(t, fakeUpdateBinary(version, "new7777", "2026-12-25T10:00:00Z", "stable", db.SchemaVersion))
	manifest := staticManifest(t, staticManifestOpts{
		channel: "stable", version: version, commit: "new7777",
		builtAt: "2026-12-25T10:00:00Z", schema: db.SchemaVersion,
		assetName: assetName, pkg: pkg,
	})

	var listHits, manifestHits, assetHits int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/repos/kue02/Krss/releases":
			atomic.AddInt32(&listHits, 1)
			require.Equal(t, "50", r.URL.Query().Get("per_page"))
			_ = json.NewEncoder(w).Encode([]map[string]any{
				{
					"tag_name": "v" + version, "name": "v" + version, "prerelease": false, "draft": false,
					"html_url":     "https://github.com/kue02/Krss/releases/tag/v" + version,
					"published_at": "2026-12-25T10:00:00Z",
					"body_html":    "<p>update</p>",
					"assets": []map[string]any{
						{"id": 201, "name": "manifest.json", "browser_download_url": "https://github.com/kue02/Krss/releases/download/v" + version + "/manifest.json", "size": len(manifest)},
						{"id": 202, "name": assetName, "browser_download_url": "https://github.com/kue02/Krss/releases/download/v" + version + "/" + assetName, "size": len(pkg)},
					},
				},
			})
		case "/repos/kue02/Krss/releases/assets/201":
			atomic.AddInt32(&manifestHits, 1)
			require.Equal(t, "application/octet-stream", r.Header.Get("Accept"))
			_, _ = w.Write(manifest)
		case "/repos/kue02/Krss/releases/assets/202":
			atomic.AddInt32(&assetHits, 1)
			require.Equal(t, "application/octet-stream", r.Header.Get("Accept"))
			_, _ = w.Write(pkg)
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(srv.Close)

	svc := service.NewUpdateService(
		network.NewClientFactoryForTest(srv.Client()),
		service.WithUpdateAPIBase(srv.URL),
		service.WithUpdateSettingsRepo(newSettingsRepoStub()),
		service.WithUpdateDataDir(dataDir),
		service.WithUpdateDB(conn),
		service.WithUpdateDBPath(filepath.Join(dataDir, "krss.db")),
		service.WithUpdateMode("managed"),
		service.WithUpdateArch(runtime.GOARCH),
		service.WithUpdateCurrentVersion("1.4.6"),
		service.WithUpdateCurrentBuild("old7777", "2026-12-01T00:00:00Z", "stable"),
		service.WithUpdateRestart(func() {}),
	)

	info, err := svc.Check(context.Background())
	require.NoError(t, err)
	require.True(t, info.HasUpdate)
	require.True(t, info.CanSelfUpdate)
	require.Equal(t, int32(1), atomic.LoadInt32(&listHits))
	require.Equal(t, int32(1), atomic.LoadInt32(&manifestHits))

	require.NoError(t, svc.Apply(context.Background(), service.UpdateApplyOptions{}))
	require.Eventually(t, func() bool {
		return selfupdate.ReadCurrentVersion(dataDir) == version
	}, 10*time.Second, 20*time.Millisecond)
	require.Equal(t, int32(1), atomic.LoadInt32(&listHits), "Apply 应复用检查缓存，不能再打一次 GitHub Release 列表")
	require.Equal(t, int32(1), atomic.LoadInt32(&assetHits), "运行包应从 API 资产接口下载一次")
}

func TestUpdateService_SetChannel_InvalidAndCacheCleared(t *testing.T) {
	dataDir := t.TempDir()
	conn := openUpdateTestDB(t, dataDir)
	version := "1.4.7"
	assetName := "krss-1.4.7-linux-" + runtime.GOARCH + ".tar.gz"
	pkg := buildUpdateTarball(t, fakeUpdateBinary(version, "new1111", "2026-12-25T10:00:00Z", "stable", db.SchemaVersion))
	manifest := staticManifest(t, staticManifestOpts{
		channel: "stable", version: version, commit: "new1111",
		builtAt: "2026-12-25T10:00:00Z", schema: db.SchemaVersion,
		assetName: assetName, pkg: pkg,
	})
	srv, hits := newStaticUpdateServer(t,
		map[string][]byte{"/stable/manifest.json": manifest},
		map[string][]byte{"/stable/" + assetName: pkg},
	)
	settings := newSettingsRepoStub()
	svc := service.NewUpdateService(
		network.NewClientFactoryForTest(srv.Client()),
		service.WithUpdateBaseURL(srv.URL),
		service.WithUpdateSettingsRepo(settings),
		service.WithUpdateDataDir(dataDir),
		service.WithUpdateDB(conn),
		service.WithUpdateMode("managed"),
		service.WithUpdateCurrentVersion("1.4.6"),
	)

	err := svc.SetChannel(context.Background(), "beta")
	require.ErrorIs(t, err, service.ErrInvalid)
	require.Empty(t, settings.data["update.channel"])

	_, err = svc.Check(context.Background())
	require.NoError(t, err)
	_, err = svc.Check(context.Background())
	require.NoError(t, err)
	require.Equal(t, int32(1), atomic.LoadInt32(hits))

	// 切通道清缓存：即使值没变也要重新检查
	require.NoError(t, svc.SetChannel(context.Background(), "stable"))
	_, err = svc.Check(context.Background())
	require.NoError(t, err)
	require.Equal(t, int32(2), atomic.LoadInt32(hits))
}

func TestUpdateService_Status_EmptyIsIdle(t *testing.T) {
	dataDir := t.TempDir()
	conn := openUpdateTestDB(t, dataDir)
	managed := service.NewUpdateService(
		network.NewClientFactoryForTest(&http.Client{}),
		service.WithUpdateDataDir(dataDir),
		service.WithUpdateDB(conn),
		service.WithUpdateMode("managed"),
		service.WithUpdateCurrentVersion("1.4.7"),
	)
	st, err := managed.Status(context.Background())
	require.NoError(t, err)
	require.Equal(t, selfupdate.StateIdle, st.State)
}

type stubUpdateProxyProvider struct {
	url string
}

func (p stubUpdateProxyProvider) GetProxyURL(ctx context.Context) string { return p.url }

func TestUpdateService_Apply_UseProxy(t *testing.T) {
	dataDir := t.TempDir()
	conn := openUpdateTestDB(t, dataDir)

	version := "1.4.7"
	assetName := "krss-1.4.7-linux-" + runtime.GOARCH + ".tar.gz"
	pkg := buildUpdateTarball(t, fakeUpdateBinary(version, "new1111", "2026-12-25T10:00:00Z", "stable", db.SchemaVersion))
	manifest := staticManifest(t, staticManifestOpts{
		channel: "stable", version: version, commit: "new1111",
		builtAt: "2026-12-25T10:00:00Z", schema: db.SchemaVersion,
		assetName: assetName, pkg: pkg,
	})
	var assetHits int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/stable/manifest.json":
			_, _ = w.Write(manifest)
		case "/stable/" + assetName:
			atomic.AddInt32(&assetHits, 1)
			_, _ = w.Write(pkg)
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(srv.Close)
	settings := newSettingsRepoStub()

	newSvc := func(provider service.UpdateProxyProvider) service.UpdateService {
		opts := []service.UpdateServiceOption{
			service.WithUpdateBaseURL(srv.URL),
			service.WithUpdateSettingsRepo(settings),
			service.WithUpdateDataDir(dataDir),
			service.WithUpdateDB(conn),
			service.WithUpdateDBPath(filepath.Join(dataDir, "krss.db")),
			service.WithUpdateMode("managed"),
			service.WithUpdateArch(runtime.GOARCH),
			service.WithUpdateCurrentVersion("1.4.6"),
			service.WithUpdateCurrentBuild("old1111", "2026-12-01T00:00:00Z", "stable"),
			service.WithUpdateRestart(func() {}),
		}
		if provider != nil {
			opts = append(opts, service.WithUpdateProxyProvider(provider))
		}
		return service.NewUpdateService(network.NewClientFactoryForTest(srv.Client()), opts...)
	}

	// 未启用 / 未配置代理：明确返回 proxy_unavailable，不能开始下载
	noProxy := newSvc(stubUpdateProxyProvider{})
	st, err := noProxy.Status(context.Background())
	require.NoError(t, err)
	require.False(t, st.ProxyAvailable)
	err = noProxy.Apply(context.Background(), service.UpdateApplyOptions{UseProxy: true})
	require.ErrorIs(t, err, service.ErrUpdateBlocked)
	require.Contains(t, err.Error(), "proxy_unavailable")
	require.Equal(t, int32(0), atomic.LoadInt32(&assetHits), "代理不可用时不应开始下载")

	// 有代理：允许使用代理下载并完成安装
	withProxy := newSvc(stubUpdateProxyProvider{url: "http://127.0.0.1:10808"})
	st, err = withProxy.Status(context.Background())
	require.NoError(t, err)
	require.True(t, st.ProxyAvailable)
	require.NoError(t, withProxy.Apply(context.Background(), service.UpdateApplyOptions{UseProxy: true}))
	require.Eventually(t, func() bool {
		return selfupdate.ReadCurrentVersion(dataDir) == version
	}, 10*time.Second, 20*time.Millisecond)
	require.Greater(t, atomic.LoadInt32(&assetHits), int32(0))
}

func TestUpdateService_Cancel(t *testing.T) {
	dataDir := t.TempDir()
	conn := openUpdateTestDB(t, dataDir)

	version := "1.4.7"
	assetName := "krss-1.4.7-linux-" + runtime.GOARCH + ".tar.gz"
	pkg := buildUpdateTarball(t, fakeUpdateBinary(version, "new2222", "2026-12-25T10:00:00Z", "stable", db.SchemaVersion))
	manifest := staticManifest(t, staticManifestOpts{
		channel: "stable", version: version, commit: "new2222",
		builtAt: "2026-12-25T10:00:00Z", schema: db.SchemaVersion,
		assetName: assetName, pkg: pkg,
	})
	started := make(chan struct{})
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/stable/manifest.json":
			_, _ = w.Write(manifest)
		case "/stable/" + assetName:
			w.Header().Set("Content-Length", strconv.Itoa(len(pkg)))
			flusher, _ := w.(http.Flusher)
			_, _ = w.Write(pkg[:16])
			if flusher != nil {
				flusher.Flush()
			}
			close(started)
			<-r.Context().Done()
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(srv.Close)

	svc := service.NewUpdateService(
		network.NewClientFactoryForTest(srv.Client()),
		service.WithUpdateBaseURL(srv.URL),
		service.WithUpdateSettingsRepo(newSettingsRepoStub()),
		service.WithUpdateDataDir(dataDir),
		service.WithUpdateDB(conn),
		service.WithUpdateDBPath(filepath.Join(dataDir, "krss.db")),
		service.WithUpdateMode("managed"),
		service.WithUpdateArch(runtime.GOARCH),
		service.WithUpdateCurrentVersion("1.4.6"),
		service.WithUpdateCurrentBuild("old2222", "2026-12-01T00:00:00Z", "stable"),
		service.WithUpdateRestart(func() {}),
	)
	require.NoError(t, svc.Apply(context.Background(), service.UpdateApplyOptions{}))
	select {
	case <-started:
	case <-time.After(5 * time.Second):
		t.Fatal("download did not start")
	}
	require.NoError(t, svc.Cancel(context.Background()))
	require.Eventually(t, func() bool {
		st, err := svc.Status(context.Background())
		return err == nil && st.State == selfupdate.StateIdle && st.Progress == 0
	}, 5*time.Second, 20*time.Millisecond)
	require.Empty(t, selfupdate.ReadCurrentVersion(dataDir), "取消后不能切换版本")

	err := svc.Cancel(context.Background())
	require.ErrorIs(t, err, service.ErrUpdateNotInProgress)

	unmanaged := service.NewUpdateService(
		network.NewClientFactoryForTest(srv.Client()),
		service.WithUpdateDataDir(dataDir),
		service.WithUpdateMode("local"),
	)
	err = unmanaged.Cancel(context.Background())
	require.ErrorIs(t, err, service.ErrUpdateNotManaged)
}

func TestUpdateService_Apply_UseProxy_ForcesManifestFetch(t *testing.T) {
	dataDir := t.TempDir()
	conn := openUpdateTestDB(t, dataDir)

	version := "1.4.7"
	assetName := "krss-1.4.7-linux-" + runtime.GOARCH + ".tar.gz"
	pkg := buildUpdateTarball(t, fakeUpdateBinary(version, "new3333", "2026-12-25T10:00:00Z", "stable", db.SchemaVersion))
	manifest := staticManifest(t, staticManifestOpts{
		channel: "stable", version: version, commit: "new3333",
		builtAt: "2026-12-25T10:00:00Z", schema: db.SchemaVersion,
		assetName: assetName, pkg: pkg,
	})

	var manifestHits, assetHits int32
	proxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !r.URL.IsAbs() {
			http.Error(w, "not a proxy request", http.StatusBadRequest)
			return
		}
		switch r.URL.Path {
		case "/stable/manifest.json":
			atomic.AddInt32(&manifestHits, 1)
			_, _ = w.Write(manifest)
		case "/stable/" + assetName:
			atomic.AddInt32(&assetHits, 1)
			_, _ = w.Write(pkg)
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(proxy.Close)

	// 静态源域名故意用不可解析的假域名：强制代理时 manifest 与资产都应由代理直接应答。
	svc := service.NewUpdateService(
		network.NewClientFactory(nil, nil),
		service.WithUpdateBaseURL("http://update-proxy.test"),
		service.WithUpdateSettingsRepo(newSettingsRepoStub()),
		service.WithUpdateDataDir(dataDir),
		service.WithUpdateDB(conn),
		service.WithUpdateDBPath(filepath.Join(dataDir, "krss.db")),
		service.WithUpdateMode("managed"),
		service.WithUpdateArch(runtime.GOARCH),
		service.WithUpdateCurrentVersion("1.4.6"),
		service.WithUpdateCurrentBuild("old3333", "2026-12-01T00:00:00Z", "stable"),
		service.WithUpdateRestart(func() {}),
		service.WithUpdateProxyProvider(stubUpdateProxyProvider{url: proxy.URL}),
	)
	require.NoError(t, svc.Apply(context.Background(), service.UpdateApplyOptions{UseProxy: true}))
	require.Eventually(t, func() bool {
		return selfupdate.ReadCurrentVersion(dataDir) == version
	}, 10*time.Second, 20*time.Millisecond)
	require.GreaterOrEqual(t, atomic.LoadInt32(&manifestHits), int32(1), "Apply 内部拉 manifest 必须走强制代理")
	require.GreaterOrEqual(t, atomic.LoadInt32(&assetHits), int32(1), "资产下载必须走强制代理")
}

func TestUpdateService_Apply_UseProxy_InvalidProxyURL(t *testing.T) {
	dataDir := t.TempDir()
	conn := openUpdateTestDB(t, dataDir)

	version := "1.4.7"
	assetName := "krss-1.4.7-linux-" + runtime.GOARCH + ".tar.gz"
	pkg := buildUpdateTarball(t, fakeUpdateBinary(version, "new4444", "2026-12-25T10:00:00Z", "stable", db.SchemaVersion))
	manifest := staticManifest(t, staticManifestOpts{
		channel: "stable", version: version, commit: "new4444",
		builtAt: "2026-12-25T10:00:00Z", schema: db.SchemaVersion,
		assetName: assetName, pkg: pkg,
	})
	var manifestHits int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/stable/manifest.json" {
			atomic.AddInt32(&manifestHits, 1)
			_, _ = w.Write(manifest)
			return
		}
		http.NotFound(w, r)
	}))
	t.Cleanup(srv.Close)

	svc := service.NewUpdateService(
		network.NewClientFactoryForTest(srv.Client()),
		service.WithUpdateBaseURL(srv.URL),
		service.WithUpdateSettingsRepo(newSettingsRepoStub()),
		service.WithUpdateDataDir(dataDir),
		service.WithUpdateDB(conn),
		service.WithUpdateDBPath(filepath.Join(dataDir, "krss.db")),
		service.WithUpdateMode("managed"),
		service.WithUpdateArch(runtime.GOARCH),
		service.WithUpdateCurrentVersion("1.4.6"),
		service.WithUpdateCurrentBuild("old4444", "2026-12-01T00:00:00Z", "stable"),
		service.WithUpdateRestart(func() {}),
		service.WithUpdateProxyProvider(stubUpdateProxyProvider{url: "://bad-proxy"}),
	)
	err := svc.Apply(context.Background(), service.UpdateApplyOptions{UseProxy: true})
	require.ErrorIs(t, err, service.ErrUpdateCheckFailed)
	require.Contains(t, err.Error(), "invalid forced proxy url")
	require.Equal(t, int32(0), atomic.LoadInt32(&manifestHits), "非法代理地址不得静默直连拉 manifest")
}
