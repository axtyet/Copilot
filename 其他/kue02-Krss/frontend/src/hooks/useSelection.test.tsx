import { describe, it, expect, vi, beforeEach } from "vitest";
import { renderHook, act } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import type { ReactNode } from "react";

const mocks = vi.hoisted(() => ({
  navigate: vi.fn(),
  location: "/all",
  search: "?type=social&unread=true",
  rememberedUnreadOnly: true,
}));

vi.mock("wouter", () => ({
  useLocation: () => [mocks.location, mocks.navigate],
  useSearch: () => mocks.search,
}));

vi.mock("@/hooks/useUISettings", () => ({
  useUISettingKey: (key: string) =>
    key === "unreadOnly" ? mocks.rememberedUnreadOnly : undefined,
  setUISetting: vi.fn(),
  getUISettings: () => ({}),
}));

import {
  buildMarkAllReadParams,
  selectionToParams,
  useSelection,
} from "./useSelection";

function wrapper({ children }: { children: ReactNode }) {
  const client = new QueryClient({
    defaultOptions: { queries: { retry: false } },
  });
  return <QueryClientProvider client={client}>{children}</QueryClientProvider>;
}

describe("useSelection selectFolder（社媒文件夹空列表回归）", () => {
  beforeEach(() => {
    mocks.navigate.mockClear();
    mocks.location = "/all";
    mocks.search = "?type=social&unread=false";
  });

  it("传入文件夹自身 type 时以它为准，不被当前路由类型覆盖", () => {
    const { result } = renderHook(() => useSelection(), { wrapper });

    act(() => {
      result.current.selectFolder(
        "2102570001444638720",
        { replace: true },
        "article",
      );
    });

    const url = mocks.navigate.mock.calls[0]?.[0] as string;
    expect(url).toContain("folder/2102570001444638720");
    expect(url).toContain("type=article");
    expect(url).not.toContain("type=social");
  });

  it("未传 type 时沿用当前路由类型", () => {
    const { result } = renderHook(() => useSelection(), { wrapper });

    act(() => {
      result.current.selectFolder("f1", { replace: true });
    });

    const url = mocks.navigate.mock.calls[0]?.[0] as string;
    expect(url).toContain("type=social");
  });
});

describe("selectionToParams 内容类型口径", () => {
  it("文件夹也带 contentType：列表/未读数/全部标读三处口径一致（混类型子树不会条数对不上）", () => {
    expect(
      selectionToParams({ type: "folder", folderId: "f1" }, "article"),
    ).toEqual({ folderId: "f1", contentType: "article" });
  });

  it("订阅自带类型，不额外带 contentType", () => {
    expect(
      selectionToParams({ type: "feed", feedId: "e1" }, "article"),
    ).toEqual({ feedId: "e1" });
  });

  it("推荐视图点订阅要带 contentType=recommended，列表与计数才走推荐口径", () => {
    expect(
      selectionToParams({ type: "feed", feedId: "e1" }, "recommended"),
    ).toEqual({ feedId: "e1", contentType: "recommended" });
  });

  it("全部视图仍按当前内容类型筛", () => {
    expect(selectionToParams({ type: "all" }, "picture")).toEqual({
      contentType: "picture",
    });
  });

  it("当前列表范围的星标：保留范围 + starredOnly/includeMuted", () => {
    expect(
      selectionToParams({ type: "all", starred: true }, "social"),
    ).toEqual({
      contentType: "social",
      starredOnly: true,
      includeMuted: true,
    });
    expect(
      selectionToParams({ type: "feed", feedId: "e1", starred: true }, "article"),
    ).toEqual({ feedId: "e1", starredOnly: true, includeMuted: true });
  });

  it("文件夹星标：保留 folderId + contentType + starredOnly/includeMuted", () => {
    expect(
      selectionToParams(
        { type: "folder", folderId: "d1", starred: true },
        "article",
      ),
    ).toEqual({
      folderId: "d1",
      contentType: "article",
      starredOnly: true,
      includeMuted: true,
    });
  });

  it("全局全部星标：只带 starredOnly/includeMuted，不带任何范围", () => {
    expect(
      selectionToParams(
        { type: "all", starred: true, starredAll: true },
        "social",
      ),
    ).toEqual({ starredOnly: true, includeMuted: true });
  });
});

