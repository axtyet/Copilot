import { useCallback, useEffect, useRef, useState } from "react";
import { createPortal } from "react-dom";
import { ProgressBar } from "@heroui/react";
import { cn } from "@/lib/utils";
import { useTranslation } from "react-i18next";

interface MobilePullToRefreshProps {
  enabled: boolean;
  isRefreshing: boolean;
  onRefresh: () => Promise<void> | void;
  /** 后端刷新进度（刷新中进度条按 completed/total 推进，标签显示剩余数） */
  progressTotal?: number;
  progressCompleted?: number;
}

const PULL_THRESHOLD = 64;
const MAX_PULL = 96;
/** 方向判定所需的最小位移（px）：未达到前不拉进度条、不 preventDefault */
const DIRECTION_LOCK_DISTANCE = 8;
/** 纵向位移需超过横向的这个倍数才认定是下拉，其余一律视为横向并放弃本次手势 */
const DIRECTION_LOCK_RATIO = 1.2;

type PullDirection = "undetermined" | "vertical" | "ignored";

type RefreshState = "pulling" | "ready" | "refreshing";

/**
 * 移动端下拉刷新。
 *
 * 列表在移动端走文档滚动（`html.mobile-document-scroll`），所以监听 window 的 touch；
 * 只在 scrollY <= 0 时接管，并给橡皮筋阻尼，松手超过 64px 才真正刷新。
 * 顶栏按钮、输入框、浮层（`[data-overlay]` / `[data-slot^="sheet"]`）上的手势不拦，避免误触；
 * 列表行本身不排除（行根可能是 button，也可能只是普通容器），靠方向锁区分横滑与下拉。
 *
 * 带方向锁：手指移动 8px 后判定一次，只有「向下且纵向占优（|dy| > |dx| * 1.2）」
 * 才进入下拉；判定为横向后本次手势彻底忽略（不 setPull、不 preventDefault），
 * 与 `MobileSwipeEntryRow` 的横滑互不干扰。判定前不显示进度。
 *
 * 指示器固定在视口顶部：一条 3px 加载轨 + 顶部居中的胶囊标签（下拉/松手/刷新中三态文案，
 * 刷新中显示剩余数），不随文档顶栏收起/展开位移；居中避开顶栏右侧的操作按钮（已读/星标/更多）。
 */
