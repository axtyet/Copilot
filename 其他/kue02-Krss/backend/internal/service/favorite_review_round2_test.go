package service_test

import (
	"context"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"strconv"
	"sync"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

type fakeBiliProgressiveState struct {
	mu             sync.Mutex
	folders        []map[string]any
	folderPage     func(folderID int64, pn int) ([]map[string]any, bool)
	seasonArchives map[int64][]map[string]any
	folderPages    []string
	seasonRequests []string
}

func (st *fakeBiliProgressiveState) setFolders(folders []map[string]any) {
	st.mu.Lock()
	defer st.mu.Unlock()
	st.folders = folders
}

func (st *fakeBiliProgressiveState) resetRequests() {
	st.mu.Lock()
	defer st.mu.Unlock()
	st.folderPages = nil
	st.seasonRequests = nil
}

func (st *fakeBiliProgressiveState) snapshotPages() ([]string, []string) {
	st.mu.Lock()
	defer st.mu.Unlock()
	return append([]string(nil), st.folderPages...), append([]string(nil), st.seasonRequests...)
}

func newFakeBiliProgressiveServer(t *testing.T, st *fakeBiliProgressiveState) *httptest.Server {
	t.Helper()
	return httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/x/web-interface/nav":
			_, _ = w.Write([]byte(`{"code":0,"data":{"isLogin":true,"mid":42,"wbi_img":{"img_url":"https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png","sub_url":"https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png"}}}`))
		case "/x/v3/fav/folder/created/list-all":
			st.mu.Lock()
			folders := append([]map[string]any(nil), st.folders...)
			st.mu.Unlock()
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 0,
				"data": map[string]any{"list": folders},
			})
		case "/x/v3/fav/folder/collected/list":
			_, _ = w.Write([]byte(`{"code":0,"data":{"list":[],"count":0,"has_more":false}}`))
		case "/x/v3/fav/resource/list":
			folderID, _ := strconv.ParseInt(r.URL.Query().Get("media_id"), 10, 64)
			pn, _ := strconv.Atoi(r.URL.Query().Get("pn"))
			st.mu.Lock()
			st.folderPages = append(st.folderPages, fmt.Sprintf("%d:%d", folderID, pn))
			pageFn := st.folderPage
			st.mu.Unlock()
			if pageFn == nil {
				http.NotFound(w, r)
				return
			}
			medias, hasMore := pageFn(folderID, pn)
			if medias == nil {
				medias = []map[string]any{}
			}
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 0,
				"data": map[string]any{
					"info":     map[string]any{"title": "学习"},
					"medias":   medias,
					"has_more": hasMore,
				},
			})
		case "/x/polymer/web-space/seasons_archives_list":
			seasonID, _ := strconv.ParseInt(r.URL.Query().Get("season_id"), 10, 64)
			mid := r.URL.Query().Get("mid")
			st.mu.Lock()
			st.seasonRequests = append(st.seasonRequests, fmt.Sprintf("%d:%s", seasonID, mid))
			archives := append([]map[string]any(nil), st.seasonArchives[seasonID]...)
			st.mu.Unlock()
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 0,
				"data": map[string]any{
					"meta":     map[string]any{"name": "合集一"},
					"page":     map[string]any{"total": len(archives), "page_size": 30},
					"archives": archives,
				},
			})
		default:
			http.NotFound(w, r)
		}
	}))
}

func folderMediaJSON(id int64) map[string]any {
	return bilibiliMediaJSON(id, "BV1aa411c7m"+strconv.FormatInt(id, 10), "学习视频"+strconv.FormatInt(id, 10), 1700000000+id)
}

