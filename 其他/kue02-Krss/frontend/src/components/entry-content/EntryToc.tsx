import {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type CSSProperties,
  type PointerEvent as ReactPointerEvent,
  type WheelEvent as ReactWheelEvent,
} from "react";
import { createPortal } from "react-dom";
import { AnimatePresence, motion } from "framer-motion";
import { useTranslation } from "react-i18next";
import { ListTree, Minus, Pin, X } from "lucide-react";
import { cn } from "@/lib/utils";

interface TocItem {
  id: string;
  text: string;
  level: number;
}

/** 目录贴哪一侧 */
type TocSide = "left" | "right";

interface EntryTocProps {
  /** 正文的滚动容器；目录从它里面找标题 */
  scrollNode?: HTMLDivElement | null;
  /** 换条目时重算 */
  entryId?: string | null;
  /** 移动端：右缘 44px 热区入口 + 全高目录抽屉（桌面保持悬浮条/面板） */
  isMobile?: boolean;
  /** 内联合列：目录锚定屏幕右侧而不是文章中心（沿用旧的边缘悬停探头） */
  fixedInline?: boolean;
  /** 桌面悬浮目录：贴左还是贴右（来自 shared 设置） */
  tocSide?: TocSide;
  /** 桌面：进入文章时是否默认展开为悬浮面板（true）/ 收起为目录条（false） */
  tocDefaultExpanded?: boolean;
  /** 桌面：目录条 / 面板的垂直位置比例 0–1 */
  tocOffsetY?: number;
  /** 桌面：是否已固定（固定后正文让位，由 EntryContent 负责） */
  tocPinned?: boolean;
  /**
   * 桌面：拖动结束 / 固定切换时回写偏好。
   * 嵌入或通知场景可能不传，组件内用空实现兜底。
   */
  onTocChange?: (next: {
    side?: TocSide;
    offsetY?: number;
    pinned?: boolean;
  }) => void;
  /**
   * 桌面：展开 / 收起状态变化回调（true=展开悬浮面板，false=收起成目录条）。
   * 供 EntryContent 决定「固定态正文是否让位」——只有真正展开时才留白。
   */
  onExpandedChange?: (expanded: boolean) => void;
}

/** 标题离顶部留出的距离（正文顶部有留白，跳过去别贴边） */
const SCROLL_MARGIN_TOP = 72;
/** 目录条可见竖条宽（对齐 5174 的 w-1.5=6px） */
const BAR_PILL_WIDTH = 6;
/** 目录条可抓取热区宽 / 高（px）；透明加宽便于按住拖动，拖动吸附按热区尺寸夹在正文区内 */
const BAR_WIDTH = 14;
const BAR_HEIGHT = 112;
/** 悬浮面板宽度（对齐 5174 的 w-56=224px） */
const PANEL_WIDTH = 224;
/** 落点离边缘的距离（对齐草图 MARGIN=10） */
const EDGE_GAP = 10;
/** 拖动吸附参考线离边缘的距离（对齐草图 MARGIN/2=5） */
const GUIDE_INSET = 5;
/** 桌面：边缘 hover 感应带宽度（贯穿上下），也是目录显隐的触发区 */
const HOVER_BAND = 24;
/** 纵向吸附：指针中心距候选（上 / 中 / 下）多近时吸附（对齐草图 SNAP_Y=56） */
const SNAP_Y = 56;

function clamp(value: number, min: number, max: number): number {
  if (max < min) return min;
  return Math.min(max, Math.max(min, value));
}

function clamp01(value: number): number {
  return Number.isFinite(value) ? clamp(value, 0, 1) : 0.5;
}

interface PressState {
  kind: "bar" | "panel";
  pointerId: number;
  rect: DOMRect;
  grabDX: number;
  grabDY: number;
  elW: number;
  elH: number;
  startX: number;
  startY: number;
  moved: boolean;
  /** 解绑本次拖动的 window 监听并释放指针捕获（end/cancel/卸载都走它） */
  detach: () => void;
}

/**
 * 正文旁的目录。
 *
 * 桌面第三栏（非 isMobile、非 fixedInline）：正文边缘一条贯穿上下的 hover 感应带，
 * 鼠标移入即显示「细目录条 + 悬浮面板」，移出隐藏（常显 / 固定 / 拖动中保持显示）。
 * 目录条与面板标题行按下即可直接拖动（无需长按），拖动时显示左右吸附线、纵向候选线
 * 与 ghost 预览框，松手吸附左右并按 tocOffsetY 写回；未移动松手视为单击（转为常显）。
 * 面板可固定（固定后正文让位，让位在 EntryContent 层做）。
 * 移动端：右缘热区 + 全屏抽屉（抽屉贴边方向跟随 tocSide）。
 * 内联合列 / 通知等 fixedInline：沿用旧的边缘悬停探头，避免影响通知视图。
 */
