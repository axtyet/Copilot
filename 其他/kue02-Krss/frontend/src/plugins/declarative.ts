import {
  asFiniteNumber,
  asRecord,
  asString,
  asText,
  isSafeHref,
  type ChipTone,
  type ModalSize,
  type PluginText,
} from "./areas";
import { isValidIconReferenceSyntax } from "./plugin-icon-resolve";

/**
 * 声明式宿主 UI 协议（与 `sdk/plugin/declarative.go` 一一对应，纯 JSON）。
 *
 * 插件只交数据/声明，宿主用 HeroUI 原生控件画：
 *   - `formModal`  → FormSpec：动态表单模态框（select / multiSelect / switch / text…）
 *   - `linkResult` → LinkResultSpec：链接结果模态框（label + 只读 URL + 复制/打开）
 *   - `panel`      → PanelSpec：设置卡片内嵌面板（表单 + 链接列表 + 行内动作）
 *
 * 校验从严：字段类型白名单、唯一 key、选项互斥（options / sections 二选一）、URL 白名单、
 * JSON 参数深度/大小上限与整体数量上限；任何一项不合法整份拒绝（宿主不替插件猜）。
 * 文案一律当纯文本渲染（React 转义），不接收 HTML/JS。
 */

const MAX_FORM_FIELDS = 64;
const MAX_OPTIONS_PER_FIELD = 2000;
const MAX_RULES = 32;
const MAX_PANEL_SECTIONS = 16;
const MAX_PANEL_TABS = 8;
const MAX_LIST_ROWS = 500;
const MAX_INFO_GROUPS = 16;
const MAX_INFO_ITEMS = 24;
const MAX_INFO_ACTIONS = 4;
const MAX_INFO_VALUE_LENGTH = 4096;
const MAX_INFO_HINT_LENGTH = 512;
const MAX_BADGES = 8;
// eslint-disable-next-line no-control-regex -- 拒绝值里的控制字符（URL/密码/用户名不应含换行或 NUL）
const INFO_VALUE_CONTROL_RE = /[\u0000-\u001F\u007F-\u009F]/;
const MAX_ROW_BADGES = 8;
const MAX_ROW_META = 16;
const MAX_ROW_LINKS = 8;
const MAX_ROW_ACTIONS = 8;
const MAX_LINK_ITEMS = 20;
const MAX_JSON_DEPTH = 8;
const MAX_JSON_ARRAY = 200;
const MAX_JSON_STRING = 4096;
const ACTION_RE = /^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$/;
const FIELD_KEY_RE = /^[A-Za-z0-9][A-Za-z0-9._:-]{0,63}$/;
const SURFACE_RE = /^[a-z][a-z0-9.]{0,64}$/;
const ROW_KEY_RE = /^[A-Za-z0-9][A-Za-z0-9._:-]{0,127}$/;

export const FORM_FIELD_TYPES = [
  "select",
  "multiSelect",
  "switch",
  "text",
  "textarea",
  "number",
  "url",
] as const;

export type FormFieldType = (typeof FORM_FIELD_TYPES)[number];

export type FormValue = string | string[] | boolean;
export type FormValues = Record<string, FormValue>;

export interface DeclarativeOption {
  value: string;
  label: PluginText;
  hint?: PluginText;
  depth?: number;
  disabled?: boolean;
}

export interface DeclarativeOptionSection {
  id?: string;
  label: PluginText;
  options: DeclarativeOption[];
}

export interface FormFieldSpec {
  key: string;
  type: FormFieldType;
  label?: PluginText;
  help?: PluginText;
  placeholder?: PluginText;
  required?: boolean;
  defaultValue?: FormValue;
  options?: DeclarativeOption[];
  sections?: DeclarativeOptionSection[];
  searchable?: boolean;
  exclusiveGroup?: string;
  rows?: number;
  copyable?: boolean;
}

export interface FormRuleSpec {
  type: "anyOf" | "allOf";
  keys: string[];
  message?: PluginText;
}

export interface DeclarativeActionSpec {
  id?: string;
  action: string;
  label?: PluginText;
  icon?: string;
  style?: "primary" | "secondary" | "ghost" | "danger";
  surface?: string;
  params?: Record<string, unknown>;
  confirm?: PluginText;
  confirmLabel?: PluginText;
  cancelLabel?: PluginText;
  /** true = 渲染成不可点（不调插件动作）。 */
  disabled?: boolean;
}

export interface FormSpec {
  title?: PluginText;
  description?: PluginText;
  icon?: string;
  size?: ModalSize;
  fields: FormFieldSpec[];
  rules?: FormRuleSpec[];
  submit: DeclarativeActionSpec;
  cancelLabel?: PluginText;
}

