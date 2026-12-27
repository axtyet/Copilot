import { act, cleanup, render, screen } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string, options?: { count?: number }) =>
      options?.count === undefined ? key : `${key}:${options.count}`,
  }),
}));

import { MobileEntryReadCountdown } from "./MobileEntryReadCountdown";

beforeEach(() => {
  vi.useFakeTimers();
});

afterEach(() => {
  cleanup();
  vi.useRealTimers();
});

function progressbar() {
  return screen.getByRole("progressbar");
}

describe("MobileEntryReadCountdown", () => {
  it("显示 5 秒递减文案与进度条，5 秒到点只触发一次 onComplete", () => {
    const onComplete = vi.fn();
    const { container } = render(
      <MobileEntryReadCountdown onComplete={onComplete} />,
    );

    expect(progressbar().getAttribute("aria-valuemin")).toBe("0");
    expect(progressbar().getAttribute("aria-valuemax")).toBe("5");
    expect(progressbar().getAttribute("aria-valuenow")).toBe("5");
    expect(progressbar().getAttribute("aria-label")).toBe("entry.read_countdown_aria");
    expect(progressbar().textContent).toContain("entry.read_countdown:5");
    expect(progressbar().getAttribute("aria-live")).toBeNull();

    act(() => {
      vi.advanceTimersByTime(1000);
    });
    expect(progressbar().getAttribute("aria-valuenow")).toBe("4");
    expect(progressbar().textContent).toContain("entry.read_countdown:4");

    act(() => {
      vi.advanceTimersByTime(1500);
    });
    expect(progressbar().getAttribute("aria-valuenow")).toBe("3");

    act(() => {
      vi.advanceTimersByTime(1000);
    });
    expect(progressbar().getAttribute("aria-valuenow")).toBe("2");

    act(() => {
      vi.advanceTimersByTime(500);
    });
    expect(progressbar().getAttribute("aria-valuenow")).toBe("1");
    expect(progressbar().textContent).toContain("entry.read_countdown:1");
    expect(onComplete).not.toHaveBeenCalled();

    act(() => {
      vi.advanceTimersByTime(1000);
    });
    expect(onComplete).toHaveBeenCalledTimes(1);
    const fill = container.querySelector<HTMLElement>(
      "[data-mobile-read-countdown-fill]",
    )!;
    expect(fill.style.transform).toBe("scaleX(1)");

    act(() => {
      vi.advanceTimersByTime(5000);
    });
    expect(onComplete).toHaveBeenCalledTimes(1);
  });

  it("卸载即清理定时器和动画帧，不再回调", () => {
    const onComplete = vi.fn();
    const { unmount } = render(<MobileEntryReadCountdown onComplete={onComplete} />);
    act(() => {
      vi.advanceTimersByTime(2000);
    });
    unmount();
    act(() => {
      vi.advanceTimersByTime(10000);
    });
    expect(onComplete).not.toHaveBeenCalled();
  });

  it("raised 时上移到朗读条上方", () => {
    const onComplete = vi.fn();
    const { container, rerender } = render(
      <MobileEntryReadCountdown onComplete={onComplete} />,
    );
    const wrapper = container.firstElementChild as HTMLElement;
    const baseBottom = wrapper.style.bottom;
    expect(baseBottom).toContain("0.75rem");
    rerender(<MobileEntryReadCountdown onComplete={onComplete} raised />);
    expect(wrapper.style.bottom).not.toBe(baseBottom);
    expect(wrapper.style.bottom).toMatch(/4(\.75)?rem/);
  });
});