import { forwardRef, memo, type ReactNode } from "react";
import { Ripple } from "m3-ripple";
import { cn } from "@/lib/utils";
import { FeedIconBadges } from "@/components/feed/FeedIconBadges";
import { useEntrySourceJump } from "@/components/entry-list/entry-source-jump";
import {
  UnreadIndicator,
  unreadRowClass,
} from "@/components/entry-list/unread-indicator";
import { useUISettingKey } from "@/hooks/useUISettings";
import { EntryBriefLine } from "@/components/entry-list/EntryBriefLine";
import type { Entry, Feed } from "@/types/api";
import { RecommendSourceRow } from "./RecommendSourceRow";
import { EntryCardBlur } from "@/components/entry-card/EntryCardBlur";

/**
 * 推荐视图混排流里「视频 / 播客 / 通知 / 图片」四类卡片共用的头像左列外壳。
 *
 * 与推荐流里已经改好的文章卡（`EntryListItem` 的 `avatarAside`）同构：
 *   - 左列 `[data-entry-avatar-col]`：20px 订阅图标 + 未读标记（`UnreadIndicator`，角标 / 圆点 / 变淡跟随设置）；
 *   - 右列 `[data-entry-content-col]`：统一顶行 `RecommendSourceRow`（`[data-entry-source-row]`）=
 *     订阅名 → 星标 / 静音 → 视图标签 → 理由 chips（左侧组）+ 感兴趣 / 不感兴趣 → 时间（右侧组，贴右）；
 *     顶行下方紧跟条目「一句话摘要」（`EntryBriefLine`，就绪才渲染；所有六类推荐卡统一放在标题上面），
 *     再往下才是 `children`（标题 / 封面等）；
 *     头像正下方不留任何内容，内容区不再重复标签 / 理由 / 反馈；
 *   - 外壳类与文章卡一致：移动端纸面行（整宽 + 底部分隔线），桌面圆角卡片（透明悬浮样式）；
 *   - 选中 / 悬停 / 已读变淡（`unreadRowClass`）沿用文章卡同一套。
 *
 * 只服务推荐视图；原生视频 / 播客 / 通知 / 图片视图的卡片不经过这个外壳。
 */
const RECOMMEND_AVATAR_ICON_SIZE = 20;

type RecommendAvatarTimeAttr = "data-entry-time" | "data-timeline-time";

/** 根节点可透传的属性：各卡片保留自己原有的测试 id / data-* / 事件，不另造一套。 */
interface RecommendAvatarCardRootProps
  extends Omit<React.HTMLAttributes<HTMLDivElement>, "className" | "children"> {
  className?: string;
  "data-testid"?: string;
  "data-entry-id"?: string;
  "data-entry-card"?: "";
  "data-layout"?: "grid" | "list";
  "data-pull-row"?: "";
  "data-long-press-root"?: "";
  "data-timeline-card"?: "major" | "minor";
  "data-notification-style"?: "modern";
  "data-body-on-hover"?: "true";
  "data-selected"?: "true";
  "data-stack-count"?: number;
}

/**
 * 其余 HTML 属性（`onContextMenu` / `style` / Radix `Slot` 注入的 `data-state` 等）直接透传到根节点，
 * 这样外层 `ContextMenuTrigger asChild` 可以把右键菜单事件挂到这张卡上。
 */
interface RecommendAvatarCardProps
  extends Omit<React.HTMLAttributes<HTMLDivElement>, "children" | "className"> {
  className?: string;
  entry: Entry;
  feed?: Feed;
  feedUnreadCount?: number;
  isUnread: boolean;
  isSelected?: boolean;
  /** 是否可悬浮（展开态的通知卡片传 false，保持中性外框、不显悬浮底色） */
  hoverable?: boolean;
  /** 主色描边（如正在播放的播客单集） */
  highlighted?: boolean;
  onSelectFeedFromEntry?: (feedId: string) => void;
  /** 顶行右端的时间文案（已格式化，如「1 天前」「12月26日 05:12」）；空则不渲染 */
  timeLabel?: string | null;
  /** 时间节点的 data 属性：普通条目用 `data-entry-time`，通知保留 `data-timeline-time` */
  timeDataAttr?: RecommendAvatarTimeAttr;
  /** 顶行是否显示视图标签（文章 / 社媒 / 视频 / 播客 / 通知 / 图片）；默认显示 */
  showContentTypeBadge?: boolean;
  /** 顶行是否显示画像 / 推荐理由 chips；默认显示（条目没有 reasons 时自动不渲染） */
  showReasonChips?: boolean;
  /** 顶行是否显示「感兴趣 / 不感兴趣」反馈按钮；默认显示（推荐流外可整体关闭） */
  showFeedback?: boolean;
  /** 顶行右端是否挂插件行内动作（entry.list.actions）；文章 / 社媒卡走自带动作组，不在这里重复 */
  showPluginActions?: boolean;
  /** 顶行下方是否展示「一句话摘要」；默认展示。播客 / 视频卡改为放进左图右文的内容列里，传 false */
  showBrief?: boolean;
  /** 预览模式（播客 / 视频）：把头像 + 统一顶行 + 一句话摘要放进图片右侧的内容列，不再单开左侧头像列 */
  inlineHeader?: boolean;
  /** `inlineHeader` 模式下的左侧图片节点（缩略图 / 封面） */
  mediaSlot?: ReactNode;
  rootProps?: RecommendAvatarCardRootProps;
  children: ReactNode;
}

