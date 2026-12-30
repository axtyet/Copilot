import { Fragment, useEffect, useRef, useState, type ReactNode, type RefCallback, type MouseEvent as ReactMouseEvent } from "react";
import { useTranslation } from "react-i18next";
import { useEntryMeta } from "@/hooks/useEntryMeta";
import { useFeeds } from "@/hooks/useFeeds";
import { apiUrl } from "@/lib/server-url";
import { isSafeUrl } from "@/lib/url";
import type { ArticleContentBlock } from "@/components/ui/article-content";
import { cn } from "@/lib/utils";
import { findInlineRole, roleElements } from "@/lib/inline-role";
import type { ReadingRole } from "@/lib/reading-style";
import { CalendarIcon, ClockIcon } from "@/components/ui/icons";
import { FeedIcon } from "@/components/ui/feed-icon";
import { PluginSlot } from "@/plugins/PluginSlot";
import { PluginSidebar } from "@/plugins/PluginSidebar";
import { EntryCommentSlot } from "@/components/comments/EntryComments";
import { AreaMount } from "@/plugins/AreaHost";
import { useEntryDecorations } from "@/components/reader/useEntryDecorations";
import { useReaderTextRange } from "@/components/reader/useReaderTextRange";
import { AiSummaryBox } from "./AiSummaryBox";
import { BackToTopButton } from "./BackToTopButton";
import { ArticleProse } from "./ArticleProse";
import { ReadingInlineInspector, type InlineAnchor } from "./ReadingInlineInspector";
import { SocialAuthorHeader } from "./SocialAuthorHeader";
import { QualityBadges } from "@/components/entry-list/quality-badges";
import { useListQualityLabels } from "@/hooks/useListQualityLabels";
import { useQualityStore } from "@/stores/quality-store";
import type { Entry } from "@/types/api";

interface EntryContentBodyProps {
  entry: Entry;
  displayTitle?: string | null;
  /** 37-1/37-2：社交视图换成「无标题 + 订阅源头像」的页头（文章视图一行不动） */
  isSocial?: boolean;
  /**
   * 39-1：内嵌在别处的滚动容器里（通知视图的时间线展开容器）。
   * 两处要变：① 外层不能再当滚动容器（否则和宿主容器**套两层滚动条**），
   * ② 上下留白是第三栏为工具栏/回到顶部按钮预留的，内嵌时工具栏是 `sticky`
   * 占自身流内高度的，不需要那么大。
   */
  embedded?: boolean;
  scrollRef: RefCallback<HTMLDivElement>;
  scrollNode?: HTMLDivElement | null;
  displayContent: string | null | undefined;
  displayBlocks?: ArticleContentBlock[] | null;
  highlightContent?: string;
  aiSummary?: string | null;
  isLoadingSummary?: boolean;
  summaryError?: string | null;
  /** 右键摘要「重新摘要」 */
  onRegenerateSummary?: () => void;
  /** 降级提示（如正文来自列表缓存、可能被截断） */
  notice?: string;
  /** 编辑外观模式：由父级工具栏统一开关 */
  editMode?: boolean;
  /** 是否渲染「回到顶部」按钮（移动端 pager 邻页传 false，避免 fixed 按钮叠露在屏幕角） */
  showBackToTop?: boolean;
  /** issue #31：正文为空时正文空态里的「查看原文网站」直达按钮 */
  onOpenOriginalSite?: () => void;
}

