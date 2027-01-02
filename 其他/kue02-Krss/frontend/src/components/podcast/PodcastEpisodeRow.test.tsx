import { render } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import type { Entry, Feed } from "@/types/api";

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

vi.mock("@/lib/server-url", () => ({
  apiUrl: (path: string) => path,
}));

vi.mock("@/lib/date-utils", () => ({
  formatRelativeTime: () => "2 天前",
}));

vi.mock("@/components/ui/feed-icon", () => ({
  FeedIcon: () => <span data-testid="feed-icon" />,
}));

vi.mock("@/plugins/entry-card-decorations", () => ({
  useEntryCardDecoration: () => "clear",
  getEntryCardDecorationState: () => "clear",
  invalidateEntryCardDecorations: vi.fn(),
  resetEntryCardDecorations: vi.fn(),
}));

vi.mock("@/hooks/useFeedMenuActions", () => ({
  useFeedMenuActions: () => ({ folders: [] }),
}));

vi.mock("@/hooks/useMobileLongPress", () => ({
  useMobileLongPress: () => ({ touchHandlers: {}, consumeClick: () => false }),
}));

vi.mock("@/components/entry-list/EntryListItem", () => ({
  EntryContextMenuContent: () => null,
}));

vi.mock("@/hooks/useEntries", () => ({
  useSetInterested: () => ({ mutate: vi.fn() }),
  useSetNotInterested: () => ({ mutate: vi.fn() }),
}));

import { PodcastEpisodeRow } from "./PodcastEpisodeRow";
import { useEntryBriefStore } from "@/stores/entry-brief-store";

function makeEntry(overrides: Partial<Entry> = {}): Entry {
  return {
    id: "pod-1",
    feedId: "20",
    title: "一期播客",
    url: "https://example.com/episode",
    content: "",
    thumbnailUrl: "https://example.com/cover.jpg",
    read: false,
    starred: false,
    muted: false,
    createdAt: "2026-01-01T00:00:00Z",
    updatedAt: "2026-01-01T00:00:00Z",
    ...overrides,
  } as Entry;
}

const feed = { id: "20", title: "测试播客", type: "podcast" } as unknown as Feed;

