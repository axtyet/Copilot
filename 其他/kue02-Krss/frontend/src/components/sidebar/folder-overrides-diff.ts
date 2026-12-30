import type {
  Feed,
  FeedArticleMode,
  FeedIconBadgeOverrides,
  FeedIconBadgeScope,
  ProxyMode,
} from "@/types/api";
import { getFeedArticleMode } from "@/lib/article-mode";
import {
  normalizeFeedBadgeOverrides,
  patchFeedBadgeOverrides,
} from "@/lib/feed-badges";
import type { SyncFeedField } from "@/plugins/types";

export type AiChoice = "keep" | "global" | "on" | "off";
export type ArticleModeChoice = "keep" | "global" | FeedArticleMode;
export type R18Choice = "keep" | "on" | "off";
export type ProxyChoice = "keep" | "inherit" | "proxy" | "direct";
export type BadgeScopeChoice = "keep" | "global" | FeedIconBadgeScope;
export type BadgeVisibilityChoice = "keep" | "global" | "show" | "hide";

export interface FolderOverrideSelection {
  autoTranslate: AiChoice;
  autoSummary: AiChoice;
  qualityAutoScore: AiChoice;
  articleMode: ArticleModeChoice;
  /** undefined = 不修改；true = 开；false = 关 */
  isR18: boolean | undefined;
  /** undefined = 不修改 */
  proxyMode: "inherit" | "proxy" | "direct" | undefined;
  /** 图标角标：keep = 不修改；global = 跟随全局；on/off = 覆盖开关 */
  badgeEnabled?: AiChoice;
  /** 图标角标范围：keep = 不修改；global = 跟随全局；其余为显式覆盖 */
  badgeScope?: BadgeScopeChoice;
  /** 逐徽标显隐：key → keep / global（清除覆盖）/ show / hide */
  badgeVisibility?: Record<string, BadgeVisibilityChoice>;
}

export type OverrideFieldKey =
  | "autoTranslate"
  | "autoSummary"
  | "qualityAutoScore"
  | "articleMode"
  | "isR18"
  | "proxyMode"
  | "badgeEnabled"
  | "badgeScope"
  | `badgeVisibility:${string}`;

export interface StandardOverrideFieldDiff {
  field: OverrideFieldKey;
  /** i18n key：字段名 */
  labelKey: string;
  /** i18n key：旧值/新值文案 */
  beforeKey: string;
  afterKey: string;
  /** 可选：动态名称（如某个徽标的标签）——有值时优先于 labelKey 的翻译结果 */
  label?: string;
  /** 可选：动态旧值 / 新值文案（有值时优先于 beforeKey/afterKey） */
  beforeText?: string;
  afterText?: string;
}

/** 插件字段没有 i18n key：字段名/旧值/新值都是 manifest 声明与 syncFields 原始文本 */
export interface PluginOverrideFieldDiff {
  kind: "plugin";
  field: `plugin:${string}:${string}`;
  pluginId: string;
  fieldId: string;
  label: string;
  before: string;
  after: string;
}

export type OverrideFieldDiff =
  | StandardOverrideFieldDiff
  | PluginOverrideFieldDiff;

export function isPluginFieldDiff(
  diff: OverrideFieldDiff,
): diff is PluginOverrideFieldDiff {
  return "kind" in diff && diff.kind === "plugin";
}

/** 批量设置里某个插件字段的显式目标值（只包含用户开启「设置」的字段） */
export interface PluginFieldTarget {
  pluginId: string;
  field: SyncFeedField;
  value: string;
}

/** 逐订阅局部更新：只带本订阅实际变化的选中字段，保留其它 syncFields 不动 */
export interface PluginFeedUpdate {
  id: string;
  title: string;
  /**
   * 当前文件夹 id（根目录订阅省略）。单订阅 PUT 的 folderId 语义是「不传 = 挪到根」，
   * 必须带上当前所属文件夹才能保持订阅原有分组不变。
   */
  folderId?: string;
  syncFields: Record<string, string>;
}

export interface ChangedFeed {
  feed: Feed;
  diffs: OverrideFieldDiff[];
  /** 被改变的字段里至少有一个当前值不是默认（跟随全局 / 关 / 跟随上级 / 非空插件值） */
  hasCustom: boolean;
}

