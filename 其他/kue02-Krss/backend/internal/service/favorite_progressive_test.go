package service_test

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strconv"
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

func TestFavoriteService_ProgressiveBilibiliLoginHeadAndCursor(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	var mu sync.Mutex
	var pages []int
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/x/web-interface/nav":
			_, _ = w.Write([]byte(`{"code":0,"data":{"isLogin":true,"mid":42,"wbi_img":{"img_url":"https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png","sub_url":"https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png"}}}`))
		case "/x/v3/fav/folder/created/list-all":
			_, _ = w.Write([]byte(`{"code":0,"data":{"list":[{"id":101,"title":"猫猫","media_count":45}]}}`))
		case "/x/v3/fav/folder/collected/list":
			_, _ = w.Write([]byte(`{"code":0,"data":{"list":[],"count":0,"has_more":false}}`))
		case "/x/v3/fav/resource/list":
			pn, _ := strconv.Atoi(r.URL.Query().Get("pn"))
			mu.Lock()
			pages = append(pages, pn)
			mu.Unlock()
			start := (pn - 1) * 20
			count := 45 - start
			if count > 20 {
				count = 20
			}
			if count < 0 {
				count = 0
			}
			medias := make([]map[string]any, 0, count)
			for i := 0; i < count; i++ {
				id := int64(start + i + 1)
				medias = append(medias, bilibiliMediaJSON(id, "BV1aa411c7m"+strconv.FormatInt(id, 10), "猫猫视频"+strconv.FormatInt(id, 10), 1700000000+id))
			}
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 0,
				"data": map[string]any{
					"info":     map[string]any{"title": "猫猫"},
					"medias":   medias,
					"has_more": start+count < 45,
				},
			})
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	account, err := credService.AddCookie(ctx, "bilibili", "主号", "SESSDATA=first")
	require.NoError(t, err)
	adapter := service.NewBilibiliFavoriteAdapter(server.URL).WithRequestDelay(0)
	svc := service.NewFavoriteService(favRepo, settingsRepo, credService, nil).
		WithHTTPClient(server.Client()).
		WithAdapter(adapter)

	first, err := svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Len(t, first, 1)
	require.Empty(t, first[0].Error)
	require.Equal(t, 20, first[0].Added, "首次只拉每个收藏夹的第一页")
	require.Equal(t, 25, first[0].Remaining)
	require.False(t, first[0].Truncated)

	items, total, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 100})
	require.NoError(t, err)
	require.Equal(t, int64(20), total)
	require.NotEmpty(t, items[0].ScopeKey)
	require.Contains(t, items[0].ScopeKey, account.ID+"|bilibili_folder|folder:owned:101")

	listed, err := svc.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 100})
	require.NoError(t, err)
	require.Len(t, listed.Scopes, 1)
	scope := listed.Scopes[0]
	require.Equal(t, 20, scope.Loaded)
	require.Equal(t, 45, scope.Total)
	require.True(t, scope.HasMore)
	require.Equal(t, "猫猫", scope.Folder)
	scopeID, err := strconv.ParseInt(scope.ID, 10, 64)
	require.NoError(t, err)

	more, err := svc.LoadMoreScope(ctx, scopeID)
	require.NoError(t, err)
	require.Equal(t, 20, more.Added)
	require.Equal(t, 40, more.Scope.Loaded)
	require.Equal(t, 45, more.Scope.Total)
	require.True(t, more.Scope.HasMore)
	require.Equal(t, 5, more.Remaining)

	// 再次同步只刷新第一页核对增删，不重拉已加载的旧页，进度和游标保持。
	mu.Lock()
	pages = nil
	mu.Unlock()
	second, err := svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Empty(t, second[0].Error)
	require.Equal(t, 0, second[0].Added)
	mu.Lock()
	require.Equal(t, []int{1}, pages, "增量同步只请求每个收藏夹第一页")
	mu.Unlock()
	listed, err = svc.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 100})
	require.NoError(t, err)
	require.Equal(t, 40, listed.Scopes[0].Loaded)
	require.True(t, listed.Scopes[0].HasMore)

	last, err := svc.LoadMoreScope(ctx, scopeID)
	require.NoError(t, err)
	require.Equal(t, 5, last.Added)
	require.Equal(t, 45, last.Scope.Loaded)
	require.False(t, last.Scope.HasMore)
	require.Equal(t, 0, last.Remaining)

	mu.Lock()
	pages = nil
	mu.Unlock()
	third, err := svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Empty(t, third[0].Error)
	require.False(t, third[0].Truncated)
	require.Equal(t, 0, third[0].Remaining)
	mu.Lock()
	require.Equal(t, []int{1}, pages)
	mu.Unlock()

	// 进度与游标全部持久化：换一个服务实例仍然保留，不会从第一页重头再来。
	restarted := service.NewFavoriteService(favRepo, settingsRepo, credService, nil).
		WithHTTPClient(server.Client()).
		WithAdapter(service.NewBilibiliFavoriteAdapter(server.URL).WithRequestDelay(0))
	listed, err = restarted.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 100})
	require.NoError(t, err)
	require.Len(t, listed.Scopes, 1)
	require.Equal(t, 45, listed.Scopes[0].Loaded)
	require.False(t, listed.Scopes[0].HasMore)
	_, total, err = favRepo.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 100})
	require.NoError(t, err)
	require.Equal(t, int64(45), total)
}

