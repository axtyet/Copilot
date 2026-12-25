/**
 * 「正文外观自定义体系」② 按角色（内容类型）的样式数据模型。
 *
 * 设计文档：docs/dev/design-正文外观自定义体系.md（§二 角色/属性矩阵、§三 数据模型）。
 *
 * 关键约定：
 *  - 可编辑单元是**角色/内容类型**（标题、元信息、正文、二/三/四/五级标题、引用、代码、
 *    表格、图片、链接、加粗），不是每个 DOM 节点。点任意段落 = 改「所有段落」。
 *  - 小标题按级别拆成 h2 / h3 / h4 / h5–h6 四档：各级字号、字重、间距本就不同
 *    （生产实测 h2 24/700/48/24、h3 20/600/32/12、h4 16/600/24/8、h5–h6 继承正文），
 *    聚合成一档会让「恢复默认」把三级标题改成二级标题的样子。
 *  - 每个角色只暴露 4~8 个语义属性（见 ROLE_DEFS），不是任意 CSS。
 *  - **未设置的属性 = 沿用现有渲染默认值**（即 L0 令牌的默认值 / 现有 Tailwind 类），
 *    因此空对象 `{}` 表示「整篇与改造前逐像素一致」。这是纯增量，不破坏现状。
 *  - 值最终映射为 `--reading-<role>-<prop>` CSS 变量（见 readingStyleToCssVars），
 *    由 ArticleProse 在正文根节点以 inline style 下发；CSS 规则一律 `var(--reading-…)`。
 *
 * 本模块是纯函数 + 类型，不依赖 React / 其它 hook，便于单测与被设置页、就地编辑复用。
 */

/** 可编辑的角色（内容类型）。顺序即 UI 展示顺序。 */
export const READING_ROLES = [
  "title",
  "meta",
  "body",
  "h2",
  "h3",
  "h4",
  "headingSmall",
  "quote",
  "code",
  "table",
  "image",
  "link",
  "strong",
] as const;

export type ReadingRole = (typeof READING_ROLES)[number];

/** 一个角色的样式覆盖。所有字段可选；缺省 = 沿用默认渲染。 */
export interface RoleStyle {
  /** 英文字体族标识：""|"sans"|"serif"|"mono"|"local:<id>"|"manual:<name>"（语义同 entryFontFamily） */
  fontFamily?: string;
  /**
   * 中文字体族标识：undefined = 与英文字体同一个字体（旧数据语义）；"" = 中文跟随主题；
   * 其它取值同 fontFamily。显式空串有意义，sanitize 时必须保留。
   */
  fontFamilyCjk?: string;
  /** 字号，px */
  fontSize?: number;
  /** 字重 100–900（吸附到 100 的整数倍） */
  fontWeight?: number;
  /** 行高（无单位倍数） */
  lineHeight?: number;
  /** 文字颜色，hex（空串 = 跟随默认） */
  color?: string;
  /** 字距，px（可负） */
  letterSpacing?: number;
  /** 对齐 */
  textAlign?: "left" | "center" | "justify";
  /** 斜体开关 */
  fontStyle?: "normal" | "italic";
  /** 下间距，px */
  marginBottom?: number;
  /** 上间距，px */
  marginTop?: number;
  /** 水平内边距，px */
  paddingX?: number;
  /** 垂直内边距，px */
  paddingY?: number;
  /** 背景色，hex */
  backgroundColor?: string;
  /** 边框色，hex */
  borderColor?: string;
  /** 圆角，px */
  borderRadius?: number;
  /** 最大宽度，占容器百分比 */
  maxWidth?: number;
  /** 阴影开关（图片） */
  shadow?: boolean;
  /** 下划线开关（链接） */
  underline?: boolean;
  /** 下划线颜色，hex */
  underlineColor?: string;
  /** 下划线偏移，px */
  underlineOffset?: number;
  /** 表头字重（表格专用，只作用于 th） */
  headerFontWeight?: number;
}

/** 整篇的按角色样式表。空对象 = 全部沿用默认。 */
export type ReadingStyleSettings = Partial<Record<ReadingRole, RoleStyle>>;

export type RoleStyleKey = keyof RoleStyle;

type PropType = "fontFamily" | "number" | "color" | "enum" | "boolean";

interface PropDef {
  type: PropType;
  min?: number;
  max?: number;
  step?: number;
  integer?: boolean;
  values?: readonly string[];
}

/**
 * 每个属性的「类型 + 全局区间」。区间取覆盖所有角色需求的并集；
 * 个别角色更窄的区间用 ROLE_DEFS.<role>.ranges 精修（如 body.fontSize 沿用 [12,24]）。
 */
