import type { ContentType } from "./api";

export type AIProvider = "openai" | "anthropic" | "compatible" | "typesafe";

export type RequestOptions = Record<string, unknown>;

/** 一份保存好的 AI 提供商配置 */
export interface AIProviderConfig {
  id: string;
  name: string;
  provider: AIProvider;
  baseUrl: string;
  /**
   * 该提供商的默认模型 —— 「当前使用」是它时用它出请求；
   * 分场景只写到 provider:<id>（不带 #model）时也回落到它。
   */
  model: string;
  /**
   * 该提供商可用的模型库（通常含默认模型）。同一个提供商可能同时提供
   * 翻译、摘要等不同模型，分场景按 provider:<id>#<model> 从这里挑。
   * 老数据没有这个字段时按 [model] 兜底。
   */
  models?: string[];
  apiKey: string;
  requestOptions?: RequestOptions | null;
  /**
   * 合成占位标记（51 批 1）：用户从没配过提供商时后端合成的 default —— 不是真实配置。
   * 前端据此把「只剩占位」的状态显示成「无」；保存时后端会剥掉它，永不落库。
   */
  placeholder?: boolean;
}

export interface AISettings {
  provider: AIProvider;
  apiKey: string;
  baseUrl: string;
  model: string;
  requestOptions: RequestOptions;
  summaryLanguage: string;
  /** 旧的单值翻译通道（兼容用，始终等于 translateChannels 的第一个） */
  translateChannel: string;
  /** 翻译通道轮询列表（内置免 key 通道 + 插件翻译通道，顺序即轮询顺序）；空 = 不走通道，翻译直接用模型 */
  translateChannels: string[];
  /** 译文展示方式（issue #31）：translated=仅译文（默认）| bilingual=双语对照（一段原文一段译文） */
  translationDisplayMode?: "translated" | "bilingual";
  /** 免费通道失败时是否自动切回模型（默认开） */
  fallbackToModel: boolean;
  /** AI 调用是否走代理（遵循「网络」里配置的代理）；开=走代理，关=直连，默认关闭 */
  useProxy: boolean;
  autoTranslate: boolean;
  autoSummary: boolean;
  /** 条目页「一句话摘要」总开关（默认开；只在列表卡片显示） */
  entryBriefEnabled?: boolean;
  /** 获取全文后是否重新打分（issue #12）：用户主动抓全文后质量分会随正文重算，默认 true */
  qualityRescoreOnFullText: boolean;
  rateLimit: number;
  /** 已保存的提供商列表；上面的 provider/apiKey/... 始终等于当前使用的那一份 */
  providers?: AIProviderConfig[];
  activeProviderId?: string;
  /** 分场景模型覆盖：空 = 跟随当前使用；provider:<id>#<model> = 用该提供商下的指定模型；
   *  provider:<id>（旧）= 用该提供商的默认模型。
   *  翻译：free = 只用免费翻译通道；摘要：free = 免费翻译 + 本地规则，local = 只用本地规则 */
  sceneTranslate?: string;
  sceneSummary?: string;
  sceneAutomation?: string;
  /** 质量打分场景（issue #12）；仅此场景与「推荐 · 阅读判定」允许选 typesafe 提供商 */
  sceneQuality?: string;
  /** 推荐 · 画像生成场景：只走聊天补全（普通提供商）；空 = 跟随当前使用 */
  sceneRecommendProfile?: string;
  /** 推荐 · 阅读判定场景：只接受 typesafe（jev）提供商；空 = 不判定（不跟随当前使用） */
  sceneRecommendJudge?: string;
  /** 语义检索 · 向量化场景：只接受 openai / compatible 提供商；空 = 不启用（不跟随当前使用） */
  sceneEmbedding?: string;
  /** 语义检索参数（issue #23）：范围天数 / 条目上限 / 批量 / 文本截断字符数 / 前缀 / 最低相似度 */
  embeddingScopeDays?: number;
  embeddingMaxEntries?: number;
  embeddingBatchSize?: number;
  embeddingTextChars?: number;
  embeddingQueryPrefix?: string;
  embeddingDocPrefix?: string;
  embeddingMinSimilarity?: number;
}

