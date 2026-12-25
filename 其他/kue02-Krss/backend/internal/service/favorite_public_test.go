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

func TestFavoritePublicAccount_Parse(t *testing.T) {
	cases := []struct {
		name       string
		source     string
		input      string
		wantSource string
		wantRoutes []string
		wantUID    string
		wantErr    bool
	}{
		{name: "bilibili home", source: "bilibili", input: "https://space.bilibili.com/12345", wantSource: "bilibili", wantUID: "12345", wantRoutes: []string{"/bilibili/user/fav/12345"}},
		{name: "bilibili home auto detect", source: "", input: "https://space.bilibili.com/238280295", wantSource: "bilibili", wantUID: "238280295", wantRoutes: []string{"/bilibili/user/fav/238280295"}},
		{name: "bilibili favlist", source: "bilibili", input: "space.bilibili.com/12345/favlist?fid=999", wantSource: "bilibili", wantUID: "12345", wantRoutes: []string{"/bilibili/fav/12345/999"}},
		{name: "bilibili fav rsshub route", source: "bilibili", input: "/bilibili/user/fav/12345", wantSource: "bilibili", wantUID: "12345", wantRoutes: []string{"/bilibili/user/fav/12345"}},
		{name: "bilibili like route rejected", source: "bilibili", input: "/bilibili/user/like/12345", wantErr: true},
		{name: "zhihu home", source: "zhihu", input: "https://www.zhihu.com/people/luo-re", wantSource: "zhihu", wantUID: "luo-re", wantRoutes: []string{"/zhihu/people/activities/luo-re"}},
		{name: "zhihu home auto detect", source: "", input: "https://www.zhihu.com/people/luo-re", wantSource: "zhihu", wantUID: "luo-re", wantRoutes: []string{"/zhihu/people/activities/luo-re"}},
		{name: "zhihu collection", source: "zhihu", input: "https://www.zhihu.com/collection/26444956", wantSource: "zhihu", wantUID: "26444956", wantRoutes: []string{"/zhihu/collection/26444956"}},
		{name: "zhihu rsshub route", source: "zhihu", input: "https://rsshub.example.com/zhihu/people/activities/luo-re?key=x", wantSource: "zhihu", wantUID: "luo-re", wantRoutes: []string{"/zhihu/people/activities/luo-re"}},
		{name: "x unsupported", source: "x", input: "https://x.com/foo", wantErr: true},
		{name: "invalid", source: "zhihu", input: "https://example.com/foo", wantErr: true},
	}
	for _, tc := range cases {
		t.Run(tc.name, func(t *testing.T) {
			db := testutil.NewTestDB(t)
			ctx := context.Background()
			svc := service.NewFavoriteService(
				repository.NewFavoriteRepository(db),
				repository.NewSettingsRepository(db),
				service.NewSiteCredentialService(repository.NewSettingsRepository(db)),
				nil,
			)
			account, err := svc.AddPublicAccount(ctx, tc.source, tc.input, "")
			if tc.wantErr {
				require.Error(t, err)
				return
			}
			require.NoError(t, err)
			require.Equal(t, tc.wantSource, account.Source)
			require.Equal(t, tc.wantUID, account.UID)
			require.Equal(t, tc.wantRoutes, account.Routes)
			require.NotEmpty(t, account.ID)
		})
	}
}

const bilibiliFavRSS = `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0"><channel><title>收藏</title><link>https://space.bilibili.com/12345</link><description>收藏</description>
<item>
  <title>公开收藏的视频</title>
  <link>https://www.bilibili.com/video/BV1yy411c7mE</link>
  <description><![CDATA[<p>收藏简介</p>]]></description>
  <pubDate>Mon, 30 Nov 2026 10:00:00 GMT</pubDate>
</item>
</channel></rss>`

