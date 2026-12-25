package service

import (
	"context"
	"crypto/md5"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"path"
	"sort"
	"strconv"
	"strings"
	"time"

	"krss/backend/internal/model"
)

const favoriteUserAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36"

// FavoriteSourceAdapter 一个收藏来源（内置 B站/知乎/X，后续插件来源实现同一套语义）。
type FavoriteSourceAdapter interface {
	ID() string
	Name() string
	Fetch(ctx context.Context, client *http.Client, cookie string) (items []model.Favorite, truncated bool, err error)
	Remove(ctx context.Context, client *http.Client, cookie string, fav model.Favorite) error
}

var (
	ErrFavoriteLoginRequired = errors.New("未登录或登录已过期")
	ErrFavoriteRiskControl   = errors.New("来源平台风控拦截")
	ErrFavoriteSourceUnknown = errors.New("不支持的收藏来源")
	ErrFavoriteNotFound      = errors.New("收藏条目不存在")
	ErrFavoriteInvalidKind   = errors.New("不支持的收藏类型")
)

// readJSONBody 读响应体并做大小上限保护（收藏接口响应都很小，防止异常站点灌爆内存）。
func readJSONBody(resp *http.Response) ([]byte, error) {
	defer resp.Body.Close()
	return io.ReadAll(io.LimitReader(resp.Body, 8<<20))
}

// extractCookieValue 从 Cookie 串里取某个键的原始值（不剥引号 —— 知乎 d_c0 签名要原样）。
func extractCookieValue(cookie, name string) string {
	lower := strings.ToLower(name)
	for _, part := range strings.Split(cookie, ";") {
		part = strings.TrimSpace(part)
		if part == "" {
			continue
		}
		eq := strings.Index(part, "=")
		if eq < 0 {
			continue
		}
		if strings.ToLower(strings.TrimSpace(part[:eq])) == lower {
			return strings.TrimSpace(part[eq+1:])
		}
	}
	return ""
}

func unixTimePtr(sec int64) *time.Time {
	if sec <= 0 {
		return nil
	}
	t := time.Unix(sec, 0).UTC()
	return &t
}

/* ------------------------------------------------------------------ */
/* B 站收藏夹                                                          */
/* ------------------------------------------------------------------ */

type bilibiliFavoriteAdapter struct {
	apiBase     string
	foldersCap  int
	pagesPerCap int
}

func NewBilibiliFavoriteAdapter(apiBase string) *bilibiliFavoriteAdapter {
	if strings.TrimSpace(apiBase) == "" {
		apiBase = "https://api.bilibili.com"
	}
	return &bilibiliFavoriteAdapter{
		apiBase:     strings.TrimRight(apiBase, "/"),
		foldersCap:  100,
		pagesPerCap: 25, // 每个收藏夹最多 500 条
	}
}

func (a *bilibiliFavoriteAdapter) ID() string   { return model.FavoriteSourceBilibili }
func (a *bilibiliFavoriteAdapter) Name() string { return "B站" }

var bilibiliMixinKeyEncTab = []int{
	46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35,
	27, 43, 5, 49, 33, 9, 42, 19, 29, 28, 14, 39, 12, 38, 41, 13,
	37, 48, 7, 16, 24, 55, 40, 61, 26, 17, 0, 1, 60, 51, 30, 4,
	22, 25, 54, 21, 56, 59, 6, 63, 57, 62, 11, 36, 20, 34, 44, 52,
}

func bilibiliMixinKey(imgURL, subURL string) string {
	imgKey := strings.TrimSuffix(path.Base(imgURL), ".png")
	subKey := strings.TrimSuffix(path.Base(subURL), ".png")
	raw := imgKey + subKey
	var b strings.Builder
	for i := 0; i < 32 && i < len(bilibiliMixinKeyEncTab); i++ {
		idx := bilibiliMixinKeyEncTab[i]
		if idx < len(raw) {
			b.WriteByte(raw[idx])
		}
	}
	return b.String()
}