const PROP_DEFS: Record<RoleStyleKey, PropDef> = {
  fontFamily: { type: "fontFamily" },
  fontFamilyCjk: { type: "fontFamily" },
  fontSize: { type: "number", min: 8, max: 72, step: 1, integer: true },
  fontWeight: { type: "number", min: 100, max: 900, step: 100 },
  lineHeight: { type: "number", min: 1.0, max: 3.0, step: 0.01 },
  color: { type: "color" },
  letterSpacing: { type: "number", min: -2, max: 10, step: 0.01 },
  textAlign: { type: "enum", values: ["left", "center", "justify"] },
  fontStyle: { type: "enum", values: ["normal", "italic"] },
  marginBottom: { type: "number", min: 0, max: 64, step: 1 },
  marginTop: { type: "number", min: 0, max: 64, step: 1 },
  paddingX: { type: "number", min: 0, max: 48, step: 1 },
  paddingY: { type: "number", min: 0, max: 32, step: 1 },
  backgroundColor: { type: "color" },
  borderColor: { type: "color" },
  borderRadius: { type: "number", min: 0, max: 32, step: 1 },
  maxWidth: { type: "number", min: 20, max: 100, step: 1, integer: true },
  shadow: { type: "boolean" },
  underline: { type: "boolean" },
  underlineColor: { type: "color" },
  underlineOffset: { type: "number", min: 0, max: 12, step: 1 },
  headerFontWeight: { type: "number", min: 400, max: 900, step: 100 },
};

interface RoleDef {
  /** 该角色允许编辑的属性（顺序即 UI 里的呈现顺序） */
  props: readonly RoleStyleKey[];
  /** 覆盖 PROP_DEFS 的区间（更窄） */
  ranges?: Partial<Record<RoleStyleKey, { min?: number; max?: number }>>;
}

/**
 * 角色 → 允许属性。与设计文档 §二 的矩阵一一对应（去掉过于细枝末节、暂不做 UI 的属性）。
 */
/** 四级标题共用的可编辑属性（各级只是默认值不同）。 */
const HEADING_PROPS: readonly RoleStyleKey[] = [
  "fontFamily",
  "fontFamilyCjk",
  "fontSize",
  "fontWeight",
  "lineHeight",
  "color",
  "letterSpacing",
  "textAlign",
  "marginTop",
  "marginBottom",
];

const ROLE_DEFS: Record<ReadingRole, RoleDef> = {
  title: {
    props: [
      "fontFamily",
      "fontFamilyCjk",
      "fontSize",
      "fontWeight",
      "lineHeight",
      "color",
      "letterSpacing",
      "textAlign",
      "marginBottom",
    ],
    ranges: { fontSize: { min: 18, max: 40 } },
  },
  meta: {
    props: ["fontSize", "fontWeight", "lineHeight", "color"],
    ranges: { fontSize: { min: 11, max: 16 } },
  },
  body: {
    props: [
      "fontFamily",
      "fontFamilyCjk",
      "fontSize",
      "fontWeight",
      "lineHeight",
      "color",
      "letterSpacing",
      "textAlign",
      "marginBottom",
    ],
    // 沿用旧 entryFontSize/entryLineHeight 的区间，保证跨设备兼容
    ranges: { fontSize: { min: 12, max: 24 }, lineHeight: { min: 1.2, max: 2.4 } },
  },
  // 小标题按级别拆档：各级默认字号/字重/间距都不同，聚合会让「恢复默认」串级。
  h2: { props: HEADING_PROPS, ranges: { fontSize: { min: 18, max: 40 } } },
  h3: { props: HEADING_PROPS, ranges: { fontSize: { min: 14, max: 32 } } },
  h4: { props: HEADING_PROPS, ranges: { fontSize: { min: 12, max: 28 } } },
  // h5/h6 在生产 CSS 里没有专属规则，完全继承正文（16px/400/1.8、无内外边距）。
  headingSmall: { props: HEADING_PROPS, ranges: { fontSize: { min: 12, max: 24 } } },
  quote: {
    props: [
      "fontFamily",
      "fontFamilyCjk",
      "fontSize",
      "fontWeight",
      "lineHeight",
      "color",
      "backgroundColor",
      "borderColor",
      "fontStyle",
    ],
    ranges: { fontSize: { min: 12, max: 24 }, fontWeight: { min: 300, max: 700 } },
  },
  code: {
    props: [
      "fontFamily",
      "fontFamilyCjk",
      "fontSize",
      "lineHeight",
      "color",
      "backgroundColor",
      "borderRadius",
      "paddingX",
      "paddingY",
    ],
    ranges: { fontSize: { min: 10, max: 20 } },
  },
  table: {
    props: [
      "fontSize",
      "lineHeight",
      "color",
      "backgroundColor",
      "borderColor",
      "paddingX",
      "paddingY",
      "headerFontWeight",
    ],
    ranges: { fontSize: { min: 10, max: 20 }, headerFontWeight: { min: 400, max: 900 } },
  },
  image: {
    props: ["borderRadius", "maxWidth", "shadow", "marginTop", "marginBottom"],
  },
  link: {
    props: ["color", "fontWeight", "underline", "underlineColor", "underlineOffset"],
    ranges: { fontWeight: { min: 400, max: 700 } },
  },
  strong: {
    props: ["fontWeight", "color"],
    ranges: { fontWeight: { min: 600, max: 900 } },
  },
};

/**
 * 各角色属性的「真实默认值」——用于在控件上显示"不设置时长这样"，
 * 并让「恢复默认」后控件显示的就是真实渲染值（否则用户看到的值是假的）。
 *
 * 取值来自 **NAS 生产环境**（未合入本功能的 main 构建，192.168.5.7:8080）
 * 在正文基准 16px、light 主题、默认 data-quote-style="card" 下的 computed style，
 * 逐项实测核对（见 docs/dev/变更记录.md「正文外观默认值」批次）。
 * 随基准字号变化的项（em 换算）由 resolveRoleDefaults 覆盖。
 */
