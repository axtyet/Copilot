import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { act, cleanup, fireEvent, render, screen, waitFor } from "@testing-library/react";
import type { FavoriteItem, FavoriteScopeProgress } from "@/types/favorites";

const mockState = vi.hoisted(() => ({
  data: null as unknown,
  loadMoreScope: vi.fn(),
  loading: false,
  showToast: vi.fn(),
  hasNextPage: false,
  fetchNextPage: vi.fn(),
  refetch: vi.fn(async () => {}),
  syncMutateAsync: vi.fn(async () => {}),
  configured: true,
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string, params?: Record<string, unknown>) =>
      params ? `${key}:${JSON.stringify(params)}` : key,
  }),
}));

vi.mock("@/stores/toast-store", () => ({
  showToast: mockState.showToast,
}));

vi.mock("@/hooks/useFavorites", () => ({
  useFavorites: () => ({
    data: mockState.data,
    isLoading: false,
    isError: false,
    error: null,
    refetch: mockState.refetch,
    fetchNextPage: mockState.fetchNextPage,
    hasNextPage: mockState.hasNextPage,
    isFetchingNextPage: false,
  }),
  useFavoriteStatus: () => ({
    data: {
      sources: [
        {
          source: "bilibili",
          name: "B站",
          configured: mockState.configured,
          count: 20,
          supportsPublic: true,
          cookieCount: 1,
          publicCount: 0,
        },
      ],
    },
  }),
  useLoadMoreFavoriteScope: () => ({
    mutateAsync: mockState.loadMoreScope,
    isPending: mockState.loading,
  }),
  useFavoriteItemAI: () => undefined,
  useSyncFavorites: () => ({
    mutate: vi.fn(),
    mutateAsync: mockState.syncMutateAsync,
    isPending: false,
  }),
}));

vi.mock("@/hooks/useAISettings", () => ({
  useAISettings: () => ({ data: undefined }),
}));

import { FavoritesList } from "./FavoritesList";
import { useFavoriteFilterStore } from "@/stores/favorite-filter-store";

function makeItems(count: number): FavoriteItem[] {
  return Array.from({ length: count }, (_, index) => ({
    id: String(index + 1),
    source: "bilibili",
    sourceItemId: `BV1${index}`,
    title: `猫猫视频 ${index + 1}`,
    url: `https://www.bilibili.com/video/BV1${index}`,
    author: "UP主",
    folder: "猫猫",
    kind: "video",
    kindSource: "auto",
    savedAt: "2026-12-25T00:00:00Z",
  }));
}

function makeScope(
  overrides: Partial<FavoriteScopeProgress> = {},
): FavoriteScopeProgress {
  return {
    id: "101",
    source: "bilibili",
    account: "ck_1",
    kind: "bilibili_folder",
    folder: "猫猫",
    title: "猫猫",
    loaded: 20,
    total: 45,
    hasMore: true,
    ...overrides,
  };
}

function setQuery(scope: FavoriteScopeProgress | undefined, items = makeItems(20)) {
  mockState.data = {
    pages: [
      {
        items,
        total: items.length,
        counts: { bilibili: items.length },
        kindCounts: { video: items.length },
        folders: [{ source: "bilibili", folder: "猫猫", count: items.length }],
        scopes: scope ? [scope] : [],
      },
    ],
  };
}

beforeEach(() => {
  mockState.loadMoreScope.mockReset();
  mockState.loadMoreScope.mockResolvedValue({
    scope: makeScope({ loaded: 40 }),
    added: 20,
    updated: 0,
    remaining: 5,
  });
  mockState.loading = false;
  mockState.showToast.mockReset();
  mockState.hasNextPage = false;
  mockState.fetchNextPage.mockReset();
  mockState.refetch.mockClear();
  mockState.syncMutateAsync.mockClear();
  mockState.configured = true;
  useFavoriteFilterStore.setState({
    source: "bilibili",
    account: null,
    folder: { source: "bilibili", folder: "猫猫" },
    scopeAutoLoadKey: null,
    kind: null,
    folders: [],
    scopes: [],
    counts: {},
    kindCounts: {},
    accountsBySource: {},
    total: 0,
    loaded: false,
  });
});

afterEach(() => {
  cleanup();
});

