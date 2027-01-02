import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import type { ReactNode } from "react";
import { ApiError } from "@/api";
import "@/themes/theme-write-effect";
import { listImportedThemes, upsertImportedTheme } from "@/themes/imported-themes";
import { AreaEntryList, AreaHostDialog, AreaQueryPanel } from "./AreaHost";
import { openAreaView, useAreaHostStore } from "./areaHostStore";
import { normalizeArea, type AreaContribution } from "./areas";
import { registerPluginHostNavigate } from "./plugin-navigate-host";
import { useSettingsModalStore } from "@/stores/settings-modal-store";
import { emptyGrants } from "./grants";
import { resetPluginAreas } from "./useAreas";
import type { PluginSelection } from "./types";

const mocks = vi.hoisted(() => ({
  invokePluginAction: vi.fn(),
  fetchPluginAreas: vi.fn(),
  exportPluginFiles: vi.fn(),
  fetchPluginGrants: vi.fn(),
  showToast: vi.fn(),
  copyToClipboard: vi.fn(),
  setLightTheme: vi.fn(),
  setDarkTheme: vi.fn(),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    // 宿主的键直接回显，带插值的把插值拼上去（断言里能一眼看出用了哪条）
    t: (key: string, options?: Record<string, unknown>) =>
      options && "kind" in options ? `${key}:${String(options.kind)}` : key,
    i18n: { language: "zh" },
  }),
}));

vi.mock("@/stores/toast-store", () => ({
  showToast: mocks.showToast,
  copyToClipboard: mocks.copyToClipboard,
}));

vi.mock("./api", async (importOriginal) => ({
  ...(await importOriginal<typeof import("./api")>()),
  invokePluginAction: mocks.invokePluginAction,
  fetchPluginAreas: mocks.fetchPluginAreas,
  exportPluginFiles: mocks.exportPluginFiles,
  fetchPluginGrants: mocks.fetchPluginGrants,
}));

vi.mock("@/hooks/useTheme", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/hooks/useTheme")>()),
  setLightTheme: mocks.setLightTheme,
  setDarkTheme: mocks.setDarkTheme,
}));

const DICTIONARIES = {
  "feed-health": {
    zh: {
      title: "订阅源健康检查",
      description: "逐个检查订阅源",
      "search.placeholder": "搜索订阅源",
      "row.probe": "探测",
      "row.details": "详情",
      "state.loading.title": "正在检查…",
      "state.empty.title": "没有订阅源",
      "state.empty.description": "先添加一个订阅源",
      "state.error.title": "检查失败",
    },
    en: {
      title: "Feed health check",
      description: "Check every feed",
      "search.placeholder": "Search feeds",
      "row.probe": "Probe",
      "row.details": "Details",
      "state.loading.title": "Checking…",
      "state.empty.title": "No feeds",
      "state.empty.description": "Add a feed first",
      "state.error.title": "Check failed",
    },
  },
  "vscode-theme-store": {
    zh: {
      "theme.import.success": "已导入 {{n}} 个主题",
      "theme.import.skipped_include": "{{n}} 个主题依赖 include，已跳过",
      "theme.import.failed": "{{n}} 个主题解析失败",
      "theme.import.empty": "没有可导入的主题",
    },
    en: {
      "theme.import.success": "Imported {{n}} themes",
      "theme.import.skipped_include": "{{n}} themes rely on include and were skipped",
      "theme.import.failed": "{{n}} themes failed to parse",
      "theme.import.empty": "Nothing to import",
    },
  },
};

/** 任务书里的示例插件夹具（键名以 area.go 为准）。 */
const AREA_FIXTURE = {
  id: "feed-health:health",
  plugin: "feed-health",
  area: "settings.general",
  title: { $t: "title" },
  description: { $t: "description" },
  icon: "activity",
  order: 10,
  visible: true,
  source: "plugin:feed-health",
  selection: "none",
  query: {
    action: "check",
    auto: true,
    debounceMs: 400,
    placeholder: { $t: "search.placeholder" },
    item: { component: "list-item" },
    actions: [
      { id: "probe", label: { $t: "row.probe" }, icon: "refresh", style: "default" },
      {
        id: "details",
        label: { $t: "row.details" },
        icon: "info",
        style: "primary",
        confirm: "确定查看详情？",
      },
    ],
    states: {
      loading: { title: { $t: "state.loading.title" }, rows: 3 },
      empty: {
        title: { $t: "state.empty.title" },
        description: { $t: "state.empty.description" },
        icon: "inbox",
      },
      error: { title: { $t: "state.error.title" } },
    },
  },
  requirePermissions: ["feeds:read"],
};

const ROW_A = { key: "a", props: { title: "订阅源 A", subtitle: "https://a.example/feed" } };
const ROW_B = { key: "b", props: { title: "订阅源 B" } };
const NO_SELECTION: PluginSelection = {};

function area(overrides: Record<string, unknown> = {}): AreaContribution {
  const normalized = normalizeArea({ ...AREA_FIXTURE, ...overrides });
  if (!normalized) throw new Error("夹具被 normalizeArea 拒了");
  return normalized;
}

/** 只有动作、没有数据源的贡献（用来测未知 kind / 403 / modal 结果）。 */
function actionArea(overrides: Record<string, unknown> = {}): AreaContribution {
  const { query: _query, ...rest } = AREA_FIXTURE;
  const normalized = normalizeArea({ ...rest, action: "check", ...overrides });
  if (!normalized) throw new Error("夹具被 normalizeArea 拒了");
  return normalized;
}

function Wrapper({ children }: { children: ReactNode }) {
  const queryClient = new QueryClient({
    defaultOptions: { queries: { retry: false }, mutations: { retry: false } },
  });
  return (
    <QueryClientProvider client={queryClient}>
      {children}
      <AreaHostDialog />
    </QueryClientProvider>
  );
}

function renderHost(children: ReactNode) {
  return render(<Wrapper>{children}</Wrapper>);
}

const slot = (name: string) => document.querySelector(`[data-slot="${name}"]`);

/** react-aria 的 `onPress` 认「按下 → 松开 → click」这一串，单发 click 不算。 */
function press(element: Element) {
  fireEvent.mouseDown(element);
  fireEvent.mouseUp(element);
  fireEvent.click(element);
}

beforeEach(() => {
  vi.clearAllMocks();
  useAreaHostStore.getState().clear();
  useSettingsModalStore.setState({ open: false, initialTab: null, focusPluginId: null });
  window.localStorage.clear();
  // 贡献表是模块级小仓：每个用例从「还没拉过」开始，别让上一个用例的字典漏过来
  resetPluginAreas();
  mocks.fetchPluginAreas.mockResolvedValue({
    areas: [],
    dictionaries: DICTIONARIES,
    capabilities: [],
  });
  // 默认不授任何宿主能力；要授的用例自己覆盖
  mocks.fetchPluginGrants.mockResolvedValue(emptyGrants("vscode-theme-store"));
  mocks.copyToClipboard.mockResolvedValue(true);
});

afterEach(() => {
  cleanup();
  useAreaHostStore.getState().clear();
});

describe("area 挂点：没有贡献就零残留", () => {
  it("这个 area 一条贡献都没有 ⇒ 什么都不渲染", () => {
    const { container } = renderHost(
      <AreaEntryList area="sidebar" contributions={[]} variant="block" wrapperClassName="space-y-2" />,
    );
    expect(container.querySelector('[data-slot="plugin-area-list"]')).toBeNull();
    expect(container.querySelector('[data-slot="plugin-area-block"]')).toBeNull();
    expect(container.querySelector('[data-slot="plugin-area-button"]')).toBeNull();
  });

  it("别的 area 的贡献、入口不合法的贡献、visible=false 的贡献都不画", () => {
    // normalizeArea 会直接把 visible=false 的贡献拒掉；这里手搓一条，测宿主渲染层自己也不画
    const invisible: AreaContribution = { ...actionArea(), visible: false };
    const { container } = renderHost(
      <AreaEntryList
        area="sidebar"
        contributions={[
          area(), // area 是 settings.general，不是 sidebar
          invisible,
          normalizeArea({
            id: "feed-health:bare",
            plugin: "feed-health",
            area: "sidebar",
            title: { $t: "title" },
          }) as AreaContribution, // 既没 action 也没 modal / query
        ]}
        variant="block"
        wrapperClassName="space-y-2"
      />,
    );
    expect(container.querySelector('[data-slot="plugin-area-list"]')).toBeNull();
    expect(screen.queryByText("订阅源健康检查")).toBeNull();
  });
});

