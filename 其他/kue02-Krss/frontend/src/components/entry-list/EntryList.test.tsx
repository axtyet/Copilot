import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import {
  render,
  cleanup,
  act,
  fireEvent,
  screen,
} from "@testing-library/react";
import type { Entry, ListViewType } from "@/types/api";
import { useFilterViewStore } from "@/stores/filter-view-store";
import { resetDeferredRemovals } from "./deferred-removal";

const {
  mockRenderedEntryListItem,
  mockNeedsTranslation,
  mockTranslateArticlesBatch,
  mockCancelAllBatchTranslations,
  mockTranslationActionsGet,
  mockMarkManyAsRead,
  mockRemoveFromUnreadList,
  mockRemoveReadEntriesFromUnreadList,
  mockShowToast,
} = vi.hoisted(() => ({
  mockRenderedEntryListItem: vi.fn(),
  mockNeedsTranslation: vi.fn(() => Promise.resolve(true)),
  mockTranslateArticlesBatch: vi.fn(() => Promise.resolve()),
  mockCancelAllBatchTranslations: vi.fn(),
  // eslint-disable-next-line @typescript-eslint/no-explicit-any
  mockTranslationActionsGet: vi.fn((): any => undefined),
  mockMarkManyAsRead: vi.fn(),
  mockRemoveFromUnreadList: vi.fn(),
  mockRemoveReadEntriesFromUnreadList: vi.fn(),
  mockShowToast: vi.fn(),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string) => key,
  }),
}));

vi.mock("@/hooks/useEntries", () => ({
    useSetNotInterested: () => ({ mutate: vi.fn() }),
    useSetInterested: () => ({ mutate: vi.fn() }),
    useRecommendedCount: () => ({ data: { count: 0 } }),
  useEntriesInfinite: vi.fn(),
  useEntryCount: vi.fn(() => ({ data: undefined })),
  useUnreadCounts: vi.fn(() => ({ data: undefined })),
  useMarkManyAsRead: vi.fn(() => ({ mutate: mockMarkManyAsRead })),
  useRemoveFromUnreadList: vi.fn(() => mockRemoveFromUnreadList),
  useRemoveReadEntriesFromUnreadList: vi.fn(() => mockRemoveReadEntriesFromUnreadList),
  // 键盘快捷键（useEntryHotkeys）会用到这两个；补上以免 mock 缺导出
  useMarkAsRead: vi.fn(() => ({ mutate: vi.fn() })),
  useMarkAsStarred: vi.fn(() => ({ mutate: vi.fn() })),
}));

vi.mock("@/plugins/entry-card-decorations", () => ({
  useEntryCardDecoration: () => "clear",
  getEntryCardDecorationState: () => "clear",
  invalidateEntryCardDecorations: vi.fn(),
  resetEntryCardDecorations: vi.fn(),
}));

vi.mock("@/hooks/useRefreshStatus", () => ({
  // 12-10：中栏刷新进度改读全局状态；单测里不接 query provider，给个空值
  useRefreshStatus: () => undefined,
}));

// 2027-01-01：推荐页右侧刷新按钮改走重排逻辑（GET /entries refresh=true），
// 不再触发订阅刷新；这里只在单测里拦住这三个网络调用，其余 API 保留真实导出。
vi.mock("@/api", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/api")>();
  return {
    ...actual,
    listEntries: vi.fn(async () => ({ entries: [], hasMore: false })),
    refreshFeeds: vi.fn(async () => {}),
    refreshAllFeeds: vi.fn(async () => {}),
  };
});

vi.mock("@/hooks/useFeeds", () => ({
  useFeeds: vi.fn(() => ({ data: [] })),
}));

vi.mock("@/hooks/useFolders", () => ({
  useFolders: vi.fn(() => ({ data: [] })),
}));

vi.mock("@/hooks/useAISettings", () => ({
  useAISettings: vi.fn(),
}));

vi.mock("@/hooks/useGeneralSettings", () => ({
  useGeneralSettings: vi.fn(() => ({ data: { markReadOnScroll: false } })),
}));

vi.mock("@/hooks/useSelection", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/hooks/useSelection")>();
  return {
    ...actual,
    selectionToParams: vi.fn(() => ({})),
  };
});

vi.mock("@/lib/html-utils", () => ({
  stripHtml: (html: string) => html,
}));

vi.mock("@/lib/language-detect-async", () => ({
  needsTranslation: mockNeedsTranslation,
  // 54-10：列表标题/摘要走逐字段判定（EntryList 68xx 处调用），同一份 mock 语义
  needsListTranslation: mockNeedsTranslation,
}));

vi.mock("@/services/translation-service", () => ({
  translateArticlesBatch: mockTranslateArticlesBatch,
  cancelAllBatchTranslations: mockCancelAllBatchTranslations,
}));

vi.mock("@/stores/translation-store", () => ({
  translationActions: {
    get: mockTranslationActionsGet,
    isDisabled: () => false,
    setStatus: vi.fn(),
    getStatus: vi.fn(() => undefined),
    clearStatus: vi.fn(),
  },
}));

// 「可视区域以上没有未读」时要点 toast，这里只替换 showToast，其余导出（useToasts 等）保留真实实现
vi.mock("@/stores/toast-store", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/stores/toast-store")>();
  return { ...actual, showToast: mockShowToast };
});

vi.mock("./EntryListItem", async () => {
  const { forwardRef } = await import("react");

  return {
    EntryListItem: forwardRef<
      HTMLDivElement,
      { entry: Entry; "data-index"?: number; "data-entry-id"?: string }
    >(function MockEntryListItem(
      { entry, "data-index": dataIndex, "data-entry-id": dataEntryId },
      ref,
    ) {
      mockRenderedEntryListItem(entry.id);
      return (
        <div ref={ref} data-index={dataIndex} data-entry-id={dataEntryId} />
      );
    }),
  };
});

vi.mock("./EntryListHeader", () => ({
  // 把头部未读数摊到 DOM 上，便于断言「文件夹子树」的计数口径；
  // titleHint / unreadOnly 摊到 data-*，供推荐视图测试断言。
  EntryListHeader: ({
    title,
    unreadCount,
    titleHint,
    unreadOnly,
    onToggleUnreadOnly,
    starredActive,
    starredViewOnly,
    starredCount,
    onToggleStarred,
    onToggleStarredViewOnly,
    onMarkAllRead,
    onRefresh,
    refreshKind,
  }: {
    title: string;
    unreadCount: number;
    titleHint?: string;
    unreadOnly?: boolean;
    onToggleUnreadOnly?: () => void;
    starredActive?: boolean;
    starredViewOnly?: boolean;
    starredCount?: number;
    onToggleStarred?: () => void;
    onToggleStarredViewOnly?: () => void;
    onMarkAllRead?: () => void;
    onRefresh?: () => void;
    refreshKind?: "feeds" | "ranking";
  }) => (
    <div>
      <div data-testid="header-unread">{unreadCount}</div>
      <div
        data-testid="header-props"
        data-title={title}
        data-hint={titleHint ?? ""}
        data-unread-only={String(Boolean(unreadOnly))}
        data-starred-active={String(Boolean(starredActive))}
        data-starred-count={String(starredCount ?? 0)}
        data-has-star-toggle={String(Boolean(onToggleStarred))}
        data-has-star-view-filter={String(Boolean(onToggleStarredViewOnly))}
        data-starred-view-only={String(Boolean(starredViewOnly))}
        data-refresh-kind={refreshKind ?? ""}
      />
      <button
        data-testid="header-refresh"
        onClick={() => onRefresh?.()}
      />
      <button
        data-testid="toggle-unread-only"
        onClick={() => onToggleUnreadOnly?.()}
      />
      <button
        data-testid="toggle-starred"
        onClick={() => onToggleStarred?.()}
      />
      <button
        data-testid="header-mark-all-read"
        onClick={() => onMarkAllRead?.()}
      />
    </div>
  ),
}));

// inoreader 行本体依赖大量真实 hook（菜单/过滤/插件…），本文件只验证
// 「非虚拟分支外层带 data-index（供翻译排队扫描）」，故换成最简桩：
// 根元素带 data-entry-id（与真实行一致，供滚动/标读逻辑用）。
vi.mock("./ArticlePlainList", () => ({
  ArticlePlainListRow: ({ entry }: { entry: Entry }) => (
    <div data-entry-id={entry.id} data-testid="article-plain-row" />
  ),
}));

// 通知视图的时间线：单测只关心「哪个视图走哪条分支 + 设置有没有透传」，
// 时间线内部的行为由 NotificationTimeline.test.tsx 自己覆盖。
vi.mock("./NotificationTimeline", () => ({
  NotificationTimeline: ({
    entries,
    granularity,
    collapse,
    timeBasis,
    autoSingleSide,
  }: {
    entries: Entry[];
    granularity: string;
    collapse: string;
    timeBasis?: string;
    autoSingleSide?: boolean;
  }) => (
    <div
      data-testid="notification-timeline"
      data-variant="timeline"
      data-granularity={granularity}
      data-collapse={collapse}
      data-time-basis={timeBasis}
      data-auto-single-side={autoSingleSide === false ? "off" : "on"}
      data-entry-ids={entries.map((entry) => entry.id).join(",")}
    />
  ),
}));
vi.mock("./NotificationCards", () => ({
  NotificationCards: ({
    entries,
    granularity,
    collapse,
    timeBasis,
    autoSingleSide,
  }: {
    entries: Entry[];
    granularity: string;
    collapse: string;
    timeBasis?: string;
    autoSingleSide?: boolean;
  }) => (
    <div
      data-testid="notification-timeline"
      data-variant="cards"
      data-granularity={granularity}
      data-collapse={collapse}
      data-time-basis={timeBasis}
      data-auto-single-side={autoSingleSide === false ? "off" : "on"}
      data-entry-ids={entries.map((entry) => entry.id).join(",")}
    />
  ),
}));

import { EntryList } from "./EntryList";
import { listEntries, refreshAllFeeds, refreshFeeds } from "@/api";
import { setUISetting } from "@/hooks/useUISettings";
import { entryListScrollPositions } from "./scroll-key";
import { useEntriesInfinite, useEntryCount, useUnreadCounts } from "@/hooks/useEntries";
import { useFeeds } from "@/hooks/useFeeds";
import { useFolders } from "@/hooks/useFolders";
import { selectionToParams } from "@/hooks/useSelection";
import { useAISettings } from "@/hooks/useAISettings";
import { useGeneralSettings } from "@/hooks/useGeneralSettings";

