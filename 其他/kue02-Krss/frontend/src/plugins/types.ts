/**
 * 插件模块前端契约（与后端 GET /api/plugins 一一对应；Go 侧契约见 sdk/plugin/）。
 *
 * 后端形状见 backend/internal/handler/plugin_handler.go 的 pluginCatalogItem：
 * 清单只管「是什么、开没开、声明了哪些动作与设置段」；设置段的界面是代码、随包发。
 */

import type { Surface } from "./surfaces";

/** 插件声明的一个设置字段（渲染成输入框 / 密码框 / 下拉 / 开关） */
export interface PluginField {
  key: string;
  label: string;
  type: "text" | "secret" | "select" | "bool";
  required?: boolean;
  placeholder?: string;
  help?: string;
  options?: { value: string; label: string }[];
}

/** 插件贡献给自动化规则的一个动作 */
export interface PluginActionMeta {
  pluginId: string;
  pluginName: string;
  actionId: string;
  label: string;
  fields: PluginField[];
  enabled: boolean;
}

/** 插件往设置弹窗贡献的一段（标题 + 字段） */
export interface PluginSection {
  id: string;
  title: string;
  /** 契约 v2 §3.2：段说明，旧结构没有它 = 缺省 */
  description?: string;
  fields: PluginField[];
}

/** 插件一条版本要求不满足：结构与后端 service.PluginCompatIssue 对齐。 */
export interface PluginCompatIssue {
  /** sdk_major | sdk_minor | sdk_too_old | host_too_old | version_invalid */
  code: string;
  requiredVersion: string;
  currentVersion: string;
}

/** 插件相对当前宿主的版本兼容状态（后端按安装拦截同一套规则算好）。 */
export interface PluginCompatibility {
  compatible: boolean;
  issues?: PluginCompatIssue[];
}

/** 一条依赖按当前清单解析后的状态（与后端 service.PluginDependencyStatus 对齐）。 */
export interface PluginDependencyStatus {
  id: string;
  name?: string;
  minVersion?: string;
  optional?: boolean;
  installed: boolean;
  enabled: boolean;
  version?: string;
  satisfied: boolean;
  /** ok | missing | disabled | version */
  code: string;
}

/**
 * 诊断清单里的一条结构化问题（「为什么没显示 / 没生效」）。
 * 后端按固定 code 下发，params 随 code 带占位参数；前端把 code+params 映射成本地文案，
 * 认不出的 code 回退展示 code 与 params 摘要，不让界面崩。
 */
export interface PluginDiagnosticIssue {
  /** area | permission | replaces | compatibility | dependency | capability | icon | 其它 */
  scope: string;
  /** 次级对象（如挂点名 / 权限词 / 依赖 id），仅作辅助展示 */
  subject?: string;
  /** 固定问题码，如 area.unsupported / permission.missing */
  code: string;
  /** error | warning | info | 其它；展示用克制文字 / 细线表达，不堆彩色徽章 */
  severity: "error" | "warning" | "info" | string;
  /** code 占位参数（如 { area: "entry.detail.footer" }） */
  params?: Record<string, string>;
}

/** GET /api/plugins/:id/diagnostics 的返回（与后端 service.PluginDiagnostics 对齐；不含设置值与凭证）。 */
export interface PluginDiagnostics {
  generatedAt: string;
  hostVersion: string;
  sdkVersion: string;
  plugin: {
    id: string;
    name: string;
    version: string;
    sdkVersion?: string;
    builtin: boolean;
    enabled: boolean;
    transport: string;
    tier?: string;
    source?: string;
    repo?: string;
    reviewed: boolean;
  };
  runtime: {
    running: boolean;
    pid?: number;
    restarts: number;
    crashed: boolean;
    lastError?: string;
    startedAt?: string;
  };
  compatibility: PluginCompatibility;
  permissions: {
    declared: string[];
    granted: string[];
    missing: string[];
    unknown: string[];
    hostsDeclared: string[];
    hostsGranted: string[];
    hostsMissing: string[];
  };
  replaces: {
    declared: string[];
    granted: string[];
    unknown: string[];
  };
  dependencies: PluginDependencyStatus[];
  storage: {
    installSizeBytes: number;
    dataDirBytes: number;
  };
  lifecycleVersion?: string;
  logTail: string;
  logTruncated: boolean;
  /**
   * 结构化问题清单（后端并行下发；旧后端可能缺省）。
   * 前端一律按 `issues ?? []` 容错，缺省不等于「有问题」。
   */
  issues?: PluginDiagnosticIssue[];
}

