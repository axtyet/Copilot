/**
 * K0 · F3「声明 ≠ 授权」的前端模型与纯函数。
 *
 * 后端 `GET/PUT /api/plugins/:id/grants` 的形状（`backend/internal/service/plugin_grants.go`
 * 的 `PluginGrants`）是**扁平**的：`declared` / `granted` / `hostsDeclared` / `hostsGranted`
 * 四组词表 + `sources`（key = `capability:<词>` / `host:<域名>`，值 = migration | user）。
 * 早期 brief 里还出现过一份「嵌套」形状（`declared.permissions` / `granted.capabilities[].{value,source}`），
 * 这里两种都认，渲染侧只吃归一后的 {@link PluginGrants} —— 后端换形状不用改组件。
 */
import type { TFunction } from "i18next";
import { asRecord, asString, asStringArray } from "./areas";

export type GrantSource = "migration" | "user";

/** 一条权限词的中英人话说明（宿主下发，插件不可覆盖）。 */
export interface GrantDescription {
  zh: string;
  en: string;
}

/** 一条可切换的授权项：声明了、当前是否授予、这条授权是谁写的。 */
export interface GrantEntry {
  value: string;
  granted: boolean;
  /** 没授权就没有来源（null）；授权了才可能是升级播种 / 用户手动。 */
  source: GrantSource | null;
  /** 宿主下发的人话说明（中英）；缺省为空，组件回落 i18n 文案。 */
  description?: GrantDescription;
  /** 声明里出现的未知能力词（不在宿主词表内）：禁用开关，面板标「未知能力」。 */
  unknown?: boolean;
}

export interface PluginGrants {
  pluginId: string;
  /** 内置插件随二进制分发，视为已授予其声明的全部能力（后端不做逐条授权）。 */
  builtin: boolean;
  /** 宿主能力词表（可授予的词），只用于展示，不参与开关。 */
  capabilities: string[];
  /** 插件声明的已知能力词（原始词，顺序同后端）。 */
  declared: string[];
  /** 已授权的能力词。 */
  granted: string[];
  /** 插件声明的出网域名（原始，顺序同后端）。 */
  hostsDeclared: string[];
  /** 已授权的域名。 */
  hostsGranted: string[];
  /** 声明里的未知能力词（不在宿主词表内，也不是内部词 settings）。 */
  unknownCapabilities: string[];
  /** 插件声明的可替换核心设施（已知词，申请；未授权不生效）。 */
  replacesDeclared: string[];
  /** 已授权的可替换核心设施。 */
  replacesGranted: string[];
  /** 声明里不在宿主可替换设施词表内的词（面板提示，禁授权）。 */
  unknownReplaces: string[];
  /** 可替换设施 → 声明它的插件 id 列表（含本插件）；同一目标被多个插件声明时前端标冲突。 */
  replacesConflicts: Record<string, string[]>;
  /** 当前声明还有未被已确认快照覆盖的项（首次启用 / 更新新增权限 = true；内置插件恒 false）。 */
  consentRequired: boolean;
  /** 全量词表的中英人话说明（词 → {zh, en}），插件不可覆盖。 */
  descriptions: Record<string, GrantDescription>;
  /** 插件声明的能力词，每条一个开关。 */
  capabilityEntries: GrantEntry[];
  /** 插件声明的出网域名，每条一个开关。 */
  hostEntries: GrantEntry[];
  /** 插件声明的可替换核心设施，每条一个开关。 */
  replaceEntries: GrantEntry[];
}

export function emptyGrants(pluginId = ""): PluginGrants {
  return {
    pluginId,
    builtin: false,
    capabilities: [],
    declared: [],
    granted: [],
    hostsDeclared: [],
    hostsGranted: [],
    unknownCapabilities: [],
    replacesDeclared: [],
    replacesGranted: [],
    unknownReplaces: [],
    replacesConflicts: {},
    consentRequired: false,
    descriptions: {},
    capabilityEntries: [],
    hostEntries: [],
    replaceEntries: [],
  };
}

function asSource(value: unknown): GrantSource | null {
  return value === "migration" || value === "user" ? value : null;
}

function asBoolean(value: unknown): boolean {
  return value === true;
}

