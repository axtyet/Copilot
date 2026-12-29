import { useQuery } from "@tanstack/react-query";
import { getFeedStats } from "@/api";

/**
 * 单个订阅的条目统计（编辑订阅弹窗顶部统计条）。
 * query key ["feed-stats", feedId]；仅弹窗打开时请求（enabled 由调用方控制）。
 * 保存/改地址/刷新后由对应流程失效；失败静默（调用方用 data 缺失降级到 —）。
 */
export function useFeedStats(feedId: string | undefined, enabled = true) {
  return useQuery({
    queryKey: ["feed-stats", feedId],
    queryFn: () => getFeedStats(feedId!),
    enabled: Boolean(feedId) && enabled,
    staleTime: 30_000,
    retry: false,
  });
}
