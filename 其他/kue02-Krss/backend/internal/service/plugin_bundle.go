package service

import (
	"context"
	"crypto/sha1"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/url"
	"regexp"
	"strings"
	"sync"
	"time"

	"krss/backend/pkg/network"
)

// 插件包（Bundle）的清单解析、社区 bundle.json 发现与 URL 导入。
//
// 安全边界：插件包只是「插件 id 清单」——不含二进制、下载地址、权限声明、凭证或设置。
// 成员安装永远按 id 解析到市场里的插件条目，复用单插件安装的签名/sha256/权限确认链路；
// 包里的任何字段都不会被当成安装来源或授权依据。

const (
	// bundleManifestMaxBytes 单份插件包清单大小上限（bundle.json / 导入链接）。
	bundleManifestMaxBytes = 256 << 10
	// maxBundleMembers 单个插件包最多包含的成员数（防止巨型清单拖慢页面/安装）。
	maxBundleMembers = 64
	// importedBundlesSettingKey 存导入过的插件包 URL 列表（JSON 数组）的 settings 键。
	importedBundlesSettingKey = "market.imported_bundles"
	// importedBundleCacheTTL 导入插件包解析结果的缓存时长（成功）；失败退避 2 分钟，
	// 避免失效链接在每次搜索 / 安装后刷新时都重新卡一次超时。
	importedBundleCacheTTL = 5 * time.Minute
	importedBundleErrorTTL = 2 * time.Minute
	// importedBundleFetchTimeout 单条导入链接拉取超时（同步请求，不能等太久）。
	importedBundleFetchTimeout = 8 * time.Second
	// importedBundleFetchWorkers 列表里并行拉取导入包的上限。
	importedBundleFetchWorkers = 4
	// maxImportedBundles 最多记住的导入插件包数量（防止导入列表无限膨胀拖慢市场）。
	maxImportedBundles = 20
)

