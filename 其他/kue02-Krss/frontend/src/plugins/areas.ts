/**
 * K0 · F1 统一贡献协议的前端类型与纯函数（宿主渲染侧）。
 *
 * 形状的唯一来源是 SDK：`sdk/plugin/area.go`（AreaContribution / DataSource / ModalSpec /
 * DataPayload / Text）、`sdk/plugin/components.go`（ComponentNode + 组件白名单）、
 * `sdk/plugin/contribution.go`（InvokeRequest / InvokeResult / ResultKinds）。
 * 这里只做「读进来 → 校验 → 归一」，不发明任何字段：插件传什么形状就按什么渲染，
 * 形状不对的整条贡献/整棵组件树直接不渲染（宿主零残留），绝不猜。
 *
 * 全部是纯函数，测试不需要 DOM。
 */
import type { PluginField } from "./types";

/** 契约里的 `Text`：字面量字符串，或 `{"$t":"key"}`（由宿主用插件字典解析）。 */
export type PluginText = string | { $t: string };

/** 宿主渲染的插入区域（area.go 的 `unifiedAreas`）。`views` / `settings.section` 走旧轨，不在这里。 */
export type AreaName =
  | "settings.appearance"
  | "settings.ai"
  | "settings.general"
  | "entry.contextmenu"
  | "entry.detail.footer"
  | "entry.list.actions"
  | "sidebar"
  | "feed.edit";

export const UNIFIED_AREAS: readonly AreaName[] = [
  "settings.appearance",
  "settings.ai",
  "settings.general",
  "entry.contextmenu",
  "entry.detail.footer",
  "entry.list.actions",
  "sidebar",
  "feed.edit",
];

export function isUnifiedArea(value: string): value is AreaName {
  return (UNIFIED_AREAS as readonly string[]).includes(value);
}

/** 宿主只认两种界面语言（插件字典也只有这两份）。 */
export type PluginLang = "zh" | "en";

/** 把 i18next 的 `language`（可能是 `zh-CN` / `en-US`）归一成契约里的 `zh` / `en`。 */
export function pluginLang(language: string | undefined | null): PluginLang {
  const value = (language ?? "").toLowerCase();
  return value.startsWith("zh") ? "zh" : "en";
}

export type ModalSize = "sm" | "md" | "lg";
/** 模态框容器：默认 `heroui`（K0 行为）；`radix` = 宿主设置页那套 Dialog（无 X、几何不同）。 */
export type ModalContainer = "heroui" | "radix";
export type ChipTone = "neutral" | "info" | "success" | "warning" | "danger";
export type AlertTone = "info" | "success" | "warning" | "danger";
export type RowActionStyle = "default" | "primary" | "danger" | "secondary";
/** 骨架形状：`row-card` = 「头像块 + 两行字 + 右侧按钮」的卡片骨架。 */
export type StateShape = "row-card";
/** 状态块形态：`dashed` = 虚线框；`inline` = 只有图标 + 文案。 */
export type StateVariant = "dashed" | "inline";
/** 贡献声明它需要哪种选中态（area.go 的 selectionOrNone）。 */
export type SelectionKind = "none" | "single" | "multi";

/** 声明式组件树节点（components.go 的 `ComponentNode`）。 */
export interface ComponentNode {
  type: string;
  props?: Record<string, unknown>;
  children?: ComponentNode[];
}

/** 模态框规格（area.go 的 `ModalSpec`）。 */
export interface ModalSpec {
  title: PluginText;
  description?: PluginText;
  icon?: string;
  size?: ModalSize;
  container?: ModalContainer;
  body: ComponentNode[];
  footer?: ComponentNode[];
}

/** 页面模态框规格（动作返回 `kind: "pageModal"` 的 payload）。 */
export interface PageModalSpec {
  title: string;
  /** 插件 ui 目录下的相对页面路径（禁止绝对路径 / 穿越 / 协议） */
  page: string;
  size?: ModalSize;
  /** 通用上下文对象，宿主原样经 host:init.context 注入页面 */
  context?: Record<string, unknown>;
}

