//go:generate mockgen -source=$GOFILE -destination=mock/$GOFILE -package=mock
package service

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"errors"
	"fmt"
	"image"
	_ "image/gif"
	_ "image/jpeg"
	_ "image/png"
	"io"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"time"

	"github.com/mmcdole/gofeed"
	"golang.org/x/net/html"
	"golang.org/x/sync/errgroup"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/config"
	"krss/backend/internal/repository"
	"krss/backend/pkg/logger"
	"krss/backend/pkg/network"
)

const (
	iconTimeout        = 30 * time.Second
	maxConcurrentIcons = 4 // Concurrent icon fetch limit

	// 25-2：站点首页 HTML 只用来找 <link rel="icon"> 声明的图标，给它一个更短的超时 ——
	// 这条兜底不该把整轮回填拖住（拿不到就直接落到 Google / DuckDuckGo）。
	htmlIconTimeout = 10 * time.Second
	// 首页最多读这么多字节再解析（图标声明都在 <head> 里）
	htmlIconScanBytes = 512 * 1024

	// 异步图标队列：把「刷新后补图标」移出刷新热路径。
	// 队列满时非阻塞丢弃（图标只是锦上添花，不值得反压刷新）；去重同一 feedID 的在途任务。
	iconEnqueueBuffer = 256
	iconWorkerCount   = 3
	iconWorkerTimeout = 30 * time.Second
)

type IconService interface {
	// FetchAndSaveIcon downloads and saves the icon locally
	// Returns relative path like "example.com.ico" or "example.com.png" based on domain and detected format
	FetchAndSaveIcon(ctx context.Context, feedImageURL, siteURL string) (string, error)
	// FetchAndSaveIconForFeed 同上，但按这条订阅生效的代理出网（订阅 → 文件夹父级链 → 全局）。
	// 返回 (主图标文件名, 小徽标文件名, error)；徽标为空串表示没有小徽标。
	FetchAndSaveIconForFeed(ctx context.Context, feedID int64, feedImageURL, siteURL string) (string, string, error)
	// EnqueueIconFetch 把「刷新后补图标」丢进异步有界队列：同一 feedID 在途去重、
	// 队列满时非阻塞丢弃。调用方不再同步等待下载，刷新热路径因此不再被图标拖慢。
	EnqueueIconFetch(feedID int64, imageURL, siteURL string)
	// Close 优雅关闭异步图标队列：停止接收新任务并等待在途任务退出，可重复调用。
	Close()
	// EnsureIcon checks if the icon file exists, re-downloads if missing
	EnsureIcon(ctx context.Context, iconPath, siteURL string) error
	// EnsureIconForFeed 同上，但按这条订阅生效的代理出网
	EnsureIconForFeed(ctx context.Context, feedID int64, iconPath, siteURL string) error
	// EnsureIconByFeedID checks if icon exists, fetches feed's siteURL and re-downloads if missing
	EnsureIconByFeedID(ctx context.Context, feedID int64, iconPath string) error
	// BackfillIcons fetches icons for all feeds that don't have one
	BackfillIcons(ctx context.Context) error
	// RefreshProviderIcons 重新询问 FeedIconProvider 插件（如插件设置变更后）并同步主图标 / 小徽标。
	RefreshProviderIcons(ctx context.Context) error
	// GetIconPath returns the full path for an icon file
	GetIconPath(filename string) string
	// SaveRemoteIcon 校验同步源插件提供的远端图标字节并写入本地图标存储，
	// 返回确定性文件名 remote-<hash>.<ext>（哈希取自内容，供后续同步跳过重复传输）。
	SaveRemoteIcon(feedID int64, hash, mimeType string, data []byte) (string, error)
	// RemoteIconHash 若 iconPath 是仍存在的远端图标文件则返回其内容哈希，否则返回空串。
	RemoteIconHash(iconPath string) string
	// ClearAllIcons deletes all icon files and clears icon_path in database
	ClearAllIcons(ctx context.Context) (int64, error)
}

type iconService struct {
	dataDir       string
	feeds         repository.FeedRepository
	clientFactory *network.ClientFactory
	anubis        AnubisSolver
	// plugins 可选：接上后，FeedIconProvider 插件可为订阅提供专用图标 URL（如 GitHub 头像）。
	plugins *plugin.Registry

	// 异步图标队列（见 EnqueueIconFetch / Close）
	queue     chan iconJob
	pending   sync.Map // map[int64]struct{}：在途去重
	workers   sync.WaitGroup
	done      chan struct{}
	closeOnce sync.Once
}

// iconJob 是一条待抓图标的订阅。
type iconJob struct {
	feedID   int64
	imageURL string
	siteURL  string
}

// IconServiceOption 是 NewIconService 的函数式选项，避免为了新依赖改动所有既有调用点。
type IconServiceOption func(*iconService)

// WithPluginRegistry 注入插件注册表，启用 FeedIconProvider 扩展点。
func WithPluginRegistry(r *plugin.Registry) IconServiceOption {
	return func(s *iconService) { s.plugins = r }
}

func NewIconService(dataDir string, feeds repository.FeedRepository, clientFactory *network.ClientFactory, anubisSolver AnubisSolver, opts ...IconServiceOption) IconService {
	s := &iconService{
		dataDir:       dataDir,
		feeds:         feeds,
		clientFactory: clientFactory,
		anubis:        anubisSolver,
	}
	for _, opt := range opts {
		opt(s)
	}
	s.queue = make(chan iconJob, iconEnqueueBuffer)
	s.done = make(chan struct{})
	s.workers.Add(iconWorkerCount)
	for i := 0; i < iconWorkerCount; i++ {
		go s.iconWorker()
	}
	return s
}

// EnqueueIconFetch 把一条订阅的图标抓取投递到异步队列（去重、非阻塞）。
// 关闭后变为空操作；队列满时丢弃并记录日志，绝不阻塞刷新热路径。
func (s *iconService) EnqueueIconFetch(feedID int64, imageURL, siteURL string) {
	select {
	case <-s.done:
		return
	default:
	}
	if _, loaded := s.pending.LoadOrStore(feedID, struct{}{}); loaded {
		return // 同一订阅已在途，避免重复下载
	}
	select {
	case s.queue <- iconJob{feedID: feedID, imageURL: imageURL, siteURL: siteURL}:
	default:
		s.pending.Delete(feedID)
		logger.Warn("icon fetch queue full, dropping", "module", "service", "action", "icon", "resource", "feed", "result", "dropped", "feed_id", feedID)
	}
}

func (s *iconService) iconWorker() {
	defer s.workers.Done()
	for {
		// 关停后优先退出：不再处理队列里残留的任务，保证 Close 能及时收尾。
		select {
		case <-s.done:
			return
		default:
		}
		select {
		case <-s.done:
			return
		case job := <-s.queue:
			// 出队后再确认一次关停状态，避免在 Close 之后仍发起抓取。
			select {
			case <-s.done:
				s.pending.Delete(job.feedID)
				return
			default:
			}
			s.processIconJob(job)
			s.pending.Delete(job.feedID)
		}
	}
}

func (s *iconService) processIconJob(job iconJob) {
	ctx, cancel := context.WithTimeout(context.Background(), iconWorkerTimeout)
	defer cancel()
	iconPath, badgePath, err := s.FetchAndSaveIconForFeed(ctx, job.feedID, job.imageURL, job.siteURL)
	if err != nil {
		logger.Warn("async icon fetch failed", "module", "service", "action", "icon", "resource", "feed", "result", "failed", "feed_id", job.feedID, "error", err)
		return
	}
	if iconPath == "" {
		return
	}
	if err := s.feeds.UpdateIconPath(ctx, job.feedID, iconPath); err != nil {
		logger.Warn("async icon update path failed", "module", "service", "action", "icon", "resource", "feed", "result", "failed", "feed_id", job.feedID, "error", err)
	}
	if err := s.feeds.UpdateIconBadgePath(ctx, job.feedID, badgePath); err != nil {
		logger.Warn("async icon update badge path failed", "module", "service", "action", "icon", "resource", "feed", "result", "failed", "feed_id", job.feedID, "error", err)
	}
}

