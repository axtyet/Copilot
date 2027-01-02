import {
  Suspense,
  lazy,
  useCallback,
  useState,
  useMemo,
  useEffect,
  useRef,
  useLayoutEffect,
} from "react";
import { Router, useLocation, useSearch, Redirect } from "wouter";
import { useTranslation } from "react-i18next";
import {
  SETTINGS_SAVED_EVENT,
  SETTINGS_SYNC_FAILED_EVENT,
} from "@/lib/settings-saved";
import {
  SETTINGS_MOBILE_BREAKPOINT,
  initSettingsSync,
  installSettingsFlushOnHide,
} from "@/lib/settings-sync";
import { requestEntriesHeadSync } from "@/lib/entries-head-sync";
import { useViewPrefetch } from "@/hooks/useViewPrefetch";
import { useLocalFonts } from "@/hooks/useLocalFonts";
import { showToast } from "@/stores/toast-store";
import { ThreeColumnLayout } from "@/components/layout/three-column-layout";
import { Sheet } from "@/components/ui/sheet";
import { MotionConfig } from "framer-motion";
import { EntryContentTransition } from "@/components/entry-content/EntryContentTransition";
import { TooltipProvider } from "@/components/ui/tooltip";
import { Sidebar } from "@/components/sidebar";
import { AddFeedPage } from "@/components/add-feed";
import { EntryList } from "@/components/entry-list";
import {
  selectionScrollKey,
  entryListScrollPositions,
} from "@/components/entry-list/scroll-key";
import { PictureMasonry, Lightbox } from "@/components/picture-masonry";
import { VideoGrid, VideoDetail } from "@/components/video";
import { MiniVideoPlayer } from "@/components/video/MiniVideoPlayer";
import { GlobalVideoHotkeys } from "@/hooks/useGlobalVideoHotkeys";
import { VideoStageProvider } from "@/components/video/video-stage";
import { PodcastList, PodcastDetail, MiniPodcastPlayer } from "@/components/podcast";
import { RecommendedDetail } from "@/components/recommend/RecommendedDetail";
import { MobileTabBar } from "@/components/mobile/MobileTabBar";
import { MobileEntryPager } from "@/components/mobile/MobileEntryPager";
import { getMobileEntryPagerBackProps } from "@/components/mobile/mobile-entry-pager-back";
import { applyMobileSwipeBackVisual } from "@/components/mobile/mobile-swipe-back-visual";
import {
  applyMobileTabTap,
  getMobileListScrollTop,
} from "@/components/mobile/mobile-tab-scroll";
import { dispatchScrollToTop } from "@/hooks/useScrollToTop";
import { MenuIcon, SearchIcon } from "@/components/ui/icons";
import { ScrollToTopZone } from "@/components/layout/ScrollToTopZone";
import { ImagePreview } from "@/components/ui/image-preview";
import { LoginPage, RegisterPage, NetworkErrorPage } from "@/components/auth";
import { UpdateNotice } from "@/components/update-notice";
import { UpdateChecker } from "@/components/update-checker";
import { UpdateDetailsDialog } from "@/components/update-details-dialog";
import { Toaster } from "@/components/ui/toaster";
import { RefreshReportDialog } from "@/components/refresh/RefreshReportDialog";
import { useRefreshReportWatcher } from "@/hooks/useRefreshReportWatcher";
import { useSyncSourceMetadataWatcher } from "@/hooks/useSyncSourceMetadataWatcher";
import { FilterEditorDialog } from "@/components/automation/FilterEditorDialog";
import { FilterEntrySelectionBar } from "@/components/automation/FilterEntrySelectionBar";
import { useFilterEntrySelectionStore } from "@/stores/filter-entry-selection-store";
import { OpmlImportDialog } from "@/components/sidebar/OpmlImportDialog";
import { FavoritesList } from "@/components/favorites/FavoritesList";
import { FavoritesDetail } from "@/components/favorites/FavoritesDetail";
import { FavoritesSourcesDialog } from "@/components/favorites/FavoritesSourcesDialog";
import { PluginActionDialog } from "@/plugins/PluginSlot";
import { ConvertToLocalDialogHost } from "@/plugins/ConvertToLocalDialog";
import { AreaHostDialog } from "@/plugins/AreaHost";
import { EntryViewOptionsPanel } from "@/components/entry-list/EntryViewOptions";
import { PluginViewOutlet } from "@/plugins/PluginViewPane";
import { createPluginNavigate } from "@/plugins/plugin-navigate";
import { registerPluginHostNavigate } from "@/plugins/plugin-navigate-host";
import { usePluginViewRoute } from "@/plugins/usePluginViewRoute";
import { pluginViewKey } from "@/plugins/usePluginViews";
import { SettingsModal, ProfileModal } from "@/components/settings";
import { EditFeedDialog } from "@/components/settings/tabs/EditFeedDialog";
import { useEditingFeedStore } from "@/stores/editing-feed-store";
import {
  isSameSelection,
  useFeedJumpBackStore,
} from "@/stores/feed-jump-back-store";
import {
  useSettingsModalStore,
  useProfileModalStore,
} from "@/stores/settings-modal-store";
import { useOpmlImportStore } from "@/stores/opml-import-store";
import { useMutation, useQueryClient } from "@tanstack/react-query";
import { refreshAllFeeds } from "@/api";
import { ShortcutsHelpDialog } from "@/components/shortcuts/ShortcutsHelpDialog";
import { SearchModal } from "@/components/search/SearchModal";
import { useGlobalHotkeys } from "@/hooks/useGlobalHotkeys";
import {
  shortcutsHelp,
  useShortcutsHelpOpen,
} from "@/stores/shortcuts-store";
import {
  useSelection,
  buildMarkAllReadParams,
} from "@/hooks/useSelection";
import { useFilterViewStore } from "@/stores/filter-view-store";
import { useFavoriteCount } from "@/hooks/useFavorites";
import { useMarkAllAsRead, useEntry } from "@/hooks/useEntries";
import { useMobileLayout } from "@/hooks/useMobileLayout";
import { useMobileDocumentScrollMode } from "@/hooks/useMobileDocumentScrollMode";
import { useAuth } from "@/hooks/useAuth";
import { useFeeds } from "@/hooks/useFeeds";
import { useVideoPlayerStore } from "@/stores/video-player-store";
import { useFolders } from "@/hooks/useFolders";
import { useAppearanceSettings } from "@/hooks/useAppearanceSettings";
import { useTitle, buildTitle } from "@/hooks/useTitle";
import {
  useUISettingKey,
  useUISettingActions,
  hasSidebarVisibilitySetting,
  setUISetting,
  applyAccentColorToDocument,
  applyQuoteStyleToDocument,
  applyComponentRadiusToDocument,
  applyReduceMotionToDocument,
  applyUiScaleToDocument,
  applyUiFontToDocument,
  refreshDeviceScopedSettings,
} from "@/hooks/useUISettings";
import { useRefreshStatus } from "@/hooks/useRefreshStatus";
import { isAddFeedPath } from "@/lib/router";
import { initProxyImageRecovery } from "@/lib/proxy-image-recovery";
import {
  articlePaneStyleForFrame,
  headerBackgroundBlurFor,
  headerBackgroundRoundedTopFor,
} from "@/lib/article-pane-style";
import { cn } from "@/lib/utils";
import type { ContentType, Feed, Folder, ListViewType } from "@/types/api";
import {
  normalizeAppearanceViewTypes,
} from "@/lib/appearance-view-types";
const LazyEntryContent = lazy(async () => {
  const module = await import("@/components/entry-content");
  return { default: module.EntryContent };
});

function LoadingScreen() {
  const { t } = useTranslation();
  return (
    <div className="flex h-full w-full items-center justify-center overflow-x-clip bg-background">
      <div className="flex flex-col items-center gap-4">
        <div className="h-8 w-8 animate-spin rounded-full border-4 border-primary border-t-transparent" />
        <p className="text-sm text-muted-foreground">{t("entry.loading")}</p>
      </div>
    </div>
  );
}

function EntryContentPlaceholder({ message }: { message: string }) {
  return (
    <div className="flex h-full flex-col">
      <div className="flex h-12 items-center px-6" />
      <div className="flex flex-1 items-center justify-center">
        <div className="flex flex-col items-center gap-2 text-center text-muted-foreground opacity-60">
          <svg
            className="size-16"
            fill="none"
            stroke="currentColor"
            viewBox="0 0 24 24"
          >
            <path
              strokeLinecap="round"
              strokeLinejoin="round"
              strokeWidth={1.5}
              d="M9 12h6m-6 4h6m2 5H7a2 2 0 01-2-2V5a2 2 0 012-2h5.586a1 1 0 01.707.293l5.414 5.414a1 1 0 01.293.707V19a2 2 0 01-2 2z"
            />
          </svg>
          <p className="text-sm">{message}</p>
        </div>
      </div>
    </div>
  );
}

function EntryContentFallback() {
  return (
    <div className="relative flex h-full flex-col animate-pulse">
      <div className="absolute inset-x-0 top-0 z-20">
        <div className="h-12" />
      </div>
      <div className="flex-1 overflow-auto">
        <div className="mx-auto w-full max-w-[720px] px-6 pb-20 pt-16">
          <div className="mb-10 space-y-5">
            <div className="h-10 w-3/4 rounded bg-secondary" />
            <div className="flex gap-6">
              <div className="h-4 w-24 rounded bg-secondary" />
              <div className="h-4 w-32 rounded bg-secondary" />
            </div>
            <hr className="border-border/60" />
          </div>
          <div className="space-y-4">
            <div className="h-4 w-full rounded bg-secondary" />
            <div className="h-4 w-full rounded bg-secondary" />
            <div className="h-4 w-3/4 rounded bg-secondary" />
            <div className="h-4 w-full rounded bg-secondary" />
            <div className="h-4 w-5/6 rounded bg-secondary" />
          </div>
        </div>
      </div>
    </div>
  );
}

