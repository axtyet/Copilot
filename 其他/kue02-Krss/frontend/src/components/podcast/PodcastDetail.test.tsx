import { fireEvent, render, screen } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { Entry, Feed } from "@/types/api";

const state = vi.hoisted(() => ({
  entry: null as Entry | null,
  feeds: [] as Feed[],
}));

const transcriptProps = vi.hoisted(() => ({
  calls: [] as Array<{ entryId: string; embedded?: boolean }>,
}));

const markReadMock = vi.hoisted(() => ({
  mutate: vi.fn(),
  readDecisionByView: undefined as
    | Partial<Record<"podcast", "manual" | "clickOnly" | "scrollPast" | "onVisible" | "onFinish">>
    | undefined,
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key, i18n: { language: "zh" } }),
}));

vi.mock("@/hooks/useEntries", () => ({
  useEntry: () => ({ data: state.entry, isLoading: false }),
  useMarkAsRead: () => ({ mutate: markReadMock.mutate }),
  useMarkAsStarred: () => ({ mutate: vi.fn() }),
}));

vi.mock("@/hooks/useFeeds", () => ({
  useFeeds: () => ({ data: state.feeds }),
}));

vi.mock("@/hooks/useEntryMeta", () => ({
  useEntryMeta: () => ({ publishedLong: "2026年12月20日" }),
}));

vi.mock("@/hooks/useAISettings", () => ({
  useAISettings: () => ({
    data: { summaryLanguage: "zh-CN", autoTranslate: false, autoSummary: false },
  }),
}));

vi.mock("@/hooks/useReadability", () => ({
  useReadability: () => ({
    isReadableLoading: false,
    readableContent: null,
    readableError: null,
    isReadableActive: false,
    baseContent: null,
    handleToggleReadable: vi.fn(),
  }),
}));

vi.mock("@/hooks/useAISummary", () => ({
  useAISummary: () => ({
    aiSummary: null,
    isLoadingSummary: false,
    summaryError: null,
    handleToggleSummary: vi.fn(),
  }),
}));

vi.mock("@/hooks/useAITranslation", () => ({
  useAITranslation: () => ({
    isTranslating: false,
    hasTranslation: false,
    translationDisabled: false,
    displayTitle: null,
    combinedTranslatedContent: null,
    translationError: null,
    handleToggleTranslation: vi.fn(),
  }),
}));

vi.mock("@/hooks/useUISettings", () => ({
  useUISettingKey: (key: string) => {
    if (key === "readDecisionByView") return markReadMock.readDecisionByView;
    return undefined;
  },
}));

vi.mock("@/lib/use-authed-image", () => ({
  useAuthedImageUrl: (src?: string) => src,
}));

vi.mock("@/lib/auto-translate", () => ({
  resolveEntryAutoTranslate: () => false,
}));

vi.mock("@/stores/podcast-player-store", () => ({
  usePodcastPlayerStore: <T,>(
    selector: (store: { toggleQueue: () => string; queue: unknown[] }) => T,
  ) => selector({ toggleQueue: () => "added", queue: [] }),
}));

vi.mock("@/components/entry-content/EntryContentHeader", () => ({
  EntryContentHeader: () => <div data-testid="entry-content-header" />,
}));

vi.mock("@/components/entry-content/OriginalSiteView", () => ({
  OriginalSiteView: () => null,
}));

vi.mock("@/plugins/PluginPanel", () => ({
  PluginPanel: () => null,
}));

vi.mock("./PodcastPlayerPanel", () => ({
  PodcastPlayerPanel: () => <div data-testid="podcast-player-panel" />,
}));

vi.mock("./PodcastTranscriptPanel", () => ({
  PodcastTranscriptPanel: (props: { entry: Entry; embedded?: boolean }) => {
    transcriptProps.calls.push({
      entryId: props.entry.id,
      embedded: props.embedded,
    });
    return <div data-testid="transcript-panel-mock" />;
  },
}));

import { PodcastDetail } from "./PodcastDetail";

const feed = {
  id: "feed1",
  title: "测试播客",
  type: "podcast",
} as unknown as Feed;

