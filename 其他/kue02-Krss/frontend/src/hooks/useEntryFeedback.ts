import { useEffect, type RefObject } from "react";
import { markEntryReadComplete, openEntry } from "@/api";
import { computeReadingProgress } from "@/lib/reading-progress";

/**
 * 阅读反馈埋点（打开 / 读完）。
 *
 * - 打开：详情挂载或条目 id 变化时上报一次，每会话每条只发一次，失败静默。
 * - 读完：正文滚动到 ≥90% 上报一次；播客进度 ≥90% 的路径在播放器 store 里调同一接口。
 *
 * 会话去重用模块级 Set（刷新页面即清空，新会话可重新触发）；后端会在标回未读时清掉
 * read_completed，前端不缓存这个状态。
 */

const openFired = new Set<string>();
const readCompleteFired = new Set<string>();

/** 打开条目详情埋点：挂载 / 切条目时每会话每条一次。 */
export function useEntryOpenFeedback(entryId: string | null) {
  useEffect(() => {
    if (!entryId) return;
    if (openFired.has(entryId)) return;
    openFired.add(entryId);
    void openEntry(entryId).catch(() => {
      // 失败静默，不打断阅读。
    });
  }, [entryId]);
}

/** 读完埋点：滚动容器到 ≥90% 触发一次；rangeRef 用于文档滚动（手机内联合列）。 */
export function useEntryReadCompleteFeedback(
  entryId: string | null,
  scrollNode: HTMLElement | null,
  rangeRef?: RefObject<HTMLElement | null>,
) {
  useEffect(() => {
    if (!entryId) return;
    if (readCompleteFired.has(entryId)) return;

    const fire = () => {
      if (readCompleteFired.has(entryId)) return;
      readCompleteFired.add(entryId);
      void markEntryReadComplete(entryId).catch(() => {
        // 失败静默。
      });
    };

    const measure = () => {
      const range = rangeRef?.current ?? null;
      if (range) {
        const rect = range.getBoundingClientRect();
        const viewport = window.innerHeight || document.documentElement.clientHeight;
        const total = rect.height - viewport;
        if (total <= 1) {
          if (rect.top <= 0) fire();
          return;
        }
        const ratio = Math.min(100, Math.max(0, (-rect.top / total) * 100));
        if (ratio >= 90) fire();
        return;
      }
      if (!scrollNode) return;
      const { percent } = computeReadingProgress({
        scrollTop: scrollNode.scrollTop,
        scrollHeight: scrollNode.scrollHeight,
        clientHeight: scrollNode.clientHeight,
      });
      if (percent >= 90) fire();
    };

    measure();
    const range = rangeRef?.current ?? null;
    // 手机内联合列走文档滚动：滚动目标是 window，且正文高度会随图片/字体变化，需要 observer + 补测。
    if (!range && !scrollNode) return;
    const scrollTarget: HTMLElement | Window = range ? window : scrollNode!;
    scrollTarget.addEventListener("scroll", measure, { passive: true });
    let observer: ResizeObserver | null = null;
    if (typeof ResizeObserver !== "undefined") {
      observer = new ResizeObserver(measure);
      if (range) {
        observer.observe(range);
      } else if (scrollNode) {
        observer.observe(scrollNode);
        const content = scrollNode.firstElementChild;
        if (content) observer.observe(content);
      }
    }
    const retry = window.setTimeout(measure, 400);
    return () => {
      scrollTarget.removeEventListener("scroll", measure);
      observer?.disconnect();
      window.clearTimeout(retry);
    };
  }, [entryId, scrollNode, rangeRef]);
}

/** 供播客 / 视频进度路径调用：达到阈值后上报一次读完。 */
export function markReadCompleteOnce(entryId: string | null) {
  if (!entryId || readCompleteFired.has(entryId)) return;
  readCompleteFired.add(entryId);
  void markEntryReadComplete(entryId).catch(() => {
    // 失败静默。
  });
}
