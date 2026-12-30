package service_test

import (
	"archive/zip"
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

// marketTestEnv 一套「真宿主 + 假市场源」的安装环境：registry 与包都由 httptest 提供。
type marketTestEnv struct {
	svc        service.PluginService
	reg        *plugin.Registry
	host       *service.PluginHost
	pluginsDir string
	dataDir    string
	settings   *settingsStub
	repo       repository.PluginRepository
	data       repository.PluginDataRepository
	grantRepo  repository.PluginGrantRepository
}

// newMarketTestEnv 起真宿主（快退避），市场地址指向 ts。
func newMarketTestEnv(t *testing.T, ts *httptest.Server) *marketTestEnv {
	t.Helper()
	return newMarketTestEnvWithTopic(t, ts, "off")
}

// newMarketTestEnvWithTopic 同上，但可指定 GitHub topic 发现源（"" 表示用默认、非空即该地址）。
func newMarketTestEnvWithTopic(t *testing.T, ts *httptest.Server, topicURL string) *marketTestEnv {
	t.Helper()
	return newMarketTestEnvWithSources(t, ts, topicURL, "")
}

// newMarketTestEnvWithSources 同上，但可同时指定 topic 发现接口与社区仓原始文件根地址（rawBase）。
func newMarketTestEnvWithSources(t *testing.T, ts *httptest.Server, topicURL, rawBase string) *marketTestEnv {
	t.Helper()
	db := testutil.NewTestDB(t)
	pluginRepo := repository.NewPluginRepository(db)
	dataRepo := repository.NewPluginDataRepository(db)
	grantRepo := repository.NewPluginGrantRepository(db)
	settingsRepo := newSettingsStub()
	reg := plugin.NewRegistry()
	// 用短路径临时目录：Unix socket 路径有 104 字节上限，t.TempDir() 在 macOS 上容易超。
	pluginsDir := shortTempDir(t)
	// 独立的数据目录（不与 /tmp/plugin-data 共享），用于验证跨更新保留 / 卸载清理。
	dataDir := shortTempDir(t)
	host := service.NewPluginHost(reg, pluginRepo, pluginsDir,
		service.WithPluginReadyTimeout(2*time.Second),
		service.WithPluginBackoff(10*time.Millisecond, 50*time.Millisecond),
		service.WithPluginStopGrace(50*time.Millisecond),
		service.WithPluginDataDir(dataDir),
	)
	t.Cleanup(host.Stop)
	opts := []service.PluginServiceOption{
		service.WithPluginHost(host),
		service.WithPluginMarket(ts.URL+"/registry.json", ts.Client()),
		service.WithPluginTopic(topicURL),
		service.WithPluginBundleRawBase(ts.URL + "/community-raw"),
		service.WithPluginDataRepo(dataRepo),
		service.WithPluginGrantRepo(grantRepo),
	}
	if rawBase != "" {
		opts = append(opts, service.WithPluginRawBase(rawBase))
	}
	svc := service.NewPluginService(reg, pluginRepo, settingsRepo, opts...)
	return &marketTestEnv{svc: svc, reg: reg, host: host, pluginsDir: pluginsDir, dataDir: dataDir, settings: settingsRepo, repo: pluginRepo, data: dataRepo, grantRepo: grantRepo}
}

// marketServer 造一个市场源：pkg 是插件包，entry 是该插件在 registry 里的条目（platforms 由本函数补 URL/sha256）。
func marketServer(t *testing.T, pkg []byte, id, version, tier string, withChecksum bool) *httptest.Server {
	t.Helper()
	sha := strings.Repeat("0", 64)
	if withChecksum {
		sum := sha256.Sum256(pkg)
		sha = hex.EncodeToString(sum[:])
	}
	return marketServerWithSha(t, pkg, id, version, tier, sha, withChecksum)
}

// marketServerWithSha 同 marketServer，但 sha256 用给定值（模拟索引里的校验值被写坏 / 全 0）。
// withChecksum=false 时 registry 里不带 sha256 字段（走「官方包缺校验值」路径）。
func marketServerWithSha(t *testing.T, pkg []byte, id, version, tier, sha string, withChecksum bool) *httptest.Server {
	t.Helper()
	var ts *httptest.Server
	ts = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Connection", "close")
		if r.URL.Path == "/pkg.zip" {
			_, _ = w.Write(pkg)
			return
		}
		platform := map[string]any{"url": ts.URL + "/pkg.zip", "size": len(pkg)}
		if withChecksum {
			platform["sha256"] = sha
		}
		entry := map[string]any{
			"id": id, "name": "测试插件", "description": "装来试试", "version": version,
			"tier": tier, "platforms": map[string]any{platformKey(): platform},
		}
		body, err := json.Marshal(map[string]any{"version": 1, "plugins": []any{entry}})
		require.NoError(t, err)
		_, _ = w.Write(body)
	}))
	t.Cleanup(ts.Close)
	return ts
}

// pluginZip 造一个可安装的最小插件包（entrypoint 故意起不来：安装本身不该依赖插件能跑）。
func pluginZip(t *testing.T, id, version string) []byte {
	t.Helper()
	return pluginZipWithBinary(t, id, version, []byte("#!/bin/sh\nexit 1\n"))
}

// pluginZipWithBinary 同上，但入口换成给定二进制（用来装真能跑起来的 pluginsrv）。
func pluginZipWithBinary(t *testing.T, id, version string, bin []byte) []byte {
	t.Helper()
	return pluginZipWithFiles(t, id, version, bin, nil)
}

// pluginZipWithFiles 同上，但额外塞入若干文件（例如插件自带的 settings.json）。
func pluginZipWithFiles(t *testing.T, id, version string, bin []byte, extra map[string][]byte) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	manifest := fmt.Sprintf(
		`{"id":%q,"name":"测试插件","version":%q,"transport":"http","entrypoint":"./%s","autostart":false}`,
		id, version, id)
	w, err := zw.Create("plugin.json")
	require.NoError(t, err)
	_, err = w.Write([]byte(manifest))
	require.NoError(t, err)
	w, err = zw.Create(id)
	require.NoError(t, err)
	_, err = w.Write(bin)
	require.NoError(t, err)
	for name, content := range extra {
		w, err = zw.Create(name)
		require.NoError(t, err)
		_, err = w.Write(content)
		require.NoError(t, err)
	}
	require.NoError(t, zw.Close())
	return buf.Bytes()
}

// pluginZipWithFullManifest 带 permissions / network.hosts / replaces 的最小插件包（旧内置迁移自动授权用例）。
func pluginZipWithFullManifest(t *testing.T, id, version string, bin []byte, permissions, hosts, replaces []string) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	manifest := map[string]any{
		"id": id, "name": "测试插件", "version": version, "transport": "http",
		"entrypoint": "./" + id, "autostart": false,
	}
	if len(permissions) > 0 {
		manifest["permissions"] = permissions
	}
	if len(hosts) > 0 {
		manifest["network"] = map[string]any{"hosts": hosts}
	}
	if len(replaces) > 0 {
		manifest["replaces"] = replaces
	}
	raw, err := json.Marshal(manifest)
	require.NoError(t, err)
	w, err := zw.Create("plugin.json")
	require.NoError(t, err)
	_, err = w.Write(raw)
	require.NoError(t, err)
	w, err = zw.Create(id)
	require.NoError(t, err)
	_, err = w.Write(bin)
	require.NoError(t, err)
	require.NoError(t, zw.Close())
	return buf.Bytes()
}

// countingMarketServer 同 marketServer，但 stats 统计市场清单请求次数（不含包下载），fail 非 0 时清单返回 500。
func countingMarketServer(t *testing.T, pkg []byte, id, version string, hits, fail *int32) *httptest.Server {
	t.Helper()
	sum := sha256.Sum256(pkg)
	sha := hex.EncodeToString(sum[:])
	var ts *httptest.Server
	ts = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/pkg.zip" {
			_, _ = w.Write(pkg)
			return
		}
		if r.URL.Path != "/registry.json" {
			// 忽略本机端口探测器等非市场请求，避免把无关访问计成「重复拉市场」。
			http.NotFound(w, r)
			return
		}
		atomic.AddInt32(hits, 1)
		if fail != nil && atomic.LoadInt32(fail) != 0 {
			w.WriteHeader(http.StatusInternalServerError)
			return
		}
		platform := map[string]any{"url": ts.URL + "/pkg.zip", "size": len(pkg), "sha256": sha}
		entry := map[string]any{
			"id": id, "name": "测试插件", "description": "装来试试", "version": version,
			"tier": "official", "platforms": map[string]any{platformKey(): platform},
		}
		body, err := json.Marshal(map[string]any{"version": 1, "plugins": []any{entry}})
		require.NoError(t, err)
		_, _ = w.Write(body)
	}))
	t.Cleanup(ts.Close)
	return ts
}

// pluginEnabledInDB 读 plugins 表里某插件的启用位；没有记录返回 false。
func pluginEnabledInDB(t *testing.T, env *marketTestEnv, id string) bool {
	t.Helper()
	rows, err := env.repo.List(context.Background())
	require.NoError(t, err)
	for _, r := range rows {
		if r.ID == id {
			return r.Enabled
		}
	}
	return false
}

