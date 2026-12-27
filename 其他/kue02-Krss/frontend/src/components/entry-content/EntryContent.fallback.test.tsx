import { cleanup, render, screen } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { Entry } from "@/types/api";
import { VideoScrollRootContext } from "@/components/ui/video-scroll-root-context";

const state = vi.hoisted(() => ({
  queryEntry: undefined as Entry | undefined,
  isError: false,
  fallbackEntry: undefined as Entry | undefined,
  markAsRead: vi.fn(),
  bodyNotice: undefined as string | undefined,
  scrollNode: null as HTMLElement | null,
}));

const entry: Entry = {
  id: "entry-1",
  feedId: "feed-1",
  title: "Title",
  content: "<p>body</p>",
  url: null,
  read: false,
  starred: false,
  muted: false,
  publishedAt: "2024-01-01T09:00:00.000Z",
  createdAt: "2024-01-01T09:00:00.000Z",
  updatedAt: "2024-01-01T09:00:00.000Z",
} as unknown as Entry;

vi.mock("./EntryContentHeader", () => ({ EntryContentHeader: () => <div /> }));
vi.mock("./EntryContentBody", async () => {
  const { useEffect } = await import("react");
  const { useVideoScrollRoot } = await import(
    "@/components/ui/video-scroll-root-context"
  );
  const EntryContentBody = (props: { notice?: string }) => {
    const root = useVideoScrollRoot();
    const rootNode = root?.getIntersectionRoot() ?? null;
    useEffect(() => {
      state.bodyNotice = props.notice;
    }, [props.notice]);
    return (
      <div data-testid="body" data-root-id={rootNode?.id ?? null} />
    );
  };
  return { EntryContentBody };
});
vi.mock("./EntryToc", () => ({ EntryToc: () => null }));
vi.mock("./ReadingProgressBar", () => ({ ReadingProgressBar: () => null }));
vi.mock("./OriginalSiteView", () => ({ OriginalSiteView: () => null }));
vi.mock("@/components/mobile/MobileEntryEdgePeek", () => ({ MobileEntryEdgePeek: () => null }));
vi.mock("@heroui/react", () => ({
  Button: (props: { children?: React.ReactNode; onPress?: () => void }) => (
    <button onClick={props.onPress}>{props.children}</button>
  ),
}));
vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));
vi.mock("@tanstack/react-query", () => ({
  useQueryClient: () => ({}),
  useQuery: () => ({ data: undefined }),
  QueryClient: class {
    constructor() {}
  },
}));
vi.mock("@/lib/entry-cache", () => ({
  findCachedListEntry: () => state.fallbackEntry,
}));
vi.mock("@/hooks/useEntries", () => ({
    useSetNotInterested: () => ({ mutate: vi.fn() }),
    useSetInterested: () => ({ mutate: vi.fn() }),
    useRecommendedCount: () => ({ data: { count: 0 } }),
  useEntry: () => ({
    data: state.queryEntry,
    isLoading: false,
    isError: state.isError,
    refetch: vi.fn(),
  }),
  useMarkAsRead: () => ({ mutate: state.markAsRead }),
  useMarkAsStarred: () => ({ mutate: vi.fn() }),
}));
vi.mock("@/hooks/useAISettings", () => ({ useAISettings: () => ({ data: {} }) }));
vi.mock("@/hooks/useGeneralSettings", () => ({ useGeneralSettings: () => ({ data: {} }) }));
vi.mock("@/hooks/useFeeds", () => ({ useFeeds: () => ({ data: [] }) }));
vi.mock("@/hooks/useEntryContentScroll", () => ({
  useEntryContentScroll: () => ({
    scrollRef: { current: null },
    isAtTop: true,
    scrollNode: state.scrollNode,
  }),
}));
vi.mock("@/hooks/useScrollToTop", () => ({ useScrollToTop: () => {} }));
vi.mock("@/hooks/useReadability", () => ({
  useReadability: () => ({
    isReadableLoading: false,
    readableContent: undefined,
    readableError: null,
    isReadableActive: false,
    baseContent: "",
    handleToggleReadable: vi.fn(),
  }),
}));
vi.mock("@/hooks/useAISummary", () => ({
  useAISummary: () => ({ aiSummary: null, isLoadingSummary: false, summaryError: null, handleToggleSummary: vi.fn() }),
}));
vi.mock("@/hooks/useAITranslation", () => ({
  useAITranslation: () => ({
    isTranslating: false,
    hasTranslation: false,
    translationDisabled: false,
    displayTitle: undefined,
    translatedContentBlocks: null,
    combinedTranslatedContent: null,
    translationError: null,
    handleToggleTranslation: vi.fn(),
  }),
}));
vi.mock("@/stores/translation-store", () => ({
  useTranslationStore: () => undefined,
}));
vi.mock("@/components/entry-list/deferred-removal", () => ({
  deferUnreadRemovals: vi.fn(),
}));
vi.mock("@/lib/auto-translate", () => ({
  resolveEntryAutoTranslate: () => false,
}));
vi.mock("@/hooks/useUISettings", () => ({
  useUISettingKey: (key: string) =>
    key === "ttsRate" ? 1 : key === "ttsVoiceURI" ? "" : undefined,
  setUISetting: vi.fn(),
}));

