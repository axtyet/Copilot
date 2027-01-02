import type { ContentType } from "@/types/api";
import type { AppearanceViewType } from "@/types/settings";

/** 新装/没保存过外观配置时的分类视图顺序（推荐、全部、收藏与内容类型平级，默认收藏在最末、全部紧邻其上）。 */
export const DEFAULT_APPEARANCE_VIEW_TYPES: AppearanceViewType[] = [
  "recommended",
  "article",
  "social",
  "picture",
  "video",
  "podcast",
  "notification",
  "allview",
  "favorites",
];

const CONTENT_TYPES: ContentType[] = [
  "article",
  "picture",
  "notification",
  "social",
  "video",
  "podcast",
];

export function isContentType(value: string): value is ContentType {
  return (CONTENT_TYPES as string[]).includes(value);
}

export function isAppearanceViewType(value: string): value is AppearanceViewType {
  return (
    value === "favorites" ||
    value === "recommended" ||
    value === "allview" ||
    isContentType(value)
  );
}

/** 过滤非法值、去重；空结果回退默认顺序（与后端 defaultAppearanceContentTypes 对应）。 */
export function normalizeAppearanceViewTypes(
  values?: readonly string[] | null,
): AppearanceViewType[] {
  if (!values || values.length === 0) return [...DEFAULT_APPEARANCE_VIEW_TYPES];
  const seen = new Set<string>();
  const out: AppearanceViewType[] = [];
  for (const item of values) {
    if (!isAppearanceViewType(item) || seen.has(item)) continue;
    seen.add(item);
    out.push(item);
  }
  return out.length > 0 ? out : [...DEFAULT_APPEARANCE_VIEW_TYPES];
}

/** 拆出内容类型时排除收藏、推荐与全部（三者是混排/聚合视图，不是订阅类型）。 */
export function contentTypesFromViewTypes(
  viewTypes: readonly AppearanceViewType[],
): ContentType[] {
  return viewTypes.filter(
    (item): item is ContentType =>
      item !== "favorites" && item !== "recommended" && item !== "allview",
  );
}
