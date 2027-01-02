import type { ReactNode } from "react";
import { renderHook, waitFor } from "@testing-library/react";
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
import { entriesInfiniteQueryKey } from "@/lib/entries-query-key";
import { useEntriesInfinite } from "./useEntries";

const mockedListEntries = vi.mocked(listEntries);
const params = { feedId: "f1" };

function makeEntry(id: string): Entry {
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
  } as unknown as Entry;
}

function makeResponse(ids: string[], hasMore = true): EntryListResponse {
  return { entries: ids.map(makeEntry), hasMore, total: 100 };
}

function wrapper(client: QueryClient) {
  return ({ children }: { children: ReactNode }) => (
    <QueryClientProvider client={client}>{children}</QueryClientProvider>
  );
}

function seedPages(
  client: QueryClient,
  pageIds: string[][],
  updatedAt: number,
) {
  const key = entriesInfiniteQueryKey(params);
  client.setQueryData(
    key,
    {
      pages: pageIds.map((ids, index) =>
        makeResponse(ids, index < pageIds.length - 1),
      ),
      pageParams: pageIds.map((_, index) => index * 2),
    },
    { updatedAt },
  );
}

beforeEach(() => {
  mockedListEntries.mockReset();
});

/**
 * 视图切换时的缓存复用口径：
 * - 5 分钟内切回：纯缓存，不发请求；
 * - 超过 staleTime：单页（首屏）照旧后台刷新；多页已加载列表不再整窗重拉；
 * - 被显式失效（编辑订阅 / 插件动作等）的多页列表仍会重拉。
 */
describe("useEntriesInfinite —— 切回缓存视图不整窗重拉", () => {
  it("5 分钟内（缓存新鲜）切回：不发请求，直接用缓存", async () => {
    mockedListEntries.mockResolvedValue(makeResponse(["9"], false));
    const client = new QueryClient({
      defaultOptions: { queries: { retry: false } },
    });
    seedPages(client, [["1", "2"]], Date.now() - 10_000);

    const { result } = renderHook(() => useEntriesInfinite(params), {
      wrapper: wrapper(client),
    });

    await waitFor(() => expect(result.current.data).toBeTruthy());
    await new Promise((resolve) => setTimeout(resolve, 30));
    expect(mockedListEntries).not.toHaveBeenCalled();
    expect(result.current.data?.pages).toHaveLength(1);
  });

  it("超过 staleTime 的单页列表：仍允许重拉第一页（成本低，保持刷新语义）", async () => {
    mockedListEntries.mockResolvedValueOnce(makeResponse(["9"], false));
    const client = new QueryClient({
      defaultOptions: { queries: { retry: false } },
    });
    seedPages(client, [["1", "2"]], Date.now() - 10 * 60_000);

    const { result } = renderHook(() => useEntriesInfinite(params), {
      wrapper: wrapper(client),
    });

    await waitFor(() =>
      expect(result.current.data?.pages[0]?.entries.map((e) => e.id)).toEqual([
        "9",
      ]),
    );
    expect(mockedListEntries).toHaveBeenCalledWith(
      expect.objectContaining({ ...params, offset: 0 }),
      expect.anything(),
    );
  });

  it("超过 staleTime 的多页列表：挂载时不重拉任何一页（避免整窗替换）", async () => {
    mockedListEntries.mockResolvedValue(makeResponse(["9"], false));
    const client = new QueryClient({
      defaultOptions: { queries: { retry: false } },
    });
    seedPages(
      client,
      [
        ["1", "2"],
        ["3", "4"],
      ],
      Date.now() - 10 * 60_000,
    );

    const { result } = renderHook(() => useEntriesInfinite(params), {
      wrapper: wrapper(client),
    });

    await waitFor(() => expect(result.current.data).toBeTruthy());
    await new Promise((resolve) => setTimeout(resolve, 30));
    expect(mockedListEntries).not.toHaveBeenCalled();
    expect(result.current.data?.pages).toHaveLength(2);
  });

  it("多页列表被显式 invalidate 后挂载：仍会重拉", async () => {
    mockedListEntries.mockResolvedValue(makeResponse(["9"], false));
    const client = new QueryClient({
      defaultOptions: { queries: { retry: false } },
    });
    seedPages(
      client,
      [
        ["1", "2"],
        ["3", "4"],
      ],
      Date.now() - 10 * 60_000,
    );
    const key = entriesInfiniteQueryKey(params);
    await client.invalidateQueries({ queryKey: key, refetchType: "none" });

    renderHook(() => useEntriesInfinite(params), {
      wrapper: wrapper(client),
    });

    await waitFor(() => expect(mockedListEntries).toHaveBeenCalled());
  });
});
