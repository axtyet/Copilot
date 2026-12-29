import { act, cleanup, render, screen, waitFor } from "@testing-library/react";
import { useEffect, useRef, useState, type ReactNode } from "react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { Entry } from "@/types/api";
import type { MobileEntryPagerController } from "./mobile-entry-pager-context";

const mocks = vi.hoisted(() => ({
  selectEntry: vi.fn(),
  onBack: vi.fn(),
  onBackDragOffset: vi.fn(),
  getEntry: vi.fn(),
  noMotion: false,
  swipeMode: "horizontal" as "horizontal" | "vertical",
  controller: null as MobileEntryPagerController | null,
  feeds: [] as { id: string; title: string }[],
}));

vi.mock("@/api", () => ({
  getEntry: mocks.getEntry,
}));

vi.mock("@/hooks/useSelection", () => ({
  useSelection: () => ({ selectEntry: mocks.selectEntry }),
}));

vi.mock("@/hooks/useFeeds", () => ({
  useFeeds: () => ({ data: mocks.feeds }),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

vi.mock("@/hooks/useUISettings", () => ({
  useUISettingKey: (key: string) => {
    if (key === "reduceMotion") return mocks.noMotion;
    if (key === "articlePushDirection") return mocks.noMotion ? "none" : "right";
    if (key === "mobileEntrySwipeMode") return mocks.swipeMode;
    return undefined;
  },
}));

import { entriesInfiniteQueryKey } from "@/lib/entries-query-key";
import { MobileEntryPager } from "./MobileEntryPager";
import {
  registerMobileEntryList,
  resetMobileEntryListRegistration,
} from "./mobile-entry-neighbors";
import { useMobileEntryPager } from "./mobile-entry-pager-context";
import type { MobileEntryPagerPageState } from "./MobileEntryPager";
import { MobileEntryEdgePeek } from "./MobileEntryEdgePeek";

const VIEWPORT_WIDTH = 390;
const LIST_KEY = entriesInfiniteQueryKey({
  contentType: "article",
  unreadOnly: false,
});

let now = 1000;
let setHarnessEntryId: ((id: string) => void) | null = null;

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

function makeClient(ids: string[]): QueryClient {
  const client = new QueryClient({
    defaultOptions: { queries: { retry: false } },
  });
  client.setQueryData(LIST_KEY, {
    pages: [{ entries: ids.map(makeEntry) }],
  });
  registerMobileEntryList(LIST_KEY);
  return client;
}

function ControllerProbe() {
  const controller = useMobileEntryPager();
  useEffect(() => {
    mocks.controller = controller;
    return () => {
      mocks.controller = null;
    };
  }, [controller]);
  return null;
}

function PagerHarness({
  client,
  initialId,
  pageExtra,
  active = true,
  withBack = true,
}: {
  client: QueryClient;
  initialId: string;
  pageExtra?: (id: string) => ReactNode;
  active?: boolean;
  withBack?: boolean;
}) {
  const [entryId, setEntryId] = useState(initialId);
  useEffect(() => {
    setHarnessEntryId = setEntryId;
    return () => {
      setHarnessEntryId = null;
    };
  }, []);
  return (
    <QueryClientProvider client={client}>
      <MobileEntryPager
        entryId={entryId}
        active={active}
        onBack={withBack ? mocks.onBack : undefined}
        onBackDragOffset={withBack ? mocks.onBackDragOffset : undefined}
        renderEntry={(id, state: MobileEntryPagerPageState) => (
          <div
            data-testid={`page-${id}`}
            data-page-active={state.pageActive ? "true" : "false"}
            data-arrived={state.arrivedBySwitch ? "true" : "false"}
          >
            <ControllerProbe />
            <span>{`content ${id}`}</span>
            {pageExtra?.(id)}
          </div>
        )}
      />
    </QueryClientProvider>
  );
}

function EdgePeekHost({ id }: { id: string }) {
  const rootRef = useRef<HTMLDivElement>(null);
  const [scrollNode, setScrollNode] = useState<HTMLDivElement | null>(null);
  return (
    <div ref={rootRef} data-testid={`peek-root-${id}`}>
      <div ref={setScrollNode} data-testid={`peek-scroller-${id}`} />
      <MobileEntryEdgePeek
        entryId={id}
        scrollNode={scrollNode}
        rootRef={rootRef}
      />
    </div>
  );
}

function touchEvent(
  type: "touchstart" | "touchmove" | "touchend" | "touchcancel",
  x: number,
  y: number,
  touchCount = 1,
) {
  const event = new Event(type, { bubbles: true, cancelable: true });
  const active = type === "touchstart" || type === "touchmove";
  const touches = active
    ? Array.from({ length: touchCount }, (_, index) => ({
        clientX: x,
        clientY: y,
        identifier: index + 1,
      }))
    : [];
  Object.defineProperty(event, "touches", { value: touches });
  Object.defineProperty(event, "changedTouches", {
    value: [{ clientX: x, clientY: y, identifier: 1 }],
  });
  return event;
}

function fireTouch(
  target: Element,
  type: "touchstart" | "touchmove" | "touchend" | "touchcancel",
  x: number,
  y: number,
  advanceMs = 0,
  touchCount = 1,
) {
  now += advanceMs;
  const event = touchEvent(type, x, y, touchCount);
  act(() => {
    target.dispatchEvent(event);
  });
  return event;
}

function fireTransitionEnd(target: Element) {
  const event = new Event("transitionend", { bubbles: true });
  Object.defineProperty(event, "propertyName", { value: "transform" });
  act(() => {
    target.dispatchEvent(event);
  });
}

/** 记录一次同步样式变更里的全部 transform 值（含起点与终点），用于断言转场几何。 */
function captureTransforms(el: HTMLElement): () => string[] {
  const values: string[] = [];
  const pushTransform = (style: string | null | undefined) => {
    const match = /(?:^|;)\s*transform:\s*([^;]+)/.exec(style ?? "");
    values.push(match?.[1]?.trim() ?? "");
  };
  const observer = new MutationObserver(() => {});
  observer.observe(el, {
    attributes: true,
    attributeFilter: ["style"],
    attributeOldValue: true,
  });
  const initial = el.getAttribute("style");
  return () => {
    const records = observer.takeRecords();
    pushTransform(initial);
    for (const record of records) pushTransform(record.oldValue);
    pushTransform(el.getAttribute("style"));
    observer.disconnect();
    return values;
  };
}

function getTrack(container: HTMLElement): HTMLElement {
  return container.querySelector<HTMLElement>("[data-mobile-pager-track]")!;
}

function getRoot(container: HTMLElement): HTMLElement {
  return container.querySelector<HTMLElement>("[data-mobile-entry-pager]")!;
}

function pageIds(container: HTMLElement): string[] {
  return Array.from(
    container.querySelectorAll<HTMLElement>("[data-mobile-pager-page]"),
  ).map((el) => el.dataset.mobilePagerPage ?? "");
}

function pageEl(container: HTMLElement, id: string): HTMLElement {
  return container.querySelector<HTMLElement>(
    `[data-mobile-pager-page="${id}"]`,
  )!;
}

function translateX(transform: string): number {
  const match = /translate3d\((-?[\d.]+)px/.exec(transform);
  return match ? Number(match[1]) : Number.NaN;
}

function renderPager(ids: string[], initialId: string, extra?: (id: string) => ReactNode) {
  const client = makeClient(ids);
  const utils = render(
    <PagerHarness client={client} initialId={initialId} pageExtra={extra} />,
  );
  return { ...utils, client };
}

beforeEach(() => {
  now = 1000;
  mocks.noMotion = false;
  mocks.swipeMode = "horizontal";
  mocks.controller = null;
  mocks.feeds = [];
  mocks.selectEntry.mockReset();
  mocks.onBack.mockReset();
  mocks.onBackDragOffset.mockReset();
  mocks.selectEntry.mockImplementation((id: string | null) => {
    if (id && setHarnessEntryId) setHarnessEntryId(id);
  });
  mocks.getEntry.mockReset();
  mocks.getEntry.mockImplementation(async (id: string) => makeEntry(id));
  setHarnessEntryId = null;
  Object.defineProperty(window, "innerWidth", {
    configurable: true,
    writable: true,
    value: VIEWPORT_WIDTH,
  });
  vi.spyOn(performance, "now").mockImplementation(() => now);
});

afterEach(() => {
  cleanup();
  setHarnessEntryId = null;
  resetMobileEntryListRegistration();
  vi.restoreAllMocks();
});

describe("MobileEntryPager · 挂载与邻篇", () => {
  it("并排挂载当前列表里的上一篇 / 当前篇 / 下一篇（左→右），邻页 inert 且 pageActive=false", async () => {
    const { container, client } = renderPager(["a", "b", "c", "d"], "b");
    expect(pageIds(container)).toEqual(["a", "b", "c"]);

    const current = pageEl(container, "b");
    expect(current.dataset.active).toBe("true");
    expect(current.hasAttribute("inert")).toBe(false);
    expect(current.getAttribute("aria-hidden")).toBeNull();

    for (const id of ["a", "c"]) {
      const page = pageEl(container, id);
      expect(page.dataset.active).toBe("false");
      expect(page.hasAttribute("inert")).toBe(true);
      expect(page.getAttribute("aria-hidden")).toBe("true");
      expect(page.className).toContain("pointer-events-none");
      expect(screen.getByTestId(`page-${id}`).dataset.pageActive).toBe("false");
      expect(screen.getByTestId(`page-${id}`).dataset.arrived).toBe("false");
    }
    expect(screen.getByTestId("page-b").dataset.pageActive).toBe("true");
    expect(screen.getByTestId("page-b").dataset.arrived).toBe("false");

    // 预热邻篇详情，并提前挂载邻页真实内容
    await waitFor(() => {
      expect(mocks.getEntry).toHaveBeenCalledWith("a", expect.anything());
      expect(mocks.getEntry).toHaveBeenCalledWith("c", expect.anything());
    });

    // 严格当前列表口径：另一份更长且含当前条目的其它缓存不影响邻篇
    act(() => {
      client.setQueryData(
        entriesInfiniteQueryKey({ contentType: "recommended", unreadOnly: false }),
        {
          pages: [
            {
              entries: [
                makeEntry("x"),
                makeEntry("a"),
                makeEntry("b"),
                makeEntry("c"),
                makeEntry("d"),
                makeEntry("y"),
              ],
            },
          ],
        },
      );
    });
    expect(pageIds(container)).toEqual(["a", "b", "c"]);
  });

  it("首篇挂 [当前, 下一篇]、末篇挂 [上一篇, 当前]、单篇只挂一页", () => {
    const first = renderPager(["a", "b", "c"], "a");
    expect(pageIds(first.container)).toEqual(["a", "b"]);
    cleanup();

    const last = renderPager(["a", "b", "c"], "c");
    expect(pageIds(last.container)).toEqual(["b", "c"]);
    cleanup();

    const only = renderPager(["a"], "a");
    expect(pageIds(only.container)).toEqual(["a"]);
  });

  it("缓存列表追加下一页后自动出现新的邻页（右侧）", async () => {
    const { container, client } = renderPager(["a", "b"], "b");
    expect(pageIds(container)).toEqual(["a", "b"]);

    act(() => {
      client.setQueryData(LIST_KEY, {
        pages: [{ entries: ["a", "b", "c"].map(makeEntry) }],
      });
    });
    await waitFor(() => expect(pageIds(container)).toEqual(["a", "b", "c"]));
    expect(screen.getByTestId("page-c").dataset.pageActive).toBe("false");
  });
});

describe("MobileEntryPager · 无级跟手与松手切换", () => {
  it("向左拖 100px 轨道 1:1 跟手并露出下一篇；过阈值松手 transitionend 后 selectEntry(next) 恰一次并标 arrival", () => {
    const { container } = renderPager(["a", "b", "c"], "b");
    const root = getRoot(container);
    const track = getTrack(container);
    const nextPageBefore = pageEl(container, "c");
    expect(pageIds(container)).toEqual(["a", "b", "c"]);
    expect(translateX(track.style.transform)).toBe(-VIEWPORT_WIDTH);

    fireTouch(root, "touchstart", 300, 300);
    fireTouch(root, "touchmove", 200, 300, 100);
    expect(translateX(track.style.transform)).toBe(-VIEWPORT_WIDTH - 100);
    expect(track.style.transition).toBe("none");
    // 拖动中下一篇（右侧邻页）的真实内容已可见
    expect(screen.getByTestId("page-c").dataset.pageActive).toBe("false");
    expect(screen.getByText("content c")).toBeTruthy();

    fireTouch(root, "touchmove", 150, 300, 100);
    expect(translateX(track.style.transform)).toBe(-VIEWPORT_WIDTH - 150);

    // 未松手不切
    expect(mocks.selectEntry).not.toHaveBeenCalled();
    fireTouch(root, "touchend", 150, 300, 20);
    expect(mocks.selectEntry).not.toHaveBeenCalled();
    expect(track.style.transition).toContain("260ms");
    // 目标下一篇在右侧列（index 2），提交目标偏移 = base - width = -2 * width
    expect(translateX(track.style.transform)).toBe(-VIEWPORT_WIDTH * 2);

    fireTransitionEnd(track);
    expect(mocks.selectEntry).toHaveBeenCalledTimes(1);
    expect(mocks.selectEntry).toHaveBeenCalledWith("c");

    // 松手切换后新当前页 arrivedBySwitch=true，轨道无过渡归位
    expect(screen.getByTestId("page-c").dataset.pageActive).toBe("true");
    expect(screen.getByTestId("page-c").dataset.arrived).toBe("true");
    // 目标页 DOM 复用，不重新挂载、不闪白
    expect(pageEl(container, "c")).toBe(nextPageBefore);
    expect(screen.getByTestId("page-b").dataset.pageActive).toBe("false");
    expect(screen.getByTestId("page-b").dataset.arrived).toBe("false");
    // 新页序：c 是末篇 → [prev=b, current=c]，当前在第二格
    expect(pageIds(container)).toEqual(["b", "c"]);
    expect(translateX(track.style.transform)).toBe(-VIEWPORT_WIDTH);
    expect(track.style.transition).toBe("none");
  });

  it("方向回归：列表顺序 [a,b,c,d]，左滑到列表下一条（下一篇 c）、右滑到列表上一条（上一篇 a）", () => {
    // 左滑 → next
    const left = renderPager(["a", "b", "c", "d"], "b");
    const leftRoot = getRoot(left.container);
    const leftTrack = getTrack(left.container);
    expect(pageIds(left.container)).toEqual(["a", "b", "c"]); // 左→右：[prev, current, next]
    fireTouch(leftRoot, "touchstart", 300, 300);
    fireTouch(leftRoot, "touchmove", 150, 300, 100);
    fireTouch(leftRoot, "touchend", 150, 300, 20);
    fireTransitionEnd(leftTrack);
    expect(mocks.selectEntry).toHaveBeenLastCalledWith("c");
    left.unmount();
    mocks.selectEntry.mockClear();

    // 右滑 → previous
    const right = renderPager(["a", "b", "c", "d"], "b");
    const rightRoot = getRoot(right.container);
    const rightTrack = getTrack(right.container);
    expect(pageIds(right.container)).toEqual(["a", "b", "c"]);
    fireTouch(rightRoot, "touchstart", 160, 300);
    fireTouch(rightRoot, "touchmove", 310, 300, 100);
    fireTouch(rightRoot, "touchend", 310, 300, 20);
    fireTransitionEnd(rightTrack);
    expect(mocks.selectEntry).toHaveBeenLastCalledWith("a");
  });

  it("向右拖过阈值松手切到上一篇（右 85% 区仍切篇，不移动 root、不返回）", () => {
    const { container } = renderPager(["a", "b", "c"], "b");
    const root = getRoot(container);
    const track = getTrack(container);
    expect(pageIds(container)).toEqual(["a", "b", "c"]);

    fireTouch(root, "touchstart", 160, 300);
    fireTouch(root, "touchmove", 310, 300, 100);
    expect(translateX(track.style.transform)).toBe(-VIEWPORT_WIDTH + 150);
    expect(screen.getByTestId("page-a").dataset.pageActive).toBe("false");
    expect(root.style.transform).toBe("");
    fireTouch(root, "touchend", 310, 300, 20);
    // previous 在左侧列（index 0），提交目标偏移 = base + width = 0
    expect(translateX(track.style.transform)).toBe(0);
    expect(root.style.transform).toBe("");
    fireTransitionEnd(track);
    expect(mocks.selectEntry).toHaveBeenCalledTimes(1);
    expect(mocks.selectEntry).toHaveBeenCalledWith("a");
    expect(mocks.onBack).not.toHaveBeenCalled();
    expect(screen.getByTestId("page-a").dataset.pageActive).toBe("true");
    expect(screen.getByTestId("page-a").dataset.arrived).toBe("true");
    expect(pageIds(container)).toEqual(["a", "b"]);
  });

  it("滑到上一篇后再向左滑回：下一篇重新标记 arrival", () => {
    const { container } = renderPager(["a", "b", "c"], "b");
    const root = getRoot(container);
    const track = getTrack(container);

    // b 右滑到上一篇 a
    fireTouch(root, "touchstart", 160, 300);
    fireTouch(root, "touchmove", 310, 300, 100);
    fireTouch(root, "touchend", 310, 300, 20);
    fireTransitionEnd(track);
    expect(mocks.selectEntry).toHaveBeenLastCalledWith("a");
    expect(screen.getByTestId("page-a").dataset.arrived).toBe("true");

    // 当前页序 [current=a, next=b]，向左拖回下一篇 b
    fireTouch(root, "touchstart", 300, 300);
    fireTouch(root, "touchmove", 150, 300, 100);
    fireTouch(root, "touchend", 150, 300, 20);
    fireTransitionEnd(track);
    expect(mocks.selectEntry).toHaveBeenLastCalledWith("b");
    expect(screen.getByTestId("page-b").dataset.pageActive).toBe("true");
    expect(screen.getByTestId("page-b").dataset.arrived).toBe("true");
  });

  it("快速轻扫（位移 < 26% 但速度够）左滑提交下一篇；慢速微小位移回弹不切", () => {
    const { container } = renderPager(["a", "b", "c"], "b");
    const root = getRoot(container);
    const track = getTrack(container);

    // 快速轻扫：向左 24px / 20ms = 1.2px/ms → next
    fireTouch(root, "touchstart", 300, 300);
    fireTouch(root, "touchmove", 276, 300, 20);
    fireTouch(root, "touchend", 276, 300, 10);
    expect(track.style.transition).toContain("260ms");
    fireTransitionEnd(track);
    expect(mocks.selectEntry).toHaveBeenCalledWith("c");

    cleanup();
    mocks.selectEntry.mockClear();

    // 慢速小位移：向左 15px / 100ms，未过阈值，回弹
    const slow = renderPager(["a", "b", "c"], "b");
    const slowRoot = getRoot(slow.container);
    const slowTrack = getTrack(slow.container);
    fireTouch(slowRoot, "touchstart", 300, 300);
    fireTouch(slowRoot, "touchmove", 285, 300, 100);
    fireTouch(slowRoot, "touchend", 285, 300, 40);
    expect(mocks.selectEntry).not.toHaveBeenCalled();
    expect(slowTrack.style.transition).toContain("240ms");
    expect(translateX(slowTrack.style.transform)).toBe(-VIEWPORT_WIDTH);
  });

  it("边界阻尼回弹：第一篇右滑（无 previous，左侧露空白）、最后一篇左滑（无 next，右侧露空白）继续拖带阻尼且有上限，松手回弹不切", () => {
    // 第一篇：没有 previous，向右拖 200px（左侧露空白）
    const first = renderPager(["a", "b"], "a");
    const firstRoot = getRoot(first.container);
    const firstTrack = getTrack(first.container);
    const firstBase = 0;
    expect(translateX(firstTrack.style.transform)).toBe(firstBase);
    fireTouch(firstRoot, "touchstart", 100, 300);
    fireTouch(firstRoot, "touchmove", 300, 300, 100);
    const firstOffset = translateX(firstTrack.style.transform) - firstBase;
    expect(firstOffset).toBeCloseTo(200 * 0.45, 5);
    expect(Math.abs(firstOffset)).toBeLessThan(200);
    expect(Math.abs(firstOffset)).toBeLessThanOrEqual(VIEWPORT_WIDTH * 0.26 + 0.001);
    fireTouch(firstRoot, "touchend", 300, 300, 20);
    expect(translateX(firstTrack.style.transform)).toBe(firstBase);
    expect(mocks.selectEntry).not.toHaveBeenCalled();
    expect(mocks.onBack).not.toHaveBeenCalled();
    cleanup();

    // 最后一篇：没有 next，向左拖 200px（右侧露空白）
    const last = renderPager(["a", "b"], "b");
    const lastRoot = getRoot(last.container);
    const lastTrack = getTrack(last.container);
    const lastBase = -VIEWPORT_WIDTH;
    expect(translateX(lastTrack.style.transform)).toBe(lastBase);
    fireTouch(lastRoot, "touchstart", 350, 300);
    fireTouch(lastRoot, "touchmove", 150, 300, 100);
    const lastOffset = translateX(lastTrack.style.transform) - lastBase;
    expect(lastOffset).toBeCloseTo(-200 * 0.45, 5);
    expect(Math.abs(lastOffset)).toBeLessThan(200);
    expect(Math.abs(lastOffset)).toBeLessThanOrEqual(VIEWPORT_WIDTH * 0.26 + 0.001);
    fireTouch(lastRoot, "touchend", 150, 300, 20);
    expect(translateX(lastTrack.style.transform)).toBe(lastBase);
    expect(mocks.selectEntry).not.toHaveBeenCalled();
    expect(mocks.onBack).not.toHaveBeenCalled();
    cleanup();

    // 单篇：两个方向都只阻尼、不切
    const only = renderPager(["a"], "a");
    const onlyRoot = getRoot(only.container);
    const onlyTrack = getTrack(only.container);
    fireTouch(onlyRoot, "touchstart", 200, 300);
    fireTouch(onlyRoot, "touchmove", 400, 300, 100);
    expect(translateX(onlyTrack.style.transform)).toBeCloseTo(200 * 0.45, 5);
    fireTouch(onlyRoot, "touchend", 400, 300, 20);
    expect(mocks.selectEntry).not.toHaveBeenCalled();
    fireTouch(onlyRoot, "touchstart", 200, 300);
    fireTouch(onlyRoot, "touchmove", 0, 300, 100);
    expect(translateX(onlyTrack.style.transform)).toBeCloseTo(-200 * 0.45, 5);
    fireTouch(onlyRoot, "touchend", 0, 300, 20);
    expect(mocks.selectEntry).not.toHaveBeenCalled();
  });

  it("边界可切：第一篇左滑可去下一篇、最后一篇右滑可去上一篇", () => {
    mocks.selectEntry.mockClear();
    // 第一篇 a：左滑 → 下一篇 b
    const first = renderPager(["a", "b"], "a");
    const firstRoot = getRoot(first.container);
    const firstTrack = getTrack(first.container);
    expect(translateX(firstTrack.style.transform)).toBe(0);
    fireTouch(firstRoot, "touchstart", 350, 300);
    fireTouch(firstRoot, "touchmove", 200, 300, 100);
    expect(translateX(firstTrack.style.transform)).toBe(-150);
    fireTouch(firstRoot, "touchend", 200, 300, 20);
    fireTransitionEnd(firstTrack);
    expect(mocks.selectEntry).toHaveBeenCalledWith("b");
    expect(screen.getByTestId("page-b").dataset.pageActive).toBe("true");
    expect(screen.getByTestId("page-b").dataset.arrived).toBe("true");
    cleanup();

    mocks.selectEntry.mockClear();
    // 最后一篇 b：右滑 → 上一篇 a
    const last = renderPager(["a", "b"], "b");
    const lastRoot = getRoot(last.container);
    const lastTrack = getTrack(last.container);
    expect(translateX(lastTrack.style.transform)).toBe(-VIEWPORT_WIDTH);
    fireTouch(lastRoot, "touchstart", 160, 300);
    fireTouch(lastRoot, "touchmove", 310, 300, 100);
    expect(translateX(lastTrack.style.transform)).toBe(-VIEWPORT_WIDTH + 150);
    fireTouch(lastRoot, "touchend", 310, 300, 20);
    fireTransitionEnd(lastTrack);
    expect(mocks.selectEntry).toHaveBeenCalledWith("a");
    expect(screen.getByTestId("page-a").dataset.pageActive).toBe("true");
    expect(screen.getByTestId("page-a").dataset.arrived).toBe("true");
  });
});

describe("MobileEntryPager · 左右手势分区（左 15% 右滑跟手返回 / 右 85% 切篇）", () => {
  it("原左区边界 x=60（≥58.5）已归右切篇区：右滑切上一篇、左滑轻扫切下一篇且不调 onBack / 不驱动返回视觉", () => {
    const { container } = renderPager(["a", "b", "c"], "b");
    const root = getRoot(container);
    const track = getTrack(container);

    // x=60 起手右滑：previous（a 在左侧），不返回
    fireTouch(root, "touchstart", 60, 300);
    fireTouch(root, "touchmove", 210, 300, 100);
    expect(translateX(track.style.transform)).toBe(-VIEWPORT_WIDTH + 150);
    expect(root.style.transform).toBe("");
    fireTouch(root, "touchend", 210, 300, 500);
    expect(mocks.onBack).not.toHaveBeenCalled();
    expect(mocks.onBackDragOffset).not.toHaveBeenCalled();
    expect(mocks.selectEntry).not.toHaveBeenCalled();
    expect(track.style.transition).toContain("260ms");
    expect(translateX(track.style.transform)).toBe(0);
    fireTransitionEnd(track);
    expect(mocks.selectEntry).toHaveBeenCalledTimes(1);
    expect(mocks.selectEntry).toHaveBeenCalledWith("a");
    expect(mocks.onBack).not.toHaveBeenCalled();
    expect(mocks.onBackDragOffset).not.toHaveBeenCalled();
    expect(screen.getByTestId("page-a").dataset.pageActive).toBe("true");

    // 当前首篇 a：[current=a, next=b]；x=60 起手左滑 24px/20ms 轻扫 → 下一篇 b，不返回
    fireTouch(root, "touchstart", 60, 300);
    fireTouch(root, "touchmove", 36, 300, 20);
    fireTouch(root, "touchend", 36, 300, 10);
    expect(mocks.onBack).not.toHaveBeenCalled();
    expect(mocks.onBackDragOffset).not.toHaveBeenCalled();
    expect(track.style.transition).toContain("260ms");
    expect(translateX(track.style.transform)).toBe(-VIEWPORT_WIDTH);
    fireTransitionEnd(track);
    expect(mocks.selectEntry).toHaveBeenCalledTimes(2);
    expect(mocks.selectEntry).toHaveBeenLastCalledWith("b");
    expect(mocks.onBack).not.toHaveBeenCalled();
    expect(mocks.onBackDragOffset).not.toHaveBeenCalled();
    expect(screen.getByTestId("page-b").dataset.pageActive).toBe("true");
  });

  it("左区右滑跟手：详情位移 1:1 随手指、轨道/root 不动；拖回起点附近且未过 1/3 屏宽松手回弹，不返回", () => {
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout"] });
    try {
      const { container } = renderPager(["a", "b", "c"], "b");
      const root = getRoot(container);
      const track = getTrack(container);
      const base = -VIEWPORT_WIDTH;

      // 起手 x=40（< 58.5），右移 60px：横向意图确认，开始跟手拖动
      fireTouch(root, "touchstart", 40, 300);
      const move1 = fireTouch(root, "touchmove", 100, 300, 100);
      expect(move1.defaultPrevented).toBe(true);
      expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(60, 0);
      expect(mocks.onBack).not.toHaveBeenCalled();
      expect(mocks.selectEntry).not.toHaveBeenCalled();
      expect(translateX(track.style.transform)).toBe(base);
      expect(root.style.transform).toBe("");

      // 继续右拖到 100px：1:1 跟手
      fireTouch(root, "touchmove", 140, 300, 100);
      expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(100, 0);

      // 拖回起点附近（dx=-5）：位移钳在 0，可取消
      fireTouch(root, "touchmove", 35, 300, 100);
      expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(0, 0);

      // 再拖到 100px（< 130px 阈值），慢速松手（stalled，无轻扫）→ 240ms 回弹
      fireTouch(root, "touchmove", 140, 300, 100);
      fireTouch(root, "touchend", 140, 300, 100);
      expect(mocks.onBack).not.toHaveBeenCalled();
      expect(mocks.selectEntry).not.toHaveBeenCalled();
      expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(0, 240);
      expect(translateX(track.style.transform)).toBe(base);
      expect(root.style.transform).toBe("");

      act(() => {
        vi.advanceTimersByTime(239);
      });
      expect(mocks.onBackDragOffset).not.toHaveBeenLastCalledWith(null);
      act(() => {
        vi.advanceTimersByTime(1);
      });
      expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(null);
      expect(mocks.onBack).not.toHaveBeenCalled();
      expect(mocks.selectEntry).not.toHaveBeenCalled();
      expect(translateX(track.style.transform)).toBe(base);
    } finally {
      vi.clearAllTimers();
      vi.useRealTimers();
    }
  });

  it("左区内向左滑忽略：不 preventDefault、不拖动详情、不切篇、不返回（慢滑与轻扫均不触发）", () => {
    const { container } = renderPager(["a", "b", "c"], "b");
    const root = getRoot(container);
    const track = getTrack(container);
    const base = -VIEWPORT_WIDTH;

    // 起手 x=50（< 58.5）向左拖 50px：系统语义忽略
    fireTouch(root, "touchstart", 50, 300);
    const move = fireTouch(root, "touchmove", 0, 300, 100);
    expect(move.defaultPrevented).toBe(false);
    expect(mocks.onBackDragOffset).not.toHaveBeenCalled();
    expect(mocks.onBack).not.toHaveBeenCalled();
    expect(mocks.selectEntry).not.toHaveBeenCalled();
    expect(root.style.transform).toBe("");
    expect(translateX(track.style.transform)).toBe(base);
    fireTouch(root, "touchend", 0, 300, 20);
    expect(mocks.onBackDragOffset).not.toHaveBeenCalled();
    expect(mocks.onBack).not.toHaveBeenCalled();

    // 左区内快速轻扫向左 30px：同样忽略
    fireTouch(root, "touchstart", 50, 300);
    const flick = fireTouch(root, "touchmove", 20, 300, 20);
    expect(flick.defaultPrevented).toBe(false);
    fireTouch(root, "touchend", 20, 300, 10);
    expect(mocks.onBackDragOffset).not.toHaveBeenCalled();
    expect(mocks.onBack).not.toHaveBeenCalled();
    expect(mocks.selectEntry).not.toHaveBeenCalled();
    expect(translateX(track.style.transform)).toBe(base);
  });

  it("未传 onBack（非文章正文）时左区也归滑动切篇：左区右滑切到上一篇", () => {
    const client = makeClient(["a", "b", "c"]);
    const { container } = render(
      <PagerHarness client={client} initialId="b" withBack={false} />,
    );
    const root = getRoot(container);
    const track = getTrack(container);
    const base = -VIEWPORT_WIDTH;

    fireTouch(root, "touchstart", 40, 300);
    const move = fireTouch(root, "touchmove", 190, 300, 100);
    expect(move.defaultPrevented).toBe(true);
    expect(mocks.onBack).not.toHaveBeenCalled();
    expect(mocks.onBackDragOffset).not.toHaveBeenCalled();
    expect(translateX(track.style.transform)).toBe(base + 150);
    expect(root.style.transform).toBe("");
    fireTouch(root, "touchend", 190, 300, 20);
    fireTransitionEnd(track);
    expect(mocks.selectEntry).toHaveBeenCalledWith("a");
    expect(pageIds(container)).toEqual(["a", "b"]);
  });

  it("上下滑动模式（mobileEntrySwipeMode=vertical）时：左右滑动不切篇，邻页仍挂载供页边预览转场", () => {
    mocks.swipeMode = "vertical";
    const { container } = renderPager(["a", "b", "c"], "b");
    const root = getRoot(container);
    const track = getTrack(container);
    const base = -VIEWPORT_WIDTH;

    // 邻页仍按 [上一篇, 当前篇, 下一篇] 挂载，requestSiblingSwitch 上下转场才有目标页
    expect(pageIds(container)).toEqual(["a", "b", "c"]);
    fireTouch(root, "touchstart", 160, 300);
    const move = fireTouch(root, "touchmove", 310, 300, 100);
    expect(move.defaultPrevented).toBe(false);
    expect(translateX(track.style.transform)).toBe(base);
    expect(root.style.transform).toBe("");
    fireTouch(root, "touchend", 310, 300, 20);
    fireTransitionEnd(track);
    expect(mocks.selectEntry).not.toHaveBeenCalled();
    expect(pageIds(container)).toEqual(["a", "b", "c"]);
  });

  it("左右滑动模式（默认 horizontal）：页边预览不渲染，横向滑动仍正常切篇", () => {
    mocks.swipeMode = "horizontal";
    mocks.feeds = [{ id: "feed-1", title: "Feed" }];
    const { container } = renderPager(["a", "b", "c"], "b", (id) =>
      id === "b" ? <EdgePeekHost id="b" /> : null,
    );
    expect(container.querySelector("[data-entry-peek-panel]")).toBeNull();
    const root = getRoot(container);
    const track = getTrack(container);
    fireTouch(root, "touchstart", 300, 300);
    fireTouch(root, "touchmove", 180, 300, 100);
    expect(translateX(track.style.transform)).toBe(-VIEWPORT_WIDTH - 120);
    fireTouch(root, "touchend", 180, 300, 20);
    fireTransitionEnd(track);
    expect(mocks.selectEntry).toHaveBeenCalledWith("c");
  });

  it("左区右滑过 1/3 屏宽松手：220ms 滑出收尾后清理视觉并调用一次 onBack，轨道不动", () => {
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout"] });
    try {
      const { container } = renderPager(["a", "b", "c"], "b");
      const root = getRoot(container);
      const track = getTrack(container);
      const base = -VIEWPORT_WIDTH;

      fireTouch(root, "touchstart", 40, 300);
      // dx=150 >= 390/3=130
      fireTouch(root, "touchmove", 190, 300, 100);
      expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(150, 0);
      expect(mocks.onBack).not.toHaveBeenCalled();

      fireTouch(root, "touchend", 190, 300, 50);
      expect(mocks.onBack).not.toHaveBeenCalled();
      expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(VIEWPORT_WIDTH, 220);
      expect(mocks.selectEntry).not.toHaveBeenCalled();
      expect(translateX(track.style.transform)).toBe(base);
      expect(root.style.transform).toBe("");

      // 收尾过渡中新手势应被锁定，不改变视觉、不重复提交
      fireTouch(root, "touchstart", 40, 300, 50);
      fireTouch(root, "touchmove", 150, 300, 50);
      expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(VIEWPORT_WIDTH, 220);
      fireTouch(root, "touchend", 150, 300, 20);

      act(() => {
        vi.advanceTimersByTime(219);
      });
      expect(mocks.onBack).not.toHaveBeenCalled();
      act(() => {
        vi.advanceTimersByTime(1);
      });
      expect(mocks.onBack).toHaveBeenCalledTimes(1);
      expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(null);
      expect(mocks.selectEntry).not.toHaveBeenCalled();
      expect(translateX(track.style.transform)).toBe(base);

      // 再次抬手/轻点不重复触发
      fireTouch(root, "touchstart", 40, 300);
      fireTouch(root, "touchend", 40, 300, 20);
      expect(mocks.onBack).toHaveBeenCalledTimes(1);
    } finally {
      vi.clearAllTimers();
      vi.useRealTimers();
    }
  });

  it("左区短距离快速轻扫（dx < 1/3 但 ≥24px 且速度 ≥0.45）松手提交返回", () => {
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout"] });
    try {
      const { container } = renderPager(["a", "b", "c"], "b");
      const root = getRoot(container);
      const track = getTrack(container);

      fireTouch(root, "touchstart", 40, 300);
      // dx=60 < 130；60px/60ms = 1.0px/ms
      fireTouch(root, "touchmove", 100, 300, 60);
      expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(60, 0);
      fireTouch(root, "touchend", 100, 300, 10);
      expect(mocks.onBack).not.toHaveBeenCalled();
      expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(
        VIEWPORT_WIDTH,
        220,
      );
      act(() => {
        vi.advanceTimersByTime(220);
      });
      expect(mocks.onBack).toHaveBeenCalledTimes(1);
      expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(null);
      expect(mocks.selectEntry).not.toHaveBeenCalled();
      expect(translateX(track.style.transform)).toBe(-VIEWPORT_WIDTH);
    } finally {
      vi.clearAllTimers();
      vi.useRealTimers();
    }
  });

  it("左区慢速小位移（dx < 1/3、速度不足）松手回弹，不误触发轻扫提交", () => {
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout"] });
    try {
      const { container } = renderPager(["a", "b", "c"], "b");
      const root = getRoot(container);

      fireTouch(root, "touchstart", 40, 300);
      // dx=40 >= 24 但 40px/200ms = 0.2px/ms < 0.45
      fireTouch(root, "touchmove", 80, 300, 200);
      fireTouch(root, "touchend", 80, 300, 20);
      expect(mocks.onBack).not.toHaveBeenCalled();
      expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(0, 240);
      act(() => {
        vi.advanceTimersByTime(240);
      });
      expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(null);
      expect(mocks.onBack).not.toHaveBeenCalled();
    } finally {
      vi.clearAllTimers();
      vi.useRealTimers();
    }
  });

  it("左区快速右拖后立即拖回起点附近：不继承旧正向速度误提交轻扫，松手回弹取消", () => {
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout"] });
    try {
      const { container } = renderPager(["a", "b", "c"], "b");
      const root = getRoot(container);

      fireTouch(root, "touchstart", 40, 300);
      // 第一段快速右拖 60px（60px/10ms = 6.0px/ms，正向平滑速度很大）
      fireTouch(root, "touchmove", 100, 300, 10);
      expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(60, 0);
      // 立刻拖回到 dx=25px（< 1/3 屏宽）：最近一次移动实际向左，不能沿用旧的正向平滑速度
      fireTouch(root, "touchmove", 65, 300, 10);
      expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(25, 0);
      fireTouch(root, "touchend", 65, 300, 10);
      expect(mocks.onBack).not.toHaveBeenCalled();
      expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(0, 240);

      act(() => {
        vi.advanceTimersByTime(240);
      });
      expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(null);
      expect(mocks.onBack).not.toHaveBeenCalled();
      expect(mocks.selectEntry).not.toHaveBeenCalled();

      // 拖回 25px 后收尾帧仅有一帧 1px/1ms 的向右抖动：两帧合计仍向左，不能误判轻扫提交
      fireTouch(root, "touchstart", 40, 300);
      fireTouch(root, "touchmove", 100, 300, 10);
      fireTouch(root, "touchmove", 64, 300, 10);
      expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(24, 0);
      fireTouch(root, "touchmove", 65, 300, 1);
      expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(25, 0);
      fireTouch(root, "touchend", 65, 300, 10);
      expect(mocks.onBack).not.toHaveBeenCalled();
      expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(0, 240);
      act(() => {
        vi.advanceTimersByTime(240);
      });
      expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(null);
      expect(mocks.onBack).not.toHaveBeenCalled();
    } finally {
      vi.clearAllTimers();
      vi.useRealTimers();
    }
  });

  it("左区跟手返回中第二根手指落下（多指）：取消手势并回弹复位、不关闭", () => {
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout"] });
    try {
      const { container } = renderPager(["a", "b", "c"], "b");
      const root = getRoot(container);
      const track = getTrack(container);

      fireTouch(root, "touchstart", 40, 300);
      fireTouch(root, "touchmove", 120, 300, 100);
      expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(80, 0);
      fireTouch(root, "touchmove", 120, 300, 10, 2);
      expect(mocks.onBack).not.toHaveBeenCalled();
      expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(0, 240);
      act(() => {
        vi.advanceTimersByTime(240);
      });
      expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(null);
      expect(mocks.onBack).not.toHaveBeenCalled();
      expect(mocks.selectEntry).not.toHaveBeenCalled();
      expect(translateX(track.style.transform)).toBe(-VIEWPORT_WIDTH);
    } finally {
      vi.clearAllTimers();
      vi.useRealTimers();
    }
  });

  it("左区跟手返回中 touchcancel / 新弹层：回弹复位、不关闭", () => {
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout"] });
    try {
      const { container } = renderPager(["a", "b", "c"], "b");
      const root = getRoot(container);
      const track = getTrack(container);

      // touchcancel：dx=110 < 130，取消手势走回弹
      fireTouch(root, "touchstart", 40, 300);
      fireTouch(root, "touchmove", 150, 300, 100);
      expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(110, 0);
      fireTouch(root, "touchcancel", 150, 300, 20);
      expect(mocks.onBack).not.toHaveBeenCalled();
      expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(0, 240);
      act(() => {
        vi.advanceTimersByTime(240);
      });
      expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(null);
      expect(translateX(track.style.transform)).toBe(-VIEWPORT_WIDTH);

      // 拖动中途弹出 dialog：取消本次返回
      fireTouch(root, "touchstart", 40, 300);
      fireTouch(root, "touchmove", 140, 300, 100);
      expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(100, 0);
      const dialog = document.createElement("div");
      dialog.setAttribute("role", "dialog");
      document.body.appendChild(dialog);
      try {
        fireTouch(root, "touchmove", 160, 300, 100);
        expect(mocks.onBack).not.toHaveBeenCalled();
        expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(0, 240);
        act(() => {
          vi.advanceTimersByTime(240);
        });
        expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(null);
      } finally {
        dialog.remove();
      }
    } finally {
      vi.clearAllTimers();
      vi.useRealTimers();
    }
  });

  it("reduceMotion 降级：左区过阈值立即清理视觉并调用 onBack（无 220ms 收尾）", () => {
    mocks.noMotion = true;
    const { container } = renderPager(["a", "b", "c"], "b");
    const root = getRoot(container);
    const track = getTrack(container);

    fireTouch(root, "touchstart", 40, 300);
    fireTouch(root, "touchmove", 200, 300, 100);
    expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(160, 0);
    fireTouch(root, "touchend", 200, 300, 20);
    expect(mocks.onBack).toHaveBeenCalledTimes(1);
    expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(null);
    expect(mocks.selectEntry).not.toHaveBeenCalled();
    expect(translateX(track.style.transform)).toBe(-VIEWPORT_WIDTH);
  });

  it("左区松手后抑制补发 click（350ms 后恢复）", () => {
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout"] });
    try {
      const onClick = vi.fn();
      const { container } = renderPager(["a", "b", "c"], "b", (id) =>
        id === "b" ? (
          <button type="button" data-testid="left-back-btn" onClick={onClick}>
            tap
          </button>
        ) : null,
      );
      const root = getRoot(container);
      const btn = screen.getByTestId("left-back-btn");

      fireTouch(root, "touchstart", 40, 300);
      // dx=40 / 200ms = 0.2px/ms，慢速不提交轻扫，走回弹
      fireTouch(root, "touchmove", 80, 300, 200);
      fireTouch(root, "touchend", 80, 300, 20);
      act(() => {
        btn.click();
      });
      expect(onClick).not.toHaveBeenCalled();
      expect(mocks.onBack).not.toHaveBeenCalled();

      act(() => {
        vi.advanceTimersByTime(350);
      });
      act(() => {
        btn.click();
      });
      expect(onClick).toHaveBeenCalledTimes(1);
    } finally {
      vi.clearAllTimers();
      vi.useRealTimers();
    }
  });

  it("左区跟手拖动中卸载：effect cleanup 清理详情内联视觉", () => {
    const utils = renderPager(["a", "b", "c"], "b");
    const root = getRoot(utils.container);
    fireTouch(root, "touchstart", 40, 300);
    fireTouch(root, "touchmove", 140, 300, 100);
    expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(100, 0);
    utils.unmount();
    expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(null);
    expect(mocks.onBack).not.toHaveBeenCalled();
  });

  it("左区竖向滚动、轻点、长按、文字选区不触发返回", () => {
    const { container } = renderPager(["a", "b", "c"], "b");
    const root = getRoot(container);
    const track = getTrack(container);
    const base = -VIEWPORT_WIDTH;

    // 竖向滚动：不 preventDefault、不返回、轨道不动
    fireTouch(root, "touchstart", 40, 300);
    const verticalMove = fireTouch(root, "touchmove", 46, 380, 100);
    expect(verticalMove.defaultPrevented).toBe(false);
    expect(mocks.onBack).not.toHaveBeenCalled();
    expect(mocks.onBackDragOffset).not.toHaveBeenCalled();
    expect(translateX(track.style.transform)).toBe(base);
    fireTouch(root, "touchend", 46, 380, 20);

    // 轻点：不触发返回、不改轨道，且不拦截 click
    const clickListener = vi.fn();
    root.addEventListener("click", clickListener);
    fireTouch(root, "touchstart", 40, 300);
    fireTouch(root, "touchend", 40, 300, 10);
    const click = new MouseEvent("click", { bubbles: true, cancelable: true });
    act(() => {
      root.dispatchEvent(click);
    });
    expect(clickListener).toHaveBeenCalledTimes(1);
    expect(click.defaultPrevented).toBe(false);
    expect(mocks.onBackDragOffset).not.toHaveBeenCalled();
    root.removeEventListener("click", clickListener);

    // 长按 > 450ms 后才移动：忽略、不返回
    fireTouch(root, "touchstart", 40, 300);
    const longMove = fireTouch(root, "touchmove", 100, 300, 500);
    expect(longMove.defaultPrevented).toBe(false);
    expect(mocks.onBack).not.toHaveBeenCalled();
    expect(mocks.onBackDragOffset).not.toHaveBeenCalled();
    expect(translateX(track.style.transform)).toBe(base);
    fireTouch(root, "touchend", 100, 300, 20);

    // 已有文字选区：忽略、不返回
    const selectionSpy = vi.spyOn(window, "getSelection").mockReturnValue({
      toString: () => "selected text",
    } as Selection);
    fireTouch(root, "touchstart", 40, 300);
    const selectedMove = fireTouch(root, "touchmove", 100, 300, 100);
    expect(selectedMove.defaultPrevented).toBe(false);
    expect(mocks.onBack).not.toHaveBeenCalled();
    expect(mocks.onBackDragOffset).not.toHaveBeenCalled();
    expect(mocks.selectEntry).not.toHaveBeenCalled();
    expect(translateX(track.style.transform)).toBe(base);
    fireTouch(root, "touchend", 100, 300, 20);
    selectionSpy.mockRestore();
    expect(root.style.transform).toBe("");
  });

  it("左区横向可滚动容器优先：有余量时交还原生横滚、不触发返回", () => {
    const { container } = renderPager(["a", "b", "c"], "b", (id) =>
      id === "b" ? (
        <div data-testid="hscroll-left" style={{ overflowX: "auto" }}>
          long code line
        </div>
      ) : null,
    );
    const root = getRoot(container);
    const track = getTrack(container);
    const base = -VIEWPORT_WIDTH;
    const scroller = screen.getByTestId("hscroll-left");
    let scrollLeft = 100;
    Object.defineProperty(scroller, "scrollWidth", { value: 900, configurable: true });
    Object.defineProperty(scroller, "clientWidth", { value: 300, configurable: true });
    Object.defineProperty(scroller, "scrollLeft", {
      configurable: true,
      get: () => scrollLeft,
      set: (value: number) => {
        scrollLeft = value;
      },
    });

    fireTouch(scroller, "touchstart", 40, 300);
    const move = fireTouch(scroller, "touchmove", 100, 300, 100);
    expect(move.defaultPrevented).toBe(false);
    expect(mocks.onBack).not.toHaveBeenCalled();
    expect(mocks.onBackDragOffset).not.toHaveBeenCalled();
    expect(mocks.selectEntry).not.toHaveBeenCalled();
    expect(translateX(track.style.transform)).toBe(base);
    expect(root.style.transform).toBe("");
    fireTouch(scroller, "touchend", 100, 300, 20);
  });

  it("列表重排（layout effect）与卸载清理都会复位 root 内联位移/过渡", () => {
    const client = makeClient(["b", "c"]);
    const utils = render(<PagerHarness client={client} initialId="b" />);
    const root = getRoot(utils.container);

    root.style.transition = "none";
    root.style.transform = "translate3d(30px, 0, 0)";
    // 邻篇列表变化触发 layout effect：root 内联样式被复位
    act(() => {
      client.setQueryData(LIST_KEY, {
        pages: [{ entries: ["a", "b", "c"].map(makeEntry) }],
      });
    });
    expect(root.style.transform).toBe("");
    expect(root.style.transition).toBe("");

    root.style.transition = "none";
    root.style.transform = "translate3d(30px, 0, 0)";
    utils.unmount();
    expect(root.style.transform).toBe("");
    expect(root.style.transition).toBe("");
    // 卸载 cleanup 同时清掉 App 详情 section 的跟手视觉
    expect(mocks.onBackDragOffset).toHaveBeenLastCalledWith(null);
  });
});

describe("MobileEntryPager · 手势仲裁", () => {
  it("竖向拖动不改变轨道 transform，也不 preventDefault", () => {
    const { container } = renderPager(["a", "b", "c"], "b");
    const root = getRoot(container);
    const track = getTrack(container);

    fireTouch(root, "touchstart", 200, 300);
    const event = fireTouch(root, "touchmove", 210, 360, 100);
    expect(event.defaultPrevented).toBe(false);
    expect(translateX(track.style.transform)).toBe(-VIEWPORT_WIDTH);

    // 横向确认后才 preventDefault
    fireTouch(root, "touchstart", 200, 300);
    const horizontal = fireTouch(root, "touchmove", 170, 305, 100);
    expect(horizontal.defaultPrevented).toBe(true);
  });

  it("起始在横向可滚动元素内且该方向还有余量时不接管；到头后接管", () => {
    const { container } = renderPager(["a", "b", "c"], "b", (id) =>
      id === "b" ? (
        <div data-testid="hscroll" style={{ overflowX: "auto" }}>
          long code line
        </div>
      ) : null,
    );
    const track = getTrack(container);
    const scroller = screen.getByTestId("hscroll");
    let scrollLeft = 0;
    Object.defineProperty(scroller, "scrollWidth", { value: 900, configurable: true });
    Object.defineProperty(scroller, "clientWidth", { value: 300, configurable: true });
    Object.defineProperty(scroller, "scrollLeft", {
      configurable: true,
      get: () => scrollLeft,
      set: (value: number) => {
        scrollLeft = value;
      },
    });

    // 还能往右滚（手指向左）：让原生横滚
    fireTouch(scroller, "touchstart", 300, 300);
    const ignored = fireTouch(scroller, "touchmove", 200, 300, 100);
    expect(ignored.defaultPrevented).toBe(false);
    expect(translateX(track.style.transform)).toBe(-VIEWPORT_WIDTH);
    fireTouch(scroller, "touchend", 200, 300, 20);

    // 已经滚到最右：同方向继续滑 → pager 接管
    scrollLeft = 600;
    fireTouch(scroller, "touchstart", 300, 300);
    const taken = fireTouch(scroller, "touchmove", 200, 300, 100);
    expect(taken.defaultPrevented).toBe(true);
    expect(translateX(track.style.transform)).toBe(-VIEWPORT_WIDTH - 100);
  });

  it("输入控件、多指、长按、已有选区时不接管", () => {
    const { container } = renderPager(["a", "b", "c"], "b", (id) =>
      id === "b" ? <input data-testid="text-input" /> : null,
    );
    const root = getRoot(container);
    const track = getTrack(container);

    // 输入控件内
    const input = screen.getByTestId("text-input");
    fireTouch(input, "touchstart", 300, 300);
    fireTouch(input, "touchmove", 200, 300, 100);
    expect(translateX(track.style.transform)).toBe(-VIEWPORT_WIDTH);
    fireTouch(input, "touchend", 200, 300, 20);

    // 多指
    const multiStart = touchEvent("touchstart", 300, 300, 2);
    act(() => root.dispatchEvent(multiStart));
    const multiMove = touchEvent("touchmove", 200, 300, 1);
    act(() => root.dispatchEvent(multiMove));
    expect(translateX(track.style.transform)).toBe(-VIEWPORT_WIDTH);

    // 长按 > 450ms 后才移动
    fireTouch(root, "touchstart", 300, 300);
    fireTouch(root, "touchmove", 200, 300, 500);
    expect(translateX(track.style.transform)).toBe(-VIEWPORT_WIDTH);
    fireTouch(root, "touchend", 200, 300, 20);

    // 已有文字选区
    const selectionSpy = vi.spyOn(window, "getSelection").mockReturnValue({
      toString: () => "selected text",
    } as Selection);
    fireTouch(root, "touchstart", 300, 300);
    fireTouch(root, "touchmove", 200, 300, 100);
    expect(translateX(track.style.transform)).toBe(-VIEWPORT_WIDTH);
    fireTouch(root, "touchend", 200, 300, 20);
    selectionSpy.mockRestore();
  });

  it("拖动松手后吞掉补发的 click，350ms 后恢复", () => {
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout"] });
    const onClick = vi.fn();
    const { container } = renderPager(["a", "b", "c"], "b", (id) =>
      id === "b" ? (
        <button type="button" data-testid="link-btn" onClick={onClick}>
          link
        </button>
      ) : null,
    );
    const root = getRoot(container);
    const btn = screen.getByTestId("link-btn");

    fireTouch(root, "touchstart", 300, 300);
    fireTouch(root, "touchmove", 200, 300, 100);
    fireTouch(root, "touchend", 200, 300, 20);

    act(() => {
      btn.click();
    });
    expect(onClick).not.toHaveBeenCalled();

    act(() => {
      vi.advanceTimersByTime(400);
    });
    act(() => {
      btn.click();
    });
    expect(onClick).toHaveBeenCalledTimes(1);
    vi.useRealTimers();
  });
});

describe("MobileEntryPager · 动效降级与页边预览接入", () => {
  it("reduceMotion / articlePushDirection=none 时松手提交不过渡，直接 selectEntry", () => {
    mocks.noMotion = true;
    const { container } = renderPager(["a", "b", "c"], "b");
    const root = getRoot(container);
    const track = getTrack(container);

    // 向左滑 → next c
    fireTouch(root, "touchstart", 300, 300);
    fireTouch(root, "touchmove", 150, 300, 100);
    expect(track.style.transition).toBe("none");
    fireTouch(root, "touchend", 150, 300, 20);
    expect(mocks.selectEntry).toHaveBeenCalledTimes(1);
    expect(mocks.selectEntry).toHaveBeenCalledWith("c");
    expect(track.style.transition).toBe("none");
    expect(screen.getByTestId("page-c").dataset.arrived).toBe("true");
  });

  it("requestSiblingSwitch：下一篇从底升起 / 当前篇向上退出，过渡前后几何正确，结束后 selectEntry 并标 arrival", () => {
    const { container } = renderPager(["a", "b", "c"], "b");
    const track = getTrack(container);
    const current = pageEl(container, "b");
    const target = pageEl(container, "c");
    expect(mocks.controller).not.toBeNull();
    const currentTransforms = captureTransforms(current);
    const targetTransforms = captureTransforms(target);

    let handled = false;
    act(() => {
      handled = mocks.controller!.requestSiblingSwitch("next");
    });
    expect(handled).toBe(true);
    const targetStyles = targetTransforms();
    const currentStyles = currentTransforms();
    // 页序 [prev=a, current=b, next=c]：target 在右侧 index 2，centerDelta = -width
    expect(targetStyles).toContain(
      `translate3d(${-VIEWPORT_WIDTH}px, 100%, 0)`,
    );
    // 终点：目标页保持横向居中，只沿 Y 推入到 0（不能横移到邻位斜着滑出屏幕）
    expect(targetStyles).toContain(
      `translate3d(${-VIEWPORT_WIDTH}px, 0, 0)`,
    );
    expect(currentStyles).toContain("translate3d(0, 0, 0)");
    expect(currentStyles).toContain("translate3d(0, -100%, 0)");
    expect(target.style.transition).toContain("280ms");
    expect(target.style.transform).toBe(
      `translate3d(${-VIEWPORT_WIDTH}px, 0, 0)`,
    );
    expect(current.style.transition).toContain("280ms");
    expect(current.style.transform).toBe("translate3d(0, -100%, 0)");
    expect(mocks.selectEntry).not.toHaveBeenCalled();

    fireTransitionEnd(target);
    expect(mocks.selectEntry).toHaveBeenCalledTimes(1);
    expect(mocks.selectEntry).toHaveBeenCalledWith("c");
    expect(screen.getByTestId("page-c").dataset.pageActive).toBe("true");
    expect(screen.getByTestId("page-c").dataset.arrived).toBe("true");
    // 布局 effect 清掉页级内联转场样式；新页序 [prev=b, current=c]，c 在第二格
    expect(current.style.transform).toBe("");
    expect(target.style.transform).toBe("");
    expect(current.style.transition).toBe("");
    expect(target.style.transition).toBe("");
    expect(pageIds(container)).toEqual(["b", "c"]);
    expect(translateX(track.style.transform)).toBe(-VIEWPORT_WIDTH);
  });

  it("requestSiblingSwitch：上一篇从顶落下 / 当前篇向下退出（起点终点 transform 对称）", () => {
    const { container } = renderPager(["a", "b", "c"], "b");
    const current = pageEl(container, "b");
    const target = pageEl(container, "a");
    const currentTransforms = captureTransforms(current);
    const targetTransforms = captureTransforms(target);
    act(() => {
      expect(mocks.controller!.requestSiblingSwitch("previous")).toBe(true);
    });
    // 页序 [prev=a, current=b, next=c]：target 在左侧 index 0，centerDelta = +width
    const targetStyles = targetTransforms();
    const currentStyles = currentTransforms();
    expect(targetStyles).toContain(
      `translate3d(${VIEWPORT_WIDTH}px, -100%, 0)`,
    );
    expect(targetStyles).toContain(
      `translate3d(${VIEWPORT_WIDTH}px, 0, 0)`,
    );
    expect(currentStyles).toContain("translate3d(0, 0, 0)");
    expect(currentStyles).toContain("translate3d(0, 100%, 0)");
    expect(current.style.transform).toBe("translate3d(0, 100%, 0)");
    expect(target.style.transform).toBe(
      `translate3d(${VIEWPORT_WIDTH}px, 0, 0)`,
    );
    fireTransitionEnd(target);
    expect(mocks.selectEntry).toHaveBeenCalledWith("a");
    expect(screen.getByTestId("page-a").dataset.arrived).toBe("true");
    expect(current.style.transform).toBe("");
    expect(target.style.transform).toBe("");
  });

  it("requestSiblingSwitch：无邻篇返回 false；无动效时直接切", () => {
    renderPager(["a", "b"], "a");
    act(() => {
      expect(mocks.controller!.requestSiblingSwitch("previous")).toBe(false);
    });
    expect(mocks.selectEntry).not.toHaveBeenCalled();
    cleanup();

    mocks.noMotion = true;
    mocks.selectEntry.mockClear();
    const { container } = renderPager(["a", "b"], "a");
    const current = pageEl(container, "a");
    const target = pageEl(container, "b");
    act(() => {
      expect(mocks.controller!.requestSiblingSwitch("next")).toBe(true);
    });
    expect(mocks.selectEntry).toHaveBeenCalledWith("b");
    expect(target.style.transition).toBe("");
    expect(current.style.transition).toBe("");
  });

  it("提交切换时外部 entryId 尚未跟上：旧激活页仍保持 arrival，新页更新后标记 arrival", () => {
    const { container } = renderPager(["a", "b", "c", "d"], "b");
    const root = getRoot(container);
    const track = getTrack(container);

    // b → c（左滑 next）：正常切换，c 标记 arrival
    fireTouch(root, "touchstart", 300, 300);
    fireTouch(root, "touchmove", 150, 300, 100);
    fireTouch(root, "touchend", 150, 300, 20);
    fireTransitionEnd(track);
    expect(screen.getByTestId("page-c").dataset.pageActive).toBe("true");
    expect(screen.getByTestId("page-c").dataset.arrived).toBe("true");

    // 模拟实时环境 URL 更新滞后：selectEntry 不立刻改 entryId
    mocks.selectEntry.mockImplementation(() => {});
    fireTouch(root, "touchstart", 300, 300);
    fireTouch(root, "touchmove", 150, 300, 100);
    fireTouch(root, "touchend", 150, 300, 20);
    fireTransitionEnd(track);
    expect(mocks.selectEntry).toHaveBeenLastCalledWith("d");
    // entryId 仍是 c：不能因为 arrivedId 已指向 d 就把 c 降成 false（否则自动已读 effect 会误标）
    expect(screen.getByTestId("page-c").dataset.pageActive).toBe("true");
    expect(screen.getByTestId("page-c").dataset.arrived).toBe("true");
    expect(screen.getByTestId("page-d").dataset.arrived).toBe("false");

    // 外部 entryId 跟上后，d 才成为激活页并标记 arrival
    act(() => {
      setHarnessEntryId?.("d");
    });
    expect(screen.getByTestId("page-d").dataset.pageActive).toBe("true");
    expect(screen.getByTestId("page-d").dataset.arrived).toBe("true");
    expect(screen.getByTestId("page-c").dataset.arrived).toBe("false");
  });

  it("外部 entryId 变化不崩溃且不误标 arrival", () => {
    const { container } = renderPager(["a", "b", "c"], "b");
    act(() => {
      setHarnessEntryId?.("c");
    });
    // 末篇 c 的页序为 [prev=b, current=c]，c 在第二格
    expect(pageIds(container)).toEqual(["b", "c"]);
    expect(screen.getByTestId("page-c").dataset.pageActive).toBe("true");
    expect(screen.getByTestId("page-c").dataset.arrived).toBe("false");
    expect(translateX(getTrack(container).style.transform)).toBe(-VIEWPORT_WIDTH);
  });
});

describe("MobileEntryPager · 审查返修回归", () => {
  it("B1：active=false（详情关闭离场）不清空 arrival，detailActive 同步为 false", () => {
    const { container, client, rerender } = renderPager(["a", "b", "c"], "b");
    const root = getRoot(container);
    const track = getTrack(container);
    // 左滑 → next c
    fireTouch(root, "touchstart", 300, 300);
    fireTouch(root, "touchmove", 150, 300, 100);
    fireTouch(root, "touchend", 150, 300, 20);
    fireTransitionEnd(track);
    expect(screen.getByTestId("page-c").dataset.pageActive).toBe("true");
    expect(screen.getByTestId("page-c").dataset.arrived).toBe("true");
    expect(mocks.controller!.detailActive).toBe(true);

    rerender(<PagerHarness client={client} initialId="b" active={false} />);
    expect(mocks.controller!.detailActive).toBe(false);
    // 离场动画期间旧页仍激活且保持滑入标记，不能退化成初始打开触发自动已读
    expect(screen.getByTestId("page-c").dataset.pageActive).toBe("true");
    expect(screen.getByTestId("page-c").dataset.arrived).toBe("true");

    rerender(<PagerHarness client={client} initialId="b" active />);
    expect(mocks.controller!.detailActive).toBe(true);
    expect(screen.getByTestId("page-c").dataset.arrived).toBe("true");
  });

  it("N1：提交后邻篇列表先重排、entryId 后到，目标页仍保留 arrival", () => {
    const { container, client } = renderPager(["a", "b", "c", "d"], "b");
    const root = getRoot(container);
    const track = getTrack(container);

    // b → c（左滑 next）正常切换
    fireTouch(root, "touchstart", 300, 300);
    fireTouch(root, "touchmove", 150, 300, 100);
    fireTouch(root, "touchend", 150, 300, 20);
    fireTransitionEnd(track);
    expect(screen.getByTestId("page-c").dataset.pageActive).toBe("true");
    expect(screen.getByTestId("page-c").dataset.arrived).toBe("true");

    // c → d（左滑 next）：模拟 URL / entryId 更新滞后
    mocks.selectEntry.mockImplementation(() => {});
    fireTouch(root, "touchstart", 300, 300);
    fireTouch(root, "touchmove", 150, 300, 100);
    fireTouch(root, "touchend", 150, 300, 20);
    fireTransitionEnd(track);
    expect(mocks.selectEntry).toHaveBeenLastCalledWith("d");
    expect(screen.getByTestId("page-c").dataset.pageActive).toBe("true");
    expect(screen.getByTestId("page-c").dataset.arrived).toBe("true");

    // 提交后、entryId 跟上之前，邻篇列表重排（pageSignature 变化）：不得裁掉已提交目标 d
    act(() => {
      client.setQueryData(LIST_KEY, {
        pages: [{ entries: ["b", "c", "d", "e"].map(makeEntry) }],
      });
    });
    expect(screen.getByTestId("page-c").dataset.arrived).toBe("true");

    act(() => {
      setHarnessEntryId?.("d");
    });
    expect(screen.getByTestId("page-d").dataset.pageActive).toBe("true");
    expect(screen.getByTestId("page-d").dataset.arrived).toBe("true");
    expect(screen.getByTestId("page-c").dataset.arrived).toBe("false");
  });

  it("N2：水平提交动画在途时邻篇列表重排不取消已提交的 selectEntry", () => {
    const { container, client } = renderPager(["a", "b", "c"], "b");
    const root = getRoot(container);
    const track = getTrack(container);

    // 左滑 → next c，提交目标偏移 = base - width = -2 * width（next 在右格）
    fireTouch(root, "touchstart", 300, 300);
    fireTouch(root, "touchmove", 150, 300, 100);
    fireTouch(root, "touchend", 150, 300, 20);
    expect(mocks.selectEntry).not.toHaveBeenCalled();
    expect(translateX(track.style.transform)).toBe(-VIEWPORT_WIDTH * 2);

    // 动画在途：列表去掉 a，b 的邻篇签名变化
    act(() => {
      client.setQueryData(LIST_KEY, {
        pages: [{ entries: ["b", "c", "d"].map(makeEntry) }],
      });
    });
    // 不归位、不取消：保留目标位与过渡
    expect(translateX(track.style.transform)).toBe(-VIEWPORT_WIDTH * 2);
    expect(track.style.transition).toContain("260ms");

    fireTransitionEnd(track);
    expect(mocks.selectEntry).toHaveBeenCalledTimes(1);
    expect(mocks.selectEntry).toHaveBeenCalledWith("c");
    expect(screen.getByTestId("page-c").dataset.pageActive).toBe("true");
    expect(screen.getByTestId("page-c").dataset.arrived).toBe("true");
    // 新页序 [prev=b, current=c, next=d]，c 在第二格
    expect(translateX(track.style.transform)).toBe(-VIEWPORT_WIDTH);
  });

  it("N2：页边预览上下转场在途时邻篇列表重排不取消已提交的 selectEntry", () => {
    const { container, client } = renderPager(["a", "b", "c"], "b");
    const target = pageEl(container, "c");

    act(() => {
      expect(mocks.controller!.requestSiblingSwitch("next")).toBe(true);
    });
    expect(target.style.transform).toBe(
      `translate3d(${-VIEWPORT_WIDTH}px, 0, 0)`,
    );

    act(() => {
      client.setQueryData(LIST_KEY, {
        pages: [{ entries: ["b", "c", "d"].map(makeEntry) }],
      });
    });
    // 动画在途不归位、不清内联样式，仍可跑到 finish
    expect(target.style.transform).toBe(
      `translate3d(${-VIEWPORT_WIDTH}px, 0, 0)`,
    );

    fireTransitionEnd(target);
    expect(mocks.selectEntry).toHaveBeenCalledTimes(1);
    expect(mocks.selectEntry).toHaveBeenCalledWith("c");
    expect(screen.getByTestId("page-c").dataset.pageActive).toBe("true");
    expect(screen.getByTestId("page-c").dataset.arrived).toBe("true");
  });

  it("N3/N8②：提交动画期间轨道禁用交互，新触摸被锁定不开启手势", () => {
    const { container } = renderPager(["a", "b", "c"], "b");
    const root = getRoot(container);
    const track = getTrack(container);

    // 左滑 → next c
    fireTouch(root, "touchstart", 300, 300);
    fireTouch(root, "touchmove", 150, 300, 100);
    fireTouch(root, "touchend", 150, 300, 20);
    expect(mocks.selectEntry).not.toHaveBeenCalled();
    expect(track.className).toContain("pointer-events-none");
    expect(track.dataset.switching).toBe("true");
    const lockedOffset = translateX(track.style.transform);

    // 转场期间再起手拖动应被忽略（左区起手也不触发返回）
    fireTouch(root, "touchstart", 30, 300, 50);
    fireTouch(root, "touchmove", 100, 300, 50);
    expect(mocks.onBack).not.toHaveBeenCalled();
    fireTouch(root, "touchstart", 300, 300, 50);
    fireTouch(root, "touchmove", 80, 300, 50);
    expect(translateX(track.style.transform)).toBe(lockedOffset);
    fireTouch(root, "touchend", 80, 300, 20);
    expect(mocks.selectEntry).not.toHaveBeenCalled();

    fireTransitionEnd(track);
    expect(mocks.selectEntry).toHaveBeenCalledTimes(1);
    expect(mocks.selectEntry).toHaveBeenCalledWith("c");
    expect(track.className).not.toContain("pointer-events-none");
    expect(track.dataset.switching).toBe("false");
  });

  it("N6：拖动中途出现弹层 / 菜单（popover / dialog）时取消本次拖动并回弹", () => {
    const { container } = renderPager(["a", "b", "c"], "b");
    const root = getRoot(container);
    const track = getTrack(container);

    fireTouch(root, "touchstart", 300, 300);
    fireTouch(root, "touchmove", 180, 300, 100);
    expect(translateX(track.style.transform)).toBe(
      -VIEWPORT_WIDTH - 120,
    );

    const overlay = document.createElement("div");
    overlay.dataset.slot = "popover";
    document.body.appendChild(overlay);
    try {
      fireTouch(root, "touchmove", 140, 300, 50);
      // 取消拖动 → 回弹到中心页基准位
      expect(track.style.transition).toContain("240ms");
      expect(translateX(track.style.transform)).toBe(-VIEWPORT_WIDTH);
      fireTouch(root, "touchend", 140, 300, 20);
      expect(mocks.selectEntry).not.toHaveBeenCalled();
    } finally {
      overlay.remove();
    }
  });

  it("N8①：水平提交 transitionend 不到达时兜底定时器仍完成 selectEntry", () => {
    const { container } = renderPager(["a", "b", "c"], "b");
    const root = getRoot(container);
    const track = getTrack(container);
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout"] });
    try {
      // 左滑 → next c
      fireTouch(root, "touchstart", 300, 300);
      fireTouch(root, "touchmove", 150, 300, 100);
      fireTouch(root, "touchend", 150, 300, 20);
      expect(mocks.selectEntry).not.toHaveBeenCalled();

      act(() => {
        vi.advanceTimersByTime(260 + 120);
      });
      expect(mocks.selectEntry).toHaveBeenCalledTimes(1);
      expect(mocks.selectEntry).toHaveBeenCalledWith("c");
      expect(screen.getByTestId("page-c").dataset.pageActive).toBe("true");
      expect(screen.getByTestId("page-c").dataset.arrived).toBe("true");
      // 新页序 [prev=b, current=c]，c 在第二格
      expect(translateX(track.style.transform)).toBe(-VIEWPORT_WIDTH);
    } finally {
      vi.useRealTimers();
    }
  });

  it("N8①：页边预览上下转场 transitionend 不到达时兜底定时器仍完成 selectEntry", () => {
    renderPager(["a", "b", "c"], "b");
    vi.useFakeTimers({ toFake: ["setTimeout", "clearTimeout"] });
    try {
      act(() => {
        expect(mocks.controller!.requestSiblingSwitch("next")).toBe(true);
      });
      expect(mocks.selectEntry).not.toHaveBeenCalled();

      act(() => {
        vi.advanceTimersByTime(280 + 120);
      });
      expect(mocks.selectEntry).toHaveBeenCalledTimes(1);
      expect(mocks.selectEntry).toHaveBeenCalledWith("c");
      expect(screen.getByTestId("page-c").dataset.pageActive).toBe("true");
      expect(screen.getByTestId("page-c").dataset.arrived).toBe("true");
    } finally {
      vi.useRealTimers();
    }
  });

  it("N8③：requestSiblingSwitch 动画在途二次调用不会重复切换", () => {
    const { container } = renderPager(["a", "b", "c"], "b");
    const target = pageEl(container, "c");
    let first = false;
    let second = false;
    act(() => {
      first = mocks.controller!.requestSiblingSwitch("next");
      second = mocks.controller!.requestSiblingSwitch("previous");
    });
    expect(first).toBe(true);
    expect(second).toBe(true);
    expect(mocks.selectEntry).not.toHaveBeenCalled();

    fireTransitionEnd(target);
    expect(mocks.selectEntry).toHaveBeenCalledTimes(1);
    expect(mocks.selectEntry).toHaveBeenCalledWith("c");
  });

  it("N8④：上下滑动模式（vertical）下竖向归页边预览、横向不切篇；邻页挂载供上下转场", () => {
    mocks.swipeMode = "vertical";
    mocks.feeds = [{ id: "feed-1", title: "Feed" }];
    const { container } = renderPager(["a", "b", "c"], "b", (id) =>
      id === "b" ? <EdgePeekHost id="b" /> : null,
    );
    const track = getTrack(container);
    const peekRoot = screen.getByTestId("peek-root-b");
    const previousPanel = peekRoot.querySelector<HTMLElement>(
      '[data-entry-peek-panel="previous"]',
    )!;

    // 顶部竖向继续下滑（右 85% 区起手）：pager 不接管（轨道不动），由 EdgePeek 露出上一篇预览
    fireTouch(peekRoot, "touchstart", 200, 300);
    fireTouch(peekRoot, "touchmove", 200, 330, 100);
    expect(previousPanel.style.getPropertyValue("--peek-offset")).toBe("30px");
    expect(translateX(track.style.transform)).toBe(-VIEWPORT_WIDTH);
    fireTouch(peekRoot, "touchend", 200, 330, 30);
    expect(previousPanel.style.getPropertyValue("--peek-offset")).toBe("0px");
    expect(mocks.selectEntry).not.toHaveBeenCalled();

    // 横向拖动：竖直模式关闭左右切篇，pager 不跟手、不提交
    fireTouch(peekRoot, "touchstart", 300, 300);
    fireTouch(peekRoot, "touchmove", 180, 300, 100);
    expect(previousPanel.style.getPropertyValue("--peek-offset")).toBe("0px");
    expect(translateX(track.style.transform)).toBe(-VIEWPORT_WIDTH);
    fireTouch(peekRoot, "touchend", 180, 300, 20);
    fireTransitionEnd(track);
    expect(mocks.selectEntry).not.toHaveBeenCalled();
    expect(pageIds(container)).toEqual(["a", "b", "c"]);
  });
});