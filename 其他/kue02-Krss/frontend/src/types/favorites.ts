/** 收藏来源：内置为 bilibili / zhihu / x，插件来源为 <pluginId>.<sourceId>（统称普通 string）。 */
export type FavoriteSource = string;

/** 收藏内容形态：取值对齐已有视图形态（视频/文章/图片/播客/通知/社交媒体），自动判断不出来留 other 兜底。 */
export type FavoriteKind =
  | "video"
  | "article"
  | "picture"
  | "podcast"
  | "notification"
  | "social"
  | "other";
export type FavoriteKindSource = "auto" | "manual";

/** 条目展示元数据（GitHub 星标等插件来源填充；字段为空则界面不渲染对应项）。 */
export interface FavoriteStats {
  /** 主要语言名（如 TypeScript）。 */
  language?: string;
  /** 语言圆点颜色（#RRGGBB，可选；缺省用当前文本色 60%）。 */
  languageColor?: string;
  /** 是否有星标数（区分「0 星」与「没有星标字段」）。 */
  hasStars?: boolean;
  stars?: number;
  /** 协议（SPDX 或通用名，如 MIT / Apache-2.0）。 */
  license?: string;
  /** 外部内容最近更新时间（RFC3339）。 */
  updatedAt?: string;
  /** 最新版本号 / tag。 */
  latestRelease?: string;
  latestReleaseUrl?: string;
  /** 最新版本发布时间（RFC3339，可选）。 */
  latestReleaseAt?: string;
  /** 支持的平台标识（确定性顺序，如 macos / windows / linux / ios / android / docker / web / cli）。 */
  platforms?: string[];
}

/** 收藏视图条目：自己在外部平台收藏的内容（不是订阅源抓来的条目，没有已读状态）。 */
export interface FavoriteItem {
  id: string;
  source: FavoriteSource;
  sourceItemId: string;
  title: string;
  url: string;
  author: string;
  authorUrl?: string;
  coverUrl?: string;
  summary?: string;
  folder?: string;
  kind: FavoriteKind;
  kindSource: FavoriteKindSource;
  publishedAt?: string;
  savedAt: string;
  /** 条目自带正文 HTML（可选；插件来源直接给，免再抓 readability）。 */
  content?: string;
  stats?: FavoriteStats;
}

/** 收藏详情按形态解析出的内容：文章正文 HTML / 播客音频地址。 */
export interface FavoriteContent {
  kind: FavoriteKind;
  content?: string;
  audioUrl?: string;
  durationSeconds?: number;
  audioReferer?: string;
}

/** 收藏夹分组（名称绑定来源，同名收藏夹在不同站点分开计数）。 */
export interface FavoriteFolderCount {
  source: FavoriteSource;
  folder: string;
  count: number;
}

/** 分页抓取范围（收藏夹 / 合集 / 赞同 / 划线 / 公开来源）的同步进度。 */
export interface FavoriteScopeProgress {
  id: string;
  source: FavoriteSource;
  account: string;
  kind: string;
  folder: string;
  title: string;
  /** 本地已入库数量 */
  loaded: number;
  /** 平台给出的总数；0 = 平台未提供总数 */
  total: number;
  /** 平台侧是否还有下一页未加载 */
  hasMore: boolean;
  lastError?: string;
  cooldownUntil?: string;
  updatedAt?: string;
}

/** 按持久化游标继续加载某个收藏夹/列表下一页的结果。 */
export interface FavoriteScopeLoadResult {
  scope: FavoriteScopeProgress;
  added: number;
  updated: number;
  remaining?: number;
  warnings?: string[];
}

export interface FavoriteListResponse {
  items: FavoriteItem[];
  total: number;
  counts: Record<string, number>;
  kindCounts?: Record<string, number>;
  folders?: FavoriteFolderCount[];
  scopes?: FavoriteScopeProgress[];
}

export interface FavoriteAccountInfo {
  id: string;
  name: string;
  avatar?: string;
  kind: "cookie" | "public";
  primary?: boolean;
  count: number;
}

