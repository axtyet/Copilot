import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { DataControl } from "./DataControl";

const cacheApi = vi.hoisted(() => ({
  getCacheSettings: vi.fn(),
  updateCacheSettings: vi.fn(),
  clearEntryCache: vi.fn(),
  clearReadabilityCache: vi.fn(),
  clearIconCache: vi.fn(),
  clearAICache: vi.fn(),
  clearAnubisCookies: vi.fn(),
}));

const queryClientMock = vi.hoisted(() => ({
  invalidateQueries: vi.fn(),
  setQueryData: vi.fn(),
}));

const cacheData = vi.hoisted(() => ({
  entryRetentionDays: 30,
  tombstoneRetentionDays: 180,
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key, i18n: { language: "zh" } }),
}));

vi.mock("@tanstack/react-query", () => ({
  useQuery: () => ({ data: cacheData }),
  useQueryClient: () => queryClientMock,
}));

vi.mock("@/components/settings/tabs/MCPOutboundSection", () => ({
  MCPOutboundSection: () => null,
}));
vi.mock("@/components/settings/tabs/OfflineReadingSection", () => ({
  OfflineReadingSection: () => null,
}));

vi.mock("@/lib/settings-sync", () => ({
  pullSettingsFromServer: vi.fn(),
}));

vi.mock("@/api", () => ({
  startImportOPML: vi.fn(),
  watchImportStatus: vi.fn(() => vi.fn()),
  cancelImportOPML: vi.fn(),
  exportOPML: vi.fn(),
  exportSettings: vi.fn(),
  importSettings: vi.fn(),
  exportFullBackup: vi.fn(),
  importFullBackup: vi.fn(),
  getCacheSettings: cacheApi.getCacheSettings,
  updateCacheSettings: cacheApi.updateCacheSettings,
  clearEntryCache: cacheApi.clearEntryCache,
  clearReadabilityCache: cacheApi.clearReadabilityCache,
  clearIconCache: cacheApi.clearIconCache,
  clearAICache: cacheApi.clearAICache,
  clearAnubisCookies: cacheApi.clearAnubisCookies,
}));

const ITEM_KEYS = [
  "entry",
  "readability",
  "icon",
  "ai",
  "anubis",
] as const;

type CacheKey = (typeof ITEM_KEYS)[number];

const API_BY_KEY: Record<CacheKey, keyof typeof cacheApi> = {
  entry: "clearEntryCache",
  readability: "clearReadabilityCache",
  icon: "clearIconCache",
  ai: "clearAICache",
  anubis: "clearAnubisCookies",
};

function itemLabel(key: CacheKey) {
  return `data_control.cache_item_${key}_title`;
}

function optionButton(label: string) {
  return screen.getByRole("checkbox", { name: label });
}

function triggerButton() {
  const trigger = screen
    .getByText("data_control.cache_action_label")
    .closest("button");
  expect(trigger).not.toBeNull();
  return trigger as HTMLButtonElement;
}

async function openDropdown() {
  fireEvent.click(triggerButton());
  const panel = await screen.findByTestId("cache-dropdown");
  expect(panel).toBeTruthy();
  return panel;
}

function panel() {
  return screen.getByTestId("cache-dropdown");
}

function footerButtons() {
  return [...panel().querySelectorAll("button")] as HTMLButtonElement[];
}

function confirmButton() {
  // 执行中确认键文案切成「清理中…」，两种文案都要能命中
  return footerButtons().find((button) =>
    button.textContent?.includes("data_control.cache_confirm") ||
    button.textContent?.includes("data_control.clearing"),
  ) as HTMLButtonElement;
}

