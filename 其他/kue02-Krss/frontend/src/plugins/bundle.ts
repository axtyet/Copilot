import type { MarketBundleMember, MarketPlugin } from "@/plugins/api";
import type { PluginMeta } from "@/plugins/types";

/** 成员不可用原因（与普通市场插件的拦截口径一致）：
 * - sourceFailed：成员链接对应的来源拉取失败（`member.error`）；
 * - missing：后端在该来源 registry 里没找到插件（`member.plugin` 为 null）；
 * - incompatible：插件与当前宿主版本不兼容（`compatibility.compatible === false`）；
 * - notInstallable：市场条目没有当前平台可安装的包；
 * - minVersion：市场版本不满足成员 `minVersion`（或已装低于要求且无可更新版本）。 */
export type BundleMemberUnavailable =
  | "sourceFailed"
  | "missing"
  | "incompatible"
  | "notInstallable"
  | "minVersion";

/** 插件包成员的解析结果：后端解析出的市场插件条目 + 本机安装态 + 可执行动作。 */
export type BundleMemberResolution = {
  member: MarketBundleMember;
  /** 后端解析到的插件条目；来源不可用 / 未找到时为 null */
  plugin: MarketPlugin | null;
  /** 成员 URL 片段里的插件 id（兜底 `plugin.id`）：供卡片 key / 行测试号 / 展示 */
  id: string;
  /** 成员链接解出的 base registry 地址；缺失时回落 `plugin.source`（安装时透传） */
  source?: string;
  /** 是否已安装（本机清单优先，市场状态兜底） */
  installed: boolean;
  installedVersion?: string;
  /** 已装但低于插件包要求的 minVersion，且市场有更新的版本可装 */
  needsUpdate: boolean;
  unavailable?: BundleMemberUnavailable;
  /** 现在可以点安装 / 更新 */
  installable: boolean;
};

type ParsedVersion = { nums: number[]; pre: string[] };

function parseVersion(raw?: string): ParsedVersion {
  let v = (raw ?? "").trim().replace(/^v/i, "");
  const plus = v.indexOf("+");
  if (plus >= 0) v = v.slice(0, plus);
  let pre: string[] = [];
  const dash = v.indexOf("-");
  if (dash >= 0) {
    const suffix = v.slice(dash + 1);
    if (suffix) pre = suffix.split(".");
    v = v.slice(0, dash);
  }
  const nums = v.split(".").map((part) => {
    const match = /^[0-9]+/.exec(part);
    if (!match) return 0;
    const n = Number.parseInt(match[0], 10);
    return Number.isFinite(n) ? n : 0;
  });
  return { nums, pre };
}

function parsePreNumber(s: string): bigint | null {
  if (!/^[0-9]+$/.test(s)) return null;
  try {
    return BigInt(s);
  } catch {
    return null;
  }
}

function comparePreIdent(a: string, b: string): number {
  const an = parsePreNumber(a);
  const bn = parsePreNumber(b);
  if (an !== null && bn !== null) {
    if (an === bn) return 0;
    return an > bn ? 1 : -1;
  }
  if (an !== null) return -1;
  if (bn !== null) return 1;
  if (a === b) return 0;
  return a > b ? 1 : -1;
}

/**
 * SemVer 2.0 版本号比较，与后端 internal/selfupdate.CompareVersions 同口径：
 * 忽略 v/V 前缀与 +build，主.次.修订缺段补 0；同号正式版 > 预发布版；
 * 预发布段按 . 分段，数字段低于非数字段，ASCII 字典序，前缀相同时段数多者更大。
 */
export function compareVersions(a?: string, b?: string): number {
  const pa = parseVersion(a);
  const pb = parseVersion(b);
  const len = Math.max(pa.nums.length, pb.nums.length);
  for (let i = 0; i < len; i += 1) {
    const x = pa.nums[i] ?? 0;
    const y = pb.nums[i] ?? 0;
    if (x !== y) return x > y ? 1 : -1;
  }
  if (pa.pre.length === 0 && pb.pre.length === 0) return 0;
  if (pa.pre.length === 0) return 1;
  if (pb.pre.length === 0) return -1;
  const preLen = Math.min(pa.pre.length, pb.pre.length);
  for (let i = 0; i < preLen; i += 1) {
    const c = comparePreIdent(pa.pre[i] ?? "", pb.pre[i] ?? "");
    if (c !== 0) return c;
  }
  if (pa.pre.length === pb.pre.length) return 0;
  return pa.pre.length < pb.pre.length ? -1 : 1;
}

/** 版本是否满足最低要求（没有 minVersion = 不限制；没有版本号 = 不满足）。 */
export function isVersionAtLeast(version?: string, minVersion?: string): boolean {
  if (!minVersion) return true;
  if (!version) return false;
  return compareVersions(version, minVersion) >= 0;
}

/**
 * 解析成员链接：`https://.../registry.json#<plugin-id>`。
 * 返回 base registry 地址与片段 id；链接非法 / 片段为空时返回 null。
 */
