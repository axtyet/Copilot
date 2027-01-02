//go:generate mockgen -source=$GOFILE -destination=mock/$GOFILE -package=mock
package handler

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"io/fs"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/labstack/echo/v4"

	"github.com/kue02/krss/sdk"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/service"
	"krss/backend/pkg/logger"
)

// PluginHandler 插件管理：清单 / 启停 / 插件设置 / 动作测试。
type PluginHandler struct {
	service service.PluginService
	// publicLimiter 匿名公开路由限流器（所有声明 publicRoutes 的插件共用一套通用限流）。
	publicLimiter     *pluginPublicRateLimiter
	publicLimiterOnce sync.Once
	// apiLimiter 需鉴权 API 路由限流器（所有声明 apiRoutes 的插件共用一套通用限流）。
	apiLimiter     *pluginPublicRateLimiter
	apiLimiterOnce sync.Once

	// baseURL 解析可注入依赖（nil 走默认实现；测试替换以避免依赖真实网卡 / 插件 RPC）。
	remoteAccessLister func(ctx context.Context) (service.RemoteAccessListResult, error)
	lanIPResolver      func() string
	// remoteAccessCache 远程访问清单短缓存：回环 origin 才查询，避免每个 reader API 请求都 RPC 插件。
	remoteAccessCacheMu sync.Mutex
	remoteAccessFetchMu sync.Mutex
	remoteAccessCacheAt time.Time
	remoteAccessCache   service.RemoteAccessListResult
	// lanIPCache 本机局域网 IP 短缓存（与远程清单解耦）。
	lanIPCacheMu    sync.Mutex
	lanIPCacheAt    time.Time
	lanIPCacheValue string
}

func NewPluginHandler(svc service.PluginService) *PluginHandler {
	return &PluginHandler{service: svc}
}

func (h *PluginHandler) publicRateLimiter() *pluginPublicRateLimiter {
	h.publicLimiterOnce.Do(func() {
		if h.publicLimiter == nil {
			h.publicLimiter = newPluginPublicRateLimiter()
		}
	})
	return h.publicLimiter
}

func (h *PluginHandler) apiRateLimiter() *pluginPublicRateLimiter {
	h.apiLimiterOnce.Do(func() {
		if h.apiLimiter == nil {
			h.apiLimiter = newPluginAPIRateLimiter()
		}
	})
	return h.apiLimiter
}

// DataTokenResolver 把「插件进程 token → 插件 id」的解析能力交给认证中间件（56-32 单库数据通道）。
// 用类型断言而不是往 PluginService 接口上加方法：这条能力只有真实现有，加进接口会逼所有
// mock 跟着改（本批已经在多棵树上并行，少动接口少冲突）。
func (h *PluginHandler) DataTokenResolver() func(token string) (string, bool) {
	type resolver interface {
		PluginIDByDataToken(token string) (string, bool)
	}
	if impl, ok := h.service.(resolver); ok {
		return impl.PluginIDByDataToken
	}
	return nil
}

func (h *PluginHandler) RegisterRoutes(g *echo.Group) {
	// 固定段必须排在 /plugins/:id 之前（照 filter_handler.go 的 /filters/parse 先例；
	// echo 虽以静态优先，固定段靠前是本项目的明规则）
	g.POST("/plugins/rescan", h.Rescan)
	g.POST("/plugins/upload", h.UploadPlugin)
	g.GET("/plugins", h.List)
	// 远程访问（Cloudflare 隧道 / Tailscale）插件清单（与 /plugins 同一鉴权作用域）。
	g.GET("/remote-access", h.RemoteAccess)
	// 评论区（comments.provider）：条目顶层评论 + 楼中楼回复。
	g.POST("/entries/:id/comments", h.EntryComments)
	g.POST("/entries/:id/comments/replies", h.EntryCommentReplies)
	// 清单里的固定段：必须在 /plugins/:id 之前注册
	g.GET("/plugins/contributions", h.ListContributions)
	g.GET("/plugins/views", h.ListViews)
	// K0 · F1 统一贡献协议：按 area 分组的宿主渲染贡献 + 插件 i18n 字典 + 已注册能力词。
	g.GET("/plugins/areas", h.ListAreas)
	// Provider 注册表（P4-4）：按 kind 列出当前可用 Provider + 当前选中项；选择落库。
	g.GET("/plugins/providers", h.ListProviders)
	g.PUT("/plugins/providers/:kind", h.SelectProvider)
	// 通用扫码登录动作发现（S1）：按站点列出插件声明并已授权的登录动作。
	g.GET("/plugins/login-actions", h.ListLoginActions)
	// 通用原文站点接管发现：按已启用插件声明的 OriginalSiteRenderer 匹配 URL（查看原文入口用）。
	g.GET("/plugins/original-site", h.ListOriginalSiteMatch)
	// 插件市场（P3）：官方 registry.json 浏览 / 搜索 / 一键安装。走独立小接口 + 类型断言，
	// 不往 PluginService 接口加方法（同 UploadPlugin / DataTokenResolver 的取舍）。
	g.GET("/plugins/market", h.Market)
	g.GET("/plugins/market/search", h.SearchMarket)
	g.GET("/plugins/market/readme", h.MarketReadme)
	g.GET("/plugins/market/icon/:id", h.MarketIcon)
	g.GET("/plugins/market/mirrors", h.MarketMirrors)
	g.PUT("/plugins/market/mirrors", h.MarketMirrors)
	g.POST("/plugins/market/install", h.InstallFromMarket)
	// （已移除）POST /plugins/market/bundles/install：默认包成员专用自动授权启用链路。
	// 插件包：导入链接（记住后留在发现列表）与移除导入；安装记录 / 移除记录。
	g.POST("/plugins/market/bundles/import", h.ImportBundle)
	g.DELETE("/plugins/market/bundles/imported", h.RemoveImportedBundle)
	g.POST("/plugins/market/bundles/installed", h.AddInstalledBundle)
	g.DELETE("/plugins/market/bundles/installed", h.RemoveInstalledBundle)
	g.PATCH("/plugins/:id", h.SetEnabled)
	g.DELETE("/plugins/:id", h.Uninstall)
	g.GET("/plugins/:id/settings", h.GetSettings)
	// 诊断快照（依赖状态 / 运行态 / 权限 / 存储 / 日志尾部；不含设置值与凭证）。
	g.GET("/plugins/:id/diagnostics", h.Diagnostics)
	g.PUT("/plugins/:id/settings", h.PutSettings)
	// 站点共享凭证（契约 v2）：只回 manifest.credentialSites 声明过的站点。
	// GET 返回真值——插件自身要用真实 Cookie 去调第三方；信任模型与 permissions 一致（本机单用户，非沙箱）。
	g.GET("/plugins/:id/credentials", h.PluginCredentials)
	g.PUT("/plugins/:id/credentials", h.PutPluginCredentials)
	// 插件使用凭证库时的账号选择（站点一对多里挑一个给该插件使用；accountId 空 = 默认账号）。
	g.PUT("/plugins/:id/credential-account", h.SetPluginCredentialAccount)
	// 内嵌登录安全验证：签发短期会话，验证完成后用同一登录会话续扫二维码。
	g.POST("/plugins/:id/login-verify/sessions", h.CreateLoginVerifySession)
	g.POST("/plugins/:id/login-verify/resume", h.ResumeLoginVerify)
	g.POST("/plugins/:id/actions/:actionId/test", h.TestAction)
	g.POST("/plugins/:id/actions/:actionId/invoke", h.InvokePluginAction)
	// 通用宿主只读数据 API（插件 token 域）：feeds/folders/filters/entries，按权限门返回数据。
	g.GET("/plugins/:id/host/feeds", h.PluginHostFeeds)
	g.GET("/plugins/:id/host/folders", h.PluginHostFolders)
	g.GET("/plugins/:id/host/filters", h.PluginHostFilters)
	g.GET("/plugins/:id/host/entries", h.PluginHostEntries)
	g.GET("/plugins/:id/host/stats", h.PluginHostStats)
	g.GET("/plugins/:id/host/entry-ids", h.PluginHostEntryIDs)
	g.GET("/plugins/:id/host/semantic-search", h.PluginHostSemanticSearch)
	g.GET("/plugins/:id/host/embedding-status", h.PluginHostEmbeddingStatus)
	g.GET("/plugins/:id/host/entries/:entryId/similar", h.PluginHostSimilar)
	g.GET("/plugins/:id/host/entries/:entryId/tags", h.PluginHostEntryTags)
	g.GET("/plugins/:id/host/tags", h.PluginHostTags)
	g.GET("/plugins/:id/host/recommend-preferences", h.PluginHostRecommendPreferences)
	// 站点凭证（插件 token 域，复用站点共享凭证层）：GET 读声明站点字段，PUT 写字段。
	g.GET("/plugins/:id/host/credentials", h.PluginHostCredentials)
	g.GET("/plugins/:id/host/credentials/accounts", h.PluginHostCredentialAccounts)
	g.PUT("/plugins/:id/host/credentials", h.PluginHostSaveCredentials)
	// 宿主 RSSHub 实例配置（baseUrl / accessKey）。
	g.GET("/plugins/:id/host/rsshub", h.PluginHostRSSHub)
	// 通用宿主写 API（插件 token 域）：条目状态 / 订阅 / 文件夹 / 规则，按权限门执行。
	g.POST("/plugins/:id/host/entries/state", h.PluginHostEntryBulkState)
	g.POST("/plugins/:id/host/entries/mark-all-read", h.PluginHostEntryMarkAllRead)
	g.POST("/plugins/:id/host/entries/:entryId/read", h.PluginHostEntryMarkRead)
	g.POST("/plugins/:id/host/entries/:entryId/starred", h.PluginHostEntryMarkStarred)
	g.POST("/plugins/:id/host/entries/impressions", h.PluginHostRecordImpressions)
	g.POST("/plugins/:id/host/entries/:entryId/dwell", h.PluginHostRecordDwell)
	g.POST("/plugins/:id/host/feeds", h.PluginHostCreateFeed)
	g.PUT("/plugins/:id/host/feeds/:feedId", h.PluginHostUpdateFeed)
	g.POST("/plugins/:id/host/feeds/:feedId/move", h.PluginHostMoveFeed)
	g.DELETE("/plugins/:id/host/feeds/:feedId", h.PluginHostDeleteFeed)
	g.POST("/plugins/:id/host/folders", h.PluginHostCreateFolder)
	g.PUT("/plugins/:id/host/folders/:folderId", h.PluginHostUpdateFolder)
	g.POST("/plugins/:id/host/folders/:folderId/move", h.PluginHostMoveFolder)
	g.DELETE("/plugins/:id/host/folders/:folderId", h.PluginHostDeleteFolder)
	g.POST("/plugins/:id/host/filters", h.PluginHostCreateFilter)
	g.PUT("/plugins/:id/host/filters/:filterId", h.PluginHostUpdateFilter)
	g.POST("/plugins/:id/host/filters/:filterId/toggle", h.PluginHostToggleFilter)
	g.DELETE("/plugins/:id/host/filters/:filterId", h.PluginHostDeleteFilter)
	// 主题库（token 域）：列出 / 读取 / 删除导入主题（theme:read；删除需 theme.write）。
	g.GET("/plugins/:id/host/themes", h.PluginHostThemes)
	g.GET("/plugins/:id/host/themes/:themeId", h.PluginHostTheme)
	g.DELETE("/plugins/:id/host/themes/:themeId", h.PluginHostDeleteTheme)
	// 网络代抓（视频评论插件的地基，规格 §3）：同 /plugins/:id/data/* 一样走登录态 JWT。
	// 插件在沙箱里不能联网，由宿主按白名单 + SSRF 拦截代抓第三方 API。
	g.POST("/plugins/:id/net", h.PluginNet)
	// K0 · F2 代抓审计（最近的记录，给插件页排障用）。
	g.GET("/plugins/:id/net/audit", h.PluginNetAudit)
	// 插件间互调审计（最近的记录，给插件页排障用；口径同代抓审计）。
	g.GET("/plugins/:id/interop/audit", h.PluginInteropAudit)
	// 受控私网：用户显式新增的放行主机（完整 origin）。GET 读声明 + 用户主机；POST 新增；DELETE 删除。
	g.GET("/plugins/:id/net/hosts", h.NetHosts)
	g.POST("/plugins/:id/net/hosts", h.AddNetHost)
	g.DELETE("/plugins/:id/net/hosts", h.RemoveNetHost)
	// K0 · F3 声明 ≠ 授权：读 / 写某个插件的逐条授权；按能力 key 派发（注册表）。
	g.GET("/plugins/:id/grants", h.GetPluginGrants)
	g.PUT("/plugins/:id/grants", h.PutPluginGrants)
	g.POST("/plugins/:id/capabilities/:key", h.InvokePluginCapability)
	g.POST("/plugins/:id/host/invoke", h.InvokePluginInterop)
	// 异步任务（P4-3）：提交 / 列表 / 状态 / 取消。归属校验在任务服务内（只认属于该插件的任务）。
	g.GET("/plugins/:id/tasks", h.ListPluginTasks)
	g.POST("/plugins/:id/tasks", h.SubmitPluginTask)
	g.GET("/plugins/:id/tasks/:taskId", h.GetPluginTask)
	g.POST("/plugins/:id/tasks/:taskId/cancel", h.CancelPluginTask)
	// 插件专属数据（56-19）。段数不同（整 collection 2 段 / 单键 3 段）⇒ 不会互相吃掉；
	// 宿主只认「插件碰自己」：id 由路由给出，外部插件走 socket 时由宿主注入，插件填不了别人的。
	g.GET("/plugins/:id/data/:collection", h.ListPluginData)
	g.DELETE("/plugins/:id/data/:collection", h.DeletePluginDataCollection)
	g.GET("/plugins/:id/data/:collection/:key", h.GetPluginData)
	g.PUT("/plugins/:id/data/:collection/:key", h.PutPluginData)
	g.DELETE("/plugins/:id/data/:collection/:key", h.DeletePluginData)
	// 正文装饰聚合（56-21）：路由按业务挂在 /entries/:id 下（阅读器取装饰的入口），
	// 聚合逻辑却属插件域（要注册表 + 各插件），所以由 PluginHandler 注册 ——
	// 为它把 PluginService 塞进 EntryHandler 要动 NewEntryHandler/NewRouter 的签名与既有测试，不值当。
	g.GET("/entries/:id/decorations", h.ListEntryDecorations)
	// 条目卡片装饰批量聚合（整卡模糊等）：静态段排在 :id 之前，避免被参数路由抢匹配。
	g.GET("/entries/card-decorations", h.ListEntryCardDecorations)
	// 沙箱界面资源（56-24）：插件自带 HTML/JS，宿主按同源路径服务（iframe 侧是 opaque origin）。
	// 两条路由：`/ui` 与 `/ui/*` —— 前者让 `<iframe src="…/ui">` 少一次 301（FileServer 的目录重定向），
	// 两条都走同一个 handler；`*` 拿到的是不带前导斜杠的相对路径（空串 = 目录根）。
	g.GET("/plugins/:id/ui", h.GetUIAssets)
	g.GET("/plugins/:id/ui/*", h.GetUIAssets)
}

