import {
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type ReactNode,
} from "react";
import { useQueryClient } from "@tanstack/react-query";
import { getEntry } from "@/api";
import { useSelection } from "@/hooks/useSelection";
import { useUISettingKey } from "@/hooks/useUISettings";
import { cn } from "@/lib/utils";
import { useMobileEntryNeighbors } from "./mobile-entry-neighbors";
import {
  getMobileGestureZoneAt,
  measureMobileGestureViewport,
  type MobileGestureZone,
} from "./mobile-gesture-zones";
import {
  MobileEntryPagerContext,
  type MobileEntryPagerController,
} from "./mobile-entry-pager-context";

export interface MobileEntryPagerPageState {
  /** 是否为当前激活的中心页（邻页为 false，不触发打开 / 已读 / AI 等自动副作用） */
  pageActive: boolean;
  /** 是否由「切上下篇」（左右滑动或页边预览）进入；决定 5 秒已读倒计时 */
  arrivedBySwitch: boolean;
}

export interface MobileEntryPagerProps {
  entryId: string;
  renderEntry: (id: string, state: MobileEntryPagerPageState) => ReactNode;
  /**
   * 详情页是否处于展示态（默认 true）。关闭详情后的离场动画期间正文仍会保留一会儿，
   * 此值会以 context.detailActive=false 通知正文：倒计时立即停止并隐藏，但滑入标记
   * 保持不清空，避免旧激活页被误判成初始打开而触发自动已读。
   */
  active?: boolean;
  /**
   * 仅文章视图正文传入：左 15% 手势区右滑跟手拖动返回，超过约 1/3 屏宽或短距离轻扫
   * 松手后完成关闭；未过阈值回弹复位；左区内向左滑忽略。
   * 不传时整屏都归滑动切篇区（其他视图正文不启用跟手返回，但仍可全宽左右滑动切篇）。
   */
  onBack?: () => void;
  /**
   * 左 15% 跟手返回的视觉回调（App 用它平移整个详情 section，露出下层列表）：
   * - offset 为详情页向右位移（px，1:1 跟手，范围 0..width）
   * - `durationMs > 0` 表示用过渡落到该 offset（回弹/提交收尾）；缺省或 0 表示无过渡跟手
   * - `offset === null` 清除内联 transform/transition
   */
  onBackDragOffset?: (offset: number | null, durationMs?: number) => void;
  className?: string;
}

type SwipeDirection = "previous" | "next";

interface PagerGesture {
  startX: number;
  startY: number;
  startAt: number;
  lastX: number;
  lastAt: number;
  velocity: number;
  /** 左区返回轻扫判定用：最近两帧位移/耗时 + 最后一帧方向（避免拖回时继承旧正向速度） */
  lastMoveDelta: number;
  lastMoveDuration: number;
  prevMoveDelta: number;
  prevMoveDuration: number;
  /** 起手时确认的手势分区：仅传入 onBack 时左 15% 归跟手返回，其余全宽归切篇 */
  zone: MobileGestureZone;
  startTarget: Element | null;
  mode: "pending" | "horizontal" | "back" | "ignore";
  dragging: boolean;
  lastDx: number;
  /** 起手时已存在的弹层；拖动中途出现新的弹层（菜单 / 对话框 / popover）要取消本次手势 */
  overlayAtStart: Element | null;
}

const AXIS_LOCK_PX = 8;
const LONG_PRESS_MS = 450;
const COMMIT_RATIO = 0.26;
/** 左 15% 右滑返回：距离阈值约 1/3 屏宽，或短距离快速轻扫 */
const BACK_COMMIT_RATIO = 1 / 3;
const FLICK_MIN_PX = 24;
const FLICK_MIN_VELOCITY = 0.45;
const STALL_MS = 90;
const SLIDE_DURATION_MS = 260;
const BACK_SETTLE_MS = 220;
const VERTICAL_SWITCH_MS = 280;
const SNAP_BACK_MS = 240;
const ANIMATION_FALLBACK_MS = 120;
const CLICK_SUPPRESS_MS = 350;
/** 到头继续拖的阻尼系数与最大露出比例（390 宽约最多露 101px） */
const RUBBER_BAND_RATIO = 0.45;
const RUBBER_BAND_MAX_RATIO = 0.26;
const SWIPE_EASE = "cubic-bezier(0.22, 0.61, 0.36, 1)";
const SWIPE_IGNORE_SELECTOR = [
  "input",
  "textarea",
  "select",
  "[contenteditable='true']",
  "video",
  "audio",
  "[role='dialog']",
  "[data-slot='sheet']",
  "[data-slot='popover']",
  "[data-overlay]",
  "[data-entry-peek-ignore]",
  "[data-mobile-swipe-ignore]",
].join(", ");

