import { createElement } from "react";
import { act, render } from "@testing-library/react";
import { QueryClient } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it } from "vitest";
import type { Entry } from "@/types/api";
import {
  clearDeferredRemovals,
  deferEntryRemoval,
  deferUnreadRemovals,
  resetDeferredRemovals,
} from "@/components/entry-list/deferred-removal";
import {
  findMobileEntryNeighbors,
  mobileEntryNeighborsSignature,
  useMobileEntryNeighbors,
} from "./mobile-entry-neighbors";

function makeEntry(id: string): Entry {
  return {
    id,
    feedId: "feed-1",
    title: `Title ${id}`,
    read: false,
    starred: false,
    muted: false,
    createdAt: "2024-01-01T00:00:00.000Z",
    updatedAt: "2024-01-01T00:00:00.000Z",
  };
}

function fakeQueryClient(lists: Entry[][]): Pick<QueryClient, "getQueryCache"> {
  const queries = lists.map((entries) => ({
    state: { data: { pages: [{ entries }] } },
  }));
  return {
    getQueryCache: () => ({ findAll: () => queries }),
  } as unknown as Pick<QueryClient, "getQueryCache">;
}

describe("mobile-entry-neighbors", () => {
  beforeEach(() => {
    resetDeferredRemovals();
  });

  afterEach(() => {
    resetDeferredRemovals();
  });

  it("取包含当前条目且最长的那份列表计算前后项与序号", () => {
    const client = fakeQueryClient([
      [makeEntry("x"), makeEntry("y")],
      ["a", "b", "c", "d"].map(makeEntry),
      ["a", "b", "c"].map(makeEntry),
    ]);
    const nav = findMobileEntryNeighbors(client, "b");
    expect(nav?.previous?.id).toBe("a");
    expect(nav?.next?.id).toBe("c");
    expect(nav?.position).toBe(2);
    expect(nav?.total).toBe(4);
  });

  it("首尾条目只给存在的一侧；列表里没有当前条目返回 null", () => {
    const client = fakeQueryClient([["a", "b"].map(makeEntry)]);
    expect(findMobileEntryNeighbors(client, "a")).toMatchObject({
      previous: undefined,
      next: { id: "b" },
      position: 1,
      total: 2,
    });
    expect(findMobileEntryNeighbors(client, "b")).toMatchObject({
      previous: { id: "a" },
      next: undefined,
      position: 2,
      total: 2,
    });
    expect(findMobileEntryNeighbors(client, "zzz")).toBeNull();
    expect(mobileEntryNeighborsSignature(client, "zzz")).toBe("");
  });

  it("签名只随邻篇 id 变化", () => {
    const client = fakeQueryClient([["a", "b", "c"].map(makeEntry)]);
    expect(mobileEntryNeighborsSignature(client, "b")).toBe("a\u0000c");
    const single = fakeQueryClient([[makeEntry("only")]]);
    expect(mobileEntryNeighborsSignature(single, "only")).toBe("\u0000");
  });

  it("列表重拉缺少当前已读条目、但已 deferred 时仍返回正确 prev/next/position/total", () => {
    const client = new QueryClient();
    const a = makeEntry("a");
    const b = makeEntry("b");
    const c = makeEntry("c");
    const queryKey = ["entries", { unreadOnly: true }];
    client.setQueryData(queryKey, {
      pages: [{ entries: [a, b, c], hasMore: false }],
    });
    client.setQueryData(["entry", "b"], { ...b, read: true });
    deferUnreadRemovals(client, new Set(["b"]));

    // 重拉后的未读列表只剩 a、c，当前篇 b 只在 deferred 记账里
    client.setQueryData(queryKey, {
      pages: [{ entries: [a, c], hasMore: false }],
    });

    expect(findMobileEntryNeighbors(client, "b")).toMatchObject({
      previous: { id: "a" },
      next: { id: "c" },
      position: 2,
      total: 3,
    });
    expect(mobileEntryNeighborsSignature(client, "b")).toBe("a\u0000c");
  });

  it("连续标读两篇并分别重拉后，仍按合并后的 [a, b, c] 顺序计算邻篇", () => {
    const client = new QueryClient();
    const a = makeEntry("a");
    const b = makeEntry("b");
    const c = makeEntry("c");
    const queryKey = ["entries", { unreadOnly: true }];

    client.setQueryData(queryKey, {
      pages: [{ entries: [a, b, c], hasMore: false }],
    });
    // 标读 a → 重拉移除 a
    client.setQueryData(["entry", "a"], { ...a, read: true });
    deferUnreadRemovals(client, new Set(["a"]));
    client.setQueryData(queryKey, {
      pages: [{ entries: [b, c], hasMore: false }],
    });
    // 标读 b → 重拉移除 b
    client.setQueryData(["entry", "b"], { ...b, read: true });
    deferUnreadRemovals(client, new Set(["b"]));
    client.setQueryData(queryKey, {
      pages: [{ entries: [c], hasMore: false }],
    });

    expect(findMobileEntryNeighbors(client, "b")).toMatchObject({
      previous: { id: "a" },
      next: { id: "c" },
      position: 2,
      total: 3,
    });
    expect(findMobileEntryNeighbors(client, "a")).toMatchObject({
      previous: undefined,
      next: { id: "b" },
      position: 1,
      total: 3,
    });
  });

  it("deferred 记账变化时即使列表缓存未变，useMobileEntryNeighbors 也会及时刷新", () => {
    const client = new QueryClient();
    const a = makeEntry("a");
    const b = makeEntry("b");
    const c = makeEntry("c");
    client.setQueryData(["entries", { unreadOnly: true }], {
      pages: [{ entries: [a, c], hasMore: false }],
    });

    function Probe() {
      const nav = useMobileEntryNeighbors(client, "b");
      return createElement("div", {
        "data-testid": "nav",
        "data-missing": nav ? "false" : "true",
        "data-prev": nav?.previous?.id ?? "",
        "data-next": nav?.next?.id ?? "",
        "data-position": nav ? String(nav.position) : "",
        "data-total": nav ? String(nav.total) : "",
      });
    }
    const view = render(createElement(Probe));
    try {
      const probe = view.getByTestId("nav");
      expect(probe.dataset.missing).toBe("true");

      act(() => {
        deferEntryRemoval("b", { ...b, read: true }, 1);
      });
      expect(probe.dataset.missing).toBe("false");
      expect(probe.dataset.prev).toBe("a");
      expect(probe.dataset.next).toBe("c");
      expect(probe.dataset.position).toBe("2");
      expect(probe.dataset.total).toBe("3");

      act(() => {
        clearDeferredRemovals();
      });
      expect(probe.dataset.missing).toBe("true");
    } finally {
      view.unmount();
    }
  });
});