describe("插件 i18n", () => {
  it("贡献里的 {$t:key} 按当前语言解析成插件字典里的文案", async () => {
    renderHost(
      <AreaEntryList area="settings.general" contributions={[area()]} variant="block" />,
    );
    expect(await screen.findByText("订阅源健康检查")).toBeTruthy();
    expect(screen.getByText("逐个检查订阅源")).toBeTruthy();
  });

  it("字典里缺这个键 ⇒ 回落成键本身，不显示空串", async () => {
    renderHost(
      <AreaEntryList
        area="settings.general"
        contributions={[area({ title: { $t: "missing.key" } })]}
        variant="block"
      />,
    );
    expect(await screen.findByText("missing.key")).toBeTruthy();
  });
});

describe("异步数据源：三态由宿主画", () => {
  it("loading：骨架行数按 states.loading.rows", async () => {
    let release: (value: unknown) => void = () => {};
    mocks.invokePluginAction.mockReturnValue(
      new Promise((resolve) => {
        release = resolve;
      }),
    );

    renderHost(<AreaQueryPanel contribution={area()} selection={NO_SELECTION} />);

    await waitFor(() => expect(slot("plugin-area-loading")).not.toBeNull());
    // 字典是异步拉来的：先回落宿主文案，字典到了才换成插件的
    await waitFor(() => expect(screen.getByText("正在检查…")).toBeTruthy());
    expect(slot("plugin-area-loading")?.querySelector("div")?.childElementCount).toBe(3);

    release({ kind: "data", payload: { items: [ROW_A], total: 1 } });
    await waitFor(() => expect(slot("plugin-area-loading")).toBeNull());
  });

  it("empty：插件回空列表 ⇒ 画 states.empty 的文案", async () => {
    mocks.invokePluginAction.mockResolvedValue({ kind: "data", payload: { items: [], total: 0 } });

    renderHost(<AreaQueryPanel contribution={area()} selection={NO_SELECTION} />);

    await waitFor(() => expect(slot("plugin-area-empty")).not.toBeNull());
    expect(screen.getByText("没有订阅源")).toBeTruthy();
    expect(screen.getByText("先添加一个订阅源")).toBeTruthy();
  });

  it("error：403（未授权）⇒ 宿主错误态，带后端给的原文，不崩", async () => {
    mocks.invokePluginAction.mockRejectedValue(
      new ApiError("插件未获授权：缺少 feeds:read", 403),
    );

    renderHost(<AreaQueryPanel contribution={area()} selection={NO_SELECTION} />);

    await waitFor(() => expect(slot("plugin-area-error")).not.toBeNull());
    expect(screen.getByText("检查失败")).toBeTruthy();
    const error = slot("plugin-area-error");
    expect(error?.textContent).toContain("plugin_area.error.forbidden");
    expect(error?.textContent).toContain("插件未获授权：缺少 feeds:read");
  });

  it("error：插件没响应（502）⇒ 宿主错误态", async () => {
    mocks.invokePluginAction.mockRejectedValue(new ApiError("插件没有响应", 502));

    renderHost(<AreaQueryPanel contribution={area()} selection={NO_SELECTION} />);

    await waitFor(() => expect(slot("plugin-area-error")).not.toBeNull());
    expect(slot("plugin-area-error")?.textContent).toContain("plugin_area.error.unreachable");
  });

  it("states.* 缺省 ⇒ 用宿主内置文案", async () => {
    mocks.invokePluginAction.mockResolvedValue({ kind: "data", payload: { items: [], total: 0 } });
    const bare = area({ query: { ...AREA_FIXTURE.query, states: undefined } });

    renderHost(<AreaQueryPanel contribution={bare} selection={NO_SELECTION} />);

    await waitFor(() => expect(slot("plugin-area-empty")).not.toBeNull());
    expect(screen.getByText("plugin_area.state.empty.title")).toBeTruthy();
  });
});

describe("行内动作", () => {
  it("把该行 {key, props} 作为 payload、连同 area 与输入框内容传给插件", async () => {
    mocks.invokePluginAction.mockResolvedValue({ kind: "data", payload: { items: [ROW_A], total: 1 } });

    renderHost(<AreaQueryPanel contribution={area()} selection={NO_SELECTION} />);
    await screen.findByText("订阅源 A");

    press(screen.getByRole("button", { name: "探测" }));

    await waitFor(() =>
      expect(mocks.invokePluginAction).toHaveBeenCalledWith(
        "feed-health",
        "probe",
        expect.objectContaining({
          surface: "settings.general",
          query: "",
          payload: { key: "a", props: ROW_A.props },
        }),
      ),
    );
  });

  it("行内动作回执 navigate：宿主处理器恰好被调一次（data 分支不重复派发）", async () => {
    const hostNavigate = vi.fn();
    registerPluginHostNavigate(hostNavigate);
    try {
      mocks.invokePluginAction.mockResolvedValue({
        kind: "data",
        payload: { items: [ROW_A], total: 1 },
        navigate: { entryId: "1024" },
      });

      renderHost(<AreaQueryPanel contribution={area()} selection={NO_SELECTION} />);
      await screen.findByText("订阅源 A");
      press(screen.getByRole("button", { name: "探测" }));

      await waitFor(() => expect(hostNavigate).toHaveBeenCalledTimes(1));
      expect(hostNavigate).toHaveBeenCalledWith({ entryId: "1024" }, "feed-health");
    } finally {
      registerPluginHostNavigate(null);
    }
  });

  it("带 confirm 的动作：先弹宿主确认框，确认后才调", async () => {
    mocks.invokePluginAction.mockResolvedValue({ kind: "data", payload: { items: [ROW_A], total: 1 } });

    renderHost(<AreaQueryPanel contribution={area()} selection={NO_SELECTION} />);
    await screen.findByText("订阅源 A");
    mocks.invokePluginAction.mockClear();

    press(screen.getByRole("button", { name: "详情" }));
    expect(await screen.findByTestId("plugin-area-confirm")).toBeTruthy();
    expect(screen.getByText("确定查看详情？")).toBeTruthy();
    expect(mocks.invokePluginAction).not.toHaveBeenCalled();

    press(screen.getByRole("button", { name: "plugin_area.confirm.ok" }));
    await waitFor(() =>
      expect(mocks.invokePluginAction).toHaveBeenCalledWith(
        "feed-health",
        "details",
        expect.objectContaining({ payload: { key: "a", props: ROW_A.props } }),
      ),
    );
  });

  it("动作回 kind=data ⇒ 刷新当前列表", async () => {
    mocks.invokePluginAction
      .mockResolvedValueOnce({ kind: "data", payload: { items: [ROW_A], total: 1 } })
      .mockResolvedValueOnce({ kind: "data", payload: { items: [ROW_A, ROW_B], total: 2 } })
      .mockResolvedValue({ kind: "data", payload: { items: [ROW_A, ROW_B], total: 2 } });

    renderHost(<AreaQueryPanel contribution={area()} selection={NO_SELECTION} />);
    await screen.findByText("订阅源 A");

    press(screen.getByRole("button", { name: "探测" }));

    expect(await screen.findByText("订阅源 B")).toBeTruthy();
    expect(mocks.invokePluginAction).toHaveBeenCalledTimes(3);
  });

  it("行内动作失败（422 插件自己报错）⇒ 行内错误态，不影响列表", async () => {
    mocks.invokePluginAction
      .mockResolvedValueOnce({ kind: "data", payload: { items: [ROW_A], total: 1 } })
      .mockRejectedValue(new ApiError("探测超时：目标站点没有响应", 422));

    renderHost(<AreaQueryPanel contribution={area()} selection={NO_SELECTION} />);
    await screen.findByText("订阅源 A");

    press(screen.getByRole("button", { name: "探测" }));

    await waitFor(() => expect(slot("plugin-area-row-error")).not.toBeNull());
    expect(slot("plugin-area-row-error")?.textContent).toContain("plugin_area.error.plugin_reported");
    expect(slot("plugin-area-row-error")?.textContent).toContain("探测超时：目标站点没有响应");
    expect(screen.getByText("订阅源 A")).toBeTruthy();
  });
});

