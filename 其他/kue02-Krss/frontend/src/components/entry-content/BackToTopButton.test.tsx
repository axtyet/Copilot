import { act, render, screen } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import { BackToTopButton } from "./BackToTopButton";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

let rafQueue: FrameRequestCallback[] = [];

beforeEach(() => {
  rafQueue = [];
  vi.stubGlobal("IntersectionObserver", class {
    observe(): void {}
    unobserve(): void {}
    disconnect(): void {}
  });
  vi.stubGlobal("requestAnimationFrame", (cb: FrameRequestCallback) => {
    rafQueue.push(cb);
    return rafQueue.length;
  });
  vi.stubGlobal("cancelAnimationFrame", () => {});
});

function flushRaf() {
  const queue = rafQueue;
  rafQueue = [];
  act(() => queue.forEach((cb) => cb(0)));
}

const COMMENT_TOP = 600;

function renderButton(options: { initialScrollTop: number; withComments?: boolean }) {
  const { initialScrollTop, withComments = true } = options;
  const scroller = document.createElement("div");
  scroller.scrollTop = initialScrollTop;
  const scrollTo = vi.fn();
  Object.defineProperty(scroller, "scrollTo", {
    value: scrollTo,
    configurable: true,
    writable: true,
  });
  Object.defineProperty(scroller, "getBoundingClientRect", {
    value: () => ({ top: 0, bottom: 800 }),
    configurable: true,
  });

  const root = document.createElement("section");
  root.setAttribute("data-slot", "entry.comments");
  Object.defineProperty(root, "getBoundingClientRect", {
    value: () => ({
      top: COMMENT_TOP - scroller.scrollTop,
      bottom: COMMENT_TOP + 1000 - scroller.scrollTop,
    }),
    configurable: true,
  });
  if (withComments) scroller.appendChild(root);

  render(<BackToTopButton scrollNode={scroller} />);
  flushRaf();

  const scrollToTop = (value: number) => {
    scroller.scrollTop = value;
    act(() => scroller.dispatchEvent(new Event("scroll")));
    flushRaf();
  };

  return { scroller, root, scrollTo, scrollToTop, button: screen.getByTestId("back-to-top-button") };
}

describe("BackToTopButton 无评论区时保持原单段式行为", () => {
  it("滚动超过阈值出现，点击回页面顶部，回到顶部后隐藏", () => {
    const { scrollTo, scrollToTop, button } = renderButton({
      initialScrollTop: 100,
      withComments: false,
    });
    expect(button.getAttribute("data-stage")).toBe("hidden");
    expect(button.getAttribute("aria-label")).toBe("Back to top");

    scrollToTop(301);
    expect(button.getAttribute("data-stage")).toBe("legacy");

    act(() => button.click());
    expect(scrollTo).toHaveBeenCalledWith({ top: 0, behavior: "smooth" });

    scrollToTop(0);
    expect(button.getAttribute("data-stage")).toBe("hidden");
  });
});

