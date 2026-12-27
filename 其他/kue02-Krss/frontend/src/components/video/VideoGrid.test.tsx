import { fireEvent, render, screen, waitFor } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import type { Entry, Feed } from "@/types/api";

/**
 * #8 回归：视频网格要把「列表翻译」钩子接上，并且把同一个目标语言下发给每张卡。
 *
 * 卡片自身的译文渲染由 `VideoCard.test.tsx` 覆盖；这里只验证接线：
 * - 钩子拿到的 entries / feedsById / autoTranslate / targetLanguage / poolKey / resetKey 对不对；
 * - 卡片拿到的 targetLanguage 与钩子一致（否则会出现「翻了但不显示」）。
 */

const hookCalls = vi.hoisted(
  () =>
    [] as Array<{
      entryIds: string[];
      feedIds: string[];
      autoTranslate: boolean;
      targetLanguage: string;
      enabled: boolean;
      resetKey: string;
      poolKey: string;
      hasContainer: boolean;
    }>,
);

const cardProps = vi.hoisted(
  () => [] as Array<{ id: string; targetLanguage?: string; layout?: string }>,
);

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

const state = vi.hoisted(() => ({
  entries: [] as Entry[],
  isLoading: false,
  feeds: [] as Feed[],
  aiSettings: {
    summaryLanguage: "zh-CN",
    autoTranslate: false,
    autoSummary: false,
  } as Record<string, unknown>,
  onRefresh: vi.fn(async () => {}),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key, i18n: { language: "zh" } }),
}));

