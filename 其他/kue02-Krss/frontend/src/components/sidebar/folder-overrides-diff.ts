import type { Feed, ProxyMode } from "@/types/api";
import type { SyncFeedField } from "@/plugins/types";

export type AiChoice = "keep" | "global" | "on" | "off";
export type R18Choice = "keep" | "on" | "off";
export type ProxyChoice = "keep" | "inherit" | "proxy" | "direct";

export interface FolderOverrideSelection {
  autoTranslate: AiChoice;
  autoSummary: AiChoice;
  qualityAutoScore: AiChoice;
  readerMode: AiChoice;
  /** undefined = 不修改；true = 开；false = 关 */
  isR18: boolean | undefined;
  /** undefined = 不修改 */
  proxyMode: "inherit" | "proxy" | "direct" | undefined;
}

export type OverrideFieldKey =
  | "autoTranslate"
  | "autoSummary"
  | "qualityAutoScore"
  | "readerMode"
  | "isR18"
  | "proxyMode";

export interface StandardOverrideFieldDiff {
  field: OverrideFieldKey;
  /** i18n key：字段名 */
  labelKey: string;
  /** i18n key：旧值/新值文案 */
  beforeKey: string;
  afterKey: string;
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
}

const FIELD_LABEL_KEYS: Record<OverrideFieldKey, string> = {
  autoTranslate: "feeds.auto_translate",
  autoSummary: "feeds.auto_summary",
  qualityAutoScore: "feeds.quality_auto_score",
  readerMode: "feeds.reader_mode",
  isR18: "feeds.r18_content",
  proxyMode: "proxy.override_label",
};

const AI_VALUE_KEYS: Record<"global" | "on" | "off", string> = {
  global: "feeds.follow_global",
  on: "feeds.on",
  off: "feeds.off",
};

const READER_VALUE_KEYS: Record<"global" | "on" | "off", string> = {
  global: "feeds.follow_global",
  on: "feeds.reader_mode_on",
  off: "feeds.reader_mode_off",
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

export function hasOverrideSelection(selection: FolderOverrideSelection): boolean {
  return (
    selection.autoTranslate !== "keep" ||
    selection.autoSummary !== "keep" ||
    selection.qualityAutoScore !== "keep" ||
    selection.readerMode !== "keep" ||
    selection.isR18 !== undefined ||
    selection.proxyMode !== undefined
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
  field: "autoTranslate" | "autoSummary" | "qualityAutoScore" | "readerMode",
  labelKey: string,
  current: boolean | null | undefined,
  choice: AiChoice,
): { diff: StandardOverrideFieldDiff; custom: boolean } | null {
  if (choice === "keep") return null;
  const target: boolean | null =
    choice === "global" ? null : choice === "on";
  const normalized = current ?? null;
  if (sameTriState(normalized, target)) return null;
  const keys = field === "readerMode" ? READER_VALUE_KEYS : AI_VALUE_KEYS;
  return {
    diff: {
      field,
      labelKey,
      beforeKey: keys[triStateKey(normalized)],
      afterKey: keys[triStateKey(target)],
    },
    // 当前值是显式开/关才算已有自定义；null/undefined 是默认的跟随全局
    custom: normalized !== null,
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
    push(
      aiDiff(
        "readerMode",
        FIELD_LABEL_KEYS.readerMode,
        feed.readerMode,
        selection.readerMode,
      ),
    );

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
    }
  }

  return {
    changed,
    hasCustom: changed.filter((item) => item.hasCustom),
    other: changed.filter((item) => !item.hasCustom),
    changedIds: changed.map((item) => item.feed.id),
    standardChangedIds,
    pluginUpdates,
  };
}