// Close 停止接收新任务、丢弃未处理的排队任务并等待在途任务退出；可重复调用。
func (s *iconService) Close() {
	s.closeOnce.Do(func() {
		// 先关闭 done：Enqueue 变为空操作，worker 也在下次循环优先退出。
		close(s.done)
		// 丢弃尚未出队的任务（关停后不再抓取），避免残留 pending 并使 Close 迅速收尾。
		for {
			select {
			case job := <-s.queue:
				s.pending.Delete(job.feedID)
			default:
				s.workers.Wait()
				return
			}
		}
	})
}

// supportedIconExts lists all supported icon extensions
var supportedIconExts = []string{".png", ".ico", ".svg", ".jpg", ".jpeg", ".gif"}

// findExistingIcon checks if an icon already exists for the given base name (without extension)
// Returns the full filename if found, empty string otherwise
func (s *iconService) findExistingIcon(baseName string) string {
	for _, ext := range supportedIconExts {
		filename := baseName + ext
		fullPath := filepath.Join(s.dataDir, "icons", filename)
		if _, err := os.Stat(fullPath); err == nil {
			return filename
		}
	}
	return ""
}

// providerIconTimeout 单家 FeedIconProvider 的单次判定预算。
// GitHub 头像等插件可能需要经由宿主代抓调用 GitHub API 扫仓库，1s 不够；图标抓取本身
// 全程走异步队列 / 启动回填 / 设置保存后的有界刷新，不会阻塞刷新热路径。
const providerIconTimeout = 8 * time.Second

// providerIconDownloadTimeout 插件主图标 / 小徽标单次下载预算：插件给的 URL 可能指向已失效的
// 外部站点，不能按通用 iconTimeout 拖满 30 秒；超时后主图标可立即退回另一头像作为主图标。
const providerIconDownloadTimeout = 10 * time.Second

// resolveProviderIcon 询问已启用的 FeedIconProvider 插件，返回该订阅的主图标 URL 与可选小徽标 URL；
// 没有 provider 认领则两者都为空串。出错只记日志并继续下一家，绝不影响主流程。
func (s *iconService) resolveProviderIcon(ctx context.Context, feed model.Feed, haveFeed bool) (iconURL, badgeURL string) {
	if !haveFeed || s.plugins == nil {
		return "", ""
	}
	for _, np := range s.plugins.FeedIconProviders() {
		pctx, cancel := context.WithTimeout(ctx, providerIconTimeout)
		var res plugin.FeedIconResult
		var perr error
		if bp, ok := np.Provider.(plugin.FeedIconWithBadgeProvider); ok {
			res, perr = bp.FeedIconWithBadge(pctx, feed)
		} else {
			res.Icon, perr = np.Provider.FeedIcon(pctx, feed)
		}
		cancel()
		if perr != nil {
			logger.Debug("icon provider failed", "module", "service", "action", "fetch", "resource", "icon", "plugin", np.PluginID, "feed_id", feed.ID, "error", perr)
			continue
		}
		iconURL = strings.TrimSpace(res.Icon)
		badgeURL = strings.TrimSpace(res.BadgeIcon)
		if iconURL == "" {
			continue
		}
		if badgeURL == iconURL {
			badgeURL = ""
		}
		return iconURL, badgeURL
	}
	return "", ""
}

// iconPathMatchesURL 判断已存的图标文件名是否就是该 URL 的 hash 落盘文件（且文件仍在）。
// url 为空时，只有当前也为空才算匹配。
func (s *iconService) iconPathMatchesURL(iconPath *string, iconURL string) bool {
	iconURL = strings.TrimSpace(iconURL)
	current := ""
	if iconPath != nil {
		current = strings.TrimSpace(*iconPath)
	}
	if iconURL == "" {
		return current == ""
	}
	if current == "" {
		return false
	}
	sum := sha256.Sum256([]byte(iconURL))
	base := filepath.Base(current)
	currentBase := strings.TrimSuffix(base, filepath.Ext(base))
	if currentBase != hex.EncodeToString(sum[:8]) {
		return false
	}
	_, err := os.Stat(filepath.Join(s.dataDir, "icons", base))
	return err == nil
}

// ensureProviderBadgeFile 把插件给的小徽标 URL 下载为 hash 命名的图标文件并返回文件名。
// 已有同名文件直接复用；下载或格式校验失败只记日志返回空串（徽标是锦上添花，不阻塞主图标）。
func (s *iconService) ensureProviderBadgeFile(ctx context.Context, feedID int64, badgeURL, primaryURL string) string {
	badgeURL = strings.TrimSpace(badgeURL)
	if badgeURL == "" || badgeURL == strings.TrimSpace(primaryURL) {
		return ""
	}
	sum := sha256.Sum256([]byte(badgeURL))
	base := hex.EncodeToString(sum[:8])
	if existing := s.findExistingIcon(base); existing != "" {
		return existing
	}
	dctx, cancel := context.WithTimeout(ctx, providerIconDownloadTimeout)
	result, _, lastErr := s.tryDownloadIconURLs(dctx, []string{badgeURL}, feedID)
	cancel()
	if result == nil {
		logger.Debug("plugin badge icon download failed", "module", "service", "action", "fetch", "resource", "icon", "feed_id", feedID, "error", lastErr)
		return ""
	}
	badgePath := base + "." + result.format.ext
	fullPath := filepath.Join(s.dataDir, "icons", badgePath)
	if _, err := os.Stat(fullPath); err == nil {
		return badgePath
	}
	if err := os.MkdirAll(filepath.Dir(fullPath), 0755); err != nil {
		logger.Debug("plugin badge icon create dir failed", "module", "service", "action", "save", "resource", "icon", "feed_id", feedID, "error", err)
		return ""
	}
	if err := os.WriteFile(fullPath, result.data, 0644); err != nil {
		logger.Debug("plugin badge icon write failed", "module", "service", "action", "save", "resource", "icon", "feed_id", feedID, "error", err)
		return ""
	}
	return badgePath
}

// FetchAndSaveIcon 不带来源信息（凑不齐 feed 的老调用点）：走全局代理。
func (s *iconService) FetchAndSaveIcon(ctx context.Context, feedImageURL, siteURL string) (string, error) {
	iconPath, _, err := s.FetchAndSaveIconForFeed(ctx, 0, feedImageURL, siteURL)
	return iconPath, err
}

// resolveIconSite 决定「图标该向哪个站点要」。
//
// 28-1 的根因：以前这里直接把 siteURL 透传下去，而调用点（feed_service.Add / refresh_service）在
// site_url 还没回填时会把**订阅地址本身**当 siteURL（feed_service.go:191「Use feed URL as fallback」）。
// 对 RSSHub 订阅来说那就是 RSSHub 实例的地址，于是：
//   - 文件名算成 `rsshub.wxhdj.xyz.png`（实例域名，不是频道）
//   - 第 2 条候选「站点 /favicon.ico」直接命中实例自己的 logo
//
// 25 条不同订阅因此共用同一个图标文件，看上去就是「这些源没有图标」。
//
// 现在分两步：
//  1. 先把地址反解成**真实站点**：site_url 若指向 RSSHub/聚合实例，就从订阅路由（路径）反解上游站点。
//  2. site_url 为空时，拿订阅地址自己按同样的路由表反解。
//
// 反解不出就返回空 —— 这时宁可不抓，也不要拿聚合实例的 logo 冒充订阅图标
// （与前端 feed-site.ts 的同一条口径：RSSHub 的 origin 是实例，不是主页）。
func (s *iconService) resolveIconSite(ctx context.Context, feedID int64, siteURL string) string {
	siteURL = strings.TrimSpace(siteURL)
	if siteURL != "" {
		if resolved := resolveRealSiteFromURL(siteURL); resolved != "" {
			return resolved
		}
		// 是个普通站点（不是 RSSHub）→ 就用它
		if !isAggregatorHost(siteURL) {
			return siteURL
		}
		// 是 RSSHub 但这条路由认不出来：退回订阅地址反解一次，再不行就空
	}

	if feedID <= 0 {
		return ""
	}
	feed, err := s.feeds.GetByID(ctx, feedID)
	if err != nil || strings.TrimSpace(feed.URL) == "" {
		return ""
	}
	return resolveRealSiteFromURL(feed.URL)
}

