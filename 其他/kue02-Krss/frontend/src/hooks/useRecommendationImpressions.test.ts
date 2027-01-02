import { useRef } from "react";
import { act, renderHook } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { recordRecommendationImpressions } from "@/api";
import {
  resetRecommendationImpressionsForTest,
  useRecommendationImpressions,
} from "./useRecommendationImpressions";

vi.mock("@/api", () => ({
  recordRecommendationImpressions: vi.fn().mockResolvedValue({ recorded: 1 }),
}));

type ObserverCallback = (entries: Array<{ target: Element; isIntersecting: boolean }>) => void;
let observerCallback: ObserverCallback | null = null;

class FakeIntersectionObserver {
  constructor(callback: ObserverCallback) {
    observerCallback = callback;
  }
  observe() {}
  disconnect() {}
}

describe("useRecommendationImpressions", () => {
  beforeEach(() => {
    resetRecommendationImpressionsForTest();
    vi.mocked(recordRecommendationImpressions).mockClear();
    observerCallback = null;
    vi.stubGlobal("IntersectionObserver", FakeIntersectionObserver);
  });

  afterEach(() => {
    vi.useRealTimers();
    vi.unstubAllGlobals();
    document.body.innerHTML = "";
  });

  it("露出一半的条目合并成一批上报，且同一会话不重复上报", async () => {
    vi.useFakeTimers();
    const root = document.createElement("div");
    root.innerHTML = '<div data-entry-id="e1"></div><div data-entry-id="e2"></div>';
    document.body.appendChild(root);

    renderHook(() => {
      const ref = useRef<HTMLDivElement | null>(root);
      useRecommendationImpressions(ref, true);
    });
    const nodes = root.querySelectorAll("[data-entry-id]");
    expect(observerCallback).not.toBeNull();

    act(() => {
      observerCallback?.([
        { target: nodes[0]!, isIntersecting: true },
        { target: nodes[1]!, isIntersecting: true },
      ]);
    });
    await act(async () => {
      await vi.advanceTimersByTimeAsync(400);
    });
    expect(recordRecommendationImpressions).toHaveBeenCalledWith(["e1", "e2"]);

    act(() => {
      observerCallback?.([{ target: nodes[0]!, isIntersecting: true }]);
    });
    await act(async () => {
      await vi.advanceTimersByTimeAsync(400);
    });
    expect(recordRecommendationImpressions).toHaveBeenCalledTimes(1);
    root.remove();
  });

  it("上报失败后会重新入队并在退避后重试", async () => {
    vi.useFakeTimers();
    vi.mocked(recordRecommendationImpressions)
      .mockRejectedValueOnce(new Error("network"))
      .mockResolvedValueOnce({ recorded: 1 });
    const root = document.createElement("div");
    root.innerHTML = '<div data-entry-id="e9"></div>';
    document.body.appendChild(root);
    renderHook(() => {
      const ref = useRef<HTMLDivElement | null>(root);
      useRecommendationImpressions(ref, true);
    });
    act(() => {
      observerCallback?.([{ target: root.querySelector("[data-entry-id]")!, isIntersecting: true }]);
    });
    await act(async () => {
      await vi.advanceTimersByTimeAsync(400);
    });
    expect(recordRecommendationImpressions).toHaveBeenCalledTimes(1);
    await act(async () => {
      await vi.advanceTimersByTimeAsync(2400);
    });
    expect(recordRecommendationImpressions).toHaveBeenCalledTimes(2);
    expect(recordRecommendationImpressions).toHaveBeenLastCalledWith(["e9"]);
    root.remove();
  });

  it("持续失败最多重试 2 次且卸载后停止", async () => {
    vi.useFakeTimers();
    vi.mocked(recordRecommendationImpressions).mockRejectedValue(new Error("offline"));
    const root = document.createElement("div");
    root.innerHTML = '<div data-entry-id="e10"></div>';
    document.body.appendChild(root);
    const view = renderHook(() => {
      const ref = useRef<HTMLDivElement | null>(root);
      useRecommendationImpressions(ref, true);
    });
    act(() => {
      observerCallback?.([{ target: root.querySelector("[data-entry-id]")!, isIntersecting: true }]);
    });
    await act(async () => {
      await vi.advanceTimersByTimeAsync(20000);
    });
    expect(recordRecommendationImpressions).toHaveBeenCalledTimes(3);
    view.unmount();
    await act(async () => {
      await vi.advanceTimersByTimeAsync(10000);
    });
    expect(recordRecommendationImpressions).toHaveBeenCalledTimes(3);
    root.remove();
  });

  it("未启用时不观察也不上报", () => {
    const root = document.createElement("div");
    renderHook(() => {
      const ref = useRef<HTMLDivElement | null>(root);
      useRecommendationImpressions(ref, false);
    });
    expect(observerCallback).toBeNull();
  });
});