describe("动作结果分派", () => {
  it("未知 kind：不摊 JSON，渲染宿主自己的提示态", async () => {
    mocks.invokePluginAction.mockResolvedValue({
      kind: "hologram",
      payload: { secret: "不该被画出来" },
    });

    renderHost(
      <AreaEntryList area="settings.general" contributions={[actionArea()]} variant="block" />,
    );
    press(await screen.findByRole("button", { name: "plugin_area.run" }));

    expect(await screen.findByTestId("plugin-area-notice")).toBeTruthy();
    expect(screen.getByText("plugin_area.unknown_kind:hologram")).toBeTruthy();
    expect(document.body.textContent).not.toContain("不该被画出来");
    expect(mocks.showToast).not.toHaveBeenCalled();
  });

  it("回执带 navigate：交给注册的宿主处理器，归属插件随目标一起传", async () => {
    const hostNavigate = vi.fn();
    registerPluginHostNavigate(hostNavigate);
    try {
      mocks.invokePluginAction.mockResolvedValue({
        message: "已打开",
        navigate: { entryId: "1024", settings: true },
      });

      renderHost(
        <AreaEntryList area="settings.general" contributions={[actionArea()]} variant="block" />,
      );
      press(await screen.findByRole("button", { name: "plugin_area.run" }));

      await waitFor(() => expect(hostNavigate).toHaveBeenCalledTimes(1));
      expect(hostNavigate).toHaveBeenCalledWith(
        { entryId: "1024", settings: true },
        "feed-health",
      );
    } finally {
      registerPluginHostNavigate(null);
    }
  });

  it("回执 navigate 为坏形状：类型边界丢弃，不触发宿主跳转", async () => {
    const hostNavigate = vi.fn();
    registerPluginHostNavigate(hostNavigate);
    try {
      mocks.invokePluginAction.mockResolvedValue({
        message: "ok",
        navigate: { viewId: "   ", entryId: 42, url: "https://evil.example" },
      });

      renderHost(
        <AreaEntryList area="settings.general" contributions={[actionArea()]} variant="block" />,
      );
      press(await screen.findByRole("button", { name: "plugin_area.run" }));

      await waitFor(() => expect(mocks.invokePluginAction).toHaveBeenCalled());
      expect(hostNavigate).not.toHaveBeenCalled();
    } finally {
      registerPluginHostNavigate(null);
    }
  });

  it("kind=modal：payload 是 ModalSpec ⇒ 宿主模态框里画声明式组件树", async () => {
    mocks.invokePluginAction.mockResolvedValue({
      kind: "modal",
      payload: {
        title: "订阅源详情",
        body: [
          { type: "list-item", props: { title: "订阅源 A", subtitle: "https://a.example/feed" } },
          { type: "alert", props: { tone: "warning", title: "注意", description: "最近一次抓取超时" } },
        ],
      },
    });

    renderHost(
      <AreaEntryList area="settings.general" contributions={[actionArea()]} variant="block" />,
    );
    press(await screen.findByRole("button", { name: "plugin_area.run" }));

    expect(await screen.findByTestId("plugin-area-modal")).toBeTruthy();
    expect(screen.getByText("订阅源详情")).toBeTruthy();
    expect(screen.getByText("最近一次抓取超时")).toBeTruthy();
  });

  it("kind=modal 但 payload 形状不对 ⇒ 宿主只说形状不对，不替插件猜", async () => {
    mocks.invokePluginAction.mockResolvedValue({ kind: "modal", payload: { html: "<b>x</b>" } });

    renderHost(
      <AreaEntryList area="settings.general" contributions={[actionArea()]} variant="block" />,
    );
    press(await screen.findByRole("button", { name: "plugin_area.run" }));

    expect(await screen.findByTestId("plugin-area-notice")).toBeTruthy();
    expect(screen.getByText("plugin_area.invalid_payload:modal")).toBeTruthy();
    expect(document.body.querySelector("b")).toBeNull();
  });

  it("toast：插件给一句话 ⇒ 弹宿主提示", async () => {
    mocks.invokePluginAction.mockResolvedValue({ kind: "toast", message: "已刷新 2 个订阅源" });

    renderHost(
      <AreaEntryList area="settings.general" contributions={[actionArea()]} variant="block" />,
    );
    press(await screen.findByRole("button", { name: "plugin_area.run" }));

    await waitFor(() => expect(mocks.showToast).toHaveBeenCalledWith("已刷新 2 个订阅源"));
    expect(screen.queryByTestId("plugin-area-notice")).toBeNull();
  });

  it("动作被 403（贡献声明的能力没授权）⇒ 宿主错误态", async () => {
    mocks.invokePluginAction.mockRejectedValue(new ApiError("插件未获授权：缺少 feeds:read", 403));

    renderHost(
      <AreaEntryList area="settings.general" contributions={[actionArea()]} variant="block" />,
    );
    press(await screen.findByRole("button", { name: "plugin_area.run" }));

    const notice = await screen.findByTestId("plugin-area-notice");
    expect(notice.textContent).toContain("plugin_area.error.forbidden");
    expect(notice.textContent).toContain("插件未获授权：缺少 feeds:read");
  });

  it("贡献自带 modal：点开就是宿主模态框", async () => {
    const withModal = actionArea({
      action: undefined,
      modal: {
        title: { $t: "title" },
        body: [{ type: "list-item", props: { title: "订阅源 A" } }],
      },
    });

    renderHost(<AreaEntryList area="settings.general" contributions={[withModal]} variant="block" />);
    press(await screen.findByRole("button", { name: "plugin_area.open" }));

    expect(await screen.findByTestId("plugin-area-modal")).toBeTruthy();
    expect(screen.getAllByText("订阅源健康检查").length).toBeGreaterThan(0);
    expect(screen.getByText("订阅源 A")).toBeTruthy();
    expect(mocks.invokePluginAction).not.toHaveBeenCalled();
  });
});

describe("Esc 关掉上面那层：数据源面板不重新探测（方案 §5）", () => {
  it("打开即查一次；上面压一层插件模态框、按 Esc 只关那一层 ⇒ 回到列表但不多打一次探测请求", async () => {
    mocks.invokePluginAction.mockResolvedValue({
      kind: "data",
      payload: { items: [ROW_A], total: 1 },
    });

    renderHost(
      <AreaEntryList area="settings.general" contributions={[area()]} variant="block" />,
    );

    press(await screen.findByRole("button", { name: "plugin_area.open" }));
    await screen.findByText("订阅源 A");
    expect(mocks.invokePluginAction).toHaveBeenCalledTimes(1);

    // 上面再压一层插件模态框（行内「详情」那种形态）
    act(() => {
      openAreaView({
        kind: "modal",
        plugin: "feed-health",
        spec: { title: { $t: "row.details" }, body: [] },
      });
    });
    await waitFor(() => expect(document.querySelector('[data-testid="plugin-area-modal"]')).not.toBeNull());
    // 压着的时候下面那层已经卸载（宿主只画栈顶）
    expect(screen.queryByText("订阅源 A")).toBeNull();

    // Esc 只关最上层（行内动作按钮也叫「详情」，所以按模态框节点判，不按文案判）
    fireEvent.keyDown(window, { key: "Escape" });
    await screen.findByText("订阅源 A");
    expect(document.querySelector('[data-testid="plugin-area-modal"]')).toBeNull();

    expect(mocks.invokePluginAction).toHaveBeenCalledTimes(1);
  });
});