export const RecommendAvatarCard = memo(
  forwardRef<HTMLDivElement, RecommendAvatarCardProps>(
    function RecommendAvatarCard(
      {
        entry,
        feed,
        feedUnreadCount,
        isUnread,
        isSelected = false,
        hoverable = true,
        highlighted = false,
        onSelectFeedFromEntry,
        timeLabel,
        timeDataAttr = "data-entry-time",
        showContentTypeBadge = true,
        showReasonChips = true,
        showFeedback = true,
        showPluginActions = false,
        showBrief = true,
        inlineHeader = false,
        mediaSlot,
        rootProps,
        children,
        ...rest
      },
      ref,
    ) {
  const unreadStyle = useUISettingKey("unreadStyle");
  const { sourceProps } = useEntrySourceJump(feed, onSelectFeedFromEntry);

  const avatarNode = (
    <UnreadIndicator unread={isUnread} count={feedUnreadCount}>
      <FeedIconBadges
        feed={feed}
        placement="entry"
        size={RECOMMEND_AVATAR_ICON_SIZE}
        contentType={feed?.type ?? "article"}
        showViewBadge={showContentTypeBadge}
        avatarTitle={sourceProps?.title}
        onAvatarClick={
          feed && onSelectFeedFromEntry
            ? () => onSelectFeedFromEntry(feed.id)
            : undefined
        }
        className={sourceProps?.className}
      />
    </UnreadIndicator>
  );
  const { className: rootClassName, ...rootRest } = rootProps ?? {};

  // 与 EntryListItem（avatarAside 文章卡）同一套外壳状态类：选中 / 悬停 / 中性（不可悬停）
  const stateClass = !hoverable
    ? "border-transparent bg-transparent shadow-none"
    : isSelected
      ? "bg-item-hover/60 sm:border-border/60 sm:bg-transparent"
      : highlighted
        ? "border-primary/35 bg-transparent sm:border-primary/35"
        : "bg-transparent hover:bg-item-hover/50 sm:border-transparent sm:hover:bg-item-hover";

  return (
    <div
      ref={ref}
      {...rest}
      {...rootRest}
      data-entry-id={entry.id}
      className={cn(
        "group relative flex cursor-pointer flex-row items-start overflow-hidden [contain:layout]",
        "border-0 border-b border-border/45 px-4 py-3.5",
        "sm:mx-2 sm:mb-1.5 sm:rounded-[10px] sm:border sm:p-2",
        "transition-[background-color,border-color,box-shadow,opacity] duration-200",
        stateClass,
        unreadRowClass(isUnread, !!entry.starred, isSelected, unreadStyle),
        rootClassName,
      )}
    >
      <Ripple hoverOpacity={0} pressedOpacity={0.05} duration={100} />

      <EntryCardBlur
        entryId={entry.id}
        className="flex min-w-0 flex-1 flex-row items-start p-3"
      >
      {inlineHeader ? (
        /* 预览模式：头像 + 顶行 + 一句话摘要都放进图片右侧的内容列 */
        <div data-entry-content-col="" className="min-w-0 flex-1">
          <div
            data-testid="recommend-media-inline-row"
            className="flex items-start gap-3"
          >
            {mediaSlot}
            <div data-entry-media-inline-body="" className="min-w-0 flex-1">
              <RecommendSourceRow
                entry={entry}
                feed={feed}
                isUnread={isUnread}
                timeLabel={timeLabel}
                timeDataAttr={timeDataAttr}
                showContentTypeBadge={showContentTypeBadge}
                showReasonChips={showReasonChips}
                showFeedback={showFeedback}
                showPluginActions={showPluginActions}
                leading={avatarNode}
                onSelectFeedFromEntry={onSelectFeedFromEntry}
              />
              {showBrief && (
                <EntryBriefLine entryId={entry.id} dimmed={!isUnread} />
              )}
              {children}
            </div>
          </div>
        </div>
      ) : (
        <>
          {/* 左列：20px 订阅图标（未读标记压在其上；点图标跳订阅） */}
          <div data-entry-avatar-col="" className="shrink-0">
            {avatarNode}
          </div>

          {/* 右列：统一顶行（订阅名 → 视图标签 → 理由 + 反馈 → 时间贴右）
              + 一句话摘要（放在订阅名这一行下面，而不是标题下面）+ 各类型内容 */}
          <div data-entry-content-col="" className="ml-2 min-w-0 flex-1">
            <RecommendSourceRow
              entry={entry}
              feed={feed}
              isUnread={isUnread}
              timeLabel={timeLabel}
              timeDataAttr={timeDataAttr}
              showContentTypeBadge={showContentTypeBadge}
              showReasonChips={showReasonChips}
              showFeedback={showFeedback}
              showPluginActions={showPluginActions}
              onSelectFeedFromEntry={onSelectFeedFromEntry}
            />
            {showBrief && (
              <EntryBriefLine entryId={entry.id} dimmed={!isUnread} />
            )}
            {children}
          </div>
        </>
      )}
      </EntryCardBlur>
    </div>
  );
    },
  ),
);