export interface FolderOverridesDiff {
  changed: ChangedFeed[];
  hasCustom: ChangedFeed[];
  other: ChangedFeed[];
  changedIds: string[];
  /** 只包含 AI / 阅读 / 网络等标准字段发生变化的订阅，避免把插件专属订阅误写标准覆盖 */
  standardChangedIds: string[];
  /** 每个需要更新插件字段的订阅一条，供逐订阅 PUT /api/feeds/:id 使用 */
  pluginUpdates: PluginFeedUpdate[];
  /** 每个需要更新图标角标覆盖的订阅一条，供逐订阅 PATCH /api/feeds/:id/icon-badge-overrides 使用 */
  badgeUpdates: { id: string; overrides: FeedIconBadgeOverrides | null }[];
}

type StandardOverrideFieldKey = Exclude<
  OverrideFieldKey,
  `badgeVisibility:${string}`
>;

const FIELD_LABEL_KEYS: Record<StandardOverrideFieldKey, string> = {
  autoTranslate: "feeds.auto_translate",
  autoSummary: "feeds.auto_summary",
  qualityAutoScore: "feeds.quality_auto_score",
  articleMode: "feeds.reader_mode",
  isR18: "feeds.r18_content",
  proxyMode: "proxy.override_label",
  badgeEnabled: "feeds.feed_badge_override_title",
  badgeScope: "feeds.feed_badge_scope_label",
};

const AI_VALUE_KEYS: Record<"global" | "on" | "off", string> = {
  global: "feeds.follow_global",
  on: "feeds.on",
  off: "feeds.off",
};

const ARTICLE_MODE_VALUE_KEYS: Record<"global" | FeedArticleMode, string> = {
  global: "feeds.follow_global",
  reader: "feeds.reader_mode_on",
  rss: "feeds.reader_mode_off",
  site: "feeds.reader_mode_site",
};

const R18_VALUE_KEYS: Record<"on" | "off", string> = {
  on: "feeds.on",
  off: "feeds.off",
};

const PROXY_VALUE_KEYS: Record<ProxyMode, string> = {
  inherit: "proxy.follow_parent",
  proxy: "proxy.use_proxy",
  direct: "proxy.direct",
  smart: "proxy.smart",
};

const BADGE_SCOPE_VALUE_KEYS: Record<FeedIconBadgeScope | "global", string> = {
  global: "feeds.follow_global",
  sidebar: "feeds.feed_badge_scope_sidebar",
  entries: "feeds.feed_badge_scope_entries",
  both: "feeds.feed_badge_scope_both",
};

const BADGE_VISIBILITY_VALUE_KEYS: Record<"global" | "show" | "hide", string> = {
  global: "feeds.follow_global",
  show: "feeds.feed_badge_show",
  hide: "feeds.feed_badge_hide",
};

export function hasOverrideSelection(selection: FolderOverrideSelection): boolean {
  return (
    selection.autoTranslate !== "keep" ||
    selection.autoSummary !== "keep" ||
    selection.qualityAutoScore !== "keep" ||
    selection.articleMode !== "keep" ||
    selection.isR18 !== undefined ||
    selection.proxyMode !== undefined ||
    (selection.badgeEnabled !== undefined && selection.badgeEnabled !== "keep") ||
    (selection.badgeScope !== undefined && selection.badgeScope !== "keep") ||
    Object.values(selection.badgeVisibility ?? {}).some(
      (choice) => choice !== "keep",
    )
  );
}

/** true/false/null 是否一致（null 与 undefined 都表示跟随全局） */
function sameTriState(
  current: boolean | null | undefined,
  target: boolean | null,
): boolean {
  return (current ?? null) === target;
}

function triStateKey(value: boolean | null): "global" | "on" | "off" {
  if (value === null) return "global";
  return value ? "on" : "off";
}

function aiDiff(
  field: "autoTranslate" | "autoSummary" | "qualityAutoScore",
  labelKey: string,
  current: boolean | null | undefined,
  choice: AiChoice,
): { diff: StandardOverrideFieldDiff; custom: boolean } | null {
  if (choice === "keep") return null;
  const target: boolean | null =
    choice === "global" ? null : choice === "on";
  const normalized = current ?? null;
  if (sameTriState(normalized, target)) return null;
  return {
    diff: {
      field,
      labelKey,
      beforeKey: AI_VALUE_KEYS[triStateKey(normalized)],
      afterKey: AI_VALUE_KEYS[triStateKey(target)],
    },
    // 当前值是显式开/关才算已有自定义；null/undefined 是默认的跟随全局
    custom: normalized !== null,
  };
}

