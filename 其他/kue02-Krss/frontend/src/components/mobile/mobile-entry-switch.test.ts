import { act, renderHook } from "@testing-library/react";
import { describe, expect, it } from "vitest";
import {
  getMobileEntrySwitchDirection,
  setMobileEntrySwitchDirection,
  useMobileEntrySwitchDirection,
} from "./mobile-entry-switch";

describe("mobile-entry-switch store", () => {
  it("写入方向会通知订阅的 hook，卸载后不再通知也不报错", () => {
    setMobileEntrySwitchDirection("next");
    const { result, unmount } = renderHook(() => useMobileEntrySwitchDirection());
    expect(result.current).toBe("next");

    act(() => setMobileEntrySwitchDirection("previous"));
    expect(result.current).toBe("previous");
    expect(getMobileEntrySwitchDirection()).toBe("previous");

    act(() => setMobileEntrySwitchDirection("previous"));
    expect(result.current).toBe("previous");

    unmount();
    act(() => setMobileEntrySwitchDirection("next"));
    expect(getMobileEntrySwitchDirection()).toBe("next");
  });
});