/** 起始目标是否位于某个「该方向还有滚动余量」的横向滚动容器内（代码块 / 表格 / 横向图片条）。 */
function findHorizontalScroller(
  target: Element | null,
  dx: number,
  boundary: HTMLElement,
): HTMLElement | null {
  let el: Element | null = target;
  while (el && el !== boundary) {
    if (el instanceof HTMLElement) {
      const overflowX = window.getComputedStyle(el).overflowX;
      if (
        (overflowX === "auto" || overflowX === "scroll") &&
        el.scrollWidth > el.clientWidth + 1
      ) {
        const remaining =
          dx < 0
            ? el.scrollWidth - el.clientWidth - el.scrollLeft
            : el.scrollLeft;
        if (remaining > 1) return el;
      }
    }
    el = el.parentElement;
  }
  return null;
}

const OVERLAY_SELECTOR = [
  "[role='dialog']",
  "[data-slot='sheet']",
  "[data-slot='popover']",
  "[data-overlay]",
].join(", ");

/** 当前文档里可见的弹层（忽略 hidden / display:none / aria-hidden 的占位节点）。 */
function findBlockingOverlay(): Element | null {
  if (typeof document === "undefined") return null;
  const nodes = Array.from(document.querySelectorAll(OVERLAY_SELECTOR));
  for (const node of nodes) {
    if (!(node instanceof HTMLElement)) continue;
    if (node.hidden || node.closest("[inert], [aria-hidden='true']")) continue;
    const style = window.getComputedStyle(node);
    if (style.display === "none" || style.visibility === "hidden") continue;
    return node;
  }
  return null;
}

/**
 * 移动端详情页 · 左右 / 上下滑动切换上下篇（无级跟手）。
 *
 * 轨道里按 `[上一篇, 当前篇, 下一篇]`（左→右）并排挂载真实正文页（存在的才挂），
 * 整轨用 `translate3d` 平移：左滑露出右侧的下一篇，右滑露出左侧的上一篇；拖动中直接改
 * track 的 style，1:1 跟手、不经过 React 帧；拖动中邻页原样可见，没有间隙、缩放或吸附刻度。
 * 到达首/尾继续拖时整页带阻尼位移、露出 `bg-background` 空白，松手回弹。松手超过阈值
 * 或轻扫后播放短过渡，结束后 `selectEntry` 更新选中与 URL；提交期间锁新手势，重排后
 * 无过渡归位，视觉连续。
 *
 * 邻页预热 `["entry", id]` 并保持挂载（key=entryId，React 复用 DOM），切回时不闪白、
 * 保留各自滚动位置。邻页 `inert`、`aria-hidden`、`pointer-events-none`，由
 * `pageActive=false` 门控全部自动副作用。
 *
 * 滑动切篇模式由 `mobileEntrySwipeMode` 决定：默认 `horizontal` 左右滑动切篇
 * （左滑下一篇、右滑上一篇）；`vertical` 时左右滑动切篇关闭（交给页边预览上下滑动切篇，
 * 邻页仍需挂载以供 `requestSiblingSwitch` 上下转场）。
 *
 * 手势按起手 localX 分区：仅传入 onBack 的文章正文启用左 15% 跟手返回区
 * （1:1 右移露出下层列表、可取消回弹，过约 1/3 屏宽或短轻扫松手才提交；左滑忽略），
 * 右侧 85% 做左右切篇；未传 onBack 的其他视图正文不启用返回区，整屏都归滑动切篇。
 */
