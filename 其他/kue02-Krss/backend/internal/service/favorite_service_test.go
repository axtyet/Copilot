package service_test

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/repository"
	"krss/backend/internal/repository/testutil"
	"krss/backend/internal/service"
)

func TestZhihuAdapter_FetchAndRemove(t *testing.T) {
	var mu sync.Mutex
	var deleteSigned string
	var deleteMethod string

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		require.Equal(t, "101_3_3.0", r.Header.Get("x-zse-93"))
		require.Contains(t, r.Header.Get("x-zse-96"), "2.0_")
		switch {
		case r.URL.Path == "/api/v4/me":
			// 与插件 JS 算法对齐的固定向量（pathname 相同，签名不含 host）
			require.Equal(t, "2.0_JiqOBSvfUuTt28VKHDHpMzuS8bXtWHl6KbmGWzgWMXU8YrBDtzqqlG30fvtuMYVa", r.Header.Get("x-zse-96"))
			_, _ = w.Write([]byte(`{"id":"e8002099d78754129be0180a00890361","url_token":"tester","name":"Tester"}`))
		case r.URL.Path == "/api/v4/people/tester/collections":
			_, _ = w.Write([]byte(`{"data":[{"id":11,"title":"我的收藏","item_count":2}],"paging":{"is_end":true}}`))
		case r.URL.Path == "/api/v4/collections/11/items":
			_, _ = w.Write([]byte(`{
				"data":[
					{"created_time":1700000000,"content":{"type":"answer","id":101,"url":"/question/9/answer/101","content":"<p>回答正文</p>","excerpt":"<em>回答</em>摘要","created_time":1690000000,"question":{"id":9,"title":"问题标题"},"author":{"name":"张三","url_token":"zhangsan"}}},
					{"created_time":1700000100,"content":{"type":"article","id":202,"title":"文章标题","url":"https://zhuanlan.zhihu.com/p/202","excerpt":"文章摘要","image_url":"//pic.example.com/a.jpg","created_time":1690000100,"author":{"name":"李四","url_token":"lisi"}}}
				],"paging":{"is_end":true}}`))
		case r.URL.Path == "/api/v4/collections/11/items/101" && r.Method == http.MethodDelete:
			mu.Lock()
			deleteSigned = r.Header.Get("x-zse-96")
			deleteMethod = r.Method
			mu.Unlock()
			w.WriteHeader(http.StatusNoContent)
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	adapter := service.NewZhihuFavoriteAdapter(server.URL).WithRequestDelay(0)
	// 不带 d_c0 时签名与已知固定向量一致（算法与 zhihucomments 插件同一套）
	items, truncated, err := adapter.Fetch(context.Background(), server.Client(), "z_c0=zzz")
	require.NoError(t, err)
	require.False(t, truncated)
	require.Len(t, items, 2)

	answer := items[0]
	require.Equal(t, model.FavoriteSourceZhihu, answer.Source)
	require.Equal(t, "11:answer:101", answer.SourceItemID)
	require.Equal(t, "问题标题 · 张三", answer.Title)
	require.Equal(t, "https://www.zhihu.com/question/9/answer/101", answer.URL)
	require.Equal(t, "回答摘要", answer.Summary)
	require.Equal(t, "<p>回答正文</p>", answer.Content)
	require.Equal(t, "我的收藏", answer.Folder)
	require.Equal(t, int64(1700000000), answer.SavedAt.Unix())

	article := items[1]
	require.Equal(t, "文章标题", article.Title)
	require.Equal(t, "https://zhuanlan.zhihu.com/p/202", article.URL)
	require.Equal(t, "https://pic.example.com/a.jpg", article.CoverURL)

	require.NoError(t, adapter.Remove(context.Background(), server.Client(), "d_c0=abc; z_c0=zzz", answer))
	mu.Lock()
	require.Equal(t, http.MethodDelete, deleteMethod)
	require.Contains(t, deleteSigned, "2.0_")
	mu.Unlock()
}

func TestZhihuAdapter_StringIDsAndVotedActivities(t *testing.T) {
	var mu sync.Mutex
	var voteMethod, votePath, voteBody string

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.URL.Path == "/api/v4/me":
			_, _ = w.Write([]byte(`{"id":"e8002099d78754129be0180a00890361","url_token":"tester","name":"Tester"}`))
		case r.URL.Path == "/api/v4/people/tester/collections":
			// 收藏夹 id 也返回字符串
			_, _ = w.Write([]byte(`{"data":[{"id":"11","title":"我的收藏","item_count":2}],"paging":{"is_end":true}}`))
		case r.URL.Path == "/api/v4/collections/11/items":
			// 真实知乎接口 content.id / question.id 是字符串，曾导致 int64 反序列化失败
			_, _ = w.Write([]byte(`{
				"data":[
					{"created_time":1700000000,"content":{"type":"answer","id":"101","url":"/question/9/answer/101","excerpt":"<em>回答</em>摘要","created_time":1690000000,"question":{"id":"9","title":"问题标题"},"author":{"name":"张三","url_token":"zhangsan"}}},
					{"created_time":1700000100,"content":{"type":"article","id":"202","title":"文章标题","url":"https://zhuanlan.zhihu.com/p/202","excerpt":"文章摘要","created_time":1690000100,"author":{"name":"李四","url_token":"lisi"}}}
				],"paging":{"is_end":true}}`))
		case r.URL.Path == "/api/v3/moments/tester/activities":
			// 赞同动态：101 已在收藏夹（去重），303 是赞同的文章，404 是赞同的回答；非赞同动作忽略
			_, _ = w.Write([]byte(`{"data":[
				{"verb":"ANSWER_VOTE_UP","type":"feed","created_time":1700000200,"target":{"type":"answer","id":"101","excerpt":"重复","question":{"id":"9","title":"问题标题"},"author":{"name":"张三","url_token":"zhangsan"}}},
				{"verb":"QUESTION_FOLLOW","type":"feed","created_time":1700000250,"target":{"type":"question","id":"777","title":"只关注的问题"}},
				{"verb":"ARTICLE_VOTE_UP","type":"feed","created_time":1700000300,"target":{"type":"article","id":"303","title":"赞同的文章","excerpt_new":"来自赞同的文章摘要","image_url":"//pic.example.com/vote.jpg","created_time":1690000300,"author":{"name":"王五","url_token":"wangwu"}}},
				{"verb":"ANSWER_VOTE_UP","type":"feed","created_time":1700000400,"target":{"type":"answer","id":"404","url":"https://api.zhihu.com/answers/404","content":"<p>赞同的回答<b>正文</b></p>","created_time":1690000400,"question":{"id":"10","title":"另一个问题"},"author":{"name":"赵六","url_token":"zhaoliu"}}}
			],"paging":{"is_end":true}}`))
		case r.URL.Path == "/api/v4/answers/404/voters" && r.Method == http.MethodPost:
			raw, _ := io.ReadAll(r.Body)
			mu.Lock()
			voteMethod, votePath, voteBody = r.Method, r.URL.Path, string(raw)
			mu.Unlock()
			_, _ = w.Write([]byte(`{"success":true}`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	adapter := service.NewZhihuFavoriteAdapter(server.URL).WithRequestDelay(0)
	items, truncated, err := adapter.Fetch(context.Background(), server.Client(), "z_c0=zzz")
	require.NoError(t, err)
	require.False(t, truncated)
	require.Len(t, items, 4)

	require.Equal(t, "11:answer:101", items[0].SourceItemID)
	require.Equal(t, "https://www.zhihu.com/question/9/answer/101", items[0].URL)
	require.Equal(t, "文章标题", items[1].Title)

	votedArticle := items[2]
	require.Equal(t, "vote:article:303", votedArticle.SourceItemID)
	require.Equal(t, "赞同的文章", votedArticle.Title)
	require.Equal(t, "https://zhuanlan.zhihu.com/p/303", votedArticle.URL)
	require.Equal(t, "赞同的文章", votedArticle.Folder)
	require.Equal(t, "来自赞同的文章摘要", votedArticle.Summary)
	require.Equal(t, "https://pic.example.com/vote.jpg", votedArticle.CoverURL)
	require.Equal(t, int64(1700000300), votedArticle.SavedAt.Unix())

	votedAnswer := items[3]
	require.Equal(t, "vote:answer:404", votedAnswer.SourceItemID)
	require.Equal(t, "另一个问题 · 赵六", votedAnswer.Title)
	require.Equal(t, "https://www.zhihu.com/question/10/answer/404", votedAnswer.URL)
	require.Equal(t, `<p>赞同的回答<b>正文</b></p>`, votedAnswer.Content)
	require.Equal(t, "赞同的回答", votedAnswer.Folder)
	require.Equal(t, "赞同的回答正文", votedAnswer.Summary)

	// 取消赞同走 /voters {"vote":0}
	require.NoError(t, adapter.Remove(context.Background(), server.Client(), "z_c0=zzz", votedAnswer))
	mu.Lock()
	require.Equal(t, http.MethodPost, voteMethod)
	require.Equal(t, "/api/v4/answers/404/voters", votePath)
	require.JSONEq(t, `{"vote":0}`, voteBody)
	mu.Unlock()
}

func TestZhihuAdapter_VotedFallbackToV4Activities(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/api/v4/me":
			_, _ = w.Write([]byte(`{"id":"u1","url_token":"tester","name":"Tester"}`))
		case "/api/v4/people/tester/collections":
			_, _ = w.Write([]byte(`{"data":[],"paging":{"is_end":true}}`))
		case "/api/v3/moments/tester/activities":
			http.NotFound(w, r)
		case "/api/v4/members/tester/activities":
			_, _ = w.Write([]byte(`{"data":[{"verb":"ANSWER_VOTE_UP","created_time":1700000500,"target":{"type":"answer","id":"505","content":"<p>兜底接口的回答</p>","question":{"id":"12","title":"兜底问题"},"author":{"name":"小明"}}}],"paging":{"is_end":true}}`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	adapter := service.NewZhihuFavoriteAdapter(server.URL).WithRequestDelay(0)
	items, truncated, err := adapter.Fetch(context.Background(), server.Client(), "z_c0=zzz")
	require.NoError(t, err)
	require.False(t, truncated)
	require.Len(t, items, 1)
	require.Equal(t, "vote:answer:505", items[0].SourceItemID)
	require.Equal(t, "赞同的回答", items[0].Folder)
	require.Equal(t, "兜底接口的回答", items[0].Summary)
}

func TestZhihuAdapter_VotedEndpointsNotFoundDoesNotBreakCollections(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/api/v4/me":
			_, _ = w.Write([]byte(`{"id":"u1","url_token":"tester","name":"Tester"}`))
		case "/api/v4/people/tester/collections":
			_, _ = w.Write([]byte(`{"data":[],"paging":{"is_end":true}}`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	adapter := service.NewZhihuFavoriteAdapter(server.URL).WithRequestDelay(0)
	items, _, err := adapter.Fetch(context.Background(), server.Client(), "z_c0=zzz")
	require.NoError(t, err)
	require.Empty(t, items)
}

func TestBilibiliAdapter_FetchAndRemove(t *testing.T) {
	var mu sync.Mutex
	var gotResources, gotCSRF, gotMediaID string

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		require.Equal(t, "SESSDATA=sess; bili_jct=csrf123", r.Header.Get("Cookie"))
		switch r.URL.Path {
		case "/x/web-interface/nav":
			_, _ = w.Write([]byte(`{"code":0,"data":{"isLogin":true,"mid":42,"wbi_img":{"img_url":"https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png","sub_url":"https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png"}}}`))
		case "/x/v3/fav/folder/created/list-all":
			require.Equal(t, "42", r.URL.Query().Get("up_mid"))
			require.NotEmpty(t, r.URL.Query().Get("w_rid"))
			require.NotEmpty(t, r.URL.Query().Get("wts"))
			_, _ = w.Write([]byte(`{"code":0,"data":{"list":[{"id":100,"title":"学习","media_count":1}]}}`))
		case "/x/v3/fav/resource/list":
			require.Equal(t, "100", r.URL.Query().Get("media_id"))
			require.NotEmpty(t, r.URL.Query().Get("w_rid"))
			_, _ = w.Write([]byte(`{"code":0,"data":{"info":{"title":"学习"},"has_more":false,"medias":[{"id":555,"bvid":"BV1xx411c7mD","title":"视频标题","cover":"http://i0.hdslb.com/a.jpg","intro":"视频简介","page":1,"duration":120,"upper":{"mid":7,"name":"UP主"},"ctime":1690000000,"pubtime":1690000001,"fav_time":1700000000,"type":2}]}}`))
		case "/x/v3/fav/resource/batch-del":
			require.NoError(t, r.ParseForm())
			mu.Lock()
			gotResources = r.Form.Get("resources")
			gotCSRF = r.Form.Get("csrf")
			gotMediaID = r.Form.Get("media_id")
			mu.Unlock()
			_, _ = w.Write([]byte(`{"code":0,"message":"0"}`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	adapter := service.NewBilibiliFavoriteAdapter(server.URL)
	items, truncated, err := adapter.Fetch(context.Background(), server.Client(), "SESSDATA=sess; bili_jct=csrf123")
	require.NoError(t, err)
	require.False(t, truncated)
	require.Len(t, items, 1)
	item := items[0]
	require.Equal(t, model.FavoriteSourceBilibili, item.Source)
	require.Equal(t, "100:2:555", item.SourceItemID)
	require.Equal(t, "视频标题", item.Title)
	require.Equal(t, "https://www.bilibili.com/video/BV1xx411c7mD", item.URL)
	require.Equal(t, "https://i0.hdslb.com/a.jpg", item.CoverURL)
	require.Equal(t, "UP主", item.Author)
	require.Equal(t, "学习", item.Folder)
	require.Equal(t, int64(1700000000), item.SavedAt.Unix())

	require.NoError(t, adapter.Remove(context.Background(), server.Client(), "SESSDATA=sess; bili_jct=csrf123", item))
	mu.Lock()
	require.Equal(t, "555:2", gotResources)
	require.Equal(t, "csrf123", gotCSRF)
	require.Equal(t, "100", gotMediaID)
	mu.Unlock()
}

func TestXAdapter_FetchAndRemove(t *testing.T) {
	var mu sync.Mutex
	var deletedTweetID string

	page1 := `{
		"data":{"bookmark_timeline_v2":{"timeline":{"instructions":[
			{"type":"TimelineAddEntries","entries":[
				{"entryId":"tweet-111","content":{"itemContent":{"tweet_results":{"result":{
					"__typename":"TweetWithVisibilityResults",
					"rest_id":"111",
					"legacy":{
						"full_text":"第一条书签 &amp; 文字",
						"created_at":"Wed Oct 10 20:19:24 +0000 2018",
						"extended_entities":{"media":[{"media_url_https":"https://pbs.twimg.com/media/a.jpg"}]}
					},
					"core":{"user_results":{"result":{"legacy":{"name":"Alice","screen_name":"alice","profile_image_url_https":"https://pbs.twimg.com/a.png"}}}}
				}}}}},
				{"entryId":"cursor-bottom-1","content":{"entryType":"TimelineTimelineCursor","cursorType":"Bottom","value":"cursor-2"}}
			]}]}}},"errors":[]}`
	page2 := `{
		"data":{"bookmark_timeline_v2":{"timeline":{"instructions":[
			{"type":"TimelineAddEntries","entries":[
				{"entryId":"tweet-222","content":{"itemContent":{"tweet_results":{"result":{"rest_id":"222","legacy":{"full_text":"第二条","created_at":"Thu Oct 11 20:19:24 +0000 2018"},"core":{"user_results":{"result":{"legacy":{"name":"Bob","screen_name":"bob"}}}}}}}}}
			]}]}}},"errors":[]}`

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		require.Equal(t, "Bearer "+"AAAAAAAAAAAAAAAAAAAAANRILgAAAAAAnNwIzUejRCOuH5E6I8xnZz4puTs%3D1Zv7ttfk8LF81IUq16cHjhLTvJu4FA33AGWWjCpTnA", r.Header.Get("authorization"))
		require.Equal(t, "ct0-value", r.Header.Get("x-csrf-token"))
		require.Contains(t, r.Header.Get("cookie"), "auth_token=token")
		switch {
		case strings.Contains(r.URL.Path, "/Bookmarks"):
			require.Contains(t, r.URL.Path, "RV1g3b8n_SGOHwkqKYSCFw")
			require.Contains(t, r.URL.Query().Get("features"), "graphql_timeline_v2_bookmark_timeline")
			if r.URL.Query().Get("variables") != "" && strings.Contains(r.URL.Query().Get("variables"), "cursor-2") {
				_, _ = w.Write([]byte(page2))
				return
			}
			_, _ = w.Write([]byte(page1))
		case strings.Contains(r.URL.Path, "/DeleteBookmark"):
			var body struct {
				Variables struct {
					TweetID string `json:"tweet_id"`
				} `json:"variables"`
			}
			require.NoError(t, json.NewDecoder(r.Body).Decode(&body))
			mu.Lock()
			deletedTweetID = body.Variables.TweetID
			mu.Unlock()
			_, _ = w.Write([]byte(`{}`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	adapter := service.NewXFavoriteAdapter(server.URL)
	items, truncated, err := adapter.Fetch(context.Background(), server.Client(), "auth_token=token; ct0=ct0-value")
	require.NoError(t, err)
	require.False(t, truncated)
	require.Len(t, items, 2)
	require.Equal(t, "111", items[0].SourceItemID)
	require.Equal(t, "第一条书签 & 文字", items[0].Summary)
	require.Equal(t, "Alice", items[0].Author)
	require.Equal(t, "https://x.com/alice/status/111", items[0].URL)
	require.Equal(t, "https://pbs.twimg.com/media/a.jpg", items[0].CoverURL)
	require.True(t, items[0].SavedAt.IsZero())
	require.Equal(t, "222", items[1].SourceItemID)
	require.Equal(t, "https://x.com/bob/status/222", items[1].URL)

	require.NoError(t, adapter.Remove(context.Background(), server.Client(), "auth_token=token; ct0=ct0-value", items[0]))
	mu.Lock()
	require.Equal(t, "111", deletedTweetID)
	mu.Unlock()
}

type stubFavoriteAdapter struct {
	id                string
	mu                sync.Mutex
	fetchItems        []model.Favorite
	fetchByCookie     map[string][]model.Favorite
	fetchErrByCookie  map[string]error
	truncatedByCookie map[string]bool
	cookies           []string
	truncated         bool
	fetchErr          error
	removeErr         error
	removed           []string
}

func (s *stubFavoriteAdapter) ID() string   { return s.id }
func (s *stubFavoriteAdapter) Name() string { return s.id }
func (s *stubFavoriteAdapter) Fetch(ctx context.Context, client *http.Client, cookie string) ([]model.Favorite, bool, error) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.cookies = append(s.cookies, cookie)
	if err := s.fetchErrByCookie[cookie]; err != nil {
		return nil, false, err
	}
	if s.fetchErr != nil {
		return nil, false, s.fetchErr
	}
	items := s.fetchItems
	if s.fetchByCookie != nil {
		items = s.fetchByCookie[cookie]
	}
	truncated := s.truncated
	if s.truncatedByCookie != nil {
		truncated = s.truncatedByCookie[cookie]
	}
	return append([]model.Favorite(nil), items...), truncated, nil
}
func (s *stubFavoriteAdapter) Remove(ctx context.Context, client *http.Client, cookie string, fav model.Favorite) error {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.removeErr != nil {
		return s.removeErr
	}
	s.removed = append(s.removed, fav.SourceItemID)
	return nil
}

func TestFavoriteService_SyncReconcileAndRemove(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	// 旧插件键里已有 B站 Cookie → 统一凭证层回退读取仍能读到（兼容历史数据）。
	require.NoError(t, settingsRepo.Set(ctx, "plugin.bilicomments.bili_cookie", "SESSDATA=old"))
	require.Equal(t, "SESSDATA=old", credService.GetCookie(ctx, "bilibili"))

	adapter := &stubFavoriteAdapter{id: model.FavoriteSourceBilibili}
	favService := service.NewFavoriteService(favRepo, settingsRepo, credService, nil).WithAdapter(adapter)
	_, err := favService.SaveSiteCookie(ctx, "bilibili", "", "SESSDATA=new")
	require.NoError(t, err)
	require.Equal(t, "SESSDATA=new", credService.GetCookie(ctx, "bilibili"))

	// 未配置来源：单源同步给出错误，不 panic
	results, err := favService.Sync(ctx, model.FavoriteSourceZhihu)
	require.NoError(t, err)
	require.Len(t, results, 1)
	require.Contains(t, results[0].Error, "未登录")

	// 第一次同步：2 条（一条平台给收藏时间，一条不给 → 服务补时间）
	adapter.fetchItems = []model.Favorite{
		{SourceItemID: "a", Title: "第一条", URL: "https://example.com/a", SavedAt: time.Unix(1700000000, 0).UTC()},
		{SourceItemID: "b", Title: "第二条", URL: "https://example.com/b"},
	}
	results, err = favService.Sync(ctx, "")
	require.NoError(t, err)
	require.Len(t, results, 1)
	require.Empty(t, results[0].Error)
	require.Equal(t, 2, results[0].Added)
	require.Equal(t, 0, results[0].Removed)

	list, err := favService.List(ctx, repository.FavoriteListParams{Source: model.FavoriteSourceBilibili})
	require.NoError(t, err)
	require.Equal(t, int64(2), list.Total)
	require.Equal(t, int64(2), list.Counts[model.FavoriteSourceBilibili])
	require.Equal(t, int64(0), list.Counts[model.FavoriteSourceZhihu])

	// 第二次同步：平台侧删掉 b（只剩 a）→ a 保留原 id / 原 savedAt，b 被清理
	adapter.fetchItems = []model.Favorite{
		{SourceItemID: "a", Title: "第一条（改）", URL: "https://example.com/a", SavedAt: time.Unix(1700000000, 0).UTC()},
	}
	results, err = favService.Sync(ctx, model.FavoriteSourceBilibili)
	require.NoError(t, err)
	require.Equal(t, 1, results[0].Updated)
	require.Equal(t, 1, results[0].Removed)
	list, err = favService.List(ctx, repository.FavoriteListParams{})
	require.NoError(t, err)
	require.Equal(t, int64(1), list.Total)
	require.Equal(t, "第一条（改）", list.Items[0].Title)

	// truncated：抓取被页数上限截断时不清理缺失项
	adapter.fetchItems = []model.Favorite{
		{SourceItemID: "a", Title: "第一条（改）", URL: "https://example.com/a"},
		{SourceItemID: "c", Title: "新来的", URL: "https://example.com/c"},
	}
	adapter.truncated = true
	results, err = favService.Sync(ctx, model.FavoriteSourceBilibili)
	require.NoError(t, err)
	require.Equal(t, 0, results[0].Removed)
	list, err = favService.List(ctx, repository.FavoriteListParams{})
	require.NoError(t, err)
	require.Equal(t, int64(2), list.Total)

	// 取消收藏：平台失败时本地保留
	target := list.Items[0]
	adapter.removeErr = errors.New("平台拒绝")
	require.Error(t, favService.Remove(ctx, target.ID))
	list, err = favService.List(ctx, repository.FavoriteListParams{})
	require.NoError(t, err)
	require.Equal(t, int64(2), list.Total)

	adapter.removeErr = nil
	require.NoError(t, favService.Remove(ctx, target.ID))
	list, err = favService.List(ctx, repository.FavoriteListParams{})
	require.NoError(t, err)
	require.Equal(t, int64(1), list.Total)
	require.Contains(t, adapter.removed, target.SourceItemID)

	// 状态里带上次同步时间 / 数量
	statuses, err := favService.Status(ctx)
	require.NoError(t, err)
	require.Len(t, statuses, 3)
	require.Equal(t, model.FavoriteSourceBilibili, statuses[0].Source)
	require.True(t, statuses[0].Configured)
	require.NotNil(t, statuses[0].LastSyncAt)
	require.Equal(t, int64(1), statuses[0].Count)
	require.False(t, statuses[1].Configured)
}
func TestFavoriteService_KindClassificationAndManualOverride(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	adapter := &stubFavoriteAdapter{id: model.FavoriteSourceBilibili}
	favService := service.NewFavoriteService(favRepo, settingsRepo, credService, nil).WithAdapter(adapter)
	_, err := favService.SaveSiteCookie(ctx, "bilibili", "", "SESSDATA=x")
	require.NoError(t, err)

	adapter.fetchItems = []model.Favorite{
		{SourceItemID: "v1", Title: "视频", URL: "https://www.bilibili.com/video/BV1xx411c7mD", SavedAt: time.Unix(1700000000, 0).UTC()},
		{SourceItemID: "a1", Title: "文章", URL: "https://zhuanlan.zhihu.com/p/123456", SavedAt: time.Unix(1700000100, 0).UTC()},
		{SourceItemID: "m1", Title: "音乐", URL: "https://music.163.com/song?id=123", SavedAt: time.Unix(1700000200, 0).UTC()},
		{SourceItemID: "o1", Title: "其他", URL: "https://example.com/unknown", SavedAt: time.Unix(1700000300, 0).UTC()},
	}
	_, err = favService.Sync(ctx, "")
	require.NoError(t, err)

	list, err := favService.List(ctx, repository.FavoriteListParams{})
	require.NoError(t, err)
	require.Equal(t, int64(4), list.Total)
	require.Equal(t, map[string]int64{
		model.FavoriteKindVideo:        1,
		model.FavoriteKindArticle:      1,
		model.FavoriteKindPicture:      0,
		model.FavoriteKindPodcast:      1,
		model.FavoriteKindNotification: 0,
		model.FavoriteKindSocial:       0,
		model.FavoriteKindOther:        1,
	}, list.KindCounts)
	kinds := map[string]string{}
	for _, it := range list.Items {
		kinds[it.SourceItemID] = it.Kind
		require.Equal(t, model.FavoriteKindSourceAuto, it.KindSource)
	}
	require.Equal(t, model.FavoriteKindVideo, kinds["v1"])
	require.Equal(t, model.FavoriteKindArticle, kinds["a1"])
	require.Equal(t, model.FavoriteKindPodcast, kinds["m1"])
	require.Equal(t, model.FavoriteKindOther, kinds["o1"])

	// 按形态筛选
	videos, err := favService.List(ctx, repository.FavoriteListParams{Kind: model.FavoriteKindVideo})
	require.NoError(t, err)
	require.Equal(t, int64(1), videos.Total)
	require.Equal(t, "v1", videos.Items[0].SourceItemID)

	var video model.Favorite
	for _, it := range list.Items {
		if it.SourceItemID == "v1" {
			video = it
		}
	}

	// 手动把视频标成「文章」，再同步一次：手动标注不被自动识别覆盖
	updated, err := favService.SetKind(ctx, video.ID, model.FavoriteKindArticle)
	require.NoError(t, err)
	require.Equal(t, model.FavoriteKindArticle, updated.Kind)
	require.Equal(t, model.FavoriteKindSourceManual, updated.KindSource)

	_, err = favService.Sync(ctx, "")
	require.NoError(t, err)
	got, err := favService.Get(ctx, video.ID)
	require.NoError(t, err)
	require.Equal(t, model.FavoriteKindArticle, got.Kind)
	require.Equal(t, model.FavoriteKindSourceManual, got.KindSource)

	list, err = favService.List(ctx, repository.FavoriteListParams{})
	require.NoError(t, err)
	require.Equal(t, int64(2), list.KindCounts[model.FavoriteKindArticle])
	require.Equal(t, int64(0), list.KindCounts[model.FavoriteKindVideo])

	// 恢复自动识别 → 回到视频 + auto
	restored, err := favService.SetKind(ctx, video.ID, "auto")
	require.NoError(t, err)
	require.Equal(t, model.FavoriteKindVideo, restored.Kind)
	require.Equal(t, model.FavoriteKindSourceAuto, restored.KindSource)

	// 已下线的「音乐」形态不再接受，未知形态报错
	_, err = favService.SetKind(ctx, video.ID, "music")
	require.ErrorIs(t, err, service.ErrFavoriteInvalidKind)

	// 对齐现有视图形态的取值都可手动标注
	for _, kind := range []string{
		model.FavoriteKindVideo, model.FavoriteKindArticle, model.FavoriteKindPicture,
		model.FavoriteKindPodcast, model.FavoriteKindNotification, model.FavoriteKindSocial,
		model.FavoriteKindOther,
	} {
		got, err := favService.SetKind(ctx, video.ID, kind)
		require.NoError(t, err, kind)
		require.Equal(t, kind, got.Kind)
		require.Equal(t, model.FavoriteKindSourceManual, got.KindSource)
	}
}

type stubFavoriteReadability struct {
	content   string
	err       error
	gotURL    string
	gotCookie string
	calls     int
}

func (s *stubFavoriteReadability) FetchReadableFromURL(_ context.Context, rawURL, cookie string) (string, error) {
	s.calls++
	s.gotURL = rawURL
	s.gotCookie = cookie
	return s.content, s.err
}

type stubFavoriteAudioResolver struct {
	result *service.BilibiliAudioResult
	err    error
	gotURL string
}

func (s *stubFavoriteAudioResolver) ResolveAudio(_ context.Context, _ int64, rawURL string) (*service.BilibiliAudioResult, error) {
	s.gotURL = rawURL
	return s.result, s.err
}

func TestFavoriteService_ResolveContentArticleAndMusic(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	zhihuCalls := 0
	zhihuAPI := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/api/v4/answers/2" {
			zhihuCalls++
			w.Header().Set("Content-Type", "application/json; charset=utf-8")
			_, _ = w.Write([]byte(`{"content":"<article><p>知乎接口正文</p></article>","content_html":"<p>ignored</p>"}`))
			return
		}
		http.NotFound(w, r)
	}))
	defer zhihuAPI.Close()

	adapter := &stubFavoriteAdapter{id: model.FavoriteSourceZhihu}
	readability := &stubFavoriteReadability{content: "<article><p>完整正文</p></article>"}
	audio := &stubFavoriteAudioResolver{result: &service.BilibiliAudioResult{URL: "https://cdn.example.com/audio.m4s", DurationSeconds: 123.4}}
	favService := service.NewFavoriteService(favRepo, settingsRepo, credService, nil).
		WithAdapter(adapter).
		WithZhihuContentBaseURL(zhihuAPI.URL).
		WithReadability(readability).
		WithAudioResolver(audio)
	_, err := favService.SaveSiteCookie(ctx, "zhihu", "", "z_c0=test-cookie")
	require.NoError(t, err)

	now := "2026-12-23T00:00:00Z"
	_, err = db.Exec(`INSERT INTO feeds (id, title, url, created_at, updated_at) VALUES (?, ?, ?, ?, ?)`,
		100, "知乎动态", "https://example.com/feed", now, now)
	require.NoError(t, err)
	_, err = db.Exec(`INSERT INTO entries (id, feed_id, hash, title, url, content, created_at, updated_at) VALUES (?, ?, ?, ?, ?, ?, ?, ?)`,
		200, 100, "h1", "订阅里的知乎回答", "https://www.zhihu.com/question/7/answer/8", "<p>订阅源全文</p>", now, now)
	require.NoError(t, err)

	adapter.fetchItems = []model.Favorite{
		{SourceItemID: "a1", Title: "知乎回答", URL: "https://www.zhihu.com/question/1/answer/2", SavedAt: time.Unix(1700000000, 0).UTC()},
		{SourceItemID: "a-content", Title: "知乎自带正文", URL: "https://zhuanlan.zhihu.com/p/3", Content: "<article><p>收藏接口正文</p></article>", SavedAt: time.Unix(1700000050, 0).UTC()},
		{SourceItemID: "a-entry", Title: "订阅已抓正文", URL: "https://api.zhihu.com/answers/8", SourceMeta: `{"contentType":"answer","contentId":"8"}`, SavedAt: time.Unix(1700000080, 0).UTC()},
		{SourceItemID: "v1", Title: "B站视频", URL: "https://www.bilibili.com/video/BV1xx411c7mD", SavedAt: time.Unix(1700000100, 0).UTC()},
		{SourceItemID: "m1", Title: "直接音频", URL: "https://example.com/song.mp3", SavedAt: time.Unix(1700000200, 0).UTC()},
		{SourceItemID: "m2", Title: "B站音乐", URL: "https://www.bilibili.com/video/BV1xx411c7mD?p=2", SavedAt: time.Unix(1700000300, 0).UTC()},
	}
	_, err = favService.Sync(ctx, "")
	require.NoError(t, err)
	list, err := favService.List(ctx, repository.FavoriteListParams{})
	require.NoError(t, err)
	byItem := map[string]model.Favorite{}
	for _, item := range list.Items {
		byItem[item.SourceItemID] = item
	}
	articleID := byItem["a1"].ID
	contentID := byItem["a-content"].ID
	entryCachedID := byItem["a-entry"].ID
	audioID := byItem["m1"].ID
	require.Equal(t, model.FavoriteKindArticle, byItem["a1"].Kind)
	// 知乎来源的条目默认归文章；手动标注音乐后按音乐形态解析
	_, err = favService.SetKind(ctx, audioID, model.FavoriteKindPodcast)
	require.NoError(t, err)

	content, err := favService.ResolveContent(ctx, articleID)
	require.NoError(t, err)
	require.Equal(t, model.FavoriteKindArticle, content.Kind)
	require.Equal(t, "<article><p>知乎接口正文</p></article>", content.Content)
	require.Equal(t, 1, zhihuCalls)
	require.Zero(t, readability.calls, "知乎正文只走 v4 接口，不应再抓 HTML")

	// 正文抓取成功已回写 favorites.content：再次打开直接读本地，不再请求知乎
	again, err := favService.ResolveContent(ctx, articleID)
	require.NoError(t, err)
	require.Equal(t, "<article><p>知乎接口正文</p></article>", again.Content)
	require.Equal(t, 1, zhihuCalls)

	// 收藏接口同步时带回来的正文优先直接返回，不再抓源站
	stored, err := favService.ResolveContent(ctx, contentID)
	require.NoError(t, err)
	require.Equal(t, "<article><p>收藏接口正文</p></article>", stored.Content)
	require.Zero(t, readability.calls)

	// 旧收藏没有正文时，复用订阅源里同一条回答已入库的全文（api.zhihu.com URL 通过 meta id 匹配）
	cached, err := favService.ResolveContent(ctx, entryCachedID)
	require.NoError(t, err)
	require.Equal(t, "<p>订阅源全文</p>", cached.Content)
	require.Zero(t, readability.calls)

	// 直接音频链接无需抓页面
	music, err := favService.ResolveContent(ctx, audioID)
	require.NoError(t, err)
	require.Equal(t, model.FavoriteKindPodcast, music.Kind)
	require.Equal(t, "https://example.com/song.mp3", music.AudioURL)

	// 手动把 B 站视频标成音乐 → 走 B 站音频解析
	manualMusicID := byItem["v1"].ID
	_, err = favService.SetKind(ctx, manualMusicID, model.FavoriteKindPodcast)
	require.NoError(t, err)
	biliMusic, err := favService.ResolveContent(ctx, manualMusicID)
	require.NoError(t, err)
	require.Equal(t, "https://cdn.example.com/audio.m4s", biliMusic.AudioURL)
	require.InDelta(t, 123.4, biliMusic.DurationSeconds, 0.001)
	require.Equal(t, "https://www.bilibili.com/", biliMusic.AudioReferer)

	// 非知乎外站文章抓取失败返回错误（前端会退回摘要展示）
	require.NoError(t, favRepo.UpsertMany(ctx, []model.Favorite{{
		Source:       model.FavoriteSourceX,
		SourceItemID: "x-web-1",
		Title:        "外站文章",
		URL:          "https://example.com/news/1",
		Kind:         model.FavoriteKindArticle,
		KindSource:   model.FavoriteKindSourceAuto,
		SavedAt:      time.Unix(1700000400, 0).UTC(),
	}}))
	xList, err := favService.List(ctx, repository.FavoriteListParams{Source: model.FavoriteSourceX})
	require.NoError(t, err)
	require.Len(t, xList.Items, 1)
	readability.err = errors.New("HTTP 403")
	_, err = favService.ResolveContent(ctx, xList.Items[0].ID)
	require.Error(t, err)
	require.Contains(t, err.Error(), "加载原文失败")
	require.Equal(t, "https://example.com/news/1", readability.gotURL)
}

func TestFavoriteService_MultiAccountLinksAndStatus(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)

	adapter := &stubFavoriteAdapter{
		id: "bilibili",
		fetchByCookie: map[string][]model.Favorite{
			"SESSDATA=first": {
				{SourceItemID: "bv1", Title: "一号收藏 A", URL: "https://www.bilibili.com/video/BV1", Kind: "video", SavedAt: time.Now()},
				{SourceItemID: "bv2", Title: "共同收藏 B", URL: "https://www.bilibili.com/video/BV2", Kind: "video", SavedAt: time.Now()},
			},
			"SESSDATA=second": {
				{SourceItemID: "bv2", Title: "共同收藏 B", URL: "https://www.bilibili.com/video/BV2", Kind: "video", SavedAt: time.Now()},
				{SourceItemID: "bv3", Title: "二号收藏 C", URL: "https://www.bilibili.com/video/BV3", Kind: "video", SavedAt: time.Now()},
			},
		},
	}
	svc := service.NewFavoriteService(favRepo, settingsRepo, credService, nil).WithAdapter(adapter)
	first, err := svc.SaveSiteCookie(ctx, "bilibili", "主号", "SESSDATA=first")
	require.NoError(t, err)
	second, err := svc.SaveSiteCookie(ctx, "bilibili", "小号", "SESSDATA=second")
	require.NoError(t, err)
	require.NotEqual(t, first.ID, second.ID)

	results, err := svc.Sync(ctx, "bilibili")
	require.NoError(t, err)
	require.Len(t, results, 1)
	require.Equal(t, 3, results[0].Total)

	// 同一网站多个账号全部同步并去重：总 3 条；按账号各自筛出 2 条（共同收藏 B 两边都能看到）。
	all, err := svc.List(ctx, repository.FavoriteListParams{Source: "bilibili", Limit: 20})
	require.NoError(t, err)
	require.Equal(t, int64(3), all.Total)

	firstList, err := svc.List(ctx, repository.FavoriteListParams{Source: "bilibili", Account: first.ID, Limit: 20})
	require.NoError(t, err)
	require.Equal(t, int64(2), firstList.Total)
	ids := make([]string, 0, len(firstList.Items))
	for _, item := range firstList.Items {
		ids = append(ids, item.SourceItemID)
	}
	require.ElementsMatch(t, []string{"bv1", "bv2"}, ids)

	secondList, err := svc.List(ctx, repository.FavoriteListParams{Source: "bilibili", Account: second.ID, Limit: 20})
	require.NoError(t, err)
	require.Equal(t, int64(2), secondList.Total)
	ids = ids[:0]
	for _, item := range secondList.Items {
		ids = append(ids, item.SourceItemID)
	}
	require.ElementsMatch(t, []string{"bv2", "bv3"}, ids)

	otherSource, err := svc.List(ctx, repository.FavoriteListParams{Source: "zhihu", Account: first.ID, Limit: 20})
	require.NoError(t, err)
	require.Zero(t, otherSource.Total)

	statuses, err := svc.Status(ctx)
	require.NoError(t, err)
	var bili *service.FavoriteSourceStatus
	for i := range statuses {
		if statuses[i].Source == "bilibili" {
			bili = &statuses[i]
			break
		}
	}
	require.NotNil(t, bili)
	require.Len(t, bili.Accounts, 2)
	countsByID := map[string]int64{}
	namesByID := map[string]string{}
	for _, account := range bili.Accounts {
		countsByID[account.ID] = account.Count
		namesByID[account.ID] = account.Name
	}
	require.Equal(t, int64(2), countsByID[first.ID])
	require.Equal(t, int64(2), countsByID[second.ID])
	require.Equal(t, "主号", namesByID[first.ID])
	require.Equal(t, "小号", namesByID[second.ID])
	require.Equal(t, "cookie", bili.Accounts[0].Kind)
}

// TestFavoriteService_StatusJSONNoQrLoginFlag 来源状态 JSON 不再下发宿主硬编码的扫码能力位；
// 扫码登录入口由插件登录动作按站点提供。
func TestFavoriteService_StatusJSONNoQrLoginFlag(t *testing.T) {
	db := testutil.NewTestDB(t)
	ctx := context.Background()
	favRepo := repository.NewFavoriteRepository(db)
	settingsRepo := repository.NewSettingsRepository(db)
	credService := service.NewSiteCredentialService(settingsRepo)
	svc := service.NewFavoriteService(favRepo, settingsRepo, credService, nil)

	statuses, err := svc.Status(ctx)
	require.NoError(t, err)
	require.Len(t, statuses, 3)

	raw, err := json.Marshal(statuses)
	require.NoError(t, err)
	require.NotContains(t, string(raw), "supportsQrLogin")
	require.NotContains(t, string(raw), "SupportsQRLogin")

	// 展示顺序与其它语义字段保留。
	require.Equal(t, []string{"bilibili", "zhihu", "x"}, []string{
		statuses[0].Source, statuses[1].Source, statuses[2].Source,
	})
	require.True(t, statuses[0].SupportsPublic)
	require.True(t, statuses[1].SupportsPublic)
	require.False(t, statuses[2].SupportsPublic)
	for _, st := range statuses {
		require.NotEmpty(t, st.Name)
	}
}
