/**
 * 插件贡献图标的解析规则（与 SDK `sdk/plugin/icon.go` 的 `IsIconAssetPath` / `IconAssetExtensions`
 * 同口径；前后端/契约测试同源见 `icons.test.tsx`）。
 *
 * 图标字符串两种写法，判定顺序固定：
 *  1. **内置 lucide 名**：命中 `icon-names.ts` 白名单，行为与旧版一致；
 *  2. **插件包内相对路径**：如 `icons/bilibili.svg`、`assets/logo.png`，由宿主后端
 *     `GET /api/plugin-icons/:id/assets/*path` 直接返回图片字节。
 *
 * 包内路径拒绝规则（与 SDK `IsIconAssetPath` 一致）：trim 后非空、长度 ≤ 512、不含 `://`、
 * 不以 `/` 或 `\` 开头、不含反斜杠、不含空白与控制字符、路径段无 `..` / 空段、
 * 小写扩展名在白名单内。外链 URL、绝对路径、目录穿越、非图片扩展名、缺 pluginId ——
 * 一律降级为「无图标」，不拒装、不报错、不阻塞其余贡献。
 */
import { PLUGIN_ICONS, type PluginIconName } from "./icon-names";

/** 允许作为包内资产图标的扩展名（与后端 `pluginIconContentTypes` / SDK `IconAssetExtensions` 同源）。 */
export const PLUGIN_ICON_ASSET_EXTENSIONS = [
  ".svg",
  ".png",
  ".jpg",
  ".jpeg",
  ".webp",
  ".gif",
  ".ico",
  ".avif",
] as const;

/** 包内资产路径长度上限（字符数，含扩展名；与 SDK `maxIconAssetPathLength` 一致）。 */
const MAX_ASSET_PATH_LENGTH = 512;

/** 内置图标名语法（与 SDK `builtinIconNamePattern` 一致；白名单判定在渲染层）。 */
const BUILTIN_NAME_RE = /^[a-z0-9][a-z0-9-]*$/;

export type PluginIconResolved =
  | { kind: "builtin"; name: PluginIconName }
  | { kind: "asset"; url: string }
  | { kind: "none" };

function isControlOrWhitespace(raw: string): boolean {
  for (const ch of raw) {
    const code = ch.charCodeAt(0);
    if (code <= 0x20 || code === 0x7f) return true;
  }
  return false;
}

/**
 * 包内相对路径合法性校验。合法返回去掉首尾空白的路径原文；非法返回 null。
 * 只做字符串层校验：文件是否存在 / 是否 symlink / 是否超 2MB 由后端读盘时把关。
 */
function validateAssetPath(raw: string): string | null {
  const path = raw.trim();
  if (!path || path.length > MAX_ASSET_PATH_LENGTH) return null;
  if (path.includes("://")) return null;
  if (path.startsWith("/") || path.startsWith("\\")) return null;
  if (path.includes("\\")) return null;
  if (isControlOrWhitespace(path)) return null;

  const segments = path.split("/");
  if (segments.some((segment) => segment === "" || segment === "..")) return null;

  const dot = path.lastIndexOf(".");
  if (dot <= 0) return null;
  const ext = path.slice(dot).toLowerCase();
  if (!(PLUGIN_ICON_ASSET_EXTENSIONS as readonly string[]).includes(ext)) return null;
  return path;
}

/** 把包内相对路径拼成宿主资产访问地址（各段单独 encodeURIComponent，避免 `#` / `?` / 空格穿透路径）。 */
export function pluginAssetIconUrl(pluginId: string, path: string): string {
  const segments = path.split("/").map(encodeURIComponent).join("/");
  return `/api/plugin-icons/${encodeURIComponent(pluginId)}/assets/${segments}`;
}

/**
 * 判断 raw 是不是合法的图标引用写法（内置名语法或包内资产路径），不做白名单判定。
 * 与 SDK `IsValidIconReference` 同口径：供面板/区域规范化层放行图标字段，未知内置名由渲染层回退。
 */
export function isValidIconReferenceSyntax(raw?: string): boolean {
  const value = (raw ?? "").trim();
  if (!value) return false;
  return BUILTIN_NAME_RE.test(value) || validateAssetPath(value) !== null;
}

/**
 * 解析贡献图标字符串。
 *
 * @param raw 贡献项声明的图标（`AreaContribution.Icon` / `RowAction.Icon` / `ModalSpec.Icon`…）
 * @param pluginId 所属插件 id；包内资产图标必需，缺省时资产路径降级为无图标
 */
export function resolvePluginIcon(raw?: string, pluginId?: string): PluginIconResolved {
  const value = (raw ?? "").trim();
  if (!value) return { kind: "none" };

  if (Object.prototype.hasOwnProperty.call(PLUGIN_ICONS, value)) {
    return { kind: "builtin", name: value as PluginIconName };
  }

  const assetPath = validateAssetPath(value);
  if (!assetPath || !pluginId) return { kind: "none" };
  return { kind: "asset", url: pluginAssetIconUrl(pluginId, assetPath) };
}
