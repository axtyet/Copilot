package service

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/model"
)

type publicBilibiliScopeMeta struct {
	UID         string `json:"uid"`
	FolderID    int64  `json:"folderId"`
	FolderTitle string `json:"folderTitle,omitempty"`
	Route       string `json:"route"`
	Mode        string `json:"mode"` // all = 整主页收藏；single = 单个收藏夹
}

func (s *favoriteService) pausePublicRequest(ctx context.Context) error {
	if s.requestDelay <= 0 {
		return nil
	}
	timer := time.NewTimer(s.requestDelay)
	defer timer.Stop()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-timer.C:
		return nil
	}
}

// publicBilibiliScopeAccess 把 B站公开收藏夹接入统一的分页范围同步：
// 一个公开收藏夹 = 一个 scope，不再有 50 夹 / 5 页 / 500 条硬上限。
type publicBilibiliScopeAccess struct {
	service *favoriteService
	account FavoritePublicAccount
}

func (p publicBilibiliScopeAccess) List(ctx context.Context) (FavoriteScopeList, error) {
	result := FavoriteScopeList{Complete: true}
	added := 0
	for _, route := range p.account.Routes {
		if bilibiliPublicLikeRoute(route) {
			continue
		}
		if uid, ok := bilibiliPublicAllFavUID(route); ok {
			folders, err := p.listFolders(ctx, uid)
			if err != nil {
				return FavoriteScopeList{}, err
			}
			for _, folder := range folders {
				if folder.ID <= 0 {
					continue
				}
				title := strings.TrimSpace(folder.Title)
				if title == "" {
					title = fmt.Sprintf("公开收藏夹 %d", folder.ID)
				}
				meta, _ := json.Marshal(publicBilibiliScopeMeta{
					UID:         uid,
					FolderID:    folder.ID,
					FolderTitle: title,
					Route:       route,
					Mode:        "all",
				})
				result.Scopes = append(result.Scopes, model.FavoriteScope{
					Kind:        model.FavoriteScopeKindBilibiliPublic,
					ExternalKey: fmt.Sprintf("public:bilibili:%s:folder:%d", p.account.ID, folder.ID),
					Folder:      title,
					Title:       title,
					Total:       folder.MediaCount,
					NextCursor:  "1",
					HasMore:     folder.MediaCount > 0,
					Meta:        string(meta),
				})
				added++
			}
			continue
		}
		if uid, fid, ok := bilibiliPublicSingleFavFID(route); ok {
			meta, _ := json.Marshal(publicBilibiliScopeMeta{
				UID:      uid,
				FolderID: fid,
				Route:    route,
				Mode:     "single",
			})
			result.Scopes = append(result.Scopes, model.FavoriteScope{
				Kind:        model.FavoriteScopeKindBilibiliPublic,
				ExternalKey: fmt.Sprintf("public:bilibili:%s:folder:%d", p.account.ID, fid),
				NextCursor:  "1",
				HasMore:     true,
				Meta:        string(meta),
			})
			added++
		}
	}
	if added == 0 {
		return FavoriteScopeList{}, errors.New("没有可用的公开收藏夹链接")
	}
	return result, nil
}

func (p publicBilibiliScopeAccess) listFolders(ctx context.Context, uid string) ([]bilibiliFavFolder, error) {
	if !favoriteDigitsPattern.MatchString(uid) {
		return nil, ErrFavoritePublicInvalidInput
	}
	endpoint := p.service.bilibiliAPIBase + "/x/v3/fav/folder/created/list-all?up_mid=" + url.QueryEscape(uid) + "&type=0"
	var payload struct {
		Code    int    `json:"code"`
		Message string `json:"message"`
		Data    struct {
			List []bilibiliFavFolder `json:"list"`
		} `json:"data"`
	}
	if err := p.service.bilibiliPublicJSON(ctx, endpoint, &payload); err != nil {
		return nil, fmt.Errorf("获取 B站公开收藏夹失败: %v", err)
	}
	if payload.Code != 0 {
		if risk := bilibiliCodeError(payload.Code, payload.Message, "获取 B站公开收藏夹失败"); risk != nil && errors.Is(risk, ErrFavoriteRiskControl) {
			return nil, risk
		}
		return nil, fmt.Errorf("获取 B站公开收藏夹失败（%d）：%s", payload.Code, strings.TrimSpace(payload.Message))
	}
	if len(payload.Data.List) == 0 {
		return nil, errors.New("该用户没有公开收藏夹（无公开数据，可能未公开或未创建）；请在 B站空间「收藏」中将收藏夹设为公开后再刷新")
	}
	return payload.Data.List, nil
}