func TestFavoriteService_ProgressivePublicBilibiliRiskCooldown(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	var mu sync.Mutex
	failPage2 := false
	hits := 0
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/x/web-interface/card":
			_, _ = w.Write([]byte(`{"code":0,"data":{"card":{"name":"公开UP","face":"https://i0.hdslb.com/face.jpg"}}}`))
		case "/x/v3/fav/resource/list":
			mu.Lock()
			hits++
			fail := failPage2
			mu.Unlock()
			pn, _ := strconv.Atoi(r.URL.Query().Get("pn"))
			if pn == 2 && fail {
				w.WriteHeader(http.StatusPreconditionFailed)
				return
			}
			start := (pn - 1) * 20
			count := 45 - start
			if count > 20 {
				count = 20
			}
			if count < 0 {
				count = 0
			}
			medias := make([]map[string]any, 0, count)
			for i := 0; i < count; i++ {
				id := int64(start + i + 1)
				medias = append(medias, bilibiliMediaJSON(id, "BV1bb411c7m"+strconv.FormatInt(id, 10), "公开视频"+strconv.FormatInt(id, 10), 1700000100+id))
			}
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 0,
				"data": map[string]any{
					"info":     map[string]any{"title": "公开大夹"},
					"medias":   medias,
					"has_more": start+count < 45,
				},
			})
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()
	require.NoError(t, settingsRepo.Set(ctx, "plugin.rsshub.base_url", server.URL))

	svc := service.NewFavoriteService(
		favRepo, settingsRepo, credService, network.NewClientFactoryForTest(server.Client()),
	).WithBilibiliAPIBase(server.URL).WithRequestDelay(0).WithCooldownDuration(120 * time.Millisecond)
	_, err := svc.AddPublicAccount(ctx, "bilibili", "/bilibili/fav/12345/999", "")
	require.NoError(t, err)

	first, err := svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Len(t, first, 1)
	require.Empty(t, first[0].Error)
	require.False(t, first[0].Truncated)
	require.Equal(t, 20, first[0].Added)

	listed, err := svc.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 100})
	require.NoError(t, err)
	require.Len(t, listed.Scopes, 1)
	scopeID, err := strconv.ParseInt(listed.Scopes[0].ID, 10, 64)
	require.NoError(t, err)
	require.True(t, listed.Scopes[0].HasMore)

	mu.Lock()
	failPage2 = true
	mu.Unlock()
	_, err = svc.LoadMoreScope(ctx, scopeID)
	require.Error(t, err)
	require.ErrorIs(t, err, service.ErrFavoriteCooldown)
	require.Contains(t, err.Error(), "风控")

	listed, err = svc.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 100})
	require.NoError(t, err)
	require.NotNil(t, listed.Scopes[0].CooldownUntil)
	require.Contains(t, listed.Scopes[0].LastError, "412")

	// 冷却期内整来源同步直接返回冷却提示，不再打上游。
	mu.Lock()
	hitsBefore := hits
	mu.Unlock()
	blocked, err := svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Contains(t, blocked[0].Error, "冷却")
	mu.Lock()
	require.Equal(t, hitsBefore, hits, "冷却期不应继续请求上游")
	mu.Unlock()

	// 冷却结束后可以原地重试刚才失败的那一页，游标不会丢。
	time.Sleep(150 * time.Millisecond)
	mu.Lock()
	failPage2 = false
	mu.Unlock()
	more, err := svc.LoadMoreScope(ctx, scopeID)
	require.NoError(t, err)
	require.Equal(t, 20, more.Added)
	require.Equal(t, 40, more.Scope.Loaded)
	require.True(t, more.Scope.HasMore)
}

