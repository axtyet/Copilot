import type { FavoriteScopeProgress, FavoriteSource } from "@/types/favorites";

/**
 * 收藏夹/列表进度汇总：
 * - scopes 是后端返回的分页抓取范围（收藏夹、合集、赞同、划线、公开来源）；
 * - total 只有所有匹配范围都拿到平台总数时才有值（0 表示平台未给总数）；
 * - hasMore 表示至少还有一个范围可以从平台继续拉下一页。
 */
export interface FavoriteScopeSummary {
  scopes: FavoriteScopeProgress[];
  hasMore: boolean;
  total: number | null;
  loaded: number;
  remaining: number;
  cooldownUntil: string | null;
  lastError: string;
}

/**
 * 把一条收藏夹行匹配到后端的分页范围。
 *
 * 大部分范围（B站收藏夹/合集、知乎收藏夹、划线）名称与条目收藏夹一致；
 * 知乎「赞同」是一个统一范围，条目按内容类型分散在「赞同的回答 / 赞同的文章 …」行里。
 */
export function scopesForFolder(
  scopes: FavoriteScopeProgress[],
  source: FavoriteSource,
  folder: string,
): FavoriteScopeProgress[] {
  return scopes.filter((scope) => {
    if (scope.source !== source) return false;
    if (scope.folder === folder) return true;
    if (
      scope.kind === "zhihu_voted" &&
      folder.startsWith("赞同") &&
      scope.folder === "赞同"
    ) {
      return true;
    }
    return false;
  });
}

function isFutureTime(value: string | undefined, now: number): boolean {
  if (!value) return false;
  const time = new Date(value).getTime();
  return Number.isFinite(time) && time > now;
}

export function summarizeScopes(
  scopes: FavoriteScopeProgress[],
  now = Date.now(),
): FavoriteScopeSummary {
  let allTotalsKnown = scopes.length > 0;
  let total = 0;
  let loaded = 0;
  let hasMore = false;
  let cooldownUntil: string | null = null;
  let cooldownTime = 0;
  let lastError = "";

  for (const scope of scopes) {
    loaded += scope.loaded;
    if (scope.total > 0) {
      total += scope.total;
    } else {
      allTotalsKnown = false;
    }
    if (scope.hasMore) hasMore = true;
    if (!lastError && scope.lastError) lastError = scope.lastError;
    if (isFutureTime(scope.cooldownUntil, now)) {
      const time = new Date(scope.cooldownUntil!).getTime();
      if (time > cooldownTime) {
        cooldownTime = time;
        cooldownUntil = scope.cooldownUntil!;
      }
    }
  }

  const knownTotal = allTotalsKnown ? total : null;
  const remaining =
    knownTotal !== null ? Math.max(knownTotal - loaded, 0) : 0;
  return {
    scopes,
    hasMore,
    total: knownTotal,
    loaded,
    remaining,
    cooldownUntil,
    lastError,
  };
}

/** 第一栏收藏夹行尾的数量文本：还有更多时显示 已加载/总数 或 已加载+，加载完恢复本地条数。 */
export function folderProgressLabel(
  loaded: number,
  summary: FavoriteScopeSummary,
  hideTotal = false,
): string {
  if (!summary.hasMore) return String(loaded);
  if (!hideTotal && summary.total !== null && summary.total > 0) {
    return `${loaded}/${Math.max(summary.total, loaded)}`;
  }
  return `${loaded}+`;
}

/**
 * 知乎「赞同」按内容类型拆成「赞同的回答 / 赞同的文章 …」展示，条目共享同一个
 * 赞同范围（分母是跨类型总数）。选中这种子行时不能把类型内本地条数配上游总数
 * 显示成「8/20」，只展示本地条数（还有更多时带 +）。
 */
export function hidesScopeTotal(
  scopes: FavoriteScopeProgress[],
  folder: string,
): boolean {
  return scopes.some(
    (scope) =>
      scope.kind === "zhihu_voted" &&
      folder.startsWith("赞同") &&
      scope.folder !== folder,
  );
}

