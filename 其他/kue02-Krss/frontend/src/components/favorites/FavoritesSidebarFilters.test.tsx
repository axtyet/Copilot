import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, screen } from "@testing-library/react";
import { FavoritesSidebarFilters } from "./FavoritesSidebarFilters";
import { useFavoriteFilterStore } from "@/stores/favorite-filter-store";

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

beforeEach(() => {
  useFavoriteFilterStore.setState({
    source: null,
    account: null,
    kind: null,
    accountsBySource: {},
    counts: { bilibili: 6, zhihu: 8, x: 5 },
    kindCounts: {
      video: 7,
      article: 8,
      picture: 2,
      podcast: 1,
      notification: 0,
      social: 4,
      other: 3,
    },
    total: 19,
    loaded: true,
  });
});

afterEach(() => {
  cleanup();
});

describe("FavoritesSidebarFilters 第一栏筛选", () => {
  it("展示来源与内容形态两组筛选及全局计数", () => {
    render(<FavoritesSidebarFilters />);
    const sources = screen.getAllByTestId("favorites-sidebar-source");
    expect(sources.map((el) => el.getAttribute("data-source"))).toEqual([
      "all",
      "bilibili",
      "zhihu",
      "x",
    ]);
    expect(sources[0]!.textContent).toContain("19");
    expect(sources[2]!.textContent).toContain("8");

    const kinds = screen.getAllByTestId("favorites-sidebar-kind");
    expect(kinds.map((el) => el.getAttribute("data-kind"))).toEqual([
      "all",
      "video",
      "article",
      "picture",
      "podcast",
      "notification",
      "social",
      "other",
    ]);
    expect(kinds[1]!.textContent).toContain("7");
    // 每个形态行都带对应视图图标（「全部形态」用 Layers，其余来自统一图标表），不再有音乐
    for (const row of kinds) {
      expect(row.querySelector("svg")).toBeTruthy();
    }
    expect(screen.queryByText("favorites.kind_music")).toBeNull();
  });

  it("点来源或形态会更新共享筛选状态，并通知移动端收起", () => {
    const onSelectDone = vi.fn();
    render(<FavoritesSidebarFilters onSelectDone={onSelectDone} />);

    fireEvent.click(
      screen.getAllByTestId("favorites-sidebar-source")[2]!,
    );
    expect(useFavoriteFilterStore.getState().source).toBe("zhihu");
    expect(onSelectDone).toHaveBeenCalledTimes(1);

    fireEvent.click(screen.getAllByTestId("favorites-sidebar-kind")[1]!);
    expect(useFavoriteFilterStore.getState().kind).toBe("video");
    expect(onSelectDone).toHaveBeenCalledTimes(2);

    const row = screen
      .getAllByTestId("favorites-sidebar-kind")
      .find((el) => el.getAttribute("data-kind") === "video");
    expect(row?.getAttribute("data-active")).toBe("true");
    expect(row?.getAttribute("aria-pressed")).toBe("true");
  });

  it("有筛选条件时可一键重置", () => {
    useFavoriteFilterStore.setState({ source: "x", kind: "podcast" });
    render(<FavoritesSidebarFilters />);
    fireEvent.click(screen.getByTestId("favorites-sidebar-reset"));
    expect(useFavoriteFilterStore.getState().source).toBeNull();
    expect(useFavoriteFilterStore.getState().account).toBeNull();
    expect(useFavoriteFilterStore.getState().kind).toBeNull();
  });

  it("来源只有一个账号时不下拉，点击直接按来源筛选", () => {
    useFavoriteFilterStore.setState({
      accountsBySource: {
        bilibili: [{ id: "ck_b1", name: "主号", kind: "cookie", count: 6 }],
        zhihu: [{ id: "ck_z1", name: "知乎号", kind: "cookie", count: 8 }],
        x: [{ id: "ck_x1", name: "X 号", kind: "cookie", count: 5 }],
      },
    });
    render(<FavoritesSidebarFilters />);
    expect(screen.queryByTestId("favorites-sidebar-source-toggle")).toBeNull();
    fireEvent.click(screen.getAllByTestId("favorites-sidebar-source")[1]!);
    expect(useFavoriteFilterStore.getState().source).toBe("bilibili");
    expect(useFavoriteFilterStore.getState().account).toBeNull();
  });

  it("同一来源多个账号时可展开下拉，点账号按账号筛选并显示昵称头像", () => {
    useFavoriteFilterStore.setState({
      accountsBySource: {
        bilibili: [
          { id: "ck_b1", name: "主号", avatar: "https://example.com/a.jpg", kind: "cookie", primary: true, count: 6 },
          { id: "ck_b2", name: "小号", kind: "cookie", count: 2 },
        ],
      },
    });
    render(<FavoritesSidebarFilters />);
    const toggles = screen.getAllByTestId("favorites-sidebar-source-toggle");
    expect(toggles).toHaveLength(1);
    expect(screen.queryByTestId("favorites-sidebar-account")).toBeNull();

    fireEvent.click(toggles[0]!);
    const accounts = screen.getAllByTestId("favorites-sidebar-account");
    expect(accounts.map((el) => el.getAttribute("data-account"))).toEqual(["ck_b1", "ck_b2"]);
    expect(accounts[0]!.textContent).toContain("主号");
    expect(accounts[0]!.textContent).toContain("6");
    expect(accounts[0]!.querySelector("img")?.getAttribute("src")).toBe("https://example.com/a.jpg");

    fireEvent.click(accounts[1]!);
    expect(useFavoriteFilterStore.getState().source).toBe("bilibili");
    expect(useFavoriteFilterStore.getState().account).toBe("ck_b2");
    expect(accounts[1]!.getAttribute("data-active")).toBe("true");

    // 切到别的来源会清掉账号条件
    fireEvent.click(screen.getAllByTestId("favorites-sidebar-source")[2]!);
    expect(useFavoriteFilterStore.getState().source).toBe("zhihu");
    expect(useFavoriteFilterStore.getState().account).toBeNull();
  });
});
