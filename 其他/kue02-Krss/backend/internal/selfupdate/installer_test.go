package selfupdate_test

import (
	"archive/tar"
	"bytes"
	"compress/gzip"
	"context"
	"crypto/sha256"
	"database/sql"
	"encoding/hex"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/db"
	"krss/backend/internal/selfupdate"
	"krss/backend/pkg/network"
)

// fakeServerScript 造一个能在本机直接执行的「krss-server」假二进制：只实现 --version。
func fakeServerScript(version, commit string, schema int) string {
	return fmt.Sprintf("#!/bin/sh\necho '{\"version\":%q,\"commit\":%q,\"builtAt\":\"2026-12-25T10:00:00Z\",\"channel\":\"dev\",\"schemaVersion\":%d}'\n",
		version, commit, schema)
}

type tarEntry struct {
	name string
	typ  byte
	body []byte
}

func buildTarGz(t *testing.T, entries []tarEntry) []byte {
	t.Helper()
	var buf bytes.Buffer
	gw := gzip.NewWriter(&buf)
	tw := tar.NewWriter(gw)
	for _, e := range entries {
		hdr := &tar.Header{
			Name:     e.name,
			Typeflag: e.typ,
			Mode:     0o755,
			Size:     int64(len(e.body)),
		}
		if e.typ == tar.TypeDir {
			hdr.Size = 0
			hdr.Mode = 0o755
		}
		require.NoError(t, tw.WriteHeader(hdr))
		if len(e.body) > 0 {
			_, err := tw.Write(e.body)
			require.NoError(t, err)
		}
	}
	require.NoError(t, tw.Close())
	require.NoError(t, gw.Close())
	return buf.Bytes()
}

func runtimePackage(t *testing.T, version, commit string, schema int) []byte {
	return buildTarGz(t, []tarEntry{
		{name: "krss-server", typ: tar.TypeReg, body: []byte(fakeServerScript(version, commit, schema))},
		{name: "dist/", typ: tar.TypeDir},
		{name: "dist/index.html", typ: tar.TypeReg, body: []byte("<!doctype html><html></html>")},
		{name: "dist/assets/app.js", typ: tar.TypeReg, body: []byte("console.log('krss')")},
	})
}

func TestExtractRuntimePackage(t *testing.T) {
	data := runtimePackage(t, "1.4.7", "abc1234", 69)
	archive := filepath.Join(t.TempDir(), "pkg.tar.gz")
	require.NoError(t, os.WriteFile(archive, data, 0o644))

	dest := filepath.Join(t.TempDir(), "out")
	require.NoError(t, os.MkdirAll(dest, 0o755))
	require.NoError(t, selfupdate.ExtractRuntimePackage(archive, dest))

	st, err := os.Stat(filepath.Join(dest, "krss-server"))
	require.NoError(t, err)
	require.Equal(t, "krss-server", st.Name())
	require.NotZero(t, st.Mode()&0o111, "krss-server 必须可执行")

	bv, err := selfupdate.CheckBinaryVersion(filepath.Join(dest, "krss-server"))
	require.NoError(t, err)
	require.Equal(t, "1.4.7", bv.Version)
	require.Equal(t, "abc1234", bv.Commit)
	require.Equal(t, 69, bv.SchemaVersion)

	_, err = os.Stat(filepath.Join(dest, "dist", "assets", "app.js"))
	require.NoError(t, err)

	// 缺 dist/index.html 要报错
	arch2 := filepath.Join(t.TempDir(), "pkg.tar.gz")
	require.NoError(t, os.WriteFile(arch2, buildTarGz(t, []tarEntry{
		{name: "krss-server", typ: tar.TypeReg, body: []byte(fakeServerScript("1.4.7", "abc", 69))},
	}), 0o644))
	require.Error(t, selfupdate.ExtractRuntimePackage(arch2, t.TempDir()))
}

