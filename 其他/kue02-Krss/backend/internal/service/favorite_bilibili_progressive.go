package service

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"strconv"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/model"
)

const bilibiliScopePageSize = 20
const bilibiliSeasonScopePageSize = 30

type bilibiliScopeMeta struct {
	FolderID          int64  `json:"folderId"`
	FolderTitle       string `json:"folderTitle"`
	OwnerMid          int64  `json:"ownerMid"`
	SeasonID          int64  `json:"seasonId,omitempty"`
	SeasonTitle       string `json:"seasonTitle,omitempty"`
	OwnerName         string `json:"ownerName,omitempty"`
	SavedAt           int64  `json:"savedAt,omitempty"`
	ParentFolderID    int64  `json:"parentFolderId,omitempty"`
	ParentFolderTitle string `json:"parentFolderTitle,omitempty"`
	Kind              string `json:"kind,omitempty"`
}

func (a *bilibiliFavoriteAdapter) pace(ctx context.Context) error {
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

func bilibiliRiskError(status int) error {
	switch status {
	case http.StatusPreconditionFailed, http.StatusForbidden:
		return fmt.Errorf("%w: B站接口返回 HTTP %d，已放慢拉取节奏，请稍后再试", ErrFavoriteRiskControl, status)
	case http.StatusUnauthorized:
		return fmt.Errorf("%w: B站 Cookie 未登录或已过期", ErrFavoriteLoginRequired)
	default:
		return nil
	}
}

func bilibiliCodeError(code int, message, action string) error {
	switch code {
	case 0:
		return nil
	case -101, -111:
		return fmt.Errorf("%w: B站 Cookie 未登录或已过期", ErrFavoriteLoginRequired)
	case -412, -352, -509, -799:
		return fmt.Errorf("%w: %s（%d）：%s", ErrFavoriteRiskControl, action, code, strings.TrimSpace(message))
	default:
		return fmt.Errorf("%s (%d): %s", action, code, strings.TrimSpace(message))
	}
}

// getNav 取登录 mid 与 WBI 密钥，并缓存 30 分钟：同一轮翻多个收藏夹时只打一次 nav。
func (a *bilibiliFavoriteAdapter) getNav(ctx context.Context, client *http.Client, cookie string) (int64, string, error) {
	cacheKey := cookie
	a.navMu.Lock()
	if cached, ok := a.navCache[cacheKey]; ok && time.Now().Before(cached.expires) {
		a.navMu.Unlock()
		return cached.mid, cached.mixinKey, nil
	}
	a.navMu.Unlock()

	if err := a.pace(ctx); err != nil {
		return 0, "", err
	}
	navReq, err := a.newRequest(ctx, http.MethodGet, a.apiBase+"/x/web-interface/nav", cookie)
	if err != nil {
		return 0, "", err
	}
	navResp, err := client.Do(navReq)
	if err != nil {
		return 0, "", fmt.Errorf("bilibili 登录态检查失败: %w", err)
	}
	if riskErr := bilibiliRiskError(navResp.StatusCode); riskErr != nil {
		navResp.Body.Close()
		return 0, "", riskErr
	}
	navBody, err := readJSONBody(navResp)
	if err != nil {
		return 0, "", fmt.Errorf("读取 B站登录态失败: %w", err)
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
		return 0, "", fmt.Errorf("解析 B站登录态失败: %w", err)
	}
	if nav.Code != 0 || !nav.Data.IsLogin || nav.Data.Mid == 0 {
		return 0, "", fmt.Errorf("%w: B站 Cookie 未登录或已过期", ErrFavoriteLoginRequired)
	}
	mixinKey := bilibiliMixinKey(nav.Data.WbiImg.ImgURL, nav.Data.WbiImg.SubURL)
	a.navMu.Lock()
	if a.navCache == nil {
		a.navCache = make(map[string]bilibiliNavInfo)
	}
	a.navCache[cacheKey] = bilibiliNavInfo{mid: nav.Data.Mid, mixinKey: mixinKey, expires: time.Now().Add(30 * time.Minute)}
	a.navMu.Unlock()
	return nav.Data.Mid, mixinKey, nil
}

// ListFavoriteScopes 列出当前 B站账号的全部收藏夹、收藏的收藏夹与关注的合集（只列范围，不拉条目）。
func (a *bilibiliFavoriteAdapter) ListFavoriteScopes(ctx context.Context, client *http.Client, cookie string) (FavoriteScopeList, error) {
	mid, mixinKey, err := a.getNav(ctx, client, cookie)
	if err != nil {
		return FavoriteScopeList{}, err
	}
	created, err := a.fetchAllCreatedFolders(ctx, client, cookie, mixinKey, mid)
	if err != nil {
		return FavoriteScopeList{}, err
	}
	result := FavoriteScopeList{Complete: true}
	for _, folder := range created {
		if folder.ID <= 0 {
			continue
		}
		meta, _ := json.Marshal(bilibiliScopeMeta{
			FolderID:    folder.ID,
			FolderTitle: strings.TrimSpace(folder.Title),
			OwnerMid:    mid,
			Kind:        "owned",
		})
		result.Scopes = append(result.Scopes, model.FavoriteScope{
			Kind:        model.FavoriteScopeKindBilibiliFolder,
			ExternalKey: fmt.Sprintf("folder:owned:%d", folder.ID),
			Folder:      strings.TrimSpace(folder.Title),
			Title:       strings.TrimSpace(folder.Title),
			Total:       folder.MediaCount,
			NextCursor:  "1",
			HasMore:     true,
			Meta:        string(meta),
		})
	}
	collected, complete, warning, err := a.fetchAllCollectedEntries(ctx, client, cookie, mixinKey, mid)
	if err != nil {
		// 登录态/风控直接冒泡；其它错误降级为「未列全」，不按范围消失清理旧数据。
		if isBilibiliFatalScopeError(err) {
			return FavoriteScopeList{}, err
		}
		result.Complete = false
		result.Warnings = append(result.Warnings, "获取 B站收藏的收藏夹失败："+err.Error())
	} else {
		if !complete {
			result.Complete = false
		}
		if warning != "" {
			result.Warnings = append(result.Warnings, warning)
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
				meta, _ := json.Marshal(bilibiliScopeMeta{
					OwnerMid:    ownerMid,
					SeasonID:    refID,
					SeasonTitle: title,
					OwnerName:   strings.TrimSpace(entry.Upper.Name),
					SavedAt:     entry.savedAt(),
					Kind:        "season",
				})
				result.Scopes = append(result.Scopes, model.FavoriteScope{
					Kind:        model.FavoriteScopeKindBilibiliSeason,
					ExternalKey: fmt.Sprintf("season:%d:%d", ownerMid, refID),
					Folder:      title,
					Title:       title,
					NextCursor:  "1",
					HasMore:     true,
					Meta:        string(meta),
				})
				continue
			}
			meta, _ := json.Marshal(bilibiliScopeMeta{
				FolderID:    refID,
				FolderTitle: title,
				Kind:        "collected_folder",
			})
			result.Scopes = append(result.Scopes, model.FavoriteScope{
				Kind:        model.FavoriteScopeKindBilibiliFolder,
				ExternalKey: fmt.Sprintf("folder:collected:%d", refID),
				Folder:      title,
				Title:       title,
				Total:       entry.MediaCount,
				NextCursor:  "1",
				HasMore:     true,
				Meta:        string(meta),
			})
		}
	}
	return result, nil
}

