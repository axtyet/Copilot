import { useCallback, useMemo } from "react";
import { useQueryClient } from "@tanstack/react-query";
import { useLocation, useSearch } from "wouter";
import { parseRoute, buildPath } from "@/lib/router";
import { useUISettingKey, setUISetting } from "@/hooks/useUISettings";
import { getEntry } from "@/api";
import type { ListViewType } from "@/types/api";

export type SelectionType =
  | { type: "all" }
  | { type: "feed"; feedId: string }
  | { type: "folder"; folderId: string }
  // viewOnly = 只显示当前内容类型（视图）下的星标条目
  | { type: "starred"; viewOnly?: boolean }
  // favorites = 收藏视图（外部平台「我的收藏」聚合，没有已读状态）
  | { type: "favorites" };

interface NavigateOptions {
  replace?: boolean;
}

interface UseSelectionReturn {
  selection: SelectionType;
  selectAll: (contentType?: ListViewType, options?: NavigateOptions) => void;
  selectFeed: (
    feedId: string,
    options?: NavigateOptions,
    contentType?: ListViewType,
  ) => void;
  selectFolder: (
    folderId: string,
    options?: NavigateOptions,
    contentType?: ListViewType,
  ) => void;
  selectStarred: (options?: NavigateOptions, viewOnly?: boolean) => void;
  selectFavorites: (options?: NavigateOptions) => void;
  selectFavorite: (favoriteId: string | null, options?: NavigateOptions) => void;
  selectedEntryId: string | null;
  selectEntry: (entryId: string | null, options?: NavigateOptions) => void;
  unreadOnly: boolean;
  toggleUnreadOnly: () => void;
  contentType: ListViewType;
  setContentType: (contentType: ListViewType) => void;
}