async function renderContent() {
  const { EntryContent } = await import("./EntryContent");
  render(<EntryContent entryId="entry-1" />);
}

beforeEach(() => {
  state.queryEntry = undefined;
  state.isError = false;
  state.fallbackEntry = undefined;
  state.markAsRead = vi.fn();
  state.bodyNotice = undefined;
  state.scrollNode = null;
});

afterEach(() => cleanup());

describe("EntryContent 详情失败降级", () => {
  it("详情失败但列表有缓存：渲染只读预览并提示，不触发自动标已读", async () => {
    state.isError = true;
    state.fallbackEntry = entry;
    await renderContent();

    expect(screen.getByTestId("body")).toBeTruthy();
    expect(state.bodyNotice).toBe("entry.content_from_cache");
    expect(state.markAsRead).not.toHaveBeenCalled();
  });

  it("详情失败且列表无缓存：显示加载失败与重试，不显示「选择一篇文章」", async () => {
    state.isError = true;
    await renderContent();
    expect(screen.getByText("entry.load_failed")).toBeTruthy();
    expect(screen.getByText("entry.retry")).toBeTruthy();
  });

  it("详情正常：不渲染缓存提示，并按真实详情自动标已读", async () => {
    state.queryEntry = entry;
    await renderContent();
    expect(state.bodyNotice).toBeUndefined();
    expect(state.markAsRead).toHaveBeenCalledWith({
      id: "entry-1",
      read: true,
      skipInvalidate: true,
    });
  });

  it("详情面板把自身滚动容器作为视频 IO 根经 Context 提供", async () => {
    state.queryEntry = entry;
    state.scrollNode = document.createElement("div");
    state.scrollNode.id = "probe-scroll-root";
    await renderContent();
    expect(screen.getByTestId("body").getAttribute("data-root-id")).toBe(
      "probe-scroll-root",
    );
  });

  it("内嵌模式不覆盖列表 Provider：深层读到宿主列表提供的滚动根", async () => {
    state.queryEntry = entry;
    const outerProbe = document.createElement("div");
    outerProbe.id = "outer-list-root";
    const { EntryContent } = await import("./EntryContent");
    render(
      <VideoScrollRootContext.Provider
        value={{ getIntersectionRoot: () => outerProbe }}
      >
        <EntryContent entryId="entry-1" embedded />
      </VideoScrollRootContext.Provider>,
    );
    expect(screen.getByTestId("body").getAttribute("data-root-id")).toBe(
      "outer-list-root",
    );
  });
});
