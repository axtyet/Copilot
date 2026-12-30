package service_test

import (
	"context"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"syscall"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/service"
)

// 本文件用**真子进程**测外部插件宿主：现编 cmd/pluginsrv（demo 的外部轨），
// 丢进临时 plugins 目录，跑真 spawn / 真 Unix socket / 真信号。不 mock 网络。

var (
	pluginsrvOnce sync.Once
	pluginsrvBin  string
	pluginsrvErr  error

	serverOnce sync.Once
	serverBin  string
	serverErr  error
)

// pluginsrvBinary 现编外部插件二进制（只编一次，多个用例共用）。
func pluginsrvBinary(t *testing.T) string {
	t.Helper()
	pluginsrvOnce.Do(func() {
		dir, err := os.MkdirTemp("", "krss-plugin-bin-*")
		if err != nil {
			pluginsrvErr = err
			return
		}
		built := filepath.Join(dir, "pluginsrv")
		cmd := exec.Command("go", "build", "-o", built, "./cmd/pluginsrv")
		cmd.Dir = "../.." // backend/（测试 cwd = backend/internal/service）
		if out, err := cmd.CombinedOutput(); err != nil {
			pluginsrvErr = fmt.Errorf("go build ./cmd/pluginsrv: %v: %s", err, out)
			return
		}
		pluginsrvBin = built
	})
	require.NoError(t, pluginsrvErr)
	return pluginsrvBin
}

// serverBinary 现编宿主 server 二进制作为 re-exec 包装进程（go test 下 os.Executable
// 返回测试二进制，没有包装分支，必须显式注入编好的 server 二进制）。
func serverBinary(t *testing.T) string {
	t.Helper()
	serverOnce.Do(func() {
		dir, err := os.MkdirTemp("", "krss-server-bin-*")
		if err != nil {
			serverErr = err
			return
		}
		built := filepath.Join(dir, "krss-server")
		cmd := exec.Command("go", "build", "-o", built, "./cmd/server")
		cmd.Dir = "../.."
		if out, err := cmd.CombinedOutput(); err != nil {
			serverErr = fmt.Errorf("go build ./cmd/server: %v: %s", err, out)
			return
		}
		serverBin = built
	})
	require.NoError(t, serverErr)
	return serverBin
}

// installExternalPlugin 模拟「用户把插件文件夹丢进 plugins/」：
// 二进制 + plugin.json（manifest），autostart 由参数决定。
func installExternalPlugin(t *testing.T, pluginsDir, id, bin string, autostart bool) string {
	t.Helper()
	dir := filepath.Join(pluginsDir, id)
	require.NoError(t, os.MkdirAll(dir, 0o755))
	raw, err := os.ReadFile(bin)
	require.NoError(t, err)
	require.NoError(t, os.WriteFile(filepath.Join(dir, id), raw, 0o755))
	manifest := fmt.Sprintf(
		`{"id":%q,"name":"Demo 外部插件","version":"1.0.0","transport":"http","entrypoint":"./%s","autostart":%t}`,
		id, id, autostart)
	require.NoError(t, os.WriteFile(filepath.Join(dir, "plugin.json"), []byte(manifest), 0o644))
	return dir
}

// installCrashPlugin 装一个「起来就 exit 1」的插件（验证看护退避与崩溃上限）。
func installCrashPlugin(t *testing.T, pluginsDir, id string) string {
	t.Helper()
	dir := filepath.Join(pluginsDir, id)
	require.NoError(t, os.MkdirAll(dir, 0o755))
	script := filepath.Join(dir, id)
	require.NoError(t, os.WriteFile(script, []byte("#!/bin/sh\nexit 1\n"), 0o755))
	manifest := fmt.Sprintf(
		`{"id":%q,"name":"会崩的插件","version":"0.0.1","transport":"http","entrypoint":"./%s","autostart":true}`,
		id, id)
	require.NoError(t, os.WriteFile(filepath.Join(dir, "plugin.json"), []byte(manifest), 0o644))
	return dir
}

