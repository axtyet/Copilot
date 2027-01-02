/**
 * 沙箱插件的 bridge v2（宿主侧，56-25）。
 *
 * 沙箱 iframe 是 `sandbox="allow-scripts allow-popups allow-popups-to-escape-sandbox"`、**不给** `allow-same-origin`：它的 origin 是 opaque，
 * 拿不到宿主的 DOM / localStorage / cookie，宿主也认不出它的 origin（`event.origin` 恒为 "null"）。
 * 两侧唯一的通道就是 `postMessage` —— 这个文件是宿主那一半：谁能发、发来什么、能不能办、答什么。
 *
 * 协议（`docs/plugins/protocol.md` / 计划 §3.4）：
 *   host→plugin  host:init            {version, pluginId, permissions, locale, theme, entry?, feed?, view?, context?}
 *   host→plugin  host:event           {type:"theme", theme, locale}（换肤/换语言，不重跑首屏）
 *   host→plugin  host:data.result     {id, value?, error?}
 *   host→plugin  host:entries.result  {id, entry?, error?}
 *   host→plugin  host:confirm.result  {id, confirmed}
 *   plugin→host  plugin:ui.close      {}（请求宿主关闭承载页面模态框）
 *   host→plugin  host:net.result      {id, status?, headers?, body?, error?}
 *   host→plugin  host:credentials.result {id, values?, error?}（values 是该 site 的 {field: 真值}）
 *   plugin→host  plugin:loginVerify.createSession {id, descriptor} | plugin:loginVerify.resume {id, token}
 *   host→plugin  host:loginVerify.result {id, session?, result?, error?}
 *   host→plugin  host:export.result   {id, error}（v2 仍不做导出）
 *   host→plugin  host:hostEffects.result {id, result? | input?, error?}（宿主效果 apply/read 回执）
 *   plugin→host  plugin:ready | plugin:data.get|set|list|remove | plugin:settings.get|set
 *                | plugin:credentials.get {id, site} | plugin:credentials.set {id, site, values}
 *                | plugin:entries.get | plugin:entries.query | plugin:entries.setRead | plugin:entries.setStarred
 *                | plugin:ui.toast | plugin:ui.confirm | plugin:ui.close | plugin:navigate
 *                | plugin:net.get | plugin:export | plugin:clipboard.write | plugin:external.open | plugin:file.save
 *                | plugin:hostEffects.apply | plugin:hostEffects.read（宿主效果通用通道）
 *
 * 三条硬规矩：
 *   1. **只认自己那个 iframe**：`event.source === frameWindow`，否则整条丢掉（连回执都不发 ——
 *      回执本身就是「这个窗口存在」的信息泄漏）。
 *   2. **只认 plugin: 前缀**：宿主自己的 host:* 消息从小窗里冒出来一律当冒名顶替。
 *   3. **能力只走 permissions**：数据要 `data`、读条目要 `entries:read`（正文另要 `entries:full`）、
 *      导出要 `export`；没有就回 error，**不去打接口**。
 */

import { getEntry, listEntries, listFeeds, listFolders } from "@/api";
import { showToast } from "@/stores/toast-store";
import type { ContentType, Entry, EntryListParams } from "@/types/api";
import {
  cancelPluginTask,
  createPluginLoginVerifySession,
  deletePluginData,
  fetchPluginCredentialBundle,
  fetchPluginData,
  fetchPluginNet,
  fetchPluginSettings,
  fetchPluginTask,
  fetchPluginTasks,
  listPluginData,
  putPluginData,
  resumePluginLoginVerify,
  savePluginCredential,
  savePluginCredentialAccount,
  savePluginSettings,
  setPluginEntryRead,
  setPluginEntryStarred,
  submitPluginTask,
} from "./api";
import type { PluginCredentialAccount } from "./api";
import { fetchPluginContributions, invokePluginAction } from "./api";
import { getHostEffect, isEffectPermitted, runHostEffects } from "./host-effects";
import {
  matchesPanel,
  normalizeMatch,
  toPanelSpec,
} from "./panelSpec";
import type { PluginPanelEntry } from "./panelSpec";
import { emitPluginSettingsChanged } from "./settingsEvents";

/** 协议版本：宿主与插件对齐用，插件可以据此提示「你的 SDK 太旧」 */
export const BRIDGE_VERSION = 2;

/**
 * 请求超时。插件发来一条请求、宿主这边 10 秒还没办完（后端卡住 / 网络挂住），
 * 就回 `{error:"timeout"}`：沙箱那边至少能收尾、能给用户一句失败，而不是永远转圈。
 */
export const BRIDGE_TIMEOUT_MS = 10_000;

/**
 * 网络代抓的超时：5 分钟，与后端宿主代抓（pluginNetTimeout）同值。
 *
 * 原来的 15s 是按「后端本身给 15s 整体超时」对齐的；后端代抓预算放宽到 5 分钟之后（一次代抓要
 * 下载最多 40MiB，按 512KiB/s 的慢链路要 ≈80s），这里不能比它短，否则「本来能成」的大包会先在
 * 宿主这一侧被判超时。仍然是有界超时：宿主在 5 分钟内没拿到就回 `{error:"timeout"}`。
 */
export const BRIDGE_NET_TIMEOUT_MS = 300_000;

/**
 * 沙箱插件发起动作直调的超时：5 分钟，与 `invokePluginAction` 内部的长预算同值
 * （见 src/plugins/api.ts 的 PLUGIN_INVOKE_TIMEOUT_MS）。动作直调可能带大载荷回来，
 * 外层这圈不能比内层短。
 */
export const BRIDGE_INVOKE_TIMEOUT_MS = 300_000;

/**
 * 抄给插件的主题变量。
 *
 * 只抄「语义色 + 圆角」这一小撮：插件要的是「跟宿主同一个配色」，不是宿主的整套主题系统。
 * 名字取 HeroUI 的真变量（`--background` / `--surface` / `--accent` …，见 `index.css` 的
 * `@theme` 段），另外带 `--card` —— 计划里写的就是这个名字，项目里它是 `--surface` 的别名
 * （`--color-card: var(--surface)`）；取不到就不放进结果，插件那边 `?? fallback` 兜底。
 *
 * 两个别名在 `getThemeVars()` 里补齐（不要让插件直接读宿主原值）：
 * - `--accent` → 暗色下取 `--accent-ink`。宿主的 `--accent` 来自用户在设置里选的原色
 *   （默认 `#000000`），内联写在 `<html>` 上；真正给界面用、暗色下提亮过的是 `.dark body`
 *   上的 `--accent-ink`。插件把 `--accent` 当文字色，直接抄原值就是黑底黑字（issue #9）。
 * - `--card` → 取不到时退回 `--surface`。宿主从未定义 `--card`，插件 `var(--card,#fff)`
 *   于是在暗色里画出白卡片。
 */
export const THEME_VAR_NAMES = [
  "--background",
  "--foreground",
  "--card",
  "--card-foreground",
  "--surface",
  "--surface-foreground",
  "--overlay",
  "--overlay-foreground",
  "--accent",
  "--accent-foreground",
  "--accent-ink",
  "--accent-ink-foreground",
  "--muted",
  "--border",
  "--danger",
  "--radius",
] as const;