// RegisterPublicRoutes 公开只读路由：插件图标（包内文件或宿主代理的外部网址）给 <img> 用，
// 不能带 Authorization 头。只暴露图标字节，不暴露插件数据 / 设置 / 动作。
func (h *PluginHandler) RegisterPublicRoutes(g *echo.Group) {
	g.GET("/plugin-icons/:id", h.GetPluginIcon)
	g.GET("/plugin-icons/:id/badges/:badge", h.GetPluginBadgeIcon)
	g.GET("/plugin-icons/:id/assets/*path", h.GetPluginIconAsset)
}

type pluginIconAssetProvider interface {
	PluginIconAsset(ctx context.Context, id string) (service.IconAsset, error)
}

// pluginIconHeaders 图标响应统一安全头：禁 MIME 嗅探、不缓存；SVG 额外挂 CSP 禁脚本 / 外链。
func pluginIconHeaders(contentType string, h *echo.Response) {
	h.Header().Set("X-Content-Type-Options", "nosniff")
	h.Header().Set("Cache-Control", "no-cache")
	if contentType == "image/svg+xml" {
		// SVG 作为图片被 <img> 加载时不会执行脚本；但用户直接打开图标地址时是同源 SVG 文档，
		// 用 CSP 禁掉脚本 / 外链，避免恶意插件借图标页偷宿主登录态。
		h.Header().Set("Content-Security-Policy", "default-src 'none'; style-src 'unsafe-inline'")
	}
}

type pluginBadgeIconFileProvider interface {
	PluginBadgeIconFile(id, badgeID string) (string, error)
}

type pluginIconAssetFileProvider interface {
	PluginIconAssetFile(id, relPath string) (string, error)
}

var pluginIconTypes = map[string]string{
	".svg":  "image/svg+xml",
	".png":  "image/png",
	".jpg":  "image/jpeg",
	".jpeg": "image/jpeg",
	".webp": "image/webp",
	".gif":  "image/gif",
	".ico":  "image/x-icon",
	".avif": "image/avif",
}

// GetPluginBadgeIcon 通用订阅图标角标（manifest.badges[].icon）的公开只读图标资源。
func (h *PluginHandler) GetPluginBadgeIcon(c echo.Context) error {
	provider, ok := h.service.(pluginBadgeIconFileProvider)
	if !ok {
		return c.JSON(http.StatusNotFound, errorResponse{Error: "plugin icon not found"})
	}
	return servePluginIconFile(c, func() (string, error) {
		return provider.PluginBadgeIconFile(c.Param("id"), c.Param("badge"))
	})
}

// GetPluginIconAsset 插件包内图标资产（贡献引用的相对路径图片）的公开只读资源。
// 路径穿越 / symlink / 坏扩展名 / 缺失 / 超限统一 404，响应体不泄漏文件系统路径。
func (h *PluginHandler) GetPluginIconAsset(c echo.Context) error {
	provider, ok := h.service.(pluginIconAssetFileProvider)
	if !ok {
		return c.JSON(http.StatusNotFound, errorResponse{Error: "plugin icon not found"})
	}
	// Echo 通配段经 Param("*") 取出且不解码；先解码，解码失败按非法路径 404。
	rel, err := url.PathUnescape(strings.TrimPrefix(c.Param("*"), "/"))
	if err != nil {
		return c.JSON(http.StatusNotFound, errorResponse{Error: "plugin icon not found"})
	}
	return servePluginIconFile(c, func() (string, error) {
		return provider.PluginIconAssetFile(c.Param("id"), rel)
	})
}

func servePluginIconFile(c echo.Context, resolve func() (string, error)) error {
	path, err := resolve()
	if err != nil {
		return c.JSON(http.StatusNotFound, errorResponse{Error: "plugin icon not found"})
	}
	info, err := os.Lstat(path)
	if err != nil || info.Mode()&os.ModeSymlink != 0 || !info.Mode().IsRegular() || info.Size() <= 0 || info.Size() > 2<<20 {
		return c.JSON(http.StatusNotFound, errorResponse{Error: "plugin icon not found"})
	}
	contentType, ok := pluginIconTypes[strings.ToLower(filepath.Ext(path))]
	if !ok {
		return c.JSON(http.StatusNotFound, errorResponse{Error: "plugin icon not found"})
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return c.JSON(http.StatusNotFound, errorResponse{Error: "plugin icon not found"})
	}
	pluginIconHeaders(contentType, c.Response())
	return c.Blob(http.StatusOK, contentType, data)
}

func (h *PluginHandler) GetPluginIcon(c echo.Context) error {
	provider, ok := h.service.(pluginIconAssetProvider)
	if !ok {
		return c.JSON(http.StatusNotFound, errorResponse{Error: "plugin icon not found"})
	}
	asset, err := provider.PluginIconAsset(c.Request().Context(), c.Param("id"))
	if err != nil {
		return c.JSON(http.StatusNotFound, errorResponse{Error: "plugin icon not found"})
	}
	pluginIconHeaders(asset.ContentType, c.Response())
	return c.Blob(http.StatusOK, asset.ContentType, asset.Data)
}

// pluginMarketIconProvider 发现页（未安装插件）市场图标的代理拉取入口。
type pluginMarketIconProvider interface {
	FetchPluginMarketIcon(ctx context.Context, id string) (service.IconAsset, error)
}

// pluginMarketIconSourceProvider 按成员来源 registry 解析市场图标（第三方 / 导入插件包成员用）。
// 单独接口避免往既有 PluginService / 旧 mock 加方法；不实现时带 source 的请求回 404。
type pluginMarketIconSourceProvider interface {
	FetchPluginMarketIconFromSource(ctx context.Context, id, source string) (service.IconAsset, error)
}

// MarketIcon godoc
// @Summary 按需拉取发现页市场图标（registry iconUrl）
// @Description 清单里只放 iconUrl，打开发现页时由宿主代理拉取并按 URL 缓存；返回图片字节，未配置 / 拉取失败返回 404。
// @Tags plugins
// @Produce image/*
// @Param id path string true "市场条目插件 id"
// @Param source query string false "成员来源 registry 地址（第三方 / 导入插件包成员图标用）"
// @Success 200 {file} binary
// @Failure 404 {object} errorResponse "未配置图标或拉取失败"
// @Router /api/plugins/market/icon/{id} [get]
func (h *PluginHandler) MarketIcon(c echo.Context) error {
	provider, ok := h.service.(pluginMarketIconProvider)
	if !ok {
		return c.JSON(http.StatusNotFound, errorResponse{Error: "market icon not found"})
	}
	var (
		asset service.IconAsset
		err   error
	)
	if source := strings.TrimSpace(c.QueryParam("source")); source != "" {
		sp, ok := h.service.(pluginMarketIconSourceProvider)
		if !ok {
			return c.JSON(http.StatusNotFound, errorResponse{Error: "market icon not found"})
		}
		asset, err = sp.FetchPluginMarketIconFromSource(c.Request().Context(), c.Param("id"), source)
	} else {
		asset, err = provider.FetchPluginMarketIcon(c.Request().Context(), c.Param("id"))
	}
	if err != nil {
		return c.JSON(http.StatusNotFound, errorResponse{Error: "market icon not found"})
	}
	pluginIconHeaders(asset.ContentType, c.Response())
	return c.Blob(http.StatusOK, asset.ContentType, asset.Data)
}

type pluginCatalogResponse struct {
	Plugins []pluginCatalogItem `json:"plugins"`
}

type pluginCatalogItem struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	Description string `json:"description"`
	Version     string `json:"version"`
	Icon        string `json:"icon,omitempty"`
	Builtin     bool   `json:"builtin"`
	// Transport builtin（编译进二进制）| http（外部进程，即装即用）
	Transport string                   `json:"transport"`
	Enabled   bool                     `json:"enabled"`
	Actions   []plugin.ActionMeta      `json:"actions"`
	Sections  []plugin.SettingsSection `json:"sections"`
	// LastError 外部插件最近一次故障（非空 ⇒ UI 显示「已崩溃 / 起不来」）
	LastError string `json:"lastError,omitempty"`
	// Tier / Source 插件来源（builtin / official / community / local）
	Tier   string `json:"tier,omitempty"`
	Source string `json:"source,omitempty"`
	// Repo 来源仓库 owner/repo（宿主按来源填；审核匹配用）
	Repo string `json:"repo,omitempty"`
	// Reviewed 是否命中官方审核清单（repo + id + 版本同时命中）
	Reviewed bool `json:"reviewed"`
	// CredentialSites 插件声明要读的站点（契约 v2）；设置页据此渲染「站点凭证」输入框。
	CredentialSites []string `json:"credentialSites,omitempty"`
	// Title 插件卡片标题的可选文本引用（manifest 的 title，审查 P2-10）：
	// `{"$t":"key"}` 走插件字典，或普通字符串；缺省时前端回落 name。
	// 同样因为 CatalogItem 嵌 Meta，这里必须显式带出，否则目录接口丢字段。
	// swaggertype：json.RawMessage 默认会被 swag 画成「整数数组」（[]byte），与实际形状不符；
	// 实际是 `{"$t":"key"}` 对象或普通字符串，文档按 object 标，描述里写清两种形状。
	Title json.RawMessage `json:"title,omitempty" swaggertype:"object"`
	// Settings 原生设置 schema（契约 v2 §3.2）；前端据此走通用 SettingsSchemaForm。
	// CatalogItem 虽嵌了 Meta 带 Settings，但这个手写投影必须显式带出，否则目录接口丢字段。
	Settings *plugin.SettingsSchema `json:"settings,omitempty"`
	// Permissions 声明式权限/能力词（manifest 为准）；前端据此识别 sync.source 等插件能力，不写死插件 id。
	Permissions []string `json:"permissions,omitempty"`
	// Sync 同步源通用订阅能力声明（manifest "sync" 段）：订阅写操作、额外字段、文件夹约束、新增路由。
	Sync *plugin.SyncCapabilities `json:"sync,omitempty"`
	// Badges 通用订阅图标角标声明（manifest "badges" 段）：设置页统一列表据此列出插件徽标。
	Badges []plugin.FeedBadgeSpec `json:"badges,omitempty"`
	// Size 外部插件目录静态占用（字节，不含 .home / tmp / 日志 / socket）；内置插件缺省。
	Size int64 `json:"size,omitempty"`
	// SDKVersion / MinHostVersion 插件声明的 SDK 与最低宿主版本要求（缺省 = 不限）。
	SDKVersion     string `json:"sdkVersion,omitempty"`
	MinHostVersion string `json:"minHostVersion,omitempty"`
	// Compatibility 相对当前宿主的兼容状态（与安装拦截同一套规则）。
	Compatibility service.PluginCompatibility `json:"compatibility"`
	// Dependencies 插件依赖解析结果（每个声明的依赖当前是 ok / missing / disabled / version）。
	Dependencies []service.PluginDependencyStatus `json:"dependencies,omitempty"`
}

