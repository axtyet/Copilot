package service_test

import (
	"fmt"
	"net"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/service"
)

// wrapFlagForTest 与宿主 plugin_wrap.go 的包装标记保持一致。
const wrapFlagForTest = "--krss-plugin-wrap"

// buildTempGoBinary 把给定 main.go 源码编成临时二进制（测试用插件 helper）。
func buildTempGoBinary(t *testing.T, src string) string {
	t.Helper()
	dir, err := os.MkdirTemp("", "krss-testbin-*")
	require.NoError(t, err)
	mainPath := filepath.Join(dir, "main.go")
	require.NoError(t, os.WriteFile(mainPath, []byte(src), 0o644))
	built := filepath.Join(dir, "probe")
	cmd := exec.Command("go", "build", "-o", built, mainPath)
	cmd.Dir = "../.." // backend/（测试 cwd = backend/internal/service）
	if out, err := cmd.CombinedOutput(); err != nil {
		require.NoError(t, fmt.Errorf("go build: %v: %s", err, out))
	}
	return built
}

// copyFile 复制 helper 二进制到插件目录（0700 目录内，模拟真实插件落位）。
func copyFile(src, dst string) {
	b, err := os.ReadFile(src)
	if err != nil {
		return
	}
	_ = os.WriteFile(dst, b, 0o755)
}

const rlimitProbeSource = `package main

import (
	"fmt"
	"syscall"
)

func main() {
	var noFile, as, fsize, cpu syscall.Rlimit
	_ = syscall.Getrlimit(syscall.RLIMIT_NOFILE, &noFile)
	_ = syscall.Getrlimit(syscall.RLIMIT_AS, &as)
	_ = syscall.Getrlimit(syscall.RLIMIT_FSIZE, &fsize)
	_ = syscall.Getrlimit(syscall.RLIMIT_CPU, &cpu)
	fmt.Printf("NOFILE=%d\n", noFile.Cur)
	fmt.Printf("AS=%d\n", as.Cur)
	fmt.Printf("FSIZE=%d\n", fsize.Cur)
	fmt.Printf("CPU=%d\n", cpu.Cur)
}
`

// parseProbeKV 解析 probe 输出的 KEY=VALUE 行（rlimit 值可能是 RLIM_INFINITY=MaxUint64）。
func parseProbeKV(out string) map[string]uint64 {
	got := make(map[string]uint64)
	for _, line := range strings.Split(out, "\n") {
		k, v, ok := strings.Cut(strings.TrimSpace(line), "=")
		if !ok {
			continue
		}
		n, err := strconv.ParseUint(v, 10, 64)
		if err == nil {
			got[k] = n
		}
	}
	return got
}

// TestPluginWrapper_EnforcesLimitsOnLegacyPlugin 未链接新 SDK 的旧式插件：
// 宿主包装进程在 exec 前已收紧 rlimit，旧插件进程内读回的上限同样被压住。
func TestPluginWrapper_EnforcesLimitsOnLegacyPlugin(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("re-exec 包装进程仅 Unix")
	}
	server := serverBinary(t)
	probe := buildTempGoBinary(t, rlimitProbeSource)

	cmd := exec.Command(server, wrapFlagForTest, probe)
	cmd.Env = append(os.Environ(),
		"KRSS_PLUGIN_WRAP=1",
		"KRSS_PLUGIN_TARGET="+probe,
	)
	out, err := cmd.CombinedOutput()
	require.NoError(t, err, "包装进程 exec 失败: %s", out)

	got := parseProbeKV(string(out))
	require.LessOrEqual(t, got["NOFILE"], uint64(1024), "打开文件数被宿主压到 SDK 常量以内")
	require.LessOrEqual(t, got["FSIZE"], uint64(64<<20), "单文件大小被压住")
	require.LessOrEqual(t, got["CPU"], uint64(300), "CPU 时间被压住")
	if runtime.GOOS == "linux" {
		require.LessOrEqual(t, got["AS"], uint64(2<<30), "地址空间在 Linux 被压住")
	}
}

