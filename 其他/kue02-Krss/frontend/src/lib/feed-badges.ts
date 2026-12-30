import type {
  ContentType,
  Feed,
  FeedIconBadgeOverrides,
  FeedIconBadgeScope,
  FeedSyncSource,
} from "@/types/api";
import type { PluginFeedBadgeSpec, PluginMeta } from "@/plugins/types";

/** 徽标键：宿主视图标记 */
export const FEED_BADGE_KEY_VIEW = "view";
/** 徽标键：旧的插件图标徽标（`feed.iconBadgePath`） */
export const FEED_BADGE_KEY_ICON = "icon";

export type FeedBadgeSource = "view" | "icon" | "sync" | "plugin";

/** 徽标生命周期：persistent = 持续动态；oneshot = 一次性动态（被看过消费后沉底，有新变化再回到最前） */
export type FeedBadgeLifecycle = "persistent" | "oneshot";

/** 解析前的一枚角标定义（不含 React 图标，由组件按 source 渲染） */
export interface FeedBadgeLayer {
  key: string;
  source: FeedBadgeSource;
  label: string;
  /** 悬浮提示里的解释文字（内置徽标走文案；插件徽标用 manifest.badges[].description，动态返回可覆盖） */
  description?: string;
  /** 图片类图标 URL（图标徽标 / 同步源 Logo / 通用插件徽标） */
  iconUrl?: string;
  /** 同步源 / 插件主图标回退（PluginLogo 用） */
  pluginIcon?: string;
  pluginId?: string;
  badgeId?: string;
  /** 视图角标对应的内容类型 */
  contentType?: ContentType;
  /** 生命周期；省略等价 persistent */
  lifecycle?: FeedBadgeLifecycle;
  /** 最近一次变化时间（UTC ISO）；有它才参与「最新变化置顶 / 消费沉底」排序 */
  changedAt?: string;
  /** 插件给的内容版本（与 changedAt 一起组成消费 token） */
  revision?: string;
}

/** 设置页 / 批量设置里可逐个开关的徽标条目 */
export interface FeedBadgeCatalogEntry {
  key: string;
  label: string;
  source: FeedBadgeSource;
  description?: string;
  iconUrl?: string;
  pluginIcon?: string;
  pluginId?: string;
  badgeId?: string;
  contentType?: FeedBadgeLayer["contentType"];
  /** 生命周期（插件目录可显示「一次性 / 持续」）；省略等价 persistent */
  lifecycle?: FeedBadgeLifecycle;
}

export interface FeedBadgeGlobalSettings {
  enabled: boolean;
  scope: FeedIconBadgeScope;
  hidden: string[];
}

export interface ResolvedFeedBadgeSettings {
  enabled: boolean;
  scope: FeedIconBadgeScope;
  isVisible: (key: string) => boolean;
}

export type FeedBadgePlacement = "sidebar" | "entry";

/** 把可能来自服务端 / 本地草稿的覆盖对象收窄成合法形状；空对象返回 null */
export function normalizeFeedBadgeOverrides(
  overrides: FeedIconBadgeOverrides | null | undefined,
): FeedIconBadgeOverrides | null {
  if (!overrides) return null;
  const out: FeedIconBadgeOverrides = {};
  if (typeof overrides.enabled === "boolean") out.enabled = overrides.enabled;
  if (
    overrides.scope === "sidebar" ||
    overrides.scope === "entries" ||
    overrides.scope === "both"
  ) {
    out.scope = overrides.scope;
  }
  if (overrides.visibility) {
    const visibility: Record<string, "show" | "hide"> = {};
    for (const [key, value] of Object.entries(overrides.visibility)) {
      const trimmed = key.trim();
      if (!trimmed) continue;
      if (value === "show" || value === "hide") visibility[trimmed] = value;
    }
    if (Object.keys(visibility).length > 0) out.visibility = visibility;
  }
  if (out.enabled === undefined && out.scope === undefined && !out.visibility) {
    return null;
  }
  return out;
}

/** 两个覆盖对象是否等价（用于批量设置 diff / 判断是否还有变化） */
export function feedBadgeOverridesEqual(
  a: FeedIconBadgeOverrides | null | undefined,
  b: FeedIconBadgeOverrides | null | undefined,
): boolean {
  const canonical = (value: FeedIconBadgeOverrides | null | undefined) => {
    const normalized = normalizeFeedBadgeOverrides(value);
    if (!normalized) return null;
    const visibility = normalized.visibility
      ? Object.fromEntries(
          Object.entries(normalized.visibility).sort(([left], [right]) =>
            left.localeCompare(right),
          ),
        )
      : undefined;
    return { ...normalized, visibility };
  };
  return JSON.stringify(canonical(a)) === JSON.stringify(canonical(b));
}

