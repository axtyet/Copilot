import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import { waitFor } from "@testing-library/react";
import { createPluginBridge } from "./bridge";
import { registerHostEffect, resetHostEffects } from "./host-effects";

/**
 * 56-25：宿主侧 bridge v2 的消息处理。
 *
 * 只用 jsdom 的 `MessageEvent` 形状 + 一个假的 `contentWindow`（`postMessage` 是 spy）：
 * 沙箱里的插件是 opaque origin，宿主能拿来定位它的只有 `event.source` 这一个句柄，
 * 所以这里断言的核心就是「谁发的、发给谁、答什么」——不碰真 iframe，也就没有跨源噪声。
 */

const mocks = vi.hoisted(() => ({
  fetchPluginData: vi.fn(),
  putPluginData: vi.fn(),
  listPluginData: vi.fn(),
  deletePluginData: vi.fn(),
  fetchPluginSettings: vi.fn(),
  savePluginSettings: vi.fn(),
  fetchPluginCredentialBundle: vi.fn(),
  savePluginCredential: vi.fn(),
  savePluginCredentialAccount: vi.fn(),
  createPluginLoginVerifySession: vi.fn(),
  resumePluginLoginVerify: vi.fn(),
  getEntry: vi.fn(),
  showToast: vi.fn(),
  fetchPluginContributions: vi.fn(),
  invokePluginAction: vi.fn(),
  listEntries: vi.fn(),
  listFeeds: vi.fn(),
  listFolders: vi.fn(),
  fetchPluginTasks: vi.fn(),
  submitPluginTask: vi.fn(),
  fetchPluginTask: vi.fn(),
  cancelPluginTask: vi.fn(),
  fetchPluginGrants: vi.fn(),
  setPluginEntryRead: vi.fn(),
  setPluginEntryStarred: vi.fn(),
}));

vi.mock("./api", () => ({
  fetchPluginData: mocks.fetchPluginData,
  putPluginData: mocks.putPluginData,
  listPluginData: mocks.listPluginData,
  deletePluginData: mocks.deletePluginData,
  fetchPluginSettings: mocks.fetchPluginSettings,
  savePluginSettings: mocks.savePluginSettings,
  fetchPluginCredentialBundle: mocks.fetchPluginCredentialBundle,
  savePluginCredential: mocks.savePluginCredential,
  savePluginCredentialAccount: mocks.savePluginCredentialAccount,
  createPluginLoginVerifySession: mocks.createPluginLoginVerifySession,
  resumePluginLoginVerify: mocks.resumePluginLoginVerify,
  fetchPluginContributions: mocks.fetchPluginContributions,
  invokePluginAction: mocks.invokePluginAction,
  fetchPluginTasks: mocks.fetchPluginTasks,
  submitPluginTask: mocks.submitPluginTask,
  fetchPluginTask: mocks.fetchPluginTask,
  cancelPluginTask: mocks.cancelPluginTask,
  fetchPluginGrants: mocks.fetchPluginGrants,
  setPluginEntryRead: mocks.setPluginEntryRead,
  setPluginEntryStarred: mocks.setPluginEntryStarred,
}));

vi.mock("@/api", () => ({
  getEntry: mocks.getEntry,
  listEntries: mocks.listEntries,
  listFeeds: mocks.listFeeds,
  listFolders: mocks.listFolders,
}));

vi.mock("@/stores/toast-store", () => ({
  showToast: mocks.showToast,
}));

/** 沙箱插件的 contentWindow 替身（跨源，故只有 postMessage 可用） */
function makeFrameWindow() {
  const postMessage = vi.fn();
  const win = { postMessage } as unknown as Window;
  return { win, postMessage };
}

/** 插件发来的一条消息（source = 那个 iframe 的 window） */
function pluginMessage(
  type: string,
  payload: Record<string, unknown>,
  source: unknown,
): MessageEvent {
  return { source, data: { type, payload } } as unknown as MessageEvent;
}

function setup(
  overrides: Partial<Parameters<typeof createPluginBridge>[0]> = {},
) {
  const frame = makeFrameWindow();
  const bridge = createPluginBridge({
    pluginId: "annotate",
    permissions: ["data", "entries:read"],
    frameWindow: () => frame.win,
    locale: "zh",
    ...overrides,
  });
  return { bridge, frame };
}

