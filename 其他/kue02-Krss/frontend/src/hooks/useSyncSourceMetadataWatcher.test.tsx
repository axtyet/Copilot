import type { ReactNode } from "react";
import { act, renderHook } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { useSyncSourceMetadataWatcher } from "./useSyncSourceMetadataWatcher";

const triggerSyncSourceFeedsSync = vi.hoisted(() => vi.fn());

vi.mock("@/plugins/api", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/plugins/api")>();
  return { ...actual, triggerSyncSourceFeedsSync };
});

function wrapper(client: QueryClient) {
  return ({ children }: { children: ReactNode }) => (
    <QueryClientProvider client={client}>{children}</QueryClientProvider>
  );
}

function setVisibility(state: "visible" | "hidden") {
  Object.defineProperty(document, "visibilityState", {
    configurable: true,
    get: () => state,
  });
}

describe("useSyncSourceMetadataWatcher", () => {
  let client: QueryClient;

  beforeEach(() => {
    triggerSyncSourceFeedsSync.mockReset();
    client = new QueryClient({
      defaultOptions: { queries: { retry: false, refetchOnWindowFocus: false } },
    });
    setVisibility("visible");
  });

  afterEach(() => {
    Reflect.deleteProperty(document, "visibilityState");
  });

  it("可见时 focus 事件触发一次轻量同步并刷新 feeds 缓存", async () => {
    triggerSyncSourceFeedsSync.mockResolvedValue({
      synced: true,
      lastFeedsSyncAt: "",
      reason: "",
    });
    const invalidate = vi.spyOn(client, "invalidateQueries");
    renderHook(() => useSyncSourceMetadataWatcher(), { wrapper: wrapper(client) });

    await act(async () => {
      window.dispatchEvent(new Event("focus"));
    });

    expect(triggerSyncSourceFeedsSync).toHaveBeenCalledTimes(1);
    expect(invalidate).toHaveBeenCalledWith({ queryKey: ["feeds"] });
  });

  it("30s 内重复 focus / visibilitychange 不重复触发", async () => {
    triggerSyncSourceFeedsSync.mockResolvedValue({
      synced: true,
      lastFeedsSyncAt: "",
      reason: "",
    });
    renderHook(() => useSyncSourceMetadataWatcher(), { wrapper: wrapper(client) });

    await act(async () => {
      window.dispatchEvent(new Event("focus"));
    });
    await act(async () => {
      document.dispatchEvent(new Event("visibilitychange"));
    });
    await act(async () => {
      window.dispatchEvent(new Event("focus"));
    });

    expect(triggerSyncSourceFeedsSync).toHaveBeenCalledTimes(1);
  });

  it("hidden 时 visibilitychange 不触发；回到 visible 才触发", async () => {
    triggerSyncSourceFeedsSync.mockResolvedValue({
      synced: true,
      lastFeedsSyncAt: "",
      reason: "",
    });
    renderHook(() => useSyncSourceMetadataWatcher(), { wrapper: wrapper(client) });

    setVisibility("hidden");
    await act(async () => {
      document.dispatchEvent(new Event("visibilitychange"));
    });
    expect(triggerSyncSourceFeedsSync).not.toHaveBeenCalled();

    setVisibility("visible");
    await act(async () => {
      document.dispatchEvent(new Event("visibilitychange"));
    });
    expect(triggerSyncSourceFeedsSync).toHaveBeenCalledTimes(1);
  });

  it("feeds 刚刷新过（dataUpdatedAt 在 30s 内）也跳过", async () => {
    triggerSyncSourceFeedsSync.mockResolvedValue({
      synced: true,
      lastFeedsSyncAt: "",
      reason: "",
    });
    renderHook(() => useSyncSourceMetadataWatcher(), { wrapper: wrapper(client) });
    // 写入一次 feeds 缓存，dataUpdatedAt 记为当前时间
    client.setQueryData(["feeds"], []);

    await act(async () => {
      window.dispatchEvent(new Event("focus"));
    });

    expect(triggerSyncSourceFeedsSync).not.toHaveBeenCalled();
  });

  it("不建前台定时器：fake timers 推进不会自发发请求", async () => {
    triggerSyncSourceFeedsSync.mockResolvedValue({
      synced: true,
      lastFeedsSyncAt: "",
      reason: "",
    });
    vi.useFakeTimers();
    try {
      renderHook(() => useSyncSourceMetadataWatcher(), { wrapper: wrapper(client) });
      await act(async () => {
        await vi.advanceTimersByTimeAsync(60_000);
      });
      expect(triggerSyncSourceFeedsSync).not.toHaveBeenCalled();
    } finally {
      vi.useRealTimers();
    }
  });
});