describe("PodcastEpisodeRow · 透明悬浮与推荐视图标签/摘要", () => {
  beforeEach(() => {
    useEntryBriefStore.setState({
      language: "zh-CN",
      featureEnabled: false,
      items: {},
      pending: {},
    });
  });

  it("始终为透明悬浮样式（不再有对比开关），不带常驻投影", () => {
    const { container } = render(
      <PodcastEpisodeRow entry={makeEntry()} feed={feed} onOpen={() => undefined} />,
    );
    // 原生播客视图不强制显示视图标记：无同步/图标/插件徽标时角标摞为 0 层
    const nativeBadges = container.querySelector('[data-slot="feed-icon-badges"]');
    expect(nativeBadges).not.toBeNull();
    expect(nativeBadges?.getAttribute("data-badge-count")).toBe("0");
    expect(container.querySelector('[data-badge-key="view"]')).toBeNull();
    const root =
      container.querySelector<HTMLElement>('[data-testid="podcast-episode-row"]')!;
    expect(root.className).toContain("border-transparent");
    expect(root.className).toContain("bg-transparent");
    expect(root.className).toContain("hover:bg-item-hover");
    expect(root.className).not.toContain("hover:shadow-nf");
    expect(root.className).not.toContain("bg-card");
  });

  it("推荐视图：类型标签与画像理由同一行，一句话摘要渲染", () => {
    useEntryBriefStore.setState({
      language: "zh-CN",
      featureEnabled: true,
      items: {
        "pod-rec": { brief: "这期播客的核心一句话", status: "ready" },
      },
      pending: {},
    });
    const { container } = render(
      <PodcastEpisodeRow
        entry={makeEntry({
          id: "pod-rec",
          reasons: [{ type: "interest", label: "符合画像", impact: "positive" }],
        })}
        feed={feed}
        onOpen={() => undefined}
        showContentTypeBadge
      />,
    );
    // 默认 both：视图标签收进头像角标摞，名称旁的文字药丸隐藏
    expect(container.querySelector('[data-content-type-badge="podcast"]')).toBeNull();
    const badges = container.querySelector('[data-slot="feed-icon-badges"]');
    expect(badges).not.toBeNull();
    expect(Number(badges?.getAttribute("data-badge-count"))).toBeGreaterThanOrEqual(1);
    expect(badges?.querySelector('[data-badge-key="view"]')).not.toBeNull();
    const chips = container.querySelector('[data-testid="entry-reason-chips"]');
    expect(chips).not.toBeNull();
    expect(chips!.parentElement!.className).toContain("flex-wrap");
    expect(container.querySelector("[data-entry-brief]")?.textContent).toContain(
      "这期播客的核心一句话",
    );
  });

  it("推荐视图头像左列（avatarAside）：顶行=订阅名+日期，封面/标题/播放操作都在头像右侧；原生视图不传时维持原样", () => {
    useEntryBriefStore.setState({
      language: "zh-CN",
      featureEnabled: true,
      items: { "pod-aside": { brief: "播客的一句话在订阅名下面", status: "ready" } },
      pending: {},
    });
    const onPlay = vi.fn();
    const { container, unmount } = render(
      <PodcastEpisodeRow
        entry={makeEntry({
          id: "pod-aside",
          publishedAt: "2026-01-01T00:00:00Z",
          durationSeconds: 1800,
          hasTranscript: true,
        })}
        feed={feed}
        onOpen={() => undefined}
        onPlay={onPlay}
        avatarAside
        showContentTypeBadge
        feedUnreadCount={3}
      />,
    );
    const root = container.querySelector<HTMLElement>('[data-testid="podcast-episode-row"]')!;
    expect(root.className).toContain("flex-row");
    const avatarCol = root.querySelector("[data-entry-avatar-col]")!;
    const contentCol = root.querySelector("[data-entry-content-col]")!;
    expect(avatarCol).not.toBeNull();
    expect(contentCol).not.toBeNull();
    expect(avatarCol.textContent ?? "").toBe("");
    const sourceRow = contentCol.querySelector("[data-entry-source-row]")!;
    expect(sourceRow.textContent).toContain("测试播客");
    expect(sourceRow.querySelector("[data-entry-time]")?.textContent).toBe("2 天前");
    // 标题、时长、字幕徽章都在内容列里（元信息行不再重复源名 / 时间）
    expect(contentCol.querySelector("h3")?.textContent).toBe("一期播客");
    expect(contentCol.textContent).toContain("30:00");
    expect(contentCol.querySelector('[data-testid="podcast-transcript-badge"]')).not.toBeNull();
    // 类型徽标收进头像角标摞（默认 both 下文字药丸隐藏），理由 / 反馈统一在顶行
    expect(avatarCol.querySelector('[data-slot="feed-icon-badges"]')).not.toBeNull();
    expect(sourceRow.querySelector('[data-content-type-badge="podcast"]')).toBeNull();
    const feedback = sourceRow.querySelector('[data-testid="entry-feedback-actions"]');
    const time = sourceRow.querySelector("[data-entry-time]");
    expect(feedback).not.toBeNull();
    // 移动端分组：左组 = 订阅名（+ 理由 chips），右组 = 只有反馈 + 时间（桌面与移动端一致贴右、时间最右）
    const main = sourceRow.querySelector("[data-entry-source-main]")!;
    const meta = sourceRow.querySelector("[data-entry-source-meta]")!;
    expect(meta.className).toContain("ml-auto");
    expect(meta.className).not.toContain("sm:contents");
    expect(main.contains(feedback!)).toBe(false);
    expect(meta.contains(feedback!)).toBe(true);
    expect(meta.contains(time!)).toBe(true);
    expect(
      feedback!.compareDocumentPosition(time!) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    // 桌面端与移动端同构：不再用 sm:order-* 拼桌面顺序，反馈在右组、时间左边，时间不再单独 sm:ml-auto
    expect(main.className).not.toContain("sm:contents");
    expect(feedback!.className).not.toMatch(/sm:order-/);
    expect(time!.className).not.toContain("sm:ml-auto");
    // 一句话摘要在标题上面（顶行订阅名下方），左图右文布局不变：封面在左，标题在右侧同一行
    const brief = contentCol.querySelector("[data-entry-brief]")!;
    const titleEl = contentCol.querySelector("h3")!;
    const cover = contentCol.querySelector("div.relative.shrink-0.overflow-hidden")!;
    expect(brief).not.toBeNull();
    expect(brief.textContent).toContain("播客的一句话在订阅名下面");
    expect(cover).not.toBeNull();
    const layoutRow = cover.parentElement!;
    expect(layoutRow.className).toContain("flex");
    expect(layoutRow.className).toContain("gap-2.5");
    expect(layoutRow.contains(brief)).toBe(false);
    expect(layoutRow.contains(titleEl)).toBe(true);
    expect(brief.parentElement).toBe(layoutRow.parentElement);
    expect(
      sourceRow.compareDocumentPosition(brief) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(
      brief.compareDocumentPosition(layoutRow) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(
      cover.compareDocumentPosition(titleEl) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(
      brief.compareDocumentPosition(titleEl) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(contentCol.querySelectorAll("[data-entry-brief]")).toHaveLength(1);
    expect(contentCol.querySelectorAll('[data-content-type-badge="podcast"]')).toHaveLength(0);
    expect(contentCol.querySelectorAll('[data-testid="entry-feedback-actions"]')).toHaveLength(1);
    // 队列 + 播放钮（onPlay 传入时）落在内容列最右的按钮列里
    const buttons = contentCol.querySelectorAll("button");
    expect(buttons.length).toBeGreaterThanOrEqual(2);
    unmount();

    const native = render(
      <PodcastEpisodeRow entry={makeEntry()} feed={feed} onOpen={() => undefined} />,
    );
    const nativeRoot = native.container.querySelector<HTMLElement>(
      '[data-testid="podcast-episode-row"]',
    )!;
    expect(native.container.querySelector("[data-entry-avatar-col]")).toBeNull();
    expect(nativeRoot.className).toContain("rounded-2xl");
  });
});
