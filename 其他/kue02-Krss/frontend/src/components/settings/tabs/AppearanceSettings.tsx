import {
  type ReactNode,
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
} from "react";
import { Reorder } from "framer-motion";
import { useTranslation } from "react-i18next";
import {
  useTheme,
  getThemeOptions,
  type Theme,
  type ThemeOption,
} from "@/hooks/useTheme";
import { useAppearanceSettings } from "@/hooks/useAppearanceSettings";
import {
  setUISetting,
  useUISettingActions,
  useUISettingKey,
  resolvePictureLayout,
  resolveExperimentalLayoutVisibility,
  type ArticleLayout,
  type CardImageSize,
  type HoverMultiImageConfig,
  type QuoteStyle,
  type SidebarFeedAppearance,
  type UnreadStyle,
  type ViewSwitcherStyle,
  type ViewSwitcherOverflow,
  UI_SCALE_MIN,
  UI_SCALE_MAX,
  UI_SCALE_PRESETS,
  normalizeUiScale,
  normalizeComponentRadius,
  COMPONENT_RADIUS_MIN,
  COMPONENT_RADIUS_MAX,
  COMPONENT_RADIUS_DEFAULT,
} from "@/hooks/useUISettings";
import { useReadDecisionSetting } from "@/hooks/useReadDecisionSetting";
import { READ_DECISION_OPTIONS, type ReadDecision } from "@/lib/read-decision";
import { AccentColorPicker } from "@/components/settings/tabs/AccentColorPicker";
import { UnreadBadgeCustomizer } from "@/components/settings/tabs/UnreadBadgeCustomizer";
import { FontManagerDialog } from "@/components/settings/FontManagerDialog";
import { FontPairSelector } from "@/components/settings/FontPairSelector";
import { ReadingAppearancePreviewCard } from "@/components/settings/ReadingAppearancePreviewCard";
import { FeedIconBadgesSettings } from "@/components/settings/FeedIconBadgesSettings";
import {
  InfoHint,
  SettingsSubTabsLayout,
} from "@/components/settings/settings-primitives";
import { isLongHint } from "@/components/settings/hint-length";
import type {
  TimelineGranularity,
  TimelineTimeBasis,
} from "@/lib/timeline-model";
import {
  listImportedThemes,
  removeImportedTheme,
} from "@/themes/imported-themes";
import { cn } from "@/lib/utils";
import { AreaMount } from "@/plugins/AreaHost";
import {
  AlertDialog,
  Button,
  Input,
  Label,
  NumberField,
  Slider,
} from "@heroui/react";
import { FeedAvatar } from "@/components/ui/feed-avatar";
import { SegmentedControl } from "@/components/ui/segmented-control";
import type { ArticlePaneFrame } from "@/lib/article-pane-style";
import {
  normalizeVideoColumns,
  normalizeVideoLayout,
  VIDEO_COLUMNS_OPTIONS,
  VIDEO_LAYOUT_OPTIONS,
} from "@/lib/video-grid-layout";
import { Select } from "@/components/ui/select";
import {
  ArrowUpDown,
  Check,
  ChevronLeft,
  ChevronRight,
  Globe,
  LayoutGrid,
  Palette,
  Shapes,
  SlidersHorizontal,
  Smartphone,
  Type,
  X,
} from "lucide-react";
import {
  FileTextIcon,
  ImageIcon,
  BellIcon,
  EyeOffIcon,
  SocialIcon,
  VideoIcon,
  HeadphonesIcon,
  BookmarkIcon,
} from "@/components/ui/icons";
import type { AppearanceViewType } from "@/types/settings";
import { allViewMeta, recommendedMeta } from "@/lib/content-type-meta";
import { useAppearanceViewOrder } from "./useAppearanceViewOrder";

/** 外观页的三个子标签（设置页精简第二批）：主题 / 阅读 / 视图 */
type AppearanceSubTab = "theme" | "reading" | "views";

/** 「按视图设置」分段条的固定顺序（与 audit 表一致） */
const APPEARANCE_VIEW_TAB_ORDER: AppearanceViewType[] = [
  "recommended",
  "article",
  "picture",
  "notification",
  "social",
  "video",
  "podcast",
  "allview",
  "favorites",
];

