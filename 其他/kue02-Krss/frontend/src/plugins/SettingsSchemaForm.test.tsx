import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import { act, cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import type { PluginMeta } from "./types";
import { SettingsSchemaForm } from "./SettingsSchemaForm";

const mocks = vi.hoisted(() => ({
  fetchPluginSettings: vi.fn(),
  fetchPluginCredentialBundle: vi.fn(),
  savePluginSettings: vi.fn(),
  savePluginCredential: vi.fn(),
  savePluginCredentialAccount: vi.fn(),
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

vi.mock("@/api", () => ({
  request: vi.fn(),
}));

vi.mock("./api", () => ({
  fetchPluginSettings: mocks.fetchPluginSettings,
  fetchPluginCredentialBundle: mocks.fetchPluginCredentialBundle,
  savePluginSettings: mocks.savePluginSettings,
  savePluginCredential: mocks.savePluginCredential,
  savePluginCredentialAccount: mocks.savePluginCredentialAccount,
  invokePluginAction: mocks.invokePluginAction,
}));

afterEach(cleanup);

beforeEach(() => {
  vi.clearAllMocks();
  mocks.fetchPluginSettings.mockResolvedValue({});
  mocks.fetchPluginCredentialBundle.mockResolvedValue({
    sites: {},
    accounts: {},
    selection: {},
  });
  mocks.savePluginSettings.mockResolvedValue({});
  mocks.savePluginCredential.mockResolvedValue({});
  mocks.savePluginCredentialAccount.mockResolvedValue({
    sites: {},
    accounts: {},
    selection: {},
  });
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
    permissions: ["credentials"],
    actions: [],
    sections: [],
    schema,
  };
}

describe("SettingsSchemaForm（§3.2 通用渲染）", () => {
  /** 等首次 load（settings + credentials）的微任务落地，避免用户输入被随后到达的初始值覆盖。 */
  async function flushLoad() {
    await waitFor(() => expect(mocks.fetchPluginCredentialBundle).toHaveBeenCalled());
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

  it("凭证字段：不回显已保存明文，按 名称→说明→已保存账号→粘贴框 排序", async () => {
    mocks.fetchPluginCredentialBundle.mockResolvedValue({
      sites: { bilibili: { cookie: "old-cookie" } },
      accounts: {
        bilibili: [
          { site: "bilibili", id: "a1", name: "主号", primary: true },
          { site: "bilibili", id: "a2", name: "小号", primary: false },
        ],
      },
      selection: {},
    });
    const { container } = render(
      <SettingsSchemaForm
        plugin={makePlugin({
          groups: [
            {
              id: "cred",
              title: "凭证",
              fields: [
                {
                  type: "credential",
                  key: "cookie",
                  label: "B 站 Cookie（可选，解锁更高画质）",
                  help: "Cookie 只用来让应用内播放器拿到更高清晰度。",
                  site: "bilibili",
                  field: "cookie",
                },
              ],
            },
          ],
        })}
      />,
    );
    const label = await screen.findByText("B 站 Cookie（可选，解锁更高画质）");
    const help = screen.getByText("Cookie 只用来让应用内播放器拿到更高清晰度。");
    const savedTitle = await screen.findByText("plugins.credential_saved_accounts");
    const input = container.querySelector('input[type="password"]') as HTMLInputElement;
    expect(input.value).toBe("");
    expect(container.textContent).not.toContain("old-cookie");
    expect(
      label.compareDocumentPosition(help) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(
      help.compareDocumentPosition(savedTitle) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(
      savedTitle.compareDocumentPosition(input) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(screen.getByText("主号")).toBeTruthy();
    expect(screen.getByText("小号")).toBeTruthy();

    // 点另一个账号 → 立即调 savePluginCredentialAccount，不需要点保存
    mocks.savePluginCredentialAccount.mockResolvedValue({
      sites: { bilibili: { cookie: "old-cookie" } },
      accounts: {
        bilibili: [
          { site: "bilibili", id: "a1", name: "主号", primary: true },
          { site: "bilibili", id: "a2", name: "小号", primary: false },
        ],
      },
      selection: { bilibili: "a2" },
    });
    fireEvent.click(screen.getByRole("radio", { name: /小号/ }));
    await waitFor(() =>
      expect(mocks.savePluginCredentialAccount).toHaveBeenCalledWith(
        "rsshub",
        "bilibili",
        "a2",
      ),
    );
  });

  it("凭证字段：只提交本次新粘贴的非空值，同站点多字段合并提交", async () => {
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
    await flushLoad();
    const keyInput = screen.getByLabelText("API Key");
    expect((keyInput as HTMLInputElement).value).toBe("");
    fireEvent.change(keyInput, { target: { value: "new-key" } });
    await waitFor(() =>
      expect((screen.getByText("plugins.schema_save") as HTMLButtonElement).disabled).toBe(false),
    );
    fireEvent.click(screen.getByText("plugins.schema_save"));
    await waitFor(() =>
      expect(mocks.savePluginCredential).toHaveBeenCalledWith("rsshub", "custom-site", {
        apiKey: "new-key",
      }),
    );
  });

  it("凭证字段：没有 credentials 权限时显示接口错误", async () => {
    mocks.fetchPluginCredentialBundle.mockRejectedValue(
      new Error("permission denied: credentials"),
    );
    render(
      <SettingsSchemaForm
        plugin={{
          ...makePlugin({
            groups: [
              {
                id: "cred",
                title: "凭证",
                fields: [
                  { type: "credential", key: "cookie", label: "B 站 Cookie", site: "bilibili", field: "cookie" },
                ],
              },
            ],
          }),
          permissions: [],
        }}
      />,
    );
    expect((await screen.findByRole("alert")).textContent).toContain(
      "permission denied: credentials",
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
    mocks.fetchPluginCredentialBundle.mockResolvedValue({
      sites: { bilibili: { cookie: "old-cookie" } },
      accounts: { bilibili: [{ site: "bilibili", id: "a1", name: "主号", primary: true }] },
      selection: {},
    });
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
    mocks.fetchPluginCredentialBundle.mockResolvedValue({
      sites: { bilibili: { cookie: "old-cookie" } },
      accounts: { bilibili: [{ site: "bilibili", id: "a1", name: "主号", primary: true }] },
      selection: {},
    });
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

  it("清除类动作确认框动态提示会删除凭证库中该站点全部账号", async () => {
    mocks.invokePluginAction.mockResolvedValue({ kind: "toast" });
    mocks.fetchPluginCredentialBundle.mockResolvedValue({
      sites: { bilibili: { cookie: "old-cookie" } },
      accounts: {
        bilibili: [
          { site: "bilibili", id: "a1", name: "主号", primary: true },
          { site: "bilibili", id: "a2", name: "小号", primary: false },
        ],
      },
      selection: {},
    });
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
              actions: [
                {
                  id: "cookie.clear",
                  label: "清除",
                  clearsCredential: "bilibili",
                  confirm: { title: "清除 B 站 Cookie？", body: "将删除全部账号", danger: true },
                },
              ],
            },
          ],
        })}
      />,
    );
    await flushLoad();
    fireEvent.click(screen.getByText("清除"));
    expect(await screen.findByText(/schema_clear_credential_warning/)).toBeTruthy();
    expect(screen.getByText(/schema_clear_credential_warning/).textContent).toContain('"count":2');
    const dialog = await screen.findByRole("alertdialog");
    fireEvent.click(within(dialog).getByRole("button", { name: "清除 B 站 Cookie？" }));
    await waitFor(() =>
      expect(mocks.savePluginCredential).toHaveBeenCalledWith("rsshub", "bilibili", { cookie: "" }),
    );
  });

  it("任意 credential 字段都有清除入口：确认后提交空串清掉该字段", async () => {
    mocks.fetchPluginCredentialBundle.mockResolvedValue({
      sites: { openai: { apiKey: "sk-old" } },
      accounts: { openai: [{ site: "openai", id: "a1", name: "Key 1", primary: true }] },
      selection: {},
    });
    render(
      <SettingsSchemaForm
        plugin={makePlugin({
          groups: [
            {
              id: "cred",
              title: "凭证",
              fields: [
                { type: "credential", key: "apiKey", label: "API Key", site: "openai", field: "apiKey" },
              ],
            },
          ],
        })}
      />,
    );
    await flushLoad();
    fireEvent.click(screen.getByText("plugins.credential_clear"));
    expect(await screen.findByText("plugins.credential_clear_generic")).toBeTruthy();
    fireEvent.click(screen.getByText("plugins.credential_clear_confirm"));
    await waitFor(() =>
      expect(mocks.savePluginCredential).toHaveBeenCalledWith("rsshub", "openai", { apiKey: "" }),
    );
    expect(mocks.showToast).toHaveBeenCalledWith("plugins.credential_clear_success");
  });

  it("Cookie 字段的清除确认会提示站点账号数量", async () => {
    mocks.fetchPluginCredentialBundle.mockResolvedValue({
      sites: { bilibili: { cookie: "old-cookie" } },
      accounts: {
        bilibili: [{ site: "bilibili", id: "a1", name: "主号", primary: true }],
      },
      selection: {},
    });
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
            },
          ],
        })}
      />,
    );
    await flushLoad();
    fireEvent.click(screen.getByText("plugins.credential_clear"));
    expect(await screen.findByText(/credential_clear_site_warning/)).toBeTruthy();
    expect(screen.getByText(/credential_clear_site_warning/).textContent).toContain('"count":1');
  });

  it("声明 credentials 权限的单站点插件自动展示站点凭证组且不重复渲染密码输入框", async () => {
    const plugin: PluginMeta = {
      ...makePlugin({
        groups: [{
          id: "g", title: "基础",
          fields: [{ type: "password", key: "api_key", label: "API Key" }],
        }],
      }),
      id: "deepl", name: "DeepL",
      permissions: ["translate.text", "credentials"],
      credentialSites: ["deepl.com"],
    };
    render(<SettingsSchemaForm plugin={plugin} />);
    await flushLoad();
    expect(screen.getAllByText(/plugins.schema_credential_group_title/).length).toBeGreaterThan(0);
    expect(screen.getByText(/plugins.credential_accounts_only_label/)).toBeTruthy();
    expect(screen.getAllByLabelText("API Key")).toHaveLength(1);
  });

  it("未声明 credentials 权限的插件不自动生成站点凭证组，加载与保存都不请求凭证接口", async () => {
    const plugin: PluginMeta = {
      ...makePlugin({
        groups: [{
          id: "g", title: "基础",
          fields: [{ type: "password", key: "api_key", label: "API Key" }],
        }],
      }),
      id: "no-perm", name: "NoPerm",
      permissions: ["translate.text"],
      credentialSites: ["deepl.com"],
    };
    render(<SettingsSchemaForm plugin={plugin} />);
    const input = (await screen.findByLabelText("API Key")) as HTMLInputElement;
    await waitFor(() => expect(mocks.fetchPluginSettings).toHaveBeenCalledWith("no-perm"));
    expect(screen.queryByText(/plugins.schema_credential_group_title/)).toBeNull();
    expect(mocks.fetchPluginCredentialBundle).not.toHaveBeenCalled();

    fireEvent.change(input, { target: { value: "sk-new" } });
    const save = screen.getByText("plugins.schema_save") as HTMLButtonElement;
    await waitFor(() => expect(save.disabled).toBe(false));
    fireEvent.click(save);
    await waitFor(() => expect(mocks.savePluginSettings).toHaveBeenCalled());
    expect(mocks.fetchPluginCredentialBundle).not.toHaveBeenCalled();
  });

  it("内置插件未写 credentials 权限也自动生成站点凭证组并请求凭证接口", async () => {
    const plugin: PluginMeta = {
      ...makePlugin({
        groups: [{
          id: "g", title: "基础",
          fields: [{ type: "password", key: "api_key", label: "API Key" }],
        }],
      }),
      id: "builtin-cred", name: "Builtin Cred", builtin: true,
      permissions: ["network"],
      credentialSites: ["deepl.com"],
    };
    render(<SettingsSchemaForm plugin={plugin} />);
    await flushLoad();
    expect(screen.getAllByText(/plugins.schema_credential_group_title/).length).toBeGreaterThan(0);
    expect(mocks.fetchPluginCredentialBundle).toHaveBeenCalledWith("builtin-cred");
  });

  it("permissions 带空白时按 credentials 判定（与后端 DeclaresPermission 同口径）", async () => {
    const plugin: PluginMeta = {
      ...makePlugin({
        groups: [{
          id: "g", title: "基础",
          fields: [{ type: "text", key: "url", label: "地址" }],
        }],
      }),
      id: "spaced-perm", name: "Spaced Perm",
      permissions: [" credentials "],
      credentialSites: ["deepl.com"],
    };
    render(<SettingsSchemaForm plugin={plugin} />);
    await flushLoad();
    expect(screen.getAllByText(/plugins.schema_credential_group_title/).length).toBeGreaterThan(0);
    expect(mocks.fetchPluginCredentialBundle).toHaveBeenCalledWith("spaced-perm");
  });

  it("凭证选择为 __none__ 时不回退高亮默认账号", async () => {
    mocks.fetchPluginCredentialBundle.mockResolvedValue({
      sites: { bilibili: { cookie: "old-cookie" } },
      accounts: {
        bilibili: [
          { site: "bilibili", id: "a1", name: "主号", primary: true },
          { site: "bilibili", id: "a2", name: "小号", primary: false },
        ],
      },
      selection: { bilibili: "__none__" },
    });
    render(
      <SettingsSchemaForm
        plugin={makePlugin({
          groups: [{
            id: "cred",
            title: "凭证",
            fields: [{ type: "credential", key: "cookie", label: "Cookie", site: "bilibili", field: "cookie" }],
          }],
        })}
      />,
    );
    await flushLoad();
    const primary = screen.getByRole("radio", { name: /主号/ }) as HTMLInputElement;
    const secondary = screen.getByRole("radio", { name: /小号/ }) as HTMLInputElement;
    expect(primary.checked).toBe(false);
    expect(secondary.checked).toBe(false);
  });

  it("清空已保存的 secret/password 字段并保存前先确认，确认后才提交空值", async () => {
    mocks.fetchPluginSettings.mockResolvedValue({ api_key: "••••••••" });
    render(
      <SettingsSchemaForm
        plugin={makePlugin({
          groups: [{ id: "g", title: "基础", fields: [{ type: "password", key: "api_key", label: "API Key" }] }],
        })}
      />,
    );
    const input = (await screen.findByLabelText("API Key")) as HTMLInputElement;
    await flushLoad();
    expect(input.value).toBe("••••••••");
    fireEvent.change(input, { target: { value: "" } });
    const save = screen.getByText("plugins.schema_save") as HTMLButtonElement;
    await waitFor(() => expect(save.disabled).toBe(false));
    fireEvent.click(save);
    expect(await screen.findByText("plugins.secret_clear_confirm_title")).toBeTruthy();
    expect(mocks.savePluginSettings).not.toHaveBeenCalled();
    fireEvent.click(screen.getByText("plugins.secret_clear_confirm"));
    await waitFor(() =>
      expect(mocks.savePluginSettings).toHaveBeenCalledWith("rsshub", expect.objectContaining({ api_key: "" })),
    );
  });
})
