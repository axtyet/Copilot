import { useCallback, useMemo, useSyncExternalStore } from "react";
import type { QueryClient } from "@tanstack/react-query";
import {
  getDeferredRemovalsVersion,
  mergeDeferredRemovals,
  subscribeDeferredRemovals,
} from "@/components/entry-list/deferred-removal";
import type { Entry, EntryListResponse } from "@/types/api";

export interface MobileEntryNeighbors {
  previous?: Entry;
  next?: Entry;
  position: number;
  total: number;
}

/**
 * 移动端上下篇的唯一取数口径：扫描 react-query 缓存里所有 `["entries", …]` 列表查询，
 * 取包含当前条目且最长的一份，返回前后项与序号。
 *
 * 页边预览（上下拉）与左右滑动 pager 共用，避免两套邻篇计算分叉。
 */
export function findMobileEntryNeighbors(
  queryClient: Pick<QueryClient, "getQueryCache">,
  entryId: string,
): MobileEntryNeighbors | null {
  const queries = queryClient.getQueryCache().findAll({ queryKey: ["entries"] });
  let best: Entry[] = [];

  for (const query of queries) {
    const data = query.state.data as { pages?: EntryListResponse[] } | undefined;
    // 与 EntryList 同口径：把「已读但先别摘」的 deferred 条目插回后再找当前篇，
    // 否则列表重拉（如只看未读）移除当前已读条目后邻篇计算会直接返回 null。
    const entries = mergeDeferredRemovals(
      data?.pages?.flatMap((page) => page.entries ?? []) ?? [],
    );
    if (entries.length > best.length && entries.some((item) => item.id === entryId)) {
      best = entries;
    }
  }

  const index = best.findIndex((item) => item.id === entryId);
  if (index < 0) return null;
  return {
    previous: index > 0 ? best[index - 1] : undefined,
    next: index < best.length - 1 ? best[index + 1] : undefined,
    position: index + 1,
    total: best.length,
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

/** 订阅列表缓存变化的邻篇 hook：翻页 / 刷新 / 延迟摘除后前后篇自动保持正确。 */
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
      return () => {
        unsubscribeCache();
        unsubscribeDeferred();
      };
    },
    [queryClient],
  );
  const getSnapshot = useCallback(() => {
    const navSignature = mobileEntryNeighborsSignature(queryClient, entryId);
    if (navSignature === "") return "";
    // 把 deferred 版本并入快照：即使邻篇 id 未变，也要重算 position/total 与邻篇对象。
    return `${getDeferredRemovalsVersion()}\u0000${navSignature}`;
  }, [queryClient, entryId]);
  const snapshot = useSyncExternalStore(subscribe, getSnapshot, getSnapshot);
  return useMemo(
    () =>
      snapshot === "" ? null : findMobileEntryNeighbors(queryClient, entryId),
    [queryClient, entryId, snapshot],
  );
}