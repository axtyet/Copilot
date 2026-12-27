package service

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"

	"github.com/yuin/goldmark"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/pkg/network"
)

// DefaultPluginMarketURL 官方插件仓的 registry.json（kue02/krss-plugins）。
// 可用环境变量 KRSS_PLUGIN_MARKET_URL 覆盖（私有镜像 / 自建源）。
const DefaultPluginMarketURL = "https://raw.githubusercontent.com/kue02/krss-plugins/main/registry.json"

// marketPlatformMaxBytes 单个平台包下载上限（与上传安装的 64MB 口径一致）。
const marketPlatformMaxBytes = 64 << 20

// marketCacheTTL registry.json 的内存缓存时长，避免每次打开插件页都打 GitHub。
const marketCacheTTL = 5 * time.Minute

// DefaultPluginTopicAPI 用 GitHub topic 发现社区插件（P5）。它只负责「发现」，
// 社区插件没有官方 registry 的平台包信息，因此标 tier=community 且不可直接安装（先埋点）。
const DefaultPluginTopicAPI = "https://api.github.com/search/repositories?q=topic:krss-plugin&per_page=50"

// 市场相关错误。
var (
	ErrPluginMarketUnavailable = errors.New("插件市场不可用")
	ErrPluginMarketNotFound    = errors.New("市场里没有这个插件")
	ErrPluginMarketNoPlatform  = errors.New("没有当前平台的安装包")
	ErrPluginMarketChecksum    = errors.New("插件包校验失败")
	// ErrPluginMarketNotInstallable 社区 / 第三方插件能看见但装不了（缺 registry.json / 平台包）。
	ErrPluginMarketNotInstallable = errors.New("该插件暂不支持一键安装")
)

// MarketPlatform 某个平台（<os>-<arch>）的插件包下载信息。
type MarketPlatform struct {
	URL       string            `json:"url"`
	SHA256    string            `json:"sha256"`
	Size      int64             `json:"size"`
	Signature *packageSignature `json:"signature,omitempty"`
}

// MarketItem registry.json 里的一个可安装插件，附带本机安装状态。
type MarketItem struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	Description string `json:"description"`
	Version     string `json:"version"` // 源里的最新版本
	Author      string `json:"author,omitempty"`
	Icon        string `json:"icon,omitempty"`
	Homepage    string `json:"homepage,omitempty"`   // 插件主页（仓库里的插件目录）
	ReadmeURL   string `json:"readmeUrl,omitempty"`  // 插件自身 README 的原始地址（详情弹窗按需拉取）
	Readme      string `json:"readme,omitempty"`     // README 原文（旧字段，兼容内联清单）
	ReadmeHTML  string `json:"readmeHtml,omitempty"` // README 渲染后的 HTML（旧字段，兼容内联清单）
	Tier        string `json:"tier"`
	Source      string `json:"source,omitempty"` // 来自哪个源（registry 地址）；只由宿主按来源填
	// Permissions / Hosts 只用于「安装确认」弹窗展示插件会申请什么能力、访问哪些主机；最终以插件包内 manifest 为准。
	Permissions      []string                  `json:"permissions,omitempty"`
	Hosts            []string                  `json:"hosts,omitempty"`
	Platforms        map[string]MarketPlatform `json:"platforms"`
	Installed        bool                      `json:"installed"`
	InstalledVersion string                    `json:"installedVersion,omitempty"`
	UpdateAvailable  bool                      `json:"updateAvailable"`
	// SDKVersion / MinHostVersion 兼容声明（registry 索引 + 包内 manifest 同源）：
	// 缺省 = 旧插件，不拦截；显式声明后安装/更新由 checkPluginCompat 校验。
	SDKVersion     string `json:"sdkVersion,omitempty"`
	MinHostVersion string `json:"minHostVersion,omitempty"`
}

// marketRegistry registry.json 顶层结构。
type marketRegistry struct {
	Version     int          `json:"version"`
	GeneratedAt string       `json:"generatedAt"`
	Plugins     []marketItem `json:"plugins"`
}

// marketItem 是 registry.json 单个插件的原始形态（不含本机状态）。
type marketItem struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	Description string `json:"description"`
	Version     string `json:"version"`
	Author      string `json:"author,omitempty"`
	Icon        string `json:"icon,omitempty"`
	Homepage    string `json:"homepage,omitempty"`
	ReadmeURL   string `json:"readmeUrl,omitempty"`
	Readme      string `json:"readme,omitempty"`
	Tier        string `json:"tier,omitempty"`
	// Permissions / Network 便于注册表在索引里预先声明能力与主机，供安装确认弹窗展示。
	Permissions []string                  `json:"permissions,omitempty"`
	Network     *marketNetwork            `json:"network,omitempty"`
	Platforms   map[string]MarketPlatform `json:"platforms"`
	// SDKVersion / MinHostVersion 兼容声明，供宿主在安装/更新前校验（缺省 = 旧插件，放行）。
	SDKVersion     string `json:"sdkVersion,omitempty"`
	MinHostVersion string `json:"minHostVersion,omitempty"`
}

// marketNetwork registry 索引里可选声明的网络段（只取 hosts）。
type marketNetwork struct {
	Hosts []string `json:"hosts,omitempty"`
}

// platformKey 当前平台键（与 build.sh 的命名一致：linux-amd64 / darwin-arm64 …）。
func platformKey() string {
	return runtime.GOOS + "-" + runtime.GOARCH
}

// FetchPluginMarket 拉取并解析 registry.json（纯函数式：不依赖 service 状态，便于单测）。
func FetchPluginMarket(ctx context.Context, client *http.Client, url string) ([]MarketItem, error) {
	// registry.json 每次发版都会被改写，但同一个 URL。中间代理/CDN 会缓存旧副本，
	// 导致「索引里的 sha256」和「实际下载到的包」对不上（装插件必失败）。强制每次回源。
	// 直连 GitHub 不通时按配置的镜像前缀重试（官方地址永远排第一）。
	resp, _, err := doWithGitHubMirrors(ctx, client, url, map[string]string{
		"Cache-Control": "no-cache",
		"Pragma":        "no-cache",
		"User-Agent":    "krss-plugin-market",
	})
	if err != nil {
		return nil, fmt.Errorf("%w: 拉取市场索引失败: %v", ErrPluginMarketUnavailable, err)
	}
	defer func() { _ = resp.Body.Close() }()
	raw, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	if err != nil {
		return nil, fmt.Errorf("%w: 读市场索引失败: %v", ErrPluginMarketUnavailable, err)
	}
	var reg marketRegistry
	if err := json.Unmarshal(raw, &reg); err != nil {
		return nil, fmt.Errorf("%w: 解析市场索引失败: %v", ErrPluginMarketUnavailable, err)
	}
	out := make([]MarketItem, 0, len(reg.Plugins))
	for _, it := range reg.Plugins {
		if strings.TrimSpace(it.ID) == "" {
			continue
		}
		// **绝不读 registry 自报的 tier**：来源决定档次，由 FetchPluginMarkets 按 URL 顺序赋值。
		// 这里单源取用时默认 official（它就是第一个源）。
		tier := "official"
		out = append(out, MarketItem{
			ID:             it.ID,
			Name:           it.Name,
			Description:    it.Description,
			Version:        it.Version,
			Author:         it.Author,
			Icon:           it.Icon,
			Homepage:       it.Homepage,
			ReadmeURL:      it.ReadmeURL,
			Readme:         it.Readme,
			ReadmeHTML:     renderReadme(it.Readme),
			Tier:           tier,
			Permissions:    it.Permissions,
			Hosts:          marketHosts(it),
			Platforms:      it.Platforms,
			SDKVersion:     it.SDKVersion,
			MinHostVersion: it.MinHostVersion,
		})
	}
	return out, nil
}

