import { describe, it, expect, vi, beforeEach } from "vitest";
import { act, renderHook, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import type { ReactNode } from "react";
import {
  resetRecommendationAutoForTests,
  useRecommendationAuto,
} from "./useRecommendationAuto";
import { rescoreDecisions } from "@/api";
import type { RecommendationMeta } from "@/types/api";

vi.mock("@/api", () => ({
  rescoreDecisions: vi.fn(async () => ({ queued: 0 })),
}));

function makeRecommendation(
  overrides: Partial<RecommendationMeta> = {},
): RecommendationMeta {
  return {
    decided: 0,
    total: 0,
    candidateTotal: 0,
    profileEmpty: false,
    basic: false,
    ...overrides,
  };
}

function setup(
  recommendation: RecommendationMeta | undefined,
  enabled = true,
) {
  const queryClient = new QueryClient({
    defaultOptions: { queries: { retry: false } },
  });
  const invalidateSpy = vi.spyOn(queryClient, "invalidateQueries");
  const wrapper = ({ children }: { children: ReactNode }) => (
    <QueryClientProvider client={queryClient}>{children}</QueryClientProvider>
  );
  const hook = renderHook(
    (props: { recommendation: RecommendationMeta | undefined; enabled: boolean }) =>
      useRecommendationAuto(props.recommendation, props.enabled),
    {
      initialProps: { recommendation, enabled },
      wrapper,
    },
  );
  return { ...hook, queryClient, invalidateSpy };
}

beforeEach(() => {
  vi.clearAllMocks();
  resetRecommendationAutoForTests();
  try {
    sessionStorage.clear();
  } catch {
    // ignore
  }
});

describe("useRecommendationAuto", () => {
  it("画像已配但尚未判定：自动重判一次，重复渲染不重复触发", async () => {
    const { rerender } = setup(
      makeRecommendation({ decided: 0, candidateTotal: 10, total: 10 }),
    );
    await waitFor(() => expect(rescoreDecisions).toHaveBeenCalledTimes(1));
    rerender({
      recommendation: makeRecommendation({
        decided: 0,
        candidateTotal: 10,
        total: 10,
      }),
      enabled: true,
    });
    expect(rescoreDecisions).toHaveBeenCalledTimes(1);
  });

  it("画像为空：不触发重判，3 秒后补拉推荐列表（含生效后的新画像）", async () => {
    vi.useFakeTimers();
    try {
      const { invalidateSpy } = setup(
        makeRecommendation({ profileEmpty: true, basic: true }),
      );
      expect(rescoreDecisions).not.toHaveBeenCalled();
      act(() => {
        vi.advanceTimersByTime(2999);
      });
      expect(invalidateSpy).not.toHaveBeenCalled();
      act(() => {
        vi.advanceTimersByTime(1);
      });
      expect(invalidateSpy).toHaveBeenCalledTimes(1);
      const predicate = invalidateSpy.mock.calls[0]?.[0]?.predicate;
      expect(typeof predicate).toBe("function");
      expect(
        predicate?.({
          queryKey: ["entries", { contentType: "recommended" }],
        } as never),
      ).toBe(true);
      expect(
        predicate?.({
          queryKey: ["entries", { contentType: "articles" }],
        } as never),
      ).toBe(false);
    } finally {
      vi.useRealTimers();
    }
  });

  it("未启用（不在推荐视图）时不触发重判也不补拉", async () => {
    vi.useFakeTimers();
    try {
      const { invalidateSpy } = setup(
        makeRecommendation({ decided: 0, candidateTotal: 5, total: 5 }),
        false,
      );
      await act(async () => {
        vi.advanceTimersByTime(3500);
      });
      expect(rescoreDecisions).not.toHaveBeenCalled();
      expect(invalidateSpy).not.toHaveBeenCalled();
    } finally {
      vi.useRealTimers();
    }
  });

  it("已判定后复位去重；判定数再次归零时还能触发一次重判", async () => {
    const { rerender } = setup(
      makeRecommendation({ decided: 5, candidateTotal: 10, total: 10 }),
    );
    expect(rescoreDecisions).not.toHaveBeenCalled();
    rerender({
      recommendation: makeRecommendation({
        decided: 0,
        candidateTotal: 10,
        total: 10,
      }),
      enabled: true,
    });
    await waitFor(() => expect(rescoreDecisions).toHaveBeenCalledTimes(1));
  });
});
