import { useCallback, useEffect, useMemo } from "react";
import { useQueryClient } from "@tanstack/react-query";
import {
  isStarredSelection,
  selectionToParams,
  type SelectionType,
} from "@/hooks/useSelection";
import { useUISettingKey } from "@/hooks/useUISettings";
import { prefetchEntriesFirstPage } from "@/lib/entries-query";
import { entriesFirstPageSize } from "@/lib/entries-query-key";
import { useFilterViewStore } from "@/stores/filter-view-store";
import type { EntryListParams, ListViewType } from "@/types/api";
import type { AppearanceViewType } from "@/types/settings";

/** 首屏渲染稳定后再开始空闲预载，别和当前视图的首屏请求抢资源 */
const IDLE_PREFETCH_INITIAL_DELAY_MS = 1200;
/** 相邻两个视图预载之间的间隔，一次只预取一个视图的首屏小页 */
const IDLE_PREFETCH_GAP_MS = 350;

/**
 * 某个视图切过去时主列表会用的请求参数（只覆盖普通态：非星标 / 非已静音 / 无筛选视图）。
 *
 * 必须与 EntryList / PictureMasonry / VideoGrid / PodcastList 的 entriesListParams
 * 同口径，否则预载写入的 queryKey 对不上，切过去照样要现拉。
 */
export function buildEntryListViewParams(
  selection: SelectionType,
  contentType: ListViewType,
  unreadOnly: boolean,
): Omit<EntryListParams, "offset"> {
  return {
    ...selectionToParams(selection, contentType),
    unreadOnly,
    ...(contentType === "picture" ? { hasThumbnail: true } : {}),
  };
}

export interface UseViewPrefetchOptions {
  selection: SelectionType;
  /** 当前正在看的视图（不需要预载自己） */
  contentType: ListViewType;
  unreadOnly: boolean;
  /** 外观设置里当前可见的一级视图（按设置顺序） */
  visibleViewTypes: AppearanceViewType[];
}

/**
 * 视图切换首屏预载：
 * - 悬停 / 聚焦切换器里的某个视图项时立刻预取它的首屏小页（指针停上去就开始拉）；
 * - 当前视图稳定后的空闲时间，把其他可见视图的首屏小页依次预取一遍。
 *
 * 只预取第一页（entriesFirstPageSize 算出的「一屏多一点」条数），滚动后的其余数据
 * 仍由列表自己的无限滚动按需拉取。已有缓存的视图不会重复拉；图片视图（不截断正文，
 * 单次响应最重）和推荐视图（请求会触发画像学习）不做空闲预载，推荐视图仅在悬停时预取。
 */
