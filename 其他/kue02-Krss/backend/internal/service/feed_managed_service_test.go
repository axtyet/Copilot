package service_test

import (
	"context"
	"testing"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository/mock"
	"krss/backend/internal/service"

	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"
)

// fakeManagedGateway 测试用同步源写网关：按注入的回调记录调用次数，校验 FeedService 编排顺序。
type fakeManagedGateway struct {
	policy service.SyncSourceAddPolicy

	createFn    func(plugin.SyncFeedCreateRequest) (service.SyncRemoteFeed, error)
	updateFn    func(model.Feed, plugin.SyncFeedUpdateRequest) (service.SyncRemoteFeed, error)
	deleteFn    func(model.Feed) error
	validateErr error
	// unavailableErr 非 nil 模拟同步源插件停用/未授权/缺能力（通用网关返回值）。
	unavailableErr error

	createCalls int
	updateCalls int
	deleteCalls int
	links       []fakeManagedLink
	unlinked    []int64
}

type fakeManagedLink struct {
	PluginID  string
	RemoteKey string
	FeedID    int64
}

func (g *fakeManagedGateway) AddPolicy(context.Context) (service.SyncSourceAddPolicy, error) {
	return g.policy, nil
}

func (g *fakeManagedGateway) CreateRemoteFeed(_ context.Context, _ service.SyncSourceAddPolicy, req plugin.SyncFeedCreateRequest) (service.SyncRemoteFeed, error) {
	g.createCalls++
	return g.createFn(req)
}

func (g *fakeManagedGateway) UpdateRemoteFeed(_ context.Context, feed model.Feed, req plugin.SyncFeedUpdateRequest) (service.SyncRemoteFeed, error) {
	g.updateCalls++
	return g.updateFn(feed, req)
}

func (g *fakeManagedGateway) DeleteRemoteFeed(_ context.Context, feed model.Feed) error {
	g.deleteCalls++
	return g.deleteFn(feed)
}

func (g *fakeManagedGateway) ValidateManagedFolder(context.Context, string, *model.Folder) error {
	return g.validateErr
}

func (g *fakeManagedGateway) LinkManagedFeed(_ context.Context, pluginID, remoteKey string, feedID int64) error {
	g.links = append(g.links, fakeManagedLink{PluginID: pluginID, RemoteKey: remoteKey, FeedID: feedID})
	return nil
}

func (g *fakeManagedGateway) Capabilities(context.Context, string) (*plugin.SyncCapabilities, error) {
	return nil, nil
}

func (g *fakeManagedGateway) ManagedPluginID(context.Context, int64) (string, error) {
	return "src-a", nil
}

func (g *fakeManagedGateway) ManagedFeedUnavailableError(context.Context, int64) error {
	return g.unavailableErr
}

func (g *fakeManagedGateway) UnlinkManagedFeed(_ context.Context, feedID int64) error {
	g.unlinked = append(g.unlinked, feedID)
	return nil
}

func newManagedFeedService(ctrl *gomock.Controller, gw service.SyncSourceFeedGateway) (service.FeedService, *mock.MockFeedRepository, *mock.MockFolderRepository) {
	feeds := mock.NewMockFeedRepository(ctrl)
	folders := mock.NewMockFolderRepository(ctrl)
	svc := service.NewFeedService(feeds, folders, nil, nil, nil, nil, nil, nil)
	svc.WithSyncSourceFeedGateway(gw)
	return svc, feeds, folders
}

