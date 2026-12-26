import { beforeEach, describe, expect, it, vi } from "vitest";
import { fireEvent, render, screen, waitFor } from "@testing-library/react";

const updateGeneralSettings = vi.hoisted(() => vi.fn());
const settingsState = vi.hoisted(() => ({
  data: { fallbackUserAgent: "", exportDir: "", autoReadability: false },
  isLoading: false,
}));
const dirtyRegister = vi.hoisted(() => vi.fn());
const setUISettingMock = vi.hoisted(() => vi.fn());
const setUILangMock = vi.hoisted(() => vi.fn());

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string, opts?: { count?: number }) =>
      opts?.count !== undefined ? `${key}#${opts.count}` : key,
    i18n: { language: "zh" },
  }),
}));

vi.mock("@tanstack/react-query", () => ({
  useQueryClient: () => ({ invalidateQueries: vi.fn() }),
}));

vi.mock("@/api", () => ({
  updateGeneralSettings,
}));

vi.mock("@/hooks/useGeneralSettings", () => ({
  useGeneralSettings: () => settingsState,
}));

vi.mock("@/stores/settings-dirty-store", () => ({
  useSettingsDirty: dirtyRegister,
}));

vi.mock("@/hooks/useUISettings", () => ({
  useUISettingKey: () => false,
  setUISetting: setUISettingMock,
}));

vi.mock("@/lib/ui-lang", () => ({
  setUILang: setUILangMock,
}));

vi.mock("@/components/settings/tabs/VideoEmbedSettings", () => ({
  VideoEmbedSettings: () => null,
}));

import { GeneralSettings } from "@/components/settings/tabs/GeneralSettings";