// newTestHost 起一个用临时插件目录的真宿主（快退避，测试不必等 30s）。
func newTestHost(t *testing.T, pluginsDir string, reg *plugin.Registry, repo *fakePluginRepo) *service.PluginHost {
	t.Helper()
	host := service.NewPluginHost(reg, repo, pluginsDir,
		service.WithPluginReadyTimeout(5*time.Second),
		service.WithPluginBackoff(20*time.Millisecond, 200*time.Millisecond),
		service.WithPluginStopGrace(2*time.Second),
		service.WithPluginWrapperBinary(serverBinary(t)),
	)
	t.Cleanup(host.Stop)
	return host
}

// waitUntil 轮询直到 cond 成立（看护是异步的，断言要等它发生）。
func waitUntil(t *testing.T, timeout time.Duration, what string, cond func() bool) {
	t.Helper()
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		if cond() {
			return
		}
		time.Sleep(20 * time.Millisecond)
	}
	require.FailNow(t, "等待超时："+what)
}

// TestPluginHost_InstallTakesEffectWithoutRestart 即装即用：目录里丢文件夹 ⇒ 不重启即在册、被拉起、动作真能执行。
func TestPluginHost_InstallTakesEffectWithoutRestart(t *testing.T) {
	ctx := context.Background()
	pluginsDir := shortTempDir(t)
	reg := plugin.NewRegistry()
	repo := newFakePluginRepo()
	host := newTestHost(t, pluginsDir, reg, repo)

	require.NoError(t, host.Ensure(ctx))
	_, exists := reg.Meta("demo-ext")
	require.False(t, exists, "安装前不在册")

	installExternalPlugin(t, pluginsDir, "demo-ext", pluginsrvBinary(t), true)
	require.NoError(t, host.Ensure(ctx))

	// 新发现的外部插件一律停用：即便 manifest autostart=true 也不自动起、不自动启用。
	meta, exists := reg.Meta("demo-ext")
	require.True(t, exists, "不重启即在册（停用壳）")
	require.Equal(t, "http", meta.Transport, "外部插件标 http")
	require.False(t, meta.Builtin, "外部插件不是内置")
	require.False(t, reg.Enabled("demo-ext"), "新发现默认停用（autostart 不再自动执行）")
	require.Equal(t, false, repo.states["demo-ext"], "首次发现落库为停用")
	_, hasAction := reg.LookupAction("demo-ext", "log")
	require.False(t, hasAction, "停用壳没有动作")

	// 用户在设置页启用后才拉起真身、才有动作。
	svc := service.NewPluginService(reg, repo, newSettingsStub(), service.WithPluginHost(host))
	_, err := svc.SetEnabled(ctx, "demo-ext", true)
	require.NoError(t, err)
	require.True(t, reg.Enabled("demo-ext"), "用户启用后生效")
	require.Equal(t, true, repo.states["demo-ext"], "启用落库")

	action, ok := reg.LookupAction("demo-ext", "log")
	require.True(t, ok, "启用后动作已包成内置同形")
	require.NoError(t, action.Execute(ctx, plugin.ActionRequest{Config: map[string]string{"note": "hot"}}),
		"真 socket 真执行")

	// 阅读期处理与失败归类也走同一条 socket（适配器形状与内置一模一样）
	processors := reg.EntryProcessors()
	require.Len(t, processors, 1, "阅读期处理器已注册")
	processed, err := processors[0].Process(ctx, model.Entry{})
	require.NoError(t, err)
	require.NotNil(t, processed.Content)
	require.Contains(t, *processed.Content, "demo 插件处理过本条")
	classifiers := reg.FetchClassifiers()
	require.Len(t, classifiers, 1, "失败归类器已注册")
	require.Empty(t, classifiers[0].Classify(ctx, model.Feed{}, 500, []byte("boom"), nil), "demo 分类器不认")

	// 插件设置也走真进程（settings.json 在插件目录）
	values, err := host.GetSettings(ctx, "demo-ext")
	require.NoError(t, err)
	require.NotNil(t, values)
	_, err = host.PutSettings(ctx, "demo-ext", map[string]string{"note": "hello-hot"})
	require.NoError(t, err)
	values, err = host.GetSettings(ctx, "demo-ext")
	require.NoError(t, err)
	require.Equal(t, "hello-hot", values["note"])

	// 卸载 = 删目录 ⇒ 下次扫描摘掉、进程被收走
	require.NoError(t, os.RemoveAll(filepath.Join(pluginsDir, "demo-ext")))
	state, ok := host.State("demo-ext")
	require.True(t, ok)
	pid := state.PID
	require.NoError(t, host.Ensure(ctx))
	_, exists = reg.Meta("demo-ext")
	require.False(t, exists, "目录没了 ⇒ 摘除")
	waitUntil(t, 5*time.Second, "进程被杀", func() bool { return processGone(pid) })
}

