import { useState } from "react";
import { useTranslation } from "react-i18next";
import { Badge, ToggleButton } from "@heroui/react";
import {
  AlignJustify,
  Filter,
  Images,
  LayoutGrid,
  LayoutList,
  MoreHorizontal,
  Star,
} from "lucide-react";
import { cn } from "@/lib/utils";
import type { RefreshStatus } from "@/api";
import { InfoHint } from "@/components/settings/settings-primitives";
import { RefreshTooltip } from "./RefreshTooltip";
import {
  EntryViewOptions,
  type EntryViewOptionsView,
} from "./EntryViewOptions";
import {
  BackIcon,
  CircleOutlineIcon,
  CircleFilledIcon,
  CheckCircleIcon,
  FileTextIcon,
  MarkAboveReadIcon,
  MenuIcon,
  SearchIcon,
  RefreshIcon,
  RefreshSpinner,
} from "@/components/ui/icons";
import {
  ContextMenu,
  ContextMenuContent,
  ContextMenuItem,
  ContextMenuTrigger,
} from "@/components/ui/context-menu";
import { dispatchScrollToTop } from "@/hooks/useScrollToTop";
import { PluginSlot } from "@/plugins/PluginSlot";
import {
  MobileActionSheet,
  MobileActionSheetItem,
} from "@/components/mobile/MobileActionSheet";

/**
 * 23-1：星标视图那颗「只看当前视图」的图标（接 20-2）。
 *
 * 这颗按钮的语义是**把星标列表收窄到当前内容类型（当前视图）**，不是「星标」本身 ——
 * 侧栏那一行已经写着「星标」，所以这里该表达的是「范围 = 当前视图」。
 * 原来的五角星与旁边的星标概念撞脸，用户反馈有歧义（2026-09-18）。
 *
 * 候选（都用项目里已在用的 lucide，32px 圆钮里显示 16px；选中态给 `fill-current` 实心化，
 * 与相邻那颗「未读」的实心/描边语汇一致）：
 *   A. `Filter`（漏斗）—— **默认选它**：最直白的「只显示筛出来的这一部分」
 *   B. `ListFilter`（列表 + 漏斗）—— 更强调「当前这个列表」
 *   C. `Focus`（准星）—— 更强调「聚焦在当前视图」
 * 换档只改这一行。
 */
const StarredViewIcon = Filter;

