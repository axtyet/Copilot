import {
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
  type ComponentType,
  type ReactNode,
} from "react";
import { createPortal } from "react-dom";
import { useTranslation } from "react-i18next";
import { Button } from "@heroui/react";
import {
  AlignJustify,
  ChevronDown,
  Images,
  LayoutGrid,
  LayoutList,
  type LucideIcon,
} from "lucide-react";
import {
  resolveExperimentalLayoutVisibility,
  resolvePictureLayout,
  setUISetting,
  useUISettingActions,
  useUISettingKey,
  type ArticleLayout,
  type CardImageSize,
  type HoverMultiImageConfig,
  type NotificationLayout,
} from "@/hooks/useUISettings";
import { useReadDecisionSetting } from "@/hooks/useReadDecisionSetting";
import { READ_DECISION_OPTIONS, type ReadDecision } from "@/lib/read-decision";
import {
  normalizeVideoColumns,
  normalizeVideoLayout,
  VIDEO_COLUMNS_OPTIONS,
  VIDEO_LAYOUT_OPTIONS,
} from "@/lib/video-grid-layout";
import type { TimelineGranularity, TimelineTimeBasis } from "@/lib/timeline-model";
import type { ArticlePaneFrame } from "@/lib/article-pane-style";
import { cn } from "@/lib/utils";
import { HeroSwitch } from "@/components/ui/hero-switch";
import { SegmentedControl } from "@/components/ui/segmented-control";
import { FileTextIcon } from "@/components/ui/icons";
import {
  ENTRY_VIEW_OPTIONS_PANEL_WIDTH,
  useEntryViewOptionsStore,
  type EntryViewOptionsAnchor,
  type EntryViewOptionsView,
} from "@/stores/entry-view-options-store";

/**
 * 条目栏（第二栏）桌面标题行的「查看选项」复合按钮 + 常驻浮层。
 *
 * 触发按钮（`EntryViewOptions`）只显示当前档位图标 + 下拉箭头，点击把浮层打开并把按钮
 * 的 viewport rect 记成 fixed 锚点；浮层本体（`EntryViewOptionsPanel`）挂载在 App 顶层，
 * 不随 EntryList 重挂而卸载，所以切布局 / 切推入方向 / 切视图标签时面板保持打开、位置不跳。
 *
 * 浮层内顶部是 7 个视图标签（推荐 / 文章 / 图片 / 通知 / 社交 / 视频 / 播客），
 * 切换标签即可在浮层里查看并修改该视图在「外观 → 按视图设置」里的全部选项，
 * 不需要再跳去设置页。选项卡片走 Krss 轻量边框风格：无悬浮底色/位移/缩放，只靠边框表达状态。
 */

export type { EntryViewOptionsView };

type PictureLayout = "grid" | "hover";

/** 示意图种类：每种布局档位一张内联 SVG 简笔骨架（viewBox 48×30） */
type ThumbKind =
  | "three-columns"
  | "inoreader-rows"
  | "thumbnail-rows"
  | "timeline"
  | "cards"
  | "picture-grid"
  | "picture-hover"
  | "video-grid"
  | "video-list"
  | "mixed-stream"
  | "favorites-list"
  | "push-right"
  | "push-bottom"
  | "push-down"
  | "push-none";

/** 触发按钮图标：lucide 图标与项目自绘图标共用的最小签名 */
type TriggerIcon = LucideIcon | ComponentType<{ className?: string }>;

/** 各布局视图的档位注册表：标签前缀、示意图、触发按钮图标 */
const VIEW_CONFIG: Partial<
  Record<
    EntryViewOptionsView,
    {
      labelPrefix: string;
      thumbs: Record<string, ThumbKind>;
      triggerIcons: Record<string, TriggerIcon>;
    }
  >
> = {
  article: {
    labelPrefix: "appearance_view.article_layout",
    thumbs: {
      list: "three-columns",
      inoreader: "inoreader-rows",
      rows: "thumbnail-rows",
    },
    triggerIcons: {
      list: LayoutList,
      inoreader: AlignJustify,
      rows: FileTextIcon,
    },
  },
  notification: {
    labelPrefix: "appearance_view.notification_layout",
    thumbs: {
      timeline: "timeline",
      cards: "cards",
    },
    triggerIcons: {
      timeline: LayoutList,
      cards: LayoutGrid,
    },
  },
  picture: {
    labelPrefix: "appearance_view.picture_layout",
    thumbs: {
      grid: "picture-grid",
      hover: "picture-hover",
    },
    triggerIcons: {
      grid: LayoutGrid,
      hover: Images,
    },
  },
  video: {
    labelPrefix: "appearance_view.video_layout",
    thumbs: {
      grid: "video-grid",
      list: "video-list",
    },
    triggerIcons: {
      grid: LayoutGrid,
      list: LayoutList,
    },
  },
  // 推荐 / 全部视图：唯一档位「混合布局」（混排流）。
  recommended: {
    labelPrefix: "appearance_view.layout",
    thumbs: {
      mixed: "mixed-stream",
    },
    triggerIcons: {
      mixed: LayoutGrid,
    },
  },
  allview: {
    labelPrefix: "appearance_view.layout",
    thumbs: {
      mixed: "mixed-stream",
    },
    triggerIcons: {
      mixed: LayoutGrid,
    },
  },
  // 收藏视图：列表布局（默认）/ 混合布局。
  favorites: {
    labelPrefix: "appearance_view.layout",
    thumbs: {
      list: "favorites-list",
      mixed: "mixed-stream",
    },
    triggerIcons: {
      list: LayoutList,
      mixed: LayoutGrid,
    },
  },
};

/** 浮层内可切换的 9 个视图标签（顺序与「外观 → 按视图设置」一致） */
const VIEW_TAB_ORDER: EntryViewOptionsView[] = [
  "recommended",
  "allview",
  "article",
  "picture",
  "notification",
  "social",
  "video",
  "podcast",
  "favorites",
];

/** 「正文展现方式」推入方向四档（仅文章视图渲染） */
const PUSH_DIRECTIONS = ["right", "bottom", "down", "none"] as const;

/** 浮层内紧凑分段条（2–3 档，跟在标签右侧） */
const PANEL_SEGMENT_CLASS =
  "h-7 shrink-0 rounded-full p-0.5 [&>button]:h-6 [&>button]:gap-0 [&>button]:px-2 [&>button]:text-[11px]";
