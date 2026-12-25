import { useFeeds } from "@/hooks/useFeeds";
import { useUISettingKey } from "@/hooks/useUISettings";

/**
 * 单个订阅（feed）此刻是否应被「R18 保护」模糊。
 *
 * 判定 = 全局开关 `r18Protection` 开着 **且** 该订阅 `isR18 === true`。
 *
 * 数据来源与列表同一条 react-query 查询 `useFeeds()`（queryKey `["feeds"]`），
 * 不另发网络请求，跟着缓存一起更新。
 *
 * 加载未完成（feeds 还没到）时**放行**（返回 false）：否则首屏会给普通卡片
 * 闪一下模糊再恢复，观感很差。等 feeds 到位、且确实是 R18 订阅，才模糊。
 */
export function useIsR18(feedId?: string | null): boolean {
  const r18Protection = useUISettingKey("r18Protection");
  const { data: feeds } = useFeeds();

  if (!r18Protection || !feedId) return false;
  // 订阅表还没加载好：先不模糊，避免闪现
  if (!feeds) return false;

  const feed = feeds.find((item) => item.id === feedId);
  return feed?.isR18 === true;
}