function asDescriptions(record: Record<string, unknown>): Record<string, GrantDescription> {
  const raw = asRecord(record.descriptions);
  if (!raw) return {};
  const out: Record<string, GrantDescription> = {};
  for (const [word, value] of Object.entries(raw)) {
    const item = asRecord(value);
    if (!item) continue;
    out[word] = { zh: asString(item.zh) ?? "", en: asString(item.en) ?? "" };
  }
  return out;
}

interface FlatInput {
  declared: string[];
  granted: Set<string>;
  hostsDeclared: string[];
  hostsGranted: Set<string>;
  replacesDeclared: string[];
  replacesGranted: Set<string>;
  unknownReplaces: string[];
  sources: Record<string, unknown>;
  unknown: string[];
  descriptions: Record<string, GrantDescription>;
}

function toEntries(input: FlatInput): Pick<
  PluginGrants,
  "capabilityEntries" | "hostEntries" | "replaceEntries"
> {
  const sourceOf = (kind: "capability" | "host" | "replace", value: string): GrantSource | null =>
    asSource(input.sources[`${kind}:${value}`]);

  const capabilityEntries: GrantEntry[] = [
    ...input.declared.map((value) => ({
      value,
      granted: input.granted.has(value),
      source: input.granted.has(value) ? sourceOf("capability", value) : null,
      description: input.descriptions[value],
    })),
    ...input.unknown.map((value) => ({
      value,
      granted: false,
      source: null,
      description: input.descriptions[value],
      unknown: true,
    })),
  ];
  const hostEntries = input.hostsDeclared.map((value) => ({
    value,
    granted: input.hostsGranted.has(value),
    source: input.hostsGranted.has(value) ? sourceOf("host", value) : null,
    description: undefined,
  }));
  const replaceEntries: GrantEntry[] = [
    ...input.replacesDeclared.map((value) => ({
      value,
      granted: input.replacesGranted.has(value),
      source: input.replacesGranted.has(value) ? sourceOf("replace", value) : null,
      description: undefined,
    })),
    ...input.unknownReplaces.map((value) => ({
      value,
      granted: false,
      source: null,
      description: undefined,
      unknown: true,
    })),
  ];
  return { capabilityEntries, hostEntries, replaceEntries };
}

/** 扁平形状：`declared` + `granted` + `sources` 映射。 */
function asReplacesConflicts(raw: unknown): Record<string, string[]> {
  const record = asRecord(raw);
  if (!record) return {};
  const out: Record<string, string[]> = {};
  for (const [target, ids] of Object.entries(record)) {
    out[target] = asStringArray(ids) ?? [];
  }
  return out;
}

function fromFlat(record: Record<string, unknown>): PluginGrants {
  const declared = asStringArray(record.declared) ?? [];
  const granted = new Set(asStringArray(record.granted) ?? []);
  const hostsDeclared = asStringArray(record.hostsDeclared) ?? [];
  const hostsGranted = new Set(asStringArray(record.hostsGranted) ?? []);
  const replacesDeclared = asStringArray(record.replacesDeclared) ?? [];
  const replacesGranted = new Set(asStringArray(record.replacesGranted) ?? []);
  const unknownReplaces = asStringArray(record.unknownReplaces) ?? [];
  const unknown = asStringArray(record.unknownCapabilities) ?? [];
  const descriptions = asDescriptions(record);
  const entries = toEntries({
    declared,
    granted,
    hostsDeclared,
    hostsGranted,
    replacesDeclared,
    replacesGranted,
    unknownReplaces,
    sources: asRecord(record.sources) ?? {},
    unknown,
    descriptions,
  });

  return {
    pluginId: asString(record.pluginId) ?? "",
    builtin: asBoolean(record.builtin),
    capabilities: asStringArray(record.capabilities) ?? [],
    declared,
    granted: [...granted],
    hostsDeclared,
    hostsGranted: [...hostsGranted],
    replacesDeclared,
    replacesGranted: [...replacesGranted],
    unknownReplaces,
    replacesConflicts: asReplacesConflicts(record.replacesConflicts),
    unknownCapabilities: unknown,
    consentRequired: asBoolean(record.consentRequired),
    descriptions,
    ...entries,
  };
}

