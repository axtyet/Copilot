import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { MobilePullToRefresh } from "./MobilePullToRefresh";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string) => key,
  }),
}));

type TouchType = "touchstart" | "touchmove" | "touchend" | "touchcancel";

function touch(type: TouchType, x: number, y: number): TouchEvent {
  const touches =
    type === "touchend" || type === "touchcancel"
      ? []
      : ([{ clientX: x, clientY: y, identifier: 1 }] as unknown as Touch[]);
  return new TouchEvent(type, {
    bubbles: true,
    cancelable: true,
    touches,
  });
}

/** 把事件发到 body：window 是冒泡终点，target 是真实元素（与真机一致） */
function fire(type: TouchType, x: number, y: number): boolean {
  return fireEvent(document.body, touch(type, x, y));
}

function setScrollY(value: number) {
  Object.defineProperty(window, "scrollY", {
    configurable: true,
    get: () => value,
  });
}

function progress() {
  return screen.getByTestId("pull-refresh-progress");
}

function progressVisible() {
  return progress().classList.contains("opacity-100");
}

function progressFill() {
  return progress().querySelector("[data-slot='progress-bar-fill']") as HTMLElement;
}

function label() {
  return screen.getByRole("status");
}

function makeWrapper(attribute: string, value: string): HTMLDivElement {
  const wrapper = document.createElement("div");
  wrapper.setAttribute(attribute, value);
  const inner = document.createElement("span");
  inner.textContent = "浮层内容";
  wrapper.append(inner);
  document.body.append(wrapper);
  return wrapper;
}