describe("createPluginBridge", () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it("plugin:settings.get 需要 settings 权限，并按插件 id 读自己的设置", async () => {
    mocks.fetchPluginSettings.mockResolvedValue({ bili_cookie: "x" });
    const { bridge, frame } = setup({ permissions: ["settings"] });
    bridge.handleMessage(
      pluginMessage("plugin:settings.get", { id: "s1" }, frame.win),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        {
          type: "host:settings.result",
          payload: { id: "s1", values: { bili_cookie: "x" } },
        },
        "*",
      ),
    );
    expect(mocks.fetchPluginSettings).toHaveBeenCalledWith("annotate");

    const denied = setup({ permissions: [] });
    denied.bridge.handleMessage(
      pluginMessage("plugin:settings.get", { id: "s2" }, denied.frame.win),
    );
    await waitFor(() =>
      expect(denied.frame.postMessage).toHaveBeenCalledWith(
        {
          type: "host:settings.result",
          payload: { id: "s2", error: "permission denied: settings" },
        },
        "*",
      ),
    );
    expect(mocks.fetchPluginSettings).toHaveBeenCalledTimes(1);
  });

  it("plugin:export：v2 仍不做导出，有权限回 not available，无权限回 permission denied", async () => {
    const granted = setup({ permissions: ["export"] });
    granted.bridge.handleMessage(
      pluginMessage("plugin:export", { id: "e1" }, granted.frame.win),
    );
    await waitFor(() =>
      expect(granted.frame.postMessage).toHaveBeenCalledWith(
        {
          type: "host:export.result",
          payload: { id: "e1", error: "export is not available in bridge v2" },
        },
        "*",
      ),
    );

    const denied = setup({ permissions: [] });
    denied.bridge.handleMessage(
      pluginMessage("plugin:export", { id: "e2" }, denied.frame.win),
    );
    await waitFor(() =>
      expect(denied.frame.postMessage).toHaveBeenCalledWith(
        {
          type: "host:export.result",
          payload: { id: "e2", error: "permission denied: export" },
        },
        "*",
      ),
    );
  });

  afterEach(() => {
    for (const name of [
      "--foreground",
      "--background",
      "--accent",
      "--accent-foreground",
      "--accent-ink",
      "--accent-ink-foreground",
      "--card",
      "--card-foreground",
      "--surface",
      "--surface-foreground",
    ]) {
      document.documentElement.style.removeProperty(name);
    }
  });

  it("① host:init 带 version=1 / pluginId / permissions / theme（读 <html> 的 CSS 变量）", () => {
    document.documentElement.style.setProperty("--foreground", "#111111");
    document.documentElement.style.setProperty("--background", "#fafafa");
    const { bridge, frame } = setup({
      entry: { id: "2114685590489272320", title: "标题", url: "https://e.x/1" },
    });

    bridge.sendInit();

    expect(frame.postMessage).toHaveBeenCalledTimes(1);
    const [message, targetOrigin] = frame.postMessage.mock.calls[0]!;
    expect(message.type).toBe("host:init");
    expect(message.payload.version).toBe(2);
    expect(message.payload.pluginId).toBe("annotate");
    expect(message.payload.permissions).toEqual(["data", "entries:read"]);
    expect(message.payload.locale).toBe("zh");
    // 宿主站点源（origin）随 init 下发；非浏览器环境回落空串
    expect(message.payload.baseUrl).toBe(window.location.origin);
    expect(typeof message.payload.baseUrl).toBe("string");
    // 主题是可序列化的「变量名 → 值」，插件据此跟宿主同一个配色
    expect(message.payload.theme["--foreground"]).toBe("#111111");
    expect(message.payload.theme["--background"]).toBe("#fafafa");
    // 条目只给身份，正文要插件自己走 bridge 拿
    expect(message.payload.entry).toEqual({
      id: "2114685590489272320",
      title: "标题",
      url: "https://e.x/1",
    });
    // opaque origin 认不出具体源，只能发给「这一个 frame」
    expect(targetOrigin).toBe("*");
  });

  it("①-1b host:init 带当前订阅上下文 feed；未传时不出现 feed 字段", () => {
    const withFeed = setup({
      feed: { id: "f1", title: "B站", url: "https://b", type: "rss" },
    });
    withFeed.bridge.sendInit();
    const [withMessage] = withFeed.frame.postMessage.mock.calls[0]!;
    expect(withMessage.payload.feed).toEqual({
      id: "f1",
      title: "B站",
      url: "https://b",
      type: "rss",
    });

    const without = setup();
    without.bridge.sendInit();
    const [plainMessage] = without.frame.postMessage.mock.calls[0]!;
    expect(plainMessage.payload).not.toHaveProperty("feed");
  });

  it("①-2 主题别名：暗色 accent 取 accent-ink，缺失的 card 退回 surface", () => {
    document.documentElement.style.setProperty("--accent", "#000000");
    document.documentElement.style.setProperty("--accent-foreground", "#ffffff");
    document.documentElement.style.setProperty(
      "--accent-ink",
      "oklch(from #000000 max(l, 0.78) c h)",
    );
    document.documentElement.style.setProperty(
      "--accent-ink-foreground",
      "oklch(12% 0.005 285.823)",
    );
    document.documentElement.style.setProperty("--surface", "oklch(16% 0.005 285.823)");
    document.documentElement.style.setProperty(
      "--surface-foreground",
      "oklch(0.9911 0 0)",
    );

    const { bridge, frame } = setup();
    bridge.sendInit();

    const [message] = frame.postMessage.mock.calls[0]!;
    expect(message.payload.theme["--accent"]).toBe(
      "oklch(from #000000 max(l, 0.78) c h)",
    );
    expect(message.payload.theme["--accent-foreground"]).toBe(
      "oklch(12% 0.005 285.823)",
    );
    expect(message.payload.theme["--card"]).toBe("oklch(16% 0.005 285.823)");
    expect(message.payload.theme["--card-foreground"]).toBe(
      "oklch(0.9911 0 0)",
    );
  });

  it("①-3 sendInit 只发一次；换肤走 host:event(type=theme)，不重发 init", () => {
    const { bridge, frame } = setup();
    bridge.sendInit();
    bridge.sendInit();
    expect(frame.postMessage).toHaveBeenCalledTimes(1);

    bridge.sendTheme();
    expect(frame.postMessage).toHaveBeenCalledTimes(2);
    const [message] = frame.postMessage.mock.calls[1]!;
    expect(message.type).toBe("host:event");
    expect(message.payload.type).toBe("theme");
    expect(message.payload.theme).toBeTruthy();
    expect(message.payload.locale).toBe("zh");
  });

  it("② plugin:data.get → 调 /api/plugins/:id/data/... 并回 host:data.result", async () => {
    mocks.fetchPluginData.mockResolvedValue('{"color":"yellow"}');
    const { bridge, frame } = setup();

    bridge.handleMessage(
      pluginMessage(
        "plugin:data.get",
        { id: "req-1", collection: "annotations", key: "2114685590489272320" },
        frame.win,
      ),
    );

    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        {
          type: "host:data.result",
          payload: { id: "req-1", value: '{"color":"yellow"}' },
        },
        "*",
      ),
    );
    expect(mocks.fetchPluginData).toHaveBeenCalledWith(
      "annotate",
      "annotations",
      "2114685590489272320",
    );
  });

  it("③ 没有 data 权限 → 回 error，且一次请求都不发", async () => {
    const { bridge, frame } = setup({ permissions: ["entries:read"] });

    bridge.handleMessage(
      pluginMessage("plugin:data.get", { id: "req-2", collection: "annotations", key: "1" }, frame.win),
    );

    await waitFor(() => expect(frame.postMessage).toHaveBeenCalledTimes(1));
    const [message] = frame.postMessage.mock.calls[0]!;
    expect(message.type).toBe("host:data.result");
    expect(message.payload.id).toBe("req-2");
    expect(message.payload.error).toContain("data");
    expect(mocks.fetchPluginData).not.toHaveBeenCalled();
  });

  it("④ event.source 不是这个 iframe → 整条忽略（连回执都不发）", async () => {
    const { bridge, frame } = setup();
    const stranger = makeFrameWindow();

    bridge.handleMessage(
      pluginMessage("plugin:data.get", { id: "req-3", collection: "c", key: "k" }, stranger.win),
    );
    // 冒名顶替的宿主消息（不是 plugin: 前缀）同样不理
    bridge.handleMessage({
      source: frame.win,
      data: { type: "host:init", payload: { pluginId: "evil" } },
    } as unknown as MessageEvent);

    await new Promise((resolve) => setTimeout(resolve, 20));
    expect(frame.postMessage).not.toHaveBeenCalled();
    expect(stranger.postMessage).not.toHaveBeenCalled();
    expect(mocks.fetchPluginData).not.toHaveBeenCalled();
  });

  it("⑤ plugin:ui.toast → 调宿主 showToast", () => {
    const { bridge, frame } = setup();

    bridge.handleMessage(
      pluginMessage("plugin:ui.toast", { message: "已高亮", level: "success" }, frame.win),
    );

    expect(mocks.showToast).toHaveBeenCalledWith("已高亮");
  });

  it("⑤-2 host:init 注入 context；plugin:ui.close 调宿主关闭回调", () => {
    const onRequestClose = vi.fn();
    const { bridge, frame } = setup({
      context: { targetType: "folder", targetId: 12 },
      onRequestClose,
    });
    bridge.sendInit();
    expect(frame.postMessage).toHaveBeenCalledWith(
      expect.objectContaining({
        type: "host:init",
        payload: expect.objectContaining({
          context: { targetType: "folder", targetId: 12 },
        }),
      }),
      "*",
    );

    bridge.handleMessage(pluginMessage("plugin:ui.close", {}, frame.win));
    expect(onRequestClose).toHaveBeenCalledTimes(1);
  });

  it("⑥ 宿主这边 10s 内没答完 → 回 error=timeout（默认超时可注入以便测试）", async () => {
    mocks.fetchPluginData.mockReturnValue(new Promise(() => {}));
    const { bridge, frame } = setup({ timeoutMs: 10 });

    bridge.handleMessage(
      pluginMessage("plugin:data.get", { id: "req-4", collection: "c", key: "k" }, frame.win),
    );

    await waitFor(
      () =>
        expect(frame.postMessage).toHaveBeenCalledWith(
          { type: "host:data.result", payload: { id: "req-4", error: "timeout" } },
          "*",
        ),
      { timeout: 2000 },
    );
  });

});

