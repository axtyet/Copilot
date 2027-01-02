import type {
  ApiErrorResponse,
  ContentType,
  Entry,
  EntryListParams,
  EntryListResponse,
  EntryCountResponse,
  Feed,
  FeedPreview,
  Folder,
  ListViewType,
  PodcastProgressResponse,
  PodcastTranscriptGenerationRequest,
  PodcastTranscriptJob,
  PodcastTranscriptOptions,
  PodcastTranscriptStatus,
  PodcastTranscriptTranslationJob,
  PodcastTranscriptTranslationRequest,
  ImportTask,
  MarkAllReadParams,
  ViewCountsResponse,
  UnreadCountsResponse,
  FeedProxyResponse,
  FolderProxyResponse,
  ProxyOverridePayload,
ProxyDomainMemoryItem,
  ProxySourceOverview,
  ProxyRule,
  ProxyRuleInput,
  FeedStats,
  SyncSourceAddPolicy,
  FeedArticleMode,
  FeedIconBadgeOverrides,
  RecommendationPreferences,
  RecommendDiagnosis,
  RecommendConstraint,
  FeedbackOptions,
  MemoryStatus,
} from "@/types/api";
import type { RecommendConstraintDimension } from "@/types/api";
import {
  LS_KEYS,
  readLocalValue,
  writeLocalValue,
  removeLocalValue,
} from "@/lib/settings-storage";
import { queryClient } from "@/lib/queryClient";
import { apiErrorMessage } from "@/i18n/api-errors";
import { API_BASE_URL } from "@/lib/server-url";
import { clearAuthedImageCache } from "@/lib/use-authed-image";
import { enqueueOp, flushOfflineQueue } from "@/lib/offline-queue";
import {
  clearAllForAccount,
  isOfflineListApiPath,
  recordOfflineListResponse,
} from "@/lib/offline-cache";
import { readOfflineCacheSettings } from "@/lib/offline-cache-settings";
import type {
  EmbeddingStatus,
  EmbeddingRebuildResult,
  AISettings,
  AITestRequest,
  AITestResponse,
  AppearanceSettings,
  DomainRateLimit,
  DomainRateLimitListResponse,
  GeneralSettings,
  NetworkSettings,
  NetworkTestRequest,
  NetworkTestResponse,
  FetchSettings,
  CacheSettings,
  UISettingsResponse,
  UISettingsPayload,
  SettingsExportPayload,
  SettingsImportResponse,
  UpdateChannel,
  UpdateCheckResult,
  UpdateStatus,
  EntryQualityItemsResponse,
  QualityHistoryResponse,
} from "@/types/settings";
import type {
  FilterApplyHistoryResult,
  FilterDraft,
  FilterMatch,
  FilterPreviewResult,
  FilterRevertResult,
  FilterRule,
  FilterWritePayload,
  FilterImpactResult,
  ViewMatchedFeedsResponse,
} from "@/types/filters";
import type {
  MCPFeedCreatePayload,
  MCPFeedUpdatePayload,
  MCPInspectRequest,
  MCPInspectResult,
  MCPOAuthDiscovery,
  MCPOAuthStart,
  MCPServer,
  MCPServerWritePayload,
  MCPOutboundStatus,
  MCPOutboundTokenResponse,
  MCPSuggestRequest,
  MCPSuggestResult,
  MCPTestResult,
  MCPToolsResponse,
} from "@/types/mcp";
import type {
  FavoriteAIState,
  FavoriteContent,
  FavoriteCountResponse,
  FavoriteItem,
  FavoriteKind,
  FavoriteListResponse,
  FavoritePublicAccount,
  FavoritePublicAccountsResponse,
  FavoriteScopeLoadResult,
  FavoriteSource,
  FavoriteStatusResponse,
  FavoriteSyncResult,
  FavoriteSyncResponse,
  SiteCredential,
} from "@/types/favorites";

// 登录 token 存 localStorage（键名见 LS_KEYS.authToken）
const TOKEN_SPEC = LS_KEYS.authToken;

export class ApiError extends Error {
  status: number;
  /** 机器可识别的错误标识（如 plugin_consent_required）；缺省为 undefined。 */
  code?: string;
  /** 429 限流时后端返回的配额重置时间（RFC3339），没有则为 null */
  resetAt: string | null;

  constructor(
    message: string,
    status: number,
    code?: string,
    resetAt: string | null = null,
  ) {
    super(message);
    this.status = status;
    this.code = code;
    this.resetAt = resetAt;
  }
}

function isErrorResponse(value: unknown): value is ApiErrorResponse {
  if (typeof value !== "object" || value === null) return false;
  if (!("error" in value)) return false;
  return typeof (value as { error: unknown }).error === "string";
}

function errorCodeOf(data: unknown): string | undefined {
  if (!isErrorResponse(data)) return undefined;
  return typeof data.code === "string" && data.code ? data.code : undefined;
}

/**
 * 刷新接口在「已有一轮在跑」时返回 409（`refresh already in progress`）。
 * 各刷新入口据此跟随当前轮次显示进度，而不是把「已在刷新」误报成「刷新失败」。
 */
export function isRefreshInProgress(error: unknown): boolean {
  return error instanceof ApiError && error.status === 409;
}

/**
 * 网络失败判别：浏览器判离线、fetch 抛 TypeError、或兜底超时 / 断网产生的 status 0。
 * 这类写操作在离线功能开启时进队列稍后回放；其它错误（4xx / 5xx）照常抛给调用方。
 */
function isOfflineFailure(error: unknown): boolean {
  if (typeof navigator !== "undefined" && navigator.onLine === false) return true;
  if (error instanceof TypeError) return true;
  return error instanceof ApiError && error.status === 0;
}

/** 离线写队列仅在离线阅读功能开启时接管写失败（计划 §子树 C 离线写队列）。 */
function offlineWriteEnabled(): boolean {
  return readOfflineCacheSettings().enabled;
}

async function parseResponse(response: Response): Promise<unknown> {
  const text = await response.text();
  if (!text) return null;

  const contentType = response.headers.get("Content-Type") ?? "";
  if (contentType.includes("application/json")) {
    try {
      return JSON.parse(text) as unknown;
    } catch {
      return text;
    }
  }

  return text;
}

/** 反向代理 / 隧道报错页（如 Cloudflare 502 Bad gateway）的 HTML 特征。 */
function looksLikeHTMLDocument(text: string): boolean {
  const head = text.trimStart().slice(0, 256).toLowerCase();
  return (
    head.startsWith("<!doctype html") ||
    head.startsWith("<html") ||
    head.startsWith("<!--")
  );
}

/** 把网关/服务器错误翻成一句人话；不把整页 HTML 源码直接抛到界面上。 */
function friendlyHTTPStatusMessage(status: number, statusText: string): string {
  switch (status) {
    case 500:
      return apiErrorMessage("http_500");
    case 502:
      return apiErrorMessage("http_502");
    case 503:
      return apiErrorMessage("http_503");
    case 504:
      return apiErrorMessage("http_504");
  }
  const cleanStatus = statusText.trim();
  return cleanStatus
    ? apiErrorMessage("http_status_with_text", {
        status,
        statusText: cleanStatus,
      })
    : apiErrorMessage("http_status", { status });
}

/**
 * Extract error message from response data.
 * 非 JSON 的 HTML 错误页（常见于 Cloudflare / 反向代理 502）不直接透传整页源码，
 * 按状态码给出可读原因；普通文本错误与后端 JSON error 保持原样。
 */
function extractErrorMessage(
  data: unknown,
  fallback: string,
  status?: number,
  statusText = "",
): string {
  if (isErrorResponse(data)) return data.error;
  if (typeof data === "string") {
    const text = data.trim();
    if (text && !looksLikeHTMLDocument(text)) return text;
    if (status !== undefined && looksLikeHTMLDocument(text)) {
      return friendlyHTTPStatusMessage(status, statusText);
    }
  }
  if (status !== undefined && status >= 500) {
    return friendlyHTTPStatusMessage(status, statusText);
  }
  return fallback;
}

/**
 * Create headers with auth token
 */
function createAuthHeaders(): HeadersInit {
  const headers: HeadersInit = { "Content-Type": "application/json" };
  const token = getAuthToken();
  if (token) {
    headers["Authorization"] = `Bearer ${token}`;
  }
  return headers;
}

/**
 * Fetch with auth and error handling for streaming endpoints
 */
async function fetchWithAuth(
  url: string,
  options: RequestInit,
): Promise<Response> {
  const response = await fetch(url, {
    ...options,
    headers: createAuthHeaders(),
  });

  if (!response.ok) {
    const data = await parseResponse(response);
    throw new ApiError(
      extractErrorMessage(
        data,
        response.statusText,
        response.status,
        response.statusText,
      ) || "Request failed",
      response.status,
      errorCodeOf(data),
    );
  }

  return response;
}

/**
 * Read NDJSON lines from a stream
 */
async function* readNDJSONLines<T>(response: Response): AsyncGenerator<T> {
  if (!response.body) {
    throw new ApiError("No response body", 500);
  }

  const reader = response.body.getReader();
  const decoder = new TextDecoder();
  let buffer = "";

  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;

      buffer += decoder.decode(value, { stream: true });
      const lines = buffer.split("\n");
      buffer = lines.pop() || "";

      for (const line of lines) {
        if (line.trim()) {
          try {
            yield JSON.parse(line) as T;
          } catch {
            // Ignore parse errors
          }
        }
      }
    }

    // Process remaining buffer
    if (buffer.trim()) {
      try {
        yield JSON.parse(buffer) as T;
      } catch {
        // Ignore parse errors
      }
    }
  } finally {
    reader.releaseLock();
  }
}

/**
 * Read SSE events from a stream
 */
async function* readSSEEvents<T>(response: Response): AsyncGenerator<T> {
  if (!response.body) {
    throw new ApiError("No response body", 500);
  }

  const reader = response.body.getReader();
  const decoder = new TextDecoder();
  let buffer = "";

  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;

      buffer += decoder.decode(value, { stream: true });
      const lines = buffer.split("\n");
      buffer = lines.pop() || "";

      for (const line of lines) {
        if (line.startsWith("data: ")) {
          try {
            yield JSON.parse(line.slice(6)) as T;
          } catch {
            // Ignore parse errors
          }
        }
      }
    }
  } finally {
    reader.releaseLock();
  }
}

// Token management
export function getAuthToken(): string | null {
  return readLocalValue(TOKEN_SPEC);
}

export function setAuthToken(token: string): void {
  writeLocalValue(TOKEN_SPEC, token);
}

export function clearAuthToken(): void {
  removeLocalValue(TOKEN_SPEC);
  // 复审 P2：登出后把带鉴权取回的 blob 图一并释放，别让旧会话的图片留在内存
  clearAuthedImageCache();
  // 离线缓存 / 写队列按账号隔离：登出一并清掉，避免下一位登录者看到旧账号内容
  void clearAllForAccount();
}

// Callback for handling 401 errors (set by auth store)
let onUnauthorized: (() => void) | null = null;

export function setOnUnauthorized(callback: () => void): void {
  onUnauthorized = callback;
}

/**
 * 普通请求的兜底超时。
 *
 * 用户 2026-09-18 报的现象：推送地址坏了之后「整个软件都会卡死、刷新网页一直转圈」。
 * 后端实测是有超时的（外部调用 10s 断），所以更可能是**前端根本没有超时** ——
 * 只要有一个响应永不回来，界面就会一直转下去，而不是给出失败原因。
 * 这里给普通 JSON 请求加兜底；流式路径（AI 翻译/摘要、OPML 导出、正文抓取）走各自的 fetch，不受影响。
 */
const REQUEST_TIMEOUT_MS = 30_000;

/** 合并「调用方自己的 signal」与兜底超时（浏览器不支持就退化成调用方的 signal） */
function withTimeout(
  existing?: AbortSignal | null,
  timeoutMs: number = REQUEST_TIMEOUT_MS,
): AbortSignal | undefined {
  const timeout =
    typeof AbortSignal !== "undefined" && typeof AbortSignal.timeout === "function"
      ? AbortSignal.timeout(timeoutMs)
      : undefined;
  if (!timeout) return existing ?? undefined;
  if (!existing) return timeout;
  return typeof AbortSignal.any === "function"
    ? AbortSignal.any([existing, timeout])
    : existing;
}

/**
 * request 的可选项：标准 RequestInit + 可选的 timeoutMs（覆盖 30s 兜底）。
 *
 * 大载荷调用（插件动作直调，见 src/plugins/api.ts 的 PLUGIN_INVOKE_TIMEOUT_MS）必须与后端
 * 预算同档，否则后端还没做完、前端就先掐断了 —— 那正是「本来能成却被判超时」。
 */
export type RequestOptions = RequestInit & { timeoutMs?: number };

/**
 * 通用请求器。55-8 起对外导出：插件模块（src/plugins/api.ts）要复用同一套
 * 地址拼接 / 认证头 / 超时与错误映射，别在那边另写一份 fetch。
 */

