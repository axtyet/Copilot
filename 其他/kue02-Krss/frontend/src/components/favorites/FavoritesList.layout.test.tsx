import { beforeEach, describe, expect, it, vi } from "vitest";
import { render, screen } from "@testing-library/react";
import type { FavoriteItem } from "@/types/favorites";

const mockState = vi.hoisted(() => ({
  data: null as unknown,
  layout: "list" as "list" | "mixed",
  hasNextPage: false,
  fetchNextPage: vi.fn(async () => {}),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string, params?: Record<string, unknown>) =>
      params ? `${key}:${JSON.stringify(params)}` : key,
  }),
}));

vi.mock("@/stores/toast-store", () => ({
  showToast: vi.fn(),
}));

vi.mock("@/hooks/useUISettings", () => ({
  useUISettingKey: (key: string) =>
    key === "favoritesLayout" ? mockState.layout : undefined,
  useUISettingActions: () => ({}),
  setUISetting: vi.fn(),
  resolvePictureLayout: (v: unknown) => (v === "hover" ? "hover" : "grid"),
  resolveExperimentalLayoutVisibility: () => ({
    articleRows: false,
    pictureHover: false,
  }),
}));

// 触发按钮依赖浮层 store 与大量设置项，这里只关心列表渲染，直接置空。
vi.mock("@/components/entry-list/EntryViewOptions", () => ({
  EntryViewOptions: () => null,
}));

vi.mock("@/hooks/useFavorites", () => ({
  useFavorites: () => ({
    data: mockState.data,
    isLoading: false,
    isError: false,
    error: null,
    refetch: vi.fn(async () => {}),
    fetchNextPage: mockState.fetchNextPage,
    hasNextPage: mockState.hasNextPage,
    isFetchingNextPage: false,
  }),
  useFavoriteStatus: () => ({ data: { sources: [] } }),
  useFavoriteItemAI: () => undefined,
  useLoadMoreFavoriteScope: () => ({ mutateAsync: vi.fn(), isPending: false }),
  useSyncFavorites: () => ({
    mutate: vi.fn(),
    mutateAsync: vi.fn(async () => {}),
    isPending: false,
  }),
}));

vi.mock("@/hooks/useAISettings", () => ({
  useAISettings: () => ({ data: undefined }),
}));

import { FavoritesList } from "./FavoritesList";

function makeItem(id: string): FavoriteItem {
  return {
    id,
    source: "bilibili",
    sourceItemId: `s-${id}`,
    title: `title-${id}`,
    url: `https://example.com/${id}`,
    author: `author-${id}`,
    kind: "article",
    kindSource: "auto",
    savedAt: new Date().toISOString(),
    summary: "摘要",
  };
}

function setItems(items: FavoriteItem[]) {
  mockState.data = {
    pages: [
      {
        items,
        total: items.length,
        counts: {},
        kindCounts: {},
        folders: [],
        scopes: [],
      },
    ],
  };
}

describe("FavoritesList · 收藏布局", () => {
  beforeEach(() => {
    vi.stubGlobal(
      "IntersectionObserver",
      class {
        observe() {}
        unobserve() {}
        disconnect() {}
        takeRecords() {
          return [];
        }
      },
    );
    mockState.layout = "list";
    mockState.hasNextPage = false;
    mockState.fetchNextPage.mockClear();
    setItems([makeItem("1"), makeItem("2")]);
  });

  it("默认 list：渲染现有收藏列表（favorite-card），不渲染混合流", () => {
    render(
      <FavoritesList
        selectedFavoriteId={null}
        onSelectFavorite={vi.fn()}
        onOpenSources={vi.fn()}
      />,
    );
    expect(screen.getAllByTestId("favorite-card")).toHaveLength(2);
    expect(screen.queryByTestId("favorite-mixed-stream")).toBeNull();
  });

  it("favoritesLayout=mixed：渲染混合流（favorite-mixed-card），不渲染列表", () => {
    mockState.layout = "mixed";
    render(
      <FavoritesList
        selectedFavoriteId={null}
        onSelectFavorite={vi.fn()}
        onOpenSources={vi.fn()}
      />,
    );
    expect(screen.getByTestId("favorite-mixed-stream")).toBeTruthy();
    expect(screen.getAllByTestId("favorite-mixed-card")).toHaveLength(2);
    expect(screen.queryByTestId("favorite-card")).toBeNull();
  });

  it("favoritesLayout=mixed 空收藏：仍走既有空态，不渲染混合流", () => {
    mockState.layout = "mixed";
    setItems([]);
    render(
      <FavoritesList
        selectedFavoriteId={null}
        onSelectFavorite={vi.fn()}
        onOpenSources={vi.fn()}
      />,
    );
    expect(screen.getByTestId("favorites-empty")).toBeTruthy();
    expect(screen.queryByTestId("favorite-mixed-stream")).toBeNull();
  });

  it("favoritesLayout=mixed 加载更多：底部按钮与列表态共用，点击调用 fetchNextPage", () => {
    mockState.layout = "mixed";
    mockState.hasNextPage = true;
    render(
      <FavoritesList
        selectedFavoriteId={null}
        onSelectFavorite={vi.fn()}
        onOpenSources={vi.fn()}
      />,
    );
    expect(screen.getByTestId("favorite-mixed-stream")).toBeTruthy();
    const loadMore = screen.getByRole("button", { name: "favorites.load_more" });
    loadMore.click();
    expect(mockState.fetchNextPage).toHaveBeenCalledTimes(1);
  });
});
