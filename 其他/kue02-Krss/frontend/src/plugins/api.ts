import { ApiError, request } from "@/api";
import { setPluginCatalogSnapshot } from "./plugin-catalog-store";
import type {
  PluginCompatibility,
  PluginContribution,
  PluginDiagnostics,
  PluginDecoration,
  PluginInvokeResult,
  PluginLoginAction,
  PluginMeta,
  PluginProvider,
  PluginSelection,
  PluginSettings,
  PluginTask,
  PluginView,
} from "./types";
import {
  normalizeAreas,
  normalizeDictionaries,
  type AreaContribution,
  type PluginDictionaries,
} from "./areas";
import {
  normalizeGrants,
  type PluginGrants,
  type PluginGrantsInput,
} from "./grants";

/**
 * 插件 API（55-8）。
 *
 * 约定：所有返回清单的接口都回 `{ plugins: [...] }`，这里统一摊平成数组，
 * 页面拿到新清单直接 setState —— 启停/重扫后不用再补一次 GET。
 */

/**
 * 后端 Go 侧的空 slice 会序列化成 `null`（`sections: null`），
 * 前端一律按「空数组」处理，别让页面里的 `.map/.length` 踩空。
 */
export function normalize(item: PluginMeta): PluginMeta {
  return {
    ...item,
    // 权限词按后端 DeclaresPermission 口径裁剪两侧空白并去重，避免 " credentials " 这类写法前后端判定不一致。
    permissions: item.permissions
      ? Array.from(new Set(item.permissions.map((permission) => permission.trim()).filter(Boolean)))
      : undefined,
    actions: item.actions ?? [],
    sections: item.sections ?? [],
    schema: item.schema ?? item.settings,
    lastError: item.lastError ?? "",
    // 同步源能力声明原样透传（manifest 的 sync 段；旧后端 / 旧插件缺省 undefined）
    sync: item.sync,
    badges: item.badges ?? [],
  };
}

function normalizeList(data: { plugins?: PluginMeta[] | null }): PluginMeta[] {
  return (data.plugins ?? []).map(normalize);
}

export function fetchPlugins(): Promise<PluginMeta[]> {
  return request<{ plugins: PluginMeta[] }>("/api/plugins")
    .then(normalizeList)
    .then((list) => {
      setPluginCatalogSnapshot(list);
      return list;
    });
}

/**
 * 读一个插件的诊断快照（依赖 / 运行态 / 权限 / 存储 / 日志尾部）。
 * 返回体不含设置值与凭证；内置插件也可读（无运行时与日志）。
 */
export function fetchPluginDiagnostics(id: string): Promise<PluginDiagnostics> {
  return request<PluginDiagnostics>(`/api/plugins/${encodeURIComponent(id)}/diagnostics`);
}

export function setPluginEnabled(
  id: string,
  enabled: boolean,
): Promise<PluginMeta[]> {
  return request<{ plugins: PluginMeta[] }>(`/api/plugins/${id}`, {
    method: "PATCH",
    body: JSON.stringify({ enabled }),
  }).then(normalizeList);
}

/**
 * 卸载一个**外部**插件（56-35）：后端归档插件目录并清掉它的设置与数据，
 * 与 PATCH 一样回整份清单，页面拿到新清单直接 setState。
 *
 * 只对外部插件（`transport === "http"`）开放 —— 内置插件编译进二进制，卸载不了。
 * 路径参数 encodeURIComponent：插件 id 来自 manifest 文件名，可能带 `.` / 空格 / 中文。
 */
export function uninstallPlugin(id: string): Promise<PluginMeta[]> {
  return request<{ plugins: PluginMeta[] }>(
    `/api/plugins/${encodeURIComponent(id)}`,
    { method: "DELETE" },
  ).then(normalizeList);
}

/**
 * 上传并安装一个 zip 插件包（设置页「添加插件」）。
 *
 * 表单字段名固定 `file`；与其它清单接口一样回 `{plugins}`，页面直接 setState。
 * 安装后新插件默认停用，需要用户再手动启用（后端安全策略，不在前端绕过）。
 *
 * 本地上传包不经过宿主签名校验，`acknowledgeUnsigned` 表示用户已在确认弹窗里
 * 明确同意「按未签名包信任安装」；缺省 false 时后端会以 400 拒绝。
 */
export function uploadPlugin(
  file: File,
  acknowledgeUnsigned = false,
): Promise<PluginMeta[]> {
  const form = new FormData();
  form.append("file", file);
  form.append("acknowledgeUnsigned", acknowledgeUnsigned ? "true" : "false");
  return request<{ plugins: PluginMeta[] }>("/api/plugins/upload", {
    method: "POST",
    body: form,
  }).then(normalizeList);
}

/** 网络代抓的请求体（对应后端 POST /api/plugins/:id/net 的 body） */
export type PluginNetPayload = {
  url: string;
  method?: string;
  headers?: Record<string, string>;
  body?: string;
  /** 条目所属订阅：后端据此按该订阅生效的代理出网（含「智能」档） */
  feedId?: number;
};

/** 网络代抓的回包：只有 status + content-type + 文本 body */
export type PluginNetResult = {
  status: number;
  headers?: Record<string, string>;
  body?: string;
};

/**
 * 让宿主代抓一个外部 URL（视频评论插件的地基，规格 §2/§3）。
 *
 * 插件在沙箱里不能联网（opaque origin + CSP connect-src 'none'），只能请宿主代抓：
 * 由 bridge 校验 network 权限 + url 后调这个接口，后端再做白名单 + SSRF 拦截 + 超时 + 大小上限。
 * 路径参数 encodeURIComponent：插件 id 可能带 `.` / 空格 / 中文。
 */
