package service_test

import (
	"context"
	"testing"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"github.com/stretchr/testify/require"

	"krss/backend/internal/service"
)

func feedGateway(t *testing.T, env *syncTestEnv) service.SyncSourceFeedGateway {
	t.Helper()
	gw, ok := env.svc.(service.SyncSourceFeedGateway)
	require.True(t, ok, "sync source service must implement SyncSourceFeedGateway")
	return gw
}

func TestAddPolicy_DisabledByDefault(t *testing.T) {
	env := newSyncTestEnv(t, nil)
	gw := feedGateway(t, env)

	policy, err := gw.AddPolicy(context.Background())
	require.NoError(t, err)
	require.False(t, policy.Active)
	require.Empty(t, policy.PluginID)
}

func TestAddPolicy_OneEnabled(t *testing.T) {
	env := newSyncTestEnv(t, nil)
	gw := feedGateway(t, env)

	env.plugin.setCatalog([]plugin.CatalogItem{
		{
			Meta: plugin.Meta{ID: syncTestPluginID, Name: "Test Source", Sync: &plugin.SyncCapabilities{
				FeedOperations: []string{"create", "update", "delete"},
				FeedFields: []plugin.SyncFeedField{
					{ID: "custom_field", Label: "附加字段", Type: "text"},
				},
				NewFeed: &plugin.SyncNewFeedPolicy{EnabledSettingKey: "sync_enabled"},
			}},
			Enabled: true,
		},
	}, map[string]map[string]string{
		syncTestPluginID: {"sync_enabled": "true"},
	})

	policy, err := gw.AddPolicy(context.Background())
	require.NoError(t, err)
	require.True(t, policy.Active)
	require.Equal(t, syncTestPluginID, policy.PluginID)
	require.Equal(t, "Test Source", policy.PluginName)
	require.True(t, policy.AllowNested)
	require.Equal(t, []string{"create", "update", "delete"}, policy.FeedOperations)
	require.Len(t, policy.FeedFields, 1)
	require.Empty(t, policy.UnavailableReason)
}

func TestAddPolicy_MultipleEnabled_Conflict(t *testing.T) {
	env := newSyncTestEnv(t, nil)
	gw := feedGateway(t, env)

	env.plugin.setCatalog([]plugin.CatalogItem{
		{Meta: plugin.Meta{ID: "src-a", Sync: &plugin.SyncCapabilities{NewFeed: &plugin.SyncNewFeedPolicy{EnabledSettingKey: "on"}}}, Enabled: true},
		{Meta: plugin.Meta{ID: "src-b", Sync: &plugin.SyncCapabilities{NewFeed: &plugin.SyncNewFeedPolicy{EnabledSettingKey: "on"}}}, Enabled: true},
	}, map[string]map[string]string{
		"src-a": {"on": "true"},
		"src-b": {"on": "true"},
	})

	_, err := gw.AddPolicy(context.Background())
	require.Error(t, err)
	var syncErr *service.SyncSourceError
	require.ErrorAs(t, err, &syncErr)
	require.Equal(t, plugin.SyncErrorCodeConflict, syncErr.Code)
}

func TestCreateRemoteFeed_Success(t *testing.T) {
	env := newSyncTestEnv(t, nil)
	gw := feedGateway(t, env)

	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		require.Equal(t, plugin.SyncOpFeedCreate, req.Op)
		require.NotNil(t, req.FeedCreate)
		return plugin.SyncResponse{FeedCreate: &plugin.SyncFeedCreateResult{Feed: &plugin.SyncFeed{
			Key:    "remote-1",
			URL:    "https://example.com/feed.xml",
			Title:  "Remote Title",
			Fields: map[string]string{"custom_field": "值"},
		}}}, nil
	})

	policy := service.SyncSourceAddPolicy{Active: true, PluginID: syncTestPluginID, PluginName: "Test Source"}
	remote, err := gw.CreateRemoteFeed(context.Background(), policy, plugin.SyncFeedCreateRequest{URL: "https://example.com/feed.xml"})
	require.NoError(t, err)
	require.Equal(t, "remote-1", remote.Feed.Key)
	require.Equal(t, "https://example.com/feed.xml", remote.Feed.URL)
	require.Equal(t, "值", remote.Feed.Fields["custom_field"])
}

func TestCreateRemoteFeed_UpstreamError(t *testing.T) {
	env := newSyncTestEnv(t, nil)
	gw := feedGateway(t, env)

	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		return plugin.SyncResponse{Error: &plugin.SyncError{Code: plugin.SyncErrorCodeInvalid, Message: "上游拒绝了这条订阅"}}, nil
	})

	policy := service.SyncSourceAddPolicy{Active: true, PluginID: syncTestPluginID}
	_, err := gw.CreateRemoteFeed(context.Background(), policy, plugin.SyncFeedCreateRequest{URL: "https://example.com/feed.xml"})
	require.Error(t, err)
	var syncErr *service.SyncSourceError
	require.ErrorAs(t, err, &syncErr)
	require.Equal(t, plugin.SyncErrorCodeInvalid, syncErr.Code)
	require.Equal(t, "上游拒绝了这条订阅", syncErr.Message)
}