func TestFavoriteService_LoadMoreScopeCreatesChildSeasonAndCleanupHandlesParent(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)
	account, err := credService.AddCookie(ctx, "bilibili", "主号", "SESSDATA=first")
	require.NoError(t, err)

	st := &fakeBiliProgressiveState{
		folders: []map[string]any{{"id": 101, "title": "学习", "media_count": 25}},
		folderPage: func(folderID int64, pn int) ([]map[string]any, bool) {
			if folderID != 101 {
				return nil, false
			}
			if pn == 1 {
				items := make([]map[string]any, 0, 20)
				for i := int64(1); i <= 20; i++ {
					items = append(items, folderMediaJSON(i))
				}
				return items, true
			}
			items := make([]map[string]any, 0, 4)
			for i := int64(21); i <= 24; i++ {
				items = append(items, folderMediaJSON(i))
			}
			items = append(items, map[string]any{
				"id":       301,
				"type":     21,
				"title":    "合集一",
				"upper":    map[string]any{"mid": 66, "name": "合集UP"},
				"fav_time": int64(1700000800),
			})
			return items, false
		},
		seasonArchives: map[int64][]map[string]any{
			301: {{
				"aid":     901,
				"bvid":    "BV901",
				"title":   "合集视频",
				"pic":     "https://i0.hdslb.com/901.jpg",
				"pubdate": int64(1700000700),
				"owner":   map[string]any{"mid": 66, "name": "合集UP"},
			}},
		},
	}
	server := newFakeBiliProgressiveServer(t, st)
	defer server.Close()

	newService := func() service.FavoriteService {
		return service.NewFavoriteService(favRepo, settingsRepo, credService, nil).
			WithHTTPClient(server.Client()).
			WithRequestDelay(0).
			WithAdapter(service.NewBilibiliFavoriteAdapter(server.URL).WithRequestDelay(0))
	}
	svc := newService()
	first, err := svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Empty(t, first[0].Error)
	require.Equal(t, 20, first[0].Added)

	scopes, err := favRepo.ListScopes(ctx, "bilibili", account.ID)
	require.NoError(t, err)
	require.Len(t, scopes, 1)
	folderScopeID := scopes[0].ID

	more, err := svc.LoadMoreScope(ctx, folderScopeID)
	require.NoError(t, err)
	require.Equal(t, 5, more.Added, "第 2 页 4 个视频 + 合集子范围 1 个视频")
	require.Equal(t, 24, more.Scope.Loaded, "父范围只累计视频条目，不把合集算进去也不虚补到 total")
	require.Equal(t, 25, more.Scope.Total)
	require.False(t, more.Scope.HasMore)

	scopes, err = favRepo.ListScopes(ctx, "bilibili", account.ID)
	require.NoError(t, err)
	require.Len(t, scopes, 2, "LoadMore 也应发现第 2 页的合集并创建子范围")
	var child model.FavoriteScope
	for _, item := range scopes {
		if item.Kind == model.FavoriteScopeKindBilibiliSeason {
			child = item
		}
	}
	require.NotZero(t, child.ID)
	require.Equal(t, "season:66:301", child.ExternalKey, "收藏夹内合集与收藏的合集共享规范键")
	require.Equal(t, "学习", child.Folder)
	require.Equal(t, 1, child.Total)
	require.Equal(t, 1, child.Loaded)
	require.False(t, child.HasMore)
	require.Contains(t, child.Meta, `"parentFolderId":101`)

	items, total, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 100})
	require.NoError(t, err)
	require.Equal(t, int64(25), total)
	seasonItems := 0
	for _, item := range items {
		if item.SourceItemID == "season:301:901" {
			seasonItems++
			require.Equal(t, "学习", item.Folder)
			require.Equal(t, child.ScopeKey, item.ScopeKey)
		}
	}
	require.Equal(t, 1, seasonItems, "合集条目使用规范 ID season:<seasonID>:<aid>")

	// 整来源同步只拉收藏夹首页：第 2 页的合集没出现在列表里，不能按 seen 清理；
	// 父收藏夹仍在时保留其子范围与条目，也不因为 loaded<total 重开 hasMore。
	second, err := newService().Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Empty(t, second[0].Error)
	scopes, err = favRepo.ListScopes(ctx, "bilibili", account.ID)
	require.NoError(t, err)
	require.Len(t, scopes, 2)
	for _, item := range scopes {
		if item.Kind == model.FavoriteScopeKindBilibiliFolder {
			require.False(t, item.HasMore)
			require.Equal(t, 24, item.Loaded)
		}
	}
	_, total, err = favRepo.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 100})
	require.NoError(t, err)
	require.Equal(t, int64(25), total)

	// 父收藏夹真被删：级联清理子合集范围与所有条目。
	st.setFolders(nil)
	third, err := newService().Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Empty(t, third[0].Error)
	scopes, err = favRepo.ListScopes(ctx, "bilibili", account.ID)
	require.NoError(t, err)
	require.Empty(t, scopes)
	_, total, err = favRepo.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 100})
	require.NoError(t, err)
	require.Zero(t, total)
}