/* ------------------------------------------------------------------ K1 通用 knob */

const K1_PLUGIN = "vscode-theme-store";

/** K1 插件实际发出的那条贡献（后端契约 §3，1:1 判据）。 */
const K1_FIXTURE = {
  id: "vscode-theme-store:appearance",
  plugin: K1_PLUGIN,
  area: "settings.appearance",
  title: "从 VS Code 商店导入主题",
  description: "搜索 VS Code Marketplace 的配色主题，只导入配色",
  icon: "store",
  order: 900,
  visible: true,
  source: "plugin:vscode-theme-store",
  selection: "none",
  variant: "entry",
  requirePermissions: ["network", "theme.write"],
  modal: {
    title: "导入 VS Code 主题",
    description: "搜索 VS Code Marketplace 的配色主题，只导入配色",
    icon: "store",
    size: "lg",
    container: "radix",
  },
  query: {
    action: "search",
    auto: false,
    placeholder: "搜索主题名称，如 One Dark Pro",
    item: {
      component: "list-item",
      props: {
        variant: "card",
        avatarText: true,
        descriptionProp: "description",
        badgeProp: "badge",
      },
    },
    actions: [
      {
        id: "import",
        label: "导入",
        icon: "download",
        style: "secondary",
        states: {
          pending: { label: "导入中…", icon: "loader2" },
          done: { label: "已导入", icon: "check" },
        },
      },
    ],
    rowState: { effect: "theme.write", keyProp: "extensionId" },
    search: { button: "搜索", submitOnEnter: true },
    footer: { note: "导入的配色会同步到你的所有设备", close: "关闭" },
    keepResultsOnError: true,
    states: {
      idle: { title: "搜索主题名称，如 One Dark Pro", icon: "search", variant: "dashed" },
      loading: { rows: 3, shape: "row-card" },
      // variant:"inline" 才有金标准那个无边框空态（否则回落 K0 的 EmptyState）
      empty: { title: "未找到匹配的主题", icon: "store", variant: "inline" },
      error: { title: "搜索失败：{{message}}", icon: "triangle-alert" },
    },
  },
};

function k1Area(overrides: Record<string, unknown> = {}): AreaContribution {
  const normalized = normalizeArea({ ...K1_FIXTURE, ...overrides });
  if (!normalized) throw new Error("K1 夹具被 normalizeArea 拒了");
  return normalized;
}

const K1_ROW_A = {
  key: "sdras.night-owl",
  props: {
    title: "Night Owl",
    subtitle: "sarah.drasner",
    description: "A theme for the night owls",
    badge: "3.6M 次安装",
    extensionId: "sdras.night-owl",
  },
};
const K1_ROW_B = {
  key: "github.github-theme",
  props: {
    title: "GitHub Theme",
    subtitle: "GitHub",
    description: "GitHub's official themes",
    badge: "1.2M 次安装",
    extensionId: "github.github-theme",
  },
};

const NIGHT_OWL_DARK = JSON.stringify({
  name: "Night Owl",
  type: "dark",
  colors: { "editor.background": "#011627", "editor.foreground": "#d6deeb" },
});
const NIGHT_OWL_LIGHT = JSON.stringify({
  name: "Night Owl Light",
  type: "light",
  colors: { "editor.background": "#fbfbfb", "editor.foreground": "#403f53" },
});

/** 一份只授 / 不授 `theme.write` 的授权。 */
function k1Grants(granted: boolean) {
  const grants = emptyGrants(K1_PLUGIN);
  grants.capabilities = ["theme.write"];
  grants.capabilityEntries = [{ value: "theme.write", granted, source: granted ? "user" : null }];
  return grants;
}

/** 导入动作的回答：一条 `theme.write` 宿主效果（两个主题）。 */
function hostEffectsPayload(extensionId: string) {
  return {
    kind: "hostEffects",
    payload: {
      effects: [
        {
          effect: "theme.write",
          input: {
            extensionId,
            themes: [
              { name: "Night Owl", mode: "vs-dark", colors: NIGHT_OWL_DARK, hasInclude: false },
              { name: "Night Owl Light", mode: "vs", colors: NIGHT_OWL_LIGHT, hasInclude: false },
            ],
          },
        },
      ],
    },
  };
}

const k1Rows = () =>
  Array.from(document.querySelectorAll('[data-slot="plugin-list-item"]')) as HTMLElement[];
const rowButton = (index: number) => k1Rows()[index]!.querySelector("button") as HTMLElement;

