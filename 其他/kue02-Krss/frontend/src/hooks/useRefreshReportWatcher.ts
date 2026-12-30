import { useEffect, useRef } from "react";
import { useTranslation } from "react-i18next";
import { useRefreshStatus } from "@/hooks/useRefreshStatus";
import {
  buildRefreshReport,
  useRefreshReportStore,
  REFRESH_TOAST_KEY,
  type RefreshReport,
} from "@/stores/refresh-report-store";
import { appendAutoRefreshHistory } from "@/lib/auto-refresh-history";
import { showKeyedToast } from "@/stores/toast-store";
import { dispatchScrollToTop } from "@/hooks/useScrollToTop";

/** 刷新完成后的反馈归类（纯函数，便于单测）。 */
export interface RefreshFeedback {
  kind: "failed" | "created" | "updated" | "done";
  /** kind=created 时是新条数；kind=updated 时是更新总条数 */
  count: number;
  /** kind=failed 时的失败订阅数 */
  failures: number;
}

/**
 * issue #31：刷新完成的反馈收敛为**一条底部 Toast**。
 * - 有失败：说失败数，点击打开结果弹框看失败原因（不自动弹框）；
 * - 有新增：沿用「新增 N 条新条目」，点击回到顶部；
 * - 只有更新：一条「刷新完成 · 更新 N 条」；
 * - 什么都没变：一条「刷新完成」。
 */
export function describeRefreshFeedback(report: RefreshReport): RefreshFeedback {
  if (report.failures.length > 0) {
    return {
      kind: "failed",
      count: report.changed,
      failures: report.failures.length,
    };
  }
  if (report.created > 0) {
    return { kind: "created", count: report.created, failures: 0 };
  }
  if (report.changed > 0) {
    return { kind: "updated", count: report.changed, failures: 0 };
  }
  return { kind: "done", count: 0, failures: 0 };
}

/**
 * 盯住刷新状态：**完成时间（lastRefreshedAt）一变**就给一条底部反馈（issue #31 收敛）。
 *
 * 统一在这里监听，侧栏订阅右键「刷新」与中栏刷新按钮两个入口自然都得到同一份反馈（联动）。
 *
 * 口径：
 *   - 定时刷新：只记进「自动刷新历史」，不弹任何东西（新条目提示由列表自己按需弹）；
 *   - 手动刷新：**不再自动弹结果弹框**（用户 12-28：弹窗太多）；成功时底部一条 Toast
 *     （新增可点击回顶、更新报总数、无变化报完成），有失败时同样只出一条带警示的 Toast，
 *     点击它才打开完整报告看失败列表 / 复制原因。完整报告仍可随时从刷新按钮 Tooltip 打开。
 *
 * 为什么用时间戳而不是「看 isRefreshing 从 true 变 false」：单源刷新通常两秒内就结束，
 * 轮询很可能**直接看到「已经刷完」**，根本观察不到「刷新中」这一段。时间戳不会漏：
 * 后端每轮结束都会更新它。
 */
export function useRefreshReportWatcher() {
  const { t } = useTranslation();
  const status = useRefreshStatus();
  const open = useRefreshReportStore((state) => state.open);
  /** 已经处理过的那一轮刷新的时间戳（首次挂载先记基线，不把上次的旧报告弹出来） */
  const lastShownRef = useRef<string | null | undefined>(undefined);

  useEffect(() => {
    if (!status || status.isRefreshing) return;
    const stamp = status.lastRefreshedAt ?? null;
    if (lastShownRef.current === undefined) {
      lastShownRef.current = stamp;
      return;
    }
    if (stamp === null || stamp === lastShownRef.current) return;
    lastShownRef.current = stamp;
    const results = status.results ?? [];
    if (results.length === 0) return;
    /**
     * 12-17：**定时刷新不弹框**（用户：「自动刷新每次跑完之后，它也会弹框……这个自动刷新
     * 其实不需要弹框」）—— 记进 设置 → 高级 的「自动刷新历史」，每条可下拉看逐订阅详情。
     * 手动刷新按 issue #31 收敛成底部单条 Toast，报告弹框按需打开。
     */
    if (status.trigger === "auto") {
      appendAutoRefreshHistory({
        at: stamp,
        newCount: results.reduce((sum, item) => sum + (item.new ?? 0), 0),
        updatedCount: results.reduce((sum, item) => sum + (item.updated ?? 0), 0),
        failedCount: results.filter((item) => item.error).length,
        results,
      });
      return;
    }

    const report = buildRefreshReport(results);
    const feedback = describeRefreshFeedback(report);
    switch (feedback.kind) {
      case "failed":
        showKeyedToast(
          REFRESH_TOAST_KEY,
          t("entry.refresh_done_failed", { failed: feedback.failures }),
          {
            durationMs: 6500,
            tone: "danger",
            onClick: () => open(report),
          },
        );
        return;
      case "created":
        showKeyedToast(
          REFRESH_TOAST_KEY,
          t("entry.refresh_new_entries", { count: feedback.count }),
          {
            durationMs: 4000,
            onClick: () => dispatchScrollToTop("entrylist"),
          },
        );
        return;
      case "updated":
        showKeyedToast(
          REFRESH_TOAST_KEY,
          t("entry.refresh_done_updated", { count: feedback.count }),
          { durationMs: 3000 },
        );
        return;
      case "done":
        showKeyedToast(REFRESH_TOAST_KEY, t("entry.refresh_done"), {
          durationMs: 2600,
        });
        return;
    }
  }, [status, open, t]);
}