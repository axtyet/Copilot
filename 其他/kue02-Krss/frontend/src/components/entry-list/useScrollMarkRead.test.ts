import { act, renderHook } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { Entry } from "@/types/api";
import type { ScrollSurface } from "./scroll-surface";
import { useScrollMarkRead } from "./useScrollMarkRead";

const markManyAsRead = vi.fn();
const removeFromUnreadList = vi.fn();
const removeReadEntriesFromUnreadList = vi.fn();

vi.mock("@/hooks/useEntries", () => ({
    useSetNotInterested: () => ({ mutate: vi.fn() }),
    useSetInterested: () => ({ mutate: vi.fn() }),
    useRecommendedCount: () => ({ data: { count: 0 } }),
  useMarkManyAsRead: () => ({ mutate: markManyAsRead }),
  useRemoveFromUnreadList: () => removeFromUnreadList,
  useRemoveReadEntriesFromUnreadList: () => removeReadEntriesFromUnreadList,
}));

function makeEntry(id: string): Entry {
  return {
    id,
    feedId: "f1",
    title: `entry ${id}`,
    url: `https://example.com/${id}`,
    content: "content",
    read: false,
    starred: false,
    publishedAt: "2026-09-16T00:00:00Z",
  } as unknown as Entry;
}

/** 可控的 IntersectionObserver 替身：记录回调，便于手动触发 */
class FakeObserver {
  static instances: FakeObserver[] = [];
  callback: IntersectionObserverCallback;
  elements: Element[] = [];

  constructor(callback: IntersectionObserverCallback) {
    this.callback = callback;
    FakeObserver.instances.push(this);
  }

  observe(el: Element) {
    this.elements.push(el);
  }

  disconnect() {
    this.elements = [];
  }

  unobserve() {}

  takeRecords() {
    return [];
  }

  emit(entries: Array<{ target: Element; isIntersecting: boolean; bottom: number }>) {
    const rootBounds = { top: 0, bottom: 800, left: 0, right: 1000 } as DOMRect;
    this.callback(
      entries.map((item) => ({
        target: item.target,
        isIntersecting: item.isIntersecting,
        boundingClientRect: {
          bottom: item.bottom,
          top: item.bottom - 100,
          height: 100,
        } as DOMRect,
        intersectionRatio: item.isIntersecting ? 1 : 0,
        intersectionRect: {} as DOMRect,
        rootBounds,
        time: 0,
      })) as unknown as IntersectionObserverEntry[],
      this as unknown as IntersectionObserver,
    );
  }
}

function makeHarness(container: HTMLElement) {
  const contentRoot = document.createElement("div");
  const card = document.createElement("div");
  card.dataset.entryId = "e1";
  card.getBoundingClientRect = () =>
    ({ top: 100, bottom: 200, height: 100, left: 0, right: 600, width: 600 }) as DOMRect;
  contentRoot.appendChild(card);
  container.appendChild(contentRoot);

  const surface: ScrollSurface = {
    kind: "element",
    getViewportRect: () => ({ top: 0, bottom: 800, left: 0, right: 600, height: 800, width: 600 }),
    getIntersectionRoot: () => contentRoot,
    getScrollElement: () => contentRoot,
    scrollBy: vi.fn(),
    getScrollTop: () => 0,
    getScrollHeight: () => 2000,
  } as unknown as ScrollSurface;

  return { contentRoot, card, surface };
}

function renderScrollMarkRead(
  options: Partial<Parameters<typeof useScrollMarkRead>[0]> & {
    contentRoot: HTMLDivElement;
    surface: ScrollSurface;
  },
) {
  const contentRootRef = { current: options.contentRoot };
  return renderHook(() =>
    useScrollMarkRead({
      surface: options.surface,
      contentRootRef,
      entries: options.entries ?? [makeEntry("e1")],
      enabled: true,
      unreadOnly: options.unreadOnly ?? false,
      hasNextPage: true,
      resetKey: "k",
      timing: options.timing,
      entryTiming: options.entryTiming,
      deferRemoval: options.deferRemoval,
      shouldSkipEntry: options.shouldSkipEntry,
    }),
  );
}