func isBilibiliFatalScopeError(err error) bool {
	return err != nil && (errors.Is(err, ErrFavoriteLoginRequired) || errors.Is(err, ErrFavoriteRiskControl))
}

func (a *bilibiliFavoriteAdapter) fetchAllCreatedFolders(ctx context.Context, client *http.Client, cookie, mixinKey string, mid int64) ([]bilibiliFavFolder, error) {
	folderQuery := bilibiliSignQuery(map[string]string{
		"up_mid": strconv.FormatInt(mid, 10),
		"type":   "0",
	}, mixinKey)
	if err := a.pace(ctx); err != nil {
		return nil, err
	}
	folderReq, err := a.newRequest(ctx, http.MethodGet, a.apiBase+"/x/v3/fav/folder/created/list-all?"+folderQuery, cookie)
	if err != nil {
		return nil, err
	}
	folderResp, err := client.Do(folderReq)
	if err != nil {
		return nil, fmt.Errorf("获取 B站收藏夹失败: %w", err)
	}
	if riskErr := bilibiliRiskError(folderResp.StatusCode); riskErr != nil {
		folderResp.Body.Close()
		return nil, riskErr
	}
	folderBody, err := readJSONBody(folderResp)
	if err != nil {
		return nil, err
	}
	var folderData struct {
		Code    int    `json:"code"`
		Message string `json:"message"`
		Data    struct {
			List []bilibiliFavFolder `json:"list"`
		} `json:"data"`
	}
	if err := json.Unmarshal(folderBody, &folderData); err != nil {
		return nil, fmt.Errorf("解析 B站收藏夹失败: %w", err)
	}
	if err := bilibiliCodeError(folderData.Code, folderData.Message, "获取 B站收藏夹失败"); err != nil {
		return nil, err
	}
	return folderData.Data.List, nil
}

