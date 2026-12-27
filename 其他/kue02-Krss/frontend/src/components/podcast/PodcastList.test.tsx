import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import type { Entry, Feed } from "@/types/api";

/**
 * 2026-12-24：播客列表接入「已读判定」的滚出顶部 / 看到即已读——
 * 与视频网格同构，列表层把 enabled / timing 交给 useScrollMarkRead。
 */

const state = vi.hoisted(() => ({
  entries: [] as Entry[],
  feeds: [] as Feed[],
  readDecision: undefined as
    | "manual"
    | "clickOnly"
    | "scrollPast"
    | "onVisible"
    | "onFinish"
    | undefined,
  onRefresh: vi.fn(async () => {}),
}));

const scrollHookCalls = vi.hoisted(
  () =>
    [] as Array<{
      enabled: boolean;
      timing?: string;
      unreadOnly: boolean;
      deferRemoval?: boolean;
      hasContentRootRef: boolean;
      resetKey: string;
    }>,
);

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key, i18n: { language: "zh" } }),
}));

vi.mock("@/hooks/useSelection", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/hooks/useSelection")>();
  return { ...actual, selectionToParams: () => ({}) };
});

vi.mock("@/hooks/useEntries", () => ({
  useEntryCount: vi.fn(() => ({ data: undefined })),
  useEntriesInfinite: () => ({
    data: { pages: [{ entries: state.entries }] },
    fetchNextPage: vi.fn(),
    hasNextPage: false,
    isFetchingNextPage: false,
    isLoading: false,
  }),
  useMarkManyAsRead: () => ({ mutate: vi.fn() }),
  useUnreadCounts: () => ({ data: { counts: {} } }),
}));

vi.mock("@/hooks/useFeeds", () => ({
  useFeeds: () => ({ data: state.feeds }),
}));

vi.mock("@/hooks/useFolders", () => ({
  useFolders: () => ({ data: [] }),
}));

vi.mock("@/hooks/usePodcastProgress", () => ({
  usePodcastProgress: () => ({ data: { progress: {} } }),
}));

vi.mock("@/hooks/useViewRefresh", () => ({
  useViewRefresh: () => ({
    onRefresh: state.onRefresh,
    isRefreshing: false,
    refreshTotal: 0,
    refreshCompleted: 0,
  }),
}));

vi.mock("@/hooks/useScrollToTop", () => ({
  useScrollToTop: () => undefined,
}));

vi.mock("@/hooks/useUISettings", () => ({
  useUISettingKey: (key: string) => {
    if (key === "readDecisionByView") {
      return state.readDecision ? { podcast: state.readDecision } : undefined;
    }
    return undefined;
  },
  getUISettings: () => ({}),
  setUISetting: vi.fn(),
}));

vi.mock("@/components/entry-list/EntryListHeader", () => ({
  EntryListHeader: () => <div data-testid="entry-list-header" />,
}));

vi.mock("@/components/layout/MobileDocumentHeader", () => ({
  MobileDocumentHeader: ({ children }: { children: React.ReactNode }) => (
    <div>{children}</div>
  ),
}));

vi.mock("@/components/entry-list/scroll-surface", () => ({
  useEntryListScrollSurface: () => ({
    kind: "element",
    subscribe: () => () => undefined,
    getScrollTop: () => 0,
    getScrollHeight: () => 0,
    getDistanceToBottom: () => Number.POSITIVE_INFINITY,
    getViewportRect: () => ({ top: 0, bottom: 0, height: 0 }),
    getIntersectionRoot: () => null,
    scrollTo: () => undefined,
    scrollBy: () => undefined,
  }),
}));

vi.mock("@/components/entry-list/useScrollMarkRead", () => ({
  useScrollMarkRead: (options: {
    enabled: boolean;
    timing?: string;
    unreadOnly: boolean;
    deferRemoval?: boolean;
    contentRootRef?: unknown;
    resetKey: string;
  }) => {
    scrollHookCalls.push({
      enabled: options.enabled,
      timing: options.timing,
      unreadOnly: options.unreadOnly,
      deferRemoval: options.deferRemoval,
      hasContentRootRef: Boolean(options.contentRootRef),
      resetKey: options.resetKey,
    });
    return { endPaddingHeight: 0 };
  },
}));

vi.mock("@/components/mobile/MobileEntryActions", () => ({
  MobileEntryActions: () => null,
}));

vi.mock("@/stores/podcast-player-store", () => ({
  buildPodcastTrack: () => null,
  usePodcastPlayerStore: (
    selector: (s: {
      playEntry: () => void;
      setPlayContext: () => void;
      locateRequestSeq: number;
      track: null;
    }) => unknown,
  ) =>
    selector({
      playEntry: () => undefined,
      setPlayContext: () => undefined,
      locateRequestSeq: 0,
      track: null,
    }),
}));

