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
  entriesInfiniteQueryKey,
  type EntriesListParams,
} from "@/lib/entries-query-key";
import {
  findMobileEntryNeighbors,
  mobileEntryNeighborsSignature,
  registerMobileEntryList,
  resetMobileEntryListRegistration,
  useMobileEntryNeighbors,
  useRegisterMobileEntryList,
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

const ARTICLE_PARAMS: EntriesListParams = {
  contentType: "article",
  unreadOnly: false,
};

function setList(
  client: QueryClient,
  params: EntriesListParams,
  pages: Entry[][],
) {
  client.setQueryData(entriesInfiniteQueryKey(params), {
    pages: pages.map((entries) => ({ entries, hasMore: false })),
  });
}

function registerList(params: EntriesListParams) {
  return registerMobileEntryList(entriesInfiniteQueryKey(params));
}

describe("mobile-entry-neighbors", () => {
  beforeEach(() => {
    resetDeferredRemovals();
    resetMobileEntryListRegistration();
  });

  afterEach(() => {
    resetDeferredRemovals();
    resetMobileEntryListRegistration();
  });

  it("严格取当前展示列表：缓存里同时有更长列表时也不受影响", () => {
    const client = new QueryClient();
    // 当前文章列表较短：x → b → y
    setList(client, ARTICLE_PARAMS, [[makeEntry("x"), makeEntry("b"), makeEntry("y")]]);
    // 后台其它更长的 entries 缓存（推荐 / 别的筛选或视图）
    setList(
      client,
      { contentType: "recommended", unreadOnly: false },
      [["a", "b", "c", "d", "e"].map(makeEntry)],
    );
    setList(
      client,
      { feedId: "feed-1", unreadOnly: false },
      [["p", "q", "b", "r", "s", "t"].map(makeEntry)],
    );
    registerList(ARTICLE_PARAMS);

    expect(findMobileEntryNeighbors(client, "b")).toMatchObject({
      previous: { id: "x" },
      next: { id: "y" },
      position: 2,
      total: 3,
    });
    expect(mobileEntryNeighborsSignature(client, "b")).toBe("x\u0000y");
  });

  it("当前列表不含当前条目时返回 null，不拿其它缓存兜底", () => {
    const client = new QueryClient();
    setList(client, ARTICLE_PARAMS, [["x", "y"].map(makeEntry)]);
    setList(
      client,
      { contentType: "recommended", unreadOnly: false },
      [["a", "b", "c"].map(makeEntry)],
    );
    registerList(ARTICLE_PARAMS);
    expect(findMobileEntryNeighbors(client, "b")).toBeNull();

    // 完全没有注册当前列表时也不扫描缓存
    resetMobileEntryListRegistration();
    expect(findMobileEntryNeighbors(client, "b")).toBeNull();
  });

  it("排除 foldedOnly 折叠查询：即使折叠缓存更长且含当前条目也不参与邻篇", () => {
    const client = new QueryClient();
    setList(client, ARTICLE_PARAMS, [["p", "q", "r"].map(makeEntry)]);
    setList(
      client,
      { ...ARTICLE_PARAMS, foldedOnly: true },
      [["a", "q", "c", "d", "e"].map(makeEntry)],
    );
    registerList(ARTICLE_PARAMS);
    expect(findMobileEntryNeighbors(client, "q")).toMatchObject({
      previous: { id: "p" },
      next: { id: "r" },
      position: 2,
      total: 3,
    });
  });

  it("首尾条目只给存在的一侧；列表里没有当前条目返回 null", () => {
    const client = new QueryClient();
    setList(client, ARTICLE_PARAMS, [["a", "b"].map(makeEntry)]);
    registerList(ARTICLE_PARAMS);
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

  it("签名只随当前列表的邻篇 id 变化", () => {
    const client = new QueryClient();
    setList(client, ARTICLE_PARAMS, [["a", "b", "c"].map(makeEntry)]);
    registerList(ARTICLE_PARAMS);
    expect(mobileEntryNeighborsSignature(client, "b")).toBe("a\u0000c");

    const single = new QueryClient();
    setList(single, ARTICLE_PARAMS, [[makeEntry("only")]]);
    registerList(ARTICLE_PARAMS);
    expect(mobileEntryNeighborsSignature(single, "only")).toBe("\u0000");
  });

  it("分页列表按所有 page 合并后取邻篇、序号与总数", () => {
    const client = new QueryClient();
    setList(client, ARTICLE_PARAMS, [
      ["a", "b"].map(makeEntry),
      ["c", "d"].map(makeEntry),
    ]);
    registerList(ARTICLE_PARAMS);
    expect(findMobileEntryNeighbors(client, "c")).toMatchObject({
      previous: { id: "b" },
      next: { id: "d" },
      position: 3,
      total: 4,
    });
  });

  it("旧列表的注销函数不会清掉后注册的新列表", () => {
    const client = new QueryClient();
    const feedParams: EntriesListParams = { feedId: "feed-1", unreadOnly: false };
    setList(client, ARTICLE_PARAMS, [["a", "b", "c"].map(makeEntry)]);
    setList(client, feedParams, [["x", "b", "y"].map(makeEntry)]);

    const unregisterOld = registerList(ARTICLE_PARAMS);
    const unregisterNew = registerList(feedParams);
    unregisterOld();

    expect(findMobileEntryNeighbors(client, "b")).toMatchObject({
      previous: { id: "x" },
      next: { id: "y" },
    });
    unregisterNew();
    expect(findMobileEntryNeighbors(client, "b")).toBeNull();
  });

  it("列表重拉缺少当前已读条目、但已 deferred 时仍返回正确 prev/next/position/total", () => {
    const client = new QueryClient();
    const a = makeEntry("a");
    const b = makeEntry("b");
    const c = makeEntry("c");
    const params: EntriesListParams = { unreadOnly: true };
    const queryKey = entriesInfiniteQueryKey(params);
    setList(client, params, [[a, b, c]]);
    registerList(params);
    client.setQueryData(["entry", "b"], { ...b, read: true });
    deferUnreadRemovals(client, new Set(["b"]));

    // 重拉后的未读列表只剩 a、c，当前篇 b 只在 deferred 记账里
    setList(client, params, [[a, c]]);

    expect(findMobileEntryNeighbors(client, "b")).toMatchObject({
      previous: { id: "a" },
      next: { id: "c" },
      position: 2,
      total: 3,
    });
    expect(mobileEntryNeighborsSignature(client, "b")).toBe("a\u0000c");
    expect(queryKey).toEqual(["entries", { unreadOnly: true, limit: 50 }]);
  });

  it("连续标读两篇并分别重拉后，仍按合并后的 [a, b, c] 顺序计算邻篇", () => {
    const client = new QueryClient();
    const a = makeEntry("a");
    const b = makeEntry("b");
    const c = makeEntry("c");
    const params: EntriesListParams = { unreadOnly: true };
    registerList(params);

    setList(client, params, [[a, b, c]]);
    // 标读 a → 重拉移除 a
    client.setQueryData(["entry", "a"], { ...a, read: true });
    deferUnreadRemovals(client, new Set(["a"]));
    setList(client, params, [[b, c]]);
    // 标读 b → 重拉移除 b
    client.setQueryData(["entry", "b"], { ...b, read: true });
    deferUnreadRemovals(client, new Set(["b"]));
    setList(client, params, [[c]]);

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
    const params: EntriesListParams = { unreadOnly: true };
    setList(client, params, [[a, c]]);
    registerList(params);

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

  it("换当前列表后 useMobileEntryNeighbors 立即按新列表重算", () => {
    const client = new QueryClient();
    const feedParams: EntriesListParams = { feedId: "feed-1", unreadOnly: false };
    setList(client, ARTICLE_PARAMS, [["a", "b", "c"].map(makeEntry)]);
    setList(
      client,
      feedParams,
      [["x", "b", "y", "z"].map(makeEntry)],
    );
    registerList(ARTICLE_PARAMS);

    function Probe() {
      const nav = useMobileEntryNeighbors(client, "b");
      return createElement("div", {
        "data-testid": "nav",
        "data-prev": nav?.previous?.id ?? "",
        "data-next": nav?.next?.id ?? "",
        "data-total": nav ? String(nav.total) : "",
      });
    }
    const view = render(createElement(Probe));
    try {
      let probe = view.getByTestId("nav");
      expect(probe.dataset.prev).toBe("a");
      expect(probe.dataset.next).toBe("c");
      expect(probe.dataset.total).toBe("3");

      act(() => {
        registerList(feedParams);
      });
      probe = view.getByTestId("nav");
      expect(probe.dataset.prev).toBe("x");
      expect(probe.dataset.next).toBe("y");
      expect(probe.dataset.total).toBe("4");
    } finally {
      view.unmount();
    }
  });

  it("useRegisterMobileEntryList 按 useEntriesInfinite 同口径注册（默认 limit=50），参数变化重注册、卸载注销", () => {
    const client = new QueryClient();
    const feedParams: EntriesListParams = { feedId: "feed-1", unreadOnly: false };
    setList(client, ARTICLE_PARAMS, [["a", "b", "c"].map(makeEntry)]);
    setList(client, feedParams, [["x", "b", "y"].map(makeEntry)]);

    function ListRegistrar({ params }: { params: EntriesListParams }) {
      useRegisterMobileEntryList(params);
      return null;
    }
    function Probe() {
      const nav = useMobileEntryNeighbors(client, "b");
      return createElement("div", {
        "data-testid": "nav",
        "data-prev": nav?.previous?.id ?? "",
        "data-next": nav?.next?.id ?? "",
      });
    }

    const view = render(
      createElement(
        "div",
        null,
        createElement(ListRegistrar, { params: ARTICLE_PARAMS }),
        createElement(Probe),
      ),
    );
    try {
      expect(view.getByTestId("nav").dataset.prev).toBe("a");
      expect(view.getByTestId("nav").dataset.next).toBe("c");

      view.rerender(
        createElement(
          "div",
          null,
          createElement(ListRegistrar, { params: feedParams }),
          createElement(Probe),
        ),
      );
      expect(view.getByTestId("nav").dataset.prev).toBe("x");
      expect(view.getByTestId("nav").dataset.next).toBe("y");
    } finally {
      view.unmount();
    }
    // 卸载后注销，不再返回邻篇
    expect(findMobileEntryNeighbors(client, "b")).toBeNull();
  });
});