function articleModeDiff(
  feed: Feed,
  choice: ArticleModeChoice,
): { diff: StandardOverrideFieldDiff; custom: boolean } | null {
  if (choice === "keep") return null;
  const current = getFeedArticleMode(feed);
  const target: FeedArticleMode | null = choice === "global" ? null : choice;
  if (current === target) return null;
  return {
    diff: {
      field: "articleMode",
      labelKey: FIELD_LABEL_KEYS.articleMode,
      beforeKey: ARTICLE_MODE_VALUE_KEYS[current ?? "global"],
      afterKey: ARTICLE_MODE_VALUE_KEYS[target ?? "global"],
    },
    custom: current !== null,
  };
}

/** 某个徽标的显示/隐藏标签（设置列表与确认层共用；t 由调用方传入） */
function badgeVisibilityDiff(
  feed: Feed,
  badgeKey: string,
  badgeLabel: string,
  choice: BadgeVisibilityChoice,
): {
  diff: StandardOverrideFieldDiff;
  custom: boolean;
  target: "global" | "show" | "hide";
  current: "global" | "show" | "hide";
} | null {
  if (choice === "keep") return null;
  const overrides = normalizeFeedBadgeOverrides(feed.iconBadgeOverrides);
  const explicit = overrides?.visibility?.[badgeKey];
  const current: "global" | "show" | "hide" =
    explicit === "show" || explicit === "hide" ? explicit : "global";
  const target = choice;
  if (current === target) return null;
  return {
    diff: {
      field: `badgeVisibility:${badgeKey}`,
      labelKey: "feeds.feed_badge_change_visibility",
      beforeKey: BADGE_VISIBILITY_VALUE_KEYS[current],
      afterKey: BADGE_VISIBILITY_VALUE_KEYS[target],
      label: badgeLabel,
    },
    custom: current !== "global",
    target,
    current,
  };
}

