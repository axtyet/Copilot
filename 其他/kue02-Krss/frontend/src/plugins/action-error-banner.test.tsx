import { afterEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { ActionResultView } from "./action-result";
import { useSettingsModalStore } from "@/stores/settings-modal-store";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));
vi.mock("@/stores/toast-store", () => ({
  showToast: vi.fn(),
  copyToClipboard: vi.fn(),
}));
vi.mock("./api", () => ({
  invokePluginAction: vi.fn(),
  savePluginCredential: vi.fn(),
}));

afterEach(() => {
  cleanup();
  useSettingsModalStore.getState().close();
  useSettingsModalStore.getState().consumeFocusPlugin();
  vi.clearAllMocks();
});

function renderResult(errorCode?: string) {
  return render(
    <ActionResultView
      plugin="bilicomments"
      response={{ kind: "inline", message: "原始插件文案", ...(errorCode ? { errorCode } : {}) }}
    />,
  ).container;
}

describe("结构化错误码引导条（ActionErrorBanner）", () => {
  it("not_configured：展示引导文案 + 去设置入口，点击直达插件卡片", () => {
    renderResult("not_configured");
    expect(screen.getByText("plugins.err_code_not_configured")).toBeTruthy();
    const button = screen.getByText("plugins.err_code_action_settings");
    fireEvent.click(button);
    expect(useSettingsModalStore.getState().initialTab).toBe("plugins");
    expect(useSettingsModalStore.getState().focusPluginId).toBe("bilicomments");
  });

  it("auth_expired：展示去授权入口", () => {
    renderResult("auth_expired");
    expect(screen.getByText("plugins.err_code_auth_expired")).toBeTruthy();
    expect(screen.getByText("plugins.err_code_action_auth")).toBeTruthy();
    fireEvent.click(screen.getByText("plugins.err_code_action_auth"));
    expect(useSettingsModalStore.getState().focusPluginId).toBe("bilicomments");
  });

  it("rate_limited：只有稍后重试提示，不带跳转按钮", () => {
    renderResult("rate_limited");
    expect(screen.getByText("plugins.err_code_rate_limited")).toBeTruthy();
    expect(screen.queryByText("plugins.err_code_action_settings")).toBeNull();
    expect(screen.queryByText("plugins.err_code_action_auth")).toBeNull();
  });

  it("upstream_error：只有可重试提示，不带跳转按钮", () => {
    renderResult("upstream_error");
    expect(screen.getByText("plugins.err_code_upstream_error")).toBeTruthy();
    expect(screen.queryByText("plugins.err_code_action_settings")).toBeNull();
  });

  it("未知 code：不渲染引导条，原 message 照常展示", () => {
    const container = renderResult("future_code");
    expect(container.querySelector('[data-slot="plugin-action-error"]')).toBeNull();
    expect(screen.getByText("原始插件文案")).toBeTruthy();
  });

  it("无 errorCode：行为与旧插件一致，只有原始文案", () => {
    const container = renderResult();
    expect(container.querySelector('[data-slot="plugin-action-error"]')).toBeNull();
    expect(screen.getByText("原始插件文案")).toBeTruthy();
  });
});
