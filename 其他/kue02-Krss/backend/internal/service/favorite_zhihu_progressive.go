package service

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/model"
)

const zhihuScopePageSize = 20

type zhihuScopeMeta struct {
	CollectionID   string `json:"collectionId,omitempty"`
	Followed       bool   `json:"followed,omitempty"`
	Title          string `json:"title,omitempty"`
	URLToken       string `json:"urlToken,omitempty"`
	MemberID       string `json:"memberId,omitempty"`
	VotedEndpoint  string `json:"votedEndpoint,omitempty"`
	SegmentMember  string `json:"segmentMember,omitempty"`
	LastFullScanAt string `json:"lastFullScanAt,omitempty"`
}

func (a *zhihuFavoriteAdapter) fetchMeForScopes(ctx context.Context, client *http.Client, cookie string) (string, string, error) {
	meURL := a.baseURL + "/api/v4/me"
	body, status, err := a.do(ctx, client, http.MethodGet, meURL, cookie, nil)
	if err != nil {
		return "", "", fmt.Errorf("知乎登录态检查失败: %w", err)
	}
	if err := zhihuCheckAuth(status, body); err != nil {
		return "", "", err
	}
	var meResp zhihuMe
	_ = json.Unmarshal(body, &meResp)
	if strings.TrimSpace(meResp.URLToken) == "" && len(meResp.ID) == 0 {
		var wrapped zhihuMeResponse
		if err := json.Unmarshal(body, &wrapped); err == nil {
			meResp = wrapped.Data
		}
	}
	urlToken := strings.TrimSpace(meResp.URLToken)
	memberID := zhihuMeID(meResp.ID)
	if urlToken == "" {
		urlToken = memberID
	}
	if urlToken == "" {
		return "", "", fmt.Errorf("%w: 无法读取知乎账号信息，请重新登录", ErrFavoriteLoginRequired)
	}
	return urlToken, memberID, nil
}

// ListFavoriteScopes 列出知乎账号的收藏夹（自建 + 关注）、赞同与划线范围。
func (a *zhihuFavoriteAdapter) ListFavoriteScopes(ctx context.Context, client *http.Client, cookie string) (FavoriteScopeList, error) {
	urlToken, memberID, err := a.fetchMeForScopes(ctx, client, cookie)
	if err != nil {
		return FavoriteScopeList{}, err
	}
	collections, _, err := a.fetchCollections(ctx, client, cookie, urlToken)
	if err != nil {
		return FavoriteScopeList{}, err
	}
	result := FavoriteScopeList{Complete: true}
	seen := make(map[string]bool)
	appendCollection := func(collection zhihuCollection, followed bool) {
		id := collection.ID.String()
		if id == "" || seen[id] {
			return
		}
		seen[id] = true
		title := strings.TrimSpace(collection.Title)
		if title == "" {
			title = "知乎收藏夹 " + id
		}
		meta, _ := json.Marshal(zhihuScopeMeta{
			CollectionID: id,
			Followed:     followed,
			Title:        title,
		})
		result.Scopes = append(result.Scopes, model.FavoriteScope{
			Kind:        model.FavoriteScopeKindZhihuCollection,
			ExternalKey: "collection:" + id,
			Folder:      title,
			Title:       title,
			Total:       collection.ItemCount,
			NextCursor:  "0",
			HasMore:     true,
			Meta:        string(meta),
		})
	}
	for _, collection := range collections {
		appendCollection(collection, false)
	}
	followed, _, followedErr := a.fetchFollowedCollections(ctx, client, cookie, urlToken)
	if followedErr != nil {
		if errors.Is(followedErr, ErrFavoriteLoginRequired) || errors.Is(followedErr, ErrFavoriteRiskControl) {
			return FavoriteScopeList{}, followedErr
		}
		result.Complete = false
		result.Warnings = append(result.Warnings, "获取知乎关注的收藏夹失败："+followedErr.Error())
	} else {
		for _, collection := range followed {
			appendCollection(collection, true)
		}
	}
	votedMeta, _ := json.Marshal(zhihuScopeMeta{URLToken: urlToken})
	result.Scopes = append(result.Scopes, model.FavoriteScope{
		Kind:        model.FavoriteScopeKindZhihuVoted,
		ExternalKey: "voted",
		Folder:      "赞同",
		Title:       "赞同",
		NextCursor:  "",
		HasMore:     true,
		Meta:        string(votedMeta),
	})
	segmentMember := memberID
	if segmentMember == "" {
		segmentMember = urlToken
	}
	segmentsMeta, _ := json.Marshal(zhihuScopeMeta{URLToken: urlToken, MemberID: memberID, SegmentMember: segmentMember})
	result.Scopes = append(result.Scopes, model.FavoriteScope{
		Kind:        model.FavoriteScopeKindZhihuSegments,
		ExternalKey: "segments",
		Folder:      "划线",
		Title:       "划线",
		NextCursor:  "",
		HasMore:     true,
		Meta:        string(segmentsMeta),
	})
	return result, nil
}