// marketHosts 取 registry 索引里声明的代抓主机（没有就空）。
func marketHosts(it marketItem) []string {
	if it.Network == nil {
		return nil
	}
	return plugin.NormalizeHosts(it.Network.Hosts)
}

// tierForSource 由安装来源反推档次（source 存 registry 地址或 builtin/official 标记）。
func (s *pluginService) tierForSource(source string) string {
	switch source {
	case "":
		return "local"
	case "builtin", "official":
		return source
	}
	if urls := s.marketRegistryURLs(); len(urls) > 0 && source == urls[0] {
		return "official"
	}
	return "thirdparty"
}

// FetchPluginMarkets 按顺序拉多个源并合并：同 id 以先出现者为准（顺序即优先级），
// tier 只由来源决定 —— 第一个源 = official，其余 = thirdparty（community 留给 topic 发现）。
// 单个源失败只记日志；全部失败才返回 ErrPluginMarketUnavailable。
func FetchPluginMarkets(ctx context.Context, client *http.Client, urls []string) ([]MarketItem, error) {
	if len(urls) == 0 {
		return nil, fmt.Errorf("%w: 没有配置任何市场源", ErrPluginMarketUnavailable)
	}
	out := make([]MarketItem, 0, 16)
	seen := make(map[string]bool, 16)
	var firstErr error
	ok := 0
	for idx, url := range urls {
		url = strings.TrimSpace(url)
		if url == "" {
			continue
		}
		items, err := FetchPluginMarket(ctx, client, url)
		if err != nil {
			if firstErr == nil {
				firstErr = err
			}
			if len(urls) > 1 {
				slog.Warn("plugin market: 某个源拉取失败，跳过", "url", url, "err", err)
			}
			continue
		}
		ok++
		tier := "thirdparty"
		if idx == 0 {
			tier = "official"
		}
		for _, it := range items {
			if seen[it.ID] {
				continue // 同 id 高优先级源已占了
			}
			seen[it.ID] = true
			it.Tier = tier
			it.Source = url
			out = append(out, it)
		}
	}
	if ok == 0 {
		return nil, firstErr
	}
	return out, nil
}

// downloadAndVerify 下载插件包并校验 sha256（纯函数：url/期望哈希/平台键 → 包字节）。
//
// requireChecksum=true 时索引里没有 sha256 直接判失败：官方包必须可校验，
// 否则 registry 被替换（或中间人改写）就等于「远程直接执行任意二进制」。
func downloadAndVerify(ctx context.Context, client *http.Client, platform MarketPlatform, requireChecksum bool) ([]byte, error) {
	if strings.TrimSpace(platform.URL) == "" {
		return nil, fmt.Errorf("%w: 该插件没有当前平台的包", ErrPluginMarketNoPlatform)
	}
	want := strings.ToLower(strings.TrimSpace(platform.SHA256))
	if want == "" && requireChecksum {
		return nil, fmt.Errorf("%w: 索引里没有 sha256，拒绝安装未校验的包", ErrPluginMarketChecksum)
	}
	// 官方地址在前，失败再按镜像前缀逐个重试；每个候选都要过 sha256（有的话）。
	var lastErr error
	for _, u := range githubURLCandidates(platform.URL) {
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, u, nil)
		if err != nil {
			lastErr = err
			continue
		}
		resp, err := client.Do(req)
		if err != nil {
			lastErr = fmt.Errorf("下载插件包失败: %v", err)
			continue
		}
		if resp.StatusCode != http.StatusOK {
			lastErr = fmt.Errorf("下载插件包返回 %d", resp.StatusCode)
			_ = resp.Body.Close()
			continue
		}
		raw, err := io.ReadAll(io.LimitReader(resp.Body, marketPlatformMaxBytes+1))
		_ = resp.Body.Close()
		if err != nil {
			lastErr = fmt.Errorf("读插件包失败: %v", err)
			continue
		}
		if int64(len(raw)) > marketPlatformMaxBytes {
			lastErr = fmt.Errorf("插件包超过 %d MB", marketPlatformMaxBytes>>20)
			continue
		}
		if want != "" {
			sum := sha256.Sum256(raw)
			if got := hex.EncodeToString(sum[:]); got != want {
				lastErr = fmt.Errorf("插件包 sha256 不匹配（期望 %s，实际 %s）", want, got)
				continue
			}
		}
		return raw, nil
	}
	if lastErr == nil {
		lastErr = fmt.Errorf("没有可用下载地址")
	}
	if strings.Contains(lastErr.Error(), "sha256") {
		return nil, fmt.Errorf("%w: %v", ErrPluginMarketChecksum, lastErr)
	}
	if strings.Contains(lastErr.Error(), "超过") {
		return nil, fmt.Errorf("%w: %v", ErrPluginPackageInvalid, lastErr)
	}
	return nil, fmt.Errorf("%w: %v", ErrPluginMarketUnavailable, lastErr)
}

// renderReadme 把 README 的 Markdown 转成 HTML。
//
// 为什么在后端转：前端没有 remark 生态的直接依赖，加一套要改 bun.lock（CI 用
// --frozen-lockfile）；后端 goldmark 是纯 Go，转换一次随 registry 缓存复用。
// 安全口径：goldmark 默认不解析内联 HTML（raw HTML 原样转义），README 里的
// <script> 之类不会变成标签；前端再过一遍 parseHtml 的 rehype-sanitize 双保险。
func renderReadme(src string) string {
	if strings.TrimSpace(src) == "" {
		return ""
	}
	var buf bytes.Buffer
	if err := goldmark.Convert([]byte(src), &buf); err != nil {
		return ""
	}
	return buf.String()
}

// ErrPluginReadmeUnavailable README 拉取失败（网络/404/不是允许的主机）。
var ErrPluginReadmeUnavailable = errors.New("插件说明暂时读不到")

// readmeExtraHosts 额外允许的 README 主机（自建镜像用，逗号分隔）。
// 默认只允许 GitHub raw；镜像走 http 时需要显式配置并自行承担信任。
func readmeExtraHosts() map[string]bool {
	raw := strings.TrimSpace(os.Getenv("KRSS_PLUGIN_README_HOSTS"))
	if raw == "" {
		return nil
	}
	out := map[string]bool{}
	for _, h := range strings.Split(raw, ",") {
		if h = strings.ToLower(strings.TrimSpace(h)); h != "" {
			out[h] = true
		}
	}
	return out
}