/**
 * 从 `<html>` 上读主题变量。
 *
 * 用 `getComputedStyle` 而不是 `element.style`：主题是 CSS 层叠出来的（`data-theme` ×
 * `@theme` 映射 × 用户自定义主题色），内联 style 上只有「用户改过的那几项」。再退一层读内联：
 * jsdom 不跑样式表，测试里 setProperty 的内联值要能读到（生产上这两条顺序不影响结果）。
 */
export function getThemeVars(
  root: HTMLElement | null = typeof document === "undefined"
    ? null
    : document.documentElement,
): Record<string, string> {
  const theme: Record<string, string> = {};
  if (!root) return theme;
  const computed =
    typeof getComputedStyle === "function" ? getComputedStyle(root) : null;
  for (const name of THEME_VAR_NAMES) {
    const value = (
      computed?.getPropertyValue(name) ||
      root.style.getPropertyValue(name) ||
      ""
    ).trim();
    if (value) theme[name] = value;
  }

  // 暗色下 `--accent` 在 `<html>` 上仍是用户选的原色（默认 #000000），真正可读的是提亮过的
  // `--accent-ink`；插件拿 `--accent` 当文字色，所以这里把插件看到的 `--accent` 换成 ink。
  if (theme["--accent-ink"]) theme["--accent"] = theme["--accent-ink"];
  if (theme["--accent-ink-foreground"]) {
    theme["--accent-foreground"] = theme["--accent-ink-foreground"];
  }
  // 宿主没有 `--card`（只用 `--surface`），补上别名；自定义主题若真的定义了 `--card` 则保留原值。
  if (!theme["--card"] && theme["--surface"]) {
    theme["--card"] = theme["--surface"];
  }
  if (!theme["--card-foreground"] && theme["--surface-foreground"]) {
    theme["--card-foreground"] = theme["--surface-foreground"];
  }
  return theme;
}

/** 插件视图（自定义视图在 host:init 里告诉插件「你现在渲染的是哪一个」） */
export type PluginBridgeView = { id: string; title?: string };

/**
 * 宿主给插件的「当前条目」——只给身份。
 *
 * 正文**不在这里**：正文要插件自己 `plugin:entries.get` 并按权限拿，否则「打开一个插件视图」
 * 这个动作本身就成了绕过权限的全文通道。
 */
export type PluginBridgeEntry = {
  id: string;
  title?: string;
  url?: string;
  /** 条目所属订阅：给 plugin:net.get 用它按订阅解析代抓代理（含智能档） */
  feedId?: string;
};

/**
 * 宿主给插件的「当前订阅」（`feed.edit` 弹窗面板上下文）：只给身份。
 *
 * 与 entry 同口径：正文 / 配置细节不在 init 里，插件需要时按权限走 bridge 拉取。
 */
export type PluginBridgeFeed = {
  id: string;
  title?: string;
  url?: string;
  /** 订阅类型（如 rss / atom / json）；宿主原样透传，缺省 = 不下发该字段。 */
  type?: string;
};

/** 插件发来的一条消息（只描述我们读得到的部分） */
type IncomingMessage = {
  type: string;
  id?: string;
  payload?: Record<string, unknown>;
};

export type PluginBridgeOptions = {
  pluginId: string;
  /** 插件在 manifest 里申请的权限（后端 `Meta.Permissions`）；缺省 = 什么都没有 */
  permissions?: readonly string[];
  /**
   * 取「沙箱 iframe 的 contentWindow」。
   *
   * 传函数而不是窗口本身：React 里 iframe 挂载完才有 contentWindow，而 bridge 是在挂载前
   * `useMemo` 出来的；每次真正要发消息时现取，重挂载（换 entry / 换视图）也自然跟上。
   */
  frameWindow: () => Window | null | undefined;
  /** 当前条目身份（可选） */
  entry?: PluginBridgeEntry;
  /** 当前订阅身份（可选，feed.edit 弹窗面板上下文）；只在传入时出现在 host:init */
  feed?: PluginBridgeFeed;
  /** 当前插件视图（可选） */
  view?: PluginBridgeView;
  /** 页面模态框等入口交给页面的通用上下文（可选）：原样经 host:init.context 注入 */
  context?: Record<string, unknown>;
  /** 插件发 `plugin:ui.close` 时回调（页面模态框的取消/完成按钮）；不传 = 忽略 */
  onRequestClose?: () => void;
  /** 语言，缺省 zh（i18n 的 language） */
  locale?: string;
  /** 提示条；缺省用宿主既有的 toast store */
  toast?: (message: string) => void;
  /**
   * 确认框（宿主必须用 HeroUI Modal 画，沙箱里没有 UI 组件）。返回用户是否点了确认；
   * 不传 = 没有确认能力，一律回 false。
   */
  confirm?: (request: { title: string; body?: string }) => Promise<boolean>;
  /**
   * 切视图 / 打开条目 / 打开宿主设置；不传 = 忽略（沙箱不能自己改宿主路由）。
   * `settings: true` 打开宿主设置弹窗（插件标签页）；与 viewId / entryId 互斥，优先级见 handleNavigate。
   */
  navigate?: (target: {
    viewId?: string;
    entryId?: string;
    settings?: boolean;
  }) => void;
  /**
   * 插件调用凭证且站点有多个账号、插件尚未选过账号时，由宿主弹层让用户选择。
   * 返回账号 id；取消返回 null（此时插件拿到 error，不会默默用默认账号）。
   */
  pickCredentialAccount?: (request: {
    pluginId: string;
    site: string;
    accounts: PluginCredentialAccount[];
  }) => Promise<string | null>;
  /** 请求超时（毫秒），缺省 10s */
  timeoutMs?: number;
};

export type PluginBridge = {
  /** iframe onLoad 之后调一次：发 host:init */
  sendInit: () => void;
  /** 宿主换肤/换语言后主动发一次 host:event(type=theme)，插件只更新主题，不重跑首屏 */
  sendTheme: () => void;
  /** `window.addEventListener("message", bridge.handleMessage)` */
  handleMessage: (event: MessageEvent) => void;
  /** 往沙箱发一条消息：初始化用 host:init，换肤/换语言用 host:event */
  post: (type: string, payload: Record<string, unknown>) => void;
  /**
   * 主动推送主题（契约 v2 §6.3）：宿主主题变化时由 SandboxFrame 调，发 `host:theme`。
   * 不传参 = 现读 `<html>` 的 CSS 变量；也可以传入一份显式的 `{变量名:值}` 覆盖。
   */
  pushTheme: (theme?: Record<string, string>) => void;
};

/** 插件请求的 id：协议表把它放在 payload 里，顶层也认（两种写法都见过，别让插件白等） */
function requestIdOf(data: IncomingMessage): string {
  const fromPayload = data.payload?.id;
  if (typeof fromPayload === "string") return fromPayload;
  if (typeof data.id === "string") return data.id;
  return "";
}

function isPluginMessage(data: unknown): data is IncomingMessage {
  if (!data || typeof data !== "object") return false;
  const type = (data as { type?: unknown }).type;
  return typeof type === "string" && type.startsWith("plugin:");
}

function str(value: unknown): string {
  return typeof value === "string" ? value : "";
}

/**
 * 让「办事」与「超时」赛跑，只留一个结果。
 *
 * `Promise.race` 本身不清理输掉那条路的定时器 —— 一次请求就是一个并不必要的 10s 定时器，
 * 插件多问几次就会攒一堆；这里显式 clearTimeout。
 */
