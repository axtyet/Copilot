import type { InfiniteData, QueryClient } from "@tanstack/react-query";
import { listEntries } from "@/api";
import type { Entry, EntryListParams, EntryListResponse } from "@/types/api";

/**
 * 58-3「新条目无感添加」：刷新完成时把新条目并到已加载列表的头部，
 * 而不是按旧 offset 把整个窗口重拉一遍。
 *
 * 为什么不能整窗重拉：列表是 offset 分页（pageSize 50），已加载 N 页时窗口覆盖
 * 「第 0 ~ 50N 条」。刷新往头部插入 S 条后，按旧 offset 重拉拿到的是**新的**第
 * 0 ~ 50N 条 —— 用户正在读的那张卡被顶到 50N 之外，节点直接从 DOM 里消失，
 * 浏览器原生 scroll anchoring 也失去锚点，表现就是「读着读着列表整块滚过去/
 * 内容换了一批」（2026-11-01 实测：头部插 300 条后目标节点 dead、卡片数 250→724）。
 *
 * 这里的做法：往上翻页直到撞见列表里已有的 id，把撞见之前的条目并进第一页。
 * 已加载的节点一个都不动，新增的高度交给浏览器 anchoring / 虚拟列表补偿去吃掉。
 *
 * 2026-11-30：同一份逻辑还要覆盖「刷新时不在前台、之后才切回来的列表」。刷新完成
 * 时只同步 active 查询，切走的视图（例如社媒根视图 vs. 某个文件夹）缓存里没有新
 * 条目；而滚动标已读的乐观 patch 又把它们的 `dataUpdatedAt` 刷成「刚更新」，
 * 切回来时 `refetchOnMount` 不重拉，于是根视图永远看不到新条目。这里加了
 * `syncEntriesHeadOnActivate`：视图挂载/激活时，对「上次刷新之后没同步过」的
 * 当前列表补一次 offset=0 的头部并入。
 */

/** 一次头部同步最多往上翻多少条（防止「缓存被清空」这类极端场景无限翻页） */
const MAX_SCAN_ENTRIES = 600;

const DEFAULT_PAGE_SIZE = 50;

export interface HeadSyncSummary {
  /** 处理过的列表查询数 */
  queries: number;
  /** 并入的新条目数 */
  added: number;
  /** 与已有列表对不上（如缓存被清空/条目被删）而退回整体重拉的查询数 */
  reloads: number;
}

interface EntriesQueryRef {
  queryKey: readonly unknown[];
  queryHash: string;
  state: { data: unknown; dataUpdatedAt: number; fetchStatus?: string };
  isActive(): boolean;
  getObserversCount(): number;
}

/**
 * 最近一次「刷新完成」的时间戳。视图激活时用它判断缓存是不是刷新前的旧数据，
 * 同时给每个查询记一个「已同步到哪一次刷新」的戳，避免每次挂载都翻页。
 */
let lastRefreshStamp = 0;
const syncedStampByQuery = new WeakMap<object, number>();
/** 激活同步与刷新同步可能同时盯上同一个查询，按 queryHash 拒绝重入 */
const syncInFlightByHash = new Set<string>();
/**
 * 文章列表的整窗重取请求若恰逢 query 正在 fetching（翻页、聚焦重拉等），
 * 不能当下再 invalidate（默认会取消在途请求），也不能直接记成已同步——否则
 * 本次刷新会丢。等当前请求落到 idle 后再补一次整窗重取，并合并期间到来的新刷新戳。
 */
const pendingArticleReloadByQuery = new WeakMap<
  object,
  { stamp: number; summary: HeadSyncSummary }
>();

function deferArticleReloadUntilIdle(
  queryClient: QueryClient,
  query: EntriesQueryRef,
  stamp: number,
  summary: HeadSyncSummary,
): void {
  const existing = pendingArticleReloadByQuery.get(query);
  if (existing) {
    existing.stamp = Math.max(existing.stamp, stamp);
    existing.summary = summary;
    return;
  }

  const pending = { stamp, summary };
  pendingArticleReloadByQuery.set(query, pending);
  let unsubscribe: () => void = () => undefined;

  const tryRun = () => {
    if (query.state.fetchStatus === "fetching") return;
    const current = pendingArticleReloadByQuery.get(query);
    if (!current) return;
    pendingArticleReloadByQuery.delete(query);
    unsubscribe();
    if (isSyncedAt(query, current.stamp)) return;
    current.summary.reloads += 1;
    void queryClient.invalidateQueries({ queryKey: query.queryKey });
    markSynced(query, current.stamp);
  };

  unsubscribe = queryClient.getQueryCache().subscribe((event) => {
    if (event.query !== query) return;
    tryRun();
  });
  if (query.state.fetchStatus !== "fetching") {
    queueMicrotask(tryRun);
  }
}

