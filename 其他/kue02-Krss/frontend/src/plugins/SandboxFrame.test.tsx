import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { SandboxFrame } from "./SandboxFrame";

/**
 * 56-25：沙箱 iframe 本身。
 *
 * bridge 的协议在 `bridge.test.ts` 里逐条测；这里只钉三件「宿主非做不可」的事：
 *   - `sandbox` 只能是 allow-scripts + allow-popups[-to-escape-sandbox]（多一个 `allow-same-origin` 沙箱就废了）；
 *   - `src` 指向插件自带的 UI 通道，且不吃 referrer；
 *   - onLoad 之后真的发 `host:init`，以及 `plugin:ui.confirm` 能走一趟 HeroUI 弹窗。
 */

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

const mocks = vi.hoisted(() => ({
  getEntry: vi.fn(),
  fetchPluginCredentialBundle: vi.fn(),
  savePluginCredentialAccount: vi.fn(),
}));
vi.mock("@/api", () => ({ getEntry: mocks.getEntry, request: vi.fn() }));
vi.mock("./api", async (importOriginal) => {
  const actual = await importOriginal<typeof import("./api")>();
  return {
    ...actual,
    fetchPluginCredentialBundle: mocks.fetchPluginCredentialBundle,
    savePluginCredentialAccount: mocks.savePluginCredentialAccount,
  };
});

/** 一个挂了 spy 的 contentWindow（jsdom 里 iframe 的 window 是真的，改不了 postMessage 的实现，只能 spy） */
function spyOnFrame(frame: HTMLElement): ReturnType<typeof vi.spyOn> {
  const win = (frame as HTMLIFrameElement).contentWindow;
  if (!win) throw new Error("iframe 没有 contentWindow");
  return vi.spyOn(win, "postMessage").mockImplementation(() => undefined);
}

function renderFrame(
  overrides: Partial<React.ComponentProps<typeof SandboxFrame>> = {},
) {
  const utils = render(
    <SandboxFrame
      pluginId="annotate"
      title="标注面板"
      permissions={["data"]}
      locale="zh"
      {...overrides}
    />,
  );
  const frame = utils.container.querySelector("iframe");
  if (!frame) throw new Error("没有渲染 iframe");
  return { ...utils, frame };
}