/** 浮层内可换行分段条（已读判定 / 多档长选项，独占一行） */
const PANEL_WRAP_SEGMENT_CLASS =
  "h-auto w-full flex-wrap justify-start gap-1 rounded-2xl p-1 [&>button]:h-7 [&>button]:px-2.5 [&>button]:text-[12px]";

/**
 * 档位示意图：全部用 `currentColor` 描/填，条目线压 45–55% 透明度，
 * 强调色块（正文面板 / 缩略图）走 `text-primary`。随主题与用户主题色自适应，不硬编码色值。
 */
function LayoutThumb({
  kind,
  active,
  className,
}: {
  kind: ThumbKind;
  active: boolean;
  className?: string;
}) {
  const ink = active ? "text-primary" : "text-foreground/80";
  const lineOpacity = 0.6;
  return (
    <svg
      viewBox="0 0 48 30"
      aria-hidden="true"
      className={cn("shrink-0", ink, className)}
      fill="none"
    >
      {kind === "three-columns" && (
        <>
          <rect x="2" y="4" width="6" height="22" rx="1.5" fill="currentColor" opacity={lineOpacity} />
          <rect x="11" y="5" width="14" height="2.8" rx="1" fill="currentColor" opacity={lineOpacity} />
          <rect x="11" y="11" width="14" height="2.8" rx="1" fill="currentColor" opacity={lineOpacity} />
          <rect x="11" y="17" width="9" height="2.8" rx="1" fill="currentColor" opacity={lineOpacity} />
          <rect x="28" y="4" width="18" height="22" rx="2" fill="currentColor" opacity={0.12} />
          <rect x="31" y="8" width="12" height="2.8" rx="1" fill="currentColor" opacity={lineOpacity} />
          <rect x="31" y="14" width="8" height="2.8" rx="1" fill="currentColor" opacity={lineOpacity} />
        </>
      )}
      {kind === "inoreader-rows" && (
        <>
          {[4, 12, 20].map((y) => (
            <g key={y}>
              <circle cx="5" cy={y + 1.6} r="1.5" fill="currentColor" opacity={lineOpacity} />
              <rect x="9" y={y} width="20" height="3" rx="1" fill="currentColor" opacity={lineOpacity} />
              <rect x="33" y={y} width="12" height="3" rx="1" fill="currentColor" opacity={0.3} />
            </g>
          ))}
        </>
      )}
      {kind === "thumbnail-rows" && (
        <>
          {[4, 16].map((y) => (
            <g key={y}>
              <rect x="3" y={y} width="10" height="10" rx="1.5" fill="currentColor" opacity={0.25} />
              <rect x="17" y={y + 1} width="18" height="3" rx="1" fill="currentColor" opacity={lineOpacity} />
              <rect x="17" y={y + 6} width="11" height="2.4" rx="1" fill="currentColor" opacity={0.3} />
            </g>
          ))}
        </>
      )}
      {kind === "timeline" && (
        <>
          <line x1="24" y1="3" x2="24" y2="27" stroke="currentColor" strokeWidth="1.5" opacity={lineOpacity} />
          <rect x="4" y="5" width="14" height="8" rx="1.5" fill="currentColor" opacity={0.18} />
          <rect x="30" y="17" width="14" height="8" rx="1.5" fill="currentColor" opacity={0.18} />
          <circle cx="24" cy="9" r="1.8" fill="currentColor" />
          <circle cx="24" cy="21" r="1.8" fill="currentColor" />
        </>
      )}
      {kind === "cards" && (
        <>
          <rect x="5" y="9" width="26" height="16" rx="2" fill="currentColor" opacity={0.14} />
          <rect x="15" y="4" width="28" height="16" rx="2" fill="currentColor" opacity={0.25} />
        </>
      )}
      {kind === "picture-grid" && (
        <>
          {[3, 25].map((x) =>
            [4, 17].map((y) => (
              <rect
                key={`${x}-${y}`}
                x={x}
                y={y}
                width="20"
                height="11"
                rx="1.5"
                fill="currentColor"
                opacity={0.24}
              />
            )),
          )}
        </>
      )}
      {kind === "picture-hover" && (
        <>
          {[3, 25].map((x) =>
            [4, 17].map((y) => (
              <rect
                key={`${x}-${y}`}
                x={x}
                y={y}
                width="14"
                height="9"
                rx="1.5"
                fill="currentColor"
                opacity={0.18}
              />
            )),
          )}
          <rect x="13" y="5" width="24" height="19" rx="2" fill="currentColor" opacity={0.32} />
        </>
      )}
      {kind === "video-grid" && (
        <>
          {[3, 25].map((x) =>
            [4, 17].map((y) => (
              <g key={`${x}-${y}`}>
                <rect x={x} y={y} width="20" height="11" rx="1.5" fill="currentColor" opacity={0.18} />
                <path d={`M${x + 8} ${y + 3} L${x + 12.5} ${y + 5.5} L${x + 8} ${y + 8} Z`} fill="currentColor" opacity={lineOpacity} />
              </g>
            )),
          )}
        </>
      )}
      {kind === "video-list" && (
        <>
          {[5, 17].map((y) => (
            <g key={y}>
              <rect x="3" y={y} width="14" height="10" rx="1.5" fill="currentColor" opacity={0.2} />
              <path d={`M9 ${y + 3} L12.5 ${y + 5} L9 ${y + 7} Z`} fill="currentColor" opacity={lineOpacity} />
              <rect x="21" y={y + 1} width="19" height="3" rx="1" fill="currentColor" opacity={lineOpacity} />
              <rect x="21" y={y + 6} width="12" height="2.4" rx="1" fill="currentColor" opacity={0.3} />
            </g>
          ))}
        </>
      )}
      {kind === "mixed-stream" && (
        <>
          {/* 混合布局：大小卡片混排的流 —— 一行大块（带缩略图骨架）/ 一行两条小块 / 一行媒体块 */}
          <rect x="4" y="3" width="40" height="9" rx="1.8" fill="currentColor" opacity={0.2} />
          <rect x="7" y="4" width="7" height="7" rx="1.2" fill="currentColor" opacity={0.34} />
          <rect x="17" y="5.5" width="20" height="2.4" rx="1" fill="currentColor" opacity={lineOpacity} />
          <rect x="17" y="9" width="13" height="2.2" rx="1" fill="currentColor" opacity={0.28} />
          <rect x="4" y="14" width="19" height="5" rx="1.4" fill="currentColor" opacity={0.15} />
          <rect x="25" y="14" width="19" height="5" rx="1.4" fill="currentColor" opacity={0.15} />
          <rect x="4" y="21" width="40" height="6" rx="1.6" fill="currentColor" opacity={0.15} />
          <rect x="7" y="23" width="10" height="2.2" rx="1" fill="currentColor" opacity={lineOpacity} />
        </>
      )}
      {kind === "favorites-list" && (
        <>
          {[4, 12, 20].map((y) => (
            <g key={y}>
              <rect x="4" y={y} width="9" height="6" rx="1.2" fill="currentColor" opacity={0.25} />
              <rect x="16" y={y + 0.5} width="24" height="2.4" rx="1" fill="currentColor" opacity={lineOpacity} />
              <rect x="16" y={y + 3.4} width="15" height="2" rx="1" fill="currentColor" opacity={0.3} />
            </g>
          ))}
        </>
      )}
      {kind === "push-right" && (
        <>
          <rect x="2" y="4" width="12" height="22" rx="1.5" fill="currentColor" opacity={lineOpacity} />
          <rect x="27" y="4" width="19" height="22" rx="2" fill="currentColor" opacity={0.14} />
          <path d="M20 15 L26 15 M23.5 12 L26 15 L23.5 18" stroke="currentColor" strokeWidth="1.7" strokeLinecap="round" strokeLinejoin="round" />
        </>
      )}
      {kind === "push-bottom" && (
        <>
          <rect x="5" y="3" width="17" height="11" rx="1.5" fill="currentColor" opacity={lineOpacity} />
          <rect x="26" y="15" width="17" height="11" rx="2" fill="currentColor" opacity={0.14} />
          <path d="M34 12 L34 18 M31 15.5 L34 18 L37 15.5" stroke="currentColor" strokeWidth="1.7" strokeLinecap="round" strokeLinejoin="round" />
        </>
      )}
      {kind === "push-down" && (
        <>
          {/* 向下 = 条目栏与正文合成一列：列表行下面直接接正文块 */}
          <rect x="7" y="3" width="34" height="3" rx="1" fill="currentColor" opacity={lineOpacity} />
          <rect x="7" y="9" width="27" height="3" rx="1" fill="currentColor" opacity={lineOpacity} />
          <rect x="5" y="15" width="38" height="12" rx="2" fill="currentColor" opacity={0.16} />
          <rect x="9" y="18.5" width="23" height="2.2" rx="1" fill="currentColor" opacity={lineOpacity} />
          <rect x="9" y="22.5" width="16" height="2.2" rx="1" fill="currentColor" opacity={0.3} />
        </>
      )}
      {kind === "push-none" && (
        <>
          {/* 无 = 两栏并排瞬时切换，无推入/覆盖关系 */}
          <rect x="4" y="4" width="17" height="22" rx="1.5" fill="currentColor" opacity={lineOpacity} />
          <rect x="27" y="4" width="17" height="22" rx="2" fill="currentColor" opacity={0.14} />
        </>
      )}
    </svg>
  );
}

