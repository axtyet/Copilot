package service_test

import (
	"context"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"

	"github.com/stretchr/testify/require"

	"krss/backend/internal/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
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
		{name: "bilibili home", source: "bilibili", input: "https://space.bilibili.com/12345", wantSource: "bilibili", wantUID: "12345", wantRoutes: []string{"/bilibili/user/like/12345", "/bilibili/user/fav/12345"}},
		{name: "bilibili favlist", source: "bilibili", input: "space.bilibili.com/12345/favlist?fid=999", wantSource: "bilibili", wantUID: "12345", wantRoutes: []string{"/bilibili/user/like/12345", "/bilibili/fav/12345/999"}},
		{name: "bilibili rsshub route", source: "bilibili", input: "/bilibili/user/like/12345", wantSource: "bilibili", wantUID: "12345", wantRoutes: []string{"/bilibili/user/like/12345"}},
		{name: "zhihu home", source: "zhihu", input: "https://www.zhihu.com/people/luo-re", wantSource: "zhihu", wantUID: "luo-re", wantRoutes: []string{"/zhihu/people/activities/luo-re"}},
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

const bilibiliLikeRSS = `<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0"><channel><title>点赞</title><link>https://space.bilibili.com/12345</link><description>点赞</description>
<item>
  <title>公开点赞的视频</title>
  <link>https://www.bilibili.com/video/BV1xx411c7mD?spm=1</link>
  <description><![CDATA[<p><img src="https://i0.hdslb.com/cover.jpg"/>视频简介</p>]]></description>
  <author>UP主甲</author>
  <pubDate>Tue, 01 Dec 2026 10:00:00 GMT</pubDate>
</item>
</channel></rss>`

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
		switch r.URL.Path {
		case "/bilibili/user/like/12345":
			_, _ = w.Write([]byte(bilibiliLikeRSS))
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
	require.Len(t, publicBili.Routes, 2)
	_, err = svc.AddPublicAccount(ctx, "zhihu", "https://www.zhihu.com/people/luo-re", "")
	require.NoError(t, err)

	results, err := svc.Sync(ctx, model.FavoriteSourceBilibili)
	require.NoError(t, err)
	require.Len(t, results, 1)
	require.Empty(t, results[0].Error)
	require.Empty(t, results[0].Warnings)
	require.Equal(t, 4, results[0].Added)

	// 两个 Cookie 账号都参与了同步
	require.ElementsMatch(t, []string{"SESSDATA=one", "SESSDATA=two"}, adapter.cookies)
	require.Contains(t, strings.Join(requested, "\n"), "/bilibili/user/like/12345?key=secret")
	require.Contains(t, strings.Join(requested, "\n"), "/bilibili/user/fav/12345?key=secret")

	allItems, allTotal, err := favRepo.List(ctx, repository.FavoriteListParams{Source: model.FavoriteSourceBilibili, Limit: 20})
	require.NoError(t, err)
	require.Equal(t, int64(4), allTotal)
	titles := make([]string, 0, len(allItems))
	for _, item := range allItems {
		titles = append(titles, item.Title)
	}
	require.ElementsMatch(t, []string{"账号一收藏", "账号二收藏", "公开点赞的视频", "公开收藏的视频"}, titles)

	// Zhihu 公开动态：只保留赞同/收藏，评论/关注类动态被过滤；正文与目录信息入库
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
