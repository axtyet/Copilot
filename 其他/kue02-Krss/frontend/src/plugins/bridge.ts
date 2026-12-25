/**
 * 沙箱插件的 bridge v1（宿主侧，56-25）。
 *
 * 沙箱 iframe 是 `sandbox="allow-scripts"`、**不给** `allow-same-origin`：它的 origin 是 opaque，
 * 拿不到宿主的 DOM / localStorage / cookie，宿主也认不出它的 origin（`event.origin` 恒为 "null"）。
 * 两侧唯一的通道就是 `postMessage` —— 这个文件是宿主那一半：谁能发、发来什么、能不能办、答什么。
 *
 * 协议（`docs/dev/插件模块.md` / 计划 §3.4）：
 *   host→plugin  host:init            {version, pluginId, permissions, locale, theme, entry?, view?}
 *   host→plugin  host:event           {type:"theme", theme, locale}（换肤/换语言，不重跑首屏）
 *   host→plugin  host:data.result     {id, value?, error?}
 *   host→plugin  host:entries.result  {id, entry?, error?}
 *   host→plugin  host:confirm.result  {id, confirmed}
 *   host→plugin  host:net.result      {id, status?, headers?, body?, error?}
 *   host→plugin  host:bili.login.result {id, result?, error?}
 *   host→plugin  host:export.result   {id, error}（v1 不做导出）
 *   plugin→host  plugin:ready | plugin:data.get|set|list|remove | plugin:settings.get|set
 *                | plugin:entries.get | plugin:ui.toast | plugin:ui.confirm | plugin:navigate
 *                | plugin:net.get | plugin:bili.login.start|poll | plugin:export
 *
 * 三条硬规矩：
 *   1. **只认自己那个 iframe**：`event.source === frameWindow`，否则整条丢掉（连回执都不发 ——
 *      回执本身就是「这个窗口存在」的信息泄漏）。
 *   2. **只认 plugin: 前缀**：宿主自己的 host:* 消息从小窗里冒出来一律当冒名顶替。
 *   3. **能力只走 permissions**：数据要 `data`、读条目要 `entries:read`（正文另要 `entries:full`）、
 *      导出要 `export`；没有就回 error，**不去打接口**。
 */

import { getEntry } from "@/api";
import { showToast } from "@/stores/toast-store";
import type { Entry } from "@/types/api";
import {
  createBilibiliLoginQRCode,
  createZhihuLoginQRCode,
  deletePluginData,
  fetchPluginData,
  fetchPluginNet,
  fetchPluginSettings,
  listPluginData,
  pollBilibiliLoginStatus,
  pollZhihuLoginStatus,
  putPluginData,
  savePluginSettings,
  type ZhihuLoginQRCode,
} from "./api";

/** 协议版本：宿主与插件对齐用，插件可以据此提示「你的 SDK 太旧」 */
export const BRIDGE_VERSION = 1;

/**
 * 请求超时。插件发来一条请求、宿主这边 10 秒还没办完（后端卡住 / 网络挂住），
 * 就回 `{error:"timeout"}`：沙箱那边至少能收尾、能给用户一句失败，而不是永远转圈。
 */
export const BRIDGE_TIMEOUT_MS = 10_000;

/**
 * 网络代抓的超时（比默认 10s 宽）。评论接口偶尔慢，且后端本身给 15s 整体超时，
 * 两端口径对齐：宿主在 15s 内没拿到就回 `{error:"timeout"}`。
 */