/**
 * 默认值可以是数字、枚举字符串或布尔（如 link.underline / image.shadow），
 * 控件据此在「未设置」时显示真实默认，而不是一律 off / 第一项。
 */
export type RoleDefaultValue = number | string | boolean;

export const ROLE_DEFAULTS: Partial<
  Record<ReadingRole, Partial<Record<RoleStyleKey, RoleDefaultValue>>>
> = {
  // .entry-title：桌面档 28px/600/1.2、字距 -0.02em=−0.56px、无内外边距（间距由下方容器负责）。
  // 移动端（<640px）标题为 24px/1.22，控件展示桌面档。
  title: {
    fontSize: 28,
    fontWeight: 600,
    lineHeight: 1.2,
    letterSpacing: -0.56,
    textAlign: "left",
    marginBottom: 0,
  },
  // .entry-meta：13px/400，固定行高 20px（20/13=1.538），上间距 16px。
  meta: { fontSize: 13, fontWeight: 400, lineHeight: 1.54 },
  // 正文段落：随全局字号，行高 1.8，段落下间距 1.25em。
  body: {
    fontSize: 16,
    fontWeight: 400,
    lineHeight: 1.8,
    letterSpacing: 0,
    textAlign: "left",
    marginBottom: 20,
  },
  // 小标题四档（NAS 实测）：h2 1.5em/700/1.333、上 2em 下 1em（相对 h2 自身字号）；
  // h3 1.25em/600/1.6、上 1.6em 下 0.6em；h4 1em/600/1.5、上 1.5em 下 0.5em；
  // h5/h6 在生产 CSS 里没有规则，完全继承正文（16/400/1.8、无内外边距）。
  h2: { fontSize: 24, fontWeight: 700, lineHeight: 1.33, letterSpacing: 0, textAlign: "left", marginTop: 48, marginBottom: 24 },
  h3: { fontSize: 20, fontWeight: 600, lineHeight: 1.6, letterSpacing: 0, textAlign: "left", marginTop: 32, marginBottom: 12 },
  h4: { fontSize: 16, fontWeight: 600, lineHeight: 1.5, letterSpacing: 0, textAlign: "left", marginTop: 24, marginBottom: 8 },
  headingSmall: { fontSize: 16, fontWeight: 400, lineHeight: 1.8, letterSpacing: 0, textAlign: "left", marginTop: 0, marginBottom: 0 },
  // 引用块（card 档）：字号同正文、行高同正文、字重 500、不斜体、无底色、
  // 左边框 2px（muted/30）、上下外边距 1.6em。
  quote: { fontSize: 16, fontWeight: 500, lineHeight: 1.8, fontStyle: "normal" },
  // pre 内代码：14px/1.6，块圆角 10、上下内边距 12、左右 12（不是行内代码的 6/2）。
  code: {
    fontSize: 14,
    lineHeight: 1.6,
    borderRadius: 10,
    paddingX: 12,
    paddingY: 12,
  },
  // 表格：0.875em（14px）/行高 1.71429、单元格内边距 8/8、表头字重 600。
  table: { fontSize: 14, lineHeight: 1.71, paddingX: 8, paddingY: 8, headerFontWeight: 600 },
  // 图片：圆角 4px、最大宽度 100%、有阴影；裸图在正文里上下各 2em（32px），
  // 而 figure 内的 img 自身无边距（间距在 figure 上，规则里已排除）。
  image: {
    borderRadius: 4,
    maxWidth: 100,
    shadow: true,
    marginTop: 32,
    marginBottom: 32,
  },
  // 链接：下划线、偏移 3px、字重 500。
  link: { underline: true, underlineOffset: 3, fontWeight: 500 },
  strong: { fontWeight: 800 },
};

/**
 * 按当前正文基准字号解析某个角色的「真实默认值」。
 *
 * L0 里不少角色的尺寸是相对正文字号的 em：小标题 1.5em/1.25em/1em、引用 1em、
 * 表格 0.875em、正文段落下间距 1.25em、各级标题上下间距（相对自身字号换算成正文字号的 em）。
 * 用户改过全局字号后，这些默认值会随之变化，控件上必须显示当前真实值，
 * 否则「恢复默认」看起来仍然跳变、显示也不准。
 * 只覆盖随基准变化的项；标题、元信息、代码、图片、链接等固定像素的仍用 ROLE_DEFAULTS。
 */
