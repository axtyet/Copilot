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
import { usePodcastProgress } from "@/hooks/usePodcastProgress";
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
import { useViewRefresh } from "@/hooks/useViewRefresh";
import { useReadDecisionSetting } from "@/hooks/useReadDecisionSetting";
import { getEntryCardDecorationState } from "@/plugins/entry-card-decorations";
import { HeadphonesIcon } from "@/components/ui/icons";
import { MobileEntryActions } from "@/components/mobile/MobileEntryActions";
import {
  buildPodcastTrack,
  usePodcastPlayerStore,
  type PodcastTrack,
} from "@/stores/podcast-player-store";
import { PodcastEpisodeRow } from "./PodcastEpisodeRow";
import type { ContentType, Entry, Feed } from "@/types/api";

interface PodcastListProps {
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

/**
 * 播客列表（issue #13）：竖向单列节目单行，列表常驻、点行打开详情由上层（App）负责。
 * 与视频视图同构：header/滚动还原/触底加载复用同一套 hooks，只是每行是播客单集卡片。
 */
export function PodcastList({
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
}: PodcastListProps) {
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
  useScrollToTop(scrollToTop, "podcast");

  const { data: feeds = [] } = useFeeds();
  const { data: folders = [] } = useFolders();
  const { onRefresh, isRefreshing, refreshTotal, refreshCompleted } =
    useViewRefresh(selection, contentType);
  const { data: unreadCounts } = useUnreadCounts();
  const { data: progressData } = usePodcastProgress();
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
      firstPageSize: entriesFirstPageSize(contentType),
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
  const playEntry = usePodcastPlayerStore((s) => s.playEntry);
  const setPlayContext = usePodcastPlayerStore((s) => s.setPlayContext);
  const locateRequestSeq = usePodcastPlayerStore((s) => s.locateRequestSeq);
  const currentTrackId = usePodcastPlayerStore(
    (s) => s.track?.entryId ?? null,
  );
  const lastLocateSeqRef = useRef(0);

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
  const progressMap = progressData?.progress;
  const scrollKey = selectionScrollKey(selection, contentType);

  // 按视图「已读判定」：播客可选滚出顶部 / 看到即已读，列表层由 useScrollMarkRead 判定；
  // 默认「播完自动标已读」不启用滚动判定（播完由 podcast-player-store 统一收口）。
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

  // 顺序 / 随机自动续播的候选范围：当前播客列表（含已加载的下一页）
  useEffect(() => {
    const tracks: PodcastTrack[] = [];
    for (const entry of entries) {
      const track = buildPodcastTrack(entry, feedsMap.get(entry.feedId));
      if (track) tracks.push(track);
    }
    setPlayContext(tracks);
  }, [entries, feedsMap, setPlayContext]);

  // 刷新后从底部迷你条点播放：滚到当前集在列表里的那一行（等列表加载/分页就位再消费请求）
  useEffect(() => {
    if (locateRequestSeq === lastLocateSeqRef.current) return;
    if (!currentTrackId || isLoading) return;
    const root = wrapperRef.current;
    if (!root) return;
    const rows = root.querySelectorAll<HTMLElement>(
      '[data-testid="podcast-episode-row"]',
    );
    const row = Array.from(rows).find(
      (item) => item.dataset.entryId === currentTrackId,
    );
    if (!row) return;
    lastLocateSeqRef.current = locateRequestSeq;
    row.scrollIntoView({ block: "center", behavior: "smooth" });
  }, [locateRequestSeq, currentTrackId, isLoading, entries]);

  const title = useMemo(() => {
    switch (selection.type) {
      case "all":
        return t("entry_list.all_podcasts");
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

  // 触底加载下一页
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

  const handlePlay = useCallback(
    (entry: Entry, feed?: Feed) => {
      playEntry(entry, feed ?? feedsMap.get(entry.feedId) ?? null);
    },
    [playEntry, feedsMap],
  );

  // 右键「标记上方为已读」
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
        testId="podcast-list-header"
      >
        <EntryListHeader
          title={title}
          onBackFromFeedJump={
            feedJumpBackHref ? onBackFromFeedJump : undefined
          }
          unreadCount={unreadCount}
          starredActive={starred}
          starredCount={starredBadgeCount}
          onToggleStarred={onToggleStarred}
          unreadOnly={starred ? false : unreadOnly}
          showUnreadToggle={!starred}
          onToggleUnreadOnly={onToggleUnreadOnly}
          onMarkAllRead={onMarkAllRead}
          scrollToTopScope="podcast"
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
          <PodcastListSkeleton />
        ) : entries.length === 0 ? (
          <div className="flex min-h-[40vh] flex-col items-center justify-center gap-2 p-8 text-sm text-muted-foreground opacity-70">
            <HeadphonesIcon className="size-10" />
            <span>{t("entry_list.no_podcasts")}</span>
          </div>
        ) : (
          <div className="mx-auto flex w-full max-w-4xl flex-col gap-2 p-3 sm:gap-3 sm:p-4">
            {entries.map((entry: Entry) => {
              const saved = progressMap?.[entry.id];
              return (
                <PodcastEpisodeRow
                  key={entry.id}
                  entry={entry}
                  feed={feedsMap.get(entry.feedId)}
                  progress={
                    saved
                      ? {
                          position: saved.position,
                          duration: saved.duration,
                          completed:
                            saved.duration > 0 &&
                            (saved.position >= saved.duration - 5 ||
                              saved.position / saved.duration >= 0.98),
                        }
                      : undefined
                  }
                  onOpen={handleOpen}
                  onPlay={handlePlay}
                  onSelectFeedFromEntry={onSelectFeedFromEntry}
                  isMobile={isMobile}
                  onMarkAboveEntry={handleMarkAboveEntry}
                  onLongPress={handleEntryLongPress}
                />
              );
            })}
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

function PodcastListSkeleton() {
  return (
    <div className="mx-auto flex w-full max-w-4xl flex-col gap-2 p-3 sm:gap-3 sm:p-4">
      {Array.from({ length: 6 }).map((_, index) => (
        <div
          key={index}
          className="flex items-center gap-4 rounded-2xl border border-border/50 bg-card p-3.5"
        >
          <div className="size-[72px] shrink-0 animate-pulse rounded-xl bg-secondary sm:size-[88px]" />
          <div className="flex min-w-0 flex-1 flex-col gap-2">
            <div className="h-3.5 w-3/5 animate-pulse rounded bg-secondary" />
            <div className="h-3 w-2/5 animate-pulse rounded bg-secondary" />
            <div className="h-3 w-4/5 animate-pulse rounded bg-secondary" />
          </div>
          <div className="size-10 shrink-0 animate-pulse rounded-full bg-secondary" />
        </div>
      ))}
    </div>
  );
}