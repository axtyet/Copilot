import type { MCPFeedConfig } from "@/types/mcp";
import type { SyncFeedField } from "@/plugins/types";

export type ContentType =
  | "article"
  | "picture"
  | "notification"
  | "social"
  | "video"
  | "podcast";

/** 推荐视图（混排全类型，不是订阅/文件夹类型）；不进订阅类型、规则范围选项 */
export type RecommendedType = "recommended";

/** 全部视图（混排全类型聚合视图，不是订阅/文件夹类型）；同样不进订阅类型、规则范围选项 */
export type AllViewType = "allview";

/** 列表/切换器/路由层的视图标识：普通内容类型 + 推荐视图 + 全部视图 */
export type ListViewType = ContentType | RecommendedType | AllViewType;

/** 推荐理由（后端模板生成，≤3 条，不带数字分数；时间/新鲜度只参与打分，不生成理由） */
export interface RecommendationReason {
  type:
    | "interest"
    | "interest_negative"
    | "source"
    | "feedback"
    | "fallback"
    | string;
  label: string;
  impact: "positive" | "negative" | "neutral";
}

/** 推荐视图元信息（列表响应 `recommendation` 字段） */
export interface RecommendationMeta {
  /** 当前列表里已出判定的条目数 */
  decided: number;
  /** 未读候选总数（7 天窗、未读、未静音、未折叠、未不感兴趣；侧栏角标 / 未读数口径） */
  candidateTotal: number;
  /** 当前列表（unreadOnly）的条目总数：true=未读候选数；false=7 天窗未读+已读全部（仅排除静音/折叠） */
  total: number;
  /** 自动学习画像为空（冷启动） */
  profileEmpty: boolean;
  /** 画像为空，走基础排序 */
  basic: boolean;
}


export interface Folder {
  id: string;
  name: string;
  parentId?: string;
  type: ContentType;
  /** 同级排序位（越小越靠前）；缺省表示尚未手动排序，按名称/日期兜底 */
  sortOrder?: number;
  createdAt: string;
  updatedAt: string;
}

/** 订阅所属的同步源插件标记（后端可选下发）。 */
export interface FeedSyncSource {
  /** 同步源插件 id（兜底显示名） */
  pluginId: string;
  /** 同步源显示名（优先于 pluginId 展示） */
  label?: string;
  /** 同步源插件图标地址（/api/plugin-icons/<id>；缺失或加载失败回落统一默认图标） */
  icon?: string;
}

/** 订阅级正文打开方式（三态枚举，null 表示跟随全局） */
export type FeedArticleMode = "reader" | "rss" | "site";

/** 订阅图标角标的作用范围：仅订阅栏 / 仅条目 / 都显示 */
export type FeedIconBadgeScope = "sidebar" | "entries" | "both";

/** 单枚徽标的显示可见性覆盖 */
export type FeedIconBadgeVisibility = "show" | "hide";

/** 订阅级图标角标覆盖（缺省字段 = 跟随全局） */
export interface FeedIconBadgeOverrides {
  enabled?: boolean | null;
  scope?: FeedIconBadgeScope | null;
  /** 徽标键 → show / hide；未出现的键跟随全局 */
  visibility?: Record<string, FeedIconBadgeVisibility>;
}

/** 一枚动态徽标的宿主侧状态（与插件返回值 / 同步源变化时间同步） */
export interface FeedBadgeState {
  label?: string;
  description?: string;
  /** 插件给的内容版本；变化即视为有新动态 */
  revision?: string;
  /** 最近一次变化时间（UTC ISO）；前端按它把最新变化的徽标排到最前 */
  changedAt?: string;
}

