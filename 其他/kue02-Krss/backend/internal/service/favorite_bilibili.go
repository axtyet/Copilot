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
	"sync"
	"time"

	"github.com/kue02/krss/sdk/model"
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
	// requestDelay 只用于渐进式同步（列收藏夹 / 按游标翻页）的请求间隔：
	// 放慢连续请求节奏，降低 B站 412 风控概率；旧的整来源 Fetch 保持原行为。
	requestDelay time.Duration

	paceMu      sync.Mutex
	lastRequest time.Time
	navMu       sync.Mutex
	navCache    map[string]bilibiliNavInfo
}

type bilibiliNavInfo struct {
	mid      int64
	mixinKey string
	expires  time.Time
}

func NewBilibiliFavoriteAdapter(apiBase string) *bilibiliFavoriteAdapter {
	if strings.TrimSpace(apiBase) == "" {
		apiBase = "https://api.bilibili.com"
	}
	return &bilibiliFavoriteAdapter{
		apiBase:     strings.TrimRight(apiBase, "/"),
		foldersCap:  100,
		pagesPerCap: 25, // 每个收藏夹最多 500 条
		// 只用于渐进式同步；默认 260ms 串行节流，单测用 WithRequestDelay(0) 关闭。
		requestDelay: 260 * time.Millisecond,
		navCache:     make(map[string]bilibiliNavInfo),
	}
}

// WithRequestDelay 覆盖渐进式同步的请求间隔（单测传 0 直接关闭）。
func (a *bilibiliFavoriteAdapter) WithRequestDelay(delay time.Duration) *bilibiliFavoriteAdapter {
	a.requestDelay = delay
	return a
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
	SeasonID    int64  `json:"seasonId,omitempty"`
	SeasonTitle string `json:"seasonTitle,omitempty"`
	// Kind：owned = 我创建的收藏夹里的视频；collected_folder = 收藏的收藏夹；
	// season / season_in_folder = 关注（订阅）的合集 / 收藏夹里收藏的合集展开出来的视频。
	Kind string `json:"kind,omitempty"`
}

// bilibiliCollectedFolder 是 /x/v3/fav/folder/collected/list?platform=web 的单条记录：
// 既可能是「我收藏的别人的收藏夹」（type != 21），也可能是「我关注/订阅的合集」（type == 21，id 是 season_id）。
type bilibiliCollectedFolder struct {
	ID         int64  `json:"id"`
	SeasonID   int64  `json:"season_id"`
	SeriesID   int64  `json:"series_id"`
	Type       int    `json:"type"`
	Title      string `json:"title"`
	Cover      string `json:"cover"`
	MediaCount int    `json:"media_count"`
	Mid        int64  `json:"mid"`
	State      int    `json:"state"`
	// 收藏/关注该收藏夹（合集）的时间，作为展开后单集缺失收藏时间时的兜底。
	Ctime int64 `json:"ctime"`
	Mtime int64 `json:"mtime"`
	Upper struct {
		Mid  int64  `json:"mid"`
		Name string `json:"name"`
	} `json:"upper"`
}

func (f bilibiliCollectedFolder) isSeason() bool {
	if f.Type == 21 {
		return true
	}
	return f.Type == 0 && (f.SeasonID > 0 || f.SeriesID > 0)
}

func (f bilibiliCollectedFolder) refID() int64 {
	if f.ID > 0 {
		return f.ID
	}
	if f.SeasonID > 0 {
		return f.SeasonID
	}
	return f.SeriesID
}

func (f bilibiliCollectedFolder) ownerMid() int64 {
	if f.Mid > 0 {
		return f.Mid
	}
	return f.Upper.Mid
}

func (f bilibiliCollectedFolder) savedAt() int64 {
	if f.Mtime > 0 {
		return f.Mtime
	}
	return f.Ctime
}

