import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import { QueryClient } from "@tanstack/react-query";
import {
  preflightEditFeed,
  triggerSyncSourceFeedsMetadata,
  shouldTriggerOnWindowEvent,
  SYNC_SOURCE_PREFLIGHT_WAIT_MS,
  SYNC_SOURCE_METADATA_THROTTLE_MS,
} from "./sync-source-metadata";
import type { Feed } from "@/types/api";

const triggerSyncSourceFeedsSync = vi.hoisted(() => vi.fn());

vi.mock("@/plugins/api", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/plugins/api")>();
  return { ...actual, triggerSyncSourceFeedsSync };
});

function makeFeed(sourceType: Feed["sourceType"] = "rss"): Feed {
  return {
    id: "f1",
    title: "订阅",
    url: "https://example.com/feed.xml",
    type: "article",
    sourceType,
    createdAt: "2026-01-01T00:00:00Z",
    updatedAt: "2026-01-01T00:00:00Z",
  };
}

function makeClient() {
  return new QueryClient({
    defaultOptions: { queries: { retry: false } },
  });
}

describe("triggerSyncSourceFeedsMetadata", () => {
  beforeEach(() => {
    triggerSyncSourceFeedsSync.mockReset();
  });

  it("成功同步后 invalidate feeds 查询（synced 真假都刷新缓存）", async () => {
    triggerSyncSourceFeedsSync.mockResolvedValue({
      synced: false,
      lastFeedsSyncAt: "",
      reason: "cooldown",
    });
    const client = makeClient();
    const invalidate = vi.spyOn(client, "invalidateQueries");

    await triggerSyncSourceFeedsMetadata(client);

    expect(triggerSyncSourceFeedsSync).toHaveBeenCalledTimes(1);
    expect(invalidate).toHaveBeenCalledWith({ queryKey: ["feeds"] });
  });

  it("单飞：并发调用复用同一个 promise，只发一次请求", async () => {
    triggerSyncSourceFeedsSync.mockImplementation(
      () =>
        new Promise((resolve) =>
          setTimeout(() => resolve({ synced: true, lastFeedsSyncAt: "", reason: "" }), 20),
        ),
    );
    const client = makeClient();

    const p1 = triggerSyncSourceFeedsMetadata(client);
    const p2 = triggerSyncSourceFeedsMetadata(client);
    await Promise.all([p1, p2]);

    expect(triggerSyncSourceFeedsSync).toHaveBeenCalledTimes(1);
  });

  it("请求失败静默：不向外抛错，仍 invalidate feeds", async () => {
    triggerSyncSourceFeedsSync.mockRejectedValueOnce(new Error("network down"));
    const client = makeClient();
    const invalidate = vi.spyOn(client, "invalidateQueries");

    await expect(triggerSyncSourceFeedsMetadata(client)).resolves.toBeUndefined();
    expect(invalidate).toHaveBeenCalledWith({ queryKey: ["feeds"] });
  });
});

describe("preflightEditFeed", () => {
  beforeEach(() => {
    triggerSyncSourceFeedsSync.mockReset();
  });

  it("本地 RSS / MCP：不发任何请求，立即 resolve", async () => {
    const client = makeClient();
    await preflightEditFeed(makeFeed("rss"), client);
    await preflightEditFeed(makeFeed("mcp"), client);
    expect(triggerSyncSourceFeedsSync).not.toHaveBeenCalled();
  });

  it("plugin 源：先跑轻量同步，settled 后再 resolve", async () => {
    triggerSyncSourceFeedsSync.mockResolvedValue({
      synced: true,
      lastFeedsSyncAt: "2026-12-28T00:00:00Z",
      reason: "",
    });
    const client = makeClient();
    await preflightEditFeed(makeFeed("plugin"), client);
    expect(triggerSyncSourceFeedsSync).toHaveBeenCalledTimes(1);
  });

  it("请求超过 1.5s：预检到期直接 resolve，不 abort 在途请求；晚到 settled 后仍 invalidate", async () => {
    vi.useFakeTimers();
    try {
      let resolveSync: ((value: {
        synced: boolean;
        lastFeedsSyncAt: string;
        reason: string;
      }) => void) | undefined;
      triggerSyncSourceFeedsSync.mockImplementation(
        () =>
          new Promise((resolve) => {
            resolveSync = resolve;
          }),
      );
      const client = makeClient();
      const invalidate = vi.spyOn(client, "invalidateQueries");

      const preflight = preflightEditFeed(makeFeed("plugin"), client);
      await vi.advanceTimersByTimeAsync(SYNC_SOURCE_PREFLIGHT_WAIT_MS);
      await expect(preflight).resolves.toBeUndefined();
      // 在途请求尚未返回，缓存尚未被刷新
      expect(invalidate).not.toHaveBeenCalled();

      // 晚到的回包：settled 后仍补一次 feeds 刷新
      resolveSync?.({ synced: false, lastFeedsSyncAt: "", reason: "busy" });
      await vi.advanceTimersByTimeAsync(0);
      await expect(invalidate).toHaveBeenCalledWith({ queryKey: ["feeds"] });
    } finally {
      vi.useRealTimers();
    }
  });

  it("预检请求失败：静默 resolve，不阻塞打开弹层", async () => {
    triggerSyncSourceFeedsSync.mockRejectedValueOnce(new Error("boom"));
    const client = makeClient();
    await expect(
      preflightEditFeed(makeFeed("plugin"), client),
    ).resolves.toBeUndefined();
  });
});

describe("shouldTriggerOnWindowEvent（节流 / 可见性）", () => {
  afterEach(() => {
    Reflect.deleteProperty(document, "visibilityState");
  });

  function setVisibility(state: "visible" | "hidden") {
    Object.defineProperty(document, "visibilityState", {
      configurable: true,
      get: () => state,
    });
  }

  it("页面 hidden 时不触发", () => {
    setVisibility("hidden");
    const client = makeClient();
    expect(shouldTriggerOnWindowEvent(client, 0, 10_000)).toBe(false);
  });

  it("距上次触发不足 30s 跳过", () => {
    setVisibility("visible");
    const client = makeClient();
    expect(
      shouldTriggerOnWindowEvent(client, 9_900, 10_000),
    ).toBe(false);
  });

  it("feeds 最近刷新过（dataUpdatedAt 在 30s 内）跳过", () => {
    setVisibility("visible");
    const client = makeClient();
    client.setQueryData(["feeds"], []);
    const refreshedAt = Date.now();
    expect(
      shouldTriggerOnWindowEvent(client, 0, refreshedAt + 1_000),
    ).toBe(false);
  });

  it("可见、距上次触发与 feeds 刷新都超过 30s 才放行", () => {
    setVisibility("visible");
    const client = makeClient();
    const old = 1_000;
    expect(
      shouldTriggerOnWindowEvent(client, old, old + SYNC_SOURCE_METADATA_THROTTLE_MS + 1),
    ).toBe(true);
  });
});
