import {
  fetchEntryBriefsBatch,
  regenerateEntryBrief,
  warmEntryBriefs,
} from "@/api";
import { queryClient } from "@/lib/queryClient";
import { prepareEntryBriefTranslation } from "@/services/entry-brief-translation";
import { useEntryBriefStore } from "@/stores/entry-brief-store";
import type { Entry, Feed } from "@/types/api";
import type { AISettings } from "@/types/settings";

/**
 * 条目页「一句话摘要」的客户端调度（模块级单例，列表只挂一份）。
 *
 * 流程（与设计稿 design-条目一句话摘要-v1.md 对齐）：
 * 1. 卡片进视口 → `requestEntryBrief` 入队（去重，本次会话看过的不再重复发）；
 * 2. 有在飞槽位时 `pump`：先**只读** batch 查缓存 —— 命中直接显示、不经过骨架；
 *    未命中才调 `warm`（202 立即返回，后端后台生成），并把该条标成 pending（卡片显示一行骨架）；
 * 3. 每 1.2s 批量轮询 batch 回收，就绪 / 失败即出队；超过 60s 仍未出结果静默收起；
 * 4. 全程静默：失败不弹 toast，下次刷新页面再重试；右键「重写」单独走 regenerate。
 *
 * 不占长连接（同源 HTTP/1.1 只有 6 条并发，列表里绝不开 SSE），全部走普通 POST。
 */

const WARM_BATCH_SIZE = 50;
const POLL_INTERVAL_MS = 1200;
const RESULT_TIMEOUT_MS = 60_000;
const QUEUE_DEBOUNCE_MS = 120;
/** 同时在飞（后端正在生成）的条目上限；一屏通常 3~6 条，再多就让后面的排队。 */
export const MAX_BRIEF_IN_FLIGHT = 6;

let enabled = false;
let language = "";
/** 本页会话里已经查过 / 发过的条目（key = `${language}|${entryId}`） */
let requested = new Set<string>();
let queue: string[] = [];
const inFlight = new Set<string>();
const startedAt = new Map<string, number>();
let flushTimer: ReturnType<typeof setTimeout> | null = null;
let pollTimer: ReturnType<typeof setTimeout> | null = null;
let pumping = false;
/** 换列表 / 切语言时自增，旧的异步回调据此自我作废 */
let generation = 0;

function keyOf(entryId: string): string {
  return `${language}|${entryId}`;
}

function stopTimers(): void {
  if (flushTimer !== null) {
    clearTimeout(flushTimer);
    flushTimer = null;
  }
  if (pollTimer !== null) {
    clearTimeout(pollTimer);
    pollTimer = null;
  }
}

function resetQueueState(): void {
  generation += 1;
  queue = [];
  const pendingIds = Array.from(inFlight);
  inFlight.clear();
  startedAt.clear();
  requested = new Set();
  stopTimers();
  pumping = false;
  if (pendingIds.length > 0) {
    useEntryBriefStore.getState().clearPending(pendingIds);
  }
}

/**
 * 列表钩子按「当前是否启用 + 目标语言」配置调度器。
 * 切语言会清掉前端缓存与本次会话的去重账本；关闭时停掉排队与轮询。
 */
export function configureEntryBriefClient(next: {
  enabled: boolean;
  language: string;
}): void {
  const languageChanged = next.language !== language;
  const enabledChanged = next.enabled !== enabled;
  enabled = next.enabled;
  language = next.language;

  useEntryBriefStore.getState().setFeatureEnabled(enabled);

  if (languageChanged) {
    useEntryBriefStore.getState().resetForLanguage(language);
  }
  if (languageChanged || !enabled || enabledChanged) {
    resetQueueState();
  }
}

/** 换列表 / 换视图 / 卸载：停掉排队与轮询（后端已生成的结果仍在服务端缓存里）。 */
export function resetEntryBriefClient(): void {
  resetQueueState();
}

/** 卡片进入视口时调用：入队，等 debounce 后统一处理。 */
export function requestEntryBrief(entryId: string): void {
  if (!enabled || !entryId) return;
  const store = useEntryBriefStore.getState();
  if (!store.featureEnabled) return;
  const item = store.items[entryId];
  if (item && (item.status === "ready" || item.status === "failed")) return;
  if (store.pending[entryId]) return;
  const key = keyOf(entryId);
  if (requested.has(key)) return;
  requested.add(key);
  queue.push(entryId);
  scheduleFlush();
}

function scheduleFlush(): void {
  if (flushTimer !== null) return;
  flushTimer = setTimeout(() => {
    flushTimer = null;
    void pump();
  }, QUEUE_DEBOUNCE_MS);
}

function ensurePolling(): void {
  if (pollTimer !== null || inFlight.size === 0) return;
  pollTimer = setTimeout(() => {
    pollTimer = null;
    void poll();
  }, POLL_INTERVAL_MS);
}