func TestUpdateRemoteFeed_NoMapping_NotFound(t *testing.T) {
	env := newSyncTestEnv(t, nil)
	gw := feedGateway(t, env)

	feed := model.Feed{ID: 999, SourceType: model.FeedSourcePlugin}
	_, err := gw.UpdateRemoteFeed(context.Background(), feed, plugin.SyncFeedUpdateRequest{})
	require.Error(t, err)
	var syncErr *service.SyncSourceError
	require.ErrorAs(t, err, &syncErr)
	require.Equal(t, plugin.SyncErrorCodeNotFound, syncErr.Code)
}

func TestUpdateRemoteFeed_Success(t *testing.T) {
	env := newSyncTestEnv(t, nil)
	gw := feedGateway(t, env)

	feedID := env.seedManagedFeed(t)
	require.NoError(t, env.syncRepo.UpsertFeedLink(context.Background(), syncTestPluginID, "remote-1", feedID, "2026-12-28T00:00:00Z"))

	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		require.Equal(t, plugin.SyncOpFeedUpdate, req.Op)
		require.Equal(t, "remote-1", req.FeedUpdate.FeedKey)
		return plugin.SyncResponse{FeedUpdate: &plugin.SyncFeedUpdateResult{Feed: &plugin.SyncFeed{
			Key:   "remote-1",
			URL:   "https://example.com/updated.xml",
			Title: "Updated",
		}}}, nil
	})

	feed := model.Feed{ID: feedID, SourceType: model.FeedSourcePlugin}
	remote, err := gw.UpdateRemoteFeed(context.Background(), feed, plugin.SyncFeedUpdateRequest{Title: strPtr("Updated")})
	require.NoError(t, err)
	require.Equal(t, "https://example.com/updated.xml", remote.Feed.URL)
}

func TestDeleteRemoteFeed_AlreadyGone_Success(t *testing.T) {
	env := newSyncTestEnv(t, nil)
	gw := feedGateway(t, env)

	feedID := env.seedManagedFeed(t)
	require.NoError(t, env.syncRepo.UpsertFeedLink(context.Background(), syncTestPluginID, "remote-1", feedID, "2026-12-28T00:00:00Z"))

	env.plugin.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		require.Equal(t, plugin.SyncOpFeedDelete, req.Op)
		return plugin.SyncResponse{FeedDelete: &plugin.SyncFeedDeleteResult{AlreadyGone: true}}, nil
	})

	feed := model.Feed{ID: feedID, SourceType: model.FeedSourcePlugin}
	require.NoError(t, gw.DeleteRemoteFeed(context.Background(), feed))
}

func TestDeleteRemoteFeed_NoMapping_CleanLocal(t *testing.T) {
	env := newSyncTestEnv(t, nil)
	gw := feedGateway(t, env)

	feed := model.Feed{ID: 4242, SourceType: model.FeedSourcePlugin}
	require.NoError(t, gw.DeleteRemoteFeed(context.Background(), feed))
}

// registrySyncPlugin 测试用注册表插件：只提供 Meta 与可选的 sync.source 能力登记。
type registrySyncPlugin struct {
	meta               plugin.Meta
	registerCapability bool
}

