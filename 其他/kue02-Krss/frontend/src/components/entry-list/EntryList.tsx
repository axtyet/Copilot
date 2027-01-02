import {
  Fragment,
  useEffect,
  useLayoutEffect,
  useRef,
  useMemo,
  useCallback,
  useState,
  useSyncExternalStore,
} from "react";
import type { ReactNode, RefObject } from "react";
import { useTranslation } from "react-i18next";
import { useRegisterMobileEntryList } from "@/components/mobile/mobile-entry-neighbors";
import {
  useEntriesInfinite,
  useEntryCount,
  useUnreadCounts,
  useMarkManyAsRead,
  useMarkAsRead,
} from "@/hooks/useEntries";
import { AlertDialog, Button } from "@heroui/react";
import { useFeeds } from "@/hooks/useFeeds";
import { useGeneralSettings } from "@/hooks/useGeneralSettings";
import { useEntryPrefetch } from "@/hooks/useEntryPrefetch";
import { useRecommendationImpressions } from "@/hooks/useRecommendationImpressions";
import { useListTranslations } from "@/hooks/useListTranslations";
import { useListSummaryStatuses } from "@/hooks/useListSummaryStatuses";
import { useListBriefs } from "@/hooks/useListBriefs";
import { useListQualityLabels } from "@/hooks/useListQualityLabels";
import { useRefreshStatus } from "@/hooks/useRefreshStatus";
import { queryClient } from "@/lib/queryClient";
import {
  requestEntriesHeadSync,
  syncEntriesHeadOnActivate,
} from "@/lib/entries-head-sync";
import { entriesFirstPageSize } from "@/lib/entries-query-key";
import { getRefreshStatus, isRefreshInProgress, listEntries, refreshAllFeeds, refreshFeeds } from "@/api";
import { getEntryCardDecorationState } from "@/plugins/entry-card-decorations";
import { showToast, showKeyedToast } from "@/stores/toast-store";
import { REFRESH_TOAST_KEY } from "@/stores/refresh-report-store";
import { useFolders } from "@/hooks/useFolders";
import { useAISettings } from "@/hooks/useAISettings";
import { useSwipeGesture } from "@/hooks/useSwipeGesture";
import {
  selectionToParams,
  isStarredSelection,
  isStarredAll,
  type SelectionType,
} from "@/hooks/useSelection";
import { VideoScrollRootContext } from "@/components/ui/video-scroll-root-context";
import { flattenUniqueEntries } from "@/lib/entry-pagination";
import {
  collectDescendantFolderIds,
  computeFolderSubtreeUnread,
} from "@/lib/folder-tree";
import { stripHtml } from "@/lib/html-utils";
import {
  articlePaneFrameClasses,
  articlePaneStyleForFrame,
} from "@/lib/article-pane-style";
import { EntryListItem } from "./EntryListItem";
import { SelectableEntryRow } from "./SelectableEntryRow";
import { ArticleRowsListRow } from "./ArticleRowsList";
import { ArticlePlainListRow } from "./ArticlePlainList";
import { MobileSwipeEntryRow } from "@/components/mobile/MobileSwipeEntryRow";
import {
  ErrorBoundary,
  EntryRowErrorFallback,
} from "@/components/error-boundary";
import { EntryListHeader } from "./EntryListHeader";
import { SimilarEntriesPane } from "./SimilarEntriesPane";
import { useSimilarViewStore } from "@/stores/similar-view-store";
import { useRecommendationAuto } from "./useRecommendationAuto";
import { needsListTranslation as needsListTranslationAsync } from "@/lib/language-detect-async";
import {
  translateArticlesBatch,
  cancelAllBatchTranslations,
} from "@/services/translation-service";
import { translationActions } from "@/stores/translation-store";
import { selectionScrollKey, entryListScrollPositions } from "./scroll-key";
import { useScrollToTop } from "@/hooks/useScrollToTop";
import { MobileDocumentHeader } from "@/components/layout/MobileDocumentHeader";
import { cn } from "@/lib/utils";
import {
  useVirtualizedArticleList,
  VIRTUAL_PLAIN_ROW_ESTIMATE_PX,
  VIRTUAL_SOCIAL_ESTIMATE_PX,
  type VirtualizedArticleListState,
} from "./useVirtualizedArticleList";
import { VirtualizedArticleList } from "./VirtualizedArticleList";
import {
  useScrollMarkRead,
  type ScrollMarkReadTiming,
} from "./useScrollMarkRead";
import { usePrependScrollAnchor } from "./usePrependScrollAnchor";
import {
  deferEntryRemoval,
  getDeferredRemovalsVersion,
  mergeDeferredRemovals,
  subscribeDeferredRemovals,
} from "./deferred-removal";
import { collectUnreadIdsUpToVisible } from "./mark-above-visible";
import {
  shouldWaitForScrollBeforeNextPage,
  useEntryListScrollSurface,
} from "./scroll-surface";
import { useEntryHotkeys } from "@/hooks/useEntryHotkeys";
import {
  useUISettingKey,
  useUISettingActions,
  resolveExperimentalLayoutVisibility,
  setUISetting,
} from "@/hooks/useUISettings";
import {
  resolveTimelineGranularity,
  resolveTimelineTimeBasis,
} from "@/lib/timeline-model";
import {
  COLLAPSE_ALL_EVENT,
  NotificationTimeline,
  type NotificationTimelineHandle,
} from "./NotificationTimeline";
import { NotificationCards } from "./NotificationCards";
import { FoldedEntriesFooter } from "./FoldedEntriesFooter";
import { useReadDecisionSetting } from "@/hooks/useReadDecisionSetting";
import { resolveEntryViewType } from "@/lib/read-decision";
import { useFilterViewStore } from "@/stores/filter-view-store";
import { useFilterEntrySelectionStore } from "@/stores/filter-entry-selection-store";
import { MobilePullToRefresh } from "@/components/mobile/MobilePullToRefresh";
import { RecommendEntryCard } from "@/components/recommend/RecommendEntryCard";
import { usePodcastProgressSnapshot } from "@/hooks/usePodcastProgress";
import { getPodcastProgress } from "@/api";
import {
  buildPodcastTrack,
  usePodcastPlayerStore,
  type PodcastTrack,
} from "@/stores/podcast-player-store";
import { normalizeVideoLayout } from "@/lib/video-grid-layout";
import { getEntryImages } from "@/lib/extract-images";
import type { LightboxGalleryItem } from "@/stores/lightbox-store";
import { MobileEntryActions } from "@/components/mobile/MobileEntryActions";
import { ArrowUp, Check, Inbox } from "lucide-react";
import type {
  Entry,
  Feed,
  Folder,
  ContentType,
  EntryListParams,
  ListViewType,
} from "@/types/api";

/** 刚点刷新时后端可能还没开始跑，这段宽限期内先别宣布「刷完了」（毫秒） */
const REFRESH_START_GRACE_MS = 1500;
/** 兜底：再久也不让按钮一直转（毫秒） */
const REFRESH_MAX_WAIT_MS = 180_000;

/**
 * 强制拉取时，范围超过这个数就先弹确认（用户 11-19：「如果当前范围太多（有可能是误选），
 * 要谈个确认框」）。20 是个经验值：单个源 / 小分类不会被打断，全量（几十上百个源）才拦一下。
 */
const FORCE_REFRESH_CONFIRM_THRESHOLD = 20;

/** 列表标题/摘要翻译失败后，这条在冷却期内不再重排队，避免每次 entries 变化就重试（毫秒）。 */
const TRANSLATION_FAIL_COOLDOWN_MS = 5 * 60 * 1000;

/** 列表筛选态（星标 / 未读 / 全部）；底部胶囊已移除，仅作请求参数与视图判断。 */
type EntryFilter = "all" | "unread" | "starred";

/** 各视图空态对应的 i18n 文案 key；推荐视图复用 recommended.empty */
const EMPTY_STATE_MESSAGE_KEYS: Record<ListViewType, string> = {
  article: "entry_list.no_articles",
  picture: "entry_list.no_pictures",
  notification: "entry_list.no_notifications",
  social: "entry_list.no_social",
  video: "entry_list.no_videos",
  podcast: "entry_list.no_podcasts",
  recommended: "recommended.empty",
  allview: "entry_list.no_entries",
};

interface EntryListProps {
  selection: SelectionType;
  selectedEntryId: string | null;
  onSelectEntry: (entryId: string) => void;
  /** Esc 关闭详情（交回列表） */
  onCloseEntry?: () => void;
  onMarkAllRead: () => void;
  unreadOnly: boolean;
  onToggleUnreadOnly: () => void;
  /** 12-6：星标视图下的「只查看当前视图」开关（与侧栏那个是同一个语义） */
  onToggleStarredViewOnly?: () => void;
  /** 第二栏顶栏的星标切换（与第一栏「星标」入口同义；再点一次回原视图） */
  onToggleStarred?: () => void;
  contentType: ListViewType;
  isMobile?: boolean;
  onMenuClick?: () => void;
  isTablet?: boolean;
  onToggleSidebar?: () => void;
  sidebarVisible?: boolean;
  isActive?: boolean;
  /**
   * 52-4：点条目的「订阅源名称/图标」→ 第一栏选中该订阅（由 App 透传 `selectFeed` 那条路）。
   * 不传则来源行保持原样（不可点）—— 单测与其它调用点零变化。
   */
  onSelectFeedFromEntry?: (feedId: string) => void;
  /** 52-4：这次跳来自哪个订阅（非 null 时列表头出「返回」） */
  feedJumpBackHref?: string | null;
  onBackFromFeedJump?: () => void;
  /** 移动端顶栏搜索入口（App 打开 SearchModal）；不传不渲染 */
  onSearchClick?: () => void;
  /**
   * 「正文推入方向 = 向下」的合列形态（方案 2 · 整列一起滚）：
   * 正文接在被点那一行后面、与该行之后的条目共用同一条滚动条。传的是渲染函数而不是节点，
   * 因为内嵌正文要拿本列表的滚动容器（`embedded` 模式的 `containerRef`）
   * 才能让工具栏吸顶判断跟列表滚动走。不传则列表不带内联正文。
   */
  renderInlineContent?: (
    scrollRef: RefObject<HTMLDivElement | null>,
    options: { headerStickyTop: string; paneAtTop: boolean },
  ) => ReactNode;
}

export function EntryList(props: EntryListProps) {
  const similarActive = useSimilarViewStore((state) => state.active);
  if (similarActive) {
    return (
      <SimilarEntriesPane
        selection={props.selection}
        selectedEntryId={props.selectedEntryId}
        onSelectEntry={props.onSelectEntry}
        contentType={props.contentType}
        isMobile={props.isMobile}
        unreadOnly={props.unreadOnly}
        renderInlineContent={props.renderInlineContent}
      />
    );
  }
  return <EntryListInner {...props} />;
}

