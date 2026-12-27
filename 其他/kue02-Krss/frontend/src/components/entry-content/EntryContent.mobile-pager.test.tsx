import { act, cleanup, render, screen } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { Entry } from "@/types/api";

const state = vi.hoisted(() => ({
  queryEntry: undefined as Entry | undefined,
  autoMarkOnOpen: true,
  generalAutoReadability: true,
  aiAutoSummary: true,
  markAsRead: vi.fn(),
  deferUnreadRemovals: vi.fn(),
  deferredIds: [] as string[],
  openFeedback: vi.fn(),
  readCompleteFeedback: vi.fn(),
  scrollToTop: vi.fn(),
  lastReadabilityAuto: undefined as boolean | undefined,
  lastTranslateAuto: undefined as boolean | undefined,
  lastSummaryAuto: undefined as boolean | undefined,
  bodyShowBackToTop: undefined as boolean | undefined,
  edgePeekRendered: false,
  queryClient: {} as Record<string, never>,
  toggleReadable: vi.fn(),
  ttsStop: vi.fn(),
  ttsPlay: vi.fn(),
  ttsReloadSegments: vi.fn(),
}));

function makeEntry(patch: Partial<Entry> = {}): Entry {
  return {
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
    ...patch,
  } as Entry;
}

vi.mock("./EntryContentHeader", () => ({ EntryContentHeader: () => <div /> }));
vi.mock("./EntryContentBody", () => ({
  EntryContentBody: (props: { showBackToTop?: boolean }) => {
    state.bodyShowBackToTop = props.showBackToTop;
    return <div data-testid="body" />;
  },
}));
vi.mock("./EntryToc", () => ({ EntryToc: () => null }));
vi.mock("./ReadingProgressBar", () => ({ ReadingProgressBar: () => null }));
vi.mock("./OriginalSiteView", () => ({ OriginalSiteView: () => null }));
vi.mock("@/components/mobile/MobileEntryEdgePeek", () => ({
  MobileEntryEdgePeek: () => {
    state.edgePeekRendered = true;
    return <div data-testid="edge-peek" />;
  },
}));
vi.mock("@heroui/react", () => ({
  Button: (props: { children?: React.ReactNode; onPress?: () => void }) => (
    <button onClick={props.onPress}>{props.children}</button>
  ),
}));
vi.mock("react-i18next", () => ({
  useTranslation: () => ({
    t: (key: string, options?: { count?: number }) =>
      options?.count === undefined ? key : `${key}:${options.count}`,
  }),
}));
vi.mock("@tanstack/react-query", () => ({
  useQueryClient: () => state.queryClient,
  useQuery: () => ({ data: undefined }),
  QueryClient: class {
    constructor() {}
  },
}));
vi.mock("@/lib/entry-cache", () => ({ findCachedListEntry: () => undefined }));
vi.mock("@/hooks/useEntries", () => ({
  useEntry: () => ({
    data: state.queryEntry,
    isLoading: false,
    isError: false,
    refetch: vi.fn(),
  }),
  useMarkAsRead: () => ({ mutate: state.markAsRead }),
  useMarkAsStarred: () => ({ mutate: vi.fn() }),
}));
vi.mock("@/hooks/useAISettings", () => ({
  useAISettings: () => ({ data: { autoSummary: state.aiAutoSummary } }),
}));
vi.mock("@/hooks/useGeneralSettings", () => ({
  useGeneralSettings: () => ({
    data: { autoReadability: state.generalAutoReadability },
  }),
}));
vi.mock("@/hooks/useFeeds", () => ({ useFeeds: () => ({ data: [] }) }));
vi.mock("@/hooks/useEntryContentScroll", () => ({
  useEntryContentScroll: () => ({
    scrollRef: { current: null },
    isAtTop: true,
    scrollNode: null,
  }),
}));
vi.mock("@/hooks/useScrollToTop", () => ({
  useScrollToTop: (target: unknown, scope: string, enabled: boolean) => {
    state.scrollToTop({ target, scope, enabled });
  },
}));
vi.mock("@/hooks/useEntryFeedback", () => ({
  useEntryOpenFeedback: (entryId: string | null) => {
    state.openFeedback(entryId);
  },
  useEntryReadCompleteFeedback: (entryId: string | null) => {
    state.readCompleteFeedback(entryId);
  },
}));
vi.mock("@/hooks/useReadDecisionSetting", () => ({
  useReadDecisionSetting: () => ({
    marksReadOnOpenFor: () => state.autoMarkOnOpen,
  }),
}));
vi.mock("@/hooks/useReadability", () => ({
  useReadability: (args: { autoReadability?: boolean }) => {
    state.lastReadabilityAuto = args.autoReadability;
    return {
      isReadableLoading: false,
      readabilitySettled: true,
      readableContent: undefined,
      readableError: null,
      isReadableActive: false,
      baseContent: "<p>body</p>",
      handleToggleReadable: state.toggleReadable,
      handleForceRefreshReadable: vi.fn(),
      handleRescoreQuality: vi.fn(),
      isRescoringQuality: false,
    };
  },
}));
vi.mock("@/hooks/useAITranslation", () => ({
  useAITranslation: (args: { autoTranslate?: boolean }) => {
    state.lastTranslateAuto = args.autoTranslate;
    return {
      isTranslating: false,
      translationSettled: true,
      hasTranslation: false,
      translationDisabled: false,
      displayTitle: undefined,
      translatedContentBlocks: null,
      combinedTranslatedContent: null,
      translationError: null,
      handleToggleTranslation: vi.fn(),
    };
  },
}));
vi.mock("@/hooks/useAISummary", () => ({
  useAISummary: (args: { autoSummary?: boolean }) => {
    state.lastSummaryAuto = args.autoSummary;
    return {
      aiSummary: null,
      isLoadingSummary: false,
      summaryError: null,
      handleToggleSummary: vi.fn(),
      handleRegenerateSummary: vi.fn(),
    };
  },
}));
vi.mock("@/stores/translation-store", () => ({
  useTranslationStore: () => undefined,
}));
vi.mock("@/components/entry-list/deferred-removal", () => ({
  deferUnreadRemovals: state.deferUnreadRemovals,
}));
vi.mock("@/lib/auto-translate", () => ({
  resolveEntryAutoTranslate: () => true,
}));
vi.mock("@/hooks/useTextToSpeech", () => ({
  useTextToSpeech: () => ({
    supported: true,
    status: "idle",
    index: 0,
    progress: 0,
    rate: 1,
    total: 0,
    play: state.ttsPlay,
    pause: vi.fn(),
    resume: vi.fn(),
    stop: state.ttsStop,
    prev: vi.fn(),
    next: vi.fn(),
    setRate: vi.fn(),
    reloadSegments: state.ttsReloadSegments,
  }),
}));
vi.mock("@/hooks/useUISettings", () => ({
  useUISettingKey: (key: string) =>
    key === "ttsRate" ? 1 : key === "ttsVoiceURI" ? "" : undefined,
  setUISetting: vi.fn(),
}));