func TestManagedFeed_Add_CreatesLocalAfterRemote(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	gw := &fakeManagedGateway{
		policy: service.SyncSourceAddPolicy{Active: true, PluginID: "src-a", PluginName: "Source A"},
		createFn: func(_ plugin.SyncFeedCreateRequest) (service.SyncRemoteFeed, error) {
			return service.SyncRemoteFeed{
				PluginID:   "src-a",
				PluginName: "Source A",
				Feed: plugin.SyncFeed{
					Key:    "remote-1",
					URL:    "https://example.com/rss",
					Title:  "远端标题",
					Fields: map[string]string{"custom_field": "v"},
				},
			}, nil
		},
	}
	svc, feeds, _ := newManagedFeedService(ctrl, gw)

	feeds.EXPECT().FindByURL(gomock.Any(), "https://example.com/rss").Return(nil, nil)
	var captured model.Feed
	feeds.EXPECT().Create(gomock.Any(), gomock.Any()).DoAndReturn(
		func(_ context.Context, feed model.Feed) (model.Feed, error) {
			captured = feed
			feed.ID = 123
			return feed, nil
		},
	)

	created, err := svc.Add(context.Background(), "https://example.com/rss", nil, "覆盖标题", "article", false)
	require.NoError(t, err)
	require.Equal(t, model.FeedSourcePlugin, captured.SourceType)
	require.Equal(t, "远端标题", captured.Title)
	require.Equal(t, "https://example.com/rss", captured.URL)
	require.Equal(t, map[string]string{"custom_field": "v"}, captured.SyncFields)
	require.False(t, captured.IsR18)
	require.Equal(t, int64(123), created.ID)
	require.Equal(t, 1, gw.createCalls)
	require.Len(t, gw.links, 1)
	require.Equal(t, "remote-1", gw.links[0].RemoteKey)
	require.Equal(t, int64(123), gw.links[0].FeedID)
}

func TestManagedFeed_Add_RemoteFailureLeavesNoLocal(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	gw := &fakeManagedGateway{
		policy: service.SyncSourceAddPolicy{Active: true, PluginID: "src-a"},
		createFn: func(_ plugin.SyncFeedCreateRequest) (service.SyncRemoteFeed, error) {
			return service.SyncRemoteFeed{}, &service.SyncSourceError{Code: "upstream", Message: "上游不可用"}
		},
	}
	svc, feeds, _ := newManagedFeedService(ctrl, gw)

	feeds.EXPECT().FindByURL(gomock.Any(), "https://example.com/rss").Return(nil, nil)
	// Create 不得被调用（gomock 遇到未期望调用会直接失败）。

	_, err := svc.Add(context.Background(), "https://example.com/rss", nil, "", "article", false)
	require.Error(t, err)
	require.Contains(t, err.Error(), "上游不可用")
	require.Equal(t, 1, gw.createCalls)
	require.Empty(t, gw.links)
}

func TestManagedFeed_Update_RemoteSuccessUpdatesLocal(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	existing := model.Feed{ID: 123, SourceType: model.FeedSourcePlugin, URL: "https://example.com/rss", Title: "旧标题"}
	gw := &fakeManagedGateway{
		policy: service.SyncSourceAddPolicy{Active: true, PluginID: "src-a"},
		updateFn: func(_ model.Feed, _ plugin.SyncFeedUpdateRequest) (service.SyncRemoteFeed, error) {
			return service.SyncRemoteFeed{PluginID: "src-a", Feed: plugin.SyncFeed{
				Title:  "新标题",
				URL:    "https://example.com/rss",
				Fields: map[string]string{"custom_field": "new"},
			}}, nil
		},
	}
	svc, feeds, _ := newManagedFeedService(ctrl, gw)

	feeds.EXPECT().GetByID(gomock.Any(), int64(123)).Return(existing, nil).Times(1)
	feeds.EXPECT().GetByID(gomock.Any(), int64(123)).Return(model.Feed{ID: 123, Title: "新标题", SourceType: model.FeedSourcePlugin}, nil).Times(1)
	var captured model.Feed
	feeds.EXPECT().Update(gomock.Any(), gomock.Any()).DoAndReturn(
		func(_ context.Context, feed model.Feed) (model.Feed, error) {
			captured = feed
			return feed, nil
		},
	)

	updated, err := svc.UpdateFeed(context.Background(), service.FeedUpdateInput{
		ID:         123,
		Title:      "新标题",
		SyncFields: map[string]string{"custom_field": "new"},
	})
	require.NoError(t, err)
	require.Equal(t, "新标题", captured.Title)
	require.Equal(t, map[string]string{"custom_field": "new"}, captured.SyncFields)
	require.Equal(t, model.FeedSourcePlugin, captured.SourceType)
	require.Equal(t, "新标题", updated.Title)
	require.Equal(t, 1, gw.updateCalls)
}