// TestPluginHost_CrashRestartsAndCapsOut 崩了自动重启；连崩 ≥5 次 ⇒ crashed、不再拉起、清单带 lastError。
func TestPluginHost_CrashRestartsAndCapsOut(t *testing.T) {
	ctx := context.Background()
	pluginsDir := shortTempDir(t)
	reg := plugin.NewRegistry()
	repo := newFakePluginRepo()
	host := newTestHost(t, pluginsDir, reg, repo)

	installCrashPlugin(t, pluginsDir, "crashy")
	// 新发现默认停用，Ensure 不会自己拉起。
	require.NoError(t, host.Ensure(ctx))
	_, enabled := reg.Meta("crashy")
	require.True(t, enabled, "停用壳在册（看得见、能勾回来）")
	require.Equal(t, false, repo.states["crashy"], "新发现默认停用")
	// 模拟用户在设置页启用（插件必崩时真链路 Start 会返回错误、不落库，这里直接把库置为启用再拉起），
	// 以便验证「连崩封顶后不再重启」的看护语义。
	require.NoError(t, repo.Upsert(ctx, "crashy", true))
	require.Error(t, host.Start(ctx, "crashy"), "起来就崩 ⇒ Start 返回错误，但看护会接手重试")

	waitUntil(t, 5*time.Second, "自动重启发生", func() bool {
		st, ok := host.State("crashy")
		return ok && st.Restarts >= 1
	})
	waitUntil(t, 10*time.Second, "连崩到上限后 retired", func() bool {
		st, ok := host.State("crashy")
		return ok && st.Crashed
	})

	st, ok := host.State("crashy")
	require.True(t, ok)
	require.GreaterOrEqual(t, st.Restarts, 5, "连续崩 ≥5 次")
	require.NotEmpty(t, st.LastError, "崩溃原因留在 state")

	// 封顶后不再拉起：再扫一次也不许复活
	require.NoError(t, host.Ensure(ctx))
	st2, ok := host.State("crashy")
	require.True(t, ok)
	require.Equal(t, st.Restarts, st2.Restarts, "crashed 后不再重启")

	// Catalog 带 lastError（UI 显示「已崩溃」）：判死的插件不会凭空消失。
	items := reg.Catalog()
	require.Len(t, items, 1)
	require.Equal(t, "crashy", items[0].ID)
	host.Decorate(items)
	require.Contains(t, items[0].LastError, "已崩溃")
	require.Contains(t, items[0].LastError, "崩溃")
}

func TestPluginHost_DecorateReadsRequirementsFromDiskManifest(t *testing.T) {
	pluginsDir := shortTempDir(t)
	extDir := filepath.Join(pluginsDir, "disk-meta")
	require.NoError(t, os.MkdirAll(extDir, 0o755))
	manifest := `{"id":"disk-meta","name":"Disk Meta","version":"1.2.3","transport":"http","entrypoint":"./x","sdkVersion":"0.2.0","minHostVersion":"99.99.99"}`
	require.NoError(t, os.WriteFile(filepath.Join(extDir, "plugin.json"), []byte(manifest), 0o644))

	host := service.NewPluginHost(plugin.NewRegistry(), newFakePluginRepo(), pluginsDir)
	items := []plugin.CatalogItem{
		// 运行中 /meta 自报的旧值不可信，Decorate 必须以磁盘 manifest 覆盖。
		{Meta: plugin.Meta{ID: "disk-meta", Name: "Disk Meta", Version: "9.9.9", SDKVersion: "0.0.1", MinHostVersion: "1.4.0"}},
		// 内置插件不走外部 manifest。
		{Meta: plugin.Meta{ID: "builtin", Name: "Builtin", Builtin: true, SDKVersion: "0.1.0"}},
	}
	host.Decorate(items)
	require.Equal(t, "1.2.3", items[0].Version)
	require.Equal(t, "0.2.0", items[0].SDKVersion)
	require.Equal(t, "99.99.99", items[0].MinHostVersion)
	require.Equal(t, "0.1.0", items[1].SDKVersion)
	require.Empty(t, items[1].MinHostVersion)
}