/** 色块上的骨架条该用深色还是浅色（按底色亮度判断） */
function swatchInk(color?: string) {
  const hex = (color ?? "#ffffff").replace("#", "");
  const full =
    hex.length === 3
      ? hex
          .split("")
          .map((c) => c + c)
          .join("")
      : hex;
  const r = parseInt(full.slice(0, 2), 16) || 0;
  const g = parseInt(full.slice(2, 4), 16) || 0;
  const b = parseInt(full.slice(4, 6), 16) || 0;
  const luminance = (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255;
  return luminance > 0.6 ? "rgba(0,0,0,0.14)" : "rgba(255,255,255,0.45)";
}

/** 主题配色瓷砖：迷你预览 + 名称 + 选中对勾（保留 aria-pressed / title / onClick 语义） */
function ThemeSwatchRow({
  title,
  options,
  value,
  onSelect,
  deletableIds,
  onDelete,
}: {
  title: string;
  options: ThemeOption[];
  value: string;
  onSelect: (id: string) => void;
  /** 这些 id 是「导入主题」，hover 时显示删除按钮 */
  deletableIds?: Set<string>;
  onDelete?: (id: string) => void;
}) {
  const { t } = useTranslation();

  return (
    <div className="space-y-2">
      <div className="text-xs text-muted-foreground">{title}</div>
      <div className="grid grid-cols-2 gap-2 sm:grid-cols-3">
        {options.map((option) => {
          const isActive = option.id === value;
          const ink = swatchInk(option.color);
          const deletable = deletableIds?.has(option.id) ?? false;
          const label = t(`theme.themes.${option.id}`, { defaultValue: option.name });
          return (
            <div key={option.id} className="group relative">
              <button
                type="button"
                onClick={() => onSelect(option.id)}
                aria-pressed={isActive}
                title={label}
                className={cn(
                  "relative w-full overflow-hidden rounded-xl border p-1.5 text-left transition-all",
                  isActive
                    ? "border-primary/60 bg-primary/5 shadow-nf-sm"
                    : "border-border/60 bg-background/40 hover:border-border hover:bg-item-hover",
                )}
              >
                <span
                  aria-hidden
                  className="flex h-14 w-full flex-col justify-end gap-1 rounded-lg p-2"
                  style={{ backgroundColor: option.color }}
                >
                  <span
                    className="h-1.5 w-2/3 rounded-full"
                    style={{ backgroundColor: ink }}
                  />
                  <span
                    className="h-1.5 w-1/2 rounded-full"
                    style={{ backgroundColor: ink }}
                  />
                </span>
                <span className="mt-1.5 flex items-center gap-1.5 px-0.5">
                  <span
                    className="size-2.5 shrink-0 rounded-full border border-border"
                    style={{ backgroundColor: option.color }}
                  />
                  <span className="truncate text-xs font-medium text-foreground">
                    {label}
                  </span>
                  {isActive && (
                    <Check
                      className="ml-auto size-3.5 shrink-0 text-primary"
                      strokeWidth={2.5}
                    />
                  )}
                </span>
              </button>
              {deletable && onDelete && (
                <button
                  type="button"
                  onClick={(event) => {
                    event.stopPropagation();
                    onDelete(option.id);
                  }}
                  aria-label={t("theme.import.delete")}
                  title={t("theme.import.delete")}
                  className="absolute right-1 top-1 hidden size-5 items-center justify-center rounded-full bg-background/90 text-muted-foreground shadow-nf-sm hover:text-danger group-hover:flex [@media(hover:none)]:flex [@media(hover:none)]:size-7"
                >
                  <X className="size-3" strokeWidth={2.5} />
                </button>
              )}
            </div>
          );
        })}
      </div>
    </div>
  );
}

function SectionCard({
  icon,
  title,
  description,
  action,
  children,
  className,
  descriptionMode = "auto",
}: {
  icon: ReactNode;
  title: string;
  description?: string;
  action?: ReactNode;
  children: ReactNode;
  className?: string;
  /** 描述呈现方式：auto=按长度（长说明转问号 Tooltip），inline=始终内联，tooltip=始终问号 */
  descriptionMode?: "auto" | "inline" | "tooltip";
}) {
  const showDescTooltip =
    !!description &&
    (descriptionMode === "tooltip" ||
      (descriptionMode === "auto" && isLongHint(description)));
  const showDescInline =
    !!description &&
    !showDescTooltip &&
    (descriptionMode === "inline" || descriptionMode === "auto");
  return (
    <section
      className={cn(
        "overflow-hidden rounded-2xl border border-border/60 bg-card/30 shadow-nf-sm",
        className,
      )}
    >
      <div
        className={cn(
          "flex flex-wrap justify-between gap-3 border-b border-border/50 px-4 py-3.5",
          showDescInline ? "items-start" : "items-center",
        )}
      >
        <div
          className={cn(
            "flex min-w-0 gap-3",
            showDescInline ? "items-start" : "items-center",
          )}
        >
          <span
            className={cn(
              "flex size-8 shrink-0 items-center justify-center rounded-[var(--radius)] bg-primary/10 text-primary",
              showDescInline && "mt-0.5",
            )}
          >
            {icon}
          </span>
          <div className="min-w-0">
            <h2 className="text-sm font-semibold text-foreground">
              {title}
              {showDescTooltip && (
                <InfoHint className="-ml-0.5 align-middle" text={description!} />
              )}
            </h2>
            {showDescInline && (
              <p className="mt-0.5 text-xs leading-relaxed text-muted-foreground">
                {description}
              </p>
            )}
          </div>
        </div>
        {action && <div className="shrink-0">{action}</div>}
      </div>
      <div className="px-3 py-1.5">{children}</div>
    </section>
  );
}

/** 分区里的子分组小标题 */
function GroupLabel({ children }: { children: ReactNode }) {
  return (
    <div className="px-1 pb-1 pt-4 text-[11px] font-semibold uppercase tracking-wider text-muted-foreground/80">
      {children}
    </div>
  );
}

/** 设置行：左侧说明 + 右侧控件（DOM 契约：label 与控件同为根节点子元素） */
function SettingRow({
  label,
  children,
  disabled = false,
  hint,
  hintMode = "auto",
  controlClassName,
  rowClassName,
  labelClassName,
}: {
  label: string;
  children: ReactNode;
  /** 该行当前不生效（如「滚动标已读」关了之后的「已读判定」）：整行变淡且不可交互 */
  disabled?: boolean;
  hint?: string;
  /** hint 呈现方式：auto=按长度（长说明转问号 Tooltip），inline=始终内联，tooltip=始终问号 */
  hintMode?: "auto" | "inline" | "tooltip";
  /** 右侧控件包裹层附加类名（如窄屏时允许换行/收缩） */
  controlClassName?: string;
  /** 设置行根节点附加类名（如多行控件时顶部对齐） */
  rowClassName?: string;
  /** 左侧标签包裹层附加类名（如与多行控件首行对齐） */
  labelClassName?: string;
}) {
  const showHintTooltip =
    !!hint &&
    (hintMode === "tooltip" || (hintMode === "auto" && isLongHint(hint)));
  const showHintInline =
    !!hint && !showHintTooltip && (hintMode === "inline" || hintMode === "auto");
  return (
    // 对齐 Nextflux 的设置行：min-h-12 / px-1 py-2.5 / 标签 14px
    <div
      className={cn(
        "flex min-h-12 flex-wrap items-center justify-between gap-x-4 gap-y-2 px-1 py-2.5",
        disabled && "opacity-60",
        rowClassName,
      )}
      aria-disabled={disabled || undefined}
    >
      <div className={cn("text-sm text-foreground", labelClassName)}>
        {label}
        {showHintTooltip && (
          <InfoHint className="-ml-0.5 align-middle" text={hint!} />
        )}
        {showHintInline && (
          <div className="mt-0.5 text-xs text-muted-foreground">{hint}</div>
        )}
      </div>
      <div
        className={cn(
          "flex items-center gap-2",
          disabled && "pointer-events-none",
          controlClassName,
        )}
      >
        {children}
      </div>
    </div>
  );
}

/** 形状 · 圆角基准滑杆刻度（0 / 8 默认 / 16 / 24px） */
const COMPONENT_RADIUS_MARKS = [
  COMPONENT_RADIUS_MIN,
  COMPONENT_RADIUS_DEFAULT,
  16,
  COMPONENT_RADIUS_MAX,
] as const;

export function AppearanceSettings() {
  const { t } = useTranslation();
  const {
    theme,
    setTheme,
    lightTheme,
    setLightTheme,
    darkTheme,
    setDarkTheme,
  } = useTheme();
  // 第二批：外观拆成三个子标签；按视图设置一次只显示一个视图面板
  const [subTab, setSubTab] = useState<AppearanceSubTab>("theme");
  const [activeView, setActiveView] = useState<AppearanceViewType>("article");
  // 「更多细节」只记录当前展开的是哪个视图（切换视图自动收起）
  const [detailsOpenView, setDetailsOpenView] = useState<AppearanceViewType | null>(
    null,
  );
  // 移动端样式折叠卡默认收起
  const [mobileStylesOpen, setMobileStylesOpen] = useState(false);
  // 待删除的导入主题 id（null = 未弹出确认框）；用受控 AlertDialog 代替 window.confirm。
  const [pendingDeleteId, setPendingDeleteId] = useState<string | null>(null);
  // 主题库变化（插件导入 / 本页删除 / 远端覆盖）后自增，触发下面 options 重新读取 localStorage。
  const [importedThemesVersion, setImportedThemesVersion] = useState(0);
  useEffect(() => {
    const bump = () => setImportedThemesVersion((version) => version + 1);
    window.addEventListener("krss:imported-themes-changed", bump);
    return () => window.removeEventListener("krss:imported-themes-changed", bump);
  }, []);
  const lightThemeOptions = useMemo(
    () => getThemeOptions("light"),
    [importedThemesVersion],
  );
  const darkThemeOptions = useMemo(
    () => getThemeOptions("dark"),
    [importedThemesVersion],
  );
  const importedThemeIds = useMemo(
    () => new Set(listImportedThemes().map((item) => item.id)),
    [importedThemesVersion],
  );
  const handleDeleteImportedTheme = useCallback(
    (id: string) => {
      // 删的是当前选中项 → 回退到内置默认，避免 data-theme 指向已删主题。
      if (lightTheme === id) setLightTheme("light");
      if (darkTheme === id) setDarkTheme("dark");
      removeImportedTheme(id);
    },
    [darkTheme, lightTheme, setDarkTheme, setLightTheme],
  );
  const cardImageSize = useUISettingKey("cardImageSize");
  const cardPreviewLines = useUISettingKey("cardPreviewLines");
  const [fontManagerOpen, setFontManagerOpen] = useState(false);
  const fetchReadableByView = useUISettingKey("fetchReadableByView");
  // 进视口预载恒开、并发固定 5（两项设置均已移除）
  const expandLongByView = useUISettingKey("expandLongByView");
  const mobileSidebarShowViews = useUISettingKey("mobileSidebarShowViews");
  const mobileEntryMenuPlacement = useUISettingKey("mobileEntryMenuPlacement");
  const mobileSwipeActionStyle = useUISettingKey("mobileSwipeActionStyle");
  const mobileEntrySwipeMode = useUISettingKey("mobileEntrySwipeMode");
  const uiScale = useUISettingKey("uiScale");
  const uiFontFamily = (useUISettingKey("uiFontFamily") as string) ?? "";
  const uiFontFamilyCjk = useUISettingKey("uiFontFamilyCjk") as
    | string
    | undefined;
  const quoteStyle = useUISettingKey("quoteStyle");
  const componentRadiusRaw = useUISettingKey("componentRadius");
  const componentRadius = normalizeComponentRadius(componentRadiusRaw);
  const unreadStyle = useUISettingKey("unreadStyle");
  const sidebarFeedAppearance = useUISettingKey("sidebarFeedAppearance");
  const viewSwitcherStyle = useUISettingKey("viewSwitcherStyle");
  const viewSwitcherOverflow = useUISettingKey("viewSwitcherOverflow");
  // 第三栏（正文栏）白色卡片底：默认开 = 现状；关掉透明、透出页面底色
  const contentPanelBackground = useUISettingKey("contentPanelBackground");
  // 文章顶部阅读进度条：默认开
  const readingProgressBar = useUISettingKey("readingProgressBar");
  // 头部「已读」按钮左键执行哪个动作：all=全部标记已读（默认）/ above=可视区域以上标为已读
  const markReadAction = useUISettingKey("markReadAction");
  // 按视图「已读判定」：每个视图单独选择，通用开关与「跟随通用」已移除
  const { getDecision: readDecisionFor, setDecision: setReadDecision } =
    useReadDecisionSetting();
  // 第十五批：通知视图时间线的按视图设置（粒度）+ 窄栏合一栏
  const timelineGranularityByView = useUISettingKey("timelineGranularityByView");
  // 26-2：通知视图时间线的时间基准（发布时间 / 抓取时间）
  const timelineTimeBasisByView = useUISettingKey("timelineTimeBasisByView");
  const timelineSingleSideByView = useUISettingKey("timelineSingleSideByView");
  const notificationLayout = useUISettingKey("notificationLayout");
  const {
    setFetchReadableForView,
    setExpandLongForView,
    setUiScale,
    setQuoteStyle,
    setComponentRadius,
    setUnreadStyle,
    setSidebarFeedAppearance,
    setTimelineGranularityForView,
    setTimelineTimeBasisForView,
    setTimelineSingleSideForView,
    setCardImageSize,
    setCardPreviewLines,
    setPictureLayout,
    setArticleLayout,
    setArticlePushDirection,
    setArticleCoverList,
    setHoverRowHeight,
    setArticleListRowHeight,
    setArticleQuickActionMode,
    setArticleMobileFullTitle,
    setHoverImageSize,
  } = useUISettingActions();
  const { data: appearanceSettings } = useAppearanceSettings();
  const pictureLayout = useUISettingKey("pictureLayout");
  const articleLayout = useUISettingKey("articleLayout");
  /* 实验布局批：正文推入方向 + 覆盖第二栏 */
  const articlePushDirection = useUISettingKey("articlePushDirection");
  const articleCoverList = useUISettingKey("articleCoverList");
  /* 实验布局批：实验布局入口可见性（关闭仅隐藏入口，已选中的仍照常渲染） */
  const expVisibility = resolveExperimentalLayoutVisibility({
    experimentalFeaturesEnabled: useUISettingKey("experimentalFeaturesEnabled"),
    experimentalPictureHover: useUISettingKey("experimentalPictureHover"),
    experimentalArticleRows: useUISettingKey("experimentalArticleRows"),
  });
  const hoverRowHeight = useUISettingKey("hoverRowHeight");
  const articleListRowHeight = useUISettingKey("articleListRowHeight");
  const articleQuickActionMode = useUISettingKey("articleQuickActionMode");
  const articleMobileFullTitle = useUISettingKey("articleMobileFullTitle");
  const articlePaneFrame = useUISettingKey("articlePaneFrame");
  /* 视频视图（issue #11）：每行视频列数（自动/2–6） */
  const videoColumns = useUISettingKey("videoColumns");
  /* 视频视图布局形态：网格（多列缩略图墙） / 横向列表（每行一个） */
  const videoLayout = useUISettingKey("videoLayout");
  /* 推荐视图播客 / 视频卡片头部排布：默认 false = 头像左列 + 顶行在封面/缩略图上方 */
  const recommendMediaInlineHeader =
    useUISettingKey("recommendMediaInlineHeader") === true;
  /* 收藏视图排布：list（默认）/ mixed（混合布局） */
  const favoritesLayout = (useUISettingKey("favoritesLayout") ?? "list") as
    | "list"
    | "mixed";
  const { setArticlePaneFrame } = useUISettingActions();
  const hoverImageSize = useUISettingKey("hoverImageSize");
  const hoverMultiImageSetting = useUISettingKey(
    "hoverMultiImage",
  ) as HoverMultiImageConfig | undefined;
  // 29-4：老数据可能缺 hoverMultiImage 键，按默认值兜底（与 DEFAULT_UI_SETTINGS 一致）
  const hoverMultiImage: HoverMultiImageConfig = {
    rowWheel: hoverMultiImageSetting?.rowWheel ?? true,
    floatWheel: hoverMultiImageSetting?.floatWheel ?? false,
    hSwipe: hoverMultiImageSetting?.hSwipe ?? false,
  };
  const resolvedPictureLayout = resolvePictureLayout(pictureLayout);
  /** 图片视图「多图叠加」：开 = 多图条目叠成一摞；关 = 每条图片逐张铺进瀑布流 */
  const pictureMultiStack = useUISettingKey("pictureMultiStack");
  /** 29-1：通知视图正文放哪儿（false = 卡片内现状 / true = 悬停浮块） */
  const notificationBodyOnHoverRaw = useUISettingKey("notificationBodyOnHover");
  const notificationBodyOnHover = notificationBodyOnHoverRaw ?? false;

  const themeOptions = useMemo(
    () => [
      {
        value: "system" as Theme,
        label: (
          <>
            <svg
              className="size-4"
              fill="none"
              stroke="currentColor"
              viewBox="0 0 24 24"
            >
              <path
                strokeLinecap="round"
                strokeLinejoin="round"
                strokeWidth={1.5}
                d="M9.75 17L9 20l-1 1h8l-1-1-.75-3M3 13h18M5 17h14a2 2 0 002-2V5a2 2 0 00-2-2H5a2 2 0 00-2 2v10a2 2 0 002 2z"
              />
            </svg>
            <span>{t("theme.system")}</span>
          </>
        ),
      },
      {
        value: "light" as Theme,
        label: (
          <>
            <svg
              className="size-4"
              fill="none"
              stroke="currentColor"
              viewBox="0 0 24 24"
            >
              <path
                strokeLinecap="round"
                strokeLinejoin="round"
                strokeWidth={1.5}
                d="M12 3v1m0 16v1m9-9h-1M4 12H3m15.364 6.364l-.707-.707M6.343 6.343l-.707-.707m12.728 0l-.707.707M6.343 17.657l-.707.707M16 12a4 4 0 11-8 0 4 4 0 018 0z"
              />
            </svg>
            <span>{t("theme.light")}</span>
          </>
        ),
      },
      {
        value: "dark" as Theme,
        label: (
          <>
            <svg
              className="size-4"
              fill="none"
              stroke="currentColor"
              viewBox="0 0 24 24"
            >
              <path
                strokeLinecap="round"
                strokeLinejoin="round"
                strokeWidth={1.5}
                d="M20.354 15.354A9 9 0 018.646 3.646 9.003 9.003 0 0012 21a9.003 9.003 0 008.354-5.646z"
              />
            </svg>
            <span>{t("theme.dark")}</span>
          </>
        ),
      },
    ],
    [t],
  );

  const {
    orderedTypes,
    disabledContentTypes,
    handleReorder,
    handleRemoveType,
    handleAddType,
  } = useAppearanceViewOrder(appearanceSettings);

  // 分类 chips 单行横滑轨道：非交互方向箭头（仅可滚动方向显示，滚动 / 尺寸变化实时更新）。
  // 轨道在弹层里，弹层关闭时 DOM 不存在；用 callback ref 把节点存进 state，挂载 / 卸载都能触发重新绑定监听。
  const [categoryListEl, setCategoryListEl] = useState<HTMLDivElement | null>(null);
  const categoryListRef = useCallback((el: HTMLDivElement | null) => {
    setCategoryListEl(el);
  }, []);
  const [categoryScroll, setCategoryScroll] = useState({
    left: false,
    right: false,
  });
  useEffect(() => {
    const el = categoryListEl;
    if (!el) return;
    const update = () => {
      const max = el.scrollWidth - el.clientWidth;
      setCategoryScroll({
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
  }, [categoryListEl, orderedTypes.length]);

  /**
   * 当前视图的「更多细节」行数（按当前布局下真实出现的细分项计算）。
   * 文章 / 图片的细分项受布局开关控制（与原先堆叠卡片的显示条件保持一致），
   * 只有当前布局下有可展开项时才显示「更多细节」入口。
   */
  const viewDetailsCount = useMemo(() => {
    switch (activeView) {
      case "notification":
        return 2;
      case "article": {
        const base = 1 + (articlePushDirection !== "down" ? 1 : 0);
        if (articleLayout === "list") return base + 2;
        if (articleLayout === "inoreader") return base + 4;
        return base;
      }
      case "picture": {
        const hoverSize =
          resolvedPictureLayout === "hover"
            ? 2
            : 0;
        const hoverMulti = pictureLayout === "hover" ? 3 : 0;
        return hoverSize + hoverMulti;
      }
      case "video":
        return videoLayout !== "list" ? 1 : 0;
      default:
        return 0;
    }
  }, [
    activeView,
    articleLayout,
    articlePushDirection,
    pictureLayout,
    resolvedPictureLayout,
    videoLayout,
  ]);
  const detailsOpen = detailsOpenView === activeView;
  const detailsSummaryKey =
    activeView === "notification"
      ? "appearance_view.details_summary_notification"
      : activeView === "article"
        ? "appearance_view.details_summary_article"
        : activeView === "picture"
          ? "appearance_view.details_summary_picture"
          : activeView === "video"
            ? "appearance_view.details_summary_video"
            : null;


  const RecommendedIcon = recommendedMeta.icon;
  const AllViewIcon = allViewMeta.icon;

  const contentTypeMeta: Record<
    AppearanceViewType,
    { label: string; icon: ReactNode }
  > = useMemo(
    () => ({
      article: {
        label: t("content_type.article"),
        icon: <FileTextIcon className="size-4" />,
      },
      picture: {
        label: t("content_type.picture"),
        icon: <ImageIcon className="size-4" />,
      },
      notification: {
        label: t("content_type.notification"),
        icon: <BellIcon className="size-4" />,
      },
      social: {
        label: t("content_type.social"),
        icon: <SocialIcon className="size-4" />,
      },
      video: {
        label: t("content_type.video"),
        icon: <VideoIcon className="size-4" />,
      },
      podcast: {
        label: t("content_type.podcast"),
        icon: <HeadphonesIcon className="size-4" />,
      },
      favorites: {
        label: t("content_type.favorites"),
        icon: <BookmarkIcon className="size-4" />,
      },
      recommended: {
        label: t(recommendedMeta.labelKey),
        icon: <RecommendedIcon className="size-4" />,
      },
      allview: {
        label: t(allViewMeta.labelKey),
        icon: <AllViewIcon className="size-4" />,
      },
    }),
    [t, RecommendedIcon, AllViewIcon],
  );

  const subtabsBodyRef = useRef<HTMLDivElement>(null);

  return (
    <>
      {/* 第二批：外观拆成 主题 / 阅读 / 视图 三个子标签，顶部全宽分段切换。
          子标签条固定在滚动区外（草图 B：subtabs-wrap + s-body），绝不覆盖下面的设置卡。 */}
      <SettingsSubTabsLayout
        tabsTestId="appearance-subtabs"
        bodyTestId="appearance-subtabs-body"
        bodyClassName="space-y-4"
        bodyRef={subtabsBodyRef}
        tabs={
          <SegmentedControl
            fullWidth
            value={subTab}
            onValueChange={(value) => {
              setSubTab(value as AppearanceSubTab);
              // 换子标签回到顶部，避免停在上一个子页的滚动位置。
              if (subtabsBodyRef.current) subtabsBodyRef.current.scrollTop = 0;
            }}
            options={[
              { value: "theme", label: t("appearance_tabs.theme") },
              { value: "reading", label: t("appearance_tabs.reading") },
              { value: "views", label: t("appearance_tabs.views") },
            ]}
          />
        }
      >

      {subTab === "theme" && (
        <>
      {/* 主题：模式 + 配色合并成一块（2026-09-17 用户要求整理）。
          原先「主题」（跟随系统/浅色/深色）与「配色主题」（亮色配色/暗色配色）并排摆、
          都用「亮/暗」字眼，看着像同一个东西设置了两遍；现在同一张卡片里说明：
          **模式决定用哪一栏皮肤**。 */}
      <SectionCard
        icon={<Palette className="size-4" strokeWidth={1.75} />}
        title={t("theme.label")}
        description={t("theme.description")}
        action={
          <SegmentedControl
            className="shrink-0"
            value={theme}
            onValueChange={setTheme}
            options={themeOptions}
          />
        }
      >
        <div className="border-t border-border/50 pt-3">
          <div className="mb-2">
            <div className="text-sm font-medium">
              {t("theme.palette_label")}
            </div>
            <div className="text-xs text-muted-foreground">
              {t("theme.palette_description")}
            </div>
          </div>
          <div className="space-y-2.5">
            <ThemeSwatchRow
              title={t("theme.light_palette")}
              options={lightThemeOptions}
              value={lightTheme}
              onSelect={(id) => setLightTheme(id)}
              deletableIds={importedThemeIds}
              onDelete={(id) => setPendingDeleteId(id)}
            />
            <ThemeSwatchRow
              title={t("theme.dark_palette")}
              options={darkThemeOptions}
              value={darkTheme}
              onSelect={(id) => setDarkTheme(id)}
              deletableIds={importedThemeIds}
              onDelete={(id) => setPendingDeleteId(id)}
            />
            <AreaMount area="settings.appearance" variant="settings" selection={{}} />
          </div>
        </div>
        <div className="mt-3 border-t border-border/60 pt-3">
          <SettingRow label={t("theme.accent_color")}>
            <AccentColorPicker />
          </SettingRow>
        </div>
      </SectionCard>
      {/* 形状 —— 圆角（第五批 J 项三合一重做：0–24px 可拖拽滑杆，默认 8px 保持旧版默认观感） */}
      <SectionCard
        icon={<Shapes className="size-4" strokeWidth={1.75} />}
        title={t("appearance_shape.title")}
        description={t("appearance_shape.description")}
        descriptionMode="inline"
      >
        <div className="divide-y divide-border/50">
          <SettingRow
            label={t("appearance_shape.radius")}
            controlClassName="w-full sm:w-72"
          >
            <div className="flex w-full items-start gap-3">
              <div className="min-w-0 flex-1">
                <Slider
                  className="w-full"
                  minValue={COMPONENT_RADIUS_MIN}
                  maxValue={COMPONENT_RADIUS_MAX}
                  step={1}
                  value={componentRadius}
                  onChange={(value) =>
                    setComponentRadius(
                      Array.isArray(value) ? (value[0] ?? componentRadius) : value,
                    )
                  }
                  aria-label={t("appearance_shape.radius")}
                >
                  {/* HeroUI v3 的 Slider 必须自己挂 Track/Fill/Thumb，只写 props 会渲染成空轨道 */}
                  <Slider.Track>
                    <Slider.Fill />
                    <Slider.Thumb />
                  </Slider.Track>
                </Slider>
                <div
                  aria-hidden
                  data-testid="appearance-radius-scale"
                  className="mt-0.5 flex justify-between px-1 text-[10px] tabular-nums text-muted-foreground"
                >
                  {COMPONENT_RADIUS_MARKS.map((mark) => (
                    <span key={mark}>{mark}</span>
                  ))}
                </div>
              </div>
              <span className="w-10 shrink-0 pt-0.5 text-right text-xs tabular-nums text-muted-foreground">
                {componentRadius}px
              </span>
            </div>
          </SettingRow>
        </div>

        {/*
          实时预览（照 HeroUI 主题页那套）：旋钮写的是 CSS 变量（--radius / --field-radius /
          --ui-icon-radius），所以这里**不需要任何联动代码** —— 档位一切，下面这几个现成组件当场跟着变。
          预览是只读的（不可点、不进 Tab 序），点它不会改任何设置。
        */}
        <div className="relative mt-3 overflow-hidden rounded-2xl border border-border/60 bg-secondary/20 p-3">
          <div
            aria-hidden
            className="pointer-events-none absolute inset-0 opacity-60 [background-image:radial-gradient(circle_at_1px_1px,var(--border)_1px,transparent_0)] [background-size:14px_14px]"
          />
          <div className="relative">
          <div className="mb-2 flex flex-wrap items-baseline justify-between gap-x-3 gap-y-1">
            <div className="text-xs font-medium">
              {t("appearance_shape.preview_title")}
            </div>
            <div className="text-[11px] text-muted-foreground">
              {t("appearance_shape.preview_hint")}
            </div>
          </div>
          <div inert className="flex select-none flex-wrap items-center gap-3">
            <Button size="sm" excludeFromTabOrder>
              {t("appearance_shape.preview_button")}
            </Button>
            <Input
              className="w-28"
              placeholder={t("appearance_shape.preview_input")}
              tabIndex={-1}
              readOnly
            />
            <Select
              className="w-24 shrink-0"
              ariaLabel={t("appearance_shape.preview_select")}
              value="preview"
              onChange={() => {}}
              options={[
                { value: "preview", label: t("appearance_shape.preview_select") },
              ]}
            />
            {/* 卡片照 HeroUI card.css 的原生规则 `min(32px, var(--radius-3xl))`：
                基准 8px → 24px（旧版默认观感），12px 起随基准拉大但封顶 32px */}
            <div
              className="border border-border bg-card px-3 py-2 text-xs"
              style={{ borderRadius: "min(32px, var(--radius-3xl))" }}
            >
              {t("appearance_shape.preview_card")}
            </div>
            <span
              title={t("appearance_shape.preview_icon")}
              className="flex items-center gap-1.5"
            >
              {/* 两个都是真实抓下来的 favicon（一次性从现有源里挑的样本，已打包进前端）：
                  左边本身是圆形 logo、右边本身是方形 —— 真实图标就长这样，比兜底的 RSS 图标好认 */}
              <FeedAvatar src="/preview-icons/feed-round.png" size={20} />
              <FeedAvatar src="/preview-icons/feed-square.png" size={20} />
            </span>
          </div>
          </div>
        </div>
      </SectionCard>
        </>
      )}

      {subTab === "reading" && (
        <>
      {/* 阅读与列表（对齐 Nextflux 的 Appearance / Readability）
          21 批之后这一节不再只是本机偏好：全部随服务端同步（只有「界面字号」按设备各存一套），
          所以原来那行「仅保存在本机（换设备不影响）」已经不准，已删掉。 */}
      <SectionCard
        icon={<Type className="size-4" strokeWidth={1.75} />}
        title={t("appearance_reading.title")}
        description={t("appearance_reading.description")}
      >
        <GroupLabel>{t("appearance_reading.group_typography")}</GroupLabel>
        <div className="divide-y divide-border/50">
          <SettingRow
            label={t("appearance_reading.font_manage_title")}
            hint={t("appearance_reading.font_manage_desc")}
          >
            <Button
              size="sm"
              variant="tertiary"
              onPress={() => setFontManagerOpen(true)}
            >
              {t("appearance_reading.font_manage")}
            </Button>
          </SettingRow>
          <FontManagerDialog
            open={fontManagerOpen}
            onOpenChange={setFontManagerOpen}
          />
          <SettingRow
            label={t("appearance_reading.roles_title")}
            hint={t("appearance_reading.roles_description")}
          >
            <ReadingAppearancePreviewCard />
          </SettingRow>
          <SettingRow
            label={t("appearance_reading.ui_scale")}
            hint={t("appearance_reading.ui_scale_hint")}
            controlClassName="min-w-0 max-w-full"
          >
            <div className="flex flex-wrap items-center justify-end gap-2">
              <SegmentedControl
                className="shrink-0"
                value={String(uiScale)}
                onValueChange={(value) => setUiScale(Number(value))}
                options={UI_SCALE_PRESETS.map((scale) => ({
                  value: String(scale),
                  label: `${Math.round(scale * 100)}%`,
                }))}
              />
              <NumberField
                className="w-40 shrink-0"
                value={normalizeUiScale(uiScale)}
                minValue={UI_SCALE_MIN}
                maxValue={UI_SCALE_MAX}
                step={0.05}
                formatOptions={{ style: "percent" }}
                onChange={(value) => {
                  if (Number.isFinite(value)) setUiScale(value);
                }}
              >
                <Label className="sr-only">
                  {t("appearance_reading.ui_scale_custom")}
                </Label>
                <NumberField.Group>
                  <NumberField.DecrementButton />
                  <NumberField.Input />
                  <NumberField.IncrementButton />
                </NumberField.Group>
              </NumberField>
            </div>
          </SettingRow>
          <SettingRow
            label={t("appearance_reading.ui_font")}
            hint={t("appearance_reading.ui_font_hint")}
            controlClassName="w-full min-w-0 max-w-full flex-wrap sm:w-auto sm:flex-1 sm:justify-end"
            rowClassName="sm:items-start"
            labelClassName="sm:flex sm:h-9 sm:items-center"
          >
            <div className="flex w-full min-w-0 sm:w-auto">
              <FontPairSelector
                variant="inline"
                value={{
                  fontFamily: uiFontFamily,
                  fontFamilyCjk: uiFontFamilyCjk,
                }}
                onChange={(next) => {
                  setUISetting("uiFontFamily", next.fontFamily);
                  setUISetting("uiFontFamilyCjk", next.fontFamilyCjk);
                }}
              />
            </div>
          </SettingRow>
        </div>

        <GroupLabel>{t("appearance_reading.group_cards")}</GroupLabel>
        <div className="divide-y divide-border/50">
          <SettingRow label={t("appearance_reading.sidebar_feed_appearance")}>
            <SegmentedControl
              className="shrink-0"
              value={sidebarFeedAppearance}
              onValueChange={(value) =>
                setSidebarFeedAppearance(value as SidebarFeedAppearance)
              }
              options={[
                {
                  value: "default",
                  label: t("appearance_reading.sidebar_feed_default"),
                },
                {
                  value: "name_and_site",
                  label: t("appearance_reading.sidebar_feed_name_and_site"),
                },
              ]}
            />
          </SettingRow>
          <SettingRow
            label={t("appearance_reading.content_panel_background")}
            hint={t("appearance_reading.content_panel_background_hint")}
          >
            <SegmentedControl
              className="shrink-0"
              value={contentPanelBackground ? "on" : "off"}
              onValueChange={(value) =>
                setUISetting("contentPanelBackground", value === "on")
              }
              options={[
                { value: "off", label: t("appearance_view.off") },
                { value: "on", label: t("appearance_view.on") },
              ]}
            />
          </SettingRow>
          <SettingRow label={t("appearance_reading.unread_style")}>
            <div className="flex shrink-0 items-center gap-2">
              <SegmentedControl
                value={unreadStyle === "dim" ? "dim" : "badge"}
                onValueChange={(value) => setUnreadStyle(value as UnreadStyle)}
                options={[
                  {
                    value: "badge",
                    label: t("appearance_reading.unread_style_badge"),
                  },
                  { value: "dim", label: t("appearance_reading.unread_style_dim") },
                ]}
              />
              {/* 13-3：选「角标」时右侧多一个「⚙ 自定义」，点开是 HeroUI Popover 配置面板 */}
              {unreadStyle !== "dim" && <UnreadBadgeCustomizer />}
            </div>
          </SettingRow>
          <FeedIconBadgesSettings />
          <SettingRow label={t("appearance_reading.quote_style")}>
            <SegmentedControl
              className="shrink-0"
              value={quoteStyle}
              onValueChange={(value) => setQuoteStyle(value as QuoteStyle)}
              options={[
                {
                  value: "block",
                  label: t("appearance_reading.quote_style_block"),
                },
                {
                  value: "divider",
                  label: t("appearance_reading.quote_style_divider"),
                },
                {
                  value: "card",
                  label: t("appearance_reading.quote_style_card"),
                },
              ]}
            />
          </SettingRow>
        </div>

        <GroupLabel>{t("appearance_reading.group_article")}</GroupLabel>
        <div className="divide-y divide-border/50">
          <SettingRow
            label={t("appearance_reading.reading_progress_bar")}
            hint={t("appearance_reading.reading_progress_bar_hint")}
          >
            <SegmentedControl
              className="shrink-0"
              value={readingProgressBar ? "on" : "off"}
              onValueChange={(value) =>
                setUISetting("readingProgressBar", value === "on")
              }
              options={[
                { value: "on", label: t("appearance_view.on") },
                { value: "off", label: t("appearance_view.off") },
              ]}
            />
          </SettingRow>
        </div>

      </SectionCard>
      {/* 移动端样式（第二批收拢：阅读子标签内折叠卡，默认收起） */}
      <section
        className="overflow-hidden rounded-2xl border border-border/60 bg-card/30 shadow-nf-sm"
        data-testid="appearance-mobile-collapsible"
      >
        <button
          type="button"
          aria-expanded={mobileStylesOpen}
          aria-controls="appearance-mobile-styles-body"
          onClick={() => setMobileStylesOpen((open) => !open)}
          className="flex w-full items-center gap-2 px-4 py-3.5 text-left transition-colors hover:bg-secondary/30 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-inset focus-visible:ring-ring"
        >
          <ChevronRight
            className={cn(
              "size-4 shrink-0 text-muted-foreground transition-transform duration-150",
              mobileStylesOpen && "rotate-90",
            )}
            aria-hidden="true"
          />
          <span className="flex size-8 shrink-0 items-center justify-center rounded-[var(--radius)] bg-primary/10 text-primary">
            <Smartphone className="size-4" strokeWidth={1.75} />
          </span>
          <span className="flex min-w-0 flex-1 flex-col">
            <span className="text-sm font-semibold text-foreground">
              {t("appearance_mobile.title")}
            </span>
            <span className="truncate text-xs text-muted-foreground">
              {t("appearance_mobile.collapsed_summary")}
            </span>
          </span>
          <span className="shrink-0 rounded-md bg-secondary/60 px-2 py-0.5 text-xs tabular-nums text-muted-foreground">
            {t("appearance_view.details_count", { count: 4 })}
          </span>
        </button>
        {mobileStylesOpen && (
          <div
            id="appearance-mobile-styles-body"
            className="divide-y divide-border/50 border-t border-border/50 px-3 py-1.5"
          >
          <SettingRow
            label={t("appearance_mobile.sidebar_views")}
            hint={t("appearance_mobile.sidebar_views_hint")}
          >
            <SegmentedControl
              className="shrink-0 max-sm:h-12 max-sm:p-0.5 max-sm:[&>button]:h-11 max-sm:[&>button]:px-4"
              value={mobileSidebarShowViews ? "on" : "off"}
              onValueChange={(value) =>
                setUISetting("mobileSidebarShowViews", value === "on")
              }
              options={[
                { value: "off", label: t("appearance_view.off") },
                { value: "on", label: t("appearance_view.on") },
              ]}
            />
          </SettingRow>
          <SettingRow
            label={t("appearance_mobile.entry_menu")}
            hint={t("appearance_mobile.entry_menu_hint")}
          >
            <SegmentedControl
              className="shrink-0 max-sm:h-12 max-sm:p-0.5 max-sm:[&>button]:h-11 max-sm:[&>button]:px-4"
              value={mobileEntryMenuPlacement ?? "sheet"}
              onValueChange={(value) =>
                setUISetting(
                  "mobileEntryMenuPlacement",
                  value as "sheet" | "anchor",
                )
              }
              options={[
                {
                  value: "sheet",
                  label: t("appearance_mobile.entry_menu_sheet"),
                },
                {
                  value: "anchor",
                  label: t("appearance_mobile.entry_menu_anchor"),
                },
              ]}
            />
          </SettingRow>
          <SettingRow
            label={t("appearance_mobile.swipe_action_style")}
            hint={t("appearance_mobile.swipe_action_style_hint")}
          >
            <SegmentedControl
              className="shrink-0 max-sm:h-12 max-sm:p-0.5 max-sm:[&>button]:h-11 max-sm:[&>button]:px-4"
              value={mobileSwipeActionStyle ?? "flat"}
              onValueChange={(value) =>
                setUISetting(
                  "mobileSwipeActionStyle",
                  value as "flat" | "circle",
                )
              }
              options={[
                {
                  value: "flat",
                  label: t("appearance_mobile.swipe_action_flat"),
                },
                {
                  value: "circle",
                  label: t("appearance_mobile.swipe_action_circle"),
                },
              ]}
            />
          </SettingRow>
          <SettingRow
            label={t("appearance_mobile.swipe_mode")}
            hint={t("appearance_mobile.swipe_mode_hint")}
          >
            <SegmentedControl
              className="shrink-0 max-sm:h-12 max-sm:p-0.5 max-sm:[&>button]:h-11 max-sm:[&>button]:px-4"
              value={
                mobileEntrySwipeMode === "vertical" ? "vertical" : "horizontal"
              }
              onValueChange={(value) =>
                setUISetting(
                  "mobileEntrySwipeMode",
                  value === "vertical" ? "vertical" : "horizontal",
                )
              }
              options={[
                {
                  value: "horizontal",
                  label: t("appearance_mobile.swipe_mode_horizontal"),
                },
                {
                  value: "vertical",
                  label: t("appearance_mobile.swipe_mode_vertical"),
                },
              ]}
            />
          </SettingRow>
          </div>
        )}
      </section>

        </>
      )}

      {subTab === "views" && (
        <>
      {/* 视图切换：样式（经典/面板）与滑动方式在同一张卡；滑动方式仅经典样式渲染，面板时整行隐藏，切回经典沿用上次选择 */}
      <SectionCard
        icon={<LayoutGrid className="size-4" strokeWidth={1.75} />}
        title={t("appearance_view.view_switcher_title")}
        description={t("appearance_view.view_switcher_description")}
      >
        <div className="divide-y divide-border/50">
          <SettingRow
            label={t("appearance_reading.view_switcher_style")}
            hint={t("appearance_reading.view_switcher_style_hint")}
          >
            <SegmentedControl
              className="shrink-0 max-sm:h-12 max-sm:p-0.5 max-sm:[&>button]:h-11 max-sm:[&>button]:px-3"
              value={viewSwitcherStyle === "panel" ? "panel" : "classic"}
              onValueChange={(value) =>
                setUISetting("viewSwitcherStyle", value as ViewSwitcherStyle)
              }
              options={[
                {
                  value: "classic",
                  label: t("appearance_reading.view_switcher_style_classic"),
                },
                {
                  value: "panel",
                  label: t("appearance_reading.view_switcher_style_panel"),
                },
              ]}
            />
          </SettingRow>
          {viewSwitcherStyle !== "panel" && (
            <SettingRow
              label={t("appearance_reading.view_switcher_overflow")}
              hint={t("appearance_reading.view_switcher_overflow_hint")}
            >
              <SegmentedControl
                className="shrink-0"
                value={
                  viewSwitcherOverflow === "scroll"
                    ? "scroll"
                    : viewSwitcherOverflow === "squeeze"
                      ? "squeeze"
                      : "wrap"
                }
                onValueChange={(value) =>
                  setUISetting(
                    "viewSwitcherOverflow",
                    value as ViewSwitcherOverflow,
                  )
                }
                options={[
                  {
                    value: "scroll",
                    label: t(
                      "appearance_reading.view_switcher_overflow_scroll",
                    ),
                  },
                  {
                    value: "squeeze",
                    label: t(
                      "appearance_reading.view_switcher_overflow_squeeze",
                    ),
                  },
                  {
                    value: "wrap",
                    label: t("appearance_reading.view_switcher_overflow_wrap"),
                  },
                ]}
              />
            </SettingRow>
          )}
        </div>
      </SectionCard>

      {/* 已读按钮（全局）：原「按视图设置」顶部的全局块，收进独立一张卡 */}
      <SectionCard
        icon={<Globe className="size-4" strokeWidth={1.75} />}
        title={t("appearance_view.mark_read_section")}
      >
        <div className="divide-y divide-border/50">
          <SettingRow
            label={t("appearance_view.mark_read_action_row")}
            hint={t("appearance_view.mark_read_action_hint")}
            hintMode="inline"
          >
            <SegmentedControl
              className="shrink-0"
              value={markReadAction ?? "all"}
              onValueChange={(value) =>
                setUISetting("markReadAction", value as "all" | "above")
              }
              options={[
                { value: "all", label: t("entry.mark_all_read") },
                { value: "above", label: t("entry.mark_visible_above_read") },
              ]}
            />
          </SettingRow>
        </div>
      </SectionCard>

      {/* 按视图设置（第二批：6 视图分段条 + 单面板 + 「更多细节」折叠） */}
      <SectionCard
        icon={<SlidersHorizontal className="size-4" strokeWidth={1.75} />}
        title={t("appearance_view.title")}
        description={t("appearance_view.description")}
      >
        <div className="space-y-2.5">
          <div data-testid="appearance-view-tabs">
            <SegmentedControl
              fullWidth
              value={activeView}
              onValueChange={(value) => {
                setActiveView(value as AppearanceViewType);
                // 切换视图时收起「更多细节」，避免切回来时意外保持展开
                setDetailsOpenView(null);
              }}
              className="[&>button]:px-0.5 [&>button]:text-[11px] sm:[&>button]:px-2 sm:[&>button]:text-sm"
              options={APPEARANCE_VIEW_TAB_ORDER.map((view) => ({
                value: view,
                label: t(`appearance_view.view_tab_${view}`),
              }))}
            />
          </div>
          <div
            className="rounded-xl border border-border/60 bg-background/40 p-2"
            data-testid={`appearance-view-panel-${activeView}`}
            data-active-view={activeView}
          >
            <div className="flex items-center gap-2 px-1 pb-0.5 pt-1 text-xs font-semibold text-foreground">
              <span className="text-primary/80">
                {contentTypeMeta[activeView].icon}
              </span>
              {contentTypeMeta[activeView].label}
            </div>
            <div className="divide-y divide-border/50">
              {activeView === "notification" && (
                <>
                  <SettingRow
                    label={t("appearance_view.notification_layout")}
                    hint={t("appearance_view.notification_layout_hint")}
                  >
                    <SegmentedControl
                      className="shrink-0"
                      value={notificationLayout ?? "timeline"}
                      onValueChange={(value) =>
                        setUISetting(
                          "notificationLayout",
                          value as "timeline" | "cards",
                        )
                      }
                      options={[
                        {
                          value: "timeline",
                          label: t("appearance_view.notification_layout_timeline"),
                        },
                        {
                          value: "cards",
                          label: t("appearance_view.notification_layout_cards"),
                        },
                      ]}
                    />
                  </SettingRow>
                  <SettingRow
                    label={t("appearance_view.timeline_single_side")}
                    hint={t("appearance_view.timeline_single_side_hint")}
                  >
                    <SegmentedControl
                      className="shrink-0"
                      value={
                        timelineSingleSideByView?.[activeView] === false ? "off" : "on"
                      }
                      onValueChange={(value) =>
                        setTimelineSingleSideForView(activeView, value === "on")
                      }
                      options={[
                        { value: "off", label: t("appearance_view.off") },
                        { value: "on", label: t("appearance_view.on") },
                      ]}
                    />
                  </SettingRow>
                  {/* 已拍板保留的「正文显示位置」（notificationBodyOnHover）放在常驻行，不埋进「更多细节」 */}
                  <SettingRow
                    label={t("appearance_view.notification_body")}
                    hint={t("appearance_view.notification_body_hint")}
                  >
                    <SegmentedControl
                      className="shrink-0"
                      value={notificationBodyOnHover ? "hover" : "inline"}
                      onValueChange={(value) =>
                        setUISetting(
                          "notificationBodyOnHover",
                          value === "hover",
                        )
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
                  </SettingRow>
                </>
              )}

              {activeView === "article" && (
                <>
                  <SettingRow
                    label={t("appearance_view.article_layout")}
                    hint={
                      articleLayout === "rows" && !expVisibility.articleRows
                        ? t("appearance_view.experimental_disabled_hint")
                        : undefined
                    }
                  >
                    <SegmentedControl
                      className="shrink-0"
                      value={articleLayout}
                      onValueChange={(value) =>
                        setArticleLayout(value as ArticleLayout)
                      }
                      options={[
                        {
                          value: "list",
                          label: t("appearance_view.article_layout_list"),
                        },
                        {
                          value: "inoreader",
                          label: t("appearance_view.article_layout_inoreader"),
                        },
                        // 实验布局批：缩略图列表入口仅在实验开关打开时出现；关闭即隐藏，不因当前正选中而泄漏
                        ...(expVisibility.articleRows
                          ? [
                              {
                                value: "rows",
                                label: t("appearance_view.article_layout_rows"),
                              },
                            ]
                          : []),
                      ]}
                    />
                  </SettingRow>
                  <SettingRow label={t("appearance_view.fetch_readable")}>
                    <SegmentedControl
                      className="shrink-0"
                      value={fetchReadableByView[activeView] ? "on" : "off"}
                      onValueChange={(value) =>
                        setFetchReadableForView(activeView, value === "on")
                      }
                      options={[
                        { value: "off", label: t("appearance_view.off") },
                        { value: "on", label: t("appearance_view.on") },
                      ]}
                    />
                  </SettingRow>
                </>
              )}

              {activeView === "picture" && (
                <>
                  <SettingRow
                    label={t("appearance_view.picture_layout")}
                    hint={
                      resolvedPictureLayout === "hover" &&
                      !expVisibility.pictureHover
                        ? t("appearance_view.experimental_disabled_hint")
                        : undefined
                    }
                  >
                    <SegmentedControl
                      className="shrink-0"
                      value={resolvedPictureLayout}
                      onValueChange={(value) =>
                        setPictureLayout(value as "grid" | "hover")
                      }
                      options={[
                        {
                          value: "grid",
                          label: t("appearance_view.picture_layout_grid"),
                        },
                        // 实验布局批：hover 入口仅在实验开关打开时出现；关闭即隐藏，不因当前正选中而泄漏
                        ...(expVisibility.pictureHover
                          ? [
                              {
                                value: "hover",
                                label: t("appearance_view.picture_layout_hover"),
                              },
                            ]
                          : []),
                      ]}
                    />
                  </SettingRow>
                  {/* 图片视图 · 多图叠加：只作用于网格档（按原图比例的瀑布流） */}
                  {resolvedPictureLayout === "grid" && (
                    <SettingRow
                      label={t("appearance_view.picture_multi_stack")}
                      hint={t("appearance_view.picture_multi_stack_hint")}
                    >
                      <SegmentedControl
                        className="shrink-0"
                        value={pictureMultiStack ? "on" : "off"}
                        onValueChange={(value) =>
                          setUISetting("pictureMultiStack", value === "on")
                        }
                        options={[
                          { value: "off", label: t("appearance_view.off") },
                          { value: "on", label: t("appearance_view.on") },
                        ]}
                      />
                    </SettingRow>
                  )}
                </>
              )}

              {activeView === "social" && (
                <SettingRow label={t("appearance_view.expand_long")}>
                  <SegmentedControl
                    className="shrink-0"
                    value={expandLongByView?.[activeView] ? "on" : "off"}
                    onValueChange={(value) =>
                      setExpandLongForView(activeView, value === "on")
                    }
                    options={[
                      { value: "off", label: t("appearance_view.off") },
                      { value: "on", label: t("appearance_view.on") },
                    ]}
                  />
                </SettingRow>
              )}

              {activeView === "video" && (
                <SettingRow
                  label={t("appearance_view.video_layout")}
                  hint={t("appearance_view.video_layout_hint")}
                >
                  <SegmentedControl
                    className="shrink-0"
                    value={videoLayout}
                    onValueChange={(value) =>
                      setUISetting("videoLayout", normalizeVideoLayout(value))
                    }
                    options={VIDEO_LAYOUT_OPTIONS.map((layout) => ({
                      value: layout,
                      label: t(`appearance_view.video_layout_${layout}`),
                    }))}
                  />
                </SettingRow>
              )}

              {(activeView === "recommended" || activeView === "allview") && (
                <SettingRow
                  label={t("appearance_view.recommend_media_layout")}
                  hint={t("appearance_view.recommend_media_layout_hint")}
                >
                  <SegmentedControl
                    className="shrink-0"
                    value={recommendMediaInlineHeader ? "right" : "default"}
                    onValueChange={(value) =>
                      setUISetting(
                        "recommendMediaInlineHeader",
                        value === "right",
                      )
                    }
                    options={[
                      {
                        value: "default",
                        label: t(
                          "appearance_view.recommend_media_layout_default",
                        ),
                      },
                      {
                        value: "right",
                        label: t(
                          "appearance_view.recommend_media_layout_right",
                        ),
                      },
                    ]}
                  />
                </SettingRow>
              )}

              {/* 推荐 / 全部视图：布局唯一档「混合布局」 */}
              {(activeView === "recommended" || activeView === "allview") && (
                <SettingRow label={t("appearance_view.layout")}>
                  <SegmentedControl
                    className="shrink-0"
                    value="mixed"
                    onValueChange={() => {}}
                    options={[
                      {
                        value: "mixed",
                        label: t("appearance_view.layout_mixed"),
                      },
                    ]}
                  />
                </SettingRow>
              )}

              {/* 收藏视图：布局两档「列表布局 / 混合布局」（无已读判定） */}
              {activeView === "favorites" && (
                <SettingRow label={t("appearance_view.layout")}>
                  <SegmentedControl
                    className="shrink-0"
                    value={favoritesLayout}
                    onValueChange={(value) =>
                      setUISetting("favoritesLayout", value as "list" | "mixed")
                    }
                    options={[
                      {
                        value: "list",
                        label: t("appearance_view.layout_list"),
                      },
                      {
                        value: "mixed",
                        label: t("appearance_view.layout_mixed"),
                      },
                    ]}
                  />
                </SettingRow>
              )}

              {/* 按视图「已读判定」：除收藏（无已读状态）外所有视图常驻，放各视图常驻行最后 */}
              {activeView !== "favorites" && (
                <SettingRow
                  label={t("appearance_view.read_decision")}
                  hint={
                    activeView === "video" || activeView === "podcast"
                      ? t("appearance_view.read_decision_hint_media")
                      : activeView === "recommended" || activeView === "allview"
                        ? t("appearance_view.read_decision_hint_recommended")
                        : t("appearance_view.read_decision_hint")
                  }
                  controlClassName="min-w-0 max-w-full"
                >
                  <SegmentedControl
                    className="max-w-full shrink-0 max-sm:h-auto max-sm:flex-wrap max-sm:justify-end max-sm:rounded-2xl max-sm:[&>button]:h-7"
                    value={readDecisionFor(activeView)}
                    onValueChange={(value) =>
                      setReadDecision(activeView, value as ReadDecision)
                    }
                    options={READ_DECISION_OPTIONS[activeView].map(
                      (decision) => ({
                        value: decision,
                        label: t(`appearance_view.read_decision_${decision}`),
                      }),
                    )}
                  />
                </SettingRow>
              )}

              {/* 「更多细节」折叠：只收当前布局下真实出现的细分项 */}
              {viewDetailsCount > 0 && (
                <div>
                  <button
                    type="button"
                    aria-expanded={detailsOpen}
                    aria-controls={`appearance-view-details-${activeView}`}
                    data-testid={`appearance-view-details-toggle-${activeView}`}
                    onClick={() =>
                      setDetailsOpenView(detailsOpen ? null : activeView)
                    }
                    className="flex min-h-12 w-full items-center justify-between gap-3 px-1 py-2.5 text-left transition-colors hover:bg-secondary/20 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-inset focus-visible:ring-ring"
                  >
                    <span className="flex items-center gap-1.5 text-sm text-foreground">
                      <ChevronRight
                        className={cn(
                          "size-3.5 shrink-0 text-muted-foreground transition-transform duration-150",
                          detailsOpen && "rotate-90",
                        )}
                        aria-hidden="true"
                      />
                      {t("appearance_view.more_details")}
                      <span className="rounded-md bg-secondary/60 px-1.5 py-0.5 text-xs font-normal tabular-nums text-muted-foreground">
                        {t("appearance_view.details_count", {
                          count: viewDetailsCount,
                        })}
                      </span>
                    </span>
                    {detailsSummaryKey && (
                      <span className="hidden min-w-0 truncate text-xs text-muted-foreground sm:block">
                        {t(detailsSummaryKey)}
                      </span>
                    )}
                  </button>
                  {detailsOpen && (
                    <div
                      id={`appearance-view-details-${activeView}`}
                      data-testid={`appearance-view-details-${activeView}`}
                      className="divide-y divide-border/50 border-t border-border/50"
                    >
                      {activeView === "notification" && (
                        <>
                          <SettingRow
                            label={t("appearance_view.timeline_granularity")}
                            hint={t("appearance_view.timeline_granularity_hint")}
                          >
                            <SegmentedControl
                              className="shrink-0"
                              value={timelineGranularityByView?.[activeView] ?? "hour"}
                              onValueChange={(value) =>
                                setTimelineGranularityForView(
                                  activeView,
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
                          </SettingRow>
                          <SettingRow
                            label={t("appearance_view.timeline_time_basis")}
                            hint={t("appearance_view.timeline_time_basis_hint")}
                          >
                            <SegmentedControl
                              className="shrink-0"
                              value={timelineTimeBasisByView?.[activeView] ?? "published"}
                              onValueChange={(value) =>
                                setTimelineTimeBasisForView(
                                  activeView,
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
                          </SettingRow>
                        </>
                      )}

                      {activeView === "article" && (
                        <>
                          {/* 实验布局批：正文推入方向（对所有文章布局生效） */}
                          <SettingRow
                            label={t("appearance_view.article_push_direction")}
                            hint={t("appearance_view.article_push_direction_hint")}
                          >
                            <SegmentedControl
                              className="shrink-0"
                              value={articlePushDirection}
                              onValueChange={(value) =>
                                setArticlePushDirection(
                                  value as "right" | "bottom" | "down" | "none",
                                )
                              }
                              options={[
                                {
                                  value: "right",
                                  label: t("appearance_view.article_push_direction_right"),
                                },
                                {
                                  value: "bottom",
                                  label: t("appearance_view.article_push_direction_bottom"),
                                },
                                {
                                  value: "down",
                                  label: t("appearance_view.article_push_direction_down"),
                                },
                                {
                                  value: "none",
                                  label: t("appearance_view.article_push_direction_none"),
                                },
                              ]}
                            />
                          </SettingRow>
                          {/* 「向下」是合列滚动，覆盖条目栏开关无意义，隐藏 */}
                          {articlePushDirection !== "down" && (
                            <SettingRow
                              label={t("appearance_view.article_cover_list")}
                              hint={t("appearance_view.article_cover_list_hint")}
                            >
                              <SegmentedControl
                                className="shrink-0"
                                value={articleCoverList ? "on" : "off"}
                                onValueChange={(value) =>
                                  setArticleCoverList(value === "on")
                                }
                                options={[
                                  {
                                    value: "off",
                                    label: t("appearance_view.article_cover_off"),
                                  },
                                  {
                                    value: "on",
                                    label: t("appearance_view.article_cover_on"),
                                  },
                                ]}
                              />
                            </SettingRow>
                          )}
                          {/* 「列表图片」与「摘要行数」只作用于「传统三栏」卡片档 */}
                          {articleLayout === "list" && (
                            <>
                              <SettingRow label={t("appearance_reading.card_image")}>
                                <SegmentedControl
                                  className="shrink-0"
                                  value={cardImageSize}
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
                              </SettingRow>
                              <SettingRow label={t("appearance_reading.preview_lines")}>
                                <SegmentedControl
                                  className="shrink-0"
                                  value={String(cardPreviewLines)}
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
                              </SettingRow>
                            </>
                          )}
                          {/* 以下四项只作用于「Inoreader列表」 */}
                          {articleLayout === "inoreader" && (
                            <>
                              <SettingRow label={t("appearance_view.article_list_row_height")}>
                                <SegmentedControl
                                  className="shrink-0"
                                  value={articleListRowHeight}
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
                              </SettingRow>
                              <SettingRow
                                label={t("appearance_view.article_pane_frame")}
                                hint={t("appearance_view.article_pane_frame_hint")}
                              >
                                <SegmentedControl
                                  className="shrink-0"
                                  value={articlePaneFrame}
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
                              </SettingRow>
                              <SettingRow
                                label={t("appearance_view.article_mobile_full_title")}
                              >
                                <SegmentedControl
                                  className="shrink-0"
                                  value={articleMobileFullTitle ? "on" : "off"}
                                  onValueChange={(value) =>
                                    setArticleMobileFullTitle(value === "on")
                                  }
                                  options={[
                                    {
                                      value: "off",
                                      label: t("appearance_view.article_mobile_full_title_off"),
                                    },
                                    {
                                      value: "on",
                                      label: t("appearance_view.article_mobile_full_title_on"),
                                    },
                                  ]}
                                />
                              </SettingRow>
                              <SettingRow
                                label={t("appearance_view.article_quick_actions")}
                                hint={t("appearance_view.article_quick_actions_hint")}
                              >
                                <SegmentedControl
                                  className="shrink-0"
                                  value={articleQuickActionMode}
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
                              </SettingRow>
                            </>
                          )}
                        </>
                      )}

                      {activeView === "picture" && (
                        <>
                          {/* 28-7a：悬停大图档的尺寸自定义 */}
                          {resolvedPictureLayout === "hover" && (
                            <>
                              <SettingRow label={t("appearance_view.hover_row_height")}>
                                <SegmentedControl
                                  className="shrink-0"
                                  value={hoverRowHeight}
                                  onValueChange={(value) =>
                                    setHoverRowHeight(value as "compact" | "comfortable")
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
                              </SettingRow>
                              <SettingRow label={t("appearance_view.hover_image_size")}>
                                <SegmentedControl
                                  className="shrink-0"
                                  value={hoverImageSize}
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
                              </SettingRow>
                            </>
                          )}
                          {/* 29-4：悬停大图档「一篇文章多图」的切换触发方式（三个独立开关） */}
                          {pictureLayout === "hover" && (
                            <>
                              <div className="px-1 pt-2 text-xs text-muted-foreground">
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
                                <SettingRow
                                  key={item.key}
                                  label={t(item.label)}
                                  hint={t(item.hint)}
                                >
                                  <SegmentedControl
                                    className="shrink-0"
                                    value={hoverMultiImage[item.key] ? "on" : "off"}
                                    onValueChange={(value) =>
                                      setUISetting("hoverMultiImage", {
                                        ...hoverMultiImage,
                                        [item.key]: value === "on",
                                      } as HoverMultiImageConfig)
                                    }
                                    options={[
                                      { value: "on", label: t("appearance_view.on") },
                                      { value: "off", label: t("appearance_view.off") },
                                    ]}
                                  />
                                </SettingRow>
                              ))}
                            </>
                          )}
                        </>
                      )}

                      {activeView === "video" && videoLayout !== "list" && (
                        <SettingRow
                          label={t("appearance_view.video_columns")}
                          hint={t("appearance_view.video_columns_hint")}
                        >
                          <SegmentedControl
                            className="shrink-0"
                            value={String(videoColumns)}
                            onValueChange={(value) =>
                              setUISetting(
                                "videoColumns",
                                normalizeVideoColumns(value),
                              )
                            }
                            options={VIDEO_COLUMNS_OPTIONS.map((columns) => ({
                              value: String(columns),
                              label: t(`appearance_view.video_columns_${columns}`),
                            }))}
                          />
                        </SettingRow>
                      )}
                    </div>
                  )}
                </div>
              )}
            </div>
          </div>
        </div>
      </SectionCard>

      {/* 分类视图：不弹层，直接平铺在分类视图卡片下面，拖拽排序 / 隐藏 / 重新添加 */}
      <SectionCard
        icon={<ArrowUpDown className="size-4" strokeWidth={1.75} />}
        title={t("settings.appearance_categories")}
        description={t("settings.appearance_categories_description")}
      >
        <div className="space-y-3 py-2" data-testid="appearance-category-panel">
          {/* 可拖拽排序的 chips：单行横滑（不换行），避免 framer-motion `axis="x"`
              跨行只按 x 比对导致的重排错位；chips `shrink-0` 不被压缩。 */}
          <div className="relative">
            <div
              ref={categoryListRef}
              data-testid="appearance-category-list"
              className="flex gap-2 overflow-x-auto overscroll-x-contain px-1 py-1 [scrollbar-width:none] [&::-webkit-scrollbar]:hidden"
            >
              <Reorder.Group
                axis="x"
                values={orderedTypes}
                onReorder={handleReorder}
                className="flex gap-2"
                aria-label={t("settings.appearance_categories")}
              >
                {orderedTypes.map((type) => {
                  const meta = contentTypeMeta[type];
                  const isOnlyOne = orderedTypes.length <= 1;
                  return (
                    <Reorder.Item
                      key={type}
                      value={type}
                      data-type={type}
                      drag="x"
                      dragElastic={0}
                      dragTransition={{ bounceStiffness: 600, bounceDamping: 50 }}
                      transition={{ duration: 0.15 }}
                      className={cn(
                        "flex shrink-0 cursor-grab items-center gap-2 rounded-[var(--radius)] border border-border/70 bg-card px-2.5 py-1.5",
                        "hover:border-border hover:bg-secondary/40",
                        "active:cursor-grabbing active:shadow-nf-sm active:z-10",
                      )}
                      aria-roledescription={t("settings.appearance_drag")}
                    >
                      {/* Icon */}
                      <span className="text-muted-foreground">{meta.icon}</span>
                      {/* Label */}
                      <span className="text-sm font-medium">{meta.label}</span>
                      {/* Hide button */}
                      {!isOnlyOne && (
                        <button
                          type="button"
                          onClick={(e) => {
                            e.stopPropagation();
                            handleRemoveType(type);
                          }}
                          className={cn(
                            "ml-0.5 flex size-5 items-center justify-center rounded-[var(--radius)]",
                            "text-muted-foreground/50 transition-colors",
                            "hover:bg-destructive/10 hover:text-destructive",
                          )}
                          title={t("settings.appearance_hide")}
                        >
                          <EyeOffIcon className="size-3.5" />
                        </button>
                      )}
                    </Reorder.Item>
                  );
                })}
              </Reorder.Group>
            </div>
            {categoryScroll.left ? (
              <span
                aria-hidden="true"
                data-testid="appearance-category-arrow-left"
                className="pointer-events-none absolute left-0.5 top-1/2 -translate-y-1/2 text-muted-foreground/70"
              >
                <ChevronLeft className="size-3.5" />
              </span>
            ) : null}
            {categoryScroll.right ? (
              <span
                aria-hidden="true"
                data-testid="appearance-category-arrow-right"
                className="pointer-events-none absolute right-0.5 top-1/2 -translate-y-1/2 text-muted-foreground/70"
              >
                <ChevronRight className="size-3.5" />
              </span>
            ) : null}
          </div>

          {/* Hidden types */}
          {disabledContentTypes.length > 0 && (
            <div className="border-t border-border/50 pt-3">
              <div className="mb-2 px-1 text-xs text-muted-foreground">
                {t("settings.appearance_hidden")}
              </div>
              <div
                data-testid="appearance-category-hidden"
                className="flex flex-wrap gap-2 px-1"
              >
                {disabledContentTypes.map((type) => {
                  const meta = contentTypeMeta[type];
                  return (
                    <button
                      key={type}
                      type="button"
                      data-type={type}
                      onClick={() => handleAddType(type)}
                      className={cn(
                        "flex items-center gap-2 rounded-[var(--radius)] border border-dashed border-border/60 px-2.5 py-1.5",
                        "text-muted-foreground transition-colors",
                        "hover:border-primary/50 hover:bg-primary/5 hover:text-foreground",
                      )}
                    >
                      <span>{meta.icon}</span>
                      <span className="text-sm font-medium">{meta.label}</span>
                    </button>
                  );
                })}
              </div>
            </div>
          )}

          {orderedTypes.length <= 1 && (
            <div className="px-1 text-xs text-muted-foreground">
              {t("settings.appearance_keep_one")}
            </div>
          )}
        </div>
      </SectionCard>

        </>
      )}
      </SettingsSubTabsLayout>

      <AlertDialog>
        <AlertDialog.Backdrop
          isOpen={pendingDeleteId !== null}
          onOpenChange={(open) => {
            if (!open) setPendingDeleteId(null);
          }}
        >
          <AlertDialog.Container>
            <AlertDialog.Dialog>
              <AlertDialog.Header>
                <AlertDialog.Icon status="danger" />
                <AlertDialog.Heading>{t("theme.import.delete_title")}</AlertDialog.Heading>
              </AlertDialog.Header>
              <AlertDialog.Body>{t("theme.import.delete_confirm")}</AlertDialog.Body>
              <AlertDialog.Footer>
                <Button variant="ghost" onPress={() => setPendingDeleteId(null)}>
                  {t("theme.import.cancel")}
                </Button>
                <Button
                  variant="danger"
                  onPress={() => {
                    if (pendingDeleteId) handleDeleteImportedTheme(pendingDeleteId);
                    setPendingDeleteId(null);
                  }}
                >
                  {t("theme.import.delete")}
                </Button>
              </AlertDialog.Footer>
              <AlertDialog.CloseTrigger />
            </AlertDialog.Dialog>
          </AlertDialog.Container>
        </AlertDialog.Backdrop>
      </AlertDialog>
    </>
  );
}
