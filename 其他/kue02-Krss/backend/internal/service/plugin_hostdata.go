package service

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"math"
	"sort"
	"strconv"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/internal/textutil"
)

// 通用宿主只读数据 API（插件 token 域）：
//
//	GET /api/plugins/:id/host/feeds    feeds:read
//	GET /api/plugins/:id/host/folders  feeds:read
//	GET /api/plugins/:id/host/filters  filters:read
//	GET /api/plugins/:id/host/entries  entries:read（Content 需 entries:full）
//
// 这里不写死任何具体插件：只按插件 id 校验「已启用 + 权限已授予」，再按通用查询返回数据。
// 语义与条目列表 / 旧只读分享保持同一口径：view 白名单 7 个内置内容视图（recommended 走推荐服务，
// 未装配明确 ErrPluginHostDataRecommendUnavailable→503）、folder 递归语义复用 EntryService.List、
// filter 仅允许 kind=view 的智能文件夹、feedIds 合并去重按发布时间/ID 倒序截断（缺失订阅跳过）。

const (
	pluginHostEntriesDefaultLimit = 50
	pluginHostEntriesMaxLimit     = 100
	pluginHostFeedsMaxCount       = 100
	pluginHostSummaryMaxRunes     = 300
)

// PluginHostDataDeps 宿主数据 API 依赖（都是现成服务/仓储的窄接口集合）。
// 未注入的部署调用 host 数据接口回 ErrPluginHostDataUnavailable，不静默返回空数据。
type PluginHostDataDeps struct {
	Entries   EntryService
	Folders   repository.FolderRepository
	Feeds     repository.FeedRepository
	Filters   repository.FilterRepository
	Recommend RecommendService
	// Embedding 语义检索（issue #23）：插件宿主数据 API 的语义搜索 / 找相似；nil = 语义搜索回退关键词、找相似返回不可用。
	Embedding EmbeddingService
	// Tags Jev 受控标签库（迁移 95）：插件只读标签与本条目标签；nil = 返回空列表。
	Tags repository.TagRepository
	// Settings 插件读推荐设置快照；nil = 返回默认偏好。
	Settings SettingsService
}

// ErrPluginHostDataSemanticUnavailable 插件调宿主找相似时语义检索未配置 / 不可用（503）。
var ErrPluginHostDataSemanticUnavailable = errors.New("语义检索不可用")

// WithPluginHostData 挂上宿主只读数据 API 的依赖。
func WithPluginHostData(deps PluginHostDataDeps) PluginServiceOption {
	return func(s *pluginService) {
		s.hostData = &deps
	}
}

// hostPermission 校验插件存在、已启用、且 perm 已授权（entries:read 内含于 entries:full）。
func (s *pluginService) hostPermission(ctx context.Context, pluginID, perm string) (plugin.Meta, map[string]bool, error) {
	meta, ok := s.registry.Meta(pluginID)
	if !ok {
		return plugin.Meta{}, nil, ErrPluginNotFound
	}
	if !s.registry.Enabled(pluginID) {
		return plugin.Meta{}, nil, ErrPluginDisabled
	}
	effective := s.effectivePermissions(ctx, meta)
	if !permissionAllowed(effective, perm) {
		return plugin.Meta{}, effective, fmt.Errorf("%w: %s", ErrPluginCapabilityNotGranted, perm)
	}
	return meta, effective, nil
}

func (s *pluginService) hostDataDeps() (*PluginHostDataDeps, error) {
	if s.hostData == nil || s.hostData.Feeds == nil || s.hostData.Folders == nil || s.hostData.Filters == nil || s.hostData.Entries == nil {
		return nil, ErrPluginHostDataUnavailable
	}
	return s.hostData, nil
}

// PluginHostFeeds 列出订阅展示字段（不含代理 / MCP / 同步字段 / 凭证配置等内部列）。
func (s *pluginService) PluginHostFeeds(ctx context.Context, pluginID string) ([]plugin.HostFeed, error) {
	if _, _, err := s.hostPermission(ctx, pluginID, permFeedsRead); err != nil {
		return nil, err
	}
	deps, err := s.hostDataDeps()
	if err != nil {
		return nil, err
	}
	feeds, err := deps.Feeds.List(ctx, nil)
	if err != nil {
		return nil, err
	}
	out := make([]plugin.HostFeed, 0, len(feeds))
	for _, feed := range feeds {
		out = append(out, hostFeedOut(feed))
	}
	return out, nil
}

// PluginHostFolders 列出文件夹（feeds:read）。
func (s *pluginService) PluginHostFolders(ctx context.Context, pluginID string) ([]plugin.HostFolder, error) {
	if _, _, err := s.hostPermission(ctx, pluginID, permFeedsRead); err != nil {
		return nil, err
	}
	deps, err := s.hostDataDeps()
	if err != nil {
		return nil, err
	}
	folders, err := deps.Folders.List(ctx)
	if err != nil {
		return nil, err
	}
	out := make([]plugin.HostFolder, 0, len(folders))
	for _, folder := range folders {
		item := plugin.HostFolder{ID: strconv.FormatInt(folder.ID, 10), Name: folder.Name}
		if folder.ParentID != nil {
			item.ParentID = strconv.FormatInt(*folder.ParentID, 10)
		}
		out = append(out, item)
	}
	return out, nil
}