vi.mock("./PodcastEpisodeRow", () => ({
  PodcastEpisodeRow: (props: { entry: Entry }) => (
    <div data-testid={`podcast-row-${props.entry.id}`} data-entry-id={props.entry.id} />
  ),
}));

import { PodcastList } from "./PodcastList";

const feed = {
  id: "feed1",
  title: "播客",
  type: "podcast",
} as unknown as Feed;

function makeEntry(id: string): Entry {
  return {
    id,
    feedId: "feed1",
    title: `单集 ${id}`,
    url: `https://example.com/${id}`,
    content: "",
    read: false,
    starred: false,
    muted: false,
    createdAt: "2026-01-01T00:00:00Z",
    updatedAt: "2026-01-01T00:00:00Z",
  } as Entry;
}

function renderList(
  props: Partial<{ unreadOnly: boolean; isActive: boolean }> = {},
) {
  return render(
    <PodcastList
      selection={{ type: "all" }}
      contentType="podcast"
      unreadOnly={props.unreadOnly ?? false}
      onToggleUnreadOnly={() => undefined}
      onMarkAllRead={() => undefined}
      onSelectEntry={() => undefined}
      isActive={props.isActive}
    />,
  );
}

describe("PodcastList 按视图已读判定接线", () => {
  beforeEach(() => {
    scrollHookCalls.length = 0;
    state.onRefresh.mockClear();
    state.readDecision = undefined;
    state.entries = [makeEntry("ep1"), makeEntry("ep2")];
    state.feeds = [feed];
  });

  it("默认「播完自动标已读」不启用列表滚动已读", () => {
    renderList();
    expect(scrollHookCalls.at(-1)).toMatchObject({
      enabled: false,
      deferRemoval: true,
      hasContentRootRef: true,
    });
    expect(screen.getByTestId("podcast-row-ep1")).toBeTruthy();
  });

  it("选滚出顶部 / 看到即已读时启用列表滚动已读并传对时机", () => {
    state.readDecision = "scrollPast";
    const { unmount } = renderList();
    expect(scrollHookCalls.at(-1)).toMatchObject({
      enabled: true,
      timing: "scrollPast",
      unreadOnly: false,
      deferRemoval: true,
    });
    unmount();

    state.readDecision = "onVisible";
    renderList({ unreadOnly: true });
    const last = scrollHookCalls.at(-1);
    expect(last).toMatchObject({
      enabled: true,
      timing: "onVisible",
      unreadOnly: true,
      deferRemoval: true,
    });
    expect(last?.resetKey).toContain("podcast");
    expect(last?.resetKey).toContain("unread");
  });

  it("列表被详情盖住（isActive=false）时暂停播客滚动已读", () => {
    state.readDecision = "onVisible";
    renderList({ isActive: false });
    expect(scrollHookCalls.at(-1)?.enabled).toBe(false);
  });
});
function fireTouch(
  type: "touchstart" | "touchmove" | "touchend",
  x: number,
  y: number,
): void {
  const touches =
    type === "touchend"
      ? []
      : ([{ clientX: x, clientY: y, identifier: 1 }] as unknown as Touch[]);
  fireEvent(
    document.body,
    new TouchEvent(type, { bubbles: true, cancelable: true, touches }),
  );
}

describe("PodcastList 移动端下拉刷新", () => {
  beforeEach(() => {
    state.entries = [makeEntry("ep1"), makeEntry("ep2")];
    state.feeds = [feed];
    state.onRefresh.mockClear();
  });

  it("移动端下拉走 useViewRefresh.onRefresh，详情盖住（isActive=false）时不接管", async () => {
    const { unmount } = render(
      <PodcastList
        selection={{ type: "all" }}
        contentType="podcast"
        unreadOnly={false}
        onToggleUnreadOnly={() => undefined}
        onMarkAllRead={() => undefined}
        onSelectEntry={() => undefined}
        isMobile
      />,
    );
    expect(screen.getByTestId("pull-refresh-progress")).toBeTruthy();
    fireTouch("touchstart", 100, 100);
    fireTouch("touchmove", 100, 240);
    fireTouch("touchend", 100, 240);
    await waitFor(() => expect(state.onRefresh).toHaveBeenCalledTimes(1));
    unmount();

    state.onRefresh.mockClear();
    render(
      <PodcastList
        selection={{ type: "all" }}
        contentType="podcast"
        unreadOnly={false}
        onToggleUnreadOnly={() => undefined}
        onMarkAllRead={() => undefined}
        onSelectEntry={() => undefined}
        isMobile
        isActive={false}
      />,
    );
    expect(screen.queryByTestId("pull-refresh-progress")).toBeNull();
    fireTouch("touchstart", 100, 100);
    fireTouch("touchmove", 100, 240);
    fireTouch("touchend", 100, 240);
    expect(state.onRefresh).not.toHaveBeenCalled();
  });
});
