package service_test

import (
	"context"
	"encoding/json"
	"errors"
	"net/http"
	"net/http/httptest"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
	"krss/backend/pkg/network"
)

func findFavoriteByTitle(items []model.Favorite, title string) bool {
	for _, item := range items {
		if item.Title == title {
			return true
		}
	}
	return false
}

func TestFavoriteService_PublicPartialRouteFailurePreventsCleanupAndKeepsSourceError(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	var folderFail atomic.Bool
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/x/web-interface/card":
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"code":0,"data":{"card":{"name":"测试UP","face":"https://i0.hdslb.com/face.jpg"}}}`))
		case "/x/v3/fav/folder/created/list-all":
			w.Header().Set("Content-Type", "application/json")
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 0,
				"data": map[string]any{"list": []map[string]any{
					{"id": 101, "title": "大AI", "media_count": 2},
					{"id": 102, "title": "会失败的收藏夹", "media_count": 1},
				}},
			})
		case "/x/v3/fav/resource/list":
			if r.URL.Query().Get("media_id") == "102" {
				if folderFail.Load() {
					http.Error(w, "upstream fail", http.StatusServiceUnavailable)
					return
				}
				w.Header().Set("Content-Type", "application/json")
				_ = json.NewEncoder(w).Encode(map[string]any{
					"code": 0,
					"data": map[string]any{
						"info":     map[string]any{"title": "会失败的收藏夹"},
						"medias":   []map[string]any{bilibiliMediaJSON(1003, "BV1aa411c7mC", "第二个收藏夹视频", 1700000300)},
						"has_more": false,
					},
				})
				return
			}
			w.Header().Set("Content-Type", "application/json")
			medias := []map[string]any{
				bilibiliMediaJSON(1001, "BV1aa411c7mA", "收藏夹视频1", 1700000100),
				bilibiliMediaJSON(1002, "BV1aa411c7mB", "收藏夹视频2", 1700000200),
			}
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 0,
				"data": map[string]any{
					"info":     map[string]any{"title": "大AI"},
					"medias":   medias,
					"has_more": false,
				},
			})
		case "/bilibili/user/like/12345":
			http.Error(w, "like route must not be requested", http.StatusInternalServerError)
		case "/bilibili/user/fav/12345":
			http.Error(w, "should not be requested", http.StatusInternalServerError)
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()
	require.NoError(t, settingsRepo.Set(ctx, "plugin.rsshub.base_url", server.URL))

	svc := service.NewFavoriteService(
		favRepo, settingsRepo, credService,
		network.NewClientFactoryForTest(server.Client()),
	).WithBilibiliAPIBase(server.URL)

	account, err := svc.AddPublicAccount(ctx, "", "https://space.bilibili.com/12345", "")
	require.NoError(t, err)

	first, err := svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Len(t, first, 1)
	require.Empty(t, first[0].Error)
	require.False(t, first[0].Truncated)
	require.Equal(t, 3, first[0].Added)

	// 两个收藏夹里有一个失败：部分拉取失败必须阻止清理，不能删掉本地已有收藏。
	folderFail.Store(true)
	second, err := svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Len(t, second, 1)
	require.Empty(t, second[0].Error)
	require.True(t, second[0].Truncated)
	require.NotEmpty(t, second[0].Warnings)
	require.Contains(t, strings.Join(second[0].Warnings, "；"), "部分收藏夹拉取失败")
	require.Equal(t, 0, second[0].Removed)

	items, total, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 20})
	require.NoError(t, err)
	require.Equal(t, int64(3), total)
	require.True(t, findFavoriteByTitle(items, "第二个收藏夹视频"), "失败收藏夹对应的本地收藏应保留")

	statuses, err := svc.Status(ctx)
	require.NoError(t, err)
	sourceError := ""
	for _, status := range statuses {
		if status.Source == "bilibili" {
			sourceError = status.LastError
		}
	}
	require.Contains(t, sourceError, "部分收藏夹拉取失败")

	// 单账号刷新成功不能清掉来源级 LastError（另一个收藏夹的失败还没解决）。
	folderFail.Store(false)
	result, err := svc.SyncAccount(ctx, "bilibili", account.ID)
	require.NoError(t, err)
	require.Empty(t, result.Error)
	require.Empty(t, result.Warnings)
	statuses, err = svc.Status(ctx)
	require.NoError(t, err)
	sourceError = ""
	for _, status := range statuses {
		if status.Source == "bilibili" {
			sourceError = status.LastError
		}
	}
	require.Contains(t, sourceError, "部分收藏夹拉取失败")

	// 整来源同步成功后才清空来源级 LastError。
	third, err := svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Len(t, third, 1)
	require.Empty(t, third[0].Error)
	require.Empty(t, third[0].Warnings)
	statuses, err = svc.Status(ctx)
	require.NoError(t, err)
	for _, status := range statuses {
		if status.Source == "bilibili" {
			require.Empty(t, status.LastError)
		}
	}
}

func TestFavoriteService_PublicBilibiliEmptyFolderSuccessAndCleanup(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	var empty atomic.Bool
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/x/web-interface/card":
			_, _ = w.Write([]byte(`{"code":0,"data":{"card":{"name":"空夹UP","face":"https://i0.hdslb.com/face.jpg"}}}`))
		case "/x/v3/fav/folder/created/list-all":
			count := 1
			if empty.Load() {
				count = 0
			}
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 0,
				"data": map[string]any{"list": []map[string]any{
					{"id": 101, "title": "会被清空的收藏夹", "media_count": count},
				}},
			})
		case "/x/v3/fav/resource/list":
			if empty.Load() {
				_ = json.NewEncoder(w).Encode(map[string]any{
					"code": 0,
					"data": map[string]any{
						"info":     map[string]any{"title": "会被清空的收藏夹"},
						"medias":   []map[string]any{},
						"has_more": false,
					},
				})
				return
			}
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 0,
				"data": map[string]any{
					"info":     map[string]any{"title": "会被清空的收藏夹"},
					"medias":   []map[string]any{bilibiliMediaJSON(1001, "BV1aa411c7mA", "唯一视频", 1700000100)},
					"has_more": false,
				},
			})
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()
	require.NoError(t, settingsRepo.Set(ctx, "plugin.rsshub.base_url", server.URL))

	svc := service.NewFavoriteService(
		favRepo, settingsRepo, credService,
		network.NewClientFactoryForTest(server.Client()),
	).WithBilibiliAPIBase(server.URL)

	_, err := svc.AddPublicAccount(ctx, "bilibili", "/bilibili/user/fav/12345", "")
	require.NoError(t, err)
	first, err := svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Len(t, first, 1)
	require.Empty(t, first[0].Error)
	require.Equal(t, 1, first[0].Added)

	// 收藏夹被清空：应成功同步 0 条并清理旧条目，而不是报「收藏夹为空」或一直 truncated。
	empty.Store(true)
	second, err := svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Len(t, second, 1)
	require.Empty(t, second[0].Error)
	require.False(t, second[0].Truncated)
	emptyWarning := strings.Join(second[0].Warnings, "；")
	require.Contains(t, emptyWarning, "暂无公开收藏数据")
	require.Contains(t, emptyWarning, "请在 B站空间「收藏」")
	require.Equal(t, 0, second[0].Added)
	require.Equal(t, 1, second[0].Removed)

	_, total, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 20})
	require.NoError(t, err)
	require.Equal(t, int64(0), total)
}

func TestFavoriteService_PublicBilibiliSingleEmptyFolderSucceeds(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/x/web-interface/card":
			_, _ = w.Write([]byte(`{"code":0,"data":{"card":{"name":"单夹UP","face":"https://i0.hdslb.com/face.jpg"}}}`))
		case "/x/v3/fav/resource/list":
			_, _ = w.Write([]byte(`{"code":0,"data":{"info":{"title":"空收藏夹"},"medias":[],"has_more":false}}`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()
	require.NoError(t, settingsRepo.Set(ctx, "plugin.rsshub.base_url", server.URL))

	svc := service.NewFavoriteService(
		favRepo, settingsRepo, credService,
		network.NewClientFactoryForTest(server.Client()),
	).WithBilibiliAPIBase(server.URL)

	_, err := svc.AddPublicAccount(ctx, "bilibili", "/bilibili/fav/12345/999", "")
	require.NoError(t, err)
	results, err := svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Len(t, results, 1)
	require.Empty(t, results[0].Error)
	require.False(t, results[0].Truncated)
	require.Equal(t, 0, results[0].Added)
	require.Equal(t, 0, results[0].Removed)
	emptyWarning := strings.Join(results[0].Warnings, "；")
	require.Contains(t, emptyWarning, "该收藏夹暂无公开收藏数据")
	require.Contains(t, emptyWarning, "请在 B站空间「收藏」")
}

func TestFavoriteService_CookieAndPublicDuplicateURLDedup(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	adapter := &stubFavoriteAdapter{
		id: "bilibili",
		fetchByCookie: map[string][]model.Favorite{
			"SESSDATA=first": {
				{
					SourceItemID: "123:2:1001",
					Title:        "同一个视频（Cookie）",
					URL:          "https://www.bilibili.com/video/BV1aa411c7mA",
					SavedAt:      time.Now().UTC(),
				},
			},
		},
	}

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/x/web-interface/card":
			_, _ = w.Write([]byte(`{"code":0,"data":{"card":{"name":"公共同源UP","face":"https://i0.hdslb.com/face.jpg"}}}`))
		case "/x/v3/fav/resource/list":
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 0,
				"data": map[string]any{
					"info":     map[string]any{"title": "公开收藏夹"},
					"medias":   []map[string]any{bilibiliMediaJSON(1001, "BV1aa411c7mA", "同一个视频（公开）", 1700000100)},
					"has_more": false,
				},
			})
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()
	require.NoError(t, settingsRepo.Set(ctx, "plugin.rsshub.base_url", server.URL))

	svc := service.NewFavoriteService(
		favRepo, settingsRepo, credService,
		network.NewClientFactoryForTest(server.Client()),
	).WithBilibiliAPIBase(server.URL).WithAdapter(adapter)

	cookieAccount, err := svc.SaveSiteCookie(ctx, "bilibili", "主号", "SESSDATA=first")
	require.NoError(t, err)
	publicAccount, err := svc.AddPublicAccount(ctx, "bilibili", "/bilibili/fav/12345/999", "")
	require.NoError(t, err)

	results, err := svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Len(t, results, 1)
	require.Empty(t, results[0].Error)
	require.Equal(t, 1, results[0].Added, "同 URL 只能入库一条")

	items, total, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 20})
	require.NoError(t, err)
	require.Equal(t, int64(1), total)
	require.Equal(t, "123:2:1001", items[0].SourceItemID, "统一落到 Cookie 规范条目")

	statuses, err := svc.Status(ctx)
	require.NoError(t, err)
	for _, status := range statuses {
		if status.Source != "bilibili" {
			continue
		}
		counts := map[string]int64{}
		for _, account := range status.Accounts {
			counts[account.ID] = account.Count
		}
		require.Equal(t, int64(1), counts[cookieAccount.ID])
		require.Equal(t, int64(1), counts[publicAccount.ID], "公开账号也应关联到同一条收藏，计数不丢")
	}

	// 单账号刷新公开主页：不能再造一条重复条目，也不能把共享条目清理掉。
	result, err := svc.SyncAccount(ctx, "bilibili", publicAccount.ID)
	require.NoError(t, err)
	require.Empty(t, result.Error)
	require.Equal(t, 0, result.Added)
	require.Equal(t, 0, result.Removed)
	require.Equal(t, 1, result.Total)

	_, total, err = favRepo.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 20})
	require.NoError(t, err)
	require.Equal(t, int64(1), total)

	statuses, err = svc.Status(ctx)
	require.NoError(t, err)
	for _, status := range statuses {
		if status.Source != "bilibili" {
			continue
		}
		counts := map[string]int64{}
		for _, account := range status.Accounts {
			counts[account.ID] = account.Count
		}
		require.Equal(t, int64(1), counts[cookieAccount.ID])
		require.Equal(t, int64(1), counts[publicAccount.ID])
	}
}

func TestFavoriteService_SingleAccountRefreshSkipsCleanupBeforeLinksAuthoritative(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	adapter := &stubFavoriteAdapter{
		id: "bilibili",
		fetchByCookie: map[string][]model.Favorite{
			"SESSDATA=first": {
				{SourceItemID: "bv1", Title: "主号 A", URL: "https://example.com/a", SavedAt: time.Now().UTC()},
			},
		},
	}
	svc := service.NewFavoriteService(favRepo, settingsRepo, credService, nil).WithAdapter(adapter)
	first, err := svc.SaveSiteCookie(ctx, "bilibili", "主号", "SESSDATA=first")
	require.NoError(t, err)
	_, err = svc.SaveSiteCookie(ctx, "bilibili", "小号", "SESSDATA=second")
	require.NoError(t, err)

	now := time.Now().UTC()
	require.NoError(t, favRepo.UpsertMany(ctx, []model.Favorite{
		{Source: "bilibili", SourceItemID: "bv1", Title: "主号 A", URL: "https://example.com/a", SavedAt: now},
		{Source: "bilibili", SourceItemID: "bv2", Title: "可能属于小号 B", URL: "https://example.com/b", SavedAt: now},
		{Source: "bilibili", SourceItemID: "bv3", Title: "可能属于小号 C", URL: "https://example.com/c", SavedAt: now},
	}))
	// 模拟升级迁移 61：所有历史收藏都回填给了第一个账号，此时关联并不可信。
	require.NoError(t, favRepo.SyncAccountLinks(ctx, "bilibili", []string{first.ID}, map[string][]string{
		"bv1": {first.ID},
		"bv2": {first.ID},
		"bv3": {first.ID},
	}))

	result, err := svc.SyncAccount(ctx, "bilibili", first.ID)
	require.NoError(t, err)
	require.Empty(t, result.Error)
	require.Equal(t, 0, result.Removed, "未经过整来源同步重建关联前，单账号刷新不得清理历史收藏")

	items, total, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 20})
	require.NoError(t, err)
	require.Equal(t, int64(3), total)
	require.True(t, findFavoriteByTitle(items, "可能属于小号 B"))
	require.True(t, findFavoriteByTitle(items, "可能属于小号 C"))
	require.Equal(t, 0, len(result.Warnings))
}

func TestFavoriteService_PublicZhihuProfileFromFeedFallback(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/api/v4/members/luo-re":
			// 未登录风控：直连成员接口拿不到资料
			http.Error(w, `{"error":{"code":40352,"message":"need_login"}}`, http.StatusForbidden)
		case "/zhihu/people/activities/luo-re":
			w.Header().Set("Content-Type", "application/rss+xml")
			_, _ = w.Write([]byte(`<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0"><channel>
