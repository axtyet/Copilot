import {
  useEffect,
  useLayoutEffect,
  useRef,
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
  setUISetting,
  useUISettingActions,
  useUISettingKey,
  type ArticleLayout,
  type NotificationLayout,
} from "@/hooks/useUISettings";
import { normalizeVideoLayout } from "@/lib/video-grid-layout";
import { cn } from "@/lib/utils";
import { HeroSwitch } from "@/components/ui/hero-switch";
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
 * 不随 EntryList 重挂而卸载，所以文章视图切布局 / 切推入方向 / 拨覆盖开关时面板保持打开，
 * 位置与宽高都不变。面板内点选即生效、不关闭，便于连续微调；文案复用既有 `appearance_view.*`，
 * 本面板只新增标题 / 分组名少量键（见 locale）。
 *
 * 选项卡片走 Krss 轻量边框风格：无悬浮底色/位移/缩放，只靠边框表达状态
 * （未选细边框 `border-border/70`，选中 `border-primary` + 强调色文字/示意图）。
 *
 * 布局档位的可见性与顺序沿用 `EntryListHeader` 已收到的 `order`（实验开关过滤后的档位），
 * 本组件不再重复判断实验开关；当前档位不在 order 里时不高亮，但其它档仍可点选。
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
  | "push-right"
  | "push-bottom"
  | "push-down"
  | "push-none";

/** 触发按钮图标：lucide 图标与项目自绘图标共用的最小签名 */
type TriggerIcon = LucideIcon | ComponentType<{ className?: string }>;

/** 各视图的档位注册表：标签前缀、示意图、触发按钮图标 */
const VIEW_CONFIG: Record<
  EntryViewOptionsView,
  {
    labelPrefix: string;
    thumbs: Record<string, ThumbKind>;
    triggerIcons: Record<string, TriggerIcon>;
  }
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
};

