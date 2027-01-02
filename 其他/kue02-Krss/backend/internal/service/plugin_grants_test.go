package service_test

import (
	"context"
	"encoding/json"
	"os"
	"path/filepath"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

// 插件授权（K0 · F3，迁移 51/52）服务层黑盒用例。
//
// 口径：
//   - 新装插件默认无授权、ConsentRequired=true；未同意时 SetEnabled(true) 回 ErrPluginConsentRequired（409）；
//   - SetPluginGrants 把 manifest 声明的全部能力词与域名一次性授权后，ConsentRequired=false，可启用；
//   - 停用再启用保留已有授权、不重复弹；用户面板关掉某项后，同意快照仍覆盖当前声明，也不重复弹；
//   - 市场更新新增声明权限后 ConsentRequired=true（旧授权行保留）；
//   - 未知能力词 / 未声明的能力词 / 未声明的域名一律 400；manifest 声明的 "*" 通配主机可随同意全量授予；
//   - 内部词 settings 不进授权清单；卸载清掉授权行与同意态。

type grantsSpec struct {
	id          string
	permissions []string
	hosts       []string
	replaces    []string
}

type grantsFixture struct {
	dir       string
	bin       string
	reg       *plugin.Registry
	repo      *fakePluginRepo
	settings  *settingsStub
	grantRepo repository.PluginGrantRepository
	host      *service.PluginHost
	svc       service.PluginService
}

func newGrantsFixture(t *testing.T) *grantsFixture {
	t.Helper()
	db := testutil.NewTestDB(t)
	return &grantsFixture{
		dir:       shortTempDir(t),
		bin:       pluginsrvBinary(t),
		reg:       plugin.NewRegistry(),
		repo:      newFakePluginRepo(),
		settings:  newSettingsStub(),
		grantRepo: repository.NewPluginGrantRepository(db),
	}
}

// boot 起一套宿主 + service。重启 = 再 boot 一次：共用同一份「库」（repo / settings / grants / 磁盘目录）。
func (f *grantsFixture) boot(t *testing.T) {
	t.Helper()
	f.host = newTestHost(t, f.dir, f.reg, f.repo)
	f.svc = service.NewPluginService(f.reg, f.repo, f.settings,
		service.WithPluginHost(f.host),
		service.WithPluginGrantRepo(f.grantRepo))
}

// install 把插件包写到磁盘（manifest + 可执行入口），等 boot + Catalog 由宿主发现。
func (f *grantsFixture) install(t *testing.T, spec grantsSpec) {
	t.Helper()
	dir := filepath.Join(f.dir, spec.id)
	require.NoError(t, os.MkdirAll(dir, 0o755))
	raw, err := os.ReadFile(f.bin)
	require.NoError(t, err)
	require.NoError(t, os.WriteFile(filepath.Join(dir, spec.id), raw, 0o755))
	manifest := map[string]any{
		"id": spec.id, "name": spec.id, "version": "0.0.1", "transport": "http",
		"entrypoint": "./" + spec.id,
	}
	if len(spec.permissions) > 0 {
		manifest["permissions"] = spec.permissions
	}
	if len(spec.hosts) > 0 {
		manifest["network"] = map[string]any{"hosts": spec.hosts}
	}
	if len(spec.replaces) > 0 {
		manifest["replaces"] = spec.replaces
	}
	body, err := json.Marshal(manifest)
	require.NoError(t, err)
	require.NoError(t, os.WriteFile(filepath.Join(dir, "plugin.json"), body, 0o644))
}

// rewriteManifest 把磁盘上的 manifest 换成另一版（模拟市场更新后的包）。
func (f *grantsFixture) rewriteManifest(t *testing.T, spec grantsSpec) {
	t.Helper()
	manifest := map[string]any{
		"id": spec.id, "name": spec.id, "version": "0.0.2", "transport": "http",
		"entrypoint": "./" + spec.id,
	}
	if len(spec.permissions) > 0 {
		manifest["permissions"] = spec.permissions
	}
	if len(spec.hosts) > 0 {
		manifest["network"] = map[string]any{"hosts": spec.hosts}
	}
	if len(spec.replaces) > 0 {
		manifest["replaces"] = spec.replaces
	}
	body, err := json.Marshal(manifest)
	require.NoError(t, err)
	require.NoError(t, os.WriteFile(filepath.Join(f.dir, spec.id, "plugin.json"), body, 0o644))
}

func (f *grantsFixture) catalog(t *testing.T) {
	t.Helper()
	_, err := f.svc.Catalog(context.Background())
	require.NoError(t, err)
}

func (f *grantsFixture) grantsSvc(t *testing.T) service.PluginGrantsService {
	t.Helper()
	svc, ok := f.svc.(service.PluginGrantsService)
	require.True(t, ok)
	return svc
}

func (f *grantsFixture) getGrants(t *testing.T, id string) service.PluginGrants {
	t.Helper()
	result, err := f.grantsSvc(t).PluginGrants(context.Background(), id)
	require.NoError(t, err, id)
	return result
}

// ① 新装插件默认无授权、ConsentRequired=true；描述字段中英齐全；内部词 settings 不进清单。
func TestPluginGrants_新装默认未授权且需要确认(t *testing.T) {
	f := newGrantsFixture(t)
	f.install(t, grantsSpec{id: "demo", permissions: []string{"feeds:read", "network"}, hosts: []string{"example.com"}})
	f.boot(t)
	f.catalog(t)

	grants := f.getGrants(t, "demo")
	require.False(t, grants.Builtin)
	require.Empty(t, grants.Granted)
	require.Empty(t, grants.HostsGranted)
	require.Equal(t, []string{"feeds:read", "network"}, grants.Declared)
	require.Equal(t, []string{"example.com"}, grants.HostsDeclared)
	require.True(t, grants.ConsentRequired)
	require.Empty(t, grants.UnknownCapabilities)

	// 全量词表的中英人话说明都下发，插件不可覆盖。
	require.Len(t, grants.Descriptions, len(plugin.PermissionWords()))
	for word, desc := range grants.Descriptions {
		require.NotEmpty(t, desc.Zh, "%s 缺中文说明", word)
		require.NotEmpty(t, desc.En, "%s 缺英文说明", word)
	}
	require.Equal(t, "读取订阅列表", grants.Descriptions["feeds:read"].Zh)
	require.Equal(t, "Read feed list", grants.Descriptions["feeds:read"].En)
}

// ② 未同意时启用被门禁挡住（ErrPluginConsentRequired），插件仍处于停用。
func TestPluginGrants_未同意启用回ConsentRequired(t *testing.T) {
	f := newGrantsFixture(t)
	f.install(t, grantsSpec{id: "demo", permissions: []string{"feeds:read", "network"}, hosts: []string{"example.com"}})
	f.boot(t)
	f.catalog(t)

	_, err := f.svc.SetEnabled(context.Background(), "demo", true)
	require.ErrorIs(t, err, service.ErrPluginConsentRequired)
	require.False(t, f.reg.Enabled("demo"))
}

// ③ 全量授权后 ConsentRequired=false，可以启用。
func TestPluginGrants_全量授权后可启用(t *testing.T) {
	f := newGrantsFixture(t)
	f.install(t, grantsSpec{id: "demo", permissions: []string{"feeds:read", "network"}, hosts: []string{"example.com"}})
	f.boot(t)
	f.catalog(t)

	grants, err := f.grantsSvc(t).SetPluginGrants(context.Background(), "demo",
		[]string{"feeds:read", "network"}, []string{"example.com"}, nil, "user")
	require.NoError(t, err)
	require.False(t, grants.ConsentRequired)
	require.ElementsMatch(t, []string{"feeds:read", "network"}, grants.Granted)
	require.Equal(t, []string{"example.com"}, grants.HostsGranted)

	_, err = f.svc.SetEnabled(context.Background(), "demo", true)
	require.NoError(t, err)
	require.True(t, f.reg.Enabled("demo"))
}

// ④ 停用再启用：保留已有授权，同意快照仍覆盖声明，不再要求确认。
func TestPluginGrants_停用再启用不重复弹(t *testing.T) {
	f := newGrantsFixture(t)
	f.install(t, grantsSpec{id: "demo", permissions: []string{"feeds:read", "network"}, hosts: []string{"example.com"}})
	f.boot(t)
	f.catalog(t)

	_, err := f.grantsSvc(t).SetPluginGrants(context.Background(), "demo",
		[]string{"feeds:read", "network"}, []string{"example.com"}, nil, "user")
	require.NoError(t, err)
	_, err = f.svc.SetEnabled(context.Background(), "demo", true)
	require.NoError(t, err)

	_, err = f.svc.SetEnabled(context.Background(), "demo", false)
	require.NoError(t, err)
	require.False(t, f.getGrants(t, "demo").ConsentRequired)

	_, err = f.svc.SetEnabled(context.Background(), "demo", true)
	require.NoError(t, err)
	require.True(t, f.reg.Enabled("demo"))
}

// ⑤ 用户面板关掉某项后保存：同意快照仍覆盖当前声明，停用再启用不重复弹。
func TestPluginGrants_关掉单项后停用再启用不重复弹(t *testing.T) {
	f := newGrantsFixture(t)
	f.install(t, grantsSpec{id: "demo", permissions: []string{"feeds:read", "network"}, hosts: []string{"example.com"}})
	f.boot(t)
	f.catalog(t)

	_, err := f.grantsSvc(t).SetPluginGrants(context.Background(), "demo",
		[]string{"feeds:read", "network"}, []string{"example.com"}, nil, "user")
	require.NoError(t, err)

	// 用户在面板把 network 关掉（feeds:read 保留）。
	grants, err := f.grantsSvc(t).SetPluginGrants(context.Background(), "demo",
		[]string{"feeds:read"}, []string{"example.com"}, nil, "user")
	require.NoError(t, err)
	require.Equal(t, []string{"feeds:read"}, grants.Granted)
	require.False(t, grants.ConsentRequired, "保存过当前声明，快照覆盖声明，不重复弹")

	_, err = f.svc.SetEnabled(context.Background(), "demo", false)
	require.NoError(t, err)
	require.False(t, f.getGrants(t, "demo").ConsentRequired)
	_, err = f.svc.SetEnabled(context.Background(), "demo", true)
	require.NoError(t, err)
}

// ⑥ 未知能力词标进 UnknownCapabilities、不进 Declared；授权请求遇未知词 / 未声明词 / 未声明域名一律 400。
func TestPluginGrants_未知词与未声明项400(t *testing.T) {
	f := newGrantsFixture(t)
	f.install(t, grantsSpec{id: "odd", permissions: []string{"feeds:read", "comments.read"}, hosts: []string{"x.com"}})
	f.boot(t)
	f.catalog(t)

	grants := f.getGrants(t, "odd")
	require.Equal(t, []string{"feeds:read"}, grants.Declared)
	require.Equal(t, []string{"comments.read"}, grants.UnknownCapabilities)

	_, err := f.grantsSvc(t).SetPluginGrants(context.Background(), "odd", []string{"comments.read"}, nil, nil, "user")
	require.ErrorIs(t, err, service.ErrInvalid)

	_, err = f.grantsSvc(t).SetPluginGrants(context.Background(), "odd", []string{"entries:full"}, nil, nil, "user")
	require.ErrorIs(t, err, service.ErrInvalid)

	_, err = f.grantsSvc(t).SetPluginGrants(context.Background(), "odd", []string{"feeds:read"}, []string{"evil.com"}, nil, "user")
	require.ErrorIs(t, err, service.ErrInvalid)
}

// ⑦ manifest 声明的 "*" 通配主机可以随同意全量授予。
func TestPluginGrants_通配主机可全量授予(t *testing.T) {
	f := newGrantsFixture(t)
	f.install(t, grantsSpec{id: "wild", permissions: []string{"network"}, hosts: []string{"*"}})
	f.boot(t)
	f.catalog(t)

	grants, err := f.grantsSvc(t).SetPluginGrants(context.Background(), "wild",
		[]string{"network"}, []string{"*"}, nil, "user")
	require.NoError(t, err)
	require.Equal(t, []string{"*"}, grants.HostsGranted)
	require.False(t, grants.ConsentRequired)
}

// ⑧ 内部词 settings 是读写自身设置用的，不进授权清单（既不在 Declared，也不算未知词）。
func TestPluginGrants_settings不进授权清单(t *testing.T) {
	f := newGrantsFixture(t)
	f.install(t, grantsSpec{id: "settings", permissions: []string{"feeds:read", plugin.PermissionSettings}})
	f.boot(t)
	f.catalog(t)

	grants := f.getGrants(t, "settings")
	require.Equal(t, []string{"feeds:read"}, grants.Declared)
	require.Empty(t, grants.UnknownCapabilities)
}

// ⑨ 卸载清掉授权行与同意态：重装 = 首次启用，重新确认。
func TestPluginGrants_卸载清授权与同意态(t *testing.T) {
	f := newGrantsFixture(t)
	f.install(t, grantsSpec{id: "demo", permissions: []string{"feeds:read", "network"}, hosts: []string{"example.com"}})
	f.boot(t)
	f.catalog(t)

	_, err := f.grantsSvc(t).SetPluginGrants(context.Background(), "demo",
		[]string{"feeds:read", "network"}, []string{"example.com"}, nil, "user")
	require.NoError(t, err)

	_, err = f.svc.Uninstall(context.Background(), "demo")
	require.NoError(t, err)

	rows, err := f.grantRepo.List(context.Background(), "demo")
	require.NoError(t, err)
	require.Empty(t, rows)
	consent, err := f.grantRepo.GetConsent(context.Background(), "demo")
	require.NoError(t, err)
	require.Empty(t, consent)
}

// ⑩ 市场更新新增声明权限：旧授权行保留，ConsentRequired=true（留待前端弹确认）。
func TestPluginGrants_更新新增权限后需要重新确认(t *testing.T) {
	f := newGrantsFixture(t)
	f.install(t, grantsSpec{id: "evolve", permissions: []string{"feeds:read"}, hosts: []string{"example.com"}})
	f.boot(t)
	f.catalog(t)

	_, err := f.grantsSvc(t).SetPluginGrants(context.Background(), "evolve",
		[]string{"feeds:read"}, []string{"example.com"}, nil, "user")
	require.NoError(t, err)
	_, err = f.svc.SetEnabled(context.Background(), "evolve", true)
	require.NoError(t, err)

	// 新版包多声明了 network 能力与一个新域名。
	f.rewriteManifest(t, grantsSpec{id: "evolve", permissions: []string{"feeds:read", "network"}, hosts: []string{"example.com", "api.example.org"}})
	f.catalog(t)

	grants := f.getGrants(t, "evolve")
	require.True(t, grants.ConsentRequired, "新增了声明权限，要重新确认")
	require.Equal(t, []string{"feeds:read"}, grants.Granted, "旧授权行保留")
	require.ElementsMatch(t, []string{"feeds:read", "network"}, grants.Declared)
	require.ElementsMatch(t, []string{"example.com", "api.example.org"}, grants.HostsDeclared)
}

// ⑪ 内置插件恒 ConsentRequired=false，不走进出授权门禁。
func TestPluginGrants_内置插件不需要确认(t *testing.T) {
	reg := plugin.NewRegistry()
	p := fakePluginWithAction{
		meta:   plugin.Meta{ID: "builtin-demo", Name: "Builtin", Builtin: true, Permissions: []string{"feeds:read"}},
		action: fakeAction{id: "log"},
	}
	require.NoError(t, reg.Register(p))
	svc := service.NewPluginService(reg, newFakePluginRepo(), newSettingsStub(),
		service.WithPluginGrantRepo(repository.NewPluginGrantRepository(testutil.NewTestDB(t))))
	grants, ok := svc.(service.PluginGrantsService)
	require.True(t, ok)

	result, err := grants.PluginGrants(context.Background(), "builtin-demo")
	require.NoError(t, err)
	require.True(t, result.Builtin)
	require.False(t, result.ConsentRequired)
}

// ⑫ 部分 / 空保存不能写同意快照、不能绕过启用门禁；全部声明都授予后才算已确认。
func TestPluginGrants_部分保存不能绕过启用确认(t *testing.T) {
	f := newGrantsFixture(t)
	f.install(t, grantsSpec{id: "demo", permissions: []string{"feeds:read", "network"}, hosts: []string{"example.com"}})
	f.boot(t)
	f.catalog(t)

	// 只授一半（缺 network 与域名）→ 不算看过/同意当前声明。
	grants, err := f.grantsSvc(t).SetPluginGrants(context.Background(), "demo", []string{"feeds:read"}, nil, nil, "user")
	require.NoError(t, err)
	require.True(t, grants.ConsentRequired, "部分授予不能记为已确认")
	_, err = f.svc.SetEnabled(context.Background(), "demo", true)
	require.ErrorIs(t, err, service.ErrPluginConsentRequired)

	// 空保存也不能绕过。
	grants, err = f.grantsSvc(t).SetPluginGrants(context.Background(), "demo", nil, nil, nil, "user")
	require.NoError(t, err)
	require.True(t, grants.ConsentRequired, "空保存不能记为已确认")

	// 全量授予后才算确认，可以启用。
	grants, err = f.grantsSvc(t).SetPluginGrants(context.Background(), "demo",
		[]string{"feeds:read", "network"}, []string{"example.com"}, nil, "user")
	require.NoError(t, err)
	require.False(t, grants.ConsentRequired)
	_, err = f.svc.SetEnabled(context.Background(), "demo", true)
	require.NoError(t, err)
	require.True(t, f.reg.Enabled("demo"))
}

// ⑬ Replaces 声明 ≠ 授权：未授权时 ReplaceGranted=false；显式授权后才放行；冲突关系下发。
func TestPluginGrants_ReplacesDeclaredNotGrantedThenAuthorized(t *testing.T) {
	f := newGrantsFixture(t)
	f.install(t, grantsSpec{id: "reader", replaces: []string{plugin.CoreReadability}})
	f.boot(t)
	f.catalog(t)

	grants := f.getGrants(t, "reader")
	require.Equal(t, []string{plugin.CoreReadability}, grants.ReplacesDeclared)
	require.Empty(t, grants.ReplacesGranted)
	require.Empty(t, grants.UnknownReplaces)
	require.Equal(t, []string{"reader"}, grants.ReplacesConflicts[plugin.CoreReadability])

	gate, ok := f.svc.(service.ReplaceGate)
	require.True(t, ok)
	require.False(t, gate.ReplaceGranted(context.Background(), "reader", plugin.CoreReadability),
		"声明了 core.readability 但未授权，门禁必须拦住")
	// 未声明的目标不被门禁拦（既有插件行为不变）。
	require.True(t, gate.ReplaceGranted(context.Background(), "reader", "core.other"))

	// 授权该替换设施。
	grants, err := f.grantsSvc(t).SetPluginGrants(context.Background(), "reader", nil, nil,
		[]string{plugin.CoreReadability}, "user")
	require.NoError(t, err)
	require.Equal(t, []string{plugin.CoreReadability}, grants.ReplacesGranted)
	require.True(t, gate.ReplaceGranted(context.Background(), "reader", plugin.CoreReadability))
}

// ⑭ 未知替换词标进 UnknownReplaces、不可授权；未声明的替换词授权请求一律 400。
func TestPluginGrants_UnknownAndUndeclaredReplaces400(t *testing.T) {
	f := newGrantsFixture(t)
	f.install(t, grantsSpec{id: "odd-repl", replaces: []string{"core.unknown"}})
	f.boot(t)
	f.catalog(t)

	grants := f.getGrants(t, "odd-repl")
	require.Empty(t, grants.ReplacesDeclared)
	require.Equal(t, []string{"core.unknown"}, grants.UnknownReplaces)

	_, err := f.grantsSvc(t).SetPluginGrants(context.Background(), "odd-repl", nil, nil,
		[]string{"core.unknown"}, "user")
	require.ErrorIs(t, err, service.ErrInvalid)

	// 未声明的已知替换词也 400（不放大）。
	f2 := newGrantsFixture(t)
	f2.install(t, grantsSpec{id: "plain"})
	f2.boot(t)
	f2.catalog(t)
	_, err = f2.grantsSvc(t).SetPluginGrants(context.Background(), "plain", nil, nil,
		[]string{plugin.CoreReadability}, "user")
	require.ErrorIs(t, err, service.ErrInvalid)
}

// ⑮ 多个插件声明同一替换目标：ReplacesConflicts 把两边都列上（冲突 / 候选替代可见）。
func TestPluginGrants_ReplacesConflictsSharedTarget(t *testing.T) {
	f := newGrantsFixture(t)
	f.install(t, grantsSpec{id: "reader-a", replaces: []string{plugin.CoreReadability}})
	f.install(t, grantsSpec{id: "reader-b", replaces: []string{plugin.CoreReadability}})
	f.boot(t)
	f.catalog(t)

	grants := f.getGrants(t, "reader-a")
	require.ElementsMatch(t, []string{"reader-a", "reader-b"}, grants.ReplacesConflicts[plugin.CoreReadability])
}

// ⑯ 更新新增 Replaces 声明：旧授权保留，ConsentRequired=true（快照比对覆盖 replaces 组）。
func TestPluginGrants_更新新增Replaces后需要重新确认(t *testing.T) {
	f := newGrantsFixture(t)
	f.install(t, grantsSpec{id: "reader", permissions: []string{"feeds:read"}})
	f.boot(t)
	f.catalog(t)

	_, err := f.grantsSvc(t).SetPluginGrants(context.Background(), "reader",
		[]string{"feeds:read"}, nil, nil, "user")
	require.NoError(t, err)
	_, err = f.svc.SetEnabled(context.Background(), "reader", true)
	require.NoError(t, err)

	// 新版包新增了 core.readability 替换声明。
	f.rewriteManifest(t, grantsSpec{id: "reader", permissions: []string{"feeds:read"},
		replaces: []string{plugin.CoreReadability}})
	f.catalog(t)

	grants := f.getGrants(t, "reader")
	require.True(t, grants.ConsentRequired, "新增 replaces 声明要重新确认")
	require.Equal(t, []string{"feeds:read"}, grants.Granted, "旧授权行保留")
	require.Empty(t, grants.ReplacesGranted, "新 replaces 未授权，不能生效")
	require.Equal(t, []string{plugin.CoreReadability}, grants.ReplacesDeclared)
}

// ⑰ Replaces 撤销 / 重授双向：撤销后 ReplaceGranted=false，重新授权后再放行。
func TestPluginGrants_撤销Replace后门禁拦住且可重授(t *testing.T) {
	f := newGrantsFixture(t)
	f.install(t, grantsSpec{id: "reader", replaces: []string{plugin.CoreReadability}})
	f.boot(t)
	f.catalog(t)

	gate, ok := f.svc.(service.ReplaceGate)
	require.True(t, ok)

	// 授权接管。
	_, err := f.grantsSvc(t).SetPluginGrants(context.Background(), "reader", nil, nil,
		[]string{plugin.CoreReadability}, "user")
	require.NoError(t, err)
	require.True(t, gate.ReplaceGranted(context.Background(), "reader", plugin.CoreReadability))

	// 面板撤销：授权行被 Sync 删掉，门禁拦住。
	grants, err := f.grantsSvc(t).SetPluginGrants(context.Background(), "reader", nil, nil, nil, "user")
	require.NoError(t, err)
	require.Empty(t, grants.ReplacesGranted)
	require.False(t, gate.ReplaceGranted(context.Background(), "reader", plugin.CoreReadability),
		"撤销 replaces 后不得再接管该链路")

	// 重新授权。
	_, err = f.grantsSvc(t).SetPluginGrants(context.Background(), "reader", nil, nil,
		[]string{plugin.CoreReadability}, "user")
	require.NoError(t, err)
	require.True(t, gate.ReplaceGranted(context.Background(), "reader", plugin.CoreReadability))
}

// ⑱ Hosts 逐项撤销：只撤一个域名，其余域名授权行保留。
func TestPluginGrants_撤销Host后其余主机保留(t *testing.T) {
	f := newGrantsFixture(t)
	f.install(t, grantsSpec{id: "demo", permissions: []string{"network"},
		hosts: []string{"example.com", "api.example.org"}})
	f.boot(t)
	f.catalog(t)

	_, err := f.grantsSvc(t).SetPluginGrants(context.Background(), "demo",
		[]string{"network"}, []string{"example.com", "api.example.org"}, nil, "user")
	require.NoError(t, err)

	// 撤销 example.com，保留 api.example.org。
	grants, err := f.grantsSvc(t).SetPluginGrants(context.Background(), "demo",
		[]string{"network"}, []string{"api.example.org"}, nil, "user")
	require.NoError(t, err)
	require.Equal(t, []string{"api.example.org"}, grants.HostsGranted)
	require.Equal(t, []string{"network"}, grants.Granted, "能力词授权不受主机撤销影响")
}

// ⑲ 旧格式快照（无 replaces 字段 / 坏 JSON / 空串）都按「未确认」处理，不放宽门禁。
func TestPluginGrants_旧快照与坏快照都需要重新确认(t *testing.T) {
	f := newGrantsFixture(t)
	f.install(t, grantsSpec{id: "demo", permissions: []string{"feeds:read", "network"},
		hosts: []string{"example.com"}, replaces: []string{plugin.CoreReadability}})
	f.boot(t)
	f.catalog(t)

	ctx := context.Background()
	// 旧版写入的快照没有 replaces 键（omitempty），当前声明却有 replaces ⇒ 未覆盖。
	require.NoError(t, f.grantRepo.SetConsent(ctx, "demo",
		`{"capabilities":["feeds:read","network"],"hosts":["example.com"]}`))
	require.True(t, f.getGrants(t, "demo").ConsentRequired)

	// 坏 JSON 快照：解析失败视为未覆盖。
	require.NoError(t, f.grantRepo.SetConsent(ctx, "demo", "{not-json"))
	require.True(t, f.getGrants(t, "demo").ConsentRequired)

	// 空串快照：视为从未确认。
	require.NoError(t, f.grantRepo.SetConsent(ctx, "demo", ""))
	require.True(t, f.getGrants(t, "demo").ConsentRequired)
}

// ⑳ 新版 manifest 移除某权限后：授权面板按新声明展示；库里残留的旧授权行属于待清理 cruft，
// 各道门禁都以「当前声明 ∩ 已授权」为准，未再出现在声明里的项不生效。
func TestPluginGrants_声明移除后面板按新声明展示(t *testing.T) {
	f := newGrantsFixture(t)
	f.install(t, grantsSpec{id: "demo", permissions: []string{"feeds:read", "network"},
		hosts: []string{"example.com"}})
	f.boot(t)
	f.catalog(t)

	_, err := f.grantsSvc(t).SetPluginGrants(context.Background(), "demo",
		[]string{"feeds:read", "network"}, []string{"example.com"}, nil, "user")
	require.NoError(t, err)

	// 新版包删掉 network 能力与主机声明。
	f.rewriteManifest(t, grantsSpec{id: "demo", permissions: []string{"feeds:read"}})
	f.catalog(t)

	grants := f.getGrants(t, "demo")
	require.Equal(t, []string{"feeds:read"}, grants.Declared)
	require.Empty(t, grants.HostsDeclared)
	require.Empty(t, grants.ReplacesDeclared)

	// 残留 cruft：本用例只走目录刷新（未触发安装 / 更新对账），旧授权行还在库里；
	// 下次面板保存（Sync）、安装 / 更新对账（ReconcileDeclaredGrants）或卸载（DeleteAll）时清掉。
	// 面板条目只按声明生成，不会把残留行显示成已授权项。
	rows, err := f.grantRepo.List(context.Background(), "demo")
	require.NoError(t, err)
	require.NotEmpty(t, rows, "残留授权行保留待清理（cruft），不主动放大")
	for _, row := range rows {
		require.Contains(t, []string{"feeds:read", "network", "example.com"}, row.Value)
	}
}