describe("createPluginBridge · bridge v2 新方法", () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  function lastPayload(frame: ReturnType<typeof makeFrameWindow>, type: string) {
    const hit = [...frame.postMessage.mock.calls]
      .reverse()
      .find(([message]) => message.type === type);
    return hit?.[0]?.payload as Record<string, unknown> | undefined;
  }

  it("host:init version=2，pushTheme 主动推 host:theme", () => {
    document.documentElement.style.setProperty("--foreground", "#222222");
    const { bridge, frame } = setup();
    bridge.sendInit();
    const init = frame.postMessage.mock.calls[0]![0] as { payload: { version: number } };
    expect(init.payload.version).toBe(2);

    bridge.pushTheme();
    const theme = lastPayload(frame, "host:theme");
    expect(theme?.theme).toMatchObject({ "--foreground": "#222222" });
  });

  it("plugin:entries.query 成功：只回白名单字段（含已读/星标，不含正文/敏感字段），filter 单值下推", async () => {
    mocks.listEntries.mockResolvedValue({
      entries: [
        {
          id: "e1",
          title: "T",
          url: "https://b/1",
          feedId: 7,
          contentType: "video",
          publishedAt: "2026-01-01",
          author: "A",
          read: true,
          starred: false,
          content: "SECRET-BODY",
          muted: true,
          filterId: "rule-1",
        },
      ],
    });
    const { bridge, frame } = setup();
    bridge.handleMessage(
      pluginMessage("plugin:entries.query", { id: "q1", filter: { types: ["video"], feedIds: [7] }, limit: 5 }, frame.win),
    );

    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        {
          type: "host:entries.query.result",
          payload: {
            id: "q1",
            entries: [
              { id: "e1", title: "T", url: "https://b/1", read: true, starred: false, feedId: 7, contentType: "video", date: "2026-01-01", author: "A" },
            ],
          },
        },
        "*",
      ),
    );
    const entries = lastPayload(frame, "host:entries.query.result")?.entries as Record<string, unknown>[];
    expect(entries[0]).not.toHaveProperty("content");
    expect(entries[0]).not.toHaveProperty("muted");
    expect(entries[0]).not.toHaveProperty("filterId");
    expect(mocks.listEntries).toHaveBeenCalledWith({ limit: 5, offset: 0, feedId: "7", contentType: "video" });
  });

  it("plugin:entries.query 权限不足 → error，不查库", async () => {
    const { bridge, frame } = setup({ permissions: [] });
    bridge.handleMessage(pluginMessage("plugin:entries.query", { id: "q2" }, frame.win));
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        { type: "host:entries.query.result", payload: { id: "q2", error: "permission denied: entries:read" } },
        "*",
      ),
    );
    expect(mocks.listEntries).not.toHaveBeenCalled();
  });

  it("plugin:entries.query 参数非法：limit 夹到 100、offset 归 0、feedIds 非法项丢弃", async () => {
    mocks.listEntries.mockResolvedValue({ entries: [] });
    const { bridge, frame } = setup();
    bridge.handleMessage(
      pluginMessage(
        "plugin:entries.query",
        { id: "q3", limit: 999, offset: -5, filter: { feedIds: ["x", -2, 3] } },
        frame.win,
      ),
    );
    await waitFor(() => expect(mocks.listEntries).toHaveBeenCalled());
    expect(mocks.listEntries).toHaveBeenCalledWith({ limit: 100, offset: 0, feedId: "3" });
  });

  it("plugin:feeds.list 成功：补 folderTitle，不含敏感字段", async () => {
    mocks.listFeeds.mockResolvedValue([
      { id: "f1", title: "B站", url: "https://b", type: "rss", folderId: "d1" },
    ]);
    mocks.listFolders.mockResolvedValue([{ id: "d1", name: "科技" }]);
    const { bridge, frame } = setup({ permissions: ["feeds:read"] });
    bridge.handleMessage(pluginMessage("plugin:feeds.list", { id: "f-1" }, frame.win));
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        {
          type: "host:feeds.result",
          payload: {
            id: "f-1",
            feeds: [{ id: "f1", title: "B站", url: "https://b", type: "rss", folderId: "d1", folderTitle: "科技" }],
          },
        },
        "*",
      ),
    );
  });

  it("plugin:feeds.list 权限不足 → permission denied", async () => {
    const { bridge, frame } = setup({ permissions: ["data"] });
    bridge.handleMessage(pluginMessage("plugin:feeds.list", { id: "f-2" }, frame.win));
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        { type: "host:feeds.result", payload: { id: "f-2", error: "permission denied" } },
        "*",
      ),
    );
    expect(mocks.listFeeds).not.toHaveBeenCalled();
  });

  it("plugin:panels.list 按 hosts 命中并升序返回，非命中/无 page 排除", async () => {
    mocks.getEntry.mockResolvedValue({
      id: "e1",
      url: "https://www.bilibili.com/video/1",
      feedId: 7,
      contentType: "video",
    });
    mocks.fetchPluginContributions.mockResolvedValue({
      "entry.detail.footer": [
        { plugin: "comments", id: "pc", label: "评论", icon: "comment", page: "panel.html", order: 2, matchSpec: { hosts: ["bilibili.com"] } },
        { plugin: "comments", id: "pz", label: "知乎", page: "z.html", order: 1, matchSpec: { hosts: ["zhihu.com"] } },
        { plugin: "comments", id: "np", label: "无页", order: 0, matchSpec: { hosts: ["bilibili.com"] } },
      ],
    });
    const { bridge, frame } = setup();
    bridge.handleMessage(pluginMessage("plugin:panels.list", { id: "p-1", entryId: "e1" }, frame.win));
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        {
          type: "host:panels.result",
          payload: {
            id: "p-1",
            panels: [{ plugin: "comments", id: "pc", title: "评论", icon: "comment", page: "panel.html", order: 2 }],
          },
        },
        "*",
      ),
    );
  });

  it("plugin:panels.list 缺 entryId → error", async () => {
    const { bridge, frame } = setup();
    bridge.handleMessage(pluginMessage("plugin:panels.list", { id: "p-2" }, frame.win));
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        { type: "host:panels.result", payload: { id: "p-2", error: "entryId is required" } },
        "*",
      ),
    );
  });

  it("plugin:actions.invoke 只允许本插件声明的动作，成功回 kind/message", async () => {
    mocks.fetchPluginContributions.mockResolvedValue({
      "entry.detail.footer": [
        { plugin: "annotate", id: "a1", action: "highlight", surface: "entry.detail.footer", page: "p.html" },
      ],
    });
    mocks.invokePluginAction.mockResolvedValue({ kind: "toast", message: "已高亮" });
    const { bridge, frame } = setup();
    bridge.handleMessage(
      pluginMessage("plugin:actions.invoke", { id: "x1", actionId: "highlight", params: { color: "y" } }, frame.win),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        { type: "host:actions.result", payload: { id: "x1", kind: "toast", message: "已高亮" } },
        "*",
      ),
    );
    expect(mocks.invokePluginAction).toHaveBeenCalledWith("annotate", "highlight", {
      surface: "entry.detail.footer",
      selection: {},
      params: { color: "y" },
    });
  });

  it("plugin:actions.invoke 非本插件动作 → unknown action，不调用", async () => {
    mocks.fetchPluginContributions.mockResolvedValue({
      "entry.detail.footer": [
        { plugin: "other", id: "o1", action: "highlight", surface: "entry.detail.footer", page: "p.html" },
      ],
    });
    const { bridge, frame } = setup();
    bridge.handleMessage(pluginMessage("plugin:actions.invoke", { id: "x2", actionId: "highlight" }, frame.win));
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        { type: "host:actions.result", payload: { id: "x2", error: "unknown action" } },
        "*",
      ),
    );
    expect(mocks.invokePluginAction).not.toHaveBeenCalled();
  });

  it("plugin:actions.invoke 缺 actionId → error", async () => {
    const { bridge, frame } = setup();
    bridge.handleMessage(pluginMessage("plugin:actions.invoke", { id: "x3" }, frame.win));
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        { type: "host:actions.result", payload: { id: "x3", error: "actionId is required" } },
        "*",
      ),
    );
  });

  it("plugin:credentials.get 只认 credentials 权限：只有 settings 权限 → 拒绝且不打接口", async () => {
    const { bridge, frame } = setup({ permissions: ["settings"] });
    bridge.handleMessage(
      pluginMessage("plugin:credentials.get", { id: "c0", site: "bilibili" }, frame.win),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        {
          type: "host:credentials.result",
          payload: { id: "c0", error: "permission denied: credentials" },
        },
        "*",
      ),
    );
    expect(mocks.fetchPluginCredentialBundle).not.toHaveBeenCalled();
  });

  it("plugin:credentials.get site 非字符串 → 本地拒绝，不回读", async () => {
    const { bridge, frame } = setup({ permissions: ["credentials"] });
    bridge.handleMessage(pluginMessage("plugin:credentials.get", { id: "c1", site: 123 }, frame.win));
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        { type: "host:credentials.result", payload: { id: "c1", error: "site is required" } },
        "*",
      ),
    );
    expect(mocks.fetchPluginCredentialBundle).not.toHaveBeenCalled();
  });

  it("plugin:credentials.get 回该站点全部字段（cookie/token/apiKey 等任意字段通用）", async () => {
    mocks.fetchPluginCredentialBundle.mockResolvedValue({
      sites: { "custom-site": { cookie: "cookie-val", apiKey: "key-9" } },
      accounts: {
        "custom-site": [{ site: "custom-site", id: "a1", name: "主号", primary: true }],
      },
      selection: {},
    });
    const { bridge, frame } = setup({ permissions: ["credentials"] });
    bridge.handleMessage(
      pluginMessage("plugin:credentials.get", { id: "c2", site: "custom-site" }, frame.win),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        {
          type: "host:credentials.result",
          payload: { id: "c2", values: { cookie: "cookie-val", apiKey: "key-9" } },
        },
        "*",
      ),
    );
    expect(mocks.fetchPluginCredentialBundle).toHaveBeenCalledWith("annotate");
    expect(mocks.savePluginCredentialAccount).not.toHaveBeenCalled();
  });

  it("plugin:credentials.get 多账号且未选择 → 弹宿主选账号弹层并保存选择后回值", async () => {
    const accounts = [
      { site: "bilibili", id: "a1", name: "主号", primary: true },
      { site: "bilibili", id: "a2", name: "小号", primary: false },
    ];
    mocks.fetchPluginCredentialBundle.mockResolvedValue({
      sites: { bilibili: { cookie: "default-cookie" } },
      accounts: { bilibili: accounts },
      selection: {},
    });
    mocks.savePluginCredentialAccount.mockResolvedValue({
      sites: { bilibili: { cookie: "picked-cookie" } },
      accounts: { bilibili: accounts },
      selection: { bilibili: "a2" },
    });
    const pickCredentialAccount = vi.fn().mockResolvedValue("a2");
    const { bridge, frame } = setup({
      permissions: ["credentials"],
      pickCredentialAccount,
    });
    bridge.handleMessage(
      pluginMessage("plugin:credentials.get", { id: "c3", site: "bilibili" }, frame.win),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        {
          type: "host:credentials.result",
          payload: { id: "c3", values: { cookie: "picked-cookie" } },
        },
        "*",
      ),
    );
    expect(pickCredentialAccount).toHaveBeenCalledWith({
      pluginId: "annotate",
      site: "bilibili",
      accounts,
    });
    expect(mocks.savePluginCredentialAccount).toHaveBeenCalledWith("annotate", "bilibili", "a2");
  });

  it("plugin:credentials.get 多账号弹层取消 → 返回错误，不保存选择", async () => {
    const accounts = [
      { site: "bilibili", id: "a1", name: "主号", primary: true },
      { site: "bilibili", id: "a2", name: "小号", primary: false },
    ];
    mocks.fetchPluginCredentialBundle.mockResolvedValue({
      sites: { bilibili: { cookie: "default-cookie" } },
      accounts: { bilibili: accounts },
      selection: {},
    });
    const { bridge, frame } = setup({
      permissions: ["credentials"],
      pickCredentialAccount: vi.fn().mockResolvedValue(null),
    });
    bridge.handleMessage(
      pluginMessage("plugin:credentials.get", { id: "c4", site: "bilibili" }, frame.win),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        {
          type: "host:credentials.result",
          payload: { id: "c4", error: "credential selection cancelled" },
        },
        "*",
      ),
    );
    expect(mocks.savePluginCredentialAccount).not.toHaveBeenCalled();
  });

  it("plugin:credentials.set 透传任意字段 map，回写后回读该站点字段", async () => {
    mocks.savePluginCredential.mockResolvedValue({
      "custom-site": { cookie: "cookie-val", apiKey: "key-10" },
    });
    const { bridge, frame } = setup({ permissions: ["credentials"] });
    bridge.handleMessage(
      pluginMessage(
        "plugin:credentials.set",
        { id: "c5", site: "custom-site", values: { cookie: "cookie-val", apiKey: "key-10" } },
        frame.win,
      ),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        {
          type: "host:credentials.result",
          payload: { id: "c5", values: { cookie: "cookie-val", apiKey: "key-10" } },
        },
        "*",
      ),
    );
    expect(mocks.savePluginCredential).toHaveBeenCalledWith("annotate", "custom-site", {
      cookie: "cookie-val",
      apiKey: "key-10",
    });
  });

  it("plugin:loginVerify 需要 credentials 权限：createSession / resume 无权限直接拒绝", async () => {
    const { bridge, frame } = setup({ permissions: ["settings"] });
    bridge.handleMessage(
      pluginMessage(
        "plugin:loginVerify.createSession",
        { id: "v1", descriptor: { actionId: "login.verify", origin: "https://www.zhihu.com" } },
        frame.win,
      ),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        {
          type: "host:loginVerify.result",
          payload: { id: "v1", error: "permission denied: credentials" },
        },
        "*",
      ),
    );
    bridge.handleMessage(
      pluginMessage(
        "plugin:loginVerify.resume",
        { id: "v2", token: "tok-1" },
        frame.win,
      ),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        {
          type: "host:loginVerify.result",
          payload: { id: "v2", error: "permission denied: credentials" },
        },
        "*",
      ),
    );
    expect(mocks.createPluginLoginVerifySession).not.toHaveBeenCalled();
    expect(mocks.resumePluginLoginVerify).not.toHaveBeenCalled();
  });

  it("plugin:loginVerify.createSession 签发代理会话，resume 续扫回传结果", async () => {
    mocks.createPluginLoginVerifySession.mockResolvedValue({
      token: "tok",
      url: "/api/plugin-login-verify/tok",
      expiresAt: "2027-01-01T00:00:00Z",
    });
    mocks.resumePluginLoginVerify.mockResolvedValue({ kind: "qr", payload: { image: "data:image/png;base64,AA==", poll: { actionId: "login.poll", params: { qrcodeKey: "k2" } } } });
    const { bridge, frame } = setup({ permissions: ["credentials"] });
    bridge.handleMessage(
      pluginMessage(
        "plugin:loginVerify.createSession",
        { id: "v3", descriptor: { actionId: "login.verify", origin: "https://www.zhihu.com" } },
        frame.win,
      ),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        {
          type: "host:loginVerify.result",
          payload: { id: "v3", session: { token: "tok", url: "/api/plugin-login-verify/tok", expiresAt: "2027-01-01T00:00:00Z" } },
        },
        "*",
      ),
    );
    expect(mocks.createPluginLoginVerifySession).toHaveBeenCalledWith("annotate", {
      actionId: "login.verify",
      origin: "https://www.zhihu.com",
      lang: "zh",
    });
    bridge.handleMessage(
      pluginMessage(
        "plugin:loginVerify.resume",
        { id: "v4", token: "tok" },
        frame.win,
      ),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        {
          type: "host:loginVerify.result",
          payload: {
            id: "v4",
            result: { kind: "qr", payload: { image: "data:image/png;base64,AA==", poll: { actionId: "login.poll", params: { qrcodeKey: "k2" } } } },
          },
        },
        "*",
      ),
    );
    expect(mocks.resumePluginLoginVerify).toHaveBeenCalledWith("annotate", "tok");
  });

  it("plugin:tasks.submit 提交后台任务，回 host:tasks.result 的 task", async () => {
    mocks.submitPluginTask.mockResolvedValue({ id: "t1", status: "queued" });
    const { bridge, frame } = setup();
    bridge.handleMessage(
      pluginMessage("plugin:tasks.submit", { id: "k1", handler: "render", input: { a: 1 } }, frame.win),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        { type: "host:tasks.result", payload: { id: "k1", task: { id: "t1", status: "queued" } } },
        "*",
      ),
    );
    expect(mocks.submitPluginTask).toHaveBeenCalledWith("annotate", "render", { a: 1 });
  });

  it("plugin:tasks.get 按任务 id 查询状态", async () => {
    mocks.fetchPluginTask.mockResolvedValue({ id: "t2", status: "done" });
    const { bridge, frame } = setup();
    bridge.handleMessage(
      pluginMessage("plugin:tasks.get", { id: "k2", taskId: "t2" }, frame.win),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        { type: "host:tasks.result", payload: { id: "k2", task: { id: "t2", status: "done" } } },
        "*",
      ),
    );
    expect(mocks.fetchPluginTask).toHaveBeenCalledWith("annotate", "t2");
  });

  it("plugin:tasks.cancel 取消任务", async () => {
    mocks.cancelPluginTask.mockResolvedValue(undefined);
    const { bridge, frame } = setup();
    bridge.handleMessage(
      pluginMessage("plugin:tasks.cancel", { id: "k3", taskId: "t3" }, frame.win),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        { type: "host:tasks.result", payload: { id: "k3", task: { id: "t3", status: "cancelled" } } },
        "*",
      ),
    );
    expect(mocks.cancelPluginTask).toHaveBeenCalledWith("annotate", "t3");
  });

  it("plugin:tasks.list 回任务数组", async () => {
    mocks.fetchPluginTasks.mockResolvedValue([{ id: "t4", status: "queued" }]);
    const { bridge, frame } = setup();
    bridge.handleMessage(pluginMessage("plugin:tasks.list", { id: "k4" }, frame.win));
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        { type: "host:tasks.result", payload: { id: "k4", tasks: [{ id: "t4", status: "queued" }] } },
        "*",
      ),
    );
    expect(mocks.fetchPluginTasks).toHaveBeenCalledWith("annotate");
  });

  it("plugin:tasks.submit 缺 handler → error；get/cancel 缺 taskId → error，都不打接口", async () => {
    const { bridge, frame } = setup();
    bridge.handleMessage(pluginMessage("plugin:tasks.submit", { id: "k5" }, frame.win));
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        { type: "host:tasks.result", payload: { id: "k5", error: "handler is required" } },
        "*",
      ),
    );
    bridge.handleMessage(pluginMessage("plugin:tasks.get", { id: "k6" }, frame.win));
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        { type: "host:tasks.result", payload: { id: "k6", error: "taskId is required" } },
        "*",
      ),
    );
    expect(mocks.submitPluginTask).not.toHaveBeenCalled();
    expect(mocks.fetchPluginTask).not.toHaveBeenCalled();
  });
});

