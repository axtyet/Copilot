package main

import (
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/http"
	"net/http/pprof"
	"os"
	"os/signal"
	"path/filepath"
	"strconv"
	"sync"
	"syscall"
	"time"

	"github.com/kue02/krss/sdk/plugin"
	"krss/backend/internal/config"
	"krss/backend/internal/db"
	"krss/backend/internal/handler"
	transport "krss/backend/internal/http"
	"krss/backend/internal/repository"
	"krss/backend/internal/scheduler"
	"krss/backend/internal/selfupdate"
	"krss/backend/internal/service"
	"krss/backend/internal/service/ai"
	"krss/backend/internal/service/anubis"
	"krss/backend/pkg/logger"
	"krss/backend/pkg/network"
	"krss/backend/pkg/snowflake"
)

// @title Krss API
// @version 1.0
// @description This is a modern RSS reader API.
// @BasePath /api
func main() {
	// 打包脚本 / 容器引导器自检 / 更新器包自检都用这条输出当「版本身份」的单一真相源。
	if len(os.Args) > 1 && (os.Args[1] == "--version" || os.Args[1] == "-version") {
		printVersion()
		return
	}

	// 宿主 re-exec 包装进程：被 KRSS_PLUGIN_WRAP 标记拉起时，先收紧 rlimit 再 exec 成插件
	// （见 service 包 plugin_wrap.go / docs/plugins/security.md §2.4）。这条分支不碰数据库、
	// 不初始化服务，正常 server 启动 / 测试运行不受影响。
	if service.WrapperEnabled() {
		service.RunPluginWrapper()
		return
	}

	cfg := config.Load()

	logger.Init(logger.ParseLevel(cfg.LogLevel))

	if err := snowflake.Init(1); err != nil {
		logger.Error("init snowflake", "error", err)
		os.Exit(1)
	}

	dbConn, err := db.Open(cfg.DBPath)
	if err != nil {
		var tooNew *db.SchemaTooNewError
		if errors.As(err, &tooNew) {
			// 库被更新的版本迁移过（典型：从开发版切回旧稳定版）：拒绝启动，交给引导器回滚并恢复备份。
			logger.Error("database schema is newer than this binary supports; restore the update backup and retry", "error", err)
		} else {
			logger.Error("open database", "error", err)
		}
		os.Exit(1)
	}
	defer dbConn.Close()

	folderRepo := repository.NewFolderRepository(dbConn)
	feedRepo := repository.NewFeedRepository(dbConn)
	entryRepo := repository.NewEntryRepository(dbConn)
	settingsRepo := repository.NewSettingsRepository(dbConn)
	// 推荐隐式反馈（曝光 / 停留）、受控标签库（迁移 95）。
	recommendationRepo := repository.NewRecommendationRepository(dbConn)
	recommendConstraintRepo := repository.NewRecommendConstraintRepository(dbConn)
	profileHistoryRepo := repository.NewProfileHistoryRepository(dbConn)
	tagRepo := repository.NewTagRepository(dbConn)
	aiSummaryRepo := repository.NewAISummaryRepository(dbConn)
	aiTranslationRepo := repository.NewAITranslationRepository(dbConn)
	aiListTranslationRepo := repository.NewAIListTranslationRepository(dbConn)
	aiEntryBriefRepo := repository.NewAIEntryBriefRepository(dbConn)
	// 条目 AI 质量打分（issue #12，迁移 46）
	aiQualityRepo := repository.NewEntryAIQualityRepository(dbConn)
	// 阅读判定层 v1（迁移 50）：条目阅读判定记录仓储。
	decisionRepo := repository.NewEntryAIDecisionRepository(dbConn)
	domainRateLimitRepo := repository.NewDomainRateLimitRepository(dbConn)
	filterRepo := repository.NewFilterRepository(dbConn)
	mcpServerRepo := repository.NewMCPServerRepository(dbConn)

	// Initialize rate limiter with stored setting
	initialRateLimit := ai.DefaultRateLimit
	if setting, err := settingsRepo.Get(context.Background(), "ai.rate_limit"); err == nil && setting != nil {
		var val int
		fmt.Sscanf(setting.Value, "%d", &val)
		if val > 0 {
			initialRateLimit = val
		}
	}
	rateLimiter := ai.NewRateLimiter(initialRateLimit)

	settingsService := service.NewSettingsService(settingsRepo, rateLimiter)

	// 代理按来源生效（14 批）：解析「订阅 → 文件夹父级链 → 全局」的生效代理。
	// 先建它，再装到 ClientFactory 上 —— 抓取/图标/正文/免费翻译都按来源取。
	// 50 批 2.2：智能档的域记忆（proxy_domain_memory，迁移 29）接给两边 ——
	// 解析器用它编码 smart: 前缀，传输层用它学习/查询。
	domainMemoryRepo := repository.NewProxyDomainMemoryRepository(dbConn)
	// 代理作用域（迁移 45）：域名级规则不依赖订阅，媒体/插件/主题仓库等无 feedID 路径也按域名生效。
	proxyRuleRepo := repository.NewProxyRuleRepository(dbConn)
	proxySourceService := service.NewProxySourceService(feedRepo, folderRepo, settingsService).
		WithDomainMemory(domainMemoryRepo).
		WithRules(proxyRuleRepo)

	// Initialize client factory for proxy and IP stack support
	clientFactory := network.NewClientFactory(settingsService, settingsService).WithSourceProxy(proxySourceService).WithDomainMemory(newNetworkDomainMemory(domainMemoryRepo))
	// 设置页「测试连接 / 探测模型」也走同一套代理（受 ai.use_proxy 控制）。
	settingsService.SetClientFactory(clientFactory)

	// Initialize Anubis solver for bypassing Anubis protection
	anubisStore := anubis.NewStore(settingsRepo)
	anubisSolver := anubis.NewSolver(clientFactory, anubisStore)

	// 插件注册表（55 批）：内置插件在各自 init() 注册进 plugin.Default。
	// iconService 要靠它收集 FeedIconProvider（GitHub 头像），所以在构造 iconService 之前先取默认注册表。
	pluginRegistry := plugin.Default

	iconService := service.NewIconService(cfg.DataDir, feedRepo, clientFactory, anubisSolver, service.WithPluginRegistry(pluginRegistry))
	fontService := service.NewFontService(cfg.DataDir)

	folderService := service.NewFolderService(folderRepo, feedRepo)
	// 插件注册表（55 批）已在上方取好 plugin.Default；启停记录在下方 Catalog 时覆盖默认值。
	// 规则引擎要拿它派发「插件动作」（推送 = bark 插件的 notify），所以注册表在本函数里始终可用 ——
	// 55-13 起本体不再有推送实现，注册表没接上就等于规则里的推送静默不执行。
	pluginRepo := repository.NewPluginRepository(dbConn)
	// 插件专属数据（56-19，迁移 34）：插件存自己东西的地方，一张三段式 KV 表。
	pluginDataRepo := repository.NewPluginDataRepository(dbConn)
	// 异步任务（P4-3，迁移 78）：插件后台任务记录。
	pluginTaskRepo := repository.NewPluginTaskRepository(dbConn)
	// K0 · F3 声明 ≠ 授权：逐条授权存在 plugin_grants（迁移 51）。接上之后
	// 「老库首次跑 K0 播种一次、新装插件默认全关」才生效。
	pluginGrantRepo := repository.NewPluginGrantRepository(dbConn)
	// 受控私网：用户显式新增放行主机存在 plugin_net_user_hosts（迁移 82）。
	pluginNetHostRepo := repository.NewPluginNetHostRepository(dbConn)
	// 规则引擎：抓取入库之后跑，只改条目上的标记（muted / read / starred / auto-translate）。
	// 本项目有两条入库路径（新订阅首次抓取、刷新），两条都要过规则，所以先建它再注入。
	// AI 与 webhook 是 P2/P3 动作的依赖：AI 供「AI 条件」与「自然语言建规则」，
	// webhook 用统一的网络层（继承代理设置）出网投递（所以 aiService 得先于它建好）。
	aiService := service.NewAIServiceWithFeedContext(aiSummaryRepo, aiTranslationRepo, aiListTranslationRepo, settingsRepo, rateLimiter, entryRepo, feedRepo, clientFactory).
		WithEntryBriefRepository(aiEntryBriefRepo).
		WithRouteResolver(proxySourceService).
		SetClientFactory(clientFactory)
	webhookClient := clientFactory.NewHTTPClient(context.Background(), 15*time.Second)
	filterService := service.NewFilterService(service.FilterServiceDeps{
		Filters: filterRepo,
		Entries: entryRepo,
		Feeds:   feedRepo,
		Folders: folderRepo,
		AI:      aiService,
		Webhook: service.NewHTTPWebhookSender(webhookClient),
		Plugins: pluginRegistry,
		Quality: aiQualityRepo,
	})
	// MCP（16 批入向 / 17 批出向）共用同一套协议底座 internal/service/mcp。
	mcpService := service.NewMCPService(mcpServerRepo, settingsService, clientFactory, aiService)
	// 入库后自动质量打分（issue #12 阶段二）：复用 JudgeQuality + 落库逻辑，异步、不阻塞入库。
	// 只有 qualityAutoScore=true 且质量打分场景能解析到可用提供商时才会真的打分（见 quality_service.go）。
	qualityAutoScorer := service.NewQualityAutoScorer(aiService, aiQualityRepo, entryRepo, settingsService, entryRepo).
		// 重打分时读订阅级开关（判断该订阅是否启用自动打分）。
		WithFeedGetter(feedRepo).
		// 打分完成后补跑含 ai_quality_* 条件的规则动作（入库时未打分不命中，异步打分后补跑）。
		WithQualityRuleReapplier(filterService)
	// 阅读判定层 v1：入库后异步阅读判定 + 手动重判；场景未就绪 / 画像为空时 fail open。
	tagService := service.NewTagService(tagRepo)
	decisionScorer := service.NewReadingDecisionScorer(aiService, decisionRepo, entryRepo, settingsService, entryRepo).
		WithTagSink(tagService)
	// P4-5 流水线编排器：两条入库路径（feedService / refreshService）共用同一个。
	pipelineRunner := service.NewPipelineRunner(pluginRegistry)
	// 宿主事件总线（entry.created / refresh.done / filter.matched）：异步投递、超时隔离。
	eventBus := service.NewPluginEventBus(pluginRegistry)
	eventBus.Start()
	service.SetPluginEventBus(eventBus)
	// P4-3 异步任务调度器 + P4-4 Provider 注册表宿主侧。
	taskManager := service.NewTaskManager(pluginRegistry, pluginTaskRepo)
	// §2.6 周期任务调度器：按插件自报 TaskSchedule 自动提交后台任务。
	taskScheduler := service.NewPluginTaskScheduler(pluginRegistry, taskManager, pluginTaskRepo)
	providerService := service.NewProviderService(pluginRegistry, settingsRepo)
	// 语义检索（issue #23）：sqlite-vec 向量索引 + embedding 后台 worker + 语义搜索 / 找相似。
	// 出网客户端复用 aiService 的代理口径；未在 AI 设置里选 embedding 模型时回退选中的 embedding 插件 Provider。
	embeddingRepo := repository.NewEmbeddingRepository(dbConn)
	var embeddingHTTPClientFor func(ctx context.Context, baseURL string) *http.Client
	if provider, ok := aiService.(interface {
		EmbeddingHTTPClient(context.Context, string) *http.Client
	}); ok {
		embeddingHTTPClientFor = provider.EmbeddingHTTPClient
	}
	embeddingService := service.NewEmbeddingService(service.EmbeddingServiceDeps{
		Repo:          embeddingRepo,
		Entries:       entryRepo,
		Settings:      settingsRepo,
		Summaries:     aiSummaryRepo,
		HTTPClientFor: embeddingHTTPClientFor,
	})
	// 条目正文 / 摘要变化后重算向量（readability_service / ai_service 里的钩子）。
	service.SetEntryEmbeddingReindexer(func(_ context.Context, entryID int64) {
		embeddingService.EnqueueEntryIDs([]int64{entryID})
	})
	feedService := service.NewFeedService(feedRepo, folderRepo, entryRepo, iconService, settingsService, clientFactory, anubisSolver, filterService, mcpService).
		WithQualityAutoScorer(qualityAutoScorer).
		WithReadingDecisionScorer(decisionScorer).
		WithPipeline(pipelineRunner)
	// 语义检索（issue #23）：入库路径投递向量化队列。用可选能力断言接线，
	// 避免把 setter 塞进 FeedService / RefreshService 接口（测试 stub / mock 不用跟着改）。
	if setter, ok := feedService.(interface {
		WithEmbeddingEnqueuer(service.EntryEmbeddingEnqueuer) service.FeedService
	}); ok {
		feedService = setter.WithEmbeddingEnqueuer(embeddingService)
	}
	// 条目列表要能按「保存筛选视图」（filters.kind = view）筛，所以 entryService 也拿到 filterRepo；
	// 55-21：条目详情读取走插件阅读期处理（注册表没接上 = 老行为，原样返回）。
	// 推荐视图 v1：候选过滤 + 打分 + 多样性 rerank + 理由生成。
	recommendService := service.NewRecommendService(entryRepo, decisionRepo, settingsService)
	if configurable, ok := recommendService.(interface {
		WithRecommendationRepository(repository.RecommendationRepository) service.RecommendService
		WithQualityRepository(repository.EntryAIQualityRepository) service.RecommendService
		WithTagRepository(repository.TagRepository) service.RecommendService
		WithConstraints(service.RecommendConstraintMatcher) service.RecommendService
	}); ok {
		configurable.WithRecommendationRepository(recommendationRepo)
		configurable.WithQualityRepository(aiQualityRepo)
		configurable.WithTagRepository(tagRepo)
		configurable.WithConstraints(recommendConstraintRepo)
	}
	recommendationSignals := service.NewRecommendationSignalService(recommendationRepo, entryRepo)
	entryService := service.NewEntryService(entryRepo, feedRepo, folderRepo, filterRepo).
		WithPlugins(pluginRegistry).
		// P4-5：阅读期 entry.enrich 阶段并入读路径。
		WithPipeline(pipelineRunner).
		// 1123：清理缓存时按可配置的保留期决定删哪些、墓碑留多久。
		WithCacheSettings(settingsService).
		// 阶段二：筛选视图里质量类字段的求值来源。
		WithAIQuality(aiQualityRepo)
	readabilityService := service.NewReadabilityService(entryRepo, clientFactory, anubisSolver).
		// 55-24：阅读模式正文抽取先问插件（由插件接管的站点）。
		WithPlugins(pluginRegistry).
		// P4-5：extract 阶段插件清洗 / 改写阅读模式正文。
		WithPipeline(pipelineRunner)
	domainRateLimitService := service.NewDomainRateLimitService(domainRateLimitRepo)
	refreshService := service.NewRefreshService(feedRepo, entryRepo, settingsService, iconService, clientFactory, anubisSolver, domainRateLimitService, filterService, mcpService).
		// 55-17：抓取失败分类走插件链（RSSHub 错误页归类在 rsshub 插件里）。
		WithPlugins(pluginRegistry).
		// P4-5：入库前 enrich / classify 阶段。
		WithPipeline(pipelineRunner).
		// 阶段二：入库后自动质量打分。
		WithQualityAutoScorer(qualityAutoScorer).
		// 阅读判定层 v1：入库后异步阅读判定。
		WithReadingDecisionScorer(decisionScorer)
	if setter, ok := refreshService.(interface {
		WithEmbeddingEnqueuer(service.EntryEmbeddingEnqueuer) service.RefreshService
	}); ok {
		refreshService = setter.WithEmbeddingEnqueuer(embeddingService)
	}
	opmlService := service.NewOPMLService(folderService, feedService, refreshService, iconService, folderRepo, feedRepo)

	// 代理媒体磁盘缓存（50-2）：图片/音视频取过一次就落盘，第二次起不再出网。
	// 缓存在 $KRSS_DATA_DIR/proxy-cache，上限可用 KRSS_MEDIA_CACHE_MB 调（默认 512MB）。
	proxyService := service.NewProxyService(clientFactory, anubisSolver).
		WithMediaCache(filepath.Join(cfg.DataDir, "proxy-cache"), mediaCacheBytes())
	authService := service.NewAuthService(settingsRepo)

	folderHandler := handler.NewFolderHandler(folderService, proxySourceService)
	feedHandler := handler.NewFeedHandler(feedService, refreshService, proxySourceService)
	entryHandler := handler.NewEntryHandler(entryService, readabilityService, qualityAutoScorer).
		WithRecommend(recommendService).
		WithEmbedding(embeddingService).
		WithRecommendationSignals(recommendationSignals)
	importTaskService := service.NewImportTaskService()
	opmlHandler := handler.NewOPMLHandler(opmlService, importTaskService)
	iconHandler := handler.NewIconHandler(iconService)
	fontHandler := handler.NewFontHandler(fontService)
	bilibiliPlayService := service.NewBilibiliPlayService(settingsRepo, clientFactory)
	proxyHandler := handler.NewProxyHandler(proxyService, handler.WithBilibiliPlay(bilibiliPlayService))
	settingsHandler := handler.NewSettingsHandler(settingsService, clientFactory, proxySourceService)
	proxySourceHandler := handler.NewProxySourceHandler(proxySourceService)
	proxyRuleService := service.NewProxyRuleService(proxyRuleRepo)
	proxyRuleHandler := handler.NewProxyRuleHandler(proxyRuleService)
	aiHandler := handler.NewAIHandler(aiService).WithEmbedding(embeddingService)
	aiQualityHandler := handler.NewAIQualityHandler(aiService, aiQualityRepo, entryRepo)
	// 推荐视图 v1 · P：行为偏好归纳器（rescore 入队前 best-effort 调一次）。
	profileLearner := service.NewProfileLearner(settingsService, entryRepo, aiService)
	if withHistory, ok := profileLearner.(interface {
		WithHistoryRepository(repository.ProfileHistoryRepository) service.ProfileLearner
	}); ok {
		profileLearner = withHistory.WithHistoryRepository(profileHistoryRepo)
	}
	entryHandler.WithProfileLearner(profileLearner)
	aiDecisionHandler := handler.NewAIDecisionHandler(settingsService, decisionRepo, decisionScorer)
	aiDecisionHandler.SetProfileLearner(profileLearner)
	constraintTagResolver := &constraintTagLookup{repo: tagRepo}
	recommendConstraintsService := service.NewRecommendConstraintsService(recommendConstraintRepo, entryRepo, feedRepo, constraintTagResolver)
	authHandler := handler.NewAuthHandler(authService)
	domainRateLimitHandler := handler.NewDomainRateLimitHandler(domainRateLimitService)
	filterHandler := handler.NewFilterHandler(filterService)
	tagHandler := handler.NewTagHandler(tagService, entryRepo)
	mcpOutboundService := service.NewMCPOutboundService(settingsRepo, entryService, feedRepo, folderRepo).
		WithWriteDependencies(feedService, refreshService, filterService, aiService)
	// 语义检索（issue #23）：search_semantic 工具依赖；同样用可选能力断言接线，不扩 MCPOutboundService 接口。
	if withEmbedding, ok := mcpOutboundService.(interface {
		WithEmbedding(service.EmbeddingService) service.MCPOutboundService
	}); ok {
		mcpOutboundService = withEmbedding.WithEmbedding(embeddingService)
	}
	mcpHandler := handler.NewMCPHandler(mcpService, mcpOutboundService)
	mcpEndpointHandler := handler.NewMCPEndpointHandler(mcpOutboundService)

	// 插件模块（55 批）：注册表与 bark 装配已在规则引擎之前完成（见 filterService 上方），
	// 这里只把外部插件宿主接上。
	// 外部插件宿主（55-7b）：$KRSS_DATA_DIR/plugins/<id>/ = manifest + 可执行，不重启即装即用。
	pluginHost := service.NewPluginHost(pluginRegistry, pluginRepo, filepath.Join(cfg.DataDir, "plugins"),
		service.WithPluginAPIBase(pluginAPIBase(cfg.Addr)),
		service.WithPluginDataDir(cfg.DataDir),
		// remote.access 等权限词的 spawn 前门禁：未授权的远程访问插件不走放松沙箱 / rlimit。
		service.WithHostGrantRepo(pluginGrantRepo))
	// 每 5s 扫一次插件目录（不上 fsnotify）：丢个文件夹进去，5s 内就发现并拉起。
	pluginWatchCtx, pluginWatchCancel := context.WithCancel(context.Background())
	pluginHost.Watch(pluginWatchCtx, 5*time.Second)
	// 站点共享凭证由下方与收藏视图一起装配（需要 pluginHost/pluginService，而插件服务又要读它），
	// 用闭包延迟取，破初始化环。
	var siteCredentialService service.SiteCredentialService
	// 收藏仓储先于插件服务创建：收藏详情评论目标（favorite:<id>）按收藏原站 URL 匹配评论来源。
	favoriteRepo := repository.NewFavoriteRepository(dbConn)
	favoriteAIRepo := repository.NewFavoriteAIRepository(dbConn)
	pluginService := service.NewPluginService(pluginRegistry, pluginRepo, settingsRepo,
		service.WithPluginHost(pluginHost),
		// 界面直调（56-5）要按选择补条目/订阅/规则明细；只读 GetByID，走现成仓储。
		service.WithInvokeRepos(entryRepo, feedRepo, filterRepo),
		// settings 动作全量 feeds 注入 + hostOps（feed.updateUrl/feed.merge）写执行（契约 v2 §4.3.1）。
		service.WithPluginFeedHost(feedService),
		// settings 动作按 feed id 填条目数/星标数（RSSHub review detail 展示，契约 v2 §4）。
		service.WithPluginFeedStats(entryRepo),
		// 插件专属数据（56-19）：/api/plugins/:id/data/... 的存储。
		service.WithPluginDataRepo(pluginDataRepo),
		// K0 · F3 声明 ≠ 授权：能力词与出网域名逐条授权（plugin_grants，迁移 51）。
		service.WithPluginGrantRepo(pluginGrantRepo),
		// 受控私网：用户显式放行主机（plugin_net_user_hosts，迁移 82）。
		service.WithPluginNetHostRepo(pluginNetHostRepo),
		// P4-3 异步任务调度器；P4-4 Provider 注册表；P4-5 流水线编排器。
		service.WithTaskManager(taskManager),
		service.WithProviderService(providerService),
		service.WithPipelineRunner(pipelineRunner),
		// 评论插件代抓复用统一出网客户端：按条目所属订阅解析代理（订阅→文件夹→全局，含智能档）。
		service.WithPluginNetOutboundClient(clientFactory),
		// 收藏详情评论区：favorite:<id> 解析收藏原站 URL（与条目共用同一套 provider 匹配）。
		service.WithFavoriteCommentReader(favoriteRepo),
		// 站点共享凭证（契约 v2）：/plugins/:id/credentials 按 manifest.credentialSites 出参。
		service.WithSiteCredentialsProvider(func() service.SiteCredentialService { return siteCredentialService }),
		// 插件设置保存后，若该插件是已启用的 FeedIconProvider（如 GitHub 头像主头像切换），
		// 立即重算被认领订阅的主图标 / 小徽标，保存返回时前端刷新订阅就能看到新头像。
		service.WithPluginSettingsChanged(func(ctx context.Context, pluginID string) {
			isIconProvider := false
			for _, np := range pluginRegistry.FeedIconProviders() {
				if np.PluginID == pluginID {
					isIconProvider = true
					break
				}
			}
			if !isIconProvider {
				return
			}
			// 刷新不应被保存请求的取消信号打断；给 30 秒预算覆盖首次下载 / 多订阅回填，
			// 单张图标下载超时（10s）由 iconService 自行兜底，不再出现「文件已落盘但 DB 写不进」。
			hctx, cancel := context.WithTimeout(context.WithoutCancel(ctx), 30*time.Second)
			defer cancel()
			_ = iconService.RefreshProviderIcons(hctx)
		}),
		// 通用宿主只读数据 API（/api/plugins/:id/host/*）：feeds/folders/filters/entries。
		service.WithPluginHostData(service.PluginHostDataDeps{
			Entries:   entryService,
			Folders:   folderRepo,
			Feeds:     feedRepo,
			Filters:   filterRepo,
			Recommend: recommendService,
			Embedding: embeddingService,
			Tags:      tagRepo,
			Settings:  settingsService,
		}),
		// 通用宿主写 API（/api/plugins/:id/host/*）：条目状态 / 订阅 / 文件夹 / 规则，复用现成业务服务。
		service.WithPluginHostWrite(service.PluginHostWriteDeps{
			Entries:    entryService,
			Feeds:      feedService,
			Folders:    folderService,
			FolderRepo: folderRepo,
			Filters:    filterService,
			Signals:    recommendationSignals,
		}))
	// 扩展点桥接（收藏来源 / MCP 工具 / 搜索来源）：收藏服务、MCP 出站、条目搜索懒取本桥接。
	// 未实现这些接口的插件不出现在枚举里；桥接未装配时消费方保持旧行为（零回归）。
	if extBridge, ok := pluginService.(service.PluginExtensionBridge); ok {
		service.SetPluginExtensionBridge(extBridge)
	}
	// 插件翻译通道（translate.text）：AI 设置里的插件翻译 Provider（如 DeepL）经通用能力派发调用。
	if invoker, ok := pluginService.(interface {
		InvokeCapability(ctx context.Context, pluginID, key string, payload json.RawMessage) (plugin.CapabilityResult, error)
	}); ok {
		service.SetPluginTextTranslator(service.NewPluginCapabilityTextTranslator(invoker.InvokeCapability))
		// P4-4 扩展类别：summary / quality / classify / asr / theme / notify 选中 Provider 通用派发。
		service.SetProviderInvoker(service.NewProviderInvoker(providerService, invoker.InvokeCapability))
	}
	// 翻译通道目录：当前可用插件翻译 Provider 清单（设置默认通道 / 展示名解析 / 可用性过滤共用）。
	if catalog, ok := pluginService.(service.PluginTranslateCatalog); ok {
		service.SetPluginTranslateCatalog(catalog)
	}
	// entryID → feedID 解析：翻译请求里带 feedId，供插件做条目级上下文 / 代理解析。
	if feeder, ok := pluginService.(interface {
		EntryFeedID(ctx context.Context, entryID int64) (int64, bool)
	}); ok {
		service.SetPluginTranslateEntryFeedLookup(feeder.EntryFeedID)
	}
	// P4-1 级联：条目批量删除 / 合并订阅删掉重复条目后，清掉残留的条目级插件数据。
	entryService.WithPluginDataCleaner(pluginService)
	feedService.WithPluginDataCleaner(pluginService)
	// 同步源（sync.source，插件化 Miniflux 地基）：消费选中的 sync.source provider 插件拉取订阅/条目，
	// 并把用户显式已读/星标操作经 outbox 回写；刷新链路与调度器都挂上它。
	pluginSyncRepo := repository.NewPluginSyncRepository(dbConn)
	syncSourceService := service.NewSyncSourceService(service.SyncSourceDeps{
		Plugins:   pluginService,
		Providers: providerService,
		Registry:  pluginRegistry,
		Settings:  settingsRepo,
		Sync:      pluginSyncRepo,
		Feeds:     feedRepo,
		Folders:   folderRepo,
		Entries:   entryRepo,
		Refresh:   refreshService,
		Icons:     iconService,
		Embedding: embeddingService,
	})
	// builder 原地改的是同一个 *entryService / *refreshService 实例（entryHandler 等早先已持有同一接口），
	// 这里不需要重新赋值（赋值反被 staticcheck 判为无效）。
	entryService.WithSyncSourceOutbox(syncSourceService)
	refreshService.WithSyncSource(syncSourceService)
	// 同步源托管订阅写网关：新增/编辑/删除托管订阅时先远端后本地（可选依赖，未接则本地行为不变）。
	if feedGateway, ok := syncSourceService.(service.SyncSourceFeedGateway); ok {
		feedService.WithSyncSourceFeedGateway(feedGateway)
	}
	if resolver, ok := syncSourceService.(service.FeedSyncSourceResolver); ok {
		feedHandler.WithFeedSyncSourceResolver(resolver)
	}
	syncSourceHandler := handler.NewSyncSourceHandler(syncSourceService)
	// Replaces 门禁：声明 core.readability 但未获授权的插件不接管正文抽取链路；
	// 未声明该替换的既有插件沿用旧行为，不受门禁影响。
	if replaceGate, ok := pluginService.(service.ReplaceGate); ok {
		readabilityService = readabilityService.WithReplaceGate(replaceGate)
	}
	// 评论插件已外部化：B 站播放器要读插件目录里的 bili_cookie（DB 里只剩旧版本残留）。
	// 启动即装载：表里没有的内置插件补进行（bark/rsshub 默认开 ⇒ 老实例行为零变化；demo 默认关），
	// 同时扫一遍插件目录把外部插件拉起来（Catalog 链上就带 ensureExternal）。
	if _, err := pluginService.Catalog(context.Background()); err != nil {
		logger.Error("init plugins", "error", err)
		os.Exit(1)
	}
	// P4-3：宿主重启后，上一进程残留的 queued/running 任务按孤儿收口（标记 failed）。
	taskManager.RecoverOrphans(context.Background())
	// §2.6：周期任务调度器随宿主启动，ctx 退出时 Stop 收尾。
	taskScheduler.Start()
	// 旧内置插件已迁到官方外部市场：升级用户原来启用的插件，在后台从市场补装成外部插件。
	// 失败只记日志（离线 / 未发布时不影响启动），下次启动会再试。
	if migrator, ok := pluginService.(interface {
		MigrateLegacyExternal(ctx context.Context)
	}); ok {
		go migrator.MigrateLegacyExternal(context.Background())
	}
	// Backfill icons for existing feeds (run in background)。
	// 必须放到插件注册表建好、Catalog 装载完启用状态之后再起：否则 GitHub 头像等 FeedIconProvider
	// 还没就绪，回填会先按通用 favicon 落盘，头像要等下一轮才补上。
	backfillCtx, cancelBackfill := context.WithCancel(context.Background())
	var backfillWG sync.WaitGroup
	backfillWG.Add(1)
	go func() {
		defer backfillWG.Done()
		if err := iconService.BackfillIcons(backfillCtx); err != nil && !errors.Is(err, context.Canceled) {
			logger.Warn("backfill icons", "error", err)
		}
	}()

	externalMemoryService := service.NewExternalMemoryService(providerService)
	if withUID, ok := externalMemoryService.(interface {
		WithUserIDSource(func(context.Context) string) service.ExternalMemoryService
	}); ok {
		withUID.WithUserIDSource(func(ctx context.Context) string {
			if setting, err := settingsRepo.Get(ctx, "user.username"); err == nil && setting != nil {
				return setting.Value
			}
			return ""
		})
	}
	if withMem, ok := recommendService.(interface {
		WithMemory(service.ExternalMemoryService) service.RecommendService
	}); ok {
		withMem.WithMemory(externalMemoryService)
	}
	recommendInsightHandler := handler.NewRecommendInsightHandler(recommendService, recommendConstraintsService, externalMemoryService, providerService)
	pluginHandler := handler.NewPluginHandler(pluginService)
	exportHandler := handler.NewExportHandler(service.NewExportService(settingsService))
	backupHandler := handler.NewBackupHandler(service.NewBackupService(folderRepo, feedRepo, settingsRepo, pluginRepo, mcpServerRepo, pluginDataRepo))
	// 检查自身更新 + 容器内自更新（通道选择 / 下载校验解包备份切换）。
	// 版本信息默认取 config.App*（ldflags 注入）；只有 entrypoint 注入 KRSS_UPDATE_MODE=managed 才允许自更新。
	updateService := service.NewUpdateService(clientFactory,
		service.WithUpdateSettingsRepo(settingsRepo),
		service.WithUpdateDataDir(cfg.DataDir),
		service.WithUpdateDB(dbConn),
		service.WithUpdateDBPath(cfg.DBPath),
		service.WithUpdateMode(cfg.UpdateMode),
		service.WithUpdateBaseURL(cfg.UpdateBaseURL),
		service.WithUpdateFeedURL(cfg.UpdateFeedURL),
		service.WithUpdateNonAPIEnabled(true),
		// 「使用代理下载」与状态里的代理可用性都读「设置 → 网络」里已启用的全局代理。
		service.WithUpdateProxyProvider(settingsService),
	)
	updateHandler := handler.NewUpdateHandler(updateService)
	// 播客字幕（issue #13）：RSS 内嵌 <podcast:transcript> 解析 + 云端/本地 ASR 生成。
	transcriptRepo := repository.NewPodcastTranscriptRepository(dbConn)
	transcriptService := service.NewPodcastTranscriptService(transcriptRepo, entryRepo, feedRepo, settingsRepo, clientFactory, cfg.DataDir, aiService)
	if err := transcriptService.RecoverStaleJobs(context.Background()); err != nil {
		logger.Warn("recover stale transcript jobs", "error", err)
	}
	podcastTranscriptHandler := handler.NewPodcastTranscriptHandler(transcriptService)

	// 统一站点凭证库（站点一对多账号 + site → 字段，供收藏同步/评论插件/播放器/设置凭证库共享）。
	siteCredentialService = service.NewSiteCredentialService(settingsRepo,
		service.WithSiteCredentialPluginHost(pluginHost),
		service.WithSiteCredentialPluginWriter(pluginService),
		service.WithSiteCredentialProfileResolver(service.NewHTTPSiteProfileResolver(clientFactory)),
		// 账号库变更（凭证库页替换/清除、切换默认账号、插件保存凭证）后，按插件当前选择
		// 回写插件设置里的 secret 字段；只影响映射到该站点、且没有单独选别的账号的插件。
		service.WithSiteCredentialAccountsChanged(func(ctx context.Context, site string) {
			if syncer, ok := pluginService.(interface {
				SyncPluginSettingsFromSiteCredentials(context.Context, string)
			}); ok {
				syncer.SyncPluginSettingsFromSiteCredentials(ctx, site)
			}
		}),
		// 打开凭证库前补扫现有插件设置：老用户升级后无需重新保存一次 API Key 就能在库里看到。
		service.WithSiteCredentialBeforeLibraryList(func(ctx context.Context) {
			if reconciler, ok := pluginService.(interface {
				ReconcilePluginCredentials(context.Context)
			}); ok {
				reconciler.ReconcilePluginCredentials(ctx)
			}
		}),
	)
	bilibiliPlayService.SetSiteCredential(siteCredentialService)
	favoriteService := service.FavoriteService(service.NewFavoriteService(favoriteRepo, settingsRepo, siteCredentialService, clientFactory).
		WithReadability(readabilityService).
		WithSiteProfileResolver(service.NewHTTPSiteProfileResolver(clientFactory)).
		WithAIService(aiService).
		WithFavoriteAIRepo(favoriteAIRepo).
		// 首次同步后自动后台补齐各收藏夹全部页（限速、风控冷却后自动续跑、重启后按持久化游标续拉）。
		WithAutoBackfill(backfillCtx))
	siteCredentialHandler := handler.NewSiteCredentialHandler(favoriteService)
	favoriteHandler := handler.NewFavoriteHandler(favoriteService)

	router := transport.NewRouter(folderHandler, feedHandler, entryHandler, opmlHandler, iconHandler, fontHandler, proxyHandler, settingsHandler, aiHandler, aiQualityHandler, aiDecisionHandler, authHandler, domainRateLimitHandler, filterHandler, proxySourceHandler, proxyRuleHandler, mcpHandler, mcpEndpointHandler, pluginHandler, exportHandler, backupHandler, updateHandler, podcastTranscriptHandler, siteCredentialHandler, favoriteHandler, authService, cfg.StaticDir, cfg.EnableSwagger, syncSourceHandler, tagHandler, recommendInsightHandler)
	pprofServer := startPprofServer(cfg.PprofAddr)

	// 定时刷新：间隔来自设置（设置 → 高级 → 拉取），每轮重新读一次 —— 改完下一轮生效，不用重启
	sched := scheduler.New(refreshService, func() time.Duration {
		fs, err := settingsService.GetFetchSettings(context.Background())
		if err != nil || fs == nil || fs.IntervalMinutes <= 0 {
			return 15 * time.Minute
		}
		return time.Duration(fs.IntervalMinutes) * time.Minute
	})
	// 每轮定时刷新 tick 之后触发一轮同步源同步（与全局刷新同一间隔）。
	sched.SetSyncSource(syncSourceService)
	sched.Start()
	// 语义检索后台 worker（入库队列消费 + pending 兜底扫描）：随进程启停。
	embeddingService.Start(context.Background())

	// Handle graceful shutdown
	go func() {
		sigCh := make(chan os.Signal, 1)
		signal.Notify(sigCh, syscall.SIGINT, syscall.SIGTERM)
		<-sigCh
		logger.Info("shutting down...")

		// Create a deadline for shutdown
		ctx, cancel := context.WithTimeout(context.Background(), 10*time.Second)
		defer cancel()

		sched.Stop()
		embeddingService.Stop()
		eventBus.Close()
		readabilityService.Close()
		proxyService.Close()
		// 外部插件子进程要跟着走（SIGTERM → 5s 宽限 → SIGKILL），不留孤儿进程。
		pluginWatchCancel()
		pluginHost.Stop()
		// P4-3：等在跑的后台任务收尾（关闭 base ctx，worker 随超时/取消退出）。
		taskScheduler.Stop()
		taskManager.Stop()
		cancelBackfill()
		if waiter, ok := favoriteService.(interface{ WaitAutoBackfill() }); ok {
			favDone := make(chan struct{})
			go func() {
				waiter.WaitAutoBackfill()
				close(favDone)
			}()
			select {
			case <-favDone:
			case <-ctx.Done():
				logger.Warn("favorite auto backfill stop timeout")
			}
		}

		// Wait for backfill task to exit within shutdown deadline.
		backfillDone := make(chan struct{})
		go func() {
			backfillWG.Wait()
			close(backfillDone)
		}()
		select {
		case <-backfillDone:
		case <-ctx.Done():
			logger.Warn("backfill stop timeout")
		}

		// 图标异步队列：停止接收新任务并等待在途任务退出（可重复调用）。
		iconService.Close()

		if pprofServer != nil {
			if err := pprofServer.Shutdown(ctx); err != nil {
				logger.Error("pprof shutdown", "module", "server", "action", "shutdown", "resource", "pprof", "result", "failed", "error", err)
			}
		}
		// Gracefully shutdown the HTTP server
		if err := router.Shutdown(ctx); err != nil {
			logger.Error("server shutdown", "error", err)
		}
	}()

	// 容器内自更新：引导器留下的 update-pending.env 要等「HTTP 监听成功」才算新版本启动成功。
	if cfg.UpdateMode == "managed" {
		go confirmSelfUpdateBoot(cfg.Addr, cfg.DataDir)
	}

	if err := router.Start(cfg.Addr); err != nil && !errors.Is(err, http.ErrServerClosed) {
		logger.Error("start server", "error", err)
		os.Exit(1)
	}

	logger.Info("server stopped")
}

