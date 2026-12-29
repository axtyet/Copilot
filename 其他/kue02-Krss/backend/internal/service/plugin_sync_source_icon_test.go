package service_test

import (
	"context"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"errors"
	"testing"
	"time"

	"github.com/stretchr/testify/require"
	"go.uber.org/mock/gomock"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"

	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
	servicemock "krss/backend/internal/service/mock"
)

func newSyncIconTestEnv(t *testing.T, icons service.IconService) (*syncTestEnv, *fakeSyncPlugin) {
	t.Helper()
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	feeds := repository.NewFeedRepository(db)
	folders := repository.NewFolderRepository(db)
	entries := repository.NewEntryRepository(db)
	settings := repository.NewSettingsRepository(db)
	require.NoError(t, settings.Set(ctx, syncProviderKey, `{"kind":"sync.source","pluginId":"`+syncTestPluginID+`","id":"`+syncTestProviderID+`"}`))
	fake := &fakeSyncPlugin{}
	refresh := service.NewRefreshService(feeds, entries, nil, nil, nil, nil, nil, nil)
	deps := service.SyncSourceDeps{
		Plugins:  fake,
		Settings: settings,
		Sync:     repository.NewPluginSyncRepository(db),
		Feeds:    feeds,
		Folders:  folders,
		Entries:  entries,
		Refresh:  refresh,
		Icons:    icons,
	}
	svc := service.NewSyncSourceService(deps,
		service.WithSyncSourceAutoCooldown(0),
		service.WithSyncSourceFlushDebounce(time.Hour),
	)
	return &syncTestEnv{
		db:       db,
		syncRepo: repository.NewPluginSyncRepository(db),
		feeds:    feeds,
		folders:  folders,
		entries:  entries,
		settings: settings,
		plugin:   fake,
		svc:      svc,
	}, fake
}

func TestSyncSource_RemoteIconSyncCacheAndRemoval(t *testing.T) {
	ctx := context.Background()
	ctrl := gomock.NewController(t)
	icons := servicemock.NewMockIconService(ctrl)
	env, fake := newSyncIconTestEnv(t, icons)

	data := remoteTestPNG(t)
	sum := sha256.Sum256(data)
	hash := hex.EncodeToString(sum[:8])
	filename := "remote-" + hash + ".png"
	iconPath := filename

	// 第一轮：插件携带图标数据，宿主落盘并写入 feeds.icon_path；请求里尚无已落盘哈希。
	icons.EXPECT().SaveRemoteIcon(gomock.Any(), hash, "image/png", data).DoAndReturn(
		func(feedID int64, _ string, _ string, _ []byte) (string, error) {
			require.Positive(t, feedID)
			return filename, nil
		})
	fake.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		require.Empty(t, req.IconHashes)
		return syncResp(plugin.SyncPullResult{
			NextCursor:   "c1",
			Done:         true,
			ReplaceFeeds: true,
			Feeds: []plugin.SyncFeed{{
				Key:          "f1",
				URL:          "https://example.com/feed.xml",
				SiteURL:      "https://example.com/",
				Title:        "Feed One",
				IconHash:     hash,
				IconMimeType: "image/png",
				IconData:     base64.StdEncoding.EncodeToString(data),
			}},
		}), nil
	})
	_, err := env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)
	list, err := env.feeds.List(ctx, nil)
	require.NoError(t, err)
	require.Len(t, list, 1)
	require.NotNil(t, list[0].IconPath)
	require.Equal(t, filename, *list[0].IconPath)
	feedID := list[0].ID

	// 第二轮：宿主把已落盘哈希随 pull 请求下发；插件只回 IconHash 不重复带数据，图标保持不变。
	icons.EXPECT().RemoteIconHash(iconPath).Return(hash)
	fake.setHandler(func(_ context.Context, req plugin.SyncRequest) (plugin.SyncResponse, error) {
		require.Equal(t, hash, req.IconHashes["f1"], "宿主应下发已落盘图标 hash 供插件跳过重复传输")
		return syncResp(plugin.SyncPullResult{
			NextCursor:   "c2",
			Done:         true,
			ReplaceFeeds: true,
			Feeds: []plugin.SyncFeed{{
				Key:      "f1",
				URL:      "https://example.com/feed.xml",
				SiteURL:  "https://example.com/",
				Title:    "Feed One",
				IconHash: hash,
			}},
		}), nil
	})
	_, err = env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)
	list, _ = env.feeds.List(ctx, nil)
	require.NotNil(t, list[0].IconPath)
	require.Equal(t, filename, *list[0].IconPath)

	// 第三轮：远端移除图标 -> 清理远端 icon_path 并回落 favicon 异步抓取。
	icons.EXPECT().RemoteIconHash(iconPath).Return(hash)
	icons.EXPECT().EnqueueIconFetch(feedID, "", "https://example.com/").Times(1)
	fake.setHandler(func(_ context.Context, _ plugin.SyncRequest) (plugin.SyncResponse, error) {
		return syncResp(plugin.SyncPullResult{
			NextCursor:   "c3",
			Done:         true,
			ReplaceFeeds: true,
			Feeds: []plugin.SyncFeed{{
				Key:     "f1",
				URL:     "https://example.com/feed.xml",
				SiteURL: "https://example.com/",
				Title:   "Feed One",
			}},
		}), nil
	})
	_, err = env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err)
	list, _ = env.feeds.List(ctx, nil)
	require.True(t, list[0].IconPath == nil || *list[0].IconPath == "", "远端无图标时必须清掉旧远端图标回落 favicon")
	state, err := env.syncRepo.GetState(ctx, syncTestPluginID)
	require.NoError(t, err)
	require.Empty(t, state.LastError)
}

