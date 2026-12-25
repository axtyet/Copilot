/**
 * 正文字体预设 —— 只列系统自带字体族，避免联网拉 Google Fonts
 * （Nextflux 会按需下载字体；这里刻意保持「零外部请求」）
 */

export interface ReadingFontOption {
  /** 存进 UI 设置的值；空串 = 跟随主题默认字体 */
  value: string;
  /** i18n key 后缀，文案在 locales 的 reading_font.* */
  labelKey: string;
  stack: string;
}

export const readingFonts: ReadingFontOption[] = [
  {
    value: "",
    labelKey: "theme_default",
    stack: "",
  },
  {
    value: "sans",
    labelKey: "sans",
    stack:
      '-apple-system, BlinkMacSystemFont, "Segoe UI", "PingFang SC", "Hiragino Sans GB", "Microsoft YaHei", sans-serif',
  },
  {
    value: "serif",
    labelKey: "serif",
    // 长文阅读衬线栈：西文优先 Charter / Iowan / Palatino（可读性与书卷气好），
    // 中文落到宋体系（macOS Songti SC / STSong，跨平台 Noto Serif CJK / 思源宋体）。
    // 全部系统字体，零外部请求。
    stack:
      'Charter, "Iowan Old Style", "Palatino Linotype", Palatino, "Book Antiqua", Georgia, "Songti SC", "STSong", "Noto Serif CJK SC", "Source Han Serif SC", "SimSun", serif',
  },
  {
    value: "mono",
    labelKey: "mono",
    stack:
      'ui-monospace, SFMono-Regular, Menlo, Consolas, "Liberation Mono", monospace',
  },
];

export function resolveReadingFontStack(value: string): string | undefined {
  const local = resolveLocalFontStack(value);
  if (local) return local;
  const option = readingFonts.find((item) => item.value === value);
  return option?.stack ? option.stack : undefined;
}

/**
 * 自托管字体（issue #6）：用户在「设置 → 外观 → 正文字体」里可选 data/fonts 下
 * 上传或放入的字体。选择值用 `local:<存储文件名>`，与四个内置预设（空串/sans/
 * serif/mono）区分开。字体列表由 useLocalFonts 拉取后登记到这里，resolve 时把
 * `local:<id>` 解析成「该字体名 + 中文兜底栈」。
 */
export const LOCAL_FONT_PREFIX = "local:";

/** 自托管字体的最小信息（与后端 /api/fonts 返回一致）。 */
export interface LocalFontInfo {
  id: string;
  name: string;
  format: string;
  size: number;
  url: string;
}

/** local:<id> → 字体信息 */
export function localFontValue(id: string): string {
  return LOCAL_FONT_PREFIX + id;
}

/** 内置预设外的字体统一接这套兜底，避免缺字（尤其中文）落到浏览器默认的丑字体。 */
const LOCAL_FONT_FALLBACK =
  '-apple-system, BlinkMacSystemFont, "Segoe UI", "PingFang SC", "Hiragino Sans GB", "Microsoft YaHei", "Noto Sans CJK SC", sans-serif';

// 模块级登记表 + 订阅：useLocalFonts 拉取后写入，ArticleProse / 设置页据此重渲染。
let localFonts: LocalFontInfo[] = [];
const localFontListeners = new Set<() => void>();

/** 登记当前可用的自托管字体（引用变化才通知，供 useSyncExternalStore 使用）。 */
export function setLocalFonts(fonts: LocalFontInfo[]): void {
  localFonts = fonts;
  for (const listener of localFontListeners) listener();
}

export function getLocalFonts(): LocalFontInfo[] {
  return localFonts;
}

export function subscribeLocalFonts(listener: () => void): () => void {
  localFontListeners.add(listener);
  return () => {
    localFontListeners.delete(listener);
  };
}

function cssQuote(value: string): string {
  return `"${value.replace(/\\/g, "\\\\").replace(/"/g, '\\"')}"`;
}

/** 把 `local:<id>` 解析成字体栈；找不到（字体被删）返回 undefined。 */
export function resolveLocalFontStack(value: string): string | undefined {
  if (typeof value !== "string" || !value.startsWith(LOCAL_FONT_PREFIX)) {
    return undefined;
  }
  const id = value.slice(LOCAL_FONT_PREFIX.length);
  const font = localFonts.find((item) => item.id === id);
  if (!font) return undefined;
  return `${cssQuote(font.name)}, ${LOCAL_FONT_FALLBACK}`;
}

/** 由自托管字体列表生成 @font-face 样式文本（供注入 <style>）。 */
export function buildLocalFontFaceCss(fonts: LocalFontInfo[]): string {
  return fonts
    .map(
      (font) =>
        `@font-face{font-family:${cssQuote(font.name)};src:url(${cssQuote(font.url)}) format(${cssQuote(font.format)});font-display:swap;}`,
    )
    .join("\n");
}