// PluginHostFilters 列出过滤规则 / 智能文件夹（filters:read）。
func (s *pluginService) PluginHostFilters(ctx context.Context, pluginID string) ([]plugin.HostFilter, error) {
	if _, _, err := s.hostPermission(ctx, pluginID, permFiltersRead); err != nil {
		return nil, err
	}
	deps, err := s.hostDataDeps()
	if err != nil {
		return nil, err
	}
	filters, err := deps.Filters.List(ctx)
	if err != nil {
		return nil, err
	}
	out := make([]plugin.HostFilter, 0, len(filters))
	for _, filter := range filters {
		out = append(out, plugin.HostFilter{
			ID:      strconv.FormatInt(filter.ID, 10),
			Name:    filter.Name,
			Kind:    filter.Kind,
			Enabled: filter.Enabled,
		})
	}
	return out, nil
}

// PluginHostEntries 按目标查询条目并返回命中总数（entries:read，Content 需 entries:full）。
func (s *pluginService) PluginHostEntries(ctx context.Context, pluginID string, q plugin.HostEntriesQuery) (plugin.HostEntriesResponse, error) {
	_, effective, err := s.hostPermission(ctx, pluginID, permEntriesRead)
	if err != nil {
		return plugin.HostEntriesResponse{}, err
	}
	hasFull := permissionAllowed(effective, permEntriesFull)
	deps, err := s.hostDataDeps()
	if err != nil {
		return plugin.HostEntriesResponse{}, err
	}
	entries, total, err := s.loadHostEntries(ctx, deps, q, hasFull)
	if err != nil {
		return plugin.HostEntriesResponse{}, err
	}
	out, err := s.hostEntriesOut(ctx, deps, entries, hasFull)
	if err != nil {
		return plugin.HostEntriesResponse{}, err
	}
	return plugin.HostEntriesResponse{Entries: out, Total: total}, nil
}