func (a *zhihuFavoriteAdapter) FetchFavoriteScopePage(ctx context.Context, client *http.Client, cookie string, scope model.FavoriteScope) (FavoriteScopePage, error) {
	var meta zhihuScopeMeta
	if strings.TrimSpace(scope.Meta) != "" {
		_ = json.Unmarshal([]byte(scope.Meta), &meta)
	}
	switch scope.Kind {
	case model.FavoriteScopeKindZhihuCollection:
		return a.fetchZhihuCollectionScopePage(ctx, client, cookie, scope, meta)
	case model.FavoriteScopeKindZhihuVoted:
		return a.fetchZhihuVotedScopePage(ctx, client, cookie, scope, meta)
	case model.FavoriteScopeKindZhihuSegments:
		return a.fetchZhihuSegmentsScopePage(ctx, client, cookie, scope, meta)
	default:
		return FavoriteScopePage{}, fmt.Errorf("不支持的知乎收藏范围类型: %s", scope.Kind)
	}
}

func (a *zhihuFavoriteAdapter) fetchZhihuCollectionScopePage(ctx context.Context, client *http.Client, cookie string, scope model.FavoriteScope, meta zhihuScopeMeta) (FavoriteScopePage, error) {
	collectionID := strings.TrimSpace(meta.CollectionID)
	if collectionID == "" {
		return FavoriteScopePage{}, fmt.Errorf("知乎收藏夹范围缺少收藏夹 id")
	}
	offset := 0
	if parsed, err := strconv.Atoi(strings.TrimSpace(scope.NextCursor)); err == nil && parsed > 0 {
		offset = parsed
	}
	fullURL := fmt.Sprintf("%s/api/v4/collections/%s/items?offset=%d&limit=%d", a.baseURL, url.PathEscape(collectionID), offset, zhihuScopePageSize)
	body, status, err := a.do(ctx, client, http.MethodGet, fullURL, cookie, nil)
	if err != nil {
		return FavoriteScopePage{}, fmt.Errorf("获取知乎收藏夹「%s」失败: %w", scope.Folder, err)
	}
	if err := zhihuCheckAuth(status, body); err != nil {
		return FavoriteScopePage{}, err
	}
	var resp struct {
		Data   []zhihuCollectionItem `json:"data"`
		Paging zhihuPaging           `json:"paging"`
	}
	if err := json.Unmarshal(body, &resp); err != nil {
		return FavoriteScopePage{}, fmt.Errorf("解析知乎收藏夹失败: %w", err)
	}
	items := make([]model.Favorite, 0, len(resp.Data))
	for _, rawItem := range resp.Data {
		if item, ok := zhihuCollectionScopeFavorite(collectionID, scope.Folder, meta.Followed, rawItem); ok {
			items = append(items, item)
		}
	}
	return FavoriteScopePage{
		Items:      items,
		NextCursor: strconv.Itoa(offset + zhihuScopePageSize),
		HasMore:    !resp.Paging.IsEnd && len(resp.Data) > 0,
	}, nil
}

