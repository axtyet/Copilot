package service_test

import (
	"context"
	"encoding/json"
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"

	"github.com/stretchr/testify/require"

	"github.com/kue02/krss/sdk/model"
	"krss/backend/internal/service"
)

func TestZhihuAdapter_FetchFollowedCollectionsAndSegments(t *testing.T) {
	var mu sync.Mutex
	var deleteCalls []string
	var segmentPaths []string

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.URL.Path == "/api/v4/me":
			_, _ = w.Write([]byte(`{"id":"hash-member-123","url_token":"tester","name":"Tester"}`))
		case r.URL.Path == "/api/v4/people/tester/collections":
			_, _ = w.Write([]byte(`{"data":[{"id":11,"title":"我的收藏","item_count":1}],"paging":{"is_end":true}}`))
		case r.URL.Path == "/api/v4/members/tester/following-favlists":
			require.Equal(t, "0", r.URL.Query().Get("offset"))
			require.Equal(t, "20", r.URL.Query().Get("limit"))
			_, _ = w.Write([]byte(`{"data":[{"id":22,"title":"关注的夹子","item_count":1}],"paging":{"is_end":true}}`))
		case r.URL.Path == "/api/v4/collections/11/items":
			_, _ = w.Write([]byte(`{"data":[{"created_time":1700000000,"content":{"type":"answer","id":101,"url":"/question/9/answer/101","excerpt":"收藏摘要","created_time":1690000000,"question":{"id":9,"title":"收藏问题"},"author":{"name":"张三","url_token":"zhangsan"}}}],"paging":{"is_end":true}}`))
		case r.URL.Path == "/api/v4/collections/22/items":
			_, _ = w.Write([]byte(`{"data":[{"created_time":1700000100,"content":{"type":"article","id":202,"title":"关注夹里的文章","url":"https://zhuanlan.zhihu.com/p/202","excerpt":"文章摘要","created_time":1690000100,"author":{"name":"李四","url_token":"lisi"}}}],"paging":{"is_end":true}}`))
		case r.URL.Path == "/api/v3/moments/tester/activities":
			_, _ = w.Write([]byte(`{"data":[{"verb":"ANSWER_VOTE_UP","created_time":1700000200,"target":{"type":"answer","id":303,"url":"/question/8/answer/303","question":{"id":8,"title":"赞同问题"},"author":{"name":"王五"}}}],"paging":{"is_end":true}}`))
		case strings.HasPrefix(r.URL.Path, "/api/v4/members/") && strings.HasSuffix(r.URL.Path, "/segments"):
			mu.Lock()
			segmentPaths = append(segmentPaths, r.URL.Path)
			mu.Unlock()
			if r.URL.Query().Get("offset") == "20" {
				_, _ = w.Write([]byte(`{"data":[{"id":"seg3","content":"想法划线","created_time":1700000790,"source_content":{"type":"pin","id":"777","created_time":1690000790,"author":{"name":"赵六"}}}],"paging":{"is_end":true}}`))
				return
			}
			_, _ = w.Write([]byte(`{"data":[
				{"id":"seg1","content":"<em>划线</em>重点句子","created_time":1700000600,"source_content":{"type":"answer","id":"404","url":"https://www.zhihu.com/question/10/answer/404","title":"被划线的回答","created_time":1690000400,"author":{"name":"作者甲","url_token":"author1"}},"reaction":{"like_count":3}},
				{"id":"seg2","content":"只有链接的划线","source_content":{"url":"https://zhuanlan.zhihu.com/p/909"},"source_content_id":"909","source_content_type":"article"}
			],"paging":{"is_end":false}}`))
		case r.Method == http.MethodDelete:
			mu.Lock()
			deleteCalls = append(deleteCalls, r.URL.Path)
			mu.Unlock()
			w.WriteHeader(http.StatusNoContent)
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	adapter := service.NewZhihuFavoriteAdapter(server.URL).WithRequestDelay(0)
	items, truncated, err := adapter.Fetch(context.Background(), server.Client(), "z_c0=zzz")
	require.NoError(t, err)
	require.False(t, truncated)
	require.Len(t, items, 6)

	bySourceID := make(map[string]model.Favorite, len(items))
	for _, item := range items {
		bySourceID[item.SourceItemID] = item
	}
	followed, ok := bySourceID["22:article:202"]
	require.True(t, ok)
	require.Equal(t, "关注的夹子", followed.Folder)
	require.Equal(t, "关注夹里的文章", followed.Title)
	var followedMeta struct {
		CollectionID string `json:"collectionId"`
		Followed     bool   `json:"followed"`
	}
	require.NoError(t, json.Unmarshal([]byte(followed.SourceMeta), &followedMeta))
	require.True(t, followedMeta.Followed)
	require.Contains(t, followedMeta.CollectionID, "22")

	seg1, ok := bySourceID["segment:seg1"]
	require.True(t, ok)
	require.Equal(t, "划线", seg1.Folder)
	require.Equal(t, "被划线的回答", seg1.Title)
	require.Equal(t, "划线重点句子", seg1.Summary)
	require.Equal(t, "https://www.zhihu.com/question/10/answer/404", seg1.URL)
	require.Equal(t, "作者甲", seg1.Author)
	require.Equal(t, int64(1700000600), seg1.SavedAt.Unix())
	var segMeta struct {
		Origin      string `json:"origin"`
		ContentType string `json:"contentType"`
		ContentID   string `json:"contentId"`
		SegmentID   string `json:"segmentId"`
	}
	require.NoError(t, json.Unmarshal([]byte(seg1.SourceMeta), &segMeta))
	require.Equal(t, "segment", segMeta.Origin)
	require.Equal(t, "answer", segMeta.ContentType)
	require.Equal(t, "404", segMeta.ContentID)
	require.Equal(t, "seg1", segMeta.SegmentID)

	seg2, ok := bySourceID["segment:seg2"]
	require.True(t, ok)
	require.Equal(t, "只有链接的划线", seg2.Title)
	require.Equal(t, "https://zhuanlan.zhihu.com/p/909", seg2.URL)

	seg3, ok := bySourceID["segment:seg3"]
	require.True(t, ok)
	require.Equal(t, "https://www.zhihu.com/pin/777", seg3.URL)
	require.Equal(t, "想法划线", seg3.Summary)

	// 划线接口必须用 member hash id（/api/v4/me 的 id），不是 url_token。
	mu.Lock()
	require.NotEmpty(t, segmentPaths)
	for _, p := range segmentPaths {
		require.Contains(t, p, "/api/v4/members/hash-member-123/segments")
	}
	mu.Unlock()

	require.ErrorContains(t, adapter.Remove(context.Background(), server.Client(), "z_c0=zzz", followed), "关注的收藏夹")
	require.ErrorContains(t, adapter.Remove(context.Background(), server.Client(), "z_c0=zzz", seg1), "划线")
	mu.Lock()
	require.Empty(t, deleteCalls)
	mu.Unlock()
}