func TestFavoriteService_ProgressiveZhihuLoginHeadAndCursor(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	var mu sync.Mutex
	var collectionOffsets []int
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/api/v4/me":
			_, _ = w.Write([]byte(`{"id":"hash123","url_token":"tester","name":"Tester"}`))
		case "/api/v4/people/tester/collections":
			_, _ = w.Write([]byte(`{"data":[{"id":501,"title":"我的收藏夹","item_count":45}],"paging":{"is_end":true}}`))
		case "/api/v4/members/tester/following-favlists":
			_, _ = w.Write([]byte(`{"data":[],"paging":{"is_end":true}}`))
		case "/api/v4/collections/501/items":
			offset, _ := strconv.Atoi(r.URL.Query().Get("offset"))
			mu.Lock()
			collectionOffsets = append(collectionOffsets, offset)
			mu.Unlock()
			items := make([]map[string]any, 0, 20)
			for i := 0; i < 20 && offset+i < 45; i++ {
				idx := offset + i
				items = append(items, map[string]any{
					"id":           fmt.Sprintf("ci%d", idx),
					"created_time": 1700000000 + idx,
					"content": map[string]any{
						"type":         "answer",
						"id":           fmt.Sprintf("a%d", idx),
						"excerpt":      fmt.Sprintf("摘要 %d", idx),
						"content":      fmt.Sprintf("<p>正文 %d</p>", idx),
						"created_time": 1700000000 + idx,
						"question":     map[string]any{"id": fmt.Sprintf("q%d", idx), "title": fmt.Sprintf("问题 %d", idx)},
						"author":       map[string]any{"name": "答主", "url_token": "author"},
					},
				})
			}
			_ = json.NewEncoder(w).Encode(map[string]any{
				"data":   items,
				"paging": map[string]any{"is_end": offset+20 >= 45},
			})
		case "/api/v3/moments/tester/activities":
			_, _ = w.Write([]byte(`{"data":[
				{"verb":"VOTE_UP","created_time":1700001000,"target":{"type":"answer","id":"a0","excerpt":"重复赞同","content":"<p>正文 0</p>","question":{"id":"q0","title":"问题 0"},"author":{"name":"答主","url_token":"author"},"created_time":1700000000}},
				{"verb":"VOTE_UP","created_time":1700001001,"target":{"type":"answer","id":"v1","excerpt":"独立赞同","content":"<p>赞同正文</p>","question":{"id":"qv1","title":"赞同问题"},"author":{"name":"另一位答主","url_token":"author2"},"created_time":1700000500}}
			],"paging":{"is_end":true}}`))
		case "/api/v4/members/hash123/segments":
			_, _ = w.Write([]byte(`{"data":[],"paging":{"is_end":true}}`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	_, err := credService.AddCookie(ctx, "zhihu", "知乎主号", "z_c0=zzz")
	require.NoError(t, err)
	adapter := service.NewZhihuFavoriteAdapter(server.URL).WithRequestDelay(0)
	svc := service.NewFavoriteService(favRepo, settingsRepo, credService, nil).
		WithHTTPClient(server.Client()).
		WithAdapter(adapter)

	first, err := svc.Sync(ctx, "zhihu")
	require.NoError(t, err)
	require.Len(t, first, 1)
	require.Empty(t, first[0].Error)
	require.Equal(t, 21, first[0].Added, "收藏夹第一页 20 条 + 赞同列表里不重复的 1 条")
	require.Equal(t, 25, first[0].Remaining)

	listed, err := svc.List(ctx, repository.FavoriteListParams{Source: "zhihu", Limit: 100})
	require.NoError(t, err)
	require.Len(t, listed.Scopes, 3)
	scopeByKind := map[string]service.FavoriteScopeProgress{}
	for _, scope := range listed.Scopes {
		scopeByKind[scope.Kind] = scope
	}
	collectionScope := scopeByKind[model.FavoriteScopeKindZhihuCollection]
	require.Equal(t, 20, collectionScope.Loaded)
	require.Equal(t, 45, collectionScope.Total)
	require.True(t, collectionScope.HasMore)
	require.Equal(t, "我的收藏夹", collectionScope.Folder)
	votedScope := scopeByKind[model.FavoriteScopeKindZhihuVoted]
	require.Equal(t, 1, votedScope.Loaded, "与收藏夹重复的赞同内容不重复入库")
	require.False(t, votedScope.HasMore)
	require.False(t, scopeByKind[model.FavoriteScopeKindZhihuSegments].HasMore)

	items, total, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "zhihu", Limit: 100})
	require.NoError(t, err)
	require.Equal(t, int64(21), total)
	foundContent := false
	for _, item := range items {
		if strings.Contains(item.Content, "正文 0") {
			foundContent = true
		}
	}
	require.True(t, foundContent, "知乎列表接口自带正文需直接入户，后续打开详情不再重复请求")

	collectionID, err := strconv.ParseInt(collectionScope.ID, 10, 64)
	require.NoError(t, err)
	secondPage, err := svc.LoadMoreScope(ctx, collectionID)
	require.NoError(t, err)
	require.Equal(t, 20, secondPage.Added)
	require.Equal(t, 40, secondPage.Scope.Loaded)
	require.True(t, secondPage.Scope.HasMore)
	thirdPage, err := svc.LoadMoreScope(ctx, collectionID)
	require.NoError(t, err)
	require.Equal(t, 5, thirdPage.Added)
	require.Equal(t, 45, thirdPage.Scope.Loaded)
	require.False(t, thirdPage.Scope.HasMore)

	// 再次同步：只刷新每个范围的第一页，不再请求旧页 offset=20/40。
	mu.Lock()
	collectionOffsets = nil
	mu.Unlock()
	second, err := svc.Sync(ctx, "zhihu")
	require.NoError(t, err)
	require.Empty(t, second[0].Error)
	require.Equal(t, 0, second[0].Added)
	mu.Lock()
	require.Equal(t, []int{0}, collectionOffsets, "增量同步只拉第一页")
	mu.Unlock()

	_, total, err = favRepo.List(ctx, repository.FavoriteListParams{Source: "zhihu", Limit: 100})
	require.NoError(t, err)
	require.Equal(t, int64(46), total, "旧页收藏和只出现一次的赞同内容都保留在本地缓存")
}

