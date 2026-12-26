import {
  cleanup,
  fireEvent,
  render,
  screen,
  waitFor,
} from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { NetworkSettings } from "./NetworkSettings";

const api = vi.hoisted(() => ({
  getNetworkSettings: vi.fn(),
  updateNetworkSettings: vi.fn(),
  testNetworkProxy: vi.fn(),
  getProxyMemory: vi.fn(),
  clearProxyMemory: vi.fn(),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

vi.mock("@/api", () => ({
  getNetworkSettings: api.getNetworkSettings,
  updateNetworkSettings: api.updateNetworkSettings,
  testNetworkProxy: api.testNetworkProxy,
  getProxyMemory: api.getProxyMemory,
  clearProxyMemory: api.clearProxyMemory,
}));

vi.mock("@/hooks/useProxySources", () => ({
  useProxySources: () => ({ data: undefined }),
}));

vi.mock("@/components/settings/ProxyRulesSection", () => ({
  ProxyRulesSection: () => null,
}));

vi.mock("@/components/settings/ProxyOverrideManager", () => ({
  ProxyOverrideManager: () => null,
}));

const baseSettings = {
  enabled: false,
  type: "http" as const,
  host: "127.0.0.1",
  port: 7890,
  username: "",
  password: "",
  ipStack: "default" as const,
  mode: "smart" as const,
};

const memoryItems = [
  { host: "api.bilibili.com", mode: "direct" as const },
  { host: "www.google.com", mode: "proxy" as const },
  { host: "pbs.twimg.com", mode: "proxy" as const },
];

beforeEach(() => {
  cleanup();
  vi.clearAllMocks();
  api.getNetworkSettings.mockResolvedValue({ ...baseSettings });
  api.updateNetworkSettings.mockResolvedValue({});
  api.testNetworkProxy.mockResolvedValue({ success: true, message: "ok" });
  api.getProxyMemory.mockResolvedValue(memoryItems);
  api.clearProxyMemory.mockResolvedValue({ cleared: 3 });
});

function renderSettings() {
  return render(<NetworkSettings />);
}

function buttonByName(name: string): HTMLButtonElement {
  return screen.getByRole("button", { name }) as HTMLButtonElement;
}

describe("NetworkSettings · 智能代理记忆", () => {
  it("智能模式：摘要显示记忆计数，域名不再直接铺在页面上", async () => {
    renderSettings();
    await screen.findByText("settings.proxy_memory_summary");
    // 弹层未打开时域名不出现在设置页
    expect(screen.queryByText("api.bilibili.com")).toBeNull();
    expect(screen.queryByText("www.google.com")).toBeNull();

    expect(buttonByName("settings.proxy_memory_clear").disabled).toBe(false);
    expect(buttonByName("settings.proxy_memory_view").disabled).toBe(false);
  });

  it("查看弹层列出全部域名与直连 / 代理结论", async () => {
    renderSettings();
    await screen.findByText("settings.proxy_memory_summary");
    fireEvent.click(buttonByName("settings.proxy_memory_view"));

    const dialog = await screen.findByRole("dialog");
    expect(dialog).toBeTruthy();
    expect(screen.getByText("api.bilibili.com")).toBeTruthy();
    expect(screen.getByText("www.google.com")).toBeTruthy();
    expect(screen.getByText("pbs.twimg.com")).toBeTruthy();
    expect(
      screen.getAllByText("settings.proxy_memory_mode_proxy"),
    ).toHaveLength(2);
    expect(
      screen.getAllByText("settings.proxy_memory_mode_direct"),
    ).toHaveLength(1);

    fireEvent.click(buttonByName("actions.close"));
    await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
  });

  it("空态：摘要显示空文案，清空禁用，弹层内展示空态", async () => {
    api.getProxyMemory.mockResolvedValue([]);
    renderSettings();
    await screen.findByText("settings.proxy_memory_empty");

    expect(buttonByName("settings.proxy_memory_clear").disabled).toBe(true);
    const viewBtn = buttonByName("settings.proxy_memory_view");
    expect(viewBtn.disabled).toBe(false);

    fireEvent.click(viewBtn);
    const dialog = await screen.findByRole("dialog");
    expect(
      dialog.querySelector(".py-4.text-muted-foreground")?.textContent,
    ).toBe("settings.proxy_memory_empty");
  });

  it("加载态：摘要显示加载中，查看 / 清空均禁用", async () => {
    let resolveMemory: (value: typeof memoryItems) => void = () => {};
    api.getProxyMemory.mockImplementation(
      () =>
        new Promise<typeof memoryItems>((resolve) => {
          resolveMemory = resolve;
        }),
    );
    renderSettings();

    await screen.findByText("entry.loading");
    expect(buttonByName("settings.proxy_memory_clear").disabled).toBe(true);
    expect(buttonByName("settings.proxy_memory_view").disabled).toBe(true);

    resolveMemory(memoryItems);
  });

  it("清空记忆：调用 clearProxyMemory，摘要回到空态且清空禁用", async () => {
    renderSettings();
    await screen.findByText("settings.proxy_memory_summary");

    fireEvent.click(buttonByName("settings.proxy_memory_clear"));
    await waitFor(() =>
      expect(api.clearProxyMemory).toHaveBeenCalledTimes(1),
    );
    await screen.findByText("settings.proxy_memory_empty");
    expect(buttonByName("settings.proxy_memory_clear").disabled).toBe(true);
  });

  it("弹层打开时焦点进入，Esc 关闭后焦点归还触发按钮", async () => {
    renderSettings();
    await screen.findByText("settings.proxy_memory_summary");
    const trigger = buttonByName("settings.proxy_memory_view");
    trigger.focus();
    fireEvent.click(trigger);

    const dialog = await screen.findByRole("dialog");
    await waitFor(() =>
      expect(dialog.contains(document.activeElement)).toBe(true),
    );

    fireEvent.keyDown(dialog, { key: "Escape" });
    await waitFor(() => expect(screen.queryByRole("dialog")).toBeNull());
    await waitFor(() => expect(document.activeElement).toBe(trigger));
  });

  it("390px 窄屏下弹层可打开，列表区域可滚动", async () => {
    const originalWidth = window.innerWidth;
    Object.defineProperty(window, "innerWidth", {
      configurable: true,
      value: 390,
    });
    try {
      renderSettings();
      await screen.findByText("settings.proxy_memory_summary");
      fireEvent.click(buttonByName("settings.proxy_memory_view"));
      const dialog = await screen.findByRole("dialog");
      expect(
        dialog.querySelector('[data-slot="proxy-memory-scroll"]'),
      ).toBeTruthy();
    } finally {
      Object.defineProperty(window, "innerWidth", {
        configurable: true,
        value: originalWidth,
      });
    }
  });
});

describe("NetworkSettings · 代理配置折叠", () => {
  it("默认收起：摘要显示类型 / 地址 / 已保存，编辑区未展开", async () => {
    renderSettings();
    const head = await screen.findByRole("button", {
      name: /HTTP · 127\.0\.0\.1:7890 · settings\.saved/,
    });
    expect(head.getAttribute("aria-expanded")).toBe("false");
    expect(screen.queryByLabelText("settings.proxy_host")).toBeNull();
  });

  it("代理启用时配置区同样默认收起", async () => {
    api.getNetworkSettings.mockResolvedValue({
      ...baseSettings,
      enabled: true,
    });
    renderSettings();
    const head = await screen.findByRole("button", {
      name: /HTTP · 127\.0\.0\.1:7890/,
    });
    expect(head.getAttribute("aria-expanded")).toBe("false");
  });

  it("展开编辑、收起再展开保留未保存改动，保存后回到已保存", async () => {
    renderSettings();
    const head = await screen.findByRole("button", {
      name: /HTTP · 127\.0\.0\.1:7890/,
    });
    fireEvent.click(head);

    const hostInput = (await screen.findByLabelText(
      "settings.proxy_host",
    )) as HTMLInputElement;
    fireEvent.change(hostInput, { target: { value: "10.0.0.2" } });
    await screen.findByRole("button", {
      name: /10\.0\.0\.2:7890 · settings\.proxy_config_summary_unsaved/,
    });

    // 收起（点编辑区里的明确收起按钮）
    const collapseButtons = screen.getAllByRole("button", {
      name: "settings.proxy_collapse",
    });
    fireEvent.click(
      collapseButtons[collapseButtons.length - 1] as HTMLElement,
    );
    expect(screen.queryByLabelText("settings.proxy_host")).toBeNull();

    // 再展开，草稿仍在
    fireEvent.click(
      await screen.findByRole("button", { name: /settings\.proxy_config_edit/ }),
    );
    const hostInputAgain = (await screen.findByLabelText(
      "settings.proxy_host",
    )) as HTMLInputElement;
    expect(hostInputAgain.value).toBe("10.0.0.2");

    fireEvent.click(buttonByName("settings.save"));
    await waitFor(() =>
      expect(api.updateNetworkSettings).toHaveBeenCalledTimes(1),
    );
    await screen.findByRole("button", {
      name: /10\.0\.0\.2:7890 · settings\.saved/,
    });
  });

  it("测试连接可用并展示返回结果", async () => {
    renderSettings();
    const head = await screen.findByRole("button", {
      name: /HTTP · 127\.0\.0\.1:7890/,
    });
    fireEvent.click(head);

    fireEvent.click(
      await screen.findByRole("button", { name: "settings.proxy_test" }),
    );
    await waitFor(() =>
      expect(api.testNetworkProxy).toHaveBeenCalledTimes(1),
    );
    expect(await screen.findByText("ok")).toBeTruthy();
  });

  it("未填写主机 / 端口时给空摘要，仍可点开编辑", async () => {
    api.getNetworkSettings.mockResolvedValue({
      ...baseSettings,
      host: "",
      port: 0,
    });
    renderSettings();
    const head = await screen.findByRole("button", {
      name: /HTTP · .*settings\.proxy_config_summary_empty/,
    });
    expect(head.getAttribute("aria-expanded")).toBe("false");
    fireEvent.click(head);
    expect(await screen.findByLabelText("settings.proxy_host")).toBeTruthy();
  });
});