const zhihuActivitiesRSS = `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0"><channel><title>动态</title><link>https://www.zhihu.com/people/luo-re</link><description>动态</description>
<item>
  <title>洛惹赞同了文章: 赞同的文章标题</title>
  <link>https://zhuanlan.zhihu.com/p/303</link>
  <description><![CDATA[<p>赞同文章的<strong>完整正文</strong></p><img src="//pic.example.com/vote.jpg"/>]]></description>
  <pubDate>Tue, 01 Dec 2026 08:00:00 GMT</pubDate>
</item>
<item>
  <title>洛惹收藏了回答: 收藏的回答标题</title>
  <link>https://www.zhihu.com/question/77/answer/88</link>
  <description><![CDATA[<p>收藏回答正文</p>]]></description>
  <pubDate>Sun, 29 Nov 2026 08:00:00 GMT</pubDate>
</item>
<item>
  <title>洛惹关注了问题: 不相关动态</title>
  <link>https://www.zhihu.com/question/99</link>
  <description><![CDATA[<p>不该进入收藏</p>]]></description>
</item>
</channel></rss>`

func TestFavoriteService_SyncMultiAccountsAndPublicRSSHub(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)
	require.NoError(t, settingsRepo.Set(ctx, "plugin.rsshub.base_url", "http://placeholder"))
	require.NoError(t, settingsRepo.Set(ctx, "plugin.rsshub.access_key", "secret"))

	var mu sync.Mutex
	var requested []string
	rssServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		requested = append(requested, r.URL.Path+"?"+r.URL.RawQuery)
		mu.Unlock()
		if r.URL.Query().Get("key") != "secret" {
			http.Error(w, "missing key", http.StatusForbidden)
			return
		}
		w.Header().Set("Content-Type", "application/rss+xml")
		w.WriteHeader(http.StatusOK)
		switch r.URL.Path {
		case "/bilibili/user/fav/12345":
			_, _ = w.Write([]byte(bilibiliFavRSS))
		case "/zhihu/people/activities/luo-re":
			_, _ = w.Write([]byte(zhihuActivitiesRSS))
		default:
			http.NotFound(w, r)
		}
	}))
	defer rssServer.Close()
	require.NoError(t, settingsRepo.Set(ctx, "plugin.rsshub.base_url", rssServer.URL))

	adapter := &stubFavoriteAdapter{
		id: model.FavoriteSourceBilibili,
		fetchByCookie: map[string][]model.Favorite{
			"SESSDATA=one": {{SourceItemID: "1:2:100", Title: "账号一收藏", URL: "https://www.bilibili.com/video/BV1aa411c7mA"}},
			"SESSDATA=two": {{SourceItemID: "1:2:200", Title: "账号二收藏", URL: "https://www.bilibili.com/video/BV1bb411c7mB"}},
		},
	}
	svc := service.NewFavoriteService(favRepo, settingsRepo, credService, nil).WithAdapter(adapter)

	_, err := credService.AddCookie(ctx, "bilibili", "主号", "SESSDATA=one")
	require.NoError(t, err)
	_, err = credService.AddCookie(ctx, "bilibili", "小号", "SESSDATA=two")
	require.NoError(t, err)

	publicBili, err := svc.AddPublicAccount(ctx, "bilibili", "https://space.bilibili.com/12345", "")
	require.NoError(t, err)
	require.Equal(t, []string{"/bilibili/user/fav/12345"}, publicBili.Routes, "B站公开主页只拉收藏，不再挂点赞路由")
	_, err = svc.AddPublicAccount(ctx, "zhihu", "https://www.zhihu.com/people/luo-re", "")
	require.NoError(t, err)

	results, err := svc.Sync(ctx, model.FavoriteSourceBilibili)
	require.NoError(t, err)
	require.Len(t, results, 1)
	require.Empty(t, results[0].Error)
	require.Empty(t, results[0].Warnings)
	require.Equal(t, 3, results[0].Added)

	// 两个 Cookie 账号都参与了同步
	require.ElementsMatch(t, []string{"SESSDATA=one", "SESSDATA=two"}, adapter.cookies)
	require.Contains(t, strings.Join(requested, "\n"), "/bilibili/user/fav/12345?key=secret")
	require.NotContains(t, strings.Join(requested, "\n"), "/bilibili/user/like/")

	allItems, allTotal, err := favRepo.List(ctx, repository.FavoriteListParams{Source: model.FavoriteSourceBilibili, Limit: 20})
	require.NoError(t, err)
	require.Equal(t, int64(3), allTotal)
	titles := make([]string, 0, len(allItems))
	for _, item := range allItems {
		titles = append(titles, item.Title)
	}
	require.ElementsMatch(t, []string{"账号一收藏", "账号二收藏", "公开收藏的视频"}, titles)

	// Zhihu 公开动态：只保留动态流里的赞同/收藏，回答/发布（公开动态）与关注等被过滤；正文与目录信息入库
	zhihuResults, err := svc.Sync(ctx, model.FavoriteSourceZhihu)
	require.NoError(t, err)
	require.Len(t, zhihuResults, 1)
	require.Empty(t, zhihuResults[0].Error)
	require.Equal(t, 2, zhihuResults[0].Added)
	zhihuItems, zhihuTotal, err := favRepo.List(ctx, repository.FavoriteListParams{Source: model.FavoriteSourceZhihu, Limit: 20})
	require.NoError(t, err)
	require.Equal(t, int64(2), zhihuTotal)
	var voted, saved model.Favorite
	for _, item := range zhihuItems {
		switch item.Folder {
		case "公开赞同":
			voted = item
		case "公开收藏":
			saved = item
		}
	}
	require.Equal(t, "赞同的文章标题", voted.Title)
	require.Equal(t, "https://zhuanlan.zhihu.com/p/303", voted.URL)
	require.Equal(t, "https://pic.example.com/vote.jpg", voted.CoverURL)
	require.Contains(t, voted.Content, "完整正文")
	require.Equal(t, "洛惹", voted.Author)
	require.Equal(t, "收藏的回答标题", saved.Title)
	require.Equal(t, "https://www.zhihu.com/question/77/answer/88", saved.URL)
	require.Equal(t, "收藏回答正文", saved.Summary)
}

