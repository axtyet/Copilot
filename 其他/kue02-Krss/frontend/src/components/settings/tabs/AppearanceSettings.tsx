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
  setLightTheme,
  setDarkTheme,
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
  type RadiusPreset,
  UI_SCALE_MIN,
  UI_SCALE_MAX,
  UI_SCALE_PRESETS,
  normalizeUiScale,
} from "@/hooks/useUISettings";
import { useReadDecisionSetting } from "@/hooks/useReadDecisionSetting";
import { READ_DECISION_OPTIONS, type ReadDecision } from "@/lib/read-decision";
import { AccentColorPicker } from "@/components/settings/tabs/AccentColorPicker";
import { UnreadBadgeCustomizer } from "@/components/settings/tabs/UnreadBadgeCustomizer";
import { EntryToolbarSettings } from "@/components/settings/tabs/EntryToolbarSettings";
import { FontManagerDialog } from "@/components/settings/FontManagerDialog";
import { FontPairSelector } from "@/components/settings/FontPairSelector";
import { ReadingAppearancePreviewCard } from "@/components/settings/ReadingAppearancePreviewCard";
import { InfoHint, isLongHint } from "@/components/settings/settings-primitives";
import type {
  TimelineCollapse,
  TimelineGranularity,
  TimelineTimeBasis,
} from "@/lib/timeline-model";
import { importThemeMarketplace, searchThemeMarketplace } from "@/api";
import { convertVscodeTheme, parseVscodeThemeJson, vscodeThemeSlug } from "@/themes/vscode-theme";
import {
  listImportedThemes,
  removeImportedTheme,
  upsertImportedTheme,
} from "@/themes/imported-themes";
import { showToast } from "@/stores/toast-store";
import type { ThemeMarketplaceItem } from "@/types/theme-marketplace";
import { cn } from "@/lib/utils";
import {
  AlertDialog,
  Button,
  Chip,
  Input,
  Label,
  NumberField,
  Skeleton,
  Spinner,
} from "@heroui/react";
import { Dialog, DialogContent, DialogTitle } from "@/components/ui/dialog";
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
  ArrowRight,
  ArrowUpDown,
  Check,
  ChevronLeft,
  ChevronRight,
  Globe,
  LayoutGrid,
  Palette,
  PanelTop,
  Search,
  Shapes,
  Smartphone,
  Store,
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
import type { ContentType } from "@/types/api";
import type { AppearanceViewType } from "@/types/settings";
import { recommendedMeta } from "@/lib/content-type-meta";
import { useAppearanceViewOrder } from "./useAppearanceViewOrder";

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

/** 安装量可读化：1234 → 1.2K，1200000 → 1.2M。 */
function formatInstallsCount(value: number): string {
  if (!Number.isFinite(value) || value <= 0) return "0";
  if (value >= 1_000_000) {
    const n = value / 1_000_000;
    return `${value % 1_000_000 === 0 ? n.toFixed(0) : n.toFixed(1)}M`;
  }
  if (value >= 1_000) {
    const n = value / 1_000;
    return `${value % 1_000 === 0 ? n.toFixed(0) : n.toFixed(1)}K`;
  }
  return String(Math.round(value));
}

/**
 * 从 VS Code Marketplace 搜索并导入主题配色。
 * 只处理 colors → HeroUI token；hasInclude 的继承主题跳过。
 */
