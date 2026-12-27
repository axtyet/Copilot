import { act, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const requestMock = vi.fn();

vi.mock("@/api", () => ({
  request: (...args: unknown[]) => requestMock(...args),
  updateEntryReadStatus: vi.fn().mockResolvedValue(undefined),
}));

vi.mock("@/hooks/useEntries", () => ({
  patchEntriesReadStatus: vi.fn(),
}));
vi.mock("@/components/entry-list/deferred-removal", () => ({
  deferUnreadRemovals: vi.fn(),
  patchDeferredEntry: vi.fn(),
}));
vi.mock("@/hooks/useEntryFeedback", () => ({
  markReadCompleteOnce: vi.fn(),
}));
vi.mock("@/hooks/useUISettings", () => ({
  getUISettings: () => ({}),
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key, i18n: { language: "zh" } }),
}));

let articleVideoProps: Record<string, unknown> = {};
vi.mock("@/components/ui/article-video", () => ({
  ArticleVideo: (props: Record<string, unknown>) => {
    articleVideoProps = props;
    return <div data-testid="article-video" />;
  },
}));

import { BiliNativePlayer } from "@/components/video/BiliNativePlayer";
import { VideoStageProvider } from "@/components/video/video-stage";
import {
  getStageEntry,
  resetVideoStageForTests,
  useVideoStageStore,
} from "@/components/video/video-stage-registry";
import { useVideoPlayerStore } from "@/stores/video-player-store";
import {
  EntryVideoContext,
  type EntryVideoHost,
} from "@/components/ui/entry-video-context";
import type { Entry } from "@/types/api";

function makeEntry(id: string): Entry {
  return {
    id,
    feedId: "f1",
    title: "B 站视频",
    url: "https://www.bilibili.com/video/" + id,
    read: false,
    starred: false,
    muted: false,
    createdAt: "2026-01-01T00:00:00Z",
    updatedAt: "2026-01-01T00:00:00Z",
  };
}

function renderBili(
  props: React.ComponentProps<typeof BiliNativePlayer>,
  host?: EntryVideoHost | null,
) {
  return render(
    <EntryVideoContext.Provider value={host ?? null}>
      <BiliNativePlayer {...props} />
    </EntryVideoContext.Provider>,
  );
}

const baseResponse = {
  url: "https://cdn.example.com/v.mp4",
  quality: 64,
  qualityLabel: "720P",
  options: [
    { qn: 64, label: "720P" },
    { qn: 32, label: "360P" },
  ],
  cid: 123,
  cookieUsed: false,
};

type TimeUpdateHandler = (event: unknown) => void;

