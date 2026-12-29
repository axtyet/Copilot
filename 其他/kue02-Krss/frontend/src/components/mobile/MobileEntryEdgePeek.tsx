import { useEffect, useRef, useState, type RefObject } from "react";
import { useQueryClient } from "@tanstack/react-query";
import { useTranslation } from "react-i18next";
import { useSelection } from "@/hooks/useSelection";
import { useFeeds } from "@/hooks/useFeeds";
import { useUISettingKey } from "@/hooks/useUISettings";
import { cn } from "@/lib/utils";
import { setMobileEntrySwitchDirection } from "./mobile-entry-switch";
import { useMobileEntryNeighbors } from "./mobile-entry-neighbors";
import {
  getMobileGestureZoneAt,
  measureMobileGestureViewport,
} from "./mobile-gesture-zones";
import { useMobileEntryPager } from "./mobile-entry-pager-context";

type PeekSide = "previous" | "next";

interface MobileEntryEdgePeekProps {
  entryId: string;
  /** 正文真实滚动节点（`.entry-content-viewport`），用来判断是否在顶部 / 底部 */
  scrollNode: HTMLDivElement | null;
  /** 正文根节点（`relative h-full overflow-hidden`），触摸事件挂在它上面以覆盖顶栏 */
  rootRef: RefObject<HTMLDivElement | null>;
}

/** 继续滑动多少 px 才算「松手切换」；面板跟手 1:1 移动，超过阈值立即给反馈 */
const PEEK_TRIGGER_PX = 56;
/** 快速轻扫也会触发的最低位移与速度（px/ms），避免短促误触又保留顺手一甩 */
const PEEK_FLICK_MIN_PX = 24;
const PEEK_FLICK_MIN_VELOCITY = 0.65;
/** 到达边界后继续下滑多少 px 才接管；给正常滚动与轻点留余量 */
const EDGE_TAKE_OVER_PX = 8;
const EDGE_TOLERANCE_PX = 1;
const TOUCH_SLOP_PX = 6;
const LONG_PRESS_GUARD_MS = 450;
const SNAP_BACK_MS = 220;

/**
 * 移动端正文「页边预览」。
 *
 * 不再在正文底部常驻上一条 / 下一条胶囊，改成滚到文章顶部继续往下拖看上一篇、
 * 滚到底部继续往上拖看下一篇：只露出贴着页边的一条双行预览（方向 + 来源 / 序号 + 标题），
 * 跟手 1:1 移动，超过阈值提示「松手切换」，松手才真正换文章。
 *
 * 直接读当前列表的 react-query 缓存，不另发请求；按包含当前条目的最长一份
 * `["entries", …]` 列表计算前后项；切换沿用 `selectEntry`，与列表打开同一条路径。
 * 仅在 `mobileEntrySwipeMode = "vertical"` 时启用；默认左右滑动模式不渲染也不挂手势。
 * 起手分区与 pager 一致：文章正文保留左 15% 跟手返回区，只从右侧 85% 区起手；
 * 其他视图正文不启用跟手返回，整屏都可起手页边预览。
 */