interface EntryListHeaderProps {
  title: string;
  /** 标题旁的问号说明（推荐视图：画像/判定状态动态文案；空字符串时不渲染） */
  titleHint?: string;
  /** 标题下的一行说明（如「已静音」视图的解释） */
  subtitle?: string;
  unreadCount: number;
  unreadOnly: boolean;
  onToggleUnreadOnly: () => void;
  /**
   * 58-1（用户 2026-10-29）：「星标视图里别显示这颗已读/未读切换」——
   * 星标本来就是看过了才收藏的，切「只看未读」没有意义。
   * 不传 = 显示（其余视图一行不动）。
   */
  showUnreadToggle?: boolean;
  onMarkAllRead: () => void;
  /**
   * 把可视区域以上（已滚出屏幕上方的）未读条目标为已读。
   *
   * EntryListHeader 也被图片视图（PictureMasonry）复用，而那边没有「可视区索引」，
   * 所以这里做成可选：不传时列表头仍是旧的「全部已读」按钮（图片视图行为与样式零变化）；
   * 传了才切到「左键标上方为已读 + 右键菜单全部已读」这套。
   */
  onMarkAboveVisibleRead?: () => void;
  /**
   * 已读按钮左键执行的动作（全局设置「外观 → 视图 → 已读按钮」）：
   * `all` = 全部标记已读（默认）；`above` = 可视区域以上标为已读。
   * 无论选哪个，右键菜单始终提供「另一个」动作。
   */
  markReadAction?: "all" | "above";
  /** 刷新当前选中范围（文件夹 / 单个源 / 某个视图） */
  onRefresh?: () => void;
  /**
   * 右侧刷新按钮的语义（2027-01-01）：
   * - `feeds`（默认）：刷新订阅，悬浮显示订阅刷新浮层，转圈显示剩余源数；
   * - `ranking`：推荐页改走「立即重排推荐」（原题旁按钮的逻辑），不显示订阅刷新
   *   进度浮层/源数，转圈只用旋转图标。
   */
  refreshKind?: "feeds" | "ranking";
  /** 强制拉取当前范围（用户 11-19：忽略缓存标记整轮重抓；右键刷新图标出这个菜单） */
  onForceRefresh?: () => void;
  /**
   * 12-6：星标视图下多一档「只查看当前视图」（只看当前内容类型的星标）。
   * 带了这个回调才渲染这一档 —— 星标视图以外没有意义。
   */
  starredViewOnly?: boolean;
  onToggleStarredViewOnly?: () => void;
  /** 第二栏「星标」按钮的选中态（当前是否在星标视图） */
  starredActive?: boolean;
  /**
   * 切换星标视图：在第二栏已读/未读切换的右侧加一颗星标按钮。
   * 不传则不渲染（其它复用本组件的视图不受影响）。
   */
  onToggleStarred?: () => void;
  /**
   * 星标按钮上的数量徽标：按当前条目列表口径算出的星标数（0 不显示，>99 显示 99+）。
   */
  starredCount?: number;
  isRefreshing?: boolean;
  /** 本次刷新待刷新的源总数 */
  refreshTotal?: number;
  /** 本次刷新已完成的源数 */
  refreshCompleted?: number;
  /** 后端轮询到的刷新状态（悬浮浮层用：进度/逐源结果/上次摘要） */
  refreshStatus?: RefreshStatus;
  scrollToTopScope?: string;
  isMobile?: boolean;
  onMenuClick?: () => void;
  isTablet?: boolean;
  onToggleSidebar?: () => void;
  sidebarVisible?: boolean;
  /**
   * 28-1：文章视图的「展示方式」切换。
   * 不传这两项就不渲染那颗按钮 —— 其它视图行为不变。
   * 28-6：按钮位置按用户要求放在**标题文字的右边**（不是标题左边）。
   * 实验布局批：档位由 `articleLayoutOrder`（已按实验可见性过滤）驱动循环。
   */
  articleLayout?: "list" | "inoreader" | "rows";
  onToggleArticleLayout?: () => void;
  /**
   * 实验布局批：文章视图可切换的档位顺序（已按实验可见性过滤好的）。
   * 顶栏按钮据此算「下一档」；长度 ≤1 时调用方不传 onToggleArticleLayout，按钮自然不渲染。
   * 缺省为常规两档（传统三栏 → 列表），兼容旧调用。
   */
  articleLayoutOrder?: Array<"list" | "inoreader" | "rows">;
  /** 通知视图可切换排布档：timeline（时间轴，默认）/ cards（卡片流）。 */
  notificationLayout?: "timeline" | "cards";
  onToggleNotificationLayout?: () => void;
  /** 顶栏按钮据此算「下一档」；长度 ≤1 时不渲染。 */
  notificationLayoutOrder?: Array<"timeline" | "cards">;
  /**
   * 28-7：图片视图的「展示方式」切换（网格 ⇄ 悬停大图，两档循环）。
   * 同上，不传则不渲染。
   */
  pictureLayout?: "grid" | "hover";
  onTogglePictureLayout?: () => void;
  /**
   * 实验布局批：图片视图可切换的档位顺序（已按实验可见性过滤好的）。
   * 顶栏按钮据此算「下一档」；长度 ≤1 时调用方不传 onTogglePictureLayout，按钮自然不渲染。
   * 缺省为两档（网格 → 悬停大图），兼容旧调用。
   */
  pictureLayoutOrder?: Array<"grid" | "hover">;
  /**
   * 视频视图布局：grid（多列缩略图墙，默认）/ list（横向列表，每行一个）。
   * 不传 onToggleVideoLayout 就不渲染这颗按钮。
   */
  videoLayout?: "grid" | "list";
  onToggleVideoLayout?: () => void;
  /**
   * 52-4：从条目点源名跳进来的订阅 → 标题左边多一颗「返回」，
   * 点了回到跳转前的样子（上一个选中是文件夹就回文件夹，正看着某条详情也一并还原）。
   * 不传（没跳转过来）就不渲染 —— 与 articleLayout / pictureLayout 同一口径。
   */
  onBackFromFeedJump?: () => void;
  /**
   * 56-15：插件 toolbar 挂点的选中态（列表里当前选中的条目 id，没有就空数组）。
   * 工具栏本身不持选中状态，由调用方传 —— `selection:"multi"` 的插件项因此在
   * 「没有选中条目」时自然不出现（那类项是「对选中的若干条做事」）。
   */
  selectedEntryIds?: string[];
  /** 向下滚动时收起这条列表 TOP 栏（桌面与手机共用同一套方向判定） */
  hidden?: boolean;
  /** 移动端顶栏的搜索入口；不传则不渲染搜索按钮 */
  onSearchClick?: () => void;
  /**
   * 当前条目栏所属视图（推荐 / 文章 / 图片 / 通知 / 社交 / 视频 / 播客）。
   * 传入后桌面标题旁渲染「查看选项」触发按钮；星标（收藏）视图下不渲染。
   * 不传则不渲染（复用本组件的其它视图行为零变化）。
   */
  entryView?: EntryViewOptionsView;
}

