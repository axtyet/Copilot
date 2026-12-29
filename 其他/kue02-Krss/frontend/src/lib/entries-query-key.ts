import type { EntryListParams } from "@/types/api";

/** 列表组件主查询（useEntriesInfinite）统一的参数形状：不含分页 offset。 */
export type EntriesListParams = Omit<EntryListParams, "offset">;

/**
 * useEntriesInfinite 的精确 query key（默认页大小 50 与 hook 内保持一致）。
 * 列表组件注册「当前展示列表」与邻篇计算查找缓存都走这里，避免两处 key 漂移。
 */
export function entriesInfiniteQueryKey(params: EntriesListParams) {
  const pageSize = params.limit ?? 50;
  return ["entries", { ...params, limit: pageSize }] as const;
}
