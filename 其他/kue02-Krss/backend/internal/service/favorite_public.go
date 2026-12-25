package service

import (
	"bytes"
	"context"
	"crypto/sha1"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"html"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"time"

	"github.com/mmcdole/gofeed"

	"krss/backend/internal/model"
)

const favoritePublicAccountsKey = "favorites.public_accounts"

var (
	ErrFavoritePublicUnsupported     = errors.New("该来源暂不支持公开主页拉取")
	ErrFavoritePublicInvalidInput    = errors.New("无法识别主页地址，请粘贴 B站/知乎主页链接或 RSSHub 路由")
	ErrFavoritePublicAccountNotFound = errors.New("公开来源不存在")
	ErrFavoriteAccountNotFound       = errors.New("收藏账号不存在")
)

// FavoritePublicAccount 通过 RSSHub 拉取的公开账号/收藏夹来源（免登录）。
// Input 保留用户输入的主页或路由，Routes 是生成好的 RSSHub 路径（不含实例域名/key）。
type FavoritePublicAccount struct {
	ID     string `json:"id"`
	Source string `json:"source"`
	Input  string `json:"input"`
	Label  string `json:"label"`
	// Name / Avatar 是公开主页在平台上的真实昵称和头像（添加或刷新时解析，失败留空由 Label 兜底）。
	Name      string    `json:"name,omitempty"`
	Avatar    string    `json:"avatar,omitempty"`
	UID       string    `json:"uid,omitempty"`
	Routes    []string  `json:"routes"`
	CreatedAt time.Time `json:"createdAt"`
}

var (
	favoriteDigitsPattern = regexp.MustCompile(`^\d+$`)
	favoriteTokenPattern  = regexp.MustCompile(`^[A-Za-z0-9_-]+$`)
)

func favoritePublicAccountID(source string, routes []string) string {
	sum := sha1.Sum([]byte(source + "|" + strings.Join(routes, ",")))
	return "pub_" + hex.EncodeToString(sum[:6])
}

func supportedPublicFavoriteSource(source string) bool {
	return source == model.FavoriteSourceBilibili || source == model.FavoriteSourceZhihu
}

func parseFavoritePublicAccount(source, input, label string) (FavoritePublicAccount, error) {
	source = strings.ToLower(strings.TrimSpace(source))
	input = strings.TrimSpace(input)
	if input == "" {
		return FavoritePublicAccount{}, ErrFavoritePublicInvalidInput
	}
	if source == model.FavoriteSourceX {
		return FavoritePublicAccount{}, ErrFavoritePublicUnsupported
	}
	if source != "" && source != model.FavoriteSourceBilibili && source != model.FavoriteSourceZhihu {
		return FavoritePublicAccount{}, ErrFavoritePublicInvalidInput
	}

	raw := input
	if strings.HasPrefix(raw, "/") {
		return parseFavoritePublicRoute(source, raw, input, label)
	}
	if source == model.FavoriteSourceBilibili && favoriteDigitsPattern.MatchString(raw) {
		raw = "https://space.bilibili.com/" + raw
	}
	if source == model.FavoriteSourceZhihu && favoriteTokenPattern.MatchString(raw) {
		raw = "https://www.zhihu.com/people/" + raw
	}
	if !strings.Contains(raw, "://") {
		raw = "https://" + raw
	}
	u, err := url.Parse(raw)
	if err != nil || u.Host == "" {
		return FavoritePublicAccount{}, ErrFavoritePublicInvalidInput
	}
	path := strings.TrimRight(u.Path, "/")
	if path == "" {
		path = "/"
	}
	// 直接粘贴 RSSHub 路由（任意域名都按路径识别，避免用户粘贴错实例域名）。
	if strings.HasPrefix(path, "/bilibili/") || strings.HasPrefix(path, "/zhihu/") {
		return parseFavoritePublicRoute(source, path, input, label)
	}
	host := strings.ToLower(u.Hostname())
	switch {
	case host == "space.bilibili.com" || strings.HasSuffix(host, ".bilibili.com"):
		segments := splitURLPath(path)
		uid := ""
		if host == "space.bilibili.com" && len(segments) > 0 && favoriteDigitsPattern.MatchString(segments[0]) {
			uid = segments[0]
		} else if len(segments) >= 2 && segments[0] == "space" && favoriteDigitsPattern.MatchString(segments[1]) {
			uid = segments[1]
		}
		if uid == "" {
			return FavoritePublicAccount{}, ErrFavoritePublicInvalidInput
		}
		routes := []string{"/bilibili/user/fav/" + uid}
		fid := strings.TrimSpace(u.Query().Get("fid"))
		if favoriteDigitsPattern.MatchString(fid) {
			routes = []string{"/bilibili/fav/" + uid + "/" + fid}
		}
		return buildPublicAccount(model.FavoriteSourceBilibili, input, label, uid, routes), nil
	case host == "zhihu.com" || strings.HasSuffix(host, ".zhihu.com"):
		segments := splitURLPath(path)
		if len(segments) >= 2 && segments[0] == "people" && favoriteTokenPattern.MatchString(segments[1]) {
			token := segments[1]
			return buildPublicAccount(model.FavoriteSourceZhihu, input, label, token, []string{"/zhihu/people/activities/" + token}), nil
		}
		if len(segments) >= 2 && segments[0] == "collection" && favoriteDigitsPattern.MatchString(segments[1]) {
			cid := segments[1]
			return buildPublicAccount(model.FavoriteSourceZhihu, input, label, cid, []string{"/zhihu/collection/" + cid}), nil
		}
		return FavoritePublicAccount{}, ErrFavoritePublicInvalidInput
	default:
		return FavoritePublicAccount{}, ErrFavoritePublicInvalidInput
	}
}

