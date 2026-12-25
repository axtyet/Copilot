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
)

// FavoritePublicAccount 通过 RSSHub 拉取的公开账号/收藏夹来源（免登录）。
// Input 保留用户输入的主页或路由，Routes 是生成好的 RSSHub 路径（不含实例域名/key）。
type FavoritePublicAccount struct {
	ID        string    `json:"id"`
	Source    string    `json:"source"`
	Input     string    `json:"input"`
	Label     string    `json:"label"`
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
		routes := []string{"/bilibili/user/like/" + uid}
		fid := strings.TrimSpace(u.Query().Get("fid"))
		if favoriteDigitsPattern.MatchString(fid) {
			routes = append(routes, "/bilibili/fav/"+uid+"/"+fid)
		} else {
			routes = append(routes, "/bilibili/user/fav/"+uid)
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
		case len(segments) >= 4 && segments[1] == "user" && (segments[2] == "like" || segments[2] == "fav") && favoriteDigitsPattern.MatchString(segments[3]):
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
			if len(routes) > 1 && strings.HasPrefix(routes[1], "/bilibili/fav/") {
				parts := splitURLPath(routes[1])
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
	accounts, err := s.loadPublicAccounts(ctx)
	if err != nil {
		return FavoritePublicAccount{}, err
	}
	for _, existing := range accounts {
		if existing.ID == account.ID {
			return existing, nil
		}
	}
	account.CreatedAt = s.now()
	accounts = append(accounts, account)
	if err := s.savePublicAccounts(ctx, accounts); err != nil {
		return FavoritePublicAccount{}, err
	}
	return account, nil
}

func (s *favoriteService) DeletePublicAccount(ctx context.Context, accountID string) error {
	accounts, err := s.loadPublicAccounts(ctx)
	if err != nil {
		return err
	}
	kept := make([]FavoritePublicAccount, 0, len(accounts))
	found := false
	for _, account := range accounts {
		if account.ID == accountID {
			found = true
			continue
		}
		kept = append(kept, account)
	}
	if !found {
		return ErrFavoritePublicAccountNotFound
	}
	return s.savePublicAccounts(ctx, kept)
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

func (s *favoriteService) fetchPublicAccount(ctx context.Context, account FavoritePublicAccount) ([]model.Favorite, bool, error) {
	if !supportedPublicFavoriteSource(account.Source) {
		return nil, false, ErrFavoritePublicUnsupported
	}
	baseURL, accessKey := s.rssHubConfig(ctx)
	items := make([]model.Favorite, 0, 64)
	client := s.httpClient(ctx)
	parser := gofeed.NewParser()
	for _, route := range account.Routes {
		feedURL, err := buildRSSHubURL(baseURL, accessKey, route)
		if err != nil {
			return nil, false, err
		}
		req, err := http.NewRequestWithContext(ctx, http.MethodGet, feedURL, nil)
		if err != nil {
			return nil, false, err
		}
		req.Header.Set("User-Agent", favoriteUserAgent)
		req.Header.Set("Accept", "application/rss+xml, application/atom+xml, application/xml, text/xml, */*")
		resp, err := client.Do(req)
		if err != nil {
			return nil, false, fmt.Errorf("RSSHub 拉取失败: %w", err)
		}
		body, readErr := io.ReadAll(io.LimitReader(resp.Body, 8<<20))
		resp.Body.Close()
		if readErr != nil {
			return nil, false, fmt.Errorf("读取 RSSHub 响应失败: %w", readErr)
		}
		if resp.StatusCode < 200 || resp.StatusCode >= 300 {
			snippet := strings.TrimSpace(string(body[:minInt(len(body), 140)]))
			return nil, false, fmt.Errorf("RSSHub 路由 %s 返回 HTTP %d%s", route, resp.StatusCode, rssHubErrorSuffix(snippet))
		}
		feed, err := parser.Parse(bytes.NewReader(body))
		if err != nil {
			return nil, false, fmt.Errorf("解析 RSSHub 输出失败: %w", err)
		}
		for _, item := range feed.Items {
			if fav, ok := favoriteFromRSSItem(account, route, item); ok {
				items = append(items, fav)
			}
		}
	}
	return items, false, nil
}

func rssHubErrorSuffix(snippet string) string {
	if snippet == "" {
		return ""
	}
	// RSSHub 错误页是 HTML，截取纯文本开头帮助定位路由/上游问题。
	text := strings.Join(strings.Fields(stripHTMLTags(snippet)), " ")
	if text == "" {
		return ""
	}
	runes := []rune(text)
	if len(runes) > 80 {
		runes = runes[:80]
	}
	return "：" + string(runes)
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
	zhihuActivityPattern = regexp.MustCompile(`^(.*?)(赞同[^:：]*|收藏[^:：]*)[:：]\s*(.+)$`)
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
		bvid, aid, canonical := parseBilibiliVideoLink(link)
		fav.URL = canonical
		folderKey := "fav"
		fav.Folder = "公开收藏"
		if strings.Contains(route, "/like/") {
			folderKey = "like"
			fav.Folder = "公开点赞"
		}
		idPart := bvid
		if idPart == "" && aid > 0 {
			idPart = "av" + strconv.FormatInt(aid, 10)
		}
		if idPart == "" {
			idPart = fmt.Sprintf("%x", sha1.Sum([]byte(canonical)))[:12]
		}
		fav.SourceItemID = "public:bilibili:" + folderKey + ":" + idPart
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
			match := zhihuActivityPattern.FindStringSubmatch(title)
			if len(match) != 4 {
				return model.Favorite{}, false
			}
			actor := strings.TrimSpace(match[1])
			action = match[2]
			title = strings.TrimSpace(match[3])
			if author == "" {
				author = actor
			}
			fav.Title = title
			fav.Author = author
		}
		contentType, contentID, canonical := parseZhihuContentLink(link)
		if action != "" {
			if strings.Contains(action, "赞同") {
				fav.Folder = "公开赞同"
			} else {
				fav.Folder = "公开收藏"
			}
		} else {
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
