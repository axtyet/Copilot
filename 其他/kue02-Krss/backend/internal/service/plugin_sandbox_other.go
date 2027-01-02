//go:build !darwin

package service

// 非 Darwin 平台没有 macOS seatbelt 沙箱；文件隔离退化为环境变量隔离（独立
// HOME/TMPDIR/XDG），Landlock / bwrap 等后续批次再评估，边界见 docs/plugins/security.md。

// sandboxExecPath 仅 Darwin 有 sandbox-exec 可执行文件；非 Darwin 留空，调用方先判 sandboxExecAvailable()。
const sandboxExecPath = ""

// sandboxExecAvailable 仅 Darwin 提供 sandbox-exec。
func sandboxExecAvailable() bool { return false }

// writeSandboxProfile 非 Darwin 无 profile 可写，返回空路径（调用方据此不套沙箱）。
// remoteAccess / localNetwork 参数预留（非 Darwin 沙箱策略不变）。
func (h *PluginHost) writeSandboxProfile(pluginDir string, remoteAccess, localNetwork bool) (string, error) {
	return "", nil
}