async function pump(): Promise<void> {
  if (!enabled || pumping) return;
  pumping = true;
  const gen = generation;
  try {
    while (enabled && gen === generation) {
      // 队列里可能已从别的路径就绪（例如刚重写过 / 缓存被轮询写回）
      queue = queue.filter((id) => {
        const item = useEntryBriefStore.getState().items[id];
        return !(item && item.status === "ready");
      });
      const slots = MAX_BRIEF_IN_FLIGHT - inFlight.size;
      if (queue.length === 0 || slots <= 0) break;

      const batch = queue.splice(0, Math.min(queue.length, slots, WARM_BATCH_SIZE));
      if (batch.length === 0) break;

      // 1) 先只读查缓存：命中直接显示，不闪骨架
      let cached: Record<string, { brief?: string; status: string }> = {};
      let respLanguage = language;
      try {
        const resp = await fetchEntryBriefsBatch(batch);
        respLanguage = resp.language || language;
        cached = resp.briefs ?? {};
      } catch {
        // 读缓存失败：把这几条放回可重试状态（下次进视口再查），本轮不弹错
        for (const id of batch) requested.delete(keyOf(id));
        continue;
      }
      if (gen !== generation || !enabled) break;

      useEntryBriefStore.getState().applyBatch(respLanguage, cached);

      // 2) 未命中（且未判定失败）的才真正发起生成
      const state = useEntryBriefStore.getState();
      const missing = batch.filter((id) => {
        const item = state.items[id];
        return !(item && (item.status === "ready" || item.status === "failed"));
      });
      if (missing.length === 0) continue;

      const now = Date.now();
      for (const id of missing) {
        inFlight.add(id);
        startedAt.set(id, now);
      }
      state.markPending(missing);
      try {
        await warmEntryBriefs(missing);
      } catch {
        for (const id of missing) {
          inFlight.delete(id);
          startedAt.delete(id);
          requested.delete(keyOf(id));
        }
        useEntryBriefStore.getState().clearPending(missing);
        continue;
      }
      if (gen !== generation) break;
      ensurePolling();
    }
  } finally {
    if (gen === generation) pumping = false;
  }
}

async function poll(): Promise<void> {
  const gen = generation;
  if (inFlight.size === 0) return;

  const now = Date.now();
  const active = Array.from(inFlight);
  const timedOut = active.filter(
    (id) => now - (startedAt.get(id) ?? now) > RESULT_TIMEOUT_MS,
  );
  if (timedOut.length > 0) {
    for (const id of timedOut) {
      inFlight.delete(id);
      startedAt.delete(id);
    }
    useEntryBriefStore.getState().clearPending(timedOut);
  }

  const waiting = active.filter((id) => inFlight.has(id));
  if (waiting.length > 0) {
    try {
      const resp = await fetchEntryBriefsBatch(waiting);
      if (gen !== generation) return;
      useEntryBriefStore.getState().applyBatch(resp.language || language, resp.briefs ?? {});
      const state = useEntryBriefStore.getState();
      const resolved = waiting.filter((id) => {
        const item = state.items[id];
        return item && (item.status === "ready" || item.status === "failed");
      });
      if (resolved.length > 0) {
        for (const id of resolved) {
          inFlight.delete(id);
          startedAt.delete(id);
        }
        state.clearPending(resolved);
      }
    } catch {
      // 单次轮询失败不处理，下一拍继续
    }
  }

  if (gen !== generation || !enabled) return;
  if (inFlight.size > 0) ensurePolling();
  if (queue.length > 0 && inFlight.size < MAX_BRIEF_IN_FLIGHT) {
    void pump();
  }
}

/**
 * 右键「重写一句话摘要」：先按「翻译 → 摘要」顺序把译文交代出去，再清服务端缓存重新生成。
 * 调用方（右键菜单）在失败时给 toast；成功后卡片会走 pending 骨架 → 新的一句话。
 * 翻译失败 / 超时不挡重写，后端等不到译文会按源内容回退。
 */
export async function regenerateEntryBriefForEntry(
  entry: Entry,
  options: {
    feed?: Feed;
    autoTranslate?: boolean;
    targetLanguage?: string;
  } = {},
): Promise<boolean> {
  if (!enabled || !entry.id) return false;
  const gen = generation;
  const settings = queryClient.getQueryData<AISettings>(["aiSettings"]);
  const autoTranslate = options.autoTranslate ?? settings?.autoTranslate ?? false;
  const targetLanguage =
    options.targetLanguage ?? settings?.summaryLanguage ?? language;
  const store = useEntryBriefStore.getState();
  // 先标 pending（卡片显示骨架），并把条目挂进 inFlight，换列表时能一并清掉。
  inFlight.add(entry.id);
  store.markPending([entry.id]);
  try {
    await prepareEntryBriefTranslation(entry, {
      feed: options.feed,
      autoTranslate,
      targetLanguage,
    });
    if (gen !== generation) return false;
    await regenerateEntryBrief(entry.id);
    if (gen !== generation) return false;
    requested.add(keyOf(entry.id));
    startedAt.set(entry.id, Date.now());
    ensurePolling();
    return true;
  } catch {
    inFlight.delete(entry.id);
    startedAt.delete(entry.id);
    useEntryBriefStore.getState().clearPending([entry.id]);
    return false;
  }
}