export function resolveRoleDefaults(
  role: ReadingRole,
  base: { fontSize: number; lineHeight?: number },
): Partial<Record<RoleStyleKey, RoleDefaultValue>> {
  const fontSize = Number.isFinite(base.fontSize) && base.fontSize > 0 ? base.fontSize : 16;
  const lineHeight =
    Number.isFinite(base.lineHeight) && (base.lineHeight as number) > 0
      ? (base.lineHeight as number)
      : 1.8;
  const defaults: Partial<Record<RoleStyleKey, RoleDefaultValue>> = {
    ...(ROLE_DEFAULTS[role] ?? {}),
  };
  if (role === "body") {
    // 正文：字号/行高跟全局，段落下间距 1.25em。
    defaults.fontSize = Math.round(fontSize);
    defaults.lineHeight = lineHeight;
    defaults.marginBottom = Math.round(fontSize * 1.25);
  }
  if (role === "h2") {
    // 1.5em；上 2em、下 1em（相对 h2 自身字号）→ 正文字号的 3em / 1.5em。
    defaults.fontSize = Math.round(fontSize * 1.5);
    defaults.marginTop = Math.round(fontSize * 3);
    defaults.marginBottom = Math.round(fontSize * 1.5);
  }
  if (role === "h3") {
    // 1.25em；上 1.6em、下 0.6em → 正文字号的 2em / 0.75em。
    defaults.fontSize = Math.round(fontSize * 1.25);
    defaults.marginTop = Math.round(fontSize * 2);
    defaults.marginBottom = Math.round(fontSize * 0.75);
  }
  if (role === "h4") {
    // 1em；上 1.5em、下 0.5em。
    defaults.fontSize = Math.round(fontSize);
    defaults.marginTop = Math.round(fontSize * 1.5);
    defaults.marginBottom = Math.round(fontSize * 0.5);
  }
  if (role === "headingSmall") {
    // h5/h6 继承正文：字号、行高都跟正文，无内外边距。
    defaults.fontSize = Math.round(fontSize);
    defaults.lineHeight = lineHeight;
  }
  if (role === "quote") {
    // 引用：字号、行高都跟正文。
    defaults.fontSize = Math.round(fontSize);
    defaults.lineHeight = lineHeight;
  }
  if (role === "table") {
    defaults.fontSize = Math.round(fontSize * 0.875);
  }
  if (role === "image") {
    // 裸图上下各 2em。
    defaults.marginTop = Math.round(fontSize * 2);
    defaults.marginBottom = Math.round(fontSize * 2);
  }
  return defaults;
}

/** 只读元信息（供设置页 / 就地编辑生成控件）：角色允许的属性 + 每个属性的类型与区间。 */
export function getRoleDef(role: ReadingRole): {
  props: RoleStyleKey[];
  defs: Record<RoleStyleKey, PropDef & { min?: number; max?: number }>;
} {
  const roleDef = ROLE_DEFS[role];
  const defs = {} as Record<RoleStyleKey, PropDef & { min?: number; max?: number }>;
  for (const prop of roleDef.props) {
    const base = PROP_DEFS[prop];
    const range = roleDef.ranges?.[prop];
    defs[prop] = {
      ...base,
      ...(range?.min !== undefined ? { min: range.min } : {}),
      ...(range?.max !== undefined ? { max: range.max } : {}),
    };
  }
  return { props: [...roleDef.props], defs };
}

export function isReadingRole(value: unknown): value is ReadingRole {
  return typeof value === "string" && (READING_ROLES as readonly string[]).includes(value);
}

const HEX_COLOR_RE = /^#(?:[0-9a-fA-F]{3}|[0-9a-fA-F]{6}|[0-9a-fA-F]{8})$/;

/** 校验并归一 hex 颜色；空串保留为「跟随默认」；非法返回 null。 */
function normalizeHexColor(value: unknown): string | null {
  if (typeof value !== "string") return null;
  const trimmed = value.trim();
  if (trimmed === "") return "";
  if (!HEX_COLOR_RE.test(trimmed)) return null;
  return trimmed.toLowerCase();
}

function isPlainObject(value: unknown): value is Record<string, unknown> {
  return typeof value === "object" && value !== null && !Array.isArray(value);
}

function clampNumber(value: number, def: PropDef, range?: { min?: number; max?: number }): number {
  let min = range?.min ?? def.min ?? -Infinity;
  let max = range?.max ?? def.max ?? Infinity;
  if (min > max) [min, max] = [max, min];
  let next = Math.min(max, Math.max(min, value));
  if (def.integer) next = Math.round(next);
  else if (def.step) {
    // 吸附到 step 的整数倍，避免 1.8300000001 这类浮点尾巴
    const snapped = Math.round(next / def.step) * def.step;
    next = Number(snapped.toFixed(4));
  }
  return next;
}

/** 归一单个属性值；返回 `undefined` 表示「丢弃（视为未设置）」。 */
function sanitizeProp(
  prop: RoleStyleKey,
  raw: unknown,
  range?: { min?: number; max?: number },
): RoleStyle[RoleStyleKey] | undefined {
  const def = PROP_DEFS[prop];
  switch (def.type) {
    case "number": {
      if (typeof raw !== "number" || !Number.isFinite(raw)) return undefined;
      return clampNumber(raw, def, range);
    }
    case "color": {
      const normalized = normalizeHexColor(raw);
      if (normalized === null || normalized === "") return undefined;
      return normalized;
    }
    case "boolean": {
      if (typeof raw !== "boolean") return undefined;
      return raw;
    }
    case "enum": {
      if (typeof raw !== "string") return undefined;
      if (!def.values || !def.values.includes(raw)) return undefined;
      return raw as RoleStyle[RoleStyleKey];
    }
    case "fontFamily": {
      if (typeof raw !== "string") return undefined;
      const trimmed = raw.trim();
      // 中文字体：undefined = 与英文同一字体；"" = 显式「中文跟随主题」，必须保留空串。
      if (prop === "fontFamilyCjk") {
        return trimmed.slice(0, 200);
      }
      // 空串 = 跟随主题默认，等同于「未设置」，丢弃以保持存储精简
      if (!trimmed) return undefined;
      // 长度上限：字体名 / local:<id> 不会太长，防呆
      return trimmed.slice(0, 200);
    }
    default:
      return undefined;
  }
}

