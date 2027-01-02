import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { Button } from "@heroui/react";
import { Clock3, LoaderCircle, Play, Settings2, TriangleAlert, X } from "lucide-react";
import { cn } from "@/lib/utils";
import {
  useFavorites,
  useFavoriteItemAI,
  useFavoriteStatus,
  useLoadMoreFavoriteScope,
  useSyncFavorites,
} from "@/hooks/useFavorites";
import { useAISettings } from "@/hooks/useAISettings";
import { showToast } from "@/stores/toast-store";
import { MobilePullToRefresh } from "@/components/mobile/MobilePullToRefresh";
import { BookmarkIcon, MenuIcon, RefreshIcon, SearchIcon } from "@/components/ui/icons";
import { useFavoriteFilterStore } from "@/stores/favorite-filter-store";
import { useUISettingKey } from "@/hooks/useUISettings";
import { EntryViewOptions } from "@/components/entry-list/EntryViewOptions";
import { FavoriteMixedStream } from "./FavoriteMixedStream";
import { FavoriteStatsMeta, FavoriteStatsTags } from "./FavoriteStatsRow";
import type {
  FavoriteAccountInfo,
  FavoriteItem,
  FavoriteScopeProgress,
} from "@/types/favorites";
import {
  favoriteKindBadgeClass,
  favoriteKindGradient,
  favoriteKindIcons,
  favoriteSourceGradient,
  getFavoriteSourceMeta,
  formatFavoriteDate,
} from "./favorites-meta";
import {
  cooldownMinutes,
  hasActiveBackfill,
  hidesScopeTotal,
  nextPendingScope,
  scopeLoadErrorDescriptor,
  scopesForFolder,
  summarizeScopes,
} from "./favorite-scope-progress";

interface FavoritesListProps {
  selectedFavoriteId: string | null;
  onSelectFavorite: (id: string) => void;
  onOpenSources: () => void;
  isMobile?: boolean;
  /** 移动端详情打开时关闭下拉刷新，避免详情里的手势误触发列表刷新 */
  isActive?: boolean;
  onMenuClick?: () => void;
  isTablet?: boolean;
  onToggleSidebar?: () => void;
  sidebarVisible?: boolean;
}

/**
 * 收藏视图的中栏列表（桌面）/ 列表页（移动端）。
 *
 * 数据来自 /api/favorites，不是 entries：没有已读/未读、没有未读筛选，
 * 只有「来源 / 账号 + 收藏夹 + 内容形态筛选 + 搜索 + 同步 + 管理登录」。
 */