export function MobileEntryEdgePeek({
  entryId,
  scrollNode,
  rootRef,
}: MobileEntryEdgePeekProps) {
  const { t } = useTranslation();
  const queryClient = useQueryClient();
  const { selectEntry } = useSelection();
  const { data: feeds = [] } = useFeeds();
  const pager = useMobileEntryPager();
  const swipeModeSetting = useUISettingKey("mobileEntrySwipeMode");
  // 页边上下拉切篇只在「上下滑动」模式启用；默认左右滑动模式下隐藏且不挂手势
  const verticalSwipeEnabled = swipeModeSetting === "vertical";

  const nav = useMobileEntryNeighbors(queryClient, entryId);

  const previousPanelRef = useRef<HTMLDivElement>(null);
  const nextPanelRef = useRef<HTMLDivElement>(null);
  const [activeSide, setActiveSide] = useState<PeekSide | null>(null);
  const activeSideRef = useRef<PeekSide | null>(null);
  const [armedSide, setArmedSide] = useState<PeekSide | null>(null);

  const latestRef = useRef({ nav, selectEntry, t, pager });
  useEffect(() => {
    latestRef.current = { nav, selectEntry, t, pager };
  }, [nav, selectEntry, t, pager]);

  const hasPrevious = Boolean(nav?.previous);
  const hasNext = Boolean(nav?.next);

  useEffect(() => {
    const root = rootRef.current;
    const scroller = scrollNode;
    if (!verticalSwipeEnabled) return undefined;
    if (!root || !scroller || (!hasPrevious && !hasNext)) return undefined;

    const previousPanel = previousPanelRef.current;
    const nextPanel = nextPanelRef.current;
    const panelFor = (side: PeekSide) =>
      side === "previous" ? previousPanel : nextPanel;

    const setPeek = (side: PeekSide, px: number) => {
      const panel = panelFor(side);
      if (!panel) return;
      const offset = Math.max(0, px);
      const fade = (from: number, span: number) =>
        String(Math.min(1, Math.max(0, (offset - from) / span)));
      panel.style.setProperty("--peek-offset", `${offset}px`);
      panel.style.setProperty("--peek-opacity", fade(22, 32));
      // 顶部面板的小字眉靠近裁切边，等它滑出安全区再淡入，避免半截文字贴着顶边晃。
      panel.style.setProperty(
        "--peek-meta-opacity",
        side === "previous" ? fade(40, 12) : "1",
      );
    };

    const resetPanel = (side: PeekSide) => {
      const panel = panelFor(side);
      if (!panel) return;
      panel.dataset.dragging = "false";
      setPeek(side, 0);
    };

    /** 松手切换时瞬时收起预览条，避免它跟着旧文章一起被推走（松手后的位移交给切换转场） */
    const hidePanel = (side: PeekSide) => {
      const panel = panelFor(side);
      if (!panel) return;
      panel.dataset.dragging = "true";
      setPeek(side, 0);
    };

    const settleTimers = new Set<number>();
    const after = (fn: () => void, ms: number) => {
      const id = window.setTimeout(() => {
        settleTimers.delete(id);
        fn();
      }, ms);
      settleTimers.add(id);
    };

    const suppressNextClick = () => {
      const blocker = (event: Event) => {
        event.preventDefault();
        event.stopPropagation();
      };
      root.addEventListener("click", blocker, true);
      after(() => root.removeEventListener("click", blocker, true), 350);
    };

    interface Gesture {
      startX: number;
      startY: number;
      startAt: number;
      atTopAtStart: boolean;
      atBottomAtStart: boolean;
      side: PeekSide | null;
      pullStartY: number;
      dist: number;
      lastY: number;
      lastAt: number;
      velocity: number;
      pulling: boolean;
      armed: boolean;
      cancelled: boolean;
    }

    let gesture: Gesture | null = null;

    const atTop = () => scroller.scrollTop <= EDGE_TOLERANCE_PX;
    const atBottom = () =>
      scroller.scrollTop + scroller.clientHeight >= scroller.scrollHeight - EDGE_TOLERANCE_PX;

    const setArmed = (side: PeekSide, armed: boolean) => {
      if (gesture) gesture.armed = armed;
      setArmedSide((current) => {
        if (armed) return current === side ? current : side;
        return current === side ? null : current;
      });
    };

    const clearActiveLater = (side: PeekSide) => {
      after(() => {
        if (activeSideRef.current !== side) return;
        activeSideRef.current = null;
        setActiveSide(null);
      }, SNAP_BACK_MS);
    };

    const finish = (shouldSwitch: boolean) => {
      const g = gesture;
      gesture = null;
      if (!g) return;
      const side = g.side;
      if (g.pulling && side) {
        suppressNextClick();
        if (shouldSwitch) {
          const navNow = latestRef.current.nav;
          const target = side === "previous" ? navNow?.previous : navNow?.next;
          if (target) {
            // 松手切换：先收起预览条并记下方向。外层有左右滑动 pager 时交给它做
            // 上下整屏推入 + 滑入标记；没有（推荐详情 / 单测旧路径）沿用原逻辑。
            hidePanel(side);
            setArmedSide(null);
            const pagerNow = latestRef.current.pager;
            if (pagerNow?.requestSiblingSwitch(side)) return;
            setMobileEntrySwitchDirection(side);
            latestRef.current.selectEntry(target.id);
            return;
          }
        }
        resetPanel(side);
        setArmedSide(null);
        clearActiveLater(side);
      } else {
        setArmedSide(null);
      }
    };

    const cancelGesture = () => {
      if (!gesture) return;
      gesture.cancelled = true;
      const side = gesture.side;
      const wasPulling = gesture.pulling;
      gesture = null;
      if (side && wasPulling) {
        resetPanel(side);
        clearActiveLater(side);
      }
      setArmedSide(null);
    };

    const onTouchStart = (event: TouchEvent) => {
      if (event.touches.length !== 1) {
        cancelGesture();
        return;
      }
      const target = event.target as Element | null;
      if (
        target?.closest(
          "input, textarea, select, [contenteditable='true'], [role='dialog'], [data-overlay], [data-slot='sheet'], [data-slot='popover'], [data-entry-peek-ignore]",
        )
      ) {
        return;
      }
      const touch = event.touches[0];
      if (!touch) return;
      // 只有外层 pager 保留左 15% 跟手返回区（文章正文）时才让出左区；
      // 其他视图正文全宽都可起手页边预览，和左右滑动切篇一致。
      const backZoneActive =
        latestRef.current.pager?.backZoneActive !== false;
      if (
        getMobileGestureZoneAt(
          touch.clientX,
          measureMobileGestureViewport(root),
          backZoneActive,
        ) === "back"
      ) {
        cancelGesture();
        return;
      }
      gesture = {
        startX: touch.clientX,
        startY: touch.clientY,
        startAt: performance.now(),
        atTopAtStart: atTop(),
        atBottomAtStart: atBottom(),
        side: null,
        pullStartY: touch.clientY,
        dist: 0,
        lastY: touch.clientY,
        lastAt: performance.now(),
        velocity: 0,
        pulling: false,
        armed: false,
        cancelled: false,
      };
    };

    const onTouchMove = (event: TouchEvent) => {
      const g = gesture;
      if (!g || g.cancelled) return;
      if (event.touches.length !== 1) {
        cancelGesture();
        return;
      }
      const touch = event.touches[0];
      if (!touch) return;
      const now = performance.now();
      const dx = touch.clientX - g.startX;
      const dy = touch.clientY - g.startY;

      if (!g.side) {
        if (Math.hypot(dx, dy) < TOUCH_SLOP_PX) return;
        if (now - g.startAt > LONG_PRESS_GUARD_MS) {
          cancelGesture();
          return;
        }
        if (Math.abs(dx) > Math.abs(dy) && Math.abs(dx) > 12) {
          cancelGesture();
          return;
        }
        const selection = window.getSelection?.();
        if (selection && !selection.isCollapsed) {
          cancelGesture();
          return;
        }

        if (dy > 0 && atTop()) {
          g.side = "previous";
          if (g.atTopAtStart) {
            g.pullStartY = g.startY;
          } else {
            // 中途才滑到顶部：从到达边界这一刻起算，避免把之前的滚动位移算成拉出量/速度
            g.pullStartY = touch.clientY;
            g.lastY = touch.clientY;
            g.lastAt = now;
            g.velocity = 0;
          }
        } else if (dy < 0 && atBottom()) {
          g.side = "next";
          if (g.atBottomAtStart) {
            g.pullStartY = g.startY;
          } else {
            g.pullStartY = touch.clientY;
            g.lastY = touch.clientY;
            g.lastAt = now;
            g.velocity = 0;
          }
        } else if (dy < 0 && atTop()) {
          // 在顶部继续往上滑 = 正常向下阅读，交还给原生滚动
          cancelGesture();
          return;
        } else if (dy > 0 && atBottom()) {
          // 在底部继续往下滑 = 正常往回滚
          cancelGesture();
          return;
        } else {
          // 还没滚到边界：先不接管，等真的到达顶部 / 底部后再算「继续滑动」
          return;
        }
      }

      const side = g.side;
      const dist = side === "previous" ? touch.clientY - g.pullStartY : g.pullStartY - touch.clientY;
      if (dist <= 0) {
        if (g.pulling) cancelGesture();
        return;
      }
      if (!g.pulling && dist < EDGE_TAKE_OVER_PX) return;

      if (!g.pulling) {
        g.pulling = true;
        activeSideRef.current = side;
        setActiveSide(side);
        const panel = panelFor(side);
        if (panel) {
          panel.dataset.dragging = "true";
        }
        setPeek(side, 0);
      }

      if (event.cancelable) event.preventDefault();

      const dt = Math.max(1, now - g.lastAt);
      const rawVelocity = ((touch.clientY - g.lastY) / dt) * (side === "previous" ? 1 : -1);
      g.velocity = g.velocity === 0 ? rawVelocity : g.velocity * 0.55 + rawVelocity * 0.45;
      g.lastY = touch.clientY;
      g.lastAt = now;
      g.dist = dist;

      const panel = panelFor(side);
      const maxReveal = panel?.offsetHeight || 96;
      setPeek(side, Math.min(maxReveal, dist));

      const shouldArm =
        dist >= PEEK_TRIGGER_PX ||
        (dist >= PEEK_FLICK_MIN_PX && g.velocity >= PEEK_FLICK_MIN_VELOCITY);
      if (shouldArm !== g.armed) setArmed(side, shouldArm);
    };

    const onTouchEnd = () => {
      const g = gesture;
      if (!g) return;
      const stalled = performance.now() - g.lastAt > 90;
      const effectiveVelocity = stalled ? 0 : g.velocity;
      const shouldSwitch =
        g.pulling &&
        (g.dist >= PEEK_TRIGGER_PX ||
          (g.dist >= PEEK_FLICK_MIN_PX && effectiveVelocity >= PEEK_FLICK_MIN_VELOCITY));
      finish(shouldSwitch);
    };

    const onTouchCancel = () => {
      cancelGesture();
    };

    const onScroll = () => {
      const g = gesture;
      if (!g?.pulling || !g.side) return;
      const stillAtEdge = g.side === "previous" ? atTop() : atBottom();
      if (!stillAtEdge) cancelGesture();
    };

    root.addEventListener("touchstart", onTouchStart, { passive: true });
    root.addEventListener("touchmove", onTouchMove, { passive: false });
    root.addEventListener("touchend", onTouchEnd, { passive: true });
    root.addEventListener("touchcancel", onTouchCancel, { passive: true });
    scroller.addEventListener("scroll", onScroll, { passive: true });

    return () => {
      gesture = null;
      settleTimers.forEach((id) => window.clearTimeout(id));
      settleTimers.clear();
      root.removeEventListener("touchstart", onTouchStart);
      root.removeEventListener("touchmove", onTouchMove);
      root.removeEventListener("touchend", onTouchEnd);
      root.removeEventListener("touchcancel", onTouchCancel);
      scroller.removeEventListener("scroll", onScroll);
      for (const panel of [previousPanel, nextPanel]) {
        panel?.style.removeProperty("--peek-offset");
        panel?.style.removeProperty("--peek-opacity");
        panel?.style.removeProperty("--peek-meta-opacity");
      }
    };
  }, [scrollNode, rootRef, entryId, hasPrevious, hasNext, verticalSwipeEnabled]);

  if (!verticalSwipeEnabled) return null;
  if (!nav || (!nav.previous && !nav.next)) return null;

  const labels: Record<PeekSide, string> = {
    previous: t("entry.peek_previous"),
    next: t("entry.peek_next"),
  };

  const renderPanel = (side: PeekSide) => {
    const target = side === "previous" ? nav.previous : nav.next;
    if (!target) return null;
    const feedTitle = feeds.find((feed) => feed.id === target.feedId)?.title;
    const title = target.title || t("entry.untitled");
    const armed = armedSide === side;
    const targetPosition = side === "previous" ? nav.position - 1 : nav.position + 1;
    return (
      <div
        key={side}
        aria-hidden="true"
        className="pointer-events-none absolute inset-x-0 z-40 h-[calc(55px+2rem)] overflow-hidden"
        style={
          side === "previous"
            ? { top: "env(safe-area-inset-top)" }
            : { bottom: "env(safe-area-inset-bottom)" }
        }
      >
        <div
          ref={side === "previous" ? previousPanelRef : nextPanelRef}
          data-entry-peek-panel={side}
          data-dragging="false"
          className={cn(
            "group absolute inset-x-0 h-[55px] select-none border-foreground/15 bg-background",
            side === "previous" ? "top-0 border-b" : "bottom-0 border-t",
            "transition-transform duration-200 ease-out data-[dragging=true]:transition-none motion-reduce:transition-none",
            activeSide === side &&
              (side === "previous"
                ? "shadow-nf-md"
                : "shadow-[0_-8px_24px_-12px_rgba(0,0,0,0.16)]"),
            armed && "border-foreground/30",
          )}
          style={{
            transform:
              side === "previous"
                ? "translate3d(0, calc(-100% + var(--peek-offset, 0px)), 0)"
                : "translate3d(0, calc(100% - var(--peek-offset, 0px)), 0)",
          }}
        >
          <div
            className={cn(
              "mx-auto w-full max-w-[clamp(45ch,60vw,65ch)] px-4 sm:px-5",
              side === "previous" ? "pt-1.5 pb-2.5" : "pt-2.5 pb-1.5",
              "transition-opacity duration-200 ease-out group-data-[dragging=true]:transition-none motion-reduce:transition-none",
            )}
            style={{ opacity: "var(--peek-opacity, 0)" }}
          >
            <div
              className="flex h-4 items-center gap-1.5 text-[11px] font-medium leading-4 text-muted-foreground"
              style={{ opacity: "var(--peek-meta-opacity, 1)" }}
            >
              <span className={cn("shrink-0", armed && "text-foreground")}>{labels[side]}</span>
              {feedTitle ? (
                <>
                  <span aria-hidden="true" className="shrink-0 opacity-40">
                    ·
                  </span>
                  <span className="min-w-0 truncate">{feedTitle}</span>
                </>
              ) : null}
              <span
                className={cn(
                  "ml-auto min-w-14 shrink-0 text-right tabular-nums",
                  armed && "font-semibold text-foreground",
                )}
              >
                {armed ? t("entry.peek_release") : `${targetPosition} / ${nav.total}`}
              </span>
            </div>
            <div className="mt-0.5 truncate text-[15px] font-semibold leading-5 text-foreground">
              {title}
            </div>
          </div>
        </div>
      </div>
    );
  };

  return <>{renderPanel("previous")}{renderPanel("next")}</>;
}