export function parseBundleMemberURL(
  url: string,
): { registry: string; id: string } | null {
  const raw = (url ?? "").trim();
  if (!raw) return null;
  let parsed: URL;
  try {
    parsed = new URL(raw);
  } catch {
    return null;
  }
  let fragment = parsed.hash.replace(/^#/, "");
  if (!fragment) return null;
  try {
    fragment = decodeURIComponent(fragment);
  } catch {
    // 片段是非法百分号编码：保留原始片段，不抛错。
  }
  const hashIndex = raw.indexOf("#");
  const registry = hashIndex >= 0 ? raw.slice(0, hashIndex) : raw;
  return { registry, id: fragment };
}

/** 成员展示 / 定位用 id：URL 片段优先，兜底后端解析出的 `plugin.id`。 */
export function bundleMemberID(member: MarketBundleMember): string {
  return parseBundleMemberURL(member.url)?.id ?? member.plugin?.id ?? "";
}

/** 成员安装来源：URL 解出的 base registry 优先，兜底 `plugin.source`。 */
export function bundleMemberSource(member: MarketBundleMember): string | undefined {
  return parseBundleMemberURL(member.url)?.registry || member.plugin?.source || undefined;
}

/**
 * 解析插件包的成员状态：直接消费后端附在成员上的 `plugin`，不再按 id 在市场清单里猜来源。
 * - 已装且满足 minVersion：已安装（不自动更新）；
 * - 已装但低于 minVersion 且市场有满足要求的更新版本：needsUpdate（可点更新）；
 * - 未装且市场版本满足 minVersion、兼容、有平台包：installable；
 * - 来源失败 / 无条目 / 不兼容 / 无平台包 / 版本不够：unavailable。
 */
export function resolveBundleMembers(
  bundle: MarketPlugin,
  installed: Map<string, PluginMeta>,
): BundleMemberResolution[] {
  return (bundle.plugins ?? []).map((member) => {
    const parsed = parseBundleMemberURL(member.url);
    const plugin = member.plugin ?? null;
    const id = parsed?.id ?? plugin?.id ?? "";
    const source = parsed?.registry || plugin?.source || undefined;
    const local = id ? installed.get(id) : undefined;
    const installedVersion = local?.version ?? plugin?.installedVersion;
    const isInstalled = local !== undefined || Boolean(plugin?.installed);
    const incompatible = plugin?.compatibility?.compatible === false;
    const noPlatforms = plugin
      ? Object.keys(plugin.platforms ?? {}).length === 0
      : true;

    const base = { member, plugin, id, source };

    if (member.error) {
      return {
        ...base,
        installed: false,
        needsUpdate: false,
        unavailable: "sourceFailed",
        installable: false,
      };
    }
    if (!plugin) {
      return {
        ...base,
        installed: false,
        needsUpdate: false,
        unavailable: "missing",
        installable: false,
      };
    }
    if (isInstalled && isVersionAtLeast(installedVersion, member.minVersion)) {
      return {
        ...base,
        installed: true,
        installedVersion,
        needsUpdate: false,
        installable: false,
      };
    }
    if (incompatible) {
      return {
        ...base,
        installed: isInstalled,
        installedVersion,
        needsUpdate: false,
        unavailable: "incompatible",
        installable: false,
      };
    }
    if (noPlatforms) {
      return {
        ...base,
        installed: isInstalled,
        installedVersion,
        needsUpdate: false,
        unavailable: "notInstallable",
        installable: false,
      };
    }
    if (isInstalled) {
      // 已装版本不满足要求：目标版本满足 minVersion 且比已装新时才给出更新动作。
      if (
        isVersionAtLeast(plugin.version, member.minVersion) &&
        compareVersions(plugin.version, installedVersion) > 0
      ) {
        return {
          ...base,
          installed: true,
          installedVersion,
          needsUpdate: true,
          installable: true,
        };
      }
      return {
        ...base,
        installed: true,
        installedVersion,
        needsUpdate: false,
        unavailable: "minVersion",
        installable: false,
      };
    }
    if (!isVersionAtLeast(plugin.version, member.minVersion)) {
      return {
        ...base,
        installed: false,
        needsUpdate: false,
        unavailable: "minVersion",
        installable: false,
      };
    }
    return {
      ...base,
      installed: false,
      needsUpdate: false,
      installable: true,
    };
  });
}

/** 插件包卡片的已装进度：已装人数 / 总成员数（含不可解析成员，避免进度虚高）。 */
export function bundleProgress(resolutions: BundleMemberResolution[]): {
  done: number;
  total: number;
  pending: BundleMemberResolution[];
  allInstalled: boolean;
} {
  const total = resolutions.length;
  const isDone = (r: BundleMemberResolution) =>
    r.installed && !r.needsUpdate && !r.unavailable;
  const done = resolutions.filter(isDone).length;
  const pending = resolutions.filter((r) => r.installable);
  return {
    done,
    total,
    pending,
    allInstalled: total > 0 && resolutions.every(isDone),
  };
}
