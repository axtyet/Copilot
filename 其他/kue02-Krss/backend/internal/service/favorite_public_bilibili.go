package service

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"sync"
	"time"

	"krss/backend/internal/model"
)

// B站公开收藏夹直连上限：公开收藏夹接口不带登录态也能拉，但个人收藏可能上千条，
// 这里设个硬上限并标记 truncated，避免一次刷新打爆上游和本地库。
// 每个收藏夹最多 5 页（100 条）、全部最多 500 条，最多 4 个收藏夹并发拉取，
// 最坏 50 夹约 250 次分页请求，配合前端单独放宽的刷新超时，避免默认 30s 直接超时。
const (
	publicBilibiliFoldersCap        = 50
	publicBilibiliPagesPerFolder    = 5
	publicBilibiliPageSize          = 20
	publicBilibiliItemsPerFolderCap = publicBilibiliPagesPerFolder * publicBilibiliPageSize // 每个收藏夹最多 100 条（ps=20）
	publicBilibiliTotalItemsCap     = 500
	publicBilibiliFolderWorkers     = 4
	publicBilibiliProfileTimeout    = 7 * time.Second
)

// bilibiliPublicLikeRoute 识别旧版的公开点赞路由 /bilibili/user/like/:uid。
// 收藏视图的 B站范围只有收藏，这个路由已停用，只用于剪掉旧公开来源配置里的残留。
func bilibiliPublicLikeRoute(route string) bool {
	parts := splitURLPath(route)
	return len(parts) >= 3 && parts[0] == model.FavoriteSourceBilibili &&
		parts[1] == "user" && parts[2] == "like"
}

// bilibiliPublicAllFavUID 识别整主页收藏路由 /bilibili/user/fav/:uid。
func bilibiliPublicAllFavUID(route string) (string, bool) {
	parts := splitURLPath(route)
	if len(parts) >= 4 && parts[0] == model.FavoriteSourceBilibili &&
		parts[1] == "user" && parts[2] == "fav" && favoriteDigitsPattern.MatchString(parts[3]) {
		return parts[3], true
	}
	return "", false
}

// bilibiliPublicSingleFavFID 识别单个收藏夹路由 /bilibili/fav/:uid/:fid。
func bilibiliPublicSingleFavFID(route string) (uid string, fid int64, ok bool) {
	parts := splitURLPath(route)
	if len(parts) >= 4 && parts[0] == model.FavoriteSourceBilibili &&
		parts[1] == "fav" && favoriteDigitsPattern.MatchString(parts[2]) &&
		favoriteDigitsPattern.MatchString(parts[3]) {
		id, err := strconv.ParseInt(parts[3], 10, 64)
		if err == nil && id > 0 {
			return parts[2], id, true
		}
	}
	return "", 0, false
}

func (s *favoriteService) newPublicAPIRequest(ctx context.Context, rawURL string) (*http.Request, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, rawURL, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", favoriteUserAgent)
	req.Header.Set("Accept", "application/json, text/plain, */*")
	req.Header.Set("Referer", "https://www.bilibili.com/")
	return req, nil
}

func (s *favoriteService) bilibiliPublicJSON(ctx context.Context, rawURL string, target any) error {
	req, err := s.newPublicAPIRequest(ctx, rawURL)
	if err != nil {
		return err
	}
	resp, err := s.httpClient(ctx).Do(req)
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	body, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	if err != nil {
		return err
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		if resp.StatusCode == http.StatusPreconditionFailed || resp.StatusCode == http.StatusForbidden || resp.StatusCode == http.StatusTooManyRequests {
			return fmt.Errorf("%w: 上游返回 HTTP %d，请稍后再试", ErrFavoriteRiskControl, resp.StatusCode)
		}
		return fmt.Errorf("上游返回 HTTP %d", resp.StatusCode)
	}
	if err := json.Unmarshal(body, target); err != nil {
		return fmt.Errorf("解析 B站公开接口返回失败: %w", err)
	}
	return nil
}

