import { describe, it, expect, vi, beforeEach } from "vitest";
import {
  render,
  cleanup,
  fireEvent,
  screen,
  waitFor,
} from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { AdvancedSettings } from "./AdvancedSettings";
import { getFetchSettings, updateFetchSettings } from "@/api";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string, options?: Record<string, unknown>) =>
      options ? `${key}|${JSON.stringify(options)}` : key,
  }),
}));

vi.mock("@/api", () => ({
  ApiError: class extends Error {},
  getDomainRateLimits: vi.fn(async () => ({ items: [] })),
  createDomainRateLimit: vi.fn(),
  updateDomainRateLimit: vi.fn(),
  deleteDomainRateLimit: vi.fn(),
  getFetchSettings: vi.fn(async () => ({
    intervalMinutes: 15,
    concurrency: 8,
    perHostConcurrency: 6,
    timeoutSeconds: 15,
  })),
  updateFetchSettings: vi.fn(),
  diagnoseRecommendEntry: vi.fn(async () => null),
  getRecommendMemoryStatus: vi.fn(async () => null),
  refreshRecommendMemory: vi.fn(async () => null),
}));

vi.mock("@/plugins/api", () => ({
  MEMORY_PROVIDER_KIND: "memory",
  fetchProviders: vi.fn(async () => []),
  selectProvider: vi.fn(),
  clearPluginProvider: vi.fn(),
}));

const RECORD = {
  at: new Date().toISOString(),
  newCount: 12,
  updatedCount: 760,
  failedCount: 1,
  results: [
    { feedId: "f1", title: "小众软件", new: 3, updated: 120 },
    {
      feedId: "f2",
      title: "即刻精选 - Telegram 频道",
      new: 0,
      updated: 0,
      error: "Get \"https://rsshub.app/telegram/channel/xxx\": no such host",
    },
  ],
};

const DEFAULT_FETCH = {
  intervalMinutes: 15,
  concurrency: 8,
  perHostConcurrency: 6,
  timeoutSeconds: 15,
};

function renderShell() {
  return render(
    <QueryClientProvider client={new QueryClient()}>
      <AdvancedSettings />
    </QueryClientProvider>,
  );
}

function fetchTrigger(): HTMLElement {
  const btn = document.querySelector<HTMLButtonElement>(
    '[aria-controls="fetch-settings-body"]',
  );
  if (!btn) throw new Error("没有拉取折叠行按钮");
  return btn;
}

function historyTrigger(): HTMLElement {
  const btn = document.querySelector<HTMLButtonElement>(
    '[aria-controls="auto-refresh-history-body"]',
  );
  if (!btn) throw new Error("没有历史折叠行按钮");
  return btn;
}

function fetchInputs(): HTMLInputElement[] {
  return [
    ...document.querySelectorAll<HTMLInputElement>(
      '[data-slot="number-field-input"]',
    ),
  ];
}

function follows(a: Element, b: Element): boolean {
  return Boolean(
    a.compareDocumentPosition(b) & Node.DOCUMENT_POSITION_FOLLOWING,
  );
}

beforeEach(() => {
  cleanup();
  localStorage.clear();
  localStorage.setItem("krss-auto-refresh-history", JSON.stringify([RECORD]));
  vi.mocked(getFetchSettings).mockResolvedValue(DEFAULT_FETCH);
  vi.mocked(updateFetchSettings).mockReset();
});