describe("BackToTopButton 评论区两段式状态机", () => {
  it("评论区在视口内时按钮隐藏", () => {
    const { button } = renderButton({ initialScrollTop: 200 });
    expect(button.getAttribute("data-stage")).toBe("hidden");
  });

  it("评论区顶部滚出视口进入 stage1；点击后平滑滚动，滚动到达才切 stage2", () => {
    const { scrollTo, scrollToTop, button } = renderButton({ initialScrollTop: 700 });
    expect(button.getAttribute("data-stage")).toBe("stage1");
    expect(button.getAttribute("aria-label")).toBe("comments.back_to_comments");

    act(() => button.click());
    expect(scrollTo).toHaveBeenCalledWith({
      top: COMMENT_TOP - 12,
      behavior: "smooth",
    });
    // 滚动途中保持 stage1，且按钮保持可见
    expect(button.getAttribute("data-stage")).toBe("stage1");

    scrollToTop(COMMENT_TOP - 12);
    expect(button.getAttribute("data-stage")).toBe("stage2");
    expect(button.getAttribute("aria-label")).toBe("comments.back_to_top_page");
  });

  it("平滑滚动被用户滚轮打断时取消阶段切换，保持 stage1", () => {
    const { scrollToTop, button } = renderButton({ initialScrollTop: 700 });
    act(() => button.click());
    act(() => window.dispatchEvent(new Event("wheel")));

    scrollToTop(COMMENT_TOP - 12);
    // 评论区已进入视口，stage1 隐藏（内部阶段仍为 stage1）
    expect(button.getAttribute("data-stage")).toBe("hidden");
    scrollToTop(650);
    expect(button.getAttribute("data-stage")).toBe("stage1");
  });

  it("stage2 点击滚到页面顶部，滚动到达后复位隐藏", () => {
    const { scrollTo, scrollToTop, button } = renderButton({ initialScrollTop: 700 });
    act(() => button.click());
    scrollToTop(COMMENT_TOP - 12);
    expect(button.getAttribute("data-stage")).toBe("stage2");

    act(() => button.click());
    expect(scrollTo).toHaveBeenLastCalledWith({ top: 0, behavior: "smooth" });
    expect(button.getAttribute("data-stage")).toBe("stage2");

    scrollToTop(0);
    expect(button.getAttribute("data-stage")).toBe("hidden");
  });

  it("stage2 手动滚离评论区范围（滚过评论区底部）复位 stage1", () => {
    const { scrollToTop, button } = renderButton({ initialScrollTop: 700 });
    act(() => button.click());
    scrollToTop(COMMENT_TOP - 12);
    expect(button.getAttribute("data-stage")).toBe("stage2");

    scrollToTop(1700);
    expect(button.getAttribute("data-stage")).toBe("stage1");
  });

  it("手动滚动回到页面顶部后复位隐藏", () => {
    const { scrollToTop, button } = renderButton({ initialScrollTop: 700 });
    expect(button.getAttribute("data-stage")).toBe("stage1");

    scrollToTop(10);
    expect(button.getAttribute("data-stage")).toBe("hidden");
  });
});

describe("BackToTopButton 自动发现评论区根节点", () => {
  it("评论区动态挂载后自动从单段式切换为两段式，卸载后恢复单段式", async () => {
    const { scroller, root, scrollToTop, button } = renderButton({
      initialScrollTop: 700,
      withComments: false,
    });
    expect(button.getAttribute("data-stage")).toBe("legacy");
    expect(button.getAttribute("aria-label")).toBe("Back to top");

    await act(async () => {
      scroller.appendChild(root);
      await Promise.resolve();
    });
    flushRaf();
    expect(button.getAttribute("data-stage")).toBe("stage1");
    expect(button.getAttribute("aria-label")).toBe("comments.back_to_comments");

    await act(async () => {
      root.remove();
      await Promise.resolve();
    });
    flushRaf();
    expect(button.getAttribute("data-stage")).toBe("legacy");
    expect(button.getAttribute("aria-label")).toBe("Back to top");

    scrollToTop(0);
    expect(button.getAttribute("data-stage")).toBe("hidden");
  });

  it("挂到 body 门户，不受详情页 transform / 移动端分页容器影响", () => {
    const scroller = document.createElement("div");
    const { container } = render(<BackToTopButton scrollNode={scroller} />);
    flushRaf();
    expect(container.querySelector('[data-testid="back-to-top-button"]')).toBeNull();
    expect(document.body.querySelector('[data-testid="back-to-top-button"]')).toBeTruthy();
  });

  it("只认当前滚动容器内的评论区，忽略容器外评论节点", async () => {
    const scroller = document.createElement("div");
    scroller.scrollTop = 700;
    Object.defineProperty(scroller, "scrollTo", { value: vi.fn(), configurable: true });
    Object.defineProperty(scroller, "getBoundingClientRect", {
      value: () => ({ top: 0, bottom: 800 }),
      configurable: true,
    });
    const outside = document.createElement("section");
    outside.setAttribute("data-slot", "entry.comments");
    document.body.appendChild(outside);

    render(<BackToTopButton scrollNode={scroller} />);
    flushRaf();
    expect(screen.getByTestId("back-to-top-button").getAttribute("data-stage")).toBe("legacy");
    outside.remove();
  });
});