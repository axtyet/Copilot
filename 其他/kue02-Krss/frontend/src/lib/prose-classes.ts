/**
 * 正文排版用的 Tailwind 工具类集合（`prose` 覆盖层）。
 *
 * 这是正文「默认长什么样」的一部分：图片圆角/阴影、引用左边框与淡背景、表头底色、
 * 行内代码底色与内边距、pre 圆角与边框、链接下划线与偏移等，全部由这里的类提供，
 * 而不是由 `.reading-prose` 的 CSS 提供。所以：
 *
 * - 真实正文（`ArticleProse`）用这份类；
 * - 设置里的「实时预览」（`ReadingStylePreview`）必须用**同一份**类，
 *   否则预览里的「默认」和文章里看到的不是一回事，用户按预览调出来的样式会和实际不符。
 */
export const ARTICLE_PROSE_CLASS = [
  "prose dark:prose-invert max-w-none text-pretty hyphens-auto break-words reading-prose",
  "prose-img:!max-w-full prose-img:!h-auto prose-img:shadow-[0_4px_20px_rgba(0,0,0,0.08)]",
  "prose-video:!max-w-full prose-video:!h-auto prose-video:shadow-[0_4px_20px_rgba(0,0,0,0.08)]",
  "prose-figure:!max-w-full",
  "prose-a:underline prose-a:decoration-primary/30 prose-a:underline-offset-[3px] prose-a:break-words",
  "prose-blockquote:not-italic prose-blockquote:border-l-2 prose-blockquote:border-muted-foreground/30",
  "prose-blockquote:bg-transparent prose-blockquote:text-foreground/85 prose-blockquote:py-1",
  "prose-blockquote:pl-5 prose-blockquote:ml-0 prose-blockquote:rounded-none",
  "prose-th:bg-secondary/60",
  "prose-code:bg-secondary/60 prose-code:px-1.5 prose-code:py-0.5 prose-code:rounded-md prose-code:break-all",
  "prose-code:before:content-none prose-code:after:content-none",
  "prose-pre:p-0 prose-pre:rounded-lg prose-pre:border prose-pre:border-border prose-pre:overflow-hidden",
].join(" ");