// loadHostEntries 解析目标与筛选维度，调用 EntryService 取条目并计算与列表同口径的 Total。
func (s *pluginService) loadHostEntries(ctx context.Context, deps *PluginHostDataDeps, q plugin.HostEntriesQuery, hasFull bool) ([]model.Entry, int, error) {
	limit := q.Limit
	if limit <= 0 {
		limit = pluginHostEntriesDefaultLimit
	}
	if limit > pluginHostEntriesMaxLimit {
		limit = pluginHostEntriesMaxLimit
	}
	base, err := hostEntryQueryParams(q)
	if err != nil {
		return nil, 0, err
	}
	base.Limit = limit
	base.FullContent = hasFull && q.FullContent

	view := strings.TrimSpace(q.View)
	folderRaw := strings.TrimSpace(q.FolderID)
	filterRaw := strings.TrimSpace(q.FilterID)
	feedIDsRaw := make([]string, 0, len(q.FeedIDs))
	for _, id := range q.FeedIDs {
		if id = strings.TrimSpace(id); id != "" {
			feedIDsRaw = append(feedIDsRaw, id)
		}
	}
	entryIDsRaw := make([]string, 0, len(q.EntryIDs))
	for _, id := range q.EntryIDs {
		if id = strings.TrimSpace(id); id != "" {
			entryIDsRaw = append(entryIDsRaw, id)
		}
	}
	targetCount := 0
	if view != "" {
		targetCount++
	}
	if folderRaw != "" {
		targetCount++
	}
	if filterRaw != "" {
		targetCount++
	}
	if len(feedIDsRaw) > 0 {
		targetCount++
	}
	if q.All {
		targetCount++
	}
	if len(entryIDsRaw) > 0 {
		targetCount++
	}
	if targetCount != 1 {
		return nil, 0, fmt.Errorf("%w: view / folderId / filterId / feedIds / all / entryIds 必须且只能指定一个", ErrInvalid)
	}

	keyword := strings.TrimSpace(q.Keyword)
	sortVal := strings.TrimSpace(q.Sort)
	switch sortVal {
	case "", repository.EntryOrderIDAsc, repository.EntryOrderIDDesc:
	default:
		return nil, 0, fmt.Errorf("%w: sort 仅支持 id_asc / id_desc", ErrInvalid)
	}
	beforeIDRaw := strings.TrimSpace(q.BeforeID)
	afterIDRaw := strings.TrimSpace(q.AfterID)

	// 条目 ID 精确取：互斥所有筛选/排序维度，保持请求顺序；缺失 ID 忽略。
	if len(entryIDsRaw) > 0 {
		if keyword != "" || q.UnreadOnly != nil || q.StarredOnly ||
			strings.TrimSpace(q.Before) != "" || strings.TrimSpace(q.After) != "" ||
			beforeIDRaw != "" || afterIDRaw != "" || sortVal != "" {
			return nil, 0, fmt.Errorf("%w: entryIds 不能与 keyword / unread / starred / before / after / beforeId / afterId / sort 组合", ErrInvalid)
		}
		if len(entryIDsRaw) > pluginHostEntriesMaxLimit {
			return nil, 0, fmt.Errorf("%w: entryIds 最多 %d 个", ErrInvalid, pluginHostEntriesMaxLimit)
		}
		ids := make([]int64, 0, len(entryIDsRaw))
		for _, raw := range entryIDsRaw {
			id, err := parseHostPositiveID(raw, "entryIds")
			if err != nil {
				return nil, 0, err
			}
			ids = append(ids, id)
		}
		entries, err := deps.Entries.GetByIDs(ctx, ids)
		if err != nil {
			return nil, 0, err
		}
		return entries, len(entries), nil
	}

	// beforeId / afterId 按条目 ID 范围过滤。
	if beforeIDRaw != "" {
		id, err := parseHostPositiveID(beforeIDRaw, "beforeId")
		if err != nil {
			return nil, 0, err
		}
		base.BeforeID = &id
	}
	if afterIDRaw != "" {
		id, err := parseHostPositiveID(afterIDRaw, "afterId")
		if err != nil {
			return nil, 0, err
		}
		base.AfterID = &id
	}
	base.Order = sortVal

	switch {
	case keyword != "":
		// 关键词检索走 SearchEntries；folder / filter / 多订阅 / recommended / 条目 ID 范围 / 排序暂不支持。
		if folderRaw != "" || filterRaw != "" || len(feedIDsRaw) > 1 || view == "recommended" || sortVal != "" || beforeIDRaw != "" || afterIDRaw != "" {
			return nil, 0, fmt.Errorf("%w: 关键词检索暂不支持该范围或组合", ErrInvalid)
		}
		search := EntrySearchParams{
			Keyword:     keyword,
			Limit:       limit,
			Offset:      base.Offset,
			UnreadOnly:  base.UnreadOnly,
			StarredOnly: base.StarredOnly,
		}
		if len(feedIDsRaw) == 1 {
			fid, err := parseHostPositiveID(feedIDsRaw[0], "feedIds")
			if err != nil {
				return nil, 0, err
			}
			search.FeedID = &fid
		}
		res, err := deps.Entries.SearchEntries(ctx, search)
		if err != nil {
			return nil, 0, err
		}
		entries := make([]model.Entry, 0, len(res.Hits))
		for _, hit := range res.Hits {
			entries = append(entries, hit.Entry)
		}
		// FullContent 需要 entries:full：搜索返回的 content 会截断，且不含 readable_content，
		// 需要全文时按命中 ID 精确回查一次（保持顺序，忽略并发删除的条目）。
		if hasFull && q.FullContent && len(entries) > 0 {
			ids := make([]int64, 0, len(entries))
			for _, entry := range entries {
				ids = append(ids, entry.ID)
			}
			if fullEntries, err := deps.Entries.GetByIDs(ctx, ids); err == nil {
				entries = fullEntries
			}
		}
		return entries, res.Total, nil
	case view != "":
		if !plugin.IsHostViewKey(view) {
			return nil, 0, fmt.Errorf("%w: 未知内容视图 %q", ErrInvalid, view)
		}
		if view == "recommended" {
			if deps.Recommend == nil {
				return nil, 0, ErrPluginHostDataRecommendUnavailable
			}
			result, err := deps.Recommend.ListRecommended(ctx, limit, base.Offset, RecommendQuery{})
			if err != nil {
				return nil, 0, err
			}
			var entries []model.Entry
			if result != nil {
				entries = result.Entries
			}
			return entries, 0, nil
		}
		contentType := view
		params := base
		params.ContentType = &contentType
		entries, err := deps.Entries.List(ctx, params)
		if err != nil {
			return nil, 0, err
		}
		total, err := deps.Entries.Count(ctx, params)
		if err != nil {
			return nil, 0, err
		}
		return entries, total, nil
	case folderRaw != "":
		folderID, err := parseHostPositiveID(folderRaw, "folderId")
		if err != nil {
			return nil, 0, err
		}
		if _, err := deps.Folders.GetByID(ctx, folderID); err != nil {
			return nil, 0, mapHostLookupError(err)
		}
		params := base
		params.FolderID = &folderID
		entries, err := deps.Entries.List(ctx, params)
		if err != nil {
			return nil, 0, err
		}
		total, err := deps.Entries.Count(ctx, params)
		if err != nil {
			return nil, 0, err
		}
		return entries, total, nil
	case filterRaw != "":
		filterID, err := parseHostPositiveID(filterRaw, "filterId")
		if err != nil {
			return nil, 0, err
		}
		filter, err := deps.Filters.GetByID(ctx, filterID)
		if err != nil {
			return nil, 0, mapHostLookupError(err)
		}
		if filter.Kind != model.FilterKindView {
			return nil, 0, ErrNotFound
		}
		params := base
		viewID := filterID
		params.ViewID = &viewID
		entries, err := deps.Entries.List(ctx, params)
		if err != nil {
			return nil, 0, err
		}
		total, err := deps.Entries.Count(ctx, params)
		if err != nil {
			return nil, 0, err
		}
		return entries, total, nil
	case q.All:
		params := base
		entries, err := deps.Entries.List(ctx, params)
		if err != nil {
			return nil, 0, err
		}
		total, err := deps.Entries.Count(ctx, params)
		if err != nil {
			return nil, 0, err
		}
		return entries, total, nil
	case len(feedIDsRaw) > 0:
		feedIDs, err := normalizeHostFeedIDs(feedIDsRaw)
		if err != nil {
			return nil, 0, err
		}
		entries, err := listHostFeedEntries(ctx, deps, feedIDs, base)
		if err != nil {
			return nil, 0, err
		}
		if len(feedIDs) == 1 {
			params := base
			params.FeedID = &feedIDs[0]
			total, err := deps.Entries.Count(ctx, params)
			if err != nil {
				return nil, 0, err
			}
			return entries, total, nil
		}
		// 多订阅合并无法用单条 COUNT 表达，Total 保持 0（调用方按 hasMore 判断）。
		return entries, 0, nil
	}
	return nil, 0, fmt.Errorf("%w: 缺少查询目标", ErrInvalid)
}