export async function request<T>(
  path: string,
  options: RequestOptions = {},
): Promise<T> {
  const { timeoutMs = REQUEST_TIMEOUT_MS, ...init } = options;
  const url = `${API_BASE_URL}${path}`;
  const headers = new Headers(init.headers);
  const body = init.body;

  if (body && !(body instanceof FormData) && !headers.has("Content-Type")) {
    headers.set("Content-Type", "application/json");
  }

  // Add auth token if available
  const token = getAuthToken();
  if (token && !headers.has("Authorization")) {
    headers.set("Authorization", `Bearer ${token}`);
  }

  let response: Response;
  try {
    response = await fetch(url, {
      ...init,
      headers,
      signal: withTimeout(init.signal, timeoutMs),
    });
  } catch (error) {
    // 超时要给一句人能看懂的失败原因（别让界面永远转圈）
    if (error instanceof DOMException && error.name === "TimeoutError") {
      throw new ApiError(
        `请求超时：${timeoutMs / 1000} 秒内没有响应（后端可能正卡在某个外部依赖上）`,
        0,
      );
    }
    throw error;
  }

  const method = (init.method ?? "GET").toUpperCase();
  const recordListMeta =
    response.ok && method === "GET" && isOfflineListApiPath(path);
  let listBytes = 0;
  if (recordListMeta) {
    try {
      listBytes = (await response.clone().arrayBuffer()).byteLength;
    } catch {
      listBytes = 0;
    }
  }

  const data = await parseResponse(response);
  if (!response.ok) {
    // Handle 401 Unauthorized
    if (response.status === 401 && onUnauthorized) {
      onUnauthorized();
    }

    const message =
      extractErrorMessage(data, response.statusText, response.status, response.statusText) ||
      "Request failed";
    const resetAt =
      isErrorResponse(data) && typeof data.resetAt === "string"
        ? data.resetAt
        : null;
    throw new ApiError(
      message || "Request failed",
      response.status,
      errorCodeOf(data),
      resetAt,
    );
  }

  if (response.status === 204) {
    return undefined as T;
  }

  if (recordListMeta) {
    void recordOfflineListResponse(path, listBytes).catch(() => undefined);
  }

  return data as T;
}

// Auth API types
export interface AuthUser {
  username: string;
  nickname: string;
  email: string;
  avatarUrl: string;
}

export interface AuthResponse {
  token: string;
  user: AuthUser;
}

export interface AuthStatusResponse {
  exists: boolean;
}

// Auth API functions
export async function checkAuthStatus(): Promise<AuthStatusResponse> {
  return request<AuthStatusResponse>("/api/auth/status");
}

export async function register(
  username: string,
  nickname: string,
  email: string,
  password: string,
): Promise<AuthResponse> {
  return request<AuthResponse>("/api/auth/register", {
    method: "POST",
    body: JSON.stringify({ username, nickname, email, password }),
  });
}

export async function login(
  identifier: string,
  password: string,
): Promise<AuthResponse> {
  return request<AuthResponse>("/api/auth/login", {
    method: "POST",
    body: JSON.stringify({ identifier, password }),
  });
}

export async function getCurrentUser(): Promise<AuthUser> {
  return request<AuthUser>("/api/auth/me");
}

export async function logout(): Promise<void> {
  return request<void>("/api/auth/logout", {
    method: "POST",
  });
}

export interface UpdateProfileRequest {
  nickname?: string;
  email?: string;
  currentPassword?: string;
  newPassword?: string;
  /** 头像：不传 = 不动；空串 = 恢复默认（Gravatar）；其余 = 自定义地址（本地图片前端会压成 data URL） */
  avatarUrl?: string;
}

export interface UpdateProfileResponse {
  user: AuthUser;
  token?: string;
}

export async function updateProfile(
  data: UpdateProfileRequest,
): Promise<UpdateProfileResponse> {
  return request<UpdateProfileResponse>("/api/auth/profile", {
    method: "PUT",
    body: JSON.stringify(data),
  });
}

export async function listFolders(): Promise<Folder[]> {
  return request<Folder[]>("/api/folders");
}

export async function createFolder(payload: {
  name: string;
  parentId?: string;
  type?: ContentType;
}): Promise<Folder> {
  return request<Folder>("/api/folders", {
    method: "POST",
    body: JSON.stringify(payload),
  });
}

export async function updateFolder(
  id: string,
  payload: { name: string; parentId?: string; sortOrder?: number },
): Promise<Folder> {
  return request<Folder>(`/api/folders/${id}`, {
    method: "PUT",
    body: JSON.stringify(payload),
  });
}

export async function deleteFolder(id: string): Promise<void> {
  return request<void>(`/api/folders/${id}`, {
    method: "DELETE",
  });
}

export async function updateFolderType(
  id: string,
  type: ContentType,
): Promise<void> {
  return request<void>(`/api/folders/${id}/type`, {
    method: "PATCH",
    body: JSON.stringify({ type }),
  });
}

export async function deleteFolders(ids: string[]): Promise<void> {
  return request<void>("/api/folders", {
    method: "DELETE",
    body: JSON.stringify({ ids }),
  });
}

export async function listFeeds(folderId?: string): Promise<Feed[]> {
  const params =
    folderId === undefined ? "" : `?folderId=${encodeURIComponent(folderId)}`;
  return request<Feed[]>(`/api/feeds${params}`);
}

export async function createFeed(payload: {
  url: string;
  folderId?: string;
  title?: string;
  type?: ContentType;
  /** 同步源额外字段（contexts 含 create 的声明字段；后端暂未消费时忽略） */
  syncFields?: Record<string, string>;
}): Promise<Feed> {
  return request<Feed>("/api/feeds", {
    method: "POST",
    body: JSON.stringify(payload),
  });
}

export async function updateFeed(
  id: string,
  // title 留空 = 「恢复默认名称」（52-3）：服务端重新抓一次取 feed 标题，抓不到退可读域名名。
  payload: {
    title: string;
    folderId?: string;
    summaryPromptReminder?: string;
    sortOrder?: number;
    /** 同步源托管订阅的新地址（普通 RSS 源仍走 updateFeedUrl 的合并流程） */
    url?: string;
    /** 同步源额外字段 map（空串 = 清除该字段）；编辑弹层传全量，批量设置传本次变化的局部 map；不传 = 不改 */
    syncFields?: Record<string, string>;
  },
): Promise<Feed> {
  return request<Feed>(`/api/feeds/${id}`, {
    method: "PUT",
    body: JSON.stringify(payload),
  });
}

/**
 * 读取「新增订阅」路由策略：当前是否有同步源插件接管新增，及其通用约束。
 * 契约见设计定稿 §3.3 / §3.5；后端未启用 / 老版本时按 inactive 兜底。
 */
export function getSyncAddPolicy(): Promise<SyncSourceAddPolicy> {
  return request<SyncSourceAddPolicy>("/api/sync-source/add-policy").then(
    (data) => ({
      active: Boolean(data?.active),
      pluginId: data?.pluginId || undefined,
      pluginName: data?.pluginName || undefined,
      allowNestedFolders: data?.allowNestedFolders ?? true,
      feedOperations: data?.feedOperations ?? [],
      feedFields: data?.feedFields ?? [],
      unavailableReason: data?.unavailableReason || undefined,
    }),
  );
}

/** 只挪文件夹、不动标题（52-5 自动分组用；走 updateFeed 会白白触发一次重抓取） */
export async function moveFeedToFolder(
  id: string,
  folderId: string | null,
): Promise<Feed> {
  return request<Feed>(`/api/feeds/${id}/folder`, {
    method: "PATCH",
    body: JSON.stringify({ folderId: folderId ?? "" }),
  });
}

export async function deleteFeed(id: string): Promise<void> {
  return request<void>(`/api/feeds/${id}`, {
    method: "DELETE",
  });
}

/** 订阅级覆盖自动翻译/自动摘要/质量打分/正文打开方式（传 null 表示跟随全局） */
export async function updateFeedAI(
  id: string,
  payload: {
    autoTranslate?: boolean | null;
    autoSummary?: boolean | null;
    qualityAutoScore?: boolean | null;
    articleMode?: FeedArticleMode | null;
    readerMode?: boolean | null;
  },
): Promise<Feed> {
  return request<Feed>(`/api/feeds/${id}/ai`, {
    method: "PATCH",
    body: JSON.stringify(payload),
  });
}

/** 订阅级图标角标覆盖（传 null 恢复跟随全局） */
export async function updateFeedIconBadgeOverrides(
  id: string,
  overrides: FeedIconBadgeOverrides | null,
): Promise<Feed> {
  return request<Feed>(`/api/feeds/${id}/icon-badge-overrides`, {
    method: "PATCH",
    body: JSON.stringify({ overrides }),
  });
}

/** 订阅级代理覆盖（14 批）：跟随上级 / 走代理 / 直连 + 可选「单独指定一套」 */
export async function updateFeedProxy(
  id: string,
  payload: ProxyOverridePayload,
): Promise<FeedProxyResponse> {
  return request<FeedProxyResponse>(`/api/feeds/${id}/proxy`, {
    method: "PATCH",
    body: JSON.stringify(payload),
  });
}

/** 文件夹级代理覆盖（14 批）：子文件夹与该文件夹下的订阅都跟着变 */
export async function updateFolderProxy(
  id: string,
  payload: ProxyOverridePayload,
): Promise<FolderProxyResponse> {
  return request<FolderProxyResponse>(`/api/folders/${id}/proxy`, {
    method: "PATCH",
    body: JSON.stringify(payload),
  });
}

/**
 * 代理按来源生效的一览（14 批）：全局一份 + 所有文件夹/订阅 + 各自**实际生效**的结果 + 计数。
 * 设置 → 网络「按来源覆盖」段与管理面板都用它，行上的「走代理 · 来自：文件夹『技术』」就是 effective。
 */
export async function getProxySources(): Promise<ProxySourceOverview> {
  return request<ProxySourceOverview>("/api/proxy/sources");
}

/** 智能代理按域学到的结论（50 批 2.2） */
export async function getProxyMemory(): Promise<ProxyDomainMemoryItem[]> {
  return request<ProxyDomainMemoryItem[]>("/api/proxy/memory");
}

/** 清空智能代理的域记忆，让它重新学；返回清掉的条数 */
export async function clearProxyMemory(): Promise<{ cleared: number }> {
  return request<{ cleared: number }>("/api/proxy/memory", { method: "DELETE" });
}

/** 域名级代理规则（代理作用域 · 迁移 45） */
export async function getProxyRules(): Promise<ProxyRule[]> {
  return request<ProxyRule[]>("/api/proxy/rules");
}

export async function createProxyRule(
  input: ProxyRuleInput,
): Promise<ProxyRule> {
  return request<ProxyRule>("/api/proxy/rules", {
    method: "POST",
    body: JSON.stringify(input),
  });
}

export async function updateProxyRule(
  id: string,
  input: ProxyRuleInput,
): Promise<ProxyRule> {
  return request<ProxyRule>(`/api/proxy/rules/${id}`, {
    method: "PUT",
    body: JSON.stringify(input),
  });
}

export async function deleteProxyRule(id: string): Promise<void> {
  return request<void>(`/api/proxy/rules/${id}`, { method: "DELETE" });
}

/** 合并前的一侧：这个订阅有几条、几条星标（给确认弹框显示「两边各有几条」） */
export interface FeedMergeSide {
  id: string;
  title: string;
  entries: number;
  starred: number;
}

/** 合并预览：把 sourceId 换成 url 时，目标地址属于哪个订阅（null = 没撞车） */
export interface FeedMergePreview {
  source: FeedMergeSide;
  target: FeedMergeSide | null;
}

/**
 * 合并预览（RSSHub 换实例后两个订阅撞成同一地址时用）。
 *
 * 前端在换地址**之前**探一次，撞上就弹「确认合并」；不撞车才直接 PATCH。
 * 后端 PATCH 那边也有 409 兜底，两条路都能兜住。
 */
export async function getFeedMergePreview(
  sourceId: string,
  url: string,
): Promise<FeedMergePreview> {
  return request<FeedMergePreview>(
    `/api/feeds/merge-preview?sourceId=${encodeURIComponent(sourceId)}&url=${encodeURIComponent(url)}`,
  );
}

/** 把一个订阅并入另一个：保留 target，source 的条目/星标/分类并过去，然后 source 被删掉 */
export async function mergeFeed(
  sourceId: string,
  targetId: string,
): Promise<{ targetId: string; movedEntries: number; dedupedEntries: number }> {
  return request<{ targetId: string; movedEntries: number; dedupedEntries: number }>(
    `/api/feeds/${sourceId}/merge`,
    { method: "POST", body: JSON.stringify({ targetId }) },
  );
}

