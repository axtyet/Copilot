package service

import (
	"context"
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
	"sync"
	"time"

	"krss/backend/internal/model"
)

// defaultZhihuRequestDelay 知乎接口请求最小间隔：同步翻页/连续取正文时放慢节奏，
// 避免短时间连发触发知乎反爬（40352/40362）。单测可用 WithRequestDelay(0) 关掉。
const defaultZhihuRequestDelay = 300 * time.Millisecond

type zhihuFavoriteAdapter struct {
	baseURL        string
	collectionsCap int
	pagesPerCap    int
	requestDelay   time.Duration

	paceMu      sync.Mutex
	lastRequest time.Time
}

func NewZhihuFavoriteAdapter(baseURL string) *zhihuFavoriteAdapter {
	if strings.TrimSpace(baseURL) == "" {
		baseURL = "https://www.zhihu.com"
	}
	return &zhihuFavoriteAdapter{
		baseURL:        strings.TrimRight(baseURL, "/"),
		collectionsCap: 100,
		pagesPerCap:    25, // 每个收藏夹最多 500 条
		requestDelay:   defaultZhihuRequestDelay,
	}
}

// WithRequestDelay 覆盖请求间隔（单测传 0 直接关闭）。
func (a *zhihuFavoriteAdapter) WithRequestDelay(delay time.Duration) *zhihuFavoriteAdapter {
	a.requestDelay = delay
	return a
}

func (a *zhihuFavoriteAdapter) ID() string   { return model.FavoriteSourceZhihu }
func (a *zhihuFavoriteAdapter) Name() string { return "知乎" }

func (a *zhihuFavoriteAdapter) pace(ctx context.Context) error {
	if a.requestDelay <= 0 {
		return nil
	}
	a.paceMu.Lock()
	now := time.Now()
	wait := a.requestDelay - now.Sub(a.lastRequest)
	if wait < 0 {
		wait = 0
	}
	a.lastRequest = now.Add(wait)
	a.paceMu.Unlock()
	if wait <= 0 {
		return nil
	}
	timer := time.NewTimer(wait)
	defer timer.Stop()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-timer.C:
		return nil
	}
}

func (a *zhihuFavoriteAdapter) do(ctx context.Context, client *http.Client, method, fullURL, cookie string, body io.Reader) ([]byte, int, error) {
	if err := a.pace(ctx); err != nil {
		return nil, 0, err
	}
	req, err := http.NewRequestWithContext(ctx, method, fullURL, body)
	if err != nil {
		return nil, 0, err
	}
	req.Header.Set("User-Agent", zhihuDesktopUA)
	req.Header.Set("Accept-Language", "zh-CN,zh;q=0.9")
	req.Header.Set("Referer", "https://www.zhihu.com/")
	req.Header.Set("Origin", "https://www.zhihu.com")
	req.Header.Set("Accept", "application/json, text/plain, */*")
	req.Header.Set("x-requested-with", "fetch")
	req.Header.Set("x-zse-93", zhihuZSE93)
	req.Header.Set("x-zse-96", zhihuCreateZSE96(fullURL, extractCookieValue(cookie, "d_c0")))
	req.Header.Set("sec-ch-ua", `"Chromium";v="122", "Not(A:Brand";v="24", "Google Chrome";v="122"`)
	req.Header.Set("sec-ch-ua-mobile", "?0")
	req.Header.Set("sec-ch-ua-platform", `"Windows"`)
	req.Header.Set("sec-fetch-dest", "empty")
	req.Header.Set("sec-fetch-mode", "cors")
	req.Header.Set("sec-fetch-site", "same-origin")
	if xsrf := extractCookieValue(cookie, "_xsrf"); xsrf != "" {
		req.Header.Set("x-xsrftoken", xsrf)
	}
	if cookie != "" {
		req.Header.Set("Cookie", cookie)
	}
	if body != nil {
		req.Header.Set("Content-Type", "application/json")
	}
	resp, err := client.Do(req)
	if err != nil {
		return nil, 0, err
	}
	data, err := readJSONBody(resp)
	if err != nil {
		return nil, resp.StatusCode, err
	}
	return data, resp.StatusCode, nil
}