func TestExtractRuntimePackage_RejectsUnsafeEntries(t *testing.T) {
	good := func(extra tarEntry) string {
		entries := []tarEntry{
			{name: "krss-server", typ: tar.TypeReg, body: []byte(fakeServerScript("1.4.7", "abc", 69))},
			{name: "dist/index.html", typ: tar.TypeReg, body: []byte("ok")},
			extra,
		}
		p := filepath.Join(t.TempDir(), "pkg.tar.gz")
		require.NoError(t, os.WriteFile(p, buildTarGz(t, entries), 0o644))
		return p
	}

	cases := []struct {
		name  string
		entry tarEntry
	}{
		{"parent traversal", tarEntry{name: "../evil.sh", typ: tar.TypeReg, body: []byte("x")}},
		{"absolute path", tarEntry{name: "/etc/cron.d/evil", typ: tar.TypeReg, body: []byte("x")}},
		{"nested traversal", tarEntry{name: "dist/../../evil", typ: tar.TypeReg, body: []byte("x")}},
		{"symlink", tarEntry{name: "dist/link", typ: tar.TypeSymlink, body: nil}},
		{"hardlink", tarEntry{name: "dist/link", typ: tar.TypeLink, body: nil}},
		{"unexpected file", tarEntry{name: "run.sh", typ: tar.TypeReg, body: []byte("x")}},
		{"nested server", tarEntry{name: "krss-server/evil", typ: tar.TypeReg, body: []byte("x")}},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			p := good(tc.entry)
			dest := t.TempDir()
			err := selfupdate.ExtractRuntimePackage(p, dest)
			require.Error(t, err)
			_, statErr := os.Stat(filepath.Join(dest, "dist", "link"))
			require.True(t, os.IsNotExist(statErr), "符号链接不能被创建")
		})
	}
}

func openTestDB(t *testing.T, dataDir string) *sql.DB {
	t.Helper()
	conn, err := db.Open(filepath.Join(dataDir, "krss.db"))
	require.NoError(t, err)
	t.Cleanup(func() { _ = conn.Close() })
	return conn
}

func waitFor(t *testing.T, timeout time.Duration, cond func() bool, msg string) {
	t.Helper()
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		if cond() {
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	t.Fatalf("timeout waiting for %s", msg)
}

func newTestInstaller(t *testing.T, dataDir string, conn *sql.DB, current string, restarted chan struct{}) *selfupdate.Installer {
	return selfupdate.NewInstaller(selfupdate.InstallerConfig{
		DataDir:        dataDir,
		CurrentVersion: current,
		DBPath:         filepath.Join(dataDir, "krss.db"),
		DB:             conn,
		Arch:           "arm64",
		AllowedHosts:   []string{"127.0.0.1"},
		AllowHTTP:      true,
		Restart: func() {
			select {
			case restarted <- struct{}{}:
			default:
			}
		},
	})
}

func TestInstaller_Apply_Success(t *testing.T) {
	dataDir := t.TempDir()
	conn := openTestDB(t, dataDir)

	version := "1.4.7-dev.9+abc1234"
	pkg := runtimePackage(t, version, "abc1234", 69)
	sum := sha256.Sum256(pkg)
	assetName := "krss-" + version + "-linux-arm64.tar.gz"
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/"+assetName {
			http.NotFound(w, r)
			return
		}
		_, _ = w.Write(pkg)
	}))
	t.Cleanup(srv.Close)

	manifest := selfupdate.Manifest{
		Channel:       "dev",
		Version:       version,
		Commit:        "abc1234",
		BuiltAt:       "2026-12-25T10:00:00Z",
		SchemaVersion: 69,
		Assets: []selfupdate.ManifestAsset{{
			Arch:   "arm64",
			Name:   assetName,
			Size:   int64(len(pkg)),
			SHA256: hex.EncodeToString(sum[:]),
		}},
	}
	plan := selfupdate.InstallPlan{
		Manifest: manifest,
		Asset:    manifest.Assets[0],
		AssetURL: srv.URL + "/" + assetName,
	}

	restarted := make(chan struct{}, 1)
	inst := newTestInstaller(t, dataDir, conn, "1.4.6", restarted)
	require.NoError(t, inst.Start(plan))

	select {
	case <-restarted:
	case <-time.After(10 * time.Second):
		t.Fatal("installer did not reach restart")
	}

	// 版本目录落位
	_, err := os.Stat(filepath.Join(selfupdate.VersionsDir(dataDir), version, "krss-server"))
	require.NoError(t, err)
	_, err = os.Stat(filepath.Join(selfupdate.VersionsDir(dataDir), version, "dist", "index.html"))
	require.NoError(t, err)

	// current 指针、pending、marker、备份
	require.Equal(t, version, selfupdate.ReadCurrentVersion(dataDir))
	pending, ok, err := selfupdate.ReadPending(dataDir)
	require.NoError(t, err)
	require.True(t, ok)
	require.Equal(t, "1.4.6", pending.From)
	require.Equal(t, version, pending.To)
	require.Equal(t, 0, pending.Attempt)
	require.FileExists(t, pending.Backup)
	require.FileExists(t, selfupdate.MarkerPath(dataDir))

	// 备份必须是一份完整可读的 SQLite 库（VACUUM INTO 一致性快照）
	backup, err := sql.Open("sqlite", pending.Backup)
	require.NoError(t, err)
	var backupSchema int
	require.NoError(t, backup.QueryRow(`PRAGMA user_version`).Scan(&backupSchema))
	require.Equal(t, db.SchemaVersion, backupSchema)
	_ = backup.Close()

	// 状态停在 restarting（等新版本启动后由 MarkBootSuccess 切回 idle）
	st := selfupdate.ReadStatus(dataDir)
	require.Equal(t, selfupdate.StateRestarting, st.State)
	require.Equal(t, 100, st.Progress)
	require.Equal(t, version, st.TargetVersion)

	// 模拟容器拉起新版本并确认
	selfupdate.MarkBootSuccess(dataDir)
	_, ok, err = selfupdate.ReadPending(dataDir)
	require.NoError(t, err)
	require.False(t, ok)
	res := selfupdate.ReadResult(dataDir)
	require.NotNil(t, res)
	require.Equal(t, selfupdate.ResultOK, res.Result)
	require.Equal(t, "1.4.6", res.From)
	require.Equal(t, version, res.To)
	require.Equal(t, selfupdate.StateIdle, selfupdate.ReadStatus(dataDir).State)
}