vi.mock("@/hooks/useEntries", () => ({
    useSetNotInterested: () => ({ mutate: vi.fn() }),
    useSetInterested: () => ({ mutate: vi.fn() }),
    useRecommendedCount: () => ({ data: { count: 0 } }),
  useEntryCount: vi.fn(() => ({ data: undefined })),
  useEntriesInfinite: () => ({
    data: { pages: [{ entries: state.entries }] },
    fetchNextPage: vi.fn(),
    hasNextPage: false,
    isFetchingNextPage: false,
    isLoading: state.isLoading,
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

vi.mock("@/hooks/useAISettings", () => ({
  useAISettings: () => ({ data: state.aiSettings }),
}));

// 列表翻译钩子换成探针：真实调度由 base 分支的实现 + 它自己的单测负责。
vi.mock("@/hooks/useListTitleTranslations", () => ({
  useListTitleTranslations: (options: {
    entries: Entry[];
    feedsById: Map<string, Feed>;
    autoTranslate: boolean;
    targetLanguage: string;
    enabled: boolean;
    resetKey: string;
    poolKey: string;
    containerRef?: { current: HTMLElement | null };
  }) => {
    hookCalls.push({
      entryIds: options.entries.map((entry) => entry.id),
      feedIds: [...options.feedsById.keys()],
      autoTranslate: options.autoTranslate,
      targetLanguage: options.targetLanguage,
      enabled: options.enabled,
      resetKey: options.resetKey,
      poolKey: options.poolKey,
      hasContainer: Boolean(options.containerRef),
    });
  },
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

// 卡片换成探针：只记录下发的 targetLanguage，渲染细节归 VideoCard.test.tsx。
vi.mock("./VideoCard", () => ({
  VideoCard: (props: {
    entry: Entry;
    targetLanguage?: string;
    layout?: string;
  }) => {
    cardProps.push({
      id: props.entry.id,
      targetLanguage: props.targetLanguage,
      layout: props.layout,
    });
    return <div data-testid={`video-card-${props.entry.id}`} />;
  },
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

// issue #11：视频布局设置探针（默认 4 列，可被单个用例改）
const videoSettings = vi.hoisted(() => ({
  columns: 4 as "auto" | 2 | 3 | 4 | 5 | 6,
  layout: "grid" as "grid" | "list",
  readDecision: undefined as
    | "manual"
    | "clickOnly"
    | "scrollPast"
    | "onVisible"
    | "onFinish"
    | undefined,
}));
vi.mock("@/hooks/useUISettings", () => ({
  useUISettingKey: (key: string) => {
    if (key === "videoColumns") return videoSettings.columns;
    if (key === "videoLayout") return videoSettings.layout;
    if (key === "readDecisionByView") {
      return videoSettings.readDecision
        ? { video: videoSettings.readDecision }
        : undefined;
    }
    return undefined;
  },
}));

import { VideoGrid } from "./VideoGrid";

const feed = {
  id: "10",
  title: "频道名",
  type: "video",
  autoTranslate: false,
} as unknown as Feed;

function makeEntry(id: string, overrides: Partial<Entry> = {}): Entry {
  return {
    id,
    feedId: "10",
    title: `标题 ${id}`,
    url: `https://example.com/${id}`,
    content: "",
    read: false,
    starred: false,
    muted: false,
    createdAt: "2026-01-01T00:00:00Z",
    updatedAt: "2026-01-01T00:00:00Z",
    ...overrides,
  } as Entry;
}

function renderGrid(
  props: Partial<{ unreadOnly: boolean; selection: { type: "all" } }> = {},
) {
  return render(
    <VideoGrid
      selection={props.selection ?? { type: "all" }}
      contentType="video"
      unreadOnly={props.unreadOnly ?? false}
      onToggleUnreadOnly={() => undefined}
      onMarkAllRead={() => undefined}
      onSelectEntry={() => undefined}
    />,
  );
}

function lastHookCall() {
  const call = hookCalls[hookCalls.length - 1];
  if (!call) throw new Error("useListTitleTranslations 没有被调用");
  return call;
}

describe("VideoGrid 列表翻译接线", () => {
  beforeEach(() => {
    hookCalls.length = 0;
    cardProps.length = 0;
    scrollHookCalls.length = 0;
    state.onRefresh.mockClear();
    state.isLoading = false;
    videoSettings.columns = 4;
    videoSettings.layout = "grid";
    videoSettings.readDecision = undefined;
    state.entries = [makeEntry("a"), makeEntry("b")];
    state.feeds = [feed];
    state.aiSettings = {
      summaryLanguage: "zh-CN",
      autoTranslate: false,
      autoSummary: false,
    };
  });

  it("把 entries / feeds 映射 / 目标语言 / poolKey 传给列表翻译钩子", () => {
    state.aiSettings = {
      summaryLanguage: "ja",
      autoTranslate: true,
      autoSummary: false,
    };
    renderGrid();
    const call = lastHookCall();
    expect(call.entryIds).toEqual(["a", "b"]);
    expect(call.feedIds).toEqual(["10"]);
    expect(call.autoTranslate).toBe(true);
    expect(call.targetLanguage).toBe("ja");
    expect(call.enabled).toBe(true);
    // 与信息流分开的池，避免两处批量请求互相 abort
    expect(call.poolKey).toBe("video");
    expect(call.hasContainer).toBe(true);
  });

  it("AI 设置未加载时按 zh-CN / 关闭自动翻译处理（不阻塞列表）", () => {
    state.aiSettings = {};
    renderGrid();
    const call = lastHookCall();
    expect(call.targetLanguage).toBe("zh-CN");
    expect(call.autoTranslate).toBe(false);
    expect(screen.getByTestId("video-card-a")).toBeTruthy();
  });

  it("resetKey 随筛选与未读范围变化（换列表要让上一轮作废）", () => {
    renderGrid();
    const allKey = lastHookCall().resetKey;
    renderGrid({ unreadOnly: true });
    const unreadKey = lastHookCall().resetKey;
    renderGrid({ selection: { type: "all" } });
    expect(allKey).toContain("all:video");
    expect(unreadKey).not.toBe(allKey);
  });

  it("每张卡都拿到与钩子一致的目标语言（否则会出现翻了不显示）", () => {
    state.aiSettings = {
      summaryLanguage: "en",
      autoTranslate: true,
      autoSummary: false,
    };
    renderGrid();
    expect(cardProps.map((props) => props.id)).toEqual(["a", "b"]);
    for (const props of cardProps) {
      expect(props.targetLanguage).toBe("en");
    }
  });

  it("auto 档渲染原版响应式断点（sm 2 / lg 3 / xl 4）", () => {
    videoSettings.columns = "auto";
    const { container } = renderGrid();
    const grid = container.querySelector(".grid");
    expect(grid).toBeTruthy();
    expect(grid!.className).toContain("sm:grid-cols-2");
    expect(grid!.className).toContain("lg:grid-cols-3");
    expect(grid!.className).toContain("xl:grid-cols-4");
    expect(grid!.className).not.toContain("360px");
  });

  it("按 videoColumns 设置渲染对应的固定列数模板（issue #11）", () => {
    for (const columns of [2, 3, 4, 5, 6] as const) {
      videoSettings.columns = columns;
      const { container, unmount } = renderGrid();
      const grid = container.querySelector(".grid");
      expect(grid).toBeTruthy();
      expect(grid!.className).toContain(
        `lg:grid-cols-[repeat(${columns},minmax(0,360px))]`,
      );
      expect(grid!.className).toContain("lg:justify-center");
      unmount();
    }
  });

  it("窄屏两列也不超过 360px：sm 兜底列模板 + 居中，小屏仍单列（issue #11）", () => {
    const { container } = renderGrid();
    const grid = container.querySelector(".grid");
    expect(grid).toBeTruthy();
    expect(grid!.className).toContain(
      "sm:grid-cols-[repeat(2,minmax(0,360px))]",
    );
    expect(grid!.className).toContain("sm:justify-center");
    expect(grid!.className).toContain("grid-cols-1");
  });

  it("加载骨架屏复用同一套列数类名（避免首屏列数与真实网格不一致）", () => {
    state.isLoading = true;
    videoSettings.columns = 2;
    const { container } = renderGrid();
    const grid = container.querySelector(".grid");
    expect(grid).toBeTruthy();
    expect(grid!.className).toContain(
      "lg:grid-cols-[repeat(2,minmax(0,360px))]",
    );
  });

  it("列表布局：单列容器、不渲染 .grid，卡片收到 layout=\"list\"", () => {
    videoSettings.layout = "list";
    const { container } = renderGrid();
    expect(container.querySelector(".grid")).toBeNull();
    const list = container.querySelector(".mx-auto.w-full");
    expect(list).toBeTruthy();
    expect(list!.className).toContain("flex-col");
    expect(cardProps.map((props) => props.layout)).toEqual(["list", "list"]);
  });

  it("网格布局：卡片收到 layout=\"grid\"，仍渲染 .grid", () => {
    videoSettings.layout = "grid";
    const { container } = renderGrid();
    expect(container.querySelector(".grid")).toBeTruthy();
    expect(cardProps.map((props) => props.layout)).toEqual(["grid", "grid"]);
  });

  it("列表布局加载骨架也走单列（不再渲染 .grid）", () => {
    state.isLoading = true;
    videoSettings.layout = "list";
    const { container } = renderGrid();
    expect(container.querySelector(".grid")).toBeNull();
  });

  it("默认「播完自动标已读」不启用列表滚动已读；选滚出顶部 / 看到即已读时启用", () => {
    renderGrid();
    expect(scrollHookCalls.at(-1)).toMatchObject({
      enabled: false,
      deferRemoval: true,
      hasContentRootRef: true,
    });

    videoSettings.readDecision = "scrollPast";
    const { unmount } = renderGrid();
    expect(scrollHookCalls.at(-1)).toMatchObject({
      enabled: true,
      timing: "scrollPast",
      unreadOnly: false,
      deferRemoval: true,
    });
    unmount();

    videoSettings.readDecision = "onVisible";
    renderGrid({ unreadOnly: true });
    const last = scrollHookCalls.at(-1);
    expect(last).toMatchObject({
      enabled: true,
      timing: "onVisible",
      unreadOnly: true,
      deferRemoval: true,
    });
    expect(last?.resetKey).toContain("unread");
  });

  it("列表被详情盖住（isActive=false）时暂停视频滚动已读", () => {
    videoSettings.readDecision = "onVisible";
    render(
      <VideoGrid
        selection={{ type: "all" }}
        contentType="video"
        unreadOnly={false}
        onToggleUnreadOnly={() => undefined}
        onMarkAllRead={() => undefined}
        onSelectEntry={() => undefined}
        isActive={false}
      />,
    );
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

describe("VideoGrid 移动端下拉刷新", () => {
  beforeEach(() => {
    state.entries = [makeEntry("a"), makeEntry("b")];
    state.feeds = [feed];
    state.onRefresh.mockClear();
  });

  it("移动端下拉走 useViewRefresh.onRefresh，详情盖住（isActive=false）时不接管", async () => {
    const { unmount } = render(
      <VideoGrid
        selection={{ type: "all" }}
        contentType="video"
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
      <VideoGrid
        selection={{ type: "all" }}
        contentType="video"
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