// TestPluginHost_DisableKillsProcess 停用 ⇒ 进程真没了（SIGTERM 后等它退出），再启用 ⇒ 又起来。
func TestPluginHost_DisableKillsProcess(t *testing.T) {
	ctx := context.Background()
	pluginsDir := shortTempDir(t)
	reg := plugin.NewRegistry()
	repo := newFakePluginRepo()
	host := newTestHost(t, pluginsDir, reg, repo)
	svc := service.NewPluginService(reg, repo, newSettingsStub(), service.WithPluginHost(host))

	installExternalPlugin(t, pluginsDir, "demo-ext", pluginsrvBinary(t), true)
	require.NoError(t, host.Ensure(ctx))
	// 新发现默认停用，先走 service 真链路启用才拉起进程。
	_, err := svc.SetEnabled(ctx, "demo-ext", true)
	require.NoError(t, err)
	require.True(t, reg.Enabled("demo-ext"))

	st, ok := host.State("demo-ext")
	require.True(t, ok)
	require.NotZero(t, st.PID)
	require.NoError(t, syscall.Kill(st.PID, 0), "停用前进程活着")

	// 走 service 真链路（PATCH /api/plugins/demo-ext {enabled:false} 的落点）
	_, err = svc.SetEnabled(ctx, "demo-ext", false)
	require.NoError(t, err)
	require.False(t, repo.states["demo-ext"], "停用落库")
	require.True(t, processGone(st.PID), "SIGTERM 后进程真的没了")
	// 停用 ≠ 消失：壳还在册（清单看得见、勾得回来），但启停位是 false 且没有动作可引用
	meta, exists := reg.Meta("demo-ext")
	require.True(t, exists, "停用 ⇒ 壳留册（用户要能勾回来）")
	require.False(t, reg.Enabled("demo-ext"))
	require.Equal(t, plugin.TransportHTTP, meta.Transport)
	_, hasAction := reg.LookupAction("demo-ext", "log")
	require.False(t, hasAction, "壳没有动作 ⇒ 停用的插件不被规则引用")

	// 停用状态下扫描不许把它拉起来（DB 说了算）
	require.NoError(t, host.Ensure(ctx))
	_, exists = reg.Meta("demo-ext")
	require.True(t, exists, "DB 停用的插件保持壳在册")
	require.True(t, processGone(st.PID), "停用的插件不被扫描拉起")

	// 再启用 ⇒ 起新进程、重新在册
	_, err = svc.SetEnabled(ctx, "demo-ext", true)
	require.NoError(t, err)
	require.True(t, reg.Enabled("demo-ext"))
	_, exists = reg.Meta("demo-ext")
	require.True(t, exists)
	action, ok := reg.LookupAction("demo-ext", "log")
	require.True(t, ok)
	require.NoError(t, action.Execute(ctx, plugin.ActionRequest{}))
}

