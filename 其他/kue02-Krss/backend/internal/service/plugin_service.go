//go:generate mockgen -source=$GOFILE -destination=mock/$GOFILE -package=mock
package service

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"os"
	"slices"
	"strconv"
	"strings"
	"sync"

	"github.com/kue02/krss/sdk/model"
	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/repository"
	"krss/backend/pkg/logger"
	"krss/backend/pkg/network"
)

// PluginMaskedValue 出接口的掩码（凭据不进前端、不进日志；照 MCP 的 ••••••••）。
const PluginMaskedValue = "••••••••"

// IsMaskedPluginValue 前端回传的是不是「没改过的掩码值」——是就保持原值。
func IsMaskedPluginValue(value string) bool { return value == PluginMaskedValue }

// PluginSettingsResult 一个插件的设置值（secret 字段掩码）。
type PluginSettingsResult struct {
	Values map[string]string `json:"values"`
}

type PluginService interface {
	// Catalog 全部插件清单（含能力）。顺带做两件事：
	//   ① ensureBuiltin —— 表里没有的内置插件补进行（bark/rsshub 默认开 ⇒ 行为零变化；demo 默认关）
	//   ② ensureExternal —— 扫 $KRSS_DATA_DIR/plugins/，新发现的外部插件读 manifest、落库、拉起（55-7b）
	// 所以「清单接口」本身就是安装/卸载的发现通道：设置页每次打开都会过一次。
	Catalog(ctx context.Context) ([]plugin.CatalogItem, error)
	// SetEnabled 改启停：内存注册表即时生效 + 落库。
	SetEnabled(ctx context.Context, id string, enabled bool) ([]plugin.CatalogItem, error)
	// Uninstall 卸载一个**外部**插件：彻底删除插件目录（停进程 + 删目录，连同该 id 历史遗留的
	// .removed-* 归档一起清掉，不保留任何归档）→ 清 plugin_data → 清 plugin.<id>.* 设置 →
	// 删 plugins 行 → 返回最新清单。
	// 内置插件不可卸载（ErrPluginBuiltinCannotUninstall）；不存在 = ErrPluginNotFound。
	Uninstall(ctx context.Context, id string) ([]plugin.CatalogItem, error)
	// GetSettings 读插件设置（secret 掩码）。
	GetSettings(ctx context.Context, id string) (PluginSettingsResult, error)
	// PluginSetting 读单个插件设置键的裸值（不做掩码、不做前缀补全）：
	// 内置插件读 settings 表 `plugin.<id>.<key>`；外部插件直接读磁盘 settings.json。
	// 停用插件也能读。不存在 / 坏 JSON / 键缺失 ⇒ ("", false)。
	PluginSetting(ctx context.Context, pluginID, key string) (string, bool)
	// PutSettings 写插件设置；值为掩码 = 不改这一项。
	PutSettings(ctx context.Context, id string, values map[string]string) (PluginSettingsResult, error)
	// TestAction 让动作自己发一条测试（Bark「发送测试推送」）。
	TestAction(ctx context.Context, id, actionID string) error
	// Contributions 全部已启用插件贡献的界面项（按 surface 分组、已清洗去重；没有就是空 map）。
	// 只读内存注册表 —— 不带 ensureBuiltin/ensureExternal（启停位由 Catalog 那条链装载过）。
	Contributions(ctx context.Context) map[plugin.Surface][]plugin.Contribution
	// Decorations 聚合所有启用插件的正文装饰（56-21）：单个插件 300ms 超时，出错/超时只跳过并 warn，
	// 绝不阻塞阅读；条目查不到或没挂条目读端回空数组（不是错误）。
	Decorations(ctx context.Context, entryID int64) ([]plugin.Decoration, error)
	// EntryCardDecorations 批量聚合各卡片装饰插件返回的条目装饰决定（entry.card.decorate）。
	EntryCardDecorations(ctx context.Context, entryIDs []int64) (map[int64]plugin.EntryCardDecoration, error)
	// UIAssets 一个插件自带界面资源的入口（56-24）：内置插件给 embed.FS、外部插件给 socket 代理。
	// 插件不存在 / 停用 / 没声明 ui:custom 分别回 ErrPluginNotFound / ErrPluginDisabled / ErrPluginUIUndeclared。
	UIAssets(ctx context.Context, pluginID string) (PluginUIAssets, error)
	// Views 全部已启用插件注册的视图（56-27）：视图切换器一份数据。
	// 清洗（custom 要 ui:custom、kind 兜底、同插件去重）、按 plugin id 排序、注入 plugin 都在注册表那层。
	Views(ctx context.Context) []plugin.View
	// Invoke 界面直调一个插件动作（56-5）：校验 surface 声明与 selection，再按插件声明的权限裁剪上下文。
	Invoke(ctx context.Context, pluginID, actionID string, req plugin.InvokeRequest) (plugin.InvokeResult, error)
	// 插件专属数据（56-19 / P4-1）—— 只能碰自己的 collection；停用的插件读写一律拒。
	// 值是不透明字符串（插件自己的 JSON），本体不解析。entryID = 0 为插件级作用域，
	// 非 0 为条目级作用域，条目之间互相隔离。
	//   GetData 不存在 = ErrNotFound（404）；DeleteData 键不在 = ErrNotFound。
	//   ListData 的 limit 缺省 200、上限 1000（超了收敛，不报错）。
	GetData(ctx context.Context, pluginID, collection, key string, entryID int64) (string, error)
	PutData(ctx context.Context, pluginID, collection, key, value string, entryID int64) error
	DeleteData(ctx context.Context, pluginID, collection, key string, entryID int64) error
	ListData(ctx context.Context, pluginID, collection, prefix string, limit int, entryID int64) (map[string]string, error)
	DeleteDataCollection(ctx context.Context, pluginID, collection string, entryID int64) error
	// DeleteOrphanPluginData 清理已删条目残留的条目级插件数据（P4-1 级联，内部口径）。
	DeleteOrphanPluginData(ctx context.Context) (int64, error)
	// RemoteAccessList 聚合全部声明 remote.access 的插件及其隧道状态（按 pluginId 排序）。
	RemoteAccessList(ctx context.Context) (RemoteAccessListResult, error)
	// EntryComments 拉取某条目顶层评论（comments.provider）。未命中可用来源回 available:false；
	// 命中后插件失败 / 超时 / panic 归一成 CommentError 写进 result.Error（HTTP 仍 200，available:true）。
	EntryComments(ctx context.Context, entryID int64, req CommentQuery) (*CommentsResult, error)
	// EntryCommentReplies 拉取某顶层评论的楼中楼回复；rootID 为空回 ErrInvalid。
	EntryCommentReplies(ctx context.Context, entryID int64, req CommentReplyQuery) (*CommentsResult, error)
}

type pluginService struct {
	registry *plugin.Registry
	plugins  repository.PluginRepository
	settings repository.SettingsRepository
	// host 外部插件宿主（55-7b）。nil = 只跑内置轨（老测试 / 纯内置部署）。
	host *PluginHost
	// 界面直调（56-5）需要的只读能力。nil = 不补明细（只把选择原样递给插件，不报错）。
	entries InvokeEntryReader
	feeds   InvokeFeedReader
	filters InvokeFilterReader
	// feedHost 界面直调 hostOps / settings 动作全量 feeds 注入所需的 feed 读写能力（复用 FeedService）。
	// nil = 该部署未接（hostOps 回 ErrPluginHostOpsUnavailable，全量 feeds 注入跳过）。
	feedHost PluginFeedHost
	// feedStats 按 feed id 统计条目数/星标数（RSSHub review detail 展示用）。
	feedStats PluginFeedStatsReader
	// favorites 收藏读取（收藏详情评论区按 favorite:<id> 定位原站 URL）；nil = 不支持收藏评论目标。
	favorites FavoriteCommentReader
	// data 插件专属数据（56-19，迁移 34 的表）。nil = 该部署没开这块（调用回 ErrPluginDataUnavailable）。
	data repository.PluginDataRepository
	// net 插件网络代抓（评论插件的地基，规格 §3）：handler 只取插件 + 转调，SSRF / 白名单 / 超时在这里。
	net *PluginNetService
	// interopAudit 插件间互调审计（每跳一条，内存环形 + 结构化日志，不落库）。
	interopAudit *interopAuditRecorder
	// netClientFactory 代抓的出网客户端工厂（与 RSS 抓取同一套代理配置，含智能档）。
	netClientFactory *network.ClientFactory
	// sizeCache 已安装插件目录静态占用缓存（key=插件目录，value=pluginSizeCacheEntry，按目录 mtime 失效）。
	sizeCache sync.Map
	// 插件市场（P3）：registry.json 地址与 HTTP 客户端，nil 用默认/环境变量。
	marketURL    string
	marketClient *http.Client
	market       marketCache
	// reviewed 审核清单实例级缓存（按实例隔离；互斥锁保证并发安全，见 plugin_review.go）。
	reviewedMu    sync.Mutex
	reviewedCache *reviewedList
	// reviewedRefreshing 表示过期后的后台刷新正在进行（避免每个请求都起一个刷新）。
	reviewedRefreshing bool
	// reviewedInflight 非 nil 表示冷启动拉取正在进行：并发请求等它，不重复出网。
	reviewedInflight chan struct{}
	// topicURL GitHub topic 发现（社区插件仓）。空=默认接口；"off"=关闭。
	topicURL string
	// marketRawBase 社区 topic 仓原始文件根地址（显式配置；缺省再回退环境变量 KRSS_PLUGIN_RAW_BASE，
	// 最后回退 raw.githubusercontent.com；测试 / 自建 GitHub 镜像可覆盖）。
	// 社区仓 registry.json 与仓库根 bundle.json 探测共用这套基地址。
	marketRawBase string
	// importedMu 保护 importedCache：按 URL 缓存导入插件包的解析结果（成功/失败都缓存短暂）。
	importedMu    sync.Mutex
	importedCache map[string]importedBundleCacheEntry
	// bundlesMu 保护 plugins.bundles 设置（已安装插件包记录）的读改写。
	bundlesMu sync.Mutex
	// communityMu 保护 communityCache：GitHub topic 社区发现（含 bundle.json 探测）的短缓存。
	communityMu    sync.Mutex
	communityCache map[string]communityCacheEntry
	// memberRegistryMu 保护 memberRegistryCache：成员链接指向的来源 registry 解析缓存。
	memberRegistryMu    sync.Mutex
	memberRegistryCache map[string]memberRegistryCacheEntry
	// memberRegistryGen 成员来源缓存成功写入的代次（受 memberRegistryMu 保护）。
	memberRegistryGen uint64
	// sites 站点共享凭证：显式 credentialSites 优先，否则从 network.hosts / credentialSiteFrom 推导。
	// nil = 没装（该部署不返回站点凭证）。
	sites SiteCredentialService
	// credentialReconcileOnce 启动后首次 Catalog 时补扫一次插件 secret 设置进账号池（幂等）。
	credentialReconcileOnce sync.Once
	// sitesProvider 延迟取站点凭证：main 装配时 PluginService 先于 SiteCredentialService 创建，
	// 而凭证服务又依赖本服务当插件设置写入口，用闭包破环。nil = 直接用 sites。
	sitesProvider func() SiteCredentialService
	// grants 插件授权（K0 · F3，迁移 51 的 plugin_grants 表）。nil = 退回「声明即放行」的旧行为。
	grants repository.PluginGrantRepository
	// netHosts 插件用户显式放行主机（迁移 82 的 plugin_net_user_hosts 表）。
	// nil = 该部署没接这块（读写回 ErrPluginNetHostStoreUnavailable）。
	netHosts repository.PluginNetHostRepository
	// tasks 异步任务调度器（P4-3）。nil = 该部署不接任务存储。
	tasks *TaskManager
	// providers Provider 注册表宿主侧（P4-4）。nil = 只读清单、不落选择。
	providers ProviderService
	// pipeline 流水线编排器（P4-5）。nil = 不跑流水线阶段。
	pipeline *PipelineRunner
	// hostData 通用宿主只读数据 API 依赖（feeds/folders/filters/entries）。nil = 未装配。
	hostData *PluginHostDataDeps
	// hostWrite 通用宿主写 API 依赖（entries/feeds/folders/filters 写操作）。nil = 未装配。
	hostWrite *PluginHostWriteDeps
	// verifySessions 内嵌登录安全验证的短期会话（token → 插件 + 验证描述）。
	verifyMu       sync.Mutex
	verifySessions map[string]*pluginLoginVerifySession
	// onSettingsChanged 插件设置保存成功后回调（宿主通用钩子）：如 FeedIconProvider
	// 的「主头像」设置变化后立即重算订阅主图标 / 小徽标。nil = 不挂钩子。
	onSettingsChanged func(ctx context.Context, pluginID string)
}

