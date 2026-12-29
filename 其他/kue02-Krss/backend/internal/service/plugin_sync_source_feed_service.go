package service

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"strings"
	"time"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/pkg/logger"
)

// 通用同步源订阅写能力（sync.source 通用扩展）：
// 宿主只按插件 manifest 声明的 sync 能力做路由、渲染、文件夹约束与错误映射；
// 不硬编码任何具体同步源的字段名、语义或提示文案。插件声明什么，宿主就按什么走。

// 订阅变更单次能力调用的 ctx 超时（写操作不需要 pull/push 的长预算；60s 足够一次上游请求）。
const syncSourceMutationTimeout = 60 * time.Second

// SyncSourceError 同步源订阅变更的结构化错误：Code 用于宿主映射 HTTP 状态，
// Message 原样透出给前端（可能是上游返回文本），宿主不做改写。
type SyncSourceError struct {
	Code           string
	Message        string
	UpstreamStatus int
	Retryable      bool
}

// Error 实现 error；对外展示上游/宿主给出的可读文案。
func (e *SyncSourceError) Error() string { return e.Message }

// Unwrap 让 errors.Is/As 能穿过包装。
func (e *SyncSourceError) Unwrap() error { return nil }

// SyncSourceAddPolicy 新增订阅路由策略：当前是否把新增订阅先交给同步源插件创建。
// 字段名是前端契约，不可改。
type SyncSourceAddPolicy struct {
	Active            bool                   `json:"active"`
	PluginID          string                 `json:"pluginId,omitempty"`
	PluginName        string                 `json:"pluginName,omitempty"`
	AllowNested       bool                   `json:"allowNestedFolders"`
	FeedOperations    []string               `json:"feedOperations,omitempty"`
	FeedFields        []plugin.SyncFeedField `json:"feedFields,omitempty"`
	UnavailableReason string                 `json:"unavailableReason,omitempty"`
}

// SyncRemoteFeed 远端一条订阅 + 所属插件信息。
type SyncRemoteFeed struct {
	PluginID   string
	PluginName string
	Feed       plugin.SyncFeed
}

// SyncSourceFeedGateway 同步源托管订阅的通用写网关：由 *syncSourceService 实现，
// FeedService 依赖这个窄接口（不反向依赖完整同步源服务）。
type SyncSourceFeedGateway interface {
	// AddPolicy 读新增订阅路由策略（哪些插件声明了 newFeed 开关、哪个被开启）。
	AddPolicy(ctx context.Context) (SyncSourceAddPolicy, error)
	// CreateRemoteFeed 调插件在远端创建订阅；policy 不可用时直接报错，不回退本地。
	CreateRemoteFeed(ctx context.Context, policy SyncSourceAddPolicy, req plugin.SyncFeedCreateRequest) (SyncRemoteFeed, error)
	// UpdateRemoteFeed 按本地订阅的映射回查插件并更新远端订阅。
	UpdateRemoteFeed(ctx context.Context, feed model.Feed, req plugin.SyncFeedUpdateRequest) (SyncRemoteFeed, error)
	// DeleteRemoteFeed 删除远端订阅；远端 404 / 已不存在视为成功；映射缺失直接放行清本地。
	DeleteRemoteFeed(ctx context.Context, feed model.Feed) error
	// ValidateManagedFolder 校验托管订阅目标文件夹是否被插件允许（嵌套约束由插件声明）。
	ValidateManagedFolder(ctx context.Context, pluginID string, folder *model.Folder) error
	// LinkManagedFeed 建立远端 feed key ↔ 本地 feed 的映射。
	LinkManagedFeed(ctx context.Context, pluginID, remoteFeedKey string, feedID int64) error
	// Capabilities 读取插件声明的 sync 能力；找不到返回 ErrNotFound。
	Capabilities(ctx context.Context, pluginID string) (*plugin.SyncCapabilities, error)
	// ManagedPluginID 按本地订阅反查所属同步源插件 id；无映射返回 ErrNotFound。
	ManagedPluginID(ctx context.Context, feedID int64) (string, error)
	// ManagedFeedUnavailableError 检查托管订阅所属同步源插件当前是否可用；停用/未授权/缺能力返回 SyncSourceError，
	// 无映射或可用返回 nil（通用宿主据此在插件停用期放行仅本地字段更新并拦截远端写操作）。
	ManagedFeedUnavailableError(ctx context.Context, feedID int64) error
	// UnlinkManagedFeed 显式删除本地订阅对应的远端映射（级联兜底；best-effort 调用）。
	UnlinkManagedFeed(ctx context.Context, feedID int64) error
}