describe("K1 数据源 knob：显式搜索行 / 三态 / 失败保留结果", () => {
  it("搜索按钮常显；auto:false 打字不自动查；Enter 提交；搜索中按钮 disabled + Spinner", async () => {
    let release: (value: unknown) => void = () => {};
    mocks.invokePluginAction.mockReturnValue(
      new Promise((resolve) => {
        release = resolve;
      }),
    );

    renderHost(<AreaQueryPanel contribution={k1Area()} selection={NO_SELECTION} />);

    // 打开不自动查：停在 idle
    await waitFor(() => expect(slot("plugin-area-idle")).not.toBeNull());
    expect(mocks.invokePluginAction).not.toHaveBeenCalled();

    const input = screen.getByLabelText("搜索主题名称，如 One Dark Pro");
    expect(input.getAttribute("inputmode")).toBe("search");
    expect(input.getAttribute("enterkeyhint")).toBe("search");
    expect(input.className).toContain("flex-1");

    const button = screen.getByRole("button", { name: "搜索" });
    expect(button.className).toContain("button--primary");
    expect(button.className).toContain("shrink-0");
    expect(button.querySelector("svg.lucide-search")).not.toBeNull();

    // 打字不自动查（auto:false）
    fireEvent.change(input, { target: { value: "night owl" } });
    expect(mocks.invokePluginAction).not.toHaveBeenCalled();

    // Enter 提交
    fireEvent.keyDown(input, { key: "Enter" });
    await waitFor(() => expect(mocks.invokePluginAction).toHaveBeenCalledTimes(1));
    const [plugin, action, options] = mocks.invokePluginAction.mock.calls[0] as [
      string,
      string,
      { query: string },
    ];
    expect(plugin).toBe(K1_PLUGIN);
    expect(action).toBe("search");
    expect(options.query).toBe("night owl");

    // 搜索中：按钮 disabled + Spinner
    await waitFor(() => expect(slot("plugin-area-loading")).not.toBeNull());
    expect(button.hasAttribute("disabled")).toBe(true);
    expect(button.querySelector('[data-slot="spinner"]')).not.toBeNull();
    expect(button.querySelector("svg.lucide-search")).toBeNull();

    // 出结果：按钮恢复
    await act(async () => {
      release({ kind: "data", payload: { items: [K1_ROW_A], total: 1 } });
    });
    await screen.findByText("Night Owl");
    expect(button.hasAttribute("disabled")).toBe(false);
    expect(button.querySelector("svg.lucide-search")).not.toBeNull();
  });

  it("点搜索按钮也提交（空输入也发一次，query 为空串），空结果 ⇒ empty 态", async () => {
    mocks.invokePluginAction.mockResolvedValue({ kind: "data", payload: { items: [], total: 0 } });

    renderHost(<AreaQueryPanel contribution={k1Area()} selection={NO_SELECTION} />);
    press(screen.getByRole("button", { name: "搜索" }));

    await waitFor(() => expect(mocks.invokePluginAction).toHaveBeenCalledTimes(1));
    const [, , options] = mocks.invokePluginAction.mock.calls[0] as [string, string, { query: string }];
    expect(options.query).toBe("");
    await waitFor(() => expect(slot("plugin-area-empty")).not.toBeNull());
  });

  it("三态：idle 虚线框 + 图标；loading 画 3 张 row-card 骨架（12 个 skeleton、无按钮）；empty 带图标", async () => {
    let release: (value: unknown) => void = () => {};
    mocks.invokePluginAction.mockReturnValue(
      new Promise((resolve) => {
        release = resolve;
      }),
    );

    renderHost(<AreaQueryPanel contribution={k1Area()} selection={NO_SELECTION} />);

    await waitFor(() => expect(slot("plugin-area-idle")).not.toBeNull());
    const idle = slot("plugin-area-idle") as HTMLElement;
    expect(idle.className).toBe(
      "flex flex-col items-center justify-center gap-2 rounded-xl border border-dashed border-border/70 py-10 text-center",
    );
    const idleIcon = idle.querySelector("svg");
    expect(idleIcon?.getAttribute("class")).toContain("lucide-search");
    expect(idleIcon?.getAttribute("class")).toContain("size-6");
    expect(idleIcon?.getAttribute("class")).toContain("text-muted-foreground/60");
    expect(idle.textContent).toContain("搜索主题名称，如 One Dark Pro");

    press(screen.getByRole("button", { name: "搜索" }));
    await waitFor(() => expect(slot("plugin-area-loading")).not.toBeNull());
    const loading = slot("plugin-area-loading") as HTMLElement;
    expect(loading.getAttribute("role")).toBe("status");
    const cards = loading.querySelectorAll(".rounded-xl");
    expect(cards.length).toBe(3);
    expect((cards[0] as HTMLElement).className).toBe(
      "flex items-center gap-3 rounded-xl border border-border/60 p-3",
    );
    expect(loading.querySelectorAll(".skeleton").length).toBe(12);
    expect(loading.querySelectorAll("button").length).toBe(0);

    await act(async () => {
      release({ kind: "data", payload: { items: [], total: 0 } });
    });
    await waitFor(() => expect(slot("plugin-area-empty")).not.toBeNull());
    const empty = slot("plugin-area-empty") as HTMLElement;
    expect(empty.className).toBe("flex flex-col items-center gap-2 py-10 text-center");
    const emptyIcon = empty.querySelector("svg");
    expect(emptyIcon?.getAttribute("class")).toContain("lucide-store");
    expect(emptyIcon?.getAttribute("class")).toContain("size-6");
    expect(emptyIcon?.getAttribute("class")).toContain("text-muted-foreground/60");
    // 只有标题一行（金标准没有描述行）
    const emptyLines = empty.querySelectorAll("p");
    expect(emptyLines.length).toBe(1);
    expect((emptyLines[0] as HTMLElement).className).toBe("text-xs text-muted-foreground");
    expect(empty.textContent).toContain("未找到匹配的主题");
  });

  it("keepResultsOnError：搜索失败 ⇒ 旧结果还在，上方一条 role=alert 红条（403 说没授权）", async () => {
    mocks.invokePluginAction
      .mockResolvedValueOnce({ kind: "data", payload: { items: [K1_ROW_A], total: 1 } })
      .mockRejectedValueOnce(new ApiError("Failed to fetch", 502));

    renderHost(<AreaQueryPanel contribution={k1Area()} selection={NO_SELECTION} />);
    press(screen.getByRole("button", { name: "搜索" }));
    await screen.findByText("Night Owl");

    const input = screen.getByLabelText("搜索主题名称，如 One Dark Pro");
    fireEvent.change(input, { target: { value: "owl" } });
    fireEvent.keyDown(input, { key: "Enter" });

    const alert = await waitFor(() => {
      const node = slot("plugin-area-error");
      expect(node).not.toBeNull();
      return node as HTMLElement;
    });
    expect(alert.getAttribute("role")).toBe("alert");
    expect(alert.className).toBe(
      "rounded-xl border border-danger/40 bg-danger/10 px-3 py-2 text-xs leading-relaxed text-danger",
    );
    expect(alert.textContent).toBe("搜索失败：Failed to fetch");
    // 旧结果还在，而且红条在结果上面
    expect(screen.getByText("Night Owl")).toBeTruthy();
    const row = k1Rows()[0]!;
    expect(alert.compareDocumentPosition(row) & Node.DOCUMENT_POSITION_FOLLOWING).toBeTruthy();

    // 403：红条改成「没授权」
    mocks.invokePluginAction.mockRejectedValueOnce(new ApiError("缺少 network 授权", 403));
    fireEvent.keyDown(input, { key: "Enter" });
    await waitFor(() =>
      expect(slot("plugin-area-error")?.textContent).toBe("plugin_area.error.forbidden"),
    );
    expect(screen.getByText("Night Owl")).toBeTruthy();
  });

  it("{{message}} 两条失败分支口径一致：整页失败态（keepResultsOnError:false）的标题也插值", async () => {
    // 同一份 `states.error.title`（含 {{message}}），两条分支都得把原因插进去
    const wholePage = k1Area({ query: { ...K1_FIXTURE.query, keepResultsOnError: false } });
    mocks.invokePluginAction.mockRejectedValue(new ApiError("Failed to fetch", 502));

    renderHost(<AreaQueryPanel contribution={wholePage} selection={NO_SELECTION} />);
    press(screen.getByRole("button", { name: "搜索" }));

    const block = await waitFor(() => {
      const node = slot("plugin-area-error");
      expect(node).not.toBeNull();
      return node as HTMLElement;
    });
    expect(block.textContent).toContain("搜索失败：Failed to fetch");
    expect(block.textContent).not.toContain("{{message}}");
  });
});

describe("K1 入口与外壳：虚线整行入口 + radix 容器（无 X）+ 页脚", () => {
  it("入口（variant:entry）虚线整行；模态框走 radix 容器（无 X），页脚 = 备注 + 关闭，点关闭关掉整层", async () => {
    renderHost(
      <AreaEntryList area="settings.appearance" contributions={[k1Area()]} variant="block" />,
    );

    const entry = await screen.findByRole("button", { name: /从 VS Code 商店导入主题/ });
    expect(entry.getAttribute("data-slot")).toBe("plugin-area-entry");
    expect(entry.className).toContain(
      "h-auto w-full justify-start gap-3 rounded-xl border-dashed border-border/70 px-3 py-2.5 text-left",
    );
    expect(entry.querySelector("svg.lucide-store")).not.toBeNull();
    expect(entry.querySelector("svg.lucide-arrow-right")).not.toBeNull();
    expect(entry.textContent).toContain("搜索 VS Code Marketplace 的配色主题");

    press(entry);
    const modal = await screen.findByTestId("plugin-area-query-modal");
    // radix 容器：没有 X
    expect(modal.querySelector('[data-slot="dialog-close"]')).toBeNull();
    expect(modal.querySelector("svg.lucide-x")).toBeNull();
    // 整个对话框里只有两个按钮：搜索 + 页脚关闭
    expect(modal.querySelectorAll("button").length).toBe(2);
    // 外壳标题 / 描述来自 modal
    const heading = modal.querySelector("h2") as HTMLElement;
    expect(heading.textContent).toBe("导入 VS Code 主题");
    expect(heading.className).toContain("tracking-tight text-base font-semibold");
    expect(modal.textContent).toContain("搜索 VS Code Marketplace 的配色主题");
    // 页脚
    expect(screen.getByText("导入的配色会同步到你的所有设备")).toBeTruthy();

    press(screen.getByRole("button", { name: "关闭" }));
    await waitFor(() =>
      expect(document.querySelector('[data-testid="plugin-area-query-modal"]')).toBeNull(),
    );
  });
});