const fileProbeSource = `package main

import (
	"fmt"
	"os"
)

func main() {
	b, err := os.ReadFile(os.Args[1])
	if err != nil {
		fmt.Printf("ERR %v\n", err)
		os.Exit(2)
	}
	fmt.Printf("OK %d\n", len(b))
}
`

// TestPluginSandbox_DeniesSensitiveAllowsOwn macOS seatbelt profile：
// 宿主敏感路径读被拒，插件自身目录读放行。
func TestPluginSandbox_DeniesSensitiveAllowsOwn(t *testing.T) {
	if runtime.GOOS != "darwin" {
		t.Skip("sandbox-exec 仅 Darwin 提供")
	}
	if !service.SandboxExecAvailable() {
		t.Skip("本机无 sandbox-exec")
	}

	pluginsDir := shortTempDir(t)
	pluginDir := filepath.Join(pluginsDir, "sb-ext")
	require.NoError(t, os.MkdirAll(pluginDir, 0o755))
	helper := buildTempGoBinary(t, fileProbeSource)
	helperCopy := filepath.Join(pluginDir, "probe")
	copyFile(helper, helperCopy)

	profile, err := service.WriteSandboxProfileForTest(pluginDir, filepath.Dir(pluginsDir), false)
	require.NoError(t, err)

	run := func(path string) (string, error) {
		c := exec.Command("/usr/bin/sandbox-exec", "-f", profile, helperCopy, path)
		out, err := c.CombinedOutput()
		return string(out), err
	}

	// 敏感路径：~/.ssh/authorized_keys（存在才验拒绝，避免本机无该文件时差性）。
	if sshKey := filepath.Join(os.Getenv("HOME"), ".ssh", "authorized_keys"); true {
		if _, err := os.Stat(sshKey); err == nil {
			out, err := run(sshKey)
			require.Error(t, err, "读 ~/.ssh 应被拒: %s", out)
			require.Contains(t, out, "operation not permitted")
		}
	}

	// 自身目录必须可读（含 helper 二进制自身）。
	out, err := run(helperCopy)
	require.NoError(t, err, "读自身目录应放行: %s", out)
	require.Contains(t, out, "OK")
}

const sandboxEscapeProbeSource = `package main

import (
	"fmt"
	"net"
	"os"
	"os/exec"
	"time"
)

func main() {
	switch os.Args[1] {
	case "read":
		b, err := os.ReadFile(os.Args[2])
		if err != nil {
			fmt.Println("ERR", err)
			os.Exit(2)
		}
		fmt.Println("OK", len(b))
	case "dir":
		entries, err := os.ReadDir(os.Args[2])
		if err != nil {
			fmt.Println("ERR", err)
			os.Exit(2)
		}
		fmt.Println("OK", len(entries))
	case "write":
		if err := os.WriteFile(os.Args[2], []byte("x"), 0o600); err != nil {
			fmt.Println("ERR", err)
			os.Exit(2)
		}
		fmt.Println("OK")
	case "tcp":
		c, err := net.DialTimeout("tcp", os.Args[2], time.Second)
		if err != nil {
			fmt.Println("ERR", err)
			os.Exit(2)
		}
		c.Close()
		fmt.Println("OK")
	case "unix-self":
		_ = os.Remove(os.Args[2])
		l, err := net.Listen("unix", os.Args[2])
		if err != nil {
			fmt.Println("ERR", err)
			os.Exit(2)
		}
		defer l.Close()
		go func() {
			for {
				c, err := l.Accept()
				if err != nil {
					return
				}
				c.Write([]byte("ok"))
				c.Close()
			}
		}()
		c, err := net.DialTimeout("unix", os.Args[2], time.Second)
		if err != nil {
			fmt.Println("ERR", err)
			os.Exit(2)
		}
		buf := make([]byte, 2)
		_, err = c.Read(buf)
		c.Close()
		if err != nil || string(buf) != "ok" {
			fmt.Println("ERR", err)
			os.Exit(2)
		}
		fmt.Println("OK")
	case "unix-connect":
		c, err := net.DialTimeout("unix", os.Args[2], time.Second)
		if err != nil {
			fmt.Println("ERR", err)
			os.Exit(2)
		}
		c.Close()
		fmt.Println("OK")
	case "fork":
		if err := exec.Command("/usr/bin/true").Run(); err != nil {
			fmt.Println("ERR", err)
			os.Exit(2)
		}
		fmt.Println("OK")
	}
}
`

