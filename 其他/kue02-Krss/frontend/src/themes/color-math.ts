/**
 * 轻量颜色数学工具（纯函数，无第三方依赖）。
 *
 * 仅覆盖 VS Code 主题导入需要的场景：解析 hex/rgb 颜色、按 alpha 叠加、
 * 线性混合、相对亮度、对比度与可读墨色选择。所有函数对非法输入都返回
 * 可预测的结果（null 或兜底值），调用方无需自行 try/catch。
 */

export interface Rgba {
  r: number;
  g: number;
  b: number;
  a: number;
}

function clamp(value: number, min: number, max: number): number {
  if (!Number.isFinite(value)) {
    return min;
  }
  return Math.min(max, Math.max(min, value));
}

function parseHexPair(pair: string): number {
  return parseInt(pair, 16);
}

/** 解析 `#rgb` `#rrggbb` `#rrggbbaa` 以及 `rgb()` / `rgba()`；非法返回 null。 */
export function parseColor(input: string): Rgba | null {
  if (typeof input !== "string") {
    return null;
  }
  const s = input.trim().toLowerCase();
  if (s === "") {
    return null;
  }

  if (s.startsWith("#")) {
    const hex = s.slice(1);
    if (!/^[0-9a-f]+$/.test(hex)) {
      return null;
    }
    if (hex.length === 3 || hex.length === 4) {
      const r = parseHexPair(hex.slice(0, 1).repeat(2));
      const g = parseHexPair(hex.slice(1, 2).repeat(2));
      const b = parseHexPair(hex.slice(2, 3).repeat(2));
      const a = hex.length === 4 ? parseHexPair(hex.slice(3, 4).repeat(2)) / 255 : 1;
      return { r, g, b, a };
    }
    if (hex.length === 6 || hex.length === 8) {
      const r = parseHexPair(hex.slice(0, 2));
      const g = parseHexPair(hex.slice(2, 4));
      const b = parseHexPair(hex.slice(4, 6));
      const a = hex.length === 8 ? parseHexPair(hex.slice(6, 8)) / 255 : 1;
      return { r, g, b, a };
    }
    return null;
  }

  const fnMatch = s.match(/^rgba?\(([^)]*)\)$/);
  if (fnMatch) {
    const inner = fnMatch[1] ?? "";
    const parts = inner.split(/[,\s/]+/).filter((part) => part.length > 0);
    if (parts.length < 3) {
      return null;
    }
    const toChannel = (raw: string): number => {
      const value = raw.endsWith("%") ? (parseFloat(raw) / 100) * 255 : parseFloat(raw);
      return value;
    };
    const r = toChannel(parts[0] ?? "");
    const g = toChannel(parts[1] ?? "");
    const b = toChannel(parts[2] ?? "");
    if (!Number.isFinite(r) || !Number.isFinite(g) || !Number.isFinite(b)) {
      return null;
    }
    let a = 1;
    if (parts.length >= 4) {
      const raw = parts[3] ?? "";
      a = raw.endsWith("%") ? parseFloat(raw) / 100 : parseFloat(raw);
      if (!Number.isFinite(a)) {
        return null;
      }
    }
    return { r: clamp(r, 0, 255), g: clamp(g, 0, 255), b: clamp(b, 0, 255), a: clamp(a, 0, 1) };
  }

  return null;
}

/** RGBA 转 hex；alpha < 1 时输出 8 位（#rrggbbaa）。 */
export function toHex(color: Rgba): string {
  const to2 = (v: number): string =>
    clamp(Math.round(v), 0, 255)
      .toString(16)
      .padStart(2, "0");
  const base = `#${to2(color.r)}${to2(color.g)}${to2(color.b)}`;
  if (color.a >= 1) {
    return base;
  }
  return `${base}${to2(clamp(color.a, 0, 1) * 255)}`;
}

