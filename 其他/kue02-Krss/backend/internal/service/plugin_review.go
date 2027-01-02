package service

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/url"
	"os"
	"strings"
	"time"
)

// errUnsupportedReviewedVersion reviewed.json 的 version 不是当前支持的 1。
var errUnsupportedReviewedVersion = errors.New("unsupported reviewed.json version")

// 官方审核清单（reviewed.json）机制。
//
// 信任边界：reviewed 标记由宿主按官方仓根目录的 reviewed.json 清单赋值，
// 插件 manifest / registry 自报的审核状态一律不读。清单只覆盖「社区插件里
// 已被官方人工审核过的具体仓库 + 版本」；拉取失败按空清单降级——市场照常可用，
// 所有社区插件视为未审核，绝不让清单拉取失败拖垮整个市场。

// reviewedCacheTTL 审核清单成功后的内存缓存时长：与市场缓存口径一致（5 分钟），
// 避免每次打开插件页都打 GitHub；清单更新不会长期陈旧。
const reviewedCacheTTL = 5 * time.Minute

// reviewedFailCacheTTL 审核清单拉取失败后的短缓存时长：避免离线 / 官方仓临时
// 不可用时每个请求都重试一轮网络，但 30 秒后会重新尝试。
const reviewedFailCacheTTL = 30 * time.Second

// reviewedMaxBytes 单个 reviewed.json 上限，防止异常大文件占内存。
const reviewedMaxBytes = 1 << 20

// reviewedEntry reviewed.json 里的一条审核记录：repo（owner/repo，大小写不敏感）
// + id + 该仓库下已审核通过的版本列表。三者同时命中才算「已审核」。
type reviewedEntry struct {
	Repo     string   `json:"repo"`
	ID       string   `json:"id"`
	Versions []string `json:"versions"`
}

// reviewedBundleEntry reviewed.json 里的一条插件包审核记录：repo（大小写不敏感）+ 包原始 id 精确匹配。
// 包不带版本列表：审核清单覆盖的是「这个仓库的这个包」，与具体版本无关。
type reviewedBundleEntry struct {
	Repo string `json:"repo"`
	ID   string `json:"id"`
}

// reviewedList 解析后的审核清单（进程内缓存形态）。
type reviewedList struct {
	entries       []reviewedEntry
	bundleEntries []reviewedBundleEntry
	fetched       time.Time
	failed        bool
}

// reviewedFileNames 仓库根目录里可能被当成「清单文件」的名字（repo 推导时识别路径用）。
var reviewedRepoFileNames = map[string]bool{
	"registry.json": true,
	"reviewed.json": true,
	"readme.md":     true,
	"plugin.json":   true,
}

// reviewedJSON 官方仓 reviewed.json 顶层结构。
type reviewedJSON struct {
	Plugins []reviewedEntry       `json:"plugins"`
	Bundles []reviewedBundleEntry `json:"bundles"`
	Version int                   `json:"version"`
}

// reviewedURLForRegistry 由官方 registry.json 地址推导同目录的 reviewed.json 地址：
// 把路径末段的 registry.json 文件名替换为 reviewed.json；末段不是已知清单文件时
// 直接在其目录下补 reviewed.json。
func reviewedURLForRegistry(registryURL string) string {
	registryURL = strings.TrimSpace(registryURL)
	if registryURL == "" {
		return ""
	}
	u, err := url.Parse(registryURL)
	if err != nil {
		return ""
	}
	segs := strings.Split(strings.Trim(u.Path, "/"), "/")
	if len(segs) == 0 {
		return ""
	}
	last := segs[len(segs)-1]
	if strings.EqualFold(last, "registry.json") || reviewedRepoFileNames[strings.ToLower(last)] {
		segs[len(segs)-1] = "reviewed.json"
	} else {
		segs = append(segs, "reviewed.json")
	}
	u.Path = strings.Join(segs, "/")
	return u.String()
}

// parseReviewedList 解析 reviewed.json 原始字节；仅接受 version==1，其它版本按错误降级；
// 坏条目跳过，空文件返回空清单。
func parseReviewedList(raw []byte) ([]reviewedEntry, []reviewedBundleEntry, error) {
	var parsed reviewedJSON
	if err := json.Unmarshal(raw, &parsed); err != nil {
		return nil, nil, err
	}
	if parsed.Version != 1 {
		return nil, nil, fmt.Errorf("%w: %d", errUnsupportedReviewedVersion, parsed.Version)
	}
	out := make([]reviewedEntry, 0, len(parsed.Plugins))
	for _, e := range parsed.Plugins {
		e.Repo = strings.TrimSpace(e.Repo)
		e.ID = strings.TrimSpace(e.ID)
		if e.Repo == "" || e.ID == "" {
			continue // repo 为空视为未审核，条目直接忽略
		}
		out = append(out, e)
	}
	bundles := make([]reviewedBundleEntry, 0, len(parsed.Bundles))
	for _, e := range parsed.Bundles {
		e.Repo = strings.TrimSpace(e.Repo)
		e.ID = strings.TrimSpace(e.ID)
		if e.Repo == "" || e.ID == "" {
			continue
		}
		bundles = append(bundles, e)
	}
	return out, bundles, nil
}