describe("全部视图（allview）口径", () => {
  it("selectionToParams：订阅 / 文件夹 / 全部 都带 contentType=allview", () => {
    expect(selectionToParams({ type: "feed", feedId: "e1" }, "allview")).toEqual({
      feedId: "e1",
      contentType: "allview",
    });
    expect(
      selectionToParams({ type: "folder", folderId: "f1" }, "allview"),
    ).toEqual({ folderId: "f1", contentType: "allview" });
    expect(selectionToParams({ type: "all" }, "allview")).toEqual({
      contentType: "allview",
    });
  });

  it("从侧栏点订阅 / 文件夹保持 allview（不跳到单类型视图）", () => {
    mocks.navigate.mockClear();
    mocks.location = "/all";
    mocks.search = "?type=allview&unread=false";
    const { result } = renderHook(() => useSelection(), { wrapper });

    act(() => {
      result.current.selectFeed("e1", { replace: true });
    });
    expect(mocks.navigate.mock.calls[0]?.[0] as string).toContain(
      "type=allview",
    );

    act(() => {
      result.current.selectFolder("f1", { replace: true }, "allview");
    });
    expect(mocks.navigate.mock.calls[1]?.[0] as string).toContain(
      "type=allview",
    );
  });
});

describe("toggleStarred / toggleStarredAll", () => {
  beforeEach(() => {
    mocks.navigate.mockClear();
    mocks.rememberedUnreadOnly = true;
  });

  it("普通列表点星标：在当前范围上叠加 starred=true，强制 unread=false", () => {
    mocks.location = "/all";
    mocks.search = "?type=social&unread=true";
    const { result } = renderHook(() => useSelection(), { wrapper });

    act(() => result.current.toggleStarred());

    const url = mocks.navigate.mock.calls[0]?.[0] as string;
    expect(url).toContain("starred=true");
    expect(url).toContain("unread=false");
    expect(url).not.toContain("unread=true");
    expect(url).not.toContain("starredScope=all");
  });

  it("星标态再点星标：退出叠加，未读档位回到记住的那一档", () => {
    mocks.location = "/all";
    mocks.search = "?type=social&starred=true&unread=false";
    const { result } = renderHook(() => useSelection(), { wrapper });

    act(() => result.current.toggleStarred());

    const url = mocks.navigate.mock.calls[0]?.[0] as string;
    expect(url).not.toContain("starred=true");
    expect(url).toContain("unread=true");
  });

  it("星标漏斗：当前范围 → 全局全部星标", () => {
    mocks.location = "/all";
    mocks.search = "?type=social&starred=true&unread=false";
    const { result } = renderHook(() => useSelection(), { wrapper });

    act(() => result.current.toggleStarredAll());
    const url = mocks.navigate.mock.calls[0]?.[0] as string;
    expect(url).toContain("starred=true");
    expect(url).toContain("starredScope=all");
  });

  it("星标漏斗：全局全部星标 → 回到当前范围", () => {
    mocks.location = "/all";
    mocks.search = "?type=social&starred=true&starredScope=all&unread=false";
    const { result } = renderHook(() => useSelection(), { wrapper });

    act(() => result.current.toggleStarredAll());
    const url = mocks.navigate.mock.calls[0]?.[0] as string;
    expect(url).toContain("starred=true");
    expect(url).not.toContain("starredScope=all");
  });
});