// zhihuErrorBody 解析知乎错误 JSON：常见形态 {"error":{"code":40352,"message":"...","need_login":false}}。
func zhihuErrorBody(body []byte) (code int, message string, needLogin bool) {
	var payload struct {
		Error *struct {
			Code      int    `json:"code"`
			Message   string `json:"message"`
			Msg       string `json:"msg"`
			NeedLogin bool   `json:"need_login"`
		} `json:"error"`
		Code      int    `json:"code"`
		Message   string `json:"message"`
		NeedLogin bool   `json:"need_login"`
	}
	if err := json.Unmarshal(body, &payload); err != nil {
		return 0, "", false
	}
	if payload.Error != nil {
		message = strings.TrimSpace(payload.Error.Message)
		if message == "" {
			message = strings.TrimSpace(payload.Error.Msg)
		}
		return payload.Error.Code, message, payload.Error.NeedLogin
	}
	return payload.Code, strings.TrimSpace(payload.Message), payload.NeedLogin
}

func zhihuRiskControlMessage(body []byte) (bool, string) {
	code, message, _ := zhihuErrorBody(body)
	if code == 40352 || code == 40362 {
		return true, message
	}
	if message != "" && (strings.Contains(message, "网络环境") || strings.Contains(message, "安全验证") ||
		strings.Contains(message, "风控") || strings.Contains(message, "异常")) {
		return true, message
	}
	return false, message
}

func zhihuLoginRequiredError() error {
	return fmt.Errorf("%w: 知乎 Cookie 未登录或已过期", ErrFavoriteLoginRequired)
}

// zhihuCheckAuth 区分真正的登录失效（401/40353/need_login）与知乎反爬风控（40352/40362 等 403）。
// 以前把所有 403 都报成「未登录或登录已过期」，既误导用户反复重登，也掩盖了请求过密的根因。
func zhihuCheckAuth(status int, body []byte) error {
	if status == http.StatusUnauthorized {
		return zhihuLoginRequiredError()
	}
	if status == http.StatusForbidden {
		code, _, needLogin := zhihuErrorBody(body)
		if needLogin || code == 40353 || code == 10001 {
			return zhihuLoginRequiredError()
		}
		if risk, msg := zhihuRiskControlMessage(body); risk {
			if msg == "" {
				msg = "当前网络环境需要安全验证"
			}
			runes := []rune(msg)
			if len(runes) > 100 {
				msg = string(runes[:100]) + "…"
			}
			if code != 0 {
				return fmt.Errorf("%w: 知乎风控拦截（%d）：%s", ErrFavoriteRiskControl, code, msg)
			}
			return fmt.Errorf("%w: 知乎风控拦截：%s", ErrFavoriteRiskControl, msg)
		}
		return fmt.Errorf("%w: 知乎返回 403，可能触发风控，请在知乎完成安全验证后重试", ErrFavoriteRiskControl)
	}
	if status < 200 || status >= 300 {
		return fmt.Errorf("知乎接口返回 HTTP %d: %s", status, strings.TrimSpace(string(body[:minInt(len(body), 160)])))
	}
	return nil
}

// zhihuID 兼容知乎接口里时而是数字、时而是字符串的 id（如内容 id 可能是
// "1001653673" 或 1001653673），统一按字符串处理，避免整段解析失败。
type zhihuID string

func (id *zhihuID) UnmarshalJSON(data []byte) error {
	trimmed := strings.TrimSpace(string(data))
	if trimmed == "" || trimmed == "null" {
		*id = ""
		return nil
	}
	if trimmed[0] == '"' {
		var value string
		if err := json.Unmarshal(data, &value); err != nil {
			return err
		}
		*id = zhihuID(strings.TrimSpace(value))
		return nil
	}
	*id = zhihuID(trimmed)
	return nil
}