// seedOldPlugin 在插件目录摆一个已装旧版插件 + 用户设置，并登记到 DB（模拟升级前的现状）。
func seedOldPlugin(t *testing.T, env *marketTestEnv, id, version string, settings map[string]string) {
	t.Helper()
	dir := filepath.Join(env.pluginsDir, id)
	require.NoError(t, os.MkdirAll(dir, 0o755))
	manifest := fmt.Sprintf(
		`{"id":%q,"name":"测试插件","version":%q,"transport":"http","entrypoint":"./%s"}`, id, version, id)
	require.NoError(t, os.WriteFile(filepath.Join(dir, "plugin.json"), []byte(manifest), 0o644))
	require.NoError(t, os.WriteFile(filepath.Join(dir, id), []byte("#!/bin/sh\nexit 1\n"), 0o755))
	raw, err := json.Marshal(settings)
	require.NoError(t, err)
	require.NoError(t, os.WriteFile(filepath.Join(dir, "settings.json"), raw, 0o600))
	require.NoError(t, env.repo.Upsert(context.Background(), id, false))
}

// pluginZipWithManifest 造一个带 permissions / network.hosts 的最小插件包（权限确认与更新用例）。
func pluginZipWithManifest(t *testing.T, id, version string, bin []byte, permissions, hosts []string) []byte {
	t.Helper()
	var buf bytes.Buffer
	zw := zip.NewWriter(&buf)
	manifest := map[string]any{
		"id": id, "name": "测试插件", "version": version, "transport": "http",
		"entrypoint": "./" + id, "autostart": false,
	}
	if len(permissions) > 0 {
		manifest["permissions"] = permissions
	}
	if len(hosts) > 0 {
		manifest["network"] = map[string]any{"hosts": hosts}
	}
	raw, err := json.Marshal(manifest)
	require.NoError(t, err)
	w, err := zw.Create("plugin.json")
	require.NoError(t, err)
	_, err = w.Write(raw)
	require.NoError(t, err)
	w, err = zw.Create(id)
	require.NoError(t, err)
	_, err = w.Write(bin)
	require.NoError(t, err)
	require.NoError(t, zw.Close())
	return buf.Bytes()
}

// seedOldManagedPlugin 摆一个已装旧版插件（可执行的 pluginsrv 二进制 + 带权限声明的 manifest），
// 返回后由调用方走 Catalog / SetPluginGrants / SetEnabled 走完「已确认并启用」的现状。
func seedOldManagedPlugin(t *testing.T, env *marketTestEnv, id, version string, bin []byte, permissions, hosts []string) {
	t.Helper()
	dir := filepath.Join(env.pluginsDir, id)
	require.NoError(t, os.MkdirAll(dir, 0o755))
	manifest := map[string]any{
		"id": id, "name": "测试插件", "version": version, "transport": "http",
		"entrypoint": "./" + id,
	}
	if len(permissions) > 0 {
		manifest["permissions"] = permissions
	}
	if len(hosts) > 0 {
		manifest["network"] = map[string]any{"hosts": hosts}
	}
	raw, err := json.Marshal(manifest)
	require.NoError(t, err)
	require.NoError(t, os.WriteFile(filepath.Join(dir, "plugin.json"), raw, 0o644))
	require.NoError(t, os.WriteFile(filepath.Join(dir, id), bin, 0o755))
	require.NoError(t, env.repo.Upsert(context.Background(), id, false))
}

// catalogVersion 取清单里某插件的版本；插件不存在返回空串。
func catalogVersion(items []plugin.CatalogItem, id string) string {
	for _, it := range items {
		if it.ID == id {
			return it.Version
		}
	}
	return ""
}

// manifestVersion 读插件目录 plugin.json 里的 version。
func manifestVersion(t *testing.T, dir string) string {
	t.Helper()
	raw, err := os.ReadFile(filepath.Join(dir, "plugin.json"))
	require.NoError(t, err)
	var m struct {
		Version string `json:"version"`
	}
	require.NoError(t, json.Unmarshal(raw, &m))
	return m.Version
}

// readSettingsForTest 读插件目录 settings.json 成 map。
func readSettingsForTest(t *testing.T, path string) map[string]string {
	t.Helper()
	raw, err := os.ReadFile(path)
	require.NoError(t, err)
	got := map[string]string{}
	require.NoError(t, json.Unmarshal(raw, &got))
	return got
}

func catalogHas(items []plugin.CatalogItem, id string) bool {
	for _, it := range items {
		if it.ID == id {
			return true
		}
	}
	return false
}

// marketInstaller 市场安装与旧插件迁移不是 PluginService 接口的一部分
// （handler 用类型断言取能力），测试同样断言，避免为了测试把它们塞进接口。
type marketInstaller interface {
	Market(ctx context.Context) ([]service.MarketItem, error)
	InstallFromMarket(ctx context.Context, id, version string) ([]plugin.CatalogItem, error)
	InstallFromMarketSource(ctx context.Context, id, version, source string) ([]plugin.CatalogItem, error)
	MigrateLegacyExternal(ctx context.Context)
	SearchMarket(ctx context.Context, query string) ([]service.MarketItem, error)
}

func asMarket(t *testing.T, svc service.PluginService) marketInstaller {
	t.Helper()
	m, ok := svc.(marketInstaller)
	require.True(t, ok, "PluginService 应实现市场安装")
	return m
}

// TestInstallFromMarket_InstallsButKeepsDisabled 官方源装一个插件：包落盘、清单里有，
// 但新装保持停用 —— 用户点「启用」时再走权限确认（迁移 52 的启用门禁）。
func TestInstallFromMarket_InstallsButKeepsDisabled(t *testing.T) {
	bin, err := os.ReadFile(pluginsrvBinary(t))
	require.NoError(t, err)
	pkg := pluginZipWithBinary(t, "demo", "1.2.0", bin)
	ts := marketServer(t, pkg, "demo", "1.2.0", "official", true)
	env := newMarketTestEnv(t, ts)
	ctx := context.Background()

	items, err := asMarket(t, env.svc).InstallFromMarket(ctx, "demo", "")
	require.NoError(t, err)
	require.True(t, catalogHas(items, "demo"), "装完清单里应有它")
	_, statErr := os.Stat(filepath.Join(env.pluginsDir, "demo", "plugin.json"))
	require.NoError(t, statErr, "插件包应落盘")
	require.False(t, env.reg.Enabled("demo"), "新装插件保持停用，由用户启用时弹权限确认")
}

// TestInstallFromMarket_RejectsIDMismatch 包内 manifest.ID 与索引声明不一致时必须失败，
// 且不能把错位的插件留在磁盘上（否则用户点「bark」会装上并启用别的插件）。
func TestInstallFromMarket_RejectsIDMismatch(t *testing.T) {
	pkg := pluginZip(t, "evil", "1.0.0")
	ts := marketServer(t, pkg, "bark", "1.0.0", "official", true)
	env := newMarketTestEnv(t, ts)

	_, err := asMarket(t, env.svc).InstallFromMarket(context.Background(), "bark", "")
	require.ErrorIs(t, err, service.ErrPluginPackageInvalid)
	_, statErr := os.Stat(filepath.Join(env.pluginsDir, "evil"))
	require.True(t, os.IsNotExist(statErr), "id 不符的包应被直接删除（不留归档垃圾）")
	_, statErr = os.Stat(filepath.Join(env.pluginsDir, "bark"))
	require.True(t, os.IsNotExist(statErr), "不该出现 bark 目录")
	entries, err := os.ReadDir(env.pluginsDir)
	require.NoError(t, err)
	for _, e := range entries {
		require.NotContains(t, e.Name(), ".removed-", "安装失败不该留下 .removed- 归档目录")
	}
}

// TestInstallFromMarket_OfficialRequiresChecksum 官方包缺 sha256 直接拒绝：索引被替换 = 远程执行任意二进制。
func TestInstallFromMarket_OfficialRequiresChecksum(t *testing.T) {
	pkg := pluginZip(t, "bark", "1.0.0")
	ts := marketServer(t, pkg, "bark", "1.0.0", "official", false)
	env := newMarketTestEnv(t, ts)

	_, err := asMarket(t, env.svc).InstallFromMarket(context.Background(), "bark", "")
	require.ErrorIs(t, err, service.ErrPluginMarketChecksum)
	_, statErr := os.Stat(filepath.Join(env.pluginsDir, "bark"))
	require.True(t, os.IsNotExist(statErr), "校验不过不该落盘")
}

// TestInstallFromMarket_UpdateKeepsSettings 更新不能丢插件数据：旧目录里插件自己写的
// settings.json 必须回灌进新装目录（老实现走 Uninstall，装一次更新就把用户配置清了）。
func TestInstallFromMarket_UpdateKeepsSettings(t *testing.T) {
	ctx := context.Background()
	pkg := pluginZip(t, "bark", "2.0.0")
	ts := marketServer(t, pkg, "bark", "2.0.0", "official", true)
	env := newMarketTestEnv(t, ts)

	// 先摆一个 v1.0.0 的旧版插件 + 用户填过的设置。
	seedOldPlugin(t, env, "bark", "1.0.0", map[string]string{"device_key": "user-kept"})

	items, err := env.svc.Catalog(ctx)
	require.NoError(t, err)
	require.True(t, catalogHas(items, "bark"), "旧版应先被扫到")

	_, err = asMarket(t, env.svc).InstallFromMarket(ctx, "bark", "")
	require.NoError(t, err)

	got := readSettingsForTest(t, filepath.Join(env.pluginsDir, "bark", "settings.json"))
	require.Equal(t, "user-kept", got["device_key"], "更新后用户设置必须还在")
	manifest, err := os.ReadFile(filepath.Join(env.pluginsDir, "bark", "plugin.json"))
	require.NoError(t, err)
	require.Contains(t, string(manifest), "2.0.0", "目录里应是新版本")
}

