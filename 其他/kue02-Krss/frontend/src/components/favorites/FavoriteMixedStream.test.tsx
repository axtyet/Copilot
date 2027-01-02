import { beforeEach, describe, expect, it, vi } from "vitest";
import { fireEvent, render, screen } from "@testing-library/react";
import type { FavoriteItem, FavoriteKind } from "@/types/favorites";
import { FavoriteMixedStream } from "./FavoriteMixedStream";

const aiState = vi.hoisted(() => ({ data: undefined as unknown }));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string) => key,
  }),
}));

vi.mock("@/hooks/useFavorites", () => ({
  useFavoriteItemAI: () => aiState.data,
}));

function makeItem(id: string, kind: FavoriteKind, extra?: Partial<FavoriteItem>): FavoriteItem {
  return {
    id,
    source: "bilibili",
    sourceItemId: `s-${id}`,
    title: `title-${id}`,
    url: `https://example.com/${id}`,
    author: `author-${id}`,
    kind,
    kindSource: "auto",
    savedAt: new Date().toISOString(),
    ...extra,
  };
}

describe("FavoriteMixedStream · 混合布局", () => {
  it("按 kind 渲染每张卡片（data-kind），点卡片回调 onSelectFavorite", () => {
    const items = [
      makeItem("1", "video", { coverUrl: "https://img/1.jpg" }),
      makeItem("2", "picture", { coverUrl: "https://img/2.jpg" }),
      makeItem("3", "article", { summary: "摘要", coverUrl: "https://img/3.jpg" }),
      makeItem("4", "podcast"),
      makeItem("5", "social", { summary: "纯文本正文" }),
      makeItem("6", "notification"),
      makeItem("7", "other"),
    ];
    const onSelectFavorite = vi.fn();
    render(
      <FavoriteMixedStream
        items={items}
        selectedFavoriteId={null}
        onSelectFavorite={onSelectFavorite}
      />,
    );

    const cards = screen.getAllByTestId("favorite-mixed-card");
    expect(cards).toHaveLength(7);
    expect(cards.map((el) => el.getAttribute("data-kind"))).toEqual([
      "video",
      "picture",
      "article",
      "podcast",
      "social",
      "notification",
      "other",
    ]);

    fireEvent.click(cards[1]!);
    expect(onSelectFavorite).toHaveBeenCalledWith("2");
  });

  it("协议与平台标签渲染在标题、简介之后的最底部，版本号带项目图标", () => {
    const items = [
      makeItem("1", "other", {
        title: "repo/demo",
        summary: "项目简介",
        coverUrl: "https://avatars.githubusercontent.com/u/42?v=4",
        stats: {
          language: "Rust",
          hasStars: true,
          stars: 12,
          license: "MIT",
          updatedAt: "2026-12-30T10:00:00Z",
          latestRelease: "v1.2.3",
          latestReleaseUrl: "https://github.com/repo/demo/releases/tag/v1.2.3",
          platforms: ["macos", "linux"],
        },
      }),
    ];
    const { container } = render(
      <FavoriteMixedStream
        items={items}
        selectedFavoriteId={null}
        onSelectFavorite={vi.fn()}
      />,
    );
    const summary = screen.getByText("项目简介");
    const tags = container.querySelector('[data-license="MIT"]')!.parentElement!;
    expect(
      summary.compareDocumentPosition(tags) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    const updated = screen.getByText(/favorites.stats_updated/);
    const link = screen.getByRole("link", { name: "v1.2.3" });
    expect(
      updated.compareDocumentPosition(link) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    const title = screen.getByText("repo/demo");
    const icon = container.querySelector("[data-repo-icon]");
    expect(icon?.tagName).toBe("IMG");
    expect(icon?.getAttribute("src")).toBe(
      "https://avatars.githubusercontent.com/u/42?v=4",
    );
    expect(
      icon!.compareDocumentPosition(title) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(link.querySelector("[data-repo-icon]")).toBeNull();
  });

  it("选中项带 data-selected 标记", () => {
    const items = [makeItem("1", "article"), makeItem("2", "article")];
    render(
      <FavoriteMixedStream
        items={items}
        selectedFavoriteId="2"
        onSelectFavorite={vi.fn()}
      />,
    );
    const cards = screen.getAllByTestId("favorite-mixed-card");
    expect(cards[0]!.getAttribute("data-selected")).toBeNull();
    expect(cards[1]!.getAttribute("data-selected")).toBe("true");
  });
});

describe("FavoriteMixedStream · 列表自动翻译", () => {
  beforeEach(() => {
    aiState.data = undefined;
  });

  it("autoTranslate 开启且缓存有译文时，卡片显示译文标题与摘要", () => {
    aiState.data = { translatedTitle: "译文标题", translatedSummary: "译文摘要" };
    const items = [makeItem("1", "article", { summary: "原文摘要" })];
    render(
      <FavoriteMixedStream
        items={items}
        selectedFavoriteId={null}
        onSelectFavorite={vi.fn()}
        autoTranslate
      />,
    );
    expect(screen.getByText("译文标题")).toBeTruthy();
    expect(screen.getByText("译文摘要")).toBeTruthy();
    expect(screen.queryByText("原文摘要")).toBeNull();
  });

  it("无译文缓存时静默回退原文标题与摘要", () => {
    const items = [makeItem("1", "article", { summary: "原文摘要" })];
    render(
      <FavoriteMixedStream
        items={items}
        selectedFavoriteId={null}
        onSelectFavorite={vi.fn()}
        autoTranslate
      />,
    );
    expect(screen.getByText("title-1")).toBeTruthy();
    expect(screen.getByText("原文摘要")).toBeTruthy();
  });
});
