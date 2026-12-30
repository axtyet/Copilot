import { request } from "@/api";
import { isSafeUrl } from "@/lib/url";
import type {
  CommentAuthor,
  CommentError,
  CommentErrorKind,
  CommentItem,
  CommentProviderMeta,
  CommentsResult,
} from "./comments.types";

/** 后端可能返回 null / 缺省的 URL 字段：仅保留 http/https，拒绝 javascript: / data: 等。 */
function sanitizeUrl(value: unknown): string | undefined {
  if (typeof value !== "string") return undefined;
  const trimmed = value.trim();
  if (!trimmed) return undefined;
  return isSafeUrl(trimmed) ? trimmed : undefined;
}

function normalizeAuthor(raw: unknown): CommentAuthor {
  const record = (raw ?? {}) as Record<string, unknown>;
  return {
    id: typeof record.id === "string" && record.id ? record.id : undefined,
    name: typeof record.name === "string" && record.name ? record.name : "",
    avatarUrl: sanitizeUrl(record.avatarUrl),
    profileUrl: sanitizeUrl(record.profileUrl),
  };
}

function normalizeItem(raw: unknown): CommentItem | null {
  const record = (raw ?? {}) as Record<string, unknown>;
  if (typeof record.id !== "string" || !record.id) return null;
  const author = normalizeAuthor(record.author);
  if (!author.name) return null;
  return {
    id: record.id,
    rootId: typeof record.rootId === "string" && record.rootId ? record.rootId : undefined,
    author,
    content: typeof record.content === "string" ? record.content : "",
    createdAt: typeof record.createdAt === "string" && record.createdAt ? record.createdAt : undefined,
    createdAtText:
      typeof record.createdAtText === "string" && record.createdAtText
        ? record.createdAtText
        : undefined,
    likeCount: typeof record.likeCount === "number" && Number.isFinite(record.likeCount)
      ? record.likeCount
      : undefined,
    likeText: typeof record.likeText === "string" && record.likeText ? record.likeText : undefined,
    replyCount: typeof record.replyCount === "number" && Number.isFinite(record.replyCount)
      ? record.replyCount
      : undefined,
    repliesCursor:
      typeof record.repliesCursor === "string" && record.repliesCursor
        ? record.repliesCursor
        : undefined,
  };
}

const KNOWN_ERROR_KINDS: readonly CommentErrorKind[] = [
  "unknown",
  "network",
  "auth",
  "risk",
  "unavailable",
  "unsupported",
];

function normalizeError(raw: unknown): CommentError | undefined {
  if (!raw || typeof raw !== "object") return undefined;
  const record = raw as Record<string, unknown>;
  const kind = typeof record.kind === "string" ? record.kind : "unknown";
  const normalizedKind: CommentErrorKind = (KNOWN_ERROR_KINDS as string[]).includes(kind)
    ? (kind as CommentErrorKind)
    : "unknown";
  return {
    kind: normalizedKind,
    message: typeof record.message === "string" ? record.message : "",
    retryable: typeof record.retryable === "boolean" ? record.retryable : undefined,
  };
}

function normalizeProvider(raw: unknown): CommentProviderMeta | undefined {
  if (!raw || typeof raw !== "object") return undefined;
  const record = raw as Record<string, unknown>;
  if (typeof record.id !== "string" && typeof record.pluginId !== "string") return undefined;
  return {
    pluginId: typeof record.pluginId === "string" ? record.pluginId : "",
    id: typeof record.id === "string" ? record.id : "",
    label: typeof record.label === "string" ? record.label : "",
  };
}

function normalizeResult(raw: unknown): CommentsResult {
  const record = (raw ?? {}) as Record<string, unknown>;
  const rawItems = Array.isArray(record.items) ? record.items : [];
  const items = rawItems
    .map((item) => normalizeItem(item))
    .filter((item): item is CommentItem => item !== null);
  const sorts = Array.isArray(record.sorts)
    ? record.sorts.filter((s): s is string => typeof s === "string")
    : undefined;
  return {
    available: record.available === true,
    provider: normalizeProvider(record.provider),
    sorts,
    sort: typeof record.sort === "string" ? record.sort : undefined,
    total: typeof record.total === "number" && Number.isFinite(record.total)
      ? record.total
      : undefined,
    items,
    nextCursor:
      typeof record.nextCursor === "string" && record.nextCursor ? record.nextCursor : undefined,
    hasMore: record.hasMore === true,
    error: normalizeError(record.error),
  };
}

export interface CommentRequestOptions {
  sort?: string;
  cursor?: string;
  signal?: AbortSignal;
}

/** 拉取顶层评论首屏 / 下一页。 */
export async function fetchEntryComments(
  entryId: string,
  options: CommentRequestOptions = {},
): Promise<CommentsResult> {
  const body: Record<string, string> = {};
  if (options.sort) body.sort = options.sort;
  if (options.cursor) body.cursor = options.cursor;
  const data = await request<unknown>(
    `/api/entries/${encodeURIComponent(entryId)}/comments`,
    { method: "POST", body: JSON.stringify(body), signal: options.signal },
  );
  return normalizeResult(data);
}

/** 拉取某条顶层评论的楼中楼回复。 */
export async function fetchEntryCommentReplies(
  entryId: string,
  rootId: string,
  options: CommentRequestOptions = {},
): Promise<CommentsResult> {
  const body: Record<string, string> = { rootId };
  if (options.sort) body.sort = options.sort;
  if (options.cursor) body.cursor = options.cursor;
  const data = await request<unknown>(
    `/api/entries/${encodeURIComponent(entryId)}/comments/replies`,
    { method: "POST", body: JSON.stringify(body), signal: options.signal },
  );
  return normalizeResult(data);
}