function AuthenticatedApp() {
  const [location, navigate] = useLocation();
  const search = useSearch();
  /**
   * 52-4：wouter 的 `location` 只是 pathname（`?unread&type` 不在里面）——
   * 返回键要记的是「跳转前那一刻的完整地址」，所以这里把 search 拼上。
   */
  const fullLocation = search ? `${location}?${search}` : location;
  const {
    isMobile,
    isTablet,
    mobileView,
    showList,
    openSidebar,
    closeSidebar,
  } = useMobileLayout();

  /**
   * 21 批（2026-09-18）：登录后把「界面设置」与服务端对齐一次。
   *   服务端一条没存过（首次迁移）或本地有没推上去的改动 → 以本地为准推上去；
   *   否则**服务端为准**覆盖本地 —— 这就是「换台设备打开是同一套设置」。
   * 放在这个组件里是因为它只在已登录时渲染，未登录时不会发这个请求。
   */
  useEffect(() => {
    // 切后台/关页前尽力把未落盘的界面设置推一次服务端（iPad 改完随手切走/锁屏的兜底）
    installSettingsFlushOnHide();
    void initSettingsSync();
  }, []);

  /**
   * 21 批：尺寸类（列宽 / 整体缩放 / 侧栏显隐）按设备分套存，
   * 窗口跨过 768px 断点就换到另一套；matchMedia 的 change 只在跨断点时触发，比监听 resize 省事。
   */
  useEffect(() => {
    const media = window.matchMedia(
      `(min-width: ${SETTINGS_MOBILE_BREAKPOINT}px)`,
    );
    const onChange = () => refreshDeviceScopedSettings();
    media.addEventListener("change", onChange);
    return () => media.removeEventListener("change", onChange);
  }, []);

  const {
    selection,
    selectAll,
    selectFeed,
    selectFolder,
    selectFavorites,
    selectFavorite,
    selectedEntryId,
    selectEntry,
    unreadOnly,
    toggleUnreadOnly,
    contentType,
    toggleStarred,
    toggleStarredAll,
  } = useSelection();

  /**
   * 56-28：插件视图路由（`?view=插件id:视图id`）。
   * 放在这里而不是靠后的布局分支里 —— 它是钩子，必须在所有 early return 之前。
   */
  const pluginViewRoute = usePluginViewRoute();

  // 声明式动作回执（`result.navigate`）的宿主跳转：注册一次。openView 按贡献归属插件补
  // owner 前缀，并在已注册视图清单里校验归属；越权 / 未知视图不进宿主路由。
  const { openView: openPluginView, views: pluginViews, resolution: pluginResolution } = pluginViewRoute;
  useEffect(() => {
    registerPluginHostNavigate((target, ownerPluginId) => {
      const navigate = createPluginNavigate({
        selectEntry,
        openView: (viewId) => {
          const owner =
            ownerPluginId ??
            (pluginResolution.status === "resolved" ? pluginResolution.view.plugin : "");
          if (!owner) return;
          const key = `${owner}:${viewId}`;
          const owned = pluginViews.some((view) => pluginViewKey(view) === key);
          if (owned) openPluginView(key);
        },
      });
      navigate(target);
    });
    return () => registerPluginHostNavigate(null);
  }, [openPluginView, pluginResolution, pluginViews, selectEntry]);

  /**
   * 页面内选条目模式：从预览页「选择条目…」进入后，收起设置弹窗 / 侧栏 Sheet / 移动端详情，
   * 把条目列表露出来（插件视图接管主内容区时跳回当前内容类型列表）。
   * 只在 false→true 的瞬间做一次，模式中用户自己点开条目不受影响。
   */
  const entrySelectionActive = useFilterEntrySelectionStore(
    (state) => state.active,
  );
  const prevEntrySelectionActiveRef = useRef(false);
  useEffect(() => {
    const entered = entrySelectionActive && !prevEntrySelectionActiveRef.current;
    prevEntrySelectionActiveRef.current = entrySelectionActive;
    if (!entered) return;
    useSettingsModalStore.getState().setOpen(false);
    closeSidebar();
    if (selectedEntryId) selectEntry(null);
    if (pluginViewRoute.resolution.status !== "none") {
      navigate(`/all?type=${contentType}`, { replace: true });
    }
  }, [
    entrySelectionActive,
    closeSidebar,
    contentType,
    navigate,
    pluginViewRoute.resolution.status,
    selectEntry,
    selectedEntryId,
  ]);

  const { mutate: markAllAsRead } = useMarkAllAsRead();
  const [addFeedContentType, setAddFeedContentType] =
    useState<ContentType>("article");
  const [favoritesSourcesOpen, setFavoritesSourcesOpen] = useState(false);
  const favoriteCount = useFavoriteCount().data?.total ?? 0;

  // Poll refresh status and auto-invalidate entries when scheduled refresh completes
  useRefreshStatus();
  // 页面回前台（focus / visibilitychange）时补一次轻量元数据同步（30s 节流、失败静默）
  useSyncSourceMetadataWatcher();

  // ── 全局快捷键：? 快捷键帮助，r 刷新订阅 ──────────────────────────────
  const isShortcutsOpen = useShortcutsHelpOpen();
  // 1124：设置窗是非模态浮窗，开着时不接管全局快捷键（见下方 useGlobalHotkeys 的注释）
  const settingsOpen = useSettingsModalStore((state) => state.open);
  const [isSearchOpen, setIsSearchOpen] = useState(false);
  const queryClient = useQueryClient();
  const refreshFeeds = useMutation({
    // 快捷键 r：普通刷新（强制拉取走中栏刷新图标的右键菜单，带确认）
    mutationFn: () => refreshAllFeeds(),
    onSuccess: () => {
      void requestEntriesHeadSync(queryClient);
      queryClient.invalidateQueries({ queryKey: ["unreadCounts"] });
    },
  });
  const handleToggleShortcuts = useCallback(() => shortcutsHelp.toggle(), []);
  const handleRefreshShortcut = useCallback(
    () => refreshFeeds.mutate(),
    [refreshFeeds],
  );
  useGlobalHotkeys({
    onToggleHelp: handleToggleShortcuts,
    onRefresh: handleRefreshShortcut,
    onSearch: () => setIsSearchOpen(true),
    /*
     * 1124：设置窗成了非模态浮窗，焦点落在窗内按钮/标题栏时 `activeElement` 不在输入框，
     * `isTypingTarget` 拦不住 —— 实测设置窗开着按 `f` 会同时弹出搜索浮层、按 `?` 弹出快捷键表。
     * 设置窗开着就不接管全局快捷键（关掉设置后自动恢复）。只关这一组 `f` / `?` / `r` / `⌘K`；
     * 侧栏 `n`/`p`/`x` 与列表 `j`/`k`/`m` 的穿透是既有行为，不属本批范围。
     */
    enabled: !isShortcutsOpen && !settingsOpen,
  });

  // Sidebar visibility for tablet/desktop
  const sidebarVisible = useUISettingKey("sidebarVisible");
  const mobileSidebarShowViews = useUISettingKey("mobileSidebarShowViews");
  const { toggleSidebarVisible } = useUISettingActions();

  // Initialize sidebar visibility for tablet on first visit
  useEffect(() => {
    // Only run on tablet, and only if sidebarVisible has never been set
    if (isTablet && !hasSidebarVisibilitySetting()) {
      setUISetting("sidebarVisible", false);
    }
  }, [isTablet]);

  // Calculate whether to show sidebar based on breakpoint
  // Desktop (>= 1366): always show
  // Tablet (768-1366): user preference (default false on first visit)
  // Mobile (< 768): use Sheet overlay
  const showSidebar = useMemo(() => {
    if (isMobile) return false; // Mobile uses Sheet
    if (isTablet) return sidebarVisible; // Tablet respects user preference
    return true; // Desktop always shows sidebar
  }, [isMobile, isTablet, sidebarVisible]);

  // Dynamic title management
  const { t } = useTranslation();
  const { data: feeds = [] } = useFeeds();
  // 冷启时 feeds 晚于播放会话到达：按会话的 feedId 补写订阅标题 / 图标，小窗来源行不空白。
  const sessionFeedId = useVideoPlayerStore((s) => s.session?.feedId ?? null);
  const sessionEntryIdForFeed = useVideoPlayerStore(
    (s) => s.session?.entryId ?? null,
  );
  useEffect(() => {
    if (!sessionFeedId || !sessionEntryIdForFeed) return;
    const feed = feeds.find((item) => item.id === sessionFeedId);
    if (!feed) return;
    useVideoPlayerStore
      .getState()
      .setFeedMeta(feed.title?.trim() || "", feed.iconPath, sessionEntryIdForFeed);
  }, [feeds, sessionFeedId, sessionEntryIdForFeed]);
  const { data: folders = [] } = useFolders();
  const { data: appearanceSettings, isLoading: isAppearanceLoading } =
    useAppearanceSettings();
  const { data: entry } = useEntry(selectedEntryId);

  const feedsMap = useMemo(() => {
    const map = new Map<string, Feed>();
    for (const feed of feeds) {
      map.set(feed.id, feed);
    }
    return map;
  }, [feeds]);

  const foldersMap = useMemo(() => {
    const map = new Map<string, Folder>();
    for (const folder of folders) {
      map.set(folder.id, folder);
    }
    return map;
  }, [folders]);

  const title = buildTitle({
    selection,
    contentType,
    entryTitle: entry?.title,
    feedsMap,
    foldersMap,
    t,
  });

  useTitle(title);

  /**
   * 星标漏斗：开启 = 只看当前条目列表范围的星标；关闭 = 全部星标（全局）。
   * 走第二栏列表头那个图标按钮。
   */
  const handleToggleStarredViewOnly = useCallback(() => {
    toggleStarredAll();
  }, [toggleStarredAll]);

  // Mobile-aware selection handlers (all hooks must be before any conditional returns)
  // Use replace to avoid creating history entries for sidebar navigation

  /**
   * 5b（用户 2026-11-23）：Web 端点第一栏的**订阅 / 文件夹 / 视图入口**（含内容类型切换）时，
   * 列表要回到顶部。EntryList 的滚动还原会按 `selection+contentType` 恢复旧位置，
   * 所以先把目标列表位置清 0，再派发一次回顶，双保险。手机端走两段式（handleMobileTabSelect），
   * 这里只在非移动端生效，不动手机行为。
   */
  const jumpToTopOnWeb = useCallback(
    (key: string) => {
      if (isMobile) return;
      entryListScrollPositions.set(key, 0);
      dispatchScrollToTop();
    },
    [isMobile],
  );

  const handleSelectFeed = useCallback(
    (feedId: string) => {
      jumpToTopOnWeb(
        selectionScrollKey({ type: "feed", feedId }, contentType),
      );
      closeSidebar();
      selectFeed(feedId, { replace: true });
    },
    [selectFeed, closeSidebar, jumpToTopOnWeb, contentType],
  );

  /**
   * 52-4（用户第 4 条）：点条目的**订阅源名称 / 图标** → 第一栏选中该订阅。
   *
   * 与侧栏点击走同一个 `selectFeed`（所以高亮、列表、滚动位置都是那一套，不另开机制）。
   * 差别只在：跳转前把「此刻的完整地址」记下来，列表头据此出返回按钮。
   * 已经在同一个订阅上就不记（点了等于没跳，返回按钮会指向一个和现在一样的选中态）。
   */
  const handleJumpToFeed = useCallback(
    (feedId: string) => {
      if (!isSameSelection(selection, { type: "feed", feedId })) {
        useFeedJumpBackStore.getState().remember(fullLocation, feedId);
      }
      closeSidebar();
      selectFeed(feedId, { replace: true });
    },
    [selection, fullLocation, closeSidebar, selectFeed],
  );

  /** 返回 = 原样走回跳转前那个地址（selection 与当时打开的条目一起还原） */
  const handleBackFromFeedJump = useCallback(() => {
    const href = useFeedJumpBackStore.getState().previousHref;
    useFeedJumpBackStore.getState().clear();
    if (!href) return;
    navigate(href, { replace: true });
  }, [navigate]);

  // 小窗（挂在 AuthenticatedApp 外）点订阅源名也要走同一条「前往订阅」路径：
  // 把 handleJumpToFeed 注册进 store，任意视图下都能复用（含返回态记忆）。
  useEffect(() => {
    useFeedJumpBackStore.getState().setJumpToFeed(handleJumpToFeed);
    return () => {
      if (useFeedJumpBackStore.getState().jumpToFeed === handleJumpToFeed) {
        useFeedJumpBackStore.getState().setJumpToFeed(null);
      }
    };
  }, [handleJumpToFeed]);

  const jumpBackHref = useFeedJumpBackStore((state) => state.previousHref);
  const jumpBackFromFeedId = useFeedJumpBackStore((state) => state.fromFeedId);

  // 离开「那一次跳转落到的订阅」（改点侧栏、点了返回、跳到别的订阅）就把返回收掉，别残留
  useEffect(() => {
    if (selection.type !== "feed" || selection.feedId !== jumpBackFromFeedId) {
      useFeedJumpBackStore.getState().clear();
    }
  }, [selection, jumpBackFromFeedId]);

  const handleSelectFolder = useCallback(
    (folderId: string, folderType?: ListViewType) => {
      const type = folderType ?? contentType;
      jumpToTopOnWeb(selectionScrollKey({ type: "folder", folderId }, type));
      closeSidebar();
      selectFolder(folderId, { replace: true }, type);
    },
    [selectFolder, closeSidebar, jumpToTopOnWeb, contentType],
  );

  /**
   * 第二栏顶栏星标按钮：在当前条目列表上叠加 / 退出星标筛选（见 useSelection.toggleStarred）。
   */
  const handleToggleStarred = useCallback(() => {
    toggleStarred();
  }, [toggleStarred]);

  const handleSelectFavorites = useCallback(() => {
    closeSidebar();
    // 收藏视图没有未读筛选，也不属于当前内容类型；切过去直接清掉 entryId
    selectFavorites({ replace: true });
  }, [selectFavorites, closeSidebar]);

  const handleOpenFavoriteSources = useCallback(
    () => setFavoritesSourcesOpen(true),
    [],
  );

  const handleAddClick = useCallback(
    (ct: ContentType) => {
      setAddFeedContentType(ct);
      closeSidebar();
      navigate(`/add-feed?type=${ct}`, { replace: true });
    },
    [navigate, closeSidebar],
  );

  const handleCloseAddFeed = useCallback(() => {
    navigate(`/all?type=${contentType}`, { replace: true });
  }, [navigate, contentType]);

  const handleMarkAllRead = useCallback(() => {
    const store = useFilterViewStore.getState();
    markAllAsRead(
      buildMarkAllReadParams(selection, contentType, {
        viewId: store.viewId,
        scopeKey: store.scopeKey,
        mutedOnly: store.mutedOnly,
      }),
    );
  }, [markAllAsRead, selection, contentType]);

  const handleSelectAll = useCallback(
    (type?: ListViewType) => {
      jumpToTopOnWeb(
        selectionScrollKey({ type: "all" }, type ?? contentType),
      );
      closeSidebar();
      selectAll(type, { replace: true });
    },
    [selectAll, closeSidebar, jumpToTopOnWeb, contentType],
  );

  const handleMobileTabSelect = useCallback(
    (type: ListViewType) => {
      // 用户 2026-11-22：第一次点当前 tab 回顶部，第二次才切到该类的「全部」。
      // 插件视图是路由上的一层覆盖；走「切全部」分支前先退出，否则 ?view= 会把新列表挡住。
      applyMobileTabTap({
        type,
        isActiveTab: type === contentType,
        hasPluginView: pluginViewRoute.resolution.status !== "none",
        selectionIsAll: selection.type === "all",
        scrollTop: getMobileListScrollTop(),
        scrollToTop: dispatchScrollToTop,
        closePluginView: pluginViewRoute.closeView,
        selectAll: () => handleSelectAll(type),
      });
    },
    [contentType, pluginViewRoute, selection.type, handleSelectAll],
  );

  // 「减少动态效果」落到 <html data-reduce-motion>，由 CSS 统一压掉动画
  // 刷新结果弹框：盯住「刷新中 → 刷新完」的跳变（用户 11-8）
  useRefreshReportWatcher();

  // 24-4：代理图 401 全局兜底（续期 cookie 后重载），挂一次
  useEffect(() => {
    initProxyImageRecovery();
  }, []);

  const articlePaneFrame = useUISettingKey("articlePaneFrame");
  const articlePaneStyle = articlePaneStyleForFrame(articlePaneFrame);
  const reduceMotion = useUISettingKey("reduceMotion");
  useEffect(() => {
    applyReduceMotionToDocument(Boolean(reduceMotion));
  }, [reduceMotion]);

  // 「引文样式」落到 <html data-quote-style>：强调块 / Folo 式分割线
  const quoteStyle = useUISettingKey("quoteStyle");
  useEffect(() => {
    applyQuoteStyleToDocument(quoteStyle);
  }, [quoteStyle]);

  // 形状 · 圆角（设置 → 外观 → 形状）：单一旋钮，组件 / 表单 / 订阅图标一起落
  const componentRadius = useUISettingKey("componentRadius");

  // 主题色（设置 → 外观 → 主题 → 主题色）：null = 跟随主题
  const accentColor = useUISettingKey("accentColor");
  useEffect(() => {
    applyAccentColorToDocument(accentColor ?? null);
  }, [accentColor]);

  // 「界面字号」改 <html> 基准字号（界面用的都是 rem，整体跟着缩放）
  const uiScale = useUISettingKey("uiScale");
  useEffect(() => {
    applyUiScaleToDocument(uiScale);
  }, [uiScale]);

  // 「界面字体」：中英可同一/分开，落到 <html> 的 --krss-ui-font-family；
  // 依赖自托管字体列表，字体加载完后分体中文别名 @font-face 才能生成。
  const uiFontFamily = useUISettingKey("uiFontFamily");
  const uiFontFamilyCjk = useUISettingKey("uiFontFamilyCjk");
  const localFonts = useLocalFonts();
  useEffect(() => {
    applyUiFontToDocument(uiFontFamily, uiFontFamilyCjk);
  }, [uiFontFamily, uiFontFamilyCjk, localFonts]);

  // 悬浮目录（桌面第三栏）：位置/垂直比例/固定 —— 全部走 shared，跨设备同步。
  // 「进场默认展开」（tocDefaultExpanded）的设置项已随「文章目录」分组一起删掉，
  // 故这里恒取默认值 false：进场是目录条，展开/固定由目录条自身接管。
  const tocSide = useUISettingKey("tocSide");
  const tocDefaultExpanded = false;
  const tocOffsetY = useUISettingKey("tocOffsetY");
  const tocPinned = useUISettingKey("tocPinned");
  const handleTocChange = useCallback(
    (next: { side?: "left" | "right"; offsetY?: number; pinned?: boolean }) => {
      if (next.side) setUISetting("tocSide", next.side);
      if (typeof next.offsetY === "number") setUISetting("tocOffsetY", next.offsetY);
      if (typeof next.pinned === "boolean") setUISetting("tocPinned", next.pinned);
    },
    [],
  );

  // 形状 · 圆角基准（0–24px，默认 8）：写 --radius / --ui-icon-radius + data 属性；
  // 表单保留 HeroUI 原生 ×1.5，按钮保留原生 ×3（默认 8px → 24px 旧版默认观感）
  useEffect(() => {
    applyComponentRadiusToDocument(componentRadius);
  }, [componentRadius]);

  /**
   * 12-7：即时型设置项（开关 / 数量 / 下拉）改一下就落库，这里给一句「已保存」。
   * 防抖 700ms：连续拨数字或连点开关只在停手后提示一次，避免刷屏。
   */
  useEffect(() => {
    let timer: ReturnType<typeof setTimeout> | null = null;
    const onSaved = () => {
      if (timer) clearTimeout(timer);
      timer = setTimeout(() => showToast(t("settings.saved_toast")), 700);
    };
    window.addEventListener(SETTINGS_SAVED_EVENT, onSaved);
    return () => {
      if (timer) clearTimeout(timer);
      window.removeEventListener(SETTINGS_SAVED_EVENT, onSaved);
    };
  }, [t]);

  /**
   * 21 批：设置「写服务端」失败必须看得见 —— 本地那份（缓存）已经改好了、界面也已经生效，
   * 只有上传这一步失败；不说的话用户会以为一切都保存好了，换台设备才发现少了一半。
   */
  useEffect(() => {
    const onSyncFailed = (event: Event) => {
      const reason =
        event instanceof CustomEvent && typeof event.detail === "string"
          ? event.detail
          : "";
      showToast(
        t("settings.sync_failed_toast", {
          reason: reason || t("settings.sync_failed_unknown"),
        }),
      );
    };
    window.addEventListener(SETTINGS_SYNC_FAILED_EVENT, onSyncFailed);
    return () => {
      window.removeEventListener(SETTINGS_SYNC_FAILED_EVENT, onSyncFailed);
    };
  }, [t]);

  const visibleViewTypes = useMemo(
    () => normalizeAppearanceViewTypes(appearanceSettings?.contentTypes),
    [appearanceSettings],
  );
  const favoritesVisible = visibleViewTypes.includes("favorites");
  // 视图切换首屏预载：悬停切换器视图项 / 当前视图稳定后的空闲时间，预取首屏小页
  const { prefetchView } = useViewPrefetch({
    selection,
    contentType,
    unreadOnly,
    visibleViewTypes,
  });

  const goToFirstVisible = useCallback(() => {
    const next = visibleViewTypes[0];
    if (!next) return;
    if (next === "favorites") {
      selectFavorites({ replace: true });
    } else {
      selectAll(next, { replace: true });
    }
  }, [visibleViewTypes, selectAll, selectFavorites]);

  useEffect(() => {
    // 当前选中的是收藏：被隐藏就回退到配置里第一个可见视图。
    if (selection.type === "favorites") {
      if (favoritesVisible) return;
      goToFirstVisible();
      return;
    }
    // 当前内容/推荐视图已被隐藏：回退到配置里第一个可见视图（与其它视图一致，推荐不再特殊保留）。
    if (visibleViewTypes.includes(contentType)) return;
    goToFirstVisible();
  }, [
    visibleViewTypes,
    favoritesVisible,
    contentType,
    selection.type,
    goToFirstVisible,
  ]);

  const usesMobileDocumentScroll = isMobile && !isAddFeedPath(location);
  useMobileDocumentScrollMode({
    enabled: usesMobileDocumentScroll,
    // Changing root overflow destabilizes viewport-pinned UI in iOS WebKit.
    // Only the full-screen detail view needs a document lock.
    locked: usesMobileDocumentScroll && mobileView === "detail",
  });

  // 实验布局批：正文覆盖第二栏（articleCoverList）+ rows 列表布局。
  // 覆盖模式下未选中时第三栏不占位（条目栏吃满，仿 Inoreader 列表模式），
  // 选中后正文浮层从方向侧盖住条目栏。
  const articleCoverList = useUISettingKey("articleCoverList");
  const isArticleCoverLayout = contentType === "article" && articleCoverList;
  /**
   * 「正文推入方向 = 向下」：条目栏与正文合为一列，正文接在被点那一行后面
   * （方案 2 · 整列一起滚，用户 11-23 拍板）。桌面把正文交给 EntryList 内联渲染，
   * 三栏布局让出第三栏；移动端同样走这份内联合列（不再用详情页盖上来）。
   */
  const articlePushDirection = useUISettingKey("articlePushDirection");
  /** 内容区白色背景：两栏视图的详情浮层要跟主内容面板同底色，开关关闭时透出页面底色。 */
  const contentPanelBackground = useUISettingKey("contentPanelBackground") ?? true;
  const detailPaneBackgroundClass = contentPanelBackground
    ? "bg-card"
    : "bg-background";
  const isArticleInlineLayout =
    contentType === "article" && articlePushDirection === "down" && !isMobile;
  /** 移动端详情页的推入方向：从右（水平）或 从下/向下（垂直上推，覆盖列表） */
  const mobileDetailVertical =
    articlePushDirection === "bottom" || articlePushDirection === "down";
  /** 「无」档：不做任何转场，详情页选中即瞬时显示 / 关闭即瞬时消失（桌面第三栏同步无动画） */
  const mobileDetailNoMotion = articlePushDirection === "none";
  /**
   * 移动端「向下」：与桌面同一份合列体验 —— 正文内联接在被点那一行后面，
   * 与列表共用文档滚动、点开自动吸顶、同时只开一条。手机不用详情页盖上来，
   * 所以选中态放在本地 state（不进 URL，避免触发详情页）。
   */
  const isArticleInlineMobile =
    contentType === "article" && articlePushDirection === "down" && isMobile;
  const [mobileInlineEntryId, setMobileInlineEntryId] = useState<string | null>(
    null,
  );
  useEffect(() => {
    /* 切内容类型 / 换方向 / 换设备档位时收起内联正文，避免状态串台 */
    setMobileInlineEntryId(null);
  }, [contentType, articlePushDirection, isMobile]);

  /**
   * 移动端详情页返回列表时，正文面板有两种离场方式，分别处理，避免「闪一下正文栏」：
   * - **应用内返回按钮**（`showList`，客户端导航）：保留 300ms 滑出动画。滑出过程中
   *   仍显示刚才那篇文章（`retainedDetailEntryId`），动画结束（`onTransitionEnd`，兜底
   *   1200ms）后再卸载成占位——否则立刻换成占位会在滑出时闪一块**空的正文栏**。
   * - **系统右滑手势 / 浏览器后退**（`popstate`）：iOS 已由系统做过一次原生滑动，这里再叠
   *   CSS 滑出会在「切回列表」的瞬间多绘一帧正文面板（真机复现：闪一下**带内容**的正文栏）。
   *   这类关闭改为**瞬时归位**（`transition-none`），并**立即**清空 retained，让正文/媒体/
   *   「已读 defer」的卸载时序恢复到「关闭即清理」。
   * 只有用户另选一篇时才替换；首次进入（无选中）时才是 null → 占位。
   */
  const [retainedDetailEntryId, setRetainedDetailEntryId] = useState<
    string | null
  >(selectedEntryId);

  // 关闭意图：区分「应用内返回（要滑出动画）」与「系统手势 / 浏览器后退（瞬时归位）」。
  // 默认 instant（任何未知关闭路径都瞬时，最不容易闪）；应用内返回按钮显式设为 slide。
  const closeIntentRef = useRef<"instant" | "slide">("instant");
  useEffect(() => {
    const onPopState = () => {
      closeIntentRef.current = "instant";
    };
    window.addEventListener("popstate", onPopState);
    return () => window.removeEventListener("popstate", onPopState);
  }, []);

  useEffect(() => {
    if (selectedEntryId) {
      setRetainedDetailEntryId(selectedEntryId);
      return;
    }
    // 已返回列表：瞬时关闭 → 立即清空（不等动画）；
    // 滑出关闭 → 等 transitionend（见下方 handler），兜底定时器防止 transitionend
    // 因 reduced-motion / 元素被隐藏而不触发导致离屏正文一直存活。
    if (closeIntentRef.current === "instant") {
      setRetainedDetailEntryId(null);
      return;
    }
    const timer = window.setTimeout(
      () => setRetainedDetailEntryId(null),
      1200,
    );
    return () => window.clearTimeout(timer);
  }, [selectedEntryId]);

  // 详情面板滑出动画结束、且已无选中条目时，把离屏正文卸载成占位（滑出路径用）。
  const handleDetailTransitionEnd = useCallback(
    (event: React.TransitionEvent<HTMLElement>) => {
      if (event.target !== event.currentTarget) return;
      if (event.propertyName !== "transform" && event.propertyName !== "translate")
        return;
      if (selectedEntryId !== null) return;
      setRetainedDetailEntryId(null);
    },
    [selectedEntryId],
  );

  const mobileDetailSectionRef = useRef<HTMLElement | null>(null);
  /** 清理自定义左滑返回加在详情 section 上的跟手 inline 样式 */
  const resetMobileSwipeBackVisual = useCallback(() => {
    applyMobileSwipeBackVisual(mobileDetailSectionRef.current, null);
  }, []);

  // 应用内返回按钮：标记为「滑出」再走 showList（客户端导航，保留滑出动画）。
  const handleMobileBack = useCallback(() => {
    resetMobileSwipeBackVisual();
    closeIntentRef.current = "slide";
    showList();
  }, [showList, resetMobileSwipeBackVisual]);

  // 左 15% 区右滑跟手返回：由 pager 驱动详情 section 的 translateX，露出下方的列表页；
  // 样式写入/清空复用 applyMobileSwipeBackVisual（单测覆盖）并同步到当前 section。
  const handleMobileSwipeBackDragOffset = useCallback(
    (offset: number | null, durationMs = 0) => {
      applyMobileSwipeBackVisual(
        mobileDetailSectionRef.current,
        offset,
        durationMs,
      );
    },
    [],
  );

  // 自定义左 15% 滑动返回：pager 先播 220ms 跟手收尾（拖到屏外），落点后再走
  // instant 关闭（不播 App 的 300ms 滑出），避免和主树原生返回观感不一致；
  // 顶部返回箭头仍走 handleMobileBack 保留滑出动画。
  const handleMobileSwipeBack = useCallback(() => {
    resetMobileSwipeBackVisual();
    closeIntentRef.current = "instant";
    showList();
  }, [showList, resetMobileSwipeBackVisual]);

  // 用 ref 记住上一次的 mobileView，判断「这一帧是不是正在关闭」。
  // 用 useLayoutEffect 在绘制前回写，避免快速 open→close 时读到旧值而误判。
  const prevMobileViewRef = useRef(mobileView);
  useLayoutEffect(() => {
    prevMobileViewRef.current = mobileView;
  }, [mobileView]);
  // 正在关闭、且是系统手势 / 浏览器后退（瞬时意图），才禁用过渡；
  // 应用内返回仍滑出；进入详情仍滑入。
  const isDetailInstantClose =
    prevMobileViewRef.current === "detail" &&
    mobileView === "list" &&
    closeIntentRef.current === "instant";

  // 桌面三栏的第三栏：Nextflux 式转场（reader-transition 批）。
  // 未选 → 首次选中 = 外层整块按方向推进；已选 → 换另一条 = 内层按方向整块推入；
  // 「无」档 / reduceMotion 则瞬时无位移。
  // 触发条件与数值见 entry-content/reader-transition.ts（抄自 Nextflux ArticleView.jsx L146-202）。
  const entryContent = (
    <EntryContentTransition entryId={selectedEntryId}>
      {selectedEntryId ? (
        <Suspense fallback={<EntryContentFallback />}>
          <LazyEntryContent
            key={selectedEntryId}
            entryId={selectedEntryId}
            contentType={contentType}
            tocSide={tocSide}
            tocDefaultExpanded={tocDefaultExpanded}
            tocOffsetY={tocOffsetY}
            tocPinned={tocPinned}
            onTocChange={handleTocChange}
            onClose={() => selectEntry(null)}
          />
        </Suspense>
      ) : (
        <EntryContentPlaceholder message={t("entry.select_article")} />
      )}
    </EntryContentTransition>
  );

  const mobileEntryContent = retainedDetailEntryId ? (
    contentType === "recommended" || contentType === "allview" ? (
      // 推荐 / 全部详情（文章 / 视频 / 播客混排）：与所有视图正文共用滑动切篇 pager；
      // 跟手返回只在文章视图正文启用，这里不传 onBack（顶栏返回按钮照常走 handleMobileBack）。
      <MobileEntryPager
        entryId={retainedDetailEntryId}
        active={mobileView === "detail"}
        renderEntry={(id, { pageActive, arrivedBySwitch }) => (
          <RecommendedDetail
            key={id}
            entryId={id}
            view={contentType === "allview" ? "allview" : "recommended"}
            isMobile
            pageActive={pageActive}
            arrivedBySwitch={arrivedBySwitch}
            onBack={handleMobileBack}
            onSelectFeedFromEntry={handleJumpToFeed}
            tocSide={tocSide}
            tocDefaultExpanded={tocDefaultExpanded}
            tocOffsetY={tocOffsetY}
            tocPinned={tocPinned}
            onTocChange={handleTocChange}
          />
        )}
      />
    ) : (
      // 普通详情（文章 / 通知 / 社交等）：左右滑动 1:1 跟手切换上下篇。
      // 跟手返回只在文章视图正文生效；其它视图整屏都归滑动切篇。
      <MobileEntryPager
        entryId={retainedDetailEntryId}
        active={mobileView === "detail"}
        {...getMobileEntryPagerBackProps(
          contentType,
          handleMobileSwipeBack,
          handleMobileSwipeBackDragOffset,
        )}
        renderEntry={(id, { pageActive, arrivedBySwitch }) => (
          <Suspense fallback={<EntryContentFallback />}>
            <LazyEntryContent
              entryId={id}
              contentType={contentType}
              isMobile
              pageActive={pageActive}
              arrivedBySwitch={arrivedBySwitch}
              tocSide={tocSide}
              tocDefaultExpanded={tocDefaultExpanded}
              tocOffsetY={tocOffsetY}
              tocPinned={tocPinned}
              onTocChange={handleTocChange}
              onBack={handleMobileBack}
            />
          </Suspense>
        )}
      />
    )
  ) : (
    <EntryContentPlaceholder message={t("entry.select_article")} />
  );

  /**
   * 中栏条目列表（默认三栏布局那一份）。
   *
   * 单独提出来是给 56-28 的插件视图当**回落**用：`?view=` 认不出（插件停用 / 卸载 /
   * 手写错）时要落到「文章」这一屏，而不是一块白屏。两处必须是同一个元素，
   * 否则回落的列表与正常列表的行为会悄悄分叉。
   */
  const desktopEntryList = (
    <EntryList
      selection={selection}
      selectedEntryId={selectedEntryId}
      onSelectEntry={selectEntry}
      onMarkAllRead={handleMarkAllRead}
      onToggleStarred={handleToggleStarred}
      unreadOnly={unreadOnly}
      onToggleUnreadOnly={toggleUnreadOnly}
      onCloseEntry={() => selectEntry(null)}
      onToggleStarredViewOnly={handleToggleStarredViewOnly}
      contentType={contentType}
      isTablet={isTablet}
      onToggleSidebar={toggleSidebarVisible}
      sidebarVisible={sidebarVisible}
      onSelectFeedFromEntry={handleJumpToFeed}
      feedJumpBackHref={jumpBackHref}
      onBackFromFeedJump={handleBackFromFeedJump}
      /* 合列模式（向下）：正文接在被点那一行后面，共用列表那条滚动条 */
      renderInlineContent={
        isArticleInlineLayout
          ? (scrollRef, options) =>
              selectedEntryId ? (
                <div className="pb-10">
                  <Suspense fallback={<EntryContentFallback />}>
                    <LazyEntryContent
                      key={selectedEntryId}
                      entryId={selectedEntryId}
                      contentType={contentType}
                      embedded
                      showAuxiliary
                      containerRef={scrollRef}
                      headerBackgroundBlur={headerBackgroundBlurFor(articlePaneStyle)}
                      headerBackgroundRoundedTop={headerBackgroundRoundedTopFor(
                        articlePaneStyle,
                        options.paneAtTop,
                      )}
                      onClose={() => selectEntry(null)}
                    />
                  </Suspense>
                </div>
              ) : null
          : undefined
      }
    />
  );

  // Redirect root to /all with first visible type (must be after ALL hooks including useCallback)
  if (location === "/") {
    // 等待 appearanceSettings 加载完成再跳转，避免先跳 article 再跳正确类型
    if (isAppearanceLoading) {
      return <div className="h-full bg-background" />;
    }
    const defaultView = visibleViewTypes[0] ?? "article";
    if (defaultView === "favorites") {
      return <Redirect to="/favorites" replace />;
    }
    return <Redirect to={`/all?type=${defaultView}`} replace />;
  }

  // 等待 appearanceSettings 加载完成，避免显示默认三视图的闪烁
  if (isAppearanceLoading) {
    return <div className="h-full bg-background" />;
  }

  // Sidebar component (shared between mobile and desktop)
  const sidebarContent = (
    <Sidebar
      onAddClick={handleAddClick}
      selection={selection}
      onSelectFeed={handleSelectFeed}
      onSelectFolder={handleSelectFolder}
      onSelectAll={handleSelectAll}
      onPrefetchView={prefetchView}
      favoritesActive={selection.type === "favorites"}
      onSelectFavorites={handleSelectFavorites}
      contentType={contentType}
      appearanceSettings={appearanceSettings}
      // 56-28：视图切换器里的「插件」分组（清单 / 当前选中 / 点击切换）
      pluginViews={pluginViewRoute.views}
      activePluginView={pluginViewRoute.activeKey}
      onSelectPluginView={pluginViewRoute.openView}
      // 手机默认隐藏侧栏里重复的视图切换器（设置 → 外观 → 移动端样式可开）
      showContentTypeSwitcher={!isMobile || mobileSidebarShowViews}
      // 移动端：侧栏里的设置/资料弹窗打开时先关 Sheet，否则 Sheet 的滚动锁
      // 会吃掉弹窗内容区的滚动（移动端设置滑不动，2026-09-20）。
      onRequestClose={closeSidebar}
    />
  );

  /**
   * 56-28：插件视图接管主内容区。
   *
   * 判据是「地址栏里有 `?view=`」而不是 `status === "resolved"` —— 清单还没回来时
   * （loading）与认不出的值（unknown，钩子会把参数摘掉）也要走这一支：
   * 前者给空底避免「先画内置列表再跳」，后者把回落交给 `PluginViewOutlet` 的 fallback。
   */
  if (pluginViewRoute.resolution.status !== "none") {
    /** 沙箱里的「切视图 / 打开条目 / 打开设置」：条目走宿主的选中（会离开插件视图），视图就地在插件内切，设置打开宿主设置弹窗的插件标签页 */
    const handlePluginNavigate = createPluginNavigate({
      selectEntry,
      openView: (viewId) => {
        const owner =
          pluginViewRoute.resolution.status === "resolved"
            ? pluginViewRoute.resolution.view.plugin
            : "";
        if (owner) pluginViewRoute.openView(`${owner}:${viewId}`);
      },
    });

    const pluginOutlet = (
      <PluginViewOutlet
        resolution={pluginViewRoute.resolution}
        entry={pluginViewRoute.entry ?? undefined}
        fallback={desktopEntryList}
        onExit={pluginViewRoute.closeView}
        onSelectEntry={(entryId) => selectEntry(entryId)}
        onNavigate={handlePluginNavigate}
      />
    );

    if (isMobile) {
      return (
        <div className="flex h-[var(--app-dvh)] flex-col bg-background">
          <header className="shrink-0 border-b border-border/45 bg-background/88 pt-[env(safe-area-inset-top)] backdrop-blur-xl">
            <div className="flex h-11 items-center gap-1 px-1.5">
              <button
                type="button"
                onClick={openSidebar}
                aria-label={t("actions.show_sidebar")}
                className="-ml-1.5 flex size-11 shrink-0 items-center justify-center rounded-full text-foreground active:bg-item-hover"
              >
                <MenuIcon className="size-5" />
              </button>
              <div className="min-w-0 flex-1 px-1">
                <div className="truncate text-[15px] font-semibold leading-5 text-foreground">
                  {t("plugins.plugin_view_badge")}
                </div>
              </div>
              <button
                type="button"
                onClick={() => setIsSearchOpen(true)}
                aria-label={t("search.title")}
                className="-mr-1.5 flex size-11 shrink-0 items-center justify-center rounded-full text-foreground active:bg-item-hover"
              >
                <SearchIcon className="size-5" />
              </button>
            </div>
          </header>
          <div className="min-h-0 flex-1 overflow-hidden pb-[calc(var(--mobile-tab-bar-h)+env(safe-area-inset-bottom))]">{pluginOutlet}</div>
          <MobileTabBar
            contentType={contentType}
            visibleViewTypes={visibleViewTypes}
            onSelect={handleMobileTabSelect}
            favoritesActive={selection.type === "favorites"}
            onSelectFavorites={handleSelectFavorites}
            favoritesCount={favoriteCount}
          />
          <ScrollToTopZone />
          {contentType === "picture" && <Lightbox />}
          {contentType !== "picture" && (
            <>
              <ImagePreview />
            </>
          )}
          {/* 侧栏开关走模块级 store（useMobileLayout），这里不传 open：
              开关只让 Sheet 自己重渲染，App / EntryList 不跟着 commit */}
          <Sheet>{sidebarContent}</Sheet>
          <ShortcutsHelpDialog
            open={isShortcutsOpen}
            onOpenChange={(open) => shortcutsHelp.set(open)}
          />
          <SearchModal open={isSearchOpen} onOpenChange={setIsSearchOpen} />
        </div>
      );
    }

    return (
      <>
        <ThreeColumnLayout
          sidebar={sidebarContent}
          list={null}
          content={pluginOutlet}
          hideList
          showSidebar={showSidebar}
        />
        <ShortcutsHelpDialog
          open={isShortcutsOpen}
          onOpenChange={(open) => shortcutsHelp.set(open)}
        />
        <SearchModal open={isSearchOpen} onOpenChange={setIsSearchOpen} />
      </>
    );
  }

  // Mobile layout - Sheet is rendered once at the top level to prevent animation flickering
  if (isMobile) {
    // Determine mobile content based on current route/mode
    let mobileContent: React.ReactNode;

    if (isAddFeedPath(location)) {
      mobileContent = (
        <div className="h-full safe-area-top">
          <AddFeedPage
            onClose={handleCloseAddFeed}
            contentType={addFeedContentType}
          />
        </div>
      );
    } else if (selection.type === "favorites") {
      mobileContent = (
        <div className="mobile-reading-stack relative min-h-[var(--app-dvh)] w-screen max-w-full bg-background">
          <section
            className={cn(
              "mobile-list-page min-h-[var(--app-dvh)] bg-background",
              mobileView === "detail" && "pointer-events-none select-none",
            )}
            aria-hidden={mobileView === "detail"}
            inert={mobileView === "detail" ? true : undefined}
          >
            <FavoritesList
              selectedFavoriteId={selectedEntryId}
              onSelectFavorite={(id) => selectFavorite(id)}
              onOpenSources={handleOpenFavoriteSources}
              isMobile
              isActive={mobileView !== "detail"}
              onMenuClick={openSidebar}
            />
          </section>
          <section
            className={cn(
              "mobile-detail-page fixed inset-0 z-30 h-[100dvh] overflow-hidden bg-background",
              isDetailInstantClose || mobileDetailNoMotion
                ? "transition-none"
                : "transition-transform duration-300 ease-out",
              mobileView === "detail"
                ? mobileDetailVertical
                  ? "translate-y-0"
                  : "translate-x-0"
                : mobileDetailVertical
                  ? "pointer-events-none translate-y-full"
                  : "pointer-events-none translate-x-full",
            )}
            aria-hidden={mobileView !== "detail"}
            inert={mobileView !== "detail" ? true : undefined}
            onTransitionEnd={handleDetailTransitionEnd}
          >
            {retainedDetailEntryId ? (
              <FavoritesDetail
                favoriteId={retainedDetailEntryId}
                onClose={handleMobileBack}
                onBack={handleMobileBack}
                isMobile
              />
            ) : (
              <EntryContentPlaceholder message={t("favorites.select_item")} />
            )}
          </section>
          <FavoritesSourcesDialog
            open={favoritesSourcesOpen}
            onOpenChange={setFavoritesSourcesOpen}
          />
        </div>
      );
    } else if (contentType === "picture") {
      mobileContent = (
        <div className="min-h-[var(--app-dvh)] bg-background pb-[calc(var(--mobile-tab-bar-h)+env(safe-area-inset-bottom))]">
          <PictureMasonry
            selection={selection}
            contentType={contentType}
            unreadOnly={unreadOnly}
            onToggleUnreadOnly={toggleUnreadOnly}
            onMarkAllRead={handleMarkAllRead}
            onToggleStarred={handleToggleStarred}
            isMobile
            isActive={mobileView !== "detail"}
            onMenuClick={openSidebar}
            onSelectFeedFromEntry={handleJumpToFeed}
            feedJumpBackHref={jumpBackHref}
            onBackFromFeedJump={handleBackFromFeedJump}
            onSearchClick={() => setIsSearchOpen(true)}
          />
        </div>
      );
    } else if (contentType === "podcast") {
      mobileContent = (
        <div className="mobile-reading-stack relative min-h-[var(--app-dvh)] w-screen max-w-full bg-background">
          <section
            className={cn(
              "mobile-list-page min-h-[var(--app-dvh)] bg-background pb-[calc(var(--mobile-tab-bar-h)+env(safe-area-inset-bottom))]",
              mobileView === "detail" && "pointer-events-none select-none",
            )}
            aria-hidden={mobileView === "detail"}
            inert={mobileView === "detail" ? true : undefined}
          >
            <PodcastList
              selection={selection}
              contentType={contentType}
              unreadOnly={unreadOnly}
              onToggleUnreadOnly={toggleUnreadOnly}
              onMarkAllRead={handleMarkAllRead}
              onToggleStarred={handleToggleStarred}
              selectedEntryId={selectedEntryId}
              onSelectEntry={selectEntry}
              isMobile
              isActive={mobileView !== "detail"}
              onMenuClick={openSidebar}
              onSelectFeedFromEntry={handleJumpToFeed}
              feedJumpBackHref={jumpBackHref}
              onBackFromFeedJump={handleBackFromFeedJump}
              onSearchClick={() => setIsSearchOpen(true)}
            />
          </section>
          <section
            className={cn(
              "mobile-detail-page fixed inset-0 z-30 h-[var(--app-dvh)] overflow-hidden bg-background",
              isDetailInstantClose
                ? "transition-none"
                : "transition-transform duration-300 ease-out",
              mobileView === "detail"
                ? mobileDetailVertical
                  ? "translate-y-0"
                  : "translate-x-0"
                : mobileDetailVertical
                  ? "pointer-events-none translate-y-full"
                  : "pointer-events-none translate-x-full",
            )}
            aria-hidden={mobileView !== "detail"}
            inert={mobileView !== "detail" ? true : undefined}
            onTransitionEnd={handleDetailTransitionEnd}
          >
            {retainedDetailEntryId ? (
              <MobileEntryPager
                entryId={retainedDetailEntryId}
                active={mobileView === "detail"}
                renderEntry={(id, { pageActive, arrivedBySwitch }) => (
                  <PodcastDetail
                    key={id}
                    entryId={id}
                    onBack={handleMobileBack}
                    isMobile
                    pageActive={pageActive}
                    arrivedBySwitch={arrivedBySwitch}
                    onSelectFeedFromEntry={handleJumpToFeed}
                  />
                )}
              />
            ) : (
              <EntryContentPlaceholder message={t("podcast.select_episode")} />
            )}
          </section>
        </div>
      );
    } else if (contentType === "video") {
      mobileContent = (
        <div className="mobile-reading-stack relative min-h-[var(--app-dvh)] w-screen max-w-full bg-background">
          <section
            className={cn(
              "mobile-list-page min-h-[var(--app-dvh)] bg-background pb-[calc(var(--mobile-tab-bar-h)+env(safe-area-inset-bottom))]",
              mobileView === "detail" && "pointer-events-none select-none",
            )}
            aria-hidden={mobileView === "detail"}
            inert={mobileView === "detail" ? true : undefined}
          >
            <VideoGrid
              selection={selection}
              contentType={contentType}
              unreadOnly={unreadOnly}
              onToggleUnreadOnly={toggleUnreadOnly}
              onMarkAllRead={handleMarkAllRead}
              onToggleStarred={handleToggleStarred}
              selectedEntryId={selectedEntryId}
              onSelectEntry={selectEntry}
              isMobile
              isActive={mobileView !== "detail"}
              onMenuClick={openSidebar}
              onSelectFeedFromEntry={handleJumpToFeed}
              feedJumpBackHref={jumpBackHref}
              onBackFromFeedJump={handleBackFromFeedJump}
              onSearchClick={() => setIsSearchOpen(true)}
            />
          </section>
          <section
            className={cn(
              "mobile-detail-page fixed inset-0 z-30 h-[var(--app-dvh)] overflow-hidden bg-background",
              isDetailInstantClose
                ? "transition-none"
                : "transition-transform duration-300 ease-out",
              mobileView === "detail"
                ? mobileDetailVertical
                  ? "translate-y-0"
                  : "translate-x-0"
                : mobileDetailVertical
                  ? "pointer-events-none translate-y-full"
                  : "pointer-events-none translate-x-full",
            )}
            aria-hidden={mobileView !== "detail"}
            inert={mobileView !== "detail" ? true : undefined}
            onTransitionEnd={handleDetailTransitionEnd}
          >
            {retainedDetailEntryId ? (
              <MobileEntryPager
                entryId={retainedDetailEntryId}
                active={mobileView === "detail"}
                renderEntry={(id, { pageActive, arrivedBySwitch }) => (
                  <VideoDetail
                    key={id}
                    entryId={id}
                    onBack={handleMobileBack}
                    isMobile
                    pageActive={pageActive}
                    arrivedBySwitch={arrivedBySwitch}
                  />
                )}
              />
            ) : (
              <EntryContentPlaceholder message={t("video.select_video")} />
            )}
          </section>
        </div>
      );
    } else {
      // List and detail views rendered together, controlled by CSS
      mobileContent = (
        <div className="mobile-reading-stack relative min-h-[var(--app-dvh)] w-screen max-w-full bg-background">
          {/* The list stays mounted in normal document flow to preserve state. */}
          <section
            className={cn(
              "mobile-list-page min-h-[var(--app-dvh)] bg-background pb-[calc(var(--mobile-tab-bar-h)+env(safe-area-inset-bottom))]",
              mobileView === "detail" && "pointer-events-none select-none",
            )}
            aria-hidden={mobileView === "detail"}
            inert={mobileView === "detail" ? true : undefined}
          >
            <EntryList
              selection={selection}
              selectedEntryId={
                isArticleInlineMobile ? mobileInlineEntryId : selectedEntryId
              }
              onSelectEntry={
                isArticleInlineMobile ? setMobileInlineEntryId : selectEntry
              }
              onMarkAllRead={handleMarkAllRead}
              onToggleStarred={handleToggleStarred}
              unreadOnly={unreadOnly}
              onToggleUnreadOnly={toggleUnreadOnly}
              onToggleStarredViewOnly={handleToggleStarredViewOnly}
              onCloseEntry={
                isArticleInlineMobile
                  ? () => setMobileInlineEntryId(null)
                  : () => selectEntry(null)
              }
              contentType={contentType}
              isMobile
              isActive={mobileView === "list"}
              onMenuClick={openSidebar}
              onSelectFeedFromEntry={handleJumpToFeed}
              feedJumpBackHref={jumpBackHref}
              onBackFromFeedJump={handleBackFromFeedJump}
              onSearchClick={() => setIsSearchOpen(true)}
              /* 移动端「向下」合列：正文接在被点行后，和列表一条滚动条 */
              renderInlineContent={
                isArticleInlineMobile
                  ? (scrollRef, options) =>
                      mobileInlineEntryId ? (
                        <div className="pb-10">
                          <Suspense fallback={<EntryContentFallback />}>
                            <LazyEntryContent
                              key={mobileInlineEntryId}
                              entryId={mobileInlineEntryId}
                              contentType={contentType}
                              embedded
                              showAuxiliary
                              isMobile
                              containerRef={scrollRef}
                              headerStickyTopClassName={options.headerStickyTop}
                              headerBackgroundBlur={headerBackgroundBlurFor(articlePaneStyle)}
                              headerBackgroundRoundedTop={headerBackgroundRoundedTopFor(
                                articlePaneStyle,
                                options.paneAtTop,
                              )}
                              onClose={() => setMobileInlineEntryId(null)}
                            />
                          </Suspense>
                        </div>
                      ) : null
                  : undefined
              }
            />
          </section>
          {/* Detail remains an internal scroller and slides over the document list.
              高度固定用 100dvh（可视视口），**不要**用 var(--app-dvh)：
              standalone PWA 下 --app-dvh 被覆盖成 100lvh，iOS 实测 100lvh 比可视区高约 40pt
              （iPhone 390×844 上 lvh≈885、dvh=844）。本 section 带 translate transform，
              会成为内部 absolute 胶囊与 fixed「回到顶部」的包含块；用 lvh 会把两者一起锚到
              超高 section 的底边，沉到 home indicator 之下（桌面 F12 display-mode:browser 用 dvh
              所以正常）。用 100dvh 让包含块等于可视底，两者都回到安全区之上。 */}
          <section
            ref={mobileDetailSectionRef}
            className={cn(
              "mobile-detail-page fixed inset-0 z-30 h-[100dvh] overflow-hidden bg-background",
              isDetailInstantClose || mobileDetailNoMotion
                ? "transition-none"
                : "transition-transform duration-300 ease-out",
              mobileView === "detail"
                ? mobileDetailVertical
                  ? "translate-y-0"
                  : "translate-x-0"
                : mobileDetailVertical
                  ? "pointer-events-none translate-y-full"
                  : "pointer-events-none translate-x-full",
            )}
            aria-hidden={mobileView !== "detail"}
            inert={mobileView !== "detail" ? true : undefined}
            onTransitionEnd={handleDetailTransitionEnd}
          >
            {mobileEntryContent}
          </section>
        </div>
      );
    }

    return (
      <>
        {mobileContent}
        {!isAddFeedPath(location) ? (
          <MobileTabBar
            contentType={contentType}
            visibleViewTypes={visibleViewTypes}
            onSelect={handleMobileTabSelect}
            favoritesActive={selection.type === "favorites"}
            onSelectFavorites={handleSelectFavorites}
            favoritesCount={favoriteCount}
          />
        ) : null}
        <ScrollToTopZone />
        {/* Lightbox for picture mode（推荐视图混排里的照片叠卡也用同一个灯箱） */}
        {contentType === "picture" && <Lightbox />}
        {(contentType === "recommended" || contentType === "allview") && (
          <Lightbox />
        )}
        {/* ImagePreview for article/notification mode */}
        {contentType !== "picture" && (
          <>
            <ImagePreview />
          </>
        )}
        {/* Sheet rendered once to prevent animation flickering on route/mode changes；
            开关走 useMobileLayout 的模块级 store，只让 Sheet 自己重渲染 */}
        <Sheet>{sidebarContent}</Sheet>
        <ShortcutsHelpDialog
          open={isShortcutsOpen}
          onOpenChange={(open) => shortcutsHelp.set(open)}
        />
        <SearchModal open={isSearchOpen} onOpenChange={setIsSearchOpen} />
      </>
    );
  }

  // Desktop layout
  if (isAddFeedPath(location)) {
    return (
      <ThreeColumnLayout
        sidebar={sidebarContent}
        list={null}
        content={
          <AddFeedPage
            onClose={handleCloseAddFeed}
            contentType={addFeedContentType}
          />
        }
        hideList
        showSidebar={showSidebar}
      />
    );
  }

  // Desktop favorites mode —— 三栏：收藏列表 + 收藏详情（数据不是 entries，单独一条分支）
  if (selection.type === "favorites") {
    return (
      <>
        <ThreeColumnLayout
          sidebar={sidebarContent}
          list={
            <FavoritesList
              selectedFavoriteId={selectedEntryId}
              onSelectFavorite={(id) => selectFavorite(id)}
              onOpenSources={handleOpenFavoriteSources}
              isTablet={isTablet}
              onToggleSidebar={toggleSidebarVisible}
              sidebarVisible={sidebarVisible}
            />
          }
          content={
            <FavoritesDetail
              favoriteId={selectedEntryId}
              onClose={() => selectFavorite(null)}
            />
          }
          showSidebar={showSidebar}
        />
        <FavoritesSourcesDialog
          open={favoritesSourcesOpen}
          onOpenChange={setFavoritesSourcesOpen}
        />
        <ShortcutsHelpDialog
          open={isShortcutsOpen}
          onOpenChange={(open) => shortcutsHelp.set(open)}
        />
        <SearchModal open={isSearchOpen} onOpenChange={setIsSearchOpen} />
      </>
    );
  }

  // Desktop social mode —— 两栏（对齐 Folo：SocialMedia 是 wideMode 视图，没有独立列表列；
  // 选中条目时内容在主列内替换时间线，而不是占用第三列）
  if (contentType === "social") {
    return (
      <>
        <ThreeColumnLayout
          sidebar={sidebarContent}
          list={null}
          content={
            /* 列表**常驻**：选中条目时只把详情盖在上面，不卸载列表。
               原来这里是「详情 or 列表」二选一 —— 点开条目会整块卸载 EntryList，关闭时重新挂载，
               滚动位置只能靠模块级 map 还原，表现就是「关掉详情后列表自己往上滚了」（用户报的 BUG-1）。
               移动端那段早就用「列表保持挂载以保留状态」，这里与它对齐。 */
            <div className="relative h-full min-h-0">
              <section
                className={cn(
                  "h-full min-h-0",
                  selectedEntryId && "pointer-events-none select-none",
                )}
                aria-hidden={selectedEntryId ? true : undefined}
                inert={selectedEntryId ? true : undefined}
              >
                <EntryList
                  selection={selection}
                  selectedEntryId={selectedEntryId}
                  onSelectEntry={selectEntry}
                  onMarkAllRead={handleMarkAllRead}
                  onToggleStarred={handleToggleStarred}
                  unreadOnly={unreadOnly}
                  onToggleUnreadOnly={toggleUnreadOnly}
                  onToggleStarredViewOnly={handleToggleStarredViewOnly}
                  onCloseEntry={() => selectEntry(null)}
                  contentType={contentType}
                  isActive={!selectedEntryId}
                  isTablet={isTablet}
                  onToggleSidebar={toggleSidebarVisible}
                  sidebarVisible={sidebarVisible}
                  onSelectFeedFromEntry={handleJumpToFeed}
                  feedJumpBackHref={jumpBackHref}
                  onBackFromFeedJump={handleBackFromFeedJump}
                  />
              </section>

              {selectedEntryId && (
                <section className={cn("absolute inset-0 z-10 overflow-hidden", detailPaneBackgroundClass)}>
                  <Suspense fallback={<EntryContentFallback />}>
                    <LazyEntryContent
                      key={selectedEntryId}
                      entryId={selectedEntryId}
                      contentType={contentType}
                      tocSide={tocSide}
                      tocDefaultExpanded={tocDefaultExpanded}
                      tocOffsetY={tocOffsetY}
                      tocPinned={tocPinned}
                      onTocChange={handleTocChange}
                      onBack={() => selectEntry(null)}
                    />
                  </Suspense>
                </section>
              )}
            </div>
          }
          hideList
          showSidebar={showSidebar}
        />
        <ImagePreview />
        <ShortcutsHelpDialog
          open={isShortcutsOpen}
          onOpenChange={(open) => shortcutsHelp.set(open)}
        />
        <SearchModal open={isSearchOpen} onOpenChange={setIsSearchOpen} />
      </>
    );
  }

  // Desktop recommended / allview mode —— 两栏（侧栏 + 混排流），没有常驻第三栏；
  // 列表常驻不卸载，点某条只在流上盖一层详情，并按被点条目所属类型复用对应详情样式。
  if (contentType === "recommended" || contentType === "allview") {
    return (
      <>
        <ThreeColumnLayout
          sidebar={sidebarContent}
          list={null}
          content={
            <div className="relative h-full min-h-0">
              <section
                className={cn(
                  "h-full min-h-0",
                  selectedEntryId && "pointer-events-none select-none",
                )}
                aria-hidden={selectedEntryId ? true : undefined}
                inert={selectedEntryId ? true : undefined}
              >
                <EntryList
                  selection={selection}
                  selectedEntryId={selectedEntryId}
                  onSelectEntry={selectEntry}
                  onMarkAllRead={handleMarkAllRead}
                  onToggleStarred={handleToggleStarred}
                  unreadOnly={unreadOnly}
                  onToggleUnreadOnly={toggleUnreadOnly}
                  onToggleStarredViewOnly={handleToggleStarredViewOnly}
                  onCloseEntry={() => selectEntry(null)}
                  contentType={contentType}
                  isActive={!selectedEntryId}
                  isTablet={isTablet}
                  onToggleSidebar={toggleSidebarVisible}
                  sidebarVisible={sidebarVisible}
                  onSelectFeedFromEntry={handleJumpToFeed}
                  feedJumpBackHref={jumpBackHref}
                  onBackFromFeedJump={handleBackFromFeedJump}
                />
              </section>

              {selectedEntryId && (
                <section
                  data-testid="recommended-detail-pane"
                  className={cn("absolute inset-0 z-10 overflow-hidden", detailPaneBackgroundClass)}
                >
                  <RecommendedDetail
                    key={selectedEntryId}
                    entryId={selectedEntryId}
                    view={contentType === "allview" ? "allview" : "recommended"}
                    onBack={() => selectEntry(null)}
                    onSelectFeedFromEntry={handleJumpToFeed}
                    tocSide={tocSide}
                    tocDefaultExpanded={tocDefaultExpanded}
                    tocOffsetY={tocOffsetY}
                    tocPinned={tocPinned}
                    onTocChange={handleTocChange}
                  />
                </section>
              )}
            </div>
          }
          hideList
          showSidebar={showSidebar}
        />
        <ImagePreview />
        <ShortcutsHelpDialog
          open={isShortcutsOpen}
          onOpenChange={(open) => shortcutsHelp.set(open)}
        />
        <SearchModal open={isSearchOpen} onOpenChange={setIsSearchOpen} />
        <Lightbox />
      </>
    );
  }

  // Desktop picture mode - two column layout
  if (contentType === "picture") {
    return (
      <>
        <ThreeColumnLayout
          sidebar={sidebarContent}
          list={null}
          content={
            <PictureMasonry
              selection={selection}
              contentType={contentType}
              unreadOnly={unreadOnly}
              onToggleUnreadOnly={toggleUnreadOnly}
              onMarkAllRead={handleMarkAllRead}
              onToggleStarred={handleToggleStarred}
              isTablet={isTablet}
              onToggleSidebar={toggleSidebarVisible}
              sidebarVisible={sidebarVisible}
              onSelectFeedFromEntry={handleJumpToFeed}
              feedJumpBackHref={jumpBackHref}
              onBackFromFeedJump={handleBackFromFeedJump}
            />
          }
          hideList
          showSidebar={showSidebar}
        />
        <Lightbox />
      </>
    );
  }

  // Desktop podcast mode (issue #13) - two column layout (sidebar + episode list);
  // 列表常驻不卸载，点某集只在列表上盖一层播放页。
  if (contentType === "podcast") {
    return (
      <>
        <ThreeColumnLayout
          sidebar={sidebarContent}
          list={null}
          content={
            <div className="relative h-full min-h-0">
              <section
                className={cn(
                  "h-full min-h-0",
                  selectedEntryId && "pointer-events-none select-none",
                )}
                aria-hidden={selectedEntryId ? true : undefined}
                inert={selectedEntryId ? true : undefined}
              >
                <PodcastList
                  selection={selection}
                  contentType={contentType}
                  unreadOnly={unreadOnly}
                  onToggleUnreadOnly={toggleUnreadOnly}
                  onMarkAllRead={handleMarkAllRead}
                  onToggleStarred={handleToggleStarred}
                  selectedEntryId={selectedEntryId}
                  onSelectEntry={selectEntry}
                  isActive={!selectedEntryId}
                  isTablet={isTablet}
                  onToggleSidebar={toggleSidebarVisible}
                  sidebarVisible={sidebarVisible}
                  onSelectFeedFromEntry={handleJumpToFeed}
                  feedJumpBackHref={jumpBackHref}
                  onBackFromFeedJump={handleBackFromFeedJump}
                />
              </section>

              {selectedEntryId && (
                <section className={cn("absolute inset-0 z-10 overflow-hidden", detailPaneBackgroundClass)}>
                  <PodcastDetail
                    entryId={selectedEntryId}
                    onBack={() => selectEntry(null)}
                    onSelectFeedFromEntry={handleJumpToFeed}
                  />
                </section>
              )}
            </div>
          }
          hideList
          showSidebar={showSidebar}
        />
        <ImagePreview />
        <ShortcutsHelpDialog
          open={isShortcutsOpen}
          onOpenChange={(open) => shortcutsHelp.set(open)}
        />
        <SearchModal open={isSearchOpen} onOpenChange={setIsSearchOpen} />
      </>
    );
  }

  // Desktop video mode - two column layout (sidebar + full-width grid);
  // 列表常驻不卸载，点卡片只在网格上盖一层详情。
  if (contentType === "video") {
    return (
      <>
        <ThreeColumnLayout
          sidebar={sidebarContent}
          list={null}
          content={
            <div className="relative h-full min-h-0">
              <section
                className={cn(
                  "h-full min-h-0",
                  selectedEntryId && "pointer-events-none select-none",
                )}
                aria-hidden={selectedEntryId ? true : undefined}
                inert={selectedEntryId ? true : undefined}
              >
                <VideoGrid
                  selection={selection}
                  contentType={contentType}
                  unreadOnly={unreadOnly}
                  onToggleUnreadOnly={toggleUnreadOnly}
                  onMarkAllRead={handleMarkAllRead}
                  onToggleStarred={handleToggleStarred}
                  selectedEntryId={selectedEntryId}
                  onSelectEntry={selectEntry}
                  isActive={!selectedEntryId}
                  isTablet={isTablet}
                  onToggleSidebar={toggleSidebarVisible}
                  sidebarVisible={sidebarVisible}
                  onSelectFeedFromEntry={handleJumpToFeed}
                  feedJumpBackHref={jumpBackHref}
                  onBackFromFeedJump={handleBackFromFeedJump}
                />
              </section>

              {selectedEntryId && (
                <section className={cn("absolute inset-0 z-10 overflow-hidden", detailPaneBackgroundClass)}>
                  <VideoDetail
                    entryId={selectedEntryId}
                    onBack={() => selectEntry(null)}
                  />
                </section>
              )}
            </div>
          }
          hideList
          showSidebar={showSidebar}
        />
        <ImagePreview />
        <ShortcutsHelpDialog
          open={isShortcutsOpen}
          onOpenChange={(open) => shortcutsHelp.set(open)}
        />
        <SearchModal open={isSearchOpen} onOpenChange={setIsSearchOpen} />
      </>
    );
  }

  // Desktop notification mode —— 24-8：两栏（侧栏 + 时间线，参照 social/picture），
  // 不再渲染第三栏详情；点条目只在时间线内展开（正文级完整渲染 + 固定高度容器）。
  if (contentType === "notification") {
    return (
      <>
        <ThreeColumnLayout
          sidebar={sidebarContent}
          list={null}
          content={
            <EntryList
              selection={selection}
              selectedEntryId={selectedEntryId}
              onSelectEntry={selectEntry}
              onMarkAllRead={handleMarkAllRead}
              onToggleStarred={handleToggleStarred}
              unreadOnly={unreadOnly}
              onToggleUnreadOnly={toggleUnreadOnly}
              onCloseEntry={() => selectEntry(null)}
              onToggleStarredViewOnly={handleToggleStarredViewOnly}
              contentType={contentType}
              isTablet={isTablet}
              onToggleSidebar={toggleSidebarVisible}
              sidebarVisible={sidebarVisible}
              onSelectFeedFromEntry={handleJumpToFeed}
              feedJumpBackHref={jumpBackHref}
              onBackFromFeedJump={handleBackFromFeedJump}
            />
          }
          hideList
          showSidebar={showSidebar}
        />
        <ImagePreview />
        <ShortcutsHelpDialog
          open={isShortcutsOpen}
          onOpenChange={(open) => shortcutsHelp.set(open)}
        />
        <SearchModal open={isSearchOpen} onOpenChange={setIsSearchOpen} />
      </>
    );
  }

  return (
    <>
      <ThreeColumnLayout
        sidebar={sidebarContent}
        list={desktopEntryList}
        content={entryContent}
        showSidebar={showSidebar}
        hideContent={isArticleCoverLayout && !selectedEntryId}
        coverList={isArticleCoverLayout}
        /* 「向下」合列：没有第三栏，正文由列表自己接在末尾（共用一条滚动条） */
        inlineContent={isArticleInlineLayout}
      />
      <ImagePreview />
      <ShortcutsHelpDialog
        open={isShortcutsOpen}
        onOpenChange={(open) => shortcutsHelp.set(open)}
      />
      <SearchModal open={isSearchOpen} onOpenChange={setIsSearchOpen} />
    </>
  );
}