function makeEntry(overrides: Partial<Entry> = {}): Entry {
  return {
    id: "ep1",
    feedId: "feed1",
    title: "第一期",
    content: "<p>本期简介正文</p>",
    read: true,
    starred: false,
    muted: false,
    createdAt: "2026-12-20T00:00:00Z",
    updatedAt: "2026-12-20T00:00:00Z",
    ...overrides,
  } as Entry;
}

describe("PodcastDetail 简介 / 字幕切换", () => {
  beforeEach(() => {
    transcriptProps.calls.length = 0;
    markReadMock.mutate.mockClear();
    markReadMock.readDecisionByView = undefined;
    state.entry = makeEntry();
    state.feeds = [feed];
  });

  afterEach(() => {
    document.body.innerHTML = "";
  });

  it("默认显示简介，切换字幕时隐藏简介并显示内嵌字幕面板", () => {
    render(<PodcastDetail entryId="ep1" onBack={() => undefined} />);

    const [descriptionTab, transcriptTab] = screen.getAllByRole("tab");
    expect(descriptionTab?.getAttribute("aria-selected")).toBe("true");
    expect(screen.getByText("本期简介正文")).toBeTruthy();
    expect(transcriptProps.calls.at(-1)?.embedded).toBe(true);
    const heading = screen.getByRole("heading", { level: 1 });
    const player = screen.getByTestId("podcast-player-panel");
    const tabs = screen.getByRole("tablist");
    expect(
      heading.compareDocumentPosition(player) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();
    expect(
      player.compareDocumentPosition(tabs) & Node.DOCUMENT_POSITION_FOLLOWING,
    ).toBeTruthy();

    const transcriptPanel = screen
      .getByTestId("transcript-panel-mock")
      .closest('[data-slot="tabs-panel"]');
    expect(transcriptPanel?.className).toContain("hidden");

    fireEvent.click(transcriptTab!);

    expect(transcriptTab?.getAttribute("aria-selected")).toBe("true");
    expect(
      screen
        .getByTestId("transcript-panel-mock")
        .closest('[data-slot="tabs-panel"]')?.className,
    ).not.toContain("hidden");
    expect(screen.queryByText("本期简介正文")).toBeNull();
  });

  it("没有简介时显示空态文案", () => {
    state.entry = makeEntry({ content: "" });
    render(<PodcastDetail entryId="ep1" onBack={() => undefined} />);

    expect(screen.getByText("podcast.no_notes")).toBeTruthy();
  });

  it("已读判定为滚出顶部 / 看到即已读：打开详情也标已读", () => {
    markReadMock.readDecisionByView = { podcast: "scrollPast" };
    state.entry = makeEntry({ read: false });
    const { unmount } = render(
      <PodcastDetail entryId="ep1" onBack={() => undefined} />,
    );
    expect(markReadMock.mutate).toHaveBeenCalledWith({
      id: "ep1",
      read: true,
      skipInvalidate: true,
    });
    unmount();

    markReadMock.mutate.mockClear();
    markReadMock.readDecisionByView = { podcast: "onVisible" };
    render(<PodcastDetail entryId="ep1" onBack={() => undefined} />);
    expect(markReadMock.mutate).toHaveBeenCalledWith({
      id: "ep1",
      read: true,
      skipInvalidate: true,
    });
  });

  it("切换到另一集时重置回简介", () => {
    const { rerender } = render(
      <PodcastDetail entryId="ep1" onBack={() => undefined} />,
    );
    fireEvent.click(screen.getAllByRole("tab")[1]!);
    expect(screen.getAllByRole("tab")[1]?.getAttribute("aria-selected")).toBe(
      "true",
    );

    state.entry = makeEntry({ id: "ep2", title: "第二期", content: "另一期简介" });
    rerender(<PodcastDetail entryId="ep2" onBack={() => undefined} />);

    expect(screen.getAllByRole("tab")[0]?.getAttribute("aria-selected")).toBe(
      "true",
    );
    expect(screen.getByText("另一期简介")).toBeTruthy();
  });
});