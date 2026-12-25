/**
 * 从 VS Code 商店导入的主题（只含配色 token）。
 *
 * 同步：token 库随设置同步（独立设置键 `ui.theme_library`），跨端/换浏览器一致 ——
 * 这是产品明确要求的（移动端与 Web 频繁切换，只同步「选中了哪个 id」会导致另一台
 * 设备没有这套配色而回退默认）。localStorage 仍作为首屏本地缓存。
 *
 * 模块导入时会读取已存主题并向 document.head 注入一段 `[data-theme]` 样式，
 * 保证首屏 applyTheme 之前这些主题就可用。
 */
import { LS_KEYS, readLocalValue, writeLocalValue } from "@/lib/settings-storage";
import { registerSettingsGroup, scheduleSettingsFlush } from "@/lib/settings-sync";
import type { UISettingsThemeLibrary } from "@/types/settings";

export type ImportedThemeMode = "light" | "dark";

export interface ImportedTheme {
  id: string;
  name: string;
  mode: ImportedThemeMode;
  source: string;
  tokens: Record<string, string>;
  importedAt: number;
}

const STYLE_ELEMENT_ID = "krss-imported-theme-styles";

function isStringRecord(value: unknown): value is Record<string, string> {
  if (!value || typeof value !== "object" || Array.isArray(value)) {
    return false;
  }
  return Object.values(value).every((item) => typeof item === "string");
}

function parseTheme(value: unknown): ImportedTheme | null {
  if (!value || typeof value !== "object" || Array.isArray(value)) {
    return null;
  }
  const raw = value as Record<string, unknown>;
  const mode = raw.mode;
  if (
    typeof raw.id !== "string" ||
    raw.id === "" ||
    typeof raw.name !== "string" ||
    (mode !== "light" && mode !== "dark") ||
    typeof raw.source !== "string" ||
    !isStringRecord(raw.tokens) ||
    typeof raw.importedAt !== "number" ||
    !Number.isFinite(raw.importedAt)
  ) {
    return null;
  }
  return {
    id: raw.id,
    name: raw.name,
    mode,
    source: raw.source,
    tokens: raw.tokens,
    importedAt: raw.importedAt,
  };
}

/** 读取全部已导入主题；非法条目直接忽略。 */
export function listImportedThemes(): ImportedTheme[] {
  const raw = readLocalValue(LS_KEYS.importedThemes);
  if (!raw) {
    return [];
  }
  let parsed: unknown;
  try {
    parsed = JSON.parse(raw);
  } catch {
    return [];
  }
  if (!Array.isArray(parsed)) {
    return [];
  }
  const themes: ImportedTheme[] = [];
  for (const item of parsed) {
    const theme = parseTheme(item);
    if (theme) {
      themes.push(theme);
    }
  }
  return themes;
}

export function getImportedTheme(id: string): ImportedTheme | undefined {
  return listImportedThemes().find((theme) => theme.id === id);
}

/** 主题库序列化后的体积上限：后端 `ui.theme_library` 上限 512KB，这里留余量。 */
const MAX_LIBRARY_BYTES = 400 * 1024;

/** 把超出体积上限的旧主题淘汰（按 importedAt 从旧到新，至少保留最新一条）。 */
function enforceLibraryCap(themes: ImportedTheme[]): void {
  while (themes.length > 1 && JSON.stringify(themes).length > MAX_LIBRARY_BYTES) {
    let oldestIndex = 0;
    for (let i = 1; i < themes.length; i += 1) {
      const current = themes[i]!;
      const oldest = themes[oldestIndex]!;
      if (current.importedAt < oldest.importedAt) oldestIndex = i;
    }
    themes.splice(oldestIndex, 1);
  }
}

/** 统一落盘（含体积淘汰）。不触发同步，供内部/远端覆盖使用。 */
function writeThemes(themes: ImportedTheme[]): void {
  enforceLibraryCap(themes);
  writeLocalValue(LS_KEYS.importedThemes, JSON.stringify(themes));
}