// TestPluginSandbox_BlocksHomeNetworkForkAllowsSocket（审查 P1-1 / P1-2）：
// 整个家目录不可读写；回环出站被拒（公网直连保留给官方插件）；派生子进程被拒；
// 只放行插件自身 plugin.sock。
func TestPluginSandbox_BlocksHomeNetworkForkAllowsSocket(t *testing.T) {
	if runtime.GOOS != "darwin" {
		t.Skip("sandbox-exec 仅 Darwin 提供")
	}
	if !service.SandboxExecAvailable() {
		t.Skip("本机无 sandbox-exec")
	}

	pluginsDir := shortTempDir(t)
	pluginDir := filepath.Join(pluginsDir, "sb-escape")
	require.NoError(t, os.MkdirAll(pluginDir, 0o755))
	helper := buildTempGoBinary(t, sandboxEscapeProbeSource)
	helperCopy := filepath.Join(pluginDir, "probe")
	copyFile(helper, helperCopy)

	profile, err := service.WriteSandboxProfileForTest(pluginDir, pluginsDir, false)
	require.NoError(t, err)
	run := func(args ...string) (string, error) {
		c := exec.Command("/usr/bin/sandbox-exec", append([]string{"-f", profile, helperCopy}, args...)...)
		out, err := c.CombinedOutput()
		return strings.TrimSpace(string(out)), err
	}

	home, err := os.UserHomeDir()
	require.NoError(t, err)
	// 家目录下的常见敏感目录（以前 allow default 时可读可写）：内容读取与目录枚举都拒。
	for _, rel := range []string{"Library", "Documents", "Downloads", "Desktop"} {
		dir := filepath.Join(home, rel)
		if _, statErr := os.Stat(dir); statErr != nil {
			continue
		}
		out, err := run("dir", dir)
		require.Error(t, err, "列举家目录 %s 应被拒: %s", dir, out)
		require.Contains(t, out, "operation not permitted")
	}
	writeTarget := filepath.Join(home, "Documents", ".krss-sandbox-escape-probe")
	if _, statErr := os.Stat(filepath.Dir(writeTarget)); statErr == nil {
		out, err := run("write", writeTarget)
		require.Error(t, err, "写家目录 Documents 应被拒: %s", out)
		require.Contains(t, out, "operation not permitted")
		_, statErr := os.Stat(writeTarget)
		require.True(t, os.IsNotExist(statErr), "被拒后不应留下文件")
	}

	// 自身目录读写放行。
	ownFile := filepath.Join(pluginDir, "state.txt")
	require.NoError(t, os.WriteFile(ownFile, []byte("own"), 0o600))
	out, err := run("read", ownFile)
	require.NoError(t, err, "读自身目录应放行: %s", out)
	out, err = run("write", filepath.Join(pluginDir, "state2.txt"))
	require.NoError(t, err, "写自身目录应放行: %s", out)

	// 直连本地监听端口：网络全封，必须被拒。
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	require.NoError(t, err)
	defer ln.Close()
	out, err = run("tcp", ln.Addr().String())
	require.Error(t, err, "插件直连 TCP 应被拒: %s", out)
	require.Contains(t, out, "operation not permitted")

	// 自身 plugin.sock 放行（宿主 RPC 依赖）。
	out, err = run("unix-self", filepath.Join(pluginDir, "plugin.sock"))
	require.NoError(t, err, "插件自身 plugin.sock 应放行: %s", out)
	require.Contains(t, out, "OK")

	// 派生子进程被拒。
	out, err = run("fork")
	require.Error(t, err, "派生子进程应被拒: %s", out)
	require.Contains(t, out, "operation not permitted")
}

// readProfileForTest 生成并读回 seatbelt profile 文本（Darwin 文本口径断言用）。
func readProfileForTest(t *testing.T, pluginDir, dataDir string, remoteAccess bool) string {
	t.Helper()
	path, err := service.WriteSandboxProfileForTest(pluginDir, dataDir, remoteAccess)
	require.NoError(t, err)
	raw, err := os.ReadFile(path)
	require.NoError(t, err)
	return string(raw)
}