/** 数据源行怎么画（area.go 的 `ItemSpec`，目前只有 `list-item`）。 */
export interface ItemSpec {
  component: string;
  props?: Record<string, unknown>;
}

/** 行内动作的一个状态（进行中 / 已完成）的呈现。 */
export interface RowActionState {
  label: PluginText;
  icon?: string;
  disabled?: boolean;
}

/** 行内动作（area.go 的 `RowAction`）。 */
export interface RowAction {
  id: string;
  label: PluginText;
  icon?: string;
  style?: RowActionStyle;
  confirm?: PluginText;
  requirePermissions?: string[];
  states?: {
    pending?: RowActionState;
    done?: RowActionState;
  };
}

/** 三态的文案（area.go 的 `StateSpec`）。 */
export interface StateSpec {
  title?: PluginText;
  description?: PluginText;
  icon?: string;
  rows?: number;
  shape?: StateShape;
  variant?: StateVariant;
}

export interface DataStates {
  idle?: StateSpec;
  loading?: StateSpec;
  empty?: StateSpec;
  error?: StateSpec;
}

/** 显式搜索（按钮常显 + 可选回车提交）。 */
export interface DataSourceSearch {
  button?: PluginText;
  submitOnEnter?: boolean;
}

/** 数据源面板页脚：一句备注 + 关闭按钮文案。 */
export interface DataSourceFooter {
  note?: PluginText;
  close?: PluginText;
}

/** 行态推导：这一行的哪个属性交给哪个宿主效果判「是否已完成」。 */
export interface RowStateSpec {
  effect: string;
  keyProp: string;
}

/** 筛选控件形态白名单（与 SDK `filterTypes` 同源）。 */
export const QUERY_FILTER_TYPES = ["select", "radio"] as const;
/** 排序方向白名单（与 SDK `sortDirections` 同源）。 */
export const SORT_DIRECTIONS = ["asc", "desc"] as const;

/** 筛选候选值（area.go 的 `FilterOption`）。 */
export interface FilterOptionSpec {
  value: string;
  label?: PluginText;
}

/** 声明式筛选字段（area.go 的 `QueryFilter`）。 */
export interface QueryFilterSpec {
  key: string;
  label?: PluginText;
  type?: "select" | "radio";
  options?: FilterOptionSpec[];
  default?: string;
  help?: PluginText;
}

/** 声明式排序选项（area.go 的 `SortOption`）。 */
export interface SortOptionSpec {
  key: string;
  label?: PluginText;
  direction?: "asc" | "desc";
  default?: boolean;
}

/** 行点击查看详情的动作声明（area.go 的 `QueryDetail`）。 */
export interface QueryDetailSpec {
  action: string;
  label?: PluginText;
}

/** 异步数据源（area.go 的 `DataSource`）。 */
export interface DataSource {
  action: string;
  params?: Record<string, unknown>;
  /** 打开即查（缺省 true）。 */
  auto?: boolean;
  /** >0：输入即查（防抖）；0 / 缺省：回车或点搜索按钮才查。 */
  debounceMs?: number;
  placeholder?: PluginText;
  /** 声明式筛选字段；当前选中值随动作参数 `filters` 带回。 */
  filters?: QueryFilterSpec[];
  /** 声明式排序选项；当前选中项随动作参数 `sort` 带回。 */
  sortOptions?: SortOptionSpec[];
  /** 每页条数（0 / 缺省 = 插件自己定页大小）。 */
  pageSize?: number;
  item: ItemSpec;
  actions?: RowAction[];
  /** 行点击查看详情的动作（可选）；不点行不触发，避免列表 N+1。 */
  detail?: QueryDetailSpec;
  states?: DataStates;
  /** 显式搜索按钮（缺省 = K0 的输入框 + 小按钮）。 */
  search?: DataSourceSearch;
  /** 页脚（备注 + 关闭）；缺省不画页脚。 */
  footer?: DataSourceFooter;
  /** 查询失败时保留上一轮结果，只在上方出一条红条。 */
  keepResultsOnError?: boolean;
  /** 行态推导（行内动作的「已完成」态读宿主自己的状态）。 */
  rowState?: RowStateSpec;
  /** 模态框容器（`contribution.modal.container` 优先）。 */
  container?: ModalContainer;
}