describe("createPluginBridge · 沙箱桥原语（clipboard / external / file）", () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it("plugin:clipboard.write 走 execCommand 回退并回 value=true；超 1MiB 拒绝", async () => {
    const execCommand = vi.fn(() => true);
    Object.defineProperty(document, "execCommand", {
      value: execCommand,
      configurable: true,
    });
    const previousFocus = document.createElement("button");
    document.body.appendChild(previousFocus);
    previousFocus.focus();
    const { bridge, frame } = setup();
    bridge.handleMessage(
      pluginMessage("plugin:clipboard.write", { id: "c1", text: "复制我" }, frame.win),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        { type: "host:data.result", payload: { id: "c1", value: true } },
        "*",
      ),
    );
    expect(execCommand).toHaveBeenCalledWith("copy");
    expect(document.activeElement).toBe(previousFocus);
    previousFocus.remove();

    const big = "x".repeat(1024 * 1024 + 1);
    bridge.handleMessage(
      pluginMessage("plugin:clipboard.write", { id: "c2", text: big }, frame.win),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        {
          type: "host:data.result",
          payload: { id: "c2", error: "text too large (max 1 MiB)" },
        },
        "*",
      ),
    );
  });

  it("plugin:clipboard.write 优先 navigator.clipboard.writeText（成功时不走 execCommand 回退）", async () => {
    const writeText = vi.fn().mockResolvedValue(undefined);
    Object.defineProperty(navigator, "clipboard", {
      value: { writeText },
      configurable: true,
    });
    const execCommand = vi.fn(() => true);
    Object.defineProperty(document, "execCommand", { value: execCommand, configurable: true });
    const { bridge, frame } = setup();
    bridge.handleMessage(
      pluginMessage("plugin:clipboard.write", { id: "c0", text: "hello" }, frame.win),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        { type: "host:data.result", payload: { id: "c0", value: true } },
        "*",
      ),
    );
    expect(writeText).toHaveBeenCalledWith("hello");
    expect(execCommand).not.toHaveBeenCalled();
  });

  it("plugin:external.open 只放行 http/https 并以 noopener,noreferrer 打开（返回 null 也视为成功）", async () => {
    // 按 HTML 规范，带 noopener 的 window.open 一律返回 null；不能因此判失败。
    const open = vi.fn(() => null);
    Object.defineProperty(window, "open", { value: open, configurable: true });
    const { bridge, frame } = setup();
    bridge.handleMessage(
      pluginMessage("plugin:external.open", { id: "o1", url: "https://example.com/a" }, frame.win),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        { type: "host:data.result", payload: { id: "o1", value: true } },
        "*",
      ),
    );
    expect(open).toHaveBeenCalledWith("https://example.com/a", "_blank", "noopener,noreferrer");

    bridge.handleMessage(
      pluginMessage("plugin:external.open", { id: "o2", url: "javascript:alert(1)" }, frame.win),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        {
          type: "host:data.result",
          payload: { id: "o2", error: "invalid url: only absolute http/https url is allowed" },
        },
        "*",
      ),
    );
    expect(open).toHaveBeenCalledTimes(1);
  });

  it("plugin:file.save 触发 Blob 下载并清洗文件名；超 10MiB 拒绝", async () => {
    let savedBlob: Blob | null = null;
    const createObjectURL = vi.fn((blob: Blob) => {
      savedBlob = blob;
      return "blob:mock";
    });
    const revokeObjectURL = vi.fn();
    Object.defineProperty(URL, "createObjectURL", { value: createObjectURL, configurable: true });
    Object.defineProperty(URL, "revokeObjectURL", { value: revokeObjectURL, configurable: true });
    const downloads: string[] = [];
    const click = vi.spyOn(HTMLAnchorElement.prototype, "click").mockImplementation(function (
      this: HTMLAnchorElement,
    ) {
      downloads.push(this.download);
    });
    const { bridge, frame } = setup();
    bridge.handleMessage(
      pluginMessage(
        "plugin:file.save",
        { id: "f1", filename: "../../notes/a:b?.md", content: "# hi", mime: "text/markdown" },
        frame.win,
      ),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        { type: "host:data.result", payload: { id: "f1", value: true } },
        "*",
      ),
    );
    expect(createObjectURL).toHaveBeenCalledTimes(1);
    expect(click).toHaveBeenCalledTimes(1);
    expect(downloads).toEqual(["a_b_.md"]);
    expect((savedBlob as Blob | null)?.type).toBe("text/markdown");

    const big = "x".repeat(10 * 1024 * 1024 + 1);
    bridge.handleMessage(
      pluginMessage("plugin:file.save", { id: "f2", filename: "big.txt", content: big }, frame.win),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        {
          type: "host:data.result",
          payload: { id: "f2", error: "file too large (max 10 MiB)" },
        },
        "*",
      ),
    );
    click.mockRestore();
  });
});