export function MobilePullToRefresh({
  enabled,
  isRefreshing,
  onRefresh,
  progressTotal = 0,
  progressCompleted = 0,
}: MobilePullToRefreshProps) {
  const { t } = useTranslation();
  const [pull, setPull] = useState(0);
  const [busy, setBusy] = useState(false);
  const startXRef = useRef<number | null>(null);
  const startYRef = useRef<number | null>(null);
  const directionRef = useRef<PullDirection | null>(null);
  const pullRef = useRef(0);
  // 用 ref 稳定父级回调身份：onRefresh 变化不应重启监听、打断进行中的下拉。
  const onRefreshRef = useRef(onRefresh);

  const active = busy || isRefreshing;

  useEffect(() => {
    onRefreshRef.current = onRefresh;
  }, [onRefresh]);

  const reset = useCallback(() => {
    startXRef.current = null;
    startYRef.current = null;
    directionRef.current = null;
    pullRef.current = 0;
    setPull(0);
  }, []);

  // 用 ref 镜像「刷新中」状态：事件回调闭包读到的始终是最新值，
  // 避免在 busy/父级 isRefreshing 切换的空档里把旧状态当成空闲。
  const activeRef = useRef(active);
  useEffect(() => {
    activeRef.current = active;
  }, [active]);

  useEffect(() => {
    if (!enabled) return;

    const onTouchStart = (event: TouchEvent) => {
      if (
        activeRef.current ||
        window.scrollY > 0 ||
        event.touches.length !== 1
      ) {
        reset();
        return;
      }
      const target = event.target;
      if (!(target instanceof Element)) {
        reset();
        return;
      }
      // 硬排除：输入控件、浮层/弹层、显式 data-no-pull（如小窗播放器）始终不接管。
      if (
        target.closest(
          "input, textarea, select, [role='dialog'], [data-no-pull], [data-overlay], [data-slot='sheet'], [data-slot='sheet-overlay'], [data-slot='sheet-content']",
        )
      ) {
        reset();
        return;
      }
      // 顶栏等普通按钮/链接上起手不接管；列表行根（收藏卡片、视频卡片、播客单集行等）
      // 自身可能整行就是 button，用 data-pull-row / data-swipe-row 显式放开，
      // 仍由方向锁决定：只有「顶部 + 纵向下拉」才进入刷新，横滑/上滑/点击照旧。
      const interactive = target.closest("button, a");
      if (interactive && !interactive.closest("[data-pull-row], [data-swipe-row]")) {
        reset();
        return;
      }
      startXRef.current = event.touches[0]?.clientX ?? null;
      startYRef.current = event.touches[0]?.clientY ?? null;
      directionRef.current = "undetermined";
    };

    const onTouchMove = (event: TouchEvent) => {
      if (
        startXRef.current === null ||
        startYRef.current === null ||
        event.touches.length !== 1
      ) {
        return;
      }
      // 已在刷新中：本次手势彻底忽略，不拉进度、不阻断、不触发刷新。
      if (activeRef.current) {
        reset();
        return;
      }
      const dx = (event.touches[0]?.clientX ?? 0) - startXRef.current;
      const dy = (event.touches[0]?.clientY ?? 0) - startYRef.current;

      // 8px 内方向未定：不拉进度条、不阻断滚动，等下一次 move 再判。
      if (directionRef.current === "undetermined") {
        if (Math.max(Math.abs(dx), Math.abs(dy)) < DIRECTION_LOCK_DISTANCE) {
          return;
        }
        if (
          window.scrollY > 0 ||
          dy <= 0 ||
          Math.abs(dy) <= Math.abs(dx) * DIRECTION_LOCK_RATIO
        ) {
          // 横向 / 向上 / 页面已滚动：本次手势彻底放弃，直到 touchend。
          directionRef.current = "ignored";
          return;
        }
        directionRef.current = "vertical";
      }

      // 已判定横向（或其它非下拉方向）：保持静默，交给条目横滑。
      if (directionRef.current !== "vertical") return;

      // 任何阶段识别为横滑都放弃本次手势：不 setPull、不 preventDefault，
      // 让横向原生滚动通过（即使此前已经拉过阈值）。
      if (Math.abs(dx) > Math.abs(dy) * DIRECTION_LOCK_RATIO) {
        directionRef.current = "ignored";
        reset();
        return;
      }

      if (dy <= 0 || window.scrollY > 0) {
        if (pullRef.current !== 0) reset();
        return;
      }
      // 阻尼：手指走 160px 时指示器大约走 80px，越拉越沉。
      const next = Math.min(MAX_PULL, Math.pow(dy, 0.86));
      pullRef.current = next;
      setPull(next);
      if (event.cancelable) event.preventDefault();
    };

    const onTouchEnd = () => {
      if (startYRef.current === null) return;
      // 已在刷新中：在途手势不再触发第二轮刷新，复位即可。
      if (activeRef.current) {
        reset();
        return;
      }
      const shouldRefresh =
        directionRef.current === "vertical" && pullRef.current >= PULL_THRESHOLD;
      startYRef.current = null;
      if (!shouldRefresh) {
        reset();
        return;
      }
      setBusy(true);
      setPull(PULL_THRESHOLD);
      void Promise.resolve(onRefreshRef.current()).finally(() => {
        setBusy(false);
        reset();
      });
    };

    // 系统取消手势只复位，不触发刷新。
    const onTouchCancel = () => {
      reset();
    };

    window.addEventListener("touchstart", onTouchStart, { passive: true });
    window.addEventListener("touchmove", onTouchMove, { passive: false });
    window.addEventListener("touchend", onTouchEnd, { passive: true });
    window.addEventListener("touchcancel", onTouchCancel, { passive: true });
    return () => {
      window.removeEventListener("touchstart", onTouchStart);
      window.removeEventListener("touchmove", onTouchMove);
      window.removeEventListener("touchend", onTouchEnd);
      window.removeEventListener("touchcancel", onTouchCancel);
    };
  }, [enabled, reset]);

  // 只在 enabled 变化（含卸载）时复位；父级重渲染不重置进行中的下拉。
  useEffect(() => {
    if (!enabled) return;
    return () => {
      reset();
    };
  }, [enabled, reset]);

  if (!enabled) return null;

  const visible = active || pull > 0;
  const state: RefreshState = active
    ? "refreshing"
    : pull >= PULL_THRESHOLD
      ? "ready"
      : "pulling";
  const percent = active
    ? progressTotal > 0
      ? Math.min(100, (progressCompleted / progressTotal) * 100)
      : 100
    : Math.min(100, (pull / PULL_THRESHOLD) * 100);

  const remaining = active && progressTotal > 0
    ? Math.max(0, progressTotal - progressCompleted)
    : null;
  const label = active
    ? remaining !== null
      ? t("entry.refreshing_remaining", { count: remaining })
      : t("entry.refreshing")
    : state === "ready"
      ? t("entry.pull_release")
      : t("entry.pull_down");

  return createPortal(
    <div
      data-testid="pull-refresh-progress"
      data-state={state}
      aria-hidden={!visible}
      className={cn(
        "pointer-events-none fixed inset-x-0 top-0 z-50 transition-[transform,opacity] duration-200 ease-out motion-reduce:transition-none",
        visible
          ? "translate-y-0 opacity-100"
          : "-translate-y-1 opacity-0",
      )}
    >
      {/* 透明安全区：条体落在 env(safe-area-inset-top) 下缘 */}
      <div className="pt-[env(safe-area-inset-top)]">
        <ProgressBar
          value={percent}
          minValue={0}
          maxValue={100}
          aria-label={t("entry.refreshing")}
          className="block w-full"
        >
          <ProgressBar.Track className="h-[3px] rounded-none bg-foreground/8">
            <ProgressBar.Fill
              className={cn(
                "rounded-r-none transition-[width] duration-150 bg-primary",
                active && progressTotal === 0 && "animate-pulse",
              )}
            />
          </ProgressBar.Track>
        </ProgressBar>
      </div>

      <div
        role="status"
        aria-live="polite"
        data-remaining={remaining ?? undefined}
        className="pointer-events-none absolute left-1/2 top-[calc(env(safe-area-inset-top)+6px)] flex h-6 -translate-x-1/2 items-center whitespace-nowrap rounded-full border border-border/60 bg-overlay/95 px-2.5 text-[11px] font-medium tabular-nums text-foreground shadow-nf backdrop-blur-xl"
      >
        {label}
      </div>
    </div>,
    document.body,
  );
}