/** 一条统一形状的贡献（area.go 的 `AreaContribution`）。 */
export interface AreaContribution {
  /** 宿主改写过的 `<pluginId>:<localId>`。 */
  id: string;
  plugin: string;
  area: AreaName;
  title: PluginText;
  description?: PluginText;
  icon?: string;
  order?: number;
  /** 缺省 true；false = 宿主不渲染。 */
  visible?: boolean;
  source?: string;
  /** 入口三选一：动作 / 模态框 / 数据源。 */
  action?: string;
  modal?: ModalSpec;
  query?: DataSource;
  /** 入口变体：`entry` = 虚线整行入口（图标块 + 两行文案 + 右箭头）。 */
  variant?: "entry";
  fields?: PluginField[];
  confirm?: PluginText;
  selection?: SelectionKind;
  refresh?: string[];
  requirePermissions?: string[];
  permissions?: string[];
}

/** 插件回答的数据（area.go 的 `DataPayload`）：只有结构，没有 HTML。 */
export interface DataItem {
  key: string;
  props?: Record<string, unknown>;
}

export interface DataPayload {
  items: DataItem[];
  total: number;
  /** 下一页游标；空 = 没有下一页（宿主原样回传给动作）。 */
  nextCursor?: string;
  /** 是否还有下一页。 */
  hasMore?: boolean;
}

/** `GET /api/plugins/areas` 的 `i18n`：pluginId → lang → key → 文案。 */
export type PluginDictionaries = Record<string, Record<string, Record<string, string>>>;

export interface TextContext {
  dictionaries: PluginDictionaries;
  plugin: string;
  lang: PluginLang;
}

// —— 基础守卫（全程 unknown 进、窄类型出，不许 any） ——

export function asRecord(value: unknown): Record<string, unknown> | null {
  if (typeof value !== "object" || value === null || Array.isArray(value)) return null;
  return value as Record<string, unknown>;
}

export function asString(value: unknown): string | undefined {
  return typeof value === "string" && value !== "" ? value : undefined;
}

export function asFiniteNumber(value: unknown): number | undefined {
  return typeof value === "number" && Number.isFinite(value) ? value : undefined;
}

export function asStringArray(value: unknown): string[] | undefined {
  if (!Array.isArray(value)) return undefined;
  const out = value.filter((item): item is string => typeof item === "string");
  return out.length > 0 ? out : undefined;
}

/** 是不是 `{"$t":"key"}`。 */
export function isTextRef(value: unknown): value is { $t: string } {
  const record = asRecord(value);
  return record !== null && typeof record.$t === "string" && record.$t !== "";
}

/** 读一个 `Text` 字段：字面量或 `{"$t":"key"}`；都不是就当没有。 */
export function asText(value: unknown): PluginText | undefined {
  if (typeof value === "string") return value === "" ? undefined : value;
  if (isTextRef(value)) return value;
  return undefined;
}

// —— 文案解析 ——

/**
 * 解析一个 `Text`：字面量原样；`{"$t":"key"}` 查该插件当前语言的字典，
 * **缺键回落成 key 本身**（不报错、不空白）。数字/布尔转成字符串，其余当空。
 */
export function resolveText(value: unknown, ctx: TextContext): string {
  if (typeof value === "string") return value;
  if (isTextRef(value)) {
    const dict = ctx.dictionaries[ctx.plugin]?.[ctx.lang];
    const hit = dict?.[value.$t];
    return typeof hit === "string" && hit !== "" ? hit : value.$t;
  }
  if (typeof value === "number" || typeof value === "boolean") return String(value);
  return "";
}

/**
 * 任意层级解析：对象/数组里任何 `{"$t":"key"}` 都被换成当前语言的文案。
 * 契约要求数据源行 `props`、模态框组件树 `props`、`states.*` 里的文案属性都要解析，
 * 这里统一做，渲染侧拿到的就是纯数据。
 */