// TestSandboxProfile_StrictNetworkLocked 普通插件 profile：回环出站 / TCP 入站封死、fork 禁止、
// 不出现 network-bind 放宽规则；自身 plugin.sock 仍放行。
func TestSandboxProfile_StrictNetworkLocked(t *testing.T) {
	if runtime.GOOS != "darwin" {
		t.Skip("profile 仅 Darwin 生成")
	}
	pluginsDir := shortTempDir(t)
	pluginDir := filepath.Join(pluginsDir, "sb-strict")
	require.NoError(t, os.MkdirAll(pluginDir, 0o755))

	profile := readProfileForTest(t, pluginDir, pluginsDir, false)
	require.Contains(t, profile, `(deny network-outbound (remote ip "localhost:*"))`)
	require.Contains(t, profile, "(deny network-inbound)")
	require.Contains(t, profile, "(deny process-fork)")
	require.Contains(t, profile, "plugin.sock")
	require.NotContains(t, profile, "network-bind")
	require.NotContains(t, profile, `(allow network-inbound (local ip "localhost:*"))`)
	// 自身 socket 路径用引号包住（EvalSymlinks 后的真实路径，/tmp → /private/tmp 这类解析）。
	realPluginDir, err := filepath.EvalSymlinks(pluginDir)
	require.NoError(t, err)
	require.Contains(t, profile, fmt.Sprintf("%q", filepath.Join(realPluginDir, "plugin.sock")))
}

// TestSandboxProfile_DataDirAllowsOnlyOwnPluginData 持久数据目录：只放行本插件自己的
// <dataDir>/plugin-data/<id>，同一根下的其它插件数据目录仍被 deny 拦住。
func TestSandboxProfile_DataDirAllowsOnlyOwnPluginData(t *testing.T) {
	if runtime.GOOS != "darwin" {
		t.Skip("profile 仅 Darwin 生成")
	}
	root := shortTempDir(t)
	pluginDir := filepath.Join(root, "plugins", "sb-data")
	require.NoError(t, os.MkdirAll(pluginDir, 0o755))
	ownData := filepath.Join(root, "plugin-data", "sb-data")
	otherData := filepath.Join(root, "plugin-data", "other")
	require.NoError(t, os.MkdirAll(ownData, 0o700))
	require.NoError(t, os.MkdirAll(otherData, 0o700))

	profile := readProfileForTest(t, pluginDir, root, false)
	realOwn, err := filepath.EvalSymlinks(ownData)
	require.NoError(t, err)
	realOther, err := filepath.EvalSymlinks(otherData)
	require.NoError(t, err)
	require.Contains(t, profile, fmt.Sprintf("(allow file-read* file-write* (subpath %q))", realOwn))
	require.NotContains(t, profile, fmt.Sprintf("(allow file-read* file-write* (subpath %q))", realOther))
	// 宿主数据目录整体仍被 deny（放行规则只是追加在 deny 之后的例外）。
	realRoot, err := filepath.EvalSymlinks(root)
	require.NoError(t, err)
	require.Contains(t, profile, fmt.Sprintf("(deny file-read* file-write* (subpath %q))", realRoot))
}

// TestSandboxProfile_RemoteAccessRelaxedNetworkKeepsForkAndFileDeny 远程访问插件 profile：
// 回环出站 / 入站 / 本地绑定放行，但 fork 拒绝、家目录与数据目录读写拒绝保持不变。
func TestSandboxProfile_RemoteAccessRelaxedNetworkKeepsForkAndFileDeny(t *testing.T) {
	if runtime.GOOS != "darwin" {
		t.Skip("profile 仅 Darwin 生成")
	}
	pluginsDir := shortTempDir(t)
	pluginDir := filepath.Join(pluginsDir, "sb-remote")
	require.NoError(t, os.MkdirAll(pluginDir, 0o755))

	profile := readProfileForTest(t, pluginDir, pluginsDir, true)
	require.Contains(t, profile, `(allow network-outbound (remote ip "localhost:*"))`)
	require.Contains(t, profile, `(allow network-inbound (local ip "localhost:*"))`)
	require.Contains(t, profile, `(allow network-bind (local ip "localhost:*"))`)
	require.Contains(t, profile, "plugin.sock")
	require.Contains(t, profile, "(deny process-fork)")
	require.NotContains(t, profile, `(deny network-outbound (remote ip "localhost:*"))`)
	// 宿主数据目录 + 家目录两道内容读写拒绝都在。
	require.GreaterOrEqual(t, strings.Count(profile, "deny file-read* file-write*"), 2)
}

