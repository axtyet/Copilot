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
    folder: null,
    folders: [],
    scopes: [],
    kind: null,
    accountsBySource: {},
    sourceNames: {},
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
  it("插件来源显示状态接口下发的来源名而不是原始 source 键", () => {
    useFavoriteFilterStore.setState({
      counts: { "githubstars.stars": 100 },
      sourceNames: { "githubstars.stars": "GitHub 星标" },
      total: 100,
    });
    render(<FavoritesSidebarFilters />);
    const row = screen
      .getAllByTestId("favorites-sidebar-source")
      .find((el) => el.getAttribute("data-source") === "githubstars.stars")!;
    expect(row.textContent).toContain("GitHub 星标");
    expect(row.textContent).not.toContain("githubstars.stars");
  });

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
    useFavoriteFilterStore.setState({
      source: "x",
      kind: "podcast",
      folder: { source: "x", folder: "书签" },
    });
    render(<FavoritesSidebarFilters />);
    fireEvent.click(screen.getByTestId("favorites-sidebar-reset"));
    expect(useFavoriteFilterStore.getState().source).toBeNull();
    expect(useFavoriteFilterStore.getState().account).toBeNull();
    expect(useFavoriteFilterStore.getState().kind).toBeNull();
    expect(useFavoriteFilterStore.getState().folder).toBeNull();
  });

  it("收藏夹按站点分组展示，点收藏夹会自动对齐来源", () => {
    useFavoriteFilterStore.setState({
      folders: [
        { source: "bilibili", folder: "猫猫", count: 12 },
        { source: "bilibili", folder: "F1", count: 3 },
        { source: "zhihu", folder: "赞同的回答", count: 5 },
      ],
    });
    render(<FavoritesSidebarFilters />);
    const siteLabels = screen
      .getAllByTestId("favorites-sidebar-folder-site")
      .map((el) => el.textContent);
    expect(siteLabels).toEqual(["B站", "知乎"]);

    const rows = screen.getAllByTestId("favorites-sidebar-folder");
    expect(rows.map((el) => `${el.getAttribute("data-source")}:${el.getAttribute("data-folder")}`)).toEqual([
      "all:all",
      "bilibili:猫猫",
      "bilibili:F1",
      "zhihu:赞同的回答",
    ]);
    expect(rows[0]!.textContent).toContain("20");

    fireEvent.click(rows[3]!);
    expect(useFavoriteFilterStore.getState().source).toBe("zhihu");
    expect(useFavoriteFilterStore.getState().folder).toEqual({
      source: "zhihu",
      folder: "赞同的回答",
    });
  });

  it("选了来源/账号后只展示该范围的收藏夹，切换来源会清掉收藏夹", () => {
    useFavoriteFilterStore.setState({
      source: "bilibili",
      folders: [
        { source: "bilibili", folder: "猫猫", count: 12 },
        { source: "zhihu", folder: "赞同的回答", count: 5 },
      ],
    });
    const { rerender } = render(<FavoritesSidebarFilters />);
    const rows = screen.getAllByTestId("favorites-sidebar-folder");
    expect(rows.map((el) => el.getAttribute("data-source"))).toEqual(["all", "bilibili"]);
    expect(screen.queryByTestId("favorites-sidebar-folder-site")).toBeNull();

    fireEvent.click(rows[1]!);
    expect(useFavoriteFilterStore.getState().folder).toEqual({
      source: "bilibili",
      folder: "猫猫",
    });

    useFavoriteFilterStore.getState().setSource("zhihu");
    rerender(<FavoritesSidebarFilters />);
    expect(useFavoriteFilterStore.getState().folder).toBeNull();
  });

  it("当前范围没有收藏夹时不显示收藏夹分组", () => {
    useFavoriteFilterStore.setState({ source: "x", folders: [] });
    render(<FavoritesSidebarFilters />);
    expect(screen.queryByTestId("favorites-sidebar-folder-group")).toBeNull();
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

  it("收藏夹行显示已加载/总数或 已加载+，全部加载完恢复本地条数", () => {
    useFavoriteFilterStore.setState({
      folders: [
        { source: "bilibili", folder: "猫猫", count: 20 },
        { source: "zhihu", folder: "赞同的回答", count: 5 },
        { source: "zhihu", folder: "小夹", count: 10 },
      ],
      scopes: [
        {
          id: "1",
          source: "bilibili",
          account: "ck_b1",
          kind: "bilibili_folder",
          folder: "猫猫",
          title: "猫猫",
          loaded: 20,
          total: 45,
          hasMore: true,
        },
        {
          id: "2",
          source: "zhihu",
          account: "ck_z1",
          kind: "zhihu_voted",
          folder: "赞同",
          title: "赞同",
          loaded: 5,
          total: 0,
          hasMore: true,
        },
        {
          id: "3",
          source: "zhihu",
          account: "ck_z1",
          kind: "zhihu_collection",
          folder: "小夹",
          title: "小夹",
          loaded: 10,
          total: 10,
          hasMore: false,
        },
      ],
    });
    render(<FavoritesSidebarFilters />);
    const rows = screen.getAllByTestId("favorites-sidebar-folder");
    const byKey = (key: string) =>
      rows.find(
        (el) =>
          `${el.getAttribute("data-source")}:${el.getAttribute("data-folder")}` === key,
      )!;
    expect(byKey("bilibili:猫猫").textContent).toContain("20/45");
    expect(byKey("bilibili:猫猫").querySelector("[data-more='true']")).toBeTruthy();
    // 知乎赞同范围覆盖「赞同的回答 / 赞同的文章」等行，总数未知时显示 已加载+
    expect(byKey("zhihu:赞同的回答").textContent).toContain("5+");
    expect(byKey("zhihu:小夹").textContent).toContain("10");
    expect(byKey("zhihu:小夹").textContent).not.toContain("10/");
    expect(byKey("zhihu:小夹").textContent).not.toContain("10+");
    expect(byKey("all:all").textContent).toContain("35+");
  });

  it("收藏夹冷却中行尾标记冷却状态，过冷却后不再标记", () => {
    const coolingUntil = new Date(Date.now() + 5 * 60_000).toISOString();
    useFavoriteFilterStore.setState({
      folders: [
        { source: "bilibili", folder: "猫猫", count: 20 },
        { source: "bilibili", folder: "已拉完", count: 12 },
      ],
      scopes: [
        {
          id: "1",
          source: "bilibili",
          account: "ck_b1",
          kind: "bilibili_folder",
          folder: "猫猫",
          title: "猫猫",
          loaded: 20,
          total: 45,
          hasMore: true,
          cooldownUntil: coolingUntil,
        },
        {
          id: "2",
          source: "bilibili",
          account: "ck_b1",
          kind: "bilibili_folder",
          folder: "已拉完",
          title: "已拉完",
          loaded: 12,
          total: 12,
          hasMore: false,
          cooldownUntil: coolingUntil,
        },
      ],
    });
    const { rerender } = render(<FavoritesSidebarFilters />);
    const row = screen.getAllByTestId("favorites-sidebar-folder")[1]!;
    expect(row.querySelector("[data-cooldown='true']")).toBeTruthy();
    // 已经加载完的收藏夹不需要继续拉，不跟着来源冷却变成琥珀色。
    const doneRow = screen.getAllByTestId("favorites-sidebar-folder")[2]!;
    expect(doneRow.textContent).toContain("12");
    expect(doneRow.querySelector("[data-cooldown='true']")).toBeNull();

    useFavoriteFilterStore.setState({
      scopes: [
        {
          id: "1",
          source: "bilibili",
          account: "ck_b1",
          kind: "bilibili_folder",
          folder: "猫猫",
          title: "猫猫",
          loaded: 20,
          total: 45,
          hasMore: true,
          cooldownUntil: new Date(Date.now() - 1000).toISOString(),
        },
      ],
    });
    rerender(<FavoritesSidebarFilters />);
    expect(
      screen.getAllByTestId("favorites-sidebar-folder")[1]!.querySelector(
        "[data-cooldown='true']",
      ),
    ).toBeNull();
  });

  it("公开主页账号优先显示真实昵称头像，label 作为兜底", () => {
    useFavoriteFilterStore.setState({
      accountsBySource: {
        bilibili: [
          {
            id: "pub_1",
            name: "测试UP",
            avatar: "https://example.com/up.jpg",
            kind: "public",
            count: 5,
          },
          { id: "pub_2", name: "B站 UID 67890", kind: "public", count: 1 },
        ],
      },
    });
    render(<FavoritesSidebarFilters />);
    if (!screen.queryByTestId("favorites-sidebar-accounts")) {
      fireEvent.click(screen.getAllByTestId("favorites-sidebar-source-toggle")[0]!);
    }
    const accounts = screen.getAllByTestId("favorites-sidebar-account");
    expect(accounts[0]!.textContent).toContain("测试UP");
    expect(accounts[0]!.querySelector("img")?.getAttribute("src")).toBe(
      "https://example.com/up.jpg",
    );
    expect(accounts[1]!.textContent).toContain("B站 UID 67890");
  });

  it("多账号来源的展开按钮可键盘聚焦，展开时不会顺带切换来源筛选", () => {
    useFavoriteFilterStore.setState({
      accountsBySource: {
        bilibili: [
          { id: "a1", name: "账号甲", kind: "cookie", count: 3 },
          { id: "a2", name: "账号乙", kind: "cookie", count: 2 },
        ],
      },
    });
    render(<FavoritesSidebarFilters />);
    const sourceRow = screen
      .getAllByTestId("favorites-sidebar-source")
      .find((el) => el.getAttribute("data-source") === "bilibili")!;
    const toggle = sourceRow.querySelector(
      '[data-testid="favorites-sidebar-source-toggle"]',
    ) as HTMLButtonElement;
    expect(toggle.tabIndex).toBe(0);
    fireEvent.keyDown(toggle, { key: "Enter" });
    expect(useFavoriteFilterStore.getState().source).toBeNull();
    if (!screen.queryByTestId("favorites-sidebar-accounts")) {
      fireEvent.click(toggle);
    }
    expect(screen.getByTestId("favorites-sidebar-accounts").textContent).toContain(
      "账号甲",
    );
    expect(useFavoriteFilterStore.getState().source).toBeNull();
  });

  it("知乎赞同子类型行只显示本地条数+，不把类型内条数配跨类型总数", () => {
    useFavoriteFilterStore.setState({
      folders: [{ source: "zhihu", folder: "赞同的回答", count: 8 }],
      scopes: [
        {
          id: "z1",
          source: "zhihu",
          account: "pub_1",
          kind: "zhihu_voted",
          folder: "赞同",
          title: "赞同",
          loaded: 12,
          total: 40,
          hasMore: true,
        },
      ],
      source: "zhihu",
    });
    render(<FavoritesSidebarFilters />);
    const row = screen
      .getAllByTestId("favorites-sidebar-folder")
      .find(
        (el) =>
          el.getAttribute("data-source") === "zhihu" &&
          el.getAttribute("data-folder") === "赞同的回答",
      )!;
    const progress = row.querySelector("[data-more]")!;
    expect(progress.textContent).toBe("8+");
  });
});