/**
 * 选项卡片：缩略图框 + 下方标签。状态只由边框与强调色表达——未选细边框、
 * 选中 `border-primary`，不挂任何悬浮底色 / 位移 / 缩放。
 */
function ViewOptionCard({
  testId,
  label,
  active,
  boxClassName,
  onClick,
  children,
}: {
  testId: string;
  label: string;
  active: boolean;
  boxClassName: string;
  onClick: () => void;
  children: ReactNode;
}) {
  return (
    <button
      type="button"
      aria-pressed={active}
      aria-label={label}
      data-testid={testId}
      onClick={onClick}
      className="flex min-w-0 flex-col items-center gap-1.5 rounded-lg outline-none focus-visible:ring-2 focus-visible:ring-ring"
    >
      <span
        className={cn(
          "flex w-full items-center justify-center rounded-xl border",
          boxClassName,
          active ? "border-primary" : "border-border/70",
        )}
      >
        {children}
      </span>
      <span
        className={cn(
          "max-w-full text-center text-[11px] leading-4 break-words",
          active ? "font-semibold text-primary" : "text-muted-foreground",
        )}
      >
        {label}
      </span>
    </button>
  );
}

/** 浮层里的设置分组（标题 + 内容），分隔线用轻边框，留白比旧版更宽松 */
function PanelSection({
  title,
  children,
  className,
}: {
  title: string;
  children: ReactNode;
  className?: string;
}) {
  return (
    <section className={cn("border-t border-border/50 pt-3 first:border-t-0 first:pt-0", className)}>
      <div className="pb-2.5 text-[11px] font-medium leading-4 text-muted-foreground">
        {title}
      </div>
      <div className="space-y-1">{children}</div>
    </section>
  );
}

/** 浮层里的单行设置：标签在左、控件在右（长选项独占一行） */
function PanelRow({
  label,
  hint,
  children,
  stacked = false,
}: {
  label: string;
  hint?: string;
  children: ReactNode;
  stacked?: boolean;
}) {
  return (
    <div
      className={cn(
        "flex gap-3 py-1.5",
        stacked ? "flex-col items-stretch gap-1.5" : "items-center justify-between",
      )}
    >
      <span
        className="min-w-0 shrink text-[12px] leading-4 text-foreground/90"
        title={hint}
      >
        {label}
      </span>
      {stacked ? (
        <div className="w-full min-w-0">{children}</div>
      ) : (
        <div className="flex min-w-0 max-w-[72%] shrink-0 items-center justify-end">
          {children}
        </div>
      )}
    </div>
  );
}

/** 两档开关控件（与设置页同口径：SegmentedControl 开 / 关） */
function PanelToggle({
  value,
  onChange,
  ariaLabel,
}: {
  value: boolean;
  onChange: (next: boolean) => void;
  ariaLabel?: string;
}) {
  const { t } = useTranslation();
  return (
    <SegmentedControl
      className={PANEL_SEGMENT_CLASS}
      value={value ? "on" : "off"}
      onValueChange={(next) => onChange(next === "on")}
      ariaLabel={ariaLabel}
      options={[
        { value: "off", label: t("appearance_view.off") },
        { value: "on", label: t("appearance_view.on") },
      ]}
    />
  );
}