describe("plugin:hostEffects.apply/read：宿主效果通用通道", () => {
  const CAP = "test.cap";
  const EFFECT = "test.effect";

  function grantsFor(capability: string, granted: boolean, builtin = false) {
    return {
      builtin,
      capabilities: [capability],
      capabilityEntries: [{ value: capability, granted, source: granted ? "user" : null }],
    };
  }

  beforeEach(() => {
    vi.clearAllMocks();
    resetHostEffects();
    registerHostEffect({
      effect: EFFECT,
      capability: CAP,
      apply: async () => ({ applied: 1, skipped: 0, failed: 0 }),
      isApplied: () => false,
      read: () => ({ hello: 1 }),
    });
  });

  it("已声明且已授权 → apply 回 {applied, skipped, failed}", async () => {
    const { bridge, frame } = setup({ permissions: [CAP] });
    mocks.fetchPluginGrants.mockResolvedValue(grantsFor(CAP, true));
    bridge.handleMessage(
      pluginMessage("plugin:hostEffects.apply", { id: "h1", effect: EFFECT, input: { a: 1 } }, frame.win),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        {
          type: "host:hostEffects.result",
          payload: { id: "h1", result: { applied: 1, skipped: 0, failed: 0 } },
        },
        "*",
      ),
    );
  });

  it("未声明权限 → permission denied，不查 grants", async () => {
    const { bridge, frame } = setup({ permissions: [] });
    bridge.handleMessage(
      pluginMessage("plugin:hostEffects.apply", { id: "h2", effect: EFFECT }, frame.win),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        {
          type: "host:hostEffects.result",
          payload: { id: "h2", error: `permission denied: ${CAP}` },
        },
        "*",
      ),
    );
    expect(mocks.fetchPluginGrants).not.toHaveBeenCalled();
  });

  it("已声明但未授权 → permission denied", async () => {
    const { bridge, frame } = setup({ permissions: [CAP] });
    mocks.fetchPluginGrants.mockResolvedValue(grantsFor(CAP, false));
    bridge.handleMessage(
      pluginMessage("plugin:hostEffects.apply", { id: "h3", effect: EFFECT }, frame.win),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        {
          type: "host:hostEffects.result",
          payload: { id: "h3", error: `permission denied: ${CAP}` },
        },
        "*",
      ),
    );
  });

  it("未知 effect → unknown effect", async () => {
    const { bridge, frame } = setup({ permissions: [] });
    bridge.handleMessage(
      pluginMessage("plugin:hostEffects.apply", { id: "h4", effect: "no.such" }, frame.win),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        {
          type: "host:hostEffects.result",
          payload: { id: "h4", error: "unknown effect" },
        },
        "*",
      ),
    );
    expect(mocks.fetchPluginGrants).not.toHaveBeenCalled();
  });

  it("read 回读执行器当前入参", async () => {
    const { bridge, frame } = setup({ permissions: [CAP] });
    mocks.fetchPluginGrants.mockResolvedValue(grantsFor(CAP, true));
    bridge.handleMessage(
      pluginMessage("plugin:hostEffects.read", { id: "h5", effect: EFFECT }, frame.win),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        {
          type: "host:hostEffects.result",
          payload: { id: "h5", input: { hello: 1 } },
        },
        "*",
      ),
    );
  });

  it("执行器无 read 能力 → input null", async () => {
    resetHostEffects();
    registerHostEffect({
      effect: "no.read",
      capability: CAP,
      apply: async () => ({ applied: 0, skipped: 0, failed: 0 }),
      isApplied: () => false,
    });
    const { bridge, frame } = setup({ permissions: [CAP] });
    mocks.fetchPluginGrants.mockResolvedValue(grantsFor(CAP, true));
    bridge.handleMessage(
      pluginMessage("plugin:hostEffects.read", { id: "h9", effect: "no.read" }, frame.win),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        {
          type: "host:hostEffects.result",
          payload: { id: "h9", input: null },
        },
        "*",
      ),
    );
  });

  it("授权查询按 bridge 实例缓存：连续两次 apply 只查一次 grants", async () => {
    const { bridge, frame } = setup({ permissions: [CAP] });
    mocks.fetchPluginGrants.mockResolvedValue(grantsFor(CAP, true));
    bridge.handleMessage(
      pluginMessage("plugin:hostEffects.apply", { id: "h6", effect: EFFECT }, frame.win),
    );
    bridge.handleMessage(
      pluginMessage("plugin:hostEffects.apply", { id: "h7", effect: EFFECT }, frame.win),
    );
    await waitFor(() => expect(frame.postMessage).toHaveBeenCalledTimes(2));
    expect(mocks.fetchPluginGrants).toHaveBeenCalledTimes(1);
  });

  it("缺 effect → error", async () => {
    const { bridge, frame } = setup({ permissions: [] });
    bridge.handleMessage(pluginMessage("plugin:hostEffects.apply", { id: "h8" }, frame.win));
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        {
          type: "host:hostEffects.result",
          payload: { id: "h8", error: "effect is required" },
        },
        "*",
      ),
    );
  });
});

