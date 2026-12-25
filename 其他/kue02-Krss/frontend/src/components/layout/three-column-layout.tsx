import {
  type ReactNode,
  useMemo,
  useRef,
  useEffect,
  useLayoutEffect,
  useCallback,
  useState,
} from "react";
import { PanelSplitter } from "@/components/ui/panel-splitter";
import { cn } from "@/lib/utils";
import {
  getUISettings,
  setUISetting,
  defaultUISettings,
  useUISettingKey,
} from "@/hooks/useUISettings";

const FEED_COL_MIN = 256;
const FEED_COL_MAX = 300;
const ENTRY_COL_MIN = 300;

interface UseResizableOptions {
  axis: "x" | "y";
  initial: number;
  min: number;
  max: number;
  onResizeEnd?: (position: number) => void;
}

function useResizable({
  axis,
  initial,
  min,
  max,
  onResizeEnd,
}: UseResizableOptions) {
  const [position, setPosition] = useState(initial);
  const [isDragging, setIsDragging] = useState(false);
  const startPosRef = useRef(0);
  const startValueRef = useRef(0);

  // Sync with external changes
  useEffect(() => {
    setPosition(initial);
  }, [initial]);

  // Extract position from mouse/pointer/touch events
  const getEventPosition = useCallback(
    (e: MouseEvent | PointerEvent | TouchEvent) => {
      if ("touches" in e && e.touches.length > 0) {
        return axis === "x" ? e.touches[0]!.clientX : e.touches[0]!.clientY;
      }
      return axis === "x"
        ? (e as MouseEvent).clientX
        : (e as MouseEvent).clientY;
    },
    [axis],
  );

  const handleDragStart = useCallback(
    (e: React.PointerEvent | React.TouchEvent) => {
      e.preventDefault();
      setIsDragging(true);
      const pos = getEventPosition(e.nativeEvent as PointerEvent | TouchEvent);
      startPosRef.current = pos;
      startValueRef.current = position;
    },
    [position, getEventPosition],
  );

  const handleDoubleClick = useCallback(() => {
    // Will be handled by parent
  }, []);

  useEffect(() => {
    if (!isDragging) return;

    const handleMove = (e: MouseEvent | PointerEvent | TouchEvent) => {
      const currentPos = getEventPosition(e);
      const delta = currentPos - startPosRef.current;
      const newValue = Math.min(
        max,
        Math.max(min, startValueRef.current + delta),
      );
      setPosition(newValue);
    };

    const handleEnd = () => {
      setIsDragging(false);
      onResizeEnd?.(position);
    };

    const handleTouchMove = (e: TouchEvent) => {
      e.preventDefault();
      handleMove(e);
    };

    // Pointer events (primary, works on most modern devices)
    document.addEventListener("pointermove", handleMove);
    document.addEventListener("pointerup", handleEnd);
    document.addEventListener("pointercancel", handleEnd);

    // Touch events (fallback for older devices)
    document.addEventListener("touchmove", handleTouchMove, { passive: false });
    document.addEventListener("touchend", handleEnd);
    document.addEventListener("touchcancel", handleEnd);

    // Change cursor during drag
    document.body.style.cursor = "ew-resize";
    document.body.style.userSelect = "none";

    return () => {
      document.removeEventListener("pointermove", handleMove);
      document.removeEventListener("pointerup", handleEnd);
      document.removeEventListener("pointercancel", handleEnd);
      document.removeEventListener("touchmove", handleTouchMove);
      document.removeEventListener("touchend", handleEnd);
      document.removeEventListener("touchcancel", handleEnd);
      document.body.style.cursor = "";
      document.body.style.userSelect = "";
    };
  }, [isDragging, min, max, onResizeEnd, position, getEventPosition]);

  return {
    position,
    isDragging,
    separatorProps: {
      onPointerDown: handleDragStart,
      onTouchStart: handleDragStart,
      onDoubleClick: handleDoubleClick,
    },
    setPosition,
  };
}

