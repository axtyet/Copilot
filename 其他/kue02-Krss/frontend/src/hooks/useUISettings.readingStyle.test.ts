import { beforeEach, describe, expect, it, vi } from "vitest";

/**
 * ② 按角色样式表（readingStyle）必须随 UISettings 整包走 `GET/PUT /api/settings/ui`
 * 跨设备同步；这里锁两条接线：
 *   - setUISetting("readingStyle", …) → 落进 shared 段 → 推送 body 带上它；
 *   - 脏值（非法颜色等）经 sanitize 后被丢掉，不会污染同步与渲染。
 */
vi.mock("@/api", () => ({
  getAuthToken: vi.fn(() => "test-token"),
  getUISettings: vi.fn(),
  putUISettings: vi.fn(async () => ({ ok: true })),
}));

type UISettingsModule = typeof import("@/hooks/useUISettings");
type SyncModule = typeof import("@/lib/settings-sync");

async function freshModules(): Promise<[UISettingsModule, SyncModule]> {
  vi.resetModules();
  const ui = await import("@/hooks/useUISettings");
  const sync = await import("@/lib/settings-sync");
  return [ui, sync];
}

beforeEach(async () => {
  localStorage.clear();
  Object.defineProperty(window, "innerWidth", { value: 1024, configurable: true });
  const sync = await import("@/lib/settings-sync");
  sync.resetSettingsSyncForTests();
});

describe("② readingStyle 整包同步与校验", () => {
  it("setUISetting('readingStyle') 落 shared 并出现在 PUT body", async () => {
    const [ui, sync] = await freshModules();
    const api = await import("@/api");

    vi.mocked(api.getUISettings).mockResolvedValue({
      empty: false,
      ui: { shared: {}, device: { desktop: {}, mobile: {} } },
      theme: { mode: "light" },
      lang: "zh",
      sidebarState: {},
    } as never);

    sync.registerSettingsGroup({ key: "ui", read: () => ui.readUISettingsPackage(), apply: () => {} });
    sync.registerSettingsGroup({ key: "ui.lang", read: () => "zh", apply: () => {} });

    await sync.initSettingsSync();

    ui.setUISetting("readingStyle", {
      body: { fontSize: 18 },
      title: { fontWeight: 700 },
    });

    await sync.flushSettingsNow();

    const payload = vi.mocked(api.putUISettings).mock.calls.at(-1)?.[0] as {
      ui?: { shared?: Record<string, unknown> };
    };
    expect(payload?.ui?.shared?.readingStyle).toEqual({
      body: { fontSize: 18 },
      title: { fontWeight: 700 },
    });
  });

  it("非法值经 sanitize 丢弃，读回时回落默认", async () => {
    const [ui] = await freshModules();
    ui.setUISetting("readingStyle", { body: { color: "not-a-color", fontSize: 999 } });
    // 非法颜色被丢；字号被夹回 body 区间上界 24
    expect(ui.getReadingStyle().body?.color).toBeUndefined();
    expect(ui.getReadingStyle().body?.fontSize).toBe(24);
  });
});
