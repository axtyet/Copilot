import { afterEach, describe, expect, it, vi } from "vitest";

const { fetchPlugins } = vi.hoisted(() => ({
  fetchPlugins: vi.fn(),
}));

vi.mock("./api", () => ({ fetchPlugins }));

async function loadFreshStore() {
  vi.resetModules();
  return import("./plugin-catalog-store");
}

async function flushPromises() {
  await Promise.resolve();
  await Promise.resolve();
  await Promise.resolve();
}

describe("plugin-catalog-store 失败退避", () => {
  afterEach(() => {
    vi.useRealTimers();
    fetchPlugins.mockReset();
  });

  it("首次失败后短时间内连续订阅只发一次请求，30s 后允许重试", async () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2026-12-29T00:00:00Z"));
    fetchPlugins.mockRejectedValue(new Error("500"));
    const store = await loadFreshStore();
    store.__setPluginCatalogFetcherForTest(fetchPlugins);

    const unsub1 = store.subscribePluginCatalog(() => undefined);
    const unsub2 = store.subscribePluginCatalog(() => undefined);
    expect(fetchPlugins).toHaveBeenCalledTimes(1);
    await flushPromises();
    expect(store.getPluginCatalogSnapshot()).toBeUndefined();

    // 失败后仍在退避窗口内：新挂载不再触发请求
    const unsub3 = store.subscribePluginCatalog(() => undefined);
    expect(fetchPlugins).toHaveBeenCalledTimes(1);
    unsub1();
    unsub2();
    unsub3();

    vi.advanceTimersByTime(31_000);
    const unsub4 = store.subscribePluginCatalog(() => undefined);
    expect(fetchPlugins).toHaveBeenCalledTimes(2);
    await flushPromises();
    unsub4();
  });
});