// installGrandchildPlugin 装一个「shell 拉起 sleep 孙进程后 exec pluginsrv」的插件，
// 验证停用/强杀时整棵进程组（含派生孙进程）被一并收走。
func installGrandchildPlugin(t *testing.T, pluginsDir, id, bin string) string {
	t.Helper()
	dir := filepath.Join(pluginsDir, id)
	require.NoError(t, os.MkdirAll(dir, 0o755))
	raw, err := os.ReadFile(bin)
	require.NoError(t, err)
	require.NoError(t, os.WriteFile(filepath.Join(dir, "pluginsrv"), raw, 0o755))
	script := "#!/bin/sh\nDIR=$(cd \"$(dirname \"$0\")\" && pwd)\nsleep 3600 &\necho $! > \"$DIR/grandchild.pid\"\nexec \"$DIR/pluginsrv\"\n"
	require.NoError(t, os.WriteFile(filepath.Join(dir, "start.sh"), []byte(script), 0o755))
	manifest := fmt.Sprintf(
		`{"id":%q,"name":"孙进程插件","version":"0.0.1","transport":"http","entrypoint":"./start.sh","autostart":true}`,
		id)
	require.NoError(t, os.WriteFile(filepath.Join(dir, "plugin.json"), []byte(manifest), 0o644))
	return dir
}

// readGrandchildPID 轮询读 start.sh 写下的孙进程 pid（文件在 shell 拉起后台任务后才生成）。
func readGrandchildPID(t *testing.T, dir string) int {
	t.Helper()
	var pid int
	waitUntil(t, 3*time.Second, "孙进程 pid 文件生成", func() bool {
		raw, err := os.ReadFile(filepath.Join(dir, "grandchild.pid"))
		if err != nil {
			return false
		}
		n, err := fmt.Sscanf(strings.TrimSpace(string(raw)), "%d", &pid)
		return err == nil && n == 1 && pid > 0
	})
	return pid
}

// TestPluginHost_ProcessGroupIsolated 插件进独立进程组：pgid = 子进程 pid，且与宿主进程不同组。
func TestPluginHost_ProcessGroupIsolated(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("Windows 无 POSIX 进程组语义")
	}
	ctx := context.Background()
	pluginsDir := shortTempDir(t)
	reg := plugin.NewRegistry()
	repo := newFakePluginRepo()
	host := newTestHost(t, pluginsDir, reg, repo)
	svc := service.NewPluginService(reg, repo, newSettingsStub(), service.WithPluginHost(host))

	installExternalPlugin(t, pluginsDir, "demo-ext", pluginsrvBinary(t), true)
	require.NoError(t, host.Ensure(ctx))
	_, err := svc.SetEnabled(ctx, "demo-ext", true)
	require.NoError(t, err)

	st, ok := host.State("demo-ext")
	require.True(t, ok)
	require.NotZero(t, st.PID)

	pgid, err := syscall.Getpgid(st.PID)
	require.NoError(t, err)
	require.Equal(t, st.PID, pgid, "Setpgid 且 Pgid=0 ⇒ 进程组 ID 等于子进程 pid")
	require.NotEqual(t, os.Getpid(), pgid, "插件进程组与宿主进程组不同")
}

// TestPluginHost_StopKillsGrandchildren 停用插件时，插件派生的孙进程随整组一并被杀掉，不残留逃逸。
func TestPluginHost_StopKillsGrandchildren(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("Windows 进程树回收依赖 Job Object，本轮未落地")
	}
	if runtime.GOOS == "darwin" && service.SandboxExecAvailable() {
		t.Skip("macOS seatbelt 沙箱已禁止插件 fork 派生子进程，孙进程逃逸不可能发生")
	}
	ctx := context.Background()
	pluginsDir := shortTempDir(t)
	reg := plugin.NewRegistry()
	repo := newFakePluginRepo()
	host := newTestHost(t, pluginsDir, reg, repo)
	svc := service.NewPluginService(reg, repo, newSettingsStub(), service.WithPluginHost(host))

	dir := installGrandchildPlugin(t, pluginsDir, "grandchild", pluginsrvBinary(t))
	require.NoError(t, host.Ensure(ctx))
	_, err := svc.SetEnabled(ctx, "grandchild", true)
	require.NoError(t, err)

	st, ok := host.State("grandchild")
	require.True(t, ok)
	require.NotZero(t, st.PID)

	grandchild := readGrandchildPID(t, dir)
	require.True(t, processAlivePID(grandchild), "停用前孙进程应在跑")

	// 走 service 真链路停用 ⇒ SIGTERM 整组，宽限后 SIGKILL 整组。
	_, err = svc.SetEnabled(ctx, "grandchild", false)
	require.NoError(t, err)

	waitUntil(t, 5*time.Second, "主进程被杀", func() bool { return processGone(st.PID) })
	waitUntil(t, 5*time.Second, "孙进程随组被杀", func() bool { return processGone(grandchild) })
}