interface ThreeColumnLayoutProps {
  sidebar?: ReactNode;
  list?: ReactNode;
  content?: ReactNode;
  className?: string;
  hideList?: boolean;
  showSidebar?: boolean;
  /**
   * 28-3：整块收起第三栏（正文区）。
   *
   * 用于文章视图的「悬停大图」档 —— 用户要求默认不显示第三栏、点击条目后
   * 才像 Nextflux 那样推进来。收起时中栏（列表）自动占满剩余宽度。
   * 其它视图 / 其它档位不传，行为与原来完全一致。
   */
  hideContent?: boolean;
  /**
   * 实验布局批：文章「覆盖」模式（articleCoverList）。
   * 开时正文浮层盖在第二栏条目栏之上、条目栏留底下照常吃满宽度（仿 Inoreader 列表模式）；
   * 未选中（hideContent）时正文浮层透明不可点，条目栏独占。关时维持经典三栏。
   */
  coverList?: boolean;
  /**
   * 实验布局批：文章「正文推入方向 = 向下」的**合列**模式（方案 2 · 整列一起滚）。
   * 开时不再有第三栏：条目栏吃满剩余宽度，正文由列表自己接在末尾、共用一个滚动条
   * （正文节点由 `EntryList` 的 `renderInlineContent` 渲染，这里只负责让出第三栏的位置）。
   */
  inlineContent?: boolean;
}