// fetchBilibiliPublicFolders 直连 B站公开接口拉取某 UID 的全部公开收藏夹（含真实收藏夹标题）。
// 单个空收藏夹算成功 0 条，不算失败；部分收藏夹失败、或命中收藏夹数/单夹页数/总量上限时
// 返回 warning 并标记 truncated，让前端能看到「仅同步了一部分」。
func (s *favoriteService) fetchBilibiliPublicFolders(ctx context.Context, account FavoritePublicAccount, uid string) ([]model.Favorite, bool, string, error) {
	if !favoriteDigitsPattern.MatchString(uid) {
		return nil, false, "", ErrFavoritePublicInvalidInput
	}
	endpoint := s.bilibiliAPIBase + "/x/v3/fav/folder/created/list-all?up_mid=" + url.QueryEscape(uid) + "&type=0"
	var payload struct {
		Code    int    `json:"code"`
		Message string `json:"message"`
		Data    struct {
			List []bilibiliFavFolder `json:"list"`
		} `json:"data"`
	}
	if err := s.bilibiliPublicJSON(ctx, endpoint, &payload); err != nil {
		return nil, false, "", fmt.Errorf("获取 B站公开收藏夹失败: %v", err)
	}
	if payload.Code != 0 {
		return nil, false, "", fmt.Errorf("获取 B站公开收藏夹失败（%d）：%s", payload.Code, strings.TrimSpace(payload.Message))
	}
	folders := payload.Data.List
	if len(folders) == 0 {
		return nil, false, "", errors.New("该用户没有公开收藏夹（无公开数据，可能未公开或未创建）；请在 B站空间「收藏」中将收藏夹设为公开后再刷新")
	}
	truncated := false
	warnings := make([]string, 0)
	if len(folders) > publicBilibiliFoldersCap {
		folders = folders[:publicBilibiliFoldersCap]
		truncated = true
		warnings = append(warnings, fmt.Sprintf("公开收藏夹共 %d 个，超过上限，仅同步前 %d 个", len(payload.Data.List), publicBilibiliFoldersCap))
	}

	type folderResult struct {
		items     []model.Favorite
		truncated bool
		skipped   bool
		err       error
	}
	results := make([]folderResult, len(folders))
	sem := make(chan struct{}, publicBilibiliFolderWorkers)
	var wg sync.WaitGroup
	for i, folder := range folders {
		// 明确没有公开内容（media_count=0）的收藏夹直接算成功空夹，省一次请求也避免误判失败。
		if folder.MediaCount == 0 {
			results[i] = folderResult{skipped: true}
			continue
		}
		wg.Add(1)
		go func(idx int, f bilibiliFavFolder) {
			defer wg.Done()
			select {
			case sem <- struct{}{}:
			case <-ctx.Done():
				results[idx] = folderResult{err: ctx.Err()}
				return
			}
			defer func() { <-sem }()
			items, trunc, err := s.fetchBilibiliPublicFolder(ctx, account, f, "")
			results[idx] = folderResult{items: items, truncated: trunc, err: err}
		}(i, folder)
	}
	wg.Wait()

	items := make([]model.Favorite, 0, 64)
	folderErrors := make([]string, 0)
	succeeded := 0
	for i, folder := range folders {
		res := results[i]
		if res.skipped {
			succeeded++
			continue
		}
		if res.err != nil {
			folderErrors = append(folderErrors, fmt.Sprintf("收藏夹「%s」：%v", folder.Title, res.err))
			continue
		}
		succeeded++
		if res.truncated {
			truncated = true
			warnings = append(warnings, fmt.Sprintf(
				"收藏夹「%s」超过 %d 条，仅同步前 %d 条",
				folder.Title, publicBilibiliItemsPerFolderCap, publicBilibiliItemsPerFolderCap,
			))
		}
		items = append(items, res.items...)
	}
	if succeeded == 0 {
		if len(folderErrors) == 0 {
			return nil, false, "", errors.New("获取 B站公开收藏夹内容失败")
		}
		return nil, false, "", errors.New(strings.Join(folderErrors, "；"))
	}
	if len(folderErrors) > 0 {
		// 部分收藏夹没拉到：按截断处理，避免同步清理误删本地已有条目。
		truncated = true
		warnings = append(warnings, "部分收藏夹拉取失败："+strings.Join(folderErrors, "；"))
	}
	if len(items) > publicBilibiliTotalItemsCap {
		items = items[:publicBilibiliTotalItemsCap]
		truncated = true
		warnings = append(warnings, fmt.Sprintf(
			"公开收藏超过 %d 条，仅同步前 %d 条",
			publicBilibiliTotalItemsCap, publicBilibiliTotalItemsCap,
		))
	}
	if len(items) == 0 && len(folderErrors) == 0 {
		// 收藏夹存在但全部为空：仍算成功同步 0 条（允许清理取消的收藏），同时明确告诉用户无公开数据并给出开启公开的引导。
		warnings = append(warnings, "该用户暂无公开收藏数据；请在 B站空间「收藏」中添加或公开收藏夹后再刷新")
	}
	return items, truncated, strings.Join(warnings, "；"), nil
}