/** 改订阅地址（RSSHub 换实例域名等；只改地址，不动标题/文件夹） */
export async function updateFeedUrl(id: string, url: string): Promise<Feed> {
  return request<Feed>(`/api/feeds/${id}/url`, {
    method: "PATCH",
    body: JSON.stringify({ url }),
  });
}

export async function updateFeedType(
  id: string,
  type: ContentType,
): Promise<void> {
  return request<void>(`/api/feeds/${id}/type`, {
    method: "PATCH",
    body: JSON.stringify({ type }),
  });
}

export async function deleteFeeds(ids: string[]): Promise<void> {
  return request<void>("/api/feeds", {
    method: "DELETE",
    body: JSON.stringify({ ids }),
  });
}

/**
 * 刷新全部订阅。force = 强制拉取（用户 11-19）：忽略 etag/last-modified 与
 * 「同主机多久内不重复抓」的等待，整轮重抓。
 */
export async function refreshAllFeeds(force = false): Promise<void> {
  const result = await request<void>("/api/feeds/refresh", {
    method: "POST",
    body: JSON.stringify({ force }),
  });
  notifyRefreshStarted();
  return result;
}

/** 只刷新指定订阅（按文件夹 / 单个源 / 某个视图刷新都用它） */
export async function refreshFeeds(
  ids: (string | number)[],
  force = false,
): Promise<void> {
  const result = await request<void>("/api/feeds/refresh", {
    method: "POST",
    body: JSON.stringify({ feedIds: ids.map(String), force }),
  });
  notifyRefreshStarted();
  return result;
}

/**
 * 发起刷新后立刻让 `["refreshStatus"]` 重取一次。
 *
 * 刷新是后台跑的（POST 立刻 204），前端只能靠轮询状态接口感知进度。而
 * `useRefreshStatus` 的轮询间隔是按**上一次已知状态**定的：空闲 15 秒、刷新中 2 秒
 * —— 也就是说「从空闲切到刷新中」这一跳，最多要等 15 秒才会被前端发现。
 * 十几秒的刷新（常见情况）在这期间早就跑完了，用户点完刷新去悬停刷新按钮，
 * 看到的永远是「上次刷新 · N 源」那行固定摘要，逐源列表一帧都看不到
 * （用户 9-25 反馈「刷新列表不会变动，固定就显示那几个」）。
 *
 * 放在 api 层而不是各调用点：刷新入口有中栏按钮、侧栏右键、设置页「全部刷新」、
 * 自动刷新历史重试等 6 处，逐个加容易漏。
 */
function notifyRefreshStarted(): void {
  void queryClient.invalidateQueries({ queryKey: ["refreshStatus"] });
}

export interface RefreshStatus {
  isRefreshing: boolean;
  lastRefreshedAt?: string;
  /** 本轮刷新开始时间（仅刷新中返回）—— 悬浮浮层算「已跑时长」用 */
  startedAt?: string;
  /** 本次刷新要刷的源数（仅刷新中返回） */
  total?: number;
  /** 最近一轮刷新是谁触发的：manual（手动）/ auto（定时器）—— 12-17 */
  trigger?: "manual" | "auto";
  /** 本次刷新已完成数（仅刷新中返回） */
  completed?: number;
  /**
   * 最近一轮刷新里每个订阅的结果（用户 11-8：刷新完要告诉用户「一共更新了多少条」并能看明细）。
   * 刷新中带上的是**已完成部分**（悬浮浮层逐源显示用）；空闲时是完整结果（刷新结果弹框用）。
   */
  results?: RefreshFeedResult[];
}

/** 单个订阅在一次刷新里的结果 */
export interface RefreshFeedResult {
  feedId: string;
  title: string;
  iconPath?: string;
  new: number;
  updated: number;
  error?: string;
  /** 22-4：定时刷新里因连续失败退避被跳过（手动刷新不会有这一项） */
  skipped?: boolean;
}

export async function getRefreshStatus(): Promise<RefreshStatus> {
  return request<RefreshStatus>("/api/feeds/refresh");
}

/**
 * 关键词检索条目（标题/正文/作者/链接），搜索弹窗用。
 * 后端走子串匹配而不是 FTS5 —— unicode61 分词下中文只能从词首前缀命中，不可用。
 */
export interface SearchEntriesOptions {
  limit?: number;
  offset?: number;
  feedId?: string;
  unreadOnly?: boolean;
  starredOnly?: boolean;
  /** 搜索模式：semantic=语义（不可用时后端自动回退关键词并标 degraded）；缺省 = 关键词 */
  mode?: "keyword" | "semantic";
}

export async function searchEntries(
  query: string,
  options: SearchEntriesOptions = {},
): Promise<EntryListResponse> {
  const params = new URLSearchParams({
    q: query,
    limit: String(options.limit ?? 30),
    offset: String(options.offset ?? 0),
  });
  if (options.feedId) params.set("feedId", options.feedId);
  if (options.unreadOnly) params.set("unreadOnly", "true");
  if (options.starredOnly) params.set("starredOnly", "true");
  if (options.mode === "semantic") params.set("mode", "semantic");
  return request<EntryListResponse>(`/api/entries/search?${params.toString()}`);
}

/** 找与某条相似的条目（issue #23，语义 KNN）。失败时抛 ApiError，code 为机器可读原因。 */
export async function getSimilarEntries(
  entryId: string,
  limit = 10,
): Promise<EntryListResponse> {
  return request<EntryListResponse>(
    `/api/entries/${encodeURIComponent(entryId)}/similar?limit=${limit}`,
  );
}

/** 语义检索索引状态（设置页状态卡轮询）。 */
export async function getEmbeddingStatus(): Promise<EmbeddingStatus> {
  return request<EmbeddingStatus>("/api/ai/embedding/status");
}

/** 重建语义索引（换模型 / 维度变化 / 手工修复；异步，先探测再重建）。 */
export async function rebuildEmbeddingIndex(): Promise<EmbeddingRebuildResult> {
  return request<EmbeddingRebuildResult>("/api/ai/embedding/rebuild", {
    method: "POST",
  });
}

/** 补全范围内缺失条目的向量（days 缺省用设置里的范围；retryFailed 同时重试失败项）。 */
export async function backfillEmbeddingIndex(
  options: { days?: number; retryFailed?: boolean } = {},
): Promise<{ queued: number }> {
  return request<{ queued: number }>("/api/ai/embedding/backfill", {
    method: "POST",
    body: JSON.stringify(options),
  });
}

export async function previewFeed(url: string): Promise<FeedPreview> {
  const params = new URLSearchParams({ url });
  return request<FeedPreview>(`/api/feeds/preview?${params.toString()}`);
}

export async function listEntries(
  params: EntryListParams = {},
  signal?: AbortSignal,
): Promise<EntryListResponse> {
  const searchParams = new URLSearchParams();

  if (params.feedId !== undefined) {
    searchParams.set("feedId", String(params.feedId));
  }
  if (params.folderId !== undefined) {
    searchParams.set("folderId", String(params.folderId));
  }
  if (params.viewId !== undefined) {
    searchParams.set("viewId", String(params.viewId));
  }
  if (params.contentType !== undefined) {
    searchParams.set("contentType", params.contentType);
  }
  if (params.unreadOnly) {
    searchParams.set("unreadOnly", "true");
  }
  if (params.starredOnly) {
    searchParams.set("starredOnly", "true");
  }
  if (params.hasThumbnail) {
    searchParams.set("hasThumbnail", "true");
  }
  if (params.includeMuted) {
    searchParams.set("includeMuted", "true");
  }
  if (params.mutedOnly) {
    searchParams.set("mutedOnly", "true");
  }
  if (params.foldedOnly) {
    searchParams.set("foldedOnly", "true");
  }
  if (params.refresh) {
    searchParams.set("refresh", "true");
  }
  if (params.limit !== undefined) {
    searchParams.set("limit", String(params.limit));
  }
  if (params.offset !== undefined) {
    searchParams.set("offset", String(params.offset));
  }

  const queryString = searchParams.toString();
  const path = queryString ? `/api/entries?${queryString}` : "/api/entries";
  return request<EntryListResponse>(path, { signal });
}

export async function countEntries(
  params: EntryListParams = {},
  signal?: AbortSignal,
): Promise<EntryCountResponse> {
  const searchParams = new URLSearchParams();
  if (params.feedId !== undefined) searchParams.set("feedId", String(params.feedId));
  if (params.folderId !== undefined) searchParams.set("folderId", String(params.folderId));
  if (params.viewId !== undefined) searchParams.set("viewId", String(params.viewId));
  if (params.contentType !== undefined) searchParams.set("contentType", params.contentType);
  if (params.unreadOnly) searchParams.set("unreadOnly", "true");
  if (params.starredOnly) searchParams.set("starredOnly", "true");
  if (params.hasThumbnail) searchParams.set("hasThumbnail", "true");
  if (params.includeMuted) searchParams.set("includeMuted", "true");
  if (params.mutedOnly) searchParams.set("mutedOnly", "true");
  if (params.foldedOnly) searchParams.set("foldedOnly", "true");
  const queryString = searchParams.toString();
  const path = queryString ? `/api/entries/count?${queryString}` : "/api/entries/count";
  return request<EntryCountResponse>(path, { signal });
}

export async function getEntry(
  id: string,
  signal?: AbortSignal,
): Promise<Entry> {
  return request<Entry>(`/api/entries/${id}`, { signal });
}

async function patchEntryReadRaw(id: string, read: boolean): Promise<void> {
  return request<void>(`/api/entries/${id}/read`, {
    method: "PATCH",
    body: JSON.stringify({ read }),
  });
}

async function patchEntryStarredRaw(id: string, starred: boolean): Promise<void> {
  return request<void>(`/api/entries/${id}/starred`, {
    method: "PATCH",
    body: JSON.stringify({ starred }),
  });
}

export async function updateEntryReadStatus(
  id: string,
  read: boolean,
): Promise<void> {
  try {
    await patchEntryReadRaw(id, read);
  } catch (error) {
    // 离线且功能开启：乐观更新已在调用方生效，这笔写操作进队列待联网回放
    if (offlineWriteEnabled() && isOfflineFailure(error)) {
      await enqueueOp("read", id, read);
      return;
    }
    throw error;
  }
}

export async function updateManyEntryReadStatus(
  ids: string[],
  read: boolean,
): Promise<void> {
  try {
    await request<void>("/api/entries/read", {
      method: "PATCH",
      body: JSON.stringify({ ids, read }),
    });
  } catch (error) {
    if (offlineWriteEnabled() && isOfflineFailure(error) && ids.length > 0) {
      await Promise.all(ids.map((id) => enqueueOp("read", id, read)));
      return;
    }
    throw error;
  }
}

/**
 * 抓正文（阅读模式）。抓完由后端落库 `readableContent`，重复调用幂等。
 * `signal` 给预载用 —— 滚出视口时能把这趟请求掐掉。
 * `force` 忽略已缓存正文强制重抓；`rescore` 抓完让后端对该条异步重打分
 * （仅用户主动抓取时传 true，后台预载一律不传）。
 */
export async function fetchReadableContent(
  id: string,
  signal?: AbortSignal,
  force = false,
  rescore = false,
): Promise<string> {
  const params = new URLSearchParams();
  if (force) params.set("force", "1");
  if (rescore) params.set("rescore", "1");
  const qs = params.toString();
  const query = qs ? `?${qs}` : "";
  const response = await request<{ readableContent: string }>(
    `/api/entries/${id}/fetch-readable${query}`,
    {
      method: "POST",
      signal,
    },
  );
  return response.readableContent;
}

export async function markAllAsRead(params: MarkAllReadParams): Promise<void> {
  return request<void>("/api/entries/mark-read", {
    method: "POST",
    body: JSON.stringify(params),
  });
}

export async function getUnreadCounts(): Promise<UnreadCountsResponse> {
  return request<UnreadCountsResponse>("/api/unread-counts");
}


/** 单个订阅的条目统计（编辑订阅弹窗顶部统计条）：最新条目 / 近 28 天日均 / 过去 4 周。 */
export async function getFeedStats(id: string): Promise<FeedStats> {
  return request<FeedStats>(`/api/feeds/${id}/stats`);
}

export async function updateEntryStarred(
  id: string,
  starred: boolean,
): Promise<void> {
  try {
    await patchEntryStarredRaw(id, starred);
  } catch (error) {
    if (offlineWriteEnabled() && isOfflineFailure(error)) {
      await enqueueOp("starred", id, starred);
      return;
    }
    throw error;
  }
}

/**
 * 回放离线写队列：按入队时间把已读 / 星标操作补发给后端。
 * 由启动引导、online 事件、进入设置页触发；4xx 丢弃、网络失败留待下次（队列模块语义）。
 * 返回本轮成功回放的条数。
 */
export async function flushPendingOfflineOps(): Promise<number> {
  return flushOfflineQueue(async (op) => {
    if (op.kind === "read") {
      await patchEntryReadRaw(op.entryId, op.value);
    } else {
      await patchEntryStarredRaw(op.entryId, op.value);
    }
  });
}

