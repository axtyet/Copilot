/**
 * 双语对照（issue #31）：把「译文整段 HTML（缓存命中 / 预载）」拆回块，
 * 再与原文按块配对，输出「一段原文 + 一段译文」的块列表。
 *
 * 后端流式路径自带 originalBlocks（与译文块一一对应），只有缓存命中 / 预载时
 * 只剩一整段译文 HTML，需要在浏览器侧按与后端等价的块切分规则重拆：
 *   - 顶层 wrapper（div/article/section/main/aside/header/footer/nav）且直接子元素
 *     含块级元素 → 递归拆开；
 *   - blockquote / .rsshub-quote 整块保留，不再下钻；
 *   - 图片 / 音视频 / iframe / svg / pre / code 等不可译节点单独跳过；
 *   - 其余元素与裸文本各算一块。
 *
 * 若两边块数不一致（译文结构被模型改动等），返回 null，调用方回退「仅译文」，
 * 绝不错位硬拼。
 */

export interface BilingualBlock {
  key: string;
  html: string;
  originalHtml?: string;
}

const WRAPPER_TAGS = new Set([
  "div",
  "article",
  "section",
  "main",
  "aside",
  "header",
  "footer",
  "nav",
]);

const BLOCK_TAGS = new Set([
  "address",
  "article",
  "aside",
  "blockquote",
  "details",
  "div",
  "dl",
  "fieldset",
  "figcaption",
  "figure",
  "footer",
  "form",
  "h1",
  "h2",
  "h3",
  "h4",
  "h5",
  "h6",
  "header",
  "hgroup",
  "hr",
  "li",
  "main",
  "nav",
  "ol",
  "p",
  "pre",
  "section",
  "table",
  "ul",
]);

const SKIP_TAGS = new Set([
  "img",
  "picture",
  "video",
  "audio",
  "iframe",
  "svg",
  "canvas",
  "pre",
  "code",
  "script",
  "style",
  "noscript",
  "object",
  "embed",
  "math",
]);

function tagNameOf(node: Node): string {
  return node.nodeType === Node.ELEMENT_NODE
    ? (node as Element).tagName.toLowerCase()
    : "";
}

function escapeHtml(text: string): string {
  return text
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;");
}

function nodeToHtml(node: Node): string {
  if (node.nodeType === Node.ELEMENT_NODE) {
    return (node as Element).outerHTML;
  }
  if (node.nodeType === Node.TEXT_NODE) {
    return escapeHtml(node.textContent ?? "");
  }
  return "";
}

function isQuoteWrapper(el: Element): boolean {
  return (
    el.tagName.toLowerCase() === "blockquote" ||
    el.classList.contains("rsshub-quote")
  );
}

/** 与后端 shouldTranslate 同口径：跳过不可译元素，只看剩余文本是否非空。 */
function shouldTranslateNode(node: Node): boolean {
  if (node.nodeType === Node.TEXT_NODE) {
    return (node.textContent ?? "").trim().length > 0;
  }
  if (node.nodeType !== Node.ELEMENT_NODE) return false;
  const el = node as Element;
  const tag = el.tagName.toLowerCase();
  if (SKIP_TAGS.has(tag)) return false;
  for (const child of Array.from(el.childNodes)) {
    if (shouldTranslateNode(child)) return true;
  }
  return false;
}

function hasDirectBlockChild(el: Element): boolean {
  for (const child of Array.from(el.children)) {
    if (BLOCK_TAGS.has(tagNameOf(child))) return true;
  }
  return false;
}

function collectBlocks(container: ParentNode, out: string[]): void {
  for (const child of Array.from(container.childNodes)) {
    if (child.nodeType === Node.COMMENT_NODE) continue;
    if (child.nodeType === Node.TEXT_NODE) {
      const text = (child.textContent ?? "").trim();
      if (!text) continue;
      out.push(escapeHtml(text));
      continue;
    }
    if (child.nodeType !== Node.ELEMENT_NODE) continue;
    const el = child as Element;
    const tag = tagNameOf(el);
    if (SKIP_TAGS.has(tag)) continue;
    if (isQuoteWrapper(el)) {
      out.push(nodeToHtml(el));
      continue;
    }
    if (WRAPPER_TAGS.has(tag) && hasDirectBlockChild(el)) {
      collectBlocks(el, out);
      continue;
    }
    if (!shouldTranslateNode(el)) continue;
    out.push(nodeToHtml(el));
  }
}

/** 把一段正文 HTML 按后端翻译块规则切成块（返回每块的 HTML）。 */
export function splitHtmlBlocks(html: string | null | undefined): string[] {
	if (!html || !html.trim()) return [];
	const doc = new DOMParser().parseFromString(html, "text/html");
	const blocks: string[] = [];
	collectBlocks(doc.body, blocks);
	if (blocks.length === 0 && html.trim()) return [html.trim()];
	return blocks;
}

/** 取一段 HTML 的可见文本（空白折叠），用于判断某块是否真的被翻译了。 */
export function normalizedHtmlText(html: string): string {
	const doc = new DOMParser().parseFromString(html, "text/html");
	const raw = doc.body.textContent ?? "";
	return raw.replace(/\s+/g, " ").trim();
}

/**
 * 把原文与译文整段 HTML 配对成双语块；块数不一致返回 null（调用方回退仅译文）。
 * 译文与原文文本相同的块（未翻译的专名 / 代码 / 已同语言内容）不重复展示原文。
 */
export function buildBilingualBlocks(
	entryId: string | number,
	originalHtml: string | null | undefined,
	translatedHtml: string | null | undefined,
): BilingualBlock[] | null {
	const originalBlocks = splitHtmlBlocks(originalHtml);
	const translatedBlocks = splitHtmlBlocks(translatedHtml);
	if (translatedBlocks.length === 0) return null;
	if (originalBlocks.length !== translatedBlocks.length) return null;
	return translatedBlocks.map((html, index) => {
		const original = originalBlocks[index] ?? "";
		const differs =
			normalizedHtmlText(original) !== normalizedHtmlText(html) &&
			normalizedHtmlText(original).length > 0;
		return differs
			? { key: `${entryId}-bi-${index}`, html, originalHtml: original }
			: { key: `${entryId}-bi-${index}`, html };
	});
}