// isAggregatorHost 判这个地址是不是「RSSHub 这类聚合实例」—— 它们转发内容，但自己不是内容来源的站点。
func isAggregatorHost(rawURL string) bool {
	parsed, err := url.Parse(strings.TrimSpace(rawURL))
	if err != nil || parsed.Hostname() == "" {
		return false
	}
	return strings.Contains(strings.ToLower(parsed.Hostname()), "rsshub")
}

// resolveRealSiteFromURL 按 RSSHub 路由反解上游站点；不是聚合实例则原样返回（规范化后）。
// 表跟前端 src/lib/feed-site.ts 保持一致，只认「路径结构固定」的那几家，其余一律不猜。
func resolveRealSiteFromURL(rawURL string) string {
	rawURL = strings.TrimSpace(rawURL)
	parsed, err := url.Parse(rawURL)
	if err != nil || parsed.Hostname() == "" {
		return ""
	}

	if !isAggregatorHost(rawURL) {
		return rawURL
	}

	// 订阅地址常带 RSSHub 的 key 等查询参数，只看路径
	path := parsed.Path
	for _, rule := range rsshubRouteRules {
		if m := rule.re.FindStringSubmatch(path); m != nil {
			if resolved := rule.resolve(m); resolved != "" {
				return resolved
			}
		}
	}
	return "" // 是 RSSHub，但认不出上游站点 —— 别退回 origin（那是实例自己）
}

type rsshubRouteRule struct {
	re      *regexp.Regexp
	resolve func(m []string) string
}

// derefSiteURL 取可空的 site_url 字段（库里是 *string）。
func derefSiteURL(p *string) string {
	if p == nil {
		return ""
	}
	return *p
}

// hostOf 取地址里的主机名（小写）；解析不出来返回空。
func hostOf(rawURL string) string {
	parsed, err := url.Parse(strings.TrimSpace(rawURL))
	if err != nil {
		return ""
	}
	return strings.ToLower(parsed.Hostname())
}

// iconFileHost 从图标文件名里取出它对应的站点主机名（`t.me.png` → `t.me`）。
// 哈希命名的文件（RSS 头像那条路）没有主机名，返回空 —— 那是按 URL 存的，本来就对。
func iconFileHost(iconPath string) string {
	iconPath = filepath.Base(strings.TrimSpace(iconPath))
	if isHashFilename(iconPath) {
		return ""
	}
	for _, ext := range supportedIconExts {
		if strings.HasSuffix(iconPath, ext) {
			return strings.ToLower(strings.TrimSuffix(iconPath, ext))
		}
	}
	return ""
}

// RSSHub 路由反解表：路径 → 上游真实站点。顺序无关（各自正则互斥）。
var rsshubRouteRules = []rsshubRouteRule{
	{re: regexp.MustCompile(`^/twitter/user/([^/]+)`), resolve: func(m []string) string { return "https://x.com/" + m[1] }},
	{re: regexp.MustCompile(`^/twitter/keyword/([^/]+)`), resolve: func(m []string) string {
		return "https://x.com/search?q=" + url.QueryEscape(m[1])
	}},
	{re: regexp.MustCompile(`^/telegram/channel/([^/]+)`), resolve: func(m []string) string { return "https://t.me/" + m[1] }},
	{re: regexp.MustCompile(`^/telegram/user/([^/]+)`), resolve: func(m []string) string { return "https://t.me/" + m[1] }},
	{re: regexp.MustCompile(`^/weibo/user/([^/]+)`), resolve: func(m []string) string { return "https://weibo.com/u/" + m[1] }},
	{re: regexp.MustCompile(`^/bilibili/user/(?:video|dynamic)/([^/]+)`), resolve: func(m []string) string {
		return "https://space.bilibili.com/" + m[1]
	}},
	{re: regexp.MustCompile(`^/zhihu/(?:people/)?(?:activities|posts)/([^/]+)`), resolve: func(m []string) string {
		return "https://www.zhihu.com/people/" + m[1]
	}},
	{re: regexp.MustCompile(`^/youtube/(user|channel)/([^/]+)`), resolve: func(m []string) string {
		return "https://www.youtube.com/" + m[1] + "/" + m[2]
	}},
	{re: regexp.MustCompile(`^/github/(?:repos|issue|pull)/([^/]+)(?:/([^/]+))?`), resolve: func(m []string) string {
		if m[2] != "" {
			return "https://github.com/" + m[1] + "/" + m[2]
		}
		return "https://github.com/" + m[1]
	}},
	{re: regexp.MustCompile(`^/xiaohongshu/user/([^/]+)`), resolve: func(m []string) string {
		return "https://www.xiaohongshu.com/user/profile/" + m[1]
	}},
	{re: regexp.MustCompile(`^/douyin/user/([^/]+)`), resolve: func(m []string) string { return "https://www.douyin.com/user/" + m[1] }},
	{re: regexp.MustCompile(`^/jike/user/([^/]+)`), resolve: func(m []string) string { return "https://web.okjike.com/u/" + m[1] }},
}

// FetchAndSaveIconForFeed 按来源（订阅）取代理抓图标：订阅 → 文件夹父级链 → 全局。
// feedID <= 0 时退回全局那份（老行为）。
//
// 候选顺序（28-1 起，见 resolveIconSite）：
//  1. RSS 自带的 <image>（Telegram 的频道头像就是它）
//  2. **真实站点**（site_url / RSSHub 路由反解出的上游主页）的 favicon.ico → 首页 <link rel=icon>
//  3. Google / DuckDuckGo favicon 服务（同样只打真实站点）
//
// **绝不拿 RSSHub 实例自己的 favicon 当订阅图标** —— 那会让几十条不同订阅共用同一个文件，
// 表现就是「一堆源看起来都没图标」（28-1：25/74 条共用 rsshub.wxhdj.xyz.png）。
func (s *iconService) FetchAndSaveIconForFeed(ctx context.Context, feedID int64, feedImageURL, siteURL string) (string, string, error) {
	var feed model.Feed
	haveFeed := false
	// 同步源插件写入的远端图标优先：通用 favicon / 插件头像抓取不得覆盖它。
	if feedID > 0 && s.feeds != nil {
		if f, err := s.feeds.GetByID(ctx, feedID); err == nil {
			feed = f
			haveFeed = true
			// 通用插件徽标（FeedBadgeProvider）：每次图标抓取顺带按订阅重算并缓存。
			s.updateFeedBadges(ctx, feed)
			if feed.IconPath != nil {
				if hash := s.RemoteIconHash(*feed.IconPath); hash != "" {
					return *feed.IconPath, "", nil
				}
			}
		}
	}
	feedImageURL = strings.TrimSpace(feedImageURL)
	// 插件头像优先于 RSS 自带 image：插件（如 GitHub 头像）为这条订阅提供了图标 URL 就用它，
	// 后续复用现有的 hash 命名与下载流程，不另写下载逻辑。可选小徽标一并返回。
	pluginIconURL, pluginBadgeURL := s.resolveProviderIcon(ctx, feed, haveFeed)
	if pluginIconURL != "" {
		feedImageURL = pluginIconURL
	}
	return s.fetchAndSaveIconForFeedResolved(ctx, feedID, feedImageURL, siteURL, pluginBadgeURL, pluginIconURL != "")
}