const zhihuContentActivitiesRSS = `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0"><channel><title>龙虎山·三奇的知乎动态</title><link>https://www.zhihu.com/people/sanqidaozhang</link><description>动态</description>
<item>
  <title><![CDATA[龙虎山·三奇赞同了文章: 赞同的文章标题<br /><p><a href="https://zhuanlan.zhihu.com/p/303">查看</a></p>]]></title>
  <link>https://zhuanlan.zhihu.com/p/303</link>
  <description><![CDATA[<p>赞同文章正文</p>]]></description>
  <pubDate>Fri, 25 Dec 2026 08:00:00 GMT</pubDate>
</item>
<item>
  <title><![CDATA[龙虎山·三奇收藏了回答: 收藏的回答标题]]></title>
  <link>https://www.zhihu.com/question/2103463869909944111/answer/2119426812996605255</link>
  <description><![CDATA[<p>回答正文</p>]]></description>
  <pubDate>Thu, 24 Dec 2026 08:00:00 GMT</pubDate>
</item>
<item>
  <title><![CDATA[龙虎山·三奇发布了视频: 居民区蛇频繁出没怎么办？<br /><p><a href="https://www.zhihu.com/topic/1">#蛇</a></p>]]></title>
  <link>https://www.zhihu.com/pin/2047273333562126434</link>
  <description><![CDATA[<p>视频正文</p><img src="https://picx.zhimg.com/video.jpg"/>]]></description>
  <pubDate>Fri, 25 Dec 2026 08:00:00 GMT</pubDate>
</item>
<item>
  <title><![CDATA[龙虎山·三奇回答了问题: 数学退出主科地位，你赞同吗？]]></title>
  <link>https://www.zhihu.com/question/2103463869909944111/answer/2119426812996605256</link>
  <description><![CDATA[<p>回答正文2</p>]]></description>
  <pubDate>Thu, 24 Dec 2026 08:00:00 GMT</pubDate>
</item>
<item>
  <title><![CDATA[龙虎山·三奇关注了问题: 非内容动态]]></title>
  <link>https://www.zhihu.com/question/99</link>
  <description><![CDATA[<p>不该进入收藏</p>]]></description>
</item>
</channel></rss>`