export function fetchPluginNet(
  pluginId: string,
  payload: PluginNetPayload,
  timeoutMs?: number,
): Promise<PluginNetResult> {
  return request<PluginNetResult>(
    `/api/plugins/${encodeURIComponent(pluginId)}/net`,
    {
      method: "POST",
      body: JSON.stringify(payload),
      ...(timeoutMs ? { timeoutMs } : {}),
    },
  ).then((data) => data ?? { status: 0 });
}

/** 读插件设置（secret 字段是掩码，不是明文） */
export function fetchPluginSettings(
  id: string,
): Promise<Record<string, string>> {
  return request<PluginSettings>(`/api/plugins/${id}/settings`).then(
    (data) => data.values ?? {},
  );
}

/** 写插件设置（值等于掩码 = 后端保持原值） */
export function savePluginSettings(
  id: string,
  values: Record<string, string>,
): Promise<Record<string, string>> {
  return request<PluginSettings>(`/api/plugins/${id}/settings`, {
    method: "PUT",
    body: JSON.stringify({ values }),
  }).then((data) => data.values ?? {});
}

/**
 * 站点凭证（契约 v2 §1.2）：按「站点」存、跨插件共享，规范键 `site.<site>.credentials`，
 * 值是字段表 `{field: value}`（cookie / token / apiKey 等任意字段名）。
 *
 * 与插件设置（`plugin.<id>.*` 前缀）是两套东西：凭证是站点级的公共资源，
 * 例如某站点的 cookie / apiKey 存进 `site.<site>.credentials`，所有声明了该站点的插件都能读。
 * 读回的是**真值**（不是掩码）—— 插件拿它去请求站点；写只允许写该插件声明的站点。
 */
export type PluginCredentialSites = Record<string, Record<string, string>>;

/** 凭证库里的一个站点账号（不含明文 cookie，账号截图/昵称只用于展示选择）。 */
export interface PluginCredentialAccount {
  site: string;
  id: string;
  label?: string;
  name?: string;
  avatar?: string;
  source?: string;
  primary?: boolean;
  /** 已保存字段的掩码视图（字段名 → ••••••••），仅用于展示，不含明文。 */
  fields?: Record<string, string>;
}

/** 插件可见的凭证完整视图：真值字段 + 该站点已保存账号列表 + 当前插件选择。 */
export interface PluginCredentialsBundle {
  sites: PluginCredentialSites;
  accounts: Record<string, PluginCredentialAccount[]>;
  selection: Record<string, string>;
}

function normalizeCredentialBundle(data: {
  sites?: PluginCredentialSites | null;
  accounts?: Record<string, PluginCredentialAccount[]> | null;
  selection?: Record<string, string> | null;
}): PluginCredentialsBundle {
  const accounts: Record<string, PluginCredentialAccount[]> = {};
  for (const [site, list] of Object.entries(data.accounts ?? {})) {
    accounts[site] = Array.isArray(list) ? list : [];
  }
  const selection: Record<string, string> = {};
  for (const [site, accountId] of Object.entries(data.selection ?? {})) {
    if (typeof accountId === "string" && accountId) selection[site] = accountId;
  }
  return { sites: data.sites ?? {}, accounts, selection };
}

/** 读一个插件可见的站点凭证（含账号列表与选择，设置页/选账号弹层用）。 */
export function fetchPluginCredentialBundle(
  id: string,
): Promise<PluginCredentialsBundle> {
  return request<{
    sites?: PluginCredentialSites | null;
    accounts?: Record<string, PluginCredentialAccount[]> | null;
    selection?: Record<string, string> | null;
  }>(`/api/plugins/${encodeURIComponent(id)}/credentials`).then(normalizeCredentialBundle);
}

/** 读一个插件可见的站点凭证字段真值：`{ sites: { [site]: { [field]: value } } }` */
export function fetchPluginCredentials(
  id: string,
): Promise<PluginCredentialSites> {
  return fetchPluginCredentialBundle(id).then((bundle) => bundle.sites);
}

/**
 * 写一个站点的若干字段（整段覆盖该 site 下给出的字段），回写入后的全量站点表。
 * 宿主的站点凭证 API 只落 `site.<site>.<field>`，与插件设置互不影响。
 */
export function savePluginCredential(
  id: string,
  site: string,
  values: Record<string, string>,
): Promise<PluginCredentialSites> {
  return request<{ sites?: PluginCredentialSites | null }>(
    `/api/plugins/${encodeURIComponent(id)}/credentials`,
    { method: "PUT", body: JSON.stringify({ site, values }) },
  ).then((data) => data.sites ?? {});
}

/** 选择这个插件在某站点使用的凭证库账号（空 accountId = 恢复默认账号），回最新账号/选择。 */
export function savePluginCredentialAccount(
  id: string,
  site: string,
  accountId: string,
): Promise<PluginCredentialsBundle> {
  return request<{
    sites?: PluginCredentialSites | null;
    accounts?: Record<string, PluginCredentialAccount[]> | null;
    selection?: Record<string, string> | null;
  }>(`/api/plugins/${encodeURIComponent(id)}/credential-account`, {
    method: "PUT",
    body: JSON.stringify({ site, accountId }),
  }).then(normalizeCredentialBundle);
}

/** 内嵌登录安全验证会话（短期 token + 代理入口 URL）。 */
export interface PluginLoginVerifySession {
  token: string;
  url: string;
  expiresAt?: string;
}

/** 为一个插件签发内嵌安全验证会话（宿主代理 iframe 用）。 */
export function createPluginLoginVerifySession(
  id: string,
  descriptor: Record<string, unknown>,
): Promise<PluginLoginVerifySession> {
  return request<PluginLoginVerifySession>(
    `/api/plugins/${encodeURIComponent(id)}/login-verify/sessions`,
    { method: "POST", body: JSON.stringify(descriptor) },
  );
}