export function EntryListHeader({
  title,
  titleHint,
  subtitle,
  onBackFromFeedJump,
  unreadCount,
  unreadOnly,
  showUnreadToggle = true,
  onToggleUnreadOnly,
  onMarkAllRead,
  onMarkAboveVisibleRead,
  markReadAction,
  onRefresh,
  refreshKind = "feeds",
  onForceRefresh,
  starredViewOnly,
  onToggleStarredViewOnly,
  starredActive = false,
  onToggleStarred,
  starredCount = 0,
  isRefreshing = false,
  refreshTotal = 0,
  refreshCompleted = 0,
  refreshStatus,
  scrollToTopScope,
  isMobile,
  onMenuClick,
  isTablet,
  onToggleSidebar,
  sidebarVisible,
  articleLayout,
  onToggleArticleLayout,
  articleLayoutOrder,
  notificationLayout,
  onToggleNotificationLayout,
  notificationLayoutOrder,
  pictureLayout,
  onTogglePictureLayout,
  pictureLayoutOrder,
  videoLayout,
  onToggleVideoLayout,
  selectedEntryIds,
  onSearchClick,
  entryView,
  hidden = false,
}: EntryListHeaderProps) {
  const { t } = useTranslation();
  const [moreOpen, setMoreOpen] = useState(false);
  /* 实验布局批：图片可切换档位顺序（已过滤）；只有 ≥2 档才在顶栏给按钮 */
  const pictureOrder: Array<"grid" | "hover"> =
    pictureLayoutOrder && pictureLayoutOrder.length > 0
      ? pictureLayoutOrder
      : ["grid", "hover"];
  const showPictureToggle =
    Boolean(onTogglePictureLayout) && pictureOrder.length > 1;
  /* 顶栏那颗档位按钮：提示文案表达「点下去会变成什么」，所以取下一档的名字 */
  const currentPictureIdx = Math.max(0, pictureOrder.indexOf(pictureLayout ?? "grid"));
  const nextPictureLayoutKey =
    pictureOrder[(currentPictureIdx + 1) % pictureOrder.length];
  /* 实验布局批：文章可切换档位顺序（已过滤：常规 传统三栏→列表，缩略图列表仅在实验开关打开时加入） */
  const articleOrder: Array<"list" | "inoreader" | "rows"> =
    articleLayoutOrder && articleLayoutOrder.length > 0
      ? articleLayoutOrder
      : ["list", "inoreader"];
  const showArticleToggle =
    Boolean(onToggleArticleLayout) && articleOrder.length > 1;
  /* 顶栏那颗档位按钮：提示文案表达「点下去会变成什么」，所以取下一档的名字 */
  const currentArticleIdx = Math.max(0, articleOrder.indexOf(articleLayout ?? "list"));
  const nextArticleLayoutKey: "list" | "inoreader" | "rows" =
    articleOrder[(currentArticleIdx + 1) % articleOrder.length] ?? "inoreader";
  /* 通知视图：时间轴 / 卡片流 两档切换 */
  const notificationOrder: Array<"timeline" | "cards"> =
    notificationLayoutOrder && notificationLayoutOrder.length > 0
      ? notificationLayoutOrder
      : ["timeline", "cards"];
  const showNotificationToggle =
    Boolean(onToggleNotificationLayout) && notificationOrder.length > 1;
  const currentNotificationIdx = Math.max(
    0,
    notificationOrder.indexOf(notificationLayout ?? "timeline"),
  );
  const nextNotificationLayoutKey: "timeline" | "cards" =
    notificationOrder[(currentNotificationIdx + 1) % notificationOrder.length] ??
    "cards";
  /* 视频视图：网格 ⇄ 横向列表 两档切换 */
  const videoOrder: Array<"grid" | "list"> = ["grid", "list"];
  const showVideoToggle = Boolean(onToggleVideoLayout);
  const currentVideoIdx = Math.max(0, videoOrder.indexOf(videoLayout ?? "grid"));
  const nextVideoLayoutKey: "grid" | "list" =
    videoOrder[(currentVideoIdx + 1) % videoOrder.length] ?? "list";

  /*
   * 桌面标题行的「查看选项」复合按钮：除收藏（星标）视图外，7 个内容视图都给入口。
   * 视图标识由调用方通过 entryView 传入；布局视图的当前档位 / 可见档位顺序沿用
   * 既有 article/notification/picture/video 档位状态，非布局视图（推荐/社交/播客）
   * 没有布局档位，current/order 留空。移动端「更多」面板里的布局项原样保留不动。
   */
  const viewOptions: {
    view: EntryViewOptionsView;
    current: string;
    order: readonly string[];
  } | null =
    entryView && !starredActive
      ? {
          view: entryView,
          ...(entryView === "article"
            ? { current: articleLayout ?? "list", order: articleOrder }
            : entryView === "notification"
              ? {
                  current: notificationLayout ?? "timeline",
                  order: notificationOrder,
                }
              : entryView === "picture"
                ? {
                    current: pictureLayout ?? "grid",
                    order: pictureOrder,
                  }
                : entryView === "video"
                  ? { current: videoLayout ?? "grid", order: videoOrder }
                  : entryView === "recommended" || entryView === "allview"
                    ? {
                        current: "mixed",
                        order: ["mixed"] as readonly string[],
                      }
                    : { current: "", order: [] as readonly string[] }),
        }
      : null;

  /*
   * 已读按钮：左键动作由设置 markReadAction 决定（默认 all=全部已读）；
   * 右键菜单 / 「更多」面板始终给「另一个」动作。onMarkAboveVisibleRead 未传
   * （图片视图复用本组件、没有可视区索引）时只有「全部已读」一颗，行为与样式零变化。
   */
  const markPrimaryIsAll =
    !onMarkAboveVisibleRead || (markReadAction ?? "all") === "all";
  const primaryMarkAction = markPrimaryIsAll
    ? onMarkAllRead
    : (onMarkAboveVisibleRead ?? onMarkAllRead);
  const secondaryMarkAction = markPrimaryIsAll
    ? (onMarkAboveVisibleRead ?? onMarkAllRead)
    : onMarkAllRead;
  const secondaryMarkLabel = markPrimaryIsAll
    ? t("entry.mark_visible_above_read")
    : t("entry.mark_all_read");
  /* 未读数随按钮显示：顶栏不再单独占一行「xx 条未读」，读屏/悬浮提示把动作与未读条数一起说清楚。
     「视区以上标为已读」只作用于视区上方、数量与整表未读数不同，所以 above 档不带数字（审查 P2-4）。 */
  const primaryMarkTitle = t(
    markPrimaryIsAll
      ? "entry.mark_all_read_count"
      : "entry.mark_visible_above_read",
    { count: unreadCount },
  );
  const markReadButtonClass =
    "group flex h-8 shrink-0 items-center gap-1 rounded-full px-2 text-foreground transition-colors duration-200 hover:bg-item-hover active:scale-95";
  /* 未读数上限 999+，防止超大数字把动作区挤爆；精确条数仍在 aria-label / title 里（审查 P3-3）。 */
  const markReadCountText = unreadCount > 999 ? "999+" : String(unreadCount);
  const markReadCount = (
    <span className="min-w-[1.5ch] text-center text-xs font-medium leading-none tabular-nums text-muted-foreground transition-colors duration-200 group-hover:text-foreground">
      {markReadCountText}
    </span>
  );
  /* 星标数量徽标：0 不显示，>99 截断成 99+（与旧侧栏角标口径一致） */
  const showStarredBadge = starredCount > 0;
  const starredBadgeLabel = starredCount > 99 ? "99+" : String(starredCount);

  if (isMobile) {
    return (
      <>
        <div className="flex h-11 items-center gap-0.5 px-1">
          {onMenuClick ? (
            <button
              type="button"
              onClick={onMenuClick}
              aria-label={t("actions.show_sidebar")}
              className="-ml-1 flex size-11 shrink-0 items-center justify-center rounded-full text-foreground transition-colors active:bg-item-hover"
            >
              <MenuIcon className="size-5" />
            </button>
          ) : onBackFromFeedJump ? (
            <button
              type="button"
              onClick={onBackFromFeedJump}
              aria-label={t("entry.back_to_previous")}
              className="-ml-1 flex size-11 shrink-0 items-center justify-center rounded-full text-muted-foreground transition-colors active:bg-item-hover"
            >
              <BackIcon className="size-5" />
            </button>
          ) : null}

          <div className="min-w-0 flex-1 px-1">
            <div className="flex items-center gap-1.5">
              <h1
                className="min-w-0 truncate text-[15px] font-bold leading-5 tracking-[-0.01em] text-foreground active:opacity-60"
                onClick={() => dispatchScrollToTop(scrollToTopScope)}
              >
                {title}
              </h1>
              {titleHint ? <InfoHint text={titleHint} /> : null}
            </div>
            {subtitle ? (
              <p className="truncate text-[10px] leading-3 text-muted-foreground">
                {subtitle}
              </p>
            ) : null}
          </div>

          {/* 右侧动作区直接沿用 Web 端同一套：按钮 size-8、间距 gap-0.5、各图标尺寸按 Web 端
              （刷新/全部已读 size-4、未读切换 size-5），不再在移动端另造一套尺寸。 */}
          {unreadCount > 0 ? (
            <button
              type="button"
              onClick={primaryMarkAction}
              aria-label={primaryMarkTitle}
              title={primaryMarkTitle}
              className={markReadButtonClass}
            >
              {markPrimaryIsAll ? (
                <CheckCircleIcon className="size-4 shrink-0" />
              ) : (
                <MarkAboveReadIcon className="size-4 shrink-0" />
              )}
              {markPrimaryIsAll ? markReadCount : null}
            </button>
          ) : null}
          {showUnreadToggle ? (
            <button
              type="button"
              onClick={onToggleUnreadOnly}
              aria-label={
                unreadOnly ? t("entry.show_all") : t("entry.show_unread_only")
              }
              className={cn(
                "flex size-8 shrink-0 items-center justify-center rounded-full transition-colors active:bg-item-hover",
                unreadOnly ? "text-accent" : "text-muted-foreground",
              )}
            >
              {unreadOnly ? (
                <CircleFilledIcon className="size-5" />
              ) : (
                <CircleOutlineIcon className="size-5" />
              )}
            </button>
          ) : null}
          {onToggleStarred ? (
            /* RAC 的 ToggleButton 会过滤掉原生 title 属性，悬浮提示挂在包裹层上 */
            <Badge.Anchor
              className="inline-flex shrink-0"
              title={
                starredActive ? t("entry.exit_starred") : t("entry.view_starred")
              }
            >
              <ToggleButton
                isIconOnly
                size="sm"
                variant="ghost"
                isSelected={Boolean(starredActive)}
                onChange={onToggleStarred}
                aria-label={
                  starredActive
                    ? t("entry.exit_starred")
                    : t("entry.view_starred")
                }
                {...{
                  "data-testid": "mobile-header-star-toggle",
                  "data-active": starredActive ? "true" : "false",
                }}
                className={cn(
                  "size-8 min-w-8 shrink-0 rounded-full transition-colors duration-200",
                  starredActive
                    ? "text-amber-500 hover:bg-amber-500/10 data-[selected=true]:bg-transparent data-[selected=true]:text-amber-500 data-[selected=true]:hover:bg-amber-500/10"
                    : "text-muted-foreground hover:bg-item-hover",
                )}
              >
                <Star
                  className={cn(
                    "size-4",
                    starredActive && "fill-amber-500",
                  )}
                  strokeWidth={2}
                />
              </ToggleButton>
              {showStarredBadge ? (
                <Badge placement="top-right" size="sm" variant="soft" color="default">
                  <Badge.Label className="text-[10px] leading-none tabular-nums">
                    {starredBadgeLabel}
                  </Badge.Label>
                </Badge>
              ) : null}
            </Badge.Anchor>
          ) : null}
          <button
            type="button"
            onClick={() => setMoreOpen(true)}
            aria-label={t("actions.more")}
            className="-mr-1 flex size-8 shrink-0 items-center justify-center rounded-full text-foreground transition-colors active:bg-item-hover"
          >
            <MoreHorizontal className="size-4" />
          </button>
        </div>

        <MobileActionSheet
          open={moreOpen}
          onOpenChange={setMoreOpen}
          title={title}
        >
          {onSearchClick ? (
            <MobileActionSheetItem
              icon={<SearchIcon className="size-5" />}
              label={t("search.title")}
              onClick={() => {
                setMoreOpen(false);
                onSearchClick();
              }}
            />
          ) : null}
          {onForceRefresh ? (
            <MobileActionSheetItem
              icon={<RefreshIcon className="size-5" />}
              label={t("entry.force_refresh")}
              description={t("entry.force_refresh_hint")}
              onClick={() => {
                setMoreOpen(false);
                onForceRefresh();
              }}
            />
          ) : null}
          {unreadCount > 0 && onMarkAboveVisibleRead ? (
            <MobileActionSheetItem
              icon={
                markPrimaryIsAll ? (
                  <MarkAboveReadIcon className="size-5" />
                ) : (
                  <CheckCircleIcon className="size-5" />
                )
              }
              label={secondaryMarkLabel}
              onClick={() => {
                setMoreOpen(false);
                secondaryMarkAction();
              }}
            />
          ) : null}
          {onToggleStarredViewOnly ? (
            <MobileActionSheetItem
              icon={<StarredViewIcon className="size-5" />}
              label={t("sidebar.starred_view")}
              selected={Boolean(starredViewOnly)}
              onClick={() => {
                setMoreOpen(false);
                onToggleStarredViewOnly();
              }}
            />
          ) : null}
          {showArticleToggle ? (
            <MobileActionSheetItem
              icon={
                articleLayout === "rows" ? (
                  <FileTextIcon className="size-5" />
                ) : articleLayout === "inoreader" ? (
                  <AlignJustify className="size-5" />
                ) : (
                  <LayoutList className="size-5" />
                )
              }
              label={t(`appearance_view.article_layout_${nextArticleLayoutKey}`)}
              onClick={() => {
                setMoreOpen(false);
                onToggleArticleLayout?.();
              }}
            />
          ) : null}
          {showNotificationToggle ? (
            <MobileActionSheetItem
              icon={
                notificationLayout === "cards" ? (
                  <LayoutGrid className="size-5" />
                ) : (
                  <LayoutList className="size-5" />
                )
              }
              label={t(
                `appearance_view.notification_layout_${nextNotificationLayoutKey}`,
              )}
              onClick={() => {
                setMoreOpen(false);
                onToggleNotificationLayout?.();
              }}
            />
          ) : null}
          {showPictureToggle ? (
            <MobileActionSheetItem
              icon={
                pictureLayout === "hover" ? (
                  <Images className="size-5" />
                ) : (
                  <LayoutGrid className="size-5" />
                )
              }
              label={t(`appearance_view.picture_layout_${nextPictureLayoutKey}`)}
              onClick={() => {
                setMoreOpen(false);
                onTogglePictureLayout?.();
              }}
            />
          ) : null}
          {showVideoToggle ? (
            <MobileActionSheetItem
              icon={
                videoLayout === "list" ? (
                  <LayoutList className="size-5" />
                ) : (
                  <LayoutGrid className="size-5" />
                )
              }
              label={t(`appearance_view.video_layout_${nextVideoLayoutKey}`)}
              onClick={() => {
                setMoreOpen(false);
                onToggleVideoLayout?.();
              }}
            />
          ) : null}
          {(selectedEntryIds?.length ?? 0) > 0 ? (
            <div className="border-t border-border/50 px-4 py-2">
              <PluginSlot
                surface="entry.list.toolbar"
                variant="toolbar"
                selection={{ entryIds: selectedEntryIds ?? [] }}
              />
            </div>
          ) : null}
        </MobileActionSheet>
      </>
    );
  }

  const isRankingRefresh = refreshKind === "ranking";
  const refreshTitle = isRankingRefresh
    ? t("recommended.refresh_ranking")
    : t("entry.refresh_view");
  const refreshControl = onRefresh ? (
    <ContextMenu>
      <ContextMenuTrigger asChild>
        <button
          type="button"
          onClick={() => onRefresh()}
          title={refreshTitle}
          aria-label={refreshTitle}
          aria-busy={isRefreshing}
          className="flex size-8 items-center justify-center rounded-full transition-colors duration-200 hover:bg-item-hover active:scale-95"
        >
          {isRefreshing ? (
            isRankingRefresh ? (
              <RefreshIcon className="size-4 animate-spin" />
            ) : (
              <RefreshSpinner
                remaining={Math.max(0, refreshTotal - refreshCompleted)}
              />
            )
          ) : (
            <RefreshIcon className="size-4" />
          )}
        </button>
      </ContextMenuTrigger>
      <ContextMenuContent>
        <ContextMenuItem onClick={() => onRefresh()}>
          <RefreshIcon className="size-4 shrink-0 text-muted-foreground" />
          {isRankingRefresh
            ? t("recommended.refresh_ranking")
            : t("actions.refresh")}
        </ContextMenuItem>
        {onForceRefresh && (
          <ContextMenuItem onClick={() => onForceRefresh()}>
            <RefreshIcon className="size-4 shrink-0 text-muted-foreground" />
            {t("entry.force_refresh")}
          </ContextMenuItem>
        )}
      </ContextMenuContent>
    </ContextMenu>
  ) : null;

  return (
    <div
      data-testid="entry-list-topbar"
      className={cn(
        // 右侧内边距 16→8px（pl-4 pr-2）：正文栏白卡为露出左圆角与柔影保留了 8px 左留白，
        // 不动这 8px，只把顶栏动作图标整体右移 8px，让「图标→正文栏」视觉间距从 24px 收回 16px。
        "flex items-center justify-between gap-4 overflow-hidden pl-4 pr-2 shrink-0 transition-[max-height,opacity] duration-300 ease-out",
        hidden
          ? "h-0 max-h-0 opacity-0 pointer-events-none"
          : "h-14 max-h-14 opacity-100",
      )}
    >
      <div className="flex min-w-0 flex-1 items-center gap-2">
        {isMobile && onMenuClick && (
          <button
            type="button"
            onClick={onMenuClick}
            className="flex size-11 shrink-0 items-center justify-center rounded-[var(--radius)] transition-colors hover:bg-item-hover -ml-1.5"
          >
            <MenuIcon className="size-5" />
          </button>
        )}
        {isTablet && onToggleSidebar && (
          <button
            type="button"
            onClick={onToggleSidebar}
            title={
              sidebarVisible
                ? t("actions.hide_sidebar")
                : t("actions.show_sidebar")
            }
            className="flex size-11 shrink-0 items-center justify-center rounded-[var(--radius)] transition-all duration-200 ease-[var(--ease-ios)] hover:bg-item-hover active:scale-95 -ml-1.5"
          >
            <MenuIcon className="size-5" />
          </button>
        )}
        {onBackFromFeedJump && (
          /* 52-4：与详情页那颗「返回」同一语汇（BackIcon + 文案），放在标题左边 */
          <button
            type="button"
            onClick={onBackFromFeedJump}
            title={t("entry.back_to_previous")}
            className={cn(
              "-ml-1.5 flex shrink-0 items-center gap-1 rounded-[var(--radius)] px-2 py-1",
              "text-xs text-muted-foreground transition-colors duration-200",
              "hover:bg-item-hover hover:text-foreground",
            )}
          >
            <BackIcon className="size-4" />
          </button>
        )}
        <div className="min-w-0">
          <div className="flex items-center gap-1">
            <h2
              className="truncate text-[0.9375rem] font-bold leading-tight cursor-pointer active:opacity-70 transition-opacity"
              onClick={() => dispatchScrollToTop(scrollToTopScope)}
            >
              {title}
            </h2>
            {titleHint ? <InfoHint text={titleHint} /> : null}
          </div>
          {subtitle ? (
            <span className="block truncate text-xs text-muted-foreground">
              {subtitle}
            </span>
          ) : null}
        </div>
        {/* 桌面标题行的「查看选项」复合按钮：密度档位 + 打开文章（文章视图）。
            旧四档循环圆钮已并入此入口；移动端布局项仍在「更多」面板里。 */}
        {viewOptions && (
          <EntryViewOptions
            view={viewOptions.view}
            current={viewOptions.current}
            order={viewOptions.order}
          />
        )}
      </div>

      <div className="flex shrink-0 items-center gap-0.5">
        {unreadCount > 0 &&
          (onMarkAboveVisibleRead ? (
            <ContextMenu>
              <ContextMenuTrigger asChild>
                <button
                  type="button"
                  onClick={primaryMarkAction}
                  title={primaryMarkTitle}
                  aria-label={primaryMarkTitle}
                  className={markReadButtonClass}
                >
                  {markPrimaryIsAll ? (
                    <CheckCircleIcon className="size-4 shrink-0" />
                  ) : (
                    <MarkAboveReadIcon className="size-4 shrink-0" />
                  )}
                  {markPrimaryIsAll ? markReadCount : null}
                </button>
              </ContextMenuTrigger>
              <ContextMenuContent>
                <ContextMenuItem onClick={secondaryMarkAction}>
                  {markPrimaryIsAll ? (
                    <MarkAboveReadIcon className="size-4 shrink-0 text-muted-foreground" />
                  ) : (
                    <CheckCircleIcon className="size-4 shrink-0 text-muted-foreground" />
                  )}
                  {secondaryMarkLabel}
                </ContextMenuItem>
              </ContextMenuContent>
            </ContextMenu>
          ) : (
            <button
              type="button"
              onClick={onMarkAllRead}
              title={primaryMarkTitle}
              aria-label={primaryMarkTitle}
              className={markReadButtonClass}
            >
              <CheckCircleIcon className="size-4 shrink-0" />
              {markReadCount}
            </button>
          ))}
        {onRefresh &&
          (isRankingRefresh ? (
            refreshControl
          ) : (
            <RefreshTooltip status={refreshStatus}>
              {refreshControl}
            </RefreshTooltip>
          ))}{" "}
        {showUnreadToggle ? (
          <button
            type="button"
            onClick={onToggleUnreadOnly}
            title={unreadOnly ? t("entry.show_all") : t("entry.show_unread_only")}
            className="flex size-8 items-center justify-center rounded-full transition-colors duration-200 hover:bg-item-hover active:scale-95"
          >
            {unreadOnly ? (
              <CircleFilledIcon className="size-5" />
            ) : (
              <CircleOutlineIcon className="size-5" />
            )}
          </button>
        ) : null}
        {onToggleStarredViewOnly && (
          /* 20-2（用户：「把这个当前视图也改成图标的那种形式，然后默认选中」）：
             与相邻的刷新/未读/全读按钮同款 —— 32px 圆形图标按钮，选中态用组件库自带的
             柔和强调底，图标本身也实心化（与未读那颗「实心/描边」的写法一致）。
             排在星标/退出星标之前，保证退出星标与普通视图的星标同处动作区最右 */
          <ToggleButton
            isIconOnly
            size="sm"
            variant="ghost"
            isSelected={Boolean(starredViewOnly)}
            onChange={onToggleStarredViewOnly}
            aria-label={t("sidebar.starred_view")}
            /* RAC 的 ToggleButton props 类型里没有 DOM 的 title（运行时照传），
               用 spread 绕开 excess property 检查 */
            {...{
              title: starredViewOnly
                ? t("entry.starred_view_only_off")
                : t("entry.starred_view_only_on"),
            }}
            className="size-8 min-w-8 shrink-0 rounded-full"
          >
            <StarredViewIcon
              className={cn("size-4", starredViewOnly && "fill-current")}
            />
          </ToggleButton>
        )}
        {onToggleStarred && (
          /* 第二栏的「星标」入口：与第一栏那颗星标同义，放在动作区最后（读者反馈：
             退出星标与星标同位置，星标视图里筛选在前、退出星标仍在最右）。
             点击切到星标视图，再点一次回到进入前的视图；选中态沿用正文工具栏的琥珀星标。
             用组件库的 ToggleButton（不手搓开关语义），选中态去掉自带的强调底、保留琥珀星（审查 P3-2）。 */
          /* RAC 的 ToggleButton 会过滤掉原生 title 属性，悬浮提示挂在包裹层上 */
          <Badge.Anchor
            className="inline-flex shrink-0"
            title={
              starredActive ? t("entry.exit_starred") : t("entry.view_starred")
            }
          >
            <ToggleButton
              isIconOnly
              size="sm"
              variant="ghost"
              isSelected={Boolean(starredActive)}
              onChange={onToggleStarred}
              aria-label={
                starredActive ? t("entry.exit_starred") : t("entry.view_starred")
              }
              {...{
                "data-active": starredActive ? "true" : "false",
              }}
              className={cn(
                "size-8 min-w-8 shrink-0 rounded-full transition-colors duration-200 active:scale-95",
                starredActive
                  ? "text-amber-500 hover:bg-amber-500/10 data-[selected=true]:bg-transparent data-[selected=true]:text-amber-500 data-[selected=true]:hover:bg-amber-500/10"
                  : "text-foreground hover:bg-item-hover",
              )}
            >
              <Star
                className={cn(
                  "size-4",
                  starredActive && "fill-current",
                )}
                strokeWidth={2}
              />
            </ToggleButton>
            {showStarredBadge ? (
              <Badge placement="top-right" size="sm" variant="soft" color="default">
                <Badge.Label className="text-[10px] leading-none tabular-nums">
                  {starredBadgeLabel}
                </Badge.Label>
              </Badge>
            ) : null}
          </Badge.Anchor>
        )}
        {/* 56-15：列表工具栏的插件挂点（`entry.list.toolbar`）。插在宿主按钮之后 ——
            插件项是「附加」，不改既有按钮的顺序与位置；没有贡献时插槽什么都不渲染。
            选中态来自调用方（列表的选条目状态），没有选中就是空数组。 */}
        <PluginSlot
          surface="entry.list.toolbar"
          variant="toolbar"
          selection={{ entryIds: selectedEntryIds ?? [] }}
        />
        {/* 契约 v2 §2：视图工具栏插件挂点（`view.toolbar`）。与列表工具栏同一排按钮，
            插件按钮接在宿主按钮之后；应用级动作不依赖选中态，selection 传空。 */}
        <PluginSlot surface="view.toolbar" variant="toolbar" selection={{}} />
      </div>
    </div>
  );
}
