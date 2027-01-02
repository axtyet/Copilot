import { infiniteQueryOptions, type QueryClient } from "@tanstack/react-query";
import { listEntries } from "@/api";
import { countLoadedEntriesMatchingFilter } from "@/lib/entry-pagination";
import {
  ENTRIES_LIST_STALE_MS,
  ENTRIES_PAGE_SIZE,
  entriesInfiniteQueryKey,
  type EntriesListParams,
} from "@/lib/entries-query-key";

export interface EntriesInfiniteQueryOptions {
  /**
   * 首屏（offset=0）请求条数；不传保持每页 50。
   * 只影响 offset=0 那次请求的 limit，不参与 queryKey（预载与正式查询共用缓存）。
   */
  firstPageSize?: number;
}

/**
 * 条目无限列表的共用查询配置：useEntriesInfinite 与视图预载（prefetchEntriesFirstPage）
 * 必须走同一份 queryKey / queryFn / getNextPageParam，预载的数据才能被正式查询直接命中。
 */
export function entriesInfiniteQueryOptions(
  params: EntriesListParams,
  options: EntriesInfiniteQueryOptions = {},
) {
  const pageSize = params.limit ?? ENTRIES_PAGE_SIZE;
  const firstPageSize = Math.min(options.firstPageSize ?? pageSize, pageSize);
  return infiniteQueryOptions({
    queryKey: entriesInfiniteQueryKey(params),
    queryFn: ({ pageParam, signal }) =>
      listEntries(
        {
          ...params,
          limit: pageParam === 0 ? firstPageSize : pageSize,
          offset: pageParam,
        },
        signal,
      ),
    getNextPageParam: (lastPage, allPages) => {
      if (!lastPage.hasMore) return undefined;
      return countLoadedEntriesMatchingFilter(allPages, {
        unreadOnly: params.unreadOnly,
        starredOnly: params.starredOnly,
      });
    },
    initialPageParam: 0,
  });
}

/**
 * 把某个视图的「首屏小页」预取进 React Query 缓存（切换视图时直接命中）。
 *
 * - 已有缓存（哪怕 stale）就不动：留给切换后的正常读取 / 头部同步 / 显式失效，
 *   避免预载反过来触发整窗重拉；
 * - 正在拉取（例如空闲预载与鼠标悬停预载撞车）也不重复发；
 * - 失败静默：预载只是锦上添花，真正切过去时组件自己的查询会按正常路径重试。
 */
export async function prefetchEntriesFirstPage(
  queryClient: QueryClient,
  params: EntriesListParams,
  options: EntriesInfiniteQueryOptions = {},
): Promise<void> {
  const key = entriesInfiniteQueryKey(params);
  const state = queryClient.getQueryState(key);
  if (
    state &&
    (state.data !== undefined ||
      state.fetchStatus === "fetching" ||
      state.status === "error")
  ) {
    return;
  }
  try {
    await queryClient.prefetchInfiniteQuery({
      ...entriesInfiniteQueryOptions(params, options),
      staleTime: ENTRIES_LIST_STALE_MS,
    });
  } catch {
    // 预载失败静默，切到该视图时再按正常查询重试
  }
}
