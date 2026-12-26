import { fireEvent, render, screen } from "@testing-library/react";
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
  EntryContentHeader: () => <div data-testid="entry-content-header" />,
}));

vi.mock("@/components/entry-content/OriginalSiteView", () => ({
  OriginalSiteView: () => null,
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
    useVideoPlayerStore.getState().close();
    state.entry = makeEntry();
    state.feeds = [feed];
    state.aiSettings = {
      summaryLanguage: "zh-CN",
      autoTranslate: false,
      autoSummary: false,
    };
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
  it("挂载时 attachDetail 注册同条目会话，卸载时 detachDetail 清空", () => {
    state.entry = makeEntry({ url: "https://example.com/a.mp4" });
    const { unmount } = render(
      <VideoDetail entryId="1" onBack={() => undefined} />,
    );

    let storeState = useVideoPlayerStore.getState();
    expect(storeState.session?.entryId).toBe("1");
    expect(storeState.detailOpen).toBe(true);

    unmount();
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