// InvokeEntryReader / InvokeFeedReader / InvokeFilterReader 是界面直调需要的只读能力。
// 故意只要 GetByID —— 与 repository 的同名方法形状一致，接线时直接传现有仓储即可。
type InvokeEntryReader interface {
	GetByID(ctx context.Context, id int64) (model.Entry, error)
}

type InvokeFeedReader interface {
	GetByID(ctx context.Context, id int64) (model.Feed, error)
}

type InvokeFilterReader interface {
	GetByID(ctx context.Context, id int64) (model.Filter, error)
}

// PluginFeedHost 界面直调 settings 动作需要的最小 feed 能力：全量列举（feeds:read 注入）与
// hostOps 写（feed.updateUrl / feed.merge，feeds:write 门后执行）。直接复用 FeedService 的现有方法。
type PluginFeedHost interface {
	List(ctx context.Context, folderID *int64) ([]model.Feed, error)
	UpdateURL(ctx context.Context, id int64, feedURL string) (model.Feed, error)
	MergeInto(ctx context.Context, sourceID, targetID int64) (FeedMergeResult, error)
}

// PluginFeedStatsReader 按 feed id 统计条目数/星标数（复用 EntryRepository.FeedEntryStats）。
type PluginFeedStatsReader interface {
	FeedEntryStats(ctx context.Context, feedID int64) (total int64, starred int64, err error)
}

// PluginServiceOption 可选装配（不塞进必填参数，老调用点零改动）。
type PluginServiceOption func(*pluginService)

// WithPluginHost 挂上外部插件宿主：Catalog 时扫插件目录，启停联动起停进程，设置/动作测试路由过去。
func WithPluginHost(host *PluginHost) PluginServiceOption {
	return func(s *pluginService) { s.host = host }
}

// WithInvokeRepos 挂上界面直调用的只读仓储（56-5）。不挂也能跑：只是不补条目/订阅/规则明细。
func WithInvokeRepos(entries InvokeEntryReader, feeds InvokeFeedReader, filters InvokeFilterReader) PluginServiceOption {
	return func(s *pluginService) {
		s.entries = entries
		s.feeds = feeds
		s.filters = filters
	}
}

// WithPluginFeedHost 挂上 feed 读写能力（v2 §4.3.1）：settings 动作全量 feeds 注入 + hostOps 写操作执行。
// 不挂 ⇒ settings 动作拿不到全量订阅、hostOps 回 ErrPluginHostOpsUnavailable。
func WithPluginFeedHost(feedHost PluginFeedHost) PluginServiceOption {
	return func(s *pluginService) { s.feedHost = feedHost }
}

// WithPluginFeedStats 挂上订阅统计能力（条目数/星标数），settings 动作按 feed id 填 InvokeRequest.FeedStats。
func WithPluginFeedStats(stats PluginFeedStatsReader) PluginServiceOption {
	return func(s *pluginService) { s.feedStats = stats }
}

// WithPluginDataRepo 挂上插件专属数据仓储（56-19，迁移 34 的 plugin_data 表）。
// 不挂 ⇒ GetData/PutData 等回 ErrPluginDataUnavailable（500），不会静默丢数据。
func WithPluginDataRepo(data repository.PluginDataRepository) PluginServiceOption {
	return func(s *pluginService) { s.data = data }
}

// WithSiteCredentials 接上站点共享凭证：/plugins/:id/credentials 按 manifest.credentialSites 出参。
func WithSiteCredentials(sites SiteCredentialService) PluginServiceOption {
	return func(s *pluginService) { s.sites = sites }
}

// WithSiteCredentialsProvider 用闭包延迟提供站点共享凭证（main 装配破初始化环用）。
func WithSiteCredentialsProvider(fn func() SiteCredentialService) PluginServiceOption {
	return func(s *pluginService) { s.sitesProvider = fn }
}

func (s *pluginService) siteCredentials() SiteCredentialService {
	if s.sitesProvider != nil {
		return s.sitesProvider()
	}
	return s.sites
}

// WithPluginSettingsChanged 插件设置保存成功后回调（宿主通用钩子，不针对具体插件）。
func WithPluginSettingsChanged(fn func(ctx context.Context, pluginID string)) PluginServiceOption {
	return func(s *pluginService) { s.onSettingsChanged = fn }
}

// WithPluginNetOutboundClient 让评论插件的代抓走统一出网客户端（复用 Feed/全局代理与智能档）。
func WithPluginNetOutboundClient(f *network.ClientFactory) PluginServiceOption {
	return func(s *pluginService) { s.netClientFactory = f }
}

// WithPluginMarket 覆盖插件市场 registry.json 地址与 HTTP 客户端（测试 / 私有源）。
func WithPluginMarket(url string, client *http.Client) PluginServiceOption {
	return func(s *pluginService) {
		s.marketURL = url
		if client != nil {
			s.marketClient = client
		}
	}
}

// WithPluginTopic 覆盖 GitHub topic 发现接口（测试 / 关闭用 "off"）。
func WithPluginTopic(url string) PluginServiceOption {
	return func(s *pluginService) { s.topicURL = url }
}

// WithPluginBundleRawBase 覆盖社区插件包 bundle.json 的 raw 基地址（测试用）。
// 社区仓 registry.json 与 bundle.json 共用同一 raw 基地址，等同 WithPluginRawBase。
func WithPluginBundleRawBase(base string) PluginServiceOption {
	return func(s *pluginService) { s.marketRawBase = base }
}

// WithPluginRawBase 覆盖社区 topic 仓原始文件根地址（测试 / 自建 GitHub 原始文件镜像用；
// 显式配置优先于环境变量 KRSS_PLUGIN_RAW_BASE）。
func WithPluginRawBase(base string) PluginServiceOption {
	return func(s *pluginService) { s.marketRawBase = base }
}

func NewPluginService(registry *plugin.Registry, plugins repository.PluginRepository, settings repository.SettingsRepository, opts ...PluginServiceOption) PluginService {
	svc := &pluginService{registry: registry, plugins: plugins, settings: settings}
	for _, opt := range opts {
		opt(svc)
	}
	svc.net = svc.newPluginNetService()
	svc.interopAudit = newInteropAuditRecorder()
	return svc
}

// InteropAudit 最近的插件间互调审计记录（新的在前；caller / target 为空 = 不过滤）。
// 与 PluginNetAudit 同口径：类型断言取，不往 PluginService 接口上加方法。
func (s *pluginService) InteropAudit(callerID, targetID string, limit int) []InteropAuditEntry {
	if s.interopAudit == nil {
		return nil
	}
	return s.interopAudit.audit(callerID, targetID, limit)
}

// PluginNetAudit 某个插件最近的代抓审计记录（K0 · F2）。handler 用类型断言取（同 PluginNet）。
func (s *pluginService) PluginNetAudit(pluginID string, limit int) []PluginNetAuditEntry {
	if s.net == nil {
		s.net = s.newPluginNetService()
	}
	return s.net.Audit(pluginID, limit)
}

// PluginNet 代抓一次（POST /api/plugins/:id/net）。handler 用类型断言取这条能力
// （与 DataTokenResolver 同一套做法）：只有真实现有它，不往 PluginService 接口上加方法，
// 免得逼所有 mock 跟着改（本批在多棵树上并行，少动接口少冲突）。
func (s *pluginService) PluginNet(ctx context.Context, pluginID string, req PluginNetRequest) (PluginNetResponse, error) {
	if s.net == nil {
		s.net = s.newPluginNetService()
	}
	return s.net.Fetch(ctx, pluginID, req)
}