/** 插件徽标的生命周期：persistent = 持续动态；oneshot = 一次性动态（被看过消费后沉底，有新变化再置顶） */
export type PluginFeedBadgeLifecycle = "persistent" | "oneshot";

/** 插件声明的一枚订阅图标角标（manifest badges） */
export interface PluginFeedBadgeSpec {
  id: string;
  label: string;
  description?: string;
  /** 宿主解析后的徽标图标 URL（`/api/plugin-icons/<pluginId>/badges/<id>`）；缺省回落插件主图标 */
  icon?: string;
  /** 插件声明的生命周期；省略 = persistent */
  lifecycle?: PluginFeedBadgeLifecycle;
}

export interface PluginMeta {
  id: string;
  name: string;
  description: string;
  version: string;
  builtin: boolean;
  /** 外部插件目录静态占用（字节；不含 .home / tmp / 日志 / socket）；内置插件缺省 */
  size?: number;
  /** 插件声明的 SDK 版本要求（缺省 = 不限） */
  sdkVersion?: string;
  /** 插件要求的最低 Krss 宿主版本（缺省 = 不限） */
  minHostVersion?: string;
  /** 相对当前宿主的兼容判定（后端算好，前端不重写版本比较） */
  compatibility?: PluginCompatibility;
  /** 插件声明的依赖解析状态（后端按当前清单算好；空/缺省 = 无依赖） */
  dependencies?: PluginDependencyStatus[];
  /** 55-7b：builtin = 编译进二进制（改代码才需重启）；http = 外部进程（即装即用） */
  transport: "builtin" | "http";
  enabled: boolean;
  /** 崩溃 / 就绪失败时宿主写进来的原因（crashed 状态必带；后端 omitempty，可能是空串） */
  lastError?: string;
  /**
   * 插件图标名（manifest 的 icon 字段，如 bell / rss）。宿主按 ICON_NAMES 映射成图标，
   * 认不出就回落通用占位 —— 不再按插件 id 硬编码图标。
   */
  icon?: string;
  /**
   * 来源层级：official（官方）/ community（社区）/ local（本机）/ builtin（内置）。
   * 由宿主按「来源」赋值（官方市场 → official，GitHub topic / 额外源 → community 等），
   * 安装时持久化；与 transport 无关（transport 说的是打包方式，不是来源）。
   */
  tier?: string;
  /** 来源别名（后端可能以 source 字段回传，取 tier 优先、source 兜底） */
  source?: string;
  /** 来源仓库 owner/repo（宿主按来源推导；审核匹配用） */
  repo?: string;
  /** 是否命中官方审核清单（repo + id + 版本同时命中）；仅展示，不构成信任保证 */
  reviewed?: boolean;
  /** 插件声明的权限词（如 ["sync.source"]）；宿主据此在卡片内挂对应通用区块 */
  permissions?: string[];
  /** 契约 v2：插件声明要读的站点（如 ["bilibili"]），设置页据此渲染站点凭证输入框 */
  credentialSites?: string[];
  actions: PluginActionMeta[];
  sections: PluginSection[];
  /**
   * 契约 v2 §3：原生设置 schema（可选）。有则优先于 sections / credentialSites 的旧结构，
   * 由 settings-schema.ts 的 normalizeSettings 归一后供 P1 的 SettingsSchemaForm 消费。
   */
  schema?: SettingsSchema;
  /**
   * 后端 HTTP 目录直接透传 `plugin.Meta.Settings`，其 JSON 键是 `settings`（与 manifest 一致）。
   * normalize() 会把它归一到 `schema`；这里保留原名以便兼容两种字段。
   */
  settings?: SettingsSchema;
  /**
   * 插件卡片标题的可选文本引用（manifest 的 title）：`{"$t":"key"}` 或普通字符串。
   * 前端按当前语言查 `GET /api/plugins/areas` 的 `i18n` 字典解析，缺省回落 name。
   */
  title?: unknown;
  /**
   * 同步源能力声明（manifest 的 `sync` 段；契约见 docs/plugins/sync-source.md）。
   * 宿主只按声明做路由、渲染与约束，不写死任何具体同步源的字段名 / 语义。
   */
  sync?: SyncCapabilities;
  /** 插件声明的订阅图标徽标（宿主按能力通用渲染） */
  badges?: PluginFeedBadgeSpec[];
}

/** 同步源额外订阅字段的输入类型（与 SDK SyncFeedField.Type 对齐） */
export type SyncFeedFieldType = "text" | "textarea" | "select" | "password";