export interface Feed {
  id: string;
  folderId?: string;
  /** 同级排序位（越小越靠前）；缺省表示尚未手动排序，按名称/日期兜底 */
  sortOrder?: number;
  title: string;
  url: string;
  siteUrl?: string;
  description?: string;
  summaryPromptReminder?: string;
  /** 订阅级覆盖：null/undefined = 跟随全局设置 */
  autoTranslate?: boolean | null;
  autoSummary?: boolean | null;
  /** 订阅级质量打分覆盖（issue #12）：null/undefined = 跟随全局类型范围 */
  qualityAutoScore?: boolean | null;
  /** 正文打开方式：reader=阅读模式 rss=显示RSS原文 site=原文网站 空=跟随全局（订阅级覆盖） */
  articleMode?: FeedArticleMode | null;
  /** 旧布尔字段（兼容旧备份/旧客户端）：readerMode=true 等价 articleMode=reader；读新字段优先 */
  readerMode?: boolean | null;
  /** 代理覆盖（14 批）：inherit = 跟随文件夹链 → 全局 / proxy = 走代理 / direct = 直连 */
  proxyMode?: ProxyMode;
  /** 订阅单独指定的一套代理（密码是掩码）；缺省 = 用全局那套 */
  proxyConfig?: ProxyOverrideConfig | null;
  iconPath?: string;
  /** 订阅图标右下角小徽标（FeedIconWithBadgeProvider 插件提供，如 GitHub 头像的作者/项目头像徽标） */
  iconBadgePath?: string;
  /** 订阅级图标角标覆盖：开关 / 范围 / 逐个徽标显隐；缺省 = 跟随全局 */
  iconBadgeOverrides?: FeedIconBadgeOverrides | null;
  /** 插件通用徽标键（`<pluginId>:<badgeId>`，由宿主按插件声明解析后缓存） */
  pluginBadges?: string[];
  /** 动态徽标状态（徽标键 → 动态文案 / 内容版本 / 最近变化时间）；前端按 changedAt 排最前并判断一次性徽标消费 */
  badgeStates?: Record<string, FeedBadgeState>;
  type: ContentType;
  etag?: string;
  lastModified?: string;
  errorMessage?: string;
  /** 取数方式：rss（默认）/ mcp（MCP 工具或资源物化成条目）/ plugin（同步源插件托管，只读） */
  sourceType?: "rss" | "mcp" | "plugin";
  /** 同步源插件托管标记：该订阅由哪个同步源插件拉入（后端可选下发）；用于行内小图标角标 */
  syncSource?: FeedSyncSource;
  /** 同步源插件声明的额外字段当前值（字段 id → 原始文本）；宿主不解析内容，仅原样回传 */
  syncFields?: Record<string, string>;
  /** MCP 源的取数配置（连接 id + 工具/资源 + 参数 + 字段映射 + 去重键）；rss 源为空 */
  mcpConfig?: MCPFeedConfig;
  createdAt: string;
  updatedAt: string;
}

/**
 * `GET /api/sync-source/add-policy` 的回包：当前是否有同步源插件接管「新增订阅」，
 * 以及对应的通用约束（嵌套文件夹 / 创建字段）。后端 nil 安全，缺省给 false / 空串。
 */
export interface SyncSourceAddPolicy {
  /** 有且仅有一个插件开启了自动新增订阅路由 */
  active: boolean;
  pluginId?: string;
  pluginName?: string;
  /** false = 托管订阅只能进顶层文件夹 */
  allowNestedFolders: boolean;
  /** 插件声明支持的订阅变更操作：create / update / delete */
  feedOperations?: string[];
  /** 新增表单可收集的额外字段（contexts 含 create） */
  feedFields?: SyncFeedField[];
  /** 插件未启用 / 未授权等不可用原因；为空 = 无问题（提交仍由后端兜底报错） */
  unavailableReason?: string;
}

// ---------- 14 批：代理按来源生效 ----------

/** 四态：跟随上级 / 走代理 / 直连 / 智能（50 批 2.2：先直连不通再代理 + 按域记忆） */
export type ProxyMode = "inherit" | "proxy" | "direct" | "smart";

/** 某一层单独指定的一套代理（密码在接口返回里一律是掩码） */
export interface ProxyOverrideConfig {
  type: "http" | "socks5";
  host: string;
  port: number;
  username?: string;
  password?: string;
}

/** 实际生效结果：决定它的那一层（feed/folder/global）与档位 */
export interface ProxyEffective {
  mode: "proxy" | "direct" | "smart";
  source: "feed" | "folder" | "global";
  sourceId?: string;
  sourceName?: string;
  /** 选了「走代理」但拿不到可用地址（全局没配/单独指定没填全）→ 实际直连 */
  missing?: boolean;
}

export interface ProxyOverrideView {
  mode: ProxyMode;
  config?: ProxyOverrideConfig | null;
}

export interface ProxyFolderSource {
  id: string;
  parentId?: string;
  name: string;
  type: ContentType;
  /** 直接挂在这个文件夹下的订阅数 */
  feedCount: number;
  override: ProxyOverrideView;
  effective: ProxyEffective;
}

