import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import {
  act,
  cleanup,
  fireEvent,
  render,
  screen,
  waitFor,
  within,
} from "@testing-library/react";
import { PluginsSettings } from "./PluginsSettings";
import { ApiError } from "@/api";
import { useSettingsModalStore } from "@/stores/settings-modal-store";
import type { MarketBundleMember, MarketPlugin } from "@/plugins/api";
import type { PluginMeta, PluginSection } from "@/plugins/types";

const mocks = vi.hoisted(() => ({
  fetchPlugins: vi.fn(),
  fetchPluginDiagnostics: vi.fn(),
  setPluginEnabled: vi.fn(),
  rescanPlugins: vi.fn(),
  uninstallPlugin: vi.fn(),
  uploadPlugin: vi.fn(),
  fetchPluginMarket: vi.fn(),
  searchPluginMarket: vi.fn(),
  installFromMarket: vi.fn(),
  importPluginBundle: vi.fn(),
  removeImportedPluginBundle: vi.fn(),
  addInstalledPluginBundle: vi.fn(),
  removeInstalledPluginBundle: vi.fn(),
  fetchPluginGrants: vi.fn(),
  savePluginGrants: vi.fn(),
  fetchPluginSettings: vi.fn(),
  savePluginSettings: vi.fn(),
  fetchPluginMirrors: vi.fn(() => Promise.resolve({ enabled: true, prefixes: ["https://gh-proxy.com"] })),
  savePluginMirrors: vi.fn((cfg: unknown) => Promise.resolve(cfg)),
  fetchPluginCredentials: vi.fn(() => Promise.resolve({})),
  savePluginCredential: vi.fn(() => Promise.resolve({})),
  fetchPluginReadme: vi.fn(() => Promise.resolve("")),
  invokePluginAction: vi.fn(),
  fetchProviders: vi.fn(),
  selectProvider: vi.fn(),
  fetchSyncSourceStatus: vi.fn(),
  fetchSyncSourceManagedCounts: vi.fn(() => Promise.resolve({})),
  convertAllSyncSourceFeedsToLocal: vi.fn(),
  listFilters: vi.fn(() => Promise.resolve([])),
  listFolders: vi.fn(() => Promise.resolve([])),
  fetchRemoteAccess: vi.fn(),
  // 贡献项按 surface 过滤：默认空，单条用例可改
  useContributions: vi.fn((_surface: string): unknown[] => []),
  // 插件字典（`GET /api/plugins/areas` 的 `i18n`）：pluginId → lang → key → 文案
  dictionaries: {} as Record<string, Record<string, Record<string, string>>>,
  refreshPluginAreas: vi.fn(() => Promise.resolve()),
  // 当前界面语言（单条用例可改，用来验卡片标题走插件字典）
  lang: "zh",
}));

/** 只回 key，不拉 i18n 资源（与同目录既有测试一致）；带 params 的键把插值拼进结果 */
vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    i18n: { language: mocks.lang },
    t: (key: string, params?: Record<string, unknown>) => {
      if (!params) return key;
      const extra = Object.entries(params)
        .map(([name, value]) => `${name}=${String(value)}`)
        .join(",");
      return `${key}(${extra})`;
    },
  }),
}));

vi.mock("@/plugins/api", () => ({
  fetchPlugins: mocks.fetchPlugins,
  fetchPluginDiagnostics: mocks.fetchPluginDiagnostics,
  setPluginEnabled: mocks.setPluginEnabled,
  rescanPlugins: mocks.rescanPlugins,
  uninstallPlugin: mocks.uninstallPlugin,
  uploadPlugin: mocks.uploadPlugin,
  fetchPluginMarket: mocks.fetchPluginMarket,
  searchPluginMarket: mocks.searchPluginMarket,
  installFromMarket: mocks.installFromMarket,
  importPluginBundle: mocks.importPluginBundle,
  removeImportedPluginBundle: mocks.removeImportedPluginBundle,
  addInstalledPluginBundle: mocks.addInstalledPluginBundle,
  removeInstalledPluginBundle: mocks.removeInstalledPluginBundle,
  fetchPluginGrants: mocks.fetchPluginGrants,
  savePluginGrants: mocks.savePluginGrants,
  fetchPluginSettings: mocks.fetchPluginSettings,
  savePluginSettings: mocks.savePluginSettings,
  fetchPluginMirrors: mocks.fetchPluginMirrors,
  savePluginMirrors: mocks.savePluginMirrors,
  fetchPluginCredentials: mocks.fetchPluginCredentials,
  savePluginCredential: mocks.savePluginCredential,
  fetchPluginReadme: mocks.fetchPluginReadme,
  invokePluginAction: mocks.invokePluginAction,
  fetchProviders: mocks.fetchProviders,
  selectProvider: mocks.selectProvider,
  fetchSyncSourceStatus: mocks.fetchSyncSourceStatus,
  fetchSyncSourceManagedCounts: mocks.fetchSyncSourceManagedCounts,
  convertAllSyncSourceFeedsToLocal: mocks.convertAllSyncSourceFeedsToLocal,
}));

/**
 * 设置区改为「由插件声明驱动」后，页面通过 useContributions("settings.section"/
 * "app.command") 拉贡献；这里直接 mock 掉，避免测试里搭 QueryClientProvider。
 */
vi.mock("@/plugins/remote-access", () => ({
  fetchRemoteAccess: mocks.fetchRemoteAccess,
}));

// 区块内部用 React Query 轮询清单；这里在插件页边界打桩，只验证「按 permissions 挂载」。
vi.mock("@/plugins/PluginRemoteAccessSection", () => ({
  REMOTE_ACCESS_PERMISSION: "remote.access",
  PluginRemoteAccessSection: ({ plugin }: { plugin: PluginMeta }) => (
    <div data-testid="plugin-remote-access-section" data-plugin-id={plugin.id} />
  ),
}));

vi.mock("@/plugins/useContributions", () => ({
  PLUGIN_CONTRIBUTIONS_QUERY_KEY: ["pluginContributions"],
  useContributions: mocks.useContributions,
}));

/**
 * 插件卡片从 @/api 拉清单；这里打桩返回空清单，
 * 避免测试里搭 QueryClientProvider 或打真实接口。ApiError 保留给授权竞态用例。
 */
vi.mock("@/api", () => ({
  ApiError: class ApiError extends Error {
    status: number;
    code?: string;
    resetAt: string | null;
    constructor(message: string, status: number, code?: string, resetAt: string | null = null) {
      super(message);
      this.status = status;
      this.code = code;
      this.resetAt = resetAt;
    }
  },
  listFilters: mocks.listFilters,
  listFolders: mocks.listFolders,
}));

vi.mock("@/hooks/useFeeds", () => ({
  useFeeds: () => ({ data: [] as { id: string; title: string }[] }),
}));

// 卡片标题的字典来自 useAreas 的模块级小仓（一次拉全语种），这里直接喂数据。
vi.mock("@/plugins/useAreas", () => ({
  refreshPluginAreas: mocks.refreshPluginAreas,
  usePluginAreas: () => ({
    areas: [],
    dictionaries: mocks.dictionaries,
    capabilities: [],
  }),
  usePluginText: () => ({
    ctx: { dictionaries: mocks.dictionaries, plugin: "demo", lang: mocks.lang },
    text: (value: unknown) =>
      typeof value === "string" ? value : value && typeof value === "object" && "$t" in value ? String((value as { $t: string }).$t) : "",
  }),
}));

// 动作调用 hook 依赖 QueryClient；命令区用例只验证「渲染成按钮」，调动作不是重点，mock 掉。
vi.mock("@/plugins/useInvokePluginAction", () => ({
  useInvokePluginAction: () => ({ mutate: vi.fn(), isPending: false }),
}));

function plugin(overrides: Partial<PluginMeta> = {}): PluginMeta {
  return {
    id: "demo",
    name: "Demo 插件",
    description: "演示用的内置插件",
    version: "0.1.0",
    builtin: true,
    transport: "builtin",
    enabled: false,
    actions: [],
    sections: [],
    ...overrides,
  };
}

function marketItem(overrides: Partial<MarketPlugin> = {}): MarketPlugin {
  return {
    id: "bark",
    kind: "plugin",
    name: "Bark 推送",
    description: "",
    version: "0.0.1",
    tier: "official",
    permissions: ["network"],
    hosts: ["bilibili.com"],
    platforms: { "darwin-arm64": { url: "https://x", sha256: "a", size: 1 } },
    installed: false,
    updateAvailable: false,
    ...overrides,
  };
}

const REGISTRY_A =
  "https://raw.githubusercontent.com/kue02/krss-plugins/main/registry.json";
const REGISTRY_B = "https://example.com/krss-plugins/registry.json";

/** 链接化成员：`url` 指向来源 registry 的 `#<plugin-id>`，`plugin` 为后端解析出的条目。 */
function bundleMember(
  id: string,
  pluginOverrides: Partial<MarketPlugin> = {},
  memberOverrides: Partial<MarketBundleMember> = {},
  source = REGISTRY_A,
): MarketBundleMember {
  return {
    url: `${source}#${id}`,
    plugin: marketItem({ id, name: id, version: "0.0.1", ...pluginOverrides }),
    ...memberOverrides,
  };
}

function marketBundle(overrides: Partial<MarketPlugin> = {}): MarketPlugin {
  return {
    id: "starter",
    kind: "bundle",
    name: "开箱即用",
    description: "常用插件一次装好",
    version: "",
    tier: "official",
    reviewed: true,
    platforms: {},
    plugins: [
      bundleMember("bili", { name: "哔哩哔哩" }),
      bundleMember("youtube", { name: "YouTube" }),
    ],
    installed: false,
    updateAvailable: false,
    ...overrides,
  };
}

afterEach(cleanup);

/** 取某张插件卡内的启停开关（已安装页签顶部还有内置分享卡片的网页开关，不能全局取）。 */
function cardSwitch(id: string) {
  return within(screen.getByTestId(`plugin-item-${id}`)).getByRole("switch");
}

beforeEach(() => {
  vi.clearAllMocks();
  useSettingsModalStore.setState({ open: false, initialTab: null, focusPluginId: null });
  mocks.lang = "zh";
  mocks.dictionaries = {};
  mocks.refreshPluginAreas.mockImplementation(() => Promise.resolve());
  mocks.fetchPlugins.mockResolvedValue([plugin()]);
  mocks.setPluginEnabled.mockImplementation(
    async (id: string, enabled: boolean) => [plugin({ id, enabled })],
  );
  mocks.uninstallPlugin.mockResolvedValue([]);
  mocks.uploadPlugin.mockResolvedValue([]);
  mocks.fetchPluginMarket.mockResolvedValue([]);
  mocks.searchPluginMarket.mockResolvedValue([]);
  mocks.installFromMarket.mockResolvedValue([]);
  mocks.removeImportedPluginBundle.mockResolvedValue(undefined);
  mocks.addInstalledPluginBundle.mockImplementation(async (id: string) =>
    marketBundle({ id, bundleInstalled: true }),
  );
  mocks.removeInstalledPluginBundle.mockResolvedValue({
    plugins: [],
    failed: [],
  });
  mocks.fetchPluginSettings.mockResolvedValue({});
  mocks.savePluginSettings.mockResolvedValue({});
  mocks.fetchPluginGrants.mockResolvedValue({
    pluginId: "demo",
    builtin: false,
    declared: [],
    granted: [],
    hostsDeclared: [],
    hostsGranted: [],
    unknownCapabilities: [],
    consentRequired: false,
    descriptions: {},
    capabilityEntries: [],
    hostEntries: [],
  });
  mocks.savePluginGrants.mockResolvedValue({});
  mocks.useContributions.mockImplementation(() => []);
  mocks.fetchProviders.mockResolvedValue([]);
  mocks.fetchRemoteAccess.mockResolvedValue([]);
  mocks.selectProvider.mockResolvedValue(undefined);
  mocks.fetchSyncSourceStatus.mockResolvedValue({
    configured: false,
    pluginId: "",
    providerId: "",
    label: "",
    enabled: false,
    reason: "",
    syncing: false,
    lastSyncAt: "",
    lastAttemptAt: "",
    lastError: "",
    lastWarning: "",
    pendingChanges: 0,
  });
});

/** 一份「需要确认」的授权声明：两项能力 + 一个域名，均未授权。 */
function consentGrants(id: string) {
  return {
    pluginId: id,
    builtin: false,
    declared: ["feeds:read", "network"],
    granted: [],
    hostsDeclared: ["example.com"],
    hostsGranted: [],
    unknownCapabilities: [],
    consentRequired: true,
    descriptions: {},
    capabilityEntries: [
      { value: "feeds:read", granted: false, source: null },
      { value: "network", granted: false, source: null },
    ],
    hostEntries: [{ value: "example.com", granted: false, source: null }],
  };
}