// confirmSelfUpdateBoot 轮询拨号本机监听端口，拨通即 HTTP 服务已起来：
// 调用 selfupdate.MarkBootSuccess 删 pending、写 result=ok（状态回 idle）。
// 若新版本起不来，进程退出、容器重启后由 entrypoint 按 ATTEMPT>=1 回滚并恢复 DB 备份。
func confirmSelfUpdateBoot(addr, dataDir string) {
	_, port, err := net.SplitHostPort(addr)
	if err != nil || port == "" {
		logger.Warn("self-update boot confirm skipped: cannot parse listen address", "module", "server", "action", "self-update-confirm", "resource", "update", "result", "failed", "addr", addr, "error", err)
		return
	}
	target := net.JoinHostPort("127.0.0.1", port)
	deadline := time.Now().Add(60 * time.Second)
	for time.Now().Before(deadline) {
		conn, dialErr := net.DialTimeout("tcp", target, 500*time.Millisecond)
		if dialErr == nil {
			_ = conn.Close()
			selfupdate.MarkBootSuccess(dataDir)
			return
		}
		time.Sleep(200 * time.Millisecond)
	}
	logger.Warn("self-update boot confirm timed out waiting for server to listen", "module", "server", "action", "self-update-confirm", "resource", "update", "result", "failed", "addr", target)
}

