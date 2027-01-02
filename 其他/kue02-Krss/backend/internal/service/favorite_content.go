package service

import (
	"context"
	"errors"
	"io"
	"net/http"
	"net/url"
	"path"
	"regexp"
	"strconv"
	"strings"

	"golang.org/x/net/html"

	"github.com/kue02/krss/sdk/model"
)

// FavoriteContent 收藏详情按内容形态按需解析出的可加载内容：
// 文章 -> 可读正文 HTML；播客 -> 可播放音频地址；视频/图片/社交/通知/其他由前端现有视图直接渲染。
type FavoriteContent struct {
	Kind            string  `json:"kind"`
	Content         string  `json:"content,omitempty"`
	AudioURL        string  `json:"audioUrl,omitempty"`
	DurationSeconds float64 `json:"durationSeconds,omitempty"`
	AudioReferer    string  `json:"audioReferer,omitempty"`
}

type favoriteReadability interface {
	FetchReadableFromURL(ctx context.Context, rawURL, cookie string) (string, error)
}

// WithReadability 注入正文抓取能力（收藏文章按需加载全文）。
func (s *favoriteService) WithReadability(readability favoriteReadability) *favoriteService {
	s.readability = readability
	return s
}

// ResolveContent 按收藏当前内容形态解析详情页要加载的内容。
// 同一条收藏的并发请求（双击/多标签）用 singleflight 合并，只向上游取一次。
func (s *favoriteService) ResolveContent(ctx context.Context, favoriteID int64) (FavoriteContent, error) {
	value, err, _ := s.contentGroup.Do(strconv.FormatInt(favoriteID, 10), func() (any, error) {
		return s.resolveContent(ctx, favoriteID)
	})
	if err != nil {
		return FavoriteContent{}, err
	}
	content, _ := value.(FavoriteContent)
	return content, nil
}

func (s *favoriteService) resolveContent(ctx context.Context, favoriteID int64) (FavoriteContent, error) {
	item, err := s.Get(ctx, favoriteID)
	if err != nil {
		return FavoriteContent{}, err
	}
	result := FavoriteContent{Kind: item.Kind}
	// 插件来源：优先走插件正文 / 音频解析能力；插件未实现该能力时回退通用链路。
	if bridge := pluginExtBridge(); bridge != nil && isPluginFavoriteSource(item.Source) {
		if content, err := bridge.FavoriteContent(ctx, item.Source, "", item.SourceItemID, item.URL); err == nil {
			result.Content = content.Content
			result.AudioURL = content.AudioURL
			result.DurationSeconds = content.DurationSeconds
			result.AudioReferer = content.AudioReferer
			return result, nil
		} else if !errors.Is(err, ErrPluginCapabilityUnknown) {
			return FavoriteContent{}, err
		}
	}
	switch item.Kind {
	case model.FavoriteKindArticle:
		content, err := s.fetchFavoriteArticle(ctx, item)
		if err != nil {
			return FavoriteContent{}, err
		}
		result.Content = content
	case model.FavoriteKindPodcast:
		audioURL, duration, referer := s.resolveFavoriteAudio(ctx, item)
		result.AudioURL = audioURL
		result.DurationSeconds = duration
		result.AudioReferer = referer
	}
	return result, nil
}

func (s *favoriteService) favoriteCookie(ctx context.Context, item model.Favorite) string {
	if s.creds == nil {
		return ""
	}
	return s.creds.GetCookie(ctx, item.Source)
}

func (s *favoriteService) fetchFavoriteArticle(ctx context.Context, item model.Favorite) (string, error) {
	if strings.TrimSpace(item.URL) == "" && strings.TrimSpace(item.Content) == "" {
		return "", errors.New("这条收藏没有原文链接，无法加载正文")
	}
	// 1) 同步时平台接口已经带回正文（插件条目随条目返回 content HTML）。
	if content := strings.TrimSpace(item.Content); content != "" && !looksLikeStructuredJSONContent(content) {
		return content, nil
	}
	// 2) 复用订阅条目里已入库的同链接全文，不必再打一次源站。
	if content := s.findCachedEntryContent(ctx, item); content != "" && !looksLikeStructuredJSONContent(content) {
		s.saveFavoriteContent(ctx, item.ID, content)
		return content, nil
	}
	if strings.TrimSpace(item.URL) == "" {
		return "", errors.New("这条收藏没有原文链接，无法加载正文")
	}
	// 3) 通用可读正文抓取（站点专属接口已随内置来源移除，由插件正文解析能力提供）。
	if s.readability == nil {
		return "", errors.New("正文抓取服务不可用")
	}
	content, err := s.readability.FetchReadableFromURL(ctx, item.URL, s.favoriteCookie(ctx, item))
	if err != nil {
		return "", errors.New("加载原文失败: " + err.Error())
	}
	if strings.TrimSpace(content) == "" || looksLikeStructuredJSONContent(content) {
		return "", errors.New("没有提取到可读正文")
	}
	s.saveFavoriteContent(ctx, item.ID, content)
	return content, nil
}

