package service

import (
	"context"
	"net/http"

	"github.com/kue02/krss/sdk/model"
)

// FavoriteScopeList 列出一个账号下的全部分页抓取范围（收藏夹 / 合集 / 赞同 / 划线）。
// Complete = false 表示某些可选范围（如关注的收藏夹）没拿到，本轮不要按「范围消失」清理旧数据。
type FavoriteScopeList struct {
	Scopes   []model.FavoriteScope
	Complete bool
	Warnings []string
}

// FavoriteScopePage 一个范围按游标取到的单页结果。
type FavoriteScopePage struct {
	Items      []model.Favorite
	Children   []model.FavoriteScope
	NextCursor string
	HasMore    bool
	// Total 平台在本页重新确认的总数（0 = 沿用清单里的总数）。
	Total int
	// Folder / Title 在首面才知道时回填（如 B站公开单收藏夹）。
	Folder string
	Title  string
	// Meta 适配器需要回写的状态（如知乎赞同接口选中的端点）。
	Meta string
}

// favoriteProgressiveAdapter 在旧的整来源 Fetch 之外，提供「先列范围、再按游标取页」的能力。
// 内置 B站/知乎适配器实现它；测试里的 stub 适配器不实现，继续走旧的整来源路径。
type favoriteProgressiveAdapter interface {
	FavoriteSourceAdapter
	ListFavoriteScopes(ctx context.Context, client *http.Client, cookie string) (FavoriteScopeList, error)
	FetchFavoriteScopePage(ctx context.Context, client *http.Client, cookie string, scope model.FavoriteScope) (FavoriteScopePage, error)
}