// printVersion 输出一行 JSON：version / commit / builtAt / channel / schemaVersion。
// 打包脚本写 manifest.json、更新器解包后自检都以它为准；镜像里同一组字段写在种子目录的 meta.env。
func printVersion() {
	info := struct {
		Version       string `json:"version"`
		Commit        string `json:"commit"`
		BuiltAt       string `json:"builtAt"`
		Channel       string `json:"channel"`
		SchemaVersion int    `json:"schemaVersion"`
	}{
		Version:       config.AppVersion,
		Commit:        config.AppCommit,
		BuiltAt:       config.AppBuildTime,
		Channel:       config.AppChannel,
		SchemaVersion: db.SchemaVersion,
	}
	_ = json.NewEncoder(os.Stdout).Encode(info)
}

func startPprofServer(addr string) *http.Server {
	if addr == "" {
		return nil
	}

	mux := http.NewServeMux()
	mux.HandleFunc("/debug/pprof/", pprof.Index)
	mux.HandleFunc("/debug/pprof/cmdline", pprof.Cmdline)
	mux.HandleFunc("/debug/pprof/profile", pprof.Profile)
	mux.HandleFunc("/debug/pprof/symbol", pprof.Symbol)
	mux.HandleFunc("/debug/pprof/trace", pprof.Trace)

	server := &http.Server{
		Addr:              addr,
		Handler:           mux,
		ReadHeaderTimeout: 5 * time.Second,
	}

	go func() {
		logger.Info("pprof server started", "module", "server", "action", "start", "resource", "pprof", "result", "ok", "addr", addr)
		if err := server.ListenAndServe(); err != nil && !errors.Is(err, http.ErrServerClosed) {
			logger.Error("pprof server failed", "module", "server", "action", "start", "resource", "pprof", "result", "failed", "addr", addr, "error", err)
		}
	}()

	return server
}