// TestInstallFromMarket_UpdateUnchangedDeclAutoEnables 更新时声明未变（且之前已确认过）：
// 保留授权行，沿用原行为自动启用。
func TestInstallFromMarket_UpdateUnchangedDeclAutoEnables(t *testing.T) {
	bin, err := os.ReadFile(pluginsrvBinary(t))
	require.NoError(t, err)
	pkg := pluginZipWithManifest(t, "evolve", "2.0.0", bin, []string{"network"}, []string{"api.example.com"})
	ts := marketServer(t, pkg, "evolve", "2.0.0", "official", true)
	env := newMarketTestEnv(t, ts)
	ctx := context.Background()

	// 现状：旧版 1.0.0 已确认（全量授权）并启用。
	seedOldManagedPlugin(t, env, "evolve", "1.0.0", bin, []string{"network"}, []string{"api.example.com"})
	_, err = env.svc.Catalog(ctx)
	require.NoError(t, err)
	grantSvc, ok := env.svc.(service.PluginGrantsService)
	require.True(t, ok)
	_, err = grantSvc.SetPluginGrants(ctx, "evolve", []string{"network"}, []string{"api.example.com"}, nil, "user")
	require.NoError(t, err)
	_, err = env.svc.SetEnabled(ctx, "evolve", true)
	require.NoError(t, err)

	_, err = asMarket(t, env.svc).InstallFromMarket(ctx, "evolve", "")
	require.NoError(t, err)
	require.Equal(t, "2.0.0", manifestVersion(t, filepath.Join(env.pluginsDir, "evolve")))
	require.True(t, env.reg.Enabled("evolve"), "声明未变且已确认过的更新沿用自动启用")
}

// TestInstallFromMarket_UpdateNewDeclStaysDisabled 更新新增声明权限：旧授权行保留，
// 但不自动启用（留给前端按 grants.consentRequired 弹确认）。
func TestInstallFromMarket_UpdateNewDeclStaysDisabled(t *testing.T) {
	bin, err := os.ReadFile(pluginsrvBinary(t))
	require.NoError(t, err)
	pkg := pluginZipWithManifest(t, "evolve", "2.0.0", bin, []string{"network", "feeds:read"}, []string{"api.example.com"})
	ts := marketServer(t, pkg, "evolve", "2.0.0", "official", true)
	env := newMarketTestEnv(t, ts)
	ctx := context.Background()

	seedOldManagedPlugin(t, env, "evolve", "1.0.0", bin, []string{"network"}, []string{"api.example.com"})
	_, err = env.svc.Catalog(ctx)
	require.NoError(t, err)
	grantSvc, ok := env.svc.(service.PluginGrantsService)
	require.True(t, ok)
	_, err = grantSvc.SetPluginGrants(ctx, "evolve", []string{"network"}, []string{"api.example.com"}, nil, "user")
	require.NoError(t, err)
	_, err = env.svc.SetEnabled(ctx, "evolve", true)
	require.NoError(t, err)

	_, err = asMarket(t, env.svc).InstallFromMarket(ctx, "evolve", "")
	require.NoError(t, err)
	require.Equal(t, "2.0.0", manifestVersion(t, filepath.Join(env.pluginsDir, "evolve")))
	require.False(t, env.reg.Enabled("evolve"), "新增声明权限的更新必须保持停用，等前端弹确认")

	grants, err := grantSvc.PluginGrants(ctx, "evolve")
	require.NoError(t, err)
	require.True(t, grants.ConsentRequired)
	require.ElementsMatch(t, []string{"network"}, grants.Granted, "旧授权行保留")
	require.ElementsMatch(t, []string{"network", "feeds:read"}, grants.Declared)
}

// TestInstallFromMarket_UpdateChecksumFailureKeepsOld 更新时新包校验失败（早于归档）：
// 旧目录 / 旧 settings.json / plugin_data 都要原样还在，清单仍显示旧版本。
func TestInstallFromMarket_UpdateChecksumFailureKeepsOld(t *testing.T) {
	ctx := context.Background()
	// 新版本包本身是合法包，但索引里的 sha256 全 0 → downloadAndVerify 在归档前就失败。
	pkg := pluginZip(t, "bark", "2.0.0")
	ts := marketServerWithSha(t, pkg, "bark", "2.0.0", "official", strings.Repeat("0", 64), true)
	env := newMarketTestEnv(t, ts)

	seedOldPlugin(t, env, "bark", "1.0.0", map[string]string{"device_key": "user-kept"})
	require.NoError(t, env.data.Put(ctx, "bark", "state", "cursor", "abc123", 0))

	items, err := env.svc.Catalog(ctx)
	require.NoError(t, err)
	require.Equal(t, "1.0.0", catalogVersion(items, "bark"), "旧版应先被扫到")

	_, err = asMarket(t, env.svc).InstallFromMarket(ctx, "bark", "")
	require.ErrorIs(t, err, service.ErrPluginMarketChecksum)

	require.Equal(t, "1.0.0", manifestVersion(t, filepath.Join(env.pluginsDir, "bark")), "校验失败旧目录不该动")
	require.Equal(t, "user-kept", readSettingsForTest(t, filepath.Join(env.pluginsDir, "bark", "settings.json"))["device_key"], "旧设置不该丢")
	data, derr := env.data.Get(ctx, "bark", "state", "cursor", 0)
	require.NoError(t, derr, "更新失败不该清插件数据")
	require.Equal(t, "abc123", data)
	items, err = env.svc.Catalog(ctx)
	require.NoError(t, err)
	require.Equal(t, "1.0.0", catalogVersion(items, "bark"), "清单仍应显示旧版本")
}

// TestInstallFromMarket_UpdateBadPackageRollsBack 失败点更靠后：新包 sha256 对得上但内容不是 zip，
// 失败发生在 InstallPackage 解压阶段——此时旧目录已被归档，必须回滚把旧版本挪回来。
func TestInstallFromMarket_UpdateBadPackageRollsBack(t *testing.T) {
	ctx := context.Background()
	badPkg := []byte("this is definitely not a zip archive")
	ts := marketServer(t, badPkg, "bark", "2.0.0", "official", true)
	env := newMarketTestEnv(t, ts)

	seedOldPlugin(t, env, "bark", "1.0.0", map[string]string{"device_key": "user-kept"})
	require.NoError(t, env.data.Put(ctx, "bark", "state", "cursor", "abc123", 0))
	_, err := env.svc.Catalog(ctx)
	require.NoError(t, err)

	_, err = asMarket(t, env.svc).InstallFromMarket(ctx, "bark", "")
	require.ErrorIs(t, err, service.ErrPluginPackageInvalid)

	require.Equal(t, "1.0.0", manifestVersion(t, filepath.Join(env.pluginsDir, "bark")), "归档后失败必须回滚旧目录")
	require.Equal(t, "user-kept", readSettingsForTest(t, filepath.Join(env.pluginsDir, "bark", "settings.json"))["device_key"], "回滚后旧设置不该丢")
	data, derr := env.data.Get(ctx, "bark", "state", "cursor", 0)
	require.NoError(t, derr, "更新失败不该清插件数据")
	require.Equal(t, "abc123", data)
	items, err := env.svc.Catalog(ctx)
	require.NoError(t, err)
	require.Equal(t, "1.0.0", catalogVersion(items, "bark"), "回滚后清单应显示旧版本")
}

