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
	"strings"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/db"
	"krss/backend/internal/selfupdate"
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
