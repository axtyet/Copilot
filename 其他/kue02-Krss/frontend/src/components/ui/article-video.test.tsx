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
import {
  EntryVideoContext,
  type EntryVideoHost,
} from "./entry-video-context";
import { useVideoPlayerStore } from "@/stores/video-player-store";
import type { Entry } from "@/types/api";

// 封面鉴权/并发调度在 use-authed-image 单测里覆盖；组件测试收成 identity，
// 避免 jsdom 里 `new Image()` 不触发 onload 导致 poster 为空。
vi.mock("@/lib/use-authed-image", () => ({
  useAuthedImageUrl: (src?: string) => src,
}));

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
    "同一媒体实例切回详情：startTime 变化不再重新 seek，已在播时 autoPlay 不重启播放",
    async () => {
      const play = vi
        .spyOn(HTMLMediaElement.prototype, "play")
        .mockResolvedValue(undefined);
      vi.spyOn(HTMLMediaElement.prototype, "pause").mockImplementation(() => {});

      const { container, rerender } = render(
        <ArticleVideo src="https://example.com/v.mp4" startTime={12} />,
      );
      const video = await waitForVideo(container);
      Object.defineProperty(video, "duration", { configurable: true, get: () => 120 });
      act(() => {
        video.dispatchEvent(new Event("loadedmetadata"));
      });
      expect(video.currentTime).toBeCloseTo(12, 1);

      // 模拟无缝小窗切回：同一个 <video>（实例 / 媒体身份没变）正在 42s 处播放，
      // 详情恢复挂载时传回新的 startTime 且要求 autoPlay。
      Object.defineProperty(video, "readyState", { configurable: true, get: () => 4 });
      Object.defineProperty(video, "paused", { configurable: true, get: () => false });
      video.currentTime = 42;
      const playCallsBefore = play.mock.calls.length;

      rerender(
        <ArticleVideo src="https://example.com/v.mp4" startTime={70} autoPlay />,
      );
      await act(async () => {
        await new Promise((resolve) => setTimeout(resolve, 50));
      });

      // 不跳回旧续播点、也不改道去新 startTime：从 42s 原样继续
      expect(video.currentTime).toBeCloseTo(42, 1);
      // 已在播，不再重新调用 play()
      expect(play.mock.calls.length).toBe(playCallsBefore);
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
    "Provider 宿主下：挂载登记会话，播放 / 进度 / 音量 / 手动点播 / 地址回填写入全局 store",
    async () => {
      useVideoPlayerStore.getState().close();
      const entry: Entry = {
        id: "av-1",
        feedId: "f1",
        title: "正文视频",
        url: "https://example.com/v.mp4",
        read: false,
        starred: false,
        muted: false,
        createdAt: "2026-01-01T00:00:00Z",
        updatedAt: "2026-01-01T00:00:00Z",
      };
      const host: EntryVideoHost = { entry, feed: null, view: "article" };

      const { container } = render(
        <EntryVideoContext.Provider value={host}>
          <ArticleVideo src="https://example.com/v.mp4" />
        </EntryVideoContext.Provider>,
      );
      const video = await waitForVideo(container);

      // attachEmbed 已登记本条会话
      expect(useVideoPlayerStore.getState().session?.entryId).toBe("av-1");

      // play → reportPlay
      act(() => video.dispatchEvent(new Event("play")));
      expect(useVideoPlayerStore.getState().playing).toBe(true);

      // timeupdate → reportTimeUpdate
      Object.defineProperty(video, "currentTime", {
        configurable: true,
        get: () => 7.2,
      });
      Object.defineProperty(video, "duration", {
        configurable: true,
        get: () => 120,
      });
      act(() => video.dispatchEvent(new Event("timeupdate")));
      expect(useVideoPlayerStore.getState().currentTime).toBeCloseTo(7.2);

      // volumechange → reportVolume
      Object.defineProperty(video, "volume", {
        configurable: true,
        get: () => 0.6,
      });
      Object.defineProperty(video, "muted", {
        configurable: true,
        get: () => true,
      });
      act(() => video.dispatchEvent(new Event("volumechange")));
      expect(useVideoPlayerStore.getState().muted).toBe(true);
      expect(useVideoPlayerStore.getState().volume).toBeCloseTo(0.6);

      // 手动点播 → markManual
      const playBtn = container.querySelector(".media-play-button");
      expect(playBtn).not.toBeNull();
      fireEvent.pointerDown(playBtn as Element, { pointerType: "mouse" });
      expect(useVideoPlayerStore.getState().manual).toBe(true);

      // currentSrc 解析出来 → setSource 回填会话地址
      Object.defineProperty(video, "currentSrc", {
        configurable: true,
        get: () => "http://localhost/api/proxy/image/abc",
      });
      act(() => video.dispatchEvent(new Event("loadedmetadata")));
      expect(useVideoPlayerStore.getState().session?.src).toBe(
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

  it(
    "详情宿主点回：续播位置 >0 时自动续播到小窗进度（小窗交回详情）",
    async () => {
      const play = vi
        .spyOn(HTMLMediaElement.prototype, "play")
        .mockResolvedValue(undefined);
      vi.spyOn(HTMLMediaElement.prototype, "pause").mockImplementation(() => {});

      // 先让该条目处于小窗接管态（floating），续播位置 15s。
      useVideoPlayerStore.getState().close();
      useVideoPlayerStore.getState().attachEmbed(
        {
          entryId: "av-detail",
          feedId: "f1",
          title: "正文视频",
          feedTitle: "",
          kind: "direct",
          resumeAt: 0,
        },
        "article",
      );
      useVideoPlayerStore.getState().markManual("av-detail");
      useVideoPlayerStore.getState().reportPlay("av-detail");
      useVideoPlayerStore.getState().reportTimeUpdate(15, 120, "av-detail");
      useVideoPlayerStore.getState().detachEmbed("av-detail");

      const entry: Entry = {
        id: "av-detail",
        feedId: "f1",
        title: "正文视频",
        url: "https://example.com/v.mp4",
        read: false,
        starred: false,
        muted: false,
        createdAt: "2026-01-01T00:00:00Z",
        updatedAt: "2026-01-01T00:00:00Z",
      };
      const host: EntryVideoHost = { entry, feed: null, view: "article", detail: true };

      const { container } = render(
        <EntryVideoContext.Provider value={host}>
          <ArticleVideo src="https://example.com/v.mp4" />
        </EntryVideoContext.Provider>,
      );
      const video = await waitForVideo(container);

      // 详情宿主：有续播位置即自动起播
      await waitFor(() => expect(play).toHaveBeenCalled());
      Object.defineProperty(video, "duration", {
        configurable: true,
        get: () => 120,
      });
      act(() => {
        video.dispatchEvent(new Event("loadedmetadata"));
      });
      expect(video.currentTime).toBeCloseTo(15, 1);
    },
    VIDEO_TEST_TIMEOUT,
  );

  it(
    "两个内嵌播放器：点 A 的播放键只触发 A 的 takeover，不误标另一个 paused 实例",
    async () => {
      useVideoPlayerStore.getState().close();
      const onTakeoverA = vi.fn();
      const onTakeoverB = vi.fn();
      const entryA: Entry = {
        id: "av-isolate-a",
        feedId: "f1",
        title: "视频 A",
        url: "https://example.com/a.mp4",
        read: false,
        starred: false,
        muted: false,
        createdAt: "2026-01-01T00:00:00Z",
        updatedAt: "2026-01-01T00:00:00Z",
      };
      const entryB: Entry = {
        id: "av-isolate-b",
        feedId: "f1",
        title: "视频 B",
        url: "https://example.com/b.mp4",
        read: false,
        starred: false,
        muted: false,
        createdAt: "2026-01-01T00:00:00Z",
        updatedAt: "2026-01-01T00:00:00Z",
      };
      const hostA: EntryVideoHost = { entry: entryA, feed: null, view: "article" };
      const hostB: EntryVideoHost = { entry: entryB, feed: null, view: "article" };

      const { container } = render(
        <>
          <EntryVideoContext.Provider value={hostA}>
            <ArticleVideo src="https://example.com/a.mp4" onUserTakeover={onTakeoverA} />
          </EntryVideoContext.Provider>
          <EntryVideoContext.Provider value={hostB}>
            <ArticleVideo src="https://example.com/b.mp4" onUserTakeover={onTakeoverB} />
          </EntryVideoContext.Provider>
        </>,
      );
      await waitFor(() => {
        expect(container.querySelectorAll("video")).toHaveLength(2);
      });
      const surfaces = container.querySelectorAll(
        '[data-slot="article-video-player"]',
      );
      expect(surfaces).toHaveLength(2);
      const surfaceA = surfaces[0] as Element;
      const surfaceB = surfaces[1] as Element;
      const btnA = surfaceA.querySelector(".media-play-button");
      const btnB = surfaceB.querySelector(".media-play-button");
      expect(btnA).not.toBeNull();
      expect(btnB).not.toBeNull();

      // jsdom 里 video.paused 恒为 true：点 A 的播放键只能触发 A 的 takeover，
      // 不得经由 document 级监听误触发 B。
      fireEvent.pointerDown(btnA as Element, { pointerType: "mouse" });
      expect(onTakeoverA).toHaveBeenCalledTimes(1);
      expect(onTakeoverB).not.toHaveBeenCalled();
    },
    VIDEO_TEST_TIMEOUT,
  );

  it(
    "被活跃会话挡住的条目：本地点播 / 起播后随会话释放补登记并补报 manual/playing",
    async () => {
      useVideoPlayerStore.getState().close();
      // A 活跃占用全局会话
      useVideoPlayerStore.getState().attachEmbed(
        {
          entryId: "av-block-a",
          feedId: "f1",
          title: "视频 A",
          feedTitle: "",
          kind: "direct",
          resumeAt: 0,
        },
        "article",
      );
      act(() => {
        useVideoPlayerStore.getState().markManual("av-block-a");
        useVideoPlayerStore.getState().reportPlay("av-block-a");
      });

      const entryB: Entry = {
        id: "av-block-b",
        feedId: "f1",
        title: "视频 B",
        url: "https://example.com/b.mp4",
        read: false,
        starred: false,
        muted: false,
        createdAt: "2026-01-01T00:00:00Z",
        updatedAt: "2026-01-01T00:00:00Z",
      };
      const hostB: EntryVideoHost = { entry: entryB, feed: null, view: "article" };

      const { container } = render(
        <EntryVideoContext.Provider value={hostB}>
          <ArticleVideo src="https://example.com/b.mp4" />
        </EntryVideoContext.Provider>,
      );
      const video = await waitForVideo(container);

      // B 挂载被活跃 A 挡住：会话仍归属 A
      expect(useVideoPlayerStore.getState().session?.entryId).toBe("av-block-a");

      // B 在登记前本地起播 / 点播：归属为 false，事件不写入 store（只记本地标记）
      act(() => video.dispatchEvent(new Event("play")));
      const btnB = container.querySelector(".media-play-button");
      expect(btnB).not.toBeNull();
      fireEvent.pointerDown(btnB as Element, { pointerType: "mouse" });

      // A 会话释放：B 经重试 / 微任务兜底补登记
      act(() => useVideoPlayerStore.getState().close());
      await waitFor(() => {
        expect(useVideoPlayerStore.getState().session?.entryId).toBe(
          "av-block-b",
        );
      });

      // 懒登记后立即补报 manual / playing，滚出视口可正常浮起
      const state = useVideoPlayerStore.getState();
      expect(state.manual).toBe(true);
      expect(state.playing).toBe(true);
    },
    VIDEO_TEST_TIMEOUT,
  );

  it(
    "浮起小窗时显式点播另一条：接管旧会话，仅新条目登记在播（无双声）",
    async () => {
      useVideoPlayerStore.getState().close();
      // A 手动点播在播并浮起小窗
      useVideoPlayerStore.getState().attachEmbed(
        {
          entryId: "av-takeover-a",
          feedId: "f1",
          title: "视频 A",
          feedTitle: "",
          kind: "direct",
          resumeAt: 0,
        },
        "article",
      );
      act(() => {
        useVideoPlayerStore.getState().markManual("av-takeover-a");
        useVideoPlayerStore.getState().reportPlay("av-takeover-a");
        useVideoPlayerStore
          .getState()
          .reportTimeUpdate(12, 120, "av-takeover-a");
      });
      useVideoPlayerStore.getState().detachEmbed("av-takeover-a");
      expect(useVideoPlayerStore.getState().floating).toBe(true);

      const entryB: Entry = {
        id: "av-takeover-b",
        feedId: "f1",
        title: "视频 B",
        url: "https://example.com/b.mp4",
        read: false,
        starred: false,
        muted: false,
        createdAt: "2026-01-01T00:00:00Z",
        updatedAt: "2026-01-01T00:00:00Z",
      };
      const hostB: EntryVideoHost = {
        entry: entryB,
        feed: null,
        view: "article",
      };

      const { container } = render(
        <EntryVideoContext.Provider value={hostB}>
          <ArticleVideo src="https://example.com/b.mp4" />
        </EntryVideoContext.Provider>,
      );
      const videoB = await waitForVideo(container);
      const btnB = container.querySelector(".media-play-button");
      expect(btnB).not.toBeNull();

      // 显式点播 B：接管旧的 A 小窗会话
      fireEvent.pointerDown(btnB as Element, { pointerType: "mouse" });

      const state = useVideoPlayerStore.getState();
      expect(state.session?.entryId).toBe("av-takeover-b");
      expect(state.manual).toBe(true);
      expect(state.floating).toBe(false);

      // B 真实起播后上报在播
      act(() => videoB.dispatchEvent(new Event("play")));
      expect(useVideoPlayerStore.getState().playing).toBe(true);
    },
    VIDEO_TEST_TIMEOUT,
  );

  it(
    "同条目小窗浮起时点回内嵌：小窗让位交回内嵌，仅一个在播（无双实例双播）",
    async () => {
      useVideoPlayerStore.getState().close();
      const entryA: Entry = {
        id: "av-resume-a",
        feedId: "f1",
        title: "视频 A",
        url: "https://example.com/a.mp4",
        read: false,
        starred: false,
        muted: false,
        createdAt: "2026-01-01T00:00:00Z",
        updatedAt: "2026-01-01T00:00:00Z",
      };
      const hostA: EntryVideoHost = {
        entry: entryA,
        feed: null,
        view: "article",
      };

      // 先 render（停播）：挂载 effect 会先 attachEmbed 合并；随后直接经 store 造出
      // floating=true 的小窗态（不依赖 render 挂载链路），避免挂载合并把 floating 清掉。
      const { container } = render(
        <EntryVideoContext.Provider value={hostA}>
          <ArticleVideo src="https://example.com/a.mp4" />
        </EntryVideoContext.Provider>,
      );
      const videoA = await waitForVideo(container);

      act(() => {
        useVideoPlayerStore.getState().markManual("av-resume-a");
        useVideoPlayerStore.getState().reportPlay("av-resume-a");
        useVideoPlayerStore
          .getState()
          .reportTimeUpdate(12, 120, "av-resume-a");
      });
      useVideoPlayerStore.getState().detachEmbed("av-resume-a");
      // 前置：小窗确实处于浮起接管态
      expect(useVideoPlayerStore.getState().floating).toBe(true);

      const btnA = container.querySelector(".media-play-button");
      expect(btnA).not.toBeNull();

      // 真实点同条目可见卡片的播放钮：必须让位（mini 关闭、交回内嵌），不能双实例双播。
      fireEvent.pointerDown(btnA as Element, { pointerType: "mouse" });

      const state = useVideoPlayerStore.getState();
      expect(state.session?.entryId).toBe("av-resume-a");
      expect(state.floating).toBe(false);
      expect(state.manual).toBe(true);

      // 内嵌唯一实例：DOM 里只有一个 `<video>`，小窗未另起实例
      expect(container.querySelectorAll("video")).toHaveLength(1);

      // 内嵌真实起播后上报在播，playing 仍只有一份
      act(() => videoA.dispatchEvent(new Event("play")));
      expect(useVideoPlayerStore.getState().playing).toBe(true);
      expect(container.querySelectorAll("video")).toHaveLength(1);
    },
    VIDEO_TEST_TIMEOUT,
  );

  it(
    "同条目小窗浮起时点视频画面（<video> 路径，非播放钮）：让位交回内嵌，仅一个在播",
    async () => {
      useVideoPlayerStore.getState().close();
      const entryA: Entry = {
        id: "av-surface-a",
        feedId: "f1",
        title: "视频 A",
        url: "https://example.com/a.mp4",
        read: false,
        starred: false,
        muted: false,
        createdAt: "2026-01-01T00:00:00Z",
        updatedAt: "2026-01-01T00:00:00Z",
      };
      const hostA: EntryVideoHost = {
        entry: entryA,
        feed: null,
        view: "article",
      };

      const { container } = render(
        <EntryVideoContext.Provider value={hostA}>
          <ArticleVideo src="https://example.com/a.mp4" />
        </EntryVideoContext.Provider>,
      );
      const videoA = await waitForVideo(container);

      act(() => {
        useVideoPlayerStore.getState().markManual("av-surface-a");
        useVideoPlayerStore.getState().reportPlay("av-surface-a");
        useVideoPlayerStore
          .getState()
          .reportTimeUpdate(12, 120, "av-surface-a");
      });
      useVideoPlayerStore.getState().detachEmbed("av-surface-a");
      // 前置：小窗确实处于浮起接管态
      expect(useVideoPlayerStore.getState().floating).toBe(true);

      // 直接点 <video> 画面：composedPath 不含 .media-play-button（已开始卡片中心大钮被
      // 皮肤隐藏 / 禁用指针，真实点击命中的就是 <video>），仍必须走让位接管。
      fireEvent.pointerDown(videoA, { pointerType: "mouse" });
      fireEvent.click(videoA);

      const state = useVideoPlayerStore.getState();
      expect(state.session?.entryId).toBe("av-surface-a");
      expect(state.floating).toBe(false);
      expect(state.manual).toBe(true);

      // 内嵌真实起播后上报在播；DOM 只有一份 `<video>`，小窗未另起实例（无双播）
      act(() => videoA.dispatchEvent(new Event("play")));
      expect(useVideoPlayerStore.getState().playing).toBe(true);
      expect(container.querySelectorAll("video")).toHaveLength(1);
    },
    VIDEO_TEST_TIMEOUT,
  );

  it(
    "跨条目：浮起小窗在播时点另一条视频画面（<video> 路径）：顶替旧会话，无双声",
    async () => {
      useVideoPlayerStore.getState().close();
      // A 手动点播在播并浮起小窗
      useVideoPlayerStore.getState().attachEmbed(
        {
          entryId: "av-surface-a",
          feedId: "f1",
          title: "视频 A",
          feedTitle: "",
          kind: "direct",
          resumeAt: 0,
        },
        "article",
      );
      act(() => {
        useVideoPlayerStore.getState().markManual("av-surface-a");
        useVideoPlayerStore.getState().reportPlay("av-surface-a");
        useVideoPlayerStore
          .getState()
          .reportTimeUpdate(10, 120, "av-surface-a");
      });
      useVideoPlayerStore.getState().detachEmbed("av-surface-a");
      expect(useVideoPlayerStore.getState().floating).toBe(true);

      const entryB: Entry = {
        id: "av-surface-b",
        feedId: "f1",
        title: "视频 B",
        url: "https://example.com/b.mp4",
        read: false,
        starred: false,
        muted: false,
        createdAt: "2026-01-01T00:00:00Z",
        updatedAt: "2026-01-01T00:00:00Z",
      };
      const hostB: EntryVideoHost = {
        entry: entryB,
        feed: null,
        view: "article",
      };

      const { container } = render(
        <EntryVideoContext.Provider value={hostB}>
          <ArticleVideo src="https://example.com/b.mp4" />
        </EntryVideoContext.Provider>,
      );
      const videoB = await waitForVideo(container);

      // 点 B 画面（不走 .media-play-button）：接管旧的 A 小窗会话
      fireEvent.pointerDown(videoB, { pointerType: "mouse" });
      fireEvent.click(videoB);

      const state = useVideoPlayerStore.getState();
      expect(state.session?.entryId).toBe("av-surface-b");
      expect(state.manual).toBe(true);
      expect(state.floating).toBe(false);

      // B 真实起播后上报在播；只有一份实例，旧 A 小窗已关闭（不同视频无双声）
      act(() => videoB.dispatchEvent(new Event("play")));
      expect(useVideoPlayerStore.getState().playing).toBe(true);
      expect(container.querySelectorAll("video")).toHaveLength(1);
    },
    VIDEO_TEST_TIMEOUT,
  );

  it(
    "列表宿主：即使有续播位置也不做无手势自动播放",
    async () => {
      const play = vi
        .spyOn(HTMLMediaElement.prototype, "play")
        .mockResolvedValue(undefined);
      vi.spyOn(HTMLMediaElement.prototype, "pause").mockImplementation(() => {});

      useVideoPlayerStore.getState().close();
      useVideoPlayerStore.getState().attachEmbed(
        {
          entryId: "av-list",
          feedId: "f1",
          title: "正文视频",
          feedTitle: "",
          kind: "direct",
          resumeAt: 0,
        },
        "article",
      );
      useVideoPlayerStore.getState().markManual("av-list");
      useVideoPlayerStore.getState().reportPlay("av-list");
      useVideoPlayerStore.getState().reportTimeUpdate(15, 120, "av-list");
      useVideoPlayerStore.getState().detachEmbed("av-list");

      const entry: Entry = {
        id: "av-list",
        feedId: "f1",
        title: "正文视频",
        url: "https://example.com/v.mp4",
        read: false,
        starred: false,
        muted: false,
        createdAt: "2026-01-01T00:00:00Z",
        updatedAt: "2026-01-01T00:00:00Z",
      };
      // 列表宿主：不显式传 detail（缺省 false），即使有续播位置也不自动起播。
      const host: EntryVideoHost = { entry, feed: null, view: "article" };

      const { container } = render(
        <EntryVideoContext.Provider value={host}>
          <ArticleVideo src="https://example.com/v.mp4" />
        </EntryVideoContext.Provider>,
      );
      await waitForVideo(container);

      await act(async () => {
        await new Promise((resolve) => setTimeout(resolve, 300));
      });
      expect(play).not.toHaveBeenCalled();
    },
    VIDEO_TEST_TIMEOUT,
  );
});