/** GET /api/ai/embedding/status：语义检索索引状态（设置页状态卡） */
export interface EmbeddingStatus {
  configured: boolean;
  ready: boolean;
  source?: "ai" | "plugin" | string;
  providerName?: string;
  model?: string;
  dim: number;
  embedded: number;
  failed: number;
  pending: number;
  limitReached: boolean;
  needsRebuild: boolean;
  running: boolean;
  scopeDays: number;
  maxEntries: number;
  batchSize: number;
  textChars: number;
  queryPrefix: string;
  docPrefix: string;
  minSimilarity: number;
  lastError?: string;
  lastErrorAt?: string;
  reason?: string;
  message?: string;
}

export interface EmbeddingRebuildResult {
  queued: number;
  dim: number;
  model: string;
}

/** 单条条目的 AI 质量打分结果（issue #12） */
export interface EntryQualityItem {
  title: string;
  quality: number;
  category: string;
  isAd: boolean;
  adProb: number;
  isClickbait: boolean;
  clickbaitProb: number;
  confidence: number;
  model: string;
  providerName: string;
  error?: string;
  details?: EntryQualityDetails;
}

/** 打分明细：各维分/权重/整体档/证据，用于悬浮解释「为什么是这个分」。 */
export interface EntryQualityDetails {
  dimensions?: Record<string, number>;
  weights?: Record<string, number>;
  dimensionsMax?: number;
  weighted?: number;
  final?: number;
  overall?: number;
  overall_raw?: number;
  source?: string;
  confidence?: number;
  evidence?: string[];
  reason?: string;
  categoryEvidence?: {
    choice?: string;
    confidence?: number;
    probabilities?: Record<string, number>;
  };
  adEvidence?: { noul?: number; confidence?: number };
  clickbaitEvidence?: { noul?: number; confidence?: number };
}

/** GET /api/ai/quality/labels 与批量打分接口的返回：entryId(字符串) → 结果 */
export interface EntryQualityItemsResponse {
  items: Record<string, EntryQualityItem>;
}

/** GET /api/ai/quality/history?limit=N 的一条：已打过分的条目 + 所属订阅 + 最近一次打分时间 */
export interface QualityHistoryEntry {
  entryId: string;
  entry: EntryQualityItem;
  feedId?: string;
  feed?: string;
  scoredAt?: string;
}

/** GET /api/ai/quality/history?limit=N 的返回：按最近一次打分时间倒序 */
export interface QualityHistoryResponse {
  scored: QualityHistoryEntry[];
}

export interface AITestRequest {
  provider: AIProvider;
  apiKey: string;
  baseUrl: string;
  model: string;
  requestOptions: RequestOptions;
}

export interface AITestResponse {
  success: boolean;
  message?: string;
  error?: string;
}

export interface GeneralSettings {
  fallbackUserAgent: string;
  autoReadability: boolean;
  exportDir?: string;
  markReadOnScroll: boolean;
  // 55-18：RSSHub 实例地址 / ACCESS_KEY 已搬进 rsshub 插件（GET/PUT /api/plugins/rsshub/settings）
}

export type ProxyType = "http" | "socks5";

export type IPStack = "default" | "ipv4" | "ipv6";

export interface NetworkSettings {
  enabled: boolean;
  type: ProxyType;
  host: string;
  port: number;
  username: string;
  password: string;
  ipStack: IPStack;
  /** 全局代理模式（50 批 2.2）：proxy = 全走代理（旧行为，默认）；smart = 先直连不通再代理 + 按域记忆 */
  mode: "proxy" | "smart";
}

export interface NetworkTestRequest {
  enabled: boolean;
  type: ProxyType;
  host: string;
  port: number;
  username: string;
  password: string;
  /** 14 批：按来源试 —— 传了就忽略上面手填那份，改成测这个来源实际生效的代理 */
  feedId?: string;
  folderId?: string;
}