func parseFavoritePublicRoute(source, rawRoute, input, label string) (FavoritePublicAccount, error) {
	routeURL, err := url.Parse(rawRoute)
	if err != nil {
		return FavoritePublicAccount{}, ErrFavoritePublicInvalidInput
	}
	path := strings.TrimRight(routeURL.Path, "/")
	segments := splitURLPath(path)
	if len(segments) < 2 {
		return FavoritePublicAccount{}, ErrFavoritePublicInvalidInput
	}
	inferred := segments[0]
	if source != "" && source != inferred {
		return FavoritePublicAccount{}, ErrFavoritePublicInvalidInput
	}
	switch inferred {
	case model.FavoriteSourceBilibili:
		switch {
		case len(segments) >= 4 && segments[1] == "user" && segments[2] == "fav" && favoriteDigitsPattern.MatchString(segments[3]):
			uid := segments[3]
			return buildPublicAccount(model.FavoriteSourceBilibili, input, label, uid, []string{path}), nil
		case len(segments) >= 4 && segments[1] == "fav" && favoriteDigitsPattern.MatchString(segments[2]) && favoriteDigitsPattern.MatchString(segments[3]):
			uid := segments[2]
			return buildPublicAccount(model.FavoriteSourceBilibili, input, label, uid, []string{path}), nil
		}
	case model.FavoriteSourceZhihu:
		switch {
		case len(segments) >= 4 && segments[1] == "people" && segments[2] == "activities" && favoriteTokenPattern.MatchString(segments[3]):
			token := segments[3]
			return buildPublicAccount(model.FavoriteSourceZhihu, input, label, token, []string{path}), nil
		case len(segments) >= 3 && segments[1] == "collection" && favoriteDigitsPattern.MatchString(segments[2]):
			cid := segments[2]
			return buildPublicAccount(model.FavoriteSourceZhihu, input, label, cid, []string{path}), nil
		}
	}
	return FavoritePublicAccount{}, ErrFavoritePublicInvalidInput
}

func buildPublicAccount(source, input, label, uid string, routes []string) FavoritePublicAccount {
	label = strings.TrimSpace(label)
	if label == "" {
		switch source {
		case model.FavoriteSourceBilibili:
			if strings.HasPrefix(routes[0], "/bilibili/fav/") {
				parts := splitURLPath(routes[0])
				if len(parts) >= 4 && favoriteDigitsPattern.MatchString(parts[3]) {
					label = "B站 UID " + uid + " · 收藏夹 " + parts[3]
				} else {
					label = "B站 UID " + uid
				}
			} else {
				label = "B站 UID " + uid
			}
		case model.FavoriteSourceZhihu:
			label = "知乎 " + uid
		default:
			label = source
		}
	}
	return FavoritePublicAccount{
		ID:     favoritePublicAccountID(source, routes),
		Source: source,
		Input:  input,
		Label:  label,
		UID:    uid,
		Routes: routes,
	}
}

func splitURLPath(path string) []string {
	parts := strings.Split(strings.Trim(path, "/"), "/")
	out := make([]string, 0, len(parts))
	for _, part := range parts {
		if part != "" {
			out = append(out, part)
		}
	}
	return out
}

func (s *favoriteService) loadPublicAccounts(ctx context.Context) ([]FavoritePublicAccount, error) {
	if s.settings == nil {
		return nil, nil
	}
	setting, err := s.settings.Get(ctx, favoritePublicAccountsKey)
	if err != nil {
		return nil, err
	}
	if setting == nil || strings.TrimSpace(setting.Value) == "" {
		return nil, nil
	}
	var accounts []FavoritePublicAccount
	if err := json.Unmarshal([]byte(setting.Value), &accounts); err != nil {
		return nil, fmt.Errorf("解析公开收藏来源失败: %w", err)
	}
	return accounts, nil
}

func (s *favoriteService) savePublicAccounts(ctx context.Context, accounts []FavoritePublicAccount) error {
	if s.settings == nil {
		return errors.New("设置存储不可用")
	}
	if len(accounts) == 0 {
		return s.settings.Delete(ctx, favoritePublicAccountsKey)
	}
	data, err := json.Marshal(accounts)
	if err != nil {
		return err
	}
	return s.settings.Set(ctx, favoritePublicAccountsKey, string(data))
}

