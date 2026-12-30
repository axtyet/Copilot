package service_test

import (
	"archive/zip"
	"bytes"
	"context"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

type packageInstaller interface {
	InstallPackage(ctx context.Context, filename string, r io.ReaderAt, size int64, acknowledgeUnsigned bool) ([]plugin.CatalogItem, error)
}

type builtinStub struct{ meta plugin.Meta }

func (b builtinStub) Meta() plugin.Meta                          { return b.meta }
func (b builtinStub) Actions() []plugin.Action                   { return nil }
func (b builtinStub) SettingsSections() []plugin.SettingsSection { return nil }
func (b builtinStub) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (b builtinStub) FetchClassifiers() []plugin.FetchClassifier { return nil }

// buildPluginZip 造一个最小可安装插件包；files 的键是 zip 内路径。
func buildPluginZip(t *testing.T, files map[string]string) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for name, content := range files {
		w, err := zw.Create(name)
		require.NoError(t, err)
		_, err = w.Write([]byte(content))
		require.NoError(t, err)
	}
	require.NoError(t, zw.Close())
	return buf.Bytes()
}

func newUploadTestService(t *testing.T, pluginsDir string) (service.PluginService, *plugin.Registry, repository.SettingsRepository) {
	t.Helper()
	db := testutil.NewTestDB(t)
	pluginRepo := repository.NewPluginRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	reg := plugin.NewRegistry()
	host := service.NewPluginHost(reg, pluginRepo, pluginsDir,
		service.WithPluginReadyTimeout(50*time.Millisecond),
		service.WithPluginBackoff(10*time.Millisecond, 50*time.Millisecond),
		service.WithPluginStopGrace(50*time.Millisecond),
	)
	t.Cleanup(host.Stop)
	return service.NewPluginService(reg, pluginRepo, settingsRepo, service.WithPluginHost(host)), reg, settingsRepo
}

func TestInstallPackage_InstallsZipAndStaysDisabled(t *testing.T) {
	pluginsDir := t.TempDir()
	svc, _, _ := newUploadTestService(t, pluginsDir)
	payload := buildPluginZip(t, map[string]string{
		"plugin.json": `{"id":"hello-pack","name":"包里来的","version":"0.1.0","transport":"http","entrypoint":"./hello-pack","autostart":true}`,
		"hello-pack":  "#!/bin/sh\n",
	})
	items, err := svc.(packageInstaller).InstallPackage(context.Background(), "hello-pack.zip", bytes.NewReader(payload), int64(len(payload)), true)
	require.NoError(t, err)
	var found *plugin.CatalogItem
	for i := range items {
		if items[i].ID == "hello-pack" {
			found = &items[i]
		}
	}
	require.NotNil(t, found, "清单里应出现刚装的插件")
	require.False(t, found.Enabled, "新装插件必须默认停用")
	require.True(t, found.Transport == plugin.TransportHTTP)

	manifest, err := os.ReadFile(filepath.Join(pluginsDir, "hello-pack", "plugin.json"))
	require.NoError(t, err)
	require.Contains(t, string(manifest), `"hello-pack"`)
}

func TestInstallPackage_AllowsUnknownPermissionWord(t *testing.T) {
	svc, _, _ := newUploadTestService(t, t.TempDir())
	payload := buildPluginZip(t, map[string]string{
		"plugin.json": `{"id":"odd-pack","name":"怪词","version":"0.1.0","transport":"http","entrypoint":"./odd-pack","permissions":["feeds:read","comments.read"]}`,
		"odd-pack":    "#!/bin/sh\n",
	})
	items, err := svc.(packageInstaller).InstallPackage(context.Background(), "odd.zip", bytes.NewReader(payload), int64(len(payload)), true)
	require.NoError(t, err, "未知权限词只应标为未授权，不能拒装整包")
	var found *plugin.CatalogItem
	for i := range items {
		if items[i].ID == "odd-pack" {
			found = &items[i]
		}
	}
	require.NotNil(t, found)
	require.False(t, found.Enabled)

	// 内部词 settings 仍放行（插件读写自身设置用），已装/上传不拦。
	okPayload := buildPluginZip(t, map[string]string{
		"plugin.json":   `{"id":"settings-pack","name":"内部词","version":"0.1.0","transport":"http","entrypoint":"./settings-pack","permissions":["feeds:read","settings"]}`,
		"settings-pack": "#!/bin/sh\n",
	})
	_, err = svc.(packageInstaller).InstallPackage(context.Background(), "settings.zip", bytes.NewReader(okPayload), int64(len(okPayload)), true)
	require.NoError(t, err)
}