func (p publicBilibiliScopeAccess) FetchPage(ctx context.Context, scope model.FavoriteScope) (FavoriteScopePage, error) {
	var meta publicBilibiliScopeMeta
	if strings.TrimSpace(scope.Meta) != "" {
		_ = json.Unmarshal([]byte(scope.Meta), &meta)
	}
	if meta.FolderID <= 0 {
		return FavoriteScopePage{}, errors.New("收藏夹 id 不合法")
	}
	page := 1
	if parsed, err := strconv.Atoi(strings.TrimSpace(scope.NextCursor)); err == nil && parsed > 0 {
		page = parsed
	}
	query := url.Values{}
	query.Set("media_id", strconv.FormatInt(meta.FolderID, 10))
	query.Set("pn", strconv.Itoa(page))
	query.Set("ps", strconv.Itoa(publicBilibiliPageSize))
	query.Set("platform", "web")
	query.Set("order", "mtime")
	query.Set("type", "0")
	query.Set("tid", "0")
	endpoint := p.service.bilibiliAPIBase + "/x/v3/fav/resource/list?" + query.Encode()
	if err := p.service.pausePublicRequest(ctx); err != nil {
		return FavoriteScopePage{}, err
	}
	req, err := p.service.newPublicAPIRequest(ctx, endpoint)
	if err != nil {
		return FavoriteScopePage{}, err
	}
	resp, err := p.service.httpClient(ctx).Do(req)
	if err != nil {
		return FavoriteScopePage{}, fmt.Errorf("获取 B站公开收藏夹失败: %w", err)
	}
	if riskErr := bilibiliRiskError(resp.StatusCode); riskErr != nil {
		resp.Body.Close()
		return FavoriteScopePage{}, riskErr
	}
	body, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	resp.Body.Close()
	if err != nil {
		return FavoriteScopePage{}, err
	}
	if resp.StatusCode < 200 || resp.StatusCode >= 300 {
		return FavoriteScopePage{}, fmt.Errorf("上游返回 HTTP %d", resp.StatusCode)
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
		return FavoriteScopePage{}, fmt.Errorf("解析 B站公开接口返回失败: %w", err)
	}
	if err := bilibiliCodeError(pageData.Code, pageData.Message, "B站接口返回"); err != nil {
		return FavoriteScopePage{}, err
	}
	folderTitle := strings.TrimSpace(meta.FolderTitle)
	if folderTitle == "" {
		folderTitle = strings.TrimSpace(scope.Folder)
	}
	if title := strings.TrimSpace(pageData.Data.Info.Title); title != "" {
		folderTitle = title
	}
	if folderTitle == "" {
		folderTitle = fmt.Sprintf("公开收藏夹 %d", meta.FolderID)
	}
	meta.FolderTitle = folderTitle
	metaJSON, _ := json.Marshal(meta)
	items := make([]model.Favorite, 0, len(pageData.Data.Medias))
	for _, media := range pageData.Data.Medias {
		if item, ok := bilibiliPublicFavoriteItem(p.account, meta.Route, meta.FolderID, folderTitle, media); ok {
			items = append(items, item)
		}
	}
	return FavoriteScopePage{
		Items:      items,
		NextCursor: strconv.Itoa(page + 1),
		HasMore:    pageData.Data.HasMore && len(pageData.Data.Medias) > 0,
		Folder:     folderTitle,
		Title:      folderTitle,
		Meta:       string(metaJSON),
	}, nil
}