// fetchBilibiliPublicFolder 直连拉取单个公开收藏夹条目，返回真实收藏夹标题写入 Folder。
func (s *favoriteService) fetchBilibiliPublicFolder(ctx context.Context, account FavoritePublicAccount, folder bilibiliFavFolder, route string) ([]model.Favorite, bool, error) {
	folderID := folder.ID
	if folderID == 0 {
		return nil, false, errors.New("收藏夹 id 不合法")
	}
	folderTitle := strings.TrimSpace(folder.Title)
	items := make([]model.Favorite, 0, 32)
	truncated := false
	for page := 1; page <= publicBilibiliPagesPerFolder; page++ {
		query := url.Values{}
		query.Set("media_id", strconv.FormatInt(folderID, 10))
		query.Set("pn", strconv.Itoa(page))
		query.Set("ps", strconv.Itoa(publicBilibiliPageSize))
		query.Set("platform", "web")
		query.Set("order", "mtime")
		query.Set("type", "0")
		query.Set("tid", "0")
		endpoint := s.bilibiliAPIBase + "/x/v3/fav/resource/list?" + query.Encode()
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
		if err := s.bilibiliPublicJSON(ctx, endpoint, &pageData); err != nil {
			return nil, false, err
		}
		if pageData.Code != 0 {
			return nil, false, fmt.Errorf("B站接口返回（%d）：%s", pageData.Code, strings.TrimSpace(pageData.Message))
		}
		if page == 1 {
			if title := strings.TrimSpace(pageData.Data.Info.Title); title != "" {
				folderTitle = title
			}
			// 空收藏夹（code=0、无条目、无下一页）是合法状态：返回 0 条成功，
			// 不要当失败，否则同步会一直 truncated 而无法清理已被移空的收藏夹。
			if len(pageData.Data.Medias) == 0 && !pageData.Data.HasMore {
				return items, false, nil
			}
		}
		if folderTitle == "" {
			folderTitle = fmt.Sprintf("收藏夹 %d", folderID)
		}
		for _, media := range pageData.Data.Medias {
			if item, ok := bilibiliPublicFavoriteItem(account, route, folderID, folderTitle, media); ok {
				items = append(items, item)
			}
		}
		if !pageData.Data.HasMore || len(pageData.Data.Medias) == 0 {
			break
		}
		if page == publicBilibiliPagesPerFolder {
			truncated = true
		}
	}
	return items, truncated, nil
}