// fetchAndSaveIconForFeedResolved 是 FetchAndSaveIconForFeed 的落盘核心：调用方已解析好主图标 URL
// 与可选小徽标 URL（插件路径下 pluginProvided=true，失败不退回站点 favicon）。
func (s *iconService) fetchAndSaveIconForFeedResolved(ctx context.Context, feedID int64, feedImageURL, siteURL, pluginBadgeURL string, pluginProvided bool) (string, string, error) {
	feedImageURL = strings.TrimSpace(feedImageURL)
	pluginBadgeURL = strings.TrimSpace(pluginBadgeURL)
	// 图标该向哪个站点要：RSSHub 之类的聚合实例不算「站点」，要换成它背后那个真实站点。
	realSite := s.resolveIconSite(ctx, feedID, siteURL)

	// Check if icon already exists before downloading
	// For RSS image: check hash-based filename
	// For favicon: check domain-based filename（只用真实站点去查，避免命中实例 favicon 的共享文件）
	if feedImageURL != "" {
		hash := sha256.Sum256([]byte(feedImageURL))
		baseName := hex.EncodeToString(hash[:8])
		if existing := s.findExistingIcon(baseName); existing != "" {
			badgePath := s.ensureProviderBadgeFile(ctx, feedID, pluginBadgeURL, feedImageURL)
			return existing, badgePath, nil
		}
	} else if realSite != "" {
		if parsed, err := url.Parse(realSite); err == nil && parsed.Hostname() != "" {
			baseName := filepath.Clean(parsed.Hostname())
			if existing := s.findExistingIcon(baseName); existing != "" {
				return existing, "", nil
			}
		}
	}

	// 候选顺序（25-2 起）：
	// 1. RSS 里的 <image>
	// 2. 站点 /favicon.ico
	// 3. 站点首页 HTML 里声明的 <link rel="icon|shortcut icon|apple-touch-icon">（都是拼不出来的地址）
	// 4. Google Favicon API
	// 5. DuckDuckGo Favicon API
	// 28-1：2~5 全部只打「真实站点」（realSite），不再打 RSSHub 实例自己。
	var urlsToTry []string
	var isRSSImage bool

	if feedImageURL != "" {
		urlsToTry = append(urlsToTry, feedImageURL)
		isRSSImage = true
	}

	// Add local favicon.ico
	// 插件明确给了图标 URL 时不再混入站点 favicon：否则头像下载失败会退回 GitHub favicon，
	// 用户看到的仍是一个「像头像但不是头像」的通用图标，且会把失败结果固化下来。
	if !pluginProvided {
		if localURL := s.buildLocalFaviconURL(realSite); localURL != "" {
			urlsToTry = append(urlsToTry, localURL)
		}
	}

	if len(urlsToTry) == 0 {
		return "", "", nil
	}

	// Try each URL until one succeeds
	var result *iconDownloadResult
	var successURL string
	var lastErr error
	if pluginProvided {
		dctx, cancel := context.WithTimeout(ctx, providerIconDownloadTimeout)
		result, successURL, lastErr = s.tryDownloadIconURLs(dctx, urlsToTry, feedID)
		cancel()
	} else {
		result, successURL, lastErr = s.tryDownloadIconURLs(ctx, urlsToTry, feedID)
	}

	// 插件给了专用图标时，只认插件给的地址：失败绝不退回站点 favicon（否则会把通用
	// GitHub favicon 固化成头像）。主头像下载失败但插件还给了另一头像（小徽标）时，
	// 用另一头像顶上主图标，避免整条订阅丢图标。
	if result == nil && pluginProvided {
		if badgePath := s.ensureProviderBadgeFile(ctx, feedID, pluginBadgeURL, feedImageURL); badgePath != "" {
			logger.Info("plugin icon fallback to badge", "module", "service", "action", "fetch", "resource", "icon", "result", "fallback", "feed_id", feedID, "path", badgePath)
			return badgePath, "", nil
		}
		logger.Debug("plugin icon download failed", "module", "service", "action", "fetch", "resource", "icon", "feed_id", feedID, "error", lastErr)
		return "", "", fmt.Errorf("plugin icon download failed: %w", lastErr)
	}

	// 25-2：站点把图标放在别处（CDN / 子路径 / 相对路径）时，唯一的出路是去读首页 HTML。
	// 放在这里而不是拼进上面的列表，是为了**只有前面都没命中**才多花这一次首页请求。
	if result == nil {
		if declared := s.declaredIconURLs(ctx, realSite, feedID); len(declared) > 0 {
			result, successURL, lastErr = s.tryDownloadIconURLs(ctx, declared, feedID)
		}
	}

	// 最后才轮到第三方 favicon 服务：自建环境（NAS 等）常年直连不可达，只能当兜底
	if result == nil {
		var fallbacks []string
		if googleURL := s.buildFaviconURL(realSite); googleURL != "" {
			fallbacks = append(fallbacks, googleURL)
		}
		if ddgURL := s.buildDDGFaviconURL(realSite); ddgURL != "" {
			fallbacks = append(fallbacks, ddgURL)
		}
		result, successURL, lastErr = s.tryDownloadIconURLs(ctx, fallbacks, feedID)
	}

	if result == nil {
		logger.Debug("icon download attempts failed", "module", "service", "action", "fetch", "resource", "icon", "result", "failed", "error", lastErr)
		return "", "", nil // All attempts failed, icon is optional
	}

	// Determine filename based on source:
	// - RSS image: use URL hash + detected extension
	// - Favicon: use domain + detected extension
	var iconPath string
	if isRSSImage && successURL == feedImageURL {
		// RSS image: hash-based filename
		hash := sha256.Sum256([]byte(feedImageURL))
		iconPath = hex.EncodeToString(hash[:8]) + "." + result.format.ext
	} else {
		// Favicon: domain-based filename（用真实站点域名，28-1：不再用 RSSHub 实例域名）
		iconPath = iconFilename(realSite, result.format.ext)
		if iconPath == "" {
			return "", "", nil
		}
	}

	fullPath := filepath.Join(s.dataDir, "icons", iconPath)

	// Check if icon already exists
	if _, err := os.Stat(fullPath); err == nil {
		badgePath := s.ensureProviderBadgeFile(ctx, feedID, pluginBadgeURL, feedImageURL)
		return iconPath, badgePath, nil
	}

	// Save to file
	if err := os.MkdirAll(filepath.Dir(fullPath), 0755); err != nil {
		return "", "", fmt.Errorf("create icons dir: %w", err)
	}

	if err := os.WriteFile(fullPath, result.data, 0644); err != nil {
		return "", "", fmt.Errorf("write icon file: %w", err)
	}

	badgePath := s.ensureProviderBadgeFile(ctx, feedID, pluginBadgeURL, feedImageURL)
	logger.Info("icon saved", "module", "service", "action", "save", "resource", "icon", "result", "ok", "path", iconPath, "host", network.ExtractHost(siteURL), "format", result.format.ext)
	return iconPath, badgePath, nil
}

// EnsureIcon 不带来源信息（凑不齐 feed 的老调用点）：走全局代理。
func (s *iconService) EnsureIcon(ctx context.Context, iconPath, siteURL string) error {
	return s.EnsureIconForFeed(ctx, 0, iconPath, siteURL)
}

