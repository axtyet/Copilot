/**
 * 离线内容缓存管理器（issue #25）。
 *
 * 职责：
 * - 元数据落 IndexedDB（条目详情：星标 / 发布时间 / 缓存时间 / 图片 URL）；
 * - 账号指纹隔离：换账号 / 关闭功能 / 登出时清掉 API 缓存、图片缓存、元数据与写队列；
 * - 预取：未读 + 星标候选，星标优先、时间倒序，并发 ≤3，受保留期 / 篇数 / 时间预算约束；
 * - 容量清理：过期先删，再按「非星标最旧 → 星标最旧」淘汰，直到篇数与空间双达标；
 * - 统计：条目数、API 字节、图片字节、待同步操作数。
 *
 * 浏览器外 / 无 Cache Storage / 无 IndexedDB 时降级 no-op；存储与网络依赖均可注入，便于单测。
 */

import { createStore, del, get, keys, set } from "idb-keyval";
import type { Entry, EntryListResponse } from "@/types/api";
import {
  readOfflineCacheSettings,
  type OfflineCacheSettings,
} from "@/lib/offline-cache-settings";
import {
  clearOfflineQueue,
  countQueuedOps,
  type QueueStoreAdapter,
} from "@/lib/offline-queue";
import { getProxiedImageUrl } from "@/lib/image-proxy";
import { extractImagesFromHtml } from "@/lib/extract-images";

/** SW 里 API 响应缓存名（版本号在缓存名里，见 vite.config.ts runtimeCaching）。 */
export const OFFLINE_API_CACHE_NAME = "krss-offline-api-v1";
/** 图片代理缓存名（既有规则，预取主动填充）。 */
export const PROXIED_IMAGES_CACHE_NAME = "proxied-images-cache";

// idb-keyval 的 createStore 一个 DB 只建一个店：同一 DB 名再建第二店不会触发
// upgradeneeded（版本不变），第二店会缺失。故条目元数据与归属指纹各用独立库。
const ENTRIES_DB_NAME = "krss-offline-cache-entries";
const META_DB_NAME = "krss-offline-cache-meta";
const ENTRIES_STORE = "entries";
const META_STORE = "meta";
const OWNER_KEY = "owner";
/** 列表/元数据响应在 meta 库里的键前缀（与 OWNER_KEY 分开存放）。 */
const LIST_META_PREFIX = "list:";
/** 条目详情响应路径：/api/entries/<数字 id>；API 缓存里其余键都是列表/计数/元数据响应。 */
const DETAIL_URL_RE = /^\/api\/entries\/\d+$/;

/** 单次预取运行的墙钟预算（ms）：超时即安全退出，剩余条目下次再补。 */
const RUN_BUDGET_MS = 90_000;
/** 预取并发上限（计划：≤3）。 */
const PREFETCH_CONCURRENCY = 3;
/** 每篇正文最多预取的图片数（计划：≤3 张）。 */
const MAX_IMAGES_PER_ENTRY = 3;
/** 候选列表分页每页条数。 */
const PAGE_SIZE = 100;
/** 单次预取最多翻的页数（兜底，防止异常接口一直 hasMore）。 */
const MAX_PAGES = 5;

export interface CachedEntryMeta {
  entryId: string;
  starred: boolean;
  /** 发布时间（ms epoch）。 */
  publishedAt: number;
  cachedAt: number;
  imageUrls: string[];
}

/**
 * 列表 / 计数 / 元数据响应的缓存元数据（issue #25 复审补全）。
 *
 * SW 由 Service Worker 写入缓存，纯前端 JS 拦截不到写入；这里在 prune / 统计扫描时
 * 登记识别：缺元数据的列表缓存按「最旧」处理（cachedAt=0），先于有条目详情被淘汰。
 */
export interface CachedListMeta {
  /** 缓存键（路径 + 查询串，去 origin）。 */
  url: string;
  cachedAt: number;
  /** 响应字节数（登记时快照，淘汰/统计以实时计量为准）。 */
  size: number;
}

export interface OfflineCacheStats {
  entries: number;
  bytes: number;
  apiBytes: number;
  imageBytes: number;
  pending: number;
}