function VSCodeThemeImportModal({
  isOpen,
  onClose,
  onImported,
}: {
  isOpen: boolean;
  onClose: () => void;
  onImported: () => void;
}) {
  const { t } = useTranslation();
  const [query, setQuery] = useState("");
  const [results, setResults] = useState<ThemeMarketplaceItem[]>([]);
  const [searched, setSearched] = useState(false);
  const [searching, setSearching] = useState(false);
  const [importingId, setImportingId] = useState<string | null>(null);
  const [importedIds, setImportedIds] = useState<Set<string>>(new Set());
  // 搜索失败留在弹窗内提示，不再只弹 toast（toast 会被误当成「弹窗跳一下没了」，
  // 且移动端键盘收起时会遮住提示）。
  const [searchError, setSearchError] = useState<string | null>(null);

  const runSearch = useCallback(async () => {
    setSearching(true);
    setSearchError(null);
    try {
      const items = await searchThemeMarketplace(query.trim());
      setResults(items);
      setSearched(true);
    } catch (error) {
      setSearchError(error instanceof Error ? error.message : String(error));
    } finally {
      setSearching(false);
    }
  }, [query]);

  const handleImport = useCallback(
    async (item: ThemeMarketplaceItem) => {
      setImportingId(item.extensionId);
      try {
        const result = await importThemeMarketplace(item.extensionId);
        let success = 0;
        let skipped = 0;
        let failed = 0;
        let firstLightId: string | null = null;
        let firstDarkId: string | null = null;
        for (const theme of result.themes) {
          if (theme.hasInclude) {
            skipped += 1;
            continue;
          }
          try {
            const raw = parseVscodeThemeJson(theme.contents);
            const converted = convertVscodeTheme(raw);
            const rawName = typeof raw.name === "string" ? raw.name : "";
            const name = theme.label.trim() || rawName.trim() || item.displayName;
            // id 纳入扩展标识：不同扩展可能有同名主题（如多个 "One Dark Pro"），
            // 只用 name 生成会在 upsert 时静默覆盖、丢掉配色。
            const id = vscodeThemeSlug(`${item.extensionId}-${name}`);
            upsertImportedTheme({
              id,
              name,
              mode: converted.mode,
              source: item.extensionId,
              tokens: converted.tokens,
              importedAt: Date.now(),
            });
            // 同一 mode 只自动选「第一个」变体（通常是最主推那套），
            // 避免多个变体按循环顺序把选中项改成最后一个。
            if (converted.mode === "light") {
              if (!firstLightId) firstLightId = id;
            } else if (!firstDarkId) {
              firstDarkId = id;
            }
            success += 1;
          } catch {
            failed += 1;
          }
        }
        if (firstLightId) setLightTheme(firstLightId);
        if (firstDarkId) setDarkTheme(firstDarkId);
        if (success > 0) {
          setImportedIds((prev) => new Set(prev).add(item.extensionId));
          showToast(t("theme.import.success", { n: success }));
        }
        if (skipped > 0) showToast(t("theme.import.skipped_include", { n: skipped }));
        if (failed > 0) showToast(t("theme.import.failed", { n: failed }));
        if (success === 0 && skipped === 0 && failed === 0) {
          showToast(t("theme.import.empty"));
        }
        onImported();
      } catch (error) {
        showToast(error instanceof Error ? error.message : String(error));
      } finally {
        setImportingId(null);
      }
    },
    [onImported, t],
  );

  return (
    // 用项目自带的 Dialog（Radix），不用 HeroUI Modal：HeroUI Modal 会 portal 到
    // document.body，落在外层设置弹窗 react-remove-scroll 的 shard 之外，滚动事件被
    // preventDefault 吃掉，移动端搜索结果就滑不动（见 ui/sheet.tsx、settings/ProxyOverrideManager.tsx 的同款结论）。
    <Dialog
      open={isOpen}
      onOpenChange={(open) => {
        if (!open) onClose();
      }}
    >
      <DialogContent
        className="flex max-h-[85vh] w-[640px] max-w-[92vw] flex-col gap-0 overflow-hidden p-0 max-sm:top-auto max-sm:bottom-0 max-sm:left-0 max-sm:max-h-[85dvh] max-sm:w-full max-sm:max-w-none max-sm:translate-x-0 max-sm:translate-y-0 max-sm:rounded-b-none"
        // iOS Safari 上点搜索按钮会先收起键盘，焦点落回 body 时 Radix 可能把这次
        // 焦点变化判成「点到外面」直接把弹窗关掉（现象就是「一点搜索，跳一下，然后没了」）。
        // 这里只允许右上角 X / 下方「关闭」关窗，点内容以外的误触不再关闭。
        onInteractOutside={(event) => event.preventDefault()}
        onFocusOutside={(event) => event.preventDefault()}
        onOpenAutoFocus={(event) => {
          // 触屏设备上别自动聚焦搜索框：iOS Safari 会立刻弹键盘、把定位在
          // 视口中央的弹窗顶出去（就是「跳一下」），收键盘时又跳一次。
          // 桌面保留自动聚焦，打开即可输入。
          if (typeof window !== "undefined" && window.matchMedia("(hover: none)").matches) {
            event.preventDefault();
          }
        }}
      >
        <div className="flex shrink-0 items-start gap-3 border-b border-border/50 px-5 py-4">
          <span className="flex size-10 shrink-0 items-center justify-center rounded-xl bg-primary/10 text-primary">
            <Store className="size-5" strokeWidth={1.75} />
          </span>
          <div className="min-w-0 flex-1">
            <DialogTitle className="text-base font-semibold">
              {t("theme.import.title")}
            </DialogTitle>
            <p className="mt-1 text-xs leading-relaxed text-muted-foreground">
              {t("theme.import.desc")}
            </p>
          </div>
        </div>
        <div className="shrink-0 px-5 pb-3 pt-4">
          <div className="flex items-center gap-2">
                <Input
                  aria-label={t("theme.import.search_placeholder")}
                  placeholder={t("theme.import.search_placeholder")}
                  value={query}
                  onChange={(event) => setQuery(event.target.value)}
                  onKeyDown={(event) => {
                    if (event.key === "Enter") {
                      event.preventDefault();
                      void runSearch();
                    }
                  }}
                  enterKeyHint="search"
                  inputMode="search"
                  className="flex-1"
                />
                <Button
                  variant="primary"
                  isDisabled={searching}
                  onPress={() => void runSearch()}
                  className="shrink-0"
                >
                  {searching ? <Spinner size="sm" /> : <Search className="size-4" />}
                  {t("theme.import.search")}
                </Button>
              </div>
        </div>
        <div
          className="min-h-0 flex-1 space-y-2 overflow-y-auto px-5 py-3"
          data-slot="theme-marketplace-results"
        >
                {searchError && (
                  <div
                    role="alert"
                    className="rounded-xl border border-danger/40 bg-danger/10 px-3 py-2 text-xs leading-relaxed text-danger"
                  >
                    {t("theme.import.search_failed", { message: searchError })}
                  </div>
                )}
                {searching && results.length === 0 && (
                  <div className="space-y-2">
                    {[0, 1, 2].map((index) => (
                      <div
                        key={index}
                        className="flex items-center gap-3 rounded-xl border border-border/60 p-3"
                      >
                        <Skeleton className="size-9 rounded-lg" />
                        <div className="flex-1 space-y-1.5">
                          <Skeleton className="h-3.5 w-1/3 rounded" />
                          <Skeleton className="h-3 w-2/3 rounded" />
                        </div>
                        <Skeleton className="h-8 w-16 rounded-lg" />
                      </div>
                    ))}
                  </div>
                )}

                {!searching && !searched && results.length === 0 && (
                  <div className="flex flex-col items-center justify-center gap-2 rounded-xl border border-dashed border-border/70 py-10 text-center">
                    <Search className="size-6 text-muted-foreground/60" />
                    <p className="text-xs text-muted-foreground">
                      {t("theme.import.search_placeholder")}
                    </p>
                  </div>
                )}

                {results.map((item) => {
                  const imported = importedIds.has(item.extensionId);
                  const importing = importingId === item.extensionId;
                  return (
                    <div
                      key={item.extensionId}
                      className="flex items-start gap-3 rounded-xl border border-border/60 bg-card/40 p-3 transition-colors hover:border-primary/40"
                    >
                      <span
                        aria-hidden
                        className="flex size-9 shrink-0 items-center justify-center rounded-lg bg-primary/10 text-sm font-semibold uppercase text-primary"
                      >
                        {(item.publisher || item.displayName || "?").slice(0, 1)}
                      </span>
                      <div className="min-w-0 flex-1">
                        <div className="flex flex-wrap items-center gap-1.5">
                          <span className="truncate text-sm font-medium text-foreground">
                            {item.displayName}
                          </span>
                          {item.installs > 0 && (
                            <Chip size="sm">
                              {t("theme.import.installs", {
                                n: formatInstallsCount(item.installs),
                              })}
                            </Chip>
                          )}
                        </div>
                        <div className="truncate text-xs text-muted-foreground">
                          {item.publisher}
                        </div>
                        {item.description && (
                          <div className="mt-1 line-clamp-2 text-xs leading-relaxed text-muted-foreground">
                            {item.description}
                          </div>
                        )}
                      </div>
                      <Button
                        size="sm"
                        variant="secondary"
                        isDisabled={importingId !== null}
                        onPress={() => void handleImport(item)}
                        className="shrink-0"
                      >
                        {importing ? (
                          <>
                            <Spinner size="sm" />
                            {t("theme.import.importing")}
                          </>
                        ) : imported ? (
                          <>
                            <Check className="size-4" />
                            {t("theme.import.imported")}
                          </>
                        ) : (
                          t("theme.import.import")
                        )}
                      </Button>
                    </div>
                  );
                })}

                {searched && results.length === 0 && !searching && (
                  <div className="flex flex-col items-center gap-2 py-10 text-center">
                    <Store className="size-6 text-muted-foreground/60" />
                    <p className="text-xs text-muted-foreground">
                      {t("theme.import.no_results")}
                    </p>
                  </div>
                )}
        </div>
        <div className="flex shrink-0 items-center justify-between gap-2 border-t border-border/50 px-5 py-3">
          <span className="hidden text-[11px] text-muted-foreground sm:block">
            {t("theme.import.sync_note")}
          </span>
          <Button variant="ghost" onPress={onClose}>
            {t("theme.import.close")}
          </Button>
        </div>
      </DialogContent>
    </Dialog>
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
      )}
      aria-disabled={disabled || undefined}
    >
      <div className="text-sm text-foreground">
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
  const [importModalOpen, setImportModalOpen] = useState(false);
  // 待删除的导入主题 id（null = 未弹出确认框）；用受控 AlertDialog 代替 window.confirm。
  const [pendingDeleteId, setPendingDeleteId] = useState<string | null>(null);
  // 导入/删除主题后自增，触发下面 options 重新读取 localStorage。
  const [importedThemesVersion, setImportedThemesVersion] = useState(0);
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
      setImportedThemesVersion((version) => version + 1);
    },
    [darkTheme, lightTheme, setDarkTheme, setLightTheme],
  );
  const cardImageSize = useUISettingKey("cardImageSize");
  const cardPreviewLines = useUISettingKey("cardPreviewLines");
  const [fontManagerOpen, setFontManagerOpen] = useState(false);
  const fetchReadableByView = useUISettingKey("fetchReadableByView");
  // 进视口预载恒开（设置项已移除，仅保留预载并发数可调）
  const entryPrefetchConcurrency =
    useUISettingKey("entryPrefetchConcurrency") ?? 3;
  const expandLongByView = useUISettingKey("expandLongByView");
  const reduceMotion = useUISettingKey("reduceMotion");
  const mobileSidebarShowViews = useUISettingKey("mobileSidebarShowViews");
  const mobileEntryMenuPlacement = useUISettingKey("mobileEntryMenuPlacement");
  const mobileSwipeActionStyle = useUISettingKey("mobileSwipeActionStyle");
  const showLineNumbers = useUISettingKey("showLineNumbers");
  const uiScale = useUISettingKey("uiScale");
  const uiFontFamily = (useUISettingKey("uiFontFamily") as string) ?? "";
  const uiFontFamilyCjk = useUISettingKey("uiFontFamilyCjk") as
    | string
    | undefined;
  const quoteStyle = useUISettingKey("quoteStyle");
  const componentRadius = useUISettingKey("componentRadius");
  const fieldRadius = useUISettingKey("fieldRadius");
  const iconRadius = useUISettingKey("iconRadius");
  const unreadStyle = useUISettingKey("unreadStyle");
  const sidebarFeedAppearance = useUISettingKey("sidebarFeedAppearance");
  const viewSwitcherStyle = useUISettingKey("viewSwitcherStyle");
  const viewSwitcherOverflow = useUISettingKey("viewSwitcherOverflow");
  // 第三栏（正文栏）白色卡片底：默认开 = 现状；关掉透明、透出页面底色
  const contentPanelBackground = useUISettingKey("contentPanelBackground");
  // 头部「已读」按钮左键执行哪个动作：all=全部标记已读（默认）/ above=可视区域以上标为已读
  const markReadAction = useUISettingKey("markReadAction");
  // 按视图「已读判定」：每个视图单独选择，通用开关与「跟随通用」已移除
  const { getDecision: readDecisionFor, setDecision: setReadDecision } =
    useReadDecisionSetting();
  // 第十五批：通知视图时间线的两个按视图设置（粒度 / 折叠行数）+ 窄栏合一栏
  const timelineGranularityByView = useUISettingKey("timelineGranularityByView");
  const timelineCollapseByView = useUISettingKey("timelineCollapseByView");
  // 26-2：通知视图时间线的时间基准（发布时间 / 抓取时间）
  const timelineTimeBasisByView = useUISettingKey("timelineTimeBasisByView");
  const timelineSingleSideByView = useUISettingKey("timelineSingleSideByView");
  const notificationLayout = useUISettingKey("notificationLayout");
  const {
    setFetchReadableForView,
    setEntryPrefetchConcurrency,
    setExpandLongForView,
    setReduceMotion,
    setShowLineNumbers,
    setUiScale,
    setQuoteStyle,
    setComponentRadius,
    setFieldRadius,
    setIconRadius,
    setUnreadStyle,
    setSidebarFeedAppearance,
    setTimelineGranularityForView,
    setTimelineCollapseForView,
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
    experimentalPictureWall: useUISettingKey("experimentalPictureWall"),
    experimentalArticleHover: useUISettingKey("experimentalArticleHover"),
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
  const categoryListRef = useRef<HTMLDivElement | null>(null);
  const [categoryScroll, setCategoryScroll] = useState({
    left: false,
    right: false,
  });
  useEffect(() => {
    const el = categoryListRef.current;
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
  }, [orderedTypes.length]);


  const RecommendedIcon = recommendedMeta.icon;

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
    }),
    [t, RecommendedIcon],
  );

  /**
   * 18 批：圆角档位 —— **三个旋钮共用同一套刻度**，值照 HeroUI 官方刻度
   * （`--radius`: .5rem ⇒ 直角 0 / XS 2 / SM 4 / 默认 8 / LG 10 / XL 12 / 全圆）。
   * 只有「默认档」的文案各自不同：组件圆角默认 = 出厂 8px；表单圆角默认 = 跟随组件（×1.5）；
   * 订阅图标默认 = 跟随组件（各处既有的 3/4px，12-18 用户要求与组件分开设）。
   */
  const radiusScale = [
    { value: "none", label: t("appearance_shape.radius_none") },
    { value: "xs", label: t("appearance_shape.radius_xs") },
    { value: "sm", label: t("appearance_shape.radius_sm") },
    { value: "lg", label: t("appearance_shape.radius_lg") },
    { value: "xl", label: t("appearance_shape.radius_xl") },
    { value: "full", label: t("appearance_shape.radius_full") },
  ];
  const componentRadiusOptions = [
    { value: "default", label: t("appearance_shape.radius_default_component") },
    ...radiusScale,
  ];
  const fieldRadiusOptions = [
    { value: "default", label: t("appearance_shape.radius_default_field") },
    ...radiusScale,
  ];
  const iconRadiusOptions = [
    { value: "default", label: t("appearance_shape.radius_default_icon") },
    ...radiusScale,
  ];

  return (
    <div className="space-y-5">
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
            <Button
              variant="outline"
              onPress={() => setImportModalOpen(true)}
              className="h-auto w-full justify-start gap-3 rounded-xl border-dashed border-border/70 px-3 py-2.5 text-left"
            >
              <span className="flex size-9 shrink-0 items-center justify-center rounded-lg bg-primary/10 text-primary">
                <Store className="size-5" strokeWidth={1.75} />
              </span>
              <span className="flex min-w-0 flex-1 flex-col">
                <span className="text-sm font-medium text-foreground">
                  {t("theme.import.button")}
                </span>
                <span className="truncate text-xs text-muted-foreground">
                  {t("theme.import.button_hint")}
                </span>
              </span>
              <ArrowRight className="size-4 shrink-0 text-muted-foreground" />
            </Button>
          </div>
        </div>
        <div className="mt-3 border-t border-border/60 pt-3">
          <SettingRow label={t("theme.accent_color")}>
            <AccentColorPicker />
          </SettingRow>
        </div>
      </SectionCard>
      <VSCodeThemeImportModal
        isOpen={importModalOpen}
        onClose={() => setImportModalOpen(false)}
        onImported={() => setImportedThemesVersion((version) => version + 1)}
      />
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
          >
            <div className="flex w-full min-w-0 flex-col gap-1 sm:w-72">
              <FontPairSelector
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
          <SettingRow
            label={t("appearance_reading.view_switcher_overflow")}
            hint={t("appearance_reading.view_switcher_overflow_hint")}
          >
            <SegmentedControl
              className="shrink-0"
              value={
                viewSwitcherOverflow === "scroll"
                  ? "scroll"
                  : viewSwitcherOverflow === "wrap"
                    ? "wrap"
                    : "squeeze"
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
                  label: t("appearance_reading.view_switcher_overflow_scroll"),
                },
                {
                  value: "squeeze",
                  label: t("appearance_reading.view_switcher_overflow_squeeze"),
                },
                {
                  value: "wrap",
                  label: t("appearance_reading.view_switcher_overflow_wrap"),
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
          <SettingRow label={t("appearance_reading.code_line_numbers")}>
            <SegmentedControl
              className="shrink-0"
              value={showLineNumbers ? "on" : "off"}
              onValueChange={(value) => setShowLineNumbers(value === "on")}
              options={[
                { value: "off", label: t("appearance_view.off") },
                { value: "on", label: t("appearance_view.on") },
              ]}
            />
          </SettingRow>
        </div>

        <GroupLabel>{t("appearance_reading.group_performance")}</GroupLabel>
        <div className="divide-y divide-border/50">
          {/* 进视口预载已常开（设置项已移除），只保留预载并发数可调 */}
          <SettingRow
            label={t("appearance_reading.entry_prefetch_concurrency")}
            hint={t("appearance_reading.entry_prefetch_concurrency_hint")}
          >
            <SegmentedControl
              className="shrink-0"
              value={String(entryPrefetchConcurrency)}
              onValueChange={(value) =>
                setEntryPrefetchConcurrency(Number(value))
              }
              options={[
                { value: "1", label: "1" },
                { value: "2", label: "2" },
                { value: "3", label: "3" },
                { value: "5", label: "5" },
              ]}
            />
          </SettingRow>
          <SettingRow label={t("appearance_reading.reduce_motion")}>
            <SegmentedControl
              className="shrink-0"
              value={reduceMotion ? "on" : "off"}
              onValueChange={(value) => setReduceMotion(value === "on")}
              options={[
                { value: "off", label: t("appearance_view.off") },
                { value: "on", label: t("appearance_view.on") },
              ]}
            />
          </SettingRow>
        </div>

      </SectionCard>

      {/* 移动端样式：手机有独立入口（底栏），这里只决定侧栏是否重复显示、
          以及长按操作面板从底部弹出还是贴着手指弹出。 */}
      <SectionCard
        icon={<Smartphone className="size-4" strokeWidth={1.75} />}
        title={t("appearance_mobile.title")}
        description={t("appearance_mobile.description")}
      >
        <div className="divide-y divide-border/50">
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
        </div>
      </SectionCard>

      {/* 形状 —— 圆角（18 批：组件 / 表单 / 订阅图标 三个旋钮，档位照 HeroUI 官方刻度） */}
      <SectionCard
        icon={<Shapes className="size-4" strokeWidth={1.75} />}
        title={t("appearance_shape.title")}
        description={t("appearance_shape.description")}
      >
        <div className="divide-y divide-border/50">
          <SettingRow label={t("appearance_shape.component_radius")}>
            <Select
              className="w-56 shrink-0"
              ariaLabel={t("appearance_shape.component_radius")}
              value={componentRadius}
              onChange={(value) => setComponentRadius(value as RadiusPreset)}
              options={componentRadiusOptions}
            />
          </SettingRow>
          <SettingRow label={t("appearance_shape.field_radius")}>
            <Select
              className="w-56 shrink-0"
              ariaLabel={t("appearance_shape.field_radius")}
              value={fieldRadius}
              onChange={(value) => setFieldRadius(value as RadiusPreset)}
              options={fieldRadiusOptions}
            />
          </SettingRow>
          <SettingRow label={t("appearance_shape.icon_radius")}>
            <Select
              className="w-56 shrink-0"
              ariaLabel={t("appearance_shape.icon_radius")}
              value={iconRadius}
              onChange={(value) => setIconRadius(value as RadiusPreset)}
              options={iconRadiusOptions}
            />
          </SettingRow>
        </div>

        {/*
          实时预览（照 HeroUI 主题页那套）：三个旋钮写的是 CSS 变量（--radius / --field-radius /
          --ui-icon-radius），所以这里**不需要任何联动代码** —— 旋钮一改，下面这几个现成组件当场跟着变。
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
            {/* 卡片照 HeroUI 自己的规则：`min(32px, var(--radius-3xl))`（card.css 就是这条），
                所以它跟着「组件圆角」走、并且在 XL 那档封顶在 32px */}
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

      {/* 按视图设置 —— 每个视图（文章 / 图片 / 通知 / 社交 / 视频）独立控制 */}
      <SectionCard
        icon={<LayoutGrid className="size-4" strokeWidth={1.75} />}
        title={t("appearance_view.title")}
        description={t("appearance_view.description")}
      >
        <div className="space-y-2.5">
          {/* 全局：头部「已读」按钮左键的动作（右键菜单始终给另一个）。跨视图设置，置顶并淡化底色与下方视图区分。 */}
          <div className="rounded-xl bg-secondary/30 p-2">
            <div className="flex items-center gap-2 px-1 pb-0.5 pt-1 text-xs font-semibold text-foreground">
              <span className="text-primary/80">
                <Globe className="size-3.5" strokeWidth={2} />
              </span>
              {t("appearance_view.global")}
            </div>
            <SettingRow
              label={t("appearance_view.mark_read_action")}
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
          {(
            ["article", "picture", "notification", "social", "video", "podcast"] as ContentType[]
          ).map(
            (view) => (
              <div
                key={view}
                className="space-y-1 overflow-hidden rounded-xl border border-border/60 bg-background/40 p-2"
              >
                <div className="flex items-center gap-2 px-1 pb-0.5 pt-1 text-xs font-semibold text-foreground">
                  <span className="text-primary/80">
                    {contentTypeMeta[view].icon}
                  </span>
                  {t(`content_type.${view}`)}
                </div>
                {(view === "social" || view === "notification") && (
                  <SettingRow label={t("appearance_view.expand_long")}>
                    <SegmentedControl
                      className="shrink-0"
                      value={expandLongByView[view] ? "on" : "off"}
                      onValueChange={(value) =>
                        setExpandLongForView(view, value === "on")
                      }
                      options={[
                        { value: "off", label: t("appearance_view.off") },
                        { value: "on", label: t("appearance_view.on") },
                      ]}
                    />
                  </SettingRow>
                )}
                {/* 第十五批：通知视图 = 时间线（没有「切回列表」这一项 —— 形态只有这一种），
                    能调的只有时间粒度与卡片折叠行数，两项都只影响分组/标注与显示行数，
                    不重新请求数据（分页仍是 limit+1） */}
                {view === "notification" && (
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
                    {/* 29-1（用户 2026-09-25）：正文放哪儿 —— 卡片内（现状）或悬停浮块。
                        骨架（中轴/时间戳/日期分段/单栏交替）两档完全一样，只挪正文。 */}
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
                    <SettingRow
                      label={t("appearance_view.timeline_granularity")}
                      hint={t("appearance_view.timeline_granularity_hint")}
                    >
                      <SegmentedControl
                        className="shrink-0"
                        value={timelineGranularityByView?.[view] ?? "hour"}
                        onValueChange={(value) =>
                          setTimelineGranularityForView(
                            view,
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
                    {/* 26-2：时间基准（发布时间默认 = 现状 / 抓取时间 = 刷新批次），
                        紧挨「时间粒度」—— 只影响分组/排序/标注，不重新请求数据 */}
                    <SettingRow
                      label={t("appearance_view.timeline_time_basis")}
                      hint={t("appearance_view.timeline_time_basis_hint")}
                    >
                      <SegmentedControl
                        className="shrink-0"
                        value={timelineTimeBasisByView?.[view] ?? "published"}
                        onValueChange={(value) =>
                          setTimelineTimeBasisForView(
                            view,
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
                    <SettingRow
                      label={t("appearance_view.timeline_collapse")}
                      hint={t("appearance_view.timeline_collapse_hint")}
                    >
                      <SegmentedControl
                        className="shrink-0"
                        value={timelineCollapseByView?.[view] ?? "2"}
                        onValueChange={(value) =>
                          setTimelineCollapseForView(view, value as TimelineCollapse)
                        }
                        options={[
                          { value: "1", label: t("appearance_view.timeline_lines_1") },
                          { value: "2", label: t("appearance_view.timeline_lines_2") },
                          { value: "3", label: t("appearance_view.timeline_lines_3") },
                          {
                            value: "full",
                            label: t("appearance_view.timeline_lines_full"),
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
                          timelineSingleSideByView?.[view] === false ? "off" : "on"
                        }
                        onValueChange={(value) =>
                          setTimelineSingleSideForView(view, value === "on")
                        }
                        options={[
                          { value: "off", label: t("appearance_view.off") },
                          { value: "on", label: t("appearance_view.on") },
                        ]}
                      />
                    </SettingRow>
                  </>
                )}
                {/* 「缺全文时自动抓取」只对文章类开放：社交链接抓回的是登录墙 */}
                {view === "article" && (
                  <SettingRow label={t("appearance_view.fetch_readable")}>
                    <SegmentedControl
                      className="shrink-0"
                      value={fetchReadableByView[view] ? "on" : "off"}
                      onValueChange={(value) =>
                        setFetchReadableForView(view, value === "on")
                      }
                      options={[
                        { value: "off", label: t("appearance_view.off") },
                        { value: "on", label: t("appearance_view.on") },
                      ]}
                    />
                  </SettingRow>
                )}
                {/* 文章视图：传统三栏（默认）/ 列表（Inoreader 静态行）/ 缩略图列表（实验）/ 悬停正文（实验）；
                    点击用 Nextflux 式推进转场把正文推进第三栏。reader-transition 批新增，实验布局批增 rows，
                    m00883 批把 rows 移入实验、新增常规 inoreader（图片悬停大图去掉悬停）。 */ }
                {view === "article" && (
                  <>
                    <SettingRow
                      label={t("appearance_view.article_layout")}
                      hint={
                        articleLayout === "hover" && !expVisibility.articleHover
                          ? t("appearance_view.experimental_disabled_hint")
                          : articleLayout === "rows" && !expVisibility.articleRows
                            ? t("appearance_view.experimental_disabled_hint")
                            : expVisibility.articleHover &&
                                articleLayout === "hover"
                              ? t("appearance_view.article_layout_hover_hint")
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
                          // 实验布局批：缩略图列表 / 悬停正文入口仅在实验开关打开时出现；关闭即隐藏，不因当前正选中而泄漏
                          ...(expVisibility.articleRows
                            ? [
                                {
                                  value: "rows",
                                  label: t("appearance_view.article_layout_rows"),
                                },
                              ]
                            : []),
                          ...(expVisibility.articleHover
                            ? [
                                {
                                  value: "hover",
                                  label: t("appearance_view.article_layout_hover"),
                                },
                              ]
                            : []),
                        ]}
                      />
                    </SettingRow>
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
                            label: t(
                              "appearance_view.article_push_direction_right",
                            ),
                          },
                          {
                            value: "bottom",
                            label: t(
                              "appearance_view.article_push_direction_bottom",
                            ),
                          },
                          {
                            value: "down",
                            label: t(
                              "appearance_view.article_push_direction_down",
                            ),
                          },
                          {
                            value: "none",
                            label: t(
                              "appearance_view.article_push_direction_none",
                            ),
                          },
                        ]}
                      />
                    </SettingRow>
                    {/* 实验布局批：正文是否覆盖第二栏条目栏（「向下」是合列滚动，这个开关无意义，隐藏） */}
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
                    {/* 「Inoreader列表」的行高：把图片悬停大图那套行高设置搬来作为这个列表布局自己的设置 */}
                    {articleLayout === "inoreader" && (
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
                    )}
                    {/* 「Inoreader列表」正文栏外框：淡边框 / 无边框 / 原样的全宽（用户对比后定稿） */}
                    {articleLayout === "inoreader" && (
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
                    )}
                    {/* 「Inoreader列表」移动端标题策略 */}
                    {articleLayout === "inoreader" && (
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
                    )}
                    {/* 「Inoreader列表」左侧快捷按钮的显示方式 */}
                    {articleLayout === "inoreader" && (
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
                  </>
                )}
                {/* 图片视图档位（28-7 收敛为两档：网格 / 悬停大图；31-1 增第三档「照片墙」）。
                    原先的「瀑布流」与「网格」合并成一档「网格」，一律按原图比例排。 */}
                {view === "picture" && (
                  <SettingRow
                    label={t("appearance_view.picture_layout")}
                    hint={
                      (resolvedPictureLayout === "hover" &&
                        !expVisibility.pictureHover) ||
                      (resolvedPictureLayout === "wall" &&
                        !expVisibility.pictureWall)
                        ? t("appearance_view.experimental_disabled_hint")
                        : undefined
                    }
                  >
                    <SegmentedControl
                      className="shrink-0"
                      value={resolvedPictureLayout}
                      onValueChange={(value) =>
                        setPictureLayout(value as "grid" | "hover" | "wall")
                      }
                      options={[
                        {
                          value: "grid",
                          label: t("appearance_view.picture_layout_grid"),
                        },
                        // 实验布局批：hover/wall 入口仅在实验开关打开时出现；关闭即隐藏，不因当前正选中而泄漏
                        ...(expVisibility.pictureHover
                          ? [
                              {
                                value: "hover",
                                label: t("appearance_view.picture_layout_hover"),
                              },
                            ]
                          : []),
                        ...(expVisibility.pictureWall
                          ? [
                              {
                                value: "wall",
                                label: t("appearance_view.picture_layout_wall"),
                              },
                            ]
                          : []),
                      ]}
                    />
                  </SettingRow>
                )}
                {/* 图片视图 · 多图叠加：只作用于网格档（按原图比例的瀑布流）。
                    开 = 多图条目叠成一摞 + 张数角标，点击进灯箱左右切图；
                    关 = 条目的每张图片单独占一格铺进瀑布流。 */}
                {view === "picture" && resolvedPictureLayout === "grid" && (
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
                {/* 28-7a：悬停大图档的尺寸自定义（用户 2026-09-25 要求这两项可设置，
                    预设来自两棵树：compact/small = 5179 现值，comfortable/large = 5175 那套） */}
                {view === "picture" && resolvedPictureLayout === "hover" && (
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
                {/* 29-4：悬停大图档「一篇文章多图」的切换触发方式（用户 2026-09-25 原话：
                    「3 个都做成可配置项」）—— 三个独立开关，可任意组合。
                    31-2：文章视图的悬停档已改成「悬停正文」（不再走 hover-img），
                    所以这一组只服务图片视图的悬停大图档。 */}
                {view === "picture" && pictureLayout === "hover" && (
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
                {/* 视频视图：布局形态（网格 / 横向列表，每行一个），两种互斥；
                    网格下再选「每行视频数」（自动/2–6，固定列数单卡封顶 360px）。 */}
                {view === "video" && (
                  <>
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
                    {/* 「每行视频数」只在网格布局下生效；横向列表每行一个，列数无意义，直接隐藏 */}
                    {videoLayout !== "list" && (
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
                  </>
                )}
                {/* 2026-12-24：按视图「已读判定」—— 通用「滚动时自动标为已读」与「跟随通用」已移除。
                    各视图独立选择：手动标记已读 / 点开才标已读 / 滚出顶部 / 看到即已读；
                    视频与播客额外提供「播完自动标已读」（二者默认档）。 */}
                <SettingRow
                  label={t("appearance_view.read_decision")}
                  hint={
                    view === "video" || view === "podcast"
                      ? t("appearance_view.read_decision_hint_media")
                      : t("appearance_view.read_decision_hint")
                  }
                  controlClassName="min-w-0 max-w-full"
                >
                  <SegmentedControl
                    className="max-w-full shrink-0 max-sm:h-auto max-sm:flex-wrap max-sm:justify-end max-sm:rounded-2xl max-sm:[&>button]:h-7"
                    value={readDecisionFor(view)}
                    onValueChange={(value) =>
                      setReadDecision(view, value as ReadDecision)
                    }
                    options={READ_DECISION_OPTIONS[view].map((decision) => ({
                      value: decision,
                      label: t(`appearance_view.read_decision_${decision}`),
                    }))}
                  />
                </SettingRow>
              </div>
            ),
          )}
        </div>
      </SectionCard>

      {/* Category View Section */}
      <SectionCard
        icon={<ArrowUpDown className="size-4" strokeWidth={1.75} />}
        title={t("settings.appearance_categories")}
        description={t("settings.appearance_categories_description")}
      >
        <div className="space-y-3">
          {/* 可拖拽排序的 chips：单行横滑（不换行），避免 framer-motion `axis="x"`
              跨行只按 x 比对导致的重排错位；chips `shrink-0` 不被压缩。 */}
          <div className="relative">
            <div
              ref={categoryListRef}
              data-testid="appearance-category-list"
              className="flex gap-2 overflow-x-auto overscroll-x-contain px-3 [scrollbar-width:none] [&::-webkit-scrollbar]:hidden"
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
                      "flex shrink-0 cursor-grab items-center gap-2 rounded-[var(--radius)] border border-border/60 bg-card/60 px-3 py-2 shadow-nf-sm",
                      "hover:border-border hover:bg-card",
                      "active:cursor-grabbing active:shadow-md active:z-10",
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
                          "ml-1 flex size-5 items-center justify-center rounded-[var(--radius)]",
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
            <div>
              <div className="mb-2 text-xs text-muted-foreground">
                {t("settings.appearance_hidden")}
              </div>
              <div
                data-testid="appearance-category-hidden"
                className="flex flex-wrap gap-2"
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
                        "flex items-center gap-2 rounded-[var(--radius)] border border-dashed border-border/50 px-3 py-2",
                        "text-muted-foreground/60 transition-colors",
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
            <div className="text-xs text-muted-foreground">
              {t("settings.appearance_keep_one")}
            </div>
          )}
        </div>
      </SectionCard>

      {/* REQ1: article toolbar customization (show/hide + drag reorder) */}
      <SectionCard
        icon={<PanelTop className="size-4" strokeWidth={1.75} />}
        title={t("appearance_reading.entry_toolbar_title")}
        description={t("appearance_reading.entry_toolbar_description")}
      >
        <div className="px-1 py-2">
          <EntryToolbarSettings />
        </div>
      </SectionCard>
    </div>
  );
}