type bilibiliSeasonArchive struct {
	Aid     int64  `json:"aid"`
	Bvid    string `json:"bvid"`
	Title   string `json:"title"`
	Pic     string `json:"pic"`
	Desc    string `json:"desc"`
	Pubdate int64  `json:"pubdate"`
	Ctime   int64  `json:"ctime"`
	Owner   struct {
		Mid  int64  `json:"mid"`
		Name string `json:"name"`
	} `json:"owner"`
}

func bilibiliNormalizeCover(raw string) string {
	cover := strings.TrimSpace(raw)
	if strings.HasPrefix(cover, "//") {
		cover = "https:" + cover
	}
	if strings.HasPrefix(cover, "http://") {
		cover = "https://" + strings.TrimPrefix(cover, "http://")
	}
	return cover
}

func bilibiliVideoURL(bvid string, aid int64) string {
	if strings.TrimSpace(bvid) != "" {
		return "https://www.bilibili.com/video/" + strings.TrimSpace(bvid)
	}
	return fmt.Sprintf("https://www.bilibili.com/video/av%d", aid)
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

	// 2) 我创建的收藏夹
	folders, createdTruncated, err := a.fetchCreatedFolders(ctx, client, cookie, mixinKey, nav.Data.Mid)
	if err != nil {
		return nil, false, err
	}
	// 3) 我收藏的收藏夹 / 关注（订阅）的合集
	collected, collectedTruncated, err := a.fetchCollectedEntries(ctx, client, cookie, mixinKey, nav.Data.Mid)
	if err != nil {
		// 新增范围失败不连累自建收藏夹；登录失效仍按原规则报错
		if errors.Is(err, ErrFavoriteLoginRequired) || errors.Is(err, ErrFavoriteRiskControl) {
			return nil, false, err
		}
		collected = nil
		collectedTruncated = true
	}

	items := make([]model.Favorite, 0, 64)
	truncated := createdTruncated || collectedTruncated
	for _, folder := range folders {
		folderItems, folderTruncated, err := a.fetchFolderItems(ctx, client, cookie, mixinKey, folder, "owned")
		if err != nil {
			return nil, false, err
		}
		if folderTruncated {
			truncated = true
		}
		items = append(items, folderItems...)
	}
	for _, entry := range collected {
		refID := entry.refID()
		if refID <= 0 {
			continue
		}
		title := strings.TrimSpace(entry.Title)
		if entry.isSeason() {
			ownerMid := entry.ownerMid()
			if ownerMid <= 0 {
				continue
			}
			seasonItems, seasonTruncated, err := a.fetchSeasonItems(ctx, client, cookie, mixinKey, ownerMid, refID, title, strings.TrimSpace(entry.Upper.Name), entry.savedAt(), 0, "", "season")
			if err != nil {
				if errors.Is(err, ErrFavoriteLoginRequired) || errors.Is(err, ErrFavoriteRiskControl) {
					return nil, false, err
				}
				truncated = true
				continue
			}
			if seasonTruncated {
				truncated = true
			}
			items = append(items, seasonItems...)
			continue
		}
		folderItems, folderTruncated, err := a.fetchFolderItems(ctx, client, cookie, mixinKey, bilibiliFavFolder{ID: refID, Title: title}, "collected_folder")
		if err != nil {
			if errors.Is(err, ErrFavoriteLoginRequired) || errors.Is(err, ErrFavoriteRiskControl) {
				return nil, false, err
			}
			truncated = true
			continue
		}
		if folderTruncated {
			truncated = true
		}
		items = append(items, folderItems...)
	}
	return items, truncated, nil
}

