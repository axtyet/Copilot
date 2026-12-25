import {
  useCallback,
  useEffect,
  useId,
  useMemo,
  useRef,
  useState,
  type MouseEvent as ReactMouseEvent,
  type PointerEvent as ReactPointerEvent,
  type ReactNode,
} from "react";
import { useTranslation } from "react-i18next";
import { Button, Popover, type ButtonProps } from "@heroui/react";
import { ChevronLeft, ChevronRight, ChevronsUpDown } from "lucide-react";
import { Ripple } from "m3-ripple";
import { useUISettingKey } from "@/hooks/useUISettings";
import { cn } from "@/lib/utils";
import { contentTypeMeta, recommendedMeta } from "@/lib/content-type-meta";
import { ViewIcon } from "@/components/automation/ViewIcon";
import { BookmarkIcon } from "@/components/ui/icons";
import { pluginViewKey, sortPluginViews } from "@/plugins/usePluginViews";
import type { PluginView } from "@/plugins/types";
import type { ContentType, ListViewType } from "@/types/api";
import type { AppearanceViewType } from "@/types/settings";
import { feedItemStyles, sidebarItemIconStyles } from "./styles";

interface ContentTypeSwitcherProps {
  contentType: ListViewType;
  counts: {
    article: number;
    picture: number;
    notification: number;
    social: number;
    video: number;
    podcast: number;
  };
  /** 推荐视图候选数（GET /api/entries/count?contentType=recommended）；随分类视图配置显隐与排序 */
  recommendedCount?: number;
  onSelect: (type: ListViewType) => void;
  /** 按外观设置顺序排列的一级视图（内容类型 + 收藏 + 推荐；均可排序/隐藏） */
  visibleViewTypes: AppearanceViewType[];
  /**
   * 56-28：插件注册的视图（`GET /api/plugins/views`，已停用的插件不在里面）。
   * 缺省空数组 —— 一个插件视图都没有时这一段整个不渲染，只保留内置视图入口。
   */
  pluginViews?: PluginView[];
  /** 正在显示的插件视图 key（`插件id:视图id`），用于高亮 */
  activePluginView?: string | null;
  onSelectPluginView?: (key: string) => void;
  /**
   * 收藏视图：虽然数据来自「自己的账号」而非订阅源，但用户要求它和内容类型
   * 是平等的一级视图，所以和内容类型共用同一份顺序 / 图标 / 高亮逻辑。
   * 不传回调就不渲染。
   */
  favoritesCount?: number;
  favoritesActive?: boolean;
  onSelectFavorites?: () => void;
}

/**
 * 内容类型 / 视图切换 —— 2026-12-23 重做成「当前视图条 + 视图面板」：
 *
 * - 入口不再把所有视图摊成一排分段胶囊（视图一多就挤爆 / 换行变高，
 *   只有 1–2 个视图时又把按钮拉成整条巨块）。现在只占一行 44px：
 *   当前视图的图标卡 + 名称 + 未读数，点击后（HeroUI Popover + Button）
 *   弹出两列「视图面板」，所有视图都在面板里按图标 + 名称 + 计数排列，
 *   面板高度有上限（超出内部滚动），视图再多也不会把侧栏撑高。
 * - 只有 1 个内置视图且没在看插件视图时退化成不可点的静态条（不显示展开
 *   符号），不会出现「点开只有自己」的多余交互；2 个及以上、或插件视图
 *   激活时保留可点击入口，方便切回内置视图。
 * - 插件视图（activePluginView 命中时）是当前的「实际视图」：触发条显示它的
 *   图标与名称，面板里的内置 tile 不再标成当前，避免同时出现两个选中态。
 * - 这里只放内置内容类型 / 收藏 / 推荐；插件视图仍归分隔线之后的「插件」分组。
 *
 * 2026-12-24：设置里可选「经典 / 面板」（viewSwitcherStyle，默认经典）。
 * 经典回退到原 Nextflux 分段胶囊；放不下时按「视图切换滑动方式」
 * （viewSwitcherOverflow，默认 wrap）：
 * - wrap    = 自动换行多行，全部可见（默认）；
 * - scroll  = 单行横滑，>6 项走固定宽轨道 + 两侧非交互箭头提示；桌面端可按住鼠标左右拖；
 * - squeeze = 挤压（原经典样式）：不滑动、不换行，全部视图挤在同一行等宽排布。
 * 面板是当前视图条 + 视图面板；移动端底栏不读这一项，始终横向滑动。
 */

