package service_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strconv"
	"sync"
	"sync/atomic"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

type progressiveBilibiliFixture struct {
	t         *testing.T
	mu        sync.Mutex
	ids       []int64
	failPage2 atomic.Int32
	pageLog   []int
	server    *httptest.Server
}

func newProgressiveBilibiliFixture(t *testing.T, ids []int64) *progressiveBilibiliFixture {
	t.Helper()
	f := &progressiveBilibiliFixture{t: t, ids: append([]int64(nil), ids...)}
	f.server = httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/x/web-interface/nav":
			_, _ = w.Write([]byte(`{"code":0,"data":{"isLogin":true,"mid":42,"wbi_img":{"img_url":"https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png","sub_url":"https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png"}}}`))
		case "/x/v3/fav/folder/created/list-all":
			f.mu.Lock()
			total := len(f.ids)
			f.mu.Unlock()
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 0,
				"data": map[string]any{
					"list": []map[string]any{{"id": 101, "title": "猫猫", "media_count": total}},
				},
			})
		case "/x/v3/fav/folder/collected/list":
			_, _ = w.Write([]byte(`{"code":0,"data":{"list":[],"count":0,"has_more":false}}`))
		case "/x/v3/fav/resource/list":
			pn, _ := strconv.Atoi(r.URL.Query().Get("pn"))
			f.mu.Lock()
			f.pageLog = append(f.pageLog, pn)
			f.mu.Unlock()
			if pn == 2 && f.failPage2.Load() == 1 && f.failPage2.CompareAndSwap(1, 2) {
				w.WriteHeader(http.StatusPreconditionFailed)
				return
			}
			f.mu.Lock()
			all := append([]int64(nil), f.ids...)
			f.mu.Unlock()
			start := (pn - 1) * 20
			end := start + 20
			if start > len(all) {
				start = len(all)
			}
			if end > len(all) {
				end = len(all)
			}
			medias := make([]map[string]any, 0, end-start)
			for _, id := range all[start:end] {
				medias = append(medias, bilibiliMediaJSON(id, "BV1aa411c7m"+strconv.FormatInt(id, 10), "猫猫视频"+strconv.FormatInt(id, 10), 1700000000+id))
			}
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 0,
				"data": map[string]any{
					"info":     map[string]any{"title": "猫猫"},
					"medias":   medias,
					"has_more": end < len(all),
				},
			})
		default:
			http.NotFound(w, r)
		}
	}))
	t.Cleanup(f.server.Close)
	return f
}

func (f *progressiveBilibiliFixture) setIDs(ids []int64) {
	f.mu.Lock()
	f.ids = append([]int64(nil), ids...)
	f.mu.Unlock()
}

func (f *progressiveBilibiliFixture) resetPageLog() {
	f.mu.Lock()
	f.pageLog = nil
	f.mu.Unlock()
}

func (f *progressiveBilibiliFixture) pages() []int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return append([]int(nil), f.pageLog...)
}

func TestFavoriteService_AutoBackfillFirstSyncCompletesAllPages(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)
	_, err := credService.AddCookie(ctx, "bilibili", "主号", "SESSDATA=first")
	require.NoError(t, err)

	ids := make([]int64, 0, 45)
	for i := int64(1); i <= 45; i++ {
		ids = append(ids, i)
	}
	fixture := newProgressiveBilibiliFixture(t, ids)
	svc := service.NewFavoriteService(favRepo, settingsRepo, credService, nil).
		WithHTTPClient(fixture.server.Client()).
		WithAdapter(service.NewBilibiliFavoriteAdapter(fixture.server.URL).WithRequestDelay(0)).
		WithAutoBackfill(ctx)

	result, err := svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Len(t, result, 1)
	require.Empty(t, result[0].Error)
	require.Equal(t, 20, result[0].Added)

	require.Eventually(t, func() bool {
		listed, listErr := svc.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 100})
		if listErr != nil || len(listed.Scopes) != 1 {
			return false
		}
		return listed.Scopes[0].Loaded == 45 && !listed.Scopes[0].HasMore
	}, 3*time.Second, 20*time.Millisecond, "首次同步后后台应自动补齐全部页")

	_, total, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 100})
	require.NoError(t, err)
	require.Equal(t, int64(45), total)
	require.Contains(t, fixture.pages(), 2)
	require.Contains(t, fixture.pages(), 3)
	cancel()
	svc.WaitAutoBackfill()
}