describe("MobilePullToRefresh", () => {
  let onRefresh: () => Promise<void>;

  beforeEach(() => {
    setScrollY(0);
    onRefresh = vi.fn(async () => {});
  });

  afterEach(() => {
    vi.restoreAllMocks();
  });

  function renderComponent(isRefreshing = false, totals?: { total: number; completed: number }) {
    render(
      <MobilePullToRefresh
        enabled
        isRefreshing={isRefreshing}
        onRefresh={onRefresh}
        progressTotal={totals?.total ?? 0}
        progressCompleted={totals?.completed ?? 0}
      />,
    );
  }

  it("固定停靠在视口顶部：fixed + top-0 + z-50 + 不拦截点击，安全区由内边距让出", () => {
    renderComponent(true, { total: 100, completed: 40 });

    const bar = progress();
    expect(bar.classList.contains("fixed")).toBe(true);
    expect(bar.classList.contains("top-0")).toBe(true);
    expect(bar.classList.contains("z-50")).toBe(true);
    expect(bar.classList.contains("pointer-events-none")).toBe(true);
    // 不写内联 top / transform：不再跟随文档顶栏收起位移。
    expect(bar.style.top).toBe("");
    expect(bar.style.transform).toBe("");
    // 透明安全区：条体落在 env(safe-area-inset-top) 下缘。
    const safeArea = bar.firstElementChild as HTMLElement;
    expect(safeArea.className).toContain("pt-[env(safe-area-inset-top)]");
    // 标签按安全区下缘定位、在加载条中间（屏幕上沿居中，避开顶栏右侧按钮），不拦点击。
    const status = label();
    expect(status.classList.contains("pointer-events-none")).toBe(true);
    expect(status.className).toContain("top-[calc(env(safe-area-inset-top)+6px)]");
    expect(status.classList.contains("left-1/2")).toBe(true);
    expect(status.classList.contains("-translate-x-1/2")).toBe(true);
  });

  it("刷新中（total>0）标签显示剩余数，随 completed 递减并带 data-remaining", () => {
    const { rerender } = render(
      <MobilePullToRefresh
        enabled
        isRefreshing
        onRefresh={onRefresh}
        progressTotal={100}
        progressCompleted={25}
      />,
    );

    expect(progress().dataset.state).toBe("refreshing");
    expect(label().textContent).toBe("entry.refreshing_remaining");
    expect(label().dataset.remaining).toBe("75");
    expect(progressFill().style.width).toBe("25%");

    rerender(
      <MobilePullToRefresh
        enabled
        isRefreshing
        onRefresh={onRefresh}
        progressTotal={100}
        progressCompleted={75}
      />,
    );
    expect(label().dataset.remaining).toBe("25");
    expect(progressFill().style.width).toBe("75%");
  });

  it("刷新中 total=0：回退「刷新中…」文案，填充条 indeterminate 脉冲", () => {
    renderComponent(true);

    expect(progress().dataset.state).toBe("refreshing");
    expect(label().textContent).toBe("entry.refreshing");
    expect(label().dataset.remaining).toBeUndefined();
    expect(progressFill().classList.contains("animate-pulse")).toBe(true);
  });

  it("下拉未到阈值：pulling 态 + 「下拉刷新」文案；到阈值：ready 态 + 「松手刷新」文案", () => {
    renderComponent();

    fire("touchstart", 100, 100);
    // dy = 40 -> pow(40, 0.86) ≈ 24，未到 64 阈值
    fire("touchmove", 100, 140);
    expect(progress().dataset.state).toBe("pulling");
    expect(label().textContent).toBe("entry.pull_down");

    // 继续拉到 dy = 140 -> pow ≈ 70，越过阈值
    fire("touchmove", 100, 240);
    expect(progress().dataset.state).toBe("ready");
    expect(label().textContent).toBe("entry.pull_release");

    fire("touchend", 100, 240);
  });

  it("横滑（dx > dy）不显示进度条，也不 preventDefault", async () => {
    renderComponent();
    expect(progressVisible()).toBe(false);

    fire("touchstart", 100, 100);
    // 第一次 move 就是横向占优：判定为横向
    const horizontal = touch("touchmove", 160, 105);
    expect(fireEvent(document.body, horizontal)).toBe(true);
    expect(horizontal.defaultPrevented).toBe(false);
    expect(progressVisible()).toBe(false);

    // 之后即使同一次手势里纵向位移变大，也应保持忽略
    const later = touch("touchmove", 165, 230);
    expect(fireEvent(document.body, later)).toBe(true);
    expect(later.defaultPrevented).toBe(false);
    expect(progressVisible()).toBe(false);

    fire("touchend", 165, 230);
    expect(onRefresh).not.toHaveBeenCalled();
    expect(progressVisible()).toBe(false);
  });

  it("从 [data-swipe-row] 起手纵向下拉仍然触发（不再整层排除）", async () => {
    renderComponent();
    const row = makeWrapper("data-swipe-row", "");
    const inner = row.firstElementChild as HTMLElement;

    try {
      fireEvent(inner, touch("touchstart", 100, 100));
      const move = touch("touchmove", 100, 240);
      expect(fireEvent(inner, move)).toBe(false);
      expect(move.defaultPrevented).toBe(true);
      expect(progressVisible()).toBe(true);

      fireEvent(inner, touch("touchend", 100, 240));
      await waitFor(() => expect(onRefresh).toHaveBeenCalledTimes(1));
    } finally {
      row.remove();
    }
  });

  it("从 [data-swipe-row] 起手横滑不 preventDefault、不显示进度", async () => {
    renderComponent();
    const row = makeWrapper("data-swipe-row", "");
    const inner = row.firstElementChild as HTMLElement;

    try {
      fireEvent(inner, touch("touchstart", 100, 100));
      const move = touch("touchmove", 160, 105);
      expect(fireEvent(inner, move)).toBe(true);
      expect(move.defaultPrevented).toBe(false);
      expect(progressVisible()).toBe(false);

      fireEvent(inner, touch("touchend", 160, 105));
      expect(onRefresh).not.toHaveBeenCalled();
    } finally {
      row.remove();
    }
  });

  it("列表行根是 button（[data-pull-row]）时纵向下拉仍触发刷新", async () => {
    renderComponent();
    const card = document.createElement("button");
    card.type = "button";
    card.setAttribute("data-pull-row", "");
    const label = document.createElement("span");
    label.textContent = "收藏卡片";
    card.append(label);
    document.body.append(card);

    try {
      fireEvent(label, touch("touchstart", 100, 100));
      const move = touch("touchmove", 100, 240);
      expect(fireEvent(label, move)).toBe(false);
      expect(move.defaultPrevented).toBe(true);
      expect(progressVisible()).toBe(true);

      fireEvent(label, touch("touchend", 100, 240));
      await waitFor(() => expect(onRefresh).toHaveBeenCalledTimes(1));
    } finally {
      card.remove();
    }
  });

  it("普通按钮（不在列表行内）起手不接管，避免误触顶栏操作", () => {
    renderComponent();
    const button = document.createElement("button");
    button.type = "button";
    button.textContent = "刷新";
    document.body.append(button);

    try {
      fireEvent(button, touch("touchstart", 100, 100));
      const move = touch("touchmove", 100, 240);
      expect(fireEvent(button, move)).toBe(true);
      expect(move.defaultPrevented).toBe(false);
      expect(progressVisible()).toBe(false);

      fireEvent(button, touch("touchend", 100, 240));
      expect(onRefresh).not.toHaveBeenCalled();
    } finally {
      button.remove();
    }
  });

  it("列表行内的输入控件仍不接管（[data-pull-row] 只放开 button/a）", () => {
    renderComponent();
    const row = document.createElement("div");
    row.setAttribute("data-pull-row", "");
    const input = document.createElement("input");
    row.append(input);
    document.body.append(row);

    try {
      fireEvent(input, touch("touchstart", 100, 100));
      const move = touch("touchmove", 100, 240);
      expect(fireEvent(input, move)).toBe(true);
      expect(move.defaultPrevented).toBe(false);
      expect(progressVisible()).toBe(false);

      fireEvent(input, touch("touchend", 100, 240));
      expect(onRefresh).not.toHaveBeenCalled();
    } finally {
      row.remove();
    }
  });

  it.each([
    ["data-overlay", ""],
    ["data-slot", "sheet-content"],
    ["data-slot", "sheet"],
  ])("浮层 [%s=%s] 内起手不接管、不 preventDefault、不刷新", async (attr, value) => {
    renderComponent();
    const overlay = makeWrapper(attr, value);
    const inner = overlay.firstElementChild as HTMLElement;

    try {
      fireEvent(inner, touch("touchstart", 100, 100));
      const move = touch("touchmove", 100, 240);
      expect(fireEvent(inner, move)).toBe(true);
      expect(move.defaultPrevented).toBe(false);
      expect(progressVisible()).toBe(false);

      fireEvent(inner, touch("touchend", 100, 240));
      expect(onRefresh).not.toHaveBeenCalled();
    } finally {
      overlay.remove();
    }
  });

  it("先纵后横：未过阈值时改判横向，停止 preventDefault 并复位", async () => {
    renderComponent();

    fire("touchstart", 100, 100);
    // 先纵移 30px：进入下拉并 preventDefault
    const vertical = touch("touchmove", 100, 130);
    expect(fireEvent(document.body, vertical)).toBe(false);
    expect(vertical.defaultPrevented).toBe(true);
    expect(progressVisible()).toBe(true);

    // 再大幅横移（dx=120），纵向仍只有 30px：应改判横向、复位且不阻断
    const horizontal = touch("touchmove", 220, 130);
    expect(fireEvent(document.body, horizontal)).toBe(true);
    expect(horizontal.defaultPrevented).toBe(false);
    expect(progressVisible()).toBe(false);

    fire("touchend", 220, 130);
    expect(onRefresh).not.toHaveBeenCalled();
  });

  it("先纵后横（已过阈值）仍改判横向，停止 preventDefault 并允许横向滚动", async () => {
    renderComponent();

    fire("touchstart", 100, 100);
    // 先纵移 140px：已超过 64 阈值
    const vertical = touch("touchmove", 100, 240);
    expect(fireEvent(document.body, vertical)).toBe(false);
    expect(vertical.defaultPrevented).toBe(true);
    expect(progressVisible()).toBe(true);

    // 再大幅横移（dx=220 > dy=140 * 1.2）：任何阶段都改判横向
    const horizontal = touch("touchmove", 320, 240);
    expect(fireEvent(document.body, horizontal)).toBe(true);
    expect(horizontal.defaultPrevented).toBe(false);
    expect(progressVisible()).toBe(false);

    fire("touchend", 320, 240);
    expect(onRefresh).not.toHaveBeenCalled();
  });

  it("父级更换 onRefresh 身份不打断进行中的下拉", async () => {
    const first = vi.fn(async () => {});
    const second = vi.fn(async () => {});
    const { rerender } = render(
      <MobilePullToRefresh enabled isRefreshing={false} onRefresh={first} />,
    );

    fire("touchstart", 100, 100);
    fire("touchmove", 100, 240);
    expect(progressVisible()).toBe(true);

    // 父级重渲染换了回调：cleanup 不应清掉进行中的 pull
    rerender(
      <MobilePullToRefresh enabled isRefreshing={false} onRefresh={second} />,
    );
    expect(progressVisible()).toBe(true);

    fire("touchend", 100, 240);
    await waitFor(() => expect(second).toHaveBeenCalledTimes(1));
    expect(first).not.toHaveBeenCalled();
  });

  it("纵向下拉超过阈值后松手触发 onRefresh", async () => {
    renderComponent();

    fire("touchstart", 100, 100);
    // dy = 140 -> pow(140, 0.86) ≈ 70，已超过 64 的阈值
    const move = touch("touchmove", 100, 240);
    expect(fireEvent(document.body, move)).toBe(false);
    expect(move.defaultPrevented).toBe(true);
    expect(progressVisible()).toBe(true);

    fire("touchend", 100, 240);
    await waitFor(() => expect(onRefresh).toHaveBeenCalledTimes(1));

    // 刷新结束后复位，进度条隐藏
    await waitFor(() => expect(progressVisible()).toBe(false));
  });

  it("拉动未超过阈值：回弹、不刷新", async () => {
    renderComponent();

    fire("touchstart", 100, 100);
    // dy = 40 -> pow(40, 0.86) ≈ 24，未到 64
    fire("touchmove", 100, 140);
    expect(progressVisible()).toBe(true);

    fire("touchend", 100, 140);
    expect(onRefresh).not.toHaveBeenCalled();
    await waitFor(() => expect(progressVisible()).toBe(false));
  });

  it("touchcancel 只复位，即使已拉过阈值也不刷新", async () => {
    renderComponent();

    fire("touchstart", 100, 100);
    fire("touchmove", 100, 240);
    expect(progressVisible()).toBe(true);

    fire("touchcancel", 100, 240);
    expect(onRefresh).not.toHaveBeenCalled();
    expect(progressVisible()).toBe(false);
  });

  it("scrollY > 0 时不触发下拉", async () => {
    setScrollY(120);
    renderComponent();

    fire("touchstart", 100, 100);
    const move = touch("touchmove", 100, 240);
    expect(fireEvent(document.body, move)).toBe(true);
    expect(move.defaultPrevented).toBe(false);

    fire("touchend", 100, 240);
    expect(onRefresh).not.toHaveBeenCalled();
  });

  it("isRefreshing 为 true 时不再接管新手势", async () => {
    renderComponent(true);

    fire("touchstart", 100, 100);
    const move = touch("touchmove", 100, 240);
    expect(fireEvent(document.body, move)).toBe(true);
    expect(move.defaultPrevented).toBe(false);

    fire("touchend", 100, 240);
    expect(onRefresh).not.toHaveBeenCalled();
  });

  it("刷新中再次下拉：进度条保持停靠位置与进度、不重复触发，结束后隐藏", async () => {
    const onRefreshSpy = vi.fn(async () => {});
    const { rerender } = render(
      <MobilePullToRefresh
        enabled
        isRefreshing
        onRefresh={onRefreshSpy}
        progressTotal={100}
        progressCompleted={50}
      />,
    );

    // 刷新中：进度条可见、固定在视口顶部，单实例。
    expect(progressVisible()).toBe(true);
    expect(progress().classList.contains("fixed")).toBe(true);
    expect(progress().style.top).toBe("");
    expect(progress().style.transform).toBe("");
    expect(screen.queryAllByTestId("pull-refresh-progress")).toHaveLength(1);
    expect(progressFill().style.width).toBe("50%");

    // 刷新进行中再次向下拖拽 / 下拉。
    fire("touchstart", 100, 120);
    const move = touch("touchmove", 100, 200);
    expect(fireEvent(document.body, move)).toBe(true);
    expect(move.defaultPrevented).toBe(false);
    fire("touchmove", 100, 280);
    fire("touchend", 100, 280);

    // 不重复触发刷新、不出现第二条进度条。
    expect(onRefreshSpy).not.toHaveBeenCalled();
    expect(screen.queryAllByTestId("pull-refresh-progress")).toHaveLength(1);
    // 进度不被下拉手势覆盖、也不回退。
    expect(progressVisible()).toBe(true);
    expect(progressFill().style.width).toBe("50%");

    // 刷新结束：进度条隐藏。
    rerender(
      <MobilePullToRefresh
        enabled
        isRefreshing={false}
        onRefresh={onRefreshSpy}
        progressTotal={0}
        progressCompleted={0}
      />,
    );
    await waitFor(() => expect(progressVisible()).toBe(false));
  });

  it("手势进行中进入刷新态：在途手势不再触发第二轮刷新、不留下拉残留", () => {
    const onRefreshSpy = vi.fn(async () => {});
    const { rerender } = render(
      <MobilePullToRefresh
        enabled
        isRefreshing={false}
        onRefresh={onRefreshSpy}
        progressTotal={100}
        progressCompleted={50}
      />,
    );

    // 先起手纵向下拉，随后本轮刷新进入活动态。
    fire("touchstart", 100, 100);
    fire("touchmove", 100, 200);
    rerender(
      <MobilePullToRefresh
        enabled
        isRefreshing
        onRefresh={onRefreshSpy}
        progressTotal={100}
        progressCompleted={50}
      />,
    );
    fire("touchmove", 100, 280);
    fire("touchend", 100, 280);

    // 在途手势被忽略：不二次触发刷新，进度仍按刷新态 50% 展示，不残留下拉进度。
    expect(onRefreshSpy).not.toHaveBeenCalled();
    expect(progressVisible()).toBe(true);
    expect(progressFill().style.width).toBe("50%");
  });
});