// ---------- 可注入依赖 ----------

export interface CacheLikeAdapter {
  match(request: string): Promise<Response | undefined>;
  keys(): Promise<readonly Request[]>;
  delete(request: string): Promise<boolean>;
}

export interface CacheStorageAdapter {
  open(name: string): Promise<CacheLikeAdapter>;
  keys(): Promise<string[]>;
  delete(name: string): Promise<boolean>;
}

export interface CacheStoreAdapter {
  get<T>(key: string): Promise<T | undefined>;
  set<T>(key: string, value: T): Promise<void>;
  del(key: string): Promise<void>;
  keys(): Promise<string[]>;
}

export interface OfflineCacheDeps {
  entriesStore?: CacheStoreAdapter;
  metaStore?: CacheStoreAdapter;
  cacheStorage?: CacheStorageAdapter;
  /** 拉取条目列表（生产接 api.listEntries）。 */
  fetchList?: (params: {
    unreadOnly?: boolean;
    starredOnly?: boolean;
    limit: number;
    offset: number;
  }) => Promise<EntryListResponse>;
  /** 拉取单条详情（生产接 api.getEntry）。 */
  fetchEntry?: (id: string) => Promise<Entry>;
  /** 预取图片（生产走 fetch，经过 SW 图片缓存）。 */
  fetchImage?: (url: string) => Promise<void>;
  /** 测试覆盖：直接注入设置（否则读 localStorage）。 */
  settings?: OfflineCacheSettings;
  /** 测试覆盖：写队列存储适配器。 */
  queueStore?: QueueStoreAdapter;
  now?: () => number;
}

const entriesStore = createStore(ENTRIES_DB_NAME, ENTRIES_STORE);
const metaStore = createStore(META_DB_NAME, META_STORE);

function defaultEntriesAdapter(): CacheStoreAdapter {
  if (!hasIndexedDB()) return noopStoreAdapter;
  return {
    get: <T>(key: string) => get<T>(key, entriesStore),
    set: <T>(key: string, value: T) => set(key, value, entriesStore),
    del: (key: string) => del(key, entriesStore),
    keys: () => keys(entriesStore),
  };
}

function defaultMetaAdapter(): CacheStoreAdapter {
  if (!hasIndexedDB()) return noopStoreAdapter;
  return {
    get: <T>(key: string) => get<T>(key, metaStore),
    set: <T>(key: string, value: T) => set(key, value, metaStore),
    del: (key: string) => del(key, metaStore),
    keys: () => keys(metaStore),
  };
}

function defaultCacheStorage(): CacheStorageAdapter | undefined {
  if (typeof caches === "undefined") return undefined;
  return {
    open: (name) => caches.open(name),
    keys: () => caches.keys(),
    delete: (name) => caches.delete(name),
  };
}

function isBrowser(): boolean {
  return typeof window !== "undefined";
}

/** IndexedDB 可用性：jsdom / 无浏览器环境降级 no-op，不抛 ReferenceError。 */
function hasIndexedDB(): boolean {
  return typeof indexedDB !== "undefined";
}

/** 无 IndexedDB 环境下的空适配器：读空、写删都 no-op。 */
const noopStoreAdapter: CacheStoreAdapter = {
  get: async () => undefined,
  set: async () => undefined,
  del: async () => undefined,
  keys: async () => [],
};

function nowOf(deps?: OfflineCacheDeps): number {
  return deps?.now?.() ?? Date.now();
}

function settingsOf(deps?: OfflineCacheDeps): OfflineCacheSettings {
  return deps?.settings ?? readOfflineCacheSettings();
}

function queueDeps(deps?: OfflineCacheDeps): { store?: QueueStoreAdapter } {
  return deps?.queueStore ? { store: deps.queueStore } : {};
}

function isOnline(): boolean {
  return typeof navigator === "undefined" || navigator.onLine !== false;
}

// ---------- 账号指纹 ----------

/**
 * 账号指纹：登录 token 的 djb2 哈希（与 query-persist 同一套口径，不落原文）。
 * 无令牌返回 "anon"。
 */
