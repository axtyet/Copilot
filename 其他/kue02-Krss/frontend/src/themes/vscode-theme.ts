/**
 * 把 VS Code / VSIX 主题 JSON 的「配色」转换为 krss 的 HeroUI token。
 *
 * 只读 `colors`，不处理 `tokenColors`（语法高亮）。输入是主题 JSON 原文
 * （允许注释与尾逗号，即 JSONC）。输出是一组可直接注入 `[data-theme]` 的
 * CSS 变量字符串。
 */
import {
  composite,
  ensureContrast,
  luminance,
  mix,
  parseColor,
  readableInk,
  toHex,
  type Rgba,
} from "./color-math";

const OPAQUE_BLACK: Rgba = { r: 0, g: 0, b: 0, a: 1 };

function hx(input: string): Rgba {
  return parseColor(input) ?? OPAQUE_BLACK;
}

/** 去掉 JSONC 的块注释、行注释与尾逗号后 JSON.parse；非对象抛错。 */
export function parseVscodeThemeJson(text: string): Record<string, unknown> {
  const stripped = text
    .replace(/\/\*[\s\S]*?\*\//g, "")
    .replace(/(^|[^:"'\\])\/\/[^\n\r]*/g, "$1")
    .replace(/,\s*([}\]])/g, "$1");
  const parsed: unknown = JSON.parse(stripped);
  if (!parsed || typeof parsed !== "object" || Array.isArray(parsed)) {
    throw new Error("主题文件不是一个 JSON 对象");
  }
  return parsed as Record<string, unknown>;
}

/** 生成稳定的主题 id：小写、非字母数字转 -、去首尾 -、截断 48、加 vsc- 前缀。 */
export function vscodeThemeSlug(name: string): string {
  const slug = name
    .toLowerCase()
    .replace(/[^a-z0-9]+/g, "-")
    .replace(/^-+|-+$/g, "")
    .slice(0, 48);
  return `vsc-${slug || "theme"}`;
}

function colorsOf(raw: Record<string, unknown>): Record<string, unknown> | null {
  const colors = raw.colors;
  if (colors && typeof colors === "object" && !Array.isArray(colors)) {
    return colors as Record<string, unknown>;
  }
  return null;
}

function pick(colors: Record<string, unknown>, keys: string[], backdrop: Rgba): Rgba | null {
  for (const key of keys) {
    const value = colors[key];
    if (typeof value !== "string") {
      continue;
    }
    const parsed = parseColor(value);
    if (parsed) {
      return composite(parsed, backdrop);
    }
  }
  return null;
}

/** 判断明暗：type 优先，否则按背景亮度。 */
export function detectMode(raw: Record<string, unknown>, bg: string): "light" | "dark" {
  const type = typeof raw.type === "string" ? raw.type.toLowerCase() : "";
  if (type.includes("light")) {
    return "light";
  }
  if (type === "dark" || type === "hc" || type === "hc-black" || type.includes("dark")) {
    return "dark";
  }
  const parsed = parseColor(bg);
  const lum = parsed ? luminance(parsed) : 0;
  return lum < 0.4 ? "dark" : "light";
}

export interface ConvertedVscodeTheme {
  tokens: Record<string, string>;
  mode: "light" | "dark";
}

/** 读取主题 JSON，输出 HeroUI token 全集与明暗模式。 */
export function convertVscodeTheme(raw: Record<string, unknown>): ConvertedVscodeTheme {
  const colors = colorsOf(raw);
  if (!colors) {
    throw new Error('主题缺少 "colors" 映射，不是 VS Code 颜色主题');
  }

  const bgHit = pick(
    colors,
    ["editor.background", "editorPane.background", "editorGroup.background"],
    OPAQUE_BLACK,
  );
  const mode = detectMode(raw, bgHit ? toHex(bgHit) : "#1e1e1e");
  const dark = mode === "dark";
  const bg = bgHit ?? hx(dark ? "#1e1e1e" : "#ffffff");

  const take = (keys: string[], fallback: Rgba): Rgba => pick(colors, keys, bg) ?? fallback;

  const foreground = take(["editor.foreground", "foreground"], hx(dark ? "#d4d4d4" : "#1f1f1f"));
  const accentSource = take(
    [
      "button.background",
      "textLink.activeForeground",
      "textLink.foreground",
      "activityBarBadge.background",
      "badge.background",
      "progressBar.background",
      "pickerGroup.foreground",
      "list.highlightForeground",
      "editorLink.activeForeground",
      "focusBorder",
      "tab.activeBorder",
      "statusBarItem.remoteBackground",
    ],
    mix(foreground, bg, 0.55),
  );
  const elevated = take(
    [
      "editorWidget.background",
      "dropdown.background",
      "menu.background",
      "quickInput.background",
      "editorSuggestWidget.background",
    ],
    mix(bg, foreground, dark ? 0.08 : 0.05),
  );
  const card = take(
    ["sideBarSectionHeader.background", "tab.inactiveBackground", "editorGroupHeader.tabsBackground"],
    mix(bg, foreground, dark ? 0.04 : 0.025),
  );
  const sidebar = take(
    ["sideBar.background", "activityBar.background"],
    mix(bg, foreground, dark ? 0.02 : 0.012),
  );
  const accent = ensureContrast(accentSource, sidebar, 4.5);
  const border = take(
    [
      "panel.border",
      "editorGroup.border",
      "sideBar.border",
      "contrastBorder",
      "widget.border",
      "input.border",
    ],
    mix(bg, foreground, dark ? 0.16 : 0.14),
  );
  const input = take(
    ["input.background", "dropdown.background", "quickInput.background"],
    mix(bg, foreground, dark ? 0.1 : 0.06),
  );
  const mutedForeground = take(
    ["descriptionForeground", "editorLineNumber.foreground", "tab.inactiveForeground", "disabledForeground"],
    mix(foreground, bg, 0.45),
  );
  const destructive = take(
    [
      "editorError.foreground",
      "errorForeground",
      "editorOverviewRuler.errorForeground",
      "notificationsErrorIcon.foreground",
    ],
    hx("#e25563"),
  );

  const muted = mix(bg, foreground, dark ? 0.06 : 0.04);
  const accentSoft = mix(accent, bg, dark ? 0.82 : 0.88);
  const secondary = mix(accent, bg, dark ? 0.72 : 0.86);

  const success = take(
    ["charts.green", "terminal.ansiGreen", "gitDecoration.addedResourceForeground"],
    hx(dark ? "#4ade80" : "#15803d"),
  );
  const warning = take(
    ["charts.yellow", "editorWarning.foreground"],
    hx(dark ? "#fbbf24" : "#b45309"),
  );

  // 语义色集合（部分仅在语义层保留，映射到 token 后不再单独使用）。
  const semantic = {
    background: bg,
    foreground,
    accent,
    accentSoft,
    secondary,
    elevated,
    card,
    sidebar,
    border,
    input,
    muted,
    mutedForeground,
    destructive,
  };

  // accent 会被 toHex 四舍五入后再写进 CSS，前景必须针对「取整后的 accent」保证对比度。
  const accentHex = toHex(semantic.accent);
  const accentRounded = parseColor(accentHex) ?? semantic.accent;
  const accentInkFg = ensureContrast(readableInk(accentRounded), accentRounded, 4.5);

  const tokens: Record<string, string> = {
    "--background": toHex(semantic.background),
    "--foreground": toHex(semantic.foreground),
    "--surface": toHex(semantic.card),
    "--surface-foreground": toHex(semantic.foreground),
    "--surface-secondary": toHex(mix(semantic.card, semantic.foreground, 0.05)),
    "--surface-secondary-foreground": toHex(semantic.foreground),
    "--overlay": toHex(semantic.elevated),
    "--overlay-foreground": toHex(semantic.foreground),
    "--background-secondary": toHex(mix(semantic.background, semantic.foreground, 0.03)),
    "--background-tertiary": toHex(mix(semantic.background, semantic.foreground, 0.06)),
    "--muted": toHex(semantic.mutedForeground),
    "--scrollbar": toHex(mix(semantic.background, semantic.foreground, dark ? 0.22 : 0.18)),
    "--default": toHex(mix(semantic.background, semantic.foreground, dark ? 0.14 : 0.1)),
    "--default-foreground": toHex(semantic.foreground),
    "--accent": accentHex,
    "--accent-foreground": toHex(accentInkFg),
    "--accent-ink": accentHex,
    "--accent-ink-foreground": toHex(accentInkFg),
    "--field-background": toHex(semantic.input),
    "--field-foreground": toHex(semantic.foreground),
    "--field-placeholder": toHex(semantic.mutedForeground),
    "--field-border": toHex(semantic.border),
    "--success": toHex(success),
    "--success-foreground": toHex(readableInk(success)),
    "--warning": toHex(warning),
    "--warning-foreground": toHex(readableInk(warning)),
    "--danger": toHex(semantic.destructive),
    "--danger-foreground": toHex(readableInk(semantic.destructive)),
    "--segment": toHex(mix(semantic.background, semantic.foreground, dark ? 0.1 : 0.06)),
    "--segment-foreground": toHex(semantic.foreground),
    "--border": toHex(semantic.border),
    "--separator": toHex(mix(semantic.background, semantic.foreground, dark ? 0.12 : 0.08)),
    "--focus": toHex(semantic.accent),
  };

  return { tokens, mode };
}