// newPluginNetService 代抓服务的统一构造（构造函数与懒建走同一份配置）。
func (s *pluginService) newPluginNetService() *PluginNetService {
	netOpts := []PluginNetOption{
		WithPluginNetAuthorizer(s.authorizePluginNet),
		WithPluginNetUserHostsProvider(s.listUserHostsForNet),
		WithPluginNetPermissionProbe(s.permissionGranted),
	}
	if s.netClientFactory != nil {
		netOpts = append(netOpts, WithPluginNetClientFactory(s.netClientFactory))
	}
	return NewPluginNetService(s.registry, netOpts...)
}

// PluginCredentials 返回该插件 manifest.credentialSites 声明的站点凭证（真值）。
// 插件自己要用登录态，所以这里返回明文；只返回声明过的站点，未声明 ⇒ 空 map。
// handler 用类型断言取这条能力（与 PluginNet / DataTokenResolver 同一取舍：
// 不往 PluginService 接口加方法逼所有 mock 改）。
func (s *pluginService) PluginCredentials(ctx context.Context, pluginID string) (map[string]map[string]string, error) {
	meta, err := s.pluginMeta(ctx, pluginID)
	if err != nil {
		return nil, err
	}
	if err := s.requireCredentialAccess(ctx, meta); err != nil {
		return nil, err
	}
	return s.siteCredentialValues(ctx, meta)
}

// PluginNetHostsResult 插件网络代抓的主机允许集：声明主机（manifest 后缀）+ 用户显式主机（完整 origin）。
type PluginNetHostsResult struct {
	DeclaredHosts []string `json:"declaredHosts"`
	UserHosts     []string `json:"userHosts"`
}

// NetHosts 返回某插件的声明主机与用户显式放行主机（GET /api/plugins/:id/net/hosts）。
// 仓储未接时用户主机返回空列表（读路径不 500）。
func (s *pluginService) NetHosts(ctx context.Context, pluginID string) (PluginNetHostsResult, error) {
	meta, err := s.pluginMeta(ctx, pluginID)
	if err != nil {
		return PluginNetHostsResult{}, err
	}
	result := PluginNetHostsResult{DeclaredHosts: plugin.NormalizeHosts(netDeclaredHosts(meta))}
	if s.netHosts != nil {
		hosts, err := s.netHosts.List(ctx, pluginID)
		if err != nil {
			return PluginNetHostsResult{}, err
		}
		result.UserHosts = hosts
	}
	return result, nil
}

// AddNetHost 给插件新增一条用户显式放行 origin（受控私网）。
// 插件不存在 / 未声明 network 权限 → 400；origin 非法 → 400；到上限 50 → 409。
func (s *pluginService) AddNetHost(ctx context.Context, pluginID, rawOrigin string) (PluginNetHostsResult, error) {
	meta, err := s.pluginMeta(ctx, pluginID)
	if err != nil {
		// 计划 §2.5：新增主机时插件不存在也按 400 处理（与“未声明 network 权限”一致）。
		if errors.Is(err, ErrPluginNotFound) {
			return PluginNetHostsResult{}, fmt.Errorf("%w: plugin not found", ErrInvalid)
		}
		return PluginNetHostsResult{}, err
	}
	if !plugin.DeclaresPermission(meta, plugin.PermissionNetwork) {
		return PluginNetHostsResult{}, ErrInvalid
	}
	origin, err := NormalizePluginNetOrigin(rawOrigin)
	if err != nil {
		return PluginNetHostsResult{}, err
	}
	if s.netHosts == nil {
		return PluginNetHostsResult{}, ErrPluginNetHostStoreUnavailable
	}
	count, err := s.netHosts.Count(ctx, pluginID)
	if err != nil {
		return PluginNetHostsResult{}, err
	}
	if count >= repository.MaxPluginNetUserHosts {
		return PluginNetHostsResult{}, ErrPluginNetHostQuota
	}
	if err := s.netHosts.Add(ctx, pluginID, origin); err != nil {
		return PluginNetHostsResult{}, err
	}
	return s.NetHosts(ctx, pluginID)
}

// RemoveNetHost 删除一条用户显式放行 origin；不存在视为幂等成功（返回最新允许集）。
func (s *pluginService) RemoveNetHost(ctx context.Context, pluginID, rawOrigin string) (PluginNetHostsResult, error) {
	if _, err := s.pluginMeta(ctx, pluginID); err != nil {
		return PluginNetHostsResult{}, err
	}
	origin, err := NormalizePluginNetOrigin(rawOrigin)
	if err != nil {
		return PluginNetHostsResult{}, err
	}
	if s.netHosts == nil {
		return PluginNetHostsResult{}, ErrPluginNetHostStoreUnavailable
	}
	if err := s.netHosts.Remove(ctx, pluginID, origin); err != nil && !errors.Is(err, repository.ErrNotFound) {
		return PluginNetHostsResult{}, err
	}
	return s.NetHosts(ctx, pluginID)
}

// netDeclaredHosts 取 manifest 声明的 network.hosts 原始切片（未归一化，交给 NormalizeHosts）。
func netDeclaredHosts(meta plugin.Meta) []string {
	if meta.Network == nil {
		return nil
	}
	return meta.Network.Hosts
}

// PutPluginCredentials 写一个站点凭证，仅限该插件推导/声明的站点；
// 未声明 → ErrPluginCredentialSiteUndeclared（handler 回 403）。写后返回全部站点的真值。
func (s *pluginService) PutPluginCredentials(ctx context.Context, pluginID, site string, values map[string]string) (map[string]map[string]string, error) {
	meta, err := s.pluginMeta(ctx, pluginID)
	if err != nil {
		return nil, err
	}
	if err := s.requireCredentialAccess(ctx, meta); err != nil {
		return nil, err
	}
	site, err = s.pluginCredentialSite(ctx, meta, site)
	if err != nil {
		return nil, err
	}
	creds := s.siteCredentials()
	if creds == nil {
		return nil, ErrPluginCredentialStoreUnavailable
	}
	// 契约里插件凭证按字段 map 传：任意字段名（cookie / token / apiKey …）通用读写。
	// 掩码回传 = 用户没改这一项，跳过；空值字段表示清除该字段。
	clean := make(map[string]string, len(values))
	for field, value := range values {
		field = strings.TrimSpace(field)
		if field == "" || IsMaskedPluginValue(value) {
			continue
		}
		clean[field] = value
	}
	if len(clean) == 0 {
		return s.siteCredentialValues(ctx, meta)
	}
	// 账号写入期间先跳过「账号变更 → 回写插件设置」钩子：此时插件选择还没切到新账号，
	// 若让钩子先跑，会把旧默认账号的值写回插件设置，盖掉用户刚保存的新值。
	rctx := withCredentialSettingsSyncSkipped(ctx)
	selection := s.pluginCredentialSelection(ctx, pluginID)
	saveSelection := func(accountID string) error {
		if accountID == "" {
			delete(selection, site)
		} else {
			selection[site] = accountID
		}
		return s.savePluginCredentialSelection(ctx, pluginID, selection)
	}

	rawCookie, hasCookie := clean["cookie"]
	if hasCookie && normalizeCookie(rawCookie) == "" {
		if len(clean) == 1 {
			// 插件清空自己的 Cookie 只表示「本插件退出该站点登录」：绝不删除站点凭证库的
			// 账号、默认账号或共享 Cookie（收藏登录、其它插件可能仍在用）。写入内部哨兵选择，
			// 让本插件读到空凭证，同时保留凭证库数据完整。
			if err := saveSelection(pluginCredentialSelectionNone); err != nil {
				return nil, err
			}
			s.SyncPluginSettingsFromSiteCredentials(ctx, site)
			return s.siteCredentialValues(ctx, meta)
		}
		delete(clean, "cookie")
		// 其它字段连同清空 cookie 一起落到当前账号；没有账号时退化为保存非空字段。
	}
	if hasCookie && normalizeCookie(rawCookie) != "" {
		// 保存 Cookie 登录态：按 Cookie 去重更新账号，并切换该插件选择到这个账号。
		account, err := creds.SaveAccountFields(rctx, site, "", "plugin:"+pluginID, clean, true)
		if err != nil {
			return nil, err
		}
		if err := saveSelection(account.ID); err != nil {
			return nil, err
		}
		s.SyncPluginSettingsFromSiteCredentials(ctx, site)
		return s.siteCredentialValues(ctx, meta)
	}

	// 非 Cookie 字段（如 API Key）：优先更新插件当前选择的账号（无选择则站点默认账号），
	// 不新建重复账号；没有账号时才新建，且不抢占站点默认账号。
	accountID := selection[site]
	if accountID == pluginCredentialSelectionNone {
		// 之前清空了本插件 Cookie（哨兵选择）：写入其它非 Cookie 字段时按未选择处理，
		// 落到站点默认账号，而不是拿哨兵 ID 去撞账号更新。
		accountID = ""
	}
	if accountID == "" {
		if accounts := creds.ListAccounts(ctx, site); len(accounts) > 0 {
			accountID = accounts[0].ID
		}
	}
	if accountID != "" {
		if _, err := creds.UpdateAccountFields(rctx, site, accountID, clean); err == nil {
			if err := saveSelection(accountID); err != nil {
				return nil, err
			}
			s.SyncPluginSettingsFromSiteCredentials(ctx, site)
			return s.siteCredentialValues(ctx, meta)
		}
	}
	nonEmpty := make(map[string]string, len(clean))
	for k, v := range clean {
		if normalizeCredentialValue(k, v) != "" {
			nonEmpty[k] = v
		}
	}
	if len(nonEmpty) > 0 {
		account, err := creds.SaveAccountFields(rctx, site, "", "plugin:"+pluginID, nonEmpty, false)
		if err != nil {
			return nil, err
		}
		if err := saveSelection(account.ID); err != nil {
			return nil, err
		}
		s.SyncPluginSettingsFromSiteCredentials(ctx, site)
	}
	return s.siteCredentialValues(ctx, meta)
}

// pluginMeta 取插件元数据；外部插件可能还没扫进注册表，补一次扫描再取。
func (s *pluginService) pluginMeta(ctx context.Context, pluginID string) (plugin.Meta, error) {
	meta, ok := s.registry.Meta(pluginID)
	if ok {
		return meta, nil
	}
	if s.plugins != nil {
		if err := s.ensureBuiltin(ctx); err != nil {
			return plugin.Meta{}, err
		}
	}
	s.ensureExternal(ctx)
	meta, ok = s.registry.Meta(pluginID)
	if !ok {
		return plugin.Meta{}, ErrPluginNotFound
	}
	return meta, nil
}