func (id zhihuID) String() string { return string(id) }

type zhihuCollection struct {
	ID        zhihuID `json:"id"`
	Title     string  `json:"title"`
	ItemCount int     `json:"item_count"`
}

type zhihuPaging struct {
	IsEnd bool   `json:"is_end"`
	Next  string `json:"next"`
}

type zhihuMe struct {
	// 知乎 /api/v4/me 的 id 现在是 32 位十六进制字符串（如 e8002099...），
	// 老接口/测试里可能是数字；用 RawMessage 两种都吃得下，否则整段 Unmarshal 失败
	// 会被误判成「无法读取知乎账号信息，请重新登录」。
	ID       json.RawMessage `json:"id"`
	URLToken string          `json:"url_token"`
	Name     string          `json:"name"`
}

// zhihuMeID 把 id 统一成字符串（字符串去引号，数字去空白；空值返回空串）。
func zhihuMeID(raw json.RawMessage) string {
	trimmed := strings.TrimSpace(string(raw))
	if trimmed == "" || trimmed == "null" {
		return ""
	}
	var asString string
	if err := json.Unmarshal(raw, &asString); err == nil {
		return strings.TrimSpace(asString)
	}
	return trimmed
}

func (a *zhihuFavoriteAdapter) fetchCollections(ctx context.Context, client *http.Client, cookie, urlToken string) ([]zhihuCollection, bool, error) {
	// /people/{token}/collections 是「我创建的收藏夹」；少数账号没有 url_token 时退回 /collections。
	endpoints := []string{
		fmt.Sprintf("%s/api/v4/people/%s/collections", a.baseURL, url.PathEscape(urlToken)),
		fmt.Sprintf("%s/api/v4/collections", a.baseURL),
	}
	var lastErr error
	for _, endpoint := range endpoints {
		collections := make([]zhihuCollection, 0)
		truncated := false
		ok := true
		for offset := 0; offset < a.collectionsCap*20; offset += 20 {
			fullURL := endpoint + "?offset=" + strconv.Itoa(offset) + "&limit=20"
			body, status, err := a.do(ctx, client, http.MethodGet, fullURL, cookie, nil)
			if err != nil {
				return nil, false, fmt.Errorf("获取知乎收藏夹失败: %w", err)
			}
			if err := zhihuCheckAuth(status, body); err != nil {
				// 登录失效/风控直接冒泡，不再换端点重试；其它状态码换下一个端点试一次
				if errors.Is(err, ErrFavoriteLoginRequired) || errors.Is(err, ErrFavoriteRiskControl) {
					return nil, false, err
				}
				lastErr = err
				ok = false
				break
			}
			var resp struct {
				Data   []zhihuCollection `json:"data"`
				Paging zhihuPaging       `json:"paging"`
			}
			if err := json.Unmarshal(body, &resp); err != nil {
				lastErr = fmt.Errorf("解析知乎收藏夹失败: %w", err)
				ok = false
				break
			}
			collections = append(collections, resp.Data...)
			if resp.Paging.IsEnd || len(resp.Data) == 0 {
				break
			}
			if len(collections) >= a.collectionsCap {
				if len(collections) > a.collectionsCap {
					collections = collections[:a.collectionsCap]
				}
				truncated = true
				break
			}
		}
		if ok {
			return collections, truncated, nil
		}
	}
	return nil, false, lastErr
}

type zhihuMeResponse struct {
	Data zhihuMe `json:"data"`
}
type zhihuContent struct {
	Type        string  `json:"type"`
	ID          zhihuID `json:"id"`
	Title       string  `json:"title"`
	URL         string  `json:"url"`
	Excerpt     string  `json:"excerpt"`
	ExcerptNew  string  `json:"excerpt_new"`
	Content     string  `json:"content"`
	Thumbnail   string  `json:"thumbnail"`
	ImageURL    string  `json:"image_url"`
	CreatedTime int64   `json:"created_time"`
	UpdatedTime int64   `json:"updated_time"`
	Question    struct {
		ID    zhihuID `json:"id"`
		Title string  `json:"title"`
	} `json:"question"`
	Author struct {
		Name      string `json:"name"`
		URLToken  string `json:"url_token"`
		AvatarURL string `json:"avatar_url"`
	} `json:"author"`
}