export const BRIDGE_NET_TIMEOUT_MS = 15_000;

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
  /** 当前插件视图（可选） */
  view?: PluginBridgeView;
  /** 语言，缺省 zh（i18n 的 language） */
  locale?: string;
  /** 提示条；缺省用宿主既有的 toast store */
  toast?: (message: string) => void;
  /**
   * 确认框（宿主必须用 HeroUI Modal 画，沙箱里没有 UI 组件）。返回用户是否点了确认；
   * 不传 = 没有确认能力，一律回 false。
   */
  confirm?: (request: { title: string; body?: string }) => Promise<boolean>;
  /** 知乎安全验证弹窗：用户完成验证后返回新的二维码；取消返回 null。 */
  zhihuVerify?: (request: {
    key: string;
    redirect?: string;
  }) => Promise<ZhihuLoginQRCode | null>;
  /** 切视图 / 打开条目；不传 = 忽略（沙箱不能自己改宿主路由） */
  navigate?: (target: { viewId?: string; entryId?: string }) => void;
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
    view,
    locale = "zh",
    toast = showToast,
    confirm,
    navigate,
    timeoutMs = BRIDGE_TIMEOUT_MS,
  } = options;

  const granted = new Set(permissions);
  const can = (permission: string) => granted.has(permission);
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
      ...(entry ? { entry } : {}),
      ...(view ? { view } : {}),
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
        }),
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
   * 导航：只允许「切视图」与「打开条目」这两种，其余键一律丢掉。
   * 沙箱能改的只有宿主的选中态，不能借 navigate 揣一个任意 URL 进来。
   */
  function handleNavigate(payload: Record<string, unknown>): void {
    if (!navigate) return;
    const viewId = str(payload.viewId);
    const entryId = str(payload.entryId);
    if (viewId) navigate({ viewId });
    else if (entryId) navigate({ entryId });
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
      // B 站评论面板（iframe）里扫码/保存 Cookie 成功后，宿主播放器不会自动重取流；
      // 刷新一次让播放器以新 Cookie 换到更高清晰度（iframe 沙箱内无法刷新父页，只能由宿主做）。
      if (
        action === "set" &&
        pluginId === "bilicomments" &&
        str(payload.key) === "bili_cookie"
      ) {
        window.setTimeout(() => window.location.reload(), 600);
      }
    } catch (error) {
      post("host:settings.result", { id, error: errorMessage(error) });
    }
  }

  /**
   * B 站网页扫码登录（评论面板里也能直接登录）。
   *
   * 插件 iframe 拿不到宿主 API，也生成不了二维码；由宿主代它调现有扫码接口，
   * 把 `{url, qrcodeKey, image(data URL)}` 与轮询结果原样回给插件。
   * 只认 `network` 权限（与评论代抓同一档），没有就不打接口。
   */
  async function handleBiliLogin(
    action: "start" | "poll",
    payload: Record<string, unknown>,
    id: string,
  ): Promise<void> {
    if (!can("network")) {
      post("host:bili.login.result", {
        id,
        error: "permission denied: network",
      });
      return;
    }
    try {
      const outcome =
        action === "start"
          ? await withTimeout(createBilibiliLoginQRCode(), timeoutMs)
          : await withTimeout(
              pollBilibiliLoginStatus(str(payload.key)),
              timeoutMs,
            );
      if (!outcome.ok) {
        post("host:bili.login.result", { id, error: outcome.error });
        return;
      }
      post("host:bili.login.result", { id, result: outcome.value });
    } catch (error) {
      post("host:bili.login.result", { id, error: errorMessage(error) });
    }
  }

  /**
   * 知乎网页扫码登录（知乎评论面板里也能直接登录）。
   *
   * 与 B 站同构：宿主代插件调扫码接口，把 `{url, qrcodeKey, image(data URL)}`
   * 与轮询结果原样回给插件。只认 `network` 权限（与评论代抓同一档），没有就不打接口。
   */
  async function handleZhihuLogin(
    action: "start" | "poll" | "verify",
    payload: Record<string, unknown>,
    id: string,
  ): Promise<void> {
    if (!can("network")) {
      post("host:zhihu.login.result", {
        id,
        error: "permission denied: network",
      });
      return;
    }
    try {
      if (action === "verify") {
        const key = str(payload.key);
        const redirect = str(payload.redirect) || undefined;
        if (!key) {
          post("host:zhihu.login.result", { id, error: "key is required" });
          return;
        }
        if (!options.zhihuVerify) {
          post("host:zhihu.login.result", {
            id,
            error: "zhihu verification is not available",
          });
          return;
        }
        const result = await options.zhihuVerify({ key, redirect });
        if (!result) {
          post("host:zhihu.login.result", {
            id,
            error: "已取消安全验证",
          });
          return;
        }
        post("host:zhihu.login.result", { id, result });
        return;
      }
      const outcome =
        action === "start"
          ? await withTimeout(createZhihuLoginQRCode(), timeoutMs)
          : await withTimeout(pollZhihuLoginStatus(str(payload.key)), timeoutMs);
      if (!outcome.ok) {
        post("host:zhihu.login.result", { id, error: outcome.error });
        return;
      }
      post("host:zhihu.login.result", { id, result: outcome.value });
    } catch (error) {
      post("host:zhihu.login.result", { id, error: errorMessage(error) });
    }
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
      case "plugin:entries.get":
        void handleEntriesGet(payload, id);
        return;
      case "plugin:net.get":
        void handleNet(payload, id);
        return;
      case "plugin:bili.login.start":
        void handleBiliLogin("start", payload, id);
        return;
      case "plugin:bili.login.poll":
        void handleBiliLogin("poll", payload, id);
        return;
      case "plugin:zhihu.login.start":
        void handleZhihuLogin("start", payload, id);
        return;
      case "plugin:zhihu.login.poll":
        void handleZhihuLogin("poll", payload, id);
        return;
      case "plugin:zhihu.login.verify":
        void handleZhihuLogin("verify", payload, id);
        return;
      case "plugin:ui.toast":
        toast(str(payload.message));
        return;
      case "plugin:ui.confirm":
        void handleConfirm(payload, id);
        return;
      case "plugin:navigate":
        handleNavigate(payload);
        return;
      case "plugin:export":
        // v1 不做导出（下载由宿主接管是 56-31 的事）：有权限也回 error，别让插件以为写成功
        post("host:export.result", {
          id,
          error: can("export")
            ? "export is not available in bridge v1"
            : "permission denied: export",
        });
        return;
      default:
        // 认不出的 plugin:* 也要答一声：插件在等回执，别让它一直挂着
        post("host:data.result", { id, error: `unknown message: ${data.type}` });
    }
  }

  return { sendInit, sendTheme, handleMessage, post };
}