/** 把 fg 按自身 alpha 叠加到不透明（或半透明）backdrop 上。 */
export function composite(fg: Rgba, backdrop: Rgba): Rgba {
  const a = clamp(fg.a, 0, 1);
  const outA = a + backdrop.a * (1 - a);
  if (outA <= 0) {
    return { r: 0, g: 0, b: 0, a: 0 };
  }
  const blend = (f: number, bk: number): number =>
    (f * a + bk * backdrop.a * (1 - a)) / outA;
  return {
    r: blend(fg.r, backdrop.r),
    g: blend(fg.g, backdrop.g),
    b: blend(fg.b, backdrop.b),
    a: outA,
  };
}

/** 在 a、b 之间线性混合，t=0 取 a，t=1 取 b。 */
export function mix(a: Rgba, b: Rgba, t: number): Rgba {
  const ratio = clamp(t, 0, 1);
  return {
    r: a.r + (b.r - a.r) * ratio,
    g: a.g + (b.g - a.g) * ratio,
    b: a.b + (b.b - a.b) * ratio,
    a: a.a + (b.a - a.a) * ratio,
  };
}

function linearize(channel: number): number {
  const c = clamp(channel, 0, 255) / 255;
  return c <= 0.03928 ? c / 12.92 : Math.pow((c + 0.055) / 1.055, 2.4);
}

/** WCAG 相对亮度，范围 0（黑）..1（白）。 */
export function luminance(color: Rgba): number {
  const r = linearize(color.r);
  const g = linearize(color.g);
  const b = linearize(color.b);
  return 0.2126 * r + 0.7152 * g + 0.0722 * b;
}

/** 两色对比度（WCAG 公式），范围 1..21。 */
export function contrast(a: Rgba, b: Rgba): number {
  const la = luminance(a);
  const lb = luminance(b);
  const lighter = Math.max(la, lb);
  const darker = Math.min(la, lb);
  return (lighter + 0.05) / (darker + 0.05);
}

/**
 * 若 fg 对 bg 的对比度不足 minRatio，就沿 fg→黑 或 fg→白 的方向调整，
 * 取能达到目标对比度的最近颜色。若黑/白都无法达到，则返回能达到的最大者。
 */
export function ensureContrast(fg: Rgba, bg: Rgba, minRatio: number): Rgba {
  if (contrast(fg, bg) >= minRatio) {
    return fg;
  }
  // 留一点余量：结果常被 toHex 四舍五入到整数通道，可能掉回阈值以下。
  const targetRatio = minRatio + 0.05;
  const towardBlack: Rgba = { r: 0, g: 0, b: 0, a: fg.a };
  const towardWhite: Rgba = { r: 255, g: 255, b: 255, a: fg.a };
  const blackRatio = contrast(towardBlack, bg);
  const whiteRatio = contrast(towardWhite, bg);
  const target = blackRatio >= whiteRatio ? towardBlack : towardWhite;
  if (Math.max(blackRatio, whiteRatio) <= targetRatio) {
    return target;
  }
  let lo = 0;
  let hi = 1;
  let best = target;
  for (let i = 0; i < 32; i += 1) {
    const t = (lo + hi) / 2;
    const candidate = mix(fg, target, t);
    if (contrast(candidate, bg) >= targetRatio) {
      best = candidate;
      hi = t;
    } else {
      lo = t;
    }
  }
  return best;
}

/** 背景亮度 > 0.55 用深墨 #0b0b0c，否则用白色，作为可读前景。 */
export function readableInk(bg: Rgba): Rgba {
  return luminance(bg) > 0.55
    ? { r: 11, g: 11, b: 12, a: 1 }
    : { r: 255, g: 255, b: 255, a: 1 };
}

/** 把任意受支持格式归一化为 hex 字符串；非法返回 null。 */
export function normalizeHex(input: string): string | null {
  const parsed = parseColor(input);
  return parsed ? toHex(parsed) : null;
}