// fetchAllCollectedEntries 分页拉全「我收藏的收藏夹 / 关注的合集」；50 页为安全上限。
func (a *bilibiliFavoriteAdapter) fetchAllCollectedEntries(ctx context.Context, client *http.Client, cookie, mixinKey string, mid int64) ([]bilibiliCollectedFolder, bool, string, error) {
	entries := make([]bilibiliCollectedFolder, 0, 16)
	const maxPages = 50
	for page := 1; page <= maxPages; page++ {
		query := bilibiliSignQuery(map[string]string{
			"up_mid":   strconv.FormatInt(mid, 10),
			"pn":       strconv.Itoa(page),
			"ps":       "20",
			"platform": "web",
		}, mixinKey)
		if err := a.pace(ctx); err != nil {
			return nil, false, "", err
		}
		req, err := a.newRequest(ctx, http.MethodGet, a.apiBase+"/x/v3/fav/folder/collected/list?"+query, cookie)
		if err != nil {
			return nil, false, "", err
		}
		resp, err := client.Do(req)
		if err != nil {
			return nil, false, "", fmt.Errorf("获取 B站收藏的收藏夹失败: %w", err)
		}
		if resp.StatusCode == http.StatusNotFound {
			resp.Body.Close()
			return entries, true, "", nil
		}
		if riskErr := bilibiliRiskError(resp.StatusCode); riskErr != nil {
			resp.Body.Close()
			return nil, false, "", riskErr
		}
		body, err := readJSONBody(resp)
		if err != nil {
			return nil, false, "", err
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
			return nil, false, "", fmt.Errorf("解析 B站收藏的收藏夹失败: %w", err)
		}
		if err := bilibiliCodeError(pageData.Code, pageData.Message, "获取 B站收藏的收藏夹失败"); err != nil {
			return nil, false, "", err
		}
		list := pageData.Data.List
		entries = append(entries, list...)
		if len(list) == 0 {
			return entries, true, "", nil
		}
		if pageData.Data.Count > 0 && page*20 >= pageData.Data.Count {
			return entries, true, "", nil
		}
		if !pageData.Data.HasMore {
			return entries, true, "", nil
		}
		if page == maxPages {
			return entries, false, "B站收藏的收藏夹/合集超过 1000 个，仅列出了前 1000 个", nil
		}
	}
	return entries, true, "", nil
}

func (a *bilibiliFavoriteAdapter) FetchFavoriteScopePage(ctx context.Context, client *http.Client, cookie string, scope model.FavoriteScope) (FavoriteScopePage, error) {
	var meta bilibiliScopeMeta
	if strings.TrimSpace(scope.Meta) != "" {
		_ = json.Unmarshal([]byte(scope.Meta), &meta)
	}
	_, mixinKey, err := a.getNav(ctx, client, cookie)
	if err != nil {
		return FavoriteScopePage{}, err
	}
	switch scope.Kind {
	case model.FavoriteScopeKindBilibiliSeason:
		return a.fetchSeasonScopePage(ctx, client, cookie, mixinKey, scope, meta)
	default:
		return a.fetchFolderScopePage(ctx, client, cookie, mixinKey, scope, meta)
	}
}