func (s *pluginService) siteCredentialValues(ctx context.Context, meta plugin.Meta) (map[string]map[string]string, error) {
	out := map[string]map[string]string{}
	creds := s.siteCredentials()
	sites := s.pluginCredentialSites(ctx, meta)
	if len(sites) == 0 || creds == nil {
		return out, nil
	}
	selection := s.pluginCredentialSelection(ctx, meta.ID)
	for _, site := range sites {
		if selection[site] == pluginCredentialSelectionNone {
			out[site] = map[string]string{}
			continue
		}
		// 统一凭证库按站点一对多存账号：默认账号的字段已由 GetFields 合并；
		// 插件若挑过账号，则用所选账号的全部字段覆盖（cookie / apiKey / token …）。
		fields := creds.GetFields(ctx, site)
		out[site] = applyPluginSelection(ctx, fields, site, selection[site], creds)
	}
	return out, nil
}

// ensureBuiltin 把表里没有的内置插件补进行（默认启用 ⇒ 老实例升级后行为零变化）。
// 首次落库的启用位按 Meta.DefaultEnabled：nil = 开；demo 这类样板设 false ⇒ 装而不启。
func (s *pluginService) ensureBuiltin(ctx context.Context) error {
	existing := make(map[string]bool)
	states, err := s.plugins.List(ctx)
	if err != nil {
		return err
	}
	for _, st := range states {
		existing[st.ID] = st.Enabled
	}
	for _, meta := range s.registry.Plugins() {
		if _, ok := existing[meta.ID]; ok {
			continue
		}
		enabled := true
		if meta.DefaultEnabled != nil {
			enabled = *meta.DefaultEnabled
		}
		if err := s.plugins.Upsert(ctx, meta.ID, enabled); err != nil {
			return err
		}
	}
	// 用库里的记录覆盖注册表默认值
	loaded := make(map[string]bool, len(states))
	for _, st := range states {
		loaded[st.ID] = st.Enabled
	}
	s.registry.LoadEnabled(loaded)
	return nil
}

// InstallPackage 安装设置页上传的 zip 插件包，返回最新清单。
// 只有挂了外部插件宿主才可用（纯内置部署返回 ErrPluginPackageInvalid）。
// acknowledgeUnsigned 表示用户已确认「该包未经过宿主签名校验、按未签名包信任安装」；
// 缺省 false 时，warn/off 策略下未签名本地上传会被 ErrPluginUploadNeedsAck 拦下。
func (s *pluginService) InstallPackage(ctx context.Context, filename string, r io.ReaderAt, size int64, acknowledgeUnsigned bool) ([]plugin.CatalogItem, error) {
	// 本地上传包不带 detached 签名，先过未签名确认门禁；市场路径不走这里（已在 InstallFromMarket 验签）。
	if err := s.checkUploadUnsignedAck(ctx, acknowledgeUnsigned); err != nil {
		return nil, err
	}
	return s.installPackageAs(ctx, "", filename, r, size)
}

// errPackagePlaced 表示「包已经 rename 落位到 plugins/<id>，但落位后的登记步骤失败」。
// 调用方据此区分「失败的半成品目录是我们这次放的，可以删」与「目录是上一次异常残留，不能动」。
var errPackagePlaced = errors.New("插件包已落位但后续步骤失败")

// installPackageAs 安装插件包；wantID 非空时校验包内 manifest.id 与期望一致。
//
// 为什么必须比对：从市场装时「装哪个插件」由索引的 id 决定（启用、设置、数据都按这个 id），
// 而落位用的是包内 manifest.id。两者不一致就会出现「点 bark、装成别的插件、还按 bark 启用」，
// 相当于让索引（可能被篡改）指定要跑哪个包。不一致就删掉刚落的目录并报错。
//
// 未签名确认门禁（checkUploadUnsignedAck）只挂在本地上传入口 InstallPackage；市场路径在
// InstallFromMarket 里已过 verifyMarketPackage 验签，不在这里重复拦截。
func (s *pluginService) installPackageAs(ctx context.Context, wantID, filename string, r io.ReaderAt, size int64) ([]plugin.CatalogItem, error) {
	if s.host == nil {
		return nil, fmt.Errorf("%w：这个部署没有启用外部插件宿主", ErrPluginPackageInvalid)
	}
	// 先记下安装前已有的插件 id 与启用位：包内 id 事先猜不到，只能装完再比对；判断「这条 DB 行
	// 是不是本次安装新插入的」「原有的启用位是什么」都必须靠这个快照，否则会误删一个恰好同 id
	// 但无关的插件记录，或把它的启用位翻成 false。
	before := s.snapshotPluginStates(ctx)
	installedID, err := s.host.InstallPackage(ctx, filename, r, size)
	if err != nil {
		if installedID != "" {
			// 目录已 rename 落位，只是 Upsert / syncLocked 失败。
			if wantID != "" && !strings.EqualFold(installedID, wantID) {
				// 落的这个 id 不是索引声明的那个：这份目录就是孤儿，删掉，别留在 plugins/ 里。
				if rerr := s.host.Remove(installedID); rerr != nil {
					slog.Warn("plugin install: 包内 id 与索引不一致且后续失败，清理目录失败", "want", wantID, "got", installedID, "err", rerr)
				}
				s.restorePluginRow(ctx, before, installedID)
				return nil, err
			}
			return nil, fmt.Errorf("%w: %v", errPackagePlaced, err)
		}
		return nil, err
	}
	if wantID != "" && !strings.EqualFold(installedID, wantID) {
		// 只删本次刚解压出来的目录：Archive 会留下 .removed- 垃圾目录，安装失败不该留垃圾。
		if rerr := s.host.Remove(installedID); rerr != nil {
			slog.Warn("plugin install: 包内 id 与索引不一致，清理目录失败", "want", wantID, "got", installedID, "err", rerr)
		}
		s.restorePluginRow(ctx, before, installedID)
		return nil, fmt.Errorf("%w：包内插件 id 是 %s，与索引声明的 %s 不一致", ErrPluginPackageInvalid, installedID, wantID)
	}
	// 新 manifest 落位后对账授权行：裁剪掉新版已删除声明项的残留授权行与同意快照项，不补授新项。
	if err := s.ReconcileDeclaredGrants(ctx, installedID); err != nil {
		slog.Warn("plugin install: 对账授权行失败", "plugin", installedID, "err", err)
	}
	return s.Catalog(ctx)
}

// checkUploadUnsignedAck 本地上传未签名包的确认门禁。
//
// 本地 zip 不携带 detached 签名（签名挂在市场索引条目上），所以本地上传一律视为未签名：
//   - enforce 策略：未签名包直接拒绝（与市场缺签名同口径），确认参数不能绕过；
//   - off 策略：显式不要求签名，不卡确认；
//   - warn 策略：必须 acknowledgeUnsigned=true 才放行，否则回 ErrPluginUploadNeedsAck。
func (s *pluginService) checkUploadUnsignedAck(ctx context.Context, acknowledgeUnsigned bool) error {
	keys := s.resolveTrustedKeys(ctx)
	policy := s.effectiveSigningPolicy(ctx, keys)
	switch policy {
	case signingPolicyEnforce:
		return fmt.Errorf("%w：强制签名策略下未签名本地上传包不可安装", ErrPluginSignatureMissing)
	case signingPolicyOff:
		return nil
	default: // warn
		if !acknowledgeUnsigned {
			return ErrPluginUploadNeedsAck
		}
		return nil
	}
}

// restorePluginRow 把本次安装顺带改动的 plugins 行还原成安装前的样子：
// 安装前没有这条行 → 删掉本次 Upsert 出来的行；安装前就有 → 把启用位改回去（InstallPackage 一律
// 按停用 Upsert，会把同一 id 的既有行翻成 false）。
func (s *pluginService) restorePluginRow(ctx context.Context, before map[string]bool, id string) {
	if before == nil {
		// 快照拿不到：保守跳过，宁留残留也不误删。
		return
	}
	if wasEnabled, ok := before[id]; ok {
		if err := s.plugins.Upsert(ctx, id, wasEnabled); err != nil {
			slog.Warn("plugin install: 还原既有插件启用位失败", "plugin", id, "err", err)
		}
		return
	}
	if err := s.plugins.Delete(ctx, id); err != nil {
		slog.Warn("plugin install: 清理本次新插入的插件行失败", "plugin", id, "err", err)
	}
}

// snapshotPluginStates 取安装前 plugins 表的 id → 启用位快照；List 失败返回 nil（调用方据此保守跳过删除）。
func (s *pluginService) snapshotPluginStates(ctx context.Context) map[string]bool {
	if s.plugins == nil {
		return nil
	}
	rows, err := s.plugins.List(ctx)
	if err != nil {
		return nil
	}
	states := make(map[string]bool, len(rows))
	for _, r := range rows {
		states[r.ID] = r.Enabled
	}
	return states
}