func TestFavoriteService_ZhihuPublicActivitiesKeepsContentActions(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)
	rssServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/zhihu/people/activities/sanqidaozhang" {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", "application/rss+xml")
		_, _ = w.Write([]byte(zhihuContentActivitiesRSS))
	}))
	defer rssServer.Close()
	require.NoError(t, settingsRepo.Set(ctx, "plugin.rsshub.base_url", rssServer.URL))

	svc := service.NewFavoriteService(favRepo, settingsRepo, credService, nil)
	_, err := svc.AddPublicAccount(ctx, "zhihu", "https://www.zhihu.com/people/sanqidaozhang", "")
	require.NoError(t, err)

	results, err := svc.Sync(ctx, model.FavoriteSourceZhihu)
	require.NoError(t, err)
	require.Len(t, results, 1)
	require.Empty(t, results[0].Error)
	require.Equal(t, 2, results[0].Added, "只保留动态流里的赞同/收藏，回答/发布/关注均被过滤")

	items, total, err := favRepo.List(ctx, repository.FavoriteListParams{Source: model.FavoriteSourceZhihu, Limit: 20})
	require.NoError(t, err)
	require.Equal(t, int64(2), total)
	byURL := map[string]model.Favorite{}
	for _, item := range items {
		byURL[item.URL] = item
	}
	article, ok := byURL["https://zhuanlan.zhihu.com/p/303"]
	require.True(t, ok)
	require.Equal(t, "赞同的文章标题", article.Title)
	require.Equal(t, "龙虎山·三奇", article.Author)
	require.Equal(t, "公开赞同", article.Folder)
	answer, ok := byURL["https://www.zhihu.com/question/2103463869909944111/answer/2119426812996605255"]
	require.True(t, ok)
	require.Equal(t, "收藏的回答标题", answer.Title)
	require.Equal(t, "公开收藏", answer.Folder)
	_, ok = byURL["https://www.zhihu.com/pin/2047273333562126434"]
	require.False(t, ok, "发布视频属于公开动态，不再入库")
	_, ok = byURL["https://www.zhihu.com/question/2103463869909944111/answer/2119426812996605256"]
	require.False(t, ok, "回答属于公开动态，不再入库")
}

func TestFavoriteService_ZhihuPublicSyncPrunesLegacyActivityItems(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)
	now := time.Now().UTC()
	rssServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path != "/zhihu/people/activities/sanqidaozhang" {
			http.NotFound(w, r)
			return
		}
		w.Header().Set("Content-Type", "application/rss+xml")
		_, _ = w.Write([]byte(zhihuContentActivitiesRSS))
	}))
	defer rssServer.Close()
	require.NoError(t, settingsRepo.Set(ctx, "plugin.rsshub.base_url", rssServer.URL))

	svc := service.NewFavoriteService(favRepo, settingsRepo, credService, nil)
	account, err := svc.AddPublicAccount(ctx, "zhihu", "https://www.zhihu.com/people/sanqidaozhang", "")
	require.NoError(t, err)
	err = favRepo.UpsertMany(ctx, []model.Favorite{
		{Source: model.FavoriteSourceZhihu, SourceItemID: "public:zhihu:pin:legacy", Folder: "公开动态", Title: "旧公开动态", URL: "https://www.zhihu.com/pin/1", SavedAt: now},
	})
	require.NoError(t, err)
	require.NoError(t, favRepo.SyncAccountLinks(ctx, model.FavoriteSourceZhihu, []string{account.ID}, map[string][]string{
		"public:zhihu:pin:legacy": {account.ID},
	}))

	_, err = svc.Sync(ctx, model.FavoriteSourceZhihu)
	require.NoError(t, err)
	items, total, err := favRepo.List(ctx, repository.FavoriteListParams{Source: model.FavoriteSourceZhihu, Limit: 20})
	require.NoError(t, err)
	require.Equal(t, int64(2), total)
	for _, item := range items {
		require.NotEqual(t, "公开动态", item.Folder)
		require.NotEqual(t, "public:zhihu:pin:legacy", item.SourceItemID)
	}
}