/** 验证完成后续扫：凭会话 token 用同一登录会话重新拉起二维码（返回插件 qr 首屏结果）。 */
export function resumePluginLoginVerify(
  id: string,
  token: string,
): Promise<PluginInvokeResult> {
  return request<PluginInvokeResult>(
    `/api/plugins/${encodeURIComponent(id)}/login-verify/resume`,
    {
      method: "POST",
      body: JSON.stringify({ token }),
      timeoutMs: PLUGIN_INVOKE_TIMEOUT_MS,
    },
  ).then((data) => data ?? {});
}

/** 让插件动作自己发一次测试（失败会抛 ApiError，页面上给红字） */
export function testPluginAction(id: string, actionId: string): Promise<void> {
  return request<{ status: number }>(
    `/api/plugins/${id}/actions/${actionId}/test`,
    { method: "POST" },
  ).then(() => undefined);
}

/**
 * 重新扫描插件目录（55-7b：外部插件的「安装」= 丢文件夹 + 等轮询，
 * 等不及就点这个 —— 后端 Catalog 链上会 ensureExternal）。
 */
export function rescanPlugins(): Promise<PluginMeta[]> {
  return request<{ plugins: PluginMeta[] }>("/api/plugins/rescan", {
    method: "POST",
  }).then(normalizeList);
}

/**
 * 界面贡献（56-4）：`{ surfaces: Record<Surface, Contribution[]> }`，按挂点分组。
 *
 * 一个插件停用后它的贡献项要从「所有挂点」里消失，所以这张表是全量的 ——
 * 钩子那边一次拉完、按 surface 切片，别让每个挂点各打一次请求。
 * 后端空 slice 同样会序列化成 `null`，这里统一摊成 `{}`。
 */
export function fetchPluginContributions(): Promise<
  Record<string, PluginContribution[]>
> {
  return request<{ surfaces?: Record<string, PluginContribution[]> | null }>(
    "/api/plugins/contributions",
  ).then((data) => data.surfaces ?? {});
}

/**
 * K0 · F1 统一形状的贡献 + 插件字典 + 能力词表：`GET /api/plugins/areas`。
 *
 * 与旧轨 `surfaces` 是两套东西，互不影响：这里只含**已启用、且贡献级
 * `requirePermissions` 已授权**的贡献，插件停用 ⇒ 一条都没有（宿主零残留）。
 * 字典一次拿全语种（pluginId → lang → key → 文案），前端按当前语言取、缺键回落 key 本身。
 * 空切片后端会序列化成 `null`，这里统一摊成 `[]` / `{}`。
 */
export interface PluginAreasResult {
  areas: AreaContribution[];
  dictionaries: PluginDictionaries;
  /** 宿主能力词表（可授予的词），只用于展示。 */
  capabilities: string[];
}

/** 归一一条登录动作：缺省补空串，丢掉 pluginId / action / site 任一缺失的脏行。 */
function normalizeLoginAction(item: Partial<PluginLoginAction>): PluginLoginAction | null {
  const pluginId = String(item.pluginId ?? "");
  const action = String(item.action ?? "");
  const site = String(item.site ?? "");
  if (!pluginId || !action || !site) return null;
  return {
    pluginId,
    pluginName: String(item.pluginName ?? ""),
    action,
    label: item.label ? String(item.label) : undefined,
    site,
    pollAction: item.pollAction ? String(item.pollAction) : undefined,
  };
}

/**
 * 拉取已启用、已授权插件提供的扫码登录动作（收藏页来源登录入口发现用）。
 * 后端只下发 `result=qr` 且声明了 `loginSite` 的动作；读不到（老后端 / 宿主不可用）退回空数组。
 */
export function fetchPluginLoginActions(): Promise<PluginLoginAction[]> {
  return request<{ loginActions?: Array<Partial<PluginLoginAction>> | null }>(
    "/api/plugins/login-actions",
  ).then((data) =>
    (data?.loginActions ?? [])
      .map(normalizeLoginAction)
      .filter((item): item is PluginLoginAction => item !== null),
  );
}

/** 原文站点接管发现的下发形状（GET /api/plugins/original-site）。 */
export interface OriginalSiteMatch {
  matched: boolean;
  pluginId?: string;
}

/**
 * 查询该条目原文是否由已启用插件的 `OriginalSiteRenderer` 接管。
 *
 * 命中 → 前端 iframe 走同源 `/api/entries/:id/original-site`；未命中 / 接口失败 / 未回包 →
 * 回退直接嵌原 URL。宿主零域名硬编码，接哪些站点完全由插件声明决定。
 */
export function fetchOriginalSiteMatch(url: string): Promise<OriginalSiteMatch> {
  const query = new URLSearchParams({ url });
  return request<{ matched?: boolean; pluginId?: string }>(
    `/api/plugins/original-site?${query.toString()}`,
  ).then((data) => ({
    matched: Boolean(data?.matched),
    pluginId: data?.pluginId || undefined,
  }));
}

export function fetchPluginAreas(): Promise<PluginAreasResult> {  return request<{
    areas?: unknown;
    i18n?: unknown;
    capabilities?: unknown;
  }>("/api/plugins/areas").then((data) => ({
    areas: normalizeAreas(data?.areas),
    dictionaries: normalizeDictionaries(data?.i18n),
    capabilities: Array.isArray(data?.capabilities)
      ? data.capabilities.filter((item): item is string => typeof item === "string")
      : [],
  }));
}

/**
 * K0 · F3 一个插件的「声明 vs 已授权」对照：`GET /api/plugins/:id/grants`。
 * 形状见 `./grants.ts`（扁平与嵌套两种都认）。
 */
export function fetchPluginGrants(id: string): Promise<PluginGrants> {
  return request<unknown>(`/api/plugins/${encodeURIComponent(id)}/grants`).then(
    normalizeGrants,
  );
}