/** select 字段的候选值 */
export interface SyncFeedFieldOption {
  value: string;
  label: string;
}

/**
 * 插件声明的一个额外订阅字段：宿主在编辑弹层通用渲染，保存时原样回传。
 * 字段语义、校验、发送给上游全部由插件负责，宿主不解析内容。
 */
export interface SyncFeedField {
  /** 字段 id（回传时作为 syncFields 的键） */
  id: string;
  label: string;
  type: SyncFeedFieldType | string;
  placeholder?: string;
  help?: string;
  required?: boolean;
  options?: SyncFeedFieldOption[];
  /** 缺省值（初始值兜底） */
  default?: string;
  /** 出现位置：`edit` / `create`；缺省视为 `["edit"]` */
  contexts?: string[];
}

/** 新增订阅路由策略：插件设置里指定的开关开启后，宿主把新增订阅先交给本插件创建 */
export interface SyncNewFeedPolicy {
  enabledSettingKey: string;
}

/** 同步源能力声明（manifest 的 `sync` 段） */
export interface SyncCapabilities {
  /** 支持的订阅变更操作：create / update / delete */
  feedOperations?: string[];
  /** 额外订阅字段声明 */
  feedFields?: SyncFeedField[];
  /** nil / true = 允许嵌套文件夹；false = 拒绝把托管订阅放进有父级的文件夹 */
  allowNestedFolders?: boolean;
  newFeed?: SyncNewFeedPolicy;
}

export interface PluginSettings {
  values: Record<string, string>;
}

/**
 * 给界面的 secret 掩码（8 个 U+2022）。与后端 service.PluginMaskedValue 逐字节一致：
 * 回填这份值 = 「保持原值不变」，所以前端千万别把它当成真密码再存一遍其它字段。
 */
export const PLUGIN_MASKED_VALUE = "••••••••";

/*
 * 界面贡献。后端形状见 sdk/plugin/contribution.go 的 Contribution
 * 与 GET /api/plugins/contributions 的 `{ surfaces: Record<Surface, Contribution[]> }`。
 * 一条 contrib 说的是「哪个挂点上多一个按钮 / 菜单项 / 设置卡片」，点下去调用插件动作。
 */

/** 这条贡献需要什么选中态才可点（none = 随时可点；multi = 至少一条条目/订阅） */
export type PluginSelectionMode = "none" | "single" | "multi";

/** 调用动作时随附的上下文（宿主按 surface 填，插件拿到什么就在什么上做事） */
// 注意：id 一律用字符串。后端 id 是 int64（19 位），走 JS number 会丢精度
// （实测 2114685590489272320 变成 ...300，插件会去操作错条目）。
export type PluginSelection = {
  entryIds?: string[];
  feedIds?: string[];
  filterId?: string;
  folderId?: string;
  viewId?: string;
  textRange?: { start: number; end: number; text: string };
};

/**
 * 面板匹配谓词（契约 v2 §5.4）：types/feedIds/hosts 三者同时满足才命中。
 * 每个维度为空/缺省 = 该维度不限；旧字符串 match 归一为 `{ hosts: [字符串] }`。
 */
export interface PluginPanelMatch {
  /** 内容类型白名单（article/picture/notification/social/video）；空 = 不限 */
  types?: string[];
  /** 订阅源白名单；空 = 不限 */
  feedIds?: number[];
  /** 主机后缀白名单（如 bilibili.com）；空 = 不限 */
  hosts?: string[];
}

/**
 * 面板规格（契约 v2 §5.4），把 `entry.detail.footer` 的贡献正式收敛成 PanelSpec。
 * `page` 必须有才渲染（P 轨沙箱页面）；`slot` 缺省 `entry.detail.footer`。
 * 当前由 PluginPanel 在运行时归一生成；类型也供 P4 文档 / 后续 bridge 使用。
 */
export interface PluginPanelSpec {
  /** 挂点，缺省 `entry.detail.footer`（预留 sidebar） */
  slot?: string;
  /** 匹配谓词；旧字符串兼容（归一为 {hosts:[…]}） */
  match?: PluginPanelMatch | string;
  /** 面板标题（取贡献 label） */
  title?: string;
  /** 图标（取贡献 icon） */
  icon?: string;
  /** P 轨页面路径（相对 /api/plugins/:id/ui/），为空不渲染 */
  page?: string;
  /** 同挂点内排序权重（小的在前，缺省 0） */
  order?: number;
}

