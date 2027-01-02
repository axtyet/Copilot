import { useEffect, useMemo, useSyncExternalStore } from "react";
import { request } from "@/api";

/**
 * 条目卡片视觉装饰的前端批量管理器（宿主通用能力，契约 `entry.card.decorate`）。
 *
 * 宿主不解释「为什么」要装饰：判定全归插件（如内容保护插件把需要隐藏的订阅整卡模糊），
 * 前端只按条目 id 批量向 `GET /api/entries/card-decorations?ids=...` 取装饰状态并渲染。
 *
 * 状态机（每个条目一条）：
 * - `unknown`：装饰还没取回；卡片内容先占位（`opacity-0`），不闪现。
 * - `clear`：无装饰，正常显示；批量请求失败会先短重试，仍失败才把「从未取到过状态」的
 *   条目降级到 `clear`（避免内容永远不可见），已知为 `blur` 的条目保持模糊不泄露。
 * - `blur`：整卡模糊（当前唯一的装饰 kind）。
 *
 * 取数策略：组件按 entryId 订阅；同一 tick 内所有订阅 id 合并成一次请求，按 ≤200 分片；
 * 模块级缓存；`invalidateEntryCardDecorations()` 清缓存并重取当前仍在订阅的 id。
 *
 * 不用 react-query：挂点散在列表 / 网格 / 推荐 / 通知 / 搜索等角落，既有单测大多没包
 * QueryClientProvider；模块级小仓 + `useSyncExternalStore` 让挂点对宿主零要求。
 */

export type EntryCardDecorationState = "unknown" | "clear" | "blur";

/** 单批请求条数上限（与后端契约一致） */
const PAGE_SIZE = 200;
/** 同 tick 合并窗口：下一宏任务一起发，避免一屏上百张卡各打一次请求 */
const FLUSH_DELAY_MS = 0;
/** 装饰批量请求失败后的重试退避（两次重试后仍失败才做降级兜底） */
const FAILURE_RETRY_DELAYS_MS = [100, 300] as const;

interface CardDecorationsResponse {
  decorations?: Record<string, { kind?: string }>;
}

const stateByEntryId = new Map<string, EntryCardDecorationState>();
/** 当前仍挂载的 entryId 订阅计数（卡片自身与批量订阅可能同时订阅同一个 id） */
const subscriptionCounts = new Map<string, number>();
/** 等待下一批 flush 的 entryId */
const pending = new Set<string>();
/** 请求失败后等待退避重试的 entryId */
const retryIds = new Set<string>();
/** entryId → 已失败次数（成功取回后清零） */
const failureAttemptsByEntryId = new Map<string, number>();
const listeners = new Set<() => void>();
let flushTimer: ReturnType<typeof setTimeout> | null = null;
let retryTimer: ReturnType<typeof setTimeout> | null = null;
let inflight = 0;
/** 状态版本号：每次装饰状态变化（批量返回 / invalidate）自增，供批量订阅 hook 触发重算 */
let revision = 0;

function emit(): void {
  revision += 1;
  for (const listener of listeners) listener();
}

function subscribe(listener: () => void): () => void {
  listeners.add(listener);
  return () => {
    listeners.delete(listener);
  };
}

/** 同步查询：某个条目当前的装饰状态（滚动自动已读等非 React 场景用）。 */
export function getEntryCardDecorationState(
  entryId: string | undefined,
): EntryCardDecorationState {
  if (!entryId) return "clear";
  return stateByEntryId.get(entryId) ?? "unknown";
}

function markPending(entryId: string): void {
  if (stateByEntryId.get(entryId) === "blur") return;
  pending.add(entryId);
  scheduleFlush();
}

function scheduleFlush(): void {
  if (flushTimer !== null || inflight > 0) return;
  flushTimer = setTimeout(() => {
    flushTimer = null;
    void flush();
  }, FLUSH_DELAY_MS);
}

function scheduleRetry(delayMs: number): void {
  if (retryTimer !== null) return;
  retryTimer = setTimeout(() => {
    retryTimer = null;
    for (const id of retryIds) pending.add(id);
    retryIds.clear();
    scheduleFlush();
  }, delayMs);
}

function chunk<T>(items: T[], size: number): T[][] {
  const chunks: T[][] = [];
  for (let i = 0; i < items.length; i += size) {
    chunks.push(items.slice(i, i + size));
  }
  return chunks;
}

async function fetchChunk(ids: string[]): Promise<Map<string, EntryCardDecorationState>> {
  const query = new URLSearchParams({ ids: ids.join(",") });
  const data = await request<CardDecorationsResponse>(
    `/api/entries/card-decorations?${query.toString()}`,
  );
  const decorations = data?.decorations ?? {};
  const next = new Map<string, EntryCardDecorationState>();
  for (const id of ids) {
    const entry = decorations[id];
    next.set(id, entry?.kind === "blur" ? "blur" : "clear");
  }
  return next;
}