type zhihuCollectionItem struct {
	ID          zhihuID      `json:"id"`
	CreatedTime int64        `json:"created_time"`
	UpdatedTime int64        `json:"updated_time"`
	Content     zhihuContent `json:"content"`
}

// zhihuActivity 个人动态（赞同的回答/文章等）；真源接口是
// /api/v3/moments/{url_token}/activities，旧接口 /api/v4/members/{url_token}/activities 兜底。
type zhihuActivity struct {
	Verb        string       `json:"verb"`
	Type        string       `json:"type"`
	Target      zhihuContent `json:"target"`
	Content     zhihuContent `json:"content"`
	CreatedTime int64        `json:"created_time"`
}

func zhihuActivityIsVoteUp(verb string) bool {
	v := strings.ToUpper(strings.TrimSpace(verb))
	return strings.Contains(v, "VOTE_UP") || strings.Contains(v, "VOTEUP") || strings.Contains(v, "LIKE")
}

// zhihuActivityContent 取出「赞同」动作指向的内容（target，少数版本直接铺平或放在 content）。
func zhihuActivityContent(act zhihuActivity) (zhihuContent, bool) {
	if !zhihuActivityIsVoteUp(act.Verb) {
		return zhihuContent{}, false
	}
	content := act.Target
	if content.ID == "" && content.Type == "" {
		content = act.Content
	}
	if content.ID == "" || content.Type == "" {
		return zhihuContent{}, false
	}
	switch strings.ToLower(content.Type) {
	case "answer", "article", "pin", "zvideo":
		return content, true
	default:
		return zhihuContent{}, false
	}
}

func zhihuVotedFolder(contentType string) string {
	switch strings.ToLower(contentType) {
	case "answer":
		return "赞同的回答"
	case "article":
		return "赞同的文章"
	case "pin":
		return "赞同的想法"
	case "zvideo":
		return "赞同的视频"
	default:
		return "赞同"
	}
}

type zhihuFavoriteMeta struct {
	// Origin 为空/collection = 收藏夹条目；vote = 赞同的内容。
	Origin       string  `json:"origin,omitempty"`
	CollectionID zhihuID `json:"collectionId,omitempty"`
	ContentType  string  `json:"contentType"`
	ContentID    zhihuID `json:"contentId"`
}

var zhihuTagPattern = regexp.MustCompile(`<[^>]+>`)

func stripZhihuExcerpt(raw string) string {
	text := zhihuTagPattern.ReplaceAllString(raw, "")
	text = html.UnescapeString(text)
	text = strings.Join(strings.Fields(text), " ")
	return strings.TrimSpace(text)
}

func zhihuCanonicalURL(content zhihuContent) string {
	switch content.Type {
	case "answer":
		if content.Question.ID != "" && content.ID != "" {
			return fmt.Sprintf("https://www.zhihu.com/question/%s/answer/%s", content.Question.ID, content.ID)
		}
		if content.ID != "" {
			return fmt.Sprintf("https://www.zhihu.com/answer/%s", content.ID)
		}
	case "article":
		if content.ID != "" {
			return fmt.Sprintf("https://zhuanlan.zhihu.com/p/%s", content.ID)
		}
	case "pin":
		if content.ID != "" {
			return fmt.Sprintf("https://www.zhihu.com/pin/%s", content.ID)
		}
	case "question":
		if content.ID != "" {
			return fmt.Sprintf("https://www.zhihu.com/question/%s", content.ID)
		}
	}
	return ""
}