/** 主题正文默认字体栈（与 index.css 的 --krss-theme-font-family 保持一致）。 */
export const THEME_READING_FONT_STACK =
  'system-ui, -apple-system, BlinkMacSystemFont, "Segoe UI", Roboto, sans-serif';

/** 中文无衬线兜底栈。 */
const CJK_SANS_FALLBACK =
  '"PingFang SC", "Hiragino Sans GB", "Microsoft YaHei", "Noto Sans CJK SC", "Source Han Sans SC", sans-serif';
/** 中文衬线兜底栈。 */
const CJK_SERIF_FALLBACK =
  '"Songti SC", "STSong", "Noto Serif CJK SC", "Source Han Serif SC", "SimSun", serif';

/**
 * 中文字体别名 @font-face 只覆盖 CJK 字形范围，不碰基本拉丁字母，这样它排在
 * 英文字体栈前面时：中文命中中文字体，英文自然落回后面的英文字体。
 */
const CJK_UNICODE_RANGE =
  "U+2E80-2FFF, U+3000-303F, U+3040-30FF, U+3100-312F, U+31A0-31BF, U+3200-32FF, U+3400-4DBF, U+4E00-9FFF, U+F900-FAFF, U+FE30-FE4F, U+FF00-FFEF, U+20000-2FA1F";

/**
 * 内置预设对应的本机中文字体 local() 候选。
 *
 * Chrome 的 local() 只认 PostScript 名或完整字体名（不认 PingFang SC / Songti SC
 * 这类族名，实测直接 error），所以这里同时列 PostScript 名与完整名，跨平台多写几个，
 * 不存在的前面会自动跳过。
 */
const CJK_LOCAL_SOURCES: Record<string, readonly string[]> = {
  "": [
    "PingFangSC-Regular",
    "PingFang SC Regular",
    "HiraginoSansGB-W3",
    "Hiragino Sans GB W3",
    "MicrosoftYaHei",
    "Microsoft YaHei",
    "NotoSansCJKsc-Regular",
    "Noto Sans CJK SC Regular",
    "SourceHanSansSC-Regular",
    "Source Han Sans SC Regular",
    "WenQuanYi Micro Hei",
  ],
  sans: [
    "PingFangSC-Regular",
    "PingFang SC Regular",
    "HiraginoSansGB-W3",
    "Hiragino Sans GB W3",
    "MicrosoftYaHei",
    "Microsoft YaHei",
    "NotoSansCJKsc-Regular",
    "Noto Sans CJK SC Regular",
    "SourceHanSansSC-Regular",
    "Source Han Sans SC Regular",
    "WenQuanYi Micro Hei",
  ],
  mono: [
    "PingFangSC-Regular",
    "PingFang SC Regular",
    "HiraginoSansGB-W3",
    "Hiragino Sans GB W3",
    "MicrosoftYaHei",
    "Microsoft YaHei",
    "NotoSansCJKsc-Regular",
    "Noto Sans CJK SC Regular",
    "SourceHanSansSC-Regular",
    "Source Han Sans SC Regular",
    "WenQuanYi Micro Hei",
  ],
  serif: [
    "STSongti-SC-Regular",
    "Songti SC Regular",
    "STSong",
    "SimSun",
    "NSimSun",
    "NotoSerifCJKsc-Regular",
    "Noto Serif CJK SC Regular",
    "SourceHanSerifSC-Regular",
    "Source Han Serif SC Regular",
  ],
};

/** 中文粗体候选：分别设置中英字体时，标题/加粗中文尽量命中真实粗体而不是浏览器合成。 */
const CJK_SANS_BOLD_SOURCES = [
  "PingFangSC-Semibold",
  "PingFang SC Semibold",
  "PingFangSC-Medium",
  "PingFang SC Medium",
  "HiraginoSansGB-W6",
  "Hiragino Sans GB W6",
  "MicrosoftYaHei-Bold",
  "Microsoft YaHei Bold",
  "NotoSansCJKsc-Bold",
  "Noto Sans CJK SC Bold",
  "SourceHanSansSC-Bold",
  "Source Han Sans SC Bold",
];

const CJK_SERIF_BOLD_SOURCES = [
  "STSongti-SC-Bold",
  "Songti SC Bold",
  "STSongti-SC-Black",
  "Songti SC Black",
  "STSongti-SC-Regular",
  "Songti SC Regular",
  "NotoSerifCJKsc-Bold",
  "Noto Serif CJK SC Bold",
  "SourceHanSerifSC-Bold",
  "Source Han Serif SC Bold",
  "SimSun",
];