// toCatalogItems 清单出参（三条路由共用一份映射，别各写一遍）。
func toCatalogItems(items []plugin.CatalogItem) []pluginCatalogItem {
	out := make([]pluginCatalogItem, 0, len(items))
	for _, item := range items {
		out = append(out, pluginCatalogItem{
			ID:              item.ID,
			Name:            item.Name,
			Description:     item.Description,
			Version:         item.Version,
			Icon:            item.Icon,
			Builtin:         item.Builtin,
			Transport:       item.Transport,
			Enabled:         item.Enabled,
			Actions:         item.Actions,
			Sections:        item.Sections,
			LastError:       item.LastError,
			Tier:            item.Tier,
			Source:          item.Source,
			Repo:            item.Repo,
			Reviewed:        item.Reviewed,
			CredentialSites: item.CredentialSites,
			Title:           item.Title,
			Settings:        item.Settings,
			Permissions:     item.Permissions,
			Sync:            item.Sync,
			Badges:          item.Badges,
			SDKVersion:      item.SDKVersion,
			MinHostVersion:  item.MinHostVersion,
			Compatibility:   service.CheckPluginCompatibility(item.SDKVersion, item.MinHostVersion),
			Dependencies:    service.ResolvePluginDependencies(item.Meta, items),
		})
	}
	return out
}

// pluginSizeProvider 只由真实现提供（与 DataTokenResolver 同款类型断言，不扩 PluginService 接口逼 mock 跟着改）。
type pluginSizeProvider interface {
	PluginSizeBytes(id string) int64
}

// catalogResponse 组清单出参：纯映射之外，若有真 service 就补外部插件的磁盘占用。
func (h *PluginHandler) catalogResponse(items []plugin.CatalogItem) pluginCatalogResponse {
	out := toCatalogItems(items)
	if provider, ok := h.service.(pluginSizeProvider); ok {
		for i := range out {
			if out[i].Builtin {
				continue
			}
			out[i].Size = provider.PluginSizeBytes(out[i].ID)
		}
	}
	return pluginCatalogResponse{Plugins: out}
}

type pluginMirrorSettings interface {
	MirrorSettings(ctx context.Context) (bool, []string, error)
	PutMirrorSettings(ctx context.Context, enabled bool, prefixes []string) error
}

type pluginMirrorSettingsResponse struct {
	Enabled  bool     `json:"enabled"`
	Prefixes []string `json:"prefixes"`
}

type pluginMirrorSettingsRequest struct {
	Enabled  bool     `json:"enabled"`
	Prefixes []string `json:"prefixes"`
}

// MarketMirrors godoc
// @Summary GitHub 镜像加速设置
// @Description GET 返回开关与生效前缀（未配置时给内置默认）；PUT 保存（关闭写 off，重启后仍生效）。
// @Tags plugins
// @Accept json
// @Produce json
// @Success 200 {object} pluginMirrorSettingsResponse
// @Router /api/plugins/market/mirrors [get]
func (h *PluginHandler) MarketMirrors(c echo.Context) error {
	m, ok := h.service.(pluginMirrorSettings)
	if !ok {
		return c.JSON(http.StatusNotImplemented, map[string]string{"error": "插件服务不支持镜像设置"})
	}
	ctx := c.Request().Context()
	if c.Request().Method == http.MethodPut {
		var req pluginMirrorSettingsRequest
		if err := c.Bind(&req); err != nil {
			return c.JSON(http.StatusBadRequest, map[string]string{"error": "请求格式错误"})
		}
		if err := m.PutMirrorSettings(ctx, req.Enabled, req.Prefixes); err != nil {
			return c.JSON(http.StatusInternalServerError, map[string]string{"error": err.Error()})
		}
	}
	enabled, prefixes, err := m.MirrorSettings(ctx)
	if err != nil {
		return c.JSON(http.StatusInternalServerError, map[string]string{"error": err.Error()})
	}
	if prefixes == nil {
		prefixes = []string{}
	}
	return c.JSON(http.StatusOK, pluginMirrorSettingsResponse{Enabled: enabled, Prefixes: prefixes})
}

type pluginSettingsResponse struct {
	Values map[string]string `json:"values"`
}

type pluginSettingsRequest struct {
	Values map[string]string `json:"values"`
}

// pluginCredentialsResponse 站点凭证出参：sites.<site> = {field: 真值} 字段表；只含该插件声明过的站点。
// accounts/selection 给设置页（插件凭证字段、插件调用凭证时的选账号弹层）渲染账号列表与当前选择；
// 账号信息不含明文 cookie，cookie 仍只在 sites 里返回当前生效的那一份。
type pluginCredentialsResponse struct {
	Sites     map[string]map[string]string                  `json:"sites"`
	Accounts  map[string][]service.CredentialLibraryAccount `json:"accounts,omitempty"`
	Selection map[string]string                             `json:"selection,omitempty"`
}

// pluginCredentialWriteRequest 写站点凭证：一次写一个站点的若干字段（空值=删该字段）。
type pluginCredentialWriteRequest struct {
	Site   string            `json:"site"`
	Values map[string]string `json:"values"`
}

// pluginCredentialAccountRequest 为插件选择某站点要使用的凭证库账号。
type pluginCredentialAccountRequest struct {
	Site      string `json:"site"`
	AccountID string `json:"accountId"`
}

// pluginCredentialProvider 只有真 pluginService 实现；用类型断言取，不往 PluginService 接口加方法。
type pluginCredentialProvider interface {
	PluginCredentials(ctx context.Context, pluginID string) (map[string]map[string]string, error)
}

type pluginCredentialWriter interface {
	PutPluginCredentials(ctx context.Context, pluginID, site string, values map[string]string) (map[string]map[string]string, error)
}

type pluginCredentialAccountsProvider interface {
	PluginCredentialAccounts(ctx context.Context, pluginID string) (map[string][]service.CredentialLibraryAccount, map[string]string, error)
}

type pluginCredentialAccountWriter interface {
	SetPluginCredentialAccount(ctx context.Context, pluginID, site, accountID string) (map[string]map[string]string, error)
}

func (h *PluginHandler) credentialResponse(ctx context.Context, pluginID string, sites map[string]map[string]string) pluginCredentialsResponse {
	if sites == nil {
		sites = map[string]map[string]string{}
	}
	resp := pluginCredentialsResponse{Sites: sites}
	if provider, ok := h.service.(pluginCredentialAccountsProvider); ok {
		if accounts, selection, err := provider.PluginCredentialAccounts(ctx, pluginID); err == nil {
			resp.Accounts = accounts
			resp.Selection = selection
		}
	}
	return resp
}

type pluginEnabledRequest struct {
	Enabled bool `json:"enabled"`
}

// pluginContributionsResponse 各 surface 的界面贡献。surfaces 为空时是 {}（handler 负责初始化 map）。
type pluginContributionsResponse struct {
	Surfaces map[plugin.Surface][]plugin.Contribution `json:"surfaces"`
}

// pluginViewsResponse 插件注册的视图。空时是 []（handler 负责兜底，不是 null）。
type pluginViewsResponse struct {
	Views []plugin.View `json:"views"`
}

// ListContributions godoc
// @Summary 各插入位置（surface）上可用的插件界面项
// @Tags plugins
// @Produce json
// @Success 200 {object} pluginContributionsResponse
// @Router /api/plugins/contributions [get]
func (h *PluginHandler) ListContributions(c echo.Context) error {
	surfaces := h.service.Contributions(c.Request().Context())
	if surfaces == nil {
		surfaces = map[plugin.Surface][]plugin.Contribution{}
	}
	return c.JSON(http.StatusOK, pluginContributionsResponse{Surfaces: surfaces})
}

// ListViews godoc
// @Summary 插件注册的视图（视图切换器一份数据）
// @Description 只含**已启用**插件；按插件 id 排序，宿主注入 plugin 字段。
// @Description custom 视图必须声明 ui:custom 且带 entry，否则被注册表丢弃（防绕过 /ui/ 门禁）。
// @Tags plugins
// @Produce json
// @Success 200 {object} pluginViewsResponse
// @Router /api/plugins/views [get]
func (h *PluginHandler) ListViews(c echo.Context) error {
	views := h.service.Views(c.Request().Context())
	if views == nil {
		// 没有视图时是 []（不是 null）：前端直接遍历/渲染，不必判空
		views = []plugin.View{}
	}
	return c.JSON(http.StatusOK, pluginViewsResponse{Views: views})
}

// List godoc
// @Summary 插件清单（含各插件声明的动作与设置段）
// @Tags plugins
// @Produce json
// @Success 200 {object} pluginCatalogResponse
// @Router /api/plugins [get]
func (h *PluginHandler) List(c echo.Context) error {
	items, err := h.service.Catalog(c.Request().Context())
	if err != nil {
		logger.Error("plugin catalog failed", "module", "handler", "action", "list", "resource", "plugin", "result", "failed", "error", err)
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, h.catalogResponse(items))
}

// pluginDiagnosticsProvider 只由真实现提供（与 pluginSizeProvider 同款类型断言，不扩 PluginService 接口）。
type pluginDiagnosticsProvider interface {
	PluginDiagnostics(ctx context.Context, id string) (*service.PluginDiagnostics, error)
}

// Diagnostics godoc
// @Summary 读取一个插件的诊断快照
// @Description 汇总依赖状态 / 运行时 / 兼容性 / 权限声明与授权 / 存储占用 / 日志尾部（最多 32 KiB）。
// @Description 绝不包含插件设置值与凭证。内置插件也可读（无运行时与日志）。
// @Tags plugins
// @Produce json
// @Param id path string true "插件 id"
// @Success 200 {object} service.PluginDiagnostics
// @Failure 404 {object} errorResponse
// @Router /api/plugins/{id}/diagnostics [get]
func (h *PluginHandler) Diagnostics(c echo.Context) error {
	provider, ok := h.service.(pluginDiagnosticsProvider)
	if !ok {
		return c.JSON(http.StatusNotImplemented, errorResponse{Error: "diagnostics not available"})
	}
	diag, err := provider.PluginDiagnostics(c.Request().Context(), c.Param("id"))
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, diag)
}

// SetEnabled godoc
// @Summary 启用 / 停用一个插件
// @Tags plugins
// @Accept json
// @Produce json
// @Param id path string true "插件 id"
// @Param body body pluginEnabledRequest true "启停"
// @Success 200 {object} pluginCatalogResponse
// @Failure 409 {object} errorResponse "需要先确认插件权限（code=plugin_consent_required，前端弹权限确认）"
// @Router /api/plugins/{id} [patch]
func (h *PluginHandler) SetEnabled(c echo.Context) error {
	var req pluginEnabledRequest
	if err := c.Bind(&req); err != nil {
		return writeServiceError(c, err)
	}
	items, err := h.service.SetEnabled(c.Request().Context(), c.Param("id"), req.Enabled)
	if err != nil {
		logger.Error("plugin set enabled failed", "module", "handler", "action", "update", "resource", "plugin", "result", "failed", "id", c.Param("id"), "error", err)
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, h.catalogResponse(items))
}

// Uninstall godoc
// @Summary 卸载一个外部插件（彻底删除程序文件并清干净残留）
// @Description 只对外部插件生效：停进程并彻底删除插件目录 plugins/<id>/，
// @Description 连同该 id 历史遗留的 <id>.removed-* 归档一起清掉（卸载不保留任何归档）；
// @Description 再清掉 plugin_data、plugin.<id>.* 设置与 plugins 行，返回最新清单。
// @Description 内置插件不可卸载，只能停用（409）。
// @Tags plugins
// @Produce json
// @Param id path string true "插件 id"
// @Success 200 {object} pluginCatalogResponse
// @Failure 404 {object} errorResponse "插件不存在"
// @Failure 409 {object} errorResponse "内置插件不可卸载，只能停用"
// @Router /api/plugins/{id} [delete]
func (h *PluginHandler) Uninstall(c echo.Context) error {
	items, err := h.service.Uninstall(c.Request().Context(), c.Param("id"))
	if err != nil {
		logger.Error("plugin uninstall failed", "module", "handler", "action", "uninstall", "resource", "plugin", "result", "failed", "id", c.Param("id"), "error", err)
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, h.catalogResponse(items))
}

// GetSettings godoc
// @Summary 读插件设置（secret 字段掩码）
// @Tags plugins
// @Produce json
// @Success 200 {object} pluginSettingsResponse
// @Router /api/plugins/{id}/settings [get]
func (h *PluginHandler) GetSettings(c echo.Context) error {
	result, err := h.service.GetSettings(c.Request().Context(), c.Param("id"))
	if err != nil {
		return writeServiceError(c, err)
	}
	if result.Values == nil {
		result.Values = map[string]string{}
	}
	return c.JSON(http.StatusOK, pluginSettingsResponse{Values: result.Values})
}

// PutSettings godoc
// @Summary 写插件设置（值为掩码 = 保持原值）
// @Tags plugins
// @Accept json
// @Produce json
// @Success 200 {object} pluginSettingsResponse
// @Router /api/plugins/{id}/settings [put]
func (h *PluginHandler) PutSettings(c echo.Context) error {
	var req pluginSettingsRequest
	if err := c.Bind(&req); err != nil {
		return writeServiceError(c, err)
	}
	result, err := h.service.PutSettings(c.Request().Context(), c.Param("id"), req.Values)
	if err != nil {
		return writeServiceError(c, err)
	}
	if result.Values == nil {
		result.Values = map[string]string{}
	}
	return c.JSON(http.StatusOK, pluginSettingsResponse{Values: result.Values})
}