func zhihuCollectionScopeFavorite(collectionID, folder string, followed bool, rawItem zhihuCollectionItem) (model.Favorite, bool) {
	content := rawItem.Content
	if content.ID == "" && content.Type == "" && rawItem.ID != "" {
		plain, _ := json.Marshal(rawItem)
		var direct zhihuContent
		if json.Unmarshal(plain, &direct) == nil {
			content = direct
		}
	}
	if content.ID == "" && content.Type == "" {
		return model.Favorite{}, false
	}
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
	itemMeta, _ := json.Marshal(zhihuFavoriteMeta{
		CollectionID: zhihuID(collectionID),
		Followed:     followed,
		ContentType:  content.Type,
		ContentID:    content.ID,
	})
	item := model.Favorite{
		Source:       model.FavoriteSourceZhihu,
		SourceItemID: fmt.Sprintf("%s:%s:%s", collectionID, content.Type, content.ID),
		Title:        zhihuItemTitle(content, excerpt),
		URL:          zhihuItemURL(content),
		Author:       strings.TrimSpace(content.Author.Name),
		AuthorURL:    authorURL,
		CoverURL:     cover,
		Summary:      excerpt,
		Content:      strings.TrimSpace(content.Content),
		Folder:       folder,
		PublishedAt:  unixTimePtr(published),
		SourceMeta:   string(itemMeta),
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
	return item, true
}

func (a *zhihuFavoriteAdapter) fetchZhihuVotedScopePage(ctx context.Context, client *http.Client, cookie string, scope model.FavoriteScope, meta zhihuScopeMeta) (FavoriteScopePage, error) {
	endpoints := make([]string, 0, 2)
	if raw := strings.TrimSpace(meta.VotedEndpoint); raw != "" {
		if strings.HasPrefix(raw, "/") {
			endpoints = append(endpoints, a.baseURL+raw)
		} else {
			endpoints = append(endpoints, raw)
		}
	}
	if len(endpoints) == 0 && meta.URLToken != "" {
		endpoints = append(endpoints,
			fmt.Sprintf("%s/api/v3/moments/%s/activities?limit=20&desktop=true", a.baseURL, url.PathEscape(meta.URLToken)),
			fmt.Sprintf("%s/api/v4/members/%s/activities?limit=20&desktop=true", a.baseURL, url.PathEscape(meta.URLToken)),
		)
	}
	cursor := strings.TrimSpace(scope.NextCursor)
	if cursor != "" {
		endpoints = []string{cursor}
	}
	if len(endpoints) == 0 {
		return FavoriteScopePage{}, fmt.Errorf("知乎赞同范围缺少用户信息")
	}
	var lastErr error
	allNotFound := true
	usedEndpoint := ""
	for _, endpoint := range endpoints {
		body, status, err := a.do(ctx, client, http.MethodGet, endpoint, cookie, nil)
		if err != nil {
			lastErr = fmt.Errorf("获取知乎赞同内容失败: %w", err)
			allNotFound = false
			continue
		}
		if status == http.StatusNotFound {
			lastErr = fmt.Errorf("知乎赞同内容接口返回 404")
			continue
		}
		if err := zhihuCheckAuth(status, body); err != nil {
			if errors.Is(err, ErrFavoriteLoginRequired) || errors.Is(err, ErrFavoriteRiskControl) {
				return FavoriteScopePage{}, err
			}
			lastErr = fmt.Errorf("知乎赞同内容接口 %w", err)
			allNotFound = false
			continue
		}
		var resp struct {
			Data   []zhihuActivity `json:"data"`
			Paging zhihuPaging     `json:"paging"`
		}
		if err := json.Unmarshal(body, &resp); err != nil {
			lastErr = fmt.Errorf("解析知乎赞同内容失败: %w", err)
			allNotFound = false
			continue
		}
		items := make([]model.Favorite, 0, len(resp.Data))
		for _, act := range resp.Data {
			if item, ok := zhihuVotedScopeFavorite(act); ok {
				items = append(items, item)
			}
		}
		usedEndpoint = endpoint
		nextCursor := zhihuNextScopeCursor(a.baseURL, endpoint, resp.Paging.Next, zhihuScopePageSize)
		hasMore := !resp.Paging.IsEnd && len(resp.Data) > 0
		newMeta := meta
		newMeta.VotedEndpoint = usedEndpoint
		metaJSON, _ := json.Marshal(newMeta)
		return FavoriteScopePage{
			Items:      items,
			NextCursor: nextCursor,
			HasMore:    hasMore,
			Meta:       string(metaJSON),
		}, nil
	}
	if allNotFound && cursor == "" {
		// 与旧的整来源同步一致：两个动态接口都 404 时视为无赞同数据，不阻断其它收藏范围。
		newMeta := meta
		newMeta.VotedEndpoint = endpoints[0]
		metaJSON, _ := json.Marshal(newMeta)
		return FavoriteScopePage{HasMore: false, Meta: string(metaJSON)}, nil
	}
	if lastErr == nil {
		lastErr = fmt.Errorf("获取知乎赞同内容失败")
	}
	return FavoriteScopePage{}, lastErr
}

func zhihuVotedScopeFavorite(act zhihuActivity) (model.Favorite, bool) {
	content, ok := zhihuActivityContent(act)
	if !ok {
		return model.Favorite{}, false
	}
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
	itemMeta, _ := json.Marshal(zhihuFavoriteMeta{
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
		SourceMeta:   string(itemMeta),
	}
	if votedAt > 0 {
		item.SavedAt = time.Unix(votedAt, 0).UTC()
	}
	return item, true
}

func (a *zhihuFavoriteAdapter) fetchZhihuSegmentsScopePage(ctx context.Context, client *http.Client, cookie string, scope model.FavoriteScope, meta zhihuScopeMeta) (FavoriteScopePage, error) {
	cursor := strings.TrimSpace(scope.NextCursor)
	candidates := make([]string, 0, 2)
	if preferred := strings.TrimSpace(meta.SegmentMember); preferred != "" {
		candidates = append(candidates, preferred)
	}
	for _, id := range []string{meta.MemberID, meta.URLToken} {
		id = strings.TrimSpace(id)
		if id == "" {
			continue
		}
		dup := false
		for _, existing := range candidates {
			if existing == id {
				dup = true
				break
			}
		}
		if !dup {
			candidates = append(candidates, id)
		}
	}
	endpoints := make([]string, 0, 2)
	if cursor != "" {
		endpoints = append(endpoints, cursor)
	} else {
		for _, candidate := range candidates {
			endpoints = append(endpoints, fmt.Sprintf("%s/api/v4/members/%s/segments?limit=%d&offset=0", a.baseURL, url.PathEscape(candidate), zhihuScopePageSize))
		}
	}
	if len(endpoints) == 0 {
		return FavoriteScopePage{}, fmt.Errorf("知乎划线范围缺少用户信息")
	}
	var lastErr error
	allNotFound := true
	for i, endpoint := range endpoints {
		body, status, err := a.do(ctx, client, http.MethodGet, endpoint, cookie, nil)
		if err != nil {
			lastErr = fmt.Errorf("获取知乎划线失败: %w", err)
			allNotFound = false
			continue
		}
		if status == http.StatusNotFound {
			lastErr = fmt.Errorf("知乎划线接口返回 404")
			continue
		}
		if err := zhihuCheckAuth(status, body); err != nil {
			if errors.Is(err, ErrFavoriteLoginRequired) || errors.Is(err, ErrFavoriteRiskControl) {
				return FavoriteScopePage{}, err
			}
			lastErr = fmt.Errorf("知乎划线接口 %w", err)
			allNotFound = false
			continue
		}
		var resp struct {
			Data   []zhihuSegment `json:"data"`
			Paging zhihuPaging    `json:"paging"`
		}
		if err := json.Unmarshal(body, &resp); err != nil {
			lastErr = fmt.Errorf("解析知乎划线失败: %w", err)
			allNotFound = false
			continue
		}
		items := make([]model.Favorite, 0, len(resp.Data))
		for _, rawSegment := range resp.Data {
			if item, ok := zhihuSegmentScopeFavorite(rawSegment); ok {
				items = append(items, item)
			}
		}
		nextCursor := zhihuNextScopeCursor(a.baseURL, endpoint, resp.Paging.Next, zhihuScopePageSize)
		hasMore := !resp.Paging.IsEnd && len(resp.Data) > 0
		newMeta := meta
		if cursor == "" && i < len(candidates) {
			newMeta.SegmentMember = candidates[i]
		}
		metaJSON, _ := json.Marshal(newMeta)
		return FavoriteScopePage{
			Items:      items,
			NextCursor: nextCursor,
			HasMore:    hasMore,
			Meta:       string(metaJSON),
		}, nil
	}
	if allNotFound && cursor == "" {
		return FavoriteScopePage{HasMore: false}, nil
	}
	if lastErr == nil {
		lastErr = fmt.Errorf("获取知乎划线失败")
	}
	return FavoriteScopePage{}, lastErr
}

func zhihuSegmentScopeFavorite(rawSegment zhihuSegment) (model.Favorite, bool) {
	content, ok := zhihuSegmentSourceContent(rawSegment)
	if !ok {
		return model.Favorite{}, false
	}
	quote := stripZhihuExcerpt(rawSegment.Content)
	segmentKey := rawSegment.ID.String()
	if segmentKey == "" {
		segmentKey = content.Type + ":" + content.ID.String() + ":" + quote
	}
	cover := zhihuFavoriteCover(content)
	authorURL := ""
	if content.Author.URLToken != "" {
		authorURL = "https://www.zhihu.com/people/" + content.Author.URLToken
	}
	published := content.CreatedTime
	if published <= 0 {
		published = content.UpdatedTime
	}
	title := strings.TrimSpace(content.Title)
	if title == "" {
		title = strings.TrimSpace(content.Question.Title)
		if title != "" && strings.EqualFold(content.Type, "answer") && content.Author.Name != "" {
			title = title + " · " + content.Author.Name
		}
	}
	if title == "" {
		title = zhihuSegmentFallbackTitle(quote)
	}
	itemMeta, _ := json.Marshal(zhihuFavoriteMeta{
		Origin:      "segment",
		ContentType: content.Type,
		ContentID:   content.ID,
		SegmentID:   rawSegment.ID,
	})
	item := model.Favorite{
		Source:       model.FavoriteSourceZhihu,
		SourceItemID: "segment:" + segmentKey,
		Title:        title,
		URL:          zhihuSegmentURL(content),
		Author:       strings.TrimSpace(content.Author.Name),
		AuthorURL:    authorURL,
		CoverURL:     cover,
		Summary:      quote,
		Content:      strings.TrimSpace(content.Content),
		Folder:       "划线",
		PublishedAt:  unixTimePtr(published),
		SourceMeta:   string(itemMeta),
	}
	saved := rawSegment.CreatedTime
	if saved <= 0 {
		saved = rawSegment.Reaction.CreatedTime
	}
	if saved <= 0 {
		saved = rawSegment.UpdatedTime
	}
	if saved <= 0 {
		saved = content.UpdatedTime
	}
	if saved > 0 {
		item.SavedAt = time.Unix(saved, 0).UTC()
	}
	return item, true
}

// zhihuNextScopeCursor 生成下一页游标：优先用 paging.next；没有时按 offset 递增。
// 即使当前页 is_end=true 也保留一个可续拉的 offset 游标，后续页首插入新内容后还能继续补旧页。
func zhihuNextScopeCursor(baseURL, currentURL, next string, pageSize int) string {
	next = strings.TrimSpace(next)
	if next != "" {
		if strings.HasPrefix(next, "/") {
			return baseURL + next
		}
		if strings.HasPrefix(next, "http://") || strings.HasPrefix(next, "https://") {
			return next
		}
		return baseURL + "/" + strings.TrimLeft(next, "/")
	}
	parsed, err := url.Parse(currentURL)
	if err != nil {
		return ""
	}
	q := parsed.Query()
	offset, _ := strconv.Atoi(q.Get("offset"))
	q.Set("offset", strconv.Itoa(offset+pageSize))
	parsed.RawQuery = q.Encode()
	return parsed.String()
}