// EnsureIconForFeed 按来源（订阅）取代理补下载图标：订阅 → 文件夹父级链 → 全局。
func (s *iconService) EnsureIconForFeed(ctx context.Context, feedID int64, iconPath, siteURL string) error {
	if iconPath == "" {
		return nil
	}

	// Validate path to prevent path traversal attacks
	if !isValidIconPath(iconPath) {
		return nil
	}

	// Clean to prevent path traversal
	iconPath = filepath.Clean(iconPath)
	fullPath := filepath.Join(s.dataDir, "icons", iconPath)

	// Check if file exists
	if _, err := os.Stat(fullPath); err == nil {
		return nil // File exists
	}

	// 同步源远端图标只能由同步源重新下发，不能按 favicon 兜底重下。
	if isRemoteIconPath(iconPath) {
		return nil
	}

	// Check if this is a hash-based filename (16 hex chars + image extension)
	// Hash-based icons (e.g., user avatars) cannot be recovered without the original URL
	if isHashFilename(iconPath) {
		return nil // Cannot recover, skip
	}

	// File missing, try to re-download:
	// 1. Local /favicon.ico
	// 2. Google Favicon API
	var iconData []byte
	var err error

	// Try local favicon.ico first
	if localURL := s.buildLocalFaviconURL(siteURL); localURL != "" {
		iconData, err = s.downloadIcon(ctx, localURL, feedID)
		if err != nil {
			logger.Debug("local favicon.ico download failed", "module", "service", "action", "fetch", "resource", "icon", "result", "failed", "host", network.ExtractHost(localURL), "error", err)
		}
	}

	// Fallback to Google Favicon API
	if iconData == nil {
		googleURL := s.buildFaviconURL(siteURL)
		if googleURL == "" {
			return nil
		}
		iconData, err = s.downloadIcon(ctx, googleURL, feedID)
		if err != nil {
			return nil // Silently fail
		}
	}

	if err := os.MkdirAll(filepath.Dir(fullPath), 0755); err != nil {
		return fmt.Errorf("create icons dir: %w", err)
	}

	if err := os.WriteFile(fullPath, iconData, 0644); err != nil {
		return fmt.Errorf("write icon file: %w", err)
	}

	return nil
}

// isHashFilename checks if the filename is a hash-based name (16 hex chars + image extension)
func isHashFilename(filename string) bool {
	var name string
	hasValidExt := false
	for _, ext := range supportedIconExts {
		if strings.HasSuffix(filename, ext) {
			name = strings.TrimSuffix(filename, ext)
			hasValidExt = true
			break
		}
	}

	if !hasValidExt {
		return false
	}

	if len(name) != 16 {
		return false
	}

	for _, c := range name {
		if (c < '0' || c > '9') && (c < 'a' || c > 'f') && (c < 'A' || c > 'F') {
			return false
		}
	}
	return true
}

// isValidIconPath checks if the icon path is safe (no absolute path or parent directory reference)
func isValidIconPath(iconPath string) bool {
	if iconPath == "" {
		return false
	}
	cleaned := filepath.Clean(iconPath)
	// Reject absolute paths
	if filepath.IsAbs(cleaned) {
		return false
	}
	// Reject paths that try to escape (start with .. or contain ../)
	if strings.HasPrefix(cleaned, "..") {
		return false
	}
	return true
}

func (s *iconService) EnsureIconByFeedID(ctx context.Context, feedID int64, iconPath string) error {
	if iconPath == "" {
		return fmt.Errorf("empty icon path")
	}

	// Get feed to get siteURL
	feed, err := s.feeds.GetByID(ctx, feedID)
	if err != nil {
		return fmt.Errorf("get feed: %w", err)
	}

	siteURL := ""
	if feed.SiteURL != nil {
		siteURL = *feed.SiteURL
	}

	return s.EnsureIconForFeed(ctx, feedID, iconPath, siteURL)
}

func (s *iconService) GetIconPath(filename string) string {
	// Validate path to prevent path traversal attacks
	if !isValidIconPath(filename) {
		return ""
	}
	// Clean to prevent path traversal
	return filepath.Join(s.dataDir, "icons", filepath.Clean(filename))
}

func (s *iconService) BackfillIcons(ctx context.Context) error {

	// 1. Fetch icons for feeds without icon_path in DB
	feeds, err := s.feeds.ListWithoutIcon(ctx)
	if err != nil {
		logger.Error("icon backfill list feeds failed", "module", "service", "action", "list", "resource", "icon", "result", "failed", "error", err)
		return fmt.Errorf("list feeds without icon: %w", err)
	}
	if len(feeds) > 0 {
		logger.Info("icon backfill started", "module", "service", "action", "fetch", "resource", "icon", "result", "ok", "count", len(feeds))
	}
	s.fetchIconsForFeeds(ctx, feeds)

	// 2. Re-download missing or stale icon files
	allFeeds, err := s.feeds.List(ctx, nil)
	if err != nil {
		logger.Error("icon backfill list all feeds failed", "module", "service", "action", "list", "resource", "icon", "result", "failed", "error", err)
		return fmt.Errorf("list all feeds: %w", err)
	}

	const iconMaxAge = 30 * 24 * time.Hour // 30 days
	now := time.Now()

	// 2.5 插件头像同步（如 GitHub 头像）：让 FeedIconProvider 认领的订阅改用插件提供的图标。
	// 先于通用过期循环执行，被 provider 认领的订阅后面直接跳过，避免头像又被换回 favicon。
	providerSynced := make(map[int64]bool)
	for _, feed := range allFeeds {
		s.updateFeedBadges(ctx, feed)
		if feed.IconPath != nil && isRemoteIconPath(*feed.IconPath) {
			providerSynced[feed.ID] = true // 同步源远端图标优先，保持不动
			continue
		}
		iconURL, badgeURL := s.resolveProviderIcon(ctx, feed, true)
		if iconURL == "" {
			if feed.IconBadgePath != nil && *feed.IconBadgePath != "" {
				if updErr := s.feeds.UpdateIconBadgePath(ctx, feed.ID, ""); updErr != nil {
					logger.Warn("icon provider clear badge failed", "module", "service", "action", "backfill", "resource", "icon", "feed_id", feed.ID, "error", updErr)
				}
			}
			continue // 没有插件认领，保持原有回填逻辑
		}
		if !s.iconPathMatchesURL(feed.IconPath, iconURL) || !s.iconPathMatchesURL(feed.IconBadgePath, badgeURL) {
			iconPath, badgePath, fetchErr := s.fetchAndSaveIconForFeedResolved(ctx, feed.ID, iconURL, derefSiteURL(feed.SiteURL), badgeURL, true)
			if fetchErr != nil {
				logger.Debug("icon provider sync fetch failed", "module", "service", "action", "backfill", "resource", "icon", "feed_id", feed.ID, "error", fetchErr)
			} else if iconPath != "" {
				if updErr := s.feeds.UpdateIconPath(ctx, feed.ID, iconPath); updErr != nil {
					logger.Warn("icon provider sync update path failed", "module", "service", "action", "backfill", "resource", "icon", "feed_id", feed.ID, "error", updErr)
				}
				if updErr := s.feeds.UpdateIconBadgePath(ctx, feed.ID, badgePath); updErr != nil {
					logger.Warn("icon provider sync update badge path failed", "module", "service", "action", "backfill", "resource", "icon", "feed_id", feed.ID, "error", updErr)
				}
			}
		}
		providerSynced[feed.ID] = true
	}

	var feedsNeedRefetch []int64
	for _, feed := range allFeeds {
		if providerSynced[feed.ID] {
			continue // 已由插件头像/同步源远端图标接管，通用过期/聚合逻辑不再处理
		}
		if feed.IconPath == nil || *feed.IconPath == "" {
			continue
		}
		if isRemoteIconPath(*feed.IconPath) {
			continue // 同步源远端图标不由通用过期逻辑重抓
		}

		// 28-1：图标文件名是聚合实例域名（rsshub.xxx.png）但这条订阅明明有真实站点 ⇒ 那是实例自己的 logo 冒充的。
		// 典型现场：25 条不同订阅共用同一个 rsshub.*.png。清掉 icon_path 交给第 1 步按真实站点重抓。
		if realSite := s.resolveIconSite(ctx, feed.ID, derefSiteURL(feed.SiteURL)); realSite != "" {
			if savedHost := iconFileHost(*feed.IconPath); savedHost != "" && !isAggregatorHost(realSite) {
				if realHost := hostOf(realSite); realHost != "" && realHost != savedHost {
					logger.Info("icon is aggregator favicon, will refetch", "module", "service", "action", "backfill", "resource", "icon", "result", "stale", "feed_id", feed.ID, "feed_title", feed.Title, "saved_host", savedHost, "real_host", realHost)
					feedsNeedRefetch = append(feedsNeedRefetch, feed.ID)
					continue
				}
			}
		}

		// Validate path to prevent path traversal attacks
		if !isValidIconPath(*feed.IconPath) {
			continue
		}

		// Clean to prevent path traversal
		cleanPath := filepath.Clean(*feed.IconPath)
		fullPath := filepath.Join(s.dataDir, "icons", cleanPath)
		info, statErr := os.Stat(fullPath)
		needRefresh := statErr != nil || now.Sub(info.ModTime()) > iconMaxAge
		if !needRefresh {
			continue
		}

		// Hash-based icons need re-fetch via RSS parsing
		if isHashFilename(*feed.IconPath) {
			feedsNeedRefetch = append(feedsNeedRefetch, feed.ID)
			continue
		}

		// Domain-based icons can be re-downloaded directly
		siteURL := feed.URL
		if feed.SiteURL != nil && *feed.SiteURL != "" {
			siteURL = *feed.SiteURL
		}
		_ = s.EnsureIconForFeed(ctx, feed.ID, *feed.IconPath, siteURL)
	}

	// 3. Re-fetch hash-based icons by clearing DB and re-parsing RSS
	if len(feedsNeedRefetch) > 0 {
		for _, feedID := range feedsNeedRefetch {
			_ = s.feeds.UpdateIconPath(ctx, feedID, "")
		}
		if feedsToRefetch, err := s.feeds.ListWithoutIcon(ctx); err == nil {
			s.fetchIconsForFeeds(ctx, feedsToRefetch)
		} else {
			logger.Warn("icon backfill refetch list failed", "module", "service", "action", "list", "resource", "icon", "result", "failed", "error", err)
		}
	}

	logger.Info("icon backfill completed", "module", "service", "action", "fetch", "resource", "icon", "result", "ok")
	return nil
}