describe("设置 → 插件（55-8）", () => {
  it("卡片标题走插件字典：title 是 {$t} 引用时按当前语言解析，缺省回落 name（审查 P2-10）", async () => {
    mocks.dictionaries = {
      "feed-health": {
        zh: { title: "订阅源健康检查" },
        en: { title: "Feed health check" },
      },
    };
    mocks.fetchPlugins.mockResolvedValue([
      plugin({
        id: "feed-health",
        name: "订阅源健康检查（原始名）",
        builtin: false,
        transport: "http",
        title: { $t: "title" },
      }),
      plugin({ id: "plain", name: "裸插件" }),
    ]);

    const { unmount } = render(<PluginsSettings />);
    expect(await screen.findByText("订阅源健康检查")).toBeTruthy();
    expect(screen.queryByText("订阅源健康检查（原始名）")).toBeNull();
    // 没声明 title 的插件照旧显示 name
    expect(screen.getByText("裸插件")).toBeTruthy();
    unmount();

    mocks.lang = "en";
    render(<PluginsSettings />);
    expect(await screen.findByText("Feed health check")).toBeTruthy();
    expect(screen.queryByText("订阅源健康检查")).toBeNull();
  });

  it("已安装页不被市场请求阻塞：市场清单还没回来时，本机插件列表先渲染", async () => {
    // 市场请求一直挂着：旧实现下已安装页会因为 market === null 一直停在「加载中」。
    mocks.fetchPluginMarket.mockImplementation(() => new Promise(() => {}));
    render(<PluginsSettings />);

    expect(await screen.findByText("Demo 插件")).toBeTruthy();
    expect(screen.queryByText("common.loading")).toBeNull();
  });

  it("本机插件为空且市场清单还没回来时，已安装页保持加载态而不误判空态", async () => {
    mocks.fetchPlugins.mockResolvedValue([]);
    mocks.fetchPluginMarket.mockImplementation(() => new Promise(() => {}));
    render(<PluginsSettings />);

    expect(await screen.findByText("common.loading")).toBeTruthy();
    expect(screen.queryByText("plugins.installed_empty_title")).toBeNull();
  });

  it("市场请求失败且本机插件为空时，已安装页显示空态而不是卡在加载中", async () => {
    mocks.fetchPlugins.mockResolvedValue([]);
    mocks.fetchPluginMarket.mockRejectedValue(new Error("network down"));
    render(<PluginsSettings />);

    expect(await screen.findByText("plugins.installed_empty_title")).toBeTruthy();
    expect(screen.queryByText("common.loading")).toBeNull();
  });

  it("市场清单稍后返回时，已安装页的已安装插件包区随后出现", async () => {
    let resolveMarket: ((items: MarketPlugin[]) => void) | undefined;
    mocks.fetchPluginMarket.mockImplementation(
      () =>
        new Promise<MarketPlugin[]>((resolve) => {
          resolveMarket = resolve;
        }),
    );
    render(<PluginsSettings />);

    // 本机插件先渲染，此时市场还没回来，包区不出现。
    expect(await screen.findByText("Demo 插件")).toBeTruthy();
    expect(screen.queryByTestId("plugin-bundle-item-starter")).toBeNull();

    resolveMarket?.([marketBundle({ bundleInstalled: true })]);
    expect(await screen.findByTestId("plugin-bundle-item-starter")).toBeTruthy();
    expect(screen.queryByText("common.loading")).toBeNull();
  });

  it("列出插件：名称 + 已停用 + 开关未勾；默认折叠，折叠箭头紧邻图标右侧", async () => {
    render(<PluginsSettings />);

    expect(await screen.findByText("Demo 插件")).toBeTruthy();
    expect(screen.getByText("plugins.disabled")).toBeTruthy();

    const toggle = screen.getByTestId("plugin-group-toggle-demo");
    const panel = document.querySelector("#plugin-panel-demo") as HTMLElement;
    expect(toggle.getAttribute("aria-expanded")).toBe("false");
    expect(panel.hidden).toBe(true);
    // 折叠只隐藏、不卸载：说明仍在 DOM 里
    expect(panel.textContent).toContain("演示用的内置插件");
    // 折叠三角紧挨在图标盒右边（不是卡头最右侧）
    const icon = toggle.querySelector('[data-slot="plugin-group-icon"]');
    const chevron = toggle.querySelector('[data-slot="plugin-group-chevron"]');
    expect(icon).toBeTruthy();
    expect(chevron).toBeTruthy();
    expect(icon?.nextElementSibling).toBe(chevron);

    fireEvent.click(toggle);
    expect(toggle.getAttribute("aria-expanded")).toBe("true");
    expect(panel.hidden).toBe(false);
    expect(screen.getByText("演示用的内置插件")).toBeTruthy();

    const switchControl = cardSwitch("demo") as HTMLInputElement;
    expect(switchControl.checked).toBe(false);
  });

  it("勾开关即落库：以 (id, true) 调 PATCH，随后卡片变「已启用」", async () => {
    render(<PluginsSettings />);
    await screen.findByText("Demo 插件");

    fireEvent.click(cardSwitch("demo"));

    await waitFor(() =>
      expect(mocks.setPluginEnabled).toHaveBeenCalledWith("demo", true),
    );
    expect(await screen.findByText("plugins.enabled")).toBeTruthy();
  });

  it("外部插件首次启用：先弹权限确认，取消则保持停用且不写授权", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      plugin({ id: "demo-ext", name: "Demo Ext", builtin: false, transport: "http", enabled: false }),
    ]);
    mocks.fetchPluginGrants.mockResolvedValue(consentGrants("demo-ext"));
    render(<PluginsSettings />);
    await screen.findByText("Demo Ext");

    fireEvent.click(cardSwitch("demo-ext"));

    await screen.findByText("plugins.consent_title");
    expect(screen.getAllByText("feeds:read").length).toBeGreaterThan(0);
    expect(screen.getAllByText("network").length).toBeGreaterThan(0);
    expect(screen.getAllByText("example.com").length).toBeGreaterThan(0);

    fireEvent.click(screen.getByText("plugins.consent_cancel"));

    await waitFor(() => expect(mocks.setPluginEnabled).not.toHaveBeenCalled());
    expect(mocks.savePluginGrants).not.toHaveBeenCalled();
  });

  it("确认弹窗点「允许并启用」：先全量保存声明授权，再启用", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      plugin({ id: "demo-ext", name: "Demo Ext", builtin: false, transport: "http", enabled: false }),
    ]);
    mocks.fetchPluginGrants.mockResolvedValue(consentGrants("demo-ext"));
    mocks.savePluginGrants.mockResolvedValue(consentGrants("demo-ext"));
    render(<PluginsSettings />);
    await screen.findByText("Demo Ext");

    fireEvent.click(cardSwitch("demo-ext"));
    await screen.findByText("plugins.consent_title");
    const grantsFetchesBefore = mocks.fetchPluginGrants.mock.calls.length;
    fireEvent.click(screen.getByText("plugins.consent_confirm"));

    await waitFor(() =>
      expect(mocks.savePluginGrants).toHaveBeenCalledWith("demo-ext", {
        capabilities: ["feeds:read", "network"],
        hosts: ["example.com"],
        replaces: [],
      }),
    );
    await waitFor(() => expect(mocks.setPluginEnabled).toHaveBeenCalledWith("demo-ext", true));
    // 允许后授权面板换 key 重挂：重新拉一次 grants，摘要立刻反映全开。
    await waitFor(() =>
      expect(mocks.fetchPluginGrants.mock.calls.length).toBeGreaterThan(grantsFetchesBefore),
    );
  });

  it("启用竞态（后端回 409 plugin_consent_required）⇒ 自动转入权限确认弹窗", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      plugin({ id: "demo-ext", name: "Demo Ext", builtin: false, transport: "http", enabled: false }),
    ]);
    // 首次拉取显示不需要确认；PATCH 时后端回 409，之后重拉拿到需要确认的声明。
    mocks.fetchPluginGrants.mockResolvedValue({ ...consentGrants("demo-ext"), consentRequired: false });
    mocks.setPluginEnabled.mockImplementationOnce(async () => {
      mocks.fetchPluginGrants.mockResolvedValue(consentGrants("demo-ext"));
      throw new ApiError("plugin consent required", 409, "plugin_consent_required");
    });
    render(<PluginsSettings />);
    await screen.findByText("Demo Ext");

    fireEvent.click(cardSwitch("demo-ext"));

    await screen.findByText("plugins.consent_title");
    expect(mocks.setPluginEnabled).toHaveBeenCalledWith("demo-ext", true);
    expect(mocks.savePluginGrants).not.toHaveBeenCalled();
  });

  it("确认弹窗保存授权失败 ⇒ 保持停用（不调用启用）", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      plugin({ id: "demo-ext", name: "Demo Ext", builtin: false, transport: "http", enabled: false }),
    ]);
    mocks.fetchPluginGrants.mockResolvedValue(consentGrants("demo-ext"));
    mocks.savePluginGrants.mockRejectedValue(new Error("未知能力词"));
    render(<PluginsSettings />);
    await screen.findByText("Demo Ext");

    fireEvent.click(cardSwitch("demo-ext"));
    await screen.findByText("plugins.consent_title");
    fireEvent.click(screen.getByText("plugins.consent_confirm"));

    await waitFor(() =>
      expect(screen.getByText("plugins.consent_failed(reason=未知能力词)")).toBeTruthy(),
    );
    expect(mocks.setPluginEnabled).not.toHaveBeenCalled();
    expect(screen.getByText("plugins.consent_title")).toBeTruthy();
  });

  it("停用后再启用（声明未变）：不弹窗，直接启用", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      plugin({ id: "demo-ext", name: "Demo Ext", builtin: false, transport: "http", enabled: false }),
    ]);
    mocks.fetchPluginGrants.mockResolvedValue({ ...consentGrants("demo-ext"), consentRequired: false });
    render(<PluginsSettings />);
    await screen.findByText("Demo Ext");

    fireEvent.click(cardSwitch("demo-ext"));

    await waitFor(() => expect(mocks.setPluginEnabled).toHaveBeenCalledWith("demo-ext", true));
    expect(mocks.savePluginGrants).not.toHaveBeenCalled();
  });

  it("市场新装后保持停用且不主动弹窗：去已安装页点「启用」才弹权限确认", async () => {
    mocks.fetchPlugins.mockResolvedValue([]);
    mocks.fetchPluginMarket.mockResolvedValue([
      {
        id: "bark",
        name: "Bark 推送",
        description: "",
        version: "0.0.1",
        tier: "official",
        permissions: ["network"],
        hosts: ["bilibili.com"],
        platforms: { "darwin-arm64": { url: "https://x", sha256: "a", size: 1 } },
        installed: false,
        updateAvailable: false,
      },
    ]);
    mocks.installFromMarket.mockResolvedValue([
      plugin({ id: "bark", name: "Bark 推送", builtin: false, transport: "http", enabled: false }),
    ]);
    mocks.fetchPluginGrants.mockResolvedValue({
      pluginId: "bark",
      builtin: false,
      declared: ["network"],
      granted: [],
      hostsDeclared: ["bilibili.com"],
      hostsGranted: [],
      unknownCapabilities: [],
      consentRequired: true,
      descriptions: {},
      capabilityEntries: [{ value: "network", granted: false, source: null }],
      hostEntries: [{ value: "bilibili.com", granted: false, source: null }],
    });

    render(<PluginsSettings />);
    fireEvent.click(screen.getByText("plugins.tab_discover"));
    await screen.findByText("Bark 推送");
    fireEvent.click(screen.getByText("plugins.market_install"));
    await screen.findByText("plugins.install_permissions");
    fireEvent.click(screen.getByText("actions.confirm"));

    await waitFor(() => expect(mocks.installFromMarket).toHaveBeenCalledWith("bark", "0.0.1"));
    // 新装不自动弹权限确认：停用态先落在已安装列表里
    expect(screen.queryByText("plugins.consent_title")).toBeNull();

    fireEvent.click(screen.getByText("plugins.tab_installed"));
    await screen.findByText("Bark 推送");
    fireEvent.click(cardSwitch("bark"));
    await screen.findByText("plugins.consent_title");
  });

  it("市场更新新增声明权限：更新后插件停用并自动弹确认弹窗", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      plugin({ id: "bark", name: "Bark 推送", builtin: false, transport: "http", enabled: true }),
    ]);
    mocks.fetchPluginMarket.mockResolvedValue([
      {
        id: "bark",
        name: "Bark 推送",
        description: "",
        version: "0.0.2",
        tier: "official",
        permissions: ["network", "feeds:read"],
        hosts: ["bilibili.com"],
        platforms: { "darwin-arm64": { url: "https://x", sha256: "a", size: 1 } },
        installed: true,
        installedVersion: "0.0.1",
        updateAvailable: true,
      },
    ]);
    mocks.installFromMarket.mockResolvedValue([
      plugin({ id: "bark", name: "Bark 推送", builtin: false, transport: "http", enabled: false }),
    ]);
    mocks.fetchPluginGrants.mockResolvedValue({
      pluginId: "bark",
      builtin: false,
      declared: ["network", "feeds:read"],
      granted: ["network"],
      hostsDeclared: ["bilibili.com"],
      hostsGranted: ["bilibili.com"],
      unknownCapabilities: [],
      consentRequired: true,
      descriptions: {},
      capabilityEntries: [
        { value: "network", granted: true, source: "user" },
        { value: "feeds:read", granted: false, source: null },
      ],
      hostEntries: [{ value: "bilibili.com", granted: true, source: "user" }],
    });

    render(<PluginsSettings />);
    fireEvent.click(screen.getByText("plugins.tab_discover"));
    await screen.findByText("Bark 推送");
    fireEvent.click(screen.getByText("plugins.market_update"));
    await screen.findByText("plugins.install_permissions");
    fireEvent.click(screen.getByText("actions.confirm"));

    await waitFor(() => expect(mocks.installFromMarket).toHaveBeenCalledWith("bark", "0.0.2"));
    await screen.findByText("plugins.consent_title");
  });

  it("添加插件：选 zip 后调用上传并用返回清单刷新", async () => {
    mocks.uploadPlugin.mockResolvedValue([
      plugin({ id: "pack1", name: "包里的插件", builtin: false, transport: "http" }),
    ]);
    const { container } = render(<PluginsSettings />);
    await screen.findByText("Demo 插件");

    const input = container.querySelector(
      'input[type="file"]',
    ) as HTMLInputElement;
    expect(input).toBeTruthy();
    const file = new File(["zip"], "pack1.zip", {
      type: "application/zip",
    });
    fireEvent.change(input, { target: { files: [file] } });

    // 选包后先弹未签名确认，点头才带 acknowledgeUnsigned 上传。
    await screen.findByText("plugins.upload_unsigned_title");
    fireEvent.click(screen.getByText("plugins.upload_unsigned_confirm"));
    await waitFor(() =>
      expect(mocks.uploadPlugin).toHaveBeenCalledWith(file, true),
    );
    expect(await screen.findByText("包里的插件")).toBeTruthy();
  });

  it("社区插件显示「社区 + 未审核」徽章；旧口径 thirdparty 归一为 community", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      plugin({
        id: "demo-ext",
        name: "Demo Ext",
        builtin: false,
        transport: "http",
        enabled: true,
        tier: "thirdparty",
      }),
    ]);

    render(<PluginsSettings />);

    const card = await screen.findByTestId("plugin-item-demo-ext");
    expect(within(card).getByText("Demo Ext")).toBeTruthy();
    expect(within(card).getByText("plugins.tier_community")).toBeTruthy();
    expect(within(card).getByText("plugins.tier_unreviewed")).toBeTruthy();
    expect(within(card).queryByText("plugins.tier_reviewed")).toBeNull();
    expect(within(card).queryByText("plugins.external")).toBeNull();
    expect(within(card).queryByText("plugins.builtin")).toBeNull();
    // 社区徽章 = Users 图标；未审核徽章 = ShieldAlert 图标；均 aria-hidden。
    const badges = within(card).getByTestId("plugin-tier-badges");
    expect(badges.querySelector("svg.lucide-users")).toBeTruthy();
    const alertIcon = badges.querySelector("svg.lucide-shield-alert");
    expect(alertIcon).toBeTruthy();
    expect(alertIcon?.getAttribute("aria-hidden")).toBe("true");
    expect(badges.querySelector("svg.lucide-badge-check")).toBeNull();
    expect(badges.querySelector("svg.lucide-shield-check")).toBeNull();
  });

  it("已审核社区插件显示「社区 + 已审核」徽章", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      plugin({
        id: "demo-reviewed",
        name: "Demo Reviewed",
        builtin: false,
        transport: "http",
        enabled: true,
        tier: "community",
        reviewed: true,
      }),
    ]);

    render(<PluginsSettings />);

    const card = await screen.findByTestId("plugin-item-demo-reviewed");
    expect(within(card).getByText("plugins.tier_community")).toBeTruthy();
    expect(within(card).getByText("plugins.tier_reviewed")).toBeTruthy();
    expect(within(card).queryByText("plugins.tier_unreviewed")).toBeNull();
    // 已审核徽章 = ShieldCheck 图标；社区徽章 = Users；均 aria-hidden。
    const badges = within(card).getByTestId("plugin-tier-badges");
    expect(badges.querySelector("svg.lucide-users")).toBeTruthy();
    const checkIcon = badges.querySelector("svg.lucide-shield-check");
    expect(checkIcon).toBeTruthy();
    expect(checkIcon?.getAttribute("aria-hidden")).toBe("true");
    expect(badges.querySelector("svg.lucide-shield-alert")).toBeNull();
  });

  it("官方插件安装后仍显示「官方」徽章，不带审核徽章", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      plugin({ id: "bark", name: "Bark 推送", transport: "http", enabled: true, tier: "official" }),
    ]);
    render(<PluginsSettings />);
    const card = await screen.findByTestId("plugin-item-bark");
    expect(within(card).getByText("Bark 推送")).toBeTruthy();
    expect(within(card).getByText("plugins.tier_official")).toBeTruthy();
    expect(within(card).queryByText("plugins.tier_reviewed")).toBeNull();
    expect(within(card).queryByText("plugins.tier_unreviewed")).toBeNull();
    // 官方徽章 = BadgeCheck 图标；无社区 / 审核徽章图标。
    const badges = within(card).getByTestId("plugin-tier-badges");
    const officialIcon = badges.querySelector("svg.lucide-badge-check");
    expect(officialIcon).toBeTruthy();
    expect(officialIcon?.getAttribute("aria-hidden")).toBe("true");
    expect(badges.querySelector("svg.lucide-users")).toBeNull();
    expect(badges.querySelector("svg.lucide-shield-check")).toBeNull();
    expect(badges.querySelector("svg.lucide-shield-alert")).toBeNull();
  });

  it("本地（local）插件只显示来源徽章，不带审核徽章", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      plugin({ id: "local-demo", name: "Local Demo", builtin: false, tier: "local" }),
    ]);
    render(<PluginsSettings />);
    const card = await screen.findByTestId("plugin-item-local-demo");
    const badges = within(card).getByTestId("plugin-tier-badges");
    expect(within(card).getByText("plugins.tier_local")).toBeTruthy();
    expect(within(card).queryByText("plugins.tier_reviewed")).toBeNull();
    expect(within(card).queryByText("plugins.tier_unreviewed")).toBeNull();
    expect(badges.querySelector("svg.lucide-users")).toBeNull();
    expect(badges.querySelector("svg.lucide-shield-check")).toBeNull();
    expect(badges.querySelector("svg.lucide-shield-alert")).toBeNull();
  });

  it("内置（builtin）插件只显示内置徽章，不带审核徽章", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      plugin({ id: "builtin-demo", name: "Builtin Demo", builtin: true, tier: "builtin" }),
    ]);
    render(<PluginsSettings />);
    const card = await screen.findByTestId("plugin-item-builtin-demo");
    const badges = within(card).getByTestId("plugin-tier-badges");
    expect(within(card).getByText("plugins.builtin")).toBeTruthy();
    expect(within(card).queryByText("plugins.tier_reviewed")).toBeNull();
    expect(within(card).queryByText("plugins.tier_unreviewed")).toBeNull();
    expect(badges.querySelector("svg.lucide-shield-check")).toBeNull();
    expect(badges.querySelector("svg.lucide-shield-alert")).toBeNull();
  });

  it("宿主写了 lastError（崩溃 / 起不来）就红字显示原因", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      plugin({
        id: "demo-ext",
        name: "Demo Ext",
        transport: "http",
        enabled: false,
        lastError: "process exited with code 2",
      }),
    ]);

    render(<PluginsSettings />);

    const reason = await screen.findByText("process exited with code 2");
    expect(reason.className).toContain("text-destructive");
  });

  const demoSection: PluginSection = {
    id: "push",
    title: "推送设置",
    fields: [{ key: "url", label: "推送地址", type: "text" }],
  };
  // 启用后列表由 PATCH 返回值替换，返回的插件必须同样带 sections，否则设置区会消失。
  const enableWithSection = async (id: string, enabled: boolean) => [
    plugin({ id, enabled, sections: [demoSection] }),
  ];

  it("manifest sections 只在「启用 + 有字段」时渲染（通用字段表单）", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      plugin({ enabled: false, sections: [demoSection] }),
    ]);
    mocks.setPluginEnabled.mockImplementation(enableWithSection);
    render(<PluginsSettings />);
    await screen.findByText("Demo 插件");

    expect(screen.queryByText("推送地址")).toBeNull();

    fireEvent.click(cardSwitch("demo"));

    expect(await screen.findByText("推送地址")).toBeTruthy();
  });

  it("manifest sections 落在该插件的分组里：启用后出现，停用后消失", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      plugin({ enabled: false, sections: [demoSection] }),
    ]);
    mocks.setPluginEnabled.mockImplementation(enableWithSection);
    render(<PluginsSettings />);
    await screen.findByText("Demo 插件");

    expect(screen.queryByText("推送地址")).toBeNull();

    fireEvent.click(cardSwitch("demo"));

    expect(await screen.findByText("推送地址")).toBeTruthy();
    const group = screen.getByTestId("plugin-item-demo");
    expect(group.contains(screen.getByText("Demo 插件"))).toBe(true);
    expect(group.contains(screen.getByText("推送地址"))).toBe(true);
  });

  it("settings.section 带 page 的贡献渲染成沙箱 iframe 面板", async () => {
    mocks.fetchPlugins.mockResolvedValue([plugin({ enabled: true })]);
    mocks.useContributions.mockImplementation((surface: string) =>
      surface === "settings.section"
        ? [
            {
              plugin: "demo",
              id: "demo-page",
              surface: "settings.section",
              action: "",
              label: "插件自定义设置",
              selection: "none",
              page: "settings.html",
              permissions: ["settings"],
            },
          ]
        : [],
    );
    const { container } = render(<PluginsSettings />);
    await screen.findByText("Demo 插件");

    expect(await screen.findByText("插件自定义设置")).toBeTruthy();
    const iframe = container.querySelector("iframe");
    expect(iframe).toBeTruthy();
    expect(iframe?.getAttribute("src")).toContain(
      "/api/plugins/demo/ui/settings.html",
    );
    // 未声明 height 时容器回落通用高度 420px
    expect(iframe?.parentElement?.style.height).toBe("420px");
  });

  it("设置页内嵌沙箱的 navigate：settings 打开插件设置页；entryId/viewId 静默忽略", async () => {
    mocks.fetchPlugins.mockResolvedValue([plugin({ enabled: true })]);
    mocks.useContributions.mockImplementation((surface: string) =>
      surface === "settings.section"
        ? [
            {
              plugin: "demo",
              id: "demo-page",
              surface: "settings.section",
              action: "",
              label: "插件自定义设置",
              selection: "none",
              page: "settings.html",
              permissions: ["settings"],
            },
          ]
        : [],
    );
    render(<PluginsSettings />);
    await screen.findByText("Demo 插件");
    const iframe = (await screen.findByTitle("插件自定义设置")) as HTMLIFrameElement;
    const win = iframe.contentWindow as Window;
    fireEvent.load(iframe);

    // 没有列表上下文：entryId / viewId 被静默忽略，不打开设置弹窗
    act(() => {
      window.dispatchEvent(
        new MessageEvent("message", {
          source: win,
          data: { type: "plugin:navigate", payload: { entryId: "e9", viewId: "stats" } },
        }),
      );
    });
    expect(useSettingsModalStore.getState().open).toBe(false);

    act(() => {
      window.dispatchEvent(
        new MessageEvent("message", {
          source: win,
          data: { type: "plugin:navigate", payload: { settings: true } },
        }),
      );
    });
    expect(useSettingsModalStore.getState().open).toBe(true);
    expect(useSettingsModalStore.getState().initialTab).toBe("plugins");
  });

  it("settings.section 空 label 不渲染页头标题，iframe 容器无多余圆角边框", async () => {
    mocks.fetchPlugins.mockResolvedValue([plugin({ enabled: true })]);
    mocks.useContributions.mockImplementation((surface: string) =>
      surface === "settings.section"
        ? [
            {
              plugin: "demo",
              id: "demo-page-flat",
              surface: "settings.section",
              action: "",
              label: "",
              selection: "none",
              page: "settings.html",
            },
          ]
        : [],
    );
    const { container } = render(<PluginsSettings />);
    await screen.findByText("Demo 插件");
    const iframe = container.querySelector("iframe");
    expect(iframe).toBeTruthy();
    expect(iframe?.getAttribute("title")).toBe("Demo 插件");
    expect(iframe?.parentElement?.className ?? "").not.toMatch(/border|rounded/);
    expect(screen.queryByText("插件自定义设置")).toBeNull();
  });

  it("settings.section 贡献声明 height 时，iframe 容器按该高度渲染", async () => {
    mocks.fetchPlugins.mockResolvedValue([plugin({ enabled: true })]);
    mocks.useContributions.mockImplementation((surface: string) =>
      surface === "settings.section"
        ? [
            {
              plugin: "demo",
              id: "demo-page",
              surface: "settings.section",
              action: "",
              label: "插件自定义设置",
              selection: "none",
              page: "settings.html",
              permissions: ["settings"],
              height: 500,
            },
          ]
        : [],
    );
    const { container } = render(<PluginsSettings />);
    await screen.findByText("Demo 插件");

    await screen.findByText("插件自定义设置");
    const iframe = container.querySelector("iframe");
    expect(iframe?.parentElement?.style.height).toBe("500px");
  });

  it("app.command 有贡献时渲染命令区，没有时不出现", async () => {
    mocks.fetchPlugins.mockResolvedValue([]);
    const { rerender } = render(<PluginsSettings />);
    await screen.findByText("plugins.installed_empty_title");
    expect(screen.queryByText("plugins.commands_title")).toBeNull();

    mocks.useContributions.mockImplementation((surface: string) =>
      surface === "app.command"
        ? [
            {
              plugin: "demo",
              id: "demo-cmd",
              surface: "app.command",
              action: "run",
              label: "刷新全部",
              selection: "none",
            },
          ]
        : [],
    );
    rerender(<PluginsSettings />);
    expect(await screen.findByText("plugins.commands_title")).toBeTruthy();
    expect(await screen.findByText("刷新全部")).toBeTruthy();
  });

  it("内置插件没有「卸载」入口（内置不能卸载）", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      plugin({ id: "demo", builtin: true, transport: "builtin" }),
    ]);

    render(<PluginsSettings />);
    const card = await screen.findByTestId("plugin-item-demo");

    // 卸载收在行尾「⋯」菜单里：内置插件连菜单都不给（断言限定在插件卡内，
    // 避免与内置分享卡片的行尾菜单混淆）
    expect(within(card).queryByLabelText("automation.more_actions")).toBeNull();
    expect(within(card).queryByText("plugins.uninstall")).toBeNull();
  });

  it("外部插件：点「卸载」弹二次确认，确认后调 DELETE 一次并用返回清单刷新", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      plugin({
        id: "demo-ext",
        name: "Demo Ext",
        builtin: false,
        transport: "http",
        enabled: true,
      }),
    ]);
    mocks.uninstallPlugin.mockResolvedValue([]);
  mocks.uploadPlugin.mockResolvedValue([]);

    render(<PluginsSettings />);
    await screen.findByText("Demo Ext");

    // 行尾「⋯」菜单 → 「卸载」→ 二次确认弹窗
    fireEvent.click(screen.getByLabelText("automation.more_actions"));
    const uninstallLabel = await screen.findByText("plugins.uninstall");
    const uninstallItem = uninstallLabel.closest('[role="menuitem"]');
    expect(uninstallItem?.querySelector("svg")).toBeTruthy();
    fireEvent.click(uninstallLabel);
    expect(
      await screen.findByText("plugins.uninstall_confirm_title"),
    ).toBeTruthy();

    // 确认：DELETE 一次，清单换成空列表，卡片消失
    fireEvent.click(screen.getByText("plugins.uninstall_confirm"));

    await waitFor(() =>
      expect(mocks.uninstallPlugin).toHaveBeenCalledWith("demo-ext"),
    );
    expect(mocks.uninstallPlugin).toHaveBeenCalledTimes(1);
    await waitFor(() => expect(screen.queryByText("Demo Ext")).toBeNull());
    // 卸载后必须重拉市场：发现页那份清单只会在挂载时取一次，
    // 不重拉的话卸载完回去还挂着「已安装」。
    await waitFor(() => expect(mocks.fetchPluginMarket).toHaveBeenCalledTimes(2));
  });

  it("外部插件：取消确认不调 DELETE", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      plugin({
        id: "demo-ext",
        name: "Demo Ext",
        builtin: false,
        transport: "http",
        enabled: true,
      }),
    ]);

    render(<PluginsSettings />);
    await screen.findByText("Demo Ext");

    fireEvent.click(screen.getByLabelText("automation.more_actions"));
    fireEvent.click(await screen.findByText("plugins.uninstall"));
    await screen.findByText("plugins.uninstall_confirm_title");

    fireEvent.click(screen.getByText("actions.cancel"));

    await waitFor(() =>
      expect(screen.queryByText("plugins.uninstall_confirm_title")).toBeNull(),
    );
    expect(mocks.uninstallPlugin).not.toHaveBeenCalled();
    // 卡片还在
    expect(screen.getByText("Demo Ext")).toBeTruthy();
  });
  it("发现：切到发现页签才显示市场清单，点安装调用 installFromMarket", async () => {
    mocks.fetchPlugins.mockResolvedValue([]);
    mocks.fetchPluginMarket.mockResolvedValue([
      {
        id: "bark",
        name: "Bark 推送",
        description: "推送到手机",
        version: "0.0.1",
        tier: "official",
        permissions: ["network"],
        hosts: ["bilibili.com"],
        platforms: { "darwin-arm64": { url: "https://x", sha256: "a", size: 1 } },
        installed: false,
        updateAvailable: false,
      },
      {
        id: "demo-community",
        name: "Community Demo",
        description: "社区插件",
        version: "0.2.0",
        tier: "community",
        repo: "alice/demo",
        reviewed: false,
        platforms: { "darwin-arm64": { url: "https://y", sha256: "b", size: 1 } },
        installed: false,
        updateAvailable: false,
      },
    ]);
    mocks.installFromMarket.mockResolvedValue([
      plugin({ id: "bark", name: "Bark 推送", builtin: false, transport: "http" }),
    ]);

    render(<PluginsSettings />);
    // 市场清单在「发现」页签里
    fireEvent.click(screen.getByText("plugins.tab_discover"));
    await screen.findByText("Bark 推送");
    // 发现页：官方只显示官方徽章；社区条目带社区 + 未审核徽章
    expect(screen.getAllByText("plugins.tier_official")).toHaveLength(1);
    expect(await screen.findByText("Community Demo")).toBeTruthy();
    expect(screen.getAllByText("plugins.tier_community")).toHaveLength(1);
    expect(screen.getAllByText("plugins.tier_unreviewed")).toHaveLength(1);
    fireEvent.click(
      within(screen.getByTestId("plugin-market-item-bark")).getByText("plugins.market_install"),
    );

    // 先弹安装确认：亮出权限与代抓主机，点「确认」才真正安装
    await screen.findByText("plugins.install_permissions");
    expect(screen.getAllByText("network").length).toBeGreaterThan(0);
    expect(screen.getAllByText("bilibili.com").length).toBeGreaterThan(0);
    fireEvent.click(screen.getByText("actions.confirm"));

    await waitFor(() =>
      expect(mocks.installFromMarket).toHaveBeenCalledWith("bark", "0.0.1"),
    );
  });

  it("发现：点「查看详情」弹窗渲染 README 与主页外链，未装也能看", async () => {
    mocks.fetchPlugins.mockResolvedValue([]);
    mocks.fetchPluginMarket.mockResolvedValue([
      {
        id: "bark",
        name: "Bark 推送",
        description: "推送到手机",
        version: "0.0.1",
        author: "krss",
        homepage: "https://github.com/kue02/krss/tree/main/plugins/bark",
        readmeHtml: "<h2>配置</h2><p>填 <code>device_key</code> 即可。</p>",
        tier: "official",
        platforms: { "darwin-arm64": { url: "https://x", sha256: "a", size: 1 } },
        installed: false,
        updateAvailable: false,
      },
    ]);

    render(<PluginsSettings />);
    fireEvent.click(screen.getByText("plugins.tab_discover"));
    await screen.findByText("Bark 推送");

    fireEvent.click(screen.getByTestId("plugin-market-item-bark"));

    // README 是后端转好的 HTML，前端消毒后渲染 —— 标题/正文/行内代码都要在
    expect(await screen.findByText("配置")).toBeTruthy();
    expect(screen.getByText("device_key")).toBeTruthy();
    const link = screen.getByText("plugins.detail_homepage").closest("a");
    expect(link?.getAttribute("href")).toBe(
      "https://github.com/kue02/krss/tree/main/plugins/bark",
    );
    // 外链必须新开标签，否则详情弹窗里点一下就把应用导走了
    expect(link?.getAttribute("target")).toBe("_blank");
    expect(link?.getAttribute("rel")).toContain("noopener");
  });

  it("发现：插件没有 README 时详情弹窗给占位文案，不崩", async () => {
    mocks.fetchPlugins.mockResolvedValue([]);
    mocks.fetchPluginMarket.mockResolvedValue([
      {
        id: "bare",
        name: "裸插件",
        description: "",
        version: "0.0.1",
        platforms: { "darwin-arm64": { url: "https://x", sha256: "a", size: 1 } },
        installed: false,
        updateAvailable: false,
      },
    ]);

    render(<PluginsSettings />);
    fireEvent.click(screen.getByText("plugins.tab_discover"));
    await screen.findByText("裸插件");

    fireEvent.click(screen.getByTestId("plugin-market-item-bare"));

    expect(await screen.findByText("plugins.detail_empty")).toBeTruthy();
  });

  it("已安装分组：默认全部折叠，卡头展示大小 / SDK / Krss 要求，展开后可见说明且保留开关", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      plugin({
        id: "ext",
        name: "Ext 插件",
        description: "扩展说明",
        builtin: false,
        transport: "http",
        enabled: true,
        size: 3565158,
        sdkVersion: "0.1.6",
        minHostVersion: "1.4.8",
        compatibility: { compatible: true },
      }),
    ]);

    render(<PluginsSettings />);
    await screen.findByText("Ext 插件");
    expect(screen.getByText("3.4 MB")).toBeTruthy();
    expect(screen.getByText("plugins.spec_sdk(version=0.1.6)")).toBeTruthy();
    expect(screen.getByText("plugins.spec_host(version=1.4.8)")).toBeTruthy();

    const toggle = screen.getByTestId("plugin-group-toggle-ext");
    const panel = document.querySelector("#plugin-panel-ext") as HTMLElement;
    // 默认全部折叠：面板仍在 DOM（保留草稿），但 hidden 隐藏
    expect(toggle.getAttribute("aria-expanded")).toBe("false");
    expect(toggle.getAttribute("aria-controls")).toBe("plugin-panel-ext");
    expect(panel.hidden).toBe(true);
    expect(panel.textContent).toContain("扩展说明");
    // 折叠不隐藏开关：停用/启用仍可直接操作
    expect(screen.getByRole("switch")).toBeTruthy();

    fireEvent.click(toggle);
    expect(toggle.getAttribute("aria-expanded")).toBe("true");
    expect(panel.hidden).toBe(false);
    expect(screen.getByText("扩展说明")).toBeTruthy();

    fireEvent.click(toggle);
    expect(toggle.getAttribute("aria-expanded")).toBe("false");
    expect(panel.hidden).toBe(true);
    expect(panel.textContent).toContain("扩展说明");
    expect(screen.getByRole("switch")).toBeTruthy();

    // 卡头右侧的「⋯」菜单独立于折叠：打开菜单不改变折叠状态
    fireEvent.click(screen.getByLabelText("automation.more_actions"));
    expect(screen.getByText("plugins.uninstall")).toBeTruthy();
    expect(toggle.getAttribute("aria-expanded")).toBe("false");
    expect(panel.hidden).toBe(true);
  });

  it("已安装分组：内置插件显示随宿主大小与未声明要求（不限）", async () => {
    render(<PluginsSettings />);
    await screen.findByText("Demo 插件");
    expect(screen.getByText("plugins.size_bundled")).toBeTruthy();
    expect(screen.getByText("plugins.spec_sdk_any")).toBeTruthy();
    expect(screen.getByText("plugins.spec_host_any")).toBeTruthy();
  });

  it("发现：不兼容插件安装按钮置灰，点击与悬停都展示原因且不弹安装确认", async () => {
    mocks.fetchPlugins.mockResolvedValue([]);
    mocks.fetchPluginMarket.mockResolvedValue([
      {
        id: "future",
        name: "未来插件",
        description: "要求更高版本宿主",
        version: "1.0.0",
        size: 5242880,
        sdkVersion: "0.2.0",
        minHostVersion: "99.99.99",
        compatibility: {
          compatible: false,
          issues: [
            { code: "sdk_minor", requiredVersion: "0.2.0", currentVersion: "0.1.6" },
            { code: "host_too_old", requiredVersion: "99.99.99", currentVersion: "1.4.8" },
          ],
        },
        tier: "official",
        platforms: { "darwin-arm64": { url: "https://x", sha256: "a", size: 5242880 } },
        installed: false,
        updateAvailable: false,
      },
    ]);

    render(<PluginsSettings />);
    fireEvent.click(screen.getByText("plugins.tab_discover"));
    await screen.findByText("未来插件");
    expect(screen.getByText("5.0 MB")).toBeTruthy();
    expect(screen.getByText("plugins.spec_sdk(version=0.2.0)")).toBeTruthy();
    expect(screen.getByText("plugins.spec_host(version=99.99.99)")).toBeTruthy();

    const blocked = screen.getByTestId("plugin-market-blocked-future");
    expect(blocked.getAttribute("aria-disabled")).toBe("true");
    const sdkReason = "plugins.compat_sdk_minor(required=0.2.0,current=0.1.6)";
    const hostReason = "plugins.compat_host_too_old(required=99.99.99,current=1.4.8)";

    expect(screen.getByText("plugins.compat_incompatible")).toBeTruthy();
    expect(blocked.getAttribute("aria-label")).toContain("action=plugins.market_install");

    // 点击：展示完整原因，不弹安装确认、不打开详情弹窗、不调安装接口
    fireEvent.click(blocked);
    await screen.findByText(sdkReason);
    expect(screen.getByText(hostReason)).toBeTruthy();
    expect(screen.queryByText(/plugins\.install_confirm_title/)).toBeNull();
    expect(screen.queryByText("plugins.install_permissions")).toBeNull();
    expect(screen.queryByRole("dialog")).toBeNull();
    expect(mocks.installFromMarket).not.toHaveBeenCalled();

    // 悬停：鼠标移入同样展示原因
    fireEvent.mouseLeave(blocked);
    fireEvent.mouseEnter(blocked);
    await waitFor(() => expect(screen.getByText(sdkReason)).toBeTruthy());
    expect(screen.getByText(hostReason)).toBeTruthy();
    expect(screen.queryByText(/plugins\.install_confirm_title/)).toBeNull();
  });

  it("发现：不兼容按钮支持更新态文案、触屏点按钉住/再点收起/点外关闭", async () => {
    const prevMatchMedia = window.matchMedia;
    Object.defineProperty(window, "matchMedia", {
      writable: true,
      configurable: true,
      value: vi.fn().mockImplementation((query: string) => ({
        matches: query === "(hover: none)",
        media: query,
        onchange: null,
        addListener: vi.fn(),
        removeListener: vi.fn(),
        addEventListener: vi.fn(),
        removeEventListener: vi.fn(),
        dispatchEvent: vi.fn(),
      })),
    });
    try {
      mocks.fetchPlugins.mockResolvedValue([]);
      mocks.fetchPluginMarket.mockResolvedValue([
        {
          id: "future",
          name: "未来插件",
          description: "要求更高版本宿主",
          version: "1.0.0",
          size: 5242880,
          sdkVersion: "0.2.0",
          minHostVersion: "99.99.99",
          compatibility: {
            compatible: false,
            issues: [
              { code: "sdk_minor", requiredVersion: "0.2.0", currentVersion: "0.1.6" },
            ],
          },
          tier: "official",
          platforms: { "darwin-arm64": { url: "https://x", sha256: "a", size: 5242880 } },
          installed: true,
          installedVersion: "0.9.0",
          updateAvailable: true,
        },
      ]);

      render(<PluginsSettings />);
      fireEvent.click(screen.getByText("plugins.tab_discover"));
      await screen.findByText("未来插件");
      const blocked = await screen.findByTestId("plugin-market-blocked-future");
      const reason = "plugins.compat_sdk_minor(required=0.2.0,current=0.1.6)";
      expect(blocked.getAttribute("aria-label")).toContain("action=plugins.market_update");
      expect(blocked.getAttribute("aria-label")).toContain("reason=plugins.compat_sdk_minor(required=0.2.0,current=0.1.6)");

      fireEvent.click(blocked);
      await screen.findByText(reason);
      expect(screen.queryByRole("dialog")).toBeNull();
      // 再点一次收起
      fireEvent.click(blocked);
      await waitFor(() => expect(screen.queryByText(reason)).toBeNull());
      // 再点钉住，点别处收起
      fireEvent.click(blocked);
      await screen.findByText(reason);
      fireEvent.pointerDown(document.body);
      await waitFor(() => expect(screen.queryByText(reason)).toBeNull());
      expect(mocks.installFromMarket).not.toHaveBeenCalled();
    } finally {
      Object.defineProperty(window, "matchMedia", {
        writable: true,
        configurable: true,
        value: prevMatchMedia,
      });
    }
  });

  it("发现：不兼容按钮悬停延时打开、移出关闭，键盘聚焦/Enter/空格打开且失焦关闭", async () => {
    mocks.fetchPlugins.mockResolvedValue([]);
    mocks.fetchPluginMarket.mockResolvedValue([
      {
        id: "future",
        name: "未来插件",
        description: "要求更高版本宿主",
        version: "1.0.0",
        sdkVersion: "0.2.0",
        compatibility: {
          compatible: false,
          issues: [{ code: "sdk_minor", requiredVersion: "0.2.0", currentVersion: "0.1.6" }],
        },
        tier: "official",
        platforms: { "darwin-arm64": { url: "https://x", sha256: "a", size: 1024 } },
        installed: false,
        updateAvailable: false,
      },
    ]);

    render(<PluginsSettings />);
    fireEvent.click(screen.getByText("plugins.tab_discover"));
    await screen.findByText("未来插件");
    const blocked = await screen.findByTestId("plugin-market-blocked-future");
    const reason = "plugins.compat_sdk_minor(required=0.2.0,current=0.1.6)";

    // 悬停有 100ms 延时，不是立即弹出；移出后关闭。
    fireEvent.mouseEnter(blocked);
    expect(screen.queryByText(reason)).toBeNull();
    await screen.findByText(reason);
    fireEvent.mouseLeave(blocked);
    await waitFor(() => expect(screen.queryByText(reason)).toBeNull());

    // 键盘聚焦、Enter、空格均立即展示；失焦关闭。
    fireEvent.focus(blocked);
    await screen.findByText(reason);
    fireEvent.blur(blocked);
    await waitFor(() => expect(screen.queryByText(reason)).toBeNull());
    fireEvent.keyDown(blocked, { key: "Enter" });
    await screen.findByText(reason);
    fireEvent.blur(blocked);
    await waitFor(() => expect(screen.queryByText(reason)).toBeNull());
    fireEvent.keyDown(blocked, { key: " " });
    await screen.findByText(reason);
    fireEvent.blur(blocked);
    await waitFor(() => expect(screen.queryByText(reason)).toBeNull());
    expect(screen.queryByRole("dialog")).toBeNull();
    expect(mocks.installFromMarket).not.toHaveBeenCalled();
  });

  it("发现：兼容插件展示大小与版本要求，安装按钮仍可弹出确认", async () => {
    mocks.fetchPlugins.mockResolvedValue([]);
    mocks.fetchPluginMarket.mockResolvedValue([
      {
        id: "bark",
        name: "Bark 推送",
        description: "推送到手机",
        version: "1.1.0",
        size: 1536,
        sdkVersion: "0.1.6",
        minHostVersion: "1.4.8",
        compatibility: { compatible: true },
        tier: "official",
        platforms: { "darwin-arm64": { url: "https://x", sha256: "a", size: 1536 } },
        installed: false,
        updateAvailable: false,
      },
    ]);

    render(<PluginsSettings />);
    fireEvent.click(screen.getByText("plugins.tab_discover"));
    await screen.findByText("Bark 推送");
    expect(screen.getByText("1.5 KB")).toBeTruthy();
    expect(screen.getByText("plugins.spec_sdk(version=0.1.6)")).toBeTruthy();
    expect(screen.getByText("plugins.spec_host(version=1.4.8)")).toBeTruthy();
    expect(screen.getByText("plugins.market_install")).toBeTruthy();

    fireEvent.click(screen.getByText("plugins.market_install"));
    await screen.findByText("plugins.install_confirm_title(name=Bark 推送)");
  });

  it("发现：详情弹窗头部展示大小 / SDK / Krss 要求", async () => {
    mocks.fetchPlugins.mockResolvedValue([]);
    mocks.fetchPluginMarket.mockResolvedValue([
      {
        id: "bark",
        name: "Bark 推送",
        description: "推送到手机",
        version: "0.0.1",
        size: 2097152,
        sdkVersion: "0.1.6",
        minHostVersion: "1.4.8",
        compatibility: { compatible: true },
        tier: "official",
        platforms: { "darwin-arm64": { url: "https://x", sha256: "a", size: 2097152 } },
        installed: false,
        updateAvailable: false,
      },
    ]);

    render(<PluginsSettings />);
    fireEvent.click(screen.getByText("plugins.tab_discover"));
    await screen.findByText("Bark 推送");
    fireEvent.click(screen.getByTestId("plugin-market-item-bark"));
    const dialog = await screen.findByRole("dialog");
    expect(within(dialog).getByText("2.0 MB")).toBeTruthy();
    expect(within(dialog).getByText("plugins.spec_sdk(version=0.1.6)")).toBeTruthy();
    expect(within(dialog).getByText("plugins.spec_host(version=1.4.8)")).toBeTruthy();
  });

  it("已安装页顶部不再渲染全局 Provider 选择 / 同步状态区块", async () => {
    render(<PluginsSettings />);
    await screen.findByText("Demo 插件");
    expect(screen.queryByText("plugins.providers_title")).toBeNull();
    expect(document.querySelector('[data-slot="providers"]')).toBeNull();
    expect(document.querySelector('[data-slot="sync-status"]')).toBeNull();
  });

  it("声明 sync.source 权限的插件：当前生效源卡片内渲染完整同步状态面板", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      plugin({
        id: "miniflux",
        name: "Miniflux",
        enabled: true,
        icon: "miniflux",
        permissions: ["sync.source"],
      }),
    ]);
    mocks.fetchProviders.mockResolvedValue([
      {
        kind: "sync.source",
        pluginId: "miniflux",
        id: "default",
        label: "Miniflux",
        icon: "miniflux",
        order: 0,
        selected: true,
      },
    ]);
    mocks.fetchSyncSourceStatus.mockResolvedValue({
      configured: true,
      pluginId: "miniflux",
      providerId: "default",
      label: "Miniflux",
      enabled: true,
      reason: "",
      syncing: false,
      lastSyncAt: "2026-12-28T10:00:00.000Z",
      lastAttemptAt: "2026-12-28T10:00:00.000Z",
      lastError: "",
      lastWarning: "",
      pendingChanges: 3,
    });

    render(<PluginsSettings />);
    const card = await screen.findByTestId("plugin-item-miniflux");
    await waitFor(() =>
      expect(card.querySelector('[data-slot="sync-status"]')).toBeTruthy(),
    );
    expect(within(card).getByText("plugins.sync_last_sync")).toBeTruthy();
  });

  it("非当前生效的 sync.source 卡片：只给切换入口，不展示别的插件同步详情", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      plugin({
        id: "miniflux",
        name: "Miniflux",
        enabled: true,
        permissions: ["sync.source"],
      }),
      plugin({
        id: "other",
        name: "Other Reader",
        enabled: true,
        permissions: ["sync.source"],
      }),
    ]);
    mocks.fetchProviders.mockResolvedValue([
      {
        kind: "sync.source",
        pluginId: "miniflux",
        id: "default",
        label: "Miniflux",
        order: 0,
        selected: true,
      },
      {
        kind: "sync.source",
        pluginId: "other",
        id: "default",
        label: "Other Reader",
        order: 1,
        selected: false,
      },
    ]);
    mocks.fetchSyncSourceStatus.mockResolvedValue({
      configured: true,
      pluginId: "miniflux",
      providerId: "default",
      label: "Miniflux",
      enabled: true,
      reason: "",
      syncing: false,
      lastSyncAt: "",
      lastAttemptAt: "",
      lastError: "",
      lastWarning: "",
      pendingChanges: 0,
    });

    render(<PluginsSettings />);
    const otherCard = await screen.findByTestId("plugin-item-other");
    expect(await within(otherCard).findByText("plugins.sync_source_set_active")).toBeTruthy();
    expect(otherCard.querySelector('[data-slot="sync-status"]')).toBeNull();
    expect(within(otherCard).queryByText("plugins.sync_manage_hint")).toBeNull();
  });

  it("声明 remote.access 权限的插件：卡片内挂载远程访问区块；普通插件不挂载", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      plugin({
        id: "cloudflare-tunnel",
        name: "Cloudflare 隧道",
        enabled: false,
        permissions: ["remote.access"],
      }),
      plugin({ id: "plain", name: "普通插件", enabled: true }),
    ]);

    render(<PluginsSettings />);

    const tunnelCard = await screen.findByTestId("plugin-item-cloudflare-tunnel");
    expect(
      tunnelCard.querySelector('[data-testid="plugin-remote-access-section"]'),
    ).toBeTruthy();

    const plainCard = screen.getByTestId("plugin-item-plain");
    expect(
      plainCard.querySelector('[data-testid="plugin-remote-access-section"]'),
    ).toBeNull();
  });
});