describe("K1 行内动作两态 + 宿主效果 theme.write", () => {
  it("导入中：这一行按钮变「导入中…」+ Spinner + disabled，其它行按钮也 disabled", async () => {
    let release: (value: unknown) => void = () => {};
    mocks.invokePluginAction
      .mockResolvedValueOnce({ kind: "data", payload: { items: [K1_ROW_A, K1_ROW_B], total: 2 } })
      .mockReturnValueOnce(
        new Promise((resolve) => {
          release = resolve;
        }),
      );

    renderHost(<AreaQueryPanel contribution={k1Area()} selection={NO_SELECTION} />);
    press(screen.getByRole("button", { name: "搜索" }));
    await screen.findByText("Night Owl");

    expect(rowButton(0).textContent).toBe("导入");
    press(rowButton(0));

    await waitFor(() => expect(rowButton(0).textContent).toContain("导入中…"));
    expect(rowButton(0).className).toBe("button button--sm button--secondary shrink-0");
    expect(rowButton(0).hasAttribute("disabled")).toBe(true);
    expect(rowButton(0).querySelector('[data-slot="spinner"]')).not.toBeNull();
    expect(rowButton(0).querySelector("svg.lucide-loader2")).toBeNull();
    // 其它行也 disabled（金标准：导入中所有行按钮 disabled）
    expect(rowButton(1).textContent).toBe("导入");
    expect(rowButton(1).hasAttribute("disabled")).toBe(true);

    await act(async () => {
      release({ kind: "none" });
    });
    await waitFor(() => expect(rowButton(0).textContent).toBe("导入"));
    expect(rowButton(1).hasAttribute("disabled")).toBe(false);
  });

  it("「已导入」读宿主主题库：库里有这个扩展 ⇒ Check + 已导入，且不 disabled（再点仍会重新导入）", async () => {
    upsertImportedTheme({
      id: "vsc-sdras-night-owl-night-owl",
      name: "Night Owl",
      mode: "dark",
      source: "sdras.night-owl",
      tokens: { background: "#011627" },
      importedAt: Date.now(),
    });
    mocks.invokePluginAction
      .mockResolvedValueOnce({ kind: "data", payload: { items: [K1_ROW_A, K1_ROW_B], total: 2 } })
      .mockResolvedValueOnce(hostEffectsPayload("sdras.night-owl"));
    mocks.fetchPluginGrants.mockResolvedValue(k1Grants(true));

    renderHost(<AreaQueryPanel contribution={k1Area()} selection={NO_SELECTION} />);
    press(screen.getByRole("button", { name: "搜索" }));
    await screen.findByText("Night Owl");

    const applied = rowButton(0);
    expect(applied.textContent).toBe("已导入");
    expect(applied.className).toBe("button button--sm button--secondary shrink-0");
    expect(applied.querySelector("svg.lucide-check")).not.toBeNull();
    expect(applied.hasAttribute("disabled")).toBe(false);
    expect(applied.getAttribute("aria-disabled")).not.toBe("true");
    expect(applied.getAttribute("tabindex")).toBe("0");
    // 另一行没导入过
    expect(rowButton(1).textContent).toBe("导入");

    // 再点一次：仍然会走一遍导入（主树行为：接口幂等，再出一条 toast）
    press(applied);
    await waitFor(() => expect(mocks.invokePluginAction).toHaveBeenCalledTimes(2));
    await waitFor(() => expect(mocks.showToast).toHaveBeenCalledWith("已导入 2 个主题"));
  });

  it("hostEffects：授了 theme.write ⇒ 写主题库（id 与主树一致）+ 自动选中首个 light/dark + toast 走插件字典 + 这一行翻成「已导入」", async () => {
    mocks.invokePluginAction
      .mockResolvedValueOnce({ kind: "data", payload: { items: [K1_ROW_A], total: 1 } })
      .mockResolvedValueOnce(hostEffectsPayload("sdras.night-owl"));
    mocks.fetchPluginGrants.mockResolvedValue(k1Grants(true));

    renderHost(<AreaQueryPanel contribution={k1Area()} selection={NO_SELECTION} />);
    press(screen.getByRole("button", { name: "搜索" }));
    await screen.findByText("Night Owl");
    expect(rowButton(0).textContent).toBe("导入");

    press(rowButton(0));

    await waitFor(() => expect(listImportedThemes().length).toBe(2));
    expect(listImportedThemes().map((theme) => theme.id)).toEqual([
      "vsc-sdras-night-owl-night-owl",
      "vsc-sdras-night-owl-night-owl-light",
    ]);
    expect(listImportedThemes().map((theme) => theme.source)).toEqual([
      "sdras.night-owl",
      "sdras.night-owl",
    ]);
    expect(listImportedThemes().map((theme) => theme.mode)).toEqual(["dark", "light"]);
    expect(mocks.fetchPluginGrants).toHaveBeenCalledWith(K1_PLUGIN);
    expect(mocks.setDarkTheme).toHaveBeenCalledWith("vsc-sdras-night-owl-night-owl");
    expect(mocks.setLightTheme).toHaveBeenCalledWith("vsc-sdras-night-owl-night-owl-light");
    expect(mocks.showToast).toHaveBeenCalledWith("已导入 2 个主题");
    // 行态跟着宿主库翻
    await waitFor(() => expect(rowButton(0).textContent).toBe("已导入"));
  });

  it("前端执行门：没授 theme.write ⇒ 不写库，只弹「没授权」提示", async () => {
    mocks.invokePluginAction
      .mockResolvedValueOnce({ kind: "data", payload: { items: [K1_ROW_A], total: 1 } })
      .mockResolvedValueOnce(hostEffectsPayload("sdras.night-owl"));
    mocks.fetchPluginGrants.mockResolvedValue(k1Grants(false));

    renderHost(<AreaQueryPanel contribution={k1Area()} selection={NO_SELECTION} />);
    press(screen.getByRole("button", { name: "搜索" }));
    await screen.findByText("Night Owl");
    press(rowButton(0));

    const notice = await screen.findByTestId("plugin-area-notice");
    expect(notice.textContent).toContain("plugin_area.effect.forbidden");
    expect(listImportedThemes()).toEqual([]);
    expect(mocks.setLightTheme).not.toHaveBeenCalled();
    expect(mocks.setDarkTheme).not.toHaveBeenCalled();
    expect(mocks.showToast).not.toHaveBeenCalled();
  });

  it("未注册的 effect 词 ⇒ 不执行，只提示「宿主不认识这个效果」", async () => {
    mocks.invokePluginAction
      .mockResolvedValueOnce({ kind: "data", payload: { items: [K1_ROW_A], total: 1 } })
      .mockResolvedValueOnce({
        kind: "hostEffects",
        payload: {
          effects: [{ effect: "theme.delete", input: { extensionId: "sdras.night-owl" } }],
        },
      });
    mocks.fetchPluginGrants.mockResolvedValue(k1Grants(true));

    renderHost(<AreaQueryPanel contribution={k1Area()} selection={NO_SELECTION} />);
    press(screen.getByRole("button", { name: "搜索" }));
    await screen.findByText("Night Owl");
    press(rowButton(0));

    const notice = await screen.findByTestId("plugin-area-notice");
    expect(notice.textContent).toContain("plugin_area.effect.unknown");
    expect(listImportedThemes()).toEqual([]);
  });

  it("pending 保持到宿主效果执行完：效果没跑完按钮仍「导入中…」且不可再点，效果完成后才翻「已导入」", async () => {
    let releaseGrants: (value: unknown) => void = () => {};
    mocks.invokePluginAction
      .mockResolvedValueOnce({ kind: "data", payload: { items: [K1_ROW_A], total: 1 } })
      .mockResolvedValueOnce(hostEffectsPayload("sdras.night-owl"));
    // 授权门还没回 ⇒ 宿主效果没执行完
    mocks.fetchPluginGrants.mockReturnValue(
      new Promise((resolve) => {
        releaseGrants = resolve;
      }),
    );

    renderHost(<AreaQueryPanel contribution={k1Area()} selection={NO_SELECTION} />);
    press(screen.getByRole("button", { name: "搜索" }));
    await screen.findByText("Night Owl");

    press(rowButton(0));
    await waitFor(() => expect(mocks.fetchPluginGrants).toHaveBeenCalled());

    // 效果未完成：仍 pending + disabled，写库也还没发生
    expect(rowButton(0).textContent).toContain("导入中…");
    expect(rowButton(0).hasAttribute("disabled")).toBe(true);
    expect(listImportedThemes()).toEqual([]);
    // 不可再点：再按一次不会重复调插件（1 次搜索 + 1 次导入）
    press(rowButton(0));
    expect(mocks.invokePluginAction).toHaveBeenCalledTimes(2);

    await act(async () => {
      releaseGrants(k1Grants(true));
    });

    // 效果完成后才翻「已导入」
    await waitFor(() => expect(rowButton(0).textContent).toBe("已导入"));
    expect(listImportedThemes().length).toBe(2);
    expect(rowButton(0).hasAttribute("disabled")).toBe(false);
    expect(mocks.invokePluginAction).toHaveBeenCalledTimes(2);
  });
});


