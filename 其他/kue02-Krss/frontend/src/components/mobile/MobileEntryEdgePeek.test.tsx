import { fireEvent, render, screen } from "@testing-library/react";
import { useRef, useState, type ReactElement } from "react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { Entry } from "@/types/api";

const mocks = vi.hoisted(() => ({
  selectEntry: vi.fn(),
  pages: [] as { entries: Entry[] }[],
  feeds: [] as { id: string; title: string }[],
  swipeMode: "vertical" as "horizontal" | "vertical",
}));

vi.mock("@tanstack/react-query", () => ({
  useQueryClient: () => ({
    getQueryCache: () => ({
      findAll: () => [{ state: { data: { pages: mocks.pages } } }],
    }),
  }),
}));

vi.mock("@/hooks/useSelection", () => ({
  useSelection: () => ({ selectEntry: mocks.selectEntry }),
}));

vi.mock("@/hooks/useFeeds", () => ({
  useFeeds: () => ({ data: mocks.feeds }),
}));

vi.mock("@/hooks/useUISettings", () => ({
  useUISettingKey: (key: string) =>
    key === "mobileEntrySwipeMode" ? mocks.swipeMode : undefined,
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

import { entriesInfiniteQueryKey } from "@/lib/entries-query-key";
import { MobileEntryEdgePeek } from "./MobileEntryEdgePeek";
import {
  registerMobileEntryList,
  resetMobileEntryListRegistration,
} from "./mobile-entry-neighbors";
import { MobileEntryPagerContext } from "./mobile-entry-pager-context";
import {
  getMobileEntrySwitchDirection,
  setMobileEntrySwitchDirection,
} from "./mobile-entry-switch";

function makeEntry(id: string, title: string, feedId = "feed-1"): Entry {
  return {
    id,
    feedId,
    title,
    read: false,
    starred: false,
    muted: false,
    createdAt: "2024-01-01T00:00:00.000Z",
    updatedAt: "2024-01-01T00:00:00.000Z",
  };
}

function Harness({
  entryId = "b",
  withScrollNode = true,
}: {
  entryId?: string;
  withScrollNode?: boolean;
}) {
  const rootRef = useRef<HTMLDivElement>(null);
  const [scrollNode, setScrollNode] = useState<HTMLDivElement | null>(null);
  return (
    <div ref={rootRef} data-testid="root">
      <div
        data-testid="scroller"
        ref={withScrollNode ? setScrollNode : undefined}
      />
      {withScrollNode ? (
        <MobileEntryEdgePeek
          entryId={entryId}
          scrollNode={scrollNode}
          rootRef={rootRef}
        />
      ) : null}
    </div>
  );
}

let now = 1000;

function makeTouchEvent(type: "touchstart" | "touchmove" | "touchend" | "touchcancel", y = 0, x = 100) {
  const event = new Event(type, { bubbles: true, cancelable: true });
  const active = type === "touchstart" || type === "touchmove";
  const touch = { clientX: x, clientY: y, identifier: 1 };
  Object.defineProperty(event, "touches", { value: active ? [touch] : [] });
  Object.defineProperty(event, "changedTouches", { value: [touch] });
  return event;
}

function setScrollerMetrics(
  scroller: HTMLElement,
  metrics: { scrollTop?: number; scrollHeight?: number; clientHeight?: number } = {},
) {
  const { scrollTop = 0, scrollHeight = 1000, clientHeight = 500 } = metrics;
  for (const [key, value] of Object.entries({ scrollTop, scrollHeight, clientHeight })) {
    Object.defineProperty(scroller, key, {
      configurable: true,
      writable: true,
      value,
    });
  }
}

function setup(metrics?: Parameters<typeof setScrollerMetrics>[1]) {
  const utils = render(<Harness />);
  const scroller = screen.getByTestId("scroller");
  setScrollerMetrics(scroller, metrics);
  return {
    ...utils,
    root: screen.getByTestId("root"),
    scroller,
    previous: utils.container.querySelector<HTMLElement>(
      '[data-entry-peek-panel="previous"]',
    )!,
    next: utils.container.querySelector<HTMLElement>(
      '[data-entry-peek-panel="next"]',
    )!,
  };
}

function touch(
  target: HTMLElement,
  type: "touchstart" | "touchmove" | "touchend" | "touchcancel",
  y: number,
  x = 200,
  advanceMs = 0,
) {
  now += advanceMs;
  fireEvent(target, makeTouchEvent(type, y, x));
}

function renderWithPager(element: ReactElement) {
  const utils = render(element);
  const scroller = screen.getByTestId("scroller");
  setScrollerMetrics(scroller);
  return {
    ...utils,
    root: screen.getByTestId("root"),
    previous: utils.container.querySelector<HTMLElement>(
      '[data-entry-peek-panel="previous"]',
    )!,
  };
}

beforeEach(() => {
  now = 1000;
  Object.defineProperty(window, "innerWidth", {
    configurable: true,
    writable: true,
    value: 390,
  });
  setMobileEntrySwitchDirection("next");
  mocks.swipeMode = "vertical";
  mocks.selectEntry.mockReset();
  mocks.pages = [
    {
      entries: [
        makeEntry("a", "Title A"),
        makeEntry("b", "Title B"),
        makeEntry("c", "Title C", "feed-2"),
      ],
    },
  ];
  mocks.feeds = [
    { id: "feed-1", title: "少数派" },
    { id: "feed-2", title: "阮一峰" },
  ];
  registerMobileEntryList(
    entriesInfiniteQueryKey({ contentType: "article", unreadOnly: false }),
  );
  vi.spyOn(performance, "now").mockImplementation(() => now);
});

afterEach(() => {
  resetMobileEntryListRegistration();
  vi.useRealTimers();
  vi.restoreAllMocks();
});

describe("MobileEntryEdgePeek", () => {
  it("不再渲染底部胶囊，并把上一篇 / 下一篇的克制预览挂在页边", () => {
    const { previous, next } = setup();
    expect(screen.queryByRole("button")).toBeNull();

    expect(previous.textContent).toContain("entry.peek_previous");
    expect(previous.textContent).toContain("少数派");
    expect(previous.textContent).toContain("1 / 3");
    expect(previous.textContent).toContain("Title A");

    expect(next.textContent).toContain("entry.peek_next");
    expect(next.textContent).toContain("阮一峰");
    expect(next.textContent).toContain("3 / 3");
    expect(next.textContent).toContain("Title C");
  });

  it("顶部继续下滑：跟手露出上一篇，未过阈值松手回弹且不切换", () => {
    const { root, previous } = setup();
    touch(root, "touchstart", 100);
    touch(root, "touchmove", 130, 200, 100);
    expect(previous.style.getPropertyValue("--peek-offset")).toBe("30px");
    expect(previous.textContent).not.toContain("entry.peek_release");

    touch(root, "touchend", 130, 200, 30);
    expect(previous.style.getPropertyValue("--peek-offset")).toBe("0px");
    expect(mocks.selectEntry).not.toHaveBeenCalled();
  });

  it("顶部滑过阈值显示松手切换，松手切到上一篇", () => {
    const { root, previous } = setup();
    touch(root, "touchstart", 100);
    touch(root, "touchmove", 160, 200, 100);
    expect(previous.style.getPropertyValue("--peek-offset")).toBe("60px");
    expect(previous.textContent).toContain("entry.peek_release");

    touch(root, "touchend", 160, 200, 30);
    expect(mocks.selectEntry).toHaveBeenCalledTimes(1);
    expect(mocks.selectEntry).toHaveBeenCalledWith("a");
    expect(getMobileEntrySwitchDirection()).toBe("previous");
    // 预览条瞬时收起，不再跟着旧文章被推走
    expect(previous.style.getPropertyValue("--peek-offset")).toBe("0px");
    expect(previous.dataset.dragging).toBe("true");
  });

  it("底部继续上滑：过阈值松手切到下一篇", () => {
    const { root, next } = setup({
      scrollTop: 500,
      scrollHeight: 1000,
      clientHeight: 500,
    });
    touch(root, "touchstart", 500);
    touch(root, "touchmove", 440, 200, 100);
    expect(next.style.getPropertyValue("--peek-offset")).toBe("60px");
    expect(next.textContent).toContain("entry.peek_release");

    touch(root, "touchend", 440, 200, 30);
    expect(mocks.selectEntry).toHaveBeenCalledWith("c");
    expect(getMobileEntrySwitchDirection()).toBe("next");
  });

  it("快速轻扫：位移未满阈值但速度够快也能切换", () => {
    const { root, previous } = setup();
    touch(root, "touchstart", 100);
    touch(root, "touchmove", 128, 200, 20);
    expect(previous.textContent).toContain("entry.peek_release");
    touch(root, "touchend", 128, 200, 10);
    expect(mocks.selectEntry).toHaveBeenCalledWith("a");
  });

  it("不在顶部时下滑只是列表滚动，不触发上一篇预览", () => {
    const { root, previous } = setup({ scrollTop: 120 });
    touch(root, "touchstart", 100);
    touch(root, "touchmove", 180, 200, 100);
    expect(previous.textContent).not.toContain("entry.peek_release");
    expect(previous.style.getPropertyValue("--peek-offset")).toBe("");
    touch(root, "touchend", 180, 200, 30);
    expect(mocks.selectEntry).not.toHaveBeenCalled();
  });

  it("滑到顶部后继续下滑，从到达边界那一刻起算继续滑动量", () => {
    const { root, scroller, previous } = setup({ scrollTop: 120 });
    touch(root, "touchstart", 100);
    // 还在往下滚：不接管
    touch(root, "touchmove", 200, 200, 100);
    expect(previous.style.getPropertyValue("--peek-offset")).toBe("");

    // 模拟到达顶部后再继续往下拖 20px（先补 8px 接管余量）
    setScrollerMetrics(scroller, { scrollTop: 0, scrollHeight: 1000, clientHeight: 500 });
    touch(root, "touchmove", 200, 200, 50); // 首次到达边缘：锚点定在 200
    touch(root, "touchmove", 220, 200, 50);
    expect(previous.style.getPropertyValue("--peek-offset")).toBe("20px");
    touch(root, "touchend", 220, 200, 30);
    expect(mocks.selectEntry).not.toHaveBeenCalled();
  });

  it("手势被取消或中途离开边界时回弹且不切换", () => {
    const { root, scroller, previous } = setup();
    touch(root, "touchstart", 100);
    touch(root, "touchmove", 160, 200, 100);
    expect(previous.textContent).toContain("entry.peek_release");
    touch(root, "touchcancel", 160, 200, 10);
    expect(previous.style.getPropertyValue("--peek-offset")).toBe("0px");
    expect(mocks.selectEntry).not.toHaveBeenCalled();

    touch(root, "touchstart", 100);
    touch(root, "touchmove", 160, 200, 100);
    setScrollerMetrics(scroller, { scrollTop: 50, scrollHeight: 1000, clientHeight: 500 });
    fireEvent.scroll(scroller);
    expect(previous.style.getPropertyValue("--peek-offset")).toBe("0px");
    touch(root, "touchend", 160, 200, 30);
    expect(mocks.selectEntry).not.toHaveBeenCalled();
  });

  it("长按选字与横向手势不抢正文交互", () => {
    const { root, previous } = setup();
    touch(root, "touchstart", 100);
    touch(root, "touchmove", 140, 200, 500);
    expect(previous.style.getPropertyValue("--peek-offset")).toBe("");
    touch(root, "touchend", 140, 200, 20);

    touch(root, "touchstart", 100);
    touch(root, "touchmove", 110, 150, 100);
    expect(previous.style.getPropertyValue("--peek-offset")).toBe("");
    touch(root, "touchend", 110, 150, 20);
    expect(mocks.selectEntry).not.toHaveBeenCalled();
  });

  it("从浮层或输入控件上开始的拖动不抢手势", () => {
    const { root, previous } = setup();
    const overlay = document.createElement("div");
    overlay.setAttribute("data-overlay", "");
    root.appendChild(overlay);
    touch(overlay, "touchstart", 100);
    touch(overlay, "touchmove", 170, 200, 100);
    expect(previous.style.getPropertyValue("--peek-offset")).toBe("");
    touch(overlay, "touchend", 170, 200, 20);

    const input = document.createElement("input");
    root.appendChild(input);
    touch(input, "touchstart", 100);
    touch(input, "touchmove", 170, 200, 100);
    expect(previous.style.getPropertyValue("--peek-offset")).toBe("");
    touch(input, "touchend", 170, 200, 20);
    expect(mocks.selectEntry).not.toHaveBeenCalled();
  });

  it("只有一条文章时不渲染预览，也不挂手势", () => {
    mocks.pages = [{ entries: [makeEntry("only", "Only")] }];
    const { container } = render(<Harness entryId="only" />);
    expect(container.querySelector("[data-entry-peek-panel]")).toBeNull();
  });

  it("首尾文章只渲染存在的那一侧", () => {
    const { container } = render(<Harness entryId="a" />);
    expect(container.querySelector('[data-entry-peek-panel="previous"]')).toBeNull();
    expect(container.querySelector('[data-entry-peek-panel="next"]')).not.toBeNull();
  });

  it("外层有滑动 pager 时松手切换交给 requestSiblingSwitch，不直接 selectEntry", () => {
    const requestSiblingSwitch = vi.fn(() => true);
    const { container } = render(
      <MobileEntryPagerContext.Provider value={{ requestSiblingSwitch }}>
        <Harness />
      </MobileEntryPagerContext.Provider>,
    );
    const root = screen.getByTestId("root");
    const peek = container.querySelector<HTMLElement>(
      '[data-entry-peek-panel="previous"]',
    )!;
    touch(root, "touchstart", 100);
    touch(root, "touchmove", 160, 200, 100);
    expect(peek.textContent).toContain("entry.peek_release");

    touch(root, "touchend", 160, 200, 30);
    expect(requestSiblingSwitch).toHaveBeenCalledTimes(1);
    expect(requestSiblingSwitch).toHaveBeenCalledWith("previous");
    expect(mocks.selectEntry).not.toHaveBeenCalled();
    expect(getMobileEntrySwitchDirection()).toBe("next");
    expect(peek.style.getPropertyValue("--peek-offset")).toBe("0px");
  });

  it("pager 未接管（返回 false）时回退旧的切换路径", () => {
    const requestSiblingSwitch = vi.fn(() => false);
    const { container } = render(
      <MobileEntryPagerContext.Provider value={{ requestSiblingSwitch }}>
        <Harness />
      </MobileEntryPagerContext.Provider>,
    );
    const root = screen.getByTestId("root");
    const peek = container.querySelector<HTMLElement>(
      '[data-entry-peek-panel="previous"]',
    )!;
    touch(root, "touchstart", 100);
    touch(root, "touchmove", 160, 200, 100);
    expect(peek.textContent).toContain("entry.peek_release");
    touch(root, "touchend", 160, 200, 30);
    expect(requestSiblingSwitch).toHaveBeenCalledWith("previous");
    expect(mocks.selectEntry).toHaveBeenCalledWith("a");
    expect(getMobileEntrySwitchDirection()).toBe("previous");
  });

  it("只有右 85% 区起手才触发页边预览；左 15% 区起手不接管、不切换", () => {
    const { root, previous } = setup();

    // 左区 x=58（< 390*0.15=58.5）：下滑不露出预览、松手不切换
    touch(root, "touchstart", 100, 58);
    touch(root, "touchmove", 160, 58, 100);
    expect(previous.style.getPropertyValue("--peek-offset")).toBe("");
    touch(root, "touchend", 160, 58, 30);
    expect(mocks.selectEntry).not.toHaveBeenCalled();

    // 右区边界 x=58.5（>= 58.5）：正常跟手并松手切换（方向语义不变：顶部下拉=上一篇）
    touch(root, "touchstart", 100, 58.5);
    touch(root, "touchmove", 160, 58.5, 100);
    expect(previous.style.getPropertyValue("--peek-offset")).not.toBe("");
    expect(previous.textContent).toContain("entry.peek_release");
    touch(root, "touchend", 160, 58.5, 30);
    expect(mocks.selectEntry).toHaveBeenCalledWith("a");
  });

  it("外层 pager 处于非文章视图（backZoneActive=false）时：左 15% 区也能触发页边预览并交给 pager 切篇", () => {
    const requestSiblingSwitch = vi.fn(() => true);
    const { root, previous } = renderWithPager(
      <MobileEntryPagerContext.Provider
        value={{ requestSiblingSwitch, backZoneActive: false }}
      >
        <Harness />
      </MobileEntryPagerContext.Provider>,
    );
    touch(root, "touchstart", 100, 40);
    touch(root, "touchmove", 160, 40, 100);
    expect(previous.style.getPropertyValue("--peek-offset")).not.toBe("");
    touch(root, "touchend", 160, 40, 30);
    expect(requestSiblingSwitch).toHaveBeenCalledWith("previous");
  });

  it("默认左右滑动模式（horizontal）下：不渲染页边预览、不挂手势", () => {
    mocks.swipeMode = "horizontal";
    const { container } = render(<Harness />);
    expect(container.querySelector("[data-entry-peek-panel]")).toBeNull();
    const root = screen.getByTestId("root");
    const scroller = screen.getByTestId("scroller");
    setScrollerMetrics(scroller);
    touch(root, "touchstart", 100);
    touch(root, "touchmove", 160, 200, 100);
    touch(root, "touchend", 160, 200, 30);
    expect(mocks.selectEntry).not.toHaveBeenCalled();
  });
});