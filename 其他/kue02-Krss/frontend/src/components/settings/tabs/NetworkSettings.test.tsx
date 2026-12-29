import {
  act,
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

    // resolve 后组件内 .then(setMemory) 的状态更新要包在 act 里，避免出 act 告警
    await act(async () => {
      resolveMemory(memoryItems);
    });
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
    await act(async () => {
      trigger.focus();
    });
    fireEvent.click(trigger);
    const dialog = await screen.findByRole("dialog");
    await waitFor(() => expect(dialog.contains(document.activeElement)).toBe(true));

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
  it("默认收起：标题 + 类型 / 地址 / 已保存摘要同行，编辑区未展开", async () => {
    renderSettings();
    const head = await screen.findByRole("button", {
      name: /HTTP · 127\.0\.0\.1:7890 · settings\.saved/,
    });
    expect(head.getAttribute("aria-expanded")).toBe("false");
    expect(screen.getByText("settings.proxy_config_title")).toBeTruthy();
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

  it("展开后按行分隔：类型分段、主机·端口同行、认证同行用户名 / 密码", async () => {
    renderSettings();
    const head = await screen.findByRole("button", {
      name: /HTTP · 127\.0\.0\.1:7890/,
    });
    fireEvent.click(head);

    // 主机 / 端口：同一行两个输入框
    expect(screen.getByText("settings.proxy_host_port")).toBeTruthy();
    const host = (await screen.findByLabelText(
      "settings.proxy_host",
    )) as HTMLInputElement;
    const port = screen.getByLabelText(
      "settings.proxy_port",
    ) as HTMLInputElement;
    expect(host.closest(".flex")).toContain(port);

    // 认证（可选）：用户名 / 密码同一行，独立分组标题已去掉
    expect(screen.getByText("settings.proxy_auth")).toBeTruthy();
    const username = screen.getByLabelText(
      "settings.proxy_username",
    ) as HTMLInputElement;
    const password = screen.getByLabelText(
      "settings.proxy_password",
    ) as HTMLInputElement;
    expect(username.closest(".flex")).toContain(password);

    // 底部右对齐：测试连接（描边）+ 保存（深色主按钮）
    expect(buttonByName("settings.proxy_test")).toBeTruthy();
    expect(buttonByName("settings.save")).toBeTruthy();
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

    // 收起（点右侧「收起」按钮）
    const collapseButton = await screen.findByRole("button", {
      name: "settings.proxy_collapse",
    });
    fireEvent.click(collapseButton);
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

  it("390px 窄屏下展开后输入框与按钮仍在同一卡片内", async () => {
    const originalWidth = window.innerWidth;
    Object.defineProperty(window, "innerWidth", {
      configurable: true,
      value: 390,
    });
    try {
      renderSettings();
      const head = await screen.findByRole("button", {
        name: /HTTP · 127\.0\.0\.1:7890/,
      });
      fireEvent.click(head);
      expect(await screen.findByLabelText("settings.proxy_host")).toBeTruthy();
      expect(buttonByName("settings.proxy_test")).toBeTruthy();
      expect(buttonByName("settings.save")).toBeTruthy();
    } finally {
      Object.defineProperty(window, "innerWidth", {
        configurable: true,
        value: originalWidth,
      });
    }
  });

  it("390px 窄屏：主机·端口同行、认证同行，控件宽度约束可量化且允许换行", async () => {
    const originalWidth = window.innerWidth;
    Object.defineProperty(window, "innerWidth", {
      configurable: true,
      value: 390,
    });
    try {
      renderSettings();
      const head = await screen.findByRole("button", {
        name: /HTTP · 127\.0\.0\.1:7890/,
      });
      fireEvent.click(head);

      const card = document.querySelector('[data-testid="proxy-config-card"]');
      // 卡片自身裁掉横向溢出；行容器允许换行而不是强制单行
      expect(card!.className).toContain("overflow-hidden");

      const host = (await screen.findByLabelText(
        "settings.proxy_host",
      )) as HTMLInputElement;
      const port = screen.getByLabelText(
        "settings.proxy_port",
      ) as HTMLInputElement;
      // 主机 / 端口：同一行容器，flex-wrap 允许换行，子项宽度固定
      const hostRow = host.closest(".flex")!;
      expect(hostRow).toContain(port);
      expect(hostRow.className).toContain("flex-wrap");
      expect(host.className).toContain("w-32");
      expect(host.className).toContain("sm:w-36");
      expect(port.className).toContain("w-20");
      expect(hostRow.className).not.toContain("whitespace-nowrap");

      const username = screen.getByLabelText(
        "settings.proxy_username",
      ) as HTMLInputElement;
      const password = screen.getByLabelText(
        "settings.proxy_password",
      ) as HTMLInputElement;
      // 用户名 / 密码：同一行容器；窄屏用 w-24，≥sm 回 w-28
      const authRow = username.closest(".flex")!;
      expect(authRow).toContain(password);
      expect(authRow.className).toContain("flex-wrap");
      expect(username.className).toContain("w-24");
      expect(password.className).toContain("w-24");
      expect(username.className).toContain("sm:w-28");
      expect(password.className).toContain("sm:w-28");
      expect(authRow.className).not.toContain("whitespace-nowrap");

      // 错误提示占满整行（换行后落到下一行），不挤压控件宽度
      fireEvent.change(port, { target: { value: "70000" } });
      const errorHint = await screen.findByText(
        "settings.proxy_port_invalid",
      );
      expect(errorHint.className).toContain("w-full");
    } finally {
      Object.defineProperty(window, "innerWidth", {
        configurable: true,
        value: originalWidth,
      });
    }
  });

  it("测试连接返回失败结果：展示后端给出的错误文案", async () => {
    api.testNetworkProxy.mockResolvedValueOnce({
      success: false,
      error: "connection refused",
    });
    renderSettings();
    const head = await screen.findByRole("button", {
      name: /HTTP · 127\.0\.0\.1:7890/,
    });
    fireEvent.click(head);

    fireEvent.click(buttonByName("settings.proxy_test"));
    await waitFor(() =>
      expect(api.testNetworkProxy).toHaveBeenCalledTimes(1),
    );
    expect(await screen.findByText("connection refused")).toBeTruthy();
  });

  it("测试连接请求异常：落到 catch 分支展示失败文案", async () => {
    api.testNetworkProxy.mockRejectedValueOnce(new Error("network down"));
    renderSettings();
    const head = await screen.findByRole("button", {
      name: /HTTP · 127\.0\.0\.1:7890/,
    });
    fireEvent.click(head);

    fireEvent.click(buttonByName("settings.proxy_test"));
    await waitFor(() =>
      expect(api.testNetworkProxy).toHaveBeenCalledTimes(1),
    );
    expect(await screen.findByText("network down")).toBeTruthy();
  });

  it("保存失败：进入错误态，按钮不保持禁用", async () => {
    api.updateNetworkSettings.mockRejectedValueOnce(new Error("save failed"));
    renderSettings();
    const head = await screen.findByRole("button", {
      name: /HTTP · 127\.0\.0\.1:7890/,
    });
    fireEvent.click(head);

    fireEvent.click(buttonByName("settings.save"));
    await waitFor(() =>
      expect(api.updateNetworkSettings).toHaveBeenCalledTimes(1),
    );
    const saveBtn = buttonByName("settings.save");
    expect(saveBtn.disabled).toBe(false);
    expect(saveBtn.className).toContain("bg-destructive");
  });

  it("HTTP ↔ SOCKS5 切换：主机 / 端口 / 认证草稿都保留", async () => {
    renderSettings();
    const head = await screen.findByRole("button", {
      name: /HTTP · 127\.0\.0\.1:7890/,
    });
    fireEvent.click(head);

    const hostInput = (await screen.findByLabelText(
      "settings.proxy_host",
    )) as HTMLInputElement;
    fireEvent.change(hostInput, { target: { value: "10.0.0.2" } });
    const usernameInput = screen.getByLabelText(
      "settings.proxy_username",
    ) as HTMLInputElement;
    fireEvent.change(usernameInput, { target: { value: "proxy-user" } });

    fireEvent.click(screen.getByRole("tab", { name: "SOCKS5" }));
    await screen.findByRole("button", {
      name: /SOCKS5 · 10\.0\.0\.2:7890/,
    });
    expect(
      (await screen.findByLabelText("settings.proxy_host") as HTMLInputElement).value,
    ).toBe("10.0.0.2");
    expect(
      (screen.getByLabelText("settings.proxy_username") as HTMLInputElement).value,
    ).toBe("proxy-user");

    fireEvent.click(screen.getByRole("tab", { name: "HTTP" }));
    await screen.findByRole("button", {
      name: /HTTP · 10\.0\.0\.2:7890/,
    });
    expect(
      (screen.getByLabelText("settings.proxy_host") as HTMLInputElement).value,
    ).toBe("10.0.0.2");
    expect(
      (screen.getByLabelText("settings.proxy_username") as HTMLInputElement).value,
    ).toBe("proxy-user");
  });

  it("展开 / 收起：aria-expanded 与 aria-controls 始终指向真实面板", async () => {
    renderSettings();
    const head = await screen.findByRole("button", {
      name: /HTTP · 127\.0\.0\.1:7890/,
    });
    const editBtn = buttonByName("settings.proxy_config_edit");

    // 收起：面板未挂载，aria-controls 不指向不存在的节点
    expect(head.getAttribute("aria-expanded")).toBe("false");
    expect(head.getAttribute("aria-controls")).toBeNull();
    expect(editBtn.getAttribute("aria-expanded")).toBe("false");
    expect(editBtn.getAttribute("aria-controls")).toBeNull();

    fireEvent.click(head);
    await waitFor(() =>
      expect(document.getElementById("proxy-config-body")).toBeTruthy(),
    );
    const body = document.getElementById("proxy-config-body")!;
    expect(head.getAttribute("aria-expanded")).toBe("true");
    expect(head.getAttribute("aria-controls")).toBe("proxy-config-body");
    expect(editBtn.getAttribute("aria-expanded")).toBe("true");
    expect(editBtn.getAttribute("aria-controls")).toBe("proxy-config-body");
    expect(body.id).toBe("proxy-config-body");
  });

  it("代理配置头保留 Server 图标，无 GroupLabel 分组标题与顶部文字链", async () => {
    const { container } = renderSettings();
    await screen.findByRole("button", {
      name: /HTTP · 127\.0\.0\.1:7890/,
    });
    const card = container.querySelector('[data-testid="proxy-config-card"]');
    expect(card).toBeTruthy();
    // 原来的 Server 图标（lucide 类名 lucide-server）
    expect(card!.querySelector(".lucide-server")).toBeTruthy();
    // 旧 GroupLabel 分组小标题（uppercase 样式类）
    expect(card!.querySelector("[class*='uppercase']")).toBeNull();
    // 旧顶部文字链 / 外链
    expect(card!.querySelector("a[href], [role='link']")).toBeNull();
  });

  it("端口越界：禁用保存 / 测试并给出提示，aria 关联错误提示，回到合法端口恢复", async () => {
    renderSettings();
    const head = await screen.findByRole("button", {
      name: /HTTP · 127\.0\.0\.1:7890/,
    });
    fireEvent.click(head);

    const portInput = (await screen.findByLabelText(
      "settings.proxy_port",
    )) as HTMLInputElement;
    fireEvent.change(portInput, { target: { value: "70000" } });

    expect(await screen.findByText("settings.proxy_port_invalid")).toBeTruthy();
    expect(buttonByName("settings.save").disabled).toBe(true);
    expect(buttonByName("settings.proxy_test").disabled).toBe(true);

    // 非法时 aria-invalid 置真，aria-describedby 关联到错误提示节点
    expect(portInput.getAttribute("aria-invalid")).toBe("true");
    expect(portInput.getAttribute("aria-describedby")).toBe(
      "proxy-port-invalid",
    );
    const errorHint = document.getElementById("proxy-port-invalid");
    expect(errorHint).toBeTruthy();
    expect(errorHint!.textContent).toBe("settings.proxy_port_invalid");

    fireEvent.change(portInput, { target: { value: "7890" } });
    await waitFor(() =>
      expect(
        screen.queryByText("settings.proxy_port_invalid"),
      ).toBeNull(),
    );
    expect(buttonByName("settings.save").disabled).toBe(false);
    expect(buttonByName("settings.proxy_test").disabled).toBe(false);
    expect(portInput.getAttribute("aria-invalid")).toBeNull();
    expect(portInput.getAttribute("aria-describedby")).toBeNull();
  });

  it.each([1, 65535])("端口边界 %i 合法：保存 / 测试可用且无错误提示", async (port) => {
    renderSettings();
    const head = await screen.findByRole("button", {
      name: /HTTP · 127\.0\.0\.1:7890/,
    });
    fireEvent.click(head);

    const portInput = (await screen.findByLabelText(
      "settings.proxy_port",
    )) as HTMLInputElement;
    fireEvent.change(portInput, { target: { value: String(port) } });

    await waitFor(() =>
      expect(buttonByName("settings.save").disabled).toBe(false),
    );
    expect(buttonByName("settings.proxy_test").disabled).toBe(false);
    expect(
      screen.queryByText("settings.proxy_port_invalid"),
    ).toBeNull();
    expect(portInput.getAttribute("aria-invalid")).toBeNull();
    expect(portInput.getAttribute("aria-describedby")).toBeNull();
  });

  it("端口负数：非法，禁用保存 / 测试并挂 aria；空值视为未填写", async () => {
    renderSettings();
    const head = await screen.findByRole("button", {
      name: /HTTP · 127\.0\.0\.1:7890/,
    });
    fireEvent.click(head);

    const portInput = (await screen.findByLabelText(
      "settings.proxy_port",
    )) as HTMLInputElement;

    fireEvent.change(portInput, { target: { value: "-1" } });
    expect(await screen.findByText("settings.proxy_port_invalid")).toBeTruthy();
    expect(buttonByName("settings.save").disabled).toBe(true);
    expect(buttonByName("settings.proxy_test").disabled).toBe(true);
    expect(portInput.getAttribute("aria-invalid")).toBe("true");
    expect(portInput.getAttribute("aria-describedby")).toBe(
      "proxy-port-invalid",
    );

    // 清空：空值 = 未填写，不算非法；测试因端口为空禁用，保存可用
    fireEvent.change(portInput, { target: { value: "" } });
    await waitFor(() =>
      expect(
        screen.queryByText("settings.proxy_port_invalid"),
      ).toBeNull(),
    );
    expect(buttonByName("settings.save").disabled).toBe(false);
    expect(buttonByName("settings.proxy_test").disabled).toBe(true);
    expect(portInput.getAttribute("aria-invalid")).toBeNull();
    expect(portInput.getAttribute("aria-describedby")).toBeNull();
  });

  it.each([65536, 70000, 99999])(
    "端口 %i 越界：禁用保存 / 测试，aria-invalid 并关联错误提示",
    async (port) => {
      renderSettings();
      const head = await screen.findByRole("button", {
        name: /HTTP · 127\.0\.0\.1:7890/,
      });
      fireEvent.click(head);

      const portInput = (await screen.findByLabelText(
        "settings.proxy_port",
      )) as HTMLInputElement;
      fireEvent.change(portInput, { target: { value: String(port) } });

      expect(
        await screen.findByText("settings.proxy_port_invalid"),
      ).toBeTruthy();
      expect(buttonByName("settings.save").disabled).toBe(true);
      expect(buttonByName("settings.proxy_test").disabled).toBe(true);
      expect(portInput.getAttribute("aria-invalid")).toBe("true");
      expect(portInput.getAttribute("aria-describedby")).toBe(
        "proxy-port-invalid",
      );
    },
  );

  it.each(["", "0", "abc"])(
    "端口输入 %s 视为未填写：无错误提示，保存可用，测试禁用，无 aria 标记",
    async (value) => {
      renderSettings();
      const head = await screen.findByRole("button", {
        name: /HTTP · 127\.0\.0\.1:7890/,
      });
      fireEvent.click(head);

      const portInput = (await screen.findByLabelText(
        "settings.proxy_port",
      )) as HTMLInputElement;
      fireEvent.change(portInput, { target: { value } });

      await waitFor(() =>
        expect(
          screen.queryByText("settings.proxy_port_invalid"),
        ).toBeNull(),
      );
      expect(buttonByName("settings.save").disabled).toBe(false);
      expect(buttonByName("settings.proxy_test").disabled).toBe(true);
      expect(portInput.getAttribute("aria-invalid")).toBeNull();
      expect(portInput.getAttribute("aria-describedby")).toBeNull();
    },
  );

  it("历史脏值 70000 未编辑：保留提示但不锁死保存、不置 aria-invalid；保存时归一化为 0", async () => {
    api.getNetworkSettings.mockResolvedValue({
      ...baseSettings,
      port: 70000,
    });
    renderSettings();
    const head = await screen.findByRole("button", {
      name: /HTTP · 127\.0\.0\.1:70000/,
    });
    fireEvent.click(head);

    const portInput = (await screen.findByLabelText(
      "settings.proxy_port",
    )) as HTMLInputElement;

    // 历史脏值仍给错误文本提示，但保存按钮不被锁死
    expect(
      await screen.findByText("settings.proxy_port_invalid"),
    ).toBeTruthy();
    expect(buttonByName("settings.save").disabled).toBe(false);
    // 非法端口无法测试连接
    expect(buttonByName("settings.proxy_test").disabled).toBe(true);
    // P2-D：历史脏态不置 aria-invalid；错误提示仍通过 aria-describedby 关联
    expect(portInput.getAttribute("aria-invalid")).toBeNull();
    expect(portInput.getAttribute("aria-describedby")).toBe(
      "proxy-port-invalid",
    );

    fireEvent.click(buttonByName("settings.save"));
    await waitFor(() =>
      expect(api.updateNetworkSettings).toHaveBeenCalledTimes(1),
    );
    // P2-B：未触碰的历史脏端口保存时归一化为 0（未填写），不再原样回写 70000
    const payload = api.updateNetworkSettings.mock.calls[0]?.[0];
    expect(payload?.port).toBe(0);

    // 归一化后错误提示消失，摘要回到空端口占位
    await waitFor(() =>
      expect(
        screen.queryByText("settings.proxy_port_invalid"),
      ).toBeNull(),
    );
    await screen.findByRole("button", {
      name: /HTTP · .*settings\.proxy_config_summary_empty/,
    });
  });

  it("历史脏值被用户触碰后仍非法：保存重新禁用", async () => {
    api.getNetworkSettings.mockResolvedValue({
      ...baseSettings,
      port: 70000,
    });
    renderSettings();
    const head = await screen.findByRole("button", {
      name: /HTTP · 127\.0\.0\.1:70000/,
    });
    fireEvent.click(head);

    const portInput = (await screen.findByLabelText(
      "settings.proxy_port",
    )) as HTMLInputElement;
    expect(buttonByName("settings.save").disabled).toBe(false);

    // 用户把端口改成另一个非法值：触碰后按新输入校验，保存重新禁用
    fireEvent.change(portInput, { target: { value: "99999" } });
    await waitFor(() =>
      expect(buttonByName("settings.save").disabled).toBe(true),
    );
    expect(buttonByName("settings.proxy_test").disabled).toBe(true);
    expect(portInput.getAttribute("aria-invalid")).toBe("true");
    expect(portInput.getAttribute("aria-describedby")).toBe(
      "proxy-port-invalid",
    );
  });

  it("用户名 / 密码输入携带 autoComplete", async () => {
    renderSettings();
    const head = await screen.findByRole("button", {
      name: /HTTP · 127\.0\.0\.1:7890/,
    });
    fireEvent.click(head);

    const username = (await screen.findByLabelText(
      "settings.proxy_username",
    )) as HTMLInputElement;
    const password = screen.getByLabelText(
      "settings.proxy_password",
    ) as HTMLInputElement;
    expect(username.getAttribute("autoComplete")).toBe("username");
    expect(password.getAttribute("autoComplete")).toBe("current-password");
  });
});

describe("NetworkSettings · 旁路自动保存守卫", () => {
  async function openConfig(): Promise<HTMLInputElement> {
    const head = await screen.findByRole("button", {
      name: /HTTP · 127\.0\.0\.1:7890/,
    });
    fireEvent.click(head);
    return (await screen.findByLabelText(
      "settings.proxy_port",
    )) as HTMLInputElement;
  }

  it("新输入非法端口后切换启用开关：不把非法端口写库", async () => {
    renderSettings();
    const portInput = await openConfig();
    fireEvent.change(portInput, { target: { value: "70000" } });

    fireEvent.click(screen.getByRole("switch"));
    await waitFor(() =>
      expect(api.updateNetworkSettings).not.toHaveBeenCalled(),
    );
  });

  it("新输入非法端口后切换网络栈：不把非法端口写库", async () => {
    renderSettings();
    const portInput = await openConfig();
    fireEvent.change(portInput, { target: { value: "70000" } });

    await act(async () => {
      fireEvent.click(
        screen.getByRole("tab", { name: "settings.ip_stack_ipv4" }),
      );
    });
    expect(api.updateNetworkSettings).not.toHaveBeenCalled();
  });

  it("新输入非法端口后切换代理模式：不把非法端口写库", async () => {
    api.getNetworkSettings.mockResolvedValue({
      ...baseSettings,
      enabled: true,
    });
    renderSettings();
    const portInput = await openConfig();
    fireEvent.change(portInput, { target: { value: "70000" } });

    await act(async () => {
      fireEvent.click(
        screen.getByRole("tab", { name: "settings.proxy_mode_proxy" }),
      );
    });
    expect(api.updateNetworkSettings).not.toHaveBeenCalled();
  });

  it("合法端口切换启用开关：旁路正常落库（回归）", async () => {
    renderSettings();
    await openConfig();

    fireEvent.click(screen.getByRole("switch"));
    await waitFor(() =>
      expect(api.updateNetworkSettings).toHaveBeenCalledTimes(1),
    );
    const payload = api.updateNetworkSettings.mock.calls[0]?.[0];
    expect(payload?.enabled).toBe(true);
    expect(payload?.port).toBe(7890);
  });

  it("历史脏端口未触碰时切换网络栈：随保存归一化为 0 落库", async () => {
    api.getNetworkSettings.mockResolvedValue({
      ...baseSettings,
      port: 70000,
    });
    renderSettings();
    const head = await screen.findByRole("button", {
      name: /HTTP · 127\.0\.0\.1:70000/,
    });
    fireEvent.click(head);

    fireEvent.click(
      screen.getByRole("tab", { name: "settings.ip_stack_ipv4" }),
    );
    await waitFor(() =>
      expect(api.updateNetworkSettings).toHaveBeenCalledTimes(1),
    );
    const payload = api.updateNetworkSettings.mock.calls[0]?.[0];
    expect(payload?.ipStack).toBe("ipv4");
    expect(payload?.port).toBe(0);
  });
});
