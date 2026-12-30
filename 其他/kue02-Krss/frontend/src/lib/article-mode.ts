import type { Feed, FeedArticleMode } from "@/types/api";

type FeedModeFields = Pick<Feed, "articleMode" | "readerMode">;

/**
 * 订阅级正文打开方式（不含全局兜底）：
 * - 新字段 articleMode 优先：reader / rss / site
 * - 旧字段 readerMode 兼容：true=reader，false=rss
 * - 都未设置返回 null（跟随全局）
 */
export function getFeedArticleMode(
  feed: FeedModeFields | null | undefined,
): FeedArticleMode | null {
  if (
    feed?.articleMode === "reader" ||
    feed?.articleMode === "rss" ||
    feed?.articleMode === "site"
  ) {
    return feed.articleMode;
  }
  if (feed?.readerMode === true) return "reader";
  if (feed?.readerMode === false) return "rss";
  return null;
}

/** 最终生效的正文打开方式：订阅级覆盖 > 全局 autoReadability（默认显示RSS原文） */
export function resolveFeedArticleMode(
  feed: FeedModeFields | null | undefined,
  globalAutoReadability: boolean | null | undefined,
): FeedArticleMode {
  return getFeedArticleMode(feed) ?? (globalAutoReadability ? "reader" : "rss");
}