func TestFavoriteService_LegacyFolderItemNotLinkedToChildSeason(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)
	account, err := credService.AddCookie(ctx, "bilibili", "主号", "SESSDATA=first")
	require.NoError(t, err)

	st := &fakeBiliProgressiveState{
		folders: []map[string]any{{"id": 101, "title": "学习", "media_count": 25}},
		folderPage: func(folderID int64, pn int) ([]map[string]any, bool) {
			if folderID != 101 {
				return nil, false
			}
			if pn == 1 {
				items := make([]map[string]any, 0, 20)
				for i := int64(1); i <= 20; i++ {
					items = append(items, folderMediaJSON(i))
				}
				return items, true
			}
			items := make([]map[string]any, 0, 5)
			for i := int64(21); i <= 24; i++ {
				items = append(items, folderMediaJSON(i))
			}
			items = append(items, map[string]any{
				"id": 301, "type": 21, "title": "合集一",
				"upper": map[string]any{"mid": 66, "name": "合集UP"}, "fav_time": int64(1700000800),
			})
			return items, false
		},
		seasonArchives: map[int64][]map[string]any{
			301: {{
				"aid": 901, "bvid": "BV901", "title": "合集视频",
				"pic": "https://i0.hdslb.com/901.jpg", "pubdate": int64(1700000700),
				"owner": map[string]any{"mid": 66, "name": "合集UP"},
			}},
		},
	}
	server := newFakeBiliProgressiveServer(t, st)
	defer server.Close()

	// 旧库「学习」收藏夹里有一条普通视频（无 scope_key），与稍后发现的新合集共用父收藏夹名。
	_, err = db.Exec(`
		INSERT INTO favorites (id, source, source_item_id, title, url, cover_url, summary, content, folder, kind, kind_source, saved_at, source_meta, created_at, updated_at)
		VALUES (900, 'bilibili', '101:9:900', '旧普通视频', 'https://www.bilibili.com/video/BV900', '', '', '', '学习', 'video', 'auto', '2026-01-01T00:00:00Z', '{}', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z')
	`)
	require.NoError(t, err)
	_, err = db.Exec(`INSERT INTO favorite_accounts (favorite_id, account_key, source, created_at) VALUES (900, ?, 'bilibili', '2026-01-01T00:00:00Z')`, account.ID)
	require.NoError(t, err)

	svc := service.NewFavoriteService(favRepo, settingsRepo, credService, nil).
		WithHTTPClient(server.Client()).
		WithRequestDelay(0).
		WithAdapter(service.NewBilibiliFavoriteAdapter(server.URL).WithRequestDelay(0))
	first, err := svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Empty(t, first[0].Error)

	scopes, err := favRepo.ListScopes(ctx, "bilibili", account.ID)
	require.NoError(t, err)
	require.Len(t, scopes, 1)
	more, err := svc.LoadMoreScope(ctx, scopes[0].ID)
	require.NoError(t, err)
	require.Equal(t, 5, more.Added, "第 2 页 4 个视频 + 合集子范围 1 个视频（合集首页确实被拉取，而非误用旧普通视频充当已完整）")

	scopes, err = favRepo.ListScopes(ctx, "bilibili", account.ID)
	require.NoError(t, err)
	var child model.FavoriteScope
	for _, item := range scopes {
		if item.Kind == model.FavoriteScopeKindBilibiliSeason {
			child = item
		}
	}
	require.NotZero(t, child.ID)
	require.Equal(t, "season:66:301", child.ExternalKey)
	require.Equal(t, 1, child.Loaded)
	var mislinked int
	require.NoError(t, db.QueryRow(`SELECT COUNT(*) FROM favorite_scope_items WHERE favorite_id = 900 AND scope_key = ?`, child.ScopeKey).Scan(&mislinked))
	require.Zero(t, mislinked, "旧普通收藏夹条目不能被误关联到合集范围")
}

func TestFavoriteService_HeadCompletePageCleansCancelledItemsEvenWhenResuming(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)
	_, err := credService.AddCookie(ctx, "bilibili", "主号", "SESSDATA=first")
	require.NoError(t, err)

	var mu sync.Mutex
	itemCount := 20
	totalCount := 25
	hasMore := true
	st := &fakeBiliProgressiveState{}
	st.setFolders([]map[string]any{{"id": 101, "title": "学习", "media_count": 25}})
	st.folderPage = func(folderID int64, pn int) ([]map[string]any, bool) {
		mu.Lock()
		count, total, more := itemCount, totalCount, hasMore
		mu.Unlock()
		_ = total
		items := make([]map[string]any, 0, count)
		for i := 1; i <= count; i++ {
			items = append(items, folderMediaJSON(int64(i)))
		}
		return items, more
	}
	server := newFakeBiliProgressiveServer(t, st)
	defer server.Close()
	newService := func() service.FavoriteService {
		return service.NewFavoriteService(favRepo, settingsRepo, credService, nil).
			WithHTTPClient(server.Client()).
			WithRequestDelay(0).
			WithAdapter(service.NewBilibiliFavoriteAdapter(server.URL).WithRequestDelay(0))
	}
	svc := newService()
	first, err := svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Equal(t, 20, first[0].Added)

	// 第 1 页直接变成完整 3 条（之前还在续拉）：首页即权威全量，清理其余旧条目。
	mu.Lock()
	itemCount, totalCount, hasMore = 3, 3, false
	mu.Unlock()
	st.setFolders([]map[string]any{{"id": 101, "title": "学习", "media_count": 3}})
	second, err := newService().Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Empty(t, second[0].Error)
	require.Equal(t, 17, second[0].Removed)
	_, total, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 100})
	require.NoError(t, err)
	require.Equal(t, int64(3), total)
	listed, err := svc.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 100})
	require.NoError(t, err)
	require.Len(t, listed.Scopes, 1)
	require.Equal(t, 3, listed.Scopes[0].Loaded)
	require.Equal(t, 3, listed.Scopes[0].Total)
	require.False(t, listed.Scopes[0].HasMore)

	// 已完整加载的范围再次刷新首页少了 1 条：同样回收取消的收藏。
	mu.Lock()
	itemCount, totalCount, hasMore = 2, 2, false
	mu.Unlock()
	st.setFolders([]map[string]any{{"id": 101, "title": "学习", "media_count": 2}})
	third, err := newService().Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Empty(t, third[0].Error)
	_, total, err = favRepo.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 100})
	require.NoError(t, err)
	require.Equal(t, int64(2), total)
}