func sanitizeWBIParam(v string) string {
	return strings.Map(func(r rune) rune {
		switch r {
		case '!', '\'', '(', ')', '*':
			return -1
		}
		return r
	}, v)
}

func bilibiliSignQuery(params map[string]string, mixinKey string) string {
	params["wts"] = strconv.FormatInt(time.Now().Unix(), 10)
	keys := make([]string, 0, len(params))
	for k := range params {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	parts := make([]string, 0, len(keys))
	for _, k := range keys {
		v := sanitizeWBIParam(params[k])
		parts = append(parts, url.QueryEscape(k)+"="+url.QueryEscape(v))
	}
	query := strings.Join(parts, "&")
	sum := md5.Sum([]byte(query + mixinKey))
	return query + "&w_rid=" + hex.EncodeToString(sum[:])
}

func (a *bilibiliFavoriteAdapter) newRequest(ctx context.Context, method, rawURL, cookie string) (*http.Request, error) {
	req, err := http.NewRequestWithContext(ctx, method, rawURL, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", favoriteUserAgent)
	req.Header.Set("Referer", "https://www.bilibili.com/")
	req.Header.Set("Accept", "application/json, text/plain, */*")
	if cookie != "" {
		req.Header.Set("Cookie", cookie)
	}
	return req, nil
}

type bilibiliFavFolder struct {
	ID         int64  `json:"id"`
	Title      string `json:"title"`
	MediaCount int    `json:"media_count"`
}

type bilibiliFavMedia struct {
	ID       int64  `json:"id"`
	Bvid     string `json:"bvid"`
	Title    string `json:"title"`
	Cover    string `json:"cover"`
	Intro    string `json:"intro"`
	Page     int    `json:"page"`
	Duration int    `json:"duration"`
	Upper    struct {
		Mid  int64  `json:"mid"`
		Name string `json:"name"`
	} `json:"upper"`
	Ctime   int64 `json:"ctime"`
	Pubtime int64 `json:"pubtime"`
	FavTime int64 `json:"fav_time"`
	Type    int   `json:"type"`
}

type bilibiliFavResourceMeta struct {
	FolderID    int64  `json:"folderId"`
	FolderTitle string `json:"folderTitle"`
	Aid         int64  `json:"aid"`
	Type        int    `json:"type"`
	Bvid        string `json:"bvid"`
}

func (a *bilibiliFavoriteAdapter) Fetch(ctx context.Context, client *http.Client, cookie string) ([]model.Favorite, bool, error) {
	// 1) nav：拿 mid + WBI 密钥
	navReq, err := a.newRequest(ctx, http.MethodGet, a.apiBase+"/x/web-interface/nav", cookie)
	if err != nil {
		return nil, false, err
	}
	navResp, err := client.Do(navReq)
	if err != nil {
		return nil, false, fmt.Errorf("bilibili 登录态检查失败: %w", err)
	}
	navBody, err := readJSONBody(navResp)
	if err != nil {
		return nil, false, fmt.Errorf("读取 B站登录态失败: %w", err)
	}
	var nav struct {
		Code    int    `json:"code"`
		Message string `json:"message"`
		Data    struct {
			IsLogin bool  `json:"isLogin"`
			Mid     int64 `json:"mid"`
			WbiImg  struct {
				ImgURL string `json:"img_url"`
				SubURL string `json:"sub_url"`
			} `json:"wbi_img"`
		} `json:"data"`
	}
	if err := json.Unmarshal(navBody, &nav); err != nil {
		return nil, false, fmt.Errorf("解析 B站登录态失败: %w", err)
	}
	if nav.Code != 0 || !nav.Data.IsLogin || nav.Data.Mid == 0 {
		return nil, false, fmt.Errorf("%w: B站 Cookie 未登录或已过期", ErrFavoriteLoginRequired)
	}
	mixinKey := bilibiliMixinKey(nav.Data.WbiImg.ImgURL, nav.Data.WbiImg.SubURL)

	// 2) 收藏夹列表
	folderQuery := bilibiliSignQuery(map[string]string{
		"up_mid": strconv.FormatInt(nav.Data.Mid, 10),
		"type":   "0",
	}, mixinKey)
	folderReq, err := a.newRequest(ctx, http.MethodGet, a.apiBase+"/x/v3/fav/folder/created/list-all?"+folderQuery, cookie)
	if err != nil {
		return nil, false, err
	}
	folderResp, err := client.Do(folderReq)
	if err != nil {
		return nil, false, fmt.Errorf("获取 B站收藏夹失败: %w", err)
	}
	folderBody, err := readJSONBody(folderResp)
	if err != nil {
		return nil, false, err
	}
	var folderData struct {
		Code    int    `json:"code"`
		Message string `json:"message"`
		Data    struct {
			List []bilibiliFavFolder `json:"list"`
		} `json:"data"`
	}
	if err := json.Unmarshal(folderBody, &folderData); err != nil {
		return nil, false, fmt.Errorf("解析 B站收藏夹失败: %w", err)
	}
	if folderData.Code != 0 {
		if folderData.Code == -101 || folderData.Code == -111 {
			return nil, false, fmt.Errorf("%w: B站 Cookie 未登录或已过期", ErrFavoriteLoginRequired)
		}
		return nil, false, fmt.Errorf("获取 B站收藏夹失败 (%d): %s", folderData.Code, folderData.Message)
	}

	folders := folderData.Data.List
	truncated := false
	if len(folders) > a.foldersCap {
		folders = folders[:a.foldersCap]
		truncated = true
	}

	items := make([]model.Favorite, 0, 64)
	for _, folder := range folders {
		for page := 1; page <= a.pagesPerCap; page++ {
			query := bilibiliSignQuery(map[string]string{
				"media_id":     strconv.FormatInt(folder.ID, 10),
				"pn":           strconv.Itoa(page),
				"ps":           "20",
				"platform":     "web",
				"order":        "mtime",
				"type":         "0",
				"tid":          "0",
				"web_location": "333.1387",
			}, mixinKey)
			req, err := a.newRequest(ctx, http.MethodGet, a.apiBase+"/x/v3/fav/resource/list?"+query, cookie)
			if err != nil {
				return nil, false, err
			}
			resp, err := client.Do(req)
			if err != nil {
				return nil, false, fmt.Errorf("获取 B站收藏夹「%s」失败: %w", folder.Title, err)
			}
			body, err := readJSONBody(resp)
			if err != nil {
				return nil, false, err
			}
			var pageData struct {
				Code    int    `json:"code"`
				Message string `json:"message"`
				Data    struct {
					Info struct {
						Title string `json:"title"`
					} `json:"info"`
					Medias  []bilibiliFavMedia `json:"medias"`
					HasMore bool               `json:"has_more"`
				} `json:"data"`
			}
			if err := json.Unmarshal(body, &pageData); err != nil {
				return nil, false, fmt.Errorf("解析 B站收藏夹失败: %w", err)
			}
			if pageData.Code != 0 {
				if pageData.Code == -101 || pageData.Code == -111 {
					return nil, false, fmt.Errorf("%w: B站 Cookie 未登录或已过期", ErrFavoriteLoginRequired)
				}
				return nil, false, fmt.Errorf("获取 B站收藏夹失败 (%d): %s", pageData.Code, pageData.Message)
			}
			folderTitle := folder.Title
			if folderTitle == "" {
				folderTitle = pageData.Data.Info.Title
			}
			for _, media := range pageData.Data.Medias {
				mediaType := media.Type
				if mediaType == 0 {
					mediaType = 2
				}
				videoURL := "https://www.bilibili.com/video/" + media.Bvid
				if strings.TrimSpace(media.Bvid) == "" {
					videoURL = fmt.Sprintf("https://www.bilibili.com/video/av%d", media.ID)
				}
				cover := strings.TrimSpace(media.Cover)
				if strings.HasPrefix(cover, "http://") {
					cover = "https://" + strings.TrimPrefix(cover, "http://")
				}
				authorURL := ""
				if media.Upper.Mid > 0 {
					authorURL = fmt.Sprintf("https://space.bilibili.com/%d", media.Upper.Mid)
				}
				published := media.Pubtime
				if published <= 0 {
					published = media.Ctime
				}
				meta, _ := json.Marshal(bilibiliFavResourceMeta{
					FolderID:    folder.ID,
					FolderTitle: folderTitle,
					Aid:         media.ID,
					Type:        mediaType,
					Bvid:        media.Bvid,
				})
				item := model.Favorite{
					Source:       model.FavoriteSourceBilibili,
					SourceItemID: fmt.Sprintf("%d:%d:%d", folder.ID, mediaType, media.ID),
					Title:        strings.TrimSpace(media.Title),
					URL:          videoURL,
					Author:       strings.TrimSpace(media.Upper.Name),
					AuthorURL:    authorURL,
					CoverURL:     cover,
					Summary:      strings.TrimSpace(media.Intro),
					Folder:       folderTitle,
					PublishedAt:  unixTimePtr(published),
					SourceMeta:   string(meta),
				}
				if media.FavTime > 0 {
					item.SavedAt = time.Unix(media.FavTime, 0).UTC()
				}
				items = append(items, item)
			}
			if !pageData.Data.HasMore || len(pageData.Data.Medias) == 0 {
				break
			}
			if page == a.pagesPerCap {
				truncated = true
			}
		}
	}
	return items, truncated, nil
}

func (a *bilibiliFavoriteAdapter) Remove(ctx context.Context, client *http.Client, cookie string, fav model.Favorite) error {
	var meta bilibiliFavResourceMeta
	if err := json.Unmarshal([]byte(fav.SourceMeta), &meta); err != nil || meta.FolderID == 0 || meta.Aid == 0 {
		return errors.New("B站收藏条目缺少收藏夹信息，无法取消收藏")
	}
	typ := meta.Type
	if typ == 0 {
		typ = 2
	}
	csrf := extractCookieValue(cookie, "bili_jct")
	form := url.Values{}
	form.Set("media_id", strconv.FormatInt(meta.FolderID, 10))
	form.Set("resources", fmt.Sprintf("%d:%d", meta.Aid, typ))
	if csrf != "" {
		form.Set("csrf", csrf)
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodPost, a.apiBase+"/x/v3/fav/resource/batch-del", strings.NewReader(form.Encode()))
	if err != nil {
		return err
	}
	req.Header.Set("User-Agent", favoriteUserAgent)
	req.Header.Set("Referer", "https://www.bilibili.com/")
	req.Header.Set("Origin", "https://www.bilibili.com")
	req.Header.Set("Content-Type", "application/x-www-form-urlencoded")
	req.Header.Set("Cookie", cookie)
	resp, err := client.Do(req)
	if err != nil {
		return fmt.Errorf("bilibili 取消收藏失败: %w", err)
	}
	body, err := readJSONBody(resp)
	if err != nil {
		return err
	}
	var result struct {
		Code    int    `json:"code"`
		Message string `json:"message"`
	}
	if err := json.Unmarshal(body, &result); err != nil {
		return fmt.Errorf("解析 B站取消收藏结果失败: %w", err)
	}
	if result.Code != 0 {
		if result.Code == -101 || result.Code == -111 {
			return fmt.Errorf("%w: B站 Cookie 未登录或已过期", ErrFavoriteLoginRequired)
		}
		return fmt.Errorf("bilibili 取消收藏失败 (%d): %s", result.Code, result.Message)
	}
	return nil
}