export function ownerFingerprint(token: string | null | undefined): string {
  if (!token) return "anon";
  let h = 5381;
  for (let i = 0; i < token.length; i += 1) {
    h = ((h << 5) + h + token.charCodeAt(i)) | 0;
  }
  return `u${(h >>> 0).toString(36)}`;
}

async function readOwner(deps?: OfflineCacheDeps): Promise<string | undefined> {
  const store = deps?.metaStore ?? defaultMetaAdapter();
  return store.get<string>(OWNER_KEY);
}

async function writeOwner(owner: string, deps?: OfflineCacheDeps): Promise<void> {
  const store = deps?.metaStore ?? defaultMetaAdapter();
  await store.set(OWNER_KEY, owner);
}

// ---------- 纯逻辑（可单测） ----------

/** 发布时间解析：缺省 / 非法值返回 0（视为最旧，便于淘汰）。 */
export function parsePublishedAt(raw: string | undefined): number {
  if (!raw) return 0;
  const t = new Date(raw).getTime();
  return Number.isFinite(t) ? t : 0;
}

/** 保留期内：发布时间 >= now - retentionDays*86400000。 */
export function withinRetention(
  publishedAt: number,
  now: number,
  retentionDays: number,
): boolean {
  const cutoff = now - retentionDays * 24 * 60 * 60 * 1000;
  return publishedAt >= cutoff;
}

/**
 * 候选筛选：保留期内的条目。返回去重后的列表（按 entryId）。
 */
export function filterCandidates(
  entries: Entry[],
  now: number,
  retentionDays: number,
): Entry[] {
  const seen = new Set<string>();
  const out: Entry[] = [];
  for (const entry of entries) {
    if (!entry.id || seen.has(entry.id)) continue;
    if (!withinRetention(parsePublishedAt(entry.publishedAt), now, retentionDays))
      continue;
    seen.add(entry.id);
    out.push(entry);
  }
  return out;
}

/**
 * 选出本轮预取目标：已有未过期缓存的跳过；星标优先，其余按发布时间倒序；截断到 maxEntries。
 */
export function selectTargets(
  entries: Entry[],
  existing: ReadonlyMap<string, CachedEntryMeta>,
  maxEntries: number,
  freshSince = Number.NEGATIVE_INFINITY,
): Entry[] {
  // 只有「本轮保留期内缓存过」的才跳过；陈旧的缓存 meta 仍重新预取。
  const fresh = entries.filter((entry) => {
    const meta = existing.get(entry.id);
    return !meta || meta.cachedAt < freshSince;
  });
  const starred = fresh
    .filter((entry) => entry.starred)
    .sort(
      (a, b) =>
        parsePublishedAt(b.publishedAt) - parsePublishedAt(a.publishedAt),
    );
  const rest = fresh
    .filter((entry) => !entry.starred)
    .sort(
      (a, b) =>
        parsePublishedAt(b.publishedAt) - parsePublishedAt(a.publishedAt),
    );
  return [...starred, ...rest].slice(0, maxEntries);
}

/**
 * 淘汰顺序：非星标最旧先淘汰，再星标最旧。返回按「先淘汰」排序的元数据数组。
 */
export function evictionOrder(
  metas: CachedEntryMeta[],
): CachedEntryMeta[] {
  const nonStarred = metas
    .filter((meta) => !meta.starred)
    .sort((a, b) => a.cachedAt - b.cachedAt);
  const starred = metas
    .filter((meta) => meta.starred)
    .sort((a, b) => a.cachedAt - b.cachedAt);
  return [...nonStarred, ...starred];
}

// ---------- 元数据读写 ----------

async function readAllMetas(deps?: OfflineCacheDeps): Promise<CachedEntryMeta[]> {
  if (!isBrowser()) return [];
  const store = deps?.entriesStore ?? defaultEntriesAdapter();
  const allKeys = await store.keys();
  const metas: CachedEntryMeta[] = [];
  for (const key of allKeys) {
    const meta = await store.get<CachedEntryMeta>(key);
    if (meta && typeof meta.entryId === "string") metas.push(meta);
  }
  return metas;
}

