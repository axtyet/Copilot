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
  updateFeed: vi.fn(),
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
const mockFeed = vi.mocked(api.updateFeed);

beforeEach(() => {
  mockAI.mockReset().mockResolvedValue({} as never);
  mockProxy.mockReset().mockResolvedValue({} as never);
  mockFeed.mockReset().mockResolvedValue({} as never);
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
        articleMode: undefined,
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
        articleMode: undefined,
        isR18: undefined,
        proxyMode: undefined,
      });
    });

    // 全都不修改：既不发 AI 请求，也不发代理请求
    expect(mockAI).not.toHaveBeenCalled();
    expect(mockProxy).not.toHaveBeenCalled();
  });

  it("只改 R18 时：仍发 AI 请求且请求体只带 isR18，不调用代理接口", async () => {
    const { result } = renderHook(() => useUpdateFeedsOverrides(), { wrapper });

    await act(async () => {
      await result.current.mutateAsync({
        feedIds: ["f1", "f2"],
        autoTranslate: undefined,
        autoSummary: undefined,
        qualityAutoScore: undefined,
        articleMode: undefined,
        isR18: true,
        proxyMode: undefined,
      });
    });

    expect(mockAI).toHaveBeenCalledTimes(2);
    for (const call of mockAI.mock.calls) {
      const payload = JSON.parse(
        JSON.stringify(call[1] as Record<string, unknown>),
      ) as Record<string, unknown>;
      expect(payload).toEqual({ isR18: true });
    }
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
        articleMode: undefined,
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

  it("插件字段局部更新：逐订阅调用 PUT，只带 title 与局部 syncFields；不误写 AI/代理", async () => {
    const { result } = renderHook(() => useUpdateFeedsOverrides(), { wrapper });

    let res: Awaited<ReturnType<typeof result.current.mutateAsync>> | undefined;
    await act(async () => {
      res = await result.current.mutateAsync({
        feedIds: [],
        pluginUpdates: [
          {
            id: "f1",
            title: "订阅一",
            folderId: "folder-1",
            syncFields: { scraper_rules: "新规则" },
          },
          { id: "f2", title: "订阅二", syncFields: { scraper_rules: "" } },
        ],
      });
    });

    expect(res).toEqual({ total: 2, succeeded: 2, failed: 0 });
    expect(mockAI).not.toHaveBeenCalled();
    expect(mockProxy).not.toHaveBeenCalled();
    expect(mockFeed).toHaveBeenCalledTimes(2);
    expect(mockFeed).toHaveBeenCalledWith("f1", {
      title: "订阅一",
      folderId: "folder-1",
      syncFields: { scraper_rules: "新规则" },
    });
    expect(mockFeed).toHaveBeenCalledWith("f2", {
      title: "订阅二",
      syncFields: { scraper_rules: "" },
    });
  });

  it("同一订阅既有 AI/代理又有插件字段时都落到该订阅；仅插件变化的订阅不受 AI 覆盖影响", async () => {
    const { result } = renderHook(() => useUpdateFeedsOverrides(), { wrapper });

    let res: Awaited<ReturnType<typeof result.current.mutateAsync>> | undefined;
    await act(async () => {
      res = await result.current.mutateAsync({
        feedIds: ["f1"],
        autoTranslate: true,
        proxyMode: "direct",
        pluginUpdates: [
          { id: "f1", title: "订阅一", syncFields: { scraper_rules: "新" } },
          { id: "f2", title: "订阅二", syncFields: { scraper_rules: "新" } },
        ],
      });
    });

    expect(res).toEqual({ total: 2, succeeded: 2, failed: 0 });
    expect(mockAI).toHaveBeenCalledTimes(1);
    expect(mockAI).toHaveBeenCalledWith("f1", expect.objectContaining({ autoTranslate: true }));
    expect(mockProxy).toHaveBeenCalledTimes(1);
    expect(mockProxy).toHaveBeenCalledWith("f1", { mode: "direct" });
    expect(mockFeed).toHaveBeenCalledTimes(2);
    expect(mockFeed).toHaveBeenCalledWith("f1", {
      title: "订阅一",
      syncFields: { scraper_rules: "新" },
    });
    expect(mockFeed).toHaveBeenCalledWith("f2", {
      title: "订阅二",
      syncFields: { scraper_rules: "新" },
    });
  });

  it("插件逐订阅 PUT 部分失败不中断其余，统计失败条数", async () => {
    mockFeed.mockImplementation(((id: string) =>
      id === "f2"
        ? Promise.reject(new Error("upstream failed"))
        : Promise.resolve({} as never)) as never);
    const { result } = renderHook(() => useUpdateFeedsOverrides(), { wrapper });

    let res: Awaited<ReturnType<typeof result.current.mutateAsync>> | undefined;
    await act(async () => {
      res = await result.current.mutateAsync({
        feedIds: [],
        pluginUpdates: [
          { id: "f1", title: "订阅一", syncFields: { scraper_rules: "新" } },
          { id: "f2", title: "订阅二", syncFields: { scraper_rules: "新" } },
          { id: "f3", title: "订阅三", syncFields: { scraper_rules: "新" } },
        ],
      });
    });

    expect(res).toEqual({ total: 3, succeeded: 2, failed: 1 });
    expect(mockFeed).toHaveBeenCalledTimes(3);
  });

  it("批量插件更新限制并发（不超过 4 条同时进行），避免打爆上游", async () => {
    let active = 0;
    let maxActive = 0;
    mockFeed.mockImplementation((async () => {
      active += 1;
      maxActive = Math.max(maxActive, active);
      await new Promise((resolve) => setTimeout(resolve, 5));
      active -= 1;
      return {} as never;
    }) as never);
    const { result } = renderHook(() => useUpdateFeedsOverrides(), { wrapper });

    let res: Awaited<ReturnType<typeof result.current.mutateAsync>> | undefined;
    await act(async () => {
      res = await result.current.mutateAsync({
        feedIds: [],
        pluginUpdates: Array.from({ length: 10 }, (_, i) => ({
          id: `f${i + 1}`,
          title: `订阅 ${i + 1}`,
          syncFields: { scraper_rules: "新" },
        })),
      });
    });

    expect(res).toEqual({ total: 10, succeeded: 10, failed: 0 });
    expect(mockFeed).toHaveBeenCalledTimes(10);
    expect(maxActive).toBeLessThanOrEqual(4);
    expect(maxActive).toBeGreaterThan(1);
  });
});