describe("useScrollMarkRead 的已读判定时机", () => {
  beforeEach(() => {
    vi.useFakeTimers();
    FakeObserver.instances = [];
    markManyAsRead.mockClear();
    removeFromUnreadList.mockClear();
    removeReadEntriesFromUnreadList.mockClear();
    vi.stubGlobal("IntersectionObserver", FakeObserver as unknown as typeof IntersectionObserver);
    vi.stubGlobal("requestAnimationFrame", (cb: FrameRequestCallback) => {
      cb(0);
      return 0;
    });
  });

  afterEach(() => {
    vi.useRealTimers();
    vi.unstubAllGlobals();
  });

  it("scrollPast（默认）：条目滚出顶部才标记已读", () => {
    const container = document.createElement("div");
    const { contentRoot, card, surface } = makeHarness(container);
    renderScrollMarkRead({ contentRoot, surface });

    const observer = FakeObserver.instances.at(-1) as FakeObserver;
    expect(observer).toBeTruthy();

    observer.emit([{ target: card, isIntersecting: true, bottom: 200 }]);
    vi.advanceTimersByTime(3000);
    expect(markManyAsRead).not.toHaveBeenCalled();

    // 滚出顶部（bottom 在根顶部之上）
    observer.emit([{ target: card, isIntersecting: false, bottom: -20 }]);
    vi.advanceTimersByTime(3000);
    expect(markManyAsRead).toHaveBeenCalledTimes(1);
    const [firstCall] = markManyAsRead.mock.calls;
    expect(firstCall?.[0]).toMatchObject({ ids: ["e1"], read: true });
  });

  it("脱离文档 / 零尺寸节点的回调不能当作滚出顶部（推荐视图社媒占位卡换节点）", async () => {
    const container = document.createElement("div");
    const { contentRoot, card, surface } = makeHarness(container);
    renderScrollMarkRead({ contentRoot, surface });

    const observer = FakeObserver.instances.at(-1) as FakeObserver;
    // 首屏看到社媒占位卡（进入过视口）
    observer.emit([{ target: card, isIntersecting: true, bottom: 200 }]);

    // 占位节点进入 inView 后被 React 换成真实卡片：旧节点脱离文档，浏览器对旧节点
    // 补发一次 isIntersecting=false、rect/rootBounds 全 0 的回调（不是滚出顶部）
    card.remove();
    const zeroRect = {
      top: 0,
      bottom: 0,
      left: 0,
      right: 0,
      width: 0,
      height: 0,
    } as DOMRect;
    observer.callback(
      [
        {
          target: card,
          isIntersecting: false,
          boundingClientRect: zeroRect,
          intersectionRatio: 0,
          intersectionRect: zeroRect,
          rootBounds: zeroRect,
          time: 0,
        } as unknown as IntersectionObserverEntry,
      ],
      observer as unknown as IntersectionObserver,
    );
    await act(async () => {
      vi.advanceTimersByTime(3000);
    });
    expect(markManyAsRead).not.toHaveBeenCalled();

    // 换成真实卡片后照常：看到不标，滚出顶部才标
    // （1000ms 宽限计时到点会重建 observer，故这里取最新实例）
    const latest = FakeObserver.instances.at(-1) as FakeObserver;
    const nextCard = document.createElement("div");
    nextCard.dataset.entryId = "e1";
    nextCard.getBoundingClientRect = () =>
      ({ top: 100, bottom: 200, height: 100, left: 0, right: 600, width: 600 }) as DOMRect;
    contentRoot.appendChild(nextCard);
    await act(async () => {
      await new Promise<void>((res) => queueMicrotask(() => res()));
    });
    expect(latest.elements).toContain(nextCard);

    latest.emit([{ target: nextCard, isIntersecting: true, bottom: 200 }]);
    vi.advanceTimersByTime(3000);
    expect(markManyAsRead).not.toHaveBeenCalled();

    latest.emit([{ target: nextCard, isIntersecting: false, bottom: -20 }]);
    vi.advanceTimersByTime(3000);
    expect(markManyAsRead).toHaveBeenCalledTimes(1);
    expect(markManyAsRead.mock.calls[0]?.[0]).toMatchObject({
      ids: ["e1"],
      read: true,
    });
  });

  it("shouldSkipEntry 命中的条目滑过去也不标已读（R18 保护）", () => {
    const container = document.createElement("div");
    const { contentRoot, card, surface } = makeHarness(container);
    const card2 = document.createElement("div");
    card2.dataset.entryId = "e2";
    card2.getBoundingClientRect = () =>
      ({ top: 300, bottom: 400, height: 100, left: 0, right: 600, width: 600 }) as DOMRect;
    contentRoot.appendChild(card2);

    renderScrollMarkRead({
      contentRoot,
      surface,
      entries: [makeEntry("e1"), makeEntry("e2")],
      shouldSkipEntry: (entry) => entry.id === "e1",
    });

    const observer = FakeObserver.instances.at(-1) as FakeObserver;
    expect(observer).toBeTruthy();

    // 两条都滚出顶部：e1 被跳过，只有 e2 该标已读
    observer.emit([
      { target: card, isIntersecting: false, bottom: -20 },
      { target: card2, isIntersecting: false, bottom: -20 },
    ]);
    vi.advanceTimersByTime(3000);

    expect(markManyAsRead).toHaveBeenCalledTimes(1);
    expect(markManyAsRead.mock.calls[0]?.[0]).toMatchObject({
      ids: ["e2"],
      read: true,
    });
  });

  it("虚拟列表：滚动后新挂载的行也会被 observe 并正常标记", async () => {
    const container = document.createElement("div");
    const { contentRoot, card, surface } = makeHarness(container);
    renderScrollMarkRead({
      contentRoot,
      surface,
      entries: [makeEntry("e1"), makeEntry("e2")],
    });

    const observer = FakeObserver.instances.at(-1) as FakeObserver;
    expect(observer.elements).toContain(card);

    // 模拟虚拟列表滚动：把 e2 新挂进 contentRoot（e1 仍在）。
    const card2 = document.createElement("div");
    card2.dataset.entryId = "e2";
    card2.getBoundingClientRect = () =>
      ({ top: 300, bottom: 400, height: 100, left: 0, right: 600, width: 600 }) as DOMRect;
    contentRoot.appendChild(card2);
    // 等 MutationObserver 回调（微任务）跑完
    await act(async () => {
      await new Promise<void>((res) => queueMicrotask(() => res()));
    });

    expect(observer.elements).toContain(card2);

    // 新行滚出顶部照样能标记已读（旧实现只 observe 首屏节点，e2 会漏）
    observer.emit([{ target: card2, isIntersecting: false, bottom: -20 }]);
    vi.advanceTimersByTime(3000);
    expect(markManyAsRead).toHaveBeenCalledTimes(1);
    expect(markManyAsRead.mock.calls[0]?.[0]).toMatchObject({ ids: ["e2"], read: true });
  });

  it("onVisible（Folo 语义）：进入视口并停留后即标记已读", () => {
    const container = document.createElement("div");
    const { contentRoot, card, surface } = makeHarness(container);
    renderScrollMarkRead({ contentRoot, surface, timing: "onVisible" });

    const observer = FakeObserver.instances.at(-1) as FakeObserver;
    observer.emit([{ target: card, isIntersecting: true, bottom: 200 }]);

    // 停留时间未到：不标记
    vi.advanceTimersByTime(300);
    expect(markManyAsRead).not.toHaveBeenCalled();

    vi.advanceTimersByTime(2000);
    expect(markManyAsRead).toHaveBeenCalledTimes(1);
    const [visibleCall] = markManyAsRead.mock.calls;
    expect(visibleCall?.[0]?.ids).toEqual(["e1"]);
  });

  it("只看未读 + onVisible：标完一批后不再自动继续，等用户滚动才接着判", () => {
    const container = document.createElement("div");
    const { contentRoot, card, surface } = makeHarness(container);
    // 让 surface 支持订阅滚动（真实实现里有，桩里补上）
    const listeners: Array<() => void> = [];
    (surface as unknown as { subscribe: (fn: () => void) => () => void }).subscribe = (
      fn,
    ) => {
      listeners.push(fn);
      return () => undefined;
    };
    // 让标记成功后真的走 onSuccess（真实实现里那里会移除未读项、进入「等用户滚动」）
    markManyAsRead.mockImplementation(
      (_payload: unknown, opts?: { onSuccess?: () => void }) =>
        opts?.onSuccess?.(),
    );

    // 第二张卡片：模拟「上一批被移除后顶上来」的下一批
    const card2 = document.createElement("div");
    card2.dataset.entryId = "e2";
    card2.getBoundingClientRect = () =>
      ({ top: 100, bottom: 200, height: 100, left: 0, right: 600, width: 600 }) as DOMRect;
    contentRoot.appendChild(card2);

    renderScrollMarkRead({
      contentRoot,
      surface,
      timing: "onVisible",
      unreadOnly: true,
      // 这一条测的是**旧的即时摘除**路径（摘掉了才会「顶上来」，才需要「等用户再滚」的自锁）；
      // 默认档（延迟摘除）见下面那条 20-3 用例。
      deferRemoval: false,
      entries: [makeEntry("e1"), makeEntry("e2")],
    });

    const observer = FakeObserver.instances.at(-1) as FakeObserver;
    observer.emit([{ target: card, isIntersecting: true, bottom: 200 }]);
    vi.advanceTimersByTime(3000);
    expect(markManyAsRead).toHaveBeenCalledTimes(1);

    // 用户没滚动：被顶上来的一批不该继续标（否则整列表会自己读完消失）
    observer.emit([{ target: card2, isIntersecting: true, bottom: 200 }]);
    vi.advanceTimersByTime(3000);
    expect(markManyAsRead).toHaveBeenCalledTimes(1);

    // 用户滚一次之后可以继续
    listeners.forEach((fn) => fn());
    const next = FakeObserver.instances.at(-1) as FakeObserver;
    next.emit([{ target: card2, isIntersecting: true, bottom: 200 }]);
    vi.advanceTimersByTime(3000);
    expect(markManyAsRead).toHaveBeenCalledTimes(2);
  });

  it("onVisible：还没到停留时间就划走，不标记", () => {
    const container = document.createElement("div");
    const { contentRoot, card, surface } = makeHarness(container);
    renderScrollMarkRead({ contentRoot, surface, timing: "onVisible" });

    const observer = FakeObserver.instances.at(-1) as FakeObserver;
    observer.emit([{ target: card, isIntersecting: true, bottom: 200 }]);
    vi.advanceTimersByTime(200);
    observer.emit([{ target: card, isIntersecting: false, bottom: 900 }]);
    vi.advanceTimersByTime(3000);

    expect(markManyAsRead).not.toHaveBeenCalled();
  });

  it("entryTiming 按条目解析：看到即已读 / 滚出顶部 / 不参与可混在同一列表", () => {
    const container = document.createElement("div");
    const { contentRoot, card: card1, surface } = makeHarness(container);
    const card2 = document.createElement("div");
    card2.dataset.entryId = "e2";
    card2.getBoundingClientRect = () =>
      ({ top: 300, bottom: 400, height: 100, left: 0, right: 600, width: 600 }) as DOMRect;
    const card3 = document.createElement("div");
    card3.dataset.entryId = "e3";
    card3.getBoundingClientRect = () =>
      ({ top: 500, bottom: 600, height: 100, left: 0, right: 600, width: 600 }) as DOMRect;
    contentRoot.append(card2, card3);

    renderScrollMarkRead({
      contentRoot,
      surface,
      entries: [makeEntry("e1"), makeEntry("e2"), makeEntry("e3")],
      entryTiming: (entry) =>
        entry.id === "e1"
          ? "onVisible"
          : entry.id === "e2"
            ? "scrollPast"
            : null,
    });

    const observer = FakeObserver.instances.at(-1) as FakeObserver;
    // e3 不参与滚动自动标已读：不 observe
    expect(observer.elements).toContain(card1);
    expect(observer.elements).toContain(card2);
    expect(observer.elements).not.toContain(card3);

    // 两条都进入视口：只有 e1（看到即已读）在停留后标已读，e2（滚出顶部）不能标
    observer.emit([
      { target: card1, isIntersecting: true, bottom: 200 },
      { target: card2, isIntersecting: true, bottom: 400 },
    ]);
    vi.advanceTimersByTime(3000);
    expect(markManyAsRead).toHaveBeenCalledTimes(1);
    expect(markManyAsRead.mock.calls[0]?.[0]).toMatchObject({
      ids: ["e1"],
      read: true,
    });

    // e2 滚出顶部后才标已读；e3 永不参与
    observer.emit([{ target: card2, isIntersecting: false, bottom: -20 }]);
    vi.advanceTimersByTime(3000);
    expect(markManyAsRead).toHaveBeenCalledTimes(2);
    expect(markManyAsRead.mock.calls[1]?.[0]).toMatchObject({
      ids: ["e2"],
      read: true,
    });
    const allIds = markManyAsRead.mock.calls.flatMap(
      (call) => (call[0] as { ids: string[] }).ids,
    );
    expect(allIds).not.toContain("e3");
  });

  it("enabled=false 时不观察也不标记", () => {
    const container = document.createElement("div");
    const { contentRoot, surface } = makeHarness(container);
    const contentRootRef = { current: contentRoot };
    renderHook(() =>
      useScrollMarkRead({
        surface,
        contentRootRef,
        entries: [makeEntry("e1")],
        enabled: false,
        unreadOnly: false,
        hasNextPage: true,
        resetKey: "k",
      }),
    );

    expect(FakeObserver.instances).toHaveLength(0);
    expect(markManyAsRead).not.toHaveBeenCalled();
  });

  it("20-3 默认档：标成已读不实时摘掉，离开列表（resetKey 变）时才摘", async () => {
    const container = document.createElement("div");
    const { contentRoot, card, surface } = makeHarness(container);
    // 让标记成功后真的走 onSuccess（真实实现里那里会决定「摘 / 先不摘」）
    markManyAsRead.mockImplementation(
      (_payload: unknown, opts?: { onSuccess?: () => void }) =>
        opts?.onSuccess?.(),
    );

    const contentRootRef = { current: contentRoot };
    const { rerender } = renderHook(
      ({ resetKey }: { resetKey: string }) =>
        useScrollMarkRead({
          surface,
          contentRootRef,
          entries: [makeEntry("e1")],
          enabled: true,
          unreadOnly: true,
          hasNextPage: true,
          resetKey,
        }),
      { initialProps: { resetKey: "k1" } },
    );

    const observer = FakeObserver.instances.at(-1) as FakeObserver;
    observer.emit([{ target: card, isIntersecting: true, bottom: 200 }]);
    observer.emit([{ target: card, isIntersecting: false, bottom: -20 }]);
    vi.advanceTimersByTime(3000);

    expect(markManyAsRead).toHaveBeenCalledTimes(1);
    // 关键：不实时摘（否则条目被往上顶）
    expect(removeFromUnreadList).not.toHaveBeenCalled();

    // 离开这个列表（换订阅 / 换视图 / 换已读态都会让 resetKey 变）→ 这时才摘
    // 用 act 包住，确保 resetKey 那个 effect 真的跑完
    await act(async () => {
      rerender({ resetKey: "k2" });
    });
    expect(removeFromUnreadList).toHaveBeenCalledTimes(1);
    const [removed] = removeFromUnreadList.mock.calls;
    expect(Array.from(removed?.[0] as Set<string>)).toEqual(["e1"]);
    // 兜底清理也要跑：离开列表时按 read 扫一遍所有 unreadOnly 缓存，摘掉残留已读条目
    // （该 effect 在挂载时也会跑一次，故这里只断言「被调用」而非次数）
    expect(removeReadEntriesFromUnreadList).toHaveBeenCalled();
  });
});