/** 全局设置 + 订阅级覆盖 → 该订阅实际生效的开关 / 范围 / 单枚可见性 */
export function resolveFeedBadgeSettings(
  overrides: FeedIconBadgeOverrides | null | undefined,
  global: FeedBadgeGlobalSettings,
): ResolvedFeedBadgeSettings {
  const normalized = normalizeFeedBadgeOverrides(overrides);
  const enabled = normalized?.enabled ?? global.enabled;
  const scope = normalized?.scope ?? global.scope;
  const hidden = new Set(global.hidden);
  const visibility = normalized?.visibility ?? {};
  return {
    enabled,
    scope,
    isVisible: (key: string) => {
      const item = visibility[key];
      if (item === "hide") return false;
      if (item === "show") return true;
      return !hidden.has(key);
    },
  };
}

/** 当前显示范围是否覆盖某个摆放位置 */
export function coversPlacement(
  scope: FeedIconBadgeScope,
  placement: FeedBadgePlacement,
): boolean {
  if (scope === "both") return true;
  return scope === (placement === "sidebar" ? "sidebar" : "entries");
}

export function splitPluginBadgeKey(
  key: string,
): { pluginId: string; badgeId: string } | null {
  const index = key.indexOf(":");
  if (index <= 0 || index === key.length - 1) return null;
  return { pluginId: key.slice(0, index), badgeId: key.slice(index + 1) };
}

function findBadge(
  plugin: PluginMeta | undefined,
  badgeId: string,
): PluginFeedBadgeSpec | undefined {
  return plugin?.badges?.find((badge) => badge.id === badgeId);
}

function pluginBadgeIconUrl(pluginId: string, badge: PluginFeedBadgeSpec | undefined) {
  return badge?.icon || `/api/plugin-icons/${pluginId}/badges/${badge?.id ?? ""}`;
}

/** 所有可配置的徽标（全局设置 / 文件夹 / 编辑订阅共用同一份目录） */
export function buildFeedBadgeCatalog(
  plugins: PluginMeta[] | undefined,
  t: (key: string, options?: Record<string, unknown>) => string,
): FeedBadgeCatalogEntry[] {
  const entries: FeedBadgeCatalogEntry[] = [
    {
      key: FEED_BADGE_KEY_VIEW,
      source: "view",
      label: t("feeds.feed_badge_view"),
      description: t("feeds.feed_badge_view_hint"),
      lifecycle: "persistent",
    },
    {
      key: FEED_BADGE_KEY_ICON,
      source: "icon",
      label: t("feeds.feed_badge_icon"),
      description: t("feeds.feed_badge_icon_hint"),
      lifecycle: "persistent",
    },
  ];
  const seen = new Set(entries.map((entry) => entry.key));
  for (const plugin of plugins ?? []) {
    const isSync =
      Boolean(plugin.sync) || Boolean(plugin.permissions?.includes("sync.source"));
    if (isSync) {
      const key = `sync:${plugin.id}`;
      if (!seen.has(key)) {
        seen.add(key);
        entries.push({
          key,
          source: "sync",
          label: plugin.name || plugin.id,
          description: t("feeds.feed_badge_sync_hint"),
          pluginIcon: plugin.icon,
          pluginId: plugin.id,
          lifecycle: "oneshot",
        });
      }
    }
    for (const badge of plugin.badges ?? []) {
      const key = `${plugin.id}:${badge.id}`;
      if (seen.has(key)) continue;
      seen.add(key);
      entries.push({
        key,
        source: "plugin",
        label: badge.label || badge.id,
        description: badge.description || plugin.name || plugin.id,
        iconUrl: pluginBadgeIconUrl(plugin.id, badge),
        pluginIcon: plugin.icon,
        pluginId: plugin.id,
        badgeId: badge.id,
        lifecycle: badge.lifecycle === "oneshot" ? "oneshot" : "persistent",
      });
    }
  }
  return entries;
}

/**
 * 解析一枚订阅的角标层序（左 → 右 = 前 → 后）：
 * 身份（同步源优先，其次图标徽标）→ 其余图标徽标 → 插件通用徽标 → 视图角标。
 * 这里只返回「候选层」，是否显示由 resolveFeedBadgeSettings().isVisible 决定。
 */