export function EntryToc({
  scrollNode,
  entryId,
  isMobile = false,
  fixedInline = false,
  tocSide = "right",
  tocDefaultExpanded = false,
  tocOffsetY = 0.5,
  tocPinned = false,
  onTocChange,
  onExpandedChange,
}: EntryTocProps) {
  const { t } = useTranslation();
  const [items, setItems] = useState<TocItem[]>([]);
  const [activeId, setActiveId] = useState<string | null>(null);
  const [mobileOpen, setMobileOpen] = useState(false);

  // —— 移动端长按拖动：长按约 300ms 抓起竖轨，松手改左右侧与上下位置 ——
  const [mobileDragging, setMobileDragging] = useState(false);
  const [mobileDragPos, setMobileDragPos] = useState<{ x: number; y: number } | null>(
    null,
  );
  const [mobileDragSide, setMobileDragSide] = useState<TocSide>(tocSide);
  // 拖动结束后浏览器可能补发一个 click，用时间戳把它与「真正的短按」区分开，
  // 避免用一个只置不清的布尔标记把下一次正常点击也吞掉。
  const lastMobileDragAtRef = useRef(0);
  const mobilePressRef = useRef<{
    timer: number;
    pointerId: number;
    startX: number;
    startY: number;
    longPressed: boolean;
    detach: () => void;
  } | null>(null);

  // —— 桌面悬浮目录的交互状态 ——
  const [expanded, setExpanded] = useState<boolean>(Boolean(tocDefaultExpanded || tocPinned));
  const [side, setSide] = useState<TocSide>(tocSide);
  const [offsetY, setOffsetY] = useState<number>(clamp01(tocOffsetY));
  const [pinned, setPinned] = useState<boolean>(tocPinned);
  // 鼠标是否停留在边缘感应带（临时显示；常显 / 固定 / 拖动时不依赖它）
  const [hovering, setHovering] = useState(false);
  const [dragPos, setDragPos] = useState<{ x: number; y: number } | null>(null);
  const [dragKind, setDragKind] = useState<"bar" | "panel" | null>(null);
  const [dragSize, setDragSize] = useState<{ width: number; height: number }>({
    width: BAR_WIDTH,
    height: BAR_HEIGHT,
  });
  const [dragging, setDragging] = useState(false);
  // 锚定位置用的实测尺寸：容器与当前元素高度，按实际高度夹取中心点，避免贴边溢出
  const [layout, setLayout] = useState<{ width: number; height: number }>({
    width: 0,
    height: 0,
  });
  const [barHeight, setBarHeight] = useState(BAR_HEIGHT);
  const [panelHeight, setPanelHeight] = useState(0);
  const rootRef = useRef<HTMLDivElement>(null);
  const barRef = useRef<HTMLButtonElement>(null);
  const panelRef = useRef<HTMLDivElement>(null);
  const pressRef = useRef<PressState | null>(null);
  // 拖动后浏览器还会补一个 click，吞掉它，别让拖动被误判成「展开/收起」
  const suppressClickRef = useRef(false);

  // 设置值由外部受控，切换设备/改设置时同步回本地状态
  useEffect(() => {
    setSide(tocSide);
  }, [tocSide]);
  useEffect(() => {
    setOffsetY(clamp01(tocOffsetY));
  }, [tocOffsetY]);
  useEffect(() => {
    setPinned(Boolean(tocPinned));
  }, [tocPinned]);
  // 受控的默认展开 / 固定变化时同步内部展开态（与 EntryContent 的让位状态保持一致）
  useEffect(() => {
    setExpanded(Boolean(tocDefaultExpanded || tocPinned));
  }, [tocDefaultExpanded, tocPinned]);
  // 恢复「已固定」偏好时，通知 EntryContent 让位（固定必然是展开态）
  useEffect(() => {
    if (tocPinned) onExpandedChange?.(true);
  }, [tocPinned, onExpandedChange]);

  // 卸载时若正处在拖动中，解绑 window 监听并释放指针捕获，避免监听泄漏与对已卸载组件 setState
  useEffect(() => {
    return () => {
      const state = pressRef.current;
      if (state) {
        state.detach();
        pressRef.current = null;
      }
    };
  }, []);

  // 量容器与当前元素的高度，锚定时按实际高度夹取中心点；展开/收起、内容变化、尺寸变化都重算
  useEffect(() => {
    const root = rootRef.current;
    if (!root) return undefined;
    const measure = () => {
      const rect = root.getBoundingClientRect();
      setLayout((prev) =>
        prev.width === rect.width && prev.height === rect.height
          ? prev
          : { width: rect.width, height: rect.height },
      );
      const barEl = barRef.current;
      if (barEl) {
        const h = barEl.offsetHeight || barEl.getBoundingClientRect().height;
        if (h > 0) setBarHeight((prev) => (prev === h ? prev : h));
      }
      const panelEl = panelRef.current;
      if (panelEl) {
        const h = panelEl.offsetHeight || panelEl.getBoundingClientRect().height;
        if (h > 0) setPanelHeight((prev) => (prev === h ? prev : h));
      }
    };
    measure();
    const raf = requestAnimationFrame(measure);
    let observer: ResizeObserver | null = null;
    if (typeof ResizeObserver !== "undefined") {
      observer = new ResizeObserver(measure);
      observer.observe(root);
      if (barRef.current) observer.observe(barRef.current);
      if (panelRef.current) observer.observe(panelRef.current);
    }
    window.addEventListener("resize", measure);
    return () => {
      cancelAnimationFrame(raf);
      if (observer) observer.disconnect();
      window.removeEventListener("resize", measure);
    };
  }, [expanded, hovering, items.length, pinned, dragging]);

  // 移动端抽屉打开时锁背景滚动，和 MobileActionSheet 同一口径。
  useEffect(() => {
    if (!isMobile || !mobileOpen) return;
    const root = document.documentElement;
    const previousOverflow = root.style.overflow;
    root.style.overflow = "hidden";
    const onKeyDown = (event: KeyboardEvent) => {
      if (event.key === "Escape") setMobileOpen(false);
    };
    window.addEventListener("keydown", onKeyDown);
    return () => {
      window.removeEventListener("keydown", onKeyDown);
      root.style.overflow = previousOverflow;
    };
  }, [isMobile, mobileOpen]);

  // 移动端长按拖动：卸载时清掉计时器与全局监听，避免泄漏 / 卡在拖动态
  useEffect(() => {
    return () => {
      const press = mobilePressRef.current;
      if (press) {
        window.clearTimeout(press.timer);
        press.detach();
        mobilePressRef.current = null;
      }
    };
  }, []);

  const signatureRef = useRef("");
  // id → 标题元素：跳转/高亮直接查这张表，避免用 CSS.escape（jsdom 里没有这个 API）
  const elementsRef = useRef<Map<string, HTMLElement>>(new Map());

  // 收集正文里的标题（正文是异步渲染的：翻译/Readability 切换都会换一批节点）
  useEffect(() => {
    if (!scrollNode) {
      signatureRef.current = "";
      setItems([]);
      return;
    }

    let frame = 0;
    const collect = () => {
      const scope = scrollNode.querySelector<HTMLElement>(".entry-content");
      if (!scope) {
        if (signatureRef.current !== "") {
          signatureRef.current = "";
          setItems([]);
        }
        return;
      }

      // 只取「标题（文章 h1）+ 正文里的小标题」，界面自带的块（AI 摘要等）不算
      const headerTitle = scope.querySelector<HTMLElement>("header h1");
      const contentHeadings = Array.from(
        scope.querySelectorAll<HTMLElement>(".prose h1, .prose h2, .prose h3, .prose h4"),
      );
      const headings = [headerTitle, ...contentHeadings].filter(
        (el): el is HTMLElement => !!el && (el.textContent ?? "").trim().length > 0,
      );

      const seen = new Set<Element>();
      const next: TocItem[] = [];
      const elements = new Map<string, HTMLElement>();
      for (const el of headings) {
        if (seen.has(el)) continue;
        seen.add(el);

        const id = el.id || `entry-toc-${next.length}`;
        if (!el.id) el.id = id;
        if (!el.style.scrollMarginTop) {
          el.style.scrollMarginTop = `${SCROLL_MARGIN_TOP}px`;
        }
        elements.set(id, el);
        next.push({
          id,
          text: (el.textContent ?? "").trim(),
          level: Number(el.tagName.slice(1)) || 2,
        });
      }
      elementsRef.current = elements;

      const signature = next.map((item) => `${item.id}:${item.text}`).join("|");
      if (signature === signatureRef.current) return;
      signatureRef.current = signature;
      setItems(next);
    };

    const schedule = () => {
      if (frame) return;
      frame = requestAnimationFrame(() => {
        frame = 0;
        collect();
      });
    };

    schedule();
    const observer = new MutationObserver(schedule);
    observer.observe(scrollNode, { childList: true, subtree: true });

    return () => {
      if (frame) cancelAnimationFrame(frame);
      observer.disconnect();
    };
  }, [entryId, scrollNode]);

  // 当前读到哪一节（取最后一个已滚过顶部的标题）
  useEffect(() => {
    if (!scrollNode || items.length === 0) {
      setActiveId(null);
      return;
    }

    const handleScroll = () => {
      const viewportTop = scrollNode.getBoundingClientRect().top;
      // 容差：跳转后目标标题正好停在 SCROLL_MARGIN_TOP 处，严格相等会差一两像素
      const threshold = SCROLL_MARGIN_TOP + 12;
      let current: string | null = null;
      for (const item of items) {
        const el = elementsRef.current.get(item.id);
        if (!el) continue;
        if (el.getBoundingClientRect().top - viewportTop <= threshold) {
          current = item.id;
        } else {
          break;
        }
      }
      setActiveId(current ?? items[0]?.id ?? null);
    };

    handleScroll();
    scrollNode.addEventListener("scroll", handleScroll, { passive: true });
    return () => scrollNode.removeEventListener("scroll", handleScroll);
  }, [items, scrollNode]);

  const handleJump = useCallback(
    (id: string) => {
      if (!scrollNode) return;
      const el = elementsRef.current.get(id);
      if (!el) return;

      // 直接在滚动容器上算目标位置：容器是嵌套的，scrollIntoView 不一定听使唤
      const target =
        scrollNode.scrollTop +
        (el.getBoundingClientRect().top - scrollNode.getBoundingClientRect().top) -
        SCROLL_MARGIN_TOP;

      scrollNode.scrollTo({ top: Math.max(0, target), behavior: "smooth" });
      // 平滑滚动结束时不一定还有 scroll 事件，先把高亮给到刚点的这一节
      setActiveId(id);
    },
    [scrollNode],
  );

  const minLevel = useMemo(
    () => items.reduce((min, item) => Math.min(min, item.level), 6),
    [items],
  );

  // —— 拖动（按下即可拖，无需长按；松手吸附左右 + 纵向候选上/中/下） ——

  /** 纵向候选中心：上 / 中 / 下（返回的是元素中心 y，按元素高度与正文高度算） */
  function verticalCandidates(height: number, elHeight: number): number[] {
    if (height <= 0) return [];
    const minY = elHeight / 2 + EDGE_GAP;
    const maxY = height - elHeight / 2 - EDGE_GAP;
    const midY = height / 2;
    return [minY, midY, maxY];
  }

  function handlePointerMove(event: PointerEvent) {
    const state = pressRef.current;
    if (!state) return;
    // 只认发起这次拖动的那根指针，别被其它手指/鼠标事件误带走
    if (event.pointerId !== state.pointerId) return;
    const dx = event.clientX - state.startX;
    const dy = event.clientY - state.startY;
    // 移动超过约 3px 才真正跟随（区分单击与拖动）
    if (!state.moved) {
      if (Math.hypot(dx, dy) <= 3) return;
      state.moved = true;
      suppressClickRef.current = true;
    }
    const { rect } = state;
    const minX = state.elW / 2 + 4;
    const maxX = rect.width - state.elW / 2 - 4;
    const minY = state.elH / 2 + 4;
    const maxY = rect.height - state.elH / 2 - 4;
    const x = clamp(event.clientX - rect.left - state.grabDX, minX, maxX);
    const y = clamp(event.clientY - rect.top - state.grabDY, minY, maxY);
    setDragPos({ x, y });
  }

  function endPress(event: PointerEvent) {
    const state = pressRef.current;
    if (!state) return;
    if (event.pointerId !== state.pointerId) return;
    state.detach();
    pressRef.current = null;
    setDragging(false);
    setDragPos(null);
    setDragKind(null);

    if (!state.moved) {
      // 没拖动 = 单击：转为常显（hover 只是临时显示）
      suppressClickRef.current = true;
      changeExpanded(true);
      return;
    }

    // 拖动结束：吸附到最近的左/右边缘 + 纵向候选；写回比例
    suppressClickRef.current = true;
    const { rect } = state;
    if (rect.width <= 0 || rect.height <= 0) return;
    const minX = state.elW / 2 + 4;
    const maxX = rect.width - state.elW / 2 - 4;
    const minY = state.elH / 2 + 4;
    const maxY = rect.height - state.elH / 2 - 4;
    const x = clamp(event.clientX - rect.left - state.grabDX, minX, maxX);
    const y = clamp(event.clientY - rect.top - state.grabDY, minY, maxY);
    const nextSide: TocSide = x < rect.width / 2 ? "left" : "right";
    let snappedY = y;
    let bestD = SNAP_Y;
    for (const candidate of verticalCandidates(rect.height, state.elH)) {
      const d = Math.abs(y - candidate);
      if (d <= bestD) {
        bestD = d;
        snappedY = candidate;
      }
    }
    const nextOffsetY = clamp01(snappedY / rect.height);
    setSide(nextSide);
    setOffsetY(nextOffsetY);
    onTocChange?.({ side: nextSide, offsetY: nextOffsetY });
    // 松手若停在边缘附近就保持可见，否则随 hover 消失
    const nearEdge =
      nextSide === "left"
        ? event.clientX - rect.left <= HOVER_BAND + 8
        : rect.right - event.clientX <= HOVER_BAND + 8;
    setHovering(nearEdge);
  }

  // 边缘感应带是绝对定位的覆盖层，祖先里未必有滚动节点（嵌入式阅读栏传给 TOC 的 scrollNode 是 null），
  // 所以拿不到可滚节点时，从 TOC 根逐层往上、在每层容器里找真正能滚的元素，把滚轮转发给它，
  // 避免右侧那条 24px 感应带变成「鼠标贴着边就滚不动」的死区。
  function resolveScrollNode(): HTMLElement | null {
    if (scrollNode && scrollNode.scrollHeight > scrollNode.clientHeight + 20) return scrollNode;
    const root = rootRef.current;
    if (!root) return scrollNode ?? null;
    let scope: HTMLElement | null = root.parentElement;
    while (scope && scope !== document.documentElement) {
      const cand = Array.from(scope.querySelectorAll<HTMLElement>("*")).find((el) => {
        if (root.contains(el)) return false;
        const cs = getComputedStyle(el);
        const canScrollY =
          cs.overflowY === "auto" || cs.overflowY === "scroll" || cs.overflowY === "overlay";
        return canScrollY && el.scrollHeight > el.clientHeight + 20;
      });
      if (cand) return cand;
      scope = scope.parentElement;
    }
    return scrollNode ?? null;
  }

  // 滚轮转发给正文滚动容器（覆盖层祖先无可滚元素，原生不会滚，故自己滚即可）
  function handleBandWheel(event: ReactWheelEvent<HTMLDivElement>) {
    const node = resolveScrollNode();
    if (!node) return;
    const unit = event.deltaMode === 1 ? 16 : event.deltaMode === 2 ? node.clientHeight : 1;
    node.scrollTop += event.deltaY * unit;
  }

  function cancelPress() {
    const state = pressRef.current;
    if (!state) return;
    state.detach();
    pressRef.current = null;
    suppressClickRef.current = true;
    setDragging(false);
    setDragPos(null);
    setDragKind(null);
  }

  function beginPress(event: ReactPointerEvent, kind: "bar" | "panel") {
    if (pinned) return; // 固定模式不拖，先取消固定
    if (event.pointerType === "mouse" && event.button !== 0) return;
    // 新一次交互开始：清掉上一轮拖动留下的「吞掉 click」标记
    suppressClickRef.current = false;
    const root = rootRef.current;
    const el = kind === "bar" ? barRef.current : panelRef.current;
    if (!root || !el) return;
    const rect = root.getBoundingClientRect();
    const elRect = el.getBoundingClientRect();
    const px = event.clientX - rect.left;
    const py = event.clientY - rect.top;
    const centerX = elRect.left - rect.left + elRect.width / 2;
    const centerY = elRect.top - rect.top + elRect.height / 2;
    const elW = elRect.width || (kind === "bar" ? BAR_WIDTH : PANEL_WIDTH);
    const elH = elRect.height || (kind === "bar" ? BAR_HEIGHT : 240);
    const captureEl = (event.currentTarget as Element | null) ?? el;
    try {
      captureEl.setPointerCapture?.(event.pointerId);
    } catch {
      // 某些环境不支持指针捕获，忽略；window 监听仍能兜底
    }
    const detach = () => {
      window.removeEventListener("pointermove", handlePointerMove);
      window.removeEventListener("pointerup", endPress);
      window.removeEventListener("pointercancel", cancelPress);
      try {
        captureEl.releasePointerCapture?.(event.pointerId);
      } catch {
        // 已被浏览器回收/未捕获，忽略
      }
    };
    const state: PressState = {
      kind,
      pointerId: event.pointerId,
      rect,
      grabDX: px - centerX,
      grabDY: py - centerY,
      elW,
      elH,
      startX: event.clientX,
      startY: event.clientY,
      moved: false,
      detach,
    };
    pressRef.current = state;
    // 按下即进入拖动：立刻跟手（无长按延迟）；超过 3px 才显示参考线并判定为拖动
    setDragSize({ width: elW, height: elH });
    setDragKind(kind);
    setDragging(true);
    setDragPos({ x: centerX, y: centerY });
    event.preventDefault();
    window.addEventListener("pointermove", handlePointerMove);
    window.addEventListener("pointerup", endPress);
    window.addEventListener("pointercancel", cancelPress);
  }

  function changeExpanded(next: boolean) {
    setExpanded(next);
    onExpandedChange?.(next);
  }

  /** 收起：退出常显；若正固定则一并取消固定，真正回到「仅 hover 出现」 */
  function collapse() {
    changeExpanded(false);
    if (pinned) {
      setPinned(false);
      onTocChange?.({ pinned: false });
    }
  }

  function handleBarClick() {
    if (suppressClickRef.current) {
      suppressClickRef.current = false;
      return;
    }
    changeExpanded(true);
  }

  function togglePinned() {
    const next = !pinned;
    setPinned(next);
    // 固定意味着常显并让正文让位：确保展开态回写，EntryContent 才会留白
    if (next && !expanded) changeExpanded(true);
    onTocChange?.({ pinned: next });
  }

  // —— 移动端：长按（约 300ms）抓起竖轨，拖动时跟随手指、松手吸附左右并写回上下比例；
  // 短按（未到阈值或未移动）仍按「打开抽屉」处理。——
  function beginMobilePress(event: ReactPointerEvent<HTMLButtonElement>) {
    if (event.pointerType === "mouse" && event.button !== 0) return;
    const el = event.currentTarget;
    const pointerId = event.pointerId;
    const startX = event.clientX;
    const startY = event.clientY;
    const press: {
      timer: number;
      pointerId: number;
      startX: number;
      startY: number;
      longPressed: boolean;
      detach: () => void;
    } = {
      timer: 0,
      pointerId,
      startX,
      startY,
      longPressed: false,
      detach: () => {},
    };

    function detach() {
      window.removeEventListener("pointermove", onMove);
      window.removeEventListener("pointerup", onUp);
      window.removeEventListener("pointercancel", onCancel);
      try {
        el.releasePointerCapture?.(pointerId);
      } catch {
        /* 浏览器可能已释放指针捕获 */
      }
    }

    function onMove(e: PointerEvent) {
      if (e.pointerId !== pointerId) return;
      if (!press.longPressed) {
        // 长按成立前手指就滑走了：当成滚动，放弃这次长按
        if (Math.hypot(e.clientX - startX, e.clientY - startY) > 8) {
          window.clearTimeout(press.timer);
          detach();
          mobilePressRef.current = null;
        }
        return;
      }
      setMobileDragPos({ x: e.clientX, y: e.clientY });
      setMobileDragSide(e.clientX < window.innerWidth / 2 ? "left" : "right");
    }

    function onUp(e: PointerEvent) {
      if (e.pointerId !== pointerId) return;
      window.clearTimeout(press.timer);
      detach();
      mobilePressRef.current = null;
      if (press.longPressed) {
        const nextSide: TocSide = e.clientX < window.innerWidth / 2 ? "left" : "right";
        const nextOffsetY = clamp(e.clientY / Math.max(1, window.innerHeight), 0.06, 0.94);
        setSide(nextSide);
        setOffsetY(nextOffsetY);
        onTocChange?.({ side: nextSide, offsetY: nextOffsetY });
        // 记录拖动结束时刻，用来吞掉随后补发的 click（见 onClick 判断）
        lastMobileDragAtRef.current = Date.now();
      }
      setMobileDragging(false);
      setMobileDragPos(null);
    }

    function onCancel(e: PointerEvent) {
      if (e.pointerId !== pointerId) return;
      window.clearTimeout(press.timer);
      detach();
      mobilePressRef.current = null;
      setMobileDragging(false);
      setMobileDragPos(null);
    }

    press.detach = detach;
    mobilePressRef.current = press;

    // 300ms 长按阈值（与草图 LONG_PRESS=300 一致）
    press.timer = window.setTimeout(() => {
      press.longPressed = true;
      setMobileDragging(true);
      setMobileDragSide(startX < window.innerWidth / 2 ? "left" : "right");
      setMobileDragPos({ x: startX, y: startY });
      try {
        el.setPointerCapture?.(pointerId);
      } catch {
        /* 浏览器可能不支持指针捕获 */
      }
    }, 300);

    window.addEventListener("pointermove", onMove);
    window.addEventListener("pointerup", onUp);
    window.addEventListener("pointercancel", onCancel);
  }

  if (items.length === 0) return null;

  if (isMobile) {
    const drawerOnLeft = side === "left";
    // 竖轨位置：平时贴当前侧、按 offsetY 定纵向；长按拖动时改为跟随手指（fixed 视口坐标）
    const railStyle: CSSProperties = mobileDragPos
      ? {
          left: mobileDragPos.x,
          top: mobileDragPos.y,
          transform: "translate(-50%, -50%)",
        }
      : {
          ...(side === "left" ? { left: 0 } : { right: 0 }),
          top: `${clamp(offsetY, 0.06, 0.94) * 100}%`,
          transform: "translateY(-50%)",
        };
    return (
      <>
        {/* 长按拖动时的落侧参考线 */}
        {mobileDragging && (
          <div
            aria-hidden
            className="pointer-events-none fixed inset-y-0 z-10 w-px bg-primary/60"
            style={mobileDragSide === "left" ? { left: 2 } : { right: 2 }}
          />
        )}
        {/* 边缘竖轨：视觉只有 6px，热区仍是 44px；短按开抽屉，长按抓起拖动改位置 */}
        <button
          type="button"
          onPointerDown={beginMobilePress}
          onContextMenu={(event) => event.preventDefault()}
          onClick={() => {
            if (mobileDragging) return;
            // 拖动结束后 400ms 内的合成 click 视为误触，不放行打开抽屉
            if (Date.now() - lastMobileDragAtRef.current < 400) return;
            setMobileOpen(true);
          }}
          aria-label={t("entry.toc")}
          style={railStyle}
          className={cn(
            "z-20 flex h-24 w-11 touch-none select-none items-center transition-transform duration-200 active:opacity-60",
            side === "left" ? "justify-start pl-0.5" : "justify-end pr-0.5",
            fixedInline || mobileDragging ? "fixed" : "absolute",
            mobileDragging && "scale-110 opacity-90",
          )}
        >
          <span
            className={cn(
              "flex h-16 w-1.5 flex-col items-center justify-center gap-1 rounded-full transition-all duration-200",
              mobileDragging ? "bg-foreground/30 shadow-lg" : "bg-foreground/15",
            )}
          >
            <span className="size-0.5 rounded-full bg-foreground/40" />
            <span className="size-0.5 rounded-full bg-foreground/40" />
            <span className="size-0.5 rounded-full bg-foreground/40" />
          </span>
        </button>

        {createPortal(
          <AnimatePresence>
            {mobileOpen && (
              <div className="fixed inset-0 z-50">
                <motion.button
                  type="button"
                  aria-label={t("actions.close")}
                  initial={{ opacity: 0 }}
                  animate={{ opacity: 1 }}
                  exit={{ opacity: 0 }}
                  transition={{ duration: 0.18 }}
                  onClick={() => setMobileOpen(false)}
                  className="absolute inset-0 bg-black/30 backdrop-blur-[2px]"
                />
                <motion.div
                  role="dialog"
                  aria-modal="true"
                  aria-label={t("appearance_reading.toc_panel")}
                  initial={{ x: drawerOnLeft ? "-100%" : "100%" }}
                  animate={{ x: 0 }}
                  exit={{ x: drawerOnLeft ? "-100%" : "100%" }}
                  transition={{ type: "tween", duration: 0.24, ease: [0.32, 0.72, 0, 1] }}
                  className={cn(
                    "absolute inset-y-0 flex w-[min(84vw,320px)] flex-col bg-background shadow-2xl",
                    drawerOnLeft
                      ? "left-0 border-r border-border/60"
                      : "right-0 border-l border-border/60",
                  )}
                >
                  <div className="flex items-center justify-between gap-3 border-b border-border/50 px-5 pb-3 pt-[calc(0.75rem+env(safe-area-inset-top))]">
                    <div className="min-w-0">
                      <div className="flex items-center gap-2 text-[15px] font-semibold text-foreground">
                        <ListTree className="size-4 text-muted-foreground" />
                        {t("entry.toc")}
                      </div>
                      <div className="mt-0.5 text-[11px] text-muted-foreground">
                        {items.length} {t("entry.toc_sections")}
                      </div>
                    </div>
                    <button
                      type="button"
                      onClick={() => setMobileOpen(false)}
                      aria-label={t("actions.close")}
                      className="-mr-2 flex size-11 shrink-0 items-center justify-center rounded-full text-muted-foreground active:bg-item-hover"
                    >
                      <X className="size-5" />
                    </button>
                  </div>
                  <nav className="flex-1 overflow-y-auto px-3 py-3">
                    <ul className="space-y-1 pb-[calc(1.5rem+env(safe-area-inset-bottom))]">
                      {items.map((item) => (
                        <li key={item.id}>
                          <button
                            type="button"
                            onClick={() => {
                              handleJump(item.id);
                              setMobileOpen(false);
                            }}
                            style={{ paddingLeft: `${(item.level - minLevel) * 14 + 12}px` }}
                            className={cn(
                              "flex min-h-11 w-full items-center rounded-xl pr-3 text-left text-sm transition-colors duration-150",
                              item.id === activeId
                                ? "bg-item-active font-medium text-foreground"
                                : "text-muted-foreground active:bg-item-hover",
                            )}
                          >
                            <span className="truncate">{item.text}</span>
                          </button>
                        </li>
                      ))}
                    </ul>
                  </nav>
                </motion.div>
              </div>
            )}
          </AnimatePresence>,
          document.body,
        )}
      </>
    );
  }

  // 内联合列 / 通知等嵌入视图：保持旧的边缘悬停探头，不做悬浮拖动。
  if (fixedInline) {
    const tocPanel = (
      <div className="group/toc fixed bottom-0 right-0 top-12 z-20 w-6">
        {/* 常驻提示：右缘一小段竖条 + 三个刻度点，让人知道这里藏着东西；悬浮时变亮变长 */}
        <div className="pointer-events-none absolute inset-y-0 right-0 flex w-6 items-center justify-center">
          <div className="flex h-28 w-1.5 flex-col items-center justify-center gap-1 rounded-full bg-foreground/[0.06] opacity-90 transition-all duration-200 group-hover/toc:h-36 group-hover/toc:bg-foreground/10">
            <span className="size-0.5 rounded-full bg-foreground/30 transition-colors duration-200 group-hover/toc:bg-foreground/60" />
            <span className="size-0.5 rounded-full bg-foreground/30 transition-colors duration-200 group-hover/toc:bg-foreground/60" />
            <span className="size-0.5 rounded-full bg-foreground/30 transition-colors duration-200 group-hover/toc:bg-foreground/60" />
          </div>
        </div>

        <nav
          aria-label={t("appearance_reading.toc_panel")}
          className={cn(
            "pointer-events-none absolute right-1 top-1/2 w-56 max-h-[70%] -translate-y-1/2 translate-x-2 overflow-y-auto rounded-xl border border-border/60 bg-card/85 p-2 opacity-0 shadow-nf backdrop-blur-xl",
            "transition-[opacity,transform] duration-200 ease-out",
            "group-hover/toc:pointer-events-auto group-hover/toc:translate-x-0 group-hover/toc:opacity-100",
          )}
        >
          <div className="px-2 pb-1.5 text-[11px] font-semibold uppercase tracking-wider text-muted-foreground/70">
            {t("entry.toc")}
          </div>
          <ul className="space-y-0.5">
            {items.map((item) => (
              <li key={item.id}>
                <button
                  type="button"
                  onClick={() => handleJump(item.id)}
                  style={{ paddingLeft: `${(item.level - minLevel) * 10 + 8}px` }}
                  className={cn(
                    "block w-full truncate rounded-lg py-1 pr-2 text-left text-xs transition-colors duration-150",
                    item.id === activeId
                      ? "bg-item-active font-medium text-foreground"
                      : "text-muted-foreground hover:bg-item-hover hover:text-foreground",
                  )}
                  title={item.text}
                >
                  {item.text}
                </button>
              </li>
            ))}
          </ul>
        </nav>
      </div>
    );

    // 内联合列时正文栏用了圆角裁剪（卡片档 overflow:clip，原样档 clip-path），
    // 会把内部 fixed 目录一起裁掉；目录改为挂到 body，独立于正文卡片的裁剪区域。
    return createPortal(tocPanel, document.body);
  }

  // —— 桌面第三栏：悬浮目录（hover 显示 + 按下即可拖） ——
  const visible = expanded || pinned || hovering;

  const dragOverride: CSSProperties | null = dragPos
    ? { left: dragPos.x, top: dragPos.y, transform: "translate(-50%, -50%)" }
    : null;

  // 锚定：按 offsetY 求中心点，再用元素实际高度夹进正文区，避免 offsetY=0/1 或
  // 目录条↔面板高度差导致溢出。容器尺寸未知时退回百分比 + translateY(-50%)。
  const anchoredTop = (ratio: number, elHeight: number): CSSProperties => {
    if (layout.height > 0 && elHeight > 0) {
      const half = elHeight / 2;
      const center = clamp(
        ratio * layout.height,
        half + 8,
        Math.max(half + 8, layout.height - half - 8),
      );
      return { top: `${center - half}px` };
    }
    return { top: `${ratio * 100}%`, transform: "translateY(-50%)" };
  };

  // 面板位偏移：悬浮与固定都贴边 EDGE_GAP（5174 面板 right-1 覆在细竖条上；固定时正文让位 240px 容纳 224 面板）
  const pinnedPanelOffset: CSSProperties =
    side === "left" ? { left: EDGE_GAP } : { right: EDGE_GAP };
  const floatingPanelOffset: CSSProperties =
    side === "left" ? { left: EDGE_GAP } : { right: EDGE_GAP };

  // 边缘 hover 感应带：贴 side 贯穿上下，宽度 HOVER_BAND
  const hoverBandStyle: CSSProperties =
    side === "left"
      ? { left: 0, top: 0, bottom: 0, width: HOVER_BAND }
      : { right: 0, top: 0, bottom: 0, width: HOVER_BAND };

  // 目录条：贴最外侧边缘（右 right:0 / 左 left:0），紧接面板内侧
  const normalBarStyle: CSSProperties = {
    ...(side === "left" ? { left: 0 } : { right: 0 }),
    ...anchoredTop(offsetY, barHeight),
  };
  const normalPanelStyle: CSSProperties = {
    ...(pinned ? pinnedPanelOffset : floatingPanelOffset),
    ...anchoredTop(offsetY, panelHeight),
    maxHeight: "70%",
  };

  // 目录条：沿用 5174 的极简样式——透明加宽热区（方便按住拖动）+ 居中一根细竖条，
  // 悬浮时竖条变亮变长（h-28 → h-36，底色调深）。
  const barNode = (style: CSSProperties) => (
    <button
      ref={barRef}
      type="button"
      aria-label={t("entry.toc")}
      data-toc-bar="true"
      onPointerDown={(event) => beginPress(event, "bar")}
      onClick={handleBarClick}
      style={style}
      className={cn(
        "group/bar pointer-events-auto absolute z-30 flex h-28 w-[14px] touch-none select-none items-center justify-center bg-transparent",
        pinned ? "cursor-default" : dragging ? "cursor-grabbing" : "cursor-grab",
      )}
    >
      <span
        className={cn(
          "flex h-28 w-1.5 flex-col items-center justify-center gap-1 rounded-full bg-foreground/[0.06] opacity-90 transition-all duration-200",
          "group-hover/bar:h-36 group-hover/bar:bg-foreground/10",
        )}
        style={{ width: BAR_PILL_WIDTH }}
      >
        <span className="size-0.5 rounded-full bg-foreground/30" />
        <span className="size-0.5 rounded-full bg-foreground/30" />
        <span className="size-0.5 rounded-full bg-foreground/30" />
      </span>
    </button>
  );

  // 悬浮面板：沿用 5174 的极简样式——w-56、淡卡片、小标题 + 极简列表；标题行可按住拖动，
  // 右侧保留固定 / 收起两个小图标（固定后正文让位）。
  const panelNode = (style: CSSProperties) => (
    <div
      ref={panelRef}
      data-toc-panel="true"
      data-side={side}
      data-pinned={pinned ? "true" : "false"}
      style={style}
      className={cn(
        "pointer-events-auto absolute z-30 flex w-56 flex-col overflow-hidden rounded-xl border border-border/60 bg-card/85 shadow-nf backdrop-blur-xl",
        dragging && "select-none",
      )}
    >
      <div
        onPointerDown={(event) => beginPress(event, "panel")}
        className={cn(
          "flex touch-none items-center gap-2 px-2.5 pb-1 pt-2",
          pinned ? "cursor-default" : dragging ? "cursor-grabbing" : "cursor-grab",
        )}
      >
        <span className="text-[11px] font-semibold uppercase tracking-wider text-muted-foreground/70">
          {t("entry.toc")}
        </span>
        <div
          className="ml-auto flex items-center gap-0.5"
          onPointerDown={(event) => event.stopPropagation()}
        >
          <button
            type="button"
            aria-label={
              pinned
                ? t("appearance_reading.toc_unpin")
                : t("appearance_reading.toc_pin")
            }
            aria-pressed={pinned}
            onClick={togglePinned}
            className={cn(
              "flex size-6 items-center justify-center rounded-md text-muted-foreground/70 transition-colors duration-150 hover:bg-item-hover hover:text-foreground",
              pinned && "bg-primary/15 text-primary hover:bg-primary/20 hover:text-primary",
            )}
          >
            <Pin className={cn("size-3.5", pinned && "fill-current")} />
          </button>
          <button
            type="button"
            aria-label={t("appearance_reading.toc_collapse")}
            onClick={collapse}
            className="flex size-6 items-center justify-center rounded-md text-muted-foreground/70 transition-colors duration-150 hover:bg-item-hover hover:text-foreground"
          >
            <Minus className="size-3.5" />
          </button>
        </div>
      </div>
      <nav
        aria-label={t("appearance_reading.toc_panel")}
        className="min-h-0 flex-1 overflow-y-auto px-1.5 pb-1.5"
      >
        <ul className="space-y-0.5">
          {items.map((item) => (
            <li key={item.id}>
              <button
                type="button"
                onClick={() => handleJump(item.id)}
                style={{ paddingLeft: `${(item.level - minLevel) * 10 + 8}px` }}
                className={cn(
                  "block w-full truncate rounded-lg py-1 pr-2 text-left text-xs transition-colors duration-150",
                  item.id === activeId
                    ? "bg-item-active font-medium text-foreground"
                    : "text-muted-foreground hover:bg-item-hover hover:text-foreground",
                )}
                title={item.text}
              >
                {item.text}
              </button>
            </li>
          ))}
        </ul>
      </nav>
    </div>
  );

  // 拖动中的参考线 / ghost 预览：左右吸附线、纵向候选线、面板大小的落点框
  const dragSide: TocSide =
    dragPos && layout.width > 0
      ? dragPos.x < layout.width / 2
        ? "left"
        : "right"
      : side;
  let dragSnapY: number | null = null;
  if (dragging && dragPos) {
    let bestD = SNAP_Y;
    for (const candidate of verticalCandidates(layout.height, dragSize.height)) {
      const d = Math.abs(dragPos.y - candidate);
      if (d <= bestD) {
        bestD = d;
        dragSnapY = candidate;
      }
    }
  }
  // ghost 预览框按「被拖元素的真实尺寸」画（草图同款）：拖细条就是细长框，拖面板就是面板框
  const ghostWidth = dragSize.width || PANEL_WIDTH;
  const ghostHeight = dragSize.height || BAR_HEIGHT;
  // 落点贴边 EDGE_GAP（草图 MARGIN），纵向取吸附候选或指针位置
  const ghostLeft =
    layout.width > 0
      ? dragSide === "left"
        ? EDGE_GAP
        : layout.width - EDGE_GAP - ghostWidth
      : 0;
  const ghostTop = (dragSnapY ?? dragPos?.y ?? 0) - ghostHeight / 2;

  return (
    <div
      ref={rootRef}
      data-toc-root="true"
      data-side={side}
      data-expanded={expanded ? "true" : "false"}
      data-pinned={pinned ? "true" : "false"}
      data-visible={visible ? "true" : "false"}
      data-dragging={dragging ? "true" : "false"}
      className="pointer-events-none absolute inset-0 z-30"
    >
      {/* 边缘 hover 感应带：贯穿上下，负责目录显隐；目录本体是它的子元素（可溢出） */}
      <div
        data-toc-hover="true"
        onMouseEnter={() => setHovering(true)}
        onMouseLeave={() => setHovering(false)}
        onWheel={handleBandWheel}
        style={hoverBandStyle}
        className="pointer-events-auto absolute z-30"
      >
        {/* 细竖条（胶囊）常显：鼠标悬浮它（落在感应带内）即弹出目录面板；固定态下不做悬浮条 */}
        {!dragging && !pinned && barNode(normalBarStyle)}
        {visible && !dragging && panelNode(normalPanelStyle)}
      </div>

      {/* 拖动中：目录本体跟随指针，叠加吸附线与 ghost 预览 */}
      {dragging && dragPos && (
        <>
          <div data-toc-guides="true" className="pointer-events-none absolute inset-0 z-20">
            {dragSide === "left" ? (
              <span
                className="absolute inset-y-0 w-px bg-primary/50"
                style={{ left: GUIDE_INSET }}
              />
            ) : (
              <span
                className="absolute inset-y-0 w-px bg-primary/50"
                style={{ right: GUIDE_INSET }}
              />
            )}
            {dragSnapY != null && (
              <span
                className="absolute inset-x-0 h-px bg-primary/50"
                style={{ top: dragSnapY }}
              />
            )}
            <span
              className="absolute rounded-xl border border-dashed border-primary/50 bg-primary/5"
              style={{
                width: ghostWidth,
                height: ghostHeight,
                left: ghostLeft,
                top: ghostTop,
              }}
            />
          </div>
          <div className="pointer-events-none absolute inset-0 z-30">
            {dragKind === "panel"
              ? panelNode({ ...(dragOverride ?? {}), maxHeight: "70%" })
              : barNode(dragOverride ?? {})}
          </div>
        </>
      )}
    </div>
  );
}
