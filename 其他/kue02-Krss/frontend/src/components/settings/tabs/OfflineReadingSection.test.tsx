import { beforeEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { OfflineReadingSection } from "./OfflineReadingSection";

const mocks = vi.hoisted(() => ({
  stats: {
    entries: 3,
    bytes: 12_582_912,
    apiBytes: 9_437_184,
    imageBytes: 3_145_728,
    pending: 0,
  },
  refreshStats: vi.fn(),
  runPrefetch: vi.fn().mockResolvedValue(undefined),
  clearCache: vi.fn().mockResolvedValue(undefined),
  flushPending: vi.fn().mockResolvedValue(undefined),
  clearOfflineCache: vi.fn().mockResolvedValue(undefined),
  pruneOfflineCache: vi.fn().mockResolvedValue(undefined),
  saveSettings: vi.fn(),
  readSettings: { enabled: false, retentionDays: 30, maxEntries: 200, maxMB: 200 },
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string, params?: Record<string, unknown>) => {
      if (!params) return key;
      return `${key}(${Object.entries(params)
        .map(([k, v]) => `${k}=${String(v)}`)
        .join(",")})`;
    },
  }),
}));

vi.mock("@/lib/offline-cache-settings", () => ({
  readOfflineCacheSettings: () => mocks.readSettings,
  saveOfflineCacheSettings: (patch: Partial<{ enabled: boolean }>) => {
    mocks.saveSettings(patch);
    return { ...mocks.readSettings, ...patch };
  },
  RETENTION_DAY_OPTIONS: [7, 14, 30, 60, 90],
  MAX_ENTRIES_OPTIONS: [100, 200, 500, 1000],
  MAX_MB_OPTIONS: [100, 200, 500, 1000],
}));

vi.mock("@/lib/offline-cache", () => ({
  pruneOfflineCache: () => mocks.pruneOfflineCache(),
  clearOfflineCache: () => mocks.clearOfflineCache(),
}));

vi.mock("@/stores/offline-cache-store", () => ({
  useOfflineCacheStore: () => ({
    stats: mocks.stats,
    isPrefetching: false,
    progress: { checked: 0, total: 0 },
    refreshStats: mocks.refreshStats,
    runPrefetch: mocks.runPrefetch,
    clearCache: mocks.clearCache,
    flushPending: mocks.flushPending,
  }),
}));

beforeEach(() => {
  cleanup();
  vi.clearAllMocks();
  mocks.readSettings = { enabled: false, retentionDays: 30, maxEntries: 200, maxMB: 200 };
  mocks.stats.pending = 0;
});

describe("OfflineReadingSection", () => {
  it("渲染标题与占用统计（篇数 / 已用 MB / 上限）", () => {
    render(<OfflineReadingSection />);
    expect(
      screen.getByText("data_control.offline_title"),
    ).toBeTruthy();
    expect(
      screen.getByText(
        /data_control\.offline_stats\(entries=3,used=12\.0,max=200\)/,
      ),
    ).toBeTruthy();
    expect(mocks.refreshStats).toHaveBeenCalled();
  });

  it("有待同步操作时显示待同步行", () => {
    mocks.stats.pending = 4;
    render(<OfflineReadingSection />);
    expect(
      screen.getByText("data_control.offline_pending(count=4)"),
    ).toBeTruthy();
  });

  it("关闭状态下不显示配额选择，立即缓存按钮禁用", () => {
    render(<OfflineReadingSection />);
    expect(
      screen.queryByText("data_control.offline_retention"),
    ).not.toBeTruthy();
    const prefetch = screen.getByRole("button", {
      name: /data_control\.offline_prefetch/,
    });
    const disabled =
      prefetch.hasAttribute("disabled") ||
      prefetch.hasAttribute("data-disabled") ||
      prefetch.getAttribute("aria-disabled") === "true";
    expect(disabled).toBe(true);
  });

  it("打开开关：保存设置、跑一轮清理、刷新统计", async () => {
    render(<OfflineReadingSection />);
    const toggle = screen.getByLabelText("data_control.offline_enable");
    fireEvent.click(toggle);
    await waitFor(() => {
      expect(mocks.saveSettings).toHaveBeenCalledWith({ enabled: true });
    });
    expect(mocks.pruneOfflineCache).toHaveBeenCalled();
    expect(mocks.refreshStats).toHaveBeenCalled();
  });

  it("启用后显示三个配额选择", () => {
    mocks.readSettings.enabled = true;
    render(<OfflineReadingSection />);
    expect(screen.getByText("data_control.offline_retention")).toBeTruthy();
    expect(screen.getByText("data_control.offline_max_entries")).toBeTruthy();
    expect(screen.getByText("data_control.offline_max_mb")).toBeTruthy();
  });

  it("启用后点「立即缓存」触发预取", async () => {
    mocks.readSettings.enabled = true;
    render(<OfflineReadingSection />);
    const prefetch = screen.getByRole("button", {
      name: /data_control\.offline_prefetch/,
    });
    fireEvent.click(prefetch);
    await waitFor(() => expect(mocks.runPrefetch).toHaveBeenCalled());
  });

  it("清空离线缓存：确认弹窗确认后调用 clearCache", async () => {
    render(<OfflineReadingSection />);
    fireEvent.click(
      screen.getByRole("button", { name: /data_control\.offline_clear/ }),
    );
    const dialog = await screen.findByRole("alertdialog");
    expect(
      dialog.querySelector("*")?.textContent ?? "",
    ).toContain("data_control.offline_clear_confirm_title");
    fireEvent.click(
      screen.getByRole("button", { name: /data_control\.offline_clear_confirm/ }),
    );
    await waitFor(() => expect(mocks.clearCache).toHaveBeenCalled());
  });
});