describe("BiliNativePlayer", () => {
  beforeEach(() => {
    requestMock.mockReset();
    articleVideoProps = {};
    resetVideoStageForTests();
    useVideoPlayerStore.getState().close();
    try {
      window.sessionStorage.clear();
    } catch {
      /* ignore */
    }
  });

  afterEach(() => {
    resetVideoStageForTests();
    useVideoPlayerStore.getState().close();
    vi.useRealTimers();
  });

  it("无缝舞台：详情槽位卸载再恢复挂载复用同一播放器实例，不重复请求换直链", async () => {
    requestMock.mockResolvedValue({ ...baseResponse });
    const entryUrl = "https://www.bilibili.com/video/BVKEEP/";
    const stageKey = `video:detail:bili-e1:bili:${entryUrl}`;
    const makeBiliSession = () => ({
      entryId: "bili-e1",
      feedId: "f1",
      title: "B 站视频",
      feedTitle: "频道",
      kind: "bili-progressive" as const,
      src: "https://cdn.example.com/v.mp4",
      resumeAt: 0,
    });

    function Harness({ show }: { show: boolean }) {
      return (
        <VideoStageProvider>
          {show ? (
            <BiliNativePlayer
              entryUrl={entryUrl}
              feedId="2"
              entryId="bili-e1"
            />
          ) : null}
        </VideoStageProvider>
      );
    }

    const { rerender } = render(<Harness show />);
    await waitFor(() => expect(requestMock).toHaveBeenCalledTimes(1));
    await waitFor(() => expect(screen.getByTestId("article-video")).toBeTruthy());
    expect(articleVideoProps.persist).toBe(false);
    expect(articleVideoProps.stageSlotKey).toBe(stageKey);
    expect(getStageEntry(stageKey)).toBeTruthy();
    const articleVideoEl = screen.getByTestId("article-video");

    // 手动点播并在播 → 卸载详情槽位（浮起小窗）
    act(() => {
      const store = useVideoPlayerStore.getState();
      store.attachDetail(makeBiliSession(), "video");
      store.markManual();
      store.reportPlay();
    });
    act(() => {
      rerender(<Harness show={false} />);
    });
    // 常驻舞台实例没有卸载：不重新请求 playurl，ArticleVideo 也没重挂
    expect(requestMock).toHaveBeenCalledTimes(1);
    expect(getStageEntry(stageKey)?.homeSlot).toBeNull();
    expect(useVideoStageStore.getState().entries).toHaveLength(1);
    expect(screen.getByTestId("article-video")).toBe(articleVideoEl);

    // 恢复挂载（点回详情）：接回同一实例，仍不重新请求
    act(() => {
      rerender(<Harness show />);
      useVideoPlayerStore.getState().attachDetail(makeBiliSession(), "video");
    });
    await waitFor(() => expect(getStageEntry(stageKey)?.homeSlot).not.toBeNull());
    expect(requestMock).toHaveBeenCalledTimes(1);
    expect(screen.getByTestId("article-video")).toBe(articleVideoEl);
  });

  it("请求后端换直链并显示清晰度选项，切换清晰度保留进度", async () => {
    requestMock.mockResolvedValue({ ...baseResponse });
    render(<BiliNativePlayer entryUrl="https://www.bilibili.com/video/BV1GJ411x7h7/" feedId="2" />);

    await waitFor(() => expect(requestMock).toHaveBeenCalledTimes(1));
    expect(requestMock.mock.calls[0]![0]).toBe("/api/video/bilibili/playurl");
    expect(JSON.parse(requestMock.mock.calls[0]![1].body as string)).toEqual({
      url: "https://www.bilibili.com/video/BV1GJ411x7h7/",
      feedId: 2,
      qn: 112,
    });
    expect(await screen.findByTestId("article-video")).toBeTruthy();
    expect(articleVideoProps.qualityValue).toBe(64);
    expect(articleVideoProps.qualityOptions).toEqual([
      { qn: 64, label: "720P" },
      { qn: 32, label: "360P" },
    ]);

    (articleVideoProps.onSelectQuality as (qn: number) => void)(32);
    await waitFor(() => expect(requestMock).toHaveBeenCalledTimes(2));
    expect(JSON.parse(requestMock.mock.calls[1]![1].body as string).qn).toBe(32);
  });

  it("未配置 Cookie 提示只在首次起播时闪现一次，之后不再出现", async () => {
    requestMock.mockResolvedValue({ ...baseResponse });
    render(<BiliNativePlayer entryUrl="https://www.bilibili.com/video/BVHINT/" feedId="2" />);

    // 直链返回、播放器就绪之前不该有提示
    await waitFor(() => expect(screen.getByTestId("article-video")).toBeTruthy());
    expect(screen.queryByText("video.bili_no_cookie_hint")).toBeNull();

    // 用假计时器精确验证「闪现 3s 后淡出移除」
    vi.useFakeTimers();

    // 首次起播（currentTime 越过 0）→ 提示出现
    act(() => {
      (articleVideoProps.onTimeUpdate as TimeUpdateHandler)({
        currentTarget: { currentTime: 1.2, paused: false },
      });
    });
    expect(screen.getByText("video.bili_no_cookie_hint")).toBeTruthy();

    // 停留 3s → 进入淡出；再 300ms → 移除
    act(() => {
      vi.advanceTimersByTime(3000);
    });
    act(() => {
      vi.advanceTimersByTime(300);
    });
    expect(screen.queryByText("video.bili_no_cookie_hint")).toBeNull();

    // 二次起播（重播 / 拖进度）不再重闪
    act(() => {
      (articleVideoProps.onTimeUpdate as TimeUpdateHandler)({
        currentTarget: { currentTime: 5, paused: false },
      });
    });
    expect(screen.queryByText("video.bili_no_cookie_hint")).toBeNull();
  });

  it("真正用到 Cookie 换到直链时不显示提示", async () => {
    requestMock.mockResolvedValue({ ...baseResponse, cookieUsed: true });
    render(<BiliNativePlayer entryUrl="https://www.bilibili.com/video/BVCOOKIE/" feedId="2" />);

    await waitFor(() => expect(screen.getByTestId("article-video")).toBeTruthy());

    act(() => {
      (articleVideoProps.onTimeUpdate as TimeUpdateHandler)({
        currentTarget: { currentTime: 1.2, paused: false },
      });
    });
    expect(screen.queryByText("video.bili_no_cookie_hint")).toBeNull();
  });

  it("登录态 + 高清晰度档走 DASH：回填 MPD 并上报 bili-dash", async () => {
    const onDashResolved = vi.fn();
    requestMock
      .mockResolvedValueOnce({
        ...baseResponse,
        cookieUsed: true,
        options: [
          { qn: 112, label: "1080P" },
          { qn: 64, label: "720P" },
        ],
      })
      .mockResolvedValueOnce({
        mpd: "<MPD><BaseURL>https://cdn.example.com/</BaseURL></MPD>",
        quality: 112,
        qualityLabel: "1080P",
        options: [
          { qn: 112, label: "1080P" },
          { qn: 64, label: "720P" },
        ],
        cookieUsed: true,
      });

    const host: EntryVideoHost = { entry: makeEntry("bv-dash-1"), feed: null, view: "article" };
    // 预登记本条会话（ArticleVideo 宿主 hook 在本测试里被 mock，由这里模拟归属方）。
    useVideoPlayerStore.getState().attachEmbed(
      {
        entryId: "bv-dash-1",
        feedId: "f1",
        title: "B 站视频",
        feedTitle: "",
        kind: "direct",
        resumeAt: 0,
      },
      "article",
    );

    renderBili(
      {
        entryUrl: "https://www.bilibili.com/video/BVDASH/",
        feedId: 2,
        onDashResolved,
      },
      host,
    );

    await waitFor(() => expect(requestMock).toHaveBeenCalledTimes(2));
    expect(requestMock.mock.calls[1]![0]).toBe("/api/video/bilibili/dash");
    expect(onDashResolved).toHaveBeenCalledWith(
      "<MPD><BaseURL>https://cdn.example.com/</BaseURL></MPD>",
    );
    expect(articleVideoProps.dash).toBe(true);
    // setDash / reportKind 写入本条会话
    const state = useVideoPlayerStore.getState();
    expect(state.session?.entryId).toBe("bv-dash-1");
    expect(state.session?.mpd).toBe(
      "<MPD><BaseURL>https://cdn.example.com/</BaseURL></MPD>",
    );
    expect(state.session?.kind).toBe("bili-dash");
  });

  it("setDash / reportKind 按 entryId 门控：非本条会话的写入被忽略", async () => {
    requestMock
      .mockResolvedValueOnce({
        ...baseResponse,
        cookieUsed: true,
        options: [
          { qn: 112, label: "1080P" },
          { qn: 64, label: "720P" },
        ],
      })
      .mockResolvedValueOnce({
        mpd: "<MPD><BaseURL>https://cdn.example.com/</BaseURL></MPD>",
        quality: 112,
        qualityLabel: "1080P",
        options: [
          { qn: 112, label: "1080P" },
          { qn: 64, label: "720P" },
        ],
        cookieUsed: true,
      });

    // 全局会话归属另一条目 other-1
    useVideoPlayerStore.getState().attachEmbed(
      {
        entryId: "other-1",
        feedId: "f1",
        title: "另一条",
        feedTitle: "",
        kind: "direct",
        resumeAt: 0,
      },
      "article",
    );
    const host: EntryVideoHost = { entry: makeEntry("bv-2"), feed: null, view: "article" };

    renderBili(
      { entryUrl: "https://www.bilibili.com/video/BVGATE/", feedId: 2 },
      host,
    );

    await waitFor(() => expect(requestMock).toHaveBeenCalledTimes(2));
    const state = useVideoPlayerStore.getState();
    expect(state.session?.entryId).toBe("other-1");
    expect(state.session?.mpd).toBeUndefined();
    expect(state.session?.kind).toBe("direct");
  });

  it("渐进式源：reportKind 上报 bili-progressive；onSourceResolved 透传给内层播放器", async () => {
    const onSourceResolved = vi.fn();
    requestMock.mockResolvedValue({ ...baseResponse });
    const host: EntryVideoHost = { entry: makeEntry("bv-prog-1"), feed: null, view: "article" };
    useVideoPlayerStore.getState().attachEmbed(
      {
        entryId: "bv-prog-1",
        feedId: "f1",
        title: "B 站视频",
        feedTitle: "",
        kind: "direct",
        resumeAt: 0,
      },
      "article",
    );

    renderBili(
      {
        entryUrl: "https://www.bilibili.com/video/BVPROG/",
        feedId: 2,
        onSourceResolved,
      },
      host,
    );

    await waitFor(() => expect(screen.getByTestId("article-video")).toBeTruthy());
    expect(useVideoPlayerStore.getState().session?.kind).toBe("bili-progressive");
    expect(articleVideoProps.onSourceResolved).toBe(onSourceResolved);
  });

  it("首次挂载保留传入的续播位置与自动起播（小窗合并回详情交接）", async () => {
    requestMock.mockResolvedValue({ ...baseResponse });
    render(
      <BiliNativePlayer
        entryUrl="https://www.bilibili.com/video/BVRESUME/"
        feedId="2"
        startTime={3.3}
        autoPlay
      />,
    );
    await waitFor(() => expect(screen.findByTestId("article-video")).toBeTruthy());
    expect(articleVideoProps.startTime).toBeCloseTo(3.3);
    expect(articleVideoProps.autoPlay).toBe(true);
  });

  it("onVolumeChange 透传给底层 ArticleVideo（静音态 / 音量上报链路）", async () => {
    const onVolumeChange = vi.fn();
    requestMock.mockResolvedValue({ ...baseResponse });
    render(
      <BiliNativePlayer
        entryUrl="https://www.bilibili.com/video/BVVOL/"
        feedId="2"
        onVolumeChange={onVolumeChange}
      />,
    );
    await waitFor(() => expect(screen.findByTestId("article-video")).toBeTruthy());
    expect(articleVideoProps.onVolumeChange).toBe(onVolumeChange);
  });

  it("同一实例切换到新视频地址后，新视频也能各自闪一次", async () => {
    requestMock.mockResolvedValue({ ...baseResponse });
    const { rerender } = render(
      <BiliNativePlayer entryUrl="https://www.bilibili.com/video/BVAAA/" feedId="2" />,
    );
    await waitFor(() => expect(screen.getByTestId("article-video")).toBeTruthy());

    // 视频 A 首次起播 → 闪一次
    act(() => {
      (articleVideoProps.onTimeUpdate as TimeUpdateHandler)({
        currentTarget: { currentTime: 1.2, paused: false },
      });
    });
    expect(screen.getByText("video.bili_no_cookie_hint")).toBeTruthy();

    // 同一实例仅换 entryUrl 到视频 B → B 起播也应再闪一次
    rerender(<BiliNativePlayer entryUrl="https://www.bilibili.com/video/BVBBB/" feedId="2" />);
    await waitFor(() => expect(requestMock).toHaveBeenCalledTimes(2));
    await act(async () => {
      await Promise.resolve();
    });
    act(() => {
      (articleVideoProps.onTimeUpdate as TimeUpdateHandler)({
        currentTarget: { currentTime: 1.2, paused: false },
      });
    });
    expect(screen.getByText("video.bili_no_cookie_hint")).toBeTruthy();
  });
});


