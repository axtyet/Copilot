package service

import (
	"context"
	"sync"

	"github.com/kue02/krss/sdk/plugin"
)

// 插件扩展点宿主桥接（收藏来源 / MCP 工具 / 搜索来源）。
//
// 实现在 pluginService（复用注册表枚举 + 授权门禁），main.go 装配后经
// SetPluginExtensionBridge 注入；消费方（收藏服务、MCP 出站服务、条目搜索）在调用时懒取桥接，
// 未装配 = 原行为零变化（不返回错误、不补空数据）。
//
// 主题库访问是插件 token 域 API，handler 直接按类型断言到 pluginService，不走本桥。

// PluginExtensionBridge 宿主侧对外暴露的插件扩展能力。方法语义见 sdk/plugin 各契约文件。
type PluginExtensionBridge interface {
	// FavoriteSources 已启用且已授权的收藏来源（未授权 / 停用不出现）。
	FavoriteSources(ctx context.Context) []plugin.FavoriteSourceEntry
	// FavoritePull 分页拉取某插件来源的收藏。
	FavoritePull(ctx context.Context, sourceKey, cursor string) (plugin.FavoriteList, error)
	// FavoritePullAccount 按账号分页拉取某插件来源的收藏（凭证库账号）。
	FavoritePullAccount(ctx context.Context, sourceKey, accountID, cursor string) (plugin.FavoriteList, error)
	// FavoriteRemove 取消某插件来源下一条收藏。
	FavoriteRemove(ctx context.Context, sourceKey string, ref plugin.FavoriteRef) error

	// FavoriteScopes 列某插件来源的收藏夹 / 列表范围（可选能力，未实现回 ErrPluginCapabilityUnknown）。
	FavoriteScopes(ctx context.Context, sourceKey, accountID string) (plugin.FavoriteScopeList, error)
	// FavoriteScopePage 拉某范围某一页。
	FavoriteScopePage(ctx context.Context, sourceKey, accountID, scopeKey, cursor, meta string) (plugin.FavoriteScopePage, error)
	// FavoriteContent 解析某条收藏的详情正文 / 音频（可选能力）。
	FavoriteContent(ctx context.Context, sourceKey, accountID, itemID, url string) (plugin.FavoriteContent, error)
	// ParsePublicAccount 解析用户输入的公开主页账号（favorites.write 门禁）。
	ParsePublicAccount(ctx context.Context, sourceKey, input, label string) (plugin.FavoritePublicAccountSpec, error)
	// RefreshPublicAccount 刷新公开主页资料。
	RefreshPublicAccount(ctx context.Context, sourceKey string, account plugin.FavoritePublicAccountSpec) (plugin.FavoritePublicAccountSpec, error)
	// FetchPublicAccount 拉取公开主页账号条目。
	FetchPublicAccount(ctx context.Context, sourceKey string, account plugin.FavoritePublicAccountSpec) (plugin.FavoriteList, error)

	// MCPTools 已启用且已授权的 MCP 工具（宿主侧已加 `<pluginId>.<toolId>` 前缀）。
	MCPTools(ctx context.Context) []plugin.MCPToolEntry
	// MCPCall 按带前缀的工具名路由调用。
	MCPCall(ctx context.Context, qualifiedName string, args map[string]any) (plugin.MCPToolResult, error)

	// SearchProviders 已启用且已授权的搜索来源。
	SearchProviders(ctx context.Context) []plugin.SearchProviderEntry
	// SearchQuery 聚合各插件来源的补充搜索命中（失败 / 超时的插件只跳过）。
	SearchQuery(ctx context.Context, query string) ([]plugin.SearchHit, error)
}

var (
	extBridgeMu sync.RWMutex
	extBridge   PluginExtensionBridge
)

// SetPluginExtensionBridge 装配宿主扩展桥接（main.go 调一次；传 nil 可复位，供测试用）。
func SetPluginExtensionBridge(b PluginExtensionBridge) {
	extBridgeMu.Lock()
	extBridge = b
	extBridgeMu.Unlock()
}

// pluginExtBridge 懒取当前桥接；未装配返回 nil。
func pluginExtBridge() PluginExtensionBridge {
	extBridgeMu.RLock()
	defer extBridgeMu.RUnlock()
	return extBridge
}