/**
 * 每条保存视图当前命中的条目数（侧栏「视图」那一段的数量角标）。
 * 后端一次扫描算出全部视图的数，所以侧栏只发一个请求。
 */
export async function getViewCounts(
  contentType?: ListViewType,
): Promise<ViewCountsResponse> {
  // 「推荐」是一级混排视图，不是后端内容类型（后端对未知 contentType 返回 400）；
  // 这不是内容类型过滤，按不传处理，避免把字面量 recommended 发给接口。
  const effectiveContentType =
    contentType && contentType !== "recommended" ? contentType : undefined;
  const query = effectiveContentType
    ? `?contentType=${encodeURIComponent(effectiveContentType)}`
    : "";
  return request<ViewCountsResponse>(`/api/filters/view-counts${query}`);
}

/**
 * 取消单条条目的静音 —— 规则写上去的标记由用户手动反悔：
 * 清掉 muted/filter_id，并让这条回到未读流里。
 */
export async function unmuteEntry(id: string): Promise<void> {
  return request<void>(`/api/entries/${id}/unmute`, { method: "POST" });
}

export async function startImportOPML(file: File): Promise<void> {
  const formData = new FormData();
  formData.append("file", file);

  const url = `${API_BASE_URL}/api/opml/import`;
  const headers: HeadersInit = {};
  const token = getAuthToken();
  if (token) {
    headers["Authorization"] = `Bearer ${token}`;
  }

  const response = await fetch(url, {
    method: "POST",
    headers,
    body: formData,
  });

  if (!response.ok) {
    const text = await response.text();
    throw new ApiError(text || "Import failed", response.status);
  }
}

export async function cancelImportOPML(): Promise<boolean> {
  const result = await request<{ cancelled: boolean }>("/api/opml/import", {
    method: "DELETE",
  });
  return result.cancelled;
}

export function watchImportStatus(
  onUpdate: (task: ImportTask) => void,
): () => void {
  const url = `${API_BASE_URL}/api/opml/import/status`;
  let cancelled = false;

  const connect = async () => {
    try {
      const headers: HeadersInit = {};
      const token = getAuthToken();
      if (token) {
        headers["Authorization"] = `Bearer ${token}`;
      }
      const response = await fetch(url, { headers });
      if (!response.ok || !response.body) return;

      const reader = response.body.getReader();
      const decoder = new TextDecoder();
      let buffer = "";

      while (!cancelled) {
        const { done, value } = await reader.read();
        if (done) break;

        buffer += decoder.decode(value, { stream: true });
        const lines = buffer.split("\n");
        buffer = lines.pop() || "";

        for (const line of lines) {
          if (line.startsWith("data: ")) {
            try {
              const task = JSON.parse(line.slice(6)) as ImportTask;
              onUpdate(task);

              // Stop if done, error, or cancelled
              if (
                task.status === "done" ||
                task.status === "error" ||
                task.status === "cancelled"
              ) {
                cancelled = true;
                reader.cancel();
                return;
              }
            } catch {
              // ignore parse errors
            }
          }
        }
      }
    } catch {
      // connection error, ignore
    }
  };

  connect();

  return () => {
    cancelled = true;
  };
}

export async function exportOPML(): Promise<void> {
  const headers: HeadersInit = {};
  const token = getAuthToken();
  if (token) {
    headers["Authorization"] = `Bearer ${token}`;
  }

  const response = await fetch(`${API_BASE_URL}/api/opml/export`, { headers });
  if (!response.ok) {
    throw new ApiError("Export failed", response.status);
  }
  const blob = await response.blob();
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url;
  a.download = "krss.opml";
  document.body.appendChild(a);
  a.click();
  document.body.removeChild(a);
  URL.revokeObjectURL(url);
}

export async function getAISettings(): Promise<AISettings> {
  return request<AISettings>("/api/settings/ai");
}

export async function updateAISettings(
  settings: AISettings,
): Promise<AISettings> {
  return request<AISettings>("/api/settings/ai", {
    method: "PUT",
    body: JSON.stringify(settings),
  });
}

export async function testAIConnection(
  config: AITestRequest,
): Promise<AITestResponse> {
  return request<AITestResponse>("/api/settings/ai/test", {
    method: "POST",
    body: JSON.stringify(config),
  });
}

/** 探测提供商可用模型（设置页的「探测模型」） */
export async function listAIModels(config: {
  provider: string;
  apiKey: string;
  baseUrl: string;
}): Promise<{ models: string[] }> {
  return request<{ models: string[] }>("/api/settings/ai/models", {
    method: "POST",
    body: JSON.stringify(config),
  });
}

export async function getGeneralSettings(): Promise<GeneralSettings> {
  return request<GeneralSettings>("/api/settings/general");
}

/** 给最近 N 条条目做 AI 质量打分（设置页「给最近 20 篇打分」预览）
 *  后端 POST /api/ai/quality/recent，返回 entryId → 打分结果 */
export async function scoreRecentQuality(
  limit = 20,
): Promise<EntryQualityItemsResponse> {
  return request<EntryQualityItemsResponse>("/api/ai/quality/recent", {
    method: "POST",
    body: JSON.stringify({ limit }),
  });
}

/** 给指定条目批量做 AI 质量打分（POST /api/ai/quality/batch） */
export async function scoreBatchQuality(
  entryIds: string[],
): Promise<EntryQualityItemsResponse> {
  return request<EntryQualityItemsResponse>("/api/ai/quality/batch", {
    method: "POST",
    body: JSON.stringify({ entryIds }),
  });
}

/** 只读地读取已打过分的历史记录（GET /api/ai/quality/history?limit=N，按最近一次打分时间倒序，不触发打分） */
export async function getQualityHistory(
  limit = 20,
): Promise<QualityHistoryResponse> {
  return request<QualityHistoryResponse>(
    `/api/ai/quality/history?limit=${limit}`,
  );
}

/** 只读地读取某些条目已缓存的质量标签（GET /api/ai/quality/labels?entryIds=a,b） */
export async function getQualityLabels(
  entryIds: string[],
): Promise<EntryQualityItemsResponse> {
  const query = encodeURIComponent(entryIds.join(","));
  return request<EntryQualityItemsResponse>(
    `/api/ai/quality/labels?entryIds=${query}`,
  );
}

/** 手动重新打分：后端异步执行，返回 202 后由前端补拉质量标签（issue #12）。 */
export async function rescoreEntryQuality(id: string): Promise<void> {
  await request<{ status: string }>(`/api/entries/${id}/quality/rescore`, {
    method: "POST",
  });
}

// ---------- 阅读判定层（阅读画像 + 值得读分组） ----------

/** 阅读画像：只读的自动画像（由阅读记录归纳，想看 / 不想看两面）；空 = 尚未学习（不判定）。 */
export interface ReadingProfile {
  /** 从阅读记录归纳出的行为画像（后端生成，可被重新生成 / 清空）；空 = 尚未学习 */
  learned?: string;
  /** 学习画像最近更新时间（RFC3339）；空 = 尚未学习 */
  learnedAt?: string;
  /** 近期 7 天窗口的短期变化（≤100 字），不写进稳定画像 */
  shortTerm?: string;
  shortTermAt?: string;
}

/** 单条条目的阅读判定结果（只读；未判定的条目不出现在返回里）。 */
export interface DecisionLabel {
  entryId: string;
  /** 0..1：想读程度（4 档概率加权位置） */
  want: number;
  /** 0..1：命中「不想看」画像的概率 */
  skipProb: number;
  confidence: number;
}

/** 读取自动阅读画像（GET /api/ai/reading-profile）。learned 为空表示尚未学习。 */
export async function getReadingProfile(): Promise<ReadingProfile> {
  return request<ReadingProfile>("/api/ai/reading-profile");
}

/**
 * 打开条目详情埋点：`open_count++`、`opened_at=now`（幂等）。
 * 失败静默不打断阅读；每会话每条只调一次由调用方去重。
 */
export async function openEntry(
  id: string,
): Promise<{ entryId: string; openCount: number; openedAt: string }> {
  return request<{ entryId: string; openCount: number; openedAt: string }>(
    `/api/entries/${id}/open`,
    { method: "POST" },
  );
}

/**
 * 推荐列表曝光上报（迁移 95）：一屏一次批量上报，后端累加 shown_count / last_shown_at。
 * 失败静默；调用方按会话对同一屏去重，避免重复累加触发「展示衰减」。
 */
export async function recordRecommendationImpressions(
  entryIds: string[],
): Promise<{ recorded: number }> {
  return request<{ recorded: number }>("/api/entries/impressions", {
    method: "POST",
    body: JSON.stringify({ entryIds }),
  });
}

/** 详情停留时长上报（毫秒）：页面可见且 30s 内有过操作才累计，单次上限由后端限制 10 分钟。 */
export async function recordEntryDwell(
  entryId: string,
  dwellMs: number,
): Promise<{ recorded: boolean }> {
  return request<{ recorded: boolean }>(
    `/api/entries/${encodeURIComponent(entryId)}/dwell`,
    {
      method: "POST",
      body: JSON.stringify({ dwellMs }),
      keepalive: true,
    },
  );
}

/** 读推荐设置（极简化后只剩探索程度预设）。 */
export async function getRecommendPreferences(): Promise<RecommendationPreferences> {
  return request<RecommendationPreferences>("/api/settings/recommend");
}

/** 保存推荐设置（PUT 局部合并，未传字段保留已存值；调用方可只传需要变更的字段）。 */
export async function updateRecommendPreferences(
  prefs: Partial<RecommendationPreferences>,
): Promise<RecommendationPreferences> {
  return request<RecommendationPreferences>("/api/settings/recommend", {
    method: "PUT",
    body: JSON.stringify(prefs),
  });
}

/** 条目推荐诊断：为什么进 / 没进推荐 + 打分拆解、少看约束与外部记忆命中。 */
export async function diagnoseRecommendEntry(entryId: string): Promise<RecommendDiagnosis> {
  return request<RecommendDiagnosis>(
    `/api/recommend/diagnose?entryId=${encodeURIComponent(entryId)}`,
  );
}

/** 读取当前生效的少看约束列表（只返回生效中，按 created_at DESC）。 */
export async function listRecommendConstraints(): Promise<{ items: RecommendConstraint[] }> {
  return request<{ items: RecommendConstraint[] }>("/api/recommend/constraints");
}

/** 新增一条少看约束（维度 + 值；展示名 label 可选）。 */
export async function createRecommendConstraint(input: {
  dimension: RecommendConstraintDimension;
  value: string;
  label?: string;
}): Promise<RecommendConstraint> {
  return request<RecommendConstraint>("/api/recommend/constraints", {
    method: "POST",
    body: JSON.stringify(input),
  });
}

/** 撤销一条少看约束（后端主键可能为数字，前端归一化为字符串再拼路径）。 */
export async function deleteRecommendConstraint(
  id: number | string,
): Promise<{ revoked: boolean }> {
  return request<{ revoked: boolean }>(
    `/api/recommend/constraints/${encodeURIComponent(String(id))}`,
    { method: "DELETE" },
  );
}

/** 读取某篇条目可用的负反馈选项（标签多选 + 少看作者 / 订阅）。 */
export async function getRecommendFeedbackOptions(entryId: string): Promise<FeedbackOptions> {
  return request<FeedbackOptions>(
    `/api/recommend/entries/${encodeURIComponent(entryId)}/feedback-options`,
  );
}

/** 多看这类：显式正向信号（正例，不写约束）；置假只清自身。 */
export async function setEntryMoreLike(
  id: string,
  value: boolean,
): Promise<{ entryId: string; moreLike: boolean }> {
  return request<{ entryId: string; moreLike: boolean }>(
    `/api/entries/${encodeURIComponent(id)}/more-like`,
    { method: "POST", body: JSON.stringify({ value }) },
  );
}

/** 读取外部记忆 Provider 状态（未配置 / 已连接 / 上次召回 / 缓存 / 错误）。 */
export async function getRecommendMemoryStatus(): Promise<MemoryStatus> {
  return request<MemoryStatus>("/api/recommend/memory/status");
}

/** 强制重新召回外部记忆并返回最新状态（失败仍 200，不 500）。 */
export async function refreshRecommendMemory(): Promise<MemoryStatus> {
  return request<MemoryStatus>("/api/recommend/memory/refresh", { method: "POST" });
}

/** 读完埋点：`read_completed=1` 且 `read=1`（幂等）；失败静默。 */
export async function markEntryReadComplete(
  id: string,
): Promise<{ entryId: string; readCompleted: boolean; read: boolean }> {
  return request<{ entryId: string; readCompleted: boolean; read: boolean }>(
    `/api/entries/${id}/read-complete`,
    { method: "POST" },
  );
}