// PluginHostStats 返回未读 / 星标统计（entries:read）：
// feedUnread 只含未读数 >0 的订阅；folderUnread 递归合计整棵子树（未出现的文件夹视为 0）；
// Starred 为全部内容类型的星标数。
func (s *pluginService) PluginHostStats(ctx context.Context, pluginID string) (plugin.HostStats, error) {
	if _, _, err := s.hostPermission(ctx, pluginID, permEntriesRead); err != nil {
		return plugin.HostStats{}, err
	}
	deps, err := s.hostDataDeps()
	if err != nil {
		return plugin.HostStats{}, err
	}
	counts, err := deps.Entries.GetUnreadCounts(ctx)
	if err != nil {
		return plugin.HostStats{}, err
	}
	folders, err := deps.Folders.List(ctx)
	if err != nil {
		return plugin.HostStats{}, err
	}
	feeds, err := deps.Feeds.List(ctx, nil)
	if err != nil {
		return plugin.HostStats{}, err
	}
	starred, err := deps.Entries.GetStarredCount(ctx, "")
	if err != nil {
		return plugin.HostStats{}, err
	}

	stats := plugin.HostStats{
		FeedUnread:   make(map[string]int),
		FolderUnread: make(map[string]int),
		Starred:      starred,
	}
	for feedID, count := range counts {
		if count > 0 {
			stats.TotalUnread += count
			stats.FeedUnread[strconv.FormatInt(feedID, 10)] = count
		}
	}

	parentByID := make(map[int64]*int64, len(folders))
	for _, folder := range folders {
		parentByID[folder.ID] = folder.ParentID
	}
	direct := make(map[int64]int)
	for _, feed := range feeds {
		if feed.FolderID == nil {
			continue
		}
		if n := counts[feed.ID]; n > 0 {
			direct[*feed.FolderID] += n
		}
	}
	for _, folder := range folders {
		total := 0
		cur := folder.ID
		visited := make(map[int64]bool)
		for !visited[cur] {
			visited[cur] = true
			total += direct[cur]
			parent, ok := parentByID[cur]
			if !ok || parent == nil {
				break
			}
			cur = *parent
		}
		if total > 0 {
			stats.FolderUnread[strconv.FormatInt(folder.ID, 10)] = total
		}
	}
	return stats, nil
}

// PluginHostEntryIDs 按已读 / 星标状态取条目 ID 列表（entries:read），按条目 ID 升序。
// 默认口径与列表一致：排除被规则静音 / 折叠的条目；未传 unread/starred 时返回全部（仍排除 muted/folded）。
func (s *pluginService) PluginHostEntryIDs(ctx context.Context, pluginID string, q plugin.HostEntryIDsQuery) ([]string, error) {
	if _, _, err := s.hostPermission(ctx, pluginID, permEntriesRead); err != nil {
		return nil, err
	}
	deps, err := s.hostDataDeps()
	if err != nil {
		return nil, err
	}
	params := EntryListParams{StarredOnly: q.StarredOnly}
	if q.UnreadOnly != nil {
		if *q.UnreadOnly {
			params.UnreadOnly = true
		} else {
			params.ReadOnly = true
		}
	}
	ids, err := deps.Entries.ListIDs(ctx, params)
	if err != nil {
		return nil, err
	}
	out := make([]string, 0, len(ids))
	for _, id := range ids {
		out = append(out, strconv.FormatInt(id, 10))
	}
	return out, nil
}

