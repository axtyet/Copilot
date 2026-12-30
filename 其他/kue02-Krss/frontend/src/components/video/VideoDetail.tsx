import {
  Fragment,
  useCallback,
  useEffect,
  useMemo,
  useRef,
  useState,
  type ReactNode,
} from "react";
import { useTranslation } from "react-i18next";
import { Button } from "@heroui/react";
import { useEntry, useMarkAsRead, useMarkAsStarred } from "@/hooks/useEntries";
import { useAISettings } from "@/hooks/useAISettings";
import { resolveEntryAutoTranslate } from "@/lib/auto-translate";
import { useReadability } from "@/hooks/useReadability";
import { useAISummary } from "@/hooks/useAISummary";
import { useAITranslation } from "@/hooks/useAITranslation";
import { EntryContentHeader } from "@/components/entry-content/EntryContentHeader";
import { OriginalSiteView } from "@/components/entry-content/OriginalSiteView";
import { useFeeds } from "@/hooks/useFeeds";
import { useUISettingKey } from "@/hooks/useUISettings";
import { useReadDecisionSetting } from "@/hooks/useReadDecisionSetting";
import { marksReadOnOpen } from "@/lib/read-decision";
import { useAuthedImageUrl } from "@/lib/use-authed-image";
import { getProxiedImageUrl, getProxiedVideoUrl, toAbsoluteUrl } from "@/lib/image-proxy";
import { apiUrl } from "@/lib/server-url";
import { stripHtml } from "@/lib/html-utils";
import { isSafeUrl } from "@/lib/url";
import { isDirectVideoUrl } from "@/lib/video-embed";
import { useEntryMeta } from "@/hooks/useEntryMeta";
import {
  ArticleIframe,
  resolveIframeSrc,
  type BilibiliPlayerMode,
} from "@/components/ui/article-iframe";
import { CalendarIcon, VideoIcon } from "@/components/ui/icons";
import { FeedIcon } from "@/components/ui/feed-icon";
import { WideIcon } from "@/components/ui/video-control-extras";
import { cn } from "@/lib/utils";
import { BiliNativePlayer } from "@/components/video/BiliNativePlayer";
import { ArticleVideo } from "@/components/ui/article-video";
import {
  buildVideoSession,
  useVideoPlayerStore,
  type VideoSourceKind,
} from "@/stores/video-player-store";
import { PluginSidebar } from "@/plugins/PluginSidebar";
import { EntryCommentSlot } from "@/components/comments/EntryComments";
import { BackToTopButton } from "@/components/entry-content/BackToTopButton";
import {
  resolveOriginalSiteFrame,
  useOriginalSiteMatch,
} from "@/plugins/useOriginalSiteMatch";
import { AreaMount } from "@/plugins/AreaHost";
import {
  ContextMenu,
  ContextMenuContent,
  ContextMenuItem,
  ContextMenuTrigger,
} from "@/components/ui/context-menu";
import { RefreshCw } from "lucide-react";
import { useBottomScrollBlank } from "@/components/entry-list/useBottomScrollBlank";
import { MobileEntryEdgePeek } from "@/components/mobile/MobileEntryEdgePeek";
import { useMobileEntryPager } from "@/components/mobile/mobile-entry-pager-context";
import type { ListViewType } from "@/types/api";

interface VideoDetailProps {
  entryId: string;
  onBack: () => void;
  isMobile?: boolean;
  /** 是否当前激活页（pager 邻页为 false：不自动标已读、不挂页边预览） */
  pageActive?: boolean;
  /** 是否由滑动切篇进入（与 EntryContent 同签名；视频详情暂不区分 5 秒倒计时） */
  arrivedBySwitch?: boolean;
  /** 已读判定解析视图（默认 video；推荐流打开时传 recommended） */
  readDecisionView?: ListViewType;
}

