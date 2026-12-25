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
  type ReadDecision,
  type ReadDecisionSettingsSnapshot,
} from "@/lib/read-decision";

/**
 * 按视图「已读判定」的唯一解析入口（2026-12-24）。
 *
 * - 通用「滚动时自动标为已读」与「跟随通用」已移除；每个视图在 外观 → 按视图设置
 *   里单独选择：手动标记已读 / 点开才标已读 / 滚出顶部 / 看到即已读，视频与播客
 *   额外提供「播完自动标已读」。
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
    (view: ContentType): ReadDecision => resolveReadDecision(snapshot, view),
    [snapshot],
  );

  /** 写一个视图的已读判定（只记显式改过的视图） */
  const setDecision = useCallback((view: ContentType, decision: ReadDecision) => {
    const current = getUISettings().readDecisionByView ?? {};
    setUISetting("readDecisionByView", { ...current, [view]: decision });
  }, []);

  /** 该视图是否开启滚动自动标已读（scrollPast / onVisible） */
  const resolveFor = useCallback(
    (contentType: ListViewType): boolean => {
      if (contentType === "recommended") return false;
      return isScrollReadDecision(getDecision(contentType));
    },
    [getDecision],
  );

  /** 滚动判定时机（仅 resolveFor 为 true 时有意义） */
  const timingFor = useCallback(
    (view: ContentType) => readDecisionTiming(getDecision(view)),
    [getDecision],
  );

  /**
   * 打开条目（正文 / 详情 / 灯箱 / 时间线展开）时是否自动标已读。
   * 未知视图（未传 contentType）按默认「点开才标已读」处理。
   */
  const marksReadOnOpenFor = useCallback(
    (contentType?: ListViewType): boolean => {
      const view: ContentType =
        contentType && contentType !== "recommended" && contentType in DEFAULT_READ_DECISIONS
          ? (contentType as ContentType)
          : "article";
      return marksReadOnOpen(getDecision(view));
    },
    [getDecision],
  );

  return {
    getDecision,
    setDecision,
    resolveFor,
    timingFor,
    marksReadOnOpenFor,
  };
}