export function resolveFeedBadgeLayers(
  feed: Pick<Feed, "iconBadgePath" | "syncSource" | "pluginBadges" | "badgeStates">,
  options: {
    plugins?: PluginMeta[];
    contentType?: ContentType;
    showView?: boolean;
    t: (key: string, options?: Record<string, unknown>) => string;
  },
): FeedBadgeLayer[] {
  const { plugins, contentType, showView, t } = options;
  const layers: FeedBadgeLayer[] = [];
  const seen = new Set<string>();

  if (feed.syncSource) {
    const sync: FeedSyncSource = feed.syncSource;
    const syncKey = `sync:${sync.pluginId}`;
    const plugin = plugins?.find((item) => item.id === sync.pluginId);
    const syncState = feed.badgeStates?.[syncKey];
    const name = sync.label || plugin?.name || sync.pluginId || t("feeds.sync_source_badge");
    layers.push({
      key: syncKey,
      source: "sync",
      label: name,
      description: syncState?.description?.trim() || t("feeds.feed_badge_sync_hint"),
      pluginIcon: sync.icon || plugin?.icon,
      pluginId: sync.pluginId,
      lifecycle: "oneshot",
      changedAt: syncState?.changedAt,
      revision: syncState?.revision,
    });
    seen.add(syncKey);
  }

  if (feed.iconBadgePath) {
    layers.push({
      key: FEED_BADGE_KEY_ICON,
      source: "icon",
      label: t("feeds.feed_badge_icon"),
      description: t("feeds.feed_badge_icon_hint"),
      iconUrl: `/icons/${feed.iconBadgePath}`,
      lifecycle: "persistent",
    });
    seen.add(FEED_BADGE_KEY_ICON);
  }

  // 插件徽标依赖插件目录解析 label / description / 图标：
  // 目录未就绪（首屏异步加载 / 失败 / 未登录）时先不渲染，避免把内部键 "plugin:badge" 暴露成提示；
  // 目录已就绪但找不到插件或徽标声明（插件卸载 / 旧缓存残留键）时同样跳过。
  for (const key of feed.pluginBadges ?? []) {
    if (!key || seen.has(key)) continue;
    const parsed = splitPluginBadgeKey(key);
    if (!parsed) continue;
    if (!plugins) continue;
    const plugin = plugins.find((item) => item.id === parsed.pluginId);
    const badge = findBadge(plugin, parsed.badgeId);
    if (!plugin || !badge) continue;
    const state = feed.badgeStates?.[key];
    layers.push({
      key,
      source: "plugin",
      label: state?.label?.trim() || badge.label?.trim() || badge.id,
      description:
        state?.description?.trim() ||
        badge.description?.trim() ||
        plugin.name?.trim() ||
        t("feeds.feed_badge_plugin_hint"),
      iconUrl: badge.icon || `/api/plugin-icons/${parsed.pluginId}/badges/${parsed.badgeId}`,
      pluginIcon: plugin.icon,
      pluginId: parsed.pluginId,
      badgeId: parsed.badgeId,
      lifecycle: badge.lifecycle === "oneshot" ? "oneshot" : "persistent",
      changedAt: state?.changedAt,
      revision: state?.revision,
    });
    seen.add(key);
  }

  if (showView && contentType && !seen.has(FEED_BADGE_KEY_VIEW)) {
    layers.push({
      key: FEED_BADGE_KEY_VIEW,
      source: "view",
      label: t("feeds.feed_badge_view"),
      description: t("feeds.feed_badge_view_hint"),
      contentType,
      lifecycle: "persistent",
    });
  }
  return layers;
}

/** 给订阅覆盖对象打补丁（undefined 字段不修改；所有字段清空返回 null） */
export function patchFeedBadgeOverrides(
  current: FeedIconBadgeOverrides | null | undefined,
  patch: {
    enabled?: boolean | null;
    scope?: FeedIconBadgeScope | null;
    visibility?: Record<string, "show" | "hide" | null>;
  },
): FeedIconBadgeOverrides | null {
  const next: FeedIconBadgeOverrides = {
    ...(normalizeFeedBadgeOverrides(current) ?? {}),
  };
  if (patch.enabled !== undefined) {
    if (patch.enabled === null) delete next.enabled;
    else next.enabled = patch.enabled;
  }
  if (patch.scope !== undefined) {
    if (patch.scope === null) delete next.scope;
    else next.scope = patch.scope;
  }
  if (patch.visibility) {
    const visibility = { ...(next.visibility ?? {}) };
    for (const [key, value] of Object.entries(patch.visibility)) {
      if (value === "show" || value === "hide") visibility[key] = value;
      else delete visibility[key];
    }
    if (Object.keys(visibility).length > 0) next.visibility = visibility;
    else delete next.visibility;
  }
  return normalizeFeedBadgeOverrides(next);
}