func (s *pluginService) Catalog(ctx context.Context) ([]plugin.CatalogItem, error) {
	if err := s.ensureBuiltin(ctx); err != nil {
		return nil, err
	}
	s.ensureExternal(ctx)
	items := s.registry.Catalog()
	if s.host != nil {
		s.host.Decorate(items)
	}
	// 来源（契约 v2）：已安装清单也带 tier/source/repo/reviewed，界面就能显示
	// 「官方 / 社区 / 本地」徽章与审核标记。tier 由来源反推，插件自报无效。
	for i := range items {
		if items[i].Builtin {
			items[i].Tier = tierBuiltin
			items[i].Source = "builtin"
			continue
		}
		source := ""
		repo := ""
		if s.settings != nil {
			if st, err := s.settings.Get(ctx, "plugin."+items[i].ID+".source"); err == nil && st != nil {
				source = strings.TrimSpace(st.Value)
			}
			// 新装持久化了 plugin.<id>.repo；旧安装没有该键时回退从 source URL 解析 owner/repo。
			if st, err := s.settings.Get(ctx, "plugin."+items[i].ID+".repo"); err == nil && st != nil {
				repo = strings.TrimSpace(st.Value)
			}
			if repo == "" {
				repo = repoFromSource(source)
			}
		}
		items[i].Source = source
		items[i].Tier = s.tierForSource(source)
		items[i].Repo = repo
	}
	// reviewed 标记只对社区（community）条目展示；仅当确实存在需要判定的已安装社区插件时
	// 才拉取审核清单。迁移 / 启停 / 卸载等通用 Catalog 路径在冷缓存、无社区插件时不出网，
	// 避免冷启动一次网络请求；其余条目 reviewed 保持零值（未审核）。
	if reviewedNeeded := slices.ContainsFunc(items, func(it plugin.CatalogItem) bool {
		return it.Tier == tierCommunity
	}); reviewedNeeded {
		reviewedList := s.loadReviewed(ctx)
		for i := range items {
			if items[i].Tier != tierCommunity {
				continue
			}
			items[i].Reviewed = reviewedMatches(reviewedList.entries, items[i].Repo, items[i].ID, items[i].Version)
		}
	}
	// 站点身份统一从这里出：显式 credentialSites 优先，否则 network.hosts 归一 + 自托管 URL 设置项推导。
	// 前端设置页据此自动渲染站点凭证区，插件无需再逐个声明站点别名。
	// 只有可访问凭证库的插件（内置插件随宿主视为已获全部能力，与 requireCredentialAccess 同口径；
	// 外部插件必须声明 credentials 权限）才返回推导站点：仅用 network 出网、不读写凭证库的插件
	// 不应在设置页出现「站点凭证」区（旧版前端还会据此请求凭证接口拿到 403）。
	for i := range items {
		if !items[i].Builtin && !plugin.DeclaresPermission(items[i].Meta, plugin.PermissionCredentials) {
			items[i].CredentialSites = nil
			continue
		}
		items[i].CredentialSites = s.pluginCredentialSites(ctx, items[i].Meta)
	}
	// 启动/打开插件清单时补扫一次：已有插件设置里的 secret 字段（API Key 等）自动进入账号池。
	s.credentialReconcileOnce.Do(func() {
		s.ReconcilePluginCredentials(ctx)
	})
	return items, nil
}

// ensureExternal 扫插件目录让外部插件收敛（即装即用；55-7b）。
// 单个插件起不来不算清单接口的错（错在插件不在宿主）——宿主已把原因写进 state，Decorate 会带到清单里。
func (s *pluginService) ensureExternal(ctx context.Context) {
	if s.host == nil {
		return
	}
	if err := s.host.Ensure(ctx); err != nil {
		logger.Error("external plugin scan failed",
			"module", "service", "action", "scan", "resource", "plugin", "result", "failed", "error", err)
	}
}

// ensureGrantsReady 读授权前把内置 / 外部清单对齐（幂等；失败不挡读，退化成注册表默认值并留日志）。
func (s *pluginService) ensureGrantsReady(ctx context.Context) {
	if s.plugins != nil {
		if err := s.ensureBuiltin(ctx); err != nil {
			logger.Warn("plugin grants ensure builtin failed",
				"module", "service", "action", "grants", "resource", "plugin", "result", "degraded", "error", err)
		}
	}
	s.ensureExternal(ctx)
}

// isExternal 这个 id 是不是外部插件（磁盘上有 manifest，或宿主正看护它）。
func (s *pluginService) isExternal(id string) bool {
	return s.host != nil && s.host.Has(id)
}

func (s *pluginService) SetEnabled(ctx context.Context, id string, enabled bool) ([]plugin.CatalogItem, error) {
	if err := s.ensureBuiltin(ctx); err != nil {
		return nil, err
	}
	s.ensureExternal(ctx)
	external := s.isExternal(id)
	items := s.registry.Catalog()
	item, found := findCatalogItem(items, id)
	if !found {
		return nil, ErrPluginNotFound
	}
	wasEnabled := item.Enabled
	if enabled {
		// 依赖门禁：必选依赖必须已安装、已启用、版本满足，且依赖图无环
		//（ErrPluginDependencyCycle / ErrPluginDependencyUnsatisfied 均映射 409）。
		if err := CheckPluginEnableDependencies(item, items); err != nil {
			return nil, err
		}
		// 启用门禁（迁移 52）：外部插件还有未确认过的声明权限时不许直接启用 ——
		// 返回 ErrPluginConsentRequired（409），前端先弹权限确认，全量授权后再回来启用。
		// 没接授权仓储的旧路径不做门禁。
		if external && s.grants != nil {
			grants, err := s.PluginGrants(ctx, id)
			if err != nil {
				return nil, err
			}
			if grants.ConsentRequired {
				return nil, ErrPluginConsentRequired
			}
		}
		// 外部插件停用时是「进程不在 + 注册表摘除」，所以先把它拉起来再改启停位。
		if external {
			if err := s.host.Start(ctx, id); err != nil {
				return nil, err
			}
		}
		if !s.registry.SetEnabled(id, true) {
			return nil, ErrPluginNotFound
		}
		if err := s.plugins.Upsert(ctx, id, true); err != nil {
			return nil, err
		}
		// 生命周期钩子（install / upgrade / enable）：进程已就绪、启停位已落库后派发；
		// 钩子失败只记 warning，不影响启用结果；重复启用同一版本不再重复派发。
		if !wasEnabled {
			s.dispatchLifecycleOnEnable(ctx, id)
		}
		if meta, err := s.pluginMeta(ctx, id); err == nil {
			s.reconcilePluginCredentialSettings(ctx, meta)
		}
		return s.Catalog(ctx)
	}
	// 停用门禁：仍被其它已启用插件必选依赖时不许停用（409 ErrPluginRequiredByDependents）。
	if wasEnabled {
		if err := CheckPluginDependents(id, items); err != nil {
			return nil, err
		}
		// disable 钩子要在进程收走、注册表摘除之前派发（此时插件还能处理清理）。
		s.dispatchLifecycle(ctx, id, plugin.LifecycleEvent{
			Event:     plugin.LifecycleEventDisable,
			ToVersion: s.lifecyclePluginVersion(ctx, id),
		}, lifecycleStopTimeout)
	}
	if !s.registry.SetEnabled(id, false) {
		return nil, ErrPluginNotFound
	}
	if err := s.plugins.Upsert(ctx, id, false); err != nil {
		return nil, err
	}
	// 用户主动停用视为取消未完成的旧内置插件迁移收尾：清掉 pending 标记，
	// 否则下次 MigrateLegacyExternal 重试会把用户停用的插件又启用（审查 F1 P2-2）。
	if s.legacyPluginMigrationPending(ctx, id) {
		s.clearLegacyPluginMigrationPending(ctx, id)
	}
	// 停用 = 进程真的收走（SIGTERM → 宽限 → SIGKILL），再摘注册表。
	if external {
		s.host.StopPlugin(id)
	}
	return s.Catalog(ctx)
}

// Uninstall 卸载一个外部插件，清干净所有残留（56 批）。
//
// 内置插件（在注册表里、又不是外部插件）不许卸载 ⇒ ErrPluginBuiltinCannotUninstall；
// 注册表里没有、宿主也不管 ⇒ ErrPluginNotFound（卸载不存在的插件是错误，避免静默成功）。
//
// 顺序：归档目录（停进程 + 改名，可恢复）→ 清插件数据 → 清插件设置 → 删 plugins 行 → 回最新清单。
// 每一步都幂等/可重试；中途失败就停在那里报错，不吞掉（残留会留在日志里可查）。
//
// 重试语义：①归档成功后注册表已摘、宿主已不再认领该 id；若②③④任一步失败，用户重试时
// inRegistry/external 都会是 false。此时只要 plugins 行还在（删行是最后一步），就继续把残留
// 清理完，而不是回 404 让残留永久无人可达。
func (s *pluginService) Uninstall(ctx context.Context, id string) ([]plugin.CatalogItem, error) {
	if err := s.ensureBuiltin(ctx); err != nil {
		return nil, err
	}
	s.ensureExternal(ctx)
	_, inRegistry := s.registry.Meta(id)
	external := s.isExternal(id)
	if inRegistry && !external {
		// 在注册表里却不是外部插件 ⇒ 内置插件（Builtin=true），只能停用。
		return nil, ErrPluginBuiltinCannotUninstall
	}
	if !inRegistry && !external {
		// 可能是上次删除目录后 DB 清理中途失败：plugins 行仍在 ⇒ 可继续幂等清理。
		hasRow, err := s.pluginRowExists(ctx, id)
		if err != nil {
			return nil, err
		}
		if !hasRow {
			return nil, ErrPluginNotFound
		}
	}
	// 卸载门禁：仍被其它已启用插件必选依赖时不许卸载（409 ErrPluginRequiredByDependents）。
	// uninstall 钩子只在插件进程仍在跑（已启用）时派发 —— 停用态卸载不把进程拉起来跑钩子。
	if inRegistry {
		items := s.registry.Catalog()
		if item, ok := findCatalogItem(items, id); ok {
			if err := CheckPluginDependents(id, items); err != nil {
				return nil, err
			}
			if item.Enabled && external {
				s.dispatchLifecycle(ctx, id, plugin.LifecycleEvent{
					Event:     plugin.LifecycleEventUninstall,
					ToVersion: s.lifecyclePluginVersion(ctx, id),
				}, lifecycleStopTimeout)
			}
		}
	}
	// ① 彻底删除插件目录（停进程 + os.RemoveAll）：卸载不保留任何归档，插件文件一并消失。
	// 与「市场更新」不同，卸载是用户明确要清干净，留 .removed-* 只会永久占盘。
	if s.host != nil {
		if err := s.host.Remove(id); err != nil {
			return nil, err
		}
		// 顺带清掉该 id 历史上遗留的 .removed-* 归档目录（旧版本卸载/更新留下的）。
		// CleanupArchives 只按 "<id>.removed-" 前缀精确匹配，绝不碰别的插件，也不碰在用的 <id>；
		// keep=0 表示全部清除。清理失败不阻断卸载（插件本体已删、DB 清理由下面几步完成），只记日志。
		if err := s.host.CleanupArchives(id, 0); err != nil {
			slog.Warn("plugin uninstall: 清理历史归档失败", "plugin", id, "err", err)
		}
		// 持久数据目录（<dataDir>/plugin-data/<id>/）：卸载即清，重装是全新插件。
		// 失败不阻断卸载（目录清理是 best-effort），只记 warning。
		if dataDir := s.host.DataDir(id); dataDir != "" {
			if err := os.RemoveAll(dataDir); err != nil {
				slog.Warn("plugin uninstall: 清理插件数据目录失败", "plugin", id, "dir", dataDir, "err", err)
			}
		}
	}
	// ② 清该插件的全部 plugin_data。
	if s.data != nil {
		if _, err := s.data.DeleteAll(ctx, id); err != nil {
			return nil, err
		}
	}
	// ③ 清 plugin.<id>.* 设置。
	if _, err := s.settings.DeleteByPrefix(ctx, settingsPrefix(id)); err != nil {
		return nil, err
	}
	// ③' 清该插件的全部授权行（K0 · F3）：卸载后不留任何「已授权」残留。
	if s.grants != nil {
		if _, err := s.grants.DeleteAll(ctx, id); err != nil {
			return nil, err
		}
	}
	// ③'' 清该插件的用户显式放行主机（迁移 82）：卸载后不留受控私网放行残留。
	if s.netHosts != nil {
		if _, err := s.netHosts.DeleteAll(ctx, id); err != nil {
			return nil, err
		}
	}
	// 清该插件的异步任务记录（审查 F1 P2-1：重装同名插件不应看到旧任务）。
	if s.tasks != nil {
		if err := s.tasks.DeletePluginTasks(ctx, id); err != nil {
			return nil, err
		}
	}
	// 清旧内置插件迁移的待续做标记（审查 C P2：卸载清干净）。
	if s.settings != nil {
		s.clearLegacyPluginMigrationPending(ctx, id)
		// 卸载后重装 = 全新插件：清生命周期版本记录（下次启用重新走 install 钩子）。
		// 该键不在 settingsPrefix(id) 命名空间里，必须单独删。
		s.clearLifecycleVersion(ctx, id)
		// 卸载后重装 = 全新插件，手工撤销标记不应跟随（审查 F2 P2-2 收口）。
		if err := s.settings.Delete(ctx, grantRevocationKeyPrefix+id); err != nil {
			slog.Warn("plugin uninstall: 清理授权撤销标记失败", "plugin", id, "err", err)
		}
	}
	// ④ 删 plugins 行。
	if err := s.plugins.Delete(ctx, id); err != nil {
		return nil, err
	}
	return s.Catalog(ctx)
}