// bundleIDPattern 插件包自身 id（与插件 id 规则一致，用于展示与排障）。
var bundleIDPattern = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._-]*$`)

type importedBundleCacheEntry struct {
	item    MarketItem
	fetched time.Time
	ttl     time.Duration
}

// normalizeBundleManifest 校验并清洗一份插件包清单（registry.bundles[] 与 bundle.json 同构）。
// 成员必须是链接形态 {url, minVersion?}；旧的 {id} 形态直接判 ErrPluginBundleInvalid，
// 不按 id 在当前市场清单里猜来源。
func normalizeBundleManifest(m bundleManifest) (bundleManifest, error) {
	m.ID = strings.TrimSpace(m.ID)
	m.Name = strings.TrimSpace(m.Name)
	m.Description = strings.TrimSpace(m.Description)
	m.Author = strings.TrimSpace(m.Author)
	m.Icon = strings.TrimSpace(m.Icon)
	m.Homepage = strings.TrimSpace(m.Homepage)
	if m.ID == "" || !bundleIDPattern.MatchString(m.ID) {
		return bundleManifest{}, fmt.Errorf("%w: 插件包 id 不合法", ErrPluginBundleInvalid)
	}
	if m.Name == "" {
		m.Name = m.ID
	}
	if len(m.Plugins) == 0 {
		return bundleManifest{}, fmt.Errorf("%w: 插件包必须至少包含一个插件", ErrPluginBundleInvalid)
	}
	if len(m.Plugins) > maxBundleMembers {
		return bundleManifest{}, fmt.Errorf("%w: 插件包最多包含 %d 个插件", ErrPluginBundleInvalid, maxBundleMembers)
	}
	seen := make(map[string]bool, len(m.Plugins))
	members := make([]BundleMember, 0, len(m.Plugins))
	for _, raw := range m.Plugins {
		base, fragment, err := memberFragmentID(raw.URL)
		if err != nil {
			return bundleManifest{}, err
		}
		key := base + "#" + fragment
		if seen[key] {
			continue
		}
		seen[key] = true
		members = append(members, BundleMember{
			URL:        raw.URL,
			MinVersion: strings.TrimSpace(raw.MinVersion),
		})
	}
	m.Plugins = members
	return m, nil
}

// parseBundleManifestBytes 解析并校验 bundle.json / 导入链接的响应体。
func parseBundleManifestBytes(raw []byte) (bundleManifest, error) {
	var m bundleManifest
	if err := json.Unmarshal(raw, &m); err != nil {
		return bundleManifest{}, fmt.Errorf("%w: 解析 JSON 失败: %v", ErrPluginBundleInvalid, err)
	}
	return normalizeBundleManifest(m)
}

// bundleMarketItem 把校验过的清单转成市场列表条目（tier 由来源决定，不读自报）。
func bundleMarketItem(b bundleManifest, tier string) MarketItem {
	return MarketItem{
		ID:          b.ID,
		BundleID:    b.ID,
		Kind:        "bundle",
		Name:        b.Name,
		Description: b.Description,
		Author:      b.Author,
		Icon:        b.Icon,
		Homepage:    b.Homepage,
		Tier:        tier,
		Plugins:     append([]BundleMember(nil), b.Plugins...),
		Platforms:   map[string]MarketPlatform{},
	}
}

// normalizeBundleImportURL 校验导入链接并规范化：GitHub blob 链接自动转 raw。
func normalizeBundleImportURL(raw string) (string, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return "", fmt.Errorf("%w: 缺少插件包链接", ErrPluginBundleInvalid)
	}
	u, err := url.Parse(raw)
	if err != nil || (u.Scheme != "http" && u.Scheme != "https") || u.Hostname() == "" {
		return "", fmt.Errorf("%w: 链接必须是 http(s) 地址", ErrPluginBundleInvalid)
	}
	host := strings.ToLower(u.Hostname())
	if host == "github.com" || host == "www.github.com" {
		parts := strings.Split(strings.Trim(u.Path, "/"), "/")
		if len(parts) >= 5 && parts[2] == "blob" {
			// https://github.com/<owner>/<repo>/blob/<ref>/<path> → raw.githubusercontent.com
			return "https://raw.githubusercontent.com/" + parts[0] + "/" + parts[1] + "/" + parts[3] + "/" + strings.Join(parts[4:], "/"), nil
		}
	}
	u.Fragment = ""
	return u.String(), nil
}

// importedBundlePlaceholder 导入的插件包拉取失败时的占位条目：卡片仍留在列表里（带原因 + 可移除），
// 不能因为远端暂时不可用就悄悄消失。
func importedBundlePlaceholder(normalizedURL string, err error) MarketItem {
	sum := sha1.Sum([]byte(normalizedURL))
	return MarketItem{
		ID:              "imported:failed:" + hex.EncodeToString(sum[:6]),
		Kind:            "bundle",
		Name:            normalizedURL,
		Tier:            "imported",
		Source:          normalizedURL,
		Imported:        true,
		SourceRemovable: true,
		Error:           err.Error(),
		Platforms:       map[string]MarketPlatform{},
	}
}

// fetchExternalBundle 拉取并解析一个插件包链接；生产环境（未注入 marketClient）走 SSRF 守卫，
// 重定向逐跳复核（与 InstallFromMarket 的包下载同一口径）。
func (s *pluginService) fetchExternalBundle(ctx context.Context, normalizedURL string) (MarketItem, error) {
	client := s.marketHTTPClient(ctx, importedBundleFetchTimeout)
	if s.marketClient == nil {
		if guardErr := network.CheckURLHost(ctx, normalizedURL); guardErr != nil {
			return MarketItem{}, fmt.Errorf("%w: 插件包链接被拒绝: %v", ErrPluginBundleUnavailable, guardErr)
		}
		guarded := *client
		guarded.CheckRedirect = bundleRedirectGuard
		client = &guarded
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, normalizedURL, nil)
	if err != nil {
		return MarketItem{}, fmt.Errorf("%w: %v", ErrPluginBundleInvalid, err)
	}
	req.Header.Set("Accept", "application/json")
	req.Header.Set("User-Agent", "krss-plugin-market")
	resp, err := client.Do(req)
	if err != nil {
		return MarketItem{}, fmt.Errorf("%w: %v", ErrPluginBundleUnavailable, err)
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return MarketItem{}, fmt.Errorf("%w: 返回 %d", ErrPluginBundleUnavailable, resp.StatusCode)
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, bundleManifestMaxBytes+1))
	if err != nil {
		return MarketItem{}, fmt.Errorf("%w: %v", ErrPluginBundleUnavailable, err)
	}
	if int64(len(body)) > bundleManifestMaxBytes {
		return MarketItem{}, fmt.Errorf("%w: 响应超过大小上限", ErrPluginBundleUnavailable)
	}
	manifest, err := parseBundleManifestBytes(body)
	if err != nil {
		return MarketItem{}, err
	}
	item := bundleMarketItem(manifest, "imported")
	// 导入项用「导入来源命名空间（URL 哈希）+ 清单 id」：既避免撞上官方插件/官方插件包，
	// 也避免两个不同链接发布同 id 清单时互相覆盖/去重丢弃。
	item.ID = importedBundleID(normalizedURL, manifest.ID)
	item.Imported = true
	item.Source = normalizedURL
	item.SourceRemovable = true
	return item, nil
}

// importedBundleID 生成导入插件包的稳定 id：URL 哈希命名空间 + 清单自报 id。
func importedBundleID(normalizedURL, manifestID string) string {
	sum := sha1.Sum([]byte(normalizedURL))
	return "imported:" + hex.EncodeToString(sum[:6]) + ":" + manifestID
}

func normalizeImportedBundleURLList(urls []string) []string {
	out := make([]string, 0, len(urls))
	seen := make(map[string]bool, len(urls))
	for _, raw := range urls {
		u, err := normalizeBundleImportURL(raw)
		if err != nil || seen[u] {
			continue
		}
		seen[u] = true
		out = append(out, u)
	}
	return out
}

func (s *pluginService) importedBundleURLs(ctx context.Context) []string {
	if s.settings == nil {
		return nil
	}
	st, err := s.settings.Get(ctx, importedBundlesSettingKey)
	if err != nil || st == nil || strings.TrimSpace(st.Value) == "" {
		return nil
	}
	var urls []string
	if err := json.Unmarshal([]byte(st.Value), &urls); err != nil {
		slog.Warn("plugin bundle: 导入列表损坏，忽略", "err", err)
		return nil
	}
	return normalizeImportedBundleURLList(urls)
}

func (s *pluginService) saveImportedBundleURLs(ctx context.Context, urls []string) error {
	if s.settings == nil {
		return fmt.Errorf("%w: 当前部署不支持保存导入的插件包", ErrPluginBundleUnavailable)
	}
	body, err := json.Marshal(urls)
	if err != nil {
		return fmt.Errorf("%w: %v", ErrPluginBundleUnavailable, err)
	}
	if err := s.settings.Set(ctx, importedBundlesSettingKey, string(body)); err != nil {
		return fmt.Errorf("%w: 保存导入列表失败: %v", ErrPluginBundleUnavailable, err)
	}
	return nil
}

func (s *pluginService) loadImportedBundle(ctx context.Context, normalizedURL string) MarketItem {
	s.importedMu.Lock()
	if s.importedCache != nil {
		if e, ok := s.importedCache[normalizedURL]; ok && time.Since(e.fetched) < e.ttl {
			item := e.item
			s.importedMu.Unlock()
			return item
		}
	}
	s.importedMu.Unlock()

	item, err := s.fetchExternalBundle(ctx, normalizedURL)
	ttl := importedBundleCacheTTL
	if err != nil {
		item = importedBundlePlaceholder(normalizedURL, err)
		ttl = importedBundleErrorTTL
	}
	s.importedMu.Lock()
	if s.importedCache == nil {
		s.importedCache = map[string]importedBundleCacheEntry{}
	}
	s.importedCache[normalizedURL] = importedBundleCacheEntry{item: item, fetched: time.Now(), ttl: ttl}
	s.importedMu.Unlock()
	return item
}

// bundleRedirectGuard 逐跳复核导入链接重定向（防 302 到回环 / 私网绕过初始校验）。
func bundleRedirectGuard(req *http.Request, via []*http.Request) error {
	if len(via) >= 10 {
		return errors.New("stopped after 10 redirects")
	}
	return network.CheckURLHost(req.Context(), req.URL.String())
}

// importedBundleItems 按记住的 URL 列表并行加载导入的插件包（最新导入的在前）。
// 单条 URL 的拉取互不阻塞，避免一条失效链接拖住整个市场列表。
func (s *pluginService) importedBundleItems(ctx context.Context) []MarketItem {
	urls := s.importedBundleURLs(ctx)
	if len(urls) == 0 {
		return nil
	}
	items := make([]MarketItem, len(urls))
	sem := make(chan struct{}, importedBundleFetchWorkers)
	var wg sync.WaitGroup
	for i, rawURL := range urls {
		wg.Add(1)
		go func(index int, u string) {
			defer wg.Done()
			sem <- struct{}{}
			defer func() { <-sem }()
			items[index] = s.loadImportedBundle(ctx, u)
		}(i, rawURL)
	}
	wg.Wait()
	out := make([]MarketItem, 0, len(items))
	seen := make(map[string]bool, len(items))
	for _, item := range items {
		if seen[item.ID] {
			continue
		}
		seen[item.ID] = true
		out = append(out, item)
	}
	return out
}

// ImportBundle 解析一个插件包链接并记住它：之后每次打开发现列表都会重新拉取（有缓存），
// 卡片带「导入」标记留在列表里，直到用户移除。
func (s *pluginService) ImportBundle(ctx context.Context, rawURL string) (MarketItem, error) {
	normalized, err := normalizeBundleImportURL(rawURL)
	if err != nil {
		return MarketItem{}, err
	}
	if s.settings == nil {
		return MarketItem{}, fmt.Errorf("%w: 当前部署不支持保存导入的插件包", ErrPluginBundleUnavailable)
	}
	urls := s.importedBundleURLs(ctx)
	found := false
	for _, u := range urls {
		if u == normalized {
			found = true
			break
		}
	}
	if !found && len(urls) >= maxImportedBundles {
		return MarketItem{}, fmt.Errorf("%w: 最多保存 %d 个导入的插件包，请先移除不用的", ErrPluginBundleInvalid, maxImportedBundles)
	}
	item, err := s.fetchExternalBundle(ctx, normalized)
	if err != nil {
		return MarketItem{}, err
	}
	if !found {
		urls = append([]string{normalized}, urls...)
	}
	if err := s.saveImportedBundleURLs(ctx, urls); err != nil {
		return MarketItem{}, err
	}
	s.importedMu.Lock()
	if s.importedCache == nil {
		s.importedCache = map[string]importedBundleCacheEntry{}
	}
	s.importedCache[normalized] = importedBundleCacheEntry{item: item, fetched: time.Now(), ttl: importedBundleCacheTTL}
	s.importedMu.Unlock()
	return item, nil
}

// RemoveImportedBundle 只移除记住的导入链接与该卡片，不动任何已安装插件。
func (s *pluginService) RemoveImportedBundle(ctx context.Context, rawURL string) error {
	normalized, err := normalizeBundleImportURL(rawURL)
	if err != nil {
		return err
	}
	urls := s.importedBundleURLs(ctx)
	kept := make([]string, 0, len(urls))
	for _, u := range urls {
		if u != normalized {
			kept = append(kept, u)
		}
	}
	if err := s.saveImportedBundleURLs(ctx, kept); err != nil {
		return err
	}
	// 来源移除后清掉记录里的导入链接：已安装记录仍保留为本地快照，但不再显示「移除来源」。
	if err := s.updateInstalledBundleRecords(ctx, func(records *[]installedBundleRecord) error {
		for i := range *records {
			if (*records)[i].Tier == "imported" && (*records)[i].Source == normalized {
				(*records)[i].Source = ""
			}
		}
		return nil
	}); err != nil {
		slog.Warn("plugin bundle: 清理已安装记录的导入来源失败", "err", err)
	}
	s.importedMu.Lock()
	delete(s.importedCache, normalized)
	s.importedMu.Unlock()
	return nil
}
