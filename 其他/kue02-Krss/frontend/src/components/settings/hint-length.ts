/**
 * 「长说明」判定工具：与组件实现分离，避免组件文件里导出非组件（Vite HMR 会失效）。
 * 判定规则本身与原先在 `settings-primitives.tsx` 里完全一致。
 */

/**
 * 「长说明」判定按**视觉宽度**而非字符个数。中日韩等全角字符约占两个半角宽：
 * 只数个数时，中文十几个字其实已经很长却被判为「短」内联铺开，英文同样宽度却判为「长」
 * 变成问号，导致中英、页与页之间表现不一致。这里给 CJK/全角字符 ×2 权重，再用统一阈值，
 * 让中英文在相近视觉长度下同样收敛为问号。
 */
export const LONG_HINT_THRESHOLD = 24;

/** 全角 / CJK 字符（各约占两个半角宽，含中文标点与全角标点） */
const CJK_CHAR_RE =
  /[\u1100-\u115F\u2E80-\u303F\u3040-\u9FFF\uA960-\uA97F\uAC00-\uD7A3\uF900-\uFAFF\uFE10-\uFE1F\uFE30-\uFE4F\uFF00-\uFF60\uFFE0-\uFFE6]/;

/** 估算一段文字的视觉宽度（以半角为 1：CJK/全角计 2，其余计 1） */
export function hintVisualLength(text?: string | null): number {
  if (!text) return 0;
  let width = 0;
  for (const ch of text) {
    width += CJK_CHAR_RE.test(ch) ? 2 : 1;
  }
  return width;
}

/** 是否属于「长说明」（视觉宽度超过 {@link LONG_HINT_THRESHOLD}） */
export function isLongHint(text?: string | null): boolean {
  return hintVisualLength(text) > LONG_HINT_THRESHOLD;
}