// readmeHostAllowed 默认只放行 https://raw.githubusercontent.com；显式配置的镜像主机
// 同时允许 https 与 http（内网镜像常见纯 http）。
func readmeHostAllowed(u *url.URL) bool {
	host := strings.ToLower(u.Host)
	if strings.EqualFold(host, "raw.githubusercontent.com") && u.Scheme == "https" {
		return true
	}
	if readmeExtraHosts()[host] && (u.Scheme == "https" || u.Scheme == "http") {
		return true
	}
	return false
}

// readmeCacheTTL README 内存缓存时长：README 更新不频繁，按 URL 缓存即可。
const readmeCacheTTL = 10 * time.Minute

// readmeMaxBytes 单个 README 上限，防止异常大文件占内存。
const readmeMaxBytes = 2 << 20

type readmeCacheEntry struct {
	html    string
	fetched time.Time
}

// readmeCache 进程内按 URL 缓存 README 渲染结果。
var readmeCache = struct {
	mu sync.Mutex
	m  map[string]readmeCacheEntry
}{m: map[string]readmeCacheEntry{}}

// FetchPluginReadme 按插件自身 README 的原始地址拉取 Markdown 并转成 HTML。
// 只允许 raw.githubusercontent.com：这里拉的是仓库文件，不是任意站点，避免变成通用代理。
func (s *pluginService) FetchPluginReadme(ctx context.Context, rawURL string) (string, error) {
	s.applyMirrorSettings(ctx)
	u, err := url.Parse(strings.TrimSpace(rawURL))
	if err != nil || !readmeHostAllowed(u) {
		return "", ErrPluginReadmeUnavailable
	}
	readmeCache.mu.Lock()
	if e, ok := readmeCache.m[u.String()]; ok && time.Since(e.fetched) < readmeCacheTTL {
		readmeCache.mu.Unlock()
		return e.html, nil
	}
	readmeCache.mu.Unlock()

	ctx, cancel := context.WithTimeout(ctx, 20*time.Second)
	defer cancel()
	resp, _, err := doWithGitHubMirrors(ctx, http.DefaultClient, u.String(), map[string]string{
		"User-Agent": "krss-plugin-market",
	})
	if err != nil {
		return "", fmt.Errorf("%w: %v", ErrPluginReadmeUnavailable, err)
	}
	defer func() { _ = resp.Body.Close() }()
	body, err := io.ReadAll(io.LimitReader(resp.Body, readmeMaxBytes+1))
	if err != nil || int64(len(body)) > readmeMaxBytes {
		return "", ErrPluginReadmeUnavailable
	}
	html := renderReadme(string(body))
	readmeCache.mu.Lock()
	readmeCache.m[u.String()] = readmeCacheEntry{html: html, fetched: time.Now()}
	readmeCache.mu.Unlock()
	return html, nil
}

// marketState 把 registry 条目与本机已装插件合并出安装/更新状态。
func marketState(items []MarketItem, installed []plugin.CatalogItem) []MarketItem {
	byID := make(map[string]plugin.CatalogItem, len(installed))
	for _, it := range installed {
		byID[it.ID] = it
	}
	for i := range items {
		if cur, ok := byID[items[i].ID]; ok {
			items[i].Installed = true
			items[i].InstalledVersion = cur.Version
			// 按点分段数值比较（与「检查更新」同一套）：纯字符串不等会把 1.10.0 与 1.9.0 也算成「可更新」，
			// 用户点下去反而降级。只有源里版本更新时才提示。
			items[i].UpdateAvailable = cur.Version != "" && items[i].Version != "" &&
				compareVersions(items[i].Version, cur.Version) > 0
		}
	}
	return items
}

// marketCacheFunc 为 pluginService 提供 registry 缓存（进程内，TTL 5 分钟）。
type marketCache struct {
	mu      sync.Mutex
	items   []MarketItem
	loaded  bool
	fetched time.Time
	// inflight 非 nil 表示已有人在拉：并发的冷启动请求等它，不各拉一遍。
	inflight chan struct{}
}

func (c *marketCache) get(fetch func() ([]MarketItem, error), ttl time.Duration) ([]MarketItem, error) {
	// 双检：命中缓存不抢锁。旧实现整段持锁跨网络 fetch，一个慢请求
	// （国内直连 GitHub 常见 20s 超时）会把同一时刻打开插件页的其他请求全堵在锁上。
	for {
		c.mu.Lock()
		if c.loaded && time.Since(c.fetched) < ttl {
			items := c.items
			c.mu.Unlock()
			return items, nil
		}
		if c.inflight == nil {
			break
		}
		// 已有人在拉：等它拉完再看缓存（它失败的话我们接着自己拉一次）。
		wait := c.inflight
		c.mu.Unlock()
		<-wait
	}
	done := make(chan struct{})
	c.inflight = done
	c.mu.Unlock()
	// 无论成功失败都关掉 done 并清空 inflight，等的人不会被永久挂住。
	defer func() {
		c.mu.Lock()
		c.inflight = nil
		c.mu.Unlock()
		close(done)
	}()

	items, err := fetch()
	if err != nil {
		return nil, err
	}
	c.mu.Lock()
	c.items = items
	c.loaded = true
	c.fetched = time.Now()
	c.mu.Unlock()
	return items, nil
}

// marketHTTPClient 市场请求用的出网客户端：显式注入 > 统一出网工厂（跟随全局/智能代理）> 直连。
// 官方包在 GitHub Release，国内直连经常超时，必须复用用户已配置的代理。
func (s *pluginService) marketHTTPClient(ctx context.Context, timeout time.Duration) *http.Client {
	if s.marketClient != nil {
		return s.marketClient
	}
	if s.netClientFactory != nil {
		return s.netClientFactory.NewHTTPClient(ctx, timeout)
	}
	return &http.Client{Timeout: timeout}
}

// marketRegistryURLs 解析最终使用的 registry 地址列表（显式配置 > 环境变量 > 默认）。
// KRSS_PLUGIN_MARKET_URL 支持逗号分隔多源，顺序即优先级。
func (s *pluginService) marketRegistryURLs() []string {
	raw := s.marketURL
	if strings.TrimSpace(raw) == "" {
		raw = os.Getenv("KRSS_PLUGIN_MARKET_URL")
	}
	return splitMarketURLs(raw)
}

// splitMarketURLs 逗号分隔拆源：去空白、丢空项；全空 ⇒ 默认官方源。
func splitMarketURLs(raw string) []string {
	parts := strings.Split(raw, ",")
	out := make([]string, 0, len(parts))
	for _, p := range parts {
		if p = strings.TrimSpace(p); p != "" {
			out = append(out, p)
		}
	}
	if len(out) == 0 {
		return []string{DefaultPluginMarketURL}
	}
	return out
}

// topicSearchResult 是 GitHub 搜索仓库接口的裁剪形态。
type topicSearchResult struct {
	Items []struct {
		FullName        string `json:"full_name"`
		Name            string `json:"name"`
		Description     string `json:"description"`
		HTMLURL         string `json:"html_url"`
		StargazersCount int    `json:"stargazers_count"`
	} `json:"items"`
}

// FetchCommunityPlugins 从 GitHub topic（默认 krss-plugin）发现社区插件（P5 埋点用）。
// 只取仓库元信息，标记 tier=community、Platforms 为空——真正的安装包分发由各自作者提供，
// 本期不做自动安装，避免信任未校验的第三方二进制。
func FetchCommunityPlugins(ctx context.Context, client *http.Client, url string) ([]MarketItem, error) {
	return fetchCommunityPlugins(ctx, client, url, "")
}