/** 整份替换一个插件的授权（只能是声明里有的词 / 域名，否则后端 400）；回写入后的对照。 */
export function savePluginGrants(
  id: string,
  input: PluginGrantsInput,
): Promise<PluginGrants> {
  return request<unknown>(`/api/plugins/${encodeURIComponent(id)}/grants`, {
    method: "PUT",
    body: JSON.stringify(input),
  }).then(normalizeGrants);
}

/**
 * 插件注册的视图（56-27 的后端接口，56-28 的视图切换器用）。
 *
 * `GET /api/plugins/views` 只含**已启用**插件，回 `{views: [...]}`；空时后端给 `[]`，
 * 但 Go 的空 slice 也可能序列化成 `null`（同 contributions），这里统一摊成 `[]`。
 */
export function fetchPluginViews(): Promise<PluginView[]> {
  return request<{ views?: PluginView[] | null }>("/api/plugins/views").then(
    (data) => data.views ?? [],
  );
}

/**
 * 插件动作直调的兜底超时：5 分钟，与后端这条链上每一层同值。
 *
 * 后端这条链上每一层都是 5 分钟：宿主 → 插件动作直调（sdk/plugin 的
 * remoteActionInvokeTimeout）、插件自身 invoke 预算、插件 → 宿主代抓（sdk 的 hostNetTimeout）、
 * 宿主代抓（pluginNetTimeout）。前端不能比它们短：主题商店导入要经宿主代抓下载最多 40MiB 的
 * VSIX，40MiB 按 512KiB/s 的慢链路要 ≈80s，最坏约 2 分钟，取 5 分钟留 2.5× 余量。
 */
export const PLUGIN_INVOKE_TIMEOUT_MS = 300_000;

/**
 * 调用插件动作（56-8）：`POST /api/plugins/:id/actions/:actionId/invoke`。
 *
 * 与 `/test` 的区别：`/test` 是设置页里「发一条测试」、只回状态码；这里带 `surface` +
 * `selection`，插件知道自己是在哪个挂点上、对哪几条条目/订阅被点的，返回值里还可能带
 * 「要刷新的前端缓存」(`refresh`)，由调用方的 hook 统一失效。
 *
 * 路径参数一律 encodeURIComponent：插件 id 来自 manifest 文件名，动作 id 来自插件代码，
 * 都可能带 `.` / 空格 / 中文，不转义会把路径拼断（后端路由按段匹配，断掉就是 404）。
 */
export function invokePluginAction(
  plugin: string,
  action: string,
  body: {
    surface: string;
    selection: PluginSelection;
    config?: Record<string, string>;
    /** settings.schema 动作的字段当前值（v2 §4.1）；宿主原样透传给插件 InvokeRequest.Params */
    params?: Record<string, unknown>;
    /** K0 · F1 数据源输入框的内容；宿主原样透传给插件 InvokeRequest.Query */
    query?: string;
    /** K0 · F1 行内动作被点的那一行 `{key, props}`；宿主原样透传给插件 InvokeRequest.Payload */
    payload?: unknown;
    /** K0 · F1 当前界面语言（zh / en），插件用它给动态文案选字典 */
    lang?: string;
  },
): Promise<PluginInvokeResult> {
  return request<PluginInvokeResult>(
    `/api/plugins/${encodeURIComponent(plugin)}/actions/${encodeURIComponent(action)}/invoke`,
    {
      method: "POST",
      body: JSON.stringify(body),
      timeoutMs: PLUGIN_INVOKE_TIMEOUT_MS,
    },
  ).then((data) => data ?? {});
}

/**
 * 插件专属数据（56-19 的接口，56-25 起由沙箱 bridge 调用）。
 *
 * 形状见后端 `plugin_handler.go` 的 ListPluginData / GetPluginData / PutPluginData：
 * 单键回 `{key, value}`、列举回 `{values: {键: 值}}`、值一律是不透明字符串
 * （插件自己序列化的 JSON，宿主不解析 —— 所以这里也不做 JSON.parse）。
 *
 * 路径参数一律 encodeURIComponent：`collection` 只允许 `[a-z0-9_-]`，但 `key` 可以是
 * 条目 id、URL、带斜杠的路径，不转义会把路径拼断（断掉就是 404 / 打到别的路由）。
 */
export function fetchPluginData(
  pluginId: string,
  collection: string,
  key: string,
): Promise<string> {
  return request<{ key: string; value: string }>(
    `/api/plugins/${encodeURIComponent(pluginId)}/data/${encodeURIComponent(collection)}/${encodeURIComponent(key)}`,
  ).then((data) => data.value ?? "");
}

/** 写插件自己的一个键（同键再写 = 覆盖）；回写入后的值 */
export function putPluginData(
  pluginId: string,
  collection: string,
  key: string,
  value: string,
): Promise<string> {
  return request<{ key: string; value: string }>(
    `/api/plugins/${encodeURIComponent(pluginId)}/data/${encodeURIComponent(collection)}/${encodeURIComponent(key)}`,
    { method: "PUT", body: JSON.stringify({ value }) },
  ).then((data) => data.value ?? value);
}

/** 列一个 collection 的键值（`prefix` 过滤、`limit` 上限 1000，留空用后端缺省） */
export function listPluginData(
  pluginId: string,
  collection: string,
  options: { prefix?: string; limit?: number } = {},
): Promise<Record<string, string>> {
  const query = new URLSearchParams();
  if (options.prefix) query.set("prefix", options.prefix);
  if (options.limit) query.set("limit", String(options.limit));
  const search = query.toString();
  const suffix = search ? `?${search}` : "";
  return request<{ values?: Record<string, string> | null }>(
    `/api/plugins/${encodeURIComponent(pluginId)}/data/${encodeURIComponent(collection)}${suffix}`,
  ).then((data) => data.values ?? {});
}

