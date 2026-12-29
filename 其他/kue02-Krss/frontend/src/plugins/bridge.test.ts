import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import { waitFor } from "@testing-library/react";
import { createPluginBridge } from "./bridge";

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
  fetchPluginCredentials: vi.fn(),
  savePluginCredential: vi.fn(),
  getEntry: vi.fn(),
  showToast: vi.fn(),
  fetchPluginContributions: vi.fn(),
  invokePluginAction: vi.fn(),
  listEntries: vi.fn(),
  listFeeds: vi.fn(),
  listFolders: vi.fn(),
}));

vi.mock("./api", () => ({
  fetchPluginData: mocks.fetchPluginData,
  putPluginData: mocks.putPluginData,
  listPluginData: mocks.listPluginData,
  deletePluginData: mocks.deletePluginData,
  fetchPluginSettings: mocks.fetchPluginSettings,
  savePluginSettings: mocks.savePluginSettings,
  fetchPluginCredentials: mocks.fetchPluginCredentials,
  savePluginCredential: mocks.savePluginCredential,
  fetchPluginContributions: mocks.fetchPluginContributions,
  invokePluginAction: mocks.invokePluginAction,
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

  it("plugin:entries.query 成功：只回白名单字段（不含正文），filter 单值下推", async () => {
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
          content: "SECRET-BODY",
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
              { id: "e1", title: "T", url: "https://b/1", feedId: 7, contentType: "video", date: "2026-01-01", author: "A" },
            ],
          },
        },
        "*",
      ),
    );
    const entries = lastPayload(frame, "host:entries.query.result")?.entries as Record<string, unknown>[];
    expect(entries[0]).not.toHaveProperty("content");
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

  it("plugin:credentials.get site 非字符串 → 本地拒绝，不回读", async () => {
    const { bridge, frame } = setup({ permissions: ["settings"] });
    bridge.handleMessage(pluginMessage("plugin:credentials.get", { id: "c1", site: 123 }, frame.win));
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        { type: "host:credentials.result", payload: { id: "c1", error: "site is required" } },
        "*",
      ),
    );
  });

  it("plugin:credentials.get 回该站点全部字段（cookie/token/apiKey 等任意字段通用）", async () => {
    mocks.fetchPluginCredentials.mockResolvedValue({
      "custom-site": { cookie: "cookie-val", apiKey: "key-9" },
    });
    const { bridge, frame } = setup({ permissions: ["settings"] });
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
    expect(mocks.fetchPluginCredentials).toHaveBeenCalledWith("annotate");
  });

  it("plugin:credentials.set 透传任意字段 map，回写后回读该站点字段", async () => {
    mocks.savePluginCredential.mockResolvedValue({
      "custom-site": { cookie: "cookie-val", apiKey: "key-10" },
    });
    const { bridge, frame } = setup({ permissions: ["settings"] });
    bridge.handleMessage(
      pluginMessage(
        "plugin:credentials.set",
        { id: "c3", site: "custom-site", values: { cookie: "cookie-val", apiKey: "key-10" } },
        frame.win,
      ),
    );
    await waitFor(() =>
      expect(frame.postMessage).toHaveBeenCalledWith(
        {
          type: "host:credentials.result",
          payload: { id: "c3", values: { cookie: "cookie-val", apiKey: "key-10" } },
        },
        "*",
      ),
    );
    expect(mocks.savePluginCredential).toHaveBeenCalledWith("annotate", "custom-site", {
      cookie: "cookie-val",
      apiKey: "key-10",
    });
  });
});