// isTruthySetting 插件开关设置值：true/1/on（trim + 小写）视为开启。
func isTruthySetting(v string) bool {
	switch strings.ToLower(strings.TrimSpace(v)) {
	case "true", "1", "on", "yes":
		return true
	}
	return false
}

// pluginAvailable 核对插件当前是否可承担同步源写操作：存在 / 启用 / 已授权 / 已注册能力。
// 返回不可用原因（空串 = 可用）。
func (s *syncSourceService) pluginAvailable(ctx context.Context, pluginID string) (string, *plugin.Meta) {
	if s.deps.Registry == nil {
		return "", nil
	}
	meta, ok := s.deps.Registry.Meta(pluginID)
	if !ok {
		return "同步源插件未安装", nil
	}
	if !s.deps.Registry.Enabled(pluginID) {
		return fmt.Sprintf("同步源插件「%s」已停用", pluginDisplayName(meta)), nil
	}
	if checker, ok := s.deps.Plugins.(pluginPermissionChecker); ok {
		if !checker.PermissionGranted(ctx, pluginID, plugin.PermissionSyncSource) {
			return fmt.Sprintf("同步源插件「%s」未获授权", pluginDisplayName(meta)), &meta
		}
	}
	if !s.deps.Registry.HasCapability(pluginID, plugin.CapabilityKeySyncSource) {
		return fmt.Sprintf("同步源插件「%s」未注册 sync.source 能力", pluginDisplayName(meta)), &meta
	}
	return "", &meta
}

func pluginDisplayName(meta plugin.Meta) string {
	if name := strings.TrimSpace(meta.Name); name != "" {
		return name
	}
	return meta.ID
}

// Capabilities 读取插件 manifest 声明的 sync 能力段。
func (s *syncSourceService) Capabilities(_ context.Context, pluginID string) (*plugin.SyncCapabilities, error) {
	if s.deps.Registry == nil {
		return nil, ErrNotFound
	}
	meta, ok := s.deps.Registry.Meta(pluginID)
	if !ok {
		return nil, ErrNotFound
	}
	return meta.Sync, nil
}

// AddPolicy 扫描 Catalog 中声明了 newFeed.enabledSettingKey 的插件，按插件设置值判定当前开启项。
func (s *syncSourceService) AddPolicy(ctx context.Context) (SyncSourceAddPolicy, error) {
	policy := SyncSourceAddPolicy{AllowNested: true}
	if s.deps.Plugins == nil {
		return policy, nil
	}
	items, err := s.deps.Plugins.Catalog(ctx)
	if err != nil {
		return policy, fmt.Errorf("读取插件清单: %w", err)
	}

	enabled := make([]plugin.CatalogItem, 0)
	for _, item := range items {
		if !item.Enabled || item.Sync == nil || item.Sync.NewFeed == nil || strings.TrimSpace(item.Sync.NewFeed.EnabledSettingKey) == "" {
			continue
		}
		value, ok := s.deps.Plugins.PluginSetting(ctx, item.ID, item.Sync.NewFeed.EnabledSettingKey)
		if !ok || !isTruthySetting(value) {
			continue
		}
		// 通用插件生命周期：停用/未授权/缺能力等不可用插件的声明设置不生效，不参与新增订阅接管；
		// 设置值本身保留，重新启用后按原值自动恢复。插件停用期间回退本地 RSS，不提示停用错误。
		if reason, _ := s.pluginAvailable(ctx, item.ID); reason != "" {
			continue
		}
		enabled = append(enabled, item)
	}

	switch len(enabled) {
	case 0:
		return policy, nil
	case 1:
		item := enabled[0]
		policy.Active = true
		policy.PluginID = item.ID
		policy.PluginName = item.Name
		policy.FeedOperations = item.Sync.FeedOperations
		policy.FeedFields = item.Sync.FeedFields
		policy.AllowNested = item.Sync.AllowNestedFolders == nil || *item.Sync.AllowNestedFolders
		return policy, nil
	default:
		return policy, &SyncSourceError{
			Code:    plugin.SyncErrorCodeConflict,
			Message: "有多个同步源插件同时开启了自动新增订阅，请只保留一个",
		}
	}
}