/** 删一个键（后端 404 说明本来就没有，这里当成功 —— 插件只关心「现在没有了」） */
export function deletePluginData(
  pluginId: string,
  collection: string,
  key: string,
): Promise<void> {
  return request<void>(
    `/api/plugins/${encodeURIComponent(pluginId)}/data/${encodeURIComponent(collection)}/${encodeURIComponent(key)}`,
    { method: "DELETE" },
  )
    .then(() => undefined)
    .catch((error: unknown) => {
      // 404 = 这个键本来就没有；「删掉一个不存在的东西」的目标状态已经达成，不该让插件看到失败
      if (error instanceof ApiError && error.status === 404) return;
      throw error;
    });
}

/**
 * 写条目已读 / 未读状态（沙箱 bridge 通道，后端按 `entries:write` 权限门禁）。
 *
 * 复用宿主既有的插件 token 域写接口（`/host/entries/:id/read`），bridge 只做会话态转发；
 * 后端再查一次插件存在、已启用、`entries:write` 已授权，未授权回 403。
 * 路径参数 encodeURIComponent：条目 id 是 19 位数字串，与既有 data 助手同口径。
 */
export function setPluginEntryRead(
  pluginId: string,
  entryId: string,
  read: boolean,
): Promise<void> {
  return request<void>(
    `/api/plugins/${encodeURIComponent(pluginId)}/host/entries/${encodeURIComponent(entryId)}/read`,
    { method: "POST", body: JSON.stringify({ read }) },
  ).then(() => undefined);
}

/** 写条目星标 / 取消星标（与 setPluginEntryRead 同一道 `entries:write` 门禁）。 */
export function setPluginEntryStarred(
  pluginId: string,
  entryId: string,
  starred: boolean,
): Promise<void> {
  return request<void>(
    `/api/plugins/${encodeURIComponent(pluginId)}/host/entries/${encodeURIComponent(entryId)}/starred`,
    { method: "POST", body: JSON.stringify({ starred }) },
  ).then(() => undefined);
}

/**
 * 某条目身上的正文装饰（56-22）：`{ decorations: [...] }`。
 *
 * 偏移是纯文本的 rune 下标，落到 DOM 上的活由 `components/reader/decorations.ts` 干。
 * 后端 Go 侧空 slice 会序列化成 `null`（没有插件画东西时就是 `{decorations: null}`），
 * 这里统一摊成 `[]` —— 调用方直接交给 `applyDecorations`，不用再判空。
 *
 * 路径参数 encodeURIComponent：条目 id 是 19 位数字串（不转数字，见 `PluginSelection` 的注释），
 * 转义只是照本文件既有做法统一一遍。
 */
export function fetchEntryDecorations(
  entryId: string,
): Promise<PluginDecoration[]> {
  return request<{ decorations?: PluginDecoration[] | null }>(
    `/api/entries/${encodeURIComponent(entryId)}/decorations`,
  ).then((data) => data.decorations ?? []);
}

/**
 * 把插件导出的文件写到「设置 → 通用 → 导出目录」（56-33）。
 *
 * 返回绝对路径；后端没配目录时抛错，调用方据此回落到浏览器下载 ——
 * 「写不写盘」取决于用户环境，前端不该自己拼路径。
 */
export function exportPluginFiles(
  files: { name: string; content: string }[],
): Promise<{ paths: string[] }> {
  return request<{ paths: string[] }>("/api/exports", {
    method: "POST",
    body: JSON.stringify({ files }),
  });
}

/**
 * 插件包里的成员引用：链接指向某个来源 registry 里的插件条目。
 *
 * `url` 形如 `https://.../registry.json#<plugin-id>`；后端解析后把命中的市场条目
 * 附在 `plugin` 上；来源拉取失败 / 未找到时 `plugin` 为 null 并在 `error` 给出原因。
 */
export type MarketBundleMember = {
  /** 成员链接：base registry URL + `#<plugin-id>` 片段 */
  url: string;
  /** 要求的最低插件版本（可选） */
  minVersion?: string;
  /** 后端解析出的市场插件条目；来源不可用 / 未找到时为 null */
  plugin?: MarketPlugin | null;
  /** 该成员来源拉取失败 / 未找到插件的原因（保留占位行） */
  error?: string;
};