type EntryContentModule = typeof import("./EntryContent");

async function loadEntryContent(): Promise<EntryContentModule["EntryContent"]> {
  const module = await import("./EntryContent");
  return module.EntryContent;
}

function renderEntryContent(
  EntryContent: EntryContentModule["EntryContent"],
  props: {
    pageActive?: boolean;
    arrivedBySwitch?: boolean;
  } = {},
) {
  return render(
    <EntryContent
      entryId="entry-1"
      isMobile
      pageActive={props.pageActive}
      arrivedBySwitch={props.arrivedBySwitch}
    />,
  );
}

beforeEach(() => {
  vi.useFakeTimers();
  state.queryEntry = makeEntry();
  state.autoMarkOnOpen = true;
  state.generalAutoReadability = true;
  state.aiAutoSummary = true;
  state.lastReadabilityAuto = undefined;
  state.lastTranslateAuto = undefined;
  state.lastSummaryAuto = undefined;
  state.bodyShowBackToTop = undefined;
  state.edgePeekRendered = false;
  state.markAsRead.mockReset();
  state.deferUnreadRemovals.mockReset();
  state.deferredIds = [];
  state.deferUnreadRemovals.mockImplementation(
    (_queryClient: unknown, ids: Set<string>) => {
      for (const id of ids) state.deferredIds.push(id);
    },
  );
  state.openFeedback.mockReset();
  state.readCompleteFeedback.mockReset();
  state.scrollToTop.mockReset();
  state.toggleReadable.mockReset();
  state.ttsStop.mockReset();
  state.ttsPlay.mockReset();
  state.ttsReloadSegments.mockReset();
});

