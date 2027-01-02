import type { ReactNode } from "react";
import { act, renderHook } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, describe, expect, it, vi } from "vitest";
import type { SelectionType } from "@/hooks/useSelection";
import type { AppearanceViewType } from "@/types/settings";

vi.mock("@/lib/entries-query", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/lib/entries-query")>();
  return {
    ...actual,
    prefetchEntriesFirstPage: vi.fn(async () => undefined),
  };
});

import { prefetchEntriesFirstPage } from "@/lib/entries-query";
import { buildEntryListViewParams, useViewPrefetch } from "./useViewPrefetch";

const mockedPrefetch = vi.mocked(prefetchEntriesFirstPage);

function makeClient() {
  return new QueryClient({
    defaultOptions: { queries: { retry: false } },
  });
}

function wrapper(client: QueryClient) {
  return ({ children }: { children: ReactNode }) => (
    <QueryClientProvider client={client}>{children}</QueryClientProvider>
  );
}

afterEach(() => {
  vi.useRealTimers();
  mockedPrefetch.mockClear();
});

describe("buildEntryListViewParams —— 与各列表组件同口径", () => {
  const allSelection: SelectionType = { type: "all" };

  it("全部选择 + 内容类型：带 contentType 与 unreadOnly", () => {
    expect(buildEntryListViewParams(allSelection, "article", true)).toEqual({
      contentType: "article",
      unreadOnly: true,
    });
  });

  it("图片视图带 hasThumbnail: true（与 PictureMasonry 一致）", () => {
    expect(buildEntryListViewParams(allSelection, "picture", false)).toEqual({
      contentType: "picture",
      unreadOnly: false,
      hasThumbnail: true,
    });
  });

  it("订阅选择 + 常规视图：只带 feedId 与 unreadOnly（与 selectionToParams 一致）", () => {
    expect(
      buildEntryListViewParams(
        { type: "feed", feedId: "feed-1" },
        "social",
        true,
      ),
    ).toEqual({ feedId: "feed-1", unreadOnly: true });
  });
});