export interface ProxyFeedSource {
  id: string;
  folderId?: string;
  title: string;
  type: ContentType;
  iconPath?: string;
  override: ProxyOverrideView;
  effective: ProxyEffective;
}

export interface ProxyGlobalConfig {
  enabled: boolean;
  type: "http" | "socks5";
  host: string;
  port: number;
  username: string;
  /** 掩码 */
  password: string;
  ipStack?: string;
  /** 全局代理模式（50 批 2.2）：proxy = 全走代理（旧行为）；smart = 先直连不通再代理 + 按域记忆 */
  mode?: "proxy" | "smart";
}

/** 域名级代理规则（代理作用域 · 迁移 45）：按请求目标域名生效，不依赖订阅 */
export interface ProxyRule {
  /** snowflake id：后端按字符串返回，避免 JS Number 精度丢失 */
  id: string;
  /** 精确主机名或 *.example.com（含本身与所有子域） */
  pattern: string;
  mode: "direct" | "proxy" | "smart";
  config?: ProxyOverrideConfig | null;
  enabled: boolean;
  sortOrder: number;
  createdAt: string;
  updatedAt: string;
}

export interface ProxyRuleInput {
  pattern: string;
  mode: "direct" | "proxy" | "smart";
  config?: ProxyOverrideConfig | null;
  enabled?: boolean;
  sortOrder?: number;
}

/** 智能代理按域学到的结论（50 批 2.2） */
export interface ProxyDomainMemoryItem {
  host: string;
  mode: "direct" | "proxy";
}

export interface ProxySourceOverview {
  global: ProxyGlobalConfig;
  folders: ProxyFolderSource[];
  feeds: ProxyFeedSource[];
  counts: {
    folders: number;
    feeds: number;
    proxiedFeeds: number;
    globalEnabled: boolean;
  };
}

export interface FeedProxyResponse {
  feed: Feed;
  effective: ProxyEffective;
}

export interface FolderProxyResponse {
  folder: Folder & {
    proxyMode: ProxyMode;
    proxyConfig?: ProxyOverrideConfig | null;
  };
  effective: ProxyEffective;
}

export interface ProxyOverridePayload {
  mode?: ProxyMode;
  /** null = 清掉「单独指定」那套；不传 = 不动 */
  config?: ProxyOverrideConfig | null;
}

export interface FeedPreviewEntry {
  title?: string;
  url?: string;
  content?: string;
  thumbnailUrl?: string;
  author?: string;
  publishedAt?: string;
  /** 播客音频地址与 MIME（issue #13）；普通条目为空 */
  enclosureUrl?: string;
  enclosureType?: string;
  durationSeconds?: number;
}

export interface FeedPreview {
  url: string;
  title: string;
  description?: string;
  siteUrl?: string;
  imageUrl?: string;
  itemCount?: number;
  lastUpdated?: string;
  /** 订阅前试看的前几条条目（不落库），用于按所选视图渲染真实效果 */
  entries?: FeedPreviewEntry[];
  /** 建议的内容类型（如 "podcast"）：添加订阅页据此默认选中对应视图 */
  suggestedType?: ContentType;
}