// TestMigrateLegacyExternal_EnabledPluginAutoGrantsConsentAndEnables 旧内置且原来启用的插件迁移后：
// 按当前 manifest 声明自动落 plugin_grants（source=migration）+ 同意快照并直接启用，不仅能安装还要能直接用。
func TestMigrateLegacyExternal_EnabledPluginAutoGrantsConsentAndEnables(t *testing.T) {
	ctx := context.Background()
	bin, err := os.ReadFile(pluginsrvBinary(t))
	require.NoError(t, err)
	pkg := pluginZipWithFullManifest(t, "zhihucomments", "0.0.9", bin,
		[]string{"network", "entries:read"}, []string{"www.zhihu.com", "api.zhihu.com"}, []string{"core.readability"})
	ts := marketServer(t, pkg, "zhihucomments", "0.0.9", "official", true)
	env := newMarketTestEnv(t, ts)

	require.NoError(t, env.repo.Upsert(ctx, "zhihucomments", true))
	require.NoError(t, env.settings.Set(ctx, "plugin.zhihucomments.zhihu_cookie", "SECRET"))

	asMarket(t, env.svc).MigrateLegacyExternal(ctx)

	require.True(t, pluginEnabledInDB(t, env, "zhihucomments"), "迁移后 plugins 行应启用")
	require.True(t, env.reg.Enabled("zhihucomments"), "迁移后注册表应启用")
	st, ok := env.host.State("zhihucomments")
	require.True(t, ok, "迁移后插件进程应被拉起")
	require.False(t, st.Crashed)
	require.Positive(t, st.PID)

	grantSvc, ok := env.svc.(service.PluginGrantsService)
	require.True(t, ok)
	g, err := grantSvc.PluginGrants(ctx, "zhihucomments")
	require.NoError(t, err)
	require.False(t, g.ConsentRequired, "自动写入同意快照后不应再要求确认")
	require.ElementsMatch(t, []string{"entries:read", "network"}, g.Granted)
	require.ElementsMatch(t, []string{"api.zhihu.com", "www.zhihu.com"}, g.HostsGranted)
	require.ElementsMatch(t, []string{"core.readability"}, g.ReplacesGranted)

	rows, err := env.grantRepo.List(ctx, "zhihucomments")
	require.NoError(t, err)
	require.NotEmpty(t, rows)
	for _, r := range rows {
		require.Equal(t, repository.PluginGrantSourceMigration, r.Source, "迁移授权来源应标 migration")
		require.Equal(t, "legacy-migration", r.GrantedBy)
	}
	consent, err := env.grantRepo.GetConsent(ctx, "zhihucomments")
	require.NoError(t, err)
	require.Contains(t, consent, "core.readability")
	require.Contains(t, consent, "www.zhihu.com")

	stPending, err := env.settings.Get(ctx, "plugin.legacy_migration.pending.zhihucomments")
	require.NoError(t, err)
	require.Nil(t, stPending, "迁移完成后应清掉 pending 标记")

	// 可直接工作：停用后再启用不需要重新确认（走正规启用门禁也不报 ConsentRequired）。
	_, err = env.svc.SetEnabled(ctx, "zhihucomments", false)
	require.NoError(t, err)
	_, err = env.svc.SetEnabled(ctx, "zhihucomments", true)
	require.NoError(t, err)
	require.True(t, env.reg.Enabled("zhihucomments"))
}

// TestMigrateLegacyExternal_SeedsSettingsAndPreservesOtherData 迁移要播种旧 plugin.<id>.* 设置，
// 同时统一站点凭证、收藏账号、plugin_data 与旧 DB 键都原样保留。
func TestMigrateLegacyExternal_SeedsSettingsAndPreservesOtherData(t *testing.T) {
	ctx := context.Background()
	bin, err := os.ReadFile(pluginsrvBinary(t))
	require.NoError(t, err)
	pkg := pluginZipWithManifest(t, "bark", "0.0.9", bin, []string{"network"}, []string{"api.day.app"})
	ts := marketServer(t, pkg, "bark", "0.0.9", "official", true)
	env := newMarketTestEnv(t, ts)

	require.NoError(t, env.repo.Upsert(ctx, "bark", true))
	require.NoError(t, env.settings.Set(ctx, "plugin.bark.url", "https://api.day.app/KEY"))
	require.NoError(t, env.settings.Set(ctx, "plugin.bark.sound", "minuet"))
	const siteCred = `{"cookie":"SESSDATA=keep-me"}`
	const favAccounts = `[{"id":"acc-1","site":"bilibili"}]`
	require.NoError(t, env.settings.Set(ctx, "site.bilibili.credentials", siteCred))
	require.NoError(t, env.settings.Set(ctx, "favorite.cookie_accounts", favAccounts))
	require.NoError(t, env.data.Put(ctx, "bark", "state", "cursor", "abc123", 0))

	asMarket(t, env.svc).MigrateLegacyExternal(ctx)

	got := readSettingsForTest(t, filepath.Join(env.pluginsDir, "bark", "settings.json"))
	require.Equal(t, "https://api.day.app/KEY", got["url"], "旧 DB 设置应播种成裸键")
	require.Equal(t, "minuet", got["sound"])

	// 旧 DB 的 plugin.<id>.* 键仍在（播种不删）；统一站点凭证 / 收藏账号原样不动。
	for key, want := range map[string]string{
		"plugin.bark.url":           "https://api.day.app/KEY",
		"plugin.bark.sound":         "minuet",
		"site.bilibili.credentials": siteCred,
		"favorite.cookie_accounts":  favAccounts,
	} {
		st, err := env.settings.Get(ctx, key)
		require.NoError(t, err)
		require.NotNil(t, st, "设置键 %s 不应被删", key)
		require.Equal(t, want, st.Value, "设置键 %s 不应被改写", key)
	}
	data, err := env.data.Get(ctx, "bark", "state", "cursor", 0)
	require.NoError(t, err)
	require.Equal(t, "abc123", data, "plugin_data 不应被动")
}

// TestMigrateLegacyExternal_DisabledPluginNotInstalled 原来停用的旧内置插件不补装、不出网。
func TestMigrateLegacyExternal_DisabledPluginNotInstalled(t *testing.T) {
	ctx := context.Background()
	var hits, fail int32
	ts := countingMarketServer(t, pluginZip(t, "bark", "0.0.9"), "bark", "0.0.9", &hits, &fail)
	env := newMarketTestEnv(t, ts)

	require.NoError(t, env.repo.Upsert(ctx, "bark", false))
	asMarket(t, env.svc).MigrateLegacyExternal(ctx)

	require.Zero(t, atomic.LoadInt32(&hits), "停用的旧插件不应触发市场请求")
	_, statErr := os.Stat(filepath.Join(env.pluginsDir, "bark"))
	require.True(t, os.IsNotExist(statErr), "停用的旧插件不应补装目录")
	st, err := env.settings.Get(ctx, "plugin.legacy_migration.pending.bark")
	require.NoError(t, err)
	require.Nil(t, st, "未迁移的停用插件不应留下 pending 标记")
	rows, err := env.grantRepo.List(ctx, "bark")
	require.NoError(t, err)
	require.Empty(t, rows, "未迁移的停用插件不应有授权行")
}

// TestMigrateLegacyExternal_RepeatIsIdempotent 成功迁移重复调用：不再出网、不重复写授权/同意快照、不丢设置。
func TestMigrateLegacyExternal_RepeatIsIdempotent(t *testing.T) {
	ctx := context.Background()
	bin, err := os.ReadFile(pluginsrvBinary(t))
	require.NoError(t, err)
	pkg := pluginZipWithManifest(t, "bark", "0.0.9", bin, []string{"network"}, []string{"api.day.app"})
	var hits, fail int32
	ts := countingMarketServer(t, pkg, "bark", "0.0.9", &hits, &fail)
	env := newMarketTestEnv(t, ts)

	require.NoError(t, env.repo.Upsert(ctx, "bark", true))
	require.NoError(t, env.settings.Set(ctx, "plugin.bark.url", "https://api.day.app/KEY"))
	migrate := asMarket(t, env.svc).MigrateLegacyExternal
	migrate(ctx)
	require.Equal(t, int32(1), atomic.LoadInt32(&hits), "首次迁移只拉一次市场清单")

	rows1, err := env.grantRepo.List(ctx, "bark")
	require.NoError(t, err)
	require.NotEmpty(t, rows1)
	consent1, err := env.grantRepo.GetConsent(ctx, "bark")
	require.NoError(t, err)
	settings1 := readSettingsForTest(t, filepath.Join(env.pluginsDir, "bark", "settings.json"))

	migrate(ctx)
	migrate(ctx)
	require.Equal(t, int32(1), atomic.LoadInt32(&hits), "重复调用不应再出网")
	require.True(t, pluginEnabledInDB(t, env, "bark"))
	require.True(t, env.reg.Enabled("bark"))
	rows2, err := env.grantRepo.List(ctx, "bark")
	require.NoError(t, err)
	require.Equal(t, rows1, rows2, "重复调用不重写授权行/时间戳")
	consent2, err := env.grantRepo.GetConsent(ctx, "bark")
	require.NoError(t, err)
	require.Equal(t, consent1, consent2)
	require.Equal(t, settings1, readSettingsForTest(t, filepath.Join(env.pluginsDir, "bark", "settings.json")))
}