describe("列表级切换清空 entryId（正文栏自动关闭回归）", () => {
  beforeEach(() => {
    mocks.navigate.mockClear();
    mocks.rememberedUnreadOnly = true;
    mocks.location = "/feed/f1/entry-1";
    mocks.search = "?type=social&unread=true";
  });

  it("selectFeed 跳到订阅时不带原条目段", () => {
    const { result } = renderHook(() => useSelection(), { wrapper });

    act(() => result.current.selectFeed("f2"));

    const url = mocks.navigate.mock.calls[0]?.[0] as string;
    expect(url).toContain("/feed/f2");
    expect(url).not.toContain("/entry-1");
    expect(url).toContain("type=social");
    expect(url).toContain("unread=true");
  });

  it("selectAll 回到全部时不带原条目段", () => {
    const { result } = renderHook(() => useSelection(), { wrapper });

    act(() => result.current.selectAll());

    const url = mocks.navigate.mock.calls[0]?.[0] as string;
    expect(url).toContain("/all");
    expect(url).not.toContain("/entry-1");
    expect(url).toContain("type=social");
  });

  it("selectFolder 跳到文件夹时不带原条目段", () => {
    const { result } = renderHook(() => useSelection(), { wrapper });

    act(() => result.current.selectFolder("d1"));

    const url = mocks.navigate.mock.calls[0]?.[0] as string;
    expect(url).toContain("/folder/d1");
    expect(url).not.toContain("/entry-1");
  });

  it("selectFavorites 进收藏视图时不带原条目段", () => {
    const { result } = renderHook(() => useSelection(), { wrapper });

    act(() => result.current.selectFavorites());

    const url = mocks.navigate.mock.calls[0]?.[0] as string;
    expect(url).toContain("/favorites");
    expect(url).not.toContain("/entry-1");
    expect(url).toContain("unread=false");
  });

  it("toggleStarred 叠加星标筛选时不带原条目段", () => {
    const { result } = renderHook(() => useSelection(), { wrapper });

    act(() => result.current.toggleStarred());

    const url = mocks.navigate.mock.calls[0]?.[0] as string;
    expect(url).toContain("/feed/f1");
    expect(url).not.toContain("/entry-1");
    expect(url).toContain("starred=true");
    expect(url).toContain("unread=false");
  });

  it("toggleStarred 退出星标筛选时不带原条目段", () => {
    mocks.location = "/feed/f1/entry-1";
    mocks.search = "?type=social&starred=true&unread=false";
    const { result } = renderHook(() => useSelection(), { wrapper });

    act(() => result.current.toggleStarred());

    const url = mocks.navigate.mock.calls[0]?.[0] as string;
    expect(url).toContain("/feed/f1");
    expect(url).not.toContain("/entry-1");
    expect(url).not.toContain("starred=true");
    expect(url).toContain("unread=true");
  });

  it("toggleStarredAll 切换星标漏斗时不带原条目段", () => {
    mocks.location = "/feed/f1/entry-1";
    mocks.search = "?type=social&starred=true&unread=false";
    const { result } = renderHook(() => useSelection(), { wrapper });

    act(() => result.current.toggleStarredAll());

    const url = mocks.navigate.mock.calls[0]?.[0] as string;
    expect(url).toContain("/feed/f1");
    expect(url).not.toContain("/entry-1");
    expect(url).toContain("starred=true");
    expect(url).toContain("starredScope=all");
  });

  it("selectEntry 打开另一条目仍保留正文栏（entryId 不被清空）", () => {
    const { result } = renderHook(() => useSelection(), { wrapper });

    act(() => result.current.selectEntry("entry-2"));

    const url = mocks.navigate.mock.calls[0]?.[0] as string;
    expect(url).toContain("/feed/f1/entry-2");
  });

  it("setContentType 切换内容类型仍保留当前条目（沿用旧口径）", () => {
    const { result } = renderHook(() => useSelection(), { wrapper });

    act(() => result.current.setContentType("picture"));

    const url = mocks.navigate.mock.calls[0]?.[0] as string;
    expect(url).toContain("/feed/f1/entry-1");
    expect(url).toContain("type=picture");
  });
});

