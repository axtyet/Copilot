import { useEffect, type RefObject } from "react";
import { recordRecommendationImpressions } from "@/api";

/** 同一会话内已经上报过的条目（切走再切回不重复累加曝光，避免误触发展示衰减）。 */
const reportedEntryIds = new Set<string>();

/** 仅测试用：重置会话内曝光去重集合。 */
export function resetRecommendationImpressionsForTest() {
  reportedEntryIds.clear();
}

/**
 * 推荐列表曝光上报：IntersectionObserver 观察渲染出的条目卡片（[data-entry-id]），
 * 至少露出一半时进入待上报队列，400ms 合并成一批（≤200 条）上报一屏。
 * 失败时把 id 移出去重集合，下次露出可重试；未启用 / 不支持 IO 时完全静默。
 */
export function useRecommendationImpressions(
  rootRef: RefObject<HTMLElement | null>,
  enabled: boolean,
) {
  useEffect(() => {
    if (!enabled) return;
    const root = rootRef.current;
    if (!root || typeof IntersectionObserver === "undefined") return;

    const pending = new Set<string>();
    let flushTimer: number | null = null;
    let retryTimer: number | null = null;
    let retryCount = 0;
    let disposed = false;
    const observed = new WeakSet<Element>();

    const flush = () => {
      flushTimer = null;
      if (pending.size === 0 || disposed) return;
      const batch = Array.from(pending).slice(0, 200);
      batch.forEach((id) => pending.delete(id));
      batch.forEach((id) => reportedEntryIds.add(id));
      void recordRecommendationImpressions(batch)
        .then(() => {
          retryCount = 0;
        })
        .catch(() => {
          batch.forEach((id) => reportedEntryIds.delete(id));
          // 失败后线性退避重试，最多 2 次；timer 受组件生命周期管理，卸载或持续失败不会无限轮询（复核 P1-新）。
          if (disposed || retryCount >= 2 || retryTimer !== null) return;
          retryCount += 1;
          retryTimer = window.setTimeout(() => {
            retryTimer = null;
            if (disposed) return;
            batch.forEach((id) => {
              if (!reportedEntryIds.has(id)) pending.add(id);
            });
            if (pending.size > 0) scheduleFlush();
          }, 2000 * retryCount);
        })
        .finally(() => {
          if (!disposed && pending.size > 0) scheduleFlush();
        });
    };

    const scheduleFlush = () => {
      if (flushTimer !== null) return;
      flushTimer = window.setTimeout(flush, 400);
    };

    const observer = new IntersectionObserver(
      (entries) => {
        let added = false;
        for (const item of entries) {
          if (!item.isIntersecting) continue;
          const id = (item.target as HTMLElement).dataset.entryId;
          if (!id || reportedEntryIds.has(id) || pending.has(id)) continue;
          pending.add(id);
          added = true;
        }
        if (added) scheduleFlush();
      },
      { threshold: 0.5 },
    );

    const scan = () => {
      root.querySelectorAll<HTMLElement>("[data-entry-id]").forEach((node) => {
        if (observed.has(node)) return;
        observed.add(node);
        observer.observe(node);
      });
    };

    scan();
    const mutationObserver = new MutationObserver(scan);
    mutationObserver.observe(root, { childList: true, subtree: true });

    return () => {
      disposed = true;
      if (flushTimer !== null) window.clearTimeout(flushTimer);
      if (retryTimer !== null) window.clearTimeout(retryTimer);
      observer.disconnect();
      mutationObserver.disconnect();
    };
  }, [enabled, rootRef]);
}
