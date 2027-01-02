package service

import (
	"context"
	"fmt"
	"strconv"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
)

// 通用宿主写 API（插件 token 域）：
//
//	POST   /api/plugins/:id/host/entries/:id/read     entries:write
//	POST   /api/plugins/:id/host/entries/:id/starred  entries:write
//	POST   /api/plugins/:id/host/feeds                 feeds:write
//	PUT    /api/plugins/:id/host/feeds/:id            feeds:write
//	POST   /api/plugins/:id/host/feeds/:id/move       feeds:write
//	DELETE /api/plugins/:id/host/feeds/:id            feeds:write
//	POST   /api/plugins/:id/host/folders               folders:write
//	PUT    /api/plugins/:id/host/folders/:id           folders:write
//	POST   /api/plugins/:id/host/folders/:id/move     folders:write
//	DELETE /api/plugins/:id/host/folders/:id          folders:write
//	POST   /api/plugins/:id/host/filters               filters:write
//	PUT    /api/plugins/:id/host/filters/:id          filters:write
//	POST   /api/plugins/:id/host/filters/:id/toggle   filters:write
//	DELETE /api/plugins/:id/host/filters/:id          filters:write
//
// 只复用现有业务服务的方法，不复制业务逻辑；权限门禁（存在 + 已启用 + 对应权限已授予）
// 走与只读数据 API 同一套 hostPermission。

// PluginHostWriteDeps 宿主写 API 依赖（都是现成业务服务/仓储的窄接口集合）。
// 未注入的部署调用写接口回 ErrPluginHostWriteUnavailable，不静默成功。
type PluginHostWriteDeps struct {
	Entries EntryService
	Feeds   FeedService
	Folders FolderService
	// FolderRepo 仅用于移动文件夹时取当前名称（FolderService 未暴露单读）。
	FolderRepo repository.FolderRepository
	Filters    FilterService
	// Signals 推荐信号写入（迁移 95）：曝光与停留时长；nil = 该部署未接（返回不可用）。
	Signals RecommendationSignalService
}

// WithPluginHostWrite 挂上宿主写 API 的依赖。
func WithPluginHostWrite(deps PluginHostWriteDeps) PluginServiceOption {
	return func(s *pluginService) {
		s.hostWrite = &deps
	}
}

func (s *pluginService) hostWriteDeps() (*PluginHostWriteDeps, error) {
	if s.hostWrite == nil || s.hostWrite.Entries == nil || s.hostWrite.Feeds == nil ||
		s.hostWrite.Folders == nil || s.hostWrite.Filters == nil {
		return nil, ErrPluginHostWriteUnavailable
	}
	return s.hostWrite, nil
}

// parseHostID 解析字符串化的宿主实体 id；空 / 非法 → ErrInvalid。
func parseHostID(raw string) (int64, error) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return 0, ErrInvalid
	}
	id, err := strconv.ParseInt(raw, 10, 64)
	if err != nil {
		return 0, ErrInvalid
	}
	return id, nil
}

// ---------------------------------------------------------------------------
// 条目状态（entries:write）
// ---------------------------------------------------------------------------

// PluginHostEntrySetRead 标记条目已读（read=true）/ 未读（read=false）。
func (s *pluginService) PluginHostEntrySetRead(ctx context.Context, pluginID, entryID string, read bool) error {
	if _, _, err := s.hostPermission(ctx, pluginID, permEntriesWrite); err != nil {
		return err
	}
	deps, err := s.hostWriteDeps()
	if err != nil {
		return err
	}
	id, err := parseHostID(entryID)
	if err != nil {
		return err
	}
	return deps.Entries.MarkAsRead(ctx, id, read)
}

// PluginHostEntrySetStarred 标记条目星标（starred=true）/ 取消星标（starred=false）。
func (s *pluginService) PluginHostEntrySetStarred(ctx context.Context, pluginID, entryID string, starred bool) error {
	if _, _, err := s.hostPermission(ctx, pluginID, permEntriesWrite); err != nil {
		return err
	}
	deps, err := s.hostWriteDeps()
	if err != nil {
		return err
	}
	id, err := parseHostID(entryID)
	if err != nil {
		return err
	}
	return deps.Entries.MarkAsStarred(ctx, id, starred)
}