func zhihuItemURL(content zhihuContent) string {
	raw := strings.TrimSpace(content.URL)
	if raw != "" {
		normalized := raw
		if strings.HasPrefix(normalized, "//") {
			normalized = "https:" + normalized
		} else if strings.HasPrefix(normalized, "/") {
			normalized = "https://www.zhihu.com" + normalized
		} else if !strings.HasPrefix(normalized, "http://") && !strings.HasPrefix(normalized, "https://") {
			normalized = "https://www.zhihu.com/" + normalized
		}
		// 个人动态里的 target.url 常是 api.zhihu.com/answers/...，展示/插件匹配都该用网页规范链接。
		if parsed, err := url.Parse(normalized); err == nil && strings.EqualFold(parsed.Hostname(), "api.zhihu.com") {
			if canonical := zhihuCanonicalURL(content); canonical != "" {
				return canonical
			}
		}
		return normalized
	}
	if canonical := zhihuCanonicalURL(content); canonical != "" {
		return canonical
	}
	return "https://www.zhihu.com/"
}

func zhihuItemTitle(content zhihuContent, excerpt string) string {
	if t := strings.TrimSpace(content.Title); t != "" {
		return t
	}
	if t := strings.TrimSpace(content.Question.Title); t != "" {
		if content.Type == "answer" && content.Author.Name != "" {
			return t + " · " + content.Author.Name
		}
		return t
	}
	if excerpt != "" {
		runes := []rune(excerpt)
		if len(runes) > 60 {
			runes = runes[:60]
		}
		return string(runes)
	}
	return "知乎收藏"
}