export interface Entry {
  id: string;
  feedId: string;
  title?: string;
  url?: string;
  content?: string;
  readableContent?: string;
  thumbnailUrl?: string;
  /**
   * 条目内容类型。真实 API 目前返回 null（多为订阅源类型补齐），前端按需从 feed.type 兜底；
   * 这里保留可选字段，插件面板对象谓词 types 匹配时用它（见 PluginPanel）。
   */
  contentType?: ContentType | null;
  /** 视频/播客时长（秒）；缺省 = 不显示时长角标 */
  durationSeconds?: number;
  /** 播客音频地址（issue #13）；普通条目为空 */
  enclosureUrl?: string;
  enclosureType?: string;
  /** RSS 里自带 <podcast:transcript> 字幕来源（列表字幕角标） */
  hasTranscript?: boolean;
  author?: string;
  publishedAt?: string;
  read: boolean;
  starred: boolean;
  /** 被过滤规则静音：列表默认隐藏，可在「已静音」里回看、可撤销 */
  muted: boolean;
  /** 被规则折叠（默认列表隐藏，可在当前视图底部「查看折叠」展开） */
  folded?: boolean;
  /** 最后命中这条条目的规则 ID（用于显示「已静音 · 规则名」） */
  filterId?: string;
  /** 规则动作 translate/summarize 打的条目级标记：打开这条时自动翻译 / 自动摘要 */
  autoTranslate?: boolean;
  autoSummary?: boolean;
  createdAt: string;
  updatedAt: string;
  /** 搜索命中片段：纯文本上下文（约 140 字符）；标题命中或片段为空时可能没有 */
  snippet?: string;
  /** 语义检索 / 找相似命中时的余弦相似度（0–1）；关键词搜索为空 */
  similarity?: number;
  /** 阅读反馈：感兴趣（可撤销；置真同时标已读，正信号参与画像与来源分） */
  interested?: boolean;
  /** 阅读反馈：不感兴趣（可撤销；置真同时标已读，仅从推荐未读候选剔除，普通视图与推荐「全部」仍显示） */
  notInterested?: boolean;
  /** 阅读反馈：多看这类（显式正向信号，置真同时标已读，进入画像正例；与 interested/starred 不重复加权） */
  moreLike?: boolean;
  /** 阅读反馈：读完（滚动到 ≥90% / 播客播放 ≥90% 后落库） */
  readCompleted?: boolean;
  /** 最近一次打开详情的时间（RFC3339）；未打开过为空 */
  openedAt?: string;
  /** 累计打开详情次数（仅统计） */
  openCount?: number;
  /** 推荐理由（仅推荐视图返回，≤3 条） */
  reasons?: RecommendationReason[];
}

export interface EntryListResponse {
  entries: Entry[];
  hasMore: boolean;
  /** 匹配总数；仅搜索接口返回（分页用），列表接口可能没有 */
  total?: number;
  /** 推荐视图元信息（仅 `contentType=recommended` 列表返回） */
  recommendation?: RecommendationMeta;
  /** 搜索实际生效的模式（仅搜索 / 找相似接口返回）：semantic=语义，keyword=关键词 */
  mode?: "semantic" | "keyword";
  /** 请求语义搜索但不可用、已回退关键词时为 true */
  degraded?: boolean;
  degradedCode?: string;
  degradedReason?: string;
}

export interface EntryCountResponse {
  count: number;
  /** 仅推荐视图计数返回：当前推荐范围内各订阅的条数（第一栏只列参与推荐的订阅）。 */
  feedCounts?: Record<string, number>;
}

export interface EntryListParams {
  feedId?: string;
  folderId?: string;
  contentType?: ListViewType;
  /** 按「保存筛选视图」取条目（作用域与条件都在视图里） */
  viewId?: string;
  unreadOnly?: boolean;
  starredOnly?: boolean;
  hasThumbnail?: boolean;
  /** 连被规则静音的条目一起列出（默认隐藏） */
  includeMuted?: boolean;
  /** 只看被规则静音的条目 */
  mutedOnly?: boolean;
  /** 只看被规则折叠的条目（列表底部「查看折叠」） */
  foldedOnly?: boolean;
  /** 推荐视图显式刷新：跳过 30 分钟会话排序快照，按当前信号立即重排 */
  refresh?: boolean;
  limit?: number;
  offset?: number;
}

/** 探索程度预设：少 / 标准 / 多（推荐设置唯一可调的排序档）。 */
export type ExplorationLevel = "less" | "standard" | "more";

/** 推荐设置（GET/PUT /api/settings/recommend）：极简化后只剩探索程度预设。 */
export interface RecommendationPreferences {
  explorationLevel: ExplorationLevel;
}

/** 少看约束维度：作者 / 订阅 / 标签。 */
export type RecommendConstraintDimension = "author" | "feed" | "tag";

/** 一条少看约束（GET /api/recommend/constraints；DELETE /api/recommend/constraints/:id）。 */
export interface RecommendConstraint {
  /** 后端主键可能是数字，前端按 number|string 归一化处理。 */
  id: number | string;
  dimension: RecommendConstraintDimension;
  /** 规范值（tag_id 字符串 / 作者规范键 / feed_id）；展示名用 label */
  value: string;
  /** 展示名（标签名 / 作者 / 订阅标题） */
  label: string;
  createdAt?: string;
  expiresAt?: string;
}

/** 某篇条目负反馈选项里的标签（GET /api/recommend/entries/:entryId/feedback-options）。 */
export interface FeedbackOptionTag {
  id: string;
  name: string;
  slug?: string;
}

/** 负反馈选项里的作者（无作者时 key/label 均为空串）。 */
export interface FeedbackOptionAuthor {
  key: string;
  label: string;
}