func TestInstaller_Apply_SHA256MismatchFailsWithoutSwitching(t *testing.T) {
	dataDir := t.TempDir()
	conn := openTestDB(t, dataDir)

	version := "1.4.7-dev.10+def5678"
	pkg := runtimePackage(t, version, "def5678", 69)
	assetName := "krss-" + version + "-linux-arm64.tar.gz"
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write(pkg)
	}))
	t.Cleanup(srv.Close)

	manifest := selfupdate.Manifest{
		Channel:       "dev",
		Version:       version,
		Commit:        "def5678",
		BuiltAt:       "2026-12-25T10:05:00Z",
		SchemaVersion: 69,
		Assets: []selfupdate.ManifestAsset{{
			Arch:   "arm64",
			Name:   assetName,
			Size:   int64(len(pkg)),
			SHA256: strings.Repeat("0", 64), // 错的哈希
		}},
	}
	restarted := make(chan struct{}, 1)
	inst := newTestInstaller(t, dataDir, conn, "1.4.6", restarted)
	require.NoError(t, inst.Start(selfupdate.InstallPlan{
		Manifest: manifest,
		Asset:    manifest.Assets[0],
		AssetURL: srv.URL + "/" + assetName,
	}))

	waitFor(t, 5*time.Second, func() bool {
		return selfupdate.ReadStatus(dataDir).State == selfupdate.StateFailed
	}, "failed state")
	st := selfupdate.ReadStatus(dataDir)
	require.Contains(t, st.Error, "sha256 mismatch")

	select {
	case <-restarted:
		t.Fatal("校验失败不能触发重启")
	default:
	}

	// 不能留下任何切换痕迹
	require.Empty(t, selfupdate.ReadCurrentVersion(dataDir))
	_, ok, _ := selfupdate.ReadPending(dataDir)
	require.False(t, ok)
	_, err := os.Stat(filepath.Join(selfupdate.VersionsDir(dataDir), version))
	require.True(t, os.IsNotExist(err))
	entries, err := os.ReadDir(selfupdate.VersionsDir(dataDir))
	require.NoError(t, err)
	for _, e := range entries {
		require.False(t, strings.HasPrefix(e.Name(), ".download-"), "临时下载文件应被清理")
	}
}