/** 插件声明的一条界面贡献（宿主注入 plugin / pluginName，其余来自插件 manifest） */
export type PluginContribution = {
  plugin: string; // 宿主注入：来自哪个插件
  pluginName?: string; // 宿主注入：插件显示名（后端可选回填）
  id: string;
  surface: Surface;
  /** 空 = 追加；hide = 藏掉 target 指的那个宿主元素；replace = 顶掉它 */
  op?: "" | "hide" | "replace";
  target?: string;
  action: string;
  label: string;
  icon?: string;
  group?: string;
  confirm?: string;
  /** 点下去要填的参数（复用设置段那套字段渲染） */
  fields?: PluginField[];
  selection: PluginSelectionMode;
  /** 动作跑完后要失效的前端 caches，例如 ["entries"] */
  refresh?: string[];
  /**
   * 同一挂点内的排序权重（小的在前）。后端 Contribution.Order（json order）下发，
   * 缺省当 0；前端按它稳定升序排序（见 PluginPanel）。
   */
  order?: number;
  /**
   * 富面板挂点（entry.detail.footer）的 HTML 入口，相对 `/api/plugins/:id/ui/`。
   * 声明了 page 的贡献渲染成沙箱 iframe 面板（见 PluginPanel），不带 action。
   */
  page?: string;
  /**
   * 富页面（settings.section 带 page）容器的建议高度（px）；缺省由宿主回落通用值。
   * 只对带 page 的贡献有意义。
   */
  height?: number;
  /**
   * settings.section 的宿主渲染声明式面板：不带 page，宿主在插件授权区下方调 action，
   * 按返回的 `panel`（PanelSpec）用原生控件渲染表单/列表并负责刷新。与 page 互斥。
   */
  panel?: boolean;
  /**
   * 主机后缀匹配（如 bilibili.com / youtube.com）：前端按当前条目 URL 的 host 过滤；
   * 空 = 不限制。只对带 page 的富面板有意义。
   *
   * 契约 v2 §5.4：类型从旧字符串升级为「字符串 | 对象谓词」，旧字符串仍兼容
   * （归一为 `{ hosts: [字符串] }`）。对象谓词优先看 matchSpec。
   */
  match?: string | PluginPanelMatch;
  /** 面板对象匹配谓词（types/feedIds/hosts）；优先级高于 match。后端 json 键 matchSpec */
  matchSpec?: PluginPanelMatch;
  /** 宿主注入：该插件声明的权限（sandbox bridge 靠它放行 network / data 等） */
  permissions?: string[];
  /**
   * 动作级权限要求（契约 v2 §3.4）：由 settings.schema 动作归一写入，
   * invoke 时按命中该贡献的 requirePermissions 做动作级门（feeds:write 等）。
   */
  requirePermissions?: string[];
};

export type PluginViewQuery = {
  /** 限定订阅（后端 []int64；前端一律当字符串用，与 ..PluginSelection.feedIds 同口径） */
  feedIds?: number[];
  /** 限定内容类型（article / picture / notification / social） */
  types?: string[];
  /** 契约 v2 §5.1 视图级主机后缀匹配（如 bilibili.com）；空/缺省 = 不限制 */
  hosts?: string[];
  unread?: boolean;
  starred?: boolean;
  search?: string;
  /** newest | oldest —— 后端 `/api/entries` 只有时间倒序，oldest 由前端把这一页反序 */
  sort?: string;
};

/** 卡片媒体位置与比例（契约 v2 §5.2） */
export type PluginCardMedia = {
  /** top | left（认不出按 top） */
  position?: string;
  /** 16:9 | 1:1 | 4:3（认不出按 16:9） */
  aspect?: string;
};

/** 列表卡片规格（契约 v2 §5.2） */
export type PluginListCard = {
  /** entry | video（认不出按 entry；video-grid = layout:grid + kind:video） */
  kind?: string;
  /** 字段词表，映射 Entry/Video props（title/media/meta/actions…） */
  rows?: string[];
  media?: PluginCardMedia;
  titleLines?: number;
  /** comfortable | compact */
  density?: string;
};

/** 列表排序（契约 v2 §5.2） */
export type PluginListSort = {
  field?: string;
  /** asc | desc（认不出按 desc） */
  dir?: string;
};

/** 列表前端筛选（契约 v2 §5.2） */
export type PluginListFilter = {
  types?: string[];
  feedIds?: number[];
  keyword?: string;
};

