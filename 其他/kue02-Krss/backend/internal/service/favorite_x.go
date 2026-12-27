package service

import (
	"bytes"
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"html"
	"net/http"
	"net/url"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/model"
)

const (
	xWebBearerToken           = "AAAAAAAAAAAAAAAAAAAAANRILgAAAAAAnNwIzUejRCOuH5E6I8xnZz4puTs%3D1Zv7ttfk8LF81IUq16cHjhLTvJu4FA33AGWWjCpTnA"
	xBookmarksQueryID         = "RV1g3b8n_SGOHwkqKYSCFw"
	xBookmarksFallbackQueryID = "tmd4ifV8RHltzn8ymGg1aw"
	xDeleteBookmarkQueryID    = "Wlmlj2-xzyS1GN3a6cj-mQ"
)

type xFavoriteAdapter struct {
	baseURL  string
	pagesCap int
}

func NewXFavoriteAdapter(baseURL string) *xFavoriteAdapter {
	if strings.TrimSpace(baseURL) == "" {
		baseURL = "https://x.com"
	}
	return &xFavoriteAdapter{
		baseURL:  strings.TrimRight(baseURL, "/"),
		pagesCap: 25, // 最多 500 条书签
	}
}

func (a *xFavoriteAdapter) ID() string   { return model.FavoriteSourceX }
func (a *xFavoriteAdapter) Name() string { return "X" }

// xBookmarksFeatures 是 x.com 网页端 Bookmarks GraphQL 查询需要的 feature 开关（参考 bird 的
// buildBookmarksFeatures：timeline 默认集 + graphql_timeline_v2_bookmark_timeline）。
// X 偶尔增删 feature 时旧开关一般仍被接受；若接口开始报错，先对照网页端请求补这里。
var xBookmarksFeatures = map[string]bool{
	"rweb_video_screen_enabled":                                               true,
	"profile_label_improvements_pcf_label_in_post_enabled":                    true,
	"responsive_web_profile_redirect_enabled":                                 true,
	"rweb_tipjar_consumption_enabled":                                         true,
	"verified_phone_label_enabled":                                            false,
	"creator_subscriptions_tweet_preview_api_enabled":                         true,
	"responsive_web_graphql_timeline_navigation_enabled":                      true,
	"responsive_web_graphql_exclude_directive_enabled":                        true,
	"responsive_web_graphql_skip_user_profile_image_extensions_enabled":       false,
	"premium_content_api_read_enabled":                                        false,
	"communities_web_enable_tweet_community_results_fetch":                    true,
	"c9s_tweet_anatomy_moderator_badge_enabled":                               true,
	"responsive_web_grok_analyze_button_fetch_trends_enabled":                 false,
	"responsive_web_grok_analyze_post_followups_enabled":                      false,
	"responsive_web_grok_annotations_enabled":                                 false,
	"responsive_web_jetfuel_frame":                                            true,
	"post_ctas_fetch_enabled":                                                 true,
	"responsive_web_grok_share_attachment_enabled":                            true,
	"responsive_web_edit_tweet_api_enabled":                                   true,
	"graphql_is_translatable_rweb_tweet_is_translatable_enabled":              true,
	"view_counts_everywhere_api_enabled":                                      true,
	"longform_notetweets_consumption_enabled":                                 true,
	"responsive_web_twitter_article_tweet_consumption_enabled":                true,
	"tweet_awards_web_tipping_enabled":                                        false,
	"responsive_web_grok_show_grok_translated_post":                           false,
	"responsive_web_grok_analysis_button_from_backend":                        true,
	"creator_subscriptions_quote_tweet_preview_enabled":                       false,
	"freedom_of_speech_not_reach_fetch_enabled":                               true,
	"standardized_nudges_misinfo":                                             true,
	"tweet_with_visibility_results_prefer_gql_limited_actions_policy_enabled": true,
	"rweb_video_timestamps_enabled":                                           true,
	"longform_notetweets_rich_text_read_enabled":                              true,
	"longform_notetweets_inline_media_enabled":                                true,
	"responsive_web_grok_image_annotation_enabled":                            true,
	"responsive_web_grok_imagine_annotation_enabled":                          true,
	"responsive_web_grok_community_note_auto_translation_is_enabled":          false,
	"articles_preview_enabled":                                                true,
	"responsive_web_enhance_cards_enabled":                                    false,
	"blue_business_profile_image_shape_enabled":                               true,
	"responsive_web_text_conversations_enabled":                               false,
	"tweetypie_unmention_optimization_enabled":                                true,
	"vibe_api_enabled":                                                        true,
	"responsive_web_twitter_blue_verified_badge_is_enabled":                   true,
	"interactive_text_enabled":                                                true,
	"longform_notetweets_richtext_consumption_enabled":                        true,
	"responsive_web_media_download_video_enabled":                             false,
	"graphql_timeline_v2_bookmark_timeline":                                   true,
}