func TestInstaller_Start_RejectsBadURLAndMismatchedAsset(t *testing.T) {
	dataDir := t.TempDir()
	conn := openTestDB(t, dataDir)
	inst := newTestInstaller(t, dataDir, conn, "1.4.6", make(chan struct{}, 1))

	version := "1.4.7"
	pkg := runtimePackage(t, version, "abc", 69)
	sum := sha256.Sum256(pkg)
	asset := selfupdate.ManifestAsset{Arch: "arm64", Name: "pkg.tar.gz", Size: int64(len(pkg)), SHA256: hex.EncodeToString(sum[:])}
	manifest := selfupdate.Manifest{Channel: "stable", Version: version, Commit: "abc", SchemaVersion: 69, Assets: []selfupdate.ManifestAsset{asset}}

	// 主机不在白名单
	err := inst.Start(selfupdate.InstallPlan{Manifest: manifest, Asset: asset, AssetURL: "https://evil.example.com/pkg.tar.gz"})
	require.Error(t, err)
	require.Contains(t, err.Error(), "host not allowed")
	// 明文 HTTP 在白名单但未允许
	instStrict := selfupdate.NewInstaller(selfupdate.InstallerConfig{
		DataDir: dataDir, CurrentVersion: "1.4.6", DB: conn, Arch: "arm64",
		AllowedHosts: []string{"127.0.0.1"}, AllowHTTP: false,
		Restart: func() {},
	})
	err = instStrict.Start(selfupdate.InstallPlan{Manifest: manifest, Asset: asset, AssetURL: "http://127.0.0.1/pkg.tar.gz"})
	require.Error(t, err)
	require.Contains(t, err.Error(), "insecure")

	// 架构不匹配
	other := selfupdate.ManifestAsset{Arch: "amd64", Name: "pkg.tar.gz", Size: int64(len(pkg)), SHA256: asset.SHA256}
	manifest2 := manifest
	manifest2.Assets = []selfupdate.ManifestAsset{other}
	err = inst.Start(selfupdate.InstallPlan{Manifest: manifest2, Asset: other, AssetURL: "http://127.0.0.1/pkg.tar.gz"})
	require.Error(t, err)
}

func TestBackupDatabase(t *testing.T) {
	dataDir := t.TempDir()
	conn := openTestDB(t, dataDir)
	backupsDir := selfupdate.BackupsDir(dataDir)

	path, err := selfupdate.BackupDatabase(context.Background(), conn, backupsDir, "1.4.7-dev.9+abc1234")
	require.NoError(t, err)
	require.FileExists(t, path)
	require.True(t, strings.HasPrefix(filepath.Base(path), "krss-1.4.7-dev.9+abc1234-"))
	require.True(t, strings.HasSuffix(path, ".db"))

	snap, err := sql.Open("sqlite", path)
	require.NoError(t, err)
	defer snap.Close()
	var version int
	require.NoError(t, snap.QueryRow(`PRAGMA user_version`).Scan(&version))
	require.Equal(t, db.SchemaVersion, version)
}

type installerProxyProvider struct {
	proxyURL string
}

func (p installerProxyProvider) GetProxyURL(ctx context.Context) string { return p.proxyURL }
func (p installerProxyProvider) GetIPStack(ctx context.Context) string  { return "default" }

func TestInstaller_Apply_ForceProxyBypassesDirect(t *testing.T) {
	dataDir := t.TempDir()
	conn := openTestDB(t, dataDir)

	version := "1.4.7-dev.12+proxy001"
	pkg := runtimePackage(t, version, "proxy001", 69)
	sum := sha256.Sum256(pkg)
	assetName := "krss-" + version + "-linux-arm64.tar.gz"

	var proxyHits int32
	proxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !r.URL.IsAbs() {
			http.Error(w, "not a proxy request", http.StatusBadRequest)
			return
		}
		atomic.AddInt32(&proxyHits, 1)
		_, _ = w.Write(pkg)
	}))
	defer proxy.Close()

	var targetHits int32
	target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&targetHits, 1)
		_, _ = w.Write(pkg)
	}))
	defer target.Close()

	manifest := selfupdate.Manifest{
		Channel:       "dev",
		Version:       version,
		Commit:        "proxy001",
		BuiltAt:       "2026-12-25T10:10:00Z",
		SchemaVersion: 69,
		Assets: []selfupdate.ManifestAsset{{
			Arch:   "arm64",
			Name:   assetName,
			Size:   int64(len(pkg)),
			SHA256: hex.EncodeToString(sum[:]),
		}},
	}
	restarted := make(chan struct{}, 1)
	inst := selfupdate.NewInstaller(selfupdate.InstallerConfig{
		DataDir:        dataDir,
		CurrentVersion: "1.4.6",
		DBPath:         filepath.Join(dataDir, "krss.db"),
		DB:             conn,
		Arch:           "arm64",
		AllowedHosts:   []string{"127.0.0.1"},
		AllowHTTP:      true,
		ClientFactory:  network.NewClientFactory(installerProxyProvider{proxyURL: proxy.URL}, installerProxyProvider{proxyURL: proxy.URL}),
		Restart: func() {
			select {
			case restarted <- struct{}{}:
			default:
			}
		},
	})
	require.NoError(t, inst.Start(selfupdate.InstallPlan{
		Manifest:      manifest,
		Asset:         manifest.Assets[0],
		AssetURL:      target.URL + "/" + assetName,
		ForceProxyURL: proxy.URL,
	}))

	select {
	case <-restarted:
	case <-time.After(10 * time.Second):
		t.Fatal("installer did not reach restart via forced proxy")
	}
	require.Equal(t, version, selfupdate.ReadCurrentVersion(dataDir))
	require.Greater(t, atomic.LoadInt32(&proxyHits), int32(0))
	require.Equal(t, int32(0), atomic.LoadInt32(&targetHits), "强制代理时下载不应直连目标")
}

