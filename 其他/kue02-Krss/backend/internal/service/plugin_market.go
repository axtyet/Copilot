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
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"

	"github.com/yuin/goldmark"
	"github.com/yuin/goldmark/extension"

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

// marketRefreshFailCooldown 市场清单后台刷新失败后的重试冷却：失败后不是再等一个完整的 5 分钟 TTL，
// 而是 30 秒后允许再试一次（与审核清单失败短 TTL 同口径；成员 registry 失败刷新用 memberRegistryFailTTL）。
const marketRefreshFailCooldown = 30 * time.Second

// marketWaitRefreshTimeout 安装/更新定位等待后台刷新的上限：后台刷新含 topic 多仓探测，
// 最坏可达数十秒；负向查找（目标不存在）最多等这么久就按旧清单返回，不拖到反代超时。
const marketWaitRefreshTimeout = 25 * time.Second

// DefaultPluginTopicAPI 用 GitHub topic 发现社区插件仓。命中仓库后读取其默认分支根目录的
// registry.json（格式同官方仓），合并进市场清单，来源标 tier=community，可像官方插件一样安装/更新。
const DefaultPluginTopicAPI = "https://api.github.com/search/repositories?q=topic:krss-plugin&per_page=50"

// defaultGitHubRawBase 社区 topic 仓原始文件的根地址（registry.json / README）。
const defaultGitHubRawBase = "https://raw.githubusercontent.com"

// 来源 tier 取值（由宿主按来源赋值，插件自报无效）：
//   - official：第一个 registry 源（官方仓）；
//   - community：其余配置的额外 registry 源、GitHub topic 发现的社区仓；
//   - local：本机上传 / 手工安装；
//   - builtin：编译进二进制的内置插件。
const (
	tierOfficial  = "official"
	tierCommunity = "community"
	tierLocal     = "local"
	tierBuiltin   = "builtin"
)

// normalizeTier 归一化来源 tier：旧版本持久化 / 旧数据里的 thirdparty 统一映射为 community。
func normalizeTier(v string) string {
	switch strings.ToLower(strings.TrimSpace(v)) {
	case "", tierLocal:
		return tierLocal
	case tierOfficial:
		return tierOfficial
	case tierCommunity, "thirdparty": // thirdparty 为旧口径，升级后归一为 community
		return tierCommunity
	case tierBuiltin:
		return tierBuiltin
	}
	return strings.TrimSpace(v)
}

// isOfficialTier 判定是否走官方严格路径（校验 / 签名门禁按官方口径）：显式 official，
// 或空 / 未标注 tier（按基线保守语义归官方严格，不当非官方豁免）。
func isOfficialTier(tier string) bool {
	tier = strings.TrimSpace(tier)
	if tier == "" {
		return true
	}
	return normalizeTier(tier) == tierOfficial
}

// isSignatureExemptTier 判定是否豁免宿主内置官方公钥签名：仅 community / local / builtin；
// 空 tier 与官方源不豁免（走官方严格路径）。
func isSignatureExemptTier(tier string) bool {
	tier = strings.TrimSpace(tier)
	if tier == "" {
		return false
	}
	switch normalizeTier(tier) {
	case tierCommunity, tierLocal, tierBuiltin:
		return true
	}
	return false
}

// 市场相关错误。
var (
	ErrPluginMarketUnavailable = errors.New("插件市场不可用")
	ErrPluginMarketNotFound    = errors.New("市场里没有这个插件")
	// ErrPluginMarketNotPublished 作者尚未发布这个版本的安装包（官方下载地址明确 404/410）。
	// 同时包裹 ErrPluginMarketUnavailable 兼容既有调用方，handler 单独映射 404 而非 502。
	ErrPluginMarketNotPublished = errors.New("该插件尚未发布（安装包下载地址返回 404），等作者发布这个版本后才能安装")
	ErrPluginMarketNoPlatform   = errors.New("没有当前平台的安装包")
	ErrPluginMarketChecksum     = errors.New("插件包校验失败")
	// ErrPluginMarketNotInstallable 插件包条目不能当作单个插件直接安装（需打开插件包选择成员）。
	ErrPluginMarketNotInstallable = errors.New("该插件暂不支持一键安装")
	// ErrPluginBundleInvalid 插件包清单不合法（id/成员为空、字段越界等）。
	ErrPluginBundleInvalid = errors.New("插件包格式不合法")
	// ErrPluginBundleUnavailable 导入插件包拉取失败（网络 / 非 200 / 响应过大）。
	ErrPluginBundleUnavailable = errors.New("插件包加载失败")
	// ErrPluginBundleNotFound 市场里找不到这个插件包（刷新过或来源已失效）。
	ErrPluginBundleNotFound = errors.New("插件包不存在")
	// ErrPluginBundleRecordNotFound 本地没有这个插件包的安装记录。
	ErrPluginBundleRecordNotFound = errors.New("未找到这个已安装的插件包")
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
	IconURL     string `json:"iconUrl,omitempty"`    // 市场图标原始 https 地址（未安装时由宿主代理拉取缓存）
	Homepage    string `json:"homepage,omitempty"`   // 插件主页（仓库里的插件目录）
	ReadmeURL   string `json:"readmeUrl,omitempty"`  // 插件自身 README 的原始地址（详情弹窗按需拉取）
	Readme      string `json:"readme,omitempty"`     // README 原文（旧字段，兼容内联清单）
	ReadmeHTML  string `json:"readmeHtml,omitempty"` // README 渲染后的 HTML（旧字段，兼容内联清单）
	Tier        string `json:"tier"`
	Source      string `json:"source,omitempty"` // 来自哪个源（registry 地址）；只由宿主按来源填
	// Repo 来源仓库 owner/repo（GitHub raw / github.com / html_url / 额外源路径推导）；
	// 审核匹配与已安装清单回退解析都用它，宿主按来源填，不读 registry 自报。
	Repo string `json:"repo,omitempty"`
	// Reviewed 是否命中官方审核清单（reviewed.json）：repo + id + 版本三者同时命中。
	// 仅展示用，不构成信任保证；宿主按清单实时比对。
	Reviewed bool `json:"reviewed"`
	// Permissions / Hosts 只用于「安装确认」弹窗展示插件会申请什么能力、访问哪些主机；最终以插件包内 manifest 为准。
	Permissions      []string                  `json:"permissions,omitempty"`
	Hosts            []string                  `json:"hosts,omitempty"`
	Platforms        map[string]MarketPlatform `json:"platforms"`
	Installed        bool                      `json:"installed"`
	InstalledVersion string                    `json:"installedVersion,omitempty"`
	UpdateAvailable  bool                      `json:"updateAvailable"`
	// Size 当前平台安装包大小（字节，取 platforms[当前平台].size）；当前平台无包时缺省。
	Size int64 `json:"size,omitempty"`
	// SDKVersion / MinHostVersion 兼容声明（registry 索引 + 包内 manifest 同源）：
	// 缺省 = 旧插件，不拦截；显式声明后安装/更新由 checkPluginCompat 校验。
	SDKVersion     string              `json:"sdkVersion,omitempty"`
	MinHostVersion string              `json:"minHostVersion,omitempty"`
	Compatibility  PluginCompatibility `json:"compatibility"`
	// Kind 条目类型：plugin（缺省，省略不写）或 bundle（插件包）。
	// 插件包与插件同在发现列表里混排，但点开是「文件夹」：成员是 Plugins 里的插件引用。
	Kind string `json:"kind,omitempty"`
	// BundleID 清单自报的插件包原始 id（命名空间化前）；命名空间后的 id 在 ID 字段。
	// 审核清单按原始 BundleID 匹配，记录里也保留原始 id。
	BundleID string `json:"bundleId,omitempty"`
	// Plugins 插件包的成员引用（仅 kind=bundle）：成员是指向某个 registry 条目的链接，
	// 不含下载地址 / 权限 / 凭证，解析与安装都走成员插件自己的市场条目。
	Plugins []BundleMember `json:"plugins,omitempty"`
	// Imported / Error 只用于通过链接导入的插件包：卡片标「导入」，拉取失败时保留占位并可移除。
	Imported bool   `json:"imported,omitempty"`
	Error    string `json:"error,omitempty"`
	// BundleInstalled 本地已有这个插件包的安装记录（记录与来源解耦，来源失效仍保留）。
	BundleInstalled bool `json:"bundleInstalled,omitempty"`
	// SourceRemovable 导入来源仍可「移除来源」（只有导入链接支持；本地快照与其它来源为 false）。
	SourceRemovable bool `json:"sourceRemovable,omitempty"`
}

// BundleMember 插件包里的一个成员插件引用。
//
// 清单输入形态：{ "url": "<registry.json>#<plugin-id>", "minVersion": "可选" }；
// url 必填，必须是 http(s) 地址且 # 后带非空插件 id。API 输出时附带解析结果：
// Plugin 为该来源 registry 里匹配到的市场条目（未找到 / 拉取失败时为 nil），Error 记录原因。
type BundleMember struct {
	URL        string      `json:"url"`
	MinVersion string      `json:"minVersion,omitempty"`
	Plugin     *MarketItem `json:"plugin,omitempty"`
	Error      string      `json:"error,omitempty"`
}

