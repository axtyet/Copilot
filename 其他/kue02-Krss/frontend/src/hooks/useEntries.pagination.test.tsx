import type { ReactNode } from "react";
import { act, renderHook, waitFor } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { beforeEach, describe, expect, it, vi } from "vitest";
import type { Entry, EntryListResponse } from "@/types/api";

vi.mock("@/api", () => ({
  listEntries: vi.fn(),
  getEntry: vi.fn(),
  updateEntryReadStatus: vi.fn(() => Promise.resolve()),
  updateManyEntryReadStatus: vi.fn(() => Promise.resolve()),
  updateEntryStarred: vi.fn(() => Promise.resolve()),
  markAllAsRead: vi.fn(() => Promise.resolve()),
  getUnreadCounts: vi.fn(),
}));

import { listEntries } from "@/api";
import { useEntriesInfinite } from "./useEntries";

function makeEntry(id: string, overrides: Partial<Entry> = {}): Entry {
  return {
    id,
    feedId: "f1",
    title: `entry ${id}`,
    url: `https://example.com/${id}`,
    content: "content",
    read: false,
    starred: false,
    muted: false,
    createdAt: "2026-11-23T00:00:00Z",
    updatedAt: "2026-11-23T00:00:00Z",
    ...overrides,
  } as unknown as Entry;
}

function makeResponse(
  entries: Entry[],
  hasMore: boolean,
): EntryListResponse {
  return { entries, hasMore, total: hasMore ? 100 : entries.length };
}

function wrapper(client: QueryClient) {
  return ({ children }: { children: ReactNode }) => (
    <QueryClientProvider client={client}>{children}</QueryClientProvider>
  );
}

function makeClient() {
  return new QueryClient({
    defaultOptions: { queries: { retry: false } },
  });
}

describe("useEntriesInfinite —— 服务端过滤列表的下一页 offset", () => {
  beforeEach(() => {
    vi.mocked(listEntries).mockReset();
  });

  it("unreadOnly：已加载条目被标已读后，下一页 offset 只算仍未读的条目", async () => {
    // 第 1 页 4 条，随后前 2 条被标已读（deferred-removal 仍留在列表缓存里）。
    vi.mocked(listEntries)
      .mockResolvedValueOnce(
        makeResponse(["1", "2", "3", "4"].map((id) => makeEntry(id)), true),
      )
      .mockResolvedValueOnce(
        makeResponse(["5", "6"].map((id) => makeEntry(id)), false),
      );
    const client = makeClient();

    const { result } = renderHook(
      () => useEntriesInfinite({ feedId: "f1", unreadOnly: true, limit: 4 }),
      { wrapper: wrapper(client) },
    );
    await waitFor(() => expect(result.current.isSuccess).toBe(true));

    const queryKey = ["entries", { feedId: "f1", unreadOnly: true, limit: 4 }];
    act(() => {
      client.setQueryData<{ pages: EntryListResponse[] }>(queryKey, (old) => {
        if (!old) return old;
        return {
          ...old,
          pages: old.pages.map((page) => ({
            ...page,
            entries: page.entries.map((entry) =>
              entry.id === "1" || entry.id === "2"
                ? { ...entry, read: true }
                : entry,
            ),
          })),
        };
      });
    });

    await act(async () => {
      await result.current.fetchNextPage();
    });

    expect(vi.mocked(listEntries)).toHaveBeenCalledTimes(2);
    expect(vi.mocked(listEntries).mock.calls[1]?.[0]).toMatchObject({
      offset: 2,
      limit: 4,
      unreadOnly: true,
    });
  });

  it("starredOnly：取消星标后下一页 offset 不计入已取消星标的条目", async () => {
    vi.mocked(listEntries)
      .mockResolvedValueOnce(
        makeResponse(
          ["1", "2", "3"].map((id) =>
            makeEntry(id, { starred: id !== "2" }),
          ),
          true,
        ),
      )
      .mockResolvedValueOnce(makeResponse([], false));
    const client = makeClient();

    const { result } = renderHook(
      () =>
        useEntriesInfinite({ feedId: "f1", starredOnly: true, limit: 3 }),
      { wrapper: wrapper(client) },
    );
    await waitFor(() => expect(result.current.isSuccess).toBe(true));

    await act(async () => {
      await result.current.fetchNextPage();
    });

    expect(vi.mocked(listEntries).mock.calls[1]?.[0]).toMatchObject({
      offset: 2,
      starredOnly: true,
    });
  });

  it("未启用服务端过滤时仍按已加载条目总数翻页", async () => {
    vi.mocked(listEntries)
      .mockResolvedValueOnce(
        makeResponse(
          [makeEntry("1", { read: true }), makeEntry("2"), makeEntry("3")],
          true,
        ),
      )
      .mockResolvedValueOnce(makeResponse([], false));
    const client = makeClient();

    const { result } = renderHook(
      () => useEntriesInfinite({ feedId: "f1", unreadOnly: false, limit: 3 }),
      { wrapper: wrapper(client) },
    );
    await waitFor(() => expect(result.current.isSuccess).toBe(true));

    await act(async () => {
      await result.current.fetchNextPage();
    });

    expect(vi.mocked(listEntries).mock.calls[1]?.[0]).toMatchObject({
      offset: 3,
    });
  });

  it("首屏小页只作用于 offset=0，下一页仍按每页 50 条从已加载条数续拉", async () => {
    vi.mocked(listEntries)
      .mockResolvedValueOnce(
        makeResponse([makeEntry("1"), makeEntry("2"), makeEntry("3")], true),
      )
      .mockResolvedValueOnce(makeResponse([makeEntry("4")], false));
    const client = makeClient();

    const { result } = renderHook(
      () =>
        useEntriesInfinite({ feedId: "f1" }, true, { firstPageSize: 3 }),
      { wrapper: wrapper(client) },
    );
    await waitFor(() => expect(result.current.isSuccess).toBe(true));
    expect(vi.mocked(listEntries).mock.calls[0]?.[0]).toMatchObject({
      offset: 0,
      limit: 3,
    });
    // 首屏小页不改变 queryKey（仍是默认 limit=50），预载与正式查询才能命中同一份缓存
    expect(client.getQueryData(["entries", { feedId: "f1", limit: 50 }])).toBeTruthy();

    await act(async () => {
      await result.current.fetchNextPage();
    });
    expect(vi.mocked(listEntries).mock.calls[1]?.[0]).toMatchObject({
      offset: 3,
      limit: 50,
    });
  });
});