/** 一枚动态徽标的消费 token：changedAt + revision；没有 changedAt 的静态徽标不可消费。 */
export function feedBadgeStateToken(layer: FeedBadgeLayer): string | undefined {
  if (!layer.changedAt) return undefined;
  return `${layer.changedAt}|${layer.revision ?? ""}`;
}

/** 一次性徽标是否已被当前版本消费（changedAt / revision 一变就自动失效）。 */
export function isFeedBadgeConsumed(
  feedId: string | undefined,
  layer: FeedBadgeLayer,
  consumed: Record<string, Record<string, string>> | undefined,
): boolean {
  if (!feedId || layer.lifecycle !== "oneshot") return false;
  const token = feedBadgeStateToken(layer);
  if (!token) return false;
  return consumed?.[feedId]?.[layer.key] === token;
}

/**
 * 解析动态徽标时间戳（UTC RFC3339 / RFC3339Nano）为毫秒；小数秒统一规范到 3 位（毫秒），
 * 避免不同引擎对 6/9 位小数秒的 Date.parse 差异；空值或无法解析（NaN）显式回退 undefined。
 */
export function parseFeedBadgeChangedAt(value: string | undefined): number | undefined {
  if (!value) return undefined;
  const trimmed = value.trim();
  if (!trimmed) return undefined;
  const normalized = trimmed.replace(
    /^(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(?:\.(\d+))?(.*)$/,
    (_match, base: string, fraction: string | undefined, rest: string) => {
      if (fraction === undefined) return `${base}${rest}`;
      const millis = `${fraction}000`.slice(0, 3);
      return `${base}.${millis}${rest}`;
    },
  );
  const parsed = Date.parse(normalized);
  return Number.isNaN(parsed) ? undefined : parsed;
}

export interface FeedBadgeOrderOptions {
  feedId?: string;
  consumed?: Record<string, Record<string, string>>;
}

/**
 * 按「最新变化在前」排序可见徽标：
 * 1. 有 changedAt 且未消费（或持续型）→ 按 changedAt 倒序；
 * 2. 已消费的一次性徽标 → 沉到所有活跃徽标之后（同组按 changedAt 倒序）；
 * 3. 无 changedAt 的静态徽标（视图 / 图标 / 尚未变化过的同步源）→ 保持原候选顺序垫底。
 * 同一时间戳保持原顺序；不修改输入数组。
 */
export function orderFeedBadgeLayers(
  layers: readonly FeedBadgeLayer[],
  options: FeedBadgeOrderOptions = {},
): FeedBadgeLayer[] {
  const { feedId, consumed } = options;
  const indexed = layers.map((layer, index) => ({
    layer,
    index,
    at: parseFeedBadgeChangedAt(layer.changedAt),
    consumed: isFeedBadgeConsumed(feedId, layer, consumed),
  }));
  const bucket = (item: (typeof indexed)[number]) => {
    if (item.at !== undefined) return item.consumed ? 1 : 0;
    return item.consumed ? 1 : 2;
  };
  indexed.sort((a, b) => {
    const ba = bucket(a);
    const bb = bucket(b);
    if (ba !== bb) return ba - bb;
    if (ba === 0 || ba === 1) {
      const diff = (b.at ?? 0) - (a.at ?? 0);
      if (diff !== 0) return diff;
    }
    return a.index - b.index;
  });
  return indexed.map((item) => item.layer);
}

/**
 * 徽标层实际用于提示的文案：同步源 / 插件徽标 / 视图 / 图标徽标。
 * 组件里 tooltip 与 aria-label 共用。
 */
export function feedBadgeTooltip(
  layer: FeedBadgeLayer,
  t: (key: string, options?: Record<string, unknown>) => string,
): string {
  switch (layer.source) {
    case "sync":
      return t("feeds.sync_source_tooltip", { name: layer.label });
    case "view": {
      const label = layer.contentType
        ? t(`content_type.${layer.contentType}`)
        : layer.label;
      return t("feeds.feed_badge_view_tooltip", { name: label });
    }
    case "icon":
      return t("feeds.feed_badge_icon_tooltip");
    default:
      return layer.label;
  }
}
