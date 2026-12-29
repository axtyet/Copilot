import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { SyncSourcePluginSection } from "./SyncSourcePluginSection";
import { notifySyncSourceManagedChanged } from "./syncSourceEvents";
import type { PluginMeta, PluginProvider } from "./types";

const mocks = vi.hoisted(() => ({
  fetchProviders: vi.fn(),
  selectProvider: vi.fn(),
  fetchSyncSourceStatus: vi.fn(),
  fetchSyncSourceManagedCounts: vi.fn(),
  convertAllSyncSourceFeedsToLocal: vi.fn(),
  showToast: vi.fn(),
  invalidateQueries: vi.fn(),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string, params?: Record<string, string | number>) => {
      if (!params) return key;
      if (typeof params.plugin === "string") return `${key}:${params.plugin}`;
      if (typeof params.count === "number") return `${key}:${params.count}`;
      return key;
    },
    i18n: { language: "zh" },
  }),
}));
vi.mock("@/stores/toast-store", () => ({ showToast: mocks.showToast }));
vi.mock("./api", async (importOriginal) => ({
  ...(await importOriginal<typeof import("./api")>()),
  fetchProviders: mocks.fetchProviders,
  selectProvider: mocks.selectProvider,
  fetchSyncSourceStatus: mocks.fetchSyncSourceStatus,
  fetchSyncSourceManagedCounts: mocks.fetchSyncSourceManagedCounts,
  convertAllSyncSourceFeedsToLocal: mocks.convertAllSyncSourceFeedsToLocal,
}));
vi.mock("@/lib/queryClient", () => ({
  queryClient: {
    invalidateQueries: mocks.invalidateQueries,
  },
}));

function plugin(over: Partial<PluginMeta> = {}): PluginMeta {
  return {
    id: "miniflux",
    name: "Miniflux",
    description: "",
    version: "0.1.0",
    builtin: false,
    transport: "http",
    enabled: true,
    icon: "miniflux",
    actions: [],
    sections: [],
    ...over,
  };
}

function provider(over: Partial<PluginProvider>): PluginProvider {
  return {
    kind: "sync.source",
    pluginId: "miniflux",
    id: "default",
    label: "Miniflux",
    order: 0,
    selected: false,
    ...over,
  };
}

const activeStatus = {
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
};

afterEach(() => {
  cleanup();
  vi.clearAllMocks();
});

beforeEach(() => {
  mocks.fetchProviders.mockResolvedValue([]);
  mocks.selectProvider.mockResolvedValue(undefined);
  mocks.fetchSyncSourceStatus.mockResolvedValue({ ...activeStatus });
  mocks.fetchSyncSourceManagedCounts.mockResolvedValue({});
  mocks.convertAllSyncSourceFeedsToLocal.mockResolvedValue({
    pluginId: "miniflux",
    converted: 0,
    feedIds: [],
  });
  mocks.invalidateQueries.mockResolvedValue(undefined);
});