async function withTimeout<T>(
  task: Promise<T>,
  timeoutMs: number,
): Promise<{ ok: true; value: T } | { ok: false; error: string }> {
  let timer: ReturnType<typeof setTimeout> | undefined;
  const timeout = new Promise<{ ok: false; error: string }>((resolve) => {
    timer = setTimeout(() => resolve({ ok: false, error: "timeout" }), timeoutMs);
  });
  try {
    return await Promise.race([
      task.then((value) => ({ ok: true as const, value })),
      timeout,
    ]);
  } finally {
    if (timer) clearTimeout(timer);
  }
}

function errorMessage(error: unknown): string {
  return error instanceof Error ? error.message : String(error);
}

/**
 * 网络代抓的 url 必须是 http/https 绝对地址。
 *
 * 只在这里做「形状」校验；白名单 / SSRF / 超时 / 大小上限都在后端 net 端点。
 * 沙箱不能借 net.get 揣任意 scheme（file:、javascript: 等）进来。
 */
function isHttpUrl(value: string): boolean {
  try {
    const parsed = new URL(value);
    return parsed.protocol === "http:" || parsed.protocol === "https:";
  } catch {
    return false;
  }
}

/** 把插件传来的 headers 收成「只留字符串值」的 Record（非对象/非字符串一律丢）。 */
function readHeaders(value: unknown): Record<string, string> | undefined {
  if (!value || typeof value !== "object") return undefined;
  const out: Record<string, string> = {};
  for (const [key, val] of Object.entries(value as Record<string, unknown>)) {
    if (typeof val === "string") out[key] = val;
  }
  return Object.keys(out).length ? out : undefined;
}

/**
 * 宿主效果授权闸的缓存代次：授权被改后（插件页保存 grants / 重扫后重拉贡献）自增一次，
 * 已挂载沙箱页的 bridge 在下次 `plugin:hostEffects.*` 时自动重查 grants，不再沿用旧的允许/拒绝。
 */
let hostEffectGrantEpoch = 0;

export function invalidateHostEffectGrants(): void {
  hostEffectGrantEpoch += 1;
}

/**
 * 建一个宿主侧 bridge。
 *
 * 纯函数 + 闭包，不碰 React 状态：SandboxFrame 只负责把 `contentWindow`、确认框、路由
 * 这三件「宿主才有」的东西接进来，协议本身在 jsdom 里就能整条测（见 `bridge.test.ts`）。
 */
