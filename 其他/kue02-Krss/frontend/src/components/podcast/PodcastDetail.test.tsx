import { fireEvent, render, screen } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import type { Entry, Feed } from "@/types/api";

const state = vi.hoisted(() => ({
  entry: null as Entry | null,
  feeds: [] as Feed[],
}));

const matchState = vi.hoisted(() => ({
  match: undefined as { matched: boolean } | undefined,
  pending: false,
}));

const originalSiteProps = vi.hoisted(
  () => [] as Array<{ url?: string | null; frameSrc?: string | null; pending?: boolean }>,
);

const transcriptProps = vi.hoisted(() => ({
  calls: [] as Array<{ entryId: string; embedded?: boolean }>,
}));

const commentSlotProps = vi.hoisted(() => ({
  calls: [] as Array<{ scrollNode?: HTMLElement | null }>,
}));

const aiCalls = vi.hoisted(() => ({
  translate: [] as Array<{ autoTranslate: boolean }>,
  summary: [] as Array<{ autoSummary: boolean }>,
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
    data: { summaryLanguage: "zh-CN", autoTranslate: true, autoSummary: true },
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
  useAISummary: (options: { autoSummary: boolean }) => {
    aiCalls.summary.push({ autoSummary: options.autoSummary });
    return {
      aiSummary: null,
      isLoadingSummary: false,
      summaryError: null,
      handleToggleSummary: vi.fn(),
    };
  },
}));

vi.mock("@/hooks/useAITranslation", () => ({
  useAITranslation: (options: { autoTranslate: boolean }) => {
    aiCalls.translate.push({ autoTranslate: options.autoTranslate });
    return {
      isTranslating: false,
      hasTranslation: false,
      translationDisabled: false,
      displayTitle: null,
      combinedTranslatedContent: null,
      translationError: null,
      handleToggleTranslation: vi.fn(),
    };
  },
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
  resolveEntryAutoTranslate: () => true,
}));

vi.mock("@/stores/podcast-player-store", () => ({
  usePodcastPlayerStore: <T,>(
    selector: (store: { toggleQueue: () => string; queue: unknown[] }) => T,
  ) => selector({ toggleQueue: () => "added", queue: [] }),
}));

vi.mock("@/components/entry-content/EntryContentHeader", () => ({
  EntryContentHeader: (props: { onToggleOriginalSite?: () => void }) => (
    <button
      aria-label="toggle-original-site"
      onClick={props.onToggleOriginalSite}
    />
  ),
}));

vi.mock("@/components/entry-content/OriginalSiteView", () => ({
  OriginalSiteView: (props: {
    url: string;
    frameSrc?: string | null;
    pending?: boolean;
  }) => {
    originalSiteProps.push({
      url: props.url,
      frameSrc: props.frameSrc,
      pending: props.pending,
    });
    return <div data-testid="original-site" />;
  },
}));

vi.mock("@/plugins/useOriginalSiteMatch", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/plugins/useOriginalSiteMatch")>()),
  useOriginalSiteMatch: () => ({
    data: matchState.match,
    isPending: matchState.pending,
  }),
}));

vi.mock("@/plugins/PluginPanel", () => ({
  PluginPanel: () => null,
}));

vi.mock("@/components/comments/EntryComments", () => ({
  EntryCommentSlot: (props: { scrollNode?: HTMLElement | null }) => {
    commentSlotProps.calls.push({ scrollNode: props.scrollNode });
    return <section data-slot="entry.comments" />;
  },
}));