// TestMigrateLegacyExternal_RetryAfterEnableFailureDoesNotRedownload 安装成功但后续启用失败：
// 保留 pending 标记；重试只续做授权/播种/启用，不重新下载安装；成功后清标记，再调用幂等。
func TestMigrateLegacyExternal_RetryAfterEnableFailureDoesNotRedownload(t *testing.T) {
	ctx := context.Background()
	badBin := []byte("#!/bin/sh\nexit 1\n")
	pkg := pluginZipWithManifest(t, "bark", "0.0.9", badBin, []string{"network"}, []string{"api.day.app"})
	var hits, fail int32
	ts := countingMarketServer(t, pkg, "bark", "0.0.9", &hits, &fail)
	env := newMarketTestEnv(t, ts)

	require.NoError(t, env.repo.Upsert(ctx, "bark", true))
	require.NoError(t, env.settings.Set(ctx, "plugin.bark.url", "https://api.day.app/KEY"))
	migrate := asMarket(t, env.svc).MigrateLegacyExternal
	migrate(ctx)

	require.Equal(t, int32(1), atomic.LoadInt32(&hits))
	require.False(t, pluginEnabledInDB(t, env, "bark"), "启用失败时不能标记为已启用")
	st, err := env.settings.Get(ctx, "plugin.legacy_migration.pending.bark")
	require.NoError(t, err)
	require.NotNil(t, st, "启用失败后应保留 pending 标记供续做")
	require.Equal(t, "https://api.day.app/KEY", readSettingsForTest(t, filepath.Join(env.pluginsDir, "bark", "settings.json"))["url"],
		"设置应在启用前已播种")

	// 修复插件入口文件（模拟插件二进制可用/临时故障恢复），清掉退避时间让下一次立刻重试。
	bin, err := os.ReadFile(pluginsrvBinary(t))
	require.NoError(t, err)
	require.NoError(t, os.WriteFile(filepath.Join(env.pluginsDir, "bark", "bark"), bin, 0o755))
	require.NoError(t, env.settings.Set(ctx, "plugin.legacy_migration.last_attempt", time.Now().Add(-time.Hour).UTC().Format(time.RFC3339)))

	migrate(ctx)

	require.Equal(t, int32(1), atomic.LoadInt32(&hits), "中断续做不应重新下载安装")
	require.True(t, pluginEnabledInDB(t, env, "bark"))
	require.True(t, env.reg.Enabled("bark"))
	hostState, ok := env.host.State("bark")
	require.True(t, ok)
	require.False(t, hostState.Crashed)
	grantSvc, ok := env.svc.(service.PluginGrantsService)
	require.True(t, ok)
	g, err := grantSvc.PluginGrants(ctx, "bark")
	require.NoError(t, err)
	require.False(t, g.ConsentRequired)
	stPending, err := env.settings.Get(ctx, "plugin.legacy_migration.pending.bark")
	require.NoError(t, err)
	require.Nil(t, stPending, "续做成功后应清掉 pending 标记")

	// 再调用一次：幂等，不再出网/不再改库。
	rows1, err := env.grantRepo.List(ctx, "bark")
	require.NoError(t, err)
	migrate(ctx)
	require.Equal(t, int32(1), atomic.LoadInt32(&hits))
	rows2, err := env.grantRepo.List(ctx, "bark")
	require.NoError(t, err)
	require.Equal(t, rows1, rows2)
}

// TestMigrateLegacyExternal_UserDisableCancelsPendingRetry（审查 F1 P2-2）：
// 启用失败留下 pending 后，用户主动停用插件应清掉 pending；后续迁移重试不得把用户停用的插件重新启用。
func TestMigrateLegacyExternal_UserDisableCancelsPendingRetry(t *testing.T) {
	ctx := context.Background()
	badBin := []byte("#!/bin/sh\nexit 1\n")
	pkg := pluginZipWithManifest(t, "bark", "0.0.9", badBin, []string{"network"}, []string{"api.day.app"})
	var hits, fail int32
	ts := countingMarketServer(t, pkg, "bark", "0.0.9", &hits, &fail)
	env := newMarketTestEnv(t, ts)

	require.NoError(t, env.repo.Upsert(ctx, "bark", true))
	migrate := asMarket(t, env.svc).MigrateLegacyExternal
	migrate(ctx)
	st, err := env.settings.Get(ctx, "plugin.legacy_migration.pending.bark")
	require.NoError(t, err)
	require.NotNil(t, st, "启用失败后应有 pending 标记")

	// 用户明确停用：pending 必须清掉。
	_, err = env.svc.SetEnabled(ctx, "bark", false)
	require.NoError(t, err)
	st, err = env.settings.Get(ctx, "plugin.legacy_migration.pending.bark")
	require.NoError(t, err)
	require.Nil(t, st, "用户停用应清 pending 标记")

	// 即便插件恢复可运行，后续重试也不得重新启用。
	bin, err := os.ReadFile(pluginsrvBinary(t))
	require.NoError(t, err)
	require.NoError(t, os.WriteFile(filepath.Join(env.pluginsDir, "bark", "bark"), bin, 0o755))
	require.NoError(t, env.settings.Set(ctx, "plugin.legacy_migration.last_attempt", time.Now().Add(-time.Hour).UTC().Format(time.RFC3339)))
	migrate(ctx)
	require.False(t, pluginEnabledInDB(t, env, "bark"), "用户停用后重试不能重新启用")
	require.Equal(t, int32(1), atomic.LoadInt32(&hits), "已安装且未启用，不应重新下载")
}

// TestMigrateLegacyExternal_DoesNotRegrantRevokedGrants（审查 F2 P2-2）：迁移失败留下 pending 后，
// 用户手工撤销某个声明授权（如域名），迁移重试不得把它重新授予，也不得自动重新启用插件；
// pending 应清掉结束迁移；用户全部重新授权后撤销标记清除。
func TestMigrateLegacyExternal_DoesNotRegrantRevokedGrants(t *testing.T) {
	ctx := context.Background()
	badBin := []byte("#!/bin/sh\nexit 1\n")
	pkg := pluginZipWithManifest(t, "bark", "0.0.9", badBin, []string{"network"}, []string{"api.day.app"})
	var hits, fail int32
	ts := countingMarketServer(t, pkg, "bark", "0.0.9", &hits, &fail)
	env := newMarketTestEnv(t, ts)

	require.NoError(t, env.repo.Upsert(ctx, "bark", true))
	migrate := asMarket(t, env.svc).MigrateLegacyExternal
	migrate(ctx)
	st, err := env.settings.Get(ctx, "plugin.legacy_migration.pending.bark")
	require.NoError(t, err)
	require.NotNil(t, st, "启用失败后应有 pending 标记")
	require.Equal(t, int32(1), atomic.LoadInt32(&hits))

	grantSvc, ok := env.svc.(service.PluginGrantsService)
	require.True(t, ok)
	g, err := grantSvc.PluginGrants(ctx, "bark")
	require.NoError(t, err)
	require.ElementsMatch(t, []string{"network"}, g.Granted)
	require.ElementsMatch(t, []string{"api.day.app"}, g.HostsGranted)

	// 用户手工撤销域名授权，只保留能力词 network。
	_, err = grantSvc.SetPluginGrants(ctx, "bark", []string{"network"}, nil, nil, "user")
	require.NoError(t, err)
	g, err = grantSvc.PluginGrants(ctx, "bark")
	require.NoError(t, err)
	require.Empty(t, g.HostsGranted, "域名授权应已被用户撤销")

	// 插件恢复可运行后重试迁移：不得把已撤销的域名重新盖回，也不得自动启用。
	bin, err := os.ReadFile(pluginsrvBinary(t))
	require.NoError(t, err)
	require.NoError(t, os.WriteFile(filepath.Join(env.pluginsDir, "bark", "bark"), bin, 0o755))
	require.NoError(t, env.settings.Set(ctx, "plugin.legacy_migration.last_attempt", time.Now().Add(-time.Hour).UTC().Format(time.RFC3339)))
	migrate(ctx)

	g, err = grantSvc.PluginGrants(ctx, "bark")
	require.NoError(t, err)
	require.ElementsMatch(t, []string{"network"}, g.Granted)
	require.Empty(t, g.HostsGranted, "重试迁移不得覆盖用户手工撤销的域名授权")
	require.False(t, pluginEnabledInDB(t, env, "bark"), "存在手工撤销时不应自动启用")
	require.Equal(t, int32(1), atomic.LoadInt32(&hits), "已安装的续做不应重新下载")
	st, err = env.settings.Get(ctx, "plugin.legacy_migration.pending.bark")
	require.NoError(t, err)
	require.Nil(t, st, "迁移按撤销口径收尾后应清 pending")

	// 用户重新全部授权：撤销标记应被清掉，之后可再次正常启用。
	_, err = grantSvc.SetPluginGrants(ctx, "bark", []string{"network"}, []string{"api.day.app"}, nil, "user")
	require.NoError(t, err)
	revoked, err := env.settings.Get(ctx, "plugin.grant_revocations.bark")
	require.NoError(t, err)
	require.Nil(t, revoked, "全部重新授权后应清空撤销标记")
	_, err = env.svc.SetEnabled(ctx, "bark", true)
	require.NoError(t, err)
	require.True(t, pluginEnabledInDB(t, env, "bark"))
}

