import { act, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";

const requestMock = vi.fn();

vi.mock("@/api", () => ({
  request: (...args: unknown[]) => requestMock(...args),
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
    try {
      window.sessionStorage.clear();
    } catch {
      /* ignore */
    }
  });

  afterEach(() => {
    vi.useRealTimers();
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

    render(
      <BiliNativePlayer
        entryUrl="https://www.bilibili.com/video/BVDASH/"
        feedId="2"
        onDashResolved={onDashResolved}
      />,
    );

    await waitFor(() => expect(requestMock).toHaveBeenCalledTimes(2));
    expect(requestMock.mock.calls[1]![0]).toBe("/api/video/bilibili/dash");
    expect(onDashResolved).toHaveBeenCalledWith(
      "<MPD><BaseURL>https://cdn.example.com/</BaseURL></MPD>",
    );
    expect(articleVideoProps.dash).toBe(true);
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