func (a *bilibiliFavoriteAdapter) fetchFolderScopePage(ctx context.Context, client *http.Client, cookie, mixinKey string, scope model.FavoriteScope, meta bilibiliScopeMeta) (FavoriteScopePage, error) {
	page := 1
	if parsed, err := strconv.Atoi(strings.TrimSpace(scope.NextCursor)); err == nil && parsed > 0 {
		page = parsed
	}
	folderID := meta.FolderID
	if folderID <= 0 {
		return FavoriteScopePage{}, fmt.Errorf("b站收藏夹范围缺少收藏夹 id")
	}
	folderTitle := strings.TrimSpace(scope.Folder)
	if folderTitle == "" {
		folderTitle = strings.TrimSpace(meta.FolderTitle)
	}
	query := bilibiliSignQuery(map[string]string{
		"media_id":     strconv.FormatInt(folderID, 10),
		"pn":           strconv.Itoa(page),
		"ps":           strconv.Itoa(bilibiliScopePageSize),
		"platform":     "web",
		"order":        "mtime",
		"type":         "0",
		"tid":          "0",
		"web_location": "333.1387",
	}, mixinKey)
	if err := a.pace(ctx); err != nil {
		return FavoriteScopePage{}, err
	}
	req, err := a.newRequest(ctx, http.MethodGet, a.apiBase+"/x/v3/fav/resource/list?"+query, cookie)
	if err != nil {
		return FavoriteScopePage{}, err
	}
	resp, err := client.Do(req)
	if err != nil {
		return FavoriteScopePage{}, fmt.Errorf("获取 B站收藏夹「%s」失败: %w", folderTitle, err)
	}
	if riskErr := bilibiliRiskError(resp.StatusCode); riskErr != nil {
		resp.Body.Close()
		return FavoriteScopePage{}, riskErr
	}
	body, err := readJSONBody(resp)
	if err != nil {
		return FavoriteScopePage{}, err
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
		return FavoriteScopePage{}, fmt.Errorf("解析 B站收藏夹失败: %w", err)
	}
	if err := bilibiliCodeError(pageData.Code, pageData.Message, "获取 B站收藏夹失败"); err != nil {
		return FavoriteScopePage{}, err
	}
	resolvedTitle := strings.TrimSpace(pageData.Data.Info.Title)
	if resolvedTitle == "" {
		resolvedTitle = folderTitle
	}
	if resolvedTitle == "" {
		resolvedTitle = fmt.Sprintf("收藏夹 %d", folderID)
	}
	kind := strings.TrimSpace(meta.Kind)
	if kind == "" {
		kind = "owned"
	}
	items := make([]model.Favorite, 0, len(pageData.Data.Medias))
	children := make([]model.FavoriteScope, 0)
	for _, media := range pageData.Data.Medias {
		if media.Type == 21 {
			seasonID := media.ID
			ownerMid := media.Upper.Mid
			if seasonID <= 0 || ownerMid <= 0 {
				continue
			}
			seasonTitle := strings.TrimSpace(media.Title)
			if seasonTitle == "" {
				seasonTitle = resolvedTitle
			}
			childMeta, _ := json.Marshal(bilibiliScopeMeta{
				OwnerMid:          ownerMid,
				SeasonID:          seasonID,
				SeasonTitle:       seasonTitle,
				OwnerName:         strings.TrimSpace(media.Upper.Name),
				SavedAt:           media.FavTime,
				ParentFolderID:    folderID,
				ParentFolderTitle: resolvedTitle,
				Kind:              "season_in_folder",
			})
			children = append(children, model.FavoriteScope{
				Kind: model.FavoriteScopeKindBilibiliSeason,
				// 规范键与「收藏的合集」一致（season:<ownerMid>:<seasonID>），父夹信息放 meta，
				// 同一合集不会因为出现在收藏夹里就多出一套范围/条目。
				ExternalKey: fmt.Sprintf("season:%d:%d", ownerMid, seasonID),
				Folder:      resolvedTitle,
				Title:       seasonTitle,
				NextCursor:  "1",
				HasMore:     true,
				Meta:        string(childMeta),
			})
			continue
		}
		items = append(items, bilibiliFolderMediaFavorite(folderID, resolvedTitle, kind, media))
	}
	return FavoriteScopePage{
		Items:      items,
		Children:   children,
		NextCursor: strconv.Itoa(page + 1),
		HasMore:    pageData.Data.HasMore && len(pageData.Data.Medias) > 0,
		Folder:     resolvedTitle,
	}, nil
}