export function resolveDeep(value: unknown, ctx: TextContext): unknown {
  if (isTextRef(value)) return resolveText(value, ctx);
  if (Array.isArray(value)) return value.map((item) => resolveDeep(item, ctx));
  const record = asRecord(value);
  if (record) {
    const out: Record<string, unknown> = {};
    for (const [key, item] of Object.entries(record)) {
      out[key] = resolveDeep(item, ctx);
    }
    return out;
  }
  return value;
}

// —— 图片来源白名单 ——

const HOST_IMAGE_PREFIX = "/api/plugins/";
const DATA_IMAGE_RE = /^data:image\/(png|jpeg|jpg|gif|webp);base64,[A-Za-z0-9+/=\s]+$/;

/**
 * 契约只许两种图片来源：宿主相对路径 `/api/plugins/…`、或内嵌的 data:image。
 * **不许直连外网** —— 不合法就返回 false，渲染侧「不画头像、不报错」。
 */
export function isSafeImageSrc(value: unknown): value is string {
  if (typeof value !== "string" || value === "") return false;
  if (value.startsWith(HOST_IMAGE_PREFIX)) {
    // 相对路径必须是单斜杠开头（`//evil.com` 会变成协议相对地址）
    return !value.startsWith("//") && !value.includes("\\");
  }
  return DATA_IMAGE_RE.test(value);
}

// 链接目标白名单：`http:` / `https:` / 宿主相对路径。
const SAFE_HREF_SCHEME_RE = /^([a-zA-Z][a-zA-Z0-9+.-]*):/;

/** C0 控制字符（含 \t \n \r）、空格、DEL —— 浏览器解析 URL 前会剥掉它们，混淆写法一律拒绝。 */
function hasUnsafeHrefChar(raw: string): boolean {
  for (let i = 0; i < raw.length; i += 1) {
    const code = raw.charCodeAt(i);
    if (code <= 0x20 || code === 0x7f) return true;
  }
  return false;
}

/**
 * 契约只许三种链接目标：`http:`、`https:`、宿主相对路径（单斜杠开头）。
 * **不许脚本协议**（`javascript:` / `vbscript:` / `data:`）—— 不合法就返回 false，
 * 渲染侧「不画链接、不报错」。
 *
 * 判定顺序按浏览器的解析行为来：浏览器会先剥掉首尾空白与 URL 里的控制字符
 * （`java\tscript:alert(1)` 实际等于 `javascript:alert(1)`），所以含控制字符 / 空白的值
 * 一律拒绝；含反斜杠、协议相对 `//` 一律拒绝；带 scheme 的只认 http(s)（大小写不敏感）。
 */
export function isSafeHref(value: unknown): value is string {
  if (typeof value !== "string") return false;
  const raw = value.trim();
  if (raw === "" || hasUnsafeHrefChar(raw)) return false;
  if (raw.includes("\\") || raw.startsWith("//")) return false;
  const scheme = SAFE_HREF_SCHEME_RE.exec(raw);
  if (scheme) {
    const name = scheme[1]?.toLowerCase();
    return name === "http" || name === "https";
  }
  // 没 scheme 就只认宿主相对路径，别的相对写法（`foo/bar`）一律不当链接。
  return raw.startsWith("/");
}

// —— 组件树 / 模态框 / 数据 ——

function parseNodes(raw: unknown, depth = 0): ComponentNode[] {
  if (!Array.isArray(raw) || depth > 8) return [];
  const out: ComponentNode[] = [];
  for (const item of raw) {
    const record = asRecord(item);
    if (!record) continue;
    const type = asString(record.type);
    if (!type) continue;
    const node: ComponentNode = { type };
    const props = asRecord(record.props);
    if (props) node.props = props;
    const children = parseNodes(record.children, depth + 1);
    if (children.length > 0) node.children = children;
    out.push(node);
  }
  return out;
}

function parseContainer(raw: unknown): ModalContainer | undefined {
  const value = asString(raw);
  return value === "heroui" || value === "radix" ? value : undefined;
}