async function flush(): Promise<void> {
  if (pending.size === 0 || inflight > 0) return;
  const ids = Array.from(pending);
  pending.clear();
  inflight += 1;
  try {
    const chunks = chunk(ids, PAGE_SIZE);
  await Promise.all(
      chunks.map(async (part) => {
        try {
          const next = await fetchChunk(part);
          for (const [id, state] of next) {
            failureAttemptsByEntryId.delete(id);
            stateByEntryId.set(id, state);
          }
        } catch {
          // 失败处理：先按退避重试；仍未成功时，只把从未取到过状态的条目降级为
          // 「无装饰」（避免内容永远不可见），已知为 blur 的条目继续模糊，避免保护失效泄漏。
          let retryDelay = 0;
          let needsRetry = false;
          for (const id of part) {
            const attempts = (failureAttemptsByEntryId.get(id) ?? 0) + 1;
            if (attempts <= FAILURE_RETRY_DELAYS_MS.length) {
              failureAttemptsByEntryId.set(id, attempts);
              retryIds.add(id);
              retryDelay = Math.max(retryDelay, FAILURE_RETRY_DELAYS_MS[attempts - 1] ?? 0);
              needsRetry = true;
            } else {
              failureAttemptsByEntryId.delete(id);
              if (!stateByEntryId.has(id)) stateByEntryId.set(id, "clear");
            }
          }
          if (needsRetry) scheduleRetry(retryDelay);
        }
      }),
    );
    emit();
  } finally {
    inflight -= 1;
    // flush 期间又有新订阅进来：再排一轮
    if (pending.size > 0) scheduleFlush();
  }
}

/** 订阅一个条目（引用计数）；返回取消订阅函数。 */
function subscribeEntry(entryId: string): () => void {
  subscriptionCounts.set(entryId, (subscriptionCounts.get(entryId) ?? 0) + 1);
  markPending(entryId);
  let released = false;
  return () => {
    if (released) return;
    released = true;
    const next = (subscriptionCounts.get(entryId) ?? 1) - 1;
    if (next <= 0) subscriptionCounts.delete(entryId);
    else subscriptionCounts.set(entryId, next);
  };
}

/**
 * 清掉卡片装饰缓存并重取当前仍在订阅的条目。
 * 插件动作回 `refresh:["decorations"]`、插件启停 / 卸载后调用 —— 标记 / 开关一变，
 * 列表模糊状态要立刻跟上，不能等下一次自然重拉。
 */
export function invalidateEntryCardDecorations(): void {
  // 保留当前仍订阅且已判定为 blur 的状态：刷新请求失败时不至于把受保护内容露出来；
  // 其余（clear/unknown）回到 unknown 占位，等新结果回来再显示，避免标记后短暂露出。
  const retainedBlur: string[] = [];
  for (const entryId of subscriptionCounts.keys()) {
    if (stateByEntryId.get(entryId) === "blur") retainedBlur.push(entryId);
  }
  stateByEntryId.clear();
  for (const entryId of retainedBlur) stateByEntryId.set(entryId, "blur");
  pending.clear();
  retryIds.clear();
  failureAttemptsByEntryId.clear();
  if (retryTimer !== null) {
    clearTimeout(retryTimer);
    retryTimer = null;
  }
  for (const entryId of subscriptionCounts.keys()) pending.add(entryId);
  emit();
  scheduleFlush();
}

/** 测试用：把仓清回「还没拉过」的初始状态。 */
export function resetEntryCardDecorations(): void {
  stateByEntryId.clear();
  subscriptionCounts.clear();
  pending.clear();
  retryIds.clear();
  failureAttemptsByEntryId.clear();
  listeners.clear();
  if (flushTimer !== null) {
    clearTimeout(flushTimer);
    flushTimer = null;
  }
  if (retryTimer !== null) {
    clearTimeout(retryTimer);
    retryTimer = null;
  }
  inflight = 0;
  revision = 0;
}

/** React 订阅：某个条目当前的装饰状态。entryId 缺省（如订阅预览）视为无装饰。 */
export function useEntryCardDecoration(
  entryId: string | undefined,
): EntryCardDecorationState {
  useEffect(() => {
    if (!entryId) return;
    return subscribeEntry(entryId);
  }, [entryId]);
  return useSyncExternalStore(
    subscribe,
    () => getEntryCardDecorationState(entryId),
    () => getEntryCardDecorationState(entryId),
  );
}


/**
 * 批量订阅多个条目的装饰状态，返回「entryId → 当前状态」映射。
 *
 * 适用于需要按装饰状态整批过滤/占位的列表（如图片视图的 hover 大图档：不做模糊，
 * 只渲染 `clear` 条目，其余整条剔除，避免 R18 原图与标题提前露出）。
 * 同一 id 已被卡片自身订阅时采用引用计数，不会互相取消；状态变化时返回新的 Map 触发重算。
 */
export function useEntryCardDecorations(
  entryIds: readonly string[],
): ReadonlyMap<string, EntryCardDecorationState> {
  const idsKey = entryIds.join("\u001f");

  useEffect(() => {
    if (!idsKey) return;
    const ids = idsKey.split("\u001f").filter(Boolean);
    const unsubscribers = ids.map((id) => subscribeEntry(id));
    return () => {
      for (const unsubscribe of unsubscribers) unsubscribe();
    };
  }, [idsKey]);

  const currentRevision = useSyncExternalStore(
    subscribe,
    () => revision,
    () => revision,
  );

  return useMemo(() => {
    const map = new Map<string, EntryCardDecorationState>();
    if (!idsKey) return map;
    for (const id of idsKey.split("\u001f")) {
      if (id) map.set(id, getEntryCardDecorationState(id));
    }
    return map;
  }, [idsKey, currentRevision]);
}