/** 市场里的一个条目：插件或插件包（对应后端 GET /api/plugins/market 的 items）。 */
export type MarketPlugin = {
  id: string;
  /** plugin（缺省）/ bundle（插件包）：两者同在发现列表混排 */
  kind?: "plugin" | "bundle";
  /** 插件包成员（仅 kind=bundle）；不含下载地址 / 权限 / 凭证 */
  plugins?: MarketBundleMember[];
  /** 导入的插件包：来源 URL（移除时用；也用于导入包长期记住来源） */
  source?: string;
  /** 导入的插件包（带「导入」标记，可移除） */
  imported?: boolean;
  /** 导入的插件包本次拉取失败的原因（保留占位卡片） */
  error?: string;
  /** 本地已有该插件包的安装记录（与来源解耦，来源失效仍保留） */
  bundleInstalled?: boolean;
  /** 成员插件所属插件包的 id（后端回填；仅展示上下文用） */
  bundleId?: string;
  name: string;
  description: string;
  /** 插件版本；插件包为空 */
  version: string;
  author?: string;
  /** 插件图标名（registry.json 的 icon 字段，如 bell / rss） */
  icon?: string;
  /** 市场图标原始 https 地址（registry.json 的 iconUrl）；未安装时由宿主代理拉取缓存 */
  iconUrl?: string;
  /** 插件主页（registry.json 的 homepage，通常是仓库里的插件目录） */
  homepage?: string;
  /** 插件自身 README 的原始地址（registry.json 的 readmeUrl）；详情弹窗按需拉取 */
  readmeUrl?: string;
  /** README 原文（registry.json 的 readme，Markdown；详情面板渲染） */
  readme?: string;
  /** README 由后端转好的 HTML（goldmark 渲染，前端直接过 parseHtml 消毒） */
  readmeHtml?: string;
  /** 层级：official（官方）/ community（社区）/ local（本机）/ builtin（内置）；未知则前端不显示徽章 */
  tier?: string;
  /** 来源仓库 owner/repo（宿主按来源推导；审核匹配用） */
  repo?: string;
  /** 是否命中官方审核清单（repo + id + 版本同时命中）；仅展示，不构成信任保证 */
  reviewed?: boolean;
  /** 安装确认展示：插件申请的权限（最终以插件包 manifest 为准） */
  permissions?: string[];
  /** 安装确认展示：插件将代抓访问的主机后缀（最终以插件包 manifest 为准） */
  hosts?: string[];
  /** 平台键（linux-amd64 / darwin-arm64 …）→ 下载信息 */
  platforms: Record<string, { url: string; sha256: string; size: number }>;
  /** 当前平台的安装包大小（字节，后端按当前平台取 platforms[platform].size；无包时缺省） */
  size?: number;
  /** 插件构建所用 SDK 版本（缺省 = 旧插件，不校验）；后端安装时校验兼容性 */
  sdkVersion?: string;
  /** 插件要求的最低宿主版本（缺省 = 不限制）；后端安装时校验，低于当前宿主版本会拒绝 */
  minHostVersion?: string;
  /** 相对当前宿主的版本兼容状态（后端算好；旧后端缺省时前端按兼容处理） */
  compatibility?: PluginCompatibility;
  installed: boolean;
  installedVersion?: string;
  updateAvailable: boolean;
};

function normalizeMarketItem(it: MarketPlugin): MarketPlugin {
  return {
    ...it,
    kind: it.kind === "bundle" ? "bundle" : "plugin",
    plugins: Array.isArray(it.plugins)
      ? it.plugins.map((member) => ({
          ...member,
          plugin: member.plugin ? normalizeMarketItem(member.plugin) : null,
        }))
      : [],
    installed: it.installed ?? false,
    updateAvailable: it.updateAvailable ?? false,
    platforms: it.platforms ?? {},
    bundleInstalled: it.bundleInstalled ?? false,
  };
}

function normalizeMarket(data: { plugins?: MarketPlugin[] | null }): MarketPlugin[] {
  return (data.plugins ?? []).map(normalizeMarketItem);
}

/** 官方插件市场清单（带本机安装/更新状态）。 */
export function fetchPluginMarket(): Promise<MarketPlugin[]> {
  return request<{ plugins: MarketPlugin[] }>("/api/plugins/market").then(normalizeMarket);
}

/** 导入一个插件包链接：后端拉取校验并记住该链接，之后市场清单里以 imported 条目返回。 */
export function importPluginBundle(rawUrl: string): Promise<MarketPlugin> {
  return request<{ bundle: MarketPlugin }>("/api/plugins/market/bundles/import", {
    method: "POST",
    body: JSON.stringify({ url: rawUrl.trim() }),
  }).then((data) => normalizeMarketItem(data.bundle));
}

/** 移除导入来源链接（只删记住的来源；已有安装记录的包会保留为本地快照）。 */
export function removeImportedPluginBundle(rawUrl: string): Promise<void> {
  return request<void>(
    `/api/plugins/market/bundles/imported?url=${encodeURIComponent(rawUrl)}`,
    { method: "DELETE" },
  );
}

/** 把插件包加入「已安装」：只写本地安装记录与当前成员快照，不安装插件。 */
export function addInstalledPluginBundle(id: string): Promise<MarketPlugin> {
  return request<{ bundle: MarketPlugin }>("/api/plugins/market/bundles/installed", {
    method: "POST",
    body: JSON.stringify({ id }),
  }).then((data) => normalizeMarketItem(data.bundle));
}

export type BundleMemberFailure = {
  id: string;
  name?: string;
  error: string;
};

export type RemoveInstalledPluginBundleResult = {
  plugins: PluginMeta[];
  failed: BundleMemberFailure[];
};

/** 移除已安装插件包记录；uninstallMembers=true 时一并逐个卸载包内已装成员（单个失败不阻断）。 */
export function removeInstalledPluginBundle(
  id: string,
  uninstallMembers: boolean,
): Promise<RemoveInstalledPluginBundleResult> {
  const params = new URLSearchParams({
    id,
    uninstallMembers: uninstallMembers ? "true" : "false",
  });
  return request<{ plugins?: PluginMeta[] | null; failed?: BundleMemberFailure[] | null }>(
    `/api/plugins/market/bundles/installed?${params.toString()}`,
    { method: "DELETE" },
  ).then((data) => ({
    plugins: normalizeList(data),
    failed: Array.isArray(data.failed) ? data.failed : [],
  }));
}

/** 按插件 README 地址按需拉取（后端转 HTML，只允许 raw.githubusercontent.com）。 */
export function fetchPluginReadme(rawUrl: string): Promise<string> {
  const u = encodeURIComponent(rawUrl);
  return request<{ html: string }>(`/api/plugins/market/readme?url=${u}`).then((r) => r.html ?? "");
}

export interface PluginMirrorSettings {
  enabled: boolean;
  prefixes: string[];
}

/** GitHub 镜像设置：默认开启（内置 gh-proxy.com），前缀可自定义。 */
export function fetchPluginMirrors(): Promise<PluginMirrorSettings> {
  return request<PluginMirrorSettings>("/api/plugins/market/mirrors").then((d) => ({
    enabled: Boolean(d?.enabled),
    prefixes: Array.isArray(d?.prefixes) ? d.prefixes : [],
  }));
}