<title>洛惹的知乎动态</title>
<link>https://www.zhihu.com/people/luo-re</link>
<description>动态</description>
<image><url>https://pic.example.com/zhihu-avatar.jpg</url><title>洛惹</title><link>https://www.zhihu.com/people/luo-re</link></image>
<item>
  <title>洛惹赞同了文章: 赞同的文章标题</title>
  <link>https://zhuanlan.zhihu.com/p/303</link>
  <description><![CDATA[<p>赞同文章的完整正文</p>]]></description>
  <pubDate>Tue, 01 Dec 2026 08:00:00 GMT</pubDate>
</item>
</channel></rss>`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()
	require.NoError(t, settingsRepo.Set(ctx, "plugin.rsshub.base_url", server.URL))

	svc := service.NewFavoriteService(
		favRepo, settingsRepo, credService,
		network.NewClientFactoryForTest(server.Client()),
	).WithZhihuAPIBase(server.URL)

	account, err := svc.AddPublicAccount(ctx, "zhihu", "https://www.zhihu.com/people/luo-re", "")
	require.NoError(t, err)
	require.Empty(t, account.Name, "直连成员接口 403 时添加阶段先用 label 兜底")
	require.Empty(t, account.Avatar)

	results, err := svc.Sync(ctx, "zhihu")
	require.NoError(t, err)
	require.Len(t, results, 1)
	require.Empty(t, results[0].Error)
	require.Equal(t, 1, results[0].Added)

	accounts, err := svc.ListPublicAccounts(ctx)
	require.NoError(t, err)
	require.Len(t, accounts, 1)
	require.Equal(t, "洛惹", accounts[0].Name, "RSSHub feed channel title 应兜底昵称")
	require.Equal(t, "https://pic.example.com/zhihu-avatar.jpg", accounts[0].Avatar, "RSSHub feed image 应兜底头像")
}

func TestFavoriteService_PartialSourceSyncDoesNotMarkLinksAuthoritative(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	adapter := &stubFavoriteAdapter{
		id: "bilibili",
		fetchByCookie: map[string][]model.Favorite{
			"SESSDATA=first": {
				{SourceItemID: "bv1", Title: "主号 A", URL: "https://example.com/a", SavedAt: time.Now().UTC()},
			},
			"SESSDATA=second": {
				{SourceItemID: "bv3", Title: "小号旧收藏 C", URL: "https://example.com/c", SavedAt: time.Now().UTC()},
			},
		},
		fetchErrByCookie:  map[string]error{"SESSDATA=first": errors.New("主号登录失效")},
		truncatedByCookie: map[string]bool{"SESSDATA=second": true},
	}
	svc := service.NewFavoriteService(favRepo, settingsRepo, credService, nil).WithAdapter(adapter)
	first, err := svc.SaveSiteCookie(ctx, "bilibili", "主号", "SESSDATA=first")
	require.NoError(t, err)
	_, err = svc.SaveSiteCookie(ctx, "bilibili", "小号", "SESSDATA=second")
	require.NoError(t, err)

	now := time.Now().UTC()
	require.NoError(t, favRepo.UpsertMany(ctx, []model.Favorite{
		{Source: "bilibili", SourceItemID: "bv1", Title: "主号 A", URL: "https://example.com/a", SavedAt: now},
		{Source: "bilibili", SourceItemID: "bv2", Title: "小号旧收藏 B", URL: "https://example.com/b", SavedAt: now},
		{Source: "bilibili", SourceItemID: "bv3", Title: "小号旧收藏 C", URL: "https://example.com/c", SavedAt: now},
	}))
	// 模拟升级迁移 61：全部历史收藏都回填给第一个账号。
	require.NoError(t, favRepo.SyncAccountLinks(ctx, "bilibili", []string{first.ID}, map[string][]string{
		"bv1": {first.ID},
		"bv2": {first.ID},
		"bv3": {first.ID},
	}))

	// 整来源同步：主号失败、小号成功但截断，不能把整来源关联标成可信。
	results, err := svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Len(t, results, 1)
	require.Empty(t, results[0].Error)
	require.True(t, results[0].Truncated)
	require.Contains(t, strings.Join(results[0].Warnings, "；"), "主号登录失效")
	setting, err := settingsRepo.Get(ctx, "favorites.sync.bilibili")
	require.NoError(t, err)
	require.NotNil(t, setting)
	require.NotContains(t, setting.Value, `"linksAuthoritative":true`)

	// 主号恢复后单独刷新：仍必须跳过清理，保护小号被截断/尚未同步的旧收藏。
	delete(adapter.fetchErrByCookie, "SESSDATA=first")
	result, err := svc.SyncAccount(ctx, "bilibili", first.ID)
	require.NoError(t, err)
	require.Empty(t, result.Error)
	require.Equal(t, 0, result.Removed, "部分失败/截断的整来源同步不得使单账号清理生效")

	items, total, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 20})
	require.NoError(t, err)
	require.Equal(t, int64(3), total)
	require.True(t, findFavoriteByTitle(items, "主号 A"))
	require.True(t, findFavoriteByTitle(items, "小号旧收藏 B"))
	require.True(t, findFavoriteByTitle(items, "小号旧收藏 C"))
}

func TestFavoriteService_NewAccountSingleRefreshCleanupWorks(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	now := time.Now().UTC()
	adapter := &stubFavoriteAdapter{
		id: "bilibili",
		fetchByCookie: map[string][]model.Favorite{
			"SESSDATA=first": {
				{SourceItemID: "bv1", Title: "收藏 A", URL: "https://example.com/a", SavedAt: now},
				{SourceItemID: "bv2", Title: "收藏 B", URL: "https://example.com/b", SavedAt: now},
			},
		},
	}
	svc := service.NewFavoriteService(favRepo, settingsRepo, credService, nil).WithAdapter(adapter)
	first, err := svc.SaveSiteCookie(ctx, "bilibili", "主号", "SESSDATA=first")
	require.NoError(t, err)

	// 全新账号只点行内刷新：第一次建立该账号自己的关联并跳过清理。
	firstResult, err := svc.SyncAccount(ctx, "bilibili", first.ID)
	require.NoError(t, err)
	require.Empty(t, firstResult.Error)
	require.Equal(t, 0, firstResult.Removed)
	require.Equal(t, 2, firstResult.Added)

	// 平台取消一条后再次只点行内刷新：无需整来源同步也能清理自己的缺失项。
	adapter.fetchByCookie["SESSDATA=first"] = []model.Favorite{
		{SourceItemID: "bv1", Title: "收藏 A", URL: "https://example.com/a", SavedAt: now},
	}
	secondResult, err := svc.SyncAccount(ctx, "bilibili", first.ID)
	require.NoError(t, err)
	require.Empty(t, secondResult.Error)
	require.Equal(t, 1, secondResult.Removed)
	require.Equal(t, 1, secondResult.Total)

	_, total, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 20})
	require.NoError(t, err)
	require.Equal(t, int64(1), total)
}

func TestFavoriteService_SourceSyncDoesNotWriteDeletedPublicAccount(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	var deleteAccount func() error
	var deleteOnce sync.Once
	deleteDone := make(chan error, 1)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/x/web-interface/card":
			_, _ = w.Write([]byte(`{"code":0,"data":{"card":{"name":"会删的UP","face":"https://i0.hdslb.com/face.jpg"}}}`))
		case "/x/v3/fav/resource/list":
			deleteOnce.Do(func() {
				if deleteAccount != nil {
					// 删除由独立请求发起，会等待来源同步锁（不能阻塞在同步自己的 HTTP 响应里，否则自锁）。
					go func() { deleteDone <- deleteAccount() }()
				}
			})
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 0,
				"data": map[string]any{
					"info":     map[string]any{"title": "公开收藏夹"},
					"medias":   []map[string]any{bilibiliMediaJSON(1001, "BV1aa411c7mA", "删除竞态视频", 1700000100)},
					"has_more": false,
				},
			})
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()
	require.NoError(t, settingsRepo.Set(ctx, "plugin.rsshub.base_url", server.URL))

	realSvc := service.NewFavoriteService(
		favRepo, settingsRepo, credService,
		network.NewClientFactoryForTest(server.Client()),
	).WithBilibiliAPIBase(server.URL)
	deleteAccount = func() error {
		accounts, err := realSvc.ListPublicAccounts(context.Background())
		if err != nil {
			return err
		}
		if len(accounts) > 0 {
			return realSvc.DeletePublicAccount(context.Background(), accounts[0].ID)
		}
		return nil
	}

	_, err := realSvc.AddPublicAccount(ctx, "bilibili", "/bilibili/fav/12345/999", "")
	require.NoError(t, err)

	results, err := realSvc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.NoError(t, <-deleteDone)
	require.Len(t, results, 1)

	_, total, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 20})
	require.NoError(t, err)
	require.Equal(t, int64(0), total)

	accounts, err := realSvc.ListPublicAccounts(ctx)
	require.NoError(t, err)
	require.Empty(t, accounts)
	accountCounts, err := favRepo.CountByAccount(ctx)
	require.NoError(t, err)
	require.Empty(t, accountCounts)
}

func TestFavoriteService_PublicBilibiliLargeFolderLoadsProgressively(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/x/web-interface/card":
			_, _ = w.Write([]byte(`{"code":0,"data":{"card":{"name":"大收藏夹UP","face":"https://i0.hdslb.com/face.jpg"}}}`))
		case "/x/v3/fav/resource/list":
			page, _ := strconv.Atoi(r.URL.Query().Get("pn"))
			medias := make([]map[string]any, 0, 20)
			for i := 0; i < 20; i++ {
				id := int64((page-1)*20 + i + 1)
				medias = append(medias, bilibiliMediaJSON(
					id,
					"BV1aa411c7m"+strconv.FormatInt(id, 10),
					"视频"+strconv.FormatInt(id, 10),
					1700000000+id,
				))
			}
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 0,
				"data": map[string]any{
					"info":     map[string]any{"title": "超大收藏夹"},
					"medias":   medias,
					"has_more": true,
				},
			})
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()
	require.NoError(t, settingsRepo.Set(ctx, "plugin.rsshub.base_url", server.URL))

	svc := service.NewFavoriteService(
		favRepo, settingsRepo, credService,
		network.NewClientFactoryForTest(server.Client()),
	).WithBilibiliAPIBase(server.URL)
	_, err := svc.AddPublicAccount(ctx, "bilibili", "/bilibili/fav/12345/999", "")
	require.NoError(t, err)

	results, err := svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Len(t, results, 1)
	require.Empty(t, results[0].Error)
	require.False(t, results[0].Truncated, "不再按 100 条硬截断")
	require.Equal(t, 20, results[0].Added, "首次只安全地拉第一页")

	listResult, err := svc.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 40})
	require.NoError(t, err)
	require.Equal(t, int64(20), listResult.Total)
	require.Len(t, listResult.Scopes, 1)
	scope := listResult.Scopes[0]
	require.Equal(t, 20, scope.Loaded)
	require.True(t, scope.HasMore)
	require.Equal(t, "超大收藏夹", scope.Folder)
	scopeID, err := strconv.ParseInt(scope.ID, 10, 64)
	require.NoError(t, err)

	more, err := svc.LoadMoreScope(ctx, scopeID)
	require.NoError(t, err)
	require.Equal(t, 20, more.Added)
	require.Equal(t, 40, more.Scope.Loaded)
	require.True(t, more.Scope.HasMore)

	_, total, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 100})
	require.NoError(t, err)
	require.Equal(t, int64(40), total, "点开继续加载后旧页和下一页都完整入库")
}

func TestFavoriteService_SourceSyncDeletedPublicAccountWithSurvivorWarns(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	now := time.Now().UTC()
	adapter := &stubFavoriteAdapter{
		id: "bilibili",
		fetchByCookie: map[string][]model.Favorite{
			"SESSDATA=first": {
				{
					SourceItemID: "123:2:2001",
					Title:        "主号收藏",
					URL:          "https://www.bilibili.com/video/BV1aa411c7mZ",
					SavedAt:      now,
				},
			},
		},
	}

	var deleteAccount func() error
	var deleteOnce sync.Once
	deleteDone := make(chan error, 1)
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/x/web-interface/card":
			_, _ = w.Write([]byte(`{"code":0,"data":{"card":{"name":"会删的UP","face":"https://i0.hdslb.com/face.jpg"}}}`))
		case "/x/v3/fav/resource/list":
			deleteOnce.Do(func() {
				if deleteAccount != nil {
					// 删除由独立请求发起，会等待来源同步锁（不能阻塞在同步自己的 HTTP 响应里，否则自锁）。
					go func() { deleteDone <- deleteAccount() }()
				}
			})
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 0,
				"data": map[string]any{
					"info":     map[string]any{"title": "公开收藏夹"},
					"medias":   []map[string]any{bilibiliMediaJSON(1001, "BV1aa411c7mA", "删除竞态视频", 1700000100)},
					"has_more": false,
				},
			})
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()
	require.NoError(t, settingsRepo.Set(ctx, "plugin.rsshub.base_url", server.URL))

	realSvc := service.NewFavoriteService(
		favRepo, settingsRepo, credService,
		network.NewClientFactoryForTest(server.Client()),
	).WithBilibiliAPIBase(server.URL).WithAdapter(adapter)
	_, err := realSvc.SaveSiteCookie(ctx, "bilibili", "主号", "SESSDATA=first")
	require.NoError(t, err)
	deleteAccount = func() error {
		accounts, listErr := realSvc.ListPublicAccounts(context.Background())
		if listErr != nil {
			return listErr
		}
		if len(accounts) > 0 {
			return realSvc.DeletePublicAccount(context.Background(), accounts[0].ID)
		}
		return nil
	}

	_, err = realSvc.AddPublicAccount(ctx, "bilibili", "/bilibili/fav/12345/999", "")
	require.NoError(t, err)

	results, err := realSvc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.NoError(t, <-deleteDone)
	require.Len(t, results, 1)
	require.Empty(t, results[0].Error)
	combined := strings.Join(results[0].Warnings, "；")
	require.Contains(t, combined, "同步期间被删除")
	require.Contains(t, combined, "本次已跳过清理")
	require.Equal(t, 1, results[0].Added)

	items, total, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 20})
	require.NoError(t, err)
	require.Equal(t, int64(1), total)
	require.True(t, findFavoriteByTitle(items, "主号收藏"))
	require.False(t, findFavoriteByTitle(items, "删除竞态视频"), "已删除公开账号本次抓到的条目不应入库")

	accounts, err := realSvc.ListPublicAccounts(ctx)
	require.NoError(t, err)
	require.Empty(t, accounts)
}

func TestFavoriteService_PublicBilibiliEmptyFeedReturnsGuidance(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/bilibili/user/fav/12345" {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", "application/rss+xml")
		_, _ = w.Write([]byte(`<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0"><channel><title>收藏</title><link>https://space.bilibili.com/12345</link><description>empty</description></channel></rss>`))
	}))
	defer server.Close()
	require.NoError(t, settingsRepo.Set(ctx, "plugin.rsshub.base_url", server.URL))

	svc := service.NewFavoriteService(favRepo, settingsRepo, credService, nil)

	_, err := svc.AddPublicAccount(ctx, "bilibili", "/bilibili/user/fav/12345", "")
	require.NoError(t, err)
	results, err := svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Len(t, results, 1)
	require.Empty(t, results[0].Error)
	require.False(t, results[0].Truncated)
	combined := strings.Join(results[0].Warnings, "；")
	require.Contains(t, combined, "该用户暂无公开收藏数据")
	require.Contains(t, combined, "请在 B站空间「收藏」中将收藏夹设为公开")
	require.NotContains(t, combined, "点赞")
}