func TestBilibiliAdapter_FetchOwnCollectedFoldersAndSeasons(t *testing.T) {
	var mu sync.Mutex
	var collectedRequests int
	var seasonRequests int
	var batchDelCalls []string

	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/x/web-interface/nav":
			_, _ = w.Write([]byte(`{"code":0,"data":{"isLogin":true,"mid":42,"wbi_img":{"img_url":"https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png","sub_url":"https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png"}}}`))
		case "/x/v3/fav/folder/created/list-all":
			require.Equal(t, "42", r.URL.Query().Get("up_mid"))
			require.NotEmpty(t, r.URL.Query().Get("w_rid"))
			_, _ = w.Write([]byte(`{"code":0,"data":{"list":[{"id":100,"title":"学习","media_count":2}]}}`))
		case "/x/v3/fav/folder/collected/list":
			mu.Lock()
			collectedRequests++
			mu.Unlock()
			require.Equal(t, "42", r.URL.Query().Get("up_mid"))
			require.Equal(t, "1", r.URL.Query().Get("pn"))
			require.Equal(t, "20", r.URL.Query().Get("ps"))
			require.Equal(t, "web", r.URL.Query().Get("platform"))
			require.NotEmpty(t, r.URL.Query().Get("w_rid"))
			require.NotEmpty(t, r.URL.Query().Get("wts"))
			_, _ = w.Write([]byte(`{"code":0,"data":{"count":2,"has_more":false,"list":[
				{"id":200,"title":"别人收藏夹","type":11,"upper":{"mid":88,"name":"大佬"}},
				{"id":300,"title":"关注合集","type":21,"mid":55,"mtime":1700000900,"upper":{"mid":55,"name":"合集UP"}}
			]}}`))
		case "/x/v3/fav/resource/list":
			require.NotEmpty(t, r.URL.Query().Get("w_rid"))
			switch r.URL.Query().Get("media_id") {
			case "100":
				_, _ = w.Write([]byte(`{"code":0,"data":{"info":{"title":"学习"},"has_more":false,"medias":[
					{"id":555,"bvid":"BV1xx411c7mD","title":"学习视频","cover":"http://i0.hdslb.com/a.jpg","intro":"视频简介","upper":{"mid":7,"name":"UP主"},"ctime":1690000000,"pubtime":1690000001,"fav_time":1700000000,"type":2},
					{"id":301,"bvid":"","title":"夹里的合集","type":21,"fav_time":1700000555,"upper":{"mid":66,"name":"夹合集UP"}}
				]}}`))
			case "200":
				_, _ = w.Write([]byte(`{"code":0,"data":{"info":{"title":"别人收藏夹"},"has_more":false,"medias":[
					{"id":666,"bvid":"BV666","title":"别人夹子里的视频","cover":"//i0.hdslb.com/666.jpg","intro":"简介666","upper":{"mid":89,"name":"UP甲"},"ctime":1690000600,"fav_time":1700000600,"type":2}
				]}}`))
			default:
				http.NotFound(w, r)
			}
		case "/x/polymer/web-space/seasons_archives_list":
			mu.Lock()
			seasonRequests++
			mu.Unlock()
			require.NotEmpty(t, r.URL.Query().Get("w_rid"))
			require.NotEmpty(t, r.URL.Query().Get("wts"))
			require.Equal(t, "false", r.URL.Query().Get("sort_reverse"))
			switch r.URL.Query().Get("season_id") {
			case "301":
				require.Equal(t, "66", r.URL.Query().Get("mid"))
				_, _ = w.Write([]byte(`{"code":0,"data":{"meta":{"name":"夹里的合集"},"page":{"total":1,"page_size":30},"archives":[
					{"aid":701,"bvid":"BV701","title":"夹里合集视频","pic":"//i0.hdslb.com/701.jpg","pubdate":1700000700,"owner":{"mid":66,"name":"夹合集UP"}}
				]}}`))
			case "300":
				require.Equal(t, "55", r.URL.Query().Get("mid"))
				_, _ = w.Write([]byte(`{"code":0,"data":{"meta":{"name":"关注合集"},"page":{"total":1,"page_size":30},"archives":[
					{"aid":702,"bvid":"BV702","title":"关注合集视频","pic":"http://i0.hdslb.com/702.jpg","pubdate":1700000800}
				]}}`))
			default:
				http.NotFound(w, r)
			}
		case "/x/v3/fav/resource/batch-del":
			require.NoError(t, r.ParseForm())
			mu.Lock()
			batchDelCalls = append(batchDelCalls, r.Form.Get("media_id")+":"+r.Form.Get("resources"))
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
	require.Len(t, items, 4)

	bySourceID := make(map[string]model.Favorite, len(items))
	for _, item := range items {
		bySourceID[item.SourceItemID] = item
	}

	owned, ok := bySourceID["100:2:555"]
	require.True(t, ok)
	require.Equal(t, "学习", owned.Folder)
	require.Equal(t, "https://www.bilibili.com/video/BV1xx411c7mD", owned.URL)

	nestedSeason, ok := bySourceID["season:301:701"]
	require.True(t, ok)
	require.Equal(t, "学习", nestedSeason.Folder)
	require.Equal(t, "夹里合集视频", nestedSeason.Title)
	require.Equal(t, "https://www.bilibili.com/video/BV701", nestedSeason.URL)
	require.Equal(t, "https://i0.hdslb.com/701.jpg", nestedSeason.CoverURL)
	require.Equal(t, "夹合集UP", nestedSeason.Author)
	require.Equal(t, "https://space.bilibili.com/66", nestedSeason.AuthorURL)
	require.Equal(t, int64(1700000700), nestedSeason.PublishedAt.Unix())
	require.Equal(t, int64(1700000555), nestedSeason.SavedAt.Unix())
	var nestedMeta struct {
		FolderID int64  `json:"folderId"`
		Aid      int64  `json:"aid"`
		SeasonID int64  `json:"seasonId"`
		Kind     string `json:"kind"`
	}
	require.NoError(t, json.Unmarshal([]byte(nestedSeason.SourceMeta), &nestedMeta))
	require.Equal(t, int64(100), nestedMeta.FolderID)
	require.Equal(t, int64(701), nestedMeta.Aid)
	require.Equal(t, int64(301), nestedMeta.SeasonID)
	require.Equal(t, "season_in_folder", nestedMeta.Kind)

	collectedFolder, ok := bySourceID["200:2:666"]
	require.True(t, ok)
	require.Equal(t, "别人收藏夹", collectedFolder.Folder)
	require.Equal(t, "https://i0.hdslb.com/666.jpg", collectedFolder.CoverURL)
	require.Equal(t, int64(1700000600), collectedFolder.SavedAt.Unix())
	var collectedMeta struct {
		Kind string `json:"kind"`
	}
	require.NoError(t, json.Unmarshal([]byte(collectedFolder.SourceMeta), &collectedMeta))
	require.Equal(t, "collected_folder", collectedMeta.Kind)

	collectedSeason, ok := bySourceID["season:300:702"]
	require.True(t, ok)
	require.Equal(t, "关注合集", collectedSeason.Folder)
	require.Equal(t, "https://www.bilibili.com/video/BV702", collectedSeason.URL)
	require.Equal(t, "https://i0.hdslb.com/702.jpg", collectedSeason.CoverURL)
	require.Equal(t, "合集UP", collectedSeason.Author)
	require.Equal(t, "https://space.bilibili.com/55", collectedSeason.AuthorURL)
	require.Equal(t, int64(1700000800), collectedSeason.PublishedAt.Unix())
	require.Equal(t, int64(1700000900), collectedSeason.SavedAt.Unix())

	// 自己的收藏夹视频仍可取消收藏。
	require.NoError(t, adapter.Remove(context.Background(), server.Client(), "SESSDATA=sess; bili_jct=csrf123", owned))
	// 收藏的收藏夹 / 合集里的内容不能在 Krss 里取消，给出明确提示且不打删除接口。
	require.ErrorContains(t, adapter.Remove(context.Background(), server.Client(), "SESSDATA=sess; bili_jct=csrf123", collectedFolder), "暂不支持")
	require.ErrorContains(t, adapter.Remove(context.Background(), server.Client(), "SESSDATA=sess; bili_jct=csrf123", collectedSeason), "暂不支持")
	require.ErrorContains(t, adapter.Remove(context.Background(), server.Client(), "SESSDATA=sess; bili_jct=csrf123", nestedSeason), "暂不支持")

	mu.Lock()
	require.Equal(t, 1, collectedRequests)
	require.Equal(t, 2, seasonRequests)
	require.Equal(t, []string{"100:555:2"}, batchDelCalls)
	mu.Unlock()
}