func (p *registrySyncPlugin) Meta() plugin.Meta                          { return p.meta }
func (p *registrySyncPlugin) Actions() []plugin.Action                   { return nil }
func (p *registrySyncPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (p *registrySyncPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (p *registrySyncPlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }
func (p *registrySyncPlugin) RegisterCapabilities(_ context.Context, r *plugin.CapabilityRegistrar) error {
	if !p.registerCapability {
		return nil
	}
	return r.Register(plugin.CapabilityKeySyncSource, func(_ context.Context, _ plugin.CapabilityRequest) (plugin.CapabilityResult, error) {
		return plugin.CapabilityResult{}, nil
	})
}

func newRegistrySyncPlugin(meta plugin.Meta, registerCapability bool) (*plugin.Registry, error) {
	reg := plugin.NewRegistry()
	if err := reg.Register(&registrySyncPlugin{meta: meta, registerCapability: registerCapability}); err != nil {
		return nil, err
	}
	return reg, nil
}

func TestValidateManagedFolder_NestedReject(t *testing.T) {
	allowNested := false
	meta := plugin.Meta{ID: syncTestPluginID, Name: "Test Source", Sync: &plugin.SyncCapabilities{AllowNestedFolders: &allowNested}}
	reg, err := newRegistrySyncPlugin(meta, true)
	require.NoError(t, err)
	env := newSyncTestEnvReg(t, reg, nil)
	g := feedGateway(t, env)

	parent := int64(10)
	child := model.Folder{ID: 11, Name: "嵌套", ParentID: &parent, Type: "article"}
	err = g.ValidateManagedFolder(context.Background(), syncTestPluginID, &child)
	require.Error(t, err)
	var syncErr *service.SyncSourceError
	require.ErrorAs(t, err, &syncErr)
	require.Equal(t, plugin.SyncErrorCodeInvalid, syncErr.Code)
	require.Contains(t, syncErr.Message, "不支持嵌套文件夹")

	// 顶层文件夹与 nil 根目录放行。
	top := model.Folder{ID: 12, Name: "顶层", Type: "article"}
	require.NoError(t, g.ValidateManagedFolder(context.Background(), syncTestPluginID, &top))
	require.NoError(t, g.ValidateManagedFolder(context.Background(), syncTestPluginID, nil))
}

func TestCapabilities_NotRegistered_NotFound(t *testing.T) {
	reg, err := newRegistrySyncPlugin(plugin.Meta{ID: syncTestPluginID, Name: "Test Source", Sync: &plugin.SyncCapabilities{}}, true)
	require.NoError(t, err)
	env := newSyncTestEnvReg(t, reg, nil)
	g := feedGateway(t, env)

	_, err = g.Capabilities(context.Background(), "missing-plugin")
	require.ErrorIs(t, err, service.ErrNotFound)

	caps, err := g.Capabilities(context.Background(), syncTestPluginID)
	require.NoError(t, err)
	require.NotNil(t, caps)
}

func TestAddPolicy_PluginDisabled_InactiveThenRestored(t *testing.T) {
	reg, err := newRegistrySyncPlugin(plugin.Meta{ID: syncTestPluginID, Name: "Test Source", Sync: &plugin.SyncCapabilities{NewFeed: &plugin.SyncNewFeedPolicy{EnabledSettingKey: "sync_enabled"}}}, true)
	require.NoError(t, err)
	reg.SetEnabled(syncTestPluginID, false)
	env := newSyncTestEnvReg(t, reg, nil)
	env.plugin.setCatalog([]plugin.CatalogItem{
		{Meta: plugin.Meta{ID: syncTestPluginID, Name: "Test Source", Sync: &plugin.SyncCapabilities{NewFeed: &plugin.SyncNewFeedPolicy{EnabledSettingKey: "sync_enabled"}}}, Enabled: true},
	}, map[string]map[string]string{syncTestPluginID: {"sync_enabled": "true"}})

	// 通用插件生命周期：停用期间设置值仍为 true 也不接管新增订阅，且不返回停用原因去阻断新增。
	policy, err := feedGateway(t, env).AddPolicy(context.Background())
	require.NoError(t, err)
	require.False(t, policy.Active)
	require.Empty(t, policy.PluginID)
	require.Empty(t, policy.UnavailableReason)
	require.True(t, policy.AllowNested)

	// 重新启用后按原设置值自动恢复，不需要用户重新保存设置。
	require.True(t, reg.SetEnabled(syncTestPluginID, true))
	policy, err = feedGateway(t, env).AddPolicy(context.Background())
	require.NoError(t, err)
	require.True(t, policy.Active)
	require.Equal(t, syncTestPluginID, policy.PluginID)
	require.Empty(t, policy.UnavailableReason)
}

func TestAddPolicy_UnavailableReason_NotGranted(t *testing.T) {
	reg, err := newRegistrySyncPlugin(plugin.Meta{ID: syncTestPluginID, Name: "Test Source", Sync: &plugin.SyncCapabilities{NewFeed: &plugin.SyncNewFeedPolicy{EnabledSettingKey: "sync_enabled"}}}, true)
	require.NoError(t, err)
	env := newSyncTestEnvReg(t, reg, nil)
	env.plugin.granted = map[string]bool{plugin.PermissionSyncSource: false}
	env.plugin.setCatalog([]plugin.CatalogItem{
		{Meta: plugin.Meta{ID: syncTestPluginID, Name: "Test Source", Sync: &plugin.SyncCapabilities{NewFeed: &plugin.SyncNewFeedPolicy{EnabledSettingKey: "sync_enabled"}}}, Enabled: true},
	}, map[string]map[string]string{syncTestPluginID: {"sync_enabled": "true"}})

	policy, err := feedGateway(t, env).AddPolicy(context.Background())
	require.NoError(t, err)
	require.False(t, policy.Active)
	require.Empty(t, policy.PluginID)
	require.Empty(t, policy.UnavailableReason)
}

func TestAddPolicy_UnavailableReason_MissingCapability(t *testing.T) {
	// 注册了插件但没登记 sync.source 能力。
	reg, err := newRegistrySyncPlugin(plugin.Meta{ID: syncTestPluginID, Name: "Test Source", Sync: &plugin.SyncCapabilities{NewFeed: &plugin.SyncNewFeedPolicy{EnabledSettingKey: "sync_enabled"}}}, false)
	require.NoError(t, err)
	env := newSyncTestEnvReg(t, reg, nil)
	env.plugin.setCatalog([]plugin.CatalogItem{
		{Meta: plugin.Meta{ID: syncTestPluginID, Name: "Test Source", Sync: &plugin.SyncCapabilities{NewFeed: &plugin.SyncNewFeedPolicy{EnabledSettingKey: "sync_enabled"}}}, Enabled: true},
	}, map[string]map[string]string{syncTestPluginID: {"sync_enabled": "true"}})

	policy, err := feedGateway(t, env).AddPolicy(context.Background())
	require.NoError(t, err)
	require.False(t, policy.Active)
	require.Empty(t, policy.PluginID)
	require.Empty(t, policy.UnavailableReason)
}

func TestManagedFeedUnavailableError_PluginDisabledAndRestored(t *testing.T) {
	reg, err := newRegistrySyncPlugin(plugin.Meta{ID: syncTestPluginID, Name: "Test Source"}, true)
	require.NoError(t, err)
	env := newSyncTestEnvReg(t, reg, nil)
	g := feedGateway(t, env)
	feedID := env.seedManagedFeed(t)
	require.NoError(t, env.syncRepo.UpsertFeedLink(context.Background(), syncTestPluginID, "remote-1", feedID, "2026-12-28T00:00:00Z"))

	require.NoError(t, g.ManagedFeedUnavailableError(context.Background(), feedID))
	require.True(t, reg.SetEnabled(syncTestPluginID, false))
	err = g.ManagedFeedUnavailableError(context.Background(), feedID)
	require.Error(t, err)
	var syncErr *service.SyncSourceError
	require.ErrorAs(t, err, &syncErr)
	require.Equal(t, plugin.SyncErrorCodeDisabled, syncErr.Code)
	require.Contains(t, syncErr.Message, "Test Source")
	require.True(t, reg.SetEnabled(syncTestPluginID, true))
	require.NoError(t, g.ManagedFeedUnavailableError(context.Background(), feedID))
}

func TestDeleteRemoteFeed_PluginDisabled_KeepsLocal(t *testing.T) {
	reg, err := newRegistrySyncPlugin(plugin.Meta{ID: syncTestPluginID, Name: "Test Source"}, true)
	require.NoError(t, err)
	reg.SetEnabled(syncTestPluginID, false)
	env := newSyncTestEnvReg(t, reg, nil)

	feedID := env.seedManagedFeed(t)
	require.NoError(t, env.syncRepo.UpsertFeedLink(context.Background(), syncTestPluginID, "remote-1", feedID, "2026-12-28T00:00:00Z"))

	env.plugin.setHandler(func(_ context.Context, _ plugin.SyncRequest) (plugin.SyncResponse, error) {
		require.Fail(t, "插件停用不应再派发能力调用")
		return plugin.SyncResponse{}, nil
	})

	feed := model.Feed{ID: feedID, SourceType: model.FeedSourcePlugin}
	err = feedGateway(t, env).DeleteRemoteFeed(context.Background(), feed)
	require.Error(t, err)
	var syncErr *service.SyncSourceError
	require.ErrorAs(t, err, &syncErr)
	require.Equal(t, plugin.SyncErrorCodeDisabled, syncErr.Code)
}

func TestDeleteRemoteFeed_NotGranted_KeepsLocal(t *testing.T) {
	reg, err := newRegistrySyncPlugin(plugin.Meta{ID: syncTestPluginID, Name: "Test Source"}, true)
	require.NoError(t, err)
	env := newSyncTestEnvReg(t, reg, nil)
	env.plugin.granted = map[string]bool{plugin.PermissionSyncSource: false}

	feedID := env.seedManagedFeed(t)
	require.NoError(t, env.syncRepo.UpsertFeedLink(context.Background(), syncTestPluginID, "remote-1", feedID, "2026-12-28T00:00:00Z"))

	env.plugin.setHandler(func(_ context.Context, _ plugin.SyncRequest) (plugin.SyncResponse, error) {
		require.Fail(t, "未授权不应再派发能力调用")
		return plugin.SyncResponse{}, nil
	})

	feed := model.Feed{ID: feedID, SourceType: model.FeedSourcePlugin}
	err = feedGateway(t, env).DeleteRemoteFeed(context.Background(), feed)
	require.Error(t, err)
	var syncErr *service.SyncSourceError
	require.ErrorAs(t, err, &syncErr)
	require.Equal(t, plugin.SyncErrorCodeUnauthorized, syncErr.Code)
}