/** 不感兴趣（可撤销）：置/清 `not_interested`；置真同时标已读，不删条目。 */
export async function setEntryNotInterested(
  id: string,
  value: boolean,
): Promise<{ entryId: string; notInterested: boolean }> {
  return request<{ entryId: string; notInterested: boolean }>(
    `/api/entries/${id}/not-interested`,
    { method: "POST", body: JSON.stringify({ value }) },
  );
}

/** 感兴趣（可撤销）：置/清 `interested`；置真同时标已读，并与不感兴趣互斥。 */
export async function setEntryInterested(
  id: string,
  value: boolean,
): Promise<{ entryId: string; interested: boolean }> {
  return request<{ entryId: string; interested: boolean }>(
    `/api/entries/${id}/interested`,
    { method: "POST", body: JSON.stringify({ value }) },
  );
}

/** 从阅读记录学习画像（手动重学）；失败后端不动旧值，前端保留旧文本并报错。 */
export async function learnReadingProfile(): Promise<{
  learned: string;
  learnedAt: string;
  shortTerm?: string;
  shortTermAt?: string;
  positive: number;
  negative: number;
  trigger?: string;
}> {
  return request<{
    learned: string;
    learnedAt: string;
    shortTerm?: string;
    shortTermAt?: string;
    positive: number;
    negative: number;
    trigger?: string;
  }>("/api/ai/reading-profile/learn", { method: "POST" });
}

/** 清空自动画像（回到冷启动：learned 为空 = 无画像）。 */
export async function clearReadingProfileLearned(): Promise<{
  learned: string;
  learnedAt: string;
}> {
  return request<{ learned: string; learnedAt: string }>(
    "/api/ai/reading-profile/learned",
    { method: "DELETE" },
  );
}

/**
 * 批量取已落库的阅读判定标签（GET /api/ai/decision/labels?entryIds=1,2）。
 * 只返回已判定的条目；未判定的不在返回值里，调用方按「普通」归组。
 */
export async function getDecisionLabels(
  entryIds: string[],
): Promise<DecisionLabel[]> {
  if (entryIds.length === 0) return [];
  const query = encodeURIComponent(entryIds.join(","));
  const data = await request<{ items: DecisionLabel[] | null }>(
    `/api/ai/decision/labels?entryIds=${query}`,
  );
  return data.items ?? [];
}

/**
 * 后台异步重判：把「没有判定记录 或 画像已过期」的条目排队重打。
 * 返回排队条数；判定结果随后由列表按 labels 接口拉取。
 */
export async function rescoreDecisions(limit = 200): Promise<{ queued: number }> {
  return request<{ queued: number }>("/api/ai/decision/rescore", {
    method: "POST",
    body: JSON.stringify({ limit }),
  });
}

/** 检查 Krss 自身是否有新版本（后端按当前更新通道请求源并缓存 10 分钟） */
export async function checkForUpdate(): Promise<UpdateCheckResult> {
  return request<UpdateCheckResult>("/api/update/check");
}

/** 切换更新通道（stable | dev）；后端写 settings 并清空检查缓存 */
export async function setUpdateChannel(
  channel: UpdateChannel,
): Promise<{ channel: UpdateChannel }> {
  return request<{ channel: UpdateChannel }>("/api/update/channel", {
    method: "PUT",
    body: JSON.stringify({ channel }),
  });
}

/**
 * 开始安装当前通道的最新版本（后端只允许比当前新，不提供降级）；异步，进度看状态接口。
 * useProxy=true 时强制走「设置 → 网络」里已启用的全局代理下载（绕开智能档直连判定）。
 */
export async function applyUpdate(options: { useProxy?: boolean } = {}): Promise<{
  status: string;
}> {
  return request<{ status: string }>("/api/update/apply", {
    method: "POST",
    body: JSON.stringify({ useProxy: options.useProxy === true }),
  });
}

/** 取消正在进行的更新下载（尚未进入切换/重启阶段时有效），取消后状态回到 idle */
export async function cancelUpdate(): Promise<{ status: string }> {
  return request<{ status: string }>("/api/update/cancel", {
    method: "POST",
  });
}

/** 更新器当前阶段 / 进度 / 错误 / 上次结果；服务重启期间请求会失败，需重试 */
export async function getUpdateStatus(): Promise<UpdateStatus> {
  return request<UpdateStatus>("/api/update/status");
}

export async function updateGeneralSettings(
  settings: GeneralSettings,
): Promise<GeneralSettings> {
  return request<GeneralSettings>("/api/settings/general", {
    method: "PUT",
    body: JSON.stringify(settings),
  });
}

export async function getNetworkSettings(): Promise<NetworkSettings> {
  return request<NetworkSettings>("/api/settings/network");
}

export async function updateNetworkSettings(
  settings: NetworkSettings,
): Promise<NetworkSettings> {
  return request<NetworkSettings>("/api/settings/network", {
    method: "PUT",
    body: JSON.stringify(settings),
  });
}

export async function getAppearanceSettings(): Promise<AppearanceSettings> {
  return request<AppearanceSettings>("/api/settings/appearance");
}

export async function updateAppearanceSettings(
  settings: AppearanceSettings,
): Promise<AppearanceSettings> {
  return request<AppearanceSettings>("/api/settings/appearance", {
    method: "PUT",
    body: JSON.stringify(settings),
  });
}

export async function testNetworkProxy(
  config: NetworkTestRequest,
): Promise<NetworkTestResponse> {
  return request<NetworkTestResponse>("/api/settings/network/test", {
    method: "POST",
    body: JSON.stringify(config),
  });
}

export interface SummarizeRequest {
  entryId: string;
  content: string;
  title?: string;
  isReadability?: boolean;
  /** 跳过缓存强制重新生成（正文栏顶部摘要右键「重新摘要」）。 */
  force?: boolean;
}

export interface SummarizeResponse {
  summary: string;
  cached: boolean;
}

/**
 * 问题④：只读地取某条目已缓存的 AI 摘要（后端 GET /api/ai/summaries/:entryId）。
 *
 * **绝不触发生成**：正文页退出再进入时用它恢复「已摘要」状态。没有缓存时后端返回 204，
 * 这里统一成 `null`，调用方按「无摘要」处理。
 */
export async function getCachedSummary(
  entryId: string,
  isReadability = false,
): Promise<string | null> {
  const res = await request<SummarizeResponse | undefined>(
    `/api/ai/summaries/${encodeURIComponent(entryId)}?isReadability=${isReadability}`,
    { method: "GET" },
  );
  const summary = res?.summary?.trim();
  return summary ? summary : null;
}

export async function* streamSummary(
  req: SummarizeRequest,
  signal?: AbortSignal,
): AsyncGenerator<string | { cached: true; summary: string }> {
  const url = `${API_BASE_URL}/api/ai/summarize`;
  const response = await fetchWithAuth(url, {
    method: "POST",
    body: JSON.stringify(req),
    signal,
  });

  const contentType = response.headers.get("Content-Type") ?? "";

  // If cached, returns JSON
  if (contentType.includes("application/json")) {
    const data = (await response.json()) as SummarizeResponse;
    yield { cached: true, summary: data.summary };
    return;
  }

  // Otherwise, stream the response
  if (!response.body) {
    throw new ApiError("No response body", 500);
  }

  const reader = response.body.getReader();
  const decoder = new TextDecoder();

  try {
    while (true) {
      const { done, value } = await reader.read();
      if (done) break;

      const text = decoder.decode(value, { stream: true });
      if (text) {
        yield text;
      }
    }
  } finally {
    reader.releaseLock();
  }
}

export interface TranslateRequest {
  entryId: string;
  content: string;
  title?: string;
  isReadability?: boolean;
}

export interface TranslateResponse {
  content: string;
  cached: boolean;
}

export interface TranslateBlockData {
  index: number;
  html: string;
  needTranslate: boolean;
}

export interface TranslateInit {
  blocks: TranslateBlockData[];
}

export interface TranslateBlockResult {
  index: number;
  html: string;
  /** 这一段是免费通道失败后由模型兜底译出来的 */
  fallback?: boolean;
}

export interface TranslateDone {
  done: true;
}

export interface TranslateError {
  error: string;
}

export type TranslateEvent =
  | TranslateInit
  | TranslateBlockResult
  | TranslateDone
  | TranslateError;

function isTranslateInit(event: TranslateEvent): event is TranslateInit {
  return "blocks" in event && Array.isArray(event.blocks);
}

function isTranslateBlockResult(
  event: TranslateEvent,
): event is TranslateBlockResult {
  return "index" in event && "html" in event && !("blocks" in event);
}

function isTranslateDone(event: TranslateEvent): event is TranslateDone {
  return "done" in event && event.done === true;
}

function isTranslateError(event: TranslateEvent): event is TranslateError {
  return "error" in event;
}

/**
 * 50-1：翻译流是**长连接**，而浏览器对同源 HTTP/1.1 只给 6 条并发。
 * 判定实验（隔离栈实测）：同时开着 5 条翻译流时 /api/settings/ai 还要 35ms，
 * 开到**第 6 条直接卡 45,630ms** —— 设置页与列表里其他条目全被堵在门外。
 * 所以除了「预载改走 warm 不占连接」，这里再加一道闸门兜底：
 * 任何时刻最多 2 条翻译流（正文 1 条 + 列表批次 1 条），其余排队。
 */
const MAX_CONCURRENT_TRANSLATE_STREAMS = 2;
let activeTranslateStreams = 0;
const translateStreamWaiters: Array<() => void> = [];

async function acquireTranslateStreamSlot(): Promise<() => void> {
  if (activeTranslateStreams >= MAX_CONCURRENT_TRANSLATE_STREAMS) {
    await new Promise<void>((resolve) => translateStreamWaiters.push(resolve));
  }
  activeTranslateStreams += 1;
  let released = false;
  return () => {
    if (released) return;
    released = true;
    activeTranslateStreams -= 1;
    translateStreamWaiters.shift()?.();
  };
}

/** 预载用：让后端把译文算好落缓存，**立即返回**（202），不占客户端长连接。 */
export async function warmTranslate(req: TranslateRequest): Promise<boolean> {
  const response = await fetchWithAuth(`${API_BASE_URL}/api/ai/translate/warm`, {
    method: "POST",
    body: JSON.stringify(req),
  });
  // 200 = 本来就翻好了；202 = 已起后台任务。两种都算「预载已交代出去」
  return response.ok;
}

export async function* streamTranslateBlocks(
  req: TranslateRequest,
  signal?: AbortSignal,
): AsyncGenerator<TranslateEvent | { cached: true; content: string }> {
  const releaseSlot = await acquireTranslateStreamSlot();
  try {
    const url = `${API_BASE_URL}/api/ai/translate`;
    const response = await fetchWithAuth(url, {
      method: "POST",
      body: JSON.stringify(req),
      signal,
    });

    const contentType = response.headers.get("Content-Type") ?? "";

    // Cached response returns JSON
    if (contentType.includes("application/json")) {
      const data = (await response.json()) as TranslateResponse;
      yield { cached: true, content: data.content };
      return;
    }

    // SSE stream
    yield* readSSEEvents<TranslateEvent>(response);
  } finally {
    // 成功 / 报错 / 被 abort（调用方 break 会触发 return()）都要放行，
    // 否则一次意外会让后续所有翻译永远排在队里
    releaseSlot();
  }
}

// Re-export type guards for use in components
export {
  isTranslateInit,
  isTranslateBlockResult,
  isTranslateDone,
  isTranslateError,
};

// Keep the old function for backwards compatibility (returns full content)
export async function translateContent(
  req: TranslateRequest,
  signal?: AbortSignal,
): Promise<TranslateResponse> {
  return request<TranslateResponse>("/api/ai/translate", {
    method: "POST",
    body: JSON.stringify(req),
    signal,
  });
}

// Batch translation types
export interface BatchTranslateArticle {
  id: string;
  title: string;
  summary: string;
}

export interface BatchTranslateResult {
  id: string;
  title: string | null;
  summary: string | null;
  cached?: boolean;
  /** 本条实际使用的提供商（免费通道为「Google」/「有道」等）。 */
  provider?: string;
  /** 走模型时的模型名；免费通道为空。 */
  model?: string;
}

/**
 * Stream batch translation results using NDJSON format.
 * Each line is a JSON object with the translation result.
 */
export async function* streamBatchTranslate(
  articles: BatchTranslateArticle[],
  signal?: AbortSignal,
): AsyncGenerator<BatchTranslateResult> {
  const releaseSlot = await acquireTranslateStreamSlot();
  try {
    const url = `${API_BASE_URL}/api/ai/translate/batch`;
    const response = await fetchWithAuth(url, {
      method: "POST",
      body: JSON.stringify({ articles }),
      signal,
    });

    yield* readNDJSONLines<BatchTranslateResult>(response);
  } finally {
    // 成功 / 报错 / 被 abort（调用方 break 会触发 return()）都要放行，
    // 否则一次意外会让后续所有翻译永远排在队里
    releaseSlot();
  }
}

