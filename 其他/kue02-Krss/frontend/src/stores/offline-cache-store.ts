import { create } from "zustand";
import { clearOfflineCache, getOfflineCacheStats, runOfflineCache, type OfflineCacheStats } from "@/lib/offline-cache";
import { OFFLINE_QUEUE_EVENT, subscribeOfflineQueue } from "@/lib/offline-queue";
import { flushPendingOfflineOps, getEntry, listEntries } from "@/api";

/** 生产环境预取依赖：接真实列表 / 详情接口（测试通过 deps 注入替身）。 */
const productionDeps = { fetchList: listEntries, fetchEntry: getEntry };

/**
 * 离线阅读（issue #25）界面状态：缓存统计、预取进度、清空动作。
 *
 * 写队列条目数变化时（离线操作入队 / 回放成功），通过队列事件订阅刷新统计里的 pending。
 */

interface OfflineCacheState {
  stats: OfflineCacheStats;
  isPrefetching: boolean;
  progress: { checked: number; total: number };
  refreshStats: () => Promise<void>;
  runPrefetch: () => Promise<void>;
  clearCache: () => Promise<void>;
  flushPending: () => Promise<void>;
}

let activePrefetch: AbortController | null = null;

const EMPTY_STATS: OfflineCacheStats = {
  entries: 0,
  bytes: 0,
  apiBytes: 0,
  imageBytes: 0,
  pending: 0,
};

export const useOfflineCacheStore = create<OfflineCacheState>((set, get) => ({
  stats: { ...EMPTY_STATS },
  isPrefetching: false,
  progress: { checked: 0, total: 0 },

  refreshStats: async () => {
    const stats = await getOfflineCacheStats();
    set({ stats });
  },

  runPrefetch: async () => {
    if (get().isPrefetching) return;
    const controller = new AbortController();
    activePrefetch = controller;
    set({ isPrefetching: true, progress: { checked: 0, total: 0 } });
    try {
      await runOfflineCache(
        {
          onProgress: (progress) => set({ progress }),
          signal: controller.signal,
        },
        productionDeps,
      );
    } finally {
      if (activePrefetch === controller) activePrefetch = null;
      set({ isPrefetching: false });
      await get().refreshStats();
    }
  },

  clearCache: async () => {
    // 取消正在跑的预取，避免清空后又写回半截缓存。
    activePrefetch?.abort();
    activePrefetch = null;
    await clearOfflineCache();
    await get().refreshStats();
  },

  flushPending: async () => {
    await flushPendingOfflineOps().catch(() => undefined);
    await get().refreshStats();
  },
}));

/**
 * 挂载队列变化订阅：待同步条数变化时刷新统计。返回取消订阅函数。
 * 在设置页 / App 启动引导里调用一次即可。
 */
export function attachOfflineCacheWatcher(): () => void {
  const unsubscribe = subscribeOfflineQueue(() => {
    void useOfflineCacheStore.getState().refreshStats();
  });
  const onEvent = (): void => {
    void useOfflineCacheStore.getState().refreshStats();
  };
  if (typeof window !== "undefined") {
    window.addEventListener(OFFLINE_QUEUE_EVENT, onEvent);
  }
  return () => {
    unsubscribe();
    if (typeof window !== "undefined") {
      window.removeEventListener(OFFLINE_QUEUE_EVENT, onEvent);
    }
  };
}