func (a *bilibiliFavoriteAdapter) fetchCreatedFolders(ctx context.Context, client *http.Client, cookie, mixinKey string, mid int64) ([]bilibiliFavFolder, bool, error) {
	folderQuery := bilibiliSignQuery(map[string]string{
		"up_mid": strconv.FormatInt(mid, 10),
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
	return folders, truncated, nil
}

// fetchCollectedEntries 拉 /x/v3/fav/folder/collected/list?platform=web：
// web 端这个接口同时返回「我收藏的别人的收藏夹」和「我关注/订阅的合集（type=21）」。
// 旧版本或部分测试环境无该接口（HTTP 404）时按空列表处理，不影响自己创建的收藏夹。
func (a *bilibiliFavoriteAdapter) fetchCollectedEntries(ctx context.Context, client *http.Client, cookie, mixinKey string, mid int64) ([]bilibiliCollectedFolder, bool, error) {
	entries := make([]bilibiliCollectedFolder, 0, 16)
	truncated := false
	for page := 1; page <= 50; page++ {
		query := bilibiliSignQuery(map[string]string{
			"up_mid":   strconv.FormatInt(mid, 10),
			"pn":       strconv.Itoa(page),
			"ps":       "20",
			"platform": "web",
		}, mixinKey)
		req, err := a.newRequest(ctx, http.MethodGet, a.apiBase+"/x/v3/fav/folder/collected/list?"+query, cookie)
		if err != nil {
			return nil, false, err
		}
		resp, err := client.Do(req)
		if err != nil {
			return nil, false, fmt.Errorf("获取 B站收藏的收藏夹失败: %w", err)
		}
		body, err := readJSONBody(resp)
		if err != nil {
			return nil, false, err
		}
		if resp.StatusCode == http.StatusNotFound {
			return entries, truncated, nil
		}
		var pageData struct {
			Code    int    `json:"code"`
			Message string `json:"message"`
			Data    struct {
				List    []bilibiliCollectedFolder `json:"list"`
				Count   int                       `json:"count"`
				HasMore bool                      `json:"has_more"`
			} `json:"data"`
		}
		if err := json.Unmarshal(body, &pageData); err != nil {
			return nil, false, fmt.Errorf("解析 B站收藏的收藏夹失败: %w", err)
		}
		if pageData.Code != 0 {
			if pageData.Code == -101 || pageData.Code == -111 {
				return nil, false, fmt.Errorf("%w: B站 Cookie 未登录或已过期", ErrFavoriteLoginRequired)
			}
			return nil, false, fmt.Errorf("获取 B站收藏的收藏夹失败 (%d): %s", pageData.Code, pageData.Message)
		}
		list := pageData.Data.List
		entries = append(entries, list...)
		if len(entries) >= a.foldersCap {
			if len(entries) > a.foldersCap {
				entries = entries[:a.foldersCap]
			}
			truncated = true
			break
		}
		if len(list) == 0 {
			break
		}
		if pageData.Data.Count > 0 && page*20 >= pageData.Data.Count {
			break
		}
		if !pageData.Data.HasMore && len(list) < 20 {
			break
		}
		if !pageData.Data.HasMore && pageData.Data.Count <= 0 {
			break
		}
	}
	return entries, truncated, nil
}

func (a *bilibiliFavoriteAdapter) fetchFolderItems(ctx context.Context, client *http.Client, cookie, mixinKey string, folder bilibiliFavFolder, kind string) ([]model.Favorite, bool, error) {
	items := make([]model.Favorite, 0, 32)
	truncated := false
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
			if media.Type == 21 {
				// 收藏夹/收藏的收藏夹里可能夹着一条「合集收藏」：按合集展开成视频列表。
				seasonID := media.ID
				ownerMid := media.Upper.Mid
				if seasonID <= 0 || ownerMid <= 0 {
					continue
				}
				seasonTitle := strings.TrimSpace(media.Title)
				if seasonTitle == "" {
					seasonTitle = folderTitle
				}
				seasonItems, seasonTruncated, err := a.fetchSeasonItems(ctx, client, cookie, mixinKey, ownerMid, seasonID, seasonTitle, strings.TrimSpace(media.Upper.Name), media.FavTime, folder.ID, folderTitle, "season_in_folder")
				if err != nil {
					return nil, false, err
				}
				if seasonTruncated {
					truncated = true
				}
				items = append(items, seasonItems...)
				continue
			}
			items = append(items, bilibiliFolderMediaFavorite(folder.ID, folderTitle, kind, media))
		}
		if !pageData.Data.HasMore || len(pageData.Data.Medias) == 0 {
			break
		}
		if page == a.pagesPerCap {
			truncated = true
		}
	}
	return items, truncated, nil
}