describe("AreaHostDialog · pageModal（顶层富页面模态框）", () => {
  it("用 PluginModal + 沙箱 iframe 渲染页面，并注入 context；plugin:ui.close 关闭弹层", async () => {
    renderHost(<div />);
    act(() => {
      openAreaView({
        kind: "pageModal",
        plugin: "share-links",
        spec: {
          title: "分享文件夹",
          page: "dialog.html",
          size: "md",
          context: { targetType: "folder", targetId: 12, targetName: "技术" },
        },
        permissions: ["ui:custom", "screen.write"],
      });
    });
    const dialog = await screen.findByTestId("plugin-page-modal");
    expect(dialog.textContent).toContain("分享文件夹");
    const iframe = screen.getByTitle("分享文件夹") as HTMLIFrameElement;
    expect(iframe.getAttribute("src")).toBe("/api/plugins/share-links/ui/dialog.html");
    const win = iframe.contentWindow as Window;
    const postMessage = vi.spyOn(win, "postMessage").mockImplementation(() => undefined);
    fireEvent.load(iframe);
    const init = postMessage.mock.calls[0]?.[0] as {
      payload?: { context?: unknown; permissions?: string[] };
    };
    expect(init.payload?.context).toEqual({
      targetType: "folder",
      targetId: 12,
      targetName: "技术",
    });
    // 沙箱页的 bridge 要拿到插件声明权限，否则 `can("screen.write")` 这类声明闸会直接拒
    expect(init.payload?.permissions).toEqual(["ui:custom", "screen.write"]);
    act(() => {
      window.dispatchEvent(
        new MessageEvent("message", {
          source: win,
          data: { type: "plugin:ui.close", payload: {} },
        }),
      );
    });
    await waitFor(() => expect(useAreaHostStore.getState().stack).toHaveLength(0));
  });
});

describe("AreaHostDialog · formModal / linkResult（宿主原生声明式弹框）", () => {
  const formSpec = {
    title: "分享文件夹「技术」",
    description: "生成只读分享链接",
    icon: "share2",
    size: "md" as const,
    fields: [
      {
        key: "expiryDays",
        type: "select" as const,
        label: "有效期",
        required: true,
        defaultValue: "30",
        options: [
          { value: "1", label: "1 天" },
          { value: "30", label: "30 天" },
          { value: "0", label: "永久" },
        ],
      },
      { key: "webEnabled", type: "switch" as const, label: "开放网页版", defaultValue: true },
    ],
    submit: {
      action: "createLink",
      label: "生成链接",
      surface: "settings.section",
      params: { targetType: "folder", targetId: "7" },
    },
    cancelLabel: "取消",
  };

  it("必填为空：行内校验错误、不调插件；取消关闭弹框；全程无 iframe / 原生 select", async () => {
    renderHost(<div />);
    act(() => {
      openAreaView({
        kind: "formModal",
        plugin: "demo",
        surface: "settings.section",
        selection: { folderId: "7" },
        spec: {
          ...formSpec,
          fields: [{ key: "expiryDays", type: "select", label: "有效期", required: true, options: [{ value: "30", label: "30 天" }] }],
        },
      });
    });
    const dialog = await screen.findByTestId("plugin-area-form-modal");
    expect(dialog.textContent).toContain("分享文件夹「技术」");
    expect(dialog.querySelectorAll("iframe")).toHaveLength(0);
    expect(dialog.querySelectorAll("select")).toHaveLength(0);
    expect(dialog.querySelectorAll("input")).toHaveLength(0);

    press(screen.getByRole("button", { name: "生成链接" }));
    expect(await screen.findByText("plugin_area.form.required")).toBeTruthy();
    expect(mocks.invokePluginAction).not.toHaveBeenCalled();

    press(screen.getByRole("button", { name: "取消" }));
    await waitFor(() => expect(useAreaHostStore.getState().stack).toHaveLength(0));
  });

  it("提交失败保留输入并重试；成功后以宿主 linkResult 展示链接（复制 / 仅 http(s) 可打开）", async () => {
    const openSpy = vi.spyOn(window, "open").mockImplementation(() => null);
    try {
      mocks.invokePluginAction
        .mockRejectedValueOnce(new Error("插件创建失败"))
        .mockResolvedValueOnce({
          kind: "linkResult",
          payload: {
            title: "分享链接已生成",
            description: "把链接发给对方即可只读访问",
            items: [
              { label: "网页", url: "https://krss.example/share/abc", open: true },
              { label: "JSON", url: "/share/abc/json" },
              { label: "Atom", url: "/share/abc/atom", open: true },
            ],
            note: "公开访问无需登录",
            doneLabel: "完成",
          },
        });

      renderHost(<div />);
      act(() => {
        openAreaView({
          kind: "formModal",
          plugin: "demo",
          surface: "settings.section",
          selection: { folderId: "7" },
          spec: formSpec,
        });
      });
      await screen.findByTestId("plugin-area-form-modal");
      press(screen.getByRole("button", { name: "生成链接" }));

      expect(await screen.findByText("插件创建失败")).toBeTruthy();
      expect(mocks.invokePluginAction).toHaveBeenCalledTimes(1);
      expect(useAreaHostStore.getState().stack[0]).toMatchObject({ kind: "formModal" });

      // 重试成功：带隐藏 params + 字段值提交
      press(screen.getByRole("button", { name: /plugin_area\.retry/i }));
      const resultDialog = await screen.findByTestId("plugin-area-link-result");
      expect(mocks.invokePluginAction).toHaveBeenLastCalledWith(
        "demo",
        "createLink",
        expect.objectContaining({
          surface: "settings.section",
          selection: { folderId: "7" },
          params: {
            targetType: "folder",
            targetId: "7",
            expiryDays: "30",
            webEnabled: true,
          },
          lang: "zh",
        }),
      );
      expect(resultDialog.textContent).toContain("分享链接已生成");
      expect(resultDialog.textContent).toContain("把链接发给对方即可只读访问");
      expect(resultDialog.textContent).toContain("公开访问无需登录");
      expect(resultDialog.querySelectorAll("iframe")).toHaveLength(0);
      expect(resultDialog.querySelectorAll("select")).toHaveLength(0);
      expect(document.querySelector('[data-testid="plugin-area-form-modal"]')).toBeNull();

      const inputs = Array.from(resultDialog.querySelectorAll("input")) as HTMLInputElement[];
      expect(inputs.map((input) => input.value)).toEqual([
        "https://krss.example/share/abc",
        "/share/abc/json",
        "/share/abc/atom",
      ]);

      // 复制网页链接
      press(screen.getAllByRole("button", { name: "plugin_area.links.copy" })[0] as Element);
      await waitFor(() =>
        expect(mocks.copyToClipboard).toHaveBeenCalledWith(
          "https://krss.example/share/abc",
          "plugin_area.links.copied",
          "actions.copy_failed",
        ),
      );

      // 只有绝对 http(s) 且 open=true 才显示打开；相对路径即使声明 open=true 也不放行
      const openButtons = screen.getAllByRole("button", { name: /plugin_area\.links\.open_aria/i });
      expect(openButtons).toHaveLength(1);
      press(openButtons[0] as Element);
      expect(openSpy).toHaveBeenCalledWith(
        "https://krss.example/share/abc",
        "_blank",
        "noopener,noreferrer",
      );

      press(screen.getByRole("button", { name: "完成" }));
      await waitFor(() => expect(useAreaHostStore.getState().stack).toHaveLength(0));
    } finally {
      openSpy.mockRestore();
    }
  });

  it("formModal 提交回执 navigate：宿主处理器恰好被调一次", async () => {
    const hostNavigate = vi.fn();
    registerPluginHostNavigate(hostNavigate);
    try {
      mocks.invokePluginAction.mockResolvedValue({
        kind: "linkResult",
        payload: {
          title: "分享链接已生成",
          items: [{ label: "网页", url: "https://krss.example/share/abc", open: true }],
          doneLabel: "完成",
        },
        navigate: { settings: true },
      });

      renderHost(<div />);
      act(() => {
        openAreaView({
          kind: "formModal",
          plugin: "demo",
          surface: "settings.section",
          selection: { folderId: "7" },
          spec: formSpec,
        });
      });
      await screen.findByTestId("plugin-area-form-modal");

      press(screen.getByRole("button", { name: "生成链接" }));

      await waitFor(() => expect(hostNavigate).toHaveBeenCalledTimes(1));
      expect(hostNavigate).toHaveBeenCalledWith({ settings: true }, "demo");
    } finally {
      registerPluginHostNavigate(null);
    }
  });
});

