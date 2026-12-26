import { useState } from "react";
import { cleanup, fireEvent, render, screen, within } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const queryState = vi.hoisted(() => ({
  feeds: { data: undefined, isPending: false } as {
    data?: unknown[];
    isPending?: boolean;
  },
  folders: { data: undefined, isPending: false } as {
    data?: unknown[];
    isPending?: boolean;
  },
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string) =>
      key === "settings.subscriptions"
        ? "订阅源"
        : key === "settings.folders"
          ? "文件夹"
          : key,
  }),
}));

vi.mock("@/hooks/useFeeds", () => ({
  useFeeds: () => queryState.feeds,
}));
vi.mock("@/hooks/useFolders", () => ({
  useFolders: () => queryState.folders,
}));
vi.mock("./FeedsSettings", () => ({
  FeedsSettings: () => <div data-testid="feeds-pane">feeds pane</div>,
}));
vi.mock("./FoldersSettings", () => ({
  FoldersSettings: () => <div data-testid="folders-pane">folders pane</div>,
}));

import { FeedsFoldersSettings } from "@/components/settings/tabs/FeedsFoldersSettings";

function Harness() {
  const [segment, setSegment] = useState<"feeds" | "folders">("feeds");
  return <FeedsFoldersSettings segment={segment} onSegmentChange={setSegment} />;
}

describe("FeedsFoldersSettings 订阅与文件夹合并页", () => {
  beforeEach(() => {
    queryState.feeds = { data: undefined, isPending: false };
    queryState.folders = { data: undefined, isPending: false };
  });
  afterEach(() => cleanup());

  it("顶部通栏分段带真实订阅源 / 文件夹数量，正文在下方独立滚动", () => {
    queryState.feeds = { data: [{ id: "f1" }, { id: "f2" }, { id: "f3" }], isPending: false };
    queryState.folders = { data: [{ id: "d1" }, { id: "d2" }], isPending: false };
    render(<Harness />);

    const switchWrap = screen.getByTestId("feeds-folders-switch");
    const body = screen.getByTestId("feeds-folders-body");
    const tablist = within(switchWrap).getByRole("tablist");
    // 全宽胶囊分段：撑满容器、两个标签等分
    expect(tablist.className).toContain("w-full");
    const feedsTab = within(switchWrap).getByRole("tab", { name: "订阅源 3" });
    const foldersTab = within(switchWrap).getByRole("tab", { name: "文件夹 2" });
    expect(feedsTab.getAttribute("data-state")).toBe("active");
    // 图标随标签移到顶部分段：订阅源 / 文件夹各带一个图标（svg 对辅助技术隐藏）
    expect(feedsTab.querySelector("svg")).toBeTruthy();
    expect(foldersTab.querySelector("svg")).toBeTruthy();
    expect(feedsTab.querySelector("svg")?.getAttribute("aria-hidden")).toBe(
      "true",
    );

    // 子标签条与滚动正文分离，标题不压在正文里
    expect(switchWrap.className).not.toContain("sticky");
    expect(switchWrap.nextElementSibling).toBe(body);
    expect(within(switchWrap).queryByTestId("feeds-pane")).toBeNull();
    expect(within(body).getByTestId("feeds-pane")).toBeTruthy();

    // 切到文件夹分段后仍显示计数，正文切换且滚动位置回到顶部
    body.scrollTop = 220;
    fireEvent.click(within(switchWrap).getByRole("tab", { name: "文件夹 2" }));
    expect(
      within(switchWrap)
        .getByRole("tab", { name: "文件夹 2" })
        .getAttribute("data-state"),
    ).toBe("active");
    expect(within(body).getByTestId("folders-pane")).toBeTruthy();
    expect(body.scrollTop).toBe(0);
  });

  it("加载中显示省略号降级，不出现 undefined / NaN", () => {
    queryState.feeds = { data: undefined, isPending: true };
    queryState.folders = { data: undefined, isPending: true };
    render(<Harness />);

    const switchWrap = screen.getByTestId("feeds-folders-switch");
    const labels = within(switchWrap)
      .getAllByRole("tab")
      .map((tab) => tab.textContent);
    expect(labels).toEqual(["订阅源 …", "文件夹 …"]);
    expect(labels.join(" ")).not.toMatch(/undefined|NaN/);
  });

  it("加载失败且无缓存时只显示名称，有数据的一侧仍显示真实数量", () => {
    queryState.feeds = { data: undefined, isPending: false };
    queryState.folders = { data: [{ id: "d1" }], isPending: false };
    render(<Harness />);

    const switchWrap = screen.getByTestId("feeds-folders-switch");
    expect(within(switchWrap).getByRole("tab", { name: "订阅源" })).toBeTruthy();
    expect(within(switchWrap).getByRole("tab", { name: "文件夹 1" })).toBeTruthy();
  });
});
