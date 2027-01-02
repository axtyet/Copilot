import {
  memo,
  useCallback,
  useEffect,
  useLayoutEffect,
  useMemo,
  useRef,
  useState,
} from "react";
import { motion, AnimatePresence } from "framer-motion";
import { useTranslation } from "react-i18next";
import { cn } from "@/lib/utils";
import {
  DropdownMenu,
  DropdownMenuContent,
  DropdownMenuItem,
  DropdownMenuTrigger,
} from "@/components/ui/dropdown-menu";
import {
  ArrowDownAZIcon,
  CalendarIcon,
  ChevronsDownUpIcon,
  ChevronsUpDownIcon,
} from "@/components/ui/icons";
import { SidebarHeader } from "./SidebarHeader";
import { SidebarAccountBar } from "./SidebarAccountBar";
import { SidebarUnreadFilterButton } from "./SidebarUnreadFilterButton";
import { FeedCategory } from "./FeedCategory";
import { computeFolderUnreadCounts, filterUnreadSubtree } from "./folder-unread";
import { collectDescendantFolderIds, collectFolderSubtreeFeeds } from "@/lib/folder-tree";
import { ListBox } from "@heroui/react";
import { ListOrdered } from "lucide-react";
import { useFilterEditorStore } from "@/stores/filter-editor-store";
import { FeedItem } from "./FeedItem";
import { SmartViewFolder } from "./SmartViewFolder";
import { ContentTypeSwitcher } from "./ContentTypeSwitcher";
import { FavoritesSidebarFilters } from "@/components/favorites/FavoritesSidebarFilters";
import { pruneFeedBadgeConsumed } from "@/lib/feed-badge-consumption";
import {
  useFilterMutations,
  useFilters,
  useViewCounts,
} from "@/hooks/useFilters";
import { useUISettingKey } from "@/hooks/useUISettings";
import { useFilterViewStore } from "@/stores/filter-view-store";
import { useSettingsModalStore, useProfileModalStore } from "@/stores/settings-modal-store";
import { shortcutsHelp } from "@/stores/shortcuts-store";
import { RenameFolderDialog } from "./RenameFolderDialog";
import { CreateFolderDialog } from "./CreateFolderDialog";
import { FolderOverridesDialog } from "./FolderOverridesDialog";
import {
  useFolders,
  useDeleteFolder,
  useUpdateFolderType,
} from "@/hooks/useFolders";
import { useFeeds } from "@/hooks/useFeeds";
import { useFeedMenuActions } from "@/hooks/useFeedMenuActions";
import {
  useUnreadCounts,
  useRecommendedCount,
} from "@/hooks/useEntries";
import { useFavoriteCount } from "@/hooks/useFavorites";
import { useIsMobile } from "@/hooks/useIsMobile";
import {
  useAllCategoriesOpen,
  useCategoryActions,
} from "@/hooks/useCategoryState";
import { useAuth } from "@/hooks/useAuth";
import type { SelectionType } from "@/hooks/useSelection";
import type { Folder, Feed, ContentType, ListViewType } from "@/types/api";
import type { PluginView } from "@/plugins/types";
import { AreaMount } from "@/plugins/AreaHost";
import {
  useSidebarHotkeys,
  type SidebarTarget,
} from "@/hooks/useSidebarHotkeys";
import { isRefreshInProgress, refreshFeeds, updateFeed as updateFeedApi, updateFolder as updateFolderApi } from "@/api";
import { showToast, showKeyedToast } from "@/stores/toast-store";
import { REFRESH_TOAST_KEY } from "@/stores/refresh-report-store";
import { queryClient } from "@/lib/queryClient";
import { requestEntriesHeadSync } from "@/lib/entries-head-sync";
import type { AppearanceSettings } from "@/types/settings";
import {
  contentTypesFromViewTypes,
  normalizeAppearanceViewTypes,
} from "@/lib/appearance-view-types";
import {
  SidebarDndProvider,
  type DragEntity,
  type DropPosition,
  type DropTarget,
  type SidebarDndValue,
} from "./sidebar-dnd";

// Per-contentType scroll position cache (module-level to survive unmount/remount)
const sidebarScrollPositions = new Map<string, number>();

type SortBy = "name" | "date" | "custom";

// 侧栏排序方式持久化：否则拖拽自定义排序刷新后会回退到名称序，用户会误以为拖拽没生效。
const SORT_BY_STORAGE_KEY = "krss.sidebar.sortBy";

// 「只显示有未读的源」开关持久化（issue #14）：刷新后保持用户的选择。
const UNREAD_ONLY_STORAGE_KEY = "krss.sidebar.unreadOnly";

// ASCII first (English/numbers before Chinese)
function compareNames(a: string, b: string): number {
  /* eslint-disable no-control-regex */
  const isAsciiA = /^[\u0000-\u007f]/.test(a);
  const isAsciiB = /^[\u0000-\u007f]/.test(b);
  /* eslint-enable no-control-regex */
  if (isAsciiA && !isAsciiB) return -1;
  if (!isAsciiA && isAsciiB) return 1;
  return a.localeCompare(b, "zh-CN");
}

interface SidebarProps {
  onAddClick?: (contentType: ContentType) => void;
  selection: SelectionType;
  onSelectFeed: (feedId: string) => void;
  onSelectFolder: (folderId: string, contentType?: ListViewType) => void;
  onSelectAll?: (contentType?: ListViewType) => void;
  /** 悬停 / 聚焦视图切换项时预载目标视图的首屏数据（App 传下来的稳定回调） */
  onPrefetchView?: (type: ListViewType) => void;
  contentType: ListViewType;
  /** 第二栏当前的「只看未读」档（推荐视图第一栏的参与订阅条数跟它一致）。 */
  appearanceSettings?: AppearanceSettings;
  /**
   * 56-28：插件注册的视图（`GET /api/plugins/views`）。缺省空数组 = 切换器上没有「插件」分组，
   * 与 56 批之前一模一样 —— 不装插件的用户界面零变化。
   */
  pluginViews?: PluginView[];
  /** 正在显示的插件视图 key（高亮用） */
  activePluginView?: string | null;
  onSelectPluginView?: (key: string) => void;
  /**
   * 是否显示顶部的视图切换器（内置视图 + 插件视图）。
   * 手机默认关掉：底部内容轨已经是主入口，侧栏再放一份只会重复。
   */
  showContentTypeSwitcher?: boolean;
  /** 收藏视图：当前是否停在收藏、以及切回收藏的回调（数量由本组件自己取） */
  favoritesActive?: boolean;
  onSelectFavorites?: () => void;
  /**
   * 移动端侧栏 Sheet 关掉自己（App 传下来的 closeSidebar）。
   * 设置/资料弹窗是从侧栏里打开的：不先关 Sheet，它的 touchmove/wheel 锁
   * （`ui/sheet.tsx` 的 preventBackgroundScroll）会把 Radix Dialog 内容区的
   * 滚动事件一起吃掉 —— 移动端打开设置后滑不动就是这么来的（2026-09-20 实锤，
   * 调用栈见 sheet.tsx:26 + Combination-*.js:956 两处 preventDefault）。
   * 桌面端不走 Sheet，传不传都行。
   */
  onRequestClose?: () => void;
}

interface FolderWithFeeds {
  folder: Folder;
  feeds: Feed[];
}

/** 21-2：文件夹树节点（子文件夹嵌套渲染） */
interface FolderTreeNode extends FolderWithFeeds {
  children: FolderTreeNode[];
}

/** 视图数量角标：数组可能还没回来（后端一次算全部视图），取不到就是 0。 */
function viewCountOf(
  counts: Record<string, number> | undefined,
  viewId: string,
): number {
  return counts?.[viewId] ?? 0;
}

/**
 * memo（2026-11-25）：侧栏现在常驻挂载（`ui/sheet.tsx` 不再卸载），App 每次重渲染
 * （选中条目、搜索、刷新、插件视图解析…）都会重建 `<Sidebar>` 元素。传给它的 props
 * 全是稳定引用 —— 回调都走 useCallback（App.tsx:361-460）、`appearanceSettings` 是
 * react-query 的 data、`pluginViews` 加载后数组稳定（`plugins/usePluginViewRoute.ts`
 * 的 EMPTY_VIEWS）—— 所以用 memo 挡掉无关重渲染，别让这棵 1600 行的树跟着 commit。
 * 真正会变的 props（selection / contentType / appearanceSettings 内容 / 插件视图）
 * 一旦变化仍然照旧重渲染。
 */
