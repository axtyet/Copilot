import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import type { ReactElement } from "react";
import {
  cleanup,
  fireEvent,
  render,
  screen,
  waitFor,
} from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { PluginRemoteAccessSection } from "./PluginRemoteAccessSection";
import type { PluginMeta } from "./types";
import type { RemoteAccessItem } from "./remote-access";

const mocks = vi.hoisted(() => ({
  fetchRemoteAccess: vi.fn(),
  copyToClipboard: vi.fn(() => Promise.resolve(true)),
  showToast: vi.fn(),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    i18n: { language: "zh" },
    t: (key: string) => key,
  }),
}));

vi.mock("@/plugins/remote-access", () => ({
  fetchRemoteAccess: mocks.fetchRemoteAccess,
}));

vi.mock("@/stores/toast-store", () => ({
  copyToClipboard: mocks.copyToClipboard,
  showToast: mocks.showToast,
}));

function item(overrides: Partial<RemoteAccessItem> = {}): RemoteAccessItem {
  return {
    pluginId: "cloudflare-tunnel",
    name: "Cloudflare 隧道",
    description: "通过 Cloudflare 临时隧道暴露本机服务",
    version: "0.0.1",
    enabled: true,
    granted: true,
    state: "running",
    message: "",
    endpoints: [],
    ...overrides,
  };
}

function meta(overrides: Partial<PluginMeta> = {}): PluginMeta {
  return {
    id: "cloudflare-tunnel",
    name: "Cloudflare 隧道",
    description: "通过 Cloudflare 临时隧道暴露本机服务",
    version: "0.0.1",
    builtin: false,
    transport: "http",
    enabled: true,
    actions: [],
    sections: [],
    ...overrides,
  };
}

function renderWithProviders(ui: ReactElement) {
  const queryClient = new QueryClient({
    defaultOptions: { queries: { retry: false, refetchOnWindowFocus: false } },
  });
  return render(<QueryClientProvider client={queryClient}>{ui}</QueryClientProvider>);
}

beforeEach(() => {
  vi.clearAllMocks();
  mocks.fetchRemoteAccess.mockResolvedValue([]);
});

afterEach(cleanup);

describe("PluginRemoteAccessSection", () => {
  it("running：状态徽章与访问地址齐全；复制按钮调剪贴板，二维码弹窗展示 SVG", async () => {
    mocks.fetchRemoteAccess.mockResolvedValue([
      item({
        endpoints: [
          { label: "临时隧道", url: "https://demo.trycloudflare.com", kind: "public" },
        ],
      }),
    ]);

    renderWithProviders(<PluginRemoteAccessSection plugin={meta()} />);

    const badge = await screen.findByTestId("remote-access-state");
    expect(badge.getAttribute("data-state")).toBe("running");
    expect(badge.textContent).toBe("remote_access.state_running");

    const endpoint = screen.getByTestId("remote-access-endpoint");
    expect(endpoint.getAttribute("data-url")).toBe("https://demo.trycloudflare.com");
    expect(screen.getByText("https://demo.trycloudflare.com")).toBeTruthy();

    const copyButton = screen.getByRole("button", { name: "remote_access.copy" });
    fireEvent.click(copyButton);
    expect(mocks.copyToClipboard).toHaveBeenCalledWith(
      "https://demo.trycloudflare.com",
      "remote_access.copied",
      "remote_access.copy_failed",
    );

    const qrButton = screen.getByRole("button", { name: "remote_access.qr_title" });
    fireEvent.click(qrButton);
    expect(await screen.findByTestId("qr-code-svg")).toBeTruthy();
  });

  it("error：说明与错误信息在警示条里展示", async () => {
    mocks.fetchRemoteAccess.mockResolvedValue([
      item({ state: "error", message: "隧道连接失败", error: "context deadline exceeded" }),
    ]);

    renderWithProviders(<PluginRemoteAccessSection plugin={meta()} />);

    expect(await screen.findByText("隧道连接失败")).toBeTruthy();
    expect(screen.getByText("context deadline exceeded")).toBeTruthy();
  });

  it("needs_login：登录外链新窗口打开，且不混进访问地址列表", async () => {
    mocks.fetchRemoteAccess.mockResolvedValue([
      item({
        state: "needs_login",
        endpoints: [
          { label: "登录", url: "https://dash.cloudflare.com/oauth", kind: "login" },
          { label: "临时隧道", url: "https://demo.trycloudflare.com", kind: "public" },
        ],
      }),
    ]);

    renderWithProviders(<PluginRemoteAccessSection plugin={meta()} />);

    const loginLink = await screen.findByText("remote_access.login_link");
    const anchor = loginLink.closest("a");
    expect(anchor?.getAttribute("href")).toBe("https://dash.cloudflare.com/oauth");
    expect(anchor?.getAttribute("target")).toBe("_blank");
    expect(anchor?.getAttribute("rel")).toBe("noopener noreferrer");

    expect(screen.getAllByTestId("remote-access-endpoint")).toHaveLength(1);
  });

  it("非安全协议的登录地址不渲染成外链", async () => {
    mocks.fetchRemoteAccess.mockResolvedValue([
      item({
        state: "needs_login",
        endpoints: [
          { label: "登录", url: "javascript:alert(1)", kind: "login" },
          { label: "临时隧道", url: "https://demo.trycloudflare.com", kind: "public" },
        ],
      }),
    ]);

    renderWithProviders(<PluginRemoteAccessSection plugin={meta()} />);

    await screen.findByTestId("remote-access-endpoint");
    expect(screen.queryByText("remote_access.login_link")).toBeNull();
  });

  it("disabled / unauthorized：徽章按状态渲染，不额外出启停开关", async () => {
    mocks.fetchRemoteAccess.mockResolvedValue([
      item({ state: "disabled", enabled: false }),
    ]);
    const { unmount } = renderWithProviders(<PluginRemoteAccessSection plugin={meta()} />);
    const badge = await screen.findByTestId("remote-access-state");
    expect(badge.getAttribute("data-state")).toBe("disabled");
    expect(badge.textContent).toBe("remote_access.state_disabled");
    expect(screen.queryByRole("switch")).toBeNull();
    unmount();

    mocks.fetchRemoteAccess.mockResolvedValue([
      item({ state: "unauthorized", granted: false }),
    ]);
    renderWithProviders(<PluginRemoteAccessSection plugin={meta()} />);
    const unauthorized = await screen.findByTestId("remote-access-state");
    expect(unauthorized.getAttribute("data-state")).toBe("unauthorized");
    expect(unauthorized.textContent).toBe("remote_access.state_unauthorized");
  });

  it("清单为空：不渲染任何区块，不崩", async () => {
    mocks.fetchRemoteAccess.mockResolvedValue([]);
    renderWithProviders(<PluginRemoteAccessSection plugin={meta()} />);

    await waitFor(() =>
      expect(screen.queryByTestId("remote-access-state")).toBeNull(),
    );
  });

  it("清单拉取失败：给出轻量失败提示，不崩", async () => {
    mocks.fetchRemoteAccess.mockRejectedValue(new Error("network down"));
    renderWithProviders(<PluginRemoteAccessSection plugin={meta()} />);

    expect(await screen.findByText("remote_access.load_failed")).toBeTruthy();
  });

  it("清单里没有本插件条目：静默返回 null", async () => {
    mocks.fetchRemoteAccess.mockResolvedValue([
      item({ pluginId: "other-plugin" }),
    ]);
    renderWithProviders(<PluginRemoteAccessSection plugin={meta()} />);

    await waitFor(() =>
      expect(screen.queryByTestId("remote-access-state")).toBeNull(),
    );
  });
});