export function ThreeColumnLayout({
  sidebar,
  list,
  content,
  className,
  hideList = false,
  showSidebar = true,
  hideContent = false,
  coverList = false,
  inlineContent = false,
}: ThreeColumnLayoutProps) {
  const containerRef = useRef<HTMLDivElement>(null);
  const [windowWidth, setWindowWidth] = useState(
    typeof window !== "undefined" ? window.innerWidth : 1200,
  );

  // Get stored feed column width for dynamic max calculation
  const storedFeedColWidth = useUISettingKey("feedColWidth");
  // 内容面板是否显示白色卡片底（2026-12-23 设置项，默认开 = 现状；2026-12-24 起所有视图生效）
  const contentPanelBackground = useUISettingKey("contentPanelBackground");
  // 第一栏分界限的显示方式随布局自动判断（用户 2026-11-25：双栏就隐藏、三栏就显示，
  // 跟布局联动、不再手调）：
  //   三栏（订阅栏 + 条目栏 + 正文）= 常显（always）；
  //   双栏（订阅栏 + 内容：社交/图片/通知档、Inoreader 覆盖档、正文内联档，
  //        以及文章未选中只剩条目栏时）= 平时隐藏，悬浮到分界处或拖拽才出现（hover）。
  // 第二栏（条目 ↔ 正文）那条不受影响，永远 hover。
  const isTwoPane = hideList || inlineContent || coverList || hideContent;
  const feedSplitterVisibility: "always" | "hover" = isTwoPane
    ? "hover"
    : "always";

  // Calculate dynamic max for entry column
  const entryColMax = useMemo(() => {
    // (windowWidth - feedColWidth - splitters) / 2
    // This ensures content area always has at least half the remaining space
    // When sidebar is hidden, don't subtract its width
    const sidebarWidth = showSidebar ? storedFeedColWidth : 0;
    return Math.max(
      ENTRY_COL_MIN,
      Math.floor((windowWidth - sidebarWidth - 12) / 2),
    );
  }, [windowWidth, storedFeedColWidth, showSidebar]);

  // Track window resize
  useEffect(() => {
    const handleResize = () => {
      setWindowWidth(window.innerWidth);
    };
    window.addEventListener("resize", handleResize);
    return () => window.removeEventListener("resize", handleResize);
  }, []);

  // Initial values from storage
  const feedColInitial = useMemo(() => getUISettings().feedColWidth, []);
  const entryColInitial = useMemo(() => {
    const stored = getUISettings().entryColWidth;
    // Clamp to valid range
    return Math.min(Math.max(stored, ENTRY_COL_MIN), entryColMax);
  }, [entryColMax]);

  const feedColResizable = useResizable({
    axis: "x",
    initial: feedColInitial,
    min: FEED_COL_MIN,
    max: FEED_COL_MAX,
    onResizeEnd: (position) => {
      setUISetting("feedColWidth", position);
    },
  });

  const entryColResizable = useResizable({
    axis: "x",
    initial: entryColInitial,
    min: ENTRY_COL_MIN,
    max: entryColMax,
    onResizeEnd: (position) => {
      setUISetting("entryColWidth", position);
    },
  });

  // 全局底部迷你播放条要避开第一栏（订阅栏）：把当前侧栏宽度写到根元素 CSS 变量，
  // 侧栏隐藏/拖拽/动画时同步更新（迷你条用 var(--app-sidebar-width) 偏移）。
  useLayoutEffect(() => {
    const root = document.documentElement;
    root.style.setProperty(
      "--app-sidebar-width",
      showSidebar ? `${feedColResizable.position}px` : "0px",
    );
    return () => {
      root.style.removeProperty("--app-sidebar-width");
    };
  }, [showSidebar, feedColResizable.position]);

  // 正文栏（第三栏）的屏幕左缘：桌面迷你播放条放在正文栏里面、跟它同样的圆角与留白，
  // 不再从侧栏一路横铺到最右把第三栏底边截断。三栏经典档要算上第二栏宽度；
  // 双栏（hideList / 覆盖 / 内联）以及只剩条目栏（hideContent）只从侧栏后开始。
  const usesEntryColumn =
    !hideList && !hideContent && !inlineContent && !coverList;
  const contentLeft =
    (showSidebar ? feedColResizable.position : 0) +
    (usesEntryColumn ? entryColResizable.position : 0);
  useLayoutEffect(() => {
    const root = document.documentElement;
    root.style.setProperty("--app-content-left", `${contentLeft}px`);
    return () => {
      root.style.removeProperty("--app-content-left");
    };
  }, [contentLeft]);

  // Double-click handlers to reset to defaults
  const handleFeedColDoubleClick = useCallback(() => {
    setUISetting("feedColWidth", defaultUISettings.feedColWidth);
    feedColResizable.setPosition(defaultUISettings.feedColWidth);
  }, [feedColResizable]);

  const handleEntryColDoubleClick = useCallback(() => {
    setUISetting("entryColWidth", defaultUISettings.entryColWidth);
    entryColResizable.setPosition(defaultUISettings.entryColWidth);
  }, [entryColResizable]);

  return (
    <div
      ref={containerRef}
      className={cn("flex h-full w-screen overflow-hidden", className)}
      style={
        {
          // CSS custom property for potential use by child components
          "--feed-col-width": `${feedColResizable.position}px`,
          "--entry-col-width": `${entryColResizable.position}px`,
        } as React.CSSProperties
      }
    >
      {/* Sidebar - left column (Feed list) - always rendered but animated in/out */}
      <aside
        className={cn(
          // 侧栏背景对齐 NextFlux 真机：它的侧栏就是 bg-transparent（透出页面底色），
          // 靠「灰色页面 + 白色圆角面板 + shadow-custom」拉开层次，而不是给侧栏刷一层更深的灰。
          "flex h-full shrink-0 flex-col overflow-hidden bg-transparent safe-area-top safe-area-left",
          "ease-[var(--ease-ios)]",
          // Transition only when not dragging
          !feedColResizable.isDragging && "motion-reduce:transition-none",
          !feedColResizable.isDragging &&
            "transition-[width,opacity,transform]",
          // Show/hide animation states
          showSidebar
            ? "opacity-100 translate-x-0 w-[calc(var(--feed-col-width)+env(safe-area-inset-left,0px))] duration-[var(--duration-sidebar-expand)]"
            : "w-0 opacity-0 -translate-x-2 pointer-events-none duration-[var(--duration-sidebar-collapse)]",
        )}
      >
        {sidebar}
      </aside>

      {/* First splitter - also animated */}
      <div
        className={cn(
          "relative h-full shrink-0 z-30 ease-[var(--ease-ios)]",
          !feedColResizable.isDragging && "motion-reduce:transition-none",
          !feedColResizable.isDragging && "transition-[width,opacity]",
          showSidebar
            ? "w-0 opacity-100 duration-[var(--duration-sidebar-expand)]"
            : "w-0 opacity-0 pointer-events-none duration-[var(--duration-sidebar-collapse)]",
        )}
      >
        {/* 第一栏的分界限（订阅栏 ↔ 中栏）：可以按视图关掉 —— 用户 2026-09-18 要求
            「切到图片/社交媒体视图时就不显示」；关掉只是不画这条线/不给拖拽把手，
            该栏宽度仍按你上次拖好的值保留。
            11-24：另有「双栏自动隐藏」设置 —— 开时这条平时不画，悬浮/拖拽时才出现。 */}
        {showSidebar && (
          <PanelSplitter
            visibility={feedSplitterVisibility}
            isDragging={feedColResizable.isDragging}
            onPointerDown={feedColResizable.separatorProps.onPointerDown}
            onTouchStart={feedColResizable.separatorProps.onTouchStart}
            onDoubleClick={handleFeedColDoubleClick}
          />
        )}
      </div>

      {/* List + Content —— 三种形态：
          1) inlineContent（「正文推入方向 = 向下」，方案 2 · 整列一起滚）：没有第三栏，
             条目栏吃满剩余宽度，正文由列表自己接在末尾、共用同一条滚动条；
          2) coverList（覆盖模式）：正文浮层盖在条目栏之上（仿 Inoreader 列表模式）；
          3) 经典三栏：条目栏固定宽 + 正文为第三栏。 */}
      {inlineContent ? (
        !hideList && (
          <div className="flex h-full min-w-0 flex-1 flex-col overflow-hidden bg-background safe-area-top p-0 sm:pt-2 sm:pr-2 sm:pb-2 sm:pl-2">
            <div
              className={cn(
                "flex min-h-0 flex-1 flex-col overflow-hidden rounded-none border-0 sm:rounded-[12.8px] sm:shadow-nf",
                contentPanelBackground ? "bg-card" : "bg-transparent",
              )}
            >
              {list}
            </div>
          </div>
        )
      ) : coverList ? (
        !hideList && (
          <div className="relative flex h-full min-w-0 flex-1 flex-col overflow-hidden bg-background safe-area-top">
            <div className="flex h-full min-w-0 flex-1 flex-col overflow-hidden bg-background">
              {list}
            </div>
            {/* 实验布局批：正文浮层覆盖第二栏。未选中(hideContent)时只收成透明且不可点，
                仍保留在树上 —— 保证 AnimatePresence 的推进动画照常触发（同 28-3 的初衷）。 */}
            <main
              className={cn(
                "absolute inset-0 flex h-full flex-col overflow-hidden bg-background p-0",
                hideContent ? "opacity-0 pointer-events-none" : "",
                "sm:pt-2 sm:pr-2 sm:pb-2 sm:pl-2",
              )}
            >
              <div
                className={cn(
                  "flex min-h-0 flex-1 flex-col overflow-hidden rounded-none border-0 sm:rounded-[12.8px]",
                  contentPanelBackground
                    ? "bg-card sm:shadow-nf"
                    : "bg-transparent sm:shadow-nf",
                )}
              >
                {content}
              </div>
            </main>
          </div>
        )
      ) : (
        <>
          {!hideList && (
            <>
              <div
                className={cn(
                  "flex h-full flex-col overflow-hidden bg-background safe-area-top",
                  hideContent
                    ? "min-w-0 flex-1"
                    : "shrink-0 w-[var(--entry-col-width)]",
                  !entryColResizable.isDragging &&
                    !hideContent &&
                    "transition-[width] duration-200",
                )}
              >
                {list}
              </div>

              {/* Second splitter */}
              {/* 12-15：第二栏这条保持原逻辑（悬浮才显示），不跟「显示分界限」设置走 */}
              {!hideContent && (
                <PanelSplitter
                  visibility="hover"
                  isDragging={entryColResizable.isDragging}
                  onPointerDown={entryColResizable.separatorProps.onPointerDown}
                  onTouchStart={entryColResizable.separatorProps.onTouchStart}
                  onDoubleClick={handleEntryColDoubleClick}
                />
              )}
            </>
          )}

          {/* Content - right column (Entry content) —— Nextflux 风格：浮层圆角面板。
              28-3：hideContent 时**不卸载**，只把整列收成 0 宽 ——
              卸载会让里面的转场包裹层一起重建，AnimatePresence 的 initial={false}
              于是跳过入场动画，点击条目就没有「推进」了。收 0 宽则 pane 一直在，
              点击时 key 由 empty 变 content，推进动画照常触发。 */}
          <main
            className={cn(
              "flex h-full flex-col overflow-hidden bg-background safe-area-top p-0",
              hideContent
                ? "w-0 shrink-0 grow-0 overflow-hidden p-0 opacity-0 pointer-events-none"
                : "min-w-0 flex-1 sm:pt-2 sm:pr-2 sm:pb-2",
              // 经典三栏文章档（hideList=false）此前用 sm:pl-0：正文卡左缘贴死条目栏/分隔条，
              // 且 <main> 的 overflow-hidden 会把卡片左缘圆角与外阴影裁掉 → 无「浮动」效果。
              // 与社交/内联/覆盖档统一为 sm:pl-2（8px 左留白），让圆角与 shadow-nf 可见。
              hideContent ? "" : "sm:pl-2",
            )}
          >
            <div
              className={cn(
                "flex min-h-0 flex-1 flex-col overflow-hidden rounded-none border-0 sm:rounded-[12.8px]",
                // 内容区白色背景（2026-12-24 起所有视图生效）：
                // 经典三栏与 hideList 的两栏/单栏页（社交 / 图片 / 视频 / 通知 / 播客 /
                // 推荐 / 添加订阅 / 插件视图）共用这一个主内容面板；关闭只把背景改透明，
                // 阴影保留（sm:shadow-nf 始终在）。
                contentPanelBackground
                  ? "bg-card sm:shadow-nf"
                  : "bg-transparent sm:shadow-nf",
              )}
            >
              {content}
            </div>
          </main>
        </>
      )}
    </div>
  );
}
