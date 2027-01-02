package http

import (
	"github.com/labstack/echo/v4"
	"github.com/labstack/echo/v4/middleware"
	echoSwagger "github.com/swaggo/echo-swagger"

	_ "krss/backend/docs"
	"krss/backend/internal/handler"
	"krss/backend/internal/service"
	"krss/backend/pkg/logger"
)

func NewRouter(
	folderHandler *handler.FolderHandler,
	feedHandler *handler.FeedHandler,
	entryHandler *handler.EntryHandler,
	opmlHandler *handler.OPMLHandler,
	iconHandler *handler.IconHandler,
	fontHandler *handler.FontHandler,
	proxyHandler *handler.ProxyHandler,
	settingsHandler *handler.SettingsHandler,
	aiHandler *handler.AIHandler,
	aiQualityHandler *handler.AIQualityHandler,
	aiDecisionHandler *handler.AIDecisionHandler,
	authHandler *handler.AuthHandler,
	domainRateLimitHandler *handler.DomainRateLimitHandler,
	filterHandler *handler.FilterHandler,
	proxySourceHandler *handler.ProxySourceHandler,
	proxyRuleHandler *handler.ProxyRuleHandler,
	mcpHandler *handler.MCPHandler,
	mcpEndpointHandler *handler.MCPEndpointHandler,
	pluginHandler *handler.PluginHandler,
	exportHandler *handler.ExportHandler,
	backupHandler *handler.BackupHandler,
	updateHandler *handler.UpdateHandler,
	podcastTranscriptHandler *handler.PodcastTranscriptHandler,
	siteCredentialHandler *handler.SiteCredentialHandler,
	favoriteHandler *handler.FavoriteHandler,
	authService service.AuthService,
	staticDir string,
	enableSwagger bool,
	syncSourceHandler *handler.SyncSourceHandler,
	tagHandler *handler.TagHandler,
	recommendInsightHandlers ...*handler.RecommendInsightHandler,
) *echo.Echo {
	e := echo.New()
	e.HideBanner = true
	e.Use(middleware.Recover())
	e.Use(RequestLoggerMiddleware())
	e.Use(CORSMiddleware())

	logger.Info("router initialized", "module", "http", "action", "request", "resource", "http", "result", "ok", "static_dir", staticDir)

	if enableSwagger {
		e.GET("/swagger/*", echoSwagger.WrapHandler)
	}

	// Public API routes (no auth required)
	publicAPI := e.Group("/api")
	authHandler.RegisterPublicRoutes(publicAPI)
	// 插件自带图标：<img> 请求带不了 JWT，走只读公开路由，只发插件包内静态图标文件。
	pluginHandler.RegisterPublicRoutes(publicAPI)

	// Protected API routes (auth required)
	api := e.Group("/api")
	api.Use(JWTAuthMiddleware(authService,
		WithPluginDataTokens(pluginHandler.DataTokenResolver()),
		WithPluginAPIHTTP(pluginHandler.MatchesAPIRoute, pluginHandler.ServeAPIHTTP)))

	folderHandler.RegisterRoutes(api)
	feedHandler.RegisterRoutes(api)
	entryHandler.RegisterRoutes(api)
	opmlHandler.RegisterRoutes(api)
	proxyHandler.RegisterRoutes(api)
	settingsHandler.RegisterRoutes(api)
	aiHandler.RegisterRoutes(api)
	// 质量打分（issue #12）：批量/最近来打分 + 只读标签
	aiQualityHandler.RegisterRoutes(api)
	// 阅读判定层 v1：画像读写 + 只读判定标签 + 后台重判
	aiDecisionHandler.RegisterRoutes(api)
	iconHandler.RegisterAPIRoutes(api)
	fontHandler.RegisterAPIRoutes(api)
	authHandler.RegisterProtectedRoutes(api)
	domainRateLimitHandler.RegisterRoutes(api)
	filterHandler.RegisterRoutes(api)
	proxySourceHandler.RegisterRoutes(api)
	proxyRuleHandler.RegisterRoutes(api)
	// MCP 连接管理 + 出向状态/令牌（16/17 批）：走登录态（JWT）
	mcpHandler.RegisterRoutes(api)

	// 插件模块（55 批）：清单 / 启停 / 设置 / 测试动作
	pluginHandler.RegisterRoutes(api)
	// 内嵌登录安全验证公开代理：不走 JWT，靠会话签发的随机 token 授权。
	pluginHandler.RegisterVerifyPublicRoutes(e)
	exportHandler.RegisterRoutes(api)
	backupHandler.RegisterRoutes(api)
	updateHandler.RegisterRoutes(api)
	// 播客字幕（issue #13）：读取/拉取来源字幕 + 云端或本地 whisper.cpp 生成。
	if podcastTranscriptHandler != nil {
		podcastTranscriptHandler.RegisterRoutes(api)
	}
	// 站点凭证（B站/知乎/X 共享 Cookie）+ 收藏视图（自建收藏聚合）
	siteCredentialHandler.RegisterRoutes(api)
	favoriteHandler.RegisterRoutes(api)
	// 同步源（sync.source）：状态查询 + 立即同步（插件化 Miniflux 地基）
	if syncSourceHandler != nil {
		syncSourceHandler.RegisterRoutes(api)
	}
	// Jev 受控标签库（迁移 95）：标签列表/新建/偏好/合并/条目分页与条目手动打标。
	if tagHandler != nil {
		tagHandler.RegisterRoutes(api)
	}
	// 推荐解释 / 规则建议 / 影子规则 / 推荐简报（统一策略）。
	for _, insightHandler := range recommendInsightHandlers {
		if insightHandler != nil {
			insightHandler.RegisterRoutes(api)
		}
	}

	// MCP 出向端点 /mcp：**不走 JWT** —— 它用长期 token（MCP 客户端只会带这个）
	mcpEndpointHandler.RegisterRoutes(e)

	// MCP OAuth 回调：**不走 JWT** —— 浏览器从授权服务器跳回来带不了 JWT，
	// 安全靠 state（256 位随机、单次有效、10 分钟过期），见 MCPHandler.RegisterPublicRoutes
	mcpHandler.RegisterPublicRoutes(e)

	// Icon routes with cache recovery
	iconHandler.RegisterRoutes(e)
	// 自托管字体：公开只读静态资源（@font-face 不带 Authorization），须在 registerStatic 兜底之前注册
	fontHandler.RegisterRoutes(e)

	// 插件对外路由（静态兜底之前动态匹配，未命中继续走静态资源 / SPA 或 404）：
	//   - public:http：manifest.publicRoutes 的匿名只读请求（GET/HEAD）；
	//   - api:http：manifest.apiRoutes 的需鉴权读写请求（GET/HEAD 在公开路由之后，其余方法只走它）。
	// 限流、安全头、体积上限与错误映射由 PluginHandler 统一处理。
	registerStaticWithHooks(e, staticDir, pluginHandler.ServePublicHTTP, pluginHandler.ServeAPIHTTP)

	return e
}