// RefreshProviderIcons 重新询问 FeedIconProvider 插件并同步所有被认领订阅的主图标与小徽标。
// 用于插件设置（如 GitHub 头像的主头像选择）保存后立即生效：对比 hash 命中文件就跳过下载。
func (s *iconService) RefreshProviderIcons(ctx context.Context) error {
	if s.plugins == nil || s.feeds == nil {
		return nil
	}
	iconProviders := s.plugins.FeedIconProviders()
	allFeeds, err := s.feeds.List(ctx, nil)
	if err != nil {
		return fmt.Errorf("list feeds: %w", err)
	}
	g, gctx := errgroup.WithContext(ctx)
	g.SetLimit(maxConcurrentIcons)
	for _, feed := range allFeeds {
		feed := feed
		g.Go(func() error {
			if len(feed.PluginBadges) > 0 || len(s.plugins.FeedBadgeProviders()) > 0 {
				s.updateFeedBadges(gctx, feed)
			}
			if len(iconProviders) == 0 {
				return nil
			}
			if feed.IconPath != nil && isRemoteIconPath(*feed.IconPath) {
				return nil
			}
			iconURL, badgeURL := s.resolveProviderIcon(gctx, feed, true)
			if iconURL == "" {
				if feed.IconBadgePath != nil && *feed.IconBadgePath != "" {
					_ = s.feeds.UpdateIconBadgePath(gctx, feed.ID, "")
				}
				return nil
			}
			if s.iconPathMatchesURL(feed.IconPath, iconURL) && s.iconPathMatchesURL(feed.IconBadgePath, badgeURL) {
				return nil
			}
			iconPath, badgePath, ferr := s.fetchAndSaveIconForFeedResolved(gctx, feed.ID, iconURL, derefSiteURL(feed.SiteURL), badgeURL, true)
			if ferr != nil {
				logger.Debug("icon provider refresh fetch failed", "module", "service", "action", "refresh", "resource", "icon", "feed_id", feed.ID, "error", ferr)
				return nil
			}
			if iconPath == "" {
				return nil
			}
			if uerr := s.feeds.UpdateIconPath(gctx, feed.ID, iconPath); uerr != nil {
				logger.Warn("icon provider refresh update path failed", "module", "service", "action", "refresh", "resource", "icon", "feed_id", feed.ID, "error", uerr)
			}
			if uerr := s.feeds.UpdateIconBadgePath(gctx, feed.ID, badgePath); uerr != nil {
				logger.Warn("icon provider refresh update badge path failed", "module", "service", "action", "refresh", "resource", "icon", "feed_id", feed.ID, "error", uerr)
			}
			return nil
		})
	}
	return g.Wait()
}

// fetchIconsForFeeds parses RSS feeds to get imageURL and fetches icons concurrently
// （parser 在每条订阅的 goroutine 里各建一个：要把「按来源生效的代理」装进去，共享实例会被并发改 Client）
func (s *iconService) fetchIconsForFeeds(ctx context.Context, feeds []model.Feed) {
	g, ctx := errgroup.WithContext(ctx)
	g.SetLimit(maxConcurrentIcons)

	for _, feed := range feeds {
		feed := feed // capture loop variable
		g.Go(func() error {
			siteURL := feed.URL
			if feed.SiteURL != nil && *feed.SiteURL != "" {
				siteURL = *feed.SiteURL
			}

			// Try to parse feed to get imageURL from RSS
			// 这一步也是出网请求：按这条订阅生效的代理走（自己建一个 parser，避免共享实例被并发改 Client）
			imageURL := ""
			feedParser := gofeed.NewParser()
			feedParser.Client = s.clientFactory.NewHTTPClientForFeed(ctx, feed.ID, iconTimeout)
			if parsed, err := feedParser.ParseURLWithContext(feed.URL, ctx); err == nil && parsed.Image != nil {
				imageURL = strings.TrimSpace(parsed.Image.URL)
			}

			iconPath, badgePath, err := s.FetchAndSaveIconForFeed(ctx, feed.ID, imageURL, siteURL)
			if err != nil || iconPath == "" {
				if err != nil {
					logger.Debug("icon fetch failed", "module", "service", "action", "fetch", "resource", "icon", "result", "failed", "feed_id", feed.ID, "error", err)
				}
				return nil // Don't propagate error, continue with other feeds
			}
			_ = s.feeds.UpdateIconPath(ctx, feed.ID, iconPath)
			_ = s.feeds.UpdateIconBadgePath(ctx, feed.ID, badgePath)
			return nil

		})
	}

	_ = g.Wait()
}

func (s *iconService) buildFaviconURL(siteURL string) string {
	if siteURL == "" {
		return ""
	}

	parsed, err := url.Parse(siteURL)
	if err != nil {
		return ""
	}

	domain := parsed.Hostname()
	if domain == "" {
		return ""
	}

	return fmt.Sprintf("https://www.google.com/s2/favicons?domain=%s&sz=128", url.QueryEscape(domain))
}