function isInfiniteEntriesData(
  value: unknown,
): value is InfiniteData<EntryListResponse> {
  return (
    typeof value === "object" &&
    value !== null &&
    Array.isArray((value as InfiniteData<EntryListResponse>).pages)
  );
}

function markSynced(query: EntriesQueryRef, stamp: number): void {
  syncedStampByQuery.set(query, stamp);
}

function isSyncedAt(query: EntriesQueryRef, stamp: number): boolean {
  return (syncedStampByQuery.get(query) ?? 0) >= stamp;
}

/**
 * 判断查询参数是否对应文章列表。
 * 订阅（feed）范围的文章视图 queryKey 只带 feedId、不带 contentType（见 selectionToParams），
 * 运行时从 feeds 缓存反查该订阅的类型；调用方能直接提供当前 contentType 时优先用调用方口径。
 */
function isArticleQuery(
  queryClient: QueryClient,
  params: EntryListParams,
  contentTypeHint?: string,
): boolean {
  if (contentTypeHint !== undefined) return contentTypeHint === "article";
  if (params.contentType === "article") return true;
  if (params.contentType !== undefined) return false;
  if (!params.feedId) return false;
  const feeds = queryClient.getQueryData<Array<{ id: string; type?: string }>>([
    "feeds",
  ]);
  return feeds?.find((feed) => feed.id === params.feedId)?.type === "article";
}

/**
 * 同步单个查询：从 offset 0 往上翻，直到撞见已知 id，把新条目并到第一页前面。
 * 返回 true 表示这个查询已经处理到「本次刷新」为止（可以记戳）。
 */
async function syncOneQuery(
  queryClient: QueryClient,
  query: EntriesQueryRef,
  summary: HeadSyncSummary,
  stamp: number,
  contentTypeHint?: string,
): Promise<boolean> {
  const data = query.state.data;
  if (!isInfiniteEntriesData(data) || data.pages.length === 0) return false;

  const knownIds = new Set<string>();
  for (const page of data.pages) {
    for (const entry of page.entries) knownIds.add(entry.id);
  }
  // 列表当前是空的：没有可锚定的窗口，交给普通重拉
  if (knownIds.size === 0) {
    summary.reloads += 1;
    void queryClient.invalidateQueries({ queryKey: query.queryKey });
    markSynced(query, stamp);
    return true;
  }

  const params = query.queryKey[1] as EntryListParams | undefined;
  if (!params || typeof params !== "object") return false;

  /**
   * 文章列表是虚拟列表（行按 index 绝对定位、实测行高缓存在 index 上），
   * 头部插进来的行会让所有行的下标整体后移，实测缓存与下标全部错位，
   * 连「读着的那一行」都可能被卸载 —— 这类列表无法靠并入保住位置，
   * 改成「仅当缓存早于本次刷新时整窗重取一次」，不再按旧 staleTime 每次都重拉。
   */
  if (isArticleQuery(queryClient, params, contentTypeHint)) {
    if (query.state.dataUpdatedAt < stamp) {
      if (query.state.fetchStatus === "fetching") {
        // 当前在途请求可能是下一页、聚焦重拉，或上一轮整窗重取：都不取消，
        // 等它结束再整窗重取一次；此时不 markSynced，保证本次刷新不会丢。
        deferArticleReloadUntilIdle(queryClient, query, stamp, summary);
      } else {
        summary.reloads += 1;
        void queryClient.invalidateQueries({ queryKey: query.queryKey });
        markSynced(query, stamp);
      }
    } else {
      markSynced(query, stamp);
    }
    return true;
  }

  const pageSize = params.limit ?? DEFAULT_PAGE_SIZE;
  const listParams: EntryListParams = { ...params, limit: pageSize };

  const collected: Entry[] = [];
  let offset = 0;
  let matched = false;

  while (offset < MAX_SCAN_ENTRIES) {
    const page = await listEntries({ ...listParams, offset });
    for (const entry of page.entries) {
      if (knownIds.has(entry.id)) {
        matched = true;
        break;
      }
      collected.push(entry);
    }
    if (matched || !page.hasMore || page.entries.length === 0) break;
    offset += page.entries.length;
  }

  summary.queries += 1;

  // 一路翻到上限都没撞见已有条目：说明列表内容被整体换掉了（例如清空缓存后重建），
  // 这时候「并入」只会把过期条目留在屏幕上，退回整体重拉。
  if (!matched) {
    summary.reloads += 1;
    void queryClient.invalidateQueries({ queryKey: query.queryKey });
    markSynced(query, stamp);
    return true;
  }

  if (collected.length === 0) {
    markSynced(query, stamp);
    return true;
  }

  queryClient.setQueryData<InfiniteData<EntryListResponse>>(
    query.queryKey,
    (old) => {
      if (!old || old.pages.length === 0) return old;
      const first = old.pages[0];
      if (!first) return old;
      const existing = new Set<string>();
      for (const page of old.pages) {
        for (const entry of page.entries) existing.add(entry.id);
      }
      const fresh = collected.filter((entry) => !existing.has(entry.id));
      if (fresh.length === 0) return old;
      summary.added += fresh.length;
      return {
        pages: [
          { ...first, entries: [...fresh, ...first.entries] },
          ...old.pages.slice(1),
        ],
        pageParams: old.pageParams,
      };
    },
  );
  markSynced(query, stamp);
  return true;
}