// ValidateManagedFolder 按插件声明校验托管订阅目标文件夹：nil 根目录放行；
// 插件声明不允许嵌套且文件夹有父级时拒绝。
func (s *syncSourceService) ValidateManagedFolder(ctx context.Context, pluginID string, folder *model.Folder) error {
	if folder == nil {
		return nil
	}
	caps, err := s.Capabilities(ctx, pluginID)
	if err != nil || caps == nil {
		return nil
	}
	if caps.AllowNestedFolders != nil && !*caps.AllowNestedFolders && folder.ParentID != nil {
		name := pluginID
		if meta, ok := s.deps.Registry.Meta(pluginID); ok {
			name = pluginDisplayName(meta)
		}
		return &SyncSourceError{
			Code:    plugin.SyncErrorCodeInvalid,
			Message: fmt.Sprintf("同步源「%s」不支持嵌套文件夹，请选择顶层文件夹", name),
		}
	}
	return nil
}

// LinkManagedFeed 建立远端 feed key ↔ 本地 feed 映射。
func (s *syncSourceService) LinkManagedFeed(_ context.Context, pluginID, remoteFeedKey string, feedID int64) error {
	if s.deps.Sync == nil {
		return nil
	}
	if err := s.deps.Sync.UpsertFeedLink(context.Background(), pluginID, remoteFeedKey, feedID, nowRFC3339()); err != nil {
		return fmt.Errorf("建立同步源订阅映射: %w", err)
	}
	return nil
}

// invokeSyncMutation 统一派发一次订阅变更能力调用，返回解析后的响应；
// 插件不可用 / 未授权 / 缺能力 / 不可达都映射成 SyncSourceError；响应内 Error 原样透传。
func (s *syncSourceService) invokeSyncMutation(ctx context.Context, pluginID string, req plugin.SyncRequest) (plugin.SyncResponse, error) {
	invoker, ok := s.deps.Plugins.(capabilityInvoker)
	if !ok {
		return plugin.SyncResponse{}, &SyncSourceError{Code: plugin.SyncErrorCodeUpstream, Message: "宿主未接同步源能力派发"}
	}
	payload, err := json.Marshal(req)
	if err != nil {
		return plugin.SyncResponse{}, &SyncSourceError{Code: plugin.SyncErrorCodeUpstream, Message: "序列化同步源请求失败"}
	}
	callCtx, cancel := context.WithTimeout(ctx, syncSourceMutationTimeout)
	defer cancel()
	result, err := invoker.InvokeCapability(callCtx, pluginID, plugin.CapabilityKeySyncSource, payload)
	cancel()
	if err != nil {
		return plugin.SyncResponse{}, mapInvokeError(err)
	}
	var resp plugin.SyncResponse
	if len(result.Payload) > 0 {
		if err := json.Unmarshal(result.Payload, &resp); err != nil {
			return plugin.SyncResponse{}, &SyncSourceError{Code: plugin.SyncErrorCodeUpstream, Message: "同步源响应解析失败"}
		}
	}
	if resp.Error != nil {
		return resp, &SyncSourceError{
			Code:           resp.Error.Code,
			Message:        resp.Error.Message,
			UpstreamStatus: resp.Error.UpstreamStatus,
			Retryable:      resp.Error.Retryable,
		}
	}
	return resp, nil
}

