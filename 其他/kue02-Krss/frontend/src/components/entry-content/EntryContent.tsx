import { useCallback, useEffect, useMemo, useRef, useState } from "react";
import { useTranslation } from "react-i18next";
import { useQueryClient } from "@tanstack/react-query";
import { Button } from "@heroui/react";
import {
  useEntry,
  useMarkAsRead,
  useMarkAsStarred,
} from "@/hooks/useEntries";
import { useAISettings } from "@/hooks/useAISettings";
import { useFeeds } from "@/hooks/useFeeds";
import { useGeneralSettings } from "@/hooks/useGeneralSettings";
import { useEntryContentScroll } from "@/hooks/useEntryContentScroll";
import {
  useEntryOpenFeedback,
  useEntryReadCompleteFeedback,
} from "@/hooks/useEntryFeedback";
import { useScrollToTop } from "@/hooks/useScrollToTop";
import { useReadability } from "@/hooks/useReadability";
import { useAISummary } from "@/hooks/useAISummary";
import { useAITranslation } from "@/hooks/useAITranslation";
import { useTextToSpeech } from "@/hooks/useTextToSpeech";
import { useUISettingKey, setUISetting } from "@/hooks/useUISettings";
import { useTranslationStore } from "@/stores/translation-store";
import { showToast } from "@/stores/toast-store";
import { EntryContentHeader } from "./EntryContentHeader";
import { EntryContentBody } from "./EntryContentBody";
import { EntryToc } from "./EntryToc";
import { OriginalSiteView } from "./OriginalSiteView";
import { ReadingProgressBar } from "./ReadingProgressBar";
import { SpeechPlayerBar } from "./SpeechPlayerBar";
import { segmentArticle, type SpeechSegment } from "@/lib/speech/segment";
import {
  normalizeSpeechRateForRoute,
  speechRatesForRoute,
} from "@/lib/speech/rate";
import { usesRealtimeTTS } from "@/lib/speech/tts-defaults";
import { MobileEntryEdgePeek } from "@/components/mobile/MobileEntryEdgePeek";
import { deferUnreadRemovals } from "@/components/entry-list/deferred-removal";
import { isPlainKey, isTypingTarget } from "@/lib/keyboard";
import { findCachedListEntry } from "@/lib/entry-cache";
import { isWeChatArticleUrl } from "@/lib/wechat";
import { resolveEntryAutoTranslate } from "@/lib/auto-translate";
import { useReadDecisionSetting } from "@/hooks/useReadDecisionSetting";
import { cn } from "@/lib/utils";
import type { ListViewType } from "@/types/api";