// PluginCredentials godoc
// @Summary 读插件声明的站点共享凭证（真值，只含 manifest.credentialSites 声明过的站点）
// @Tags plugins
// @Produce json
// @Success 200 {object} pluginCredentialsResponse
// @Failure 404 {object} errorResponse
// @Router /api/plugins/{id}/credentials [get]
func (h *PluginHandler) PluginCredentials(c echo.Context) error {
	id := strings.TrimSpace(c.Param("id"))
	provider, ok := h.service.(pluginCredentialProvider)
	if !ok {
		return c.JSON(http.StatusOK, pluginCredentialsResponse{Sites: map[string]map[string]string{}})
	}
	ctx := c.Request().Context()
	sites, err := provider.PluginCredentials(ctx, id)
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, h.credentialResponse(ctx, id, sites))
}

// PutPluginCredentials godoc
// @Summary 写插件声明过的站点共享凭证（未声明站点 403；外部插件需申请并获授 credentials 能力）
// @Tags plugins
// @Accept json
// @Produce json
// @Param id path string true "插件 id"
// @Param body body pluginCredentialWriteRequest true "{site, values}"
// @Success 200 {object} pluginCredentialsResponse
// @Failure 400 {object} errorResponse
// @Failure 403 {object} errorResponse "该站点未在 manifest.credentialSites 声明，或未获 credentials 能力"
// @Failure 404 {object} errorResponse
// @Router /api/plugins/{id}/credentials [put]
func (h *PluginHandler) PutPluginCredentials(c echo.Context) error {
	writer, ok := h.service.(pluginCredentialWriter)
	if !ok {
		return c.JSON(http.StatusOK, pluginCredentialsResponse{Sites: map[string]map[string]string{}})
	}
	var req pluginCredentialWriteRequest
	if err := c.Bind(&req); err != nil {
		return writeServiceError(c, err)
	}
	ctx := c.Request().Context()
	id := strings.TrimSpace(c.Param("id"))
	sites, err := writer.PutPluginCredentials(ctx, id, strings.TrimSpace(req.Site), req.Values)
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, h.credentialResponse(ctx, id, sites))
}

// SetPluginCredentialAccount godoc
// @Summary 为插件选择某站点要使用的凭证库账号（accountId 为空 = 用站点默认账号）
// @Tags plugins
// @Accept json
// @Produce json
// @Param id path string true "插件 id"
// @Param body body pluginCredentialAccountRequest true "{site, accountId}"
// @Success 200 {object} pluginCredentialsResponse
// @Failure 400 {object} errorResponse
// @Failure 403 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Router /api/plugins/{id}/credential-account [put]
func (h *PluginHandler) SetPluginCredentialAccount(c echo.Context) error {
	writer, ok := h.service.(pluginCredentialAccountWriter)
	if !ok {
		return c.JSON(http.StatusOK, pluginCredentialsResponse{Sites: map[string]map[string]string{}})
	}
	var req pluginCredentialAccountRequest
	if err := c.Bind(&req); err != nil {
		return writeServiceError(c, err)
	}
	ctx := c.Request().Context()
	id := strings.TrimSpace(c.Param("id"))
	sites, err := writer.SetPluginCredentialAccount(ctx, id, strings.TrimSpace(req.Site), strings.TrimSpace(req.AccountID))
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, h.credentialResponse(ctx, id, sites))
}

// TestAction godoc
// @Summary 让插件动作自己发一条测试（Bark 发送测试推送）
// @Tags plugins
// @Success 200 {object} map[string]int
// @Failure 404 {object} errorResponse
// @Failure 409 {object} errorResponse
// @Failure 502 {object} errorResponse "投递失败，error 里是插件给的可见原因（地址已打码）"
// @Router /api/plugins/{id}/actions/{actionId}/test [post]
func (h *PluginHandler) TestAction(c echo.Context) error {
	err := h.service.TestAction(c.Request().Context(), strings.TrimSpace(c.Param("id")), strings.TrimSpace(c.Param("actionId")))
	if err == nil {
		return c.JSON(http.StatusOK, map[string]int{"status": http.StatusOK})
	}
	logger.Error("plugin action test failed", "module", "handler", "action", "test", "resource", "plugin", "result", "failed", "id", c.Param("id"), "error", err)
	// 没有地址 / 动作不可测这类「用户要改配置」的错 → 400；
	// 其余（真出网失败）→ 502 并回插件给的原因，与旧的 /api/notify/test 同口径
	// （只回 internal error 的话用户看不到为什么发不出去）。
	switch {
	case errors.Is(err, service.ErrInvalid), errors.Is(err, service.ErrPluginActionNotTestable):
		return c.JSON(http.StatusBadRequest, errorResponse{Error: err.Error()})
	case errors.Is(err, service.ErrPluginNotFound), errors.Is(err, service.ErrPluginDisabled):
		return writeServiceError(c, err)
	default:
		return c.JSON(http.StatusBadGateway, errorResponse{Error: err.Error()})
	}
}

// pluginInvokeRequest 界面直调的入参：哪个挂点、选了什么、动作自己的配置 + 参数。
// Params 是 settings.schema 动作的 fields[] 当前值 / review 收集的 decisions（v2 §4.1）。
type pluginInvokeRequest struct {
	Surface   string            `json:"surface"`
	Selection plugin.Selection  `json:"selection"`
	Config    map[string]string `json:"config"`
	Params    map[string]any    `json:"params"`
	// Query 数据源查询的输入框内容（K0 · F1）；Payload 行内动作被点那一行的 {key, props}；
	// Lang 当前界面语言（插件 i18n 的动态文案）。三者都只是**透传**：宿主不解释、不改写。
	Query   string          `json:"query"`
	Payload json.RawMessage `json:"payload"`
	Lang    string          `json:"lang"`
}

// InvokePluginAction godoc
// @Summary 界面直调一个插件动作（按插件声明的权限补上下文）
// @Tags plugins
// @Accept json
// @Produce json
// @Param id path string true "插件 id"
// @Param actionId path string true "动作 id"
// @Param body body pluginInvokeRequest true "挂点 + 选择 + 配置"
// @Success 200 {object} plugin.InvokeResult
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Failure 502 {object} errorResponse "插件执行失败，error 里是插件给的可见原因"
// @Router /api/plugins/{id}/actions/{actionId}/invoke [post]
func (h *PluginHandler) InvokePluginAction(c echo.Context) error {
	var req pluginInvokeRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	pluginID := strings.TrimSpace(c.Param("id"))
	actionID := strings.TrimSpace(c.Param("actionId"))
	result, err := h.service.Invoke(c.Request().Context(), pluginID, actionID, plugin.InvokeRequest{
		Surface:   plugin.Surface(req.Surface),
		Selection: req.Selection,
		Config:    req.Config,
		Params:    req.Params,
		Query:     req.Query,
		Payload:   req.Payload,
		Lang:      req.Lang,
		BaseURL:   h.baseURL(c),
	})
	if err != nil {
		logger.Error("plugin action invoke failed", "module", "handler", "action", "invoke", "resource", "plugin", "result", "failed", "id", pluginID, "actionId", actionID, "error", err)
		switch {
		case errors.Is(err, service.ErrPluginActionNotFound):
			return c.JSON(http.StatusNotFound, errorResponse{Error: err.Error()})
		case errors.Is(err, service.ErrPluginActionNotInvokable), errors.Is(err, service.ErrPluginSurfaceUndeclared):
			return c.JSON(http.StatusBadRequest, errorResponse{Error: err.Error()})
		case errors.Is(err, service.ErrPluginHostOpsForbidden):
			// 动作返回 hostOps 但未声明 feeds:write：403（v2 §4.3.1 权限门负例）。
			return c.JSON(http.StatusForbidden, errorResponse{Error: err.Error()})
		case errors.Is(err, service.ErrPluginCapabilityNotGranted):
			// 插件声明了这个能力但用户没授权：403（与 hostOps 未声明、出网域名未授权同一约定）。
			// 落到 default 会变 502，前端按状态码显示「插件没有响应」，与「未获授权」自相矛盾。
			return c.JSON(http.StatusForbidden, errorResponse{Error: err.Error()})
		case errors.Is(err, service.ErrPluginHostOpsUnavailable):
			return c.JSON(http.StatusInternalServerError, errorResponse{Error: err.Error()})
		case errors.Is(err, service.ErrPluginNotFound), errors.Is(err, service.ErrPluginDisabled), errors.Is(err, service.ErrInvalid):
			return writeServiceError(c, err)
		case errors.Is(err, service.ErrPluginUnreachable):
			// 联系不上插件（进程没起 / 已退出 / 超时）：这不是用户能改的，502
			logger.Warn("plugin unreachable on invoke", "module", "handler", "action", "invoke",
				"resource", "plugin", "result", "failed", "id", pluginID, "actionId", actionID, "error", err)
			return c.JSON(http.StatusBadGateway, errorResponse{Error: "插件没有响应（它可能没在运行）"})
		default:
			// 插件回话了但报错（「先选中文字」这类）：422 + 插件原话 —— 用户改一下就能过，
			// 用 502 会让前端当成网关故障去重试
			var actionErr service.PluginActionError
			if errors.As(err, &actionErr) {
				return c.JSON(http.StatusUnprocessableEntity, errorResponse{Error: actionErr.Reason})
			}
			return c.JSON(http.StatusBadGateway, errorResponse{Error: err.Error()})
		}
	}
	return c.JSON(http.StatusOK, result)
}

// Rescan 手动重新扫描插件目录（55-7b：与 List 同一份 Catalog —— ensureExternal 就在 Catalog 链上，
// 所以「重新扫描」= 再拿一次清单；等不及轮询的用户点它）。
func (h *PluginHandler) Rescan(c echo.Context) error {
	items, err := h.service.Catalog(c.Request().Context())
	if err != nil {
		logger.Error("plugin rescan failed", "module", "handler", "action", "rescan", "resource", "plugin", "result", "failed", "error", err)
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, h.catalogResponse(items))
}

// UploadPlugin godoc
// @Summary 上传并安装一个 zip 插件包
// @Description 包根目录或唯一顶层目录内需有 plugin.json；安装后插件默认停用，需在设置页手动启用。
// @Description 只支持外部插件（transport=http），内置插件 id 不可覆盖；同名插件已安装时返回 409。
// @Tags plugins
// @Accept multipart/form-data
// @Produce json
// @Param file formData file true "插件 zip 包"
// @Success 201 {object} pluginCatalogResponse
// @Failure 400 {object} errorResponse "插件包不合法"
// @Failure 409 {object} errorResponse "插件已存在"
// @Router /api/plugins/upload [post]
func (h *PluginHandler) UploadPlugin(c echo.Context) error {
	type packageInstaller interface {
		InstallPackage(ctx context.Context, filename string, r io.ReaderAt, size int64, acknowledgeUnsigned bool) ([]plugin.CatalogItem, error)
	}
	installer, ok := h.service.(packageInstaller)
	if !ok {
		return c.JSON(http.StatusNotImplemented, errorResponse{Error: "当前部署不支持插件包上传"})
	}
	// 先卡请求体大小（64MB 包 + multipart 头开销），避免恶意大包把内存/磁盘打满。
	c.Request().Body = http.MaxBytesReader(c.Response(), c.Request().Body, 66<<20)
	fh, err := c.FormFile("file")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "请选择一个 .zip 插件包（表单字段名 file）"})
	}
	f, err := fh.Open()
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "读取上传文件失败"})
	}
	defer f.Close()
	// acknowledgeUnsigned：用户确认「该包未经过宿主签名校验、按未签名包信任安装」。
	// 缺省 false；warn/off 策略下未确认会被服务端拒绝（ErrPluginUploadNeedsAck）。
	ack := parseBoolQuery(c.FormValue("acknowledgeUnsigned"))
	items, err := installer.InstallPackage(c.Request().Context(), fh.Filename, f, fh.Size, ack)
	if err != nil {
		logger.Error("plugin upload failed", "module", "handler", "action", "upload", "resource", "plugin", "result", "failed", "filename", fh.Filename, "error", err)
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusCreated, h.catalogResponse(items))
}

// pluginDataValueResponse 单键出参：键 + 不透明值（插件自己的 JSON 字符串，本体不动）。
type pluginDataValueResponse struct {
	Key   string `json:"key"`
	Value string `json:"value"`
}

// pluginDataListResponse collection 列举的出参（空 collection 是 {} 不是 null）。
type pluginDataListResponse struct {
	Values map[string]string `json:"values"`
}

// pluginDataPutRequest 写入入参：value 必须是字符串（插件自己序列化好的 JSON）。
// 不接受任意 JSON 树 —— 本体不解析，原样存，免得「存进去一个对象、读出来是另一种串」。
type pluginDataPutRequest struct {
	Value string `json:"value"`
}