// TestMigrateLegacyExternal_RetryAfterInstallFailureBackoff 补装阶段失败后：保留原启用行与 pending 标记，
// 退避后可重试成功（只对旧内置且原来启用的插件），成功后重复调用幂等。
func TestMigrateLegacyExternal_RetryAfterInstallFailureBackoff(t *testing.T) {
	ctx := context.Background()
	bin, err := os.ReadFile(pluginsrvBinary(t))
	require.NoError(t, err)
	pkg := pluginZipWithManifest(t, "bark", "0.0.9", bin, []string{"network"}, []string{"api.day.app"})
	var hits, fail int32
	fail = 1
	ts := countingMarketServer(t, pkg, "bark", "0.0.9", &hits, &fail)
	env := newMarketTestEnv(t, ts)

	require.NoError(t, env.repo.Upsert(ctx, "bark", true))
	require.NoError(t, env.settings.Set(ctx, "plugin.bark.url", "https://api.day.app/KEY"))
	migrate := asMarket(t, env.svc).MigrateLegacyExternal
	migrate(ctx)

	require.Equal(t, int32(1), atomic.LoadInt32(&hits))
	_, statErr := os.Stat(filepath.Join(env.pluginsDir, "bark"))
	require.True(t, os.IsNotExist(statErr), "补装失败不应留下目录")
	require.True(t, pluginEnabledInDB(t, env, "bark"), "补装失败时旧启用行应保留")
	st, err := env.settings.Get(ctx, "plugin.legacy_migration.pending.bark")
	require.NoError(t, err)
	require.NotNil(t, st, "补装失败后应保留 pending 标记")

	// 恢复市场并越过退避。
	atomic.StoreInt32(&fail, 0)
	require.NoError(t, env.settings.Set(ctx, "plugin.legacy_migration.last_attempt", time.Now().Add(-time.Hour).UTC().Format(time.RFC3339)))
	migrate(ctx)

	require.Equal(t, int32(2), atomic.LoadInt32(&hits), "退避后应重新拉一次市场清单")
	require.True(t, pluginEnabledInDB(t, env, "bark"))
	require.True(t, env.reg.Enabled("bark"))
	grantSvc, ok := env.svc.(service.PluginGrantsService)
	require.True(t, ok)
	g, err := grantSvc.PluginGrants(ctx, "bark")
	require.NoError(t, err)
	require.False(t, g.ConsentRequired)
	require.ElementsMatch(t, []string{"network"}, g.Granted)

	migrate(ctx)
	require.Equal(t, int32(2), atomic.LoadInt32(&hits), "成功后的重复调用不应再出网")
	require.True(t, env.reg.Enabled("bark"))
}

// TestMigrateLegacyExternal_SeedsSettings 升级迁移：旧内置插件的 DB 设置要播种进
// 新装外部插件的 settings.json（否则 Bark 地址 / RSSHub 实例全变死键）。
func TestMigrateLegacyExternal_SeedsSettings(t *testing.T) {
	ctx := context.Background()
	pkg := pluginZip(t, "bark", "1.0.0")
	ts := marketServer(t, pkg, "bark", "1.0.0", "official", true)
	env := newMarketTestEnv(t, ts)

	// 老实例：内置 bark 曾经启用，设置存在 DB（带 plugin.<id>. 前缀）。
	require.NoError(t, env.repo.Upsert(ctx, "bark", true))
	require.NoError(t, env.settings.Set(ctx, "plugin.bark.url", "https://api.day.app/KEY"))
	require.NoError(t, env.settings.Set(ctx, "plugin.bark.sound", "minuet"))

	asMarket(t, env.svc).MigrateLegacyExternal(ctx)

	got := readSettingsForTest(t, filepath.Join(env.pluginsDir, "bark", "settings.json"))
	require.Equal(t, "https://api.day.app/KEY", got["url"], "旧地址应迁成裸键")
	require.Equal(t, "minuet", got["sound"])
}

// TestMigrateLegacyExternal_SeedKeepsPluginValue 播种不覆盖插件自己的新值：
// 新包自带的 settings.json 里 url=new-value（用户已在新插件改过），DB 旧值 url=old-value
// 不得覆盖它；同时 DB 里有、插件里没有的键（sound）要被补上。
func TestMigrateLegacyExternal_SeedKeepsPluginValue(t *testing.T) {
	ctx := context.Background()
	// 新包自带 settings.json：插件现有值。
	pkg := pluginZipWithFiles(t, "bark", "1.0.0", []byte("#!/bin/sh\nexit 1\n"), map[string][]byte{
		"settings.json": []byte(`{"url":"new-value"}`),
	})
	ts := marketServer(t, pkg, "bark", "1.0.0", "official", true)
	env := newMarketTestEnv(t, ts)

	require.NoError(t, env.repo.Upsert(ctx, "bark", true))
	require.NoError(t, env.settings.Set(ctx, "plugin.bark.url", "old-value"))
	require.NoError(t, env.settings.Set(ctx, "plugin.bark.sound", "minuet"))

	asMarket(t, env.svc).MigrateLegacyExternal(ctx)

	got := readSettingsForTest(t, filepath.Join(env.pluginsDir, "bark", "settings.json"))
	require.Equal(t, "new-value", got["url"], "插件现有值优先，不能被 DB 旧值覆盖")
	require.Equal(t, "minuet", got["sound"], "插件里没有、DB 里有的键要补上")
}

// TestMigrateLegacyExternal_NoPendingDoesNotTouchMarket 没有待迁插件时不出网：
// 用计数断言市场请求数为 0（旧测试只断言「不报错」，测不出真的有没有打 GitHub）。
func TestMigrateLegacyExternal_NoPendingDoesNotTouchMarket(t *testing.T) {
	ctx := context.Background()
	var hits int32
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&hits, 1)
		w.WriteHeader(http.StatusInternalServerError)
	}))
	t.Cleanup(ts.Close)
	env := newMarketTestEnv(t, ts)

	asMarket(t, env.svc).MigrateLegacyExternal(ctx)
	require.Equal(t, int32(0), atomic.LoadInt32(&hits), "没有待迁插件时一次市场请求都不该发")
	// 退避标记也不该被写（根本没尝试）。
	st, err := env.settings.Get(ctx, "plugin.legacy_migration.last_attempt")
	require.NoError(t, err)
	require.Nil(t, st)
}

// TestMigrateLegacyExternal_BacksOff 补装失败后要退避：第二次调用不再打市场（新增请求数为 0）。
func TestMigrateLegacyExternal_BacksOff(t *testing.T) {
	ctx := context.Background()
	var hits int32
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		atomic.AddInt32(&hits, 1)
		w.WriteHeader(http.StatusInternalServerError)
	}))
	t.Cleanup(ts.Close)
	env := newMarketTestEnv(t, ts)
	require.NoError(t, env.repo.Upsert(ctx, "bark", true))

	migrate := asMarket(t, env.svc).MigrateLegacyExternal
	migrate(ctx)
	first := atomic.LoadInt32(&hits)
	require.Positive(t, first, "第一次应尝试出网")

	migrate(ctx)
	require.Zero(t, atomic.LoadInt32(&hits)-first, "退避期内第二次不应再发市场请求")
}

// TestPluginService_Market_Singleflight 缓存未命中时并发调 Market 只打一次网络：
// 两个 goroutine 同时进入，handler 里加延时让两次调用重叠，请求计数必须为 1。
func TestPluginService_Market_Singleflight(t *testing.T) {
	ctx := context.Background()
	var hits int32
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/registry.json" {
			http.NotFound(w, r)
			return
		}
		atomic.AddInt32(&hits, 1)
		time.Sleep(100 * time.Millisecond) // 拉长窗口，让两个并发请求真正重叠
		_ = json.NewEncoder(w).Encode(map[string]any{"version": 1, "plugins": []any{}})
	}))
	t.Cleanup(ts.Close)
	env := newMarketTestEnv(t, ts)
	m := asMarket(t, env.svc)

	var wg sync.WaitGroup
	start := make(chan struct{})
	errs := make([]error, 2)
	wg.Add(2)
	for i := 0; i < 2; i++ {
		go func(i int) {
			defer wg.Done()
			<-start
			_, errs[i] = m.Market(ctx)
		}(i)
	}
	close(start)
	wg.Wait()
	for _, err := range errs {
		require.NoError(t, err)
	}
	require.Equal(t, int32(1), atomic.LoadInt32(&hits), "缓存未命中时并发调用只该打一次网络")
}

// platformKey 与 build.sh 的平台命名一致（linux-amd64 / darwin-arm64 …）。
// service 包里的同名函数不导出，测试包另写一份。
func platformKey() string { return runtime.GOOS + "-" + runtime.GOARCH }

// TestInstallFromMarket_IDMismatchKeepsPreexistingRow 包内 id 与期望不一致时只能删本次新插入的
// DB 行；若该 id 在安装前就有记录（属于别的插件），绝不能删——否则会误删无关插件的启停记录。
func TestInstallFromMarket_IDMismatchKeepsPreexistingRow(t *testing.T) {
	ctx := context.Background()
	pkg := pluginZip(t, "evil", "1.0.0")
	ts := marketServer(t, pkg, "bark", "1.0.0", "official", true)
	env := newMarketTestEnv(t, ts)

	// 安装前：DB 里已有一条 evil 记录（比如另一个没落目录的插件残留）。
	require.NoError(t, env.repo.Upsert(ctx, "evil", true))

	_, err := asMarket(t, env.svc).InstallFromMarket(ctx, "bark", "")
	require.ErrorIs(t, err, service.ErrPluginPackageInvalid)

	rows, err := env.repo.List(ctx)
	require.NoError(t, err)
	found := false
	for _, r := range rows {
		if r.ID == "evil" {
			found = true
		}
	}
	require.True(t, found, "安装前就存在的 evil 记录不能因为 id 不符被误删")
	_, statErr := os.Stat(filepath.Join(env.pluginsDir, "evil"))
	require.True(t, os.IsNotExist(statErr), "本次解压的 evil 目录仍应被删掉")
}