// memberFragmentID 从成员链接里拆出 registry 基地址与 fragment 插件 id。
// 返回的 base 去掉 fragment；fragment 为空时返回错误。
func memberFragmentID(rawURL string) (base, fragment string, err error) {
	rawURL = strings.TrimSpace(rawURL)
	if rawURL == "" {
		return "", "", fmt.Errorf("%w: 成员链接为空", ErrPluginBundleInvalid)
	}
	u, perr := url.Parse(rawURL)
	if perr != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Hostname() == "" {
		return "", "", fmt.Errorf("%w: 成员链接必须是 http(s) 地址: %q", ErrPluginBundleInvalid, rawURL)
	}
	fragment = strings.TrimSpace(u.Fragment)
	if fragment == "" {
		return "", "", fmt.Errorf("%w: 成员链接缺少 # 后的插件 id: %q", ErrPluginBundleInvalid, rawURL)
	}
	u.Fragment = ""
	return u.String(), fragment, nil
}

// bundleManifest 插件包清单：registry.json 的 bundles[] 与仓库根 bundle.json 同构。
// 只描述「包含哪些插件」，绝不包含二进制 / 下载地址 / 凭证 / 设置。
type bundleManifest struct {
	SchemaVersion int            `json:"schemaVersion,omitempty"`
	ID            string         `json:"id"`
	Name          string         `json:"name"`
	Description   string         `json:"description,omitempty"`
	Author        string         `json:"author,omitempty"`
	Icon          string         `json:"icon,omitempty"`
	Homepage      string         `json:"homepage,omitempty"`
	Plugins       []BundleMember `json:"plugins"`
}

// marketRegistry registry.json 顶层结构。
type marketRegistry struct {
	Version     int              `json:"version"`
	GeneratedAt string           `json:"generatedAt"`
	Plugins     []marketItem     `json:"plugins"`
	Bundles     []bundleManifest `json:"bundles,omitempty"`
}

// marketItem 是 registry.json 单个插件的原始形态（不含本机状态）。
type marketItem struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	Description string `json:"description"`
	Version     string `json:"version"`
	Author      string `json:"author,omitempty"`
	Icon        string `json:"icon,omitempty"`
	IconURL     string `json:"iconUrl,omitempty"`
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
	// 插件包与插件同处发现列表：插件包排在前面，但 id 不得与插件冲突（避免包遮住同名插件）。
	// tier 一律由来源赋值（见 FetchPluginMarkets），绝不读清单自报。
	pluginIDs := make(map[string]bool, len(reg.Plugins))
	for _, it := range reg.Plugins {
		if id := strings.TrimSpace(it.ID); id != "" {
			pluginIDs[id] = true
		}
	}
	out := make([]MarketItem, 0, len(reg.Plugins)+len(reg.Bundles))
	seenBundle := make(map[string]bool, len(reg.Bundles))
	for _, raw := range reg.Bundles {
		b, berr := normalizeBundleManifest(raw)
		if berr != nil {
			slog.Warn("plugin market: 跳过不合法的插件包", "id", raw.ID, "err", berr)
			continue
		}
		if pluginIDs[b.ID] {
			slog.Warn("plugin market: 插件包 id 与插件冲突，跳过", "id", b.ID)
			continue
		}
		if seenBundle[b.ID] {
			continue
		}
		seenBundle[b.ID] = true
		out = append(out, bundleMarketItem(b, "official"))
	}
	for _, it := range reg.Plugins {
		id := strings.TrimSpace(it.ID)
		if id == "" {
			continue
		}
		// **绝不读 registry 自报的 tier**：来源决定档次，由 FetchPluginMarkets 按 URL 顺序赋值。
		// 这里单源取用时默认 official（它就是第一个源）。
		tier := "official"
		item := MarketItem{
			ID:             id,
			Name:           it.Name,
			Description:    it.Description,
			Version:        it.Version,
			Author:         it.Author,
			Icon:           it.Icon,
			IconURL:        it.IconURL,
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
		}
		decorateMarketItem(&item)
		out = append(out, item)
	}
	return out, nil
}

// decorateMarketItem 补齐随宿主环境变化的展示 / 判定字段：当前平台包大小与兼容状态。
// FetchPluginMarket 产出也会装饰一次；Market 从缓存复制后仍会重跑本函数，确保缓存切片
// 被复用时按当前宿主/平台重算，不依赖缓存里的旧值。
func decorateMarketItem(item *MarketItem) {
	if item == nil {
		return
	}
	if pf, ok := item.Platforms[platformKey()]; ok {
		item.Size = pf.Size
	} else {
		item.Size = 0
	}
	item.Compatibility = CheckPluginCompatibility(item.SDKVersion, item.MinHostVersion)
}

func decorateMarketItems(items []MarketItem) {
	for i := range items {
		decorateMarketItem(&items[i])
	}
}

// memberRegistrySuccessTTL 成员来源 registry 成功后的内存缓存时长（与市场清单同口径 5 分钟）。
const memberRegistrySuccessTTL = 5 * time.Minute

// memberRegistryFailTTL 成员来源 registry 拉取失败后的短缓存时长，避免失效链接每轮都卡超时。
const memberRegistryFailTTL = 2 * time.Minute

// memberRegistryTimeout 单次成员 registry 拉取超时（契约口径 ≤12s）。
const memberRegistryTimeout = 12 * time.Second

// memberRegistryCacheEntry 一个成员来源 registry 的解析缓存条目（成功 / 失败都缓存短暂）。
type memberRegistryCacheEntry struct {
	items   []MarketItem
	err     error
	fetched time.Time
	fail    bool
	// refreshing 表示过期后的后台刷新正在进行，避免多个请求各起一个；refreshDone 在刷新结束时关闭，供等待者使用。
	refreshing  bool
	refreshDone chan struct{}
	// refreshFailed/refreshFailedAt 记录后台刷新失败（旧成功值保留），冷却 memberRegistryFailTTL 后再试。
	refreshFailed   bool
	refreshFailedAt time.Time
	// gen 每次写入缓存（成功/失败冷缓存）自增，便于调用方判断调用 fetchMemberRegistry 期间缓存是否已更新。
	gen uint64
}

// fetchMemberRegistry 拉取成员链接指向的 registry（复用 GitHub 镜像 / SSRF 守卫 / 4MB 上限 /
// 成功 5 分钟、失败 2 分钟缓存；同进程内同 base URL 复用）。条目 tier 先按 FetchPluginMarket
// 缺省 official，调用方再按来源覆盖。
// 过期但有旧成功结果时走 stale-while-revalidate：立即返回旧值并后台刷新，不再阻塞打开插件页。
func (s *pluginService) fetchMemberRegistry(ctx context.Context, baseURL string) ([]MarketItem, error) {
	s.memberRegistryMu.Lock()
	if e, ok := s.memberRegistryCache[baseURL]; ok {
		ttl := memberRegistrySuccessTTL
		if e.fail {
			ttl = memberRegistryFailTTL
		}
		if time.Since(e.fetched) < ttl {
			items := e.items
			err := e.err
			s.memberRegistryMu.Unlock()
			return items, err
		}
		if !e.fail {
			// 过期但有旧成功结果：立即返回旧值，后台刷新一次。
			// 后台刷新刚失败过则冷却 memberRegistryFailTTL，期间只返回旧值、不反复打网络。
			items := e.items
			err := e.err
			cooling := e.refreshFailed && time.Since(e.refreshFailedAt) < memberRegistryFailTTL
			if !e.refreshing && !cooling {
				e.refreshing = true
				e.refreshDone = make(chan struct{})
				done := e.refreshDone
				s.memberRegistryCache[baseURL] = e
				s.memberRegistryMu.Unlock()
				go s.refreshMemberRegistry(context.WithoutCancel(ctx), baseURL, done)
				return items, err
			}
			s.memberRegistryMu.Unlock()
			return items, err
		}
	}
	s.memberRegistryMu.Unlock()

	items, err := s.fetchMemberRegistryRemote(ctx, baseURL)
	if err != nil {
		s.cacheMemberRegistry(baseURL, nil, err, true)
		return nil, err
	}
	s.cacheMemberRegistry(baseURL, items, nil, false)
	return items, nil
}

// refreshMemberRegistry 后台刷新过期的成员 registry 缓存：成功替换；失败保留旧成功值并记录失败时间，
// 冷却 memberRegistryFailTTL 后允许再次后台重试（fetched 保持上次成功时间，不被失败重置）。
func (s *pluginService) refreshMemberRegistry(ctx context.Context, baseURL string, done chan struct{}) {
	defer close(done)
	items, err := s.fetchMemberRegistryRemote(ctx, baseURL)
	if err != nil {
		slog.Warn("plugin market: 后台刷新成员来源失败，继续使用旧缓存", "url", baseURL, "err", err)
		s.memberRegistryMu.Lock()
		if e, ok := s.memberRegistryCache[baseURL]; ok && e.refreshDone == done {
			e.refreshing = false
			e.refreshDone = nil
			e.refreshFailed = true
			e.refreshFailedAt = time.Now()
			s.memberRegistryCache[baseURL] = e
		}
		s.memberRegistryMu.Unlock()
		return
	}
	s.cacheMemberRegistry(baseURL, items, nil, false)
}

// memberRegistryRefreshing 报告某成员来源是否正在后台刷新（过期 stale 返回后的刷新）。
func (s *pluginService) memberRegistryRefreshing(baseURL string) bool {
	s.memberRegistryMu.Lock()
	defer s.memberRegistryMu.Unlock()
	e, ok := s.memberRegistryCache[baseURL]
	return ok && e.refreshing && e.refreshDone != nil
}

// waitMemberRegistryRefresh 等某成员来源的后台刷新结束（或被 ctx 取消）；没有刷新时立即返回。
func (s *pluginService) waitMemberRegistryRefresh(ctx context.Context, baseURL string) {
	for {
		s.memberRegistryMu.Lock()
		e, ok := s.memberRegistryCache[baseURL]
		var wait chan struct{}
		if ok {
			wait = e.refreshDone
		}
		s.memberRegistryMu.Unlock()
		if wait == nil {
			return
		}
		select {
		case <-wait:
		case <-ctx.Done():
			return
		}
	}
}