describe("GeneralSettings · 高级分区折叠（第四批 E）", () => {
  beforeEach(() => {
    updateGeneralSettings.mockReset();
    dirtyRegister.mockClear();
    setUISettingMock.mockReset();
    setUILangMock.mockReset();
    settingsState.isLoading = false;
    settingsState.data = {
      fallbackUserAgent: "",
      exportDir: "",
      autoReadability: false,
    };
  });

  it("默认收起：两项输入与保存按钮不在 DOM，折叠头带 aria-expanded / aria-controls", () => {
    render(<GeneralSettings />);
    const toggle = screen.getByRole("button", { name: /settings\.advanced/ });
    expect(toggle.getAttribute("aria-expanded")).toBe("false");
    expect(toggle.getAttribute("aria-controls")).toBe("general-advanced-body");
    expect(document.getElementById("general-advanced-body")).toBeNull();
    expect(
      screen.queryByPlaceholderText("settings.export_dir_placeholder"),
    ).toBeNull();
    expect(
      screen.queryByPlaceholderText("settings.fallback_ua_placeholder"),
    ).toBeNull();
    expect(screen.queryByText("settings.save")).toBeNull();
  });

  it("点开后显示两个输入与保存按钮，aria-expanded 翻转为 true", () => {
    render(<GeneralSettings />);
    const toggle = screen.getByRole("button", { name: /settings\.advanced/ });
    fireEvent.click(toggle);
    expect(toggle.getAttribute("aria-expanded")).toBe("true");
    expect(document.getElementById("general-advanced-body")).not.toBeNull();
    expect(
      screen.getByPlaceholderText("settings.export_dir_placeholder"),
    ).toBeTruthy();
    expect(
      screen.getByPlaceholderText("settings.fallback_ua_placeholder"),
    ).toBeTruthy();
    expect(screen.getByText("settings.save")).toBeTruthy();
  });

  it("输入草稿收起再展开保留，不被重置", () => {
    render(<GeneralSettings />);
    const toggle = screen.getByRole("button", { name: /settings\.advanced/ });
    fireEvent.click(toggle);
    const dir = screen.getByPlaceholderText(
      "settings.export_dir_placeholder",
    ) as HTMLInputElement;
    const ua = screen.getByPlaceholderText(
      "settings.fallback_ua_placeholder",
    ) as HTMLInputElement;
    fireEvent.change(dir, { target: { value: "/Users/you/Inbox" } });
    fireEvent.change(ua, { target: { value: "test-ua" } });

    fireEvent.click(toggle);
    expect(document.getElementById("general-advanced-body")).toBeNull();

    fireEvent.click(toggle);
    expect(
      (
        screen.getByPlaceholderText(
          "settings.export_dir_placeholder",
        ) as HTMLInputElement
      ).value,
    ).toBe("/Users/you/Inbox");
    expect(
      (
        screen.getByPlaceholderText(
          "settings.fallback_ua_placeholder",
        ) as HTMLInputElement
      ).value,
    ).toBe("test-ua");
  });

  it("保存携带导出目录与备用 UA 两字段", async () => {
    updateGeneralSettings.mockResolvedValue({});
    render(<GeneralSettings />);
    const toggle = screen.getByRole("button", { name: /settings\.advanced/ });
    fireEvent.click(toggle);
    fireEvent.change(
      screen.getByPlaceholderText("settings.export_dir_placeholder"),
      { target: { value: "/Users/you/Inbox" } },
    );
    fireEvent.change(
      screen.getByPlaceholderText("settings.fallback_ua_placeholder"),
      { target: { value: "test-ua" } },
    );
    fireEvent.click(screen.getByText("settings.save"));

    await waitFor(() =>
      expect(updateGeneralSettings).toHaveBeenCalledTimes(1),
    );
    const [payload] = updateGeneralSettings.mock.calls[0] ?? [];
    expect(payload?.exportDir).toBe("/Users/you/Inbox");
    expect(payload?.fallbackUserAgent).toBe("test-ua");
    expect(payload?.autoReadability).toBe(false);
  });

  it("脏检测仍登记到 general 页：无草稿 false，输入后 true", () => {
    render(<GeneralSettings />);
    expect(dirtyRegister).toHaveBeenCalledWith(
      "general",
      false,
      "settings.dirty_label_general",
      expect.any(Function),
    );

    const toggle = screen.getByRole("button", { name: /settings\.advanced/ });
    fireEvent.click(toggle);
    fireEvent.change(
      screen.getByPlaceholderText("settings.export_dir_placeholder"),
      { target: { value: "dirty-dir" } },
    );
    expect(dirtyRegister).toHaveBeenCalledWith(
      "general",
      true,
      "settings.dirty_label_general",
      expect.any(Function),
    );
  });

  it("基础分组：一张卡内聚合语言 / 自动阅读模式 / R18 三行，标题与标签可见", () => {
    render(<GeneralSettings />);
    expect(screen.getByText("settings.basic")).toBeTruthy();
    expect(screen.getByText("language.label")).toBeTruthy();
    expect(screen.getByText("settings.auto_readability")).toBeTruthy();
    expect(screen.getByText("settings.r18_protection")).toBeTruthy();
    // 一行语言分段控件 + 两个开关
    expect(screen.getByRole("tablist")).toBeTruthy();
    expect(document.querySelectorAll('[role="switch"]')).toHaveLength(2);
  });

  it("切换语言：点击 English 选项写入 setUILang", () => {
    render(<GeneralSettings />);
    fireEvent.click(screen.getByRole("tab", { name: "language.en" }));
    expect(setUILangMock).toHaveBeenCalledWith("en");
  });

  it("自动阅读模式：开启后提交 autoReadability=true", async () => {
    updateGeneralSettings.mockResolvedValue({});
    render(<GeneralSettings />);
    const switches = document.querySelectorAll(
      '[role="switch"]',
    ) as NodeListOf<HTMLButtonElement>;
    fireEvent.click(switches[0]!);
    await waitFor(() =>
      expect(updateGeneralSettings).toHaveBeenCalledTimes(1),
    );
    const [payload] = updateGeneralSettings.mock.calls[0] ?? [];
    expect(payload?.autoReadability).toBe(true);
  });

  it("自动阅读模式：提交失败回滚到关闭", async () => {
    updateGeneralSettings.mockRejectedValueOnce(new Error("boom"));
    render(<GeneralSettings />);
    const switches = document.querySelectorAll(
      '[role="switch"]',
    ) as NodeListOf<HTMLButtonElement>;
    fireEvent.click(switches[0]!);
    await waitFor(() =>
      expect(updateGeneralSettings).toHaveBeenCalledTimes(1),
    );
    await waitFor(() =>
      expect(switches[0]!.getAttribute("aria-checked")).toBe("false"),
    );
  });

  it("R18 保护：切换写入 setUISetting", () => {
    render(<GeneralSettings />);
    const switches = document.querySelectorAll(
      '[role="switch"]',
    ) as NodeListOf<HTMLButtonElement>;
    fireEvent.click(switches[1]!);
    expect(setUISettingMock).toHaveBeenCalledWith("r18Protection", true);
  });

  it("加载中：自动阅读模式开关禁用，R18 开关保持可操作", () => {
    settingsState.isLoading = true;
    render(<GeneralSettings />);
    const switches = document.querySelectorAll(
      '[role="switch"]',
    ) as NodeListOf<HTMLButtonElement>;
    expect(switches[0]!.disabled).toBe(true);
    expect(switches[1]!.disabled).toBe(false);
  });
});