// hostEntryQueryParams 把插件查询的组合筛选维度映射到 EntryListParams；时间用 RFC3339 解析。
func hostEntryQueryParams(q plugin.HostEntriesQuery) (EntryListParams, error) {
	params := EntryListParams{Offset: q.Offset}
	if q.UnreadOnly != nil {
		if *q.UnreadOnly {
			params.UnreadOnly = true
		} else {
			params.ReadOnly = true
		}
	}
	params.StarredOnly = q.StarredOnly
	if v := strings.TrimSpace(q.Before); v != "" {
		t, err := time.Parse(time.RFC3339, v)
		if err != nil {
			return EntryListParams{}, fmt.Errorf("%w: before 时间非法", ErrInvalid)
		}
		params.PublishedBefore = &t
	}
	if v := strings.TrimSpace(q.After); v != "" {
		t, err := time.Parse(time.RFC3339, v)
		if err != nil {
			return EntryListParams{}, fmt.Errorf("%w: after 时间非法", ErrInvalid)
		}
		params.PublishedAfter = &t
	}
	return params, nil
}

func (s *pluginService) hostEntriesOut(ctx context.Context, deps *PluginHostDataDeps, entries []model.Entry, hasFull bool) ([]plugin.HostEntry, error) {
	feedIDSet := make(map[int64]struct{})
	for _, entry := range entries {
		if entry.FeedID > 0 {
			feedIDSet[entry.FeedID] = struct{}{}
		}
	}
	titles := make(map[int64]string, len(feedIDSet))
	if len(feedIDSet) > 0 {
		ids := make([]int64, 0, len(feedIDSet))
		for id := range feedIDSet {
			ids = append(ids, id)
		}
		// 取订阅标题即可；个别订阅删除不应让整个列表失败。
		if feeds, err := deps.Feeds.GetByIDs(ctx, ids); err == nil {
			for _, feed := range feeds {
				titles[feed.ID] = feed.Title
			}
		}
	}
	out := make([]plugin.HostEntry, 0, len(entries))
	for _, entry := range entries {
		item := plugin.HostEntry{
			ID:            strconv.FormatInt(entry.ID, 10),
			FeedID:        strconv.FormatInt(entry.FeedID, 10),
			FeedTitle:     titles[entry.FeedID],
			Title:         derefString(entry.Title),
			URL:           derefString(entry.URL),
			Author:        derefString(entry.Author),
			Summary:       plainHostSummary(entry.ReadableContent, entry.Content),
			Read:          entry.Read,
			Starred:       entry.Starred,
			ThumbnailURL:  derefString(entry.ThumbnailURL),
			EnclosureURL:  derefString(entry.EnclosureURL),
			EnclosureType: derefString(entry.EnclosureType),
		}
		if entry.PublishedAt != nil {
			item.PublishedAt = entry.PublishedAt.UTC().Format(time.RFC3339)
		}
		if !entry.CreatedAt.IsZero() {
			item.CreatedAt = entry.CreatedAt.UTC().Format(time.RFC3339)
		}
		if !entry.UpdatedAt.IsZero() {
			item.UpdatedAt = entry.UpdatedAt.UTC().Format(time.RFC3339)
		}
		if hasFull {
			item.Content = hostEntryContent(entry.ReadableContent, entry.Content)
		}
		out = append(out, item)
	}
	return out, nil
}

func parseHostPositiveID(raw, field string) (int64, error) {
	id, err := strconv.ParseInt(strings.TrimSpace(raw), 10, 64)
	if err != nil || id <= 0 {
		return 0, fmt.Errorf("%w: %s 非法", ErrInvalid, field)
	}
	return id, nil
}

func normalizeHostFeedIDs(raw []string) ([]int64, error) {
	seen := make(map[int64]struct{}, len(raw))
	out := make([]int64, 0, len(raw))
	for _, item := range raw {
		id, err := parseHostPositiveID(item, "feedIds")
		if err != nil {
			return nil, err
		}
		if _, ok := seen[id]; ok {
			continue
		}
		seen[id] = struct{}{}
		out = append(out, id)
	}
	if len(out) == 0 {
		return nil, fmt.Errorf("%w: feedIds 不能为空", ErrInvalid)
	}
	if len(out) > pluginHostFeedsMaxCount {
		return nil, fmt.Errorf("%w: feedIds 超过 %d 个订阅", ErrInvalid, pluginHostFeedsMaxCount)
	}
	return out, nil
}

// listHostFeedEntries 与旧只读分享 / 列表同口径：逐订阅取→按条目 ID 去重→发布时间倒序（同刻 ID 倒序，nil 最后）→截断。
func listHostFeedEntries(ctx context.Context, deps *PluginHostDataDeps, feedIDs []int64, base EntryListParams) ([]model.Entry, error) {
	seen := make(map[int64]struct{})
	merged := make([]model.Entry, 0)
	for _, id := range feedIDs {
		params := base
		params.FeedID = &id
		list, err := deps.Entries.List(ctx, params)
		if errors.Is(err, ErrNotFound) || errors.Is(err, sql.ErrNoRows) {
			continue
		}
		if err != nil {
			return nil, err
		}
		for _, entry := range list {
			if _, ok := seen[entry.ID]; ok {
				continue
			}
			seen[entry.ID] = struct{}{}
			merged = append(merged, entry)
		}
	}
	sort.SliceStable(merged, func(i, j int) bool {
		pi, pj := merged[i].PublishedAt, merged[j].PublishedAt
		switch {
		case pi == nil && pj == nil:
			return merged[i].ID > merged[j].ID
		case pi == nil:
			return false
		case pj == nil:
			return true
		case !pi.Equal(*pj):
			return pi.After(*pj)
		default:
			return merged[i].ID > merged[j].ID
		}
	})
	if base.Limit > 0 && len(merged) > base.Limit {
		merged = merged[:base.Limit]
	}
	return merged, nil
}

