import { describe, it, expect, vi, beforeEach } from "vitest";
import { renderHook } from "@testing-library/react";
import {
  useEntryOpenFeedback,
  useEntryReadCompleteFeedback,
  markReadCompleteOnce,
} from "./useEntryFeedback";
import { openEntry, markEntryReadComplete } from "@/api";

vi.mock("@/api", () => ({
  openEntry: vi.fn(async () => ({
    entryId: "e1",
    openCount: 1,
    openedAt: "2026-12-23T00:00:00Z",
  })),
  markEntryReadComplete: vi.fn(async () => ({
    entryId: "e1",
    readCompleted: true,
    read: true,
  })),
}));

beforeEach(() => {
  vi.clearAllMocks();
});

function makeScrollNode() {
  return {
    scrollTop: 900,
    scrollHeight: 1000,
    clientHeight: 100,
    addEventListener: vi.fn(),
    removeEventListener: vi.fn(),
  } as unknown as HTMLElement;
}

describe("useEntryOpenFeedback", () => {
  it("挂载时上报一次打开，同一条目再次挂载不重复上报", () => {
    const { rerender } = renderHook(({ id }) => useEntryOpenFeedback(id), {
      initialProps: { id: "e1" },
    });
    expect(openEntry).toHaveBeenCalledTimes(1);
    expect(openEntry).toHaveBeenCalledWith("e1");

    rerender({ id: "e1" });
    expect(openEntry).toHaveBeenCalledTimes(1);
  });
});

describe("useEntryReadCompleteFeedback", () => {
  it("滚动到 ≥90% 上报一次读完", () => {
    const node = makeScrollNode();
    renderHook(({ id }) => useEntryReadCompleteFeedback(id, node), {
      initialProps: { id: "e2" },
    });
    expect(markEntryReadComplete).toHaveBeenCalledTimes(1);
    expect(markEntryReadComplete).toHaveBeenCalledWith("e2");
  });

  it("未到 90% 不上报读完", () => {
    const node = {
      ...makeScrollNode(),
      scrollTop: 500,
      scrollHeight: 1000,
      clientHeight: 100,
    } as unknown as HTMLElement;
    renderHook(({ id }) => useEntryReadCompleteFeedback(id, node), {
      initialProps: { id: "e-under90" },
    });
    expect(markEntryReadComplete).not.toHaveBeenCalled();
  });
});

describe("markReadCompleteOnce", () => {
  it("每会话每条只上报一次", () => {
    markReadCompleteOnce("e3");
    markReadCompleteOnce("e3");
    expect(markEntryReadComplete).toHaveBeenCalledTimes(1);
  });
});
