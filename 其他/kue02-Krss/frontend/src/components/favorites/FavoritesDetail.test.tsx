import { beforeEach, describe, expect, it, vi } from "vitest";
import { fireEvent, render, screen } from "@testing-library/react";
import type { FavoriteItem } from "@/types/favorites";

const aiMock = vi.hoisted(() => ({
  ai: undefined as unknown,
  isTranslating: false,
  isSummarizing: false,
  translateError: null as string | null,
  summaryError: null as string | null,
  translate: vi.fn(),
  summarize: vi.fn(),
}));

const item: FavoriteItem = {
  id: "1",
  source: "bilibili",
  sourceItemId: "s-1",
  title: "原文标题",
  url: "https://example.com/1",
  author: "作者",
  kind: "other",
  kindSource: "auto",
  savedAt: new Date().toISOString(),
  summary: "原文摘要",
};

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string) => key,
  }),
}));

vi.mock("@/stores/toast-store", () => ({
  showToast: vi.fn(),
}));

vi.mock("@/hooks/useUISettings", () => ({
  useUISettingKey: () => false,
}));

vi.mock("@/hooks/useFavorites", () => ({
  useFavorite: () => ({ data: item, isLoading: false, isError: false }),
  useFavoriteAI: () => aiMock,
  useRemoveFavorite: () => ({ mutateAsync: vi.fn(), isPending: false }),
  useUpdateFavoriteKind: () => ({ mutateAsync: vi.fn(), isPending: false }),
}));

vi.mock("./FavoriteViews", () => ({
  FavoriteVideoView: () => <div data-testid="stub-view">video</div>,
  FavoritePodcastView: () => <div data-testid="stub-view">podcast</div>,
  FavoriteArticleView: () => <div data-testid="stub-view">article</div>,
  FavoriteOtherView: () => <div data-testid="stub-view">other</div>,
}));

vi.mock("@/components/entry-content/BackToTopButton", () => ({
  BackToTopButton: () => null,
}));

vi.mock("@/components/entry-content/AiSummaryBox", () => ({
  AiSummaryBox: ({
    content,
    isLoading,
    error,
    onRegenerate,
  }: {
    content: string | null;
    isLoading?: boolean;
    error?: string | null;
    onRegenerate?: () => void;
  }) => (
    <div data-testid="ai-summary">
      {error ?? content}
      {isLoading ? "loading" : null}
      <button data-testid="regenerate" onClick={onRegenerate}>
        regenerate
      </button>
    </div>
  ),
}));

import { FavoritesDetail } from "./FavoritesDetail";
import { TooltipProvider } from "@/components/ui/tooltip";

function renderDetail() {
  return render(
    <TooltipProvider>
      <FavoritesDetail favoriteId="1" onClose={() => {}} />
    </TooltipProvider>,
  );
}

describe("FavoritesDetail · 收藏级翻译 / 总结", () => {
  beforeEach(() => {
    aiMock.ai = undefined;
    aiMock.isTranslating = false;
    aiMock.isSummarizing = false;
    aiMock.translateError = null;
    aiMock.summaryError = null;
    aiMock.translate.mockClear();
    aiMock.summarize.mockClear();
  });

  it("点击翻译按钮触发 translate(false)，未生成译文前不调用翻译", () => {
    renderDetail();
    const translateButton = screen.getByRole("button", { name: "favorites.translate" });
    fireEvent.click(translateButton);
    expect(aiMock.translate).toHaveBeenCalledWith(false, expect.objectContaining({
      onSuccess: expect.any(Function),
      onError: expect.any(Function),
    }));
  });

  it("已有译文时再次点击翻译按钮切换原文 / 译文，不再触发生成", () => {
    aiMock.ai = { translatedTitle: "译文标题" };
    const { rerender } = renderDetail();
    rerender(
      <TooltipProvider>
        <FavoritesDetail favoriteId="1" onClose={() => {}} />
      </TooltipProvider>,
    );
    // 首次按钮为「显示译文」（当前展示原文）
    fireEvent.click(screen.getByRole("button", { name: "favorites.show_translation" }));
    expect(aiMock.translate).not.toHaveBeenCalled();
    rerender(
      <TooltipProvider>
        <FavoritesDetail favoriteId="1" onClose={() => {}} />
      </TooltipProvider>,
    );
    fireEvent.click(screen.getByRole("button", { name: "favorites.view_original" }));
    expect(aiMock.translate).not.toHaveBeenCalled();
  });

  it("点击总结按钮触发 summarize(false)；缓存有摘要时渲染摘要框，重新生成走 summarize(true)", () => {
    aiMock.ai = { summary: "一句话摘要" };
    renderDetail();
    fireEvent.click(screen.getByRole("button", { name: "favorites.summarize" }));
    expect(aiMock.summarize).toHaveBeenCalledWith(false, expect.objectContaining({
      onError: expect.any(Function),
    }));
    expect(screen.getByTestId("ai-summary").textContent).toContain("一句话摘要");
    fireEvent.click(screen.getByTestId("regenerate"));
    expect(aiMock.summarize).toHaveBeenCalledWith(true);
  });
});