func TestManagedFeed_Update_RemoteFailureKeepsLocal(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	existing := model.Feed{ID: 123, SourceType: model.FeedSourcePlugin, URL: "https://example.com/rss", Title: "旧标题"}
	gw := &fakeManagedGateway{
		policy: service.SyncSourceAddPolicy{Active: true, PluginID: "src-a"},
		updateFn: func(_ model.Feed, _ plugin.SyncFeedUpdateRequest) (service.SyncRemoteFeed, error) {
			return service.SyncRemoteFeed{}, &service.SyncSourceError{Code: "upstream", Message: "远端不可用"}
		},
	}
	svc, feeds, _ := newManagedFeedService(ctrl, gw)

	feeds.EXPECT().GetByID(gomock.Any(), int64(123)).Return(existing, nil)
	// feeds.Update 不得被调用（远端失败本地任何字段都不改）。

	_, err := svc.UpdateFeed(context.Background(), service.FeedUpdateInput{ID: 123, Title: "新标题"})
	require.Error(t, err)
	require.Contains(t, err.Error(), "远端不可用")
	require.Equal(t, 1, gw.updateCalls)
}

func TestManagedFeed_Delete_RemoteFailureKeepsLocal(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	existing := model.Feed{ID: 123, SourceType: model.FeedSourcePlugin, URL: "https://example.com/rss"}
	gw := &fakeManagedGateway{
		policy:   service.SyncSourceAddPolicy{Active: true, PluginID: "src-a"},
		deleteFn: func(model.Feed) error { return &service.SyncSourceError{Code: "upstream", Message: "远端不可达"} },
	}
	svc, feeds, _ := newManagedFeedService(ctrl, gw)

	feeds.EXPECT().GetByID(gomock.Any(), int64(123)).Return(existing, nil)
	// feeds.Delete 不得被调用（远端失败保留本地）。

	err := svc.Delete(context.Background(), 123)
	require.Error(t, err)
	require.Contains(t, err.Error(), "远端不可达")
	require.Equal(t, 1, gw.deleteCalls)
}

func TestManagedFeed_Delete_RemoteSuccessCleansLocalAndLink(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	existing := model.Feed{ID: 123, SourceType: model.FeedSourcePlugin, URL: "https://example.com/rss"}
	gw := &fakeManagedGateway{
		policy:   service.SyncSourceAddPolicy{Active: true, PluginID: "src-a"},
		deleteFn: func(model.Feed) error { return nil },
	}
	svc, feeds, _ := newManagedFeedService(ctrl, gw)

	feeds.EXPECT().GetByID(gomock.Any(), int64(123)).Return(existing, nil)
	feeds.EXPECT().Delete(gomock.Any(), int64(123)).Return(nil)

	err := svc.Delete(context.Background(), 123)
	require.NoError(t, err)
	require.Equal(t, 1, gw.deleteCalls)
	require.Equal(t, []int64{123}, gw.unlinked)
}

