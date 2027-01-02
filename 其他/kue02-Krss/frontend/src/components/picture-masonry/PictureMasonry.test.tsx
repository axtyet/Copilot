import { useRef } from "react";
import { describe, it, expect, vi, beforeEach, afterEach } from "vitest";
import { fireEvent, render, cleanup, act, screen, waitFor } from "@testing-library/react";
import type { Entry } from "@/types/api";
import { setUISetting } from "@/hooks/useUISettings";

const {
  mockMarkManyAsRead,
  mockRemoveFromUnreadList,
  mockRemoveReadEntriesFromUnreadList,
  mockFetchNextPage,
  mockVisibleEntryCount,
  mockWindowScrollTo,
  mockPictureRefresh,
  mockDecorationStates,
} = vi.hoisted(() => ({
  mockMarkManyAsRead: vi.fn(),
  mockRemoveFromUnreadList: vi.fn(),
  mockRemoveReadEntriesFromUnreadList: vi.fn(),
  mockFetchNextPage: vi.fn(),
  mockVisibleEntryCount: { value: Number.POSITIVE_INFINITY },
  mockWindowScrollTo: vi.fn(),
  mockPictureRefresh: vi.fn(async () => {}),
  mockDecorationStates: new Map<string, "unknown" | "clear" | "blur">(),
}));

vi.mock("@/plugins/entry-card-decorations", () => ({
  useEntryCardDecoration: (id?: string) =>
    mockDecorationStates.get(String(id)) ?? "clear",
  useEntryCardDecorations: (ids: readonly string[]) =>
    new Map(ids.map((id) => [id, mockDecorationStates.get(id) ?? "clear"])),
  getEntryCardDecorationState: (id?: string) =>
    mockDecorationStates.get(String(id)) ?? "clear",
  invalidateEntryCardDecorations: vi.fn(),
  resetEntryCardDecorations: vi.fn(),
}));