func TestInstaller_Cancel_DuringDownload(t *testing.T) {
	dataDir := t.TempDir()
	conn := openTestDB(t, dataDir)

	version := "1.4.7-dev.13+cancel01"
	pkg := runtimePackage(t, version, "cancel01", 69)
	sum := sha256.Sum256(pkg)
	assetName := "krss-" + version + "-linux-arm64.tar.gz"

	started := make(chan struct{})
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Length", strconv.Itoa(len(pkg)))
		flusher, _ := w.(http.Flusher)
		_, _ = w.Write(pkg[:16])
		if flusher != nil {
			flusher.Flush()
		}
		close(started)
		<-r.Context().Done()
	}))
	defer srv.Close()

	manifest := selfupdate.Manifest{
		Channel:       "dev",
		Version:       version,
		Commit:        "cancel01",
		BuiltAt:       "2026-12-25T10:15:00Z",
		SchemaVersion: 69,
		Assets: []selfupdate.ManifestAsset{{
			Arch:   "arm64",
			Name:   assetName,
			Size:   int64(len(pkg)),
			SHA256: hex.EncodeToString(sum[:]),
		}},
	}
	restarted := make(chan struct{}, 1)
	inst := newTestInstaller(t, dataDir, conn, "1.4.6", restarted)

	require.ErrorIs(t, inst.Cancel(), selfupdate.ErrInstallNotRunning)
	require.NoError(t, inst.Start(selfupdate.InstallPlan{
		Manifest: manifest,
		Asset:    manifest.Assets[0],
		AssetURL: srv.URL + "/" + assetName,
	}))
	select {
	case <-started:
	case <-time.After(5 * time.Second):
		t.Fatal("download did not start")
	}

	require.NoError(t, inst.Cancel())
	waitFor(t, 5*time.Second, func() bool { return !inst.Running() }, "installer stop")
	require.ErrorIs(t, inst.Cancel(), selfupdate.ErrInstallNotRunning)

	st := selfupdate.ReadStatus(dataDir)
	require.Equal(t, selfupdate.StateIdle, st.State)
	require.Empty(t, st.Error)
	require.Equal(t, 0, st.Progress)

	select {
	case <-restarted:
		t.Fatal("取消后不能触发重启")
	default:
	}
	require.Empty(t, selfupdate.ReadCurrentVersion(dataDir))
	_, ok, err := selfupdate.ReadPending(dataDir)
	require.NoError(t, err)
	require.False(t, ok)
	require.Nil(t, selfupdate.ReadResult(dataDir), "取消不是更新失败，不应写更新结果")
	entries, err := os.ReadDir(selfupdate.VersionsDir(dataDir))
	require.NoError(t, err)
	for _, e := range entries {
		require.False(t, strings.HasPrefix(e.Name(), ".download-"), "取消后临时下载文件应被清理")
	}
}

func proxyTestManifest(version, commit, assetName string, pkg []byte) selfupdate.Manifest {
	sum := sha256.Sum256(pkg)
	return selfupdate.Manifest{
		Channel:       "dev",
		Version:       version,
		Commit:        commit,
		BuiltAt:       "2026-12-25T10:20:00Z",
		SchemaVersion: 69,
		Assets: []selfupdate.ManifestAsset{{
			Arch:   "arm64",
			Name:   assetName,
			Size:   int64(len(pkg)),
			SHA256: hex.EncodeToString(sum[:]),
		}},
	}
}