func TestManagedFeed_MoveToFolder_Success(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	existing := model.Feed{ID: 123, SourceType: model.FeedSourcePlugin, URL: "https://example.com/rss"}
	gw := &fakeManagedGateway{
		policy: service.SyncSourceAddPolicy{Active: true, PluginID: "src-a"},
		updateFn: func(_ model.Feed, _ plugin.SyncFeedUpdateRequest) (service.SyncRemoteFeed, error) {
			return service.SyncRemoteFeed{Feed: plugin.SyncFeed{Folder: ""}}, nil
		},
	}
	svc, feeds, folders := newManagedFeedService(ctrl, gw)

	target := int64(77)
	feeds.EXPECT().GetByID(gomock.Any(), int64(123)).Return(existing, nil)
	folders.EXPECT().GetByID(gomock.Any(), target).Return(model.Folder{ID: target, Name: "科技", Type: "article"}, nil)
	feeds.EXPECT().Update(gomock.Any(), gomock.Any()).DoAndReturn(
		func(_ context.Context, feed model.Feed) (model.Feed, error) { return feed, nil },
	)

	updated, err := svc.MoveToFolder(context.Background(), 123, &target)
	require.NoError(t, err)
	require.Equal(t, &target, updated.FolderID)
	require.Equal(t, 1, gw.updateCalls)
}

func TestManagedFeed_MoveToFolder_NestedReject(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	existing := model.Feed{ID: 123, SourceType: model.FeedSourcePlugin, URL: "https://example.com/rss"}
	gw := &fakeManagedGateway{
		policy:      service.SyncSourceAddPolicy{Active: true, PluginID: "src-a"},
		validateErr: &service.SyncSourceError{Code: "invalid", Message: "同步源「Source A」不支持嵌套文件夹，请选择顶层文件夹"},
	}
	svc, feeds, folders := newManagedFeedService(ctrl, gw)

	target := int64(77)
	feeds.EXPECT().GetByID(gomock.Any(), int64(123)).Return(existing, nil)
	folders.EXPECT().GetByID(gomock.Any(), target).Return(model.Folder{ID: target, Name: "嵌套", ParentID: &target, Type: "article"}, nil)
	// 远端/本地都不改动：Update 不得被调用。

	_, err := svc.MoveToFolder(context.Background(), 123, &target)
	require.Error(t, err)
	require.Contains(t, err.Error(), "不支持嵌套文件夹")
	require.Zero(t, gw.updateCalls)
}

func TestManagedFeed_MoveToFolder_RootRejectedByRemote(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	existing := model.Feed{ID: 123, SourceType: model.FeedSourcePlugin, URL: "https://example.com/rss"}
	gw := &fakeManagedGateway{
		policy: service.SyncSourceAddPolicy{Active: true, PluginID: "src-a"},
		updateFn: func(_ model.Feed, _ plugin.SyncFeedUpdateRequest) (service.SyncRemoteFeed, error) {
			return service.SyncRemoteFeed{}, &service.SyncSourceError{Code: "invalid", Message: "同步源不允许根目录，请选择文件夹"}
		},
	}
	svc, feeds, _ := newManagedFeedService(ctrl, gw)

	// 移动到根目录：folderID=nil，本地不先改；远端拒绝则保留原文件夹。
	feeds.EXPECT().GetByID(gomock.Any(), int64(123)).Return(existing, nil)
	// Update 不得被调用。

	_, err := svc.MoveToFolder(context.Background(), 123, nil)
	require.Error(t, err)
	require.Contains(t, err.Error(), "根目录")
	require.Equal(t, 1, gw.updateCalls)
}

func TestManagedFeed_UpdateURL_Success(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	existing := model.Feed{ID: 123, SourceType: model.FeedSourcePlugin, URL: "https://example.com/old.xml"}
	gw := &fakeManagedGateway{
		policy: service.SyncSourceAddPolicy{Active: true, PluginID: "src-a"},
		updateFn: func(_ model.Feed, _ plugin.SyncFeedUpdateRequest) (service.SyncRemoteFeed, error) {
			return service.SyncRemoteFeed{Feed: plugin.SyncFeed{URL: "https://example.com/new.xml"}}, nil
		},
	}
	svc, feeds, _ := newManagedFeedService(ctrl, gw)

	feeds.EXPECT().GetByID(gomock.Any(), int64(123)).Return(existing, nil)
	feeds.EXPECT().FindByURL(gomock.Any(), "https://example.com/new.xml").Return(nil, nil)
	feeds.EXPECT().Update(gomock.Any(), gomock.Any()).DoAndReturn(
		func(_ context.Context, feed model.Feed) (model.Feed, error) { return feed, nil },
	)

	updated, err := svc.UpdateURL(context.Background(), 123, "https://example.com/new.xml")
	require.NoError(t, err)
	require.Equal(t, "https://example.com/new.xml", updated.URL)
}