// buildLocalFaviconURL constructs the URL for the site's /favicon.ico
func (s *iconService) buildLocalFaviconURL(siteURL string) string {
	if siteURL == "" {
		return ""
	}

	parsed, err := url.Parse(siteURL)
	if err != nil {
		return ""
	}

	if parsed.Hostname() == "" {
		return ""
	}

	// Construct https://{host}/favicon.ico
	scheme := parsed.Scheme
	if scheme == "" {
		scheme = "https"
	}

	return fmt.Sprintf("%s://%s/favicon.ico", scheme, parsed.Host)
}

// buildDDGFaviconURL constructs the DuckDuckGo favicon API URL
func (s *iconService) buildDDGFaviconURL(siteURL string) string {
	if siteURL == "" {
		return ""
	}

	parsed, err := url.Parse(siteURL)
	if err != nil {
		return ""
	}

	domain := parsed.Hostname()
	if domain == "" {
		return ""
	}

	return fmt.Sprintf("https://icons.duckduckgo.com/ip3/%s.ico", domain)
}

// tryDownloadIconURLs 按顺序试一组图标地址：第一个成功的连地址一起返回，全失败则返回最后一次的错。
func (s *iconService) tryDownloadIconURLs(ctx context.Context, urls []string, feedID int64) (*iconDownloadResult, string, error) {
	var lastErr error
	for _, iconURL := range urls {
		result, err := s.downloadIconWithFormat(ctx, iconURL, feedID)
		if err == nil {
			return result, iconURL, nil
		}
		lastErr = err
		logger.Debug("icon download failed", "module", "service", "action", "fetch", "resource", "icon", "result", "failed", "host", network.ExtractHost(iconURL), "error", lastErr)
	}
	return nil, "", lastErr
}

// declaredIconURLs 抓站点首页 HTML，取出 <link rel="…icon…"> 里声明的图标地址（绝对化后按文档顺序）。
//
// 25-2：只试「站点/favicon.ico」时，凡是把图标放在别处的站点就永远抓不到 ——
// sspai 放 cdn-static、appinn 放 CDN、ncase.me 用相对路径 favicon.png，
// 实测这些地址在自建环境（NAS 直连）也是 200，纯粹是没人去读 HTML。
func (s *iconService) declaredIconURLs(ctx context.Context, siteURL string, feedID int64) []string {
	if strings.TrimSpace(siteURL) == "" {
		return nil
	}

	base, err := url.Parse(siteURL)
	if err != nil || base.Hostname() == "" {
		return nil
	}

	page, err := s.fetchPageHTML(ctx, base.String(), feedID)
	if err != nil {
		logger.Debug("icon page fetch failed", "module", "service", "action", "fetch", "resource", "icon", "result", "failed", "host", network.ExtractHost(siteURL), "error", err)
		return nil
	}

	return extractIconURLs(base, page)
}

// fetchPageHTML 取站点首页（只读前 htmlIconScanBytes 字节）。
//
// 这是 25-2 新增的兜底路径，刻意做得比图标下载更"轻"：短超时、不参与 Anubis 挑战重试 ——
// 失败就直接交给后面的 Google / DuckDuckGo，不值得为它把整轮回填拖住。
func (s *iconService) fetchPageHTML(ctx context.Context, pageURL string, feedID int64) ([]byte, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, pageURL, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", config.DefaultUserAgent)
	req.Header.Set("Accept", "text/html,application/xhtml+xml")

	client := s.clientFactory.NewHTTPClientForFeed(ctx, feedID, htmlIconTimeout)
	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	defer func() { _ = resp.Body.Close() }()

	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("unexpected status: %d", resp.StatusCode)
	}

	return io.ReadAll(io.LimitReader(resp.Body, htmlIconScanBytes))
}

// extractIconURLs 从 HTML 里按文档顺序收集图标地址，并解析成绝对 URL（去重）。
// 跳过 mask-icon（单色 svg，多用于"固定到桌面"，拿来当订阅图标是一块死灰）与 data: 内联图标（没有可下载的地址）。
func extractIconURLs(base *url.URL, page []byte) []string {
	doc, err := html.Parse(bytes.NewReader(page))
	if err != nil {
		return nil
	}

	var urls []string
	seen := make(map[string]bool)
	var walk func(*html.Node)
	walk = func(n *html.Node) {
		if n.Type == html.ElementNode && n.Data == "link" && isIconRel(linkAttr(n, "rel")) {
			if resolved := resolveIconHref(base, linkAttr(n, "href")); resolved != "" && !seen[resolved] {
				seen[resolved] = true
				urls = append(urls, resolved)
			}
		}
		for child := n.FirstChild; child != nil; child = child.NextSibling {
			walk(child)
		}
	}
	walk(doc)

	return urls
}

func linkAttr(n *html.Node, key string) string {
	for _, attr := range n.Attr {
		if strings.EqualFold(attr.Key, key) {
			return strings.TrimSpace(attr.Val)
		}
	}
	return ""
}

// isIconRel 判 rel 是否声明了图标：`icon` / `shortcut icon` / `apple-touch-icon[-precomposed]` 都算，`mask-icon` 不算。
func isIconRel(rel string) bool {
	for _, field := range strings.Fields(strings.ToLower(rel)) {
		if strings.Contains(field, "icon") && !strings.Contains(field, "mask") {
			return true
		}
	}
	return false
}

// resolveIconHref 把 href 解析成绝对地址：相对路径按首页地址解析（ncase.me 写的就是 `favicon.png`）。
func resolveIconHref(base *url.URL, href string) string {
	if href == "" || strings.HasPrefix(strings.ToLower(href), "data:") {
		return ""
	}

	ref, err := url.Parse(href)
	if err != nil {
		return ""
	}

	abs := base.ResolveReference(ref)
	if (abs.Scheme != "http" && abs.Scheme != "https") || abs.Hostname() == "" {
		return ""
	}

	return abs.String()
}

// iconFilename generates a filename based on the domain and extension
// ext should include the dot, e.g., ".png", ".ico", ".svg"
func iconFilename(siteURL, ext string) string {
	if siteURL == "" {
		return ""
	}

	parsed, err := url.Parse(siteURL)
	if err != nil || parsed.Hostname() == "" {
		return ""
	}

	// Default to .png if no extension provided
	if ext == "" {
		ext = ".png"
	}

	// Ensure extension starts with dot
	if !strings.HasPrefix(ext, ".") {
		ext = "." + ext
	}

	// Clean to prevent path traversal
	return filepath.Clean(parsed.Hostname()) + ext
}

// iconDownloadResult holds the downloaded icon data and format info
type iconDownloadResult struct {
	data   []byte
	format *iconFormat
}

func (s *iconService) downloadIcon(ctx context.Context, iconURL string, feedID int64) ([]byte, error) {
	result, err := s.downloadIconWithFormat(ctx, iconURL, feedID)
	if err != nil {
		return nil, err
	}
	return result.data, nil
}

// downloadIconWithFormat downloads icon and detects its format
func (s *iconService) downloadIconWithFormat(ctx context.Context, iconURL string, feedID int64) (*iconDownloadResult, error) {
	return s.downloadIconWithRetry(ctx, iconURL, "", 0, feedID)
}

