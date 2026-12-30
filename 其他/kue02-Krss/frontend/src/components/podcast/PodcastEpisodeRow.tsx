import { memo, useCallback, useMemo, useState } from "react";
import { useTranslation } from "react-i18next";
import { Captions, Check, ListChecks, ListPlus, Pause, Play } from "lucide-react";
import { Button, Slider } from "@heroui/react";
import { cn } from "@/lib/utils";
import { apiUrl } from "@/lib/server-url";
import { useAuthedImageUrl } from "@/lib/use-authed-image";
import { getProxiedImageUrl } from "@/lib/image-proxy";
import { formatRelativeTime } from "@/lib/date-utils";
import { stripHtml } from "@/lib/html-utils";
import { useFeedBadgeViewInStack } from "@/hooks/useFeedBadgeViewInStack";
import { FeedIconBadges } from "@/components/feed/FeedIconBadges";
import { HeadphonesIcon } from "@/components/ui/icons";
import {
  ContextMenu,
  ContextMenuTrigger,
} from "@/components/ui/context-menu";
import { useFeedMenuActions } from "@/hooks/useFeedMenuActions";
import { EntryContextMenuContent } from "@/components/entry-list/EntryListItem";
import {
  EntryFeedbackButtons,
  entryFeedbackHoverClass,
} from "@/components/entry-list/EntryFeedbackButtons";
import { EntryReasonChips } from "@/components/entry-list/EntryReasonChips";
import { EntryBriefLine } from "@/components/entry-list/EntryBriefLine";
import { ContentTypeBadge } from "@/components/ui/content-type-badge";
import { useIsR18 } from "@/hooks/useIsR18";
import { R18Blur } from "@/components/r18/R18Blur";
import { useMobileLongPress } from "@/hooks/useMobileLongPress";
import { formatDuration } from "@/components/video/video-duration";
import { showToast } from "@/stores/toast-store";
import {
  isPodcastCompleted,
  usePodcastPlayerStore,
} from "@/stores/podcast-player-store";
import { RecommendAvatarCard } from "@/components/recommend/RecommendAvatarCard";
import type { Entry, Feed } from "@/types/api";

interface PodcastEpisodeRowProps {
  entry: Entry;
  feed?: Feed;
  /** 已听秒数 / 总时长（无进度时传 undefined 不画进度条） */
  progress?: { position: number; duration: number; completed?: boolean };
  onOpen: (entryId: string) => void;
  /** 点右侧播放钮；试看（添加订阅页）不传则不渲染播放按钮 */
  onPlay?: (entry: Entry, feed?: Feed) => void;
  onSelectFeedFromEntry?: (feedId: string) => void;
  isMobile?: boolean;
  onMarkAboveEntry?: (entryId: string) => void;
  onLongPress?: (entry: Entry, point: { x: number; y: number }) => void;
  /** 试看态：整行不可交互、不弹右键菜单 */
  preview?: boolean;
  /** 推荐视图：在元信息行显示所属视图/类型标签（普通播客视图不显示） */
  showContentTypeBadge?: boolean;
  /**
   * 推荐视图混排：头像左列外壳（与推荐流文章卡 / 社媒卡同构——左列 20px 订阅图标，
   * 右列顶行订阅名 + 日期，封面 / 标题 / 简介 / 播放操作全部排在头像右侧）。
   * 原生播客视图不传，保持原卡片形态。
   */
  avatarAside?: boolean;
  /** 预览开关：推荐视图里把头像 + 订阅栏 + 一句话摘要移到封面右侧（图左文右整行） */
  mediaInlineHeader?: boolean;
  /** 推荐视图头像未读数（「未读数」未读样式用） */
  feedUnreadCount?: number;
}

function episodeDescription(entry: Entry): string {
  const raw = entry.content ?? entry.readableContent ?? "";
  const text = stripHtml(raw).replace(/\s+/g, " ").trim();
  if (!text) return "";
  return text.length > 160 ? `${text.slice(0, 160).trimEnd()}…` : text;
}

/**
 * 播客单集行（issue #13）：左 88px 封面 + 标题/节目名·时间·时长/一行简介 +
 * 右侧「加入队列 + 播放」同排居中对齐 + 底部已播进度条。
 * 时长不再挂在播放钮下方（会让右侧操作区一高一低），统一收进元信息行。
 *
 * 推荐视图混排传 `avatarAside`：改为头像左列外壳，顶行 = 订阅名 + 日期，
 * 内容列内封面（64px）+ 标题 / 时长·字幕 / 摘要 / 类型徽标·理由·反馈 / 简介 / 进度，
 * 队列与播放钮原样收进内容列最右的竖排按钮列。
 */