vi.mock("@/plugins/PluginSidebar", () => ({
  PluginSidebar: () => null,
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
    aiCalls.translate.length = 0;
    aiCalls.summary.length = 0;
    markReadMock.mutate.mockClear();
    markReadMock.readDecisionByView = undefined;
    state.entry = makeEntry();
    state.feeds = [feed];
    matchState.match = undefined;
    matchState.pending = false;
    originalSiteProps.length = 0;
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

  it("评论区挂载时渲染唯一宿主回到顶部按钮，且评论区与按钮绑定同一滚动容器", () => {
    commentSlotProps.calls.length = 0;
    render(<PodcastDetail entryId="ep1" onBack={() => undefined} />);

    const section = document.querySelector('[data-slot="entry.comments"]');
    const scroller = section?.closest(".overflow-y-auto");
    expect(section).toBeTruthy();
    expect(scroller).toBeTruthy();
    expect(commentSlotProps.calls.at(-1)?.scrollNode).toBe(scroller);
    expect(screen.getAllByTestId("back-to-top-button")).toHaveLength(1);
    expect(screen.getByTestId("back-to-top-button").getAttribute("data-stage")).toBe("hidden");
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

describe("PodcastDetail 查看原文入口同源匹配", () => {
  beforeEach(() => {
    state.entry = makeEntry({ url: "https://example.com/ep1" });
    matchState.match = undefined;
    matchState.pending = false;
    originalSiteProps.length = 0;
  });

  it("命中 → 传同源 frameSrc，不挂 pending", async () => {
    matchState.match = { matched: true };
    render(<PodcastDetail entryId="ep1" onBack={() => undefined} />);
    fireEvent.click(screen.getByLabelText("toggle-original-site"));
    await screen.findByTestId("original-site");

    const last = originalSiteProps[originalSiteProps.length - 1];
    expect(last?.url).toBe("https://example.com/ep1");
    expect(last?.frameSrc).toBe("/api/entries/ep1/original-site");
    expect(last?.pending).toBe(false);
  });

  it("pending → 传 pending 占位，不传 frameSrc", async () => {
    matchState.pending = true;
    render(<PodcastDetail entryId="ep1" onBack={() => undefined} />);
    fireEvent.click(screen.getByLabelText("toggle-original-site"));
    await screen.findByTestId("original-site");

    const last = originalSiteProps[originalSiteProps.length - 1];
    expect(last?.pending).toBe(true);
    expect(last?.frameSrc).toBeUndefined();
  });

  it("未命中 → 回退原 URL，不传 frameSrc", async () => {
    matchState.match = { matched: false };
    render(<PodcastDetail entryId="ep1" onBack={() => undefined} />);
    fireEvent.click(screen.getByLabelText("toggle-original-site"));
    await screen.findByTestId("original-site");

    const last = originalSiteProps[originalSiteProps.length - 1];
    expect(last?.url).toBe("https://example.com/ep1");
    expect(last?.frameSrc).toBeUndefined();
    expect(last?.pending).toBe(false);
  });
});

describe("PodcastDetail 邻页（pageActive=false）门控", () => {
  beforeEach(() => {
    transcriptProps.calls.length = 0;
    aiCalls.translate.length = 0;
    aiCalls.summary.length = 0;
    markReadMock.mutate.mockClear();
    markReadMock.readDecisionByView = undefined;
    state.entry = makeEntry({ read: false });
    state.feeds = [{ ...feed, autoTranslate: true, autoSummary: true } as Feed];
    matchState.match = undefined;
    matchState.pending = false;
    originalSiteProps.length = 0;
  });

  it("不触发 AI 自动翻译 / 摘要，也不自动标已读", () => {
    render(
      <PodcastDetail
        entryId="ep1"
        pageActive={false}
        onBack={() => undefined}
      />,
    );
    expect(aiCalls.translate.at(-1)?.autoTranslate).toBe(false);
    expect(aiCalls.summary.at(-1)?.autoSummary).toBe(false);
    expect(markReadMock.mutate).not.toHaveBeenCalled();
  });

  it("成为当前页后恢复自动翻译 / 摘要", () => {
    render(
      <PodcastDetail
        entryId="ep1"
        pageActive
        onBack={() => undefined}
      />,
    );
    expect(aiCalls.translate.at(-1)?.autoTranslate).toBe(true);
    expect(aiCalls.summary.at(-1)?.autoSummary).toBe(true);
  });
});
