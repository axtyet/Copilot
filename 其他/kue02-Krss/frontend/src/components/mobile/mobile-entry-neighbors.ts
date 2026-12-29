import { useCallback, useEffect, useMemo, useSyncExternalStore } from "react";
import type { QueryClient } from "@tanstack/react-query";
import {
  getDeferredRemovalsVersion,
  mergeDeferredRemovals,
  subscribeDeferredRemovals,
} from "@/components/entry-list/deferred-removal";
import {
  entriesInfiniteQueryKey,
  type EntriesListParams,
} from "@/lib/entries-query-key";
import type { Entry, EntryListResponse } from "@/types/api";

export interface MobileEntryNeighbors {
  previous?: Entry;
  next?: Entry;
  position: number;
  total: number;
}

type EntriesListQueryKey = ReturnType<typeof entriesInfiniteQueryKey>;

interface ActiveListRegistration {
  token: number;
  queryKey: EntriesListQueryKey;
}

let activeListRegistration: ActiveListRegistration | null = null;
let nextRegistrationToken = 0;
let activeListVersion = 0;
const activeListListeners = new Set<() => void>();

function notifyActiveListListeners(): void {
  activeListVersion += 1;
  for (const listener of Array.from(activeListListeners)) listener();
}

/**
 * 注册「当前正在展示的主列表」精确 query key（由 EntryList / PictureMasonry /
 * VideoGrid / PodcastList 的主查询参数生成）。详情打开时列表仍保持挂载，注册不随
 * isActive 清除；换列表（selection / 筛选视图 / 星标 / 未读 / 内容类型变化）时
 * effect 重新注册；列表卸载时才注销。
 *
 * 返回注销函数；仅当自己仍是当前注册者时才清空，避免新旧列表交接时旧清理误删新注册。
 */
export function registerMobileEntryList(
  queryKey: EntriesListQueryKey,
): () => void {
  const token = ++nextRegistrationToken;
  activeListRegistration = { token, queryKey };
  notifyActiveListListeners();
  return () => {
    if (activeListRegistration?.token !== token) return;
    activeListRegistration = null;
    notifyActiveListListeners();
  };
}

/** 仅供测试清理模块级注册，正常业务流程由列表组件卸载/切换自动维护。 */
export function resetMobileEntryListRegistration(): void {
  activeListRegistration = null;
  notifyActiveListListeners();
}

/**
 * 列表组件用：把主列表查询参数（与 useEntriesInfinite 完全一致）注册为当前展示列表。
 * 传 null / undefined 表示当前组件不应参与邻篇（例如未启用或不是主列表）。
 */
export function useRegisterMobileEntryList(
  params: EntriesListParams | null | undefined,
): void {
  const paramsSignature = params ? JSON.stringify(params) : "";
  const queryKey = useMemo(() => {
    if (!paramsSignature) return null;
    return entriesInfiniteQueryKey(
      JSON.parse(paramsSignature) as EntriesListParams,
    );
  }, [paramsSignature]);
  useEffect(() => {
    if (!queryKey) return undefined;
    return registerMobileEntryList(queryKey);
  }, [queryKey]);
}

function getActiveListQueryKey(): EntriesListQueryKey | null {
  return activeListRegistration?.queryKey ?? null;
}

/**
 * 移动端上下篇的唯一取数口径：只读取**当前正在展示的主列表**（通过
 * registerMobileEntryList 注册的精确 query key），不再扫描所有 `["entries", …]`
 * 缓存比长度——其它筛选 / 推荐 / 收藏 / folded 查询更长的缓存不会干扰邻篇。
 *
 * 在命中查询的数据上按 EntryList 同口径合并 deferred 移除条目，保证已读重拉后当前篇
 * 仍留在原位；翻页 / 刷新（同一 query key 的 pages 变化）由缓存订阅自动触发刷新。
 */
export function findMobileEntryNeighbors(
  queryClient: Pick<QueryClient, "getQueryCache">,
  entryId: string,
): MobileEntryNeighbors | null {
  const activeQueryKey = getActiveListQueryKey();
  if (!activeQueryKey) return null;
  const query = queryClient.getQueryCache().findAll({
    queryKey: activeQueryKey,
    exact: true,
  })[0];
  const data = query?.state.data as { pages?: EntryListResponse[] } | undefined;
  // 与 EntryList 同口径：把「已读但先别摘」的 deferred 条目插回后再找当前篇，
  // 否则列表重拉（如只看未读）移除当前已读条目后邻篇计算会直接返回 null。
  const entries = mergeDeferredRemovals(
    data?.pages?.flatMap((page) => page.entries ?? []) ?? [],
  );

  const index = entries.findIndex((item) => item.id === entryId);
  if (index < 0) return null;
  return {
    previous: index > 0 ? entries[index - 1] : undefined,
    next: index < entries.length - 1 ? entries[index + 1] : undefined,
    position: index + 1,
    total: entries.length,
  };
}

/**
 * 只包含上下篇 id 的签名；字符串可直接作为 `useSyncExternalStore` 快照，
 * 缓存里其它字段变化时不会触发 pager / 页边预览重渲染。
 */
export function mobileEntryNeighborsSignature(
  queryClient: Pick<QueryClient, "getQueryCache">,
  entryId: string,
): string {
  const nav = findMobileEntryNeighbors(queryClient, entryId);
  if (!nav) return "";
  return `${nav.previous?.id ?? ""}\u0000${nav.next?.id ?? ""}`;
}

/** 订阅当前列表切换 + 列表缓存 + deferred 变化的邻篇 hook。 */
export function useMobileEntryNeighbors(
  queryClient: Pick<QueryClient, "getQueryCache">,
  entryId: string,
): MobileEntryNeighbors | null {
  const subscribe = useCallback(
    (listener: () => void) => {
      const cache = queryClient.getQueryCache();
      const unsubscribeCache =
        cache && typeof cache.subscribe === "function"
          ? cache.subscribe(listener)
          : () => {};
      // deferred 记账本身不一定伴随 query cache 变化（插入 / 清理 / patch），
      // 与缓存订阅一起触发刷新，position/total 或邻篇对象字段变化也能及时更新。
      const unsubscribeDeferred = subscribeDeferredRemovals(listener);
      activeListListeners.add(listener);
      return () => {
        activeListListeners.delete(listener);
        unsubscribeCache();
        unsubscribeDeferred();
      };
    },
    [queryClient],
  );
  const getSnapshot = useCallback(() => {
    const navSignature = mobileEntryNeighborsSignature(queryClient, entryId);
    if (navSignature === "") return "";
    // 把当前列表版本与 deferred 版本并入快照：即使邻篇 id 未变，也要重算
    // position/total 与邻篇对象（换列表或 deferred 变化都可能改变序号/总数）。
    return `${activeListVersion}\u0000${getDeferredRemovalsVersion()}\u0000${navSignature}`;
  }, [queryClient, entryId]);
  const snapshot = useSyncExternalStore(subscribe, getSnapshot, getSnapshot);
  return useMemo(
    () =>
      snapshot === "" ? null : findMobileEntryNeighbors(queryClient, entryId),
    [queryClient, entryId, snapshot],
  );
}
