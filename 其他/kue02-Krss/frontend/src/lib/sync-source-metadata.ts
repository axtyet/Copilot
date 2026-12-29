import type { QueryClient } from "@tanstack/react-query";
import { triggerSyncSourceFeedsSync } from "@/plugins/api";
import type { Feed } from "@/types/api";

/**
 * 同步源托管订阅的轻量元数据同步：打开编辑弹层前预检、页面回前台补刷。
 *
 * 整轮同步（`/api/sync-source/sync`）会把条目 / 已读 / 星标全量跑一遍，重且阻塞；
 * 这里只触发后端的轻量元数据同步（规则 / 额外字段等托管订阅附属信息），后端短超时内
 * 立即返回。前端只负责：单飞去重、预检限时等待、事件节流、失败静默刷新缓存。
 */

/** 打开托管订阅编辑弹层前的预检最长等待：到期直接打开，不 abort 在途请求。 */
export const SYNC_SOURCE_PREFLIGHT_WAIT_MS = 1_500;

/** focus / visibility 事件触发轻量同步的节流窗口：距上次触发或上次 feeds 刷新不足 30s 跳过。 */
export const SYNC_SOURCE_METADATA_THROTTLE_MS = 30_000;

/** 单飞：同一时刻只发一次轻量同步请求；并发调用复用同一个 promise。 */
let inFlight: Promise<void> | null = null;

async function runSyncAndRefreshFeeds(
  queryClient: QueryClient,
): Promise<void> {
  try {
    await triggerSyncSourceFeedsSync();
  } catch {
    // 静默：网络失败 / 超时 / 后端 5xx 都不阻塞入口，旧缓存继续用，下一次事件再试
  }
  try {
    // 无论后端 synced 真假（busy / cooldown / unsupported / in_progress），settled 后都
    // invalidate feeds 查询：晚到的回包也要把最新元数据反映到弹层 / 列表缓存里。
    await queryClient.invalidateQueries({ queryKey: ["feeds"] });
  } catch {
    // 刷新缓存失败同样静默：界面用旧数据照常工作
  }
}

/**
 * 触发一次轻量元数据同步并刷新 feeds 缓存；同一时刻复用单飞 promise。
 * 请求失败 / 被后端跳过都算 settled，不向外抛错。
 */
export function triggerSyncSourceFeedsMetadata(
  queryClient: QueryClient,
): Promise<void> {
  if (inFlight) return inFlight;
  inFlight = runSyncAndRefreshFeeds(queryClient).finally(() => {
    inFlight = null;
  });
  return inFlight;
}

/**
 * 打开编辑弹层前的预检：
 * - 普通本地 RSS / MCP：不发任何请求，立即返回；
 * - 插件托管订阅：先跑一轮轻量元数据同步，最多等 `SYNC_SOURCE_PREFLIGHT_WAIT_MS`；
 *   超时不 abort 请求 —— 在途请求晚到 settled 后仍会 invalidate feeds 更新缓存。
 *   预检整体超时 / HTTP 失败都静默继续打开弹层，不 toast、不阻塞。
 */
export function preflightEditFeed(
  feed: Feed,
  queryClient: QueryClient,
): Promise<void> {
  if (feed.sourceType !== "plugin") return Promise.resolve();
  const pipeline = triggerSyncSourceFeedsMetadata(queryClient);
  return new Promise<void>((resolve) => {
    let settled = false;
    const timer = window.setTimeout(() => {
      if (settled) return;
      settled = true;
      resolve();
    }, SYNC_SOURCE_PREFLIGHT_WAIT_MS);
    void pipeline.then(() => {
      if (settled) return;
      settled = true;
      window.clearTimeout(timer);
      resolve();
    });
  });
}

/**
 * focus / visibility 事件的节流判断（纯函数，便于单测）：
 * - 页面不可见（hidden）不触发；
 * - 距上次触发调用不足节流窗口跳过；
 * - 距 feeds 数据上次刷新（`dataUpdatedAt`）不足节流窗口跳过。
 */
export function shouldTriggerOnWindowEvent(
  queryClient: QueryClient,
  lastTriggerAt: number,
  now: number = Date.now(),
): boolean {
  if (
    typeof document !== "undefined" &&
    document.visibilityState !== "visible"
  ) {
    return false;
  }
  if (now - lastTriggerAt < SYNC_SOURCE_METADATA_THROTTLE_MS) return false;
  const state = queryClient.getQueryState(["feeds"]);
  const refreshedAt =
    typeof state?.dataUpdatedAt === "number" ? state.dataUpdatedAt : 0;
  if (refreshedAt > 0 && now - refreshedAt < SYNC_SOURCE_METADATA_THROTTLE_MS) {
    return false;
  }
  return true;
}
