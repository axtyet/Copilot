import { memo, useCallback, useEffect, useMemo, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { Play } from "lucide-react";
import { cn } from "@/lib/utils";
import { useAuthedImageUrl } from "@/lib/use-authed-image";
import { getProxiedImageUrl, toAbsoluteUrl } from "@/lib/image-proxy";
import { formatRelativeTime } from "@/lib/date-utils";
import { isDirectVideoUrl } from "@/lib/video-embed";
import { VideoIcon } from "@/components/ui/icons";
import { FeedIconBadges } from "@/components/feed/FeedIconBadges";
import {
  ContextMenu,
  ContextMenuTrigger,
} from "@/components/ui/context-menu";
import { useFeedMenuActions } from "@/hooks/useFeedMenuActions";
import { EntryContextMenuContent } from "@/components/entry-list/EntryListItem";
import { useEntrySourceJump } from "@/components/entry-list/entry-source-jump";
import { useFeedBadgeViewInStack } from "@/hooks/useFeedBadgeViewInStack";
import { useEntryCardDecoration } from "@/plugins/entry-card-decorations";
import { EntryCardBlur } from "@/components/entry-card/EntryCardBlur";
import { useMobileLongPress } from "@/hooks/useMobileLongPress";
import { useTranslationStore } from "@/stores/translation-store";
import { MachineTranslatedBadge } from "@/components/entry-list/machine-translated-badge";
import {
  EntryFeedbackButtons,
  entryFeedbackHoverClass,
} from "@/components/entry-list/EntryFeedbackButtons";
import { EntryReasonChips } from "@/components/entry-list/EntryReasonChips";
import { EntryBriefLine } from "@/components/entry-list/EntryBriefLine";
import { ContentTypeBadge } from "@/components/ui/content-type-badge";
import { RecommendAvatarCard } from "@/components/recommend/RecommendAvatarCard";
import { canHoverPreview, HOVER_DELAY_MS, startMutedPreview } from "./hover-preview";
import { formatDuration } from "./video-duration";
import type { Entry, Feed } from "@/types/api";

function youtubeVideoId(url: string | null | undefined): string | null {
  if (!url) return null;
  const match = url.match(
    /(?:youtube\.com\/(?:watch\?(?:[^#]*&)?v=|embed\/|shorts\/|live\/)|youtu\.be\/)([A-Za-z0-9_-]{11})/,
  );
  return match ? (match[1] ?? null) : null;
}

interface VideoCardProps {
  entry: Entry;
  feed?: Feed;
  onOpen: (entryId: string) => void;
  onSelectFeedFromEntry?: (feedId: string) => void;
  /** 手机档：右键菜单在移动端不启用（与信息流条目卡片一致） */
  isMobile?: boolean;
  /** 右键「标记上方为已读」（父级按当前网格顺序算上面有哪些） */
  onMarkAboveEntry?: (entryId: string) => void;
  /** 移动端长按（520ms）弹出操作面板；父级按触点位置渲染 MobileEntryActions */
  onLongPress?: (entry: Entry, point: { x: number; y: number }) => void;
  /** 目标语言（= ai.summary_language）：由列表统一取一次后下发，避免每张卡各查一次设置 */
  targetLanguage?: string;
  /** 卡片布局：grid = 多列缩略图墙（上缩略图下标题）；list = 横向列表（左缩略图右标题，每行一个）。 */
  layout?: "grid" | "list";
  /** 推荐视图：在来源行前显示所属视图/类型标签（普通视频视图不显示） */
  showContentTypeBadge?: boolean;
  /**
   * 推荐视图混排：头像左列外壳（与推荐流文章卡 / 社媒卡同构——左列 20px 订阅图标，
   * 右列顶行订阅名 + 日期，缩略图与文字全部排在头像右侧）。原生视频视图不传，保持原卡片形态。
   */
  avatarAside?: boolean;
  /** 预览开关：推荐视图里把头像 + 订阅栏 + 一句话摘要移到缩略图右侧（图左文右整行） */
  mediaInlineHeader?: boolean;
  /** 推荐视图头像未读数（「未读数」未读样式用） */
  feedUnreadCount?: number;
  /** 是否显示「感兴趣 / 不感兴趣」反馈按钮；默认显示（推荐流可整体关闭） */
  showFeedback?: boolean;
}

/**
 * 视频卡片：16:9 缩略图 + 时长角标（无时长不显示）+ 标题两行 + 频道 + 相对时间。
 *
 * 悬停预览采用「混合」策略：
 * - 直链视频（isDirectVideoUrl）→ 悬停约 120ms 后在原位挂 <video muted autoplay playsinline loop> 静音起播，
 *   移开即暂停并重置（卸载 video 元素天然重置）；
 * - bilibili / youtube 等 iframe 源 → 悬停只做缩略图微动效 + 播放键，**不挂 iframe、不自动播**。
 * 设备判定复用 canHoverPreview 同口径（hover:hover && pointer:fine && 非 prefers-reduced-motion）。
 *
 * 右键复用条目卡片同一套菜单（`EntryContextMenuContent`），与信息流/通知视图一致，不写第二份。
 */
export const VideoCard = memo(function VideoCard({
  entry,
  feed,
  onOpen,
  onSelectFeedFromEntry,
  isMobile = false,
  onMarkAboveEntry,
  onLongPress,
  targetLanguage = "zh-CN",
  layout = "grid",
  showContentTypeBadge = false,
  avatarAside = false,
  mediaInlineHeader = false,
  feedUnreadCount,
  showFeedback = true,
}: VideoCardProps) {
  const { t } = useTranslation();
  const isList = layout === "list";
  const feedMenu = useFeedMenuActions();
  const longPress = useMobileLongPress(
    isMobile,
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

  // 很多视频 RSS 不给缩略图（尤其 YouTube），按视频地址补一张封面，避免整墙灰块。
  const ytId = youtubeVideoId(entry.url);
  const thumbnailSource =
    entry.thumbnailUrl ||
    (ytId ? `https://i.ytimg.com/vi/${ytId}/hqdefault.jpg` : undefined);
  const authedThumbnail = useAuthedImageUrl(
    thumbnailSource
      ? getProxiedImageUrl(thumbnailSource, entry.url ?? undefined)
      : undefined,
  );

  const isDirect = Boolean(entry.url && isDirectVideoUrl(entry.url));
  const directSrc = entry.url
    ? toAbsoluteUrl(entry.url, entry.url) ?? undefined
    : undefined;
  const duration = formatDuration(entry.durationSeconds);

  // 设备能力只在首次渲染判定一次（matchMedia 结果在同一次会话内稳定）。
  const [hoverEnabled] = useState(() => canHoverPreview());
  // 卡片装饰：只有明确 clear 才允许悬停预览；unknown（状态未取回）与 blur 都停用，避免提前加载/播放。
  const decor = useEntryCardDecoration(entry.id);
  const previewEnabled = hoverEnabled && isDirect && Boolean(directSrc) && decor === "clear";
  const [previewing, setPreviewing] = useState(false);
  const videoRef = useRef<HTMLVideoElement>(null);
  const timerRef = useRef<number | null>(null);

  useEffect(() => {
    if (previewing) {
      startMutedPreview(videoRef.current);
    }
  }, [previewing]);

  useEffect(
    () => () => {
      if (timerRef.current !== null) {
        window.clearTimeout(timerRef.current);
      }
    },
    [],
  );

  const handleEnter = useCallback(() => {
    if (!previewEnabled) return;
    if (timerRef.current !== null) window.clearTimeout(timerRef.current);
    timerRef.current = window.setTimeout(
      () => setPreviewing(true),
      HOVER_DELAY_MS,
    );
  }, [previewEnabled]);

  const handleLeave = useCallback(() => {
    if (timerRef.current !== null) {
      window.clearTimeout(timerRef.current);
      timerRef.current = null;
    }
    setPreviewing(false);
  }, []);

  const [thumbError, setThumbError] = useState(false);
  const { sourceProps } = useEntrySourceJump(feed, onSelectFeedFromEntry);
  const avatarJump =
    feed && onSelectFeedFromEntry ? () => onSelectFeedFromEntry(feed.id) : undefined;
  const viewBadgeInEntryStack = useFeedBadgeViewInStack(
    feed?.iconBadgeOverrides,
    "entry",
    showContentTypeBadge && Boolean(feed),
  );

  const publishedAt = entry.publishedAt
    ? formatRelativeTime(entry.publishedAt, t)
    : null;
  /**
   * #8：列表卡片显示译文标题。
   *
   * 读法与信息流卡片（`EntryListItem.tsx`）一致：直接读 store，不按 autoTranslate 现算门 ——
   * 正文页手动翻译也会写进 store，列表要能立刻看到；关掉订阅自动翻译时
   * `getTranslation` 因 `disabled` 返回 undefined，所以不会把用户不想要的译文顶上来。
   */
  const translation = useTranslationStore((state) =>
    targetLanguage
      ? (state.getTranslation(entry.id, targetLanguage) ??
        state.getTranslation(entry.id, targetLanguage, true))
      : undefined,
  );
  const translationStatus = useTranslationStore((state) =>
    state.getStatus(entry.id, targetLanguage),
  );
  const summaryStatus = translationStatus?.summary;
  // 只有真的拿到译文才显示 done（后端 status=done 但内容还没进 store 时不挂徽章，
  // 否则会出现「标题是原文却标着机器翻译」）；翻译中/失败不需要内容也能提示。
  const translatedTitle = translation?.title?.trim();
  const titleBadgeState = translatedTitle
    ? "done"
    : (summaryStatus?.state ?? null);
  const displayTitle =
    translatedTitle || entry.title?.trim() || t("video.open_video");
  const handleOpen = useCallback(() => {
    if (longPress.consumeClick()) return;
    onOpen(entry.id);
  }, [onOpen, entry.id, longPress]);
  // 内层按钮点击时阻止冒泡到卡片根 onClick，避免同一张卡被触发两次 onOpen。
  const handleButtonOpen = useCallback(
    (event: React.MouseEvent) => {
      event.stopPropagation();
      if (longPress.consumeClick()) return;
      onOpen(entry.id);
    },
    [onOpen, entry.id, longPress],
  );

  // 缩略图与标题行在两种卡片形态（原生 / 推荐视图头像左列）里共用同一份实现
  const thumbnail = (
    <button
      type="button"
      data-long-press-root
      onClick={handleButtonOpen}
      aria-label={displayTitle}
      className={cn(
        "relative block aspect-video overflow-hidden bg-muted text-left",
        // 推荐视图（avatarSide）与原生列表一致：左图右文（标题 + 一句话摘要）
        isList || avatarAside
          ? "w-32 shrink-0 self-start rounded-lg sm:w-40"
          : "w-full",
      )}
    >
      {previewing && directSrc ? (
        <video
          ref={videoRef}
          className="size-full object-cover"
          src={directSrc}
          poster={authedThumbnail}
          muted
          loop
          playsInline
          autoPlay
          preload="metadata"
          data-testid="video-card-preview"
        />
      ) : authedThumbnail && !thumbError ? (
        <img
          src={authedThumbnail}
          alt={entry.title ?? ""}
          className="size-full object-cover transition-transform duration-300 ease-out group-hover:scale-[1.03]"
          loading="lazy"
          onError={() => setThumbError(true)}
        />
      ) : (
        <span className="flex size-full items-center justify-center text-muted-foreground/40">
          <VideoIcon className="size-10" />
        </span>
      )}

      {/* 播放键：直链非预览态 / iframe 源都显示（iframe 源悬停只微动效 + 播放键）。 */}
      {!previewing && (
        <span className="pointer-events-none absolute inset-0 flex items-center justify-center">
          <span
            className={cn(
              "flex items-center justify-center rounded-full bg-black/45 text-white shadow-lg backdrop-blur-sm transition-transform duration-200 group-hover:scale-110",
              isList || avatarAside ? "size-9" : "size-12",
            )}
          >
            <Play
              className={cn(
                "ml-0.5 fill-white text-white",
                isList || avatarAside ? "size-4" : "size-6",
              )}
            />
          </span>
        </span>
      )}

      {duration && (
        <span className="pointer-events-none absolute bottom-1.5 right-1.5 rounded bg-black/70 px-1 py-0.5 text-[11px] font-medium leading-none tabular-nums text-white">
          {duration}
        </span>
      )}
    </button>
  );

  // 标题 + 机器翻译标记同一行：徽章 shrink-0，标题吃掉剩余宽度，长标题不挤掉徽章
  const titleRow = (
    <div className="flex items-start gap-1">
      <button
        type="button"
        data-long-press-root
        onClick={handleButtonOpen}
        className={cn(
          "line-clamp-2 min-w-0 flex-1 text-left text-foreground hover:text-primary",
          avatarAside
            ? "text-[14.5px] font-semibold leading-[1.42] tracking-[-0.008em] sm:text-[15px]"
            : "text-sm font-medium leading-snug",
        )}
      >
        {displayTitle}
      </button>
      {titleBadgeState && (
        <MachineTranslatedBadge
          state={titleBadgeState}
          error={summaryStatus?.error}
          service={summaryStatus?.service}
          provider={summaryStatus?.provider}
          model={summaryStatus?.model}
          variant="summary"
          className="mt-0.5"
        />
      )}
    </div>
  );

  if (avatarAside) {
    // 推荐视图混排：头像左列外壳；一句话摘要在标题上面（推荐外壳统一渲染），内容列固定左图右文（缩略图在左，标题在右）
    return (
      <ContextMenu>
        <ContextMenuTrigger asChild disabled={isMobile}>
          <RecommendAvatarCard
            entry={entry}
            feed={feed}
            feedUnreadCount={feedUnreadCount}
            isUnread={!entry.read}
            onSelectFeedFromEntry={onSelectFeedFromEntry}
            timeLabel={publishedAt}
            showContentTypeBadge={showContentTypeBadge}
            showFeedback={showFeedback}
            showPluginActions
            inlineHeader={mediaInlineHeader}
            mediaSlot={mediaInlineHeader ? thumbnail : undefined}
            rootProps={{
              ...longPress.touchHandlers,
              "data-entry-card": "",
              "data-long-press-root": "",
              "data-layout": layout,
              "data-pull-row": "",
              "data-testid": "video-card",
              onClick: handleOpen,
              onMouseEnter: handleEnter,
              onMouseLeave: handleLeave,
            }}
          >
            {mediaInlineHeader ? (
              <div className="mt-1.5 min-w-0">{titleRow}</div>
            ) : (
              <div className="mt-1.5 flex items-start gap-3">
                {thumbnail}
                <div className="flex min-w-0 flex-1 flex-col gap-1 justify-center">
                  {titleRow}
                </div>
              </div>
            )}
          </RecommendAvatarCard>
        </ContextMenuTrigger>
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
  }

  return (
    <ContextMenu>
      <ContextMenuTrigger asChild disabled={isMobile}>
        <div
          {...longPress.touchHandlers}
          data-entry-card
          data-entry-id={entry.id}
          data-long-press-root
          data-layout={layout}
          data-pull-row
          className={cn(
            "group flex cursor-pointer overflow-hidden rounded-xl border transition-shadow",
            "border-transparent bg-transparent hover:bg-item-hover",
            isList ? "flex-row gap-3 p-2.5" : "flex-col",
          )}
          onClick={handleOpen}
          onMouseEnter={handleEnter}
          onMouseLeave={handleLeave}
          data-testid="video-card"
        >
          <EntryCardBlur
            entryId={entry.id}
            className={cn(
              isList ? "flex flex-1 flex-row gap-3 p-2" : "flex flex-1 flex-col",
            )}
          >
          {thumbnail}

          <div
            className={cn(
              "flex flex-1 flex-col gap-1",
              isList ? "min-w-0 justify-center" : "px-2.5 py-2",
            )}
          >
            {titleRow}

            <div
              className={cn(
                "flex items-center text-xs text-muted-foreground",
                !isList && "mt-auto",
              )}
            >
              <span
                className={cn(
                  "mr-1.5 size-1.5 shrink-0 rounded-full bg-orange-500 transition-all duration-200",
                  entry.read && "mr-0 w-0",
                )}
              />
              <FeedIconBadges
                feed={feed}
                placement="entry"
                size={16}
                contentType={feed?.type ?? "video"}
                showViewBadge={showContentTypeBadge}
                avatarTitle={sourceProps?.title}
                onAvatarClick={avatarJump}
                className={cn("mr-1.5 shrink-0", sourceProps?.className)}
              />
              {/* 源名缩短时不抢占整行：紧跟图标/作者，时间紧随其后贴在一起；
                  反馈按钮 shrink-0 排在时间之后。不要改回 flex-1，否则时间会被顶到行尾。 */}
              <span
                {...sourceProps}
                className={cn("truncate", sourceProps?.className)}
              >
                {feed?.title || t("entry.unknown_feed")}
              </span>
              {publishedAt && (
                <>
                  <span className="mx-1.5 shrink-0 text-muted-foreground/50">
                    ·
                  </span>
                  <span className="shrink-0">{publishedAt}</span>
                </>
              )}
              {showFeedback && (
                <EntryFeedbackButtons
                  entry={entry}
                  className={cn("ml-1", entryFeedbackHoverClass)}
                />
              )}
            </div>
            <EntryBriefLine entryId={entry.id} dimmed={entry.read} />
            {/* 推荐视图混排：视图标签 + 推荐理由标签（画像行）；普通视图 reasons 为空、不渲染 */}
            {(showContentTypeBadge ||
              (entry.reasons && entry.reasons.length > 0)) && (
              <div
                className={cn(
                  "mt-1 flex flex-wrap items-center gap-1.5",
                  !isList && "px-2.5 pb-2",
                )}
              >
                {showContentTypeBadge && !viewBadgeInEntryStack && (
                  <ContentTypeBadge type={feed?.type ?? "video"} />
                )}
                <EntryReasonChips reasons={entry.reasons} />
              </div>
            )}
          </div>
          </EntryCardBlur>
        </div>
      </ContextMenuTrigger>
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
});