function SidebarImpl({
  onAddClick,
  selection,
  onSelectFeed,
  onSelectFolder,
  onSelectAll,
  onPrefetchView,
  contentType,
  appearanceSettings,
  pluginViews,
  activePluginView,
  onSelectPluginView,
  showContentTypeSwitcher = true,
  favoritesActive = false,
  onSelectFavorites,
  onRequestClose,
}: SidebarProps) {
  const { t } = useTranslation();
  const { user, logout } = useAuth();
  const setIsSettingsOpen = useSettingsModalStore((state) => state.setOpen);
  const setIsProfileOpen = useProfileModalStore((state) => state.setOpen);
  const [renamingFolder, setRenamingFolder] = useState<Folder | null>(null);
  const [isCreateFolderOpen, setIsCreateFolderOpen] = useState(false);
  /** 分类批量设置：非 null 表示正在给这个分类批量设置订阅 */
  const [bulkOverridesFolderId, setBulkOverridesFolderId] = useState<
    string | null
  >(null);
  const [sortBy, setSortBy] = useState<SortBy>(() => {
    try {
      const saved = localStorage.getItem(SORT_BY_STORAGE_KEY);
      if (saved === "name" || saved === "date" || saved === "custom") {
        return saved;
      }
    } catch {
      // localStorage 不可用时回退名称序
    }
    return "name";
  });

  useEffect(() => {
    try {
      localStorage.setItem(SORT_BY_STORAGE_KEY, sortBy);
    } catch {
      // 忽略持久化失败
    }
  }, [sortBy]);

  const [unreadOnly, setUnreadOnly] = useState<boolean>(() => {
    try {
      return localStorage.getItem(UNREAD_ONLY_STORAGE_KEY) === "1";
    } catch {
      return false;
    }
  });

  useEffect(() => {
    try {
      localStorage.setItem(UNREAD_ONLY_STORAGE_KEY, unreadOnly ? "1" : "0");
    } catch {
      // 忽略持久化失败
    }
  }, [unreadOnly]);

  const visibleViewTypes = useMemo(
    () => normalizeAppearanceViewTypes(appearanceSettings?.contentTypes),
    [appearanceSettings],
  );
  const visibleContentTypes = useMemo(
    () => contentTypesFromViewTypes(visibleViewTypes),
    [visibleViewTypes],
  );

  // 订阅/文件夹侧的操作只认真实类型；推荐 / 全部视图回落 article（新增/归类/保存视图过滤）。
  const feedContentType: ContentType =
    contentType === "recommended" || contentType === "allview"
      ? "article"
      : contentType;

  // Animation direction tracking:
  // 1. direction is a state (set synchronously in effect, BEFORE setTimeout)
  // 2. prevOrderIndexRef tracks contentType's orderIndex (not animatedContentType)
  // 3. animatedContentType update is delayed via setTimeout
  const orderIndex = visibleContentTypes.indexOf(feedContentType);
  const prevOrderIndexRef = useRef(-1);
  const [isAnimationReady, setIsAnimationReady] = useState(false);
  const [direction, setDirection] = useState<1 | -1>(1);
  const [animatedContentType, setAnimatedContentType] = useState(contentType);

  useLayoutEffect(() => {
    const prevOrderIndex = prevOrderIndexRef.current;
    if (prevOrderIndex !== orderIndex && prevOrderIndex !== -1) {
      // eslint-disable-next-line react-hooks/set-state-in-effect -- intentional: must set direction BEFORE setTimeout schedules key update
      setDirection(orderIndex > prevOrderIndex ? 1 : -1);
    }
    setTimeout(() => {
      setAnimatedContentType(contentType);
    }, 0);
    if (prevOrderIndexRef.current !== -1) {
      setIsAnimationReady(true);
    }
    prevOrderIndexRef.current = orderIndex;
  }, [orderIndex, contentType]);

  const { data: allFolders = [] } = useFolders();
  const { data: allFeeds = [] } = useFeeds();
  // 清理已删除订阅的一次性徽标消费记录，避免 localStorage 长期累积。
  useEffect(() => {
    if (allFeeds.length === 0) return;
    pruneFeedBadgeConsumed(new Set(allFeeds.map((feed) => String(feed.id))));
  }, [allFeeds]);
  /** 批量设置订阅作用于当前文件夹整棵子树（含所有嵌套子孙文件夹）。 */
  const bulkOverridesFeeds = useMemo(
    () =>
      bulkOverridesFolderId
        ? collectFolderSubtreeFeeds(
            allFolders,
            allFeeds,
            bulkOverridesFolderId,
          )
        : [],
    [allFolders, allFeeds, bulkOverridesFolderId],
  );
  const { mutate: deleteFolder } = useDeleteFolder();
  const { mutate: updateFolderType } = useUpdateFolderType();
  /**
   * 订阅右键菜单行为 —— 唯一一份实现（`useFeedMenuActions`），第二栏条目菜单
   * 调同一份（卡 B）。这里只管「行为入口」，弹窗本体照旧挂在下面。
   */
  const {
    onRefresh: handleRefreshFeed,
    onEdit: handleEditFeed,
    onDelete: handleDeleteFeed,
    onMoveToFolder: handleMoveToFolder,
    onChangeType: handleChangeFeedType,
  } = useFeedMenuActions();

  const { data: unreadCountsData } = useUnreadCounts();
  // 推荐视图第一栏：只列「当前推荐范围内有参与」的订阅；计数恒走未读候选口径
  // （与其它视图行尾未读数一致，不随第二栏「只看未读」开关变成 7 天全部条数）。
  const recommendedCountData = useRecommendedCount(true).data;
  const recommendedCount = recommendedCountData?.count ?? 0;
  const recommendedFeedCounts = useMemo(() => {
    const map = new Map<string, number>();
    for (const [id, count] of Object.entries(recommendedCountData?.feedCounts ?? {})) {
      if (count > 0) map.set(id, count);
    }
    return map;
  }, [recommendedCountData]);

  // Filter by content type - use animatedContentType to keep content in sync with animation
  // 推荐视图是混排：订阅只留当前推荐到的那些，文件夹只留它们所在的目录及祖先；
  // 当前选中的订阅 / 文件夹即使推荐数归零（例如刚全部标已读）也保留，避免选中的第一栏项凭空消失。
  const selectedFeedId = selection.type === "feed" ? selection.feedId : null;
  const selectedFolderId =
    selection.type === "folder" ? selection.folderId : null;
  const feeds = useMemo(
    () =>
      animatedContentType === "recommended"
        ? allFeeds.filter(
            (f) => recommendedFeedCounts.has(f.id) || f.id === selectedFeedId,
          )
        : animatedContentType === "allview"
          ? allFeeds
          : allFeeds.filter((f) => f.type === animatedContentType),
    [allFeeds, animatedContentType, recommendedFeedCounts, selectedFeedId],
  );
  const folders = useMemo(() => {
    if (animatedContentType === "allview") {
      // 全部视图：完整文件夹层级，全部展示。
      return allFolders;
    }
    if (animatedContentType !== "recommended") {
      return allFolders.filter((f) => f.type === animatedContentType);
    }
    const folderById = new Map(allFolders.map((f) => [f.id, f]));
    const keep = new Set<string>();
    if (selectedFolderId) {
      let folderId: string | undefined = selectedFolderId;
      while (folderId && !keep.has(folderId)) {
        keep.add(folderId);
        folderId = folderById.get(folderId)?.parentId ?? undefined;
      }
    }
    for (const feed of feeds) {
      let folderId = feed.folderId ?? undefined;
      while (folderId && !keep.has(folderId)) {
        keep.add(folderId);
        folderId = folderById.get(folderId)?.parentId ?? undefined;
      }
    }
    return allFolders.filter((f) => keep.has(f.id));
  }, [allFolders, animatedContentType, feeds, selectedFolderId]);

  const handleDeleteFolder = useCallback(
    (folderId: string) => {
      deleteFolder(folderId);
    },
    [deleteFolder],
  );

  const handleChangeFolderType = useCallback(
    (folderId: string, type: ContentType) => {
      updateFolderType({ id: folderId, type });
    },
    [updateFolderType],
  );

  const unreadCounts = useMemo(() => {
    if (!unreadCountsData) return new Map<string, number>();
    const map = new Map<string, number>();
    for (const [key, value] of Object.entries(unreadCountsData.counts)) {
      map.set(key, value);
    }
    return map;
  }, [unreadCountsData]);

  // Calculate unread count for each content type
  const contentTypeCounts = useMemo(() => {
    const counts = {
      article: 0,
      picture: 0,
      notification: 0,
      social: 0,
      video: 0,
      podcast: 0,
    };
    for (const feed of allFeeds) {
      counts[feed.type] += unreadCounts.get(feed.id) || 0;
    }
    for (const type of Object.keys(counts) as ContentType[]) {
      if (!visibleContentTypes.includes(type)) {
        counts[type] = 0;
      }
    }
    return counts;
  }, [allFeeds, unreadCounts, visibleContentTypes]);

  // 推荐视图下第一栏行尾数字用推荐条数，其它视图仍是未读数。
  const displayCounts =
    animatedContentType === "recommended" ? recommendedFeedCounts : unreadCounts;

  const folderUnreadCounts = useMemo(
    () => computeFolderUnreadCounts(folders, feeds, displayCounts),
    [folders, feeds, displayCounts],
  );

  // 「只显示有未读的源」：文件夹按聚合未读过滤（父级因后代有未读自然保留），
  // 订阅按自身未读过滤。后续建树 / 排序 / 展开收起 / 键盘导航都基于这份可见集合。
  const displaySource = useMemo(
    () =>
      unreadOnly && animatedContentType !== "recommended"
        ? filterUnreadSubtree(folders, feeds, displayCounts)
        : { folders, feeds },
    [unreadOnly, animatedContentType, folders, feeds, displayCounts],
  );

  // Group feeds by folder (uses animatedContentType for content sync with animation)
  const { foldersWithFeeds, uncategorizedFeeds } = groupFeedsByFolder(
    displaySource.folders,
    displaySource.feeds,
  );

  // Sort feeds helper
  const sortFeeds = useCallback(
    (feedList: Feed[]) => {
      const sorted = [...feedList];
      if (sortBy === "date") {
        sorted.sort(
          (a, b) =>
            new Date(a.createdAt).getTime() - new Date(b.createdAt).getTime(),
        );
      } else if (sortBy === "custom") {
        // 手动排序：按 sortOrder 升序；没有 sortOrder 的排到后面，用名称兜底
        sorted.sort((a, b) => {
          const ao = a.sortOrder;
          const bo = b.sortOrder;
          if (ao === undefined && bo === undefined) return compareNames(a.title, b.title);
          if (ao === undefined) return 1;
          if (bo === undefined) return -1;
          return ao - bo;
        });
      } else {
        sorted.sort((a, b) => compareNames(a.title, b.title));
      }
      return sorted;
    },
    [sortBy],
  );

  // Sort folders helper（与 sortFeeds 同口径，供拖拽重排时按「当前显示顺序」计算落点）
  const sortFolders = useCallback(
    (folderList: Folder[]) => {
      const sorted = [...folderList];
      if (sortBy === "date") {
        sorted.sort(
          (a, b) =>
            new Date(a.createdAt).getTime() - new Date(b.createdAt).getTime(),
        );
      } else if (sortBy === "custom") {
        sorted.sort((a, b) => {
          const ao = a.sortOrder;
          const bo = b.sortOrder;
          if (ao === undefined && bo === undefined)
            return compareNames(a.name, b.name);
          if (ao === undefined) return 1;
          if (bo === undefined) return -1;
          return ao - bo;
        });
      } else {
        sorted.sort((a, b) => compareNames(a.name, b.name));
      }
      return sorted;
    },
    [sortBy],
  );

  // Sorted folders with feeds
  const sortedFoldersWithFeeds = useMemo(() => {
    const sorted = [...foldersWithFeeds];
    if (sortBy === "date") {
      sorted.sort(
        (a, b) =>
          new Date(a.folder.createdAt).getTime() -
          new Date(b.folder.createdAt).getTime(),
      );
    } else if (sortBy === "custom") {
      sorted.sort((a, b) => {
        const ao = a.folder.sortOrder;
        const bo = b.folder.sortOrder;
        if (ao === undefined && bo === undefined)
          return compareNames(a.folder.name, b.folder.name);
        if (ao === undefined) return 1;
        if (bo === undefined) return -1;
        return ao - bo;
      });
    } else {
      sorted.sort((a, b) => compareNames(a.folder.name, b.folder.name));
    }
    return sorted.map((item) => ({
      ...item,
      feeds: sortFeeds(item.feeds),
    }));
  }, [foldersWithFeeds, sortBy, sortFeeds]);

  // 21-2：按 parentId 建树（顶层 = 无父级或父级不在当前视图；排序与扁平一致）
  const folderTree = useMemo(() => {
    const byId = new Map<string, FolderTreeNode>();
    for (const item of sortedFoldersWithFeeds) {
      byId.set(item.folder.id, { ...item, children: [] });
    }
    const roots: FolderTreeNode[] = [];
    for (const node of byId.values()) {
      const parentId = node.folder.parentId;
      const parent = parentId ? byId.get(parentId) : undefined;
      if (parent && parent !== node) {
        parent.children.push(node);
      } else {
        roots.push(node);
      }
    }
    const sortNodes = (nodes: FolderTreeNode[]) => {
      if (sortBy === "date") {
        nodes.sort(
          (a, b) =>
            new Date(a.folder.createdAt).getTime() -
            new Date(b.folder.createdAt).getTime(),
        );
      } else if (sortBy === "custom") {
        nodes.sort((a, b) => {
          const ao = a.folder.sortOrder;
          const bo = b.folder.sortOrder;
          if (ao === undefined && bo === undefined)
            return compareNames(a.folder.name, b.folder.name);
          if (ao === undefined) return 1;
          if (bo === undefined) return -1;
          return ao - bo;
        });
      } else {
        nodes.sort((a, b) => compareNames(a.folder.name, b.folder.name));
      }
      for (const node of nodes) sortNodes(node.children);
    };
    sortNodes(roots);
    return roots;
  }, [sortedFoldersWithFeeds, sortBy]);

  // ---------- Web 桌面拖拽（HTML5 原生 drag events）----------
  // 移动端禁用拖拽：长按仍走既有右键菜单；桌面才挂 draggable。
  const isMobile = useIsMobile();
  const canDrag = !isMobile;
  const [dragging, setDragging] = useState<DragEntity | null>(null);
  const [dropTarget, setDropTarget] = useState<DropTarget | null>(null);
  const draggingRef = useRef<DragEntity | null>(null);

  /** 每个文件夹的后代集合（用于拖拽防成环：folder 不能拖进自己的子树） */
  const folderDescendants = useMemo(() => {
    const childrenByParent = new Map<string, Folder[]>();
    for (const folder of allFolders) {
      if (!folder.parentId) continue;
      const siblings = childrenByParent.get(folder.parentId) ?? [];
      siblings.push(folder);
      childrenByParent.set(folder.parentId, siblings);
    }
    const collect = (rootId: string): Set<string> => {
      const result = new Set<string>();
      const stack = [...(childrenByParent.get(rootId) ?? [])];
      while (stack.length > 0) {
        const node = stack.pop()!;
        if (result.has(node.id)) continue;
        result.add(node.id);
        stack.push(...(childrenByParent.get(node.id) ?? []));
      }
      return result;
    };
    const map = new Map<string, Set<string>>();
    for (const folder of allFolders) map.set(folder.id, collect(folder.id));
    return map;
  }, [allFolders]);

  /** 根据指针在行内的纵向位置 + 行类型，算出落点（before/after/inside）；不合法返回 null */
  const computeDropPosition = useCallback(
    (
      event: React.DragEvent,
      target: DragEntity,
      rowKind: "feed" | "folder",
    ): DropPosition | null => {
      const dragged = draggingRef.current;
      if (!dragged || dragged.id === target.id) return null;
      // 内容类型不同的条目之间不允许拖拽移动（订阅/文件夹只能留在同类型视图内），
      // 否则后端会以 ErrInvalid 拒绝，表现为「保存失败」。
      if (dragged.type !== target.type) return null;
      const rect = (event.currentTarget as HTMLElement).getBoundingClientRect();
      const y = event.clientY - rect.top;
      const h = rect.height || 1;
      if (rowKind === "folder") {
        if (dragged.kind === "feed") return "inside";
        // folder 拖到 folder：不能落进自己的后代（成环）；上/下 1/3 = 同级重排，中间 = 移入
        if (folderDescendants.get(dragged.id)?.has(target.id)) return null;
        if (y < h * 0.3) return "before";
        if (y > h * 0.7) return "after";
        return "inside";
      }
      // feed 行只接 feed（同级重排）；folder 落在 feed 行无意义
      if (dragged.kind !== "feed") return null;
      return y < h * 0.5 ? "before" : "after";
    },
    [folderDescendants],
  );

  /** 订阅重排/移入后持久化：先乐观改缓存，再逐项 PUT；失败回滚 + toast */
  const persistFeedLayout = useCallback(
    async (containerId: string | undefined, ordered: Feed[], movedId: string) => {
      const snapshot = queryClient.getQueryData<Feed[]>(["feeds"]);
      queryClient.setQueryData<Feed[]>(["feeds"], (old) =>
        old?.map((feed) => {
          const index = ordered.findIndex((item) => item.id === feed.id);
          if (index === -1) return feed;
          return { ...feed, folderId: containerId, sortOrder: index };
        }),
      );
      try {
        await Promise.all(
          ordered.map((feed, index) => {
            // 只有被拖动的订阅才改归属（folderId）；其余兄弟只更新排序号，
            // 走「title 空 + sortOrder」的纯排序分支，避免误触标题重抓/跨文件夹校验。
            if (feed.id === movedId) {
              return updateFeedApi(feed.id, {
                title: feed.title,
                folderId: containerId,
                sortOrder: index,
              });
            }
            return updateFeedApi(feed.id, { title: "", sortOrder: index });
          }),
        );
        setSortBy("custom");
      } catch {
        if (snapshot) queryClient.setQueryData(["feeds"], snapshot);
        showToast(t("sidebar.reorder_failed"));
      } finally {
        queryClient.invalidateQueries({ queryKey: ["feeds"] });
        queryClient.invalidateQueries({ queryKey: ["folders"] });
      }
    },
    [t],
  );

  /** 文件夹重排/移入后持久化（parentId 同时承载「移入/移出」语义） */
  const persistFolderLayout = useCallback(
    async (
      parentId: string | undefined,
      ordered: Folder[],
      movedId: string,
    ) => {
      const snapshot = queryClient.getQueryData<Folder[]>(["folders"]);
      queryClient.setQueryData<Folder[]>(["folders"], (old) =>
        old?.map((folder) => {
          const index = ordered.findIndex((item) => item.id === folder.id);
          if (index === -1) return folder;
          return { ...folder, parentId, sortOrder: index };
        }),
      );
      try {
        await Promise.all(
          ordered.map((folder, index) => {
            // 只有被拖动的文件夹才改父级（parentId）；其余兄弟只更新排序号，
            // 走「name 空 + sortOrder」的纯排序分支，避免把兄弟的父级一起改掉
            // （历史上会出现把 NO.1 这类父级跨类型的文件夹拖去错误父级 → ErrInvalid）。
            if (folder.id === movedId) {
              return updateFolderApi(folder.id, {
                name: folder.name,
                parentId,
                sortOrder: index,
              });
            }
            return updateFolderApi(folder.id, { name: "", sortOrder: index });
          }),
        );
        setSortBy("custom");
      } catch {
        if (snapshot) queryClient.setQueryData(["folders"], snapshot);
        showToast(t("sidebar.reorder_failed"));
      } finally {
        queryClient.invalidateQueries({ queryKey: ["folders"] });
        queryClient.invalidateQueries({ queryKey: ["feeds"] });
      }
    },
    [t],
  );

  /** 计算 container 内的新顺序（排除被拖项后按落点插入），交给持久化 */
  const applyFeedDrop = useCallback(
    (
      dragged: DragEntity,
      containerId: string | undefined,
      targetId: string | null,
      position: DropPosition,
    ) => {
      const draggedFeed = allFeeds.find((feed) => feed.id === dragged.id);
      if (!draggedFeed) return;
      const siblings = sortFeeds(
        feeds.filter(
          (feed) =>
            feed.id !== dragged.id &&
            (feed.folderId ?? undefined) === containerId,
        ),
      );
      let insertAt = siblings.length;
      if (position !== "inside" && targetId) {
        const targetIndex = siblings.findIndex((feed) => feed.id === targetId);
        insertAt =
          targetIndex === -1
            ? siblings.length
            : position === "after"
              ? targetIndex + 1
              : targetIndex;
      }
      const ordered = [
        ...siblings.slice(0, insertAt),
        draggedFeed,
        ...siblings.slice(insertAt),
      ];
      void persistFeedLayout(containerId, ordered, dragged.id);
    },
    [allFeeds, feeds, persistFeedLayout, sortFeeds],
  );

  const applyFolderDrop = useCallback(
    (
      dragged: DragEntity,
      parentId: string | undefined,
      targetId: string | null,
      position: DropPosition,
    ) => {
      const draggedFolder = allFolders.find((folder) => folder.id === dragged.id);
      if (!draggedFolder) return;
      const siblings = sortFolders(
        folders.filter(
          (folder) =>
            folder.id !== dragged.id &&
            (folder.parentId ?? undefined) === parentId,
        ),
      );
      let insertAt = siblings.length;
      if (position !== "inside" && targetId) {
        const targetIndex = siblings.findIndex(
          (folder) => folder.id === targetId,
        );
        insertAt =
          targetIndex === -1
            ? siblings.length
            : position === "after"
              ? targetIndex + 1
              : targetIndex;
      }
      const ordered = [
        ...siblings.slice(0, insertAt),
        draggedFolder,
        ...siblings.slice(insertAt),
      ];
      void persistFolderLayout(parentId, ordered, dragged.id);
    },
    [allFolders, folders, persistFolderLayout, sortFolders],
  );

  const handleRowDrop = useCallback(
    (event: React.DragEvent, target: DragEntity, rowKind: "feed" | "folder") => {
      event.preventDefault();
      event.stopPropagation();
      const dragged = draggingRef.current;
      const position = computeDropPosition(event, target, rowKind);
      draggingRef.current = null;
      setDragging(null);
      setDropTarget(null);
      if (!dragged || !position) return;
      if (dragged.kind === "feed") {
        if (rowKind === "folder" && position === "inside") {
          applyFeedDrop(dragged, target.id, null, "inside");
        } else if (rowKind === "feed") {
          // 用「目标行所显示的容器」（页面呈现的父级），而不是数据里的真实 folderId，
          // 避免跨类型脏数据（如 NO.1）导致落点父级算错。
          applyFeedDrop(dragged, target.containerId, target.id, position);
        }
        return;
      }
      // folder
      if (rowKind === "folder") {
        if (position === "inside") {
          applyFolderDrop(dragged, target.id, null, "inside");
        } else {
          applyFolderDrop(
            dragged,
            target.containerId,
            target.id,
            position,
          );
        }
      }
    },
    [allFolders, allFeeds, applyFeedDrop, applyFolderDrop, computeDropPosition],
  );

  /** 空白/根区：移到根目录并排到末尾 */
  const handleRootDrop = useCallback(
    (event: React.DragEvent) => {
      event.preventDefault();
      const dragged = draggingRef.current;
      draggingRef.current = null;
      setDragging(null);
      setDropTarget(null);
      if (!dragged) return;
      if (dragged.kind === "feed") {
        applyFeedDrop(dragged, undefined, null, "inside");
      } else {
        applyFolderDrop(dragged, undefined, null, "inside");
      }
    },
    [applyFeedDrop, applyFolderDrop],
  );

  /** 文件夹右键「移动到文件夹 / 移到顶层」：parentId=null 表示移到顶层 */
  const handleMoveFolderToParent = useCallback(
    (folderId: string, parentId: string | null) => {
      const folder = allFolders.find((item) => item.id === folderId);
      if (!folder) return;
      if ((folder.parentId ?? null) === parentId) return;
      updateFolderApi(folderId, {
        name: folder.name,
        parentId: parentId ?? undefined,
      })
        .then(() => {
          queryClient.invalidateQueries({ queryKey: ["folders"] });
          queryClient.invalidateQueries({ queryKey: ["feeds"] });
        })
        .catch(() => showToast(t("sidebar.move_failed")));
    },
    [allFolders, t],
  );

  const dndRowProps = (
    entity: DragEntity,
    rowKind: "feed" | "folder",
  ): ReturnType<SidebarDndValue["rowProps"]> => {
    if (!canDrag) return {};
    return {
      draggable: true,
      onDragStart: (event: React.DragEvent) => {
        draggingRef.current = entity;
        setDragging(entity);
        event.dataTransfer.effectAllowed = "move";
        try {
          event.dataTransfer.setData("text/plain", entity.id);
        } catch {
          // 某些浏览器在只读 dataTransfer 上 setData 会抛，忽略即可
        }
        // 自定义拖拽影像：默认影像会把整行（含背景/子级）抓成一大块灰影，
        // 出现「整块重影」。这里只用一个紧凑的小标签做影像，跟随光标即可，
        // 原行本身通过 opacity-50 变淡，视觉上不会出现两块一样大的重影。
        const node = event.currentTarget as HTMLElement;
        if (node) {
          const label = ((node.innerText || "").split("\n")[0] ?? "").trim();
          const ghost = document.createElement("div");
          ghost.textContent = label;
          ghost.style.cssText =
            "position:fixed;top:-1000px;left:-1000px;display:inline-flex;" +
            "align-items:center;padding:5px 11px;border-radius:9px;" +
            "font-size:13px;font-weight:500;line-height:1.2;white-space:nowrap;" +
            "pointer-events:none;opacity:0.96;" +
            "box-shadow:0 6px 20px rgba(0,0,0,0.18);" +
            "border:1px solid rgba(127,127,127,0.25);";
          ghost.style.background =
            getComputedStyle(document.body).backgroundColor || "#ffffff";
          ghost.style.color = getComputedStyle(node).color;
          document.body.appendChild(ghost);
          try {
            const gr = ghost.getBoundingClientRect();
            event.dataTransfer.setDragImage(ghost, 14, gr.height / 2);
          } catch {
            // setDragImage 在不支持的浏览器上会抛，忽略
          }
          window.setTimeout(() => ghost.remove(), 0);
        }
      },
      onDragEnd: () => {
        draggingRef.current = null;
        setDragging(null);
        setDropTarget(null);
      },
      onDragOver: (event: React.DragEvent) => {
        if (!draggingRef.current || draggingRef.current.id === entity.id) return;
        const position = computeDropPosition(event, entity, rowKind);
        if (!position) return;
        event.preventDefault();
        event.stopPropagation();
        event.dataTransfer.dropEffect = "move";
        setDropTarget((prev) =>
          prev &&
          prev.kind === rowKind &&
          prev.id === entity.id &&
          prev.position === position
            ? prev
            : { kind: rowKind, id: entity.id, position },
        );
      },
      onDragLeave: (event: React.DragEvent) => {
        const related = event.relatedTarget as Node | null;
        if (related && (event.currentTarget as HTMLElement).contains(related))
          return;
        setDropTarget((prev) =>
          prev && prev.kind === rowKind && prev.id === entity.id ? null : prev,
        );
      },
      onDrop: (event: React.DragEvent) => handleRowDrop(event, entity, rowKind),
    };
  };

  /** 事件是否落在某个可拖行内部（这类事件交给行自己的 handler）。 */
  const originatesInsideRow = (event: React.DragEvent): boolean => {
    const rowEl = (event.target as HTMLElement | null)?.closest?.(
      '[draggable="true"]',
    );
    return (
      !!rowEl && (event.currentTarget as HTMLElement).contains(rowEl)
    );
  };

  const dndContainerProps = (): ReturnType<
    SidebarDndValue["containerProps"]
  > => {
    if (!canDrag) return {};
    return {
      onDragOver: (event: React.DragEvent) => {
        if (!draggingRef.current) return;
        // 行内的 dragover/drop 由行自己的 handler 处理（会 stopPropagation）。
        // 这里只忽略「落在某个可拖行内部」的事件；容器空白、行间 wrapper 缝隙都算根区落点。
        if (originatesInsideRow(event)) return;
        event.preventDefault();
      },
      onDrop: (event: React.DragEvent) => {
        if (originatesInsideRow(event)) return;
        handleRootDrop(event);
      },
    };
  };

  const dndValue: SidebarDndValue = {
    canDrag,
    dragging,
    dropTarget,
    rowProps: dndRowProps,
    containerProps: dndContainerProps,
  };

  // 订阅区头部那个「全部展开 / 全部收起」按钮：分类的展开态以文件夹 id 为键存在 localStorage
  //（21-2：原来用 name，多层同名文件夹会串）
  const folderNames = useMemo(
    () => sortedFoldersWithFeeds.map(({ folder }) => folder.id),
    [sortedFoldersWithFeeds],
  );
  const allFoldersOpen = useAllCategoriesOpen(folderNames);
  const { expandAll, collapseAll } = useCategoryActions();
  const handleToggleAllFolders = useCallback(() => {
    if (allFoldersOpen) {
      collapseAll(folderNames);
    } else {
      expandAll(folderNames);
    }
  }, [allFoldersOpen, collapseAll, expandAll, folderNames]);

  // Sorted uncategorized feeds
  const sortedUncategorizedFeeds = useMemo(
    () => sortFeeds(uncategorizedFeeds),
    [uncategorizedFeeds, sortFeeds],
  );

  // 过滤开启但一条可见的源都没有时显示空态（分类树与未分组列表都为空）
  const showUnreadOnlyEmpty =
    unreadOnly &&
    folderTree.length === 0 &&
    sortedUncategorizedFeeds.length === 0;

  // 侧栏键盘导航目标（视觉顺序：分组 → 组内订阅 → 未分组订阅）
  const navTargets = useMemo(() => {
    const targets: SidebarTarget[] = [];
    for (const { folder, feeds } of sortedFoldersWithFeeds) {
      targets.push({ kind: "folder", id: folder.id, name: folder.name, type: folder.type });
      for (const feed of feeds) {
        targets.push({
          kind: "feed",
          id: feed.id,
          name: feed.title,
          folderId: folder.id,
        });
      }
    }
    for (const feed of sortedUncategorizedFeeds) {
      targets.push({ kind: "feed", id: feed.id, name: feed.title });
    }
    return targets;
  }, [sortedFoldersWithFeeds, sortedUncategorizedFeeds]);

  // n / p 上下切换订阅，x 折叠所在分组，Shift+N 添加订阅（对齐 Nextflux）
  useSidebarHotkeys({
    targets: navTargets,
    selection,
    onSelectFeed,
    onSelectFolder,
    onAddFeed: onAddClick ? () => onAddClick(feedContentType) : undefined,
  });

  /**
   * 12-9：分类 / 视图的右键「刷新」。
   * 口径与中栏刷新一致 —— 把范围里涉及到的订阅交给同一个刷新接口（后端按范围刷）。
   */
  const handleRefreshScope = useCallback(
    async (ids: string[], label: string) => {
      // 范围为空（例如视图里选的是「全部订阅」）就整轮刷新
      try {
        await refreshFeeds(ids, false);
        void requestEntriesHeadSync(queryClient);
        queryClient.invalidateQueries({ queryKey: ["unreadCounts"] });
        queryClient.invalidateQueries({ queryKey: ["feeds"] });
        queryClient.invalidateQueries({ queryKey: ["refreshStatus"] });
        showKeyedToast(
          REFRESH_TOAST_KEY,
          ids.length > 0
            ? t("entry.refreshing_n_feeds", { count: ids.length })
            : t("entry.refreshing_all"),
        );
      } catch (err) {
        if (isRefreshInProgress(err)) {
          showToast(t("feeds.refresh_in_progress"));
          return;
        }
        showToast(t("entry.refresh_failed"));
      }
      void label;
    },
    [queryClient, t],
  );

  const handleRefreshFolder = useCallback(
    (folderId: string) => {
      // 与中栏刷新口径一致：父文件夹的刷新要覆盖整棵子树（含孙级订阅），
      // 不能只刷直接子级（用户 2026-11-24 报「多层文件夹只显示当前子级」同批）。
      const folderIds = collectDescendantFolderIds(folders, folderId);
      const ids = (feeds ?? [])
        .filter((feed) => feed.folderId && folderIds.has(feed.folderId))
        .map((feed) => feed.id);
      void handleRefreshScope(ids, "folder");
    },
    [feeds, folders, handleRefreshScope],
  );

  /** 视图的范围（scopeType=all 时返回空数组 = 整轮刷新） */
  const handleRefreshView = useCallback(
    (view: { scopeType?: string; scopeId?: string; scopeIds?: string[] }) => {
      let ids: string[] = [];
      if (view.scopeType === "feed") {
        ids = view.scopeIds?.length ? view.scopeIds : view.scopeId ? [view.scopeId] : [];
      } else if (view.scopeType === "folder") {
        // 与 feed 分支对齐：多选文件夹时按 scopeIds 集合取订阅，否则回退单 scopeId；
        // 每个文件夹都展开成「自身 + 所有后代」，与单文件夹刷新的子树口径一致。
        const roots = view.scopeIds?.length
          ? view.scopeIds
          : view.scopeId
            ? [view.scopeId]
            : [];
        const want = new Set<string>();
        for (const rootId of roots) {
          for (const id of collectDescendantFolderIds(folders, rootId)) {
            want.add(id);
          }
        }
        ids = (feeds ?? [])
          .filter((feed) => feed.folderId && want.has(feed.folderId))
          .map((feed) => feed.id);
      }
      void handleRefreshScope(ids, "view");
    },
    [feeds, folders, handleRefreshScope],
  );

  // 文件夹重命名（右键菜单）
  const handleBulkOverrides = useCallback((folderId: string) => {
    setBulkOverridesFolderId(folderId);
  }, []);

  const handleRenameFolder = useCallback(
    (folderId: string) => {
      setRenamingFolder(folders.find((item) => item.id === folderId) ?? null);
    },
    [folders],
  );

  const isFeedSelected = (feedId: string) =>
    selection.type === "feed" && selection.feedId === feedId;
  const isFolderSelected = (folderId: string) =>
    selection.type === "folder" && selection.folderId === folderId;

  // 保存的筛选视图：设置 → 自动化里建的「范围 + 条件」，这里只是快捷入口
  const { data: filterList } = useFilters();
  // 第一栏订阅外观（用户 11-12）：「名称 + @源站」这一档把订阅行放进 HeroUI ListBox。
  // ListBox 的项要求是它的直接子元素，所以 FeedItem 在那一档下换成 ListBox.Item 当根
  //（两侧根共用同一份行内容与右键菜单，见 FeedItem 的 asListBoxItem）。
  const feedAppearance = useUISettingKey("sidebarFeedAppearance");
  const listBoxMode = feedAppearance === "name_and_site";
  const selectedFeedKeys = new Set<string>(
    selection.type === "feed" && selection.feedId ? [selection.feedId] : [],
  );

  const favoritesCount = useFavoriteCount().data?.total ?? 0;
  const viewCounts = useViewCounts(contentType).data?.counts;
  // 视图可以固定只在某些内容类型下显示（用户 11-5）：没设 = 都显示（老行为）
  const savedViews = useMemo(
    () =>
      (filterList ?? []).filter(
        (item) =>
          item.kind === "view" &&
          (animatedContentType === "allview" ||
            !item.contentTypes?.length ||
            item.contentTypes.includes(feedContentType)),
      ),
    [filterList, feedContentType, animatedContentType],
  );
  const activeViewId = useFilterViewStore((state) => state.viewId);
  const activeViewName = useFilterViewStore((state) => state.viewName);
  const setViewName = useFilterViewStore((state) => state.setViewName);
  const setViewUnreadCount = useFilterViewStore((state) => state.setViewUnreadCount);
  // 视图改名后中栏标题要立刻跟着变：filters 列表刷新回来后，把 store 里选中视图的名字同步成最新。
  useEffect(() => {
    if (!activeViewId) return;
    const current = (filterList ?? []).find((item) => item.id === activeViewId);
    if (current && current.name !== activeViewName) setViewName(current.name);
  }, [filterList, activeViewId, activeViewName, setViewName]);
  // 中栏视图标题的「N 条未读」和侧栏角标同源：把当前选中视图的未读数同步进 store。
  const activeViewUnreadCount =
    activeViewId && viewCounts ? (viewCounts[activeViewId] ?? 0) : null;
  useEffect(() => {
    setViewUnreadCount(activeViewUnreadCount);
  }, [activeViewUnreadCount, setViewUnreadCount]);
  const openEdit = useFilterEditorStore((state) => state.openEdit);
  const { remove } = useFilterMutations();
  const selectView = useFilterViewStore((state) => state.selectView);
  const handleSelectView = useCallback(
    (view: { id: string; name: string }) => {
      // 视图自带作用域，列表这边统一回到「全部」再叠加视图筛选
      onSelectAll?.(contentType);
      selectView(view, `all:${contentType}`);
    },
    [contentType, onSelectAll, selectView],
  );

  // 「订阅」区头部的右侧操作（全部展开 / 排序）—— 精修版直接放在标题行，
  // 订阅区标题行使用这一份，避免重复维护。
  const feedsHeaderActions = (
    <div className="flex items-center gap-0.5">
      <SidebarUnreadFilterButton
        active={unreadOnly}
        title={
          unreadOnly ? t("sidebar.show_all_sources") : t("sidebar.unread_only")
        }
        label={
          unreadOnly ? t("sidebar.show_all_sources") : t("sidebar.unread_only")
        }
        onToggle={setUnreadOnly}
      />
      <button
        type="button"
        onClick={handleToggleAllFolders}
        title={allFoldersOpen ? t("sidebar.collapse_all") : t("sidebar.expand_all")}
        aria-label={
          allFoldersOpen ? t("sidebar.collapse_all") : t("sidebar.expand_all")
        }
        disabled={folderNames.length === 0}
        className="flex size-6 items-center justify-center rounded-[var(--radius)] text-muted-foreground transition-colors duration-200 hover:bg-secondary/50 hover:text-foreground disabled:opacity-40"
      >
        {allFoldersOpen ? (
          <ChevronsDownUpIcon className="size-3.5" />
        ) : (
          <ChevronsUpDownIcon className="size-3.5" />
        )}
      </button>
      <DropdownMenu>
        <DropdownMenuTrigger asChild>
          <button
            className="flex size-6 items-center justify-center rounded-[var(--radius)] text-muted-foreground hover:bg-secondary/50 hover:text-foreground"
            aria-label={
              sortBy === "name"
                ? t("sidebar.sort_name")
                : sortBy === "date"
                  ? t("sidebar.sort_date")
                  : t("sidebar.sort_custom")
            }
          >
            {sortBy === "name" ? (
              <ArrowDownAZIcon className="size-3.5" />
            ) : sortBy === "date" ? (
              <CalendarIcon className="size-3.5" />
            ) : (
              <ListOrdered className="size-3.5" />
            )}
          </button>
        </DropdownMenuTrigger>
        <DropdownMenuContent align="end">
          <DropdownMenuItem
            onClick={() => setSortBy("name")}
            className={cn(sortBy === "name" && "bg-secondary")}
          >
            <ArrowDownAZIcon className="mr-2 size-4" />
            {t("sidebar.sort_name")}
          </DropdownMenuItem>
          <DropdownMenuItem
            onClick={() => setSortBy("date")}
            className={cn(sortBy === "date" && "bg-secondary")}
          >
            <CalendarIcon className="mr-2 size-4" />
            {t("sidebar.sort_date")}
          </DropdownMenuItem>
          <DropdownMenuItem
            onClick={() => setSortBy("custom")}
            className={cn(sortBy === "custom" && "bg-secondary")}
          >
            <ListOrdered className="mr-2 size-4" />
            {t("sidebar.sort_custom")}
          </DropdownMenuItem>
        </DropdownMenuContent>
      </DropdownMenu>
    </div>
  );

  return (
    <div
      className={cn(
        "flex h-full flex-col bg-transparent",
        isMobile && "pt-0.5",
      )}
    >
      <SidebarHeader
        onAddClick={() => onAddClick?.(feedContentType)}
        onCreateFolder={() => setIsCreateFolderOpen(true)}
        mobile={isMobile}
      />

      {showContentTypeSwitcher ? (
        <ContentTypeSwitcher
          contentType={contentType}
          counts={contentTypeCounts}
          recommendedCount={recommendedCount}
          onSelect={(type) => onSelectAll?.(type)}
          onPrefetchView={onPrefetchView}
          visibleViewTypes={visibleViewTypes}
          pluginViews={pluginViews}
          activePluginView={activePluginView}
          onSelectPluginView={onSelectPluginView}
          favoritesCount={favoritesCount}
          favoritesActive={favoritesActive}
          onSelectFavorites={onSelectFavorites}
        />
      ) : null}

      {/* Content */}
      <div className="relative flex-1 overflow-hidden">
        {favoritesActive ? (
          <SidebarScrollArea scrollKey="favorites-filters">
            <FavoritesSidebarFilters
              fallbackTotal={favoritesCount}
              onSelectDone={isMobile ? onRequestClose : undefined}
            />
          </SidebarScrollArea>
        ) : (
        <AnimatePresence initial={false} mode="popLayout">
          <motion.div
            key={animatedContentType}
            initial={
              isAnimationReady
                ? { x: direction > 0 ? "100%" : "-100%", opacity: 0 }
                : false
            }
            animate={{ x: 0, opacity: 1 }}
            exit={{ x: direction > 0 ? "-100%" : "100%", opacity: 0 }}
            transition={{
              x: { type: "spring", stiffness: 300, damping: 30 },
              opacity: { duration: 0.2 },
            }}
            className="absolute inset-0 will-change-[transform,opacity]"
          >
            <SidebarScrollArea scrollKey={animatedContentType} {...dndContainerProps()}>
              {/* 保存的筛选视图（设置 → 自动化 里维护；这里只是快捷入口，没有就不显示这一段） */}
              {savedViews.length > 0 && (
                <div
                  className={cn(
                    "mb-1.5",
                    isMobile && "mt-3 border-t border-border/50 pt-2",
                  )}
                >
                  <div className="px-2.5">
                    <span className="text-xs font-medium uppercase tracking-wider text-muted-foreground/70">
                      {t("sidebar.views")}
                    </span>
                  </div>
                  <div className="mt-0.5 space-y-px">
                    {savedViews.map((view) => (
                      <SmartViewFolder
                        key={view.id}
                        view={view}
                        count={viewCountOf(viewCounts, view.id)}
                        isActive={activeViewId === view.id}
                        isMobile={isMobile}
                        contentType={
                          animatedContentType === "allview"
                            ? "allview"
                            : feedContentType
                        }
                        feeds={feeds}
                        folders={folders}
                        isFeedSelected={isFeedSelected}
                        onSelectView={() => handleSelectView(view)}
                        onSelectFeed={onSelectFeed}
                        onRefreshView={() => handleRefreshView(view)}
                        onEdit={() => openEdit(view)}
                        onDelete={() => remove.mutate({ id: view.id })}
                      />
                    ))}
                  </div>
                </div>
              )}

              {/* 订阅区标题行：移动端顶部加一条发丝分隔线，把「视图区 / 订阅区」分开 */}
              <div
                className={cn(
                  "flex items-center justify-between px-2.5",
                  isMobile && "mt-3 border-t border-border/60 pt-2",
                )}
              >
                <span className="text-xs font-medium uppercase tracking-wider text-muted-foreground/70">
                  {t("sidebar.feeds")}
                </span>
                {feedsHeaderActions}
              </div>

              {/* Feed categories —— 分组之间留一点间距，让「一组订阅」读起来是一块；
                  21-2：按 parentId 建树，子文件夹缩进渲染在父级下面（OPML 多层导入的数据） */}
              <SidebarDndProvider value={dndValue}>
                <div className="space-y-px">
                {showUnreadOnlyEmpty ? (
                  <div className="px-2.5 py-6 text-center text-xs text-muted-foreground">
                    {t("sidebar.unread_only_empty")}
                  </div>
                ) : (
                  <>
                {folderTree.map((node, nodeIndex) => (
                  <div
                    key={node.folder.id}
                    className={nodeIndex > 0 ? "mt-1.5" : undefined}
                  >
                    <FolderNode
                      node={node}
                      depth={0}
                      listBoxMode={listBoxMode}
                      showTypeBadge={
                        animatedContentType === "recommended" ||
                        animatedContentType === "allview"
                      }
                      selectedFeedKeys={selectedFeedKeys}
                      folderUnreadCounts={folderUnreadCounts}
                      isFolderSelected={isFolderSelected}
                      onSelectFolder={
                        animatedContentType === "recommended"
                          ? (folderId) => onSelectFolder(folderId, "recommended")
                          : animatedContentType === "allview"
                            ? (folderId) => onSelectFolder(folderId, "allview")
                            : onSelectFolder
                      }
                      onSelectFeed={onSelectFeed}
                      handleRenameFolder={handleRenameFolder}
                      handleDeleteFolder={handleDeleteFolder}
                      handleChangeFolderType={handleChangeFolderType}
                      handleBulkOverrides={handleBulkOverrides}
                      handleRefreshFolder={handleRefreshFolder}
                      handleRefreshFeed={handleRefreshFeed}
                      handleEditFeed={handleEditFeed}
                      handleDeleteFeed={handleDeleteFeed}
                      handleMoveToFolder={handleMoveToFolder}
                      handleChangeFeedType={handleChangeFeedType}
                      folders={folders}
                      onMoveFolderToParent={handleMoveFolderToParent}
                      unreadCounts={displayCounts}
                      sortFeeds={sortFeeds}
                      isFeedSelected={isFeedSelected}
                    />
                  </div>
                ))}

                {listBoxMode ? (
                  <ListBox
                    aria-label="feeds"
                    selectionMode="single"
                    selectedKeys={selectedFeedKeys}
                    onAction={(key) => onSelectFeed(String(key))}
                    className="space-y-px"
                  >
                    {sortedUncategorizedFeeds.map((feed) => (
                  <FeedItem
                    asListBoxItem
                      key={feed.id}
                      feedId={feed.id}
                      showTypeBadge={animatedContentType === "recommended" || animatedContentType === "allview"}
                      name={feed.title}
                      feedUrl={feed.url}
                              siteUrl={feed.siteUrl}
                      onRefresh={handleRefreshFeed}
                      iconPath={feed.iconPath}
              iconBadgePath={feed.iconBadgePath}
              pluginBadges={feed.pluginBadges}
              badgeStates={feed.badgeStates}
              iconBadgeOverrides={feed.iconBadgeOverrides}
                      unreadCount={displayCounts.get(feed.id) || 0}
                      isActive={isFeedSelected(feed.id)}
                      errorMessage={feed.errorMessage}
                      onClick={() => onSelectFeed(feed.id)}
                      className="pl-2.5"
                      folders={folders}
                      folderId={feed.folderId}
                      contentType={feed.type}
                      sourceType={feed.sourceType}
                      syncSource={feed.syncSource}
                      onEdit={handleEditFeed}
                      onDelete={handleDeleteFeed}
                      onMoveToFolder={handleMoveToFolder}
                      onChangeType={handleChangeFeedType}
                    />
                    ))}
                  </ListBox>
                ) : (
                  sortedUncategorizedFeeds.map((feed) => (
                  <FeedItem
                    key={feed.id}
                    feedId={feed.id}
                    name={feed.title}
                    feedUrl={feed.url}
                    showTypeBadge={animatedContentType === "recommended" || animatedContentType === "allview"}
                            siteUrl={feed.siteUrl}
                    onRefresh={handleRefreshFeed}
                    iconPath={feed.iconPath}
              iconBadgePath={feed.iconBadgePath}
              pluginBadges={feed.pluginBadges}
              badgeStates={feed.badgeStates}
              iconBadgeOverrides={feed.iconBadgeOverrides}
                    unreadCount={displayCounts.get(feed.id) || 0}
                    isActive={isFeedSelected(feed.id)}
                    errorMessage={feed.errorMessage}
                    onClick={() => onSelectFeed(feed.id)}
                    className="pl-2.5"
                    folders={folders}
                    folderId={feed.folderId}
                    contentType={feed.type}
                    sourceType={feed.sourceType}
                    syncSource={feed.syncSource}
                    onEdit={handleEditFeed}
                    onDelete={handleDeleteFeed}
                    onMoveToFolder={handleMoveToFolder}
                    onChangeType={handleChangeFeedType}
                  />
                  ))
                )}
                  </>
                )}
                </div>
              </SidebarDndProvider>
            </SidebarScrollArea>
            {/* K0 · F1：侧栏挂点；没有贡献时 AreaMount 返回 null（不留空壳） */}
            <AreaMount
              area="sidebar"
              variant="block"
              selection={{}}
              wrapperClassName="space-y-2 px-2 pb-1"
            />
          </motion.div>
        </AnimatePresence>
      
        )}
      </div>

      <SidebarAccountBar
        avatarUrl={user?.avatarUrl}
        userName={user?.nickname || user?.username}
        onProfileClick={() => {
          onRequestClose?.();
          setIsProfileOpen(true);
        }}
        onSettingsClick={() => {
          onRequestClose?.();
          setIsSettingsOpen(true);
        }}
        onShortcutsClick={() => {
          onRequestClose?.();
          shortcutsHelp.toggle();
        }}
        onLogoutClick={logout}
        mobile={isMobile}
      />

      {/* 设置 / 资料弹窗挂在 App 顶层（与 Sheet 平级），不在这里 ——
          移动端 Sidebar 装在 Sheet 里，Sheet 一关 Sidebar 就卸载，
          挂在这里的弹窗会跟着消失（2026-09-20 移动端设置滑不动）。 */}
      <RenameFolderDialog
        folder={renamingFolder}
        open={renamingFolder !== null}
        onOpenChange={(open) => {
          if (!open) setRenamingFolder(null);
        }}
      />

      <CreateFolderDialog
        open={isCreateFolderOpen}
        onOpenChange={setIsCreateFolderOpen}
        contentType={feedContentType}
      />

      <FolderOverridesDialog
        open={bulkOverridesFolderId !== null}
        onOpenChange={(open) => {
          if (!open) setBulkOverridesFolderId(null);
        }}
        folderId={bulkOverridesFolderId}
        folderName={
          allFolders.find((item) => item.id === bulkOverridesFolderId)?.name
        }
        // 批量设置覆盖当前文件夹整棵子树（含所有嵌套子孙文件夹），且用 allFeeds
        // 避免推荐视图过滤掉无推荐的订阅、漏算变更明细。
        feeds={bulkOverridesFeeds}
      />

      {/* 编辑订阅弹窗已搬到 App 顶层（与设置弹窗平级，见 App.tsx）——
          移动端 Sidebar 装在 Sheet 里会随手势卸载，弹窗挂里面会跟着消失。
          开关走 editing-feed-store，第一栏与第二栏都能唤起。 */}
    </div>
  );
}