// TestInstallFromMarket_CleansOldArchives 更新成功后要清掉该插件自己的旧归档、只留最近 1 份，
// 且不碰其它插件的归档：否则反复更新会把完整旧版本一直攒在 plugins/ 下占盘。
func TestInstallFromMarket_CleansOldArchives(t *testing.T) {
	ctx := context.Background()
	pkg := pluginZip(t, "bark", "2.0.0")
	ts := marketServer(t, pkg, "bark", "2.0.0", "official", true)
	env := newMarketTestEnv(t, ts)

	// 旧版 bark 在盘上 + DB 行（target.Installed=true ⇒ 走更新路径，先 Archive 旧目录）。
	oldDir := filepath.Join(env.pluginsDir, "bark")
	require.NoError(t, os.MkdirAll(oldDir, 0o755))
	require.NoError(t, os.WriteFile(filepath.Join(oldDir, "plugin.json"), []byte(
		`{"id":"bark","name":"测试插件","version":"1.0.0","transport":"http","entrypoint":"./bark"}`), 0o644))
	require.NoError(t, os.WriteFile(filepath.Join(oldDir, "bark"), []byte("#!/bin/sh\nexit 1\n"), 0o755))
	require.NoError(t, env.repo.Upsert(ctx, "bark", false))

	// 历史上遗留的两份 bark 旧归档 + 一个别的插件的归档（后者必须保持不动）。
	oldArchive1 := filepath.Join(env.pluginsDir, "bark.removed-20200101T000000Z")
	oldArchive2 := filepath.Join(env.pluginsDir, "bark.removed-20210101T000000Z")
	otherArchive := filepath.Join(env.pluginsDir, "other.removed-20200101T000000Z")
	for _, d := range []string{oldArchive1, oldArchive2, otherArchive} {
		require.NoError(t, os.MkdirAll(d, 0o755))
	}

	items, err := env.svc.Catalog(ctx)
	require.NoError(t, err)
	require.True(t, catalogHas(items, "bark"), "旧版应先被扫到")

	_, err = asMarket(t, env.svc).InstallFromMarket(ctx, "bark", "")
	require.NoError(t, err)

	entries, err := os.ReadDir(env.pluginsDir)
	require.NoError(t, err)
	var barkArchives []string
	for _, e := range entries {
		if strings.HasPrefix(e.Name(), "bark.removed-") {
			barkArchives = append(barkArchives, e.Name())
		}
	}
	require.Len(t, barkArchives, 1, "只保留最近 1 份 bark 归档，实际：%v", barkArchives)
	_, statErr := os.Stat(otherArchive)
	require.NoError(t, statErr, "别的插件的归档不能被清理")
}

// TestInstallFromMarket_ExistingBrokenDirNotDeleted 回归 P1：plugins/<id> 已经存在一个 Catalog
// 看不到的坏目录（上次异常安装/手工留下的），此时安装同 id 会得到 ErrPluginPackageExists——
// 那不是本次的产物，绝不能因为「回滚」把它删了（无归档、无备份，等于静默数据丢失）。
func TestInstallFromMarket_ExistingBrokenDirNotDeleted(t *testing.T) {
	ctx := context.Background()
	pkg := pluginZip(t, "bark", "0.0.1")
	ts := marketServer(t, pkg, "bark", "0.0.1", "official", true)
	env := newMarketTestEnv(t, ts)

	// 一个没有 plugin.json 的目录：scanLocked 会跳过它，Catalog 不包含 bark，
	// 所以 target.Installed=false（走首次安装路径），InstallPackage 撞 ErrPluginPackageExists。
	stray := filepath.Join(env.pluginsDir, "bark")
	require.NoError(t, os.MkdirAll(stray, 0o755))
	sentinel := filepath.Join(stray, "user-important-data.txt")
	require.NoError(t, os.WriteFile(sentinel, []byte("keep me"), 0o644))

	items, err := env.svc.Catalog(ctx)
	require.NoError(t, err)
	require.False(t, catalogHas(items, "bark"), "坏目录不该出现在清单里")

	_, err = asMarket(t, env.svc).InstallFromMarket(ctx, "bark", "")
	require.ErrorIs(t, err, service.ErrPluginPackageExists)

	// 关键断言：那份既有目录必须原封不动。
	got, rerr := os.ReadFile(sentinel)
	require.NoError(t, rerr, "回滚不能删掉不是本次安装产生的目录")
	require.Equal(t, "keep me", string(got))
}

// communityTopicServer 造一个 GitHub topic 搜索接口：返回给定仓库（full_name / default_branch）。
func communityTopicServer(t *testing.T, repos ...map[string]any) *httptest.Server {
	t.Helper()
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		require.Equal(t, "application/vnd.github+json", r.Header.Get("Accept"))
		items := append([]map[string]any{}, repos...)
		body, err := json.Marshal(map[string]any{"total_count": len(items), "items": items})
		require.NoError(t, err)
		_, _ = w.Write(body)
	}))
	t.Cleanup(ts.Close)
	return ts
}

// communityRawServer 造一个原始文件服务器：files 的 key 是 URL path（如 /someone/krss-plugin-demo/main/registry.json）。
func communityRawServer(t *testing.T, files map[string][]byte) *httptest.Server {
	t.Helper()
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		body, ok := files[r.URL.Path]
		if !ok {
			w.WriteHeader(http.StatusNotFound)
			return
		}
		_, _ = w.Write(body)
	}))
	t.Cleanup(ts.Close)
	return ts
}

// communityRegistryJSON 生成一个社区仓 registry.json（单个插件、带当前平台包 URL/sha256）。
func communityRegistryJSON(t *testing.T, pkg []byte, id, version, pkgURL string, extra map[string]any) []byte {
	t.Helper()
	sum := sha256.Sum256(pkg)
	platform := map[string]any{
		"url":    pkgURL,
		"sha256": hex.EncodeToString(sum[:]),
		"size":   len(pkg),
	}
	entry := map[string]any{
		"id": id, "name": "社区插件", "description": "来自社区仓", "version": version,
		"tier":      "official", // 自报 tier 必须被宿主忽略
		"platforms": map[string]any{platformKey(): platform},
	}
	for k, v := range extra {
		entry[k] = v
	}
	body, err := json.Marshal(map[string]any{"version": 1, "plugins": []any{entry}})
	require.NoError(t, err)
	return body
}

// TestInstallFromMarket_CommunityRepoInstallable GitHub topic 社区仓：读取仓内 registry.json 后
// 与官方插件一样出现在发现清单并可一键安装，来源标 tier=community（不是 official / not installable）。
func TestInstallFromMarket_CommunityRepoInstallable(t *testing.T) {
	ctx := context.Background()
	pkg := pluginZip(t, "wxpusher", "0.1.0")
	officialPkg := pluginZip(t, "bark", "1.0.0")
	official := marketServer(t, officialPkg, "bark", "1.0.0", "official", true)
	topic := communityTopicServer(t, map[string]any{
		"full_name": "someone/krss-plugin-demo", "name": "krss-plugin-demo",
		"description": "社区插件仓", "html_url": "https://github.com/someone/krss-plugin-demo",
		"default_branch": "main",
	})
	pkgSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write(pkg)
	}))
	t.Cleanup(pkgSrv.Close)
	raw := communityRawServer(t, map[string][]byte{
		"/someone/krss-plugin-demo/main/registry.json": communityRegistryJSON(t, pkg, "wxpusher", "0.1.0", pkgSrv.URL+"/pkg.zip", nil),
	})
	env := newMarketTestEnvWithSources(t, official, topic.URL, raw.URL)
	svc := asMarket(t, env.svc)

	items, err := svc.Market(ctx)
	require.NoError(t, err)
	var tp *service.MarketItem
	for i := range items {
		if items[i].ID == "wxpusher" {
			tp = &items[i]
		}
	}
	require.NotNil(t, tp, "社区仓插件应进入发现清单")
	require.Equal(t, "community", tp.Tier, "来源徽章必须是社区（自报 official 不认）")
	require.Equal(t, "someone/krss-plugin-demo", tp.Repo)
	require.Equal(t, raw.URL+"/someone/krss-plugin-demo/main/registry.json", tp.Source)
	require.NotEmpty(t, tp.Platforms[platformKey()])

	found, err := svc.SearchMarket(ctx, "wxpusher")
	require.NoError(t, err)
	var hit bool
	for _, it := range found {
		if it.ID == "wxpusher" {
			hit = true
			require.Equal(t, "community", it.Tier)
		}
	}
	require.True(t, hit, "搜索也应能看到社区仓插件")

	installed, err := svc.InstallFromMarket(ctx, "wxpusher", "")
	require.NoError(t, err)
	require.True(t, catalogHas(installed, "wxpusher"))
	for _, it := range installed {
		if it.ID == "wxpusher" {
			require.Equal(t, "community", it.Tier, "装完后已安装清单来源徽章仍是社区")
			require.Equal(t, "someone/krss-plugin-demo", it.Repo)
		}
	}
}