describe("FavoritesList 首次后台补齐与增量刷新", () => {
  it("选中还有更多的收藏夹时自动加速拉一页，并显示后台缓存中而不是手动加载按钮", async () => {
    useFavoriteFilterStore.setState({ scopeAutoLoadKey: "bilibili:猫猫" });
    setQuery(makeScope());
    render(
      <FavoritesList
        selectedFavoriteId={null}
        onSelectFavorite={vi.fn()}
        onOpenSources={vi.fn()}
      />,
    );

    await waitFor(() => {
      expect(mockState.loadMoreScope).toHaveBeenCalledTimes(1);
    });
    expect(mockState.loadMoreScope).toHaveBeenCalledWith("101");
    expect(mockState.showToast).toHaveBeenCalledWith(
      expect.stringContaining("favorites.scope_loaded"),
    );
    const loader = screen.getByTestId("favorites-scope-loader");
    expect(loader.textContent).toContain("favorites.scope_progress");
    expect(screen.getByTestId("favorites-scope-backfilling").textContent).toContain(
      "favorites.scope_backfilling",
    );
    expect(screen.queryByTestId("favorites-scope-load-button")).toBeNull();
    expect(screen.queryByTestId("favorites-scope-retry-button")).toBeNull();
  });

  it("列表重挂载（如移动/桌面断点切换）不会对同一收藏夹再次自动加速", async () => {
    useFavoriteFilterStore.setState({ scopeAutoLoadKey: "bilibili:猫猫" });
    setQuery(makeScope());
    const first = render(
      <FavoritesList
        selectedFavoriteId={null}
        onSelectFavorite={vi.fn()}
        onOpenSources={vi.fn()}
      />,
    );
    await waitFor(() => expect(mockState.loadMoreScope).toHaveBeenCalledTimes(1));
    expect(useFavoriteFilterStore.getState().scopeAutoLoadKey).toBeNull();
    first.unmount();

    render(
      <FavoritesList
        selectedFavoriteId={null}
        onSelectFavorite={vi.fn()}
        onOpenSources={vi.fn()}
        isMobile
      />,
    );
    await new Promise((resolve) => setTimeout(resolve, 20));
    expect(mockState.loadMoreScope).toHaveBeenCalledTimes(1);
  });

  it("底部显示缓存进度与后台自动补齐状态，不提供手动加载入口", () => {
    setQuery(makeScope());
    render(
      <FavoritesList
        selectedFavoriteId={null}
        onSelectFavorite={vi.fn()}
        onOpenSources={vi.fn()}
      />,
    );
    const loader = screen.getByTestId("favorites-scope-loader");
    expect(loader.textContent).toContain("favorites.scope_progress");
    expect(loader.textContent).toContain('"loaded":20');
    expect(loader.textContent).toContain('"total":45');
    expect(loader.textContent).toContain("favorites.scope_backfilling");
    expect(screen.queryByTestId("favorites-scope-load-button")).toBeNull();
    expect(screen.queryByTestId("favorites-scope-retry-button")).toBeNull();
    expect(mockState.loadMoreScope).not.toHaveBeenCalled();
  });

  it("平台冷却中不自动拉取也不显示重试，提示稍后自动继续", () => {
    useFavoriteFilterStore.setState({ scopeAutoLoadKey: "bilibili:猫猫" });
    setQuery(
      makeScope({
        cooldownUntil: new Date(Date.now() + 5 * 60_000).toISOString(),
        lastError: "平台风控中",
      }),
    );
    render(
      <FavoritesList
        selectedFavoriteId={null}
        onSelectFavorite={vi.fn()}
        onOpenSources={vi.fn()}
      />,
    );
    expect(screen.getByTestId("favorites-scope-cooldown").textContent).toContain(
      "favorites.scope_cooldown",
    );
    expect(screen.queryByTestId("favorites-scope-load-button")).toBeNull();
    expect(screen.queryByTestId("favorites-scope-retry-button")).toBeNull();
    expect(screen.queryByTestId("favorites-scope-backfilling")).toBeNull();
    expect(mockState.loadMoreScope).not.toHaveBeenCalled();
  });

  it("缓存中断时展示本地化错误与重试按钮，点击可重试", async () => {
    setQuery(makeScope({ lastError: "登录状态已失效" }));
    render(
      <FavoritesList
        selectedFavoriteId={null}
        onSelectFavorite={vi.fn()}
        onOpenSources={vi.fn()}
      />,
    );
    const loader = screen.getByTestId("favorites-scope-loader");
    expect(loader.textContent).toContain("favorites.scope_error_login");
    const retry = screen.getByTestId("favorites-scope-retry-button");
    fireEvent.click(retry);
    await waitFor(() => {
      expect(mockState.loadMoreScope).toHaveBeenCalledTimes(1);
    });
  });

  it("子合集同步产生告警时展示本地化提示，不透传后端中文", async () => {
    useFavoriteFilterStore.setState({ scopeAutoLoadKey: "bilibili:猫猫" });
    setQuery(makeScope());
    mockState.loadMoreScope.mockResolvedValueOnce({
      scope: makeScope({ loaded: 40 }),
      added: 0,
      updated: 0,
      remaining: 5,
      warnings: ["合集「合集一」：平台接口失败"],
    });
    render(
      <FavoritesList
        selectedFavoriteId={null}
        onSelectFavorite={vi.fn()}
        onOpenSources={vi.fn()}
      />,
    );
    await waitFor(() => {
      expect(mockState.showToast).toHaveBeenCalledWith(
        "favorites.scope_partial_warning",
      );
    });
  });

  it("续拉失败返回 429 冷却时提示本地化冷却文案，不透传后端中文 message", async () => {
    useFavoriteFilterStore.setState({ scopeAutoLoadKey: "bilibili:猫猫" });
    setQuery(makeScope());
    mockState.loadMoreScope.mockRejectedValueOnce(
      new Error("收藏同步冷却中：平台风控冷却中，约 7 分钟后可重试"),
    );
    render(
      <FavoritesList
        selectedFavoriteId={null}
        onSelectFavorite={vi.fn()}
        onOpenSources={vi.fn()}
      />,
    );
    await waitFor(() => {
      expect(mockState.showToast).toHaveBeenCalledWith(
        expect.stringContaining("favorites.scope_cooldown"),
      );
    });
    const toastText = String(mockState.showToast.mock.calls[0]?.[0] ?? "");
    expect(toastText).toContain('"minutes":7');
    expect(toastText).not.toContain("平台风控冷却中");
  });

  it("筛选后本地为空但范围还有更多时，空态显示重试入口", async () => {
    setQuery(makeScope({ lastError: "范围不存在" }), []);
    render(
      <FavoritesList
        selectedFavoriteId={null}
        onSelectFavorite={vi.fn()}
        onOpenSources={vi.fn()}
      />,
    );
    expect(screen.getByTestId("favorites-empty")).toBeTruthy();
    expect(screen.getByTestId("favorites-empty").textContent).toContain(
      "favorites.scope_error_not_found",
    );
    const button = screen.getByTestId("favorites-scope-retry-button");
    fireEvent.click(button);
    await waitFor(() => expect(mockState.loadMoreScope).toHaveBeenCalledTimes(1));
  });

  it("空收藏夹正在后台缓存时显示缓存中状态", () => {
    setQuery(makeScope(), []);
    render(
      <FavoritesList
        selectedFavoriteId={null}
        onSelectFavorite={vi.fn()}
        onOpenSources={vi.fn()}
      />,
    );
    expect(screen.getByTestId("favorites-empty").textContent).toContain(
      "favorites.scope_backfilling",
    );
    expect(screen.queryByTestId("favorites-scope-retry-button")).toBeNull();
  });

  it("未登录来源的空态在「来源与登录」按钮下方显示早期阶段警告提示", () => {
    mockState.configured = false;
    setQuery(undefined, []);
    useFavoriteFilterStore.setState({
      source: null,
      folder: null,
      kind: null,
    });
    render(
      <FavoritesList
        selectedFavoriteId={null}
        onSelectFavorite={vi.fn()}
        onOpenSources={vi.fn()}
      />,
    );
    expect(screen.getByTestId("favorites-empty").textContent).toContain(
      "favorites.empty_login_title",
    );
    expect(screen.getByTestId("favorites-early-stage-hint").textContent).toContain(
      "favorites.early_stage_hint",
    );
  });

  it("同步进行中切换收藏夹不并发重复请求，结束后再拉新选中的收藏夹", async () => {
    useFavoriteFilterStore.setState({ scopeAutoLoadKey: "bilibili:猫猫" });
    let resolveLoad: (value: unknown) => void = () => {};
    mockState.loadMoreScope.mockReturnValueOnce(
      new Promise((resolve) => {
        resolveLoad = resolve;
      }),
    );
    setQuery(makeScope());
    const view = render(
      <FavoritesList
        selectedFavoriteId={null}
        onSelectFavorite={vi.fn()}
        onOpenSources={vi.fn()}
      />,
    );
    await waitFor(() => expect(mockState.loadMoreScope).toHaveBeenCalledTimes(1));
    expect(mockState.loadMoreScope).toHaveBeenLastCalledWith("101");

    setQuery(makeScope({ id: "202", folder: "F1", title: "F1" }));
    useFavoriteFilterStore.getState().setFolder({ source: "bilibili", folder: "F1" });
    view.rerender(
      <FavoritesList
        selectedFavoriteId={null}
        onSelectFavorite={vi.fn()}
        onOpenSources={vi.fn()}
      />,
    );
    await new Promise((resolve) => setTimeout(resolve, 20));
    expect(mockState.loadMoreScope).toHaveBeenCalledTimes(1);

    await act(async () => {
      resolveLoad({
        scope: makeScope({ loaded: 40 }),
        added: 20,
        updated: 0,
        remaining: 5,
      });
    });
    view.rerender(
      <FavoritesList
        selectedFavoriteId={null}
        onSelectFavorite={vi.fn()}
        onOpenSources={vi.fn()}
      />,
    );
    await waitFor(() => expect(mockState.loadMoreScope).toHaveBeenCalledTimes(2));
    expect(mockState.loadMoreScope).toHaveBeenLastCalledWith("202");
  });

  it("知乎赞同的子类型行显示范围已缓存条数而不是子类型本地条数配跨类型分母", () => {
    useFavoriteFilterStore.setState({
      source: "zhihu",
      folder: { source: "zhihu", folder: "赞同的回答" },
    });
    setQuery(
      makeScope({
        source: "zhihu",
        kind: "zhihu_voted",
        folder: "赞同",
        title: "赞同",
        loaded: 12,
        total: 40,
      }),
      makeItems(5).map((item) => ({ ...item, source: "zhihu" as const })),
    );
    render(
      <FavoritesList
        selectedFavoriteId={null}
        onSelectFavorite={vi.fn()}
        onOpenSources={vi.fn()}
      />,
    );
    const loader = screen.getByTestId("favorites-scope-loader");
    expect(loader.textContent).toContain("favorites.scope_loaded_count");
    expect(loader.textContent).toContain('"loaded":12');
    expect(loader.textContent).not.toContain("scope_progress");
  });

  it("未选具体收藏夹时提示后台自动补齐剩余收藏，不显示手动按钮", () => {
    useFavoriteFilterStore.setState({ folder: null, scopeAutoLoadKey: null });
    setQuery(makeScope());
    render(
      <FavoritesList
        selectedFavoriteId={null}
        onSelectFavorite={vi.fn()}
        onOpenSources={vi.fn()}
      />,
    );
    const hint = screen.getByTestId("favorites-scope-hint");
    expect(hint.textContent).toContain("favorites.scope_backfilling");
    expect(hint.textContent).toContain("favorites.scope_remaining_hint");
    expect(hint.textContent).toContain('"count":25');
    expect(screen.queryByTestId("favorites-scope-load-button")).toBeNull();
    expect(mockState.loadMoreScope).not.toHaveBeenCalled();
  });

  it("选中收藏夹且还有本地分页时顶部持续显示缓存进度而不是自动加载按钮", () => {
    const originalObserver = globalThis.IntersectionObserver;
    globalThis.IntersectionObserver = class {
      observe() {}
      disconnect() {}
      unobserve() {}
      takeRecords() {
        return [];
      }
      root = null;
      rootMargin = "";
      thresholds = [];
    } as unknown as typeof IntersectionObserver;
    try {
      useFavoriteFilterStore.setState({ scopeAutoLoadKey: null });
      mockState.hasNextPage = true;
      setQuery(makeScope());
      render(
        <FavoritesList
          selectedFavoriteId={null}
          onSelectFavorite={vi.fn()}
          onOpenSources={vi.fn()}
        />,
      );
      const banner = screen.getByTestId("favorites-scope-banner");
      expect(banner.textContent).toContain("favorites.scope_backfilling");
      expect(banner.textContent).toContain("favorites.scope_progress");
      expect(banner.textContent).toContain('"loaded":20');
      expect(banner.textContent).toContain('"total":45');
      expect(screen.queryByTestId("favorites-scope-loader")).toBeNull();
      expect(screen.queryByTestId("favorites-scope-load-button")).toBeNull();
    } finally {
      globalThis.IntersectionObserver = originalObserver;
    }
  });

  it("列表还有本地分页时也会在顶部显示后台缓存冷却进度", () => {
    const originalObserver = globalThis.IntersectionObserver;
    globalThis.IntersectionObserver = class {
      observe() {}
      disconnect() {}
      unobserve() {}
      takeRecords() {
        return [];
      }
      root = null;
      rootMargin = "";
      thresholds = [];
    } as unknown as typeof IntersectionObserver;
    try {
      useFavoriteFilterStore.setState({ folder: null, scopeAutoLoadKey: null });
      mockState.hasNextPage = true;
      setQuery(
        makeScope({
          loaded: 79,
          total: 239,
          lastError: "B站接口返回 HTTP 412",
          cooldownUntil: new Date(Date.now() + 600_000).toISOString(),
        }),
      );
      render(
        <FavoritesList
          selectedFavoriteId={null}
          onSelectFavorite={vi.fn()}
          onOpenSources={vi.fn()}
        />,
      );
      const banner = screen.getByTestId("favorites-scope-banner");
      expect(banner.textContent).toContain("favorites.scope_cooldown");
      expect(screen.queryByTestId("favorites-scope-hint")).toBeNull();
    } finally {
      globalThis.IntersectionObserver = originalObserver;
    }
  });

  it("未选具体收藏夹且所有范围都缓存失败时提示点开对应收藏夹重试", () => {
    useFavoriteFilterStore.setState({ folder: null, scopeAutoLoadKey: null });
    setQuery(makeScope({ lastError: "平台接口失败" }));
    render(
      <FavoritesList
        selectedFavoriteId={null}
        onSelectFavorite={vi.fn()}
        onOpenSources={vi.fn()}
      />,
    );
    const hint = screen.getByTestId("favorites-scope-hint");
    expect(hint.textContent).toContain("favorites.scope_backfill_failed_hint");
    expect(hint.textContent).not.toContain("favorites.scope_backfilling");
  });
});
function fireFavoriteTouch(
  type: "touchstart" | "touchmove" | "touchend",
  x: number,
  y: number,
): void {
  const touches =
    type === "touchend"
      ? []
      : ([{ clientX: x, clientY: y, identifier: 1 }] as unknown as Touch[]);
  fireEvent(
    document.body,
    new TouchEvent(type, { bubbles: true, cancelable: true, touches }),
  );
}

