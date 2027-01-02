//go:build darwin

package service

import (
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// defaultMemoryWatchdog Darwin 默认值：RSS 软上限 2 GiB，5s 采样一次。
// 阈值可经 WithPluginMemoryWatchdog 调整；rlimit 在 Darwin 收不住内存（见 plugin_limits_darwin.go）。
func defaultMemoryWatchdog() (int64, time.Duration) {
	return 2 << 30, 5 * time.Second
}

// sandboxExecPath macOS legacy seatbelt 沙箱执行器（/usr/bin/sandbox-exec）。
const sandboxExecPath = "/usr/bin/sandbox-exec"

// sandboxProfileFile 插件目录内的 profile 文件名。
const sandboxProfileFile = "plugin.sb"

// sandboxExecAvailable 本机 sandbox-exec 是否存在且可执行。不可用时宿主退回环境隔离
// （独立 HOME/TMPDIR/XDG）+ 无 OS 级文件沙箱，边界见 docs/plugins/security.md。
func sandboxExecAvailable() bool {
	info, err := os.Stat(sandboxExecPath)
	if err != nil {
		return false
	}
	return !info.IsDir() && info.Mode().Perm()&0o111 != 0
}

// writeSandboxProfile 生成某插件的 seatbelt profile 并落盘到插件目录（0600），返回 profile 路径。
//
// 规则口径：allow default 打底（保证 Go/Node 运行库、动态链接器、证书读取不被误伤），
// 再拒绝宿主数据目录与整个用户家目录（Library / Documents / Downloads / Desktop / Pictures 等
// 全部内容读写），最后重新放行插件自身目录（含 .home / tmp / socket / settings.json）。
// 子进程派生由 deny process-fork 封死。
//
// remoteAccess=false（普通插件）：
// 网络封死回环出站与 TCP 入站，只放行自身 plugin.sock 的 Unix socket 供宿主 RPC；
// 公网直连保留（官方 bark 推送 / B 站扫码登录直接用 net/http，不走宿主 /net）。
//
// remoteAccess=true（声明 remote.access 且已授权的隧道插件）：在文件隔离 / fork 拒绝全部保留的
// 前提下，额外放行回环出站（连 KRSS_PLUGIN_API 与本地 metrics 监听）、回环网络入站与本地地址
// 绑定（network-inbound / network-bind）；公网出站仍走 allow default，不额外放开。
//
// localNetwork=true（声明 local.network 且已授权）：仅额外放行回环出站（连接本机服务，如
// Nowledge Mem），不放开回环入站 / 本地绑定；与 remoteAccess 可同时成立。
// 路径必须用 EvalSymlinks 解析后的真实路径（/tmp 在 macOS 上指向 /private/tmp，不解析会导致 deny 不命中）。
func (h *PluginHost) writeSandboxProfile(pluginDir string, remoteAccess, localNetwork bool) (string, error) {
	dataDir := h.dataDir
	if dataDir == "" {
		dataDir = filepath.Dir(h.dir)
	}
	realPluginDir := evalRealPath(pluginDir)
	realDataDir := evalRealPath(dataDir)
	socketPath := filepath.Join(realPluginDir, pluginSocketFile)

	var home string
	if h, err := os.UserHomeDir(); err == nil && h != "" {
		home = evalRealPath(h)
	}

	var b strings.Builder
	b.WriteString("(version 1)\n(allow default)\n")
	// 宿主数据目录（数据库 / 配置 / 其它插件目录）：拒绝内容读写；放行元数据（stat / 遍历），
	// 否则 getcwd 解析父目录链会 EPERM，shell 脚本 / 部分程序起不来。
	if realDataDir != "" {
		fmt.Fprintf(&b, "(deny file-read* file-write* (subpath %q))\n", realDataDir)
		fmt.Fprintf(&b, "(allow file-read-metadata (subpath %q))\n", realDataDir)
	}
	// 整个用户家目录一概拒绝内容读写（不只是几个 dotdir）：插件只能读自身目录与系统运行库。
	// 家目录内放行元数据仅用于解析插件自身目录的父级路径，不开放目录枚举与文件内容。
	if home != "" {
		fmt.Fprintf(&b, "(deny file-read* file-write* (subpath %q))\n", home)
		fmt.Fprintf(&b, "(allow file-read-metadata (subpath %q))\n", home)
	}
	b.WriteString("; 重新放行插件自身目录（含 .home / tmp / socket / settings.json）\n")
	fmt.Fprintf(&b, "(allow file-read* file-write* (subpath %q))\n", realPluginDir)
	// 持久数据目录（<dataDir>/plugin-data/<id>）：位于被拒的数据目录内，只放行本插件自己的目录
	// （KRSS_PLUGIN_DATA_DIR，跨更新保留）；其它插件 / 宿主数据仍被上面的 deny 拦住。
	if dataDir := h.DataDir(filepath.Base(realPluginDir)); dataDir != "" {
		b.WriteString("; 放行本插件持久数据目录（KRSS_PLUGIN_DATA_DIR，跨更新保留）\n")
		fmt.Fprintf(&b, "(allow file-read* file-write* (subpath %q))\n", evalRealPath(dataDir))
	}

	// 网络：普通插件封回环出站（仅精确放行宿主自身 HTTP API 端口）与任意 TCP 入站；
	// 远程访问隧道插件不封回环出站（KRSS_PLUGIN_API / 本地 metrics / 本地监听都要用）；
	// 公网直连保留（bark 推送、B 站/知乎扫码登录等官方插件直接用 net/http，不走宿主 /net）。
	if remoteAccess {
		// 远程访问隧道插件：回环出站（KRSS_PLUGIN_API / 本地 metrics）、回环入站与本地绑定放行；
		// fork 拒绝与文件隔离保持不变。allow default 已允许回环出站，这里无需再写 allow。
		b.WriteString("; 远程访问插件：放行回环出站 / 回环入站 / 本地地址绑定（隧道与本地 metrics 监听）\n")
		b.WriteString("(allow network-outbound (remote ip \"localhost:*\"))\n")
	} else if localNetwork {
		// 本机服务访问插件：只放行回环出站（连接本机 Nowledge Mem 等），入站/绑定仍由下面 deny。
		b.WriteString("; local.network 插件：放行回环出站（连接本机服务）\n")
		b.WriteString("(allow network-outbound (remote ip \"localhost:*\"))\n")
	} else {
		b.WriteString("(deny network-outbound (remote ip \"localhost:*\"))\n")
		if hostPort := hostAPILoopbackPort(h.apiBase); hostPort != "" {
			// 普通插件：只放行宿主自身 HTTP API 的精确回环端口（插件走 KRSS_PLUGIN_API 回调
			// /api/plugins/<自己>/{data,net}，入站由 token 中间件限制只能访问自己）；其它回环端口仍然拒绝。
			b.WriteString("; 唯一例外：宿主自身 HTTP API 的回环端口（插件回调 /data、/net，token 限制只能访问自己）。\n")
			fmt.Fprintf(&b, "(allow network-outbound (remote ip \"localhost:%s\"))\n", hostPort)
		}
	}
	b.WriteString("(deny network-inbound)\n")
	if remoteAccess {
		b.WriteString("(allow network-inbound (local ip \"localhost:*\"))\n")
		b.WriteString("(allow network-bind (local ip \"localhost:*\"))\n")
	}
	fmt.Fprintf(&b, "(allow network-inbound (local unix-socket (path %q)))\n", socketPath)
	fmt.Fprintf(&b, "(allow network-outbound (remote unix-socket (path %q)))\n", socketPath)
	b.WriteString("; 禁止派生子进程（Go runtime 线程不受影响）\n")
	b.WriteString("(deny process-fork)\n")

	profilePath := filepath.Join(pluginDir, sandboxProfileFile)
	if err := os.WriteFile(profilePath, []byte(b.String()), 0o600); err != nil {
		return "", err
	}
	return profilePath, nil
}

// evalRealPath 解析符号链接后的真实绝对路径；解析失败时退回原路径。
// hostAPILoopbackPort 从宿主 API 基址里取回环端口；仅 http + localhost/127.0.0.1/::1 才放行，
// 非回环地址不做额外规则（seatbelt 默认允许公网/非回环直连）。解析失败返回空串。
func hostAPILoopbackPort(apiBase string) string {
	u, err := url.Parse(strings.TrimSpace(apiBase))
	if err != nil || u.Scheme != "http" {
		return ""
	}
	host := u.Hostname()
	if host != "localhost" && host != "127.0.0.1" && host != "::1" {
		return ""
	}
	port := u.Port()
	n, err := strconv.Atoi(port)
	if err != nil || n < 1 || n > 65535 {
		return ""
	}
	return strconv.Itoa(n)
}

func evalRealPath(p string) string {
	if resolved, err := filepath.EvalSymlinks(p); err == nil {
		return resolved
	}
	abs, err := filepath.Abs(p)
	if err != nil {
		return p
	}
	return abs
}
