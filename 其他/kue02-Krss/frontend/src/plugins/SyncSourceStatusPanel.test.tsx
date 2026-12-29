import { afterEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { SyncSourceStatusPanel } from "./SyncSourceStatusPanel";

const mocks = vi.hoisted(() => ({
  fetchSyncSourceStatus: vi.fn(),
  triggerSyncSourceSync: vi.fn(),
  showToast: vi.fn(),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key, i18n: { language: "zh" } }),
}));
vi.mock("@/stores/toast-store", () => ({ showToast: mocks.showToast }));
vi.mock("./api", async (importOriginal) => ({
  ...(await importOriginal<typeof import("./api")>()),
  fetchSyncSourceStatus: mocks.fetchSyncSourceStatus,
  triggerSyncSourceSync: mocks.triggerSyncSourceSync,
}));

const ACTIVE_STATUS = {
  configured: true,
  pluginId: "p1",
  providerId: "sync",
  label: "GitHub",
  enabled: true,
  reason: "",
  syncing: false,
  lastSyncAt: "2026-12-28T10:00:00.000Z",
  lastAttemptAt: "2026-12-28T10:00:00.000Z",
  lastError: "",
  lastWarning: "",
  pendingChanges: 3,
};

afterEach(() => {
  cleanup();
  vi.clearAllMocks();
});

describe("SyncSourceStatusPanel", () => {
  it("已启用同步源：展示上次同步 / 待同步变更与错误警告", async () => {
    mocks.fetchSyncSourceStatus.mockResolvedValue({
      ...ACTIVE_STATUS,
      lastWarning: "部分条目正文缺失",
    });
    render(<SyncSourceStatusPanel />);

    await waitFor(() =>
      expect(mocks.fetchSyncSourceStatus).toHaveBeenCalled(),
    );
    expect(screen.getByText("plugins.sync_last_sync")).toBeTruthy();
    expect(screen.getByText("plugins.sync_last_attempt")).toBeTruthy();
    expect(screen.getByText("plugins.sync_pending")).toBeTruthy();
    expect(screen.getByText("部分条目正文缺失")).toBeTruthy();
    expect(screen.queryByText("plugins.sync_status_failed")).toBeNull();
  });

  it("点「立即同步」触发一轮并提示已开始", async () => {
    mocks.fetchSyncSourceStatus.mockResolvedValue(ACTIVE_STATUS);
    mocks.triggerSyncSourceSync.mockResolvedValue({ started: true });
    render(<SyncSourceStatusPanel />);

    await waitFor(() =>
      expect(mocks.fetchSyncSourceStatus).toHaveBeenCalled(),
    );
    fireEvent.click(screen.getByText("plugins.sync_trigger"));

    await waitFor(() =>
      expect(mocks.triggerSyncSourceSync).toHaveBeenCalledWith(),
    );
    expect(mocks.showToast).toHaveBeenCalledWith("plugins.sync_started");
  });

  it("后端回 started=false：提示正在同步中", async () => {
    mocks.fetchSyncSourceStatus.mockResolvedValue(ACTIVE_STATUS);
    mocks.triggerSyncSourceSync.mockResolvedValue({ started: false });
    render(<SyncSourceStatusPanel />);

    await waitFor(() =>
      expect(mocks.fetchSyncSourceStatus).toHaveBeenCalled(),
    );
    fireEvent.click(screen.getByText("plugins.sync_trigger"));

    await waitFor(() =>
      expect(mocks.triggerSyncSourceSync).toHaveBeenCalled(),
    );
    expect(mocks.showToast).toHaveBeenCalledWith(
      "plugins.sync_already_running",
    );
  });

  it("未配置 / 未启用：给出原因与去插件页授权的引导", async () => {
    mocks.fetchSyncSourceStatus.mockResolvedValue({
      ...ACTIVE_STATUS,
      configured: false,
      enabled: false,
      reason: "插件未授权",
    });
    render(<SyncSourceStatusPanel />);

    await waitFor(() =>
      expect(mocks.fetchSyncSourceStatus).toHaveBeenCalled(),
    );
    expect(screen.getByText("插件未授权")).toBeTruthy();
    expect(screen.getByText("plugins.sync_manage_hint")).toBeTruthy();
    // 阻塞态不展示「立即同步」按钮
    expect(screen.queryByText("plugins.sync_trigger")).toBeNull();
  });

  it("所属插件停用：保留阻断原因，但不显示去启用授权的通用引导", async () => {
    mocks.fetchSyncSourceStatus.mockResolvedValue({
      ...ACTIVE_STATUS,
      enabled: false,
      reason: "同步源插件「GitHub」已停用",
    });
    render(<SyncSourceStatusPanel pluginEnabled={false} />);

    await waitFor(() =>
      expect(screen.getByText("同步源插件「GitHub」已停用")).toBeTruthy(),
    );
    expect(screen.queryByText("plugins.sync_manage_hint")).toBeNull();
    expect(screen.queryByText("plugins.sync_trigger")).toBeNull();
  });

  it("状态加载失败：展示失败原因与重试按钮", async () => {
    mocks.fetchSyncSourceStatus.mockRejectedValue(new Error("boom"));
    render(<SyncSourceStatusPanel />);

    await waitFor(() =>
      expect(screen.getByText("plugins.sync_status_failed")).toBeTruthy(),
    );
    mocks.fetchSyncSourceStatus.mockResolvedValue(ACTIVE_STATUS);
    fireEvent.click(screen.getByText("plugins.sync_retry"));

    await waitFor(() =>
      expect(screen.queryByText("plugins.sync_status_failed")).toBeNull(),
    );
  });
});