func TestFavoriteService_LegacyUpgradeBackfillsScopesAndRestartsFromHead(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)
	account, err := credService.AddCookie(ctx, "bilibili", "主号", "SESSDATA=first")
	require.NoError(t, err)

	st := &fakeBiliProgressiveState{
		folders: []map[string]any{{"id": 101, "title": "猫猫", "media_count": 5}},
		folderPage: func(folderID int64, pn int) ([]map[string]any, bool) {
			if folderID != 101 || pn != 1 {
				return nil, false
			}
			items := make([]map[string]any, 0, 5)
			for i := int64(1); i <= 5; i++ {
				items = append(items, folderMediaJSON(i))
			}
			return items, false
		},
	}
	server := newFakeBiliProgressiveServer(t, st)
	defer server.Close()
	svc := service.NewFavoriteService(favRepo, settingsRepo, credService, nil).
		WithHTTPClient(server.Client()).
		WithRequestDelay(0).
		WithAdapter(service.NewBilibiliFavoriteAdapter(server.URL).WithRequestDelay(0))

	// 升级前旧库只有 3 条无 scope_key 的收藏（本地条数少于平台总数 5）。
	for i := 1; i <= 3; i++ {
		_, err = db.Exec(`
			INSERT INTO favorites (id, source, source_item_id, title, url, cover_url, summary, content, folder, kind, kind_source, saved_at, source_meta, created_at, updated_at)
			VALUES (?, 'bilibili', ?, ?, ?, '', '', '', '猫猫', 'video', 'auto', '2026-01-01T00:00:00Z', '{}', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z')
		`, 100+i, fmt.Sprintf("101:2:%d", i), fmt.Sprintf("学习视频%d", i), fmt.Sprintf("https://www.bilibili.com/video/BV1aa411c7m%d", i))
		require.NoError(t, err)
		_, err = db.Exec(`INSERT INTO favorite_accounts (favorite_id, account_key, source, created_at) VALUES (?, ?, 'bilibili', '2026-01-01T00:00:00Z')`, 100+i, account.ID)
		require.NoError(t, err)
	}

	first, err := svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Empty(t, first[0].Error)
	require.Equal(t, 2, first[0].Added)
	pages, _ := st.snapshotPages()
	require.Equal(t, []string{"101:1"}, pages, "旧库本地条数不足平台总数时保守从首页开始，不按错误数量跳到第 2 页")

	var scoped, linked int
	require.NoError(t, db.QueryRow(`SELECT COUNT(*) FROM favorites WHERE source = 'bilibili' AND TRIM(scope_key) != ''`).Scan(&scoped))
	require.Equal(t, 5, scoped)
	require.NoError(t, db.QueryRow(`SELECT COUNT(*) FROM favorite_scope_items WHERE source = 'bilibili'`).Scan(&linked))
	require.Equal(t, 5, linked)
	listed, err := svc.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 100})
	require.NoError(t, err)
	require.Len(t, listed.Scopes, 1)
	require.Equal(t, 5, listed.Scopes[0].Loaded)
	require.False(t, listed.Scopes[0].HasMore)

	// 知乎「赞同」范围按前缀匹配旧的「赞同的回答 / 赞同的文章 …」无 scope_key 条目。
	for i, folder := range []string{"赞同的回答", "赞同的文章", "我的收藏夹"} {
		_, err = db.Exec(`
			INSERT INTO favorites (id, source, source_item_id, title, url, cover_url, summary, content, folder, kind, kind_source, saved_at, source_meta, created_at, updated_at)
			VALUES (?, 'zhihu', ?, ?, ?, '', '', '', ?, 'article', 'auto', '2026-01-01T00:00:00Z', '{}', '2026-01-01T00:00:00Z', '2026-01-01T00:00:00Z')
		`, 200+i, fmt.Sprintf("vote:%d", i), fmt.Sprintf("回答%d", i), fmt.Sprintf("https://www.zhihu.com/question/1/answer/%d", i), folder)
		require.NoError(t, err)
		_, err = db.Exec(`INSERT INTO favorite_accounts (favorite_id, account_key, source, created_at) VALUES (?, 'pub_z', 'zhihu', '2026-01-01T00:00:00Z')`, 200+i)
		require.NoError(t, err)
	}
	n, err := favRepo.LinkLegacyItemsToScope(ctx, "zhihu", "pub_z", "pub_z|zhihu_voted|voted", "赞同", true, "")
	require.NoError(t, err)
	require.Equal(t, int64(2), n)
	var matched int
	require.NoError(t, db.QueryRow(`SELECT COUNT(*) FROM favorites WHERE source = 'zhihu' AND scope_key = 'pub_z|zhihu_voted|voted'`).Scan(&matched))
	require.Equal(t, 2, matched)
}