func TestFavoriteService_PublicAccountPartialFailureKeepsLocal(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)
	rssServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		http.Error(w, "<html><body>Error Message: upstream fail Route: "+r.URL.Path+"</body></html>", http.StatusServiceUnavailable)
	}))
	defer rssServer.Close()
	require.NoError(t, settingsRepo.Set(ctx, "plugin.rsshub.base_url", rssServer.URL))

	svc := service.NewFavoriteService(favRepo, settingsRepo, credService, nil)
	_, err := svc.AddPublicAccount(ctx, "zhihu", "https://www.zhihu.com/people/luo-re", "")
	require.NoError(t, err)
	results, err := svc.Sync(ctx, model.FavoriteSourceZhihu)
	require.NoError(t, err)
	require.Len(t, results, 1)
	require.Contains(t, results[0].Error, "HTTP 503")
	require.Contains(t, results[0].Error, "公开来源")

	statuses, err := svc.Status(ctx)
	require.NoError(t, err)
	for _, status := range statuses {
		if status.Source == model.FavoriteSourceZhihu {
			require.True(t, status.Configured)
			require.Equal(t, 0, status.CookieCount)
			require.Equal(t, 1, status.PublicCount)
			require.True(t, status.SupportsPublic)
			require.Contains(t, status.LastError, "HTTP 503")
		}
		if status.Source == model.FavoriteSourceX {
			require.False(t, status.SupportsPublic)
		}
	}
}

func TestFavoriteService_PublicAccountUsesFallbackRoute(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)
	rssServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/rss+xml")
		switch r.URL.Path {
		case "/bilibili/user/fav/238280295":
			_, _ = w.Write([]byte(bilibiliFavRSS))
		default:
			http.NotFound(w, r)
		}
	}))
	defer rssServer.Close()
	require.NoError(t, settingsRepo.Set(ctx, "plugin.rsshub.base_url", rssServer.URL))
	svc := service.NewFavoriteService(favRepo, settingsRepo, credService, nil)

	// 单入口：source 留空，从主页 URL 自动识别 B 站。
	account, err := svc.AddPublicAccount(ctx, "", "https://space.bilibili.com/238280295", "")
	require.NoError(t, err)
	require.Equal(t, model.FavoriteSourceBilibili, account.Source)
	require.Equal(t, "B站 UID 238280295", account.Label)
	require.Equal(t, []string{"/bilibili/user/fav/238280295"}, account.Routes)

	results, err := svc.Sync(ctx, model.FavoriteSourceBilibili)
	require.NoError(t, err)
	require.Len(t, results, 1)
	require.Empty(t, results[0].Error)
	require.Equal(t, 1, results[0].Added)
}

