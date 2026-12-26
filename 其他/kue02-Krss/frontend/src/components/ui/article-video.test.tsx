import { afterEach, describe, expect, it, vi } from "vitest";
import {
  act,
  cleanup,
  fireEvent,
  render,
  screen,
  waitFor,
} from "@testing-library/react";
import { ArticleVideo } from "./article-video";

// 真实 @videojs/react 在 jsdom 里首次 import + 挂载约 2~8s（冷启动 / 整包并发时更慢），
// 这里给足超时；跑的是真的 Video.js 皮肤，不是桩。
const VIDEO_TEST_TIMEOUT = 30000;

afterEach(() => {
  cleanup();
  vi.restoreAllMocks();
  vi.unstubAllGlobals();
});

/**
 * 假 IntersectionObserver：jsdom 没有实现，预载测试需要一个能手动触发「进入视口」的替身。
 * 返回的 trigger() 把所有已观察元素当作 isIntersecting 回调一次。
 */
function stubIntersectionObserver() {
  const callbacks: IntersectionObserverCallback[] = [];
  const observed: Element[] = [];

  class FakeIntersectionObserver {
    constructor(callback: IntersectionObserverCallback) {
      callbacks.push(callback);
    }
    observe(target: Element) {
      observed.push(target);
    }
    unobserve() {}
    disconnect() {}
  }

  vi.stubGlobal("IntersectionObserver", FakeIntersectionObserver);

  return {
    trigger() {
      const entries = observed.map(
        (target) =>
          ({ target, isIntersecting: true }) as unknown as IntersectionObserverEntry,
      );
      for (const callback of callbacks) {
        callback(entries, {} as IntersectionObserver);
      }
    },
  };
}

/** 播放器外层容器（`article-video-player.tsx` 的根 div）。 */
function getSurface(container: HTMLElement): Element {
  const surface = container.querySelector('[data-slot="article-video-player"]');
  expect(surface).not.toBeNull();
  return surface as Element;
}

/** 等过旧的悬停延迟窗口（120ms），确认没有任何「悬停后自动起播」的残留行为。 */
const HOVER_OBSERVE_WAIT = 220;
async function waitOverHoverWindow() {
  await act(async () => {
    await new Promise((resolve) => setTimeout(resolve, HOVER_OBSERVE_WAIT));
  });
}

/** Video.js 播放器是懒加载的（React.lazy）：等真正的 `<video>` 挂上来再断言。 */
async function waitForVideo(container: HTMLElement): Promise<HTMLVideoElement> {
  await waitFor(
    () => {
      expect(container.querySelector("video")).not.toBeNull();
    },
    { timeout: 20000 },
  );
  return container.querySelector("video") as HTMLVideoElement;
}

function decodeProxyTarget(url: string): string {
  // /api/proxy/image/<base64url>?ref=... —— 取最后一段（去掉查询串）解回原地址
  const [path = ""] = url.split("?");
  const b64 = path.split("/").pop() ?? "";
  const normalized = b64.replace(/-/g, "+").replace(/_/g, "/");
  return Buffer.from(normalized, "base64").toString();
}