// PluginHostUpdateEntriesState 批量修改条目已读 / 星标状态（entries:write）。
// ids 去重后 1..500 个正整数；read / starred 至少一个非空；缺失 ID 忽略且计入 Updated（= 去重后数量）。
func (s *pluginService) PluginHostUpdateEntriesState(ctx context.Context, pluginID string, in plugin.HostEntryStateUpdate) (plugin.HostEntryStateResult, error) {
	if _, _, err := s.hostPermission(ctx, pluginID, permEntriesWrite); err != nil {
		return plugin.HostEntryStateResult{}, err
	}
	deps, err := s.hostWriteDeps()
	if err != nil {
		return plugin.HostEntryStateResult{}, err
	}
	if in.Read == nil && in.Starred == nil {
		return plugin.HostEntryStateResult{}, fmt.Errorf("%w: read / starred 至少提供一个", ErrInvalid)
	}
	if len(in.IDs) == 0 {
		return plugin.HostEntryStateResult{}, fmt.Errorf("%w: ids 不能为空", ErrInvalid)
	}
	seen := make(map[int64]struct{}, len(in.IDs))
	ids := make([]int64, 0, len(in.IDs))
	for _, raw := range in.IDs {
		id, err := parseHostID(raw)
		if err != nil || id <= 0 {
			return plugin.HostEntryStateResult{}, fmt.Errorf("%w: ids 含非法条目 id", ErrInvalid)
		}
		if _, ok := seen[id]; ok {
			continue
		}
		seen[id] = struct{}{}
		ids = append(ids, id)
	}
	if len(ids) > 500 {
		return plugin.HostEntryStateResult{}, fmt.Errorf("%w: ids 最多 500 个", ErrInvalid)
	}
	if in.Read != nil {
		if err := deps.Entries.MarkManyAsRead(ctx, ids, *in.Read); err != nil {
			return plugin.HostEntryStateResult{}, err
		}
	}
	if in.Starred != nil {
		if err := deps.Entries.MarkManyAsStarred(ctx, ids, *in.Starred); err != nil {
			return plugin.HostEntryStateResult{}, err
		}
	}
	return plugin.HostEntryStateResult{Updated: len(ids)}, nil
}

// PluginHostMarkAllRead 按范围把未读标为已读（entries:write）。
// feedId / folderId 不能同时给；均为空 = 全部订阅；before 为可选 RFC3339 时间上界。
// 复用 MarkAllAsReadScoped（默认排除 muted/folded，与列表同口径），outbox 正常入队。
func (s *pluginService) PluginHostMarkAllRead(ctx context.Context, pluginID string, in plugin.HostMarkAllReadRequest) error {
	if _, _, err := s.hostPermission(ctx, pluginID, permEntriesWrite); err != nil {
		return err
	}
	deps, err := s.hostWriteDeps()
	if err != nil {
		return err
	}
	feedRaw := strings.TrimSpace(in.FeedID)
	folderRaw := strings.TrimSpace(in.FolderID)
	if feedRaw != "" && folderRaw != "" {
		return fmt.Errorf("%w: feedId 与 folderId 不能同时指定", ErrInvalid)
	}
	params := EntryListParams{}
	if feedRaw != "" {
		id, err := parseHostID(feedRaw)
		if err != nil || id <= 0 {
			return fmt.Errorf("%w: feedId 非法", ErrInvalid)
		}
		params.FeedID = &id
	}
	if folderRaw != "" {
		id, err := parseHostID(folderRaw)
		if err != nil || id <= 0 {
			return fmt.Errorf("%w: folderId 非法", ErrInvalid)
		}
		params.FolderID = &id
	}
	if beforeRaw := strings.TrimSpace(in.Before); beforeRaw != "" {
		t, err := time.Parse(time.RFC3339, beforeRaw)
		if err != nil {
			return fmt.Errorf("%w: before 时间非法", ErrInvalid)
		}
		params.PublishedBefore = &t
	}
	return deps.Entries.MarkAllAsReadScoped(ctx, params)
}

// ---------------------------------------------------------------------------
// 订阅（feeds:write）
// ---------------------------------------------------------------------------

