/**
 * 宿主内置评论区的前端类型，字段名与后端 `CommentsResult` JSON 对齐（见
 * `.agents/plans/评论区改造-20261229.md` 的「宿主后端 API」契约）。
 * 不使用 `any`；后端可能缺省的字段在 `comments-api.ts` 归一化时兜底。
 */

/** 排序口径：后端 provider.sorts 可能返回其它值，前端只识别这两种。 */
export type CommentSort = "hot" | "new";

/** 错误归类，与后端 `CommentErrorKind` 一一对应。 */
export type CommentErrorKind =
  | "unknown"
  | "network"
  | "auth"
  | "risk"
  | "unavailable"
  | "unsupported";

export interface CommentAuthor {
  id?: string;
  name: string;
  avatarUrl?: string;
  /** 原平台主页；空 / 非法协议 = 不可点 */
  profileUrl?: string;
}

export interface CommentItem {
  id: string;
  rootId?: string;
  author: CommentAuthor;
  /** 纯文本（换行保留），宿主不解析 HTML */
  content: string;
  /** RFC3339；缺省回落 createdAtText */
  createdAt?: string;
  /** 平台相对时间兜底（如 YouTube） */
  createdAtText?: string;
  likeCount?: number;
  likeText?: string;
  /** 顶层评论的楼中楼总数 */
  replyCount?: number;
  /** 顶层：楼中楼第一页游标（不透明） */
  repliesCursor?: string;
}

export interface CommentProviderMeta {
  pluginId: string;
  id: string;
  label: string;
}

export interface CommentError {
  kind: CommentErrorKind;
  message: string;
  retryable?: boolean;
}

export interface CommentsResult {
  /** 命中可用评论 provider 才为 true；false = 整块不渲染宿主评论区，回落旧 iframe 通道 */
  available: boolean;
  provider?: CommentProviderMeta;
  /** provider 支持的排序（hot / new 等），缺省后端按 hot */
  sorts?: string[];
  sort?: string;
  total?: number;
  items: CommentItem[];
  nextCursor?: string;
  hasMore: boolean;
  error?: CommentError;
}