/**
 * 对缓存里所有「当前挂着的条目列表查询」做一次头部同步。
 * 返回统计，便于 DEV 日志与测试断言。
 */
export async function syncEntriesHeads(
  queryClient: QueryClient,
  stamp: number = lastRefreshStamp || Date.now(),
): Promise<HeadSyncSummary> {
  const summary: HeadSyncSummary = { queries: 0, added: 0, reloads: 0 };

  // 只同步当前挂着的列表（切走的视图由 syncEntriesHeadOnActivate 在切回来时补）
  const queries = queryClient
    .getQueryCache()
    .findAll({ queryKey: ["entries"] })
    .filter((query) => query.isActive() && query.getObserversCount() > 0);

  for (const query of queries) {
    if (isSyncedAt(query, stamp)) continue;
    if (syncInFlightByHash.has(query.queryHash)) continue;
    const params = query.queryKey[1] as EntryListParams | undefined;
    const contentTypeHint =
      params && typeof params === "object"
        ? isArticleQuery(queryClient, params)
          ? "article"
          : undefined
        : undefined;
    syncInFlightByHash.add(query.queryHash);
    try {
      await syncOneQuery(
        queryClient,
        query,
        summary,
        stamp,
        contentTypeHint,
      );
    } finally {
      syncInFlightByHash.delete(query.queryHash);
    }
  }

  return summary;
}

/**
 * 视图挂载/切回时补一次头部同步。
 *
 * 只处理「上次刷新完成之后还没同步过」的当前列表：`dataUpdatedAt < lastRefreshStamp`
 * 说明这份缓存是刷新前的旧数据；已经由刷新链路并入过、或自己重拉过的查询
 * （`dataUpdatedAt >= stamp`）直接跳过，不额外发请求。
 *
 * 失败不抛给视图：下一次刷新/激活会再试，显示旧列表好过卡住。
 */
export async function syncEntriesHeadOnActivate(
  queryClient: QueryClient,
  contentType?: string,
): Promise<HeadSyncSummary> {
  const summary: HeadSyncSummary = { queries: 0, added: 0, reloads: 0 };
  const stamp = lastRefreshStamp;
  if (stamp === 0) return summary;

  const queries = queryClient
    .getQueryCache()
    .findAll({ queryKey: ["entries"] })
    .filter((query) => query.isActive() && query.getObserversCount() > 0)
    .filter((query) => {
      const params = query.queryKey[1] as EntryListParams | undefined;
      if (!params || typeof params !== "object") return false;
      if (!isInfiniteEntriesData(query.state.data)) return false;
      if (query.state.dataUpdatedAt >= stamp) return false;
      return !isSyncedAt(query, stamp);
    });

  for (const query of queries) {
    if (syncInFlightByHash.has(query.queryHash)) continue;
    syncInFlightByHash.add(query.queryHash);
    try {
      await syncOneQuery(
        queryClient,
        query,
        summary,
        stamp,
        contentType,
      );
    } catch {
      // 激活补齐是「锦上添花」，失败就保持现状（视图自己的 refetch 仍会跑）
    } finally {
      syncInFlightByHash.delete(query.queryHash);
    }
  }

  return summary;
}

let inFlight: Promise<HeadSyncSummary> | null = null;
let rerunRequested = false;

/**
 * 供刷新回调调用的入口：同一时刻只跑一次，跑的过程中又被叫到就排队补一次
 * （一轮刷新里每刷完一个源都会并一次，2 秒轮询天然节流）。
 */
export function requestEntriesHeadSync(
  queryClient: QueryClient,
): Promise<HeadSyncSummary> {
  if (inFlight) {
    rerunRequested = true;
    return inFlight;
  }

  const run = async (): Promise<HeadSyncSummary> => {
    let summary: HeadSyncSummary;
    do {
      rerunRequested = false;
      // 每跑一遍都算「一次刷新完成」：激活同步按这个戳判断缓存新旧
      lastRefreshStamp = Date.now();
      summary = await syncEntriesHeads(queryClient, lastRefreshStamp);
    } while (rerunRequested);
    return summary;
  };

  inFlight = run().finally(() => {
    inFlight = null;
  });
  return inFlight;
}