func TestFavoriteService_AutoBackfillResumesAfterCooldown(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)
	_, err := credService.AddCookie(ctx, "bilibili", "主号", "SESSDATA=first")
	require.NoError(t, err)

	ids := make([]int64, 0, 45)
	for i := int64(1); i <= 45; i++ {
		ids = append(ids, i)
	}
	fixture := newProgressiveBilibiliFixture(t, ids)
	fixture.failPage2.Store(1)
	svc := service.NewFavoriteService(favRepo, settingsRepo, credService, nil).
		WithHTTPClient(fixture.server.Client()).
		WithAdapter(service.NewBilibiliFavoriteAdapter(fixture.server.URL).WithRequestDelay(0)).
		WithCooldownDuration(150 * time.Millisecond).
		WithAutoBackfill(ctx)

	_, err = svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Eventually(t, func() bool {
		listed, listErr := svc.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 100})
		if listErr != nil || len(listed.Scopes) != 1 {
			return false
		}
		return listed.Scopes[0].Loaded == 45 && !listed.Scopes[0].HasMore
	}, 4*time.Second, 25*time.Millisecond, "冷却结束后后台应自动续拉剩余页")

	pageTwos := 0
	for _, pn := range fixture.pages() {
		if pn == 2 {
			pageTwos++
		}
	}
	require.GreaterOrEqual(t, pageTwos, 2, "第 2 页应先触发风控冷却，再自动重试成功")
	cancel()
	svc.WaitAutoBackfill()
}

func TestFavoriteService_IncrementalSyncDetectsAdditionAndDeletion(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)
	_, err := credService.AddCookie(ctx, "bilibili", "主号", "SESSDATA=first")
	require.NoError(t, err)

	ids := make([]int64, 0, 25)
	for i := int64(1); i <= 25; i++ {
		ids = append(ids, i)
	}
	fixture := newProgressiveBilibiliFixture(t, ids)
	svc := service.NewFavoriteService(favRepo, settingsRepo, credService, nil).
		WithHTTPClient(fixture.server.Client()).
		WithAdapter(service.NewBilibiliFavoriteAdapter(fixture.server.URL).WithRequestDelay(0))

	_, err = svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	listed, err := svc.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 100})
	require.NoError(t, err)
	require.Len(t, listed.Scopes, 1)
	scopeID, err := strconv.ParseInt(listed.Scopes[0].ID, 10, 64)
	require.NoError(t, err)
	_, err = svc.LoadMoreScope(ctx, scopeID)
	require.NoError(t, err)
	_, total, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 100})
	require.NoError(t, err)
	require.Equal(t, int64(25), total)

	// 同一收藏夹内删掉旧条目 23、头部新增 26（总数仍为 25）：
	// 首页出现新条目触发只重扫这个收藏夹，既补新增也清掉已取消的条目。
	fixture.setIDs([]int64{26, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 24, 25})
	fixture.resetPageLog()
	result, err := svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Len(t, result, 1)
	require.Empty(t, result[0].Error)
	require.Equal(t, 1, result[0].Added)
	require.Equal(t, 1, result[0].Removed)
	require.Equal(t, []int{1, 2}, fixture.pages(), "只重扫发生变化的收藏夹")
	listed, err = svc.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 100})
	require.NoError(t, err)
	require.Equal(t, 25, listed.Scopes[0].Loaded)
	require.Equal(t, 25, listed.Scopes[0].Total)
	require.False(t, listed.Scopes[0].HasMore)

	items, total, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 100})
	require.NoError(t, err)
	require.Equal(t, int64(25), total)
	titles := make(map[string]bool, len(items))
	for _, item := range items {
		titles[item.Title] = true
	}
	require.True(t, titles["猫猫视频26"])
	require.False(t, titles["猫猫视频23"])

	// 只有深层删除（首页完全没变，总数 25→24）：也能通过总数变化只重扫这个收藏夹精确清理。
	fixture.setIDs([]int64{26, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 24, 25})
	fixture.resetPageLog()
	result, err = svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Empty(t, result[0].Error)
	require.Equal(t, 0, result[0].Added)
	require.Equal(t, 1, result[0].Removed)
	require.Equal(t, []int{1, 2}, fixture.pages())
	listed, err = svc.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 100})
	require.NoError(t, err)
	require.Equal(t, 24, listed.Scopes[0].Loaded)
	require.Equal(t, 24, listed.Scopes[0].Total)
	require.False(t, listed.Scopes[0].HasMore)
	items, total, err = favRepo.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 100})
	require.NoError(t, err)
	require.Equal(t, int64(24), total)
	titles = make(map[string]bool, len(items))
	for _, item := range items {
		titles[item.Title] = true
	}
	require.False(t, titles["猫猫视频22"])

	// 再次同步完全无变化：只刷新首页，不重扫旧页。
	fixture.resetPageLog()
	result, err = svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Empty(t, result[0].Error)
	require.Equal(t, 0, result[0].Added)
	require.Equal(t, 0, result[0].Removed)
	require.Equal(t, []int{1}, fixture.pages())
}