func (s *favoriteService) ListPublicAccounts(ctx context.Context) ([]FavoritePublicAccount, error) {
	s.publicMu.Lock()
	defer s.publicMu.Unlock()
	accounts, err := s.loadPublicAccounts(ctx)
	if err != nil {
		return nil, err
	}
	if accounts == nil {
		accounts = []FavoritePublicAccount{}
	}
	return accounts, nil
}

func (s *favoriteService) AddPublicAccount(ctx context.Context, source, input, label string) (FavoritePublicAccount, error) {
	account, err := parseFavoritePublicAccount(source, input, label)
	if err != nil {
		return FavoritePublicAccount{}, err
	}
	// 添加时顺手解析站点头像/昵称（只在启用直连时；失败不影响添加，后续刷新可补齐）。
	if profile, ok := s.fetchPublicProfile(ctx, account); ok {
		applyPublicProfile(&account, profile)
	}
	s.publicMu.Lock()
	defer s.publicMu.Unlock()
	accounts, err := s.loadPublicAccounts(ctx)
	if err != nil {
		return FavoritePublicAccount{}, err
	}
	for i := range accounts {
		if accounts[i].ID == account.ID {
			changed := false
			if updated := backfillPublicProfile(&accounts[i], account); updated {
				changed = true
			}
			if changed {
				if err := s.savePublicAccounts(ctx, accounts); err != nil {
					return FavoritePublicAccount{}, err
				}
			}
			return accounts[i], nil
		}
	}
	account.CreatedAt = s.now()
	accounts = append(accounts, account)
	if err := s.savePublicAccounts(ctx, accounts); err != nil {
		return FavoritePublicAccount{}, err
	}
	return account, nil
}

func applyPublicProfile(account *FavoritePublicAccount, profile SiteProfile) {
	if account == nil {
		return
	}
	if name := strings.TrimSpace(profile.Name); name != "" {
		account.Name = name
	}
	if avatar := cleanProfileAvatar(profile.Avatar); avatar != "" {
		account.Avatar = avatar
	}
}

// backfillPublicProfile 把新查到的资料补到已有账号上（只在非空时覆盖，返回是否有变化）。
func backfillPublicProfile(existing *FavoritePublicAccount, fresh FavoritePublicAccount) bool {
	if existing == nil {
		return false
	}
	changed := false
	if name := strings.TrimSpace(fresh.Name); name != "" && existing.Name != name {
		existing.Name = name
		changed = true
	}
	if avatar := strings.TrimSpace(fresh.Avatar); avatar != "" && existing.Avatar != avatar {
		existing.Avatar = avatar
		changed = true
	}
	return changed
}

// refreshPublicAccountProfile 刷新某个公开主页账号的昵称/头像并落盘，返回更新后的账号。
func (s *favoriteService) refreshPublicAccountProfile(ctx context.Context, account FavoritePublicAccount) FavoritePublicAccount {
	profile, ok := s.fetchPublicProfile(ctx, account)
	if !ok {
		return account
	}
	updated := account
	applyPublicProfile(&updated, profile)
	if updated.Name == account.Name && updated.Avatar == account.Avatar {
		return account
	}
	s.publicMu.Lock()
	defer s.publicMu.Unlock()
	accounts, err := s.loadPublicAccounts(ctx)
	if err != nil {
		return updated
	}
	replaced := false
	for i := range accounts {
		if accounts[i].ID == account.ID && accounts[i].Source == account.Source {
			applyPublicProfile(&accounts[i], profile)
			updated = accounts[i]
			replaced = true
			break
		}
	}
	if replaced {
		_ = s.savePublicAccounts(ctx, accounts)
	}
	return updated
}

// updatePublicAccountProfileFromFeed 用 RSSHub feed 里的标题/图标兜底刷新公开账号资料
// （典型：知乎未登录时 members 接口 403，但 /zhihu/people/activities/:token 的 channel
// title 带「某某的知乎动态」、image 带头像）。只更新仍存在的账号，不复活已删除账号。
func (s *favoriteService) updatePublicAccountProfileFromFeed(ctx context.Context, account FavoritePublicAccount, route string, feed *gofeed.Feed) {
	profile, ok := publicProfileFromFeed(account.Source, route, feed)
	if !ok {
		return
	}
	s.publicMu.Lock()
	defer s.publicMu.Unlock()
	accounts, err := s.loadPublicAccounts(ctx)
	if err != nil {
		return
	}
	for i := range accounts {
		if accounts[i].ID == account.ID && accounts[i].Source == account.Source {
			fresh := FavoritePublicAccount{Name: profile.Name, Avatar: profile.Avatar}
			if !backfillPublicProfile(&accounts[i], fresh) {
				return
			}
			_ = s.savePublicAccounts(ctx, accounts)
			return
		}
	}
}