func TestInstallPackage_IconAssetResolution(t *testing.T) {
	pluginsDir := t.TempDir()
	svc, _, _ := newUploadTestService(t, pluginsDir)

	// 只有旧式图标名、没有包内图标文件：照常安装，图标留空（前端统一默认图标）。
	nameOnly := buildPluginZip(t, map[string]string{
		"plugin.json":    `{"id":"name-icon-pack","name":"旧图标名","version":"0.1.0","transport":"http","entrypoint":"./name-icon-pack","icon":"not-a-brand-icon"}`,
		"name-icon-pack": "#!/bin/sh\n",
	})
	items, err := svc.(packageInstaller).InstallPackage(context.Background(), "name-icon.zip", bytes.NewReader(nameOnly), int64(len(nameOnly)), true)
	require.NoError(t, err, "未知图标名不再拒装")
	found := findCatalogItem(items, "name-icon-pack")
	require.NotNil(t, found)
	require.Empty(t, found.Icon, "没有包内图标文件时 icon 为空，由前端统一默认图标")

	// 插件包内自带 icon.svg：安装后解析成公开图标地址，并能取到真实文件。
	withIcon := buildPluginZip(t, map[string]string{
		"plugin.json":     `{"id":"asset-icon-pack","name":"自带图标","version":"0.1.0","transport":"http","entrypoint":"./asset-icon-pack","icon":"icon.svg"}`,
		"asset-icon-pack": "#!/bin/sh\n",
		"icon.svg":        `<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 24 24"><circle cx="12" cy="12" r="10"/></svg>`,
	})
	items, err = svc.(packageInstaller).InstallPackage(context.Background(), "asset-icon.zip", bytes.NewReader(withIcon), int64(len(withIcon)), true)
	require.NoError(t, err)
	found = findCatalogItem(items, "asset-icon-pack")
	require.NotNil(t, found)
	require.Equal(t, "/api/plugin-icons/asset-icon-pack", found.Icon)
	iconFile, err := svc.(interface {
		PluginIconFile(string) (string, error)
	}).PluginIconFile("asset-icon-pack")
	require.NoError(t, err)
	require.FileExists(t, iconFile)
	raw, err := os.ReadFile(iconFile)
	require.NoError(t, err)
	require.Contains(t, string(raw), "<svg")

	// 越界路径不会解析成图标，但也不拒装。
	traversal := buildPluginZip(t, map[string]string{
		"plugin.json":      `{"id":"escape-icon-pack","name":"越界图标","version":"0.1.0","transport":"http","entrypoint":"./escape-icon-pack","icon":"../x.svg"}`,
		"escape-icon-pack": "#!/bin/sh\n",
	})
	items, err = svc.(packageInstaller).InstallPackage(context.Background(), "escape-icon.zip", bytes.NewReader(traversal), int64(len(traversal)), true)
	require.NoError(t, err)
	found = findCatalogItem(items, "escape-icon-pack")
	require.NotNil(t, found)
	require.Empty(t, found.Icon)
}

func findCatalogItem(items []plugin.CatalogItem, id string) *plugin.CatalogItem {
	for i := range items {
		if items[i].ID == id {
			return &items[i]
		}
	}
	return nil
}