func TestManagedFeed_UpdateURL_LocalConflict(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	existing := model.Feed{ID: 123, SourceType: model.FeedSourcePlugin, URL: "https://example.com/old.xml"}
	occupied := model.Feed{ID: 999, SourceType: model.FeedSourceRSS, URL: "https://example.com/occupied.xml"}
	gw := &fakeManagedGateway{
		policy: service.SyncSourceAddPolicy{Active: true, PluginID: "src-a"},
		updateFn: func(model.Feed, plugin.SyncFeedUpdateRequest) (service.SyncRemoteFeed, error) {
			return service.SyncRemoteFeed{}, nil
		},
	}
	svc, feeds, _ := newManagedFeedService(ctrl, gw)

	feeds.EXPECT().GetByID(gomock.Any(), int64(123)).Return(existing, nil)
	feeds.EXPECT().FindByURL(gomock.Any(), "https://example.com/occupied.xml").Return(&occupied, nil)
	// 本地冲突直接返回，不调远端、不更新本地。

	_, err := svc.UpdateURL(context.Background(), 123, "https://example.com/occupied.xml")
	require.Error(t, err)
	var conflict *service.FeedURLConflictError
	require.ErrorAs(t, err, &conflict)
	require.Equal(t, int64(999), conflict.Feed.ID)
	require.Zero(t, gw.updateCalls)
}

func TestManagedFeed_UpdateURL_RemoteFailureKeepsLocal(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	existing := model.Feed{ID: 123, SourceType: model.FeedSourcePlugin, URL: "https://example.com/old.xml"}
	gw := &fakeManagedGateway{
		policy: service.SyncSourceAddPolicy{Active: true, PluginID: "src-a"},
		updateFn: func(_ model.Feed, _ plugin.SyncFeedUpdateRequest) (service.SyncRemoteFeed, error) {
			return service.SyncRemoteFeed{}, &service.SyncSourceError{Code: "upstream", Message: "远端不可达"}
		},
	}
	svc, feeds, _ := newManagedFeedService(ctrl, gw)

	feeds.EXPECT().GetByID(gomock.Any(), int64(123)).Return(existing, nil)
	feeds.EXPECT().FindByURL(gomock.Any(), "https://example.com/new.xml").Return(nil, nil)
	// Update 不得被调用。

	_, err := svc.UpdateURL(context.Background(), 123, "https://example.com/new.xml")
	require.Error(t, err)
	require.Contains(t, err.Error(), "远端不可达")
	require.Equal(t, 1, gw.updateCalls)
}

