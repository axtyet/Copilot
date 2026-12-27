import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import type { PluginMeta } from "./types";
import { SettingsSchemaForm } from "./SettingsSchemaForm";

const mocks = vi.hoisted(() => ({
  fetchPluginSettings: vi.fn(),
  fetchPluginCredentials: vi.fn(),
  savePluginSettings: vi.fn(),
  savePluginCredential: vi.fn(),
  invokePluginAction: vi.fn(),
  showToast: vi.fn(),
  invalidateQueries: vi.fn(),
}));

vi.mock("react-i18next", () => {
  // t 必须是稳定引用：否则 useCallback/useMemo 链每渲染都变，触发 load 反复重置表单。
  const t = (key: string, vars?: Record<string, unknown>) =>
    vars ? `${key}:${JSON.stringify(vars)}` : key;
  return { useTranslation: () => ({ t }) };
});

vi.mock("@/stores/settings-dirty-store", () => ({
  useSettingsDirty: vi.fn(),
}));

vi.mock("@/stores/toast-store", () => ({
  showToast: mocks.showToast,
}));

vi.mock("@tanstack/react-query", () => ({
  useQueryClient: () => ({ invalidateQueries: mocks.invalidateQueries }),
}));

vi.mock("./api", () => ({
  fetchPluginSettings: mocks.fetchPluginSettings,
  fetchPluginCredentials: mocks.fetchPluginCredentials,
  savePluginSettings: mocks.savePluginSettings,
  savePluginCredential: mocks.savePluginCredential,
  invokePluginAction: mocks.invokePluginAction,
}));

afterEach(cleanup);

beforeEach(() => {
  vi.clearAllMocks();
  mocks.fetchPluginSettings.mockResolvedValue({});
  mocks.fetchPluginCredentials.mockResolvedValue({});
  mocks.savePluginSettings.mockResolvedValue({});
  mocks.savePluginCredential.mockResolvedValue({});
  mocks.invokePluginAction.mockResolvedValue({});
});

function makePlugin(schema: PluginMeta["schema"]): PluginMeta {
  return {
    id: "rsshub",
    name: "RSSHub",
    description: "",
    version: "1.0.0",
    builtin: false,
    transport: "http",
    enabled: true,
    actions: [],
    sections: [],
    schema,
  };
}