// reviewedMatches 判定某条目是否命中审核清单：repo（大小写不敏感）+ id + 版本
// 三者同时命中；只按 id 不算命中。repo 为空直接返回未审核。
func reviewedMatches(entries []reviewedEntry, repo, id, version string) bool {
	repo = strings.TrimSpace(repo)
	id = strings.TrimSpace(id)
	version = strings.TrimSpace(version)
	if repo == "" || id == "" {
		return false
	}
	for _, e := range entries {
		if !strings.EqualFold(e.Repo, repo) || e.ID != id {
			continue
		}
		for _, v := range e.Versions {
			if strings.TrimSpace(v) == version {
				return true
			}
		}
	}
	return false
}

// reviewedMatchesBundle 判定插件包是否命中审核清单：仅 community 包参与；
// repo 大小写不敏感匹配来源仓库，id 与清单自报的包原始 id（BundleID）精确匹配。
// 官方包恒为未审核；repo 或 bundleID 为空直接返回未审核。
func reviewedMatchesBundle(entries []reviewedBundleEntry, repo, bundleID string) bool {
	repo = strings.TrimSpace(repo)
	bundleID = strings.TrimSpace(bundleID)
	if repo == "" || bundleID == "" {
		return false
	}
	for _, e := range entries {
		if strings.EqualFold(e.Repo, repo) && e.ID == bundleID {
			return true
		}
	}
	return false
}

// repoFromSource 从安装来源（registry 地址 / GitHub 仓 html_url / 原始文件地址）
// 推导 owner/repo。解析不出返回空串（= 未审核，保守口径）。
//
// 覆盖形态：
//   - https://github.com/<owner>/<repo>(/tree/...)
//   - https://raw.githubusercontent.com/<owner>/<repo>/<branch>/registry.json
//   - KRSS_PLUGIN_RAW_BASE 同构的自建镜像路径 /<owner>/<repo>/<branch>/registry.json
//   - 任意额外 registry 源 URL，路径含 owner/repo/<branch>/<清单文件> 语义
func repoFromSource(source string) string {
	source = strings.TrimSpace(source)
	if source == "" {
		return ""
	}
	u, err := url.Parse(source)
	if err != nil {
		return ""
	}
	segs := strings.Split(strings.Trim(u.Path, "/"), "/")
	if len(segs) < 2 {
		return ""
	}
	owner, repo := segs[0], segs[1]
	if owner == "" || repo == "" || owner == "." || owner == ".." || repo == "." || repo == ".." {
		return ""
	}
	host := strings.ToLower(u.Host)
	// GitHub 系地址（含 github.com / raw.githubusercontent.com）：路径前两段即 owner/repo。
	if strings.Contains(host, "github.com") {
		return normalizeRepo(owner, repo)
	}
	// 非 GitHub 源：末段是已知清单文件，或路径至少三段（/owner/repo/branch/...），
	// 才认前两段为 owner/repo，避免把纯文件名路径误当仓库。
	last := segs[len(segs)-1]
	if reviewedRepoFileNames[strings.ToLower(last)] || len(segs) >= 3 {
		return normalizeRepo(owner, repo)
	}
	return ""
}

// normalizeRepo 规范化 owner/repo：去空白、拒绝段内出现路径分隔符。
func normalizeRepo(owner, repo string) string {
	owner = strings.TrimSpace(owner)
	repo = strings.TrimSpace(repo)
	if owner == "" || repo == "" || strings.ContainsAny(owner, "/\\") || strings.ContainsAny(repo, "/\\") {
		return ""
	}
	return owner + "/" + repo
}