func TestManagedFeed_DeleteBatch_Mixed(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	local := model.Feed{ID: 1, SourceType: model.FeedSourceRSS, URL: "https://example.com/local.xml"}
	managedOK := model.Feed{ID: 2, SourceType: model.FeedSourcePlugin, URL: "https://example.com/ok.xml"}
	managedFail := model.Feed{ID: 3, SourceType: model.FeedSourcePlugin, URL: "https://example.com/fail.xml"}
	gw := &fakeManagedGateway{
		policy: service.SyncSourceAddPolicy{Active: true, PluginID: "src-a"},
		deleteFn: func(f model.Feed) error {
			if f.ID == 3 {
				return &service.SyncSourceError{Code: "upstream", Message: "远端不可达"}
			}
			return nil
		},
	}
	svc, feeds, _ := newManagedFeedService(ctrl, gw)

	feeds.EXPECT().GetByIDs(gomock.Any(), []int64{1, 2, 3}).Return([]model.Feed{local, managedOK, managedFail}, nil)
	// 远端成功的 2 与本地 1 一起落本地批次；远端失败的 3 保留本地。
	feeds.EXPECT().DeleteBatch(gomock.Any(), []int64{1, 2}).Return(int64(2), nil)

	err := svc.DeleteBatch(context.Background(), []int64{1, 2, 3})
	require.Error(t, err)
	require.Contains(t, err.Error(), "远端不可达")
	require.Equal(t, []int64{1, 2}, gw.unlinked)
}

func TestManagedFeed_Update_PluginUnavailable_LocalFieldsOnly(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	existing := model.Feed{
		ID:         123,
		SourceType: model.FeedSourcePlugin,
		URL:        "https://example.com/rss",
		Title:      "旧标题",
		SyncFields: map[string]string{"rule": "keep"},
	}
	gw := &fakeManagedGateway{
		unavailableErr: &service.SyncSourceError{Code: "disabled", Message: "同步源插件「Source A」已停用"},
	}
	svc, feeds, _ := newManagedFeedService(ctrl, gw)

	feeds.EXPECT().GetByID(gomock.Any(), int64(123)).Return(existing, nil).Times(2)
	var captured model.Feed
	feeds.EXPECT().Update(gomock.Any(), gomock.Any()).DoAndReturn(
		func(_ context.Context, feed model.Feed) (model.Feed, error) {
			captured = feed
			return feed, nil
		},
	)

	reminder := "本地提示"
	sameURL := existing.URL
	sameFields := map[string]string{"rule": "keep"}
	_, err := svc.UpdateFeed(context.Background(), service.FeedUpdateInput{
		ID:                    123,
		Title:                 "旧标题",
		URL:                   &sameURL,
		SyncFields:            sameFields,
		SummaryPromptReminder: &reminder,
	})
	require.NoError(t, err)
	require.Zero(t, gw.updateCalls, "插件停用时不应调远端更新")
	require.NotNil(t, captured.SummaryPromptReminder)
	require.Equal(t, "本地提示", *captured.SummaryPromptReminder)
	require.Equal(t, "旧标题", captured.Title)
	require.Equal(t, map[string]string{"rule": "keep"}, captured.SyncFields)
}

func TestManagedFeed_Update_PluginUnavailable_RemoteFieldRejected(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	existing := model.Feed{ID: 123, SourceType: model.FeedSourcePlugin, URL: "https://example.com/rss", Title: "旧标题"}
	gw := &fakeManagedGateway{
		unavailableErr: &service.SyncSourceError{Code: "disabled", Message: "同步源插件「Source A」已停用"},
	}
	svc, feeds, _ := newManagedFeedService(ctrl, gw)

	feeds.EXPECT().GetByID(gomock.Any(), int64(123)).Return(existing, nil)
	// feeds.Update 与远端 update 都不得被调用。

	_, err := svc.UpdateFeed(context.Background(), service.FeedUpdateInput{ID: 123, Title: "新标题"})
	require.Error(t, err)
	var syncErr *service.SyncSourceError
	require.ErrorAs(t, err, &syncErr)
	require.Equal(t, "disabled", syncErr.Code)
	require.Contains(t, syncErr.Message, "Source A")
	require.Contains(t, syncErr.Message, "无法修改标题")
	require.Contains(t, syncErr.Message, "请先启用")
	require.Zero(t, gw.updateCalls)
}