/** 归一单个角色的样式；返回 `undefined` 表示该角色整块「无覆盖」。 */
function sanitizeRoleStyle(role: ReadingRole, input: unknown): RoleStyle | undefined {
  if (!isPlainObject(input)) return undefined;
  const roleDef = ROLE_DEFS[role];
  const out: RoleStyle = {};
  for (const prop of roleDef.props) {
    if (!(prop in input)) continue;
    const value = sanitizeProp(prop, input[prop], roleDef.ranges?.[prop]);
    if (value !== undefined) {
      (out as Record<string, unknown>)[prop] = value;
    }
  }
  return Object.keys(out).length > 0 ? out : undefined;
}

/**
 * 归一整张样式表（服务端 / 导入 / 本地缓存的脏值都过这里）：
 * 只留认识的键、类型与区间都对得上的值；空角色整块丢弃。
 */
export function sanitizeReadingStyle(input: unknown): ReadingStyleSettings {
  if (!isPlainObject(input)) return {};
  const out: ReadingStyleSettings = {};
  for (const role of READING_ROLES) {
    const sanitized = sanitizeRoleStyle(role, input[role]);
    if (sanitized) out[role] = sanitized;
  }
  return out;
}

/** 旧扁平正文键 → 迁移到 body / strong 角色（只在新字段缺失时回填，绝不覆盖新值）。 */
export interface LegacyEntryFlat {
  entryFontFamily?: unknown;
  entryFontSize?: unknown;
  entryLineHeight?: unknown;
  entryFontColor?: unknown;
  entryBoldFontColor?: unknown;
  entryFontWeight?: unknown;
}

/**
 * 把旧版扁平正文设置（entryFontSize 等）作为 body / strong 角色的「默认值」回填。
 *
 * 语义：`readingStyle` 里已显式设置的字段优先；缺的字段用旧扁平值补上。这样：
 *  - 老用户升级后外观不变（旧的 6 项 → body/strong，值一致）；
 *  - 新设置页（阶段③）只读写 readingStyle，旧键成为只读的迁移来源，不再双写。
 * 纯函数，不修改入参。返回值经过一遍 sanitize，保证区间/类型合法。
 */
export function resolveReadingStyle(
  readingStyle: unknown,
  legacy: LegacyEntryFlat,
): ReadingStyleSettings {
  const base = sanitizeReadingStyle(readingStyle);
  const body: RoleStyle = { ...(base.body ?? {}) };
  const strong: RoleStyle = { ...(base.strong ?? {}) };

  if (body.fontFamily === undefined && typeof legacy.entryFontFamily === "string") {
    const ff = legacy.entryFontFamily.trim();
    if (ff) body.fontFamily = ff;
  }
  if (body.fontSize === undefined && typeof legacy.entryFontSize === "number") {
    const v = sanitizeProp("fontSize", legacy.entryFontSize, ROLE_DEFS.body.ranges?.fontSize);
    if (typeof v === "number") body.fontSize = v;
  }
  if (body.lineHeight === undefined && typeof legacy.entryLineHeight === "number") {
    const v = sanitizeProp("lineHeight", legacy.entryLineHeight, ROLE_DEFS.body.ranges?.lineHeight);
    if (typeof v === "number") body.lineHeight = v;
  }
  if (body.fontWeight === undefined && typeof legacy.entryFontWeight === "number") {
    const v = sanitizeProp("fontWeight", legacy.entryFontWeight);
    if (typeof v === "number") body.fontWeight = v;
  }
  if (body.color === undefined && typeof legacy.entryFontColor === "string") {
    const v = sanitizeProp("color", legacy.entryFontColor);
    if (typeof v === "string") body.color = v;
  }
  if (strong.color === undefined && typeof legacy.entryBoldFontColor === "string") {
    const v = sanitizeProp("color", legacy.entryBoldFontColor);
    if (typeof v === "string") strong.color = v;
  }

  const out: ReadingStyleSettings = { ...base };
  if (Object.keys(body).length > 0) out.body = body;
  if (Object.keys(strong).length > 0) out.strong = strong;
  return out;
}

/** 角色属性 → CSS 变量名：`--reading-<role>-<kebab-prop>`。 */
export function readingStyleVarName(role: ReadingRole, prop: RoleStyleKey): string {
  const kebab = prop.replace(/[A-Z]/g, (m) => `-${m.toLowerCase()}`);
  return `--reading-${role}-${kebab}`;
}