export function useViewPrefetch({
  selection,
  contentType,
  unreadOnly,
  visibleViewTypes,
}: UseViewPrefetchOptions): {
  prefetchView: (type: ListViewType) => Promise<void>;
} {
  const queryClient = useQueryClient();
  const articleLayout = useUISettingKey("articleLayout");
  const videoLayout = useUISettingKey("videoLayout");
  const videoColumns = useUISettingKey("videoColumns");
  const rememberedUnreadOnly = Boolean(useUISettingKey("unreadOnly"));
  const mutedOnly = useFilterViewStore((state) => state.mutedOnly);
  const activeViewId = useFilterViewStore((state) => state.viewId);
  const viewScopeKey = useFilterViewStore((state) => state.scopeKey);

  const prefetchView = useCallback(
    async (type: ListViewType) => {
      // 图片视图列表接口不截断正文（hasThumbnail），首屏可能数 MB，不预载
      if (type === "picture") return;
      if (
        typeof document !== "undefined" &&
        document.visibilityState === "hidden"
      ) {
        return;
      }
      // 点顶部视图切换器统一走 selectAll：目标是「全局全部」列表，不是当前订阅 / 文件夹 /
      // 星标态；离开收藏这类无未读筛选的视图时会回到记住的未读档位。
      const targetSelection: SelectionType = { type: "all" };
      const targetUnreadOnly =
        selection.type === "favorites" ? rememberedUnreadOnly : unreadOnly;
      const currentIsCleanAll =
        selection.type === "all" &&
        !isStarredSelection(selection) &&
        !mutedOnly &&
        !activeViewId;
      if (
        currentIsCleanAll &&
        type === contentType &&
        targetUnreadOnly === unreadOnly
      ) {
        return;
      }
      // 当前处于「已静音回看」或同一作用域的保存筛选视图时，点同一个内容类型不会清掉筛选，
      // 目标列表仍带 mutedOnly / viewId，和全局预载口径对不上，宁可跳过。
      const keepsMutedOnly =
        mutedOnly &&
        selection.type === "all" &&
        !isStarredSelection(selection) &&
        type === contentType &&
        targetUnreadOnly === unreadOnly;
      const keepsActiveView =
        Boolean(activeViewId) && viewScopeKey === `all:${type}`;
      if (keepsMutedOnly || keepsActiveView) return;
      const params = buildEntryListViewParams(
        targetSelection,
        type,
        targetUnreadOnly,
      );
      await prefetchEntriesFirstPage(queryClient, params, {
        firstPageSize: entriesFirstPageSize(type, {
          articleLayout,
          videoLayout,
          videoColumns,
        }),
      });
    },
    [
      activeViewId,
      articleLayout,
      contentType,
      mutedOnly,
      queryClient,
      rememberedUnreadOnly,
      selection,
      unreadOnly,
      viewScopeKey,
      videoColumns,
      videoLayout,
    ],
  );

  const currentIsCleanAll =
    selection.type === "all" &&
    !isStarredSelection(selection) &&
    !mutedOnly &&
    !activeViewId;
  const idleTargets = useMemo(() => {
    return visibleViewTypes.filter(
      (type): type is ListViewType =>
        type !== "favorites" &&
        type !== "picture" &&
        type !== "recommended" &&
        !(currentIsCleanAll && type === contentType),
    );
  }, [currentIsCleanAll, visibleViewTypes, contentType]);

  useEffect(() => {
    if (idleTargets.length === 0) return;
    if (typeof window === "undefined") return;

    let cancelled = false;
    let timer: number | null = null;
    let idleHandle: number | null = null;
    let index = 0;
    let prefetchInFlight = false;

    const clearScheduled = () => {
      if (timer !== null) {
        window.clearTimeout(timer);
        timer = null;
      }
      if (
        idleHandle !== null &&
        typeof window.cancelIdleCallback === "function"
      ) {
        window.cancelIdleCallback(idleHandle);
        idleHandle = null;
      }
    };

    const canRun = () =>
      !cancelled &&
      (typeof document === "undefined" ||
        document.visibilityState !== "hidden");

    const scheduleNext = (delayMs: number) => {
      if (cancelled || prefetchInFlight || !canRun()) return;
      if (index >= idleTargets.length) return;
      const arm = () => {
        timer = null;
        if (!canRun() || prefetchInFlight) return;
        const run = () => {
          idleHandle = null;
          if (!canRun() || prefetchInFlight) return;
          const target = idleTargets[index];
          if (!target) return;
          index += 1;
          prefetchInFlight = true;
          void prefetchView(target).finally(() => {
            prefetchInFlight = false;
            if (!canRun() || index >= idleTargets.length) return;
            scheduleNext(IDLE_PREFETCH_GAP_MS);
          });
        };
        if (typeof window.requestIdleCallback === "function") {
          idleHandle = window.requestIdleCallback(run, { timeout: 1500 });
        } else {
          timer = window.setTimeout(run, 120);
        }
      };
      if (delayMs > 0) {
        timer = window.setTimeout(arm, delayMs);
      } else {
        arm();
      }
    };

    const onVisibilityChange = () => {
      if (cancelled) return;
      if (document.visibilityState === "hidden") {
        clearScheduled();
        return;
      }
      if (
        !prefetchInFlight &&
        timer === null &&
        idleHandle === null &&
        index < idleTargets.length
      ) {
        scheduleNext(IDLE_PREFETCH_GAP_MS);
      }
    };

    if (typeof document !== "undefined") {
      document.addEventListener("visibilitychange", onVisibilityChange);
    }
    if (canRun()) scheduleNext(IDLE_PREFETCH_INITIAL_DELAY_MS);
    // 后台标签页打开时先不排程；visibilitychange 回到可见后会接上剩余目标

    return () => {
      cancelled = true;
      if (typeof document !== "undefined") {
        document.removeEventListener("visibilitychange", onVisibilityChange);
      }
      clearScheduled();
    };
  }, [idleTargets, prefetchView]);

  return { prefetchView };
}