describe("BiliNativePlayer P3-C autoPlay override", () => {
  beforeEach(() => {
    requestMock.mockReset();
    articleVideoProps = {};
    resetVideoStageForTests();
    useVideoPlayerStore.getState().close();
  });

  afterEach(() => {
    resetVideoStageForTests();
    useVideoPlayerStore.getState().close();
    vi.restoreAllMocks();
  });

  it("小窗回详情 prop=true 生效；用户暂停后再切清晰度保持暂停（autoPlay=false）", async () => {
    requestMock.mockResolvedValue({ ...baseResponse });
    const props = {
      entryUrl: "https://www.bilibili.com/video/BVPAUSE/",
      feedId: "2",
    };
    const { rerender } = render(<BiliNativePlayer {...props} autoPlay={false} />);
    await waitFor(() => expect(screen.getByTestId("article-video")).toBeTruthy());
    expect(articleVideoProps.autoPlay).toBe(false);

    // 从小窗合并回详情：resumeAt>0 让外层 autoPlay prop 变 true
    rerender(<BiliNativePlayer {...props} autoPlay startTime={5} />);
    expect(articleVideoProps.autoPlay).toBe(true);

    // 用户在详情里暂停（ArticleVideo onPause 回调 → playingRef=false）
    act(() => {
      (articleVideoProps.onPause as () => void)();
    });
    // 再切清晰度：load(nextQn, keepPosition=true) 写入 override=false，
    // 即使 autoPlay prop 仍为 true 也保持暂停。
    act(() => {
      (articleVideoProps.onSelectQuality as (qn: number) => void)(32);
    });
    await waitFor(() => expect(requestMock).toHaveBeenCalledTimes(2));
    await waitFor(() => expect(articleVideoProps.autoPlay).toBe(false));
  });
});