function EntryListInner({
  selection,
  selectedEntryId,
  onSelectEntry,
  onCloseEntry,
  onMarkAllRead,
  unreadOnly,
  onToggleUnreadOnly,
  contentType,
  isMobile,
  onMenuClick,
  isTablet,
  onToggleSidebar,
  sidebarVisible,
  isActive = true,
  onToggleStarredViewOnly,
  onToggleStarred,
  onSelectFeedFromEntry,
  feedJumpBackHref,
  onBackFromFeedJump,
  onSearchClick,
  renderInlineContent,
}: EntryListProps) {
  "use no memo";

  const { t } = useTranslation();
  /** 推荐 / 全部视图是混排，不参与「按视图」的设置表；退回 article 默认档。 */
  const recordKey: ContentType =
    contentType === "recommended" || contentType === "allview"
      ? "article"
      : contentType;
  /** 文章视图排布档：同时决定首屏小页的行高估算（见 entriesFirstPageSize） */
  const articleLayout = useUISettingKey("articleLayout");
  /**
   * 「已静音」是独立的回看态（2026-09-17 起入口在 设置 → 自动化）。
   *
   * 星标 / 未读对应路由里的 selection 与 unreadOnly；「已静音」没有对应的
   * 路由维度（路由参数不该为一个回看视图扩容），所以由 filter-view-store 承载，
   * 只体现在 listEntries 的 mutedOnly 参数上。切到别的订阅 / 视图 / 已读态时自动退出。
   */
  const mutedOnly = useFilterViewStore((state) => state.mutedOnly);
  const setMutedOnly = useFilterViewStore((state) => state.setMutedOnly);
  /** 页面内选条目模式：列表底部给浮条留出空间 */
  const entrySelectionActive = useFilterEntrySelectionStore(
    (state) => state.active,
  );

  /**
   * 「已静音」是**全局回看**：静音条目可能属于任何内容类型（文章 / 社交媒体 / 通知…），
   * 中栏此刻停在哪个标签不该把它藏起来 —— 所以这一态**不带 contentType**。
   * 实测依据：`/api/entries?mutedOnly=true` 返回 2 条，加上 `contentType=article` 返回 0 条
   * （那 2 条属于别的内容类型），用户点「查看已静音」就会看到一片空。
   */
  const params = selectionToParams(selection, mutedOnly ? undefined : contentType);
  const starred = isStarredSelection(selection);
  const starredAll = isStarredAll(selection);
  /**
   * 保存筛选视图（设置 → 自动化 里建的「范围 + 条件」）：侧栏点一下就叠加到当前列表上。
   * 与「已静音」同一套本地状态的理由 —— 它不是一个导航维度，选中时若列表作用域
   * （订阅/分类/内容类型/已读态）变了就自动退出，免得带着别人的筛法看新列表。
   */
  const activeViewId = useFilterViewStore((state) => state.viewId);
  const activeViewName = useFilterViewStore((state) => state.viewName);
  const viewUnreadCount = useFilterViewStore((state) => state.viewUnreadCount);
  const viewScopeKey = useFilterViewStore((state) => state.scopeKey);
  const clearView = useFilterViewStore((state) => state.clearView);
  const selectionScopeKey = useMemo(() => {
    switch (selection.type) {
      case "feed":
        return `feed:${selection.feedId}`;
      case "folder":
        return `folder:${selection.folderId}`;
      default:
        return selection.type;
    }
  }, [selection]);
  useEffect(() => {
    setMutedOnly(false);
  }, [selectionScopeKey, contentType, unreadOnly]);
  useEffect(() => {
    if (!activeViewId || !viewScopeKey) return;
    if (viewScopeKey !== `${selectionScopeKey}:${contentType}`) {
      clearView();
    }
  }, [
    activeViewId,
    viewScopeKey,
    selectionScopeKey,
    contentType,
    clearView,
  ]);

  // 列表筛选态（星标 > 未读 > 全部）。「已静音」是独立回看入口（设置 → 自动化），状态见 mutedOnly
  const filterValue: EntryFilter = starred
    ? "starred"
    : unreadOnly
      ? "unread"
      : "all";
  // 「已静音」是独立的回看视图，不叠加「只看未读」——否则规则静音前已读的条目就回看不到了；
  // 星标列表同样忽略未读筛选（看过了才收藏，只看未读没有意义）。
  const effectiveUnreadOnly = mutedOnly || starred ? false : unreadOnly;
  const isRecommendedView = contentType === "recommended";
  /** 全部视图：与推荐视图共用同一套混排渲染，但去掉推荐专属（反馈 / 推荐原因 / 推荐查询）。 */
  const isAllView = contentType === "allview";
  /** 混合视图 = 推荐 | 全部：共用混排卡片渲染。 */
  const isMixedView = isRecommendedView || isAllView;
  /* 推荐的专属数据/提示逻辑只在真正的推荐流里启用；从推荐视图点星标进来的
     星标列表（混合全部内容类型）仍复用混排卡片渲染，但不能误跑推荐折叠口径/推荐提示。 */
  const isRecommendedFeed = isRecommendedView && !starred;

  const containerRef = useRef<HTMLDivElement>(null);
  /** 「向下」合列模式下接在「被点那一行」后面的正文块（点条目后要滚到它） */
  const inlineContentRef = useRef<HTMLDivElement>(null);
  /** 点条目那一刻，被点那一行在视口里的位置（合列插正文后要对回原位） */
  const pinnedRowRef = useRef<{ entryId: string; top: number } | null>(null);
  /** 列表 TOP 栏是否收起（对齐补偿要能读到最新值，不能只用挂载时的闭包） */
  const headerHiddenRef = useRef(false);
  /** 正文栏是否贴顶铺满（同上，对齐补偿要读最新值） */
  const paneAtTopRef = useRef(false);
  const headerRef = useRef<HTMLDivElement>(null);
  const listWrapperRef = useRef<HTMLDivElement>(null);
  const usesDocumentScroll = Boolean(isMobile);
  const scrollSurface = useEntryListScrollSurface({
    documentScroll: usesDocumentScroll,
    containerRef,
    headerRef,
  });
  // 内嵌视频 IO 根：把列表真实滚动容器交给深层的 ArticleVideo 宿主（N4）。
  const videoScrollRoot = useMemo(
    () => ({ getIntersectionRoot: () => scrollSurface.getIntersectionRoot() }),
    [scrollSurface],
  );
  /**
   * 平滑回顶时会临时关掉「内容位移兜底」：兜底里的 scrollBy 会打断 smooth 动画
   * （实测 Toast 点回顶停在原处，就是被 0.5px 的兜底补正掐断的）。
   */
  const anchorStabilizePausedRef = useRef(false);
  const anchorPauseTimerRef = useRef<number | null>(null);
  /** Toast 的「跳到新条目」用瞬时滚动：smooth 在兜底/RO 共存时容易被抢断 */
  const jumpToTop = useCallback(() => {
    anchorStabilizePausedRef.current = true;
    if (import.meta.env.DEV && import.meta.env.MODE !== "test") {
      console.log("[krss-anchor] jumpToTop before", scrollSurface.getScrollTop());
    }
    scrollSurface.scrollTo(0, "auto");
    requestAnimationFrame(() => {
      anchorStabilizePausedRef.current = false;
      if (import.meta.env.DEV && import.meta.env.MODE !== "test") {
        console.log("[krss-anchor] jumpToTop after", scrollSurface.getScrollTop());
      }
    });
  }, [scrollSurface]);

  const scrollToTop = useCallback(() => {
    // 同步置位（不能靠 setState，兜底会赶在 React 渲染前把 smooth 动画掐断）
    anchorStabilizePausedRef.current = true;
    scrollSurface.scrollTo(0, "smooth");
    if (anchorPauseTimerRef.current !== null) {
      window.clearTimeout(anchorPauseTimerRef.current);
    }
    anchorPauseTimerRef.current = window.setTimeout(() => {
      anchorPauseTimerRef.current = null;
      anchorStabilizePausedRef.current = false;
    }, 1300);
  }, [scrollSurface]);

  useEffect(
    () => () => {
      if (anchorPauseTimerRef.current !== null) {
        window.clearTimeout(anchorPauseTimerRef.current);
      }
    },
    [],
  );

  useScrollToTop(scrollToTop, "entrylist", isActive);

  const handleMenuClick = useCallback(() => {
    entryListScrollPositions.set(
      selectionScrollKey(selection, contentType),
      scrollSurface.getScrollTop(),
    );
    onMenuClick?.();
  }, [contentType, onMenuClick, scrollSurface, selection]);

  const { data: feeds = [] } = useFeeds();
  const { data: folders = [] } = useFolders();
  const { data: aiSettings } = useAISettings();
  const { data: unreadCounts } = useUnreadCounts();
  const entriesListParams = {
    ...params,
    unreadOnly: effectiveUnreadOnly,
    // 选中的筛选视图：作用域与条件都由视图携带（后端按视图取数）；全局全部星标不带 viewId
    ...(activeViewId && !starredAll ? { viewId: activeViewId } : {}),
    // 「已静音」才传 mutedOnly；星标列表带上静音条目（用户显式收藏的内容不该被规则藏起来）；
    // 其余状态不传 includeMuted（默认就是隐藏静音条目）
    ...(mutedOnly
      ? { mutedOnly: true }
      : starred
        ? { includeMuted: true }
        : {}),
  };
  // 折叠条目：作用域跟当前视图一致（订阅/文件夹/内容类型/保存筛选视图），
  // 但不叠加「只看未读」（折叠条目会标已读，叠加未读永远看不到）。
  // 推荐视图例外：折叠页脚显示「推荐候选口径下被自动化规则折叠」的条目（7 天窗、排除静音/已反馈），
  // 走 contentType=recommended + foldedOnly=true 专用查询，不叠加订阅/文件夹/保存视图筛选，也不叠未读。
  // 注意：先调折叠查询、再调主列表查询（让 useEntriesInfinite 最后一次调用始终是主列表，
  // 既有单测据此断言主列表参数）。
  const foldedParams: EntryListParams = isRecommendedFeed
    ? { contentType: "recommended", unreadOnly: false, foldedOnly: true }
    : {
        ...params,
        unreadOnly: false,
        ...(activeViewId && !starredAll ? { viewId: activeViewId } : {}),
        // 星标列表本身含静音星标，折叠页脚也必须同口径，否则静音星标折叠条目数对不上。
        ...(starred ? { includeMuted: true } : {}),
        foldedOnly: true,
      };
  const [foldedOpen, setFoldedOpen] = useState(false);
  const { data: foldedCountData } = useEntryCount(
    foldedParams,
    isActive && !mutedOnly,
  );
  const foldedCount = foldedCountData?.count ?? 0;
  const { data: foldedData, isLoading: foldedLoading } = useEntriesInfinite(
    foldedParams,
    isActive && !mutedOnly && foldedOpen,
  );
  const foldedEntries = useMemo(
    () => flattenUniqueEntries(foldedData?.pages),
    [foldedData],
  );

  // 推荐视图曝光：卡片露出一半即批量上报（一屏一次）；普通视图不启用。
  useRecommendationImpressions(containerRef, isRecommendedFeed && isActive);

  const { data, fetchNextPage, hasNextPage, isFetchingNextPage, isLoading } =
    useEntriesInfinite(entriesListParams, true, {
      firstPageSize: entriesFirstPageSize(contentType, { articleLayout }),
    });
  const [isRankingRefreshing, setIsRankingRefreshing] = useState(false);
  const rankingRefreshInFlightRef = useRef(false);
  const handleRefreshRanking = useCallback(async () => {
    if (rankingRefreshInFlightRef.current) return;
    rankingRefreshInFlightRef.current = true;
    setIsRankingRefreshing(true);
    try {
      // refresh=true 让后端跳过会话稳定缓存并重建推荐顺序，随后刷新普通列表取新排序。
      await listEntries({ ...entriesListParams, limit: 50, refresh: true }).catch(
        () => undefined,
      );
      await queryClient.invalidateQueries({ queryKey: ["entries"] });
    } finally {
      rankingRefreshInFlightRef.current = false;
      setIsRankingRefreshing(false);
    }
  }, [entriesListParams, queryClient]);
  // 移动端切上下篇严格跟随当前主列表：折叠查询（foldedOnly）不注册，只注册这一份。
  useRegisterMobileEntryList(entriesListParams);
  // 推荐视图元信息（已判定 / 候选总数 / 画像是否为空等）；普通视图没有这个字段。
  const recommendation = data?.pages[0]?.recommendation;
  useRecommendationAuto(recommendation, isRecommendedFeed && isActive);
  const recommendedHint = useMemo(() => {
    if (!isRecommendedFeed || !recommendation) return undefined;
    if (recommendation.profileEmpty) {
      return t("recommended.hint_learning");
    }
    if (recommendation.decided === 0) {
      return t("recommended.hint_judging");
    }
    return t("recommended.hint_ranked", {
      decided: recommendation.decided,
      total: recommendation.total,
    });
  }, [isRecommendedFeed, recommendation, t]);
  // 右上角浮标的「共 N 条」：与列表同口径，分页参数在 hook 内剥掉。
  const { data: entryCount } = useEntryCount(entriesListParams, isActive);
  /* 星标态的未读数：按当前星标列表（含当前视图范围的 viewId）取；全局全部星标不带范围。
     不能拿 /unread-counts 的订阅未读之和（那是全站未读口径）。 */
  const { data: starredUnreadCountData } = useEntryCount(
    starred
      ? starredAll
        ? { starredOnly: true, includeMuted: true, unreadOnly: true }
        : { ...entriesListParams, unreadOnly: true }
      : entriesListParams,
    isActive && starred,
  );
  /* 星标按钮上的数量徽标：始终按当前条目列表口径（feedId/folderId/viewId/contentType），
     再加 starredOnly + includeMuted、unreadOnly=false；全局全部星标只带 starredOnly + includeMuted。 */
  const { data: starredBadgeCountData } = useEntryCount(
    starred
      ? starredAll
        ? { starredOnly: true, includeMuted: true, unreadOnly: false }
        : { ...entriesListParams, unreadOnly: false }
      : {
          ...params,
          starredOnly: true,
          includeMuted: true,
          unreadOnly: false,
          ...(activeViewId && !starredAll ? { viewId: activeViewId } : {}),
        },
    isActive,
  );
  const starredBadgeCount = starredBadgeCountData?.count ?? 0;
  /* 「已静音」回看视图的按钮计数必须按 mutedOnly 口径（与 buildMarkAllReadParams 同范围），
     不能沿用选择范围的未读总数，否则会出现「显示 N 条未读、点了只标 M 条」（审查残留）。 */
  const { data: mutedUnreadCountData } = useEntryCount(
    { ...params, mutedOnly: true, unreadOnly: true },
    isActive && mutedOnly,
  );
  useEffect(() => {
    setFoldedOpen(false);
  }, [
    selectionScopeKey,
    contentType,
    activeViewId,
    unreadOnly,
    mutedOnly,
  ]);
  // 折叠条数掉到 0 时同时收起（页脚也不再渲染），避免留着一个空的展开态。
  useEffect(() => {
    if (foldedCount === 0) setFoldedOpen(false);
  }, [foldedCount]);

  // Swipe gesture: Right swipe opens sidebar (only on mobile)
  useSwipeGesture(listWrapperRef, {
    onSwipeRight: handleMenuClick,
    enabledDirections: ["right"],
    threshold: 100,
    preventScroll: true,
    startFrom: { left: 32 },
    enabled: Boolean(isMobile && onMenuClick && isActive),
  });

  // Track translated entries to avoid re-translating
  const translatedEntries = useRef(new Set<string>());
  const pendingTranslation = useRef(new Map<string, Entry>());
  const pendingDetection = useRef(new Set<string>());
  const debounceTimer = useRef<ReturnType<typeof setTimeout> | null>(null);
  const translationSession = useRef(0);
  const translationFailedUntil = useRef<Map<string, number>>(new Map());

  const autoTranslate = aiSettings?.autoTranslate ?? false;

  // 订阅级覆盖：feed.autoTranslate 有值就盖过全局（#5）
  const feedsById = useMemo(
    () => new Map(feeds.map((feed) => [feed.id, feed])),
    [feeds],
  );
  const hasAutoTranslateOverride = useMemo(
    () => feeds.some((feed) => feed.autoTranslate === true),
    [feeds],
  );
  const isAutoTranslateEnabled = useCallback(
    (entry: Entry) =>
      feedsById.get(entry.feedId)?.autoTranslate ?? autoTranslate,
    [autoTranslate, feedsById],
  );
  const targetLanguage = aiSettings?.summaryLanguage ?? "zh-CN";
  // 按视图（文章 / 图片 / 通知）的独立开关：自动展开正文、覆盖滚动标已读

  // 按视图「已读判定」：滚动标已读开关 / 时机 / 点开是否自动标已读都收口在 hook 里
  const {
    getDecision: getReadDecision,
    resolveFor: resolveScrollRead,
    timingFor: scrollReadTimingFor,
    scrollTimingForEntry,
    marksReadOnOpenFor,
  } = useReadDecisionSetting();
  /** 推荐视图当前选的是「跟随所属视图」：每条按所属内容类型视图自己的已读判定解析 */
  const recommendFollowReadDecision =
    (contentType === "recommended" || contentType === "allview") &&
    getReadDecision(contentType) === "followEntryView";
  /** 已读条目先别消失（设置项已移除，恒开）：摘除推迟到离开这个列表时 */
  const autoMarkOnOpen = marksReadOnOpenFor(contentType);
  // 已读按钮左键动作（全局设置「外观 → 视图 → 已读按钮」）：all=全部已读（默认）/ above=可视区域以上
  const markReadAction = useUISettingKey("markReadAction");
  // 社交媒体是第四类内容（与文章 / 图片 / 通知并列），不是文章视图的另一种排布
  const isSocialView = contentType === "social";
  /**
   * 第十五批：通知视图改成**时间线**（15-1 硬边界：只作用于 notification）。
   * 与 `isSocialView` 同一处判断 —— 别的视图一行不动。
   * 形态只有这一种（用户定案：通知视图没有「切回卡片列表」这回事），
   * 设置里能调的只有粒度与折叠行数（15-5）。
   */
  const isNotificationTimeline = contentType === "notification";
  /** 通知视图排布档：timeline（时间轴，默认）/ cards（卡片流） */
  const notificationLayout = useUISettingKey("notificationLayout") ?? "timeline";
  const notificationLayoutOrder: Array<"timeline" | "cards"> = [
    "timeline",
    "cards",
  ];
  /**
   * 实验布局批：文章「缩略图列表」档（带 64×64 缩略图的紧凑行，无悬停浮层）。
   * 常规「Inoreader列表」是另一档（`isArticlePlain`），别混。
   */
  const isArticleRows = contentType === "article" && articleLayout === "rows";
  /** 常规「Inoreader列表」：来源图标 + 加粗标题 + 右侧来源·时间，无缩略图 */
  const isArticlePlain =
    contentType === "article" && articleLayout === "inoreader";
  /** 「正文推入方向 = 向下」：条目栏与正文合为一列，正文接在被点那一行后面（方案 2） */
  const articlePushDirection = useUISettingKey("articlePushDirection");
  const isArticleInline =
    contentType === "article" && articlePushDirection === "down";
  /** 实验布局批：文章相关实验入口的可见性（关闭即隐藏，已选中仍照常渲染） */
  const articleExpVisibility = resolveExperimentalLayoutVisibility({
    experimentalFeaturesEnabled: useUISettingKey("experimentalFeaturesEnabled"),
    experimentalPictureHover: useUISettingKey("experimentalPictureHover"),
    experimentalArticleRows: useUISettingKey("experimentalArticleRows"),
  });
  /**
   * 实验布局批：文章顶栏可切换档位（按实验可见性过滤）。
   * 常规 = 传统三栏 + 列表；缩略图列表仅在对应实验开关打开时进入循环。
   * 只剩一档 → 不渲染切换按钮（由 EntryListHeader 据 order.length>1 判断）。
   */
  const articleLayoutOrder = useMemo<Array<"list" | "inoreader" | "rows">>(() => {
    /* 常规两档永远在：传统三栏 → Inoreader列表（默认顺序按用户点名的那样） */
    const order: Array<"list" | "inoreader" | "rows"> = ["list", "inoreader"];
    /* 实验档：只按开关进循环 —— 关掉就从选择器与顶栏一起消失。
       正用着已停用的档时不再把它塞回来（那是「入口泄漏」），
       保留渲染 + 列表顶部逃生条负责把人带回常规档。 */
    if (articleExpVisibility.articleRows) {
      order.push("rows");
    }
    return order;
  }, [articleExpVisibility.articleRows]);
  /** 实验布局批：正用着已停用的实验档（缩略图列表）——保留渲染，给一条「切回常规」逃生条 */
  const showDisabledExperimentalNotice =
    contentType === "article" &&
    articleLayout === "rows" &&
    !articleExpVisibility.articleRows;

  /** 28-1：顶栏左上角那颗文章档位切换（只有文章视图会拿到它）。
   *  实验布局批：在「可见档位」里循环（传统三栏 → Inoreader列表 → [缩略图列表]）；
   *  实验档仅在对应实验开关打开时进入循环。 */
  const { setArticleLayout } = useUISettingActions();
  const handleToggleArticleLayout = useCallback(() => {
    const idx = Math.max(
      0,
      articleLayoutOrder.findIndex((l) => l === articleLayout),
    );
    const next =
      articleLayoutOrder[(idx + 1) % articleLayoutOrder.length] ?? "list";
    setArticleLayout(next);
  }, [articleLayout, articleLayoutOrder, setArticleLayout]);
  /** 通知视图顶栏：时间轴 ⇄ 卡片流 */
  const handleToggleNotificationLayout = useCallback(() => {
    const idx = Math.max(
      0,
      notificationLayoutOrder.findIndex((l) => l === notificationLayout),
    );
    const next =
      notificationLayoutOrder[(idx + 1) % notificationLayoutOrder.length] ??
      "cards";
    setUISetting("notificationLayout", next);
  }, [notificationLayout, notificationLayoutOrder]);
  const articlePaneFrame = useUISettingKey("articlePaneFrame");
  const articlePaneStyle = articlePaneStyleForFrame(articlePaneFrame);

  const timelineGranularity = resolveTimelineGranularity(
    useUISettingKey("timelineGranularityByView")?.[recordKey],
  );
  /** 26-2：时间基准（发布时间默认 = 现状；抓取时间 = 刷新批次） */
  const timelineTimeBasis = resolveTimelineTimeBasis(
    useUISettingKey("timelineTimeBasisByView")?.[recordKey],
  );
  /** 窄栏自动合一栏（默认开；关掉则始终左右交替） */
  const timelineAutoSingleSide =
    useUISettingKey("timelineSingleSideByView")?.[recordKey] !== false;
  /** 29-1：正文悬停档（默认 false = 现状一字不改） */
  const notificationBodyOnHover =
    useUISettingKey("notificationBodyOnHover") ?? false;
  /**
   * 轴上可选的条目（被吸进小节点的条目不算节点）：时间线组件回报上来，
   * 键盘 j/k、↑/↓ 就用它做吸附顺序 —— 不会选到看不见的条目。
   */
  const [timelineSelectableEntries, setTimelineSelectableEntries] = useState<
    Entry[] | null
  >(null);
  const fetchReadableByView = useUISettingKey("fetchReadableByView");
  const expandLongByView = useUISettingKey("expandLongByView");
  // 推荐视图混排：设置一律继承条目所属类型对应视图的开关，推荐视图自己不加新开关。
  const recommendPictureMultiStack =
    useUISettingKey("pictureMultiStack") !== false;
  const recommendVideoLayout = normalizeVideoLayout(
    useUISettingKey("videoLayout"),
  );
  /** 推荐视图播客/视频卡片头部排布（外观 → 视图 → 推荐）：默认 false = 不放在图片右侧 */
  const recommendMediaInlineHeader =
    useUISettingKey("recommendMediaInlineHeader") === true;
  /**
   * 进视口预载恒开（设置项已移除），并发固定为 5（见 useEntryPrefetch）：
   * 订阅配了阅读模式 / 摘要 / 翻译的条目一出现在列表视口内就后台跑，
   * 点开时命中后端缓存 ⇒ 打开即出。
   */
  // 「缺全文时自动抓取」只在文章类开放（设置里也只为文章渲染这一行）：
  // 实测对社交链接抓回的是 X 未登录落地页，比源内容还差。
  // 这里同时挡住存量设置里可能残留的 social=true。
  const fetchReadableEnabled =
    contentType === "article" && (fetchReadableByView?.[recordKey] ?? false);
  const scrollReadEnabled =
    resolveScrollRead(contentType) || recommendFollowReadDecision;

  // Save/restore scroll position per selection+contentType
  const scrollKey = selectionScrollKey(selection, contentType);

  // Restore scroll position on same-mount key change (e.g., article -> notification)
  // and remount (e.g., returning from picture mode).
  useLayoutEffect(() => {
    if (!isActive) return;

    const saved = entryListScrollPositions.get(scrollKey);
    scrollSurface.scrollTo(saved ?? 0);
    return () => {
      entryListScrollPositions.set(scrollKey, scrollSurface.getScrollTop());
    };
  }, [isActive, scrollKey, scrollSurface]);

  /**
   * 2026-11-30：切回一个「刷新时不在前台」的列表时补一次头部同步。
   *
   * 刷新完成时 `requestEntriesHeadSync` 只并 active 查询；用户在文件夹里看时，
   * 社媒根视图的缓存没有新条目。若这份缓存还在条目列表 staleTime（5 分钟）内，切回来
   * `refetchOnMount` 不重拉，就会一直显示旧列表（用户报「点进文件夹有、点根视图没有」）。
   * 这里按「列表身份」补一次激活同步；去重交给 `entries-head-sync` 里
   * 「同一 stamp 已同步过」的 WeakMap，失败的下次切回来还能重试。
   */
  const activationSyncKey = `${scrollKey}\u0000${effectiveUnreadOnly ? "unread" : "all"}\u0000${filterValue}\u0000${activeViewId ?? ""}\u0000${mutedOnly ? "muted" : ""}`;
  useEffect(() => {
    if (!isActive) return;
    // 文章列表也会走激活同步：entries-head-sync 对文章不做头部并入，只在缓存早于
    // 本次刷新时整窗重取一次（见 syncOneQuery 的 article 分支）。
    void syncEntriesHeadOnActivate(queryClient, contentType);
  }, [activationSyncKey, contentType, isActive]);

  const mainPagesCount = data?.pages.length ?? 0;
  const maybeFetchNextPage = useCallback(() => {
    if (!isActive || !hasNextPage || isFetchingNextPage) return;
    if (shouldWaitForScrollBeforeNextPage(scrollSurface, mainPagesCount)) {
      return;
    }
    if (scrollSurface.getDistanceToBottom() <= 600) {
      fetchNextPage();
    }
  }, [
    fetchNextPage,
    hasNextPage,
    isActive,
    isFetchingNextPage,
    mainPagesCount,
    scrollSurface,
  ]);

  // 选中回调**必须身份稳定**：它作为 prop 传给每一张 EntryListItem，
  // 一变就是几百张卡全量重渲（实测：点一条 = 50 张卡重渲）。
  // 而 onSelectEntry 来自 wouter 路由（点条目就会换路由 → 回调换引用），
  // scrollKey 也可能随视图变，所以用「latest ref」把它们的当前值取出来，
  // 回调本身只依赖 scrollSurface（useMemo 稳定）。
  const onSelectEntryRef = useRef(onSelectEntry);
  onSelectEntryRef.current = onSelectEntry;
  const scrollKeyRef = useRef(scrollKey);
  scrollKeyRef.current = scrollKey;

  const handleSelectEntry = useCallback(
    (entryId: string) => {
      entryListScrollPositions.set(
        scrollKeyRef.current,
        scrollSurface.getScrollTop(),
      );
      /* 合列时正文 pane 插在被点行**下面**：它下面的行会整体下移 paneH。
         记下被点行此刻在视口里的位置，pane 挂载后据此对齐回来 —— 浏览器原生
         anchoring、焦点 scroll-into-view、我们自己的补偿，只要把视口挪走了，
         被点行的位置就会变，这里一并拉回（2026-11-24 用户报「点条目后跑到正文底部」）。 */
      const row = findEntryRowNode(containerRef.current, entryId);
      pinnedRowRef.current = row
        ? { entryId, top: row.getBoundingClientRect().top }
        : null;
      onSelectEntryRef.current(entryId);
    },
    [scrollSurface],
  );

  useEffect(() => {
    if (!isActive) return;

    const handleScroll = () => {
      entryListScrollPositions.set(scrollKey, scrollSurface.getScrollTop());
      maybeFetchNextPage();
    };

    return scrollSurface.subscribe(handleScroll);
  }, [isActive, maybeFetchNextPage, scrollKey, scrollSurface]);

  // Cancel pending translations and reset state when list changes
  useEffect(() => {
    // Cancel any in-flight batch translations
    cancelAllBatchTranslations();
    // Clear translation tracking for new list
    translationSession.current += 1;
    translatedEntries.current.clear();
    // 清空失败冷却，避免跨订阅/内容类型残留（否则 Map 会无界增长，且旧冷却会误伤新列表）
    translationFailedUntil.current.clear();
    pendingTranslation.current.clear();
    pendingDetection.current.clear();
    if (debounceTimer.current) {
      clearTimeout(debounceTimer.current);
      debounceTimer.current = null;
    }
  }, [selection, contentType]);

  useEffect(() => {
    const pendingDetectionEntries = pendingDetection.current;

    return () => {
      translationSession.current += 1;
      pendingDetectionEntries.clear();
      if (debounceTimer.current) {
        clearTimeout(debounceTimer.current);
        debounceTimer.current = null;
      }
    };
  }, []);

  const feedsMap = useMemo(() => {
    const map = new Map<string, Feed>();
    for (const feed of feeds) {
      map.set(feed.id, feed);
    }
    return map;
  }, [feeds]);

  /**
   * 卡片装饰：被整卡模糊的条目**不参与**「滚动/停留自动标已读」——
   * 用户只是把内容滑过去、并没有真的消费，除非主动点进正文，否则不该变成已读。
   * 显式操作（点进详情、手动标已读、批量已读）不受影响。
   */
  const shouldSkipScrollRead = useCallback(
    (entry: Entry) => getEntryCardDecorationState(entry.id) !== "clear",
    [],
  );
  /**
   * 推荐视图「跟随所属视图」：按条目的订阅内容类型解析滚动判定时机；
   * 返回 null 的条目不参与滚动 / 停留自动标已读。
   */
  const resolveEntryScrollTiming = useCallback(
    (entry: Entry): ScrollMarkReadTiming | null => {
      if (!recommendFollowReadDecision) return null;
      const entryView = resolveEntryViewType(feedsMap.get(entry.feedId)?.type);
      return scrollTimingForEntry(contentType, entryView);
    },
    [recommendFollowReadDecision, feedsMap, scrollTimingForEntry, contentType],
  );

  const foldersMap = useMemo(() => {
    const map = new Map<string, Folder>();
    for (const folder of folders) {
      map.set(folder.id, folder);
    }
    return map;
  }, [folders]);

  /* selectFolder 时「自身 + 所有后代文件夹」的 id 集合见 @/lib/folder-tree：
     OPML 多层导入会产生多层文件夹，只按「直接子级」过滤会漏掉孙级文件夹里的订阅，
     表现为「条目栏只显示当前子级下的订阅和数量，不显示孙级的」（用户 2026-11-24 报）。 */

  const { data: generalSettings } = useGeneralSettings();

  /**
   * 22-3：渲染前把「已读但先别消失」的条目插回来。
   *
   * `entries` 来自 `["entries"]` 查询，任何一次重拉（刷新跑完 / 手动刷新 / 重新聚焦）都会把它
   * 换成「服务端此刻的未读列表」—— 那些刚被标已读、但用户还看着的条目就没了。
   * `deferred-removal` 记着它们的本体和原下标，这里按原位插回；没缺失时**引用不变**（不白渲染）。
   * 离开这个列表（`resetKey` 变）时 `useScrollMarkRead` 会清空记账 + 从缓存里摘掉，
   * 于是「换订阅再回来它们才消失」这条语义不变。
   */
  const deferredRemovalVersion = useSyncExternalStore(
    subscribeDeferredRemovals,
    getDeferredRemovalsVersion,
    () => 0,
  );
  // 22-3 deferred-removal 对推荐视图与普通视图一视同仁：「感兴趣 / 不感兴趣」只打标 + 标已读，
  // 条目留在原位显示已读/标记态，切视图或刷新后再按过滤消失，不即时摘出。
  const entries = useMemo(
    () => mergeDeferredRemovals(flattenUniqueEntries(data?.pages)),
    [data, deferredRemovalVersion],
  );

  /**
   * 推荐流照片灯箱画廊：与图片视图同口径，把当前已加载的图片条目按流内顺序交给灯箱，
   * 这样同条目内切到最后一张后，左右箭头能继续切到下一条图片条目。
   */
  const recommendPictureGallery = useMemo<LightboxGalleryItem[]>(() => {
    if (!isMixedView) return [];
    return entries
      .filter((entry) => feedsMap.get(entry.feedId)?.type === "picture")
      .map((entry) => {
        const images = getEntryImages(
          entry.thumbnailUrl ?? undefined,
          entry.content ?? undefined,
          entry.url ?? undefined,
        );
        return { entry, feed: feedsMap.get(entry.feedId), images };
      })
      .filter((item) => item.images.length > 0);
  }, [isMixedView, entries, feedsMap]);

  // 推荐视图混排里的播客单集：进度条 / 播放按钮与播客视图同口径，播放上下文限定为推荐流里的播客条目。
  const podcastProgressMap = usePodcastProgressSnapshot();
  const playPodcastEntry = usePodcastPlayerStore((state) => state.playEntry);
  const setPodcastPlayContext = usePodcastPlayerStore(
    (state) => state.setPlayContext,
  );
  const hasRecommendedPodcast = entries.some(
    (entry) => feedsMap.get(entry.feedId)?.type === "podcast",
  );
  useEffect(() => {
    if (!isMixedView) return;
    const tracks: PodcastTrack[] = [];
    for (const entry of entries) {
      const feed = feedsMap.get(entry.feedId);
      if (feed?.type !== "podcast") continue;
      const track = buildPodcastTrack(entry, feed);
      if (track) tracks.push(track);
    }
    setPodcastPlayContext(tracks);
  }, [isMixedView, entries, feedsMap, setPodcastPlayContext]);
  useEffect(() => {
    if (!isMixedView || !hasRecommendedPodcast) return;
    if (queryClient.getQueryData(["podcastProgress"])) return;
    void queryClient.prefetchQuery({
      queryKey: ["podcastProgress"],
      queryFn: getPodcastProgress,
      staleTime: 30_000,
    });
  }, [isMixedView, hasRecommendedPodcast]);

  /**
   * 「正文推入方向 = 向下」合列（方案 2 · 整列一起滚）的两件事：
   * 1) 点条目后把正文滚进视野并把正文顶部吸到视口顶 —— 用户的期待就是「点完继续往下滚」；
   * 2) 顺手标已读并记 deferred（同 NotificationTimeline 的写法）：内嵌正文
   *    不走 EntryContent 的自动标已读（embedded 时那段被跳过），不补这一步
   *    就会出现「读完了列表里还是未读」。
   */
  const { mutate: markAsRead } = useMarkAsRead();
  const inlineMarkedRef = useRef<string | null>(null);
  /* 只有真接了内联正文（桌面合列）才滚/标已读；移动端仍是列表→详情页，不插手 */
  const inlineActive = isArticleInline && Boolean(renderInlineContent);
  /* 合列虚拟化口径：
     - 桌面：**保持虚拟化**（pane 作为被点行的一部分渲染），虚拟行改用 `top` 定位而不是
       transform —— transform 祖先会让 pane 里 EntryContentHeader 的 sticky 失效；`top`
       定位不建立 fixed/sticky 包含块，sticky 照常。打开正文期间暂停内容位移兜底，
       由 pin-align 负责把被点行对回原位（大位移兜底原本也会丢弃）。
     - 移动端：文档滚动 + 行只有几十像素，沿用非虚拟（content-visibility 渲染跳过）。 */
  const inlineNoVirtual = inlineActive && isMobile;
  /**
   * 虚拟化覆盖「标准文章扁平流」与「社交列表（桌面 + 移动端）」：
   *   - article 内容类型（list / inoreader / rows）走原路径；
   *   - 社交视图动态行高，整份 entries 全挂会卡：桌面与移动端共用同一份
   *     EntryListItem，统一接入同一虚拟容器（桌面走元素滚动、移动端走 window
   *     滚动，由 scrollSurface 决定，无需在此分叉）；
   *   - 通知时间线（吸附分组 + sticky 日期头，见 NotificationTimeline 结构说明）
   *     仍走原路径，一字不动。
   *
   * 这个判定必须早于 `nativeScrollAnchor`：2026-11-25 桌面社媒接入虚拟列表后，
   * 下面那份 11-01 的「非虚拟 → 原生 anchoring」口径没同步改，社媒于是同时
   * 挂着 `overflow-anchor:auto` 又关掉了 JS 补偿 —— 头部并入新条目时行靠
   * `transform: translateY()` 整体平移，Chrome 认不出这种位移，视口就后跳 S 行。
   */
  const useVirtualList =
    !inlineNoVirtual &&
    (contentType === "article" || isSocialView || isAllView);
  /**
   * 虚拟列表（文章 / 社媒）必须 `overflow-anchor:none` + JS 补「头部插入」：
   * 行是按 `estimateSize` 绝对定位的（社媒用 `transform: translateY(start)`），
   * 插入新条目会让所有行整体平移、总高度却可能不变，Chrome 的 anchoring 认不出
   * 这种「垫片内位移」（实测 3 条 148px 估计行 = 下移 444px 且没人补）。
   *
   * 非虚拟列表（通知时间线 / 移动端合列）仍交给浏览器原生 anchoring：
   * 2026-11-01 用户「还是不行」的根因是 JS 兜底拿上一帧的旧锚点坐标，图片/翻译
   * 异步撑高后那串旧坐标被反复拉，整块往下走一段就停住；原生 anchoring 和布局
   * 在同一帧里补偿，不存在这个时间差。
   *
   * 合列（`inlineNoVirtual`）也算非虚拟：点条目时正文 pane 插在被点行下面，下方所有行
   * 整体下移 `paneH`，而 `usePrependScrollAnchor` 的锚点坐标是**点击前**量的、且候选里
   * 常常就是 pane 下面那几行 ⇒ `delta ≈ paneH`，一次 `scrollBy` 把视口甩到正文底部
   * （2026-11-24 用户报「点条目后跑到正文底部」，实测 5/5 复现，栈就在 stabilize）。
   * 这种「正文插入」本来就不该补偿：被点行不动、正文在它下面展开正是想要的。
   */
  const nativeScrollAnchor = !useVirtualList;
  /* 合列插正文后把被点行对回点击前的位置。
     只盯「打开正文后的一小段时间」（`PIN_ALIGN_MS`），且用户一动手（滚轮/触摸/按键）
     立刻收手 —— 之后 pane 里的图片再撑高也不追，否则用户正往下读会被反复拉回。
     为什么不是「补一帧就完」：pane 顶部那条 sticky 标题栏、正文首屏的字体/图片
     落位都要一两帧才稳，实测晚到 ~150ms 才把被点行又推开 56px（用户说的「抖动」）。 */
  useLayoutEffect(() => {
    const pinned = pinnedRowRef.current;
    if (!pinned) return;
    if (!inlineActive || selectedEntryId !== pinned.entryId) return;

    /* 顶栏收起/展开本身会让列表整体上移/下移一截（实测 ~56px），那是预期行为、
       不是抖动。若把它当位移去补，会和顶栏状态互相推拉，变成用户看到的 56px 抖动
       （审查 review-scroll-fix 实测：先补 -56、再补 +56、再补 -56）。
       所以一旦顶栏状态变了，就把基准重设到当前位置、这一帧不补。 */
    let lastHeaderHidden = headerHiddenRef.current;
    const align = () => {
      const row = findEntryRowNode(containerRef.current, pinned.entryId);
      if (!row) return;
      if (headerHiddenRef.current !== lastHeaderHidden) {
        lastHeaderHidden = headerHiddenRef.current;
        /* 只有「正文贴顶」时，顶栏收起/展开是由滚动位置反馈触发的：补它会和顶栏状态
           互相推拉（-56/+56/-56），这时重设基准、不补。点条目时顶栏因重置而展开属于
           正常布局变化，必须补 —— 否则被点行会停在 56px 之外。 */
        if (paneAtTopRef.current) {
          pinned.top = row.getBoundingClientRect().top;
          return;
        }
      }
      const delta = row.getBoundingClientRect().top - pinned.top;
      if (Math.abs(delta) < 0.5) return;
      /* 不设上限：这里要救的正是「视口被甩到正文底部」那种几千像素的位移
         （实测 3462 / 4025 / 5730 / 8265 / 11149px）。范围由「只盯一小段时间 +
         用户动手就停」限定。 */
      scrollSurface.scrollBy(delta);
    };

    let stopped = false;
    let frame = 0;
    const deadline = performance.now() + PIN_ALIGN_MS;
    const stop = () => {
      stopped = true;
      cancelAnimationFrame(frame);
      pinnedRowRef.current = null;
    };
    const step = () => {
      if (stopped) return;
      align();
      if (performance.now() >= deadline) {
        stop();
        return;
      }
      frame = requestAnimationFrame(step);
    };

    align();
    frame = requestAnimationFrame(step);
    /* 用户一动就不再对齐：此刻视口是他自己滚的，再补就是抢方向盘。 */
    const events: (keyof WindowEventMap)[] = [
      "wheel",
      "touchstart",
      "pointerdown",
      "keydown",
    ];
    for (const name of events) {
      window.addEventListener(name, stop, { once: true, passive: true });
    }
    return () => {
      stopped = true;
      cancelAnimationFrame(frame);
      for (const name of events) {
        window.removeEventListener(name, stop);
      }
    };
  }, [inlineActive, scrollSurface, selectedEntryId]);
  /* 移动端列表 TOP 栏的滚动交互（用户 2026-11-24 第 2 条）：
     - 向下滚 → 收起；向上滚 → 出现；回到顶部 → 出现；
     - 打开内联正文后，正文标题栏优先级高于 TOP 栏：正文标题一到顶就把 TOP 收起，
       滚回正文上方（paneTop > 0）时 TOP 再出现。
     自动吸顶那几帧是程序化滚动，用户没动手前不据此判定方向。 */
  const [mobileHeaderHidden, setMobileHeaderHidden] = useState(false);
  headerHiddenRef.current = mobileHeaderHidden;
  /* 卡片正文栏滚到视口顶部后自动铺满宽度，不再留左右各 8px 的空白（用户 2026-11-24）。 */
  const [paneAtTop, setPaneAtTop] = useState(false);
  paneAtTopRef.current = paneAtTop;
  const lastScrollYRef = useRef<number | null>(null);
  /* 点开正文后的自动吸顶会连续写 scrollTop；这段时间不要用「位置」去反推顶栏，
     否则收起/展开又反过来改变可视高度，paneTop 在阈值附近来回抖 → 点击时快速闪烁。 */
  const suppressHeaderToggleUntilRef = useRef(0);
  useEffect(() => {
    suppressHeaderToggleUntilRef.current = performance.now() + 300;
    setMobileHeaderHidden(false);
    setPaneAtTop(false);
    lastScrollYRef.current = null;
  }, [selectedEntryId, isMobile, articlePushDirection, contentType, inlineActive]);
  useEffect(() => {
    const container = containerRef.current;
    const readY = () => (isMobile ? window.scrollY : container?.scrollTop ?? 0);
    let last = readY();
    /* 顶栏收起/展开会改变列表可视高度，浏览器的滚动锚定会回写 scrollTop，
       产生一次方向相反的小滚动，导致顶栏来回抖。切换后 450ms 内只更新基准、不再判定。 */
    let lockUntil = 0;
    const update = () => {
      const y = readY();
      const prev = last;
      last = y;
      /* 「回到列表最顶」的复位必须放在 lockUntil / suppress 早退之前：
         快速向上连滚时每个 dy<-2 都会把 lockUntil 刷新成 now+450，那条「到顶」的
         scroll 事件就会被早退吞掉，paneAtTop 卡在 true —— 正文栏以直角全宽形态挂在
         列表中间（审查 review-scroll-fix 实测可偶现）。到顶与否和方向锁定无关，先判它。 */
      if (y <= 6) {
        setMobileHeaderHidden(false);
        /* 回到列表最顶时正文一定不在视口顶（它排在列表里），必须把「铺满」复位，
           否则从正文下方滚回顶部后 paneAtTop 还停在 true，正文栏会以直角铺满的
           形态挂在列表中间、左右 8px 留白消失（用户 2026-11-24 报的缺口同批发现）。 */
        if (inlineActive) setPaneAtTop(false);
        return;
      }
      if (performance.now() < lockUntil) return;
      if (performance.now() < suppressHeaderToggleUntilRef.current) return;
      if (inlineActive && selectedEntryId) {
        const node = inlineContentRef.current;
        if (node) {
          const paneTop =
            node.getBoundingClientRect().top - scrollSurface.getViewportRect().top;
          /* 滞回：正文略微越过顶（<=2）才收，回落到 14 以上才展开。
             顶栏收起/展开会改变列表可视高度，若用单一阈值，paneTop 会在 0 附近来回抖，
             表现为点击后顶栏快速闪烁。 */
          setPaneAtTop(paneTop <= 2);
          /* 正文还没滚到顶部时，仍按普通列表的方向规则：下滑收起 TOP、上滑恢复。
             正文一旦顶到视口顶（paneTop<=2），TOP 就让位给正文标题栏并保持收起。 */
          if (paneTop <= 2) {
            setMobileHeaderHidden(true);
            return;
          }
        }
      }
      const dy = y - prev;
      if (dy > 2) {
        setMobileHeaderHidden(true);
        lockUntil = performance.now() + 450;
      } else if (dy < -2) {
        setMobileHeaderHidden(false);
        lockUntil = performance.now() + 450;
      }
    };
    update();
    window.addEventListener("scroll", update, { passive: true });
    container?.addEventListener("scroll", update, { passive: true });
    return () => {
      window.removeEventListener("scroll", update);
      container?.removeEventListener("scroll", update);
    };
  }, [isMobile, inlineActive, selectedEntryId, scrollSurface]);
  /* 合列正文接在「被点那一行」的后面（不是列表末尾）：读正文时还能继续往下滚看到
     后续条目；selectedEntryId 唯一 ⇒ 同时只有一条正文，点别的行就是换正文、上一条收起。 */
  const inlinePaneFor = (entryId: string | null) =>
    inlineActive && entryId !== null && entryId === selectedEntryId ? (
      <div
        ref={inlineContentRef}
        data-testid="inline-article-pane"
        className={cn(
          /* 卡片档用 overflow:clip 裁剪内容，不再用 clip-path（用户 2026-11-24 报「卡片档
             角部偶现缺一块」）：
             1) clip-path:inset(0 round 12px) 与 border-radius 是两套独立的圆角，切换贴顶/
                卡片时两者要靠过渡插值保持同步，某些浏览器对 clip-path 的圆角过渡是离散的，
                过渡途中 clip 半径(12) 会大于当时的 border-radius(<12) ⇒ 圆角处的边框被裁掉
                一截，表现为「角缺一块、时有时无」。overflow:clip 的裁剪边缘直接跟随
                border-radius，不存在两套圆角不同步。
             2) overflow:clip 不裁自身 box-shadow，卡片档的 shadow-nf 得以正常显示
                （顺带解决 todo 里记的「card 档 shadow-nf 被 clip-path 裁掉」待观察项）。
             3) overflow:clip 不建立滚动容器，正文里的 position:sticky 标题栏照常吸顶。 */
          "bg-card transition-[margin,width,border-radius] duration-200 ease-out",
          articlePaneStyle === "card"
            ? paneAtTop
              ? "my-0 w-full rounded-none border-t border-border [overflow:clip]"
              : cn(
                  "mx-2 my-2 w-[calc(100%-1rem)] rounded-[12px] [overflow:clip]",
                  articlePaneFrameClasses(articlePaneFrame),
                )
            : "w-full rounded-[12px] [clip-path:inset(0_round_12px)]",
        )}
      >
        {renderInlineContent?.(containerRef, {
          headerStickyTop: mobileHeaderHidden
            ? "top-0"
            : "top-[calc(2.75rem+env(safe-area-inset-top))]",
          paneAtTop,
        })}
      </div>
    ) : null;
  /* 打开正文不再自动把正文吸到顶部（用户 2026-11-24：整块吸过去太抽搐）。
     交给自然滚动：TOP 栏随列表滚走，正文标题滚到视口顶部时由自身的 sticky 自然钉住。 */

  useEffect(() => {
    if (!inlineActive || !selectedEntryId) return;
    if (!autoMarkOnOpen) return;
    if (inlineMarkedRef.current === selectedEntryId) return;
    const index = entries.findIndex((item) => item.id === selectedEntryId);
    const target = index >= 0 ? entries[index] : undefined;
    /* 深链进来时 entries 可能还没到；找不到就先不记账，等列表到位再补标 */
    if (!target) return;
    inlineMarkedRef.current = selectedEntryId;
    if (!target.read) {
      markAsRead({ id: selectedEntryId, read: true, skipInvalidate: true });
      deferEntryRemoval(selectedEntryId, { ...target, read: true }, index);
    }
  }, [inlineActive, selectedEntryId, entries, markAsRead, autoMarkOnOpen]);
  /* 打开合列正文期间暂停「内容位移兜底」：pane 插在被点行下会把下方行整体推高，
     兜底拿到的是点击前的锚点，会按旧坐标 scrollBy 把视口甩到正文底部
     （2026-11-24 用户实测）。这里暂停兜底，初始对齐交给上面的 pin-align effect，
     pane 内部图片撑高只往下长、被点行 top 不变，无需补偿。 */
  useEffect(() => {
    if (!(inlineActive && selectedEntryId)) return;
    anchorStabilizePausedRef.current = true;
    const timer = window.setTimeout(() => {
      anchorStabilizePausedRef.current = false;
    }, PIN_ALIGN_MS + 300);
    return () => {
      window.clearTimeout(timer);
      anchorStabilizePausedRef.current = false;
    };
  }, [inlineActive, selectedEntryId]);

  /**
   * 进视口预载：观察器挂在本列表的滚动容器上（root 与 `scroll-surface` 同一口径，
   * 手机端是文档滚动 ⇒ root=null），条目行带 `data-entry-id`，命中就入队。
   * 判定用的三态口径由 `entry-prefetch-plan` 照抄正文页，读写的位置也全是
   * 正文页会读的地方（单条缓存 / 后端 AI 缓存 / translation-store）。
   */
  useEntryPrefetch({
    entries,
    feedsById: feedsMap,
    context: {
      autoReadability: generalSettings?.autoReadability ?? false,
      autoSummary: aiSettings?.autoSummary ?? false,
      autoTranslate: aiSettings?.autoTranslate ?? false,
      targetLanguage,
    },
    intersectionRoot: scrollSurface.getIntersectionRoot(),
    contentRootRef: containerRef,
    enabled: isActive,
    resetKey: scrollKey,
  });

  /**
   * 54-9：**列表主动翻译**（社交 / 通知视图）。
   *
   * 用户 2026-10-20 原话：「就是要列表主动翻译，只限社交媒体、通知视图……直接在列表就看了」。
   * 54-2 那一版是**只读缓存**（等滚动预载碰巧翻好），用户判为「等于没做」—— 因为列表里
   * 绝大多数条目从来没被预载过，所以一直是原文。
   *
   * 现在本钩子自己发起翻译，但走的仍是**预载那条 warm 通道**（202 立即返回、后端后台翻），
   * 绝不在列表里开 `/ai/translate` SSE（同源 6 条并发，§2.50 实测第 6 条卡 45.6 秒）；
   * 翻好之后按 2.5s 轮询批量读缓存，读到就换到卡片上。
   */
  useListTranslations({
    entries,
    feedsById: feedsMap,
    autoTranslate: aiSettings?.autoTranslate ?? false,
    targetLanguage,
    enabled:
      isActive &&
      (isSocialView || isNotificationTimeline) &&
      (autoTranslate || hasAutoTranslateOverride),
    resetKey: scrollKey,
  });

  // 列表卡片的「AI 摘要」徽章：只读轮询后端摘要状态（不发翻译请求）。
  // 只在这两个视图启用：它们的卡片渲染 AI 摘要徽章（lightbulb）。
  // 文章列表的「摘要」徽标不靠这里 —— 批量翻译流式返回时会带 provider/model
  // 直接写进 translation store，既不额外轮询也不占用 ai_summary_status。
  useListSummaryStatuses({
    entries,
    targetLanguage,
    enabled: isActive && (isSocialView || isNotificationTimeline),
    resetKey: scrollKey,
  });

  // 列表卡片的 AI 质量标签（issue #12 阶段二）：批量只读拉取当前可见条目，未打分不显示。
  useListQualityLabels({
    entries,
    enabled: isActive,
    resetKey: scrollKey,
  });
  // 条目页「一句话摘要」：卡片进视口才按需生成（只读缓存优先，未命中再 warm）。
  // 只在会渲染 EntryBriefLine 的列表形态启用：社交 / 通知 / 文章卡片与列表行；
  // 图片瀑布流、视频网格、文章「紧凑单行」不启用（不渲染，也不该白花模型调用）。
  useListBriefs({
    entries,
    enabled:
      isActive &&
      (aiSettings?.entryBriefEnabled ?? true) &&
      (isSocialView ||
        isNotificationTimeline ||
        isRecommendedFeed ||
        (contentType === "article" && !isArticlePlain)),
    targetLanguage,
    feedsById: feedsMap,
    autoTranslate: aiSettings?.autoTranslate ?? false,
    intersectionRoot: scrollSurface.getIntersectionRoot(),
    contentRootRef: containerRef,
    resetKey: scrollKey,
  });


  // 24-5：右键「标记上方为已读」—— 把这条之上的未读一次标掉。
  // 与菜单里「标为已读」同语义（直接写库、不推迟摘除），上面被标掉的当场消失。
  const { mutate: markManyAsRead } = useMarkManyAsRead();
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

  // 键盘快捷键：j/k 上下篇（选中即已读）、m 已读、s 星标、v 打开原文、Esc 关闭
  // 虚拟列表里选中行可能被卸载，reveal 时先用 virtualizer.scrollToIndex 把它挂回来。
  const virtualListRef = useRef<VirtualizedArticleListState | null>(null);
  /** 通知时间线不是整列虚拟，但段内行块会卸载，跨段 j/k 得先让目标段挂载 */
  const notificationTimelineRef = useRef<NotificationTimelineHandle | null>(null);
  useEntryHotkeys({
    // 通知视图走时间线：吸附顺序 = 轴上的卡片（被吸进小节点的条目不算节点）
    entries: (isNotificationTimeline ? timelineSelectableEntries : null) ?? entries,
    selectedEntryId,
    onSelect: handleSelectEntry,
    onEscape: onCloseEntry,
    enabled: isActive,
    // 15-4：只有时间线视图额外认 ↑/↓（其余视图一行不动，行为零变化）
    arrowKeys: isNotificationTimeline,
    onRevealEntry: (entryId) => {
      const state = virtualListRef.current;
      const virtualizer = state?.windowVirtualizer ?? state?.virtualizer ?? null;
      if (!virtualizer) return notificationTimelineRef.current?.revealEntry(entryId) ?? false;
      const list =
        (isNotificationTimeline ? timelineSelectableEntries : null) ?? entries;
      const index = list.findIndex((entry) => entry.id === entryId);
      if (index < 0) return false;
      virtualizer.scrollToIndex(index, { align: "auto" });
      return true;
    },
  });
  // 列表滚上去以后，右上角浮出「当前序号 / 总数 + 回到顶部」（对齐 Nextflux 的 Indicator）
  const [firstVisibleIndex, setFirstVisibleIndex] = useState(0);
  // 自动刷新在头部并入的新条目数（只在「不在顶端」时累计；回到顶端/点浮标即清零）
  const [newAboveCount, setNewAboveCount] = useState(0);
  const newAboveIdsRef = useRef<Set<string>>(new Set());
  const totalCount = entryCount?.count ?? entries.length;
  const handleIndicatorClick = useCallback(() => {
    newAboveIdsRef.current.clear();
    setNewAboveCount(0);
    scrollToTop();
  }, [scrollToTop]);
  // 用户自己滚回顶端时也要清掉「上方新增 N 条」，否则会一直挂着一个过期的 +N。
  useEffect(() => {
    if (firstVisibleIndex !== 0) return;
    if (newAboveIdsRef.current.size === 0 && newAboveCount === 0) return;
    newAboveIdsRef.current.clear();
    setNewAboveCount(0);
  }, [firstVisibleIndex, newAboveCount]);
  // 当前可视区最后一条的绝对下标（含）。「可视区域以上标为已读」的标记范围是
  // 「从列表顶部到当前屏幕最后一条」——即整屏 + 它上面的，而不是只标屏幕之前那些。
  const [lastVisibleIndex, setLastVisibleIndex] = useState(-1);
  // 可视区域以上标为已读：把滚动时已经滚出屏幕上方的未读条目标掉
  // （firstVisibleIndex = 底部 > 0 的第一行，即上方已滚出屏幕的行数）。
  const handleMarkAboveVisibleRead = useCallback(() => {
    const ids = collectUnreadIdsUpToVisible(entries, lastVisibleIndex);
    if (ids.length === 0) {
      // 没有可标记的条目时给个明确反馈，避免点了按钮毫无反应
      showToast(t("entry.mark_above_visible_no_unread"));
      return;
    }
    markManyAsRead({ ids, read: true });
  }, [entries, lastVisibleIndex, markManyAsRead, t]);
  const virtualList = useVirtualizedArticleList({
    enabled: useVirtualList,
    scrollSurface,
    scrollKey,
    containerRef,
    entries,
    /* 社交卡片变高，按 600px 估；Inoreader 列表是固定 42px 单行档；其余卡片档 148px；
       全部视图混排卡片（图/视频/通知/社媒混杂）变高且无界，首屏按 360px 估，实测回填。 */
    estimateSize: isAllView
      ? 360
      : isSocialView
        ? VIRTUAL_SOCIAL_ESTIMATE_PX
        : isArticlePlain
          ? VIRTUAL_PLAIN_ROW_ESTIMATE_PX
          : undefined,
  });
  // 供键盘 j/k 的 revealEntry 使用（把被虚拟化卸载的选中行滚回来）。
  useEffect(() => {
    virtualListRef.current = virtualList;
  }, [virtualList]);
  useEffect(() => {
    const node = containerRef.current;
    if (!node) return;

    let frame = 0;
    const measure = () => {
      frame = 0;
      const items = node.querySelectorAll<HTMLElement>("[data-entry-id]");
      if (items.length === 0) {
        // 空列表 / 切到空筛选时把序号归零，否则「回到顶部」浮标会残留上一个列表的序号。
        setFirstVisibleIndex((prev) => (prev === 0 ? prev : 0));
        setLastVisibleIndex((prev) => (prev === -1 ? prev : -1));
        return;
      }
      // 移动端（document 滚动）滚动发生在 window 上：容器自身的 scroll 事件永远不触发，
      // 容器 getBoundingClientRect().top 又会随内容同幅上移导致差值恒定 → 必须走 scrollSurface
      // 拿「视口顶」（桌面=容器顶，移动=头部栏底），订阅也由它按 element/document 分别挂。
      const containerTop = scrollSurface.getViewportRect().top;
      // 虚拟列表下 DOM 顺序 ≠ 绝对序号（只挂可视 + overscan 一小段）：优先用行上的
      // data-index（EntryListItem 透传的绝对下标）；非虚拟列表无 data-index 时回退 DOM 顺序。
      const absIndex = (el: HTMLElement, fallback: number) => {
        // 虚拟容器把绝对下标放在外层 [data-index] 上；行本身（ArticlePlainList /
        // ArticleRowsList 的卡片）不带 data-index，需向最近的祖先取。
        const holder = el.closest<HTMLElement>("[data-index]");
        const raw = el.dataset.index ?? holder?.dataset.index;
        const abs = raw != null && raw !== "" ? Number(raw) : NaN;
        return Number.isFinite(abs) ? abs : fallback;
      };
      const viewport = scrollSurface.getViewportRect();
      const viewportHeight = viewport.bottom - containerTop;
      let index = absIndex(items[items.length - 1] as HTMLElement, items.length - 1);
      let lastIndex = absIndex(items[0] as HTMLElement, 0);
      let firstFound = false;
      for (let i = 0; i < items.length; i += 1) {
        const el = items[i];
        if (!el) continue;
        const rect = el.getBoundingClientRect();
        // 第一条「底边仍在视口内」的行 = 上方已滚出屏幕的行数
        if (!firstFound && rect.bottom - containerTop + 8 > 0) {
          index = absIndex(el, i);
          firstFound = true;
        }
        // 最后一条「顶边还没到视口底」的行 = 当前屏幕最后一条（虚拟列表下方的 overscan 行不算）
        if (rect.top - containerTop < viewportHeight) {
          lastIndex = absIndex(el, i);
        }
      }
      setFirstVisibleIndex((prev) => (prev === index ? prev : index));
      setLastVisibleIndex((prev) => (prev === lastIndex ? prev : lastIndex));
    };

    const handleScroll = () => {
      if (frame) return;
      frame = requestAnimationFrame(measure);
    };

    // 桌面订阅容器 scroll，移动端订阅 window scroll（由 scrollSurface 按 kind 分派）。
    const unsubscribe = scrollSurface.subscribe(handleScroll);
    // 窗口尺寸变化（桌面拉伸、移动端旋转、iOS 地址栏收放）不产生 scroll 事件，
    // 但会改变视口高度 → 「当前屏幕最后一条」会变，需要补测一次。
    const handleResize = () => {
      if (frame) return;
      frame = requestAnimationFrame(measure);
    };
    window.addEventListener("resize", handleResize);
    window.addEventListener("orientationchange", handleResize);
    measure();
    return () => {
      unsubscribe();
      window.removeEventListener("resize", handleResize);
      window.removeEventListener("orientationchange", handleResize);
      if (frame) cancelAnimationFrame(frame);
    };
    // 依赖 entries 本身而不只是 entries.length：筛选 / 视图切换后条目数量可能不变（等长），
    // 只盯 length 会漏掉重测，firstVisibleIndex 停在旧值 →「可视区域以上标为已读」会标错范围。
    // entries 是 useMemo 出来的稳定数组（依赖 data / deferredRemovalVersion），只有数据或筛选
    // 真的换了引用才会重建监听，不会每帧重建；切换筛选 / 视图都会换新的 data → 新 entries 引用
    // → 重新测量。
  }, [entries, scrollSurface]);

  // 刷新：按当前选中范围（单个源 / 文件夹内所有源 / 某个视图的所有源）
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
  const [isRefreshing, setIsRefreshing] = useState(false);
  /** 强制拉取前待确认的源数（null = 没有待确认的） */
  const [forcePending, setForcePending] = useState<number | null>(null);
  // 刷新进度（待刷新总数 / 已完成数）：后端刷新状态接口轮询得到，用于按钮里的递减计数
  const [refreshProgress, setRefreshProgress] = useState<{
    total: number;
    completed: number;
  } | null>(null);
  const refreshPollRef = useRef<number | null>(null);

  const stopRefreshPolling = useCallback(() => {
    if (refreshPollRef.current !== null) {
      window.clearInterval(refreshPollRef.current);
      refreshPollRef.current = null;
    }
  }, []);

  useEffect(() => stopRefreshPolling, [stopRefreshPolling]);

  /**
   * 12-10：刷新进度以**全局状态**为准。
   *
   * 原来只有中栏自己点的刷新才会亮进度条 —— 侧栏 / 文件夹 / 视图右键触发的刷新
   * （走的是同一个后端接口）在中栏一点反应都没有，用户以为「联动没生效」。
   * 现在把轮询到的 isRefreshing/进度一起算进来（同一个 queryKey，不多一次请求）。
   */
  const globalRefreshStatus = useRefreshStatus();
  const showRefreshing =
    isRefreshing || Boolean(globalRefreshStatus?.isRefreshing);
  const shownTotal =
    refreshProgress?.total || globalRefreshStatus?.total || 0;
  const shownCompleted =
    refreshProgress?.completed || globalRefreshStatus?.completed || 0;

  const handleRefresh = useCallback(async (force = false, skipConfirm = false) => {
    if (isRefreshing) return;

    let ids: string[] = [];
    if (starredAll) {
      // 全局全部星标：刷新范围是全部订阅（ids 为空即刷新全部）
    } else if (selection.type === "feed") {
      ids = [selection.feedId];
    } else if (selection.type === "folder") {
      // 刷新文件夹时连同所有后代文件夹里的订阅一起刷，别只刷直接子级。
      const folderIds = collectDescendantFolderIds(folders, selection.folderId);
      ids = feeds
        .filter((feed) => feed.folderId && folderIds.has(feed.folderId))
        .map((feed) => feed.id);
    } else if (selection.type === "all") {
      // 推荐视图是混排全类型的全局视图：刷新范围就是全部订阅（不能按 feeds.type 过滤成空集）。
      ids =
        contentType === "recommended" || contentType === "allview"
          ? feeds.map((feed) => feed.id)
          : feeds
              .filter((feed) => (feed.type ?? "article") === contentType)
              .map((feed) => feed.id);
    }
    // 星标视图或算不出范围时刷新全部（ids 为空即刷新全部）

    // 先用本地已知的源数打底，随后由后端进度覆盖（后端只在刷新中返回进度）
    const localTotal = ids.length > 0 ? ids.length : feeds.length;

    // 强制拉取且范围很大（很可能是误选）先确认一次（用户 11-19 的原话要求）
    if (force && !skipConfirm && localTotal > FORCE_REFRESH_CONFIRM_THRESHOLD) {
      setForcePending(localTotal);
      return;
    }

    setIsRefreshing(true);
    setRefreshProgress({ total: localTotal, completed: 0 });
    stopRefreshPolling();

    /**
     * 后端是后台刷新：POST 立刻返回 204，真正「刷完」只能看状态接口。
     * 所以这里不能把 POST 的返回当成结束 —— 否则按钮刚转一下就停（用户看到的「点一下 49 个瞬间完成」）。
     * 结束条件：状态接口报 isRefreshing=false（且我们已经见过它在刷）或兜底超时。
     */
    const startedAt = Date.now();
    let sawRefreshing = false;

    const finishRefresh = () => {
      stopRefreshPolling();
      setIsRefreshing(false);
      setRefreshProgress(null);
      // 58-3：手动刷新也只并头部新条目 —— 整窗重拉会按旧 offset 把用户正读的卡顶出窗口
      void requestEntriesHeadSync(queryClient);
      queryClient.invalidateQueries({ queryKey: ["unreadCounts"] });
      queryClient.invalidateQueries({ queryKey: ["feeds"] });
      queryClient.invalidateQueries({ queryKey: ["entries", "count"] });
      /**
       * 58-3：手动刷新也先等「新增 N 条」；issue #31 起完成反馈统一由 useRefreshReportWatcher
       * 用同一条 keyed Toast 收口（正在刷新 → 刷新完成 / 失败），这里只负责让列表记账
       * 继续跑，好在有新条目时更新顶部「+N」浮标。
       */
      const watch = refreshWatchRef.current;
      watch.active = true;
      if (watch.trigger === null) watch.trigger = "manual";
    };

    const pollRefreshStatus = () => {
      void getRefreshStatus()
        .then((status) => {
          setRefreshProgress((prev) => ({
            total: status.total || prev?.total || localTotal,
            completed: status.completed ?? prev?.completed ?? 0,
          }));

          if (status.isRefreshing) {
            sawRefreshing = true;
            return;
          }
          // 还在「刚触发、后端尚未开始」的空档里就再等一会儿，别一上来就宣布刷完了
          const settled = sawRefreshing || Date.now() - startedAt > REFRESH_START_GRACE_MS;
          if (settled || Date.now() - startedAt > REFRESH_MAX_WAIT_MS) {
            finishRefresh();
          }
        })
        .catch(() => {
          // 进度只是显示用，取不到就保持上一次的值
        });
    };

    pollRefreshStatus();
    refreshPollRef.current = window.setInterval(pollRefreshStatus, 400);

    showKeyedToast(
      REFRESH_TOAST_KEY,
      ids.length > 0
        ? t("entry.refreshing_n_feeds", { count: ids.length })
        : t("entry.refreshing_all"),
    );
    // 立刻拉一次状态，让 watcher 进入 2 秒快轮询，完成时底部 Toast 不用等空闲 5 秒
    queryClient.invalidateQueries({ queryKey: ["refreshStatus"] });

    try {
      if (ids.length > 0) {
        await refreshFeeds(ids, force);
      } else {
        await refreshAllFeeds(force);
      }
      // 「已在刷新中」也会走到这里：那就跟着它在跑的这一轮一起显示进度，不报错
      pollRefreshStatus();
    } catch (err) {
      if (isRefreshInProgress(err)) {
        // 409（已有一轮在跑）：进度轮询已在跑，跟着当前轮次显示即可，不报失败
        return;
      }
      stopRefreshPolling();
      setIsRefreshing(false);
      setRefreshProgress(null);
      showKeyedToast(REFRESH_TOAST_KEY, t("entry.refresh_failed"), {
        tone: "danger",
      });
    }
  }, [
    contentType,
    feeds,
    folders,
    isRefreshing,
    selection,
    starredAll,
    stopRefreshPolling,
    t,
  ]);

  /**
   * 58-3（用户 2026-10-29）：自动刷新拉到新条目时——
   *   ① 列表不在顶部 ⇒ 保持当前这一屏不动（新条目无感叠在前面，见 usePrependScrollAnchor）；
   *   ② 刷新跑完只弹一条 3 秒 Toast「新增 N 条新条目」，点它才滚回顶部看新内容；
   *   ③ 在列表最顶端 ⇒ 直接插进来、不弹 Toast（用户原话）。
   *
   * 记账口径：只认 `trigger === "auto"` 的刷新（手动刷新已有「刷新完成」提示，不重复弹）；
   * ids 用 Set 去重（一轮刷新里 completed 递增会多次重拉，同一条新条目可能被算到两次）。
   */
  const refreshWatchRef = useRef<{
    active: boolean;
    finished: boolean;
    trigger: "manual" | "auto" | null;
    ids: Set<string>;
    timer: number | null;
  }>({
    active: false,
    finished: false,
    trigger: null,
    ids: new Set<string>(),
    timer: null,
  });
  const prevRefreshedAtRef = useRef<string | undefined | null>(null);
  /** DEV 诊断去重：状态签名没变就不打 */
  const refreshStatusLogSigRef = useRef("");

  const showRefreshAddedToast = useCallback(() => {
    const watch = refreshWatchRef.current;
    watch.timer = null;
    const count = watch.ids.size;
    const trigger = watch.trigger;
    // 出过这一条就重新开始记：同一轮里后面的重拉不会把同一条再算一次
    watch.ids.clear();
    watch.active = false;
    watch.finished = false;
    watch.trigger = null;
    // 手动刷新的反馈由 useRefreshReportWatcher 统一用底部单条 Toast 收口，不重复弹
    if (trigger !== "auto" || count <= 0) return;
    showToast(
      t("entry.refresh_new_entries", { count }),
      3000,
      // 用户 2026-10-29：「或者可以点击这个 Toast，它就跳到前面了」——
      // 点它才滚到最顶部；不点 3 秒后自己消失，列表全程不动。
      jumpToTop,
    );
  }, [jumpToTop, t]);

  const scheduleRefreshAddedToast = useCallback(() => {
    const watch = refreshWatchRef.current;
    // 只给自动刷新弹「新增 N 条」：手动刷新统一走 watcher 的单条结果 Toast
    if (watch.trigger !== "auto" || watch.ids.size === 0) return;
    if (watch.timer !== null) window.clearTimeout(watch.timer);
    // 等最后一次重拉落定（刷新中每刷完一个源都会并一次 entries）再报总数
    watch.timer = window.setTimeout(showRefreshAddedToast, 800);
  }, [showRefreshAddedToast]);

  const handleHeadAdditions = useCallback(
    (_headIds: string[], newIds: string[], atTop: boolean) => {
      const watch = refreshWatchRef.current;
      if (!watch.active) return;
      if (atTop) {
        // 在顶端 = 用户本来就在看最新内容，直接插即可，不必再提示条数
        watch.ids.clear();
        newAboveIdsRef.current.clear();
        setNewAboveCount(0);
        if (watch.timer !== null) {
          window.clearTimeout(watch.timer);
          watch.timer = null;
        }
        return;
      }
      // 用 newIds 而不是 headIds：按发布时间排序时，新条目可能夹在两条旧条目之间
      // （实测 3 条新条目里 1 条夹在旧条目后面，只数头部会报「新增 2 条」）。
      for (const id of newIds) {
        watch.ids.add(id);
        newAboveIdsRef.current.add(id);
      }
      setNewAboveCount(newAboveIdsRef.current.size);
      if (watch.finished) scheduleRefreshAddedToast();
    },
    [scheduleRefreshAddedToast],
  );

  // 刷新状态变化：记下「正在自动刷新 / 刚刷新完」两个时刻（前端轮询 15s 一次，
  // 短刷新可能只看到「刚刷新完」这一跳，所以两条都算）。
  useEffect(() => {
    const status = globalRefreshStatus;
    if (!status) return;
    const watch = refreshWatchRef.current;
    const current = status.lastRefreshedAt ?? undefined;

    if (prevRefreshedAtRef.current === null) {
      prevRefreshedAtRef.current = current;
      return;
    }

    if (status.isRefreshing) {
      // 新一轮开始：上一轮如果什么都没加到（或已经出过 Toast），清掉残留记账
      if (!watch.active || watch.finished) {
        watch.ids.clear();
        if (watch.timer !== null) {
          window.clearTimeout(watch.timer);
          watch.timer = null;
        }
      }
      watch.active = true;
      watch.finished = false;
      if (status.trigger) watch.trigger = status.trigger;
    }

    if (prevRefreshedAtRef.current !== current) {
      prevRefreshedAtRef.current = current;
      watch.active = true;
      watch.finished = true;
      if (status.trigger) watch.trigger = status.trigger;
    } else if (watch.active && !watch.finished && !status.isRefreshing) {
      // 只看到结束（轮询错过了「刷新中」那一跳）
      watch.finished = true;
    }

    if (watch.active && watch.finished) scheduleRefreshAddedToast();

    if (import.meta.env.DEV && import.meta.env.MODE !== "test") {
      // 只在「开始/结束/切轮次」这些状态跳变时打，不跟每 2 秒的 completed 刷屏
      const signature = `${Boolean(status.isRefreshing)}|${status.trigger ?? ""}|${status.lastRefreshedAt ?? ""}|${watch.active}|${watch.finished}`;
      if (signature !== refreshStatusLogSigRef.current) {
        refreshStatusLogSigRef.current = signature;
        console.log("[krss-refresh] status", {
          isRefreshing: Boolean(status.isRefreshing),
          trigger: status.trigger ?? null,
          lastRefreshedAt: status.lastRefreshedAt ?? null,
          completed: status.completed ?? null,
          active: watch.active,
          finished: watch.finished,
          newIds: watch.ids.size,
        });
      }
    }
  }, [globalRefreshStatus, scheduleRefreshAddedToast]);

  // 换列表（订阅 / 视图 / 已读筛选）时清账，别把上一个列表的新条目算进来
  useEffect(() => {
    const watch = refreshWatchRef.current;
    watch.active = false;
    watch.finished = false;
    watch.trigger = null;
    watch.ids.clear();
    if (watch.timer !== null) {
      window.clearTimeout(watch.timer);
      watch.timer = null;
    }
  }, [scrollKey, effectiveUnreadOnly]);

  useEffect(
    () => () => {
      const watch = refreshWatchRef.current;
      if (watch.timer !== null) window.clearTimeout(watch.timer);
    },
    [],
  );

  usePrependScrollAnchor({
    surface: scrollSurface,
    contentRootRef: containerRef,
    entries,
    // 保存筛选视图（activeViewId）切换时列表作用域不变、scrollKey 也不变，
    // 必须把它并进 resetKey，让换视图也当成「换了个列表」重置锚点。
    resetKey: `${scrollKey}\u0000${effectiveUnreadOnly}\u0000${activeViewId ?? ""}`,
    enabled: isActive,
    pausedRef: anchorStabilizePausedRef,
    // 虚拟列表（文章 / 社媒）由 JS 补这一次头部插入；非虚拟列表交给浏览器原生 anchoring
    // （有原生 anchoring 时 JS 再补一次会重复/打架，2026-11-01 复测「还是不行」）。
    compensate: !nativeScrollAnchor,
    // 社媒虚拟行随滚动持续测量/换行，跨帧锁定会把正常滚动拖回去，只补 prepend 这一次。
    holdAnchor: !isSocialView,
    onHeadAdditions: handleHeadAdditions,
  });

  const { endPaddingHeight: scrollReadEndPaddingHeight } = useScrollMarkRead({
    surface: scrollSurface,
    contentRootRef: containerRef,
    entries,
    enabled: scrollReadEnabled && isActive,
    unreadOnly: effectiveUnreadOnly,
    hasNextPage: Boolean(hasNextPage),
    // 5a：保存筛选视图（activeViewId）切换不改变 selection/contentType/scrollKey，
    // 之前 resetKey 不含它 ⇒ 切视图不触发 flush，滚动标掉的已读条目留在旧视图缓存里
    // （叠加条目列表 staleTime 5 分钟不重拉，切回来还在）。把 activeViewId 并入 resetKey，
    // 切视图即 flush：把本段记的待摘 id 从 unreadOnly 缓存里摘掉，回来就看不到了。
    resetKey: `${scrollKey}\u0000${effectiveUnreadOnly}\u0000${scrollReadEnabled}\u0000${recommendFollowReadDecision ? "follow" : ""}\u0000${activeViewId ?? ""}`,
    // 已读判定按当前视图本身解析（推荐视图有自己的 readDecisionByView.recommended，
    // 不能走 recordKey=article 的继承口径）；「跟随所属视图」时按条目解析各自时机
    timing: scrollReadTimingFor(contentType),
    entryTiming: recommendFollowReadDecision
      ? resolveEntryScrollTiming
      : undefined,
    deferRemoval: true,
    shouldSkipEntry: shouldSkipScrollRead,
  });

  useEffect(() => {
    maybeFetchNextPage();
  }, [entries.length, maybeFetchNextPage]);

  // Function to trigger batch translation for pending entries
  const triggerBatchTranslation = useCallback(() => {
    if (pendingTranslation.current.size === 0) return;

    const articlesToTranslate = Array.from(pendingTranslation.current.values())
      .filter((entry) => !translatedEntries.current.has(entry.id))
      .map((entry) => ({
        id: entry.id,
        title: entry.title || "",
        summary: entry.content ? stripHtml(entry.content).slice(0, 200) : null,
      }));

    // Mark as translated to prevent re-translating
    for (const article of articlesToTranslate) {
      translatedEntries.current.add(article.id);
    }

    pendingTranslation.current.clear();

    if (articlesToTranslate.length > 0) {
      // REQ3：送出去就先把这批的「摘要」标成翻译中
      for (const article of articlesToTranslate) {
        translationActions.setStatus(article.id, targetLanguage, {
          summary: { state: "translating" },
        });
      }
      const settleSummaryStatus = (errorMsg?: string) => {
        for (const article of articlesToTranslate) {
          const cached = translationActions.get(article.id, targetLanguage);
          const prevSummary = translationActions.getStatus?.(
            article.id,
            targetLanguage,
          )?.summary;
          if (!cached?.title && !cached?.summary) {
            translationFailedUntil.current.set(
              `${article.id}:${targetLanguage}`,
              Date.now() + TRANSLATION_FAIL_COOLDOWN_MS,
            );
            translatedEntries.current.delete(article.id);
            translationActions.setStatus(article.id, targetLanguage, {
              summary: { state: "failed", error: errorMsg },
            });
          } else {
            translationFailedUntil.current.delete(`${article.id}:${targetLanguage}`);
            // 保留流式结果写入的 provider/model，只把状态收尾成 done
            translationActions.setStatus(article.id, targetLanguage, {
              summary: { ...prevSummary, state: "done" },
            });
          }
        }
      };
      translateArticlesBatch(articlesToTranslate, targetLanguage).then(
        () => settleSummaryStatus(),
        (error: unknown) => {
          // 取消（abort）不算失败：不写失败态，等新批次接管
          if (error instanceof Error && error.name === "AbortError") return;
          // REQ3：摘要翻译失败时把具体错误存进状态，列表悬浮可见（与正文翻译失败同口径）
          const msg =
            error instanceof Error
              ? error.message
              : typeof error === "string"
                ? error
                : undefined;
          settleSummaryStatus(msg);
        },
      );
    }
  }, [targetLanguage]);

  const queueEntryForTranslation = useCallback(
    (entry: Entry) => {
      pendingTranslation.current.set(entry.id, entry);

      if (debounceTimer.current) {
        clearTimeout(debounceTimer.current);
      }
      debounceTimer.current = setTimeout(triggerBatchTranslation, 500);
    },
    [triggerBatchTranslation],
  );

  // Schedule entry for translation when visible
  const scheduleTranslation = useCallback(
    (entry: Entry) => {
      if (!isAutoTranslateEnabled(entry)) return;
      // 失败冷却：同一条目在同一目标语言下失败后，冷却期内不再重排队，
      // 避免每次 entries 变化/滚动都重新发起批量翻译（失败重试风暴）。
      // 必须在 has(entry.id) 判断之前做：失败时已把 id 从 translatedEntries 删除，
      // 若放在 has 分支内会永远进不去，冷却就成了死代码。
      const failKey = `${entry.id}:${targetLanguage}`;
      const failedUntil = translationFailedUntil.current.get(failKey);
      if (failedUntil && Date.now() < failedUntil) return;
      if (failedUntil) translationFailedUntil.current.delete(failKey);
      if (translatedEntries.current.has(entry.id)) {
        // Verify against store: if marked but no actual translation, allow retry
        const cached = translationActions.get(entry.id, targetLanguage);
        if (cached?.title || cached?.summary) return;
        translatedEntries.current.delete(entry.id);
      }
      // Skip if user manually disabled translation for this article
      if (translationActions.isDisabled(entry.id)) return;

      if (
        pendingTranslation.current.has(entry.id) ||
        pendingDetection.current.has(entry.id)
      ) {
        return;
      }

      const summary = entry.content
        ? stripHtml(entry.content).slice(0, 200)
        : null;
      const session = translationSession.current;
      pendingDetection.current.add(entry.id);

      /**
       * 54-10（用户 2026-10-20 报「标题没翻 / 社媒视图多出一行标题」的根因之一）：
       * 这里原来用 `needsTranslation`（「这条要不要翻**正文**」），正文是中文就整体
       * 返回 false ⇒ **英文标题永远不翻**。而列表里标题与正文是两个独立字段，
       * 语言可以不一样（社交帖常见「中文正文 + 英文标题」）。
       * 改成逐字段判定（`needsListTranslation`）：标题或摘要任一是外文就来翻。
       */
      void needsListTranslationAsync(entry.title || "", summary, targetLanguage)
        .then((shouldTranslate) => {
          if (translationSession.current !== session) return;

          if (!shouldTranslate) {
            translatedEntries.current.add(entry.id);
            return;
          }

          queueEntryForTranslation(entry);
        })
        .catch(() => {
          if (translationSession.current !== session) return;
          queueEntryForTranslation(entry);
        })
        .finally(() => {
          if (translationSession.current === session) {
            pendingDetection.current.delete(entry.id);
          }
        });
    },
    [isAutoTranslateEnabled, targetLanguage, queueEntryForTranslation],
  );

  // Trigger translation for real visible items and selected entry
  useEffect(() => {
    if ((!autoTranslate && !hasAutoTranslateOverride) || !isActive) return;

    const node = containerRef.current;
    if (!node || typeof IntersectionObserver === "undefined") {
      for (const entry of entries.slice(0, 20)) {
        scheduleTranslation(entry);
      }
      return;
    }

    const observer = new IntersectionObserver(
      (items) => {
        for (const item of items) {
          if (!item.isIntersecting) continue;

          const index = Number((item.target as HTMLElement).dataset.index);
          const entry = entries[index];
          if (entry) {
            scheduleTranslation(entry);
          }
        }
      },
      {
        root: scrollSurface.getIntersectionRoot(),
        rootMargin: "200px 0px",
      },
    );

    for (const item of node.querySelectorAll<HTMLElement>("[data-index]")) {
      observer.observe(item);
    }

    if (selectedEntryId) {
      const selectedEntry = entries.find((e) => e.id === selectedEntryId);
      if (selectedEntry) {
        scheduleTranslation(selectedEntry);
      }
    }

    return () => {
      observer.disconnect();
    };
  }, [
    entries,
    autoTranslate,
    hasAutoTranslateOverride,
    isActive,
    scheduleTranslation,
    scrollSurface,
    selectedEntryId,
  ]);

  const title = useMemo(() => {
    switch (selection.type) {
      case "all":
        switch (contentType) {
          case "picture":
            return t("entry_list.all_pictures");
          case "notification":
            return t("entry_list.all_notifications");
          case "social":
            return t("entry_list.all_social");
          case "recommended":
            return t("content_type.recommended");
          case "allview":
            return t("content_type.allview");
          default:
            return t("entry_list.all_articles");
        }
      case "feed":
        return feedsMap.get(selection.feedId)?.title || t("entry_list.feed");
      case "folder":
        return (
          foldersMap.get(selection.folderId)?.name || t("entry_list.folder")
        );
      case "favorites":
        return t("favorites.title");
    }
  }, [selection, contentType, feedsMap, foldersMap, t]);

  // Calculate unread count from API data (not from loaded entries)
  const unreadCount = useMemo(() => {
    // 从推荐视图点进星标时 contentType 仍是 recommended，但列表已是普通星标列表，
    // 必须先走星标自己的未读计数（审查 P2-3：此前被推荐分支拦成 0，按钮不出现）。
    if (mutedOnly) {
      return mutedUnreadCountData?.count ?? 0;
    }
    if (starred) {
      return starredUnreadCountData?.count ?? 0;
    }
    // 推荐视图：列表头上的「未读数」恒取未读候选口径（candidateTotal，已按当前订阅/文件夹过滤），
    // 不能拿 entryCount.count —— 关闭「只看未读」时它是 7 天窗未读+已读总数。
    if (contentType === "recommended") {
      if (selection.type === "favorites") {
        return 0;
      }
      return recommendation?.candidateTotal ?? 0;
    }
    if (!unreadCounts) return 0;
    const counts = unreadCounts.counts;
    switch (selection.type) {
      case "all":
        // Sum all feeds' unread counts, filtered by contentType（全部视图 = 不限类型，求和全部）
        return feeds
          .filter((f) => (contentType === "allview" ? true : f.type === contentType))
          .reduce((sum, f) => sum + (counts[f.id] ?? 0), 0);
      case "feed":
        return counts[selection.feedId] ?? 0;
      case "folder":
        // 该文件夹自身 + 所有后代文件夹里的订阅未读之和（含孙级，用户 2026-11-24 报）。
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
    starred,
    feeds,
    folders,
    contentType,
    recommendation,
    starredUnreadCountData,
    mutedOnly,
    mutedUnreadCountData,
  ]);

  // filterValue 见文件上方，用于请求参数与标题判断
  // 「已静音」是回看视图：标题跟着变，并给一行说明（这条视图里看到的不是新内容，而是被规则收起来的）
  const headerTitle =
    mutedOnly
      ? t("entry_filter.muted")
      : activeViewId && activeViewName
        ? activeViewName
        : title;
  // 保存筛选视图（activeViewId）不再显示那行「正在使用保存的筛选视图」副标题（用户 2026-11-23：
  // 智能文件夹升级后，这条提示多余要去掉）；「已静音」回看视图的说明保留。
  const headerSubtitle = mutedOnly
    ? t("automation.muted_view_hint")
    : undefined;

  /**
   * 页面内「选择条目」模式：给每条列表项前面加一颗复选框。
   * 非选择模式下 SelectableEntryRow 直接返回 children，列表形态零变化。
   */
  const withEntrySelection = (
    entry: Entry,
    node: ReactNode,
    variant: "card" | "row" = "card",
  ) => (
    <SelectableEntryRow
      entry={entry}
      checkboxClassName={
        variant === "row" ? "ml-1 self-center" : "ml-1.5 mt-3"
      }
    >
      {node}
    </SelectableEntryRow>
  );

  /** 推荐视图混排行：单条 ErrorBoundary 兜底 + 选择态 / 移动端滑动包裹。 */
  const renderRecommendRow = (entry: Entry, index: number, isVirtual: boolean) => {
    const feed = feedsMap.get(entry.feedId);
    const savedProgress = podcastProgressMap?.[entry.id];
    const card = (
      <ErrorBoundary
        resetKey={entry.id}
        context={`entry:${entry.id}`}
        fallback={(error, reset) => (
          <EntryRowErrorFallback error={error} onRetry={reset} />
        )}
      >
        <RecommendEntryCard
          entry={entry}
          feed={feed}
          isSelected={entry.id === selectedEntryId}
          onSelectEntry={handleSelectEntry}
          onSelectFeedFromEntry={onSelectFeedFromEntry}
          onMarkAboveEntry={handleMarkAboveEntry}
          onLongPress={handleEntryLongPress}
          isMobile={isMobile}
          showFeedback={isRecommendedView}
          mixedView={isAllView ? "allview" : "recommended"}
          articleExpandLong={expandLongByView?.article ?? false}
          socialExpandLong={expandLongByView?.social ?? false}
          pictureMultiStack={recommendPictureMultiStack}
          pictureGallery={recommendPictureGallery}
          videoLayout={recommendVideoLayout}
          mediaInlineHeader={recommendMediaInlineHeader}
          autoTranslate={autoTranslate}
          targetLanguage={targetLanguage}
          fetchReadable={fetchReadableEnabled}
          feedUnreadCount={unreadCounts?.counts?.[entry.feedId]}
          notificationTimeBasis={timelineTimeBasis}
          podcastProgress={
            savedProgress
              ? {
                  position: savedProgress.position,
                  duration: savedProgress.duration,
                  completed:
                    savedProgress.duration > 0 &&
                    (savedProgress.position >= savedProgress.duration - 5 ||
                      savedProgress.position / savedProgress.duration >= 0.98),
                }
              : undefined
          }
          onPodcastPlay={(podcastEntry, podcastFeed) => {
            playPodcastEntry(podcastEntry, podcastFeed ?? feed ?? null);
          }}
        />
      </ErrorBoundary>
    );
    const wrapped =
      isMobile && (isSocialView || (feed?.type ?? "article") !== "picture")
        ? withEntrySelection(
            entry,
            <MobileSwipeEntryRow entry={entry}>{card}</MobileSwipeEntryRow>,
          )
        : withEntrySelection(entry, card);
    if (isVirtual) {
      // VirtualRow 只提供 data-index 与定位样式，不带混排流原有的居中限宽外壳；
      // 这里补回同一层 mx-auto max-w-[clamp(45ch,60vw,65ch)]，保证全部视图（虚拟）
      // 与推荐视图（非虚拟）卡片宽度、行长完全一致；不再叠 data-index 避免与 VirtualRow 重复。
      return (
        <Fragment key={entry.id}>
          <div className="mx-auto w-full max-w-[clamp(45ch,60vw,65ch)]">
            {wrapped}
          </div>
          {inlinePaneFor(entry.id)}
        </Fragment>
      );
    }
    return (
      <Fragment key={entry.id}>
        <div
          data-index={index}
          data-recommend-kind={feed?.type ?? "article"}
          className="mx-auto w-full max-w-[clamp(45ch,60vw,65ch)]"
        >
          {wrapped}
        </div>
        {inlinePaneFor(entry.id)}
      </Fragment>
    );
  };

  return (
    <VideoScrollRootContext.Provider value={videoScrollRoot}>
    <div
      ref={listWrapperRef}
      className={cn(
        usesDocumentScroll
          ? "entry-list-document relative min-h-[var(--app-dvh)]"
          : "relative flex h-full flex-col",
      )}
    >
      <MobilePullToRefresh
        enabled={Boolean(isMobile && isActive)}
        isRefreshing={isRecommendedFeed ? isRankingRefreshing : showRefreshing}
        onRefresh={isRecommendedFeed ? handleRefreshRanking : handleRefresh}
        progressTotal={isRecommendedFeed ? 0 : showRefreshing ? shownTotal : 0}
        progressCompleted={isRecommendedFeed ? 0 : shownCompleted}
      />
      <MobileDocumentHeader
        enabled={usesDocumentScroll}
        headerRef={headerRef}
        testId="entry-list-header"
        hidden={mobileHeaderHidden}
      >
        <EntryListHeader
          hidden={
            !isMobile &&
            mobileHeaderHidden &&
            articleLayout === "inoreader" &&
            inlineActive &&
            Boolean(selectedEntryId)
          }
          title={headerTitle}
          titleHint={recommendedHint}
          subtitle={headerSubtitle}
          onBackFromFeedJump={feedJumpBackHref ? onBackFromFeedJump : undefined}
          unreadCount={
            activeViewId && !mutedOnly && !starred
              ? (viewUnreadCount ?? unreadCount)
              : unreadCount
          }
          unreadOnly={effectiveUnreadOnly}
          /* 58-1：星标视图不显示「只看未读」切换（用户 2026-10-29） */
          showUnreadToggle={!starred}
          onToggleUnreadOnly={onToggleUnreadOnly}
          onMarkAllRead={onMarkAllRead}
          onMarkAboveVisibleRead={handleMarkAboveVisibleRead}
          markReadAction={markReadAction}
          onRefresh={isRecommendedFeed ? handleRefreshRanking : handleRefresh}
          refreshKind={isRecommendedFeed ? "ranking" : "feeds"}
          onForceRefresh={() => void handleRefresh(true)}
          starredViewOnly={starred ? !starredAll : undefined}
          onToggleStarredViewOnly={
            starred && !isRecommendedView
              ? onToggleStarredViewOnly
              : undefined
          }
          starredActive={starred}
          starredCount={starredBadgeCount}
          onToggleStarred={onToggleStarred}
          isRefreshing={isRecommendedFeed ? isRankingRefreshing : showRefreshing}
          refreshTotal={isRecommendedFeed ? 0 : shownTotal}
          refreshCompleted={isRecommendedFeed ? 0 : shownCompleted}
          refreshStatus={globalRefreshStatus}
          scrollToTopScope="entrylist"
          isMobile={isMobile}
          onMenuClick={handleMenuClick}
          isTablet={isTablet}
          selectedEntryIds={selectedEntryId ? [selectedEntryId] : []}
          articleLayout={contentType === "article" ? articleLayout : undefined}
          articleLayoutOrder={
            contentType === "article" ? articleLayoutOrder : undefined
          }
          onToggleArticleLayout={
            contentType === "article" ? handleToggleArticleLayout : undefined
          }
          notificationLayout={
            contentType === "notification" ? notificationLayout : undefined
          }
          notificationLayoutOrder={
            contentType === "notification" ? notificationLayoutOrder : undefined
          }
          onToggleNotificationLayout={
            contentType === "notification"
              ? handleToggleNotificationLayout
              : undefined
          }
          onToggleSidebar={onToggleSidebar}
          sidebarVisible={sidebarVisible}
          onSearchClick={onSearchClick}
          entryView={contentType}
        />

        <AlertDialog>
          <Button className="hidden" aria-hidden />
          <AlertDialog.Backdrop
            isOpen={forcePending !== null}
            onOpenChange={(open) => !open && setForcePending(null)}
          >
            <AlertDialog.Container>
              <AlertDialog.Dialog className="max-w-md">
                <AlertDialog.Header>
                  <AlertDialog.Heading>
                    {t("entry.force_confirm_title", { count: forcePending ?? 0 })}
                  </AlertDialog.Heading>
                </AlertDialog.Header>
                <AlertDialog.Body>
                  <div className="text-sm text-muted-foreground">
                    {t("entry.force_confirm_description")}
                  </div>
                </AlertDialog.Body>
                <AlertDialog.Footer>
                  <Button
                    size="sm"
                    variant="ghost"
                    onPress={() => setForcePending(null)}
                  >
                    {t("actions.cancel")}
                  </Button>
                  <Button
                    size="sm"
                    variant="primary"
                    onPress={() => {
                      setForcePending(null);
                      void handleRefresh(true, true);
                    }}
                  >
                    {t("entry.force_refresh")}
                  </Button>
                </AlertDialog.Footer>
                <AlertDialog.CloseTrigger />
              </AlertDialog.Dialog>
            </AlertDialog.Container>
          </AlertDialog.Backdrop>
        </AlertDialog>
      </MobileDocumentHeader>

      {/* 「当前序号 + 回到顶部」浮标（对齐 Nextflux 的 Indicator） */}
      {firstVisibleIndex > 0 && (
        <button
          type="button"
          onClick={handleIndicatorClick}
          title={t("entry_list.back_to_top")}
          className="nf-enter absolute right-3 top-14 z-20 flex cursor-pointer select-none items-center gap-1 rounded-full bg-overlay/70 px-2 py-1 font-mono text-xs font-medium text-muted-foreground shadow-nf backdrop-blur-2xl transition-colors duration-200 hover:text-foreground"
        >
          {newAboveCount > 0 ? (
            <span
              data-slot="new-above-count"
              className="rounded-full bg-primary px-1 text-[0.625rem] font-semibold leading-4 text-primary-foreground"
            >
              +{newAboveCount}
            </span>
          ) : null}
          <span>{firstVisibleIndex}</span>
          <span className="text-[0.6875rem] opacity-50">/{totalCount}</span>
          <ArrowUp className="size-3 opacity-60" strokeWidth={3} />
        </button>
      )}

      <div
        className={cn(
          usesDocumentScroll
            ? "min-h-[calc(var(--app-dvh)-3.5rem)]"
            : "relative min-h-0 flex-1 overflow-hidden",
        )}
      >
        <div
          ref={containerRef}
          data-testid="entry-list-viewport"
          /**
           * 40-2：通知视图下「点空白处收起所有展开容器」。
           * 挂在这个滚动视口上（而不是时间线根）是因为卡片列宽 `clamp(45ch,60vw,65ch)`
           * 是居中的，自动展开时卡片把这一列占满 —— 用户点的「空白」是**列表列两侧的留白**，
           * 那部分在时间线根元素之外，事件到不了它。
           * 命中判定放在时间线那边（它才知道哪些元素算「卡片」）。
           */
          onClickCapture={(event) => {
            if (!isNotificationTimeline) return;
            const target = event.target as HTMLElement | null;
            // 落在时间线行 / 卡片 / 展开容器上 → 是点条目，不是点空白
            if (
              target?.closest(
                "[data-timeline-card], [data-timeline-row], [data-timeline-full]",
              )
            ) {
              return;
            }
            // 底部「全部标记为已读」等自身可点的元素，别当成空白
            if (target?.closest("button, a, [role=\"button\"]")) return;
            // 事件要**直接派发在时间线根上**：自定义事件不会向下传播，
            // 从视口派发的话时间线根（监听方）收不到。
            const timelineRoot = event.currentTarget.querySelector(
              "[data-testid=\"notification-timeline\"]",
            );
            timelineRoot?.dispatchEvent(
              new CustomEvent(COLLAPSE_ALL_EVENT),
            );
          }}
          className={cn(
            "w-full rounded-[inherit]",
            usesDocumentScroll ? "overflow-x-visible" : "overflow-x-hidden",
            // 非虚拟列表时交给浏览器自己的 scroll anchoring：它和布局在同一帧里补偿，
            // 不会出现「先被推走一秒、再被 JS 拉回」的跳（旧 JS 兜底还会用过期锚点乱拉）。
            // 虚拟化文章列表仍然是 none + usePrependScrollAnchor 的 JS 补偿。
            usesDocumentScroll
              ? cn("overflow-y-visible", nativeScrollAnchor ? "[overflow-anchor:auto]" : "[overflow-anchor:none]")
              : cn(
                  "h-full overflow-y-auto overscroll-y-contain",
                  nativeScrollAnchor ? "[overflow-anchor:auto]" : "[overflow-anchor:none]",
                ),
          )}
        >
          {showDisabledExperimentalNotice && (
            <div className="mx-4 mt-3 flex items-center justify-between gap-3 rounded-lg border border-amber-500/30 bg-amber-500/10 px-3 py-2 text-sm text-amber-700 dark:text-amber-300">
              <span>{t("appearance_view.experimental_disabled_hint")}</span>
              <button
                type="button"
                onClick={() => setArticleLayout("list")}
                className="shrink-0 rounded-md px-2 py-1 font-medium underline underline-offset-2 hover:bg-amber-500/15"
              >
                {t("appearance_view.switch_to_regular")}
              </button>
            </div>
          )}
          {isLoading ? (
            <EntryListSkeleton />
          ) : entries.length === 0 ? (
            <div className="flex h-full w-full flex-col">
              <div className="min-h-0 flex-1">
                <EntryListEmpty
                  documentScroll={usesDocumentScroll}
                  message={t(EMPTY_STATE_MESSAGE_KEYS[contentType])}
                />
              </div>
              {!mutedOnly && foldedCount > 0 && (
                <FoldedEntriesFooter
                  count={foldedCount}
                  open={foldedOpen}
                  onToggle={() => setFoldedOpen((value) => !value)}
                  entries={foldedEntries}
                  loading={foldedLoading}
                  feeds={feedsMap}
                  selectedEntryId={selectedEntryId}
                  onSelectEntry={handleSelectEntry}
                />
              )}
            </div>
          ) : (
            <div
              className="w-full"
            >
              {/* 底部留白由外层布局承担（移动端 Tab 栏 padding / 桌面无悬浮胶囊），此处不再叠加 */}
              {isNotificationTimeline ? (
                notificationLayout === "cards" ? (
                  <NotificationCards
                    entries={entries}
                    feeds={feedsMap}
                    unreadCounts={unreadCounts?.counts}
                    selectedEntryId={selectedEntryId}
                    onSelectEntry={handleSelectEntry}
                    onMarkAboveEntry={handleMarkAboveEntry}
                    onCloseEntry={onCloseEntry}
                    granularity={timelineGranularity}
                    timeBasis={timelineTimeBasis}
                    autoSingleSide={timelineAutoSingleSide}
                    bodyOnHover={notificationBodyOnHover}
                    autoTranslate={autoTranslate}
                    targetLanguage={targetLanguage}
                    onSelectableEntriesChange={setTimelineSelectableEntries}
                    onSelectFeedFromEntry={onSelectFeedFromEntry}
                  />
                ) : (
                  <NotificationTimeline
                    entries={entries}
                    feeds={feedsMap}
                    unreadCounts={unreadCounts?.counts}
                    selectedEntryId={selectedEntryId}
                    onSelectEntry={handleSelectEntry}
                    onMarkAboveEntry={handleMarkAboveEntry}
                    onCloseEntry={onCloseEntry}
                    granularity={timelineGranularity}
                    timeBasis={timelineTimeBasis}
                    autoSingleSide={timelineAutoSingleSide}
                    bodyOnHover={notificationBodyOnHover}
                    autoTranslate={autoTranslate}
                    targetLanguage={targetLanguage}
                    onSelectableEntriesChange={setTimelineSelectableEntries}
                    onSelectFeedFromEntry={onSelectFeedFromEntry}
                    handleRef={notificationTimelineRef}
                  />
                )
              ) : isMixedView ? (
                /* 推荐 / 全部视图混排：按条目所属类型用各自视图的原生卡片
                   （社媒/文章卡、照片叠卡、视频、紧凑通知、播客行），点击条目再按所属类型打开详情。 */
                <div
                  className="w-full py-1"
                  data-testid="recommend-mixed-stream"
                >
                  {useVirtualList ? (
                    /* 全部视图承载无界全量条目：接整列虚拟容器，只挂可视行 + overscan，
                       行高由 VirtualRow 实测回填（与文章 / 社媒同一条虚拟化路径）。 */
                    <VirtualizedArticleList
                      virtualList={virtualList}
                      entries={entries}
                      disableTransform={inlineActive}
                      renderItem={(entry, index) =>
                        renderRecommendRow(entry, index, true)
                      }
                    />
                  ) : (
                    entries.map((entry, index) =>
                      renderRecommendRow(entry, index, false),
                    )
                  )}
                </div>
              ) : isArticlePlain ? (
                /* 常规「Inoreader列表」—— 来源图标 + 加粗标题 + 右侧来源·时间，
                   没有缩略图、没有摘要、没有悬停浮层（就是图片视图「悬停大图」去掉悬停）。 */
                <div className="w-full" data-testid="article-plain-list">
                  {inlineNoVirtual ? (
                    entries.map((entry, index) => {
                      const row = (
                        <ArticlePlainListRow
                          entry={entry}
                          feed={feedsMap.get(entry.feedId)}
                          onSelectEntry={handleSelectEntry}
                          selectedEntryId={selectedEntryId}
                          onMarkAboveEntry={handleMarkAboveEntry}
                          isMobile={isMobile}
                          onLongPress={handleEntryLongPress}
                          feedUnreadCount={unreadCounts?.counts?.[entry.feedId]}
                          targetLanguage={targetLanguage}
                        />
                      );
                      return (
                        <Fragment key={entry.id}>
                          {/* 合列非虚拟（行全量挂载）：离屏行用 content-visibility 跳过
                              渲染/绘制，等价于「渲染层虚拟化」，避免几百行同屏布局。 */}
                          {/* data-index：非虚拟行本来没有虚拟容器的 [data-index]，
                              这里的 IntersectionObserver 翻译排队就扫不到；补上绝对下标后
                              与虚拟态同口径，移动端合列的行也能被翻译。 */}
                          <div
                            data-index={index}
                            className="[content-visibility:auto] [contain-intrinsic-size:auto_64px]"
                          >
                            {isMobile ? (
                              withEntrySelection(
                                entry,
                                <MobileSwipeEntryRow entry={entry}>
                                  {row}
                                </MobileSwipeEntryRow>,
                                "row",
                              )
                            ) : (
                              withEntrySelection(entry, row, "row")
                            )}
                          </div>
                          {inlinePaneFor(entry.id)}
                        </Fragment>
                      );
                    })
                  ) : (
                    <VirtualizedArticleList
                      virtualList={virtualList}
                      entries={entries}
                      disableTransform={inlineActive}
                      renderItem={(entry) => {
                        const row = (
                          <ArticlePlainListRow
                            entry={entry}
                            feed={feedsMap.get(entry.feedId)}
                            onSelectEntry={handleSelectEntry}
                            selectedEntryId={selectedEntryId}
                            onMarkAboveEntry={handleMarkAboveEntry}
                            isMobile={isMobile}
                            onLongPress={handleEntryLongPress}
                            feedUnreadCount={unreadCounts?.counts?.[entry.feedId]}
                            targetLanguage={targetLanguage}
                          />
                        );
                        /* 手机档跟其它列表一致：左滑露出已读/星标 */
                        return (
                          <>
                            {isMobile ? (
                              withEntrySelection(
                                entry,
                                <MobileSwipeEntryRow entry={entry}>
                                  {row}
                                </MobileSwipeEntryRow>,
                                "row",
                              )
                            ) : (
                              withEntrySelection(entry, row, "row")
                            )}
                            {inlinePaneFor(entry.id)}
                          </>
                        );
                      }}
                    />
                  )}
                </div>
              ) : isArticleRows ? (
                /* 实验布局批：文章「列表」布局 —— 紧凑行（缩略图+标题+元信息），无悬停浮层。
                   走通用虚拟容器（大列表性能），jsdom 测不到尺寸时内部全量渲染。 */
                <div className="w-full" data-testid="article-rows-list">
                  {inlineNoVirtual ? (
                    entries.map((entry, index) => (
                      <Fragment key={entry.id}>
                        {/* data-index：非虚拟 rows 行补上绝对下标，供翻译排队 IntersectionObserver 扫描（见上）。 */}
                        <div
                          data-index={index}
                          className="[content-visibility:auto] [contain-intrinsic-size:auto_88px]"
                        >
                          {withEntrySelection(
                            entry,
                            <ArticleRowsListRow
                              entry={entry}
                              feed={feedsMap.get(entry.feedId)}
                              onSelectEntry={handleSelectEntry}
                              selectedEntryId={selectedEntryId}
                              onMarkAboveEntry={handleMarkAboveEntry}
                              isMobile={isMobile}
                              feedUnreadCount={unreadCounts?.counts?.[entry.feedId]}
                              targetLanguage={targetLanguage}
                            />,
                            "row",
                          )}
                        </div>
                        {inlinePaneFor(entry.id)}
                      </Fragment>
                    ))
                  ) : (
                    <VirtualizedArticleList
                      virtualList={virtualList}
                      entries={entries}
                      disableTransform={inlineActive}
                      renderItem={(entry) => (
                        <>
                          {withEntrySelection(
                            entry,
                            <ArticleRowsListRow
                              entry={entry}
                              feed={feedsMap.get(entry.feedId)}
                              onSelectEntry={handleSelectEntry}
                              selectedEntryId={selectedEntryId}
                              onMarkAboveEntry={handleMarkAboveEntry}
                              isMobile={isMobile}
                              feedUnreadCount={unreadCounts?.counts?.[entry.feedId]}
                              targetLanguage={targetLanguage}
                            />,
                            "row",
                          )}
                          {inlinePaneFor(entry.id)}
                        </>
                      )}
                    />
                  )}
                </div>
              ) : useVirtualList ? (
                <VirtualizedArticleList
                  virtualList={virtualList}
                  entries={entries}
                  disableTransform={inlineActive}
                  renderItem={(entry, index) => {
                    const item = (
                      <EntryListItem
                        feedUnreadCount={unreadCounts?.counts?.[entry.feedId]}
                        key={entry.id}
                        data-index={index}
                        data-entry-id={entry.id}
                        entry={entry}
                        feed={feedsMap.get(entry.feedId)}
                        isSelected={entry.id === selectedEntryId}
                        onClick={handleSelectEntry}
                        onMarkAboveEntry={handleMarkAboveEntry}
                        autoTranslate={autoTranslate}
                        targetLanguage={targetLanguage}
                        social={isSocialView}
                        contentType={contentType}
                        deferSocialOffscreen={false}
                        fetchReadable={fetchReadableEnabled}
                        autoExpandLong={expandLongByView?.[recordKey] ?? false}
                        isMobile={isMobile}
                        onLongPress={handleEntryLongPress}
                        onSelectFeedFromEntry={onSelectFeedFromEntry}
                      />
                    );
                    /* 逐条兜底：单条渲染崩了只跳过这张卡，不拖垮整页（社媒白屏） */
                    const guarded = (
                      <ErrorBoundary
                        resetKey={entry.id}
                        context={`entry:${entry.id}`}
                        fallback={(error, reset) => (
                          <EntryRowErrorFallback error={error} onRetry={reset} />
                        )}
                      >
                        {item}
                      </ErrorBoundary>
                    );
                    return (
                      <>
                        {isMobile ? (
                          withEntrySelection(
                            entry,
                            <MobileSwipeEntryRow entry={entry}>
                              {guarded}
                            </MobileSwipeEntryRow>,
                          )
                        ) : (
                          withEntrySelection(entry, guarded)
                        )}
                        {inlinePaneFor(entry.id)}
                      </>
                    );
                  }}
                />
              ) : (
                entries.map((entry, index) => {
                  const item = (
                    <EntryListItem
                      feedUnreadCount={unreadCounts?.counts?.[entry.feedId]}
                      key={entry.id}
                      data-index={index}
                      data-entry-id={entry.id}
                      entry={entry}
                      feed={feedsMap.get(entry.feedId)}
                      isSelected={entry.id === selectedEntryId}
                      onClick={handleSelectEntry}
                      onMarkAboveEntry={handleMarkAboveEntry}
                      autoTranslate={autoTranslate}
                      targetLanguage={targetLanguage}
                      social={isSocialView}
                      contentType={contentType}
                      fetchReadable={fetchReadableEnabled}
                      autoExpandLong={expandLongByView?.[recordKey] ?? false}
                      isMobile={isMobile}
                      onLongPress={handleEntryLongPress}
                      onSelectFeedFromEntry={onSelectFeedFromEntry}
                    />
                  );
                  /* 逐条兜底：单条渲染崩了只跳过这张卡，不拖垮整页（社媒白屏） */
                  const guarded = (
                    <ErrorBoundary
                      resetKey={entry.id}
                      context={`entry:${entry.id}`}
                      fallback={(error, reset) => (
                        <EntryRowErrorFallback error={error} onRetry={reset} />
                      )}
                    >
                      {item}
                    </ErrorBoundary>
                  );
                  return (
                    <Fragment key={entry.id}>
                      {isMobile ? (
                        withEntrySelection(
                          entry,
                          <MobileSwipeEntryRow
                            entry={entry}
                            contentVisibility={isSocialView}
                          >
                            {guarded}
                          </MobileSwipeEntryRow>,
                        )
                      ) : (
                        withEntrySelection(entry, guarded)
                      )}
                      {inlinePaneFor(entry.id)}
                    </Fragment>
                  );
                })
              )}
              {/* 列表尾整宽弱边框按钮：与列表头统一为「可视区域以上标为已读」，
                  调用同一个 handleMarkAboveVisibleRead（不再重复列头的旧「全部已读」语义）。
                  data-testid 保留旧值，避免破坏既有测试。
                  宽度跟时间线/社交卡片同款居中可读宽度，免得在宽栏下失控拉满。 */}
              {entries.length > 0 && (
                <div className="mx-auto mt-1 w-full max-w-[clamp(45ch,60vw,65ch)] px-2">
                  <button
                    type="button"
                    data-testid="mark-all-read-footer"
                    onClick={handleMarkAboveVisibleRead}
                    className="flex h-[35px] w-full items-center justify-center gap-1.5 rounded-[10px] border border-border bg-transparent px-3 text-[13px] text-muted-foreground transition-colors duration-200 hover:bg-item-hover hover:text-foreground"
                  >
                    <Check className="size-4 shrink-0" />
                    {t("entry.mark_above_all_read")}
                  </button>
                </div>
              )}
              {!mutedOnly && foldedCount > 0 && (
                <FoldedEntriesFooter
                  count={foldedCount}
                  open={foldedOpen}
                  onToggle={() => setFoldedOpen((value) => !value)}
                  entries={foldedEntries}
                  loading={foldedLoading}
                  feeds={feedsMap}
                  selectedEntryId={selectedEntryId}
                  onSelectEntry={handleSelectEntry}
                />
              )}
              {scrollReadEndPaddingHeight > 0 && (
                <div
                  aria-hidden="true"
                  data-testid="scroll-read-end-padding"
                  style={{ height: scrollReadEndPaddingHeight }}
                />
              )}
            </div>
          )}

          {isFetchingNextPage && <LoadingMore />}
          {entrySelectionActive && (
            <div aria-hidden="true" className="h-24" data-testid="entry-selection-spacer" />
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
    </div>
    </VideoScrollRootContext.Provider>
  );
}

/* 打开正文后盯住被点行多久（毫秒）。实测两处晚到的位移都在这个窗口里：
   - 挂载后 ~150ms：pane 顶部 sticky 标题栏落位，把被点行推开 56px；
   - 挂载后 ~1600ms：上方那条正文里的图片/字体撑开，又把被点行推下 56px。
   两处都是「上面的内容长高了」，被点行该待在原地，所以要盯够。 */
const PIN_ALIGN_MS = 2000;

/** 按 entryId 找列表里的行节点（行上带 data-entry-id；虚拟列表外层不带，见其组件注释） */
function findEntryRowNode(
  root: ParentNode | null,
  entryId: string,
): HTMLElement | null {
  if (!root) return null;
  for (const node of root.querySelectorAll<HTMLElement>("[data-entry-id]")) {
    if (node.dataset.entryId === entryId) return node;
  }
  return null;
}

function EntryListSkeleton() {
  const cardImageSize = useUISettingKey("cardImageSize") ?? "small";
  const showThumb = cardImageSize !== "none";
  const isLarge = cardImageSize === "large";

  return (
    <div className="space-y-1.5 py-2">
      {Array.from({ length: 5 }, (_, i) => (
        <div
          key={i}
          className="mx-2 animate-pulse rounded-xl border border-transparent p-3"
        >
          {/* 来源行 + favicon + 时间 */}
          <div className="flex items-center gap-1.5">
            <div className="size-5 rounded-[6px] bg-secondary/70" />
            <div className="h-3 w-24 rounded bg-secondary/70" />
            <div className="h-3 w-12 rounded bg-secondary/60" />
          </div>

          <div
            className={cn(
              "mt-2",
              showThumb && !isLarge && "flex items-start gap-3",
            )}
          >
            <div className="min-w-0 flex-1">
              {/* 标题两行 */}
              <div className="h-4 w-4/5 rounded bg-secondary/70" />
              <div className="mt-1 h-4 w-3/5 rounded bg-secondary/70" />
              {/* 摘要三行（对齐卡片的摘要行高） */}
              <div className="mt-2 h-3 w-full rounded bg-secondary/60" />
              <div className="mt-1 h-3 w-11/12 rounded bg-secondary/60" />
              <div className="mt-1 h-3 w-2/3 rounded bg-secondary/60" />
            </div>

            {showThumb && (
              <div
                className={cn(
                  "shrink-0 rounded-lg bg-secondary/70",
                  isLarge ? "mt-3 aspect-video w-full" : "size-[76px]",
                )}
              />
            )}
          </div>
        </div>
      ))}
    </div>
  );
}

function EntryListEmpty({
  documentScroll = false,
  message,
}: {
  documentScroll?: boolean;
  message?: string;
}) {
  const { t } = useTranslation();
  // 对齐 Nextflux 的 EmptyPlaceholder：图标 + 文案，整体压暗到 60%。
  // 只有移动端（document 滚动）需要兜一条 min-h：那时外层只有 min-height、没有确定高度，
  // 单靠 h-full 的百分比解析不出来会塌到内容高度、贴在顶部。桌面是 flex-1 定高容器，h-full 就够。
  // 扣减 = 视口 - 顶部头部占位(2.75rem) - 底部 Tab(3.5rem)，让空态中心落在可视区正中。
  return (
    <div
      className={cn(
        "flex h-full w-full flex-col items-center justify-center gap-2 text-muted-foreground opacity-60",
        documentScroll && "min-h-[calc(var(--app-dvh)-2.75rem-3.5rem)]",
      )}
    >
      <Inbox className="size-16" strokeWidth={1.5} />
      <p className="text-sm">{message ?? t("entry_list.no_articles")}</p>
    </div>
  );
}

function LoadingMore() {
  return (
    <div className="flex items-center justify-center py-4">
      <svg
        className="size-5 animate-spin text-muted-foreground"
        fill="none"
        viewBox="0 0 24 24"
      >
        <circle
          className="opacity-25"
          cx="12"
          cy="12"
          r="10"
          stroke="currentColor"
          strokeWidth="4"
        />
        <path
          className="opacity-75"
          fill="currentColor"
          d="M4 12a8 8 0 018-8V0C5.373 0 0 5.373 0 12h4zm2 5.291A7.962 7.962 0 014 12H0c0 3.042 1.135 5.824 3 7.938l3-2.647z"
        />
      </svg>
    </div>
  );
}