afterEach(() => {
  cleanup();
  vi.useRealTimers();
});

describe("EntryContent · 滑入 5 秒已读倒计时", () => {
  it("滑入未读文章：不立即标已读，5 秒倒计时结束后标一次并记入延迟摘除", async () => {
    const EntryContent = await loadEntryContent();
    const { unmount } = renderEntryContent(EntryContent, {
      pageActive: true,
      arrivedBySwitch: true,
    });

    expect(state.markAsRead).not.toHaveBeenCalled();
    const bar = screen.getByRole("progressbar");
    expect(bar.getAttribute("aria-valuenow")).toBe("5");
    expect(bar.textContent).toContain("entry.read_countdown:5");
    expect(screen.getByTestId("edge-peek")).toBeTruthy();
    expect(state.bodyShowBackToTop).toBe(true);

    act(() => {
      vi.advanceTimersByTime(1000);
    });
    expect(screen.getByRole("progressbar").getAttribute("aria-valuenow")).toBe("4");

    act(() => {
      vi.advanceTimersByTime(4000);
    });
    expect(state.markAsRead).toHaveBeenCalledTimes(1);
    expect(state.markAsRead).toHaveBeenCalledWith({
      id: "entry-1",
      read: true,
      skipInvalidate: true,
    });
    expect(screen.queryByRole("progressbar")).toBeNull();

    act(() => {
      vi.advanceTimersByTime(5000);
    });
    expect(state.markAsRead).toHaveBeenCalledTimes(1);

    unmount();
    expect(state.deferUnreadRemovals).toHaveBeenCalled();
    expect(state.deferredIds).toContain("entry-1");
  });

  it("2.5 秒内切走（pageActive=false）→ 停止计时且不标已读；再滑回来重新从 5 开始", async () => {
    const EntryContent = await loadEntryContent();
    const props = { pageActive: true, arrivedBySwitch: true };
    const { rerender } = renderEntryContent(EntryContent, props);

    act(() => {
      vi.advanceTimersByTime(2500);
    });
    expect(screen.getByRole("progressbar").getAttribute("aria-valuenow")).toBe("3");

    rerender(
      <EntryContent
        entryId="entry-1"
        isMobile
        pageActive={false}
        arrivedBySwitch={false}
      />,
    );
    expect(screen.queryByRole("progressbar")).toBeNull();
    expect(screen.queryByTestId("edge-peek")).toBeNull();
    expect(state.bodyShowBackToTop).toBe(false);

    act(() => {
      vi.advanceTimersByTime(10000);
    });
    expect(state.markAsRead).not.toHaveBeenCalled();

    rerender(
      <EntryContent
        entryId="entry-1"
        isMobile
        pageActive
        arrivedBySwitch
      />,
    );
    expect(screen.getByRole("progressbar").getAttribute("aria-valuenow")).toBe("5");
    act(() => {
      vi.advanceTimersByTime(5000);
    });
    expect(state.markAsRead).toHaveBeenCalledTimes(1);
  });

  it("已读条目不显示不倒计时；手动档不显示不标；初始打开立即标且不显示倒计时", async () => {
    const EntryContent = await loadEntryContent();

    // 已读
    state.queryEntry = makeEntry({ read: true });
    const readView = renderEntryContent(EntryContent, {
      pageActive: true,
      arrivedBySwitch: true,
    });
    expect(screen.queryByRole("progressbar")).toBeNull();
    act(() => {
      vi.advanceTimersByTime(6000);
    });
    expect(state.markAsRead).not.toHaveBeenCalled();
    readView.unmount();

    // 手动标记已读档
    state.queryEntry = makeEntry({ read: false });
    state.autoMarkOnOpen = false;
    const manualView = renderEntryContent(EntryContent, {
      pageActive: true,
      arrivedBySwitch: true,
    });
    expect(screen.queryByRole("progressbar")).toBeNull();
    act(() => {
      vi.advanceTimersByTime(6000);
    });
    expect(state.markAsRead).not.toHaveBeenCalled();
    manualView.unmount();

    // 初始从列表打开：立即标已读，不显示倒计时
    state.autoMarkOnOpen = true;
    renderEntryContent(EntryContent, {
      pageActive: true,
      arrivedBySwitch: false,
    });
    expect(state.markAsRead).toHaveBeenCalledTimes(1);
    expect(state.markAsRead).toHaveBeenCalledWith({
      id: "entry-1",
      read: true,
      skipInvalidate: true,
    });
    expect(screen.queryByRole("progressbar")).toBeNull();
  });

  it("已松手提交切换（pager.switching=true）时当前页立即停掉倒计时，不标已读", async () => {
    const EntryContent = await loadEntryContent();
    const { MobileEntryPagerContext } = await import(
      "@/components/mobile/mobile-entry-pager-context"
    );
    const { rerender } = renderEntryContent(EntryContent, {
      pageActive: true,
      arrivedBySwitch: true,
    });
    act(() => {
      vi.advanceTimersByTime(2000);
    });
    expect(screen.getByRole("progressbar").getAttribute("aria-valuenow")).toBe("3");
    expect(screen.getByTestId("edge-peek")).toBeTruthy();

    rerender(
      <MobileEntryPagerContext.Provider
        value={{ requestSiblingSwitch: () => true, switching: true }}
      >
        <EntryContent
          entryId="entry-1"
          isMobile
          pageActive
          arrivedBySwitch
        />
      </MobileEntryPagerContext.Provider>,
    );
    expect(screen.queryByRole("progressbar")).toBeNull();
    // 转场期间旧页不挂载页边预览，避免被再次拉出预览条
    expect(screen.queryByTestId("edge-peek")).toBeNull();
    act(() => {
      vi.advanceTimersByTime(10000);
    });
    expect(state.markAsRead).not.toHaveBeenCalled();
  });

  it("倒计时中条目被其它方式标为已读（queryEntry.read=true）→ 立即消失且不再标", async () => {
    const EntryContent = await loadEntryContent();
    const { rerender } = renderEntryContent(EntryContent, {
      pageActive: true,
      arrivedBySwitch: true,
    });
    act(() => {
      vi.advanceTimersByTime(2000);
    });
    expect(screen.getByRole("progressbar").getAttribute("aria-valuenow")).toBe("3");

    state.queryEntry = makeEntry({ read: true });
    rerender(
      <EntryContent
        entryId="entry-1"
        isMobile
        pageActive
        arrivedBySwitch
      />,
    );
    expect(screen.queryByRole("progressbar")).toBeNull();

    act(() => {
      vi.advanceTimersByTime(10000);
    });
    expect(state.markAsRead).not.toHaveBeenCalled();
  });

  it("邻页（pageActive=false）：不自动已读、不跑阅读模式/翻译/摘要、不挂页边预览", async () => {
    const EntryContent = await loadEntryContent();
    renderEntryContent(EntryContent, {
      pageActive: false,
      arrivedBySwitch: false,
    });

    expect(screen.queryByRole("progressbar")).toBeNull();
    expect(state.markAsRead).not.toHaveBeenCalled();
    expect(screen.queryByTestId("edge-peek")).toBeNull();
    expect(state.bodyShowBackToTop).toBe(false);
    expect(state.openFeedback).toHaveBeenLastCalledWith(null);
    expect(state.readCompleteFeedback).toHaveBeenLastCalledWith(null);
    expect(state.scrollToTop).toHaveBeenLastCalledWith(
      expect.objectContaining({ enabled: false }),
    );
    expect(state.lastReadabilityAuto).toBe(false);
    expect(state.lastTranslateAuto).toBe(false);
    expect(state.lastSummaryAuto).toBe(false);
  });

  it("激活页（pageActive=true）：正常开启自动副作用与阅读反馈", async () => {
    const EntryContent = await loadEntryContent();
    renderEntryContent(EntryContent, {
      pageActive: true,
      arrivedBySwitch: false,
    });

    expect(screen.getByTestId("edge-peek")).toBeTruthy();
    expect(state.bodyShowBackToTop).toBe(true);
    expect(state.openFeedback).toHaveBeenLastCalledWith("entry-1");
    expect(state.readCompleteFeedback).toHaveBeenLastCalledWith("entry-1");
    expect(state.scrollToTop).toHaveBeenLastCalledWith(
      expect.objectContaining({ enabled: true }),
    );
    expect(state.lastReadabilityAuto).toBe(true);
    expect(state.lastTranslateAuto).toBe(true);
    expect(state.lastSummaryAuto).toBe(true);
  });

  it("B1：详情开始关闭（detailActive=false，pageActive 仍为 true）→ 倒计时立即隐藏，推进 5000ms 与卸载都不标已读", async () => {
    const EntryContent = await loadEntryContent();
    const { MobileEntryPagerContext } = await import(
      "@/components/mobile/mobile-entry-pager-context"
    );
    const { rerender, unmount } = renderEntryContent(EntryContent, {
      pageActive: true,
      arrivedBySwitch: true,
    });
    act(() => {
      vi.advanceTimersByTime(2000);
    });
    expect(screen.getByRole("progressbar").getAttribute("aria-valuenow")).toBe("3");

    // 关闭详情后的离场动画期间：正文仍挂载且 pageActive=true，但 pager 已把 active 置 false
    rerender(
      <MobileEntryPagerContext.Provider
        value={{
          requestSiblingSwitch: () => true,
          switching: false,
          detailActive: false,
        }}
      >
        <EntryContent
          entryId="entry-1"
          isMobile
          pageActive
          arrivedBySwitch
        />
      </MobileEntryPagerContext.Provider>,
    );
    expect(screen.queryByRole("progressbar")).toBeNull();

    act(() => {
      vi.advanceTimersByTime(10000);
    });
    expect(state.markAsRead).not.toHaveBeenCalled();

    unmount();
    act(() => {
      vi.advanceTimersByTime(10000);
    });
    expect(state.markAsRead).not.toHaveBeenCalled();
  });

  it("B2：pageActive true→false 时旧页立即停止 TTS", async () => {
    const EntryContent = await loadEntryContent();
    const { rerender } = renderEntryContent(EntryContent, {
      pageActive: true,
      arrivedBySwitch: false,
    });
    state.ttsStop.mockClear();

    rerender(
      <EntryContent
        entryId="entry-1"
        isMobile
        pageActive={false}
        arrivedBySwitch={false}
      />,
    );
    expect(state.ttsStop).toHaveBeenCalledTimes(1);

    // 已停在邻页时再次因其它 prop 更新不应重复触发 stop
    rerender(
      <EntryContent
        entryId="entry-1"
        isMobile
        pageActive={false}
        arrivedBySwitch
      />,
    );
    expect(state.ttsStop).toHaveBeenCalledTimes(1);
  });

  it("N4：快捷键 g 仅激活页响应，邻页不切换阅读模式", async () => {
    const EntryContent = await loadEntryContent();
    const { rerender } = renderEntryContent(EntryContent, {
      pageActive: false,
      arrivedBySwitch: false,
    });

    act(() => {
      window.dispatchEvent(
        new KeyboardEvent("keydown", { key: "g", bubbles: true, cancelable: true }),
      );
    });
    expect(state.toggleReadable).not.toHaveBeenCalled();

    rerender(
      <EntryContent
        entryId="entry-1"
        isMobile
        pageActive
        arrivedBySwitch={false}
      />,
    );
    act(() => {
      window.dispatchEvent(
        new KeyboardEvent("keydown", { key: "g", bubbles: true, cancelable: true }),
      );
    });
    expect(state.toggleReadable).toHaveBeenCalledTimes(1);
  });

  it("N5①：倒计时完成后手动标回未读 → 同一次停留不重启；滑走再滑回重新出现 5 秒倒计时", async () => {
    const EntryContent = await loadEntryContent();
    const { rerender } = renderEntryContent(EntryContent, {
      pageActive: true,
      arrivedBySwitch: true,
    });
    act(() => {
      vi.advanceTimersByTime(5000);
    });
    expect(state.markAsRead).toHaveBeenCalledTimes(1);

    // 手动标回未读（同一次停留）：不应自动再次倒数
    state.queryEntry = makeEntry({ read: true });
    rerender(
      <EntryContent entryId="entry-1" isMobile pageActive arrivedBySwitch />,
    );
    state.queryEntry = makeEntry({ read: false });
    rerender(
      <EntryContent entryId="entry-1" isMobile pageActive arrivedBySwitch />,
    );
    expect(screen.queryByRole("progressbar")).toBeNull();
    act(() => {
      vi.advanceTimersByTime(10000);
    });
    expect(state.markAsRead).toHaveBeenCalledTimes(1);

    // 滑走再滑回：开启新一轮滑入停留，重新倒计时 5 秒后再标已读
    rerender(
      <EntryContent
        entryId="entry-1"
        isMobile
        pageActive={false}
        arrivedBySwitch={false}
      />,
    );
    rerender(
      <EntryContent entryId="entry-1" isMobile pageActive arrivedBySwitch />,
    );
    expect(screen.getByRole("progressbar").getAttribute("aria-valuenow")).toBe("5");
    act(() => {
      vi.advanceTimersByTime(5000);
    });
    expect(state.markAsRead).toHaveBeenCalledTimes(2);
    expect(state.markAsRead).toHaveBeenLastCalledWith({
      id: "entry-1",
      read: true,
      skipInvalidate: true,
    });
  });

  it("N5②：倒计时进行中手动标已读又标回未读（同一次停留）→ 不重新倒计时、不再次标已读；滑走再滑回才重新倒计时", async () => {
    const EntryContent = await loadEntryContent();
    const { rerender } = renderEntryContent(EntryContent, {
      pageActive: true,
      arrivedBySwitch: true,
    });
    act(() => {
      vi.advanceTimersByTime(2000);
    });
    expect(screen.getByRole("progressbar").getAttribute("aria-valuenow")).toBe("3");

    state.queryEntry = makeEntry({ read: true });
    rerender(
      <EntryContent entryId="entry-1" isMobile pageActive arrivedBySwitch />,
    );
    expect(screen.queryByRole("progressbar")).toBeNull();

    state.queryEntry = makeEntry({ read: false });
    rerender(
      <EntryContent entryId="entry-1" isMobile pageActive arrivedBySwitch />,
    );
    expect(screen.queryByRole("progressbar")).toBeNull();
    act(() => {
      vi.advanceTimersByTime(10000);
    });
    expect(state.markAsRead).not.toHaveBeenCalled();

    // 重新滑入 → 新一轮停留，手动标回未读的篇目重新走 5 秒倒计时
    rerender(
      <EntryContent
        entryId="entry-1"
        isMobile
        pageActive={false}
        arrivedBySwitch={false}
      />,
    );
    rerender(
      <EntryContent entryId="entry-1" isMobile pageActive arrivedBySwitch />,
    );
    expect(screen.getByRole("progressbar").getAttribute("aria-valuenow")).toBe("5");
    act(() => {
      vi.advanceTimersByTime(5000);
    });
    expect(state.markAsRead).toHaveBeenCalledTimes(1);
    expect(state.markAsRead).toHaveBeenCalledWith({
      id: "entry-1",
      read: true,
      skipInvalidate: true,
    });
  });
});