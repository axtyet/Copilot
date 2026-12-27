package service

import (
	"strconv"

	"github.com/kue02/krss/sdk/model"
)

// 公开来源 RSSHub 路由的权威形状表。
//
// 路由的「生成」（parseFavoritePublicAccount 从主页地址推导）与「识别」（粘贴路由解析、
// 直连判定、feed 归类）共用同一份形状定义，避免两处各写一份段匹配导致漏判/误判。
// 段序列里的 "*" 表示身份占位段；其余段按字面量匹配。

// 公开路由类型（kind）。
const (
	// routeKindBilibiliAllFav B 站整主页收藏：/bilibili/user/fav/:uid
	routeKindBilibiliAllFav = "bilibili-all-fav"
	// routeKindBilibiliSingleFav B 站单个收藏夹：/bilibili/fav/:uid/:fid
	routeKindBilibiliSingleFav = "bilibili-single-fav"
	// routeKindBilibiliLike 旧版 B 站点赞：/bilibili/user/like/:uid（已停用，仅用于剪枝识别）。
	routeKindBilibiliLike = "bilibili-like"
	// routeKindZhihuActivities 知乎主页动态：/zhihu/people/activities/:token
	routeKindZhihuActivities = "zhihu-activities"
	// routeKindZhihuCollection 知乎收藏夹：/zhihu/collection/:cid
	routeKindZhihuCollection = "zhihu-collection"
)

// 身份段校验规则。
const (
	identityAny    = ""       // 不校验字符集
	identityDigits = "digits" // 纯数字
	identityToken  = "token"  // token 字符集（字母数字 _ -）
)

type publicRouteSpec struct {
	source       string
	kind         string
	segments     []string
	identityIdx  int // 主身份段下标（uid / token / cid）；-1 无
	fidIdx       int // 收藏夹 id 段下标；-1 无
	identityRule string
}

var publicRouteSpecs = []publicRouteSpec{
	{
		source: model.FavoriteSourceBilibili, kind: routeKindBilibiliAllFav,
		segments: []string{"bilibili", "user", "fav", "*"},
		identityIdx: 3, fidIdx: -1, identityRule: identityDigits,
	},
	{
		source: model.FavoriteSourceBilibili, kind: routeKindBilibiliSingleFav,
		segments: []string{"bilibili", "fav", "*", "*"},
		identityIdx: 2, fidIdx: 3, identityRule: identityDigits,
	},
	{
		source: model.FavoriteSourceBilibili, kind: routeKindBilibiliLike,
		segments: []string{"bilibili", "user", "like"},
		identityIdx: -1, fidIdx: -1, identityRule: identityAny,
	},
	{
		source: model.FavoriteSourceZhihu, kind: routeKindZhihuActivities,
		segments: []string{"zhihu", "people", "activities", "*"},
		identityIdx: 3, fidIdx: -1, identityRule: identityToken,
	},
	{
		source: model.FavoriteSourceZhihu, kind: routeKindZhihuCollection,
		segments: []string{"zhihu", "collection", "*"},
		identityIdx: 2, fidIdx: -1, identityRule: identityDigits,
	},
}

// publicRouteMatch 一条路由匹配出来的结构化结果。
type publicRouteMatch struct {
	source   string
	kind     string
	identity string
	fid      int64
}

// matchPublicRoute 按权威形状表识别一条 RSSHub 路由（路径，不含实例域名/query）。
// 段序列按前缀匹配：表内形状之后多出的段不影响命中（与既有 >= 段数口径一致）。
// 识别不出返回 ok=false。
func matchPublicRoute(route string) (publicRouteMatch, bool) {
	parts := splitURLPath(route)
	for _, spec := range publicRouteSpecs {
		if len(parts) < len(spec.segments) {
			continue
		}
		segOK := true
		for i, seg := range spec.segments {
			if seg != "*" && parts[i] != seg {
				segOK = false
				break
			}
		}
		if !segOK {
			continue
		}
		var identity string
		if spec.identityIdx >= 0 {
			identity = parts[spec.identityIdx]
			switch spec.identityRule {
			case identityDigits:
				if !favoriteDigitsPattern.MatchString(identity) {
					continue
				}
			case identityToken:
				if !favoriteTokenPattern.MatchString(identity) {
					continue
				}
			}
		}
		var fid int64
		if spec.fidIdx >= 0 {
			parsed, err := strconv.ParseInt(parts[spec.fidIdx], 10, 64)
			if err != nil || parsed <= 0 {
				continue
			}
			fid = parsed
		}
		return publicRouteMatch{source: spec.source, kind: spec.kind, identity: identity, fid: fid}, true
	}
	return publicRouteMatch{}, false
}

// 以下 builder 按权威形状生成路由，与表内 segments 一一对应。

func publicRouteBilibiliAllFav(uid string) string {
	return "/bilibili/user/fav/" + uid
}

func publicRouteBilibiliSingleFav(uid, fid string) string {
	return "/bilibili/fav/" + uid + "/" + fid
}

func publicRouteZhihuActivities(token string) string {
	return "/zhihu/people/activities/" + token
}

func publicRouteZhihuCollection(cid string) string {
	return "/zhihu/collection/" + cid
}

// routeIsZhihuActivities 该路由是否为知乎主页动态路由（feed 归类 / 资料解析共用）。
func routeIsZhihuActivities(route string) bool {
	m, ok := matchPublicRoute(route)
	return ok && m.kind == routeKindZhihuActivities
}

// zhihuActivitiesToken 从知乎主页动态路由取出 token；非该路由返回 ok=false。
func zhihuActivitiesToken(route string) (string, bool) {
	m, ok := matchPublicRoute(route)
	if ok && m.kind == routeKindZhihuActivities {
		return m.identity, true
	}
	return "", false
}