func mapHostLookupError(err error) error {
	if errors.Is(err, repository.ErrNotFound) || errors.Is(err, sql.ErrNoRows) {
		return ErrNotFound
	}
	return err
}

func derefString(p *string) string {
	if p == nil {
		return ""
	}
	return *p
}

func hostEntryContent(readable, content *string) string {
	if readable != nil && strings.TrimSpace(*readable) != "" {
		return *readable
	}
	return derefString(content)
}

func plainHostSummary(readable, content *string) string {
	src := ""
	if readable != nil && strings.TrimSpace(*readable) != "" {
		src = *readable
	} else if content != nil {
		src = *content
	}
	plain := textutil.PlainText(src)
	runes := []rune(plain)
	if len(runes) > pluginHostSummaryMaxRunes {
		plain = string(runes[:pluginHostSummaryMaxRunes]) + "…"
	}
	return plain
}

// hostSemanticHits 把语义命中转成插件宿主数据的 HostSemanticHit 列表（含订阅标题，不带全文）。
func (s *pluginService) hostSemanticHits(ctx context.Context, deps *PluginHostDataDeps, hits []SemanticSearchHit) []plugin.HostSemanticHit {
	out := make([]plugin.HostSemanticHit, 0, len(hits))
	if len(hits) == 0 {
		return out
	}
	feedIDs := make([]int64, 0, len(hits))
	seen := make(map[int64]struct{}, len(hits))
	for _, hit := range hits {
		if _, ok := seen[hit.Entry.FeedID]; !ok {
			seen[hit.Entry.FeedID] = struct{}{}
			feedIDs = append(feedIDs, hit.Entry.FeedID)
		}
	}
	titles := make(map[int64]string, len(feedIDs))
	if feeds, err := deps.Feeds.GetByIDs(ctx, feedIDs); err == nil {
		for _, feed := range feeds {
			titles[feed.ID] = feed.Title
		}
	}
	for _, hit := range hits {
		entry := hit.Entry
		item := plugin.HostEntry{
			ID:           strconv.FormatInt(entry.ID, 10),
			FeedID:       strconv.FormatInt(entry.FeedID, 10),
			FeedTitle:    titles[entry.FeedID],
			Title:        derefString(entry.Title),
			URL:          derefString(entry.URL),
			Author:       derefString(entry.Author),
			Summary:      plainHostSummary(entry.ReadableContent, entry.Content),
			Read:         entry.Read,
			Starred:      entry.Starred,
			ThumbnailURL: derefString(entry.ThumbnailURL),
		}
		if entry.PublishedAt != nil {
			item.PublishedAt = entry.PublishedAt.UTC().Format(time.RFC3339)
		}
		if !entry.CreatedAt.IsZero() {
			item.CreatedAt = entry.CreatedAt.UTC().Format(time.RFC3339)
		}
		if !entry.UpdatedAt.IsZero() {
			item.UpdatedAt = entry.UpdatedAt.UTC().Format(time.RFC3339)
		}
		out = append(out, plugin.HostSemanticHit{Entry: item, Similarity: math.Round(hit.Score*1000) / 1000})
	}
	return out
}