/**
 * 读一个 `ModalSpec`；body 为空就整份不要（契约要求 body 不能空）。
 *
 * `allowEmptyBody` 只给「`modal` 当 `query` 的外壳」用：那时 body 本来就是空的
 * （外壳只管标题 / 描述 / 图标 / 尺寸 / 容器）。
 */
export function parseModalSpec(
  raw: unknown,
  options?: { allowEmptyBody?: boolean },
): ModalSpec | null {
  const record = asRecord(raw);
  if (!record) return null;
  const body = parseNodes(record.body);
  if (body.length === 0 && options?.allowEmptyBody !== true) return null;
  const spec: ModalSpec = { title: asText(record.title) ?? "", body };
  const description = asText(record.description);
  if (description) spec.description = description;
  const icon = asString(record.icon);
  if (icon) spec.icon = icon;
  const size = asString(record.size);
  if (size === "sm" || size === "md" || size === "lg") spec.size = size;
  const container = parseContainer(record.container);
  if (container) spec.container = container;
  const footer = parseNodes(record.footer);
  if (footer.length > 0) spec.footer = footer;
  return spec;
}

/**
 * 页面相对路径校验（与后端 `safePanelPage` 同口径，宁可更严）：
 * 必须相对路径、不许协议/反斜杠/编码穿越、不许 `..` / `.` 段与查询锚点。
 */
export function isSafePluginPage(page: string): boolean {
  const p = page.trim();
  if (!p) return false;
  if (p.startsWith("/") || p.startsWith("\\") || p.startsWith("~")) return false;
  if (p.includes("\\") || p.includes("://") || p.includes("?") || p.includes("#")) return false;
  const lower = p.toLowerCase();
  if (lower.includes("%2e") || lower.includes("%2f") || lower.includes("%5c")) return false;
  return p.split("/").every((segment) => segment !== "" && segment !== "." && segment !== "..");
}

/** 读一个 `PageModalSpec`：`{title, page, size?, context?}`；形状不对回 null。 */
export function parsePageModalSpec(raw: unknown): PageModalSpec | null {
  const record = asRecord(raw);
  if (!record) return null;
  const page = asString(record.page);
  if (!page || !isSafePluginPage(page)) return null;
  const spec: PageModalSpec = { title: asString(record.title) ?? "", page: page.trim() };
  const size = asString(record.size);
  if (size === "sm" || size === "md" || size === "lg") spec.size = size;
  const context = asRecord(record.context);
  if (context) spec.context = context;
  return spec;
}

/** 读一个 `DataPayload`：`{items:[{key, props}], total, nextCursor?, hasMore?}`；形状不对回 null（渲染侧走错误态）。 */
export function parseDataPayload(raw: unknown): DataPayload | null {
  const record = asRecord(raw);
  if (!record || !Array.isArray(record.items)) return null;
  const items: DataItem[] = [];
  for (const item of record.items) {
    const row = asRecord(item);
    if (!row) continue;
    const key = asString(row.key);
    if (!key) continue;
    const props = asRecord(row.props);
    items.push(props ? { key, props } : { key });
  }
  const total = asFiniteNumber(record.total);
  const payload: DataPayload = { items, total: total ?? items.length };
  const nextCursor = asString(record.nextCursor);
  if (nextCursor) payload.nextCursor = nextCursor;
  if (record.hasMore === true) payload.hasMore = true;
  return payload;
}

function parseFilterOption(raw: unknown): FilterOptionSpec | null {
  const record = asRecord(raw);
  if (!record) return null;
  const value = asString(record.value);
  if (!value) return null;
  const option: FilterOptionSpec = { value };
  const label = asText(record.label);
  if (label) option.label = label;
  return option;
}