describe("FavoritesList 移动端下拉刷新", () => {
  it("已登录来源时下拉走同步收藏，再重拉列表；未登录来源时只 refetch 不弹登录框", async () => {
    setQuery(undefined);
    const onOpenSources = vi.fn();
    const first = render(
      <FavoritesList
        selectedFavoriteId={null}
        onSelectFavorite={vi.fn()}
        onOpenSources={onOpenSources}
        isMobile
      />,
    );
    const progress = screen.getByTestId("pull-refresh-progress");
    expect(progress.classList.contains("fixed")).toBe(true);
    expect(progress.style.top).toBe("");
    fireFavoriteTouch("touchstart", 100, 100);
    fireFavoriteTouch("touchmove", 100, 240);
    fireFavoriteTouch("touchend", 100, 240);
    await waitFor(() =>
      expect(mockState.syncMutateAsync).toHaveBeenCalledWith(undefined),
    );
    await waitFor(() => expect(mockState.refetch).toHaveBeenCalled());
    expect(onOpenSources).not.toHaveBeenCalled();
    first.unmount();

    mockState.refetch.mockClear();
    mockState.syncMutateAsync.mockClear();
    mockState.configured = false;
    render(
      <FavoritesList
        selectedFavoriteId={null}
        onSelectFavorite={vi.fn()}
        onOpenSources={onOpenSources}
        isMobile
      />,
    );
    fireFavoriteTouch("touchstart", 100, 100);
    fireFavoriteTouch("touchmove", 100, 240);
    fireFavoriteTouch("touchend", 100, 240);
    await waitFor(() => expect(mockState.refetch).toHaveBeenCalled());
    expect(mockState.syncMutateAsync).not.toHaveBeenCalled();
    expect(onOpenSources).not.toHaveBeenCalled();
  });

  it("桌面端与详情盖住（isActive=false）时不挂载下拉刷新", () => {
    setQuery(undefined);
    const desktop = render(
      <FavoritesList
        selectedFavoriteId={null}
        onSelectFavorite={vi.fn()}
        onOpenSources={vi.fn()}
      />,
    );
    expect(screen.queryByTestId("pull-refresh-progress")).toBeNull();
    desktop.unmount();

    render(
      <FavoritesList
        selectedFavoriteId={null}
        onSelectFavorite={vi.fn()}
        onOpenSources={vi.fn()}
        isMobile
        isActive={false}
      />,
    );
    expect(screen.queryByTestId("pull-refresh-progress")).toBeNull();
  });
});

describe("收藏视图不挂订阅图标角标", () => {
  it("收藏列表里不渲染 FeedIconBadges", async () => {
    setQuery(undefined, makeItems(6));
    render(
      <FavoritesList
        selectedFavoriteId={null}
        onSelectFavorite={vi.fn()}
        onOpenSources={vi.fn()}
      />,
    );
    await waitFor(() => {
      expect(document.querySelector('[data-slot="feed-icon-badges"]')).toBeNull();
    });
  });
});
