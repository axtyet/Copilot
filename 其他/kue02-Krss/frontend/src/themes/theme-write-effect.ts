/**
 * K1 · 宿主效果 `theme.write`：把插件交来的 VS Code 配色**原文**写进宿主主题库。
 *
 * 这是**宿主文件**（不是插件代码）：插件只交数据（扩展 id + 每个主题的名称 / 原文 / 是否
 * 依赖 `include`），映射（JSONC 解析 → HeroUI token → 主题库落盘）全在这里。
 *
 * 与主树 1:1 的口径（`AppearanceSettings.tsx` 的导入实现）：
 *   - `hasInclude` 的主题**跳过**并计 `skipped`（主树 `skipped_include`）；
 *   - 解析 / 转换抛错的主题计 `failed`，不影响其它主题；
 *   - 主题 id = `vscodeThemeSlug(\`${extensionId}-${name}\`)`（含 48 字符截断，**不许改**）；
 *   - 写成功后把「本次第一个 light / 第一个 dark」交给宿主统一选中（主树 308-309）；
 *   - **不做删除**：删除导入主题是宿主外观页既有能力，插件不提供入口。
 */
import {
  notifyHostEffectChanged,
  registerHostEffect,
  registerHostEffectPreference,
  type HostEffectMessage,
  type HostEffectResult,
  type HostEffectSelection,
} from "@/plugins/host-effects";
import { setDarkTheme, setLightTheme } from "@/hooks/useTheme";
import {
  IMPORTED_THEMES_CHANGED_EVENT,
  importedThemeSources,
  upsertImportedThemes,
  type ImportedTheme,
} from "./imported-themes";
import { convertVscodeTheme, parseVscodeThemeJson, vscodeThemeSlug } from "./vscode-theme";

/** 插件交来的一条主题（VS Code 配色原文 + 名称 / 明暗 / 是否依赖 include）。 */
export interface ThemeWriteTheme {
  name: string;
  /** VS Code 主题 JSON 原文（可能带 JSONC 注释） */
  colors: string;
  /** uiTheme 原文（仅参考；明暗以宿主转换结果为准） */
  mode?: string;
  hasInclude?: boolean;
}

export interface ThemeWriteInput {
  extensionId: string;
  themes: ThemeWriteTheme[];
}

/**
 * 宿主侧的体积闸门：插件交来的 `colors` 原文不是「插件自觉」，宿主自己也要按原内置服务的
 * 三道闸过一遍（`theme_marketplace_service.go` 的 `themeMaxEntryBytes` / `themeMaxThemes` /
 * `themeMaxTotalExtractBytes`）。
 *
 * 体积一律按 **UTF-8 字节数**算（原服务量的是解压后的字节，不是字符数）。
 */
export interface ThemeWriteLimits {
  /** 单条主题原文上限（原服务 16MiB） */
  entryBytes: number;
  /** 一次最多处理的主题条数（原服务 64 条） */
  maxThemes: number;
  /** 一次处理的原文总量上限（原服务 64MiB） */
  totalBytes: number;
}

/** 默认闸门：与原内置服务同值。 */
export const THEME_WRITE_LIMITS: ThemeWriteLimits = {
  entryBytes: 16 << 20,
  maxThemes: 64,
  totalBytes: 64 << 20,
};

/** 宿主偏好键：写成功后要落地的「当前浅色 / 深色主题」。 */
export const THEME_LIGHT_PREFERENCE = "ui.theme_light";
export const THEME_DARK_PREFERENCE = "ui.theme_dark";

/** 提示文案键（查**插件字典**；由插件 `i18n.zh/en` 提供）。 */
export const THEME_WRITE_MESSAGE_KEYS = {
  success: "theme.import.success",
  skipped: "theme.import.skipped_include",
  failed: "theme.import.failed",
  empty: "theme.import.empty",
} as const;

function asRecord(value: unknown): Record<string, unknown> | null {
  if (typeof value !== "object" || value === null || Array.isArray(value)) return null;
  return value as Record<string, unknown>;
}

