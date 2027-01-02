import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act, cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import type { PanelSpec } from "./declarative";
import { PluginDeclarativePanel } from "./DeclarativePanel";
import { resetPluginAreas } from "./useAreas";
import { registerPluginHostNavigate } from "./plugin-navigate-host";

const mocks = vi.hoisted(() => ({
  invokePluginAction: vi.fn(),
  fetchPluginAreas: vi.fn(),
  showToast: vi.fn(),
  copyToClipboard: vi.fn(),
  invalidateEntryCardDecorations: vi.fn(),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string, options?: Record<string, unknown>) =>
      options && "kind" in options ? `${key}:${String(options.kind)}` : key,
    i18n: { language: "zh" },
  }),
}));

vi.mock("@/stores/toast-store", () => ({
  showToast: mocks.showToast,
  copyToClipboard: mocks.copyToClipboard,
}));

vi.mock("./entry-card-decorations", () => ({
  invalidateEntryCardDecorations: mocks.invalidateEntryCardDecorations,
}));

vi.mock("./api", async (importOriginal) => ({
  ...(await importOriginal<typeof import("./api")>()),
  invokePluginAction: mocks.invokePluginAction,
  fetchPluginAreas: mocks.fetchPluginAreas,
}));

type Row = NonNullable<Extract<PanelSpec["sections"][number], { type: "linkList" }>["rows"]>[number];

function panelSpec(rows: Row[]): Record<string, unknown> {
  return {
    sections: [
      {
        type: "form",
        title: "新建分享",
        description: "选择分享目标或订阅，生成只读链接。",
        fields: [
          {
            key: "target",
            type: "select",
            label: "分享目标",
            exclusiveGroup: "target",
            default: "folder:7",
            sections: [
              { id: "views", label: "内容视图", options: [{ value: "view:article", label: "文章视图" }] },
              {
                id: "folders",
                label: "订阅文件夹",
                options: [{ value: "folder:7", label: "技术", depth: 0 }],
              },
            ],
          },
          {
            key: "feeds",
            type: "multiSelect",
            label: "或按订阅分享",
            exclusiveGroup: "target",
            searchable: true,
            default: [],
            options: [
              { value: "1", label: "少数派" },
              { value: "2", label: "V2EX" },
            ],
          },
          {
            key: "expiryDays",
            type: "select",
            label: "有效期",
            required: true,
            default: "7",
            options: [
              { value: "7", label: "7 天" },
              { value: "0", label: "永久" },
            ],
          },
          { key: "webEnabled", type: "switch", label: "开放网页版", default: true },
        ],
        submit: {
          action: "createLink",
          label: "生成链接",
          style: "primary",
          surface: "settings.section",
          params: { targetType: "folder", targetId: "7" },
        },
      },
      {
        type: "linkList",
        title: "已有链接",
        count: `${rows.length} 条`,
        emptyTitle: "还没有分享链接",
        emptyDescription: "用上面的表单生成第一条。",
        rows,
      },
    ],
    refresh: { action: "settingsPanel", label: "刷新", surface: "settings.section" },
  };
}

function row(id: string, title: string, url: string): Row {
  return {
    key: id,
    title,
    badges: [
      { label: "文件夹", tone: "neutral" },
      { label: "有效", tone: "success" },
    ],
    meta: ["创建于 2026-12-29 10:00", "7 天后过期"],
    links: [
      { label: "网页", url: `${url}/web`, open: true },
      { label: "JSON", url: `${url}/json` },
    ],
    actions: [
      {
        id: "revoke",
        action: "revokeLink",
        label: "撤销",
        style: "danger",
        surface: "settings.section",
        params: { id },
        confirm: "撤销后该公开链接立即失效，且不可恢复。",
        confirmLabel: "确认撤销",
        cancelLabel: "取消",
      },
    ],
  };
}

function press(element: Element) {
  fireEvent.mouseDown(element);
  fireEvent.mouseUp(element);
  fireEvent.click(element);
}

beforeEach(() => {
  mocks.invokePluginAction.mockReset();
  mocks.fetchPluginAreas.mockReset().mockResolvedValue({ areas: [], dictionaries: {}, capabilities: [] });
  mocks.showToast.mockReset();
  mocks.copyToClipboard.mockReset().mockResolvedValue(true);
  mocks.invalidateEntryCardDecorations.mockReset();
  resetPluginAreas();
});

afterEach(() => {
  cleanup();
});

