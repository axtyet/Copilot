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
  accounts?: FavoriteAccountInfo[];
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
  cookie: string;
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