/** 冷却剩余分钟数（向上取整，至少 1 分钟）。 */
export function cooldownMinutes(
  cooldownUntil: string | null,
  now = Date.now(),
): number {
  if (!cooldownUntil) return 0;
  const diff = new Date(cooldownUntil).getTime() - now;
  if (!Number.isFinite(diff) || diff <= 0) return 0;
  return Math.max(1, Math.ceil(diff / 60_000));
}

/** 是否有后台正在自动补齐（未冷却、且不是永久失败）的范围。 */
export function hasActiveBackfill(
  scopes: FavoriteScopeProgress[],
  now = Date.now(),
): boolean {
  return scopes.some(
    (scope) =>
      scope.hasMore &&
      cooldownMinutes(scope.cooldownUntil ?? null, now) === 0 &&
      (!scope.lastError || isCooldownLikeError(scope.lastError)),
  );
}

/** 冷却到期后来源仍会带着上一次风控错误文案，但后台会自动重试，这类范围要继续轮询。 */
function isCooldownLikeError(message: string): boolean {
  return /冷却|cooldown|风控|rate limit|HTTP\s*(412|403)/i.test(message);
}

/**
 * 后台补齐进度轮询间隔：
 * - 有活跃补齐或冷却到期待重试的范围：1.5 秒刷新进度；
 * - 只剩冷却中的范围：5 秒慢轮询，冷却结束后台自动续跑后界面也能跟上；
 * - 只有非风控错误或无剩余：停止轮询。
 */
export function favoriteScopePollingInterval(
  scopes: FavoriteScopeProgress[],
  now = Date.now(),
): number | false {
  let active = false;
  let cooling = false;
  for (const scope of scopes) {
    if (!scope.hasMore) continue;
    const cooldownUntil = scope.cooldownUntil
      ? new Date(scope.cooldownUntil).getTime()
      : 0;
    if (
      Number.isFinite(cooldownUntil) &&
      cooldownUntil > now
    ) {
      cooling = true;
      continue;
    }
    if (!scope.lastError || isCooldownLikeError(scope.lastError)) active = true;
  }
  if (active) return 1500;
  if (cooling) return 5000;
  return false;
}

/** 从匹配范围里挑出下一次「继续加载」要推进的 scope（按后端返回顺序取第一个还有更多的）。 */
export function nextPendingScope(
  scopes: FavoriteScopeProgress[],
): FavoriteScopeProgress | null {
  return scopes.find((scope) => scope.hasMore) ?? null;
}
export interface ScopeLoadErrorDescriptor {
  /** i18n key under favorites.* */
  key:
    | "scope_cooldown"
    | "scope_error_risk"
    | "scope_error_not_found"
    | "scope_error_login"
    | "scope_error_generic";
  minutes?: number;
}

/** 把后端续拉失败的文案收敛成前端可本地化的提示，避免英文界面直接透传中文 message。 */
export function scopeLoadErrorDescriptor(
  raw: string | undefined,
  fallbackMinutes = 15,
): ScopeLoadErrorDescriptor {
  const message = (raw ?? "").trim();
  if (/冷却|cooldown/i.test(message)) {
    const match = message.match(/约\s*(\d+)\s*分钟/);
    const minutes = match ? Math.max(1, Number(match[1])) : fallbackMinutes;
    return { key: "scope_cooldown", minutes };
  }
  if (/风控|rate limit|HTTP\s*(412|403)/i.test(message)) {
    return { key: "scope_error_risk" };
  }
  // 登录失效文案常同时提到「账号」（如「无法读取知乎账号信息，请重新登录」），必须先判登录。
  if (/登录|Cookie|cookie/i.test(message)) {
    return { key: "scope_error_login" };
  }
  if (/范围不存在|账号|不存在|not found/i.test(message)) {
    return { key: "scope_error_not_found" };
  }
  return { key: "scope_error_generic" };
}