function makeEntry(id: string): Entry {
  return {
    id,
    feedId: "feed-1",
    title: `Title ${id}`,
    content: `<p>Content for entry ${id}</p>`,
    read: false,
    starred: false,
    muted: false,
    createdAt: "2024-01-01T00:00:00Z",
    updatedAt: "2024-01-01T00:00:00Z",
  };
}

const allEntries = ["1", "2", "3", "4", "5"].map(makeEntry);

const defaultProps = {
  selection: { type: "all" as const },
  selectedEntryId: null as string | null,
  onSelectEntry: vi.fn(),
  onMarkAllRead: vi.fn(),
  unreadOnly: false,
  onToggleUnreadOnly: vi.fn(),
  contentType: "article" as const,
};

async function flushTranslationScheduling() {
  await act(async () => {
    await Promise.resolve();
    await Promise.resolve();
  });
}

async function runBatchTimer() {
  await flushTranslationScheduling();
  await act(async () => {
    vi.advanceTimersByTime(500);
  });
}

function installScrollMarkObserver({
  leaveFromTop = true,
  entryHeight = 40,
}: {
  leaveFromTop?: boolean;
  entryHeight?: number;
} = {}) {
  globalThis.IntersectionObserver = class {
    private callback: IntersectionObserverCallback;

    constructor(callback: IntersectionObserverCallback) {
      this.callback = callback;
    }

    observe = (target: Element) => {
      const element = target as HTMLElement;
      if (!element.dataset.entryId) return;

      Object.defineProperty(element, "offsetHeight", {
        configurable: true,
        value: entryHeight,
      });
      element.getBoundingClientRect = () => ({
        x: 0,
        y: leaveFromTop ? -entryHeight : 120,
        width: 300,
        height: entryHeight,
        top: leaveFromTop ? -entryHeight : 120,
        bottom: leaveFromTop ? 0 : 160,
        left: 0,
        right: 300,
        toJSON: () => ({}),
      });

      this.callback(
        [
          {
            isIntersecting: true,
            target: element,
          } as IntersectionObserverEntry,
          {
            isIntersecting: false,
            target: element,
            boundingClientRect: { bottom: leaveFromTop ? 0 : 160 },
            rootBounds: { top: 10 },
          } as IntersectionObserverEntry,
        ],
        this as unknown as IntersectionObserver,
      );
    };

    disconnect = vi.fn();
    unobserve = vi.fn();
    takeRecords = () => [];
    root = null;
    rootMargin = "";
    thresholds = [];
  } as unknown as typeof IntersectionObserver;
}

function installGraceOnlyScrollMarkObserver() {
  const installedAt = Date.now();
  globalThis.IntersectionObserver = class {
    private callback: IntersectionObserverCallback;

    constructor(callback: IntersectionObserverCallback) {
      this.callback = callback;
    }

    observe = (target: Element) => {
      const element = target as HTMLElement;
      if (!element.dataset.entryId || Date.now() - installedAt >= 1000) return;

      Object.defineProperty(element, "offsetHeight", {
        configurable: true,
        value: 40,
      });
      element.getBoundingClientRect = () => ({
        x: 0,
        y: -40,
        width: 300,
        height: 40,
        top: -40,
        bottom: 0,
        left: 0,
        right: 300,
        toJSON: () => ({}),
      });

      this.callback(
        [
          {
            isIntersecting: true,
            target: element,
          } as IntersectionObserverEntry,
          {
            isIntersecting: false,
            target: element,
            boundingClientRect: { bottom: 0 },
            rootBounds: { top: 10 },
          } as IntersectionObserverEntry,
        ],
        this as unknown as IntersectionObserver,
      );
    };

    disconnect = vi.fn();
    unobserve = vi.fn();
    takeRecords = () => [];
    root = null;
    rootMargin = "";
    thresholds = [];
  } as unknown as typeof IntersectionObserver;
}

async function flushMarkReadBatch() {
  await act(async () => {
    vi.advanceTimersByTime(1000);
    await Promise.resolve();
  });
  await act(async () => {
    vi.advanceTimersByTime(200);
    await Promise.resolve();
  });
}