func publicProfileFromFeed(source, route string, feed *gofeed.Feed) (SiteProfile, bool) {
	if source != model.FavoriteSourceZhihu || feed == nil {
		return SiteProfile{}, false
	}
	parts := splitURLPath(route)
	// 只有主页动态路由能确定 feed 属于某个知乎用户；收藏夹/专栏等路由的标题不是用户名。
	if len(parts) < 4 || parts[0] != model.FavoriteSourceZhihu || parts[1] != "people" || parts[2] != "activities" {
		return SiteProfile{}, false
	}
	name := ""
	title := strings.TrimSpace(feed.Title)
	for _, suffix := range []string{"的知乎动态", "的知乎想法", "的知乎回答", "的知乎文章"} {
		if strings.HasSuffix(title, suffix) && len(title) > len(suffix) {
			name = strings.TrimSpace(strings.TrimSuffix(title, suffix))
			break
		}
	}
	avatar := ""
	if feed.Image != nil {
		avatar = cleanProfileAvatar(feed.Image.URL)
	}
	if name == "" && avatar == "" {
		return SiteProfile{}, false
	}
	return SiteProfile{Name: name, Avatar: avatar}, true
}

func (s *favoriteService) DeletePublicAccount(ctx context.Context, accountID string) error {
	var removed FavoritePublicAccount
	// 先在 publicMu 内摘掉账号并落盘，释放 publicMu 后再取来源同步锁清理数据：
	// 避免与「持来源同步锁 → 读取公开账号」的同步路径形成 ABBA 死锁。
	err := func() error {
		s.publicMu.Lock()
		defer s.publicMu.Unlock()
		accounts, err := s.loadPublicAccounts(ctx)
		if err != nil {
			return err
		}
		kept := make([]FavoritePublicAccount, 0, len(accounts))
		found := false
		for _, account := range accounts {
			if account.ID == accountID {
				found = true
				removed = account
				continue
			}
			kept = append(kept, account)
		}
		if !found {
			return ErrFavoritePublicAccountNotFound
		}
		return s.savePublicAccounts(ctx, kept)
	}()
	if err != nil {
		return err
	}
	if _, err := s.DeleteAccountData(ctx, removed.Source, removed.ID); err != nil {
		return fmt.Errorf("清理已删除公开账号的收藏数据失败: %w", err)
	}
	return nil
}

// DeleteAccountData 删除账号时清理该账号收藏数据。
// 与整来源同步 / 单账号刷新 / 后台补齐共用来源同步锁，避免「同步或后台页正在写入 →
// 删除刚清完 → 被写入的收藏和范围又复活」的竞态；删除拿到锁后清理的一定是最终状态。
func (s *favoriteService) DeleteAccountData(ctx context.Context, source, accountKey string) (int64, error) {
	accountKey = strings.TrimSpace(accountKey)
	if accountKey == "" {
		return 0, nil
	}
	source = strings.TrimSpace(source)
	mu := s.sourceSyncMutex(source)
	mu.Lock()
	defer mu.Unlock()
	return s.repo.DeleteAccountData(ctx, source, accountKey)
}

func (s *favoriteService) rssHubConfig(ctx context.Context) (baseURL, accessKey string) {
	baseURL = "https://rsshub.app"
	if s.settings != nil {
		if setting, err := s.settings.Get(ctx, "plugin.rsshub.base_url"); err == nil && setting != nil && strings.TrimSpace(setting.Value) != "" {
			baseURL = strings.TrimSpace(setting.Value)
		}
		if setting, err := s.settings.Get(ctx, "plugin.rsshub.access_key"); err == nil && setting != nil {
			accessKey = strings.TrimSpace(setting.Value)
		}
	}
	return strings.TrimRight(baseURL, "/"), accessKey
}

func buildRSSHubURL(baseURL, accessKey, route string) (string, error) {
	base, err := url.Parse(strings.TrimRight(baseURL, "/"))
	if err != nil || base.Scheme == "" || base.Host == "" {
		return "", fmt.Errorf("RSSHub 实例地址不正确: %s", baseURL)
	}
	routeURL, err := url.Parse(route)
	if err != nil {
		return "", err
	}
	base.Path = strings.TrimRight(base.Path, "/") + "/" + strings.TrimLeft(routeURL.Path, "/")
	query := routeURL.Query()
	if accessKey != "" {
		query.Set("key", accessKey)
	}
	base.RawQuery = query.Encode()
	return base.String(), nil
}