/** 数值 → CSS 值串（带单位）；颜色/枚举/布尔原样映射。 */
function cssValue(prop: RoleStyleKey, value: RoleStyle[RoleStyleKey]): string | undefined {
  const def = PROP_DEFS[prop];
  switch (def.type) {
    case "number": {
      if (typeof value !== "number") return undefined;
      switch (prop) {
        case "fontSize":
        case "letterSpacing":
        case "marginTop":
        case "marginBottom":
        case "paddingX":
        case "paddingY":
        case "borderRadius":
        case "underlineOffset":
          return `${value}px`;
        case "maxWidth":
          return `${value}%`;
        default:
          // fontWeight / lineHeight / headerFontWeight 是无单位数字
          return String(value);
      }
    }
    case "color":
    case "enum":
    case "fontFamily":
      return typeof value === "string" ? value : undefined;
    case "boolean": {
      if (typeof value !== "boolean") return undefined;
      // 布尔类由具体规则消费（如 image.shadow / link.underline），这里给 0/1 供 var 判断
      return value ? "1" : "0";
    }
    default:
      return undefined;
  }
}

/**
 * 把样式表展开成 CSS 变量表（供 ArticleProse 以 inline style 下发到正文根节点）。
 *
 * 只输出**显式设置**的字段；未设置的变量不出现，CSS 里的 `var(--reading-x, 默认值)`
 * 会自动回落到 L0 令牌默认值 —— 从而保证「未设置 = 与现状逐像素一致」。
 */
export function readingStyleToCssVars(style: ReadingStyleSettings): Record<string, string> {
  const vars: Record<string, string> = {};
  const sanitized = sanitizeReadingStyle(style);
  for (const role of READING_ROLES) {
    const roleStyle = sanitized[role];
    if (!roleStyle) continue;
    const allowed = new Set<RoleStyleKey>(ROLE_DEFS[role].props);
    for (const [prop, value] of Object.entries(roleStyle) as [RoleStyleKey, RoleStyle[RoleStyleKey]][]) {
      if (!allowed.has(prop)) continue;
      // 中文分体字体只参与字体组合解析与 @font-face，没有可独立下发的 CSS 变量。
      if (prop === "fontFamilyCjk") continue;
      const css = cssValue(prop, value);
      if (css === undefined) continue;
      vars[readingStyleVarName(role, prop)] = css;
    }
  }
  return vars;
}

/**
 * 把样式表生成为**按角色的 CSS 规则文本**（比逐变量回退更可靠）。
 *
 * 为什么生成规则而不是全靠 CSS 变量：变量的 `var(--x, 默认)` 回退必须逐属性
 * 复刻「当前实际渲染值」，颜色/阴影这类一旦 fallback 对不齐就是肉眼可见的回归。
 * 生成规则只在**用户显式设置**时输出一条声明，空样式表 → 空字符串 → 注入的
 * `<style>` 为空（被移除）→ 与改造前**逐像素完全一致**，天然保证纯增量。
 *
 * 选择器用「双写类名」把特异度提到 (0,2,0)，稳赢 Tailwind prose 工具类（(0,1,0)）
 * 与 L0 的令牌规则（(0,1,0)），但仍低于 inline style（正文 body 的 inline 仍最高）。
 *
 * @param style 按角色样式表（会先过 sanitize）
 * @param options.resolveFontStack 把字体标识（""|sans|serif|mono|local:<id>|…）解析为 CSS 字体栈
 */
export interface CssBuildOptions {
  resolveFontStack?: (token: string) => string | undefined;
  /**
   * 解析中英字体组合（由 reading-fonts 的 resolveReadingFontPair 提供）。
   * 未提供时退回旧的单字体栈逻辑，保证既有调用/单测兼容。
   */
  resolveFontPair?: (
    latin: string | undefined,
    cjk: string | undefined,
  ) => { fontFamily?: string; fontFaceCss?: string } | undefined;
  /** 作用域前缀（如设置页预览）。给定时每条规则前加 `<scope> `，避免全局误伤。 */
  scope?: string;
}