describe("EntryList translation scheduling", () => {
  let originalIntersectionObserver: typeof IntersectionObserver | undefined;

  beforeEach(() => {
    vi.useFakeTimers();
    vi.clearAllMocks();
    entryListScrollPositions.clear();
    resetDeferredRemovals();
    useFilterViewStore.getState().setMutedOnly(false);
    // 2026-12-24：已读判定改为按视图存 readDecisionByView；默认滚动类为 clickOnly
    setUISetting("readDecisionByView", {});
    setUISetting("scrollReadByView", {
      article: "inherit",
      picture: "inherit",
      notification: "inherit",
      social: "inherit",
      video: "inherit",
      podcast: "inherit",
    });
    setUISetting("scrollReadTimingByView", {
      article: "scrollPast",
      picture: "scrollPast",
      notification: "scrollPast",
      social: "scrollPast",
      video: "scrollPast",
      podcast: "scrollPast",
    });
    setUISetting("scrollReadDeferRemoval", true);

    mockRenderedEntryListItem.mockReset();
    mockNeedsTranslation.mockResolvedValue(true);
    mockTranslationActionsGet.mockReturnValue(undefined);
    vi.mocked(useGeneralSettings).mockReturnValue({
      data: { markReadOnScroll: false },
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
    } as any);

    originalIntersectionObserver = globalThis.IntersectionObserver;
    globalThis.IntersectionObserver = class {
      private callback: IntersectionObserverCallback;

      constructor(callback: IntersectionObserverCallback) {
        this.callback = callback;
      }

      observe = (target: Element) => {
        const index = Number((target as HTMLElement).dataset.index);
        if (index <= 1) {
          this.callback(
            [{ isIntersecting: true, target } as IntersectionObserverEntry],
            this as unknown as IntersectionObserver,
          );
        }
      };

      disconnect = vi.fn();
      unobserve = vi.fn();
      takeRecords = () => [];
      root = null;
      rootMargin = "";
      thresholds = [];
    } as unknown as typeof IntersectionObserver;

    vi.mocked(useEntriesInfinite).mockReturnValue({
      data: { pages: [{ entries: allEntries, hasMore: false }] },
      fetchNextPage: vi.fn(),
      hasNextPage: false,
      isFetchingNextPage: false,
      isLoading: false,
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
    } as any);

    vi.mocked(useAISettings).mockReturnValue({
      data: { autoTranslate: true, summaryLanguage: "zh-CN" },
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
    } as any);
  });

  afterEach(() => {
    cleanup();
    globalThis.IntersectionObserver = originalIntersectionObserver!;
    vi.useRealTimers();
  });

  it("移动端文档滚动使用固定顶栏并覆盖顶部合成间隙", () => {
    render(<EntryList {...defaultProps} isMobile isActive={false} />);

    const header = screen.getByTestId("entry-list-header");
    expect(header.classList.contains("fixed")).toBe(true);
    expect(header.classList.contains("inset-x-0")).toBe(true);
    expect(header.classList.contains("top-0")).toBe(true);
    expect(header.classList.contains("sticky")).toBe(false);

    const backdrop = header.querySelector('[aria-hidden="true"]');
    expect(backdrop?.classList.contains("-top-2")).toBe(true);
    expect(backdrop?.classList.contains("bg-background")).toBe(true);
    expect(
      header.nextElementSibling?.classList.contains(
        "h-[calc(2.75rem+env(safe-area-inset-top))]",
      ),
    ).toBe(true);
  });

  it("会为可视区外的选中文章安排翻译", async () => {
    render(<EntryList {...defaultProps} selectedEntryId="4" />);

    await runBatchTimer();

    expect(mockTranslateArticlesBatch).toHaveBeenCalled();
    const calledArticles =
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
      (mockTranslateArticlesBatch.mock.calls[0] as any[])[0] as Array<{
        id: string;
      }>;
    const ids = calledArticles.map((article) => article.id);
    expect(ids).toContain("4");
    expect(ids).toContain("1");
    expect(ids).toContain("2");
  });

  it("选中文章已在可视区时不会重复安排", async () => {
    render(<EntryList {...defaultProps} selectedEntryId="1" />);

    await runBatchTimer();

    expect(mockTranslateArticlesBatch).toHaveBeenCalled();
    const calledArticles =
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
      (mockTranslateArticlesBatch.mock.calls[0] as any[])[0] as Array<{
        id: string;
      }>;
    const ids = calledArticles.map((article) => article.id);
    expect(ids.filter((id) => id === "1")).toHaveLength(1);
  });

  it("非虚拟（移动端合列）的 inoreader 行外层带 data-index，供翻译排队扫描", () => {
    setUISetting("articleLayout", "inoreader");
    setUISetting("articlePushDirection", "down");
    try {
      const { container } = render(
        <EntryList
          {...defaultProps}
          isMobile
          renderInlineContent={() => <div data-testid="inline-pane" />}
        />,
      );

      const list = container.querySelector(
        '[data-testid="article-plain-list"]',
      );
      expect(list).not.toBeNull();

      // 每行外层包裹 div 带绝对下标（从 0 起），行本体在其内部
      const firstWrapper = list?.querySelector('[data-index="0"]');
      expect(firstWrapper).not.toBeNull();
      expect(
        firstWrapper?.querySelector('[data-entry-id="1"]'),
      ).not.toBeNull();

      // 同一元素只带一个 data-index，不会重复命中导致同一行被翻两次
      expect(container.querySelectorAll('[data-index="0"]')).toHaveLength(1);
    } finally {
      setUISetting("articleLayout", "list");
      setUISetting("articlePushDirection", "right");
    }
  });

  it("没有选中文章时只翻译可视项", async () => {
    render(<EntryList {...defaultProps} selectedEntryId={null} />);

    await runBatchTimer();

    expect(mockTranslateArticlesBatch).toHaveBeenCalled();
    const calledArticles =
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
      (mockTranslateArticlesBatch.mock.calls[0] as any[])[0] as Array<{
        id: string;
      }>;
    const ids = calledArticles.map((article) => article.id);
    expect(ids).toEqual(expect.arrayContaining(["1", "2"]));
    expect(ids).not.toContain("3");
    expect(ids).not.toContain("4");
    expect(ids).not.toContain("5");
  });

  it("自动翻译关闭时不会发起批量翻译", () => {
    vi.mocked(useAISettings).mockReturnValue({
      data: { autoTranslate: false, summaryLanguage: "zh-CN" },
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
    } as any);

    render(<EntryList {...defaultProps} selectedEntryId="4" />);
    vi.advanceTimersByTime(500);

    expect(mockTranslateArticlesBatch).not.toHaveBeenCalled();
  });

  it("批量翻译失败后在冷却期内不再重排，冷却过后允许重试", async () => {
    mockTranslationActionsGet.mockReturnValue(undefined);

    const { rerender } = render(
      <EntryList {...defaultProps} selectedEntryId={null} />,
    );

    await runBatchTimer();

    // 首批可视项 1、2 翻译后拿不到译文 → 记为失败并进入 5 分钟冷却
    expect(mockTranslateArticlesBatch).toHaveBeenCalledTimes(1);
    mockTranslateArticlesBatch.mockClear();

    // 冷却期内：切换到选中 3，只应翻译 3，不得重排失败的 1、2
    rerender(<EntryList {...defaultProps} selectedEntryId="3" />);
    await runBatchTimer();

    expect(mockTranslateArticlesBatch).toHaveBeenCalledTimes(1);
    const coolIds = (
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
      (mockTranslateArticlesBatch.mock.calls[0] as any[])[0] as Array<{
        id: string;
      }>
    ).map((article) => article.id);
    expect(coolIds).toContain("3");
    expect(coolIds).not.toContain("1");
    expect(coolIds).not.toContain("2");

    // 冷却期（5 分钟）过后：失败的 1、2 允许重试
    mockTranslateArticlesBatch.mockClear();
    vi.advanceTimersByTime(5 * 60 * 1000 + 1000);
    rerender(<EntryList {...defaultProps} selectedEntryId={null} />);
    await runBatchTimer();

    expect(mockTranslateArticlesBatch).toHaveBeenCalledTimes(1);
    const retryIds = (
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
      (mockTranslateArticlesBatch.mock.calls[0] as any[])[0] as Array<{
        id: string;
      }>
    ).map((article) => article.id);
    expect(retryIds).toEqual(expect.arrayContaining(["1", "2"]));
  });

  it("已成功翻译的文章不会重复进入批量队列", async () => {
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    (mockTranslationActionsGet as any).mockImplementation((id: string) => {
      if (id === "1" || id === "2") {
        return {
          title: "translated",
          summary: "translated summary",
          content: null,
        };
      }
      return undefined;
    });

    const { rerender } = render(
      <EntryList {...defaultProps} selectedEntryId={null} />,
    );

    await runBatchTimer();

    expect(mockTranslateArticlesBatch).toHaveBeenCalledTimes(1);
    mockTranslateArticlesBatch.mockClear();

    rerender(<EntryList {...defaultProps} selectedEntryId="3" />);

    await runBatchTimer();

    expect(mockTranslateArticlesBatch).toHaveBeenCalledTimes(1);
    const calledArticles =
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
      (mockTranslateArticlesBatch.mock.calls[0] as any[])[0] as Array<{
        id: string;
      }>;
    const ids = calledArticles.map((article) => article.id);
    expect(ids).not.toContain("1");
    expect(ids).not.toContain("2");
    expect(ids).toContain("3");
  });

  it("分页有重复文章时只会安排一次翻译", async () => {
    vi.mocked(useEntriesInfinite).mockReturnValue({
      data: {
        pages: [
          { entries: [makeEntry("1"), makeEntry("2")], hasMore: true },
          { entries: [makeEntry("2"), makeEntry("3")], hasMore: false },
        ],
      },
      fetchNextPage: vi.fn(),
      hasNextPage: false,
      isFetchingNextPage: false,
      isLoading: false,
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
    } as any);

    render(<EntryList {...defaultProps} selectedEntryId={null} />);

    await runBatchTimer();

    expect(mockTranslateArticlesBatch).toHaveBeenCalledTimes(1);
    const calledArticles =
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
      (mockTranslateArticlesBatch.mock.calls[0] as any[])[0] as Array<{
        id: string;
      }>;
    expect(calledArticles.map((article) => article.id)).toEqual(["1", "2"]);
  });

  it("滚动接近底部时加载下一页", () => {
    const fetchNextPage = vi.fn();
    vi.mocked(useEntriesInfinite).mockReturnValue({
      data: { pages: [{ entries: allEntries, hasMore: true }] },
      fetchNextPage,
      hasNextPage: true,
      isFetchingNextPage: false,
      isLoading: false,
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
    } as any);

    render(<EntryList {...defaultProps} />);

    const viewport = screen.getByTestId("entry-list-viewport");
    Object.defineProperties(viewport, {
      scrollHeight: { configurable: true, value: 2000 },
      clientHeight: { configurable: true, value: 1000 },
      scrollTop: { configurable: true, value: 500 },
    });

    fireEvent.scroll(viewport);

    expect(fetchNextPage).toHaveBeenCalled();
  });

  it("切换列表时不会用新位置覆盖旧列表位置", () => {
    entryListScrollPositions.set("all:article:starred", 40);
    const { rerender } = render(<EntryList {...defaultProps} />);
    const viewport = screen.getByTestId("entry-list-viewport");
    Object.defineProperty(viewport, "scrollTop", {
      configurable: true,
      writable: true,
      value: 300,
    });
    fireEvent.scroll(viewport);

    rerender(<EntryList {...defaultProps} selection={{ type: "all", starred: true }} />);

    expect(entryListScrollPositions.get("all:article")).toBe(300);
    expect(viewport.scrollTop).toBe(40);
  });

  it("开启滚动标已读后，条目滚出顶部时批量标为已读", async () => {
    setUISetting("readDecisionByView", { article: "scrollPast" });
    installScrollMarkObserver();

    render(<EntryList {...defaultProps} unreadOnly />);

    await flushMarkReadBatch();

    expect(mockMarkManyAsRead).toHaveBeenCalledWith(
      { ids: ["1", "2", "3", "4", "5"], read: true, skipInvalidate: true },
      expect.objectContaining({
        onSuccess: expect.any(Function),
        onError: expect.any(Function),
      }),
    );
  });

  it("按视图已读判定为「滚出顶部」时滚动标已读", async () => {
    vi.mocked(useGeneralSettings).mockReturnValue({
      data: { markReadOnScroll: false },
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
    } as any);
    setUISetting("readDecisionByView", { article: "scrollPast" });
    installScrollMarkObserver();
    mockMarkManyAsRead.mockClear();

    try {
      render(<EntryList {...defaultProps} unreadOnly />);
      await flushMarkReadBatch();

      expect(mockMarkManyAsRead).toHaveBeenCalledWith(
        { ids: ["1", "2", "3", "4", "5"], read: true, skipInvalidate: true },
        expect.objectContaining({ onSuccess: expect.any(Function) }),
      );
    } finally {
      setUISetting("readDecisionByView", {});
    }
  });

  it("按视图已读判定为「点开才标已读」时不随滚动标已读", async () => {
    setUISetting("readDecisionByView", { article: "scrollPast" });
    setUISetting("readDecisionByView", { article: "clickOnly" });
    installScrollMarkObserver();
    mockMarkManyAsRead.mockClear();

    try {
      render(<EntryList {...defaultProps} unreadOnly />);
      await flushMarkReadBatch();

      expect(mockMarkManyAsRead).not.toHaveBeenCalled();
    } finally {
      setUISetting("readDecisionByView", {});
    }
  });

  it("滚动标已读底部填充只在自然内容溢出时使用滚动容器高度", async () => {
    setUISetting("readDecisionByView", { article: "scrollPast" });
    const previousClientHeight = Object.getOwnPropertyDescriptor(
      HTMLElement.prototype,
      "clientHeight",
    );
    const previousScrollHeight = Object.getOwnPropertyDescriptor(
      HTMLElement.prototype,
      "scrollHeight",
    );

    try {
      Object.defineProperties(HTMLElement.prototype, {
        clientHeight: {
          configurable: true,
          get() {
            return this instanceof HTMLElement &&
              this.dataset.testid === "entry-list-viewport"
              ? 240
              : 0;
          },
        },
        scrollHeight: {
          configurable: true,
          get() {
            return this instanceof HTMLElement &&
              this.dataset.testid === "entry-list-viewport"
              ? 360
              : 0;
          },
        },
      });

      render(<EntryList {...defaultProps} />);
      await act(async () => {
        await Promise.resolve();
      });

      const viewport = screen.getByTestId("entry-list-viewport");
      const spacer = viewport.querySelector(
        '[data-testid="scroll-read-end-padding"]',
      ) as HTMLElement | null;
      expect(spacer?.style.height).toBe("240px");
    } finally {
      if (previousClientHeight) {
        Object.defineProperty(
          HTMLElement.prototype,
          "clientHeight",
          previousClientHeight,
        );
      } else {
        delete (HTMLElement.prototype as { clientHeight?: number })
          .clientHeight;
      }
      if (previousScrollHeight) {
        Object.defineProperty(
          HTMLElement.prototype,
          "scrollHeight",
          previousScrollHeight,
        );
      } else {
        delete (HTMLElement.prototype as { scrollHeight?: number })
          .scrollHeight;
      }
    }
  });

  it("滚动标已读不会给短列表额外制造滚动条", async () => {
    setUISetting("readDecisionByView", { article: "scrollPast" });
    vi.mocked(useEntriesInfinite).mockReturnValue({
      data: {
        pages: [{ entries: [makeEntry("1"), makeEntry("2")], hasMore: false }],
      },
      fetchNextPage: vi.fn(),
      hasNextPage: false,
      isFetchingNextPage: false,
      isLoading: false,
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
    } as any);
    const previousClientHeight = Object.getOwnPropertyDescriptor(
      HTMLElement.prototype,
      "clientHeight",
    );
    const previousScrollHeight = Object.getOwnPropertyDescriptor(
      HTMLElement.prototype,
      "scrollHeight",
    );

    try {
      Object.defineProperties(HTMLElement.prototype, {
        clientHeight: {
          configurable: true,
          get() {
            return this instanceof HTMLElement &&
              this.dataset.testid === "entry-list-viewport"
              ? 240
              : 0;
          },
        },
        scrollHeight: {
          configurable: true,
          get() {
            return this instanceof HTMLElement &&
              this.dataset.testid === "entry-list-viewport"
              ? 160
              : 0;
          },
        },
      });

      render(<EntryList {...defaultProps} />);
      await act(async () => {
        await Promise.resolve();
      });

      const viewport = screen.getByTestId("entry-list-viewport");
      expect(
        viewport.querySelector('[data-testid="scroll-read-end-padding"]'),
      ).toBeNull();
    } finally {
      if (previousClientHeight) {
        Object.defineProperty(
          HTMLElement.prototype,
          "clientHeight",
          previousClientHeight,
        );
      } else {
        delete (HTMLElement.prototype as { clientHeight?: number })
          .clientHeight;
      }
      if (previousScrollHeight) {
        Object.defineProperty(
          HTMLElement.prototype,
          "scrollHeight",
          previousScrollHeight,
        );
      } else {
        delete (HTMLElement.prototype as { scrollHeight?: number })
          .scrollHeight;
      }
    }
  });

  it("移动端短列表不会因页面最小高度追加底部空白", async () => {
    setUISetting("readDecisionByView", { article: "scrollPast" });
    vi.mocked(useEntriesInfinite).mockReturnValue({
      data: {
        pages: [{ entries: [makeEntry("1"), makeEntry("2")], hasMore: false }],
      },
      fetchNextPage: vi.fn(),
      hasNextPage: false,
      isFetchingNextPage: false,
      isLoading: false,
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
    } as any);
    const originalClientHeight = Object.getOwnPropertyDescriptor(
      document.documentElement,
      "clientHeight",
    );
    const originalScrollHeight = Object.getOwnPropertyDescriptor(
      HTMLElement.prototype,
      "scrollHeight",
    );
    const originalScrollTo = window.scrollTo;

    try {
      Object.defineProperty(document.documentElement, "clientHeight", {
        configurable: true,
        value: 800,
      });
      Object.defineProperty(HTMLElement.prototype, "scrollHeight", {
        configurable: true,
        get() {
          return this instanceof HTMLElement &&
            this.dataset.testid === "entry-list-viewport"
            ? 160
            : 800;
        },
      });
      window.scrollTo = vi.fn();

      render(<EntryList {...defaultProps} isMobile />);
      await act(async () => Promise.resolve());

      const viewport = screen.getByTestId("entry-list-viewport");
      expect(
        viewport.querySelector('[data-testid="scroll-read-end-padding"]'),
      ).toBeNull();
    } finally {
      if (originalClientHeight) {
        Object.defineProperty(
          document.documentElement,
          "clientHeight",
          originalClientHeight,
        );
      } else {
        Reflect.deleteProperty(document.documentElement, "clientHeight");
      }
      if (originalScrollHeight) {
        Object.defineProperty(
          HTMLElement.prototype,
          "scrollHeight",
          originalScrollHeight,
        );
      } else {
        Reflect.deleteProperty(HTMLElement.prototype, "scrollHeight");
      }
      window.scrollTo = originalScrollTo;
    }
  });

  it("列表数据变化后的静默窗口内不会滚动标已读", async () => {
    setUISetting("readDecisionByView", { article: "scrollPast" });
    installScrollMarkObserver();

    render(<EntryList {...defaultProps} unreadOnly />);

    await act(async () => {
      vi.advanceTimersByTime(999);
      await Promise.resolve();
    });
    expect(mockMarkManyAsRead).not.toHaveBeenCalled();

    await act(async () => {
      vi.advanceTimersByTime(1);
      await Promise.resolve();
    });
    await act(async () => {
      vi.advanceTimersByTime(200);
      await Promise.resolve();
    });

    expect(mockMarkManyAsRead).toHaveBeenCalled();
  });

  it("静默窗口内发生的首次滚动会在窗口结束后标已读", async () => {
    setUISetting("readDecisionByView", { article: "scrollPast" });
    installGraceOnlyScrollMarkObserver();

    render(<EntryList {...defaultProps} unreadOnly />);

    await flushMarkReadBatch();

    expect(mockMarkManyAsRead).toHaveBeenCalledWith(
      { ids: ["1", "2", "3", "4", "5"], read: true, skipInvalidate: true },
      expect.any(Object),
    );
  });

  it("关闭滚动标已读时不会触发标记", async () => {
    installScrollMarkObserver();

    render(<EntryList {...defaultProps} unreadOnly />);

    await flushMarkReadBatch();

    expect(mockMarkManyAsRead).not.toHaveBeenCalled();
  });

  it("已读条目不会被滚动标记", async () => {
    setUISetting("readDecisionByView", { article: "scrollPast" });
    vi.mocked(useEntriesInfinite).mockReturnValue({
      data: {
        pages: [
          { entries: [{ ...makeEntry("1"), read: true }], hasMore: false },
        ],
      },
      fetchNextPage: vi.fn(),
      hasNextPage: false,
      isFetchingNextPage: false,
      isLoading: false,
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
    } as any);
    installScrollMarkObserver();

    render(<EntryList {...defaultProps} unreadOnly />);

    await flushMarkReadBatch();

    expect(mockMarkManyAsRead).not.toHaveBeenCalled();
  });

  it("当前可视范围内没有未读时，点列表尾按钮弹提示且不批量标记", async () => {
    // 范围是「列表顶部到可视区最后一条」；把这一屏都设成已读，就没有可标的。
    vi.mocked(useEntriesInfinite).mockReturnValue({
      data: {
        pages: [
          { entries: [{ ...makeEntry("1"), read: true }], hasMore: false },
        ],
      },
      fetchNextPage: vi.fn(),
      hasNextPage: false,
      isFetchingNextPage: false,
      isLoading: false,
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
    } as any);

    render(<EntryList {...defaultProps} />);

    const footer = screen.getByTestId("mark-all-read-footer");
    fireEvent.click(footer);

    expect(mockMarkManyAsRead).not.toHaveBeenCalled();
    expect(mockShowToast).toHaveBeenCalledWith(
      "entry.mark_above_visible_no_unread",
    );
  });

  it("列表尾按钮文案改为「以上全部标记为已读」", () => {
    render(<EntryList {...defaultProps} />);

    expect(
      screen.getByTestId("mark-all-read-footer").textContent,
    ).toContain("entry.mark_above_all_read");
  });

  it("内容超出一屏且无下一页时，即使没开滚动标已读也预留约半屏底部空白", async () => {
    vi.mocked(useGeneralSettings).mockReturnValue({
      data: { markReadOnScroll: false },
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
    } as any);
    const previousClientHeight = Object.getOwnPropertyDescriptor(
      HTMLElement.prototype,
      "clientHeight",
    );
    const previousScrollHeight = Object.getOwnPropertyDescriptor(
      HTMLElement.prototype,
      "scrollHeight",
    );

    try {
      Object.defineProperties(HTMLElement.prototype, {
        clientHeight: {
          configurable: true,
          get() {
            return this instanceof HTMLElement &&
              this.dataset.testid === "entry-list-viewport"
              ? 240
              : 0;
          },
        },
        scrollHeight: {
          configurable: true,
          get() {
            return this instanceof HTMLElement &&
              this.dataset.testid === "entry-list-viewport"
              ? 360
              : 0;
          },
        },
      });

      render(<EntryList {...defaultProps} />);
      await act(async () => {
        await Promise.resolve();
      });

      const spacer = screen
        .getByTestId("entry-list-viewport")
        .querySelector(
          '[data-testid="scroll-read-end-padding"]',
        ) as HTMLElement | null;
      // 240 * 0.4 = 96
      expect(spacer?.style.height).toBe("96px");
    } finally {
      if (previousClientHeight) {
        Object.defineProperty(
          HTMLElement.prototype,
          "clientHeight",
          previousClientHeight,
        );
      } else {
        Reflect.deleteProperty(HTMLElement.prototype, "clientHeight");
      }
      if (previousScrollHeight) {
        Object.defineProperty(
          HTMLElement.prototype,
          "scrollHeight",
          previousScrollHeight,
        );
      } else {
        Reflect.deleteProperty(HTMLElement.prototype, "scrollHeight");
      }
    }
  });

  it("有未读时，点列表尾按钮标记「列表顶部到可视区最后一条」的未读条目", async () => {
    const requestAnimationFrameMock = vi
      .spyOn(globalThis, "requestAnimationFrame")
      .mockImplementation((callback: FrameRequestCallback) => {
        callback(0);
        return 1;
      });

    render(<EntryList {...defaultProps} />);

    const viewport = screen.getByTestId("entry-list-viewport");
    const rows = Array.from(
      viewport.querySelectorAll<HTMLElement>("[data-entry-id]"),
    );
    expect(rows.length).toBe(5);

    // 模拟前两行已滚出屏幕上方、第三行起仍可见。新语义是「整屏 + 它上面的」，
    // 可视区最后一条 = 下标 2（行 3），故 0..2 的未读都要标（三条）。
    rows.forEach((row, index) => {
      const bottom = (index - 2) * 40;
      const top = bottom - 40;
      Object.defineProperty(row, "getBoundingClientRect", {
        configurable: true,
        value: () => ({
          top,
          bottom,
          height: 40,
          left: 0,
          right: 300,
          width: 300,
          x: 0,
          y: top,
          toJSON: () => ({}),
        }),
      });
    });

    act(() => {
      fireEvent.scroll(viewport);
    });

    fireEvent.click(screen.getByTestId("mark-all-read-footer"));

    expect(mockMarkManyAsRead).toHaveBeenCalledWith({
      ids: ["1", "2", "3"],
      read: true,
    });
    expect(mockShowToast).not.toHaveBeenCalled();

    requestAnimationFrameMock.mockRestore();
  });

  it("移动端空态撑满内容区，不会缩成一行贴在顶部", async () => {
    // 移动端是 document 滚动，外层容器只有 min-height，h-full 的百分比解析不出来；
    // 少了 min-h 兜底时空态会塌到内容高度贴顶（实测 centerY=90 / 视口 844）。
    vi.mocked(useEntriesInfinite).mockReturnValue({
      data: { pages: [{ entries: [], hasMore: false }] },
      fetchNextPage: vi.fn(),
      hasNextPage: false,
      isFetchingNextPage: false,
      isLoading: false,
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
    } as any);
    render(<EntryList {...defaultProps} isMobile />);

    const text = screen.getByText("entry_list.no_articles");
    const root = text.parentElement!;
    // 移动端（document 滚动）才补 min-h；数值扣掉顶部头部占位 + 底部 Tab，让空态中心落在可视区正中。
    expect(root.className).toContain(
      "min-h-[calc(var(--app-dvh)-2.75rem-3.5rem)]",
    );
    // 桌面（element 滚动）不应带 min-h —— 靠父级 flex-1 的确定高度 + h-full 居中。
    cleanup();
    render(<EntryList {...defaultProps} isMobile={false} />);
    const desktopText = screen.getByText("entry_list.no_articles");
    expect(desktopText.parentElement!.className).not.toContain("min-h-[calc(var(--app-dvh)");
  });

  const emptyStateCases: Array<[ListViewType, string]> = [
    ["article", "entry_list.no_articles"],
    ["picture", "entry_list.no_pictures"],
    ["notification", "entry_list.no_notifications"],
    ["social", "entry_list.no_social"],
    ["video", "entry_list.no_videos"],
    ["podcast", "entry_list.no_podcasts"],
    ["recommended", "recommended.empty"],
  ];

  it.each(emptyStateCases)(
    "空列表时按视图类型显示对应空态文案：%s",
    (contentType, expectedMessageKey) => {
      vi.mocked(useEntriesInfinite).mockReturnValue({
        data: { pages: [{ entries: [], hasMore: false }] },
        fetchNextPage: vi.fn(),
        hasNextPage: false,
        isFetchingNextPage: false,
        isLoading: false,
        // eslint-disable-next-line @typescript-eslint/no-explicit-any
      } as any);

      render(<EntryList {...defaultProps} contentType={contentType} />);

      expect(screen.getByText(expectedMessageKey)).toBeDefined();
    },
  );

  it("移动端（window 滚动）也能测出可视区，标「顶部到可视区最后一条」未读", async () => {
    // 移动端走 document 滚动：容器自身不滚、容器 top 随内容同幅上移，
    // 旧实现只监听容器 scroll 并用容器 top 当基准 → firstVisibleIndex 恒 0。
    const requestAnimationFrameMock = vi
      .spyOn(globalThis, "requestAnimationFrame")
      .mockImplementation((callback: FrameRequestCallback) => {
        callback(0);
        return 1;
      });

    // document 模式的视口底用 documentElement.clientHeight || window.innerHeight；
    // jsdom 里前者为 0、后者默认 768 会让 5 行全算可见，把它压到 1 让范围确定（行 3 是最后一条）。
    const innerHeightSpy = vi
      .spyOn(window, "innerHeight", "get")
      .mockReturnValue(0);

    render(<EntryList {...defaultProps} isMobile />);

    const viewport = screen.getByTestId("entry-list-viewport");
    const rows = Array.from(
      viewport.querySelectorAll<HTMLElement>("[data-entry-id]"),
    );
    expect(rows.length).toBe(5);

    // 前两行已滚出视口上沿，第三行起仍可见（视口顶由 scrollSurface 给出）
    rows.forEach((row, index) => {
      const bottom = (index - 2) * 40;
      const top = bottom - 40;
      Object.defineProperty(row, "getBoundingClientRect", {
        configurable: true,
        value: () => ({
          top,
          bottom,
          height: 40,
          left: 0,
          right: 300,
          width: 300,
          x: 0,
          y: top,
          toJSON: () => ({}),
        }),
      });
    });

    act(() => {
      fireEvent.scroll(window);
    });

    fireEvent.click(screen.getByTestId("mark-all-read-footer"));

    expect(mockMarkManyAsRead).toHaveBeenCalledWith({
      ids: ["1", "2", "3"],
      read: true,
    });
    expect(mockShowToast).not.toHaveBeenCalled();

    innerHeightSpy.mockRestore();
    requestAnimationFrameMock.mockRestore();
  });

  it("条目从底部离开可视区时不会标为已读", async () => {
    setUISetting("readDecisionByView", { article: "scrollPast" });
    installScrollMarkObserver({ leaveFromTop: false });

    render(<EntryList {...defaultProps} unreadOnly />);

    await flushMarkReadBatch();

    expect(mockMarkManyAsRead).not.toHaveBeenCalled();
  });

  it("已读条目先别消失恒开：旧设置 scrollReadDeferRemoval=false 仍不实时摘除", async () => {
    // 2026-12-24：「已读条目先别消失」设置项已移除，默认（且恒为）打开
    setUISetting("scrollReadDeferRemoval", false);
    setUISetting("readDecisionByView", { article: "scrollPast" });
    installScrollMarkObserver({ entryHeight: 40 });
    const requestAnimationFrameMock = vi
      .spyOn(globalThis, "requestAnimationFrame")
      .mockImplementation((callback: FrameRequestCallback) => {
        callback(0);
        return 1;
      });

    render(<EntryList {...defaultProps} unreadOnly />);
    const viewport = screen.getByTestId("entry-list-viewport");
    Object.defineProperty(viewport, "scrollTop", {
      configurable: true,
      writable: true,
      value: 200,
    });

    await flushMarkReadBatch();

    const firstCallOptions = mockMarkManyAsRead.mock.calls[0]?.[1] as
      | { onSuccess?: () => void }
      | undefined;
    firstCallOptions?.onSuccess?.();

    expect(mockRemoveFromUnreadList).not.toHaveBeenCalled();
    expect(viewport.scrollTop).toBe(200);
    requestAnimationFrameMock.mockRestore();
    setUISetting("scrollReadDeferRemoval", true);
  });

  it("20-3 默认档：滚动标已读后不实时摘掉，也不补偿滚动（列表不往上顶）", async () => {
    setUISetting("readDecisionByView", { article: "scrollPast" });
    installScrollMarkObserver({ entryHeight: 40 });

    render(<EntryList {...defaultProps} unreadOnly />);
    const viewport = screen.getByTestId("entry-list-viewport");
    Object.defineProperty(viewport, "scrollTop", {
      configurable: true,
      writable: true,
      value: 200,
    });

    await flushMarkReadBatch();

    const firstCallOptions = mockMarkManyAsRead.mock.calls[0]?.[1] as
      | { onSuccess?: () => void }
      | undefined;
    firstCallOptions?.onSuccess?.();

    // 已读还是标了，但条目留在原地：不摘、也不补偿滚动
    expect(mockRemoveFromUnreadList).not.toHaveBeenCalled();
    expect(viewport.scrollTop).toBe(200);
  });

  it("5a：切换保存筛选视图（activeViewId 变）时摘掉滚动标掉的已读条目", async () => {
    // 回归：之前 useScrollMarkRead 的 resetKey 只含 scrollKey/unreadOnly/scrollReadEnabled，
    // 保存筛选视图切换不改变这些 ⇒ 不触发 flush，滚动标掉的已读条目留在旧视图缓存里
    // （叠加 staleTime 不重拉，切回来还在）。把 activeViewId 并进 resetKey 后，
    // 切视图即 flush：本段记的待摘 id 从 unreadOnly 缓存里摘掉。
    setUISetting("readDecisionByView", { article: "scrollPast" });
    installScrollMarkObserver({ entryHeight: 40 });
    resetDeferredRemovals();
    useFilterViewStore.getState().clearView();

    render(<EntryList {...defaultProps} unreadOnly />);
    const viewport = screen.getByTestId("entry-list-viewport");
    Object.defineProperty(viewport, "scrollTop", {
      configurable: true,
      writable: true,
      value: 200,
    });

    await flushMarkReadBatch();

    const firstCallOptions = mockMarkManyAsRead.mock.calls[0]?.[1] as
      | { onSuccess?: () => void }
      | undefined;
    firstCallOptions?.onSuccess?.();

    // 默认延迟摘除：还没离开列表，不摘
    expect(mockRemoveFromUnreadList).not.toHaveBeenCalled();

    // 切到「保存筛选视图」（作用域仍是 all:article，只有 viewId 变）
    await act(async () => {
      useFilterViewStore
        .getState()
        .selectView({ id: "v1", name: "视图1" }, "all:article");
    });
    await flushMarkReadBatch();

    expect(mockRemoveFromUnreadList).toHaveBeenCalledWith(
      new Set(["1", "2", "3", "4", "5"]),
    );

    useFilterViewStore.getState().clearView();
  });

  it("批量标记失败后允许后续重试", async () => {
    setUISetting("readDecisionByView", { article: "scrollPast" });
    installScrollMarkObserver();

    const { rerender } = render(<EntryList {...defaultProps} unreadOnly />);
    await flushMarkReadBatch();

    const firstCallOptions = mockMarkManyAsRead.mock.calls[0]?.[1] as
      | { onError?: () => void }
      | undefined;
    firstCallOptions?.onError?.();

    vi.mocked(useEntriesInfinite).mockReturnValue({
      data: {
        pages: [
          {
            entries: allEntries.map((entry) => ({ ...entry })),
            hasMore: false,
          },
        ],
      },
      fetchNextPage: vi.fn(),
      hasNextPage: false,
      isFetchingNextPage: false,
      isLoading: false,
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
    } as any);
    rerender(<EntryList {...defaultProps} unreadOnly selectedEntryId="1" />);
    await flushMarkReadBatch();

    expect(mockMarkManyAsRead).toHaveBeenCalledTimes(2);
  });

  it("列表滚动容器使用系统原生滚动条", () => {
    render(<EntryList {...defaultProps} />);

    const viewport = screen.getByTestId("entry-list-viewport");
    expect(viewport.className).toContain("overflow-y-auto");
    expect(viewport.className).toContain("overflow-x-hidden");
  });

  it("移动列表使用主文档滚动并从窗口触发分页", () => {
    const fetchNextPage = vi.fn();
    vi.mocked(useEntriesInfinite).mockReturnValue({
      data: { pages: [{ entries: allEntries, hasMore: true }] },
      fetchNextPage,
      hasNextPage: true,
      isFetchingNextPage: false,
      isLoading: false,
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
    } as any);
    const originalScrollY = Object.getOwnPropertyDescriptor(window, "scrollY");
    const originalScrollTo = window.scrollTo;

    try {
      Object.defineProperties(document.documentElement, {
        clientHeight: { configurable: true, value: 1000 },
        scrollHeight: { configurable: true, value: 2000 },
      });
      Object.defineProperty(document.body, "scrollHeight", {
        configurable: true,
        value: 2000,
      });
      Object.defineProperty(window, "scrollY", {
        configurable: true,
        value: 500,
      });
      window.scrollTo = vi.fn();

      render(<EntryList {...defaultProps} isMobile />);
      fireEvent.scroll(window);

      const viewport = screen.getByTestId("entry-list-viewport");
      expect(viewport.className).toContain("overflow-y-visible");
      expect(viewport.className).not.toContain("overflow-y-auto");
      expect(fetchNextPage).toHaveBeenCalled();
    } finally {
      Reflect.deleteProperty(document.documentElement, "clientHeight");
      Reflect.deleteProperty(document.documentElement, "scrollHeight");
      Reflect.deleteProperty(document.body, "scrollHeight");
      if (originalScrollY) {
        Object.defineProperty(window, "scrollY", originalScrollY);
      }
      window.scrollTo = originalScrollTo;
    }
  });

  it("渲染列表时也会去重重复文章", () => {
    vi.mocked(useEntriesInfinite).mockReturnValue({
      data: {
        pages: [
          { entries: [makeEntry("1"), makeEntry("2")], hasMore: true },
          { entries: [makeEntry("2"), makeEntry("3")], hasMore: false },
        ],
      },
      fetchNextPage: vi.fn(),
      hasNextPage: false,
      isFetchingNextPage: false,
      isLoading: false,
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
    } as any);

    render(<EntryList {...defaultProps} selectedEntryId={null} />);

    // 虚拟化后内部 onChange 会触发一次重渲染（行数不变），所以不断渲染调用次数，
    // 只断 DOM 里每条去重后出现一次。
    const rows = screen
      .getByTestId("entry-list-viewport")
      .querySelectorAll("[data-entry-id]");
    expect(Array.from(rows).map((row) => row.getAttribute("data-entry-id"))).toEqual([
      "1",
      "2",
      "3",
    ]);
  });

  it("「已静音」回看态（入口在 设置 → 自动化）把 mutedOnly 传给列表接口，且不叠加只看未读", () => {
    render(<EntryList {...defaultProps} unreadOnly />);

    // 不再是胶囊里点出来的：状态由 filter-view-store 驱动
    act(() => useFilterViewStore.getState().setMutedOnly(true));

    const lastParams = vi.mocked(useEntriesInfinite).mock.calls.at(-1)?.[0];
    expect(lastParams).toMatchObject({ mutedOnly: true, unreadOnly: false });
    // 其余状态不传 includeMuted：默认行为就是隐藏静音条目
    expect(lastParams).not.toHaveProperty("includeMuted");
  });

  it("「已静音」回看不带 contentType（否则别的标签下的静音条目会看不见）", () => {
    // 实测依据：/api/entries?mutedOnly=true 返回 2 条，加 contentType=article 返回 0 条 ——
    // 那 2 条属于别的内容类型，而「查看已静音」是从设置页跳过来的，不该受当前标签限制。
    render(<EntryList {...defaultProps} />);
    expect(vi.mocked(selectionToParams).mock.calls.at(-1)?.[1]).toBe(
      defaultProps.contentType,
    );

    act(() => useFilterViewStore.getState().setMutedOnly(true));

    expect(vi.mocked(selectionToParams).mock.calls.at(-1)?.[1]).toBeUndefined();
  });

  it("星标 / 未读 / 全部三个状态都不传 mutedOnly", () => {
    render(<EntryList {...defaultProps} unreadOnly />);

    const lastParams = vi.mocked(useEntriesInfinite).mock.calls.at(-1)?.[0];
    expect(lastParams).toMatchObject({ unreadOnly: true });
    expect(lastParams).not.toHaveProperty("mutedOnly");
    expect(lastParams).not.toHaveProperty("includeMuted");
  });

  it("「已静音」视图把标题换成「已静音」并给出说明", () => {
    // 标题与说明挂在 EntryListHeader 上，而本文件把它 mock 成 null（见文件顶部），
    // 所以这里只断言 EntryList 确实把「已静音」态翻译进了列表参数；标题渲染由
    // EntryListHeader.test.tsx 单独覆盖。
    render(<EntryList {...defaultProps} />);
    act(() => useFilterViewStore.getState().setMutedOnly(true));

    const lastParams = vi.mocked(useEntriesInfinite).mock.calls.at(-1)?.[0];
    expect(lastParams).toMatchObject({ mutedOnly: true });
  });

  it("星标视图带上静音条目（用户显式收藏的内容不该被规则藏起来）", () => {
    render(
      <EntryList
        {...defaultProps}
        selection={{ type: "all", starred: true }}
      />,
    );

    const lastParams = vi.mocked(useEntriesInfinite).mock.calls.at(-1)?.[0];
    expect(lastParams).toMatchObject({ includeMuted: true });
    expect(lastParams).not.toHaveProperty("mutedOnly");
  });

  it("离开当前作用域时自动退出「已静音」回看态（免得带着它看别的列表）", () => {
    render(<EntryList {...defaultProps} unreadOnly />);
    act(() => useFilterViewStore.getState().setMutedOnly(true));
    expect(
      vi.mocked(useEntriesInfinite).mock.calls.at(-1)?.[0],
    ).toMatchObject({ mutedOnly: true });

    // 切到别的订阅 / 内容类型：EntryList 的 effect 会把 mutedOnly 复位
    cleanup();
    render(
      <EntryList
        {...defaultProps}
        selection={{ type: "feed", feedId: "feed-9" }}
        unreadOnly
      />,
    );

    expect(useFilterViewStore.getState().mutedOnly).toBe(false);
    expect(
      vi.mocked(useEntriesInfinite).mock.calls.at(-1)?.[0],
    ).not.toHaveProperty("mutedOnly");
  });
});