func (s *favoriteService) fetchPublicAccount(ctx context.Context, account FavoritePublicAccount) ([]model.Favorite, bool, []string, error) {
	if !supportedPublicFavoriteSource(account.Source) {
		return nil, false, nil, ErrFavoritePublicUnsupported
	}
	baseURL, accessKey := s.rssHubConfig(ctx)
	items := make([]model.Favorite, 0, 64)
	client := s.httpClient(ctx)
	parser := gofeed.NewParser()
	routeErrors := make([]string, 0, len(account.Routes))
	warnings := make([]string, 0)
	succeeded := 0
	truncated := false
	directEnabled := s.directPublicFetchEnabled() && account.Source == model.FavoriteSourceBilibili
	accountLabel := strings.TrimSpace(account.Label)
	if accountLabel == "" {
		accountLabel = strings.TrimSpace(account.Input)
	}
	// 收藏范围口径：B站只拉收藏，不拉点赞。旧版本保存的公开来源会带 /bilibili/user/like/ 路由，
	// 这里直接剪掉，避免升级后继续把点赞视频拉进收藏视图。
	routes := make([]string, 0, len(account.Routes))
	for _, route := range account.Routes {
		if account.Source == model.FavoriteSourceBilibili && bilibiliPublicLikeRoute(route) {
			continue
		}
		routes = append(routes, route)
	}
	if len(routes) == 0 {
		return nil, false, nil, errors.New("该公开来源只配置了 B站点赞范围，收藏视图不拉点赞；请改为 B站主页或收藏夹链接")
	}
	for _, route := range routes {
		var directErr error
		// B站收藏夹（整主页收藏 / 单个收藏夹）优先直连公开 API：RSSHub 旧接口常返回空或 503，
		// 直连还能拿到真实收藏夹标题；直连失败再退回 RSSHub 路由。
		if directEnabled {
			if uid, ok := bilibiliPublicAllFavUID(route); ok {
				fetched, directTruncated, directWarning, err := s.fetchBilibiliPublicFolders(ctx, account, uid)
				if err == nil {
					succeeded++
					if directTruncated {
						truncated = true
					}
					if directWarning != "" {
						warnings = append(warnings, "公开来源「"+accountLabel+"」："+directWarning)
					}
					items = append(items, fetched...)
					continue
				}
				directErr = err
			} else if uid, fid, ok := bilibiliPublicSingleFavFID(route); ok {
				fetched, directTruncated, err := s.fetchBilibiliPublicFolderByID(ctx, account, uid, fid, route)
				if err == nil {
					succeeded++
					if directTruncated {
						truncated = true
						warnings = append(warnings, fmt.Sprintf(
							"公开来源「%s」：收藏夹超过 %d 条，仅同步前 %d 条",
							accountLabel, publicBilibiliItemsPerFolderCap, publicBilibiliItemsPerFolderCap,
						))
					} else if len(fetched) == 0 {
						warnings = append(warnings, "公开来源「"+accountLabel+"」：该收藏夹暂无公开收藏数据；请在 B站空间「收藏」中确认收藏夹已公开或添加内容后再刷新")
					}
					items = append(items, fetched...)
					continue
				}
				directErr = err
			}
		}
		recordRouteError := func(reason string) {
			if directErr != nil {
				routeErrors = append(routeErrors, directErr.Error()+"；"+reason)
				return
			}
			routeErrors = append(routeErrors, reason)
		}
		feedURL, err := buildRSSHubURL(baseURL, accessKey, route)
		if err != nil {
			return nil, false, nil, err
		}
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, feedURL, nil)
		if err != nil {
			return nil, false, nil, err
		}
		req.Header.Set("User-Agent", favoriteUserAgent)
		req.Header.Set("Accept", "application/rss+xml, application/atom+xml, application/xml, text/xml, */*")
		resp, err := client.Do(req)
		if err != nil {
			recordRouteError(fmt.Sprintf("RSSHub 路由 %s 拉取失败: %v", route, err))
			continue
		}
		body, readErr := io.ReadAll(io.LimitReader(resp.Body, 8<<20))
		resp.Body.Close()
		if readErr != nil {
			recordRouteError(fmt.Sprintf("读取 RSSHub 路由 %s 响应失败: %v", route, readErr))
			continue
		}
		if resp.StatusCode < 200 || resp.StatusCode >= 300 {
			recordRouteError(fmt.Sprintf(
				"RSSHub 路由 %s 返回 HTTP %d%s",
				route, resp.StatusCode, rssHubErrorSuffix(route, body),
			))
			continue
		}
		feed, parseErr := parser.Parse(bytes.NewReader(body))
		if parseErr != nil {
			recordRouteError(fmt.Sprintf("解析 RSSHub 路由 %s 输出失败: %v", route, parseErr))
			continue
		}
		// 知乎公开成员接口匿名常被 403；feed 的 channel title/image 带昵称头像，顺手兜底落盘。
		s.updatePublicAccountProfileFromFeed(ctx, account, route, feed)
		routeItems := make([]model.Favorite, 0, len(feed.Items))
		for _, item := range feed.Items {
			if fav, ok := favoriteFromRSSItem(account, route, item); ok {
				routeItems = append(routeItems, fav)
			}
		}
		if directErr != nil && len(routeItems) == 0 {
			// 直连已经给出可读原因，RSSHub 也只是空结果：不要把它当成功吞掉。
			recordRouteError(fmt.Sprintf("RSSHub 路由 %s 未返回可用内容", route))
			continue
		}
		succeeded++
		items = append(items, routeItems...)
	}
	if succeeded == 0 {
		// 所有路由都失败：把每条路由的真实失败原因合并返回，避免只暴露首页 HTML 片段。
		if len(routeErrors) == 0 {
			return nil, false, nil, fmt.Errorf("RSSHub 未返回可用内容")
		}
		return nil, false, nil, errors.New(strings.Join(routeErrors, "；"))
	}
	if len(routeErrors) > 0 {
		// 部分路由失败（如收藏夹直连失败或回退 RSSHub 失败）：必须标记 truncated 阻止清理，
		// 否则会把失败路由对应的本地收藏误删；同时把原因写进 warnings 让前端可见。
		truncated = true
		warnings = append(warnings, "公开来源「"+accountLabel+"」部分内容拉取失败："+strings.Join(routeErrors, "；"))
	}
	if account.Source == model.FavoriteSourceBilibili && len(items) == 0 && len(routeErrors) == 0 {
		// RSSHub/直连都成功但确实为空：明确提示无公开数据并给出开启公开的引导。
		combined := strings.Join(warnings, "；")
		if !strings.Contains(combined, "暂无公开收藏数据") {
			warnings = append(warnings, "公开来源「"+accountLabel+"」：该用户暂无公开收藏数据；请在 B站空间「收藏」中将收藏夹设为公开后再刷新")
		}
	}
	// 至少一条路由成功（例如某个公开收藏夹为空时只取到可用那部分）。
	return items, truncated, warnings, nil
}

