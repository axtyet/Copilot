import { describe, it, expect, vi, beforeEach } from "vitest";
import { renderHook } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { useSetInterested, useSetNotInterested } from "./useEntries";
import { setEntryInterested, setEntryNotInterested } from "@/api";
import type { Entry, RecommendationMeta } from "@/types/api";
import {
  deferredRemovalIds,
  mergeDeferredRemovals,
  resetDeferredRemovals,
} from "@/components/entry-list/deferred-removal";

vi.mock("@/api", () => ({
  setEntryNotInterested: vi.fn(async (id: string, value: boolean) => ({
    entryId: id,
    notInterested: value,
  })),
  setEntryInterested: vi.fn(async (id: string, value: boolean) => ({
    entryId: id,
    interested: value,
  })),
}));

const entry: Entry = {
  id: "e1",
  feedId: "f1",
  title: "条目",
  content: "<p>body</p>",
  read: false,
  starred: false,
  muted: false,
  publishedAt: "2024-01-01T09:00:00.000Z",
  createdAt: "2024-01-01T09:00:00.000Z",
  updatedAt: "2024-01-01T09:00:00.000Z",
};

const other: Entry = { ...entry, id: "e2", title: "另一条" };

interface Pages {
  pages: { entries: Entry[] }[];
  recommendation?: RecommendationMeta;
}

const recMeta = (candidateTotal = 3): RecommendationMeta => ({
  decided: 2,
  candidateTotal,
  total: candidateTotal,
  profileEmpty: false,
  basic: false,
});

function createWrapper() {
  const queryClient = new QueryClient({
    defaultOptions: { queries: { retry: false } },
  });
  queryClient.setQueryData(["entry", "e1"], entry);
  queryClient.setQueryData<Pages>(["entries", { feedId: "f1" }], {
    pages: [{ entries: [entry, other] }],
  });
  queryClient.setQueryData<Pages>(
    ["entries", { contentType: "recommended", unreadOnly: true }],
    {
      pages: [{ entries: [entry, other] }],
      recommendation: recMeta(),
    },
  );
  queryClient.setQueryData(["entries", "count", "recommended"], { count: 3 });
  queryClient.setQueryData(
    ["entries", "count", { contentType: "recommended", unreadOnly: true }],
    { count: 3 },
  );
  queryClient.setQueryData(
    ["entries", "count", { contentType: "recommended", unreadOnly: false }],
    { count: 6 },
  );
  queryClient.setQueryData(["unreadCounts"], { counts: { f1: 5, f2: 1 } });
  const Wrapper = ({ children }: { children: React.ReactNode }) => (
    <QueryClientProvider client={queryClient}>{children}</QueryClientProvider>
  );
  return { queryClient, Wrapper };
}

beforeEach(() => {
  vi.clearAllMocks();
  resetDeferredRemovals();
});