func TestFavoriteService_PublicFeedSyncReclaimsMissingItems(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	const twoItemRSS = `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0"><channel><title>动态</title><link>https://www.zhihu.com/people/luo-re</link><description>动态</description>
<item><title>洛惹赞同了文章: 赞同的文章标题</title><link>https://zhuanlan.zhihu.com/p/303</link><description><![CDATA[<p>赞同文章</p>]]></description><pubDate>Tue, 01 Dec 2026 08:00:00 GMT</pubDate></item>
<item><title>洛惹收藏了回答: 收藏的回答标题</title><link>https://www.zhihu.com/question/77/answer/88</link><description><![CDATA[<p>收藏回答</p>]]></description><pubDate>Sun, 29 Nov 2026 08:00:00 GMT</pubDate></item>
</channel></rss>`
	const oneItemRSS = `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0"><channel><title>动态</title><link>https://www.zhihu.com/people/luo-re</link><description>动态</description>
<item><title>洛惹赞同了文章: 赞同的文章标题</title><link>https://zhuanlan.zhihu.com/p/303</link><description><![CDATA[<p>赞同文章</p>]]></description><pubDate>Tue, 01 Dec 2026 08:00:00 GMT</pubDate></item>
</channel></rss>`

	var mu sync.Mutex
	feed := twoItemRSS
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/zhihu/people/activities/luo-re" {
			http.NotFound(w, r)
			return
		}
		mu.Lock()
		body := feed
		mu.Unlock()
		w.Header().Set("Content-Type", "application/rss+xml")
		_, _ = w.Write([]byte(body))
	}))
	defer server.Close()
	require.NoError(t, settingsRepo.Set(ctx, "plugin.rsshub.base_url", server.URL))

	svc := service.NewFavoriteService(favRepo, settingsRepo, credService, nil)
	_, err := svc.AddPublicAccount(ctx, "zhihu", "https://www.zhihu.com/people/luo-re", "")
	require.NoError(t, err)
	first, err := svc.Sync(ctx, "zhihu")
	require.NoError(t, err)
	require.Empty(t, first[0].Error)
	_, total, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "zhihu", Limit: 20})
	require.NoError(t, err)
	require.Equal(t, int64(2), total)

	mu.Lock()
	feed = oneItemRSS
	mu.Unlock()
	second, err := svc.Sync(ctx, "zhihu")
	require.NoError(t, err)
	require.Empty(t, second[0].Error)
	items, total, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "zhihu", Limit: 20})
	require.NoError(t, err)
	require.Equal(t, int64(1), total, "RSSHub feed 非截断时回收已消失条目")
	require.Len(t, items, 1)
	require.Equal(t, "https://zhuanlan.zhihu.com/p/303", items[0].URL)
	scopes, err := favRepo.ListScopes(ctx, "zhihu", "")
	require.NoError(t, err)
	require.Len(t, scopes, 1)
	require.Equal(t, model.FavoriteScopeKindPublicFeed, scopes[0].Kind)
	require.Equal(t, 1, scopes[0].Loaded)
	require.Equal(t, 1, scopes[0].Total)
	allSources, err := svc.List(ctx, repository.FavoriteListParams{Limit: 20})
	require.NoError(t, err)
	require.Len(t, allSources.Scopes, 1, "列表不带 source 时公开来源范围仍应可见且不被清理")
	scopes, err = favRepo.ListScopes(ctx, "zhihu", "")
	require.NoError(t, err)
	require.Len(t, scopes, 1)
}