/**
 * 54-1：批量读**已缓存**的整篇译文（只读，绝不触发生成）。
 *
 * 社交视图 / 通知视图要在列表里直接显示译文，而列表里不能开
 * `/ai/translate` 那条 SSE（长连接，同源 6 条并发上限，见 api/index.ts 里
 * `MAX_CONCURRENT_TRANSLATE_STREAMS` 的注释与 §2.50 实测）。译文多半已由
 * 滚动预载 `warmTranslate` 落库，所以这里只是把结果成批取回来。
 *
 * 没缓存的条目**不会出现在返回值里**（调用方按「没拿到就显示原文」处理）。
 */
export interface BatchCachedTranslationItem {
  content: string;
}

export interface BatchCachedTranslationResponse {
  translations: Record<string, BatchCachedTranslationItem>;
  /** 后端实际用的目标语言（= ai.summary_language） */
  language: string;
  /**
   * REQ3：每条目的翻译过程状态（后端新增字段）。
   * 让列表能在「还没出译文」时区分「翻译中 / 失败」，而不是干等。
   */
  statuses?: Record<
    string,
    {
      status: string;
      error?: string;
      service?: string;
      provider?: string;
      model?: string;
    }
  >;
  /**
   * 每条目的 AI 摘要状态（摘要中/已完成/失败 + 所用模型提供商）。
   * 列表据此显示摘要徽章，并可在悬浮时看到摘要用的是哪个模型。
   */
  summaryStatuses?: Record<
    string,
    { status: string; error?: string; provider?: string; model?: string }
  >;
}

export async function fetchCachedTranslations(
  entryIds: string[],
  isReadability = false,
  signal?: AbortSignal,
): Promise<BatchCachedTranslationResponse> {
  if (entryIds.length === 0) {
    return { translations: {}, language: "" };
  }
  return request<BatchCachedTranslationResponse>("/api/ai/translations/batch", {
    method: "POST",
    body: JSON.stringify({ entryIds, isReadability }),
    signal,
  });
}

export interface EntryBriefBatchItem {
  brief?: string;
  status: string;
  error?: string;
  provider?: string;
  model?: string;
}

export interface EntryBriefBatchResponse {
  briefs: Record<string, EntryBriefBatchItem>;
  language: string;
}

/** 列表里的条目进视口后按需生成一句话摘要（202；结果用 batch 轮询回收）。 */
export async function warmEntryBriefs(
  entryIds: string[],
  signal?: AbortSignal,
): Promise<{ queued: number }> {
  if (entryIds.length === 0) return { queued: 0 };
  return request<{ queued: number }>("/api/ai/briefs/warm", {
    method: "POST",
    body: JSON.stringify({ entryIds }),
    signal,
  });
}

/** 批量读已缓存的一句话摘要与状态（只读，绝不触发生成）。 */
export async function fetchEntryBriefsBatch(
  entryIds: string[],
  signal?: AbortSignal,
): Promise<EntryBriefBatchResponse> {
  if (entryIds.length === 0) return { briefs: {}, language: "" };
  return request<EntryBriefBatchResponse>("/api/ai/briefs/batch", {
    method: "POST",
    body: JSON.stringify({ entryIds }),
    signal,
  });
}

/** 清掉该条的一句话摘要缓存并重新生成（右键「重写一句话摘要」）。 */
export async function regenerateEntryBrief(
  entryId: string,
): Promise<{ queued: number }> {
  return request<{ queued: number }>(
    `/api/ai/briefs/${encodeURIComponent(entryId)}/regenerate`,
    { method: "POST" },
  );
}

export interface ClearAICacheResponse {
  summaries: number;
  entryBriefs?: number;
  translations: number;
  listTranslations: number;
}

export async function clearAICache(): Promise<ClearAICacheResponse> {
  return request<ClearAICacheResponse>("/api/ai/cache", {
    method: "DELETE",
  });
}

export interface ClearCacheResponse {
  deleted: number;
}

export async function clearAnubisCookies(): Promise<ClearCacheResponse> {
  return request<ClearCacheResponse>("/api/settings/anubis-cookies", {
    method: "DELETE",
  });
}

export async function clearIconCache(): Promise<ClearCacheResponse> {
  return request<ClearCacheResponse>("/api/icons/cache", {
    method: "DELETE",
  });
}

export async function clearReadabilityCache(): Promise<ClearCacheResponse> {
  return request<ClearCacheResponse>("/api/entries/readability-cache", {
    method: "DELETE",
  });
}

export async function clearEntryCache(): Promise<ClearCacheResponse> {
  return request<ClearCacheResponse>("/api/entries/cache", {
    method: "DELETE",
  });
}

// Domain Rate Limit API

export async function getDomainRateLimits(): Promise<DomainRateLimitListResponse> {
  return request<DomainRateLimitListResponse>("/api/domain-rate-limits");
}

export async function createDomainRateLimit(
  host: string,
  intervalSeconds: number,
): Promise<DomainRateLimit> {
  return request<DomainRateLimit>("/api/domain-rate-limits", {
    method: "POST",
    body: JSON.stringify({ host, intervalSeconds }),
  });
}

export async function updateDomainRateLimit(
  host: string,
  intervalSeconds: number,
): Promise<DomainRateLimit> {
  return request<DomainRateLimit>(
    `/api/domain-rate-limits/${encodeURIComponent(host)}`,
    {
      method: "PUT",
      body: JSON.stringify({ intervalSeconds }),
    },
  );
}

export async function deleteDomainRateLimit(host: string): Promise<void> {
  return request<void>(`/api/domain-rate-limits/${encodeURIComponent(host)}`, {
    method: "DELETE",
  });
}

// —— 过滤规则（自动化） ——
// 规则挂在抓取入库之后执行：只对刚入库的新条目生效，只改条目上的标记。
// 想对老条目生效用 preview 看清影响后再手动处理（本项目默认不回溯）。

export async function listFilters(): Promise<FilterRule[]> {
  const data = await request<{ filters: FilterRule[] | null }>("/api/filters");
  // 后端对 logic=="" 的历史条件按 and 求值，且响应里 omitempty 会省掉该字段；
  // 这里统一补成显式 "and"，让「缺省兜底 or」只在真正新建的条件上生效，老规则仍显示「且」。
  return (data.filters ?? []).map((rule) => ({
    ...rule,
    conditions: (rule.conditions ?? []).map((condition) => ({
      ...condition,
      logic: condition.logic ?? "and",
    })),
  }));
}

export async function createFilter(
  payload: FilterWritePayload,
): Promise<FilterRule> {
  return request<FilterRule>("/api/filters", {
    method: "POST",
    body: JSON.stringify(payload),
  });
}

export async function updateFilter(
  id: string,
  payload: FilterWritePayload,
): Promise<FilterRule> {
  return request<FilterRule>(`/api/filters/${id}`, {
    method: "PATCH",
    body: JSON.stringify(payload),
  });
}

/** revert=true 时顺带把这条规则静音过的条目恢复未读 */
export async function deleteFilter(
  id: string,
  revert = false,
): Promise<FilterRevertResult> {
  const query = revert ? "?revert=true" : "";
  return request<FilterRevertResult>(`/api/filters/${id}${query}`, {
    method: "DELETE",
  });
}

/** 干跑：不写任何数据，只回答「会命中哪些、会影响多少条」 */
export async function previewFilter(
  payload: FilterWritePayload,
  limit = 200,
  entryIds?: string[],
): Promise<FilterPreviewResult> {
  // 手动选择条目预览：entryIds 单独放请求体（不进 FilterWritePayload —— 写请求没有这个字段），
  // 后端只评测所选条目（≤50），不扫描订阅最近 N 条。
  const body =
    entryIds && entryIds.length > 0 ? { ...payload, entryIds } : payload;
  return request<FilterPreviewResult>(`/api/filters/preview?limit=${limit}`, {
    method: "POST",
    body: JSON.stringify(body),
    // 预览会真发起 AI 判定（订阅扫描最多新判 40 条；手动选条目最多 50 条），Jev 逐条串行可能超过通用 30s 兜底；
    // 单独放宽到 180s，避免样本还没判完就被请求超时误杀。
    timeoutMs: 180_000,
  });
}

/**
 * 清空 AI 条件判定缓存（entry_ai_judgements：intent / ai_relevance）。
 * 后端挂在需要登录的 /api 组下；不含阅读判定缓存 entry_ai_decision。返回清掉的条数。
 */
export async function clearAIJudgements(): Promise<{ deleted: number }> {
  return request<{ deleted: number }>("/api/ai/judgements/clear", {
    method: "POST",
  });
}

/**
 * 撤销规则影响。options.entryIds 为空 = 全部（老行为）；
 * includeStarred 时连「规则当初加过的星」一起撤（用户 11-23 / 11-3）。
 */
export async function revertFilter(
  id: string,
  options: { entryIds?: string[]; includeStarred?: boolean } = {},
): Promise<FilterRevertResult> {
  return request<FilterRevertResult>(`/api/filters/${id}/revert`, {
    method: "POST",
    body: JSON.stringify({
      entryIds: options.entryIds ?? [],
      includeStarred: options.includeStarred ?? false,
    }),
  });
}

/** 撤销前的影响清单（列出这条规则当前还管着哪些条目）。 */
export async function getFilterImpact(
  id: string,
  limit = 5000,
): Promise<FilterImpactResult> {
  return request<FilterImpactResult>(
    `/api/filters/${id}/impact?limit=${limit}`,
  );
}

/** 拉取设置（11-20）：定时频率 / 全局并发 / 同主机并发 / 单源超时 */
export async function getFetchSettings(): Promise<FetchSettings> {
  return request<FetchSettings>("/api/settings/fetch");
}

/** 只传要改的字段（>0 生效）；越界会被后端夹到合法区间。下一轮刷新生效。 */
export async function updateFetchSettings(
  payload: Partial<FetchSettings>,
): Promise<FetchSettings> {
  return request<FetchSettings>("/api/settings/fetch", {
    method: "PUT",
    body: JSON.stringify(payload),
  });
}

/** 缓存设置：清理文章的保留天数 / 已清理文章的保留期（0 各自表示全部清理 / 永久保留） */
export async function getCacheSettings(): Promise<CacheSettings> {
  return request<CacheSettings>("/api/settings/cache");
}

/** 只传要改的字段；越界会被后端夹到合法区间。显式传 0 会原样保存。 */
export async function updateCacheSettings(
  payload: Partial<CacheSettings>,
): Promise<CacheSettings> {
  return request<CacheSettings>("/api/settings/cache", {
    method: "PUT",
    body: JSON.stringify(payload),
  });
}

/**
 * 手动回溯：把规则链补跑到这条规则作用域内的历史条目上。
 * 语义与增量一致（首个命中即停）且幂等 —— 已归同一条规则管的条目会跳过。
 */
export async function applyFilterToHistory(
  id: string,
  limit = 500,
): Promise<FilterApplyHistoryResult> {
  return request<FilterApplyHistoryResult>(
    `/api/filters/${id}/apply?limit=${limit}`,
    { method: "POST" },
  );
}

export async function listFilterMatches(
  id: string,
  limit = 50,
): Promise<FilterMatch[]> {
  const data = await request<{ matches: FilterMatch[] | null }>(
    `/api/filters/${id}/matches?limit=${limit}`,
  );
  return data.matches ?? [];
}

/**
 * 「智能文件夹」展开时拉当前的匹配订阅（动态）：只返回此刻仍有命中内容的源，
 * 某源匹配到的内容消失后它就不再出现。
 * `contentType` 缺省 = 不限（后端按视图自身配置处理）。
 */
export async function getViewMatchedFeeds(
  viewId: string,
  contentType?: ListViewType,
): Promise<ViewMatchedFeedsResponse> {
  const params = new URLSearchParams();
  if (contentType) params.set("contentType", contentType);
  const qs = params.toString();
  return request<ViewMatchedFeedsResponse>(
    `/api/views/${viewId}/matched-feeds${qs ? `?${qs}` : ""}`,
  );
}

/**
 * 自然语言建规则：把人话交给后端 → 模型 → 规则草稿（**不落库**）。
 * 草稿由调用方填进编辑器，用户确认后走常规 createFilter 保存。
 */
export async function parseFilterNaturalLanguage(
  text: string,
): Promise<FilterDraft> {
  return request<FilterDraft>("/api/filters/parse", {
    method: "POST",
    body: JSON.stringify({ text }),
  });
}

/**
 * 条目级「豁免这类内容」：把误伤转成一条顺序最靠前、只做反向动作的例外规则，
 * 并立刻把这一条放回未读流。
 */
export async function createFilterException(
  entryId: string,
): Promise<FilterRule> {
  return request<FilterRule>("/api/filters/exception", {
    method: "POST",
    body: JSON.stringify({ entryId }),
  });
}

// ---------- 21 批（2026-09-18）：界面设置整包 + 设置导出/导入 ----------