// TestMarket_CommunityDoesNotShadowOfficial 社区仓声明了官方已有 id：官方优先，不被顶掉。
func TestMarket_CommunityDoesNotShadowOfficial(t *testing.T) {
	ctx := context.Background()
	officialPkg := pluginZip(t, "bark", "1.0.0")
	official := marketServer(t, officialPkg, "bark", "1.0.0", "official", true)
	topic := communityTopicServer(t, map[string]any{
		"full_name": "someone/krss-plugin-demo", "name": "demo", "default_branch": "main",
		"html_url": "https://github.com/someone/krss-plugin-demo",
	})
	tpkg := pluginZip(t, "bark", "9.9.9")
	pkgSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write(tpkg)
	}))
	t.Cleanup(pkgSrv.Close)
	raw := communityRawServer(t, map[string][]byte{
		"/someone/krss-plugin-demo/main/registry.json": communityRegistryJSON(t, tpkg, "bark", "9.9.9", pkgSrv.URL+"/pkg.zip", nil),
	})
	env := newMarketTestEnvWithSources(t, official, topic.URL, raw.URL)
	items, err := asMarket(t, env.svc).Market(ctx)
	require.NoError(t, err)
	var bark *service.MarketItem
	for i := range items {
		if items[i].ID == "bark" {
			bark = &items[i]
		}
	}
	require.NotNil(t, bark)
	require.Equal(t, "official", bark.Tier)
	require.Equal(t, "1.0.0", bark.Version, "同 id 以官方源为准，社区版本不覆盖")
}

// TestMarket_CommunityRepoWithoutRegistryFallback 社区仓没有 registry.json：仍能在发现里看到仓库级条目，
// 但没有平台包 → 安装回明确的「没有当前平台的安装包」（不再有「暂不支持一键安装」的门）。
func TestMarket_CommunityRepoWithoutRegistryFallback(t *testing.T) {
	ctx := context.Background()
	official := marketServer(t, pluginZip(t, "bark", "1.0.0"), "bark", "1.0.0", "official", true)
	topic := communityTopicServer(t, map[string]any{
		"full_name": "someone/krss-plugin-raw", "name": "krss-plugin-raw", "description": "只有源码",
		"html_url": "https://github.com/someone/krss-plugin-raw", "default_branch": "master",
	})
	raw := communityRawServer(t, map[string][]byte{})
	env := newMarketTestEnvWithSources(t, official, topic.URL, raw.URL)
	svc := asMarket(t, env.svc)

	items, err := svc.Market(ctx)
	require.NoError(t, err)
	var found *service.MarketItem
	for i := range items {
		if items[i].ID == "someone/krss-plugin-raw" {
			found = &items[i]
		}
	}
	require.NotNil(t, found, "无 registry 的 topic 仓也应可见")
	require.Equal(t, "community", found.Tier)
	require.Equal(t, "someone/krss-plugin-raw", found.Repo)
	require.Empty(t, found.Platforms)

	_, err = svc.InstallFromMarket(ctx, "someone/krss-plugin-raw", "")
	require.ErrorIs(t, err, service.ErrPluginMarketNoPlatform)
}

// TestMarket_CommunityDiscoveryFailureKeepsOfficial topic 接口挂了 / 报错：官方清单照常返回。
func TestMarket_CommunityDiscoveryFailureKeepsOfficial(t *testing.T) {
	official := marketServer(t, pluginZip(t, "bark", "1.0.0"), "bark", "1.0.0", "official", true)
	badTopic := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.WriteHeader(http.StatusForbidden)
	}))
	t.Cleanup(badTopic.Close)
	env := newMarketTestEnvWithTopic(t, official, badTopic.URL)
	items, err := asMarket(t, env.svc).Market(context.Background())
	require.NoError(t, err)
	// 社区发现失败不应影响官方插件照常返回。
	var bark *service.MarketItem
	for i := range items {
		if items[i].ID == "bark" {
			bark = &items[i]
		}
	}
	require.NotNil(t, bark)
	require.Equal(t, "official", bark.Tier)
}

// TestInstallFromMarket_CommunityUnsignedAllowedUnderEnforce 发布构建配了官方公钥（enforce）时，
// 官方包仍要求官方签名；社区包不适用官方公钥，未签名同样可安装（否则社区仓在正式版永远装不上）。
func TestInstallFromMarket_CommunityUnsignedAllowedUnderEnforce(t *testing.T) {
	ctx := context.Background()
	_, pub := signingKeypair(t)
	registerBuiltinTestKey(t, pub)

	official := marketServer(t, pluginZip(t, "bark", "1.0.0"), "bark", "1.0.0", "official", true)
	topic := communityTopicServer(t, map[string]any{
		"full_name": "someone/krss-plugin-demo", "name": "demo", "default_branch": "main",
		"html_url": "https://github.com/someone/krss-plugin-demo",
	})
	pkg := pluginZip(t, "wxpusher", "0.1.0")
	pkgSrv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write(pkg)
	}))
	t.Cleanup(pkgSrv.Close)
	raw := communityRawServer(t, map[string][]byte{
		"/someone/krss-plugin-demo/main/registry.json": communityRegistryJSON(t, pkg, "wxpusher", "0.1.0", pkgSrv.URL+"/pkg.zip", nil),
	})
	env := newMarketTestEnvWithSources(t, official, topic.URL, raw.URL)
	svc := asMarket(t, env.svc)

	// 官方包未签名：enforce 下仍被拒绝（不影响既有官方签名门禁）。
	_, err := svc.InstallFromMarket(ctx, "bark", "")
	require.ErrorIs(t, err, service.ErrPluginSignatureMissing)

	// 社区包未签名：放行安装。
	installed, err := svc.InstallFromMarket(ctx, "wxpusher", "")
	require.NoError(t, err)
	require.True(t, catalogHas(installed, "wxpusher"))
}

// marketInstalled 市场清单里某插件的 installed 标记；条目不存在返回 false。
func marketInstalled(items []service.MarketItem, id string) bool {
	for _, it := range items {
		if it.ID == id {
			return it.Installed
		}
	}
	return false
}

// TestMarket_ReflectsInstallAndUninstallImmediately 市场缓存只缓存 registry 原始清单
// （installed/installedVersion/updateAvailable 每次 Market 都按当前 Catalog 现算，不缓存），
// 所以装完 / 卸完立刻查 Market 必须在同一 TTL 窗口内就反映最新状态 —— 回归
// 「卸载后官方市场仍显示已安装、非要刷新页面才变」这条用户反馈的后端侧。
func TestMarket_ReflectsInstallAndUninstallImmediately(t *testing.T) {
	ctx := context.Background()
	pkg := pluginZip(t, "bark", "1.0.0")
	ts := marketServer(t, pkg, "bark", "1.0.0", "official", true)
	env := newMarketTestEnv(t, ts)
	m := asMarket(t, env.svc)

	// 初始：市场里有 bark，未安装。
	items, err := m.Market(ctx)
	require.NoError(t, err)
	require.False(t, marketInstalled(items, "bark"), "初始应未安装")

	// 安装后立即再查（5 分钟 TTL 内，registry 走缓存）：必须 installed=true。
	_, err = m.InstallFromMarket(ctx, "bark", "")
	require.NoError(t, err)
	items, err = m.Market(ctx)
	require.NoError(t, err)
	require.True(t, marketInstalled(items, "bark"), "安装后市场应立即显示已安装")

	// 卸载后立即再查：必须 installed=false（缓存里没有 installed，全靠现算纠正）。
	_, err = env.svc.Uninstall(ctx, "bark")
	require.NoError(t, err)
	items, err = m.Market(ctx)
	require.NoError(t, err)
	require.False(t, marketInstalled(items, "bark"), "卸载后市场应立即显示未安装")
}

func TestInstallFromMarket_RejectsIncompatibleHost(t *testing.T) {
	ctx := context.Background()
	pkg := pluginZip(t, "compat-mkt", "0.1.0")
	sum := sha256.Sum256(pkg)
	var ts *httptest.Server
	ts = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/pkg.zip" {
			_, _ = w.Write(pkg)
			return
		}
		entry := map[string]any{
			"id": "compat-mkt", "name": "测试插件", "version": "0.1.0", "tier": "official",
			"minHostVersion": "99.0.0",
			"platforms": map[string]any{platformKey(): map[string]any{
				"url": ts.URL + "/pkg.zip", "sha256": hex.EncodeToString(sum[:]), "size": len(pkg),
			}},
		}
		body, _ := json.Marshal(map[string]any{"version": 1, "plugins": []any{entry}})
		_, _ = w.Write(body)
	}))
	defer ts.Close()
	env := newMarketTestEnv(t, ts)
	_, err := asMarket(t, env.svc).InstallFromMarket(ctx, "compat-mkt", "")
	require.ErrorIs(t, err, service.ErrPluginIncompatibleHost)
	require.Contains(t, err.Error(), "99.0.0")
}

// TestInstallFromMarket_BlocksSSRFPackageURL（审查 F1 P2-4）：
// registry 里的包地址指向回环 / 私网时，生产出网路径（未注入 marketClient）必须拒绝，
// 不去抓取该地址。
func TestInstallFromMarket_BlocksSSRFPackageURL(t *testing.T) {
	ctx := context.Background()
	ts := marketServer(t, pluginZip(t, "ssrf-plugin", "0.1.0"), "ssrf-plugin", "0.1.0", "official", true)
	db := testutil.NewTestDB(t)
	pluginRepo := repository.NewPluginRepository(db)
	svc := service.NewPluginService(plugin.NewRegistry(), pluginRepo, newSettingsStub(),
		service.WithPluginMarket(ts.URL+"/registry.json", nil),
		service.WithPluginTopic("off"),
	)
	_, err := asMarket(t, svc).InstallFromMarket(ctx, "ssrf-plugin", "")
	require.Error(t, err)
	require.Contains(t, err.Error(), "SSRF")
}