func bilibiliFolderMediaFavorite(folderID int64, folderTitle, kind string, media bilibiliFavMedia) model.Favorite {
	mediaType := media.Type
	if mediaType == 0 {
		mediaType = 2
	}
	cover := bilibiliNormalizeCover(media.Cover)
	authorURL := ""
	if media.Upper.Mid > 0 {
		authorURL = fmt.Sprintf("https://space.bilibili.com/%d", media.Upper.Mid)
	}
	published := media.Pubtime
	if published <= 0 {
		published = media.Ctime
	}
	meta, _ := json.Marshal(bilibiliFavResourceMeta{
		FolderID:    folderID,
		FolderTitle: folderTitle,
		Aid:         media.ID,
		Type:        mediaType,
		Bvid:        media.Bvid,
		Kind:        kind,
	})
	item := model.Favorite{
		Source:       model.FavoriteSourceBilibili,
		SourceItemID: fmt.Sprintf("%d:%d:%d", folderID, mediaType, media.ID),
		Title:        strings.TrimSpace(media.Title),
		URL:          bilibiliVideoURL(media.Bvid, media.ID),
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
	return item
}

// fetchSeasonItems 展开一个 UGC 合集（/x/polymer/web-space/seasons_archives_list）。
// parentFolderID > 0 表示该合集是从某个收藏夹里收藏的合集条目展开的；否则是 collected/list 直接关注的合集。
func (a *bilibiliFavoriteAdapter) fetchSeasonItems(ctx context.Context, client *http.Client, cookie, mixinKey string, ownerMid, seasonID int64, seasonTitle, ownerName string, savedAt, parentFolderID int64, parentFolderTitle, kind string) ([]model.Favorite, bool, error) {
	const pageSize = 30
	items := make([]model.Favorite, 0, pageSize)
	truncated := false
	resolvedTitle := strings.TrimSpace(seasonTitle)
	resolvedOwner := strings.TrimSpace(ownerName)
	for page := 1; page <= a.pagesPerCap; page++ {
		query := bilibiliSignQuery(map[string]string{
			"mid":          strconv.FormatInt(ownerMid, 10),
			"season_id":    strconv.FormatInt(seasonID, 10),
			"sort_reverse": "false",
			"page_num":     strconv.Itoa(page),
			"page_size":    strconv.Itoa(pageSize),
			"web_location": "333.999",
		}, mixinKey)
		req, err := a.newRequest(ctx, http.MethodGet, a.apiBase+"/x/polymer/web-space/seasons_archives_list?"+query, cookie)
		if err != nil {
			return nil, false, err
		}
		resp, err := client.Do(req)
		if err != nil {
			return nil, false, fmt.Errorf("获取 B站合集「%s」失败: %w", seasonTitle, err)
		}
		body, err := readJSONBody(resp)
		if err != nil {
			return nil, false, err
		}
		var pageData struct {
			Code    int    `json:"code"`
			Message string `json:"message"`
			Data    struct {
				Meta struct {
					Name        string `json:"name"`
					Cover       string `json:"cover"`
					Mid         int64  `json:"mid"`
					Description string `json:"description"`
				} `json:"meta"`
				Archives []bilibiliSeasonArchive `json:"archives"`
				Page     struct {
					Total    int `json:"total"`
					PageSize int `json:"page_size"`
				} `json:"page"`
			} `json:"data"`
		}
		if err := json.Unmarshal(body, &pageData); err != nil {
			return nil, false, fmt.Errorf("解析 B站合集失败: %w", err)
		}
		if pageData.Code != 0 {
			if pageData.Code == -101 || pageData.Code == -111 {
				return nil, false, fmt.Errorf("%w: B站 Cookie 未登录或已过期", ErrFavoriteLoginRequired)
			}
			return nil, false, fmt.Errorf("获取 B站合集失败 (%d): %s", pageData.Code, pageData.Message)
		}
		metaName := strings.TrimSpace(pageData.Data.Meta.Name)
		if resolvedTitle == "" {
			resolvedTitle = metaName
		}
		folderTitle := strings.TrimSpace(parentFolderTitle)
		if folderTitle == "" {
			folderTitle = resolvedTitle
		}
		for _, archive := range pageData.Data.Archives {
			if archive.Aid == 0 && strings.TrimSpace(archive.Bvid) == "" {
				continue
			}
			author := strings.TrimSpace(archive.Owner.Name)
			if author == "" {
				author = resolvedOwner
			}
			uploaderMid := archive.Owner.Mid
			if uploaderMid <= 0 {
				uploaderMid = ownerMid
			}
			authorURL := ""
			if uploaderMid > 0 {
				authorURL = fmt.Sprintf("https://space.bilibili.com/%d", uploaderMid)
			}
			meta, _ := json.Marshal(bilibiliFavResourceMeta{
				FolderID:    parentFolderID,
				FolderTitle: folderTitle,
				Aid:         archive.Aid,
				Type:        2,
				Bvid:        archive.Bvid,
				SeasonID:    seasonID,
				SeasonTitle: resolvedTitle,
				Kind:        kind,
			})
			sourceItemID := fmt.Sprintf("season:%d:%d", seasonID, archive.Aid)
			if archive.Aid == 0 {
				sourceItemID = fmt.Sprintf("season:%d:%s", seasonID, strings.TrimSpace(archive.Bvid))
			}
			published := archive.Pubdate
			if published <= 0 {
				published = archive.Ctime
			}
			title := strings.TrimSpace(archive.Title)
			if title == "" {
				title = strings.TrimSpace(archive.Bvid)
			}
			item := model.Favorite{
				Source:       model.FavoriteSourceBilibili,
				SourceItemID: sourceItemID,
				Title:        title,
				URL:          bilibiliVideoURL(archive.Bvid, archive.Aid),
				Author:       author,
				AuthorURL:    authorURL,
				CoverURL:     bilibiliNormalizeCover(archive.Pic),
				Summary:      strings.TrimSpace(archive.Desc),
				Folder:       folderTitle,
				PublishedAt:  unixTimePtr(published),
				SourceMeta:   string(meta),
			}
			// 合集接口不返回单集收藏时间：用收藏/关注该合集的时间兜底，避免全部落成零值。
			if savedAt > 0 {
				item.SavedAt = time.Unix(savedAt, 0).UTC()
			}
			items = append(items, item)
		}
		archives := pageData.Data.Archives
		if len(archives) == 0 {
			break
		}
		pageSizeActual := pageData.Data.Page.PageSize
		if pageSizeActual <= 0 {
			pageSizeActual = pageSize
		}
		total := pageData.Data.Page.Total
		if total > 0 && page*pageSizeActual >= total {
			break
		}
		if total <= 0 && len(archives) < pageSizeActual {
			break
		}
		if page == a.pagesPerCap {
			truncated = true
		}
	}
	return items, truncated, nil
}

func (a *bilibiliFavoriteAdapter) Remove(ctx context.Context, client *http.Client, cookie string, fav model.Favorite) error {
	var meta bilibiliFavResourceMeta
	if err := json.Unmarshal([]byte(fav.SourceMeta), &meta); err != nil {
		return errors.New("B站收藏条目缺少收藏夹信息，无法取消收藏")
	}
	switch meta.Kind {
	case "collected_folder":
		return errors.New("暂不支持在 Krss 取消 B 站收藏的收藏夹，请前往 B 站操作")
	case "season", "season_in_folder":
		return errors.New("暂不支持在 Krss 取消 B 站合集内容，请前往 B 站操作")
	}
	if meta.FolderID == 0 || meta.Aid == 0 {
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
