package service

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"net/url"
	"strconv"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/pkg/logger"
)

// 评论区扩展点宿主侧（comments.provider）。
//
// 宿主按条目原文 URL 主机后缀匹配已启用、已授权的评论来源；单个命中来源失败 / 超时 / panic
// 都归一成 *plugin.CommentError 写进 CommentsResult.Error（HTTP 仍 200，available:true），
// 不抛 5xx。未命中任何可用来源回 {available:false, items:[]}。

// commentProviderTimeout 单个插件评论拉取预算（评论可能要出网，14s）。
const commentProviderTimeout = 14 * time.Second

// commentMaxItems 单次最多回传评论条数；超出截断。
const commentMaxItems = 50

// commentMaxContentRunes 单条评论正文最大 rune 数；超出截断。
const commentMaxContentRunes = 5000

// FavoriteCommentReader 评论区解析收藏目标所需的最小读取能力（收藏详情传 favorite:<id>）。
type FavoriteCommentReader interface {
	GetByID(ctx context.Context, id int64) (model.Favorite, error)
}

// WithFavoriteCommentReader 挂上收藏读取能力，让收藏详情复用同一套宿主评论区。
// 不挂 ⇒ favorite:<id> 目标按 404 处理，普通条目评论区不受影响。
func WithFavoriteCommentReader(reader FavoriteCommentReader) PluginServiceOption {
	return func(s *pluginService) { s.favorites = reader }
}

// CommentQuery 顶层评论拉取请求参数（宿主侧入参，handler 校验长度）。
type CommentQuery struct {
	Sort   string
	Cursor string
}

// CommentReplyQuery 楼中楼回复拉取请求参数（rootID 为空由服务层回 ErrInvalid）。
type CommentReplyQuery struct {
	RootID string
	Sort   string
	Cursor string
}

// CommentProviderSummary 命中评论来源的宿主侧摘要（provider 对象内联在 CommentsResult）。
type CommentProviderSummary struct {
	// PluginID 归属插件 id。
	PluginID string `json:"pluginId"`
	// ID 来源标识（plugin 内 ID）。
	ID string `json:"id"`
	// Label 来源展示名。
	Label string `json:"label"`
}

// CommentsResult 评论拉取结果；前端按 available / error 渲染。
type CommentsResult struct {
	// Available 是否命中可用评论来源；false 时 provider / sorts 为空（omitempty）。
	Available bool `json:"available"`
	// Provider 命中的来源；available:false 时为 nil。
	Provider *CommentProviderSummary `json:"provider,omitempty"`
	// Sorts 来源支持的排序；为空时宿主回落 ["hot","new"]。
	Sorts []string `json:"sorts,omitempty"`
	// Sort 实际生效的排序。
	Sort string `json:"sort,omitempty"`
	// Total 评论总数（负数归零）。
	Total int `json:"total,omitempty"`
	// Items 本页评论；恒非 null（空页也是 []）。
	Items []plugin.CommentItem `json:"items"`
	// NextCursor 下一页游标；空 + HasMore=false 表示到末尾。
	NextCursor string `json:"nextCursor,omitempty"`
	// HasMore 是否还有下一页。
	HasMore bool `json:"hasMore"`
	// Error 插件调用失败归类；成功为 nil。
	Error *plugin.CommentError `json:"error,omitempty"`
}

// EntryComments 拉取某条目顶层评论。未命中可用来源回 available:false；命中后插件失败归一成
// CommentError 写进 result.Error，Go error 为 nil（条目不存在等宿主侧错误才返回 error）。
func (s *pluginService) EntryComments(ctx context.Context, entryID int64, q CommentQuery) (*CommentsResult, error) {
	_, target, err := s.commentTarget(ctx, entryID)
	if err != nil {
		return nil, err
	}
	return s.commentsByTarget(ctx, target, q)
}

// EntryCommentReplies 拉取某顶层评论的楼中楼回复；rootID 为空回 ErrInvalid。
func (s *pluginService) EntryCommentReplies(ctx context.Context, entryID int64, q CommentReplyQuery) (*CommentsResult, error) {
	if strings.TrimSpace(q.RootID) == "" {
		return nil, ErrInvalid
	}
	_, target, err := s.commentTarget(ctx, entryID)
	if err != nil {
		return nil, err
	}
	return s.commentRepliesByTarget(ctx, target, q)
}

// FavoriteComments 拉取收藏条目顶层评论：收藏详情没有 entries 行，按 favorite:<id> 解析原站 URL / 标题。
func (s *pluginService) FavoriteComments(ctx context.Context, favoriteID int64, q CommentQuery) (*CommentsResult, error) {
	target, err := s.favoriteCommentTarget(ctx, favoriteID)
	if err != nil {
		return nil, err
	}
	return s.commentsByTarget(ctx, target, q)
}

