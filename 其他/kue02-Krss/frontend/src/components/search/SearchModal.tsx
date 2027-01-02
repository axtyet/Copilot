import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { Radar, TriangleAlert, X } from "lucide-react";
import { useTranslation } from "react-i18next";
import { cn } from "@/lib/utils";
import { searchEntries, type SearchEntriesOptions } from "@/api";
import { HighlightText } from "@/lib/highlight";
import { useFeeds } from "@/hooks/useFeeds";
import { EntryCardBlur } from "@/components/entry-card/EntryCardBlur";
import { useFolders } from "@/hooks/useFolders";
import { useCategoryActions } from "@/hooks/useCategoryState";
import { useMarkAsRead } from "@/hooks/useEntries";
import { useSelection } from "@/hooks/useSelection";
import { Dialog, DialogContent, DialogTitle } from "@/components/ui/dialog";
import { SearchIcon } from "@/components/ui/icons";
import { formatRelativeTime } from "@/lib/date-utils";
import { FeedAvatar } from "@/components/ui/feed-avatar";
import { SelectableEntryRow } from "@/components/entry-list/SelectableEntryRow";
import {
  EntryFeedbackButtons,
  entryFeedbackHoverClass,
} from "@/components/entry-list/EntryFeedbackButtons";
import { useIsMobile } from "@/hooks/useIsMobile";
import {
  ENTRY_SELECTION_LIMIT,
  useFilterEntrySelectionStore,
} from "@/stores/filter-entry-selection-store";
import { showToast } from "@/stores/toast-store";
import { isEmbeddingUsable, useEmbeddingStatus } from "@/hooks/useEmbeddingStatus";
import { useSimilarViewStore } from "@/stores/similar-view-store";
import type { Entry } from "@/types/api";

interface SearchModalProps {
  open: boolean;
  onOpenChange: (open: boolean) => void;
}

type SearchTab = "articles" | "feeds";
/** 文章搜索模式：关键词（子串匹配）/ 语义（向量检索，不可用时后端自动回退并标 degraded） */
type SearchMode = "keyword" | "semantic";
/** 文章结果的范围过滤：全部 / 未读 / 星标 / 当前订阅（仅在选中订阅时出现） */
type SearchScope = "all" | "unread" | "starred" | "feed";

const SEARCH_DEBOUNCE_MS = 300;
const PAGE_SIZE = 30;

/**
 * 搜索弹窗（对齐 NextFlux 的 SearchModal）：
 * 700×500 的玻璃面板、顶部搜索框、结果列表（↑↓ 切换 / Enter 打开 / Esc 关闭）、
 * 底部「文章 / 订阅」两档 + 键位提示。
 *
 * 文章走后端 /entries/search（标题/正文/作者/链接子串匹配，中文也能搜词中），
 * 命中片段分页加载（每页 30），顶部可按 全部/未读/星标/当前订阅 切范围；
 * 订阅在本地过滤（NextFlux 也是本地过滤名称与地址）。
 */