func TestFavoriteService_IncrementalReconcileFailureRollsBackForRetry(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)
	_, err := credService.AddCookie(ctx, "bilibili", "主号", "SESSDATA=first")
	require.NoError(t, err)

	ids := make([]int64, 0, 25)
	for i := int64(1); i <= 25; i++ {
		ids = append(ids, i)
	}
	fixture := newProgressiveBilibiliFixture(t, ids)
	svc := service.NewFavoriteService(favRepo, settingsRepo, credService, nil).
		WithHTTPClient(fixture.server.Client()).
		WithAdapter(service.NewBilibiliFavoriteAdapter(fixture.server.URL).WithRequestDelay(0)).
		WithCooldownDuration(80 * time.Millisecond)

	_, err = svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	listed, err := svc.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 100})
	require.NoError(t, err)
	scopeID, err := strconv.ParseInt(listed.Scopes[0].ID, 10, 64)
	require.NoError(t, err)
	_, err = svc.LoadMoreScope(ctx, scopeID)
	require.NoError(t, err)

	// 收藏夹第 2 页在增量重扫时触发风控：进度回滚、保留旧状态与错误标记；
	fixture.setIDs([]int64{26, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20, 21, 22, 24, 25})
	fixture.failPage2.Store(1)
	result, err := svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Len(t, result, 1)
	require.NotEmpty(t, result[0].Error)
	listed, err = svc.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 100})
	require.NoError(t, err)
	require.Equal(t, 25, listed.Scopes[0].Loaded)
	require.Equal(t, 25, listed.Scopes[0].Total)
	require.False(t, listed.Scopes[0].HasMore)
	require.NotEmpty(t, listed.Scopes[0].LastError)

	// 冷却结束后下一次同步看到失败标记会再次重扫，并真正清掉已取消的旧条目。
	time.Sleep(120 * time.Millisecond)
	fixture.resetPageLog()
	result, err = svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Empty(t, result[0].Error)
	require.Equal(t, 0, result[0].Added, "首次失败尝试已写入的新条目不应重复计数")
	require.Equal(t, 1, result[0].Removed)
	require.Equal(t, []int{1, 2}, fixture.pages())
	listed, err = svc.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 100})
	require.NoError(t, err)
	require.Equal(t, 25, listed.Scopes[0].Loaded)
	require.Equal(t, 25, listed.Scopes[0].Total)
	require.Empty(t, listed.Scopes[0].LastError)
	items, total, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 100})
	require.NoError(t, err)
	require.Equal(t, int64(25), total)
	titles := make(map[string]bool, len(items))
	for _, item := range items {
		titles[item.Title] = true
	}
	require.True(t, titles["猫猫视频26"])
	require.False(t, titles["猫猫视频23"])
}