// fetchMemberRegistryRemote 实际出网拉取成员来源 registry（不含缓存写入）。
func (s *pluginService) fetchMemberRegistryRemote(ctx context.Context, baseURL string) ([]MarketItem, error) {
	client := s.marketHTTPClient(ctx, memberRegistryTimeout)
	if s.marketClient == nil {
		if guardErr := network.CheckURLHost(ctx, baseURL); guardErr != nil {
			return nil, fmt.Errorf("%w: 成员来源地址被 SSRF 守卫拒绝: %v", ErrPluginMarketUnavailable, guardErr)
		}
		guarded := *client
		guarded.CheckRedirect = bundleRedirectGuard
		client = &guarded
	}
	return FetchPluginMarket(ctx, client, baseURL)
}

// memberRegistryVersion 返回某成员来源缓存的成功写入代次；调用前后对比可判断期间是否完成了刷新。
func (s *pluginService) memberRegistryVersion(baseURL string) uint64 {
	s.memberRegistryMu.Lock()
	defer s.memberRegistryMu.Unlock()
	return s.memberRegistryCache[baseURL].gen
}

func (s *pluginService) cacheMemberRegistry(baseURL string, items []MarketItem, err error, fail bool) {
	s.memberRegistryMu.Lock()
	if s.memberRegistryCache == nil {
		s.memberRegistryCache = map[string]memberRegistryCacheEntry{}
	}
	s.memberRegistryGen++
	s.memberRegistryCache[baseURL] = memberRegistryCacheEntry{
		items: items, err: err, fetched: time.Now(), fail: fail, gen: s.memberRegistryGen,
	}
	s.memberRegistryMu.Unlock()
}

// resolveBundleMembers 解析一个插件包的全部成员链接：拆 base registry + fragment id →
// 拉取来源 registry → 按 id 定位条目 → 补 tier/source/repo/审核/本机安装状态。
// 单成员失败只标该成员 Plugin=nil + Error，不影响其它成员；解析结果只用于响应，不写本地快照。
func (s *pluginService) resolveBundleMembers(ctx context.Context, item *MarketItem, catalog []plugin.CatalogItem, reviewed reviewedList) {
	if item == nil || item.Kind != "bundle" || len(item.Plugins) == 0 {
		return
	}
	installed := make(map[string]plugin.CatalogItem, len(catalog))
	for _, cur := range catalog {
		installed[cur.ID] = cur
	}
	officialURL := ""
	if urls := s.marketRegistryURLs(); len(urls) > 0 {
		officialURL = urls[0]
	}
	seen := make(map[string]bool, len(item.Plugins))
	resolved := make([]BundleMember, 0, len(item.Plugins))
	for _, member := range item.Plugins {
		base, fragment, perr := memberFragmentID(member.URL)
		if perr != nil {
			resolved = append(resolved, BundleMember{URL: member.URL, MinVersion: member.MinVersion, Error: perr.Error()})
			continue
		}
		key := base + "#" + fragment
		if seen[key] {
			continue
		}
		seen[key] = true
		out := BundleMember{URL: member.URL, MinVersion: member.MinVersion}
		items, ferr := s.fetchMemberRegistry(ctx, base)
		if ferr != nil {
			out.Error = fmt.Sprintf("成员来源拉取失败: %v", ferr)
			resolved = append(resolved, out)
			continue
		}
		var target *MarketItem
		for i := range items {
			if items[i].Kind != "" || items[i].ID != fragment {
				continue
			}
			cp := items[i]
			target = &cp
			break
		}
		if target == nil {
			out.Error = fmt.Sprintf("来源 registry 里找不到插件 %q", fragment)
			resolved = append(resolved, out)
			continue
		}
		if base == officialURL {
			target.Tier = tierOfficial
		} else {
			target.Tier = tierCommunity
		}
		target.Source = base
		if target.Repo == "" {
			target.Repo = repoFromSource(base)
		}
		target.Reviewed = reviewedMatches(reviewed.entries, target.Repo, target.ID, target.Version)
		if cur, ok := installed[target.ID]; ok {
			target.Installed = true
			target.InstalledVersion = cur.Version
			target.UpdateAvailable = cur.Version != "" && target.Version != "" &&
				compareVersions(target.Version, cur.Version) > 0
		}
		decorateMarketItem(target)
		out.Plugin = target
		resolved = append(resolved, out)
	}
	item.Plugins = resolved
}

// resolveBundleItems 批量解析一组条目中插件包的成员链接（非包条目原样保留）。
func (s *pluginService) resolveBundleItems(ctx context.Context, items []MarketItem, catalog []plugin.CatalogItem, reviewed reviewedList) {
	for i := range items {
		if items[i].Kind == "bundle" {
			s.resolveBundleMembers(ctx, &items[i], catalog, reviewed)
		}
	}
}

// marketHosts 取 registry 索引里声明的代抓主机（没有就空）。
func marketHosts(it marketItem) []string {
	if it.Network == nil {
		return nil
	}
	return plugin.NormalizeHosts(it.Network.Hosts)
}

// tierForSource 由安装来源反推档次（source 存 registry 地址或 builtin/official 标记）。
// 旧数据里的 thirdparty 口径归一为 community；统一走 normalizeTier 归一化，避免两套口径漂移。
func (s *pluginService) tierForSource(source string) string {
	var raw string
	switch source {
	case "":
		raw = tierLocal
	case tierBuiltin:
		raw = tierBuiltin
	case tierOfficial:
		raw = tierOfficial
	case tierCommunity, "thirdparty": // 旧口径 thirdparty 归一为 community
		raw = tierCommunity
	default:
		if urls := s.marketRegistryURLs(); len(urls) > 0 && source == urls[0] {
			raw = tierOfficial
		} else {
			raw = tierCommunity
		}
	}
	return normalizeTier(raw)
}

// thirdPartyBundleID 给非官方来源的插件包 id 加来源命名空间，避免不同市场源发布同 id 包互相覆盖。
func thirdPartyBundleID(sourceURL, id string) string {
	sum := sha256.Sum256([]byte(strings.TrimSpace(sourceURL)))
	return "thirdparty:" + hex.EncodeToString(sum[:6]) + ":" + id
}

// FetchPluginMarkets 按顺序拉多个源并合并：同 id 以先出现者为准（顺序即优先级），
// tier 只由来源决定 —— 第一个源 = official，其余 = community（topic 社区仓同属 community）。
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
		tier := tierCommunity
		if idx == 0 {
			tier = tierOfficial
		}
		for _, it := range items {
			// 插件包 id 带来源命名空间（官方源保持裸 id 兼容），不同市场源发布同 id 包时
			// 不会互相覆盖；同源内重复仍由 FetchPluginMarket 去重。
			if it.Kind == "bundle" && tier != "official" {
				it.ID = thirdPartyBundleID(url, it.ID)
			}
			if seen[it.ID] {
				continue // 同 id 高优先级源已占了
			}
			seen[it.ID] = true
			it.Tier = tier
			it.Source = url
			it.Repo = repoFromSource(url)
			out = append(out, it)
		}
	}
	if ok == 0 {
		return nil, firstErr
	}
	return out, nil
}

// 下载插件包的单候选「无进展」超时 / 总预算：直连 GitHub 与不可用镜像经常「挂着不动」，
// 不能让安装请求一直等到反向代理（Cloudflare Tunnel 等）100 秒先超时返回 502 HTML。
// 单候选超时只看有没有进展（建连 / 等响应头 / 等下一段 body 字节），body 持续有数据就续期，
// 大包在慢速链路上只要总耗时不超过 50s 仍可装完；连续 12s 完全没进展才放弃该候选，
// 这样直连挂住时还能把剩余约 38s 留给镜像。
const (
	pluginDownloadAttemptTimeout = 12 * time.Second
	pluginDownloadTotalTimeout   = 50 * time.Second
)

// pluginDownloadTimeouts 单次下载的超时配置：默认值走包级常量，测试传短值注入，
// 避免改写包级可变状态在并行测试 / -race 下产生竞争。
type pluginDownloadTimeouts struct {
	Attempt time.Duration
	Total   time.Duration
}

func defaultPluginDownloadTimeouts() pluginDownloadTimeouts {
	return pluginDownloadTimeouts{
		Attempt: pluginDownloadAttemptTimeout,
		Total:   pluginDownloadTotalTimeout,
	}
}

// downloadAndVerify 下载插件包并校验 sha256（纯函数：url/期望哈希/平台键 → 包字节）。
//
// requireChecksum=true 时索引里没有 sha256 直接判失败：官方包必须可校验，
// 否则 registry 被替换（或中间人改写）就等于「远程直接执行任意二进制」。
//
// 失败时只返回可读的中文原因（尚未发布 / 超时 / 下载源 HTTP 错误 / 网络错误），
// 不把上游响应体（可能是 Cloudflare 502 HTML 页）塞进错误文案。
func downloadAndVerify(ctx context.Context, client *http.Client, platform MarketPlatform, requireChecksum bool) ([]byte, error) {
	return downloadAndVerifyWithTimeouts(ctx, client, platform, requireChecksum, defaultPluginDownloadTimeouts())
}