function AppContent() {
  const [location, navigate] = useLocation();
  const {
    isLoading,
    isAuthenticated,
    needsRegistration,
    needsLogin,
    isNetworkError,
    error,
    shouldRedirectToRoot,
    login,
    register,
    retry,
    clearError,
    consumeRootRedirect,
  } = useAuth();
  // 全局加载一次自托管字体（@font-face 注入 <head>），保证列表卡片、正文等处都能用。
  useLocalFonts();

  useEffect(() => {
    if (!shouldRedirectToRoot) {
      return;
    }
    if (location !== "/") {
      navigate("/", { replace: true });
    }
    consumeRootRedirect();
  }, [shouldRedirectToRoot, location, navigate, consumeRootRedirect]);

  if (isLoading) {
    return <LoadingScreen />;
  }

  if (isNetworkError) {
    return <NetworkErrorPage onRetry={retry} />;
  }

  if (needsRegistration) {
    return (
      <RegisterPage
        onRegister={register}
        error={error}
        onClearError={clearError}
      />
    );
  }

  if (needsLogin) {
    return (
      <LoginPage onLogin={login} error={error} onClearError={clearError} />
    );
  }

  if (isAuthenticated) {
    // 检查版本更新挂在已登录这一层，而不是 AuthenticatedApp 里 ——
    // 它内部按手机/桌面/各种视图有 8 个不同的 return，挂里面必然漏掉几个；
    // 接口在 JWT 组内，未登录调只会 401，所以也只能在登录之后。
    return (
      <VideoStageProvider>
        <AuthenticatedApp />
        <MiniPodcastPlayer />
        <MiniVideoPlayer />
        <GlobalVideoHotkeys />
        <UpdateChecker />
        <UpdateDetailsDialog />
      </VideoStageProvider>
    );
  }

  return <LoadingScreen />;
}

