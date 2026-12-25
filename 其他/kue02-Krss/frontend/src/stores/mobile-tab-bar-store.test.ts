import { act, renderHook } from "@testing-library/react";
import { afterEach, describe, expect, it } from "vitest";
import {
  getMobileTabBarHidden,
  setMobileTabBarHidden,
  useMobileTabBarHidden,
} from "./mobile-tab-bar-store";

describe("mobile-tab-bar-store", () => {
  afterEach(() => {
    setMobileTabBarHidden(false);
  });

  it("tab 显隐状态变化会同步给订阅的迷你播放条", () => {
    const { result } = renderHook(() => useMobileTabBarHidden());
    expect(result.current).toBe(false);

    act(() => setMobileTabBarHidden(true));
    expect(result.current).toBe(true);
    expect(getMobileTabBarHidden()).toBe(true);

    act(() => setMobileTabBarHidden(false));
    expect(result.current).toBe(false);
  });
});