export function FavoritesList({
  selectedFavoriteId,
  onSelectFavorite,
  onOpenSources,
  isMobile,
  isActive = true,
  onMenuClick,
  isTablet,
  onToggleSidebar,
  sidebarVisible,
}: FavoritesListProps) {
  const { t } = useTranslation();
  // 收藏视图排布：list（默认，现有列表）/ mixed（混合布局，与推荐 / 全部视图同款流）
  const favoritesLayout = (useUISettingKey("favoritesLayout") ?? "list") as
    | "list"
    | "mixed";
  const source = useFavoriteFilterStore((state) => state.source);
  const account = useFavoriteFilterStore((state) => state.account);
  const folder = useFavoriteFilterStore((state) => state.folder);
  const kind = useFavoriteFilterStore((state) => state.kind);
  const clearFilters = useFavoriteFilterStore((state) => state.clearFilters);
  const setFavoriteCounts = useFavoriteFilterStore((state) => state.setCounts);
  const scopeAutoLoadKey = useFavoriteFilterStore(
    (state) => state.scopeAutoLoadKey,
  );
  const consumeScopeAutoLoad = useFavoriteFilterStore(
    (state) => state.consumeScopeAutoLoad,
  );
  const setAccountsBySource = useFavoriteFilterStore(
    (state) => state.setAccountsBySource,
  );
  const setSourceNames = useFavoriteFilterStore((state) => state.setSourceNames);
  const [searchInput, setSearchInput] = useState("");
  const [query, setQuery] = useState("");
  const [, setClockTick] = useState(0);
  const loadMoreRef = useRef<HTMLDivElement>(null);
  const scopeLoadingRef = useRef(false);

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
  } = useFavorites({
    source,
    account,
    folder: folder?.folder ?? null,
    kind,
    query,
  });
  const { data: statusData } = useFavoriteStatus();
  const aiSettings = useAISettings();
  const autoTranslate = aiSettings.data?.autoTranslate ?? false;
  const syncMutation = useSyncFavorites();
  const {
    mutateAsync: loadMoreScope,
    isPending: scopeLoading,
  } = useLoadMoreFavoriteScope();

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
  const totalAll = Object.values(counts).reduce((sum, count) => sum + count, 0);
  const kindCounts = useMemo<Record<string, number>>(
    () => data?.pages[0]?.kindCounts ?? {},
    [data],
  );
  const folders = useMemo(
    () => data?.pages[0]?.folders ?? [],
    [data],
  );
  const scopes = useMemo(
    () => data?.pages[0]?.scopes ?? [],
    [data],
  );
  const totalMatched = data?.pages[0]?.total ?? 0;
  const selectionKey = folder ? `${folder.source}:${folder.folder}` : "";
  // 收藏夹行选中后才自动续拉一次；搜索/内容形态筛选下不自动拉取，避免加载与筛选无关的页。
  const canLoadScope = folder !== null && kind === null && query === "";
  const selectedScopes = folder
    ? scopesForFolder(scopes, folder.source, folder.folder)
    : [];
  const selectedScopeSummary = summarizeScopes(selectedScopes);
  const hideSelectedTotal = folder
    ? hidesScopeTotal(selectedScopes, folder.folder)
    : false;
  const pendingScope = nextPendingScope(selectedScopes);
  const cooldownRemaining = cooldownMinutes(selectedScopeSummary.cooldownUntil);
  const scopeCooling = cooldownRemaining > 0;
  const visibleScopes = source
    ? scopes.filter((scope) => scope.source === source)
    : scopes;
  const visibleScopeSummary = summarizeScopes(visibleScopes);
  const visibleCooldownRemaining = cooldownMinutes(
    visibleScopeSummary.cooldownUntil,
  );
  const visibleHasActiveBackfill = hasActiveBackfill(visibleScopes);
  // 列表还有本地分页时底部进度区要翻完才会出现，这里在顶部持续展示当前范围/全部
  // 收藏夹的后台缓存进度、冷却或失败重试。
  const bannerScopes = folder ? selectedScopes : visibleScopes;
  const bannerSummary = folder ? selectedScopeSummary : visibleScopeSummary;
  const bannerCooldownRemaining = folder
    ? cooldownRemaining
    : visibleCooldownRemaining;
  const bannerActive = hasActiveBackfill(bannerScopes);
  const selectedScopeError = selectedScopeSummary.lastError
    ? (() => {
        const descriptor = scopeLoadErrorDescriptor(
          selectedScopeSummary.lastError,
          15,
        );
        return descriptor.minutes
          ? t(`favorites.${descriptor.key}`, { minutes: descriptor.minutes })
          : t(`favorites.${descriptor.key}`);
      })()
    : "";

  // 第一栏的筛选计数来自同一份列表响应（counts / kindCounts 是全局计数，不随筛选变化；
  // folders 只随来源/账号范围变化，不受收藏夹自身筛选影响）。
  useEffect(() => {
    if (!data) return;
    setFavoriteCounts({
      counts,
      kindCounts,
      folders,
      scopes,
      total: totalAll,
    });
  }, [data, counts, kindCounts, folders, scopes, totalAll, setFavoriteCounts]);

  // 第一栏来源下拉用的账号列表（昵称/头像/每个账号的条目数）来自状态接口。
  useEffect(() => {
    if (!statusData) return;
    const next: Record<string, FavoriteAccountInfo[]> = {};
    const names: Record<string, string> = {};
    for (const item of statusData.sources) {
      next[item.source] = item.accounts ?? [];
      if (item.name?.trim()) names[item.source] = item.name.trim();
    }
    setAccountsBySource(next);
    setSourceNames(names);
  }, [statusData, setAccountsBySource, setSourceNames]);
  const configuredCount = (statusData?.sources ?? []).filter(
    (s) => s.configured,
  ).length;
  const isSyncing = syncMutation.isPending;
  const [pullRefreshing, setPullRefreshing] = useState(false);

  // 下拉刷新：已配置收藏来源就走同一套「同步收藏」（结果 toast / 列表失效由 useSyncFavorites 负责），
  // 还没登录任何来源则只重拉当前列表。等 refetch 结束再收起进度条，避免数据未到就闪回。
  const handlePullRefresh = useCallback(async () => {
    setPullRefreshing(true);
    try {
      if (configuredCount === 0) {
        await refetch();
        return;
      }
      try {
        await syncMutation.mutateAsync(undefined);
      } catch {
        showToast(t("favorites.sync_failed"));
        return;
      }
      await refetch();
    } finally {
      setPullRefreshing(false);
    }
  }, [configuredCount, refetch, syncMutation, t]);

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

  const handleLoadScope = useCallback(
    async (scope: FavoriteScopeProgress) => {
      if (scopeLoading || scopeLoadingRef.current) return;
      // 同步锁在首个 await 前置位，避免 mutateAsync 触发重渲染前的一帧内重复点击并发请求。
      scopeLoadingRef.current = true;
      try {
        const result = await loadMoreScope(scope.id);
        if (result.warnings && result.warnings.length > 0) {
          showToast(t("favorites.scope_partial_warning"));
        } else if (result.added > 0) {
          showToast(t("favorites.scope_loaded", { count: result.added }));
        }
      } catch (error) {
        const descriptor = scopeLoadErrorDescriptor(
          error instanceof Error ? error.message : "",
          15,
        );
        showToast(
          descriptor.minutes
            ? t(`favorites.${descriptor.key}`, {
                minutes: descriptor.minutes,
              })
            : t(`favorites.${descriptor.key}`),
        );
      } finally {
        scopeLoadingRef.current = false;
      }
    },
    [loadMoreScope, scopeLoading, t],
  );

  // 点开收藏夹时加速拉一页：后台本来就会自动补齐，这里只是让当前选中的范围优先推进；
  // 状态放在筛选 store 里，列表因移动/桌面断点切换或路由切换重挂载时不会重复加速。
  useEffect(() => {
    if (
      !selectionKey ||
      !canLoadScope ||
      !pendingScope ||
      scopeCooling ||
      scopeLoading ||
      scopeLoadingRef.current ||
      isLoading ||
      scopeAutoLoadKey !== selectionKey
    ) {
      return;
    }
    consumeScopeAutoLoad(selectionKey);
    void handleLoadScope(pendingScope);
  }, [
    selectionKey,
    canLoadScope,
    pendingScope,
    scopeCooling,
    scopeLoading,
    isLoading,
    scopeAutoLoadKey,
    consumeScopeAutoLoad,
    handleLoadScope,
  ]);

  // 冷却倒计时每 30 秒重算一次，过冷却后后台会自动续跑，进度随之更新。
  useEffect(() => {
    if (!selectedScopeSummary.cooldownUntil) return;
    const timer = window.setInterval(() => {
      setClockTick((value) => value + 1);
    }, 30_000);
    return () => window.clearInterval(timer);
  }, [selectedScopeSummary.cooldownUntil]);

  const handleSync = () => {
    if (configuredCount === 0) {
      onOpenSources();
      return;
    }
    syncMutation.mutate(undefined);
  };

  const hasActiveFilter =
    source !== null || folder !== null || kind !== null || query !== "";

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
          {/* 桌面端：标题 / 计数块之后、同步按钮之前提供「查看选项」（收藏布局切换）；
              移动端遵循既有约定不显示。 */}
          {!isMobile && (
            <EntryViewOptions
              view="favorites"
              current={favoritesLayout}
              order={["list", "mixed"]}
            />
          )}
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

      <MobilePullToRefresh
        enabled={Boolean(isMobile && isActive)}
        isRefreshing={pullRefreshing || isSyncing}
        onRefresh={handlePullRefresh}
      />

      <div
        className={cn(
          "min-h-0 flex-1",
          !isMobile && "overflow-y-auto",
          isMobile && "pb-[calc(var(--mobile-tab-bar-h)+env(safe-area-inset-bottom))]",
        )}
      >
        {hasNextPage &&
          kind === null &&
          query === "" &&
          !isLoading &&
          !isError &&
          bannerSummary.hasMore && (
            <div
              className="mx-3 mt-2 flex flex-wrap items-center gap-x-2 gap-y-1 rounded-lg bg-secondary/45 px-3 py-2 text-[0.6875rem] leading-relaxed text-muted-foreground"
              data-testid="favorites-scope-banner"
            >
              {bannerCooldownRemaining > 0 && !bannerActive ? (
                <span
                  className="inline-flex items-center gap-1.5 text-amber-600 dark:text-amber-300"
                  data-testid="favorites-scope-cooldown"
                >
                  <Clock3 className="size-3.5 shrink-0" />
                  {t("favorites.scope_cooldown", {
                    minutes: bannerCooldownRemaining,
                  })}
                </span>
              ) : bannerActive ? (
                <span className="inline-flex items-center gap-1.5">
                  <LoaderCircle className="size-3.5 shrink-0 animate-spin" />
                  {t("favorites.scope_backfilling")}
                </span>
              ) : folder && selectedScopeError ? (
                <>
                  <span className="text-red-600 dark:text-red-300">
                    {selectedScopeError}
                  </span>
                  <Button
                    size="sm"
                    variant="secondary"
                    isDisabled={scopeLoading}
                    data-testid="favorites-scope-retry-button"
                    onPress={() => {
                      if (pendingScope) void handleLoadScope(pendingScope);
                    }}
                    className="h-7 rounded-full px-2.5 text-[11px]"
                  >
                    {scopeLoading && (
                      <LoaderCircle className="size-3 animate-spin" />
                    )}
                    {t("favorites.scope_retry")}
                  </Button>
                </>
              ) : (
                <span>{t("favorites.scope_backfill_failed_hint")}</span>
              )}
              <span className="tabular-nums">
                {bannerSummary.total !== null && bannerSummary.total > 0
                  ? t("favorites.scope_progress", {
                      loaded: Math.min(
                        bannerSummary.loaded,
                        bannerSummary.total,
                      ),
                      total: bannerSummary.total,
                    })
                  : t("favorites.scope_loaded_count", {
                      loaded: bannerSummary.loaded,
                    })}
              </span>
            </div>
          )}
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
                {folder && pendingScope && canLoadScope && (
                  scopeCooling ? (
                    <div
                      className="flex items-center gap-1.5 text-xs text-amber-600 dark:text-amber-300"
                      data-testid="favorites-scope-cooldown"
                    >
                      <Clock3 className="size-3.5" />
                      {t("favorites.scope_cooldown", {
                        minutes: cooldownRemaining,
                      })}
                    </div>
                  ) : selectedScopeError ? (
                    <>
                      <div className="max-w-xs text-xs leading-relaxed text-red-600 dark:text-red-300">
                        {selectedScopeError}
                      </div>
                      <Button
                        size="sm"
                        variant="secondary"
                        isDisabled={scopeLoading}
                        data-testid="favorites-scope-retry-button"
                        onPress={() => void handleLoadScope(pendingScope)}
                      >
                        {scopeLoading && (
                          <LoaderCircle className="size-3.5 animate-spin" />
                        )}
                        {t("favorites.scope_retry")}
                      </Button>
                    </>
                  ) : (
                    <div
                      className="flex items-center gap-1.5 text-xs text-muted-foreground"
                      data-testid="favorites-scope-backfilling"
                    >
                      <LoaderCircle className="size-3.5 animate-spin" />
                      {t("favorites.scope_backfilling")}
                    </div>
                  )
                )}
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
                <div
                  className="mt-1 flex max-w-xs items-start justify-center gap-1.5 text-xs leading-relaxed text-amber-600 dark:text-amber-300"
                  data-testid="favorites-early-stage-hint"
                >
                  <TriangleAlert className="mt-0.5 size-3.5 shrink-0" />
                  <span>{t("favorites.early_stage_hint")}</span>
                </div>
              </>
            )}
          </div>
        ) : (
          <>
            {favoritesLayout === "mixed" ? (
              <FavoriteMixedStream
                items={items}
                selectedFavoriteId={selectedFavoriteId}
                onSelectFavorite={onSelectFavorite}
                autoTranslate={autoTranslate}
              />
            ) : (
              <div className="divide-y divide-border/45">
                {items.map((item) => (
                  <FavoriteCard
                    key={item.id}
                    item={item}
                    selected={selectedFavoriteId === item.id}
                    onSelect={() => onSelectFavorite(item.id)}
                    autoTranslate={autoTranslate}
                  />
                ))}
              </div>
            )}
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
            {!hasNextPage && canLoadScope && pendingScope && (
              <div
                className="flex flex-col items-center gap-2 border-t border-border/40 px-4 py-5"
                data-testid="favorites-scope-loader"
              >
                <div className="text-[0.6875rem] tabular-nums text-muted-foreground">
                  {!hideSelectedTotal &&
                  selectedScopeSummary.total !== null &&
                  selectedScopeSummary.total > 0
                    ? t("favorites.scope_progress", {
                        loaded: Math.min(
                          selectedScopeSummary.loaded,
                          selectedScopeSummary.total,
                        ),
                        total: selectedScopeSummary.total,
                      })
                    : t("favorites.scope_loaded_count", {
                        loaded: selectedScopeSummary.loaded,
                      })}
                </div>
                {scopeCooling ? (
                  <div
                    className="flex items-center gap-1.5 text-xs text-amber-600 dark:text-amber-300"
                    data-testid="favorites-scope-cooldown"
                  >
                    <Clock3 className="size-3.5" />
                    {t("favorites.scope_cooldown", {
                      minutes: cooldownRemaining,
                    })}
                  </div>
                ) : selectedScopeError ? (
                  <>
                    <div className="max-w-md text-center text-[11px] leading-relaxed text-red-600 dark:text-red-300">
                      {selectedScopeError}
                    </div>
                    <Button
                      size="sm"
                      variant="secondary"
                      isDisabled={scopeLoading}
                      data-testid="favorites-scope-retry-button"
                      onPress={() => void handleLoadScope(pendingScope)}
                      className="h-8 rounded-full px-3.5 text-xs"
                    >
                      {scopeLoading && (
                        <LoaderCircle className="size-3.5 animate-spin" />
                      )}
                      {t("favorites.scope_retry")}
                    </Button>
                  </>
                ) : (
                  <div
                    className="flex items-center gap-1.5 text-xs text-muted-foreground"
                    data-testid="favorites-scope-backfilling"
                  >
                    <LoaderCircle className="size-3.5 animate-spin" />
                    {t("favorites.scope_backfilling")}
                  </div>
                )}
              </div>
            )}
            {!hasNextPage &&
              !folder &&
              kind === null &&
              query === "" &&
              visibleScopeSummary.hasMore && (
                <div
                  className="flex flex-col items-center gap-1.5 px-4 py-5 text-center text-xs leading-relaxed text-muted-foreground"
                  data-testid="favorites-scope-hint"
                >
                  {visibleCooldownRemaining > 0 && !visibleHasActiveBackfill ? (
                    <div
                      className="flex items-center gap-1.5 text-amber-600 dark:text-amber-300"
                      data-testid="favorites-scope-cooldown"
                    >
                      <Clock3 className="size-3.5" />
                      {t("favorites.scope_cooldown", {
                        minutes: visibleCooldownRemaining,
                      })}
                    </div>
                  ) : visibleHasActiveBackfill ? (
                    <>
                      <div className="flex items-center gap-1.5">
                        <LoaderCircle className="size-3.5 animate-spin" />
                        {t("favorites.scope_backfilling")}
                      </div>
                      <div className="tabular-nums">
                        {visibleScopeSummary.total !== null &&
                        visibleScopeSummary.remaining > 0
                          ? t("favorites.scope_remaining_hint", {
                              count: visibleScopeSummary.remaining,
                            })
                          : t("favorites.scope_more_hint")}
                      </div>
                    </>
                  ) : (
                    <div>{t("favorites.scope_backfill_failed_hint")}</div>
                  )}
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
  autoTranslate = false,
}: {
  item: FavoriteItem;
  selected: boolean;
  onSelect: () => void;
  autoTranslate?: boolean;
}) {
  const { t } = useTranslation();
  const ai = useFavoriteItemAI(item.id, autoTranslate);
  const sourceNames = useFavoriteFilterStore((state) => state.sourceNames);
  const meta = getFavoriteSourceMeta(item.source, sourceNames[item.source]);
  const savedLabel = formatFavoriteDate(item.savedAt);
  const kind = item.kind ?? "other";
  const kindLabel = t(`favorites.kind_${kind}`);
  const KindIcon = favoriteKindIcons[kind] ?? favoriteKindIcons.other;
  const translatedTitle = ai?.translatedTitle?.trim();
  const translatedSummary = ai?.translatedSummary?.trim();
  const title = translatedTitle || item.title || item.url;
  return (
    <button
      type="button"
      data-testid="favorite-card"
      data-pull-row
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
        <div
          className="mt-1 line-clamp-2 text-[0.8125rem] font-medium leading-snug text-foreground"
          title={translatedTitle ? item.title : undefined}
        >
          {title}
        </div>
        {translatedSummary && (
          <div className="mt-0.5 line-clamp-1 text-[0.6875rem] text-muted-foreground">
            {translatedSummary}
          </div>
        )}
        <div className="mt-1 flex items-center gap-1.5 text-[0.6875rem] text-muted-foreground">
          {item.author && <span className="max-w-[45%] truncate">{item.author}</span>}
          {item.author && savedLabel && <span aria-hidden>·</span>}
          {savedLabel && <span className="shrink-0">{savedLabel}</span>}
        </div>
        <FavoriteStatsMeta stats={item.stats} className="mt-1" />
        <FavoriteStatsTags stats={item.stats} className="mt-1.5" />
      </div>
    </button>
  );
}