function parseQueryFilters(raw: unknown): QueryFilterSpec[] | undefined {
  if (!Array.isArray(raw)) return undefined;
  const out: QueryFilterSpec[] = [];
  const seen = new Set<string>();
  for (const item of raw) {
    const record = asRecord(item);
    if (!record) continue;
    const key = asString(record.key);
    if (!key || seen.has(key)) continue;
    seen.add(key);
    const filter: QueryFilterSpec = { key };
    const label = asText(record.label);
    if (label) filter.label = label;
    const type = asString(record.type);
    if ((QUERY_FILTER_TYPES as readonly string[]).includes(type ?? "")) {
      filter.type = type as QueryFilterSpec["type"];
    }
    const options = Array.isArray(record.options)
      ? record.options.map(parseFilterOption).filter((option): option is FilterOptionSpec => option !== null)
      : [];
    if (options.length > 0) filter.options = options;
    const fallback = options[0]?.value;
    const def = asString(record.default);
    if (def) filter.default = def;
    else if (fallback) filter.default = fallback;
    const help = asText(record.help);
    if (help) filter.help = help;
    out.push(filter);
  }
  return out.length > 0 ? out : undefined;
}

function parseSortOptions(raw: unknown): SortOptionSpec[] | undefined {
  if (!Array.isArray(raw)) return undefined;
  const out: SortOptionSpec[] = [];
  const seen = new Set<string>();
  let seenDefault = false;
  for (const item of raw) {
    const record = asRecord(item);
    if (!record) continue;
    const key = asString(record.key);
    if (!key || seen.has(key)) continue;
    seen.add(key);
    const option: SortOptionSpec = { key };
    const label = asText(record.label);
    if (label) option.label = label;
    const direction = asString(record.direction);
    if ((SORT_DIRECTIONS as readonly string[]).includes(direction ?? "")) {
      option.direction = direction as SortOptionSpec["direction"];
    }
    if (record.default === true) {
      if (!seenDefault) {
        option.default = true;
        seenDefault = true;
      }
    }
    out.push(option);
  }
  return out.length > 0 ? out : undefined;
}

function parseQueryDetail(raw: unknown): QueryDetailSpec | null {
  const record = asRecord(raw);
  if (!record) return null;
  const action = asString(record.action);
  if (!action) return null;
  const detail: QueryDetailSpec = { action };
  const label = asText(record.label);
  if (label) detail.label = label;
  return detail;
}

function parseStateSpec(raw: unknown): StateSpec | undefined {
  const record = asRecord(raw);
  if (!record) return undefined;
  const spec: StateSpec = {};
  const title = asText(record.title);
  if (title) spec.title = title;
  const description = asText(record.description);
  if (description) spec.description = description;
  const icon = asString(record.icon);
  if (icon) spec.icon = icon;
  const rows = asFiniteNumber(record.rows);
  if (rows !== undefined) spec.rows = Math.min(10, Math.max(1, Math.round(rows)));
  if (asString(record.shape) === "row-card") spec.shape = "row-card";
  const variant = asString(record.variant);
  if (variant === "dashed" || variant === "inline") spec.variant = variant;
  return spec;
}

function parseRowActionState(raw: unknown): RowActionState | undefined {
  const record = asRecord(raw);
  if (!record) return undefined;
  const label = asText(record.label);
  if (!label) return undefined;
  const state: RowActionState = { label };
  const icon = asString(record.icon);
  if (icon) state.icon = icon;
  if (typeof record.disabled === "boolean") state.disabled = record.disabled;
  return state;
}

function parseRowAction(raw: unknown): RowAction | null {
  const record = asRecord(raw);
  if (!record) return null;
  const id = asString(record.id);
  const label = asText(record.label);
  if (!id || !label) return null;
  const action: RowAction = { id, label };
  const icon = asString(record.icon);
  if (icon) action.icon = icon;
  const style = asString(record.style);
  if (
    style === "default" ||
    style === "primary" ||
    style === "danger" ||
    style === "secondary"
  ) {
    action.style = style;
  }
  const confirm = asText(record.confirm);
  if (confirm) action.confirm = confirm;
  const requirePermissions = asStringArray(record.requirePermissions);
  if (requirePermissions) action.requirePermissions = requirePermissions;
  const states = asRecord(record.states);
  if (states) {
    const pending = parseRowActionState(states.pending);
    const done = parseRowActionState(states.done);
    if (pending || done) action.states = { ...(pending ? { pending } : {}), ...(done ? { done } : {}) };
  }
  return action;
}