// TestPluginHost_SocketFileMode0600 插件 Unix socket 文件权限为 0600（仅 owner 可连）。
func TestPluginHost_SocketFileMode0600(t *testing.T) {
	ctx := context.Background()
	pluginsDir := shortTempDir(t)
	reg := plugin.NewRegistry()
	repo := newFakePluginRepo()
	host := newTestHost(t, pluginsDir, reg, repo)
	svc := service.NewPluginService(reg, repo, newSettingsStub(), service.WithPluginHost(host))

	installExternalPlugin(t, pluginsDir, "demo-ext", pluginsrvBinary(t), true)
	require.NoError(t, host.Ensure(ctx))
	_, err := svc.SetEnabled(ctx, "demo-ext", true)
	require.NoError(t, err)

	socketPath := filepath.Join(pluginsDir, "demo-ext", "plugin.sock")
	info, err := os.Stat(socketPath)
	require.NoError(t, err)
	require.Equal(t, os.FileMode(0o600), info.Mode().Perm(), "socket 必须 0600")
}

// processAlivePID 测试侧探测进程是否存在（与宿主 processAlive 同语义，避免暴露内部符号）。
func processAlivePID(pid int) bool {
	if pid <= 0 {
		return false
	}
	err := syscall.Kill(pid, 0)
	return err != syscall.ESRCH
}

// shortTempDir 短路径临时目录：Unix socket 路径有 104 字节上限（macOS），
// t.TempDir() 会带上长长的测试名，加上 /demo-ext/plugin.sock 就超了，插件 listen 会直接失败。
func shortTempDir(t *testing.T) string {
	t.Helper()
	dir, err := os.MkdirTemp("", "krss-plugins-*")
	require.NoError(t, err)
	t.Cleanup(func() { _ = os.RemoveAll(dir) })
	return dir
}

// TestPluginHost_RelativeDirResolvedAbsolute KRSS_DATA_DIR 写成相对路径时（真机踩过）：
// 插件目录必须转绝对，否则 entrypoint 会按「chdir 之后」的插件目录解析 ⇒ fork/exec ENOENT。
func TestPluginHost_RelativeDirResolvedAbsolute(t *testing.T) {
	host := service.NewPluginHost(plugin.NewRegistry(), newFakePluginRepo(), ".data/plugins-test")
	require.True(t, filepath.IsAbs(host.Dir()), "Dir() 应是绝对路径：%s", host.Dir())
}

// processGone 进程是否已退出（ESRCH = 没有这个进程；EPERM 也算没了权限之外还活着，不算退出）。
func processGone(pid int) bool {
	if pid <= 0 {
		return true
	}
	err := syscall.Kill(pid, 0)
	return err == syscall.ESRCH
}