describe("SettingsSchemaForm（§3.2 通用渲染）", () => {
  /** 等首次 load（settings + credentials）的微任务落地，避免用户输入被随后到达的初始值覆盖。 */
  async function flushLoad() {
    await waitFor(() => expect(mocks.fetchPluginCredentials).toHaveBeenCalled());
    await act(async () => {
      await Promise.resolve();
      await Promise.resolve();
      await Promise.resolve();
    });
  }

  it("按 fields 类型渲染：text / switch / label / divider", async () => {
    const { container } = render(
      <SettingsSchemaForm
        plugin={makePlugin({
          groups: [
            {
              id: "g",
              title: "基础",
              fields: [
                { type: "text", key: "url", label: "地址", placeholder: "https://x" },
                { type: "switch", key: "on", label: "开关" },
                { type: "label", key: "note", label: "一段说明" },
                { type: "divider", key: "d" },
              ],
            },
          ],
        })}
      />,
    );
    expect(await screen.findByPlaceholderText("https://x")).toBeTruthy();
    expect(screen.getByText("一段说明")).toBeTruthy();
    expect(screen.getByLabelText("开关")).toBeTruthy();
    expect(container.querySelectorAll("hr").length).toBe(1);
  });

  it("改值后变脏，保存把值交给 savePluginSettings", async () => {
    render(
      <SettingsSchemaForm
        plugin={makePlugin({
          groups: [{ id: "g", title: "基础", fields: [{ type: "text", key: "url", label: "地址" }] }],
        })}
      />,
    );
    const input = (await screen.findByLabelText("地址")) as HTMLInputElement;
    await flushLoad();
    const save = screen.getByText("plugins.schema_save") as HTMLButtonElement;
    expect(save.disabled).toBe(true);

    fireEvent.change(input, { target: { value: "https://new" } });
    await waitFor(() => expect(save.disabled).toBe(false));
    fireEvent.click(save);

    await waitFor(() =>
      expect(mocks.savePluginSettings).toHaveBeenCalledWith("rsshub", expect.objectContaining({ url: "https://new" })),
    );
    expect(mocks.showToast).toHaveBeenCalledWith("plugins.settings_saved");
  });

  it("凭证字段：读站点凭证回填，保存走 savePluginCredential", async () => {
    mocks.fetchPluginCredentials.mockResolvedValue({ bilibili: { cookie: "old-cookie" } });
    const { container } = render(
      <SettingsSchemaForm
        plugin={makePlugin({
          groups: [
            {
              id: "cred",
              title: "凭证",
              fields: [
                { type: "credential", key: "cookie", label: "B 站 Cookie", site: "bilibili", field: "cookie" },
              ],
            },
          ],
        })}
      />,
    );
    await waitFor(() => {
      const input = container.querySelector('input[type="password"]') as HTMLInputElement | null;
      expect(input?.value).toBe("old-cookie");
    });
    const input = container.querySelector('input[type="password"]') as HTMLInputElement;
    fireEvent.change(input, { target: { value: "new-cookie" } });
    await waitFor(() =>
      expect((screen.getByText("plugins.schema_save") as HTMLButtonElement).disabled).toBe(false),
    );
    fireEvent.click(screen.getByText("plugins.schema_save"));
    await waitFor(() =>
      expect(mocks.savePluginCredential).toHaveBeenCalledWith("rsshub", "bilibili", { cookie: "new-cookie" }),
    );
  });

  it("凭证字段：同一站点多字段（cookie/apiKey）分别回填并整体保存", async () => {
    mocks.fetchPluginCredentials.mockResolvedValue({
      "custom-site": { cookie: "old-cookie", apiKey: "old-key" },
    });
    render(
      <SettingsSchemaForm
        plugin={makePlugin({
          groups: [
            {
              id: "cred",
              title: "凭证",
              fields: [
                { type: "credential", key: "cookie", label: "Cookie", site: "custom-site", field: "cookie" },
                { type: "credential", key: "apiKey", label: "API Key", site: "custom-site", field: "apiKey" },
              ],
            },
          ],
        })}
      />,
    );
    await waitFor(() => {
      expect((screen.getByLabelText("Cookie") as HTMLInputElement).value).toBe("old-cookie");
      expect((screen.getByLabelText("API Key") as HTMLInputElement).value).toBe("old-key");
    });
    fireEvent.change(screen.getByLabelText("API Key"), { target: { value: "new-key" } });
    await waitFor(() =>
      expect((screen.getByText("plugins.schema_save") as HTMLButtonElement).disabled).toBe(false),
    );
    fireEvent.click(screen.getByText("plugins.schema_save"));
    await waitFor(() =>
      expect(mocks.savePluginCredential).toHaveBeenCalledWith("rsshub", "custom-site", {
        cookie: "old-cookie",
        apiKey: "new-key",
      }),
    );
  });

  it("动作：带当前值调 invokePluginAction(surface=settings.section)，结果交 action-result 渲染", async () => {
    mocks.invokePluginAction.mockResolvedValue({ kind: "inline", payload: { message: "OK 已预览" } });
    render(
      <SettingsSchemaForm
        plugin={makePlugin({
          groups: [
            {
              id: "g",
              title: "实例",
              fields: [{ type: "text", key: "base_url", label: "地址" }],
              actions: [{ id: "instance.preview", label: "预览", style: "secondary" }],
            },
          ],
        })}
      />,
    );
    const input = (await screen.findByLabelText("地址")) as HTMLInputElement;
    await flushLoad();
    fireEvent.change(input, { target: { value: "https://rsshub.app" } });
    fireEvent.click(screen.getByText("预览"));

    await waitFor(() =>
      expect(mocks.invokePluginAction).toHaveBeenCalledWith(
        "rsshub",
        "instance.preview",
        expect.objectContaining({
          surface: "settings.section",
          params: expect.objectContaining({ base_url: "https://rsshub.app" }),
        }),
      ),
    );
    expect(await screen.findByText("OK 已预览")).toBeTruthy();
  });

  it("动作前若有未保存改动：先保存再 invoke（顺序断言）", async () => {
    mocks.invokePluginAction.mockResolvedValue({ kind: "inline", payload: { message: "OK" } });
    render(
      <SettingsSchemaForm
        plugin={makePlugin({
          groups: [
            {
              id: "g",
              title: "实例",
              fields: [{ type: "text", key: "base_url", label: "地址" }],
              actions: [{ id: "instance.preview", label: "预览", style: "secondary" }],
            },
          ],
        })}
      />,
    );
    const input = (await screen.findByLabelText("地址")) as HTMLInputElement;
    await flushLoad();
    fireEvent.change(input, { target: { value: "https://rsshub.app" } });
    fireEvent.click(screen.getByText("预览"));

    await waitFor(() => expect(mocks.invokePluginAction).toHaveBeenCalled());
    expect(mocks.savePluginSettings).toHaveBeenCalledWith(
      "rsshub",
      expect.objectContaining({ base_url: "https://rsshub.app" }),
    );
    const saveOrder = mocks.savePluginSettings.mock.invocationCallOrder[0]!;
    const invokeOrder = mocks.invokePluginAction.mock.invocationCallOrder[0]!;
    expect(saveOrder).toBeLessThan(invokeOrder);
  });

  it("动作前保存失败：中止，不 invoke", async () => {
    mocks.savePluginSettings.mockRejectedValueOnce(new Error("boom"));
    render(
      <SettingsSchemaForm
        plugin={makePlugin({
          groups: [
            {
              id: "g",
              title: "实例",
              fields: [{ type: "text", key: "base_url", label: "地址" }],
              actions: [{ id: "instance.preview", label: "预览", style: "secondary" }],
            },
          ],
        })}
      />,
    );
    const input = (await screen.findByLabelText("地址")) as HTMLInputElement;
    await flushLoad();
    fireEvent.change(input, { target: { value: "https://x" } });
    fireEvent.click(screen.getByText("预览"));

    await waitFor(() =>
      expect(mocks.showToast).toHaveBeenCalledWith(expect.stringContaining("plugins.settings_save_failed")),
    );
    expect(mocks.invokePluginAction).not.toHaveBeenCalled();
  });

  it("动作带 clearsCredential：成功后以空串清空该站点凭证", async () => {
    mocks.invokePluginAction.mockResolvedValue({ kind: "toast" });
    mocks.fetchPluginCredentials.mockResolvedValue({ bilibili: { cookie: "old-cookie" } });
    render(
      <SettingsSchemaForm
        plugin={makePlugin({
          groups: [
            {
              id: "cred",
              title: "凭证",
              fields: [
                { type: "credential", key: "cookie", label: "B 站 Cookie", site: "bilibili", field: "cookie" },
              ],
              actions: [{ id: "cookie.clear", label: "清除", clearsCredential: "bilibili" }],
            },
          ],
        })}
      />,
    );
    await flushLoad();
    fireEvent.click(screen.getByText("清除"));

    await waitFor(() =>
      expect(mocks.savePluginCredential).toHaveBeenCalledWith("rsshub", "bilibili", { cookie: "" }),
    );
  });

  it("动作不带 clearsCredential：不清空站点凭证", async () => {
    mocks.invokePluginAction.mockResolvedValue({ kind: "toast" });
    mocks.fetchPluginCredentials.mockResolvedValue({ bilibili: { cookie: "old-cookie" } });
    render(
      <SettingsSchemaForm
        plugin={makePlugin({
          groups: [
            {
              id: "cred",
              title: "凭证",
              fields: [
                { type: "credential", key: "cookie", label: "B 站 Cookie", site: "bilibili", field: "cookie" },
              ],
              actions: [{ id: "cookie.test", label: "测试" }],
            },
          ],
        })}
      />,
    );
    await flushLoad();
    fireEvent.click(screen.getByText("测试"));

    await waitFor(() => expect(mocks.invokePluginAction).toHaveBeenCalled());
    await act(async () => {
      await Promise.resolve();
    });
    expect(mocks.savePluginCredential).not.toHaveBeenCalled();
  });

  it("urlRewrite 宿主 hook 动作不渲染按钮，普通动作照常渲染", async () => {
    mocks.invokePluginAction.mockResolvedValue({ kind: "toast" });
    render(
      <SettingsSchemaForm
        plugin={makePlugin({
          groups: [
            {
              id: "g",
              title: "实例",
              fields: [{ type: "text", key: "base_url", label: "地址" }],
              actions: [
                { id: "url.rewrite", label: "地址改写（内部 hook）", result: "urlRewrite" },
                { id: "instance.preview", label: "预览" },
              ],
            },
          ],
        })}
      />,
    );
    await flushLoad();

    expect(screen.queryByText("地址改写（内部 hook）")).toBeNull();
    expect(screen.getByText("预览")).toBeTruthy();
    expect(mocks.invokePluginAction).not.toHaveBeenCalled();
  });
});
