import { useCallback, useMemo } from "react";
import { useQueryClient } from "@tanstack/react-query";
import { useLocation, useSearch, type NavigateOptions } from "wouter";
import { getEntry } from "@/api";
import {
  buildPath,
  parseRoute,
  type RouteState,
} from "@/lib/router";
import {
  useUISettingKey,
  setUISetting,
} from "@/hooks/useUISettings";
import type {
  ListViewType,
  MarkAllReadParams,
  EntryListParams,
} from "@/types/api";

type StarredOverlay = {
  /** 星标作为叠加在当前条目列表上的筛选态（不是独立 selection） */
  starred?: boolean;
  /** 星标漏斗关闭时：看「全部星标」（全局所有星标，不带任何范围参数）；
   * 开启 / 缺省：只看当前条目列表范围内的星标。 */
  starredAll?: boolean;
};

export type SelectionType =
  | ({ type: "all" } & StarredOverlay)
  | ({ type: "feed"; feedId: string } & StarredOverlay)
  | ({ type: "folder"; folderId: string } & StarredOverlay)
  | ({ type: "favorites" } & StarredOverlay);

/** 当前是否处于星标筛选态 */
export function isStarredSelection(selection: SelectionType): boolean {
  return Boolean(selection.starred);
}

/** 星标筛选态是否为「全部星标」（全局，不带范围） */
export function isStarredAll(selection: SelectionType): boolean {
  return isStarredSelection(selection) && Boolean(selection.starredAll);
}

/** 剥离星标叠加层，回到普通条目列表 */
function stripStarred(selection: SelectionType): SelectionType {
  if (!isStarredSelection(selection)) return selection;
  const { starred: _starred, starredAll: _starredAll, ...rest } = selection;
  return rest;
}

/**
 * 条目列表 / 计数 / 未读数 / 全部标已读共用的请求口径。
 *
 * - 普通态：按 当前内容类型（全部/文件夹）或订阅源 取条目。
 * - 星标态：
 *   - 全局全部星标（starredAll）：只带 starredOnly + includeMuted，不带任何范围参数；
 *   - 当前列表范围内星标：保留当前 feedId/folderId/contentType，再叠 starredOnly + includeMuted。
 */
export function selectionToParams(
  selection: SelectionType,
  contentType?: ListViewType,
): Partial<EntryListParams> {
  const starred = isStarredSelection(selection);
  const starredAll = isStarredAll(selection);

  if (starred && starredAll) {
    return { starredOnly: true, includeMuted: true };
  }

  const params: Partial<EntryListParams> = {};
  switch (selection.type) {
    case "feed":
      params.feedId = selection.feedId;
      break;
    case "folder":
      params.folderId = selection.folderId;
      break;
  }

  const contentTypeApplies =
    Boolean(contentType) &&
    (selection.type === "all" ||
      selection.type === "folder" ||
      (selection.type === "feed" &&
        (contentType === "recommended" || contentType === "allview")));
  if (contentTypeApplies) params.contentType = contentType;

  if (starred) {
    params.starredOnly = true;
    params.includeMuted = true;
  }
  return params;
}

/** 哪些内容类型不读「保存视图 / 已静音回看」过滤 store（视频 / 图片 / 播客列表） */
const CONTENT_TYPES_WITHOUT_FILTER_STORE = new Set<ListViewType>([
  "video",
  "picture",
  "podcast",
]);

export interface ViewScopeStore {
  viewId: string | null;
  scopeKey: string | null;
  mutedOnly: boolean;
}

/**
 * 「全部标为已读」请求体，必须与当前列表同口径：
 * - 星标态带 starredOnly；全局全部星标时不带任何范围 / viewId；
 * - 保存视图激活且作用域匹配时带 viewId；
 * - 已静音回看只带 mutedOnly。
 */
export function buildMarkAllReadParams(
  selection: SelectionType,
  contentType: ListViewType,
  store: ViewScopeStore,
): Partial<MarkAllReadParams> {
  const usesFilterStore =
    !CONTENT_TYPES_WITHOUT_FILTER_STORE.has(contentType);
  const starred = isStarredSelection(selection);
  const starredAll = isStarredAll(selection);
  const useMuted =
    usesFilterStore &&
    store.mutedOnly &&
    !starred &&
    selection.type !== "favorites";

  if (starred) {
    if (starredAll) return { starredOnly: true };
    const base = selectionToParams(selection, contentType);
    const { includeMuted: _includeMuted, ...scope } = base;
    const params: Partial<MarkAllReadParams> = {
      ...scope,
      starredOnly: true,
    };
    if (
      usesFilterStore &&
      selection.type === "all" &&
      store.viewId &&
      store.scopeKey === `all:${contentType}`
    ) {
      params.viewId = store.viewId;
    }
    return params;
  }

  const base = selectionToParams(selection, useMuted ? undefined : contentType);
  const { includeMuted: _includeMuted, ...scope } = base;
  const params: Partial<MarkAllReadParams> = { ...scope };
  if (
    usesFilterStore &&
    !useMuted &&
    selection.type === "all" &&
    store.viewId &&
    store.scopeKey === `all:${contentType}`
  ) {
    params.viewId = store.viewId;
  }
  if (useMuted) params.mutedOnly = true;
  return params;
}

/** 收藏这类不参与未读筛选的视图：进入时写死 unread=false，离开时回到记住的档位 */
function leavingUnreadFreeView(route: RouteState): boolean {
  return route.selection.type === "favorites";
}