// parsePluginDataEntryID 解析数据接口的条目作用域查询参数 ?entryId=。
// 缺省 / 0 = 插件级；非法值（负数、非数字）回 400。
func parsePluginDataEntryID(c echo.Context) (int64, error) {
	raw := strings.TrimSpace(c.QueryParam("entryId"))
	if raw == "" {
		return 0, nil
	}
	id, err := strconv.ParseInt(raw, 10, 64)
	if err != nil || id < 0 {
		return 0, service.ErrInvalid
	}
	return id, nil
}

// ListPluginData godoc
// @Summary 列插件某个 collection 的键值（?entryId= 条目作用域、?prefix= 过滤、?limit= 限条数）
// @Tags plugins
// @Produce json
// @Param id path string true "插件 id"
// @Param collection path string true "collection 名（^[a-z0-9_-]{1,32}$）"
// @Param entryId query int false "条目 id（缺省/0 = 插件级作用域）"
// @Param prefix query string false "只列以此开头的键（空 = 全部）"
// @Param limit query int false "最多几条（缺省 200，上限 1000）"
// @Success 200 {object} pluginDataListResponse
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Failure 409 {object} errorResponse "插件已停用"
// @Router /api/plugins/{id}/data/{collection} [get]
func (h *PluginHandler) ListPluginData(c echo.Context) error {
	// limit 传垃圾值当缺省处理（别把「前端少填一个参数」变成 500）。
	limit, err := strconv.Atoi(strings.TrimSpace(c.QueryParam("limit")))
	if err != nil {
		limit = 0
	}
	entryID, err := parsePluginDataEntryID(c)
	if err != nil {
		return writeServiceError(c, err)
	}
	values, err := h.service.ListData(c.Request().Context(), c.Param("id"), c.Param("collection"),
		c.QueryParam("prefix"), limit, entryID)
	if err != nil {
		logger.Error("plugin data list failed", "module", "handler", "action", "list", "resource", "plugin_data",
			"result", "failed", "id", c.Param("id"), "collection", c.Param("collection"), "error", err)
		return writeServiceError(c, err)
	}
	if values == nil {
		values = map[string]string{}
	}
	return c.JSON(http.StatusOK, pluginDataListResponse{Values: values})
}

// GetPluginData godoc
// @Summary 读插件自己存的一个键
// @Tags plugins
// @Produce json
// @Param id path string true "插件 id"
// @Param collection path string true "collection 名（^[a-z0-9_-]{1,32}$）"
// @Param key path string true "键名（1..200 字节，特殊字符要 URL 编码）"
// @Param entryId query int false "条目 id（缺省/0 = 插件级作用域）"
// @Success 200 {object} pluginDataValueResponse
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse "键不存在（或插件不存在）"
// @Failure 409 {object} errorResponse "插件已停用"
// @Router /api/plugins/{id}/data/{collection}/{key} [get]
func (h *PluginHandler) GetPluginData(c echo.Context) error {
	entryID, err := parsePluginDataEntryID(c)
	if err != nil {
		return writeServiceError(c, err)
	}
	value, err := h.service.GetData(c.Request().Context(), c.Param("id"), c.Param("collection"), c.Param("key"), entryID)
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, pluginDataValueResponse{Key: c.Param("key"), Value: value})
}

// PutPluginData godoc
// @Summary 写 / 覆盖插件自己的一个键（同键再写 = 覆盖）
// @Tags plugins
// @Accept json
// @Produce json
// @Param id path string true "插件 id"
// @Param collection path string true "collection 名（^[a-z0-9_-]{1,32}$）"
// @Param key path string true "键名（1..200 字节）"
// @Param entryId query int false "条目 id（缺省/0 = 插件级作用域）"
// @Param body body pluginDataPutRequest true "值（字符串，≤256KB）"
// @Success 200 {object} pluginDataValueResponse
// @Failure 400 {object} errorResponse "collection / 键名不合规，或值超 256KB"
// @Failure 404 {object} errorResponse
// @Failure 409 {object} errorResponse "插件已停用"
// @Router /api/plugins/{id}/data/{collection}/{key} [put]
func (h *PluginHandler) PutPluginData(c echo.Context) error {
	var req pluginDataPutRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	entryID, err := parsePluginDataEntryID(c)
	if err != nil {
		return writeServiceError(c, err)
	}
	if err := h.service.PutData(c.Request().Context(), c.Param("id"), c.Param("collection"), c.Param("key"), req.Value, entryID); err != nil {
		logger.Error("plugin data put failed", "module", "handler", "action", "put", "resource", "plugin_data",
			"result", "failed", "id", c.Param("id"), "collection", c.Param("collection"), "key", c.Param("key"), "error", err)
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, pluginDataValueResponse{Key: c.Param("key"), Value: req.Value})
}

// DeletePluginData godoc
// @Summary 删插件自己的一个键（键不在 = 404）
// @Tags plugins
// @Produce json
// @Param id path string true "插件 id"
// @Param collection path string true "collection 名（^[a-z0-9_-]{1,32}$）"
// @Param key path string true "键名"
// @Param entryId query int false "条目 id（缺省/0 = 插件级作用域）"
// @Success 204
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Failure 409 {object} errorResponse "插件已停用"
// @Router /api/plugins/{id}/data/{collection}/{key} [delete]
func (h *PluginHandler) DeletePluginData(c echo.Context) error {
	entryID, err := parsePluginDataEntryID(c)
	if err != nil {
		return writeServiceError(c, err)
	}
	if err := h.service.DeleteData(c.Request().Context(), c.Param("id"), c.Param("collection"), c.Param("key"), entryID); err != nil {
		return writeServiceError(c, err)
	}
	return c.NoContent(http.StatusNoContent)
}

// DeletePluginDataCollection godoc
// @Summary 删插件某个 collection 的全部键（幂等：空 collection 也 204）
// @Tags plugins
// @Produce json
// @Param id path string true "插件 id"
// @Param collection path string true "collection 名（^[a-z0-9_-]{1,32}$）"
// @Param entryId query int false "条目 id（缺省/0 = 插件级作用域）"
// @Success 204
// @Failure 400 {object} errorResponse
// @Failure 404 {object} errorResponse
// @Failure 409 {object} errorResponse "插件已停用"
// @Router /api/plugins/{id}/data/{collection} [delete]
func (h *PluginHandler) DeletePluginDataCollection(c echo.Context) error {
	entryID, err := parsePluginDataEntryID(c)
	if err != nil {
		return writeServiceError(c, err)
	}
	if err := h.service.DeleteDataCollection(c.Request().Context(), c.Param("id"), c.Param("collection"), entryID); err != nil {
		return writeServiceError(c, err)
	}
	return c.NoContent(http.StatusNoContent)
}

// pluginNetRequester 网络代抓能力。用类型断言取（同 DataTokenResolver）：只有真实现有它，
// 不往 PluginService 接口上加方法，免得逼所有 mock 跟着改。
type pluginNetRequester interface {
	PluginNet(ctx context.Context, pluginID string, req service.PluginNetRequest) (service.PluginNetResponse, error)
}

// PluginNet godoc
// @Summary 插件网络代抓（宿主按白名单 + SSRF 拦截代抓第三方 API）
// @Description 只对声明了 network 权限的插件开放。目标必须过主机白名单、不是私网 / loopback，
// @Description 整体 15s 超时、响应体截断到 2 MiB、只回文本类（json/text/javascript）。
// @Description 安全红线：不把宿主 cookie / token 透传给外网；日志不打印敏感头。
// @Tags plugins
// @Accept json
// @Produce json
// @Param id path string true "插件 id"
// @Param body body service.PluginNetRequest true "目标 {url, method, headers, body}"
// @Success 200 {object} service.PluginNetResponse
// @Failure 400 {object} errorResponse "参数不合法 / 白名单外 host / 私网地址 / 非文本内容"
// @Failure 403 {object} errorResponse "插件没有 network 权限"
// @Failure 404 {object} errorResponse
// @Failure 409 {object} errorResponse "插件已停用"
// @Failure 502 {object} errorResponse "联系不上目标 / 超时"
// @Router /api/plugins/{id}/net [post]
func (h *PluginHandler) PluginNet(c echo.Context) error {
	requester, ok := h.service.(pluginNetRequester)
	if !ok {
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "plugin net is not available"})
	}
	// 入站请求体同样限大小：代抓的 body 只是给目标站的一段文本（评论分页参数等），
	// 1 MiB 足够；不设限的话认证用户可以拿超大 body 压后端内存。
	c.Request().Body = http.MaxBytesReader(c.Response(), c.Request().Body, pluginNetMaxRequestBytes)
	var req service.PluginNetRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	start := time.Now()
	resp, err := requester.PluginNet(c.Request().Context(), c.Param("id"), req)
	if err != nil {
		// 失败日志：action=fetch / host / 耗时 / 错误；不打印 cookie 等敏感头。
		logger.Warn("plugin net fetch failed",
			"module", "handler", "action", "fetch", "resource", "plugin-net",
			"result", "failed", "id", c.Param("id"), "host", hostOfURL(req.URL),
			"elapsed_ms", time.Since(start).Milliseconds(), "error", err)
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, resp)
}

// pluginNetMaxRequestBytes 插件代抓接口的入站请求体上限（1 MiB）。
const pluginNetMaxRequestBytes = 1 << 20

// hostOfURL 从 URL 串里取 host 只用于日志（解析失败给空串，不影响主流程）。
func hostOfURL(raw string) string {
	u, err := url.Parse(strings.TrimSpace(raw))
	if err != nil {
		return ""
	}
	return u.Hostname()
}

// pluginNetAuditor 代抓审计（K0 · F2）。类型断言取，不往 PluginService 接口加方法。
type pluginNetAuditor interface {
	PluginNetAudit(pluginID string, limit int) []service.PluginNetAuditEntry
}

type pluginNetAuditResponse struct {
	Entries []service.PluginNetAuditEntry `json:"entries"`
}

// PluginNetAudit godoc
// @Summary 某个插件最近的代抓审计记录
// @Description 内存里最近 200 条（新的在前）；outcome = ok | denied | rate_limited | error。
// @Tags plugins
// @Produce json
// @Param id path string true "插件 id"
// @Param limit query int false "最多几条（默认 50，最大 200）"
// @Success 200 {object} pluginNetAuditResponse
// @Failure 503 {object} errorResponse
// @Router /api/plugins/{id}/net/audit [get]
func (h *PluginHandler) PluginNetAudit(c echo.Context) error {
	auditor, ok := h.service.(pluginNetAuditor)
	if !ok {
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "plugin net audit is not available"})
	}
	const maxPluginAuditLimit = 200 // 与 service 审计环形缓冲容量一致
	limit := 50
	if raw := strings.TrimSpace(c.QueryParam("limit")); raw != "" {
		if n, err := strconv.Atoi(raw); err == nil && n > 0 {
			limit = min(n, maxPluginAuditLimit)
		}
	}
	entries := auditor.PluginNetAudit(c.Param("id"), limit)
	if entries == nil {
		entries = []service.PluginNetAuditEntry{}
	}
	return c.JSON(http.StatusOK, pluginNetAuditResponse{Entries: entries})
}

// pluginInteropAuditor 互调审计。类型断言取，不往 PluginService 接口加方法（同 pluginNetAuditor）。
type pluginInteropAuditor interface {
	InteropAudit(callerID, targetID string, limit int) []service.InteropAuditEntry
}

type pluginInteropAuditResponse struct {
	Entries []service.InteropAuditEntry `json:"entries"`
}

// PluginInteropAudit godoc
// @Summary 某插件最近的互调审计记录
// @Description 内存里最近 200 条（新的在前）；outcome = ok | rejected | error。路径 :id 默认按调用方过滤，
// @Description caller 查询参数可覆盖路径 id，target 查询参数按目标插件收窄。只回结构化元数据，不含载荷内容。
// @Tags plugins
// @Produce json
// @Param id path string true "插件 id（默认按调用方过滤）"
// @Param caller query string false "按调用方插件 id 过滤（覆盖路径 id）"
// @Param target query string false "按目标插件 id 过滤"
// @Param limit query int false "最多几条（默认 50，最大 200）"
// @Success 200 {object} pluginInteropAuditResponse
// @Failure 503 {object} errorResponse
// @Router /api/plugins/{id}/interop/audit [get]
func (h *PluginHandler) PluginInteropAudit(c echo.Context) error {
	auditor, ok := h.service.(pluginInteropAuditor)
	if !ok {
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "plugin interop audit is not available"})
	}
	const maxPluginAuditLimit = 200 // 与 service 审计环形缓冲容量一致
	limit := 50
	if raw := strings.TrimSpace(c.QueryParam("limit")); raw != "" {
		if n, err := strconv.Atoi(raw); err == nil && n > 0 {
			limit = min(n, maxPluginAuditLimit)
		}
	}
	caller := strings.TrimSpace(c.QueryParam("caller"))
	if caller == "" {
		caller = c.Param("id")
	}
	target := strings.TrimSpace(c.QueryParam("target"))
	entries := auditor.InteropAudit(caller, target, limit)
	if entries == nil {
		entries = []service.InteropAuditEntry{}
	}
	return c.JSON(http.StatusOK, pluginInteropAuditResponse{Entries: entries})
}