// Isolated scroll container - each AnimatePresence keyed child creates its own instance,
// so refs and effects never conflict between entering/exiting elements.
function SidebarScrollArea({
  scrollKey,
  children,
  onDragOver,
  onDrop,
}: {
  scrollKey: string;
  children: React.ReactNode;
  /** 桌面拖拽：拖到空白/根区时移出到根目录（见 Sidebar 的 dndContainerProps） */
  onDragOver?: (e: React.DragEvent) => void;
  onDrop?: (e: React.DragEvent) => void;
}) {
  const ref = useRef<HTMLDivElement>(null);

  useEffect(() => {
    const node = ref.current;
    if (!node) return;

    // Restore saved position
    const saved = sidebarScrollPositions.get(scrollKey);
    if (saved) {
      node.scrollTop = saved;
    }

    // Save on scroll
    const handleScroll = () => {
      sidebarScrollPositions.set(scrollKey, node.scrollTop);
    };

    node.addEventListener("scroll", handleScroll, { passive: true });
    return () => {
      node.removeEventListener("scroll", handleScroll);
    };
  }, [scrollKey]);

  return (
    <div
      ref={ref}
      className="h-full overflow-y-auto overscroll-y-contain px-1 pt-2 pb-[calc(0.5rem+env(safe-area-inset-bottom))] space-y-1"
      onDragOver={onDragOver}
      onDrop={onDrop}
    >
      {children}
    </div>
  );
}