export function SearchModal({ open, onOpenChange }: SearchModalProps) {
  const { t } = useTranslation();
  const isMobile = useIsMobile();
  const { selectEntry, selectFeed, selection } = useSelection();
  /** 页面内选条目模式：搜索/翻页照常，点结果 = 勾选条目、不关弹窗（跨视图累积） */
  const entrySelectionActive = useFilterEntrySelectionStore((state) => state.active);
  const toggleEntry = useFilterEntrySelectionStore((state) => state.toggleEntry);
  const { data: feeds } = useFeeds();
  const { data: folders } = useFolders();
  const { mutate: markAsRead } = useMarkAsRead();
  const resetSimilarView = useSimilarViewStore((state) => state.reset);
  const embeddingStatus = useEmbeddingStatus({ enabled: open });
  const semanticUsable = isEmbeddingUsable(embeddingStatus.data);
  /** 语义索引是否已配置但还没就绪（给禁用提示区分「未配置」和「索引为空/需重建」） */
  const semanticConfigured = Boolean(embeddingStatus.data?.configured);
  /** 状态接口本身失败（网络 / 后端不可用）时不能误报成「未配置」 */
  const semanticStatusFailed =
    embeddingStatus.isError && !embeddingStatus.data;
  const semanticUnavailableText = semanticStatusFailed
    ? t("search.semantic_status_failed")
    : semanticConfigured
      ? t("search.semantic_not_ready")
      : t("search.semantic_unconfigured");
  const semanticUnavailableHint = semanticStatusFailed
    ? t("search.semantic_status_failed")
    : semanticConfigured
      ? t("search.semantic_not_ready")
      : t("search.semantic_unconfigured_hint");

  /**
   * 条目结果只带 feedId，而用户搜到一条要能一眼看出「这是哪个订阅的」。
   * 订阅卡片已经有本地列表（NextFlux 也是本地过滤名称/地址），顺手建个查表。
   */
  const feedById = useMemo(() => {
    const map = new Map<
      string,
      { title: string; iconPath?: string; folderId?: string }
    >();
    for (const feed of feeds ?? []) {
      map.set(feed.id, {
        title: feed.title,
        iconPath: feed.iconPath,
        folderId: feed.folderId,
      });
    }
    return map;
  }, [feeds]);

  /** folderId → 分类名：点订阅时要把它所在的分类展开，否则侧栏那条是折叠的、看不到选中态 */
  const folderNameById = useMemo(() => {
    const map = new Map<string, string>();
    for (const folder of folders ?? []) {
      map.set(folder.id, folder.name);
    }
    return map;
  }, [folders]);

  const { expandAll } = useCategoryActions();

  const [tab, setTab] = useState<SearchTab>("articles");
  const [scope, setScope] = useState<SearchScope>("all");
  const [mode, setMode] = useState<SearchMode>("keyword");
  /** 最近一次语义请求被降级回关键词的原因（null = 未降级 / 非语义请求） */
  const [degradedReason, setDegradedReason] = useState<string | null>(null);
  /** 最近一次响应实际生效的模式（用于底部提示「按相关度排序」） */
  const [resultMode, setResultMode] = useState<SearchMode>("keyword");
  const [keyword, setKeyword] = useState("");
  const [entries, setEntries] = useState<Entry[]>([]);
  const [searching, setSearching] = useState(false);
  const [loadingMore, setLoadingMore] = useState(false);
  const [hasMore, setHasMore] = useState(false);
  const [total, setTotal] = useState<number | undefined>(undefined);
  const [selectedIndex, setSelectedIndex] = useState(-1);
  const [isComposing, setIsComposing] = useState(false);
  const inputRef = useRef<HTMLInputElement>(null);
  /** 搜索代次：关键词/范围变化即自增，用来丢弃旧请求（首屏与「加载更多」都认这个代次） */
  const searchGenRef = useRef(0);

  const trimmed = keyword.trim();

  /** 只有当前选中「某个订阅」时，才提供「当前订阅」这一档 */
  const feedScopeId = selection.type === "feed" ? selection.feedId : undefined;

  // 选中态从订阅切走后，把范围落回「全部」，避免下次又莫名回到订阅范围
  useEffect(() => {
    if (scope === "feed" && !feedScopeId) setScope("all");
  }, [scope, feedScopeId]);

  const effectiveScope: SearchScope =
    scope === "feed" && !feedScopeId ? "all" : scope;

  // 关闭时清空，避免下次打开还挂着上次的结果 / 范围
  useEffect(() => {
    if (open) return;
    setKeyword("");
    setEntries([]);
    setSelectedIndex(-1);
    setTab("articles");
    setScope("all");
    setMode("keyword");
    setDegradedReason(null);
    setResultMode("keyword");
    setHasMore(false);
    setTotal(undefined);
    setLoadingMore(false);
  }, [open]);

  /** 依据当前范围拼搜索参数；offset 由调用方给（首屏 0 / 加载更多 = 已有条数） */
  const buildOptions = useCallback(
    (offset: number): SearchEntriesOptions => {
      const options: SearchEntriesOptions = { limit: PAGE_SIZE, offset };
      if (effectiveScope === "unread") options.unreadOnly = true;
      else if (effectiveScope === "starred") options.starredOnly = true;
      else if (effectiveScope === "feed" && feedScopeId) options.feedId = feedScopeId;
      if (mode === "semantic") options.mode = "semantic";
      return options;
    },
    [effectiveScope, feedScopeId, mode],
  );

  // 文章搜索（防抖；中文输入法组词期间不发请求）
  // keyword / 范围变化时：作废旧请求、清空列表、从第一页重来。
  useEffect(() => {
    searchGenRef.current += 1;
    const gen = searchGenRef.current;

    if (!open) return;
    if (tab !== "articles") {
      setSearching(false);
      return;
    }
    if (!trimmed) {
      setEntries([]);
      setSearching(false);
      setHasMore(false);
      setTotal(undefined);
      setSelectedIndex(-1);
      return;
    }
    if (isComposing) return;

    setEntries([]);
    setSelectedIndex(-1);
    setHasMore(false);
    setTotal(undefined);
    setDegradedReason(null);
    setSearching(true);

    const timer = window.setTimeout(() => {
      void searchEntries(trimmed, buildOptions(0))
        .then((res) => {
          if (searchGenRef.current !== gen) return;
          setEntries(res.entries);
          setHasMore(res.hasMore);
          setTotal(res.total);
          setResultMode(res.mode === "semantic" ? "semantic" : "keyword");
          setDegradedReason(
            res.degraded
              ? res.degradedReason || t("search.semantic_degraded_unknown")
              : null,
          );
          setSelectedIndex(res.entries.length > 0 ? 0 : -1);
        })
        .catch(() => {
          if (searchGenRef.current !== gen) return;
          setEntries([]);
          setHasMore(false);
          setTotal(undefined);
          setDegradedReason(null);
        })
        .finally(() => {
          if (searchGenRef.current !== gen) return;
          setSearching(false);
        });
    }, SEARCH_DEBOUNCE_MS);

    return () => {
      window.clearTimeout(timer);
    };
  }, [open, tab, trimmed, isComposing, buildOptions, t]);

  /** 加载更多：offset = 已有条数，追加到当前列表 */
  const handleLoadMore = useCallback(async () => {
    if (searching || loadingMore || !hasMore) return;
    const gen = searchGenRef.current;
    setLoadingMore(true);
    try {
      const res = await searchEntries(trimmed, buildOptions(entries.length));
      if (searchGenRef.current !== gen) return;
      setEntries((prev) => [...prev, ...res.entries]);
      setHasMore(res.hasMore);
      setTotal(res.total);
      setResultMode(res.mode === "semantic" ? "semantic" : "keyword");
      setDegradedReason(
        res.degraded
          ? res.degradedReason || t("search.semantic_degraded_unknown")
          : null,
      );
    } catch {
      // 加载更多失败：保留已加载结果，用户可再点一次重试
    } finally {
      setLoadingMore(false);
    }
  }, [searching, loadingMore, hasMore, trimmed, entries.length, buildOptions, t]);

  // 订阅：本地按名称/地址过滤（与 NextFlux 一致）
  const feedResults = useMemo(() => {
    if (tab !== "feeds") return [];
    const list = (feeds ?? []).filter((feed) => !!feed.id);
    if (!trimmed) return list;
    const needle = trimmed.toLowerCase();
    return list.filter((feed) =>
      [feed.title, feed.url]
        .filter(Boolean)
        .some((value) => String(value).toLowerCase().includes(needle)),
    );
  }, [tab, feeds, trimmed]);

  const resultCount = tab === "articles" ? entries.length : feedResults.length;

  const scopeOptions: [SearchScope, string][] = [
    ["all", t("search.scope_all")],
    ["unread", t("search.scope_unread")],
    ["starred", t("search.scope_starred")],
    ...(feedScopeId
      ? ([["feed", t("search.scope_feed")]] as [SearchScope, string][])
      : []),
  ];

  const handleSelect = useCallback(
    (index: number) => {
      if (tab === "articles") {
        const entry = entries[index];
        if (!entry) return;
        if (entrySelectionActive) {
          const result = toggleEntry(entry);
          if (result === "limit") {
            showToast(
              t("automation.preview_selection_max_reached", {
                max: ENTRY_SELECTION_LIMIT,
              }),
            );
          }
          return;
        }
        onOpenChange(false);
        resetSimilarView();
        if (!entry.read) markAsRead({ id: entry.id, read: true });
        selectEntry(entry.id);
        return;
      }

      const feed = feedResults[index];
      if (!feed) return;
      onOpenChange(false);
      resetSimilarView();
      // 侧栏选中态是从路由派生的，但订阅可能躺在**折叠的分类**里 —— 那样第一栏看不到选中，
      // 所以先把它的分类展开（用户 2026-09-17 要求「点订阅时第一栏也自动选中到这个订阅」）。
      const folderName = feed.folderId ? folderNameById.get(feed.folderId) : undefined;
      if (folderName) expandAll([folderName]);
      // 用 selectFeed 而不是裸 navigate：前者会把当前的 ?unread= 带上，
      // 裸 navigate("/feed/<id>") 会丢掉它。
      // 24-3：?type= 带目标订阅实际的内容类型 —— 跟当前类型走的话，
      // 目标订阅不在该类型下就是一片空列表。
      selectFeed(feed.id, undefined, feed.type);
    },
    [
        tab,
        entries,
        feedResults,
        markAsRead,
        selectEntry,
        selectFeed,
        folderNameById,
        expandAll,
        onOpenChange,
        resetSimilarView,
        entrySelectionActive,
        toggleEntry,
        t,
      ],
  );

  const handleInputKeyDown = (event: React.KeyboardEvent<HTMLInputElement>) => {
    if (event.nativeEvent.isComposing) return;

    if (event.key === "ArrowDown") {
      event.preventDefault();
      setSelectedIndex((prev) => (prev < resultCount - 1 ? prev + 1 : prev));
      return;
    }
    if (event.key === "ArrowUp") {
      event.preventDefault();
      setSelectedIndex((prev) => (prev > 0 ? prev - 1 : prev));
      return;
    }
    if (event.key === "Enter") {
      event.preventDefault();
      handleSelect(selectedIndex);
    }
  };

  const showEmpty = !searching && resultCount === 0;

  return (
    <Dialog open={open} onOpenChange={onOpenChange}>
      <DialogContent
        aria-describedby={undefined}
        className={cn(
          "flex flex-col gap-0 overflow-hidden p-0",
          isMobile
            ? "h-[100dvh] max-h-[100dvh] w-screen max-w-none rounded-none border-0 bg-background shadow-none"
            : "h-[500px] max-h-[80vh] w-[700px] max-w-[92vw] rounded-[19.2px] border border-border bg-overlay/90 backdrop-blur-lg shadow-2xl",
        )}
      >
        <DialogTitle className="sr-only">{t("search.title")}</DialogTitle>

        {/* 头部：搜索框 */}
        <div className="flex shrink-0 items-center gap-2 border-b border-border/60 px-4 pb-3 pt-[calc(0.75rem+env(safe-area-inset-top))]">
          <SearchIcon className="size-5 shrink-0 text-muted-foreground opacity-60" />
          <input
            ref={inputRef}
            autoFocus
            value={keyword}
            onChange={(event) => setKeyword(event.target.value)}
            onCompositionStart={() => setIsComposing(true)}
            onCompositionEnd={() => setIsComposing(false)}
            onKeyDown={handleInputKeyDown}
            placeholder={
              tab === "articles"
                ? mode === "semantic" && semanticUsable
                  ? t("search.semantic_placeholder")
                  : t("search.articles_placeholder")
                : t("search.feeds_placeholder")
            }
            className="min-w-0 flex-1 bg-transparent text-lg outline-none placeholder:text-muted-foreground/60"
          />
          {isMobile ? (
            <button
              type="button"
              onClick={() => onOpenChange(false)}
              aria-label={t("actions.cancel")}
              className="flex size-11 shrink-0 items-center justify-center rounded-full text-muted-foreground active:bg-item-hover"
            >
              <X className="size-5" />
            </button>
          ) : null}
        </div>

        {/* 范围切换（仅「文章」tab）：全部 / 未读 / 星标 /（当前订阅） */}
        {tab === "articles" ? (
          <div className="flex shrink-0 flex-wrap items-center gap-1 border-b border-border/60 px-3 py-2">
            {scopeOptions.map(([value, label]) => (
              <button
                key={value}
                type="button"
                aria-pressed={effectiveScope === value}
                onClick={() => {
                  setScope(value);
                  setSelectedIndex(-1);
                  inputRef.current?.focus();
                }}
                className={cn(
                  "rounded-lg px-3 py-1 text-xs transition-colors duration-200",
                  isMobile && "min-h-11 px-4",
                  effectiveScope === value
                    ? "bg-item-hover text-foreground"
                    : "text-muted-foreground hover:text-foreground",
                )}
              >
                {label}
              </button>
            ))}
            <div className="ml-auto flex items-center gap-2 pl-2">
              {!semanticUsable ? (
                <span className="hidden text-[11px] text-muted-foreground sm:inline">
                  {semanticUnavailableText}
                </span>
              ) : null}
              <div
                role="group"
                aria-label={t("search.mode_label")}
                className="flex items-center rounded-full border border-border/60 bg-secondary/40 p-0.5"
              >
                {(
                  [
                    ["keyword", t("search.mode_keyword")],
                    ["semantic", t("search.mode_semantic")],
                  ] as [SearchMode, string][]
                ).map(([value, label]) => {
                  const disabled = value === "semantic" && !semanticUsable;
                  const active = mode === value;
                  return (
                    <button
                      key={value}
                      type="button"
                      aria-pressed={active}
                      disabled={disabled}
                      title={disabled ? semanticUnavailableHint : undefined}
                      onClick={() => {
                        setMode(value);
                        setSelectedIndex(-1);
                        inputRef.current?.focus();
                      }}
                      className={cn(
                        "flex items-center gap-1 rounded-full px-2.5 py-1 text-xs font-medium transition-colors duration-200",
                        isMobile && "min-h-10 px-3",
                        active
                          ? "bg-background text-foreground shadow-sm"
                          : "text-muted-foreground hover:text-foreground",
                        disabled &&
                          "cursor-not-allowed text-muted-foreground/45 hover:text-muted-foreground/45",
                      )}
                    >
                      {value === "semantic" ? (
                        <Radar className="size-3.5" aria-hidden="true" />
                      ) : null}
                      {label}
                    </button>
                  );
                })}
              </div>
            </div>
            {isMobile && !semanticUsable ? (
              <div className="w-full pt-0.5 text-[11px] leading-relaxed text-muted-foreground">
                {semanticUnavailableHint}
              </div>
            ) : null}
          </div>
        ) : null}

        {/* 语义降级提示：请求了语义但不可用，后端已回退关键词结果 */}
        {tab === "articles" && mode === "semantic" && degradedReason ? (
          <div
            role="status"
            className="flex shrink-0 items-start gap-2 border-b border-border/60 bg-amber-500/10 px-4 py-2 text-xs leading-relaxed text-amber-700 dark:text-amber-300"
          >
            <TriangleAlert className="mt-0.5 size-3.5 shrink-0" aria-hidden="true" />
            <span>
              {t("search.semantic_degraded", { reason: degradedReason })}
            </span>
          </div>
        ) : null}

        {/* 结果 */}
        <div className="min-h-0 flex-1 overflow-y-auto p-2">
          {showEmpty ? (
            <div className="flex h-full flex-col items-center justify-center gap-3 text-muted-foreground/60">
              <SearchIcon className="size-12" />
              <span className="text-sm">
                {trimmed
                  ? t("search.no_results")
                  : mode === "semantic" && semanticUsable
                    ? t("search.semantic_hint")
                    : t("search.hint")}
              </span>
            </div>
          ) : (
            <div className="flex flex-col gap-0.5">
              {tab === "articles" ? (
                <>
                  {entries.map((entry, index) => (
                    <SelectableEntryRow
                      key={entry.id}
                      entry={entry}
                      checkboxClassName="ml-0.5 self-center"
                    >
                    <div
                      role="button"
                      tabIndex={0}
                      onClick={() => handleSelect(index)}
                      onKeyDown={(event) => {
                        if (event.key === "Enter" || event.key === " ") {
                          event.preventDefault();
                          handleSelect(index);
                        }
                      }}
                      className={cn(
                        "group flex w-full cursor-pointer items-center justify-between gap-3 rounded-xl px-3 py-2 text-left text-sm transition-colors duration-150 focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-primary/40",
                        isMobile && "min-h-11",
                        index === selectedIndex ? "bg-item-hover" : "hover:bg-item-hover/60",
                      )}
                    >
                      {/* 订阅图标：条目只带 feedId，一眼看出「来自哪个订阅」（用户 2026-09-17 要求） */}
                      <EntryCardBlur
                        entryId={entry.id}
                        className="flex min-w-0 flex-1 items-center justify-between gap-3 p-2"
                      >
                      <FeedAvatar
                        iconPath={feedById.get(entry.feedId)?.iconPath}
                        size={20}
                        rounded="circle"
                      />
                      <div className="flex min-w-0 flex-1 flex-col gap-0.5">
                        <span className="min-w-0 truncate">
                          {entry.title ? (
                            <HighlightText text={entry.title} query={trimmed} />
                          ) : (
                            entry.url || entry.id
                          )}
                        </span>
                        {entry.snippet ? (
                          <span className="min-w-0 truncate text-xs text-muted-foreground">
                            <HighlightText text={entry.snippet} query={trimmed} />
                          </span>
                        ) : null}
                        {isMobile ? (
                          <div className="mt-1 flex min-w-0 items-center gap-1.5">
                            {feedById.get(entry.feedId)?.title ? (
                              <span className="min-w-0 max-w-[55%] truncate rounded-[4px] border border-border/60 bg-secondary/40 px-1.5 py-px text-[11px] font-medium leading-4 text-muted-foreground">
                                {feedById.get(entry.feedId)?.title}
                              </span>
                            ) : null}
                            {typeof entry.similarity === "number" ? (
                              <span
                                className="shrink-0 rounded-full bg-secondary/70 px-2 py-0.5 text-[11px] font-medium tabular-nums text-foreground/80"
                                title={t("search.similarity_title")}
                              >
                                {t("search.similarity_percent", {
                                  percent: Math.round(entry.similarity * 100),
                                })}
                              </span>
                            ) : null}
                            <span className="ml-auto shrink-0 font-mono text-[11px] text-muted-foreground">
                              {entry.publishedAt
                                ? formatRelativeTime(entry.publishedAt, t)
                                : ""}
                            </span>
                          </div>
                        ) : null}
                      </div>
                      {/* 来源名标签：条目只带 feedId，命中后要能一眼看出「来自哪个订阅」；移动端下移到标题下方，避免挤占标题宽度 */}
                      {!isMobile && feedById.get(entry.feedId)?.title ? (
                        <span className="shrink-0 rounded-[4px] border border-border/60 bg-secondary/40 px-1.5 py-px text-[11px] font-medium leading-4 text-muted-foreground">
                          {feedById.get(entry.feedId)?.title}
                        </span>
                      ) : null}
                      {!isMobile && typeof entry.similarity === "number" ? (
                        <span
                          className="shrink-0 rounded-full bg-secondary/70 px-2 py-0.5 text-[11px] font-medium tabular-nums text-foreground/80"
                          title={t("search.similarity_title")}
                        >
                          {t("search.similarity_percent", {
                            percent: Math.round(entry.similarity * 100),
                          })}
                        </span>
                      ) : null}
                      {!isMobile ? (
                        <span className="shrink-0 font-mono text-xs text-muted-foreground">
                          {entry.publishedAt
                            ? formatRelativeTime(entry.publishedAt, t)
                            : ""}
                        </span>
                      ) : null}
                      <EntryFeedbackButtons
                        entry={entry}
                        className={entryFeedbackHoverClass}
                        onOptimisticUpdate={(id, patch) =>
                          setEntries((prev) =>
                            prev.map((item) =>
                              item.id === id ? { ...item, ...patch } : item,
                            ),
                          )
                        }
                      />
                      </EntryCardBlur>
                    </div>
                    </SelectableEntryRow>
                  ))}
                  {hasMore ? (
                    <button
                      type="button"
                      onClick={() => void handleLoadMore()}
                      disabled={loadingMore || searching}
                      className={cn(
                        "mt-1 w-full rounded-xl px-3 py-2 text-center text-xs text-muted-foreground transition-colors duration-150 hover:bg-item-hover/60 disabled:cursor-not-allowed disabled:opacity-50",
                        isMobile && "min-h-11",
                      )}
                    >
                      {t("search.load_more")}
                    </button>
                  ) : null}
                </>
              ) : (
                feedResults.map((feed, index) => (
                  <button
                    key={feed.id}
                    type="button"
                    onClick={() => handleSelect(index)}
                    className={cn(
                      "flex w-full items-center justify-between gap-3 rounded-xl px-3 py-2 text-left text-sm transition-colors duration-150",
                      isMobile && "min-h-11",
                      index === selectedIndex ? "bg-item-hover" : "hover:bg-item-hover/60",
                    )}
                  >
                    {/* 订阅头像：有 favicon 用 favicon，没有退成通用 RSS 图标 */}
                    <FeedAvatar
                      iconPath={feed.iconPath}
                      size={20}
                      rounded="circle"
                    />
                    {/* 只显示名称：订阅地址里带着 RSSHub 的 key，没必要摊在搜索结果里 */}
                    <span className="min-w-0 flex-1 truncate">
                      {feed.title}
                    </span>
                  </button>
                ))
              )}
            </div>
          )}
        </div>

        {/* 底部：范围切换 + 结果量 + 键位提示 */}
        <div className="flex shrink-0 items-center justify-between gap-2 border-t border-border/60 px-3 pb-[calc(0.5rem+env(safe-area-inset-bottom))] pt-2">
          <div className="flex items-center gap-1">
            {(
              [
                ["articles", t("search.tab_articles")],
                ["feeds", t("search.tab_feeds")],
              ] as [SearchTab, string][]
            ).map(([value, label]) => (
              <button
                key={value}
                type="button"
                onClick={() => {
                  setTab(value);
                  setSelectedIndex(-1);
                  inputRef.current?.focus();
                }}
                className={cn(
                  "rounded-lg px-3 py-1 text-xs transition-colors duration-200",
                  isMobile && "min-h-11 px-4",
                  tab === value
                    ? "bg-item-hover text-foreground"
                    : "text-muted-foreground hover:text-foreground",
                )}
              >
                {label}
              </button>
            ))}
          </div>
          <div className={cn("flex items-center gap-2 text-xs text-muted-foreground", isMobile && "hidden")}>
            {tab === "articles" &&
            mode === "semantic" &&
            resultMode === "semantic" &&
            !degradedReason ? (
              <span className="inline-flex items-center gap-1 text-foreground/70">
                <Radar className="size-3" aria-hidden="true" />
                {t("search.semantic_active")}
              </span>
            ) : null}
            {tab === "articles" && typeof total === "number" ? (
              <span className="tabular-nums">
                {t("search.results_count", { count: total })}
              </span>
            ) : null}
            <span className="rounded border border-border/60 px-1.5 py-0.5 font-mono">
              ↑
            </span>
            <span className="rounded border border-border/60 px-1.5 py-0.5 font-mono">
              ↓
            </span>
            <span>{t("search.switch")}</span>
            <span className="rounded border border-border/60 px-1.5 py-0.5 font-mono">
              ↵
            </span>
            <span>{t("search.open")}</span>
          </div>
        </div>
      </DialogContent>
    </Dialog>
  );
}