describe("SandboxFrame", () => {
  beforeEach(() => {
    vi.clearAllMocks();
  });

  afterEach(() => {
    cleanup();
    document.documentElement.style.removeProperty("--foreground");
    document.documentElement.classList.remove("dark");
  });

  it("沙箱属性：allow-scripts + 允许开新标签页（无 allow-same-origin）+ 不带 referrer", () => {
    const { frame } = renderFrame();

    expect(frame.getAttribute("sandbox")).toBe(
      "allow-scripts allow-popups allow-popups-to-escape-sandbox",
    );
    // 有 allow-same-origin 就等于把插件放进宿主源里（能读 localStorage 的 token）
    expect(frame.getAttribute("sandbox")).not.toContain("allow-same-origin");
    expect(frame.getAttribute("referrerpolicy")).toBe("no-referrer");
    expect(frame.getAttribute("title")).toBe("标注面板");
    expect(frame.getAttribute("src")).toBe("/api/plugins/annotate/ui/index.html");
  });

  it("插件 id / 入口里带特殊字符时逐段转义，不把路径拼断", () => {
    const { frame } = renderFrame({ pluginId: "my.plugin", page: "ui/index.html" });

    expect(frame.getAttribute("src")).toBe(
      "/api/plugins/my.plugin/ui/ui/index.html",
    );
  });

  it("onLoad → 给沙箱发 host:init（带主题变量与权限）", () => {
    document.documentElement.style.setProperty("--foreground", "#222222");
    const { frame } = renderFrame({
      permissions: ["data", "entries:read"],
      entry: { id: "2114685590489272320", title: "标题", url: "https://e.x/1" },
    });
    const postMessage = spyOnFrame(frame);

    fireEvent.load(frame);

    expect(postMessage).toHaveBeenCalledTimes(1);
    const [message, targetOrigin] = postMessage.mock.calls[0];
    expect(message.type).toBe("host:init");
    expect(message.payload.version).toBe(2);
    expect(message.payload.pluginId).toBe("annotate");
    expect(message.payload.permissions).toEqual(["data", "entries:read"]);
    expect(message.payload.theme["--foreground"]).toBe("#222222");
    expect(message.payload.entry).toEqual({
      id: "2114685590489272320",
      title: "标题",
      url: "https://e.x/1",
    });
    expect(targetOrigin).toBe("*");
  });

  it("onLoad → host:init 带当前订阅上下文 feed；未传时不带 feed 字段", () => {
    const { frame } = renderFrame({
      feed: { id: "f1", title: "B站", url: "https://b", type: "rss" },
    });
    const postMessage = spyOnFrame(frame);
    fireEvent.load(frame);

    expect(postMessage).toHaveBeenCalledTimes(1);
    const [message] = postMessage.mock.calls[0];
    expect(message.type).toBe("host:init");
    expect(message.payload.feed).toEqual({
      id: "f1",
      title: "B站",
      url: "https://b",
      type: "rss",
    });
  });

  it("context 经 host:init 注入；未传时不带 context 字段；plugin:ui.close 触发 onRequestClose", () => {
    const onRequestClose = vi.fn();
    const { frame } = renderFrame({
      context: { targetType: "folder", targetId: 12, targetName: "技术" },
      onRequestClose,
    });
    const postMessage = spyOnFrame(frame);
    fireEvent.load(frame);
    const init = postMessage.mock.calls[0]?.[0] as
      | { payload?: { context?: unknown } }
      | undefined;
    expect(init?.payload?.context).toEqual({
      targetType: "folder",
      targetId: 12,
      targetName: "技术",
    });
    const win = (frame as HTMLIFrameElement).contentWindow as Window;
    window.dispatchEvent(
      new MessageEvent("message", {
        source: win,
        data: { type: "plugin:ui.close", payload: {} },
      }),
    );
    expect(onRequestClose).toHaveBeenCalledTimes(1);
  });

  it("宿主切主题后发 host:event(type=theme)，插件只重新上色", async () => {
    document.documentElement.classList.remove("dark");
    const { frame } = renderFrame();
    const postMessage = spyOnFrame(frame);
    fireEvent.load(frame);
    expect(postMessage).toHaveBeenCalledTimes(1);

    document.documentElement.classList.add("dark");

    await waitFor(() => expect(postMessage).toHaveBeenCalledTimes(2));
    const second = postMessage.mock.calls[1]?.[0] as
      | { type?: string; payload?: { type?: string } }
      | undefined;
    expect(second?.type).toBe("host:event");
    expect(second?.payload?.type).toBe("theme");

    document.documentElement.classList.remove("dark");
  });

  it("data-theme 属性变化也触发 host:event；卸载后不再发", async () => {
    document.documentElement.removeAttribute("data-theme");
    const { frame, unmount } = renderFrame();
    const postMessage = spyOnFrame(frame);
    fireEvent.load(frame);
    expect(postMessage).toHaveBeenCalledTimes(1);

    document.documentElement.setAttribute("data-theme", "nord-dark");
    await waitFor(() => expect(postMessage).toHaveBeenCalledTimes(2));
    expect(
      (postMessage.mock.calls[1]?.[0] as { payload?: { type?: string } }).payload?.type,
    ).toBe("theme");
    document.documentElement.removeAttribute("data-theme");

    unmount();
    postMessage.mockClear();
    document.documentElement.classList.add("dark");
    await new Promise((resolve) => setTimeout(resolve, 20));
    expect(postMessage).not.toHaveBeenCalled();
    document.documentElement.classList.remove("dark");
  });

  it("仅切换语言时对已加载插件补发 host:event(locale 新值)", async () => {
    document.documentElement.classList.remove("dark");
    const { frame, rerender } = renderFrame({ locale: "zh" });
    const postMessage = spyOnFrame(frame);
    fireEvent.load(frame);
    expect(postMessage).toHaveBeenCalledTimes(1);

    rerender(
      <SandboxFrame
        pluginId="annotate"
        title="标注面板"
        permissions={["data"]}
        locale="en"
      />,
    );

    await waitFor(() => expect(postMessage).toHaveBeenCalledTimes(2));
    const second = postMessage.mock.calls[1]?.[0] as
      | { type?: string; payload?: { type?: string; locale?: string } }
      | undefined;
    expect(second?.type).toBe("host:event");
    expect(second?.payload?.type).toBe("theme");
    expect(second?.payload?.locale).toBe("en");
  });

  it("plugin:ui.confirm → 宿主用 HeroUI 弹窗问，点确认回 confirmed=true", async () => {
    const { frame } = renderFrame();
    const postMessage = spyOnFrame(frame);
    const win = (frame as HTMLIFrameElement).contentWindow as Window;

    window.dispatchEvent(
      new MessageEvent("message", {
        source: win,
        data: {
          type: "plugin:ui.confirm",
          payload: { id: "req-9", title: "删掉这条标注？", body: "删了就没了" },
        },
      }),
    );

    const heading = await screen.findByText("删掉这条标注？");
    expect(heading).toBeTruthy();
    expect(screen.getByText("删了就没了")).toBeTruthy();

    fireEvent.click(screen.getByText("actions.confirm"));

    await waitFor(() =>
      expect(postMessage).toHaveBeenCalledWith(
        { type: "host:confirm.result", payload: { id: "req-9", confirmed: true } },
        "*",
      ),
    );
  });

  it("plugin:credentials.get 多账号未选择 → 宿主弹选账号弹层，确认后保存并回凭证值", async () => {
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
    const { frame } = renderFrame({ permissions: ["credentials"] });
    const postMessage = spyOnFrame(frame);
    const win = (frame as HTMLIFrameElement).contentWindow as Window;
    fireEvent.load(frame);

    window.dispatchEvent(
      new MessageEvent("message", {
        source: win,
        data: {
          type: "plugin:credentials.get",
          payload: { id: "cred-1", site: "bilibili" },
        },
      }),
    );

    // 选账号弹层出现，默认高亮站点默认账号
    expect(await screen.findByText(/plugins\.credential_pick_title/)).toBeTruthy();
    const radio = screen.getByRole("radio", { name: /小号/ });
    fireEvent.click(radio);
    fireEvent.click(screen.getByText("plugins.credential_pick_confirm"));

    await waitFor(() =>
      expect(mocks.savePluginCredentialAccount).toHaveBeenCalledWith(
        "annotate",
        "bilibili",
        "a2",
      ),
    );
    await waitFor(() =>
      expect(postMessage).toHaveBeenCalledWith(
        {
          type: "host:credentials.result",
          payload: { id: "cred-1", values: { cookie: "picked-cookie" } },
        },
        "*",
      ),
    );
  });
});