// fetchCommunityPlugins 同 FetchCommunityPlugins，可带 GitHub token（提高速率上限 / 私有 topic）。
func fetchCommunityPlugins(ctx context.Context, client *http.Client, url, token string) ([]MarketItem, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Accept", "application/vnd.github+json")
	req.Header.Set("User-Agent", "krss-plugin-market")
	if token = strings.TrimSpace(token); token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	resp, err := client.Do(req)
	if err != nil {
		return nil, fmt.Errorf("%w: 社区发现失败: %v", ErrPluginMarketUnavailable, err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("%w: 社区发现返回 %d", ErrPluginMarketUnavailable, resp.StatusCode)
	}
	var parsed topicSearchResult
	if err := json.NewDecoder(io.LimitReader(resp.Body, 4<<20)).Decode(&parsed); err != nil {
		return nil, fmt.Errorf("%w: 解析社区结果失败: %v", ErrPluginMarketUnavailable, err)
	}
	out := make([]MarketItem, 0, len(parsed.Items))
	for _, it := range parsed.Items {
		if strings.TrimSpace(it.FullName) == "" {
			continue
		}
		out = append(out, MarketItem{
			ID:          it.FullName,
			Name:        it.Name,
			Description: it.Description,
			Tier:        "community",
			Platforms:   map[string]MarketPlatform{},
		})
	}
	return out, nil
}

// topicAPIURL 解析 GitHub topic 发现接口（显式配置 > 环境变量 > 设置 market.github_topic > 默认 krss-plugin）。
// 默认开启；设置成 "off" 关闭。返回空串 = 关闭。
func (s *pluginService) topicAPIURL(ctx context.Context) string {
	if s.topicURL == "off" {
		return ""
	}
	if s.topicURL != "" {
		return s.topicURL
	}
	if env := strings.TrimSpace(os.Getenv("KRSS_PLUGIN_TOPIC_URL")); env != "" {
		if env == "off" {
			return ""
		}
		return env
	}
	if s.settings != nil {
		if st, err := s.settings.Get(ctx, "market.github_topic"); err == nil && st != nil {
			topic := strings.TrimSpace(st.Value)
			if strings.EqualFold(topic, "off") {
				return ""
			}
			if topic != "" {
				return "https://api.github.com/search/repositories?q=topic:" + url.QueryEscape(topic) + "&per_page=50"
			}
		}
	}
	return DefaultPluginTopicAPI
}

// githubToken 读设置里的 GitHub token（可选，只用于提高 topic 搜索速率上限）。
func (s *pluginService) githubToken(ctx context.Context) string {
	if s.settings == nil {
		return ""
	}
	if st, err := s.settings.Get(ctx, "market.github_token"); err == nil && st != nil {
		return strings.TrimSpace(st.Value)
	}
	return ""
}

// Market 官方市场清单（含本机安装/更新状态），带 5 分钟缓存。
func (s *pluginService) Market(ctx context.Context) ([]MarketItem, error) {
	s.applyMirrorSettings(ctx)
	client := s.marketHTTPClient(ctx, 20*time.Second)
	urls := s.marketRegistryURLs()
	items, err := s.market.get(func() ([]MarketItem, error) {
		return FetchPluginMarkets(ctx, client, urls)
	}, marketCacheTTL)
	if err != nil {
		return nil, err
	}
	catalog, err := s.Catalog(ctx)
	if err != nil {
		return nil, err
	}
	// 复制一份，避免缓存切片被就地改写状态。
	out := make([]MarketItem, len(items))
	copy(out, items)
	return marketState(out, catalog), nil
}

// SearchMarket 在官方清单 + 社区（GitHub topic）里按关键字过滤（id/名称/描述）。
// 社区发现是**尽力而为**：失败只记日志，不影响官方结果（P5 先埋点）。
func (s *pluginService) SearchMarket(ctx context.Context, query string) ([]MarketItem, error) {
	s.applyMirrorSettings(ctx)
	items, err := s.Market(ctx)
	if err != nil {
		return nil, err
	}
	q := strings.ToLower(strings.TrimSpace(query))
	match := func(it MarketItem) bool {
		if q == "" {
			return true
		}
		hay := strings.ToLower(it.ID + " " + it.Name + " " + it.Description)
		return strings.Contains(hay, q)
	}
	out := make([]MarketItem, 0, len(items))
	for _, it := range items {
		if match(it) {
			out = append(out, it)
		}
	}
	if topicURL := s.topicAPIURL(ctx); topicURL != "" {
		client := s.marketHTTPClient(ctx, 20*time.Second)
		community, cerr := fetchCommunityPlugins(ctx, client, topicURL, s.githubToken(ctx))
		if cerr != nil {
			slog.Warn("plugin market: 社区发现失败，忽略", "err", cerr)
		} else {
			added := 0
			for _, c := range community {
				if match(c) {
					out = append(out, c)
					added++
				}
			}
			slog.Debug("plugin market: 社区发现", "total", len(community), "matched", added)
		}
	}
	return out, nil
}

// isCommunityPlugin 该 id 是否是 GitHub topic 发现出来的社区插件（不可一键安装）。
func (s *pluginService) isCommunityPlugin(ctx context.Context, id string) bool {
	topicURL := s.topicAPIURL(ctx)
	if topicURL == "" {
		return false
	}
	client := s.marketHTTPClient(ctx, 15*time.Second)
	items, err := fetchCommunityPlugins(ctx, client, topicURL, s.githubToken(ctx))
	if err != nil {
		return false
	}
	for _, it := range items {
		if it.ID == id {
			return true
		}
	}
	return false
}

// InstallFromMarket 从官方市场安装/更新一个插件：下载当前平台包 → 校验 sha256 → 落盘安装。
// 已安装时先 Archive 归档旧目录（留底作回滚余量）再装新包，实现「更新」。
func (s *pluginService) InstallFromMarket(ctx context.Context, id, version string) ([]plugin.CatalogItem, error) {
	s.applyMirrorSettings(ctx)
	items, err := s.Market(ctx)
	if err != nil {
		return nil, err
	}
	var target *MarketItem
	for i := range items {
		if items[i].ID == id {
			target = &items[i]
			break
		}
	}
	if target == nil {
		// 社区（GitHub topic）发现得到的条目只有仓库元信息，没有 registry.json / 平台包，
		// 不能一键安装；给一句明确原因，而不是「市场里没有」让人以为源挂了。
		if s.isCommunityPlugin(ctx, id) {
			return nil, fmt.Errorf("%w: 社区插件需作者提供 registry.json 与全平台安装包", ErrPluginMarketNotInstallable)
		}
		return nil, ErrPluginMarketNotFound
	}
	if version != "" && version != target.Version {
		return nil, fmt.Errorf("%w: 源里没有版本 %s（最新 %s）", ErrPluginMarketNotFound, version, target.Version)
	}
	// 兼容校验：SDK 版本 / 最低宿主版本不满足就拦下，不下载、不落盘，给出明确提示。
	if err := checkPluginCompat(target.SDKVersion, target.MinHostVersion); err != nil {
		return nil, err
	}
	// 降级策略：默认拒绝把已装插件降到更旧的版本（同版本重装允许）。更新链路上旧版本是回滚余量，
	// 显式回退旧版本留给卸载后重装；这里不提供「强制降级」口子，避免误操作把授权/设置链路带进旧版。
	if target.Installed && compareVersions(target.Version, target.InstalledVersion) < 0 {
		return nil, fmt.Errorf("%w: 已装 %s，源版本 %s", ErrPluginDowngradeBlocked, target.InstalledVersion, target.Version)
	}
	pf, ok := target.Platforms[platformKey()]
	if !ok {
		return nil, fmt.Errorf("%w: %s 没有 %s 平台的包", ErrPluginMarketNoPlatform, id, platformKey())
	}
	client := s.marketHTTPClient(ctx, 2*time.Minute)
	// SSRF 守卫（审查 F1 P2-4）：registry 里的包地址是远端输入，不能拿来抓回环 / 私网；
	// 显式注入 marketClient 的测试 / 私有源场景跳过；重定向逐跳复核。
	if s.marketClient == nil {
		if guardErr := network.CheckURLHost(ctx, pf.URL); guardErr != nil {
			return nil, fmt.Errorf("%w: 插件包地址被 SSRF 守卫拒绝: %v", ErrPluginMarketUnavailable, guardErr)
		}
		guarded := *client
		guarded.CheckRedirect = func(req *http.Request, via []*http.Request) error {
			if len(via) >= 10 {
				return errors.New("stopped after 10 redirects")
			}
			return network.CheckURLHost(req.Context(), req.URL.String())
		}
		client = &guarded
	}
	// 官方包必须带 sha256：索引被替换就等于「远程直接执行任意二进制」，不能因为字段缺了就放行。
	raw, err := downloadAndVerify(ctx, client, pf, target.Tier == "official" || target.Tier == "")
	if err != nil {
		return nil, err
	}
	// 签名校验在归档旧版本之前：验不过就直接返回，已装版本原样保留，不进安装/回滚流程。
	if err := s.verifyMarketPackage(ctx, pf, id, target.Version, raw); err != nil {
		return nil, err
	}
	// 已安装（更新场景）：只归档旧目录，不走 Uninstall。
	// Uninstall 会删 plugin_data 和 plugin.<id>.* 设置，更新一次用户数据就没了；
	// 归档只改名（插件自己的 settings.json 跟着目录进归档），装完再回灌。
	var archived string
	if target.Installed {
		if s.host == nil {
			return nil, fmt.Errorf("%w：这个部署没有启用外部插件宿主", ErrPluginPackageInvalid)
		}
		archived, err = s.host.Archive(id)
		if err != nil && !errors.Is(err, ErrPluginNotFound) {
			return nil, fmt.Errorf("更新前归档旧版本失败: %w", err)
		}
	}
	filename := fmt.Sprintf("%s-%s-%s.zip", id, target.Version, platformKey())
	// 包内 manifest.ID 必须与索引声明的 id 一致：否则点「bark」可能装成别的插件（并被启用）。
	catalog, err := s.installPackageAs(ctx, id, filename, bytes.NewReader(raw), int64(len(raw)))
	if err != nil {
		// 更新失败：把归档的旧目录挪回去，别让用户更新一次就没了插件。
		// 只有「我们这次的半成品确实落到了 plugins/<id>」才允许删那个目录——见 restoreArchived。
		s.restoreArchived(id, archived, errors.Is(err, errPackagePlaced))
		return nil, err
	}
	if archived != "" {
		restorePluginSettings(archived, filepath.Join(s.host.Dir(), id))
	}
	// 记安装来源（已安装页显示「官方 / 第三方」用）；写失败不影响安装。
	if target.Source != "" && s.settings != nil {
		if serr := s.settings.Set(ctx, "plugin."+id+".source", target.Source); serr != nil {
			slog.Warn("plugin market: 记录安装来源失败", "plugin", id, "err", serr)
		}
	}
	// 启用策略（迁移 52）：
	//   - 新装：保持停用，用户点「启用」时走权限确认弹窗（确认后全量授权再启用）；
	//   - 更新：保留已有授权行与设置；声明未变（不需要再确认）时沿用原行为自动启用；
	//     新增了声明权限则不自动启用，留给前端按 grants.consentRequired 弹确认。
	// 启用失败（比如宿主起不来）不算安装失败——包已经落地，返回清单让界面显示「已停用」。
	switch {
	case !target.Installed:
		// 新装保持停用，不写任何隐式授权行。
	case s.grants == nil:
		// 没接授权仓储的旧路径：沿用原行为自动启用。
		if enabled, eerr := s.SetEnabled(ctx, id, true); eerr == nil {
			catalog = enabled
		} else {
			slog.Warn("plugin market: 安装成功但启用失败", "plugin", id, "err", eerr)
		}
	default:
		grants, gerr := s.PluginGrants(ctx, id)
		switch {
		case gerr != nil:
			slog.Warn("plugin market: 读取授权失败，保持停用", "plugin", id, "err", gerr)
		case !grants.ConsentRequired:
			if enabled, eerr := s.SetEnabled(ctx, id, true); eerr == nil {
				catalog = enabled
			} else {
				slog.Warn("plugin market: 更新成功但启用失败", "plugin", id, "err", eerr)
			}
		}
		// ConsentRequired=true：声明新增了权限，保持停用，前端弹确认。
	}
	// 新版本已落位：清掉这个插件自己的旧归档，只留最近 1 份（本次更新刚归档的那份）作回滚余量。
	// 否则反复更新会在 plugins/ 下越攒越多完整旧目录（scanLocked 会跳过它们，功能无碍但一直占盘）。
	if archived != "" {
		if cerr := s.host.CleanupArchives(id, 1); cerr != nil {
			slog.Warn("plugin market: 清理旧版本归档失败", "plugin", id, "err", cerr)
		}
	}
	return catalog, nil
}

// LegacyBuiltinIDs 曾经内置、现已迁到官方插件市场的插件 id。
//
// 唯一用途：MigrateLegacyExternal 用它把「旧内置 id」对应到市场条目并补装/迁设置，
// 即「旧 id → 新 id 的迁移映射」。**不得**拿它做运行时功能分支（判断某插件该怎么走）。
var LegacyBuiltinIDs = []string{
	"bark", "rsshub", "bilicomments", "youtubecomments",
	"zhihucomments", "githubavatar", "wechatread",
}

// legacyMigrationStateKey 迁移进度标记（存 settings 表）：值是上一次尝试的 UTC 时间。
// 离线实例补装必然失败，没有这个标记就会每次启动都去 GitHub 重试一遍。
const legacyMigrationStateKey = "plugin.legacy_migration.last_attempt"

// legacyMigrationPendingPrefix 单个旧内置插件的「迁移未完成」标记（存 settings 表）。
// InstallPackage 落盘时会把 plugins 行按停用 Upsert；若安装成功但后续落授权/播种/启用
// 任一步失败，单看 plugins.enabled 已分不清「迁移中断」与「用户主动停用」——这个标记
// 让下一次 MigrateLegacyExternal 只对真正迁移中断的插件续做收尾（不重新下载安装）。
const legacyMigrationPendingPrefix = "plugin.legacy_migration.pending."

// legacyMigrationBackoff 两次补装尝试的最小间隔。
const legacyMigrationBackoff = 30 * time.Minute

// legacyMigrationGrantedBy 自动迁移写入的 granted_by 留痕。
const legacyMigrationGrantedBy = "legacy-migration"

// MigrateLegacyExternal 升级迁移：旧内置插件已不再随程序编译，原来启用的插件
// 在后台从官方市场补装成外部插件，并把旧 DB 里的 plugin.<id>.* 设置播种进新插件。
// 没有待迁插件时直接返回（不出网）；失败只记日志并退避，离线环境不阻塞启动。
func (s *pluginService) MigrateLegacyExternal(ctx context.Context) {
	if s.plugins == nil {
		return
	}
	states, err := s.plugins.List(ctx)
	if err != nil {
		slog.Warn("legacy plugin migration: 读取插件启停失败", "err", err)
		return
	}
	legacy := make(map[string]bool, len(LegacyBuiltinIDs))
	for _, id := range LegacyBuiltinIDs {
		legacy[id] = true
	}
	installed := make(map[string]bool)
	if items, err := s.Catalog(ctx); err == nil {
		for _, it := range items {
			installed[it.ID] = true
		}
	}
	pending := make([]string, 0, len(states))
	for _, st := range states {
		if !legacy[st.ID] {
			continue
		}
		// 中断后续做：标记优先于 plugins.enabled（安装会把启停行翻成 false）。
		if s.legacyPluginMigrationPending(ctx, st.ID) {
			pending = append(pending, st.ID)
			continue
		}
		// 只有「旧内置且原来启用、现在还没装成外部插件」才需要迁移；原来停用的不补装。
		if !st.Enabled || installed[st.ID] {
			continue
		}
		pending = append(pending, st.ID)
	}
	if len(pending) == 0 {
		return
	}
	if !s.legacyMigrationAllowed(ctx) {
		return
	}
	enabledByID := make(map[string]bool, len(states))
	for _, st := range states {
		enabledByID[st.ID] = st.Enabled
	}
	for _, id := range pending {
		if err := s.migrateLegacyPlugin(ctx, id, installed[id], enabledByID[id]); err != nil {
			slog.Warn("legacy plugin migration: 迁移未完成，稍后重试", "plugin", id, "err", err)
			continue
		}
		slog.Info("legacy plugin migration: 已迁为外部插件", "plugin", id)
	}
}

// migrateLegacyPlugin 收口一个旧内置插件的迁移：补装（未装时）→ 自动落授权与同意快照
// → 播种旧 DB 设置 → 启用。只由 MigrateLegacyExternal 对旧内置迁移调用，不改变普通
// 「用户从市场新装」保持停用并走确认的语义。
//
// 幂等/重试：开始前写 pending 标记；安装成功会把 plugins.enabled 按 false 重写，若后续
// 任一步失败，标记仍在，下一次调用会跳过下载安装、只续做收尾。全部成功后清掉标记。
func (s *pluginService) migrateLegacyPlugin(ctx context.Context, id string, installed, wasEnabled bool) error {
	s.setLegacyPluginMigrationPending(ctx, id)
	if !installed {
		if _, err := s.InstallFromMarket(ctx, id, ""); err != nil {
			return fmt.Errorf("补装失败: %w", err)
		}
	}
	skippedRevoked, err := s.grantLegacyMigration(ctx, id)
	if err != nil {
		return fmt.Errorf("落授权失败: %w", err)
	}
	// 先播种再启用：避免插件带着空设置启动做注册/首拉等副作用；此时进程未起，直接写 settings.json。
	s.seedLegacyPluginSettings(ctx, id)
	if skippedRevoked {
		// 用户手工撤销过声明里的授权：尊重撤销，不把迁移带来的授权重新盖回，也不自动启用；
		// 清 pending 结束迁移，后续由用户自行决定是否重新授权 / 开启。
		s.clearLegacyPluginMigrationPending(ctx, id)
		return nil
	}
	// 若中断重试时插件已经启用，不必重复启；其余情况（新补装 / 上次启用失败）走正规启用。
	if !installed || !wasEnabled {
		if _, err := s.SetEnabled(ctx, id, true); err != nil {
			return fmt.Errorf("启用失败: %w", err)
		}
	}
	s.clearLegacyPluginMigrationPending(ctx, id)
	return nil
}

// legacyPluginMigrationPending 该插件是否有未完成的迁移收尾标记。
func (s *pluginService) legacyPluginMigrationPending(ctx context.Context, id string) bool {
	if s.settings == nil {
		return false
	}
	st, err := s.settings.Get(ctx, legacyMigrationPendingPrefix+id)
	return err == nil && st != nil && strings.TrimSpace(st.Value) != ""
}

func (s *pluginService) setLegacyPluginMigrationPending(ctx context.Context, id string) {
	if s.settings == nil {
		return
	}
	if err := s.settings.Set(ctx, legacyMigrationPendingPrefix+id, "1"); err != nil {
		slog.Warn("legacy plugin migration: 记录待续做标记失败", "plugin", id, "err", err)
	}
}

func (s *pluginService) clearLegacyPluginMigrationPending(ctx context.Context, id string) {
	if s.settings == nil {
		return
	}
	if err := s.settings.Delete(ctx, legacyMigrationPendingPrefix+id); err != nil {
		slog.Warn("legacy plugin migration: 清理待续做标记失败", "plugin", id, "err", err)
	}
}

// grantLegacyMigration 按插件当前 manifest 声明自动落授权 + 同意快照（正规 plugin_grants 表，
// source=migration，granted_by=legacy-migration）。仅用于旧内置插件迁移：它们升级前以「内置=已信任」运行，旧版本
// InstallFromMarket 原本会自动启用；迁移 52 后新装默认停用且无授权，不补这一步就会出现
// 「升级后原来启用的插件变停用、启用还要再确认」的回归。
//
// 走声明裁剪：只授予 manifest 声明且宿主认识的能力词 / 域名 / 替换设施；未知词不授予。
//
// 返回 skippedRevoked=true 表示当前声明里有被用户手工撤销的项：只补未撤销的缺失授权，
// 保留用户已有授权（不 Sync 删除），调用方应尊重撤销、不自动启用。
func (s *pluginService) grantLegacyMigration(ctx context.Context, id string) (bool, error) {
	if s.grants == nil {
		return false, nil
	}
	declared, _, declaredHosts, declaredReplaces, _, builtin, ok := s.declaredPluginGrants(ctx, id)
	if !ok {
		return false, fmt.Errorf("读取插件声明失败")
	}
	if builtin {
		return false, nil
	}
	revoked := s.loadGrantRevocations(ctx, id)
	skippedRevoked := false
	now := time.Now().UTC().Format(time.RFC3339)
	desired := make([]repository.PluginGrant, 0, len(declared)+len(declaredHosts)+len(declaredReplaces))
	add := func(kind, value string) {
		if revoked[grantKey(kind, value)] {
			skippedRevoked = true
			return
		}
		desired = append(desired, repository.PluginGrant{
			PluginID: id, Kind: kind, Value: value,
			Source: repository.PluginGrantSourceMigration, GrantedAt: now, GrantedBy: legacyMigrationGrantedBy,
		})
	}
	for _, perm := range declared {
		add(repository.PluginGrantKindCapability, perm)
	}
	for _, host := range declaredHosts {
		add(repository.PluginGrantKindHost, host)
	}
	for _, repl := range declaredReplaces {
		add(repository.PluginGrantKindReplace, repl)
	}
	existing, err := s.grants.List(ctx, id)
	if err != nil {
		return false, err
	}
	// 合并：保留已有授权行（用户授权 / 历史迁移），只补缺失项；不再整表 Sync 覆盖。
	merged := make([]repository.PluginGrant, 0, len(existing)+len(desired))
	seen := make(map[string]bool, len(existing)+len(desired))
	for _, row := range existing {
		key := grantKey(row.Kind, row.Value)
		if seen[key] {
			continue
		}
		seen[key] = true
		merged = append(merged, row)
	}
	for _, row := range desired {
		key := grantKey(row.Kind, row.Value)
		if seen[key] {
			continue
		}
		seen[key] = true
		merged = append(merged, row)
	}
	if err := s.grants.Sync(ctx, id, merged); err != nil {
		return false, err
	}
	if err := s.grants.SetConsent(ctx, id, consentSnapshotJSON(declared, declaredHosts, declaredReplaces)); err != nil {
		return false, err
	}
	return skippedRevoked, nil
}

// legacyMigrationAllowed 退避判定：距上次尝试不到 legacyMigrationBackoff 就直接跳过（**不**写时间戳，
// 否则退避窗口会被每次启动的判定自己续期，永远等不到重试）；只有真正放行时才记下本次尝试时间。
func (s *pluginService) legacyMigrationAllowed(ctx context.Context) bool {
	now := time.Now().UTC()
	if s.settings != nil {
		if st, err := s.settings.Get(ctx, legacyMigrationStateKey); err == nil && st != nil {
			if last, perr := time.Parse(time.RFC3339, st.Value); perr == nil && now.Sub(last) < legacyMigrationBackoff {
				return false
			}
		}
		if err := s.settings.Set(ctx, legacyMigrationStateKey, now.Format(time.RFC3339)); err != nil {
			slog.Warn("legacy plugin migration: 记录尝试时间失败", "err", err)
		}
	}
	return true
}

// seedLegacyPluginSettings 把 DB 里旧的 plugin.<id>.<key> 值播种进外部插件设置（裸键）。
//
// 内置插件时代设置存在 settings 表，外部插件存在插件目录的 settings.json，两轨互不相通；
// 不播种的话，升级用户填过的 Bark 地址 / RSSHub 实例 / ACCESS_KEY 会变成死键（界面显示空、功能失效）。
// 已存在于插件设置里的键不覆盖：用户在新插件里改过的值优先。
//
// 竞态：插件进程启动后用自己的 fileSettings（进程内锁）读写同一个 settings.json，宿主直接改文件
// 与它之间没有共享锁，极端时序会丢一边的写入。迁移发生在 InstallFromMarket 之后，此时插件通常
// 已被启用并在跑，所以优先走进程写（host.GetSettings → 合并 → host.PutSettings，整体替换在进程
// 自己的锁内完成，进程是唯一写入方）；只有进程没起来时才退回直接写文件。
// 取舍：不加 flock、不引新依赖——进程在跑时以进程为准最省事，也天然把「进程已有的新值」合并进来；
// 万一 PutSettings 失败再退回文件写，至少不丢迁移数据。宁保守也不覆盖插件已有的新值。
func (s *pluginService) seedLegacyPluginSettings(ctx context.Context, id string) {
	if s.settings == nil || s.host == nil {
		return
	}
	rows, err := s.settings.GetByPrefix(ctx, settingsPrefix(id))
	if err != nil || len(rows) == 0 {
		return
	}
	prefix := settingsPrefix(id)
	legacyValues := make(map[string]string, len(rows))
	for _, row := range rows {
		key := strings.TrimPrefix(row.Key, prefix)
		if key == "" || key == row.Key || row.Value == "" {
			continue
		}
		legacyValues[key] = row.Value
	}
	if len(legacyValues) == 0 {
		return
	}
	// 进程在跑：走进程写，避免和它的 fileSettings 抢同一个文件。
	if _, running := s.host.State(id); running {
		if s.mergeLegacySettingsViaHost(ctx, id, legacyValues) {
			return
		}
		// PutSettings 失败（进程可能刚好崩了）就退回直接写文件兜底。
	}
	// 进程没起来（离线、缺依赖、刚崩）：直接写插件读的那份文件，插件下次启动会读到。
	dir := filepath.Join(s.host.Dir(), id)
	path := filepath.Join(dir, "settings.json")
	current := readSettingsFile(path)
	merged := make(map[string]string, len(current)+len(legacyValues))
	for key, value := range legacyValues {
		merged[key] = value
	}
	for key, value := range current {
		merged[key] = value
	}
	if len(merged) == len(current) {
		return
	}
	if err := os.MkdirAll(dir, 0o755); err != nil {
		slog.Warn("legacy plugin migration: 创建插件目录失败，设置未迁移", "plugin", id, "err", err)
		return
	}
	if err := writeSettingsFile(path, merged); err != nil {
		slog.Warn("legacy plugin migration: 设置迁移失败", "plugin", id, "err", err)
		return
	}
	// 写文件期间插件可能刚起来：再确认一次，起来了就走进程合并，防止它用自己的内存旧值覆盖刚写的。
	if _, running := s.host.State(id); running {
		_ = s.mergeLegacySettingsViaHost(ctx, id, legacyValues)
	}
	slog.Info("legacy plugin migration: 旧设置已迁到插件", "plugin", id, "keys", len(legacyValues))
}

// mergeLegacySettingsViaHost 让运行中的插件进程来落盘：读现有值，把旧 DB 值垫在下面
// （插件已有新值优先、不覆盖），再整体写回。返回 false 表示进程不可用或写失败，调用方退回文件写。
func (s *pluginService) mergeLegacySettingsViaHost(ctx context.Context, id string, legacy map[string]string) bool {
	cur, err := s.host.GetSettings(ctx, id)
	if err != nil {
		slog.Warn("legacy plugin migration: 读进程设置失败，改用文件写", "plugin", id, "err", err)
		return false
	}
	merged := make(map[string]string, len(cur)+len(legacy))
	for key, value := range legacy {
		merged[key] = value
	}
	for key, value := range cur {
		merged[key] = value
	}
	// 没有新增键（旧值都已在、且进程值优先）就不必打扰插件进程。
	if len(merged) == len(cur) {
		return true
	}
	if _, err := s.host.PutSettings(ctx, id, merged); err != nil {
		slog.Warn("legacy plugin migration: 经进程写设置失败，改用文件写", "plugin", id, "err", err)
		return false
	}
	slog.Info("legacy plugin migration: 旧设置已经进程迁到插件", "plugin", id, "keys", len(legacy))
	return true
}

// restoreArchived 安装/更新失败时的补偿：清掉半成品目录，再把归档的旧版本挪回原名，
// 尽量别让用户「更新一次插件就没了」。
//
// 失败可能发生在新目录已经落位之后（InstallPackage 内部 rename 成功、随后 Upsert/syncLocked
// 报错，或 installPackageAs 判 id 不符时清理不彻底）：此刻 plugins/<id> 已被半成品占用，
// 直接 rename 归档会因目标存在而静默跳过，结果新旧两头空——用户旧插件没了、新插件也残缺。
// 所以先把占位的目标目录删掉（半成品本来就该丢，留着只是垃圾），再还原归档。
//
// placed 必须为真才删：只有 placed=true 才证明 plugins/<id> 是我们这一次刚 rename 进去的半成品。
// 若在 rename 之前就失败（最典型的是 ErrPluginPackageExists：目录是上一次异常安装/手工留下的，
// Catalog 里看不到它），此时那个目录不是本次产物，删掉就是无归档、无备份的静默数据丢失。
func (s *pluginService) restoreArchived(id, archived string, placed bool) {
	if s.host == nil {
		return
	}
	target := filepath.Join(s.host.Dir(), id)
	if placed {
		if _, err := os.Stat(target); err == nil {
			if err := os.RemoveAll(target); err != nil {
				slog.Error("plugin market: 安装失败回滚时删不掉半成品目录，归档未还原，请手工恢复",
					"plugin", id, "target", target, "archive", archived, "err", err)
				return
			}
		}
	}
	if archived == "" {
		return
	}
	if err := os.Rename(archived, target); err != nil {
		slog.Error("plugin market: 更新失败且回滚旧版本失败，归档未还原，请手工恢复",
			"plugin", id, "target", target, "archive", archived, "err", err)
		return
	}
	// 归档目录是旧插件目录整体改名而来，里面的 settings.json（用户旧值）随 rename 原样成了
	// 目标目录的设置——回灌已由 rename 完成，无需再合并。
}

// restorePluginSettings 把归档目录里的 settings.json 合并进新装目录（旧值优先，新包自带的键保留）。
// 必须在插件进程起来之前做完：插件启动时就会读这个文件。
func restorePluginSettings(archivedDir, targetDir string) {
	old := readSettingsFile(filepath.Join(archivedDir, "settings.json"))
	if len(old) == 0 {
		return
	}
	path := filepath.Join(targetDir, "settings.json")
	merged := readSettingsFile(path)
	for key, value := range old {
		merged[key] = value
	}
	if err := writeSettingsFile(path, merged); err != nil {
		slog.Warn("plugin market: 回灌插件设置失败", "dir", targetDir, "err", err)
	}
}

// readSettingsFile 读插件目录的 settings.json（不存在 / 坏 JSON 都回空 map，不报错）。
func readSettingsFile(path string) map[string]string {
	out := map[string]string{}
	raw, err := os.ReadFile(path)
	if err != nil {
		return out
	}
	if err := json.Unmarshal(raw, &out); err != nil {
		return map[string]string{}
	}
	return out
}

// writeSettingsFile 原子写 settings.json（tmp + rename）：插件随时可能在读，写一半会被读成坏 JSON。
func writeSettingsFile(path string, values map[string]string) error {
	if values == nil {
		values = map[string]string{}
	}
	raw, err := json.MarshalIndent(values, "", "  ")
	if err != nil {
		return err
	}
	tmp, err := os.CreateTemp(filepath.Dir(path), ".settings-*.json")
	if err != nil {
		return err
	}
	tmpName := tmp.Name()
	if _, err := tmp.Write(raw); err != nil {
		_ = tmp.Close()
		_ = os.Remove(tmpName)
		return err
	}
	if err := tmp.Close(); err != nil {
		_ = os.Remove(tmpName)
		return err
	}
	if err := os.Chmod(tmpName, 0o600); err != nil {
		_ = os.Remove(tmpName)
		return err
	}
	if err := os.Rename(tmpName, path); err != nil {
		_ = os.Remove(tmpName)
		return err
	}
	return nil
}

// marketMirrorsKey 设置页里的 GitHub 镜像配置：空/"off" 表示关闭，否则逗号分隔前缀。
// 没这个键 = 没配过，用内置默认（gh-proxy.com）或环境变量。
const marketMirrorsKey = "market.mirrors"

// MirrorSettings 返回当前镜像开关与生效前缀（未配置时返回内置默认）。
func (s *pluginService) MirrorSettings(ctx context.Context) (bool, []string, error) {
	if s.settings == nil {
		return len(githubMirrorPrefixes()) > 0, githubMirrorPrefixes(), nil
	}
	st, err := s.settings.Get(ctx, marketMirrorsKey)
	if err != nil {
		return false, nil, err
	}
	if st == nil || strings.TrimSpace(st.Value) == "" {
		p := githubMirrorPrefixes()
		return len(p) > 0, p, nil
	}
	v := strings.TrimSpace(st.Value)
	if strings.EqualFold(v, "off") {
		return false, nil, nil
	}
	var out []string
	for _, p := range strings.Split(v, ",") {
		if p = strings.TrimRight(strings.TrimSpace(p), "/"); p != "" {
			out = append(out, p)
		}
	}
	return len(out) > 0, out, nil
}

// PutMirrorSettings 保存镜像开关与前缀；关闭时写 "off"（不能写空，空等于没配过会回退默认）。
func (s *pluginService) PutMirrorSettings(ctx context.Context, enabled bool, prefixes []string) error {
	clean := make([]string, 0, len(prefixes))
	for _, p := range prefixes {
		if p = strings.TrimRight(strings.TrimSpace(p), "/"); p != "" {
			clean = append(clean, p)
		}
	}
	// 打开但没填前缀：回退内置默认，而不是写成 off（否则开关会自己弹回去）。
	if enabled && len(clean) == 0 {
		clean = append(clean, defaultGitHubMirrors...)
	}
	value := "off"
	if enabled && len(clean) > 0 {
		value = strings.Join(clean, ",")
	}
	// 生效值：关闭 → 空切片（阻止默认）；开启 → clean。
	if enabled && len(clean) > 0 {
		setRuntimeMirrorPrefixes(clean)
	} else {
		setRuntimeMirrorPrefixes([]string{})
	}
	if s.settings == nil {
		return nil
	}
	return s.settings.Set(ctx, marketMirrorsKey, value)
}

// applyMirrorSettings 把设置页的镜像配置加载到运行期（nil = 未配置，走 env/默认）。
func (s *pluginService) applyMirrorSettings(ctx context.Context) {
	if s.settings == nil {
		return
	}
	st, err := s.settings.Get(ctx, marketMirrorsKey)
	if err != nil || st == nil || strings.TrimSpace(st.Value) == "" {
		setRuntimeMirrorPrefixes(nil)
		return
	}
	v := strings.TrimSpace(st.Value)
	if strings.EqualFold(v, "off") {
		setRuntimeMirrorPrefixes([]string{})
		return
	}
	var out []string
	for _, p := range strings.Split(v, ",") {
		if p = strings.TrimRight(strings.TrimSpace(p), "/"); p != "" {
			out = append(out, p)
		}
	}
	setRuntimeMirrorPrefixes(out)
}