func rssHubErrorSuffix(route string, body []byte) string {
	if len(body) == 0 {
		return ""
	}
	raw := string(body)
	if len(raw) > 64<<10 {
		raw = raw[:64<<10]
	}
	text := stripHTMLTags(raw)
	detail := ""
	if idx := strings.Index(text, "Error Message:"); idx >= 0 {
		detail = strings.TrimSpace(text[idx+len("Error Message:"):])
		for _, marker := range []string{" Route:", " Full Route:", " Node Version:", " Git Hash:", " Helpful Information"} {
			if end := strings.Index(detail, marker); end >= 0 {
				detail = detail[:end]
			}
		}
		detail = strings.TrimSpace(strings.TrimPrefix(strings.TrimSpace(detail), "Error:"))
	}
	if friendly := rssHubFriendlyError(route, detail); friendly != "" {
		return "：" + friendly
	}
	if detail == "" {
		// 没找到标准错误区块时，去掉 RSSHub 首页标题再取正文开头。
		detail = strings.TrimSpace(strings.TrimPrefix(strings.TrimSpace(text), "Welcome to RSSHub!"))
	}
	runes := []rune(strings.TrimSpace(detail))
	if len(runes) == 0 {
		return ""
	}
	if len(runes) > 80 {
		runes = runes[:80]
	}
	return "：" + string(runes)
}

func rssHubFriendlyError(route, detail string) string {
	if detail == "" {
		return ""
	}
	lower := strings.ToLower(detail)
	switch {
	case strings.Contains(detail, "用户隐私设置未公开"):
		return "该用户未公开收藏（B 站隐私设置未公开，无公开数据）；请在 B站空间「收藏」中将收藏夹设为公开后再刷新"
	case strings.Contains(lower, "this route is empty"):
		return "该用户没有公开收藏数据（无公开数据，内容为空或未公开）；请在 B站空间「收藏」中将收藏夹设为公开后再刷新"
	default:
		return ""
	}
}

var (
	favoriteTagPattern   = regexp.MustCompile(`<[^>]+>`)
	favoriteImagePattern = regexp.MustCompile(`(?i)<img[^>]+src=["']([^"']+)["']`)
	zhihuAnswerPattern   = regexp.MustCompile(`/question/(\d+)/answer/(\d+)`)
	zhihuArticlePattern  = regexp.MustCompile(`/p/(\d+)`)
	zhihuPinPattern      = regexp.MustCompile(`/pin/(\d+)`)
	zhihuZvideoPattern   = regexp.MustCompile(`/zvideo/(\d+)`)
	zhihuAnswerIDPattern = regexp.MustCompile(`/answers/(\d+)`)
	bilibiliBVPattern    = regexp.MustCompile(`BV[0-9A-Za-z]{10}`)
	bilibiliAVPattern    = regexp.MustCompile(`/video/av(\d+)`)
	zhihuActivityPattern = regexp.MustCompile(`^(.+?)\s*(赞同了[^:：]+|收藏了[^:：]+|喜欢了[^:：]+|回答了[^:：]+|发布了[^:：]+|提出了[^:：]+|关注了[^:：]+|评论了[^:：]+)[:：]\s*(.*)$`)
)

func stripHTMLTags(raw string) string {
	text := favoriteTagPattern.ReplaceAllString(raw, " ")
	text = html.UnescapeString(text)
	return strings.Join(strings.Fields(text), " ")
}