func (a *zhihuFavoriteAdapter) Fetch(ctx context.Context, client *http.Client, cookie string) ([]model.Favorite, bool, error) {
	// 1) 我是谁（拿 url_token）
	meURL := a.baseURL + "/api/v4/me"
	body, status, err := a.do(ctx, client, http.MethodGet, meURL, cookie, nil)
	if err != nil {
		return nil, false, fmt.Errorf("知乎登录态检查失败: %w", err)
	}
	if err := zhihuCheckAuth(status, body); err != nil {
		return nil, false, err
	}
	var meResp zhihuMe
	// /api/v4/me 直接返回用户对象；也兼容 {data: ...} 包一层
	_ = json.Unmarshal(body, &meResp)
	if strings.TrimSpace(meResp.URLToken) == "" && len(meResp.ID) == 0 {
		var wrapped zhihuMeResponse
		if err := json.Unmarshal(body, &wrapped); err == nil {
			meResp = wrapped.Data
		}
	}
	urlToken := strings.TrimSpace(meResp.URLToken)
	if urlToken == "" {
		urlToken = zhihuMeID(meResp.ID)
	}
	if urlToken == "" {
		return nil, false, fmt.Errorf("%w: 无法读取知乎账号信息，请重新登录", ErrFavoriteLoginRequired)
	}

	// 2) 收藏夹列表
	collections, truncated, err := a.fetchCollections(ctx, client, cookie, urlToken)
	if err != nil {
		return nil, false, err
	}

	items := make([]model.Favorite, 0, 64)
	// 同一内容可能既在收藏夹又被赞同；收藏夹优先（保留收藏夹名），赞同列表只补收藏夹里没有的。
	seenContent := make(map[string]bool)
	for _, collection := range collections {
		collectionTruncated := false
		for offset, page := 0, 1; page <= a.pagesPerCap; offset, page = offset+20, page+1 {
			fullURL := fmt.Sprintf("%s/api/v4/collections/%s/items?offset=%d&limit=20", a.baseURL, url.PathEscape(collection.ID.String()), offset)
			body, status, err := a.do(ctx, client, http.MethodGet, fullURL, cookie, nil)
			if err != nil {
				return nil, false, fmt.Errorf("获取知乎收藏夹「%s」失败: %w", collection.Title, err)
			}
			if err := zhihuCheckAuth(status, body); err != nil {
				return nil, false, err
			}
			var resp struct {
				Data   []zhihuCollectionItem `json:"data"`
				Paging zhihuPaging           `json:"paging"`
			}
			if err := json.Unmarshal(body, &resp); err != nil {
				return nil, false, fmt.Errorf("解析知乎收藏夹失败: %w", err)
			}
			for _, rawItem := range resp.Data {
				content := rawItem.Content
				if content.ID == "" && content.Type == "" && rawItem.ID != "" {
					// 少数接口版本把内容字段直接铺在 item 上
					plain, _ := json.Marshal(rawItem)
					var direct zhihuContent
					if json.Unmarshal(plain, &direct) == nil {
						content = direct
					}
				}
				if content.ID == "" && content.Type == "" {
					continue
				}
				excerpt := zhihuExcerpt(content)
				seenContent[content.Type+":"+content.ID.String()] = true
				cover := zhihuFavoriteCover(content)
				authorURL := ""
				if content.Author.URLToken != "" {
					authorURL = "https://www.zhihu.com/people/" + content.Author.URLToken
				}
				published := content.CreatedTime
				if published <= 0 {
					published = content.UpdatedTime
				}
				meta, _ := json.Marshal(zhihuFavoriteMeta{
					CollectionID: collection.ID,
					ContentType:  content.Type,
					ContentID:    content.ID,
				})
				item := model.Favorite{
					Source:       model.FavoriteSourceZhihu,
					SourceItemID: fmt.Sprintf("%s:%s:%s", collection.ID, content.Type, content.ID),
					Title:        zhihuItemTitle(content, excerpt),
					URL:          zhihuItemURL(content),
					Author:       strings.TrimSpace(content.Author.Name),
					AuthorURL:    authorURL,
					CoverURL:     cover,
					Summary:      excerpt,
					Content:      strings.TrimSpace(content.Content),
					Folder:       collection.Title,
					PublishedAt:  unixTimePtr(published),
					SourceMeta:   string(meta),
				}
				saved := rawItem.CreatedTime
				if saved <= 0 {
					saved = rawItem.UpdatedTime
				}
				if saved <= 0 {
					saved = content.CreatedTime
				}
				if saved > 0 {
					item.SavedAt = time.Unix(saved, 0).UTC()
				}
				items = append(items, item)
			}
			if resp.Paging.IsEnd || len(resp.Data) == 0 {
				break
			}
			if page == a.pagesPerCap {
				collectionTruncated = true
			}
		}
		if collectionTruncated {
			truncated = true
		}
	}

	// 3) 赞同的内容（回答 / 文章 / 想法 / 视频），补进同一份收藏视图
	voted, votedTruncated, err := a.fetchVoted(ctx, client, cookie, urlToken)
	if err != nil {
		return nil, false, err
	}
	if votedTruncated {
		truncated = true
	}
	for _, act := range voted {
		content, ok := zhihuActivityContent(act)
		if !ok {
			continue
		}
		key := content.Type + ":" + content.ID.String()
		if seenContent[key] {
			continue
		}
		seenContent[key] = true
		excerpt := zhihuExcerpt(content)
		cover := zhihuFavoriteCover(content)
		authorURL := ""
		if content.Author.URLToken != "" {
			authorURL = "https://www.zhihu.com/people/" + content.Author.URLToken
		}
		published := content.CreatedTime
		if published <= 0 {
			published = content.UpdatedTime
		}
		votedAt := act.CreatedTime
		if votedAt <= 0 {
			votedAt = content.UpdatedTime
		}
		if votedAt <= 0 {
			votedAt = content.CreatedTime
		}
		meta, _ := json.Marshal(zhihuFavoriteMeta{
			Origin:      "vote",
			ContentType: content.Type,
			ContentID:   content.ID,
		})
		item := model.Favorite{
			Source:       model.FavoriteSourceZhihu,
			SourceItemID: fmt.Sprintf("vote:%s:%s", content.Type, content.ID),
			Title:        zhihuItemTitle(content, excerpt),
			URL:          zhihuItemURL(content),
			Author:       strings.TrimSpace(content.Author.Name),
			AuthorURL:    authorURL,
			CoverURL:     cover,
			Summary:      excerpt,
			Content:      strings.TrimSpace(content.Content),
			Folder:       zhihuVotedFolder(content.Type),
			PublishedAt:  unixTimePtr(published),
			SourceMeta:   string(meta),
		}
		if votedAt > 0 {
			item.SavedAt = time.Unix(votedAt, 0).UTC()
		}
		items = append(items, item)
	}
	return items, truncated, nil
}

