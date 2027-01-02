import type { ContentType, ListViewType } from "@/types/api";
import type { ScrollMarkReadTiming } from "@/components/entry-list/useScrollMarkRead";

/**
 * 按视图的「已读判定」（2026-12-24 用户需求；2026-12-25 补推荐视图）：
 * - manual      手动标记已读：不自动标，只在用户手动点「标为已读」时生效
 * - clickOnly   点开才标已读（滚动类视图的默认档）
 * - scrollPast  滚出顶部后标已读（所有视图可选）
 * - onVisible   看到即已读 / 进入视口就标已读（所有视图可选）
 * - onFinish    播完自动标已读（仅视频 / 播客，二者默认档）
 * - followEntryView 跟随所属视图（仅推荐视图）：按条目所属内容类型视图自己的已读判定解析
 */
export type ReadDecision =
  | "manual"
  | "clickOnly"
  | "scrollPast"
  | "onVisible"
  | "onFinish"
  | "followEntryView";

export const READ_DECISION_OPTIONS: Record<
  ListViewType,
  readonly ReadDecision[]
> = {
  // 推荐视图是混排流：除列表层四档（手动 / 点开 / 滚出顶部 / 看到即已读）外，
  // 独有「跟随所属视图」——每条按所属内容类型视图自己的已读判定解析；
  // 不提供「播完自动标已读」（视频 / 播客在跟随所属视图后会按各自的设置处理）。
  recommended: ["manual", "clickOnly", "scrollPast", "onVisible", "followEntryView"],
  // 全部视图同样是混排流，已读判定与推荐视图同口径（含「跟随所属视图」）。
  allview: ["manual", "clickOnly", "scrollPast", "onVisible", "followEntryView"],
  article: ["manual", "clickOnly", "scrollPast", "onVisible"],
  picture: ["manual", "clickOnly", "scrollPast", "onVisible"],
  notification: ["manual", "clickOnly", "scrollPast", "onVisible"],
  social: ["manual", "clickOnly", "scrollPast", "onVisible"],
  video: ["manual", "clickOnly", "scrollPast", "onVisible", "onFinish"],
  podcast: ["manual", "clickOnly", "scrollPast", "onVisible", "onFinish"],
};

/** 各视图默认的已读判定：滚动类（含推荐）默认「点开才标已读」，视频 / 播客默认「播完自动标已读」 */
export const DEFAULT_READ_DECISIONS: Record<ListViewType, ReadDecision> = {
  recommended: "clickOnly",
  allview: "clickOnly",
  article: "clickOnly",
  picture: "clickOnly",
  notification: "clickOnly",
  social: "clickOnly",
  video: "onFinish",
  podcast: "onFinish",
};

/** 只有这些设置字段参与已读判定解析（便于单测与同步读取） */
export interface ReadDecisionSettingsSnapshot {
  readDecisionByView?: Partial<Record<ListViewType, ReadDecision>>;
  /** 旧键（仅用于迁移读取）：按视图的滚动标已读覆盖 */
  scrollReadByView?: Partial<Record<ContentType, "inherit" | "on" | "off">>;
  /** 旧键（仅用于迁移读取）：滚动标已读时机 */
  scrollReadTimingByView?: Partial<Record<ContentType, ScrollMarkReadTiming>>;
  /** 旧键（仅用于迁移读取）：视频播完再标已读（默认 true） */
  videoMarkReadOnFinish?: boolean;
  /** 旧键（仅用于迁移读取）：播客播完再标已读（默认 true） */
  podcastMarkReadOnFinish?: boolean;
}

export function isValidReadDecision(
  view: ListViewType,
  value: unknown,
): value is ReadDecision {
  return (
    typeof value === "string" &&
    READ_DECISION_OPTIONS[view].includes(value as ReadDecision)
  );
}

/**
 * 解析某视图的已读判定：
 * 1. 新键 `readDecisionByView[view]` 显式设置优先；
 * 2. 未设置时按旧键迁移：
 *    - 视频 / 播客看旧的「播完再标已读」布尔（默认 true → onFinish，false → clickOnly）；
 *    - 滚动类视图看旧的 `scrollReadByView`（on → 按 timing 转成 scrollPast/onVisible，
 *      off / inherit / 未设置 → 新默认 clickOnly，不再跟随已移除的通用总开关）。
 */
export function resolveReadDecision(
  settings: ReadDecisionSettingsSnapshot,
  view: ListViewType,
): ReadDecision {
  const explicit = settings.readDecisionByView?.[view];
  if (isValidReadDecision(view, explicit)) return explicit;

  // 推荐 / 全部视图没有旧键（新设置）：未显式设置时走默认档
  if (view === "recommended" || view === "allview") {
    return DEFAULT_READ_DECISIONS[view];
  }

  if (view === "video") {
    return settings.videoMarkReadOnFinish === false ? "clickOnly" : "onFinish";
  }
  if (view === "podcast") {
    return settings.podcastMarkReadOnFinish === false
      ? "clickOnly"
      : "onFinish";
  }

  const legacy = settings.scrollReadByView?.[view];
  const legacyTiming: ScrollMarkReadTiming =
    settings.scrollReadTimingByView?.[view] ?? "scrollPast";
  if (legacy === "on") {
    return legacyTiming === "onVisible" ? "onVisible" : "scrollPast";
  }
  return DEFAULT_READ_DECISIONS[view];
}

/** 条目所属内容类型（视图 key）：未知 / 缺省按文章处理 */
export function resolveEntryViewType(feedType?: string | null): ContentType {
  switch (feedType) {
    case "article":
    case "picture":
    case "notification":
    case "social":
    case "video":
    case "podcast":
      return feedType;
    default:
      return "article";
  }
}

/**
 * 解析某视图下某条条目的实际已读判定：
 * - 推荐视图选了「跟随所属视图」时，按条目所属内容类型视图自己的已读判定解析；
 * - 其余情况直接按当前视图的已读判定解析。
 */
export function resolveReadDecisionForEntry(
  settings: ReadDecisionSettingsSnapshot,
  view: ListViewType,
  entryView: ContentType,
): ReadDecision {
  const decision = resolveReadDecision(settings, view);
  if (decision === "followEntryView") {
    return resolveReadDecision(settings, entryView);
  }
  return decision;
}

/** 点开条目（正文 / 详情 / 灯箱 / 时间线展开）时是否自动标已读 */
export function marksReadOnOpen(decision: ReadDecision): boolean {
  return (
    decision === "clickOnly" ||
    decision === "scrollPast" ||
    decision === "onVisible"
  );
}

/** 该判定是否依赖滚动自动标已读 */
export function isScrollReadDecision(decision: ReadDecision): boolean {
  return decision === "scrollPast" || decision === "onVisible";
}

/** 滚动判定时机（仅 scrollPast / onVisible 有意义） */
export function readDecisionTiming(
  decision: ReadDecision,
): ScrollMarkReadTiming {
  return decision === "onVisible" ? "onVisible" : "scrollPast";
}
