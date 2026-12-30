import { act, cleanup, render, screen } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import type { Entry } from "@/types/api";

// 查看原文入口的接管判定：现在由后端按已启用插件的 OriginalSiteRenderer 通用匹配，
// 前端不再按微信域名硬编码。这里验：命中走同源代理入口；未命中 / 失败 / 未回包回退直接嵌原 URL。

const state = vi.hoisted(() => ({
  match: undefined as { matched: boolean; pluginId?: string } | undefined,
  pending: false,
  feedMode: null as "reader" | "rss" | "site" | null,
  entryUrl: undefined as string | undefined,
  resolveAutoTranslate: false,
}));

const aiHookArgs = vi.hoisted(() => ({
  translation: [] as Array<{ autoTranslate?: boolean; bilingual?: boolean }>,
  summary: [] as Array<{ autoSummary?: boolean }>,
}));

const viewProps = vi.hoisted(
  () => [] as Array<{ url?: string | null; frameSrc?: string | null; pending?: boolean }>,
);

const entry: Entry = {
  id: "entry-1",
  feedId: "feed-1",
  title: "Title",
  content: "<p>body</p>",
  url: "https://example.com/post/1",
  read: false,
  starred: false,
  muted: false,
  publishedAt: "2024-01-01T09:00:00.000Z",
  createdAt: "2024-01-01T09:00:00.000Z",
  updatedAt: "2024-01-01T09:00:00.000Z",
} as unknown as Entry;