/** 「正文展现方式」推入方向四档（仅文章视图渲染） */
const PUSH_DIRECTIONS = ["right", "bottom", "down", "none"] as const;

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
  const ink = active ? "text-primary" : "text-foreground/60";
  const lineOpacity = 0.5;
  return (
    <svg
      viewBox="0 0 48 30"
      aria-hidden="true"
      className={cn("shrink-0", ink, className)}
      fill="none"
    >
      {kind === "three-columns" && (
        <>
          <rect x="3" y="5" width="6" height="20" rx="1.5" fill="currentColor" opacity={lineOpacity} />
          <rect x="13" y="6" width="13" height="2.5" rx="1" fill="currentColor" opacity={lineOpacity} />
          <rect x="13" y="11" width="13" height="2.5" rx="1" fill="currentColor" opacity={lineOpacity} />
          <rect x="13" y="16" width="9" height="2.5" rx="1" fill="currentColor" opacity={lineOpacity} />
          <rect x="29" y="6" width="16" height="18" rx="2" fill="currentColor" opacity={0.12} />
          <rect x="31" y="9" width="12" height="2.5" rx="1" fill="currentColor" opacity={lineOpacity} />
          <rect x="31" y="14" width="8" height="2.5" rx="1" fill="currentColor" opacity={lineOpacity} />
        </>
      )}
      {kind === "inoreader-rows" && (
        <>
          {[7, 14, 21].map((y) => (
            <g key={y}>
              <circle cx="6" cy={y + 1} r="1.4" fill="currentColor" opacity={lineOpacity} />
              <rect x="10" y={y} width="18" height="2.5" rx="1" fill="currentColor" opacity={lineOpacity} />
              <rect x="31" y={y} width="11" height="2.5" rx="1" fill="currentColor" opacity={0.3} />
            </g>
          ))}
        </>
      )}
      {kind === "thumbnail-rows" && (
        <>
          {[7, 18].map((y) => (
            <g key={y}>
              <rect x="4" y={y} width="9" height="8" rx="1.5" fill="currentColor" opacity={0.25} />
              <rect x="17" y={y + 1} width="16" height="2.5" rx="1" fill="currentColor" opacity={lineOpacity} />
              <rect x="17" y={y + 5} width="10" height="2" rx="1" fill="currentColor" opacity={0.3} />
            </g>
          ))}
        </>
      )}
      {kind === "timeline" && (
        <>
          <line x1="24" y1="4" x2="24" y2="26" stroke="currentColor" strokeWidth="1.5" opacity={lineOpacity} />
          <rect x="6" y="6" width="13" height="7" rx="1.5" fill="currentColor" opacity={0.18} />
          <rect x="29" y="16" width="13" height="7" rx="1.5" fill="currentColor" opacity={0.18} />
          <circle cx="24" cy="9.5" r="1.6" fill="currentColor" />
          <circle cx="24" cy="19.5" r="1.6" fill="currentColor" />
        </>
      )}
      {kind === "cards" && (
        <>
          <rect x="9" y="8" width="22" height="14" rx="2" fill="currentColor" opacity={0.14} />
          <rect x="15" y="5" width="22" height="14" rx="2" fill="currentColor" opacity={0.25} />
        </>
      )}
      {kind === "picture-grid" && (
        <>
          {[5, 26].map((x) =>
            [5, 17].map((y) => (
              <rect
                key={`${x}-${y}`}
                x={x}
                y={y}
                width="16"
                height="9"
                rx="1.5"
                fill="currentColor"
                opacity={0.22}
              />
            )),
          )}
        </>
      )}
      {kind === "picture-hover" && (
        <>
          {[5, 26].map((x) =>
            [5, 17].map((y) => (
              <rect
                key={`${x}-${y}`}
                x={x}
                y={y}
                width="12"
                height="8"
                rx="1.5"
                fill="currentColor"
                opacity={0.18}
              />
            )),
          )}
          <rect x="15" y="6" width="20" height="16" rx="2" fill="currentColor" opacity={0.3} />
        </>
      )}
      {kind === "video-grid" && (
        <>
          {[5, 26].map((x) =>
            [5, 17].map((y) => (
              <g key={`${x}-${y}`}>
                <rect x={x} y={y} width="16" height="9" rx="1.5" fill="currentColor" opacity={0.18} />
                <path d={`M${x + 6.5} ${y + 2.6} L${x + 10.5} ${y + 4.5} L${x + 6.5} ${y + 6.4} Z`} fill="currentColor" opacity={lineOpacity} />
              </g>
            )),
          )}
        </>
      )}
      {kind === "video-list" && (
        <>
          {[6, 18].map((y) => (
            <g key={y}>
              <rect x="4" y={y} width="12" height="8" rx="1.5" fill="currentColor" opacity={0.2} />
              <path d={`M9  ${y + 2.4} L12.5 ${y + 4} L9 ${y + 5.6} Z`} fill="currentColor" opacity={lineOpacity} />
              <rect x="20" y={y + 1} width="16" height="2.5" rx="1" fill="currentColor" opacity={lineOpacity} />
              <rect x="20" y={y + 5} width="10" height="2" rx="1" fill="currentColor" opacity={0.3} />
            </g>
          ))}
        </>
      )}
      {kind === "push-right" && (
        <>
          <rect x="3" y="6" width="12" height="18" rx="1.5" fill="currentColor" opacity={lineOpacity} />
          <rect x="26" y="6" width="16" height="18" rx="2" fill="currentColor" opacity={0.14} />
          <path d="M21 15 L26 15 M23.5 12.5 L26 15 L23.5 17.5" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" strokeLinejoin="round" />
        </>
      )}
      {kind === "push-bottom" && (
        <>
          <rect x="6" y="4" width="16" height="10" rx="1.5" fill="currentColor" opacity={lineOpacity} />
          <rect x="26" y="14" width="16" height="10" rx="2" fill="currentColor" opacity={0.14} />
          <path d="M34 12 L34 17 M31.5 14.5 L34 17 L36.5 14.5" stroke="currentColor" strokeWidth="1.5" strokeLinecap="round" strokeLinejoin="round" />
        </>
      )}
      {kind === "push-down" && (
        <>
          {/* 向下 = 条目栏与正文合成一列：列表行下面直接接正文块 */}
          <rect x="8" y="4" width="32" height="2.5" rx="1" fill="currentColor" opacity={lineOpacity} />
          <rect x="8" y="9" width="26" height="2.5" rx="1" fill="currentColor" opacity={lineOpacity} />
          <rect x="6" y="14" width="36" height="12" rx="2" fill="currentColor" opacity={0.16} />
          <rect x="10" y="17.5" width="22" height="2" rx="1" fill="currentColor" opacity={lineOpacity} />
          <rect x="10" y="21.5" width="15" height="2" rx="1" fill="currentColor" opacity={0.3} />
        </>
      )}
      {kind === "push-none" && (
        <>
          {/* 无 = 两栏并排瞬时切换，无推入/覆盖关系 */}
          <rect x="5" y="6" width="16" height="18" rx="1.5" fill="currentColor" opacity={lineOpacity} />
          <rect x="27" y="6" width="16" height="18" rx="2" fill="currentColor" opacity={0.14} />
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
      className="flex min-w-0 flex-col items-center gap-1 rounded-lg outline-none focus-visible:ring-2 focus-visible:ring-ring"
    >
      <span
        className={cn(
          "flex w-full items-center justify-center rounded-lg border",
          boxClassName,
          active ? "border-primary" : "border-border/70",
        )}
      >
        {children}
      </span>
      <span
        className={cn(
          "max-w-full text-center text-[10.5px] leading-[14px] break-words",
          active ? "font-semibold text-primary" : "text-muted-foreground",
        )}
      >
        {label}
      </span>
    </button>
  );
}

interface EntryViewOptionsProps {
  /** 当前条目栏所属视图；决定档位集合与生效 setter */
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
  const TriggerIcon = config.triggerIcons[current] ?? LayoutList;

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

/** 浮层内容：读取当前设置、固定坐标渲染，点选只写设置不关面板 */
function EntryViewOptionsPanelContent({
  view,
  order,
  anchor,
}: EntryViewOptionsPanelContentProps) {
  const { t } = useTranslation();
  const actions = useUISettingActions();
  const panelRef = useRef<HTMLDivElement>(null);
  const closePanel = useEntryViewOptionsStore((state) => state.closePanel);

  const articleLayout = useUISettingKey("articleLayout");
  const notificationLayout = useUISettingKey("notificationLayout");
  const pictureLayout = useUISettingKey("pictureLayout");
  const videoLayout = useUISettingKey("videoLayout");
  const pushDirection = useUISettingKey("articlePushDirection");
  const coverList = useUISettingKey("articleCoverList");

  const current =
    view === "article"
      ? (articleLayout ?? "list")
      : view === "notification"
        ? (notificationLayout ?? "timeline")
        : view === "picture"
          ? (pictureLayout ?? "grid")
          : normalizeVideoLayout(videoLayout ?? "grid");

  const config = VIEW_CONFIG[view];
  const options = order.length > 0 ? order : Object.keys(config.thumbs);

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
    switch (view) {
      case "article":
        actions.setArticleLayout(value as ArticleLayout);
        break;
      case "notification":
        setUISetting("notificationLayout", value as NotificationLayout);
        break;
      case "picture":
        actions.setPictureLayout(value as PictureLayout);
        break;
      case "video":
        setUISetting("videoLayout", normalizeVideoLayout(value));
        break;
    }
  };

  const pickPushDirection = (direction: (typeof PUSH_DIRECTIONS)[number]) => {
    actions.setArticlePushDirection(direction);
  };

  const handleCoverChange = (selected: boolean) => {
    actions.setArticleCoverList(selected);
  };

  // 「向下」= 条目栏与正文合为一列，覆盖开关无意义：与设置页同口径不可操作，
  // 但保留整行占位（invisible）保证切换方向时面板高度不变、不跳动。
  const coverRowHidden = pushDirection === "down";

  return (
    <div
      ref={panelRef}
      role="dialog"
      aria-label={t("entry.view_options")}
      data-testid="entry-view-options-panel"
      data-view={view}
      tabIndex={-1}
      style={{
        left: anchor.left,
        top: anchor.top,
        width: ENTRY_VIEW_OPTIONS_PANEL_WIDTH,
      }}
      className="fixed z-50 max-h-[min(80dvh,640px)] max-w-[calc(100vw-16px)] overflow-y-auto overscroll-contain rounded-2xl border border-border/60 bg-popover p-1 text-foreground shadow-nf-md outline-none"
    >
      <div className="px-1 pb-0.5 pt-1 text-[13px] font-semibold leading-4">
        {t("entry.view_options")}
      </div>

      {/* 布局：当前视图的布局档位 */}
      <section>
        <div className="px-1 pb-1 pt-0.5 text-[11px] font-medium leading-4 text-muted-foreground">
          {t("entry.view_options_layout")}
        </div>
        <div
          role="group"
          aria-label={t("entry.view_options_layout")}
          className={cn(
            "grid gap-1 px-1 pb-1",
            options.length >= 3 ? "grid-cols-3" : "grid-cols-2",
          )}
        >
          {options.map((value) => {
            const active = value === current;
            const label = t(`${config.labelPrefix}_${value}`);
            return (
              <ViewOptionCard
                key={value}
                testId={`view-option-${value}`}
                label={label}
                active={active}
                boxClassName="h-10"
                onClick={() => pickLayout(value)}
              >
                <LayoutThumb
                  kind={config.thumbs[value] ?? "three-columns"}
                  active={active}
                  className="h-6 w-9"
                />
              </ViewOptionCard>
            );
          })}
        </div>
      </section>

      {/* 正文展现方式：仅文章视图 —— 推入方向 + 正文覆盖条目栏 */}
      {view === "article" && (
        <section className="border-t border-border/50">
          <div className="px-1 pb-1 pt-1.5 text-[11px] font-medium leading-4 text-muted-foreground">
            {t("entry.view_options_article_display")}
          </div>
          <div
            role="group"
            aria-label={t("entry.view_options_article_display")}
            className="grid grid-cols-4 gap-1 px-1 pb-0.5"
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
                  boxClassName="h-9"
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
                    className="h-5 w-8"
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
              "flex items-center justify-between gap-2 px-1 py-1",
              coverRowHidden && "invisible",
            )}
          >
            <span className="text-[11px] leading-4 text-foreground">
              {t("appearance_view.article_cover_list")}
            </span>
            <HeroSwitch
              isSelected={coverList}
              onChange={handleCoverChange}
              aria-label={t("appearance_view.article_cover_list")}
              className="min-h-6"
            />
          </div>
        </section>
      )}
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
      view={view}
      order={order}
      anchor={anchor}
    />,
    document.body,
  );
}