func TestInstaller_ForceProxy_RedirectStaysOnProxy(t *testing.T) {
	dataDir := t.TempDir()
	conn := openTestDB(t, dataDir)

	version := "1.4.7-dev.14+redir001"
	pkg := runtimePackage(t, version, "redir001", 69)
	assetName := "krss-" + version + "-linux-arm64.tar.gz"
	manifest := proxyTestManifest(version, "redir001", assetName, pkg)

	var targetHits int32
	target := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&targetHits, 1)
		http.Error(w, "should not be hit directly", http.StatusBadGateway)
	}))
	defer target.Close()

	var proxyHits int32
	proxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !r.URL.IsAbs() {
			http.Error(w, "not a proxy request", http.StatusBadRequest)
			return
		}
		atomic.AddInt32(&proxyHits, 1)
		switch r.URL.Path {
		case "/start":
			// 302 到同一白名单域名下的另一个路径：第二跳也必须继续走强制代理。
			http.Redirect(w, r, target.URL+"/final", http.StatusFound)
		case "/final":
			_, _ = w.Write(pkg)
		default:
			http.NotFound(w, r)
		}
	}))
	defer proxy.Close()

	restarted := make(chan struct{}, 1)
	inst := selfupdate.NewInstaller(selfupdate.InstallerConfig{
		DataDir:        dataDir,
		CurrentVersion: "1.4.6",
		DBPath:         filepath.Join(dataDir, "krss.db"),
		DB:             conn,
		Arch:           "arm64",
		AllowedHosts:   []string{"127.0.0.1"},
		AllowHTTP:      true,
		ClientFactory:  network.NewClientFactory(installerProxyProvider{proxyURL: proxy.URL}, installerProxyProvider{proxyURL: proxy.URL}),
		Restart: func() {
			select {
			case restarted <- struct{}{}:
			default:
			}
		},
	})
	require.NoError(t, inst.Start(selfupdate.InstallPlan{
		Manifest:      manifest,
		Asset:         manifest.Assets[0],
		AssetURL:      target.URL + "/start",
		ForceProxyURL: proxy.URL,
	}))

	select {
	case <-restarted:
	case <-time.After(10 * time.Second):
		t.Fatal("installer did not reach restart via forced proxy")
	}
	require.Equal(t, version, selfupdate.ReadCurrentVersion(dataDir))
	require.Equal(t, int32(2), atomic.LoadInt32(&proxyHits), "初始请求与 302 第二跳都应走强制代理")
	require.Equal(t, int32(0), atomic.LoadInt32(&targetHits), "302 后仍不应直连目标")
}

func TestInstaller_ForceProxy_RedirectWhitelistEnforced(t *testing.T) {
	dataDir := t.TempDir()
	conn := openTestDB(t, dataDir)

	version := "1.4.7-dev.15+redirbad"
	pkg := runtimePackage(t, version, "redirbad", 69)
	assetName := "krss-" + version + "-linux-arm64.tar.gz"
	manifest := proxyTestManifest(version, "redirbad", assetName, pkg)

	var proxyHits int32
	proxy := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if !r.URL.IsAbs() {
			http.Error(w, "not a proxy request", http.StatusBadRequest)
			return
		}
		atomic.AddInt32(&proxyHits, 1)
		http.Redirect(w, r, "http://evil.example.com/pkg", http.StatusFound)
	}))
	defer proxy.Close()

	restarted := make(chan struct{}, 1)
	inst := selfupdate.NewInstaller(selfupdate.InstallerConfig{
		DataDir:        dataDir,
		CurrentVersion: "1.4.6",
		DBPath:         filepath.Join(dataDir, "krss.db"),
		DB:             conn,
		Arch:           "arm64",
		AllowedHosts:   []string{"127.0.0.1"},
		AllowHTTP:      true,
		ClientFactory:  network.NewClientFactory(installerProxyProvider{proxyURL: proxy.URL}, installerProxyProvider{proxyURL: proxy.URL}),
		Restart: func() {
			select {
			case restarted <- struct{}{}:
			default:
			}
		},
	})
	// 目标域名用 127.0.0.1 才过首跳白名单校验，由代理返回跳往非白名单域名的 302。
	require.NoError(t, inst.Start(selfupdate.InstallPlan{
		Manifest:      manifest,
		Asset:         manifest.Assets[0],
		AssetURL:      "http://127.0.0.1:1/start",
		ForceProxyURL: proxy.URL,
	}))

	waitFor(t, 5*time.Second, func() bool {
		st := selfupdate.ReadStatus(dataDir)
		return st.State == selfupdate.StateFailed
	}, "redirect to non-whitelisted host should fail")
	st := selfupdate.ReadStatus(dataDir)
	require.Contains(t, st.Error, "download host not allowed")
	require.Equal(t, int32(1), atomic.LoadInt32(&proxyHits), "非白名单跳转不应再发出第二跳请求")
	select {
	case <-restarted:
		t.Fatal("白名单拦截后不能重启")
	default:
	}
	require.Empty(t, selfupdate.ReadCurrentVersion(dataDir))
}