// PluginHostSemanticSearch 语义搜索宿主条目（entries:read）。
// 语义索引未配置 / 不可用时回退关键词（deps.Entries.Search），响应里 Fallback=true + FallbackReason。
func (s *pluginService) PluginHostSemanticSearch(ctx context.Context, pluginID string, q plugin.HostSemanticSearchQuery) (plugin.HostSemanticSearchResponse, error) {
	if _, _, err := s.hostPermission(ctx, pluginID, permEntriesRead); err != nil {
		return plugin.HostSemanticSearchResponse{}, err
	}
	deps, err := s.hostDataDeps()
	if err != nil {
		return plugin.HostSemanticSearchResponse{}, err
	}
	query := strings.TrimSpace(q.Query)
	if query == "" {
		return plugin.HostSemanticSearchResponse{}, fmt.Errorf("%w: query 不能为空", ErrInvalid)
	}
	limit := q.Limit
	if limit <= 0 {
		limit = 20
	}
	if limit > pluginHostEntriesMaxLimit {
		limit = pluginHostEntriesMaxLimit
	}
	offset := q.Offset
	if offset < 0 {
		offset = 0
	}
	var feedID *int64
	if raw := strings.TrimSpace(q.FeedID); raw != "" {
		parsed, err := parseHostPositiveID(raw, "feedId")
		if err != nil {
			return plugin.HostSemanticSearchResponse{}, err
		}
		feedID = &parsed
	}

	fallbackReason := ""
	if deps.Embedding != nil {
		result, searchErr := deps.Embedding.Search(ctx, SemanticSearchParams{
			Query:       query,
			Limit:       limit,
			Offset:      offset,
			FeedID:      feedID,
			UnreadOnly:  q.UnreadOnly,
			StarredOnly: q.StarredOnly,
		})
		if searchErr == nil {
			return plugin.HostSemanticSearchResponse{
				Query: query,
				Mode:  "semantic",
				Total: result.Total,
				Hits:  s.hostSemanticHits(ctx, deps, result.Hits),
			}, nil
		}
		fallbackReason = EmbeddingErrorReason(searchErr)
		if fallbackReason == "" {
			fallbackReason = "unavailable"
		}
	} else {
		fallbackReason = "not_configured"
	}

	// 回退关键词：用 EntryService.Search（与阅读器搜索同口径），再按 feedId / 已读星标过滤。
	entries, err := deps.Entries.Search(ctx, query, limit+offset+20)
	if err != nil {
		return plugin.HostSemanticSearchResponse{}, err
	}
	filtered := make([]SemanticSearchHit, 0, len(entries))
	for _, entry := range entries {
		if entry.Muted {
			continue
		}
		if feedID != nil && entry.FeedID != *feedID {
			continue
		}
		if q.UnreadOnly && entry.Read {
			continue
		}
		if q.StarredOnly && !entry.Starred {
			continue
		}
		filtered = append(filtered, SemanticSearchHit{Entry: entry})
	}
	total := len(filtered)
	if offset >= total {
		filtered = nil
	} else {
		end := min(offset+limit, total)
		filtered = filtered[offset:end]
	}
	return plugin.HostSemanticSearchResponse{
		Query:          query,
		Mode:           "keyword",
		Fallback:       "keyword",
		FallbackReason: fallbackReason,
		Total:          total,
		Hits:           s.hostSemanticHits(ctx, deps, filtered),
	}, nil
}

// PluginHostEmbeddingStatus 语义检索索引状态（entries:read；只读，不暴露 rebuild/backfill 写操作）。
func (s *pluginService) PluginHostEmbeddingStatus(ctx context.Context, pluginID string) (plugin.HostEmbeddingStatus, error) {
	if _, _, err := s.hostPermission(ctx, pluginID, permEntriesRead); err != nil {
		return plugin.HostEmbeddingStatus{}, err
	}
	deps, err := s.hostDataDeps()
	if err != nil {
		return plugin.HostEmbeddingStatus{}, err
	}
	if deps.Embedding == nil {
		return plugin.HostEmbeddingStatus{
			Configured: false,
			Ready:      false,
			Reason:     "not_configured",
			Message:    "语义检索服务未启用",
		}, nil
	}
	st := deps.Embedding.Status(ctx)
	return plugin.HostEmbeddingStatus{
		Configured:   st.Configured,
		Ready:        st.Ready,
		Source:       st.Source,
		ProviderName: st.ProviderName,
		Model:        st.Model,
		Dim:          st.Dim,
		Embedded:     st.Embedded,
		Failed:       st.Failed,
		Pending:      st.Pending,
		LimitReached: st.LimitReached,
		NeedsRebuild: st.NeedsRebuild,
		Running:      st.Running,
		ScopeDays:    st.ScopeDays,
		MaxEntries:   st.MaxEntries,
		Reason:       st.Reason,
		Message:      st.Message,
	}, nil
}

// PluginHostSimilar 找与某条相似的条目（entries:read；语义检索不可用返回 ErrPluginHostDataSemanticUnavailable）。
func (s *pluginService) PluginHostSimilar(ctx context.Context, pluginID string, q plugin.HostSimilarQuery) (plugin.HostSimilarResponse, error) {
	if _, _, err := s.hostPermission(ctx, pluginID, permEntriesRead); err != nil {
		return plugin.HostSimilarResponse{}, err
	}
	deps, err := s.hostDataDeps()
	if err != nil {
		return plugin.HostSimilarResponse{}, err
	}
	entryID, err := parseHostPositiveID(q.EntryID, "entryId")
	if err != nil {
		return plugin.HostSimilarResponse{}, err
	}
	if deps.Embedding == nil {
		return plugin.HostSimilarResponse{}, fmt.Errorf("%w：语义检索服务未启用", ErrPluginHostDataSemanticUnavailable)
	}
	limit := q.Limit
	if limit <= 0 {
		limit = 10
	}
	if limit > 50 {
		limit = 50
	}
	result, err := deps.Embedding.Similar(ctx, entryID, limit)
	if err != nil {
		return plugin.HostSimilarResponse{}, fmt.Errorf("%w：%s", ErrPluginHostDataSemanticUnavailable, err.Error())
	}
	return plugin.HostSimilarResponse{
		EntryID: strconv.FormatInt(entryID, 10),
		Hits:    s.hostSemanticHits(ctx, deps, result.Hits),
	}, nil
}