func TestInstallPackage_RejectsIncompatibleHostVersion(t *testing.T) {
	svc, _, _ := newUploadTestService(t, t.TempDir())
	// 声明的最低宿主版本高于当前宿主：直接拒收，不落盘。
	payload := buildPluginZip(t, map[string]string{
		"plugin.json": `{"id":"future-pack","name":"要新宿主","version":"0.1.0","transport":"http","entrypoint":"./future-pack","minHostVersion":"99.0.0"}`,
		"future-pack": "#!/bin/sh\n",
	})
	_, err := svc.(packageInstaller).InstallPackage(context.Background(), "future.zip", bytes.NewReader(payload), int64(len(payload)), true)
	require.ErrorIs(t, err, service.ErrPluginIncompatibleHost)
	require.Contains(t, err.Error(), "99.0.0")
}

func TestInstallPackage_RejectsIncompatibleSDKVersion(t *testing.T) {
	svc, _, _ := newUploadTestService(t, t.TempDir())
	// 声明的 SDK 版本与宿主内置 SDK 对不上：直接拒收。
	payload := buildPluginZip(t, map[string]string{
		"plugin.json": `{"id":"sdk-pack","name":"新 SDK","version":"0.1.0","transport":"http","entrypoint":"./sdk-pack","sdkVersion":"1.0.0"}`,
		"sdk-pack":    "#!/bin/sh\n",
	})
	_, err := svc.(packageInstaller).InstallPackage(context.Background(), "sdk.zip", bytes.NewReader(payload), int64(len(payload)), true)
	require.ErrorIs(t, err, service.ErrPluginIncompatibleSDK)
}

func TestInstallPackage_RejectsPathTraversal(t *testing.T) {
	svc, _, _ := newUploadTestService(t, t.TempDir())
	payload := buildPluginZip(t, map[string]string{
		"plugin.json":   `{"id":"evil","name":"evil","version":"0.1.0","transport":"http","entrypoint":"./evil"}`,
		"../escape.txt": "x",
	})
	_, err := svc.(packageInstaller).InstallPackage(context.Background(), "evil.zip", bytes.NewReader(payload), int64(len(payload)), true)
	require.ErrorIs(t, err, service.ErrPluginPackageInvalid)
}

func TestInstallPackage_RejectsDuplicateAndBuiltinID(t *testing.T) {
	pluginsDir := t.TempDir()
	svc, reg, _ := newUploadTestService(t, pluginsDir)
	require.NoError(t, reg.Register(builtinStub{meta: plugin.Meta{ID: "builtin-x", Name: "内置", Builtin: true}}))
	payload := buildPluginZip(t, map[string]string{
		"plugin.json": `{"id":"builtin-x","name":"冒名","version":"0.1.0","transport":"http","entrypoint":"./x"}`,
		"x":           "#!/bin/sh\n",
	})
	_, err := svc.(packageInstaller).InstallPackage(context.Background(), "x.zip", bytes.NewReader(payload), int64(len(payload)), true)
	require.ErrorIs(t, err, service.ErrPluginPackageExists)

	require.NoError(t, os.MkdirAll(filepath.Join(pluginsDir, "dup"), 0o755))
	payload = buildPluginZip(t, map[string]string{
		"plugin.json": `{"id":"dup","name":"重复","version":"0.1.0","transport":"http","entrypoint":"./dup"}`,
		"dup":         "#!/bin/sh\n",
	})
	_, err = svc.(packageInstaller).InstallPackage(context.Background(), "dup.zip", bytes.NewReader(payload), int64(len(payload)), true)
	require.ErrorIs(t, err, service.ErrPluginPackageExists)
}

func TestInstallPackage_RejectsMissingEntrypoint(t *testing.T) {
	svc, _, _ := newUploadTestService(t, t.TempDir())
	payload := buildPluginZip(t, map[string]string{
		"plugin.json": `{"id":"noexe","name":"缺入口","version":"0.1.0","transport":"http","entrypoint":"./missing"}`,
	})
	_, err := svc.(packageInstaller).InstallPackage(context.Background(), "noexe.zip", bytes.NewReader(payload), int64(len(payload)), true)
	require.ErrorIs(t, err, service.ErrPluginPackageInvalid)
}

