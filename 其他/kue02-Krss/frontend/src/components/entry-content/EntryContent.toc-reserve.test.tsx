import { act, cleanup, render, screen } from "@testing-library/react";
import { afterEach, describe, expect, it, vi } from "vitest";

/**
 * P1 回归：固定态正文让位（240px）必须同时满足「已固定 + 当前确实展开」。
 * 只固定但目录收起成条时不能再白留一栏。
 *
 * 只测接线：把 EntryToc 换成探针，抓 `onExpandedChange` 手动驱动展开/收起；
 * 正文用探针节点，检查其外层包裹 div 的 padding。
 */
const tocProps = vi.hoisted(
  () => [] as Array<{ onExpandedChange?: (expanded: boolean) => void }>,
);

vi.mock("./EntryToc", () => ({
  EntryToc: (props: { onExpandedChange?: (expanded: boolean) => void }) => {
    tocProps.push({ onExpandedChange: props.onExpandedChange });
    return null;
  },
}));
vi.mock("./EntryContentHeader", () => ({ EntryContentHeader: () => <div /> }));
vi.mock("./EntryContentBody", () => ({
  EntryContentBody: () => <div data-testid="toc-body" />,
}));
vi.mock("./ReadingProgressBar", () => ({ ReadingProgressBar: () => null }));
vi.mock("./OriginalSiteView", () => ({ OriginalSiteView: () => null }));
vi.mock("@/components/mobile/MobileEntryEdgePeek", () => ({ MobileEntryEdgePeek: () => null }));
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
vi.mock("@/hooks/useEntries", () => ({
    useSetNotInterested: () => ({ mutate: vi.fn() }),
    useSetInterested: () => ({ mutate: vi.fn() }),
    useRecommendedCount: () => ({ data: { count: 0 } }),
  useEntry: () => ({
    data: {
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
    },
    isLoading: false,
  }),
  useMarkAsRead: () => ({ mutate: vi.fn() }),
  useMarkAsStarred: () => ({ mutate: vi.fn() }),
}));
vi.mock("@/hooks/useAISettings", () => ({ useAISettings: () => ({ data: {} }) }));
vi.mock("@/hooks/useGeneralSettings", () => ({
  useGeneralSettings: () => ({ data: {} }),
}));
vi.mock("@/hooks/useFeeds", () => ({ useFeeds: () => ({ data: [] }) }));
vi.mock("@/hooks/useEntryContentScroll", () => ({
  useEntryContentScroll: () => ({
    scrollRef: { current: null },
    isAtTop: true,
    scrollNode: null,
  }),
}));
vi.mock("@/hooks/useScrollToTop", () => ({ useScrollToTop: () => {} }));
vi.mock("@/hooks/useReadability", () => ({
  useReadability: () => ({ data: undefined, isLoading: false, error: null }),
}));
vi.mock("@/hooks/useAISummary", () => ({
  useAISummary: () => ({
    summary: null,
    isLoading: false,
    isLoadingSummary: false,
    error: null,
    usage: null,
    toggle: vi.fn(),
  }),
}));
vi.mock("@/hooks/useAITranslation", () => ({
  useAITranslation: () => ({
    isTranslating: false,
    hasTranslation: false,
    isDisabled: false,
    error: null,
    usage: null,
    toggle: vi.fn(),
  }),
}));
vi.mock("@/stores/translation-store", () => ({
  useTranslationStore: () => ({ translatedContent: null }),
}));
vi.mock("@/components/entry-list/deferred-removal", () => ({
  deferUnremovals: vi.fn(),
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

afterEach(() => {
  cleanup();
  tocProps.length = 0;
});

async function renderContent(props: {
  tocPinned?: boolean;
  tocDefaultExpanded?: boolean;
  tocSide?: "left" | "right";
}) {
  const { EntryContent } = await import("./EntryContent");
  render(<EntryContent entryId="entry-1" {...props} />);
  const body = screen.getByTestId("toc-body");
  const wrapper = body.parentElement as HTMLElement;
  if (!wrapper) throw new Error("body wrapper not found");
  return wrapper;
}

describe("EntryContent 固定态正文让位", () => {
  it("已固定但目录未展开时不保留 240px 空白", async () => {
    const wrapper = await renderContent({ tocPinned: true, tocDefaultExpanded: false });
    expect(wrapper.style.paddingLeft).toBe("");
    expect(wrapper.style.paddingRight).toBe("");
  });

  it("已固定且默认展开（右侧）→ 右侧留 240px", async () => {
    const wrapper = await renderContent({
      tocPinned: true,
      tocDefaultExpanded: true,
      tocSide: "right",
    });
    expect(wrapper.style.paddingRight).toBe("240px");
    expect(wrapper.style.paddingLeft).toBe("");
  });

  it("已固定且默认展开（左侧）→ 左侧留 240px", async () => {
    const wrapper = await renderContent({
      tocPinned: true,
      tocDefaultExpanded: true,
      tocSide: "left",
    });
    expect(wrapper.style.paddingLeft).toBe("240px");
    expect(wrapper.style.paddingRight).toBe("");
  });

  it("固定后点收起（onExpandedChange(false)）→ 撤掉 240px", async () => {
    const wrapper = await renderContent({
      tocPinned: true,
      tocDefaultExpanded: true,
      tocSide: "right",
    });
    expect(wrapper.style.paddingRight).toBe("240px");

    act(() => {
      tocProps[tocProps.length - 1]?.onExpandedChange?.(false);
    });
    expect(wrapper.style.paddingRight).toBe("");
  });

  it("固定但收起后重新展开（onExpandedChange(true)）→ 恢复 240px", async () => {
    const wrapper = await renderContent({
      tocPinned: true,
      tocDefaultExpanded: false,
      tocSide: "right",
    });
    expect(wrapper.style.paddingRight).toBe("");

    act(() => {
      tocProps[tocProps.length - 1]?.onExpandedChange?.(true);
    });
    expect(wrapper.style.paddingRight).toBe("240px");
  });
});