func downloadAndVerifyWithTimeouts(ctx context.Context, client *http.Client, platform MarketPlatform, requireChecksum bool, timeouts pluginDownloadTimeouts) ([]byte, error) {
	if strings.TrimSpace(platform.URL) == "" {
		return nil, fmt.Errorf("%w: 该插件没有当前平台的包", ErrPluginMarketNoPlatform)
	}
	want := strings.ToLower(strings.TrimSpace(platform.SHA256))
	if want == "" && requireChecksum {
		return nil, fmt.Errorf("%w: 索引里没有 sha256，拒绝安装未校验的包", ErrPluginMarketChecksum)
	}
	downloadCtx := ctx
	if timeouts.Total > 0 {
		var cancelTotal context.CancelFunc
		downloadCtx, cancelTotal = context.WithTimeout(ctx, timeouts.Total)
		defer cancelTotal()
	}
	// 官方地址在前，失败再按镜像前缀逐个重试；每个候选都要过 sha256（有的话）。
	var (
		sawTimeout  bool
		sawStatus   int
		checksumErr string
		tooLargeErr string
		networkErr  string
	)
	for idx, u := range githubURLCandidates(platform.URL) {
		if downloadCtx.Err() != nil {
			if errors.Is(downloadCtx.Err(), context.DeadlineExceeded) {
				sawTimeout = true
			}
			break
		}
		// 单候选预算用「无进展超时」：timer 到点取消 attemptCtx；body 每次读到字节就重置 timer。
		attemptCtx, cancelAttempt := context.WithCancelCause(downloadCtx)
		var idleTimer *time.Timer
		if timeouts.Attempt > 0 {
			idleTimer = time.AfterFunc(timeouts.Attempt, func() {
				cancelAttempt(context.DeadlineExceeded)
			})
		}
		stopAttempt := func() {
			if idleTimer != nil {
				idleTimer.Stop()
			}
			cancelAttempt(nil)
		}
		req, err := http.NewRequestWithContext(attemptCtx, http.MethodGet, u, nil)
		if err != nil {
			stopAttempt()
			networkErr = "下载地址不合法"
			continue
		}
		resp, err := client.Do(req)
		if err != nil {
			timedOut := isDownloadTimeout(attemptCtx, err)
			stopAttempt()
			if timedOut {
				sawTimeout = true
			} else if ctx.Err() == nil {
				networkErr = "无法连接下载服务器"
			}
			continue
		}
		if resp.StatusCode != http.StatusOK {
			status := resp.StatusCode
			_ = resp.Body.Close()
			stopAttempt()
			if status == http.StatusNotFound || status == http.StatusGone {
				// 官方地址明确 404/410 = 发布包根本不存在，镜像只是代理同一个 GitHub 地址，
				// 不必再等镜像（免得镜像挂住拖到反向代理超时）。
				if idx == 0 {
					return nil, fmt.Errorf("%w: %w", ErrPluginMarketUnavailable, ErrPluginMarketNotPublished)
				}
				// 镜像返回 404 不能说明插件未发布（可能是镜像路径/缓存问题），只记作普通失败，
				// 最终文案优先报真正的超时 / 5xx，避免把直连超时误报成「尚未发布」。
				networkErr = fmt.Sprintf("下载地址返回 HTTP %d", status)
			} else if status >= 500 {
				sawStatus = status
			} else {
				networkErr = fmt.Sprintf("下载地址返回 HTTP %d", status)
			}
			continue
		}
		body := io.LimitReader(resp.Body, marketPlatformMaxBytes+1)
		if idleTimer != nil {
			body = &resetOnReadReader{
				r:       body,
				timer:   idleTimer,
				timeout: timeouts.Attempt,
			}
		}
		raw, readErr := io.ReadAll(body)
		_ = resp.Body.Close()
		readTimedOut := readErr != nil && isDownloadTimeout(attemptCtx, readErr)
		stopAttempt()
		if readErr != nil {
			if readTimedOut {
				sawTimeout = true
			} else if ctx.Err() == nil {
				networkErr = "读取插件包失败"
			}
			continue
		}
		if int64(len(raw)) > marketPlatformMaxBytes {
			tooLargeErr = fmt.Sprintf("插件包超过 %d MB", marketPlatformMaxBytes>>20)
			continue
		}
		if want != "" {
			sum := sha256.Sum256(raw)
			if got := hex.EncodeToString(sum[:]); got != want {
				checksumErr = fmt.Sprintf("插件包 sha256 不匹配（期望 %s，实际 %s）", want, got)
				continue
			}
		}
		return raw, nil
	}
	if checksumErr != "" {
		return nil, fmt.Errorf("%w: %s", ErrPluginMarketChecksum, checksumErr)
	}
	if tooLargeErr != "" {
		return nil, fmt.Errorf("%w: %s", ErrPluginPackageInvalid, tooLargeErr)
	}
	// 优先给出最有信息量的原因：超时 / 5xx = 下载源不可用；官方 404 已在上面的循环里立即返回。
	switch {
	case sawTimeout:
		return nil, fmt.Errorf("%w: 下载插件包超时，请检查网络或代理后重试", ErrPluginMarketUnavailable)
	case sawStatus != 0:
		return nil, fmt.Errorf("%w: 插件下载源暂时不可用（HTTP %d），请稍后重试", ErrPluginMarketUnavailable, sawStatus)
	case networkErr != "":
		return nil, fmt.Errorf("%w: %s，请稍后重试", ErrPluginMarketUnavailable, networkErr)
	default:
		return nil, fmt.Errorf("%w: 没有可用的下载地址，请稍后重试", ErrPluginMarketUnavailable)
	}
}

// resetOnReadReader 每次从上游读到字节就重置无进展定时器，避免大包慢速下载被单次固定超时误杀。
type resetOnReadReader struct {
	r       io.Reader
	timer   *time.Timer
	timeout time.Duration
}

func (rr *resetOnReadReader) Read(p []byte) (int, error) {
	n, err := rr.r.Read(p)
	if n > 0 && rr.timer != nil && rr.timeout > 0 {
		rr.timer.Reset(rr.timeout)
	}
	return n, err
}

// isDownloadTimeout 判断单次下载失败是否超时（请求超时 / 无进展定时器到点 / 总预算用尽）。
func isDownloadTimeout(attemptCtx context.Context, err error) bool {
	if errors.Is(err, context.DeadlineExceeded) ||
		errors.Is(attemptCtx.Err(), context.DeadlineExceeded) ||
		errors.Is(context.Cause(attemptCtx), context.DeadlineExceeded) {
		return true
	}
	var netErr net.Error
	if errors.As(err, &netErr) && netErr.Timeout() {
		return true
	}
	return false
}

// renderReadme 把 README 的 Markdown 转成 HTML。
//
// 为什么在后端转：前端没有 remark 生态的直接依赖，加一套要改 bun.lock（CI 用
// --frozen-lockfile）；后端 goldmark 是纯 Go，转换一次随 registry 缓存复用。
// 开 GFM 扩展：表格 / 任务列表 / 删除线 / 自动链接按 GitHub 风格渲染。
// 安全口径：不开 html.Unsafe，raw HTML 仍原样转义（<script> 之类不会变成标签）；
// 前端再过一遍 parseHtml 的 rehype-sanitize 双保险。
var readmeRenderer = goldmark.New(goldmark.WithExtensions(extension.GFM))

