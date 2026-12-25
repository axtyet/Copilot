export type FavoriteSource = "bilibili" | "zhihu" | "x";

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

export interface FavoriteListResponse {
  items: FavoriteItem[];
  total: number;
  counts: Record<string, number>;
  kindCounts?: Record<string, number>;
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
  name: string;
  configured: boolean;
  count: number;
  lastSyncAt?: string;
  lastError?: string;
  supportsQrLogin: boolean;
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

/** 站点凭证：B站 / 知乎 / X 共用 Cookie（「一处登录，处处可用」），支持同站点多账号。 */
export interface SiteCredential {
  site: FavoriteSource;
  cookie: string;
  configured: boolean;
  accounts: SiteCookieAccount[];
}

/** 通过 RSSHub 拉取的公开主页 / 收藏夹来源（免登录）。 */
export interface FavoritePublicAccount {
  id: string;
  source: FavoriteSource;
  input: string;
  label: string;
  uid?: string;
  routes: string[];
  createdAt: string;
}

export interface FavoritePublicAccountsResponse {
  accounts: FavoritePublicAccount[];
}