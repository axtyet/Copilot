import { describe, it, expect, vi, beforeEach } from "vitest";
import { renderHook, act } from "@testing-library/react";
import { QueryClient, QueryClientProvider } from "@tanstack/react-query";
import type { ReactNode } from "react";

/**
 * 问题2回归：从「只看未读」列表点侧栏「星标」时，星标是收藏视图，
 * 不该带上当前未读筛选。之前 selectStarred 用 routeState.unreadOnly 拼 URL，
 * 在 `/all?type=social&unread=true` 下会生成 `/starred?...&unread=true`，
 * 而收藏里多半没有未读条目 ⇒ 「暂无文章」。这里锁死：任何未读状态下都 unread=false。
 */
const mocks = vi.hoisted(() => ({
  navigate: vi.fn(),
  location: "/all",
  search: "?type=social&unread=true",
}));

vi.mock("wouter", () => ({
  useLocation: () => [mocks.location, mocks.navigate],
  useSearch: () => mocks.search,
}));

vi.mock("@/hooks/useUISettings", () => ({
  useUISettingKey: (key: string) => (key === "unreadOnly" ? true : undefined),
  setUISetting: vi.fn(),
  getUISettings: () => ({}),
}));

import { selectionToParams, useSelection } from "./useSelection";

function wrapper({ children }: { children: ReactNode }) {
  const client = new QueryClient({
    defaultOptions: { queries: { retry: false } },
  });
  return <QueryClientProvider client={client}>{children}</QueryClientProvider>;
}

describe("useSelection selectStarred（问题2）", () => {
  beforeEach(() => {
    mocks.navigate.mockClear();
    mocks.location = "/all";
    mocks.search = "?type=social&unread=true";
  });

  it("当前 unread=true 时，selectStarred 生成的 URL 仍是 unread=false", () => {
    const { result } = renderHook(() => useSelection(), { wrapper });

    act(() => {
      result.current.selectStarred({ replace: true }, true);
    });

    expect(mocks.navigate).toHaveBeenCalledTimes(1);
    const url = mocks.navigate.mock.calls[0]?.[0] as string;
    expect(url).toContain("unread=false");
    expect(url).not.toContain("unread=true");
    expect(url).toContain("scope=view");
    expect(url).toContain("type=social");
  });

  it("viewOnly=false（看全部星标）时同样 unread=false、scope=all", () => {
    const { result } = renderHook(() => useSelection(), { wrapper });

    act(() => {
      result.current.selectStarred({ replace: true }, false);
    });

    const url = mocks.navigate.mock.calls[0]?.[0] as string;
    expect(url).toContain("unread=false");
    expect(url).not.toContain("unread=true");
    expect(url).toContain("scope=all");
  });

});

describe("useSelection selectFolder（社媒文件夹空列表回归）", () => {
  beforeEach(() => {
    mocks.navigate.mockClear();
    mocks.location = "/all";
    // 模拟：正在看社交媒体，但被点的是动画期间残留的旧类型（article）文件夹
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

  it("星标「全部」不带内容类型，只有「只显示当前视图」才带", () => {
    expect(selectionToParams({ type: "starred" }, "article")).toEqual({
      starredOnly: true,
    });
    expect(
      selectionToParams({ type: "starred", viewOnly: true }, "social"),
    ).toEqual({ starredOnly: true, contentType: "social" });
  });
});