describe("useSetInterested", () => {
  it("点感兴趣：interested=1 且 read=1；所有列表已读；推荐元信息 / 推荐计数 / 未读数就地 −1", async () => {
    const { queryClient, Wrapper } = createWrapper();
    const { result } = renderHook(() => useSetInterested(), {
      wrapper: Wrapper,
    });

    await result.current.mutateAsync({ id: "e1", value: true });

    expect(setEntryInterested).toHaveBeenCalledWith("e1", true);
    const single = queryClient.getQueryData<Entry>(["entry", "e1"]);
    expect(single?.interested).toBe(true);
    expect(single?.read).toBe(true);

    const feedList = queryClient.getQueryData<Pages>([
      "entries",
      { feedId: "f1" },
    ]);
    expect(feedList?.pages[0]?.entries[0]?.interested).toBe(true);
    expect(feedList?.pages[0]?.entries[0]?.read).toBe(true);
    expect(feedList?.pages[0]?.entries[1]?.read).toBe(false);

    const recList = queryClient.getQueryData<Pages>([
      "entries",
      { contentType: "recommended", unreadOnly: true },
    ]);
    expect(recList?.pages[0]?.entries[0]?.read).toBe(true);
    expect(recList?.recommendation?.candidateTotal).toBe(2);
    expect(recList?.recommendation?.total).toBe(2);
    // 22-3 deferred：条目记入「先别摘」，重拉丢掉后仍按原位插回，不即时移出
    expect(deferredRemovalIds()).toContain("e1");
    expect(mergeDeferredRemovals([other]).map((e) => e.id)).toContain("e1");

    expect(
      queryClient.getQueryData<{ count: number }>([
        "entries",
        "count",
        "recommended",
      ])?.count,
    ).toBe(2);
    expect(
      queryClient.getQueryData<{ count: number }>([
        "entries",
        "count",
        { contentType: "recommended", unreadOnly: true },
      ])?.count,
    ).toBe(2);
    // 推荐「全部」口径的计数不受反馈影响
    expect(
      queryClient.getQueryData<{ count: number }>([
        "entries",
        "count",
        { contentType: "recommended", unreadOnly: false },
      ])?.count,
    ).toBe(6);
    expect(
      queryClient.getQueryData<{ counts: Record<string, number> }>([
        "unreadCounts",
      ])?.counts.f1,
    ).toBe(4);
  });

  it("撤销感兴趣：只清 interested，read 保留，未读数不再变化", async () => {
    const { queryClient, Wrapper } = createWrapper();
    const { result } = renderHook(() => useSetInterested(), {
      wrapper: Wrapper,
    });

    await result.current.mutateAsync({ id: "e1", value: true });
    await result.current.mutateAsync({ id: "e1", value: false });

    expect(setEntryInterested).toHaveBeenLastCalledWith("e1", false);
    const single = queryClient.getQueryData<Entry>(["entry", "e1"]);
    expect(single?.interested).toBe(false);
    expect(single?.read).toBe(true);
    const feedList = queryClient.getQueryData<Pages>([
      "entries",
      { feedId: "f1" },
    ]);
    expect(feedList?.pages[0]?.entries[0]?.read).toBe(true);
    expect(
      queryClient.getQueryData<{ counts: Record<string, number> }>([
        "unreadCounts",
      ])?.counts.f1,
    ).toBe(4);
  });

  it("失败：回滚条目、列表、推荐元信息与未读数", async () => {
    vi.mocked(setEntryInterested).mockRejectedValueOnce(new Error("boom"));
    const { queryClient, Wrapper } = createWrapper();
    const { result } = renderHook(() => useSetInterested(), {
      wrapper: Wrapper,
    });

    await result.current
      .mutateAsync({ id: "e1", value: true })
      .catch(() => undefined);

    const single = queryClient.getQueryData<Entry>(["entry", "e1"]);
    expect(single?.interested).toBeFalsy();
    expect(single?.read).toBe(false);
    const feedList = queryClient.getQueryData<Pages>([
      "entries",
      { feedId: "f1" },
    ]);
    expect(feedList?.pages[0]?.entries[0]?.read).toBe(false);
    const recList = queryClient.getQueryData<Pages>([
      "entries",
      { contentType: "recommended", unreadOnly: true },
    ]);
    expect(recList?.recommendation?.candidateTotal).toBe(3);
    expect(
      queryClient.getQueryData<{ count: number }>([
        "entries",
        "count",
        "recommended",
      ])?.count,
    ).toBe(3);
    expect(
      queryClient.getQueryData<{ counts: Record<string, number> }>([
        "unreadCounts",
      ])?.counts.f1,
    ).toBe(5);
  });
});

