import { useEffect, useMemo, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { Button } from "@heroui/react";
import { LoaderCircle, Play, Settings2, X } from "lucide-react";
import { cn } from "@/lib/utils";
import { useFavorites, useFavoriteStatus, useSyncFavorites } from "@/hooks/useFavorites";
import { BookmarkIcon, MenuIcon, RefreshIcon, SearchIcon } from "@/components/ui/icons";
import { useFavoriteFilterStore } from "@/stores/favorite-filter-store";
import type { FavoriteAccountInfo, FavoriteItem } from "@/types/favorites";
import {
  FAVORITE_SOURCE_ORDER,
  favoriteKindBadgeClass,
  favoriteKindGradient,
  favoriteKindIcons,
  favoriteSourceGradient,
  favoriteSourceMeta,
  formatFavoriteDate,
} from "./favorites-meta";

interface FavoritesListProps {
  selectedFavoriteId: string | null;
  onSelectFavorite: (id: string) => void;
  onOpenSources: () => void;
  isMobile?: boolean;
  onMenuClick?: () => void;
  isTablet?: boolean;
  onToggleSidebar?: () => void;
  sidebarVisible?: boolean;
}

/**
 * 收藏视图的中栏列表（桌面）/ 列表页（移动端）。
 *
 * 数据来自 /api/favorites，不是 entries：没有已读/未读、没有未读筛选，
 * 只有「来源筛选 + 搜索 + 同步 + 管理登录」。
 */
export function FavoritesList({
  selectedFavoriteId,
  onSelectFavorite,
  onOpenSources,
  isMobile,
  onMenuClick,
  isTablet,
  onToggleSidebar,
  sidebarVisible,
}: FavoritesListProps) {
  const { t } = useTranslation();
  const source = useFavoriteFilterStore((state) => state.source);
  const account = useFavoriteFilterStore((state) => state.account);
  const kind = useFavoriteFilterStore((state) => state.kind);
  const clearFilters = useFavoriteFilterStore((state) => state.clearFilters);
  const setFavoriteCounts = useFavoriteFilterStore((state) => state.setCounts);
  const setAccountsBySource = useFavoriteFilterStore(
    (state) => state.setAccountsBySource,
  );
  const [searchInput, setSearchInput] = useState("");
  const [query, setQuery] = useState("");
  const loadMoreRef = useRef<HTMLDivElement>(null);

  useEffect(() => {
    const timer = window.setTimeout(() => setQuery(searchInput.trim()), 250);
    return () => window.clearTimeout(timer);
  }, [searchInput]);

  const {
    data,
    isLoading,
    isError,
    error,
    refetch,
    fetchNextPage,
    hasNextPage,
    isFetchingNextPage,
  } = useFavorites({ source, account, kind, query });
  const { data: statusData } = useFavoriteStatus();
  const syncMutation = useSyncFavorites();

  const items = useMemo(() => {
    const seen = new Set<string>();
    const result: FavoriteItem[] = [];
    for (const page of data?.pages ?? []) {
      for (const item of page.items) {
        if (seen.has(item.id)) continue;
        seen.add(item.id);
        result.push(item);
      }
    }
    return result;
  }, [data]);

  const counts = useMemo<Record<string, number>>(
    () => data?.pages[0]?.counts ?? {},
    [data],
  );
  const totalAll = FAVORITE_SOURCE_ORDER.reduce(
    (sum, key) => sum + (counts[key] ?? 0),
    0,
  );
  const kindCounts = useMemo<Record<string, number>>(
    () => data?.pages[0]?.kindCounts ?? {},
    [data],
  );
  const totalMatched = data?.pages[0]?.total ?? 0;

  // 第一栏的筛选计数来自同一份列表响应（counts / kindCounts 是全局计数，不随筛选变化）。
  useEffect(() => {
    if (!data) return;
    setFavoriteCounts({ counts, kindCounts, total: totalAll });
  }, [data, counts, kindCounts, totalAll, setFavoriteCounts]);

  // 第一栏来源下拉用的账号列表（昵称/头像/每个账号的条目数）来自状态接口。
  useEffect(() => {
    if (!statusData) return;
    const next: Record<string, FavoriteAccountInfo[]> = {};
    for (const item of statusData.sources) {
      next[item.source] = item.accounts ?? [];
    }
    setAccountsBySource(next);
  }, [statusData, setAccountsBySource]);
  const configuredCount = (statusData?.sources ?? []).filter(
    (s) => s.configured,
  ).length;
  const isSyncing = syncMutation.isPending;

  // 滚到底自动加载下一页
  useEffect(() => {
    const node = loadMoreRef.current;
    if (!node || !hasNextPage) return;
    const observer = new IntersectionObserver(
      (entries) => {
        if (entries[0]?.isIntersecting && !isFetchingNextPage) {
          void fetchNextPage();
        }
      },
      { rootMargin: "240px" },
    );
    observer.observe(node);
    return () => observer.disconnect();
  }, [hasNextPage, isFetchingNextPage, fetchNextPage]);

  const handleSync = () => {
    if (configuredCount === 0) {
      onOpenSources();
      return;
    }
    syncMutation.mutate(undefined);
  };

  const hasActiveFilter = source !== null || kind !== null || query !== "";

  return (
    <div className="flex h-full min-h-0 flex-col bg-background">
      <header
        className={cn(
          "sticky top-0 z-20 shrink-0 border-b border-border/45 bg-background/88 backdrop-blur-xl",
          isMobile && "pt-[env(safe-area-inset-top)]",
        )}
      >
        <div className="flex h-14 items-center gap-1.5 px-3">
          {isMobile && onMenuClick && (
            <button
              type="button"
              onClick={onMenuClick}
              aria-label={t("actions.show_sidebar")}
              className="-ml-1.5 flex size-11 shrink-0 items-center justify-center rounded-[var(--radius)] text-foreground transition-colors active:bg-item-hover"
            >
              <MenuIcon className="size-5" />
            </button>
          )}
          {!isMobile && isTablet && onToggleSidebar && (
            <button
              type="button"
              onClick={onToggleSidebar}
              title={sidebarVisible ? t("actions.hide_sidebar") : t("actions.show_sidebar")}
              className="-ml-1.5 flex size-10 shrink-0 items-center justify-center rounded-[var(--radius)] transition-colors hover:bg-item-hover"
            >
              <MenuIcon className="size-5" />
            </button>
          )}
          <div className="flex min-w-0 flex-1 items-center gap-2">
            <BookmarkIcon className="size-4 shrink-0 text-primary" />
            <h2 className="truncate text-[0.9375rem] font-bold leading-tight">
              {t("favorites.title")}
            </h2>
            <span className="shrink-0 text-xs tabular-nums text-muted-foreground">
              {hasActiveFilter ? `${totalMatched} / ${totalAll}` : totalAll}
            </span>
          </div>
          <button
            type="button"
            onClick={handleSync}
            disabled={isSyncing}
            data-testid="favorites-sync-button"
            title={
              configuredCount === 0
                ? t("favorites.sync_need_login")
                : t("favorites.sync")
            }
            aria-label={t("favorites.sync")}
            className="flex size-9 shrink-0 items-center justify-center rounded-full text-foreground transition-colors hover:bg-item-hover disabled:opacity-60"
          >
            {isSyncing ? (
              <LoaderCircle className="size-4 animate-spin" />
            ) : (
              <RefreshIcon className="size-4" />
            )}
          </button>
          <button
            type="button"
            onClick={onOpenSources}
            data-testid="favorites-sources-button"
            title={t("favorites.manage_sources")}
            aria-label={t("favorites.manage_sources")}
            className="-mr-1 flex size-9 shrink-0 items-center justify-center rounded-full text-foreground transition-colors hover:bg-item-hover"
          >
            <Settings2 className="size-4" />
          </button>
        </div>

        <div className="px-3 pb-3">
          <div className="flex h-8 items-center gap-2 rounded-full bg-secondary/50 px-3">
            <SearchIcon className="size-4 shrink-0 text-muted-foreground/70" />
            <input
              value={searchInput}
              onChange={(event) => setSearchInput(event.target.value)}
              placeholder={t("favorites.search_placeholder")}
              aria-label={t("favorites.search_placeholder")}
              className="min-w-0 flex-1 bg-transparent text-[0.8125rem] outline-none placeholder:text-muted-foreground/60"
            />
            {searchInput && (
              <button
                type="button"
                onClick={() => setSearchInput("")}
                aria-label={t("favorites.clear_search")}
                className="flex size-5 shrink-0 items-center justify-center rounded-full text-muted-foreground hover:text-foreground"
              >
                <X className="size-3.5" />
              </button>
            )}
          </div>
        </div>
      </header>

      <div
        className={cn(
          "min-h-0 flex-1",
          !isMobile && "overflow-y-auto",
          isMobile && "pb-[calc(var(--mobile-tab-bar-h)+env(safe-area-inset-bottom))]",
        )}
      >
        {isLoading ? (
          <div className="space-y-px" data-testid="favorites-loading">
            {Array.from({ length: 6 }).map((_, index) => (
              <div key={index} className="flex gap-3 px-3 py-3">
                <div className="h-[68px] w-[104px] shrink-0 animate-pulse rounded-lg bg-secondary/60" />
                <div className="min-w-0 flex-1 space-y-2 pt-1">
                  <div className="h-3 w-16 animate-pulse rounded bg-secondary/60" />
                  <div className="h-3.5 w-full animate-pulse rounded bg-secondary/60" />
                  <div className="h-3 w-2/3 animate-pulse rounded bg-secondary/60" />
                </div>
              </div>
            ))}
          </div>
        ) : isError ? (
          <div className="flex flex-col items-center gap-3 px-6 py-16 text-center">
            <div className="text-sm text-muted-foreground">
              {error instanceof Error ? error.message : t("favorites.load_failed")}
            </div>
            <Button size="sm" variant="secondary" onPress={() => void refetch()}>
              {t("actions.retry")}
            </Button>
          </div>
        ) : items.length === 0 ? (
          <div
            className="flex flex-col items-center gap-3 px-8 py-16 text-center"
            data-testid="favorites-empty"
          >
            <div className="flex size-14 items-center justify-center rounded-2xl bg-secondary/60 text-muted-foreground">
              <BookmarkIcon className="size-6" />
            </div>
            {hasActiveFilter ? (
              <>
                <div className="text-sm font-medium">
                  {t("favorites.empty_filtered_title")}
                </div>
                <div className="max-w-xs text-xs leading-relaxed text-muted-foreground">
                  {t("favorites.empty_filtered_desc")}
                </div>
                <Button
                  size="sm"
                  variant="secondary"
                  onPress={() => {
                    clearFilters();
                    setSearchInput("");
                  }}
                >
                  {t("favorites.clear_filter")}
                </Button>
              </>
            ) : (
              <>
                <div className="text-sm font-medium">
                  {configuredCount === 0
                    ? t("favorites.empty_login_title")
                    : t("favorites.empty_title")}
                </div>
                <div className="max-w-xs text-xs leading-relaxed text-muted-foreground">
                  {configuredCount === 0
                    ? t("favorites.empty_login_desc")
                    : t("favorites.empty_desc")}
                </div>
                <div className="flex flex-wrap items-center justify-center gap-2">
                  <Button size="sm" variant="primary" onPress={onOpenSources}>
                    {t("favorites.manage_sources")}
                  </Button>
                  {configuredCount > 0 && (
                    <Button
                      size="sm"
                      variant="secondary"
                      isDisabled={isSyncing}
                      onPress={handleSync}
                    >
                      {isSyncing ? t("favorites.syncing") : t("favorites.sync")}
                    </Button>
                  )}
                </div>
              </>
            )}
          </div>
        ) : (
          <>
            <div className="divide-y divide-border/45">
              {items.map((item) => (
                <FavoriteCard
                  key={item.id}
                  item={item}
                  selected={selectedFavoriteId === item.id}
                  onSelect={() => onSelectFavorite(item.id)}
                />
              ))}
            </div>
            {hasNextPage && (
              <div ref={loadMoreRef} className="flex justify-center py-4">
                <Button
                  size="sm"
                  variant="ghost"
                  isDisabled={isFetchingNextPage}
                  onPress={() => void fetchNextPage()}
                >
                  {isFetchingNextPage
                    ? t("favorites.syncing")
                    : t("favorites.load_more")}
                </Button>
              </div>
            )}
          </>
        )}
      </div>
    </div>
  );
}

function FavoriteCard({
  item,
  selected,
  onSelect,
}: {
  item: FavoriteItem;
  selected: boolean;
  onSelect: () => void;
}) {
  const { t } = useTranslation();
  const meta = favoriteSourceMeta[item.source];
  const savedLabel = formatFavoriteDate(item.savedAt);
  const kind = item.kind ?? "other";
  const kindLabel = t(`favorites.kind_${kind}`);
  const KindIcon = favoriteKindIcons[kind] ?? favoriteKindIcons.other;
  return (
    <button
      type="button"
      data-testid="favorite-card"
      data-source={item.source}
      data-kind={kind}
      onClick={onSelect}
      className={cn(
        "group flex w-full gap-3 px-3 py-3 text-left transition-colors",
        selected ? "bg-secondary/70" : "hover:bg-item-hover/70 active:bg-item-hover",
      )}
    >
      <div className="relative h-[68px] w-[104px] shrink-0 overflow-hidden rounded-lg bg-secondary/70">
        {item.coverUrl ? (
          <img
            src={item.coverUrl}
            alt=""
            loading="lazy"
            referrerPolicy="no-referrer"
            className="size-full object-cover"
          />
        ) : (
          <div
            className={cn(
              "flex size-full items-center justify-center bg-gradient-to-br text-muted-foreground",
              favoriteSourceGradient(item.source),
              favoriteKindGradient[kind],
            )}
          >
            <KindIcon className="size-5 opacity-60" />
          </div>
        )}
        {kind === "video" && (
          <span className="absolute inset-0 flex items-center justify-center">
            <span className="flex size-8 items-center justify-center rounded-full bg-black/50 text-white backdrop-blur-sm">
              <Play className="size-4 fill-current" />
            </span>
          </span>
        )}
        {kind === "podcast" && (
          <span className="absolute right-1.5 bottom-1.5 flex size-5 items-center justify-center rounded-full bg-black/55 text-white">
            <KindIcon className="size-3" />
          </span>
        )}
      </div>
      <div className="min-w-0 flex-1">
        <div className="flex items-center gap-1.5 text-[0.6875rem] text-muted-foreground">
          <span
            className={cn(
              "shrink-0 rounded px-1.5 py-px font-medium",
              meta.badgeClass,
            )}
          >
            {meta.label}
          </span>
          <span
            className={cn(
              "inline-flex shrink-0 items-center gap-0.5 rounded px-1.5 py-px font-medium",
              favoriteKindBadgeClass[kind],
            )}
          >
            {kindLabel}
          </span>
          {item.folder && <span className="truncate">{item.folder}</span>}
        </div>
        <div className="mt-1 line-clamp-2 text-[0.8125rem] font-medium leading-snug text-foreground">
          {item.title || item.url}
        </div>
        <div className="mt-1 flex items-center gap-1.5 text-[0.6875rem] text-muted-foreground">
          {item.author && <span className="max-w-[45%] truncate">{item.author}</span>}
          {item.author && savedLabel && <span aria-hidden>·</span>}
          {savedLabel && <span className="shrink-0">{savedLabel}</span>}
        </div>
      </div>
    </button>
  );
}