func TestFavoriteService_LoadMoreScopeMissing(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)
	svc := service.NewFavoriteService(favRepo, settingsRepo, credService, nil)
	_, err := svc.LoadMoreScope(ctx, 999999)
	require.Error(t, err)
	require.True(t, errors.Is(err, service.ErrFavoriteScopeNotFound))
}

func TestFavoriteService_ProgressivePublicBilibiliRiskAbortPersistsRemainingScopes(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/x/web-interface/card":
			_, _ = w.Write([]byte(`{"code":0,"data":{"card":{"name":"公开UP","face":"https://i0.hdslb.com/face.jpg"}}}`))
		case "/x/v3/fav/folder/created/list-all":
			_, _ = w.Write([]byte(`{"code":0,"data":{"list":[
				{"id":101,"title":"猫猫","media_count":25},
				{"id":102,"title":"狗狗","media_count":30},
				{"id":103,"title":"鸟鸟","media_count":40}
			]}}`))
		case "/x/v3/fav/resource/list":
			if r.URL.Query().Get("media_id") == "102" {
				w.WriteHeader(http.StatusPreconditionFailed)
				return
			}
			medias := make([]map[string]any, 0, 20)
			for i := 1; i <= 20; i++ {
				medias = append(medias, bilibiliMediaJSON(int64(i), "BV1cc411c7m"+strconv.Itoa(i), "视频"+strconv.Itoa(i), int64(1700000200+i)))
			}
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 0,
				"data": map[string]any{
					"info":   map[string]any{"title": "猫猫"},
					"medias": medias, "has_more": true,
				},
			})
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()
	require.NoError(t, settingsRepo.Set(ctx, "plugin.rsshub.base_url", server.URL))

	svc := service.NewFavoriteService(
		favRepo, settingsRepo, credService, network.NewClientFactoryForTest(server.Client()),
	).WithBilibiliAPIBase(server.URL).WithRequestDelay(0).WithCooldownDuration(10 * time.Minute)
	_, err := svc.AddPublicAccount(ctx, "bilibili", "https://space.bilibili.com/12345", "")
	require.NoError(t, err)

	results, err := svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Len(t, results, 1)
	require.Contains(t, results[0].Error, "风控")

	listed, err := svc.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 20})
	require.NoError(t, err)
	require.Len(t, listed.Scopes, 3, "第二个收藏夹触发风控后，完整清单里还没拉的范围也要落库")
	byFolder := map[string]service.FavoriteScopeProgress{}
	for _, scope := range listed.Scopes {
		byFolder[scope.Folder] = scope
	}
	require.Equal(t, 20, byFolder["猫猫"].Loaded)
	require.Equal(t, 30, byFolder["狗狗"].Total)
	require.Contains(t, byFolder["狗狗"].LastError, "412")
	require.Equal(t, 0, byFolder["鸟鸟"].Loaded)
	require.True(t, byFolder["鸟鸟"].HasMore)

	folders, err := favRepo.ListFolders(ctx, "bilibili", "")
	require.NoError(t, err)
	counts := map[string]int64{}
	for _, row := range folders {
		counts[row.Folder] = row.Count
	}
	require.Equal(t, map[string]int64{"猫猫": 20, "狗狗": 0, "鸟鸟": 0}, counts,
		"第一栏收藏夹清单应完整显示尚未拉取/风控中断的收藏夹")
}
