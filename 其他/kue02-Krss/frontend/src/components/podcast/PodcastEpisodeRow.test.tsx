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

vi.mock("@/hooks/useIsR18", () => ({
  useIsR18: () => false,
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
    const badge = container.querySelector('[data-content-type-badge="podcast"]');
    const chips = container.querySelector('[data-testid="entry-reason-chips"]');
    expect(badge).not.toBeNull();
    expect(chips).not.toBeNull();
    expect(badge!.parentElement).toBe(chips!.parentElement);
    expect(badge!.parentElement!.className).toContain("flex-wrap");
    expect(container.querySelector("[data-entry-brief]")?.textContent).toContain(
      "这期播客的核心一句话",
    );
  });
});