/** 21-2：文件夹树递归节点（子文件夹缩进渲染在父级 children 里，订阅排在子文件夹前面） */
function FolderNode({
  node,
  depth,
  containerId,
  listBoxMode,
  showTypeBadge,
  selectedFeedKeys,
  folderUnreadCounts,
  isFolderSelected,
  onSelectFolder,
  onSelectFeed,
  handleRenameFolder,
  handleDeleteFolder,
  handleChangeFolderType,
  handleBulkOverrides,
  handleRefreshFolder,
  handleRefreshFeed,
  handleEditFeed,
  handleDeleteFeed,
  handleMoveToFolder,
  handleChangeFeedType,
  onMoveFolderToParent,
  folders,
  unreadCounts,
  sortFeeds,
  isFeedSelected,
}: {
  node: FolderTreeNode;
  depth: number;
  containerId?: string;
  listBoxMode: boolean;
  showTypeBadge: boolean;
  selectedFeedKeys: Set<string> | string[];
  folderUnreadCounts: Map<string, number>;
  isFolderSelected: (folderId: string) => boolean;
  onSelectFolder: (folderId: string, contentType?: ListViewType) => void;
  onSelectFeed: (feedId: string) => void;
  handleRenameFolder: (folderId: string) => void;
  handleDeleteFolder: (folderId: string) => void;
  handleChangeFolderType: (folderId: string, type: ContentType) => void;
  handleBulkOverrides: (folderId: string) => void;
  handleRefreshFolder: (folderId: string) => void;
  handleRefreshFeed: (feedId: string) => void;
  handleEditFeed: (feedId: string) => void;
  handleDeleteFeed: (feedId: string) => void;
  handleMoveToFolder: (feedId: string, folderId: string | null) => void;
  handleChangeFeedType: (feedId: string, type: ContentType) => void;
  onMoveFolderToParent: (folderId: string, parentId: string | null) => void;
  folders: Folder[];
  unreadCounts: Map<string, number>;
  sortFeeds: (feeds: Feed[]) => Feed[];
  isFeedSelected: (feedId: string) => boolean;
}) {
  const { folder } = node;
  const folderFeeds = sortFeeds(node.feeds);
  const childProps = {
    listBoxMode,
    showTypeBadge,
    selectedFeedKeys,
    folderUnreadCounts,
    isFolderSelected,
    onSelectFolder,
    onSelectFeed,
    handleRenameFolder,
    handleDeleteFolder,
    handleChangeFolderType,
    handleBulkOverrides,
    handleRefreshFolder,
    handleRefreshFeed,
    handleEditFeed,
    handleDeleteFeed,
    handleMoveToFolder,
    handleChangeFeedType,
    onMoveFolderToParent,
    folders,
    unreadCounts,
    sortFeeds,
    isFeedSelected,
  };
  return (
    <FeedCategory
      folderId={folder.id}
      name={folder.name}
      stateKey={folder.id}
      depth={depth}
      containerId={containerId}
      contentType={folder.type}
      showTypeBadge={showTypeBadge}
      folderOptions={folders}
      unreadCount={folderUnreadCounts.get(folder.id) || 0}
      isSelected={isFolderSelected(folder.id)}
      onSelect={() => onSelectFolder(folder.id, folder.type)}
      onRename={handleRenameFolder}
      onDelete={handleDeleteFolder}
      onChangeType={handleChangeFolderType}
      onBulkOverrides={handleBulkOverrides}
      onRefresh={handleRefreshFolder}
      onMoveToFolder={onMoveFolderToParent}
    >
      {node.children.map((child) => (
        <FolderNode
          key={child.folder.id}
          node={child}
          depth={depth + 1}
          containerId={folder.id}
          {...childProps}
        />
      ))}
      {listBoxMode ? (
        <ListBox
          aria-label={folder.name}
          selectionMode="single"
          selectedKeys={selectedFeedKeys}
          onAction={(key) => onSelectFeed(String(key))}
          className="space-y-px"
        >
          {folderFeeds.map((feed) => (
            <FeedItem
              asListBoxItem
              key={feed.id}
              feedId={feed.id}
              name={feed.title}
              showTypeBadge={showTypeBadge}
              feedUrl={feed.url}
              siteUrl={feed.siteUrl}
              onRefresh={handleRefreshFeed}
              iconPath={feed.iconPath}
              iconBadgePath={feed.iconBadgePath}
              pluginBadges={feed.pluginBadges}
              badgeStates={feed.badgeStates}
              iconBadgeOverrides={feed.iconBadgeOverrides}
              unreadCount={unreadCounts.get(feed.id) || 0}
              isActive={isFeedSelected(feed.id)}
              errorMessage={feed.errorMessage}
              onClick={() => onSelectFeed(feed.id)}
              className="pl-6"
              folders={folders}
              folderId={feed.folderId}
              contentType={feed.type}
              sourceType={feed.sourceType}
              syncSource={feed.syncSource}
              onEdit={handleEditFeed}
              onDelete={handleDeleteFeed}
              onMoveToFolder={handleMoveToFolder}
              onChangeType={handleChangeFeedType}
            />
          ))}
        </ListBox>
      ) : (
        folderFeeds.map((feed) => (
          <FeedItem
            key={feed.id}
            feedId={feed.id}
            name={feed.title}
            feedUrl={feed.url}
            showTypeBadge={showTypeBadge}
            siteUrl={feed.siteUrl}
            onRefresh={handleRefreshFeed}
            iconPath={feed.iconPath}
              iconBadgePath={feed.iconBadgePath}
              pluginBadges={feed.pluginBadges}
              badgeStates={feed.badgeStates}
              iconBadgeOverrides={feed.iconBadgeOverrides}
            unreadCount={unreadCounts.get(feed.id) || 0}
            isActive={isFeedSelected(feed.id)}
            errorMessage={feed.errorMessage}
            onClick={() => onSelectFeed(feed.id)}
            className="pl-6"
            folders={folders}
            folderId={feed.folderId}
            contentType={feed.type}
            sourceType={feed.sourceType}
            syncSource={feed.syncSource}
            onEdit={handleEditFeed}
            onDelete={handleDeleteFeed}
            onMoveToFolder={handleMoveToFolder}
            onChangeType={handleChangeFeedType}
          />
        ))
      )}
    </FeedCategory>
  );
}