describe("PluginDeclarativePanel · 设置卡片内嵌宿主面板", () => {
  it("面板加载回执带 navigate：交给宿主处理器一次（与 AreaHost reload 口径一致）", async () => {
    const host = vi.fn();
    registerPluginHostNavigate(host);
    try {
      mocks.invokePluginAction.mockResolvedValueOnce({
        kind: "panel",
        payload: panelSpec([]),
        navigate: { settings: true },
      });

      render(<PluginDeclarativePanel plugin="demo" loadAction="settingsPanel" surface="settings.section" />);
      expect(await screen.findByText("新建分享")).toBeTruthy();
      await waitFor(() => expect(host).toHaveBeenCalledTimes(1));
      expect(host).toHaveBeenCalledWith({ settings: true }, "demo");
    } finally {
      registerPluginHostNavigate(null);
    }
  });

  it("面板动作回执带 navigate：旧轨直接 invokePluginAction 也会交给宿主处理器一次", async () => {
    const host = vi.fn();
    registerPluginHostNavigate(host);
    try {
      mocks.invokePluginAction.mockImplementation(async (_plugin: string, action: string) => {
        if (action === "createLink") {
          return { kind: "toast", message: "已生成分享链接", navigate: { settings: true } };
        }
        return { kind: "panel", payload: panelSpec([]) };
      });

      render(<PluginDeclarativePanel plugin="demo" loadAction="settingsPanel" surface="settings.section" />);
      expect(await screen.findByText("新建分享")).toBeTruthy();
      press(screen.getByRole("button", { name: "生成链接" }));

      await waitFor(() => expect(host).toHaveBeenCalledTimes(1));
      expect(host).toHaveBeenCalledWith({ settings: true }, "demo");
    } finally {
      registerPluginHostNavigate(null);
    }
  });

  it("先骨架、拉 PanelSpec 后渲染表单+空态；无 iframe、无原生 select、无独立滚动容器", async () => {
    let resolveSpec: (value: unknown) => void = () => {};
    mocks.invokePluginAction.mockReturnValueOnce(
      new Promise((resolve) => {
        resolveSpec = resolve;
      }),
    );
    const { container } = render(
      <PluginDeclarativePanel plugin="demo" loadAction="settingsPanel" surface="settings.section" />,
    );
    expect(container.querySelector('[data-slot="plugin-panel-skeleton"]')).not.toBeNull();

    await act(async () => {
      resolveSpec({ kind: "panel", payload: panelSpec([]) });
    });

    expect(await screen.findByText("新建分享")).toBeTruthy();
    expect(screen.getByText("已有链接")).toBeTruthy();
    expect(screen.getByText("还没有分享链接")).toBeTruthy();
    expect(screen.getByText("用上面的表单生成第一条。")).toBeTruthy();
    // 全部宿主控件：0 个 iframe、0 个原生 select
    expect(container.querySelectorAll("iframe")).toHaveLength(0);
    expect(container.querySelectorAll("select")).toHaveLength(0);
    // 面板自身不创建滚动容器，整页滚动交给设置抽屉
    expect(container.querySelector(".overflow-y-auto,.overflow-auto")).toBeNull();
    expect(container.querySelector('[data-slot="plugin-declarative-panel"]')?.className).not.toContain("overflow");
  });

  it("初始加载失败 → 行内错误 + 重试；重试成功后渲染面板", async () => {
    mocks.invokePluginAction
      .mockRejectedValueOnce(new Error("插件暂时不可用"))
      .mockResolvedValueOnce({ kind: "panel", payload: panelSpec([]) });

    const { container } = render(
      <PluginDeclarativePanel plugin="demo" loadAction="settingsPanel" surface="settings.section" />,
    );
    expect(await screen.findByText("插件暂时不可用")).toBeTruthy();
    const retry = screen.getByRole("button", { name: /plugin_area\.retry/i });
    press(retry);

    expect(await screen.findByText("新建分享")).toBeTruthy();
    expect(mocks.invokePluginAction).toHaveBeenCalledTimes(2);
    expect(container.querySelectorAll("select")).toHaveLength(0);
  });

  it("表单提交：校验通过后带隐藏 params/字段值调 createLink，成功后重置表单并重拉面板", async () => {
    let rows: Row[] = [];
    mocks.invokePluginAction.mockImplementation(async (_plugin: string, action: string) => {
      if (action === "createLink") {
        rows = [row("new-id", "技术", "https://krss.example/share/new-id")];
        return {
          kind: "linkResult",
          payload: {
            title: "分享链接已生成",
            items: [{ label: "网页", url: "https://krss.example/share/new-id", open: true }],
          },
          message: "已生成分享链接",
        };
      }
      return { kind: "panel", payload: panelSpec(rows) };
    });

    render(<PluginDeclarativePanel plugin="demo" loadAction="settingsPanel" surface="settings.section" />);
    expect(await screen.findByText("还没有分享链接")).toBeTruthy();

    press(screen.getByRole("button", { name: "生成链接" }));

    await waitFor(() => expect(document.querySelector('[data-slot="plugin-panel-row"]')).not.toBeNull());
    expect(mocks.invokePluginAction).toHaveBeenCalledWith(
      "demo",
      "createLink",
      expect.objectContaining({
        surface: "settings.section",
        selection: {},
        params: expect.objectContaining({
          targetType: "folder",
          targetId: "7",
          target: "folder:7",
          feeds: [],
          expiryDays: "7",
          webEnabled: true,
        }),
        lang: "zh",
      }),
    );
    expect(mocks.showToast).toHaveBeenCalledWith("已生成分享链接");
    // 提交后刷列表：settingsPanel 至少被调了 2 次（首载 + 提交后）
    expect(
      mocks.invokePluginAction.mock.calls.filter((call) => call[1] === "settingsPanel").length,
    ).toBeGreaterThanOrEqual(2);
    // 结果由宿主展示（此面板只负责刷新列表，不渲染插件 HTML）
    expect(document.body.querySelector("iframe")).toBeNull();
  });

  it("表单提交失败：保留输入并显示行内错误 + 重试；重试成功", async () => {
    let failOnce = true;
    let rows: Row[] = [];
    mocks.invokePluginAction.mockImplementation(async (_plugin: string, action: string) => {
      if (action === "createLink") {
        if (failOnce) {
          failOnce = false;
          throw new Error("创建链接失败");
        }
        rows = [row("new-id", "技术", "https://krss.example/share/new-id")];
        return { kind: "linkResult", payload: { title: "ok", items: [{ label: "JSON", url: "/share/new-id/json" }] } };
      }
      return { kind: "panel", payload: panelSpec(rows) };
    });

    render(<PluginDeclarativePanel plugin="demo" loadAction="settingsPanel" surface="settings.section" />);
    await screen.findByText("还没有分享链接");

    press(screen.getByRole("button", { name: "生成链接" }));
    expect(await screen.findByText("创建链接失败")).toBeTruthy();

    press(screen.getByRole("button", { name: /plugin_area\.retry/i }));
    await waitFor(() => expect(document.querySelector('[data-slot="plugin-panel-row"]')).not.toBeNull());
    expect(mocks.invokePluginAction.mock.calls.filter((call) => call[1] === "createLink")).toHaveLength(2);
  });

  it("列表：复制/打开、两段撤销确认（取消→确认）、刷新重拉、错误重试", async () => {
    let rows: Row[] = [row("abc", "技术", "https://krss.example/share/abc")];
    mocks.invokePluginAction.mockImplementation(async (_plugin: string, action: string) => {
      if (action === "revokeLink") {
        rows = [];
        return { kind: "data", payload: {}, message: "已撤销分享链接" };
      }
      return { kind: "panel", payload: panelSpec(rows) };
    });

    const { container } = render(
      <PluginDeclarativePanel plugin="demo" loadAction="settingsPanel" surface="settings.section" />,
    );
    expect(await screen.findByText("1 条")).toBeTruthy();
    const rowEl = container.querySelector('[data-slot="plugin-panel-row"]');
    expect(rowEl?.textContent).toContain("技术");
    expect(screen.getByText("文件夹")).toBeTruthy();
    expect(screen.getByText("有效")).toBeTruthy();

    // 复制 JSON 链接
    const copyButtons = screen.getAllByRole("button", { name: /plugin_area\.links\.copy/i });
    press(copyButtons[1] as Element);
    await waitFor(() =>
      expect(mocks.copyToClipboard).toHaveBeenCalledWith(
        "https://krss.example/share/abc/json",
        "plugin_area.links.copied",
        "actions.copy_failed",
      ),
    );
    await screen.findByText("plugin_area.links.copied_short");

    // 只有 open=true 的网页链接显示打开按钮
    const openButtons = screen.getAllByRole("button", { name: /plugin_area\.links\.open_aria/i });
    expect(openButtons).toHaveLength(1);

    // 两段确认：先点「撤销」出确认条；取消不调接口
    const revoke = screen.getByRole("button", { name: "撤销" });
    press(revoke);
    const confirmBox = container.querySelector('[data-slot="plugin-panel-confirm"]');
    expect(confirmBox).not.toBeNull();
    expect(confirmBox?.textContent).toContain("撤销后该公开链接立即失效，且不可恢复。");
    press(screen.getByRole("button", { name: "取消" }));
    expect(container.querySelector('[data-slot="plugin-panel-confirm"]')).toBeNull();
    expect(mocks.invokePluginAction.mock.calls.some((call) => call[1] === "revokeLink")).toBe(false);

    // 再点撤销 → 确认撤销
    press(screen.getByRole("button", { name: "撤销" }));
    press(screen.getByRole("button", { name: "确认撤销" }));
    await waitFor(() => expect(screen.getByText("还没有分享链接")).toBeTruthy());
    expect(mocks.invokePluginAction).toHaveBeenCalledWith(
      "demo",
      "revokeLink",
      expect.objectContaining({ surface: "settings.section", params: { id: "abc" }, lang: "zh" }),
    );
    expect(mocks.showToast).toHaveBeenCalledWith("已撤销分享链接");

    // 刷新按钮重拉 settingsPanel
    const before = mocks.invokePluginAction.mock.calls.filter((call) => call[1] === "settingsPanel").length;
    press(screen.getByRole("button", { name: /plugin_area\.panel\.refresh/i }));
    await waitFor(() =>
      expect(mocks.invokePluginAction.mock.calls.filter((call) => call[1] === "settingsPanel").length).toBe(
        before + 1,
      ),
    );
  });

  it("刷新失败：保留旧列表并显示刷新错误 + 重试", async () => {
    let failRefresh = false;
    const rows: Row[] = [row("abc", "技术", "https://krss.example/share/abc")];
    mocks.invokePluginAction.mockImplementation(async (_plugin: string, action: string) => {
      if (action === "revokeLink") {
        throw new Error("撤销失败");
      }
      if (failRefresh) {
        failRefresh = false;
        throw new Error("刷新失败");
      }
      return { kind: "panel", payload: panelSpec(rows) };
    });

    const { container } = render(
      <PluginDeclarativePanel plugin="demo" loadAction="settingsPanel" surface="settings.section" />,
    );
    await waitFor(() => expect(container.querySelector('[data-slot="plugin-panel-row"]')).not.toBeNull());

    // 撤销行内错误（不弹窗、不丢列表）
    press(screen.getByRole("button", { name: "撤销" }));
    press(screen.getByRole("button", { name: "确认撤销" }));
    expect(await screen.findByText("撤销失败")).toBeTruthy();
    expect(container.querySelector('[data-slot="plugin-panel-row"]')).not.toBeNull();

    failRefresh = true;
    press(screen.getByRole("button", { name: /plugin_area\.panel\.refresh/i }));
    expect(await screen.findByText("刷新失败")).toBeTruthy();
    // 旧列表仍在
    expect(container.querySelector('[data-slot="plugin-panel-row"]')).not.toBeNull();

    press(screen.getByRole("button", { name: /plugin_area\.retry/i }));
    await waitFor(() => expect(screen.queryByText("刷新失败")).toBeNull());
    expect(container.querySelector('[data-slot="plugin-panel-row"]')).not.toBeNull();
  });
});
describe("PluginDeclarativePanel · info 分节", () => {
  function infoPanelSpec(url = "https://krss.example/api/greader.php"): Record<string, unknown> {
    return {
      sections: [
        {
          type: "info",
          title: "客户端接入",
          description: "在阅读器里添加以下任一接口。",
          groups: [
            {
              key: "greader",
              title: "Google Reader API",
              description: "适用于 Reeder、FeedMe 等客户端。",
              badges: [{ label: "已开启", tone: "success" }],
              items: [
                {
                  key: "url",
                  label: "服务器地址",
                  value: url,
                  hint: "完整地址含 /api/greader.php",
                  mono: true,
                  copyable: true,
                },
                { key: "user", label: "用户名", value: "krss", copyable: false },
              ],
            },
            {
              key: "fever",
              title: "Fever API",
              badges: [{ label: "已关闭", tone: "neutral" }],
              items: [{ label: "服务器地址", value: "https://krss.example/api/fever.php" }],
            },
          ],
          actions: [
            {
              id: "rotate",
              action: "rotatePassword",
              label: "重新生成专用密码",
              style: "secondary",
              surface: "settings.section",
              confirm: "旧密码立即失效，所有客户端需要重新填写。",
              confirmLabel: "确认重置",
              cancelLabel: "取消",
            },
          ],
        },
        {
          type: "form",
          title: "账号",
          fields: [{ key: "username", type: "text", label: "用户名", default: "krss" }],
          submit: { action: "saveSettings", label: "保存", style: "primary", surface: "settings.section" },
        },
      ],
      refresh: { action: "settingsPanel", label: "刷新", surface: "settings.section" },
    };
  }

  it("渲染分组/徽标/等宽值/复制按钮与表单；无 iframe，组间发丝线而非嵌套卡片", async () => {
    mocks.invokePluginAction.mockResolvedValue({ kind: "panel", payload: infoPanelSpec() });
    const { container } = render(
      <PluginDeclarativePanel plugin="reader-api" loadAction="settingsPanel" surface="settings.section" />,
    );
    expect(await screen.findByText("客户端接入")).toBeTruthy();
    expect(screen.getByText("Google Reader API")).toBeTruthy();
    expect(screen.getByText("Fever API")).toBeTruthy();
    expect(screen.getByText("已开启")).toBeTruthy();
    expect(screen.getByText("已关闭")).toBeTruthy();
    expect(screen.getByText("完整地址含 /api/greader.php")).toBeTruthy();
    expect(container.querySelectorAll('[data-slot="plugin-info-group"]')).toHaveLength(2);
    expect(container.querySelectorAll('[data-slot="plugin-info-item"]')).toHaveLength(3);
    expect(container.querySelectorAll("iframe")).toHaveLength(0);
    expect(container.querySelector(".overflow-y-auto,.overflow-auto")).toBeNull();
    const urlText = screen.getByText("https://krss.example/api/greader.php");
    expect(urlText.className).toContain("font-mono");
    expect(screen.getByText("账号")).toBeTruthy();
    // 仅 copyable=true 的条目有复制按钮
    expect(screen.getAllByRole("button", { name: /plugin_area\.info\.copy_aria/i })).toHaveLength(1);
  });

  it("分组标题行开关：关闭时折叠该组信息/字段，切换调用 action 并带 {key: next} 参数后重拉面板", async () => {
    let enabled = true;
    const panelWith = (checked: boolean): Record<string, unknown> => {
      const base = infoPanelSpec() as { sections: unknown[] };
      const info = base.sections[0] as { groups: Record<string, unknown>[] };
      info.groups[0] = {
        key: "greader",
        title: "Google Reader API",
        description: "适用于 Reeder、FeedMe 等客户端。",
        toggle: {
          key: "greaderEnabled",
          label: "启用 Google Reader API",
          checked,
          action: { action: "saveSettings", surface: "settings.section" },
        },
        items: [
          { key: "url", label: "服务器地址", value: "https://krss.example/api/greader.php", copyable: true },
        ],
        actions: [
          {
            id: "rotateGReaderPassword",
            action: "rotateGReaderPassword",
            label: "重新生成密码",
            style: "secondary",
            surface: "settings.section",
            confirm: "旧密码立即失效",
            confirmLabel: "确认重置",
            cancelLabel: "取消",
          },
        ],
      };
      info.groups[1] = {
        key: "fever",
        title: "Fever API",
        description: "适用于 Fluent Reader。",
        items: [{ label: "服务器地址", value: "https://krss.example/fever/" }],
      };
      return base;
    };
    mocks.invokePluginAction.mockImplementation(async (_plugin: string, action: string, req?: { params?: Record<string, unknown> }) => {
      if (action === "saveSettings") {
        enabled = Boolean(req?.params?.greaderEnabled);
        return { kind: "data", payload: {}, message: "设置已保存" };
      }
      return { kind: "panel", payload: panelWith(enabled) };
    });
    const { container } = render(
      <PluginDeclarativePanel plugin="reader-api" loadAction="settingsPanel" surface="settings.section" />,
    );
    await screen.findByText("客户端接入");
    const group = () => container.querySelector('[data-slot="plugin-info-group"][data-group-key="greader"]');
    expect(group()?.getAttribute("data-collapsed")).toBe("false");
    expect(screen.getByText("适用于 Reeder、FeedMe 等客户端。")).toBeTruthy();
    expect(screen.getByRole("button", { name: "重新生成密码" })).toBeTruthy();
    // 未提供 toggle 的分组默认展开
    expect(
      container.querySelector('[data-slot="plugin-info-group"][data-group-key="fever"]')?.getAttribute("data-collapsed"),
    ).toBe("false");

    const sw = screen.getByRole("switch", { name: "启用 Google Reader API" }) as HTMLInputElement;
    expect(sw.checked).toBe(true);
    sw.click();
    await waitFor(() => expect(group()?.getAttribute("data-collapsed")).toBe("true"));
    expect(mocks.invokePluginAction).toHaveBeenCalledWith(
      "reader-api",
      "saveSettings",
      expect.objectContaining({
        surface: "settings.section",
        params: { greaderEnabled: false },
      }),
    );
    // 折叠后组内描述、字段与动作按钮都不渲染
    expect(screen.queryByText("适用于 Reeder、FeedMe 等客户端。")).toBeNull();
    expect(screen.queryByText("https://krss.example/api/greader.php")).toBeNull();
    expect(screen.queryByRole("button", { name: "重新生成密码" })).toBeNull();
    expect(mocks.showToast).toHaveBeenCalledWith("设置已保存");
    const after = screen.getByRole("switch", { name: "启用 Google Reader API" }) as HTMLInputElement;
    expect(after.checked).toBe(false);
  });

  it("面板开关动作返回 refresh:decorations 时失效条目装饰仓，并按结果重拉面板", async () => {
    let marked = false;
    const specWith = (checked: boolean) => ({
      sections: [
        {
          type: "info",
          groups: [
            {
              key: "r18-feed",
              title: "标为 R18",
              toggle: {
                key: "marked",
                label: "R18 保护",
                checked,
                action: { action: "feedPanel" },
              },
            },
          ],
        },
      ],
    });
    mocks.invokePluginAction.mockImplementation(
      async (_plugin: string, _action: string, input: { params?: Record<string, unknown> }) => {
        if (input.params && "marked" in input.params) {
          marked = Boolean(input.params.marked);
          return { kind: "toast", message: "已将该订阅标记为 R18", refresh: ["decorations"] };
        }
        return { kind: "panel", payload: specWith(marked) };
      },
    );
    render(
      <PluginDeclarativePanel
        plugin="r18guard"
        loadAction="feedPanel"
        surface="feed.edit"
        selection={{ feedIds: ["3"] }}
      />,
    );
    const sw = (await screen.findByRole("switch", { name: "R18 保护" })) as HTMLInputElement;
    expect(sw.checked).toBe(false);
    fireEvent.click(sw);
    await waitFor(() => expect(mocks.invalidateEntryCardDecorations).toHaveBeenCalledTimes(1));
    expect(mocks.invokePluginAction).toHaveBeenCalledWith(
      "r18guard",
      "feedPanel",
      expect.objectContaining({
        surface: "feed.edit",
        selection: { feedIds: ["3"] },
        params: { marked: true },
      }),
    );
    await waitFor(() =>
      expect(
        (screen.getByRole("switch", { name: "R18 保护" }) as HTMLInputElement).checked,
      ).toBe(true),
    );
  });

  it("分组动作失败后收起确认条并显示行内错误", async () => {
    const base = infoPanelSpec() as { sections: { groups: Record<string, unknown>[] }[] };
    base.sections[0]!.groups[0] = {
      key: "greader",
      title: "Google Reader API",
      items: [{ key: "url", label: "服务器地址", value: "https://krss.example/api/greader.php" }],
      actions: [
        {
          id: "rotateGReaderPassword",
          action: "rotateGReaderPassword",
          label: "重新生成密码",
          style: "secondary",
          surface: "settings.section",
          confirm: "旧密码立即失效",
          confirmLabel: "确认重置",
          cancelLabel: "取消",
        },
      ],
    };
    mocks.invokePluginAction.mockImplementation(async (_plugin: string, action: string) => {
      if (action === "rotateGReaderPassword") throw new Error("重置失败");
      return { kind: "panel", payload: base };
    });
    const { container } = render(
      <PluginDeclarativePanel plugin="reader-api" loadAction="settingsPanel" surface="settings.section" />,
    );
    await screen.findByText("客户端接入");
    fireEvent.click(screen.getByRole("button", { name: "重新生成密码" }));
    expect(container.querySelector('[data-slot="plugin-panel-confirm"]')).not.toBeNull();
    fireEvent.click(screen.getByRole("button", { name: "确认重置" }));
    expect(await screen.findByText("重置失败")).toBeTruthy();
    expect(container.querySelector('[data-slot="plugin-panel-confirm"]')).toBeNull();
    expect(mocks.invokePluginAction).toHaveBeenCalledWith(
      "reader-api",
      "rotateGReaderPassword",
      expect.objectContaining({ surface: "settings.section" }),
    );
  });

  it("表单保存后等新 PanelSpec 到达再重置：开关显示刷新后的值而非旧默认值", async () => {
    let saved = false;
    const specWith = (greaderDefault: boolean) => {
      const base = infoPanelSpec() as { sections: unknown[] };
      base.sections[1] = {
        type: "form",
        title: "访问设置",
        fields: [
          { key: "greaderEnabled", type: "switch", label: "启用 Google Reader API", default: greaderDefault },
        ],
        submit: { action: "saveSettings", label: "保存设置", style: "primary", surface: "settings.section" },
      };
      return base;
    };
    mocks.invokePluginAction.mockImplementation(async (_plugin: string, action: string) => {
      if (action === "saveSettings") {
        saved = true;
        return { kind: "data", payload: {}, message: "设置已保存" };
      }
      return { kind: "panel", payload: specWith(!saved) };
    });
    const { container } = render(
      <PluginDeclarativePanel plugin="reader-api" loadAction="settingsPanel" surface="settings.section" />,
    );
    await screen.findByText("客户端接入");
    const sw = screen.getByRole("switch", { name: "启用 Google Reader API" }) as HTMLInputElement;
    expect(sw.checked).toBe(true);
    sw.click();
    expect(sw.checked).toBe(false);
    press(screen.getByRole("button", { name: "保存设置" }));
    await waitFor(() =>
      expect(mocks.invokePluginAction.mock.calls.filter((call) => call[1] === "settingsPanel").length).toBe(2),
    );
    const after = container.querySelector(
      'input[aria-label="启用 Google Reader API"]',
    ) as HTMLInputElement;
    expect(after.checked).toBe(false);
  });

  it("复制值为纯文本；info 动作两段确认、失败行内报错、成功后重拉面板", async () => {
    let failRotate = true;
    mocks.invokePluginAction.mockImplementation(async (_plugin: string, action: string) => {
      if (action === "rotatePassword") {
        if (failRotate) {
          failRotate = false;
          throw new Error("重置失败");
        }
        return { kind: "data", payload: {}, message: "已重新生成专用密码" };
      }
      return { kind: "panel", payload: infoPanelSpec() };
    });
    const { container } = render(
      <PluginDeclarativePanel plugin="reader-api" loadAction="settingsPanel" surface="settings.section" />,
    );
    await screen.findByText("客户端接入");

    press(screen.getByRole("button", { name: /plugin_area\.info\.copy_aria/i }));
    await waitFor(() =>
      expect(mocks.copyToClipboard).toHaveBeenCalledWith(
        "https://krss.example/api/greader.php",
        "plugin_area.info.copied_toast",
        "actions.copy_failed",
      ),
    );
    await screen.findByText("plugin_area.info.copied");

    // 确认条：取消不调接口
    press(screen.getByRole("button", { name: "重新生成专用密码" }));
    const confirmBox = container.querySelector('[data-slot="plugin-panel-confirm"]');
    expect(confirmBox?.textContent).toContain("旧密码立即失效");
    press(screen.getByRole("button", { name: "取消" }));
    expect(container.querySelector('[data-slot="plugin-panel-confirm"]')).toBeNull();
    expect(mocks.invokePluginAction.mock.calls.some((call) => call[1] === "rotatePassword")).toBe(false);

    // 确认后首次失败：保留确认条与内容并显示行内错误
    press(screen.getByRole("button", { name: "重新生成专用密码" }));
    press(screen.getByRole("button", { name: "确认重置" }));
    expect(await screen.findByText("重置失败")).toBeTruthy();
    expect(container.querySelector('[data-slot="plugin-panel-confirm"]')).not.toBeNull();

    // 再确认成功：toast + 重拉面板
    const before = mocks.invokePluginAction.mock.calls.filter((call) => call[1] === "settingsPanel").length;
    press(screen.getByRole("button", { name: "确认重置" }));
    await waitFor(() =>
      expect(mocks.invokePluginAction.mock.calls.filter((call) => call[1] === "settingsPanel").length).toBe(
        before + 1,
      ),
    );
    expect(mocks.showToast).toHaveBeenCalledWith("已重新生成专用密码");
    expect(mocks.invokePluginAction).toHaveBeenCalledWith(
      "reader-api",
      "rotatePassword",
      expect.objectContaining({ surface: "settings.section", selection: {}, lang: "zh" }),
    );
    expect(container.querySelector('[data-slot="plugin-panel-confirm"]')).toBeNull();
  });
});



