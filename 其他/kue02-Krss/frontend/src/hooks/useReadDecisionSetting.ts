import { useCallback, useMemo } from "react";
import type { ContentType, ListViewType } from "@/types/api";
import {
  getUISettings,
  setUISetting,
  useUISettingKey,
} from "@/hooks/useUISettings";
import {
  DEFAULT_READ_DECISIONS,
  isScrollReadDecision,
  marksReadOnOpen,
  readDecisionTiming,
  resolveReadDecision,
  resolveReadDecisionForEntry,
  type ReadDecision,
  type ReadDecisionSettingsSnapshot,
} from "@/lib/read-decision";

/**
 * 按视图「已读判定」的唯一解析入口（2026-12-24）。
 *
 * - 通用「滚动时自动标为已读」与「跟随通用」已移除；每个视图在 外观 → 按视图设置
 *   里单独选择：手动标记已读 / 点开才标已读 / 滚出顶部 / 看到即已读，视频与播客
 *   额外提供「播完自动标已读」，推荐视图独有「跟随所属视图」（按条目所属
 *   内容类型视图自己的已读判定解析）。
 * - 新数据写在 `readDecisionByView[view]`；没写过的按旧键迁移，升级前表现不变。
 * - 滚动类视图默认「点开才标已读」，视频与播客默认「播完自动标已读」。
 */
export function useReadDecisionSetting() {
  const readDecisionByView = useUISettingKey("readDecisionByView");
  const scrollReadByView = useUISettingKey("scrollReadByView");
  const scrollReadTimingByView = useUISettingKey("scrollReadTimingByView");
  const videoMarkReadOnFinish = useUISettingKey("videoMarkReadOnFinish");
  const podcastMarkReadOnFinish = useUISettingKey("podcastMarkReadOnFinish");
  const snapshot = useMemo<ReadDecisionSettingsSnapshot>(
    () => ({
      readDecisionByView,
      scrollReadByView,
      scrollReadTimingByView,
      videoMarkReadOnFinish,
      podcastMarkReadOnFinish,
    }),
    [
      readDecisionByView,
      scrollReadByView,
      scrollReadTimingByView,
      videoMarkReadOnFinish,
      podcastMarkReadOnFinish,
    ],
  );

  const getDecision = useCallback(
    (view: ListViewType): ReadDecision => resolveReadDecision(snapshot, view),
    [snapshot],
  );

  /**
   * 解析某视图下某条条目的实际已读判定：推荐视图选「跟随所属视图」时，
   * 按条目所属内容类型视图自己的设置解析；其余情况同 getDecision(view)。
   */
  const getDecisionForEntry = useCallback(
    (view: ListViewType, entryView: ContentType): ReadDecision =>
      resolveReadDecisionForEntry(snapshot, view, entryView),
    [snapshot],
  );

  /** 该视图下某条条目是否开启滚动自动标已读（按条目解析后） */
  const resolveForEntry = useCallback(
    (view: ListViewType, entryView: ContentType): boolean =>
      isScrollReadDecision(getDecisionForEntry(view, entryView)),
    [getDecisionForEntry],
  );

  /** 该视图下某条条目的滚动判定时机；不参与滚动自动标已读时返回 null */
  const scrollTimingForEntry = useCallback(
    (
      view: ListViewType,
      entryView: ContentType,
    ): ReturnType<typeof readDecisionTiming> | null => {
      const decision = getDecisionForEntry(view, entryView);
      return isScrollReadDecision(decision)
        ? readDecisionTiming(decision)
        : null;
    },
    [getDecisionForEntry],
  );

  /** 该视图下某条条目点开时是否自动标已读（按条目解析后） */
  const marksReadOnOpenForEntry = useCallback(
    (view: ListViewType, entryView: ContentType): boolean =>
      marksReadOnOpen(getDecisionForEntry(view, entryView)),
    [getDecisionForEntry],
  );

  /** 写一个视图的已读判定（只记显式改过的视图） */
  const setDecision = useCallback((view: ListViewType, decision: ReadDecision) => {
    const current = getUISettings().readDecisionByView ?? {};
    setUISetting("readDecisionByView", { ...current, [view]: decision });
  }, []);

  /** 该视图是否开启滚动自动标已读（scrollPast / onVisible；推荐视图同样按自己的设置） */
  const resolveFor = useCallback(
    (contentType: ListViewType): boolean =>
      isScrollReadDecision(getDecision(contentType)),
    [getDecision],
  );

  /** 滚动判定时机（仅 resolveFor 为 true 时有意义） */
  const timingFor = useCallback(
    (view: ListViewType) => readDecisionTiming(getDecision(view)),
    [getDecision],
  );

  /**
   * 打开条目（正文 / 详情 / 灯箱 / 时间线展开）时是否自动标已读。
   * 推荐视图按自己的已读判定（推荐详情 / 通知内嵌 / 灯箱通过 readDecisionView 透传）；
   * 未知视图（未传 contentType）按默认「点开才标已读」处理。
   */
  const marksReadOnOpenFor = useCallback(
    (contentType?: ListViewType): boolean => {
      const view: ListViewType =
        contentType && contentType in DEFAULT_READ_DECISIONS
          ? contentType
          : "article";
      return marksReadOnOpen(getDecision(view));
    },
    [getDecision],
  );

  return {
    getDecision,
    getDecisionForEntry,
    setDecision,
    resolveFor,
    resolveForEntry,
    timingFor,
    scrollTimingForEntry,
    marksReadOnOpenFor,
    marksReadOnOpenForEntry,
  };
}