export interface NetworkTestResponse {
  success: boolean;
  message?: string;
  error?: string;
}

export interface DomainRateLimit {
  id: string;
  host: string;
  intervalSeconds: number;
}

export interface DomainRateLimitListResponse {
  items: DomainRateLimit[];
}

/** 设置 → 外观「分类视图」里可排序/隐藏的一级视图：六种内容类型 + 收藏 + 推荐 + 全部。 */
export type AppearanceViewType =
  | ContentType
  | "favorites"
  | "recommended"
  | "allview";

export interface AppearanceSettings {
  contentTypes: AppearanceViewType[];
}

/** 拉取设置（11-20）：定时频率 / 全局并发 / 同主机并发 / 单源超时 */
export interface FetchSettings {
  intervalMinutes: number;
  concurrency: number;
  perHostConcurrency: number;
  timeoutSeconds: number;
}

/**
 * 缓存设置：清理文章缓存时只删「最近阅读/更新时间早于 entryRetentionDays 天」的已读未收藏文章
 * （0 = 全部清理）；被清理的文章在 tombstoneRetentionDays 天内刷新也不会重新入库
 * （0 = 永久保留）。
 */
export interface CacheSettings {
  entryRetentionDays: number;
  tombstoneRetentionDays: number;
}

// ---------- 21 批（2026-09-18）：界面设置整包 + 设置导出/导入 ----------

/**
 * 界面设置整包的形状：`shared` 是所有设备共用那部分，`device` 里是按设备分套的尺寸类
 * （列宽 / 整体缩放 / 侧栏显隐）—— 桌面的 256px 列宽同步到手机上是没法用的，
 * 所以这两档各存一份。字段本身仍是 `useUISettings` 那套键（后端原样透传，不建模）。
 */
export interface UISettingsPackage {
  shared?: Record<string, unknown>;
  device?: {
    desktop?: Record<string, unknown>;
    mobile?: Record<string, unknown>;
  };
}

/** 导入主题库（VS Code 商店导入的配色 token，跨端同步）。形状与 ImportedTheme 结构一致。 */
export interface UISettingsThemeLibrary {
  themes: Array<{
    id: string;
    name: string;
    mode: "light" | "dark";
    source: string;
    tokens: Record<string, string>;
    importedAt: number;
  }>;
}

/** 主题三件套（对应 useTheme 的三项） */
export interface UISettingsTheme {
  mode: string;
  lightTheme: string;
  darkTheme: string;
}

/** GET /settings/ui —— empty=true 表示服务端一条都没存过（前端据此把本地那份推上去） */
export interface UISettingsResponse {
  ui: UISettingsPackage;
  theme: Partial<UISettingsTheme>;
  lang: string;
  sidebarState: Record<string, boolean>;
  themeLibrary?: UISettingsThemeLibrary;
  updatedAt?: string;
  empty: boolean;
}

/** PUT /settings/ui —— 只写传进来的项，缺省即不动 */
export interface UISettingsPayload {
  ui?: UISettingsPackage;
  theme?: UISettingsTheme;
  lang?: string;
  sidebarState?: Record<string, boolean>;
  themeLibrary?: UISettingsThemeLibrary;
}

/** 导出的设置文件（可读 JSON；凭证类不进文件，键名列在 excludedKeys 里） */
export interface SettingsExportPayload {
  version: number;
  exportedAt: string;
  settings: Record<string, unknown>;
  excludedKeys: string[];
}

export interface SettingsImportResponse {
  imported: number;
}

/** 检查更新：一个可下载附件（GitHub Release 资产或 manifest.json 里的本地运行包） */
export interface UpdateAsset {
  name: string;
  url: string;
  /** 字节数，0 或缺省表示未知 */
  size: number;
  /** 目标架构（来自 manifest.json，旧 Release 没有） */
  arch?: string;
  /** 运行包 SHA-256（来自 manifest.json，旧 Release 没有） */
  sha256?: string;
}

/** 更新通道：稳定版（正式 Release）/ 开发版（develop prerelease，跟随 main 构建） */
export type UpdateChannel = "stable" | "dev";

