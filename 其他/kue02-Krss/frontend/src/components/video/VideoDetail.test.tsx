import { act, fireEvent, render, screen } from "@testing-library/react";
import { beforeEach, describe, expect, it, vi } from "vitest";
import type { Entry, Feed } from "@/types/api";
import { useVideoPlayerStore } from "@/stores/video-player-store";

/**
 * #8 回归：视频详情页的「自动翻译 / 自动摘要」必须跟正文页同一口径
 * （条目级 > 订阅级 > 全局），之前这里硬写 `false`，订阅里开了自动翻译也永远只显示原文。
 *
 * 只测接线：把 `useAITranslation` / `useAISummary` 换成探针，抓它们收到的入参；
 * 播放器、插件面板等重组件一律打桩，避免把 video.js / 沙箱整套拖进单测。
 */

const translateCalls = vi.hoisted(
  () => [] as Array<{ autoTranslate: boolean; targetLanguage: string }>,
);
const summaryCalls = vi.hoisted(
  () => [] as Array<{ autoSummary: boolean; targetLanguage: string }>,
);

/** 接住被打桩的 ArticleVideo 透传上来的播放器回调，供接线断言。 */
const articleVideoCalls = vi.hoisted(() => ({
  onPlay: undefined as undefined | (() => void),
  onPause: undefined as undefined | (() => void),
  onTimeUpdate: undefined as
    | ((event: { currentTarget: HTMLVideoElement }) => void)
    | undefined,
  onEnded: undefined as undefined | (() => void),
  onVolumeChange: undefined as
    | ((event: { currentTarget: HTMLVideoElement }) => void)
    | undefined,
  autoPlay: undefined as boolean | undefined,
}));

const markReadMock = vi.hoisted(() => ({
  mutate: vi.fn(),
  markReadOnFinish: true as boolean,
  readDecisionByView: undefined as
    | Partial<Record<"video", "manual" | "clickOnly" | "scrollPast" | "onVisible" | "onFinish">>
    | undefined,
}));

const state = vi.hoisted(() => ({
  entry: null as Entry | null,
  feeds: [] as Feed[],
  aiSettings: {
    summaryLanguage: "zh-CN",
    autoTranslate: false,
    autoSummary: false,
  } as Record<string, unknown>,
}));

const matchState = vi.hoisted(() => ({
  match: undefined as { matched: boolean } | undefined,
  pending: false,
}));

const originalSiteProps = vi.hoisted(
  () => [] as Array<{ url?: string | null; frameSrc?: string | null; pending?: boolean }>,
);

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key, i18n: { language: "zh" } }),
}));

vi.mock("@/hooks/useEntries", () => ({
    useSetNotInterested: () => ({ mutate: vi.fn() }),
    useSetInterested: () => ({ mutate: vi.fn() }),
    useRecommendedCount: () => ({ data: { count: 0 } }),
  useEntry: () => ({ data: state.entry, isLoading: false }),
  useMarkAsRead: () => ({ mutate: markReadMock.mutate }),
  useMarkAsStarred: () => ({ mutate: vi.fn() }),
  patchEntriesReadStatus: vi.fn(),
}));

vi.mock("@/components/entry-list/deferred-removal", () => ({
  deferUnreadRemovals: vi.fn(),
  patchDeferredEntry: vi.fn(),
}));

vi.mock("@/hooks/useEntryFeedback", () => ({
  markReadCompleteOnce: vi.fn(),
}));

vi.mock("@/hooks/useFeeds", () => ({
  useFeeds: () => ({ data: state.feeds }),
}));

vi.mock("@/hooks/useAISettings", () => ({
  useAISettings: () => ({ data: state.aiSettings }),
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
  useAISummary: (options: { autoSummary: boolean; targetLanguage: string }) => {
    summaryCalls.push({
      autoSummary: options.autoSummary,
      targetLanguage: options.targetLanguage,
    });
    return {
      aiSummary: null,
      isLoadingSummary: false,
      summaryError: null,
      handleToggleSummary: vi.fn(),
    };
  },
}));