// FavoriteCommentReplies 拉取收藏条目某顶层评论的楼中楼回复；rootID 为空回 ErrInvalid。
func (s *pluginService) FavoriteCommentReplies(ctx context.Context, favoriteID int64, q CommentReplyQuery) (*CommentsResult, error) {
	if strings.TrimSpace(q.RootID) == "" {
		return nil, ErrInvalid
	}
	target, err := s.favoriteCommentTarget(ctx, favoriteID)
	if err != nil {
		return nil, err
	}
	return s.commentRepliesByTarget(ctx, target, q)
}

func (s *pluginService) commentsByTarget(ctx context.Context, target plugin.CommentTarget, q CommentQuery) (*CommentsResult, error) {
	named, info, ok := s.matchCommentProvider(ctx, target)
	if !ok {
		return &CommentsResult{Available: false, Items: []plugin.CommentItem{}}, nil
	}
	sort := resolveCommentSort(q.Sort, info.Sorts)
	listReq := plugin.CommentListRequest{
		ProviderID: info.ID,
		Target:     target,
		Sort:       sort,
		Cursor:     q.Cursor,
		Limit:      commentMaxItems,
	}
	pctx, cancel := context.WithTimeout(ctx, commentProviderTimeout)
	defer cancel()
	page, err := callCommentProviderSafe(pctx, func(ctx context.Context) (plugin.CommentPage, error) {
		return named.Provider.ListComments(ctx, listReq)
	})
	return s.buildCommentsResult(named.PluginID, info, page, sort, err), nil
}

func (s *pluginService) commentRepliesByTarget(ctx context.Context, target plugin.CommentTarget, q CommentReplyQuery) (*CommentsResult, error) {
	named, info, ok := s.matchCommentProvider(ctx, target)
	if !ok {
		return &CommentsResult{Available: false, Items: []plugin.CommentItem{}}, nil
	}
	sort := resolveCommentSort(q.Sort, info.Sorts)
	replyReq := plugin.CommentRepliesRequest{
		ProviderID: info.ID,
		Target:     target,
		RootID:     q.RootID,
		Sort:       sort,
		Cursor:     q.Cursor,
		Limit:      commentMaxItems,
	}
	pctx, cancel := context.WithTimeout(ctx, commentProviderTimeout)
	defer cancel()
	page, err := callCommentProviderSafe(pctx, func(ctx context.Context) (plugin.CommentPage, error) {
		return named.Provider.ListCommentReplies(ctx, replyReq)
	})
	return s.buildCommentsResult(named.PluginID, info, page, sort, err), nil
}

// favoriteCommentTarget 按收藏 id 构造评论定位上下文（与条目同口径，复用同一套 provider 匹配）。
func (s *pluginService) favoriteCommentTarget(ctx context.Context, favoriteID int64) (plugin.CommentTarget, error) {
	if s.favorites == nil {
		return plugin.CommentTarget{}, ErrNotFound
	}
	fav, err := s.favorites.GetByID(ctx, favoriteID)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) || errors.Is(err, ErrFavoriteNotFound) {
			return plugin.CommentTarget{}, ErrNotFound
		}
		return plugin.CommentTarget{}, err
	}
	return plugin.CommentTarget{
		EntryID:     "favorite:" + strconv.FormatInt(favoriteID, 10),
		URL:         strings.TrimSpace(fav.URL),
		Title:       strings.TrimSpace(fav.Title),
		ContentType: strings.TrimSpace(fav.Kind),
	}, nil
}

// commentTarget 按条目 id 取条目并构造评论定位上下文；条目不存在回 ErrNotFound。
func (s *pluginService) commentTarget(ctx context.Context, entryID int64) (model.Entry, plugin.CommentTarget, error) {
	entry, err := s.entries.GetByID(ctx, entryID)
	if err != nil {
		if errors.Is(err, sql.ErrNoRows) {
			return model.Entry{}, plugin.CommentTarget{}, ErrNotFound
		}
		return model.Entry{}, plugin.CommentTarget{}, err
	}
	target := plugin.CommentTarget{
		EntryID:     strconv.FormatInt(entryID, 10),
		FeedID:      strconv.FormatInt(entry.FeedID, 10),
		ContentType: entryContentType(entry),
	}
	if entry.URL != nil {
		target.URL = strings.TrimSpace(*entry.URL)
	}
	if entry.Title != nil {
		target.Title = strings.TrimSpace(*entry.Title)
	}
	return entry, target, nil
}