describe("设置 → 插件 · 声明式面板（settings.section panel 贡献）", () => {
  it("启用插件后，在授权区下方由宿主直接内嵌渲染 PanelSpec；无 iframe、无原生 select", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      plugin({ enabled: true, transport: "http", builtin: false, permissions: [] }),
    ]);
    mocks.useContributions.mockImplementation((surface: string) =>
      surface === "settings.section"
        ? [
            {
              plugin: "demo",
              pluginName: "Demo 插件",
              id: "panel",
              surface: "settings.section",
              action: "settingsPanel",
              panel: true,
              label: "",
              icon: "link",
              selection: "none",
            },
          ]
        : [],
    );
    mocks.invokePluginAction.mockResolvedValue({
      kind: "panel",
      message: "",
      payload: {
        sections: [
          {
            type: "form",
            title: "新建分享",
            fields: [
              {
                key: "expiryDays",
                type: "select",
                label: "有效期",
                default: "7",
                options: [
                  { value: "7", label: "7 天" },
                  { value: "0", label: "永久" },
                ],
              },
            ],
            submit: { action: "createLink", label: "生成链接", surface: "settings.section" },
          },
          {
            type: "linkList",
            title: "已有链接",
            count: "0 条",
            emptyTitle: "还没有分享链接",
            rows: [],
          },
        ],
      },
    });

    const { container } = render(<PluginsSettings />);
    await screen.findByText("Demo 插件");
    await waitFor(() =>
      expect(container.querySelector('[data-slot="plugin-declarative-panel"]')).not.toBeNull(),
    );
    expect(container.textContent).toContain("新建分享");
    expect(container.textContent).toContain("已有链接");
    expect(container.querySelectorAll("iframe")).toHaveLength(0);
    expect(container.querySelectorAll("select")).toHaveLength(0);
    expect(mocks.invokePluginAction).toHaveBeenCalledWith(
      "demo",
      "settingsPanel",
      expect.objectContaining({ surface: "settings.section", lang: "zh" }),
    );
  });

  describe("插件包", () => {
    it("链接化成员：条目直接来自后端解析的 member.plugin，安装带上来源 registry", async () => {
      mocks.fetchPlugins.mockResolvedValue([]);
      mocks.fetchPluginMarket.mockResolvedValue([
        marketBundle({
          plugins: [
            bundleMember("bili", { name: "哔哩哔哩", version: "0.0.1" }),
            bundleMember("youtube", { name: "YouTube", version: "0.0.1" }),
          ],
        }),
      ]);
      mocks.installFromMarket.mockResolvedValue([
        plugin({
          id: "bili",
          name: "哔哩哔哩",
          version: "0.0.1",
          builtin: false,
          transport: "http",
          enabled: false,
        }),
      ]);

      render(<PluginsSettings />);
      fireEvent.click(screen.getByText("plugins.tab_discover"));
      fireEvent.click(await screen.findByTestId("plugin-bundle-item-starter"));
      const row = await screen.findByTestId("bundle-member-bili");
      fireEvent.click(within(row).getByText("plugins.market_install"));

      await screen.findByText(
        "plugins.bundle_install_confirm_title(name=开箱即用,count=1)",
      );
      fireEvent.click(screen.getByText("actions.confirm"));

      await waitFor(() =>
        expect(mocks.installFromMarket).toHaveBeenCalledWith(
          "bili",
          "0.0.1",
          REGISTRY_A,
        ),
      );
      await waitFor(() =>
        expect(
          within(screen.getByTestId("bundle-member-bili")).getByText(
            "plugins.market_installed",
          ),
        ).toBeTruthy(),
      );
      // 新装保持停用，不主动弹权限确认
      expect(screen.queryByText("plugins.consent_title")).toBeNull();
    });

    it("跨来源同 id：同包两条同名成员按各自链接来源透传，互不串源", async () => {
      mocks.fetchPlugins.mockResolvedValue([]);
      mocks.fetchPluginMarket.mockResolvedValue([
        marketBundle({
          plugins: [
            bundleMember("foo", { name: "Foo A" }, {}, REGISTRY_A),
            bundleMember("foo", { name: "Foo B" }, {}, REGISTRY_B),
          ],
        }),
      ]);
      mocks.installFromMarket.mockResolvedValue([
        plugin({ id: "foo", name: "Foo A", builtin: false, transport: "http", enabled: false }),
      ]);

      render(<PluginsSettings />);
      fireEvent.click(screen.getByText("plugins.tab_discover"));
      fireEvent.click(await screen.findByTestId("plugin-bundle-item-starter"));

      const rows = await screen.findAllByTestId("bundle-member-foo");
      expect(rows).toHaveLength(2);
      fireEvent.click(
        screen.getByText("plugins.bundle_install_all(count=2)"),
      );
      await screen.findByText(
        "plugins.bundle_install_confirm_title(name=开箱即用,count=2)",
      );
      fireEvent.click(screen.getByText("actions.confirm"));

      await waitFor(() =>
        expect(
          mocks.installFromMarket.mock.calls.map((call) => [
            call[0],
            call[1],
            call[2],
          ]),
        ).toEqual([
          ["foo", "0.0.1", REGISTRY_A],
          ["foo", "0.0.1", REGISTRY_B],
        ]),
      );
    });

    it("包卡片与成员行徽章口径一致：官方包带已审核标记，社区成员带未审核标记", async () => {
      mocks.fetchPlugins.mockResolvedValue([]);
      mocks.fetchPluginMarket.mockResolvedValue([
        marketBundle({
          reviewed: true,
          plugins: [
            bundleMember("bili", {
              name: "哔哩哔哩",
              tier: "community",
              reviewed: false,
            }),
          ],
        }),
      ]);

      render(<PluginsSettings />);
      fireEvent.click(screen.getByText("plugins.tab_discover"));
      const card = await screen.findByTestId("plugin-bundle-item-starter");
      // 包卡片：官方来源（官方条目不挂审核徽章）
      expect(within(card).getByText("plugins.tier_official")).toBeTruthy();
      expect(within(card).queryByText("plugins.tier_reviewed")).toBeNull();

      fireEvent.click(card);
      const row = await screen.findByTestId("bundle-member-bili");
      // 成员行：社区 + 未审核
      expect(within(row).getByText("plugins.tier_community")).toBeTruthy();
      expect(within(row).getByText("plugins.tier_unreviewed")).toBeTruthy();
      expect(within(row).queryByText("plugins.tier_reviewed")).toBeNull();
    });

    it("包内成员复用市场单插件的行结构与同一套列栅格，只缩小一号", async () => {
      mocks.fetchPlugins.mockResolvedValue([]);
      mocks.fetchPluginMarket.mockResolvedValue([
        marketBundle({
          plugins: [
            bundleMember("bili", { name: "哔哩哔哩", version: "0.0.3" }),
          ],
        }),
        {
          id: "bark",
          name: "Bark 推送",
          description: "推送到手机",
          version: "0.0.2",
          tier: "official",
          platforms: {
            "darwin-arm64": { url: "https://x", sha256: "a", size: 1 },
          },
          installed: false,
          updateAvailable: false,
        },
      ]);

      render(<PluginsSettings />);
      fireEvent.click(screen.getByText("plugins.tab_discover"));
      await screen.findByTestId("plugin-market-item-bark");
      fireEvent.click(await screen.findByTestId("plugin-bundle-item-starter"));
      const member = await screen.findByTestId("bundle-member-bili");
      const single = screen.getByTestId("plugin-market-item-bark");

      // 两处共用 PluginListRow：同一组行槽位 + 同一份「名称后紧跟徽章/版本号、单行不换行」样式
      for (const slot of [
        "plugin-row-meta",
        "plugin-row-name",
        "plugin-row-kind",
        "plugin-row-tier",
        "plugin-row-version",
        "plugin-row-icon",
      ]) {
        expect(member.querySelector(`[data-slot="${slot}"]`)).toBeTruthy();
        expect(single.querySelector(`[data-slot="${slot}"]`)).toBeTruthy();
      }
      const memberMeta = member.querySelector('[data-slot="plugin-row-meta"]')!;
      const singleMeta = single.querySelector('[data-slot="plugin-row-meta"]')!;
      const header = screen.getByTestId("plugin-bundle-header-starter");
      const headerMeta = header.querySelector('[data-slot="plugin-row-meta"]')!;
      for (const meta of [memberMeta, singleMeta, headerMeta]) {
        expect(meta.className).toContain("flex-nowrap");
        expect(meta.className).toContain("whitespace-nowrap");
        expect(meta.className).not.toContain("grid");
      }
      expect(singleMeta.className).toBe(memberMeta.className);
      expect(headerMeta.className).toBe(memberMeta.className);
      // 空类型槽位退化为 hidden 不占位；插件包包头才显示「插件包」徽章
      expect(member.querySelector('[data-slot="plugin-row-kind"]')!.className).toContain(
        "hidden",
      );
      expect(single.querySelector('[data-slot="plugin-row-kind"]')!.className).toContain(
        "hidden",
      );
      expect(header.querySelector('[data-slot="plugin-row-kind"]')!.className).toContain(
        "inline-flex",
      );
      for (const row of [member, single, header]) {
        const tier = row.querySelector('[data-slot="plugin-row-tier"]')!;
        expect(tier.className).toContain("flex-nowrap");
        expect(tier.className).toContain("whitespace-nowrap");
        expect(tier.className).not.toContain("flex-wrap");
      }
      const tierBadges = header.querySelector('[data-testid="plugin-tier-badges"]')!;
      expect(tierBadges.className).toContain("flex-nowrap");
      expect(tierBadges.className).toContain("whitespace-nowrap");
      expect(tierBadges.className).not.toContain("flex-wrap");

      // 包内成员 compact：图标盒与名称字号比外面的单插件小一号
      const memberName = member.querySelector('[data-slot="plugin-row-name"]')!;
      const singleName = single.querySelector('[data-slot="plugin-row-name"]')!;
      expect(memberName.className).toContain("text-[13px]");
      expect(singleName.className).toContain("text-sm");
      expect(
        member.querySelector('[data-slot="plugin-row-icon"]')!.className,
      ).toContain("size-7");
      expect(
        single.querySelector('[data-slot="plugin-row-icon"]')!.className,
      ).toContain("size-8");
      // 插件包包头不能被包内成员同化：图标盒恢复 32px，文字用普通行字号
      expect(
        header.querySelector('[data-slot="plugin-row-icon"]')!.className,
      ).toContain("size-8");
      expect(header.querySelector('[data-slot="plugin-row-name"]')!.className).toContain(
        "text-sm",
      );
    });

    it("英文界面的社区/未审核徽章保持单行不换行", async () => {
      mocks.lang = "en";
      mocks.fetchPlugins.mockResolvedValue([]);
      mocks.fetchPluginMarket.mockResolvedValue([
        {
          id: "bark",
          name: "Bark",
          description: "Push to phone",
          version: "0.0.2",
          tier: "community",
          reviewed: false,
          platforms: {
            "darwin-arm64": { url: "https://x", sha256: "a", size: 1 },
          },
          installed: false,
          updateAvailable: false,
        },
      ]);
      render(<PluginsSettings />);
      fireEvent.click(screen.getByText("plugins.tab_discover"));
      const row = await screen.findByTestId("plugin-market-item-bark");
      const meta = row.querySelector('[data-slot="plugin-row-meta"]')!;
      expect(meta.className).toContain("flex-nowrap");
      expect(meta.className).not.toContain("grid");
      const tierBadges = row.querySelector('[data-testid="plugin-tier-badges"]')!;
      expect(tierBadges.className).toContain("flex-nowrap");
      expect(tierBadges.children).toHaveLength(2);
      expect(within(row).getByText("plugins.tier_community")).toBeTruthy();
      expect(within(row).getByText("plugins.tier_unreviewed")).toBeTruthy();
    });

    it("搜索命中的包按社区审核徽章展示，与发现列表口径一致", async () => {
      mocks.fetchPlugins.mockResolvedValue([]);
      mocks.fetchPluginMarket.mockResolvedValue([]);
      mocks.searchPluginMarket.mockResolvedValue([
        marketBundle({
          tier: "community",
          reviewed: true,
          plugins: [
            bundleMember("bili", {
              name: "B站评论",
              tier: "community",
              reviewed: true,
            }),
          ],
        }),
      ]);

      render(<PluginsSettings />);
      fireEvent.click(screen.getByText("plugins.tab_discover"));
      const input = await screen.findByPlaceholderText(
        "plugins.market_search_placeholder",
      );
      fireEvent.change(input, { target: { value: "bili" } });
      fireEvent.keyDown(input, { key: "Enter" });

      const card = await screen.findByTestId("plugin-bundle-item-starter");
      expect(within(card).getByText("plugins.tier_community")).toBeTruthy();
      expect(within(card).getByText("plugins.tier_reviewed")).toBeTruthy();
      expect(mocks.searchPluginMarket).toHaveBeenCalledWith("bili");
    });

    it("官方 / 社区发现包不提供移除来源入口；仅手动导入的包显示", async () => {
      const community = marketBundle({
        id: "community:pack",
        name: "社区包",
        tier: "community",
        reviewed: false,
        source: "https://example.com/registry.json",
      });
      const imported = marketBundle({
        id: "imported:starter",
        name: "导入的包",
        tier: "imported",
        imported: true,
        source: "https://example.com/bundle.json",
      });
      mocks.fetchPlugins.mockResolvedValue([]);
      mocks.fetchPluginMarket.mockResolvedValue([community, imported]);

      render(<PluginsSettings />);
      fireEvent.click(screen.getByText("plugins.tab_discover"));

      const communityCard = await screen.findByTestId(
        "plugin-bundle-item-community:pack",
      );
      fireEvent.click(communityCard);
      expect(
        within(communityCard).queryByText("plugins.bundle_remove_source"),
      ).toBeNull();

      const importedCard = await screen.findByTestId(
        "plugin-bundle-item-imported:starter",
      );
      fireEvent.click(importedCard);
      expect(
        within(importedCard).getByText("plugins.bundle_remove_source"),
      ).toBeTruthy();
    });

    it("成员来源拉取失败降级为占位行并显示原因，不影响同包其他成员", async () => {
      mocks.fetchPlugins.mockResolvedValue([]);
      mocks.fetchPluginMarket.mockResolvedValue([
        marketBundle({
          plugins: [
            bundleMember("broken", {}, {
              plugin: null,
              error: "registry 拉取超时",
            }),
            bundleMember("ok", { name: "正常成员" }),
          ],
        }),
      ]);

      render(<PluginsSettings />);
      fireEvent.click(screen.getByText("plugins.tab_discover"));
      fireEvent.click(await screen.findByTestId("plugin-bundle-item-starter"));

      const broken = await screen.findByTestId("bundle-member-broken");
      expect(within(broken).getByText("registry 拉取超时")).toBeTruthy();
      expect(
        within(broken).getByText("plugins.bundle_member_unavailable"),
      ).toBeTruthy();
      expect(within(broken).queryByText("plugins.market_install")).toBeNull();

      const ok = screen.getByTestId("bundle-member-ok");
      expect(within(ok).getByText("plugins.market_install")).toBeTruthy();
    });

    it("不兼容 / 无平台包 / 版本不足的成员分别显示对应原因，不给安装按钮", async () => {
      mocks.fetchPlugins.mockResolvedValue([]);
      mocks.fetchPluginMarket.mockResolvedValue([
        marketBundle({
          plugins: [
            bundleMember("incompat", {
              name: "不兼容成员",
              compatibility: { compatible: false, issues: [] },
            }),
            bundleMember("noplat", {
              name: "无平台成员",
              tier: "community",
              platforms: {},
            }),
            bundleMember("old", {
              name: "版本不足成员",
              version: "0.0.1",
            }, { minVersion: "9.0.0" }),
          ],
        }),
      ]);

      render(<PluginsSettings />);
      fireEvent.click(screen.getByText("plugins.tab_discover"));
      fireEvent.click(await screen.findByTestId("plugin-bundle-item-starter"));

      const incompat = await screen.findByTestId("bundle-member-incompat");
      expect(
        within(incompat).getByText("plugins.bundle_member_incompatible_desc"),
      ).toBeTruthy();
      expect(within(incompat).getByText("plugins.market_unavailable")).toBeTruthy();

      const noplat = screen.getByTestId("bundle-member-noplat");
      expect(
        within(noplat).getByText("plugins.bundle_member_not_installable_desc"),
      ).toBeTruthy();

      const old = screen.getByTestId("bundle-member-old");
      expect(
        within(old).getByText(
          "plugins.bundle_member_min_version(version=9.0.0)",
        ),
      ).toBeTruthy();
      expect(within(old).getByText("plugins.market_unavailable")).toBeTruthy();

      for (const row of [incompat, noplat, old]) {
        expect(within(row).queryByText("plugins.market_install")).toBeNull();
      }
    });

    it("混排展示：已装成员 / 缺失成员 / 版本不足成员按各自状态渲染", async () => {
      mocks.fetchPlugins.mockResolvedValue([
        plugin({
          id: "bili",
          name: "B站评论",
          version: "0.0.1",
          builtin: false,
          transport: "http",
        }),
      ]);
      mocks.fetchPluginMarket.mockResolvedValue([
        marketBundle({
          plugins: [
            bundleMember("bili", { name: "B站评论" }),
            bundleMember("missing", {}, { plugin: null }),
            bundleMember("youtube", { name: "YouTube 评论", version: "0.0.1" }, { minVersion: "9.0.0" }),
          ],
        }),
        marketItem({ id: "bark", name: "Bark 推送" }),
      ]);

      render(<PluginsSettings />);
      fireEvent.click(screen.getByText("plugins.tab_discover"));
      const card = await screen.findByTestId("plugin-bundle-item-starter");
      expect(within(card).getByText("开箱即用")).toBeTruthy();
      const bundleBadge = within(card).getByText("plugins.bundle_badge");
      expect(bundleBadge).toBeTruthy();
      // 「插件包」徽章带 Package 图标，与官方/社区/审核徽章的图标规格一致
      expect(bundleBadge.querySelector("svg")).toBeTruthy();
      expect(
        within(card).getByText("plugins.bundle_members_count(count=3)"),
      ).toBeTruthy();
      await waitFor(() =>
        expect(
          within(card).getByText(
            "plugins.bundle_installed_progress(done=1,total=3)",
          ),
        ).toBeTruthy(),
      );
      // 插件与插件包混排
      expect(screen.getByTestId("plugin-market-item-bark")).toBeTruthy();

      fireEvent.click(card);
      const biliRow = await screen.findByTestId("bundle-member-bili");
      expect(within(biliRow).getByText("plugins.market_installed")).toBeTruthy();
      expect(within(biliRow).getByText("v0.0.1")).toBeTruthy();

      const missingRow = screen.getByTestId("bundle-member-missing");
      expect(
        within(missingRow).getByText("plugins.bundle_member_unavailable"),
      ).toBeTruthy();
      expect(
        within(missingRow).getByText("plugins.bundle_member_missing_desc"),
      ).toBeTruthy();

      const youtubeRow = screen.getByTestId("bundle-member-youtube");
      expect(
        within(youtubeRow).getByText(
          "plugins.bundle_member_min_version(version=9.0.0)",
        ),
      ).toBeTruthy();
    });

    it("安装全部逐个调用安装接口；单成员失败不中断，其他成员照常安装", async () => {
      mocks.fetchPlugins.mockResolvedValue([]);
      const market = [
        marketBundle({
          plugins: [
            bundleMember("a", { name: "A插件", version: "1.0.0" }),
            bundleMember("b", { name: "B插件", version: "1.0.0" }),
            bundleMember("c", { name: "C插件", version: "1.0.0" }),
          ],
        }),
      ];
      mocks.fetchPluginMarket.mockResolvedValue(market);
      const installedList: PluginMeta[] = [];
      mocks.installFromMarket.mockImplementation(async (id: string) => {
        if (id === "a") throw new Error("下载失败");
        installedList.push(
          plugin({
            id,
            name: `${id.toUpperCase()}插件`,
            version: "1.0.0",
            builtin: false,
            transport: "http",
            enabled: false,
          }),
        );
        return [...installedList];
      });

      render(<PluginsSettings />);
      fireEvent.click(screen.getByText("plugins.tab_discover"));
      fireEvent.click(await screen.findByTestId("plugin-bundle-item-starter"));
      await screen.findByTestId("bundle-member-a");
      fireEvent.click(screen.getByText("plugins.bundle_install_all(count=3)"));

      await screen.findByText(
        "plugins.bundle_install_confirm_title(name=开箱即用,count=3)",
      );
      fireEvent.click(screen.getByText("actions.confirm"));

      await waitFor(() =>
        expect(
          mocks.installFromMarket.mock.calls.map((call) => call[0]),
        ).toEqual(["a", "b", "c"]),
      );
      await waitFor(() => {
        expect(
          screen.getByTestId("bundle-member-a").textContent,
        ).toContain("plugins.install_failed(reason=下载失败)");
        expect(
          within(screen.getByTestId("bundle-member-b")).getByText(
            "plugins.market_installed",
          ),
        ).toBeTruthy();
        expect(
          within(screen.getByTestId("bundle-member-c")).getByText(
            "plugins.market_installed",
          ),
        ).toBeTruthy();
      });
    });

    it("安装记录写入失败时中止后续成员安装并显示错误", async () => {
      mocks.fetchPlugins.mockResolvedValue([]);
      mocks.fetchPluginMarket.mockResolvedValue([
        marketBundle({
          plugins: [
            bundleMember("a", { name: "A 插件" }),
            bundleMember("b", { name: "B 插件" }),
          ],
        }),
      ]);
      mocks.addInstalledPluginBundle.mockRejectedValueOnce(new Error("保存失败"));

      render(<PluginsSettings />);
      fireEvent.click(screen.getByText("plugins.tab_discover"));
      fireEvent.click(await screen.findByTestId("plugin-bundle-item-starter"));
      fireEvent.click(
        await screen.findByText("plugins.bundle_install_all(count=2)"),
      );
      await screen.findByText(
        "plugins.bundle_install_confirm_title(name=开箱即用,count=2)",
      );
      fireEvent.click(screen.getByText("actions.confirm"));

      await waitFor(() =>
        expect(mocks.addInstalledPluginBundle).toHaveBeenCalledWith("starter"),
      );
      await waitFor(() =>
        expect(
          within(screen.getByTestId("plugin-bundle-item-starter")).getByText(
            "plugins.install_failed(reason=保存失败)",
          ),
        ).toBeTruthy(),
      );
      expect(mocks.installFromMarket).not.toHaveBeenCalled();
    });

    it("A 包安装中不影响 B 包的安装动作可用", async () => {
      mocks.fetchPlugins.mockResolvedValue([]);
      mocks.fetchPluginMarket.mockResolvedValue([
        marketBundle({ id: "pack-a", name: "A 包", plugins: [bundleMember("a", { name: "A 插件" })] }),
        marketBundle({ id: "pack-b", name: "B 包", plugins: [bundleMember("b", { name: "B 插件" })] }),
      ]);
      mocks.installFromMarket.mockImplementationOnce(() => new Promise(() => {}));

      render(<PluginsSettings />);
      fireEvent.click(screen.getByText("plugins.tab_discover"));
      fireEvent.click(await screen.findByTestId("plugin-bundle-item-pack-a"));
      const rowA = await screen.findByTestId("bundle-member-a");
      fireEvent.click(within(rowA).getByText("plugins.market_install"));
      fireEvent.click(await screen.findByText("actions.confirm"));
      await waitFor(() =>
        expect(mocks.installFromMarket).toHaveBeenCalledTimes(1),
      );

      fireEvent.click(
        await screen.findByTestId("plugin-bundle-item-pack-b"),
      );
      const rowB = await screen.findByTestId("bundle-member-b");
      const installB = within(rowB)
        .getByText("plugins.market_install")
        .closest("button");
      expect(installB?.disabled).toBe(false);
    });

    it("导入插件包成功后留在列表并自动原位展开成员", async () => {
      const imported = marketBundle({
        id: "imported:starter",
        name: "导入的包",
        tier: "imported",
        imported: true,
        source: "https://example.com/bundle.json",
        plugins: [bundleMember("bili", { name: "B站评论" })],
      });
      mocks.fetchPluginMarket
        .mockResolvedValueOnce([])
        .mockResolvedValue([imported]);
      mocks.importPluginBundle.mockResolvedValue(imported);

      render(<PluginsSettings />);
      fireEvent.click(screen.getByText("plugins.tab_discover"));
      await screen.findByText("plugins.market_empty");
      fireEvent.click(screen.getByText("plugins.bundle_import"));

      const input = await screen.findByPlaceholderText(
        "plugins.bundle_import_placeholder",
      );
      fireEvent.change(input, {
        target: { value: "https://example.com/bundle.json" },
      });
      fireEvent.click(screen.getByText("plugins.bundle_import_submit"));

      await waitFor(() =>
        expect(mocks.importPluginBundle).toHaveBeenCalledWith(
          "https://example.com/bundle.json",
        ),
      );
      await screen.findByTestId("bundle-member-bili");
      expect(screen.getAllByText("plugins.tier_imported").length).toBeGreaterThan(0);

      const card = await screen.findByTestId(
        "plugin-bundle-item-imported:starter",
      );
      expect(within(card).getByText("导入的包")).toBeTruthy();
      expect(within(card).getByText("plugins.bundle_remove_source")).toBeTruthy();
      expect(screen.queryByText("actions.close")).toBeNull();
    });

    it("导入失败保留弹窗并显示原因", async () => {
      mocks.importPluginBundle.mockRejectedValue(
        new ApiError("缺少 plugins 字段", 400),
      );

      render(<PluginsSettings />);
      fireEvent.click(screen.getByText("plugins.tab_discover"));
      await screen.findByText("plugins.market_empty");
      fireEvent.click(screen.getByText("plugins.bundle_import"));
      fireEvent.change(
        await screen.findByPlaceholderText(
          "plugins.bundle_import_placeholder",
        ),
        { target: { value: "https://example.com/bad.json" } },
      );
      fireEvent.click(screen.getByText("plugins.bundle_import_submit"));

      await screen.findByText(
        "plugins.bundle_import_failed(reason=缺少 plugins 字段)",
      );
      expect(screen.getByText("plugins.bundle_import_title")).toBeTruthy();
      expect(mocks.fetchPluginMarket).toHaveBeenCalledTimes(1);
    });

    it("导入的插件包移除来源需展开并二次确认，确认后卡片消失", async () => {
      const imported = marketBundle({
        id: "imported:starter",
        name: "导入的包",
        tier: "imported",
        imported: true,
        source: "https://example.com/bundle.json",
        plugins: [bundleMember("bili", { name: "B站评论" })],
      });
      mocks.fetchPluginMarket
        .mockResolvedValueOnce([imported])
        .mockResolvedValue([]);

      render(<PluginsSettings />);
      fireEvent.click(screen.getByText("plugins.tab_discover"));
      const card = await screen.findByTestId(
        "plugin-bundle-item-imported:starter",
      );
      fireEvent.click(card);
      fireEvent.click(
        await screen.findByText("plugins.bundle_remove_source"),
      );
      expect(
        await screen.findByText("plugins.bundle_remove_source_title"),
      ).toBeTruthy();
      expect(mocks.removeImportedPluginBundle).not.toHaveBeenCalled();
      fireEvent.click(
        await screen.findByText("plugins.bundle_remove_source_confirm"),
      );

      await waitFor(() =>
        expect(mocks.removeImportedPluginBundle).toHaveBeenCalledWith(
          "https://example.com/bundle.json",
        ),
      );
      await waitFor(() =>
        expect(
          screen.queryByTestId("plugin-bundle-item-imported:starter"),
        ).toBeNull(),
      );
    });

    it("导入包拉取失败卡片保留为不可用占位，详情里可移除", async () => {
      const failed = marketBundle({
        id: "imported:failed:abc",
        name: "https://bad.example/bundle.json",
        tier: "imported",
        imported: true,
        source: "https://bad.example/bundle.json",
        error: "插件包加载失败：404",
        plugins: [],
      });
      mocks.fetchPluginMarket.mockResolvedValue([failed]);

      render(<PluginsSettings />);
      fireEvent.click(screen.getByText("plugins.tab_discover"));
      const card = await screen.findByTestId(
        "plugin-bundle-item-imported:failed:abc",
      );
      expect(within(card).getByText("plugins.bundle_load_failed")).toBeTruthy();
      expect(within(card).getByText("插件包加载失败：404")).toBeTruthy();

      fireEvent.click(card);
      fireEvent.click(
        await screen.findByText("plugins.bundle_remove_source"),
      );
      fireEvent.click(
        await screen.findByText("plugins.bundle_remove_source_confirm"),
      );
      await waitFor(() =>
        expect(mocks.removeImportedPluginBundle).toHaveBeenCalledWith(
          "https://bad.example/bundle.json",
        ),
      );
    });

    it("点击插件包成员行打开现有插件详情弹窗，不弹包级弹框", async () => {
      mocks.fetchPlugins.mockResolvedValue([]);
      mocks.fetchPluginMarket.mockResolvedValue([
        marketBundle({ plugins: [bundleMember("bark", { name: "Bark 推送" })] }),
      ]);

      render(<PluginsSettings />);
      fireEvent.click(screen.getByText("plugins.tab_discover"));
      fireEvent.click(await screen.findByTestId("plugin-bundle-item-starter"));
      const row = await screen.findByTestId("bundle-member-bark");
      fireEvent.click(within(row).getByText("Bark 推送"));
      expect(await screen.findByText("plugins.detail_empty")).toBeTruthy();
    });

    it("插件包成员、2×2 叠图与详情弹窗都走市场图标代理，不再回落默认 Puzzle", async () => {
      mocks.fetchPlugins.mockResolvedValue([]);
      const iconUrl =
        "https://raw.githubusercontent.com/kue02/krss-plugins/main/plugins/bilicomments/icon.svg";
      mocks.fetchPluginMarket.mockResolvedValue([
        marketBundle({
          plugins: [
            bundleMember("bilicomments", {
              name: "B 站评论",
              icon: "icon.svg",
              iconUrl,
            }),
            bundleMember("githubavatar", {
              name: "GitHub 头像",
              icon: "icon.svg",
              iconUrl:
                "https://raw.githubusercontent.com/kue02/krss-plugins/main/plugins/githubavatar/icon.svg",
            }),
          ],
        }),
      ]);

      render(<PluginsSettings />);
      fireEvent.click(screen.getByText("plugins.tab_discover"));
      const card = await screen.findByTestId("plugin-bundle-item-starter");
      fireEvent.click(card);
      // 2×2 叠图 + 两个成员行：每个都应为市场图标代理的 <img>，而不是默认 Puzzle SVG
      await waitFor(() => {
        const srcs = Array.from(card.querySelectorAll("img")).map((img) =>
          img.getAttribute("src"),
        );
        expect(srcs).toContain("/api/plugins/market/icon/bilicomments");
        expect(srcs).toContain("/api/plugins/market/icon/githubavatar");
      });
      const row = await screen.findByTestId("bundle-member-bilicomments");
      expect(row.querySelectorAll("img").length).toBe(1);

      fireEvent.click(within(row).getByText("B 站评论"));
      const detailIcon = await screen.findByTestId("plugin-detail-icon");
      expect(detailIcon.querySelector("img")?.getAttribute("src")).toBe(
        "/api/plugins/market/icon/bilicomments",
      );
    });

    it("第三方来源成员图标带 source 参数，不与官方同 id 撞图", async () => {
      mocks.fetchPlugins.mockResolvedValue([]);
      const source = REGISTRY_B;
      const expected = `/api/plugins/market/icon/bilicomments?source=${encodeURIComponent(source)}`;
      mocks.fetchPluginMarket.mockResolvedValue([
        marketBundle({
          plugins: [
            bundleMember(
              "bilicomments",
              {
                name: "第三方 B 站评论",
                tier: "community",
                source,
                iconUrl: "https://example.com/krss-plugins/bili.svg",
              },
              {},
              source,
            ),
          ],
        }),
      ]);

      render(<PluginsSettings />);
      fireEvent.click(screen.getByText("plugins.tab_discover"));
      const card = await screen.findByTestId("plugin-bundle-item-starter");
      fireEvent.click(card);
      await waitFor(() => {
        const srcs = Array.from(card.querySelectorAll("img")).map((img) =>
          img.getAttribute("src"),
        );
        expect(srcs).toContain(expected);
      });

      const row = await screen.findByTestId("bundle-member-bilicomments");
      expect(row.querySelector("img")?.getAttribute("src")).toBe(expected);
      fireEvent.click(within(row).getByText("第三方 B 站评论"));
      const detailIcon = await screen.findByTestId("plugin-detail-icon");
      expect(detailIcon.querySelector("img")?.getAttribute("src")).toBe(expected);
    });

    it("全部已装但无安装记录时主按钮为添加到已安装，点击后写入记录", async () => {
      const installedPlugin = plugin({
        id: "bili",
        name: "B站评论",
        version: "0.0.1",
        builtin: false,
        transport: "http",
        enabled: true,
      });
      mocks.fetchPlugins.mockResolvedValue([installedPlugin]);
      const bundle = marketBundle({
        id: "combo",
        bundleInstalled: false,
        plugins: [bundleMember("bili", { name: "B站评论" })],
      });
      mocks.fetchPluginMarket
        .mockResolvedValueOnce([
          bundle,
          marketItem({
            id: "bili",
            name: "B站评论",
            installed: true,
            installedVersion: "0.0.1",
          }),
        ])
        .mockResolvedValue([
          { ...bundle, bundleInstalled: true },
          marketItem({
            id: "bili",
            name: "B站评论",
            installed: true,
            installedVersion: "0.0.1",
          }),
        ]);

      render(<PluginsSettings />);
      fireEvent.click(screen.getByText("plugins.tab_discover"));
      fireEvent.click(
        await screen.findByTestId("plugin-bundle-item-combo"),
      );
      fireEvent.click(
        await screen.findByText("plugins.bundle_add_installed"),
      );
      await waitFor(() =>
        expect(mocks.addInstalledPluginBundle).toHaveBeenCalledWith(
          "combo",
        ),
      );
      await waitFor(() =>
        expect(
          within(
            screen.getByTestId("plugin-bundle-item-combo"),
          ).getAllByText("plugins.bundle_all_installed").length,
        ).toBeGreaterThan(0),
      );
    });

    it("已安装页展示插件包区与下方插件区，展开后可选择仅移除插件包或连同成员卸载", async () => {
      mocks.fetchPlugins.mockResolvedValue([
        plugin({
          id: "bili",
          name: "B站评论",
          version: "0.0.1",
          builtin: false,
          transport: "http",
          enabled: true,
        }),
      ]);
      mocks.fetchPluginMarket.mockResolvedValue([
        marketBundle({
          id: "combo",
          name: "开箱即用",
          bundleInstalled: true,
          plugins: [bundleMember("bili", { name: "B站评论" })],
        }),
        marketItem({
          id: "bili",
          name: "B站评论",
          installed: true,
          installedVersion: "0.0.1",
        }),
      ]);
      mocks.removeInstalledPluginBundle.mockResolvedValue({
        plugins: [],
        failed: [],
      });

      render(<PluginsSettings />);
      expect(
        await screen.findByText("plugins.bundle_installed_section"),
      ).toBeTruthy();
      expect(screen.getByText("plugins.bundle_plugins_section")).toBeTruthy();
      const card = await screen.findByTestId(
        "plugin-bundle-item-combo",
      );
      expect(
        within(card).getAllByText("plugins.bundle_all_installed"),
      ).toHaveLength(1);
      fireEvent.click(card);
      expect(
        within(card).getAllByText("plugins.bundle_all_installed"),
      ).toHaveLength(1);
      fireEvent.click(
        await screen.findByText("plugins.bundle_uninstall"),
      );
      expect(
        await screen.findByText("plugins.bundle_uninstall_title(name=开箱即用)"),
      ).toBeTruthy();
      expect(screen.getByText("plugins.bundle_uninstall_keep")).toBeTruthy();
      expect(
        screen.getByText("plugins.bundle_uninstall_members(count=1)"),
      ).toBeTruthy();
      const keepConfirm = screen
        .getByText("plugins.bundle_uninstall_confirm_keep")
        .closest("button");
      expect(keepConfirm?.className).toContain("button--primary");
      expect(keepConfirm?.className).not.toContain("button--danger");
      fireEvent.click(
        screen.getByText("plugins.bundle_uninstall_confirm_keep"),
      );
      await waitFor(() =>
        expect(mocks.removeInstalledPluginBundle).toHaveBeenCalledWith(
          "combo",
          false,
        ),
      );
    });

    it("连同成员卸载：确认弹窗勾选成员后按 members=true 移除", async () => {
      mocks.fetchPlugins.mockResolvedValue([
        plugin({
          id: "bili",
          name: "B站评论",
          version: "0.0.1",
          builtin: false,
          transport: "http",
          enabled: true,
        }),
      ]);
      mocks.fetchPluginMarket.mockResolvedValue([
        marketBundle({
          id: "combo",
          name: "开箱即用",
          bundleInstalled: true,
          plugins: [bundleMember("bili", { name: "B站评论" })],
        }),
      ]);
      mocks.removeInstalledPluginBundle.mockResolvedValue({
        plugins: [],
        failed: [],
      });

      render(<PluginsSettings />);
      const card = await screen.findByTestId(
        "plugin-bundle-item-combo",
      );
      fireEvent.click(card);
      fireEvent.click(
        await screen.findByText("plugins.bundle_uninstall"),
      );
      fireEvent.click(
        await screen.findByText("plugins.bundle_uninstall_members(count=1)"),
      );
      const memberConfirm = screen
        .getByText("plugins.bundle_uninstall_confirm_members")
        .closest("button");
      expect(memberConfirm?.className).toContain("button--danger");
      fireEvent.click(
        screen.getByText("plugins.bundle_uninstall_confirm_members"),
      );
      await waitFor(() =>
        expect(mocks.removeInstalledPluginBundle).toHaveBeenCalledWith(
          "combo",
          true,
        ),
      );
    });
  });
});

