/**
 * 插件设置「schema 归一」——契约 v2 §3.3 / §3.4 的 P0 落地（纯函数、无副作用）。
 *
 * 三件事：
 *   1. 旧结构归一：PluginSection[] → SettingsGroup[]（旧结构无 description 默认空串、layout 默认 stack）；
 *      PluginField 类型映射：secret→password、bool→switch、text/select 同名，未识别回退 text。
 *   2. credentialSites（string[]）→ credential 字段组：每 site 一组（跨插件按 site 去重由宿主聚合层做，
 *      本函数只对传入列表内部去重）。
 *   3. schema.actions → settings.section 的 PluginContribution：让 schema 声明的动作能被后端
 *      findContribution 命中（Surface 固定 settings.section、Action=action.id、RequirePermissions=action.permissions）。
 *
 * 只做「类型/结构归一」，不渲染、不发请求、不改任何现有组件行为。
 */
import type {
  PluginContribution,
  PluginField,
  PluginSection,
  SettingsAction,
  SettingsField,
  SettingsFieldType,
  SettingsGroup,
  SettingsSchema,
} from "./types";

/** 前后端都认的字段类型枚举（§3.2）。 */
const SETTINGS_FIELD_TYPES: readonly SettingsFieldType[] = [
  "text",
  "password",
  "url",
  "number",
  "textarea",
  "switch",
  "select",
  "radio",
  "credential",
  "action",
  "label",
  "divider",
];

/** 旧类型 → 新类型的显式映射（§3.3）。 */
const LEGACY_FIELD_TYPE_MAP: Record<string, SettingsFieldType> = {
  text: "text",
  secret: "password",
  bool: "switch",
  select: "select",
};

/** 新类型 → legacy PluginField["type"] 的降级映射（用于填 Contribution.fields，仅兜底渲染）。 */
const SETTINGS_TO_PLUGIN_TYPE: Record<SettingsFieldType, PluginField["type"]> = {
  text: "text",
  password: "secret",
  url: "text",
  number: "text",
  textarea: "text",
  switch: "bool",
  select: "select",
  radio: "select",
  credential: "text",
  action: "text",
  label: "text",
  divider: "text",
};

/**
 * 归一单个字段类型：先查旧映射，再认新枚举，最后回退 text（§5.5 未知 type 必须兜底，不能炸）。
 */
export function normalizeFieldType(type: string | undefined): SettingsFieldType {
  if (!type) return "text";
  const mapped = LEGACY_FIELD_TYPE_MAP[type];
  if (mapped) return mapped;
  if ((SETTINGS_FIELD_TYPES as readonly string[]).includes(type)) {
    return type as SettingsFieldType;
  }
  return "text";
}

/** 归一单个字段（旧 PluginField 与部分 SettingsField 通用；逐项带过去，缺省不臆造）。 */
export function normalizeField(field: PluginField | SettingsField): SettingsField {
  const type = normalizeFieldType(field.type);
  const out: SettingsField = { type, key: field.key };
  if (field.label !== undefined) out.label = field.label;
  if (field.placeholder !== undefined) out.placeholder = field.placeholder;
  if (field.help !== undefined) out.help = field.help;
  if (field.required !== undefined) out.required = field.required;
  if (field.options !== undefined) {
    out.options = field.options.map((option) => ({ value: option.value, label: option.label }));
  }
  // SettingsField 才有的可选属性。
  const rich = field as SettingsField;
  if (rich.disabled !== undefined) out.disabled = rich.disabled;
  if (rich.secret !== undefined) out.secret = rich.secret;
  if (rich.multiline !== undefined) out.multiline = rich.multiline;
  if (rich.rows !== undefined) out.rows = rich.rows;
  if (rich.min !== undefined) out.min = rich.min;
  if (rich.max !== undefined) out.max = rich.max;
  if (rich.step !== undefined) out.step = rich.step;
  if (rich.site !== undefined) out.site = rich.site;
  if (rich.field !== undefined) out.field = rich.field;
  if (rich.default !== undefined) out.default = rich.default;
  if (rich.visibleWhen !== undefined) out.visibleWhen = rich.visibleWhen;
  return out;
}

/** 旧设置段 → 归一后的分组（§3.3）：旧结构无 description 默认空串、layout 默认 stack。 */
export function sectionToGroup(section: PluginSection): SettingsGroup {
  return {
    id: section.id,
    title: section.title,
    description: section.description ?? "",
    layout: "stack",
    fields: (section.fields ?? []).map(normalizeField),
  };
}

/**
 * credentialSites → credential 字段组（§3.3）：每 site 一组。
 * 组 id 用 `credential.<site>`，字段 key=site 内的 cookie，供设置页渲染站点 Cookie 输入。
 */
/** 凭证站点的展示文案（由调用方按 i18n 提供，避免本模块写死中文）。 */
export interface CredentialSiteLabels {
  /** 分组标题，如 "{{site}} 凭证" / "{{site}} credentials" */
  groupTitle: (site: string) => string;
  /** 字段标签，如 "{{site}} Cookie" */
  fieldLabel: (site: string) => string;
}