/**
 * UTF-8 字节数（不分配中间缓冲区；孤立代理项按 TextEncoder 的口径记 3 字节）。
 *
 * 闸门必须量字节：一条 16MiB 的中文主题按 `String.length` 算只有约 5.6M 字符，
 * 会把上限放宽近三倍。
 */
function utf8ByteLength(text: string): number {
  let bytes = 0;
  let index = 0;
  while (index < text.length) {
    const code = text.charCodeAt(index);
    if (code < 0x80) {
      bytes += 1;
    } else if (code < 0x800) {
      bytes += 2;
    } else if (code >= 0xd800 && code <= 0xdbff && index + 1 < text.length) {
      const next = text.charCodeAt(index + 1);
      if (next >= 0xdc00 && next <= 0xdfff) {
        bytes += 4;
        index += 1;
      } else {
        bytes += 3;
      }
    } else {
      bytes += 3;
    }
    index += 1;
  }
  return bytes;
}

/**
 * 三道闸：按原内置服务 `extractThemesFromVSIX` 的循环语义过滤插件交来的主题。
 *
 * 原服务逐条 `for` 下去：
 *   - `len(themes) >= themeMaxThemes` → `break`：**超条数的静默丢弃**，不计数；
 *   - `remaining <= 0` → `break`：总量用尽后**静默丢弃**剩余，不计数；
 *   - `limit := min(themeMaxEntryBytes, remaining)`，读条目超 `limit` → `remaining -= limit; continue`：
 *     **这条丢弃**（既不算 applied 也不算 skipped / failed），但预算按上限扣掉；
 *   - `hasInclude`（原服务里 path 为空）直接 append，**不占**总量预算。
 *
 * 宿主照搬同一语义：超限的主题不进库、不计入任何计数，也不新增用户可见文案
 * （一条都不剩时照旧落 `theme.import.empty`）。
 */
function gateThemes(themes: readonly ThemeWriteTheme[], limits: ThemeWriteLimits): ThemeWriteTheme[] {
  const accepted: ThemeWriteTheme[] = [];
  let remaining = limits.totalBytes;
  for (const theme of themes) {
    if (accepted.length >= limits.maxThemes) break;
    if (theme.hasInclude) {
      accepted.push(theme);
      continue;
    }
    if (remaining <= 0) break;
    const size = utf8ByteLength(theme.colors);
    const limit = Math.min(limits.entryBytes, remaining);
    if (size > limit) {
      remaining -= limit;
      continue;
    }
    remaining -= size;
    accepted.push(theme);
  }
  return accepted;
}

/** 把插件交来的 `input` 收成 {@link ThemeWriteInput}；形状不对就整条不执行。 */
export function parseThemeWriteInput(value: unknown): ThemeWriteInput | null {
  const record = asRecord(value);
  if (!record) return null;
  const extensionId = typeof record.extensionId === "string" ? record.extensionId : "";
  if (extensionId === "") return null;
  if (!Array.isArray(record.themes)) return null;
  const themes: ThemeWriteTheme[] = [];
  for (const raw of record.themes) {
    const item = asRecord(raw);
    if (!item) continue;
    if (typeof item.colors !== "string") continue;
    themes.push({
      name: typeof item.name === "string" ? item.name : "",
      colors: item.colors,
      mode: typeof item.mode === "string" ? item.mode : undefined,
      hasInclude: item.hasInclude === true,
    });
  }
  return { extensionId, themes };
}

/**
 * 写主题库：先过三道闸，再逐条转换，最后**一次性**落盘，回三个计数与提示 / 选中项。
 *
 * `limits` 仅供单测注入小上限；运行时一律用 {@link THEME_WRITE_LIMITS}。
 */