function notifyImportedThemesChanged(): void {
  if (typeof window !== "undefined") {
    window.dispatchEvent(new Event("krss:imported-themes-changed"));
  }
}

export function upsertImportedTheme(theme: ImportedTheme): void {
  const themes = listImportedThemes();
  const index = themes.findIndex((item) => item.id === theme.id);
  if (index >= 0) {
    themes[index] = theme;
  } else {
    themes.push(theme);
  }
  writeThemes(themes);
  syncImportedThemeStyles();
  notifyImportedThemesChanged();
  scheduleSettingsFlush("ui.theme_library");
}

export function removeImportedTheme(id: string): void {
  const themes = listImportedThemes().filter((theme) => theme.id !== id);
  writeThemes(themes);
  syncImportedThemeStyles();
  notifyImportedThemesChanged();
  scheduleSettingsFlush("ui.theme_library");
}

/** 当前主题库的同步载荷（`.themes` 为全部已导入主题的深拷贝）。 */
export function getImportedThemeLibrary(): UISettingsThemeLibrary {
  return { themes: listImportedThemes().map((theme) => ({ ...theme, tokens: { ...theme.tokens } })) };
}

/** 用服务端拉回的主题库覆盖本地（只落本地，不再反向触发同步）。 */
function applyImportedThemeLibrary(value: UISettingsThemeLibrary): void {
  const themes: ImportedTheme[] = [];
  for (const item of value.themes) {
    const theme = parseTheme(item);
    if (theme) themes.push(theme);
  }
  writeThemes(themes);
  syncImportedThemeStyles();
  notifyImportedThemesChanged();
}

function escapeIdent(value: string): string {
  return value.replace(/["\\]/g, "\\$&");
}

/** 允许出现在注入样式里的值字符集：十六进制色、rgb/rgba/hsl 函数、数字与常用分隔符。
 *  值来源是 localStorage（可被篡改），这里只放行这些安全字符，防 CSS 注入。 */
const SAFE_CSS_VALUE = /^[#0-9a-zA-Z(),.%\s-]+$/;

function buildStylesheet(themes: ImportedTheme[]): string {
  return themes
    .map((theme) => {
      const declarations = Object.entries(theme.tokens)
        .filter(([name, value]) => name.startsWith("--") && SAFE_CSS_VALUE.test(value))
        .map(([name, value]) => `  ${name}: ${value};`)
        .join("\n");
      const selector = `[data-theme="${escapeIdent(theme.id)}"]`;
      return `${selector}{\n${declarations}\n}`;
    })
    .join("\n");
}

/** 向 document.head 注入/更新单个 <style>，把所有导入主题写成 `[data-theme]` 规则。 */
export function syncImportedThemeStyles(): void {
  if (typeof document === "undefined") {
    return;
  }
  const themes = listImportedThemes();
  let element = document.getElementById(STYLE_ELEMENT_ID) as HTMLStyleElement | null;
  if (!element) {
    element = document.createElement("style");
    element.id = STYLE_ELEMENT_ID;
    document.head.appendChild(element);
  }
  element.textContent = buildStylesheet(themes);
}

/** 给主题选择器用的选项（按 mode 过滤），颜色取该主题的 --background。 */
export function themeOptionsFromImported(mode: ImportedThemeMode): { id: string; name: string; color: string }[] {
  return listImportedThemes()
    .filter((theme) => theme.mode === mode)
    .map((theme) => ({
      id: theme.id,
      name: theme.name,
      color: theme.tokens["--background"] ?? "",
    }));
}

// 首屏就绪：模块加载即同步样式。
syncImportedThemeStyles();

// 注册到设置同步：导入/删除即推服务端；启动拉取时用服务端库覆盖本地。
registerSettingsGroup({
  key: "ui.theme_library",
  read: getImportedThemeLibrary,
  apply: applyImportedThemeLibrary,
});