// zhihuFavoriteCover 收藏封面：优先接口自带的 thumbnail / image_url；
// 知乎收藏夹接口很多条目这两个字段为空，但正文 HTML 里有图，取首图当封面，
// 否则列表卡片永远只有占位图标（用户反馈「有图的要显示图片」）。
func zhihuFavoriteCover(content zhihuContent) string {
	cover := strings.TrimSpace(content.Thumbnail)
	if cover == "" {
		cover = strings.TrimSpace(content.ImageURL)
	}
	if cover == "" {
		cover = extractFirstImage(content.Content)
	}
	if strings.HasPrefix(cover, "//") {
		cover = "https:" + cover
	}
	if strings.HasPrefix(cover, "http://") {
		cover = "https://" + strings.TrimPrefix(cover, "http://")
	}
	return cover
}

// fetchVoted 拉取「我赞同的内容」。知乎没有单独的赞同列表接口，赞同记录混在个人动态里：
// 主用 /api/v3/moments/{token}/activities，返回 404/非 2xx 时退回 /api/v4/members/{token}/activities；
// 只保留 verb 为 ANSWER_VOTE_UP / ARTICLE_VOTE_UP 等赞同动作且 target 是回答/文章/想法/视频的项。
func (a *zhihuFavoriteAdapter) fetchVoted(ctx context.Context, client *http.Client, cookie, urlToken string) ([]zhihuActivity, bool, error) {
	endpoints := []string{
		fmt.Sprintf("%s/api/v3/moments/%s/activities?limit=20&desktop=true", a.baseURL, url.PathEscape(urlToken)),
		fmt.Sprintf("%s/api/v4/members/%s/activities?limit=20&desktop=true", a.baseURL, url.PathEscape(urlToken)),
	}
	const maxPages = 25
	var lastErr error
	allNotFound := true
	for _, endpoint := range endpoints {
		activities := make([]zhihuActivity, 0, 32)
		truncated := false
		nextURL := endpoint
		seenPages := make(map[string]bool)
		ok := true
		for page := 0; page < maxPages && nextURL != ""; page++ {
			if seenPages[nextURL] {
				break
			}
			seenPages[nextURL] = true
			body, status, err := a.do(ctx, client, http.MethodGet, nextURL, cookie, nil)
			if err != nil {
				lastErr = fmt.Errorf("获取知乎赞同内容失败: %w", err)
				allNotFound = false
				ok = false
				break
			}
			if err := zhihuCheckAuth(status, body); err != nil {
				if errors.Is(err, ErrFavoriteLoginRequired) || errors.Is(err, ErrFavoriteRiskControl) {
					return nil, false, err
				}
				lastErr = fmt.Errorf("知乎赞同内容接口 %w", err)
				if status != http.StatusNotFound {
					allNotFound = false
				}
				ok = false
				break
			}
			var resp struct {
				Data   []zhihuActivity `json:"data"`
				Paging zhihuPaging     `json:"paging"`
			}
			if err := json.Unmarshal(body, &resp); err != nil {
				lastErr = fmt.Errorf("解析知乎赞同内容失败: %w", err)
				allNotFound = false
				ok = false
				break
			}
			activities = append(activities, resp.Data...)
			if resp.Paging.IsEnd || len(resp.Data) == 0 {
				break
			}
			next := strings.TrimSpace(resp.Paging.Next)
			if next == "" {
				// 没给 next 时按 offset 翻页（部分接口版本只认 offset）
				parsed, err := url.Parse(endpoint)
				if err != nil {
					break
				}
				q := parsed.Query()
				q.Set("offset", strconv.Itoa((page+1)*20))
				parsed.RawQuery = q.Encode()
				next = parsed.String()
			} else if strings.HasPrefix(next, "/") {
				next = a.baseURL + next
			}
			if page == maxPages-1 {
				truncated = true
			}
			nextURL = next
		}
		if ok {
			return activities, truncated, nil
		}
	}
	if allNotFound {
		// 两个动态接口都 404：视为当前接口版本不支持/无动态，不阻断收藏夹同步。
		return nil, false, nil
	}
	if lastErr == nil {
		lastErr = fmt.Errorf("获取知乎赞同内容失败")
	}
	return nil, false, lastErr
}

