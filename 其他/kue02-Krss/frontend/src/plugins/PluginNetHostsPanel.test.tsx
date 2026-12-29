import { afterEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { PluginNetHostsPanel } from "./PluginNetHostsPanel";

const mocks = vi.hoisted(() => ({
  fetchPluginNetHosts: vi.fn(),
  addPluginNetHost: vi.fn(),
  removePluginNetHost: vi.fn(),
  showToast: vi.fn(),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key, i18n: { language: "zh" } }),
}));
vi.mock("@/stores/toast-store", () => ({ showToast: mocks.showToast }));
vi.mock("./api", async (importOriginal) => ({
  ...(await importOriginal<typeof import("./api")>()),
  fetchPluginNetHosts: mocks.fetchPluginNetHosts,
  addPluginNetHost: mocks.addPluginNetHost,
  removePluginNetHost: mocks.removePluginNetHost,
}));

const HOSTS = {
  declaredHosts: ["https://declared.example.com"],
  userHosts: ["https://user.example.com"],
};

afterEach(() => {
  cleanup();
  vi.clearAllMocks();
});

describe("PluginNetHostsPanel", () => {
  it("列出声明主机与用户自定义主机", async () => {
    mocks.fetchPluginNetHosts.mockResolvedValue(HOSTS);
    render(<PluginNetHostsPanel pluginId="p1" />);

    await waitFor(() =>
      expect(mocks.fetchPluginNetHosts).toHaveBeenCalledWith("p1"),
    );
    expect(screen.getByText("https://declared.example.com")).toBeTruthy();
    expect(screen.getByText("https://user.example.com")).toBeTruthy();
    expect(screen.getByText("plugin_grants.hosts_declared")).toBeTruthy();
  });

  it("空态：没有任何主机时给空提示", async () => {
    mocks.fetchPluginNetHosts.mockResolvedValue({
      declaredHosts: [],
      userHosts: [],
    });
    render(<PluginNetHostsPanel pluginId="p1" />);

    await waitFor(() =>
      expect(screen.getByText("plugin_grants.custom_hosts_empty")).toBeTruthy(),
    );
  });

  it("非法 origin 前端拦截并提示", async () => {
    mocks.fetchPluginNetHosts.mockResolvedValue(HOSTS);
    render(<PluginNetHostsPanel pluginId="p1" />);

    await waitFor(() =>
      expect(screen.getByPlaceholderText("plugin_grants.hosts_input_placeholder")).toBeTruthy(),
    );
    fireEvent.change(screen.getByPlaceholderText("plugin_grants.hosts_input_placeholder"), {
      target: { value: "ftp://example.com" },
    });
    fireEvent.click(screen.getByText("plugin_grants.hosts_add"));

    expect(
      screen.getByText("plugin_grants.hosts_invalid_origin"),
    ).toBeTruthy();
    expect(mocks.addPluginNetHost).not.toHaveBeenCalled();
  });

  it("已存在的自定义 origin 判重拦截", async () => {
    mocks.fetchPluginNetHosts.mockResolvedValue(HOSTS);
    render(<PluginNetHostsPanel pluginId="p1" />);

    await waitFor(() =>
      expect(screen.getByPlaceholderText("plugin_grants.hosts_input_placeholder")).toBeTruthy(),
    );
    fireEvent.change(screen.getByPlaceholderText("plugin_grants.hosts_input_placeholder"), {
      target: { value: "https://user.example.com/" },
    });
    fireEvent.click(screen.getByText("plugin_grants.hosts_add"));

    expect(screen.getByText("plugin_grants.hosts_duplicate")).toBeTruthy();
    expect(mocks.addPluginNetHost).not.toHaveBeenCalled();
  });

  it("确认弹层后添加自定义主机", async () => {
    mocks.fetchPluginNetHosts.mockResolvedValue(HOSTS);
    mocks.addPluginNetHost.mockResolvedValue({
      declaredHosts: HOSTS.declaredHosts,
      userHosts: ["https://user.example.com", "https://new.example.com"],
    });
    render(<PluginNetHostsPanel pluginId="p1" />);

    await waitFor(() =>
      expect(screen.getByPlaceholderText("plugin_grants.hosts_input_placeholder")).toBeTruthy(),
    );
    fireEvent.change(screen.getByPlaceholderText("plugin_grants.hosts_input_placeholder"), {
      target: { value: "https://new.example.com" },
    });
    fireEvent.click(screen.getByText("plugin_grants.hosts_add"));

    // 先弹确认层，说明显式授权精确 origin、云元数据地址始终禁止
    await screen.findByText("plugin_grants.hosts_confirm_title");
    fireEvent.click(screen.getByText("plugin_grants.hosts_confirm_add"));

    await waitFor(() =>
      expect(mocks.addPluginNetHost).toHaveBeenCalledWith(
        "p1",
        "https://new.example.com",
      ),
    );
    expect(mocks.showToast).toHaveBeenCalledWith(
      "plugin_grants.hosts_added",
    );
  });

  it("删除一条用户自定义主机", async () => {
    mocks.fetchPluginNetHosts.mockResolvedValue(HOSTS);
    mocks.removePluginNetHost.mockResolvedValue({
      declaredHosts: HOSTS.declaredHosts,
      userHosts: [],
    });
    render(<PluginNetHostsPanel pluginId="p1" />);

    await waitFor(() =>
      expect(screen.getByText("https://user.example.com")).toBeTruthy(),
    );
    fireEvent.click(
      screen.getByLabelText("plugin_grants.hosts_remove").closest("button")!,
    );

    await waitFor(() =>
      expect(mocks.removePluginNetHost).toHaveBeenCalledWith(
        "p1",
        "https://user.example.com",
      ),
    );
    expect(mocks.showToast).toHaveBeenCalledWith(
      "plugin_grants.hosts_removed",
    );
  });

  it("后端拒绝（未声明 network / 400）时把错误信息透出到 toast", async () => {
    mocks.fetchPluginNetHosts.mockResolvedValue(HOSTS);
    mocks.addPluginNetHost.mockRejectedValue(
      new Error("plugin has not declared network permission"),
    );
    render(<PluginNetHostsPanel pluginId="p1" />);

    await waitFor(() =>
      expect(screen.getByPlaceholderText("plugin_grants.hosts_input_placeholder")).toBeTruthy(),
    );
    fireEvent.change(screen.getByPlaceholderText("plugin_grants.hosts_input_placeholder"), {
      target: { value: "https://new.example.com" },
    });
    fireEvent.click(screen.getByText("plugin_grants.hosts_add"));
    await screen.findByText("plugin_grants.hosts_confirm_title");
    fireEvent.click(screen.getByText("plugin_grants.hosts_confirm_add"));

    await waitFor(() =>
      expect(mocks.showToast).toHaveBeenCalledWith(
        "plugin_grants.hosts_add_failed：plugin has not declared network permission",
      ),
    );
    // 失败不把输入清掉，用户可改后重试
    expect(
      (screen.getByPlaceholderText("plugin_grants.hosts_input_placeholder") as HTMLInputElement).value,
    ).toBe("https://new.example.com");
  });

  it("加载失败：展示失败与重试", async () => {
    mocks.fetchPluginNetHosts.mockRejectedValue(new Error("boom"));
    render(<PluginNetHostsPanel pluginId="p1" />);

    await waitFor(() =>
      expect(screen.getByText("plugin_grants.hosts_load_failed")).toBeTruthy(),
    );
    mocks.fetchPluginNetHosts.mockResolvedValue(HOSTS);
    fireEvent.click(screen.getByText("plugin_grants.hosts_retry"));

    await waitFor(() =>
      expect(screen.queryByText("plugin_grants.hosts_load_failed")).toBeNull(),
    );
  });
});
