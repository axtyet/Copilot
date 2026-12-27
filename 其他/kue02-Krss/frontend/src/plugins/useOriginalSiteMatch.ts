import { useQuery } from "@tanstack/react-query";
import {
  fetchOriginalSiteMatch,
  type OriginalSiteMatch,
} from "./api";

/**
 * 查询条目原文是否由已启用插件的 `OriginalSiteRenderer` 接管（查看原文入口发现用）。
 *
 * 口径：
 * - 命中 → iframe 走同源 `/api/entries/:id/original-site`；
 * - 未命中 / 接口失败 → 回退直接嵌原 URL，阅读不被这个查询阻塞；
 * - 查询在条目详情加载时即发起（不是等点开「查看原文」才请求），配合 staleTime 让
 *   用户点开原文时缓存基本已热；尚未回包时由调用方按 `pending` 先挂加载占位，
 *   不抢挂原 URL 的 iframe（避免先加载原站、回包后再切同源代理的二次加载）。
 */
export function useOriginalSiteMatch(url?: string | null) {
  return useQuery({
    queryKey: ["original-site-match", url ?? ""],
    queryFn: () => fetchOriginalSiteMatch(url as string),
    enabled: Boolean(url),
    staleTime: 5 * 60 * 1000,
    // 匹配查询失败不阻塞阅读：错误视同未命中，回落直接嵌原 URL。
    retry: false,
  });
}

/** 由匹配查询结果解析出的「原文 iframe 挂载口径」（EntryContent / VideoDetail / PodcastDetail 共用）。 */
export interface OriginalSiteFrame {
  /** 同源代理地址；未命中 / 失败 / 无 URL 时为 undefined（回退原 URL）。 */
  frameSrc?: string | null;
  /** 匹配查询尚未 settle：先显示加载占位，不要挂载指向原 URL 的 iframe。 */
  pending: boolean;
}

/**
 * 解析原文 iframe 挂载口径：
 * - 无 URL：不挂起；
 * - 查询 pending：`pending = true`，iframe 不抢挂原 URL；
 * - 命中：`frameSrc` 走同源 `/api/entries/:id/original-site`；
 * - 未命中 / 失败：`frameSrc` 留空，回退原 URL。
 */
export function resolveOriginalSiteFrame(
  entryId: string | null | undefined,
  url: string | null | undefined,
  match: OriginalSiteMatch | undefined,
  pending: boolean,
): OriginalSiteFrame {
  if (!url) return { pending: false };
  if (pending) return { pending: true };
  if (match?.matched && entryId) {
    return {
      frameSrc: `/api/entries/${entryId}/original-site`,
      pending: false,
    };
  }
  return { pending: false };
}