// loadReviewed 取审核清单（带实例级缓存：成功 5 分钟、失败 30 秒短 TTL）。
// 过期后有旧清单时立即返回旧值并在后台刷新一次（stale-while-revalidate），
// 不让审核清单拉取阻塞打开插件页。缓存按 pluginService 实例隔离，互斥锁保证并发安全。
// 任何失败都返回空清单，调用方据此把社区插件标为未审核，不报错。
func (s *pluginService) loadReviewed(ctx context.Context) reviewedList {
	for {
		s.reviewedMu.Lock()
		if l := s.reviewedCache; l != nil {
			ttl := reviewedCacheTTL
			if l.failed {
				ttl = reviewedFailCacheTTL
			}
			if time.Since(l.fetched) < ttl {
				cp := *l
				s.reviewedMu.Unlock()
				return cp
			}
			// 过期但有旧清单：立即返回旧值，后台刷新一次。
			cp := *l
			if !s.reviewedRefreshing {
				s.reviewedRefreshing = true
				s.reviewedMu.Unlock()
				go func() {
					list := s.fetchReviewedList(context.WithoutCancel(ctx))
					s.reviewedMu.Lock()
					if list.failed && s.reviewedCache != nil {
						// 后台刷新失败保留旧清单（只把 fetched 推后并标 failed，30 秒后再试），
						// 不能拿失败的空清单覆盖仍可用的审核结果。
						prev := *s.reviewedCache
						prev.fetched = list.fetched
						prev.failed = true
						s.reviewedCache = &prev
					} else {
						s.reviewedCache = &list
					}
					s.reviewedRefreshing = false
					s.reviewedMu.Unlock()
				}()
				return cp
			}
			s.reviewedMu.Unlock()
			return cp
		}
		// 冷启动（没有缓存）：singleflight，别的请求正在拉就等它，不重复出网。
		if s.reviewedInflight != nil {
			wait := s.reviewedInflight
			s.reviewedMu.Unlock()
			select {
			case <-wait:
				continue
			case <-ctx.Done():
				// 等的人自己取消了就立刻返回（失败的临时结果），不陪着等完。
				return reviewedList{failed: true}
			}
		}
		done := make(chan struct{})
		s.reviewedInflight = done
		s.reviewedMu.Unlock()

		// leader 用不随调用方取消的 ctx（客户端断开不该让同时等待的其他请求拿到失败空清单）；
		// 出网 client 自带 10s 超时兜底。
		list := s.fetchReviewedList(context.WithoutCancel(ctx))

		s.reviewedMu.Lock()
		s.reviewedCache = &list
		if s.reviewedInflight == done {
			s.reviewedInflight = nil
		}
		s.reviewedMu.Unlock()
		close(done)
		return list
	}
}

// reviewedListURL 审核清单地址：KRSS_PLUGIN_REVIEWED_URL 显式覆盖（自建审核清单 / 本地预览）
// > 第一个官方 registry 源同目录推导。
func (s *pluginService) reviewedListURL() string {
	if u := strings.TrimSpace(os.Getenv("KRSS_PLUGIN_REVIEWED_URL")); u != "" {
		return u
	}
	urls := s.marketRegistryURLs()
	if len(urls) == 0 {
		return ""
	}
	return reviewedURLForRegistry(urls[0])
}

// fetchReviewedList 实拉一次审核清单：地址由 reviewedListURL 决定。
// 拉取 / 解析失败返回 failed=true 的空清单（降级，不向上抛错）。
func (s *pluginService) fetchReviewedList(ctx context.Context) reviewedList {
	out := reviewedList{fetched: time.Now()}
	reviewedURL := s.reviewedListURL()
	if reviewedURL == "" {
		out.failed = true
		return out
	}
	client := s.marketHTTPClient(ctx, 10*time.Second)
	resp, _, err := doWithGitHubMirrors(ctx, client, reviewedURL, map[string]string{
		"Cache-Control": "no-cache",
		"Pragma":        "no-cache",
		"User-Agent":    "krss-plugin-review",
	})
	if err != nil {
		slog.Warn("plugin review: 审核清单拉取失败，按未审核降级", "url", reviewedURL, "err", err)
		out.failed = true
		return out
	}
	defer func() { _ = resp.Body.Close() }()
	raw, err := io.ReadAll(io.LimitReader(resp.Body, reviewedMaxBytes+1))
	if err != nil || int64(len(raw)) > reviewedMaxBytes {
		slog.Warn("plugin review: 审核清单读取失败，按未审核降级", "url", reviewedURL, "err", err)
		out.failed = true
		return out
	}
	entries, bundleEntries, err := parseReviewedList(raw)
	if err != nil {
		if errors.Is(err, errUnsupportedReviewedVersion) {
			slog.Warn("plugin review: 审核清单版本不受支持，按未审核降级", "url", reviewedURL, "err", err)
		} else {
			slog.Warn("plugin review: 审核清单解析失败，按未审核降级", "url", reviewedURL, "err", err)
		}
		out.failed = true
		return out
	}
	out.entries = entries
	out.bundleEntries = bundleEntries
	return out
}

// annotateMarketReviewed 给市场条目回填 reviewed 标记：插件按 repo+id+版本比对，
// 插件包按 community + repo + 包原始 id 比对；成员插件的 reviewed 由解析链路回填。
func annotateMarketReviewed(items []MarketItem, list reviewedList) {
	for i := range items {
		if items[i].Kind == "bundle" {
			items[i].Reviewed = items[i].Tier == tierCommunity &&
				reviewedMatchesBundle(list.bundleEntries, items[i].Repo, items[i].BundleID)
			continue
		}
		items[i].Reviewed = reviewedMatches(list.entries, items[i].Repo, items[i].ID, items[i].Version)
	}
}

// rawBaseFromEnv topic 仓原始文件根地址的环境变量入口（KRSS_PLUGIN_RAW_BASE）。
// 显式配置的 s.marketRawBase 优先级高于环境变量；两者都缺省回内置默认。
func (s *pluginService) resolveRawBase() string {
	if b := strings.TrimSpace(s.marketRawBase); b != "" {
		return b
	}
	if b := strings.TrimSpace(os.Getenv("KRSS_PLUGIN_RAW_BASE")); b != "" {
		return b
	}
	return defaultGitHubRawBase
}