// zhihuExcerpt 摘要优先 excerpt / excerpt_new，没有时从正文 HTML 里裁一段。
func zhihuExcerpt(content zhihuContent) string {
	raw := strings.TrimSpace(content.Excerpt)
	if raw == "" {
		raw = strings.TrimSpace(content.ExcerptNew)
	}
	if raw == "" {
		raw = strings.TrimSpace(content.Content)
	}
	text := stripZhihuExcerpt(raw)
	runes := []rune(text)
	if len(runes) > 240 {
		text = string(runes[:240]) + "…"
	}
	return text
}

func (a *zhihuFavoriteAdapter) Remove(ctx context.Context, client *http.Client, cookie string, fav model.Favorite) error {
	var meta zhihuFavoriteMeta
	if err := json.Unmarshal([]byte(fav.SourceMeta), &meta); err != nil || meta.ContentID == "" {
		return fmt.Errorf("知乎收藏条目缺少内容信息，无法取消收藏")
	}
	if meta.Origin == "vote" {
		return a.removeVoted(ctx, client, cookie, meta)
	}
	if meta.CollectionID == "" {
		return fmt.Errorf("知乎收藏条目缺少收藏夹信息，无法取消收藏")
	}
	fullURL := fmt.Sprintf("%s/api/v4/collections/%s/items/%s", a.baseURL, url.PathEscape(meta.CollectionID.String()), url.PathEscape(meta.ContentID.String()))
	body, status, err := a.do(ctx, client, http.MethodDelete, fullURL, cookie, nil)
	if err != nil {
		return fmt.Errorf("知乎取消收藏失败: %w", err)
	}
	if status == http.StatusNotFound {
		// 平台侧已经不存在（可能手动取消过）—— 视为成功，本地跟着删
		return nil
	}
	if err := zhihuCheckAuth(status, body); err != nil {
		return fmt.Errorf("知乎取消收藏失败: %w", err)
	}
	return nil
}

// removeVoted 取消对回答/文章/想法/视频的赞同（POST .../{id}/voters {"vote":0}）。
func (a *zhihuFavoriteAdapter) removeVoted(ctx context.Context, client *http.Client, cookie string, meta zhihuFavoriteMeta) error {
	var resource string
	switch strings.ToLower(meta.ContentType) {
	case "answer":
		resource = "answers"
	case "article":
		resource = "articles"
	case "pin":
		resource = "pins"
	case "zvideo":
		resource = "zvideos"
	default:
		return fmt.Errorf("不支持取消该知乎赞同内容的收藏")
	}
	fullURL := fmt.Sprintf("%s/api/v4/%s/%s/voters", a.baseURL, resource, url.PathEscape(meta.ContentID.String()))
	body, status, err := a.do(ctx, client, http.MethodPost, fullURL, cookie, strings.NewReader(`{"vote":0}`))
	if err != nil {
		return fmt.Errorf("知乎取消赞同失败: %w", err)
	}
	if status == http.StatusNotFound {
		return nil
	}
	if err := zhihuCheckAuth(status, body); err != nil {
		return fmt.Errorf("知乎取消赞同失败: %w", err)
	}
	return nil
}