export function useSelection() {
  const [location, navigate] = useLocation();
  const search = useSearch();
  const rememberedUnreadOnly = useUISettingKey("unreadOnly");
  const route = useMemo<RouteState>(
    () => parseRoute(location, search, rememberedUnreadOnly),
    [location, search, rememberedUnreadOnly],
  );
  const routeState: RouteState = route;

  const navigateWithRoute = useCallback(
    (next: Partial<RouteState>, options?: NavigateOptions) => {
      const merged: RouteState = {
        selection: next.selection ?? routeState.selection,
        entryId: next.entryId !== undefined ? next.entryId : routeState.entryId,
        unreadOnly: next.unreadOnly !== undefined ? next.unreadOnly : routeState.unreadOnly,
        contentType: next.contentType ?? routeState.contentType,
      };
      navigate(buildPath(merged.selection, merged.entryId, merged.unreadOnly, merged.contentType), {
        replace: options?.replace,
      });
    },
    [navigate, routeState],
  );

  // 列表级切换一律显式清空 entryId：正文栏随列表切换自动关闭
  // （与 efaa6972 重写前旧实现一致：旧 selectAll/selectFeed/selectFolder/selectStarred/selectFavorites
  // 都在 buildPath 第二段传 null）。
  const selectAll = useCallback(
    (contentType?: ListViewType, options?: NavigateOptions) => {
      navigateWithRoute(
        {
          selection: { type: "all" },
          entryId: null,
          contentType: contentType ?? routeState.contentType,
          unreadOnly: leavingUnreadFreeView(routeState)
            ? rememberedUnreadOnly
            : routeState.unreadOnly,
        },
        options,
      );
    },
    [navigateWithRoute, routeState, rememberedUnreadOnly],
  );

  const selectFeed = useCallback(
    (feedId: string, options?: NavigateOptions, contentType?: ListViewType) => {
      navigateWithRoute(
        {
          selection: { type: "feed", feedId },
          entryId: null,
          contentType: contentType ?? routeState.contentType,
          unreadOnly: leavingUnreadFreeView(routeState)
            ? rememberedUnreadOnly
            : routeState.unreadOnly,
        },
        options,
      );
    },
    [navigateWithRoute, routeState, rememberedUnreadOnly],
  );

  const selectFolder = useCallback(
    (folderId: string, options?: NavigateOptions, contentType?: ListViewType) => {
      navigateWithRoute(
        {
          selection: { type: "folder", folderId },
          entryId: null,
          contentType: contentType ?? routeState.contentType,
          unreadOnly: leavingUnreadFreeView(routeState)
            ? rememberedUnreadOnly
            : routeState.unreadOnly,
        },
        options,
      );
    },
    [navigateWithRoute, routeState, rememberedUnreadOnly],
  );

  const selectFavorites = useCallback(
    (options?: NavigateOptions) => {
      navigateWithRoute(
        { selection: { type: "favorites" }, entryId: null, unreadOnly: false },
        options,
      );
    },
    [navigateWithRoute],
  );

  // 在收藏视图里选/取消选中一条收藏：不预取条目（收藏不是 Entry），只改地址栏第二段。
  const selectFavorite = useCallback(
    (favoriteId: string | null, options?: NavigateOptions) => {
      navigateWithRoute(
        { selection: { type: "favorites" }, entryId: favoriteId },
        options,
      );
    },
    [navigateWithRoute],
  );

  const queryClient = useQueryClient();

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
      navigateWithRoute({ entryId }, options);
    },
    [navigateWithRoute, queryClient, routeState.selection.type],
  );

  /**
   * 切换星标筛选态。
   * - 当前在星标态：退出，回到当前列表的普通状态（未读档位回到记住的那一档）；
   * - 否则：在当前条目列表范围上叠加星标（默认「当前列表范围」，漏斗开启）。
   */
  const toggleStarred = useCallback(() => {
    if (isStarredSelection(routeState.selection)) {
      navigateWithRoute({
        selection: stripStarred(routeState.selection),
        entryId: null,
        unreadOnly: rememberedUnreadOnly,
      });
      return;
    }
    const base = stripStarred(routeState.selection);
    if (base.type === "favorites") return;
    navigateWithRoute({
      selection: { ...base, starred: true, starredAll: false },
      entryId: null,
      unreadOnly: false,
    });
  }, [navigateWithRoute, routeState.selection, rememberedUnreadOnly]);

  /**
   * 星标漏斗：开启 = 只看当前条目列表范围的星标；关闭 = 全部星标（全局）。
   * 仅在星标态下可用。
   */
  const toggleStarredAll = useCallback(() => {
    const selection = routeState.selection;
    if (!isStarredSelection(selection) || selection.type === "favorites") return;
    navigateWithRoute({
      selection: { ...selection, starred: true, starredAll: !isStarredAll(selection) },
      entryId: null,
    });
  }, [navigateWithRoute, routeState.selection]);

  const toggleUnreadOnly = useCallback(() => {
    const next = !routeState.unreadOnly;
    setUISetting("unreadOnly", next);
    navigateWithRoute({ unreadOnly: next });
  }, [navigateWithRoute, routeState.unreadOnly]);

  const setContentType = useCallback(
    (contentType: ListViewType) => {
      navigateWithRoute({ contentType });
    },
    [navigateWithRoute],
  );

  return {
    selection: routeState.selection,
    selectedEntryId: routeState.entryId,
    unreadOnly: routeState.unreadOnly,
    contentType: routeState.contentType,
    selectAll,
    selectFeed,
    selectFolder,
    selectFavorites,
    selectFavorite,
    selectEntry,
    toggleStarred,
    toggleStarredAll,
    toggleUnreadOnly,
    setContentType,
  };
}

export type UseSelection = ReturnType<typeof useSelection>;