// pluginNetHostsService 受控私网用户主机读写能力。类型断言取（同 PluginNet / PluginNetAudit），
// 不往 PluginService 接口加方法，免得逼所有 mock 跟着改。
type pluginNetHostsService interface {
	NetHosts(ctx context.Context, pluginID string) (service.PluginNetHostsResult, error)
	AddNetHost(ctx context.Context, pluginID, origin string) (service.PluginNetHostsResult, error)
	RemoveNetHost(ctx context.Context, pluginID, origin string) (service.PluginNetHostsResult, error)
}

// pluginNetHostsRequest 新增用户主机的请求体：{origin}。
type pluginNetHostsRequest struct {
	Origin string `json:"origin"`
}

// normalizeNetHostsResult 把空切片归一成 []，保证响应里是 [] 而不是 null。
func normalizeNetHostsResult(r service.PluginNetHostsResult) service.PluginNetHostsResult {
	if r.DeclaredHosts == nil {
		r.DeclaredHosts = []string{}
	}
	if r.UserHosts == nil {
		r.UserHosts = []string{}
	}
	return r
}

// NetHosts godoc
// @Summary 读取插件的网络放行主机（声明主机 + 用户显式主机）
// @Description declaredHosts 来自 manifest.network.hosts；userHosts 是用户在插件页显式新增的完整 origin。
// @Tags plugins
// @Produce json
// @Param id path string true "插件 id"
// @Success 200 {object} service.PluginNetHostsResult
// @Failure 404 {object} errorResponse
// @Router /api/plugins/{id}/net/hosts [get]
func (h *PluginHandler) NetHosts(c echo.Context) error {
	svc, ok := h.service.(pluginNetHostsService)
	if !ok {
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "plugin net hosts is not available"})
	}
	result, err := svc.NetHosts(c.Request().Context(), c.Param("id"))
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, normalizeNetHostsResult(result))
}

// AddNetHost godoc
// @Summary 新增一条用户显式放行主机（受控私网）
// @Description 仅 http/https 完整 origin；非 http/https、带 userinfo/通配符/路径/查询串一律 400；每插件上限 50 条（409）。
// @Tags plugins
// @Accept json
// @Produce json
// @Param id path string true "插件 id"
// @Param body body pluginNetHostsRequest true "{origin}"
// @Success 200 {object} service.PluginNetHostsResult
// @Failure 400 {object} errorResponse "origin 不合法 / 插件不存在 / 插件未声明 network 权限"
// @Failure 409 {object} errorResponse "用户主机已到上限"
// @Router /api/plugins/{id}/net/hosts [post]
func (h *PluginHandler) AddNetHost(c echo.Context) error {
	svc, ok := h.service.(pluginNetHostsService)
	if !ok {
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "plugin net hosts is not available"})
	}
	var req pluginNetHostsRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	result, err := svc.AddNetHost(c.Request().Context(), c.Param("id"), strings.TrimSpace(req.Origin))
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, normalizeNetHostsResult(result))
}

// RemoveNetHost godoc
// @Summary 删除一条用户显式放行主机（受控私网）
// @Description origin 经 URL 编码在查询串里；不存在视为幂等成功。
// @Tags plugins
// @Produce json
// @Param id path string true "插件 id"
// @Param origin query string true "要删除的完整 origin（URL 编码）"
// @Success 200 {object} service.PluginNetHostsResult
// @Failure 400 {object} errorResponse "origin 不合法"
// @Failure 404 {object} errorResponse
// @Router /api/plugins/{id}/net/hosts [delete]
func (h *PluginHandler) RemoveNetHost(c echo.Context) error {
	svc, ok := h.service.(pluginNetHostsService)
	if !ok {
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "plugin net hosts is not available"})
	}
	origin := strings.TrimSpace(c.QueryParam("origin"))
	result, err := svc.RemoveNetHost(c.Request().Context(), c.Param("id"), origin)
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, normalizeNetHostsResult(result))
}

// pluginGrantsService 授权与能力（K0 · F3）。类型断言取，不往 PluginService 接口加方法。
type pluginGrantsService interface {
	PluginGrants(ctx context.Context, pluginID string) (service.PluginGrants, error)
	SetPluginGrants(ctx context.Context, pluginID string, capabilities, hosts, replaces []string, grantedBy string) (service.PluginGrants, error)
	InvokeCapability(ctx context.Context, pluginID, key string, payload json.RawMessage) (plugin.CapabilityResult, error)
	InvokePluginCapabilityFrom(ctx context.Context, callerID, targetID, key string, payload json.RawMessage) (plugin.CapabilityResult, error)
	AreaContributions(ctx context.Context) service.PluginAreasResult
}

// ListAreas godoc
// @Summary 各插入区域（area）上由宿主渲染的插件贡献 + 插件 i18n 字典 + 能力词表
// @Description 只含已启用、且所需能力已授权的插件贡献；没有贡献就是空数组（宿主不渲染任何东西）。
// @Tags plugins
// @Produce json
// @Success 200 {object} service.PluginAreasResult
// @Failure 503 {object} errorResponse
// @Router /api/plugins/areas [get]
func (h *PluginHandler) ListAreas(c echo.Context) error {
	svc, ok := h.service.(pluginGrantsService)
	if !ok {
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "plugin areas are not available"})
	}
	res := svc.AreaContributions(c.Request().Context())
	if res.Areas == nil {
		res.Areas = []plugin.AreaContribution{}
	}
	return c.JSON(http.StatusOK, res)
}

// pluginLoginActionsService 登录动作发现（收藏页来源登录入口）。类型断言取，不往 PluginService 接口加方法。
type pluginLoginActionsService interface {
	LoginActions(ctx context.Context) []service.LoginAction
}

// pluginLoginActionsResponse 收藏页/来源管理发现插件扫码登录动作的下发形状。
type pluginLoginActionsResponse struct {
	LoginActions []service.LoginAction `json:"loginActions"`
}

// ListLoginActions godoc
// @Summary 已启用且已授权插件提供的扫码登录动作（收藏页来源登录入口发现用）
// @Description 只含 `result=qr` 且声明了 `loginSite` 的动作；停用、未授权、未声明站点的动作不下发。宿主零站点硬编码，站点名原样来自插件声明。
// @Tags plugins
// @Produce json
// @Success 200 {object} pluginLoginActionsResponse
// @Failure 503 {object} errorResponse
// @Router /api/plugins/login-actions [get]
func (h *PluginHandler) ListLoginActions(c echo.Context) error {
	svc, ok := h.service.(pluginLoginActionsService)
	if !ok {
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "plugin login actions are not available"})
	}
	actions := svc.LoginActions(c.Request().Context())
	if actions == nil {
		actions = []service.LoginAction{}
	}
	return c.JSON(http.StatusOK, pluginLoginActionsResponse{LoginActions: actions})
}

// pluginOriginalSiteMatchService 原文站点接管发现（查看原文入口）。类型断言取，不往 PluginService 接口加方法。
type pluginOriginalSiteMatchService interface {
	OriginalSiteMatch(ctx context.Context, rawURL string) (string, bool)
}

// pluginOriginalSiteMatchResponse 前端判断 iframe 走同源代理还是直接嵌原 URL 的下发形状。
type pluginOriginalSiteMatchResponse struct {
	Matched  bool   `json:"matched"`
	PluginID string `json:"pluginId,omitempty"`
}

// ListOriginalSiteMatch godoc
// @Summary 原文站点是否由已启用插件接管（查看原文入口发现用）
// @Description 按已启用插件声明的 OriginalSiteRenderer 依次询问，首个命中的插件接管；宿主零域名硬编码。空/非法 URL、无命中、插件调用异常一律 matched=false，不报错。命中后前端 iframe 走同源 /api/entries/:id/original-site，未命中回退直接嵌原 URL。
// @Tags plugins
// @Produce json
// @Param url query string true "条目原文 URL（需 URL 编码）"
// @Success 200 {object} pluginOriginalSiteMatchResponse
// @Failure 503 {object} errorResponse
// @Router /api/plugins/original-site [get]
func (h *PluginHandler) ListOriginalSiteMatch(c echo.Context) error {
	svc, ok := h.service.(pluginOriginalSiteMatchService)
	if !ok {
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "plugin original site match is not available"})
	}
	pluginID, matched := svc.OriginalSiteMatch(c.Request().Context(), c.QueryParam("url"))
	resp := pluginOriginalSiteMatchResponse{Matched: matched}
	if matched {
		resp.PluginID = pluginID
	}
	return c.JSON(http.StatusOK, resp)
}

// GetPluginGrants godoc
// @Summary 一个插件的「声明 vs 已授权」对照
// @Tags plugins
// @Produce json
// @Param id path string true "插件 id"
// @Success 200 {object} service.PluginGrants
// @Failure 404 {object} errorResponse
// @Failure 503 {object} errorResponse
// @Router /api/plugins/{id}/grants [get]
func (h *PluginHandler) GetPluginGrants(c echo.Context) error {
	svc, ok := h.service.(pluginGrantsService)
	if !ok {
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "plugin grants are not available"})
	}
	grants, err := svc.PluginGrants(c.Request().Context(), c.Param("id"))
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, grants)
}

type putPluginGrantsRequest struct {
	Capabilities []string `json:"capabilities"`
	Hosts        []string `json:"hosts"`
	Replaces     []string `json:"replaces"`
}

// PutPluginGrants godoc
// @Summary 写一个插件的逐条授权（能力词 + 出网域名 + 替换设施）
// @Description 只能授予 manifest 声明过的项（含 replaces 声明的核心设施）：越出声明 / 内置插件逐条授权一律 400。
// @Tags plugins
// @Accept json
// @Produce json
// @Param id path string true "插件 id"
// @Param body body putPluginGrantsRequest true "要授权的能力词与域名"
// @Success 200 {object} service.PluginGrants
// @Failure 400 {object} errorResponse "越出 manifest 声明 / 内置插件"
// @Failure 404 {object} errorResponse
// @Failure 503 {object} errorResponse
// @Router /api/plugins/{id}/grants [put]
func (h *PluginHandler) PutPluginGrants(c echo.Context) error {
	svc, ok := h.service.(pluginGrantsService)
	if !ok {
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "plugin grants are not available"})
	}
	var req putPluginGrantsRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
	}
	// 单用户本机应用：授权人固定记 "user"（区别于升级播种的 source=migration）。
	grants, err := svc.SetPluginGrants(c.Request().Context(), c.Param("id"), req.Capabilities, req.Hosts, req.Replaces, "user")
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, grants)
}

// InvokePluginCapability godoc
// @Summary 按能力 key 派发（K0 · F3 能力注册表）
// @Description key 按宿主设施命名（entry.process / render.decorate / theme.write …）。没注册 404，未授权 403。
// @Tags plugins
// @Accept json
// @Produce json
// @Param id path string true "插件 id"
// @Param key path string true "能力 key"
// @Param body body string false "能力载荷（JSON，形状由能力契约定）"
// @Success 200 {object} plugin.CapabilityResult
// @Failure 400 {object} errorResponse
// @Failure 403 {object} errorResponse "未授权"
// @Failure 404 {object} errorResponse "插件 / 能力不存在"
// @Failure 409 {object} errorResponse "插件已停用"
// @Failure 503 {object} errorResponse
// @Router /api/plugins/{id}/capabilities/{key} [post]
func (h *PluginHandler) InvokePluginCapability(c echo.Context) error {
	svc, ok := h.service.(pluginGrantsService)
	if !ok {
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "plugin capabilities are not available"})
	}
	var payload json.RawMessage
	if c.Request().Body != nil {
		body, err := io.ReadAll(http.MaxBytesReader(c.Response(), c.Request().Body, pluginNetMaxRequestBytes))
		if err != nil {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
		}
		if len(strings.TrimSpace(string(body))) > 0 {
			payload = json.RawMessage(body)
		}
	}
	result, err := svc.InvokeCapability(c.Request().Context(), c.Param("id"), c.Param("key"), payload)
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, result)
}

// pluginInvokeInteropRequest 插件间互调请求：caller（路径 id）调 target 的能力 key。
type pluginInvokeInteropRequest struct {
	Target  string               `json:"target"`
	Key     string               `json:"key"`
	Payload json.RawMessage      `json:"payload,omitempty"`
	Chain   *plugin.InteropChain `json:"chain,omitempty"`
}