interface EntryContentProps {
  entryId: string | null;
  isMobile?: boolean;
  /** 37-1：当前中栏的内容类型。社交视图的正文页用「无标题 + 订阅源头像」的页头 */
  contentType?: ListViewType;
  /**
   * 已读判定按哪个视图解析（默认跟随 contentType）。推荐视图点开条目复用各类型详情时
   * 传 "recommended"，让「外观 → 按视图设置 → 推荐 → 已读判定」对详情生效。
   */
  readDecisionView?: ListViewType;
  /**
   * 39-1：**内嵌模式** —— 渲染在别处的容器里（通知视图的时间线展开容器），而不是
   * 自己占满一栏。此时：工具栏改成 `sticky` 顶在容器顶部、**不自带滚动容器**
   * （滚动由宿主容器负责）、**不渲染大纲**（大纲由宿主挂在 `relative` 包装上，
   * 因为 `EntryToc` 是 `absolute inset-y-0`，得对着可见区域而不是滚动内容）、
   * **不渲染阅读进度条**（进度条锁在第三栏工具栏正下方，内嵌没有那个位置）。
   */
  embedded?: boolean;
  /** 内嵌模式：宿主的滚动容器。用于判断「吸顶态」并驱动工具栏标题的浮出 */
  containerRef?: React.RefObject<HTMLDivElement | null>;
  onBack?: () => void;
  /** 28-5：桌面正文区左上角的关闭按钮（与移动端 onBack 同位置，图标用 X） */
  onClose?: () => void;
  /** 内嵌 sticky 时距视口顶的偏移类（手机内联合列要避开列表固定顶栏） */
  headerStickyTopClassName?: string;
  /** 内嵌在列表里时也要显示目录与阅读进度（「向下」合列） */
  showAuxiliary?: boolean;
  /**
   * 内嵌时工具栏背景层是否保留 backdrop-blur。卡片档会给背景层自带顶部圆角
   * （`headerBackgroundRoundedTop`），因此可以保留磨砂。缺省跟随 `embedded`：
   * 内嵌阅读器（通知时间线等）不保留，独立第三栏保留；由 App 对卡片档显式传 true。
   */
  headerBackgroundBlur?: boolean;
  /**
   * 内嵌时工具栏背景层自带 12px 顶部圆角（卡片档 + 正文栏非贴顶）。配合保留磨砂，
   * 让 `backdrop-filter` 输出被自身圆角裁住，避免盖住卡片圆角。
   */
  headerBackgroundRoundedTop?: boolean;
  /** 桌面第三栏悬浮目录：贴左 / 贴右（来自 shared 设置，默认右） */
  tocSide?: "left" | "right";
  /** 桌面第三栏：进入文章时目录是否默认展开（来自设置） */
  tocDefaultExpanded?: boolean;
  /** 桌面第三栏：目录垂直位置比例 0–1 */
  tocOffsetY?: number;
  /** 桌面第三栏：目录是否固定（固定后正文向对侧让位） */
  tocPinned?: boolean;
  /** 桌面第三栏：拖动/固定切换时回写偏好 */
  onTocChange?: (next: {
    side?: "left" | "right";
    offsetY?: number;
    pinned?: boolean;
  }) => void;
}