export function MobileEntryPager({
  entryId,
  renderEntry,
  active = true,
  onBack,
  onBackDragOffset,
  className,
}: MobileEntryPagerProps) {
  const queryClient = useQueryClient();
  const { selectEntry } = useSelection();
  const reduceMotion = useUISettingKey("reduceMotion");
  const articlePushDirection = useUISettingKey("articlePushDirection");
  const swipeModeSetting = useUISettingKey("mobileEntrySwipeMode");
  // 脏值 / 未设置一律按默认「左右滑动」处理
  const horizontalSwipeEnabled = swipeModeSetting !== "vertical";
  const backZoneActive = typeof onBack === "function";
  const noMotion = Boolean(reduceMotion) || articlePushDirection === "none";

  const neighbors = useMobileEntryNeighbors(queryClient, entryId);
  const previousId = neighbors?.previous?.id;
  const nextId = neighbors?.next?.id;

  // 轨道页序（左→右）：上一篇、当前篇、下一篇。左滑露右侧 = next，右滑露左侧 = previous。
  // 两种滑动手势模式都要挂邻页：横向模式用于左右跟手，纵向模式用于页边预览的上下转场。
  const pages = useMemo(() => {
    const list: string[] = [];
    if (previousId) list.push(previousId);
    list.push(entryId);
    if (nextId) list.push(nextId);
    return list;
  }, [previousId, entryId, nextId]);

  const rootRef = useRef<HTMLDivElement>(null);
  const trackRef = useRef<HTMLDivElement>(null);
  const widthRef = useRef(0);
  const offsetRef = useRef(0);
  const pagesRef = useRef<string[]>(pages);
  const entryIdRef = useRef(entryId);
  const prevEntryIdRef = useRef(entryId);
  // 记录由切换动作进入的条目；用集合而不是单个 id，保证外部 entryId 尚未跟上时
  // 旧激活页不会短暂变成 arrivedBySwitch=false 而误触发“打开即已读”。
  const [arrivedIds, setArrivedIds] = useState<string[]>([]);
  const markArrived = useCallback((targetId: string) => {
    setArrivedIds((prev) =>
      prev.includes(targetId) ? prev : [...prev, targetId],
    );
  }, []);
  const animatingRef = useRef(false);
  const gestureRef = useRef<PagerGesture | null>(null);
  const cancelAnimationRef = useRef<(() => void) | null>(null);
  const [switching, setSwitching] = useState(false);
  const latestRef = useRef({
    selectEntry,
    previousId,
    nextId,
    noMotion,
    onBack,
    onBackDragOffset,
  });
  useLayoutEffect(() => {
    pagesRef.current = pages;
    entryIdRef.current = entryId;
    latestRef.current = {
      selectEntry,
      previousId,
      nextId,
      noMotion,
      onBack,
      onBackDragOffset,
    };
  });

  const measureWidth = useCallback(() => {
    const root = rootRef.current;
    const measured = root
      ? root.clientWidth || root.getBoundingClientRect().width
      : 0;
    const width = measured || window.innerWidth || 375;
    widthRef.current = width;
    return width;
  }, []);

  const applyOffset = useCallback((offset: number, transition: string) => {
    const track = trackRef.current;
    if (!track) return;
    offsetRef.current = offset;
    track.style.transition = transition;
    track.style.transform = `translate3d(${offset}px, 0, 0)`;
  }, []);

  // 预热相邻篇详情，拖动/滑入时邻页直接有真实内容
  useEffect(() => {
    const ids = [previousId, nextId].filter(
      (id): id is string => Boolean(id),
    );
    for (const id of ids) {
      void queryClient.prefetchQuery({
        queryKey: ["entry", id],
        queryFn: ({ signal }) => getEntry(id, signal),
        staleTime: 60_000,
      });
    }
  }, [queryClient, previousId, nextId]);

  // 每次轨道重排（entryId 或邻篇变化）都无过渡归位；同时清掉页级转场内联样式。
  // - 只在 entryId 真正变化时裁剪 arrivedIds：提交后外部 entryId 可能晚于邻篇列表更新，
  //   提前裁剪会把已提交目标删掉，目标页到达后变成 arrivedBySwitch=false 而误触发自动已读。
  // - 转场动画在途且只是邻篇重排时，保留动画与已提交目标，不 cancel / 不归位，避免
  //   selectEntry 永远不被调用；外部 entryId 变化或动画结束后再正常归位。
  const pageSignature = pages.join("\u0000");
  useLayoutEffect(() => {
    // 轨道重排 / 条目变化时，根节点的内联位移与过渡也必须复位，避免残留偏移
    const root = rootRef.current;
    if (root) {
      root.style.transition = "";
      root.style.transform = "";
    }
    const entryChanged = prevEntryIdRef.current !== entryId;
    prevEntryIdRef.current = entryId;
    if (animatingRef.current && !entryChanged) return;

    const cancel = cancelAnimationRef.current;
    cancelAnimationRef.current = null;
    if (cancel) cancel();
    animatingRef.current = false;
    setSwitching(false);
    if (entryChanged) {
      setArrivedIds((prev) => {
        if (prev.length === 0) return prev;
        if (prev.length === 1 && prev[0] === entryId) return prev;
        return prev.includes(entryId) ? [entryId] : [];
      });
    }
    const width = measureWidth();
    const index = pagesRef.current.indexOf(entryId);
    applyOffset(-(index < 0 ? 0 : index) * width, "none");
    const track = trackRef.current;
    if (!track) return;
    for (const child of Array.from(track.children)) {
      const el = child as HTMLElement;
      el.style.transition = "";
      el.style.transform = "";
    }
  }, [pageSignature, entryId, measureWidth, applyOffset]);

  // 旋屏 / 宽度变化时重新对齐中心页
  useEffect(() => {
    const root = rootRef.current;
    if (!root || typeof ResizeObserver === "undefined") return undefined;
    const observer = new ResizeObserver(() => {
      const nextWidth =
        root.clientWidth || root.getBoundingClientRect().width;
      if (!nextWidth || nextWidth === widthRef.current) return;
      widthRef.current = nextWidth;
      if (gestureRef.current || animatingRef.current) return;
      // 重新对齐时根节点保持基准位，清掉可能残留的内联位移/过渡
      root.style.transition = "";
      root.style.transform = "";
      const index = pagesRef.current.indexOf(entryIdRef.current);
      applyOffset(-(index < 0 ? 0 : index) * nextWidth, "none");
    });
    observer.observe(root);
    return () => observer.disconnect();
  }, [applyOffset]);

  useEffect(() => {
    const root = rootRef.current;
    if (!root) return undefined;

    let gesture: PagerGesture | null = null;
    gestureRef.current = null;
    const timers = new Set<number>();
    let clickBlocker: ((event: Event) => void) | null = null;
    let backResetTimerId: number | null = null;
    let backClosing = false;

    const later = (fn: () => void, ms: number) => {
      const id = window.setTimeout(() => {
        timers.delete(id);
        fn();
      }, ms);
      timers.add(id);
      return id;
    };
    const clearTimer = (id: number) => {
      if (!timers.has(id)) return;
      timers.delete(id);
      window.clearTimeout(id);
    };

    const setGesture = (next: PagerGesture | null) => {
      gesture = next;
      gestureRef.current = next;
    };

    const suppressNextClick = () => {
      if (clickBlocker) root.removeEventListener("click", clickBlocker, true);
      const blocker = (event: Event) => {
        event.preventDefault();
        event.stopPropagation();
      };
      clickBlocker = blocker;
      root.addEventListener("click", blocker, true);
      later(() => {
        root.removeEventListener("click", blocker, true);
        if (clickBlocker === blocker) clickBlocker = null;
      }, CLICK_SUPPRESS_MS);
    };

    const currentBaseOffset = (width: number) => {
      const index = pagesRef.current.indexOf(entryIdRef.current);
      return -(index < 0 ? 0 : index) * width;
    };

    /** 清理根节点可能残留的内联位移/过渡（返回提交、布局重排、卸载时统一复位） */
    const clearRootInlineStyle = () => {
      root.style.transition = "";
      root.style.transform = "";
    };

    const cancelBackResetTimer = () => {
      if (backResetTimerId !== null) {
        clearTimer(backResetTimerId);
        backResetTimerId = null;
      }
    };

    /** 左 15% 跟手返回：清除 App 详情 section 的拖动内联样式 */
    const resetBackDragVisual = () => {
      cancelBackResetTimer();
      latestRef.current.onBackDragOffset?.(null);
    };

    /** 左 15% 返回未过阈值 / 被取消：240ms 回弹到起点后清理内联样式，不关闭详情 */
    const settleBackSnap = () => {
      cancelBackResetTimer();
      if (latestRef.current.noMotion) {
        latestRef.current.onBackDragOffset?.(null);
        return;
      }
      latestRef.current.onBackDragOffset?.(0, SNAP_BACK_MS);
      backResetTimerId = later(() => {
        backResetTimerId = null;
        latestRef.current.onBackDragOffset?.(null);
      }, SNAP_BACK_MS);
    };

    /** 左 15% 返回过阈值：滑到一屏外（顺滑收尾）后调用 onBack 完成关闭 */
    const commitBack = (width: number) => {
      const onBack = latestRef.current.onBack;
      if (!onBack) {
        settleBackSnap();
        return;
      }
      cancelBackResetTimer();
      if (latestRef.current.noMotion) {
        latestRef.current.onBackDragOffset?.(null);
        onBack();
        return;
      }
      backClosing = true;
      latestRef.current.onBackDragOffset?.(width, BACK_SETTLE_MS);
      backResetTimerId = later(() => {
        backResetTimerId = null;
        backClosing = false;
        latestRef.current.onBackDragOffset?.(null);
        latestRef.current.onBack?.();
      }, BACK_SETTLE_MS);
    };

    const snapBack = () => {
      const width = measureWidth();
      const base = currentBaseOffset(width);
      if (latestRef.current.noMotion) {
        applyOffset(base, "none");
        return;
      }
      applyOffset(base, `transform ${SNAP_BACK_MS}ms ${SWIPE_EASE}`);
    };

    const finishCommit = (direction: SwipeDirection, targetId: string) => {
      const width = measureWidth();
      const base = currentBaseOffset(width);
      // 轨道页序 [prev?, current, next?]：next 在右（track 左移 -width 居中），prev 在左（+width）
      const targetOffset = base + (direction === "next" ? -width : width);
      if (latestRef.current.noMotion) {
        applyOffset(targetOffset, "none");
        markArrived(targetId);
        latestRef.current.selectEntry(targetId);
        return;
      }
      const track = trackRef.current;
      if (!track || Math.abs(offsetRef.current - targetOffset) < 0.5) {
        markArrived(targetId);
        latestRef.current.selectEntry(targetId);
        return;
      }
      animatingRef.current = true;
      setSwitching(true);
      let settled = false;
      const finish = () => {
        if (settled) return;
        settled = true;
        track.removeEventListener("transitionend", onTransitionEnd);
        clearTimer(fallbackId);
        cancelAnimationRef.current = null;
        animatingRef.current = false;
        markArrived(targetId);
        latestRef.current.selectEntry(targetId);
      };
      const onTransitionEnd = (event: TransitionEvent) => {
        if (event.target !== track || event.propertyName !== "transform")
          return;
        finish();
      };
      const fallbackId = later(
        finish,
        SLIDE_DURATION_MS + ANIMATION_FALLBACK_MS,
      );
      cancelAnimationRef.current = () => {
        if (settled) return;
        settled = true;
        track.removeEventListener("transitionend", onTransitionEnd);
        clearTimer(fallbackId);
        animatingRef.current = false;
      };
      track.addEventListener("transitionend", onTransitionEnd);
      track.style.transition = `transform ${SLIDE_DURATION_MS}ms ${SWIPE_EASE}`;
      // 强制一次样式计算，保证从当前跟手位置开始过渡
      void track.offsetWidth;
      applyOffset(targetOffset, `transform ${SLIDE_DURATION_MS}ms ${SWIPE_EASE}`);
    };

    const cancelGesture = () => {
      const g = gesture;
      setGesture(null);
      if (g?.mode === "back" && g.dragging) {
        settleBackSnap();
      } else if (g?.mode === "horizontal" && g.dragging) {
        snapBack();
      }
    };

    const onTouchStart = (event: TouchEvent) => {
      if (animatingRef.current || backClosing) {
        setGesture(null);
        return;
      }
      if (event.touches.length !== 1) {
        cancelGesture();
        return;
      }
      const target = event.target as Element | null;
      if (target?.closest(SWIPE_IGNORE_SELECTOR)) {
        setGesture(null);
        return;
      }
      const selection = window.getSelection?.();
      if (selection && selection.toString().length > 0) {
        setGesture(null);
        return;
      }
      const touch = event.touches[0];
      if (!touch) return;
      // 上一次回弹尚未收尾时重新起手：立即落回原位，避免残留偏移干扰新手势
      if (backResetTimerId !== null) {
        resetBackDragVisual();
      }
      const now = performance.now();
      const zone = getMobileGestureZoneAt(
        touch.clientX,
        measureMobileGestureViewport(root),
        latestRef.current.onBack != null,
      );
      setGesture({
        zone,
        startX: touch.clientX,
        startY: touch.clientY,
        startAt: now,
        lastX: touch.clientX,
        lastAt: now,
        velocity: 0,
        lastMoveDelta: 0,
        lastMoveDuration: 0,
        prevMoveDelta: 0,
        prevMoveDuration: 0,
        startTarget: target,
        mode: "pending",
        dragging: false,
        lastDx: 0,
        overlayAtStart: findBlockingOverlay(),
      });
    };

    const onTouchMove = (event: TouchEvent) => {
      const g = gesture;
      if (!g) return;
      if (event.touches.length !== 1) {
        cancelGesture();
        return;
      }
      // 拖动中途弹出菜单 / 对话框 / popover：取消本次手势，已拖动则松手回弹
      const overlay = findBlockingOverlay();
      if (overlay && overlay !== g.overlayAtStart) {
        cancelGesture();
        return;
      }
      const touch = event.touches[0];
      if (!touch) return;
      const now = performance.now();
      const dx = touch.clientX - g.startX;
      const dy = touch.clientY - g.startY;

      if (g.mode === "pending") {
        if (Math.abs(dx) < AXIS_LOCK_PX && Math.abs(dy) < AXIS_LOCK_PX) return;
        if (now - g.startAt > LONG_PRESS_MS) {
          g.mode = "ignore";
          return;
        }
        const selection = window.getSelection?.();
        if (selection && selection.toString().length > 0) {
          g.mode = "ignore";
          return;
        }
        // 竖向滚动优先：纵向意图交还原生滚动，不 preventDefault
        if (Math.abs(dy) >= Math.abs(dx)) {
          g.mode = "ignore";
          return;
        }
        if (Math.abs(dx) < AXIS_LOCK_PX) return;
        // 横向可滚动容器优先：即使起手在左返回区，也先交给原生横滚
        if (findHorizontalScroller(g.startTarget, dx, root)) {
          g.mode = "ignore";
          return;
        }
        if (g.zone === "back") {
          // 左 15% 区：系统语义只响应右滑返回；左滑忽略，未传 onBack 也忽略
          if (dx <= 0 || !latestRef.current.onBack) {
            g.mode = "ignore";
            return;
          }
          g.mode = "back";
        } else {
          if (!horizontalSwipeEnabled) {
            g.mode = "ignore";
            return;
          }
          g.mode = "horizontal";
        }
      }

      if (g.mode !== "horizontal" && g.mode !== "back") return;
      if (event.cancelable) event.preventDefault();

      const dt = Math.max(1, now - g.lastAt);
      const moveDelta = touch.clientX - g.lastX;
      const rawVelocity = moveDelta / dt;
      g.prevMoveDelta = g.lastMoveDelta;
      g.prevMoveDuration = g.lastMoveDuration;
      g.lastMoveDelta = moveDelta;
      g.lastMoveDuration = dt;
      g.velocity =
        g.velocity === 0 ? rawVelocity : g.velocity * 0.55 + rawVelocity * 0.45;
      g.lastX = touch.clientX;
      g.lastAt = now;
      g.lastDx = dx;

      const width = measureWidth();
      if (g.mode === "back") {
        // 跟手返回：详情页 1:1 随手指右移（最多一屏宽），拖回起点附近归 0 可取消
        const offset = Math.max(0, Math.min(width, dx));
        g.dragging = true;
        latestRef.current.onBackDragOffset?.(offset, 0);
        return;
      }

      // 方向语义：左滑（dx<0）露出右侧 = 下一篇，右滑（dx>0）露出左侧 = 上一篇
      const direction: SwipeDirection = dx < 0 ? "next" : "previous";
      const hasNeighbor =
        direction === "next"
          ? Boolean(latestRef.current.nextId)
          : Boolean(latestRef.current.previousId);
      let trackOffset: number;
      if (hasNeighbor) {
        trackOffset = Math.max(-width, Math.min(width, dx));
      } else {
        const damped = Math.min(
          Math.abs(dx) * RUBBER_BAND_RATIO,
          width * RUBBER_BAND_MAX_RATIO,
        );
        trackOffset = Math.sign(dx) * damped;
      }
      g.dragging = true;
      applyOffset(currentBaseOffset(width) + trackOffset, "none");
    };

    const onTouchEnd = () => {
      const g = gesture;
      if (!g) return;
      // 松手瞬间若刚弹出菜单 / 对话框，同样取消本次拖动并回弹，不提交切换
      const overlay = findBlockingOverlay();
      if (overlay && overlay !== g.overlayAtStart) {
        cancelGesture();
        return;
      }
      if (
        (g.mode !== "horizontal" && g.mode !== "back") ||
        !g.dragging
      ) {
        setGesture(null);
        return;
      }
      const now = performance.now();
      const stalled = now - g.lastAt > STALL_MS;
      const velocity = stalled ? 0 : g.velocity;
      const dx = g.lastDx;
      const width = measureWidth();
      suppressNextClick();
      setGesture(null);
      if (g.mode === "back") {
        // 约 1/3 屏宽，或短距离快速轻扫，才提交关闭；否则回弹复位、不关闭。
        // 轻扫速度取最近两帧净位移/耗时，且最后一帧必须仍向右，避免拖回起点附近
        // 时继承旧的正向速度或单帧抖动被误判为轻扫
        const recentMoveMs = g.lastMoveDuration + g.prevMoveDuration;
        const backVelocity =
          stalled || recentMoveMs <= 0 || g.lastMoveDelta <= 0
            ? 0
            : (g.lastMoveDelta + g.prevMoveDelta) / recentMoveMs;
        const passedDistance = dx >= width * BACK_COMMIT_RATIO;
        const flicked =
          dx >= FLICK_MIN_PX && backVelocity >= FLICK_MIN_VELOCITY;
        if (dx > 0 && (passedDistance || flicked)) {
          commitBack(width);
        } else {
          settleBackSnap();
        }
        return;
      }
      const direction: SwipeDirection = dx < 0 ? "next" : "previous";
      const targetId =
        direction === "next"
          ? latestRef.current.nextId
          : latestRef.current.previousId;
      const directionalVelocity = dx < 0 ? -velocity : velocity;
      const passedDistance = Math.abs(dx) >= width * COMMIT_RATIO;
      const flicked =
        Math.abs(dx) >= FLICK_MIN_PX &&
        directionalVelocity >= FLICK_MIN_VELOCITY;
      if (targetId && (passedDistance || flicked)) {
        finishCommit(direction, targetId);
      } else {
        snapBack();
      }
    };

    const onTouchCancel = () => {
      cancelGesture();
    };

    root.addEventListener("touchstart", onTouchStart, { passive: true });
    root.addEventListener("touchmove", onTouchMove, { passive: false });
    root.addEventListener("touchend", onTouchEnd, { passive: true });
    root.addEventListener("touchcancel", onTouchCancel, { passive: true });

    return () => {
      gesture = null;
      gestureRef.current = null;
      backClosing = false;
      // 卸载 / 重挂时清掉 App 详情 section 的跟手 inline transform
      resetBackDragVisual();
      for (const id of timers) window.clearTimeout(id);
      timers.clear();
      clearRootInlineStyle();
      if (clickBlocker) root.removeEventListener("click", clickBlocker, true);
      const cancelAnimation = cancelAnimationRef.current;
      cancelAnimationRef.current = null;
      if (cancelAnimation) cancelAnimation();
      root.removeEventListener("touchstart", onTouchStart);
      root.removeEventListener("touchmove", onTouchMove);
      root.removeEventListener("touchend", onTouchEnd);
      root.removeEventListener("touchcancel", onTouchCancel);
    };
  }, [measureWidth, applyOffset, markArrived, horizontalSwipeEnabled]);

  /**
   * 页边预览松手切上下篇：方向语义不变（下拉上一篇从顶落下 / 上拉下一篇从底升起），与横向
   * 页序（`[prev?, current, next?]`）无关——按目标页相对当前页的列差临时横向对齐到
   * 中心，再只随 Y 整屏过渡；结束后 selectEntry 并标记「滑入」。
   */
  const requestSiblingSwitch = useCallback(
    (direction: SwipeDirection): boolean => {
      const targetId =
        direction === "next"
          ? latestRef.current.nextId
          : latestRef.current.previousId;
      if (!targetId) return false;
      if (animatingRef.current) return true;
      const currentId = entryIdRef.current;
      const pagesNow = pagesRef.current;
      const currentIndex = pagesNow.indexOf(currentId);
      const targetIndex = pagesNow.indexOf(targetId);
      const track = trackRef.current;
      if (
        latestRef.current.noMotion ||
        !track ||
        currentIndex < 0 ||
        targetIndex < 0
      ) {
        markArrived(targetId);
        latestRef.current.selectEntry(targetId);
        return true;
      }
      const pageEls = Array.from(track.children) as HTMLElement[];
      const currentEl = pageEls.find(
        (el) => el.dataset.mobilePagerPage === currentId,
      );
      const targetEl = pageEls.find(
        (el) => el.dataset.mobilePagerPage === targetId,
      );
      if (!currentEl || !targetEl) {
        markArrived(targetId);
        latestRef.current.selectEntry(targetId);
        return true;
      }
      const width = widthRef.current || measureWidth();
      // 按当前页序把目标页横向偏移到中心（page order: prev 在左、next 在右；列差公式通用）
      const centerDelta = (currentIndex - targetIndex) * width;
      const enterFrom = direction === "previous" ? "-100%" : "100%";
      const exitTo = direction === "previous" ? "100%" : "-100%";
      animatingRef.current = true;
      setSwitching(true);
      let settled = false;
      let fallbackId = 0;
      const cleanup = () => {
        targetEl.removeEventListener("transitionend", onTransitionEnd);
        window.clearTimeout(fallbackId);
        cancelAnimationRef.current = null;
      };
      const finish = () => {
        if (settled) return;
        settled = true;
        cleanup();
        animatingRef.current = false;
        markArrived(targetId);
        latestRef.current.selectEntry(targetId);
      };
      const onTransitionEnd = (event: TransitionEvent) => {
        if (event.target !== targetEl || event.propertyName !== "transform")
          return;
        finish();
      };
      cancelAnimationRef.current = () => {
        if (settled) return;
        settled = true;
        cleanup();
        animatingRef.current = false;
      };
      targetEl.addEventListener("transitionend", onTransitionEnd);
      currentEl.style.transition = "none";
      currentEl.style.transform = "translate3d(0, 0, 0)";
      targetEl.style.transition = "none";
      targetEl.style.transform = `translate3d(${centerDelta}px, ${enterFrom}, 0)`;
      // 强制一次样式计算，保证从起始位置开始过渡
      void targetEl.offsetWidth;
      const transition = `transform ${VERTICAL_SWITCH_MS}ms ${SWIPE_EASE}`;
      currentEl.style.transition = transition;
      targetEl.style.transition = transition;
      currentEl.style.transform = `translate3d(0, ${exitTo}, 0)`;
      // 目标页保持横向对齐中心（centerDelta），只沿 Y 整屏推入，避免斜向滑出屏幕；
      // selectEntry 后由 layout effect 清掉内联样式并按新页序归位，视觉连续。
      targetEl.style.transform = `translate3d(${centerDelta}px, 0, 0)`;
      fallbackId = window.setTimeout(
        finish,
        VERTICAL_SWITCH_MS + ANIMATION_FALLBACK_MS,
      );
      return true;
    },
    [measureWidth, markArrived],
  );

  const controller = useMemo<MobileEntryPagerController>(
    () => ({
      requestSiblingSwitch,
      switching,
      detailActive: active,
      backZoneActive,
    }),
    [requestSiblingSwitch, switching, active, backZoneActive],
  );

  return (
    <MobileEntryPagerContext.Provider value={controller}>
      <div
        ref={rootRef}
        data-mobile-entry-pager="true"
        className={cn(
          "relative h-full min-h-0 w-full overflow-hidden overscroll-x-none bg-background",
          className,
        )}
      >
        <div
          ref={trackRef}
          data-mobile-pager-track="true"
          data-switching={switching ? "true" : "false"}
          className={cn(
            "flex h-full w-full will-change-transform",
            // 转场期间锁住整轨交互，避免旧页被点、被再次拖动或拉出页边预览
            switching && "pointer-events-none",
          )}
        >
          {pages.map((id) => {
            const pageActive = id === entryId;
            const arrivedBySwitch =
              pageActive && arrivedIds.includes(id);
            return (
              <div
                key={id}
                data-mobile-pager-page={id}
                data-active={pageActive ? "true" : "false"}
                aria-hidden={pageActive ? undefined : true}
                inert={pageActive ? undefined : true}
                className={cn(
                  "relative h-full w-full shrink-0",
                  !pageActive && "pointer-events-none select-none",
                )}
              >
                {renderEntry(id, { pageActive, arrivedBySwitch })}
              </div>
            );
          })}
        </div>
      </div>
    </MobileEntryPagerContext.Provider>
  );
}