export function savePluginMirrors(settings: PluginMirrorSettings): Promise<PluginMirrorSettings> {
  return request<PluginMirrorSettings>("/api/plugins/market/mirrors", {
    method: "PUT",
    body: JSON.stringify(settings),
  }).then((d) => ({
    enabled: Boolean(d?.enabled),
    prefixes: Array.isArray(d?.prefixes) ? d.prefixes : [],
  }));
}

/** 在官方市场里按关键字搜索。 */
export function searchPluginMarket(query: string): Promise<MarketPlugin[]> {
  const q = encodeURIComponent(query.trim());
  return request<{ plugins: MarketPlugin[] }>(`/api/plugins/market/search?q=${q}`).then(normalizeMarket);
}

/**
 * 市场安装 / 更新的请求超时：后端定位 registry 最坏约 24s（冷缓存逐候选），
 * 加上下载总预算 50s（见 plugin_market.go 的 pluginDownloadAttemptTimeout / TotalTimeout），
 * 前端给 120s 兜底，确保拿到后端返回的可读失败原因，而不是先被默认 30s 超时掐断。
 */
const MARKET_INSTALL_TIMEOUT_MS = 120_000;

/**
 * 从市场安装（或更新）一个插件：后端下载当前平台包 → 校验 sha256 → 安装。
 * 与上传一样回整份插件清单，页面直接 setState。
 *
 * `source` 为条目所属 registry 地址（链接化成员 / 第三方来源）：非空时后端只拉取该
 * registry 定位条目；缺省保持旧的按 id 安装行为（兼容旧调用 / 测试）。
 */
export function installFromMarket(
  id: string,
  version?: string,
  source?: string,
): Promise<PluginMeta[]> {
  const body: Record<string, string> = { id, version: version ?? "" };
  if (source) body.source = source;
  return request<{ plugins: PluginMeta[] }>("/api/plugins/market/install", {
    method: "POST",
    body: JSON.stringify(body),
    timeoutMs: MARKET_INSTALL_TIMEOUT_MS,
  }).then(normalizeList);
}

// ---- P4-3 异步任务 ----

/** 列一个插件的后台任务（归属插件本人；后端做归属校验）。 */
export function fetchPluginTasks(id: string): Promise<PluginTask[]> {
  return request<{ tasks?: PluginTask[] | null }>(
    `/api/plugins/${encodeURIComponent(id)}/tasks`,
  ).then((data) => data.tasks ?? []);
}

/** 提交一个后台任务，立刻返回初始状态（queued）。 */
export function submitPluginTask(
  id: string,
  handler: string,
  input?: unknown,
): Promise<PluginTask> {
  return request<PluginTask>(`/api/plugins/${encodeURIComponent(id)}/tasks`, {
    method: "POST",
    body: JSON.stringify({ handler, input: input ?? null }),
  });
}

/** 查一个后台任务的状态。 */
export function fetchPluginTask(
  id: string,
  taskId: string,
): Promise<PluginTask> {
  return request<PluginTask>(
    `/api/plugins/${encodeURIComponent(id)}/tasks/${encodeURIComponent(taskId)}`,
  );
}

/** 取消一个后台任务；已终态后端回 409。 */
export function cancelPluginTask(id: string, taskId: string): Promise<void> {
  return request<void>(
    `/api/plugins/${encodeURIComponent(id)}/tasks/${encodeURIComponent(taskId)}/cancel`,
    { method: "POST" },
  );
}

// ---- P4-4 Provider 注册表 ----

/** 列出当前可用 Provider；kind 为空 = 全部。 */
export function fetchProviders(kind?: string): Promise<PluginProvider[]> {
  const query = kind ? `?kind=${encodeURIComponent(kind)}` : "";
  return request<{ providers?: PluginProvider[] | null }>(
    `/api/plugins/providers${query}`,
  ).then((data) => data.providers ?? []);
}

/** 选择某一类生效的 Provider；后端校验它确实存在于当前清单。 */
export function selectProvider(
  kind: string,
  pluginId: string,
  id: string,
): Promise<void> {
  return request<void>(
    `/api/plugins/providers/${encodeURIComponent(kind)}`,
    { method: "PUT", body: JSON.stringify({ pluginId, id }) },
  );
}

/** 清除某一类生效的 Provider（DELETE /api/plugins/providers/:kind）。 */
export function clearPluginProvider(kind: string): Promise<{ cleared: boolean }> {
  return request<{ cleared: boolean }>(
    `/api/plugins/providers/${encodeURIComponent(kind)}`,
    { method: "DELETE" },
  );
}

/** 外部记忆 Provider 的 kind 约定值（与设计 §3 一致）。 */
export const MEMORY_PROVIDER_KIND = "memory";

// ---- 同步源状态（总计划 §2.3 / §2.4） ----

/** `GET /api/sync-source/status` 的回包（后端 nil 安全，缺省给空串 / false）。 */
export interface SyncSourceStatus {
  configured: boolean;
  pluginId: string;
  providerId: string;
  label: string;
  enabled: boolean;
  /** 未配置 / 未启用 / 未授权时后端给出的明确原因；为空 = 无问题 */
  reason: string;
  syncing: boolean;
  lastSyncAt: string;
  lastAttemptAt: string;
  lastError: string;
  lastWarning: string;
  pendingChanges: number;
  /** 最近一次轻量订阅元数据同步的时间戳（ISO 字符串；旧后端缺省空串） */
  lastFeedsSyncAt: string;
}

