/**
 * AI 译文「脏数据」判定。
 *
 * 背景（2026-12-01 白屏排查）：AI 翻译链路极少数情况下会把**请求里的提示词模板整段
 * 回吐**并落库（含 `<article_title>` / `<role>` / `<input_format>` / `<output_format>`
 * / `<target_language>` 等脚手架标签）。这类内容不是译文，既无意义又可能触发渲染崩溃。
 *
 * 正常译文不会出现这些「提示词专用」标签，所以命中任一即判定为脏数据：调用处应**丢弃
 * 该译文、回退原文**，而不是把提示词当正文显示。
 */
const PROMPT_SCAFFOLDING_MARKERS: RegExp[] = [
  /<input_format>/i,
  /<output_format>/i,
  /<target_language>/i,
  /<article_title>/i,
  /<\/?role>/i,
  /<\/rules>/i,
];

export function isSuspiciousTranslation(
  content: string | null | undefined,
): boolean {
  if (!content) return false;
  return PROMPT_SCAFFOLDING_MARKERS.some((re) => re.test(content));
}