vi.mock("@/hooks/useViewRefresh", () => ({
  useViewRefresh: () => ({
    onRefresh: mockPictureRefresh,
    isRefreshing: false,
    refreshTotal: 0,
    refreshCompleted: 0,
  }),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

vi.mock("@virtuoso.dev/masonry", () => ({
  VirtuosoMasonry: ({
    data,
    ItemContent,
    context,
    className,
    style,
    useWindowScroll,
  }: {
    data: Array<{ entry: Entry }>;
    ItemContent: React.ComponentType<{
      data: { entry: Entry };
      index: number;
      context?: unknown;
    }>;
    context?: unknown;
    className?: string;
    style?: React.CSSProperties;
    useWindowScroll?: boolean;
  }) => {
    // 模拟真实 VirtuosoMasonry：只在首次挂载时记住 ItemContent 闭包，
    // 后续更新只传新的 data / context（防止再退化回首屏快照）。
    const FirstItemContent = useRef(ItemContent).current;
    return (
      <div
        data-testid="picture-masonry-scroll"
        data-window-scroll={useWindowScroll ? "true" : "false"}
        className={className}
        style={{ overflowY: "auto", height: 400, ...style }}
      >
        {data.slice(0, mockVisibleEntryCount.value).map((item, index) => (
          <FirstItemContent
            key={`${item.entry.id}-${index}`}
            data={item}
            index={index}
            context={context}
          />
        ))}
      </div>
    );
  },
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
}));

vi.mock("@/hooks/useFeeds", () => ({
  useFeeds: vi.fn(() => ({ data: [] })),
}));

vi.mock("@/hooks/useFolders", () => ({
  useFolders: vi.fn(() => ({ data: [] })),
}));

vi.mock("@/hooks/useGeneralSettings", () => ({
  useGeneralSettings: vi.fn(() => ({ data: { markReadOnScroll: false } })),
}));

vi.mock("@/hooks/useAISettings", () => ({
  useAISettings: vi.fn(() => ({
    data: { summaryLanguage: "zh-CN", autoTranslate: false },
  })),
}));

// 列表标题翻译钩子在 PictureMasonry 里只是个接线点，单测里 mock 掉避免打真实接口
vi.mock("@/hooks/useListTitleTranslations", () => ({
  useListTitleTranslations: vi.fn(),
}));

vi.mock("@/hooks/useMasonryColumn", () => ({
  useMasonryColumn: vi.fn(() => ({ currentColumn: 2, isReady: true })),
}));

vi.mock("@/hooks/useSelection", async (importOriginal) => {
  const actual = await importOriginal<typeof import("@/hooks/useSelection")>();
  return { ...actual, selectionToParams: vi.fn(() => ({})) };
});

vi.mock("@/hooks/useSwipeGesture", () => ({
  useSwipeGesture: vi.fn(),
}));

vi.mock("@/stores/image-dimensions-store", () => ({
  useImageDimensionsStore: vi.fn(
    (
      selector: (state: {
        loadFromDB: () => void;
        clearFailed: () => void;
      }) => unknown,
    ) => selector({ loadFromDB: vi.fn(), clearFailed: vi.fn() }),
  ),
}));

vi.mock("./PictureItem", () => ({
  PictureItem: ({
    entry,
    imageUrl,
    imageIndex,
    stackCount,
    images,
    gallery,
  }: {
    entry: Entry;
    imageUrl?: string;
    imageIndex?: number;
    stackCount?: number;
    images?: string[];
    gallery?: Array<{ entry: Entry }>;
  }) => (
    <div
      data-testid={`picture-item-${entry.id}`}
      data-image-url={imageUrl}
      data-image-index={imageIndex}
      data-stack-count={stackCount}
      data-images={images?.join(",") ?? ""}
      data-gallery-ids={gallery?.map((item) => item.entry.id).join(",") ?? ""}
    >
      {entry.title}
    </div>
  ),
}));

vi.mock("@/components/picture-hover/PictureHoverList", () => ({
  PictureHoverList: ({ items }: { items: Array<{ entry: Entry }> }) => (
    <div data-testid="picture-hover-list">
      {items.map((item) => (
        <div key={item.entry.id} data-testid={`hover-item-${item.entry.id}`} />
      ))}
    </div>
  ),
}));

vi.mock("@/components/entry-list/EntryListHeader", () => ({
  EntryListHeader: () => null,
}));

import { PictureMasonry } from "./PictureMasonry";
import { useMasonryColumn } from "@/hooks/useMasonryColumn";
import { useEntriesInfinite } from "@/hooks/useEntries";
import { useGeneralSettings } from "@/hooks/useGeneralSettings";
import { useListTitleTranslations } from "@/hooks/useListTitleTranslations";

function makeEntry(id: string, read = false): Entry {
  return {
    id,
    feedId: "feed-1",
    title: `Title ${id}`,
    content: `<p>Content ${id}</p>`,
    thumbnailUrl: `https://example.com/${id}.jpg`,
    read,
    starred: false,
    muted: false,
    createdAt: "2024-01-01T00:00:00Z",
    updatedAt: "2024-01-01T00:00:00Z",
  };
}

const entries = ["1", "2", "3"].map((id) => makeEntry(id));
const defaultProps = {
  selection: { type: "all" as const },
  contentType: "picture" as const,
  unreadOnly: false,
  onToggleUnreadOnly: vi.fn(),
  onMarkAllRead: vi.fn(),
};

function mockEntries(nextEntries: Entry[] = entries, hasNextPage = false) {
  vi.mocked(useEntriesInfinite).mockReturnValue({
    data: { pages: [{ entries: nextEntries, hasMore: hasNextPage }] },
    fetchNextPage: mockFetchNextPage,
    hasNextPage,
    isFetchingNextPage: false,
    isLoading: false,
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
  } as any);
}

function mockEntryPages(pageLists: Entry[][], hasNextPage = false) {
  vi.mocked(useEntriesInfinite).mockReturnValue({
    data: {
      pages: pageLists.map((pageEntries) => ({
        entries: pageEntries,
        hasMore: false,
      })),
    },
    fetchNextPage: mockFetchNextPage,
    hasNextPage,
    isFetchingNextPage: false,
    isLoading: false,
    // eslint-disable-next-line @typescript-eslint/no-explicit-any
  } as any);
}

function installScrollMarkObserver({
  leaveFromTop = true,
  enterOnly = false,
}: { leaveFromTop?: boolean; enterOnly?: boolean } = {}) {
  globalThis.IntersectionObserver = class {
    private callback: IntersectionObserverCallback;

    constructor(callback: IntersectionObserverCallback) {
      this.callback = callback;
    }

    observe = (target: Element) => {
      const element = target as HTMLElement;
      if (!element.dataset.entryId) return;

      element.getBoundingClientRect = () => ({
        x: 0,
        y: leaveFromTop ? -40 : 120,
        width: 160,
        height: 40,
        top: leaveFromTop ? -40 : 120,
        bottom: leaveFromTop ? 0 : 160,
        left: 0,
        right: 160,
        toJSON: () => ({}),
      });

      const items = [
        {
          isIntersecting: true,
          target: element,
        } as unknown as IntersectionObserverEntry,
      ];
      if (!enterOnly) {
        items.push({
          isIntersecting: false,
          target: element,
          boundingClientRect: { bottom: leaveFromTop ? 0 : 160 },
          rootBounds: { top: 10 },
        } as unknown as IntersectionObserverEntry);
      }

      this.callback(items, this as unknown as IntersectionObserver);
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

      element.getBoundingClientRect = () => ({
        x: 0,
        y: -40,
        width: 160,
        height: 40,
        top: -40,
        bottom: 0,
        left: 0,
        right: 160,
        toJSON: () => ({}),
      });

      this.callback(
        [
          {
            isIntersecting: true,
            target: element,
          } as unknown as IntersectionObserverEntry,
          {
            isIntersecting: false,
            target: element,
            boundingClientRect: { bottom: 0 },
            rootBounds: { top: 10 },
          } as unknown as IntersectionObserverEntry,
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

describe("PictureMasonry scroll mark read", () => {
  let originalIntersectionObserver: typeof IntersectionObserver | undefined;
  let originalResizeObserver: typeof ResizeObserver | undefined;
  let originalMutationObserver: typeof MutationObserver | undefined;
  let originalWindowScrollTo: typeof window.scrollTo;

  beforeEach(() => {
    vi.useFakeTimers();
    vi.clearAllMocks();
    // 本文件的用例针对的是「网格/瀑布流」这套图片墙实现，固定 layout 为 grid（默认已改成 grid）
    setUISetting("pictureLayout", "grid");
    // 2026-12-24：已读判定改为按视图存 readDecisionByView；默认 clickOnly
    setUISetting("readDecisionByView", {});
    originalIntersectionObserver = globalThis.IntersectionObserver;
    originalResizeObserver = globalThis.ResizeObserver;
    globalThis.ResizeObserver = undefined as unknown as typeof ResizeObserver;
    originalMutationObserver = globalThis.MutationObserver;
    originalWindowScrollTo = window.scrollTo;
    window.scrollTo = mockWindowScrollTo;
    mockVisibleEntryCount.value = Number.POSITIVE_INFINITY;
    mockEntries();
    vi.mocked(useGeneralSettings).mockReturnValue({
      data: { markReadOnScroll: false },
      // eslint-disable-next-line @typescript-eslint/no-explicit-any
    } as any);
  });

  afterEach(() => {
    cleanup();
    globalThis.IntersectionObserver = originalIntersectionObserver!;
    globalThis.ResizeObserver = originalResizeObserver!;
    globalThis.MutationObserver = originalMutationObserver!;
    window.scrollTo = originalWindowScrollTo;
    vi.useRealTimers();
  });

  it("空列表时显示图片视图空态文案", () => {
    mockEntries([]);

    render(<PictureMasonry {...defaultProps} />);

    expect(screen.getByText("entry_list.no_pictures")).toBeDefined();
  });

  it("挂载列表标题翻译钩子（poolKey=picture，resetKey=筛选键）", () => {
    render(<PictureMasonry {...defaultProps} />);

    expect(useListTitleTranslations).toHaveBeenCalled();
    const arg = vi.mocked(useListTitleTranslations).mock.calls.at(-1)?.[0];
    expect(arg?.enabled).toBe(true);
    expect(arg?.poolKey).toBe("picture");
    expect(arg?.targetLanguage).toBe("zh-CN");
    expect(arg?.autoTranslate).toBe(false);
    expect(arg?.entries.map((e) => e.id)).toEqual(["1", "2", "3"]);
  });

  it("移动端使用文档滚动和固定顶栏", () => {
    render(<PictureMasonry {...defaultProps} isMobile />);

    const header = screen.getByTestId("picture-masonry-header");
    expect(header.classList.contains("fixed")).toBe(true);
    expect(header.classList.contains("inset-x-0")).toBe(true);
    expect(header.classList.contains("top-0")).toBe(true);
    expect(header.querySelector('[aria-hidden="true"]')).not.toBeNull();
    expect(
      header.nextElementSibling?.classList.contains(
        "h-[calc(2.75rem+env(safe-area-inset-top))]",
      ),
    ).toBe(true);
    expect(
      screen.getByTestId("picture-masonry-scroll").dataset.windowScroll,
    ).toBe("true");
  });

  it("移动端文档滚动接近底部时继续分页", () => {
    mockEntries(entries, true);
    const root = document.documentElement;
    const originalClientHeight = Object.getOwnPropertyDescriptor(
      root,
      "clientHeight",
    );
    const originalScrollHeight = Object.getOwnPropertyDescriptor(
      root,
      "scrollHeight",
    );
    const originalScrollY = Object.getOwnPropertyDescriptor(window, "scrollY");

    try {
      Object.defineProperty(root, "clientHeight", {
        configurable: true,
        value: 700,
      });
      Object.defineProperty(root, "scrollHeight", {
        configurable: true,
        value: 1000,
      });
      Object.defineProperty(window, "scrollY", {
        configurable: true,
        value: 100,
      });

      render(<PictureMasonry {...defaultProps} isMobile />);

      expect(mockFetchNextPage).toHaveBeenCalledTimes(1);
    } finally {
      if (originalClientHeight) {
        Object.defineProperty(root, "clientHeight", originalClientHeight);
      } else {
        Reflect.deleteProperty(root, "clientHeight");
      }
      if (originalScrollHeight) {
        Object.defineProperty(root, "scrollHeight", originalScrollHeight);
      } else {
        Reflect.deleteProperty(root, "scrollHeight");
      }
      if (originalScrollY) {
        Object.defineProperty(window, "scrollY", originalScrollY);
      } else {
        Reflect.deleteProperty(window, "scrollY");
      }
    }
  });

  it("移动端会在分页判断前清除上一个视图的滚动位置", () => {
    mockEntries(entries, true);
    const root = document.documentElement;
    const originalClientHeight = Object.getOwnPropertyDescriptor(
      root,
      "clientHeight",
    );
    const originalScrollHeight = Object.getOwnPropertyDescriptor(
      root,
      "scrollHeight",
    );
    const originalScrollY = Object.getOwnPropertyDescriptor(window, "scrollY");
    let scrollY = 1200;

    try {
      Object.defineProperty(root, "clientHeight", {
        configurable: true,
        value: 700,
      });
      Object.defineProperty(root, "scrollHeight", {
        configurable: true,
        value: 2000,
      });
      Object.defineProperty(window, "scrollY", {
        configurable: true,
        get: () => scrollY,
      });
      mockWindowScrollTo.mockImplementation((options: ScrollToOptions) => {
        scrollY = options.top ?? 0;
      });

      render(<PictureMasonry {...defaultProps} isMobile />);

      expect(scrollY).toBe(0);
      expect(mockFetchNextPage).not.toHaveBeenCalled();
    } finally {
      if (originalClientHeight) {
        Object.defineProperty(root, "clientHeight", originalClientHeight);
      } else {
        Reflect.deleteProperty(root, "clientHeight");
      }
      if (originalScrollHeight) {
        Object.defineProperty(root, "scrollHeight", originalScrollHeight);
      } else {
        Reflect.deleteProperty(root, "scrollHeight");
      }
      if (originalScrollY) {
        Object.defineProperty(window, "scrollY", originalScrollY);
      } else {
        Reflect.deleteProperty(window, "scrollY");
      }
    }
  });

  it("移动端文档滚动保持滚动标已读", async () => {
    setUISetting("readDecisionByView", { picture: "scrollPast" });
    installScrollMarkObserver();

    render(<PictureMasonry {...defaultProps} isMobile />);
    await flushMarkReadBatch();

    expect(mockMarkManyAsRead).toHaveBeenCalledWith(
      { ids: ["1", "2", "3"], read: true, skipInvalidate: true },
      expect.any(Object),
    );
  });

  it("开启滚动标已读后，图片项滚出顶部时批量标为已读", async () => {
    setUISetting("readDecisionByView", { picture: "scrollPast" });
    installScrollMarkObserver();

    render(<PictureMasonry {...defaultProps} unreadOnly />);

    await flushMarkReadBatch();

    expect(mockMarkManyAsRead).toHaveBeenCalledWith(
      { ids: ["1", "2", "3"], read: true, skipInvalidate: true },
      expect.objectContaining({
        onSuccess: expect.any(Function),
        onError: expect.any(Function),
      }),
    );
  });

  it("关闭滚动标已读时不会触发标记", async () => {
    installScrollMarkObserver();

    render(<PictureMasonry {...defaultProps} unreadOnly />);

    await flushMarkReadBatch();

    expect(mockMarkManyAsRead).not.toHaveBeenCalled();
  });

  it("已读图片项不会被滚动标记", async () => {
    setUISetting("readDecisionByView", { picture: "scrollPast" });
    mockEntries([makeEntry("1", true)]);
    installScrollMarkObserver();

    render(<PictureMasonry {...defaultProps} unreadOnly />);

    await flushMarkReadBatch();

    expect(mockMarkManyAsRead).not.toHaveBeenCalled();
  });

  it("图片项从底部离开可视区时不会标为已读", async () => {
    setUISetting("readDecisionByView", { picture: "scrollPast" });
    installScrollMarkObserver({ leaveFromTop: false });

    render(<PictureMasonry {...defaultProps} unreadOnly />);

    await flushMarkReadBatch();

    expect(mockMarkManyAsRead).not.toHaveBeenCalled();
  });

  it("图片项只进入可视区但未滚出时不会标为已读", async () => {
    setUISetting("readDecisionByView", { picture: "scrollPast" });
    installScrollMarkObserver({ enterOnly: true });

    render(<PictureMasonry {...defaultProps} unreadOnly />);

    await flushMarkReadBatch();

    expect(mockMarkManyAsRead).not.toHaveBeenCalled();
  });

  it("会通过 MutationObserver 观察虚拟列表后续挂载的图片项", async () => {
    setUISetting("readDecisionByView", { picture: "scrollPast" });
    let mutationCallback: MutationCallback | undefined;
    globalThis.MutationObserver = class {
      constructor(callback: MutationCallback) {
        mutationCallback = callback;
      }

      observe = vi.fn();
      disconnect = vi.fn();
      takeRecords = () => [];
    } as unknown as typeof MutationObserver;
    installScrollMarkObserver();
    mockVisibleEntryCount.value = 1;

    const { rerender } = render(
      <PictureMasonry {...defaultProps} unreadOnly />,
    );
    await flushMarkReadBatch();
    mockMarkManyAsRead.mockClear();

    mockVisibleEntryCount.value = 2;
    rerender(<PictureMasonry {...defaultProps} unreadOnly />);
    await act(async () => {
      mutationCallback?.([], {} as MutationObserver);
      await Promise.resolve();
    });
    await act(async () => {
      vi.advanceTimersByTime(200);
      await Promise.resolve();
    });

    expect(mockMarkManyAsRead).toHaveBeenCalledWith(
      { ids: ["2"], read: true, skipInvalidate: true },
      expect.any(Object),
    );
  });

  it("列表数据变化后的静默窗口内不会滚动标已读", async () => {
    setUISetting("readDecisionByView", { picture: "scrollPast" });
    installScrollMarkObserver();

    render(<PictureMasonry {...defaultProps} unreadOnly />);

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
    setUISetting("readDecisionByView", { picture: "scrollPast" });
    installGraceOnlyScrollMarkObserver();

    render(<PictureMasonry {...defaultProps} unreadOnly />);

    await flushMarkReadBatch();

    expect(mockMarkManyAsRead).toHaveBeenCalledWith(
      { ids: ["1", "2", "3"], read: true, skipInvalidate: true },
      expect.any(Object),
    );
  });

  it("unreadOnly 移除已读图片项", async () => {
    setUISetting("readDecisionByView", { picture: "scrollPast" });
    installScrollMarkObserver();

    render(<PictureMasonry {...defaultProps} unreadOnly />);

    await flushMarkReadBatch();
    const firstCallOptions = mockMarkManyAsRead.mock.calls[0]?.[1] as
      | { onSuccess?: () => void }
      | undefined;
    firstCallOptions?.onSuccess?.();

    expect(mockRemoveFromUnreadList).toHaveBeenCalledWith(
      new Set(["1", "2", "3"]),
    );
  });

  it("unreadOnly 移除已读图片项后会按可视 anchor 补偿 scrollTop", async () => {
    setUISetting("readDecisionByView", { picture: "scrollPast" });
    let secondTop = 80;
    globalThis.IntersectionObserver = class {
      private callback: IntersectionObserverCallback;

      constructor(callback: IntersectionObserverCallback) {
        this.callback = callback;
      }

      observe = (target: Element) => {
        const element = target as HTMLElement;
        const entryId = element.dataset.entryId;
        if (!entryId) return;

        element.getBoundingClientRect = () => {
          const top = entryId === "1" ? -40 : entryId === "2" ? secondTop : 160;
          return {
            x: 0,
            y: top,
            width: 160,
            height: 40,
            top,
            bottom: top + 40,
            left: 0,
            right: 160,
            toJSON: () => ({}),
          };
        };

        const items = [
          {
            isIntersecting: true,
            target: element,
          } as unknown as IntersectionObserverEntry,
        ];
        if (entryId === "1") {
          items.push({
            isIntersecting: false,
            target: element,
            boundingClientRect: { bottom: 0 },
            rootBounds: { top: 10 },
          } as unknown as IntersectionObserverEntry);
        }
        this.callback(items, this as unknown as IntersectionObserver);
      };

      disconnect = vi.fn();
      unobserve = vi.fn();
      takeRecords = () => [];
      root = null;
      rootMargin = "";
      thresholds = [];
    } as unknown as typeof IntersectionObserver;
    const requestAnimationFrameMock = vi
      .spyOn(globalThis, "requestAnimationFrame")
      .mockImplementation((callback: FrameRequestCallback) => {
        callback(0);
        return 1;
      });

    render(<PictureMasonry {...defaultProps} unreadOnly />);
    const scroll = screen.getByTestId("picture-masonry-scroll");
    Object.defineProperty(scroll, "scrollTop", {
      configurable: true,
      writable: true,
      value: 100,
    });
    scroll.getBoundingClientRect = () => ({
      x: 0,
      y: 0,
      width: 320,
      height: 400,
      top: 0,
      bottom: 400,
      left: 0,
      right: 320,
      toJSON: () => ({}),
    });

    await flushMarkReadBatch();
    const firstCallOptions = mockMarkManyAsRead.mock.calls[0]?.[1] as
      | { onSuccess?: () => void }
      | undefined;
    secondTop = 50;
    firstCallOptions?.onSuccess?.();

    expect(scroll.scrollTop).toBe(70);
    requestAnimationFrameMock.mockRestore();
  });

  it("滚动标已读底部填充只在自然内容溢出时使用图片墙滚动容器高度", async () => {
    setUISetting("readDecisionByView", { picture: "scrollPast" });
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
              this.dataset.testid === "picture-masonry-scroll"
              ? 320
              : 0;
          },
        },
        scrollHeight: {
          configurable: true,
          get() {
            return this instanceof HTMLElement &&
              this.dataset.testid === "picture-masonry-scroll"
              ? 480
              : 0;
          },
        },
      });

      render(<PictureMasonry {...defaultProps} />);
      await act(async () => {
        await Promise.resolve();
      });

      expect(
        screen.getByTestId("picture-masonry-scroll").style.paddingBottom,
      ).toBe("320px");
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

  it("滚动标已读不会给短图片列表额外制造滚动条", async () => {
    setUISetting("readDecisionByView", { picture: "scrollPast" });
    mockEntries([makeEntry("1"), makeEntry("2")]);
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
              this.dataset.testid === "picture-masonry-scroll"
              ? 320
              : 0;
          },
        },
        scrollHeight: {
          configurable: true,
          get() {
            return this instanceof HTMLElement &&
              this.dataset.testid === "picture-masonry-scroll"
              ? 220
              : 0;
          },
        },
      });

      render(<PictureMasonry {...defaultProps} />);
      await act(async () => {
        await Promise.resolve();
      });

      expect(
        screen.getByTestId("picture-masonry-scroll").style.paddingBottom,
      ).toBe("");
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

  it("多图叠加开（默认）：多图条目只占一格并带 stackCount；单图条目不带", () => {
    const single = makeEntry("s");
    const multi = {
      ...makeEntry("m"),
      content:
        '<img src="https://example.com/m-2.jpg"><img src="https://example.com/m-3.jpg">',
    };
    mockEntries([single, multi]);

    render(<PictureMasonry {...defaultProps} />);

    expect(screen.getAllByTestId("picture-item-s")).toHaveLength(1);
    expect(screen.getAllByTestId("picture-item-m")).toHaveLength(1);
    const singleItem = screen.getByTestId("picture-item-s");
    expect(singleItem.getAttribute("data-stack-count")).toBeNull();
    const multiItem = screen.getByTestId("picture-item-m");
    expect(multiItem.getAttribute("data-stack-count")).toBe("3");
    expect(multiItem.getAttribute("data-image-url")).toBe(
      "https://example.com/m.jpg",
    );
    expect(multiItem.getAttribute("data-image-index")).toBe("0");
    // 条目的全部图片（代理后）透传给 PictureItem，供点击开灯箱与叠层复用
    expect(multiItem.getAttribute("data-images")?.split(",")).toHaveLength(3);
  });

  it("多图叠加关：条目的每张图片逐张单独占一格，下标与灯箱顺序一致", () => {
    setUISetting("pictureMultiStack", false);
    try {
      const multi = {
        ...makeEntry("m"),
        content:
          '<img src="https://example.com/m-2.jpg"><img src="https://example.com/m-3.jpg">',
      };
      mockEntries([multi]);

      render(<PictureMasonry {...defaultProps} />);

      const tiles = screen.getAllByTestId("picture-item-m");
      expect(tiles).toHaveLength(3);
      expect(tiles.map((tile) => tile.getAttribute("data-image-url"))).toEqual([
        "https://example.com/m.jpg",
        "https://example.com/m-2.jpg",
        "https://example.com/m-3.jpg",
      ]);
      expect(
        tiles.map((tile) => tile.getAttribute("data-image-index")),
      ).toEqual(["0", "1", "2"]);
      for (const tile of tiles) {
        expect(tile.getAttribute("data-stack-count")).toBeNull();
      }
      // 关闭叠加时每格复用父级同一份条目图集，不各自解析正文
      for (const tile of tiles) {
        expect(tile.getAttribute("data-images")?.split(",")).toHaveLength(3);
      }
    } finally {
      setUISetting("pictureMultiStack", true);
    }
  });

  it("桌面端首屏小页撑不满容器时会主动续页（无需用户滚动）", async () => {
    mockEntries(entries, true);
    mockFetchNextPage.mockClear();
    render(<PictureMasonry {...defaultProps} />);
    const scroller = screen.getByTestId("picture-masonry-scroll");
    Object.defineProperty(scroller, "clientHeight", {
      configurable: true,
      value: 600,
    });
    Object.defineProperty(scroller, "scrollHeight", {
      configurable: true,
      value: 500,
    });

    await act(async () => {
      vi.advanceTimersByTime(20);
      await Promise.resolve();
    });

    expect(mockFetchNextPage).toHaveBeenCalledTimes(1);
  });

  it("桌面端内部滚动容器可滚动时首屏小页不主动续页", async () => {
    mockEntries(entries, true);
    mockFetchNextPage.mockClear();
    render(<PictureMasonry {...defaultProps} />);
    const scroller = screen.getByTestId("picture-masonry-scroll");
    Object.defineProperty(scroller, "clientHeight", {
      configurable: true,
      value: 600,
    });
    Object.defineProperty(scroller, "scrollHeight", {
      configurable: true,
      value: 1000,
    });

    await act(async () => {
      vi.advanceTimersByTime(20);
      await Promise.resolve();
    });

    expect(mockFetchNextPage).not.toHaveBeenCalled();
  });

  it("瀑布流列数测量完成前不启用首屏查询", () => {
    mockEntries(entries, false);
    vi.mocked(useEntriesInfinite).mockClear();
    const { current: currentContainer } = { current: null };
    vi.mocked(useMasonryColumn).mockReturnValueOnce({
      containerRef: { current: currentContainer },
      currentColumn: 3,
      isReady: false,
    });

    render(<PictureMasonry {...defaultProps} />);

    expect(vi.mocked(useEntriesInfinite).mock.calls.at(-1)?.[1]).toBe(false);
  });

  it("切换多图叠加后重建 Virtuoso：新滚动容器接管触底翻页，旧容器监听已移除", async () => {
    mockEntries(entries, true);
    mockFetchNextPage.mockClear();
    render(<PictureMasonry {...defaultProps} />);
    await act(async () => {
      await Promise.resolve();
    });
    const oldScroller = screen.getByTestId("picture-masonry-scroll");

    act(() => {
      setUISetting("pictureMultiStack", false);
    });
    await act(async () => {
      await Promise.resolve();
    });

    try {
      const newScroller = screen.getByTestId("picture-masonry-scroll");
      expect(newScroller).not.toBe(oldScroller);

      act(() => {
        newScroller.dispatchEvent(new Event("scroll"));
      });
      expect(mockFetchNextPage).toHaveBeenCalledTimes(1);

      // 旧节点已卸载，不应再触发翻页
      act(() => {
        oldScroller.dispatchEvent(new Event("scroll"));
      });
      expect(mockFetchNextPage).toHaveBeenCalledTimes(1);
    } finally {
      setUISetting("pictureMultiStack", true);
    }
  });

  it("分页加载第 2 页后，已挂载格子拿到的灯箱 gallery 包含后续页条目", async () => {
    const first = makeEntry("p1");
    const second = makeEntry("p2");
    mockEntryPages([[first]]);
    const { rerender } = render(<PictureMasonry {...defaultProps} />);
    await act(async () => {
      await Promise.resolve();
    });
    expect(
      screen.getByTestId("picture-item-p1").getAttribute("data-gallery-ids"),
    ).toBe("p1");

    mockEntryPages([[first], [second]]);
    rerender(<PictureMasonry {...defaultProps} />);
    await act(async () => {
      await Promise.resolve();
    });

    // 首屏挂载的 ItemContent 闭包仍在使用，但 gallery 必须来自最新 context
    expect(
      screen.getByTestId("picture-item-p1").getAttribute("data-gallery-ids"),
    ).toBe("p1,p2");
    expect(
      screen.getByTestId("picture-item-p2").getAttribute("data-gallery-ids"),
    ).toBe("p1,p2");
  });

  it("多图叠加关：同一条目还有格子没滚出顶部时不标读，全部滚出后才标读", async () => {
    setUISetting("pictureMultiStack", false);
    setUISetting("readDecisionByView", { picture: "scrollPast" });

    let observerCallback: IntersectionObserverCallback | undefined;
    globalThis.IntersectionObserver = class {
      constructor(callback: IntersectionObserverCallback) {
        observerCallback = callback;
      }
      observe = vi.fn();
      disconnect = vi.fn();
      unobserve = vi.fn();
      takeRecords = () => [];
      root = null;
      rootMargin = "";
      thresholds = [];
    } as unknown as typeof IntersectionObserver;

    try {
      const multi = {
        ...makeEntry("m"),
        content:
          '<img src="https://example.com/m-2.jpg"><img src="https://example.com/m-3.jpg">',
      };
      mockEntries([multi]);

      render(<PictureMasonry {...defaultProps} unreadOnly />);

      const tiles = screen
        .getAllByTestId("picture-item-m")
        .map((el) => el.closest("[data-entry-id]") as HTMLElement);
      expect(tiles).toHaveLength(3);
      const tile0 = tiles[0]!;
      const tile1 = tiles[1]!;
      const tile2 = tiles[2]!;
      const rect = (bottom: number) => () => ({
        x: 0,
        y: bottom - 40,
        width: 160,
        height: 40,
        top: bottom - 40,
        bottom,
        left: 0,
        right: 160,
        toJSON: () => ({}),
      });
      tile0.getBoundingClientRect = rect(0);
      tile1.getBoundingClientRect = rect(300);
      tile2.getBoundingClientRect = rect(600);

      const fire = (target: HTMLElement) => {
        act(() => {
          observerCallback!(
            [
              {
                isIntersecting: true,
                target,
              } as unknown as IntersectionObserverEntry,
              {
                isIntersecting: false,
                target,
                boundingClientRect: {
                  bottom: target.getBoundingClientRect().bottom,
                },
                rootBounds: { top: 10 },
              } as unknown as IntersectionObserverEntry,
            ],
            {} as IntersectionObserver,
          );
        });
      };

      // 第一格滚出顶部，但第 2、3 格还在视口里：先不标读
      fire(tile0);
      await flushMarkReadBatch();
      expect(mockMarkManyAsRead).not.toHaveBeenCalled();

      // 第 2 格滚出、第 3 格还在视口里：仍不标读
      tile1.getBoundingClientRect = rect(0);
      fire(tile1);
      await flushMarkReadBatch();
      expect(mockMarkManyAsRead).not.toHaveBeenCalled();

      // 最后一格也滚出顶部后才整条标读
      tile2.getBoundingClientRect = rect(0);
      fire(tile2);
      await flushMarkReadBatch();
      expect(mockMarkManyAsRead).toHaveBeenCalledWith(
        { ids: ["m"], read: true, skipInvalidate: true },
        expect.objectContaining({ onSuccess: expect.any(Function) }),
      );
    } finally {
      setUISetting("pictureMultiStack", true);
    }
  });

  it("多图叠加关 + 虚拟化：同条目还有未挂载格子时不会提前整条标读", async () => {
    setUISetting("pictureMultiStack", false);
    setUISetting("readDecisionByView", { picture: "scrollPast" });

    let observerCallback: IntersectionObserverCallback | undefined;
    globalThis.IntersectionObserver = class {
      constructor(callback: IntersectionObserverCallback) {
        observerCallback = callback;
      }
      observe = vi.fn();
      disconnect = vi.fn();
      unobserve = vi.fn();
      takeRecords = () => [];
      root = null;
      rootMargin = "";
      thresholds = [];
    } as unknown as typeof IntersectionObserver;

    try {
      const multi = {
        ...makeEntry("m"),
        content:
          '<img src="https://example.com/m-2.jpg"><img src="https://example.com/m-3.jpg">',
      };
      mockEntries([multi]);
      // 模拟虚拟瀑布流：同条目只挂载第 1 格，后两格尚未挂载（不在 DOM 里）
      mockVisibleEntryCount.value = 1;

      const { rerender } = render(
        <PictureMasonry {...defaultProps} unreadOnly />,
      );

      const getMountedTiles = () =>
        screen
          .getAllByTestId("picture-item-m")
          .map((el) => el.closest("[data-entry-id]") as HTMLElement);
      const rect = (bottom: number) => () => ({
        x: 0,
        y: bottom - 40,
        width: 160,
        height: 40,
        top: bottom - 40,
        bottom,
        left: 0,
        right: 160,
        toJSON: () => ({}),
      });

      const fire = (target: HTMLElement) => {
        act(() => {
          observerCallback!(
            [
              {
                isIntersecting: true,
                target,
              } as unknown as IntersectionObserverEntry,
              {
                isIntersecting: false,
                target,
                boundingClientRect: {
                  bottom: target.getBoundingClientRect().bottom,
                },
                rootBounds: { top: 10 },
              } as unknown as IntersectionObserverEntry,
            ],
            {} as IntersectionObserver,
          );
        });
      };

      const tile0 = getMountedTiles()[0]!;
      tile0.getBoundingClientRect = rect(0);
      fire(tile0);
      await flushMarkReadBatch();
      expect(mockMarkManyAsRead).not.toHaveBeenCalled();

      // 只补挂载并滚出第 2 格：还缺第 3 格，仍不标读
      mockVisibleEntryCount.value = 2;
      rerender(<PictureMasonry {...defaultProps} unreadOnly />);
      const tile1 = getMountedTiles()[1]!;
      tile1.getBoundingClientRect = rect(0);
      fire(tile1);
      await flushMarkReadBatch();
      expect(mockMarkManyAsRead).not.toHaveBeenCalled();

      // 第 3 格也挂载并滚出顶部：三格齐了才整条标读
      mockVisibleEntryCount.value = 3;
      rerender(<PictureMasonry {...defaultProps} unreadOnly />);
      const tile2 = getMountedTiles()[2]!;
      tile2.getBoundingClientRect = rect(0);
      fire(tile2);
      await flushMarkReadBatch();
      expect(mockMarkManyAsRead).toHaveBeenCalledWith(
        { ids: ["m"], read: true, skipInvalidate: true },
        expect.objectContaining({ onSuccess: expect.any(Function) }),
      );
    } finally {
      mockVisibleEntryCount.value = Number.POSITIVE_INFINITY;
      setUISetting("pictureMultiStack", true);
    }
  });

  it("悬停大图档只渲染装饰状态明确为 clear 的条目（R18 模糊与未取回状态都剔除）", () => {
    setUISetting("pictureLayout", "hover");
    setUISetting("experimentalFeaturesEnabled", true);
    setUISetting("experimentalPictureHover", true);
    mockDecorationStates.set("safe", "clear");
    mockDecorationStates.set("r18", "blur");
    mockDecorationStates.set("pending", "unknown");
    try {
      mockEntries([makeEntry("safe"), makeEntry("r18"), makeEntry("pending")]);

      render(<PictureMasonry {...defaultProps} />);

      expect(screen.getAllByTestId("hover-item-safe")).toHaveLength(1);
      expect(screen.queryByTestId("hover-item-r18")).toBeNull();
      expect(screen.queryByTestId("hover-item-pending")).toBeNull();
      // 只把模糊条目计入隐藏数量，未取回状态不提示
      expect(
        screen.getByText("appearance_view.picture_hover_hidden_count"),
      ).toBeTruthy();
    } finally {
      mockDecorationStates.clear();
      setUISetting("pictureLayout", "grid");
      setUISetting("experimentalFeaturesEnabled", false);
      setUISetting("experimentalPictureHover", false);
    }
  });

  it("悬停大图档在装饰状态全部未取回时不渲染任何清晰条目", () => {
    setUISetting("pictureLayout", "hover");
    setUISetting("experimentalFeaturesEnabled", true);
    setUISetting("experimentalPictureHover", true);
    mockDecorationStates.set("pending-a", "unknown");
    mockDecorationStates.set("pending-b", "unknown");
    try {
      mockEntries([makeEntry("pending-a"), makeEntry("pending-b")]);

      render(<PictureMasonry {...defaultProps} />);

      expect(screen.queryByTestId("hover-item-pending-a")).toBeNull();
      expect(screen.queryByTestId("hover-item-pending-b")).toBeNull();
      expect(
        screen.queryByText("appearance_view.picture_hover_hidden_count"),
      ).toBeNull();
    } finally {
      mockDecorationStates.clear();
      setUISetting("pictureLayout", "grid");
      setUISetting("experimentalFeaturesEnabled", false);
      setUISetting("experimentalPictureHover", false);
    }
  });

  it("多图叠加关也不影响悬停大图档：仍一条目一项", () => {
    setUISetting("pictureMultiStack", false);
    setUISetting("pictureLayout", "hover");
    setUISetting("experimentalFeaturesEnabled", true);
    setUISetting("experimentalPictureHover", true);
    try {
      const multi = {
        ...makeEntry("m"),
        content:
          '<img src="https://example.com/m-2.jpg"><img src="https://example.com/m-3.jpg">',
      };
      mockEntries([multi]);

      render(<PictureMasonry {...defaultProps} />);

      // hover 档不渲染 PictureItem 格子（走 PictureHoverList），仍按「一条目一项」传
      expect(screen.queryAllByTestId("picture-item-m")).toHaveLength(0);
      expect(screen.getAllByTestId("hover-item-m")).toHaveLength(1);
    } finally {
      setUISetting("pictureMultiStack", true);
      setUISetting("pictureLayout", "grid");
      setUISetting("experimentalFeaturesEnabled", false);
      setUISetting("experimentalPictureHover", false);
    }
  });
});

function firePictureTouch(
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

describe("PictureMasonry 移动端下拉刷新", () => {
  beforeEach(() => {
    mockPictureRefresh.mockClear();
    mockEntries();
  });

  it("移动端下拉走 useViewRefresh.onRefresh，桌面与详情盖住（isActive=false）时不接管", async () => {
    const { unmount } = render(
      <PictureMasonry {...defaultProps} isMobile />,
    );
    expect(screen.getByTestId("pull-refresh-progress")).toBeTruthy();
    firePictureTouch("touchstart", 100, 100);
    firePictureTouch("touchmove", 100, 240);
    firePictureTouch("touchend", 100, 240);
    await waitFor(() => expect(mockPictureRefresh).toHaveBeenCalledTimes(1));
    unmount();

    mockPictureRefresh.mockClear();
    // 桌面不启用移动端下拉
    const desktop = render(<PictureMasonry {...defaultProps} />);
    expect(screen.queryByTestId("pull-refresh-progress")).toBeNull();
    desktop.unmount();

    // 移动端详情打开（isActive=false）不接管
    render(<PictureMasonry {...defaultProps} isMobile isActive={false} />);
    expect(screen.queryByTestId("pull-refresh-progress")).toBeNull();
    firePictureTouch("touchstart", 100, 100);
    firePictureTouch("touchmove", 100, 240);
    firePictureTouch("touchend", 100, 240);
    expect(mockPictureRefresh).not.toHaveBeenCalled();
  });
});
