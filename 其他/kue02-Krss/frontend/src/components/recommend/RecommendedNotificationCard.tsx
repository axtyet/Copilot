import { memo, useCallback, useMemo, useState } from "react";
import { NotificationCards } from "@/components/entry-list/NotificationCards";
import type { TimelineTimeBasis } from "@/lib/timeline-model";
import type { Entry, Feed, ListViewType } from "@/types/api";
import { useReadDecisionSetting } from "@/hooks/useReadDecisionSetting";

interface RecommendedNotificationCardProps {
  entry: Entry;
  feed?: Feed;
  /** 继承通知视图的自动翻译配置，译文优先展示，与通知卡片一致。 */
  autoTranslate?: boolean;
  targetLanguage?: string;
  /** 继承通知视图的未读计数（显示在 UnreadIndicator 上）。 */
  feedUnreadCount?: number;
  /** 继承通知视图的时间基准（发布时间 / 抓取时间）。 */
  timeBasis?: TimelineTimeBasis;
  onSelectFeedFromEntry?: (feedId: string) => void;
  isMobile?: boolean;
  onMarkAboveEntry?: (entryId: string) => void;
  onLongPress?: (entry: Entry, point: { x: number; y: number }) => void;
}

/**
 * 推荐流里的通知条目：薄封装，直接复用通知视图原生 `NotificationCards` 的 embedded 模式 ——
 * 来源行 / 标题 / 一句话摘要 / 展开箭头 / 内嵌完整正文 reader / 已读 / 右键菜单 / 来源跳转
 * 全部走同一套实现。
 *
 * 展开态由本组件本地 `selectedEntryId` 承担：原地展开，不回传 App 的 `selectEntry`，
 * 也不打开推荐详情栏（`recommended-detail-pane`）。
 */
export const RecommendedNotificationCard = memo(
  function RecommendedNotificationCard({
    entry,
    feed,
    autoTranslate = false,
    targetLanguage = "zh-CN",
    feedUnreadCount,
    timeBasis = "published",
    onSelectFeedFromEntry,
    isMobile = false,
    onMarkAboveEntry,
    onLongPress,
  }: RecommendedNotificationCardProps) {
    const [selectedEntryId, setSelectedEntryId] = useState<string | null>(null);
    const { getDecision } = useReadDecisionSetting();
    // 推荐视图选「跟随所属视图」→ 内嵌通知按通知视图自己的已读判定解析；
    // 其它档位仍按推荐视图自己的已读判定解析。
    const readDecisionView: ListViewType =
      getDecision("recommended") === "followEntryView"
        ? "notification"
        : "recommended";

    /** 本地选中态：再点同一条收起；不在推荐流里回传 App 选择。 */
    const handleSelect = useCallback((entryId: string) => {
      setSelectedEntryId((current) => (current === entryId ? null : entryId));
    }, []);

    const handleCloseEntry = useCallback(() => setSelectedEntryId(null), []);

    const feeds = useMemo(
      () => (feed ? new Map<string, Feed>([[feed.id, feed]]) : new Map()),
      [feed],
    );

    const unreadCounts = useMemo(
      () =>
        feedUnreadCount != null ? { [entry.feedId]: feedUnreadCount } : undefined,
      [entry.feedId, feedUnreadCount],
    );

    const entries = useMemo(() => [entry], [entry]);

    return (
      <NotificationCards
        entries={entries}
        feeds={feeds}
        unreadCounts={unreadCounts}
        selectedEntryId={selectedEntryId}
        onSelectEntry={handleSelect}
        onMarkAboveEntry={onMarkAboveEntry}
        onCloseEntry={handleCloseEntry}
        // 内嵌单条不分桶，展示时间在 NotificationCards 的 embedded 分支按精确时间计算；
        // 这里给 minute 粒度只为避免把条目归到整点桶。
        granularity="minute"
        timeBasis={timeBasis}
        autoTranslate={autoTranslate}
        targetLanguage={targetLanguage}
        onSelectFeedFromEntry={onSelectFeedFromEntry}
        embedded
        avatarAside
        showContentTypeBadge
        showReasonChips
        readDecisionView={readDecisionView}
        isMobile={isMobile}
        onLongPress={onLongPress}
      />
    );
  },
);
