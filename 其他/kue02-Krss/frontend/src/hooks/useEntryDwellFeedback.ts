import { useEffect } from "react";
import { recordEntryDwell } from "@/api";

const DWELL_IDLE_LIMIT_MS = 30_000;
const DWELL_MIN_REPORT_MS = 3_000;
const DWELL_FLUSH_STEP_MS = 30_000;

/**
 * 详情停留时长埋点（迁移 95）：
 * - 只在页面可见 + 最近 30 秒内有过键鼠/触摸/滚动操作时累计；
 * - 页面隐藏、切条目或卸载时把已累计的时长上报；累计满 30 秒也分段上报；
 * - 不足 3 秒不上报；失败静默，不打断阅读。
 */
export function useEntryDwellFeedback(entryId: string | null) {
  useEffect(() => {
    if (!entryId) return;
    let accumulated = 0;
    let lastTick = Date.now();
    let lastActivity = Date.now();

    const accumulate = () => {
      const now = Date.now();
      const active =
        typeof document === "undefined" ||
        document.visibilityState === "visible";
      if (active && now - lastActivity <= DWELL_IDLE_LIMIT_MS) {
        accumulated += Math.max(0, now - lastTick);
      }
      lastTick = now;
    };

    const flush = () => {
      const ms = Math.floor(accumulated);
      accumulated = 0;
      if (ms < DWELL_MIN_REPORT_MS) return;
      void recordEntryDwell(entryId, ms).catch(() => {
        // 失败静默。
      });
    };

    const onActivity = () => {
      lastActivity = Date.now();
    };
    const onTick = () => {
      accumulate();
      if (accumulated >= DWELL_FLUSH_STEP_MS) flush();
    };
    const onVisibilityChange = () => {
      accumulate();
      if (document.visibilityState === "hidden") {
        flush();
      } else {
        lastActivity = Date.now();
      }
    };
    const onPageHide = () => {
      accumulate();
      flush();
    };

    const events: Array<keyof WindowEventMap> = [
      "pointerdown",
      "pointermove",
      "keydown",
      "wheel",
      "touchstart",
      "scroll",
    ];
    events.forEach((name) =>
      window.addEventListener(name, onActivity, { passive: true, capture: true }),
    );
    document.addEventListener("visibilitychange", onVisibilityChange);
    window.addEventListener("pagehide", onPageHide);
    const timer = window.setInterval(onTick, 1000);

    return () => {
      window.clearInterval(timer);
      events.forEach((name) =>
        window.removeEventListener(name, onActivity, { capture: true }),
      );
      document.removeEventListener("visibilitychange", onVisibilityChange);
      window.removeEventListener("pagehide", onPageHide);
      accumulate();
      flush();
    };
  }, [entryId]);
}