export function useSelection(): UseSelectionReturn {
  const [location, navigate] = useLocation();
  const search = useSearch();
  const queryClient = useQueryClient();

  /**
   * 47-1（用户 2026-10-12）：地址栏没带 `?unread` 时用「记住的那一档」——
   * 默认 true（只显示未读），用户手动关掉后写回设置、下次打开仍是他上次那档。
   */
  const rememberedUnreadOnly = useUISettingKey("unreadOnly");

  const routeState = useMemo(
    () => parseRoute(location, search, rememberedUnreadOnly),
    [location, search, rememberedUnreadOnly],
  );

  /**
   * 收藏 / 星标是不参与未读筛选的视图：它们路由里被写死的 `unread=false` 只服务自身。
   * 从这两类视图切回普通视图（全部 / 订阅 / 文件夹）时，未读档位要回到用户记住的
   * 那一档（UI 设置 `unreadOnly`，默认只看未读），不能把收藏视图的 false 带过去，
   * 否则普通视图会被地址栏里的 `unread=false` 卡成「显示全部」。
   */
  const leavingUnreadFreeView =
    routeState.selection.type === "favorites" ||
    routeState.selection.type === "starred";
  const unreadForNormalView = leavingUnreadFreeView
    ? rememberedUnreadOnly
    : routeState.unreadOnly;

  const selectAll = useCallback(
    (contentType?: ListViewType, options?: NavigateOptions) => {
      navigate(
        buildPath(
          { type: "all" },
          null,
          unreadForNormalView,
          contentType ?? routeState.contentType,
        ),
        options,
      );
    },
    [navigate, unreadForNormalView, routeState.contentType],
  );

  const selectFeed = useCallback(
    (feedId: string, options?: NavigateOptions, contentType?: ListViewType) => {
      navigate(
        buildPath(
          { type: "feed", feedId },
          null,
          unreadForNormalView,
          // 24-3：默认跟当前 ?type=；搜索跳订阅时调用方传目标订阅实际的类型，
          // 否则目标订阅不在当前类型下就是一片空。
          contentType ?? routeState.contentType,
        ),
        options,
      );
    },
    [navigate, unreadForNormalView, routeState.contentType],
  );

  const selectFolder = useCallback(
    (
      folderId: string,
      options?: NavigateOptions,
      contentType?: ListViewType,
    ) => {
      navigate(
        buildPath(
          { type: "folder", folderId },
          null,
          unreadForNormalView,
          // 文件夹自带内容类型：切换内容类型的动画期间侧栏仍短暂渲染旧类型的文件夹树，
          // 若沿用 routeState.contentType（已是新类型）就会用「旧类型文件夹 id + 新类型」拼路径，
          // 后端按 feeds.type=新类型 过滤该文件夹子树得 0 条 ⇒ 空列表（用户报「标着十几条却没有任何条目」）。
          // 调用方传入文件夹自身的 type 即可根治（同 24-3 selectFeed 的口径）。
          contentType ?? routeState.contentType,
        ),
        options,
      );
    },
    [navigate, unreadForNormalView, routeState.contentType],
  );

  const selectStarred = useCallback(
    /**
     * viewOnly = 「只显示当前视图的星标」那一档。
     *
     * 20-2（用户 2026-09-18：星标入口收敛 + 默认选中）：**缺省就是 true** ——
     * 从侧栏「星标」进来看到的是当前内容类型下的星标；要看全部星标，
     * 在第二栏列表头把那个图标按钮关掉（传 false）。
     */
    (options?: NavigateOptions, viewOnly = true) => {
      navigate(
        buildPath(
          { type: "starred", viewOnly },
          null,
          // 星标是「收藏」视图，不应该受当前未读筛选影响：
          // 之前沿用 routeState.unreadOnly，从「只看未读」进星标会拼出
          // `/starred?unread=true`，而此时收藏里多半没有未读条目 ⇒ 空列表。
          // 这里（以及所有调用点）一律 unread=false。
          false,
          routeState.contentType,
        ),
        options,
      );
    },
    [navigate, routeState.contentType],
  );

  const selectFavorites = useCallback(
    (options?: NavigateOptions) => {
      navigate(
        buildPath(
          { type: "favorites" },
          null,
          // 收藏视图不受未读筛选影响
          false,
          routeState.contentType,
        ),
        options,
      );
    },
    [navigate, routeState.contentType],
  );

  // 在收藏视图里选/取消选中一条收藏：不预取条目（收藏不是 Entry），只改地址栏第二段。
  const selectFavorite = useCallback(
    (favoriteId: string | null, options?: NavigateOptions) => {
      navigate(
        buildPath(
          { type: "favorites" },
          favoriteId,
          false,
          routeState.contentType,
        ),
        options,
      );
    },
    [navigate, routeState.contentType],
  );

  const selectEntry = useCallback(
    (entryId: string | null, options?: NavigateOptions) => {
      if (entryId !== null && routeState.selection.type !== "favorites") {
        queryClient
          .prefetchQuery({
            queryKey: ["entry", entryId],
            queryFn: () => getEntry(entryId),
          })
          .catch(() => {});
      }
      navigate(
        buildPath(
          routeState.selection,
          entryId,
          routeState.unreadOnly,
          routeState.contentType,
        ),
        options,
      );
    },
    [
      navigate,
      queryClient,
      routeState.selection,
      routeState.unreadOnly,
      routeState.contentType,
    ],
  );

  const toggleUnreadOnly = useCallback(() => {
    const next = !routeState.unreadOnly;
    // 47-1：把这一档记下来（用户 2026-10-12 拍板「默认开 + 记住上次选择」）。
    // 写设置与导航都做：设置管「下次打开」，导航管「当场这一屏」。
    setUISetting("unreadOnly", next);
    navigate(
      buildPath(
        routeState.selection,
        routeState.entryId,
        next,
        routeState.contentType,
      ),
      { replace: true },
    );
  }, [
    navigate,
    routeState.selection,
    routeState.entryId,
    routeState.unreadOnly,
    routeState.contentType,
  ]);

  const setContentType = useCallback(
    (contentType: ListViewType) => {
      navigate(
        buildPath(
          routeState.selection,
          routeState.entryId,
          routeState.unreadOnly,
          contentType,
        ),
      );
    },
    [navigate, routeState.selection, routeState.entryId, routeState.unreadOnly],
  );

  return {
    selection: routeState.selection,
    selectAll,
    selectFeed,
    selectFolder,
    selectStarred,
    selectFavorites,
    selectFavorite,
    selectedEntryId: routeState.entryId,
    selectEntry,
    unreadOnly: routeState.unreadOnly,
    toggleUnreadOnly,
    contentType: routeState.contentType,
    setContentType,
  };
}

export function selectionToParams(
  selection: SelectionType,
  contentType?: ListViewType,
): {
  feedId?: string;
  folderId?: string;
  starredOnly?: boolean;
  contentType?: ListViewType;
} {
  const base: {
    feedId?: string;
    folderId?: string;
    starredOnly?: boolean;
    contentType?: ListViewType;
  } = {};

  // all 用内容类型来筛；folder 也要带上：文件夹子树里可能有不同内容类型的订阅
  // （OPML 导入可造出跨类型嵌套），不带则列表显示全部类型、头部未读数/全部标读只算当前类型，
  // 出现「列表条数与数量对不上」。带上后列表/计数/全部标读三处口径一致。
  // 例外：星标视图里那一档「只显示当前视图」也要按内容类型筛（用户 2026-09-17 要求）
  if (
    contentType &&
    (selection.type === "all" ||
      selection.type === "folder" ||
      // 推荐视图按订阅筛选时仍要带 contentType=recommended：推荐接口据此走推荐候选
      // 再叠加 feedId 过滤；不带的话普通列表接口会把这个订阅的未读条目全量吐出来。
      (selection.type === "feed" && contentType === "recommended") ||
      (selection.type === "starred" && selection.viewOnly))
  ) {
    base.contentType = contentType;
  }

  switch (selection.type) {
    case "all":
      return base;
    case "feed":
      return { ...base, feedId: selection.feedId };
    case "folder":
      return { ...base, folderId: selection.folderId };
    case "starred":
      return { ...base, starredOnly: true };
    case "favorites":
      return base;
  }
}
