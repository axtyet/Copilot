import { beforeEach, describe, expect, it, vi } from "vitest";

const queueMock = vi.hoisted(() => ({
  enqueueOp: vi.fn(),
  flushOfflineQueue: vi.fn(),
}));

vi.mock("@/lib/offline-queue", () => ({
  enqueueOp: queueMock.enqueueOp,
  flushOfflineQueue: queueMock.flushOfflineQueue,
}));

import {
  flushPendingOfflineOps,
  updateEntryReadStatus,
  updateEntryStarred,
} from "@/api";

function enableOffline(): void {
  localStorage.setItem(
    "krss_offline_cache_settings",
    JSON.stringify({ enabled: true, retentionDays: 30, maxEntries: 200, maxMB: 200 }),
  );
}

describe("离线写队列包装（api/index.ts）", () => {
  beforeEach(() => {
    vi.restoreAllMocks();
    queueMock.enqueueOp.mockReset();
    queueMock.flushOfflineQueue.mockReset();
    localStorage.clear();
  });

  it("离线功能开启 + 网络失败：已读入队并正常 resolve", async () => {
    enableOffline();
    queueMock.enqueueOp.mockResolvedValue({
      kind: "read",
      entryId: "42",
      value: true,
      enqueuedAt: 1,
    });
    vi.spyOn(globalThis, "fetch").mockRejectedValue(new TypeError("Failed to fetch"));

    await expect(updateEntryReadStatus("42", true)).resolves.toBeUndefined();
    expect(queueMock.enqueueOp).toHaveBeenCalledWith("read", "42", true);
  });

  it("离线功能开启 + 网络失败：星标入队并正常 resolve", async () => {
    enableOffline();
    queueMock.enqueueOp.mockResolvedValue({
      kind: "starred",
      entryId: "7",
      value: false,
      enqueuedAt: 1,
    });
    vi.spyOn(globalThis, "fetch").mockRejectedValue(new TypeError("Failed to fetch"));

    await expect(updateEntryStarred("7", false)).resolves.toBeUndefined();
    expect(queueMock.enqueueOp).toHaveBeenCalledWith("starred", "7", false);
  });

  it("离线功能关闭时网络失败照常抛出、不入队", async () => {
    vi.spyOn(globalThis, "fetch").mockRejectedValue(new TypeError("Failed to fetch"));

    await expect(updateEntryReadStatus("42", true)).rejects.toThrow();
    expect(queueMock.enqueueOp).not.toHaveBeenCalled();
  });

  it("4xx 错误照常抛出、不入队", async () => {
    enableOffline();
    vi.spyOn(globalThis, "fetch").mockResolvedValue(
      new Response(JSON.stringify({ error: "bad request" }), {
        status: 400,
        headers: { "Content-Type": "application/json" },
      }),
    );

    await expect(updateEntryStarred("7", true)).rejects.toThrow();
    expect(queueMock.enqueueOp).not.toHaveBeenCalled();
  });

  it("flushPendingOfflineOps 把已读 / 星标操作回放成真实 PATCH 请求", async () => {
    const fetchMock = vi
      .spyOn(globalThis, "fetch")
      .mockResolvedValueOnce(new Response(null, { status: 204 }))
      .mockResolvedValueOnce(new Response(null, { status: 204 }));
    queueMock.flushOfflineQueue.mockImplementation(
      async (replay: (op: { kind: string; entryId: string; value: boolean }) => Promise<void>) => {
        await replay({ kind: "read", entryId: "42", value: true });
        await replay({ kind: "starred", entryId: "7", value: false });
        return 2;
      },
    );

    await expect(flushPendingOfflineOps()).resolves.toBe(2);
    expect(fetchMock).toHaveBeenNthCalledWith(
      1,
      "/api/entries/42/read",
      expect.objectContaining({ method: "PATCH", body: JSON.stringify({ read: true }) }),
    );
    expect(fetchMock).toHaveBeenNthCalledWith(
      2,
      "/api/entries/7/starred",
      expect.objectContaining({ method: "PATCH", body: JSON.stringify({ starred: false }) }),
    );
  });
});