// TestSandboxProfile_WrittenFileMode0600 profile 文件权限收紧到 owner 读写。
func TestSandboxProfile_WrittenFileMode0600(t *testing.T) {
	if runtime.GOOS != "darwin" {
		t.Skip("profile 仅 Darwin 生成")
	}
	pluginsDir := shortTempDir(t)
	pluginDir := filepath.Join(pluginsDir, "sb-mode")
	require.NoError(t, os.MkdirAll(pluginDir, 0o755))
	path, err := service.WriteSandboxProfileForTest(pluginDir, pluginsDir, false)
	require.NoError(t, err)
	info, err := os.Stat(path)
	require.NoError(t, err)
	require.Equal(t, os.FileMode(0o600), info.Mode().Perm())
}

// TestPluginWrapper_RemoteAccessSkipsCPUAndAS 远程访问标记下，包装进程跳过 CPU / 地址空间 rlimit，
// NOFILE / FSIZE 仍收紧（长驻隧道进程口径，与 SDK 自限一致）。
func TestPluginWrapper_RemoteAccessSkipsCPUAndAS(t *testing.T) {
	if runtime.GOOS == "windows" {
		t.Skip("re-exec 包装进程仅 Unix")
	}
	server := serverBinary(t)
	probe := buildTempGoBinary(t, rlimitProbeSource)

	cmd := exec.Command(server, wrapFlagForTest, probe)
	cmd.Env = append(os.Environ(),
		"KRSS_PLUGIN_WRAP=1",
		"KRSS_PLUGIN_TARGET="+probe,
		"KRSS_PLUGIN_REMOTE_ACCESS=1",
	)
	out, err := cmd.CombinedOutput()
	require.NoError(t, err, "包装进程 exec 失败: %s", out)

	got := parseProbeKV(string(out))
	require.LessOrEqual(t, got["NOFILE"], uint64(1024), "打开文件数仍被收紧")
	require.LessOrEqual(t, got["FSIZE"], uint64(64<<20), "单文件大小仍被收紧")
	require.Greater(t, got["CPU"], uint64(300), "CPU 累计时间上限跳过（长驻隧道进程）")
	if runtime.GOOS == "linux" {
		require.Greater(t, got["AS"], uint64(2<<30), "地址空间上限跳过（Linux）")
	}
}