// PluginHostCreateFeed 新建订阅，返回创建后的展示字段。
func (s *pluginService) PluginHostCreateFeed(ctx context.Context, pluginID string, in plugin.HostFeedInput) (plugin.HostFeed, error) {
	if _, _, err := s.hostPermission(ctx, pluginID, permFeedsWrite); err != nil {
		return plugin.HostFeed{}, err
	}
	deps, err := s.hostWriteDeps()
	if err != nil {
		return plugin.HostFeed{}, err
	}
	feedURL := strings.TrimSpace(in.URL)
	if feedURL == "" {
		return plugin.HostFeed{}, ErrInvalid
	}
	var folderID *int64
	if v := strings.TrimSpace(in.FolderID); v != "" {
		id, err := parseHostID(v)
		if err != nil {
			return plugin.HostFeed{}, err
		}
		folderID = &id
	}
	feed, err := deps.Feeds.Add(ctx, feedURL, folderID, strings.TrimSpace(in.Title), strings.TrimSpace(in.FeedType))
	if err != nil {
		return plugin.HostFeed{}, err
	}
	return hostFeedOut(feed), nil
}

// PluginHostUpdateFeed 修改订阅；nil 字段不修改。
func (s *pluginService) PluginHostUpdateFeed(ctx context.Context, pluginID, id string, in plugin.HostFeedUpdate) error {
	if _, _, err := s.hostPermission(ctx, pluginID, permFeedsWrite); err != nil {
		return err
	}
	deps, err := s.hostWriteDeps()
	if err != nil {
		return err
	}
	feedID, err := parseHostID(id)
	if err != nil {
		return err
	}
	input := FeedUpdateInput{ID: feedID}
	if in.Title != nil {
		input.Title = strings.TrimSpace(*in.Title)
	}
	if in.FolderID != nil {
		fid, err := parseHostID(*in.FolderID)
		if err != nil {
			return err
		}
		input.FolderID = &fid
	}
	if in.URL != nil {
		url := strings.TrimSpace(*in.URL)
		input.URL = &url
	}
	_, err = deps.Feeds.UpdateFeed(ctx, input)
	return err
}

// PluginHostMoveFeed 移动订阅到指定文件夹；folderID 空 = 根目录。
func (s *pluginService) PluginHostMoveFeed(ctx context.Context, pluginID, id, folderID string) error {
	if _, _, err := s.hostPermission(ctx, pluginID, permFeedsWrite); err != nil {
		return err
	}
	deps, err := s.hostWriteDeps()
	if err != nil {
		return err
	}
	feedID, err := parseHostID(id)
	if err != nil {
		return err
	}
	var target *int64
	if v := strings.TrimSpace(folderID); v != "" {
		id, err := parseHostID(v)
		if err != nil {
			return err
		}
		target = &id
	}
	_, err = deps.Feeds.MoveToFolder(ctx, feedID, target)
	return err
}

// PluginHostDeleteFeed 删除订阅。
func (s *pluginService) PluginHostDeleteFeed(ctx context.Context, pluginID, id string) error {
	if _, _, err := s.hostPermission(ctx, pluginID, permFeedsWrite); err != nil {
		return err
	}
	deps, err := s.hostWriteDeps()
	if err != nil {
		return err
	}
	feedID, err := parseHostID(id)
	if err != nil {
		return err
	}
	return deps.Feeds.Delete(ctx, feedID)
}

// ---------------------------------------------------------------------------
// 文件夹（folders:write）
// ---------------------------------------------------------------------------

// PluginHostCreateFolder 新建文件夹，返回创建后的展示字段。
func (s *pluginService) PluginHostCreateFolder(ctx context.Context, pluginID string, in plugin.HostFolderInput) (plugin.HostFolder, error) {
	if _, _, err := s.hostPermission(ctx, pluginID, permFoldersWrite); err != nil {
		return plugin.HostFolder{}, err
	}
	deps, err := s.hostWriteDeps()
	if err != nil {
		return plugin.HostFolder{}, err
	}
	name := strings.TrimSpace(in.Name)
	if name == "" {
		return plugin.HostFolder{}, ErrInvalid
	}
	var parentID *int64
	if v := strings.TrimSpace(in.ParentID); v != "" {
		id, err := parseHostID(v)
		if err != nil {
			return plugin.HostFolder{}, err
		}
		parentID = &id
	}
	folder, err := deps.Folders.Create(ctx, name, parentID, "")
	if err != nil {
		return plugin.HostFolder{}, err
	}
	return hostFolderOut(folder), nil
}

