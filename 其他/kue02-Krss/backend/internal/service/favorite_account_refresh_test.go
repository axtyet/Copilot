package service_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
	"krss/backend/pkg/network"
)

func TestFavoriteService_SyncAccountIsolated(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	first, err := credService.AddCookie(ctx, "bilibili", "主号", "SESSDATA=first")
	require.NoError(t, err)
	second, err := credService.AddCookie(ctx, "bilibili", "小号", "SESSDATA=second")
	require.NoError(t, err)

	adapter := &stubFavoriteAdapter{
		id: "bilibili",
		fetchByCookie: map[string][]model.Favorite{
			"SESSDATA=first": {
				{SourceItemID: "bv1", Title: "一号收藏 A", URL: "https://example.com/a", SavedAt: time.Now()},
				{SourceItemID: "bv2", Title: "共同收藏 B", URL: "https://example.com/b", SavedAt: time.Now()},
			},
			"SESSDATA=second": {
				{SourceItemID: "bv2", Title: "共同收藏 B", URL: "https://example.com/b", SavedAt: time.Now()},
				{SourceItemID: "bv3", Title: "二号收藏 C", URL: "https://example.com/c", SavedAt: time.Now()},
			},
		},
	}
	svc := service.NewFavoriteService(favRepo, settingsRepo, credService, nil).WithAdapter(adapter)

	_, err = svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	adapter.cookies = nil

	// 主号取消了共同收藏 B：只刷新主号时不能把 B 删掉（小号还收藏着），只同步主号一个账号。
	adapter.fetchByCookie["SESSDATA=first"] = []model.Favorite{
		{SourceItemID: "bv1", Title: "一号收藏 A", URL: "https://example.com/a", SavedAt: time.Now()},
	}
	result, err := svc.SyncAccount(ctx, "bilibili", first.ID)
	require.NoError(t, err)
	require.Empty(t, result.Error)
	require.Equal(t, []string{"SESSDATA=first"}, adapter.cookies, "按账号刷新只能请求该账号自己的 Cookie")
	require.Equal(t, 0, result.Removed)

	all, err := svc.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 20})
	require.NoError(t, err)
	require.Equal(t, int64(3), all.Total, "其他账号的收藏不能被误删")

	secondList, err := svc.List(ctx, repository.FavoriteListParams{Source: "bilibili", Account: second.ID, Limit: 20})
	require.NoError(t, err)
	require.Equal(t, int64(2), secondList.Total)

	// 小号取消了 C：只清理小号独有的 C，主号独有 A 与共同 B 都保留。
	adapter.cookies = nil
	adapter.fetchByCookie["SESSDATA=second"] = []model.Favorite{
		{SourceItemID: "bv2", Title: "共同收藏 B", URL: "https://example.com/b", SavedAt: time.Now()},
	}
	result, err = svc.SyncAccount(ctx, "bilibili", second.ID)
	require.NoError(t, err)
	require.Empty(t, result.Error)
	require.Equal(t, []string{"SESSDATA=second"}, adapter.cookies)
	require.Equal(t, 1, result.Removed)

	all, err = svc.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 20})
	require.NoError(t, err)
	ids := make([]string, 0, len(all.Items))
	for _, item := range all.Items {
		ids = append(ids, item.SourceItemID)
	}
	require.ElementsMatch(t, []string{"bv1", "bv2"}, ids)
	secondList, err = svc.List(ctx, repository.FavoriteListParams{Source: "bilibili", Account: second.ID, Limit: 20})
	require.NoError(t, err)
	require.Equal(t, int64(1), secondList.Total)
	require.Equal(t, "bv2", secondList.Items[0].SourceItemID)

	// 不存在的账号 / 未知来源
	_, err = svc.SyncAccount(ctx, "bilibili", "ck_missing")
	require.ErrorIs(t, err, service.ErrFavoriteAccountNotFound)
	_, err = svc.SyncAccount(ctx, "unknown", first.ID)
	require.ErrorIs(t, err, service.ErrFavoriteSourceUnknown)
}

func bilibiliMediaJSON(id int64, bvid, title string, favTime int64) map[string]any {
	return map[string]any{
		"id":       id,
		"bvid":     bvid,
		"title":    title,
		"cover":    "http://i0.hdslb.com/cover.jpg",
		"intro":    "视频简介",
		"page":     1,
		"duration": 120,
		"upper":    map[string]any{"mid": 999, "name": "UP主甲"},
		"ctime":    favTime - 100,
		"pubtime":  favTime - 50,
		"fav_time": favTime,
		"type":     2,
	}
}

