import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import { cleanup, fireEvent, render, screen, waitFor, within } from "@testing-library/react";
import type { Feed } from "@/types/api";

const queryState = vi.hoisted(() => ({
  feeds: [] as Feed[],
  isLoading: false,
  refetch: vi.fn(),
}));

const { deleteFeeds, refreshAllFeeds } = vi.hoisted(() => ({
  deleteFeeds: vi.fn().mockResolvedValue(undefined),
  refreshAllFeeds: vi.fn().mockResolvedValue(undefined),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string, params?: Record<string, string | number>) => {
      const map: Record<string, string> = {
        "feeds.subscribed_feeds": "{{count}} 个订阅源",
        "feeds.filter_all": "全部",
        "feeds.filter_custom": "有自定义 {{count}}",
        "feeds.filter_plain": "未自定义",
        "feeds.search_placeholder": "搜索订阅源…",
        "feeds.refresh_all": "全部更新",
        "feeds.refreshing": "刷新中...",
        "feeds.delete_count": "删除 ({{count}})",
        "feeds.deleting": "删除中...",
        "feeds.no_feeds": "暂无订阅源",
        "feeds.no_matches": "没有匹配的订阅源",
        "feeds.name": "名称",
        "feeds.subscribe_date": "订阅日期",
        "feeds.last_update": "最后更新",
        "feeds.actions": "操作",
        "feeds.edit": "编辑",
      };
      let text = map[key] ?? key;
      if (params && typeof params.count !== "undefined") {
        text = text.replace("{{count}}", String(params.count));
      }
      return text;
    },
  }),
}));

vi.mock("@/hooks/useFeeds", () => ({
  useFeeds: () => ({
    data: queryState.feeds,
    isLoading: queryState.isLoading,
    refetch: queryState.refetch,
  }),
}));

vi.mock("@/api", () => ({
  deleteFeeds,
  refreshAllFeeds,
  ApiError: class ApiError extends Error {
    status: number;
    constructor(status: number, message: string) {
      super(message);
      this.status = status;
    }
  },
}));

vi.mock("@/lib/server-url", () => ({ apiUrl: () => "" }));

vi.mock("@/components/settings/tabs/EditFeedDialog", () => ({
  EditFeedDialog: () => null,
}));

vi.mock("@tanstack/react-query", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@tanstack/react-query")>();
  return {
    ...actual,
    useQueryClient: () => ({ invalidateQueries: vi.fn() }),
  };
});

import { FeedsSettings } from "./FeedsSettings";

function makeFeed(overrides: Partial<Feed> & Pick<Feed, "id" | "title" | "url">): Feed {
  return {
    type: "article",
    createdAt: "2026-09-23T04:00:00Z",
    updatedAt: "2026-12-25T15:01:00Z",
    ...overrides,
  };
}

function getDeleteButton(name: string): HTMLButtonElement {
  return screen.getByRole("button", { name }) as HTMLButtonElement;
}

const baseFeeds: Feed[] = [
  makeFeed({ id: "f1", title: "AI News", url: "https://ai-news.example.com/rss" }),
  makeFeed({
    id: "f2",
    title: "Tech Blog",
    url: "https://tech.example.com/feed",
    autoTranslate: true,
  }),
  makeFeed({ id: "f3", title: "周刊周报", url: "https://weekly.example.com/rss" }),
];

function rowTitles(): string[] {
  const table = screen.getByRole("table");
  return within(table)
    .getAllByRole("row")
    .slice(1)
    .map((row) => row.textContent ?? "");
}

function getSearchBox() {
  return screen.getByPlaceholderText("搜索订阅源…");
}

function getFilterButton(label: string) {
  return screen.getByRole("button", { name: label });
}

