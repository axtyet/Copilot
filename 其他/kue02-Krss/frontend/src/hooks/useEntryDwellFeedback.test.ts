import { renderHook } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { recordEntryDwell } from "@/api";
import { useEntryDwellFeedback } from "./useEntryDwellFeedback";

vi.mock("@/api", () => ({
  recordEntryDwell: vi.fn().mockResolvedValue({ recorded: true }),
}));

describe("useEntryDwellFeedback", () => {
  afterEach(() => {
    vi.useRealTimers();
    vi.mocked(recordEntryDwell).mockClear();
  });

  it("页面可见且未超时，停留满 3 秒后在离开时上报", () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2026-12-31T00:00:00Z"));
    const view = renderHook(() => useEntryDwellFeedback("entry-1"));
    vi.advanceTimersByTime(5000);
    view.unmount();
    expect(recordEntryDwell).toHaveBeenCalledWith("entry-1", 5000);
  });

  it("停留不足 3 秒不上报，entryId 为空不累计", () => {
    vi.useFakeTimers();
    vi.setSystemTime(new Date("2026-12-31T00:00:00Z"));
    const short = renderHook(() => useEntryDwellFeedback("entry-2"));
    vi.advanceTimersByTime(1500);
    short.unmount();
    expect(recordEntryDwell).not.toHaveBeenCalled();

    renderHook(() => useEntryDwellFeedback(null));
    vi.advanceTimersByTime(5000);
    expect(recordEntryDwell).not.toHaveBeenCalled();
  });
});
