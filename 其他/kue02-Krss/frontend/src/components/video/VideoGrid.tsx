import {
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  useSyncExternalStore,
} from "react";
import { useTranslation } from "react-i18next";
import { useRegisterMobileEntryList } from "@/components/mobile/mobile-entry-neighbors";
import {
  useEntriesInfinite,
  useEntryCount,
  useMarkManyAsRead,
  useUnreadCounts,
} from "@/hooks/useEntries";
import { useFeeds } from "@/hooks/useFeeds";
import { useFolders } from "@/hooks/useFolders";
import { getEntryCardDecorationState } from "@/plugins/entry-card-decorations";
import {
  selectionToParams,
  isStarredSelection,
  isStarredAll,
  type SelectionType,
} from "@/hooks/useSelection";
import { useScrollToTop } from "@/hooks/useScrollToTop";
import { flattenUniqueEntries } from "@/lib/entry-pagination";
import { entriesFirstPageSize, entriesInfiniteQueryKey } from "@/lib/entries-query-key";
import { syncEntriesHeadOnActivate } from "@/lib/entries-head-sync";
import { queryClient } from "@/lib/queryClient";
import { computeFolderSubtreeUnread } from "@/lib/folder-tree";
import { cn } from "@/lib/utils";
import { EntryListHeader } from "@/components/entry-list/EntryListHeader";
import { MobileDocumentHeader } from "@/components/layout/MobileDocumentHeader";
import { MobilePullToRefresh } from "@/components/mobile/MobilePullToRefresh";
import { shouldWaitForScrollBeforeNextPage,
  useEntryListScrollSurface } from "@/components/entry-list/scroll-surface";
import { useScrollMarkRead } from "@/components/entry-list/useScrollMarkRead";
import {
  getDeferredRemovalsVersion,
  mergeDeferredRemovals,
  subscribeDeferredRemovals,
} from "@/components/entry-list/deferred-removal";
import { selectionScrollKey } from "@/components/entry-list/scroll-key";
import { useAISettings } from "@/hooks/useAISettings";
import { useListTitleTranslations } from "@/hooks/useListTitleTranslations";
import { useReadDecisionSetting } from "@/hooks/useReadDecisionSetting";
import { useViewRefresh } from "@/hooks/useViewRefresh";
import { setUISetting, useUISettingKey } from "@/hooks/useUISettings";
import {
  VIDEO_LIST_CONTAINER_CLASS,
  normalizeVideoLayout,
  videoGridColumnsClass,
} from "@/lib/video-grid-layout";
import { VideoIcon } from "@/components/ui/icons";
import { VideoCard } from "./VideoCard";
import { MobileEntryActions } from "@/components/mobile/MobileEntryActions";
import type { ContentType, Entry, Feed } from "@/types/api";

interface VideoGridProps {
  selection: SelectionType;
  contentType: ContentType;
  unreadOnly: boolean;
  onToggleUnreadOnly: () => void;
  onMarkAllRead: () => void;
  /** 第二栏顶栏的星标切换（与第一栏「星标」入口同义） */
  onToggleStarred?: () => void;
  selectedEntryId?: string | null;
  onSelectEntry: (entryId: string | null) => void;
  isMobile?: boolean;
  /** 当前是否处于可见的列表态（移动端打开详情时列表被盖住，暂停滚动已读判定） */
  isActive?: boolean;
  onMenuClick?: () => void;
  isTablet?: boolean;
  onToggleSidebar?: () => void;
  sidebarVisible?: boolean;
  onSelectFeedFromEntry?: (feedId: string) => void;
  feedJumpBackHref?: string | null;
  onBackFromFeedJump?: () => void;
  onSearchClick?: () => void;
}

