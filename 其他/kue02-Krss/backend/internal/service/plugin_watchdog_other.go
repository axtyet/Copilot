//go:build !darwin

package service

// 非 Darwin 平台内存限制由 rlimit（Linux RLIMIT_AS）或 Job Object（Windows）承接，
// 不启动 RSS 采样看门狗。

// startMemoryWatchdog 占位：非 Darwin 无操作。
func (h *PluginHost) startMemoryWatchdog(p *externalPluginProcess) {}