func TestFavoriteRepository_DeleteScopeKeepsItemOwnedByAnotherScope(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	repo := repository.NewFavoriteRepository(db)

	item := model.Favorite{
		Source:       model.FavoriteSourceBilibili,
		SourceItemID: "shared-item",
		Title:        "共享合集视频",
		URL:          "https://www.bilibili.com/video/BV1share",
		Kind:         model.FavoriteKindVideo,
		KindSource:   model.FavoriteKindSourceAuto,
	}
	require.NoError(t, repo.UpsertMany(ctx, []model.Favorite{item}))
	items, _, err := repo.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 10})
	require.NoError(t, err)
	require.Len(t, items, 1)
	favID := items[0].ID
	require.NoError(t, repo.AddAccountLinks(ctx, "bilibili", "ck", []string{"shared-item"}))
	require.NoError(t, repo.AddScopeLinks(ctx, "bilibili", "scope-A", []string{"shared-item"}))
	require.NoError(t, repo.AddScopeLinks(ctx, "bilibili", "scope-B", []string{"shared-item"}))
	_, err = db.Exec(`UPDATE favorites SET scope_key = 'scope-B' WHERE id = ?`, favID)
	require.NoError(t, err)

	deleted, err := repo.DeleteFavoritesForScope(ctx, "bilibili", "ck", "scope-B")
	require.NoError(t, err)
	require.Zero(t, deleted, "条目仍属于另一个收藏夹时不能误删")
	items, _, err = repo.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 10})
	require.NoError(t, err)
	require.Len(t, items, 1)
	var scopeLinks int
	require.NoError(t, db.QueryRow(`SELECT COUNT(*) FROM favorite_scope_items WHERE favorite_id = ? AND scope_key = 'scope-A'`, favID).Scan(&scopeLinks))
	require.Equal(t, 1, scopeLinks)

	deleted, err = repo.DeleteFavoritesForScope(ctx, "bilibili", "ck", "scope-A")
	require.NoError(t, err)
	require.Equal(t, int64(1), deleted)
	_, total, err := repo.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 10})
	require.NoError(t, err)
	require.Zero(t, total)
}

func TestFavoriteService_ListScopesFiltersDeletedAccountScopes(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)
	_, err := credService.AddCookie(ctx, "bilibili", "主号", "SESSDATA=first")
	require.NoError(t, err)

	st := &fakeBiliProgressiveState{
		folders: []map[string]any{{"id": 101, "title": "学习", "media_count": 1}},
		folderPage: func(folderID int64, pn int) ([]map[string]any, bool) {
			return []map[string]any{folderMediaJSON(1)}, false
		},
	}
	server := newFakeBiliProgressiveServer(t, st)
	defer server.Close()
	svc := service.NewFavoriteService(favRepo, settingsRepo, credService, nil).
		WithHTTPClient(server.Client()).
		WithRequestDelay(0).
		WithAdapter(service.NewBilibiliFavoriteAdapter(server.URL).WithRequestDelay(0))
	_, err = svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	scopes, err := favRepo.ListScopes(ctx, "bilibili", "")
	require.NoError(t, err)
	require.Len(t, scopes, 1)
	allSources, err := svc.List(ctx, repository.FavoriteListParams{Limit: 20})
	require.NoError(t, err)
	require.Len(t, allSources.Scopes, 1, "列表不带 source 时不能把已有账号的范围误判成孤儿")
	scopes, err = favRepo.ListScopes(ctx, "bilibili", "")
	require.NoError(t, err)
	require.Len(t, scopes, 1, "空 source 查询不应清理存活账号的范围")

	require.NoError(t, credService.DeleteCookie(ctx, "bilibili"))
	listed, err := svc.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 20})
	require.NoError(t, err)
	require.Empty(t, listed.Scopes, "账号已删除时不再返回孤儿收藏夹范围")
	scopes, err = favRepo.ListScopes(ctx, "bilibili", "")
	require.NoError(t, err)
	require.Empty(t, scopes, "孤儿范围记录被顺手清理")
	_, total, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 20})
	require.NoError(t, err)
	require.Equal(t, int64(1), total, "已同步的收藏条目保留")
}

func TestFavoriteService_ConcurrentLoadMoreSameSourceSerializesPages(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)
	_, err := credService.AddCookie(ctx, "bilibili", "主号", "SESSDATA=first")
	require.NoError(t, err)

	st := &fakeBiliProgressiveState{
		folders: []map[string]any{{"id": 101, "title": "学习", "media_count": 100}},
		folderPage: func(folderID int64, pn int) ([]map[string]any, bool) {
			start := (pn - 1) * 20
			items := make([]map[string]any, 0, 20)
			for i := 1; i <= 20; i++ {
				items = append(items, folderMediaJSON(int64(start+i)))
			}
			return items, pn*20 < 100
		},
	}
	server := newFakeBiliProgressiveServer(t, st)
	defer server.Close()
	svc := service.NewFavoriteService(favRepo, settingsRepo, credService, nil).
		WithHTTPClient(server.Client()).
		WithRequestDelay(0).
		WithAdapter(service.NewBilibiliFavoriteAdapter(server.URL).WithRequestDelay(0))
	_, err = svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	scopes, err := favRepo.ListScopes(ctx, "bilibili", "")
	require.NoError(t, err)
	require.Len(t, scopes, 1)
	scopeID := scopes[0].ID
	st.resetRequests()

	var wg sync.WaitGroup
	errs := make([]error, 2)
	for i := range errs {
		wg.Add(1)
		go func(index int) {
			defer wg.Done()
			_, errs[index] = svc.LoadMoreScope(ctx, scopeID)
		}(i)
	}
	wg.Wait()
	require.NoError(t, errs[0])
	require.NoError(t, errs[1])
	pages, _ := st.snapshotPages()
	require.Equal(t, []string{"101:2", "101:3"}, pages, "同来源并发续拉按来源互斥串行，不会重复拉同一页")
	scopes, err = favRepo.ListScopes(ctx, "bilibili", "")
	require.NoError(t, err)
	require.Equal(t, 60, scopes[0].Loaded)
	require.True(t, scopes[0].HasMore)
}