/**
 * 读界面设置整包。`empty=true` 表示服务端一条都没存过 —— 调用方据此决定
 * 「把本地这份当基线推上去（首次迁移）」还是「以服务端为准覆盖本地」。
 */
export async function getUISettings(): Promise<UISettingsResponse> {
  return request<UISettingsResponse>("/api/settings/ui");
}

/** 写界面设置整包：只写传进来的项（服务端对缺省项不动），四组由后端一次事务落库。 */
export async function putUISettings(
  payload: UISettingsPayload,
): Promise<UISettingsResponse> {
  return request<UISettingsResponse>("/api/settings/ui", {
    method: "PUT",
    body: JSON.stringify(payload),
  });
}

/** 导出设置（凭证类不进文件，被排除的键名在 excludedKeys 里）。 */
export async function exportSettings(): Promise<SettingsExportPayload> {
  return request<SettingsExportPayload>("/api/settings/export");
}

/** 导入设置：只接受白名单键，出现别的键后端会 400 并把键名带回来。 */
export async function importSettings(
  payload: Pick<SettingsExportPayload, "version" | "settings">,
): Promise<SettingsImportResponse> {
  return request<SettingsImportResponse>("/api/settings/import", {
    method: "POST",
    body: JSON.stringify(payload),
  });
}

/** 全量备份导入结果（后端 service.BackupImportResult 的镜像）。 */
export interface BackupImportResult {
  foldersCreated: number;
  foldersSkipped: number;
  feedsCreated: number;
  feedsSkipped: number;
  settingsApplied: number;
  pluginsApplied: number;
  mcpServersCreated: number;
  mcpServersSkipped: number;
}

/** 备份可勾选的分区。 */
export type BackupSection =
  | "subscriptions"
  | "settings"
  | "credentials"
  | "plugins"
  | "mcp";

/**
 * 导出备份 JSON。sections 决定包含哪些分区；默认订阅+设置+插件+MCP，不含敏感凭证。
 * 直接下载原始 Blob —— 不做 JSON.parse，避免 int64 ID 在 JS number 精度下被改写。
 */
export async function exportFullBackup(
  sections: BackupSection[] = ["subscriptions", "settings", "plugins", "mcp"],
): Promise<void> {
  const headers: HeadersInit = {};
  const token = getAuthToken();
  if (token) {
    headers["Authorization"] = `Bearer ${token}`;
  }

  const wanted = new Set<BackupSection>(sections);
  const query = new URLSearchParams();
  for (const section of ["subscriptions", "settings", "credentials", "plugins", "mcp"] as const) {
    query.set(section, wanted.has(section) ? "true" : "false");
  }

  const response = await fetch(`${API_BASE_URL}/api/backup/export?${query.toString()}`, { headers });
  if (!response.ok) {
    throw new ApiError("Export failed", response.status);
  }
  const blob = await response.blob();
  const now = new Date();
  const pad = (n: number) => String(n).padStart(2, "0");
  const stamp = `${now.getFullYear()}${pad(now.getMonth() + 1)}${pad(now.getDate())}-${pad(now.getHours())}${pad(now.getMinutes())}${pad(now.getSeconds())}`;
  const url = URL.createObjectURL(blob);
  const a = document.createElement("a");
  a.href = url;
  a.download = `krss-backup-${stamp}.json`;
  document.body.appendChild(a);
  a.click();
  document.body.removeChild(a);
  URL.revokeObjectURL(url);
}

/** 导入整库备份：把文件原样 POST（同样避开 JSON 解析精度问题），返回各计数。 */
export async function importFullBackup(
  file: File,
): Promise<BackupImportResult> {
  const headers: HeadersInit = { "Content-Type": "application/json" };
  const token = getAuthToken();
  if (token) {
    headers["Authorization"] = `Bearer ${token}`;
  }

  const response = await fetch(`${API_BASE_URL}/api/backup/import`, {
    method: "POST",
    headers,
    body: file,
  });

  if (!response.ok) {
    const text = await response.text();
    throw new ApiError(text || "Import failed", response.status);
  }
  return (await response.json()) as BackupImportResult;
}

// ---------- MCP 入向：MCP 取到的内容当 Feed 处理 ----------
//
// 连接与工具清单都在服务端管，前端只拿引用（与 Folo 的连接层形状一致）。
// 物化层（MCP 返回值 → 条目）走声明式映射 + 强制预览，见 lib/mcp.ts。

/**
 * 连接列表。
 * 后端可能回裸数组、也可能包一层 `{servers: []}`，这里统一成数组，调用方不用猜。
 */
export async function listMCPServers(): Promise<MCPServer[]> {
  const data = await request<MCPServer[] | { servers: MCPServer[] | null }>(
    "/api/mcp/servers",
  );
  if (Array.isArray(data)) return data;
  return data?.servers ?? [];
}

export async function createMCPServer(
  payload: MCPServerWritePayload,
): Promise<MCPServer> {
  return request<MCPServer>("/api/mcp/servers", {
    method: "POST",
    body: JSON.stringify(payload),
  });
}

/** headers 里传回掩码串 = 「这一项没改」，后端自己保留原值。 */
export async function updateMCPServer(
  id: string,
  payload: MCPServerWritePayload,
): Promise<MCPServer> {
  return request<MCPServer>(`/api/mcp/servers/${id}`, {
    method: "PATCH",
    body: JSON.stringify(payload),
  });
}

/**
 * 删除连接。还有订阅在用的时候后端回 409 + 一句「还有 N 条订阅在用这个连接」，
 * 调用方要把 ApiError.message 原样显示出来（不许吞）。
 */
export async function deleteMCPServer(id: string): Promise<void> {
  return request<void>(`/api/mcp/servers/${id}`, { method: "DELETE" });
}

/** 连通性测试。永远 200：连不上也是 `connected: false` + error + failure，不是请求失败。 */
export async function testMCPServer(id: string): Promise<MCPTestResult> {
  return request<MCPTestResult>(`/api/mcp/servers/${id}/test`, {
    method: "POST",
  });
}

/**
 * 重新探测传输（16-10）：忘掉上次成功的再测一次，回这次实际用的传输。
 * 失败同样 200 + connected=false + failure。
 */
export async function redetectMCPTransport(
  id: string,
): Promise<MCPTestResult> {
  return request<MCPTestResult>(`/api/mcp/servers/${id}/redetect`, {
    method: "POST",
  });
}

/** 拉工具 + 资源清单，给建源向导选 */
export async function listMCPServerTools(
  id: string,
): Promise<MCPToolsResponse> {
  return request<MCPToolsResponse>(`/api/mcp/servers/${id}/tools`, {
    method: "POST",
  });
}

/**
 * 干跑一次调用，回样本条目（预览前 5 条）+ 自动推断出的映射。
 * 失败也是 200 + error 字段 —— 调用方要判 `result.error`，别只看请求有没有抛。
 */
export async function inspectMCPServer(
  id: string,
  payload: MCPInspectRequest,
): Promise<MCPInspectResult> {
  return request<MCPInspectResult>(`/api/mcp/servers/${id}/inspect`, {
    method: "POST",
    body: JSON.stringify(payload),
  });
}

/**
 * 第 4 档 AI 兜底（16-3）：调一次 AI 猜映射，只返回不落库。
 * 猜出来的映射必须预览确认后才落库 —— 这里不写任何东西。
 */
export async function suggestMCPMapping(
  id: string,
  payload: MCPSuggestRequest,
): Promise<MCPSuggestResult> {
  return request<MCPSuggestResult>(`/api/mcp/servers/${id}/suggest-mapping`, {
    method: "POST",
    body: JSON.stringify(payload),
  });
}

/** OAuth 发现（16-11）：找授权服务器，不写库；needsManual 时界面给手填框 */
export async function discoverMCPOAuth(
  id: string,
): Promise<MCPOAuthDiscovery> {
  return request<MCPOAuthDiscovery>(`/api/mcp/servers/${id}/oauth/discovery`, {
    method: "POST",
  });
}

/**
 * OAuth 开始授权：回浏览器授权地址，前端开浏览器。
 * redirectUri 必须由前端按当前访问 origin 拼（零配置、远程可用），后端不拼不存。
 */
export async function startMCPOAuth(
  id: string,
  payload: {
    redirectUri: string;
    scope?: string;
    clientId?: string;
    clientSecret?: string;
  },
): Promise<MCPOAuthStart> {
  return request<MCPOAuthStart>(`/api/mcp/servers/${id}/oauth/start`, {
    method: "POST",
    body: JSON.stringify(payload),
  });
}

/** OAuth 撤销授权（清 token 与 secret） */
export async function revokeMCPOAuth(id: string): Promise<void> {
  return request<void>(`/api/mcp/servers/${id}/oauth/revoke`, {
    method: "POST",
  });
}

/**
 * 建 MCP 订阅：复用既有的 POST /api/feeds，多带 sourceType=mcp + mcpConfig。
 * 重复源后端回 409 `{error: "feed_exists"}`（与 RSS 同款）。
 */
export async function createMCPFeed(
  payload: MCPFeedCreatePayload,
): Promise<Feed> {
  return request<Feed>("/api/feeds", {
    method: "POST",
    body: JSON.stringify({ sourceType: "mcp", ...payload }),
  });
}

/** 改 MCP 订阅的取数配置（16-14 编辑模式）：标题/文件夹 + 整份 mcpConfig 展平。 */
export async function updateMCPFeed(
  id: string,
  payload: MCPFeedUpdatePayload,
): Promise<Feed> {
  return request<Feed>(`/api/feeds/${id}/mcp-config`, {
    method: "PATCH",
    body: JSON.stringify(payload),
  });
}

// ---------- MCP 出向：Krss 自己当 MCP 服务器 ----------

export async function getMCPOutbound(): Promise<MCPOutboundStatus> {
  return request<MCPOutboundStatus>("/api/mcp/outbound");
}

export async function updateMCPOutbound(payload: {
  enabled: boolean;
  writeEnabled: boolean;
  baseUrl: string;
}): Promise<MCPOutboundStatus> {
  return request<MCPOutboundStatus>("/api/mcp/outbound", {
    method: "PUT",
    body: JSON.stringify(payload),
  });
}

/** 生成长期 Token。明文存库，状态里常驻可查（17-2）。 */
export async function createMCPOutboundToken(): Promise<MCPOutboundTokenResponse> {
  return request<MCPOutboundTokenResponse>("/api/mcp/outbound/token", {
    method: "POST",
  });
}

export async function revokeMCPOutboundToken(): Promise<void> {
  return request<void>("/api/mcp/outbound/token", { method: "DELETE" });
}

// ---------------------------------------------------------------------------
// 自托管字体（issue #6）
// ---------------------------------------------------------------------------

export interface LocalFont {
  id: string;
  name: string;
  file: string;
  format: string;
  size: number;
  url: string;
}

/** 列出 data/fonts 下已安装的字体。 */
export async function listFonts(): Promise<LocalFont[]> {
  const res = await request<{ fonts: LocalFont[] }>("/api/fonts");
  return res.fonts ?? [];
}

/** 上传一个字体文件（multipart，字段名 file）。 */
export async function uploadFont(file: File): Promise<LocalFont> {
  const form = new FormData();
  form.append("file", file);
  return request<LocalFont>("/api/fonts", { method: "POST", body: form });
}

/** 按存储文件名删除字体。 */
export async function deleteFont(id: string): Promise<void> {
  return request<void>(`/api/fonts/${encodeURIComponent(id)}`, {
    method: "DELETE",
  });
}

/** 全部播客单集的收听进度（issue #13）。 */
export async function getPodcastProgress(): Promise<PodcastProgressResponse> {
  return request<PodcastProgressResponse>("/api/podcast/progress");
}

/** 保存单集播客收听进度（秒）。 */
export async function savePodcastProgress(
  entryId: string,
  position: number,
  duration: number,
): Promise<void> {
  return request<void>(`/api/podcast/progress/${encodeURIComponent(entryId)}`, {
    method: "PUT",
    body: JSON.stringify({ position, duration }),
  });
}

/** 单集播客字幕状态：已缓存字幕、RSS 声明来源、当前任务（issue #13）。 */
export async function getPodcastTranscript(
  entryId: string,
): Promise<PodcastTranscriptStatus> {
  return request<PodcastTranscriptStatus>(
    `/api/podcast/entries/${encodeURIComponent(entryId)}/transcript`,
  );
}

/** 拉取 RSS <podcast:transcript> 声明的字幕（不传 sourceUrl 时后端按 VTT > SRT > JSON 选）；没有声明时返回 null。 */
export async function fetchPodcastTranscript(
  entryId: string,
  sourceUrl?: string,
): Promise<PodcastTranscriptJob | null> {
  const job = await request<PodcastTranscriptJob | undefined>(
    `/api/podcast/entries/${encodeURIComponent(entryId)}/transcript/fetch`,
    {
      method: "POST",
      body: JSON.stringify(sourceUrl ? { sourceUrl } : {}),
    },
  );
  return job ?? null;
}