/** 嵌套形状：`declared.{permissions,hosts}` + `granted.{capabilities,hosts}[].{value,source}`。 */
function fromNested(record: Record<string, unknown>): PluginGrants | null {
  const declared = asRecord(record.declared);
  const granted = asRecord(record.granted);
  if (!declared || !granted) return null;

  const readRows = (raw: unknown): GrantEntry[] => {
    if (!Array.isArray(raw)) return [];
    const rows: GrantEntry[] = [];
    for (const item of raw) {
      const row = asRecord(item);
      if (!row) continue;
      const value = asString(row.value);
      if (!value) continue;
      rows.push({ value, granted: true, source: asSource(row.source) });
    }
    return rows;
  };

  const grantedCaps = readRows(granted.capabilities);
  const grantedHosts = readRows(granted.hosts);
  const capMap = new Map(grantedCaps.map((row) => [row.value, row]));
  const hostMap = new Map(grantedHosts.map((row) => [row.value, row]));

  const declaredCaps = asStringArray(declared.permissions) ?? [];
  const declaredHosts = asStringArray(declared.hosts) ?? [];
  if (declaredCaps.length === 0 && declaredHosts.length === 0 && grantedCaps.length === 0) {
    return null;
  }

  const descriptions = asDescriptions(record);
  const unknownCaps = asStringArray(record.unknownCapabilities) ?? [];
  const capabilityEntries = [
    ...declaredCaps.map((value) => {
      const hit = capMap.get(value);
      return hit
        ? { value, granted: true, source: hit.source, description: descriptions[value] }
        : { value, granted: false, source: null, description: descriptions[value] };
    }),
    ...unknownCaps.map((value) => ({
      value,
      granted: false,
      source: null,
      description: descriptions[value],
      unknown: true,
    })),
  ];
  const hostEntries = declaredHosts.map((value) => {
    const hit = hostMap.get(value);
    return hit
      ? { value, granted: true, source: hit.source }
      : { value, granted: false, source: null };
  });

  return {
    pluginId: asString(record.pluginId) ?? "",
    builtin: asBoolean(record.builtin),
    capabilities: asStringArray(record.capabilities) ?? [],
    declared: declaredCaps,
    granted: grantedCaps.map((row) => row.value),
    hostsDeclared: declaredHosts,
    hostsGranted: grantedHosts.map((row) => row.value),
    unknownCapabilities: unknownCaps,
    replacesDeclared: [],
    replacesGranted: [],
    unknownReplaces: [],
    replacesConflicts: {},
    consentRequired: asBoolean(record.consentRequired),
    descriptions,
    capabilityEntries,
    hostEntries,
    replaceEntries: [],
  };
}

/** 读一份 grants；形状完全不对就回空模型（面板显示「没有声明任何能力 / 域名」）。 */
export function normalizeGrants(raw: unknown): PluginGrants {
  const record = asRecord(raw);
  if (!record) return emptyGrants();
  return fromNested(record) ?? fromFlat(record);
}

/** 整份替换的入参：只能给声明里有的词 / 域名 / 替换设施（越界后端 400）。 */
export interface PluginGrantsInput {
  capabilities: string[];
  hosts: string[];
  replaces: string[];
}

/** 把开关状态收成 PUT 的入参（未授权的不传）。 */
export function toGrantsInput(grants: PluginGrants): PluginGrantsInput {
  return {
    capabilities: grants.capabilityEntries
      .filter((row) => row.granted && !row.unknown)
      .map((row) => row.value),
    hosts: grants.hostEntries.filter((row) => row.granted).map((row) => row.value),
    replaces: grants.replaceEntries
      .filter((row) => row.granted && !row.unknown)
      .map((row) => row.value),
  };
}

/**
 * 权限词的人话说明：优先用宿主下发的中英 descriptions，缺省回落 i18n 文案，再回落原始词。
 *
 * 权限词里带冒号（entries:read / feeds:read / filters:read / feeds:write / ui:custom /
 * entries:full），而 i18next 默认把 ":" 当命名空间分隔符 —— 不关掉 nsSeparator 时
 * `plugins.permission_entries:read` 会被切成 ns=plugins.permission_entries、key=read，
 * 界面上就只剩「read」。所以这里显式传 `{ nsSeparator: false }`。
 */
export function describePluginPermission(
  word: string,
  description: GrantDescription | undefined,
  lang: string,
  t: TFunction,
): string {
  if (description) {
    return lang.startsWith("en")
      ? description.en || description.zh
      : description.zh || description.en;
  }
  const key = `plugins.permission_${word}`;
  const translated = t(key, { nsSeparator: false });
  return translated === key ? word : translated;
}