// TestSandboxProfile_LocalNetworkAllowsLoopbackOutbound local.network 插件：回环出站放行到
// 本机任意端口（Nowledge Mem 等），回环入站 / 本地绑定 / fork / 文件隔离仍保持拒绝。
func TestSandboxProfile_LocalNetworkAllowsLoopbackOutbound(t *testing.T) {
	if runtime.GOOS != "darwin" {
		t.Skip("profile 仅 Darwin 生成")
	}
	pluginsDir := shortTempDir(t)
	pluginDir := filepath.Join(pluginsDir, "sb-localnet")
	require.NoError(t, os.MkdirAll(pluginDir, 0o755))
	path, err := service.WriteSandboxProfileLocalNetworkForTest(pluginDir, pluginsDir, true)
	require.NoError(t, err)
	raw, err := os.ReadFile(path)
	require.NoError(t, err)
	profile := string(raw)
	require.Contains(t, profile, `(allow network-outbound (remote ip "localhost:*"))`)
	require.NotContains(t, profile, `(deny network-outbound (remote ip "localhost:*"))`)
	require.Contains(t, profile, "(deny network-inbound)")
	require.Contains(t, profile, "(deny process-fork)")
	require.NotContains(t, profile, "(allow network-bind")
	require.NotContains(t, profile, `(allow network-inbound (local ip "localhost:*"))`)
	// localNetwork=false 时仍按普通插件封死回环出站。
	path, err = service.WriteSandboxProfileLocalNetworkForTest(pluginDir, pluginsDir, false)
	require.NoError(t, err)
	raw, err = os.ReadFile(path)
	require.NoError(t, err)
	require.Contains(t, string(raw), `(deny network-outbound (remote ip "localhost:*"))`)

	if !service.SandboxExecAvailable() {
		t.Skip("本机无 sandbox-exec")
	}
	helper := buildTempGoBinary(t, sandboxEscapeProbeSource)
	helperCopy := filepath.Join(pluginDir, "probe")
	copyFile(helper, helperCopy)
	ln, err := net.Listen("tcp", "127.0.0.1:0")
	require.NoError(t, err)
	defer ln.Close()
	path, err = service.WriteSandboxProfileLocalNetworkForTest(pluginDir, pluginsDir, true)
	require.NoError(t, err)
	out, err := exec.Command("/usr/bin/sandbox-exec", "-f", path, helperCopy, "tcp", ln.Addr().String()).CombinedOutput()
	require.NoError(t, err, "local.network 插件应可直连本机服务: %s", out)
	require.Contains(t, string(out), "OK")
}

// TestPluginSandbox_AllowsHostAPILoopbackOnly：插件回调宿主 HTTP API 时，seatbelt 必须只放行
// 宿主 API 基址的精确回环端口（KRSS_PLUGIN_API），其它回环端口仍然拒绝。
func TestPluginSandbox_AllowsHostAPILoopbackOnly(t *testing.T) {
	if runtime.GOOS != "darwin" {
		t.Skip("sandbox-exec 仅 Darwin 提供")
	}
	if !service.SandboxExecAvailable() {
		t.Skip("本机无 sandbox-exec")
	}

	pluginsDir := shortTempDir(t)
	pluginDir := filepath.Join(pluginsDir, "sb-host-api")
	require.NoError(t, os.MkdirAll(pluginDir, 0o755))
	helper := buildTempGoBinary(t, sandboxEscapeProbeSource)
	helperCopy := filepath.Join(pluginDir, "probe")
	copyFile(helper, helperCopy)

	hostAPI, err := net.Listen("tcp", "127.0.0.1:0")
	require.NoError(t, err)
	defer hostAPI.Close()
	other, err := net.Listen("tcp", "127.0.0.1:0")
	require.NoError(t, err)
	defer other.Close()

	profile, err := service.WriteSandboxProfileForTest(pluginDir, pluginsDir, false, "http://"+hostAPI.Addr().String())
	require.NoError(t, err)
	raw, err := os.ReadFile(profile)
	require.NoError(t, err)
	require.Contains(t, string(raw), fmt.Sprintf("(allow network-outbound (remote ip \"localhost:%d\"))", hostAPI.Addr().(*net.TCPAddr).Port))

	run := func(args ...string) (string, error) {
		c := exec.Command("/usr/bin/sandbox-exec", append([]string{"-f", profile, helperCopy}, args...)...)
		out, err := c.CombinedOutput()
		return strings.TrimSpace(string(out)), err
	}
	out, err := run("tcp", hostAPI.Addr().String())
	require.NoError(t, err, "宿主 API 端口应放行: %s", out)
	require.Contains(t, out, "OK")
	out, err = run("tcp", other.Addr().String())
	require.Error(t, err, "非宿主 API 回环端口应仍被拒: %s", out)
	require.Contains(t, out, "operation not permitted")

	// apiBase 为空 / 非回环 / 非 http 时不生成放行规则。
	for _, base := range []string{"", "https://127.0.0.1:8080", "http://192.168.1.5:8080", "http://127.0.0.1:bad"} {
		p, err := service.WriteSandboxProfileForTest(pluginDir, pluginsDir, false, base)
		require.NoError(t, err)
		b, err := os.ReadFile(p)
		require.NoError(t, err)
		require.NotContains(t, string(b), "(allow network-outbound (remote ip \"localhost:", "apiBase=%q 不应生成回环放行", base)
	}
}