// PluginHostUpdateFolder 修改文件夹；nil 字段不修改。Name 与 ParentID 可单独给出。
func (s *pluginService) PluginHostUpdateFolder(ctx context.Context, pluginID, id string, in plugin.HostFolderUpdate) error {
	if _, _, err := s.hostPermission(ctx, pluginID, permFoldersWrite); err != nil {
		return err
	}
	deps, err := s.hostWriteDeps()
	if err != nil {
		return err
	}
	folderID, err := parseHostID(id)
	if err != nil {
		return err
	}
	currentName := ""
	var parentID *int64
	if in.ParentID != nil {
		if v := strings.TrimSpace(*in.ParentID); v != "" {
			pid, err := parseHostID(v)
			if err != nil {
				return err
			}
			parentID = &pid
		}
	}
	if in.Name != nil {
		currentName = strings.TrimSpace(*in.Name)
		if currentName == "" {
			return ErrInvalid
		}
	} else {
		// 只移动：取当前名称（FolderService.Update 要求非空名）。
		current, err := deps.FolderRepo.GetByID(ctx, folderID)
		if err != nil {
			return err
		}
		currentName = current.Name
	}
	_, err = deps.Folders.Update(ctx, folderID, currentName, parentID, nil)
	return err
}

// PluginHostMoveFolder 移动文件夹到指定父文件夹；parentID 空 = 根目录。
func (s *pluginService) PluginHostMoveFolder(ctx context.Context, pluginID, id, parentID string) error {
	return s.PluginHostUpdateFolder(ctx, pluginID, id, plugin.HostFolderUpdate{ParentID: &parentID})
}

// PluginHostDeleteFolder 删除文件夹。
func (s *pluginService) PluginHostDeleteFolder(ctx context.Context, pluginID, id string) error {
	if _, _, err := s.hostPermission(ctx, pluginID, permFoldersWrite); err != nil {
		return err
	}
	deps, err := s.hostWriteDeps()
	if err != nil {
		return err
	}
	folderID, err := parseHostID(id)
	if err != nil {
		return err
	}
	return deps.Folders.Delete(ctx, folderID)
}

// ---------------------------------------------------------------------------
// 过滤规则（filters:write）
// ---------------------------------------------------------------------------

// PluginHostCreateFilter 新建规则 / 智能视图，返回创建后的展示字段。
func (s *pluginService) PluginHostCreateFilter(ctx context.Context, pluginID string, in plugin.HostFilterInput) (plugin.HostFilter, error) {
	if _, _, err := s.hostPermission(ctx, pluginID, permFiltersWrite); err != nil {
		return plugin.HostFilter{}, err
	}
	deps, err := s.hostWriteDeps()
	if err != nil {
		return plugin.HostFilter{}, err
	}
	params, err := hostFilterWriteParams(in)
	if err != nil {
		return plugin.HostFilter{}, err
	}
	filter, err := deps.Filters.Create(ctx, params)
	if err != nil {
		return plugin.HostFilter{}, err
	}
	return hostFilterOut(filter), nil
}

// PluginHostUpdateFilter 修改规则。
func (s *pluginService) PluginHostUpdateFilter(ctx context.Context, pluginID, id string, in plugin.HostFilterInput) error {
	if _, _, err := s.hostPermission(ctx, pluginID, permFiltersWrite); err != nil {
		return err
	}
	deps, err := s.hostWriteDeps()
	if err != nil {
		return err
	}
	filterID, err := parseHostID(id)
	if err != nil {
		return err
	}
	params, err := hostFilterWriteParams(in)
	if err != nil {
		return err
	}
	_, err = deps.Filters.Update(ctx, filterID, params)
	return err
}

// PluginHostToggleFilter 启停规则。
func (s *pluginService) PluginHostToggleFilter(ctx context.Context, pluginID, id string, enabled bool) error {
	if _, _, err := s.hostPermission(ctx, pluginID, permFiltersWrite); err != nil {
		return err
	}
	deps, err := s.hostWriteDeps()
	if err != nil {
		return err
	}
	filterID, err := parseHostID(id)
	if err != nil {
		return err
	}
	toggle := enabled
	params := FilterWriteParams{Enabled: &toggle}
	_, err = deps.Filters.Update(ctx, filterID, params)
	return err
}

// PluginHostDeleteFilter 删除规则；revert=true 时撤销已施加到条目上的动作。
func (s *pluginService) PluginHostDeleteFilter(ctx context.Context, pluginID, id string, revert bool) error {
	if _, _, err := s.hostPermission(ctx, pluginID, permFiltersWrite); err != nil {
		return err
	}
	deps, err := s.hostWriteDeps()
	if err != nil {
		return err
	}
	filterID, err := parseHostID(id)
	if err != nil {
		return err
	}
	_, err = deps.Filters.Delete(ctx, filterID, revert)
	return err
}