/**
 * 第十五批（15-1/15-5）：通知视图只有时间线这一种形态，其余视图一行不动。
 */
describe("EntryList · 通知视图的时间线分支", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    entryListScrollPositions.clear();
    useFilterViewStore.getState().setMutedOnly(false);
    vi.mocked(useEntriesInfinite).mockReturnValue({
      data: { pages: [{ entries: allEntries, hasMore: false }] },
      fetchNextPage: vi.fn(),
      hasNextPage: false,
      isFetchingNextPage: false,
      isLoading: false,
    } as unknown as ReturnType<typeof useEntriesInfinite>);
  });

  afterEach(() => {
    // 粒度/基准/合一栏是按视图的设置：用例改过就还原，别影响别的文件
    setUISetting("timelineGranularityByView", {
      article: "hour",
      picture: "hour",
      notification: "hour",
      social: "hour",
    });
    setUISetting("timelineTimeBasisByView", {
      article: "published",
      picture: "published",
      notification: "published",
      social: "published",
    });
    setUISetting("timelineSingleSideByView", {
      article: true,
      picture: true,
      notification: true,
      social: true,
    });
    setUISetting("notificationLayout", "timeline");
  });

  it("通知视图渲染时间线（不再渲染卡片列表）", () => {
    render(<EntryList {...defaultProps} contentType="notification" />);

    expect(screen.getByTestId("notification-timeline").dataset.entryIds).toBe(
      "1,2,3,4,5",
    );
    expect(mockRenderedEntryListItem).not.toHaveBeenCalled();
  });

  it("默认时间轴档；切到卡片流档渲染卡片流组件", () => {
    const view = render(
      <EntryList {...defaultProps} contentType="notification" />,
    );
    const timeline = () => screen.getByTestId("notification-timeline");
    expect(timeline().dataset.variant).toBe("timeline");

    act(() => {
      setUISetting("notificationLayout", "cards");
    });
    expect(timeline().dataset.variant).toBe("cards");
    view.unmount();
  });

  it("其余视图渲染卡片列表（时间线不出现）", () => {
    render(<EntryList {...defaultProps} contentType="article" />);

    expect(screen.queryByTestId("notification-timeline")).toBeNull();
    expect(mockRenderedEntryListItem).toHaveBeenCalled();
  });

  it("按视图设置透传给时间线：默认每小时，改了就跟（折叠行数已移除）", () => {
    const view = render(<EntryList {...defaultProps} contentType="notification" />);
    const timeline = () => screen.getByTestId("notification-timeline");
    expect(timeline().dataset.granularity).toBe("hour");
    expect(timeline().dataset.collapse).toBeUndefined();
    // 时间基准默认发布时间（= 现状）
    expect(timeline().dataset.timeBasis).toBe("published");
    // 窄栏合一栏默认开
    expect(timeline().dataset.autoSingleSide).toBe("on");

    act(() => {
      setUISetting("timelineGranularityByView", {
        article: "hour",
        picture: "hour",
        notification: "day",
        social: "hour",
      });
      setUISetting("timelineSingleSideByView", {
        article: true,
        picture: true,
        notification: false,
        social: true,
      });
    });

    expect(timeline().dataset.granularity).toBe("day");
    expect(timeline().dataset.autoSingleSide).toBe("off");
    view.unmount();
  });

  it("换粒度只影响时间线的分组，不重新请求数据（limit 与查询参数一个不变）", () => {
    const view = render(<EntryList {...defaultProps} contentType="notification" />);
    const before = vi.mocked(useEntriesInfinite).mock.calls.at(-1)?.[0];

    act(() => {
      setUISetting("timelineGranularityByView", {
        article: "hour",
        picture: "hour",
        notification: "minute",
        social: "hour",
      });
    });

    const after = vi.mocked(useEntriesInfinite).mock.calls.at(-1)?.[0];
    expect(after).toEqual(before);
    expect(after).not.toHaveProperty("granularity");
    view.unmount();
  });

  it("时间基准透传给时间线：默认发布时间，切抓取就跟（同样不重新请求）", () => {
    const view = render(<EntryList {...defaultProps} contentType="notification" />);
    const timeline = () => screen.getByTestId("notification-timeline");
    expect(timeline().dataset.timeBasis).toBe("published");

    const before = vi.mocked(useEntriesInfinite).mock.calls.at(-1)?.[0];
    act(() => {
      setUISetting("timelineTimeBasisByView", {
        article: "published",
        picture: "published",
        notification: "fetched",
        social: "published",
      });
    });
    expect(timeline().dataset.timeBasis).toBe("fetched");
    expect(vi.mocked(useEntriesInfinite).mock.calls.at(-1)?.[0]).toEqual(
      before,
    );
    view.unmount();
  });
});