func TestInstallPackage_RejectsUnsupportedTransport(t *testing.T) {
	pluginsDir := t.TempDir()
	svc, _, _ := newUploadTestService(t, pluginsDir)
	payload := buildPluginZip(t, map[string]string{
		"plugin.json": `{"id":"grpc-pack","name":"rpc","version":"0.1.0","transport":"grpc","entrypoint":"./grpc-pack"}`,
		"grpc-pack":   "#!/bin/sh\n",
	})
	_, err := svc.(packageInstaller).InstallPackage(context.Background(), "grpc-pack.zip", bytes.NewReader(payload), int64(len(payload)), true)
	require.ErrorIs(t, err, service.ErrPluginPackageInvalid)
	_, statErr := os.Stat(filepath.Join(pluginsDir, "grpc-pack"))
	require.True(t, os.IsNotExist(statErr), "校验失败的包不能落盘留下孤儿目录")
}

func TestInstallPackage_RejectsDirectoryEntrypoint(t *testing.T) {
	svc, _, _ := newUploadTestService(t, t.TempDir())
	payload := buildPluginZip(t, map[string]string{
		"plugin.json": `{"id":"dir-entry","name":"目录入口","version":"0.1.0","transport":"http","entrypoint":"./bin"}`,
		"bin/x":       "x",
	})
	_, err := svc.(packageInstaller).InstallPackage(context.Background(), "dir-entry.zip", bytes.NewReader(payload), int64(len(payload)), true)
	require.ErrorIs(t, err, service.ErrPluginPackageInvalid)
}

func TestInstallPackage_SkipsFinderMetadataAndSetsExecutable(t *testing.T) {
	pluginsDir := t.TempDir()
	svc, _, _ := newUploadTestService(t, pluginsDir)
	payload := buildPluginZip(t, map[string]string{
		"pkg/plugin.json":        `{"id":"pkg","name":"包根目录","version":"0.1.0","transport":"http","entrypoint":"./pkg"}`,
		"pkg/pkg":                "#!/bin/sh\n",
		"__MACOSX/pkg/._pkg":     "junk",
		"__MACOSX/._plugin.json": "junk",
		".DS_Store":              "junk",
	})
	items, err := svc.(packageInstaller).InstallPackage(context.Background(), "pkg.zip", bytes.NewReader(payload), int64(len(payload)), true)
	require.NoError(t, err, "Finder 元数据不应让唯一顶层目录判定失败")
	var found bool
	for _, it := range items {
		if it.ID == "pkg" {
			found = true
		}
	}
	require.True(t, found)
	info, err := os.Stat(filepath.Join(pluginsDir, "pkg", "pkg"))
	require.NoError(t, err)
	require.NotZero(t, info.Mode().Perm()&0o111, "上传的入口必须补上可执行位")
}

func TestInstallPackage_RejectsSymlinkAndAbsolutePaths(t *testing.T) {
	svc, _, _ := newUploadTestService(t, t.TempDir())
	build := func(add func(*zip.Writer)) []byte {
		var buf bytes.Buffer
		zw := zip.NewWriter(&buf)
		w, err := zw.Create("plugin.json")
		require.NoError(t, err)
		_, err = w.Write([]byte(`{"id":"unsafe","name":"unsafe","version":"0.1.0","transport":"http","entrypoint":"./unsafe"}`))
		require.NoError(t, err)
		w, err = zw.Create("unsafe")
		require.NoError(t, err)
		_, err = w.Write([]byte("#!/bin/sh\n"))
		require.NoError(t, err)
		add(zw)
		require.NoError(t, zw.Close())
		return buf.Bytes()
	}

	symlinkPayload := build(func(zw *zip.Writer) {
		h := &zip.FileHeader{Name: "link", Method: zip.Store}
		h.SetMode(os.ModeSymlink | 0o777)
		w, err := zw.CreateHeader(h)
		require.NoError(t, err)
		_, err = w.Write([]byte("/etc/passwd"))
		require.NoError(t, err)
	})
	_, err := svc.(packageInstaller).InstallPackage(context.Background(), "symlink.zip", bytes.NewReader(symlinkPayload), int64(len(symlinkPayload)), true)
	require.ErrorIs(t, err, service.ErrPluginPackageInvalid)

	absPayload := build(func(zw *zip.Writer) {
		w, err := zw.Create("/absolute.txt")
		require.NoError(t, err)
		_, err = w.Write([]byte("x"))
		require.NoError(t, err)
	})
	_, err = svc.(packageInstaller).InstallPackage(context.Background(), "abs.zip", bytes.NewReader(absPayload), int64(len(absPayload)), true)
	require.ErrorIs(t, err, service.ErrPluginPackageInvalid)
}