describe("离开收藏视图后未读档位回归", () => {
  beforeEach(() => {
    mocks.navigate.mockClear();
    mocks.rememberedUnreadOnly = true;
  });

  it("从收藏切到普通视图：记住的档位为 true 时地址栏是 unread=true", () => {
    mocks.location = "/favorites";
    mocks.search = "?type=social&unread=false";
    const { result } = renderHook(() => useSelection(), { wrapper });

    act(() => result.current.selectAll());

    const url = mocks.navigate.mock.calls[0]?.[0] as string;
    expect(url).toContain("unread=true");
    expect(url).not.toContain("unread=false");
    expect(url).toContain("type=social");
  });

  it("记住的档位为 false 时，从收藏切回普通视图保持 unread=false", () => {
    mocks.rememberedUnreadOnly = false;
    mocks.location = "/favorites";
    mocks.search = "?type=social&unread=false";
    const { result } = renderHook(() => useSelection(), { wrapper });

    act(() => result.current.selectAll());

    const url = mocks.navigate.mock.calls[0]?.[0] as string;
    expect(url).toContain("unread=false");
    expect(url).not.toContain("unread=true");
  });

  it("进入收藏视图仍显式写 unread=false", () => {
    mocks.location = "/all";
    mocks.search = "?type=social&unread=true";
    const { result } = renderHook(() => useSelection(), { wrapper });

    act(() => result.current.selectFavorites({ replace: true }));

    const url = mocks.navigate.mock.calls[0]?.[0] as string;
    expect(url).toContain("/favorites");
    expect(url).toContain("unread=false");
  });
});

describe("全部标为已读请求体与列表同口径（审查 P1-1 / P2-5）", () => {
  const emptyStore = { viewId: null, scopeKey: null, mutedOnly: false };

  it("当前范围星标：带 starredOnly + contentType，不误标普通未读", () => {
    expect(
      buildMarkAllReadParams(
        { type: "all", starred: true },
        "article",
        emptyStore,
      ),
    ).toEqual({ starredOnly: true, contentType: "article" });
  });

  it("全局全部星标：只带 starredOnly，不带范围 / viewId", () => {
    expect(
      buildMarkAllReadParams(
        { type: "all", starred: true, starredAll: true },
        "recommended",
        emptyStore,
      ),
    ).toEqual({ starredOnly: true });
  });

  it("当前范围星标 + 保存视图匹配：带 viewId，不误标视图外普通条目", () => {
    expect(
      buildMarkAllReadParams({ type: "all", starred: true }, "article", {
        viewId: "42",
        scopeKey: "all:article",
        mutedOnly: false,
      }),
    ).toEqual({ starredOnly: true, contentType: "article", viewId: "42" });
  });

  it("全局全部星标 + 保存视图：仍不带 viewId（范围是全局所有星标）", () => {
    expect(
      buildMarkAllReadParams(
        { type: "all", starred: true, starredAll: true },
        "article",
        { viewId: "42", scopeKey: "all:article", mutedOnly: false },
      ),
    ).toEqual({ starredOnly: true });
  });

  it("保存筛选视图：当前作用域匹配时带 viewId，切换类型后不带", () => {
    expect(
      buildMarkAllReadParams({ type: "all" }, "article", {
        viewId: "42",
        scopeKey: "all:article",
        mutedOnly: false,
      }),
    ).toEqual({ contentType: "article", viewId: "42" });
    expect(
      buildMarkAllReadParams({ type: "all" }, "social", {
        viewId: "42",
        scopeKey: "all:article",
        mutedOnly: false,
      }),
    ).toEqual({ contentType: "social" });
  });

  it("已静音回看：只带 mutedOnly，不带 contentType，也不叠加 viewId", () => {
    expect(
      buildMarkAllReadParams({ type: "all" }, "article", {
        viewId: "42",
        scopeKey: "all:article",
        mutedOnly: true,
      }),
    ).toEqual({ mutedOnly: true });
  });

  it("视频/图片/播客列表不读已静音 store：星标/全部仍按列表自身口径", () => {
    expect(
      buildMarkAllReadParams({ type: "all" }, "video", {
        viewId: "42",
        scopeKey: "all:video",
        mutedOnly: true,
      }),
    ).toEqual({ contentType: "video" });
  });

  it("普通订阅 / 文件夹照旧", () => {
    expect(
      buildMarkAllReadParams({ type: "feed", feedId: "f1" }, "article", emptyStore),
    ).toEqual({ feedId: "f1" });
    expect(
      buildMarkAllReadParams({ type: "folder", folderId: "d1" }, "article", emptyStore),
    ).toEqual({ folderId: "d1", contentType: "article" });
  });
});