describe("useViewPrefetch", () => {
  const visibleViewTypes: AppearanceViewType[] = [
    "article",
    "social",
    "picture",
    "video",
    "recommended",
    "favorites",
  ];

  it("悬停预取目标视图的首屏小页；当前视图和图片视图跳过", async () => {
    const client = makeClient();
    const { result } = renderHook(
      () =>
        useViewPrefetch({
          selection: { type: "all" },
          contentType: "article",
          unreadOnly: true,
          visibleViewTypes,
        }),
      { wrapper: wrapper(client) },
    );

    await act(async () => {
      await result.current.prefetchView("social");
    });
    expect(mockedPrefetch).toHaveBeenCalledTimes(1);
    expect(mockedPrefetch).toHaveBeenCalledWith(
      client,
      { contentType: "social", unreadOnly: true },
      { firstPageSize: expect.any(Number) },
    );

    mockedPrefetch.mockClear();
    await act(async () => {
      await result.current.prefetchView("article");
      await result.current.prefetchView("picture");
    });
    expect(mockedPrefetch).not.toHaveBeenCalled();
  });

  it("在订阅视图悬停当前内容类型：按全局全部视图预取，不带当前订阅范围", async () => {
    const client = makeClient();
    const { result } = renderHook(
      () =>
        useViewPrefetch({
          selection: { type: "feed", feedId: "feed-1" },
          contentType: "article",
          unreadOnly: true,
          visibleViewTypes,
        }),
      { wrapper: wrapper(client) },
    );

    await act(async () => {
      await result.current.prefetchView("article");
    });
    expect(mockedPrefetch).toHaveBeenCalledTimes(1);
    expect(mockedPrefetch).toHaveBeenCalledWith(
      client,
      { contentType: "article", unreadOnly: true },
      { firstPageSize: expect.any(Number) },
    );
  });

  it("星标筛选态 / 收藏视图下悬停：目标仍是切过去的全局未加星列表", async () => {
    const client = makeClient();
    const { result, rerender } = renderHook(
      ({ selection, unreadOnly }: { selection: SelectionType; unreadOnly: boolean }) =>
        useViewPrefetch({
          selection,
          contentType: "article",
          unreadOnly,
          visibleViewTypes,
        }),
      {
        wrapper: wrapper(client),
        initialProps: {
          selection: { type: "all", starred: true, starredAll: true } as SelectionType,
          unreadOnly: false,
        },
      },
    );

    await act(async () => {
      await result.current.prefetchView("social");
    });
    expect(mockedPrefetch).toHaveBeenLastCalledWith(
      client,
      { contentType: "social", unreadOnly: false },
      { firstPageSize: expect.any(Number) },
    );

    mockedPrefetch.mockClear();
    rerender({
      selection: { type: "favorites" } as SelectionType,
      unreadOnly: false,
    });
    await act(async () => {
      await result.current.prefetchView("social");
    });
    // 离开收藏（无未读筛选）回到设置里记住的未读档位（默认 true）
    expect(mockedPrefetch).toHaveBeenLastCalledWith(
      client,
      { contentType: "social", unreadOnly: true },
      { firstPageSize: expect.any(Number) },
    );
  });

  it("在订阅视图空闲时也会预取当前内容类型的全局列表", async () => {
    vi.useFakeTimers();
    const originalIdle = window.requestIdleCallback;
    Object.defineProperty(window, "requestIdleCallback", {
      value: undefined,
      configurable: true,
      writable: true,
    });
    const client = makeClient();
    const { unmount } = renderHook(
      () =>
        useViewPrefetch({
          selection: { type: "feed", feedId: "feed-1" },
          contentType: "article",
          unreadOnly: true,
          visibleViewTypes,
        }),
      { wrapper: wrapper(client) },
    );

    await act(async () => {
      await vi.advanceTimersByTimeAsync(5000);
    });

    const targets = mockedPrefetch.mock.calls.map(
      (call) => call[1].contentType,
    );
    expect(targets).toEqual(["article", "social", "video"]);
    expect(mockedPrefetch.mock.calls[0]?.[1]).toEqual({
      contentType: "article",
      unreadOnly: true,
    });

    unmount();
    Object.defineProperty(window, "requestIdleCallback", {
      value: originalIdle,
      configurable: true,
      writable: true,
    });
  });

  it("空闲时依次预取其他可见视图的首屏小页（跳过图片 / 推荐 / 收藏 / 当前视图）", async () => {
    vi.useFakeTimers();
    const originalIdle = window.requestIdleCallback;
    // 走 setTimeout 回退分支，fake timers 下时间可控
    Object.defineProperty(window, "requestIdleCallback", {
      value: undefined,
      configurable: true,
      writable: true,
    });
    const client = makeClient();
    const { unmount } = renderHook(
      () =>
        useViewPrefetch({
          selection: { type: "all" },
          contentType: "article",
          unreadOnly: false,
          visibleViewTypes,
        }),
      { wrapper: wrapper(client) },
    );

    await act(async () => {
      await vi.advanceTimersByTimeAsync(4000);
    });

    const targets = mockedPrefetch.mock.calls.map(
      (call) => call[1].contentType,
    );
    expect(targets).toEqual(["social", "video"]);

    unmount();
    Object.defineProperty(window, "requestIdleCallback", {
      value: originalIdle,
      configurable: true,
      writable: true,
    });
  });

  it("空闲预载中途页面隐藏会暂停，恢复可见后继续剩余目标", async () => {
    vi.useFakeTimers();
    const originalIdle = window.requestIdleCallback;
    Object.defineProperty(window, "requestIdleCallback", {
      value: undefined,
      configurable: true,
      writable: true,
    });
    let visibility: DocumentVisibilityState = "visible";
    const originalVisibility = Object.getOwnPropertyDescriptor(
      document,
      "visibilityState",
    );
    Object.defineProperty(document, "visibilityState", {
      configurable: true,
      get: () => visibility,
    });
    const client = makeClient();
    const { unmount } = renderHook(
      () =>
        useViewPrefetch({
          selection: { type: "all" },
          contentType: "article",
          unreadOnly: false,
          visibleViewTypes,
        }),
      { wrapper: wrapper(client) },
    );

    // 先跑完第一项（social），第二项（video）还在 350ms 间隔里
    await act(async () => {
      await vi.advanceTimersByTimeAsync(1400);
    });
    expect(mockedPrefetch.mock.calls.map((c) => c[1].contentType)).toEqual([
      "social",
    ]);

    visibility = "hidden";
    document.dispatchEvent(new Event("visibilitychange"));
    await act(async () => {
      await vi.advanceTimersByTimeAsync(5000);
    });
    expect(mockedPrefetch.mock.calls.map((c) => c[1].contentType)).toEqual([
      "social",
    ]);

    visibility = "visible";
    document.dispatchEvent(new Event("visibilitychange"));
    await act(async () => {
      await vi.advanceTimersByTimeAsync(1000);
    });
    expect(mockedPrefetch.mock.calls.map((c) => c[1].contentType)).toEqual([
      "social",
      "video",
    ]);

    unmount();
    if (originalVisibility) {
      Object.defineProperty(document, "visibilityState", originalVisibility);
    }
    Object.defineProperty(window, "requestIdleCallback", {
      value: originalIdle,
      configurable: true,
      writable: true,
    });
  });
});
