import type { ContentType } from "@/types/api";
import type { ScrollMarkReadTiming } from "@/components/entry-list/useScrollMarkRead";

/**
 * 按视图的「已读判定」（2026-12-24 用户需求）：
 * - manual      手动标记已读：不自动标，只在用户手动点「标为已读」时生效
 * - clickOnly   点开才标已读（滚动类视图的默认档）
 * - scrollPast  滚出顶部后标已读（所有视图可选）
 * - onVisible   看到即已读 / 进入视口就标已读（所有视图可选）
 * - onFinish    播完自动标已读（仅视频 / 播客，二者默认档）
 */
export type ReadDecision =
  | "manual"
  | "clickOnly"
  | "scrollPast"
  | "onVisible"
  | "onFinish";

export const READ_DECISION_OPTIONS: Record<
  ContentType,
  readonly ReadDecision[]
> = {
  article: ["manual", "clickOnly", "scrollPast", "onVisible"],
  picture: ["manual", "clickOnly", "scrollPast", "onVisible"],
  notification: ["manual", "clickOnly", "scrollPast", "onVisible"],
  social: ["manual", "clickOnly", "scrollPast", "onVisible"],
  video: ["manual", "clickOnly", "scrollPast", "onVisible", "onFinish"],
  podcast: ["manual", "clickOnly", "scrollPast", "onVisible", "onFinish"],
};

/** 各视图默认的已读判定：滚动类默认「点开才标已读」，视频 / 播客默认「播完自动标已读」 */
export const DEFAULT_READ_DECISIONS: Record<ContentType, ReadDecision> = {
  article: "clickOnly",
  picture: "clickOnly",
  notification: "clickOnly",
  social: "clickOnly",
  video: "onFinish",
  podcast: "onFinish",
};

/** 只有这些设置字段参与已读判定解析（便于单测与同步读取） */
export interface ReadDecisionSettingsSnapshot {
  readDecisionByView?: Partial<Record<ContentType, ReadDecision>>;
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
  view: ContentType,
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
  view: ContentType,
): ReadDecision {
  const explicit = settings.readDecisionByView?.[view];
  if (isValidReadDecision(view, explicit)) return explicit;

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