func TestManagedFeed_Delete_PluginUnavailable_BlockedWithHint(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	existing := model.Feed{ID: 123, SourceType: model.FeedSourcePlugin, URL: "https://example.com/rss"}
	gw := &fakeManagedGateway{
		unavailableErr: &service.SyncSourceError{Code: "disabled", Message: "同步源插件「Source A」已停用"},
	}
	svc, feeds, _ := newManagedFeedService(ctrl, gw)

	feeds.EXPECT().GetByID(gomock.Any(), int64(123)).Return(existing, nil)
	// feeds.Delete 不得被调用，避免插件停用期间静默删本地留下远端残留。

	err := svc.Delete(context.Background(), 123)
	require.Error(t, err)
	require.Contains(t, err.Error(), "Source A")
	require.Contains(t, err.Error(), "无法删除该订阅")
	require.Contains(t, err.Error(), "请先启用")
	require.Zero(t, gw.deleteCalls)
}

func TestManagedFeed_DeleteBatch_PluginUnavailable_KeepsManagedDeletesLocal(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	local := model.Feed{ID: 1, SourceType: model.FeedSourceRSS, URL: "https://example.com/local.xml"}
	managed := model.Feed{ID: 2, SourceType: model.FeedSourcePlugin, URL: "https://example.com/managed.xml"}
	gw := &fakeManagedGateway{
		unavailableErr: &service.SyncSourceError{Code: "disabled", Message: "同步源插件「Source A」已停用"},
	}
	svc, feeds, _ := newManagedFeedService(ctrl, gw)

	feeds.EXPECT().GetByIDs(gomock.Any(), []int64{1, 2}).Return([]model.Feed{local, managed}, nil)
	feeds.EXPECT().DeleteBatch(gomock.Any(), []int64{1}).Return(int64(1), nil)

	err := svc.DeleteBatch(context.Background(), []int64{1, 2})
	require.Error(t, err)
	require.Contains(t, err.Error(), "无法删除该订阅")
	require.Contains(t, err.Error(), "请先启用")
	require.Zero(t, gw.deleteCalls)
	require.Equal(t, []int64{1}, gw.unlinked, "只清理已删本地订阅的映射，停用的托管订阅映射保留")
}

func TestManagedFeed_MoveToFolder_PluginUnavailable_BlockedWithHint(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	existing := model.Feed{ID: 123, SourceType: model.FeedSourcePlugin, URL: "https://example.com/rss"}
	gw := &fakeManagedGateway{
		unavailableErr: &service.SyncSourceError{Code: "disabled", Message: "同步源插件「Source A」已停用"},
	}
	svc, feeds, _ := newManagedFeedService(ctrl, gw)
	target := int64(77)
	feeds.EXPECT().GetByID(gomock.Any(), int64(123)).Return(existing, nil)
	// folders.GetByID / feeds.Update / 远端 update 都不得被调用。

	_, err := svc.MoveToFolder(context.Background(), 123, &target)
	require.Error(t, err)
	require.Contains(t, err.Error(), "无法移动订阅所属文件夹")
	require.Contains(t, err.Error(), "请先启用")
	require.Zero(t, gw.updateCalls)
}

func TestManagedFeed_UpdateURL_PluginUnavailable_BlockedWithHint(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	existing := model.Feed{ID: 123, SourceType: model.FeedSourcePlugin, URL: "https://example.com/old.xml"}
	gw := &fakeManagedGateway{
		unavailableErr: &service.SyncSourceError{Code: "disabled", Message: "同步源插件「Source A」已停用"},
	}
	svc, feeds, _ := newManagedFeedService(ctrl, gw)
	feeds.EXPECT().GetByID(gomock.Any(), int64(123)).Return(existing, nil)

	_, err := svc.UpdateURL(context.Background(), 123, "https://example.com/new.xml")
	require.Error(t, err)
	require.Contains(t, err.Error(), "无法修改订阅地址")
	require.Contains(t, err.Error(), "请先启用")
	require.Zero(t, gw.updateCalls)
}