func xTransactionID() string {
	buf := make([]byte, 16)
	_, _ = rand.Read(buf)
	return hex.EncodeToString(buf)
}

func (a *xFavoriteAdapter) newRequest(ctx context.Context, method, rawURL, cookie, ct0 string, body []byte) (*http.Request, error) {
	var reader *bytes.Reader
	if body != nil {
		reader = bytes.NewReader(body)
	} else {
		reader = bytes.NewReader(nil)
	}
	req, err := http.NewRequestWithContext(ctx, method, rawURL, reader)
	if err != nil {
		return nil, err
	}
	req.Header.Set("accept", "*/*")
	req.Header.Set("accept-language", "en-US,en;q=0.9")
	req.Header.Set("authorization", "Bearer "+xWebBearerToken)
	req.Header.Set("x-csrf-token", ct0)
	req.Header.Set("x-twitter-auth-type", "OAuth2Session")
	req.Header.Set("x-twitter-active-user", "yes")
	req.Header.Set("x-twitter-client-language", "en")
	req.Header.Set("x-client-transaction-id", xTransactionID())
	req.Header.Set("user-agent", favoriteUserAgent)
	req.Header.Set("origin", "https://x.com")
	req.Header.Set("referer", "https://x.com/i/bookmarks")
	req.Header.Set("cookie", cookie)
	if body != nil {
		req.Header.Set("content-type", "application/json")
	}
	return req, nil
}

func xCookieCredentials(cookie string) (string, string, error) {
	authToken := extractCookieValue(cookie, "auth_token")
	ct0 := extractCookieValue(cookie, "ct0")
	if authToken == "" || ct0 == "" {
		return "", "", fmt.Errorf("%w: X Cookie 需要同时包含 auth_token 和 ct0", ErrFavoriteLoginRequired)
	}
	return authToken, ct0, nil
}

type xParsedTweet struct {
	ID          string
	Text        string
	AuthorName  string
	ScreenName  string
	AvatarURL   string
	CoverURL    string
	PublishedAt *time.Time
}

func xMapString(m map[string]any, keys ...string) string {
	for _, key := range keys {
		if v, ok := m[key]; ok {
			if s, ok := v.(string); ok && strings.TrimSpace(s) != "" {
				return s
			}
		}
	}
	return ""
}

func xMapMap(m map[string]any, key string) map[string]any {
	if v, ok := m[key]; ok {
		if mm, ok := v.(map[string]any); ok {
			return mm
		}
	}
	return nil
}

func parseXTweetResult(raw map[string]any) *xParsedTweet {
	result := raw
	if inner := xMapMap(result, "tweet"); inner != nil {
		// TweetWithVisibilityResults 包了一层 tweet
		result = inner
	}
	if xMapString(result, "__typename") == "TweetTombstone" {
		return nil
	}
	id := xMapString(result, "rest_id")
	legacy := xMapMap(result, "legacy")
	if id == "" || legacy == nil {
		return nil
	}
	text := xMapString(legacy, "full_text")
	if noteTweet := xMapMap(result, "note_tweet"); noteTweet != nil {
		if noteResult := xMapMap(noteTweet, "note_tweet_results"); noteResult != nil {
			if noteInner := xMapMap(noteResult, "result"); noteInner != nil {
				if t := xMapString(noteInner, "text"); t != "" {
					text = t
				}
			}
		}
	}
	text = html.UnescapeString(strings.TrimSpace(text))

	authorName, screenName, avatar := "", "", ""
	if core := xMapMap(result, "core"); core != nil {
		if userResults := xMapMap(core, "user_results"); userResults != nil {
			if userResult := xMapMap(userResults, "result"); userResult != nil {
				if userLegacy := xMapMap(userResult, "legacy"); userLegacy != nil {
					authorName = xMapString(userLegacy, "name")
					screenName = xMapString(userLegacy, "screen_name")
					avatar = xMapString(userLegacy, "profile_image_url_https")
				}
			}
		}
	}

	cover := ""
	if ext := xMapMap(legacy, "extended_entities"); ext != nil {
		if mediaList, ok := ext["media"].([]any); ok && len(mediaList) > 0 {
			if media, ok := mediaList[0].(map[string]any); ok {
				cover = xMapString(media, "media_url_https")
				if cover == "" {
					cover = xMapString(media, "preview_image_url")
				}
			}
		}
	}

	var publishedAt *time.Time
	if created := xMapString(legacy, "created_at"); created != "" {
		if t, err := time.Parse("Mon Jan 02 15:04:05 -0700 2006", created); err == nil {
			utc := t.UTC()
			publishedAt = &utc
		}
	}
	return &xParsedTweet{
		ID:          id,
		Text:        text,
		AuthorName:  authorName,
		ScreenName:  screenName,
		AvatarURL:   avatar,
		CoverURL:    cover,
		PublishedAt: publishedAt,
	}
}