// mapInvokeError 把宿主侧能力派发错误映射成通用 SyncSourceError（不含具体同步源字样）。
func mapInvokeError(err error) error {
	switch {
	case errors.Is(err, ErrPluginDisabled):
		return &SyncSourceError{Code: plugin.SyncErrorCodeDisabled, Message: "同步源插件已停用"}
	case errors.Is(err, ErrPluginCapabilityNotGranted):
		return &SyncSourceError{Code: plugin.SyncErrorCodeUnauthorized, Message: "同步源插件未获授权"}
	case errors.Is(err, ErrPluginCapabilityUnknown), errors.Is(err, ErrPluginNotFound):
		return &SyncSourceError{Code: plugin.SyncErrorCodeUnsupported, Message: "同步源插件不支持该能力"}
	case errors.Is(err, ErrPluginUnreachable):
		return &SyncSourceError{Code: plugin.SyncErrorCodeUpstream, Message: "同步源插件不可达", Retryable: true}
	default:
		return &SyncSourceError{Code: plugin.SyncErrorCodeUpstream, Message: err.Error(), Retryable: true}
	}
}

// requireUsable 二次核对插件可用（策略阶段可能未拦截，这里兜底并返回清晰错误）。
func (s *syncSourceService) requireUsable(ctx context.Context, pluginID string) (*plugin.Meta, error) {
	if reason, meta := s.pluginAvailable(ctx, pluginID); reason != "" {
		code := plugin.SyncErrorCodeDisabled
		if meta != nil {
			code = plugin.SyncErrorCodeUnauthorized
		}
		return nil, &SyncSourceError{Code: code, Message: reason}
	}
	if s.deps.Registry == nil {
		return &plugin.Meta{ID: pluginID}, nil
	}
	meta, _ := s.deps.Registry.Meta(pluginID)
	return &meta, nil
}

// CreateRemoteFeed 调插件在远端创建订阅，成功返回远端最新订阅状态。
func (s *syncSourceService) CreateRemoteFeed(ctx context.Context, policy SyncSourceAddPolicy, req plugin.SyncFeedCreateRequest) (SyncRemoteFeed, error) {
	if policy.PluginID == "" {
		return SyncRemoteFeed{}, &SyncSourceError{Code: plugin.SyncErrorCodeUpstream, Message: "同步源未选择可用插件"}
	}
	if policy.UnavailableReason != "" {
		return SyncRemoteFeed{}, &SyncSourceError{Code: plugin.SyncErrorCodeDisabled, Message: policy.UnavailableReason}
	}
	meta, err := s.requireUsable(ctx, policy.PluginID)
	if err != nil {
		return SyncRemoteFeed{}, err
	}
	resp, err := s.invokeSyncMutation(ctx, policy.PluginID, plugin.SyncRequest{
		Op:         plugin.SyncOpFeedCreate,
		FeedCreate: &req,
	})
	if err != nil {
		return SyncRemoteFeed{}, err
	}
	if resp.FeedCreate == nil || resp.FeedCreate.Feed == nil {
		return SyncRemoteFeed{}, &SyncSourceError{Code: plugin.SyncErrorCodeUpstream, Message: "插件返回结果缺失"}
	}
	remote := resp.FeedCreate.Feed
	if strings.TrimSpace(remote.Key) == "" || strings.TrimSpace(remote.URL) == "" {
		return SyncRemoteFeed{}, &SyncSourceError{Code: plugin.SyncErrorCodeUpstream, Message: "插件返回结果缺少订阅标识或地址"}
	}
	return SyncRemoteFeed{PluginID: policy.PluginID, PluginName: pluginDisplayName(*meta), Feed: *remote}, nil
}

// UpdateRemoteFeed 按本地订阅映射回查插件并更新远端订阅；本地字段在远端成功前保持不变。
func (s *syncSourceService) UpdateRemoteFeed(ctx context.Context, feed model.Feed, req plugin.SyncFeedUpdateRequest) (SyncRemoteFeed, error) {
	if s.deps.Sync == nil {
		return SyncRemoteFeed{}, &SyncSourceError{Code: plugin.SyncErrorCodeUpstream, Message: "宿主未接同步源映射存储"}
	}
	link, err := s.deps.Sync.GetFeedLinkByFeedID(ctx, feed.ID)
	if err != nil {
		return SyncRemoteFeed{}, fmt.Errorf("查询同步源订阅映射: %w", err)
	}
	if link == nil {
		return SyncRemoteFeed{}, &SyncSourceError{Code: plugin.SyncErrorCodeNotFound, Message: "同步源订阅映射缺失，无法回写"}
	}
	meta, err := s.requireUsable(ctx, link.PluginID)
	if err != nil {
		return SyncRemoteFeed{}, err
	}
	req.FeedKey = link.RemoteFeedKey
	resp, err := s.invokeSyncMutation(ctx, link.PluginID, plugin.SyncRequest{
		Op:         plugin.SyncOpFeedUpdate,
		FeedUpdate: &req,
	})
	if err != nil {
		return SyncRemoteFeed{}, err
	}
	if resp.FeedUpdate == nil || resp.FeedUpdate.Feed == nil {
		return SyncRemoteFeed{}, &SyncSourceError{Code: plugin.SyncErrorCodeUpstream, Message: "插件返回结果缺失"}
	}
	return SyncRemoteFeed{PluginID: link.PluginID, PluginName: pluginDisplayName(*meta), Feed: *resp.FeedUpdate.Feed}, nil
}