describe("文件夹子树未读数（用户 2026-11-24 bug1）", () => {
  it("选中文件夹时头部未读数含孙级订阅，并按当前内容类型过滤", () => {
    vi.mocked(useFolders).mockReturnValue({
      data: [
        { id: "root", name: "Root", type: "article" },
        { id: "child", name: "Child", parentId: "root", type: "article" },
        { id: "grand", name: "Grand", parentId: "child", type: "article" },
      ],
    } as unknown as ReturnType<typeof useFolders>);
    vi.mocked(useFeeds).mockReturnValue({
      data: [
        { id: "f1", title: "F1", folderId: "root", type: "article" },
        { id: "f2", title: "F2", folderId: "grand", type: "article" },
        { id: "f3", title: "F3", folderId: "grand", type: "social" },
      ],
    } as unknown as ReturnType<typeof useFeeds>);
    vi.mocked(useUnreadCounts).mockReturnValue({
      data: { counts: { f1: 1, f2: 2, f3: 5 } },
    } as unknown as ReturnType<typeof useUnreadCounts>);

    render(
      <EntryList
        {...defaultProps}
        selection={{ type: "folder", folderId: "root" }}
        contentType="article"
      />,
    );

    // 根 1 + 孙级 2 = 3；social 的 5 不算，且不能因为只查直接子级漏掉孙级。
    expect(screen.getByTestId("header-unread").textContent).toBe("3");
  });
});