function parseDataSource(raw: unknown): DataSource | null {
  const record = asRecord(raw);
  if (!record) return null;
  const action = asString(record.action);
  const item = asRecord(record.item);
  if (!action || !item) return null;
  const component = asString(item.component);
  if (!component) return null;
  const source: DataSource = { action, item: { component } };
  const itemProps = asRecord(item.props);
  if (itemProps) source.item.props = itemProps;
  const params = asRecord(record.params);
  if (params) source.params = params;
  if (typeof record.auto === "boolean") source.auto = record.auto;
  const debounceMs = asFiniteNumber(record.debounceMs);
  if (debounceMs !== undefined && debounceMs > 0) {
    source.debounceMs = Math.min(5000, Math.round(debounceMs));
  }
  const placeholder = asText(record.placeholder);
  if (placeholder) source.placeholder = placeholder;
  const filters = parseQueryFilters(record.filters);
  if (filters) source.filters = filters;
  const sortOptions = parseSortOptions(record.sortOptions);
  if (sortOptions) source.sortOptions = sortOptions;
  const pageSize = asFiniteNumber(record.pageSize);
  if (pageSize !== undefined && pageSize > 0) {
    source.pageSize = Math.min(100, Math.trunc(pageSize));
  }
  const detail = parseQueryDetail(record.detail);
  if (detail) source.detail = detail;
  const search = asRecord(record.search);
  if (search) {
    const spec: DataSourceSearch = {};
    const button = asText(search.button);
    if (button) spec.button = button;
    if (typeof search.submitOnEnter === "boolean") spec.submitOnEnter = search.submitOnEnter;
    if (Object.keys(spec).length > 0) source.search = spec;
  }
  const footer = asRecord(record.footer);
  if (footer) {
    const spec: DataSourceFooter = {};
    const note = asText(footer.note);
    if (note) spec.note = note;
    const close = asText(footer.close);
    if (close) spec.close = close;
    if (Object.keys(spec).length > 0) source.footer = spec;
  }
  if (record.keepResultsOnError === true) source.keepResultsOnError = true;
  const rowState = asRecord(record.rowState);
  if (rowState) {
    const effect = asString(rowState.effect);
    const keyProp = asString(rowState.keyProp);
    if (effect && keyProp) source.rowState = { effect, keyProp };
  }
  const container = parseContainer(record.container);
  if (container) source.container = container;
  if (Array.isArray(record.actions)) {
    const actions = record.actions
      .map(parseRowAction)
      .filter((item): item is RowAction => item !== null);
    if (actions.length > 0) source.actions = actions;
  }
  const states = asRecord(record.states);
  if (states) {
    const parsed: DataStates = {};
    const idle = parseStateSpec(states.idle);
    const loading = parseStateSpec(states.loading);
    const empty = parseStateSpec(states.empty);
    const error = parseStateSpec(states.error);
    if (idle) parsed.idle = idle;
    if (loading) parsed.loading = loading;
    if (empty) parsed.empty = empty;
    if (error) parsed.error = error;
    if (Object.keys(parsed).length > 0) source.states = parsed;
  }
  return source;
}

function parseFields(raw: unknown): PluginField[] | undefined {
  if (!Array.isArray(raw)) return undefined;
  const out: PluginField[] = [];
  for (const item of raw) {
    const record = asRecord(item);
    if (!record) continue;
    const key = asString(record.key);
    const label = asString(record.label);
    const type = asString(record.type);
    if (!key || !label || !type) continue;
    const field: PluginField = { key, label, type: type as PluginField["type"] };
    if (record.required === true) field.required = true;
    const placeholder = asString(record.placeholder);
    if (placeholder) field.placeholder = placeholder;
    const help = asString(record.help);
    if (help) field.help = help;
    if (Array.isArray(record.options)) {
      const options = record.options
        .map((option) => {
          const optionRecord = asRecord(option);
          if (!optionRecord) return null;
          const value = asString(optionRecord.value);
          const optionLabel = asString(optionRecord.label);
          return value && optionLabel ? { value, label: optionLabel } : null;
        })
        .filter((option): option is { value: string; label: string } => option !== null);
      if (options.length > 0) field.options = options;
    }
    out.push(field);
  }
  return out.length > 0 ? out : undefined;
}