func TestFavoriteService_PublicAccountErrorExtractsRSSHubReason(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)
	rssServer := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		w.WriteHeader(http.StatusServiceUnavailable)
		switch r.URL.Path {
		case "/bilibili/user/fav/238280295":
			_, _ = w.Write([]byte(`<!doctype html><html><body><h1>Welcome to RSSHub!</h1><p>Error Message: Error: this route is empty, please check the original site or <a href="https://github.com/DIYgod/RSSHub/issues/new/choose">create an issue</a> Route: /bilibili/user/fav/:uid</p></body></html>`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer rssServer.Close()
	require.NoError(t, settingsRepo.Set(ctx, "plugin.rsshub.base_url", rssServer.URL))
	svc := service.NewFavoriteService(favRepo, settingsRepo, credService, nil)
	_, err := svc.AddPublicAccount(ctx, "", "https://space.bilibili.com/238280295", "")
	require.NoError(t, err)

	results, err := svc.Sync(ctx, model.FavoriteSourceBilibili)
	require.NoError(t, err)
	require.Len(t, results, 1)
	require.Contains(t, results[0].Error, "HTTP 503")
	require.Contains(t, results[0].Error, "没有公开收藏数据")
	require.Contains(t, results[0].Error, "请在 B站空间「收藏」中将收藏夹设为公开")
	require.NotContains(t, results[0].Error, "未公开点赞")
	require.NotContains(t, results[0].Error, "Welcome to RSSHub")
}

func TestFavoriteService_PublicBilibiliLikeRouteIsNotPulled(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	var requested []string
	var mu sync.Mutex
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		requested = append(requested, r.URL.Path)
		mu.Unlock()
		switch r.URL.Path {
		case "/x/web-interface/card":
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"code":0,"data":{"card":{"name":"测试UP","face":""}}}`))
		case "/x/v3/fav/folder/created/list-all":
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"code":0,"data":{"list":[{"id":101,"title":"收藏夹A","media_count":1}]}}`))
		case "/x/v3/fav/resource/list":
			w.Header().Set("Content-Type", "application/json")
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 0,
				"data": map[string]any{
					"info":     map[string]any{"title": "收藏夹A"},
					"medias":   []map[string]any{bilibiliMediaJSON(1001, "BV1aa411c7mA", "收藏夹视频", 1700000100)},
					"has_more": false,
				},
			})
		case "/bilibili/user/like/12345":
			http.Error(w, "like route must not be requested", http.StatusInternalServerError)
		case "/bilibili/user/fav/12345":
			http.Error(w, "direct fav should handle this without RSSHub", http.StatusInternalServerError)
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()
	require.NoError(t, settingsRepo.Set(ctx, "plugin.rsshub.base_url", server.URL))
	// 模拟旧版本保存的公开来源：routes 里同时有 like 和 fav。
	legacy := `[{"id":"pub_legacy","source":"bilibili","input":"https://space.bilibili.com/12345","label":"旧公开来源","uid":"12345","routes":["/bilibili/user/like/12345","/bilibili/user/fav/12345"],"createdAt":"2026-12-25T00:00:00Z"}]`
	require.NoError(t, settingsRepo.Set(ctx, "favorites.public_accounts", legacy))

	svc := service.NewFavoriteService(
		favRepo, settingsRepo, credService,
		network.NewClientFactoryForTest(server.Client()),
	).WithBilibiliAPIBase(server.URL)

	results, err := svc.Sync(ctx, model.FavoriteSourceBilibili)
	require.NoError(t, err)
	require.Len(t, results, 1)
	require.Empty(t, results[0].Error)
	require.Equal(t, 1, results[0].Added)
	mu.Lock()
	joined := strings.Join(requested, "\n")
	mu.Unlock()
	require.Contains(t, joined, "/x/v3/fav/folder/created/list-all")
	require.NotContains(t, joined, "/bilibili/user/like/")
	require.NotContains(t, joined, "/bilibili/user/fav/")
}

