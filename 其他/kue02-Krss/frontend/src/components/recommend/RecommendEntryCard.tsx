import { memo } from "react";
import type { Entry, Feed } from "@/types/api";
import type { TimelineTimeBasis } from "@/lib/timeline-model";
import { EntryListItem } from "@/components/entry-list/EntryListItem";
import { VideoCard } from "@/components/video/VideoCard";
import { PodcastEpisodeRow } from "@/components/podcast/PodcastEpisodeRow";
import { RecommendedPictureCard } from "./RecommendedPictureCard";
import { RecommendedNotificationCard } from "./RecommendedNotificationCard";
import type { LightboxGalleryItem } from "@/stores/lightbox-store";

interface RecommendEntryCardProps {
  entry: Entry;
  feed?: Feed;
  isSelected: boolean;
  onSelectEntry: (entryId: string) => void;
  onSelectFeedFromEntry?: (feedId: string) => void;
  onMarkAboveEntry?: (entryId: string) => void;
  onLongPress?: (entry: Entry, point: { x: number; y: number }) => void;
  isMobile?: boolean;
  /** 以下设置都继承自条目所属订阅类型对应的原视图（推荐视图不新增开关）。 */
  articleExpandLong?: boolean;
  socialExpandLong?: boolean;
  /** 通知视图时间基准：推荐流里的通知卡片跟随通知视图的原生样式。 */
  notificationTimeBasis?: TimelineTimeBasis;
  pictureMultiStack?: boolean;
  /** 推荐流已加载的图片条目画廊（与图片视图同一个灯箱，支持跨条目左右切图）。 */
  pictureGallery?: LightboxGalleryItem[];
  videoLayout?: "grid" | "list";
  /** 预览开关：播客 / 视频把头像 + 订阅栏 + 一句话摘要移到图片右侧 */
  mediaInlineHeader?: boolean;
  autoTranslate?: boolean;
  targetLanguage?: string;
  fetchReadable?: boolean;
  feedUnreadCount?: number;
  podcastProgress?: { position: number; duration: number; completed?: boolean };
  onPodcastPlay?: (entry: Entry, feed?: Feed) => void;
  /** 是否显示「感兴趣 / 不感兴趣」反馈按钮；默认显示（推荐流可整体关闭） */
  showFeedback?: boolean;
  /** 当前混排视图（recommended | allview），供通知/图片卡片解析各自的已读判定。 */
  mixedView?: "recommended" | "allview";
}

/** 按条目所属订阅的内容类型，选用该类型在各自视图里的原生条目样式。 */
export function recommendEntryKind(feed?: Feed): Feed["type"] {
  return feed?.type ?? "article";
}

/**
 * 推荐视图 · 单条混排卡片。
 *
 * 第二栏以社媒单列形态为底稿，每条按所属订阅类型渲染原生卡片：
 * - 社交 / 文章 → EntryListItem（社媒推荐态 / 文章卡，均为头像左列 + 统一顶行：订阅名 → 视图标签 → 理由 → 反馈 → 时间贴右）
 * - 图片 → 照片叠卡（原图比例、限宽限高居中、多图叠层与张数角标、点图开灯箱）
 * - 视频 → VideoCard（布局继承视频视图的网格 / 列表设置）
 * - 通知 → 复用通知视图原生卡片的 embedded 模式（原地展开完整 reader，不打开推荐详情栏）
 * - 播客 → PodcastEpisodeRow（封面 + 标题 + 播放 / 加入队列）
 */