func TestManagedFeed_AddWithoutFetch_PluginBranch(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	gw := &fakeManagedGateway{
		policy: service.SyncSourceAddPolicy{Active: true, PluginID: "src-a", PluginName: "Source A"},
		createFn: func(_ plugin.SyncFeedCreateRequest) (service.SyncRemoteFeed, error) {
			return service.SyncRemoteFeed{PluginID: "src-a", Feed: plugin.SyncFeed{
				Key:    "remote-1",
				URL:    "https://example.com/feed.xml",
				Fields: map[string]string{"custom_field": "v"},
			}}, nil
		},
	}
	svc, feeds, _ := newManagedFeedService(ctrl, gw)

	feeds.EXPECT().FindByURL(gomock.Any(), "https://example.com/feed.xml").Return(nil, nil).Times(2)
	feeds.EXPECT().Create(gomock.Any(), gomock.Any()).DoAndReturn(
		func(_ context.Context, feed model.Feed) (model.Feed, error) {
			feed.ID = 123
			return feed, nil
		},
	)

	created, isNew, err := svc.AddWithoutFetch(context.Background(), "https://example.com/feed.xml", nil, "", "article")
	require.NoError(t, err)
	require.True(t, isNew)
	require.Equal(t, model.FeedSourcePlugin, created.SourceType)
	require.Equal(t, map[string]string{"custom_field": "v"}, created.SyncFields)
	require.Equal(t, 1, gw.createCalls)
}

func TestManagedFeed_AddWithoutFetch_NestedReject(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	gw := &fakeManagedGateway{
		policy:      service.SyncSourceAddPolicy{Active: true, PluginID: "src-a"},
		validateErr: &service.SyncSourceError{Code: "invalid", Message: "同步源「Source A」不支持嵌套文件夹，请选择顶层文件夹"},
	}
	svc, feeds, folders := newManagedFeedService(ctrl, gw)

	target := int64(77)
	feeds.EXPECT().FindByURL(gomock.Any(), "https://example.com/feed.xml").Return(nil, nil)
	folders.EXPECT().GetByID(gomock.Any(), target).Return(model.Folder{ID: target, Name: "嵌套", Type: "article"}, nil)
	// 校验失败：不落本地订阅。

	_, _, err := svc.AddWithoutFetch(context.Background(), "https://example.com/feed.xml", &target, "", "article")
	require.Error(t, err)
	require.Contains(t, err.Error(), "不支持嵌套文件夹")
	require.Zero(t, gw.createCalls)
}

func TestManagedFeed_Add_FolderTypeAdopted(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	gw := &fakeManagedGateway{
		policy: service.SyncSourceAddPolicy{Active: true, PluginID: "src-a"},
		createFn: func(_ plugin.SyncFeedCreateRequest) (service.SyncRemoteFeed, error) {
			return service.SyncRemoteFeed{PluginID: "src-a", Feed: plugin.SyncFeed{Key: "remote-1", URL: "https://example.com/feed.xml"}}, nil
		},
	}
	svc, feeds, folders := newManagedFeedService(ctrl, gw)

	target := int64(77)
	folders.EXPECT().GetByID(gomock.Any(), target).Return(model.Folder{ID: target, Name: "视频", Type: "video"}, nil)
	feeds.EXPECT().FindByURL(gomock.Any(), "https://example.com/feed.xml").Return(nil, nil)
	var captured model.Feed
	feeds.EXPECT().Create(gomock.Any(), gomock.Any()).DoAndReturn(
		func(_ context.Context, feed model.Feed) (model.Feed, error) {
			captured = feed
			feed.ID = 123
			return feed, nil
		},
	)

	// 请求类型是 article，但所选文件夹是 video：本地 Type 跟随文件夹，避免不可见。
	created, err := svc.Add(context.Background(), "https://example.com/feed.xml", &target, "", "article", false)
	require.NoError(t, err)
	require.Equal(t, "video", captured.Type)
	require.Equal(t, "video", created.Type)
}
