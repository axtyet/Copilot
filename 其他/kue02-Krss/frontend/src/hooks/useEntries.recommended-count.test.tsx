import type { ReactNode } from "react";
import { act, renderHook, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { beforeEach, describe, expect, it, vi } from "vitest";

const apiMocks = vi.hoisted(() => ({
  listEntries: vi.fn(),
  getEntry: vi.fn(),
  updateEntryReadStatus: vi.fn(() => Promise.resolve()),
  updateManyEntryReadStatus: vi.fn(() => Promise.resolve()),
  updateEntryStarred: vi.fn(() => Promise.resolve()),
  markAllAsRead: vi.fn(() => Promise.resolve()),
  getUnreadCounts: vi.fn(),
  getStarredCount: vi.fn(),
  countEntries: vi.fn(),
}));

vi.mock("@/api", () => apiMocks);

import { resetDeferredRemovals } from "@/components/entry-list/deferred-removal";
import {
  useMarkAllAsRead,
  useMarkAsRead,
  useMarkManyAsRead,
  useRecommendedCount,
} from "./useEntries";

function makeClient() {
  return new QueryClient({
    defaultOptions: {
      queries: { retry: false },
      mutations: { retry: false },
    },
  });
}

function wrapper(client: QueryClient) {
  return ({ children }: { children: ReactNode }) => (
    <QueryClientProvider client={client}>{children}</QueryClientProvider>
  );
}

describe("issue #19：已读操作必须让推荐计数角标缓存失效", () => {
  beforeEach(() => {
    resetDeferredRemovals();
    apiMocks.updateEntryReadStatus.mockClear();
    apiMocks.updateManyEntryReadStatus.mockClear();
    apiMocks.markAllAsRead.mockClear();
    apiMocks.countEntries.mockReset();
    apiMocks.countEntries
      .mockResolvedValueOnce({ count: 5, feedCounts: { f1: 5 } })
      .mockResolvedValueOnce({ count: 0, feedCounts: {} });
  });

  it("单条标已读（点开条目 skipInvalidate:true）后推荐角标重拉为服务端值", async () => {
    const client = makeClient();
    const { result } = renderHook(
      () => ({
        recommended: useRecommendedCount(true),
        markRead: useMarkAsRead(),
      }),
      { wrapper: wrapper(client) },
    );

    await waitFor(() =>
      expect(result.current.recommended.data?.count).toBe(5),
    );
    expect(result.current.recommended.data?.feedCounts).toEqual({ f1: 5 });

    await act(async () => {
      result.current.markRead.mutate({
        id: "a",
        read: true,
        skipInvalidate: true,
      });
    });

    // 不失效的话角标会停在 5（issue #19：直到刷新 / 重新聚焦才归零）。
    await waitFor(() =>
      expect(result.current.recommended.data?.count).toBe(0),
    );
    expect(result.current.recommended.data?.feedCounts).toEqual({});
    expect(apiMocks.countEntries).toHaveBeenCalledTimes(2);
  });

  it("批量标已读（滚动标已读 skipInvalidate:true）后推荐角标重拉", async () => {
    const client = makeClient();
    const { result } = renderHook(
      () => ({
        recommended: useRecommendedCount(true),
        markMany: useMarkManyAsRead(),
      }),
      { wrapper: wrapper(client) },
    );

    await waitFor(() =>
      expect(result.current.recommended.data?.count).toBe(5),
    );

    await act(async () => {
      result.current.markMany.mutate({
        ids: ["a", "b"],
        read: true,
        skipInvalidate: true,
      });
    });

    await waitFor(() =>
      expect(result.current.recommended.data?.count).toBe(0),
    );
    expect(apiMocks.countEntries).toHaveBeenCalledTimes(2);
  });

  it("批量「全部已读」后推荐角标重拉（并存计数缓存时不抛错、列表照常 patch）", async () => {
    const client = makeClient();
    client.setQueryData(["entries", { unreadOnly: true, contentType: "article" }], {
      pages: [
        {
          entries: [
            {
              id: "a",
              feedId: "f1",
              title: "entry a",
              read: false,
              starred: false,
            },
          ],
          hasMore: false,
        },
      ],
    });
    const { result } = renderHook(
      () => ({
        recommended: useRecommendedCount(true),
        markAll: useMarkAllAsRead(),
      }),
      { wrapper: wrapper(client) },
    );

    await waitFor(() =>
      expect(result.current.recommended.data?.count).toBe(5),
    );

    await act(async () => {
      result.current.markAll.mutate({ contentType: "article" });
    });

    await waitFor(() =>
      expect(result.current.recommended.data?.count).toBe(0),
    );
    expect(apiMocks.countEntries).toHaveBeenCalledTimes(2);
    // onSuccess 完整执行：列表缓存里的未读条目已就地置已读
    const list = client.getQueryData<{
      pages: { entries: { id: string; read: boolean }[] }[];
    }>(["entries", { unreadOnly: true, contentType: "article" }]);
    expect(list?.pages[0]?.entries[0]?.read).toBe(true);
  });

  it("标已读只失效计数查询，不重拉条目列表", async () => {
    const client = makeClient();
    const invalidateSpy = vi.spyOn(client, "invalidateQueries");
    const { result } = renderHook(
      () => ({
        recommended: useRecommendedCount(true),
        markRead: useMarkAsRead(),
      }),
      { wrapper: wrapper(client) },
    );

    await waitFor(() =>
      expect(result.current.recommended.data?.count).toBe(5),
    );

    await act(async () => {
      result.current.markRead.mutate({ id: "a", read: true });
    });

    expect(invalidateSpy).toHaveBeenCalledWith({
      queryKey: ["entries", "count"],
    });
    expect(invalidateSpy).not.toHaveBeenCalledWith({ queryKey: ["entries"] });
  });
});