describe("AreaHost · 资产路径图标", () => {
  it("贡献声明的包内资产图标渲染为 img，src 指向宿主资产地址", async () => {
    renderHost(
      <AreaEntryList
        area="sidebar"
        contributions={[actionArea({ icon: "icons/logo.svg", area: "sidebar" })]}
        variant="block"
      />,
    );
    await screen.findByText("订阅源健康检查");
    expect(document.querySelector("img")?.getAttribute("src")).toBe(
      "/api/plugin-icons/feed-health/assets/icons/logo.svg",
    );
  });
});

describe("查询筛选 / 排序 / 游标分页 / 按需详情", () => {
  const queryWithExtras = {
    ...AREA_FIXTURE.query,
    filters: [
      {
        key: "status",
        label: "状态",
        type: "select",
        default: "active",
        options: [
          { value: "active", label: "进行中" },
          { value: "done", label: "已完成" },
        ],
      },
    ],
    sortOptions: [{ key: "updated", label: "最新", direction: "desc", default: true }],
    pageSize: 20,
    detail: { action: "detail", label: "详情" },
  };

  it("缺省筛选 / 排序随首次查询带进动作参数", async () => {
    mocks.invokePluginAction.mockResolvedValue({ kind: "data", payload: { items: [ROW_A], total: 1 } });
    renderHost(<AreaQueryPanel contribution={area({ query: queryWithExtras })} selection={NO_SELECTION} />);
    await screen.findByText("订阅源 A");

    await waitFor(() =>
      expect(mocks.invokePluginAction).toHaveBeenCalledWith(
        "feed-health",
        "check",
        expect.objectContaining({
          params: expect.objectContaining({
            filters: { status: "active" },
            sort: { key: "updated", direction: "desc" },
            pageSize: 20,
          }),
        }),
      ),
    );
  });

  it("切换筛选后重查：带上新的筛选值，游标重置", async () => {
    mocks.invokePluginAction.mockResolvedValue({ kind: "data", payload: { items: [ROW_A], total: 1 } });
    renderHost(<AreaQueryPanel contribution={area({ query: queryWithExtras })} selection={NO_SELECTION} />);
    await screen.findByText("订阅源 A");
    mocks.invokePluginAction.mockClear();

    press(screen.getByRole("button", { name: "状态" }));
    press(await screen.findByRole("option", { name: "已完成" }));

    await waitFor(() =>
      expect(mocks.invokePluginAction).toHaveBeenCalledWith(
        "feed-health",
        "check",
        expect.objectContaining({
          params: expect.objectContaining({ filters: { status: "done" } }),
        }),
      ),
    );
  });

  it("游标分页：加载更多带上游标追加行，不重拉首屏", async () => {
    mocks.invokePluginAction
      .mockResolvedValueOnce({
        kind: "data",
        payload: { items: [ROW_A], total: 9, nextCursor: "cursor-1", hasMore: true },
      })
      .mockResolvedValueOnce({
        kind: "data",
        payload: { items: [ROW_B], total: 9, hasMore: false },
      });

    renderHost(<AreaQueryPanel contribution={area({ query: queryWithExtras })} selection={NO_SELECTION} />);
    await screen.findByText("订阅源 A");
    expect(screen.queryByText("订阅源 B")).toBeNull();

    press(screen.getByRole("button", { name: "plugin_area.query.load_more" }));

    await waitFor(() =>
      expect(mocks.invokePluginAction).toHaveBeenNthCalledWith(
        2,
        "feed-health",
        "check",
        expect.objectContaining({
          params: expect.objectContaining({ cursor: "cursor-1" }),
        }),
      ),
    );
    await screen.findByText("订阅源 B");
    expect(screen.getByText("订阅源 A")).toBeTruthy();
    expect(screen.queryByRole("button", { name: "plugin_area.query.load_more" })).toBeNull();
  });

  it("按需详情：初始只查一次；点行才调详情动作，结果进详情层", async () => {
    mocks.invokePluginAction
      .mockResolvedValueOnce({ kind: "data", payload: { items: [ROW_A], total: 1 } })
      .mockResolvedValueOnce({
        kind: "data",
        payload: { items: [{ key: "a", props: { title: "详情：订阅源 A" } }], total: 1 },
      });

    renderHost(<AreaQueryPanel contribution={area({ query: queryWithExtras })} selection={NO_SELECTION} />);
    await screen.findByText("订阅源 A");
    expect(mocks.invokePluginAction).toHaveBeenCalledTimes(1);

    const row = document.querySelector('[data-slot="plugin-area-row-detail"]');
    expect(row).toBeTruthy();
    press(row as Element);

    await waitFor(() =>
      expect(mocks.invokePluginAction).toHaveBeenCalledWith(
        "feed-health",
        "detail",
        expect.objectContaining({
          params: expect.objectContaining({
            filters: { status: "active" },
            sort: { key: "updated", direction: "desc" },
          }),
          payload: { key: "a", props: ROW_A.props },
        }),
      ),
    );
    await screen.findByText("详情：订阅源 A");
  });

  it("详情动作回执 navigate：宿主处理器恰好被调一次", async () => {
    const hostNavigate = vi.fn();
    registerPluginHostNavigate(hostNavigate);
    try {
      mocks.invokePluginAction
        .mockResolvedValueOnce({ kind: "data", payload: { items: [ROW_A], total: 1 } })
        .mockResolvedValueOnce({
          kind: "data",
          payload: { items: [{ key: "a", props: { title: "详情：订阅源 A" } }], total: 1 },
          navigate: { viewId: "stats" },
        });

      renderHost(<AreaQueryPanel contribution={area({ query: queryWithExtras })} selection={NO_SELECTION} />);
      await screen.findByText("订阅源 A");

      const row = document.querySelector('[data-slot="plugin-area-row-detail"]');
      expect(row).toBeTruthy();
      press(row as Element);

      await waitFor(() => expect(hostNavigate).toHaveBeenCalledTimes(1));
      expect(hostNavigate).toHaveBeenCalledWith({ viewId: "stats" }, "feed-health");
    } finally {
      registerPluginHostNavigate(null);
    }
  });

  it("页面模态框沙箱的 navigate settings 同样打开设置弹窗的插件标签页", async () => {
    renderHost(<div />);
    act(() => {
      openAreaView({
        kind: "pageModal",
        plugin: "share-links",
        spec: {
          title: "分享文件夹",
          page: "dialog.html",
          size: "md",
          context: {},
        },
        permissions: ["ui:custom"],
      });
    });
    const dialog = await screen.findByTestId("plugin-page-modal");
    const iframe = screen.getByTitle("分享文件夹") as HTMLIFrameElement;
    const win = iframe.contentWindow as Window;
    fireEvent.load(iframe);

    act(() => {
      window.dispatchEvent(
        new MessageEvent("message", {
          source: win,
          data: { type: "plugin:navigate", payload: { settings: true } },
        }),
      );
    });

    expect(dialog.textContent).toContain("分享文件夹");
    expect(useSettingsModalStore.getState().open).toBe(true);
    expect(useSettingsModalStore.getState().initialTab).toBe("plugins");
  });
});