export interface LinkItemSpec {
  label: PluginText;
  url: string;
  hint?: PluginText;
  copyLabel?: PluginText;
  open?: boolean;
}

export interface LinkResultSpec {
  title?: PluginText;
  description?: PluginText;
  icon?: string;
  size?: ModalSize;
  items: LinkItemSpec[];
  note?: PluginText;
  doneLabel?: PluginText;
}

export interface PanelBadgeSpec {
  label: PluginText;
  tone?: ChipTone;
}

export interface PanelRowSpec {
  key: string;
  title: PluginText;
  badges: PanelBadgeSpec[];
  meta: PluginText[];
  links: LinkItemSpec[];
  actions: DeclarativeActionSpec[];
}

export interface PanelFormSection extends FormSpec {
  type: "form";
}

export interface PanelListSection {
  type: "linkList";
  title?: PluginText;
  count?: PluginText;
  rows: PanelRowSpec[];
  emptyTitle?: PluginText;
  emptyDescription?: PluginText;
}

export interface InfoItemSpec {
  key?: string;
  label: PluginText;
  value: string;
  hint?: PluginText;
  mono?: boolean;
  copyable?: boolean;
}

export interface InfoGroupToggleSpec {
  key: string;
  label?: PluginText;
  checked: boolean;
  action: DeclarativeActionSpec;
}

export interface InfoGroupSpec {
  key?: string;
  title: PluginText;
  description?: PluginText;
  badges: PanelBadgeSpec[];
  items: InfoItemSpec[];
  fields?: FormFieldSpec[];
  submit?: DeclarativeActionSpec;
  toggle?: InfoGroupToggleSpec;
  actions: DeclarativeActionSpec[];
}

export interface PanelInfoSection {
  type: "info";
  title?: PluginText;
  description?: PluginText;
  groups: InfoGroupSpec[];
  actions: DeclarativeActionSpec[];
}

export interface PanelTabSpec {
  key: string;
  title: PluginText;
  sections: PanelSectionSpec[];
}

export interface PanelTabsSection {
  type: "tabs";
  title?: PluginText;
  description?: PluginText;
  tabs: PanelTabSpec[];
}

export type PanelSectionSpec = PanelFormSection | PanelListSection | PanelInfoSection | PanelTabsSection;

export interface PanelSpec {
  sections: PanelSectionSpec[];
  refresh?: DeclarativeActionSpec;
}

const BADGE_TONES: readonly ChipTone[] = ["neutral", "info", "success", "warning", "danger"];
const ACTION_STYLES = ["primary", "secondary", "ghost", "danger"] as const;

function isFormFieldType(value: string): value is FormFieldType {
  return (FORM_FIELD_TYPES as readonly string[]).includes(value);
}

/** 安全的链接目标：http(s) 或宿主相对路径，且不含控制字符/反斜杠/协议相对地址。 */
export function isSafeLinkUrl(value: unknown): value is string {
  if (typeof value !== "string") return false;
  if (value.length === 0 || value.length > 2048) return false;
  return isSafeHref(value);
}