function App() {
  // 「减少动态效果」也要管住 framer-motion 的 JS 动画（CSS 覆盖只影响 CSS 动画）
  const reduceMotion = useUISettingKey("reduceMotion");
  const isSettingsOpen = useSettingsModalStore((state) => state.open);
  const setSettingsOpen = useSettingsModalStore((state) => state.setOpen);
  const isProfileOpen = useProfileModalStore((state) => state.open);
  const setProfileOpen = useProfileModalStore((state) => state.setOpen);
  const isOpmlImportOpen = useOpmlImportStore((state) => state.open);
  const setOpmlImportOpen = useOpmlImportStore((state) => state.setOpen);
  // 订阅「编辑」弹窗：挂在这里（与设置弹窗平级），不挂 Sidebar 里 ——
  // 弹窗要能从第一栏、第二栏、插件视图任一处唤起，挂在 Sidebar 里就到不了别处
  //（侧栏 2026-11-25 起改为常驻挂载、不再随开关卸载，但桌面端 Sidebar 只存在于第一栏，
  // 这条约束不变；2026-09-20 移动端设置滑不动也是同一处布局问题）。开关走 store。
  const editingFeed = useEditingFeedStore((state) => state.feed);
  const closeEditingFeed = useEditingFeedStore((state) => state.close);
  // 弹层显示对象取 feeds 查询里的最新版本：预检 / 晚到 refetch 后缓存更新，prop 跟着刷新
  const { data: feedsForDialog = [] } = useFeeds();
  const editingFeedLatest = editingFeed
    ? feedsForDialog.find((item) => item.id === editingFeed.id) ?? editingFeed
    : null;

  return (
    <div className="app-shell">
      <MotionConfig reducedMotion={reduceMotion ? "always" : "user"}>
        <TooltipProvider delayDuration={300}>
          <Router>
            <AppContent />
            <UpdateNotice />
            {/* 规则编辑器：设置页/订阅右键/条目右键都靠 filter-editor-store 唤起它 */}
            <FilterEditorDialog />
            {/* 页面内选条目模式：底部浮条常驻（已选 N 条 · 用所选预览 · 取消） */}
            <FilterEntrySelectionBar />
            {/* 插件动作的弹窗（参数表单 / 确认）：同样必须在顶层 ——
                右键菜单一点就卸载，挂在菜单项里的弹窗会跟着消失 */}
            <PluginActionDialog />
            {/* 宿主原生「转换为订阅」确认框：订阅右键一点就卸载，弹窗必须挂在顶层 */}
            <ConvertToLocalDialogHost />
            {/* 统一贡献（areas）的模态框层：与 PluginActionDialog 同理必须挂顶层 ——
                右键菜单 / 行内动作一点就卸载，挂点里的弹窗会跟着消失 */}
            <AreaHostDialog />
            {/* 条目栏「查看选项」浮层：挂在 App 顶层，EntryList 因三栏重排重挂时面板不卸载 */}
            <EntryViewOptionsPanel />
            {/*
             * 设置 / 资料弹窗挂在这里（与侧栏 Sheet 平级），不挂在 Sidebar 里 ——
             * 弹窗要能从任意一栏唤起（桌面端 Sidebar 只存在于第一栏），挂在里面就到不了第二栏；
             * 且侧栏打开时的滚动锁（sheet.tsx 的非被动 touchmove/wheel）会吃掉弹窗内容区的滚动
             * （2026-09-20 移动端设置滑不动：sheet.tsx + Combination 两处 preventDefault）。
             */}
            <SettingsModal open={isSettingsOpen} onOpenChange={setSettingsOpen} />
            <ProfileModal open={isProfileOpen} onOpenChange={setProfileOpen} />
            <OpmlImportDialog
              open={isOpmlImportOpen}
              onOpenChange={setOpmlImportOpen}
            />
            <EditFeedDialog
              feed={editingFeedLatest}
              open={editingFeedLatest !== null}
              onOpenChange={(open) => {
                if (!open) closeEditingFeed();
              }}
            />
            <Toaster />
            <RefreshReportDialog />
          </Router>
        </TooltipProvider>
      </MotionConfig>
    </div>
  );
}

export default App;