func bilibiliPublicFavoriteItem(account FavoritePublicAccount, route string, folderID int64, folderTitle string, media bilibiliFavMedia) (model.Favorite, bool) {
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
	meta, _ := json.Marshal(map[string]any{
		"origin":      "bilibili-api",
		"accountId":   account.ID,
		"route":       route,
		"folderId":    folderID,
		"folderTitle": folderTitle,
		"aid":         media.ID,
		"type":        mediaType,
		"bvid":        media.Bvid,
	})
	item := model.Favorite{
		Source:       model.FavoriteSourceBilibili,
		SourceItemID: fmt.Sprintf("public:bilibili:fav:%d:%d:%d", folderID, mediaType, media.ID),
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
	if item.Title == "" {
		item.Title = folderTitle
	}
	if media.FavTime > 0 {
		item.SavedAt = time.Unix(media.FavTime, 0).UTC()
	}
	return item, true
}

// fetchBilibiliPublicFolderByID 直连拉取单个收藏夹（/bilibili/fav/:uid/:fid），标题取自接口 info.title。
func (s *favoriteService) fetchBilibiliPublicFolderByID(ctx context.Context, account FavoritePublicAccount, uid string, fid int64, route string) ([]model.Favorite, bool, error) {
	_ = uid
	items, truncated, err := s.fetchBilibiliPublicFolder(ctx, account, bilibiliFavFolder{ID: fid}, route)
	if err != nil {
		return nil, false, err
	}
	return items, truncated, nil
}

// fetchPublicProfile 拉取公开主页的昵称/头像（B站 card 接口 / 知乎 members 接口）。
// 只在启用直连时调用；失败返回 ok=false，不阻塞添加/刷新。
func (s *favoriteService) fetchPublicProfile(ctx context.Context, account FavoritePublicAccount) (SiteProfile, bool) {
	if !s.directPublicFetchEnabled() {
		return SiteProfile{}, false
	}
	profileCtx, cancel := context.WithTimeout(ctx, publicBilibiliProfileTimeout)
	defer cancel()
	switch account.Source {
	case model.FavoriteSourceBilibili:
		return s.fetchBilibiliPublicProfile(profileCtx, account.UID)
	case model.FavoriteSourceZhihu:
		return s.fetchZhihuPublicProfile(profileCtx, account)
	default:
		return SiteProfile{}, false
	}
}

func (s *favoriteService) fetchBilibiliPublicProfile(ctx context.Context, uid string) (SiteProfile, bool) {
	if !favoriteDigitsPattern.MatchString(uid) {
		return SiteProfile{}, false
	}
	endpoint := s.bilibiliAPIBase + "/x/web-interface/card?mid=" + url.QueryEscape(uid)
	var payload struct {
		Code int `json:"code"`
		Data struct {
			Card struct {
				Name string `json:"name"`
				Face string `json:"face"`
			} `json:"card"`
		} `json:"data"`
	}
	if err := s.bilibiliPublicJSON(ctx, endpoint, &payload); err != nil || payload.Code != 0 {
		return SiteProfile{}, false
	}
	name := strings.TrimSpace(payload.Data.Card.Name)
	if name == "" {
		return SiteProfile{}, false
	}
	return SiteProfile{Name: name, Avatar: cleanProfileAvatar(payload.Data.Card.Face)}, true
}

func (s *favoriteService) fetchZhihuPublicProfile(ctx context.Context, account FavoritePublicAccount) (SiteProfile, bool) {
	// 知乎主页动态路由 /zhihu/people/activities/:token 才能拿到 members 资料；
	// 收藏夹（collection）没有对应用户 token，跳过资料解析。
	token := ""
	for _, route := range account.Routes {
		parts := splitURLPath(route)
		if len(parts) >= 4 && parts[0] == model.FavoriteSourceZhihu && parts[1] == "people" && parts[2] == "activities" {
			token = parts[3]
			break
		}
	}
	if token == "" {
		return SiteProfile{}, false
	}
	endpoint := s.zhihuAPIBase + "/api/v4/members/" + url.PathEscape(token) + "?include=name,avatar_url,avatar_url_template"
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, endpoint, nil)
	if err != nil {
		return SiteProfile{}, false
	}
	req.Header.Set("User-Agent", favoriteUserAgent)
	req.Header.Set("Referer", "https://www.zhihu.com/")
	req.Header.Set("Accept", "application/json")
	// 知乎公开接口对未登录网络环境风控较严；站点凭证里已登录知乎时带上主账号 Cookie 提高成功率。
	if s.creds != nil {
		if cookie := s.creds.GetCookie(ctx, model.FavoriteSourceZhihu); cookie != "" {
			req.Header.Set("Cookie", cookie)
		}
	}
	resp, err := s.httpClient(ctx).Do(req)
	if err != nil {
		return SiteProfile{}, false
	}
	defer resp.Body.Close()
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return SiteProfile{}, false
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if err != nil {
		return SiteProfile{}, false
	}
	var payload struct {
		Name              string `json:"name"`
		AvatarURL         string `json:"avatar_url"`
		AvatarURLTemplate string `json:"avatar_url_template"`
		Avatar            struct {
			URL string `json:"url"`
		} `json:"avatar"`
	}
	if err := json.Unmarshal(body, &payload); err != nil {
		return SiteProfile{}, false
	}
	name := strings.TrimSpace(payload.Name)
	if name == "" {
		return SiteProfile{}, false
	}
	avatar := payload.Avatar.URL
	if avatar == "" {
		avatar = payload.AvatarURL
	}
	if avatar == "" && payload.AvatarURLTemplate != "" {
		avatar = strings.ReplaceAll(payload.AvatarURLTemplate, "{size}", "xl")
	}
	return SiteProfile{Name: name, Avatar: cleanProfileAvatar(avatar)}, true
}