/** 收藏来源声明的一项凭证输入（通用：Cookie / Token / API Key 等）；未声明时前端按旧 Cookie 多行输入兼容渲染。 */
export interface FavoriteCredentialInput {
  /** 凭证库字段名（cookie / token / apiKey …）。 */
  field: string;
  /** 输入框标签（插件下发的界面文案，宿主不硬编码站点文案）。 */
  label: string;
  /** 占位提示（可选）。 */
  placeholder?: string;
  /** 输入框下方说明文字（可选）。 */
  help?: string;
  /** 是否按密码输入（掩码显示）。 */
  secret?: boolean;
  /** 是否多行输入（Cookie 等长串用 true）。 */
  multiline?: boolean;
  /** 保存时是否必填。 */
  required?: boolean;
}

export interface FavoriteSourceStatus {
  source: FavoriteSource;
  /** 插件收藏来源才有：宿主下发的插件 id / 来源 id（不靠拆 source 猜）。 */
  pluginId?: string;
  sourceId?: string;
  name: string;
  configured: boolean;
  count: number;
  lastSyncAt?: string;
  lastError?: string;
  supportsPublic: boolean;
  cookieCount: number;
  publicCount: number;
  cookieHint?: string;
  /** 插件来源声明的凭证站点：非空时来源卡片复用凭证库账号 / 凭证输入 / 登录动作。 */
  credentialSite?: string;
  /** 插件登录动作所属站点（扫码登录）；为空回退 credentialSite。 */
  loginSite?: string;
  /** 风控冷却截止时间（RFC3339，可选）。 */
  cooldownUntil?: string;
  /** 凭证输入声明（通用 Cookie / Token / API Key）；缺省（空）按旧 Cookie 多行输入兼容。 */
  credentialInputs?: FavoriteCredentialInput[];
  accounts?: FavoriteAccountInfo[];
}

/** 收藏 AI 缓存状态：翻译 / 总结结果（GET /api/favorites/:id/ai，只读缓存不触发生成）。 */
export interface FavoriteAIState {
  translatedTitle?: string;
  translatedSummary?: string;
  translatedContent?: string;
  summary?: string;
  sourceHash?: string;
}

export interface FavoriteSyncResult {
  source: FavoriteSource;
  added: number;
  updated: number;
  removed: number;
  total: number;
  truncated: boolean;
  /** 平台侧还有多少条尚未加载（总数已知的范围之和），0/未提供表示无已知剩余 */
  remaining?: number;
  warnings?: string[];
  error?: string;
}

export interface FavoriteCountResponse {
  total: number;
}

export interface FavoriteStatusResponse {
  sources: FavoriteSourceStatus[];
}

export interface FavoriteSyncResponse {
  results: FavoriteSyncResult[];
}

/** 站点下的一个 Cookie 账号（同一站点可保存多个账号）。 */
export interface SiteCookieAccount {
  id: string;
  label?: string;
  /** 平台昵称（后端用该账号 Cookie 查询） */
  name?: string;
  /** 平台头像地址 */
  avatar?: string;
  /** Cookie 账号才有；PAT 等字段型凭证账号后端省略该字段。 */
  cookie?: string;
  primary: boolean;
  source?: string;
}

/** 收藏站点登录账号视图：账号列表 / 主账号标记 / 昵称头像归收藏模块自有模型；统一凭证层只存 site → 字段值。 */
export interface SiteCredential {
  site: FavoriteSource;
  /** 兼容字段：主账号 Cookie（等价于 `fields.cookie`）。新代码优先读 `fields?.cookie`。 */
  cookie: string;
  /** 同站点全部字段值（规范键 `field: 真值`），Cookie 存于 `fields.cookie`；后端保留未被本次更新覆盖的其它字段。 */
  fields?: Record<string, string>;
  configured: boolean;
  accounts: SiteCookieAccount[];
}

/** 通过 RSSHub 拉取的公开主页 / 收藏夹来源（免登录）。 */
export interface FavoritePublicAccount {
  id: string;
  source: FavoriteSource;
  input: string;
  label: string;
  /** 公开主页在平台上的真实昵称（添加/刷新时解析，失败时用 label 兜底） */
  name?: string;
  /** 公开主页在平台上的头像地址 */
  avatar?: string;
  uid?: string;
  routes: string[];
  createdAt: string;
}

export interface FavoritePublicAccountsResponse {
  accounts: FavoritePublicAccount[];
}