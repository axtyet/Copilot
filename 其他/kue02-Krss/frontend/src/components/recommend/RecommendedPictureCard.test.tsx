import { fireEvent, render } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import type { Entry, Feed } from "@/types/api";

const readDecisionState = vi.hoisted(() => ({ recommended: "clickOnly" }));

vi.mock("@/hooks/useReadDecisionSetting", () => ({
  useReadDecisionSetting: () => ({
    getDecision: (view: string) =>
      view === "recommended" ? readDecisionState.recommended : "clickOnly",
  }),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key, i18n: { language: "zh-CN" } }),
}));

vi.mock("@/lib/use-authed-image", () => ({
  useAuthedImageUrl: (src?: string) => src,
}));

vi.mock("@/lib/image-proxy", () => ({
  getProxiedImageUrl: (url: string) => url,
  toAbsoluteUrl: (url: string) => url,
}));

vi.mock("@/lib/date-utils", () => ({
  formatRelativeTime: () => "1 天前",
}));

vi.mock("@/hooks/useIsR18", () => ({ useIsR18: () => false }));
vi.mock("@/components/entry-list/entry-source-jump", () => ({
  useEntrySourceJump: () => ({ sourceProps: {} }),
}));
vi.mock("@/hooks/useFeedMenuActions", () => ({
  useFeedMenuActions: () => ({ folders: [] }),
}));
vi.mock("@/hooks/useMobileLongPress", () => ({
  useMobileLongPress: () => ({ touchHandlers: {}, consumeClick: () => false }),
}));
vi.mock("@/hooks/useAISettings", () => ({
  useAISettings: () => ({ data: { summaryLanguage: "zh-CN" } }),
}));
vi.mock("@/hooks/useEntries", () => ({
  useSetInterested: () => ({ mutate: vi.fn() }),
  useSetNotInterested: () => ({ mutate: vi.fn() }),
}));
vi.mock("@/stores/translation-store", () => ({
  useTranslationStore: (selector: (state: { getTranslation: () => undefined }) => unknown) =>
    selector({ getTranslation: () => undefined }),
}));
vi.mock("@/components/entry-list/EntryListItem", () => ({
  EntryContextMenuContent: () => null,
}));

import { RecommendedPictureCard } from "./RecommendedPictureCard";
import { useEntryBriefStore } from "@/stores/entry-brief-store";
import { useLightboxStore } from "@/stores/lightbox-store";

const entry = {
  id: "pic-1",
  feedId: "pic-feed",
  title: "推荐图片",
  content: "",
  thumbnailUrl: "https://example.com/pic.jpg",
  url: "https://example.com/post",
  read: false,
  starred: false,
  muted: false,
  createdAt: "2026-01-01T00:00:00Z",
  updatedAt: "2026-01-01T00:00:00Z",
  reasons: [{ type: "interest", label: "符合画像", impact: "positive" }],
} as unknown as Entry;

const feed = {
  id: "pic-feed",
  title: "图片订阅",
  type: "picture",
} as unknown as Feed;

describe("RecommendedPictureCard · 类型标签/画像行/一句话摘要", () => {
  beforeEach(() => {
    readDecisionState.recommended = "clickOnly";
    useEntryBriefStore.setState({
      language: "zh-CN",
      featureEnabled: true,
      items: { "pic-1": { brief: "图片里是一张关键图表", status: "ready" } },
      pending: {},
    });
  });

  it("类型标签与理由同一行，一句话摘要正常显示", () => {
    const { container } = render(
      <RecommendedPictureCard entry={entry} feed={feed} onSelect={() => undefined} />,
    );
    const badge = container.querySelector('[data-content-type-badge="picture"]');
    const chips = container.querySelector('[data-testid="entry-reason-chips"]');
    expect(badge).not.toBeNull();
    expect(chips).not.toBeNull();
    expect(badge!.parentElement).toBe(chips!.parentElement);
    expect(badge!.parentElement!.className).toContain("flex-wrap");
    expect(container.querySelector("[data-entry-brief]")?.textContent).toContain(
      "图片里是一张关键图表",
    );
  });

  it("卡片为透明悬浮样式：默认无描边 / 无底色，悬浮显底色，选中保留主色描边", () => {
    const { container, rerender } = render(
      <RecommendedPictureCard entry={entry} feed={feed} onSelect={() => undefined} />,
    );
    const card = container.querySelector('[data-testid="recommend-picture-card"]')!;
    expect(card.className).toContain("border-transparent");
    expect(card.className).toContain("bg-transparent");
    expect(card.className).toContain("hover:bg-item-hover");
    expect(card.className).not.toContain("bg-card");

    rerender(
      <RecommendedPictureCard
        entry={entry}
        feed={feed}
        isSelected
        onSelect={() => undefined}
      />,
    );
    const selected = container.querySelector('[data-testid="recommend-picture-card"]')!;
    expect(selected.className).toContain("border-primary/40");
    expect(selected.className).not.toContain("border-transparent");
  });

  it("移动端图片与图下说明同样居中（不再左对齐），与桌面一致", () => {
    const { container, rerender } = render(
      <RecommendedPictureCard
        entry={entry}
        feed={feed}
        isMobile
        onSelect={() => undefined}
      />,
    );
    const mobilePrint = container.querySelector(
      '[data-testid="recommend-picture-print"]',
    )!;
    expect(mobilePrint.className).toContain("justify-center");
    expect(mobilePrint.className).not.toContain("justify-start");
    const mobileCaption = container.querySelector(
      '[data-testid="recommend-picture-caption"]',
    )!;
    expect(mobileCaption.className).toContain("mx-auto");
    expect(mobileCaption.className).not.toContain("mr-auto");

    rerender(
      <RecommendedPictureCard entry={entry} feed={feed} onSelect={() => undefined} />,
    );
    const desktopPrint = container.querySelector(
      '[data-testid="recommend-picture-print"]',
    )!;
    expect(desktopPrint.className).toContain("justify-center");
    expect(
      container.querySelector('[data-testid="recommend-picture-caption"]')!.className,
    ).toContain("mx-auto");
  });

  it("推荐视图选跟随所属视图：打开灯箱按图片视图的已读判定解析", () => {
    const prevOpen = useLightboxStore.getState().open;
    try {
      readDecisionState.recommended = "followEntryView";
      const followOpen = vi.fn();
      useLightboxStore.setState({ open: followOpen });
      const followRender = render(
        <RecommendedPictureCard entry={entry} feed={feed} onSelect={() => undefined} />,
      );
      fireEvent.click(followRender.getByTestId("recommend-picture-print"));
      expect(followOpen).toHaveBeenCalledWith(
        entry,
        feed,
        expect.any(Array),
        0,
        undefined,
        "picture",
      );
      followRender.unmount();

      readDecisionState.recommended = "clickOnly";
      const ownOpen = vi.fn();
      useLightboxStore.setState({ open: ownOpen });
      const ownRender = render(
        <RecommendedPictureCard entry={entry} feed={feed} onSelect={() => undefined} />,
      );
      fireEvent.click(ownRender.getByTestId("recommend-picture-print"));
      expect(ownOpen).toHaveBeenCalledWith(
        entry,
        feed,
        expect.any(Array),
        0,
        undefined,
        "recommended",
      );
      ownRender.unmount();
    } finally {
      useLightboxStore.setState({ open: prevOpen });
    }
  });
});