const CJK_BOLD_LOCAL_SOURCES: Record<string, readonly string[]> = {
  "": CJK_SANS_BOLD_SOURCES,
  sans: CJK_SANS_BOLD_SOURCES,
  mono: CJK_SANS_BOLD_SOURCES,
  serif: CJK_SERIF_BOLD_SOURCES,
};

function tokenHash(value: string): string {
  let h = 0x811c9dc5;
  for (let i = 0; i < value.length; i++) {
    h ^= value.charCodeAt(i);
    h = Math.imul(h, 0x01000193);
  }
  return (h >>> 0).toString(16).padStart(8, "0");
}

/** 中文字体 token → 仅覆盖 CJK 范围的 @font-face 别名 family 名。 */
export function cjkFontAliasName(token: string): string {
  if (token === "" || token === "sans" || token === "serif" || token === "mono") {
    return `__krss_cjk_preset_${token || "theme"}`;
  }
  return `__krss_cjk_${tokenHash(token)}`;
}

function cjkFallbackStack(token: string): string {
  return token === "serif" ? CJK_SERIF_FALLBACK : CJK_SANS_FALLBACK;
}

/** 生成中文字体别名 @font-face；无法解析（如自托管字体已删）返回 undefined。 */
function buildCjkAliasFace(token: string): { alias: string; css: string } | undefined {
  const alias = cjkFontAliasName(token);
  const face = (src: string, weight?: number) =>
    `@font-face{font-family:${cssQuote(alias)};src:${src};${
      weight ? `font-weight:${weight};` : ""
    }unicode-range:${CJK_UNICODE_RANGE};font-display:swap;}`;
  if (token === "" || token === "sans" || token === "serif" || token === "mono") {
    const sources = CJK_LOCAL_SOURCES[token] ?? CJK_LOCAL_SOURCES[""];
    if (!sources?.length) return undefined;
    const regularSrc = sources.map((name) => `local(${cssQuote(name)})`).join(", ");
    const boldSources = CJK_BOLD_LOCAL_SOURCES[token] ?? CJK_BOLD_LOCAL_SOURCES[""];
    const boldSrc = boldSources?.length
      ? boldSources.map((name) => `local(${cssQuote(name)})`).join(", ")
      : "";
    return {
      alias,
      css: face(regularSrc, 400) + (boldSrc ? face(boldSrc, 700) : ""),
    };
  }
  if (token.startsWith(LOCAL_FONT_PREFIX)) {
    const id = token.slice(LOCAL_FONT_PREFIX.length);
    const font = localFonts.find((item) => item.id === id);
    if (!font) return undefined;
    return {
      alias,
      css: face(
        `url(${cssQuote(font.url)}) format(${cssQuote(font.format)})`,
      ),
    };
  }
  if (token.startsWith("manual:")) {
    const name = token.slice("manual:".length).trim();
    if (!name) return undefined;
    return {
      alias,
      css: face(`local(${cssQuote(name)})`),
    };
  }
  return undefined;
}

export interface ResolvedReadingFontPair {
  /** 组合后的 CSS font-family；undefined 表示跟随主题、无需覆盖。 */
  fontFamily?: string;
  /** 分体中文字体所需的 @font-face 别名规则。 */
  fontFaceCss?: string;
}

/**
 * 解析中英字体组合。
 *
 * - `cjkInput === undefined` 或与英文 token 相同：沿用单字体栈（旧数据语义完全不变）。
 * - 真正分体：把仅覆盖 CJK 范围的中文字体别名排在英文字体栈前，返回别名 @font-face。
 * - `cjkInput === ""`：中文跟随主题（显式空串与 undefined 语义不同，必须保留）。
 */
export function resolveReadingFontPair(
  latinInput: unknown,
  cjkInput: unknown,
): ResolvedReadingFontPair | undefined {
  const latin = typeof latinInput === "string" ? latinInput.trim() : "";
  const cjk = typeof cjkInput === "string" ? cjkInput.trim() : undefined;

  if (cjk === undefined || cjk === latin) {
    const stack = resolveReadingFontStack(latin);
    return stack ? { fontFamily: stack } : undefined;
  }

  const face = buildCjkAliasFace(cjk);
  if (!face) {
    // 中文字体已不可用（例如自托管字体被删）：退回归英文栈，别让整段回退失效。
    const stack = resolveReadingFontStack(latin);
    return stack ? { fontFamily: stack } : undefined;
  }

  const latinStack = resolveReadingFontStack(latin) ?? THEME_READING_FONT_STACK;
  return {
    fontFamily: `${cssQuote(face.alias)}, ${latinStack}, ${cjkFallbackStack(cjk)}`,
    fontFaceCss: face.css,
  };
}