/** 列表渲染规格（契约 v2 §5.2） */
export type PluginListSpec = {
  /** list | grid | timeline（认不出按 list） */
  layout?: string;
  card?: PluginListCard;
  /** date | feed | none（认不出按 none） */
  groupBy?: string;
  sort?: PluginListSort;
  filter?: PluginListFilter;
  actions?: string[];
  density?: string;
  toolbar?: string[];
};

/** 详情媒体区（契约 v2 §5.3） */
export type PluginDetailMedia = {
  /** video | image | none（audio/gallery 暂不暴露，未知按 none） */
  type?: string;
  position?: string;
  aspect?: string;
};

/**
 * 详情渲染规格（契约 v2 §5.3）。
 * `panels` 由 PluginPanel 在 `entry.detail.footer` 渲染（`PanelSpec` 列表）；此处保留透传，
 * 避免后端 → 前端往返丢字段。
 */
export type PluginDetailSpec = {
  /** title-meta | hero | minimal（认不出按 minimal） */
  header?: string;
  media?: PluginDetailMedia;
  actions?: string[];
  /** host | plugin */
  mode?: string;
  /** 底部插槽面板（契约 v2 §5.4 PanelSpec 列表）；P4 收敛类型，透传不在此直接渲染 */
  panels?: PluginPanelSpec[];
};

/**
 * 插件注册的一个视图（56-27 后端 / 56-28 前端）。
 *
 * 后端形状见 sdk/plugin/view.go；只含**已启用**插件，
 * 宿主注入 `plugin`，按插件 id 排序。`kind` 的非法值后端已降级成 declarative，
 * 这里仍按字符串收（老前端遇到新 kind 不该炸），渲染前用 `normalizePluginView` 归一。
 */
export type PluginView = {
  plugin: string;
  id: string;
  label: string;
  icon?: string;
  kind: "declarative" | "custom" | string;
  query?: PluginViewQuery;
  /** list | grid | timeline（认不出的按 list 画） */
  layout?: string;
  /** custom 用：插件包内的 iframe 入口（相对 /api/plugins/:id/ui/） */
  entry?: string;
  /** 宿主注入：该插件声明的权限（沙箱 bridge 靠它放行 data / entries:read） */
  permissions?: string[];
  /** ""|reader|external（本棒只按主区域渲染，不外跳） */
  open?: string;
  /** 契约 v2 §5.1 占位：badge|none（P0 冻结、P3 渲染消费） */
  chrome?: string;
  /** 契约 v2 §5.1 占位：preferred/fallback（declarative|sandboxed） */
  render?: { preferred?: string; fallback?: string };
  /** 契约 v2 §5.1 占位：split|pane */
  area?: string;
  /** 契约 v2 §5.2 列表渲染规格（P3 消费；缺省走旧的 layout 字段） */
  list?: PluginListSpec;
  /** 契约 v2 §5.3 详情渲染规格（P3 消费；有它且选中条目时主区域可渲染详情） */
  detail?: PluginDetailSpec;
};

/**
 * 插件请求宿主跳转的目标（与沙箱 bridge `plugin:navigate` 同一套形状）。
 * 三类目标：切插件自己的视图 / 打开条目 / 打开宿主设置弹窗插件标签页；其余键宿主丢弃。
 */
export type PluginNavigateTarget = {
  /** 插件自己注册的视图 id（宿主补 owner 前缀；越权 / 未知视图被忽略） */
  viewId?: string;
  /** 要打开的条目 id */
  entryId?: string;
  /** 为 true 时打开宿主设置弹窗的插件标签页 */
  settings?: boolean;
};

/** 插件动作的返回：给一句提示 + 要刷新哪些 caches */
export type PluginInvokeResult = {
  message?: string;
  level?: "success" | "error" | "info" | string;
  refresh?: string[];
  /** 插件导出的文件（后端字段是 filename；宿主决定落到「设置 → 通用 → 导出目录」，没配就浏览器下载） */
  files?: { filename: string; content: string }[];
  /**
   * 契约 v2 §4.1：结果渲染方式（toast|inline|dialog|qr|preview|review|hostOps|files）。
   * 空 = 旧动作，按 inline + message 兜底。
   */
  kind?: string;
  /** 契约 v2 §4.1：对应 kind 的结构化载荷（结构见 ActionResponse 各分支） */
  payload?: unknown;
  /**
   * 结构化错误码（not_configured / auth_expired / rate_limited / upstream_error）。
   * 缺省 = 旧插件，行为完全不变；认不出的 code 宿主忽略，仍按原 message 展示。
   */
  errorCode?: string;
  /**
   * 可选的宿主跳转目标：声明式动作无需沙箱 iframe，凭回执请求宿主跳转。
   * 形状后端已校过；前端只在共享 navigate 工厂里按既有优先级分流执行。
   */
  navigate?: PluginNavigateTarget;
};