describe("PluginDeclarativePanel · 切换式标签页与分组可编辑字段", () => {
  type ReaderState = {
    feverEnabled: boolean;
    greaderEnabled: boolean;
    feverUsername: string;
    feverPassword: string;
    greaderUsername: string;
    greaderPassword: string;
  };

  function tabsPanelSpec(state: ReaderState): Record<string, unknown> {
    const makeTab = (kind: "fever" | "greader") => {
      const isFever = kind === "fever";
      const title = isFever ? "Fever API" : "Google Reader API";
      return {
        key: kind,
        title,
        sections: [
          {
            type: "info",
            groups: [
              {
                key: kind,
                title: `${title} 配置`,
                description: isFever ? "适用于 Fluent Reader 等 Fever 客户端。" : "适用于 Reeder 等客户端。",
                items: [
                  {
                    key: `${kind}-url`,
                    label: "服务器地址",
                    value: isFever ? "https://krss.example/fever/" : "https://krss.example/api/greader.php",
                    copyable: true,
                  },
                ],
                fields: [
                  {
                    key: `${kind}Username`,
                    type: "text",
                    label: "用户名",
                    default: isFever ? state.feverUsername : state.greaderUsername,
                    required: true,
                    copyable: true,
                  },
                  {
                    key: `${kind}Password`,
                    type: "text",
                    label: "密码",
                    default: isFever ? state.feverPassword : state.greaderPassword,
                    required: true,
                    copyable: true,
                  },
                ],
                submit: {
                  action: "saveSettings",
                  label: `保存 ${title} 设置`,
                  surface: "settings.section",
                },
                toggle: {
                  key: `${kind}Enabled`,
                  label: `启用 ${title}`,
                  checked: isFever ? state.feverEnabled : state.greaderEnabled,
                  action: { action: "saveSettings", surface: "settings.section" },
                },
                actions: [
                  {
                    id: isFever ? "rotateFeverPassword" : "rotateGReaderPassword",
                    action: isFever ? "rotateFeverPassword" : "rotateGReaderPassword",
                    label: "重新生成密码",
                    style: "secondary",
                    surface: "settings.section",
                    confirm: "旧密码立即失效",
                    confirmLabel: "确认重置",
                    cancelLabel: "取消",
                  },
                ],
              },
            ],
          },
        ],
      };
    };
    // 顺序固定 Fever → Google Reader API
    return {
      sections: [{ type: "tabs", tabs: [makeTab("fever"), makeTab("greader")] }],
      refresh: { action: "settingsPanel", label: "刷新", surface: "settings.section" },
    };
  }

  function initialState(): ReaderState {
    return {
      feverEnabled: true,
      greaderEnabled: true,
      feverUsername: "krss",
      feverPassword: "f-pass",
      greaderUsername: "krss",
      greaderPassword: "g-pass",
    };
  }

  it("默认展示 Fever 标签、按顺序切换标签且不创建 iframe", async () => {
    mocks.invokePluginAction.mockResolvedValue({ kind: "panel", payload: tabsPanelSpec(initialState()) });
    const { container } = render(
      <PluginDeclarativePanel plugin="reader-api" loadAction="settingsPanel" surface="settings.section" />,
    );
    const tabs = await screen.findAllByRole("tab");
    expect(tabs.map((tab) => tab.textContent)).toEqual(["Fever API", "Google Reader API"]);
    expect(tabs[0]?.getAttribute("aria-selected")).toBe("true");
    expect(container.querySelectorAll("iframe")).toHaveLength(0);

    const feverPanel = container.querySelector('[data-slot="plugin-tab-panel"][data-tab-key="fever"]') as HTMLElement;
    const greaderPanel = container.querySelector('[data-slot="plugin-tab-panel"][data-tab-key="greader"]') as HTMLElement;
    expect(feverPanel.closest('[data-inert="true"]')).toBeNull();
    expect(greaderPanel.closest('[data-inert="true"]')).not.toBeNull();
    expect(greaderPanel.closest('[data-inert="true"]')?.className).toContain("data-[inert=true]:hidden");
    expect(feverPanel.textContent).toContain("Fever API 配置");

    fireEvent.click(screen.getByRole("tab", { name: "Google Reader API" }));
    await waitFor(() =>
      expect(screen.getByRole("tab", { name: "Google Reader API" }).getAttribute("aria-selected")).toBe("true"),
    );
    expect(greaderPanel.closest('[data-inert="true"]')).toBeNull();
    expect(feverPanel.closest('[data-inert="true"]')).not.toBeNull();
    expect(greaderPanel.textContent).toContain("Google Reader API 配置");
  });

  it("标签内直接编辑并复制当前输入值；保存只提交该协议字段并刷新默认值", async () => {
    let serverState = initialState();
    mocks.invokePluginAction.mockImplementation(async (_plugin: string, action: string, req?: { params?: Record<string, unknown> }) => {
      if (action === "saveSettings") {
        if (typeof req?.params?.feverUsername === "string") {
          serverState = { ...serverState, feverUsername: req.params.feverUsername.trim() };
        }
        if (typeof req?.params?.feverPassword === "string") {
          serverState = { ...serverState, feverPassword: req.params.feverPassword };
        }
        return { kind: "data", payload: {}, message: "设置已保存" };
      }
      return { kind: "panel", payload: tabsPanelSpec(serverState) };
    });

    const { container } = render(
      <PluginDeclarativePanel plugin="reader-api" loadAction="settingsPanel" surface="settings.section" />,
    );
    await screen.findByText("Fever API 配置");
    const feverFields = () =>
      container.querySelector(
        '[data-slot="plugin-tab-panel"][data-tab-key="fever"] [data-slot="plugin-info-fields"]',
      ) as HTMLElement;
    const username = () => feverFields().querySelector('input[aria-label="用户名"]') as HTMLInputElement;
    const password = () => feverFields().querySelector('input[aria-label="密码"]') as HTMLInputElement;
    expect(username().value).toBe("krss");
    expect(password().value).toBe("f-pass");

    fireEvent.change(username(), { target: { value: "  kuee@example.com  " } });
    fireEvent.change(password(), { target: { value: "new-f-pass" } });

    // 编辑后的当前值可直接一键复制
    const copyButtons = feverFields().querySelectorAll('button[aria-label="plugin_area.info.copy_aria"]');
    expect(copyButtons).toHaveLength(2);
    press(copyButtons[0] as Element);
    await waitFor(() =>
      expect(mocks.copyToClipboard).toHaveBeenCalledWith(
        "  kuee@example.com  ",
        "plugin_area.info.copied_toast",
        "actions.copy_failed",
      ),
    );
    await screen.findByText("plugin_area.info.copied");

    press(screen.getByRole("button", { name: "保存 Fever API 设置" }));
    await waitFor(() =>
      expect(mocks.invokePluginAction).toHaveBeenCalledWith(
        "reader-api",
        "saveSettings",
        expect.objectContaining({
          surface: "settings.section",
          params: { feverUsername: "  kuee@example.com  ", feverPassword: "new-f-pass" },
        }),
      ),
    );
    // 服务端去除首尾空格后的新默认值回填表单
    await waitFor(() => expect(username().value).toBe("kuee@example.com"));
    expect(password().value).toBe("new-f-pass");
    expect(mocks.showToast).toHaveBeenCalledWith("设置已保存");
    // GReader 字段未随 Fever 保存一起提交
    const saveCall = mocks.invokePluginAction.mock.calls.find((call) => call[1] === "saveSettings");
    expect(saveCall?.[2]?.params).not.toHaveProperty("greaderUsername");
  });

  it("跨标签复用相同 field.key 时输入框 DOM id 与 label htmlFor 仍各自唯一", async () => {
    const spec = {
      sections: [
        {
          type: "tabs",
          tabs: ["left", "right"].map((tabKey) => ({
            key: tabKey,
            title: tabKey,
            sections: [
              {
                type: "info",
                groups: [
                  {
                    key: tabKey,
                    title: `${tabKey} 配置`,
                    fields: [
                      {
                        key: "username",
                        type: "text",
                        label: "用户名",
                        default: tabKey,
                        copyable: true,
                      },
                    ],
                    submit: { action: "saveSettings", label: "保存" },
                  },
                ],
              },
            ],
          })),
        },
      ],
    };
    mocks.invokePluginAction.mockResolvedValue({ kind: "panel", payload: spec });
    const { container } = render(
      <PluginDeclarativePanel plugin="reader-api" loadAction="settingsPanel" surface="settings.section" />,
    );
    await screen.findByText("left 配置");
    const panels = Array.from(container.querySelectorAll<HTMLElement>('[data-slot="plugin-tab-panel"]'));
    expect(panels).toHaveLength(2);
    const ids = panels.map((panel) => panel.querySelector<HTMLInputElement>("input")?.id ?? "");
    expect(ids.every(Boolean)).toBe(true);
    expect(new Set(ids).size).toBe(2);
    panels.forEach((panel, index) => {
      const input = panel.querySelector<HTMLInputElement>("input");
      const label = panel.querySelector<HTMLLabelElement>("label[for]");
      expect(label?.htmlFor).toBe(input?.id);
      expect(document.getElementById(ids[index] ?? "")).toBe(input);
    });
  });

  it("启用开关折叠对应标签内容；重新生成密码后字段默认值随刷新更新", async () => {
    let state = initialState();
    mocks.invokePluginAction.mockImplementation(async (_plugin: string, action: string, req?: { params?: Record<string, unknown> }) => {
      if (action === "saveSettings") {
        if (typeof req?.params?.feverEnabled === "boolean") state = { ...state, feverEnabled: req.params.feverEnabled };
        return { kind: "data", payload: {}, message: "已保存" };
      }
      if (action === "rotateFeverPassword") {
        state = { ...state, feverPassword: "rotated-pass" };
        return { kind: "data", payload: {}, message: "已重新生成专用密码" };
      }
      return { kind: "panel", payload: tabsPanelSpec(state) };
    });
    const { container } = render(
      <PluginDeclarativePanel plugin="reader-api" loadAction="settingsPanel" surface="settings.section" />,
    );
    await screen.findByText("Fever API 配置");
    const feverGroup = () =>
      container.querySelector(
        '[data-slot="plugin-tab-panel"][data-tab-key="fever"] [data-slot="plugin-info-group"]',
      ) as HTMLElement;
    expect(feverGroup().getAttribute("data-collapsed")).toBe("false");

    // 关闭 Fever 开关：只提交 feverEnabled，随后折叠隐藏字段
    press(screen.getByRole("switch", { name: "启用 Fever API" }));
    await waitFor(() =>
      expect(mocks.invokePluginAction).toHaveBeenCalledWith(
        "reader-api",
        "saveSettings",
        expect.objectContaining({ params: { feverEnabled: false } }),
      ),
    );
    await waitFor(() => expect(feverGroup().getAttribute("data-collapsed")).toBe("true"));
    expect(feverGroup().querySelector('[data-slot="plugin-info-fields"]')).toBeNull();

    // 重新开启并重新生成密码：字段默认值更新为重置后的密码
    press(screen.getByRole("switch", { name: "启用 Fever API" }));
    await waitFor(() => expect(feverGroup().getAttribute("data-collapsed")).toBe("false"));
    press(within(feverGroup()).getByRole("button", { name: "重新生成密码" }));
    expect(feverGroup().querySelector('[data-slot="plugin-panel-confirm"]')?.textContent).toContain("旧密码立即失效");
    press(within(feverGroup()).getByRole("button", { name: "确认重置" }));
    await waitFor(() => {
      const password = container.querySelector(
        '[data-slot="plugin-tab-panel"][data-tab-key="fever"] [data-slot="plugin-info-fields"] input[aria-label="密码"]',
      ) as HTMLInputElement | null;
      expect(password?.value).toBe("rotated-pass");
    });
  });
});

describe("PluginDeclarativePanel · 资产路径图标", () => {
  it("行动作的包内资产图标渲染为 img，pluginId 取自面板声明", async () => {
    const assetRow: Row = {
      ...row("abc", "技术", "https://krss.example/share/abc"),
      actions: [
        {
          id: "revoke",
          action: "revokeLink",
          label: "撤销",
          style: "danger",
          surface: "settings.section",
          params: { id: "abc" },
          icon: "icons/action.svg",
        },
      ],
    };
    mocks.invokePluginAction.mockResolvedValue({
      kind: "panel",
      payload: panelSpec([assetRow]),
    });

    render(<PluginDeclarativePanel plugin="demo" loadAction="settingsPanel" surface="settings.section" />);

    await waitFor(() =>
      expect(document.querySelector("img")?.getAttribute("src")).toBe(
        "/api/plugin-icons/demo/assets/icons/action.svg",
      ),
    );
  });
});