// TestPluginHost_ManifestDeclaresUI 外部插件的界面贡献 / 视图 / 权限只认 manifest（56-31）：
// 插件进程自报的 /meta 不算，磁盘上的 plugin.json 才是宿主信任边界。
func TestPluginHost_ManifestDeclaresUI(t *testing.T) {
	ctx := context.Background()
	pluginsDir := shortTempDir(t)
	reg := plugin.NewRegistry()
	repo := newFakePluginRepo()
	host := newTestHost(t, pluginsDir, reg, repo)
	require.NoError(t, host.Ensure(ctx))

	dir := filepath.Join(pluginsDir, "demo-ext")
	require.NoError(t, os.MkdirAll(dir, 0o755))
	raw, err := os.ReadFile(pluginsrvBinary(t))
	require.NoError(t, err)
	require.NoError(t, os.WriteFile(filepath.Join(dir, "demo-ext"), raw, 0o755))
	manifest := `{"id":"demo-ext","name":"Demo 外部插件","version":"1.0.0","icon":"icon.svg","transport":"http","entrypoint":"./demo-ext","autostart":true,
	  "permissions":["entries:read","data","sync.source"],
	  "contributions":[{"id":"log-entry","surface":"entry.contextmenu","action":"log","label":"记一条日志","selection":"single"}],
	  "views":[{"id":"demo","label":"演示","kind":"declarative","layout":"list"}]}`
	require.NoError(t, os.WriteFile(filepath.Join(dir, "plugin.json"), []byte(manifest), 0o644))
	require.NoError(t, os.WriteFile(filepath.Join(dir, "icon.svg"), []byte(`<svg xmlns="http://www.w3.org/2000/svg"></svg>`), 0o644))

	require.NoError(t, host.Ensure(ctx))
	require.False(t, reg.Enabled("demo-ext"), "新发现默认停用")
	shellMeta, ok := reg.Meta("demo-ext")
	require.True(t, ok)
	require.Equal(t, "/api/plugin-icons/demo-ext", shellMeta.Icon, "停用壳也要保留 manifest 图标供前端展示")
	require.Contains(t, shellMeta.Permissions, "sync.source", "停用壳也要保留 manifest 权限供前端识别同步源插件")
	// 启用后才拉起真身、才带上 manifest 声明的贡献 / 视图 / 权限。
	svc := service.NewPluginService(reg, repo, newSettingsStub(), service.WithPluginHost(host))
	_, err = svc.SetEnabled(ctx, "demo-ext", true)
	require.NoError(t, err)
	require.True(t, reg.Enabled("demo-ext"), "用户启用后生效")

	items := reg.AllContributions()[plugin.SurfaceEntryContextMenu]
	require.Len(t, items, 1, "manifest 里声明的界面贡献要进清单")
	require.Equal(t, "demo-ext", items[0].Plugin, "归属由宿主注入")
	require.Equal(t, "log", items[0].Action)

	views := reg.AllViews()
	require.Len(t, views, 1, "manifest 里声明的视图要进清单")
	require.Equal(t, "demo-ext", views[0].Plugin)

	meta, ok := reg.Meta("demo-ext")
	require.True(t, ok)
	require.Equal(t, []string{"entries:read", "data", "sync.source"}, meta.Permissions, "权限也要从 manifest 带出来")
	require.Equal(t, "/api/plugin-icons/demo-ext", meta.Icon, "启用后的真身也要带 manifest 图标")
}

// 插件运行时安全：外部插件子进程只拿到最小环境变量白名单，宿主敏感变量不外泄。
func TestPluginChildEnv_OnlyWhitelistedAndInjected(t *testing.T) {
	pluginDir := filepath.Join(t.TempDir(), "demo-ext")
	t.Setenv("KRSS_TEST_SECRET", "super-secret-value")
	t.Setenv("PATH", "/usr/local/bin:/usr/bin")
	t.Setenv("HTTPS_PROXY", "http://krss:secret-pass@127.0.0.1:7890")
	// 真实用户 HOME / TMPDIR 不得被插件继承（先建临时目录再改 TMPDIR，避免影响 t.TempDir）。
	t.Setenv("HOME", "/Users/real-user")
	t.Setenv("TMPDIR", "/tmp/real-tmp-placeholder")

	env := service.PluginChildEnv(pluginDir, "/tmp/plugin.sock", "tok-123", "demo-ext", "http://127.0.0.1:8082", false, "")
	joined := strings.Join(env, "\n")

	require.NotContains(t, joined, "KRSS_TEST_SECRET", "宿主敏感变量不许继承给插件")
	require.NotContains(t, joined, "super-secret-value")
	require.Contains(t, joined, "PATH=/usr/local/bin:/usr/bin", "PATH 必须放行")
	// 代理 URL 内嵌的账号口令要剥掉，不把宿主代理凭据泄漏给插件。
	require.Contains(t, joined, "HTTPS_PROXY=http://127.0.0.1:7890")
	require.NotContains(t, joined, "secret-pass", "代理口令不许进插件环境")
	require.NotContains(t, joined, "krss:secret-pass")

	// 环境隔离：HOME / TMPDIR / XDG 一律指到插件专属目录，不继承真实用户 HOME / 临时目录。
	require.Contains(t, joined, "HOME="+filepath.Join(pluginDir, ".home"))
	require.Contains(t, joined, "TMPDIR="+filepath.Join(pluginDir, "tmp"))
	require.Contains(t, joined, "XDG_CONFIG_HOME="+filepath.Join(pluginDir, ".home", ".config"))
	require.Contains(t, joined, "XDG_DATA_HOME="+filepath.Join(pluginDir, ".home", ".local", "share"))
	require.NotContains(t, joined, "/Users/real-user", "真实 HOME 不得进插件环境")
	require.NotContains(t, joined, "/tmp/real-tmp-placeholder", "真实 TMPDIR 不得进插件环境")

	for _, want := range []string{
		"KRSS_PLUGIN_SOCKET=/tmp/plugin.sock",
		"KRSS_PLUGIN_TOKEN=tok-123",
		"KRSS_PLUGIN_ID=demo-ext",
		"KRSS_PLUGIN_API=http://127.0.0.1:8082",
	} {
		require.Contains(t, joined, want, "四个 KRSS_PLUGIN_* 必须注入")
	}
	require.NotContains(t, joined, "KRSS_PLUGIN_REMOTE_ACCESS", "普通插件不注入远程访问标记")
}