func TestFavoriteService_ZhihuVotedAndSegmentsCursorLoadMore(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		switch r.URL.Path {
		case "/api/v4/me":
			_, _ = w.Write([]byte(`{"id":"hash123","url_token":"tester","name":"Tester"}`))
		case "/api/v4/people/tester/collections":
			_, _ = w.Write([]byte(`{"data":[],"paging":{"is_end":true}}`))
		case "/api/v4/members/tester/following-favlists":
			_, _ = w.Write([]byte(`{"data":[],"paging":{"is_end":true}}`))
		case "/api/v3/moments/tester/activities":
			cursor := r.URL.Query().Get("cursor")
			if cursor == "" {
				activities := make([]map[string]any, 0, 20)
				for i := 0; i < 20; i++ {
					activities = append(activities, map[string]any{
						"verb": "VOTE_UP",
						"target": map[string]any{
							"type": "answer", "id": fmt.Sprintf("v%d", i), "excerpt": fmt.Sprintf("赞同 %d", i),
							"content": "<p>赞同正文</p>", "created_time": 1700000000 + i,
							"question": map[string]any{"id": fmt.Sprintf("qv%d", i), "title": fmt.Sprintf("赞同问题 %d", i)},
							"author":   map[string]any{"name": "答主", "url_token": "author"},
						},
					})
				}
				_ = json.NewEncoder(w).Encode(map[string]any{
					"data":   activities,
					"paging": map[string]any{"is_end": false, "next": "/api/v3/moments/tester/activities?limit=20&cursor=2"},
				})
				return
			}
			_ = json.NewEncoder(w).Encode(map[string]any{
				"data": []map[string]any{{
					"verb": "VOTE_UP",
					"target": map[string]any{
						"type": "article", "id": "v20", "excerpt": "赞同文章", "content": "<p>文章正文</p>",
						"created_time": 1700000020, "title": "第二页赞同文章",
						"author": map[string]any{"name": "作者", "url_token": "author2"},
					},
				}},
				"paging": map[string]any{"is_end": true},
			})
		case "/api/v4/members/hash123/segments":
			offset, _ := strconv.Atoi(r.URL.Query().Get("offset"))
			if offset == 0 {
				segments := make([]map[string]any, 0, 20)
				for i := 0; i < 20; i++ {
					segments = append(segments, map[string]any{
						"id": fmt.Sprintf("seg%d", i), "content": fmt.Sprintf("划线 %d", i), "created_time": 1700000100 + i,
						"source_content": map[string]any{
							"type": "answer", "id": fmt.Sprintf("s%d", i), "excerpt": fmt.Sprintf("划线摘要 %d", i),
							"content": "<p>划线正文</p>", "created_time": 1700000100 + i,
							"question": map[string]any{"id": fmt.Sprintf("qs%d", i), "title": fmt.Sprintf("划线问题 %d", i)},
							"author":   map[string]any{"name": "划线答主", "url_token": "author"},
						},
					})
				}
				_ = json.NewEncoder(w).Encode(map[string]any{
					"data":   segments,
					"paging": map[string]any{"is_end": false, "next": "/api/v4/members/hash123/segments?limit=20&offset=20"},
				})
				return
			}
			_ = json.NewEncoder(w).Encode(map[string]any{
				"data": []map[string]any{{
					"id": "seg20", "content": "第二页划线", "created_time": 1700000120,
					"source_content": map[string]any{
						"type": "article", "id": "s20", "excerpt": "第二页划线摘要", "content": "<p>第二页划线正文</p>",
						"title": "第二页划线文章", "created_time": 1700000120,
						"author": map[string]any{"name": "作者", "url_token": "author2"},
					},
				}},
				"paging": map[string]any{"is_end": true},
			})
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
	require.Empty(t, first[0].Error)

	listed, err := svc.List(ctx, repository.FavoriteListParams{Source: "zhihu", Limit: 100})
	require.NoError(t, err)
	byKind := map[string]service.FavoriteScopeProgress{}
	for _, scope := range listed.Scopes {
		byKind[scope.Kind] = scope
	}
	voted := byKind[model.FavoriteScopeKindZhihuVoted]
	require.Equal(t, 20, voted.Loaded)
	require.True(t, voted.HasMore)
	segments := byKind[model.FavoriteScopeKindZhihuSegments]
	require.Equal(t, 20, segments.Loaded)
	require.True(t, segments.HasMore)

	votedID, err := strconv.ParseInt(voted.ID, 10, 64)
	require.NoError(t, err)
	page, err := svc.LoadMoreScope(ctx, votedID)
	require.NoError(t, err)
	require.Equal(t, 1, page.Added, "赞同第二页只多出 1 条不重复内容")
	require.Equal(t, 21, page.Scope.Loaded)
	require.False(t, page.Scope.HasMore)

	segmentsID, err := strconv.ParseInt(segments.ID, 10, 64)
	require.NoError(t, err)
	page, err = svc.LoadMoreScope(ctx, segmentsID)
	require.NoError(t, err)
	require.Equal(t, 1, page.Added)
	require.Equal(t, 21, page.Scope.Loaded)
	require.False(t, page.Scope.HasMore)
}

func TestFavoriteService_SeasonKeptWhileAnyParentFolderRemains(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)
	account, err := credService.AddCookie(ctx, "bilibili", "主号", "SESSDATA=first")
	require.NoError(t, err)

	st := &fakeBiliProgressiveState{
		folders: []map[string]any{
			{"id": 101, "title": "学习", "media_count": 21},
			{"id": 102, "title": "工作", "media_count": 21},
		},
		folderPage: func(folderID int64, pn int) ([]map[string]any, bool) {
			if folderID != 101 && folderID != 102 {
				return nil, false
			}
			if pn == 1 {
				items := make([]map[string]any, 0, 20)
				base := folderID * 1000
				for i := int64(1); i <= 20; i++ {
					items = append(items, folderMediaJSON(base+i))
				}
				return items, true
			}
			return []map[string]any{{
				"id": 301, "type": 21, "title": "合集一",
				"upper": map[string]any{"mid": 66, "name": "合集UP"}, "fav_time": int64(1700000800),
			}}, false
		},
		seasonArchives: map[int64][]map[string]any{
			301: {{
				"aid": 901, "bvid": "BV901", "title": "合集视频",
				"pic": "https://i0.hdslb.com/901.jpg", "pubdate": int64(1700000700),
				"owner": map[string]any{"mid": 66, "name": "合集UP"},
			}},
		},
	}
	server := newFakeBiliProgressiveServer(t, st)
	defer server.Close()

	svc := service.NewFavoriteService(favRepo, settingsRepo, credService, nil).
		WithHTTPClient(server.Client()).
		WithRequestDelay(0).
		WithAdapter(service.NewBilibiliFavoriteAdapter(server.URL).WithRequestDelay(0))
	_, err = svc.Sync(ctx, "bilibili")
	require.NoError(t, err)

	scopes, err := favRepo.ListScopes(ctx, "bilibili", account.ID)
	require.NoError(t, err)
	require.Len(t, scopes, 2)
	var folder101, folder102 model.FavoriteScope
	for _, sc := range scopes {
		switch sc.ExternalKey {
		case "folder:owned:101":
			folder101 = sc
		case "folder:owned:102":
			folder102 = sc
		}
	}
	require.NotZero(t, folder101.ID)
	require.NotZero(t, folder102.ID)

	_, err = svc.LoadMoreScope(ctx, folder101.ID)
	require.NoError(t, err)
	_, err = svc.LoadMoreScope(ctx, folder102.ID)
	require.NoError(t, err)

	scopes, err = favRepo.ListScopes(ctx, "bilibili", account.ID)
	require.NoError(t, err)
	var child model.FavoriteScope
	for _, sc := range scopes {
		if sc.Kind == model.FavoriteScopeKindBilibiliSeason {
			child = sc
		}
	}
	require.NotZero(t, child.ID)
	require.Contains(t, child.Meta, `"parentFolderIds":[101,102]`, "同一合集出现在两个收藏夹时记录全部父夹")

	// 删除收藏夹 101，合集仍属于收藏夹 102（只在第 2 页出现，本次同步首页没碰到它）。
	st.setFolders([]map[string]any{{"id": 102, "title": "工作", "media_count": 21}})
	_, err = svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	scopes, err = favRepo.ListScopes(ctx, "bilibili", account.ID)
	require.NoError(t, err)
	kept := false
	for _, sc := range scopes {
		if sc.ScopeKey == child.ScopeKey {
			kept = true
		}
	}
	require.True(t, kept, "仍有父收藏夹存在时不能级联清理合集范围")
}
