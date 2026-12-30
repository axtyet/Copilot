/**
 * 离线写队列（issue #25）：断网时已读 / 星标操作先落 IndexedDB，联网后按入队时间回放。
 *
 * 语义：
 * - 同一「条目 + 操作类型」后写覆盖前写（离线先标星再取消，队列里只留最后一笔）；
 * - 回放按入队时间升序；成功删除；4xx 视为终态错误，丢弃并 console.warn；
 *   网络失败 / 5xx 停住本轮，其余操作留待下次（online 事件 / 启动 / 进入设置页再触发）；
 * - 队列与离线内容缓存分开：清空缓存不进队列，登出才清队列；
 * - 浏览器专属：无 IndexedDB / 无 window 时降级 no-op；存储适配器可注入，便于 jsdom 单测。
 */

import { createStore, del, get, keys, set } from "idb-keyval";

const IDB_DB_NAME = "krss-offline-queue";
const IDB_STORE_NAME = "ops";

/** 队列事件名：条目数变化时派发，store / 设置页订阅后刷新「N 条待同步」。 */
export const OFFLINE_QUEUE_EVENT = "krss:offline-queue-changed";

export type OfflineOpKind = "read" | "starred";

export interface QueuedOp {
  kind: OfflineOpKind;
  entryId: string;
  value: boolean;
  enqueuedAt: number;
}

/** 存储适配器：默认走 idb-keyval；测试可注入内存实现。 */
export interface QueueStoreAdapter {
  get<T>(key: string): Promise<T | undefined>;
  set<T>(key: string, value: T): Promise<void>;
  del(key: string): Promise<void>;
  keys(): Promise<string[]>;
}

const idbAdapter: QueueStoreAdapter = (() => {
  if (typeof indexedDB === "undefined") {
    // 无 IndexedDB（jsdom / 测试）环境：空适配器，读空写删都 no-op。
    return {
      get: async () => undefined,
      set: async () => undefined,
      del: async () => undefined,
      keys: async () => [],
    };
  }
  const store = createStore(IDB_DB_NAME, IDB_STORE_NAME);
  return {
    get: <T>(key: string) => get<T>(key, store),
    set: <T>(key: string, value: T) => set(key, value, store),
    del: (key: string) => del(key, store),
    keys: () => keys(store),
  };
})();

/** 可注入的依赖（测试用）。 */
export interface QueueDeps {
  store?: QueueStoreAdapter;
  now?: () => number;
}

function storeOf(deps?: QueueDeps): QueueStoreAdapter {
  return deps?.store ?? idbAdapter;
}

function nowOf(deps?: QueueDeps): number {
  return deps?.now?.() ?? Date.now();
}

/** 操作键：`read:<id>` / `starred:<id>`，与计划一致。 */
export function queueKey(kind: OfflineOpKind, entryId: string): string {
  return `${kind}:${entryId}`;
}

function isBrowser(): boolean {
  return typeof window !== "undefined";
}

let runningFlush = false;

type QueueListener = (count: number) => void;
const listeners = new Set<QueueListener>();

/** 派发队列变化事件（DOM 事件 + 直接订阅两套，store 用直接订阅）。 */
async function notifyChanged(count: number): Promise<void> {
  listeners.forEach((listener) => listener(count));
  if (typeof window !== "undefined" && typeof CustomEvent !== "undefined") {
    window.dispatchEvent(new CustomEvent(OFFLINE_QUEUE_EVENT, { detail: count }));
  }
}

/** 订阅队列条目数变化，返回取消订阅函数。 */
export function subscribeOfflineQueue(listener: QueueListener): () => void {
  listeners.add(listener);
  return () => listeners.delete(listener);
}

/**
 * 入队一笔操作。同键后写覆盖前写；返回落库后的完整操作记录。
 */
export async function enqueueOp(
  kind: OfflineOpKind,
  entryId: string,
  value: boolean,
  deps?: QueueDeps,
): Promise<QueuedOp> {
  const op: QueuedOp = { kind, entryId, value, enqueuedAt: nowOf(deps) };
  if (isBrowser()) {
    await storeOf(deps).set(queueKey(kind, entryId), op);
  }
  const count = await countQueuedOps(deps);
  await notifyChanged(count);
  return op;
}

/** 列出全部待同步操作，按入队时间升序。 */
export async function getQueuedOps(deps?: QueueDeps): Promise<QueuedOp[]> {
  if (!isBrowser()) return [];
  const adapter = storeOf(deps);
  const allKeys = await adapter.keys();
  const ops: QueuedOp[] = [];
  for (const key of allKeys) {
    const op = await adapter.get<QueuedOp>(key);
    if (op && typeof op.entryId === "string") ops.push(op);
  }
  ops.sort((a, b) => a.enqueuedAt - b.enqueuedAt);
  return ops;
}

/** 待同步条目数。 */
export async function countQueuedOps(deps?: QueueDeps): Promise<number> {
  if (!isBrowser()) return 0;
  return (await storeOf(deps).keys()).length;
}

/** 判断错误是否属于「终态 4xx」：这类操作后端不会接受，留着只会重复失败，丢弃。
 *  不直接依赖 ApiError（避免与 api/index.ts 循环引用）：按 status 形状判别。 */
function isTerminalClientError(error: unknown): boolean {
  if (typeof error !== "object" || error === null) return false;
  const status = (error as { status?: unknown }).status;
  return typeof status === "number" && status >= 400 && status < 500;
}

/**
 * 回放队列。
 *
 * @param send 真正执行写操作的函数（api 层注入，绕过队列包装直连 request）；
 *             抛错即视为本轮失败。
 * @returns 本轮成功回放的条数。
 *
 * 网络失败 / 5xx：停住本轮，剩余操作保留；4xx：删除该笔并告警。
 * 并发重入直接跳过（上一轮还在跑）。
 */
export async function flushOfflineQueue(
  send: (op: QueuedOp) => Promise<void>,
  deps?: QueueDeps,
): Promise<number> {
  if (runningFlush || !isBrowser()) return 0;
  runningFlush = true;
  const adapter = storeOf(deps);
  let sent = 0;
  try {
    const ops = await getQueuedOps(deps);
    for (const op of ops) {
      try {
        await send(op);
        await adapter.del(queueKey(op.kind, op.entryId));
        sent += 1;
      } catch (error) {
        if (isTerminalClientError(error)) {
          await adapter.del(queueKey(op.kind, op.entryId));
          console.warn("[offline-queue] 丢弃终态错误的离线操作", op, error);
          continue;
        }
        // 网络失败 / 5xx：本轮到此为止，其余留待下次。
        console.warn("[offline-queue] 回放中断，剩余操作保留", op, error);
        break;
      }
    }
  } finally {
    runningFlush = false;
    const remaining = await countQueuedOps(deps);
    await notifyChanged(remaining);
  }
  return sent;
}

/** 清空整个队列（登出 / 跨账号清理时调用）。 */
export async function clearOfflineQueue(deps?: QueueDeps): Promise<void> {
  if (!isBrowser()) return;
  const adapter = storeOf(deps);
  const allKeys = await adapter.keys();
  await Promise.all(allKeys.map((key) => adapter.del(key)));
  await notifyChanged(0);
}