/** 某篇条目可用于「调整」负反馈的选项（标签多选 + 少看作者 + 少看订阅）。 */
export interface FeedbackOptions {
  entryId: string;
  feed: { id: string; title: string };
  author: FeedbackOptionAuthor;
  tags: FeedbackOptionTag[];
  notInterested: boolean;
  moreLike: boolean;
}

/** 外部记忆当前选中的 Provider 引用（GET /api/recommend/memory/status）。 */
export interface MemoryProviderRef {
  kind: string;
  pluginId: string;
  id: string;
  label: string;
  selected: boolean;
}

/** 外部记忆 Provider 状态（GET /api/recommend/memory/status）。 */
export interface MemoryStatus {
  configured: boolean;
  provider: MemoryProviderRef | null;
  connected: boolean;
  /** 上次召回时间（RFC3339；空串 = 未召回过） */
  lastRecallAt: string;
  /** 缓存到期时间（RFC3339；空串 = 无有效缓存） */
  cacheExpiresAt: string;
  /** 缓存的记忆条目数 */
  itemCount: number;
  /** 最近一次错误；空串 = 无错误 */
  lastError: string;
}

export interface RecommendScoreTraceItem {
  key: string;
  label: string;
  delta?: number;
  multiplier?: number;
}

export interface RecommendReasonItem {
  type: string;
  label: string;
  impact: string;
}

/** 诊断里命中的少看约束。 */
export interface RecommendDiagnosisConstraintHit {
  dimension: RecommendConstraintDimension;
  value: string;
  label: string;
}

/** 诊断里外部记忆命中片段。 */
export interface RecommendDiagnosisMemoryHit {
  id: string;
  title: string;
  source?: string;
  bonus: number;
}

/** 条目推荐诊断：与列表同一套拆解、跳过原因、少看约束与外部记忆命中。 */
export interface RecommendDiagnosis {
  entryId: string;
  entryTitle?: string;
  entryAuthor?: string;
  entryTags?: string[];
  recommended: boolean;
  position?: number;
  score?: number;
  source?: number;
  interestBucket?: string;
  slot?: string;
  reasons?: RecommendReasonItem[];
  trace?: RecommendScoreTraceItem[];
  skipReasons?: string[];
  /** 命中的少看约束 */
  constraintHits?: RecommendDiagnosisConstraintHit[];
  /** 少看约束乘数（无命中省略，命中时为 0.5） */
  constraintMultiplier?: number;
  /** 外部记忆命中片段 */
  externalMemory?: RecommendDiagnosisMemoryHit[];
  /** 外部记忆加分合计 */
  memoryBonus?: number;
  /** 打分链路拆解（兼容旧字段名 breakdown） */
  breakdown?: RecommendScoreTraceItem[];
}

/** 订阅条目统计（GET /api/feeds/:id/stats，编辑订阅弹窗顶部统计条）。 */
export interface FeedStats {
  latestEntryAt: string | null;
  entriesPerDay: number;
  /** 过去 4 周每周发布数（旧→新，索引 0 最旧、3 本周） */
  weeklyCounts: [number, number, number, number];
}

export interface UnreadCountsResponse {
  counts: Record<string, number>;
}

/** 视图 id（字符串化）→ 该视图当前命中的条目数（GET /api/filters/view-counts）。 */
export interface ViewCountsResponse {
  counts: Record<string, number>;
}

export interface MarkAllReadParams {
  feedId?: string;
  folderId?: string;
  contentType?: ListViewType;
  /** 保存筛选视图：与列表同口径只标该视图命中的未读 */
  viewId?: string;
  /** 星标视图：只标星标未读（不把同内容类型普通未读一起标掉） */
  starredOnly?: boolean;
  /** 已静音回看视图：只标被规则静音的未读 */
  mutedOnly?: boolean;
}

export interface ApiErrorResponse {
  error: string;
  /** 机器可识别的错误标识（可选；前端优先按 code 判断，不匹配文案）。 */
  code?: string;
  /** GitHub 限流时的配额重置时间（RFC3339 UTC）；其他错误不返回 */
  resetAt?: string;
}

export interface ImportResult {
  foldersCreated: number;
  foldersSkipped: number;
  feedsCreated: number;
  feedsSkipped: number;
}

export interface ImportTask {
  id?: string;
  status: "idle" | "running" | "done" | "error" | "cancelled";
  total: number;
  current: number;
  feed?: string;
  result?: ImportResult;
  error?: string;
  createdAt?: string;
}