const DEFAULT_CREDENTIAL_LABELS: CredentialSiteLabels = {
  groupTitle: (site) => `${site} credentials`,
  fieldLabel: (site) => `${site} Cookie`,
};

export function credentialSitesToGroups(
  sites: string[],
  labels: CredentialSiteLabels = DEFAULT_CREDENTIAL_LABELS,
): SettingsGroup[] {
  const groups: SettingsGroup[] = [];
  const seen = new Set<string>();
  for (const raw of sites) {
    const site = raw.trim();
    if (!site || seen.has(site)) continue;
    seen.add(site);
    groups.push({
      id: `credential.${site}`,
      title: labels.groupTitle(site),
      layout: "stack",
      fields: [
        {
          type: "credential",
          key: "cookie",
          site,
          field: "cookie",
          label: labels.fieldLabel(site),
          secret: true,
          multiline: true,
        },
      ],
    });
  }
  return groups;
}

export interface NormalizeSettingsInput {
  /** 旧结构：设置段列表（无 schema 时使用） */
  sections?: PluginSection[];
  /** 旧结构：要读的站点（自动生成 credential 组） */
  credentialSites?: string[];
  /** 新结构：原生 schema（给了就以它为准，旧 sections / credentialSites 忽略，避免重复） */
  schema?: SettingsSchema;
  /** 凭证组文案（按 i18n 提供；缺省用英文兜底） */
  credentialLabels?: CredentialSiteLabels;
}

/**
 * 把插件的旧声明（sections / credentialSites）或原生 schema 归一成统一的 SettingsSchema。
 * 给了 schema 就以 schema 为准（它是作者显式声明的权威结构）；否则由旧结构合成。
 */
export function normalizeSettings(input: NormalizeSettingsInput): SettingsSchema {
  if (input.schema) {
    return { version: input.schema.version ?? 1, groups: [...input.schema.groups] };
  }
  const groups: SettingsGroup[] = (input.sections ?? []).map(sectionToGroup);
  groups.push(...credentialSitesToGroups(input.credentialSites ?? [], input.credentialLabels));
  return { version: 1, groups };
}

/** SettingsField（新）→ PluginField（legacy），用于填 Contribution.fields（§3.4，仅兜底渲染）。 */
function toPluginField(field: SettingsField): PluginField {
  const out: PluginField = {
    key: field.key,
    label: field.label ?? field.key,
    type: SETTINGS_TO_PLUGIN_TYPE[field.type],
  };
  if (field.required !== undefined) out.required = field.required;
  if (field.placeholder !== undefined) out.placeholder = field.placeholder;
  if (field.help !== undefined) out.help = field.help;
  if (field.options !== undefined) {
    out.options = field.options.map((option) => ({ value: option.value, label: option.label }));
  }
  return out;
}

function actionToContribution(
  pluginId: string,
  group: SettingsGroup,
  action: SettingsAction,
): PluginContribution {
  const contribution: PluginContribution = {
    plugin: pluginId,
    id: `settings.${group.id}.${action.id}`,
    surface: "settings.section",
    action: action.id,
    label: action.label ?? action.id,
    selection: "none",
  };
  if (action.icon !== undefined) contribution.icon = action.icon;
  if (action.fields !== undefined) contribution.fields = action.fields.map(toPluginField);
  if (action.confirm !== undefined) contribution.confirm = action.confirm.title;
  if (action.permissions !== undefined) {
    contribution.requirePermissions = dedupePermissions(action.permissions);
  }
  return contribution;
}

/** 去空白、去重并保持声明顺序；空结果返回 undefined（不落字段）。 */
function dedupePermissions(items: string[]): string[] | undefined {
  const out: string[] = [];
  const seen = new Set<string>();
  for (const item of items) {
    const perm = item.trim();
    if (!perm || seen.has(perm)) continue;
    seen.add(perm);
    out.push(perm);
  }
  return out.length > 0 ? out : undefined;
}

/**
 * 把 settings.schema 的 groups[].actions[] 归一成 settings.section 的 PluginContribution 集合（§3.4）。
 * 与后端 Go 侧 SchemaActionsToContributions 同规则：空 id 丢弃、重复 action.id 只留第一条
 * （findContribution 只按 Surface+Action 匹配、不比对 id，重名会错配）。
 */
export function schemaActionsToContributions(
  pluginId: string,
  schema: SettingsSchema,
): PluginContribution[] {
  const contributions: PluginContribution[] = [];
  const seen = new Set<string>();
  for (const group of schema.groups) {
    for (const action of group.actions ?? []) {
      if (!action.id || seen.has(action.id)) continue;
      seen.add(action.id);
      contributions.push(actionToContribution(pluginId, group, action));
    }
  }
  return contributions;
}