describe("第二栏顶栏星标入口与星标未读数（审查 P2-1 / P2-3 / P2-6）", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    useFilterViewStore.getState().setMutedOnly(false);
    vi.mocked(useEntriesInfinite).mockReturnValue({
      data: { pages: [{ entries: [makeEntry("e1")], hasMore: false }] },
      fetchNextPage: vi.fn(),
      hasNextPage: false,
      isFetchingNextPage: false,
      isLoading: false,
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
    } as any);
    vi.mocked(useAISettings).mockReturnValue({
      data: {
        autoTranslate: false,
        summaryLanguage: "zh-CN",
        provider: "compatible",
        apiKey: "sk-main-masked",
        model: "deepseek-chat",
        activeProviderId: "chat",
        providers: [
          {
            id: "chat",
            name: "DeepSeek",
            provider: "compatible",
            baseUrl: "",
            model: "deepseek-chat",
            apiKey: "sk-chat-masked",
          },
        ],
        sceneRecommendProfile: "provider:chat#deepseek-chat",
        sceneRecommendJudge: "provider:chat",
      },
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
    } as any);
  });
  afterEach(() => {
    vi.mocked(useEntryCount).mockImplementation(() => ({ data: undefined }));
    vi.mocked(selectionToParams).mockReturnValue({});
    useFilterViewStore.getState().setMutedOnly(false);
    useFilterViewStore.getState().clearView();
  });

  it("列表把 starredActive / onToggleStarred 透传给顶栏：普通视图 false，星标视图 true，点击回传", () => {
    const onToggleStarred = vi.fn();
    const view = render(
      <EntryList
        {...defaultProps}
        selection={{ type: "all" }}
        onToggleStarred={onToggleStarred}
      />,
    );
    expect(
      screen.getByTestId("header-props").dataset.starredActive,
    ).toBe("false");
    expect(
      screen.getByTestId("header-props").dataset.hasStarToggle,
    ).toBe("true");
    fireEvent.click(screen.getByTestId("toggle-starred"));
    expect(onToggleStarred).toHaveBeenCalledTimes(1);
    view.unmount();

    render(
      <EntryList
        {...defaultProps}
        selection={{ type: "all", starred: true }}
        contentType="article"
        onToggleStarred={onToggleStarred}
      />,
    );
    expect(
      screen.getByTestId("header-props").dataset.starredActive,
    ).toBe("true");
  });

  it("星标筛选态标题保持原列表名，不再变成「星标」", () => {
    render(
      <EntryList
        {...defaultProps}
        selection={{ type: "all", starred: true }}
        contentType="article"
      />,
    );
    const props = screen.getByTestId("header-props");
    expect(props.dataset.title).toBe("entry_list.all_articles");
    expect(props.dataset.title).not.toBe("entry.view_starred");
    expect(props.dataset.title).not.toBe("entry.exit_starred");
  });

  it("星标视图用星标列表口径（starredOnly + unreadOnly + includeMuted）取未读数，驱动顶栏按钮计数", () => {
    vi.mocked(selectionToParams).mockReturnValue({
      starredOnly: true,
      contentType: "article",
    });
    vi.mocked(useEntryCount).mockImplementation((params) =>
      params?.starredOnly && params?.unreadOnly
        ? ({ data: { count: 7 } } as unknown as ReturnType<typeof useEntryCount>)
        : ({ data: undefined } as unknown as ReturnType<typeof useEntryCount>),
    );

    render(
      <EntryList
        {...defaultProps}
        selection={{ type: "all", starred: true }}
        contentType="article"
      />,
    );

    expect(screen.getByTestId("header-unread").textContent).toBe("7");
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    const starCall = vi.mocked(useEntryCount).mock.calls.find(([p]: any) => p?.starredOnly && p?.unreadOnly);
    expect(starCall?.[0]).toMatchObject({
      starredOnly: true,
      unreadOnly: true,
      contentType: "article",
      includeMuted: true,
    });
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    const foldedCall = vi.mocked(useEntryCount).mock.calls.filter(([p]: any) => p?.foldedOnly).at(-1);
    expect(foldedCall?.[0]).toMatchObject({
      foldedOnly: true,
      starredOnly: true,
      includeMuted: true,
    });
  });

  it("顶栏星标徽标始终按当前条目列表范围计数（含保存视图 viewId 与 contentType）", () => {
    vi.mocked(selectionToParams).mockReturnValue({ contentType: "article" });
    useFilterViewStore.getState().selectView({ id: "v1", name: "视图" }, "all:article");
    vi.mocked(useEntryCount).mockImplementation((params) =>
      params?.starredOnly && params?.unreadOnly === false
        ? ({ data: { count: 5 } } as unknown as ReturnType<typeof useEntryCount>)
        : ({ data: undefined } as unknown as ReturnType<typeof useEntryCount>),
    );

    render(
      <EntryList
        {...defaultProps}
        selection={{ type: "all" }}
        contentType="article"
      />,
    );

    expect(screen.getByTestId("header-props").dataset.starredCount).toBe("5");
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    const badgeCall = vi.mocked(useEntryCount).mock.calls.find(([p]: any) => p?.starredOnly && p?.unreadOnly === false);
    expect(badgeCall?.[0]).toMatchObject({
      starredOnly: true,
      unreadOnly: false,
      includeMuted: true,
      contentType: "article",
      viewId: "v1",
    });
  });

  it("顶栏星标徽标在订阅源范围只带 feedId，不带 contentType/viewId", () => {
    vi.mocked(selectionToParams).mockReturnValue({ feedId: "f1" });
    vi.mocked(useEntryCount).mockImplementation((params) =>
      params?.starredOnly && params?.unreadOnly === false
        ? ({ data: { count: 3 } } as unknown as ReturnType<typeof useEntryCount>)
        : ({ data: undefined } as unknown as ReturnType<typeof useEntryCount>),
    );

    render(
      <EntryList
        {...defaultProps}
        selection={{ type: "feed", feedId: "f1" }}
        contentType="article"
      />,
    );

    expect(screen.getByTestId("header-props").dataset.starredCount).toBe("3");
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    const badgeCall = vi.mocked(useEntryCount).mock.calls.find(([p]: any) => p?.starredOnly && p?.unreadOnly === false);
    expect(badgeCall?.[0]).toMatchObject({
      feedId: "f1",
      starredOnly: true,
      unreadOnly: false,
      includeMuted: true,
    });
    expect(badgeCall?.[0]).not.toHaveProperty("contentType");
    expect(badgeCall?.[0]).not.toHaveProperty("viewId");
  });

  it("全局全部星标（漏斗关闭）：徽标/列表不带任何范围参数与 viewId", () => {
    vi.mocked(selectionToParams).mockReturnValue({
      starredOnly: true,
      includeMuted: true,
    });
    useFilterViewStore.getState().selectView({ id: "v1", name: "视图" }, "all:article");
    vi.mocked(useEntryCount).mockImplementation((params) =>
      params?.starredOnly && params?.unreadOnly === false
        ? ({ data: { count: 9 } } as unknown as ReturnType<typeof useEntryCount>)
        : ({ data: undefined } as unknown as ReturnType<typeof useEntryCount>),
    );

    render(
      <EntryList
        {...defaultProps}
        selection={{ type: "all", starred: true, starredAll: true }}
        contentType="article"
      />,
    );

    expect(screen.getByTestId("header-props").dataset.starredCount).toBe("9");
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    const badgeCall = vi.mocked(useEntryCount).mock.calls.find(([p]: any) => p?.starredOnly && p?.unreadOnly === false);
    expect(badgeCall?.[0]).toMatchObject({
      starredOnly: true,
      unreadOnly: false,
      includeMuted: true,
    });
    expect(badgeCall?.[0]).not.toHaveProperty("viewId");
    expect(badgeCall?.[0]).not.toHaveProperty("contentType");
    expect(badgeCall?.[0]).not.toHaveProperty("feedId");
    expect(badgeCall?.[0]).not.toHaveProperty("folderId");
    // 列表本身也不应再带 viewId
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    const listCall = vi.mocked(useEntriesInfinite).mock.calls.at(-1)?.[0] as any;
    expect(listCall).toMatchObject({
      starredOnly: true,
      unreadOnly: false,
      includeMuted: true,
    });
    expect(listCall).not.toHaveProperty("viewId");
    expect(listCall).not.toHaveProperty("contentType");
  });

  it("已静音回看视图：顶栏未读数取 mutedOnly + unreadOnly 计数（与标读范围同口径）", () => {
    vi.mocked(selectionToParams).mockReturnValue({});
    vi.mocked(useEntryCount).mockImplementation((params) =>
      params?.mutedOnly && params?.unreadOnly
        ? ({ data: { count: 2 } } as unknown as ReturnType<typeof useEntryCount>)
        : ({ data: undefined } as unknown as ReturnType<typeof useEntryCount>),
    );

    render(<EntryList {...defaultProps} selection={{ type: "all" }} />);
    act(() => useFilterViewStore.getState().setMutedOnly(true));

    expect(screen.getByTestId("header-unread").textContent).toBe("2");
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
    const mutedCall = vi.mocked(useEntryCount).mock.calls.filter(([p]: any) => p?.mutedOnly && p?.unreadOnly).at(-1);
    expect(mutedCall?.[0]).toMatchObject({ mutedOnly: true, unreadOnly: true });
    expect(mutedCall?.[0]).not.toHaveProperty("contentType");
  });

  it("推荐视图点进星标：未读数取星标自己的计数（不是推荐候选数），且隐藏失效的「只看当前视图」筛选", () => {
    vi.mocked(selectionToParams).mockReturnValue({
      starredOnly: true,
      contentType: "recommended",
    });
    vi.mocked(useEntriesInfinite).mockReturnValue({
      data: {
        pages: [
          {
            entries: [makeEntry("s1")],
            hasMore: false,
            recommendation: {
              decided: 1,
              total: 1,
              candidateTotal: 99,
              profileEmpty: false,
              basic: false,
            },
          },
        ],
      },
      fetchNextPage: vi.fn(),
      hasNextPage: false,
      isFetchingNextPage: false,
      isLoading: false,
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
    } as any);
    vi.mocked(useEntryCount).mockImplementation((params) =>
      params?.starredOnly && params?.unreadOnly
        ? ({ data: { count: 3 } } as unknown as ReturnType<typeof useEntryCount>)
        : ({ data: undefined } as unknown as ReturnType<typeof useEntryCount>),
    );

    render(
      <EntryList
        {...defaultProps}
        selection={{ type: "all", starred: true }}
        contentType="recommended"
        onToggleStarred={vi.fn()}
      />,
    );

    expect(screen.getByTestId("header-unread").textContent).toBe("3");
    const dataset = screen.getByTestId("header-props").dataset;
    expect(dataset.starredActive).toBe("true");
    expect(dataset.hasStarViewFilter).toBe("false");
  });
});