/**
 * 58-2（用户 2026-10-29「通知视图滚出顶部失效」）：
 * 通知时间线把同一时间桶里太密集的条目吸成「小节点 + N 条」的簇 —— 那些条目
 * 没有自己的 DOM 节点，旧实现（只认 `[data-entry-id]`）永远观察不到，滚过去也不标已读。
 */
describe("useScrollMarkRead · 通知时间线折叠簇（58-2）", () => {
  beforeEach(() => {
    vi.useFakeTimers();
    FakeObserver.instances = [];
    markManyAsRead.mockClear();
    removeFromUnreadList.mockClear();
    removeReadEntriesFromUnreadList.mockClear();
    vi.stubGlobal("IntersectionObserver", FakeObserver as unknown as typeof IntersectionObserver);
    vi.stubGlobal("requestAnimationFrame", (cb: FrameRequestCallback) => {
      cb(0);
      return 0;
    });
  });

  afterEach(() => {
    vi.useRealTimers();
    vi.unstubAllGlobals();
  });

  it("簇节点（data-cluster-entry-ids）滚出顶部后，整簇条目一次标为已读", () => {
    const container = document.createElement("div");
    const contentRoot = document.createElement("div");
    const cluster = document.createElement("div");
    cluster.dataset.clusterEntryIds = "c1,c2,c3";
    cluster.getBoundingClientRect = () =>
      ({ top: 100, bottom: 200, height: 100, left: 0, right: 600, width: 600 }) as DOMRect;
    contentRoot.appendChild(cluster);
    container.appendChild(contentRoot);

    const surface = {
      kind: "element",
      getViewportRect: () => ({ top: 0, bottom: 800, left: 0, right: 600, height: 800, width: 600 }),
      getIntersectionRoot: () => contentRoot,
      scrollBy: vi.fn(),
      getScrollTop: () => 0,
      getScrollHeight: () => 2000,
    } as unknown as ScrollSurface;

    renderHook(() =>
      useScrollMarkRead({
        surface,
        contentRootRef: { current: contentRoot },
        entries: [makeEntry("c1"), makeEntry("c2"), makeEntry("c3")],
        enabled: true,
        unreadOnly: false,
        hasNextPage: true,
        resetKey: "k",
      }),
    );

    const observer = FakeObserver.instances.at(-1) as FakeObserver;
    expect(observer).toBeTruthy();
    // 看到簇（还没滚出去）
    observer.emit([{ target: cluster, isIntersecting: true, bottom: 200 }]);
    vi.advanceTimersByTime(3000);
    expect(markManyAsRead).not.toHaveBeenCalled();

    // 簇整体滚出顶部
    observer.emit([{ target: cluster, isIntersecting: false, bottom: -20 }]);
    vi.advanceTimersByTime(3000);

    expect(markManyAsRead).toHaveBeenCalledTimes(1);
    const [call] = markManyAsRead.mock.calls;
    expect((call?.[0] as { ids: string[] }).ids.sort()).toEqual(["c1", "c2", "c3"]);
  });

  it("簇里没被看到的条目不标（必须先进入过视口）", () => {
    const container = document.createElement("div");
    const contentRoot = document.createElement("div");
    const cluster = document.createElement("div");
    cluster.dataset.clusterEntryIds = "c1,c2";
    cluster.getBoundingClientRect = () =>
      ({ top: 1000, bottom: 1100, height: 100, left: 0, right: 600, width: 600 }) as DOMRect;
    contentRoot.appendChild(cluster);
    container.appendChild(contentRoot);

    const surface = {
      kind: "element",
      getViewportRect: () => ({ top: 0, bottom: 800, left: 0, right: 600, height: 800, width: 600 }),
      getIntersectionRoot: () => contentRoot,
      scrollBy: vi.fn(),
      getScrollTop: () => 0,
      getScrollHeight: () => 2000,
    } as unknown as ScrollSurface;

    renderHook(() =>
      useScrollMarkRead({
        surface,
        contentRootRef: { current: contentRoot },
        entries: [makeEntry("c1"), makeEntry("c2")],
        enabled: true,
        unreadOnly: false,
        hasNextPage: true,
        resetKey: "k",
      }),
    );

    const observer = FakeObserver.instances.at(-1) as FakeObserver;
    // 从未 intersect，直接非相交 → 不能标
    observer.emit([{ target: cluster, isIntersecting: false, bottom: -20 }]);
    vi.advanceTimersByTime(3000);

    expect(markManyAsRead).not.toHaveBeenCalled();
  });
});