/**
 * 视频详情：顶部播放器 + 元信息 + 简介 + 原站链接 + 稳定评论挂载容器。
 *
 * 播放器口径：
 * - 直链视频（isDirectVideoUrl）→ 统一交给正文已有的 Video.js（ArticleVideo），不再自己写 <video>；
 * - bilibili / youtube 等 → 复用 article-iframe 的 resolveIframeSrc + ArticleIframe（既有内嵌逻辑，别重造）；
 * - 都没有 → 缩略图占位 + 提示。
 */
export function VideoDetail({
  entryId,
  onBack,
  isMobile,
  pageActive = true,
  readDecisionView,
}: VideoDetailProps) {
  const { t } = useTranslation();
  const { data: entry, isLoading } = useEntry(entryId);
  const { data: feeds = [] } = useFeeds();
  const { mutate: markAsRead } = useMarkAsRead();
  const { mutate: markAsStarred } = useMarkAsStarred();
  const extraHosts = useUISettingKey("iframeVideoHosts") ?? [];
  const contentPanelBackground = useUISettingKey("contentPanelBackground") ?? true;
  // 按视图「已读判定」（外观 → 按视图设置 → 视频）：默认「播完自动标已读」，
  // 也可选点开才标已读 / 滚出顶部 / 看到即已读 / 手动标记已读。
  // 滚动两项在列表层判定，这里按「打开详情是否标已读」统一收口。
  const { getDecision } = useReadDecisionSetting();
  const readDecision = getDecision(readDecisionView ?? "video");
  const markReadOnOpen = marksReadOnOpen(readDecision);
  const markReadOnFinish = readDecision === "onFinish";

  const feed = useMemo(
    () => (entry ? feeds.find((item) => item.id === entry.feedId) : undefined),
    [entry, feeds],
  );

  // 与正文栏一致的工具栏需要的状态：阅读模式、AI 摘要、AI 翻译。
  const { data: aiSettings } = useAISettings();
  const targetLanguage = aiSettings?.summaryLanguage ?? "zh-CN";
  // 与正文页同一口径（条目级 > 订阅级 > 全局）：之前这里硬写 false，导致
  // 订阅里开了「自动翻译」的用户打开视频仍然只看到原文（issue #8）。
  const autoTranslate = resolveEntryAutoTranslate({
    entry,
    feed,
    aiSettings,
  });
  // 摘要没有现成 resolver，照 `EntryContent.tsx` 的三态写法：条目级只有 true 才短路，
  // false/undefined 落回订阅级，再落回全局。
  const autoSummary = entry?.autoSummary
    ? true
    : (feed?.autoSummary ?? aiSettings?.autoSummary ?? false);
  // 邻页（pageActive=false）只预热内容，不触发 AI 自动翻译 / 摘要；成为当前页后再补跑。
  const autoTranslateActive = pageActive && autoTranslate;
  const autoSummaryActive = pageActive && autoSummary;
  const {
    isReadableLoading,
    readableContent,
    readableError,
    isReadableActive,
    baseContent,
    handleToggleReadable,
  } = useReadability({ entry, autoReadability: false });
  // 与正文页同一顺序：先翻译，摘要等翻译收敛后基于译文生成。
  const {
    isTranslating,
    translationSettled,
    hasTranslation,
    translationDisabled,
    displayTitle,
    combinedTranslatedContent,
    translationError,
    handleToggleTranslation,
  } = useAITranslation({
    entry,
    isReadableActive,
    readableContent,
    autoTranslate: autoTranslateActive,
    targetLanguage,
  });
  const {
    aiSummary,
    isLoadingSummary,
    summaryError,
    handleToggleSummary,
    handleRegenerateSummary,
  } = useAISummary({
    entry,
    isReadableActive,
    readableContent,
    autoSummary: autoSummaryActive,
    targetLanguage,
    translatedContent: combinedTranslatedContent,
    translatedTitle: displayTitle,
    isReadableLoading,
    translationSettled,
    isTranslating,
  });

  // 打开详情标已读（视频视图没有正文滚动标已读）——仅在「播完再标已读」关闭时适用。
  // 只对「每个条目首次进入」执行一次：用 ref 记住已处理过的 entryId，
  // 用户随后手动点「标为未读」（entry.read 变 false）时，此 effect 不会又把条目翻回已读。
  const pager = useMobileEntryPager();
  const autoReadEntryRef = useRef<string | null>(null);
  const rootRef = useRef<HTMLDivElement>(null);
  const detailScrollRef = useRef<HTMLDivElement>(null);
  const [scrollNode, setScrollNode] = useState<HTMLDivElement | null>(null);
  const setDetailScrollNode = useCallback((node: HTMLDivElement | null) => {
    detailScrollRef.current = node;
    setScrollNode(node);
  }, []);
  useEffect(() => {
    if (!pageActive) return;
    if (!entry) return;
    if (autoReadEntryRef.current === entry.id) return;
    autoReadEntryRef.current = entry.id;
    if (!markReadOnOpen) return;
    if (!entry.read) {
      markAsRead({ id: entry.id, read: true, skipInvalidate: true });
    }
  }, [entry, markAsRead, markReadOnOpen, pageActive]);

  // 播完自动标已读（仅「播完自动标已读」档）
  const handleVideoEnded = () => {
    if (!markReadOnFinish || !entry || entry.read) return;
    markAsRead({ id: entry.id, read: true, skipInvalidate: true });
  };

  const authedThumbnail = useAuthedImageUrl(
    entry?.thumbnailUrl
      ? getProxiedImageUrl(entry.thumbnailUrl, entry.url ?? undefined)
      : undefined,
  );

  const isDirect = Boolean(entry?.url && isDirectVideoUrl(entry.url));
  const directSrc = entry?.url
    ? toAbsoluteUrl(entry.url, entry.url) ?? undefined
    : undefined;
  // B 站优先用官方外链播放器（带清晰度菜单）；加载不出来（白屏/被拒嵌）时回落到移动播放页。
  // external=官方外链（默认，有清晰度菜单）；mobile=移动播放页（白屏/拒嵌回落）；
  // native=应用内原生播放（后端用已保存 Cookie 换直链，才能真正用上登录态）。
  const [biliPlayer, setBiliPlayer] = useState<BilibiliPlayerMode | "native">("native");
  // 顶栏「原站」按钮：在当前详情里直接加载原网页（与正文栏同一套逻辑），不是跳新标签。
  const [showOriginalSite, setShowOriginalSite] = useState(false);
  // 与正文栏同一套原文接管匹配：命中走同源代理；pending 先挂占位，不抢挂原 URL iframe。
  const { data: originalSiteMatch, isPending: originalSitePending } =
    useOriginalSiteMatch(entry?.url);
  const originalSiteFrame = resolveOriginalSiteFrame(
    entry?.id,
    entry?.url,
    originalSiteMatch,
    originalSitePending,
  );
  const [isWide, setIsWide] = useState(false);
  const frameLoadedRef = useRef(false);
  useEffect(() => {
    setShowOriginalSite(false);
    setIsWide(false);
    setBiliPlayer("native");
  }, [entryId]);
  const iframeSrc = entry?.url
    ? resolveIframeSrc(entry.url, extraHosts, {
        bilibiliPlayer: biliPlayer === "mobile" ? "mobile" : "external",
      })
    : null;
  const isBilibili = useMemo(() => {
    if (!entry?.url) return false;
    try {
      const host = new URL(entry.url, window.location.origin).hostname.toLowerCase();
      return (
        host === "player.bilibili.com" ||
        host === "bilibili.com" ||
        host.endsWith(".bilibili.com") ||
        host === "b23.tv"
      );
    } catch {
      return false;
    }
  }, [entry?.url]);

  // 官方播放器挂载后 10 秒仍没走到 onLoad（被拒嵌/白屏）→ 自动切移动播放页。
  useEffect(() => {
    if (!isBilibili || biliPlayer !== "external" || !iframeSrc) return;
    frameLoadedRef.current = false;
    const timer = window.setTimeout(() => {
      if (!frameLoadedRef.current) setBiliPlayer("mobile");
    }, 10000);
    return () => window.clearTimeout(timer);
  }, [isBilibili, biliPlayer, iframeSrc]);

  // 源类型：决定小窗是否可接管（B 站 DASH / iframe 不支持小窗）。
  const videoKind: VideoSourceKind = isDirect
    ? "direct"
    : isBilibili && biliPlayer === "native"
      ? "bili-progressive"
      : "iframe";

  // 回到详情时小窗交回的续播位置（秒）；新会话为 0。
  // 按 entryId 缓存：attachDetail 会清掉 floating，若每次渲染重读 resumeFor 会在同一条目重渲染时翻回 0，
  // 把已传给播放器的起播位置覆盖掉。
  const resumeAtRef = useRef<{ entryId: string; value: number } | null>(null);
  if (resumeAtRef.current?.entryId !== entryId) {
    resumeAtRef.current = {
      entryId,
      value: useVideoPlayerStore.getState().resumeFor(entryId) ?? 0,
    };
  }
  const resumeAt = resumeAtRef.current.value;

  // 注册当前视频会话到全局播放器 store：仅当前激活页 attachDetail，离开或卸载时 detachDetail。
  // 邻页（pageActive=false）不能改全局会话，否则会顶替当前页导致小窗/续播/上报失效。
  useEffect(() => {
    if (!pageActive || !entry) return undefined;
    const referer = isBilibili ? "https://www.bilibili.com/" : undefined;
    const directProxiedSrc =
      isDirect && directSrc ? getProxiedVideoUrl(directSrc, entry.url) : undefined;
    const session = buildVideoSession({
      entry,
      feed,
      kind: videoKind,
      poster: authedThumbnail,
      referer,
      src: directProxiedSrc,
    });
    useVideoPlayerStore.getState().attachDetail(session, readDecisionView ?? "video");
    return () => {
      useVideoPlayerStore.getState().detachDetail();
    };
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [entry?.id, videoKind, pageActive]);

  // 冷启时 feeds 晚于条目到达（或订阅标题 / 图标更新）：把订阅信息补写进当前会话，
  // 小窗控制条不需要重新打开详情就能显示正确的订阅源名称与图标。
  const feedTitleForSession = feed?.title?.trim() || "";
  const feedIconPathForSession = feed?.iconPath;
  useEffect(() => {
    if (!pageActive || !entry?.id) return;
    useVideoPlayerStore
      .getState()
      .setFeedMeta(feedTitleForSession, feedIconPathForSession, entry.id);
  }, [entry?.id, feedTitleForSession, feedIconPathForSession, pageActive]);

  const description = useMemo(() => {
    const raw = combinedTranslatedContent || baseContent || entry?.content || "";
    const text = stripHtml(raw).trim();
    if (!text) return "";
    return text.length > 800 ? `${text.slice(0, 800).trimEnd()}…` : text;
  }, [combinedTranslatedContent, baseContent, entry?.content]);

  // 标题 / 署名行：对齐正文栏（EntryContentBody）的排版 —— 来源(带图标) · 作者 · 日期，
  // 统一 `·` 分隔，字号/字重/间距与正文栏一致（取值见 EntryContentBody.tsx:192/208）。
  const { publishedLong } = useEntryMeta(entry);
  const [iconFailed, setIconFailed] = useState(false);
  useEffect(() => {
    setIconFailed(false);
  }, [feed?.id, feed?.iconPath]);
  const videoTitle =
    displayTitle?.trim() || entry?.title?.trim() || feed?.title || t("video.open_video");
  const videoByline: { key: string; node: ReactNode }[] = [];
  if (feed?.title) {
    videoByline.push({
      key: "source",
      node: (
        <span className="flex min-w-0 items-center gap-1.5">
          {feed.iconPath && !iconFailed ? (
            <img
              src={apiUrl(`/icons/${feed.iconPath}`)}
              alt=""
              width={18}
              height={18}
              loading="lazy"
              decoding="async"
              className="size-[18px] shrink-0 rounded-[3px] object-contain"
              onError={() => setIconFailed(true)}
            />
          ) : (
            <span className="flex size-[18px] shrink-0 items-center justify-center rounded-[3px] bg-secondary text-muted-foreground">
              <FeedIcon className="size-3" />
            </span>
          )}
          <span className="min-w-0 truncate font-medium text-foreground/85">
            {feed.title}
          </span>
        </span>
      ),
    });
  }
  if (entry?.author) {
    videoByline.push({
      key: "author",
      node: <span className="min-w-0 truncate">{entry.author}</span>,
    });
  }
  if (publishedLong) {
    videoByline.push({
      key: "date",
      node: (
        <span className="inline-flex items-center gap-1">
          <CalendarIcon className="size-3.5 shrink-0 opacity-60" />
          <span className="tabular-nums">{publishedLong}</span>
        </span>
      ),
    });
  }

  const detailBottomBlank = useBottomScrollBlank({
    scrollRef: detailScrollRef,
    depsKey: `${entryId}:${showOriginalSite ? 1 : 0}:${isWide ? 1 : 0}`,
  });

  return (
    <div
      ref={rootRef}
      className={cn(
        "flex h-full flex-col",
        contentPanelBackground ? "bg-card" : "bg-background",
      )}
      data-testid="video-detail"
    >
      {entry ? (
      <EntryContentHeader
        entry={entry}
        displayTitle={displayTitle}
        isAtTop={false}
        isReadableActive={isReadableActive}
        isLoading={isReadableLoading}
        error={readableError}
        onToggleReadable={handleToggleReadable}
        onToggleStarred={() => {
          if (entry) markAsStarred({ id: entry.id, starred: !entry.starred });
        }}
        onToggleRead={entry ? () => markAsRead({ id: entry.id, read: !entry.read }) : undefined}
        isLoadingSummary={isLoadingSummary}
        hasSummary={!!aiSummary}
        onToggleSummary={handleToggleSummary}
        onRegenerateSummary={handleRegenerateSummary}
        summaryError={summaryError}
        isTranslating={isTranslating}
        hasTranslation={hasTranslation}
        translationDisabled={translationDisabled}
        onToggleTranslation={handleToggleTranslation}
        translationError={translationError}
        isOriginalSiteActive={showOriginalSite}
        onToggleOriginalSite={() => setShowOriginalSite((value) => !value)}
        isMobile={isMobile}
        onBack={onBack}
        sticky
        stickyTopClassName="top-0"
        backgroundBlur
      />
      ) : null}

      <div ref={setDetailScrollNode} className="min-h-0 flex-1 overflow-y-auto">
        {isLoading ? (
          <div className="flex h-full items-center justify-center py-16">
            <div className="size-6 animate-spin rounded-full border-2 border-muted-foreground/20 border-t-muted-foreground/60" />
          </div>
        ) : !entry ? (
          <div className="flex h-full flex-col items-center justify-center gap-2 py-16 text-sm text-muted-foreground opacity-70">
            <VideoIcon className="size-10" />
            <span>{t("video.select_video")}</span>
          </div>
        ) : showOriginalSite && entry.url ? (
          <OriginalSiteView
            url={entry.url}
            frameSrc={originalSiteFrame.frameSrc}
            pending={originalSiteFrame.pending}
            reserveHeaderSpace={false}
          />
        ) : (
          <div
            className={cn(
              "mx-auto w-full px-4 py-4 sm:px-6",
              isWide ? "max-w-none" : "max-w-3xl",
            )}
          >
            {!isDirect && !(isBilibili && biliPlayer === "native") ? (
              <div className="mb-2 flex items-center justify-end">
                <button
                  type="button"
                  onClick={() => setIsWide((value) => !value)}
                  aria-label={isWide ? t("video.exit_wide") : t("video.wide")}
                  aria-pressed={isWide}
                  title={isWide ? t("video.exit_wide") : t("video.wide")}
                  className={cn(
                    "inline-flex size-8 items-center justify-center rounded-full border border-border/60 bg-card/60 transition-colors hover:bg-secondary focus-visible:outline-none focus-visible:ring-2 focus-visible:ring-ring",
                    isWide
                      ? "bg-item-active text-foreground"
                      : "text-muted-foreground hover:text-foreground",
                  )}
                >
                  <WideIcon active={isWide} />
                </button>
              </div>
            ) : null}
            <div className="group/player relative">
            {isDirect && directSrc ? (
              <ArticleVideo
                src={directSrc}
                entryId={entry.id}
                poster={authedThumbnail}
                showSource={false}
                wide={isWide}
                onToggleWide={() => setIsWide((value) => !value)}
                wideLabel={t("video.wide")}
                exitWideLabel={t("video.exit_wide")}
                startTime={resumeAt}
                autoPlay={pageActive && resumeAt > 0}
                onTimeUpdate={(event) =>
                  useVideoPlayerStore
                    .getState()
                    .reportTimeUpdate(
                      event.currentTarget.currentTime,
                      event.currentTarget.duration,
                      entry.id,
                    )
                }
                onPlay={() => useVideoPlayerStore.getState().reportPlay(entry.id)}
                onPause={() => useVideoPlayerStore.getState().reportPause(entry.id)}
                onVolumeChange={(event) =>
                  useVideoPlayerStore
                    .getState()
                    .reportVolume(
                      event.currentTarget.muted,
                      event.currentTarget.volume,
                      entry.id,
                    )
                }
                onEnded={() => {
                  handleVideoEnded();
                  useVideoPlayerStore.getState().reportEnded(entry.id);
                }}
                onUserTakeover={() =>
                  useVideoPlayerStore.getState().markManual(entry.id)
                }
                onSourceResolved={(src) =>
                  useVideoPlayerStore.getState().setSource(src, entry.id)
                }
                className="my-0"
              />
            ) : isBilibili && biliPlayer === "native" && entry.url ? (
              <BiliNativePlayer
                entryUrl={entry.url}
                entryId={entry.id}
                feedId={entry.feedId}
                poster={authedThumbnail}
                wide={isWide}
                onToggleWide={() => setIsWide((value) => !value)}
                startTime={resumeAt}
                autoPlay={pageActive && resumeAt > 0}
                onTimeUpdate={(event) =>
                  useVideoPlayerStore
                    .getState()
                    .reportTimeUpdate(
                      event.currentTarget.currentTime,
                      event.currentTarget.duration,
                      entry.id,
                    )
                }
                onPlay={() => useVideoPlayerStore.getState().reportPlay(entry.id)}
                onPause={() => useVideoPlayerStore.getState().reportPause(entry.id)}
                onVolumeChange={(event) =>
                  useVideoPlayerStore
                    .getState()
                    .reportVolume(
                      event.currentTarget.muted,
                      event.currentTarget.volume,
                      entry.id,
                    )
                }
                onEnded={() => {
                  handleVideoEnded();
                  useVideoPlayerStore.getState().reportEnded(entry.id);
                }}
                onUserTakeover={() =>
                  useVideoPlayerStore.getState().markManual(entry.id)
                }
                onDashResolved={(mpd) =>
                  useVideoPlayerStore.getState().setDash(mpd, entry.id)
                }
                onSourceResolved={(src) =>
                  useVideoPlayerStore.getState().setSource(src, entry.id)
                }
                className="my-0"
              />
            ) : iframeSrc ? (
              <ArticleIframe
                src={entry.url}
                bilibiliPlayer={biliPlayer === "mobile" ? "mobile" : "external"}
                allowPopups={!isBilibili}
                onLoad={() => {
                  frameLoadedRef.current = true;
                }}
                className="my-0"
              />
            ) : (
              <div className="relative flex aspect-video w-full flex-col items-center justify-center gap-2 overflow-hidden rounded-xl bg-black text-muted-foreground">
                {authedThumbnail && (
                  <img
                    src={authedThumbnail}
                    alt=""
                    className="absolute inset-0 size-full object-cover opacity-40"
                  />
                )}
                <VideoIcon className="relative size-10" />
                <span className="relative text-xs">{t("video.no_thumbnail")}</span>
              </div>
            )}
            </div>

            <header className="mt-5">
              <h1 className="text-[24px] font-semibold leading-[1.22] tracking-[-0.02em] text-foreground wrap-anywhere sm:text-[28px] sm:leading-[1.2]">
                {entry.url && isSafeUrl(entry.url) ? (
                  <a
                    href={entry.url}
                    target="_blank"
                    rel="noopener noreferrer"
                    className="transition-opacity hover:opacity-80"
                  >
                    {videoTitle}
                  </a>
                ) : (
                  videoTitle
                )}
              </h1>

              {videoByline.length > 0 && (
                <div className="mt-4 flex flex-wrap items-center gap-x-2.5 gap-y-2 text-[13px] leading-5 text-foreground/80">
                  {videoByline.map((field, index) => (
                    <Fragment key={field.key}>
                      {index > 0 && (
                        <span className="text-muted-foreground/40">·</span>
                      )}
                      {field.node}
                    </Fragment>
                  ))}
                </div>
              )}

              <div
                aria-hidden="true"
                className="relative mt-5 h-px w-full bg-border/50"
              >
                <span className="absolute left-0 top-1/2 h-[2px] w-10 -translate-y-1/2 rounded-full bg-primary" />
              </div>
            </header>

            {aiSummary && (
              <ContextMenu>
                <ContextMenuTrigger asChild>
                  <div className="mt-3 rounded-xl border border-border/60 bg-card/50 p-3 text-sm leading-relaxed text-foreground/80 whitespace-pre-line">
                    {aiSummary}
                  </div>
                </ContextMenuTrigger>
                <ContextMenuContent>
                  <ContextMenuItem onClick={() => void handleRegenerateSummary()}>
                    <RefreshCw className="size-4 shrink-0 text-muted-foreground" />
                    {t("entry.regenerate_summary")}
                  </ContextMenuItem>
                </ContextMenuContent>
              </ContextMenu>
            )}

            {description && (
              <p className="mt-3 whitespace-pre-line text-sm leading-relaxed text-foreground/80">
                {description}
              </p>
            )}

            <div className="mt-4 flex flex-wrap gap-2">
              {isBilibili && !isDirect ? (
                <div className="inline-flex items-center gap-1 rounded-full border border-border/60 bg-card/50 p-0.5">
                  {(["native", "external", "mobile"] as const).map((mode) => (
                    <Button
                      key={mode}
                      variant={biliPlayer === mode ? "secondary" : "ghost"}
                      size="sm"
                      onPress={() => setBiliPlayer(mode)}
                    >
                      {t(`video.player_mode_${mode}`)}
                    </Button>
                  ))}
                </div>
              ) : null}
            </div>

            {/* 详情页侧栏挂点：动作入口 / 沙箱面板，位于评论面板之上；无贡献时整块不占位 */}
            <PluginSidebar
              surface="entry.detail.sidebar"
              entry={{
                id: entry.id,
                title: entry.title,
                url: entry.url,
                feedId: entry.feedId,
                contentType: entry.contentType ?? undefined,
              }}
              selection={{ entryIds: [entry.id] }}
            />
            {/* 评论区：优先宿主内置评论区；无匹配 provider 时回落旧 iframe 插件面板通道。 */}
            <EntryCommentSlot
              key={entry.id}
              entry={{
                id: entry.id,
                title: entry.title,
                url: entry.url,
                feedId: entry.feedId,
                contentType: entry.contentType ?? undefined,
              }}
              scrollNode={scrollNode}
            />
            {/* K0 · F1：详情页脚挂点；没有贡献时 AreaMount 返回 null */}
            <AreaMount
              area="entry.detail.footer"
              variant="block"
              selection={{ entryIds: [entry.id] }}
            />
          </div>
        )}
        {detailBottomBlank > 0 && (
          <div
            aria-hidden="true"
            data-testid="scroll-bottom-blank"
            style={{ height: detailBottomBlank }}
          />
        )}
      </div>
      {scrollNode && pageActive && (
        <BackToTopButton scrollNode={scrollNode} />
      )}
      {isMobile && pageActive && !showOriginalSite && !pager?.switching && (
        <MobileEntryEdgePeek
          entryId={entryId}
          scrollNode={scrollNode}
          rootRef={rootRef}
        />
      )}
    </div>
  );
}