describe("SyncSourcePluginSection", () => {
  it("当前生效源：卡片内渲染完整同步状态面板", async () => {
    mocks.fetchProviders.mockResolvedValue([provider({ selected: true })]);
    render(<SyncSourcePluginSection plugin={plugin()} />);

    await waitFor(() =>
      expect(document.querySelector('[data-slot="sync-status"]')).toBeTruthy(),
    );
  });

  it("多个 Provider：非当前源卡片只给切换入口，不渲染别的插件同步详情", async () => {
    mocks.fetchProviders.mockResolvedValue([
      provider({ selected: true }),
      provider({
        pluginId: "other",
        id: "other",
        label: "Other Reader",
        selected: false,
      }),
    ]);
    mocks.fetchSyncSourceStatus.mockResolvedValue({
      ...activeStatus,
      pluginId: "miniflux",
    });

    render(
      <SyncSourcePluginSection plugin={plugin({ id: "other", name: "Other Reader" })} />,
    );

    await waitFor(() => expect(mocks.fetchProviders).toHaveBeenCalled());
    expect(document.querySelector('[data-slot="sync-status"]')).toBeNull();
    expect(screen.getByText("plugins.sync_source_set_active")).toBeTruthy();
  });

  it("点「设为当前同步源」调用 selectProvider 并刷新清单", async () => {
    mocks.fetchProviders.mockResolvedValue([provider({ selected: false })]);
    mocks.fetchSyncSourceStatus.mockResolvedValue({
      ...activeStatus,
      pluginId: "other",
    });

    render(<SyncSourcePluginSection plugin={plugin()} />);
    await waitFor(() => expect(mocks.fetchProviders).toHaveBeenCalled());

    fireEvent.click(screen.getByText("plugins.sync_source_set_active"));

    await waitFor(() =>
      expect(mocks.selectProvider).toHaveBeenCalledWith(
        "sync.source",
        "miniflux",
        "default",
      ),
    );
  });

  it("插件停用：通用卡片显示暂停保留文案（动态插件名），不显示去启用授权的引导", async () => {
    mocks.fetchProviders.mockResolvedValue([
      provider({ pluginId: "other-reader", id: "default", selected: true }),
    ]);
    mocks.fetchSyncSourceStatus.mockResolvedValue({
      ...activeStatus,
      pluginId: "other-reader",
      label: "Other Reader",
      configured: true,
      enabled: false,
      reason: "同步源插件「Other Reader」已停用",
    });

    render(
      <SyncSourcePluginSection
        plugin={plugin({
          id: "other-reader",
          name: "Other Reader",
          enabled: false,
        })}
      />,
    );

    await waitFor(() =>
      expect(document.querySelector('[data-slot="sync-plugin-paused"]')).toBeTruthy(),
    );
    expect(screen.getByText("plugins.sync_paused_preserved:Other Reader")).toBeTruthy();
    // 停用态由暂停说明接管，不再展示「去插件列表启用并授权」的通用引导
    await waitFor(() =>
      expect(document.querySelector('[data-slot="sync-status"]')).toBeTruthy(),
    );
    expect(screen.queryByText("plugins.sync_manage_hint")).toBeNull();
    expect(document.body.textContent).not.toContain("Miniflux");
  });

  it("插件未暴露 Provider：显示启用 / 授权引导", async () => {
    mocks.fetchProviders.mockResolvedValue([]);
    mocks.fetchSyncSourceStatus.mockResolvedValue({
      ...activeStatus,
      configured: false,
      pluginId: "",
    });

    render(<SyncSourcePluginSection plugin={plugin()} />);

    await waitFor(() => expect(mocks.fetchProviders).toHaveBeenCalled());
    expect(screen.getByText("plugins.sync_manage_hint")).toBeTruthy();
  });

  it("插件卡片全部转换按钮：通用同步源卡片显示托管数量（FreshRSS 无 Miniflux 特判），N=0 不显示", async () => {
    mocks.fetchSyncSourceManagedCounts.mockResolvedValue({ freshrss: 68 });
    mocks.fetchProviders.mockResolvedValue([
      provider({ pluginId: "freshrss", id: "default", label: "FreshRSS", selected: true }),
    ]);
    mocks.fetchSyncSourceStatus.mockResolvedValue({
      ...activeStatus,
      pluginId: "freshrss",
      label: "FreshRSS",
    });
    const { unmount } = render(
      <SyncSourcePluginSection
        plugin={plugin({ id: "freshrss", name: "FreshRSS" })}
      />,
    );
    await waitFor(() =>
      expect(screen.getByText("plugins.convert_all_to_local:68")).toBeTruthy(),
    );
    expect(document.querySelector('[data-slot="sync-convert-all"]')).toBeTruthy();
    // 状态面板统计也显示托管数量 68
    await waitFor(() =>
      expect(screen.getByText("plugins.sync_managed_feeds")).toBeTruthy(),
    );
    expect(screen.getByText("plugins.sync_managed_feeds_count:68")).toBeTruthy();
    unmount();

    // 没有托管订阅（counts 缺省或 0）：不渲染按钮；非当前生效卡片也不显示托管统计行。
    mocks.fetchSyncSourceManagedCounts.mockResolvedValue({});
    mocks.fetchSyncSourceStatus.mockResolvedValue({
      ...activeStatus,
      configured: false,
      pluginId: "",
    });
    render(
      <SyncSourcePluginSection
        plugin={plugin({ id: "freshrss", name: "FreshRSS" })}
      />,
    );
    await waitFor(() =>
      expect(mocks.fetchSyncSourceManagedCounts).toHaveBeenCalledTimes(2),
    );
    await waitFor(() =>
      expect(screen.queryByText(/plugins\.convert_all_to_local/)).toBeNull(),
    );
    expect(document.querySelector('[data-slot="sync-convert-all"]')).toBeNull();
    expect(screen.queryByText("plugins.sync_managed_feeds")).toBeNull();
  });

  it("全部转换确认框：取消不发请求、不刷新；确认后调用宿主批量接口并刷新到新的托管数量", async () => {
    mocks.fetchSyncSourceManagedCounts
      .mockResolvedValueOnce({ freshrss: 68 })
      .mockResolvedValueOnce({ freshrss: 18 });
    mocks.convertAllSyncSourceFeedsToLocal.mockResolvedValue({
      pluginId: "freshrss",
      converted: 50,
      feedIds: ["1", "2"],
    });
    render(
      <SyncSourcePluginSection
        plugin={plugin({ id: "freshrss", name: "FreshRSS" })}
      />,
    );

    const button = await screen.findByText("plugins.convert_all_to_local:68");
    fireEvent.click(button);

    // 确认框显示批量标题、数量与通用说明（不出现任何具体插件名硬编码）
    expect(screen.getByText("plugins.convert_to_local_batch_title")).toBeTruthy();
    expect(screen.getByText("plugins.convert_to_local_batch_desc:FreshRSS")).toBeTruthy();
    expect(screen.getByText("plugins.convert_to_local_bullet_remote")).toBeTruthy();
    expect(screen.getByText("plugins.convert_to_local_bullet_keep")).toBeTruthy();
    expect(screen.getByText("plugins.convert_to_local_bullet_fields")).toBeTruthy();
    expect(screen.getByText("plugins.convert_to_local_bullet_after")).toBeTruthy();

    // 取消：不调用批量接口，确认框关闭，按钮仍是 68。
    fireEvent.click(screen.getByText("actions.cancel"));
    await waitFor(() =>
      expect(screen.queryByText("plugins.convert_to_local_batch_title")).toBeNull(),
    );
    expect(mocks.convertAllSyncSourceFeedsToLocal).not.toHaveBeenCalled();
    expect(screen.getByText("plugins.convert_all_to_local:68")).toBeTruthy();

    // 再次打开并确认：调用批量接口，toast 成功，缓存失效，数量刷新为 18（部分转换/并发变化）。
    fireEvent.click(screen.getByText("plugins.convert_all_to_local:68"));
    fireEvent.click(screen.getByText("plugins.convert_to_local_confirm"));
    await waitFor(() =>
      expect(mocks.convertAllSyncSourceFeedsToLocal).toHaveBeenCalledWith("freshrss"),
    );
    expect(mocks.showToast).toHaveBeenCalledWith(
      "plugins.convert_all_to_local_success:50",
    );
    expect(mocks.invalidateQueries).toHaveBeenCalledWith({ queryKey: ["feeds"] });
    expect(mocks.invalidateQueries).toHaveBeenCalledWith({ queryKey: ["entries"] });
    expect(mocks.invalidateQueries).toHaveBeenCalledWith({
      queryKey: ["entries", "count"],
    });
    await waitFor(() =>
      expect(screen.getByText("plugins.convert_all_to_local:18")).toBeTruthy(),
    );
    expect(screen.queryByText("plugins.convert_to_local_batch_title")).toBeNull();
  });

  it("全部转换失败：弹窗保留并明确显示错误与 toast，不丢订阅、不刷新数量", async () => {
    mocks.fetchSyncSourceManagedCounts.mockResolvedValue({ freshrss: 2 });
    mocks.convertAllSyncSourceFeedsToLocal.mockRejectedValue(
      new Error("批量转换失败：数据库忙"),
    );
    render(
      <SyncSourcePluginSection
        plugin={plugin({ id: "freshrss", name: "FreshRSS" })}
      />,
    );

    fireEvent.click(await screen.findByText("plugins.convert_all_to_local:2"));
    fireEvent.click(screen.getByText("plugins.convert_to_local_confirm"));

    await waitFor(() =>
      expect(screen.getByRole("alert").textContent).toBe("批量转换失败：数据库忙"),
    );
    expect(mocks.showToast).toHaveBeenCalledWith("批量转换失败：数据库忙");
    // 弹窗仍在、按钮与数量不变（刷新未执行，仅初次加载调用过 counts 一次）
    expect(screen.getByText("plugins.convert_to_local_batch_title")).toBeTruthy();
    expect(screen.getByText("plugins.convert_all_to_local:2")).toBeTruthy();
    expect(mocks.fetchSyncSourceManagedCounts).toHaveBeenCalledTimes(1);
    expect(mocks.invalidateQueries).not.toHaveBeenCalled();

    fireEvent.click(screen.getByText("actions.cancel"));
    await waitFor(() =>
      expect(screen.queryByText("plugins.convert_to_local_batch_title")).toBeNull(),
    );
  });


  it("设置页已挂载时单条转换成功：托管数量与按钮文案自动刷新", async () => {
    mocks.fetchSyncSourceManagedCounts
      .mockResolvedValueOnce({ freshrss: 2 })
      .mockResolvedValueOnce({ freshrss: 1 });
    render(
      <SyncSourcePluginSection
        plugin={plugin({ id: "freshrss", name: "FreshRSS" })}
      />,
    );
    await screen.findByText("plugins.convert_all_to_local:2");

    act(() => notifySyncSourceManagedChanged());

    await waitFor(() =>
      expect(screen.getByText("plugins.convert_all_to_local:1")).toBeTruthy(),
    );
    expect(mocks.fetchSyncSourceManagedCounts).toHaveBeenCalledTimes(2);
  });

  it("重复点击的幂等兜底：后端返回转换 0 个时提示没有可转换订阅并刷新隐藏按钮", async () => {
    mocks.fetchSyncSourceManagedCounts
      .mockResolvedValueOnce({ freshrss: 5 })
      .mockResolvedValueOnce({});
    mocks.convertAllSyncSourceFeedsToLocal.mockResolvedValue({
      pluginId: "freshrss",
      converted: 0,
      feedIds: [],
    });
    render(
      <SyncSourcePluginSection
        plugin={plugin({ id: "freshrss", name: "FreshRSS" })}
      />,
    );

    fireEvent.click(await screen.findByText("plugins.convert_all_to_local:5"));
    fireEvent.click(screen.getByText("plugins.convert_to_local_confirm"));
    await waitFor(() =>
      expect(mocks.showToast).toHaveBeenCalledWith(
        "plugins.convert_all_to_local_none",
      ),
    );
    await waitFor(() =>
      expect(screen.queryByText("plugins.convert_all_to_local:5")).toBeNull(),
    );
  });
});
