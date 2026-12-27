import { useEffect, useState } from "react";
import { afterEach, describe, expect, it, vi } from "vitest";
import { cleanup, fireEvent, render, waitFor } from "@testing-library/react";
import { ArticleVideoPlayer } from "./article-video-player";

// 真实 @videojs/react 在 jsdom 里首次挂载约 2~8s，给足超时；跑的是真 Video.js 皮肤。
const VIDEO_TEST_TIMEOUT = 30000;

afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
});

describe("ArticleVideoPlayer 点播接管监听", () => {
  it(
    "容器节点晚到：回调 ref 同步后仍能识别本实例内点击",
    async () => {
      const onUserTakeover = vi.fn();
      vi.spyOn(HTMLMediaElement.prototype, "play").mockResolvedValue(undefined);
      vi
        .spyOn(HTMLMediaElement.prototype, "pause")
        .mockImplementation(() => {});

      // 先渲染空占位，下一帧再挂载播放器，模拟容器节点晚到（异步 / 条件挂载）：
      // 接管监听 effect 必须在节点挂上后重跑并挂到本实例容器上。
      const Harness = () => {
        const [show, setShow] = useState(false);
        useEffect(() => {
          const timer = window.setTimeout(() => setShow(true), 0);
          return () => window.clearTimeout(timer);
        }, []);
        return show ? (
          <ArticleVideoPlayer
            src="https://example.com/late.mp4"
            locale="zh-CN"
            onUserTakeover={onUserTakeover}
          />
        ) : (
          <div data-testid="placeholder" />
        );
      };

      const { container } = render(<Harness />);
      await waitFor(
        () => expect(container.querySelector("video")).not.toBeNull(),
        { timeout: 20000 },
      );
      const btn = container.querySelector(".media-play-button");
      expect(btn).not.toBeNull();

      fireEvent.pointerDown(btn as Element, { pointerType: "mouse" });
      expect(onUserTakeover).toHaveBeenCalledTimes(1);
    },
    VIDEO_TEST_TIMEOUT,
  );
});