// InvokePluginInterop godoc
// @Summary 跨插件调用（插件 A 调插件 B 的能力）
// @Description 调用方须声明 plugin.invoke；目标启用 / 声明 / 授权 / 命名空间门禁、深度与成环守卫、超时由宿主 service 统一校验。
// @Tags plugins
// @Accept json
// @Produce json
// @Param id path string true "调用方插件 id"
// @Param body body pluginInvokeInteropRequest true "目标插件 id、能力 key、载荷"
// @Success 200 {object} plugin.CapabilityResult
// @Failure 400 {object} errorResponse
// @Failure 403 {object} errorResponse "调用方未授权 / 目标未授权"
// @Failure 404 {object} errorResponse "插件 / 能力不存在"
// @Failure 409 {object} errorResponse "停用 / 成环 / 深度超限"
// @Failure 502 {object} errorResponse "目标不可达 / 超时"
// @Router /api/plugins/{id}/host/invoke [post]
func (h *PluginHandler) InvokePluginInterop(c echo.Context) error {
	svc, ok := h.service.(pluginGrantsService)
	if !ok {
		return c.JSON(http.StatusServiceUnavailable, errorResponse{Error: "plugin interop is not available"})
	}
	var req pluginInvokeInteropRequest
	if c.Request().Body != nil {
		body, err := io.ReadAll(http.MaxBytesReader(c.Response(), c.Request().Body, pluginNetMaxRequestBytes))
		if err != nil {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
		}
		if len(strings.TrimSpace(string(body))) > 0 {
			if err := json.Unmarshal(body, &req); err != nil {
				return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid request"})
			}
		}
	}
	req.Target = strings.TrimSpace(req.Target)
	req.Key = strings.TrimSpace(req.Key)
	if req.Target == "" || req.Key == "" {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "target and key are required"})
	}
	ctx := c.Request().Context()
	if req.Chain != nil {
		// 校验上游链防伪造（深度 / 插件 id 字符集 / 条数上限），通过后重建进 ctx 继续累积调用链。
		rebuilt, err := service.InteropChainContext(ctx, *req.Chain)
		if err != nil {
			return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid interop chain: " + err.Error()})
		}
		ctx = rebuilt
	}
	result, err := svc.InvokePluginCapabilityFrom(ctx, c.Param("id"), req.Target, req.Key, req.Payload)
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, result)
}

// entryDecorationsResponse 一条条目的正文装饰。空时是 []（不是 null）—— 阅读器直接遍历，不必判空。
type entryDecorationsResponse struct {
	Decorations []plugin.Decoration `json:"decorations"`
}

// ListEntryDecorations godoc
// @Summary 一条条目的正文装饰（各启用插件声明的段落样式区间）
// @Description 区间偏移以「正文纯文本」为基准（rune 计数，HTML 已由宿主剥掉）；单个插件 300ms 超时，
// @Description 出错/超时/越界一律跳过，返回的永远只是能画的那些。
// @Tags entries
// @Produce json
// @Param id path int true "Entry ID"
// @Success 200 {object} entryDecorationsResponse
// @Failure 400 {object} errorResponse
// @Router /api/entries/{id}/decorations [get]
func (h *PluginHandler) ListEntryDecorations(c echo.Context) error {
	id, err := parseIDParam(c, "id")
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid id"})
	}
	items, err := h.service.Decorations(c.Request().Context(), id)
	if err != nil {
		logger.Error("entry decorations failed", "module", "handler", "action", "decorate", "resource", "entry", "result", "failed", "entry_id", id, "error", err)
		return writeServiceError(c, err)
	}
	if items == nil {
		items = []plugin.Decoration{}
	}
	return c.JSON(http.StatusOK, entryDecorationsResponse{Decorations: items})
}

// entryCardDecorationsResponse 批量条目卡片装饰：键是条目 id 的十进制字符串，没列出的条目 = 不装饰。
type entryCardDecorationsResponse struct {
	Decorations map[string]plugin.EntryCardDecoration `json:"decorations"`
}

// ListEntryCardDecorations godoc
// @Summary 批量条目卡片装饰（整卡模糊等）
// @Description 按 ids 批量询问各启用且已授权的 entry.card.decorate 插件；单个插件 2s 超时，
// @Description 出错/超时/报文坏/未知 kind 一律跳过，返回的永远只是能画的那些。空 ids 返回空集合。
// @Tags entries
// @Produce json
// @Param ids query string true "逗号分隔的条目 id（≤200，超出由宿主截断）"
// @Success 200 {object} entryCardDecorationsResponse
// @Failure 400 {object} errorResponse
// @Router /api/entries/card-decorations [get]
func (h *PluginHandler) ListEntryCardDecorations(c echo.Context) error {
	raw := strings.TrimSpace(c.QueryParam("ids"))
	ids, err := parseEntryCardIDList(raw)
	if err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid ids"})
	}
	if len(ids) == 0 {
		return c.JSON(http.StatusOK, entryCardDecorationsResponse{Decorations: map[string]plugin.EntryCardDecoration{}})
	}

	dec, err := h.service.EntryCardDecorations(c.Request().Context(), ids)
	if err != nil {
		logger.Error("entry card decorations failed", "module", "handler", "action", "entry_card_decorate", "resource", "entry", "result", "failed", "error", err)
		return writeServiceError(c, err)
	}
	out := make(map[string]plugin.EntryCardDecoration, len(dec))
	for id, decoration := range dec {
		out[strconv.FormatInt(id, 10)] = decoration
	}
	return c.JSON(http.StatusOK, entryCardDecorationsResponse{Decorations: out})
}

// parseEntryCardIDList 解析逗号分隔的条目 id；空白段跳过，非法段（非数字 / ≤0）直接报错。
func parseEntryCardIDList(raw string) ([]int64, error) {
	if raw == "" {
		return nil, nil
	}
	ids := make([]int64, 0)
	for _, part := range strings.Split(raw, ",") {
		part = strings.TrimSpace(part)
		if part == "" {
			continue
		}
		id, err := strconv.ParseInt(part, 10, 64)
		if err != nil || id <= 0 {
			return nil, errors.New("invalid entry id: " + part)
		}
		ids = append(ids, id)
	}
	return ids, nil
}

// uiIndexFile 目录访问的默认文件（访问 /ui/ 或 /ui 时补上）。
const uiIndexFile = "index.html"

// uiPluginUISCSSFileName 沙箱基础样式表 plugin-ui.css（契约 v2 §6.4）。与 bridge.js 同一口径：
// 无论内置还是外部插件，都发 SDK 内嵌那份，插件自带的同名文件不生效。
const uiPluginUISCSSFileName = "plugin-ui.css"

// GetUIAssets godoc
// @Summary 插件自带的界面资源（沙箱 iframe 用；内置插件读 embed.FS、外部插件代理到 socket）
// @Description 只认 GET。插件不存在 404、停用 409、没声明 ui:custom 403、路径含 `..` 或绝对路径 400。
// @Description 响应固定带 CSP（connect-src 'none'）、X-Content-Type-Options: nosniff、Cache-Control: no-store。
// @Tags plugins
// @Produce application/octet-stream
// @Param id path string true "插件 id"
// @Param path path string false "资源相对路径（缺省 = index.html）"
// @Success 200 {file} file
// @Failure 400 {object} errorResponse
// @Failure 403 {object} errorResponse "插件没有声明 ui:custom"
// @Failure 404 {object} errorResponse
// @Failure 409 {object} errorResponse "插件已停用"
// @Failure 502 {object} errorResponse "外部插件取资源失败"
// @Router /api/plugins/{id}/ui/{path} [get]
func (h *PluginHandler) GetUIAssets(c echo.Context) error {
	subpath := c.Param("*")
	if !validUIAssetPath(subpath) {
		logger.Warn("plugin ui asset path rejected",
			"module", "handler", "action", "ui", "resource", "plugin", "result", "rejected",
			"plugin_id", c.Param("id"), "path", subpath)
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "invalid ui asset path"})
	}
	// 目录访问（/ui 或 /ui/）补 index.html：前端 iframe 的 src 就写成这个形态。
	isDir := subpath == "" || strings.HasSuffix(subpath, "/")
	assetPath := subpath
	if isDir {
		assetPath = subpath + uiIndexFile
	}

	assets, err := h.service.UIAssets(c.Request().Context(), c.Param("id"))
	if err != nil {
		logger.Error("plugin ui assets failed", "module", "handler", "action", "ui", "resource", "plugin",
			"result", "failed", "id", c.Param("id"), "path", assetPath, "error", err)
		switch {
		case errors.Is(err, service.ErrPluginUIUndeclared):
			// 文案要点名缺什么：插件作者看日志 / 用户看报错都该知道去 Meta.Permissions 里补一条
			return c.JSON(http.StatusForbidden, errorResponse{
				Error: "插件没有声明 ui:custom 权限，禁止加载自带界面",
			})
		case errors.Is(err, service.ErrPluginUIUnavailable):
			return c.JSON(http.StatusNotFound, errorResponse{Error: "插件没有提供界面资源"})
		default:
			return writeServiceError(c, err)
		}
	}

	if assets.Files != nil {
		setUIAssetHeaders(c)
		// bridge.js / plugin-ui.css 特判：内置插件用 FileServer 直读插件 embed.FS，不会走 SDK 的 uiAsset 特判，
		// 插件页的 <script src="./bridge.js"> 会 404。这里直出 SDK 内嵌的那份（与外部插件口径一致：
		// bridge.js / plugin-ui.css 永远发 SDK 的，插件目录里放同名文件也不生效）。CSP / nosniff / no-store
		// 已由 setUIAssetHeaders 设好。
		if body, ok := sdk.PluginUI(assetPath); ok {
			c.Response().Header().Set(echo.HeaderContentType, uiAssetContentType(assetPath))
			if _, err := c.Response().Write(body); err != nil {
				return err
			}
			return nil
		}
		serveUIAssetFile(c, assetPath, assets.Files)
		return nil
	}

	// 外部插件：bridge.js / plugin-ui.css 同样由宿主直出 SDK 那份 —— 外部插件进程跑的是它自己
	// go.mod pin 的 SDK 版本，若转发给插件，协议会随插件发布时间漂；宿主只做代理时这条铁律失效，
	// 所以这里先查 SDK 内嵌资源，命中就不转发（插件自己放的同名文件也不生效）。
	if body, ok := sdk.PluginUI(assetPath); ok {
		setUIAssetHeaders(c)
		c.Response().Header().Set(echo.HeaderContentType, uiAssetContentType(assetPath))
		if _, err := c.Response().Write(body); err != nil {
			return err
		}
		return nil
	}

	// 外部插件：宿主转发一次（service 已带 5s 超时）
	file, err := assets.Proxy(c.Request().Context(), assetPath)
	if err != nil {
		if errors.Is(err, plugin.ErrUIAssetNotFound) {
			return c.JSON(http.StatusNotFound, errorResponse{Error: "ui asset not found"})
		}
		logger.Error("plugin ui asset proxy failed", "module", "handler", "action", "ui", "resource", "plugin",
			"result", "failed", "id", c.Param("id"), "path", assetPath, "error", err)
		return c.JSON(http.StatusBadGateway, errorResponse{Error: err.Error()})
	}
	setUIAssetHeaders(c)
	if file.ContentType != "" {
		c.Response().Header().Set(echo.HeaderContentType, file.ContentType)
	}
	if _, err := c.Response().Write(file.Body); err != nil {
		return err
	}
	return nil
}

// setUIAssetHeaders 沙箱界面的三条固定响应头。
// no-store 是硬要求：插件更新后不能还让浏览器拿旧页（iframe 缓存的旧脚本会对着新契约发消息）。
func setUIAssetHeaders(c echo.Context) {
	header := c.Response().Header()
	header.Set("Content-Security-Policy", plugin.UISandboxCSP)
	header.Set("X-Content-Type-Options", "nosniff")
	header.Set("Cache-Control", "no-store")
}

// uiAssetContentType 沙箱 SDK 直出资源的 Content-Type：只认 bridge.js / plugin-ui.css 两种。
func uiAssetContentType(assetPath string) string {
	if assetPath == uiPluginUISCSSFileName {
		return "text/css; charset=utf-8"
	}
	return "text/javascript; charset=utf-8"
}

// serveUIAssetFile 用 FileServer 服务一份内置插件资源。
// FileServer 只认 URL.Path（echo 的 `*` 参数不是它要的形态），所以复制一份请求换掉路径。
//
// 另一个坑：net/http 的 serveFile 见到以 index.html 结尾的路径会 301 到 "./"（它的规矩），
// 而插件视图入口偏偏就写成 index.html ⇒ 这里把 index.html 折成目录根，让 FileServer 自己挑 index，
// 免得客户端（iframe）多跳一次、也免得相对路径在 301 之后按新目录解析。
// 路径到这一步已经过 validUIAssetPath + 解码，不再二次清洗。
func serveUIAssetFile(c echo.Context, assetPath string, files fs.FS) {
	// URL.Path 是**解码后**的形态（FileServer 按它找文件），所以这里先解一次（已校验过，安全）。
	if decoded, err := url.PathUnescape(assetPath); err == nil {
		assetPath = decoded
	}
	path := assetPath
	if path == uiIndexFile {
		path = ""
	} else if strings.HasSuffix(path, "/"+uiIndexFile) {
		path = strings.TrimSuffix(path, "/"+uiIndexFile)
	}
	req := new(http.Request)
	*req = *c.Request()
	urlCopy := *c.Request().URL
	req.URL = &urlCopy
	req.URL.Path = "/" + path
	req.URL.RawPath = ""
	http.FileServer(http.FS(files)).ServeHTTP(c.Response(), req)
}