/*
 * 正文装饰（56-22）。后端形状见 `GET /api/entries/:id/decorations` 的
 * `{ decorations: [...] }`：插件在正文上画的一段「行内标记」，例如标注插件高亮的一段原文。
 *
 * `start`/`end` 是**纯文本的 rune 下标**（emoji 算 1 个位置），不是 HTML 字符偏移 ——
 * 前端由 `components/reader/decorations.ts` 落到文本节点上。
 */
export type PluginDecoration = {
  plugin: string;
  id: string;
  start: number;
  end: number;
  /** 语义名，落到 `data-decoration-style`（高亮 / 下划线 / 波浪线由样式表决定） */
  style: string;
  color?: string;
  /** 插件自留的附加信息，原样落到 `data-decoration-data`（JSON） */
  data?: Record<string, string>;
};

/* ============================================================================
 * 契约 v2 §三 settings.schema —— P0 冻结（作者态声明形状）
 *
 * P0 只冻结类型，供 P1 的 SettingsSchemaForm / settings-schema.ts 归一直接消费；
 * 渲染器不在 P0 实现。后端 Go 侧对应 sdk/plugin 的 SchemaGroup / SchemaAction。
 * ========================================================================== */

/** 设置字段类型枚举（契约 v2 §3.2） */
export type SettingsFieldType =
  | "text"
  | "password"
  | "url"
  | "number"
  | "textarea"
  | "switch"
  | "select"
  | "radio"
  | "credential"
  | "action"
  | "label"
  | "divider";

/** 分组布局（§3.2） */
export type SettingsLayout = "stack" | "tabs" | "collapse";

/** 动作视觉风格（§3.2） */
export type SettingsActionStyle = "primary" | "secondary" | "ghost" | "danger";

/** 动作结果渲染方式（§3.2 / §4.1） */
export type SettingsActionResult =
  | "toast"
  | "inline"
  | "dialog"
  | "qr"
  | "preview"
  | "review"
  | "hostOps"
  | "files"
  /**
   * 地址改写 hook（不渲染按钮/结果）：宿主在添加订阅等链路按约定调用，
   * 插件把传入 URL 改写成自有实例地址。详见 docs/plugins/runtime-extensions.md。
   */
  | "urlRewrite";

/** 下拉 / 单选选项 */
export interface SettingsOption {
  value: string;
  label: string;
}

/** 条件显示：字段 key 等于 eq，或命中 in 之一时可见（§3.2） */
export interface SettingsVisibleWhen {
  key: string;
  eq?: string;
  in?: string[];
}

/** 设置字段（归一后的统一形状，覆盖旧 secret / multiline 等语义 + v2 新类型） */
export interface SettingsField {
  type: SettingsFieldType;
  /** 裸键（与后端 value 表键一致） */
  key: string;
  label?: string;
  help?: string;
  placeholder?: string;
  required?: boolean;
  disabled?: boolean;
  /** 条件显示 */
  visibleWhen?: SettingsVisibleWhen;
  /** 缺省值 */
  default?: string | number | boolean;
  /** select / radio 用 */
  options?: SettingsOption[];
  /** password 类：值以掩码回填 */
  secret?: boolean;
  /** textarea */
  multiline?: boolean;
  rows?: number;
  /** number */
  min?: number;
  max?: number;
  step?: number;
  /** credential 类：站点 + 该站点下字段名 */
  site?: string;
  field?: string;
  /**
   * 宿主自动补齐的站点凭证区：该站点的敏感值已由同页面的 password/secret 设置字段负责输入，
   * 这里只显示已保存账号与切换选择，不再重复放第二个粘贴框。
   */
  accountsOnly?: boolean;
}

/** 动作执行前确认（AlertDialog） */
export interface SettingsConfirm {
  title: string;
  body?: string;
  danger?: boolean;
}