func TestFavoriteService_PublicBilibiliDirectFavAndProfile(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	var mu sync.Mutex
	var paths []string
	profileName := "测试UP"
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		paths = append(paths, r.URL.Path)
		name := profileName
		mu.Unlock()
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/x/web-interface/card":
			require.Equal(t, "12345", r.URL.Query().Get("mid"))
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 0,
				"data": map[string]any{"card": map[string]any{"name": name, "face": "http://i0.hdslb.com/face.jpg"}},
			})
		case "/x/v3/fav/folder/created/list-all":
			require.Equal(t, "12345", r.URL.Query().Get("up_mid"))
			require.Equal(t, "0", r.URL.Query().Get("type"))
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 0,
				"data": map[string]any{"list": []map[string]any{
					{"id": 101, "title": "公开收藏夹A", "media_count": 2},
					{"id": 102, "title": "默认收藏夹", "media_count": 1},
				}},
			})
		case "/x/v3/fav/resource/list":
			require.Equal(t, "web", r.URL.Query().Get("platform"))
			require.Equal(t, "20", r.URL.Query().Get("ps"))
			switch r.URL.Query().Get("media_id") {
			case "101":
				_ = json.NewEncoder(w).Encode(map[string]any{
					"code": 0,
					"data": map[string]any{
						"info": map[string]any{"title": "公开收藏夹A"},
						"medias": []map[string]any{
							bilibiliMediaJSON(1001, "BV1aa411c7mA", "收藏夹A视频1", 1700000100),
							bilibiliMediaJSON(1002, "BV1aa411c7mB", "收藏夹A视频2", 1700000200),
						},
						"has_more": false,
					},
				})
			case "102":
				_ = json.NewEncoder(w).Encode(map[string]any{
					"code": 0,
					"data": map[string]any{
						"info": map[string]any{"title": "默认收藏夹"},
						"medias": []map[string]any{
							bilibiliMediaJSON(1003, "BV1cc411c7mC", "默认收藏夹视频", 1700000300),
						},
						"has_more": false,
					},
				})
			default:
				http.NotFound(w, r)
			}
		case "/bilibili/user/like/12345":
			http.Error(w, "like route must not be requested", http.StatusInternalServerError)
		case "/bilibili/user/fav/12345":
			// 直连可用时不应再走 RSSHub 收藏路由。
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
	require.Equal(t, "测试UP", account.Name, "添加时解析站点头像/昵称")
	require.Equal(t, "https://i0.hdslb.com/face.jpg", account.Avatar)

	results, err := svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Len(t, results, 1)
	require.Empty(t, results[0].Error)
	require.Equal(t, 3, results[0].Added)

	items, total, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 20})
	require.NoError(t, err)
	require.Equal(t, int64(3), total)
	folders := map[string]string{}
	for _, item := range items {
		folders[item.SourceItemID] = item.Folder
		if strings.HasPrefix(item.SourceItemID, "public:bilibili:fav:") {
			require.Equal(t, "https://i0.hdslb.com/cover.jpg", item.CoverURL)
			require.Equal(t, "UP主甲", item.Author)
			require.Equal(t, "https://space.bilibili.com/999", item.AuthorURL)
		}
	}
	require.Equal(t, "公开收藏夹A", folders["public:bilibili:fav:101:2:1001"])
	require.Equal(t, "公开收藏夹A", folders["public:bilibili:fav:101:2:1002"])
	require.Equal(t, "默认收藏夹", folders["public:bilibili:fav:102:2:1003"], "真实收藏夹标题写入 Folder")

	mu.Lock()
	joined := strings.Join(paths, "\n")
	mu.Unlock()
	require.Contains(t, joined, "/x/v3/fav/folder/created/list-all")
	require.Contains(t, joined, "/x/v3/fav/resource/list")
	require.NotContains(t, joined, "/bilibili/user/like/")
	require.NotContains(t, joined, "/bilibili/user/fav/12345")

	// 状态里公开账号展示真实昵称和头像（侧栏账号列表用）
	statuses, err := svc.Status(ctx)
	require.NoError(t, err)
	var publicInfo *service.FavoriteAccountInfo
	for _, status := range statuses {
		if status.Source != "bilibili" {
			continue
		}
		for i := range status.Accounts {
			if status.Accounts[i].ID == account.ID {
				publicInfo = &status.Accounts[i]
			}
		}
	}
	require.NotNil(t, publicInfo)
	require.Equal(t, "测试UP", publicInfo.Name)
	require.Equal(t, "https://i0.hdslb.com/face.jpg", publicInfo.Avatar)
	require.Equal(t, "public", publicInfo.Kind)

	// 刷新公开账号：顺带补齐/更新昵称头像，并只同步该账号收藏
	mu.Lock()
	profileName = "改名UP"
	mu.Unlock()
	result, err := svc.SyncAccount(ctx, "bilibili", account.ID)
	require.NoError(t, err)
	require.Empty(t, result.Error)
	require.Equal(t, 3, result.Total)
	publicAccounts, err := svc.ListPublicAccounts(ctx)
	require.NoError(t, err)
	require.Len(t, publicAccounts, 1)
	require.Equal(t, "改名UP", publicAccounts[0].Name)
	require.Equal(t, "https://i0.hdslb.com/face.jpg", publicAccounts[0].Avatar)
}