// mediaCacheBytes 代理媒体缓存上限（KB→B），KRSS_MEDIA_CACHE_MB 可覆盖，默认 512MB。
func mediaCacheBytes() int64 {
	mb := int64(512)
	if raw := os.Getenv("KRSS_MEDIA_CACHE_MB"); raw != "" {
		if parsed, err := strconv.ParseInt(raw, 10, 64); err == nil && parsed > 0 {
			mb = parsed
		}
	}
	return mb << 20
}

// newNetworkDomainMemory 把仓储层的域记忆适配成 pkg/network 的形状（50 批 2.2）。
// 读写失败都不外抛：记忆只是优化，不能因为它影响抓取。
type networkDomainMemoryAdapter struct {
	repo repository.ProxyDomainMemoryRepository
}

func newNetworkDomainMemory(repo repository.ProxyDomainMemoryRepository) network.DomainMemory {
	return &networkDomainMemoryAdapter{repo: repo}
}

// 代理结论的过期重探采用指数退避：
//
//	第 0 次判定 → 30min 后重探；连续失败 1 次 → 1h；2 次 → 2h …… 封顶 24h。
//
// 为什么不是固定 30min：YouTube / X 这类「本来就只能走代理」的域，固定过期等于每 30 分钟
// 白等一次直连探测（4s）。退避后它们最终每天只探一次，成本可忽略；而偶尔被误记成 proxy
// 的国内域（如 B 站视频分片）第一次过期（30min）就能恢复直连。
// 直连结论不设过期（直连通了就是最优，没有重探的理由）。
const (
	proxyMemoryBaseRetryAfter = 30 * time.Minute
	proxyMemoryMaxRetryAfter  = 24 * time.Hour
)