export function EntryContentBody({
  entry,
  displayTitle,
  isSocial = false,
  embedded = false,
  scrollRef,
  scrollNode,
  displayContent,
  displayBlocks,
  highlightContent,
  aiSummary,
  isLoadingSummary,
  summaryError,
  onRegenerateSummary,
  notice,
  editMode: editModeProp,
  showBackToTop = true,
  onOpenOriginalSite,
}: EntryContentBodyProps) {
  const { t } = useTranslation();
  const { publishedLong, readingTime } = useEntryMeta(entry, displayContent);
  const { data: feeds = [] } = useFeeds();
  const sourceFeed = feeds.find((feed) => feed.id === entry.feedId);
  // issue #12 阶段二：正文页也显示质量标记。单独取这一条的质量标签（进入详情页时按需拉一次）。
  useListQualityLabels({ entries: [entry], enabled: true, resetKey: entry.id });
  const qualityLabel = useQualityStore((state) => state.labels[entry.id]);
  const [iconFailed, setIconFailed] = useState(false);
  useEffect(() => {
    setIconFailed(false);
  }, [entry.feedId, sourceFeed?.iconPath]);
  const title = displayTitle ?? entry.title ?? t("entry.untitled");

  // ── 正文就地编辑（阶段④）────────────────────────────────────────────
  // 只在完整文章视图开放（内嵌时间线/社交视图不显示开关），避免抢走宿主交互。
  const canInlineEdit = !embedded && !isSocial;
  const articleRef = useRef<HTMLElement | null>(null);
  const editMode = editModeProp ?? false;
  const [inlineTarget, setInlineTarget] = useState<
    { role: ReadingRole; anchor: InlineAnchor } | null
  >(null);
  // 同类联动高亮：悬浮某元素时给文中「同角色」的全部元素都加描边。
  // 用 ref 记录当前已高亮的角色与元素集合，避免每次 mousemove 都全量查询；
  // 高频移动用 requestAnimationFrame 合并，一帧内只按最终角色应用一次。
  const hoverRoleRef = useRef<ReadingRole | null>(null);
  const hoverElsRef = useRef<Element[]>([]);
  const hoverRafRef = useRef<number | null>(null);
  const pendingRoleRef = useRef<ReadingRole | null>(null);

  const clearHover = () => {
    if (hoverRafRef.current !== null) {
      cancelAnimationFrame(hoverRafRef.current);
      hoverRafRef.current = null;
    }
    pendingRoleRef.current = null;
    for (const el of hoverElsRef.current) el.classList.remove("reading-role-hit");
    hoverElsRef.current = [];
    hoverRoleRef.current = null;
  };

  // 按角色把描边套到全部同类元素上；role 未变时直接返回（不重算）。
  const applyHoverRole = (role: ReadingRole | null) => {
    if (role === hoverRoleRef.current) return;
    for (const el of hoverElsRef.current) el.classList.remove("reading-role-hit");
    hoverElsRef.current = [];
    hoverRoleRef.current = role;
    if (!role || !articleRef.current) return;
    const els = roleElements(articleRef.current, role);
    for (const el of els) el.classList.add("reading-role-hit");
    hoverElsRef.current = els;
  };

  // 卸载时清掉可能残留的描边与待执行的动画帧。
  useEffect(() => {
    return () => {
      if (hoverRafRef.current !== null) cancelAnimationFrame(hoverRafRef.current);
      hoverElsRef.current.forEach((el) => el.classList.remove("reading-role-hit"));
      hoverElsRef.current = [];
    };
  }, []);

  // 退出编辑态（工具栏关掉开关）时清掉描边/浮层。
  useEffect(() => {
    if (!editMode) {
      clearHover();
      setInlineTarget(null);
    }
  }, [editMode, clearHover]);

  // 只负责给 <html> 打标记（CSS 兜底用），卸载时移除。
  useEffect(() => {
    if (editMode) document.documentElement.classList.add("reading-edit-active");
    else document.documentElement.classList.remove("reading-edit-active");
    return () => document.documentElement.classList.remove("reading-edit-active");
  }, [editMode]);

  const handleEditClick = (event: ReactMouseEvent) => {
    if (!editMode || !articleRef.current) return;
    const hit = findInlineRole(event.target as Element, articleRef.current);
    if (!hit) return;
    // 编辑态下任何点击都不该触发链接跳转/选中文本。
    event.preventDefault();
    event.stopPropagation();
    // 打开检查器时把悬停高亮收敛到刚点中的角色（清掉之前的其它角色描边）。
    clearHover();
    applyHoverRole(hit.role);
    const rect = hit.el.getBoundingClientRect();
    setInlineTarget({
      role: hit.role,
      anchor: {
        left: rect.left,
        top: rect.top,
        right: rect.right,
        bottom: rect.bottom,
        width: rect.width,
        height: rect.height,
      },
    });
  };

  const handleEditHover = (event: ReactMouseEvent) => {
    if (!editMode || !articleRef.current) return;
    const hit = findInlineRole(event.target as Element, articleRef.current);
    const role = hit?.role ?? null;
    // 角色没变（在同类元素之间移动）且没有待执行的帧 → 高亮无需变化。
    if (role === pendingRoleRef.current && hoverRafRef.current === null) return;
    pendingRoleRef.current = role;
    if (hoverRafRef.current !== null) return;
    // 用一帧合并高频 mousemove：只按本帧最终角色查询一次同类元素。
    hoverRafRef.current = requestAnimationFrame(() => {
      hoverRafRef.current = null;
      applyHoverRole(pendingRoleRef.current);
    });
  };

  // 正文栏页头的署名行：把「源 / 作者 / 日期 / 阅读时长」里实际存在的字段收进数组，
  // 再统一用 `·` 分隔，避免出现孤立的间隔符。
  const bylineFields: { key: string; node: ReactNode }[] = [];
  if (sourceFeed?.title) {
    bylineFields.push({
      key: "source",
      node: (
        <span className="flex min-w-0 items-center gap-1.5">
          {sourceFeed.iconPath && !iconFailed ? (
            <img
              src={apiUrl(`/icons/${sourceFeed.iconPath}`)}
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
            {sourceFeed.title}
          </span>
        </span>
      ),
    });
  }
  if (entry.author) {
    bylineFields.push({
      key: "author",
      node: <span className="min-w-0 truncate">{entry.author}</span>,
    });
  }
  if (publishedLong) {
    bylineFields.push({
      key: "date",
      node: (
        <span className="inline-flex items-center gap-1">
          <CalendarIcon className="size-3.5 shrink-0 opacity-60" />
          <span className="tabular-nums">{publishedLong}</span>
        </span>
      ),
    });
  }
  if (readingTime) {
    bylineFields.push({
      key: "readingTime",
      node: (
        <span className="inline-flex items-center gap-1">
          <ClockIcon className="size-3.5 shrink-0 opacity-60" />
          {readingTime}
        </span>
      ),
    });
  }
  // issue #12 阶段二：已打分才在署名行挂质量标记（未打分不占位、不留孤立间隔符）。
  if (qualityLabel && !qualityLabel.error) {
    bylineFields.push({
      key: "quality",
      node: <QualityBadges entryId={entry.id} />,
    });
  }

  /**
   * 56-23：插件在正文上画的两样东西都锚在**同一个容器**上 —— `ArticleProse` 里那个
   * `data-slot="article-prose"`（正文 HTML 的宿主）。装饰的 rune 偏移、选中区间的 rune 偏移
   * 都按它的纯文本算，所以标题 / 日期行 / AI 摘要不会混进下标里。
   */
  const [bodyNode, setBodyNode] = useState<HTMLDivElement | null>(null);
  useEntryDecorations(entry.id, bodyNode, displayContent);
  const textRange = useReaderTextRange(bodyNode, entry.id);

  return (
    <div
      ref={scrollRef}
      className={
        embedded
          ? "entry-content-viewport [overflow-anchor:none]"
          : "entry-content-viewport flex-1 overflow-y-auto overscroll-y-none overscroll-x-none [overflow-anchor:none]"
      }
    >
      {/**
       * 56-23：正文里有选中文字时才出现的插件条（`entry.reader.body`）。
       * 没选中 → 整块不渲染（不占位、不留白）；有选中但没有插件贡献 → PluginSlot 回 null，
       * 外层靠 `empty:hidden` 收掉，也不会浮出一条空胶囊。
       * 用 `sticky` 而不是插进正文流里：滚动读长文时按钮要一直在手边。
       */}
      {textRange && (
        <div
          data-slot="selection-toolbar"
          className="empty:hidden sticky top-2 z-10 mx-auto flex w-fit max-w-full flex-wrap items-center gap-1 rounded-full border border-border/60 bg-overlay/90 px-2 py-1 shadow-nf backdrop-blur-xl"
        >
          <PluginSlot
            surface="entry.reader.body"
            variant="toolbar"
            selection={{ entryIds: [entry.id], textRange }}
          />
        </div>
      )}
      {/**
       * 移动端正文末尾留白：`pb-20`（80px）滚到底只剩一小截空档，最后几行贴得太紧。
       * 两档在移动端都给 10rem（160px）+ 安全区（「向下合列」的 embedded 外层另有
       * pb-10），滚到底还能把末尾段落继续往上抬；底栏若可见（56px + 安全区）扣掉后
       * 仍有约 104px ≈ 3.7 行正文的视觉留白。
       * 断点用 `md`（=768px）而不是 `sm`：`useMobileLayout` 的移动端界就是 768px，
       * 640–767px 仍走移动端布局，`sm:` 会让这段又只剩 24px。
       * `md` 起：非 embedded 恢复 80px，embedded 回到原来的 24px（桌面合列/时间线紧凑档）。
       */}
      {notice && (
        <div className="mx-auto w-full max-w-[clamp(45ch,60vw,65ch)] px-4 pt-4 sm:px-5">
          <p className="rounded-md border border-border/60 bg-secondary/60 px-3 py-2 text-xs text-muted-foreground">
            {notice}
          </p>
        </div>
      )}
      <article
        ref={articleRef}
        onClickCapture={canInlineEdit ? handleEditClick : undefined}
        onMouseMove={canInlineEdit ? handleEditHover : undefined}
        onMouseLeave={canInlineEdit ? clearHover : undefined}
        onDragStart={canInlineEdit && editMode ? (e: React.DragEvent) => e.preventDefault() : undefined}
        className={cn(
          "entry-content nf-enter mx-auto w-full max-w-[clamp(45ch,60vw,65ch)] min-w-0 overflow-x-hidden px-4 pb-[calc(10rem+env(safe-area-inset-bottom))] sm:px-5",
          embedded
            ? "pt-3 md:pb-6"
            : "pt-[calc(3.25rem+env(safe-area-inset-top))] sm:pt-20 md:pb-20",
          editMode && "reading-edit-mode",
        )}
      >
        {/* 37-2：社交视图不显示标题（社交条目的标题多半就是正文开头），作者行改用订阅源头像 */}
        {isSocial ? (
          <SocialAuthorHeader entry={entry} content={displayContent} />
        ) : (
        <header className="mb-6">
          <h1 className="entry-title text-foreground wrap-anywhere">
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

          {bylineFields.length > 0 && (
            <div className="entry-meta mt-4 flex flex-wrap items-center gap-x-2.5 gap-y-2 text-foreground/80">
              {bylineFields.map((field, index) => (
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
        )}

        <AiSummaryBox
          content={aiSummary ?? null}
          isLoading={isLoadingSummary}
          error={summaryError}
          onRegenerate={onRegenerateSummary}
        />

        <ArticleProse
          content={displayContent}
          blocks={displayBlocks}
          articleUrl={entry.url}
          highlightContent={highlightContent}
          fitImages={isSocial}
          bodyRef={setBodyNode}
          onOpenOriginalSite={onOpenOriginalSite}
        />
      </article>
      {/**
       * 评论区（`entry.detail.footer`）：优先宿主内置评论区；无匹配评论 provider 时
       * 回落旧 iframe 插件面板通道，两者都无则整块不渲染、不留空壳。
       * 宽度对齐正文栏，与阅读器排版一致。
       */}
      <div className="mx-auto w-full max-w-[clamp(45ch,60vw,65ch)] px-4 pb-8 sm:px-5">
        {/* 阅读器侧栏挂点：动作入口 / 沙箱面板，位于评论面板之上；无贡献时整块不占位 */}
        <PluginSidebar
          surface="reader.sidebar"
          entry={{
            id: entry.id,
            title: entry.title,
            url: entry.url,
            feedId: entry.feedId,
            contentType: entry.contentType ?? undefined,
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
            contentType: entry.contentType ?? undefined,
          }}
          scrollNode={scrollNode ?? null}
        />
        {/* K0 · F1：详情页脚挂点；没有贡献时 AreaMount 返回 null */}
        <AreaMount
          area="entry.detail.footer"
          variant="block"
          selection={{ entryIds: [entry.id] }}
        />
      </div>

      {inlineTarget && (
        <ReadingInlineInspector
          role={inlineTarget.role}
          anchor={inlineTarget.anchor}
          onClose={() => setInlineTarget(null)}
        />
      )}

      {scrollNode && showBackToTop && (
        <BackToTopButton scrollNode={scrollNode} />
      )}
    </div>
  );
}