describe("DataControl 清理缓存下拉", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    cacheApi.updateCacheSettings.mockImplementation(
      async (value: { entryRetentionDays: number; tombstoneRetentionDays: number }) =>
        value,
    );
    cacheApi.clearEntryCache.mockResolvedValue({ deleted: 3 });
    cacheApi.clearReadabilityCache.mockResolvedValue({ deleted: 5 });
    cacheApi.clearIconCache.mockResolvedValue({ deleted: 7 });
    cacheApi.clearAICache.mockResolvedValue({
      summaries: 2,
      translations: 1,
      listTranslations: 1,
    });
    cacheApi.clearAnubisCookies.mockResolvedValue({ deleted: 4 });
  });

  it("打开弹层渲染 5 项，未选任何项时确认禁用", async () => {
    render(<DataControl />);
    const panelEl = await openDropdown();

    const inputs = panelEl.querySelectorAll('[role="checkbox"]');
    // 全选 + 5 个单项
    expect(inputs).toHaveLength(6);
    expect(confirmButton().disabled).toBe(true);
  });

  it("勾选部分项后确认，只调用对应接口并展示成功结果", async () => {
    render(<DataControl />);
    await openDropdown();

    fireEvent.click(optionButton(itemLabel("entry")));
    fireEvent.click(optionButton(itemLabel("ai")));

    expect(confirmButton().disabled).toBe(false);
    fireEvent.click(confirmButton());

    await waitFor(() =>
      expect(cacheApi.clearEntryCache).toHaveBeenCalledTimes(1),
    );
    await waitFor(() => expect(cacheApi.clearAICache).toHaveBeenCalledTimes(1));
    expect(cacheApi.clearReadabilityCache).not.toHaveBeenCalled();
    expect(cacheApi.clearIconCache).not.toHaveBeenCalled();
    expect(cacheApi.clearAnubisCookies).not.toHaveBeenCalled();

    expect(screen.getByText(/data_control\.cleared_count/)).toBeTruthy();
    expect(screen.getByText(/data_control\.cleared_ai_items/)).toBeTruthy();
  });

  it("全选后确认调用全部 5 个接口", async () => {
    render(<DataControl />);
    await openDropdown();

    fireEvent.click(optionButton("data_control.cache_select_all"));
    fireEvent.click(confirmButton());

    for (const key of ITEM_KEYS) {
      await waitFor(() =>
        expect(cacheApi[API_BY_KEY[key]]).toHaveBeenCalledTimes(1),
      );
    }
  });

  it("再次点击触发按钮收起下拉，不调用清理接口", async () => {
    render(<DataControl />);
    await openDropdown();
    fireEvent.click(optionButton(itemLabel("entry")));

    fireEvent.click(triggerButton());
    await waitFor(() => expect(screen.queryByTestId("cache-dropdown")).toBeNull());
    expect(cacheApi.clearEntryCache).not.toHaveBeenCalled();
  });

  it("单项失败不影响其它项，错误与成功分别展示", async () => {
    cacheApi.clearIconCache.mockRejectedValue(new Error("boom"));
    render(<DataControl />);
    await openDropdown();

    fireEvent.click(optionButton("data_control.cache_select_all"));
    fireEvent.click(confirmButton());

    await waitFor(() =>
      expect(cacheApi.clearIconCache).toHaveBeenCalledTimes(1),
    );
    await waitFor(() =>
      expect(cacheApi.clearEntryCache).toHaveBeenCalledTimes(1),
    );
    expect(cacheApi.clearReadabilityCache).toHaveBeenCalledTimes(1);
    expect(cacheApi.clearAICache).toHaveBeenCalledTimes(1);
    expect(cacheApi.clearAnubisCookies).toHaveBeenCalledTimes(1);

    expect(screen.getByText("boom")).toBeTruthy();
    expect(
      screen.getAllByText(/data_control\.cleared_count/).length,
    ).toBeGreaterThan(0);
  });

  it("执行期间确认按钮与复选框均禁用", async () => {
    let resolveEntry: (value: { deleted: number }) => void = () => {};
    cacheApi.clearEntryCache.mockImplementation(
      () =>
        new Promise<{ deleted: number }>((resolve) => {
          resolveEntry = resolve;
        }),
    );

    render(<DataControl />);
    await openDropdown();
    fireEvent.click(optionButton(itemLabel("entry")));
    fireEvent.click(confirmButton());

    await waitFor(() => expect(confirmButton().disabled).toBe(true));
    panel()
      .querySelectorAll('input[type="checkbox"]')
      .forEach((input) =>
        expect((input as HTMLInputElement).disabled).toBe(true),
      );

    resolveEntry({ deleted: 3 });
    await waitFor(() =>
      expect(cacheApi.clearEntryCache).toHaveBeenCalledTimes(1),
    );
  });

  it("关闭后重开，上次的选择与结果被清空", async () => {
    render(<DataControl />);
    await openDropdown();
    fireEvent.click(optionButton(itemLabel("entry")));
    fireEvent.click(confirmButton());
    await waitFor(() =>
      expect(cacheApi.clearEntryCache).toHaveBeenCalledTimes(1),
    );
    expect(screen.getByText(/data_control\.cleared_count/)).toBeTruthy();

    fireEvent.click(triggerButton());
    await waitFor(() => expect(screen.queryByTestId("cache-dropdown")).toBeNull());

    await openDropdown();
    expect(screen.queryByText(/data_control\.cleared_count/)).toBeNull();
    expect(confirmButton().disabled).toBe(true);
    const checked = panel().querySelectorAll('[role="checkbox"][aria-checked="true"]');
    expect(checked).toHaveLength(0);
  });

  it("点击触发按钮展开下拉，再次点击收起", async () => {
    render(<DataControl />);
    const trigger = triggerButton();
    fireEvent.click(trigger);
    await screen.findByTestId("cache-dropdown");

    fireEvent.click(trigger);
    await waitFor(() => expect(screen.queryByTestId("cache-dropdown")).toBeNull());
  });

  it("清理结束后结果继续展示在下拉中，可再次点击收起", async () => {
    render(<DataControl />);
    await openDropdown();
    fireEvent.click(optionButton(itemLabel("icon")));
    fireEvent.click(confirmButton());
    await waitFor(() =>
      expect(cacheApi.clearIconCache).toHaveBeenCalledTimes(1),
    );
    expect(screen.getByText(/data_control\.cleared_count/)).toBeTruthy();

    fireEvent.click(triggerButton());
    await waitFor(() => expect(screen.queryByTestId("cache-dropdown")).toBeNull());
  });

  it("390px 窄屏下可打开并操作弹层", async () => {
    const originalWidth = window.innerWidth;
    Object.defineProperty(window, "innerWidth", {
      configurable: true,
      value: 390,
    });
    try {
      render(<DataControl />);
      const panelEl = await openDropdown();
      expect(panelEl.querySelectorAll('[role="checkbox"]')).toHaveLength(6);

      fireEvent.click(optionButton(itemLabel("readability")));
      expect(confirmButton().disabled).toBe(false);
      fireEvent.click(confirmButton());
      await waitFor(() =>
        expect(cacheApi.clearReadabilityCache).toHaveBeenCalledTimes(1),
      );
    } finally {
      Object.defineProperty(window, "innerWidth", {
        configurable: true,
        value: originalWidth,
      });
    }
  });
});
