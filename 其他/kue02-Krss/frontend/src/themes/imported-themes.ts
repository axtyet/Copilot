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

/** 宿主主题库变了（导入 / 删除 / 远端覆盖）时广播的 DOM 事件名。 */
export const IMPORTED_THEMES_CHANGED_EVENT = "krss:imported-themes-changed";

/* ------------------------------------------------------------------------- *
 * 派生缓存：已导入的 source 集合
 *
 * 「行态推导」要对每一行问一次「这个扩展导入过主题没有」，无缓存时每行都要把整座主题库
 * 读一遍 + 解析一遍（O(行数 × 库字节数)）。这里按「库版本」缓存 source 集合：写 / 删 /
 * 远端覆盖 / 事件广播都会让版本 +1，版本没变就复用缓存，不碰存储。
 * ------------------------------------------------------------------------- */

/** 库版本：任何一次写 / 删 / 远端覆盖 / 事件广播都会 +1。 */
let libraryVersion = 0;

let sourceCache: { version: number; keyPresent: boolean; sources: ReadonlySet<string> } | null = null;

function invalidateImportedThemeCaches(): void {
  libraryVersion += 1;
  sourceCache = null;
}

/** localStorage（隐私模式 / 非浏览器环境拿不到就 null）。 */
function localStorageOrNull(): Storage | null {
  try {
    return typeof window === "undefined" ? null : window.localStorage;
  } catch {
    return null;
  }
}

/**
 * 库键还在不在本地存储里：只扫键名（O(键数)），**不读库内容**。
 *
 * 用来发现「整库被别处清掉」这种绕开本模块的改动（清站点数据 / `localStorage.clear()`）——
 * 它既不经过写路径也不发事件，光靠版本号发现不了。
 *
 * 只覆盖「键有 ↔ 键无」。**键还在、内容被别处换掉**（另一个标签页导入 / 删除主题）光扫键名
 * 发现不了，靠下面跨标签页的 `storage` 监听兜住；同一标签页内不经写路径的改动（只有手动改
 * DevTools / 控制台）不会发 `storage`，只能靠本模块广播的事件。故意不在这里按内容比对：
 * 那会给每一行的行态推导都加一次整库读取，缓存就白做了。
 */
function libraryKeyPresent(): boolean {
  const store = localStorageOrNull();
  if (!store) return false;
  const key = LS_KEYS.importedThemes.key;
  for (let index = 0; index < store.length; index += 1) {
    if (store.key(index) === key) return true;
  }
  return false;
}

/** 已导入主题的 `source` 集合；按库版本缓存，库没变就不重读整座库。 */
export function importedThemeSources(): ReadonlySet<string> {
  const keyPresent = libraryKeyPresent();
  if (sourceCache && sourceCache.version === libraryVersion && sourceCache.keyPresent === keyPresent) {
    return sourceCache.sources;
  }
  const sources = new Set(listImportedThemes().map((theme) => theme.source));
  sourceCache = { version: libraryVersion, keyPresent, sources };
  return sources;
}

function notifyImportedThemesChanged(): void {
  invalidateImportedThemeCaches();
  if (typeof window !== "undefined") {
    window.dispatchEvent(new Event(IMPORTED_THEMES_CHANGED_EVENT));
  }
}

// 别的模块手动广播（不经本模块的写路径）时，同样让派生缓存失效。
if (typeof window !== "undefined") {
  window.addEventListener(IMPORTED_THEMES_CHANGED_EVENT, invalidateImportedThemeCaches);
}

// 跨标签页：`storage` 事件只发给**其它**标签页，本窗口收不到 `IMPORTED_THEMES_CHANGED_EVENT`，
// 派生缓存也就不会失效 —— A 页导入 / 删除主题（或 DevTools 直接改 `krss-imported-themes`）后，
// B 页的插件行态会永久停在旧值（A 已导入、B 仍显示未导入；A 已删除、B 仍显示已完成）。
// 这里在本窗口补发一次事件：缓存失效 + 注入的样式跟齐 + 监听者（行态 / 外观页主题列表）刷新。
// `event.key === null`（整库 clear，如清站点数据）同样要覆盖；与本模块无关的键直接忽略。
// 本窗口自己写库不会触发 `storage`，所以不会与写路径重复派发，也不存在死循环。
// 同源 iframe 写 sessionStorage 也会往 window 冒 `storage`（同名键甚至 `key === null`），
// `storageArea` 不是 localStorage 就与本库无关：直接忽略，免得白读一次整库 + 重写样式 + 广播。
// `storageArea` 为 null（手工构造的事件）时照旧处理。
if (typeof window !== "undefined") {
  window.addEventListener("storage", (event) => {
    if (event.key !== null && event.key !== LS_KEYS.importedThemes.key) return;
    // 裸读 `window.localStorage` 在隐私模式 / 存储被禁用时会抛异常（与 libraryKeyPresent 同款风险），
    // 改走 localStorageOrNull()。拿不到本地存储时**无从比对** storageArea：不能把它误判成
    // 「不是 localStorage」而把合法事件丢掉 —— 照旧处理（与 storageArea 为 null 同一条分支）。
    const store = localStorageOrNull();
    if (store && event.storageArea && event.storageArea !== store) return;
    syncImportedThemeStyles();
    notifyImportedThemesChanged();
  });
}

/**
 * 批量 upsert：整座库只读一次、写一次、注入一次样式、广播一次。
 *
 * 淘汰时点与逐条 {@link upsertImportedTheme} 一致（每并入一条就按体积上限淘汰一次），
 * 所以最终库内容与逐条写完全相同，只是省掉了中间那几轮整库读写 / 样式重建 / 事件广播。
 */
export function upsertImportedThemes(themes: readonly ImportedTheme[]): void {
  if (themes.length === 0) return;
  const library = listImportedThemes();
  for (const theme of themes) {
    const index = library.findIndex((item) => item.id === theme.id);
    if (index >= 0) {
      library[index] = theme;
    } else {
      library.push(theme);
    }
    enforceLibraryCap(library);
  }
  writeThemes(library);
  syncImportedThemeStyles();
  notifyImportedThemesChanged();
  scheduleSettingsFlush("ui.theme_library");
}

export function upsertImportedTheme(theme: ImportedTheme): void {
  upsertImportedThemes([theme]);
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