func proxyMemoryTTL(retryCount int) time.Duration {
	if retryCount < 0 {
		retryCount = 0
	}
	ttl := proxyMemoryBaseRetryAfter
	for i := 0; i < retryCount && ttl < proxyMemoryMaxRetryAfter; i++ {
		ttl *= 2
	}
	if ttl > proxyMemoryMaxRetryAfter {
		ttl = proxyMemoryMaxRetryAfter
	}
	return ttl
}

func (a *networkDomainMemoryAdapter) MemoryModeFor(ctx context.Context, host string) (string, bool) {
	m, err := a.repo.Get(ctx, host)
	if err != nil || m == nil {
		return "", false
	}
	if m.Mode == "proxy" && !m.UpdatedAt.IsZero() && time.Since(m.UpdatedAt) > proxyMemoryTTL(m.RetryCount) {
		return "", false
	}
	return m.Mode, true
}

func (a *networkDomainMemoryAdapter) Remember(ctx context.Context, host, mode string) {
	// 已是 proxy 又记 proxy = 「过期重探直连仍失败」，累加退避次数；其余情况按新结论落库。
	if mode == "proxy" {
		if prev, err := a.repo.Get(ctx, host); err == nil && prev != nil && prev.Mode == "proxy" {
			if err := a.repo.RecordProxyRetry(ctx, host); err != nil {
				logger.Warn("proxy domain memory retry write failed", "module", "network", "action", "remember", "resource", "smart-proxy", "host", host, "error", err)
			}
			return
		}
	}
	if err := a.repo.Set(ctx, host, mode); err != nil {
		logger.Warn("proxy domain memory write failed", "module", "network", "action", "remember", "resource", "smart-proxy", "host", host, "error", err)
	}
}

