import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { PluginGrantsPanel } from "./PluginGrantsPanel";
import { resetPluginAreas } from "./useAreas";
import type { PluginGrants, PluginGrantsInput } from "./grants";

const mocks = vi.hoisted(() => ({
  fetchPluginGrants: vi.fn(),
  savePluginGrants: vi.fn(),
  fetchPluginAreas: vi.fn(),
  showToast: vi.fn(),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key, i18n: { language: "zh" } }),
}));

vi.mock("@/stores/toast-store", () => ({ showToast: mocks.showToast }));

vi.mock("./api", async (importOriginal) => ({
  ...(await importOriginal<typeof import("./api")>()),
  fetchPluginGrants: mocks.fetchPluginGrants,
  savePluginGrants: mocks.savePluginGrants,
  fetchPluginAreas: mocks.fetchPluginAreas,
}));

const GRANTS: PluginGrants = {
  pluginId: "feed-health",
  builtin: false,
  capabilities: ["feeds:read", "network"],
  declared: ["feeds:read", "network"],
  granted: ["feeds:read"],
  hostsDeclared: ["example.com"],
  hostsGranted: ["example.com"],
  unknownCapabilities: ["mystery:cap"],
  replacesDeclared: ["core.readability"],
  replacesGranted: [],
  unknownReplaces: [],
  replacesConflicts: {},
  consentRequired: true,
  descriptions: {
    "feeds:read": { zh: "读取订阅列表", en: "Read feed list" },
  },
  capabilityEntries: [
    { value: "feeds:read", granted: true, source: "user", description: { zh: "读取订阅列表", en: "Read feed list" } },
    { value: "network", granted: false, source: null },
    { value: "mystery:cap", granted: false, source: null, unknown: true },
  ],
  hostEntries: [{ value: "example.com", granted: true, source: "migration" }],
  replaceEntries: [{ value: "core.readability", granted: false, source: null }],
};

function echo(input: PluginGrantsInput): PluginGrants {
  const patch = (entries: PluginGrants["capabilityEntries"], values: string[]) =>
    entries.map((entry) => ({
      ...entry,
      granted: entry.unknown ? false : values.includes(entry.value),
      source: values.includes(entry.value) ? ("user" as const) : null,
    }));
  return {
    ...GRANTS,
    capabilityEntries: patch(GRANTS.capabilityEntries, input.capabilities),
    hostEntries: patch(GRANTS.hostEntries, input.hosts),
    replaceEntries: patch(GRANTS.replaceEntries, input.replaces),
  };
}

/** 面板不依赖 QueryClientProvider：宿主插件页的既有单测都没包它 */
function setup() {
  return render(<PluginGrantsPanel pluginId="feed-health" />);
}

/** 开关顺序 = 能力组（声明顺序）→ 域名组（声明顺序） */
const switches = () => screen.getAllByRole("switch");

function switchAt(index: number): HTMLInputElement {
  const item = switches()[index];
  if (!item) throw new Error(`没有第 ${index} 个开关`);
  return item as HTMLInputElement;
}

async function openPanel() {
  const trigger = await screen.findByRole("button", { name: "plugin_grants.title" });
  fireEvent.click(trigger);
}

beforeEach(() => {
  vi.clearAllMocks();
  resetPluginAreas();
  mocks.fetchPluginAreas.mockResolvedValue({ areas: [], dictionaries: {}, capabilities: [] });
  mocks.fetchPluginGrants.mockResolvedValue(GRANTS);
  mocks.savePluginGrants.mockImplementation(async (_id: string, input: PluginGrantsInput) =>
    echo(input),
  );
});

afterEach(cleanup);