/** 启动云端 / 本地 whisper.cpp 语音识别生成字幕。 */
export async function generatePodcastTranscript(
  entryId: string,
  payload: PodcastTranscriptGenerationRequest,
): Promise<PodcastTranscriptJob> {
  return request<PodcastTranscriptJob>(
    `/api/podcast/entries/${encodeURIComponent(entryId)}/transcript/generate`,
    {
      method: "POST",
      body: JSON.stringify(payload),
    },
  );
}

/** 取消运行中的字幕任务；无任务时也返回最新状态（幂等）。 */
export async function cancelPodcastTranscript(
  entryId: string,
): Promise<PodcastTranscriptStatus> {
  return request<PodcastTranscriptStatus>(
    `/api/podcast/entries/${encodeURIComponent(entryId)}/transcript/cancel`,
    { method: "POST" },
  );
}

/** 在订阅源字幕（feed）与语音识别字幕（generated）之间切换当前版本。 */
export async function selectPodcastTranscriptSource(
  entryId: string,
  source: "feed" | "generated",
): Promise<PodcastTranscriptStatus> {
  return request<PodcastTranscriptStatus>(
    `/api/podcast/entries/${encodeURIComponent(entryId)}/transcript/select`,
    {
      method: "POST",
      body: JSON.stringify({ source }),
    },
  );
}

/** 启动字幕翻译：fast=翻译（免费极速/单遍），polished=AI 语境精翻。 */
export async function translatePodcastTranscript(
  entryId: string,
  payload: PodcastTranscriptTranslationRequest,
): Promise<PodcastTranscriptTranslationJob> {
  return request<PodcastTranscriptTranslationJob>(
    `/api/podcast/entries/${encodeURIComponent(entryId)}/transcript/translate`,
    {
      method: "POST",
      body: JSON.stringify(payload),
    },
  );
}

/** 取消运行中的字幕翻译任务；save=true 时保存已译部分供之后续翻。无任务时也返回最新状态（幂等）。 */
export async function cancelPodcastTranscriptTranslation(
  entryId: string,
  save = false,
): Promise<PodcastTranscriptStatus> {
  return request<PodcastTranscriptStatus>(
    `/api/podcast/entries/${encodeURIComponent(entryId)}/transcript/translate/cancel`,
    {
      method: "POST",
      body: JSON.stringify({ save }),
    },
  );
}

/** 生成字幕设置弹层用：探测云端提供商与本地 ffmpeg / whisper.cpp 是否就绪。 */
export async function getPodcastTranscriptOptions(): Promise<PodcastTranscriptOptions> {
  return request<PodcastTranscriptOptions>("/api/podcast/transcript/options");
}
/* ------------------------------ 收藏视图 ------------------------------ */

/** 分页列出收藏（source 为空 = 全部来源；q 搜标题/作者/收藏夹/摘要）。 */
export async function listFavorites(params: {
  source?: FavoriteSource | null;
  kind?: FavoriteKind | null;
  account?: string | null;
  folder?: string | null;
  q?: string;
  limit?: number;
  offset?: number;
}): Promise<FavoriteListResponse> {
  const query = new URLSearchParams();
  if (params.source) query.set("source", params.source);
  if (params.kind) query.set("kind", params.kind);
  if (params.account) query.set("account", params.account);
  if (params.folder?.trim()) query.set("folder", params.folder.trim());
  if (params.q?.trim()) query.set("q", params.q.trim());
  if (params.limit != null) query.set("limit", String(params.limit));
  if (params.offset != null) query.set("offset", String(params.offset));
  const qs = query.toString();
  return request<FavoriteListResponse>(`/api/favorites${qs ? `?${qs}` : ""}`);
}

/** 单条收藏详情（刷新 / 直接打开 /favorites/:id 时用）。 */
export async function getFavorite(id: string): Promise<FavoriteItem> {
  return request<FavoriteItem>(`/api/favorites/${encodeURIComponent(id)}`);
}

/** 按持久化游标继续加载某个收藏夹/列表的下一页（按需从平台拉取，不重拉旧页）。 */
export async function loadMoreFavoriteScope(
  scopeId: string,
): Promise<FavoriteScopeLoadResult> {
  return request<FavoriteScopeLoadResult>(
    `/api/favorites/scopes/${encodeURIComponent(scopeId)}/load-more`,
    {
      method: "POST",
      // 会真实访问平台分页接口并串行节流，给足超时避免前端先掐断。
      timeoutMs: 120_000,
    },
  );
}

/** 收藏详情按内容形态解析出的内容（文章正文 / 音乐音频）。 */
export async function getFavoriteContent(
  id: string,
): Promise<FavoriteContent> {
  return request<FavoriteContent>(
    `/api/favorites/${encodeURIComponent(id)}/content`,
  );
}

/** 读取收藏已有的 AI 翻译 / 总结缓存（不触发生成）。 */
export async function getFavoriteAI(id: string): Promise<FavoriteAIState> {
  return request<FavoriteAIState>(`/api/favorites/${encodeURIComponent(id)}/ai`);
}

/** 翻译收藏：force=true 跳过缓存重新生成；返回译文标题 / 摘要 / 正文。 */
export async function translateFavorite(
  id: string,
  force = false,
): Promise<FavoriteAIState> {
  return request<FavoriteAIState>(
    `/api/favorites/${encodeURIComponent(id)}/translate`,
    { method: "POST", body: JSON.stringify({ force }) },
  );
}

/** 总结收藏：force=true 跳过缓存重新生成；返回摘要文本。 */
export async function summarizeFavorite(
  id: string,
  force = false,
): Promise<{ summary: string }> {
  return request<{ summary: string }>(
    `/api/favorites/${encodeURIComponent(id)}/summarize`,
    { method: "POST", body: JSON.stringify({ force }) },
  );
}

/** 侧栏收藏图标角标用的总数。 */
export async function getFavoriteCount(): Promise<FavoriteCountResponse> {
  return request<FavoriteCountResponse>("/api/favorites/count");
}

/** 各来源的登录 / 上次同步 / 错误状态。 */
export async function getFavoriteStatus(): Promise<FavoriteStatusResponse> {
  return request<FavoriteStatusResponse>("/api/favorites/status");
}

/** 同步收藏：source 不传 = 同步全部已登录来源。 */
export async function syncFavorites(
  source?: FavoriteSource,
): Promise<FavoriteSyncResponse> {
  return request<FavoriteSyncResponse>("/api/favorites/sync", {
    method: "POST",
    body: JSON.stringify(source ? { source } : {}),
  });
}

/** 只刷新一个收藏账号（Cookie 账号或公开主页来源）自己的收藏；公开主页会顺带刷新昵称头像。 */
export async function syncFavoriteAccount(
  source: FavoriteSource,
  accountId: string,
): Promise<FavoriteSyncResult> {
  return request<FavoriteSyncResult>(
    `/api/favorites/accounts/${encodeURIComponent(accountId)}/refresh`,
    {
      method: "POST",
      body: JSON.stringify({ source }),
      // 公开主页刷新可能串行/并发拉多个平台收藏夹（B站等），单独放宽超时，避免 30s 被前端先掐断。
      timeoutMs: 180_000,
    },
  );
}

/** 手动标注收藏的内容形态（传 "auto" 恢复自动识别）。 */
export async function updateFavoriteKind(
  id: string,
  kind: FavoriteKind | "auto",
): Promise<FavoriteItem> {
  return request<FavoriteItem>(`/api/favorites/${encodeURIComponent(id)}`, {
    method: "PATCH",
    body: JSON.stringify({ kind }),
  });
}

/** 取消收藏：先回原平台取消，成功后本地删除。 */
export async function removeFavorite(id: string): Promise<void> {
  return request<void>(`/api/favorites/${encodeURIComponent(id)}`, {
    method: "DELETE",
  });
}

/** 读取站点共享 Cookie（B站 / 知乎 / X）。 */
export async function getSiteCredential(
  site: FavoriteSource,
): Promise<SiteCredential> {
  return request<SiteCredential>(`/api/site-credentials/${site}`);
}

/** 保存站点 Cookie：非空 cookie 追加/更新账号并设为主账号；空串 = 退出全部登录。 */
export async function saveSiteCredential(
  site: FavoriteSource,
  cookie: string,
  label?: string,
): Promise<SiteCredential> {
  return request<SiteCredential>(`/api/site-credentials/${site}`, {
    method: "PUT",
    body: JSON.stringify({ cookie, label: label ?? "" }),
  });
}

/**
 * 按字段表保存站点凭证：fields 非空时写入对应字段（token / apiKey …）；
 * 旧 Cookie 路径仍走 saveSiteCredential，后端保留未被本次覆盖的其它字段。
 */
export async function saveSiteCredentialFields(
  site: FavoriteSource,
  fields: Record<string, string>,
  label?: string,
): Promise<SiteCredential> {
  return request<SiteCredential>(`/api/site-credentials/${site}`, {
    method: "PUT",
    body: JSON.stringify({ fields, label: label ?? "" }),
  });
}

/** 删除站点下一个 Cookie 账号（删主账号时自动顺延）。 */
export async function deleteSiteCredentialAccount(
  site: FavoriteSource,
  accountId: string,
): Promise<SiteCredential> {
  return request<SiteCredential>(
    `/api/site-credentials/${site}/accounts/${encodeURIComponent(accountId)}`,
    { method: "DELETE" },
  );
}

/** 凭证库里的一个站点账号（不含明文 cookie；设置 → 凭证库页展示用）。 */
export interface CredentialLibraryAccount {
  site: string;
  id: string;
  label?: string;
  name?: string;
  avatar?: string;
  source?: string;
  primary: boolean;
  /** 已保存字段的掩码视图：key 是字段名（cookie / apiKey / token …），值统一是掩码占位。 */
  fields?: Record<string, string>;
}

/** 凭证库按站点分组的一段。 */
export interface CredentialLibrarySite {
  site: string;
  accounts: CredentialLibraryAccount[];
}

/** 设置 → 凭证库页的全部数据：按站点一对多保存账号。 */
export interface CredentialLibraryView {
  sites: CredentialLibrarySite[];
}

/** 读取凭证库（固定 bilibili / zhihu / x 分区 + 有账号的额外站点，不含明文 cookie）。 */
export async function getCredentialLibrary(): Promise<CredentialLibraryView> {
  const data = await request<{ sites?: CredentialLibrarySite[] | null }>(
    "/api/credential-library",
  );
  return { sites: Array.isArray(data.sites) ? data.sites : [] };
}

/** 切换某站点的默认账号（共享 cookie 与收藏默认账号同步跟随）。 */
export async function setCredentialAccountPrimary(
  site: string,
  accountId: string,
): Promise<SiteCredential> {
  return request<SiteCredential>(
    `/api/site-credentials/${encodeURIComponent(site)}/accounts/${encodeURIComponent(accountId)}/primary`,
    { method: "PUT" },
  );
}

/** 替换或清除某个站点账号的字段：非空覆盖，空串清除；响应是刷新后的脱敏凭证库。 */
export async function updateCredentialAccountFields(
  site: string,
  accountId: string,
  values: Record<string, string>,
): Promise<CredentialLibraryView> {
  const data = await request<{ sites?: CredentialLibrarySite[] | null }>(
    `/api/site-credentials/${encodeURIComponent(site)}/accounts/${encodeURIComponent(accountId)}/fields`,
    { method: "PUT", body: JSON.stringify({ values }) },
  );
  return { sites: Array.isArray(data.sites) ? data.sites : [] };
}

/** 删除凭证库里的一个站点账号（删除默认账号会自动顺延同站点下一个）。 */
export async function deleteCredentialAccount(
  site: string,
  accountId: string,
): Promise<SiteCredential> {
  return request<SiteCredential>(
    `/api/site-credentials/${encodeURIComponent(site)}/accounts/${encodeURIComponent(accountId)}`,
    { method: "DELETE" },
  );
}

/** 列出 RSSHub 公开主页 / 收藏夹来源。 */
export async function listFavoritePublicAccounts(): Promise<FavoritePublicAccountsResponse> {
  return request<FavoritePublicAccountsResponse>("/api/favorites/public-accounts");
}

/** 添加公开主页来源（B站/知乎主页链接或 RSSHub 路由）。 */
export async function addFavoritePublicAccount(payload: {
  source?: FavoriteSource;
  input: string;
  label?: string;
}): Promise<FavoritePublicAccount> {
  return request<FavoritePublicAccount>("/api/favorites/public-accounts", {
    method: "POST",
    body: JSON.stringify(payload),
  });
}

/** 删除公开主页来源。 */
export async function deleteFavoritePublicAccount(accountId: string): Promise<void> {
  await request<{ ok: boolean }>(
    `/api/favorites/public-accounts/${encodeURIComponent(accountId)}`,
    { method: "DELETE" },
  );
}
