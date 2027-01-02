import { useTranslation } from "react-i18next";
import type { ReactNode } from "react";
import { Star } from "lucide-react";
import { cn } from "@/lib/utils";
import { MarqueeText } from "@/components/ui/marquee-text";
import { ContentTypeBadge } from "@/components/ui/content-type-badge";
import { EntryRuleBadge } from "@/components/entry-list/EntryRuleBadge";
import { useEntrySourceJump } from "@/components/entry-list/entry-source-jump";
import { useFeedBadgeViewInStack } from "@/hooks/useFeedBadgeViewInStack";
import { EntryReasonChips } from "@/components/entry-list/EntryReasonChips";
import {
  EntryFeedbackButtons,
  entryFeedbackHoverClass,
} from "@/components/entry-list/EntryFeedbackButtons";
import { EntryListPluginActions } from "@/components/entry-list/EntryListPluginActions";
import type { Entry, Feed } from "@/types/api";

/**
 * 推荐视图混排流里六类卡片（文章 / 社媒 / 视频 / 播客 / 通知 / 图片）共用的统一顶行。
 *
 * 桌面（≥ sm）与移动（< sm）同构：
 *   左侧 `[data-entry-source-main]`：
 *     订阅名 →（星标 / 静音徽章）→ 视图标签（文章 / 社媒 / 视频 / 播客 / 通知 / 图片）
 *     → 画像 / 推荐理由 chips；放不下时在左侧区域内折行。
 *   - 视图标签：桌面端图标 + 文字；移动端只显示图标（不显示「文章」「社交媒体」等文字，
 *     aria-label / title 补文字），位置不变（仍在订阅名 / 星标 / 静音之后、chips 之前）。
 *   右侧 `[data-entry-source-meta]`：
 *     感兴趣 / 不感兴趣（紧凑档）+ 时间，`ml-auto` 贴右，时间最右。
 *   桌面端反馈不再跟在 chips 之后放在左侧，而是和移动端一致放在时间左边、同属右侧组。
 *
 * 实现：外框是一个 flex；左侧分组 `flex-1 flex-wrap`（放不下在左侧折行），右侧分组
 * `ml-auto shrink-0` 贴右。订阅名用 `min-w-0 shrink`（不设 flex-1）：短名时与后面内容贴在一起，
 * 长名时先压缩自己走跑马灯，不把整行撑破。
 *
 * 只服务推荐视图；原生各视图的来源行仍是各自原有实现，不经过这里。
 */
interface RecommendSourceRowProps {
  entry: Entry;
  feed?: Feed;
  isUnread: boolean;
  /** 顶行右端的时间文案（已格式化）；空则不渲染 */
  timeLabel?: string | null;
  /** 时间节点的 data 属性：普通条目用 `data-entry-time`，通知保留 `data-timeline-time` */
  timeDataAttr?: "data-entry-time" | "data-timeline-time";
  /** 是否显示视图标签（文章 / 社媒 / 视频 / 播客 / 通知 / 图片） */
  showContentTypeBadge?: boolean;
  /** 是否显示画像 / 推荐理由 chips（随条目 `reasons` 下发；没有理由时不渲染） */
  showReasonChips?: boolean;
  /** 是否显示「感兴趣 / 不感兴趣」反馈按钮；默认显示（推荐流卡片可整体关闭） */
  showFeedback?: boolean;
  /** 顶行右端是否挂插件行内动作（entry.list.actions）；默认关闭，避免与文章 / 社媒卡自带动作组重复 */
  showPluginActions?: boolean;
  /** 顶行最左侧的引导元素（仅「顶行放进图片右侧」预览模式用来放 20px 订阅头像） */
  leading?: ReactNode;
  onSelectFeedFromEntry?: (feedId: string) => void;
}

export function RecommendSourceRow({
  entry,
  feed,
  isUnread,
  timeLabel,
  timeDataAttr = "data-entry-time",
  showContentTypeBadge = true,
  showReasonChips = true,
  showFeedback = true,
  showPluginActions = false,
  leading,
  onSelectFeedFromEntry,
}: RecommendSourceRowProps) {
  const { t } = useTranslation();
  const { sourceProps } = useEntrySourceJump(feed, onSelectFeedFromEntry);
  const viewBadgeInStack = useFeedBadgeViewInStack(
    feed?.iconBadgeOverrides,
    "entry",
    showContentTypeBadge && Boolean(feed),
  );
  const showTextPill = showContentTypeBadge && !viewBadgeInStack;
  const displayFeedName = feed?.title || t("entry.unknown_feed");
  const hasReasonChips =
    showReasonChips && Boolean(entry.reasons && entry.reasons.length > 0);

  return (
    <div
      data-entry-source-row=""
      className={cn(
        // ⚠️ 这一行不要加 overflow-hidden：未读角标（UnreadIndicator）要压在左侧 20px 图标左上角、
        // 有外露部分。文字溢出由 MarqueeText 自己兜，理由 chips 在左组内折行。
        "flex min-h-5 min-w-0 items-start gap-x-1.5 text-[11.5px] sm:text-xs",
        isUnread ? "text-muted-foreground" : "text-muted-foreground/70",
      )}
    >
      {/* 左侧组：订阅名 + 星标 / 静音 + 视图标签（移动端仅图标）+ 画像 / 推荐理由 chips。
          放不下时在左侧区域内折行，不把右侧的反馈 / 时间挤走。 */}
      <div
        data-entry-source-main=""
        className="flex min-h-5 min-w-0 flex-1 flex-wrap items-center gap-x-1.5 gap-y-1"
      >
        {leading && <span className="shrink-0 self-start">{leading}</span>}
        <MarqueeText
          text={displayFeedName}
          {...sourceProps}
          className={cn(
            "min-w-0 max-w-full shrink font-bold",
            sourceProps?.className,
          )}
        />
        {entry.starred && (
          <Star
            className="size-3.5 shrink-0 text-amber-500"
            aria-hidden="true"
            data-entry-starred-badge=""
          />
        )}
        {entry.muted && (
          <EntryRuleBadge kind="muted" filterId={entry.filterId} />
        )}
        {showTextPill && (
          /* 移动端只留图标（aria-label / title 补文字），桌面端仍是图标 + 文字；位置在订阅名之后、chips 之前 */
          <ContentTypeBadge
            type={feed?.type ?? "article"}
            iconOnlyOnMobile
          />
        )}
        {hasReasonChips && (
          <EntryReasonChips
            reasons={entry.reasons}
            className="min-w-0 max-w-full"
          />
        )}
      </div>
      {/* 右侧组：感兴趣 / 不感兴趣 + 时间，桌面与移动端一致紧挨着贴右、时间最右。 */}
      <div
        data-entry-source-meta=""
        className="ml-auto flex min-h-5 shrink-0 items-center gap-x-1.5"
      >
        {showFeedback && (
          <EntryFeedbackButtons
            entry={entry}
            size="sm"
            className={entryFeedbackHoverClass}
          />
        )}
        {showPluginActions && <EntryListPluginActions entry={entry} />}
        {timeLabel && (
          <span
            {...(timeDataAttr === "data-timeline-time"
              ? { "data-timeline-time": "" }
              : { "data-entry-time": "" })}
            className="flex min-h-5 shrink-0 items-center whitespace-nowrap pl-1 tabular-nums"
          >
            {timeLabel}
          </span>
        )}
      </div>
    </div>
  );
}