async function readMetaMap(
  deps?: OfflineCacheDeps,
): Promise<Map<string, CachedEntryMeta>> {
  const map = new Map<string, CachedEntryMeta>();
  for (const meta of await readAllMetas(deps)) map.set(meta.entryId, meta);
  return map;
}

async function writeMeta(
  meta: CachedEntryMeta,
  deps?: OfflineCacheDeps,
): Promise<void> {
  const store = deps?.entriesStore ?? defaultEntriesAdapter();
  await store.set(meta.entryId, meta);
}

async function deleteMeta(entryId: string, deps?: OfflineCacheDeps): Promise<void> {
  const store = deps?.entriesStore ?? defaultEntriesAdapter();
  await store.del(entryId);
}

/** 缓存键归一化：剥离 origin，保留路径 + 查询串（同路径不同查询是不同响应）。 */
function cacheKeyOf(rawUrl: string): string {
  try {
    const url = new URL(rawUrl, "http://localhost");
    return `${url.pathname}${url.search}`;
  } catch {
    return rawUrl;
  }
}

/** 判定 API 缓存里的某条响应是否为条目详情（其余视为列表/计数/元数据响应）。 */
function isDetailUrl(rawUrl: string): boolean {
  try {
    const url = new URL(rawUrl, "http://localhost");
    return DETAIL_URL_RE.test(url.pathname);
  } catch {
    return false;
  }
}

// ---------- 列表响应元数据 ----------

/** 纳入离线 API 缓存的列表 / 计数 / 元数据接口路径（不含条目详情）。 */
const OFFLINE_LIST_API_PATHS = new Set([
  "/api/entries",
  "/api/entries/count",
  "/api/entries/search",
  "/api/feeds",
  "/api/folders",
  "/api/filters",
  "/api/unread-counts",
  "/api/filters/view-counts",
]);