// PluginHostTags 列出 Jev 受控标签库（entries:read）。
func (s *pluginService) PluginHostTags(ctx context.Context, pluginID string, includeCandidates bool) ([]plugin.HostTag, error) {
	if _, _, err := s.hostPermission(ctx, pluginID, permEntriesRead); err != nil {
		return nil, err
	}
	deps, err := s.hostDataDeps()
	if err != nil {
		return nil, err
	}
	if deps.Tags == nil {
		return []plugin.HostTag{}, nil
	}
	tags, err := deps.Tags.ListTags(ctx, includeCandidates)
	if err != nil {
		return nil, err
	}
	out := make([]plugin.HostTag, 0, len(tags))
	for _, tag := range tags {
		out = append(out, hostTagFromRepo(tag))
	}
	return out, nil
}

// PluginHostEntryTags 读取条目标签（entries:read）。
func (s *pluginService) PluginHostEntryTags(ctx context.Context, pluginID, entryID string) ([]plugin.HostEntryTag, error) {
	if _, _, err := s.hostPermission(ctx, pluginID, permEntriesRead); err != nil {
		return nil, err
	}
	deps, err := s.hostDataDeps()
	if err != nil {
		return nil, err
	}
	id, err := parseHostID(entryID)
	if err != nil {
		return nil, err
	}
	if deps.Tags == nil {
		return []plugin.HostEntryTag{}, nil
	}
	grouped, err := deps.Tags.ListEntryTags(ctx, []int64{id})
	if err != nil {
		return nil, err
	}
	items := grouped[id]
	out := make([]plugin.HostEntryTag, 0, len(items))
	for _, item := range items {
		out = append(out, plugin.HostEntryTag{
			Tag:        hostTagFromRepo(item.Tag),
			Source:     item.Source,
			Confidence: math.Round(item.Confidence*1000) / 1000,
		})
	}
	return out, nil
}

func hostTagFromRepo(tag repository.Tag) plugin.HostTag {
	aliases := tag.Aliases
	if aliases == nil {
		aliases = []string{}
	}
	out := plugin.HostTag{
		ID:          strconv.FormatInt(tag.ID, 10),
		Name:        tag.Name,
		Slug:        tag.Slug,
		Type:        tag.Type,
		Aliases:     aliases,
		Description: tag.Description,
		RefCount:    tag.RefCount,
		Status:      tag.Status,
		Preference:  tag.Preference,
	}
	if tag.MergedInto != nil {
		out.MergedInto = strconv.FormatInt(*tag.MergedInto, 10)
	}
	if !tag.FirstSeenAt.IsZero() {
		out.FirstSeenAt = tag.FirstSeenAt.UTC().Format(time.RFC3339)
	}
	if !tag.CreatedAt.IsZero() {
		out.CreatedAt = tag.CreatedAt.UTC().Format(time.RFC3339)
	}
	if !tag.UpdatedAt.IsZero() {
		out.UpdatedAt = tag.UpdatedAt.UTC().Format(time.RFC3339)
	}
	return out
}

// PluginHostRecommendPreferences 读取推荐设置快照（entries:read；只读）。
func (s *pluginService) PluginHostRecommendPreferences(ctx context.Context, pluginID string) (plugin.HostRecommendPreferences, error) {
	if _, _, err := s.hostPermission(ctx, pluginID, permEntriesRead); err != nil {
		return plugin.HostRecommendPreferences{}, err
	}
	deps, err := s.hostDataDeps()
	if err != nil {
		return plugin.HostRecommendPreferences{}, err
	}
	prefs := &RecommendPreferences{
		TopicLevels:         map[string]string{},
		FeedLevels:          map[string]string{},
		DailySourceCap:      recommendDefaultDailySource,
		ExplorationEnabled:  true,
		NewSourceEnabled:    true,
		RevisitEnabled:      true,
		SessionStableMinute: recommendSessionStableMinutes,
	}
	if deps.Settings != nil {
		loaded, loadErr := deps.Settings.GetRecommendPreferences(ctx)
		if loadErr != nil {
			return plugin.HostRecommendPreferences{}, loadErr
		}
		if loaded != nil {
			prefs = loaded
		}
	}
	topicLevels := prefs.TopicLevels
	if topicLevels == nil {
		topicLevels = map[string]string{}
	}
	feedLevels := prefs.FeedLevels
	if feedLevels == nil {
		feedLevels = map[string]string{}
	}
	return plugin.HostRecommendPreferences{
		TopicLevels:         topicLevels,
		FeedLevels:          feedLevels,
		DailySourceCap:      prefs.DailySourceCap,
		ExplorationEnabled:  prefs.ExplorationEnabled,
		NewSourceEnabled:    prefs.NewSourceEnabled,
		RevisitEnabled:      prefs.RevisitEnabled,
		SessionStableMinute: prefs.SessionStableMinute,
	}, nil
}
