package service

import (
	"testing"

	"github.com/stretchr/testify/require"
)

func TestMatchPublicRoute_Bilibili(t *testing.T) {
	t.Run("整主页收藏 user/fav/:uid", func(t *testing.T) {
		m, ok := matchPublicRoute("/bilibili/user/fav/12345")
		require.True(t, ok)
		require.Equal(t, routeKindBilibiliAllFav, m.kind)
		require.Equal(t, "12345", m.identity)
		require.Zero(t, m.fid)
		uid, ok := bilibiliPublicAllFavUID("/bilibili/user/fav/12345")
		require.True(t, ok)
		require.Equal(t, "12345", uid)
	})

	t.Run("单个收藏夹 fav/:uid/:fid", func(t *testing.T) {
		m, ok := matchPublicRoute("/bilibili/fav/12345/999")
		require.True(t, ok)
		require.Equal(t, routeKindBilibiliSingleFav, m.kind)
		require.Equal(t, "12345", m.identity)
		require.Equal(t, int64(999), m.fid)
		uid, fid, ok := bilibiliPublicSingleFavFID("/bilibili/fav/12345/999")
		require.True(t, ok)
		require.Equal(t, "12345", uid)
		require.Equal(t, int64(999), fid)
	})

	t.Run("旧版点赞 user/like/:uid 只做剪枝识别", func(t *testing.T) {
		m, ok := matchPublicRoute("/bilibili/user/like/12345")
		require.True(t, ok)
		require.Equal(t, routeKindBilibiliLike, m.kind)
		require.True(t, bilibiliPublicLikeRoute("/bilibili/user/like/12345"))
	})
}

func TestMatchPublicRoute_Zhihu(t *testing.T) {
	t.Run("主页动态 people/activities/:token", func(t *testing.T) {
		m, ok := matchPublicRoute("/zhihu/people/activities/luo-re")
		require.True(t, ok)
		require.Equal(t, routeKindZhihuActivities, m.kind)
		require.Equal(t, "luo-re", m.identity)
		token, ok := zhihuActivitiesToken("/zhihu/people/activities/luo-re")
		require.True(t, ok)
		require.Equal(t, "luo-re", token)
		require.True(t, routeIsZhihuActivities("/zhihu/people/activities/luo-re"))
	})

	t.Run("收藏夹 collection/:cid", func(t *testing.T) {
		m, ok := matchPublicRoute("/zhihu/collection/26444956")
		require.True(t, ok)
		require.Equal(t, routeKindZhihuCollection, m.kind)
		require.Equal(t, "26444956", m.identity)
	})
}

func TestMatchPublicRoute_Invalid(t *testing.T) {
	cases := []string{
		"",
		"/",
		"/bilibili/user/fav/abc",       // uid 非数字
		"/bilibili/fav/12345/0",        // fid 必须 > 0
		"/bilibili/fav/abc/999",        // uid 非数字
		"/zhihu/collection/abc",        // cid 非数字
		"/zhihu/people/activities/a b", // token 含空格
		"/x/foo",
		"/bilibili/user/fav",
		"/zhihu/people/activities",
	}
	for _, route := range cases {
		m, ok := matchPublicRoute(route)
		require.False(t, ok, "route=%q 不应命中", route)
		require.Empty(t, m.kind)
	}
}

func TestPublicRouteBuildersRoundTrip(t *testing.T) {
	roundTrip := func(route string, match func(m publicRouteMatch) bool) {
		m, ok := matchPublicRoute(route)
		require.True(t, ok)
		require.True(t, match(m))
	}
	roundTrip(publicRouteBilibiliAllFav("12345"), func(m publicRouteMatch) bool {
		return m.kind == routeKindBilibiliAllFav && m.identity == "12345"
	})
	roundTrip(publicRouteBilibiliSingleFav("12345", "999"), func(m publicRouteMatch) bool {
		return m.kind == routeKindBilibiliSingleFav && m.identity == "12345" && m.fid == 999
	})
	roundTrip(publicRouteZhihuActivities("luo-re"), func(m publicRouteMatch) bool {
		return m.kind == routeKindZhihuActivities && m.identity == "luo-re"
	})
	roundTrip(publicRouteZhihuCollection("26444956"), func(m publicRouteMatch) bool {
		return m.kind == routeKindZhihuCollection && m.identity == "26444956"
	})
}
