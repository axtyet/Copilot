package service_test

import (
	"bytes"
	"context"
	"encoding/json"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	mock_repo "krss/backend/internal/repository/mock"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"

	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"
)

// bulkEventCapture 捕获宿主事件总线发出的事件（外部测试包用，等价于内部测试里的 captureEventPublisher）。
type bulkEventCapture struct {
	mu     sync.Mutex
	events []plugin.Event
}

func (c *bulkEventCapture) Publish(name string, payload any) {
	c.mu.Lock()
	defer c.mu.Unlock()
	raw, _ := json.Marshal(payload)
	c.events = append(c.events, plugin.Event{Name: name, Payload: raw})
}

func (c *bulkEventCapture) Active() bool { return true }

func (c *bulkEventCapture) take() []plugin.Event {
	c.mu.Lock()
	defer c.mu.Unlock()
	out := append([]plugin.Event(nil), c.events...)
	c.events = nil
	return out
}

// bulkEvents 从捕获列表里挑出指定事件名。
func bulkEvents(events []plugin.Event, name string) []plugin.Event {
	var out []plugin.Event
	for _, e := range events {
		if e.Name == name {
			out = append(out, e)
		}
	}
	return out
}

// TestOPMLImport_EmitsBulkChangedEvent OPML 导入完成后只发一次 entries.bulk_changed 汇总事件，
// 载荷 Op=opml_import、Count=本次新建订阅条数、Source=opml；不逐条 entry.created。
func TestOPMLImport_EmitsBulkChangedEvent(t *testing.T) {
	ctrl := gomock.NewController(t)
	defer ctrl.Finish()

	folderRepo := mock_repo.NewMockFolderRepository(ctrl)
	folderService := &folderServiceStub{nextID: 10}
	feedService := &feedServiceStub{nextID: 100}
	refreshSvc := &refreshServiceStub{done: make(chan []int64, 1)}
	iconSvc := &iconServiceStub{done: make(chan struct{}, 1)}
	folderRepo.EXPECT().FindByName(gomock.Any(), "Tech", (*int64)(nil)).Return(nil, nil)

	pub := &bulkEventCapture{}
	service.SetPluginEventBus(pub)
	t.Cleanup(func() { service.SetPluginEventBus(nil) })

	svc := service.NewOPMLService(folderService, feedService, refreshSvc, iconSvc, folderRepo, nil)
	result, err := svc.Import(context.Background(), strings.NewReader(sampleOPML), nil)
	require.NoError(t, err)

	events := bulkEvents(pub.take(), plugin.EventEntriesBulkChanged)
	require.Len(t, events, 1, "只发一次汇总事件，不逐条发")

	var payload plugin.EventEntriesBulkChangedPayload
	require.NoError(t, json.Unmarshal(events[0].Payload, &payload))
	require.Equal(t, "opml_import", payload.Op)
	require.Equal(t, result.FeedsCreated, payload.Count)
	require.Equal(t, "opml", payload.Source)

	// 排空后台刷新 / 图标回填 goroutine，避免测试泄漏。
	select {
	case <-refreshSvc.done:
	case <-time.After(500 * time.Millisecond):
		t.Fatal("expected refresh to run")
	}
	select {
	case <-iconSvc.done:
	case <-time.After(500 * time.Millisecond):
		t.Fatal("expected icon backfill to run")
	}
}

// TestBackupImport_EmitsBulkChangedEvent 备份恢复完成后只发一次 entries.bulk_changed 汇总事件，
// 载荷 Op=backup_restore、Count=本次新建订阅条数、Source=backup。
func TestBackupImport_EmitsBulkChangedEvent(t *testing.T) {
	ctx := context.Background()

	srcDB := testutil.NewTestDB(t)
	srcFolders := repository.NewFolderRepository(srcDB)
	srcFeeds := repository.NewFeedRepository(srcDB)
	srcSettings := repository.NewSettingsRepository(srcDB)
	srcPlugins := repository.NewPluginRepository(srcDB)
	srcMCP := repository.NewMCPServerRepository(srcDB)
	_, err := srcFeeds.Create(ctx, model.Feed{
		Title:      "A",
		URL:        "https://a.example.com/rss",
		Type:       "article",
		SourceType: model.FeedSourceRSS,
	})
	require.NoError(t, err)

	exporter := service.NewBackupService(srcFolders, srcFeeds, srcSettings, srcPlugins, srcMCP, repository.NewPluginDataRepository(srcDB))
	payload, err := exporter.Export(ctx)
	require.NoError(t, err)

	dstDB := testutil.NewTestDB(t)
	dstFolders := repository.NewFolderRepository(dstDB)
	dstFeeds := repository.NewFeedRepository(dstDB)
	dstSettings := repository.NewSettingsRepository(dstDB)
	dstPlugins := repository.NewPluginRepository(dstDB)
	dstMCP := repository.NewMCPServerRepository(dstDB)

	pub := &bulkEventCapture{}
	service.SetPluginEventBus(pub)
	t.Cleanup(func() { service.SetPluginEventBus(nil) })

	importer := service.NewBackupService(dstFolders, dstFeeds, dstSettings, dstPlugins, dstMCP, repository.NewPluginDataRepository(dstDB))
	result, err := importer.Import(ctx, bytes.NewReader(payload))
	require.NoError(t, err)

	events := bulkEvents(pub.take(), plugin.EventEntriesBulkChanged)
	require.Len(t, events, 1, "只发一次汇总事件，不逐条发")

	var bp plugin.EventEntriesBulkChangedPayload
	require.NoError(t, json.Unmarshal(events[0].Payload, &bp))
	require.Equal(t, "backup_restore", bp.Op)
	require.Equal(t, result.FeedsCreated, bp.Count)
	require.Equal(t, "backup", bp.Source)
}