func TestFavoriteService_TruncatedPublicRefreshStillPrunesLegacyLike(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	// 旧版本遗留：公开点赞条目 + 归属到旧公开账号。
	require.NoError(t, favRepo.UpsertMany(ctx, []model.Favorite{{
		Source:       model.FavoriteSourceBilibili,
		SourceItemID: "public:bilibili:like:BV1legacy",
		Title:        "旧公开点赞",
		URL:          "https://www.bilibili.com/video/BV1legacy",
		Folder:       "公开点赞",
		SavedAt:      time.Now().UTC(),
	}}))
	require.NoError(t, favRepo.SyncAccountLinks(ctx, model.FavoriteSourceBilibili, []string{"pub_legacy"}, map[string][]string{
		"public:bilibili:like:BV1legacy": {"pub_legacy"},
	}))

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/x/web-interface/card":
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"code":0,"data":{"card":{"name":"测试UP","face":""}}}`))
		case "/x/v3/fav/folder/created/list-all":
			w.Header().Set("Content-Type", "application/json")
			_, _ = w.Write([]byte(`{"code":0,"data":{"list":[{"id":101,"title":"收藏夹A","media_count":1},{"id":102,"title":"失败收藏夹","media_count":1}]}}`))
		case "/x/v3/fav/resource/list":
			w.Header().Set("Content-Type", "application/json")
			if r.URL.Query().Get("media_id") == "102" {
				http.Error(w, "folder failed", http.StatusInternalServerError)
				return
			}
			_ = json.NewEncoder(w).Encode(map[string]any{
				"code": 0,
				"data": map[string]any{
					"info":     map[string]any{"title": "收藏夹A"},
					"medias":   []map[string]any{bilibiliMediaJSON(1001, "BV1aa411c7mA", "收藏夹视频", 1700000100)},
					"has_more": false,
				},
			})
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()
	require.NoError(t, settingsRepo.Set(ctx, "plugin.rsshub.base_url", server.URL))
	legacy := `[{"id":"pub_legacy","source":"bilibili","input":"https://space.bilibili.com/12345","label":"旧公开来源","uid":"12345","routes":["/bilibili/user/like/12345","/bilibili/user/fav/12345"],"createdAt":"2026-12-25T00:00:00Z"}]`
	require.NoError(t, settingsRepo.Set(ctx, "favorites.public_accounts", legacy))

	svc := service.NewFavoriteService(
		favRepo, settingsRepo, credService,
		network.NewClientFactoryForTest(server.Client()),
	).WithBilibiliAPIBase(server.URL)

	results, err := svc.Sync(ctx, model.FavoriteSourceBilibili)
	require.NoError(t, err)
	require.Len(t, results, 1)
	require.Empty(t, results[0].Error)
	require.True(t, results[0].Truncated, "有收藏夹失败应按截断处理，保留未拉到的正常收藏")
	require.Equal(t, 1, results[0].Removed, "即使截断，也要清掉旧版公开点赞")

	items, total, err := favRepo.List(ctx, repository.FavoriteListParams{Source: model.FavoriteSourceBilibili, Limit: 20})
	require.NoError(t, err)
	require.Equal(t, int64(1), total)
	require.Len(t, items, 1)
	require.NotEqual(t, "公开点赞", items[0].Folder)
	require.Equal(t, "收藏夹A", items[0].Folder)
}

func TestFavoriteService_DeletePublicAccountImmediatelyCleansItsData(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)
	svc := service.NewFavoriteService(favRepo, settingsRepo, credService, nil)

	account, err := svc.AddPublicAccount(ctx, "zhihu", "https://www.zhihu.com/people/sanqidaozhang", "")
	require.NoError(t, err)
	now := time.Now().UTC()
	require.NoError(t, favRepo.UpsertMany(ctx, []model.Favorite{
		{Source: "zhihu", SourceItemID: "pub-only", Title: "只属于公开账号", URL: "https://example.com/pub-only", SavedAt: now},
		{Source: "zhihu", SourceItemID: "pub-shared", Title: "公开与登录共享", URL: "https://example.com/pub-shared", SavedAt: now},
	}))
	require.NoError(t, favRepo.SyncAccountLinks(ctx, "zhihu", []string{account.ID, "cookie-1"}, map[string][]string{
		"pub-only":   {account.ID},
		"pub-shared": {account.ID, "cookie-1"},
	}))
	scope, err := favRepo.UpsertScope(ctx, model.FavoriteScope{
		ScopeKey: account.ID + "|public_feed|rsshub", Source: "zhihu", AccountKey: account.ID,
		Kind: model.FavoriteScopeKindPublicFeed, ExternalKey: "rsshub", Title: "RSSHub 公开内容",
		Total: 2, Loaded: 2, UpdatedAt: now,
	})
	require.NoError(t, err)
	require.NoError(t, favRepo.AddScopeLinks(ctx, "zhihu", scope.ScopeKey, []string{"pub-only", "pub-shared"}))

	require.NoError(t, svc.DeletePublicAccount(ctx, account.ID))

	items, total, err := favRepo.List(ctx, repository.FavoriteListParams{Source: "zhihu", Limit: 20})
	require.NoError(t, err)
	require.Equal(t, int64(1), total, "删除公开账号应立即清掉它独占的条目，共享条目保留")
	require.Equal(t, "pub-shared", items[0].SourceItemID)
	scopes, err := favRepo.ListScopes(ctx, "zhihu", account.ID)
	require.NoError(t, err)
	require.Empty(t, scopes)
	var links int
	require.NoError(t, db.QueryRow(`SELECT COUNT(*) FROM favorite_scope_items WHERE scope_key = ?`, scope.ScopeKey).Scan(&links))
	require.Zero(t, links)
}