describe("createPluginBridge · 条目状态写入与设置跳转", () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  it("plugin:entries.setRead 成功：按 entries:write 门禁写已读，回 value=true", async () => {
    mocks.setPluginEntryRead.mockResolvedValue(undefined);
    const { bridge, frame } = setup({ permissions: ["entries:write"] });
    bridge.handleMessage(
      pluginMessage("plugin:entries.setRead", { id: "r1", entryId: "e1", read: true }, frame.win),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        { type: "host:data.result", payload: { id: "r1", value: true } },
        "*",
      ),
    );
    expect(mocks.setPluginEntryRead).toHaveBeenCalledWith("annotate", "e1", true);
    expect(mocks.setPluginEntryStarred).not.toHaveBeenCalled();
  });

  it("plugin:entries.setStarred 非 true 一律按 false 归一", async () => {
    mocks.setPluginEntryStarred.mockResolvedValue(undefined);
    const { bridge, frame } = setup({ permissions: ["entries:write"] });
    bridge.handleMessage(
      pluginMessage("plugin:entries.setStarred", { id: "s1", entryId: "e2", starred: "yes" }, frame.win),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        { type: "host:data.result", payload: { id: "s1", value: true } },
        "*",
      ),
    );
    expect(mocks.setPluginEntryStarred).toHaveBeenCalledWith("annotate", "e2", false);
  });

  it("没有 entries:write 权限 → permission denied，不打接口", async () => {
    const { bridge, frame } = setup({ permissions: ["entries:read"] });
    bridge.handleMessage(
      pluginMessage("plugin:entries.setRead", { id: "r2", entryId: "e1", read: false }, frame.win),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        { type: "host:data.result", payload: { id: "r2", error: "permission denied: entries:write" } },
        "*",
      ),
    );
    expect(mocks.setPluginEntryRead).not.toHaveBeenCalled();
  });

  it("缺 entryId → error，不打接口", async () => {
    const { bridge, frame } = setup({ permissions: ["entries:write"] });
    bridge.handleMessage(
      pluginMessage("plugin:entries.setStarred", { id: "s2", starred: true }, frame.win),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        { type: "host:data.result", payload: { id: "s2", error: "entryId is required" } },
        "*",
      ),
    );
    expect(mocks.setPluginEntryStarred).not.toHaveBeenCalled();
  });

  it("plugin:entries.setStarred 无 entries:write 权限 → 拒绝且不打星标接口", async () => {
    const { bridge, frame } = setup({ permissions: ["entries:read"] });
    bridge.handleMessage(
      pluginMessage("plugin:entries.setStarred", { id: "s3", entryId: "e2", starred: true }, frame.win),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        { type: "host:data.result", payload: { id: "s3", error: "permission denied: entries:write" } },
        "*",
      ),
    );
    expect(mocks.setPluginEntryStarred).not.toHaveBeenCalled();
    expect(mocks.setPluginEntryRead).not.toHaveBeenCalled();
  });

  it("plugin:entries.setRead 显式 false 原样透传给写接口", async () => {
    mocks.setPluginEntryRead.mockResolvedValue(undefined);
    const { bridge, frame } = setup({ permissions: ["entries:write"] });
    bridge.handleMessage(
      pluginMessage("plugin:entries.setRead", { id: "r3", entryId: "e1", read: false }, frame.win),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        { type: "host:data.result", payload: { id: "r3", value: true } },
        "*",
      ),
    );
    expect(mocks.setPluginEntryRead).toHaveBeenCalledWith("annotate", "e1", false);
  });

  it("plugin:entries.setStarred 真值路径：true 透传写接口并回 value=true", async () => {
    mocks.setPluginEntryStarred.mockResolvedValue(undefined);
    const { bridge, frame } = setup({ permissions: ["entries:write"] });
    bridge.handleMessage(
      pluginMessage("plugin:entries.setStarred", { id: "s4", entryId: "e2", starred: true }, frame.win),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        { type: "host:data.result", payload: { id: "s4", value: true } },
        "*",
      ),
    );
    expect(mocks.setPluginEntryStarred).toHaveBeenCalledWith("annotate", "e2", true);
  });

  it("写接口 reject → 错误回传到回执，不吞掉", async () => {
    mocks.setPluginEntryRead.mockRejectedValue(new Error("network down"));
    const { bridge, frame } = setup({ permissions: ["entries:write"] });
    bridge.handleMessage(
      pluginMessage("plugin:entries.setRead", { id: "r4", entryId: "e1", read: true }, frame.win),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        {
          type: "host:data.result",
          payload: { id: "r4", error: "network down" },
        },
        "*",
      ),
    );
  });

  it("plugin:navigate settings: true 打开宿主设置；viewId / entryId 优先", () => {
    const navigate = vi.fn();
    const { bridge, frame } = setup({ navigate });

    bridge.handleMessage(pluginMessage("plugin:navigate", { settings: true }, frame.win));
    expect(navigate).toHaveBeenLastCalledWith({ settings: true });

    bridge.handleMessage(pluginMessage("plugin:navigate", { entryId: "e9", settings: true }, frame.win));
    expect(navigate).toHaveBeenLastCalledWith({ entryId: "e9" });

    bridge.handleMessage(pluginMessage("plugin:navigate", { viewId: "stats", entryId: "e9" }, frame.win));
    expect(navigate).toHaveBeenLastCalledWith({ viewId: "stats" });
  });

  it("未接 navigate 回调时忽略，不抛错", () => {
    const { bridge, frame } = setup();
    expect(() =>
      bridge.handleMessage(pluginMessage("plugin:navigate", { settings: true }, frame.win)),
    ).not.toThrow();
  });
});