func (s *favoriteService) saveFavoriteContent(ctx context.Context, favoriteID int64, content string) {
	if s.repo == nil || favoriteID <= 0 || strings.TrimSpace(content) == "" {
		return
	}
	_ = s.repo.UpdateContent(ctx, favoriteID, content)
}

// looksLikeStructuredJSONContent 有些 JSON 接口地址会被 readability 当成网页，
// 把整段 JSON 包成正文；这种内容不能当文章渲染，交给前端显示加载失败与摘要兜底。
func looksLikeStructuredJSONContent(content string) bool {
	text := structurlessHTMLText(content)
	if len(text) < 20 {
		return false
	}
	if text[0] != '{' && text[0] != '[' {
		return false
	}
	head := text[:minInt(len(text), 120)]
	return strings.Contains(head, `"`) && (strings.Contains(head, `":`) || strings.Contains(head, `": `))
}

func structurlessHTMLText(content string) string {
	stripped := regexp.MustCompile(`(?s)<[^>]*>`).ReplaceAllString(content, "")
	return strings.TrimSpace(html.UnescapeString(stripped))
}

func (s *favoriteService) findCachedEntryContent(ctx context.Context, item model.Favorite) string {
	if s.repo == nil || strings.TrimSpace(item.URL) == "" {
		return ""
	}
	content, err := s.repo.FindCachedEntryContent(ctx, item.URL, nil)
	if err != nil {
		return ""
	}
	return strings.TrimSpace(content)
}

// resolveFavoriteAudio 找到可直接播放的音频地址：
// 1) 链接本身就是音频文件；2) 从页面 og:audio / <audio> 里找。
// 站点专属直链解析已随内置来源移除，由插件 ResolveFavoriteContent 提供音频直链。
func (s *favoriteService) resolveFavoriteAudio(ctx context.Context, item model.Favorite) (audioURL string, duration float64, referer string) {
	rawURL := strings.TrimSpace(item.URL)
	if rawURL == "" {
		return "", 0, ""
	}
	u, err := url.Parse(rawURL)
	if err != nil || u.Host == "" {
		return "", 0, ""
	}
	if isDirectAudioURL(u) {
		return rawURL, 0, rawURL
	}
	if fromHTML := s.discoverAudioFromHTML(ctx, item, u); fromHTML != "" {
		return fromHTML, 0, rawURL
	}
	return "", 0, ""
}

func isDirectAudioURL(u *url.URL) bool {
	switch strings.ToLower(path.Ext(u.Path)) {
	case ".mp3", ".m4a", ".aac", ".ogg", ".oga", ".opus", ".wav", ".flac":
		return true
	default:
		return false
	}
}

func (s *favoriteService) discoverAudioFromHTML(ctx context.Context, item model.Favorite, pageURL *url.URL) string {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, item.URL, nil)
	if err != nil {
		return ""
	}
	req.Header.Set("User-Agent", "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120 Safari/537.36")
	req.Header.Set("Accept", "text/html,application/xhtml+xml")
	if cookie := s.favoriteCookie(ctx, item); cookie != "" {
		req.Header.Set("Cookie", cookie)
	}
	resp, err := s.httpClient(ctx).Do(req)
	if err != nil {
		return ""
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return ""
	}
	return extractAudioURLFromHTML(io.LimitReader(resp.Body, 2<<20), pageURL)
}

// extractAudioURLFromHTML 从页面里找 og:audio / twitter:player:stream / <audio> / <source> / enclosure。
func extractAudioURLFromHTML(r io.Reader, base *url.URL) string {
	tokenizer := html.NewTokenizer(r)
	found := ""
	resolve := func(raw string) string {
		raw = strings.TrimSpace(raw)
		if raw == "" {
			return ""
		}
		parsed, err := base.Parse(raw)
		if err != nil || parsed.Host == "" || (parsed.Scheme != "http" && parsed.Scheme != "https") {
			return ""
		}
		return parsed.String()
	}
	for {
		tt := tokenizer.Next()
		switch tt {
		case html.ErrorToken:
			return found
		case html.StartTagToken, html.SelfClosingTagToken:
			name, hasAttr := tokenizer.TagName()
			if !hasAttr {
				continue
			}
			attrs := map[string]string{}
			for {
				k, v, more := tokenizer.TagAttr()
				attrs[strings.ToLower(string(k))] = string(v)
				if !more {
					break
				}
			}
			switch strings.ToLower(string(name)) {
			case "meta":
				prop := strings.ToLower(attrs["property"])
				if prop == "" {
					prop = strings.ToLower(attrs["name"])
				}
				if (prop == "og:audio" || prop == "og:audio:url" || prop == "og:audio:secure_url" || prop == "twitter:player:stream") && attrs["content"] != "" {
					return resolve(attrs["content"])
				}
			case "audio", "source":
				if src := attrs["src"]; src != "" {
					return resolve(src)
				}
			case "link":
				if strings.Contains(strings.ToLower(attrs["rel"]), "enclosure") && attrs["href"] != "" {
					return resolve(attrs["href"])
				}
			}
		}
	}
}