interface EntryViewOptionsProps {
  /** 当前条目栏所属视图；决定触发按钮图标与初始视图标签 */
  view: EntryViewOptionsView;
  /** 当前生效的布局档位（触发按钮用来选当前档位图标） */
  current: string;
  /** 可见档位顺序（实验开关过滤后的 order；缺省回退到该视图注册表全量） */
  order: readonly string[];
}

/**
 * 触发按钮：只负责开关浮层 + 登记锚点。
 * 挂载/卸载只做视图登记（`register` / `unregister`），打开状态在 store 里，
 * EntryList 重挂不会把面板关掉。
 */
export function EntryViewOptions({
  view,
  current,
  order,
}: EntryViewOptionsProps) {
  const { t } = useTranslation();
  const isOpen = useEntryViewOptionsStore(
    (state) => state.open && state.view === view,
  );
  const register = useEntryViewOptionsStore((state) => state.register);
  const unregister = useEntryViewOptionsStore((state) => state.unregister);
  const triggerRef = useRef<HTMLButtonElement>(null);

  // layout effect：视图切换时新实例在绘制前 register 并收掉旧视图浮层；
  // 布局重排重挂时新旧实例在同一/紧邻提交内交接，孤儿清理定时器被立即清掉。
  useLayoutEffect(() => {
    register(view, triggerRef.current);
    return () => unregister(view);
  }, [view, register, unregister]);

  const config = VIEW_CONFIG[view];
  // 非布局视图（推荐 / 社交 / 播客）在 VIEW_CONFIG 里没有档位注册表：
  // 触发按钮回退通用图标，不取档位图标，避免缺表崩溃。
  const TriggerIcon = config?.triggerIcons[current] ?? LayoutList;

  const handlePress = () => {
    const trigger = triggerRef.current;
    if (!trigger) return;
    const store = useEntryViewOptionsStore.getState();
    if (isOpen) {
      store.closePanel();
      return;
    }
    store.openPanel(view, order, trigger);
  };

  return (
    <Button
      ref={triggerRef}
      type="button"
      variant="ghost"
      size="sm"
      aria-haspopup="dialog"
      aria-expanded={isOpen}
      aria-label={t("entry.view_options")}
      data-testid="entry-view-options-trigger"
      onPress={handlePress}
      className="flex h-7 min-h-0 min-w-0 items-center gap-1 rounded-lg px-2 text-foreground hover:bg-item-hover focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring"
    >
      <TriggerIcon className="size-4" />
      <ChevronDown
        className={cn(
          "size-3 text-muted-foreground transition-transform duration-150",
          isOpen && "rotate-180",
        )}
      />
    </Button>
  );
}

interface EntryViewOptionsPanelContentProps {
  view: EntryViewOptionsView;
  order: readonly string[];
  anchor: EntryViewOptionsAnchor;
}