/** 单集播客收听进度（issue #13，秒） */
export interface PodcastProgressItem {
  entryId: string;
  position: number;
  duration: number;
  updatedAt: string;
}

export interface PodcastProgressResponse {
  progress: Record<string, PodcastProgressItem>;
}

export interface PodcastTranscriptSource {
  url: string;
  type: string;
  language?: string;
  rel?: string;
}

export interface PodcastTranscriptSegment {
  start: number;
  end: number;
  text: string;
  speaker?: string;
}

export interface PodcastTranscript {
  entryId: string;
  source: "feed" | "generated" | string;
  format: string;
  language: string;
  text: string;
  segments: PodcastTranscriptSegment[];
  model?: string;
  provider?: string;
  updatedAt: string;
}

export interface PodcastTranscriptJob {
  entryId: string;
  status: "processing" | "failed" | string;
  engine: string;
  step: string;
  progress: number;
  error?: string;
  language?: string;
  model?: string;
  provider?: string;
  startedAt: string;
  updatedAt: string;
}

export interface PodcastTranscriptVariant {
  source: "feed" | "generated" | string;
  format: string;
  language: string;
  segmentCount: number;
  updatedAt: string;
}

export interface PodcastTranscriptTranslation {
  entryId: string;
  source: string;
  targetLang: string;
  /** fast = 翻译（免费极速 / 单遍），polished = AI 语境精翻 */
  mode: "fast" | "polished" | string;
  /** 与字幕 segments 下标一一对齐 */
  segments: string[];
  text: string;
  provider?: string;
  model?: string;
  /** false 表示取消时保存的部分译文，可继续翻译补齐；缺省视为完整 */
  complete?: boolean;
  updatedAt: string;
}

export interface PodcastTranscriptTranslationJob {
  entryId: string;
  status: "processing" | "failed" | string;
  source: string;
  targetLang: string;
  mode: "fast" | "polished" | string;
  step: string;
  progress: number;
  error?: string;
  provider?: string;
  model?: string;
  /** 已译出的逐句快照（未译为空串），与字幕 segments 下标对齐，用于翻译中实时显示 */
  segments?: string[];
  startedAt: string;
  updatedAt: string;
}

export interface PodcastTranscriptStatus {
  entryId: string;
  transcript: PodcastTranscript | null;
  /** 已保存的字幕版本；feed 与 generated 同时存在时可切换 */
  variants: PodcastTranscriptVariant[];
  sources: PodcastTranscriptSource[];
  job: PodcastTranscriptJob | null;
  /** 当前字幕来源下已保存的译文（不同目标语言 / 模式） */
  translations?: PodcastTranscriptTranslation[];
  translationJob?: PodcastTranscriptTranslationJob | null;
}

export interface PodcastTranscriptProviderOption {
  id: string;
  name: string;
  baseUrl?: string;
  model?: string;
}

export interface PodcastTranscriptASRPreset {
  id: string;
  name: string;
  protocol: string;
  baseUrl: string;
  defaultModel: string;
  models: string[];
  chunkSeconds?: number;
  needsKey: boolean;
}

export interface PodcastTranscriptCloudConfig {
  provider: string;
  protocol: string;
  baseUrl: string;
  model: string;
  hasApiKey: boolean;
}

export interface PodcastTranscriptOptions {
  cloudReady: boolean;
  activeProviderId?: string;
  defaultCloudModel: string;
  providers: PodcastTranscriptProviderOption[];
  presets?: PodcastTranscriptASRPreset[];
  cloudConfig?: PodcastTranscriptCloudConfig;
  ffmpegAvailable: boolean;
  localBinary?: string;
  localModel?: string;
  localReady: boolean;
  localReason?: string;
  /** 字幕翻译能力：「翻译」优先免费极速通道；「精翻」需要 AI 模型 */
  translationFastReady?: boolean;
  translationAIReady?: boolean;
  translationModel?: string;
}

export interface PodcastTranscriptTranslationRequest {
  targetLang: string;
  mode: "fast" | "polished";
}

export interface PodcastTranscriptGenerationRequest {
  engine: "cloud" | "local";
  language?: string;
  providerId?: string;
  cloudModel?: string;
  cloudProvider?: string;
  cloudBaseUrl?: string;
  cloudApiKey?: string;
  localBinary?: string;
  localModel?: string;
}