// pluginRowExists 插件表里是否还有这个 id 的行（卸载失败后判断能否继续幂等清理）。
func (s *pluginService) pluginRowExists(ctx context.Context, id string) (bool, error) {
	states, err := s.plugins.List(ctx)
	if err != nil {
		return false, err
	}
	for _, st := range states {
		if st.ID == id {
			return true, nil
		}
	}
	return false, nil
}

// settingsPrefix 插件设置键前缀（与 plugin.Settings 同一约定）。
func settingsPrefix(id string) string { return "plugin." + id + "." }

// secretFieldKeys 该插件全部 secret 字段的完整键（掩码判断用）。
func (s *pluginService) secretFieldKeys(id string) map[string]bool {
	out := map[string]bool{}
	for _, item := range s.registry.Catalog() {
		if item.ID != id {
			continue
		}
		for _, section := range item.Sections {
			for _, key := range plugin.SecretKeys(item.Meta, section.Fields) {
				out[key] = true
			}
		}
		for _, action := range item.Actions {
			for _, key := range plugin.SecretKeys(item.Meta, action.Fields) {
				out[key] = true
			}
		}
		for _, key := range plugin.SchemaSecretKeys(item.Meta) {
			out[key] = true
		}
	}
	return out
}

func (s *pluginService) GetSettings(ctx context.Context, id string) (PluginSettingsResult, error) {
	if err := s.ensureBuiltin(ctx); err != nil {
		return PluginSettingsResult{}, err
	}
	// 外部插件的设置在插件进程里（插件目录下的 settings.json），不走 krss 的 DB。
	if s.isExternal(id) {
		values, err := s.host.GetSettings(ctx, id)
		if err != nil {
			return PluginSettingsResult{}, err
		}
		return PluginSettingsResult{Values: s.maskRemoteSettings(id, values)}, nil
	}
	setting, err := s.settings.GetByPrefix(ctx, settingsPrefix(id))
	if err != nil {
		return PluginSettingsResult{}, err
	}
	secrets := s.secretFieldKeys(id)
	values := make(map[string]string, len(setting))
	for _, setting := range setting {
		key := strings.TrimPrefix(setting.Key, settingsPrefix(id))
		if secrets[setting.Key] && setting.Value != "" {
			values[key] = PluginMaskedValue
			continue
		}
		values[key] = setting.Value
	}
	return PluginSettingsResult{Values: values}, nil
}

// PluginSetting 读单个裸键设置（不掩码、不补前缀），供同步源新增订阅路由等宿主通用能力判断开关。
// 内置插件读 settings 表 `plugin.<id>.<key>`；外部插件直接读磁盘 settings.json（停用也能读）。
func (s *pluginService) PluginSetting(ctx context.Context, pluginID, key string) (string, bool) {
	pluginID = strings.TrimSpace(pluginID)
	key = strings.TrimSpace(key)
	if pluginID == "" || key == "" {
		return "", false
	}
	if s.isExternal(pluginID) {
		values := s.host.readSettingsFile(pluginID)
		v, ok := values[key]
		return v, ok
	}
	setting, err := s.settings.Get(ctx, settingsPrefix(pluginID)+key)
	if err != nil || setting == nil {
		return "", false
	}
	return setting.Value, true
}

// remoteSecretKeys 该插件 secret 字段的**裸键**（外部插件的设置值不带 plugin.<id>. 前缀）。
func (s *pluginService) remoteSecretKeys(id string) map[string]bool {
	prefix := settingsPrefix(id)
	full := s.secretFieldKeys(id)
	out := make(map[string]bool, len(full))
	for key := range full {
		out[strings.TrimPrefix(key, prefix)] = true
	}
	return out
}

// maskRemoteSettings 外部插件设置的出参掩码（与内置轨同一套 ••••••••）。
func (s *pluginService) maskRemoteSettings(id string, values map[string]string) map[string]string {
	secrets := s.remoteSecretKeys(id)
	out := make(map[string]string, len(values))
	for key, value := range values {
		if secrets[key] && value != "" {
			out[key] = PluginMaskedValue
			continue
		}
		out[key] = value
	}
	return out
}

// remoteSettingsToWrite 把前端提交合并到插件现有设置上（掩码回传 = 这一项没改，保持原值）。
// 外部插件的 PUT /settings 是整体替换，所以必须先读再合并。
func (s *pluginService) remoteSettingsToWrite(ctx context.Context, id string, incoming map[string]string) (map[string]string, error) {
	current, err := s.host.GetSettings(ctx, id)
	if err != nil {
		return nil, err
	}
	secrets := s.remoteSecretKeys(id)
	out := make(map[string]string, len(current)+len(incoming))
	for key, value := range current {
		out[key] = value
	}
	for key, value := range incoming {
		if strings.TrimSpace(key) == "" {
			continue
		}
		if secrets[key] && IsMaskedPluginValue(value) {
			continue
		}
		out[key] = value
	}
	return out, nil
}

func (s *pluginService) PutSettings(ctx context.Context, id string, values map[string]string) (PluginSettingsResult, error) {
	if err := s.ensureBuiltin(ctx); err != nil {
		return PluginSettingsResult{}, err
	}
	if s.isExternal(id) {
		merged, err := s.remoteSettingsToWrite(ctx, id, values)
		if err != nil {
			return PluginSettingsResult{}, err
		}
		if _, err := s.host.PutSettings(ctx, id, merged); err != nil {
			return PluginSettingsResult{}, err
		}
		// 插件里扫码/保存 Cookie → 同步到系统级站点凭证（收藏视图/播放器共用）。
		syncSiteCredentialFromPluginValues(ctx, s.settings, id, values)
		if meta, err := s.pluginMeta(ctx, id); err == nil {
			s.reconcilePluginCredentialSettings(ctx, meta)
		}
		if s.onSettingsChanged != nil {
			s.onSettingsChanged(ctx, id)
		}
		return s.GetSettings(ctx, id)
	}
	secrets := s.secretFieldKeys(id)
	for key, value := range values {
		if strings.TrimSpace(key) == "" {
			continue
		}
		full := settingsPrefix(id) + key
		// 掩码回传 = 用户没改这一项：保持原值（没有就什么都不写）
		if secrets[full] && IsMaskedPluginValue(value) {
			continue
		}
		if err := s.settings.Set(ctx, full, value); err != nil {
			return PluginSettingsResult{}, err
		}
		// 内置插件的 Cookie 也同步到系统级站点凭证（空值 = 清掉）。
		syncSiteCredentialFromPluginValues(ctx, s.settings, id, map[string]string{key: value})
	}
	if meta, err := s.pluginMeta(ctx, id); err == nil {
		s.reconcilePluginCredentialSettings(ctx, meta)
	}
	if s.onSettingsChanged != nil {
		s.onSettingsChanged(ctx, id)
	}
	return s.GetSettings(ctx, id)
}

// syncSiteCredentialFromPluginValues 把评论插件设置里的 Cookie 同步到统一凭证层
// （site.<site>.credentials 的 cookie 字段）。只处理已知站点键；掩码回传不动；空串 = 清除。
// 插件清空自己的 Cookie 只清插件自己，不能反向带走共享凭证。
func syncSiteCredentialFromPluginValues(ctx context.Context, settings repository.SettingsRepository, pluginID string, values map[string]string) {
	if settings == nil {
		return
	}
	for key, value := range values {
		site := siteForLegacyPluginSetting(pluginID, key)
		if site == "" || IsMaskedPluginValue(value) {
			continue
		}
		cookie := normalizeCookie(value)
		if cookie == "" {
			continue
		}
		fields := map[string]string{}
		if setting, err := settings.Get(ctx, siteCredentialsKey(site)); err == nil && setting != nil {
			_ = json.Unmarshal([]byte(setting.Value), &fields)
		}
		fields["cookie"] = cookie
		data, err := json.Marshal(fields)
		if err != nil {
			continue
		}
		_ = settings.Set(ctx, siteCredentialsKey(site), string(data))
	}
}