func TestFavoriteService_PublicBilibiliNoFoldersReadableError(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/x/web-interface/card":
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"code":0,"data":{"card":{"name":"","face":""}}}`))
		case "/x/v3/fav/folder/created/list-all":
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"code":0,"data":{"list":[]}}`))
		case "/bilibili/user/fav/238280295":
			w.Header().Set("Content-Type", "text/html; charset=utf-8")
			w.WriteHeader(http.StatusServiceUnavailable)
			_, _ = w.Write([]byte(`<!doctype html><html><body><h1>Welcome to RSSHub!</h1><p>Error Message: Error: this route is empty Route: /bilibili/user/fav/:uid</p></body></html>`))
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

	_, err := svc.AddPublicAccount(ctx, "bilibili", "/bilibili/user/fav/238280295", "")
	require.NoError(t, err)
	results, err := svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Len(t, results, 1)
	require.Contains(t, results[0].Error, "该用户没有公开收藏夹")
	require.Contains(t, results[0].Error, "无公开数据")
	require.Contains(t, results[0].Error, "请在 B站空间「收藏」")
	require.NotContains(t, results[0].Error, "Welcome to RSSHub")
	require.NotContains(t, results[0].Error, "<html")
}

func TestFavoriteService_PublicBilibiliSingleFolderFallsBackToRSSHub(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	var mu sync.Mutex
	var paths []string
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		paths = append(paths, r.URL.Path)
		mu.Unlock()
		switch r.URL.Path {
		case "/x/v3/fav/resource/list":
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"code":-400,"message":"请求错误"}`))
		case "/bilibili/fav/12345/999":
			w.Header().Set("Content-Type", "application/rss+xml")
			_, _ = w.Write([]byte(bilibiliFavRSS))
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
	require.Equal(t, 1, results[0].Added)

	items, _, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 20})
	require.NoError(t, err)
	require.Len(t, items, 1)
	require.Equal(t, "公开收藏的视频", items[0].Title)
	require.Equal(t, "公开收藏", items[0].Folder)

	mu.Lock()
	joined := strings.Join(paths, "\n")
	mu.Unlock()
	require.Contains(t, joined, "/x/v3/fav/resource/list")
	require.Contains(t, joined, "/bilibili/fav/12345/999")
}

func TestFavoriteService_PublicBilibiliSingleFolderDirect(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/x/web-interface/card":
			_, _ = w.Write([]byte(`{"code":0,"data":{"card":{"name":"单夹UP","face":"https://i0.hdslb.com/f.jpg"}}}`))
		case "/x/v3/fav/resource/list":
			require.Equal(t, "999", r.URL.Query().Get("media_id"))
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 0,
				"data": map[string]any{
					"info":     map[string]any{"title": "我的真实收藏夹"},
					"medias":   []map[string]any{bilibiliMediaJSON(2001, "BV1dd411c7mD", "单夹视频", 1700000400)},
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

	account, err := svc.AddPublicAccount(ctx, "bilibili", "/bilibili/fav/12345/999", "")
	require.NoError(t, err)
	require.Equal(t, "单夹UP", account.Name)
	require.Equal(t, "https://i0.hdslb.com/f.jpg", account.Avatar)

	results, err := svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Len(t, results, 1)
	require.Empty(t, results[0].Error)
	require.Equal(t, 1, results[0].Added)

	items, _, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 20})
	require.NoError(t, err)
	require.Len(t, items, 1)
	require.Equal(t, "我的真实收藏夹", items[0].Folder)
	require.Equal(t, "单夹视频", items[0].Title)
	require.Equal(t, "https://www.bilibili.com/video/BV1dd411c7mD", items[0].URL)
	require.Equal(t, int64(1700000400), items[0].SavedAt.Unix())
}

func TestFavoriteService_PublicZhihuProfile(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/api/v4/members/luo-re":
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"name":"洛惹","avatar_url":"http://pic.example.com/avatar.jpg"}`))
		case "/zhihu/people/activities/luo-re":
			w.Header().Set("Content-Type", "application/rss+xml")
			_, _ = w.Write([]byte(zhihuActivitiesRSS))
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
	require.Equal(t, "洛惹", account.Name)
	require.Equal(t, "https://pic.example.com/avatar.jpg", account.Avatar)

	results, err := svc.Sync(ctx, "zhihu")
	require.NoError(t, err)
	require.Len(t, results, 1)
	require.Empty(t, results[0].Error)
	require.Equal(t, 2, results[0].Added)
}
