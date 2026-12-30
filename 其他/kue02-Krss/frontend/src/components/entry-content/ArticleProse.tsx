import {
  useCallback,
  useMemo,
  useRef,
  type CSSProperties,
  type RefObject,
} from "react";
import { useTranslation } from "react-i18next";
import { useCodeHighlight } from "@/hooks/useCodeHighlight";
import { removeContentSeparators } from "@/lib/social-content";
import { useUISettingKey } from "@/hooks/useUISettings";
import { useReadingStyleSheet } from "@/hooks/useReadingStyleSheet";
import { resolveReadingFontPair } from "@/lib/reading-fonts";
import { resolveReadingStyle } from "@/lib/reading-style";
import { ArticleContent } from "@/components/ui/article-content";
import type { ArticleContentBlock } from "@/components/ui/article-content";
import { ArticleIframe } from "@/components/ui/article-iframe";
import { resolveIframeSrc } from "@/components/ui/article-iframe";
import { ArticleVideo } from "@/components/ui/article-video";
import { EntryVideoContext, type EntryVideoHost } from "@/components/ui/entry-video-context";
import { isDirectVideoUrl } from "@/lib/video-embed";
import { cn } from "@/lib/utils";
import { ARTICLE_PROSE_CLASS } from "@/lib/prose-classes";

/**
 * 38 批：**正文页的排版管道**（字号 / 行高 / 阅读字体 / `removeContentSeparators` 规范化 /
 * 一整套 prose 覆盖类 / 代码高亮 / 外链箭头）。
 *
 * 原本这段只写在 `EntryContentBody` 里，而通知视图的时间线展开容器走的是另一个
 * 裸 `ArticleContent` + `prose-sm`（硬编码 14px / 24px），同一个条目在两个地方长得不一样
 * —— 用户报「通知视图下这个正文是个阉割版本」。
 *
 * 抽成组件是**同一份实现**而不是抄一份样式：第三栏正文页与时间线展开容器都渲染它，
 * 以后改排版只有一处要改，不会再漂回去。
 */
interface ArticleProseProps {
  content: string | null | undefined;
  /** 翻译后的分块内容（AI 翻译管道产出）；有就优先于 `content` */
  blocks?: ArticleContentBlock[] | null;
  /** 原文链接：外链「↗」小箭头靠它（`ArticleContent` 的 `articleUrl`） */
  articleUrl?: string;
  /** 代码高亮用的源文本（缺省用 `content`） */
  highlightContent?: string;
  /** 追加在 prose 类之后的 className（时间线展开容器传自己的边框/滚动/固定高度） */
  className?: string;
  /** 42-9：正文图片按容器宽自适应（社交视图开启，文章视图维持 prose 原样） */
  fitImages?: boolean;
  /**
   * 56-23：把正文容器（`data-slot="article-prose"` 这个 div）交出去。
   * 插件装饰要往这个容器的文本节点里包 `<mark>`、选中区间也相对它算 rune 偏移，
   * 所以上层拿到的必须是**这个**节点，而不是外层滚动容器或整篇文章（那会把标题、
   * AI 摘要、日期行都算进纯文本偏移里）。
   */
  bodyRef?: (node: HTMLDivElement | null) => void;
  /**
   * 内嵌视频小窗宿主描述；传入后正文里的 `<video>` 接入小窗跟随。
   * 缺省（undefined）时不包 Provider，继承外层 `EntryVideoContext`；显式传 null 才覆盖为空。
   */
  host?: EntryVideoHost | null;
  /** issue #31：正文为空时给一个直达「查看原文网站」的入口（原文模式 RSS 没给正文时用） */
  onOpenOriginalSite?: () => void;
}