// collectXTweets 递归翻 instructions（TimelineAddEntries / TimelineTimelineModule 等），
// 遇到 tweet_results 就解析并跳过其内部（不把转推里嵌的引用推文当书签本身）。
func collectXTweets(node any, seen map[string]bool, out *[]xParsedTweet) {
	switch v := node.(type) {
	case map[string]any:
		if tweetResults, ok := v["tweet_results"].(map[string]any); ok {
			if result, ok := tweetResults["result"].(map[string]any); ok {
				if tweet := parseXTweetResult(result); tweet != nil && !seen[tweet.ID] {
					seen[tweet.ID] = true
					*out = append(*out, *tweet)
				}
			}
			return
		}
		for _, child := range v {
			collectXTweets(child, seen, out)
		}
	case []any:
		for _, child := range v {
			collectXTweets(child, seen, out)
		}
	}
}

func findXBottomCursor(node any) string {
	switch v := node.(type) {
	case map[string]any:
		if cursorType, _ := v["cursorType"].(string); strings.EqualFold(cursorType, "Bottom") {
			if value, _ := v["value"].(string); value != "" {
				return value
			}
		}
		for _, child := range v {
			if cursor := findXBottomCursor(child); cursor != "" {
				return cursor
			}
		}
	case []any:
		for _, child := range v {
			if cursor := findXBottomCursor(child); cursor != "" {
				return cursor
			}
		}
	}
	return ""
}

func favoriteTruncateRunes(text string, limit int) string {
	runes := []rune(strings.TrimSpace(text))
	if len(runes) <= limit {
		return string(runes)
	}
	return string(runes[:limit])
}

func xTweetTitle(text string) string {
	compact := strings.Join(strings.Fields(text), " ")
	if compact == "" {
		return "X 书签"
	}
	return favoriteTruncateRunes(compact, 100)
}