describe("AdvancedSettings（高级页外壳）", () => {
  it("顺序：自动刷新历史折叠 → 拉取参数折叠 → 域名限速 → 实验性设置", async () => {
    renderShell();
    await waitFor(() =>
      expect(document.body.textContent).toContain("settings.auto_refresh_history"),
    );

    const history = historyTrigger();
    const fetch = fetchTrigger();
    const domainCard = screen
      .getByText("settings.advanced_domain_limits")
      .closest("section");
    const experimentalCard = screen
      .getByText("settings.experimental_title")
      .closest("section");
    expect(domainCard).toBeTruthy();
    expect(experimentalCard).toBeTruthy();

    expect(follows(history, fetch)).toBe(true);
    expect(follows(fetch, domainCard as Element)).toBe(true);
    expect(follows(domainCard as Element, experimentalCard as Element)).toBe(true);
  });

  it("拉取参数默认收起：摘要显示真实值 + 4 项 chip，控件不在 DOM", async () => {
    renderShell();
    await waitFor(() =>
      expect(document.body.textContent).toContain("settings.fetch_title"),
    );

    const btn = fetchTrigger();
    expect(btn.getAttribute("aria-expanded")).toBe("false");
    expect(btn.getAttribute("aria-controls")).toBe("fetch-settings-body");
    expect(document.getElementById("fetch-settings-body")).toBeNull();

    expect(document.body.textContent).toContain(
      'settings.fetch_summary|{"interval":15,"concurrency":8,"perHost":6,"timeout":15}',
    );
    expect(document.body.textContent).toContain('settings.fetch_count|{"count":4}');
    // 4 个 NumberField 未挂载
    expect(fetchInputs()).toHaveLength(0);
    // 两个折叠行共用「查看」文案，拉取这颗在折叠行按钮里
    expect(fetchTrigger().textContent).toContain("settings.collapsible_view");
  });

  it("fetchDraft 未加载：摘要降级为「加载中…」，展开是 loading 态", async () => {
    vi.mocked(getFetchSettings).mockReturnValueOnce(new Promise(() => {}));
    renderShell();
    await waitFor(() =>
      expect(document.body.textContent).toContain("settings.fetch_title"),
    );

    expect(document.body.textContent).toContain("settings.fetch_summary_loading");
    fireEvent.click(fetchTrigger());
    await waitFor(() =>
      expect(document.getElementById("fetch-settings-body")).toBeTruthy(),
    );
    // 摘要行 + 展开后的 loading 正文两处同文案
    expect(
      screen.getAllByText("settings.fetch_summary_loading").length,
    ).toBeGreaterThan(0);
    expect(fetchInputs()).toHaveLength(0);
  });

  it("展开后保留 4 个 NumberField、保存按钮与 scope 提示", async () => {
    renderShell();
    await waitFor(() =>
      expect(document.body.textContent).toContain("settings.fetch_title"),
    );
    fireEvent.click(fetchTrigger());
    await waitFor(() =>
      expect(document.getElementById("fetch-settings-body")).toBeTruthy(),
    );

    expect(fetchInputs()).toHaveLength(4);
    expect(screen.getByText("actions.save")).toBeTruthy();
    expect(screen.getByText("settings.fetch_scope_hint")).toBeTruthy();
  });

  it("收起再展开：草稿不丢（NumberField 值保留）", async () => {
    renderShell();
    await waitFor(() =>
      expect(document.body.textContent).toContain("settings.fetch_title"),
    );
    fireEvent.click(fetchTrigger());
    await waitFor(() => expect(fetchInputs()).toHaveLength(4));

    const before = fetchInputs()[0]?.value;
    fireEvent.click(fetchTrigger());
    expect(document.getElementById("fetch-settings-body")).toBeNull();
    fireEvent.click(fetchTrigger());
    await waitFor(() => expect(fetchInputs()).toHaveLength(4));
    expect(fetchInputs()[0]?.value).toBe(before);
  });

  it("保存成功后摘要随 saved fetchDraft 同步", async () => {
    const saved = {
      intervalMinutes: 20,
      concurrency: 4,
      perHostConcurrency: 3,
      timeoutSeconds: 10,
    };
    vi.mocked(updateFetchSettings).mockResolvedValueOnce(saved);
    renderShell();
    await waitFor(() =>
      expect(document.body.textContent).toContain("settings.fetch_title"),
    );
    fireEvent.click(fetchTrigger());
    await waitFor(() => expect(fetchInputs()).toHaveLength(4));

    fireEvent.click(screen.getByText("actions.save"));
    await waitFor(() => expect(updateFetchSettings).toHaveBeenCalledTimes(1));
    await waitFor(() =>
      expect(document.body.textContent).toContain('"interval":20'),
    );
    expect(document.body.textContent).toContain('"concurrency":4');
    expect(document.body.textContent).toContain('"perHost":3');
    expect(document.body.textContent).toContain('"timeout":10');
    expect(document.body.textContent).toContain("settings.fetch_saved");
  });

  it("保存失败：错误文案保留，收起再展开仍在", async () => {
    vi.mocked(updateFetchSettings).mockRejectedValueOnce(new Error("boom"));
    renderShell();
    await waitFor(() =>
      expect(document.body.textContent).toContain("settings.fetch_title"),
    );
    fireEvent.click(fetchTrigger());
    await waitFor(() => expect(fetchInputs()).toHaveLength(4));

    fireEvent.click(screen.getByText("actions.save"));
    await waitFor(() =>
      expect(screen.getByText("settings.fetch_save_failed")).toBeTruthy(),
    );

    // 收起再展开：错误状态留在父组件，不丢
    fireEvent.click(fetchTrigger());
    fireEvent.click(fetchTrigger());
    await waitFor(() => expect(fetchInputs()).toHaveLength(4));
    expect(screen.getByText("settings.fetch_save_failed")).toBeTruthy();
  });

  it("实验性设置分区默认关闭：三个开关，总开关关闭时两个子开关禁用", async () => {
    renderShell();
    await waitFor(() =>
      expect(document.body.textContent).toContain("settings.experimental_title"),
    );
    expect(document.body.textContent).toContain("settings.experimental_master");

    const switches = Array.from(
      document.querySelectorAll('[role="switch"]'),
    ) as HTMLButtonElement[];
    expect(switches).toHaveLength(3);
    // 总开关默认关（不禁用自己）→ 两个子开关全部禁用
    expect(switches[0]?.disabled).toBe(false);
    expect(switches[1]?.disabled).toBe(true);
    expect(switches[2]?.disabled).toBe(true);
  });
});

describe("AdvancedSettings 推荐设置迁移后", () => {
  it("保留条目诊断、移除外部记忆（已迁到推荐设置页）", async () => {
    renderShell();
    await waitFor(() =>
      expect(screen.getByText("recommend_settings.diagnosis_title")).toBeTruthy(),
    );
    expect(screen.queryByText("recommend_settings.memory_title")).toBeNull();
  });
});