// validUIAssetPath 路径防护：自己先查一道，不把「穿越」指望给 FileServer / embedding 的洁癖。
//   - 空串 = 目录根（后面补 index.html），放行；
//   - 含 ".."（不管是不是整段）一律拒 —— 宁可误杀 a..b.js 这种怪名，也不给穿越留口子；
//   - 以 "/" 开头 = 绝对路径 / 双斜杠（echo 的 `*` 不带前导斜杠），拒；
//   - 反斜杠（Windows 分隔符）与 NUL 字节，拒；
//   - 编码写法（%2e%2e）在 echo 这边以 RawPath 形态递过来（Param("*") 不解码），所以解码后再查一遍，
//     否则 "%2e%2e/secret" 会绕过检查一路走到 FileServer。
func validUIAssetPath(subpath string) bool {
	if subpath == "" {
		return true
	}
	if strings.HasPrefix(subpath, "/") {
		return false
	}
	if strings.ContainsAny(subpath, "\\\x00") {
		return false
	}
	decoded, err := url.PathUnescape(subpath)
	if err != nil {
		return false
	}
	if strings.Contains(decoded, "..") || strings.HasPrefix(decoded, "/") {
		return false
	}
	return !strings.ContainsAny(decoded, "\\\x00")
}

// pluginMarket 只由真实现（pluginService）提供：浏览 / 搜索 / 安装市场插件。
type pluginMarket interface {
	Market(ctx context.Context) ([]service.MarketItem, error)
	SearchMarket(ctx context.Context, query string) ([]service.MarketItem, error)
	InstallFromMarket(ctx context.Context, id, version string) ([]plugin.CatalogItem, error)
	InstallFromMarketSource(ctx context.Context, id, version, source string) ([]plugin.CatalogItem, error)
}

type pluginMarketResponse struct {
	Plugins []service.MarketItem `json:"plugins"`
}

// pluginReadme 只由真实现提供：按插件 README 地址按需拉取并转 HTML。
type pluginReadme interface {
	FetchPluginReadme(ctx context.Context, rawURL string) (string, error)
}

// pluginBundleManager 只由真实现提供：插件包链接导入 / 已安装记录（测试或精简部署可缺省）。
type pluginBundleManager interface {
	ImportBundle(ctx context.Context, rawURL string) (service.MarketItem, error)
	RemoveImportedBundle(ctx context.Context, rawURL string) error
	AddInstalledBundle(ctx context.Context, id string) (service.MarketItem, error)
	RemoveInstalledBundle(ctx context.Context, id string, uninstallMembers bool) (service.BundleRemoveResult, error)
}

type pluginBundleImportRequest struct {
	URL string `json:"url"`
}

type pluginBundleResponse struct {
	Bundle service.MarketItem `json:"bundle"`
}

type pluginBundleInstalledRequest struct {
	ID string `json:"id"`
}

type pluginBundleRemoveResponse struct {
	Plugins []pluginCatalogItem           `json:"plugins"`
	Failed  []service.BundleMemberFailure `json:"failed,omitempty"`
}

// ImportBundle godoc
// @Summary 导入一个插件包链接
// @Description 拉取并校验插件包 JSON（GitHub blob 链接自动转 raw），成功后记住该链接；之后 GET /api/plugins/market 会以 imported 条目返回。
// @Description 服务端对链接做 SSRF 守卫。插件包只含插件 id 清单，不含下载地址/权限/凭证。
// @Tags plugins
// @Accept json
// @Produce json
// @Param body body pluginBundleImportRequest true "插件包链接"
// @Success 200 {object} pluginBundleResponse
// @Failure 400 {object} errorResponse "链接或插件包格式不合法"
// @Failure 502 {object} errorResponse "拉取失败"
// @Router /api/plugins/market/bundles/import [post]
func (h *PluginHandler) ImportBundle(c echo.Context) error {
	m, ok := h.service.(pluginBundleManager)
	if !ok {
		return c.JSON(http.StatusNotImplemented, errorResponse{Error: "当前部署不支持导入插件包"})
	}
	var req pluginBundleImportRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "请求格式不正确"})
	}
	if strings.TrimSpace(req.URL) == "" {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "缺少插件包链接"})
	}
	item, err := m.ImportBundle(c.Request().Context(), req.URL)
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, pluginBundleResponse{Bundle: item})
}

// RemoveImportedBundle godoc
// @Summary 移除导入的插件包（?url=）
// @Description 只删除记住的导入链接与发现列表里的导入卡片，不动任何已安装插件。
// @Tags plugins
// @Param url query string true "导入时使用的插件包链接"
// @Success 204 "已移除"
// @Failure 400 {object} errorResponse "缺少或不合法的链接"
// @Router /api/plugins/market/bundles/imported [delete]
func (h *PluginHandler) RemoveImportedBundle(c echo.Context) error {
	m, ok := h.service.(pluginBundleManager)
	if !ok {
		return c.JSON(http.StatusNotImplemented, errorResponse{Error: "当前部署不支持导入插件包"})
	}
	rawURL := strings.TrimSpace(c.QueryParam("url"))
	if rawURL == "" {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "缺少插件包链接"})
	}
	if err := m.RemoveImportedBundle(c.Request().Context(), rawURL); err != nil {
		return writeServiceError(c, err)
	}
	return c.NoContent(http.StatusNoContent)
}

// AddInstalledBundle godoc
// @Summary 把插件包加入「已安装」（只写本地安装记录，不安装插件）
// @Description 记录当前来源与成员清单快照；来源失效/移除后仍可在发现与已安装页查看管理。
// @Tags plugins
// @Accept json
// @Produce json
// @Param body body pluginBundleInstalledRequest true "插件包 id"
// @Success 200 {object} pluginBundleResponse
// @Failure 400 {object} errorResponse "参数或插件包内容不合法"
// @Failure 404 {object} errorResponse "找不到这个插件包"
// @Router /api/plugins/market/bundles/installed [post]
func (h *PluginHandler) AddInstalledBundle(c echo.Context) error {
	m, ok := h.service.(pluginBundleManager)
	if !ok {
		return c.JSON(http.StatusNotImplemented, errorResponse{Error: "当前部署不支持安装插件包"})
	}
	var req pluginBundleInstalledRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "请求格式不正确"})
	}
	if strings.TrimSpace(req.ID) == "" {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "缺少插件包 id"})
	}
	item, err := m.AddInstalledBundle(c.Request().Context(), req.ID)
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, pluginBundleResponse{Bundle: item})
}

// RemoveInstalledBundle godoc
// @Summary 移除已安装插件包记录（?id=&uninstallMembers=）
// @Description 默认只移除本地安装记录、保留已装插件；uninstallMembers=true 时一并逐个卸载包内已装插件成员（单个失败不阻断）。
// @Tags plugins
// @Param id query string true "插件包 id"
// @Param uninstallMembers query string false "是否同时卸载包内已装插件（true/false）"
// @Success 200 {object} pluginBundleRemoveResponse
// @Failure 400 {object} errorResponse "缺少插件包 id"
// @Failure 404 {object} errorResponse "没有这个插件包的安装记录"
// @Router /api/plugins/market/bundles/installed [delete]
func (h *PluginHandler) RemoveInstalledBundle(c echo.Context) error {
	m, ok := h.service.(pluginBundleManager)
	if !ok {
		return c.JSON(http.StatusNotImplemented, errorResponse{Error: "当前部署不支持卸载插件包"})
	}
	id := strings.TrimSpace(c.QueryParam("id"))
	if id == "" {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "缺少插件包 id"})
	}
	uninstallMembers := strings.EqualFold(strings.TrimSpace(c.QueryParam("uninstallMembers")), "true") ||
		strings.TrimSpace(c.QueryParam("uninstallMembers")) == "1"
	result, err := m.RemoveInstalledBundle(c.Request().Context(), id, uninstallMembers)
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, pluginBundleRemoveResponse{Plugins: toCatalogItems(result.Plugins), Failed: result.Failed})
}

type pluginReadmeResponse struct {
	HTML string `json:"html"`
}

// Market godoc
// @Summary 插件市场清单（官方 + 社区插件仓，带本机安装 / 更新状态）
// @Description 清单来自官方 registry（可用 KRSS_PLUGIN_MARKET_URL 换源）+ GitHub topic krss-plugin 社区仓的 registry.json（tier=community，最佳努力合并）；reviewed 由宿主按官方 reviewed.json 清单比对。
// @Description installed / installedVersion / updateAvailable 按本机插件目录现算；更新判定按语义版本比大小，不会把「源里更旧」也算成可更新。
// @Tags plugins
// @Produce json
// @Success 200 {object} pluginMarketResponse
// @Failure 502 {object} errorResponse "市场不可用"
// @Router /api/plugins/market [get]
func (h *PluginHandler) Market(c echo.Context) error {
	m, ok := h.service.(pluginMarket)
	if !ok {
		return c.JSON(http.StatusNotImplemented, errorResponse{Error: "当前部署不支持插件市场"})
	}
	items, err := m.Market(c.Request().Context())
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, pluginMarketResponse{Plugins: items})
}

// SearchMarket godoc
// @Summary 按关键字过滤插件市场（?q=）
// @Description 在市场清单（官方 / 配置源 + GitHub topic 社区仓）里按 id / 名称 / 描述过滤。
// @Tags plugins
// @Produce json
// @Param q query string false "关键字（留空 = 全部）"
// @Success 200 {object} pluginMarketResponse
// @Failure 502 {object} errorResponse "市场不可用"
// @Router /api/plugins/market/search [get]
func (h *PluginHandler) SearchMarket(c echo.Context) error {
	m, ok := h.service.(pluginMarket)
	if !ok {
		return c.JSON(http.StatusNotImplemented, errorResponse{Error: "当前部署不支持插件市场"})
	}
	items, err := m.SearchMarket(c.Request().Context(), c.QueryParam("q"))
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, pluginMarketResponse{Plugins: items})
}

// MarketReadme godoc
// @Summary 按需拉取插件自身的 README（?url=raw.githubusercontent.com 上的地址）
// @Description 详情弹窗用：清单里只放 readmeUrl，点开时现拉。只允许 raw.githubusercontent.com，按 URL 缓存 10 分钟。
// @Tags plugins
// @Produce json
// @Param url query string true "README 原始地址（https://raw.githubusercontent.com/...）"
// @Success 200 {object} pluginReadmeResponse
// @Failure 502 {object} errorResponse "读取失败"
// @Router /api/plugins/market/readme [get]
func (h *PluginHandler) MarketReadme(c echo.Context) error {
	m, ok := h.service.(pluginReadme)
	if !ok {
		return c.JSON(http.StatusNotImplemented, errorResponse{Error: "当前部署不支持读取插件说明"})
	}
	html, err := m.FetchPluginReadme(c.Request().Context(), c.QueryParam("url"))
	if err != nil {
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusOK, pluginReadmeResponse{HTML: html})
}

type pluginMarketInstallRequest struct {
	ID      string `json:"id"`
	Version string `json:"version"`
	// Source 可选：来源 registry 基地址；非空时只从该源定位 id，tier 按官方源匹配实时判定。
	// 留空保持旧行为：在市场清单里按 id 查找。
	Source string `json:"source,omitempty"`
}

// InstallFromMarket godoc
// @Summary 从插件市场安装或更新一个插件
// @Description 服务端按本机平台下载、校验 sha256（官方包必须带校验值）后落盘；非官方（community / local）来源不要求官方公钥签名，但仍校验 sha256。更新时先归档旧目录、失败回滚，插件数据与设置保留。
// @Description 包内 manifest.id 必须与索引 id 一致，否则拒绝并清理；可选 source 指定来源 registry 地址，跨仓库成员安装带其解析出的来源。
// @Tags plugins
// @Accept json
// @Produce json
// @Param body body pluginMarketInstallRequest true "插件 id、版本（version 留空 = 最新）与可选来源 source"
// @Success 201 {object} pluginCatalogResponse
// @Failure 400 {object} errorResponse "参数不合法 / 本机无该平台包"
// @Failure 404 {object} errorResponse "市场里没有这个插件或版本"
// @Failure 502 {object} errorResponse "下载失败 / 校验不通过"
// @Router /api/plugins/market/install [post]
func (h *PluginHandler) InstallFromMarket(c echo.Context) error {
	m, ok := h.service.(pluginMarket)
	if !ok {
		return c.JSON(http.StatusNotImplemented, errorResponse{Error: "当前部署不支持插件市场"})
	}
	var req pluginMarketInstallRequest
	if err := c.Bind(&req); err != nil {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "请求体不合法"})
	}
	if strings.TrimSpace(req.ID) == "" {
		return c.JSON(http.StatusBadRequest, errorResponse{Error: "缺少插件 id"})
	}
	items, err := m.InstallFromMarketSource(c.Request().Context(), req.ID, req.Version, req.Source)
	if err != nil {
		logger.Error("plugin market install failed", "module", "handler", "action", "install", "resource", "plugin", "result", "failed", "id", req.ID, "error", err)
		return writeServiceError(c, err)
	}
	return c.JSON(http.StatusCreated, h.catalogResponse(items))
}