/** 浮层内容：顶部视图标签可切换 7 个视图，下面展示该视图在「按视图设置」里的全部选项 */
function EntryViewOptionsPanelContent({
  view,
  order,
  anchor,
}: EntryViewOptionsPanelContentProps) {
  const { t } = useTranslation();
  // 9 个视图标签：固定 3 列 × 3 行网格（中英文都放得下），避免 300px 面板内横向溢出 / 挤成竖排。
  const actions = useUISettingActions();
  const panelRef = useRef<HTMLDivElement>(null);
  const closePanel = useEntryViewOptionsStore((state) => state.closePanel);
  const [activeView, setActiveView] = useState<EntryViewOptionsView>(view);

  const articleLayout = (useUISettingKey("articleLayout") ?? "list") as ArticleLayout;
  const notificationLayout = (useUISettingKey("notificationLayout") ??
    "timeline") as NotificationLayout;
  const pictureLayoutRaw = useUISettingKey("pictureLayout");
  const resolvedPictureLayout = resolvePictureLayout(pictureLayoutRaw);
  const videoLayout = normalizeVideoLayout(useUISettingKey("videoLayout") ?? "grid");
  const pushDirection = useUISettingKey("articlePushDirection") ?? "right";
  const coverList = useUISettingKey("articleCoverList") ?? false;

  const fetchReadableByView = useUISettingKey("fetchReadableByView");
  const expandLongByView = useUISettingKey("expandLongByView");
  const pictureMultiStack = useUISettingKey("pictureMultiStack") ?? false;
  const hoverRowHeight = useUISettingKey("hoverRowHeight") ?? "compact";
  const hoverImageSize = useUISettingKey("hoverImageSize") ?? "small";
  const hoverMultiImageSetting = useUISettingKey(
    "hoverMultiImage",
  ) as HoverMultiImageConfig | undefined;
  const hoverMultiImage: HoverMultiImageConfig = {
    rowWheel: hoverMultiImageSetting?.rowWheel ?? true,
    floatWheel: hoverMultiImageSetting?.floatWheel ?? false,
    hSwipe: hoverMultiImageSetting?.hSwipe ?? false,
  };
  const recommendMediaInlineHeader =
    useUISettingKey("recommendMediaInlineHeader") === true;
  const favoritesLayout = (useUISettingKey("favoritesLayout") ?? "list") as
    | "list"
    | "mixed";
  const cardImageSize = (useUISettingKey("cardImageSize") ?? "small") as CardImageSize;
  const cardPreviewLines = useUISettingKey("cardPreviewLines") ?? 2;
  const articleListRowHeight = useUISettingKey("articleListRowHeight") ?? "compact";
  const articlePaneFrame = (useUISettingKey("articlePaneFrame") ??
    "subtle") as ArticlePaneFrame;
  const articleMobileFullTitle = useUISettingKey("articleMobileFullTitle") ?? false;
  const articleQuickActionMode = useUISettingKey("articleQuickActionMode") ?? "expand";
  const timelineGranularityByView = useUISettingKey("timelineGranularityByView");
  const timelineTimeBasisByView = useUISettingKey("timelineTimeBasisByView");
  const timelineSingleSideByView = useUISettingKey("timelineSingleSideByView");
  const notificationBodyOnHover = useUISettingKey("notificationBodyOnHover") ?? false;
  const videoColumns = normalizeVideoColumns(
    useUISettingKey("videoColumns") ?? "auto",
  );

  const expVisibility = resolveExperimentalLayoutVisibility({
    experimentalFeaturesEnabled: useUISettingKey("experimentalFeaturesEnabled"),
    experimentalPictureHover: useUISettingKey("experimentalPictureHover"),
    experimentalArticleRows: useUISettingKey("experimentalArticleRows"),
  });

  const { getDecision: readDecisionFor, setDecision: setReadDecision } =
    useReadDecisionSetting();
  const {
    setArticleLayout,
    setArticlePushDirection,
    setArticleCoverList,
    setFetchReadableForView,
    setExpandLongForView,
    setCardImageSize,
    setCardPreviewLines,
    setArticleListRowHeight,
    setArticlePaneFrame,
    setArticleMobileFullTitle,
    setArticleQuickActionMode,
    setPictureLayout,
    setHoverRowHeight,
    setHoverImageSize,
    setTimelineSingleSideForView,
    setTimelineGranularityForView,
    setTimelineTimeBasisForView,
  } = actions;

  // 布局档位：当前入口视图沿用 EntryListHeader 传来的 order（已按实验过滤），
  // 浮层内切到其它视图时按同一套实验可见性算出该视图的可见档位。
  const layoutOptionsByView = useMemo<Partial<Record<EntryViewOptionsView, string[]>>>(
    () => ({
      article:
        activeView === view && order.length > 0
          ? [...order]
          : [
              "list",
              "inoreader",
              ...(expVisibility.articleRows ? ["rows"] : []),
            ],
      notification: ["timeline", "cards"],
      picture:
        activeView === view && order.length > 0
          ? [...order]
          : ["grid", ...(expVisibility.pictureHover ? ["hover"] : [])],
      video: [...VIDEO_LAYOUT_OPTIONS],
      recommended: ["mixed"],
      allview: ["mixed"],
      favorites: ["list", "mixed"],
    }),
    [activeView, view, order, expVisibility.articleRows, expVisibility.pictureHover],
  );

  const currentLayout = (target: EntryViewOptionsView): string => {
    switch (target) {
      case "article":
        return articleLayout;
      case "notification":
        return notificationLayout;
      case "picture":
        return resolvedPictureLayout;
      case "video":
        return videoLayout;
      case "recommended":
      case "allview":
        return "mixed";
      case "favorites":
        return favoritesLayout;
      default:
        return "";
    }
  };

  // 打开时把焦点移进浮层（与 RAC Popover 一致），键盘 Tab 能直接从面板内开始
  useEffect(() => {
    panelRef.current?.focus({ preventScroll: true });
  }, []);

  // 关闭路径：Esc、外部点击、视口尺寸变化、面板外滚动。面板内部滚动不动它。
  useEffect(() => {
    const handlePointerDown = (event: PointerEvent) => {
      const target = event.target;
      if (!(target instanceof Element)) {
        closePanel();
        return;
      }
      if (panelRef.current?.contains(target)) return;
      // 触发按钮自己处理 toggle（含重挂后的新按钮），不在这里先关掉
      if (target.closest('[data-testid="entry-view-options-trigger"]')) return;
      closePanel();
    };
    const handleKeyDown = (event: KeyboardEvent) => {
      if (event.key !== "Escape") return;
      event.stopPropagation();
      const trigger = useEntryViewOptionsStore.getState().triggerEl;
      closePanel();
      if (trigger?.isConnected) trigger.focus();
    };
    const handleResize = () => closePanel();
    const handleScroll = (event: Event) => {
      const target = event.target;
      if (target instanceof Node && panelRef.current?.contains(target)) return;
      closePanel();
    };
    document.addEventListener("pointerdown", handlePointerDown, true);
    document.addEventListener("keydown", handleKeyDown, true);
    window.addEventListener("resize", handleResize);
    window.addEventListener("scroll", handleScroll, true);
    return () => {
      document.removeEventListener("pointerdown", handlePointerDown, true);
      document.removeEventListener("keydown", handleKeyDown, true);
      window.removeEventListener("resize", handleResize);
      window.removeEventListener("scroll", handleScroll, true);
    };
  }, [closePanel]);

  /** 点选布局档位：按视图走既有 setter（文章沿用自动预设推入方向/覆盖） */
  const pickLayout = (value: string) => {
    switch (activeView) {
      case "article":
        setArticleLayout(value as ArticleLayout);
        break;
      case "notification":
        setUISetting("notificationLayout", value as NotificationLayout);
        break;
      case "picture":
        setPictureLayout(value as PictureLayout);
        break;
      case "video":
        setUISetting("videoLayout", normalizeVideoLayout(value));
        break;
      case "favorites":
        setUISetting("favoritesLayout", value as "list" | "mixed");
        break;
    }
  };

  const pickPushDirection = (direction: (typeof PUSH_DIRECTIONS)[number]) => {
    setArticlePushDirection(direction);
  };

  const handleCoverChange = (selected: boolean) => {
    setArticleCoverList(selected);
  };

  // 「向下」= 条目栏与正文合为一列，覆盖开关无意义：与设置页同口径不可操作，
  // 但保留整行占位（invisible）保证切换方向时面板高度不变、不跳动。
  const coverRowHidden = pushDirection === "down";
  const layoutConfig =
    (activeView in VIEW_CONFIG
      ? VIEW_CONFIG[activeView as EntryViewOptionsView]
      : null) ?? null;
  const layoutOptions = layoutConfig
    ? layoutOptionsByView[activeView as EntryViewOptionsView] ?? []
    : [];

  const activeLayout = currentLayout(activeView);
  const activeViewExpDisabledHint =
    (activeView === "article" &&
      articleLayout === "rows" &&
      !expVisibility.articleRows) ||
    (activeView === "picture" &&
      resolvedPictureLayout === "hover" &&
      !expVisibility.pictureHover);

  return (
    <div
      ref={panelRef}
      role="dialog"
      aria-label={t("entry.view_options")}
      data-testid="entry-view-options-panel"
      data-view={view}
      data-active-view={activeView}
      data-active-layout={activeLayout}
      tabIndex={-1}
      style={{
        left: anchor.left,
        top: anchor.top,
        width: ENTRY_VIEW_OPTIONS_PANEL_WIDTH,
      }}
      className="fixed z-50 flex max-h-[min(86dvh,760px)] max-w-[calc(100vw-16px)] flex-col overflow-hidden rounded-2xl border border-border/60 bg-popover text-foreground shadow-nf-md outline-none"
    >
      <div className="shrink-0 px-3.5 pb-2 pt-3 text-[14px] font-semibold leading-5">
        {t("entry.view_options")}
      </div>
      <div className="shrink-0 px-3 pb-2.5">
        <SegmentedControl
          value={activeView}
          onValueChange={(next) =>
            setActiveView(next as EntryViewOptionsView)
          }
          fullWidth
          ariaLabel={t("entry.view_options_switch_view")}
          className={cn(
            "w-full gap-0.5 rounded-xl p-1 [&>button]:h-8 [&>button]:min-w-0 [&>button]:gap-0 [&>button]:font-medium",
            "grid h-auto grid-cols-3 gap-1 [&>button]:flex-none [&>button]:px-1 [&>button]:text-[10.5px]",
          )}
          options={VIEW_TAB_ORDER.map((tab) => ({
            value: tab,
            label: t(`appearance_view.view_tab_${tab}`),
          }))}
        />
      </div>

      <div className="min-h-0 flex-1 space-y-3.5 overflow-y-auto overscroll-contain border-t border-border/50 px-3.5 py-3.5 [scrollbar-width:thin]">
        {/* 布局：当前标签视图的布局档位（布局卡片 3 列，2 档时也保持窄卡） */}
        {layoutConfig && (
          <PanelSection title={t("entry.view_options_layout")}>
            <div
              role="group"
              aria-label={t("entry.view_options_layout")}
              className="grid grid-cols-3 gap-2"
            >
              {layoutOptions.map((value) => {
                const active = value === activeLayout;
                const label = t(`${layoutConfig.labelPrefix}_${value}`);
                return (
                  <ViewOptionCard
                    key={value}
                    testId={`view-option-${value}`}
                    label={label}
                    active={active}
                    boxClassName="h-14"
                    onClick={() => pickLayout(value)}
                  >
                    <LayoutThumb
                      kind={layoutConfig.thumbs[value] ?? "three-columns"}
                      active={active}
                      className="h-[35px] w-14"
                    />
                  </ViewOptionCard>
                );
              })}
            </div>
            {activeViewExpDisabledHint && (
              <p className="pt-1 text-[11px] leading-4 text-muted-foreground">
                {t("appearance_view.experimental_disabled_hint")}
              </p>
            )}
          </PanelSection>
        )}

        {/* 正文展现方式：仅文章视图 —— 推入方向 + 正文覆盖条目栏 */}
        {activeView === "article" && (
          <PanelSection title={t("entry.view_options_article_display")}>
            <div
              role="group"
              aria-label={t("entry.view_options_article_display")}
              className="grid grid-cols-4 gap-2"
            >
              {PUSH_DIRECTIONS.map((direction) => {
                const active = pushDirection === direction;
                const label = t(
                  `appearance_view.article_push_direction_${direction}`,
                );
                return (
                  <ViewOptionCard
                    key={direction}
                    testId={`push-direction-${direction}`}
                    label={label}
                    active={active}
                    boxClassName="h-12"
                    onClick={() => pickPushDirection(direction)}
                  >
                    <LayoutThumb
                      kind={
                        direction === "right"
                          ? "push-right"
                          : direction === "bottom"
                            ? "push-bottom"
                            : direction === "down"
                              ? "push-down"
                              : "push-none"
                      }
                      active={active}
                      className="h-[30px] w-12"
                    />
                  </ViewOptionCard>
                );
              })}
            </div>
            <div
              data-testid="entry-view-options-cover-row"
              data-hidden={coverRowHidden ? "true" : "false"}
              aria-hidden={coverRowHidden || undefined}
              className={cn(
                "flex items-center justify-between gap-2 px-0.5 pt-2",
                coverRowHidden && "invisible",
              )}
            >
              <span className="text-[12px] leading-4 text-foreground">
                {t("appearance_view.article_cover_list")}
              </span>
              <HeroSwitch
                isSelected={coverList}
                onChange={handleCoverChange}
                aria-label={t("appearance_view.article_cover_list")}
                className="min-h-6"
              />
            </div>
          </PanelSection>
        )}

        {/* 当前视图在「外观 → 按视图设置」里的其余全部选项（布局依赖项 + 已读判定）；
            收藏视图没有已读状态、本区块为空，整块不渲染。 */}
        {activeView !== "favorites" && (
        <PanelSection title={t("entry.view_options_view_settings")}>
          {(activeView === "recommended" || activeView === "allview") && (
            <PanelRow
              stacked
              label={t("appearance_view.recommend_media_layout")}
              hint={t("appearance_view.recommend_media_layout_hint")}
            >
              <SegmentedControl
                className={PANEL_WRAP_SEGMENT_CLASS}
                value={recommendMediaInlineHeader ? "right" : "default"}
                ariaLabel={t("appearance_view.recommend_media_layout")}
                onValueChange={(value) =>
                  setUISetting("recommendMediaInlineHeader", value === "right")
                }
                options={[
                  {
                    value: "default",
                    label: t("appearance_view.recommend_media_layout_default"),
                  },
                  {
                    value: "right",
                    label: t("appearance_view.recommend_media_layout_right"),
                  },
                ]}
              />
            </PanelRow>
          )}

          {activeView === "article" && (
            <>
              <PanelRow label={t("appearance_view.fetch_readable")}>
                <PanelToggle
                  value={Boolean(fetchReadableByView?.article)}
                  onChange={(next) => setFetchReadableForView("article", next)}
                  ariaLabel={t("appearance_view.fetch_readable")}
                />
              </PanelRow>
              {articleLayout === "list" && (
                <>
                  <PanelRow stacked label={t("appearance_reading.card_image")}>
                    <SegmentedControl
                      className={PANEL_WRAP_SEGMENT_CLASS}
                      value={cardImageSize}
                      ariaLabel={t("appearance_reading.card_image")}
                      onValueChange={(value) =>
                        setCardImageSize(value as CardImageSize)
                      }
                      options={[
                        {
                          value: "none",
                          label: t("appearance_reading.card_image_none"),
                        },
                        {
                          value: "small",
                          label: t("appearance_reading.card_image_small"),
                        },
                        {
                          value: "large",
                          label: t("appearance_reading.card_image_large"),
                        },
                      ]}
                    />
                  </PanelRow>
                  <PanelRow stacked label={t("appearance_reading.preview_lines")}>
                    <SegmentedControl
                      className={PANEL_WRAP_SEGMENT_CLASS}
                      value={String(cardPreviewLines)}
                      ariaLabel={t("appearance_reading.preview_lines")}
                      onValueChange={(value) =>
                        setCardPreviewLines(Number(value))
                      }
                      options={[
                        { value: "0", label: t("appearance_reading.none") },
                        { value: "1", label: "1" },
                        { value: "2", label: "2" },
                        { value: "3", label: "3" },
                      ]}
                    />
                  </PanelRow>
                </>
              )}
              {articleLayout === "inoreader" && (
                <>
                  <PanelRow stacked label={t("appearance_view.article_list_row_height")}>
                    <SegmentedControl
                      className={PANEL_WRAP_SEGMENT_CLASS}
                      value={articleListRowHeight}
                      ariaLabel={t("appearance_view.article_list_row_height")}
                      onValueChange={(value) =>
                        setArticleListRowHeight(
                          value as "compact" | "comfortable",
                        )
                      }
                      options={[
                        {
                          value: "compact",
                          label: t(
                            "appearance_view.article_list_row_height_compact",
                          ),
                        },
                        {
                          value: "comfortable",
                          label: t(
                            "appearance_view.article_list_row_height_comfortable",
                          ),
                        },
                      ]}
                    />
                  </PanelRow>
                  <PanelRow
                    stacked
                    label={t("appearance_view.article_pane_frame")}
                    hint={t("appearance_view.article_pane_frame_hint")}
                  >
                    <SegmentedControl
                      className={PANEL_WRAP_SEGMENT_CLASS}
                      value={articlePaneFrame}
                      ariaLabel={t("appearance_view.article_pane_frame")}
                      onValueChange={(value) =>
                        setArticlePaneFrame(value as ArticlePaneFrame)
                      }
                      options={[
                        {
                          value: "subtle",
                          label: t("appearance_view.article_pane_frame_subtle"),
                        },
                        {
                          value: "none",
                          label: t("appearance_view.article_pane_frame_none"),
                        },
                        {
                          value: "full",
                          label: t("appearance_view.article_pane_frame_full"),
                        },
                      ]}
                    />
                  </PanelRow>
                  <PanelRow label={t("appearance_view.article_mobile_full_title")}>
                    <PanelToggle
                      value={articleMobileFullTitle}
                      onChange={setArticleMobileFullTitle}
                      ariaLabel={t("appearance_view.article_mobile_full_title")}
                    />
                  </PanelRow>
                  <PanelRow
                    stacked
                    label={t("appearance_view.article_quick_actions")}
                    hint={t("appearance_view.article_quick_actions_hint")}
                  >
                    <SegmentedControl
                      className={PANEL_WRAP_SEGMENT_CLASS}
                      value={articleQuickActionMode}
                      ariaLabel={t("appearance_view.article_quick_actions")}
                      onValueChange={(value) =>
                        setArticleQuickActionMode(
                          value as "expand" | "hover" | "always",
                        )
                      }
                      options={[
                        {
                          value: "expand",
                          label: t("appearance_view.article_quick_actions_expand"),
                        },
                        {
                          value: "hover",
                          label: t("appearance_view.article_quick_actions_hover"),
                        },
                        {
                          value: "always",
                          label: t("appearance_view.article_quick_actions_always"),
                        },
                      ]}
                    />
                  </PanelRow>
                </>
              )}
            </>
          )}

          {activeView === "notification" && (
            <>
              <PanelRow
                label={t("appearance_view.timeline_single_side")}
                hint={t("appearance_view.timeline_single_side_hint")}
              >
                <PanelToggle
                  value={timelineSingleSideByView?.["notification"] !== false}
                  onChange={(next) =>
                    setTimelineSingleSideForView("notification", next)
                  }
                  ariaLabel={t("appearance_view.timeline_single_side")}
                />
              </PanelRow>
              <PanelRow
                stacked
                label={t("appearance_view.notification_body")}
                hint={t("appearance_view.notification_body_hint")}
              >
                <SegmentedControl
                  className={PANEL_WRAP_SEGMENT_CLASS}
                  value={notificationBodyOnHover ? "hover" : "inline"}
                  ariaLabel={t("appearance_view.notification_body")}
                  onValueChange={(value) =>
                    setUISetting("notificationBodyOnHover", value === "hover")
                  }
                  options={[
                    {
                      value: "inline",
                      label: t("appearance_view.notification_body_inline"),
                    },
                    {
                      value: "hover",
                      label: t("appearance_view.notification_body_hover"),
                    },
                  ]}
                />
              </PanelRow>
              <PanelRow
                stacked
                label={t("appearance_view.timeline_granularity")}
                hint={t("appearance_view.timeline_granularity_hint")}
              >
                <SegmentedControl
                  className={PANEL_WRAP_SEGMENT_CLASS}
                  value={timelineGranularityByView?.["notification"] ?? "hour"}
                  ariaLabel={t("appearance_view.timeline_granularity")}
                  onValueChange={(value) =>
                    setTimelineGranularityForView(
                      "notification",
                      value as TimelineGranularity,
                    )
                  }
                  options={[
                    {
                      value: "minute",
                      label: t("appearance_view.timeline_granularity_minute"),
                    },
                    {
                      value: "quarter",
                      label: t("appearance_view.timeline_granularity_quarter"),
                    },
                    {
                      value: "hour",
                      label: t("appearance_view.timeline_granularity_hour"),
                    },
                    {
                      value: "day",
                      label: t("appearance_view.timeline_granularity_day"),
                    },
                  ]}
                />
              </PanelRow>
              <PanelRow
                stacked
                label={t("appearance_view.timeline_time_basis")}
                hint={t("appearance_view.timeline_time_basis_hint")}
              >
                <SegmentedControl
                  className={PANEL_WRAP_SEGMENT_CLASS}
                  value={timelineTimeBasisByView?.["notification"] ?? "published"}
                  ariaLabel={t("appearance_view.timeline_time_basis")}
                  onValueChange={(value) =>
                    setTimelineTimeBasisForView(
                      "notification",
                      value as TimelineTimeBasis,
                    )
                  }
                  options={[
                    {
                      value: "published",
                      label: t("appearance_view.timeline_time_basis_published"),
                    },
                    {
                      value: "fetched",
                      label: t("appearance_view.timeline_time_basis_fetched"),
                    },
                  ]}
                />
              </PanelRow>
            </>
          )}

          {activeView === "picture" && (
            <>
              {resolvedPictureLayout === "grid" && (
                <PanelRow
                  label={t("appearance_view.picture_multi_stack")}
                  hint={t("appearance_view.picture_multi_stack_hint")}
                >
                  <PanelToggle
                    value={pictureMultiStack}
                    onChange={(next) =>
                      setUISetting("pictureMultiStack", next)
                    }
                    ariaLabel={t("appearance_view.picture_multi_stack")}
                  />
                </PanelRow>
              )}
              {resolvedPictureLayout === "hover" && (
                <>
                  <PanelRow stacked label={t("appearance_view.hover_row_height")}>
                    <SegmentedControl
                      className={PANEL_WRAP_SEGMENT_CLASS}
                      value={hoverRowHeight}
                      ariaLabel={t("appearance_view.hover_row_height")}
                      onValueChange={(value) =>
                        setHoverRowHeight(
                          value as "compact" | "comfortable",
                        )
                      }
                      options={[
                        {
                          value: "compact",
                          label: t("appearance_view.hover_row_height_compact"),
                        },
                        {
                          value: "comfortable",
                          label: t(
                            "appearance_view.hover_row_height_comfortable",
                          ),
                        },
                      ]}
                    />
                  </PanelRow>
                  <PanelRow stacked label={t("appearance_view.hover_image_size")}>
                    <SegmentedControl
                      className={PANEL_WRAP_SEGMENT_CLASS}
                      value={hoverImageSize}
                      ariaLabel={t("appearance_view.hover_image_size")}
                      onValueChange={(value) =>
                        setHoverImageSize(value as "small" | "large")
                      }
                      options={[
                        {
                          value: "small",
                          label: t("appearance_view.hover_image_size_small"),
                        },
                        {
                          value: "large",
                          label: t("appearance_view.hover_image_size_large"),
                        },
                      ]}
                    />
                  </PanelRow>
                </>
              )}
              {pictureLayoutRaw === "hover" && (
                <div className="space-y-1 pt-1">
                  <div className="text-[11px] font-medium leading-4 text-muted-foreground">
                    {t("appearance_view.hover_multi_scope")}
                  </div>
                  {(
                    [
                      {
                        key: "rowWheel",
                        label: "appearance_view.hover_multi_row_wheel",
                        hint: "appearance_view.hover_multi_row_wheel_hint",
                      },
                      {
                        key: "floatWheel",
                        label: "appearance_view.hover_multi_float_wheel",
                        hint: "appearance_view.hover_multi_float_wheel_hint",
                      },
                      {
                        key: "hSwipe",
                        label: "appearance_view.hover_multi_hswipe",
                        hint: "appearance_view.hover_multi_hswipe_hint",
                      },
                    ] as const
                  ).map((item) => (
                    <PanelRow
                      key={item.key}
                      label={t(item.label)}
                      hint={t(item.hint)}
                    >
                      <PanelToggle
                        value={hoverMultiImage[item.key]}
                        onChange={(next) =>
                          setUISetting("hoverMultiImage", {
                            ...hoverMultiImage,
                            [item.key]: next,
                          } as HoverMultiImageConfig)
                        }
                        ariaLabel={t(item.label)}
                      />
                    </PanelRow>
                  ))}
                </div>
              )}
            </>
          )}

          {activeView === "social" && (
            <PanelRow label={t("appearance_view.expand_long")}>
              <PanelToggle
                value={Boolean(expandLongByView?.social)}
                onChange={(next) => setExpandLongForView("social", next)}
                ariaLabel={t("appearance_view.expand_long")}
              />
            </PanelRow>
          )}

          {activeView === "video" && videoLayout !== "list" && (
            <PanelRow
              stacked
              label={t("appearance_view.video_columns")}
              hint={t("appearance_view.video_columns_hint")}
            >
              <SegmentedControl
                className={PANEL_WRAP_SEGMENT_CLASS}
                value={String(videoColumns)}
                ariaLabel={t("appearance_view.video_columns")}
                onValueChange={(value) =>
                  setUISetting("videoColumns", normalizeVideoColumns(value))
                }
                options={VIDEO_COLUMNS_OPTIONS.map((columns) => ({
                  value: String(columns),
                  label: t(`appearance_view.video_columns_${columns}`),
                }))}
              />
            </PanelRow>
          )}

          {/* 收藏视图没有已读状态：整个「视图设置」区块对收藏不渲染（见外层守卫）。 */}
          <PanelRow
            label={t("appearance_view.read_decision")}
            hint={
              activeView === "video" || activeView === "podcast"
                ? t("appearance_view.read_decision_hint_media")
                : activeView === "recommended" || activeView === "allview"
                  ? t("appearance_view.read_decision_hint_recommended")
                  : t("appearance_view.read_decision_hint")
            }
            stacked
          >
            <SegmentedControl
              className={PANEL_WRAP_SEGMENT_CLASS}
              value={readDecisionFor(activeView)}
              ariaLabel={t("appearance_view.read_decision")}
              onValueChange={(value) =>
                setReadDecision(activeView, value as ReadDecision)
              }
              options={READ_DECISION_OPTIONS[activeView].map((decision) => ({
                value: decision,
                label: t(`appearance_view.read_decision_${decision}`),
              }))}
            />
          </PanelRow>
       </PanelSection>
        )}
     </div>
   </div>
  );
}

/**
 * 浮层宿主：常驻挂载在 App 顶层（与 FilterEditorDialog / SettingsModal 同级）。
 * 打开时 portal 到 body，用 store 里打开瞬间记录的 fixed 锚点渲染；
 * EntryList / 触发按钮重挂不影响这棵子树，所以面板不会关闭、位移或闪动。
 */
export function EntryViewOptionsPanel() {
  const open = useEntryViewOptionsStore((state) => state.open);
  const view = useEntryViewOptionsStore((state) => state.view);
  const order = useEntryViewOptionsStore((state) => state.order);
  const anchor = useEntryViewOptionsStore((state) => state.anchor);

  if (!open || !view || !anchor || typeof document === "undefined") {
    return null;
  }
  return createPortal(
    <EntryViewOptionsPanelContent
      key={view}
      view={view}
      order={order}
      anchor={anchor}
    />,
    document.body,
  );
}