// pluginAPIBase 把监听地址（":8082" / "0.0.0.0:8082"）翻成插件能连的基址 —— 插件在本机，
// 一律走 127.0.0.1，不跟着监听网卡走（否则 0.0.0.0 会变成不可连的地址）。
func pluginAPIBase(addr string) string {
	host, port, err := net.SplitHostPort(addr)
	if err != nil {
		return ""
	}
	if host == "" || host == "0.0.0.0" || host == "::" || host == "[::]" {
		host = "127.0.0.1"
	}
	return "http://" + net.JoinHostPort(host, port)
}

// constraintTagLookup 是少看约束服务对标签仓储的窄接口适配：支持按 id 或 slug/别名解析标签。
type constraintTagLookup struct {
	repo repository.TagRepository
}

func (a *constraintTagLookup) GetEntryTags(ctx context.Context, entryID int64) ([]repository.EntryTag, error) {
	m, err := a.repo.ListEntryTags(ctx, []int64{entryID})
	return m[entryID], err
}

func (a *constraintTagLookup) LookupTag(ctx context.Context, value string) (*repository.Tag, error) {
	if id, err := strconv.ParseInt(value, 10, 64); err == nil && id > 0 {
		t, err := a.repo.GetTag(ctx, id)
		if err != nil {
			return nil, err
		}
		return &t, nil
	}
	return a.repo.FindTagBySlugOrAlias(ctx, []string{value})
}