func (s *pluginService) TestAction(ctx context.Context, id, actionID string) error {
	if err := s.ensureBuiltin(ctx); err != nil {
		return err
	}
	a, ok := s.registry.LookupAction(id, actionID)
	if !ok {
		return ErrPluginNotFound
	}
	if !s.registry.Enabled(id) {
		return ErrPluginDisabled
	}
	tester, ok := a.(plugin.ActionTester)
	if !ok {
		return ErrPluginActionNotTestable
	}
	if err := tester.Test(ctx); err != nil {
		if errors.Is(err, plugin.ErrActionNotTestable) {
			return ErrPluginActionNotTestable
		}
		return err
	}
	return nil
}

// Contributions 各 surface 的界面贡献（只含已启用插件；丢弃/去重/默认 selection 都在注册表那层做完）。
func (s *pluginService) Contributions(ctx context.Context) map[plugin.Surface][]plugin.Contribution {
	// 启停位存在库里、只有 Catalog 那条链会装载。界面贡献是「打开页面就要对」的读，
	// 不能指望用户先点一次设置页：冷启动后直接进阅读页右键，也必须看到与库里一致的清单。
	// 两处 ensure 都是幂等的（补缺行 + 扫目录），失败不挡住读（退化成注册表默认值并留日志）。
	if s.plugins != nil {
		if err := s.ensureBuiltin(ctx); err != nil {
			logger.Warn("plugin contributions ensure builtin failed",
				"module", "service", "action", "contributions", "resource", "plugin", "result", "degraded", "error", err)
		}
	}
	s.ensureExternal(ctx)
	all := s.registry.AllContributions()
	if s.grants == nil {
		return all
	}
	// 声明 ≠ 授权：动作级 RequirePermissions 没授权的贡献不渲染（界面能点的才算数）；
	// 注入给前端的 item.Permissions 换成「声明 ∩ 已授权」的规范词（与 Views / AreaContributions 同一口径：
	// 裁空白、丢空、去重、蕴含按 permissionAllowed 判，空则 nil）—— 前端 bridge 用 new Set(permissions)
	// 精确匹配，带空白或没授权的词会让沙箱面板静默 permission denied / 越权。
	// 一次聚合里每个插件只查一次授权仓储：effectivePermissions 每调一次就是一次 s.grants.List。
	effectives := make(map[string]map[string]bool, len(all))
	for surface, items := range all {
		kept := items[:0]
		for _, item := range items {
			meta, ok := s.registry.Meta(item.Plugin)
			if !ok {
				continue
			}
			if meta.Builtin {
				// 内置插件随二进制分发：不做逐条授权，贡献原样下发（注册表已归一化）。
				kept = append(kept, item)
				continue
			}
			effective, cached := effectives[meta.ID]
			if !cached {
				effective = s.effectivePermissions(ctx, meta)
				effectives[meta.ID] = effective
			}
			if !permissionsSatisfiedBy(effective, item.RequirePermissions) {
				continue
			}
			// item 是值拷贝：改它的 Permissions 只影响这一条，不会串到注册表那份上。
			item.Permissions = grantedPermissionWords(effective, item.Permissions)
			kept = append(kept, item)
		}
		if len(kept) == 0 {
			delete(all, surface)
			continue
		}
		all[surface] = kept
	}
	return all
}

// invokeEntryLimit 一次直调最多补多少条条目明细（前端多选撑死几百条，取数不该跟着无限涨）。
const invokeEntryLimit = 100

// 权限名（Meta.Permissions 的合法值，只对外部插件生效）。
const (
	permEntriesRead  = "entries:read"
	permEntriesFull  = "entries:full"
	permEntriesWrite = "entries:write"
	permFeedsRead    = "feeds:read"
	permFeedsWrite   = "feeds:write"
	permFiltersRead  = "filters:read"
	permFiltersWrite = "filters:write"
	permFoldersWrite = "folders:write"
)

// findContribution 该插件是否在 surface 上声明了这个动作。
func findContribution(items []plugin.Contribution, surface plugin.Surface, actionID string) (plugin.Contribution, bool) {
	for _, item := range items {
		if item.Surface == surface && item.Action == actionID {
			return item, true
		}
	}
	return plugin.Contribution{}, false
}

// Invoke 界面直调一个插件动作（56-5）。
// 三道门：插件在不在/开没开 → 动作在不在 → 这个 surface 有没有声明它（界面能点的才算数）。
func (s *pluginService) Invoke(ctx context.Context, pluginID, actionID string, req plugin.InvokeRequest) (plugin.InvokeResult, error) {
	meta, ok := s.registry.Meta(pluginID)
	if !ok {
		return plugin.InvokeResult{}, ErrPluginNotFound
	}
	if !s.registry.Enabled(pluginID) {
		return plugin.InvokeResult{}, ErrPluginDisabled
	}
	action, ok := s.registry.LookupAction(pluginID, actionID)
	if !ok {
		return plugin.InvokeResult{}, ErrPluginActionNotFound
	}
	contribution, found := findContribution(s.registry.PluginContributions(pluginID), req.Surface, actionID)
	if !found {
		// K0 · F1：统一形状的区域贡献（宿主渲染）走同一条路，surface = area。
		areaItem, required, ok := findAreaContribution(s.registry.PluginAreaContributions(pluginID), req.Surface, actionID)
		if !ok {
			return plugin.InvokeResult{}, ErrPluginSurfaceUndeclared
		}
		contribution = plugin.Contribution{
			Plugin: pluginID, ID: areaItem.ID, Surface: req.Surface, Action: actionID,
			Selection: areaItem.Selection, RequirePermissions: required,
		}
	}
	// 声明 ≠ 授权：动作级要求的每个能力词都要在 plugin_grants 里被授过（K0 · F3）。
	if !meta.Builtin && s.grants != nil && !s.permissionsSatisfied(ctx, meta, contribution.RequirePermissions) {
		return plugin.InvokeResult{}, fmt.Errorf("%w: %s", ErrPluginCapabilityNotGranted, strings.Join(contribution.RequirePermissions, ", "))
	}
	if contribution.Selection != plugin.SelectionNone && req.Selection.IsEmpty() {
		return plugin.InvokeResult{}, ErrInvalid
	}
	invoker, ok := action.(plugin.Invoker)
	if !ok {
		return plugin.InvokeResult{}, ErrPluginActionNotInvokable
	}
	req.Plugin = pluginID
	req.Action = actionID
	req = s.enrichInvoke(ctx, meta, req)
	result, err := invoker.Invoke(ctx, req)
	if err == nil {
		// 导航回执：形状 / 长度边界 + 视图归属校验，越权 / 未知目标丢掉。
		result.Navigate = s.sanitizeNavigate(pluginID, result.Navigate)
		// hostOps（v2 §4.2/§4.3.1）：写操作不能在插件进程里做，宿主按白名单执行并回执。
		if result.Kind == invokeKindHostOps {
			return s.executeHostOps(ctx, contribution, result)
		}
		return result, nil
	}
	// 分类（56-34）：联系不上插件 → 502；插件答话但报错 → 4xx + 插件原话。
	if errors.Is(err, plugin.ErrTransport) {
		return result, fmt.Errorf("%w: %s", ErrPluginUnreachable, err.Error())
	}
	reason := strings.TrimPrefix(err.Error(), plugin.ErrPluginError.Error()+": ")
	if reason == "" {
		reason = err.Error()
	}
	return result, PluginActionError{Reason: reason}
}

// InvokeHostAction 宿主内部直调插件动作（不走 surface contribution 校验）。
// 用于插件只对宿主暴露的内部动作，例如内嵌登录安全验证代理（login.verify / login.resume）。
// 调用方必须已完成自己的权限校验（如登录验证会话 token / 插件 credentials 能力门禁）。
func (s *pluginService) InvokeHostAction(ctx context.Context, pluginID, actionID string, req plugin.InvokeRequest) (plugin.InvokeResult, error) {
	meta, ok := s.registry.Meta(pluginID)
	if !ok {
		return plugin.InvokeResult{}, ErrPluginNotFound
	}
	if !s.registry.Enabled(pluginID) {
		return plugin.InvokeResult{}, ErrPluginDisabled
	}
	action, ok := s.registry.LookupAction(pluginID, actionID)
	if !ok {
		return plugin.InvokeResult{}, ErrPluginActionNotFound
	}
	invoker, ok := action.(plugin.Invoker)
	if !ok {
		return plugin.InvokeResult{}, ErrPluginActionNotInvokable
	}
	req.Plugin = pluginID
	req.Action = actionID
	req = s.enrichInvoke(ctx, meta, req)
	result, err := invoker.Invoke(ctx, req)
	if err == nil {
		result.Navigate = s.sanitizeNavigate(pluginID, result.Navigate)
		return result, nil
	}
	if errors.Is(err, plugin.ErrTransport) {
		return result, fmt.Errorf("%w: %s", ErrPluginUnreachable, err.Error())
	}
	reason := strings.TrimPrefix(err.Error(), plugin.ErrPluginError.Error()+": ")
	if reason == "" {
		reason = err.Error()
	}
	return result, PluginActionError{Reason: reason}
}

// sanitizeNavigate 清洗动作回执里的导航目标：形状 / 空白 / 长度边界走 SDK 归一化；
// viewId 必须是本插件在注册表里声明过的视图（owner 归属校验），越权 / 未知视图丢掉这一项；
// 清洗后三类目标都空 ⇒ nil（视同没带导航）。entryId 不做归属校验：宿主选条目时按存在性回落。
func (s *pluginService) sanitizeNavigate(pluginID string, nav *plugin.NavigateTarget) *plugin.NavigateTarget {
	if nav == nil {
		return nil
	}
	normalized := plugin.NormalizeNavigateTarget(*nav)
	if normalized == nil {
		return nil
	}
	if normalized.ViewID != "" && !s.registryOwnsView(pluginID, normalized.ViewID) {
		normalized.ViewID = ""
		if normalized.EntryID == "" && !normalized.Settings {
			return nil
		}
	}
	return normalized
}

// registryOwnsView 判断某视图 id 是否归属指定插件（只认已启用清单里的条目）。
func (s *pluginService) registryOwnsView(pluginID, viewID string) bool {
	for _, view := range s.registry.AllViews() {
		if view.Plugin == pluginID && view.ID == viewID {
			return true
		}
	}
	return false
}