func (s *iconService) downloadIconWithRetry(ctx context.Context, iconURL string, cookie string, retryCount int, feedID int64) (*iconDownloadResult, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, iconURL, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", config.DefaultUserAgent)

	// Add cookie (either provided or from cache)
	if cookie == "" {
		if parsed, err := url.Parse(iconURL); err == nil {
			if cachedCookie := getCachedAnubisCookie(ctx, s.anubis, parsed.Host, req.Header); cachedCookie != "" {
				cookie = cachedCookie
			}
		}
	}

	if cookie != "" {
		req.Header.Set("Cookie", cookie)
	}

	httpClient := s.clientFactory.NewHTTPClientForFeed(ctx, feedID, iconTimeout)
	resp, err := httpClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("unexpected status: %d", resp.StatusCode)
	}

	data, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, err
	}

	newCookie, anubisErr := trySolveAnubisChallenge(ctx, s.anubis, data, iconURL, resp.Cookies(), req.Header.Clone(), retryCount)
	switch {
	case anubisErr == nil:
		logger.Debug("icon download detected anubis challenge", "module", "service", "action", "fetch", "resource", "icon", "result", "ok", "host", network.ExtractHost(iconURL))
		// Retry with fresh client to avoid connection reuse
		return s.downloadIconWithFreshClient(ctx, iconURL, newCookie, retryCount+1, feedID)
	case errors.Is(anubisErr, errAnubisNotPage):
		// Not an Anubis page; continue normal icon decoding.
	case errors.Is(anubisErr, errAnubisRejected):
		return nil, fmt.Errorf("upstream rejected")
	case errors.Is(anubisErr, errAnubisRetryExceeded):
		return nil, fmt.Errorf("anubis challenge persists after %d retries", retryCount)
	default:
		return nil, anubisErr
	}

	// Detect format and validate dimensions (besticon approach)
	format, err := detectImageFormat(data)
	if err != nil {
		return nil, fmt.Errorf("invalid icon format: %w", err)
	}

	return &iconDownloadResult{
		data:   data,
		format: format,
	}, nil
}

// downloadIconWithFreshClient creates a new http.Client to avoid connection reuse after Anubis
func (s *iconService) downloadIconWithFreshClient(ctx context.Context, iconURL string, cookie string, retryCount int, feedID int64) (*iconDownloadResult, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, iconURL, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", config.DefaultUserAgent)
	if cookie != "" {
		req.Header.Set("Cookie", cookie)
	}

	// Use fresh client to avoid connection reuse（仍按这条订阅生效的代理）
	freshClient := s.clientFactory.NewHTTPClientForFeed(ctx, feedID, iconTimeout)
	resp, err := freshClient.Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()

	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("unexpected status: %d", resp.StatusCode)
	}

	data, err := io.ReadAll(resp.Body)
	if err != nil {
		return nil, err
	}

	newCookie, anubisErr := trySolveAnubisChallenge(ctx, s.anubis, data, iconURL, resp.Cookies(), req.Header.Clone(), retryCount)
	switch {
	case anubisErr == nil:
		return s.downloadIconWithFreshClient(ctx, iconURL, newCookie, retryCount+1, feedID)
	case errors.Is(anubisErr, errAnubisNotPage):
		// Not an Anubis page; continue normal icon decoding.
	case errors.Is(anubisErr, errAnubisRejected):
		return nil, fmt.Errorf("upstream rejected")
	case errors.Is(anubisErr, errAnubisRetryExceeded):
		return nil, fmt.Errorf("anubis challenge persists after %d retries", retryCount)
	default:
		return nil, anubisErr
	}

	// Detect format and validate dimensions (besticon approach)
	format, err := detectImageFormat(data)
	if err != nil {
		return nil, fmt.Errorf("invalid icon format: %w", err)
	}

	return &iconDownloadResult{
		data:   data,
		format: format,
	}, nil
}

func (s *iconService) ClearAllIcons(ctx context.Context) (int64, error) {
	// 1. Delete all icon files from the icons directory
	iconsDir := filepath.Join(s.dataDir, "icons")
	entries, err := os.ReadDir(iconsDir)
	if err != nil && !os.IsNotExist(err) {
		logger.Error("icon cache read failed", "module", "service", "action", "clear", "resource", "icon", "result", "failed", "error", err)
		return 0, fmt.Errorf("read icons dir: %w", err)
	}

	var deletedFiles int64
	for _, entry := range entries {
		if entry.IsDir() {
			continue
		}
		filePath := filepath.Join(iconsDir, entry.Name())
		if err := os.Remove(filePath); err == nil {
			deletedFiles++
		}
	}

	// 2. Clear all icon_path in database
	_, err = s.feeds.ClearAllIconPaths(ctx)
	if err != nil {
		logger.Error("icon cache clear db failed", "module", "service", "action", "clear", "resource", "icon", "result", "failed", "error", err)
		return deletedFiles, fmt.Errorf("clear icon paths in db: %w", err)
	}

	// 3. Clear ETag and Last-Modified to force full refresh on next update
	// This ensures icons will be re-fetched even if feed returns 304 Not Modified
	_, err = s.feeds.ClearAllConditionalGet(ctx)
	if err != nil {
		logger.Error("icon cache clear conditional get failed", "module", "service", "action", "clear", "resource", "icon", "result", "failed", "error", err)
		return deletedFiles, fmt.Errorf("clear conditional get: %w", err)
	}

	logger.Info("icon cache cleared", "module", "service", "action", "clear", "resource", "icon", "result", "ok", "count", deletedFiles)
	return deletedFiles, nil
}

// isSVG detects if the data is an SVG image (similar to besticon's approach)
func isSVG(data []byte) bool {
	// Check minimum length
	if len(data) < 10 {
		return false
	}

	// Check if it starts with something reasonable
	switch {
	case bytes.HasPrefix(data, []byte("<!")):
	case bytes.HasPrefix(data, []byte("<?")):
	case bytes.HasPrefix(data, []byte("<svg")):
	default:
		return false
	}

	// Check if there's an <svg tag in the first 300 bytes
	searchLen := len(data)
	if searchLen > 300 {
		searchLen = 300
	}
	if off := bytes.Index(data[:searchLen], []byte("<svg")); off == -1 {
		return false
	}

	return true
}

// isICO detects if the data is an ICO image
// ICO format: first 4 bytes are 0x00 0x00 0x01 0x00 (or 0x02 0x00 for CUR)
func isICO(data []byte) bool {
	if len(data) < 6 {
		return false
	}
	// Check ICO magic number: 0x00 0x00 0x01 0x00
	// CUR files use 0x00 0x00 0x02 0x00, we accept both
	if data[0] == 0x00 && data[1] == 0x00 && (data[2] == 0x01 || data[2] == 0x02) && data[3] == 0x00 {
		// Additional check: bytes 4-5 contain the number of images (should be > 0)
		numImages := int(data[4]) | int(data[5])<<8
		return numImages > 0
	}
	return false
}

// iconFormat holds detected format information
type iconFormat struct {
	ext    string // e.g., "png", "ico", "svg", "jpg", "gif"
	width  int
	height int
}

// detectImageFormat detects the format and dimensions of image data
// Returns format info or error if format is unrecognized or dimensions are invalid
func detectImageFormat(data []byte) (*iconFormat, error) {
	// Special handling for SVG (golang can't decode with image.DecodeConfig)
	if isSVG(data) {
		return &iconFormat{
			ext:    "svg",
			width:  9999, // SVG is vector, use large value like besticon
			height: 9999,
		}, nil
	}

	// Special handling for ICO (golang standard library doesn't support ICO)
	if isICO(data) {
		return &iconFormat{
			ext:    "ico",
			width:  32, // Default size, actual size varies
			height: 32,
		}, nil
	}

	// Try to decode as raster image
	cfg, format, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil {
		return nil, fmt.Errorf("unknown image format: %w", err)
	}

	// Normalize format name (jpeg -> jpg)
	if format == "jpeg" {
		format = "jpg"
	}

	// Filter out invalid dimensions (like 1x1 tracking pixels)
	if cfg.Width <= 1 || cfg.Height <= 1 {
		return nil, fmt.Errorf("icon dimensions too small: %dx%d", cfg.Width, cfg.Height)
	}

	return &iconFormat{
		ext:    format,
		width:  cfg.Width,
		height: cfg.Height,
	}, nil
}