/** schema 动作声明（§3.2 / §3.4） */
export interface SettingsAction {
  id: string;
  label?: string;
  icon?: string;
  style?: SettingsActionStyle;
  confirm?: SettingsConfirm;
  fields?: SettingsField[];
  result?: SettingsActionResult;
  /** 动作级权限要求（归一进 PluginContribution.requirePermissions） */
  permissions?: string[];
  /**
   * 仅 `result:"qr"` 的扫码动作使用：宿主轮询的插件动作 id（如 `login.poll`）。
   * 前端只透传、不渲染；后端据此额外编译一条隐藏的 settings.section 贡献用于 invoke 门。
   */
  pollAction?: string;
  /**
   * 动作成功后要清空的站点凭证（站点名，如 `bilibili`）。前端执行成功后会找出本 schema 里
   * `type:"credential" && site===该值` 的字段，以空串调 savePluginCredential，让后端删除该站点凭证。
   */
  clearsCredential?: string;
  /**
   * 该扫码动作登录的站点凭证 key（契约 v2 §4.4 登录动作）。与 `credentialSites`、存储键
   * `site.<site>.<field>` 同口径；宿主收藏页按它把「扫码登录」入口挂到对应来源卡片。
   * 仅对 `result:"qr"` 的动作有意义；留空 = 宿主无法按站点归类，不进登录动作发现清单。
   */
  loginSite?: string;
}

/**
 * 宿主发现到的一个插件扫码登录动作（GET /api/plugins/login-actions 下发）。
 * 站点名原样来自插件声明，宿主不做站点特判；收藏页按 `site` 匹配来源卡片。
 */
export type PluginLoginAction = {
  pluginId: string;
  pluginName: string;
  /** 触发扫码的动作 id（login.start 之类） */
  action: string;
  /** 按钮文案（插件声明，缺省由宿主回落通用「扫码登录」） */
  label?: string;
  /** 登录站点凭证 key（对齐收藏来源 `source` / `site`） */
  site: string;
  /** 轮询动作 id（透传契约 v2 §4.4；弹窗轮询动作以 qr 结果 payload 的 poll.actionId 为准） */
  pollAction?: string;
};

/** 设置分组（§3.2） */
export interface SettingsGroup {
  id: string;
  title: string;
  description?: string;
  layout?: SettingsLayout;
  fields?: SettingsField[];
  actions?: SettingsAction[];
}

/** 设置 schema 顶层（§3.2） */
export interface SettingsSchema {
  version?: number;
  groups: SettingsGroup[];
}

/* ============================================================================
 * 契约 v2 §4.2 动作结果（ActionResponse 联合）—— P0 冻结类型，P1 实现渲染
 * ========================================================================== */

/** 二维码轮询参数（qr 结果用；宿主按它轮询 qr 状态） */
export interface QrPoll {
  actionId: string;
  params?: Record<string, unknown>;
  intervalMs?: number;
}

/** 二维码状态值（契约 v2 §4.4 qr 协议枚举） */
export type QrStatusValue =
  | "loading"
  | "not_scanned"
  | "scanned"
  | "success"
  | "expired"
  | "risk_control"
  | "error";

/**
 * 状态词 → 宿主状态枚举映射（契约 v2 §4.4「按 statusMap 渲染」）。
 * 插件可用自己的状态词（如 `waiting`），这里映射到宿主统一枚举；缺省时宿主直接把原始状态当枚举用。
 */
export type QrStatusMap = Record<string, QrStatusValue>;

/** 插件 QR 风控时声明的内嵌安全验证描述（宿主只当通用代理壳，不认识具体站点）。 */
export interface QrVerifyDescriptor {
  /** 插件负责代理一次验证请求的动作 id */
  actionId: string;
  /** 验证完成后用同一登录会话重新拉起二维码的动作 id */
  resumeActionId?: string;
  /** 传给动作的业务参数（如二维码会话 key） */
  params?: Record<string, unknown>;
  /** 验证页同源站点（如 https://www.zhihu.com） */
  origin: string;
  /** 除 origin 外允许验证页调用的同站子域（如 https://captcha.zhihu.com） */
  allowedOrigins?: string[];
  /** 初始验证页路径（含查询串） */
  entryPath?: string;
  /** 允许代理的路径前缀 */
  allowedPathPrefixes?: string[];
  /** 页面出现这些文案时视为验证完成 */
  successTexts?: string[];
  lang?: string;
}

/**
 * 二维码轮询结果（插件 `login.poll` 动作返回，契约 v2 §4.4）。
 * `status` 是宿主可识别的状态枚举；成功时带 `credentials` 供宿主落库到站点凭证库。
 */