// enrichInvoke 按插件声明的权限补上下文（内置插件不裁剪，仍然补 —— 方便插件出文案）。
// 取不到的条目跳过并 warn：一条条目查不到不该让整个动作失败。
func (s *pluginService) enrichInvoke(ctx context.Context, meta plugin.Meta, req plugin.InvokeRequest) plugin.InvokeRequest {
	if s.entries == nil && s.feeds == nil && s.filters == nil && s.feedHost == nil {
		return req
	}
	// 声明 ≠ 授权（K0 · F3）：只有「声明 ∩ 已授权」的能力才补上下文。
	// 内置插件编译在宿主里，本来就是同一份信任域 ⇒ 不裁剪（effectivePermissions 里按 Builtin 放行）。
	// 权限是**分层**的：entries:full（含正文）天然蕴含 entries:read（标题/链接/摘要）——
	// 不这么算的话，只申请 full 的插件反而拿不到条目 —— 标注插件导出就因此拿不到正文。
	effective := s.effectivePermissions(ctx, meta)
	allowed := func(perm string) bool { return permissionAllowed(effective, perm) }

	if allowed(permEntriesRead) && s.entries != nil {
		ids := req.Selection.EntryIDs
		if len(ids) > invokeEntryLimit {
			logger.Warn("plugin invoke entry selection truncated",
				"module", "service", "action", "invoke", "resource", "plugin", "result", "partial",
				"plugin", meta.ID, "requested", len(ids), "limit", invokeEntryLimit)
			ids = ids[:invokeEntryLimit]
		}
		entries := make([]model.Entry, 0, len(ids))
		for _, id := range ids {
			entry, err := s.entries.GetByID(ctx, id)
			if err != nil {
				logger.Warn("plugin invoke entry lookup failed",
					"module", "service", "action", "invoke", "resource", "plugin", "result", "skipped",
					"plugin", meta.ID, "entry", id, "error", err)
				continue
			}
			if !allowed(permEntriesFull) {
				// 只有摘要权限：正文（含抓取后的可读正文）一律抹掉，其余字段保留。
				entry.Content = nil
				entry.ReadableContent = nil
			}
			entries = append(entries, entry)
		}
		req.Entries = entries
	}

	if allowed(permFeedsRead) {
		// 设置页的贡献（settings.section 旧轨 + settings.* 统一形状区域，K0 · F1）没有 selection：
		// 声明 feeds:read 时注入**全量 feeds**，否则这类贡献根本拿不到订阅。
		if isSettingsSurface(req.Surface) && s.feedHost != nil {
			// settings.section 动作没有 selection：声明 feeds:read 时注入**全量 feeds**（v2 §4.3.1 取数侧），
			// 供 RSSHub instance.preview/review 拿全部订阅产出 diff / 决策行。
			feeds, err := s.feedHost.List(ctx, nil)
			if err != nil {
				logger.Warn("plugin invoke full feeds list failed",
					"module", "service", "action", "invoke", "resource", "plugin", "result", "skipped",
					"plugin", meta.ID, "error", err)
			} else {
				req.Feeds = feeds
			}
		} else if s.feeds != nil {
			// 订阅来源有两种来路：调用方直接给了 feedIds（订阅右键），
			// 或者只给了 entryIds（条目右键）——后者要按条目的 FeedID 反推，
			// 否则插件拿不到来源名，推送正文会缺「来源 · 」那一段。
			feedIDs := make([]int64, 0, len(req.Selection.FeedIDs)+len(req.Entries))
			seenFeed := make(map[int64]bool, len(req.Selection.FeedIDs)+len(req.Entries))
			for _, id := range req.Selection.FeedIDs {
				if !seenFeed[id] {
					seenFeed[id] = true
					feedIDs = append(feedIDs, id)
				}
			}
			for _, entry := range req.Entries {
				if !seenFeed[entry.FeedID] {
					seenFeed[entry.FeedID] = true
					feedIDs = append(feedIDs, entry.FeedID)
				}
			}
			feeds := make([]model.Feed, 0, len(feedIDs))
			for _, id := range feedIDs {
				feed, err := s.feeds.GetByID(ctx, id)
				if err != nil {
					logger.Warn("plugin invoke feed lookup failed",
						"module", "service", "action", "invoke", "resource", "plugin", "result", "skipped",
						"plugin", meta.ID, "feed", id, "error", err)
					continue
				}
				feeds = append(feeds, feed)
			}
			req.Feeds = feeds
		}
	}

	if req.Surface == plugin.SurfaceSettingsSection && allowed(permFeedsRead) && s.feedStats != nil && len(req.Feeds) > 0 {
		// RSSHub review detail 要「源/目标各几条(★几条)」：按注入的 feed 逐条统计（与主树合并弹框同口径）。
		stats := make(map[string]plugin.FeedStat, len(req.Feeds))
		for _, feed := range req.Feeds {
			total, starred, err := s.feedStats.FeedEntryStats(ctx, feed.ID)
			if err != nil {
				logger.Warn("plugin invoke feed stats failed",
					"module", "service", "action", "invoke", "resource", "plugin", "result", "skipped",
					"plugin", meta.ID, "feed", feed.ID, "error", err)
				continue
			}
			stats[strconv.FormatInt(feed.ID, 10)] = plugin.FeedStat{Entries: int(total), Starred: int(starred)}
		}
		req.FeedStats = stats
	}

	if allowed(permFiltersRead) && s.filters != nil && req.Selection.FilterID != nil {
		filter, err := s.filters.GetByID(ctx, *req.Selection.FilterID)
		if err != nil {
			logger.Warn("plugin invoke filter lookup failed",
				"module", "service", "action", "invoke", "resource", "plugin", "result", "skipped",
				"plugin", meta.ID, "filter", *req.Selection.FilterID, "error", err)
		} else {
			req.Filter = &filter
		}
	}

	return req
}

// isSettingsSurface 这个 surface 是不是「设置页里的贡献」。
func isSettingsSurface(surface plugin.Surface) bool {
	return surface == plugin.SurfaceSettingsSection || strings.HasPrefix(string(surface), "settings.")
}

// invokeKindHostOps 是 hostOps 结果渲染方式的 Kind（v2 §4.2）。
const invokeKindHostOps = "hostOps"

// hostOp 是插件 hostOps 结果里的一条写操作（白名单：feed.updateUrl / feed.merge）。
// 字段形状与前端 HostOp 类型、插件返回 JSON 对齐。
type hostOp struct {
	Op           string `json:"op"`
	FeedID       int64  `json:"feedId,omitempty"`
	URL          string `json:"url,omitempty"`
	SourceFeedID int64  `json:"sourceFeedId,omitempty"`
	TargetFeedID int64  `json:"targetFeedId,omitempty"`
}

// hostOpsReceipt hostOps 执行回执：{ok,applied,errors}（前端据此展示每条成败）。
type hostOpsReceipt struct {
	OK      bool     `json:"ok"`
	Applied int      `json:"applied"`
	Errors  []string `json:"errors"`
}

// executeHostOps 在宿主侧执行插件返回的 hostOps 写操作（feed.updateUrl / feed.merge）。
// 权限门取命中 Contribution 的 RequirePermissions（动作级，§3.4/§4.3.1）：未声明 feeds:write 直接拒绝；
// 写能力必须由宿主 feed-service 执行，插件进程只出 JSON、绝不直接写库。
// 返回的 InvokeResult 仍是 Kind=hostOps，但 Payload 换成执行回执 {ok,applied,errors}。
func (s *pluginService) executeHostOps(ctx context.Context, contribution plugin.Contribution, result plugin.InvokeResult) (plugin.InvokeResult, error) {
	if s.feedHost == nil {
		return plugin.InvokeResult{}, ErrPluginHostOpsUnavailable
	}
	var payload struct {
		Ops []hostOp `json:"ops"`
	}
	if len(result.Payload) > 0 {
		if err := json.Unmarshal(result.Payload, &payload); err != nil {
			return plugin.InvokeResult{}, fmt.Errorf("%w: hostOps 载荷解析失败: %v", ErrInvalid, err)
		}
	}
	if !hasPermission(contribution.RequirePermissions, permFeedsWrite) {
		return plugin.InvokeResult{}, fmt.Errorf("%w: 动作 %s 未声明 %s", ErrPluginHostOpsForbidden, contribution.Action, permFeedsWrite)
	}
	applied := 0
	errs := make([]string, 0)
	for _, op := range payload.Ops {
		switch op.Op {
		case "feed.updateUrl":
			if op.FeedID <= 0 || strings.TrimSpace(op.URL) == "" {
				errs = append(errs, "feed.updateUrl: feedId/url 缺失")
				continue
			}
			if _, err := s.feedHost.UpdateURL(ctx, op.FeedID, op.URL); err != nil {
				errs = append(errs, fmt.Sprintf("feed.updateUrl(%d): %v", op.FeedID, err))
			} else {
				applied++
			}
		case "feed.merge":
			if op.SourceFeedID <= 0 || op.TargetFeedID <= 0 {
				errs = append(errs, "feed.merge: sourceFeedId/targetFeedId 缺失")
				continue
			}
			if _, err := s.feedHost.MergeInto(ctx, op.SourceFeedID, op.TargetFeedID); err != nil {
				errs = append(errs, fmt.Sprintf("feed.merge(%d→%d): %v", op.SourceFeedID, op.TargetFeedID, err))
			} else {
				applied++
			}
		default:
			errs = append(errs, fmt.Sprintf("未知 hostOps 操作: %s", op.Op))
		}
	}
	ok := len(errs) == 0
	raw, _ := json.Marshal(hostOpsReceipt{OK: ok, Applied: applied, Errors: errs})
	level := "success"
	if !ok {
		level = "error"
	}
	return plugin.InvokeResult{
		Kind: invokeKindHostOps, Payload: raw, Message: result.Message, Level: level, Refresh: []string{"feeds"},
	}, nil
}

// hasPermission 判断权限切片里是否含某权限（去空白，大小写敏感）。
func hasPermission(items []string, want string) bool {
	for _, item := range items {
		if strings.TrimSpace(item) == want {
			return true
		}
	}
	return false
}

// PluginIDByDataToken 用插件进程的 token 换它的插件 id（56-32 单库数据通道）。
// 不在 PluginService 接口里：只有真实现有宿主，mock 不需要它。
func (s *pluginService) PluginIDByDataToken(token string) (string, bool) {
	if s.host == nil {
		return "", false
	}
	return s.host.PluginIDByToken(token)
}