function groupFeedsByFolder(
  folders: Folder[],
  feeds: Feed[],
): {
  foldersWithFeeds: FolderWithFeeds[];
  uncategorizedFeeds: Feed[];
} {
  const folderMap = new Map<string, Feed[]>();

  for (const folder of folders) {
    folderMap.set(folder.id, []);
  }

  const uncategorizedFeeds: Feed[] = [];

  for (const feed of feeds) {
    if (feed.folderId !== null && feed.folderId !== undefined) {
      const folderFeeds = folderMap.get(feed.folderId);
      if (folderFeeds) {
        folderFeeds.push(feed);
      } else {
        uncategorizedFeeds.push(feed);
      }
    } else {
      uncategorizedFeeds.push(feed);
    }
  }

  const foldersWithFeeds: FolderWithFeeds[] = folders.map((folder) => ({
    folder,
    feeds: folderMap.get(folder.id) || [],
  }));

  return { foldersWithFeeds, uncategorizedFeeds };
}

/**
 * 对外仍是具名导出 `Sidebar`（`@/components/sidebar` 的 barrel 原样转发），
 * 只是外面多包了一层 memo：调用方写法不变，props 类型不变。
 */
export const Sidebar = memo(SidebarImpl);
Sidebar.displayName = "Sidebar";