export async function applyThemeWrite(
  input: ThemeWriteInput,
  limits: ThemeWriteLimits = THEME_WRITE_LIMITS,
): Promise<HostEffectResult> {
  let applied = 0;
  let skipped = 0;
  let failed = 0;
  let firstLightId: string | null = null;
  let firstDarkId: string | null = null;
  const written: ImportedTheme[] = [];

  for (const theme of gateThemes(input.themes, limits)) {
    if (theme.hasInclude) {
      skipped += 1;
      continue;
    }
    try {
      const raw = parseVscodeThemeJson(theme.colors);
      const converted = convertVscodeTheme(raw);
      const rawName = typeof raw.name === "string" ? raw.name : "";
      const name = theme.name.trim() || rawName.trim() || input.extensionId;
      // id 纳入扩展标识：不同扩展可能有同名主题（如多个 "One Dark Pro"），
      // 只用 name 生成会在 upsert 时静默覆盖、丢掉配色。
      const id = vscodeThemeSlug(`${input.extensionId}-${name}`);
      written.push({
        id,
        name,
        mode: converted.mode,
        source: input.extensionId,
        tokens: converted.tokens,
        importedAt: Date.now(),
      });
      // 同一 mode 只自动选「第一个」变体（通常是最主推那套），
      // 避免多个变体按循环顺序把选中项改成最后一个。
      if (converted.mode === "light") {
        if (!firstLightId) firstLightId = id;
      } else if (!firstDarkId) {
        firstDarkId = id;
      }
      applied += 1;
    } catch {
      failed += 1;
    }
  }

  // 一次导入多个主题只写库一次（逐条写是 O(条数 × 库字节数) 的整库读改写）。
  // 没有任何主题转换成功时不落盘、不发事件、不推同步。
  upsertImportedThemes(written);

  const messages: HostEffectMessage[] = [];
  if (applied > 0) messages.push({ key: THEME_WRITE_MESSAGE_KEYS.success, args: { n: applied } });
  if (skipped > 0) messages.push({ key: THEME_WRITE_MESSAGE_KEYS.skipped, args: { n: skipped } });
  if (failed > 0) messages.push({ key: THEME_WRITE_MESSAGE_KEYS.failed, args: { n: failed } });
  if (applied === 0 && skipped === 0 && failed === 0) {
    messages.push({ key: THEME_WRITE_MESSAGE_KEYS.empty });
  }

  const selections: HostEffectSelection[] = [];
  if (firstLightId) selections.push({ key: THEME_LIGHT_PREFERENCE, value: firstLightId });
  if (firstDarkId) selections.push({ key: THEME_DARK_PREFERENCE, value: firstDarkId });

  return { applied, skipped, failed, messages, selections };
}

/**
 * 「已导入」= 宿主主题库里有来源是这个扩展的主题（`ImportedTheme.source`，零新字段）。
 *
 * 入参两种都认：完整入参 `{ extensionId, themes }`，或行 props 里取出来的扩展 id 字符串
 * （`rowState.keyProp` 指向的那个值）。
 *
 * 行态推导会对每一行调一次：source 集合按库版本缓存（见 `importedThemeSources`），
 * 库没变就不再重读整座主题库 —— 推导开销从 O(行数 × 库字节数) 降到一次整库读 + O(行数)。
 */
export function isThemeWritten(input: unknown): boolean {
  const extensionId =
    typeof input === "string" && input !== ""
      ? input
      : parseThemeWriteInput(input)?.extensionId ?? "";
  if (extensionId === "") return false;
  return importedThemeSources().has(extensionId);
}

registerHostEffectPreference(THEME_LIGHT_PREFERENCE, (value) => setLightTheme(value));
registerHostEffectPreference(THEME_DARK_PREFERENCE, (value) => setDarkTheme(value));

// 宿主主题库被别处改动（外观页删掉一个导入主题）时，也通知订阅者重算「已完成」行态
if (typeof window !== "undefined") {
  window.addEventListener(IMPORTED_THEMES_CHANGED_EVENT, notifyHostEffectChanged);
}

registerHostEffect<ThemeWriteInput>({
  effect: "theme.write",
  capability: "theme.write",
  async apply(input) {
    const parsed = parseThemeWriteInput(input);
    if (!parsed) return { applied: 0, skipped: 0, failed: 0, messages: [{ key: THEME_WRITE_MESSAGE_KEYS.empty }] };
    return applyThemeWrite(parsed);
  },
  isApplied: isThemeWritten,
});