describe("EntryList 推荐视图回归普通未读两态（v3 验收返工）", () => {
  beforeEach(() => {
    vi.clearAllMocks();
    entryListScrollPositions.clear();
    useFilterViewStore.getState().setMutedOnly(false);
    vi.mocked(useAISettings).mockReturnValue({
      data: {
        autoTranslate: false,
        summaryLanguage: "zh-CN",
        provider: "compatible",
        apiKey: "sk-main-masked",
        model: "deepseek-chat",
        activeProviderId: "chat",
        providers: [
          {
            id: "chat",
            name: "DeepSeek",
            provider: "compatible",
            baseUrl: "",
            model: "deepseek-chat",
            apiKey: "sk-chat-masked",
          },
          {
            id: "ts",
            name: "TypeSafe",
            provider: "typesafe",
            baseUrl: "",
            model: "jev-latest",
            apiKey: "sk-ts-masked",
          },
        ],
        sceneRecommendProfile: "provider:chat#deepseek-chat",
        sceneRecommendJudge: "provider:ts",
      },
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
    } as any);
  });

  function mockRecommended(entries: Entry[], recommendation: {
    decided: number;
    total: number;
    candidateTotal: number;
    profileEmpty: boolean;
    basic: boolean;
  }) {
    vi.mocked(useEntriesInfinite).mockReturnValue({
      data: { pages: [{ entries, hasMore: false, recommendation }] },
      fetchNextPage: vi.fn(),
      hasNextPage: false,
      isFetchingNextPage: false,
      isLoading: false,
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
    } as any);
  }

  function headerProps() {
    return screen.getByTestId("header-props").dataset;
  }

  it("只看未读（unreadOnly=true）：只传 unreadOnly、不传 readFilter；已读/感兴趣/不感兴趣条目都留原位不即时摘出", () => {
    const unread = makeEntry("u1");
    const justRead = { ...makeEntry("r1"), read: true };
    const interested = {
      ...makeEntry("i1"),
      read: true,
      interested: true,
    };
    const notInterested = {
      ...makeEntry("n1"),
      read: true,
      notInterested: true,
    };
    mockRecommended([unread, justRead, interested, notInterested], {
      decided: 2,
      total: 4,
      candidateTotal: 4,
      profileEmpty: false,
      basic: false,
    });

    render(
      <EntryList
        {...defaultProps}
        unreadOnly
        contentType="recommended"
        selectedEntryId="r1"
      />,
    );

    const params = vi.mocked(useEntriesInfinite).mock.calls.at(-1)?.[0];
    expect(params?.unreadOnly).toBe(true);
    expect(params).not.toHaveProperty("readFilter");
    expect(headerProps().unreadOnly).toBe("true");

    const ids = mockRenderedEntryListItem.mock.calls.map((c) => c[0]);
    expect(ids).toContain("u1");
    // 点开/标已读后只变已读态，不因 read=true 立刻消失
    expect(ids).toContain("r1");
    // 感兴趣 / 不感兴趣只打标 + 标已读，不即时摘出列表（走 22-3 deferred-removal）
    expect(ids).toContain("i1");
    expect(ids).toContain("n1");

    // 顶栏复用普通视图两态未读切换
    fireEvent.click(screen.getByTestId("toggle-unread-only"));
    expect(defaultProps.onToggleUnreadOnly).toHaveBeenCalledTimes(1);
  });

  it("全部（unreadOnly=false）：请求 unreadOnly=false、不传 readFilter；已读/感兴趣/不感兴趣全部保留展示", () => {
    const read = { ...makeEntry("r1"), read: true };
    const interested = {
      ...makeEntry("i1"),
      read: true,
      interested: true,
    };
    const notInterested = {
      ...makeEntry("n1"),
      read: true,
      notInterested: true,
    };
    mockRecommended([read, interested, notInterested], {
      decided: 2,
      total: 3,
      candidateTotal: 1,
      profileEmpty: false,
      basic: false,
    });

    render(<EntryList {...defaultProps} contentType="recommended" />);

    const params = vi.mocked(useEntriesInfinite).mock.calls.at(-1)?.[0];
    expect(params?.unreadOnly).toBe(false);
    expect(params).not.toHaveProperty("readFilter");
    expect(headerProps().unreadOnly).toBe("false");

    const ids = mockRenderedEntryListItem.mock.calls.map((c) => c[0]);
    expect(ids).toContain("r1");
    expect(ids).toContain("i1");
    expect(ids).toContain("n1");
  });

  it("全部视图（allview）：走混排流渲染、请求归一为 allview、无推荐提示", () => {
    mockRecommended([makeEntry("a1"), makeEntry("a2")], {
      decided: 0,
      total: 2,
      candidateTotal: 2,
      profileEmpty: false,
      basic: false,
    });

    render(<EntryList {...defaultProps} contentType="allview" />);

    // 与推荐视图共用同一套混排容器
    expect(screen.getByTestId("recommend-mixed-stream")).toBeTruthy();
    // 列表请求按 allview（普通 entries 接口口径），不是推荐提示
    expect(
      vi.mocked(selectionToParams).mock.calls.at(-1)?.[1],
    ).toBe("allview");
    // 推荐专属标题提示不应出现
    expect(headerProps().hint).toBe("");
    // 条目经混排流渲染出来
    const ids = mockRenderedEntryListItem.mock.calls.map((c) => c[0]);
    expect(ids).toContain("a1");
    expect(ids).toContain("a2");
  });

  it("折叠页脚在推荐视图走推荐折叠专用查询：带 contentType=recommended + foldedOnly，不叠订阅/保存视图筛选", () => {
    mockRecommended([], {
      decided: 0,
      total: 0,
      candidateTotal: 0,
      profileEmpty: false,
      basic: false,
    });
    vi.mocked(useEntryCount).mockClear();
    vi.mocked(useEntriesInfinite).mockClear();
    const selectionParamsMock = vi.mocked(selectionToParams);
    selectionParamsMock.mockReturnValue({
      contentType: "recommended",
      feedId: "feed-1",
      starredOnly: true,
    });

    try {
      render(<EntryList {...defaultProps} contentType="recommended" />);

      // 折叠计数（useEntryCount 第一次调用）与折叠展开列表（useEntriesInfinite 第一次调用）
      // 都必须走 contentType=recommended + foldedOnly=true 的推荐折叠专用查询；
      // 推荐覆盖全部来源，不应带订阅/文件夹/保存视图筛选（即使 selectionToParams 返回了 feedId/starredOnly）。
      const expectedFoldedParams = {
        contentType: "recommended",
        unreadOnly: false,
        foldedOnly: true,
      };
      const foldedCountParams = vi.mocked(useEntryCount).mock.calls[0]?.[0];
      expect(foldedCountParams).toEqual(expectedFoldedParams);
      expect(foldedCountParams).not.toHaveProperty("feedId");
      expect(foldedCountParams).not.toHaveProperty("starredOnly");

      const foldedListParams = vi.mocked(useEntriesInfinite).mock.calls[0]?.[0];
      expect(foldedListParams).toEqual(expectedFoldedParams);
      expect(foldedListParams).not.toHaveProperty("feedId");

      // 主列表仍是推荐查询（带 contentType=recommended），不受折叠查询影响。
      const mainParams = vi.mocked(useEntriesInfinite).mock.calls.at(-1)?.[0];
      expect(mainParams?.contentType).toBe("recommended");
    } finally {
      selectionParamsMock.mockImplementation(() => ({}));
    }
  });

  it("普通视图折叠页脚继续保持原作用域：带当前 contentType，不叠加只看未读", () => {
    mockRecommended([], {
      decided: 0,
      total: 0,
      candidateTotal: 0,
      profileEmpty: false,
      basic: false,
    });
    vi.mocked(useEntryCount).mockClear();
    vi.mocked(useEntriesInfinite).mockClear();
    const selectionParamsMock = vi.mocked(selectionToParams);
    selectionParamsMock.mockReturnValue({ contentType: "article" });

    try {
      render(<EntryList {...defaultProps} contentType="article" unreadOnly />);

      const foldedCountParams = vi.mocked(useEntryCount).mock.calls[0]?.[0];
      expect(foldedCountParams).toEqual({
        contentType: "article",
        unreadOnly: false,
        foldedOnly: true,
      });
      const foldedListParams = vi.mocked(useEntriesInfinite).mock.calls[0]?.[0];
      expect(foldedListParams).toEqual({
        contentType: "article",
        unreadOnly: false,
        foldedOnly: true,
      });
    } finally {
      selectionParamsMock.mockImplementation(() => ({}));
    }
  });

  it("标题旁的动态说明：画像为空→学习中；已配但未判定→判定中；已判定→已判定 x/y", () => {
    mockRecommended([], {
      decided: 0,
      total: 0,
      candidateTotal: 0,
      profileEmpty: true,
      basic: true,
    });
    const view = render(
      <EntryList {...defaultProps} contentType="recommended" />,
    );
    expect(headerProps().hint).toBe("recommended.hint_learning");

    mockRecommended([], {
      decided: 0,
      total: 5,
      candidateTotal: 5,
      profileEmpty: false,
      basic: false,
    });
    view.rerender(<EntryList {...defaultProps} contentType="recommended" />);
    expect(headerProps().hint).toBe("recommended.hint_judging");

    mockRecommended([], {
      decided: 3,
      total: 5,
      candidateTotal: 9,
      profileEmpty: false,
      basic: false,
    });
    view.rerender(<EntryList {...defaultProps} contentType="recommended" />);
    expect(headerProps().hint).toBe("recommended.hint_ranked");
  });

  it("推荐视图：右侧刷新传 refreshKind=ranking，点击走 refresh=true 重排而不是订阅刷新", async () => {
    mockRecommended([], {
      decided: 0,
      total: 0,
      candidateTotal: 0,
      profileEmpty: false,
      basic: false,
    });
    vi.mocked(listEntries).mockClear();
    vi.mocked(refreshFeeds).mockClear();
    vi.mocked(refreshAllFeeds).mockClear();

    render(<EntryList {...defaultProps} contentType="recommended" />);

    expect(headerProps().refreshKind).toBe("ranking");
    await act(async () => {
      fireEvent.click(screen.getByTestId("header-refresh"));
      await Promise.resolve();
      await Promise.resolve();
    });

    expect(vi.mocked(listEntries)).toHaveBeenCalledWith(
      expect.objectContaining({ limit: 50, refresh: true }),
    );
    expect(vi.mocked(refreshFeeds)).not.toHaveBeenCalled();
    expect(vi.mocked(refreshAllFeeds)).not.toHaveBeenCalled();
  });

  it("普通视图：右侧刷新仍是订阅刷新（refreshKind=feeds）", () => {
    mockRecommended([], {
      decided: 0,
      total: 0,
      candidateTotal: 0,
      profileEmpty: false,
      basic: false,
    });
    render(<EntryList {...defaultProps} contentType="article" />);
    expect(headerProps().refreshKind).toBe("feeds");
  });
});
