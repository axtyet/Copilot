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
import {
  BookOpen,
  Captions,
  ChevronLeft,
} from "lucide-react";
import { Tabs } from "@heroui/react";
import { cn } from "@/lib/utils";
import { apiUrl } from "@/lib/server-url";
import { htmlToReadableText } from "@/lib/html-utils";
import { isSafeUrl } from "@/lib/url";
import { resolveEntryAutoTranslate } from "@/lib/auto-translate";
import { useEntry, useMarkAsRead, useMarkAsStarred } from "@/hooks/useEntries";
import { useFeeds } from "@/hooks/useFeeds";
import { useEntryMeta } from "@/hooks/useEntryMeta";
import { useAISettings } from "@/hooks/useAISettings";
import { useUISettingKey } from "@/hooks/useUISettings";
import { useReadDecisionSetting } from "@/hooks/useReadDecisionSetting";
import { marksReadOnOpen } from "@/lib/read-decision";
import { useReadability } from "@/hooks/useReadability";
import { useAISummary } from "@/hooks/useAISummary";
import { useAITranslation } from "@/hooks/useAITranslation";
import { EntryContentHeader } from "@/components/entry-content/EntryContentHeader";
import { OriginalSiteView } from "@/components/entry-content/OriginalSiteView";
import { FeedIcon } from "@/components/ui/feed-icon";
import { CalendarIcon, ClockIcon, HeadphonesIcon } from "@/components/ui/icons";
import { formatDuration } from "@/components/video/video-duration";
import { PluginSidebar } from "@/plugins/PluginSidebar";
import { EntryCommentSlot } from "@/components/comments/EntryComments";
import { BackToTopButton } from "@/components/entry-content/BackToTopButton";
import {
  resolveOriginalSiteFrame,
  useOriginalSiteMatch,
} from "@/plugins/useOriginalSiteMatch";
import { useBottomScrollBlank } from "@/components/entry-list/useBottomScrollBlank";
import { MobileEntryEdgePeek } from "@/components/mobile/MobileEntryEdgePeek";
import { useMobileEntryPager } from "@/components/mobile/mobile-entry-pager-context";
import { PodcastPlayerPanel } from "./PodcastPlayerPanel";
import { PodcastTranscriptPanel } from "./PodcastTranscriptPanel";
import type { Feed, ListViewType } from "@/types/api";

interface PodcastDetailProps {
  entryId: string;
  onBack: () => void;
  isMobile?: boolean;
  /** 是否当前激活页（pager 邻页为 false：不自动标已读、不挂页边预览） */
  pageActive?: boolean;
  /** 是否由滑动切篇进入（与 EntryContent 同签名；播客详情暂不区分 5 秒倒计时） */
  arrivedBySwitch?: boolean;
  onSelectFeedFromEntry?: (feedId: string) => void;
  /** 已读判定解析视图（默认 podcast；推荐流打开时传 recommended） */
  readDecisionView?: ListViewType;
}

/**
 * 播客单集播放页：与视频详情页 / 正文详情同构 ——
 * 顶部播放器 → 标题 / 来源·作者·日期署名 / 分隔线 → AI 摘要 → 本期简介 → 字幕 → 评论插件；
 * 顶栏复用 EntryContentHeader 的全量工具栏（阅读模式 / 摘要 / 翻译 / 原站 / 星标 / 已读）。
 */
