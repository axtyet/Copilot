package service_test

import (
	"context"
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

// TestUninstall_ClearsGrantsConsentNetHostsAndRevocation 卸载某插件时：授权行、同意快照、
// 用户显式放行主机、手工撤销标记都在卸载生命周期里清掉；别的插件的授权 / 同意态 / 主机原样保留。
func TestUninstall_ClearsGrantsConsentNetHostsAndRevocation(t *testing.T) {
	db := testutil.NewTestDB(t)
	pluginRepo := repository.NewPluginRepository(db)
	dataRepo := repository.NewPluginDataRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	grantRepo := repository.NewPluginGrantRepository(db)
	netRepo := repository.NewPluginNetHostRepository(db)
	reg := plugin.NewRegistry()

	pluginsDir := t.TempDir()
	writeDisabled := func(id, host string) {
		dir := filepath.Join(pluginsDir, id)
		require.NoError(t, os.MkdirAll(dir, 0o755))
		manifest := `{"id":"` + id + `","name":"` + id + `","version":"1.0.0",` +
			`"transport":"http","entrypoint":"./` + id + `","autostart":false,` +
			`"permissions":["feeds:read"],"network":{"hosts":["` + host + `"]}}`
		require.NoError(t, os.WriteFile(filepath.Join(dir, "plugin.json"), []byte(manifest), 0o644))
	}
	writeDisabled("alpha", "alpha.example.com")
	writeDisabled("beta", "beta.example.com")

	host := service.NewPluginHost(reg, pluginRepo, pluginsDir,
		service.WithPluginReadyTimeout(2*time.Second),
		service.WithPluginStopGrace(time.Second),
	)
	t.Cleanup(host.Stop)
	svc := service.NewPluginService(reg, pluginRepo, settingsRepo,
		service.WithPluginHost(host),
		service.WithPluginDataRepo(dataRepo),
		service.WithPluginGrantRepo(grantRepo),
		service.WithPluginNetHostRepo(netRepo),
	)
	ctx := context.Background()

	_, err := svc.Catalog(ctx)
	require.NoError(t, err)

	grantsSvc := svc.(service.PluginGrantsService)
	// 全量授权 alpha：写授权行 + 同意快照。
	_, err = grantsSvc.SetPluginGrants(ctx, "alpha",
		[]string{"feeds:read"}, []string{"alpha.example.com"}, nil, "user")
	require.NoError(t, err)
	// beta 也全量授权一份，证明卸载 alpha 不误伤它。
	_, err = grantsSvc.SetPluginGrants(ctx, "beta",
		[]string{"feeds:read"}, []string{"beta.example.com"}, nil, "user")
	require.NoError(t, err)

	// 用户显式放行主机 + 手工撤销标记（卸载前先造残留）。
	require.NoError(t, netRepo.Add(ctx, "alpha", "10.0.0.2:8080"))
	require.NoError(t, netRepo.Add(ctx, "beta", "10.0.0.3:8080"))
	require.NoError(t, settingsRepo.Set(ctx, "plugin.grant_revocations.alpha", `["network"]`))
	require.NoError(t, settingsRepo.Set(ctx, "plugin.grant_revocations.beta", `["network"]`))

	_, err = svc.Uninstall(ctx, "alpha")
	require.NoError(t, err)

	// alpha：授权行、同意快照、放行主机、撤销标记全清。
	alphaRows, err := grantRepo.List(ctx, "alpha")
	require.NoError(t, err)
	require.Empty(t, alphaRows)
	alphaConsent, err := grantRepo.GetConsent(ctx, "alpha")
	require.NoError(t, err)
	require.Empty(t, alphaConsent)
	alphaHosts, err := netRepo.List(ctx, "alpha")
	require.NoError(t, err)
	require.Empty(t, alphaHosts)
	alphaRevoke, err := settingsRepo.Get(ctx, "plugin.grant_revocations.alpha")
	require.NoError(t, err)
	require.Nil(t, alphaRevoke)

	// beta：原样保留。
	betaRows, err := grantRepo.List(ctx, "beta")
	require.NoError(t, err)
	require.Len(t, betaRows, 2)
	betaConsent, err := grantRepo.GetConsent(ctx, "beta")
	require.NoError(t, err)
	require.Contains(t, betaConsent, "beta.example.com")
	betaHosts, err := netRepo.List(ctx, "beta")
	require.NoError(t, err)
	require.Equal(t, []string{"10.0.0.3:8080"}, betaHosts)
	betaRevoke, err := settingsRepo.Get(ctx, "plugin.grant_revocations.beta")
	require.NoError(t, err)
	require.Equal(t, `["network"]`, betaRevoke.Value)
}

// TestHost_DisabledShellMetaRefreshesOnManifestRewrite 停用态插件在磁盘包升级 / 重装后，
// 下一轮 Ensure 用磁盘新 manifest 重刷停用壳：注册表 Meta 里的版本、权限、域名都是新包的，
// 权限面板 / 诊断 / 门禁读到的不是旧壳残留。在跑的进程适配器不在本用例覆盖范围。
func TestHost_DisabledShellMetaRefreshesOnManifestRewrite(t *testing.T) {
	db := testutil.NewTestDB(t)
	pluginRepo := repository.NewPluginRepository(db)
	reg := plugin.NewRegistry()
	pluginsDir := t.TempDir()
	dir := filepath.Join(pluginsDir, "demo")
	require.NoError(t, os.MkdirAll(dir, 0o755))

	writeManifest := func(version string, perms []string, hosts []string) {
		body := `{"id":"demo","name":"demo","version":"` + version + `",` +
			`"transport":"http","entrypoint":"./demo","autostart":false,"permissions":` +
			"[\"" + perms[0] + "\"]"
		if len(hosts) > 0 {
			body += `,"network":{"hosts":["` + hosts[0] + `"]}`
		}
		body += "}"
		require.NoError(t, os.WriteFile(filepath.Join(dir, "plugin.json"), []byte(body), 0o644))
	}
	writeManifest("1.0.0", []string{"feeds:read"}, nil)

	host := service.NewPluginHost(reg, pluginRepo, pluginsDir)
	t.Cleanup(host.Stop)
	ctx := context.Background()
	require.NoError(t, host.Ensure(ctx))

	meta, ok := reg.Meta("demo")
	require.True(t, ok)
	require.Equal(t, "1.0.0", meta.Version)
	require.Equal(t, []string{"feeds:read"}, meta.Permissions)
	require.Nil(t, meta.Network)

	// 模拟市场更新：包换成 2.0.0，权限改成 network + 主机 example.com。
	writeManifest("2.0.0", []string{"network"}, []string{"example.com"})
	require.NoError(t, host.Ensure(ctx))

	meta, ok = reg.Meta("demo")
	require.True(t, ok, "停用壳仍在册")
	require.Equal(t, "2.0.0", meta.Version, "版本必须刷新成新包")
	require.Equal(t, []string{"network"}, meta.Permissions, "权限声明必须刷新成新包")
	require.NotNil(t, meta.Network)
	require.Equal(t, []string{"example.com"}, meta.Network.Hosts, "域名声明必须刷新成新包")
}

// grantsReconciler 授权对账入口的测试断言接口。
type grantsReconciler interface {
	ReconcileDeclaredGrants(ctx context.Context, pluginID string) error
}

// TestPluginGrants_升级后裁剪已删除声明的残留授权 新版 manifest 掉了某能力词 / 主机后，
// 对账把旧版残留授权行与同意快照项一并裁掉；仍在声明内的授权保留；别的插件不受影响。
func TestPluginGrants_升级后裁剪已删除声明的残留授权(t *testing.T) {
	f := newGrantsFixture(t)
	f.install(t, grantsSpec{id: "demo", permissions: []string{"feeds:read", "entries:write"}, hosts: []string{"a.com"}})
	f.install(t, grantsSpec{id: "other", permissions: []string{"feeds:read"}, hosts: []string{"b.com"}})
	f.boot(t)
	f.catalog(t)
	ctx := context.Background()

	_, err := f.grantsSvc(t).SetPluginGrants(ctx, "demo",
		[]string{"feeds:read", "entries:write"}, []string{"a.com"}, nil, "user")
	require.NoError(t, err)
	_, err = f.grantsSvc(t).SetPluginGrants(ctx, "other",
		[]string{"feeds:read"}, []string{"b.com"}, nil, "user")
	require.NoError(t, err)

	// 新版 manifest：demo 只剩 feeds:read + host b.com；entries:write、a.com 被删。
	f.rewriteManifest(t, grantsSpec{id: "demo", permissions: []string{"feeds:read"}, hosts: []string{"b.com"}})
	f.catalog(t)

	rec := f.svc.(grantsReconciler)
	require.NoError(t, rec.ReconcileDeclaredGrants(ctx, "demo"))

	rows, err := f.grantRepo.List(ctx, "demo")
	require.NoError(t, err)
	var caps, hosts []string
	for _, row := range rows {
		switch row.Kind {
		case repository.PluginGrantKindCapability:
			caps = append(caps, row.Value)
		case repository.PluginGrantKindHost:
			hosts = append(hosts, row.Value)
		}
	}
	require.Equal(t, []string{"feeds:read"}, caps, "旧能力 entries:write 的授权行必须被裁掉")
	require.Empty(t, hosts, "旧主机 a.com 的授权行必须被裁掉；新主机 b.com 不自动授予")

	snap, err := f.grantRepo.GetConsent(ctx, "demo")
	require.NoError(t, err)
	require.Contains(t, snap, "feeds:read")
	require.NotContains(t, snap, "entries:write")
	require.NotContains(t, snap, "a.com")

	// other 插件授权行与快照原样保留。
	otherRows, err := f.grantRepo.List(ctx, "other")
	require.NoError(t, err)
	require.Len(t, otherRows, 2)
	otherSnap, err := f.grantRepo.GetConsent(ctx, "other")
	require.NoError(t, err)
	require.Contains(t, otherSnap, "b.com")
}