// matchCommentProvider 按插件 ID 顺序找第一个「已启用 + 已授权 comments.provider + 主机后缀命中」的来源。
// registry.CommentProviders() 本身只列已启用，这里再叠加启停位与授权双重校验。
func (s *pluginService) matchCommentProvider(ctx context.Context, target plugin.CommentTarget) (plugin.NamedCommentProvider, plugin.CommentProviderInfo, bool) {
	for _, named := range s.registry.CommentProviders() {
		if !s.registry.Enabled(named.PluginID) {
			continue
		}
		meta, ok := s.registry.Meta(named.PluginID)
		if !ok {
			continue
		}
		if !permissionAllowed(s.effectivePermissions(ctx, meta), plugin.PermissionCommentsProvider) {
			continue
		}
		for _, info := range named.Provider.CommentProviders() {
			if commentHostMatches(target.URL, info.Hosts) {
				return named, info, true
			}
		}
	}
	return plugin.NamedCommentProvider{}, plugin.CommentProviderInfo{}, false
}

// buildCommentsResult 归一化评论分页结果：成功清洗 items；失败把 err 归一成 CommentError。
// 成功与错误（available:true + error）都带 provider 与 sorts。
func (s *pluginService) buildCommentsResult(pluginID string, info plugin.CommentProviderInfo, page plugin.CommentPage, sort string, err error) *CommentsResult {
	sorts := info.Sorts
	if len(sorts) == 0 {
		sorts = []string{plugin.CommentSortHot, plugin.CommentSortNew}
	}
	res := &CommentsResult{
		Available: true,
		Provider:  &CommentProviderSummary{PluginID: pluginID, ID: info.ID, Label: info.Label},
		Sorts:     sorts,
		Items:     []plugin.CommentItem{},
		Sort:      sort,
	}
	if err != nil {
		logger.Warn("plugin comment provider failed",
			"module", "plugin", "action", "comments", "resource", "comment-provider",
			"result", "failed", "plugin_id", pluginID, "provider_id", info.ID, "error", err)
		res.Error = plugin.AsCommentError(err)
		return res
	}
	res.Items = cleanCommentItems(page.Items)
	res.Total = page.Total
	if res.Total < 0 {
		res.Total = 0
	}
	res.NextCursor = page.NextCursor
	res.HasMore = page.HasMore
	if page.Sort != "" {
		res.Sort = page.Sort
	}
	return res
}

// callCommentProviderSafe 调插件并隔离 panic（内置轨 panic 不能拖垮评论区）。
func callCommentProviderSafe(ctx context.Context, fn func(context.Context) (plugin.CommentPage, error)) (page plugin.CommentPage, err error) {
	defer func() {
		if r := recover(); r != nil {
			page = plugin.CommentPage{}
			err = fmt.Errorf("plugin comment provider panic: %v", r)
		}
	}()
	return fn(ctx)
}

// cleanCommentItems 清洗回传评论：条数上限、正文截断、URL 白名单（仅 http/https）、保证切片非 null。
func cleanCommentItems(items []plugin.CommentItem) []plugin.CommentItem {
	out := make([]plugin.CommentItem, 0, len(items))
	for i, item := range items {
		if i >= commentMaxItems {
			break
		}
		item.Content = truncateRunes(item.Content, commentMaxContentRunes)
		if !safeCommentURL(item.Author.AvatarURL) {
			item.Author.AvatarURL = ""
		}
		if !safeCommentURL(item.Author.ProfileURL) {
			item.Author.ProfileURL = ""
		}
		out = append(out, item)
	}
	return out
}

// safeCommentURL 只放行 http/https；其余 scheme（javascript: / data: 等）清空。
func safeCommentURL(raw string) bool {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return false
	}
	u, err := url.Parse(raw)
	if err != nil {
		return false
	}
	return u.Scheme == "http" || u.Scheme == "https"
}

// resolveCommentSort 排序回落：空 / 非法 → 来源首个支持排序；来源未声明 → hot。
func resolveCommentSort(req string, allowed []string) string {
	fallback := plugin.CommentSortHot
	if len(allowed) > 0 {
		fallback = allowed[0]
	}
	req = strings.TrimSpace(req)
	if req == "" {
		return fallback
	}
	for _, a := range allowed {
		if a == req {
			return req
		}
	}
	return fallback
}

// entryContentType 尽力推断条目类型：音频 enclosure → podcast，视频 enclosure → video；其余留空。
func entryContentType(entry model.Entry) string {
	if entry.EnclosureType != nil {
		t := strings.ToLower(strings.TrimSpace(*entry.EnclosureType))
		switch {
		case strings.HasPrefix(t, "audio/"):
			return "podcast"
		case strings.HasPrefix(t, "video/"):
			return "video"
		}
	}
	return ""
}

// commentHostMatches 主机后缀匹配：host == 声明值或 host 是其子域（大小写不敏感）。
func commentHostMatches(rawURL string, hosts []string) bool {
	u, err := url.Parse(strings.TrimSpace(rawURL))
	if err != nil {
		return false
	}
	host := strings.ToLower(u.Hostname())
	if host == "" {
		return false
	}
	for _, h := range hosts {
		h = strings.ToLower(strings.TrimSpace(h))
		if h == "" {
			continue
		}
		if host == h || strings.HasSuffix(host, "."+h) {
			return true
		}
	}
	return false
}