/** 计算本目录下每个订阅在所选字段上的实际变化；只返回真正会变化的订阅与字段 */
export function computeFolderOverridesDiff(
  feeds: Feed[],
  selection: FolderOverrideSelection,
  pluginTargets: PluginFieldTarget[] = [],
): FolderOverridesDiff {
  const changed: ChangedFeed[] = [];
  const standardChangedIds: string[] = [];
  const pluginUpdates: PluginFeedUpdate[] = [];
  const badgeUpdates: { id: string; overrides: FeedIconBadgeOverrides | null }[] = [];

  for (const feed of feeds) {
    const diffs: OverrideFieldDiff[] = [];
    let hasCustom = false;
    let hasStandardChange = false;

    const push = (
      result: { diff: StandardOverrideFieldDiff; custom: boolean } | null,
    ) => {
      if (!result) return;
      diffs.push(result.diff);
      hasStandardChange = true;
      if (result.custom) hasCustom = true;
    };

    push(
      aiDiff(
        "autoTranslate",
        FIELD_LABEL_KEYS.autoTranslate,
        feed.autoTranslate,
        selection.autoTranslate,
      ),
    );
    push(
      aiDiff(
        "autoSummary",
        FIELD_LABEL_KEYS.autoSummary,
        feed.autoSummary,
        selection.autoSummary,
      ),
    );
    push(
      aiDiff(
        "qualityAutoScore",
        FIELD_LABEL_KEYS.qualityAutoScore,
        feed.qualityAutoScore,
        selection.qualityAutoScore,
      ),
    );
    push(articleModeDiff(feed, selection.articleMode));

    if (selection.isR18 !== undefined) {
      // R18 的 undefined 与 false 都算「关」
      const current = feed.isR18 === true;
      if (current !== selection.isR18) {
        diffs.push({
          field: "isR18",
          labelKey: FIELD_LABEL_KEYS.isR18,
          beforeKey: R18_VALUE_KEYS[current ? "on" : "off"],
          afterKey: R18_VALUE_KEYS[selection.isR18 ? "on" : "off"],
        });
        // R18 默认「关」；只有原本开着才算已有自定义
        hasStandardChange = true;
        if (current) hasCustom = true;
      }
    }

    if (selection.proxyMode !== undefined) {
      // 代理 undefined 与 inherit 都算「跟随上级」
      const current: ProxyMode = feed.proxyMode ?? "inherit";
      if (current !== selection.proxyMode) {
        diffs.push({
          field: "proxyMode",
          labelKey: FIELD_LABEL_KEYS.proxyMode,
          beforeKey: PROXY_VALUE_KEYS[current],
          afterKey: PROXY_VALUE_KEYS[selection.proxyMode],
        });
        // 代理默认「跟随上级」；proxy / direct / smart 都算已有自定义
        hasStandardChange = true;
        if (current !== "inherit") hasCustom = true;
      }
    }

    // 图标角标：开关 / 范围 / 逐徽标显隐（订阅级覆盖，保留未选字段不动）
    const badgeEnabledChoice = selection.badgeEnabled ?? "keep";
    const badgeScopeChoice = selection.badgeScope ?? "keep";
    const badgeVisibilityChoices = selection.badgeVisibility ?? {};
    let badgeTarget: FeedIconBadgeOverrides | null = normalizeFeedBadgeOverrides(
      feed.iconBadgeOverrides,
    );
    let badgeChanged = false;
    let badgeCustom = false;

    if (badgeEnabledChoice !== "keep") {
      const current = badgeTarget?.enabled ?? null;
      const target: boolean | null =
        badgeEnabledChoice === "global" ? null : badgeEnabledChoice === "on";
      if ((current ?? null) !== target) {
        diffs.push({
          field: "badgeEnabled",
          labelKey: "feeds.feed_badge_override_mode_label",
          beforeKey: AI_VALUE_KEYS[triStateKey(current)],
          afterKey: AI_VALUE_KEYS[triStateKey(target)],
        });
        badgeChanged = true;
        if (current !== null) badgeCustom = true;
        badgeTarget = patchFeedBadgeOverrides(badgeTarget, {
          enabled: target,
        });
      }
    }

    if (badgeScopeChoice !== "keep") {
      const current: FeedIconBadgeScope | null = badgeTarget?.scope ?? null;
      const target: FeedIconBadgeScope | null =
        badgeScopeChoice === "global" ? null : badgeScopeChoice;
      if (current !== target) {
        diffs.push({
          field: "badgeScope",
          labelKey: "feeds.feed_badge_scope_label",
          beforeKey: BADGE_SCOPE_VALUE_KEYS[current ?? "global"],
          afterKey: BADGE_SCOPE_VALUE_KEYS[target ?? "global"],
        });
        badgeChanged = true;
        if (current !== null) badgeCustom = true;
        badgeTarget = patchFeedBadgeOverrides(badgeTarget, {
          scope: target,
        });
      }
    }

    for (const [badgeKey, choice] of Object.entries(badgeVisibilityChoices)) {
      if (choice === "keep") continue;
      const result = badgeVisibilityDiff(feed, badgeKey, badgeKey, choice);
      if (!result) continue;
      diffs.push(result.diff);
      badgeChanged = true;
      if (result.custom) badgeCustom = true;
      badgeTarget = patchFeedBadgeOverrides(badgeTarget, {
        visibility: {
          [badgeKey]: result.target === "global" ? null : result.target,
        },
      });
    }
    if (badgeChanged) {
      hasCustom ||= badgeCustom;
    }

    // 同步源插件字段：只作用于该插件托管的订阅，按字段当前原始值计算真实变化
    const feedPluginId =
      feed.sourceType === "plugin" ? feed.syncSource?.pluginId : undefined;
    let pluginSyncFields: Record<string, string> | undefined;
    if (feedPluginId) {
      for (const target of pluginTargets) {
        if (target.pluginId !== feedPluginId) continue;
        const before = feed.syncFields?.[target.field.id] ?? "";
        if (before === target.value) continue;
        diffs.push({
          kind: "plugin",
          field: `plugin:${target.pluginId}:${target.field.id}`,
          pluginId: target.pluginId,
          fieldId: target.field.id,
          label: target.field.label,
          before,
          after: target.value,
        });
        // 旧值非空说明这条订阅原本已有自定义字段值
        if (before !== "") hasCustom = true;
        pluginSyncFields ??= {};
        pluginSyncFields[target.field.id] = target.value;
      }
    }

    if (diffs.length > 0) {
      changed.push({ feed, diffs, hasCustom });
      if (hasStandardChange) standardChangedIds.push(feed.id);
      if (pluginSyncFields) {
        pluginUpdates.push({
          id: feed.id,
          title: feed.title,
          ...(feed.folderId ? { folderId: feed.folderId } : {}),
          syncFields: pluginSyncFields,
        });
      }
      if (badgeChanged) {
        badgeUpdates.push({ id: feed.id, overrides: badgeTarget });
      }
    }
  }

  return {
    changed,
    hasCustom: changed.filter((item) => item.hasCustom),
    other: changed.filter((item) => !item.hasCustom),
    changedIds: changed.map((item) => item.feed.id),
    standardChangedIds,
    pluginUpdates,
    badgeUpdates,
  };
}