describe("FeedsSettings 订阅源设置", () => {
  beforeEach(() => {
    queryState.feeds = baseFeeds.map((f) => ({ ...f }));
    queryState.isLoading = false;
    queryState.refetch.mockReset();
    deleteFeeds.mockClear();
    refreshAllFeeds.mockClear();
  });
  afterEach(cleanup);

  it("加载中显示转圈，不渲染表格", () => {
    queryState.isLoading = true;
    render(<FeedsSettings />);
    expect(screen.queryByRole("table")).toBeNull();
  });

  it("渲染全部订阅源，顶栏数量文字后紧跟筛选与操作", () => {
    render(<FeedsSettings />);
    expect(rowTitles().join("\n")).toContain("AI News");
    expect(rowTitles().join("\n")).toContain("Tech Blog");
    expect(getFilterButton("全部")).toBeTruthy();
    expect(getFilterButton("有自定义 1")).toBeTruthy();
    expect(getFilterButton("未自定义")).toBeTruthy();

    // 标题改为「N 个订阅源」文字，与筛选胶囊 / 搜索 / 全部更新 / 删除在同一顶栏内
    const countLabel = screen.getByText("3 个订阅源");
    const bar = countLabel.parentElement!;
    const filterAll = within(bar).getByRole("button", { name: "全部" });
    expect(
      countLabel.compareDocumentPosition(filterAll) &
        Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(within(bar).getByPlaceholderText("搜索订阅源…")).toBeTruthy();
    expect(within(bar).getByRole("button", { name: "全部更新" })).toBeTruthy();
    expect(within(bar).getByRole("button", { name: "删除 (0)" })).toBeTruthy();
    expect(bar.querySelector("svg")?.closest(".size-8") ?? null).toBeNull();
    expect(screen.queryByRole("heading", { name: /订阅源/ })).toBeNull();
  });

  it("搜索按名称匹配，且不区分大小写", () => {
    render(<FeedsSettings />);
    fireEvent.change(getSearchBox(), { target: { value: "news" } });
    expect(rowTitles().join("\n")).toContain("AI News");
    expect(rowTitles().join("\n")).not.toContain("Tech Blog");

    fireEvent.change(getSearchBox(), { target: { value: "WEEKLY" } });
    expect(rowTitles().join("\n")).toContain("周刊周报");
    expect(rowTitles().join("\n")).not.toContain("AI News");
  });

  it("搜索按 URL 匹配", () => {
    render(<FeedsSettings />);
    fireEvent.change(getSearchBox(), { target: { value: "tech.example" } });
    expect(rowTitles().join("\n")).toContain("Tech Blog");
    expect(rowTitles().join("\n")).not.toContain("AI News");
  });

  it("搜索与自定义筛选叠加：先筛有自定义，再按名称过滤", () => {
    render(<FeedsSettings />);
    fireEvent.click(getFilterButton("有自定义 1"));
    expect(rowTitles().join("\n")).toContain("Tech Blog");

    fireEvent.change(getSearchBox(), { target: { value: "tech" } });
    expect(rowTitles().join("\n")).toContain("Tech Blog");

    fireEvent.change(getSearchBox(), { target: { value: "news" } });
    expect(screen.getByText("没有匹配的订阅源")).toBeTruthy();
  });

  it("空态：整表为空显示暂无订阅源；筛选 / 搜索无结果显示无匹配", () => {
    queryState.feeds = [];
    render(<FeedsSettings />);
    expect(screen.getByText("暂无订阅源")).toBeTruthy();
  });

  it("空态：有数据但筛选 / 搜索无匹配时显示无匹配文案", () => {
    render(<FeedsSettings />);
    fireEvent.change(getSearchBox(), { target: { value: "不存在的源" } });
    expect(screen.getByText("没有匹配的订阅源")).toBeTruthy();
    expect(screen.queryByText("暂无订阅源")).toBeNull();
  });

  it("全选 / 计数 / 删除只针对当前可见结果，不误删隐藏项", async () => {
    render(<FeedsSettings />);

    // 先勾选可见的 f1
    const table = screen.getByRole("table");
    const firstRow = within(table).getAllByRole("row")[1]!;
    fireEvent.click(within(firstRow).getAllByRole("button")[0]!);

    const deleteButton = getDeleteButton("删除 (1)");
    expect(deleteButton.disabled).toBe(false);

    // 搜索隐藏 f1，只留下 f2：可见选中为 0，删除按钮禁用且计数为 0
    fireEvent.change(getSearchBox(), { target: { value: "tech" } });
    expect(getDeleteButton("删除 (0)").disabled).toBe(true);

    // 勾选可见的 f2，删除只应传 f2，f1 不受影响
    const visibleRows = within(table).getAllByRole("row").slice(1);
    fireEvent.click(within(visibleRows[0]!).getAllByRole("button")[0]!);
    await waitFor(() =>
      expect(getDeleteButton("删除 (1)").disabled).toBe(false),
    );

    fireEvent.click(getDeleteButton("删除 (1)"));
    await waitFor(() => expect(deleteFeeds).toHaveBeenCalledTimes(1));
    expect(deleteFeeds).toHaveBeenCalledWith(["f2"]);
  });

  it("表头全选只勾选当前可见项，再次点击只取消可见项", () => {
    render(<FeedsSettings />);
    fireEvent.change(getSearchBox(), { target: { value: "tech" } });

    const table = screen.getByRole("table");
    const headerCheckbox = within(table).getAllByRole("button")[0]!;
    // 可见项未选中
    expect(headerCheckbox.querySelector("svg")).toBeNull();

    fireEvent.click(headerCheckbox);
    // 可见项全选后应出现勾选标记
    expect(headerCheckbox.querySelector("svg")).toBeTruthy();

    fireEvent.click(headerCheckbox);
    expect(headerCheckbox.querySelector("svg")).toBeNull();
  });

  it("未勾选时删除按钮禁用；点击全部更新触发刷新", async () => {
    render(<FeedsSettings />);
    expect(getDeleteButton("删除 (0)").disabled).toBe(true);

    fireEvent.click(screen.getByRole("button", { name: "全部更新" }));
    await waitFor(() => expect(refreshAllFeeds).toHaveBeenCalledTimes(1));
  });
});