func TestZhihuAdapter_FetchDegradesOptionalScopeFailures(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch {
		case r.URL.Path == "/api/v4/me":
			_, _ = w.Write([]byte(`{"id":"hash-member-123","url_token":"tester","name":"Tester"}`))
		case r.URL.Path == "/api/v4/people/tester/collections":
			_, _ = w.Write([]byte(`{"data":[{"id":11,"title":"我的收藏","item_count":1}],"paging":{"is_end":true}}`))
		case r.URL.Path == "/api/v4/collections/11/items":
			_, _ = w.Write([]byte(`{"data":[{"created_time":1700000000,"content":{"type":"answer","id":101,"url":"/question/9/answer/101","question":{"id":9,"title":"收藏问题"}}}],"paging":{"is_end":true}}`))
		case r.URL.Path == "/api/v4/members/tester/following-favlists":
			w.WriteHeader(http.StatusInternalServerError)
			_, _ = w.Write([]byte(`server error`))
		case r.URL.Path == "/api/v3/moments/tester/activities":
			_, _ = w.Write([]byte(`{"data":[],"paging":{"is_end":true}}`))
		case strings.HasPrefix(r.URL.Path, "/api/v4/members/") && strings.HasSuffix(r.URL.Path, "/segments"):
			w.WriteHeader(http.StatusInternalServerError)
			_, _ = w.Write([]byte(`server error`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	adapter := service.NewZhihuFavoriteAdapter(server.URL).WithRequestDelay(0)
	items, truncated, err := adapter.Fetch(context.Background(), server.Client(), "z_c0=zzz")
	require.NoError(t, err)
	require.True(t, truncated)
	require.Len(t, items, 1)
	require.Equal(t, "11:answer:101", items[0].SourceItemID)
}

func TestBilibiliAdapter_FetchDegradesCollectedFailure(t *testing.T) {
	server := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		switch r.URL.Path {
		case "/x/web-interface/nav":
			_, _ = w.Write([]byte(`{"code":0,"data":{"isLogin":true,"mid":42,"wbi_img":{"img_url":"https://i0.hdslb.com/bfs/wbi/7cd084941338484aae1ad9425b84077c.png","sub_url":"https://i0.hdslb.com/bfs/wbi/4932caff0ff746eab6f01bf08b70ac45.png"}}}`))
		case "/x/v3/fav/folder/created/list-all":
			_, _ = w.Write([]byte(`{"code":0,"data":{"list":[{"id":100,"title":"学习","media_count":1}]}}`))
		case "/x/v3/fav/folder/collected/list":
			_, _ = w.Write([]byte(`{"code":-400,"message":"请求错误"}`))
		case "/x/v3/fav/resource/list":
			_, _ = w.Write([]byte(`{"code":0,"data":{"info":{"title":"学习"},"has_more":false,"medias":[
				{"id":555,"bvid":"BV1xx411c7mD","title":"学习视频","upper":{"mid":7,"name":"UP主"},"fav_time":1700000000,"type":2}
			]}}`))
		default:
			http.NotFound(w, r)
		}
	}))
	defer server.Close()

	adapter := service.NewBilibiliFavoriteAdapter(server.URL)
	items, truncated, err := adapter.Fetch(context.Background(), server.Client(), "SESSDATA=sess; bili_jct=csrf123")
	require.NoError(t, err)
	require.True(t, truncated)
	require.Len(t, items, 1)
	require.Equal(t, "100:2:555", items[0].SourceItemID)
}
