import type { ComponentType } from "react";
import { contentTypeMeta } from "@/lib/content-type-meta";
import { BookmarkIcon } from "@/components/ui/icons";
import type { FavoriteKind, FavoriteSource } from "@/types/favorites";

/** 旧内置来源键（仅用于展示元信息兜底；内置来源已迁插件，前端不再用它判断内置/插件）。 */
const LEGACY_SOURCE_KEYS: ReadonlySet<FavoriteSource> = new Set([
  "bilibili",
  "zhihu",
  "x",
]);

export const FAVORITE_KIND_ORDER: FavoriteKind[] = [
  "video",
  "article",
  "picture",
  "podcast",
  "notification",
  "social",
  "other",
];

/** 内容形态图标与顶部视图切换器/移动底栏同一套；other 用书签兜底。 */
export const favoriteKindIcons: Record<
  FavoriteKind,
  ComponentType<{ className?: string }>
> = {
  video: contentTypeMeta.video.icon,
  article: contentTypeMeta.article.icon,
  picture: contentTypeMeta.picture.icon,
  podcast: contentTypeMeta.podcast.icon,
  notification: contentTypeMeta.notification.icon,
  social: contentTypeMeta.social.icon,
  other: BookmarkIcon,
};

export interface FavoriteSourceMeta {
  label: string;
  badgeClass: string;
  dotClass: string;
}

export const favoriteSourceMeta: Record<string, FavoriteSourceMeta> = {
  bilibili: {
    label: "B站",
    badgeClass:
      "bg-pink-500/12 text-pink-600 dark:bg-pink-400/15 dark:text-pink-300",
    dotClass: "bg-pink-500",
  },
  zhihu: {
    label: "知乎",
    badgeClass:
      "bg-blue-500/12 text-blue-600 dark:bg-blue-400/15 dark:text-blue-300",
    dotClass: "bg-blue-500",
  },
  x: {
    label: "X",
    badgeClass:
      "bg-neutral-900/10 text-neutral-800 dark:bg-white/12 dark:text-neutral-100",
    dotClass: "bg-neutral-800 dark:bg-neutral-200",
  },
};

const FALLBACK_SOURCE_META: FavoriteSourceMeta = {
  label: "",
  badgeClass:
    "bg-neutral-500/12 text-neutral-600 dark:bg-neutral-400/15 dark:text-neutral-300",
  dotClass: "bg-neutral-400",
};

/** 来源展示元信息：内置来源有品牌色，插件/未知来源用中性色兜底，绝不因来源是动态字符串而崩。 */
export function getFavoriteSourceMeta(source: string, fallbackLabel?: string): FavoriteSourceMeta {
  const known = favoriteSourceMeta[source];
  if (known) return known;
  return {
    ...FALLBACK_SOURCE_META,
    label: fallbackLabel?.trim() || source,
  };
}

/** 是否为插件收藏来源：优先使用后端下发的 pluginId；旧响应回退识别 `<pluginId>.<sourceId>`（至少含一个点）。 */
export function isPluginFavoriteSource(source: string, pluginId?: string): boolean {
  if (pluginId) return true;
  if (LEGACY_SOURCE_KEYS.has(source)) return false;
  const dot = source.lastIndexOf(".");
  return dot > 0 && dot < source.length - 1;
}

/** 从插件来源取 pluginId：后端下发的值最可靠（pluginId 自身允许含点号）。 */
export function pluginFavoriteSourceId(source: string, pluginId?: string): string {
  if (pluginId) return pluginId;
  if (LEGACY_SOURCE_KEYS.has(source)) return source;
  const dot = source.lastIndexOf(".");
  return dot > 0 ? source.slice(0, dot) : source;
}

/** 来源键是否非空（内置来源与 `<pluginId>.<sourceId>` 插件来源都算）。 */
export function isFavoriteSource(value: string): value is FavoriteSource {
  return typeof value === "string" && value.trim() !== "";
}

/** 收藏时间 / 发布时间：今天/昨天用相对词，其余用本地短日期。 */
export function formatFavoriteDate(value?: string | null): string {
  if (!value) return "";
  const date = new Date(value);
  if (Number.isNaN(date.getTime())) return "";
  const now = new Date();
  const startOfToday = new Date(
    now.getFullYear(),
    now.getMonth(),
    now.getDate(),
  ).getTime();
  const diffDays = Math.floor(
    (startOfToday - new Date(date.getFullYear(), date.getMonth(), date.getDate()).getTime()) /
      86400000,
  );
  if (diffDays === 0) return "今天";
  if (diffDays === 1) return "昨天";
  if (diffDays > 1 && diffDays < 7) return `${diffDays} 天前`;
  const sameYear = date.getFullYear() === now.getFullYear();
  return date.toLocaleDateString("zh-CN", {
    year: sameYear ? undefined : "numeric",
    month: "short",
    day: "numeric",
  });
}

/** 占位封面（无封面图时用的柔和渐变 + 首字） */
export function favoriteSourceGradient(source: FavoriteSource): string {
  switch (source) {
    case "bilibili":
      return "from-pink-500/30 via-rose-400/15 to-transparent";
    case "zhihu":
      return "from-blue-500/30 via-sky-400/15 to-transparent";
    case "x":
      return "from-neutral-700/25 via-neutral-500/10 to-transparent";
    default:
      return "from-neutral-500/25 via-neutral-400/10 to-transparent";
  }
}

/** 内容形态在卡片/详情里的视觉：与各内容类型视图的图标、色调对应，其他用中性色兜底。 */
export const favoriteKindGradient: Record<FavoriteKind, string> = {
  video: "from-violet-500/30 via-indigo-400/15 to-transparent",
  article: "from-sky-500/25 via-blue-400/10 to-transparent",
  picture: "from-rose-500/30 via-pink-400/15 to-transparent",
  podcast: "from-emerald-500/30 via-teal-400/15 to-transparent",
  notification: "from-amber-500/25 via-orange-400/10 to-transparent",
  social: "from-indigo-500/25 via-blue-400/10 to-transparent",
  other: "from-neutral-500/25 via-neutral-400/10 to-transparent",
};

export const favoriteKindBadgeClass: Record<FavoriteKind, string> = {
  video: "bg-violet-500/12 text-violet-600 dark:bg-violet-400/15 dark:text-violet-300",
  article: "bg-sky-500/12 text-sky-600 dark:bg-sky-400/15 dark:text-sky-300",
  picture: "bg-rose-500/12 text-rose-600 dark:bg-rose-400/15 dark:text-rose-300",
  podcast: "bg-emerald-500/12 text-emerald-600 dark:bg-emerald-400/15 dark:text-emerald-300",
  notification: "bg-amber-500/12 text-amber-600 dark:bg-amber-400/15 dark:text-amber-300",
  social: "bg-indigo-500/12 text-indigo-600 dark:bg-indigo-400/15 dark:text-indigo-300",
  other: "bg-neutral-500/12 text-neutral-600 dark:bg-neutral-400/15 dark:text-neutral-300",
};