export const PodcastEpisodeRow = memo(function PodcastEpisodeRow({
  entry,
  feed,
  progress,
  onOpen,
  onPlay,
  onSelectFeedFromEntry,
  isMobile = false,
  onMarkAboveEntry,
  onLongPress,
  preview = false,
  showContentTypeBadge = false,
  avatarAside = false,
  mediaInlineHeader = false,
  feedUnreadCount,
}: PodcastEpisodeRowProps) {
  const { t } = useTranslation();
  const [thumbError, setThumbError] = useState(false);
  const [iconError, setIconError] = useState(false);
  const r18 = useIsR18(entry.feedId);
  const feedMenu = useFeedMenuActions();
  const longPress = useMobileLongPress(
    isMobile && !preview,
    onLongPress ? (point) => onLongPress(entry, point) : undefined,
    { allowButtonRoot: true },
  );
  const feedMenuFolders = useMemo(
    () =>
      feed
        ? (feedMenu.folders ?? []).filter((folder) => folder.type === feed.type)
        : [],
    [feed, feedMenu.folders],
  );

  const track = usePodcastPlayerStore((s) => s.track);
  const playing = usePodcastPlayerStore((s) => s.playing);
  const toggleQueue = usePodcastPlayerStore((s) => s.toggleQueue);
  const seek = usePodcastPlayerStore((s) => s.seek);
  const inQueue = usePodcastPlayerStore((s) =>
    s.queue.some((item) => item.entryId === entry.id),
  );
  const isCurrent = track?.entryId === entry.id;
  const isPlayingThis = isCurrent && playing;
  // 当前这一集直接订阅播放器里的实时进度（只让这一行重渲染）：
  // 否则退出详情回到列表时，行内进度要等下一次 10 秒落盘才出现。
  const livePosition = usePodcastPlayerStore((s) =>
    s.track?.entryId === entry.id ? s.currentTime : null,
  );
  const liveDuration = usePodcastPlayerStore((s) =>
    s.track?.entryId === entry.id ? s.duration : 0,
  );

  const coverSource = entry.thumbnailUrl
    ? getProxiedImageUrl(entry.thumbnailUrl, entry.url ?? undefined)
    : undefined;
  const authedCover = useAuthedImageUrl(coverSource);

  const title = entry.title?.trim() || t("podcast.title");
  const description = useMemo(() => episodeDescription(entry), [entry]);
  const durationLabel = formatDuration(entry.durationSeconds);
  const relativeTime = entry.publishedAt
    ? formatRelativeTime(entry.publishedAt, t)
    : "";
  const hasMeta = Boolean(
    feed?.title ||
      relativeTime ||
      durationLabel ||
      entry.hasTranscript,
  );

  const { position, total, completed } = useMemo(() => {
    const savedDuration = progress?.duration ?? 0;
    const totalDuration =
      (liveDuration > 0 ? liveDuration : savedDuration) ||
      (entry.durationSeconds ?? 0);
    const savedCompleted = Boolean(progress?.completed);
    if (livePosition !== null) {
      const liveCompleted = isPodcastCompleted(livePosition, totalDuration);
      return {
        position: livePosition,
        total: totalDuration,
        completed: liveCompleted || (livePosition <= 0 && savedCompleted),
      };
    }
    return {
      position: progress?.position ?? 0,
      total: totalDuration,
      completed: savedCompleted,
    };
  }, [progress, entry.durationSeconds, livePosition, liveDuration]);
  const progressPercent =
    total > 0 ? Math.max(0, Math.min(100, (position / total) * 100)) : 0;
  // 当前集即使刚开始 0:00 也显示可拖动的起止时间；其余集只在有进度/听完时显示静态进度
  const showProgress =
    total > 0 && (isCurrent || completed || position > 0);
  const progressMax = Math.max(total, 1);
  const progressValue = Math.max(0, Math.min(position, progressMax));

  const handleOpen = useCallback(() => {
    if (preview) return;
    if (longPress.consumeClick()) return;
    onOpen(entry.id);
  }, [onOpen, entry.id, longPress, preview]);

  const handleFeedClick = useCallback(
    (event: React.MouseEvent) => {
      event.stopPropagation();
      if (!feed || !onSelectFeedFromEntry) return;
      onSelectFeedFromEntry(feed.id);
    },
    [feed, onSelectFeedFromEntry],
  );
  const avatarJump =
    feed && onSelectFeedFromEntry ? () => onSelectFeedFromEntry(feed.id) : undefined;
  const viewBadgeInEntryStack = useFeedBadgeViewInStack(
    feed?.iconBadgeOverrides,
    "entry",
    showContentTypeBadge && Boolean(feed),
  );

  const handleQueueClick = useCallback(() => {
    if (preview) return;
    const result = toggleQueue(entry, feed);
    if (result === "added") showToast(t("podcast.added_to_queue"));
    else if (result === "removed") showToast(t("podcast.removed_from_queue"));
  }, [entry, feed, preview, t, toggleQueue]);

  const coverNode = (
    <div
      className={cn(
        "relative shrink-0 overflow-hidden rounded-xl bg-secondary",
        avatarAside ? "size-[64px]" : "size-[72px] sm:size-[88px]",
      )}
    >
      {authedCover && !thumbError ? (
        <img
          src={authedCover}
          alt=""
          className="size-full object-cover"
          loading="lazy"
          decoding="async"
          onError={() => setThumbError(true)}
        />
      ) : feed?.iconPath && !iconError ? (
        <img
          src={apiUrl(`/icons/${feed.iconPath}`)}
          alt=""
          className="size-full object-cover"
          loading="lazy"
          decoding="async"
          onError={() => setIconError(true)}
        />
      ) : (
        <span className="flex size-full items-center justify-center text-muted-foreground/45">
          <HeadphonesIcon className="size-8" />
        </span>
      )}
    </div>
  );

  const transcriptBadge = entry.hasTranscript ? (
    <span
      role="img"
      aria-label={t("podcast.has_transcript")}
      title={t("podcast.has_transcript")}
      className="inline-flex shrink-0 items-center text-primary/80"
      data-testid="podcast-transcript-badge"
    >
      <Captions className="size-3.5" aria-hidden="true" />
    </span>
  ) : null;

  const progressNode = showProgress && isCurrent ? (
    <div
      className="mt-1.5 min-w-0 cursor-default"
      onClick={(event) => event.stopPropagation()}
      onTouchStart={(event) => event.stopPropagation()}
    >
      <Slider
        className="min-w-0 gap-0"
        style={{ gridTemplateRows: "0 auto" }}
        minValue={0}
        maxValue={progressMax}
        step={1}
        value={progressValue}
        aria-label={t("podcast.episode_progress")}
        onChange={(next) => {
          const value = Array.isArray(next) ? next[0] : next;
          if (typeof value === "number") seek(value);
        }}
      >
        <Slider.Track className="h-4 border-x-0 bg-transparent">
          <span
            aria-hidden="true"
            className="pointer-events-none absolute inset-x-0 top-1/2 h-1 -translate-y-1/2 rounded-full bg-secondary"
          />
          <Slider.Fill className="top-1/2 h-1 -translate-y-1/2 rounded-full bg-primary" />
          <Slider.Thumb className="top-1/2 size-3 rounded-full border border-primary/30 bg-background shadow-sm [&::after]:hidden" />
        </Slider.Track>
      </Slider>
      <div className="mt-0.5 flex items-center justify-between text-[11px] leading-none tabular-nums text-muted-foreground">
        <span>{formatDuration(position) ?? "0:00"}</span>
        <span>{formatDuration(total) ?? "--:--"}</span>
      </div>
    </div>
  ) : showProgress ? (
    <div className="mt-2.5 flex items-center gap-2.5">
      <div className="h-1 min-w-0 flex-1 overflow-hidden rounded-full bg-secondary">
        <div
          className={cn(
            "h-full rounded-full transition-[width] duration-300",
            completed ? "bg-primary/55" : "bg-primary",
          )}
          style={{
            width: `${completed ? 100 : progressPercent}%`,
          }}
        />
      </div>
      <span className="flex shrink-0 items-center gap-1 text-[11px] tabular-nums text-muted-foreground">
        {completed ? (
          <>
            <Check className="size-3" />
            {t("podcast.completed")}
          </>
        ) : (
          t("podcast.progress", {
            time: formatDuration(position) ?? "0:00",
          })
        )}
      </span>
    </div>
  ) : null;

  // 右侧操作列：加入队列 + 播放钮（头像左列形态下原样收进内容列最右，竖排）
  const actionButtons = onPlay ? (
    <div
      className={cn(
        "flex shrink-0 items-center",
        avatarAside ? "flex-col gap-0.5" : "gap-1.5 sm:gap-2",
      )}
    >
      {entry.enclosureUrl && (
        <Button
          isIconOnly
          size="sm"
          variant="ghost"
          aria-label={
            inQueue
              ? t("podcast.remove_from_queue")
              : t("podcast.add_to_queue")
          }
          className={cn(
            "rounded-full text-muted-foreground",
            avatarAside ? "size-8" : "size-9",
            inQueue && "bg-primary/10 text-primary",
          )}
          onPress={handleQueueClick}
          onClick={(event) => event.stopPropagation()}
        >
          {inQueue ? (
            <ListChecks className="size-4" />
          ) : (
            <ListPlus className="size-4" />
          )}
        </Button>
      )}
      <Button
        isIconOnly
        size="sm"
        variant={isPlayingThis ? "primary" : "secondary"}
        aria-label={
          isPlayingThis ? t("podcast.pause") : t("podcast.play_episode")
        }
        className={cn("rounded-full", avatarAside ? "size-9" : "size-10")}
        onPress={() => {
          if (preview) return;
          onPlay(entry, feed ?? undefined);
        }}
        onClick={(event) => event.stopPropagation()}
      >
        {isPlayingThis ? (
          <Pause className="size-4 fill-current" />
        ) : (
          <Play className="size-4 fill-current" />
        )}
      </Button>
    </div>
  ) : null;

  const contextMenuMount = (node: React.ReactNode) => {
    if (preview || isMobile) return node;
    return (
      <ContextMenu>
        <ContextMenuTrigger asChild>{node}</ContextMenuTrigger>
        <EntryContextMenuContent
          entry={entry}
          feed={feed}
          feedActions={feedMenu}
          feedFolders={feedMenuFolders}
          onMarkAbove={
            onMarkAboveEntry ? () => onMarkAboveEntry(entry.id) : undefined
          }
        />
      </ContextMenu>
    );
  };

  if (avatarAside) {
    // 推荐视图混排：头像左列外壳。顶行 = 订阅名 + 视图标签 + 理由 + 反馈 + 相对时间（贴右）；
    // 顶行下方先是一句话摘要（在标题上面），再往后内容列 = 左封面 64px + 右列（标题 / 时长·字幕徽章 / 简介 / 进度）；
    // 队列 + 播放钮原样收进内容列最右竖排按钮列。
    // mediaInlineHeader 预览：头像 + 顶行 + 一句话摘要都收进封面右侧，整张卡变成「图左、右侧全部文字」。
    const asideBody = (
      <div className="flex min-w-0 flex-1 items-start gap-2">
        <div className="flex min-w-0 flex-1 flex-col">
          <h3 className="line-clamp-2 min-w-0 text-[14.5px] font-semibold leading-snug text-foreground transition-colors group-hover:text-primary sm:text-[15px]">
            {title}
          </h3>
          {(durationLabel || entry.hasTranscript) && (
            <div className="mt-1 flex min-w-0 items-center gap-1.5 text-xs text-muted-foreground">
              {durationLabel && (
                <span className="shrink-0 tabular-nums">{durationLabel}</span>
              )}
              {durationLabel && entry.hasTranscript && (
                <span aria-hidden="true">·</span>
              )}
              {transcriptBadge}
            </div>
          )}
          {description && (
            <p className="mt-1.5 line-clamp-1 text-[13px] leading-relaxed text-muted-foreground/85">
              {description}
            </p>
          )}
          {progressNode}
        </div>
        {actionButtons}
      </div>
    );
    const asideCard = (
      <RecommendAvatarCard
        entry={entry}
        feed={feed}
        feedUnreadCount={feedUnreadCount}
        isUnread={!entry.read}
        highlighted={isCurrent}
        onSelectFeedFromEntry={onSelectFeedFromEntry}
        timeLabel={relativeTime || null}
        showContentTypeBadge={showContentTypeBadge}
        inlineHeader={mediaInlineHeader}
        mediaSlot={
          mediaInlineHeader ? (
            <R18Blur active={r18}>{coverNode}</R18Blur>
          ) : undefined
        }
        rootProps={{
          ...longPress.touchHandlers,
          "data-entry-card": "",
          "data-long-press-root": "",
          "data-pull-row": "",
          "data-testid": "podcast-episode-row",
          onClick: handleOpen,
        }}
      >
        {mediaInlineHeader ? (
          <div className="mt-1.5 min-w-0">
            <R18Blur active={r18}>{asideBody}</R18Blur>
          </div>
        ) : (
          <R18Blur active={r18}>
            <div className="mt-1.5 flex gap-2.5">
              {coverNode}
              {asideBody}
            </div>
          </R18Blur>
        )}
      </RecommendAvatarCard>
    );
    return contextMenuMount(asideCard);
  }

  const card = (
    <div
      {...longPress.touchHandlers}
      data-entry-card
      data-entry-id={entry.id}
      data-long-press-root
      data-testid="podcast-episode-row"
      data-pull-row
      className={cn(
        "group flex cursor-pointer rounded-2xl border transition-shadow",
        "border-transparent bg-transparent",
        !isCurrent && "hover:bg-item-hover",
        "gap-3.5 p-3 sm:gap-4 sm:p-3.5",
        // 选中态跟当前集走（暂停 / 刷新恢复后也保留），不只是正在播时；
        // 透明样式下选中只保留边框，不铺白底与投影。
        isCurrent && "border-primary/35",
      )}
      onClick={handleOpen}
    >
      <R18Blur
        active={r18}
        className={cn(
          "flex flex-1 gap-3.5 sm:gap-4",
        )}
      >
        {/* 封面 88px（紧凑态 64px） */}
        {coverNode}

        {/* 文字区 */}
        <div className="flex min-w-0 flex-1 flex-col justify-center">
          <div className="flex items-start gap-1.5">
            {!entry.read && (
              <span
                className="mt-[7px] size-1.5 shrink-0 rounded-full bg-primary"
                aria-hidden="true"
              />
            )}
            <h3 className="line-clamp-2 min-w-0 flex-1 text-[15px] font-semibold leading-snug text-foreground transition-colors group-hover:text-primary">
              {title}
            </h3>
            <EntryFeedbackButtons
              entry={entry}
              className={cn("-mt-0.5 shrink-0", entryFeedbackHoverClass)}
            />
          </div>

          {hasMeta && (
            <div className="mt-1 flex min-w-0 items-center gap-1 text-xs text-muted-foreground sm:gap-1.5">
              {feed && (
                <FeedIconBadges
                  feed={feed}
                  placement="entry"
                  size={16}
                  contentType={feed.type ?? "podcast"}
                  showViewBadge={showContentTypeBadge}
                  avatarTitle={
                    feed.title ? t("entry.view_feed", { name: feed.title }) : undefined
                  }
                  onAvatarClick={avatarJump}
                  className="shrink-0"
                />
              )}
              {feed?.title &&
                (onSelectFeedFromEntry && !preview ? (
                  <button
                    type="button"
                    onClick={handleFeedClick}
                    className="min-w-0 max-w-[45%] truncate font-medium text-foreground/80 hover:text-primary"
                  >
                    {feed.title}
                  </button>
                ) : (
                  <span className="min-w-0 max-w-[45%] truncate font-medium text-foreground/80">
                    {feed.title}
                  </span>
                ))}
              {feed?.title && relativeTime && <span aria-hidden="true">·</span>}
              {relativeTime && (
                <span className="shrink-0 tabular-nums">{relativeTime}</span>
              )}
              {(feed?.title || relativeTime) && durationLabel && (
                <span aria-hidden="true">·</span>
              )}
              {durationLabel && (
                <span className="shrink-0 tabular-nums">{durationLabel}</span>
              )}
              {(feed?.title || relativeTime || durationLabel) &&
                entry.hasTranscript && <span aria-hidden="true">·</span>}
              {transcriptBadge}
            </div>
          )}

          <EntryBriefLine entryId={entry.id} dimmed={entry.read} />
          {/* 推荐视图混排：视图标签 + 推荐理由标签（画像行）；普通视图 reasons 为空、不渲染 */}
          {(showContentTypeBadge ||
            (entry.reasons && entry.reasons.length > 0)) && (
            <div className="mt-1 flex flex-wrap items-center gap-1.5">
              {showContentTypeBadge && !viewBadgeInEntryStack && (
                <ContentTypeBadge type={feed?.type ?? "podcast"} />
              )}
              <EntryReasonChips reasons={entry.reasons} />
            </div>
          )}

          {description && (
            <p className="mt-1.5 line-clamp-1 text-[13px] leading-relaxed text-muted-foreground/85">
              {description}
            </p>
          )}

          {progressNode}
        </div>
      </R18Blur>

      {/* 右侧：加入队列 + 播放钮（同一行、中心对齐；时长在元信息行） */}
      {actionButtons}
    </div>
  );

  return contextMenuMount(card);
});