vi.mock("@/hooks/useAITranslation", () => ({
  useAITranslation: (options: {
    autoTranslate: boolean;
    targetLanguage: string;
  }) => {
    translateCalls.push({
      autoTranslate: options.autoTranslate,
      targetLanguage: options.targetLanguage,
    });
    return {
      isTranslating: false,
      translationSettled: true,
      hasTranslation: false,
      translationDisabled: false,
      displayTitle: null,
      combinedTranslatedContent: null,
      translationError: null,
      handleToggleTranslation: vi.fn(),
    };
  },
}));

vi.mock("@/api", () => ({
  updateEntryReadStatus: vi.fn().mockResolvedValue(undefined),
}));

vi.mock("@/hooks/useUISettings", () => ({
  useUISettingKey: (key: string) => {
    if (key === "videoMarkReadOnFinish") return markReadMock.markReadOnFinish;
    if (key === "readDecisionByView") return markReadMock.readDecisionByView;
    if (key === "iframeVideoHosts") return [];
    return undefined;
  },
  getUISettings: () => ({
    videoMarkReadOnFinish: markReadMock.markReadOnFinish,
    readDecisionByView: markReadMock.readDecisionByView,
  }),
}));

vi.mock("@/lib/use-authed-image", () => ({
  useAuthedImageUrl: (src?: string) => src,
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

vi.mock("@/components/ui/article-iframe", () => ({
  ArticleIframe: () => null,
  resolveIframeSrc: () => null,
}));

vi.mock("@/components/ui/article-video", () => ({
  ArticleVideo: (props: Record<string, unknown>) => {
    articleVideoCalls.onPlay = props.onPlay as (() => void) | undefined;
    articleVideoCalls.onPause = props.onPause as (() => void) | undefined;
    articleVideoCalls.onTimeUpdate = props.onTimeUpdate as
      | ((event: { currentTarget: HTMLVideoElement }) => void)
      | undefined;
    articleVideoCalls.onEnded = props.onEnded as (() => void) | undefined;
    articleVideoCalls.onVolumeChange = props.onVolumeChange as
      | ((event: { currentTarget: HTMLVideoElement }) => void)
      | undefined;
    articleVideoCalls.autoPlay = props.autoPlay as boolean | undefined;
    return (
      <button
        data-testid="article-video-ended"
        onClick={() => articleVideoCalls.onEnded?.()}
      />
    );
  },
}));

vi.mock("@/components/video/BiliNativePlayer", () => ({
  BiliNativePlayer: () => null,
}));

vi.mock("@/plugins/PluginPanel", () => ({
  PluginPanel: () => null,
}));

vi.mock("@/components/comments/EntryComments", () => ({
  EntryCommentSlot: () => null,
}));

vi.mock("@/plugins/PluginSidebar", () => ({
  PluginSidebar: () => null,
}));

import { VideoDetail } from "./VideoDetail";

const feed = {
  id: "10",
  title: "频道名",
  type: "video",
  autoTranslate: false,
  autoSummary: false,
} as unknown as Feed;

function makeEntry(overrides: Partial<Entry> = {}): Entry {
  return {
    id: "1",
    feedId: "10",
    title: "一个视频标题",
    url: "https://example.com/watch",
    content: "",
    read: true,
    starred: false,
    muted: false,
    createdAt: "2026-01-01T00:00:00Z",
    updatedAt: "2026-01-01T00:00:00Z",
    ...overrides,
  } as Entry;
}

function lastTranslateCall() {
  const call = translateCalls[translateCalls.length - 1];
  if (!call) throw new Error("useAITranslation 没有被调用");
  return call;
}

function lastSummaryCall() {
  const call = summaryCalls[summaryCalls.length - 1];
  if (!call) throw new Error("useAISummary 没有被调用");
  return call;
}

describe("VideoDetail 自动翻译 / 自动摘要接线", () => {
  beforeEach(() => {
    translateCalls.length = 0;
    summaryCalls.length = 0;
    markReadMock.mutate.mockClear();
    markReadMock.markReadOnFinish = true;
    markReadMock.readDecisionByView = undefined;
    articleVideoCalls.onPlay = undefined;
    articleVideoCalls.onPause = undefined;
    articleVideoCalls.onTimeUpdate = undefined;
    articleVideoCalls.onEnded = undefined;
    articleVideoCalls.onVolumeChange = undefined;
    articleVideoCalls.autoPlay = undefined;
    useVideoPlayerStore.getState().close();
    state.entry = makeEntry();
    state.feeds = [feed];
    state.aiSettings = {
      summaryLanguage: "zh-CN",
      autoTranslate: false,
      autoSummary: false,
    };
    matchState.match = undefined;
    matchState.pending = false;
    originalSiteProps.length = 0;
  });

  it("订阅级 autoTranslate 为真时把 autoTranslate: true 传给 useAITranslation", () => {
    state.feeds = [{ ...feed, autoTranslate: true } as Feed];
    render(<VideoDetail entryId="1" onBack={() => undefined} />);
    expect(lastTranslateCall().autoTranslate).toBe(true);
    // 语言仍取自 AI 设置
    expect(lastTranslateCall().targetLanguage).toBe("zh-CN");
  });

  it("全局 autoTranslate 为真（订阅未设）时同样自动翻译", () => {
    // 订阅级 autoTranslate 为 null（没设过）才会落到全局，这是 resolveEntryAutoTranslate 的口径
    state.feeds = [{ ...feed, autoTranslate: null } as Feed];
    state.aiSettings = {
      summaryLanguage: "en",
      autoTranslate: true,
      autoSummary: false,
    };
    render(<VideoDetail entryId="1" onBack={() => undefined} />);
    expect(lastTranslateCall().autoTranslate).toBe(true);
    expect(lastTranslateCall().targetLanguage).toBe("en");
  });

  it("条目级 autoTranslate 标记为真时优先于订阅/全局的 false", () => {
    state.entry = makeEntry({ autoTranslate: true });
    render(<VideoDetail entryId="1" onBack={() => undefined} />);
    expect(lastTranslateCall().autoTranslate).toBe(true);
  });

  it("三级都为假时不自动翻译（与正文页一致，不误翻）", () => {
    render(<VideoDetail entryId="1" onBack={() => undefined} />);
    expect(lastTranslateCall().autoTranslate).toBe(false);
  });

  it("订阅级 autoSummary 为真时把 autoSummary: true 传给 useAISummary", () => {
    state.feeds = [{ ...feed, autoSummary: true } as Feed];
    render(<VideoDetail entryId="1" onBack={() => undefined} />);
    expect(lastSummaryCall().autoSummary).toBe(true);
  });

  it("条目级 autoSummary 标记为真时优先于订阅/全局", () => {
    state.entry = makeEntry({ autoSummary: true });
    render(<VideoDetail entryId="1" onBack={() => undefined} />);
    expect(lastSummaryCall().autoSummary).toBe(true);
  });

  it("订阅级 autoTranslate 为 false 但全局为真时，以订阅级为准（订阅可单独关掉）", () => {
    state.feeds = [{ ...feed, autoTranslate: false } as Feed];
    state.aiSettings = {
      summaryLanguage: "zh-CN",
      autoTranslate: true,
      autoSummary: false,
    };
    render(<VideoDetail entryId="1" onBack={() => undefined} />);
    expect(lastTranslateCall().autoTranslate).toBe(false);
  });

  it("邻页 pageActive=false 不触发 AI 自动翻译 / 摘要，也不注册视频会话或自动起播", () => {
    state.entry = makeEntry({ url: "https://example.com/a.mp4" });
    state.feeds = [
      { ...feed, autoTranslate: true, autoSummary: true } as Feed,
    ];
    // 模拟当前页已经在播：邻页挂载不得顶替 session，也不得因为本条目有续播进度而起播。
    useVideoPlayerStore.setState({
      session: {
        entryId: "active-entry",
        feedId: "10",
        title: "在播视频",
        feedTitle: "频道名",
        kind: "direct",
        src: "https://example.com/active.mp4",
        resumeAt: 12,
      },
      detailOpen: true,
      currentTime: 12,
    });
    render(
      <VideoDetail
        entryId="1"
        pageActive={false}
        onBack={() => undefined}
      />,
    );
    expect(lastTranslateCall().autoTranslate).toBe(false);
    expect(lastSummaryCall().autoSummary).toBe(false);
    expect(articleVideoCalls.autoPlay).toBe(false);
    expect(useVideoPlayerStore.getState().session?.entryId).toBe("active-entry");
  });

  it("邻页有本条目续播进度时只在成为当前页后才 autoPlay", () => {
    state.entry = makeEntry({ url: "https://example.com/a.mp4" });
    useVideoPlayerStore.setState({
      session: {
        entryId: "1",
        feedId: "10",
        title: "一个视频标题",
        feedTitle: "频道名",
        kind: "direct",
        src: "https://example.com/a.mp4",
        resumeAt: 42,
      },
      currentTime: 42,
      detailOpen: false,
      floating: true,
    });
    const { rerender } = render(
      <VideoDetail
        entryId="1"
        pageActive={false}
        onBack={() => undefined}
      />,
    );
    expect(articleVideoCalls.autoPlay).toBe(false);

    rerender(
      <VideoDetail entryId="1" pageActive onBack={() => undefined} />,
    );
    expect(articleVideoCalls.autoPlay).toBe(true);
    expect(useVideoPlayerStore.getState().session?.entryId).toBe("1");
  });

  it("没有条目时不崩、按全局设置传参", () => {
    state.entry = null;
    state.aiSettings = {
      summaryLanguage: "zh-CN",
      autoTranslate: true,
      autoSummary: true,
    };
    render(<VideoDetail entryId="1" onBack={() => undefined} />);
    expect(screen.getByText("video.select_video")).toBeTruthy();
    expect(lastTranslateCall().autoTranslate).toBe(true);
  });

  it("默认「播完再标已读」：打开未读视频详情不标已读，播放结束才标", () => {
    markReadMock.markReadOnFinish = true;
    state.entry = makeEntry({ read: false, url: "https://example.com/a.mp4" });
    render(<VideoDetail entryId="1" onBack={() => undefined} />);
    expect(markReadMock.mutate).not.toHaveBeenCalled();
    fireEvent.click(screen.getByTestId("article-video-ended"));
    expect(markReadMock.mutate).toHaveBeenCalledWith({
      id: "1",
      read: true,
      skipInvalidate: true,
    });
  });

  it("关闭「播完再标已读」：恢复打开详情即标已读", () => {
    markReadMock.markReadOnFinish = false;
    state.entry = makeEntry({ read: false, url: "https://example.com/a.mp4" });
    render(<VideoDetail entryId="1" onBack={() => undefined} />);
    expect(markReadMock.mutate).toHaveBeenCalledWith({
      id: "1",
      read: true,
      skipInvalidate: true,
    });
  });

  it("已读判定为滚出顶部 / 看到即已读：打开详情也标已读", () => {
    markReadMock.readDecisionByView = { video: "scrollPast" };
    state.entry = makeEntry({ read: false, url: "https://example.com/a.mp4" });
    const { unmount } = render(
      <VideoDetail entryId="1" onBack={() => undefined} />,
    );
    expect(markReadMock.mutate).toHaveBeenCalledWith({
      id: "1",
      read: true,
      skipInvalidate: true,
    });
    unmount();

    markReadMock.mutate.mockClear();
    markReadMock.readDecisionByView = { video: "onVisible" };
    render(<VideoDetail entryId="1" onBack={() => undefined} />);
    expect(markReadMock.mutate).toHaveBeenCalledWith({
      id: "1",
      read: true,
      skipInvalidate: true,
    });
  });
});

describe("VideoDetail · 播放器 store 接线（小窗跟随）", () => {
  it("挂载时 attachDetail 注册同条目会话，卸载时 detachDetail 清空", async () => {
    state.entry = makeEntry({ url: "https://example.com/a.mp4" });
    const { unmount } = render(
      <VideoDetail entryId="1" onBack={() => undefined} />,
    );

    let storeState = useVideoPlayerStore.getState();
    expect(storeState.session?.entryId).toBe("1");
    expect(storeState.detailOpen).toBe(true);

    unmount();
    // 非浮起回收走 0ms 定时器，flush 后再断言清空
    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 0));
    });
    storeState = useVideoPlayerStore.getState();
    expect(storeState.session).toBeNull();
    expect(storeState.detailOpen).toBe(false);
  });

  it("播放器 onPlay / onPause / onTimeUpdate 上报到 store", () => {
    state.entry = makeEntry({ url: "https://example.com/a.mp4" });
    render(<VideoDetail entryId="1" onBack={() => undefined} />);

    expect(typeof articleVideoCalls.onPlay).toBe("function");
    expect(typeof articleVideoCalls.onPause).toBe("function");
    expect(typeof articleVideoCalls.onTimeUpdate).toBe("function");

    articleVideoCalls.onPlay?.();
    expect(useVideoPlayerStore.getState().playing).toBe(true);

    articleVideoCalls.onPause?.();
    expect(useVideoPlayerStore.getState().playing).toBe(false);

    articleVideoCalls.onTimeUpdate?.({
      currentTarget: { currentTime: 37, duration: 120 } as HTMLVideoElement,
    });
    const storeState = useVideoPlayerStore.getState();
    expect(storeState.currentTime).toBeCloseTo(37);
    expect(storeState.duration).toBeCloseTo(120);
  });

  it("onVolumeChange 把静音态 / 音量上报到 store", () => {
    state.entry = makeEntry({ url: "https://example.com/a.mp4" });
    render(<VideoDetail entryId="1" onBack={() => undefined} />);

    articleVideoCalls.onVolumeChange?.({
      currentTarget: { muted: true, volume: 0.3 } as HTMLVideoElement,
    });
    const storeState = useVideoPlayerStore.getState();
    expect(storeState.muted).toBe(true);
    expect(storeState.volume).toBeCloseTo(0.3);
  });

  it("详情内 ended 后重播并播放中，切走照常升起小窗（续播位置为重播位置）", () => {
    state.entry = makeEntry({ url: "https://example.com/a.mp4" });
    render(<VideoDetail entryId="1" onBack={() => undefined} />);

    // 播完：详情内 ended 保留会话，仅标记不在播
    articleVideoCalls.onEnded?.();
    let storeState = useVideoPlayerStore.getState();
    expect(storeState.session?.entryId).toBe("1");
    expect(storeState.playing).toBe(false);

    // 重播：接管手势 + 起播，进度回到接近 0
    useVideoPlayerStore.getState().markManual();
    articleVideoCalls.onPlay?.();
    articleVideoCalls.onTimeUpdate?.({
      currentTarget: { currentTime: 0.9, duration: 120 } as HTMLVideoElement,
    });

    // 切到别的视图
    useVideoPlayerStore.getState().detachDetail();
    storeState = useVideoPlayerStore.getState();
    expect(storeState.floating).toBe(true);
    expect(storeState.session?.resumeAt).toBeCloseTo(0.9, 1);
  });
});

