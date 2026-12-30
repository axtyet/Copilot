import { formatRelativeTime } from "@/lib/date-utils";

type TranslateFn = (key: string, options?: Record<string, unknown>) => string;

/** 时间：优先 RFC3339 走相对时间格式化；缺省回落平台原文；两者皆空返回 undefined。 */
export function formatCommentTime(
  item: { createdAt?: string; createdAtText?: string },
  t: TranslateFn,
): string | undefined {
  if (item.createdAt) {
    const date = new Date(item.createdAt);
    if (!Number.isNaN(date.getTime())) return formatRelativeTime(item.createdAt, t);
  }
  const fallback = item.createdAtText?.trim();
  return fallback || undefined;
}

/** 赞数：likeText 优先；否则 likeCount > 0 千分位格式化；都没有返回 undefined。 */
export function formatCommentLike(
  item: {
    likeCount?: number;
    likeText?: string;
  },
  locale = "zh-CN",
): string | undefined {
  if (item.likeText?.trim()) return item.likeText.trim();
  if (typeof item.likeCount === "number" && item.likeCount > 0) {
    return new Intl.NumberFormat(locale).format(item.likeCount);
  }
  return undefined;
}