/** 一次更新/回滚的结果（后端 data/update-result.env） */
export interface UpdateResult {
  /** ok | rolled_back | failed */
  result: string;
  from: string;
  to: string;
  reason: string;
  /** 数据库备份路径 */
  backup: string;
  updatedAt: string;
}

/** 更新器当前阶段（GET /api/update/status） */
export interface UpdateStatus {
  /** 当前保存的更新通道（stable | dev），不依赖检查是否成功 */
  channel?: "stable" | "dev";
  /** idle | downloading | verifying | extracting | backing_up | switching | restarting | failed */
  state: string;
  /** 0-100 */
  progress: number;
  downloadedBytes: number;
  totalBytes: number;
  targetVersion: string;
  error: string;
  updatedAt: string;
  lastResult?: UpdateResult | null;
  /** 全局代理当前是否已启用且配置完整（「使用代理下载」是否可用） */
  proxyAvailable?: boolean;
}

/** 一个比当前版本新的 Release（GET /api/update/check 的 releases 元素） */
export interface UpdateRelease {
  /** tag 名，例如 v1.5.0 */
  version: string;
  /** Release 标题，可能与 tag 相同 */
  name: string;
  /** GitHub 上这个 Release 的页面 */
  url: string;
  /** ISO 时间串（GitHub published_at），可能为空 */
  publishedAt: string;
  /** GitHub 渲染好的发布说明 HTML（前端仍会再经 unified+rehype 消毒） */
  notesHtml: string;
  assets: UpdateAsset[];
}

/** GET /api/update/check 的结果：当前版本对比 GitHub 上的 Release 列表 */
export interface UpdateCheckResult {
  currentVersion: string;
  latestVersion: string;
  hasUpdate: boolean;
  releaseName: string;
  releaseUrl: string;
  /** ISO 时间串（GitHub published_at），可能为空 */
  publishedAt: string;
  /** GitHub 渲染好的发布说明 HTML（前端仍会再经 unified+rehype 消毒） */
  releaseNotesHtml: string;
  assets: UpdateAsset[];
  /** 当前版本之后的全部 Release，按版本从新到旧 */
  releases: UpdateRelease[];
  /**
   * 与当前运行版本完全对应的那个 Release（后端找不到时为 null/缺省）。
   * 「已是最新版也想看看这版更新了什么」时用它填充详情弹窗。
   */
  currentRelease?: UpdateRelease | null;

  // ── 双通道 / 容器内自更新（以 `?` 保持对旧响应与旧测试夹具的兼容）──
  /** 当前选择的更新通道（stable | dev） */
  channel?: UpdateChannel;
  /** 运行二进制自身的构建通道（ldflags 注入） */
  currentChannel?: UpdateChannel;
  /** 当前二进制的提交号 / 构建时间 */
  currentCommit?: string;
  currentBuiltAt?: string;
  /** 目标版本的提交号 / 构建时间 */
  latestCommit?: string;
  latestBuiltAt?: string;
  /** 当前通道的最新版本（去掉 v 前缀）；只有比当前新时才可安装 */
  targetVersion?: string;
  /** 当前运行版本比当前通道最新版更新（如开发版切回稳定版、稳定版尚未发新版）：只提示等待，不可降级 */
  currentAheadOfChannel?: boolean;
  /** 目标版本 manifest 声明的数据库 schema 版本（无 manifest 为 0） */
  targetSchemaVersion?: number;
  /** 当前架构是否有对应运行包 */
  assetAvailable?: boolean;
  /** 是否可在软件内安装（容器引导器托管 + manifest 齐全 + 架构有包 + schema 允许） */
  canSelfUpdate?: boolean;
  /** 不能自更新的原因码：not_managed / no_manifest / no_asset / schema_too_new / channel_mismatch */
  blockedReason?: string;
  /** 当前版本来源：seed（镜像种子）| self（软件内更新）| local（非容器） */
  versionSource?: "seed" | "self" | "local";
  /** 上次更新/回滚结果 */
  lastResult?: UpdateResult | null;
}