/** 读一条贡献；id / plugin / area 缺一不可，area 必须是宿主认识的统一区域。 */
export function normalizeArea(raw: unknown): AreaContribution | null {
  const record = asRecord(raw);
  if (!record) return null;
  const id = asString(record.id);
  const plugin = asString(record.plugin);
  const area = asString(record.area);
  if (!id || !plugin || !area || !isUnifiedArea(area)) return null;
  if (record.visible === false) return null;

  const contribution: AreaContribution = {
    id,
    plugin,
    area,
    title: asText(record.title) ?? "",
  };
  const description = asText(record.description);
  if (description) contribution.description = description;
  const icon = asString(record.icon);
  if (icon) contribution.icon = icon;
  const order = asFiniteNumber(record.order);
  if (order !== undefined) contribution.order = order;
  const source = asString(record.source);
  if (source) contribution.source = source;
  const action = asString(record.action);
  if (action) contribution.action = action;
  const query = parseDataSource(record.query);
  if (query) contribution.query = query;
  // `modal` 与 `query` 同时出现时，modal 只当 query 模态框的外壳（body 可以为空）；
  // 单独出现时仍然要求 body 非空，否则整条不渲染。
  const modal = parseModalSpec(record.modal, { allowEmptyBody: query !== null });
  if (modal) contribution.modal = modal;
  if (asString(record.variant) === "entry") contribution.variant = "entry";
  const fields = parseFields(record.fields);
  if (fields) contribution.fields = fields;
  const confirm = asText(record.confirm);
  if (confirm) contribution.confirm = confirm;
  const selection = asString(record.selection);
  if (selection === "none" || selection === "single" || selection === "multi") {
    contribution.selection = selection;
  }
  const refresh = asStringArray(record.refresh);
  if (refresh) contribution.refresh = refresh;
  const requirePermissions = asStringArray(record.requirePermissions);
  if (requirePermissions) contribution.requirePermissions = requirePermissions;
  const permissions = asStringArray(record.permissions);
  if (permissions) contribution.permissions = permissions;
  return contribution;
}

/** 读整份 `areas`；后端空切片会序列化成 `null`，统一摊成 `[]`。 */
export function normalizeAreas(raw: unknown): AreaContribution[] {
  if (!Array.isArray(raw)) return [];
  const out: AreaContribution[] = [];
  for (const item of raw) {
    const contribution = normalizeArea(item);
    if (contribution) out.push(contribution);
  }
  return out;
}

/** 读 `i18n`：pluginId → lang → key → 文案；任何一层不对都当空字典。 */
export function normalizeDictionaries(raw: unknown): PluginDictionaries {
  const record = asRecord(raw);
  if (!record) return {};
  const out: PluginDictionaries = {};
  for (const [plugin, byLang] of Object.entries(record)) {
    const langRecord = asRecord(byLang);
    if (!langRecord) continue;
    const pluginDict: Record<string, Record<string, string>> = {};
    for (const [lang, entries] of Object.entries(langRecord)) {
      const entryRecord = asRecord(entries);
      if (!entryRecord) continue;
      const dict: Record<string, string> = {};
      for (const [key, text] of Object.entries(entryRecord)) {
        if (typeof text === "string") dict[key] = text;
      }
      pluginDict[lang] = dict;
    }
    out[plugin] = pluginDict;
  }
  return out;
}

/** 贡献的入口类型：动作 / 模态框 / 数据源；三样都没有 = 宿主不渲染（零残留）。 */
export type AreaEntryKind = "action" | "modal" | "query";

export function areaEntryKind(contribution: AreaContribution): AreaEntryKind | null {
  if (contribution.query) return "query";
  if (contribution.modal) return "modal";
  if (contribution.action) return "action";
  return null;
}

/** loading 骨架的行数（契约缺省 3，夹在 1–10）。 */
export function stateRows(spec: StateSpec | undefined): number {
  const rows = spec?.rows;
  if (typeof rows !== "number" || !Number.isFinite(rows)) return 3;
  return Math.min(10, Math.max(1, Math.round(rows)));
}
