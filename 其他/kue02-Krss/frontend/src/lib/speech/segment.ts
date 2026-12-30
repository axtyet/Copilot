/**
 * 朗读分段（56 批 · 文本朗读）。
 *
 * 把正文容器（`data-slot="article-prose"`）按块级元素切成一串朗读片段，
 * 每个片段交给浏览器语音合成器逐句朗读。切分口径：
 *  - 只取可朗读的块级元素：p / h1..h6 / li / blockquote / td，跳过 pre / code；
 *  - 记录顺序 = 文档顺序；
 *  - 折叠空白、丢弃空串；
 *  - 单块过长（> ~200 字符）时按句末标点切成不超过 ~200 字符的小块，
 *    尽量不从句中截断（实在没有标点才在空白处硬切）。
 */

export type SpeechSegment = {
  text: string;
  /** 该片段在正文里对应的块级元素，用于朗读时高亮与自动滚动。 */
  element?: HTMLElement | null;
};

/** 可朗读的块级元素选择器（文档顺序）。 */
const BLOCK_SELECTOR = "p, h1, h2, h3, h4, h5, h6, li, blockquote, td";

/** 单片段软上限：超过就按句子切分，避免一句话太长导致语音合成器吞字。 */
const MAX_CHARS = 200;

/** 句末标点（含中英文与换行）。 */
const SENTENCE_ENDERS = /[^。！？!?.;；\n]+[。！？!?.;；\n]?/g;

function collapseWhitespace(input: string): string {
  return input.replace(/\s+/g, " ").trim();
}

/**
 * 把一段文字切成不超过 `max` 字符的若干块：
 * 先按句子聚合，单句本身超长时再硬切。
 */
export function chunkText(text: string, max: number = MAX_CHARS): string[] {
  if (text.length <= max) return text.length > 0 ? [text] : [];

  const sentences = text.match(SENTENCE_ENDERS) ?? [text];
  const chunks: string[] = [];
  let current = "";

  for (const rawSentence of sentences) {
    const sentence = rawSentence;
    if (sentence.length === 0) continue;

    // 单句就超长：先把 current 收尾，再对这句硬切。
    if (sentence.length > max) {
      if (current.trim().length > 0) {
        chunks.push(current.trim());
      }
      let rest = sentence;
      while (rest.length > max) {
        let cut = max;
        const space = rest.lastIndexOf(" ", max);
        if (space > max * 0.5) cut = space + 1;
        const piece = rest.slice(0, cut).trim();
        if (piece.length > 0) chunks.push(piece);
        rest = rest.slice(cut);
      }
      current = rest;
      continue;
    }

    // 正常句：塞得下就续上，塞不下先把 current 收尾。
    if (current.length > 0 && current.length + sentence.length > max) {
      chunks.push(current.trim());
      current = "";
    }
    current += sentence;
  }

  if (current.trim().length > 0) chunks.push(current.trim());
  return chunks.filter((c) => c.length > 0);
}

/** 判断祖先链里是否还有另一个同样被选中的块（避免 blockquote>p / li>p 重复朗读）。 */
function hasSelectedAncestor(
  el: Element,
  root: Element,
  matched: Set<Element>,
): boolean {
  let anc = el.parentElement;
  while (anc && anc !== root) {
    if (matched.has(anc)) return true;
    anc = anc.parentElement;
  }
  return false;
}

/**
 * 从正文容器里切出朗读片段。`proseEl` 为 null 时返回空数组（调用方未挂载/无正文）。
 */
export function segmentArticle(proseEl: HTMLElement | null): SpeechSegment[] {
  if (!proseEl) return [];

  const matched = Array.from(proseEl.querySelectorAll<HTMLElement>(BLOCK_SELECTOR));
  if (matched.length === 0) {
    // 没有标准块级元素：退化成整段正文一次读。
    const fallback = collapseWhitespace(proseEl.textContent ?? "");
    return fallback.length > 0 ? [{ text: fallback, element: proseEl }] : [];
  }

  const matchedSet = new Set<Element>(matched);
  const segments: SpeechSegment[] = [];

  for (const el of matched) {
    if (el.closest("pre, code")) continue;
    // 双语对照模式只朗读译文，原文块不重复读（issue #31）。
    if (el.closest('[data-bilingual-role="source"]')) continue;
    if (hasSelectedAncestor(el, proseEl, matchedSet)) continue;

    // jsdom 没有 innerText，退回 textContent。
    const raw = el.innerText ?? el.textContent ?? "";
    const text = collapseWhitespace(raw);
    if (text.length === 0) continue;

    for (const chunk of chunkText(text, MAX_CHARS)) {
      if (chunk.length > 0) segments.push({ text: chunk, element: el });
    }
  }

  return segments;
}