func (a *bilibiliFavoriteAdapter) fetchSeasonScopePage(ctx context.Context, client *http.Client, cookie, mixinKey string, scope model.FavoriteScope, meta bilibiliScopeMeta) (FavoriteScopePage, error) {
	page := 1
	if parsed, err := strconv.Atoi(strings.TrimSpace(scope.NextCursor)); err == nil && parsed > 0 {
		page = parsed
	}
	ownerMid := meta.OwnerMid
	seasonID := meta.SeasonID
	if ownerMid <= 0 || seasonID <= 0 {
		return FavoriteScopePage{}, fmt.Errorf("B站合集范围缺少合集信息")
	}
	resolvedTitle := strings.TrimSpace(meta.SeasonTitle)
	if resolvedTitle == "" {
		resolvedTitle = strings.TrimSpace(scope.Title)
	}
	folderTitle := strings.TrimSpace(meta.ParentFolderTitle)
	if folderTitle == "" {
		folderTitle = strings.TrimSpace(scope.Folder)
	}
	query := bilibiliSignQuery(map[string]string{
		"mid":          strconv.FormatInt(ownerMid, 10),
		"season_id":    strconv.FormatInt(seasonID, 10),
		"sort_reverse": "false",
		"page_num":     strconv.Itoa(page),
		"page_size":    strconv.Itoa(bilibiliSeasonScopePageSize),
		"web_location": "333.999",
	}, mixinKey)
	if err := a.pace(ctx); err != nil {
		return FavoriteScopePage{}, err
	}
	req, err := a.newRequest(ctx, http.MethodGet, a.apiBase+"/x/polymer/web-space/seasons_archives_list?"+query, cookie)
	if err != nil {
		return FavoriteScopePage{}, err
	}
	resp, err := client.Do(req)
	if err != nil {
		return FavoriteScopePage{}, fmt.Errorf("获取 B站合集「%s」失败: %w", resolvedTitle, err)
	}
	if riskErr := bilibiliRiskError(resp.StatusCode); riskErr != nil {
		resp.Body.Close()
		return FavoriteScopePage{}, riskErr
	}
	body, err := readJSONBody(resp)
	if err != nil {
		return FavoriteScopePage{}, err
	}
	var pageData struct {
		Code    int    `json:"code"`
		Message string `json:"message"`
		Data    struct {
			Meta struct {
				Name        string `json:"name"`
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
		return FavoriteScopePage{}, fmt.Errorf("解析 B站合集失败: %w", err)
	}
	if err := bilibiliCodeError(pageData.Code, pageData.Message, "获取 B站合集失败"); err != nil {
		return FavoriteScopePage{}, err
	}
	if resolvedTitle == "" {
		resolvedTitle = strings.TrimSpace(pageData.Data.Meta.Name)
	}
	if folderTitle == "" {
		folderTitle = resolvedTitle
	}
	authorFallback := strings.TrimSpace(meta.OwnerName)
	items := make([]model.Favorite, 0, len(pageData.Data.Archives))
	for _, archive := range pageData.Data.Archives {
		if archive.Aid == 0 && strings.TrimSpace(archive.Bvid) == "" {
			continue
		}
		author := strings.TrimSpace(archive.Owner.Name)
		if author == "" {
			author = authorFallback
		}
		uploaderMid := archive.Owner.Mid
		if uploaderMid <= 0 {
			uploaderMid = ownerMid
		}
		authorURL := ""
		if uploaderMid > 0 {
			authorURL = fmt.Sprintf("https://space.bilibili.com/%d", uploaderMid)
		}
		itemMeta, _ := json.Marshal(bilibiliFavResourceMeta{
			FolderID:    meta.ParentFolderID,
			FolderTitle: folderTitle,
			Aid:         archive.Aid,
			Type:        2,
			Bvid:        archive.Bvid,
			SeasonID:    seasonID,
			SeasonTitle: resolvedTitle,
			Kind:        meta.Kind,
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
			SourceMeta:   string(itemMeta),
		}
		if meta.SavedAt > 0 {
			item.SavedAt = time.Unix(meta.SavedAt, 0).UTC()
		}
		items = append(items, item)
	}
	pageSizeActual := pageData.Data.Page.PageSize
	if pageSizeActual <= 0 {
		pageSizeActual = bilibiliSeasonScopePageSize
	}
	total := pageData.Data.Page.Total
	hasMore := false
	if len(pageData.Data.Archives) > 0 {
		if total > 0 {
			hasMore = page*pageSizeActual < total
		} else {
			hasMore = len(pageData.Data.Archives) >= pageSizeActual
		}
	}
	return FavoriteScopePage{
		Items:      items,
		NextCursor: strconv.Itoa(page + 1),
		HasMore:    hasMore,
		Total:      total,
		Folder:     folderTitle,
		Title:      resolvedTitle,
	}, nil
}