describe("VideoDetail 查看原文入口同源匹配", () => {
  beforeEach(() => {
    state.entry = makeEntry();
    matchState.match = undefined;
    matchState.pending = false;
    originalSiteProps.length = 0;
  });

  it("命中 → 传同源 frameSrc，不挂 pending", async () => {
    matchState.match = { matched: true };
    render(<VideoDetail entryId="1" onBack={() => undefined} />);
    fireEvent.click(screen.getByLabelText("toggle-original-site"));
    await screen.findByTestId("original-site");

    const last = originalSiteProps[originalSiteProps.length - 1];
    expect(last?.url).toBe("https://example.com/watch");
    expect(last?.frameSrc).toBe("/api/entries/1/original-site");
    expect(last?.pending).toBe(false);
  });

  it("pending → 传 pending 占位，不传 frameSrc", async () => {
    matchState.pending = true;
    render(<VideoDetail entryId="1" onBack={() => undefined} />);
    fireEvent.click(screen.getByLabelText("toggle-original-site"));
    await screen.findByTestId("original-site");

    const last = originalSiteProps[originalSiteProps.length - 1];
    expect(last?.pending).toBe(true);
    expect(last?.frameSrc).toBeUndefined();
  });

  it("未命中 → 回退原 URL，不传 frameSrc", async () => {
    matchState.match = { matched: false };
    render(<VideoDetail entryId="1" onBack={() => undefined} />);
    fireEvent.click(screen.getByLabelText("toggle-original-site"));
    await screen.findByTestId("original-site");

    const last = originalSiteProps[originalSiteProps.length - 1];
    expect(last?.url).toBe("https://example.com/watch");
    expect(last?.frameSrc).toBeUndefined();
    expect(last?.pending).toBe(false);
  });
});

