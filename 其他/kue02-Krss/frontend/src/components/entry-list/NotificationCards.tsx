import { memo, lazy, Suspense, useCallback, useEffect, useMemo, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { EntryRuleBadge } from "./EntryRuleBadge";
import { ChevronDown, ChevronUp, Star } from "lucide-react";
import { Ripple } from "m3-ripple";
import { Chip } from "@heroui/react";
import { cn } from "@/lib/utils";
import { FeedIconBadges } from "@/components/feed/FeedIconBadges";
import { useFeedBadgeViewInStack } from "@/hooks/useFeedBadgeViewInStack";
import { useEntrySourceJump } from "./entry-source-jump";
import {
  EntryFeedbackButtons,
  entryFeedbackHoverClass,
} from "@/components/entry-list/EntryFeedbackButtons";
import { EntryListPluginActions } from "./EntryListPluginActions";
import { NotificationBodyPreview } from "./NotificationBodyPreview";
import { SelectableEntryRow } from "./SelectableEntryRow";
import { MachineTranslatedBadge } from "./machine-translated-badge";
import { EntryBriefLine } from "./EntryBriefLine";
import { NotificationModernExpandButton } from "./NotificationModernExpandButton";
import {
  pickNotificationCollapseAnchor,
  revealCollapsedNotification,
} from "./notification-collapse";
import { QualityBadges } from "./quality-badges";
import { EntryReasonChips } from "./EntryReasonChips";
import { ContextMenu, ContextMenuTrigger } from "@/components/ui/context-menu";
import { ContentTypeBadge } from "@/components/ui/content-type-badge";
import { EntryContextMenuContent } from "./EntryListItem";
import { useFeedMenuActions } from "@/hooks/useFeedMenuActions";
import { useFolders } from "@/hooks/useFolders";
import { useMobileLongPress } from "@/hooks/useMobileLongPress";
import { UnreadIndicator, unreadRowClass } from "./unread-indicator";
import { useMarkAsRead } from "@/hooks/useEntries";
import { useReadDecisionSetting } from "@/hooks/useReadDecisionSetting";
import { deferEntryRemoval } from "./deferred-removal";
import { useUISettingKey } from "@/hooks/useUISettings";
import { EntryCardBlur } from "@/components/entry-card/EntryCardBlur";
import { useTranslationStore } from "@/stores/translation-store";
import { RecommendAvatarCard } from "@/components/recommend/RecommendAvatarCard";
import { resolveEntryAutoTranslate } from "@/lib/auto-translate";
import {
  buildTimelineRows,
  entryTimestampByBasis,
  expandTimelineRows,
  formatClockTime,
  formatDateTimeCompact,
  pickStuckDateKeys,
  resolveTimelineTimeBasis,
  splitTimelineSections,
  type TimelineGranularity,
  type TimelineRow,
  type TimelineTimeBasis,
} from "@/lib/timeline-model";
import type { Entry, Feed, ListViewType } from "@/types/api";

/**
 * 通知视图 · 卡片流（2026-12-25 起只保留新样式）。
 *
 * 形态：
 *   - 只作用于 `contentType === "notification"`，其余视图一行不动；
 *   - 跨天分段，日期行吸顶；每条一张轻卡片（来源行 + 时刻 / 标题 + 一句话摘要 + 展开箭头）；
 *   - 默认单列居中；`autoSingleSide=false` 时宽屏 ≥lg 双列、展开态横跨整行；最新在最上（数据本就 DESC）；
 *   - 同一时间桶太密集时，多余条目吸成一个「N 条」簇卡片，点一下就地展开；
 *   - 点展开箭头就地展开（内嵌完整正文页，不设固定高度）；「正文显示位置=悬停浮块」时卡片只留来源与标题，
 *     点击 / 悬停不展开正文，鼠标悬浮走浮块（触屏自动降级回卡片内展开）；
 *   - 键盘只在卡片之间吸附（簇内条目不算节点），见 EntryList 的 useEntryHotkeys；滚轮不拦截。
 */
/**
 * 40-2：「点空白收起所有展开容器」的自定义事件名。
 * 触发方是 `EntryList` 的滚动视口（卡片列两侧的留白在时间线根之外，挂在那里才收得到），
 * 监听方是本组件的根容器。导出成常量是为了两边不写错字符串。
 */
export const COLLAPSE_ALL_EVENT = "krss:notification-collapse-all";

/**
 * 39-1：展开容器里挂的是**完整的正文页**（`EntryContent`），不是另做一套。
 * 用 `lazy` 保持 `App.tsx` 原本的代码分割（`LazyEntryContent`），别把阅读器拖进首屏包。
 */
const LazyEntryContent = lazy(async () => {
  const module = await import("@/components/entry-content");
  return { default: module.EntryContent };
});

interface TimelineCardProps {
  entry: Entry;
  feed?: Feed;
  feedUnreadCount?: number;
  isSelected: boolean;
  /** 卡片里显示的时刻（HH:MM），日期在分段头 */
  timeLabel: string;
  node: "major" | "minor";
  /** 同桶里的条目数（> 1 时头节点上挂一个「N 条」计数） */
  bucketCount: number;
  expanded: boolean;
  /** 29-1（并入新样式）：正文悬停档 —— 卡片只留来源行 + 标题，不渲染正文/展开按钮 */
  bodyOnHover?: boolean;
  onHoverEnter?: (
    entryId: string,
    x: number,
    y: number,
    cardTop: number,
    cardBottom: number,
  ) => void;
  onHoverLeave?: () => void;
  onToggleExpand: (entryId: string) => void;
  onSelect: (entryId: string) => void;
  /** 52-4：点源名/图标 → 第一栏选中该订阅 */
  onSelectFeedFromEntry?: (feedId: string) => void;
  /** 24-5：右键「标记上方为已读」（与卡片列表同一套菜单） */
  onMarkAbove?: () => void;
  /** 24-8：收起展开态（并把收起后的卡片拉回视口） */
  onCollapse: (entryId: string) => void;
  autoTranslate: boolean;
  targetLanguage: string;
  /** 推荐视图内嵌复用：来源行挂内容类型徽标 */
  showContentTypeBadge?: boolean;
  /** 推荐视图内嵌复用：渲染推荐理由行 */
  showReasonChips?: boolean;
  /** 移动端（长按操作面板与右键菜单禁用态口径同 EntryListItem） */
  isMobile?: boolean;
  /** 移动端长按回调（推荐视图共用操作面板） */
  onLongPress?: (entry: Entry, point: { x: number; y: number }) => void;
  /** 已读判定解析视图（默认 notification；推荐流内嵌时传 recommended） */
  readDecisionView?: ListViewType;
  /**
   * 推荐视图混排：头像左列外壳（与推荐流文章卡 / 社媒卡同构——左列 20px 订阅图标，
   * 右列顶行只留订阅名 + 日期时刻，类型/理由、标题、摘要、展开、内嵌正文、质量徽章与反馈全部排在头像右侧）。
   * 原生通知视图不传，保持原卡片形态。
   */
  avatarAside?: boolean;
  /** 是否显示「感兴趣 / 不感兴趣」反馈按钮；默认显示（推荐流可整体关闭） */
  showFeedback?: boolean;
}

const TimelineCard = memo(function TimelineCard({
  entry,
  feed,
  feedUnreadCount,
  isSelected,
  timeLabel,
  node,
  bucketCount,
  expanded,
  bodyOnHover = false,
  onHoverEnter,
  onHoverLeave,
  onToggleExpand,
  onSelect,
  onSelectFeedFromEntry,
  onMarkAbove,
  onCollapse,
  autoTranslate,
  targetLanguage,
  showContentTypeBadge = false,
  showReasonChips = false,
  isMobile = false,
  onLongPress,
  readDecisionView,
  avatarAside = false,
  showFeedback = true,
}: TimelineCardProps) {
  const { t } = useTranslation();
  /**
   * 卡 B：订阅组行为 —— 唯一一份实现（`useFeedMenuActions`），与第一栏/条目列表同一份。
   * folders 按这条订阅的类型过滤（与条目列表同口径）。
   */
  const feedMenu = useFeedMenuActions();
  const { data: allFolders = [] } = useFolders();
  const feedMenuFolders = useMemo(
    () =>
      feed ? allFolders.filter((folder) => folder.type === feed.type) : [],
    [feed, allFolders],
  );
  const longPress = useMobileLongPress(
    isMobile,
    onLongPress ? (point) => onLongPress(entry, point) : undefined,
    { allowButtonRoot: true },
  );
  const bodyRef = useRef<HTMLDivElement | null>(null);
  const unreadStyle = useUISettingKey("unreadStyle");
  const isUnread = !entry.read;

  const translation = useTranslationStore((state) =>
    // 54-7：与取数/预载同一份解析器（条目级 > 订阅级 > 全局），别只看全局开关
    targetLanguage &&
    resolveEntryAutoTranslate({ entry, feed, aiSettings: { autoTranslate } })
      ? state.getTranslation(entry.id, targetLanguage)
      : undefined,
  );
  const displayTitle = translation?.title ?? entry.title;

  // 新样式只显示标题 + 一句话摘要 + 展开箭头；没有固定高度 / 行数钳制，只要有正文就常驻「展开」。
  const hasFullContent = !!entry.content?.trim();
  const showToggle = hasFullContent && !bodyOnHover;
  const feedName = feed?.title || t("entry.unknown_feed");
  /* 52-4：点卡片的「源名 / 图标」→ 第一栏选中该订阅（与条目列表同一份行为） */
  const { sourceProps } = useEntrySourceJump(feed, onSelectFeedFromEntry);
  const viewBadgeInEntryStack = useFeedBadgeViewInStack(
    feed?.iconBadgeOverrides,
    "entry",
    showContentTypeBadge && Boolean(feed),
  );

  // 展开态内嵌完整正文 reader（原生通知卡与推荐视图头像左列卡共用同一份实现）
  const readerNode = (
    <div className="relative">
      <div
        ref={bodyRef}
        data-timeline-full={entry.id}
        data-notification-modern-full="true"
        onClick={(event) => event.stopPropagation()}
        className="relative rounded-lg border border-border/60"
        data-timeline-reader={entry.id}
      >
        {/* 39-1：这里挂的是**完整的正文页**（`EntryContent` 内嵌模式）——
            工具栏（星标/已读/AI摘要/翻译/原网站/阅读模式/打开原文）、AI 摘要框、
            Readability/翻译管道全部与第三栏同一份实现，不是另做一套。
            外层只保留「固定高度 + 内部滚动 + 边框 + 大纲的定位基准」，
            滚动由这个容器负责（所以内嵌模式不挂自己的滚动容器）。
            `entry-content` 那个 class 由内层 `EntryContentBody` 的
            `<article class="entry-content">` 提供（`index.css` 的
            `.entry-content .prose` 变量/代码块/表格样式靠它）。 */}
        <Suspense
          fallback={
            <div className="animate-pulse space-y-3 p-4">
              <div className="h-4 w-3/4 rounded bg-secondary" />
              <div className="h-3 w-full rounded bg-secondary" />
              <div className="h-3 w-5/6 rounded bg-secondary" />
            </div>
          }
        >
          <LazyEntryContent
            key={entry.id}
            entryId={entry.id}
            contentType="notification"
            readDecisionView={readDecisionView}
            embedded
            containerRef={bodyRef}
          />
        </Suspense>
        {/* 展开正文无固定高度/无内部滚动容器，目录无法作为滚动节点定位，不渲染 */}
      </div>
    </div>
  );

  /** 推荐视图头像左列卡专用：文字型「展开全文 / 收起全文」按钮（原生卡仍用渐隐大箭头） */
  const asideExpandButton = (expandedState: boolean) => {
    const Arrow = expandedState ? ChevronUp : ChevronDown;
    return (
      <button
        type="button"
        data-notification-expand={entry.id}
        data-notification-expand-variant="aside"
        aria-expanded={expandedState}
        aria-label={expandedState ? t("timeline.collapse_full") : t("timeline.expand")}
        onClick={(event) => {
          event.stopPropagation();
          if (expandedState) onCollapse(entry.id);
          else onToggleExpand(entry.id);
        }}
        className={cn(
          "inline-flex items-center gap-0.5 rounded-md text-[11.5px] font-medium text-foreground/70 transition-colors hover:text-foreground focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-primary/40",
          expandedState ? "mx-auto mt-2" : "mt-1.5",
        )}
      >
        {expandedState ? t("timeline.collapse_full") : t("timeline.expand")}
        <Arrow className="size-3.5" aria-hidden="true" />
      </button>
    );
  };

  if (avatarAside) {
    // 推荐视图混排：头像左列外壳。顶行 = 订阅名 + 视图标签 + 理由 + 反馈 + 日期时刻（贴右，时间基准同通知视图）；
    // 内容列 = 标题 → 一句话摘要 → 展开（原地展开内嵌正文 reader，宽度收在右列内）
    // → 底部一行（同桶计数 + 质量徽章 + 译文徽章）。
    const asideCard = (
        <RecommendAvatarCard
          entry={entry}
          feed={feed}
          feedUnreadCount={feedUnreadCount}
          isUnread={isUnread}
          isSelected={isSelected}
          hoverable={!expanded}
          onSelectFeedFromEntry={onSelectFeedFromEntry}
          timeLabel={timeLabel}
          timeDataAttr="data-timeline-time"
          showContentTypeBadge={showContentTypeBadge}
          showReasonChips={showReasonChips}
          showFeedback={showFeedback}
          showPluginActions
          rootProps={{
            ...longPress.touchHandlers,
            "data-timeline-card": node,
            "data-notification-style": "modern",
            "data-body-on-hover": bodyOnHover ? "true" : undefined,
            "data-long-press-root": "",
            onClick: () => {
              if (longPress.consumeClick()) return;
              onSelect(entry.id);
            },
            onMouseEnter: bodyOnHover
              ? (event) => {
                  const rect = event.currentTarget.getBoundingClientRect();
                  onHoverEnter?.(
                    entry.id,
                    event.clientX,
                    event.clientY,
                    rect.top,
                    rect.bottom,
                  );
                }
              : undefined,
            onMouseLeave: bodyOnHover ? () => onHoverLeave?.() : undefined,
          }}
        >
          {/* 视图标签 / 理由 / 反馈已统一收到顶行，内容列不再重复；展开态隐藏卡片标题（内嵌正文页自带 h1）；悬停档不展开、标题保留。
              一句话摘要已统一收到顶行订阅名下面（RecommendAvatarCard），不再放标题下面 */}
          {bodyOnHover || !expanded ? (
              <div
                className={cn(
                  "mt-1.5 line-clamp-2 text-[14.5px] font-semibold leading-[1.45] tracking-[-0.01em] wrap-anywhere",
                  isUnread ? "text-foreground" : "text-foreground/80",
                )}
              >
                {displayTitle || t("entry.untitled")}
              </div>
            ) : null}

            {bodyOnHover ? null : expanded && hasFullContent ? (
              <div className="mt-2 w-full">
                {readerNode}
                {asideExpandButton(true)}
              </div>
            ) : showToggle ? (
              asideExpandButton(false)
            ) : null}

            {/* 底部一行：同桶计数（若被推荐流以外的内嵌场景复用）+ 质量徽章 + 译文徽章（反馈已收到顶行） */}
            {!expanded && (
              <div className="mt-1.5 flex min-w-0 flex-wrap items-center gap-1.5">
                {bucketCount > 1 && node === "major" && (
                  <Chip size="sm" variant="soft" color="accent" className="shrink-0">
                    <Chip.Label className="text-[10.5px] leading-none">
                      {t("timeline.entries_count", { count: bucketCount })}
                    </Chip.Label>
                  </Chip>
                )}
                <QualityBadges entryId={entry.id} />
                {translation?.content && <MachineTranslatedBadge />}
              </div>
            )}
        </RecommendAvatarCard>
    );

    return (
      <ContextMenu>
        <ContextMenuTrigger asChild disabled={isMobile}>
          {asideCard}
        </ContextMenuTrigger>
        <EntryContextMenuContent
          entry={entry}
          feed={feed}
          feedActions={feedMenu}
          feedFolders={feedMenuFolders}
          onMarkAbove={onMarkAbove}
        />
      </ContextMenu>
    );
  }

  return (
    <ContextMenu>
      <ContextMenuTrigger asChild disabled={isMobile}>
        <div
          data-entry-id={entry.id}
          data-timeline-card={node}
          data-notification-style="modern"
          data-body-on-hover={bodyOnHover ? "true" : undefined}
          data-long-press-root=""
          {...longPress.touchHandlers}
          onClick={() => {
            if (longPress.consumeClick()) return;
            onSelect(entry.id);
          }}
          onMouseEnter={
            bodyOnHover
              ? (event) => {
                  // 带上卡片上下沿：落点要退到卡片下沿之下（标题不被遮）
                  const rect = event.currentTarget.getBoundingClientRect();
                  onHoverEnter?.(
                    entry.id,
                    event.clientX,
                    event.clientY,
                    rect.top,
                    rect.bottom,
                  );
                }
              : undefined
          }
          onMouseLeave={bodyOnHover ? () => onHoverLeave?.() : undefined}
          className={cn(
            "group relative cursor-pointer overflow-hidden rounded-[14px] border p-3 transition-[background-color,border-color,box-shadow] duration-200",
            // 展开态（直点 / 「展开全文」/ 长贴自动展开任一来源）外层统一：
            // 无边框、无背景、无阴影，只留内嵌 reader 自己的描边；收起态为透明悬浮样式。
            expanded
              ? "border-transparent bg-transparent shadow-none"
              : isSelected
                ? "border-primary/40"
                : "border-transparent bg-transparent hover:bg-item-hover",
            unreadRowClass(isUnread, !!entry.starred, isSelected, unreadStyle),
          )}
        >
          <Ripple hoverOpacity={0} pressedOpacity={0.05} duration={100} />

          <EntryCardBlur entryId={entry.id} className="p-3">
          {/* 来源行：favicon + 源名 + 计数（同桶多条时）+ 静音/星标 */}
          <div className="relative flex min-w-0 items-center gap-1.5 text-xs text-muted-foreground">
            <UnreadIndicator unread={isUnread} count={feedUnreadCount}>
              <FeedIconBadges
                feed={feed}
                placement="entry"
                size={18}
                contentType={feed?.type ?? "notification"}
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
            <span
              {...sourceProps}
              className={cn(
                "min-w-0 truncate font-medium text-foreground/80",
                sourceProps?.className,
              )}
            >
              {feedName}
            </span>
            {bucketCount > 1 && node === "major" && (
              <Chip size="sm" variant="soft" color="accent" className="shrink-0">
                <Chip.Label className="text-[10.5px] leading-none">
                  {t("timeline.entries_count", { count: bucketCount })}
                </Chip.Label>
              </Chip>
            )}
            <span className="ml-auto flex shrink-0 items-center gap-1.5">
              {showFeedback && (
                <EntryFeedbackButtons
                  entry={entry}
                  className={entryFeedbackHoverClass}
                />
              )}
              {/* 插件行内动作挂点；无贡献时零残留 */}
              <EntryListPluginActions entry={entry} />
              {/* issue #12：通知视图卡片也显示质量标签，已打分才占位 */}
              <QualityBadges entryId={entry.id} />
              {/* 54-5：预览文字显示的是译文时挂语言图标（判据 = store 里真有译文） */}
              {translation?.content && <MachineTranslatedBadge />}
              {entry.starred && (
                <Star
                  className="size-3.5 shrink-0 text-amber-500"
                  aria-hidden="true"
                  data-entry-starred-badge=""
                />
              )}
              {entry.muted && <EntryRuleBadge kind="muted" filterId={entry.filterId} />}
              <span
                data-timeline-time=""
                className={cn(
                  "whitespace-nowrap tabular-nums text-foreground/80",
                  isUnread && "font-semibold",
                )}
              >
                {timeLabel}
              </span>
            </span>
          </div>

          {(showContentTypeBadge ||
            (showReasonChips && entry.reasons && entry.reasons.length > 0)) && (
            <div className="mt-1.5 flex flex-wrap items-center gap-1.5">
              {showContentTypeBadge && !viewBadgeInEntryStack && (
                <ContentTypeBadge type={feed?.type ?? "notification"} />
              )}
              {showReasonChips && <EntryReasonChips reasons={entry.reasons} />}
            </div>
          )}

          {/* 标题（时间戳在轴上、紧贴节点，所以卡片里不再重复时间）
              40-1：展开态下**隐藏卡片标题** —— 展开容器里那个完整正文页自带 h1，
              两份标题挨在一起是重复。悬停档不展开、标题必须留着。 */}
          {bodyOnHover || !expanded ? (
            <>
              <div
                className={cn(
                  "mt-2 line-clamp-2 text-[14.5px] font-semibold leading-[1.45] tracking-[-0.01em] wrap-anywhere",
                  isUnread ? "text-foreground" : "text-foreground/80",
                )}
              >
                {displayTitle || t("entry.untitled")}
              </div>
              <EntryBriefLine entryId={entry.id} dimmed={!isUnread} />
            </>
          ) : null}

          {/* 29-1：悬停档 = 来源行 + 标题，不再渲染正文预览/展开按钮/展开容器/拖高手柄 */}
          {bodyOnHover ? null : expanded && hasFullContent ? (
            <div className="mt-2">
              <div className="mx-auto w-full max-w-[clamp(45ch,60vw,65ch)]">
                {readerNode}
                <NotificationModernExpandButton
                  entryId={entry.id}
                  expanded
                  onToggle={() => onCollapse(entry.id)}
                />
              </div>
            </div>
          ) : (
            <>
              {/* 新样式：只显示标题 + 一句话摘要 + 展开箭头（悬停档不渲染展开箭头） */}
              {showToggle && (
                <NotificationModernExpandButton
                  entryId={entry.id}
                  expanded={false}
                  onToggle={() => onToggleExpand(entry.id)}
                />
              )}
            </>
          )}
          </EntryCardBlur>
        </div>
      </ContextMenuTrigger>
      <EntryContextMenuContent
        entry={entry}
        feed={feed}
        feedActions={feedMenu}
        feedFolders={feedMenuFolders}
        onMarkAbove={onMarkAbove}
      />
    </ContextMenu>
  );
});

/** 被吸进小节点的条目：一个小节点 + 计数，点一下就地展开 */
function TimelineClusterCard({
  count,
  feeds,
  expanded,
  onToggle,
}: {
  count: number;
  feeds: string[];
  expanded: boolean;
  onToggle: () => void;
}) {
  const { t } = useTranslation();

  return (
    <button
      type="button"
      data-timeline-cluster={count}
      onClick={onToggle}
      className="flex w-full items-center gap-2 rounded-[14px] border border-dashed border-border/70 bg-card/30 px-3 py-2.5 text-left text-xs text-muted-foreground transition-colors duration-200 hover:border-border hover:bg-card"
    >
      <Chip size="sm" variant="soft" color="accent" className="shrink-0">
        <Chip.Label className="text-[10.5px] leading-none">
          {t("timeline.entries_count", { count })}
        </Chip.Label>
      </Chip>
      <span className="min-w-0 truncate">{feeds.join(" · ")}</span>
      {/* 展开了要给得回「收起」的出口，否则点一下就再也合不上 */}
      <span className="ml-auto flex shrink-0 items-center gap-1 text-[11px]">
        {expanded && <span>{t("timeline.collapse")}</span>}
        {expanded ? (
          <ChevronUp className="size-3.5" />
        ) : (
          <ChevronDown className="size-3.5" />
        )}
      </span>
    </button>
  );
}

export interface NotificationCardsProps {
  entries: Entry[];
  feeds: Map<string, Feed>;
  unreadCounts?: Record<string, number>;
  selectedEntryId: string | null;
  onSelectEntry: (entryId: string) => void;
  /** 24-5：右键「标记上方为已读」（与卡片列表同一套菜单） */
  onMarkAboveEntry?: (entryId: string) => void;
  /** 24-8：收起选中展开的条目（把选中交回列表） */
  onCloseEntry?: () => void;
  granularity: TimelineGranularity;
  /** 26-2：时间基准（发布时间 / 抓取时间），默认发布时间 = 现状 */
  timeBasis?: TimelineTimeBasis;
  /** 宽屏双列开关（默认单列居中；`false` = 宽屏 ≥lg 两列、展开态横跨整行） */
  autoSingleSide?: boolean;
  autoTranslate: boolean;
  targetLanguage: string;
  /** 29-1（并入新样式）：正文悬停档（默认 false = 卡片内展开）。
   * true = 卡片只留来源行 + 标题 + 摘要，正文走悬浮块；触屏（hover: none）自动降级回卡片内展开。 */
  bodyOnHover?: boolean;
  /** 52-4：点卡片的「源名 / 图标」→ 第一栏选中该订阅（与条目列表同一行为） */
  onSelectFeedFromEntry?: (feedId: string) => void;
  /**
   * 把「轴上的卡片」（不含被吸进小节点的条目）回报给父级 ——
   * 键盘 j/k、↑/↓ 就在这些节点之间吸附，不会选到看不见的条目。
   */
  onSelectableEntriesChange?: (entries: Entry[]) => void;
  /** 推荐流内嵌复用：单条卡片直接渲染，不带日期分段 / 外层居中容器 / 选择框包裹 */
  embedded?: boolean;
  /** 内嵌复用：来源行挂内容类型徽标 */
  showContentTypeBadge?: boolean;
  /** 内嵌复用：渲染推荐理由行 */
  showReasonChips?: boolean;
  /** 移动端（长按 / 右键菜单禁用态口径同 EntryListItem） */
  isMobile?: boolean;
  /** 移动端长按回调（推荐视图共用操作面板） */
  onLongPress?: (entry: Entry, point: { x: number; y: number }) => void;
  /** 已读判定解析视图（默认 notification；推荐流内嵌时传 recommended） */
  readDecisionView?: ListViewType;
  /**
   * 推荐视图混排：头像左列外壳（只与 `embedded` 搭配使用；顶行只留订阅名 + 日期时刻「M月D日 HH:MM」）。
   * 原生通知视图不传，保持原卡片形态。
   */
  avatarAside?: boolean;
  /** 是否显示「感兴趣 / 不感兴趣」反馈按钮；默认显示（推荐流可整体关闭） */
  showFeedback?: boolean;
}

export function NotificationCards({
  entries,
  feeds,
  unreadCounts,
  selectedEntryId,
  onSelectEntry,
  onMarkAboveEntry,
  onCloseEntry,
  autoSingleSide = true,
  granularity,
  timeBasis,
  autoTranslate,
  targetLanguage,
  bodyOnHover = false,
  onSelectableEntriesChange,
  onSelectFeedFromEntry,
  embedded = false,
  showContentTypeBadge = false,
  showReasonChips = false,
  isMobile = false,
  onLongPress,
  readDecisionView,
  avatarAside = false,
  showFeedback = true,
}: NotificationCardsProps) {
  const { t, i18n } = useTranslation();
  const containerRef = useRef<HTMLDivElement | null>(null);
  // 收起后的滚动锚点：展开正文把外层列表撑高后，收起时把被收起的卡片拉回视口
  const [collapseReveal, setCollapseReveal] = useState<{
    id: string;
    seq: number;
  } | null>(null);
  const collapseSeqRef = useRef(0);
  const requestCollapseReveal = useCallback((entryId: string | null) => {
    if (!entryId) return;
    collapseSeqRef.current += 1;
    setCollapseReveal({ id: entryId, seq: collapseSeqRef.current });
  }, []);
  /** 26-2：时间基准（缺值一律回发布时间 = 现状） */
  const basis = resolveTimelineTimeBasis(timeBasis);

  /**
   * 29-1：触屏降级 —— `hover: none` 的设备没有悬停，正文必须留在卡片里，
   * 即使开关开了也按现状渲染。
   */
  const [coarsePointer, setCoarsePointer] = useState(false);
  useEffect(() => {
    if (typeof window === "undefined" || !window.matchMedia) return;
    const query = window.matchMedia("(hover: none)");
    setCoarsePointer(query.matches);
    const onChange = (event: MediaQueryListEvent) => setCoarsePointer(event.matches);
    query.addEventListener("change", onChange);
    return () => query.removeEventListener("change", onChange);
  }, []);
  // 新样式同样支持两档：卡片内展开 / 悬停浮块（触屏自动降级回卡片内展开，内嵌推荐卡不用浮块）
  const hoverMode = !embedded && bodyOnHover && !coarsePointer;

  /**
   * 悬停浮块状态 —— 卡片 enter 立开（锚点取 mouseenter 事件自带的坐标：
   * 指针停在卡片上不动时也必须先出现在正确位置，不能等下一次 mousemove；
   * 浮块常挂，anchor 只做首帧兜底，跟随由浮块自己的 window mousemove 负责），
   * 卡片 leave / 浮块 leave 起 250ms 延迟关（RefreshTooltip 同款），浮块 enter 清 timer。
   */
  const [hoverAnchor, setHoverAnchor] = useState<{
    id: string;
    x: number;
    y: number;
    cardTop: number;
    cardBottom: number;
  } | null>(null);
  const hoverCloseTimer = useRef<number | null>(null);
  const cancelHoverClose = useCallback(() => {
    if (hoverCloseTimer.current !== null) {
      window.clearTimeout(hoverCloseTimer.current);
      hoverCloseTimer.current = null;
    }
  }, []);
  const openHover = useCallback(
    (entryId: string, x: number, y: number, cardTop: number, cardBottom: number) => {
      cancelHoverClose();
      setHoverAnchor({ id: entryId, x, y, cardTop, cardBottom });
    },
    [cancelHoverClose],
  );
  const scheduleHoverClose = useCallback(() => {
    cancelHoverClose();
    hoverCloseTimer.current = window.setTimeout(() => setHoverAnchor(null), 250);
  }, [cancelHoverClose]);
  useEffect(() => cancelHoverClose, [cancelHoverClose]);
  // 退出悬停档时藏浮块（常挂节点 entry=null + visible=false，不卸载）；
  // 换一批条目后旧 id 找不到对应条目，浮块同样回到隐藏态
  useEffect(() => {
    if (!hoverMode) setHoverAnchor(null);
  }, [hoverMode, entries]);

  const [expandedClusters, setExpandedClusters] = useState<ReadonlySet<string>>(
    () => new Set(),
  );
  const [expandedEntries, setExpandedEntries] = useState<ReadonlySet<string>>(
    () => new Set(),
  );
  const { mutate: markAsRead } = useMarkAsRead();
  // 按视图「已读判定」：手动标记已读档下，展开卡片不自动标已读
  const { marksReadOnOpenFor } = useReadDecisionSetting();
  const autoMarkOnOpen = marksReadOnOpenFor(
    readDecisionView ?? "notification",
  );
  // 24-8：桌面端通知视图没有第三栏了，点条目 = 时间线内展开。
  // 顺手标已读（原来是第三栏的 EntryContent 干这事）：skipInvalidate + 记 deferred，
  // 离列表才摘（24-1 同语义），滚动标已读一行不动。
  const handleSelect = useCallback(
    (entryId: string) => {
      const index = entries.findIndex((item) => item.id === entryId);
      const target = index >= 0 ? entries[index] : undefined;
      if (autoMarkOnOpen && target && !target.read) {
        markAsRead({ id: entryId, read: true, skipInvalidate: true });
        // embedded 单条在推荐流里 index 恒为 0，deferred-removal 会按 index=0 插回列表顶部；
        // 推荐查询自己会刷新，不需要这条「离列表才摘」的延迟移除，直接跳过。
        if (!embedded) {
          deferEntryRemoval(entryId, { ...target, read: true }, index);
        }
      }
      onSelectEntry(entryId);
    },
    [entries, embedded, markAsRead, onSelectEntry, autoMarkOnOpen],
  );

  // 24-8：收起 —— 摘掉展开态，并把收起后的卡片拉回视口。
  const handleCollapse = useCallback(
    (entryId: string) => {
      setExpandedEntries((current) => {
        if (!current.has(entryId)) return current;
        const next = new Set(current);
        next.delete(entryId);
        return next;
      });
      if (selectedEntryId === entryId) onCloseEntry?.();
      requestCollapseReveal(entryId);
    },
    [selectedEntryId, onCloseEntry, requestCollapseReveal],
  );

  /**
   * 40-2：点空白处把**所有**展开的容器收起来（事件由 `EntryList` 的滚动视口发，
   * 因为卡片列两侧的留白在时间线根之外 —— 见 `COLLAPSE_ALL_EVENT`）。
   * 展开来源：`expandedEntries`（点展开箭头）+ `selectedEntryId`（选中态）。
   */
  const handleCollapseAll = useCallback(() => {
    if (expandedEntries.size === 0 && !selectedEntryId) return;
    const candidateIds = new Set<string>(expandedEntries);
    if (selectedEntryId) candidateIds.add(selectedEntryId);
    const anchorId =
      pickNotificationCollapseAnchor(containerRef.current, candidateIds) ??
      selectedEntryId ??
      candidateIds.values().next().value ??
      null;
    setExpandedEntries(new Set<string>());
    if (selectedEntryId) onCloseEntry?.();
    requestCollapseReveal(anchorId);
  }, [expandedEntries, selectedEntryId, onCloseEntry, requestCollapseReveal]);

  useEffect(() => {
    const node = containerRef?.current;
    if (!node) return undefined;
    node.addEventListener(COLLAPSE_ALL_EVENT, handleCollapseAll);
    return () => node.removeEventListener(COLLAPSE_ALL_EVENT, handleCollapseAll);
  }, [containerRef, handleCollapseAll]);

  // 收起后下一帧（DOM 已缩回折叠高度）把锚点卡片拉回视口，避免停在全文中部。
  useEffect(() => {
    if (!collapseReveal) return;
    const root = containerRef.current;
    if (!root) return;
    const frame = requestAnimationFrame(() => {
      revealCollapsedNotification(root, collapseReveal.id);
    });
    return () => cancelAnimationFrame(frame);
  }, [collapseReveal]);

  // 展开后跟随：展开是纯向下生长、卡片顶部本身不动，所以只处理一种情况——
  // 卡片顶部被顶出视口上方时，把它拉回来（向上滚）；其他情况一律不动，
  // 展开内容自然向下长，鼠标不用往上滑。（反过来往下补滚动会把卡片顶出屏，
  // 用户反而要往上滑回来——之前那版方向写反了。）
  const expandedSignature = useMemo(() => {
    const ids = [...expandedEntries];
    if (selectedEntryId) ids.push(selectedEntryId);
    return ids.sort().join(" ");
  }, [expandedEntries, selectedEntryId]);
  const prevExpandedSignatureRef = useRef("");
  useEffect(() => {
    const prev = prevExpandedSignatureRef.current;
    prevExpandedSignatureRef.current = expandedSignature;
    if (!expandedSignature || expandedSignature === prev) return;
    const prevIds = new Set(prev ? prev.split(" ") : []);
    const freshId = expandedSignature
      .split(" ")
      .find((id) => !prevIds.has(id));
    if (!freshId) return;
    const root = containerRef.current;
    const card = root?.querySelector<HTMLElement>(
      `[data-timeline-card][data-entry-id="${freshId}"], [data-entry-id="${freshId}"]`,
    );
    if (!root || !card) return;
    // requestAnimationFrame：等展开容器的高度落定再量
    const frame = requestAnimationFrame(() => {
      const scroller =
        root.closest<HTMLElement>('[data-testid="entry-list-viewport"]') ??
        root.closest<HTMLElement>(".entry-list-document");
      if (scroller) {
        const view = scroller.getBoundingClientRect();
        const rect = card.getBoundingClientRect();
        // 卡片顶部在视口上方（被顶出去）才向上拉回来，对齐视口顶 + 12px
        if (rect.top < view.top) scroller.scrollTop -= view.top - rect.top + 12;
      } else if (typeof window !== "undefined") {
        const rect = card.getBoundingClientRect();
        if (rect.top < 0) window.scrollBy({ top: rect.top - 12 });
      }
    });
    return () => cancelAnimationFrame(frame);
  }, [expandedSignature]);

  // 换粒度 / 换基准 / 换列表时收起来，免得「展开态」跟着另一批数据走
  useEffect(() => {
    setExpandedClusters(new Set());
  }, [granularity, timeBasis, entries]);
  const rows = useMemo(
    () =>
      buildTimelineRows(entries, {
        granularity,
        t,
        locale: i18n.language,
        timeBasis: basis,
      }),
    [entries, granularity, basis, t, i18n.language],
  );

  const displayRows = useMemo(
    () => expandTimelineRows(rows, expandedClusters, basis),
    [rows, expandedClusters, basis],
  );

  /**
   * 按日期切段（用户 9-24 吸顶）：日期行的 sticky 必须限制在**自己那一段**里 ——
   * 同容器里多个 `top: 0` 的 sticky 会互相重叠（实测 26 条全贴容器顶 = 整摞贴住），
   * 套一层段容器之后才会「后一段顶掉前一段」。
   */
  const sections = useMemo(
    () => splitTimelineSections(displayRows),
    [displayRows],
  );

  /** 轴上的卡片（顺序即键盘吸附顺序） */
  const selectableEntries = useMemo(
    () =>
      displayRows
        .filter((row): row is Extract<TimelineRow, { kind: "entry" }> => row.kind === "entry")
        .map((row) => row.entry),
    [displayRows],
  );

  // 只有「轴上条目集合」真的变了才回报给父级（否则每次渲染都 setState 会转圈）
  const selectableSignatureRef = useRef("");
  useEffect(() => {
    if (!onSelectableEntriesChange) return;
    const signature = selectableEntries.map((entry) => entry.id).join("\u0000");
    if (signature === selectableSignatureRef.current) return;
    selectableSignatureRef.current = signature;
    onSelectableEntriesChange(selectableEntries);
  }, [onSelectableEntriesChange, selectableEntries]);

  const toggleCluster = useCallback((key: string) => {
    setExpandedClusters((current) => {
      const next = new Set(current);
      if (next.has(key)) next.delete(key);
      else next.add(key);
      return next;
    });
  }, []);

  /**
   * 33-2（用户 2026-09-26）：「把之前的通知视图的悬浮拿过来，放到吸顶那里，只有吸顶才会出现那个样式」。
   * 口径：非吸顶的日期行仍是现在这版裸文字；**只有正贴住吸顶线的那条**才带上 2423cda 那版的
   * 浮起背衬（`bg-background/85` + `backdrop-blur-md` + 底部 inset 1px 线），滚过去就还原。
   * 判定交给纯函数 `pickStuckDateKeys`（可单测），这里只负责量 rect 与挂滚动监听。
   */
  const [stuckDateKeys, setStuckDateKeys] = useState<readonly string[]>([]);

  useEffect(() => {
    const root = containerRef.current;
    if (!root) return;

    // 吸顶线 = 滚动容器的上沿；找不到滚动容器（文档滚动 / jsdom）时按视口顶算
    const findScroller = (): HTMLElement | null => {
      let el: HTMLElement | null = root.parentElement;
      while (el) {
        const overflowY = window.getComputedStyle(el).overflowY;
        if (/(auto|scroll|overlay)/.test(overflowY) && el.scrollHeight > el.clientHeight + 1) {
          return el;
        }
        el = el.parentElement;
      }
      return null;
    };
    const scroller = findScroller();

    const measure = () => {
      const line = scroller ? scroller.getBoundingClientRect().top : 0;
      const probes = Array.from(
        root.querySelectorAll<HTMLElement>("[data-timeline-section]"),
      ).map((sectionEl) => {
        const sectionRect = sectionEl.getBoundingClientRect();
        const dateEl = sectionEl.querySelector<HTMLElement>("[data-timeline-date]");
        return {
          key: sectionEl.dataset.timelineSection ?? "",
          dateTop: dateEl
            ? dateEl.getBoundingClientRect().top
            : Number.POSITIVE_INFINITY,
          sectionTop: sectionRect.top,
          sectionBottom: sectionRect.bottom,
        };
      });
      const next = pickStuckDateKeys(probes, line);
      // 逐帧比一次：一样就返回原引用，避免滚动时把整条时间线重渲染
      setStuckDateKeys((prev) =>
        prev.length === next.length && prev.every((key, index) => key === next[index])
          ? prev
          : next,
      );
    };

    let frame = 0;
    const schedule = () => {
      if (frame) return;
      frame = window.requestAnimationFrame(() => {
        frame = 0;
        measure();
      });
    };

    measure();
    const target: HTMLElement | Window = scroller ?? window;
    target.addEventListener("scroll", schedule, { passive: true });
    window.addEventListener("resize", schedule);
    return () => {
      if (frame) window.cancelAnimationFrame(frame);
      target.removeEventListener("scroll", schedule);
      window.removeEventListener("resize", schedule);
    };
  }, [sections]);

  const toggleEntry = useCallback((entryId: string) => {
    setExpandedEntries((current) => {
      const next = new Set(current);
      if (next.has(entryId)) next.delete(entryId);
      else next.add(entryId);
      return next;
    });
  }, []);

  /** 单条卡片渲染（日期分段 / 居中容器 / 选择框包裹在调用方处理），普通视图与内嵌模式共用。 */
  const renderEntryCard = (row: Extract<TimelineRow, { kind: "entry" }>) => {
    const entry = row.entry;
    return (
      <TimelineCard
        entry={entry}
        feed={feeds.get(entry.feedId)}
        feedUnreadCount={unreadCounts?.[entry.feedId]}
        isSelected={entry.id === selectedEntryId}
        // embedded 单条不做时间桶合并，直接展示精确到分的 HH:MM（10:05 不能显示成 10:00）。
        // 推荐视图头像左列卡没有日期分段头，顶行时间改为「日期 + 时刻」（12月24日 10:05）。
        timeLabel={
          embedded
            ? avatarAside
              ? formatDateTimeCompact(
                  entryTimestampByBasis(entry, basis),
                  i18n.language,
                )
              : formatClockTime(entryTimestampByBasis(entry, basis))
            : row.shortLabel
        }
        node={row.node}
        bucketCount={row.bucketCount}
        expanded={hoverMode ? false : expandedEntries.has(entry.id)}
        onToggleExpand={toggleEntry}
        onSelect={handleSelect}
        onSelectFeedFromEntry={onSelectFeedFromEntry}
        readDecisionView={readDecisionView}
        bodyOnHover={hoverMode}
        onHoverEnter={hoverMode ? openHover : undefined}
        onHoverLeave={hoverMode ? scheduleHoverClose : undefined}
        onMarkAbove={
          onMarkAboveEntry ? () => onMarkAboveEntry(entry.id) : undefined
        }
        onCollapse={handleCollapse}
        autoTranslate={autoTranslate}
        targetLanguage={targetLanguage}
        showContentTypeBadge={showContentTypeBadge}
        showReasonChips={showReasonChips}
        isMobile={isMobile}
        onLongPress={onLongPress}
        avatarAside={avatarAside}
        showFeedback={showFeedback}
      />
    );
  };

  // 推荐流内嵌复用：单条卡片直接渲染 —— 不带日期分段、外层居中容器与选择框包裹，
  // 也不挂悬停正文浮块；展开 / 收起 / 长贴自动展开 / 已读 / 右键菜单 / 来源跳转走同一套。
  if (embedded) {
    return (
      <div
        ref={containerRef}
        data-testid="notification-timeline"
        data-timeline-layout="cards"
        data-embedded="true"
      >
        {displayRows.map((row) =>
          row.kind === "entry" ? (
            <div key={row.key} data-timeline-row={row.node} className="min-w-0">
              {renderEntryCard(row)}
            </div>
          ) : null,
        )}
      </div>
    );
  }

  return (
    <div
      ref={containerRef}
      data-testid="notification-timeline"
      data-timeline-layout="cards"
      // 40-2：「点空白收起全部」由 `EntryList` 的滚动视口发事件，这里只监听（见下方 useEffect）。
      // 卡片流：日期分段 + 每条一张轻卡片；默认单列居中（扫读舒适），
      // `autoSingleSide === false` 时宽屏 ≥lg 两列、展开态横跨整行。
      className={cn(
        "relative mx-auto w-full px-4 sm:px-5 lg:px-0 md:max-w-[42rem]",
        autoSingleSide === false
          ? "max-w-[56rem] lg:max-w-[56rem]"
          : "max-w-[50rem] lg:max-w-[50rem]",
      )}
    >

      {sections.map((section) => {
        const dateStuck = stuckDateKeys.includes(section.key);
        return (
        /* 每段一层容器 = sticky 的作用域：本段滚完，日期行被段底边推走，下一段接替 */
        <div
          key={section.key}
          data-timeline-section={section.key}
          className={cn(
            "relative grid grid-cols-1 items-start gap-3 pt-1",
            autoSingleSide === false && "lg:grid-cols-2 lg:gap-3",
          )}
        >
          {/* 日期分隔行（用户 9-24 要吸顶 / 9-25 居中胶囊 → 2423cda 全宽条 → 2026-09-25
              复验后按用户「要最早那版：纯一行文字、无底色、无分隔线」回到 2423cda 之前那版）：
              只有一行文字（solid `bg-background` 小 pill 保住字底、无描边无投影），
              **非吸顶时**不加底条、不加分隔线、不加模糊 —— 保留 `sticky top-0` 吸顶；
              33-2（用户 2026-09-26）：「只有吸顶才会出现那个样式」⇒ 只有正吸顶的那条（`dateStuck`）
              才带上浮起样式，滚过去立刻还原。样式本身按用户二次校正取 **a96896d 那版胶囊**
              （见下面 span 上的分支），不是全宽背衬。
              文字位置与胶囊前一致 —— 单栏左对齐到卡片列左缘（时间列 86px 之后）、交替布局居中。
              仍是段内 sticky（本段滚完被段底推走，下一段接替），只有当前吸顶的那条会浮起。 */}
          <div
            data-timeline-date={section.label}
            data-timeline-date-stuck={dateStuck ? "true" : "false"}
            className={cn(
              "sticky top-0 z-10 col-span-full flex items-baseline gap-2 pb-2.5 pt-4 pointer-events-none transition-colors duration-200",
              dateStuck && "bg-card/95 backdrop-blur-sm",
            )}
          >
            {/* 34-2（用户 2026-09-26 二次校正）：「不是这个吸顶样式，是之前的胶囊悬浮吸顶样式」
                ⇒ 负吸顶那条的文字胶囊本身变成 a96896d 那版浮起胶囊
                （圆角 + 描边 + 95% 底 + 模糊 + 投影）；非吸顶仍是同一颗无描边无投影的素胶囊。
                位置按用户先前锁定「回到条目标题上方」不变（单栏贴卡片列左缘 / 交替居中），
                胶囊那版的 `mx-auto` 居中他当时否过；`top-2` 也没跟过来（吸顶瞬间不跳 8px）。 */}
            <span
              className={cn(
                "text-[13px] font-semibold tracking-tight text-foreground/80 transition-[background-color,box-shadow,border-color] duration-200 ease-[var(--ease-ios)]",
                dateStuck &&
                  "rounded-full border border-border/60 bg-background/95 px-2.5 py-1 shadow-nf backdrop-blur-sm",
              )}
            >
              {section.label}
            </span>
          </div>

          {section.rows.map((row) => {
        if (row.kind === "cluster") {
          const clusterExpanded = expandedClusters.has(row.key);
          const cluster = (
            <TimelineClusterCard
              count={row.count}
              feeds={row.entries.map(
                (entry) => feeds.get(entry.feedId)?.title ?? t("entry.unknown_feed"),
              )}
              expanded={clusterExpanded}
              onToggle={() => toggleCluster(row.key)}
            />
          );
          return (
            /* 58-2：折叠簇里的条目没有自己的 DOM 节点，把 id 挂到簇行上，交给 useScrollMarkRead
               按「多 id 目标」处理（看到簇、再滚出顶部 → 整簇标已读）。展开后各自渲染 [data-entry-id]，
               此时不能再挂这个属性。 */
            <div
              key={row.key}
              data-timeline-row="cluster"
              data-cluster-entry-ids={
                clusterExpanded
                  ? undefined
                  : row.entries.map((entry) => entry.id).join(",")
              }
              className="min-w-0"
            >
              {cluster}
            </div>
          );
        }

        const entry = row.entry;
        const card = (
          <SelectableEntryRow entry={entry} checkboxClassName="ml-1 mt-3">
            {renderEntryCard(row)}
          </SelectableEntryRow>
        );

        const isOpen =
          !hoverMode &&
          (expandedEntries.has(entry.id) || entry.id === selectedEntryId);
        return (
          <div
            key={row.key}
            data-timeline-row={row.node}
            className={cn("min-w-0", autoSingleSide === false && isOpen && "lg:col-span-2")}
          >
            {card}
          </div>
        );
          })}
        </div>
        );
      })}
      {/* 悬停正文浮块 —— hoverMode 下常挂（无 key、不卸载）：换条目只换 entry，
          无悬停时 entry=null + visible=false 藏起（scale 0 + 透明 + 点穿） */}
      {hoverMode
        ? (() => {
            const hoverEntry = hoverAnchor
              ? (entries.find((item) => item.id === hoverAnchor.id) ?? null)
              : null;
            return (
              <NotificationBodyPreview
                entry={hoverEntry}
                visible={hoverEntry !== null}
                anchor={
                  hoverAnchor
                    ? {
                        x: hoverAnchor.x,
                        y: hoverAnchor.y,
                        cardTop: hoverAnchor.cardTop,
                        cardBottom: hoverAnchor.cardBottom,
                      }
                    : { x: 0, y: 0, cardTop: null, cardBottom: null }
                }
                feedName={
                  hoverEntry
                    ? (feeds.get(hoverEntry.feedId)?.title ??
                      t("entry.unknown_feed"))
                    : ""
                }
                feed={hoverEntry ? feeds.get(hoverEntry.feedId) : undefined}
                autoTranslate={autoTranslate}
                targetLanguage={targetLanguage}
                onMouseEnter={cancelHoverClose}
                onMouseLeave={scheduleHoverClose}
              />
            );
          })()
        : null}
    </div>
  );
}
