import { describe, it, expect, vi, beforeEach } from "vitest";
import { renderHook, waitFor, act } from "@testing-library/react";
import type { EmbeddingStatus } from "@/types/settings";

const getEmbeddingStatus = vi.fn();
vi.mock("@/api", () => ({ getEmbeddingStatus: (...args: unknown[]) => getEmbeddingStatus(...args) }));

function status(overrides: Partial<EmbeddingStatus> = {}): EmbeddingStatus {
  return {
    configured: true,
    ready: true,
    model: "mock-embed",
    dim: 4,
    embedded: 1,
    pending: 0,
    failed: 0,
    ...overrides,
  } as EmbeddingStatus;
}

describe("useEmbeddingStatus", () => {
  beforeEach(async () => {
    vi.resetModules();
    getEmbeddingStatus.mockReset();
  });

  it("共享缓存：一个组件 refetch 更新后，另一个已挂载组件收到新数据", async () => {
    const { useEmbeddingStatus } = await import("./useEmbeddingStatus");
    getEmbeddingStatus.mockResolvedValueOnce(status({ embedded: 1 }));

    const a = renderHook(() => useEmbeddingStatus());
    const b = renderHook(() => useEmbeddingStatus({ enabled: false }));
    await waitFor(() => expect(a.result.current.data?.embedded).toBe(1));
    await waitFor(() => expect(b.result.current.data?.embedded).toBe(1));
    // 两个实例共享同一个 in-flight 请求。
    expect(getEmbeddingStatus).toHaveBeenCalledTimes(1);

    getEmbeddingStatus.mockResolvedValueOnce(status({ embedded: 42 }));
    await act(async () => {
      await a.result.current.refetch();
    });
    expect(a.result.current.data?.embedded).toBe(42);
    await waitFor(() => expect(b.result.current.data?.embedded).toBe(42));
    expect(b.result.current.isError).toBe(false);
  });

  it("失败状态广播给所有挂载组件，成功后错误清除", async () => {
    const { useEmbeddingStatus } = await import("./useEmbeddingStatus");
    getEmbeddingStatus.mockRejectedValueOnce(new Error("boom"));

    const a = renderHook(() => useEmbeddingStatus());
    const b = renderHook(() => useEmbeddingStatus());
    await waitFor(() => expect(a.result.current.isError).toBe(true));
    await waitFor(() => expect(b.result.current.isError).toBe(true));
    expect(getEmbeddingStatus).toHaveBeenCalledTimes(1);

    getEmbeddingStatus.mockResolvedValueOnce(status({ embedded: 7 }));
    await act(async () => {
      await a.result.current.refetch();
    });
    await waitFor(() => expect(b.result.current.isError).toBe(false));
    expect(b.result.current.data?.embedded).toBe(7);
  });

  it("15 秒缓存内不重复请求网络", async () => {
    const { useEmbeddingStatus } = await import("./useEmbeddingStatus");
    getEmbeddingStatus.mockResolvedValue(status({ embedded: 3 }));

    const first = renderHook(() => useEmbeddingStatus());
    await waitFor(() => expect(first.result.current.data?.embedded).toBe(3));
    first.unmount();

    const second = renderHook(() => useEmbeddingStatus());
    expect(second.result.current.data?.embedded).toBe(3);
    expect(getEmbeddingStatus).toHaveBeenCalledTimes(1);
  });
});