func TestInstallPackage_RejectsOversizedPackage(t *testing.T) {
	svc, _, _ := newUploadTestService(t, t.TempDir())
	_, err := svc.(packageInstaller).InstallPackage(context.Background(), "huge.zip", bytes.NewReader([]byte{0}), (64<<20)+1, true)
	require.ErrorIs(t, err, service.ErrPluginPackageInvalid)
}

func TestInstallPackage_RejectsTooManyFiles(t *testing.T) {
	svc, _, _ := newUploadTestService(t, t.TempDir())
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	for i := 0; i < 2001; i++ {
		w, err := zw.Create(fmt.Sprintf("f/%04d.txt", i))
		require.NoError(t, err)
		_, err = w.Write([]byte("x"))
		require.NoError(t, err)
	}
	require.NoError(t, zw.Close())
	payload := buf.Bytes()
	_, err := svc.(packageInstaller).InstallPackage(context.Background(), "many.zip", bytes.NewReader(payload), int64(len(payload)), true)
	require.ErrorIs(t, err, service.ErrPluginPackageInvalid)
}

// TestInstallPackage_UnsignedUploadNeedsAck 未确认未签名包：warn 缺省策略下拒绝，不落盘。
func TestInstallPackage_UnsignedUploadNeedsAck(t *testing.T) {
	pluginsDir := t.TempDir()
	svc, _, _ := newUploadTestService(t, pluginsDir)
	payload := buildPluginZip(t, map[string]string{
		"plugin.json": `{"id":"ack-pack","name":"待确认","version":"0.1.0","transport":"http","entrypoint":"./ack-pack"}`,
		"ack-pack":    "#!/bin/sh\n",
	})
	_, err := svc.(packageInstaller).InstallPackage(context.Background(), "ack.zip", bytes.NewReader(payload), int64(len(payload)), false)
	require.ErrorIs(t, err, service.ErrPluginUploadNeedsAck)
	_, statErr := os.Stat(filepath.Join(pluginsDir, "ack-pack"))
	require.True(t, os.IsNotExist(statErr), "被拒包不能落盘")
}

// TestInstallPackage_EnforceRejectsUnsignedUpload 强制策略下未签名本地上传即使用户确认也拒绝。
func TestInstallPackage_EnforceRejectsUnsignedUpload(t *testing.T) {
	svc, _, settingsRepo := newUploadTestService(t, t.TempDir())
	require.NoError(t, settingsRepo.Set(context.Background(), "plugin.signing_policy", "enforce"))
	payload := buildPluginZip(t, map[string]string{
		"plugin.json":  `{"id":"enforce-pack","name":"强制策略","version":"0.1.0","transport":"http","entrypoint":"./enforce-pack"}`,
		"enforce-pack": "#!/bin/sh\n",
	})
	_, err := svc.(packageInstaller).InstallPackage(context.Background(), "enforce.zip", bytes.NewReader(payload), int64(len(payload)), true)
	require.ErrorIs(t, err, service.ErrPluginSignatureMissing)
}