func (a *xFavoriteAdapter) Fetch(ctx context.Context, client *http.Client, cookie string) ([]model.Favorite, bool, error) {
	_, ct0, err := xCookieCredentials(cookie)
	if err != nil {
		return nil, false, err
	}
	featuresJSON, _ := json.Marshal(xBookmarksFeatures)
	queryIDs := []string{xBookmarksQueryID, xBookmarksFallbackQueryID}

	seen := make(map[string]bool)
	collected := make([]xParsedTweet, 0, 64)
	cursor := ""
	truncated := false

	for page := 0; page < a.pagesCap; page++ {
		variables := map[string]any{
			"count":                    20,
			"includePromotedContent":   false,
			"withDownvotePerspective":  false,
			"withReactionsMetadata":    false,
			"withReactionsPerspective": false,
		}
		if cursor != "" {
			variables["cursor"] = cursor
		}
		variablesJSON, _ := json.Marshal(variables)
		params := url.Values{}
		params.Set("variables", string(variablesJSON))
		params.Set("features", string(featuresJSON))

		var body []byte
		var ok bool
		for _, queryID := range queryIDs {
			endpoint := fmt.Sprintf("%s/i/api/graphql/%s/Bookmarks?%s", a.baseURL, queryID, params.Encode())
			req, err := a.newRequest(ctx, http.MethodGet, endpoint, cookie, ct0, nil)
			if err != nil {
				return nil, false, err
			}
			resp, err := client.Do(req)
			if err != nil {
				return nil, false, fmt.Errorf("x.com 书签同步网络失败: %w", err)
			}
			raw, err := readJSONBody(resp)
			if err != nil {
				return nil, false, err
			}
			if resp.StatusCode == http.StatusNotFound {
				continue // 查询 ID 过期，换下一个
			}
			if resp.StatusCode == http.StatusUnauthorized || resp.StatusCode == http.StatusForbidden {
				return nil, false, fmt.Errorf("%w: X Cookie 未登录或已过期", ErrFavoriteLoginRequired)
			}
			if resp.StatusCode == http.StatusTooManyRequests {
				return nil, false, fmt.Errorf("x.com 书签请求被限流，请稍后再试")
			}
			if resp.StatusCode < 200 || resp.StatusCode >= 300 {
				return nil, false, fmt.Errorf("x.com 书签接口返回 HTTP %d: %s", resp.StatusCode, strings.TrimSpace(string(raw[:minInt(len(raw), 160)])))
			}
			body = raw
			ok = true
			break
		}
		if !ok {
			return nil, false, fmt.Errorf("x.com 书签接口版本可能已更新（Bookmarks queryId 失效）")
		}

		var payload map[string]any
		if err := json.Unmarshal(body, &payload); err != nil {
			return nil, false, fmt.Errorf("解析 X 书签失败: %w", err)
		}
		if errs, ok := payload["errors"].([]any); ok && len(errs) > 0 {
			msg, _ := json.Marshal(errs)
			return nil, false, fmt.Errorf("x.com 书签接口报错: %s", favoriteTruncateRunes(string(msg), 200))
		}
		timeline := xMapMap(payload, "data")
		if timeline == nil {
			return nil, false, fmt.Errorf("x.com 书签响应缺少 data")
		}
		timelineV2 := xMapMap(timeline, "bookmark_timeline_v2")
		if timelineV2 == nil {
			timelineV2 = xMapMap(timeline, "bookmark_timeline")
		}
		if timelineV2 == nil {
			break
		}
		tl := xMapMap(timelineV2, "timeline")
		if tl == nil {
			break
		}
		instructions := tl["instructions"]

		before := len(collected)
		collectXTweets(instructions, seen, &collected)
		cursor = findXBottomCursor(instructions)
		if cursor == "" || len(collected) == before {
			break
		}
		if page == a.pagesCap-1 {
			truncated = true
		}
	}

	items := make([]model.Favorite, 0, len(collected))
	for _, tweet := range collected {
		rawURL := fmt.Sprintf("https://x.com/i/status/%s", tweet.ID)
		authorURL := ""
		if tweet.ScreenName != "" {
			rawURL = fmt.Sprintf("https://x.com/%s/status/%s", tweet.ScreenName, tweet.ID)
			authorURL = "https://x.com/" + tweet.ScreenName
		}
		author := tweet.AuthorName
		if author == "" {
			author = tweet.ScreenName
		}
		summary := favoriteTruncateRunes(tweet.Text, 500)
		meta, _ := json.Marshal(map[string]string{"tweetId": tweet.ID})
		items = append(items, model.Favorite{
			Source:       model.FavoriteSourceX,
			SourceItemID: tweet.ID,
			Title:        xTweetTitle(tweet.Text),
			URL:          rawURL,
			Author:       author,
			AuthorURL:    authorURL,
			CoverURL:     tweet.CoverURL,
			Summary:      summary,
			PublishedAt:  tweet.PublishedAt,
			SourceMeta:   string(meta),
		})
	}
	return items, truncated, nil
}

func (a *xFavoriteAdapter) Remove(ctx context.Context, client *http.Client, cookie string, fav model.Favorite) error {
	_, ct0, err := xCookieCredentials(cookie)
	if err != nil {
		return err
	}
	tweetID := strings.TrimSpace(fav.SourceItemID)
	if tweetID == "" {
		return fmt.Errorf("x.com 书签条目缺少 tweet id")
	}
	payload := map[string]any{
		"variables": map[string]string{"tweet_id": tweetID},
		"queryId":   xDeleteBookmarkQueryID,
	}
	body, _ := json.Marshal(payload)
	endpoint := fmt.Sprintf("%s/i/api/graphql/%s/DeleteBookmark", a.baseURL, xDeleteBookmarkQueryID)
	req, err := a.newRequest(ctx, http.MethodPost, endpoint, cookie, ct0, body)
	if err != nil {
		return err
	}
	req.Header.Set("referer", "https://x.com/i/status/"+tweetID)
	resp, err := client.Do(req)
	if err != nil {
		return fmt.Errorf("x.com 取消书签失败: %w", err)
	}
	raw, err := readJSONBody(resp)
	if err != nil {
		return err
	}
	if resp.StatusCode == http.StatusUnauthorized || resp.StatusCode == http.StatusForbidden {
		return fmt.Errorf("%w: X Cookie 未登录或已过期", ErrFavoriteLoginRequired)
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return fmt.Errorf("x.com 取消书签失败: HTTP %d %s", resp.StatusCode, strings.TrimSpace(string(raw[:minInt(len(raw), 160)])))
	}
	var parsed map[string]any
	_ = json.Unmarshal(raw, &parsed)
	if errs, ok := parsed["errors"].([]any); ok && len(errs) > 0 {
		msg, _ := json.Marshal(errs)
		return fmt.Errorf("x.com 取消书签失败: %s", favoriteTruncateRunes(string(msg), 160))
	}
	return nil
}