describe("P2-3 详情回调按 entry.id 门控 + 冷启 feeds 晚到补写", () => {
  beforeEach(() => {
    useVideoPlayerStore.getState().close();
    articleVideoCalls.onPlay = undefined;
    articleVideoCalls.onPause = undefined;
    articleVideoCalls.onTimeUpdate = undefined;
    articleVideoCalls.onEnded = undefined;
    articleVideoCalls.onVolumeChange = undefined;
    markReadMock.mutate.mockClear();
  });

  it("异条目会话接管后，旧详情播放器的迟到事件不再污染当前会话", () => {
    state.entry = makeEntry({ id: "1", url: "https://example.com/a.mp4" });
    render(<VideoDetail entryId="1" onBack={() => undefined} />);

    // 模拟全局会话已切到另一条视频（浮起态）
    useVideoPlayerStore.setState({
      session: {
        entryId: "2",
        feedId: "f2",
        title: "另一条",
        feedTitle: "另一个频道",
        kind: "direct",
        src: "/api/video/2",
        resumeAt: 12,
      },
      floating: true,
      detailOpen: false,
      playing: true,
      currentTime: 12,
      duration: 100,
      muted: false,
      volume: 1,
    });

    articleVideoCalls.onTimeUpdate?.({
      currentTarget: { currentTime: 99, duration: 200 } as HTMLVideoElement,
    });
    articleVideoCalls.onPause?.();
    articleVideoCalls.onVolumeChange?.({
      currentTarget: { muted: true, volume: 0.2 } as HTMLVideoElement,
    });
    articleVideoCalls.onEnded?.();

    const storeState = useVideoPlayerStore.getState();
    expect(storeState.session?.entryId).toBe("2");
    expect(storeState.floating).toBe(true);
    expect(storeState.playing).toBe(true);
    expect(storeState.currentTime).toBe(12);
    expect(storeState.muted).toBe(false);
    expect(storeState.volume).toBe(1);
    expect(markReadMock.mutate).not.toHaveBeenCalled();

    // 旧播放器的迟到 onPlay 同样被条目门控挡住（当前会话仍未在播）
    useVideoPlayerStore.setState({ playing: false });
    articleVideoCalls.onPlay?.();
    expect(useVideoPlayerStore.getState().playing).toBe(false);
  });

  it("feeds 晚到后把订阅标题 / 图标补写进当前会话（小窗来源行可显示）", () => {
    state.entry = makeEntry({ id: "1", url: "https://example.com/a.mp4" });
    state.feeds = [];
    const { rerender } = render(
      <VideoDetail entryId="1" onBack={() => undefined} />,
    );
    expect(useVideoPlayerStore.getState().session?.feedTitle).toBe("");

    state.feeds = [
      { ...feed, id: "10", title: "晚到频道", iconPath: "late.png" } as Feed,
    ];
    rerender(<VideoDetail entryId="1" onBack={() => undefined} />);
    expect(useVideoPlayerStore.getState().session?.feedTitle).toBe("晚到频道");
    expect(useVideoPlayerStore.getState().session?.feedIconPath).toBe("late.png");
  });
});
