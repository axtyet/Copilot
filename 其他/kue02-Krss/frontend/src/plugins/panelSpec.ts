import type {
  PluginContribution,
  PluginPanelMatch,
  PluginPanelSpec,
} from "./types";

/**
 * 富面板挂点（`entry.detail.footer`）的归一与匹配逻辑（契约 v2 §5.4 / §5.5）。
 *
 * 单独成文件是为了**避免循环依赖**：宿主 bridge（`./bridge.ts`）要复用同一套归一/匹配
 * （`plugin:panels.list`），而 `PluginPanel.tsx` 会 import `SandboxFrame.tsx`，`SandboxFrame.tsx`
 * 又 import `bridge.ts` —— bridge 若直接 import `PluginPanel.tsx` 就成环了。
 * 这里只有纯函数 + 一个类型，谁都能安全 import。
 */

/**
 * 面板入口的「当前条目」身份。
 *
 * 只给匹配需要的字段：正文不给（正文要插件自己 `plugin:entries.get` 按权限拿）。
 */
export type PluginPanelEntry = {
  id: string;
  title?: string;
  url?: string;
  /** 条目所属订阅：插件代抓按它解析代理（订阅 → 文件夹 → 全局，含智能档） */
  feedId?: string;
  /**
   * 条目内容类型（article/picture/notification/social/video）；真实 API 可能为 null，
   * 调用方传 `entry.contentType ?? undefined`。用于对象谓词 `types` 匹配。
   */
  contentType?: string;
};

/**
 * 主机后缀匹配：`hostMatches("https://www.bilibili.com/video/x", "bilibili.com")` → true。
 *
 * `match` 支持用逗号分隔多个后缀（如 `youtube.com,youtu.be`），命中任意一个即可。
 * 取 `new URL(url).hostname` 小写后比较：等于后缀，或以 `.`+后缀 结尾。
 * 这么比避免 `evil-bilibili.com` 命中 `bilibili.com`；url 非法（空 / 相对 / 非 http）返回 false。
 */
export function hostMatches(url: string | undefined, match: string): boolean {
  if (!url || !match) return false;
  let hostname: string;
  try {
    hostname = new URL(url).hostname.toLowerCase();
  } catch {
    return false;
  }
  return match.split(",").some((raw) => {
    const target = raw.trim().toLowerCase().replace(/^\.+/, "");
    if (!target) return false;
    return hostname === target || hostname.endsWith(`.${target}`);
  });
}

/**
 * 把任意形态的匹配声明归一成对象谓词（契约 v2 §5.4 / §5.5）：
 *   - undefined / 空 → undefined（= 不限制）；
 *   - 旧字符串 → `{ hosts: [按逗号拆分的后缀…] }`；
 *   - 对象 → 原样返回。
 * `matchSpec` 优先于 `match` 由调用方保证（`it.matchSpec ?? it.match`）。
 */
export function normalizeMatch(
  match: string | PluginPanelMatch | undefined,
): PluginPanelMatch | undefined {
  if (!match) return undefined;
  if (typeof match === "string") {
    const hosts = match
      .split(",")
      .map((raw) => raw.trim())
      .filter(Boolean);
    return hosts.length ? { hosts } : undefined;
  }
  return match;
}

/**
 * 匹配谓词判定：types / feedIds / hosts 三者同时满足才命中；某维度空 = 不限。
 *   - hosts：entry.url 的 host 命中任一后缀（复用 hostMatches）；
 *   - types：entry.contentType 在列表内（列表非空时，缺 contentType 视为不命中）；
 *   - feedIds：`String(entry.feedId)` 在列表内。
 */
export function matchesPanel(
  match: PluginPanelMatch | undefined,
  entry: PluginPanelEntry,
): boolean {
  if (!match) return true;

  const hosts = (match.hosts ?? []).filter(Boolean);
  if (hosts.length > 0 && !hosts.some((host) => hostMatches(entry.url, host))) {
    return false;
  }

  const types = (match.types ?? []).filter(Boolean);
  if (types.length > 0) {
    if (!entry.contentType || !types.includes(entry.contentType)) return false;
  }

  const feedIds = (match.feedIds ?? []).filter((id) => id != null);
  if (feedIds.length > 0) {
    const current = entry.feedId == null ? "" : String(entry.feedId);
    if (!feedIds.some((id) => String(id) === current)) return false;
  }

  return true;
}

/**
 * 把一条贡献归一成 {@link PluginPanelSpec}（契约 v2 §5.4）：
 *   - page 原样（是否渲染由调用方再判非空）；
 *   - slot 取贡献 surface（缺省 `entry.detail.footer`）；
 *   - match 优先 matchSpec，否则旧字符串 → `{hosts:[…]}`；
 *   - title 取 label，icon 取 icon，order 缺省 0。
 */
export function toPanelSpec(contribution: PluginContribution): PluginPanelSpec {
  return {
    slot: contribution.surface || "entry.detail.footer",
    match: normalizeMatch(contribution.matchSpec ?? contribution.match),
    title: contribution.label,
    icon: contribution.icon,
    page: contribution.page,
    order: contribution.order ?? 0,
  };
}