describe("PluginGrantsPanel", () => {
  it("默认折起：标题与摘要可见，未展开前面板处于关闭态", async () => {
    setup();
    const trigger = await screen.findByRole("button", { name: "plugin_grants.title" });
    expect(trigger.getAttribute("aria-expanded")).toBe("false");
    // 摘要：已授权 2 / 共 5（能力 3 + 域名 1 + 替换设施 1）
    await waitFor(() =>
      expect(screen.getByText("plugin_grants.summary")).toBeTruthy(),
    );
    const panel = document.querySelector('[data-slot="disclosure-content"]');
    expect(panel?.getAttribute("data-expanded")).toBeNull();
  });

  it("展开后：每条单行展示说明 + 原始词 + 开关；来源收进 tooltip", async () => {
    setup();
    await openPanel();

    await waitFor(() => expect(screen.getAllByText("feeds:read").length).toBeGreaterThan(0));
    expect(screen.getAllByText("network").length).toBeGreaterThan(0);
    // 域名行只渲染一次域名（不重复成「example.com example.com」）
    expect(screen.getAllByText("example.com")).toHaveLength(1);
    expect(screen.getByText("plugin_grants.capabilities")).toBeTruthy();
    expect(screen.getByText("plugin_grants.hosts")).toBeTruthy();

    // 已授权 = true，未授权 = false；未知行同样在列表里但开关禁用（见下一条）
    expect(switches()).toHaveLength(5);
    expect(switches().map((item) => (item as HTMLInputElement).checked)).toEqual([
      true,
      false,
      false,
      true,
      false,
    ]);
    expect(screen.getByText("plugin_grants.replaces")).toBeTruthy();

    // 人话说明优先取后端下发的中文说明；原始词作为次级小字
    expect(screen.getByText("读取订阅列表")).toBeTruthy();
    // 来源 tooltip 的可聚焦行带 aria-label：手动授权 / 播种 / 未授权
    expect(screen.getByLabelText("plugin_grants.source.user")).toBeTruthy();
    expect(screen.getByLabelText("plugin_grants.source.migration")).toBeTruthy();
    expect(screen.getAllByLabelText("plugin_grants.ungranted").length).toBeGreaterThan(0);
  });

  it("未知能力词单独成行：标「未知能力」且开关禁用", async () => {
    setup();
    await openPanel();

    await waitFor(() => expect(screen.getByText("plugin_grants.unknown")).toBeTruthy());
    const unknownSwitch = switches()[2];
    expect(unknownSwitch?.hasAttribute("disabled") || unknownSwitch?.getAttribute("aria-disabled") === "true").toBe(true);
  });

  it("切换开关 ⇒ PUT 整份替换（只带已授权的词 / 域名），成功后重新拉 areas 贡献表", async () => {
    setup();
    await openPanel();
    await waitFor(() => expect(screen.getAllByText("network").length).toBeGreaterThan(0));

    fireEvent.click(switchAt(1));

    await waitFor(() =>
      expect(mocks.savePluginGrants).toHaveBeenCalledWith("feed-health", {
        capabilities: ["feeds:read", "network"],
        hosts: ["example.com"],
        replaces: [],
      }),
    );
    await waitFor(() => expect(mocks.fetchPluginAreas).toHaveBeenCalled());
  });

  it("替换设施开关：勾选后 PUT 带上 replaces；多插件声明同一目标时标冲突", async () => {
    mocks.fetchPluginGrants.mockResolvedValue({
      ...GRANTS,
      replacesConflicts: { "core.readability": ["feed-health", "reader-b"] },
    });
    setup();
    await openPanel();
    await waitFor(() => expect(screen.getByText("plugin_grants.replaces")).toBeTruthy());
    expect(screen.getByText("plugin_grants.replace_conflict")).toBeTruthy();

    fireEvent.click(switchAt(4));

    await waitFor(() =>
      expect(mocks.savePluginGrants).toHaveBeenCalledWith("feed-health", {
        capabilities: ["feeds:read"],
        hosts: ["example.com"],
        replaces: ["core.readability"],
      }),
    );
  });

  it("撤销已授权的能力词：PUT 只带剩余开着的词", async () => {
    setup();
    await openPanel();
    await waitFor(() => expect(screen.getAllByText("feeds:read").length).toBeGreaterThan(0));

    fireEvent.click(switchAt(0));

    await waitFor(() =>
      expect(mocks.savePluginGrants).toHaveBeenCalledWith("feed-health", {
        capabilities: [],
        hosts: ["example.com"],
        replaces: [],
      }),
    );
  });

  it("撤销已授权的域名：PUT 不带该主机", async () => {
    setup();
    await openPanel();
    await waitFor(() => expect(screen.getAllByText("example.com").length).toBeGreaterThan(0));

    fireEvent.click(switchAt(3));

    await waitFor(() =>
      expect(mocks.savePluginGrants).toHaveBeenCalledWith("feed-health", {
        capabilities: ["feeds:read"],
        hosts: [],
        replaces: [],
      }),
    );
  });

  it("撤销已授权的替换设施：PUT 不带 replaces", async () => {
    mocks.fetchPluginGrants.mockResolvedValue({
      ...GRANTS,
      replaceEntries: [{ value: "core.readability", granted: true, source: "user" }],
    });
    setup();
    await openPanel();
    await waitFor(() => expect(screen.getByText("plugin_grants.replaces")).toBeTruthy());

    fireEvent.click(switchAt(4));

    await waitFor(() =>
      expect(mocks.savePluginGrants).toHaveBeenCalledWith("feed-health", {
        capabilities: ["feeds:read"],
        hosts: ["example.com"],
        replaces: [],
      }),
    );
  });

  it("通配主机 * 带一句人话说明", async () => {
    mocks.fetchPluginGrants.mockResolvedValue({
      ...GRANTS,
      hostEntries: [{ value: "*", granted: false, source: null }],
    });
    setup();
    await openPanel();

    await waitFor(() => expect(screen.getAllByText("*").length).toBeGreaterThan(0));
    expect(screen.getByText("plugin_grants.wildcard_host")).toBeTruthy();
  });

  it("保存失败（后端 400）⇒ 提示后端原文，开关回滚", async () => {
    setup();
    await openPanel();
    await waitFor(() => expect(screen.getAllByText("network").length).toBeGreaterThan(0));
    mocks.savePluginGrants.mockRejectedValue(new Error("只能授予声明里有的能力词"));

    fireEvent.click(switchAt(1));

    await waitFor(() =>
      expect(mocks.showToast).toHaveBeenCalledWith(
        "plugin_grants.save_failed：只能授予声明里有的能力词",
      ),
    );
    await waitFor(() => expect(switchAt(1).checked).toBe(false));
  });

  it("读不到授权（老后端没这个接口）⇒ 整块不渲染，不给用户一组点不动的开关", async () => {
    mocks.fetchPluginGrants.mockRejectedValue(new Error("404"));
    const { container } = setup();

    await waitFor(() => expect(mocks.fetchPluginGrants).toHaveBeenCalled());
    await waitFor(() => expect(container.querySelector('[data-slot="plugin-grants"]')).toBeNull());
    expect(screen.queryByRole("switch")).toBeNull();
  });

  it("内置插件（后端不逐条授权）⇒ 开关全部禁用", async () => {
    mocks.fetchPluginGrants.mockResolvedValue({ ...GRANTS, builtin: true });
    setup();
    await openPanel();

    await waitFor(() => expect(screen.getByText("plugin_grants.builtin")).toBeTruthy());
    expect(switches().every((item) => item.hasAttribute("disabled") || item.getAttribute("aria-disabled") === "true")).toBe(true);
  });

  it("插件什么都没声明 ⇒ 只说「没有可授权的项」，不画空组", async () => {
    mocks.fetchPluginGrants.mockResolvedValue({
      ...GRANTS,
      capabilityEntries: [],
      hostEntries: [],
      replaceEntries: [],
      replacesDeclared: [],
      replacesGranted: [],
      unknownReplaces: [],
    });
    setup();
    await openPanel();

    await waitFor(() => expect(screen.getByText("plugin_grants.empty")).toBeTruthy());
    expect(screen.queryByRole("switch")).toBeNull();
  });
});
