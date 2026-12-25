import { describe, it, expect, vi, beforeEach } from "vitest";
import { renderHook } from "@testing-library/react";

/**
 * 用 hoisted 的共享状态给两个 hook 依赖打桩：
 * - `useUISettingKey("r18Protection")` → state.protection
 * - `useFeeds()` → state.feeds（模拟 react-query 的 `{ data }`）
 * 这样单测不需要真挂 QueryClientProvider。
 */
const state = vi.hoisted(() => ({
  protection: true as boolean,
  feeds: { data: [] as { id: string; isR18?: boolean }[] | undefined },
}));

vi.mock("@/hooks/useUISettings", () => ({
  useUISettingKey: () => state.protection,
}));

vi.mock("@/hooks/useFeeds", () => ({
  useFeeds: () => state.feeds,
}));

import { useIsR18 } from "./useIsR18";

describe("useIsR18", () => {
  beforeEach(() => {
    state.protection = true;
    state.feeds = { data: [] };
  });

  it("开关开 + 订阅 isR18=true → true", () => {
    state.feeds = { data: [{ id: "f1", isR18: true }] };
    const { result } = renderHook(() => useIsR18("f1"));
    expect(result.current).toBe(true);
  });

  it("全局开关关 → 恒为 false（即便订阅是 R18）", () => {
    state.protection = false;
    state.feeds = { data: [{ id: "f1", isR18: true }] };
    const { result } = renderHook(() => useIsR18("f1"));
    expect(result.current).toBe(false);
  });

  it("订阅 isR18=false/缺省 → false", () => {
    state.feeds = { data: [{ id: "f1" }] };
    const { result } = renderHook(() => useIsR18("f1"));
    expect(result.current).toBe(false);
  });

  it("feeds 尚未加载 → 放行（false，避免闪现模糊）", () => {
    state.feeds = { data: undefined };
    const { result } = renderHook(() => useIsR18("f1"));
    expect(result.current).toBe(false);
  });

  it("没有 feedId → false", () => {
    state.feeds = { data: [{ id: "f1", isR18: true }] };
    const { result } = renderHook(() => useIsR18(undefined));
    expect(result.current).toBe(false);
  });
});