describe("设置 → 插件 · 依赖与诊断（宿主能力补齐）", () => {
  it("有依赖时展开区显示依赖区块，必选未满足在头部给警示行；无依赖整块不渲染", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      plugin({
        id: "demo",
        name: "Demo 插件",
        enabled: false,
        dependencies: [
          {
            id: "core",
            name: "Core",
            minVersion: "1.2.0",
            installed: true,
            enabled: true,
            version: "1.2.0",
            satisfied: true,
            code: "ok",
          },
          {
            id: "off",
            name: "Off",
            installed: true,
            enabled: false,
            version: "1.0.0",
            satisfied: false,
            code: "disabled",
          },
          {
            id: "opt-missing",
            optional: true,
            installed: false,
            enabled: false,
            satisfied: true,
            code: "missing",
          },
        ],
      }),
      plugin({ id: "plain", name: "Plain 插件", enabled: true }),
    ]);

    render(<PluginsSettings />);
    const demoCard = await screen.findByTestId("plugin-item-demo");
    // 折叠时正文保留在 DOM（hidden）里，但不可见
    expect(
      demoCard.querySelector('[data-slot="plugin-group-body"]')?.hasAttribute("hidden"),
    ).toBe(true);
    expect(
      within(demoCard).getByTestId("plugin-missing-deps-demo").textContent,
    ).toContain("plugins.dep_missing_header(names=Off)");
    expect(screen.queryByTestId("plugin-missing-deps-plain")).toBeNull();
    expect(screen.queryByTestId("plugin-deps-plain")).toBeNull();

    fireEvent.click(within(demoCard).getByTestId("plugin-group-toggle-demo"));
    const deps = await within(demoCard).findByTestId("plugin-deps-demo");
    expect(within(deps).getByText("plugins.dep_title")).toBeTruthy();
    expect(within(deps).getByTestId("plugin-dependency-core").textContent).toContain(
      "plugins.dep_ok",
    );
    expect(within(deps).getByTestId("plugin-dependency-core").textContent).toContain("≥ v1.2.0");
    const offRow = within(deps).getByTestId("plugin-dependency-off");
    expect(offRow.getAttribute("data-dep-code")).toBe("disabled");
    expect(offRow.textContent).toContain("plugins.dep_disabled");
    // 行整体保持常规前景色，仅图标与状态文案用 destructive（设计文档口径）
    expect(offRow.className).not.toContain("text-destructive");
    expect(within(offRow).getByText("plugins.dep_disabled").className).toContain(
      "text-destructive",
    );
    const optRow = within(deps).getByTestId("plugin-dependency-opt-missing");
    expect(optRow.textContent).toContain("plugins.dep_optional");
    expect(optRow.textContent).toContain("plugins.dep_missing");
  });

  it("诊断按钮打开弹窗并拉取诊断：显示概览/权限/依赖/日志，关闭后再次打开重新拉取", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      plugin({ id: "demo", name: "Demo 插件", version: "1.0.0", enabled: true }),
    ]);
    mocks.fetchPluginDiagnostics.mockResolvedValue({
      generatedAt: "2026-12-30T00:00:00Z",
      hostVersion: "1.5.0",
      sdkVersion: "0.1.7",
      plugin: {
        id: "demo",
        name: "Demo 插件",
        version: "1.0.0",
        sdkVersion: "0.1.7",
        builtin: true,
        enabled: true,
        transport: "builtin",
        tier: "builtin",
        reviewed: false,
      },
      runtime: { running: true, restarts: 0, crashed: false },
      compatibility: { compatible: true },
      permissions: {
        declared: ["data"],
        granted: ["data"],
        missing: [],
        unknown: [],
        hostsDeclared: [],
        hostsGranted: [],
        hostsMissing: [],
      },
      replaces: {
        declared: ["entry.detail.footer"],
        granted: ["entry.detail.footer"],
        unknown: ["legacy-unknown"],
      },
      dependencies: [
        {
          id: "core",
          name: "Core",
          installed: true,
          enabled: true,
          satisfied: true,
          code: "ok",
        },
      ],
      storage: { installSizeBytes: 0, dataDirBytes: 2048 },
      lifecycleVersion: "1.0.0",
      logTail: "boom log line",
      logTruncated: true,
    });

    render(<PluginsSettings />);
    const button = await screen.findByTestId("plugin-diagnostics-button-demo");
    fireEvent.click(button);
    await waitFor(() => expect(mocks.fetchPluginDiagnostics).toHaveBeenCalledWith("demo"));
    expect(await screen.findByTestId("plugin-diagnostics-content")).toBeTruthy();
    expect(screen.getByText("plugins.diag_title(name=Demo 插件)")).toBeTruthy();
    expect(screen.getByText("plugins.diag_overview")).toBeTruthy();
    expect(screen.getByText("plugins.diag_permissions")).toBeTruthy();
    expect(screen.getByText("plugins.diag_dependencies")).toBeTruthy();
    expect(screen.getByText("boom log line")).toBeTruthy();
    expect(screen.getByText("plugins.diag_logs_truncated")).toBeTruthy();
    expect(screen.getByText("plugins.dep_ok")).toBeTruthy();
    // 内置插件来源不重复显示「内置 · 内置」；安装占用显示「随宿主」而非 0 B。
    const sourceRow = screen.getByText("plugins.diag_source").closest("div");
    expect(sourceRow?.textContent).toBe(
      "plugins.diag_sourceplugins.diag_transport_builtin",
    );
    const installRow = screen.getByText("plugins.diag_install_size").closest("div");
    expect(installRow?.textContent).toContain("plugins.diag_bundled");
    expect(installRow?.textContent).not.toContain("0 B");
    // 插件声明 SDK 与宿主 SDK 分开展示。
    expect(screen.getByText("plugins.diag_plugin_sdk_version")).toBeTruthy();
    expect(screen.getByText("plugins.diag_sdk_version")).toBeTruthy();
    // 接管的宿主能力（含未知项）也展示出来。
    expect(screen.getByText("entry.detail.footer")).toBeTruthy();
    expect(screen.getByText(/legacy-unknown/)).toBeTruthy();
  });

  it("外部本地插件来源显示「本地」而非空占位；3 个以上缺失依赖汇总为「等 N 个」", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      plugin({
        id: "ext-local",
        name: "本地插件",
        builtin: false,
        transport: "http",
        enabled: false,
        dependencies: [
          { id: "a", name: "A", installed: false, enabled: false, satisfied: false, code: "missing" },
          { id: "b", name: "B", installed: false, enabled: false, satisfied: false, code: "missing" },
          { id: "c", name: "C", installed: false, enabled: false, satisfied: false, code: "missing" },
        ],
      }),
    ]);
    mocks.fetchPluginDiagnostics.mockResolvedValue({
      generatedAt: "2026-12-30T00:00:00Z",
      hostVersion: "1.5.0",
      sdkVersion: "0.1.7",
      plugin: {
        id: "ext-local",
        name: "本地插件",
        version: "0.2.0",
        builtin: false,
        enabled: false,
        transport: "http",
        tier: "local",
        reviewed: false,
      },
      runtime: { running: false, restarts: 0, crashed: false },
      compatibility: { compatible: true },
      permissions: {
        declared: [],
        granted: [],
        missing: [],
        unknown: [],
        hostsDeclared: [],
        hostsGranted: [],
        hostsMissing: [],
      },
      replaces: { declared: [], granted: [], unknown: [] },
      dependencies: [],
      storage: { installSizeBytes: 470, dataDirBytes: 0 },
      logTail: "",
      logTruncated: false,
    });

    render(<PluginsSettings />);
    const card = await screen.findByTestId("plugin-item-ext-local");
    expect(
      within(card).getByTestId("plugin-missing-deps-ext-local").textContent,
    ).toBe("plugins.dep_missing_header_more(names=Aplugins.dep_list_sepB,count=1)");
    fireEvent.click(within(card).getByTestId("plugin-diagnostics-button-ext-local"));
    expect(await screen.findByTestId("plugin-diagnostics-content")).toBeTruthy();
    const sourceRow = screen.getByText("plugins.diag_source").closest("div");
    expect(sourceRow?.textContent).toBe("plugins.diag_sourceplugins.tier_local");
  });

  it("诊断加载失败显示错误与重试按钮，重试成功后展示内容", async () => {
    mocks.fetchPlugins.mockResolvedValue([plugin({ id: "demo", name: "Demo 插件" })]);
    mocks.fetchPluginDiagnostics
      .mockRejectedValueOnce(new Error("boom"))
      .mockResolvedValueOnce({
        generatedAt: "2026-12-30T00:00:00Z",
        hostVersion: "1.5.0",
        sdkVersion: "0.1.7",
        plugin: {
          id: "demo",
          name: "Demo 插件",
          version: "0.1.0",
          builtin: true,
          enabled: false,
          transport: "builtin",
          reviewed: false,
        },
        runtime: { running: false, restarts: 0, crashed: false },
        compatibility: { compatible: true },
        permissions: {
          declared: [],
          granted: [],
          missing: [],
          unknown: [],
          hostsDeclared: [],
          hostsGranted: [],
          hostsMissing: [],
        },
        replaces: { declared: [], granted: [], unknown: [] },
        dependencies: [],
        storage: { installSizeBytes: 0, dataDirBytes: 0 },
        logTail: "",
        logTruncated: false,
      });

    render(<PluginsSettings />);
    fireEvent.click(await screen.findByTestId("plugin-diagnostics-button-demo"));
    const alert = await screen.findByRole("alert");
    expect(alert.textContent).toContain("plugins.diag_load_failed");
    fireEvent.click(screen.getByText("plugins.diag_retry"));
    await waitFor(() => expect(mocks.fetchPluginDiagnostics).toHaveBeenCalledTimes(2));
    expect(await screen.findByTestId("plugin-diagnostics-content")).toBeTruthy();
    expect(screen.getByText("plugins.diag_logs_empty")).toBeTruthy();
    expect(screen.getByText("plugins.diag_perm_none")).toBeTruthy();
  });
});

