import { beforeEach, describe, expect, it, vi } from "vitest";
import {
  clearOfflineQueue,
  countQueuedOps,
  enqueueOp,
  flushOfflineQueue,
  getQueuedOps,
  queueKey,
  subscribeOfflineQueue,
  type OfflineOpKind,
  type QueueStoreAdapter,
} from "./offline-queue";

/** 内存版存储适配器：测试不碰真实 IndexedDB。 */
function memoryAdapter(): QueueStoreAdapter {
  const map = new Map<string, unknown>();
  return {
    get: async <T>(key: string) =>
      map.has(key) ? (map.get(key) as T) : undefined,
    set: async <T>(key: string, value: T) => {
      map.set(key, value);
    },
    del: async (key: string) => {
      map.delete(key);
    },
    keys: async () => [...map.keys()],
  };
}

function makeDeps() {
  const store = memoryAdapter();
  let tick = 0;
  const deps = {
    store,
    now: () => 1_000 + tick++,
  };
  return deps;
}

beforeEach(() => {
  vi.restoreAllMocks();
});

describe("offline-queue 入队与覆盖", () => {
  it("同一条目同一操作后写覆盖前写（计数不叠加）", async () => {
    const deps = makeDeps();
    await enqueueOp("read", "1", false, deps);
    await enqueueOp("read", "1", true, deps);
    const ops = await getQueuedOps(deps);
    expect(ops).toHaveLength(1);
    expect(ops[0]!.value).toBe(true);
    expect(await countQueuedOps(deps)).toBe(1);
  });

  it("同一条目不同操作类型分别成键（read / starred 互不覆盖）", async () => {
    const deps = makeDeps();
    await enqueueOp("read", "1", true, deps);
    await enqueueOp("starred", "1", true, deps);
    expect(await countQueuedOps(deps)).toBe(2);
    const keys = Object.keys({
      [queueKey("read", "1")]: 1,
      [queueKey("starred", "1")]: 1,
    });
    expect(keys).toContain("read:1");
    expect(keys).toContain("starred:1");
  });

  it("列出操作按入队时间升序", async () => {
    const deps = makeDeps();
    await enqueueOp("starred", "3", true, deps);
    await enqueueOp("read", "1", false, deps);
    await enqueueOp("read", "2", true, deps);
    const ops = await getQueuedOps(deps);
    expect(ops.map((op) => op.entryId)).toEqual(["3", "1", "2"]);
  });

  it("入队 / 清空派发订阅通知", async () => {
    const deps = makeDeps();
    const listener = vi.fn();
    const unsubscribe = subscribeOfflineQueue(listener);
    await enqueueOp("read", "1", true, deps);
    expect(listener).toHaveBeenLastCalledWith(1);
    await clearOfflineQueue(deps);
    expect(listener).toHaveBeenLastCalledWith(0);
    unsubscribe();
  });
});

describe("offline-queue 回放", () => {
  it("成功回放后删除对应操作，返回成功条数", async () => {
    const deps = makeDeps();
    await enqueueOp("read", "1", true, deps);
    await enqueueOp("starred", "2", false, deps);
    const send = vi.fn(async () => undefined);
    const sent = await flushOfflineQueue(send, deps);
    expect(sent).toBe(2);
    expect(send).toHaveBeenCalledTimes(2);
    expect(await countQueuedOps(deps)).toBe(0);
  });

  it("4xx 终态错误：丢弃该笔并告警，不阻断后续", async () => {
    const deps = makeDeps();
    await enqueueOp("read", "1", true, deps);
    await enqueueOp("read", "2", true, deps);
    const warn = vi.spyOn(console, "warn").mockImplementation(() => undefined);
    const send = vi.fn(async (op: { entryId: string }) => {
      if (op.entryId === "1") {
        const err = new Error("bad request");
        (err as unknown as { status: number }).status = 404;
        throw err;
      }
    });
    const sent = await flushOfflineQueue(send, deps);
    expect(sent).toBe(1);
    expect(warn).toHaveBeenCalled();
    expect(await countQueuedOps(deps)).toBe(0);
  });

  it("网络失败 / 5xx：停住本轮，剩余操作保留待下次", async () => {
    const deps = makeDeps();
    await enqueueOp("read", "1", true, deps);
    await enqueueOp("read", "2", true, deps);
    const send = vi.fn(async (op: { entryId: string }) => {
      if (op.entryId === "1") {
        throw new TypeError("Failed to fetch");
      }
    });
    const sent = await flushOfflineQueue(send, deps);
    expect(sent).toBe(0);
    expect(send).toHaveBeenCalledTimes(1);
    expect(await countQueuedOps(deps)).toBe(2);

    // 下一轮网络恢复后继续回放剩余操作
    const sent2 = await flushOfflineQueue(async () => undefined, deps);
    expect(sent2).toBe(2);
    expect(await countQueuedOps(deps)).toBe(0);
  });

  it("5xx 同样保留重试（不丢弃）", async () => {
    const deps = makeDeps();
    await enqueueOp("starred", "9", true, deps);
    const send = vi.fn(async () => {
      const err = new Error("server");
      (err as unknown as { status: number }).status = 503;
      throw err;
    });
    await flushOfflineQueue(send, deps);
    expect(await countQueuedOps(deps)).toBe(1);
  });
});

describe("offline-queue 清空", () => {
  it("clearOfflineQueue 删除全部操作并通知 0", async () => {
    const deps = makeDeps();
    await enqueueOp("read", "1", true, deps);
    await enqueueOp("starred", "2", true, deps);
    await clearOfflineQueue(deps);
    expect(await countQueuedOps(deps)).toBe(0);
    expect(await getQueuedOps(deps)).toEqual([]);
  });

  it("操作键格式：read:<id> / starred:<id>", () => {
    const kinds: OfflineOpKind[] = ["read", "starred"];
    for (const kind of kinds) {
      expect(queueKey(kind, "42")).toBe(`${kind}:42`);
    }
  });
});