/** 拉取当前生效同步源的状态（未配置也回 200 结构，前端据此给引导）。 */
export function fetchSyncSourceStatus(): Promise<SyncSourceStatus> {
  return request<SyncSourceStatus>("/api/sync-source/status").then((data) => ({
    configured: Boolean(data?.configured),
    pluginId: data?.pluginId ?? "",
    providerId: data?.providerId ?? "",
    label: data?.label ?? "",
    enabled: Boolean(data?.enabled),
    reason: data?.reason ?? "",
    syncing: Boolean(data?.syncing),
    lastSyncAt: data?.lastSyncAt ?? "",
    lastAttemptAt: data?.lastAttemptAt ?? "",
    lastError: data?.lastError ?? "",
    lastWarning: data?.lastWarning ?? "",
    pendingChanges: Number(data?.pendingChanges ?? 0),
    lastFeedsSyncAt: data?.lastFeedsSyncAt ?? "",
  }));
}

/** 手动触发一轮同步；已在跑时后端回 `{ started: false }`，前端提示正在同步。 */
export function triggerSyncSourceSync(): Promise<{ started: boolean }> {
  return request<{ started: boolean }>("/api/sync-source/sync", {
    method: "POST",
  }).then((data) => ({ started: Boolean(data?.started) }));
}

/**
 * 轻量订阅元数据同步（规则 / 额外字段等托管订阅的附属元数据）。
 *
 * 与整轮 `POST /api/sync-source/sync` 不同：后端在自身短超时（约 8s）内立即返回；
 * 已有整轮 / 转换 / outbox 在跑、刚同步过处于 cooldown、或插件不支持轻量能力时，
 * 后端 200 返回 `synced:false` 与 `reason`（busy / cooldown / unsupported / in_progress …），
 * 这属于正常响应，前端照常刷新本地缓存即可，不要弹错误提示。
 */
export interface SyncSourceFeedsSyncResult {
  synced: boolean;
  lastFeedsSyncAt: string;
  /** 后端给出的未触发 / 跳过原因；空串 = 无 */
  reason: string;
}

/** 轻量元数据同步请求超时：后端自身约 8s 短超时返回，前端兜底取同档，别 1.5s 就 abort。 */
const SYNC_FEEDS_REQUEST_TIMEOUT_MS = 8_000;

/** 触发一次轻量订阅元数据同步（不等整轮同步跑完）。 */
export function triggerSyncSourceFeedsSync(): Promise<SyncSourceFeedsSyncResult> {
  return request<{
    synced?: boolean;
    lastFeedsSyncAt?: string;
    reason?: string;
  }>("/api/sync-source/sync-feeds", {
    method: "POST",
    timeoutMs: SYNC_FEEDS_REQUEST_TIMEOUT_MS,
  }).then((data) => ({
    synced: Boolean(data?.synced),
    lastFeedsSyncAt: data?.lastFeedsSyncAt ?? "",
    reason: data?.reason ?? "",
  }));
}

// ---- 宿主原生同步源订阅转换（单条 / 按插件批量 / 托管计数） ----

/** `GET /api/sync-source/managed-counts`：各同步源插件当前托管的订阅数量。 */
export function fetchSyncSourceManagedCounts(): Promise<Record<string, number>> {
  return request<{ counts?: Record<string, number> | null }>(
    "/api/sync-source/managed-counts",
  ).then((data) => data?.counts ?? {});
}

/** 宿主原生单条转换：把一条同步源托管订阅脱离为本地 RSS（仅本地事务，不改远端）。 */
export function convertFeedToLocal(feedId: string): Promise<void> {
  return request<void>(
    `/api/sync-source/feeds/${encodeURIComponent(feedId)}/convert-to-local`,
    { method: "POST" },
  );
}

export interface ConvertAllToLocalResult {
  pluginId: string;
  converted: number;
  feedIds: string[];
}

/** 宿主原生批量转换：一次事务把某同步源插件托管的全部订阅脱离为本地 RSS。 */
export function convertAllSyncSourceFeedsToLocal(
  pluginId: string,
): Promise<ConvertAllToLocalResult> {
  return request<ConvertAllToLocalResult>(
    `/api/sync-source/plugins/${encodeURIComponent(pluginId)}/convert-all-to-local`,
    { method: "POST" },
  ).then((data) => ({
    pluginId: data?.pluginId ?? pluginId,
    converted: Number(data?.converted ?? 0),
    feedIds: Array.isArray(data?.feedIds) ? data.feedIds : [],
  }));
}

// ---- 插件网络自定义主机（总计划 §2.5） ----

/** `GET /api/plugins/:id/net/hosts` 的回包：声明主机 + 用户显式授权的精确 origin。 */
export interface PluginNetHosts {
  declaredHosts: string[];
  userHosts: string[];
}

function normalizeNetHosts(
  data: Partial<PluginNetHosts> | null | undefined,
): PluginNetHosts {
  return {
    declaredHosts: data?.declaredHosts ?? [],
    userHosts: data?.userHosts ?? [],
  };
}

/** 读取某插件的出网主机授权（声明 + 用户自定义 origin）。 */
export function fetchPluginNetHosts(id: string): Promise<PluginNetHosts> {
  return request<PluginNetHosts>(
    `/api/plugins/${encodeURIComponent(id)}/net/hosts`,
  ).then(normalizeNetHosts);
}

/** 新增一条用户显式授权的精确 origin；校验失败后端 400。 */
export function addPluginNetHost(
  id: string,
  origin: string,
): Promise<PluginNetHosts> {
  return request<PluginNetHosts>(
    `/api/plugins/${encodeURIComponent(id)}/net/hosts`,
    { method: "POST", body: JSON.stringify({ origin }) },
  ).then(normalizeNetHosts);
}

/** 删除一条用户自定义 origin；`?origin=` 走 URL 编码。 */
export function removePluginNetHost(
  id: string,
  origin: string,
): Promise<PluginNetHosts> {
  const query = new URLSearchParams({ origin }).toString();
  return request<PluginNetHosts>(
    `/api/plugins/${encodeURIComponent(id)}/net/hosts?${query}`,
    { method: "DELETE" },
  ).then(normalizeNetHosts);
}