export function readingStyleToCss(
  style: ReadingStyleSettings,
  options: CssBuildOptions = {},
): string {
  const s = sanitizeReadingStyle(style);
  const rules: string[] = [];
  const add = (selector: string, decls: string[]) => {
    if (!decls.length) return;
    const scoped = options.scope ? `${options.scope} ${selector}` : selector;
    rules.push(`${scoped} {\n  ${decls.join(";\n  ")};\n}`);
  };
  const fontFaces = new Set<string>();
  const family = (
    token: string | undefined,
    cjk?: string,
  ): string | undefined => {
    if (options.resolveFontPair) {
      const pair = options.resolveFontPair(token, cjk);
      if (pair?.fontFaceCss) fontFaces.add(pair.fontFaceCss);
      return pair?.fontFamily;
    }
    if (!token) return undefined;
    return options.resolveFontStack?.(token);
  };

  // 标题（h1）
  if (s.title) {
    const t = s.title;
    const d: string[] = [];
    const ff = family(t.fontFamily, t.fontFamilyCjk);
    if (ff) d.push(`font-family: ${ff}`);
    if (t.fontSize !== undefined) d.push(`font-size: ${t.fontSize}px`);
    if (t.fontWeight !== undefined) d.push(`font-weight: ${t.fontWeight}`);
    if (t.lineHeight !== undefined) d.push(`line-height: ${t.lineHeight}`);
    if (t.color) d.push(`color: ${t.color}`);
    if (t.letterSpacing !== undefined) d.push(`letter-spacing: ${t.letterSpacing}px`);
    if (t.textAlign) d.push(`text-align: ${t.textAlign}`);
    if (t.marginBottom !== undefined) d.push(`margin-bottom: ${t.marginBottom}px`);
    add(".entry-content .entry-title", d);
  }

  // 元信息行
  if (s.meta) {
    const m = s.meta;
    const d: string[] = [];
    if (m.fontSize !== undefined) d.push(`font-size: ${m.fontSize}px`);
    if (m.fontWeight !== undefined) d.push(`font-weight: ${m.fontWeight}`);
    if (m.lineHeight !== undefined) d.push(`line-height: ${m.lineHeight}`);
    if (m.color) d.push(`color: ${m.color}`);
    add(".entry-content .entry-meta", d);
  }

  // 正文基础样式（字号/行高/字重/颜色/字距/对齐/字体）走 ArticleProse 根节点 inline，
  // 这里只补「段落下间距」这一项（作用于 p，inline 覆盖不到）。
  // 但正文分体中文字体的别名 @font-face 必须在这里一起收集，否则 inline 引用的
  // 别名 family 没有定义。
  if (s.body) {
    const bodyPair = options.resolveFontPair?.(s.body.fontFamily, s.body.fontFamilyCjk);
    if (bodyPair?.fontFaceCss) fontFaces.add(bodyPair.fontFaceCss);
    if (s.body.marginBottom !== undefined) {
      add(".reading-prose.reading-prose :where(p)", [
        `margin-bottom: ${s.body.marginBottom}px`,
      ]);
    }
  }

  // 小标题四档：每档只输出自己那一级的规则（h5/h6 合并为 headingSmall），
  // 这样改「三级标题」绝不会动到二级标题。上下间距带 :not(:first-child)/:not(:last-child)
  // 守卫（同 L0，避免顶掉首末归零）。
  const addHeading = (tags: string, h: RoleStyle | undefined) => {
    if (!h) return;
    const d: string[] = [];
    const ff = family(h.fontFamily, h.fontFamilyCjk);
    if (ff) d.push(`font-family: ${ff}`);
    if (h.fontSize !== undefined) d.push(`font-size: ${h.fontSize}px`);
    if (h.fontWeight !== undefined) d.push(`font-weight: ${h.fontWeight}`);
    if (h.lineHeight !== undefined) d.push(`line-height: ${h.lineHeight}`);
    if (h.color) d.push(`color: ${h.color}`);
    if (h.letterSpacing !== undefined) d.push(`letter-spacing: ${h.letterSpacing}px`);
    if (h.textAlign) d.push(`text-align: ${h.textAlign}`);
    add(`.reading-prose.reading-prose :where(${tags})`, d);
    if (h.marginTop !== undefined) {
      add(`.reading-prose.reading-prose :where(${tags}):not(:first-child)`, [
        `margin-top: ${h.marginTop}px`,
      ]);
    }
    if (h.marginBottom !== undefined) {
      add(`.reading-prose.reading-prose :where(${tags}):not(:last-child)`, [
        `margin-bottom: ${h.marginBottom}px`,
      ]);
    }
  };
  addHeading("h2", s.h2);
  addHeading("h3", s.h3);
  addHeading("h4", s.h4);
  addHeading("h5, h6", s.headingSmall);

  // 引用块
  if (s.quote) {
    const q = s.quote;
    const d: string[] = [];
    const ff = family(q.fontFamily, q.fontFamilyCjk);
    if (ff) d.push(`font-family: ${ff}`);
    if (q.fontSize !== undefined) d.push(`font-size: ${q.fontSize}px`);
    if (q.fontWeight !== undefined) d.push(`font-weight: ${q.fontWeight}`);
    if (q.lineHeight !== undefined) d.push(`line-height: ${q.lineHeight}`);
    if (q.color) d.push(`color: ${q.color}`);
    if (q.backgroundColor) d.push(`background-color: ${q.backgroundColor}`);
    if (q.borderColor) d.push(`border-left-color: ${q.borderColor}`);
    if (q.fontStyle) d.push(`font-style: ${q.fontStyle}`);
    add(".reading-prose.reading-prose :where(blockquote)", d);
  }

  // 代码块（pre 内 code：字体；pre：底色/圆角；padding 拆成 cell 内边距）
  if (s.code) {
    const c = s.code;
    const dCode: string[] = [];
    const ff = family(c.fontFamily, c.fontFamilyCjk);
    if (ff) dCode.push(`font-family: ${ff}`);
    if (c.fontSize !== undefined) dCode.push(`font-size: ${c.fontSize}px`);
    if (c.lineHeight !== undefined) dCode.push(`line-height: ${c.lineHeight}`);
    if (c.color) dCode.push(`color: ${c.color}`);
    if (c.paddingY !== undefined) {
      dCode.push(`padding-top: ${c.paddingY}px`, `padding-bottom: ${c.paddingY}px`);
    }
    if (c.paddingX !== undefined) {
      dCode.push(`padding-left: ${c.paddingX}px`, `padding-right: ${c.paddingX}px`);
    }
    add(".entry-content .prose pre code", dCode);
    const dPre: string[] = [];
    // shiki 在 <pre> 上写了内联 background-color: var(--shiki-background)，
    // 用 !important 才能让「代码块底色」设置真正生效（仅在用户显式设置时才输出）。
    if (c.backgroundColor) dPre.push(`background-color: ${c.backgroundColor} !important`);
    if (c.borderRadius !== undefined) dPre.push(`border-radius: ${c.borderRadius}px`);
    // 用 `.prose pre`（元素选择器，特异度 (0,2,1)）而非 :where(pre)，才赢过
    // 既有 `.entry-content .prose pre` 的边框/圆角规则（(0,2,1) 平手、靠注入顺序）。
    add(".entry-content .prose pre", dPre);
  }

  // 表格
  if (s.table) {
    const tb = s.table;
    const dTable: string[] = [];
    if (tb.fontSize !== undefined) dTable.push(`font-size: ${tb.fontSize}px`);
    if (tb.lineHeight !== undefined) dTable.push(`line-height: ${tb.lineHeight}`);
    if (tb.color) dTable.push(`color: ${tb.color}`);
    add(".reading-prose.reading-prose :where(table)", dTable);
    const dCell: string[] = [];
    if (tb.paddingX !== undefined) {
      dCell.push(`padding-left: ${tb.paddingX}px`, `padding-right: ${tb.paddingX}px`);
    }
    if (tb.paddingY !== undefined) {
      dCell.push(`padding-top: ${tb.paddingY}px`, `padding-bottom: ${tb.paddingY}px`);
    }
    if (tb.borderColor) dCell.push(`border-color: ${tb.borderColor}`);
    add(".reading-prose.reading-prose :where(th, td)", dCell);
    if (tb.backgroundColor) {
      add(".reading-prose.reading-prose :where(th)", [
        `background-color: ${tb.backgroundColor}`,
      ]);
    }
    if (tb.headerFontWeight !== undefined) {
      add(".reading-prose.reading-prose :where(th)", [
        `font-weight: ${tb.headerFontWeight}`,
      ]);
    }
  }

  // 图片
  if (s.image) {
    const im = s.image;
    const d: string[] = [];
    if (im.borderRadius !== undefined) d.push(`border-radius: ${im.borderRadius}px`);
    // 只作用于「不在 figure 里」的裸图：figure 内的 img 间距在 figure 自身（2em），
    // 两边都设会叠成 4em。
    if (im.marginTop !== undefined) {
      d.push(`margin-top: ${im.marginTop}px`);
    }
    if (im.marginBottom !== undefined) {
      d.push(`margin-bottom: ${im.marginBottom}px`);
    }
    if (im.shadow !== undefined) {
      d.push(
        `box-shadow: ${im.shadow ? "0 4px 20px rgba(0, 0, 0, 0.08)" : "none"}`,
      );
    }
    add(".reading-prose.reading-prose :where(img:not(figure img))", d);
    // 图片宽度：ArticleProse 的 className 里有 `prose-img:!max-w-full`（utilities 层的
    // important），而未分层的 important 在层叠里反而输给「层内 important」。所以这条
    // 必须写进 @layer utilities，用更高的特异度 (0,2,0) 压过 `.prose :where(img)`(0,1,0)。
    if (im.maxWidth !== undefined) {
      const imgSelector = `${options.scope ? `${options.scope} ` : ""}.reading-prose.reading-prose :where(img)`;
      rules.push(
        `@layer utilities {\n  ${imgSelector} {\n    max-width: ${im.maxWidth}% !important;\n  }\n}`,
      );
    }
  }

  // 链接
  if (s.link) {
    const l = s.link;
    const d: string[] = [];
    if (l.color) d.push(`color: ${l.color}`);
    if (l.fontWeight !== undefined) d.push(`font-weight: ${l.fontWeight}`);
    if (l.underline !== undefined) {
      d.push(`text-decoration-line: ${l.underline ? "underline" : "none"}`);
    }
    if (l.underlineColor) d.push(`text-decoration-color: ${l.underlineColor}`);
    if (l.underlineOffset !== undefined) {
      d.push(`text-underline-offset: ${l.underlineOffset}px`);
    }
    add(".reading-prose.reading-prose :where(a)", d);
  }

  // 加粗：`<b>` 与 `<strong>` 必须同权。生产库里 1060 篇用 `<b>`、775 篇用
  // `<strong>`，Tailwind typography 只给 strong 写了规则，`<b>` 只能吃浏览器默认
  // 的 `font-weight: bolder`（≈700）并继承正文 68% 前景色 —— 表现为「加粗设置
  // 对三分之一的文章无效、而且颜色比别的加粗浅」。这里用 `:where(strong, b)`
  // 把两个标签合并成一条规则（特异度仍是双写类名的 (0,2,0)）。
  if (s.strong) {
    const st = s.strong;
    const d: string[] = [];
    if (st.fontWeight !== undefined) d.push(`font-weight: ${st.fontWeight}`);
    if (st.color) d.push(`color: ${st.color}`);
    add(".reading-prose.reading-prose :where(strong, b)", d);
  }

  const css = rules.join("\n");
  const faces = [...fontFaces].join("\n");
  if (faces && css) return `${faces}\n${css}`;
  return faces || css;
}
