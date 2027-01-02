import { useEffect, useMemo, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { cn } from "@/lib/utils";
import { useFeeds } from "@/hooks/useFeeds";
import { useRecommendedCount, useUnreadCounts } from "@/hooks/useEntries";
import { BookmarkIcon } from "@/components/ui/icons";
import {
  CONTENT_TYPE_ORDER,
  allViewMeta,
  contentTypeMeta,
  recommendedMeta,
} from "@/lib/content-type-meta";
import { useUISettingKey } from "@/hooks/useUISettings";
import { setMobileTabBarHidden } from "@/stores/mobile-tab-bar-store";
import type { ContentType, ListViewType } from "@/types/api";
import type { AppearanceViewType } from "@/types/settings";

type MobileTabType = AppearanceViewType;

interface MobileTabBarProps {
  contentType: ListViewType;
  /** 按外观设置顺序排列的一级视图（内容类型 + 收藏 + 推荐，均可排序/隐藏） */
  visibleViewTypes: AppearanceViewType[];
  onSelect: (type: ListViewType) => void;
  /** 收藏视图（与内容类型平级，可在外观「分类视图」里排序/隐藏） */
  favoritesActive?: boolean;
  onSelectFavorites?: () => void;
  favoritesCount?: number;
}

/** 低于这个滚动位置一律算「在顶部」，此时底栏必须可见。 */
const TOP_RESET_THRESHOLD_PX = 6;
/** 方向切换后的静默期，避免惯性滚动中来回翻。 */
const DIRECTION_LOCK_MS = 300;
/** 滚动停下多久后认为手势结束，允许下一帧重新判定方向。 */
const SCROLL_SETTLE_MS = 140;
/** 触发隐藏/显示的最小位移，滤掉像素级抖动。 */
const DIRECTION_DELTA_PX = 2;
/** 收起后多久做一次落地校正（一次性，非常驻）。 */
const FALLBACK_CHECK_MS = 600;

/**
 * 移动端底部内容类型导航。
 *
 * 当前移动端没有任何常驻导航：切换内容类型必须先进侧栏，搜索要从桌面快捷键进，
 * 详情页一开就只剩返回。这个底栏把内容类型与收藏做成常驻一级入口，
 * 44×44 以上点击区域、56px 栏高 + 底部安全区，正文区对应留出底部 padding。
 *
 * 收起逻辑有两处必须守住，否则会出现「已经在顶部、底栏还是不见」：
 * 1. 「到顶」的判定要排在方向静默期之前——静默期只用来压制方向抖动，
 *    不能把回顶事件一起吞掉，否则 300ms 内滑回顶部就再没有事件把它叫回来。
 * 2. `last` 每次滚动都要更新，不能只在非静默分支更新，否则静默期结束后的
 *    第一帧会拿陈旧基准算出巨大位移，方向直接判反。
 */
export function MobileTabBar({
  contentType,
  visibleViewTypes,
  onSelect,
  favoritesActive = false,
  onSelectFavorites,
  favoritesCount = 0,
}: MobileTabBarProps) {
  const { t } = useTranslation();
  const [hidden, setHidden] = useState(false);

  // 同步给全局迷你播放条：tab 收起时迷你条滑到底部，tab 回来时被顶回去。
  useEffect(() => {
    setMobileTabBarHidden(hidden);
  }, [hidden]);
  useEffect(
    () => () => {
      setMobileTabBarHidden(false);
    },
    [],
  );

  useEffect(() => {
    let last = window.scrollY;
    let lockUntil = 0;
    let settleTimer = 0;

    /** 到顶就无条件展开，静默期与方向都不参与判断。 */
    const revealIfAtTop = () => {
      if (window.scrollY > TOP_RESET_THRESHOLD_PX) return;
      lockUntil = 0;
      setHidden(false);
    };

    const update = () => {
      const y = window.scrollY;
      const dy = y - last;
      last = y;
      if (y <= TOP_RESET_THRESHOLD_PX) {
        lockUntil = 0;
        setHidden(false);
        return;
      }
      if (performance.now() < lockUntil) return;
      if (dy > DIRECTION_DELTA_PX) {
        setHidden(true);
        lockUntil = performance.now() + DIRECTION_LOCK_MS;
      } else if (dy < -DIRECTION_DELTA_PX) {
        setHidden(false);
        lockUntil = performance.now() + DIRECTION_LOCK_MS;
      }
    };

    // 惯性滚动停止、程序化跳转（点底栏回顶、路由回填）之后都不会再有 scroll 事件，
    // 这里补一次落地校正，把静默期清掉并按真实位置对齐显隐。
    const handleSettle = () => {
      window.clearTimeout(settleTimer);
      settleTimer = window.setTimeout(() => {
        lockUntil = 0;
        revealIfAtTop();
      }, SCROLL_SETTLE_MS);
    };

    const onScroll = () => {
      update();
      handleSettle();
    };

    // 滚动位置整体换掉但不派发 scroll 的场合：页面从缓存恢复、旋转屏幕、切内容类型。
    // 这些是真正的「换了上下文」，静默期也该一起清掉。
    const resyncAll = () => {
      last = window.scrollY;
      lockUntil = 0;
      revealIfAtTop();
    };

    // `resize` 在移动端是滚动过程中的高频副作用（iOS 地址栏/工具栏收放、软键盘弹出），
    // 不是上下文切换。这里只校正基准值，不能清静默期——否则正在防抖的那一刻把防抖关掉，
    // 滚动中任何一次向上抖动都会把底栏闪出来。
    const syncBaseline = () => {
      last = window.scrollY;
      revealIfAtTop();
    };

    window.addEventListener("scroll", onScroll, { passive: true });
    window.addEventListener("pageshow", resyncAll);
    window.addEventListener("resize", syncBaseline);
    window.addEventListener("orientationchange", resyncAll);
    resyncAll();

    return () => {
      window.clearTimeout(settleTimer);
      window.removeEventListener("scroll", onScroll);
      window.removeEventListener("pageshow", resyncAll);
      window.removeEventListener("resize", syncBaseline);
      window.removeEventListener("orientationchange", resyncAll);
    };
    // 内容类型换了就是另一份列表，沿用上一份的收起状态只会让底栏凭空消失。
  }, [contentType, favoritesActive]);

  // 兜底：有些回到顶部的路径根本不派发 scroll（详情页返回时恢复滚动位置、
  // 列表重挂载、iOS 惯性滚动被系统接管），只靠事件会把底栏永远留在屏幕外。
  // 这里只补「一次性」校正，不做常驻轮询——收起态恰好是「用户在读长文」的常态，
  // 4Hz 的定时器会一直跑下去。
  useEffect(() => {
    if (!hidden) return;
    const reveal = () => {
      if (window.scrollY <= TOP_RESET_THRESHOLD_PX) setHidden(false);
    };
    // 落地一次校正，覆盖「位置已经变了但没有任何事件」的情况
    const timer = window.setTimeout(reveal, FALLBACK_CHECK_MS);
    // 滚动真正结束时浏览器会派发 scrollend（Safari 17+/Chrome 114+），比定时器准
    window.addEventListener("scrollend", reveal);
    // 后台标签页回到前台时校正一次
    document.addEventListener("visibilitychange", reveal);
    return () => {
      window.clearTimeout(timer);
      window.removeEventListener("scrollend", reveal);
      document.removeEventListener("visibilitychange", reveal);
    };
  }, [hidden]);

  const { data: feeds } = useFeeds();
  const { data: unreadCountsData } = useUnreadCounts();
  const recommendedCount = useRecommendedCount().data?.count ?? 0;

  const counts = useMemo(() => {
    const total: Record<ContentType, number> = {
      article: 0,
      picture: 0,
      notification: 0,
      social: 0,
      video: 0,
      podcast: 0,
    };
    const unread = unreadCountsData?.counts ?? {};
    for (const feed of feeds ?? []) {
      total[feed.type] += unread[feed.id] ?? 0;
    }
    return total;
  }, [feeds, unreadCountsData]);

  const visibleTabs = visibleViewTypes.filter((type) => {
    if (type === "favorites") return Boolean(onSelectFavorites);
    if (type === "recommended") return true;
    if (type === "allview") return true;
    return CONTENT_TYPE_ORDER.includes(type);
  });
  // 顺序与显隐完全跟随分类视图配置；推荐不再固定置顶。
  const tabs: MobileTabType[] = visibleTabs;
  // 2026-12-24：设置里可选「经典 / 面板」（viewSwitcherStyle），桌面侧栏与移动底栏共用。
  // - 经典（classic）：恢复原贴底通栏，≤6 个视图按原样等分撑满；> 6 个改固定 56px
  //   宽的单行横滑轨道，视图特别多时可左右滑动，不会把每个 tab 挤成看不清的小块。
  // - 面板（panel）：悬浮胶囊，≤5 个 fit 居中、≥6 个固定宽度横滑 rail。
  // 移动端始终只有滑动效果（不跟随桌面「视图切换滑动方式」的挤压 / 换行），
  // 横向滚动层 + 当前 tab 居中定位；界面字号放大 / 超窄屏溢出时也能横滑。
  const viewSwitcherStyle = useUISettingKey("viewSwitcherStyle");
  const isClassic = viewSwitcherStyle !== "panel";
  const dense = isClassic ? tabs.length > 6 : tabs.length > 5;
  const scrollerRef = useRef<HTMLDivElement | null>(null);
  // 底栏实际内容高度（不含安全区）：经 CSS 变量同步给正文底部 padding，
  // 折行多行变高时末尾卡片不再被底栏遮挡。
  const barMeasureRef = useRef<HTMLDivElement | null>(null);
  const tabRefs = useRef<
    Partial<Record<MobileTabType, HTMLButtonElement | null>>
  >({});
  const activeTab: MobileTabType = favoritesActive
    ? "favorites"
    : contentType;
  const centeredOnceRef = useRef(false);
  useEffect(() => {
    const el = barMeasureRef.current;
    if (!el) return;
    const update = () => {
      document.documentElement.style.setProperty(
        "--mobile-tab-bar-h",
        `${el.offsetHeight}px`,
      );
    };
    update();
    let ro: ResizeObserver | null = null;
    if (typeof ResizeObserver !== "undefined") {
      ro = new ResizeObserver(update);
      ro.observe(el);
    }
    return () => {
      ro?.disconnect();
    };
  }, [isClassic, tabs.length]);
  useEffect(
    () => () => {
      document.documentElement.style.removeProperty("--mobile-tab-bar-h");
    },
    [],
  );
  useEffect(() => {
    const scroller = scrollerRef.current;
    const tab = tabRefs.current[activeTab];
    if (!scroller || !tab) return;
    // fit 模式只有内容确实溢出（大字号 / 超窄屏）时才需要滚动定位
    if (!dense && scroller.scrollWidth <= scroller.clientWidth) return;
    const reduceMotion =
      document.documentElement.dataset.reduceMotion === "true" ||
      window.matchMedia?.("(prefers-reduced-motion: reduce)")?.matches === true;
    const animate = centeredOnceRef.current && !reduceMotion;
    centeredOnceRef.current = true;
    const scrollerRect = scroller.getBoundingClientRect();
    const tabRect = tab.getBoundingClientRect();
    const left =
      scroller.scrollLeft +
      (tabRect.left - scrollerRect.left) -
      (scrollerRect.width - tabRect.width) / 2;
    scroller.scrollTo?.({
      left: Math.max(0, left),
      behavior: animate ? "smooth" : "auto",
    });
  }, [activeTab, dense, isClassic]);

  if (tabs.length === 0) return null;

  const renderTab = (type: MobileTabType, widthClass: string) => {
    if (type === "recommended") {
      const active = !favoritesActive && contentType === "recommended";
      const Icon = recommendedMeta.icon;
      return (
        <button
          key="recommended"
          ref={(el) => {
            tabRefs.current.recommended = el;
          }}
          type="button"
          role="tab"
          data-testid="mobile-tab-recommended"
          aria-selected={active}
          aria-current={active ? "page" : undefined}
          onClick={() => onSelect("recommended")}
          className={cn(
            "relative flex h-full flex-col items-center justify-center gap-0.5 outline-none transition-colors duration-200 active:scale-[0.96]",
            widthClass,
            active ? "text-accent" : "text-muted-foreground",
          )}
        >
          <span
            className={cn(
              "relative flex h-8 w-12 items-center justify-center rounded-full transition-colors duration-200",
              active && "bg-accent/12",
            )}
          >
            <Icon className="size-[21px]" />
            {recommendedCount > 0 ? (
              <span
                className={cn(
                  "absolute -right-1 -top-1 flex h-4 min-w-4 items-center justify-center rounded-full px-1 text-[9px] font-semibold leading-none tabular-nums",
                  active
                    ? "bg-accent text-accent-foreground"
                    : "bg-default text-muted-foreground",
                )}
              >
                {recommendedCount}
              </span>
            ) : null}
          </span>
          <span className="max-w-full truncate px-1 text-[10px] font-semibold leading-3">
            {t(recommendedMeta.labelKey)}
          </span>
        </button>
      );
    }
    if (type === "favorites") {
      const active = favoritesActive;
      return (
        <button
          key="favorites"
          ref={(el) => {
            tabRefs.current.favorites = el;
          }}
          type="button"
          role="tab"
          data-testid="mobile-tab-favorites"
          aria-selected={active}
          aria-current={active ? "page" : undefined}
          onClick={onSelectFavorites}
          className={cn(
            "relative flex h-full flex-col items-center justify-center gap-0.5 outline-none transition-colors duration-200 active:scale-[0.96]",
            widthClass,
            active ? "text-accent" : "text-muted-foreground",
          )}
        >
          <span
            className={cn(
              "relative flex h-8 w-12 items-center justify-center rounded-full transition-colors duration-200",
              active && "bg-accent/12",
            )}
          >
            <BookmarkIcon className="size-[21px]" />
            {favoritesCount > 0 ? (
              <span
                className={cn(
                  "absolute -right-1 -top-1 flex h-4 min-w-4 items-center justify-center rounded-full px-1 text-[9px] font-semibold leading-none tabular-nums",
                  active
                    ? "bg-accent text-accent-foreground"
                    : "bg-default text-muted-foreground",
                )}
              >
                {favoritesCount}
              </span>
            ) : null}
          </span>
          <span className="max-w-full truncate px-1 text-[10px] font-semibold leading-3">
            {t("content_type.favorites")}
          </span>
        </button>
      );
    }
    if (type === "allview") {
      const active = !favoritesActive && contentType === "allview";
      const Icon = allViewMeta.icon;
      const allViewCount = CONTENT_TYPE_ORDER.reduce(
        (sum, contentTypeKey) => sum + (counts[contentTypeKey] ?? 0),
        0,
      );
      return (
        <button
          key="allview"
          ref={(el) => {
            tabRefs.current.allview = el;
          }}
          type="button"
          role="tab"
          data-testid="mobile-tab-allview"
          aria-selected={active}
          aria-current={active ? "page" : undefined}
          onClick={() => onSelect("allview")}
          className={cn(
            "relative flex h-full flex-col items-center justify-center gap-0.5 outline-none transition-colors duration-200 active:scale-[0.96]",
            widthClass,
            active ? "text-accent" : "text-muted-foreground",
          )}
        >
          <span
            className={cn(
              "relative flex h-8 w-12 items-center justify-center rounded-full transition-colors duration-200",
              active && "bg-accent/12",
            )}
          >
            <Icon className="size-[21px]" />
            {allViewCount > 0 ? (
              <span
                className={cn(
                  "absolute -right-1 -top-1 flex h-4 min-w-4 items-center justify-center rounded-full px-1 text-[9px] font-semibold leading-none tabular-nums",
                  active
                    ? "bg-accent text-accent-foreground"
                    : "bg-default text-muted-foreground",
                )}
              >
                {allViewCount}
              </span>
            ) : null}
          </span>
          <span className="max-w-full truncate px-1 text-[10px] font-semibold leading-3">
            {t(allViewMeta.labelKey)}
          </span>
        </button>
      );
    }
    const meta = contentTypeMeta[type];
    const Icon = meta.icon;
    const active = !favoritesActive && contentType === type;
    const count = counts[type] ?? 0;
    return (
      <button
        key={type}
        ref={(el) => {
          tabRefs.current[type] = el;
        }}
        type="button"
        role="tab"
        aria-selected={active}
        aria-current={active ? "page" : undefined}
        onClick={() => onSelect(type)}
        className={cn(
          "relative flex h-full flex-col items-center justify-center gap-0.5 outline-none transition-colors duration-200 active:scale-[0.96]",
          widthClass,
          active ? "text-accent" : "text-muted-foreground",
        )}
      >
        <span
          className={cn(
            "relative flex h-8 w-12 items-center justify-center rounded-full transition-colors duration-200",
            active && "bg-accent/12",
          )}
        >
          <Icon className="size-[21px]" />
          {count > 0 ? (
            <span
              className={cn(
                "absolute -right-1 -top-1 flex h-4 min-w-4 items-center justify-center rounded-full px-1 text-[9px] font-semibold leading-none tabular-nums",
                active
                  ? "bg-accent text-accent-foreground"
                  : "bg-default text-muted-foreground",
              )}
            >
              {count}
            </span>
          ) : null}
        </span>
        <span className="max-w-full truncate px-1 text-[10px] font-semibold leading-3">
          {t(meta.labelKey)}
        </span>
      </button>
    );
  };

  if (isClassic) {
    return (
      <nav
        aria-label={t("content_type.nav_label")}
        data-state={hidden ? "hidden" : "open"}
        data-style="classic"
        inert={hidden}
        className={cn(
          "mobile-tab-bar fixed inset-x-0 bottom-0 z-20 border-t border-border/50 bg-background/75 pb-[env(safe-area-inset-bottom)] shadow-[0_-1px_0_rgba(0,0,0,0.03)] backdrop-blur-xl transition-transform duration-300 ease-out",
          hidden ? "translate-y-full" : "translate-y-0",
        )}
      >
        <div
          ref={(el) => {
            scrollerRef.current = el;
            barMeasureRef.current = el;
          }}
          data-testid="mobile-tab-scroller"
          className="mx-auto w-full max-w-md overflow-x-auto overscroll-x-contain [scrollbar-width:none] [&::-webkit-scrollbar]:hidden"
        >
          <div
            role="tablist"
            data-layout={dense ? "rail" : "fit"}
            className={cn(
              "flex items-stretch",
              dense ? "h-14 w-max min-w-full justify-center" : "h-14 w-full",
            )}
          >
            {tabs.map((type) =>
              renderTab(type, dense ? "w-14 shrink-0" : "min-w-0 flex-1"),
            )}
          </div>
        </div>
      </nav>
    );
  }

  return (
    <nav
      aria-label={t("content_type.nav_label")}
      data-state={hidden ? "hidden" : "open"}
      data-style="panel"
      inert={hidden}
      className={cn(
        "mobile-tab-bar pointer-events-none fixed inset-x-0 bottom-0 z-20 flex justify-center px-3 pb-[env(safe-area-inset-bottom)] transition-transform duration-300 ease-out",
        hidden ? "translate-y-full" : "translate-y-0",
      )}
    >
      {/* 2026-12-23 重做：悬浮胶囊底栏（不再是贴底通栏）。宽度随视图数收放：
          1–2 个视图时是一颗小胶囊居中；6 个以上在胶囊内单行横滑，高度恒为 56px。 */}
      <div ref={barMeasureRef} className="flex w-full justify-center pt-1 pb-2">
        <div className="pointer-events-auto flex max-w-full min-w-0 overflow-hidden rounded-2xl border border-border/50 bg-background/85 shadow-[0_8px_24px_rgba(0,0,0,0.10)] backdrop-blur-xl">
        <div
          ref={scrollerRef}
          data-testid="mobile-tab-scroller"
          className="min-w-0 overflow-x-auto overscroll-x-contain [scrollbar-width:none] [&::-webkit-scrollbar]:hidden"
        >
          <div
            role="tablist"
            data-layout={dense ? "rail" : "fit"}
            className={cn(
              "mx-auto flex h-14 w-max min-w-full items-stretch justify-center",
              dense && "px-0.5",
            )}
          >
            {tabs.map((type) =>
              renderTab(
                type,
                dense
                  ? "w-14 shrink-0"
                  : "w-[clamp(44px,18vw,5.5rem)] shrink-0",
              ),
            )}
          </div>
        </div>
        </div>
      </div>
    </nav>
  );
}