/** 响应式视频卡片网格。列表常驻、点击打开详情由上层（App）负责。 */
export function VideoGrid({
  selection,
  contentType,
  unreadOnly,
  onToggleUnreadOnly,
  onMarkAllRead,
  onToggleStarred,
  onSelectEntry,
  isMobile,
  isActive = true,
  onMenuClick,
  isTablet,
  onToggleSidebar,
  sidebarVisible,
  onSelectFeedFromEntry,
  feedJumpBackHref,
  onBackFromFeedJump,
  onSearchClick,
}: VideoGridProps) {
  const { t } = useTranslation();
  const params = selectionToParams(selection, contentType);
  const starred = isStarredSelection(selection);
  const starredAll = isStarredAll(selection);

  const wrapperRef = useRef<HTMLDivElement>(null);
  const headerRef = useRef<HTMLDivElement>(null);
  const scrollContainerRef = useRef<HTMLDivElement>(null);

  const usesDocumentScroll = Boolean(isMobile);
  const scrollSurface = useEntryListScrollSurface({
    documentScroll: usesDocumentScroll,
    containerRef: scrollContainerRef,
    headerRef,
  });
  const scrollToTop = useCallback(() => {
    scrollSurface.scrollTo(0, "smooth");
  }, [scrollSurface]);
  useScrollToTop(scrollToTop, "video");

  const { data: feeds = [] } = useFeeds();
  const { data: folders = [] } = useFolders();
  // 列表标题翻译：设置只在列表层取一次，往下发给每张卡（避免 N 张卡各跑一个 query）
  const { data: aiSettings } = useAISettings();
  const targetLanguage = aiSettings?.summaryLanguage ?? "zh-CN";
  const { onRefresh, isRefreshing, refreshTotal, refreshCompleted } =
    useViewRefresh(selection, contentType);
  const { data: unreadCounts } = useUnreadCounts();
  // 视频布局（issue #11）：每行几列（自动/2–6），可在「外观 → 按视图设置 → 视频」里调
  const videoColumns = useUISettingKey("videoColumns");
  // 布局形态：grid = 多列缩略图墙；list = 横向列表（每行一个），由「外观 → 按视图设置 → 视频」切换
  const videoLayout = normalizeVideoLayout(useUISettingKey("videoLayout"));
  const isListLayout = videoLayout === "list";
  const entriesListParams = {
    ...params,
    unreadOnly: starred ? false : unreadOnly,
    ...(starred ? { includeMuted: true } : {}),
  };
  const entriesListKey = JSON.stringify(
    entriesInfiniteQueryKey(entriesListParams),
  );
  // 切回缓存的列表时（staleTime 内不会自动重拉）补一次刷新后的头部同步
  useEffect(() => {
    void syncEntriesHeadOnActivate(queryClient, contentType);
  }, [entriesListKey, contentType]);
  const { data, fetchNextPage, hasNextPage, isFetchingNextPage, isLoading } =
    useEntriesInfinite(entriesListParams, true, {
      firstPageSize: entriesFirstPageSize(contentType, {
        videoLayout,
        videoColumns,
      }),
    });
  useRegisterMobileEntryList(entriesListParams);
  // 星标态未读数：按当前星标列表口径取（全局全部星标不带范围），不能拿订阅未读之和。
  const { data: starredUnreadCountData } = useEntryCount(
    starred
      ? starredAll
        ? { starredOnly: true, includeMuted: true, unreadOnly: true }
        : { ...params, unreadOnly: true, includeMuted: true }
      : params,
    isActive && starred,
  );
  // 星标按钮数量徽标：按当前条目列表口径 + starredOnly/includeMuted/unreadOnly=false。
  const { data: starredBadgeCountData } = useEntryCount(
    starred
      ? starredAll
        ? { starredOnly: true, includeMuted: true, unreadOnly: false }
        : { ...params, unreadOnly: false, includeMuted: true }
      : { ...params, starredOnly: true, includeMuted: true, unreadOnly: false },
    isActive,
  );
  const starredBadgeCount = starredBadgeCountData?.count ?? 0;
  const { mutate: markManyAsRead } = useMarkManyAsRead();

  const handleToggleVideoLayout = useCallback(() => {
    setUISetting("videoLayout", isListLayout ? "grid" : "list");
  }, [isListLayout]);

  // 「已读条目先别消失」恒开：重拉丢掉的已读条目按原位插回，离开列表时再摘掉。
  const deferredRemovalVersion = useSyncExternalStore(
    subscribeDeferredRemovals,
    getDeferredRemovalsVersion,
    () => 0,
  );
  const entries = useMemo(
    () => mergeDeferredRemovals(flattenUniqueEntries(data?.pages)),
    [data, deferredRemovalVersion],
  );

  // issue #11：auto = 原版 sm 2 / lg 3 / xl 4 的响应式布局；
  // 固定 2–6 列时由字面量类给出 sm/lg 列模板（单卡封顶 360px、少列居中）。
  const gridClassName = cn(
    "grid grid-cols-1 gap-3 p-3 sm:gap-4 sm:p-4",
    videoGridColumnsClass(videoColumns),
    "mx-auto w-full",
  );
  // 列表布局是另一套容器（单列、每行一个），不套列模板；与网格互斥。
  const containerClassName = isListLayout
    ? VIDEO_LIST_CONTAINER_CLASS
    : gridClassName;
  const feedsMap = useMemo(() => {
    const map = new Map<string, Feed>();
    for (const feed of feeds) map.set(feed.id, feed);
    return map;
  }, [feeds]);
  const foldersMap = useMemo(() => {
    const map = new Map<string, { name: string }>();
    for (const folder of folders) map.set(folder.id, folder);
    return map;
  }, [folders]);

  const scrollKey = selectionScrollKey(selection, contentType);
  // 换筛选 / 换未读范围 / 换语言都要让上一轮列表翻译作废，否则会把新列表的
  // 译文错配到同 id 之外的条目上（resetKey 同时被钩子用来清「已发过」的账本）。
  const listResetKey = `${scrollKey}:${unreadOnly ? "unread" : "all"}`;

  // 按视图「已读判定」：视频可选滚出顶部 / 看到即已读，列表层由 useScrollMarkRead 判定；
  // 默认「播完自动标已读」不启用滚动判定（同其余视图的「打开详情」逻辑在 VideoDetail）。
  const { resolveFor: resolveScrollRead, timingFor: scrollReadTimingFor } =
    useReadDecisionSetting();
  const scrollReadEnabled = resolveScrollRead(contentType);
  const shouldSkipScrollRead = useCallback(
    (entry: Entry) => getEntryCardDecorationState(entry.id) !== "clear",
    [],
  );
  const { endPaddingHeight: scrollReadEndPaddingHeight } = useScrollMarkRead({
    surface: scrollSurface,
    contentRootRef: scrollContainerRef,
    entries,
    enabled: scrollReadEnabled && isActive,
    unreadOnly,
    hasNextPage: Boolean(hasNextPage),
    resetKey: `${scrollKey}\u0000${unreadOnly ? "unread" : "all"}\u0000${scrollReadEnabled}`,
    timing: scrollReadTimingFor(contentType),
    deferRemoval: true,
    shouldSkipEntry: shouldSkipScrollRead,
  });

  useListTitleTranslations({
    entries,
    feedsById: feedsMap,
    autoTranslate: aiSettings?.autoTranslate ?? false,
    targetLanguage,
    enabled: true,
    resetKey: listResetKey,
    // 视频列表与信息流共用同一批条目 id，用独立 poolKey 免得互相 abort 批次
    poolKey: "video",
    // 网格是文档内滚动时容器 ref 不承载滚动，钩子只用它算可见性，传进去无害；
    // 桩实现不看可见性，退化成「前 20 条」——与 base 版合并后自动生效。
    containerRef: scrollContainerRef,
  });

  const title = useMemo(() => {
    switch (selection.type) {
      case "all":
        return t("entry_list.all_videos");
      case "feed":
        return feedsMap.get(selection.feedId)?.title || t("entry_list.feed");
      case "folder":
        return foldersMap.get(selection.folderId)?.name || t("entry_list.folder");
      case "favorites":
        return t("favorites.title");
    }
  }, [selection, feedsMap, foldersMap, t]);

  const unreadCount = useMemo(() => {
    if (starred) return starredUnreadCountData?.count ?? 0;
    if (!unreadCounts) return 0;
    const counts = unreadCounts.counts;
    switch (selection.type) {
      case "all":
        return feeds
          .filter((feed) => feed.type === contentType)
          .reduce((sum, feed) => sum + (counts[feed.id] ?? 0), 0);
      case "feed":
        return counts[selection.feedId] ?? 0;
      case "folder":
        return computeFolderSubtreeUnread(
          folders,
          feeds,
          counts,
          selection.folderId,
          contentType,
        );
      case "favorites":
        return 0;
    }
  }, [
    unreadCounts,
    selection,
    feeds,
    folders,
    contentType,
    starred,
    starredUnreadCountData,
  ]);

  // 触底加载下一页：统一走 scrollSurface（元素滚动 / 文档滚动都适用）。
  const pagesCount = data?.pages.length ?? 0;
  const handleScroll = useCallback(() => {
    if (!hasNextPage || isFetchingNextPage) return;
    if (shouldWaitForScrollBeforeNextPage(scrollSurface, pagesCount)) return;
    if (scrollSurface.getDistanceToBottom() < 400) {
      void fetchNextPage();
    }
  }, [pagesCount, hasNextPage, isFetchingNextPage, scrollSurface, fetchNextPage]);

  useEffect(() => {
    handleScroll();
    return scrollSurface.subscribe(handleScroll);
  }, [handleScroll, scrollSurface]);

  const handleOpen = useCallback(
    (entryId: string) => onSelectEntry(entryId),
    [onSelectEntry],
  );

  // 右键「标记上方为已读」：按当前网格顺序把该条之前的未读一次标掉（与信息流一致）。
  const handleMarkAboveEntry = useCallback(
    (entryId: string) => {
      const index = entries.findIndex((entry) => entry.id === entryId);
      if (index <= 0) return;
      const ids = entries
        .slice(0, index)
        .filter((entry) => !entry.read)
        .map((entry) => entry.id);
      if (ids.length === 0) return;
      markManyAsRead({ ids, read: true });
    },
    [entries, markManyAsRead],
  );

  // 移动端长按：记录触点与条目，交给 MobileEntryActions 渲染操作面板（与信息流条目一致）。
  const [mobileActions, setMobileActions] = useState<{
    entry: Entry;
    point: { x: number; y: number };
  } | null>(null);
  const handleEntryLongPress = useCallback(
    (entry: Entry, point: { x: number; y: number }) => {
      setMobileActions({ entry, point });
    },
    [],
  );

  return (
    <div
      ref={wrapperRef}
      className={cn(
        usesDocumentScroll ? "min-h-[var(--app-dvh)]" : "flex h-full flex-col",
      )}
    >
      <MobileDocumentHeader
        enabled={usesDocumentScroll}
        headerRef={headerRef}
        testId="video-grid-header"
      >
        <EntryListHeader
          title={title}
          onBackFromFeedJump={
            feedJumpBackHref ? onBackFromFeedJump : undefined
          }
          unreadCount={unreadCount}
          unreadOnly={starred ? false : unreadOnly}
          showUnreadToggle={!starred}
          onToggleUnreadOnly={onToggleUnreadOnly}
          onMarkAllRead={onMarkAllRead}
          starredActive={starred}
          starredCount={starredBadgeCount}
          onToggleStarred={onToggleStarred}
          scrollToTopScope="video"
          onRefresh={onRefresh}
          isRefreshing={isRefreshing}
          refreshTotal={refreshTotal}
          refreshCompleted={refreshCompleted}
          isMobile={isMobile}
          onMenuClick={onMenuClick}
          isTablet={isTablet}
          onToggleSidebar={onToggleSidebar}
          sidebarVisible={sidebarVisible}
          onSearchClick={onSearchClick}
          videoLayout={videoLayout}
          onToggleVideoLayout={handleToggleVideoLayout}
          entryView={contentType}
        />
      </MobileDocumentHeader>

      <MobilePullToRefresh
        enabled={Boolean(usesDocumentScroll && isActive)}
        isRefreshing={isRefreshing}
        onRefresh={onRefresh}
        progressTotal={isRefreshing ? refreshTotal : 0}
        progressCompleted={refreshCompleted}
      />

      <div
        ref={scrollContainerRef}
        className={cn(
          "[overflow-anchor:none]",
          usesDocumentScroll
            ? "min-h-[calc(var(--app-dvh)-3.5rem)]"
            : "min-h-0 flex-1 overflow-y-auto",
        )}
      >
        {isLoading ? (
          <VideoGridSkeleton
            containerClassName={containerClassName}
            layout={videoLayout}
          />
        ) : entries.length === 0 ? (
          <div className="flex min-h-[40vh] flex-col items-center justify-center gap-2 p-8 text-sm text-muted-foreground opacity-70">
            <VideoIcon className="size-10" />
            <span>{t("entry_list.no_videos")}</span>
          </div>
        ) : (
          <div className={containerClassName}>
            {entries.map((entry: Entry) => (
              <VideoCard
                key={entry.id}
                entry={entry}
                feed={feedsMap.get(entry.feedId)}
                onOpen={handleOpen}
                onSelectFeedFromEntry={onSelectFeedFromEntry}
                isMobile={isMobile}
                onMarkAboveEntry={handleMarkAboveEntry}
                onLongPress={handleEntryLongPress}
                targetLanguage={targetLanguage}
                layout={videoLayout}
              />
            ))}
          </div>
        )}

        {isFetchingNextPage && (
          <div className="flex items-center justify-center py-6">
            <div className="size-6 animate-spin rounded-full border-2 border-muted-foreground/20 border-t-muted-foreground/60" />
          </div>
        )}
        {scrollReadEndPaddingHeight > 0 && (
          <div
            aria-hidden="true"
            data-testid="scroll-bottom-blank"
            style={{ height: scrollReadEndPaddingHeight }}
          />
        )}
      </div>

      {mobileActions && (
        <MobileEntryActions
          entry={mobileActions.entry}
          anchor={mobileActions.point}
          open
          onOpenChange={(next) => {
            if (!next) setMobileActions(null);
          }}
          onMarkAbove={handleMarkAboveEntry}
        />
      )}
    </div>
  );
}

function VideoGridSkeleton({
  containerClassName,
  layout,
}: {
  containerClassName: string;
  layout: "grid" | "list";
}) {
  const isList = layout === "list";
  return (
    <div className={containerClassName}>
      {Array.from({ length: 8 }).map((_, index) => (
        <div
          key={index}
          className={cn(
            "flex overflow-hidden rounded-xl border border-border/50 bg-card",
            isList ? "flex-row gap-3 p-2.5" : "flex-col",
          )}
        >
          <div
            className={cn(
              "animate-pulse bg-secondary",
              isList
                ? "aspect-video w-40 shrink-0 self-start rounded-lg sm:w-[200px]"
                : "aspect-video w-full",
            )}
          />
          <div
            className={cn(
              "flex flex-col gap-2",
              isList ? "min-w-0 flex-1 justify-center" : "px-2.5 py-2",
            )}
          >
            <div className="h-3.5 w-4/5 animate-pulse rounded bg-secondary" />
            <div className="h-3 w-2/5 animate-pulse rounded bg-secondary" />
          </div>
        </div>
      ))}
    </div>
  );
}