func renderReadme(src string) string {
	if strings.TrimSpace(src) == "" {
		return ""
	}
	var buf bytes.Buffer
	if err := readmeRenderer.Convert([]byte(src), &buf); err != nil {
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

// FetchPluginMarketIcon 按市场条目 id 取其 registry 声明的 iconUrl，复用外部图标代理缓存链路。
// 条目不存在 / 未声明 iconUrl / 拉取失败返回 errPluginIconNotFound（handler 回 404，前端回落默认图标）。
// 安全口径与已安装插件的外部图标一致：仅 https 公网、SSRF 逐跳复核、超时 / 大小 / 类型限制、按 URL 缓存。
func (s *pluginService) FetchPluginMarketIcon(ctx context.Context, id string) (IconAsset, error) {
	items, err := s.Market(ctx)
	if err != nil {
		return IconAsset{}, errPluginIconNotFound
	}
	id = strings.TrimSpace(id)
	for _, it := range items {
		if it.ID == id {
			if strings.TrimSpace(it.IconURL) == "" {
				return IconAsset{}, errPluginIconNotFound
			}
			return s.FetchRemotePluginIcon(ctx, it.IconURL)
		}
	}
	return IconAsset{}, errPluginIconNotFound
}

// FetchPluginMarketIconFromSource 按成员来源 registry 的插件条目 id 取其 iconUrl。
// 用于第三方 / 导入插件包成员：成员 id 可能不在顶层市场清单，或与官方插件撞名。
// source 为空时退回旧的无来源查找，保持既有 /api/plugins/market/icon/:id 行为不变。
func (s *pluginService) FetchPluginMarketIconFromSource(ctx context.Context, id, source string) (IconAsset, error) {
	source = strings.TrimSpace(source)
	if source == "" {
		return s.FetchPluginMarketIcon(ctx, id)
	}
	id = strings.TrimSpace(id)
	items, err := s.fetchMemberRegistry(ctx, source)
	if err != nil {
		return IconAsset{}, errPluginIconNotFound
	}
	for _, it := range items {
		if it.ID != id || it.Kind == "bundle" {
			continue
		}
		if strings.TrimSpace(it.IconURL) == "" {
			return IconAsset{}, errPluginIconNotFound
		}
		return s.FetchRemotePluginIcon(ctx, it.IconURL)
	}
	return IconAsset{}, errPluginIconNotFound
}

// marketState 把 registry 条目与本机已装插件合并出安装/更新状态。
func marketState(items []MarketItem, installed []plugin.CatalogItem) []MarketItem {
	byID := make(map[string]plugin.CatalogItem, len(installed))
	for _, it := range installed {
		byID[it.ID] = it
	}
	for i := range items {
		// 插件包不是可安装项：不参与 installed/updateAvailable，进度由前端按成员现算。
		if items[i].Kind == "bundle" {
			continue
		}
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
// 过期后采用 stale-while-revalidate：先立即返回旧清单，再在后台刷新一次；
// 只有从没成功加载过的冷启动才会同步等网络（并发冷启动仍 singleflight 只拉一次）。
type marketCache struct {
	mu      sync.Mutex
	items   []MarketItem
	loaded  bool
	fetched time.Time
	// refreshFailed 表示最近一次后台刷新失败（旧 items 保留）；refreshFailedAt 是最近一次失败尝试的时间，
	// 失败后的重试冷却见 marketRefreshFailCooldown。fetched 只在成功时更新，不会被失败重置成「刚刷新过」。
	refreshFailed   bool
	refreshFailedAt time.Time
	// gen 每次成功加载 / 刷新清单自增，便于调用方判断调用 Market 期间缓存是否已被刷新过。
	gen uint64
	// inflight 非 nil 表示已有人在拉：并发的冷启动请求等它，不各拉一遍；
	// 过期后的后台刷新也复用它做去重。
	inflight chan struct{}
}

func (c *marketCache) get(ctx context.Context, fetch func(context.Context) ([]MarketItem, error), ttl time.Duration) ([]MarketItem, error) {
	// 双检：命中缓存不抢锁。旧实现整段持锁跨网络 fetch，一个慢请求
	// （国内直连 GitHub 常见 20s 超时）会把同一时刻打开插件页的其他请求全堵在锁上。
	for {
		c.mu.Lock()
		if c.loaded && time.Since(c.fetched) < ttl {
			items := c.items
			c.mu.Unlock()
			return items, nil
		}
		if c.loaded {
			// 过期但有旧清单：立即返回旧值（打开插件页不再等 GitHub），后台刷新。
			// 后台刷新刚失败过则冷却 marketRefreshFailCooldown，期间只返回旧值、不反复打网络。
			items := c.items
			cooling := c.refreshFailed && time.Since(c.refreshFailedAt) < marketRefreshFailCooldown
			if c.inflight == nil && !cooling {
				done := make(chan struct{})
				c.inflight = done
				c.mu.Unlock()
				go c.refresh(context.WithoutCancel(ctx), fetch, done)
				return items, nil
			}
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

	items, err := fetch(ctx)
	if err != nil {
		return nil, err
	}
	c.mu.Lock()
	c.items = items
	c.loaded = true
	c.fetched = time.Now()
	c.refreshFailed = false
	c.gen++
	c.mu.Unlock()
	return items, nil
}

// refresh 后台刷新过期缓存：成功替换清单；失败保留旧值并记下失败时间，
// 冷却 marketRefreshFailCooldown 后允许再次后台重试（不设最大陈旧上限：旧清单叠加本机安装状态仍可用，
// 比打开插件页变成错误页更有用；失败会记 Warn 日志作为信号）。
func (c *marketCache) refresh(ctx context.Context, fetch func(context.Context) ([]MarketItem, error), done chan struct{}) {
	defer func() {
		c.mu.Lock()
		c.inflight = nil
		c.mu.Unlock()
		close(done)
	}()
	items, err := fetch(ctx)
	c.mu.Lock()
	if err != nil {
		c.refreshFailed = true
		c.refreshFailedAt = time.Now()
	} else {
		c.items = items
		c.loaded = true
		c.fetched = time.Now()
		c.refreshFailed = false
		c.gen++
	}
	c.mu.Unlock()
	if err != nil {
		slog.Warn("plugin market: 后台刷新市场清单失败，继续使用旧缓存", "err", err)
	}
}

// version 返回当前成功加载代次；调用前后对比可判断期间是否完成了刷新。
func (c *marketCache) version() uint64 {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.gen
}

// isRefreshing 报告是否有刷新（冷启动拉取或后台刷新）在跑。
func (c *marketCache) isRefreshing() bool {
	c.mu.Lock()
	defer c.mu.Unlock()
	return c.inflight != nil
}

// waitRefresh 等当前正在进行的刷新结束（或被 ctx 取消）；没有刷新时立即返回。
func (c *marketCache) waitRefresh(ctx context.Context) {
	for {
		c.mu.Lock()
		wait := c.inflight
		c.mu.Unlock()
		if wait == nil {
			return
		}
		select {
		case <-wait:
		case <-ctx.Done():
			return
		}
	}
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
	Items []topicRepo `json:"items"`
}

// topicRepo GitHub topic 搜到的一个仓库。
type topicRepo struct {
	FullName        string `json:"full_name"`
	Name            string `json:"name"`
	Description     string `json:"description"`
	HTMLURL         string `json:"html_url"`
	DefaultBranch   string `json:"default_branch"`
	StargazersCount int    `json:"stargazers_count"`
}

// communityRepo 插件包探测沿用的仓库元信息类型（与 topicRepo 同构）。
type communityRepo = topicRepo

// FetchCommunityPlugins 从 GitHub topic 发现社区插件（纯函数式，便于单测）。
// 每个仓库读取默认分支根目录的 registry.json（与官方仓同格式），条目标 tier=community、
// Source=该 registry 地址、Repo=仓 full_name；仓库没有 registry.json 时退化为仓库级条目。
// 同时探测仓库根 bundle.json（社区插件包约定：同一个 krss-plugin topic + 仓库根 bundle.json）；
// 探测失败 / 不是合法包时保留 registry 条目或仓库级占位。
func FetchCommunityPlugins(ctx context.Context, client *http.Client, url, rawBase string) ([]MarketItem, error) {
	return fetchCommunityPlugins(ctx, client, url, "", rawBase)
}

// fetchCommunityPlugins 同 FetchCommunityPlugins，可带 GitHub token（提高速率上限 / 私有 topic）。
func fetchCommunityPlugins(ctx context.Context, client *http.Client, url, token, rawBase string) ([]MarketItem, error) {
	return fetchCommunityPluginsGuarded(ctx, client, url, token, rawBase, false)
}

func fetchCommunityPluginsGuarded(ctx context.Context, client *http.Client, url, token, rawBase string, guard bool) ([]MarketItem, error) {
	repos, err := fetchTopicRepos(ctx, client, url, token, guard)
	if err != nil {
		return nil, err
	}
	if rawBase = strings.TrimRight(strings.TrimSpace(rawBase), "/"); rawBase == "" {
		rawBase = defaultGitHubRawBase
	}
	return fetchCommunityRepos(ctx, client, repos, rawBase, guard, true), nil
}

// fetchCommunityRepos 并发读取每个仓库的社区条目；单个仓库失败只退化/跳过，不影响其它仓库。
func fetchCommunityRepos(ctx context.Context, client *http.Client, repos []topicRepo, rawBase string, guard, probeBundles bool) []MarketItem {
	results := make([][]MarketItem, len(repos))
	// 仓库可能很多，registry.json 拉取并发进行并限制同时请求数。
	sem := make(chan struct{}, 6)
	var wg sync.WaitGroup
	for i, repo := range repos {
		wg.Add(1)
		go func(i int, repo topicRepo) {
			defer wg.Done()
			sem <- struct{}{}
			defer func() { <-sem }()
			rctx, cancel := context.WithTimeout(ctx, 10*time.Second)
			defer cancel()
			results[i] = fetchTopicRepoItems(rctx, client, repo, rawBase, guard, probeBundles)
		}(i, repo)
	}
	wg.Wait()
	out := make([]MarketItem, 0, len(repos))
	for _, items := range results {
		out = append(out, items...)
	}
	return out
}

// fetchTopicRepos 调 GitHub 搜索接口拿 topic 仓库元信息。
func fetchTopicRepos(ctx context.Context, client *http.Client, url, token string, guard bool) ([]topicRepo, error) {
	reqClient, ok := guardCommunityClient(ctx, client, url, guard)
	if !ok {
		return nil, fmt.Errorf("%w: 社区仓发现地址被 SSRF 守卫拒绝", ErrPluginMarketUnavailable)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, url, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Accept", "application/vnd.github+json")
	req.Header.Set("User-Agent", "krss-plugin-market")
	if token = strings.TrimSpace(token); token != "" {
		req.Header.Set("Authorization", "Bearer "+token)
	}
	resp, err := reqClient.Do(req)
	if err != nil {
		return nil, fmt.Errorf("%w: 社区仓发现失败: %v", ErrPluginMarketUnavailable, err)
	}
	defer func() { _ = resp.Body.Close() }()
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("%w: 社区仓发现返回 %d", ErrPluginMarketUnavailable, resp.StatusCode)
	}
	var parsed topicSearchResult
	if err := json.NewDecoder(io.LimitReader(resp.Body, 4<<20)).Decode(&parsed); err != nil {
		return nil, fmt.Errorf("%w: 解析社区仓结果失败: %v", ErrPluginMarketUnavailable, err)
	}
	out := make([]topicRepo, 0, len(parsed.Items))
	seen := make(map[string]bool, len(parsed.Items))
	for _, repo := range parsed.Items {
		repo.FullName = strings.TrimSpace(repo.FullName)
		if repo.FullName == "" || seen[repo.FullName] {
			continue
		}
		seen[repo.FullName] = true
		out = append(out, repo)
	}
	return out, nil
}

// guardCommunityClient 在真实网络路径（未注入自定义客户端）下启用 SSRF 守卫：
// 先复核目标主机，再对重定向逐跳复核；测试 / 显式配置自定义客户端时保持原客户端。
func guardCommunityClient(ctx context.Context, client *http.Client, rawURL string, guard bool) (*http.Client, bool) {
	if !guard {
		return client, true
	}
	if err := network.CheckURLHost(ctx, rawURL); err != nil {
		return nil, false
	}
	guarded := *client
	guarded.CheckRedirect = bundleRedirectGuard
	return &guarded, true
}

// fetchTopicRepoItems 读一个 topic 仓库的 registry.json；没有可读索引时退化为仓库级条目。
// probeBundle 为 true 时额外探测仓库根 bundle.json，合法插件包替换仓库级占位或追加到 registry 条目之后。
func fetchTopicRepoItems(ctx context.Context, client *http.Client, repo topicRepo, rawBase string, guard, probeBundle bool) []MarketItem {
	regURL := rawRepoFileURL(rawBase, repo.FullName, repo.DefaultBranch, "registry.json")
	regExists := false
	var items []MarketItem
	if regURL != "" {
		if regClient, ok := guardCommunityClient(ctx, client, regURL, guard); ok {
			got, err := FetchPluginMarket(ctx, regClient, regURL)
			if err == nil {
				regExists = true
				items = got
				readmeURL := rawRepoFileURL(rawBase, repo.FullName, repo.DefaultBranch, "README.md")
				for i := range items {
					items[i].Tier = tierCommunity
					items[i].Source = regURL
					items[i].Repo = repo.FullName
					if items[i].Kind == "bundle" {
						// 非官方仓库 registry 里的插件包同样带来源命名空间，避免与官方包 / 其它仓撞 id。
						items[i].ID = thirdPartyBundleID(regURL, items[i].ID)
					}
					if items[i].Homepage == "" && repo.HTMLURL != "" {
						items[i].Homepage = repo.HTMLURL
					}
					if items[i].ReadmeURL == "" && items[i].Readme == "" && readmeURL != "" {
						items[i].ReadmeURL = readmeURL
					}
				}
			} else if ctx.Err() != nil {
				return nil
			} else {
				slog.Debug("plugin market: 社区仓 registry.json 不可用，退化为仓库级条目", "repo", repo.FullName, "err", err)
			}
		}
	}
	if probeBundle {
		bundleURL := rawRepoFileURL(rawBase, repo.FullName, repo.DefaultBranch, "bundle.json")
		if bundleURL != "" {
			probeCtx, cancel := context.WithTimeout(ctx, 2*time.Second)
			bundleItem, ok := probeCommunityBundle(probeCtx, client, bundleURL, repo, guard)
			cancel()
			if ok {
				return mergeCommunityBundleItem(items, repo.FullName, bundleItem)
			}
		}
	}
	if regExists {
		// registry 存在但为空：不是可发现的插件仓，不塞占位条目。
		if len(items) == 0 {
			return nil
		}
		return items
	}
	name := strings.TrimSpace(repo.Name)
	if name == "" {
		name = repo.FullName
	}
	return []MarketItem{{
		ID:          repo.FullName,
		Name:        name,
		Description: repo.Description,
		Tier:        tierCommunity,
		Source:      repo.HTMLURL,
		Repo:        repo.FullName,
		Homepage:    repo.HTMLURL,
		ReadmeURL:   rawRepoFileURL(rawBase, repo.FullName, repo.DefaultBranch, "README.md"),
		Platforms:   map[string]MarketPlatform{},
	}}
}

// mergeCommunityBundleItem 合并仓库根 bundle.json 探测结果：无 registry 时替换仓库级占位，
// 已有 registry 条目时追加（同 id 不重复）。
func mergeCommunityBundleItem(items []MarketItem, placeholderID string, bundleItem MarketItem) []MarketItem {
	for i := range items {
		if items[i].ID == bundleItem.ID {
			return items
		}
	}
	if len(items) == 1 && items[0].ID == placeholderID && items[0].Kind == "" && len(items[0].Platforms) == 0 {
		return []MarketItem{bundleItem}
	}
	return append(items, bundleItem)
}

// rawRepoFileURL 拼 GitHub 原始文件地址：<rawBase>/<owner>/<repo>/<branch>/<file>。
// full_name 必须恰为 owner/repo；branch 按段转义，拒绝空段 / . / ..，避免拼出越界路径。
func rawRepoFileURL(rawBase, fullName, branch, file string) string {
	parts := strings.Split(strings.TrimSpace(fullName), "/")
	if len(parts) != 2 || parts[0] == "" || parts[1] == "" || parts[0] == "." || parts[0] == ".." || parts[1] == "." || parts[1] == ".." {
		return ""
	}
	if strings.TrimSpace(branch) == "" {
		branch = "main"
	}
	segments := strings.Split(strings.Trim(branch, "/"), "/")
	if len(segments) == 0 {
		return ""
	}
	escaped := make([]string, 0, len(segments))
	for _, seg := range segments {
		if seg == "" || seg == "." || seg == ".." {
			return ""
		}
		escaped = append(escaped, url.PathEscape(seg))
	}
	return strings.TrimRight(rawBase, "/") + "/" + url.PathEscape(parts[0]) + "/" + url.PathEscape(parts[1]) + "/" + strings.Join(escaped, "/") + "/" + file
}

// probeCommunityBundle 拉取社区仓库根 bundle.json；合法则返回 kind=bundle 的条目。
// ID 用仓库 full_name（与社区插件条目同一套命名空间），避免 manifest 自报 id 撞上官方插件。
func probeCommunityBundle(ctx context.Context, client *http.Client, rawURL string, repo communityRepo, guard bool) (MarketItem, bool) {
	probeClient, ok := guardCommunityClient(ctx, client, rawURL, guard)
	if !ok {
		return MarketItem{}, false
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, rawURL, nil)
	if err != nil {
		return MarketItem{}, false
	}
	req.Header.Set("User-Agent", "krss-plugin-market")
	resp, err := probeClient.Do(req)
	if err != nil {
		return MarketItem{}, false
	}
	defer func() { _ = resp.Body.Close() }()
	if resp.StatusCode != http.StatusOK {
		return MarketItem{}, false
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, bundleManifestMaxBytes+1))
	if err != nil || int64(len(body)) > bundleManifestMaxBytes {
		return MarketItem{}, false
	}
	manifest, err := parseBundleManifestBytes(body)
	if err != nil {
		return MarketItem{}, false
	}
	item := bundleMarketItem(manifest, "community")
	item.ID = repo.FullName
	item.Source = rawURL
	item.Repo = repo.FullName
	if item.Description == "" {
		item.Description = repo.Description
	}
	if item.Homepage == "" {
		item.Homepage = repo.HTMLURL
	}
	if item.Author == "" {
		if owner, _, ok := strings.Cut(repo.FullName, "/"); ok {
			item.Author = owner
		}
	}
	return item, true
}

// communityCacheEntry 缓存社区发现（含 bundle.json 探测）结果，避免每次搜索重复打 topic 与 raw。
type communityCacheEntry struct {
	items   []MarketItem
	fetched time.Time
}

const communityCacheTTL = 5 * time.Minute

// loadCommunityPlugins 带短缓存地拉取社区发现结果；只缓存成功结果。
func (s *pluginService) loadCommunityPlugins(ctx context.Context, client *http.Client, topicURL, token, rawBase string) ([]MarketItem, error) {
	key := topicURL + "\x00" + rawBase
	s.communityMu.Lock()
	if s.communityCache != nil {
		if e, ok := s.communityCache[key]; ok && time.Since(e.fetched) < communityCacheTTL {
			items := append([]MarketItem(nil), e.items...)
			s.communityMu.Unlock()
			return items, nil
		}
	}
	s.communityMu.Unlock()

	items, err := fetchCommunityPluginsGuarded(ctx, client, topicURL, token, rawBase, s.marketClient == nil)
	if err != nil {
		return nil, err
	}
	s.communityMu.Lock()
	if s.communityCache == nil {
		s.communityCache = map[string]communityCacheEntry{}
	}
	s.communityCache[key] = communityCacheEntry{
		items:   append([]MarketItem(nil), items...),
		fetched: time.Now(),
	}
	s.communityMu.Unlock()
	return items, nil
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

// fetchTopicMarketItems 拉取 GitHub topic 社区插件仓（含各仓 registry.json / bundle.json 探测）。
// topic 发现是尽力而为：关闭时返回 nil，失败只记日志并返回 nil。
func (s *pluginService) fetchTopicMarketItems(ctx context.Context, client *http.Client, topicURL string) []MarketItem {
	if topicURL == "" {
		return nil
	}
	rawBase := strings.TrimRight(strings.TrimSpace(s.resolveRawBase()), "/")
	community, err := fetchCommunityPluginsGuarded(ctx, client, topicURL, s.githubToken(ctx), rawBase, s.marketClient == nil)
	if err != nil {
		slog.Warn("plugin market: 社区仓 topic 发现失败，忽略", "err", err)
		return nil
	}
	return community
}

// mergeTopicMarketItems 把社区 topic 条目并到 registry 清单后面：官方 / 配置源优先，同 id 不覆盖。
func mergeTopicMarketItems(base, community []MarketItem) []MarketItem {
	if len(community) == 0 {
		return base
	}
	seen := make(map[string]bool, len(base)+len(community))
	for _, it := range base {
		seen[it.ID] = true
	}
	out := base
	added := 0
	for _, it := range community {
		if it.ID == "" || seen[it.ID] {
			continue
		}
		seen[it.ID] = true
		out = append(out, it)
		added++
	}
	slog.Debug("plugin market: 社区仓 topic 发现", "found", len(community), "added", added)
	return out
}

// fetchMarketRegistryAndTopic 并行拉官方 / 配置 registry 源与 GitHub topic 社区仓。
// 官方源失败时直接返回错误（与原来一致）；topic 失败只是忽略，不影响官方清单。
func (s *pluginService) fetchMarketRegistryAndTopic(ctx context.Context, client *http.Client, urls []string) ([]MarketItem, error) {
	hasSource := false
	for _, u := range urls {
		if strings.TrimSpace(u) != "" {
			hasSource = true
			break
		}
	}
	if !hasSource {
		// 没有市场源就别先把 topic goroutine 起跑白耗 GitHub 请求与额度。
		return nil, fmt.Errorf("%w: 没有配置任何市场源", ErrPluginMarketUnavailable)
	}
	type registryResult struct {
		items []MarketItem
		err   error
	}
	registryCh := make(chan registryResult, 1)
	go func() {
		items, err := FetchPluginMarkets(ctx, client, urls)
		registryCh <- registryResult{items: items, err: err}
	}()

	var topicCh chan []MarketItem
	if topicURL := s.topicAPIURL(ctx); topicURL != "" {
		topicCh = make(chan []MarketItem, 1)
		go func() { topicCh <- s.fetchTopicMarketItems(ctx, client, topicURL) }()
	}

	reg := <-registryCh
	if reg.err != nil {
		// 官方源失败不必等 topic；topic goroutine 往带缓冲的通道写，不会泄漏。
		return nil, reg.err
	}
	if topicCh == nil {
		return reg.items, nil
	}
	return mergeTopicMarketItems(reg.items, <-topicCh), nil
}

// Market 市场清单（官方 / 配置 registry 源 + GitHub topic 社区仓，含本机安装/更新状态），带 5 分钟缓存。
// 导入包排在市场清单之前，再是仅剩本地快照的已安装包。
// 安装记录与来源解耦：来源失效/移除后仍以「本地」快照出现在列表里。
func (s *pluginService) Market(ctx context.Context) ([]MarketItem, error) {
	s.applyMirrorSettings(ctx)
	// 升级兼容：清掉旧版本内置默认包记录与处理标记（已装插件保留，不自动重装任何包）。
	s.cleanupLegacyDefaultBundle(ctx)
	urls := s.marketRegistryURLs()
	records := s.listInstalledBundleRecords(ctx)
	recordByID := make(map[string]installedBundleRecord, len(records))
	for _, rec := range records {
		recordByID[rec.ID] = rec
	}
	imported := s.importedBundleItems(ctx)
	importedURLs := s.installedBundleURLSet(ctx)

	// 审核清单与市场清单并行预热：冷启动时少等一轮网络；过期时 loadReviewed 走 stale 立即返回。
	reviewedCh := make(chan reviewedList, 1)
	go func() { reviewedCh <- s.loadReviewed(context.WithoutCancel(ctx)) }()

	registryItems, regErr := s.market.get(ctx, func(fctx context.Context) ([]MarketItem, error) {
		client := s.marketHTTPClient(fctx, 20*time.Second)
		return s.fetchMarketRegistryAndTopic(fctx, client, urls)
	}, marketCacheTTL)
	if regErr != nil {
		// 来源整体不可用时，只要还有导入包 / 本地安装记录，就降级展示这些条目，
		// 不让已安装的插件包因为市场源短暂故障而从「已安装」里消失。
		if len(imported) == 0 && len(records) == 0 {
			return nil, regErr
		}
		slog.Warn("plugin market: 市场源拉取失败，降级为本地插件包视图", "err", regErr)
		registryItems = nil
	}

	merged := make([]MarketItem, 0, len(imported)+len(registryItems)+len(records))
	seen := make(map[string]bool, cap(merged))
	usedRecords := make(map[string]bool, len(records))
	addBundle := func(item MarketItem) {
		if item.ID == "" || seen[item.ID] {
			return
		}
		seen[item.ID] = true
		if rec, ok := recordByID[item.ID]; ok {
			usedRecords[item.ID] = true
			if item.Error != "" {
				// 导入源这次拉取失败但本地有安装记录：改用本地快照展示，仍可管理 / 补装。
				item = localBundleItem(rec, importedURLs)
			} else {
				applyBundleRecord(&item, rec)
			}
		}
		if item.Kind == "bundle" && item.Imported && item.Source != "" {
			item.SourceRemovable = true
		}
		merged = append(merged, item)
	}

	for _, it := range imported {
		addBundle(it)
	}
	for _, it := range registryItems {
		if it.Kind == "bundle" {
			addBundle(it)
			continue
		}
		// 社区 topic 仓没有 registry.json 时退化成仓库级占位条目，其 id（owner/repo）可能与已安装的
		// 社区插件包记录相同：有安装记录时以本地插件包快照为准，不让占位条目盖掉已安装包。
		if rec, ok := recordByID[it.ID]; ok {
			if !seen[it.ID] {
				seen[it.ID] = true
				usedRecords[it.ID] = true
				merged = append(merged, localBundleItem(rec, importedURLs))
			}
			continue
		}
		if seen[it.ID] {
			continue
		}
		seen[it.ID] = true
		merged = append(merged, it)
	}
	// 来源已移除 / 失效（社区源未刷新、市场下架等）的已安装包：以本地快照补齐，避免已安装集合凭空消失。
	for _, rec := range records {
		if usedRecords[rec.ID] || seen[rec.ID] {
			continue
		}
		seen[rec.ID] = true
		merged = append(merged, localBundleItem(rec, importedURLs))
	}
	catalog, err := s.Catalog(ctx)
	if err != nil {
		return nil, err
	}
	out := marketState(merged, catalog)
	decorateMarketItems(out)
	reviewed := <-reviewedCh
	// 先解析成员链接（补成员条目与本机安装状态），再统一回填审核标记（包 + 成员插件）。
	s.resolveBundleItems(ctx, out, catalog, reviewed)
	annotateMarketReviewed(out, reviewed)
	return out, nil
}

// SearchMarket 在市场清单 + 社区（GitHub topic）里按关键字过滤。
// 插件包除自身 id/名称/描述外，也按解析后的成员插件 id/名称或成员链接 fragment 匹配
// （搜「知乎评论」能带出包含它的包）；不按当前市场清单 id 猜成员来源。
// 社区发现是**尽力而为**：失败只记日志，不影响市场结果。
func (s *pluginService) SearchMarket(ctx context.Context, query string) ([]MarketItem, error) {
	s.applyMirrorSettings(ctx)
	items, err := s.Market(ctx)
	if err != nil {
		return nil, err
	}
	var community []MarketItem
	if topicURL := s.topicAPIURL(ctx); topicURL != "" {
		client := s.marketHTTPClient(ctx, 20*time.Second)
		base := strings.TrimRight(strings.TrimSpace(s.resolveRawBase()), "/")
		got, cerr := s.loadCommunityPlugins(ctx, client, topicURL, s.githubToken(ctx), base)
		if cerr != nil {
			slog.Warn("plugin market: 社区发现失败，忽略", "err", cerr)
		} else {
			community = got
		}
	}
	// 社区条目同样解析成员链接并补本机安装状态 / 审核标记。
	catalog, err := s.Catalog(ctx)
	if err != nil {
		return nil, err
	}
	reviewed := s.loadReviewed(ctx)
	s.resolveBundleItems(ctx, community, catalog, reviewed)
	decorateMarketItems(community)
	annotateMarketReviewed(community, reviewed)

	q := strings.ToLower(strings.TrimSpace(query))
	match := func(it MarketItem) bool {
		if q == "" {
			return true
		}
		var b strings.Builder
		b.WriteString(it.ID)
		if it.BundleID != "" {
			b.WriteByte(' ')
			b.WriteString(it.BundleID)
		}
		b.WriteByte(' ')
		b.WriteString(it.Name)
		b.WriteByte(' ')
		b.WriteString(it.Description)
		if it.Kind == "bundle" {
			for _, m := range it.Plugins {
				if _, fragment, merr := memberFragmentID(m.URL); merr == nil {
					b.WriteByte(' ')
					b.WriteString(fragment)
				}
				if m.Plugin != nil {
					b.WriteByte(' ')
					b.WriteString(m.Plugin.ID)
					if m.Plugin.Name != "" {
						b.WriteByte(' ')
						b.WriteString(m.Plugin.Name)
					}
				}
			}
		}
		return strings.Contains(strings.ToLower(b.String()), q)
	}

	records := s.listInstalledBundleRecords(ctx)
	recordByID := make(map[string]installedBundleRecord, len(records))
	for _, rec := range records {
		recordByID[rec.ID] = rec
	}
	out := make([]MarketItem, 0, len(items)+len(community))
	indexByID := make(map[string]int, len(items)+len(community))
	for _, it := range items {
		if !match(it) {
			continue
		}
		if _, exists := indexByID[it.ID]; exists {
			continue
		}
		indexByID[it.ID] = len(out)
		out = append(out, it)
	}
	added := 0
	for _, c := range community {
		if !match(c) {
			continue
		}
		if idx, exists := indexByID[c.ID]; exists {
			// 已安装的社区包在 Market 里先是本地快照；搜索发现社区源仍在时升级为带来源徽标的条目（保留安装记录与快照）。
			if c.Kind == "bundle" && out[idx].Tier == "local" {
				if rec, ok := recordByID[c.ID]; ok {
					applyBundleRecord(&c, rec)
				}
				out[idx] = c
			}
			continue
		}
		if c.Kind == "bundle" {
			if rec, ok := recordByID[c.ID]; ok {
				applyBundleRecord(&c, rec)
			}
		}
		indexByID[c.ID] = len(out)
		out = append(out, c)
		added++
	}
	if len(community) > 0 {
		slog.Debug("plugin market: 社区发现", "total", len(community), "matched", added)
	}
	return out, nil
}

// InstallFromMarket 从市场安装/更新一个插件（兼容旧调用：不带来源，按 id 在市场清单里定位）。
// 下载当前平台包 → 校验 sha256 → 落盘安装；已安装时先 Archive 归档旧目录再装新包。
func (s *pluginService) InstallFromMarket(ctx context.Context, id, version string) ([]plugin.CatalogItem, error) {
	return s.InstallFromMarketSource(ctx, id, version, "")
}

// InstallFromMarketSource 来源感知安装：source 为空时保持 InstallFromMarket 旧行为；
// source 非空时只拉取该 registry 定位 id 对应条目，tier 按官方源地址精确匹配实时判定，
// 兼容 / 降级 / 平台 / sha256 / 签名 / 安装与启用策略全部复用普通单插件流程。
func (s *pluginService) InstallFromMarketSource(ctx context.Context, id, version, source string) ([]plugin.CatalogItem, error) {
	s.applyMirrorSettings(ctx)
	target, err := s.locateMarketTarget(ctx, id, version, source)
	if err != nil {
		return nil, err
	}
	return s.installMarketTarget(ctx, target)
}

// marketHasTarget 判断市场清单里是否有 id（且 version 为空或与清单版本一致）。
func marketHasTarget(items []MarketItem, id, version string) bool {
	for i := range items {
		if items[i].ID == id {
			return version == "" || version == items[i].Version
		}
	}
	return false
}

// memberRegistryHasTarget 判断成员来源清单里是否有非插件包的目标插件（版本口径同 marketHasTarget）。
func memberRegistryHasTarget(items []MarketItem, id, version string) bool {
	for i := range items {
		if items[i].Kind == "" && items[i].ID == id && (version == "" || version == items[i].Version) {
			return true
		}
	}
	return false
}

// locateMarketTarget 定位待安装的市场条目：source 为空从市场清单按 id 找；source 非空只拉该来源 registry。
func (s *pluginService) locateMarketTarget(ctx context.Context, id, version, source string) (*MarketItem, error) {
	id = strings.TrimSpace(id)
	source = strings.TrimSpace(source)
	if id == "" {
		return nil, ErrPluginMarketNotFound
	}
	if source == "" {
		marketGen := s.market.version()
		items, err := s.Market(ctx)
		if err != nil {
			return nil, err
		}
		// stale-while-revalidate 窗口：Market 可能刚返回过期旧清单（后台刷新进行中，或处理期间已完成）。
		// 找不到目标 / 版本不匹配时等一次刷新并重查，避免把刚发布的新版本误报成「源里没有该版本」。
		if !marketHasTarget(items, id, version) {
			retried := false
			if s.market.isRefreshing() {
				// 等待上限 marketWaitRefreshTimeout：负向查找不该被慢 topic 探测无限拖长。
				waitCtx, cancel := context.WithTimeout(ctx, marketWaitRefreshTimeout)
				s.market.waitRefresh(waitCtx)
				cancel()
				retried = true
			} else if s.market.version() != marketGen {
				retried = true
			}
			if retried {
				if fresh, ferr := s.Market(ctx); ferr == nil {
					items = fresh
				}
			}
		}
		for i := range items {
			if items[i].ID == id {
				target := items[i]
				if version != "" && version != target.Version {
					return nil, fmt.Errorf("%w: 源里没有版本 %s（最新 %s）", ErrPluginMarketNotFound, version, target.Version)
				}
				return &target, nil
			}
		}
		return nil, ErrPluginMarketNotFound
	}
	memberGen := s.memberRegistryVersion(source)
	items, err := s.fetchMemberRegistry(ctx, source)
	if err != nil {
		return nil, err
	}
	// 成员来源过期后返回的也是旧快照（后台刷新进行中或刚完成）：找不到目标时等刷新结束/已完成后重查一次，
	// 口径与市场分支一致（version 对比兜底「刷新恰好在检查前完成」的竞态）。
	if !memberRegistryHasTarget(items, id, version) {
		retried := false
		if s.memberRegistryRefreshing(source) {
			waitCtx, cancel := context.WithTimeout(ctx, marketWaitRefreshTimeout)
			s.waitMemberRegistryRefresh(waitCtx, source)
			cancel()
			retried = true
		} else if s.memberRegistryVersion(source) != memberGen {
			retried = true
		}
		if retried {
			if fresh, ferr := s.fetchMemberRegistry(ctx, source); ferr == nil {
				items = fresh
			}
		}
	}
	var target *MarketItem
	for i := range items {
		if items[i].Kind != "" || items[i].ID != id {
			continue
		}
		cp := items[i]
		target = &cp
		break
	}
	if target == nil {
		return nil, ErrPluginMarketNotFound
	}
	if version != "" && version != target.Version {
		return nil, fmt.Errorf("%w: 源里没有版本 %s（最新 %s）", ErrPluginMarketNotFound, version, target.Version)
	}
	officialURL := ""
	if urls := s.marketRegistryURLs(); len(urls) > 0 {
		officialURL = urls[0]
	}
	if source == officialURL {
		target.Tier = tierOfficial
	} else {
		target.Tier = tierCommunity
	}
	target.Source = source
	if target.Repo == "" {
		target.Repo = repoFromSource(source)
	}
	if catalog, cerr := s.Catalog(ctx); cerr == nil {
		for _, cur := range catalog {
			if cur.ID == id {
				target.Installed = true
				target.InstalledVersion = cur.Version
				target.UpdateAvailable = cur.Version != "" && target.Version != "" &&
					compareVersions(target.Version, cur.Version) > 0
				break
			}
		}
	}
	decorateMarketItem(target)
	return target, nil
}

// installMarketTarget 复用普通单插件安装流程：兼容 / 降级 / 平台 / 下载校验 / 签名 / 落盘 / 来源记录 / 启用策略。
func (s *pluginService) installMarketTarget(ctx context.Context, target *MarketItem) ([]plugin.CatalogItem, error) {
	id := target.ID
	if target.Kind == "bundle" {
		return nil, fmt.Errorf("%w: 插件包不能直接安装，请打开插件包选择要安装的插件", ErrPluginMarketNotInstallable)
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
	// 空 / 未标注 tier 按官方严格路径（isOfficialTier），与签名豁免口径一致。
	raw, err := downloadAndVerify(ctx, client, pf, isOfficialTier(target.Tier))
	if err != nil {
		return nil, err
	}
	// 签名校验在归档旧版本之前：验不过就直接返回，已装版本原样保留，不进安装/回滚流程。
	if err := s.verifyMarketPackage(ctx, pf, id, target.Version, target.Tier, raw); err != nil {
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
	// 记安装来源（已安装页显示「官方 / 社区」用）与来源仓库 owner/repo（审核匹配用）；
	// 写失败不影响安装。
	persistedRepo := target.Repo
	if persistedRepo == "" {
		persistedRepo = repoFromSource(target.Source)
	}
	if target.Source != "" && s.settings != nil {
		if serr := s.settings.Set(ctx, "plugin."+id+".source", target.Source); serr != nil {
			slog.Warn("plugin market: 记录安装来源失败", "plugin", id, "err", serr)
		}
		if persistedRepo != "" {
			if rerr := s.settings.Set(ctx, "plugin."+id+".repo", persistedRepo); rerr != nil {
				slog.Warn("plugin market: 记录来源仓库失败", "plugin", id, "err", rerr)
			}
		}
		// 返回的清单立刻带上来源档次 / 仓库 / 审核标记，别等下一次刷新才重算。
		reviewed := reviewedMatches(s.loadReviewed(ctx).entries, persistedRepo, id, target.Version)
		for i := range catalog {
			if catalog[i].ID == id {
				catalog[i].Source = target.Source
				catalog[i].Tier = s.tierForSource(target.Source)
				catalog[i].Repo = persistedRepo
				catalog[i].Reviewed = reviewed
			}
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
	return s.grantDeclaredPluginGrants(ctx, id, legacyMigrationGrantedBy)
}

// grantDeclaredPluginGrants 按插件当前声明的能力 / 域名 / 替换设施补齐授权行并写入同意快照，
// 供旧内置插件迁移与普通外部插件安装复用；保留已有授权行，不覆盖用户撤销，返回是否有被撤销而跳过的项。
func (s *pluginService) grantDeclaredPluginGrants(ctx context.Context, id, grantedBy string) (bool, error) {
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
			Source: repository.PluginGrantSourceMigration, GrantedAt: now, GrantedBy: grantedBy,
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
	// 裁剪：新版 manifest 已删除的声明项对应的旧授权行不再保留（防止旧能力 / 主机 / 替换设施残留）；
	// 仍在声明内的已有授权行原样保留，再补上缺失项。
	keep := make(map[string]bool, len(declared)+len(declaredHosts)+len(declaredReplaces))
	for _, perm := range declared {
		keep[grantKey(repository.PluginGrantKindCapability, perm)] = true
	}
	for _, host := range declaredHosts {
		keep[grantKey(repository.PluginGrantKindHost, host)] = true
	}
	for _, repl := range declaredReplaces {
		keep[grantKey(repository.PluginGrantKindReplace, repl)] = true
	}
	merged := make([]repository.PluginGrant, 0, len(existing)+len(desired))
	seen := make(map[string]bool, len(existing)+len(desired))
	for _, row := range existing {
		if !keep[grantKey(row.Kind, row.Value)] {
			continue
		}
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
	// 授权行与同意快照同一事务落库（SyncWithConsent），不会出现一半生效。
	snap := consentSnapshotJSON(declared, declaredHosts, declaredReplaces)
	if err := s.grants.SyncWithConsent(ctx, id, merged, &snap); err != nil {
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
