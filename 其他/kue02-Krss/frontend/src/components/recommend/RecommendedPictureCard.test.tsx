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
  publishedAt: "2026-01-01T00:00:00Z",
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
    // 顶行两组：标签与理由都在左组 [data-entry-source-main]（移动端标签在订阅名后、只留图标）
    expect(badge!.parentElement).toBe(
      container.querySelector("[data-entry-source-main]"),
    );
    expect(chips!.parentElement).toBe(
      container.querySelector("[data-entry-source-main]"),
    );
    expect(chips!.parentElement!.className).toContain("flex-wrap");
    expect(container.querySelector("[data-entry-brief]")?.textContent).toContain(
      "图片里是一张关键图表",
    );
  });

  it("头像左列外壳：顶行只有订阅名与时间，相纸与说明全部排在头像右侧，头像下方不留内容", () => {
    const { container } = render(
      <RecommendedPictureCard entry={entry} feed={feed} onSelect={() => undefined} />,
    );
    const root = container.querySelector('[data-testid="recommend-picture-card"]')!;
    expect(root.className).toContain("flex-row");
    const avatarCol = root.querySelector("[data-entry-avatar-col]");
    const contentCol = root.querySelector("[data-entry-content-col]");
    expect(avatarCol).not.toBeNull();
    expect(contentCol).not.toBeNull();
    // 头像列：只有 20px 图标（无任何文字 / 内容）
    expect(avatarCol!.textContent?.trim() ?? "").toBe("");
    expect(avatarCol!.querySelector("img, svg")).not.toBeNull();
    expect(avatarCol!.querySelector('[data-testid="recommend-picture-print"]')).toBeNull();
    // 顶行：订阅名 + 相对时间（日期）
    const sourceRow = contentCol!.querySelector("[data-entry-source-row]")!;
    expect(sourceRow.textContent).toContain("图片订阅");
    expect(sourceRow.querySelector("[data-entry-time]")?.textContent).toBe("1 天前");
    // 相纸、标题、类型徽标与理由都在内容列（头像右侧）
    expect(
      contentCol!.querySelector('[data-testid="recommend-picture-print"]'),
    ).not.toBeNull();
    expect(
      contentCol!.querySelector('[data-testid="recommend-picture-title"]')?.textContent,
    ).toBe("推荐图片");
    // 类型徽标 / 理由 / 反馈在顶行（时间之前），内容区不再重复
    const badge = sourceRow.querySelector('[data-content-type-badge="picture"]');
    const feedback = sourceRow.querySelector('[data-testid="entry-feedback-actions"]');
    const time = sourceRow.querySelector("[data-entry-time]");
    expect(badge).not.toBeNull();
    expect(feedback).not.toBeNull();
    // 移动端分组：左组 = 订阅名 + 标签图标，右组 = 只有反馈 + 时间（桌面与移动端一致贴右、时间最右）
    const main = sourceRow.querySelector("[data-entry-source-main]")!;
    const meta = sourceRow.querySelector("[data-entry-source-meta]")!;
    expect(meta.className).toContain("ml-auto");
    expect(meta.className).not.toContain("sm:contents");
    expect(main.contains(badge!)).toBe(true);
    expect(main.contains(feedback!)).toBe(false);
    expect(meta.contains(badge!)).toBe(false);
    expect(meta.contains(feedback!)).toBe(true);
    expect(meta.contains(time!)).toBe(true);
    expect(
      feedback!.compareDocumentPosition(time!) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    // 桌面端与移动端同构：不再用 sm:order-* 拼桌面顺序，反馈在右组、时间左边，时间不再单独 sm:ml-auto
    expect(main.className).not.toContain("sm:contents");
    expect(feedback!.className).not.toMatch(/sm:order-/);
    expect(time!.className).not.toContain("sm:ml-auto");
    // 一句话摘要在订阅名下面（相纸 / 标题之前），标题在图片下面
    const brief = contentCol!.querySelector("[data-entry-brief]")!;
    const title = contentCol!.querySelector('[data-testid="recommend-picture-title"]')!;
    const print = contentCol!.querySelector('[data-testid="recommend-picture-print"]')!;
    expect(brief).not.toBeNull();
    expect(brief.textContent).toContain("图片里是一张关键图表");
    expect(
      sourceRow.compareDocumentPosition(brief) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(
      brief.compareDocumentPosition(print) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(
      print.compareDocumentPosition(title) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(contentCol!.querySelectorAll("[data-entry-brief]")).toHaveLength(1);
    expect(badge!.getAttribute("aria-label")).not.toBeNull();
    expect(badge!.querySelector("span")!.className).toContain("hidden");
    expect(contentCol!.querySelectorAll('[data-content-type-badge="picture"]')).toHaveLength(1);
    expect(contentCol!.querySelectorAll('[data-testid="entry-feedback-actions"]')).toHaveLength(1);
    // 说明行不再重复源名 / 时间（已上移到顶行）
    const caption = contentCol!.querySelector('[data-testid="recommend-picture-caption"]')!;
    expect(caption.textContent).not.toContain("图片订阅");
  });

  it("卡片为透明悬浮样式：默认无描边 / 无底色，悬浮显底色，选中底色加深（与文章卡 avatarAside 同套）", () => {
    const { container, rerender } = render(
      <RecommendedPictureCard entry={entry} feed={feed} onSelect={() => undefined} />,
    );
    const card = container.querySelector('[data-testid="recommend-picture-card"]')!;
    expect(card.className).toContain("bg-transparent");
    expect(card.className).toContain("hover:bg-item-hover/50");
    expect(card.className).toContain("sm:hover:bg-item-hover");
    expect(card.className).not.toContain("bg-card");
    expect(card.className).toContain("border-b border-border/45");

    rerender(
      <RecommendedPictureCard
        entry={entry}
        feed={feed}
        isSelected
        onSelect={() => undefined}
      />,
    );
    const selected = container.querySelector('[data-testid="recommend-picture-card"]')!;
    expect(selected.className).toContain("bg-item-hover/60");
    expect(selected.className).toContain("sm:border-border/60");
  });

  it("图片区域居中显示、标题在图片下面并与图片同宽水平居中：限宽桌面 360、移动 240", () => {
    const { container, rerender } = render(
      <RecommendedPictureCard entry={entry} feed={feed} onSelect={() => undefined} />,
    );
    const brief = container.querySelector("[data-entry-brief]")!;
    const desktopPrint = container.querySelector(
      '[data-testid="recommend-picture-print"]',
    ) as HTMLElement;
    const desktopTitle = container.querySelector(
      '[data-testid="recommend-picture-title"]',
    )!;
    expect(
      brief.compareDocumentPosition(desktopPrint) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(
      desktopPrint.compareDocumentPosition(desktopTitle) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    const desktopBody = container.querySelector(
      '[data-testid="recommend-picture-body"]',
    ) as HTMLElement;
    expect(desktopBody.style.maxWidth).toBe("");
    const desktopCenter = container.querySelector(
      '[data-testid="recommend-picture-print-center"]',
    )!;
    expect(desktopCenter.className).toContain("flex");
    expect(desktopCenter.className).toContain("justify-center");
    expect(desktopPrint.style.maxWidth).toBe("360px");
    expect(desktopPrint.className).toContain("w-full");
    expect(desktopPrint.firstElementChild!.className).toContain("mx-auto");
    const desktopCaption = container.querySelector(
      '[data-testid="recommend-picture-caption"]',
    ) as HTMLElement;
    expect(desktopCaption.style.maxWidth).toBe("360px");
    expect(desktopCaption.className).toContain("mx-auto");
    expect(desktopCaption.className).toContain("text-center");
    expect(desktopTitle.className).toContain("text-center");
    expect(
      desktopPrint.compareDocumentPosition(desktopCaption) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();

    rerender(
      <RecommendedPictureCard
        entry={entry}
        feed={feed}
        isMobile
        onSelect={() => undefined}
      />,
    );
    const mobilePrint = container.querySelector(
      '[data-testid="recommend-picture-print"]',
    ) as HTMLElement;
    expect(mobilePrint.style.maxWidth).toBe("240px");
    const mobileCaption = container.querySelector(
      '[data-testid="recommend-picture-caption"]',
    ) as HTMLElement;
    expect(mobileCaption.style.maxWidth).toBe("240px");
    expect(
      container.querySelector('[data-testid="recommend-picture-print-center"]')!.className,
    ).toContain("justify-center");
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