function ViewTriggerContent({
  icon,
  label,
  count,
  withChevron,
}: {
  icon: ReactNode;
  label: string;
  count?: number | null;
  withChevron: boolean;
}) {
  return (
    <>
      <span className="flex size-7 shrink-0 items-center justify-center rounded-[9px] bg-card text-primary shadow-nf">
        {icon}
      </span>
      <span className="min-w-0 flex-1 truncate text-[0.8125rem] font-medium leading-none text-foreground">
        {label}
      </span>
      {typeof count === "number" ? (
        <span className="shrink-0 rounded-full bg-background/70 px-1.5 py-1 text-[0.625rem] font-semibold leading-none tabular-nums text-muted-foreground">
          {count}
        </span>
      ) : null}
      {withChevron ? (
        <ChevronsUpDown className="size-3.5 shrink-0 text-muted-foreground/80" />
      ) : null}
    </>
  );
}

const TRIGGER_CLASS =
  "flex h-11 w-full items-center gap-2 rounded-xl bg-secondary/50 px-2 text-left transition-colors duration-150 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring focus-visible:ring-offset-2 focus-visible:ring-offset-background";

export function ContentTypeSwitcher({
  contentType,
  counts,
  recommendedCount = 0,
  onSelect,
  visibleViewTypes,
  pluginViews = [],
  activePluginView = null,
  onSelectPluginView,
  favoritesCount = 0,
  favoritesActive = false,
  onSelectFavorites,
}: ContentTypeSwitcherProps) {
  const { t } = useTranslation();
  const viewSwitcherStyle = useUISettingKey("viewSwitcherStyle");
  const viewSwitcherOverflow =
    useUISettingKey("viewSwitcherOverflow") ?? "wrap";
  const isClassic = viewSwitcherStyle !== "panel";
  const [open, setOpen] = useState(false);
  const boardTitleId = useId();

  // 按 plugin 排序（同一插件的视图挨在一起）：调用方传乱序也不会跳来跳去
  const sortedPluginViews = useMemo(
    () => sortPluginViews(pluginViews),
    [pluginViews],
  );
  const activePlugin = useMemo(
    () =>
      sortedPluginViews.find((view) => pluginViewKey(view) === activePluginView),
    [sortedPluginViews, activePluginView],
  );
  const pluginActive = activePlugin !== undefined;

  // 收藏未接入（没有回调）时不占位；推荐随分类视图配置一起显隐与排序。
  const visibleItems = visibleViewTypes.filter(
    (type) => type !== "favorites" || onSelectFavorites !== undefined,
  );
  const visibleCount = visibleItems.length;
  const favoriteLabel = t("favorites.title");
  // 收藏是独立一级视图：选中收藏时即使路由仍保留上次的内容类型（可能是 recommended），
  // 推荐也不能再算「当前」，否则推荐 + 收藏会同时高亮。
  const recommendedActive = !favoritesActive && contentType === "recommended";
  const RecommendedIcon = recommendedMeta.icon;
  const activeMeta =
    !favoritesActive && recommendedActive
      ? recommendedMeta
      : (contentTypeMeta[contentType as ContentType] ?? contentTypeMeta.article);
  const ActiveTypeIcon = activeMeta.icon;
  const activeIcon = favoritesActive ? (
    <BookmarkIcon className="size-[1.125rem]" />
  ) : (
    <ActiveTypeIcon className="size-[1.125rem]" />
  );
  const activeLabel = favoritesActive
    ? favoriteLabel
    : t(activeMeta.labelKey);
  const activeCount = favoritesActive
    ? favoritesCount
    : recommendedActive
      ? recommendedCount
      : (counts[contentType as ContentType] ?? 0);
  const contentActive = !pluginActive && !favoritesActive && !recommendedActive;
  const switchable = visibleCount > 1 || pluginActive;
  // 经典样式的分段胶囊：排布方式取「视图切换滑动方式」设置。
  // wrap（默认）= 自动换行多行；squeeze = 挤压（单行等分、不滑动不换行）；
  // scroll = 单行横滑，>6 项走固定宽轨道 + 两侧箭头提示（桌面端可按住鼠标拖）。
  const classicWrap = viewSwitcherOverflow === "wrap";
  const classicSqueeze = viewSwitcherOverflow === "squeeze";
  const classicScrollable = !classicWrap && !classicSqueeze;
  const classicRail = classicScrollable && visibleCount > 6;

  const classicScrollerRef = useRef<HTMLDivElement | null>(null);
  const [classicScroll, setClassicScroll] = useState({
    left: false,
    right: false,
  });
  useEffect(() => {
    const el = classicScrollerRef.current;
    if (!el || !classicScrollable) return;
    const update = () => {
      const max = el.scrollWidth - el.clientWidth;
      setClassicScroll({
        left: el.scrollLeft > 1,
        right: el.scrollLeft < max - 1,
      });
    };
    update();
    el.addEventListener("scroll", update);
    let ro: ResizeObserver | null = null;
    if (typeof ResizeObserver !== "undefined") {
      ro = new ResizeObserver(update);
      ro.observe(el);
    }
    return () => {
      el.removeEventListener("scroll", update);
      ro?.disconnect();
    };
  }, [classicScrollable, classicRail, isClassic, visibleCount]);

  // 桌面端鼠标按住拖动横滑（触屏走原生滚动，不拦截）：
  // 移动超过 4px 才算拖动，松手后吞掉这一下 click，避免拖完误切视图。
  const dragRef = useRef<{
    startX: number;
    startLeft: number;
    moved: boolean;
    pointerId: number;
  } | null>(null);
  const suppressClickRef = useRef(false);
  const suppressResetTimerRef = useRef<number | null>(null);
  useEffect(
    () => () => {
      if (suppressResetTimerRef.current !== null) {
        window.clearTimeout(suppressResetTimerRef.current);
      }
    },
    [],
  );
  const handleScrollerPointerDown = useCallback(
    (event: ReactPointerEvent<HTMLDivElement>) => {
      if (event.pointerType !== "mouse" || event.button !== 0) return;
      const el = classicScrollerRef.current;
      if (!el || el.scrollWidth <= el.clientWidth + 1) return;
      dragRef.current = {
        startX: event.clientX,
        startLeft: el.scrollLeft,
        moved: false,
        pointerId: event.pointerId,
      };
    },
    [],
  );
  const handleScrollerPointerMove = useCallback(
    (event: ReactPointerEvent<HTMLDivElement>) => {
      const drag = dragRef.current;
      const el = classicScrollerRef.current;
      if (!drag || !el || drag.pointerId !== event.pointerId) return;
      const dx = event.clientX - drag.startX;
      if (!drag.moved) {
        if (Math.abs(dx) <= 4) return;
        drag.moved = true;
        el.setPointerCapture?.(event.pointerId);
      }
      event.preventDefault();
      el.scrollLeft = drag.startLeft - dx;
    },
    [],
  );
  const finishScrollerDrag = useCallback(
    (event: ReactPointerEvent<HTMLDivElement>) => {
      const drag = dragRef.current;
      const el = classicScrollerRef.current;
      if (!drag || drag.pointerId !== event.pointerId) return;
      dragRef.current = null;
      if (el?.hasPointerCapture?.(drag.pointerId)) {
        el.releasePointerCapture(drag.pointerId);
      }
      if (!drag.moved) return;
      suppressClickRef.current = true;
      if (suppressResetTimerRef.current !== null) {
        window.clearTimeout(suppressResetTimerRef.current);
      }
      suppressResetTimerRef.current = window.setTimeout(() => {
        suppressClickRef.current = false;
        suppressResetTimerRef.current = null;
      }, 0);
    },
    [],
  );
  const handleScrollerClickCapture = useCallback(
    (event: ReactMouseEvent<HTMLDivElement>) => {
      if (!suppressClickRef.current) return;
      event.preventDefault();
      event.stopPropagation();
    },
    [],
  );
  const classicCanScroll = classicScroll.left || classicScroll.right;
  const triggerLabel = t("content_type.switch_view_label", {
    // 名称里带上笔数，读屏聚焦触发条时不会漏掉未读计数
    name: pluginActive ? activePlugin.label : `${activeLabel} ${activeCount}`,
  });

  const handlePick = (type: ListViewType) => {
    setOpen(false);
    onSelect(type);
  };

  const handlePickFavorites = () => {
    setOpen(false);
    onSelectFavorites?.();
  };

  /** 按视图标识解析图标/名称/计数/选中态/回调，供 classic 胶囊与 board 面板共用。 */
  const resolveViewItem = (type: AppearanceViewType) => {
    if (type === "recommended") {
      return {
        Icon: RecommendedIcon,
        label: t(recommendedMeta.labelKey),
        count: recommendedCount,
        active: !pluginActive && !favoritesActive && recommendedActive,
        onPick: () => handlePick("recommended"),
        testId: "view-switcher-classic-item",
        dataActive: undefined as boolean | undefined,
      };
    }
    if (type === "favorites") {
      return {
        Icon: BookmarkIcon,
        label: favoriteLabel,
        count: favoritesCount,
        active: !pluginActive && favoritesActive,
        onPick: handlePickFavorites,
        testId: "view-switcher-favorites",
        dataActive: favoritesActive,
      };
    }
    const ct = type as ContentType;
    const meta = contentTypeMeta[ct];
    return {
      Icon: meta.icon,
      label: t(meta.labelKey),
      count: counts[ct] ?? 0,
      active: contentActive && contentType === type,
      onPick: () => handlePick(ct),
      testId: "view-switcher-classic-item",
      dataActive: undefined as boolean | undefined,
    };
  };

  return (
    <div className="relative mb-1 mt-2 px-1">
      <div data-testid="view-switcher-builtin">
        {isClassic ? (
          <div className="relative">
            <div
              ref={classicScrollerRef}
              data-testid="view-switcher-classic"
              data-layout={
                classicWrap
                  ? "wrap"
                  : classicSqueeze
                    ? "squeeze"
                    : classicRail
                      ? "rail"
                      : "fit"
              }
              onPointerDown={
                classicScrollable ? handleScrollerPointerDown : undefined
              }
              onPointerMove={
                classicScrollable ? handleScrollerPointerMove : undefined
              }
              onPointerUp={classicScrollable ? finishScrollerDrag : undefined}
              onPointerCancel={
                classicScrollable ? finishScrollerDrag : undefined
              }
              onClickCapture={
                classicScrollable ? handleScrollerClickCapture : undefined
              }
              className={cn(
                "flex gap-1 rounded-xl bg-secondary/50 p-1",
                classicWrap
                  ? "flex-wrap"
                  : classicSqueeze
                    ? "h-12 items-center overflow-hidden"
                    : cn(
                        "h-12 items-center overflow-x-auto overscroll-x-contain [scrollbar-width:none] [&::-webkit-scrollbar]:hidden",
                        classicRail && "px-3",
                        classicCanScroll &&
                          "cursor-grab select-none active:cursor-grabbing",
                      ),
              )}
            >
              {visibleItems.map((type) => {
                const item = resolveViewItem(type);
                return (
                  <button
                    key={type}
                    type="button"
                    data-testid={item.testId}
                    data-type={type}
                    data-active={item.dataActive}
                    aria-label={`${item.label} ${item.count}`}
                    aria-pressed={item.active}
                    title={item.label}
                    onClick={item.onPick}
                    className={cn(
                      "relative flex flex-col items-center justify-center gap-0.5 overflow-hidden rounded-lg outline-none transition-all duration-200 focus-visible:ring-2 focus-visible:ring-ring",
                      classicWrap
                        ? "h-11 w-11 shrink-0"
                        : classicSqueeze
                          ? "h-full min-w-0 flex-1 basis-0"
                          : classicRail
                            ? "h-full w-11 shrink-0"
                            : "h-full min-w-0 shrink-0 grow",
                      item.active
                        ? "bg-card text-foreground shadow-nf"
                        : "text-muted-foreground hover:text-foreground",
                    )}
                  >
                    <Ripple hoverOpacity={0} pressedOpacity={0.05} duration={100} />
                    <item.Icon
                      className={cn(
                        "size-[1.125rem] shrink-0",
                        item.active && "text-primary",
                      )}
                    />
                    <div className="max-w-full truncate text-[0.625rem] font-medium leading-none tabular-nums">
                      {item.count}
                    </div>
                  </button>
                );
              })}
            </div>
            {classicScrollable && classicScroll.left ? (
              <span
                aria-hidden="true"
                data-testid="view-switcher-arrow-left"
                className="pointer-events-none absolute left-0.5 top-1/2 -translate-y-1/2 text-muted-foreground/70"
              >
                <ChevronLeft className="size-3.5" />
              </span>
            ) : null}
            {classicScrollable && classicScroll.right ? (
              <span
                aria-hidden="true"
                data-testid="view-switcher-arrow-right"
                className="pointer-events-none absolute right-0.5 top-1/2 -translate-y-1/2 text-muted-foreground/70"
              >
                <ChevronRight className="size-3.5" />
              </span>
            ) : null}
          </div>
        ) : null}

        {!isClassic && !switchable ? (
          <div className={cn(TRIGGER_CLASS, "cursor-default")}>
            <ViewTriggerContent
              icon={activeIcon}
              label={activeLabel}
              count={activeCount}
              withChevron={false}
            />
          </div>
        ) : null}

        {!isClassic && switchable ? (
          <Popover.Root isOpen={open} onOpenChange={setOpen}>
            <Popover.Trigger
              render={(triggerProps) => {
                const { className: triggerClassName, ...rest } = triggerProps;
                // HeroUI 的 Trigger render 参数按原生元素标注；交给 HeroUI Button 渲染，
                // 去掉 onClick 的 HTMLElement 类型冲突（运行时属性原样透传）
                const buttonProps = rest as unknown as ButtonProps;
                return (
                  <Button
                    {...buttonProps}
                    type="button"
                    aria-label={triggerLabel}
                    data-testid="view-switcher-trigger"
                    className={cn(
                      TRIGGER_CLASS,
                      "hover:bg-secondary/70",
                      triggerClassName,
                    )}
                  >
                    <ViewTriggerContent
                      icon={
                        pluginActive ? (
                          <ViewIcon
                            icon={activePlugin.icon}
                            className="size-[1.125rem] -translate-y-0 text-primary"
                          />
                        ) : (
                          activeIcon
                        )
                      }
                      label={pluginActive ? activePlugin.label : activeLabel}
                      count={pluginActive ? null : activeCount}
                      withChevron
                    />
                  </Button>
                );
              }}
            />
            <Popover.Content
              placement="bottom start"
              className="w-[17rem] max-w-[calc(100vw-2rem)] p-1.5"
            >
              <div
                data-testid="view-switcher-board"
                className="flex flex-col gap-1"
              >
                <div
                  id={boardTitleId}
                  className="px-1.5 pb-0.5 pt-0.5 text-[0.625rem] font-medium tracking-wide text-muted-foreground"
                >
                  {t("content_type.switch_view")}
                </div>
                <div
                  role="group"
                  aria-labelledby={boardTitleId}
                  className="grid max-h-[min(60vh,18rem)] grid-cols-2 gap-1 overflow-y-auto overscroll-contain"
                >
                  {visibleItems.map((type) => {
                    const item = resolveViewItem(type);
                    return (
                      <button
                        key={type}
                        type="button"
                        data-testid="view-switcher-board-item"
                        data-type={type}
                        aria-pressed={item.active}
                        onClick={item.onPick}
                        className={cn(
                          "relative flex min-w-0 items-center gap-2 rounded-xl px-2 py-2 text-left outline-none transition-colors duration-150 focus-visible:ring-2 focus-visible:ring-ring",
                          item.active
                            ? "bg-secondary/70"
                            : "hover:bg-item-hover",
                        )}
                      >
                        <span
                          className={cn(
                            "flex size-8 shrink-0 items-center justify-center rounded-[10px] transition-colors",
                            item.active
                              ? "bg-card text-primary shadow-nf"
                              : "bg-secondary/60 text-muted-foreground",
                          )}
                        >
                          <item.Icon className="size-[1.125rem]" />
                        </span>
                        <span className="flex min-w-0 flex-1 flex-col gap-1">
                          <span className="truncate text-[0.8125rem] font-medium leading-none text-foreground">
                            {item.label}
                          </span>
                          <span className="text-[0.625rem] leading-none tabular-nums text-muted-foreground">
                            {item.count}
                          </span>
                        </span>
                      </button>
                    );
                  })}
                </div>
              </div>
            </Popover.Content>
          </Popover.Root>
        ) : null}
      </div>

      {sortedPluginViews.length > 0 && (
        <div
          data-testid="view-switcher-plugin"
          className="mt-1.5 border-t border-border/60 pt-1.5"
        >
          <div className="px-2.5 text-[0.625rem] font-medium uppercase tracking-wider text-muted-foreground/70">
            {t("sidebar.plugin_views")}
          </div>
          <div className="mt-0.5 space-y-px">
            {sortedPluginViews.map((view) => {
              const key = pluginViewKey(view);
              return (
                <button
                  key={key}
                  type="button"
                  data-testid="view-switcher-plugin-item"
                  data-plugin={view.plugin}
                  data-active={activePluginView === key}
                  className={cn(feedItemStyles, "pl-2.5")}
                  title={`${view.label} · ${view.plugin}`}
                  onClick={() => onSelectPluginView?.(key)}
                >
                  <span className={sidebarItemIconStyles}>
                    <ViewIcon icon={view.icon} />
                  </span>
                  <span className="grow truncate">{view.label}</span>
                  <span className="shrink-0 truncate text-[0.6875rem] text-muted-foreground/70">
                    {view.plugin}
                  </span>
                </button>
              );
            })}
          </div>
        </div>
      )}
    </div>
  );
}
