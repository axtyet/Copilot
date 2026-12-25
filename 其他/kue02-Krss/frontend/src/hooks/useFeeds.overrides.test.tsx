import { describe, it, expect, vi, beforeEach } from "vitest";
import { renderHook, act } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import type { ReactNode } from "react";
import { useUpdateFeedsOverrides } from "./useFeeds";
import * as api from "@/api";

// 只关心批量覆盖对接口的调用形态，其它 API 一律 mock 掉
vi.mock("@/api", () => ({
  updateFeedAI: vi.fn(),
  updateFeedProxy: vi.fn(),
}));

// useProxySources 只用来取 query key，避免连带拉取
vi.mock("@/hooks/useProxySources", () => ({
  PROXY_SOURCES_QUERY_KEY: ["proxy-sources"],
}));

function wrapper({ children }: { children: ReactNode }) {
  const queryClient = new QueryClient({
    defaultOptions: { mutations: { retry: false }, queries: { retry: false } },
  });
  return (
    <QueryClientProvider client={queryClient}>{children}</QueryClientProvider>
  );
}

const mockAI = vi.mocked(api.updateFeedAI);
const mockProxy = vi.mocked(api.updateFeedProxy);

beforeEach(() => {
  mockAI.mockReset().mockResolvedValue({} as never);
  mockProxy.mockReset().mockResolvedValue({} as never);
});

describe("useUpdateFeedsOverrides", () => {
  it("四个 AI 行全为「不修改」时：完全不发 AI 请求（避免空对象清空覆盖），只改代理", async () => {
    const { result } = renderHook(() => useUpdateFeedsOverrides(), { wrapper });

    await act(async () => {
      await result.current.mutateAsync({
        feedIds: ["f1", "f2"],
        autoTranslate: undefined,
        autoSummary: undefined,
        qualityAutoScore: undefined,
        readerMode: undefined,
        isR18: undefined,
        proxyMode: "direct",
      });
    });

    // 关键：后端把 nil 当「清空覆盖」，所以空对象 AI 请求绝不能发
    expect(mockAI).not.toHaveBeenCalled();
    expect(mockProxy).toHaveBeenCalledTimes(2);
    expect(mockProxy).toHaveBeenCalledWith("f1", { mode: "direct" });
  });

  it("R18 与代理为「不修改」时：AI 请求体不含 isR18 键，且不调用代理接口", async () => {
    const { result } = renderHook(() => useUpdateFeedsOverrides(), { wrapper });

    await act(async () => {
      await result.current.mutateAsync({
        feedIds: ["f1", "f2"],
        autoTranslate: undefined,
        autoSummary: undefined,
        qualityAutoScore: undefined,
        readerMode: undefined,
        isR18: undefined,
        proxyMode: undefined,
      });
    });

    // 全都不修改：既不发 AI 请求，也不发代理请求
    expect(mockAI).not.toHaveBeenCalled();
    expect(mockProxy).not.toHaveBeenCalled();
  });

  it("有 AI 改动时：AI 请求体不含 isR18 键（不修改），且不调用代理接口", async () => {
    const { result } = renderHook(() => useUpdateFeedsOverrides(), { wrapper });

    await act(async () => {
      await result.current.mutateAsync({
        feedIds: ["f1", "f2"],
        autoTranslate: true,
        autoSummary: undefined,
        qualityAutoScore: undefined,
        readerMode: undefined,
        isR18: undefined,
        proxyMode: undefined,
      });
    });

    expect(mockAI).toHaveBeenCalledTimes(2);
    for (const call of mockAI.mock.calls) {
      const payload = call[1] as Record<string, unknown>;
      // undefined 会被 JSON.stringify 省略；这里断言键确实不存在
      expect("isR18" in JSON.parse(JSON.stringify(payload))).toBe(false);
    }
    expect(mockProxy).not.toHaveBeenCalled();
  });

  it("代理选择非「不修改」时：对每个订阅调用一次代理接口，mode 正确", async () => {
    const { result } = renderHook(() => useUpdateFeedsOverrides(), { wrapper });

    await act(async () => {
      await result.current.mutateAsync({
        feedIds: ["f1", "f2"],
        autoTranslate: true,
        isR18: true,
        proxyMode: "direct",
      });
    });

    expect(mockProxy).toHaveBeenCalledTimes(2);
    expect(mockProxy).toHaveBeenCalledWith("f1", { mode: "direct" });
    expect(mockProxy).toHaveBeenCalledWith("f2", { mode: "direct" });
    // isR18=true 会出现在 AI 请求体里
    const payload = mockAI.mock.calls[0]![1] as Record<string, unknown>;
    expect(JSON.parse(JSON.stringify(payload)).isR18).toBe(true);
  });

  it("部分订阅失败时返回成功/失败统计，且不抛错", async () => {
    mockAI.mockImplementation(((id: string) =>
      id === "f1"
        ? Promise.resolve({} as never)
        : Promise.reject(new Error("boom"))) as never);

    const { result } = renderHook(() => useUpdateFeedsOverrides(), { wrapper });

    let res: Awaited<ReturnType<typeof result.current.mutateAsync>> | undefined;
    await act(async () => {
      res = await result.current.mutateAsync({
        feedIds: ["f1", "f2"],
        autoTranslate: true,
      });
    });

    expect(res).toEqual({ total: 2, succeeded: 1, failed: 1 });
  });
});
