package service

import (
	"context"
	"fmt"
	"io"
	"net/http"
	"os"
	"strings"
	"sync/atomic"
	"time"
)

// defaultGitHubMirrors 直连 GitHub 不通时的加速前缀（与 Magpie 同一思路：
// 镜像只是「前缀 + 完整 GitHub URL」，官方地址永远排第一，失败才回退）。
// 可用 KRSS_GITHUB_MIRRORS 覆盖（逗号分隔；off/0/false 关闭）。
var defaultGitHubMirrors = []string{"https://gh-proxy.com"}

// githubMirrorPrefixes 返回当前启用的镜像前缀列表（已去空白/尾部斜杠）。
func githubMirrorPrefixes() []string {
	// 运行期由设置页写入的配置优先（nil = 没配过，走环境变量/默认）。
	if p := runtimeMirrorPrefixes.Load(); p != nil {
		return *p
	}
	raw, ok := os.LookupEnv("KRSS_GITHUB_MIRRORS")
	if !ok {
		return defaultGitHubMirrors
	}
	switch strings.ToLower(strings.TrimSpace(raw)) {
	case "", "off", "0", "false", "no":
		return nil
	}
	out := make([]string, 0, 4)
	for _, p := range strings.Split(raw, ",") {
		if p = strings.TrimRight(strings.TrimSpace(p), "/"); p != "" {
			out = append(out, p)
		}
	}
	return out
}

// runtimeMirrorPrefixes 设置页保存后的镜像配置（空切片 = 明确关闭）。
var runtimeMirrorPrefixes atomic.Pointer[[]string]

// setRuntimeMirrorPrefixes 更新运行期镜像配置；nil 表示回退到环境变量/默认。
func setRuntimeMirrorPrefixes(prefixes []string) {
	if prefixes == nil {
		runtimeMirrorPrefixes.Store(nil)
		return
	}
	clean := make([]string, 0, len(prefixes))
	for _, p := range prefixes {
		if p = strings.TrimRight(strings.TrimSpace(p), "/"); p != "" {
			clean = append(clean, p)
		}
	}
	runtimeMirrorPrefixes.Store(&clean)
}

// isGitHubURL 只对 GitHub 的仓库/原始文件地址套镜像，其它源（自建镜像、内网）保持原样。
func isGitHubURL(raw string) bool {
	lower := strings.ToLower(raw)
	return strings.HasPrefix(lower, "https://github.com/") ||
		strings.HasPrefix(lower, "http://github.com/") ||
		strings.HasPrefix(lower, "https://raw.githubusercontent.com/") ||
		strings.HasPrefix(lower, "https://objects.githubusercontent.com/") ||
		strings.HasPrefix(lower, "https://release-assets.githubusercontent.com/") ||
		strings.HasPrefix(lower, "https://codeload.github.com/")
}

// githubURLCandidates 官方地址在前，镜像按配置顺序在后。
func githubURLCandidates(raw string) []string {
	out := []string{raw}
	if !isGitHubURL(raw) {
		return out
	}
	for _, p := range githubMirrorPrefixes() {
		out = append(out, p+"/"+raw)
	}
	return out
}

// doWithGitHubMirrors 依次尝试官方与镜像地址，返回首个 2xx 响应及实际使用的地址。
// 4xx/5xx 与网络错误都继续试下一个；全部失败返回最后一个错误（或状态码错误）。
func doWithGitHubMirrors(ctx context.Context, client *http.Client, rawURL string, headers map[string]string) (*http.Response, string, error) {
	candidates := githubURLCandidates(rawURL)
	var lastErr error
	// 每个候选单独限时：直连 GitHub 常常是「挂着不动」，不能让它吃光总预算。
	attemptClient := *client
	// 只有官方一个候选时（镜像关闭）缩短到 6s：直连不通就尽快报错，别让页面空转十几秒。
	attemptClient.Timeout = 12 * time.Second
	if len(candidates) == 1 {
		attemptClient.Timeout = 6 * time.Second
	}
	for _, u := range candidates {
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
		if err != nil {
			lastErr = err
			continue
		}
		for k, v := range headers {
			req.Header.Set(k, v)
		}
		resp, err := attemptClient.Do(req)
		if err != nil {
			lastErr = err
			continue
		}
		if resp.StatusCode >= 200 && resp.StatusCode < 300 {
			return resp, u, nil
		}
		_, _ = io.Copy(io.Discard, io.LimitReader(resp.Body, 1<<16))
		_ = resp.Body.Close()
		lastErr = fmt.Errorf("返回 %d", resp.StatusCode)
	}
	if lastErr == nil {
		lastErr = fmt.Errorf("没有可用地址")
	}
	return nil, "", lastErr
}