export function EntryContent({
  entryId,
  isMobile,
  contentType,
  readDecisionView,
  embedded = false,
  containerRef,
  onBack,
  onClose,
  headerStickyTopClassName,
  showAuxiliary = false,
  headerBackgroundBlur,
  headerBackgroundRoundedTop,
  tocSide = "right",
  tocDefaultExpanded = false,
  tocOffsetY = 0.5,
  tocPinned = false,
  onTocChange,
}: EntryContentProps) {
  const { t } = useTranslation();
  const queryClient = useQueryClient();
  const {
    data: queryEntry,
    isLoading,
    isError,
    refetch,
  } = useEntry(entryId);
  const fallbackEntry = useMemo(() => {
    if (!isError || entryId === null) return undefined;
    return findCachedListEntry(queryClient, entryId);
  }, [isError, entryId, queryClient]);
  const entry = queryEntry ?? fallbackEntry;
  const cachePreviewNotice =
    !queryEntry && fallbackEntry ? t("entry.content_from_cache") : undefined;
  const { data: aiSettings } = useAISettings();
  const { data: generalSettings } = useGeneralSettings();
  const { mutate: markAsRead } = useMarkAsRead();
  const { mutate: markAsStarred } = useMarkAsStarred();
  const { marksReadOnOpenFor } = useReadDecisionSetting();
  const autoMarkOnOpen = marksReadOnOpenFor(readDecisionView ?? contentType);
  const { scrollRef, isAtTop, scrollNode } = useEntryContentScroll(entryId);
  // #13 在阅读栏里直接加载原站
  const [showOriginalSite, setShowOriginalSite] = useState(false);
  // 桌面悬浮目录：目录当前是否真的展开（由 EntryToc 的展开/收起回写）。
  // 固定态让位必须同时满足「已固定且当前确实展开」，否则收起成目录条时正文会白留一条。
  const [tocOpen, setTocOpen] = useState<boolean>(Boolean(tocDefaultExpanded));
  useEffect(() => {
    setTocOpen(Boolean(tocDefaultExpanded));
  }, [tocDefaultExpanded]);
  /** 编辑外观（阶段⑥）：开关在工具栏，状态提到父级，Header 与 Body 共享 */
  const [inlineEditMode, setInlineEditMode] = useState(false);
  const canInlineEdit = !embedded && contentType !== "social";
  useEffect(() => {
    if (!canInlineEdit) setInlineEditMode(false);
  }, [canInlineEdit]);
  useEffect(() => {
    setInlineEditMode(false);
  }, [entryId]);
  // 微信公众号拒绝被 iframe 内嵌，改由后端插件代理出可内嵌的 HTML。
  const originalSiteSrc =
    entry?.url && isWeChatArticleUrl(entry.url)
      ? `/api/entries/${entry.id}/original-site`
      : entry?.url;

  useScrollToTop(scrollNode, "entrycontent");

  /**
   * 39-1（内嵌模式）：宿主的滚动容器才是真正的滚动节点。
   * `useEntryContentScroll` 的 `scrollRef/isAtTop` 是给「自己占一栏」那套用的，
   * 内嵌时不能挂自己的滚动容器（会多出一层滚动条），所以吸顶态自己从宿主容器量。
   */
  const [embeddedAtTop, setEmbeddedAtTop] = useState(true);
  useEffect(() => {
    if (!embedded) return undefined;
    const node = containerRef?.current;
    if (!node) return undefined;
    const update = () => setEmbeddedAtTop(node.scrollTop < 48);
    update();
    node.addEventListener("scroll", update, { passive: true });
    return () => node.removeEventListener("scroll", update);
  }, [embedded, containerRef, entryId]);
  const headerAtTop = embedded ? embeddedAtTop : isAtTop;
  // 内联合列：正文滚动容器是宿主列表容器，目录/进度条都要对着它
  const [hostScrollNode, setHostScrollNode] = useState<HTMLDivElement | null>(null);
  useEffect(() => {
    if (!embedded) return undefined;
    const update = () => setHostScrollNode(containerRef?.current ?? null);
    update();
    const raf = requestAnimationFrame(update);
    return () => cancelAnimationFrame(raf);
  }, [embedded, containerRef, entryId]);
  const auxScrollNode = embedded ? hostScrollNode : scrollNode;

  // Track entries marked as read to trigger list removal on switch
  const markedAsReadRef = useRef<Set<string>>(new Set());
  // 自动「打开即已读」每篇文章只做一次：否则手动切回未读（快捷键 m）会被立刻改回已读
  const autoMarkedEntryRef = useRef<string | null>(null);
  /** 手机内联合列：整段正文根节点，用来按视口算阅读进度（文档滚动，宿主容器不滚） */
  const contentRootRef = useRef<HTMLDivElement>(null);

  // 阅读反馈埋点：打开一次；正文滚动 ≥90% 上报一次（播客进度走播放器 store）。
  useEntryOpenFeedback(entryId);
  useEntryReadCompleteFeedback(
    entryId,
    auxScrollNode,
    embedded && showAuxiliary && isMobile ? contentRootRef : undefined,
  );

  const { data: feeds = [] } = useFeeds();
  // #5/#8 订阅级覆盖 + 条目级规则标记，口径与 autoSummary 对齐（唯一解析器）
  const autoTranslate = resolveEntryAutoTranslate({
    entry,
    feed: feeds.find((f) => f.id === entry?.feedId),
    aiSettings,
  });
  const targetLanguage = aiSettings?.summaryLanguage ?? "zh-CN";
  // 问题③：正文页顶栏按钮的 Tooltip 与列表徽章同口径，需要 status 里的 usage 元数据。
  const summaryUsage = useTranslationStore((state) =>
    entryId ? state.getSummaryStatus?.(entryId, targetLanguage) : undefined,
  );
  const translationUsage = useTranslationStore((state) =>
    entryId ? state.getStatus?.(entryId, targetLanguage)?.content : undefined,
  );
  // 订阅级覆盖优先（#8）：这个源单独设过「阅读模式 / 原文」就听它的，否则跟随全局
  const feedReaderMode = entry
    ? feeds.find((feed) => feed.id === entry.feedId)?.readerMode
    : undefined;
  const autoReadability =
    feedReaderMode ?? generalSettings?.autoReadability ?? false;
  // 订阅级覆盖优先（#5）；规则动作 summarize 打的条目级标记最大（它本来就是为这条打的）
  const feedAutoSummary = entry
    ? feeds.find((feed) => feed.id === entry.feedId)?.autoSummary
    : undefined;
  const autoSummary = entry?.autoSummary
    ? true
    : (feedAutoSummary ?? aiSettings?.autoSummary ?? false);

  // Readability hook
  const {
    isReadableLoading,
    readabilitySettled,
    readableContent,
    readableError,
    isReadableActive,
    baseContent,
    handleToggleReadable,
    handleForceRefreshReadable,
    handleRescoreQuality,
    isRescoringQuality,
  } = useReadability({ entry, autoReadability });

  // 处理顺序：全文抓取 → 翻译 → 摘要。
  // 自动翻译先等阅读模式收敛，避免拿源摘要先翻一遍、全文回来又重翻。
  const readabilityPending = autoReadability && !readabilitySettled;

  // AI Translation hook
  const {
    isTranslating,
    translationSettled,
    hasTranslation,
    translationDisabled,
    displayTitle,
    translatedContentBlocks,
    combinedTranslatedContent,
    translationError,
    handleToggleTranslation,
  } = useAITranslation({
    entry,
    isReadableActive,
    readableContent,
    autoTranslate: autoTranslate && !readabilityPending,
    targetLanguage,
  });

  // AI Summary hook：等全文与翻译都收敛后再生成；有译文时基于译文（目标语言）。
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
      autoSummary,
      targetLanguage,
      translatedContent: combinedTranslatedContent,
      translatedTitle: displayTitle,
      readabilityPending,
      isReadableLoading,
      translationSettled,
      isTranslating,
    });

  // 56：文本朗读（浏览器 Web Speech API）。分段懒构建：点「朗读」时才从正文 DOM 切段。
  const ttsRate = useUISettingKey("ttsRate");
  const ttsVoiceURI = useUISettingKey("ttsVoiceURI");
  // PART 3：引擎（浏览器 / 云端）与云端音色来源。
  const ttsEngine = useUISettingKey("ttsEngine");
  const ttsCloudVoice = useUISettingKey("ttsCloudVoice");
  const ttsCloudModel = useUISettingKey("ttsCloudModel");
  const ttsProviderId = useUISettingKey("ttsProviderId");
  // 与后端路由同口径：云端且实际走 Realtime 时，语速可选项上限收紧到 1.5×。
  const ttsProviderBaseUrl =
    aiSettings?.providers?.find((item) => item.id === ttsProviderId)?.baseUrl ||
    aiSettings?.baseUrl ||
    "";
  const ttsUsesRealtime =
    (ttsEngine ?? "browser") === "cloud" &&
    usesRealtimeTTS(ttsProviderBaseUrl, ttsCloudModel);
  const ttsRateOptions = speechRatesForRoute(ttsUsesRealtime);
  const effectiveTtsRate = normalizeSpeechRateForRoute(
    ttsRate,
    ttsUsesRealtime,
  );
  // 稳定的空初始分段：真正的片段由 segmentNow() 通过 reloadSegments 灌入，
  // 避免每次渲染传新数组导致 hook 误判「外部 segments 变更」而停掉播放。
  const emptySpeechSegments = useMemo<SpeechSegment[]>(() => [], []);
  const tts = useTextToSpeech({
    segments: emptySpeechSegments,
    rate: effectiveTtsRate,
    engine: ttsEngine ?? "browser",
    voiceURI: ttsEngine === "cloud" ? undefined : ttsVoiceURI,
    cloudProvider: ttsProviderId || undefined,
    cloudVoice: ttsCloudVoice || undefined,
    cloudModel: ttsCloudModel || undefined,
    onError: (message) => {
      console.warn("[tts] browser speech error:", message);
      showToast(t("entry.tts_error"));
    },
  });
  const [speechBarVisible, setSpeechBarVisible] = useState(false);
  // 朗读分段缓存：effect 里据 tts.index 找到当前段对应的 DOM 元素做高亮/滚动。
  const speechSegmentsRef = useRef<SpeechSegment[]>([]);
  const speakingElRef = useRef<HTMLElement | null>(null);

  const segmentNow = useCallback((): SpeechSegment[] => {
    const prose = contentRootRef.current?.querySelector<HTMLElement>(
      '[data-slot="article-prose"]',
    );
    const segs = segmentArticle(prose ?? null);
    speechSegmentsRef.current = segs;
    tts.reloadSegments(segs);
    return segs;
  }, [tts]);

  const handleToggleSpeak = useCallback(() => {
    if (!tts.supported) {
      showToast(t("entry.tts_unsupported"));
      return;
    }
    // 再次点工具栏「朗读」= 关闭朗读（停止并收起底栏），不是暂停；
    // 暂停/继续由底栏自己的播放按钮负责。
    if (tts.status === "playing" || tts.status === "paused") {
      tts.stop();
      setSpeechBarVisible(false);
      return;
    }
    const segs = segmentNow();
    if (segs.length === 0) {
      showToast(t("entry.tts_no_content"));
      return;
    }
    setSpeechBarVisible(true);
    tts.play(0);
  }, [tts, segmentNow, t]);

  const handleStopSpeak = useCallback(() => {
    tts.stop();
    setSpeechBarVisible(false);
  }, [tts]);
  // 当前朗读段高亮 + 自动滚动到视区中央。
  useEffect(() => {
    const prev = speakingElRef.current;
    if (prev) prev.classList.remove("tts-speaking");
    speakingElRef.current = null;
    if (tts.status === "idle") return;
    const el = speechSegmentsRef.current[tts.index]?.element ?? null;
    if (!el) return;
    el.classList.add("tts-speaking");
    speakingElRef.current = el;
    el.scrollIntoView({ block: "center", behavior: "smooth" });
  }, [tts.index, tts.status]);

  // 离开正文/卸载时清掉高亮，避免样式残留。
  useEffect(() => {
    return () => {
      speakingElRef.current?.classList.remove("tts-speaking");
      speakingElRef.current = null;
    };
  }, []);


  // 切换文章时停掉上一篇文章的朗读，避免「读着 A 切到 B 还在念」。
  useEffect(() => {
    tts.stop();
    setSpeechBarVisible(false);
    // tts 每次渲染是新对象，只在 entryId 变化时触发
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [entryId]);

  // Mark as read when entry is loaded
  // Use skipInvalidate to prevent list item from disappearing immediately
  // 39-1：内嵌模式下已读由宿主负责（时间线的 handleSelect 自己标），
  // 这里再标一次会走两遍写库 + 两条 deferred 记录，所以整段跳过。
  useEffect(() => {
    if (embedded) return;
    // 「手动标记已读」档：打开正文不自动标已读
    if (!autoMarkOnOpen) return;
    // 只有真实详情加载成功才自动标已读；错误降级预览（queryEntry 为空）不能触发，
    // 否则 PATCH 失败后 markedAsReadRef 仍会把它从未读列表摘掉（表现为「打开即消失」）。
    if (!queryEntry || autoMarkedEntryRef.current === queryEntry.id) return;
    autoMarkedEntryRef.current = queryEntry.id;
    if (!queryEntry.read) {
      markedAsReadRef.current.add(queryEntry.id);
      markAsRead({ id: queryEntry.id, read: true, skipInvalidate: true });
    }
  }, [queryEntry, markAsRead, embedded, autoMarkOnOpen]);

  // 快捷键 g：切换阅读模式（原文 / Readability）
  useEffect(() => {
    const handleKeyDown = (event: KeyboardEvent) => {
      if (!entry) return;
      if (isTypingTarget(event.target)) return;
      if (!isPlainKey(event)) return;
      if (event.key.toLowerCase() !== "g") return;
      event.preventDefault();
      handleToggleReadable();
    };

    window.addEventListener("keydown", handleKeyDown);
    return () => window.removeEventListener("keydown", handleKeyDown);
  }, [entry, handleToggleReadable]);

  // 24-1：点开看过的条目**离列表才摘** —— 卸载时只记到 deferred-removal
  //（记本体 + 下标，`resetKey` 变才摘），不再当场 removeFromUnreadList。
  // 滚动标已读（useScrollMarkRead）一行不动。
  // Note: EntryContent uses key={entryId} in App.tsx, so it unmounts/remounts on switch
  useEffect(() => {
    const markedAsReadSet = markedAsReadRef.current;
    return () => {
      if (markedAsReadSet.size > 0) {
        deferUnreadRemovals(queryClient, markedAsReadSet);
        markedAsReadSet.clear();
      }
    };
  }, [queryClient]);

  const handleToggleStarred = useCallback(() => {
    if (entry) {
      markAsStarred({ id: entry.id, starred: !entry.starred });
    }
  }, [entry, markAsStarred]);

  /**
   * 23-2：正文工具栏的「标为已读 / 标为未读」。
   * 取值语义与条目右键菜单、社交悬停操作条一致（`readToggleAction`），
   * 也与快捷键 `m` 一样直接写库（不带 skipInvalidate）。
   */
  const handleToggleRead = useCallback(() => {
    if (!entry) return;
    markAsRead({ id: entry.id, read: !entry.read });
  }, [entry, markAsRead]);

  // Determine display content
  const displayContent = combinedTranslatedContent ?? baseContent;
  const highlightContent = combinedTranslatedContent ?? baseContent ?? "";

  if (entryId === null) {
    return <EntryContentEmpty message={t("entry.select_article")} />;
  }

  if (isLoading) {
    return <EntryContentSkeleton />;
  }

  if (!entry) {
    // entryId 有值却拿不到条目：详情请求失败（旧条目已被清理/断网等），
    // 不能再显示「选择一篇文章」误导用户。
    return (
      <EntryContentEmpty
        message={
          isError ? t("entry.load_failed") : t("entry.select_article")
        }
        onRetry={isError ? () => void refetch() : undefined}
        retryLabel={t("entry.retry")}
      />
    );
  }

  // 桌面第三栏固定态：正文向对侧让出一栏给目录（约 240px，容纳 224px 面板）。
  // 只有「已固定 + 当前确实展开」才让位；收起成目录条 / 移动端 / 嵌入模式都不留白。
  const tocReservePx = !isMobile && !embedded && tocPinned && tocOpen ? 240 : 0;

  const entryBody = (
    <EntryContentBody
      entry={entry}
      displayTitle={displayTitle}
      isSocial={contentType === "social"}
      /** 39-1：内嵌时用自己的滚动容器会多一层滚动条 —— 传 null，滚动归宿主 */
      scrollRef={embedded ? noopRef : scrollRef}
      scrollNode={embedded ? null : scrollNode}
      embedded={embedded}
      editMode={inlineEditMode}
      displayContent={displayContent}
      displayBlocks={translatedContentBlocks}
      highlightContent={highlightContent}
      aiSummary={aiSummary}
      isLoadingSummary={isLoadingSummary}
      summaryError={summaryError}
      onRegenerateSummary={handleRegenerateSummary}
      notice={cachePreviewNotice}
    />
  );

  return (
    <div
      ref={contentRootRef}
      className={cn(
        "relative flex w-full flex-col",
        embedded ? "min-h-0" : "h-full overflow-hidden",
      )}
    >
      <EntryContentHeader
        entry={entry}
        displayTitle={displayTitle}
        isAtTop={headerAtTop}
        isReadableActive={isReadableActive}
        isLoading={isReadableLoading}
        error={readableError}
        onToggleReadable={handleToggleReadable}
        onToggleStarred={handleToggleStarred}
        onToggleRead={handleToggleRead}
        isLoadingSummary={isLoadingSummary}
        hasSummary={!!aiSummary}
        onToggleSummary={handleToggleSummary}
        onRegenerateSummary={handleRegenerateSummary}
        onRescoreQuality={handleRescoreQuality}
        isRescoringQuality={isRescoringQuality}
        summaryError={summaryError}
        summaryUsage={summaryUsage}
        isTranslating={isTranslating}
        hasTranslation={hasTranslation}
        translationDisabled={translationDisabled}
        onToggleTranslation={handleToggleTranslation}
        onToggleSpeak={handleToggleSpeak}
        isSpeaking={tts.status === "playing"}
        translationError={translationError}
        translationUsage={translationUsage}
        isMobile={isMobile}
        inlineEditVisible={canInlineEdit}
        inlineEditMode={inlineEditMode}
        onToggleInlineEdit={() => setInlineEditMode((value) => !value)}
        onBack={onBack}
        onClose={onClose}
        isOriginalSiteActive={showOriginalSite}
        onToggleOriginalSite={() => setShowOriginalSite((value) => !value)}
        onForceRefreshReadable={handleForceRefreshReadable}
        /** 39-1：内嵌时工具栏跟宿主容器一起滚（sticky），第三栏那套是 absolute 盖在面板上 */
        sticky={embedded}
        stickyTopClassName={headerStickyTopClassName}
        mobileInlineSticky={embedded && Boolean(isMobile)}
        /** 卡片档内联合列现在也保留磨砂；靠背景层自带顶部圆角避免缺块 */
        backgroundBlur={headerBackgroundBlur ?? !embedded}
        backgroundTopRadius={headerBackgroundRoundedTop ?? false}
      />
      {/* 23-4：阅读进度条锁在工具栏（h-12 = 48px）正下方。
          跟着真实滚动容器（正文那个元素滚动）走；看原站时滚的是 iframe，进度条没有意义。
          39-1：内嵌模式下没有「工具栏正下方」这个位置，跳过 */}
      {!showOriginalSite && (!embedded || showAuxiliary) && (
        <ReadingProgressBar
          scrollNode={auxScrollNode}
          resetKey={entryId}
          sticky={embedded && showAuxiliary}
          rangeRef={embedded && showAuxiliary && isMobile ? contentRootRef : undefined}
        />
      )}
      {showOriginalSite && entry.url ? (
        <OriginalSiteView url={entry.url} frameSrc={originalSiteSrc} />
      ) : (
        // 正文外层常驻：固定/取消固定只改 padding，不重建节点（避免 iframe / 选区丢失）
        <div
          className="flex min-h-0 flex-1 flex-col"
          style={{
            // 移植草图的「正文让位」动画：固定目录时正文平滑让出/收回一栏（220ms）
            ...(tocReservePx > 0
              ? tocSide === "left"
                ? { paddingLeft: tocReservePx }
                : { paddingRight: tocReservePx }
              : {}),
            transition: "padding 220ms cubic-bezier(0.2, 0.8, 0.2, 1)",
          }}
        >
          {entryBody}
        </div>
      )}
      {/* 39-1：大纲是 `absolute inset-y-0`，内嵌时要对着宿主容器的可见区域，
          由宿主挂在自己的 `relative` 包装上并传 `containerRef` 过来 */}
      {(!embedded || showAuxiliary) && (
        <EntryToc
          scrollNode={auxScrollNode}
          entryId={entryId}
          isMobile={Boolean(isMobile)}
          fixedInline={embedded && showAuxiliary}
          tocSide={tocSide}
          tocDefaultExpanded={tocDefaultExpanded}
          tocOffsetY={tocOffsetY}
          tocPinned={tocPinned}
          onTocChange={onTocChange}
          onExpandedChange={setTocOpen}
        />
      )}
      {isMobile && !embedded && !showOriginalSite && (
        <MobileEntryEdgePeek
          entryId={entryId}
          scrollNode={scrollNode}
          rootRef={contentRootRef}
        />
      )}
      {speechBarVisible && (
        <SpeechPlayerBar
          status={tts.status}
          index={tts.index}
          total={tts.total}
          progress={tts.progress}
          rate={tts.rate}
          rates={ttsRateOptions}
          supported={tts.supported}
          mobile={Boolean(isMobile)}
          onPlay={() => {
            if (tts.status === "paused") tts.resume();
            else tts.play(0);
          }}
          onPause={tts.pause}
          onStop={handleStopSpeak}
          onPrev={tts.prev}
          onNext={tts.next}
          onRateChange={(nextRate) => {
            setUISetting("ttsRate", nextRate);
            tts.setRate(nextRate);
          }}
        />
      )}
    </div>
  );
}