/** 宿主「打开」按钮只放行绝对 http(s) URL（相对地址给复制用，不拿来开新页）。 */
export function isSafeHttpUrl(value: unknown): value is string {
  if (!isSafeLinkUrl(value)) return false;
  const raw = value.trim();
  if (!/^https?:\/\//i.test(raw)) return false;
  try {
    const parsed = new URL(raw);
    return parsed.protocol === "http:" || parsed.protocol === "https:";
  } catch {
    return false;
  }
}

function parseParams(raw: unknown): Record<string, unknown> | null | undefined {
  if (raw === undefined || raw === null) return undefined;
  const record = asRecord(raw);
  if (!record) return null;
  if (!isPlainJson(record, 0)) return null;
  return record;
}

function isPlainJson(value: unknown, depth: number): boolean {
  if (depth > MAX_JSON_DEPTH) return false;
  if (value === null || typeof value === "boolean") return true;
  if (typeof value === "number") return Number.isFinite(value);
  if (typeof value === "string") return value.length <= MAX_JSON_STRING;
  if (Array.isArray(value)) {
    return value.length <= MAX_JSON_ARRAY && value.every((item) => isPlainJson(item, depth + 1));
  }
  const record = asRecord(value);
  if (!record || Array.isArray(value)) return false;
  const entries = Object.entries(record);
  return (
    entries.length <= MAX_JSON_ARRAY &&
    entries.every(([key, item]) => key.length <= 128 && isPlainJson(item, depth + 1))
  );
}

function parseIcon(raw: unknown): string | undefined | null {
  if (raw === undefined || raw === null || raw === "") return undefined;
  const value = asString(raw);
  if (!isValidIconReferenceSyntax(value)) return null;
  return value;
}

function parseSize(raw: unknown): ModalSize | undefined | null {
  if (raw === undefined || raw === null || raw === "") return undefined;
  const value = asString(raw);
  if (value === "sm" || value === "md" || value === "lg") return value;
  return null;
}

function parseOptions(raw: unknown, state: { count: number; values: Set<string> }): DeclarativeOption[] | null {
  if (!Array.isArray(raw)) return null;
  const out: DeclarativeOption[] = [];
  for (const item of raw) {
    const record = asRecord(item);
    if (!record) return null;
    const value = asString(record.value);
    if (!value || value.length > 256) return null;
    if (state.values.has(value)) return null;
    state.count += 1;
    if (state.count > MAX_OPTIONS_PER_FIELD) return null;
    state.values.add(value);
    const label = asText(record.label) ?? value;
    const option: DeclarativeOption = { value, label };
    const hint = asText(record.hint);
    if (hint !== undefined) option.hint = hint;
    const depth = asFiniteNumber(record.depth);
    if (depth !== undefined) option.depth = Math.min(12, Math.max(0, Math.round(depth)));
    if (record.disabled === true) option.disabled = true;
    out.push(option);
  }
  return out;
}

function parseOptionSections(
  raw: unknown,
  state: { count: number; values: Set<string> },
): DeclarativeOptionSection[] | null {
  if (!Array.isArray(raw)) return null;
  const out: DeclarativeOptionSection[] = [];
  const ids = new Set<string>();
  for (const item of raw) {
    const record = asRecord(item);
    if (!record) return null;
    const label = asText(record.label);
    if (label === undefined) return null;
    const options = parseOptions(record.options, state);
    if (!options || options.length === 0) return null;
    const section: DeclarativeOptionSection = { label, options };
    const id = asString(record.id);
    if (id) {
      if (id.length > 64 || ids.has(id)) return null;
      ids.add(id);
      section.id = id;
    }
    out.push(section);
  }
  if (out.length === 0) return null;
  return out;
}

function optionValues(field: FormFieldSpec): Set<string> | null {
  if (field.sections) {
    return new Set(field.sections.flatMap((section) => section.options.map((option) => option.value)));
  }
  if (field.options) return new Set(field.options.map((option) => option.value));
  return null;
}

function parseField(raw: unknown): FormFieldSpec | null {
  const record = asRecord(raw);
  if (!record) return null;
  const key = asString(record.key);
  if (!key || !FIELD_KEY_RE.test(key)) return null;
  const typeValue = asString(record.type);
  if (!typeValue || !isFormFieldType(typeValue)) return null;
  const field: FormFieldSpec = { key, type: typeValue };
  const label = asText(record.label);
  if (label !== undefined) field.label = label;
  const help = asText(record.help);
  if (help !== undefined) field.help = help;
  const placeholder = asText(record.placeholder);
  if (placeholder !== undefined) field.placeholder = placeholder;
  if (record.required === true) field.required = true;
  const group = asString(record.exclusiveGroup);
  if (group) {
    if (group.length > 64) return null;
    field.exclusiveGroup = group;
  }
  if (record.searchable === true && typeValue === "multiSelect") field.searchable = true;
  if (record.copyable !== undefined) {
    if (typeof record.copyable !== "boolean") return null;
    if (record.copyable) {
      if (typeValue !== "text" && typeValue !== "textarea" && typeValue !== "url") return null;
      field.copyable = true;
    }
  }

  const hasOptions = record.options !== undefined && record.options !== null;
  const hasSections = record.sections !== undefined && record.sections !== null;
  if (hasOptions && hasSections) return null;
  if (typeValue === "select" || typeValue === "multiSelect") {
    if (!hasOptions && !hasSections) return null;
    const state = { count: 0, values: new Set<string>() };
    if (hasOptions) {
      const options = parseOptions(record.options, state);
      if (!options || options.length === 0) return null;
      field.options = options;
    } else {
      const sections = parseOptionSections(record.sections, state);
      if (!sections) return null;
      field.sections = sections;
    }
  } else if (hasOptions || hasSections) {
    return null;
  }

  if (typeValue === "textarea") {
    const rows = asFiniteNumber(record.rows);
    if (rows !== undefined) field.rows = Math.min(12, Math.max(2, Math.round(rows)));
  }

  const allowed = optionValues(field);
  if (typeValue === "switch") {
    if (record.default !== undefined && typeof record.default !== "boolean") return null;
    field.defaultValue = record.default === true;
    return field;
  }
  if (typeValue === "multiSelect") {
    if (record.default === undefined) {
      field.defaultValue = [];
      return field;
    }
    if (!Array.isArray(record.default)) return null;
    const picked: string[] = [];
    const seen = new Set<string>();
    for (const item of record.default) {
      if (typeof item !== "string" || !item || seen.has(item)) return null;
      if (allowed && !allowed.has(item)) return null;
      seen.add(item);
      picked.push(item);
    }
    field.defaultValue = picked;
    return field;
  }
  if (record.default === undefined) {
    field.defaultValue = "";
    return field;
  }
  if (typeof record.default !== "string") return null;
  if (allowed && record.default !== "" && !allowed.has(record.default)) return null;
  field.defaultValue = record.default;
  return field;
}

function parseRules(raw: unknown, fieldKeys: Set<string>): FormRuleSpec[] | undefined | null {
  if (raw === undefined || raw === null) return undefined;
  if (!Array.isArray(raw) || raw.length > MAX_RULES) return null;
  const out: FormRuleSpec[] = [];
  for (const item of raw) {
    const record = asRecord(item);
    if (!record) return null;
    const type = asString(record.type);
    if (type !== "anyOf" && type !== "allOf") return null;
    if (!Array.isArray(record.keys) || record.keys.length === 0) return null;
    const keys: string[] = [];
    const seen = new Set<string>();
    for (const rawKey of record.keys) {
      if (typeof rawKey !== "string" || !fieldKeys.has(rawKey) || seen.has(rawKey)) return null;
      seen.add(rawKey);
      keys.push(rawKey);
    }
    const rule: FormRuleSpec = { type, keys };
    const message = asText(record.message);
    if (message !== undefined) rule.message = message;
    out.push(rule);
  }
  return out.length > 0 ? out : undefined;
}

function parseAction(raw: unknown): DeclarativeActionSpec | null {
  const record = asRecord(raw);
  if (!record) return null;
  const action = asString(record.action);
  if (!action || !ACTION_RE.test(action)) return null;
  const spec: DeclarativeActionSpec = { action };
  const id = asString(record.id);
  if (id) {
    if (id.length > 128) return null;
    spec.id = id;
  }
  const label = asText(record.label);
  if (label !== undefined) spec.label = label;
  const icon = parseIcon(record.icon);
  if (icon === null) return null;
  if (icon) spec.icon = icon;
  const style = asString(record.style);
  if (style !== undefined) {
    if (!(ACTION_STYLES as readonly string[]).includes(style)) return null;
    spec.style = style as DeclarativeActionSpec["style"];
  }
  const surface = asString(record.surface);
  if (surface) {
    if (!SURFACE_RE.test(surface)) return null;
    spec.surface = surface;
  }
  const params = parseParams(record.params);
  if (params === null) return null;
  if (params !== undefined) spec.params = params;
  const confirm = asText(record.confirm);
  if (confirm !== undefined) spec.confirm = confirm;
  const confirmLabel = asText(record.confirmLabel);
  if (confirmLabel !== undefined) spec.confirmLabel = confirmLabel;
  const cancelLabel = asText(record.cancelLabel);
  if (cancelLabel !== undefined) spec.cancelLabel = cancelLabel;
  if (record.disabled === true) spec.disabled = true;
  return spec;
}

function parseFormObject(raw: unknown): FormSpec | null {
  const record = asRecord(raw);
  if (!record) return null;
  if (!Array.isArray(record.fields) || record.fields.length === 0 || record.fields.length > MAX_FORM_FIELDS) {
    return null;
  }
  const fields: FormFieldSpec[] = [];
  const keys = new Set<string>();
  for (const item of record.fields) {
    const field = parseField(item);
    if (!field || keys.has(field.key)) return null;
    keys.add(field.key);
    fields.push(field);
  }
  const submit = parseAction(record.submit);
  if (!submit) return null;
  const spec: FormSpec = { fields, submit };
  const title = asText(record.title);
  if (title !== undefined) spec.title = title;
  const description = asText(record.description);
  if (description !== undefined) spec.description = description;
  const icon = parseIcon(record.icon);
  if (icon === null) return null;
  if (icon) spec.icon = icon;
  const size = parseSize(record.size);
  if (size === null) return null;
  if (size) spec.size = size;
  const rules = parseRules(record.rules, keys);
  if (rules === null) return null;
  if (rules) spec.rules = rules;
  const cancelLabel = asText(record.cancelLabel);
  if (cancelLabel !== undefined) spec.cancelLabel = cancelLabel;
  return spec;
}

/** 解析动态表单模态框规格（title 必填，宿主没有替它编标题的理由）。 */
export function parseFormModalSpec(raw: unknown): FormSpec | null {
  const spec = parseFormObject(raw);
  if (!spec || spec.title === undefined) return null;
  if (typeof spec.title === "string" && spec.title.trim() === "") return null;
  return spec;
}

function parseLinkItem(raw: unknown): LinkItemSpec | null {
  const record = asRecord(raw);
  if (!record) return null;
  if (!isSafeLinkUrl(record.url)) return null;
  const label = asText(record.label);
  if (label === undefined) return null;
  const item: LinkItemSpec = { label, url: record.url.trim() };
  const hint = asText(record.hint);
  if (hint !== undefined) item.hint = hint;
  const copyLabel = asText(record.copyLabel);
  if (copyLabel !== undefined) item.copyLabel = copyLabel;
  if (record.open === true) item.open = true;
  return item;
}

/** 解析链接结果模态框规格：items 非空；任何一条 URL 不安全都整份拒绝。 */
export function parseLinkResultSpec(raw: unknown): LinkResultSpec | null {
  const record = asRecord(raw);
  if (!record) return null;
  if (!Array.isArray(record.items) || record.items.length === 0 || record.items.length > MAX_LINK_ITEMS) {
    return null;
  }
  const items: LinkItemSpec[] = [];
  for (const rawItem of record.items) {
    const item = parseLinkItem(rawItem);
    if (!item) return null;
    items.push(item);
  }
  const spec: LinkResultSpec = { items };
  const title = asText(record.title);
  if (title !== undefined) spec.title = title;
  const description = asText(record.description);
  if (description !== undefined) spec.description = description;
  const icon = parseIcon(record.icon);
  if (icon === null) return null;
  if (icon) spec.icon = icon;
  const size = parseSize(record.size);
  if (size === null) return null;
  if (size) spec.size = size;
  const note = asText(record.note);
  if (note !== undefined) spec.note = note;
  const doneLabel = asText(record.doneLabel);
  if (doneLabel !== undefined) spec.doneLabel = doneLabel;
  return spec;
}

function parseBadge(raw: unknown): PanelBadgeSpec | null {
  const record = asRecord(raw);
  if (!record) return null;
  const label = asText(record.label);
  if (label === undefined) return null;
  const badge: PanelBadgeSpec = { label };
  const tone = asString(record.tone);
  if (tone !== undefined) {
    if (!(BADGE_TONES as readonly string[]).includes(tone)) return null;
    badge.tone = tone as ChipTone;
  }
  return badge;
}

function parseMeta(raw: unknown): PluginText[] | null {
  if (raw === undefined || raw === null) return [];
  if (!Array.isArray(raw) || raw.length > MAX_ROW_META) return null;
  const out: PluginText[] = [];
  for (const item of raw) {
    const text = asText(item);
    if (text === undefined) return null;
    out.push(text);
  }
  return out;
}

function parseRow(raw: unknown, keys: Set<string>): PanelRowSpec | null {
  const record = asRecord(raw);
  if (!record) return null;
  const key = asString(record.key);
  if (!key || !ROW_KEY_RE.test(key) || keys.has(key)) return null;
  const title = asText(record.title);
  if (title === undefined) return null;
  keys.add(key);
  const row: PanelRowSpec = { key, title, badges: [], meta: [], links: [], actions: [] };

  if (record.badges !== undefined && record.badges !== null) {
    if (!Array.isArray(record.badges) || record.badges.length > MAX_ROW_BADGES) return null;
    for (const rawBadge of record.badges) {
      const badge = parseBadge(rawBadge);
      if (!badge) return null;
      row.badges.push(badge);
    }
  }
  const meta = parseMeta(record.meta);
  if (meta === null) return null;
  row.meta = meta;

  if (record.links !== undefined && record.links !== null) {
    if (!Array.isArray(record.links) || record.links.length > MAX_ROW_LINKS) return null;
    for (const rawLink of record.links) {
      const link = parseLinkItem(rawLink);
      if (!link) return null;
      row.links.push(link);
    }
  }
  if (record.actions !== undefined && record.actions !== null) {
    if (!Array.isArray(record.actions) || record.actions.length > MAX_ROW_ACTIONS) return null;
    const ids = new Set<string>();
    for (const rawAction of record.actions) {
      const action = parseAction(rawAction);
      if (!action) return null;
      const id = action.id ?? action.action;
      if (ids.has(id)) return null;
      ids.add(id);
      action.id = id;
      row.actions.push(action);
    }
  }
  return row;
}

function parseInfoItem(raw: unknown, keys: Set<string>): InfoItemSpec | null {
  const record = asRecord(raw);
  if (!record) return null;
  const label = asText(record.label);
  if (label === undefined) return null;
  if (typeof record.value !== "string") return null;
  const value = record.value;
  if (value.length > MAX_INFO_VALUE_LENGTH || INFO_VALUE_CONTROL_RE.test(value)) return null;
  const item: InfoItemSpec = { label, value };
  const key = asString(record.key);
  if (key !== undefined) {
    if (!key || !ROW_KEY_RE.test(key) || keys.has(key)) return null;
    keys.add(key);
    item.key = key;
  }
  const hint = asText(record.hint);
  if (hint !== undefined) {
    const hintLength = typeof hint === "string" ? hint.length : hint.$t.length;
    if (hintLength > MAX_INFO_HINT_LENGTH) return null;
    item.hint = hint;
  }
  if (record.mono !== undefined) {
    if (typeof record.mono !== "boolean") return null;
    if (record.mono) item.mono = true;
  }
  if (record.copyable !== undefined) {
    if (typeof record.copyable !== "boolean") return null;
    if (record.copyable) item.copyable = true;
  }
  return item;
}

function parseInfoGroup(raw: unknown, keys: Set<string>): InfoGroupSpec | null {
  const record = asRecord(raw);
  if (!record) return null;
  const title = asText(record.title);
  if (title === undefined) return null;
  const rawItems = record.items === undefined || record.items === null ? [] : record.items;
  if (!Array.isArray(rawItems) || rawItems.length > MAX_INFO_ITEMS) return null;
  const hasFields = record.fields !== undefined && record.fields !== null;
  if (hasFields && (!Array.isArray(record.fields) || record.fields.length === 0 || record.fields.length > MAX_FORM_FIELDS)) {
    return null;
  }
  const hasToggle = record.toggle !== undefined && record.toggle !== null;
  const hasActions = Array.isArray(record.actions) && record.actions.length > 0;
  const hasDescription = asText(record.description) !== undefined;
  if (rawItems.length === 0 && !hasFields && !hasToggle && !hasActions && !hasDescription) return null;
  if ((record.submit !== undefined && record.submit !== null) !== hasFields) return null;

  const group: InfoGroupSpec = { title, badges: [], items: [], actions: [] };
  const key = asString(record.key);
  if (key !== undefined) {
    if (!key || !ROW_KEY_RE.test(key) || keys.has(key)) return null;
    keys.add(key);
    group.key = key;
  }
  const description = asText(record.description);
  if (description !== undefined) group.description = description;
  if (record.badges !== undefined && record.badges !== null) {
    if (!Array.isArray(record.badges) || record.badges.length > MAX_BADGES) return null;
    for (const rawBadge of record.badges) {
      const badge = parseBadge(rawBadge);
      if (!badge) return null;
      group.badges.push(badge);
    }
  }
  if (record.toggle !== undefined && record.toggle !== null) {
    const rawToggle = asRecord(record.toggle);
    if (!rawToggle) return null;
    const toggleKey = asString(rawToggle.key);
    if (!toggleKey || !ROW_KEY_RE.test(toggleKey) || keys.has(toggleKey)) return null;
    if (typeof rawToggle.checked !== "boolean") return null;
    const action = parseAction(rawToggle.action);
    if (!action) return null;
    action.id = action.id ?? action.action;
    const toggle: InfoGroupToggleSpec = { key: toggleKey, checked: rawToggle.checked, action };
    const toggleLabel = asText(rawToggle.label);
    if (toggleLabel !== undefined) toggle.label = toggleLabel;
    keys.add(toggleKey);
    group.toggle = toggle;
  }
  if (record.actions !== undefined && record.actions !== null) {
    if (!Array.isArray(record.actions) || record.actions.length > MAX_INFO_ACTIONS) return null;
    const actionIds = new Set<string>();
    for (const rawAction of record.actions) {
      const action = parseAction(rawAction);
      if (!action) return null;
      const id = action.id ?? action.action;
      if (actionIds.has(id)) return null;
      actionIds.add(id);
      action.id = id;
      group.actions.push(action);
    }
  }
  for (const rawItem of rawItems) {
    const item = parseInfoItem(rawItem, keys);
    if (!item) return null;
    group.items.push(item);
  }
  if (hasFields) {
    const fields: FormFieldSpec[] = [];
    for (const rawField of record.fields as unknown[]) {
      const field = parseField(rawField);
      if (!field || keys.has(field.key)) return null;
      keys.add(field.key);
      fields.push(field);
    }
    const submit = parseAction(record.submit);
    if (!submit) return null;
    group.fields = fields;
    group.submit = submit;
  }
  return group;
}

function parseInfoSection(raw: Record<string, unknown>): PanelInfoSection | null {
  if (!Array.isArray(raw.groups) || raw.groups.length === 0 || raw.groups.length > MAX_INFO_GROUPS) {
    return null;
  }
  const keys = new Set<string>();
  const groups: InfoGroupSpec[] = [];
  for (const rawGroup of raw.groups) {
    const group = parseInfoGroup(rawGroup, keys);
    if (!group) return null;
    groups.push(group);
  }
  const section: PanelInfoSection = { type: "info", groups, actions: [] };
  const title = asText(raw.title);
  if (title !== undefined) section.title = title;
  const description = asText(raw.description);
  if (description !== undefined) section.description = description;
  if (raw.actions !== undefined && raw.actions !== null) {
    if (!Array.isArray(raw.actions) || raw.actions.length > MAX_INFO_ACTIONS) return null;
    const actionIds = new Set<string>();
    for (const rawAction of raw.actions) {
      const action = parseAction(rawAction);
      if (!action) return null;
      const id = action.id ?? action.action;
      if (actionIds.has(id)) return null;
      actionIds.add(id);
      action.id = id;
      section.actions.push(action);
    }
  }
  return section;
}

function parsePanelSection(raw: unknown, allowTabs: boolean): PanelSectionSpec | null {
  const section = asRecord(raw);
  if (!section) return null;
  const type = asString(section.type);
  if (type === "form") {
    const form = parseFormObject(section);
    if (!form) return null;
    return { ...form, type: "form" };
  }
  if (type === "info") return parseInfoSection(section);
  if (type === "tabs") {
    if (!allowTabs) return null;
    return parseTabsSection(section);
  }
  if (type !== "linkList") return null;
  const rows: PanelRowSpec[] = [];
  if (section.rows !== undefined && section.rows !== null) {
    if (!Array.isArray(section.rows) || section.rows.length > MAX_LIST_ROWS) return null;
    const keys = new Set<string>();
    for (const rawRow of section.rows) {
      const row = parseRow(rawRow, keys);
      if (!row) return null;
      keys.add(row.key);
      rows.push(row);
    }
  }
  const list: PanelListSection = { type: "linkList", rows };
  const title = asText(section.title);
  if (title !== undefined) list.title = title;
  const count = asText(section.count);
  if (count !== undefined) list.count = count;
  const emptyTitle = asText(section.emptyTitle);
  if (emptyTitle !== undefined) list.emptyTitle = emptyTitle;
  const emptyDescription = asText(section.emptyDescription);
  if (emptyDescription !== undefined) list.emptyDescription = emptyDescription;
  return list;
}

function parseTabsSection(raw: Record<string, unknown>): PanelTabsSection | null {
  if (!Array.isArray(raw.tabs) || raw.tabs.length === 0 || raw.tabs.length > MAX_PANEL_TABS) return null;
  const keys = new Set<string>();
  const tabs: PanelTabSpec[] = [];
  for (const rawTab of raw.tabs) {
    const tabRecord = asRecord(rawTab);
    if (!tabRecord) return null;
    const key = asString(tabRecord.key);
    const title = asText(tabRecord.title);
    if (!key || !ROW_KEY_RE.test(key) || keys.has(key) || title === undefined) return null;
    if (
      !Array.isArray(tabRecord.sections) ||
      tabRecord.sections.length === 0 ||
      tabRecord.sections.length > MAX_PANEL_SECTIONS
    ) {
      return null;
    }
    const sections: PanelSectionSpec[] = [];
    for (const rawSection of tabRecord.sections) {
      const section = parsePanelSection(rawSection, false);
      if (!section) return null;
      sections.push(section);
    }
    keys.add(key);
    tabs.push({ key, title, sections });
  }
  const section: PanelTabsSection = { type: "tabs", tabs };
  const title = asText(raw.title);
  if (title !== undefined) section.title = title;
  const description = asText(raw.description);
  if (description !== undefined) section.description = description;
  return section;
}

/** 解析设置卡片内嵌面板规格（form / linkList / info / tabs 至少一段；所有数量与 URL 从严校验）。 */
export function parsePanelSpec(raw: unknown): PanelSpec | null {
  const record = asRecord(raw);
  if (!record) return null;
  if (!Array.isArray(record.sections) || record.sections.length === 0 || record.sections.length > MAX_PANEL_SECTIONS) {
    return null;
  }
  const sections: PanelSectionSpec[] = [];
  for (const rawSection of record.sections) {
    const section = parsePanelSection(rawSection, true);
    if (!section) return null;
    sections.push(section);
  }
  const spec: PanelSpec = { sections };
  if (record.refresh !== undefined && record.refresh !== null) {
    const refresh = parseAction(record.refresh);
    if (!refresh) return null;
    spec.refresh = refresh;
  }
  return spec;
}

/* ------------------------------------------------------------------ 表单状态 */

/** 表单字段初始值（switch → bool，multiSelect → string[]，其余 → string）。 */
export function initialFormValues(fields: readonly FormFieldSpec[]): FormValues {
  const values: FormValues = {};
  for (const field of fields) {
    if (field.type === "switch") values[field.key] = field.defaultValue === true;
    else if (field.type === "multiSelect") values[field.key] = Array.isArray(field.defaultValue) ? [...field.defaultValue] : [];
    else values[field.key] = typeof field.defaultValue === "string" ? field.defaultValue : "";
  }
  return values;
}

export function isFormValueEmpty(field: FormFieldSpec, value: FormValue | undefined): boolean {
  if (field.type === "switch") return value !== true;
  if (field.type === "multiSelect") return !Array.isArray(value) || value.length === 0;
  return typeof value !== "string" || value.trim() === "";
}

/** 同一 exclusiveGroup 内的字段互斥：一个字段拿到非空值，清空同组其它字段。 */
export function clearExclusiveSiblings(
  fields: readonly FormFieldSpec[],
  values: FormValues,
  changedKey: string,
  nextValue: FormValue,
): FormValues {
  const changed = fields.find((field) => field.key === changedKey);
  if (!changed?.exclusiveGroup) return { ...values, [changedKey]: nextValue };
  if (isFormValueEmpty(changed, nextValue)) return { ...values, [changedKey]: nextValue };
  const next: FormValues = { ...values, [changedKey]: nextValue };
  for (const field of fields) {
    if (field.key === changedKey || field.exclusiveGroup !== changed.exclusiveGroup) continue;
    if (field.type === "switch") next[field.key] = false;
    else if (field.type === "multiSelect") next[field.key] = [];
    else next[field.key] = "";
  }
  return next;
}

export interface FormValidationResult {
  ok: boolean;
  invalid: string[];
  fieldErrors: Record<string, string>;
  message?: string;
}

export function validateFormValues(
  spec: FormSpec,
  values: FormValues,
  requiredMessage: string,
  resolve: (value: PluginText) => string,
): FormValidationResult {
  const fieldErrors: Record<string, string> = {};
  const invalid = new Set<string>();
  for (const field of spec.fields) {
    if (!field.required) continue;
    if (isFormValueEmpty(field, values[field.key])) {
      fieldErrors[field.key] = requiredMessage;
      invalid.add(field.key);
    }
  }
  let message: string | undefined;
  for (const rule of spec.rules ?? []) {
    const filled = rule.keys.filter((key) => {
      const field = spec.fields.find((item) => item.key === key);
      return field ? !isFormValueEmpty(field, values[key]) : false;
    });
    const pass = rule.type === "anyOf" ? filled.length > 0 : filled.length === rule.keys.length;
    if (pass) continue;
    const text = rule.message !== undefined ? resolve(rule.message) : requiredMessage;
    message = message ?? text;
    for (const key of rule.keys) {
      invalid.add(key);
      if (!fieldErrors[key]) fieldErrors[key] = text;
    }
  }
  const list = Array.from(invalid);
  return {
    ok: list.length === 0 && message === undefined,
    invalid: list,
    fieldErrors,
    ...(message ? { message } : {}),
  };
}

/** 提交参数：隐藏 params 打底，字段值按类型还原成 JSON（switch→bool、multiSelect→string[]）。 */
export function buildFormParams(spec: FormSpec, values: FormValues): Record<string, unknown> {
  const params: Record<string, unknown> = { ...(spec.submit.params ?? {}) };
  for (const field of spec.fields) {
    const value = values[field.key];
    if (field.type === "switch") params[field.key] = value === true;
    else if (field.type === "multiSelect") params[field.key] = Array.isArray(value) ? [...value] : [];
    else params[field.key] = typeof value === "string" ? value : "";
  }
  return params;
}