// 远程访问插件（已授权）：包装进程据此跳过 CPU / 地址空间 rlimit，环境标记必须注入。
func TestPluginChildEnv_RemoteAccessInjectsFlag(t *testing.T) {
	pluginDir := filepath.Join(t.TempDir(), "remote-ext")
	env := service.PluginChildEnv(pluginDir, "/tmp/plugin.sock", "tok-123", "remote-ext", "http://127.0.0.1:8082", true, "")
	joined := strings.Join(env, "\n")
	require.Contains(t, joined, "KRSS_PLUGIN_REMOTE_ACCESS=1")
}

// 插件运行时安全：entrypoint 逃逸出插件目录会被拒收（纵深防御，安装包解压时已有同名校验）。
func TestResolvePluginEntry_RejectsEscape(t *testing.T) {
	abs, err := service.ResolvePluginEntry("/data/plugins/demo-ext", "./demo-ext", "demo-ext")
	require.NoError(t, err)
	require.Equal(t, "/data/plugins/demo-ext/demo-ext", abs)

	_, err = service.ResolvePluginEntry("/data/plugins/demo-ext", "../../etc/passwd", "demo-ext")
	require.Error(t, err)
	require.Contains(t, err.Error(), "越出插件目录")
}

// 插件运行时安全：plugin.log 超过阈值后轮转，旧内容进 plugin.log.1（只保留一代），新文件为空。
func TestOpenPluginLog_RotatesWhenOversized(t *testing.T) {
	dir := t.TempDir()
	restore := service.SetPluginLogMaxBytesForTest(64)
	t.Cleanup(restore)

	// 先放一个旧的 .1，验证轮转时会被覆盖（只留一代）。
	require.NoError(t, os.WriteFile(filepath.Join(dir, "plugin.log.1"), []byte("STALE"), 0o600))

	// 第一次打开：文件不存在 ⇒ 不轮转，写入超过阈值的内容。
	f, err := service.OpenPluginLog(dir)
	require.NoError(t, err)
	_, err = f.WriteString(strings.Repeat("x", 100))
	require.NoError(t, err)
	require.NoError(t, f.Close())

	// 再次打开：旧文件超过阈值 ⇒ 轮转到 .1，新建空文件。
	f2, err := service.OpenPluginLog(dir)
	require.NoError(t, err)
	info, err := f2.Stat()
	require.NoError(t, err)
	require.Zero(t, info.Size(), "轮转后新的 plugin.log 应为空")
	require.NoError(t, f2.Close())

	backup, err := os.ReadFile(filepath.Join(dir, "plugin.log.1"))
	require.NoError(t, err, "旧内容进 plugin.log.1")
	require.NotEqual(t, "STALE", string(backup), "旧的 .1 应被删掉，只保留一代")
	require.Equal(t, 100, len(backup))
	require.Equal(t, strings.Repeat("x", 100), string(backup))
}