export function createPluginBridge(options: PluginBridgeOptions): PluginBridge {
  const {
    pluginId,
    permissions = [],
    frameWindow,
    entry,
    feed,
    view,
    context,
    onRequestClose,
    locale = "zh",
    toast = showToast,
    confirm,
    navigate,
    pickCredentialAccount,
    timeoutMs = BRIDGE_TIMEOUT_MS,
  } = options;

  const granted = new Set(permissions);
  const can = (permission: string) => granted.has(permission);

  // 授权闸缓存：同一个 bridge 实例内按 capability 只打一次 grants 接口。
  // 滑杆拖动会连续触发 apply，不缓存的话每动一下都 GET /api/plugins/:id/grants。
  // 缓存按在途 Promise 去重：两条消息同 tick 到达时复用同一个查询，而不是各自再打一次。
  const grantCache = new Map<string, { epoch: number; promise: Promise<boolean> }>();
  const bridgeIsPermitted = async (capability: string): Promise<boolean> => {
    const pending = grantCache.get(capability);
    // 授权变更（`refreshPluginAreas` → `invalidateHostEffectGrants`）后旧缓存作废，下次用到重查
    if (pending && pending.epoch === hostEffectGrantEpoch) return pending.promise;
    const promise = isEffectPermitted(pluginId, capability);
    grantCache.set(capability, { epoch: hostEffectGrantEpoch, promise });
    return promise;
  };
  // host:init 只发一次：iframe onLoad 和插件 plugin:ready 都可能触发，
  // 重复 init 会让插件把首屏加载跑两遍（曾导致评论设置行渲染两次）。
  let initSent = false;

  function post(type: string, payload: Record<string, unknown>): void {
    const target = frameWindow();
    // 沙箱 origin 是 opaque，没法指定具体 origin；发给「这一个是哪个窗口」由我们持有，
    // 也不是广播（不是 window.parent / top），所以 "*" 在这里只意味着「不校验源」。
    target?.postMessage({ type, payload }, "*");
  }

  function sendInit(): void {
    if (initSent) return;
    initSent = true;
    post("host:init", {
      version: BRIDGE_VERSION,
      pluginId,
      permissions: [...granted],
      locale,
      theme: getThemeVars(),
      // 宿主站点源（origin）：插件据此拼自己需要的绝对地址；非浏览器环境（SSR/测试）回落空串
      baseUrl: typeof window !== "undefined" ? window.location.origin : "",
      ...(entry ? { entry } : {}),
      ...(feed ? { feed } : {}),
      ...(view ? { view } : {}),
      ...(context ? { context } : {}),
    });
  }

  /**
   * 主题/语言变化走 `host:event`，不走重发 `host:init`：init 里带着 entry/权限，插件收到
   * 会再跑一遍首屏（历史上就重复渲染过评论设置行）。host:event 只带变化项，插件只重上色。
   */
  function sendTheme(): void {
    post("host:event", { type: "theme", theme: getThemeVars(), locale });
  }

  /** 数据类请求：先看权限，再打接口，最后统一回 host:data.result */
  async function handleData(
    action: "get" | "set" | "list" | "remove",
    payload: Record<string, unknown>,
    id: string,
  ): Promise<void> {
    const reply = (body: { value?: unknown; error?: string }) =>
      post("host:data.result", { id, ...body });

    if (!can("data")) {
      reply({ error: "permission denied: data" });
      return;
    }
    const collection = str(payload.collection);
    if (!collection) {
      reply({ error: "collection is required" });
      return;
    }
    const key = str(payload.key);

    try {
      const outcome = await withTimeout(
        (async () => {
          switch (action) {
            case "get":
              if (!key) throw new Error("key is required");
              return fetchPluginData(pluginId, collection, key);
            case "set":
              if (!key) throw new Error("key is required");
              // 值是不透明字符串：插件自己序列化，宿主一个字节都不改
              return putPluginData(pluginId, collection, key, str(payload.value));
            case "list":
              return listPluginData(pluginId, collection, {
                prefix: str(payload.prefix) || undefined,
              });
            case "remove":
              if (!key) throw new Error("key is required");
              await deletePluginData(pluginId, collection, key);
              return true;
          }
        })(),
        timeoutMs,
      );
      if (outcome.ok) reply({ value: outcome.value });
      else reply({ error: outcome.error });
    } catch (error) {
      reply({ error: errorMessage(error) });
    }
  }

  /**
   * 读一条条目。
   *
   * `entries:read` 给身份与元信息；正文（`content` / `readableContent`）只有 `entries:full`
   * 才给 —— 与后端 `service.Invoke` 的裁剪口径一致（那两个字段抹掉、别的字段不动），
   * 免得「同一个权限在两条路径上意思不同」。
   */
  async function handleEntriesGet(
    payload: Record<string, unknown>,
    id: string,
  ): Promise<void> {
    const reply = (body: { entry?: Partial<Entry>; error?: string }) =>
      post("host:entries.result", { id, ...body });

    if (!can("entries:read") && !can("entries:full")) {
      reply({ error: "permission denied: entries:read" });
      return;
    }
    const entryId = str(payload.entryId) || str(payload.id);
    if (!entryId) {
      reply({ error: "entryId is required" });
      return;
    }

    try {
      const outcome = await withTimeout(getEntry(entryId), timeoutMs);
      if (!outcome.ok) {
        reply({ error: outcome.error });
        return;
      }
      const found = outcome.value;
      if (!can("entries:full")) {
        // 抹掉正文两个字段，其余元信息照给（与后端 service.Invoke 的裁剪同口径）
        const rest: Partial<Entry> = { ...found };
        delete rest.content;
        delete rest.readableContent;
        reply({ entry: rest });
        return;
      }
      reply({ entry: found });
    } catch (error) {
      reply({ error: errorMessage(error) });
    }
  }

  /**
   * 网络代抓（规格 §2）：插件在沙箱里不能联网，请宿主代抓。
   *
   * 三道门：权限 `network`（没有就回 error，**不打后端、不发外网**）→ url 必须是 http/https
   * 绝对地址 → 调后端 `POST /api/plugins/:id/net`（白名单 / SSRF / 超时 / 大小都在后端）。
   * 回执统一走 `host:net.result`：成功 `{status, headers, body}`、失败 `{error}`。
   */
  async function handleNet(
    payload: Record<string, unknown>,
    id: string,
  ): Promise<void> {
    const reply = (body: {
      status?: number;
      headers?: Record<string, string>;
      body?: string;
      error?: string;
    }) => post("host:net.result", { id, ...body });

    if (!can("network")) {
      reply({ error: "permission denied: network" });
      return;
    }
    const url = str(payload.url);
    if (!isHttpUrl(url)) {
      reply({ error: "invalid url: only absolute http/https url is allowed" });
      return;
    }
    const method = (str(payload.method).toUpperCase() || "GET") as string;
    if (method !== "GET" && method !== "POST") {
      reply({ error: "invalid method: only GET or POST is allowed" });
      return;
    }
    const headers = readHeaders(payload.headers);
    const body = str(payload.body);

    try {
      const outcome = await withTimeout(
        fetchPluginNet(pluginId, {
          url,
          method,
          headers,
          body: body || undefined,
          ...(entry?.feedId && Number(entry.feedId) > 0
            ? { feedId: Number(entry.feedId) }
            : {}),
        }, BRIDGE_NET_TIMEOUT_MS),
        BRIDGE_NET_TIMEOUT_MS,
      );
      if (!outcome.ok) {
        reply({ error: outcome.error });
        return;
      }
      const result = outcome.value;
      reply({
        status: result.status,
        headers: result.headers ?? {},
        body: result.body ?? "",
      });
    } catch (error) {
      reply({ error: errorMessage(error) });
    }
  }

  async function handleConfirm(
    payload: Record<string, unknown>,
    id: string,
  ): Promise<void> {
    const title = str(payload.title);
    if (!confirm) {
      post("host:confirm.result", { id, confirmed: false });
      return;
    }
    try {
      const outcome = await withTimeout(
        confirm({ title, body: str(payload.body) || undefined }),
        timeoutMs,
      );
      post("host:confirm.result", {
        id,
        confirmed: outcome.ok ? outcome.value : false,
        ...(outcome.ok ? {} : { error: outcome.error }),
      });
    } catch (error) {
      post("host:confirm.result", { id, confirmed: false, error: errorMessage(error) });
    }
  }

  /**
   * 导航：只允许「切视图」「打开条目」「打开宿主设置」三种，其余键一律丢掉。
   * 沙箱能改的只有宿主的选中态 / 设置弹窗开关，不能借 navigate 揣一个任意 URL 进来。
   * 优先级：viewId → entryId → settings；同一请求里给多个键时只认最先命中的那个。
   */
  function handleNavigate(payload: Record<string, unknown>): void {
    if (!navigate) return;
    const viewId = str(payload.viewId);
    const entryId = str(payload.entryId);
    if (viewId) navigate({ viewId });
    else if (entryId) navigate({ entryId });
    else if (payload.settings === true) navigate({ settings: true });
  }

  /**
   * 写条目状态（已读 / 星标，`plugin:entries.setRead` / `plugin:entries.setStarred`）。
   *
   * 复用宿主既有的插件 token 域写接口，权限门 `entries:write`（未声明 / 未授权回
   * `permission denied: entries:write`，不去打接口）。条目 id 只从 `entryId` 取：
   * `payload.id` 是请求回执 id，绝不能当条目 id 兜底（与 panels.list 同口径）。
   * 回执走 `host:data.result`（与 clipboard.write / file.save 同一条既有通道）。
   */
  async function handleEntryState(
    action: "read" | "starred",
    payload: Record<string, unknown>,
    id: string,
  ): Promise<void> {
    const reply = (body: { value?: unknown; error?: string }) =>
      post("host:data.result", { id, ...body });

    if (!can("entries:write")) {
      reply({ error: "permission denied: entries:write" });
      return;
    }
    const entryId = str(payload.entryId);
    if (!entryId) {
      reply({ error: "entryId is required" });
      return;
    }
    const raw = action === "read" ? payload.read : payload.starred;
    const value = typeof raw === "boolean" ? raw : raw === "true";
    try {
      const outcome = await withTimeout(
        action === "read"
          ? setPluginEntryRead(pluginId, entryId, value)
          : setPluginEntryStarred(pluginId, entryId, value),
        timeoutMs,
      );
      if (!outcome.ok) {
        reply({ error: outcome.error });
        return;
      }
      reply({ value: true });
    } catch (error) {
      reply({ error: errorMessage(error) });
    }
  }

  /** 文本写剪贴板（plugin:clipboard.write）：最多 1 MiB；navigator.clipboard 被拒时用 execCommand 回退。 */
  async function handleClipboardWrite(
    payload: Record<string, unknown>,
    id: string,
  ): Promise<void> {
    const reply = (body: { value?: unknown; error?: string }) =>
      post("host:data.result", { id, ...body });
    const text = typeof payload.text === "string" ? payload.text : "";
    if (text.length > 1024 * 1024) {
      reply({ error: "text too large (max 1 MiB)" });
      return;
    }
    try {
      if (typeof navigator !== "undefined" && navigator.clipboard?.writeText) {
        try {
          await navigator.clipboard.writeText(text);
          reply({ value: true });
          return;
        } catch {
          // 权限被拒 / 非安全上下文：落到下面的 execCommand 回退
        }
      }
      if (typeof document === "undefined") throw new Error("clipboard is not available");
      // 回退用临时 textarea 会抢焦点：记下原焦点并在 finally 恢复，避免破坏插件/设置弹窗焦点陷阱。
      const previousFocus =
        document.activeElement instanceof HTMLElement ? document.activeElement : null;
      const area = document.createElement("textarea");
      let copied = false;
      try {
        area.value = text;
        area.setAttribute("readonly", "");
        area.style.position = "fixed";
        area.style.top = "-1000px";
        area.style.opacity = "0";
        document.body.appendChild(area);
        area.select();
        copied = typeof document.execCommand === "function" && document.execCommand("copy");
      } finally {
        area.remove();
        previousFocus?.focus({ preventScroll: true });
      }
      if (!copied) throw new Error("clipboard write was rejected");
      reply({ value: true });
    } catch (error) {
      reply({ error: errorMessage(error) });
    }
  }

  /** 系统浏览器打开外链（plugin:external.open）：只认 http/https，noopener,noreferrer。 */
  function handleExternalOpen(payload: Record<string, unknown>, id: string): void {
    const reply = (body: { value?: unknown; error?: string }) =>
      post("host:data.result", { id, ...body });
    const raw = str(payload.url);
    if (!isHttpUrl(raw)) {
      reply({ error: "invalid url: only absolute http/https url is allowed" });
      return;
    }
    try {
      // 规范：带 noopener 时 window.open 无论成功与否都返回 null，不能拿返回值判断是否被拦截
      // （现代浏览器一律返回 null）。这里只负责发起打开，拦截与否交给浏览器 UI；
      // 抛异常（如环境不支持）才回错误。
      if (typeof window !== "undefined") {
        window.open(raw, "_blank", "noopener,noreferrer");
      }
      reply({ value: true });
    } catch (error) {
      reply({ error: errorMessage(error) });
    }
  }

  /** 文本存文件（plugin:file.save）：Blob 下载；文件名清洗限长 200，内容上限 10 MiB。 */
  function handleFileSave(payload: Record<string, unknown>, id: string): void {
    const reply = (body: { value?: unknown; error?: string }) =>
      post("host:data.result", { id, ...body });
    const rawName = typeof payload.filename === "string" ? payload.filename : "";
    const base = (rawName.split(/[\\/]/).pop() ?? "").trim();
    // eslint-disable-next-line no-control-regex
    const cleaned = base.replace(/[\u0000-\u001f\u007f<>:"|?*]/g, "_").replace(/^\.+/, "");
    const filename = cleaned.slice(0, 200) || "download.txt";
    const content = typeof payload.content === "string" ? payload.content : "";
    const rawMime = typeof payload.mime === "string" ? payload.mime.trim() : "";
    const mime = /^[A-Za-z0-9!#$&^_.+-]+\/[A-Za-z0-9!#$&^_.+-]+(?:\s*;.*)?$/.test(rawMime)
      ? rawMime
      : "text/plain;charset=utf-8";
    try {
      const blob = new Blob([content], { type: mime });
      if (blob.size > 10 * 1024 * 1024) {
        reply({ error: "file too large (max 10 MiB)" });
        return;
      }
      if (typeof document === "undefined" || typeof URL === "undefined" || !URL.createObjectURL) {
        throw new Error("file download is not available");
      }
      const href = URL.createObjectURL(blob);
      const link = document.createElement("a");
      link.href = href;
      link.download = filename;
      link.rel = "noopener";
      link.style.display = "none";
      document.body.appendChild(link);
      link.click();
      document.body.removeChild(link);
      setTimeout(() => URL.revokeObjectURL(href), 0);
      reply({ value: true });
    } catch (error) {
      reply({ error: errorMessage(error) });
    }
  }

  /**
   * 插件读写自己的设置（plugin:settings.get/set）。
   *
   * 只能动**自己的**键：pluginId 是桥闭包里宿主给定的，插件传不进来；
   * 没有 `settings` 权限一律回 error，不去打接口。设置值全部是字符串。
   */
  async function handleSettings(
    action: "get" | "set",
    payload: Record<string, unknown>,
    id: string,
  ): Promise<void> {
    if (!can("settings")) {
      post("host:settings.result", {
        id,
        error: "permission denied: settings",
      });
      return;
    }
    try {
      const outcome = await withTimeout(
        action === "get"
          ? fetchPluginSettings(pluginId)
          : savePluginSettings(pluginId, {
              [str(payload.key)]: str(payload.value),
            }),
        timeoutMs,
      );
      if (!outcome.ok) {
        post("host:settings.result", { id, error: outcome.error });
        return;
      }
      post("host:settings.result", { id, values: outcome.value });
      // 保存成功后广播一次通用「设置变更」事件：需要跟随变化的宿主模块（如播放器换 Cookie）
      // 自己订阅并按 keys 判断，宿主不再认识具体插件 id（旧逻辑写死 bilicomments 后整页刷新）。
      if (action === "set") {
        emitPluginSettingsChanged({
          pluginId,
          keys: [str(payload.key)],
        });
      }
    } catch (error) {
      post("host:settings.result", { id, error: errorMessage(error) });
    }
  }

  /**
   * 后台任务通道（plugin:tasks.submit/get/cancel/list）。
   *
   * 复用宿主既有的插件任务接口（/api/plugins/:id/tasks），归属校验、状态轮询、错误透传都在后端；
   * bridge 只把沙箱侧调用转成一次带插件令牌的请求。任务处理器由插件在 manifest / 代码里声明，
   * 桥闭包里的 pluginId 宿主给定，插件传不进来。
   * 消息形状：plugin→host `plugin:tasks.<action> {id, handler?, taskId?, input?}`；
   * host→plugin `host:tasks.result {id, task? | tasks?, error?}`。
   */
  async function handleTasks(
    action: "submit" | "get" | "cancel" | "list",
    payload: Record<string, unknown>,
    id: string,
  ): Promise<void> {
    const reply = (body: Record<string, unknown>): void =>
      post("host:tasks.result", { id, ...body });
    try {
      if (action === "list") {
        const outcome = await withTimeout(fetchPluginTasks(pluginId), timeoutMs);
        if (!outcome.ok) {
          reply({ error: outcome.error });
          return;
        }
        reply({ tasks: outcome.value ?? [] });
        return;
      }
      const taskId = str(payload.taskId);
      if (action !== "submit" && !taskId) {
        reply({ error: "taskId is required" });
        return;
      }
      if (action === "submit") {
        const handler = str(payload.handler);
        if (!handler) {
          reply({ error: "handler is required" });
          return;
        }
        const outcome = await withTimeout(
          submitPluginTask(pluginId, handler, payload.input ?? null),
          timeoutMs,
        );
        if (!outcome.ok) {
          reply({ error: outcome.error });
          return;
        }
        reply({ task: outcome.value });
        return;
      }
      if (action === "cancel") {
        const outcome = await withTimeout(cancelPluginTask(pluginId, taskId), timeoutMs);
        if (!outcome.ok) {
          reply({ error: outcome.error });
          return;
        }
        reply({ task: { id: taskId, status: "cancelled" } });
        return;
      }
      const outcome = await withTimeout(fetchPluginTask(pluginId, taskId), timeoutMs);
      if (!outcome.ok) {
        reply({ error: outcome.error });
        return;
      }
      reply({ task: outcome.value });
    } catch (error) {
      reply({ error: errorMessage(error) });
    }
  }

  /**
   * 站点凭证读写（plugin:credentials.get/set）。
   *
   * 凭证按「站点」存、跨插件共享（契约 v2 §1.2）：插件读自己声明的站点拿到真值去请求站点；
   * 写只落在 `site.<site>.<field>`，宿主只允许写该插件 manifest.CredentialSites 声明的站点。
   * 凭证能力现在要插件声明 `credentials` 权限（旧 settings 权限不再放行），没有就回 error、不打接口。
   * 读时若该站点在凭证库里有多个账号、插件尚未选过账号，先通过宿主选账号弹层选一个并持久化，
   * 再返回所选账号对应的凭证真值。
   * 消息形状（与后端 / SDK owner 对齐，勿改）：
   *   plugin→host `plugin:credentials.get {id, site}` / `plugin:credentials.set {id, site, values}`；
   *   host→plugin `host:credentials.result {id, values}`（values 为该 site 的 `{field: 真值}`），失败 `{id, error}`。
   */
  async function handleCredentials(
    action: "get" | "set",
    payload: Record<string, unknown>,
    id: string,
  ): Promise<void> {
    const reply = (body: {
      values?: Record<string, string>;
      error?: string;
    }) => post("host:credentials.result", { id, ...body });

    if (!can("credentials")) {
      reply({ error: "permission denied: credentials" });
      return;
    }
    // 契约 v2 §6.5：site 必须是非空字符串（数字/对象一律拒绝，不 trim 出空串再当站点用）
    const site = typeof payload.site === "string" ? payload.site.trim() : "";
    if (!site) {
      reply({ error: "site is required" });
      return;
    }
    try {
      if (action === "get") {
        const first = await withTimeout(
          fetchPluginCredentialBundle(pluginId),
          timeoutMs,
        );
        if (!first.ok) {
          reply({ error: first.error });
          return;
        }
        let bundle = first.value;
        const accounts = bundle.accounts[site] ?? [];
        const selected = bundle.selection[site] ?? "";
        if (accounts.length > 1 && !selected && pickCredentialAccount) {
          const picked = await withTimeout(
            pickCredentialAccount({ pluginId, site, accounts }),
            BRIDGE_NET_TIMEOUT_MS,
          );
          if (!picked.ok) {
            reply({ error: picked.error });
            return;
          }
          if (!picked.value) {
            reply({ error: "credential selection cancelled" });
            return;
          }
          const saved = await withTimeout(
            savePluginCredentialAccount(pluginId, site, picked.value),
            timeoutMs,
          );
          if (!saved.ok) {
            reply({ error: saved.error });
            return;
          }
          bundle = saved.value;
        }
        reply({ values: bundle.sites[site] ?? {} });
        return;
      }
      const values: Record<string, string> = {};
      const raw = payload.values;
      if (!raw || typeof raw !== "object" || Array.isArray(raw)) {
        reply({ error: "values is required" });
        return;
      }
      for (const [key, value] of Object.entries(raw as Record<string, unknown>)) {
        if (typeof value === "string") values[key] = value;
      }
      const sites = await withTimeout(
        savePluginCredential(pluginId, site, values),
        timeoutMs,
      );
      if (!sites.ok) {
        reply({ error: sites.error });
        return;
      }
      reply({ values: sites.value[site] ?? {} });
      emitPluginSettingsChanged({
        pluginId,
        keys: Object.keys(values).map((field) => `site.${site}.${field}`),
      });
    } catch (error) {
      reply({ error: errorMessage(error) });
    }
  }

  /**
   * 内嵌登录安全验证（plugin:loginVerify.createSession/resume）：凭证能力的延伸。
   * 创建短期代理会话交还插件让弹窗内嵌 iframe 加载；验证通过后续扫拿到新二维码。
   * 两件事都要 `credentials` 权限，没有就回 error、不打接口。
   */
  async function handleLoginVerify(
    action: "createSession" | "resume",
    payload: Record<string, unknown>,
    id: string,
  ): Promise<void> {
    const reply = (body: { session?: unknown; result?: unknown; error?: string }) =>
      post("host:loginVerify.result", { id, ...body });
    if (!can("credentials")) {
      reply({ error: "permission denied: credentials" });
      return;
    }
    try {
      if (action === "createSession") {
        const descriptor = payload.descriptor;
        if (!descriptor || typeof descriptor !== "object" || Array.isArray(descriptor)) {
          reply({ error: "descriptor is required" });
          return;
        }
        const outcome = await withTimeout(
          createPluginLoginVerifySession(pluginId, {
            ...(descriptor as Record<string, unknown>),
            lang: locale === "en" ? "en" : "zh",
          }),
          timeoutMs,
        );
        if (!outcome.ok) {
          reply({ error: outcome.error });
          return;
        }
        reply({ session: outcome.value });
        return;
      }
      const token = str(payload.token);
      if (!token) {
        reply({ error: "token is required" });
        return;
      }
      const outcome = await withTimeout(
        resumePluginLoginVerify(pluginId, token),
        BRIDGE_INVOKE_TIMEOUT_MS,
      );
      if (!outcome.ok) {
        reply({ error: outcome.error });
        return;
      }
      reply({ result: outcome.value });
    } catch (error) {
      reply({ error: errorMessage(error) });
    }
  }

  /** 条目查询的过滤条件（契约 v2 §6.5，宽进严出：认不出的键/值一律丢弃，不报错） */
  type EntryFilter = {
    types?: string[];
    feedIds?: number[];
    unread?: boolean;
    starred?: boolean;
    search?: string;
    sort?: "newest" | "oldest";
  };

  function normalizeEntryFilter(value: unknown): EntryFilter {
    const raw =
      value && typeof value === "object" && !Array.isArray(value)
        ? (value as Record<string, unknown>)
        : {};
    const out: EntryFilter = {};
    if (Array.isArray(raw.types)) {
      const types = raw.types
        .filter((entry): entry is string => typeof entry === "string")
        .map((entry) => entry.trim())
        .filter(Boolean);
      if (types.length) out.types = types;
    }
    if (Array.isArray(raw.feedIds)) {
      const ids: number[] = [];
      for (const entry of raw.feedIds) {
        const n = typeof entry === "number" ? entry : Number(entry);
        if (Number.isFinite(n) && Number.isInteger(n) && n > 0) ids.push(n);
      }
      if (ids.length) out.feedIds = ids;
    }
    if (typeof raw.unread === "boolean") out.unread = raw.unread;
    if (typeof raw.starred === "boolean") out.starred = raw.starred;
    if (typeof raw.search === "string" && raw.search.trim()) {
      out.search = raw.search.trim();
    }
    if (raw.sort === "newest" || raw.sort === "oldest") out.sort = raw.sort;
    return out;
  }

  /** 整数夹取：非数字 / NaN 用 fallback，越界夹到 [min,max] */
  function clampInt(value: unknown, min: number, max: number, fallback: number): number {
    const n = typeof value === "number" ? value : Number(value);
    if (!Number.isFinite(n)) return fallback;
    const i = Math.trunc(n);
    if (i < min) return min;
    if (i > max) return max;
    return i;
  }

  /** 把一条 Entry 投影成「只含身份与展示字段」的白名单对象（正文绝不下发）。 */
  function projectEntry(entry: Entry): Record<string, unknown> {
    const out: Record<string, unknown> = {
      id: entry.id,
      title: entry.title ?? "",
      url: entry.url ?? "",
      read: entry.read,
      starred: entry.starred,
    };
    if (entry.feedId) out.feedId = entry.feedId;
    if (entry.contentType) out.contentType = entry.contentType;
    const date = entry.publishedAt ?? entry.createdAt;
    if (date) out.date = date;
    if (entry.author) out.author = entry.author;
    const summary = (entry as Entry & { summary?: string }).summary;
    if (summary) out.summary = summary;
    if (entry.thumbnailUrl) out.thumbnailUrl = entry.thumbnailUrl;
    return out;
  }

  /**
   * 查一批条目（plugin:entries.query，契约 v2 §6.5）。
   *
   * 只回身份与展示字段（`{id,title,url,read,starred,feedId?,contentType?,date?,author?,summary?,thumbnailUrl?}`），
   * **绝不下发正文** —— 正文要插件按 entries:full 单独走 plugin:entries.get。
   * filter 宽进严出：feedIds 数字非法丢弃、types 只留字符串、limit 1..100、offset>=0。
   */
  async function handleEntriesQuery(
    payload: Record<string, unknown>,
    id: string,
  ): Promise<void> {
    const reply = (body: { entries?: unknown[]; error?: string }) =>
      post("host:entries.query.result", { id, ...body });

    if (!can("entries:read") && !can("entries:full")) {
      reply({ error: "permission denied: entries:read" });
      return;
    }
    const filter = normalizeEntryFilter(payload.filter);
    const limit = clampInt(payload.limit, 1, 100, 30);
    const offset = clampInt(payload.offset, 0, Number.MAX_SAFE_INTEGER, 0);

    try {
      const params: EntryListParams = { limit, offset };
      // 单值维度下推给后端；多值维度在后端拿回一页后本地再过滤（后端只接受单值）。
      if (filter.feedIds && filter.feedIds.length === 1) {
        params.feedId = String(filter.feedIds[0]);
      }
      if (filter.types && filter.types.length === 1) {
        params.contentType = filter.types[0] as ContentType;
      }
      if (filter.unread) params.unreadOnly = true;
      if (filter.starred) params.starredOnly = true;

      const outcome = await withTimeout(listEntries(params), timeoutMs);
      if (!outcome.ok) {
        reply({ error: outcome.error });
        return;
      }
      let entries = outcome.value.entries ?? [];
      if (filter.feedIds && filter.feedIds.length > 1) {
        const wanted = new Set(filter.feedIds.map((n) => String(n)));
        entries = entries.filter((entry) => wanted.has(String(entry.feedId)));
      }
      if (filter.types && filter.types.length > 1) {
        const wanted = new Set(filter.types);
        entries = entries.filter(
          (entry) => Boolean(entry.contentType) && wanted.has(entry.contentType as string),
        );
      }
      if (filter.search) {
        const needle = filter.search.toLowerCase();
        entries = entries.filter((entry) =>
          [entry.title, entry.author, entry.url].some(
            (field) => typeof field === "string" && field.toLowerCase().includes(needle),
          ),
        );
      }
      if (filter.sort === "oldest") entries = [...entries].reverse();
      reply({ entries: entries.map(projectEntry) });
    } catch (error) {
      reply({ error: errorMessage(error) });
    }
  }

  /**
   * 列订阅源（plugin:feeds.list，契约 v2 §6.5）：只回身份与展示字段，
   * 不含凭证 / 代理配置等敏感信息。需要 `feeds:read` 或 `feeds:write`。
   */
  async function handleFeedsList(id: string): Promise<void> {
    const reply = (body: { feeds?: unknown[]; error?: string }) =>
      post("host:feeds.result", { id, ...body });

    if (!can("feeds:read") && !can("feeds:write")) {
      reply({ error: "permission denied" });
      return;
    }
    try {
      const outcome = await withTimeout(
        Promise.all([listFeeds(), listFolders()]),
        timeoutMs,
      );
      if (!outcome.ok) {
        reply({ error: outcome.error });
        return;
      }
      const [feeds, folders] = outcome.value;
      const folderName = new Map<string, string>();
      for (const folder of folders) folderName.set(folder.id, folder.name);
      reply({
        feeds: feeds.map((feed) => {
          const out: Record<string, unknown> = {
            id: feed.id,
            title: feed.title,
            url: feed.url,
            type: feed.type,
          };
          if (feed.folderId) {
            out.folderId = feed.folderId;
            const name = folderName.get(feed.folderId);
            if (name) out.folderTitle = name;
          }
          return out;
        }),
      });
    } catch (error) {
      reply({ error: errorMessage(error) });
    }
  }

  /**
   * 列某条目上命中的面板（plugin:panels.list，契约 v2 §6.5）。
   *
   * 与 `PluginPanel.tsx` 共用同一套归一/匹配（`./panelSpec.ts`）：取 `entry.detail.footer`
   * 的贡献，归一成 PanelSpec 后按当前条目判命中，按 order 升序返回。
   */
  async function handlePanelsList(
    payload: Record<string, unknown>,
    id: string,
  ): Promise<void> {
    const reply = (body: { panels?: unknown[]; error?: string }) =>
      post("host:panels.result", { id, ...body });

    if (!can("entries:read") && !can("entries:full")) {
      reply({ error: "permission denied: entries:read" });
      return;
    }
    // 只认 entryId：payload.id 是请求回执 id，绝不能当条目 id 兜底
    const entryId = str(payload.entryId);
    if (!entryId) {
      reply({ error: "entryId is required" });
      return;
    }
    try {
      const outcome = await withTimeout(
        Promise.all([getEntry(entryId), fetchPluginContributions()]),
        timeoutMs,
      );
      if (!outcome.ok) {
        reply({ error: outcome.error });
        return;
      }
      const [found, surfaces] = outcome.value;
      const footer = surfaces["entry.detail.footer"] ?? [];
      const target: PluginPanelEntry = {
        id: found.id,
        url: found.url,
        feedId: found.feedId,
        contentType: found.contentType ?? undefined,
      };
      const panels = footer
        .filter(
          (contribution) =>
            Boolean(contribution.page) &&
            matchesPanel(normalizeMatch(contribution.matchSpec ?? contribution.match), target),
        )
        .map((contribution) => {
          const spec = toPanelSpec(contribution);
          return {
            plugin: contribution.plugin,
            id: contribution.id,
            title: spec.title,
            icon: spec.icon,
            page: spec.page,
            order: spec.order ?? 0,
          };
        })
        .sort((a, b) => (a.order ?? 0) - (b.order ?? 0));
      reply({ panels });
    } catch (error) {
      reply({ error: errorMessage(error) });
    }
  }

  /**
   * 调本插件自己声明的动作（plugin:actions.invoke，契约 v2 §6.5）。
   *
   * 只允许 actionId 命中「本插件」贡献/设置段声明的动作 id 集合；不在集合里回 unknown action。
   * 复用 `invokePluginAction`，成功回 `{kind,message}`、失败回 `{error}`。
   */
  async function handleActionInvoke(
    payload: Record<string, unknown>,
    id: string,
  ): Promise<void> {
    const reply = (body: {
      kind?: string;
      message?: string;
      payload?: unknown;
      error?: string;
    }) => post("host:actions.result", { id, ...body });

    const actionId = str(payload.actionId);
    if (!actionId) {
      reply({ error: "actionId is required" });
      return;
    }
    const rawParams = payload.params;
    const params =
      rawParams && typeof rawParams === "object" && !Array.isArray(rawParams)
        ? (rawParams as Record<string, unknown>)
        : {};
    try {
      const surfacesOutcome = await withTimeout(fetchPluginContributions(), timeoutMs);
      if (!surfacesOutcome.ok) {
        reply({ error: surfacesOutcome.error });
        return;
      }
      const ownContributions = Object.values(surfacesOutcome.value)
        .flat()
        .filter((contribution) => contribution.plugin === pluginId);
      const hit = ownContributions.find((contribution) => contribution.action === actionId);
      if (!hit) {
        reply({ error: "unknown action" });
        return;
      }
      const outcome = await withTimeout(
        invokePluginAction(pluginId, actionId, {
          surface: hit.surface,
          selection: {},
          params,
        }),
        BRIDGE_INVOKE_TIMEOUT_MS,
      );
      if (!outcome.ok) {
        reply({ error: outcome.error });
        return;
      }
      const result = outcome.value;
      reply({
        kind: result.kind ?? "",
        message: result.message ?? "",
        payload: result.payload,
      });
    } catch (error) {
      reply({ error: errorMessage(error) });
    }
  }

  /**
   * 宿主效果通用通道（`plugin:hostEffects.apply` / `plugin:hostEffects.read`）。
   *
   * 两道门：先看 manifest 声明权限 `can(capability)`，再走授权闸（bridge 实例内缓存）；
   * 两道都过才进注册表执行器。回执统一 `host:hostEffects.result`：
   *   apply → `{ result: { applied, skipped, failed } }`；read → `{ input }`（可空）；
   *   失败 / 未授权 → `{ error }`（未授权 message = `permission denied: <capability>`）。
   */
  async function handleHostEffects(
    action: "apply" | "read",
    payload: Record<string, unknown>,
    id: string,
  ): Promise<void> {
    const reply = (body: Record<string, unknown>): void =>
      post("host:hostEffects.result", { id, ...body });

    const effect = str(payload.effect);
    if (!effect) {
      reply({ error: "effect is required" });
      return;
    }
    const executor = getHostEffect(effect);
    if (!executor) {
      reply({ error: "unknown effect" });
      return;
    }
    if (!can(executor.capability)) {
      reply({ error: `permission denied: ${executor.capability}` });
      return;
    }
    const permitted = await bridgeIsPermitted(executor.capability);
    if (!permitted) {
      reply({ error: `permission denied: ${executor.capability}` });
      return;
    }
    if (action === "read") {
      reply({ input: executor.read ? executor.read() : null });
      return;
    }
    try {
      const outcomes = await runHostEffects(
        [{ effect, input: payload.input ?? null }],
        { pluginId },
        { isPermitted: bridgeIsPermitted },
      );
      const outcome = outcomes[0];
      if (!outcome) {
        reply({ error: "effect failed" });
        return;
      }
      if (outcome.type === "applied") {
        reply({
          result: {
            applied: outcome.result.applied,
            skipped: outcome.result.skipped,
            failed: outcome.result.failed,
          },
        });
        return;
      }
      if (outcome.type === "unknown") {
        reply({ error: "unknown effect" });
        return;
      }
      if (outcome.type === "forbidden") {
        reply({ error: `permission denied: ${outcome.capability}` });
        return;
      }
      reply({ error: "effect failed" });
    } catch (error) {
      reply({ error: errorMessage(error) });
    }
  }

  function pushTheme(theme?: Record<string, string>): void {
    post("host:theme", { theme: theme ?? getThemeVars() });
  }

  function handleMessage(event: MessageEvent): void {
    const frame = frameWindow();
    // ① 只认自己那个 iframe：别的窗口（含宿主自己的 top）发来的 plugin:* 是想冒充插件
    if (!frame || event.source !== frame) return;
    // ② 只认 plugin: 前缀：host:* 从沙箱里冒出来 = 冒名顶替宿主
    if (!isPluginMessage(event.data)) return;

    const data = event.data;
    const payload = data.payload ?? {};
    const id = requestIdOf(data);

    switch (data.type) {
      case "plugin:ready":
        // 沙箱脚本起来了：这里补发一次 init，作为 onLoad 的兜底握手。
        // （iframe 的 load 事件可能早于插件脚本挂好 message 监听，导致那一次 init 丢掉；
        //   插件 ready 到达时它一定已经能收消息，补发一次既便宜又幂等。）
        sendInit();
        return;
      case "plugin:data.get":
        void handleData("get", payload, id);
        return;
      case "plugin:data.set":
        void handleData("set", payload, id);
        return;
      case "plugin:data.list":
        void handleData("list", payload, id);
        return;
      case "plugin:data.remove":
        void handleData("remove", payload, id);
        return;
      case "plugin:settings.get":
        void handleSettings("get", payload, id);
        return;
      case "plugin:settings.set":
        void handleSettings("set", payload, id);
        return;
      case "plugin:credentials.get":
        void handleCredentials("get", payload, id);
        return;
      case "plugin:credentials.set":
        void handleCredentials("set", payload, id);
        return;
      case "plugin:loginVerify.createSession":
        void handleLoginVerify("createSession", payload, id);
        return;
      case "plugin:loginVerify.resume":
        void handleLoginVerify("resume", payload, id);
        return;
      case "plugin:entries.get":
        void handleEntriesGet(payload, id);
        return;
      case "plugin:entries.query":
        void handleEntriesQuery(payload, id);
        return;
      case "plugin:entries.setRead":
        void handleEntryState("read", payload, id);
        return;
      case "plugin:entries.setStarred":
        void handleEntryState("starred", payload, id);
        return;
      case "plugin:feeds.list":
        void handleFeedsList(id);
        return;
      case "plugin:panels.list":
        void handlePanelsList(payload, id);
        return;
      case "plugin:actions.invoke":
        void handleActionInvoke(payload, id);
        return;
      case "plugin:hostEffects.apply":
        void handleHostEffects("apply", payload, id);
        return;
      case "plugin:hostEffects.read":
        void handleHostEffects("read", payload, id);
        return;
      case "plugin:tasks.submit":
        void handleTasks("submit", payload, id);
        return;
      case "plugin:tasks.get":
        void handleTasks("get", payload, id);
        return;
      case "plugin:tasks.cancel":
        void handleTasks("cancel", payload, id);
        return;
      case "plugin:tasks.list":
        void handleTasks("list", payload, id);
        return;
      case "plugin:net.get":
        void handleNet(payload, id);
        return;
      case "plugin:ui.toast":
        toast(str(payload.message));
        return;
      case "plugin:ui.confirm":
        void handleConfirm(payload, id);
        return;
      case "plugin:ui.close":
        onRequestClose?.();
        return;
      case "plugin:clipboard.write":
        void handleClipboardWrite(payload, id);
        return;
      case "plugin:external.open":
        handleExternalOpen(payload, id);
        return;
      case "plugin:file.save":
        handleFileSave(payload, id);
        return;
      case "plugin:navigate":
        handleNavigate(payload);
        return;
      case "plugin:export":
        // v2 仍不做导出（下载由宿主接管是 56-31 的事）：有权限也回 error，别让插件以为写成功
        post("host:export.result", {
          id,
          error: can("export")
            ? "export is not available in bridge v2"
            : "permission denied: export",
        });
        return;
      default:
        // 认不出的 plugin:* 也要答一声：插件在等回执，别让它一直挂着
        post("host:data.result", { id, error: `unknown message: ${data.type}` });
    }
  }

  return { sendInit, sendTheme, handleMessage, post, pushTheme };
}