vi.mock("./EntryContentHeader", () => ({
  EntryContentHeader: (props: { onToggleOriginalSite?: () => void }) => (
    <button onClick={props.onToggleOriginalSite}>toggle-original-site</button>
  ),
}));
vi.mock("./EntryContentBody", () => ({
  EntryContentBody: () => <div data-testid="entry-body" />,
}));
vi.mock("./EntryToc", () => ({ EntryToc: () => null }));
vi.mock("./ReadingProgressBar", () => ({ ReadingProgressBar: () => null }));
vi.mock("./OriginalSiteView", () => ({
  OriginalSiteView: (props: {
    url: string;
    frameSrc?: string | null;
    pending?: boolean;
  }) => {
    viewProps.push({ url: props.url, frameSrc: props.frameSrc, pending: props.pending });
    return <div data-testid="original-site" />;
  },
}));
vi.mock("@/components/mobile/MobileEntryEdgePeek", () => ({
  MobileEntryEdgePeek: () => null,
}));
vi.mock("@/plugins/useOriginalSiteMatch", async (importOriginal) => ({
  ...(await importOriginal<typeof import("@/plugins/useOriginalSiteMatch")>()),
  useOriginalSiteMatch: () => ({ data: state.match, isPending: state.pending }),
}));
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
  QueryClient: class {
    constructor() {}
  },
}));
vi.mock("@/lib/entry-cache", () => ({
  findCachedListEntry: () => undefined,
}));
vi.mock("@/hooks/useEntries", () => ({
  useEntry: () => ({
    data: state.entryUrl ? { ...entry, url: state.entryUrl } : entry,
    isLoading: false,
    isError: false,
    refetch: vi.fn(),
  }),
  useMarkAsRead: () => ({ mutate: vi.fn() }),
  useMarkAsStarred: () => ({ mutate: vi.fn() }),
}));
vi.mock("@/hooks/useAISettings", () => ({
  useAISettings: () => ({ data: { autoSummary: true } }),
}));
vi.mock("@/hooks/useGeneralSettings", () => ({ useGeneralSettings: () => ({ data: {} }) }));
vi.mock("@/hooks/useFeeds", () => ({
  useFeeds: () => ({
    data: state.feedMode
      ? [{ id: "feed-1", articleMode: state.feedMode }]
      : [],
  }),
}));
vi.mock("@/hooks/useEntryContentScroll", () => ({
  useEntryContentScroll: () => ({ scrollRef: { current: null }, isAtTop: true, scrollNode: null }),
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
  useAISummary: (args: { autoSummary?: boolean }) => {
    aiHookArgs.summary.push(args);
    return { aiSummary: null, isLoadingSummary: false, summaryError: null, handleToggleSummary: vi.fn() };
  },
}));
vi.mock("@/hooks/useAITranslation", () => ({
  useAITranslation: (args: { autoTranslate?: boolean; bilingual?: boolean }) => {
    aiHookArgs.translation.push(args);
    return {
      isTranslating: false,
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
vi.mock("@/stores/translation-store", () => ({
  useTranslationStore: () => undefined,
}));
vi.mock("@/components/entry-list/deferred-removal", () => ({
  deferUnreadRemovals: vi.fn(),
}));
vi.mock("@/lib/auto-translate", () => ({
  resolveEntryAutoTranslate: () => state.resolveAutoTranslate,
}));
vi.mock("@/hooks/useUISettings", () => ({
  useUISettingKey: (key: string) =>
    key === "ttsRate" ? 1 : key === "ttsVoiceURI" ? "" : undefined,
  setUISetting: vi.fn(),
}));

async function renderContent() {
  const { EntryContent } = await import("./EntryContent");
  return render(<EntryContent entryId="entry-1" />);
}

beforeEach(() => {
  state.match = undefined;
  state.pending = false;
  state.feedMode = null;
  state.entryUrl = undefined;
  state.resolveAutoTranslate = false;
  viewProps.length = 0;
  aiHookArgs.translation.length = 0;
  aiHookArgs.summary.length = 0;
});

afterEach(() => cleanup());

describe("EntryContent 查看原文入口接管判定", () => {
  it("插件声明命中 → iframe 走同源代理入口", async () => {
    state.match = { matched: true, pluginId: "thirdparty-read" };
    await renderContent();

    await screen.findByText("toggle-original-site");
    screen.getByText("toggle-original-site").click();
    await screen.findByTestId("original-site");

    expect(viewProps.length).toBeGreaterThan(0);
    const last = viewProps[viewProps.length - 1];
    expect(last?.url).toBe("https://example.com/post/1");
    expect(last?.frameSrc).toBe("/api/entries/entry-1/original-site");
    expect(last?.pending).toBe(false);
  });

  it("未命中 → 不传 frameSrc，直接嵌原 URL", async () => {
    state.match = { matched: false };
    await renderContent();

    screen.getByText("toggle-original-site").click();
    await screen.findByTestId("original-site");

    expect(viewProps.length).toBeGreaterThan(0);
    const last = viewProps[viewProps.length - 1];
    expect(last?.url).toBe("https://example.com/post/1");
    expect(last?.frameSrc).toBeUndefined();
    expect(last?.pending).toBe(false);
  });

  it("匹配查询 pending → 先挂加载占位，不挂载指向原 URL 的 iframe", async () => {
    state.pending = true;
    await renderContent();

    await screen.findByText("toggle-original-site");
    screen.getByText("toggle-original-site").click();
    await screen.findByTestId("original-site");

    expect(viewProps.length).toBeGreaterThan(0);
    const last = viewProps[viewProps.length - 1];
    expect(last?.pending).toBe(true);
    expect(last?.frameSrc).toBeUndefined();
  });

  it("接口失败（已 settle、无匹配结果）→ 回落直接嵌原 URL，不阻塞阅读", async () => {
    state.match = undefined;
    state.pending = false;
    await renderContent();

    screen.getByText("toggle-original-site").click();
    await screen.findByTestId("original-site");

    expect(viewProps.length).toBeGreaterThan(0);
    const last = viewProps[viewProps.length - 1];
    expect(last?.url).toBe("https://example.com/post/1");
    expect(last?.frameSrc).toBeUndefined();
    expect(last?.pending).toBe(false);
  });
});

describe("EntryContent 订阅级正文打开方式三态", () => {
  it("articleMode=site 打开即自动加载原文网站，再点工具栏可回到正文", async () => {
    state.feedMode = "site";
    await renderContent();

    await screen.findByTestId("original-site");
    expect(screen.queryByTestId("entry-body")).toBeNull();

    screen.getByText("toggle-original-site").click();
    await screen.findByTestId("entry-body");
    expect(screen.queryByTestId("original-site")).toBeNull();
  });

  it("原文网站模式下不把自动翻译/自动摘要传给 AI hooks", async () => {
    state.feedMode = "site";
    state.resolveAutoTranslate = true;
    await renderContent();

    await screen.findByTestId("original-site");
    expect(aiHookArgs.translation.length).toBeGreaterThan(0);
    expect(aiHookArgs.translation.at(-1)?.autoTranslate).toBe(false);
    expect(aiHookArgs.summary.length).toBeGreaterThan(0);
    expect(aiHookArgs.summary.at(-1)?.autoSummary).toBe(false);
  });

  it("entry.url 为非 http(s) 协议时，订阅设为原文网站也不自动挂原站 iframe", async () => {
    state.feedMode = "site";
    state.entryUrl = "javascript:alert(1)";
    await renderContent();

    await screen.findByTestId("entry-body");
    expect(screen.queryByTestId("original-site")).toBeNull();
  });

  it("手动点过返回正文后，订阅切到别的模式再切回原文网站会重新按默认值加载", async () => {
    state.feedMode = "site";
    const view = await renderContent();
    await screen.findByTestId("original-site");
    await act(async () => {
      screen.getByText("toggle-original-site").click();
    });
    await screen.findByTestId("entry-body");

    const { EntryContent } = await import("./EntryContent");
    state.feedMode = "reader";
    view.rerender(<EntryContent entryId="entry-1" />);
    state.feedMode = "site";
    view.rerender(<EntryContent entryId="entry-1" />);
    await screen.findByTestId("original-site");
  });

  it("articleMode=rss 默认显示正文，不自动加载原文网站", async () => {
    state.feedMode = "rss";
    await renderContent();

    await screen.findByTestId("entry-body");
    expect(screen.queryByTestId("original-site")).toBeNull();
  });
});