describe("useSetNotInterested", () => {
  it("点不感兴趣：notInterested=1 且 read=1，与 interested 互斥；未读数 / 推荐计数 −1", async () => {
    const { queryClient, Wrapper } = createWrapper();
    queryClient.setQueryData(["entry", "e1"], {
      ...entry,
      interested: true,
    });
    const { result } = renderHook(() => useSetNotInterested(), {
      wrapper: Wrapper,
    });

    await result.current.mutateAsync({ id: "e1", value: true });

    expect(setEntryNotInterested).toHaveBeenCalledWith("e1", true);
    const single = queryClient.getQueryData<Entry>(["entry", "e1"]);
    expect(single?.notInterested).toBe(true);
    expect(single?.interested).toBe(false);
    expect(single?.read).toBe(true);
    expect(
      queryClient.getQueryData<{ counts: Record<string, number> }>([
        "unreadCounts",
      ])?.counts.f1,
    ).toBe(4);
  });

  it("原本已读的条目再点不感兴趣：不再扣未读数与推荐计数", async () => {
    const { queryClient, Wrapper } = createWrapper();
    const readEntry = { ...entry, read: true };
    queryClient.setQueryData(["entry", "e1"], readEntry);
    queryClient.setQueryData<Pages>(["entries", { feedId: "f1" }], {
      pages: [{ entries: [readEntry, other] }],
    });
    const { result } = renderHook(() => useSetNotInterested(), {
      wrapper: Wrapper,
    });

    await result.current.mutateAsync({ id: "e1", value: true });

    expect(
      queryClient.getQueryData<{ counts: Record<string, number> }>([
        "unreadCounts",
      ])?.counts.f1,
    ).toBe(5);
    expect(
      queryClient.getQueryData<{ count: number }>([
        "entries",
        "count",
        "recommended",
      ])?.count,
    ).toBe(3);
  });


  it("推荐「全部」(unreadOnly=false)：只打标不移出列表，total 与计数不变；未读候选口径才 −1", async () => {
    const { queryClient, Wrapper } = createWrapper();
    const readEntry = { ...entry, read: true };
    const unreadOther = { ...other, read: false };
    const meta = (total: number): RecommendationMeta => ({
      decided: 2,
      candidateTotal: 3,
      total,
      profileEmpty: false,
      basic: false,
    });
    queryClient.setQueryData<Pages>(
      ["entries", { contentType: "recommended", unreadOnly: false }],
      {
        pages: [{ entries: [readEntry, unreadOther] }],
        recommendation: meta(6),
      },
    );
    queryClient.setQueryData<Entry>(["entry", "e1"], readEntry);
    queryClient.setQueryData(
      ["entries", "count", { contentType: "recommended", unreadOnly: false }],
      { count: 6 },
    );
    queryClient.setQueryData(["entries", "count", "recommended"], { count: 4 });
    queryClient.setQueryData(
      ["entries", "count", { contentType: "recommended", unreadOnly: true }],
      { count: 4 },
    );

    const { result } = renderHook(() => useSetInterested(), {
      wrapper: Wrapper,
    });
    await result.current.mutateAsync({ id: "e1", value: true });

    // 已读条目点感兴趣：全部列表保留原位，候选数与当前列表条数都不变
    const allList = queryClient.getQueryData<Pages>([
      "entries",
      { contentType: "recommended", unreadOnly: false },
    ]);
    expect(allList?.pages[0]?.entries.map((e) => e.id)).toContain("e1");
    expect(allList?.pages[0]?.entries[0]?.interested).toBe(true);
    expect(allList?.recommendation?.total).toBe(6);
    expect(allList?.recommendation?.candidateTotal).toBe(3);
    expect(
      queryClient.getQueryData<{ count: number }>([
        "entries",
        "count",
        "recommended",
      ])?.count,
    ).toBe(4);

    // 未读条目点不感兴趣：全部列表仍保留条目（只打标 + 已读），total 不变；候选口径 −1
    const { result: notInterestedResult } = renderHook(
      () => useSetNotInterested(),
      { wrapper: Wrapper },
    );
    await notInterestedResult.current.mutateAsync({ id: "e2", value: true });

    const allListAfter = queryClient.getQueryData<Pages>([
      "entries",
      { contentType: "recommended", unreadOnly: false },
    ]);
    expect(allListAfter?.pages[0]?.entries.map((e) => e.id)).toEqual([
      "e1",
      "e2",
    ]);
    expect(allListAfter?.pages[0]?.entries[1]?.notInterested).toBe(true);
    expect(allListAfter?.pages[0]?.entries[1]?.read).toBe(true);
    expect(allListAfter?.recommendation?.total).toBe(6);
    expect(allListAfter?.recommendation?.candidateTotal).toBe(2);
    expect(
      queryClient.getQueryData<{ count: number }>([
        "entries",
        "count",
        { contentType: "recommended", unreadOnly: false },
      ])?.count,
    ).toBe(6);
    expect(
      queryClient.getQueryData<{ count: number }>([
        "entries",
        "count",
        "recommended",
      ])?.count,
    ).toBe(3);
    expect(
      queryClient.getQueryData<{ count: number }>([
        "entries",
        "count",
        { contentType: "recommended", unreadOnly: true },
      ])?.count,
    ).toBe(3);
  });

  it("失败：回滚条目状态", async () => {
    vi.mocked(setEntryNotInterested).mockRejectedValueOnce(new Error("boom"));
    const { queryClient, Wrapper } = createWrapper();
    const { result } = renderHook(() => useSetNotInterested(), {
      wrapper: Wrapper,
    });

    await result.current
      .mutateAsync({ id: "e1", value: true })
      .catch(() => undefined);

    const cached = queryClient.getQueryData<Entry>(["entry", "e1"]);
    expect(cached?.notInterested).toBeFalsy();
    expect(cached?.read).toBe(false);
  });
});