/** 判定请求路径是否属于离线缓存里的列表 / 计数 / 元数据响应。 */
export function isOfflineListApiPath(path: string): boolean {
  const pathname = path.split(/[?#]/, 1)[0] ?? "";
  return OFFLINE_LIST_API_PATHS.has(pathname);
}

/**
 * 登记一条列表 / 计数 / 元数据响应的缓存元数据。
 * Service Worker 写 Cache Storage 时页面侧拿不到通知，因此由 API 请求层在成功响应后
 * 调用这里回填 cachedAt / size，供 prune 的保留期与「最旧列表先淘汰」使用。
 */
export async function recordOfflineListResponse(
  path: string,
  size: number,
  deps?: OfflineCacheDeps,
): Promise<void> {
  if (!isOfflineListApiPath(path)) return;
  const store = deps?.metaStore ?? defaultMetaAdapter();
  const url = cacheKeyOf(path);
  const meta: CachedListMeta = {
    url,
    cachedAt: nowOf(deps),
    size: Math.max(0, Math.floor(size)),
  };
  await store.set(`${LIST_META_PREFIX}${url}`, meta);
}

async function readListMetas(
  deps?: OfflineCacheDeps,
): Promise<Map<string, CachedListMeta>> {
  const store = deps?.metaStore ?? defaultMetaAdapter();
  const allKeys = await store.keys();
  const metas = new Map<string, CachedListMeta>();
  for (const key of allKeys) {
    if (!key.startsWith(LIST_META_PREFIX)) continue;
    const meta = await store.get<CachedListMeta>(key);
    if (meta && typeof meta.url === "string") metas.set(meta.url, meta);
  }
  return metas;
}

async function deleteListMeta(
  url: string,
  deps?: OfflineCacheDeps,
): Promise<void> {
  const store = deps?.metaStore ?? defaultMetaAdapter();
  await store.del(`${LIST_META_PREFIX}${url}`);
}

interface ListCacheSnapshot {
  url: string;
  cachedAt: number;
  bytes: number;
}

/**
 * 扫描 API 缓存，挑出列表/计数/元数据响应。
 * 缺元数据的列表 cachedAt 记 0（视为最旧），不做首次见老化回填；同时清理已经不在
 * 缓存里的陈旧列表元数据。
 */
async function snapshotListCaches(
  deps?: OfflineCacheDeps,
): Promise<ListCacheSnapshot[]> {
  const cache = await openCache(OFFLINE_API_CACHE_NAME, deps);
  if (!cache) return [];
  const known = await readListMetas(deps);
  const requests = await cache.keys();
  const out: ListCacheSnapshot[] = [];
  for (const request of requests) {
    const url = cacheKeyOf(request.url);
    if (isDetailUrl(url)) continue;
    let bytes = 0;
    try {
      const response = await cache.match(request.url);
      if (response) {
        bytes = (await response.clone().arrayBuffer()).byteLength;
      }
    } catch {
      bytes = 0;
    }
    const meta = known.get(url);
    out.push({ url, cachedAt: meta?.cachedAt ?? 0, bytes });
  }
  // 清理已不在缓存中的陈旧列表元数据。
  for (const url of known.keys()) {
    if (!out.some((item) => item.url === url)) {
      await deleteListMeta(url, deps).catch(() => undefined);
    }
  }
  return out;
}

// ---------- Cache Storage 清理 / 计量 ----------

async function openCache(
  name: string,
  deps?: OfflineCacheDeps,
): Promise<CacheLikeAdapter | undefined> {
  const storage = deps?.cacheStorage ?? defaultCacheStorage();
  if (!storage) return undefined;
  try {
    return await storage.open(name);
  } catch {
    return undefined;
  }
}

async function cacheEntryBytes(cache: CacheLikeAdapter, request: Request): Promise<number> {
  try {
    const response = await cache.match(request.url);
    if (!response) return 0;
    const buffer = await response.clone().arrayBuffer();
    return buffer.byteLength;
  } catch {
    return 0;
  }
}

/** 统计某个缓存名下的响应总字节；读不到响应按 0 计。 */
async function measureCache(
  name: string,
  deps?: OfflineCacheDeps,
): Promise<number> {
  const cache = await openCache(name, deps);
  if (!cache) return 0;
  try {
    const requests = await cache.keys();
    let total = 0;
    for (const request of requests) {
      total += await cacheEntryBytes(cache, request);
    }
    return total;
  } catch {
    return 0;
  }
}

/** 删除缓存名下命中某 URL 列表的响应（详情 + 对应图片）。 */
async function dropCachedResponses(
  name: string,
  urls: string[],
  deps?: OfflineCacheDeps,
): Promise<void> {
  if (urls.length === 0) return;
  const cache = await openCache(name, deps);
  if (!cache) return;
  await Promise.all(urls.map((url) => cache.delete(url).catch(() => undefined)));
}

async function clearNamedCaches(deps?: OfflineCacheDeps): Promise<void> {
  const storage = deps?.cacheStorage ?? defaultCacheStorage();
  if (!storage) return;
  await Promise.all([
    storage.delete(OFFLINE_API_CACHE_NAME).catch(() => undefined),
    storage.delete(PROXIED_IMAGES_CACHE_NAME).catch(() => undefined),
  ]);
}

async function clearStore(store: CacheStoreAdapter): Promise<void> {
  const keys = await store.keys();
  await Promise.all(keys.map((key) => store.del(key)));
}

async function clearMetadata(deps?: OfflineCacheDeps): Promise<void> {
  const entries = deps?.entriesStore ?? defaultEntriesAdapter();
  const meta = deps?.metaStore ?? defaultMetaAdapter();
  // 两个库各自独立清理：任一店异常不拖垮另一店。
  await Promise.allSettled([clearStore(entries), clearStore(meta)]);
}

// ---------- 账号隔离 ----------

/**
 * 校验当前缓存归属：指纹变化（换账号）或功能关闭时，清掉旧账号的 API / 图片缓存、
 * 元数据与写队列，防跨账号串数据。返回当前是否归属一致（false = 已清理）。
 */
export async function ensureOwnership(
  token: string | null,
  deps?: OfflineCacheDeps,
): Promise<boolean> {
  if (!isBrowser()) return true;
  const settings = settingsOf(deps);
  const current = ownerFingerprint(token);
  const stored = await readOwner(deps);

  if (!settings.enabled || current === "anon") {
    await clearAllForAccount(deps);
    return false;
  }
  if (stored !== undefined && stored !== current) {
    await clearAllForAccount(deps);
    return false;
  }
  await writeOwner(current, deps);
  return true;
}

/** 清掉本账号全部离线内容缓存 + 元数据 + 写队列（登出 / 跨账号）。 */
export async function clearAllForAccount(deps?: OfflineCacheDeps): Promise<void> {
  await clearNamedCaches(deps);
  await clearMetadata(deps);
  await clearOfflineQueue(queueDeps(deps));
}

// ---------- 预取 ----------

export interface PrefetchProgress {
  checked: number;
  total: number;
}

export interface RunPrefetchOptions {
  onProgress?: (progress: PrefetchProgress) => void;
  signal?: AbortSignal;
}

function abortRequested(signal?: AbortSignal): boolean {
  return signal?.aborted === true;
}

/** 分页拉取一类候选（未读 / 星标），翻到无更多 / 超保留期 / 达到页数上限为止。 */
async function collectCandidates(
  mode: "unread" | "starred",
  fetchList: NonNullable<OfflineCacheDeps["fetchList"]>,
  cutoff: number,
): Promise<Entry[]> {
  const collected: Entry[] = [];
  for (let page = 0; page < MAX_PAGES; page += 1) {
    let response: Awaited<ReturnType<typeof fetchList>>;
    try {
      response = await fetchList({
        unreadOnly: mode === "unread" ? true : undefined,
        starredOnly: mode === "starred" ? true : undefined,
        limit: PAGE_SIZE,
        offset: page * PAGE_SIZE,
      });
    } catch {
      // 列表拉取失败（离线 / 后端抖动）结束这一类候选收集，不重试也不抛给调度器。
      break;
    }
    const entries = response.entries ?? [];
    if (entries.length === 0) break;
    let olderThanCutoff = 0;
    for (const entry of entries) {
      if (parsePublishedAt(entry.publishedAt) < cutoff) olderThanCutoff += 1;
      collected.push(entry);
    }
    if (!response.hasMore || olderThanCutoff === entries.length) break;
  }
  return collected;
}

/** 提取一篇条目要预取的图片代理 URL（缩略图 + 正文前几张，去重、最多 3 张）。 */
export function entryImageUrls(entry: Entry): string[] {
  const sources: string[] = [];
  if (entry.thumbnailUrl) sources.push(entry.thumbnailUrl);
  const html = entry.readableContent ?? entry.content ?? "";
  sources.push(...extractImagesFromHtml(html));
  const urls: string[] = [];
  const seen = new Set<string>();
  for (const src of sources) {
    const proxied = getProxiedImageUrl(src, entry.url);
    if (!proxied || seen.has(proxied)) continue;
    seen.add(proxied);
    urls.push(proxied);
    if (urls.length >= MAX_IMAGES_PER_ENTRY) break;
  }
  return urls;
}

/** 并发池： items 分批喂给 worker，受控并发；取消 / 预算到点即停。 */
async function runPool(
  targets: Entry[],
  worker: (entry: Entry) => Promise<void>,
  concurrency: number,
  signal?: AbortSignal,
): Promise<void> {
  let index = 0;
  const workers = Array.from({ length: Math.min(concurrency, targets.length) }, async () => {
    while (index < targets.length) {
      if (abortRequested(signal)) return;
      const entry = targets[index];
      index += 1;
      if (!entry) return;
      await worker(entry);
    }
  });
  await Promise.all(workers);
}

/**
 * 运行一轮离线预取。
 *
 * 仅在启用、在线、浏览器环境执行；离线 / 关闭时直接返回。
 * 完成后跑一次容量清理；被取消安全退出（已落盘的元数据保留）。
 */
export async function runOfflineCache(
  options?: RunPrefetchOptions,
  deps?: OfflineCacheDeps,
): Promise<void> {
  if (!isBrowser() || !isOnline()) return;
  const settings = settingsOf(deps);
  if (!settings.enabled) return;

  const startedAt = nowOf(deps);
  const existing = await readMetaMap(deps);
  const fetchList = deps?.fetchList;
  const fetchEntry = deps?.fetchEntry;
  if (!fetchList || !fetchEntry) return;

  const cutoff = startedAt - settings.retentionDays * 24 * 60 * 60 * 1000;
  const fetchImage =
    deps?.fetchImage ??
    (async (url: string) => {
      await fetch(url);
    });

  const rawUnread = await collectCandidates("unread", fetchList, cutoff);
  const rawStarred = await collectCandidates("starred", fetchList, cutoff);
  const candidates = filterCandidates(
    [...rawUnread, ...rawStarred],
    startedAt,
    settings.retentionDays,
  );
  const freshSince =
    startedAt - settings.retentionDays * 24 * 60 * 60 * 1000;
  const targets = selectTargets(
    candidates,
    existing,
    settings.maxEntries,
    freshSince,
  );

  options?.onProgress?.({ checked: 0, total: targets.length });

  let checked = 0;
  await runPool(
    targets,
    async (entry) => {
      if (abortRequested(options?.signal)) return;
      if (nowOf(deps) - startedAt > RUN_BUDGET_MS) return;
      try {
        const detail = await fetchEntry(entry.id);
        const imageUrls = entryImageUrls(detail);
        await Promise.all(
          imageUrls.map((url) => fetchImage(url).catch(() => undefined)),
        );
        const meta: CachedEntryMeta = {
          entryId: entry.id,
          starred: detail.starred || entry.starred,
          publishedAt: parsePublishedAt(detail.publishedAt ?? entry.publishedAt),
          cachedAt: nowOf(deps),
          imageUrls,
        };
        await writeMeta(meta, deps);
      } catch {
        // 单篇失败不阻断整轮：跳过，下次预取再补。
      }
      checked += 1;
      options?.onProgress?.({ checked, total: targets.length });
    },
    PREFETCH_CONCURRENCY,
    options?.signal,
  );

  await pruneOfflineCache(deps);
}

// ---------- 容量清理 ----------

/**
 * 容量清理，淘汰优先级（从先到后）：
 * 1. 超保留期的条目（连同其详情响应与图片）；
 * 2. 超保留期的列表 / 计数 / 元数据响应；
 * 3. 超 maxEntries：非星标条目最旧 → 星标条目最旧（列表不占篇数配额）；
 * 4. 超 maxMB：先最旧的列表响应，再按非星标最旧 → 星标最旧淘汰条目详情，直到篇数与空间双达标。
 * 总字节口径不变：API 缓存 + 图片缓存实时计量。
 */
export async function pruneOfflineCache(
  deps?: OfflineCacheDeps,
): Promise<void> {
  if (!isBrowser()) return;
  const settings = settingsOf(deps);
  const now = nowOf(deps);
  const cutoff = now - settings.retentionDays * 24 * 60 * 60 * 1000;
  let metas = await readAllMetas(deps);

  // 1. 过期条目先删
  const alive: CachedEntryMeta[] = [];
  for (const meta of metas) {
    if (!withinRetention(meta.publishedAt, now, settings.retentionDays)) {
      await dropMeta(meta, deps);
    } else {
      alive.push(meta);
    }
  }
  metas = alive;

  // 2. 过期列表响应先删（按登记 cachedAt；无元数据的不视为过期）
  const expiredLists = (await snapshotListCaches(deps)).filter(
    (list) => list.cachedAt > 0 && list.cachedAt < cutoff,
  );
  for (const list of expiredLists) await dropListResponse(list.url, deps);

  // 3. 篇数超限淘汰（只数条目详情，列表响应不计入篇数配额）
  const order = evictionOrder(metas);
  if (order.length > settings.maxEntries) {
    const toDrop = order.slice(0, order.length - settings.maxEntries);
    for (const meta of toDrop) await dropMeta(meta, deps);
    metas = metas.filter((meta) => !toDrop.some((d) => d.entryId === meta.entryId));
  }

  // 4. 空间超限淘汰：先最旧列表，再条目详情（计量失败时不强行删，避免误清）
  const maxBytes = settings.maxMB * 1024 * 1024;
  const measureAll = async (): Promise<number> => {
    const [apiBytes, imageBytes] = await Promise.all([
      measureCache(OFFLINE_API_CACHE_NAME, deps),
      measureCache(PROXIED_IMAGES_CACHE_NAME, deps),
    ]);
    return apiBytes + imageBytes;
  };
  let bytes = await measureAll();
  if (bytes > maxBytes) {
    const lists = (await snapshotListCaches(deps)).sort(
      (a, b) => a.cachedAt - b.cachedAt,
    );
    for (const list of lists) {
      if (bytes <= maxBytes) break;
      await dropListResponse(list.url, deps);
      bytes = await measureAll();
    }
    const remaining = evictionOrder(metas);
    for (const meta of remaining) {
      if (bytes <= maxBytes) break;
      await dropMeta(meta, deps);
      bytes = await measureAll();
    }
  }
}

async function dropMeta(meta: CachedEntryMeta, deps?: OfflineCacheDeps): Promise<void> {
  const detailUrl = `/api/entries/${meta.entryId}`;
  await dropCachedResponses(OFFLINE_API_CACHE_NAME, [detailUrl], deps);
  await dropCachedResponses(PROXIED_IMAGES_CACHE_NAME, meta.imageUrls, deps);
  await deleteMeta(meta.entryId, deps);
}

/** 删除一条列表/元数据响应及其元数据。 */
async function dropListResponse(
  url: string,
  deps?: OfflineCacheDeps,
): Promise<void> {
  await dropCachedResponses(OFFLINE_API_CACHE_NAME, [url], deps);
  await deleteListMeta(url, deps);
}

/** 一键清空离线内容缓存（保留写队列：待同步操作不随缓存清空丢弃）。 */
export async function clearOfflineCache(deps?: OfflineCacheDeps): Promise<void> {
  await clearNamedCaches(deps);
  await clearMetadata(deps);
}

// ---------- 统计 ----------

/** 当前离线缓存统计；pending 来自写队列。 */
export async function getOfflineCacheStats(
  deps?: OfflineCacheDeps,
): Promise<OfflineCacheStats> {
  const entries = await readAllMetas(deps);
  const [apiBytes, imageBytes, pending] = await Promise.all([
    measureCache(OFFLINE_API_CACHE_NAME, deps),
    measureCache(PROXIED_IMAGES_CACHE_NAME, deps),
    countQueuedOps(queueDeps(deps)),
  ]);
  return {
    entries: entries.length,
    bytes: apiBytes + imageBytes,
    apiBytes,
    imageBytes,
    pending,
  };
}

// ---------- 调度（启动 / 定时 / 在线恢复） ----------

let pruneTimer: ReturnType<typeof setInterval> | null = null;
let prefetchTimer: ReturnType<typeof setInterval> | null = null;

const PREFETCH_INTERVAL_MS = 30 * 60 * 1000;
const PRUNE_INTERVAL_MS = 10 * 60 * 1000;

/**
 * 启动离线调度：在线时跑一轮预取 + 清理；挂 online 监听（恢复网络后回放队列并补一轮）；
 * 挂定时预取（30 分钟）与定时清理（10 分钟）。返回停止函数。
 */
export function startOfflineScheduler(
  hooks?: {
    onFlush?: () => void;
    onPrefetched?: () => void;
  },
  deps?: OfflineCacheDeps,
): () => void {
  if (!isBrowser()) return () => undefined;

  const settings = (): OfflineCacheSettings => settingsOf(deps);

  const runPrefetch = async (): Promise<void> => {
    if (!settings().enabled || !isOnline()) return;
    await runOfflineCache(undefined, deps);
    hooks?.onPrefetched?.();
  };

  const onOnline = (): void => {
    hooks?.onFlush?.();
    void runPrefetch();
  };

  void runPrefetch();
  void pruneOfflineCache(deps);

  window.addEventListener("online", onOnline);

  prefetchTimer = setInterval(() => void runPrefetch(), PREFETCH_INTERVAL_MS);
  pruneTimer = setInterval(() => void pruneOfflineCache(deps), PRUNE_INTERVAL_MS);

  return () => {
    window.removeEventListener("online", onOnline);
    if (prefetchTimer !== null) clearInterval(prefetchTimer);
    if (pruneTimer !== null) clearInterval(pruneTimer);
    prefetchTimer = null;
    pruneTimer = null;
  };
}