func summarizeHTML(raw string, limit int) string {
	text := stripHTMLTags(raw)
	runes := []rune(text)
	if len(runes) > limit {
		runes = runes[:limit]
	}
	return string(runes)
}

func extractFirstImage(raw string) string {
	match := favoriteImagePattern.FindStringSubmatch(raw)
	if len(match) < 2 {
		return ""
	}
	cover := html.UnescapeString(strings.TrimSpace(match[1]))
	if strings.HasPrefix(cover, "//") {
		cover = "https:" + cover
	}
	if strings.HasPrefix(cover, "http://") {
		cover = "https://" + strings.TrimPrefix(cover, "http://")
	}
	return cover
}

func favoritePublishedAt(item *gofeed.Item) *time.Time {
	if item == nil {
		return nil
	}
	if item.PublishedParsed != nil && !item.PublishedParsed.IsZero() {
		t := item.PublishedParsed.UTC()
		return &t
	}
	if item.UpdatedParsed != nil && !item.UpdatedParsed.IsZero() {
		t := item.UpdatedParsed.UTC()
		return &t
	}
	return nil
}

func favoriteItemAuthor(item *gofeed.Item) string {
	if item == nil {
		return ""
	}
	if item.Author != nil && strings.TrimSpace(item.Author.Name) != "" {
		return strings.TrimSpace(item.Author.Name)
	}
	for _, author := range item.Authors {
		if author != nil && strings.TrimSpace(author.Name) != "" {
			return strings.TrimSpace(author.Name)
		}
	}
	return ""
}

func parseBilibiliVideoLink(raw string) (bvid string, aid int64, canonical string) {
	bvid = bilibiliBVPattern.FindString(raw)
	if match := bilibiliAVPattern.FindStringSubmatch(raw); len(match) == 2 {
		aid, _ = strconv.ParseInt(match[1], 10, 64)
	}
	switch {
	case bvid != "":
		canonical = "https://www.bilibili.com/video/" + bvid
	case aid > 0:
		canonical = fmt.Sprintf("https://www.bilibili.com/video/av%d", aid)
	default:
		canonical = strings.TrimSpace(raw)
	}
	return bvid, aid, canonical
}

func parseZhihuContentLink(raw string) (contentType, contentID, canonical string) {
	switch {
	case zhihuAnswerPattern.MatchString(raw):
		match := zhihuAnswerPattern.FindStringSubmatch(raw)
		canonical = fmt.Sprintf("https://www.zhihu.com/question/%s/answer/%s", match[1], match[2])
		return "answer", match[2], canonical
	case zhihuArticlePattern.MatchString(raw):
		match := zhihuArticlePattern.FindStringSubmatch(raw)
		canonical = fmt.Sprintf("https://zhuanlan.zhihu.com/p/%s", match[1])
		return "article", match[1], canonical
	case zhihuPinPattern.MatchString(raw):
		match := zhihuPinPattern.FindStringSubmatch(raw)
		canonical = fmt.Sprintf("https://www.zhihu.com/pin/%s", match[1])
		return "pin", match[1], canonical
	case zhihuZvideoPattern.MatchString(raw):
		match := zhihuZvideoPattern.FindStringSubmatch(raw)
		canonical = fmt.Sprintf("https://www.zhihu.com/zvideo/%s", match[1])
		return "zvideo", match[1], canonical
	case zhihuAnswerIDPattern.MatchString(raw):
		match := zhihuAnswerIDPattern.FindStringSubmatch(raw)
		canonical = fmt.Sprintf("https://www.zhihu.com/answer/%s", match[1])
		return "answer", match[1], canonical
	default:
		return "", "", strings.TrimSpace(raw)
	}
}

// parseZhihuActivityTitle 解析 RSSHub 知乎动态标题「<用户><动作>: <内容标题>」。
// 动态标题常混入 HTML（<br />、<a ...>），先截掉标签部分再匹配；
// 支持全部动作词识别，最终由 zhihuActivityFolder 过滤掉关注/评论等非内容动态。
func parseZhihuActivityTitle(raw string) (actor, action, title string, ok bool) {
	plain := strings.TrimSpace(raw)
	if idx := strings.IndexByte(plain, '<'); idx >= 0 {
		plain = plain[:idx]
	}
	plain = stripHTMLTags(plain)
	match := zhihuActivityPattern.FindStringSubmatch(plain)
	if len(match) != 4 {
		return "", "", "", false
	}
	actor = strings.TrimSpace(match[1])
	action = strings.TrimSpace(match[2])
	title = strings.TrimSpace(match[3])
	if actor == "" || action == "" {
		return "", "", "", false
	}
	return actor, action, title, true
}

