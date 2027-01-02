import { describe, expect, it, vi, beforeEach, afterEach } from "vitest";
import { act, cleanup, fireEvent, render, screen } from "@testing-library/react";
import { MobileTabBar } from "./MobileTabBar";

const uiState = vi.hoisted(() => ({
  viewSwitcherStyle: "panel" as "panel" | "classic" | undefined,
  viewSwitcherOverflow: "squeeze" as "scroll" | "squeeze" | "wrap",
}));

vi.mock("@/hooks/useUISettings", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/hooks/useUISettings")>()),
  useUISettingKey: (key: string) =>
    key === "viewSwitcherStyle"
      ? uiState.viewSwitcherStyle
      : key === "viewSwitcherOverflow"
        ? uiState.viewSwitcherOverflow
        : undefined,
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

vi.mock("@/hooks/useFeeds", () => ({
  useFeeds: () => ({ data: undefined }),
}));

vi.mock("@/hooks/useEntries", () => ({
    useSetNotInterested: () => ({ mutate: vi.fn() }),
    useSetInterested: () => ({ mutate: vi.fn() }),
    useRecommendedCount: () => ({ data: { count: 0 } }),
  useUnreadCounts: () => ({ data: undefined }),
}));

const ALL_TYPES = ["article", "picture", "notification", "social"] as const;
const SIX_TYPES = [
  "article",
  "social",
  "picture",
  "video",
  "podcast",
  "notification",
] as const;

afterEach(() => {
  uiState.viewSwitcherStyle = "panel";
  uiState.viewSwitcherOverflow = "squeeze";
});

function setScrollY(value: number) {
  Object.defineProperty(window, "scrollY", {
    value,
    writable: true,
    configurable: true,
  });
}

function renderTabBar() {
  return render(
    <MobileTabBar
      contentType="article"
      visibleViewTypes={[...ALL_TYPES]}
      onSelect={() => {}}
    />,
  );
}

function getNav() {
  return screen.getByRole("navigation");
}

/**
 * 底栏是否收起，只看对外可观测的契约：`data-state` 语义值 + `inert`。
 * 不锁 className —— 换等价实现（inline transform、纯 CSS）不该让测试变红。
 */
function expectHidden() {
  const nav = getNav();
  expect(nav.getAttribute("data-state")).toBe("hidden");
  expect(nav.getAttribute("inert")).not.toBeNull();
}

function expectVisible() {
  const nav = getNav();
  expect(nav.getAttribute("data-state")).toBe("open");
  expect(nav.getAttribute("inert")).toBeNull();
}

/** 派发一次滚动到指定位置（window.scrollY 已先设好）。 */
function scrollTo(y: number) {
  setScrollY(y);
  act(() => {
    window.dispatchEvent(new Event("scroll"));
  });
}

function advance(ms: number) {
  act(() => {
    vi.advanceTimersByTime(ms);
  });
}

describe("MobileTabBar 收起逻辑", () => {
  beforeEach(() => {
    setScrollY(0);
    vi.useFakeTimers();
  });

  afterEach(() => {
    cleanup();
    vi.useRealTimers();
    setScrollY(0);
  });

  it("向下滚动收起、向上滚动展开", () => {
    renderTabBar();
    expectVisible();

    scrollTo(400);
    expectHidden();

    advance(400);
    scrollTo(300);
    expectVisible();
  });

  it("方向静默期内滑回顶部也会立即展开（到顶判定排在静默期之前）", () => {
    renderTabBar();
    scrollTo(400);
    expectHidden();

    // 静默期尚未结束就滑回顶部：旧实现会在 update() 首行直接 return，底栏卡住
    scrollTo(0);
    expectVisible();
  });

  it("静默期结束后的首帧不会用陈旧基准误判方向", () => {
    renderTabBar();
    scrollTo(400);
    advance(400);
    // 静默期内继续向下滚到 1200（旧实现不更新 last）
    scrollTo(1200);
    advance(400);
    // 真正向上滚一点点，应该展开而不是因为 dy 巨大再次收起
    scrollTo(1190);
    expectVisible();
  });

  it("滚动落地校正（140ms）就能把到顶的底栏叫回来", () => {
    renderTabBar();
    scrollTo(400);
    expectHidden();

    // 位置已经回到 0，但这次 scroll 被静默期吞掉；只让 settle 定时器有机会跑
    setScrollY(0);
    advance(200);
    expectVisible();
  });

  it("完全不派发 scroll 时，一次性兜底校正也能展开", () => {
    renderTabBar();
    scrollTo(400);
    // 先把 settle 定时器耗掉（此时位置仍是 400，不会展开）
    advance(200);
    expectHidden();

    // 位置变了但没有任何 scroll 事件：只剩 600ms 的一次性兜底
    setScrollY(0);
    advance(600);
    expectVisible();
  });

  it("页面从缓存恢复（pageshow）时按真实位置复位", () => {
    renderTabBar();
    scrollTo(1200);
    expectHidden();

    // bfcache 恢复：位置被浏览器换成 0，不派发 scroll
    setScrollY(0);
    act(() => {
      window.dispatchEvent(new Event("pageshow"));
    });
    expectVisible();
  });

  it("resize 只校正基准、不清方向静默期（避免地址栏收放时闪动）", () => {
    renderTabBar();
    scrollTo(400);
    expectHidden();

    // iOS 地址栏收缩触发 resize：旧实现会清掉静默期
    setScrollY(390);
    act(() => {
      window.dispatchEvent(new Event("resize"));
    });
    // 静默期仍在，向上 10px 不该把底栏闪出来
    scrollTo(380);
    expectHidden();
  });

  it("resize 发生在顶部时仍然直接展开", () => {
    renderTabBar();
    scrollTo(400);
    expectHidden();

    setScrollY(0);
    act(() => {
      window.dispatchEvent(new Event("resize"));
    });
    expectVisible();
  });

  it("切换内容类型时按当前滚动位置复位", () => {
    const { rerender } = renderTabBar();
    scrollTo(400);
    expectHidden();

    setScrollY(0);
    rerender(
      <MobileTabBar
        contentType="picture"
        visibleViewTypes={[...ALL_TYPES]}
        onSelect={() => {}}
      />,
    );
    expectVisible();
  });

  it("收起时不参与命中测试与朗读", () => {
    renderTabBar();
    scrollTo(400);
    expectHidden();

    advance(400);
    scrollTo(0);
    expectVisible();
  });

  it("≤5 个视图用居中收拢布局（fit），1–2 个也不拉成整条巨块，且仍可横滑兜底", () => {
    render(
      <MobileTabBar
        contentType="article"
        visibleViewTypes={["article", "video"]}
        onSelect={() => {}}
      />,
    );
    const tablist = screen.getByRole("tablist");
    const scroller = screen.getByTestId("mobile-tab-scroller");
    expect(tablist.getAttribute("data-layout")).toBe("fit");
    expect(tablist.className).toContain("justify-center");
    expect(tablist.className).toContain("w-max");
    expect(tablist.className).toContain("min-w-full");
    // 界面字号放大 / 超窄屏导致溢出时，fit 模式也能横向滑动，不被胶囊裁切
    expect(scroller.className).toContain("overflow-x-auto");
    expect(scroller.className).toContain("overscroll-x-contain");
    for (const tab of screen.getAllByRole("tab")) {
      expect(tab.className).toContain("w-[clamp(44px,18vw,5.5rem)]");
      expect(tab.className).toContain("shrink-0");
    }
  });

  it("≥6 个视图切到单行横滑轨道（rail：固定宽度），不再越挤越扁", () => {
    render(
      <MobileTabBar
        contentType="article"
        visibleViewTypes={[...SIX_TYPES, "recommended"]}
        onSelect={() => {}}
      />,
    );
    const tablist = screen.getByRole("tablist");
    const scroller = screen.getByTestId("mobile-tab-scroller");
    expect(tablist.getAttribute("data-layout")).toBe("rail");
    expect(tablist.className).toContain("w-max");
    expect(scroller.className).toContain("overflow-x-auto");
    // 不再用 CSS scroll-snap，避免与「当前 tab 自动居中」互相拉扯
    expect(tablist.className).not.toContain("snap-x");
    expect(screen.getAllByRole("tab")).toHaveLength(7);
    for (const tab of screen.getAllByRole("tab")) {
      expect(tab.className).toContain("w-14");
      expect(tab.className).toContain("shrink-0");
      expect(tab.className).not.toContain("snap-start");
    }
  });

  it("切换视图时把当前 tab 滚到可视区中央（首次瞬时、之后平滑）", () => {
    const { rerender } = render(
      <MobileTabBar
        contentType="article"
        visibleViewTypes={[...SIX_TYPES, "recommended"]}
        onSelect={() => {}}
      />,
    );
    const scroller = screen.getByTestId("mobile-tab-scroller");
    const scrollTo = vi.fn();
    (scroller as HTMLElement & { scrollTo: typeof scrollTo }).scrollTo = scrollTo;

    rerender(
      <MobileTabBar
        contentType="video"
        visibleViewTypes={[...SIX_TYPES, "recommended"]}
        onSelect={() => {}}
      />,
    );
    expect(scrollTo).toHaveBeenCalledTimes(1);
    const arg = scrollTo.mock.calls[0]![0] as {
      left: number;
      behavior: string;
    };
    expect(arg.left).toBeGreaterThanOrEqual(0);
    expect(arg.behavior).toBe("smooth");
  });

  it("点击 tab 回调内容类型", () => {
    const onSelect = vi.fn();
    render(
      <MobileTabBar
        contentType="article"
        visibleViewTypes={[...ALL_TYPES]}
        onSelect={onSelect}
      />,
    );
    // 顺序跟随外观配置：article / picture / notification / social（推荐不再固定置顶）
    const tabs = screen.getAllByRole("tab");
    expect(tabs[0]!.getAttribute("data-testid")).toBeNull();
    fireEvent.click(tabs[1]!);
    expect(onSelect).toHaveBeenCalledWith("picture");
  });

  it("挂载时把底栏实际高度写入 CSS 变量供正文底部留白，卸载后清除", () => {
    const { unmount } = render(
      <MobileTabBar
        contentType="article"
        visibleViewTypes={["article", "video"]}
        onSelect={() => {}}
      />,
    );
    expect(
      document.documentElement.style.getPropertyValue("--mobile-tab-bar-h"),
    ).toMatch(/px$/);
    unmount();
    expect(
      document.documentElement.style.getPropertyValue("--mobile-tab-bar-h"),
    ).toBe("");
  });

  it("推荐按配置顺序出现；推荐被隐藏时不渲染推荐 tab", () => {
    render(
      <MobileTabBar
        contentType="recommended"
        visibleViewTypes={["recommended", "article", "video"]}
        onSelect={() => {}}
      />,
    );
    const tabs = screen.getAllByRole("tab");
    expect(tabs.map((el) => el.getAttribute("data-testid"))).toEqual([
      "mobile-tab-recommended",
      null,
      null,
    ]);

    cleanup();
    render(
      <MobileTabBar
        contentType="article"
        visibleViewTypes={["article", "video"]}
        onSelect={() => {}}
      />,
    );
    expect(screen.queryByTestId("mobile-tab-recommended")).toBeNull();
    expect(screen.getAllByRole("tab")).toHaveLength(2);
  });

  it("全部视图 tab：按配置出现、选中态与点击回调 allview", () => {
    const onSelect = vi.fn();
    render(
      <MobileTabBar
        contentType="allview"
        visibleViewTypes={["recommended", "allview", "article", "favorites"]}
        onSelect={onSelect}
        onSelectFavorites={() => {}}
      />,
    );
    const tab = screen.getByTestId("mobile-tab-allview");
    expect(tab.getAttribute("aria-selected")).toBe("true");
    fireEvent.click(tab);
    expect(onSelect).toHaveBeenCalledWith("allview");
  });
});

describe("MobileTabBar 经典样式（贴底通栏，2026-12-24）", () => {
  it("未设置/默认时按经典（贴底通栏）渲染，不是面板", () => {
    uiState.viewSwitcherStyle = undefined;
    setScrollY(0);
    renderTabBar();
    const nav = getNav();
    expect(nav.getAttribute("data-style")).toBe("classic");
    expect(nav.className).toContain("border-t");
    expect(nav.className).not.toContain("rounded-2xl");
    cleanup();
    setScrollY(0);
  });

  beforeEach(() => {
    uiState.viewSwitcherStyle = "classic";
    setScrollY(0);
  });

  afterEach(() => {
    uiState.viewSwitcherStyle = "panel";
    uiState.viewSwitcherOverflow = "squeeze";
    cleanup();
    setScrollY(0);
  });

  it("经典样式：贴底通栏等分撑满，≤6 个 tab 按配置顺序排布", () => {
    render(
      <MobileTabBar
        contentType="article"
        visibleViewTypes={["article", "picture", "notification", "social", "video"]}
        onSelect={() => {}}
      />,
    );
    const nav = getNav();
    expect(nav.getAttribute("data-style")).toBe("classic");
    expect(nav.className).toContain("border-t");
    expect(nav.className).not.toContain("rounded-2xl");
    const tablist = screen.getByRole("tablist");
    const scroller = screen.getByTestId("mobile-tab-scroller");
    expect(tablist.getAttribute("data-layout")).toBe("fit");
    expect(tablist.className).toContain("w-full");
    // 移动端始终可横滑（溢出时滑动，不裁掉首尾）
    expect(scroller.className).toContain("overflow-x-auto");
    expect(screen.getAllByRole("tab")).toHaveLength(5);
    for (const tab of screen.getAllByRole("tab")) {
      expect(tab.className).toContain("min-w-0");
      expect(tab.className).toContain("flex-1");
    }
  });

  it("经典样式下视图特别多（>6）：固定宽度单行轨道，可左右滑动", () => {
    render(
      <MobileTabBar
        contentType="article"
        visibleViewTypes={[...SIX_TYPES, "recommended", "favorites"]}
        onSelect={() => {}}
        onSelectFavorites={() => {}}
      />,
    );
    const tablist = screen.getByRole("tablist");
    const scroller = screen.getByTestId("mobile-tab-scroller");
    // 7 个以上 tab 超过 6 档走 rail
    expect(tablist.getAttribute("data-layout")).toBe("rail");
    expect(tablist.className).toContain("w-max");
    expect(tablist.className).toContain("min-w-full");
    expect(scroller.className).toContain("overflow-x-auto");
    expect(scroller.className).toContain("overscroll-x-contain");
    expect(screen.getAllByRole("tab")).toHaveLength(8);
    for (const tab of screen.getAllByRole("tab")) {
      expect(tab.className).toContain("w-14");
      expect(tab.className).toContain("shrink-0");
    }
  });

  it("经典样式下切换视图时仍把当前 tab 滚到可视区中央", () => {
    const { rerender } = render(
      <MobileTabBar
        contentType="article"
        visibleViewTypes={[...SIX_TYPES, "recommended", "favorites"]}
        onSelect={() => {}}
        onSelectFavorites={() => {}}
      />,
    );
    const scroller = screen.getByTestId("mobile-tab-scroller");
    const scrollTo = vi.fn();
    (scroller as HTMLElement & { scrollTo: typeof scrollTo }).scrollTo = scrollTo;
    rerender(
      <MobileTabBar
        contentType="video"
        visibleViewTypes={[...SIX_TYPES, "recommended", "favorites"]}
        onSelect={() => {}}
        onSelectFavorites={() => {}}
      />,
    );
    expect(scrollTo).toHaveBeenCalledTimes(1);
    const arg = scrollTo.mock.calls[0]![0] as {
      left: number;
      behavior: string;
    };
    expect(arg.left).toBeGreaterThanOrEqual(0);
    expect(arg.behavior).toBe("smooth");
  });
});

describe("MobileTabBar 移动端仅滑动（不跟随桌面挤压 / 换行）", () => {
  const EIGHT = [...SIX_TYPES, "recommended", "favorites"] as const;

  afterEach(() => {
    uiState.viewSwitcherStyle = "panel";
    uiState.viewSwitcherOverflow = "squeeze";
    cleanup();
    setScrollY(0);
  });

  it("panel 底栏：桌面设为换行时仍走单行横滑轨道", () => {
    uiState.viewSwitcherOverflow = "wrap";
    render(
      <MobileTabBar
        contentType="article"
        visibleViewTypes={[...EIGHT]}
        onSelect={() => {}}
        onSelectFavorites={() => {}}
      />,
    );
    const tablist = screen.getByRole("tablist");
    const scroller = screen.getByTestId("mobile-tab-scroller");
    expect(tablist.getAttribute("data-layout")).toBe("rail");
    expect(tablist.className).not.toContain("flex-wrap");
    expect(scroller.className).toContain("overflow-x-auto");
    expect(scroller.className).toContain("overscroll-x-contain");
    expect(screen.getAllByRole("tab")).toHaveLength(8);
    for (const tab of screen.getAllByRole("tab")) {
      expect(tab.className).toContain("w-14");
      expect(tab.className).toContain("shrink-0");
    }
    expect(
      document.documentElement.style.getPropertyValue("--mobile-tab-bar-h"),
    ).toMatch(/px$/);
  });

  it("classic 底栏：桌面设为挤压时仍走单行横滑轨道", () => {
    uiState.viewSwitcherStyle = "classic";
    uiState.viewSwitcherOverflow = "squeeze";
    render(
      <MobileTabBar
        contentType="article"
        visibleViewTypes={[...EIGHT]}
        onSelect={() => {}}
        onSelectFavorites={() => {}}
      />,
    );
    const tablist = screen.getByRole("tablist");
    const scroller = screen.getByTestId("mobile-tab-scroller");
    expect(tablist.getAttribute("data-layout")).toBe("rail");
    expect(tablist.className).not.toContain("flex-wrap");
    expect(scroller.className).toContain("overflow-x-auto");
    expect(screen.getAllByRole("tab")).toHaveLength(8);
    expect(
      document.documentElement.style.getPropertyValue("--mobile-tab-bar-h"),
    ).toMatch(/px$/);
  });

  it("滑动模式下隐藏项不渲染，剩余顺序跟随配置", () => {
    uiState.viewSwitcherOverflow = "wrap";
    render(
      <MobileTabBar
        contentType="article"
        visibleViewTypes={["article", "video", "recommended"]}
        onSelect={() => {}}
      />,
    );
    const tabs = screen.getAllByRole("tab");
    expect(tabs.map((el) => el.getAttribute("data-testid"))).toEqual([
      null,
      null,
      "mobile-tab-recommended",
    ]);
  });
});

describe("MobileTabBar 收藏入口（合入主树）", () => {
  afterEach(() => {
    cleanup();
    setScrollY(0);
  });

  it("收藏按分类视图配置顺序排在底栏里，选中时高亮并可切换", () => {
    const onSelectFavorites = vi.fn();
    render(
      <MobileTabBar
        contentType="article"
        visibleViewTypes={["article", "favorites", "video"]}
        onSelect={() => {}}
        favoritesActive
        favoritesCount={19}
        onSelectFavorites={onSelectFavorites}
      />,
    );
    const tabs = screen.getAllByRole("tab");
    expect(tabs.map((el) => el.getAttribute("data-testid") ?? el.textContent)).toEqual([
      expect.stringContaining("content_type.article"),
      "mobile-tab-favorites",
      expect.stringContaining("content_type.video"),
    ]);
    const favorite = screen.getByTestId("mobile-tab-favorites");
    expect(favorite.getAttribute("aria-selected")).toBe("true");
    expect(favorite.textContent).toContain("19");
    expect(screen.getAllByRole("tab")[0]!.getAttribute("aria-selected")).toBe("false");
    fireEvent.click(favorite);
    expect(onSelectFavorites).toHaveBeenCalledTimes(1);
  });

  it("隐藏收藏（不含 favorites）时不渲染收藏 tab", () => {
    render(
      <MobileTabBar
        contentType="article"
        visibleViewTypes={["article", "video"]}
        onSelect={() => {}}
        onSelectFavorites={() => {}}
      />,
    );
    expect(screen.queryByTestId("mobile-tab-favorites")).toBeNull();
    expect(screen.getAllByRole("tab")).toHaveLength(2);
  });
});