const noopRef: React.RefCallback<HTMLDivElement> = () => {};

function EntryContentEmpty({
  message,
  onRetry,
  retryLabel,
}: {
  message: string;
  onRetry?: () => void;
  retryLabel?: string;
}) {
  return (
    <div className="flex h-full flex-col">
      <div className="flex h-12 items-center px-6" />
      <div className="flex flex-1 items-center justify-center">
        <div className="text-center text-muted-foreground">
          <svg
            className="mx-auto size-12 opacity-50"
            fill="none"
            stroke="currentColor"
            viewBox="0 0 24 24"
          >
            <path
              strokeLinecap="round"
              strokeLinejoin="round"
              strokeWidth={1.5}
              d="M9 12h6m-6 4h6m2 5H7a2 2 0 01-2-2V5a2 2 0 012-2h5.586a1 1 0 01.707.293l5.414 5.414a1 1 0 01.293.707V19a2 2 0 01-2 2z"
            />
          </svg>
          <p className="mt-2 text-sm">{message}</p>
          {onRetry && (
            <Button
              className="mt-4"
              size="sm"
              variant="primary"
              onPress={onRetry}
            >
              {retryLabel}
            </Button>
          )}
        </div>
      </div>
    </div>
  );
}

function EntryContentSkeleton() {
  return (
    <div className="relative flex h-full flex-col animate-pulse">
      <div className="absolute inset-x-0 top-0 z-20">
        <div className="h-12" />
      </div>
      <div className="flex-1 overflow-auto">
        <div className="mx-auto w-full max-w-[720px] px-6 pb-20 pt-16">
          <div className="mb-10 space-y-5">
            <div className="h-10 w-3/4 rounded bg-secondary" />
            <div className="flex gap-6">
              <div className="h-4 w-24 rounded bg-secondary" />
              <div className="h-4 w-32 rounded bg-secondary" />
            </div>
            <hr className="border-border/60" />
          </div>
          <div className="space-y-4">
            <div className="h-4 w-full rounded bg-secondary" />
            <div className="h-4 w-full rounded bg-secondary" />
            <div className="h-4 w-3/4 rounded bg-secondary" />
            <div className="h-4 w-full rounded bg-secondary" />
            <div className="h-4 w-5/6 rounded bg-secondary" />
          </div>
        </div>
      </div>
    </div>
  );
}