export function PodcastDetail({
  entryId,
  onBack,
  isMobile = false,
  pageActive = true,
  onSelectFeedFromEntry,
  readDecisionView,
}: PodcastDetailProps) {
  const { t } = useTranslation();
  const { data: entry, isLoading } = useEntry(entryId);
  const { data: feeds = [] } = useFeeds();
  const feed = useMemo<Feed | undefined>(
    () => feeds.find((item) => item.id === entry?.feedId),
    [feeds, entry?.feedId],
  );
  const { mutate: markAsRead } = useMarkAsRead();
  const { mutate: markAsStarred } = useMarkAsStarred();
  const contentPanelBackground = useUISettingKey("contentPanelBackground") ?? true;
  const { publishedLong } = useEntryMeta(entry);
  const [iconError, setIconError] = useState(false);
  const [showOriginalSite, setShowOriginalSite] = useState(false);
  const [bodyTab, setBodyTab] = useState<"description" | "transcript">("description");
  // 与正文栏同一套原文接管匹配：命中走同源代理；pending 先挂占位，不抢挂原 URL iframe。
  const { data: originalSiteMatch, isPending: originalSitePending } =
    useOriginalSiteMatch(entry?.url);
  const originalSiteFrame = resolveOriginalSiteFrame(
    entry?.id,
    entry?.url,
    originalSiteMatch,
    originalSitePending,
  );

  // 按视图「已读判定」（外观 → 按视图设置 → 播客）：默认「播完自动标已读」，
  // 播完由全局播放器 store 标已读；也支持点开才标已读 / 滚出顶部 / 看到即已读 / 手动标记已读。
  // 滚动两项在列表层判定，这里按「打开详情是否标已读」统一收口。
  const { getDecision } = useReadDecisionSetting();
  const markReadOnOpen = marksReadOnOpen(
    getDecision(readDecisionView ?? "podcast"),
  );

  // 与正文栏 / 视频详情一致的工具栏状态：阅读模式、AI 摘要、AI 翻译。
  const { data: aiSettings } = useAISettings();
  const targetLanguage = aiSettings?.summaryLanguage ?? "zh-CN";
  const autoTranslate = resolveEntryAutoTranslate({ entry, feed, aiSettings });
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
  const {
    aiSummary,
    isLoadingSummary,
    summaryError,
    handleToggleSummary,
  } = useAISummary({
    entry,
    isReadableActive,
    readableContent,
    autoSummary: autoSummaryActive,
    targetLanguage,
  });
  const {
    isTranslating,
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

  useEffect(() => {
    setIconError(false);
    setShowOriginalSite(false);
    setBodyTab("description");
  }, [entryId]);

  // 打开详情即标已读——仅在「点开才标已读」档适用；邻页未激活时不处理。
  const pager = useMobileEntryPager();
  const autoReadRef = useRef<string | null>(null);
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
    if (entry.read) return;
    if (autoReadRef.current === entry.id) return;
    autoReadRef.current = entry.id;
    if (!markReadOnOpen) return;
    markAsRead({ id: entry.id, read: true, skipInvalidate: true });
  }, [entry, markAsRead, markReadOnOpen, pageActive]);

  const description = useMemo(() => {
    const raw = combinedTranslatedContent || baseContent || entry?.content || "";
    return htmlToReadableText(raw);
  }, [combinedTranslatedContent, baseContent, entry?.content]);

  const title =
    displayTitle?.trim() || entry?.title?.trim() || feed?.title || t("podcast.title");
  const durationLabel = formatDuration(entry?.durationSeconds);

  // 标题下署名行：与正文 / 视频详情同一套排版（来源 · 作者 · 日期 · 时长）。
  const byline: { key: string; node: ReactNode }[] = [];
  if (feed?.title) {
    const sourceInner = (
      <>
        {feed.iconPath && !iconError ? (
          <img
            src={apiUrl(`/icons/${feed.iconPath}`)}
            alt=""
            width={18}
            height={18}
            loading="lazy"
            decoding="async"
            className="size-[18px] shrink-0 rounded-[3px] object-contain"
            onError={() => setIconError(true)}
          />
        ) : (
          <span className="flex size-[18px] shrink-0 items-center justify-center rounded-[3px] bg-secondary text-muted-foreground">
            <FeedIcon className="size-3" />
          </span>
        )}
        <span className="min-w-0 truncate font-medium text-foreground/85">
          {feed.title}
        </span>
      </>
    );
    byline.push({
      key: "source",
      node: onSelectFeedFromEntry ? (
        <button
          type="button"
          onClick={() => onSelectFeedFromEntry(feed.id)}
          className="flex min-w-0 items-center gap-1.5 text-left transition-opacity hover:opacity-80"
        >
          {sourceInner}
        </button>
      ) : (
        <span className="flex min-w-0 items-center gap-1.5">{sourceInner}</span>
      ),
    });
  }
  if (entry?.author) {
    byline.push({
      key: "author",
      node: <span className="min-w-0 truncate">{entry.author}</span>,
    });
  }
  if (publishedLong) {
    byline.push({
      key: "date",
      node: (
        <span className="inline-flex items-center gap-1">
          <CalendarIcon className="size-3.5 shrink-0 opacity-60" />
          <span className="tabular-nums">{publishedLong}</span>
        </span>
      ),
    });
  }
  if (durationLabel) {
    byline.push({
      key: "duration",
      node: (
        <span className="inline-flex items-center gap-1 tabular-nums">
          <ClockIcon className="size-3.5 shrink-0 opacity-60" />
          <span>{durationLabel}</span>
        </span>
      ),
    });
  }

  const detailBottomBlank = useBottomScrollBlank({
    scrollRef: detailScrollRef,
    depsKey: `${entryId}:${showOriginalSite ? 1 : 0}:${bodyTab}`,
  });

  return (
    <div
      ref={rootRef}
      className={cn(
        "flex h-full min-h-0 flex-col",
        contentPanelBackground ? "bg-card" : "bg-background",
      )}
      data-testid="podcast-detail"
    >
      {entry ? (
        <EntryContentHeader
          entry={entry}
          displayTitle={title}
          isAtTop={false}
          isReadableActive={isReadableActive}
          isLoading={isReadableLoading}
          error={readableError}
          onToggleReadable={handleToggleReadable}
          onToggleStarred={() =>
            markAsStarred({ id: entry.id, starred: !entry.starred })
          }
          onToggleRead={entry ? () => markAsRead({ id: entry.id, read: !entry.read }) : undefined}
          isLoadingSummary={isLoadingSummary}
          hasSummary={!!aiSummary}
          onToggleSummary={handleToggleSummary}
          summaryError={summaryError}
          isTranslating={isTranslating}
          hasTranslation={hasTranslation}
          translationDisabled={translationDisabled}
          onToggleTranslation={handleToggleTranslation}
          translationError={translationError}
          isOriginalSiteActive={showOriginalSite}
          onToggleOriginalSite={
            entry.url && isSafeUrl(entry.url)
              ? () => setShowOriginalSite((value) => !value)
              : undefined
          }
          isMobile={isMobile}
          onBack={onBack}
          sticky
          stickyTopClassName="top-0"
          backgroundBlur
        />
      ) : (
        <header className="flex h-12 shrink-0 items-center gap-1 border-b border-border/45 px-2">
          <button
            type="button"
            onClick={onBack}
            aria-label={t("video.back")}
            className="flex size-9 items-center justify-center rounded-full text-muted-foreground transition-colors hover:bg-item-hover hover:text-foreground"
          >
            <ChevronLeft className="size-5" />
          </button>
          <span className="truncate text-sm font-semibold text-foreground">
            {t("podcast.title")}
          </span>
        </header>
      )}

      <div ref={setDetailScrollNode} className="min-h-0 flex-1 overflow-y-auto">
        {isLoading ? (
          <div className="flex h-full items-center justify-center py-16">
            <div className="size-6 animate-spin rounded-full border-2 border-muted-foreground/20 border-t-muted-foreground/60" />
          </div>
        ) : !entry ? (
          <div className="flex h-full flex-col items-center justify-center gap-2 py-16 text-sm text-muted-foreground opacity-70">
            <HeadphonesIcon className="size-10" />
            <span>{t("podcast.select_episode")}</span>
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
              "mx-auto w-full max-w-3xl px-4 py-4 sm:px-6",
              isMobile && "pb-24",
            )}
          >
            <header>
              <h1 className="text-[24px] font-semibold leading-[1.22] tracking-[-0.02em] text-foreground wrap-anywhere sm:text-[28px] sm:leading-[1.2]">
                {entry.url && isSafeUrl(entry.url) ? (
                  <a
                    href={entry.url}
                    target="_blank"
                    rel="noopener noreferrer"
                    className="transition-opacity hover:opacity-80"
                  >
                    {title}
                  </a>
                ) : (
                  title
                )}
              </h1>

              {byline.length > 0 && (
                <div className="mt-4 flex flex-wrap items-center gap-x-2.5 gap-y-2 text-[13px] leading-5 text-foreground/80">
                  {byline.map((field, index) => (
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

            <PodcastPlayerPanel entry={entry} feed={feed} className="mt-5" />

            {aiSummary && (
              <div className="mt-3 rounded-xl border border-border/60 bg-card/50 p-3 text-sm leading-relaxed text-foreground/80 whitespace-pre-line">
                {aiSummary}
              </div>
            )}

            <Tabs.Root
              selectedKey={bodyTab}
              onSelectionChange={(key) =>
                setBodyTab(key as "description" | "transcript")
              }
              className="mt-5"
            >
              <Tabs.ListContainer className="w-full">
                <Tabs.List className="w-full">
                  <Tabs.Tab
                    id="description"
                    className="h-9 flex-1 gap-1.5 text-[13px] data-[selected=true]:bg-card data-[selected=true]:font-semibold data-[selected=true]:text-foreground data-[selected=true]:shadow-sm"
                  >
                    <BookOpen className="size-4 shrink-0" aria-hidden="true" />
                    {t("podcast.body_tab_description")}
                  </Tabs.Tab>
                  <Tabs.Tab
                    id="transcript"
                    className="h-9 flex-1 gap-1.5 text-[13px] data-[selected=true]:bg-card data-[selected=true]:font-semibold data-[selected=true]:text-foreground data-[selected=true]:shadow-sm"
                  >
                    <Captions className="size-4 shrink-0" aria-hidden="true" />
                    {t("podcast.body_tab_transcript")}
                  </Tabs.Tab>
                </Tabs.List>
              </Tabs.ListContainer>
              <Tabs.Panel id="description" className="p-4 sm:p-5">
                {description ? (
                  <p className="whitespace-pre-line text-sm leading-relaxed text-foreground/80">
                    {description}
                  </p>
                ) : (
                  <p className="text-sm text-muted-foreground">
                    {t("podcast.no_notes")}
                  </p>
                )}
              </Tabs.Panel>
              <Tabs.Panel
                id="transcript"
                shouldForceMount
                className={cn("p-0", bodyTab !== "transcript" && "hidden")}
              >
                <PodcastTranscriptPanel entry={entry} feed={feed} embedded />
              </Tabs.Panel>
            </Tabs.Root>

            <div className="mt-4">
              {/* 详情页侧栏挂点：动作入口 / 沙箱面板，位于评论面板之上；无贡献时整块不占位 */}
              <PluginSidebar
                surface="entry.detail.sidebar"
                entry={{
                  id: entry.id,
                  title: entry.title,
                  url: entry.url,
                  feedId: entry.feedId,
                }}
                selection={{ entryIds: [entry.id] }}
              />
              <EntryCommentSlot
                key={entry.id}
                entry={{
                  id: entry.id,
                  title: entry.title,
                  url: entry.url,
                  feedId: entry.feedId,
                }}
                scrollNode={scrollNode}
              />
            </div>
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
      {scrollNode && pageActive && <BackToTopButton scrollNode={scrollNode} />}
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