func TestSyncSource_InvalidRemoteIconDoesNotFailSync(t *testing.T) {
	ctx := context.Background()
	ctrl := gomock.NewController(t)
	icons := servicemock.NewMockIconService(ctrl)
	env, fake := newSyncIconTestEnv(t, icons)

	badData := []byte("not-an-image")
	sum := sha256.Sum256(badData)
	hash := hex.EncodeToString(sum[:8])
	icons.EXPECT().SaveRemoteIcon(gomock.Any(), hash, "image/png", badData).Return("", errors.New("not image"))
	icons.EXPECT().EnqueueIconFetch(gomock.Any(), "", "https://example.com/").Times(1)
	fake.setHandler(func(_ context.Context, _ plugin.SyncRequest) (plugin.SyncResponse, error) {
		return syncResp(plugin.SyncPullResult{
			NextCursor:   "c1",
			Done:         true,
			ReplaceFeeds: true,
			Feeds: []plugin.SyncFeed{{
				Key:          "f1",
				URL:          "https://example.com/feed.xml",
				SiteURL:      "https://example.com/",
				Title:        "Feed One",
				IconHash:     hash,
				IconMimeType: "image/png",
				IconData:     base64.StdEncoding.EncodeToString(badData),
			}},
			Entries: []plugin.SyncEntry{{
				Key: "e1", FeedKey: "f1", URL: "https://example.com/1", Title: "One", Content: "body",
			}},
		}), nil
	})
	_, err := env.svc.SyncIfConfigured(ctx)
	require.NoError(t, err, "图标被拒绝不得让整轮同步失败")
	list, err := env.feeds.List(ctx, nil)
	require.NoError(t, err)
	require.Len(t, list, 1)
	require.Nil(t, list[0].IconPath)
	state, err := env.syncRepo.GetState(ctx, syncTestPluginID)
	require.NoError(t, err)
	require.Empty(t, state.LastError)
	require.Contains(t, state.LastWarning, "图标无效")
	entries, err := env.entries.List(ctx, repository.EntryListFilter{FeedID: &list[0].ID})
	require.NoError(t, err)
	require.Len(t, entries, 1, "订阅条目同步不受图标失败影响")
}

func TestFeedSyncSources_ResolvePluginLabelAndIcon(t *testing.T) {
	ctx := context.Background()
	ctrl := gomock.NewController(t)
	icons := servicemock.NewMockIconService(ctrl)
	env, _ := newSyncIconTestEnv(t, icons)

	// 直接种一条插件订阅和同步源映射，验证 Feed API 展示信息解析自插件元信息。
	feedID := seedSyncFeed(t, env.db, model.Feed{Title: "Managed", URL: "https://example.com/feed.xml", SourceType: model.FeedSourcePlugin})
	require.NoError(t, env.syncRepo.UpsertFeedLink(ctx, syncTestPluginID, "f1", feedID, time.Now().UTC().Format(time.RFC3339)))

	// 用真实注册表注册一个声明 icon/label 的 sync.source 插件，确认 label/icon 动态解析而非写死。
	reg := plugin.NewRegistry()
	require.NoError(t, reg.Register(&fakeSyncRegistryPlugin{
		meta: plugin.Meta{ID: syncTestPluginID, Name: "Miniflux 同步", Version: "0.1.1", Icon: "miniflux", Permissions: []string{plugin.PermissionSyncSource}},
		providers: []plugin.ProviderDescriptor{{
			Kind: plugin.CapabilityKeySyncSource, ID: syncTestProviderID, Label: "Miniflux",
		}},
	}))
	require.True(t, reg.SetEnabled(syncTestPluginID, true))
	svc := service.NewSyncSourceService(service.SyncSourceDeps{
		Plugins:  env.plugin,
		Registry: reg,
		Settings: env.settings,
		Sync:     env.syncRepo,
		Feeds:    env.feeds,
		Folders:  env.folders,
		Entries:  env.entries,
		Icons:    icons,
	})
	resolver, ok := svc.(service.FeedSyncSourceResolver)
	require.True(t, ok)
	infos := resolver.FeedSyncSources(ctx, []int64{feedID})
	require.Equal(t, service.FeedSyncSourceInfo{
		PluginID: syncTestPluginID,
		Label:    "Miniflux",
		Icon:     "miniflux",
	}, infos[feedID])
}

type fakeSyncRegistryPlugin struct {
	meta      plugin.Meta
	providers []plugin.ProviderDescriptor
}

func (p *fakeSyncRegistryPlugin) Meta() plugin.Meta                          { return p.meta }
func (p *fakeSyncRegistryPlugin) Actions() []plugin.Action                   { return nil }
func (p *fakeSyncRegistryPlugin) SettingsSections() []plugin.SettingsSection { return nil }
func (p *fakeSyncRegistryPlugin) EntryProcessors() []plugin.EntryProcessor   { return nil }
func (p *fakeSyncRegistryPlugin) FetchClassifiers() []plugin.FetchClassifier { return nil }
func (p *fakeSyncRegistryPlugin) Providers() []plugin.ProviderDescriptor     { return p.providers }
