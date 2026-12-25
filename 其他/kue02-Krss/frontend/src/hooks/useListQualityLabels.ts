import { useEffect, useRef } from "react";
import { getQualityLabels } from "@/api";
import { useQualityStore } from "@/stores/quality-store";
import type { Entry } from "@/types/api";

interface UseListQualityLabelsOptions {
  entries: Entry[];
  enabled: boolean;
  /** 视图 / 列表切换时重置轮询 */
  resetKey?: string | number;
}

const BATCH_SIZE = 50;
const POLL_INTERVAL_MS = 3000;
const MAX_POLL_MS = 60_000;

/**
 * 列表卡片 / 正文「AI 质量标签」的数据来源（issue #12 阶段二 B）。
 *
 * 只读地**批量**拉 `GET /api/ai/quality/labels?entryIds=...`（只取当前可见条目 id），
 * 把结果写进 quality-store，卡片据此显示质量分 / 分类 / 推广 / 标题党标记；未打分不显示。
 *
 * 入库自动打分是**异步**的，刚入库的条目可能还没有分：先立即拉一次，再短轮询一段时间
 * 捕捉打分完成，之后自动停止，避免长期空转。禁止每项单独请求。
 */
export function useListQualityLabels({
  entries,
  enabled,
  resetKey,
}: UseListQualityLabelsOptions): void {
  const entriesRef = useRef(entries);
  entriesRef.current = entries;
  // 条目列表异步加载：首帧 entries 为空时立即返回，等列表到达后必须重新跑一次，
  // 否则质量标签要等到下一次视图切换才出现。
  const entriesKey = entries.map((entry) => entry.id).join(",");

  useEffect(() => {
    if (!enabled) return;
    let alive = true;

    const run = async (): Promise<void> => {
      const list = entriesRef.current;
      if (list.length === 0) return;
      const ids = Array.from(new Set(list.map((entry) => entry.id)));
      for (let i = 0; i < ids.length; i += BATCH_SIZE) {
        const slice = ids.slice(i, i + BATCH_SIZE);
        try {
          const response = await getQualityLabels(slice);
          if (!alive) return;
          if (response?.items) {
            useQualityStore.getState().setLabels(response.items);
          }
        } catch {
          // 读失败静默：下一轮再试，卡片维持现状
        }
      }
    };

    void run();
    const interval = window.setInterval(() => {
      void run();
    }, POLL_INTERVAL_MS);
    const stop = window.setTimeout(() => {
      window.clearInterval(interval);
    }, MAX_POLL_MS);

    return () => {
      alive = false;
      window.clearInterval(interval);
      window.clearTimeout(stop);
    };
  }, [enabled, resetKey, entriesKey]);
}