func TestInstaller_Apply_InvalidForcedProxyFails(t *testing.T) {
	dataDir := t.TempDir()
	conn := openTestDB(t, dataDir)

	version := "1.4.7-dev.16+badproxy"
	pkg := runtimePackage(t, version, "badproxy", 69)
	assetName := "krss-" + version + "-linux-arm64.tar.gz"
	manifest := proxyTestManifest(version, "badproxy", assetName, pkg)

	var hits int32
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&hits, 1)
		_, _ = w.Write(pkg)
	}))
	defer srv.Close()

	restarted := make(chan struct{}, 1)
	inst := newTestInstaller(t, dataDir, conn, "1.4.6", restarted)
	require.NoError(t, inst.Start(selfupdate.InstallPlan{
		Manifest:      manifest,
		Asset:         manifest.Assets[0],
		AssetURL:      srv.URL + "/" + assetName,
		ForceProxyURL: "://bad-proxy",
	}))

	waitFor(t, 5*time.Second, func() bool {
		return selfupdate.ReadStatus(dataDir).State == selfupdate.StateFailed
	}, "invalid forced proxy should fail install")
	st := selfupdate.ReadStatus(dataDir)
	require.Contains(t, st.Error, "invalid forced proxy url")
	require.Equal(t, int32(0), atomic.LoadInt32(&hits), "非法代理地址不得静默直连")
	select {
	case <-restarted:
		t.Fatal("非法代理地址不能重启")
	default:
	}
}

func TestInstaller_Cancel_IdleStatusMeansNotRunning(t *testing.T) {
	dataDir := t.TempDir()
	conn := openTestDB(t, dataDir)

	version := "1.4.7-dev.17+cancel02"
	pkg := runtimePackage(t, version, "cancel02", 69)
	assetName := "krss-" + version + "-linux-arm64.tar.gz"
	manifest := proxyTestManifest(version, "cancel02", assetName, pkg)

	started := make(chan struct{})
	slow := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Length", strconv.Itoa(len(pkg)))
		flusher, _ := w.(http.Flusher)
		_, _ = w.Write(pkg[:16])
		if flusher != nil {
			flusher.Flush()
		}
		close(started)
		<-r.Context().Done()
	}))
	defer slow.Close()

	fast := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write(pkg)
	}))
	defer fast.Close()

	restarted := make(chan struct{}, 1)
	inst := newTestInstaller(t, dataDir, conn, "1.4.6", restarted)
	require.NoError(t, inst.Start(selfupdate.InstallPlan{
		Manifest: manifest,
		Asset:    manifest.Assets[0],
		AssetURL: slow.URL + "/" + assetName,
	}))
	select {
	case <-started:
	case <-time.After(5 * time.Second):
		t.Fatal("download did not start")
	}
	require.NoError(t, inst.Cancel())
	waitFor(t, 5*time.Second, func() bool {
		return selfupdate.ReadStatus(dataDir).State == selfupdate.StateIdle
	}, "status idle after cancel")

	// 看到 idle 立刻重下：不能吃 ErrInstallInProgress（P1-3）。
	require.NoError(t, inst.Start(selfupdate.InstallPlan{
		Manifest: manifest,
		Asset:    manifest.Assets[0],
		AssetURL: fast.URL + "/" + assetName,
	}))
	select {
	case <-restarted:
	case <-time.After(10 * time.Second):
		t.Fatal("re-apply after cancel did not restart")
	}
	require.Equal(t, version, selfupdate.ReadCurrentVersion(dataDir))
}