// DeleteRemoteFeed 删除远端订阅；远端已不存在（404/AlreadyGone）视为成功；
// 本地无映射时直接放行清本地；插件不可用则报错保留本地。
func (s *syncSourceService) DeleteRemoteFeed(ctx context.Context, feed model.Feed) error {
	if s.deps.Sync == nil {
		return nil
	}
	link, err := s.deps.Sync.GetFeedLinkByFeedID(ctx, feed.ID)
	if err != nil {
		return fmt.Errorf("查询同步源订阅映射: %w", err)
	}
	if link == nil {
		logger.Warn("managed feed without sync link, cleaning local only", "module", "service", "action", "delete", "resource", "feed", "feed_id", feed.ID)
		return nil
	}
	if _, err := s.requireUsable(ctx, link.PluginID); err != nil {
		return err
	}
	resp, err := s.invokeSyncMutation(ctx, link.PluginID, plugin.SyncRequest{
		Op:         plugin.SyncOpFeedDelete,
		FeedDelete: &plugin.SyncFeedDeleteRequest{FeedKey: link.RemoteFeedKey},
	})
	if err != nil {
		return err
	}
	if resp.FeedDelete == nil {
		return &SyncSourceError{Code: plugin.SyncErrorCodeUpstream, Message: "插件返回结果缺失"}
	}
	if resp.FeedDelete.Deleted || resp.FeedDelete.AlreadyGone {
		return nil
	}
	return &SyncSourceError{Code: plugin.SyncErrorCodeUpstream, Message: "远端订阅未删除"}
}

// ManagedPluginID 按本地订阅反查所属同步源插件 id。
func (s *syncSourceService) ManagedPluginID(ctx context.Context, feedID int64) (string, error) {
	if s.deps.Sync == nil {
		return "", ErrNotFound
	}
	link, err := s.deps.Sync.GetFeedLinkByFeedID(ctx, feedID)
	if err != nil {
		return "", fmt.Errorf("查询同步源订阅映射: %w", err)
	}
	if link == nil {
		return "", ErrNotFound
	}
	return link.PluginID, nil
}

// ManagedFeedUnavailableError 检查托管订阅所属同步源插件当前是否可用。
// 无映射返回 nil（由具体远端写操作按缺失映射处理）；插件不可用返回 SyncSourceError。
func (s *syncSourceService) ManagedFeedUnavailableError(ctx context.Context, feedID int64) error {
	if s.deps.Sync == nil {
		return nil
	}
	link, err := s.deps.Sync.GetFeedLinkByFeedID(ctx, feedID)
	if err != nil {
		return fmt.Errorf("查询同步源订阅映射: %w", err)
	}
	if link == nil {
		return nil
	}
	_, err = s.requireUsable(ctx, link.PluginID)
	return err
}

// UnlinkManagedFeed 显式删除本地订阅对应的远端映射（级联兜底，缺映射则放行）。
func (s *syncSourceService) UnlinkManagedFeed(ctx context.Context, feedID int64) error {
	if s.deps.Sync == nil {
		return nil
	}
	link, err := s.deps.Sync.GetFeedLinkByFeedID(ctx, feedID)
	if err != nil {
		return err
	}
	if link == nil {
		return nil
	}
	return s.deps.Sync.DeleteFeedLink(ctx, link.PluginID, link.RemoteFeedKey)
}