describe("ArticleVideo · Video.js 播放器（NextFlux 同款）", () => {
  it(
    "src 走代理，渲染出 Video.js 皮肤与控制条",
    async () => {
      const { container } = render(
        <ArticleVideo src="https://example.com/v.mp4" />,
      );
      const video = await waitForVideo(container);

      const src = video.getAttribute("src") ?? "";
      expect(src).toContain("/api/proxy/image/");
      expect(decodeProxyTarget(src)).toBe("https://example.com/v.mp4");

      // Video.js 皮肤容器（media-container / data-preset=video）
      const skin = container.querySelector(".media-container");
      expect(skin).not.toBeNull();
      expect(skin?.getAttribute("data-preset")).toBe("video");
      // 播放器自带控制条（播放按钮）
      expect(container.querySelector(".media-play-button")).not.toBeNull();
    },
    VIDEO_TEST_TIMEOUT,
  );

  it(
    "fresh mount：startTime>0 + autoPlay 时挂载后自动起播并续播到指定位置",
    async () => {
      const play = vi
        .spyOn(HTMLMediaElement.prototype, "play")
        .mockResolvedValue(undefined);
      vi.spyOn(HTMLMediaElement.prototype, "pause").mockImplementation(() => {});

      const { container } = render(
        <ArticleVideo src="https://example.com/v.mp4" startTime={12} autoPlay />,
      );
      const video = await waitForVideo(container);

      // 挂载后自动起播（fresh mount 下 ref 挂上后 effect 必须重跑一次）
      await waitFor(() => expect(play).toHaveBeenCalled());

      // 元数据到达后续播到 startTime
      Object.defineProperty(video, "duration", { configurable: true, get: () => 120 });
      act(() => {
        video.dispatchEvent(new Event("loadedmetadata"));
      });
      expect(video.currentTime).toBeCloseTo(12, 1);
    },
    VIDEO_TEST_TIMEOUT,
  );

  it(
    "fresh mount：无续播位置（startTime=0）且未要求自动起播时，挂载不自动播放",
    async () => {
      const play = vi
        .spyOn(HTMLMediaElement.prototype, "play")
        .mockResolvedValue(undefined);
      vi.spyOn(HTMLMediaElement.prototype, "pause").mockImplementation(() => {});

      const { container } = render(
        <ArticleVideo src="https://example.com/v.mp4" />,
      );
      await waitForVideo(container);

      await act(async () => {
        await new Promise((resolve) => setTimeout(resolve, 300));
      });
      expect(play).not.toHaveBeenCalled();
    },
    VIDEO_TEST_TIMEOUT,
  );

  it(
    "有 poster 时 poster 也走代理并交给 video",
    async () => {
      const { container } = render(
        <ArticleVideo
          src="https://example.com/v.mp4"
          poster="https://example.com/p.jpg"
        />,
      );
      const video = await waitForVideo(container);
      const posterAttr = video.getAttribute("poster") ?? "";
      expect(posterAttr).toContain("/api/proxy/image/");
      expect(decodeProxyTarget(posterAttr)).toBe("https://example.com/p.jpg");
    },
    VIDEO_TEST_TIMEOUT,
  );

  it(
    "无 poster 时 preload 分级：离屏 none → 进视口 metadata；悬停不再升 auto、不自动播放",
    async () => {
      // jsdom 没有 IntersectionObserver 时 useInViewNow 首帧就是 true（降级语义），
      // 所以这里装一个假的 IO，才能断言「离屏 none / 进视口 metadata」。
      const io = stubIntersectionObserver();
      const play = vi
        .spyOn(HTMLMediaElement.prototype, "play")
        .mockResolvedValue(undefined);
      vi.spyOn(HTMLMediaElement.prototype, "pause").mockImplementation(() => {});

      const { container } = render(
        <ArticleVideo src="https://example.com/v.mp4" />,
      );
      const video = await waitForVideo(container);
      // 还没进视口：完全不在 auto，也不该占用带宽
      expect(video.getAttribute("preload")).toBe("none");
      expect(video.hasAttribute("poster")).toBe(false);
      expect(video.hasAttribute("playsinline")).toBe(true);

      // 进视口：只升到 metadata（拉几 KB 头，不整包下载）
      await act(async () => {
        io.trigger();
      });
      await waitFor(() => {
        expect(video.getAttribute("preload")).toBe("metadata");
      });

      // 鼠标悬停 + 移开：不升级 auto、不起播、不改静音
      fireEvent.pointerEnter(getSurface(container), { pointerType: "mouse" });
      await waitOverHoverWindow();
      fireEvent.pointerLeave(getSurface(container), { pointerType: "mouse" });
      await waitOverHoverWindow();
      expect(play).not.toHaveBeenCalled();
      expect(video.muted).toBe(false);
      await waitFor(() => {
        expect(video.getAttribute("preload")).toBe("metadata");
      });
    },
    VIDEO_TEST_TIMEOUT,
  );

  it(
    "没有 IntersectionObserver 的环境按 metadata 预载（可见即预载、但不自动整包下载）",
    async () => {
      // jsdom 默认没有 IO：useInViewNow 首帧 inView=true，但预载上限仍是 metadata，
      // 不会因为观察不到视口就一点不拉，也不会退化成滚过就 auto。
      const { container } = render(
        <ArticleVideo src="https://example.com/v.mp4" />,
      );
      const video = await waitForVideo(container);
      expect(video.getAttribute("preload")).toBe("metadata");
    },
    VIDEO_TEST_TIMEOUT,
  );

  it(
    "播放器下方挂来源药丸：hostname + 外链原视频",
    async () => {
      const { container } = render(
        <ArticleVideo src="https://example.com/v.mp4" />,
      );
      await waitForVideo(container);

      const link = screen.getByRole("link", { name: /example\.com/ });
      expect(link.getAttribute("href")).toBe("https://example.com/v.mp4");
      expect(link.getAttribute("target")).toBe("_blank");
      expect(link.getAttribute("rel")).toContain("noopener");
    },
    VIDEO_TEST_TIMEOUT,
  );

  it(
    "source-only（地址写在 <source src>）：首个 source 变主地址并走代理",
    async () => {
      const { container } = render(
        <ArticleVideo>
          <source src="https://example.com/s.mp4" type="video/mp4" />
        </ArticleVideo>,
      );
      const video = await waitForVideo(container);
      const src = video.getAttribute("src") ?? "";
      expect(src).toContain("/api/proxy/image/");
      expect(decodeProxyTarget(src)).toBe("https://example.com/s.mp4");
      // 主 video 已用 src，不再重复渲染 <source> 子节点
      expect(video.querySelector("source")).toBeNull();
    },
    VIDEO_TEST_TIMEOUT,
  );

  it(
    "非 http 地址（如 blob:）不给来源药丸",
    async () => {
      const { container } = render(<ArticleVideo src="blob:whatever" />);
      await waitForVideo(container);
      expect(screen.queryByRole("link", { name: /example\.com/ })).toBeNull();
    },
    VIDEO_TEST_TIMEOUT,
  );

  it(
    "鼠标悬停 / 移开 / 再移入：不自动起播、不静音、不改进度、不标记手动点播",
    async () => {
      const onUserTakeover = vi.fn();
      const play = vi
        .spyOn(HTMLMediaElement.prototype, "play")
        .mockResolvedValue(undefined);
      const pause = vi
        .spyOn(HTMLMediaElement.prototype, "pause")
        .mockImplementation(() => {});

      const { container } = render(
        <ArticleVideo
          src="https://example.com/v.mp4"
          poster="https://example.com/p.jpg"
          onUserTakeover={onUserTakeover}
        />,
      );
      const video = await waitForVideo(container);

      // 悬停：不静音预览、不起播
      fireEvent.pointerEnter(getSurface(container), { pointerType: "mouse" });
      await waitOverHoverWindow();
      expect(play).not.toHaveBeenCalled();
      expect(pause).not.toHaveBeenCalled();
      expect(video.muted).toBe(false);
      expect(video.currentTime).toBe(0);
      expect(onUserTakeover).not.toHaveBeenCalled();

      // 移开：不 pause、不还原进度
      video.currentTime = 5;
      fireEvent.pointerLeave(getSurface(container), { pointerType: "mouse" });
      await waitOverHoverWindow();
      expect(pause).not.toHaveBeenCalled();
      expect(video.currentTime).toBe(5);

      // 再移入：仍然不自动起播，用户保留的暂停态不被覆盖
      fireEvent.pointerEnter(getSurface(container), { pointerType: "mouse" });
      await waitOverHoverWindow();
      expect(play).not.toHaveBeenCalled();
      expect(video.muted).toBe(false);
      expect(video.currentTime).toBe(5);
      expect(onUserTakeover).not.toHaveBeenCalled();
    },
    VIDEO_TEST_TIMEOUT,
  );

  it(
    "暂停态点播放键（pointerdown）触发 onUserTakeover；在播态点播放键（暂停）不重复触发",
    async () => {
      const onUserTakeover = vi.fn();
      vi.spyOn(HTMLMediaElement.prototype, "play").mockResolvedValue(undefined);
      vi.spyOn(HTMLMediaElement.prototype, "pause").mockImplementation(() => {});

      const { container } = render(
        <ArticleVideo
          src="https://example.com/v.mp4"
          onUserTakeover={onUserTakeover}
        />,
      );
      const video = await waitForVideo(container);
      const playBtn = container.querySelector(".media-play-button");
      expect(playBtn).not.toBeNull();

      // jsdom 里 video.paused 恒为 true，正是「暂停态点播放」的场景
      fireEvent.pointerDown(playBtn as Element, { pointerType: "mouse" });
      expect(onUserTakeover).toHaveBeenCalledTimes(1);

      // 在播时按播放键是暂停，不算新的手动点播
      Object.defineProperty(video, "paused", {
        configurable: true,
        get: () => false,
      });
      fireEvent.pointerDown(playBtn as Element, { pointerType: "mouse" });
      expect(onUserTakeover).toHaveBeenCalledTimes(1);

      // 手动暂停后回到暂停态，再次点播放键才算手动点播
      Object.defineProperty(video, "paused", {
        configurable: true,
        get: () => true,
      });
      fireEvent.pointerDown(playBtn as Element, { pointerType: "touch" });
      expect(onUserTakeover).toHaveBeenCalledTimes(2);
    },
    VIDEO_TEST_TIMEOUT,
  );

  it(
    "键盘激活：Enter 在 keydown、Space 在 keyup 命中播放键时标记手动；其它键 / 在播时不触发",
    async () => {
      const onUserTakeover = vi.fn();
      vi.spyOn(HTMLMediaElement.prototype, "play").mockResolvedValue(undefined);
      vi.spyOn(HTMLMediaElement.prototype, "pause").mockImplementation(() => {});

      const { container } = render(
        <ArticleVideo
          src="https://example.com/v.mp4"
          onUserTakeover={onUserTakeover}
        />,
      );
      const video = await waitForVideo(container);
      const playBtn = container.querySelector(".media-play-button");
      expect(playBtn).not.toBeNull();

      // 先按一个无关方向键：不算点播
      fireEvent.keyDown(playBtn as Element, { key: "ArrowRight" });
      expect(onUserTakeover).not.toHaveBeenCalled();

      // Enter：keydown 激活
      fireEvent.keyDown(playBtn as Element, { key: "Enter" });
      expect(onUserTakeover).toHaveBeenCalledTimes(1);

      // Space：keyup 激活（keydown 不触发）
      fireEvent.keyUp(playBtn as Element, { key: " " });
      expect(onUserTakeover).toHaveBeenCalledTimes(2);

      // 在播时按播放键是暂停，不记手动
      Object.defineProperty(video, "paused", {
        configurable: true,
        get: () => false,
      });
      fireEvent.keyDown(playBtn as Element, { key: "Enter" });
      fireEvent.keyUp(playBtn as Element, { key: " " });
      expect(onUserTakeover).toHaveBeenCalledTimes(2);
    },
    VIDEO_TEST_TIMEOUT,
  );

  it(
    "loadedmetadata / play 后把 currentSrc 回填给 onSourceResolved",
    async () => {
      const onSourceResolved = vi.fn();
      vi.spyOn(HTMLMediaElement.prototype, "play").mockResolvedValue(undefined);
      vi.spyOn(HTMLMediaElement.prototype, "pause").mockImplementation(() => {});

      const { container } = render(
        <ArticleVideo
          src="https://example.com/v.mp4"
          onSourceResolved={onSourceResolved}
        />,
      );
      const video = await waitForVideo(container);

      Object.defineProperty(video, "currentSrc", {
        configurable: true,
        get: () => "http://localhost/api/proxy/image/abc",
      });
      act(() => {
        video.dispatchEvent(new Event("loadedmetadata"));
      });

      expect(onSourceResolved).toHaveBeenCalledWith(
        "http://localhost/api/proxy/image/abc",
      );
    },
    VIDEO_TEST_TIMEOUT,
  );

  it(
    "volumechange 把当前静音态 / 音量透传给 onVolumeChange",
    async () => {
      const captured = { muted: false, volume: 1 };
      const onVolumeChange = vi.fn(
        (event: { currentTarget: HTMLVideoElement }) => {
          // 必须在派发期内同步读取：派发结束后 React 会把 synthetic event 的
          // currentTarget 置空，事后再读会是 null。
          captured.muted = event.currentTarget.muted;
          captured.volume = event.currentTarget.volume;
        },
      );
      vi.spyOn(HTMLMediaElement.prototype, "play").mockResolvedValue(undefined);
      vi.spyOn(HTMLMediaElement.prototype, "pause").mockImplementation(() => {});

      const { container } = render(
        <ArticleVideo
          src="https://example.com/v.mp4"
          onVolumeChange={onVolumeChange}
        />,
      );
      const video = await waitForVideo(container);

      Object.defineProperty(video, "volume", { configurable: true, get: () => 0.6 });
      Object.defineProperty(video, "muted", { configurable: true, get: () => true });
      act(() => {
        video.dispatchEvent(new Event("volumechange"));
      });

      expect(onVolumeChange).toHaveBeenCalledTimes(1);
      expect(captured.muted).toBe(true);
      expect(captured.volume).toBeCloseTo(0.6);
    },
    VIDEO_TEST_TIMEOUT,
  );
});