import { QueryClient } from "@tanstack/react-query";
import { beforeEach, describe, expect, it, vi } from "vitest";
import type { Entry, EntryListResponse } from "@/types/api";
import type { EntriesListParams } from "./entries-query-key";

vi.mock("@/api", () => ({
  listEntries: vi.fn(),
}));

import { listEntries } from "@/api";
import { entriesInfiniteQueryKey } from "./entries-query-key";
import {
  entriesInfiniteQueryOptions,
  prefetchEntriesFirstPage,
} from "./entries-query";

const mockedListEntries = vi.mocked(listEntries);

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

beforeEach(() => {
  mockedListEntries.mockReset();
});

describe("entriesInfiniteQueryOptions", () => {
  it("首屏用 firstPageSize，后续页回到每页 50 并从已加载条数续接", async () => {
    mockedListEntries
      .mockResolvedValueOnce(makeResponse(["1", "2", "3"], true))
      .mockResolvedValueOnce(makeResponse(["4", "5", "6"], true));
    const options = entriesInfiniteQueryOptions(
      { feedId: "f1" },
      { firstPageSize: 3 },
    );

    // queryFn 在 QueryClient 之外的直接调用也能验证传参
    const firstPage = await (
      options.queryFn as (ctx: unknown) => Promise<EntryListResponse>
    )({ pageParam: 0, signal: undefined });
    expect(firstPage.entries).toHaveLength(3);
    expect(mockedListEntries).toHaveBeenLastCalledWith(
      expect.objectContaining({ offset: 0, limit: 3 }),
      undefined,
    );

    const secondPage = await (
      options.queryFn as (ctx: unknown) => Promise<EntryListResponse>
    )({ pageParam: 3, signal: undefined });
    expect(secondPage.entries.map((e) => e.id)).toEqual(["4", "5", "6"]);
    expect(mockedListEntries).toHaveBeenLastCalledWith(
      expect.objectContaining({ offset: 3, limit: 50 }),
      undefined,
    );
  });

  it("queryKey 与 entriesInfiniteQueryKey 一致，不把 firstPageSize 混进 key", () => {
    const options = entriesInfiniteQueryOptions(
      { feedId: "f1" },
      { firstPageSize: 3 },
    );
    expect(options.queryKey).toEqual(
      entriesInfiniteQueryKey({ feedId: "f1" }),
    );
  });
});

describe("prefetchEntriesFirstPage", () => {
  it("把目标视图的首屏小页写进与正式查询相同的缓存 key", async () => {
    mockedListEntries.mockResolvedValueOnce(makeResponse(["1", "2"], true));
    const client = new QueryClient({
      defaultOptions: { queries: { retry: false } },
    });

    await prefetchEntriesFirstPage(
      client,
      { contentType: "social", unreadOnly: true },
      { firstPageSize: 2 },
    );

    expect(mockedListEntries).toHaveBeenCalledWith(
      expect.objectContaining({
        contentType: "social",
        unreadOnly: true,
        offset: 0,
        limit: 2,
      }),
      expect.anything(),
    );
    const key = entriesInfiniteQueryKey({
      contentType: "social",
      unreadOnly: true,
    });
    expect(client.getQueryData(key)).toBeTruthy();
  });

  it("已有缓存（即使 stale）或正在拉取时不会重复预载", async () => {
    mockedListEntries.mockResolvedValueOnce(makeResponse(["1"], true));
    const client = new QueryClient({
      defaultOptions: { queries: { retry: false } },
    });
    const params: EntriesListParams = { contentType: "social", unreadOnly: true };
    const key = entriesInfiniteQueryKey(params);
    // 预置 stale 的多页缓存（10 分钟前）
    client.setQueryData(
      key,
      { pages: [makeResponse(["1"], false)], pageParams: [0] },
      { updatedAt: Date.now() - 10 * 60_000 },
    );

    await prefetchEntriesFirstPage(client, params, { firstPageSize: 2 });

    expect(mockedListEntries).not.toHaveBeenCalled();
  });

  it("预载失败后进入 error 状态的查询不会因反复悬停重试", async () => {
    mockedListEntries.mockRejectedValue(new Error("boom"));
    const client = new QueryClient({
      defaultOptions: { queries: { retry: false } },
    });
    const params: EntriesListParams = { contentType: "social", unreadOnly: true };

    await prefetchEntriesFirstPage(client, params, { firstPageSize: 2 });
    expect(mockedListEntries).toHaveBeenCalledTimes(1);

    await prefetchEntriesFirstPage(client, params, { firstPageSize: 2 });
    expect(mockedListEntries).toHaveBeenCalledTimes(1);
  });
});