export const RecommendEntryCard = memo(function RecommendEntryCard({
  entry,
  feed,
  isSelected,
  onSelectEntry,
  onSelectFeedFromEntry,
  onMarkAboveEntry,
  onLongPress,
  isMobile = false,
  articleExpandLong = false,
  socialExpandLong = false,
  notificationTimeBasis = "published",
  pictureMultiStack = true,
  pictureGallery,
  videoLayout = "grid",
  mediaInlineHeader = false,
  autoTranslate = false,
  targetLanguage = "zh-CN",
  fetchReadable = false,
  feedUnreadCount,
  podcastProgress,
  onPodcastPlay,
  showFeedback = true,
  mixedView = "recommended",
}: RecommendEntryCardProps) {
  const kind = recommendEntryKind(feed);

  switch (kind) {
    case "social":
      return (
        <EntryListItem
          data-entry-id={entry.id}
          entry={entry}
          feed={feed}
          isSelected={isSelected}
          onClick={onSelectEntry}
          onMarkAboveEntry={onMarkAboveEntry}
          autoTranslate={autoTranslate}
          targetLanguage={targetLanguage}
          social
          avatarAside
          showContentTypeBadge
          fetchReadable={fetchReadable}
          autoExpandLong={socialExpandLong}
          isMobile={isMobile}
          onLongPress={onLongPress}
          onSelectFeedFromEntry={onSelectFeedFromEntry}
          feedUnreadCount={feedUnreadCount}
          showFeedback={showFeedback}
        />
      );
    case "picture":
      return (
        <RecommendedPictureCard
          entry={entry}
          feed={feed}
          feedUnreadCount={feedUnreadCount}
          isSelected={isSelected}
          multiStack={pictureMultiStack}
          pictureGallery={pictureGallery}
          onSelect={onSelectEntry}
          onSelectFeedFromEntry={onSelectFeedFromEntry}
          isMobile={isMobile}
          onMarkAboveEntry={onMarkAboveEntry}
          onLongPress={onLongPress}
          showFeedback={showFeedback}
          view={mixedView}
        />
      );
    case "video":
      return (
        <VideoCard
          entry={entry}
          feed={feed}
          feedUnreadCount={feedUnreadCount}
          onOpen={onSelectEntry}
          onSelectFeedFromEntry={onSelectFeedFromEntry}
          isMobile={isMobile}
          onMarkAboveEntry={onMarkAboveEntry}
          onLongPress={onLongPress}
          targetLanguage={targetLanguage}
          layout={videoLayout}
          showContentTypeBadge
          avatarAside
          mediaInlineHeader={mediaInlineHeader}
          showFeedback={showFeedback}
        />
      );
    case "notification":
      return (
        <RecommendedNotificationCard
          entry={entry}
          feed={feed}
          autoTranslate={autoTranslate}
          targetLanguage={targetLanguage}
          feedUnreadCount={feedUnreadCount}
          timeBasis={notificationTimeBasis}
          onSelectFeedFromEntry={onSelectFeedFromEntry}
          isMobile={isMobile}
          onMarkAboveEntry={onMarkAboveEntry}
          onLongPress={onLongPress}
          showFeedback={showFeedback}
          view={mixedView}
        />
      );
    case "podcast":
      return (
        <PodcastEpisodeRow
          entry={entry}
          feed={feed}
          feedUnreadCount={feedUnreadCount}
          progress={podcastProgress}
          onOpen={onSelectEntry}
          onPlay={onPodcastPlay}
          onSelectFeedFromEntry={onSelectFeedFromEntry}
          isMobile={isMobile}
          onMarkAboveEntry={onMarkAboveEntry}
          onLongPress={onLongPress}
          avatarAside
          mediaInlineHeader={mediaInlineHeader}
          showContentTypeBadge
          showFeedback={showFeedback}
        />
      );
    case "article":
    default:
      return (
        <EntryListItem
          data-entry-id={entry.id}
          entry={entry}
          feed={feed}
          isSelected={isSelected}
          onClick={onSelectEntry}
          onMarkAboveEntry={onMarkAboveEntry}
          autoTranslate={autoTranslate}
          targetLanguage={targetLanguage}
          social={false}
          showContentTypeBadge
          fetchReadable={fetchReadable}
          autoExpandLong={articleExpandLong}
          avatarAside
          isMobile={isMobile}
          onLongPress={onLongPress}
          onSelectFeedFromEntry={onSelectFeedFromEntry}
          feedUnreadCount={feedUnreadCount}
          showFeedback={showFeedback}
        />
      );
  }
});