export function ArticleProse({
  content,
  blocks,
  articleUrl,
  highlightContent,
  className,
  fitImages = false,
  bodyRef,
  host,
  onOpenOriginalSite,
}: ArticleProseProps) {
  const { t } = useTranslation();
  const containerRef = useRef<HTMLDivElement>(null);
  /** 代码高亮要 ref 对象、装饰/选中要节点本身：一个回调里同时交付，别挂两个 ref */
  const setContainer = useCallback(
    (node: HTMLDivElement | null) => {
      containerRef.current = node;
      bodyRef?.(node);
    },
    [bodyRef],
  );
  const entryFontFamily = useUISettingKey("entryFontFamily");
  const entryFontSize = useUISettingKey("entryFontSize");
  const entryLineHeight = useUISettingKey("entryLineHeight");
  const entryFontColor = useUISettingKey("entryFontColor");
  const entryBoldFontColor = useUISettingKey("entryBoldFontColor");
  const entryFontWeight = useUISettingKey("entryFontWeight");
  const iframeVideoHosts = useUISettingKey("iframeVideoHosts");

  // ② 按角色样式表（已把旧扁平 entry* 迁移进 body/strong）：
  // 正文基础样式走根节点 inline（最高优先级、与旧渲染一致）；其余角色由注入的
  // `<style>` 规则承载（空样式表 → 不注入 → 与改造前逐像素一致）。
  const readingStyle = resolveReadingStyle(useUISettingKey("readingStyle"), {
    entryFontFamily,
    entryFontSize,
    entryLineHeight,
    entryFontWeight,
    entryFontColor,
    entryBoldFontColor,
  });
  const bodyStyle = readingStyle.body ?? {};
  const bodyFontFamily = resolveReadingFontPair(
    bodyStyle.fontFamily ?? entryFontFamily,
    bodyStyle.fontFamilyCjk,
  )?.fontFamily;
  const bodyFontSize = bodyStyle.fontSize ?? entryFontSize;
  const bodyLineHeight = bodyStyle.lineHeight ?? entryLineHeight;
  const bodyFontColor = bodyStyle.color ?? entryFontColor;
  const bodyFontWeight = bodyStyle.fontWeight ?? entryFontWeight;
  const strongColor = readingStyle.strong?.color ?? entryBoldFontColor;
  useReadingStyleSheet(readingStyle);

  // 正文也走一遍规范化：去掉 <hr> 分隔线、把引文作者拆成单独一行
  const normalizedContent = useMemo(
    () => removeContentSeparators(content),
    [content],
  );
  useCodeHighlight(
    containerRef as RefObject<HTMLElement | null>,
    highlightContent ?? content ?? "",
  );

  const hasBlocks = !!blocks && blocks.length > 0;
  const hasContent =
    hasBlocks || (!!content && content.trim().length > 0);
  // 空正文兜底：RSSHub 的 YouTube 条目经常 content 为空（库里 80/80），只带 entry.url。
  // 与 Miniflux 的 add_youtube_video 规则等价：能从原文地址解析出「被改写过的播放器地址」时直接渲染。
  // 要求 resolved !== articleUrl，排除 bilibili 空间页、Wistia 原始页这类只能原样返回的地址，
  // 避免把整页塞进 16:9 iframe（多半被 X-Frame-Options 拒成黑块）。
  const resolvedEntryEmbed = !hasContent
    ? resolveIframeSrc(articleUrl, iframeVideoHosts)
    : null;
  const embedSrc =
    resolvedEntryEmbed && resolvedEntryEmbed !== articleUrl
      ? resolvedEntryEmbed
      : null;
  // 小站订阅常见：正文为空，但 entry.url 本身就是一个视频文件（.mp4/.webm/.m3u8…）。
  // 这种地址没法「内嵌 iframe」，直接用内置 Video.js 播放器播放。
  const entryDirectVideoSrc =
    !hasContent && !embedSrc && isDirectVideoUrl(articleUrl) ? articleUrl : null;

  const body = hasContent ? (
    hasBlocks ? (
      <ArticleContent
        blocks={blocks ?? []}
        articleUrl={articleUrl}
        fitImages={fitImages}
      />
    ) : (
      <ArticleContent
        content={normalizedContent ?? ""}
        articleUrl={articleUrl}
        fitImages={fitImages}
      />
    )
  ) : embedSrc ? (
    <ArticleIframe src={embedSrc} />
  ) : entryDirectVideoSrc ? (
    <ArticleVideo src={entryDirectVideoSrc} />
  ) : (
    <div className="rounded-lg border border-dashed border-border p-8 text-center text-muted-foreground">
      <p>{t("entry.no_content")}</p>
      {onOpenOriginalSite && (
        <button
          type="button"
          onClick={onOpenOriginalSite}
          className="mt-3 inline-flex cursor-pointer items-center gap-1 rounded-full border border-border px-3 py-1 text-xs text-foreground transition-colors duration-200 hover:bg-item-hover"
        >
          {t("entry.original_site")}
        </button>
      )}
    </div>
  );

  return (
    <div
      ref={setContainer}
      style={{
        fontSize: `${bodyFontSize}px`,
        lineHeight: bodyLineHeight,
        // 排版细节：开启字距/连字微调与更优字形渲染（不改变字体家族）
        fontFeatureSettings: '"kern" 1, "liga" 1',
        textRendering: "optimizeLegibility",
        // 正文字体颜色：有值才覆盖 `.reading-prose` 默认的 68% 前景色混合。
        ...(bodyFontColor ? { color: bodyFontColor } : {}),
        // 正文字重：默认 400 与现状一致，不写进 style；用户改动才生效。
        ...(bodyFontWeight !== 400 ? { fontWeight: bodyFontWeight } : {}),
        // 正文对齐 / 字距（新角色模型的 body 覆盖项）
        ...(bodyStyle.textAlign ? { textAlign: bodyStyle.textAlign } : {}),
        ...(bodyStyle.letterSpacing !== undefined
          ? { letterSpacing: `${bodyStyle.letterSpacing}px` }
          : {}),
        // 加粗色：以 CSS 变量下发，`.reading-prose :where(strong, b)` 通过回退消费。
        ...(strongColor
          ? ({ "--reading-strong-color": strongColor } as CSSProperties)
          : {}),
        ...(bodyFontFamily ? { fontFamily: bodyFontFamily } : {}),
      }}
      className={cn(ARTICLE_PROSE_CLASS, className)}
      data-slot="article-prose"
    >
      {/* host 缺省：继承外层 Context（第三栏详情 EntryContent 已包 Provider）；显式传值才覆盖。 */}
      {host === undefined ? (
        body
      ) : (
        <EntryVideoContext.Provider value={host}>{body}</EntryVideoContext.Provider>
      )}
    </div>
  );
}