// hostFilterWriteParams 把 SDK 入参映射成既有 FilterWriteParams；字符串 id 列表转 int64。
func hostFilterWriteParams(in plugin.HostFilterInput) (FilterWriteParams, error) {
	params := FilterWriteParams{
		Name:         strings.TrimSpace(in.Name),
		Enabled:      in.Enabled,
		Kind:         strings.TrimSpace(in.Kind),
		ScopeType:    strings.TrimSpace(in.ScopeType),
		ScopeView:    strings.TrimSpace(in.ScopeView),
		ContentTypes: in.ContentTypes,
		Icon:         strings.TrimSpace(in.Icon),
		Conditions:   in.Conditions,
		Actions:      in.Actions,
	}
	if params.Name == "" {
		return FilterWriteParams{}, ErrInvalid
	}
	if v := strings.TrimSpace(in.ScopeID); v != "" {
		id, err := parseHostID(v)
		if err != nil {
			return FilterWriteParams{}, err
		}
		params.ScopeID = &id
	}
	if len(in.ScopeIDs) > 0 {
		ids := make([]int64, 0, len(in.ScopeIDs))
		for _, raw := range in.ScopeIDs {
			id, err := parseHostID(raw)
			if err != nil {
				return FilterWriteParams{}, err
			}
			ids = append(ids, id)
		}
		params.ScopeIDs = ids
	}
	return params, nil
}

// hostFeedOut / hostFolderOut / hostFilterOut 复用只读侧的展示字段映射（见 plugin_hostdata.go）。
func hostFeedOut(feed model.Feed) plugin.HostFeed {
	item := plugin.HostFeed{
		ID:         strconv.FormatInt(feed.ID, 10),
		Title:      feed.Title,
		URL:        feed.URL,
		Type:       feed.Type,
		SourceType: feed.SourceType,
	}
	if feed.SiteURL != nil {
		item.SiteURL = *feed.SiteURL
	}
	if feed.FolderID != nil {
		item.FolderID = strconv.FormatInt(*feed.FolderID, 10)
	}
	if feed.IconPath != nil {
		item.IconPath = *feed.IconPath
	}
	if feed.LastFetchedAt != nil {
		item.LastFetchedAt = feed.LastFetchedAt.UTC().Format(time.RFC3339)
	}
	return item
}

func hostFolderOut(folder model.Folder) plugin.HostFolder {
	item := plugin.HostFolder{ID: strconv.FormatInt(folder.ID, 10), Name: folder.Name}
	if folder.ParentID != nil {
		item.ParentID = strconv.FormatInt(*folder.ParentID, 10)
	}
	return item
}

func hostFilterOut(filter model.Filter) plugin.HostFilter {
	return plugin.HostFilter{
		ID:      strconv.FormatInt(filter.ID, 10),
		Name:    filter.Name,
		Kind:    filter.Kind,
		Enabled: filter.Enabled,
	}
}

// PluginHostRecordImpressions 上报推荐曝光（entries:write）。
func (s *pluginService) PluginHostRecordImpressions(ctx context.Context, pluginID string, entryIDs []string) (int, error) {
	if _, _, err := s.hostPermission(ctx, pluginID, permEntriesWrite); err != nil {
		return 0, err
	}
	deps, err := s.hostWriteDeps()
	if err != nil {
		return 0, err
	}
	if deps.Signals == nil {
		return 0, ErrPluginHostWriteUnavailable
	}
	ids := make([]int64, 0, len(entryIDs))
	for _, raw := range entryIDs {
		id, parseErr := parseHostID(raw)
		if parseErr != nil {
			return 0, parseErr
		}
		ids = append(ids, id)
	}
	return deps.Signals.RecordImpressions(ctx, ids)
}

// PluginHostRecordDwell 上报条目停留时长（毫秒，entries:write）。
func (s *pluginService) PluginHostRecordDwell(ctx context.Context, pluginID, entryID string, dwellMs int64) error {
	if _, _, err := s.hostPermission(ctx, pluginID, permEntriesWrite); err != nil {
		return err
	}
	deps, err := s.hostWriteDeps()
	if err != nil {
		return err
	}
	if deps.Signals == nil {
		return ErrPluginHostWriteUnavailable
	}
	id, err := parseHostID(entryID)
	if err != nil {
		return err
	}
	return deps.Signals.AddDwell(ctx, id, dwellMs)
}
