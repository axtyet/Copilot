import { useRef, type MouseEvent as ReactMouseEvent } from "react";
import { resolveReadingFontPair, resolveReadingFontStack } from "@/lib/reading-fonts";
import { findInlineRole } from "@/lib/inline-role";
import { ARTICLE_PROSE_CLASS } from "@/lib/prose-classes";
import type { ReadingRole } from "@/lib/reading-style";
import {
  readingStyleToCss,
  resolveReadingStyle,
  type ReadingStyleSettings,
  type RoleStyle,
} from "@/lib/reading-style";

/**
 * 「按角色精修」的实时预览。
 *
 * 结构与真实正文一致：`.entry-content` 里先放标题（`.entry-title`）与元信息
 * （`.entry-meta`），再放 `.reading-prose` 正文容器。这样按角色生成的选择器
 * （`.entry-content .entry-title` / `.reading-prose :where(h2)` 等）在预览里
 * 命中与线上同一套节点，所见即所得。
 *
 * 纯展示组件：不读设置、不写设置，样式全部由外部传入，便于单测与复用。
 */

/** 示例图片：内联 SVG（渐变块，离线也稳定），真实 `img` 元素才能吃圆角/阴影/宽度。 */
const SAMPLE_IMAGE =
  "data:image/svg+xml;charset=utf-8," +
  encodeURIComponent(
    `<svg xmlns="http://www.w3.org/2000/svg" width="320" height="96" viewBox="0 0 480 160">` +
      `<defs><linearGradient id="g" x1="0" y1="0" x2="1" y2="1">` +
      `<stop offset="0" stop-color="#a78bfa"/><stop offset="1" stop-color="#38bdf8"/>` +
      `</linearGradient></defs>` +
      `<rect width="320" height="96" fill="url(#g)"/>` +
      `<text x="50%" y="52%" dominant-baseline="middle" text-anchor="middle" fill="#ffffff" font-family="sans-serif" font-size="14">图片示例</text>` +
      `</svg>`,
  );

/** 把 body 角色覆盖转成正文根节点的 inline style（与 ArticleProse 的行为保持一致）。 */
function bodyInlineStyle(body: RoleStyle | undefined) {
  if (!body) return undefined;
  const stack = resolveReadingFontPair(body.fontFamily, body.fontFamilyCjk)?.fontFamily;
  const style: Record<string, string | number> = {};
  if (stack) style.fontFamily = stack;
  if (typeof body.fontSize === "number") style.fontSize = `${body.fontSize}px`;
  if (typeof body.lineHeight === "number") style.lineHeight = body.lineHeight;
  if (typeof body.fontWeight === "number") style.fontWeight = body.fontWeight;
  if (typeof body.letterSpacing === "number")
    style.letterSpacing = `${body.letterSpacing}px`;
  if (body.textAlign) style.textAlign = body.textAlign;
  if (body.color) style.color = body.color;
  return Object.keys(style).length ? style : undefined;
}

export function ReadingStylePreview({
  style,
  legacy,
  interactive = false,
  onSelectRole,
  showLineNumbers = false,
}: {
  /** 原始 readingStyle（存储值）。预览会先与旧扁平键合并，保证正文/加粗与线上一致。 */
  style: ReadingStyleSettings;
  /** 旧扁平键（entry*），用于把正文/加粗的基础样式带进预览。 */
  legacy: {
    entryFontFamily: string;
    entryFontSize: number;
    entryLineHeight: number;
    entryFontWeight: number;
    entryFontColor: string;
    entryBoldFontColor: string;
  };
  /** 可点击选角色（设置页「按角色精修」用）。 */
  interactive?: boolean;
  onSelectRole?: (role: ReadingRole) => void;
  /** 代码块是否显示行号（与正文 pre[data-line-numbers] 的 CSS 计数器同一套）。 */
  showLineNumbers?: boolean;
}) {
  const containerRef = useRef<HTMLDivElement>(null);
  const handleClick = (event: ReactMouseEvent) => {
    if (!interactive || !onSelectRole || !containerRef.current) return;
    event.preventDefault();
    const hit = findInlineRole(event.target as Element, containerRef.current);
    if (hit) onSelectRole(hit.role);
  };
  const resolved = resolveReadingStyle(style, legacy);
  const css = readingStyleToCss(resolved, {
    resolveFontStack: resolveReadingFontStack,
    resolveFontPair: resolveReadingFontPair,
    scope: ".reading-role-preview",
  });
  const bodyStyle = bodyInlineStyle(resolved.body);

  return (
    <div
      ref={containerRef}
      onClick={handleClick}
      className={`reading-role-preview relative rounded-xl border bg-background px-4 py-3 ${
        interactive
          ? "h-full cursor-pointer overflow-y-auto border-primary/30 ring-1 ring-primary/10"
          : "overflow-hidden border-border/60"
      }`}
    >
      {css ? <style>{css}</style> : null}
      <div className="entry-content">
      <header className="mb-3 border-b border-border/50 pb-3">
        <h1 className="entry-title text-foreground">
          示例标题：正文外观实时预览
        </h1>
        <div className="entry-meta mt-4 flex flex-wrap items-center gap-x-2.5 gap-y-1 text-foreground/80">
          <span>示例来源</span>
          <span aria-hidden>·</span>
          <span>作者</span>
          <span aria-hidden>·</span>
          <span>3 分钟阅读</span>
        </div>
      </header>
      <div className={ARTICLE_PROSE_CLASS} style={bodyStyle}>
        <p>
          这是一段正文示例，包含<strong>加粗文字</strong>、
          <b>加粗标签文字</b>和
          <a href="#preview" onClick={(event) => event.preventDefault()}>
            一个链接
          </a>
          ，方便观察正文、加粗与链接各自的角色样式（两种加粗标签应完全一致）。
        </p>
        <h2>二级标题示例</h2>
        <p>第二段正文，用来看行距与段间距是否顺眼。调整上方任一角色，立即生效。</p>
        <h3>三级标题示例</h3>
        <p>三级标题比二级标题小一档，点击即可单独调整。</p>
        <h4>四级标题示例</h4>
        <p>四级标题与正文同字号，只靠字重区分。</p>
        <h5>五级标题示例</h5>
        <p>五级及以下标题默认与正文完全一致。</p>
        <blockquote>
          <p>引用块示例：好的排版让长文阅读更轻松。</p>
        </blockquote>
        <pre data-line-numbers={showLineNumbers ? "true" : undefined}>
          <code>
            <span className="line">function demo() {"{"}</span>
            <span className="line">{'  return "code";'}</span>
            <span className="line">{"}"}</span>
          </code>
        </pre>
        <table>
          <thead>
            <tr>
              <th>名称</th>
              <th>数值</th>
            </tr>
          </thead>
          <tbody>
            <tr>
              <td>示例</td>
              <td>42</td>
            </tr>
          </tbody>
        </table>
        <p>
          <img src={SAMPLE_IMAGE} alt="图片示例" />
        </p>
      </div>
      </div>
    </div>
  );
}