// legacyPublicOutOfScope 返回旧版本公开账号会拉取、现在已不属于收藏范围的文件夹与条目 ID 前缀。
// 用于刷新公开账号时清掉遗留的「公开点赞」，即使本次拉取被截断或部分失败也能按口径清理。
func legacyPublicOutOfScope(source string) (folders []string, idPrefix string) {
	switch source {
	case model.FavoriteSourceBilibili:
		return []string{"公开点赞"}, "public:bilibili:like:"
	case model.FavoriteSourceZhihu:
		// 公开主页只保留动态流里的「赞同 / 收藏」；回答、发布（公开动态）不再入库并清掉旧数据。
		return []string{"公开动态"}, ""
	default:
		return nil, ""
	}
}

// zhihuActivityFolder 把知乎公开动态动作映射到收藏夹。
// 收藏视图的知乎范围是赞同 / 收藏 / 划线；公开主页只有 RSSHub 动态 feed，
// 没有独立的赞同/收藏列表，因此只从动态动作里筛选「赞同 / 收藏」，
// 回答、发布（公开动态）与关注、评论等一律跳过。
func zhihuActivityFolder(action string) (folder string, ok bool) {
	switch {
	case strings.Contains(action, "赞同"):
		return "公开赞同", true
	case strings.Contains(action, "收藏"), strings.Contains(action, "喜欢"):
		return "公开收藏", true
	default:
		return "", false
	}
}

func favoriteFromRSSItem(account FavoritePublicAccount, route string, item *gofeed.Item) (model.Favorite, bool) {
	if item == nil {
		return model.Favorite{}, false
	}
	link := strings.TrimSpace(item.Link)
	if link == "" {
		return model.Favorite{}, false
	}
	rawContent := strings.TrimSpace(item.Content)
	if rawContent == "" {
		rawContent = strings.TrimSpace(item.Description)
	}
	cover := extractFirstImage(rawContent)
	if cover == "" && item.Image != nil {
		cover = strings.TrimSpace(item.Image.URL)
	}
	summary := summarizeHTML(rawContent, 240)
	title := strings.TrimSpace(item.Title)
	author := favoriteItemAuthor(item)
	published := favoritePublishedAt(item)

	fav := model.Favorite{
		Source:      account.Source,
		Title:       title,
		Author:      author,
		CoverURL:    cover,
		Summary:     summary,
		Content:     rawContent,
		PublishedAt: published,
	}
	switch account.Source {
	case model.FavoriteSourceBilibili:
		if bilibiliPublicLikeRoute(route) {
			// 收藏视图只拉收藏；即使旧配置或路由里夹带点赞，也不入库。
			return model.Favorite{}, false
		}
		bvid, aid, canonical := parseBilibiliVideoLink(link)
		fav.URL = canonical
		fav.Folder = "公开收藏"
		idPart := bvid
		if idPart == "" && aid > 0 {
			idPart = "av" + strconv.FormatInt(aid, 10)
		}
		if idPart == "" {
			idPart = fmt.Sprintf("%x", sha1.Sum([]byte(canonical)))[:12]
		}
		fav.SourceItemID = "public:bilibili:fav:" + idPart
		meta, _ := json.Marshal(map[string]any{
			"origin":    "rsshub",
			"accountId": account.ID,
			"route":     route,
			"bvid":      bvid,
			"aid":       aid,
		})
		fav.SourceMeta = string(meta)
	case model.FavoriteSourceZhihu:
		action := ""
		if strings.Contains(route, "/people/activities/") {
			actor, parsedAction, activityTitle, ok := parseZhihuActivityTitle(title)
			if !ok {
				return model.Favorite{}, false
			}
			folder, supported := zhihuActivityFolder(parsedAction)
			if !supported {
				return model.Favorite{}, false
			}
			action = parsedAction
			title = activityTitle
			fav.Folder = folder
			if author == "" {
				author = actor
			}
			fav.Title = title
			fav.Author = author
		}
		contentType, contentID, canonical := parseZhihuContentLink(link)
		if strings.Contains(route, "/people/activities/") && contentType == "" {
			// 动态流里的问题/专栏等没有可收藏正文，跳过（关注问题、提出问题等）
			return model.Favorite{}, false
		}
		if action == "" {
			fav.Folder = "公开收藏夹"
		}
		fav.URL = canonical
		idPart := contentID
		if idPart == "" {
			idPart = fmt.Sprintf("%x", sha1.Sum([]byte(canonical)))[:12]
		}
		fav.SourceItemID = fmt.Sprintf("public:zhihu:%s:%s", contentType, idPart)
		meta, _ := json.Marshal(map[string]any{
			"origin":      "rsshub",
			"accountId":   account.ID,
			"route":       route,
			"contentType": contentType,
			"contentId":   contentID,
		})
		fav.SourceMeta = string(meta)
	default:
		return model.Favorite{}, false
	}
	if strings.TrimSpace(fav.Title) == "" {
		fav.Title = summary
	}
	if fav.Summary == "" && rawContent != "" {
		fav.Summary = summarizeHTML(rawContent, 240)
	}
	return fav, true
}