describe("设置 → 插件 · 诊断弹窗竞态与复制下载", () => {
  function diagFor(id: string, hostVersion: string) {
    return {
      generatedAt: "2026-12-30T00:00:00Z",
      hostVersion,
      sdkVersion: "0.1.7",
      plugin: {
        id,
        name: id.toUpperCase(),
        version: "0.1.0",
        sdkVersion: "0.1.5",
        builtin: false,
        enabled: true,
        transport: "http",
        tier: "external",
        source: "local",
        reviewed: false,
      },
      runtime: { running: true, restarts: 0, crashed: false },
      compatibility: { compatible: true },
      permissions: {
        declared: [],
        granted: [],
        missing: [],
        unknown: [],
        hostsDeclared: [],
        hostsGranted: [],
        hostsMissing: [],
      },
      replaces: { declared: [], granted: [], unknown: [] },
      dependencies: [],
      storage: { installSizeBytes: 100, dataDirBytes: 0 },
      logTail: "",
      logTruncated: false,
    };
  }

  it("快速切换插件时丢弃晚到的旧响应（标题 B、内容不变成 A）", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      plugin({ id: "pa", name: "A 插件" }),
      plugin({ id: "pb", name: "B 插件" }),
    ]);
    let resolveA!: (v: unknown) => void;
    let resolveB!: (v: unknown) => void;
    mocks.fetchPluginDiagnostics.mockImplementation((id: string) =>
      id === "pa"
        ? new Promise((r) => (resolveA = r))
        : new Promise((r) => (resolveB = r)),
    );
    render(<PluginsSettings />);
    fireEvent.click(await screen.findByTestId("plugin-diagnostics-button-pa"));
    await waitFor(() => expect(mocks.fetchPluginDiagnostics).toHaveBeenCalledWith("pa"));
    fireEvent.click(screen.getByTestId("plugin-diagnostics-button-pb"));
    await waitFor(() => expect(mocks.fetchPluginDiagnostics).toHaveBeenCalledWith("pb"));

    resolveB(diagFor("pb", "2.0.0"));
    expect(await screen.findByText("2.0.0")).toBeTruthy();
    resolveA(diagFor("pa", "1.0.0"));
    await new Promise((r) => setTimeout(r, 20));
    expect(screen.getByText("2.0.0")).toBeTruthy();
    expect(screen.queryByText("1.0.0")).toBeNull();
  });

  it("复制诊断走剪贴板并显示已复制；下载 JSON 触发文件下载", async () => {
    mocks.fetchPlugins.mockResolvedValue([plugin({ id: "demo", name: "Demo 插件" })]);
    mocks.fetchPluginDiagnostics.mockResolvedValue(diagFor("demo", "1.5.0"));
    const writeText = vi.fn().mockResolvedValue(undefined);
    Object.defineProperty(navigator, "clipboard", { value: { writeText }, configurable: true });
    const createObjectURL = vi.fn(() => "blob:diag");
    const revokeObjectURL = vi.fn();
    Object.defineProperty(URL, "createObjectURL", { value: createObjectURL, configurable: true });
    Object.defineProperty(URL, "revokeObjectURL", { value: revokeObjectURL, configurable: true });
    const downloads: string[] = [];
    const click = vi
      .spyOn(HTMLAnchorElement.prototype, "click")
      .mockImplementation(function (this: HTMLAnchorElement) {
        downloads.push(this.download);
      });

    render(<PluginsSettings />);
    fireEvent.click(await screen.findByTestId("plugin-diagnostics-button-demo"));
    expect(await screen.findByTestId("plugin-diagnostics-content")).toBeTruthy();
    fireEvent.click(screen.getByText("plugins.diag_copy"));
    await waitFor(() => expect(writeText).toHaveBeenCalledTimes(1));
    const copiedText = String(writeText.mock.calls[0]?.[0] ?? "");
    expect(copiedText).toContain('"hostVersion": "1.5.0"');
    await waitFor(() => expect(screen.getByText("plugins.diag_copied")).toBeTruthy());

    fireEvent.click(screen.getByText("plugins.diag_download"));
    expect(createObjectURL).toHaveBeenCalledTimes(1);
    expect(downloads).toEqual(["krss-plugin-demo-diagnostics.json"]);
    click.mockRestore();
  });

  it("未声明 credentials 权限的外部旧插件不显示站点凭证区、不请求凭证接口，其它设置照常渲染", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      plugin({
        id: "githubavatar",
        name: "GitHub 头像",
        builtin: false,
        transport: "http",
        enabled: true,
        permissions: ["network"],
        credentialSites: ["github.com"],
        sections: [
          {
            id: "basic",
            title: "基本",
            fields: [{ key: "token", label: "令牌", type: "text" }],
          },
        ],
      }),
    ]);
    render(<PluginsSettings />);
    await screen.findByTestId("plugin-item-githubavatar");
    fireEvent.click(screen.getByTestId("plugin-group-toggle-githubavatar"));
    expect(screen.queryByText("plugins.credential_title")).toBeNull();
    expect(mocks.fetchPluginCredentials).not.toHaveBeenCalled();
    expect(screen.getByText("令牌")).toBeTruthy();
  });

  it("声明 credentials 权限的旧插件仍显示站点凭证区并加载凭证", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      plugin({
        id: "legacy-cred",
        name: "旧凭证插件",
        builtin: false,
        transport: "http",
        enabled: true,
        permissions: ["network", "credentials"],
        credentialSites: ["bilibili"],
      }),
    ]);
    render(<PluginsSettings />);
    await screen.findByTestId("plugin-item-legacy-cred");
    fireEvent.click(screen.getByTestId("plugin-group-toggle-legacy-cred"));
    expect(await screen.findByText("plugins.credential_title")).toBeTruthy();
    await waitFor(() => expect(mocks.fetchPluginCredentials).toHaveBeenCalledWith("legacy-cred"));
  });

  it("内置插件即使未写 credentials 权限也显示站点凭证区（与后端 requireCredentialAccess 同口径）", async () => {
    mocks.fetchPlugins.mockResolvedValue([
      plugin({
        id: "builtin-cred",
        name: "内置凭证插件",
        builtin: true,
        transport: "builtin",
        enabled: true,
        permissions: ["network"],
        credentialSites: ["bilibili"],
      }),
    ]);
    render(<PluginsSettings />);
    await screen.findByTestId("plugin-item-builtin-cred");
    fireEvent.click(screen.getByTestId("plugin-group-toggle-builtin-cred"));
    expect(await screen.findByText("plugins.credential_title")).toBeTruthy();
    await waitFor(() => expect(mocks.fetchPluginCredentials).toHaveBeenCalledWith("builtin-cred"));
  });

  it("旧凭证插件读取凭证失败时显示明确错误，而不是静默空表单", async () => {
    mocks.fetchPluginCredentials.mockRejectedValueOnce(new Error("插件没有声明 credentials 权限"));
    mocks.fetchPlugins.mockResolvedValue([
      plugin({
        id: "legacy-denied",
        name: "旧凭证插件",
        builtin: false,
        transport: "http",
        enabled: true,
        permissions: ["network", "credentials"],
        credentialSites: ["bilibili"],
      }),
    ]);
    render(<PluginsSettings />);
    await screen.findByTestId("plugin-item-legacy-denied");
    fireEvent.click(screen.getByTestId("plugin-group-toggle-legacy-denied"));
    const alert = await screen.findByRole("alert");
    expect(alert.textContent).toContain("插件没有声明 credentials 权限");
  });
});