export interface QrPollResult {
  status: QrStatusValue;
  message?: string;
  /** 风控等状态下插件给出的安全验证跳转地址（旧字段；新宿主用 verify 内嵌代理）。 */
  redirect?: string;
  /** 风控时的内嵌安全验证描述：宿主用代理 iframe 完成验证后自动续扫。 */
  verify?: QrVerifyDescriptor;
  credentials?: { site: string; values: Record<string, string> };
}

/** 预览表格一行 */
export interface PreviewRow {
  label: string;
  value?: string;
  before?: string;
  after?: string;
  /** 插件可选的补充说明（如 rsshub 的改写前后整段）；第二列在没有 before/after/value 时展示它。 */
  detail?: string;
}

/** 差异块（preview 里的 diff） */
export interface DiffBlock {
  header?: string;
  lines: { kind: "add" | "del" | "context"; text: string }[];
}

/** 复核行（review 结果）：id 是决策键，逐行 merge/skip 后收集起来回传 */
export interface ReviewRow {
  /** 决策键（回传 decisions[ id ] = merge|skip） */
  id: string;
  label: string;
  /** 附注（如源/目标条目数、星标数等展示信息） */
  detail?: string;
  before?: string;
  after?: string;
  /** 是否默认勾选应用（默认 true） */
  apply?: boolean;
}

/** 宿主受控写操作（hostOps 结果；updateUrl/merge 需 feeds:write） */
export type HostOp =
  | { op: "feed.updateUrl"; feedId: string; url: string }
  | { op: "feed.merge"; sourceFeedId: string; targetFeedId: string };

/** 动作结果联合（§4.2）：宿主按 kind 分派渲染 */
export type ActionResponse = ActionResponseBase &
  (
  | { kind: "toast"; message: string; level?: "success" | "error" | "info" }
  | { kind: "inline"; message: string; level?: "success" | "error" | "info" }
  | { kind: "dialog"; title: string; body: string; danger?: boolean; copy?: string }
  | {
      kind: "pageModal";
      title: string;
      page: string;
      size?: "sm" | "md" | "lg";
      context?: Record<string, unknown>;
    }
  | {
      kind: "qr";
      /** 二维码图片（data URL 或图床 URL）；兼容旧字段 `url`（宿主解析时回退） */
      image: string;
      /** 二维码过期时间（epoch 毫秒，可选；宿主可用于提前停轮询） */
      expiresAt?: number;
      poll: QrPoll;
      statusMap?: QrStatusMap;
      message?: string;
      /** 首屏动作也可直接带安全验证跳转地址。 */
      redirect?: string;
      /** 首屏动作也可直接带内嵌安全验证描述。 */
      verify?: QrVerifyDescriptor;
    }
  | { kind: "preview"; title?: string; rows: PreviewRow[]; diff?: DiffBlock[] }
  | { kind: "review"; title?: string; rows: ReviewRow[]; submitAction?: string | SettingsAction }
  | { kind: "hostOps"; ops?: HostOp[]; ok?: boolean; applied?: number; errors?: string[] }
  | { kind: "files"; files: { filename: string; content: string }[] }
  /**
   * K0 · F1：宿主不认识的结果类型（`kind` 不在白名单里）。
   *
   * 以前这里会降级成「把 payload 的 JSON 原文当 inline 文本吐出来」—— 那等于把插件的
   * 内部结构原样摊给用户看（也可能很长 / 很怪）。现在宿主只说人话：
   * 「插件返回了宿主不认识的结果类型 <kind>」，**不渲染任何插件内容**。
   */
  | { kind: "unknown"; kindName: string }
  );

/** 动作结果各分支共享的可选字段：结构化错误码（认不出 / 缺省 = 不展示引导条）。 */
type ActionResponseBase = { errorCode?: string };

/** 异步任务状态（P4-3）：与后端 sdk/plugin/task.go 状态机一致。 */
export type PluginTaskStatus =
  | "queued"
  | "running"
  | "done"
  | "failed"
  | "cancelled";

/** 一条后台任务的对外状态（P4-3）。 */
export interface PluginTask {
  id: string;
  pluginId: string;
  handler: string;
  status: PluginTaskStatus;
  progress: number;
  output?: unknown;
  error?: string;
  createdAt: string;
  updatedAt: string;
}

/** 一个 Provider 选项（P4-4）。 */
export interface PluginProvider {
  kind: string;
  pluginId: string;
  id: string;
  label: string;
  /** 该 Provider 对应的插件图标地址（来自插件 manifest 自带图标；缺失回落统一默认图标），可选 */
  icon?: string;
  fields?: unknown[];
  caps?: string[];
  order: number;
  selected: boolean;
}
