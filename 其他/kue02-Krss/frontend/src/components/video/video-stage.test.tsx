/**
 * 无缝小窗舞台（video-stage）行为测试：
 * - 详情 ↔ 小窗复用同一个 `<video>` 节点，不卸载、不重设 src、不重新起播；
 * - 正文内嵌 ArticleVideo 离开后可被小窗认领，宿主恢复挂载后回滑且不重挂；
 * - FLIP 滑动过渡正反向参数正确，尊重 reduceMotion；
 * - 关闭小窗才释放播放器实例；小窗按钮直接控制共享媒体元素。
 */
import { useEffect } from "react";
import { act, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { ArticleVideo } from "@/components/ui/article-video";
import {
  EntryVideoContext,
  type EntryVideoHost,
} from "@/components/ui/entry-video-context";
import { VideoScrollRootContext } from "@/components/ui/video-scroll-root-context";
import { MiniVideoPlayer } from "@/components/video/MiniVideoPlayer";
import {
  VideoStageProvider,
  VideoStageSlot,
} from "@/components/video/video-stage";
import { useVideoStageSlotApi } from "@/components/video/video-stage-hooks";
import { useEntryVideoHost } from "@/components/ui/entry-video-context";
import { useVideoScrollRoot } from "@/components/ui/video-scroll-root-context";
import {
  STAGE_FLIP_DURATION_MS,
  getStageEntry,
  pickMiniStageEntry,
  releaseHostSlot,
  resetVideoStageForTests,
  useVideoStageStore,
} from "@/components/video/video-stage-registry";
import { useVideoPlayerStore, type VideoSession } from "@/stores/video-player-store";
import type { Entry } from "@/types/api";

const VIDEO_TEST_TIMEOUT = 30000;

const mocks = vi.hoisted(() => ({
  navigate: vi.fn(),
}));

vi.mock("wouter", () => ({
  useLocation: () => ["/all", mocks.navigate],
  useSearch: () => "",
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key, i18n: { language: "zh-CN" } }),
}));

function makeSession(overrides: Partial<VideoSession> = {}): VideoSession {
  return {
    entryId: "e1",
    feedId: "f1",
    title: "视频标题",
    feedTitle: "频道名",
    kind: "direct",
    src: "/api/video/e1",
    resumeAt: 0,
    ...overrides,
  };
}

function seedDetailSession(session: VideoSession) {
  const store = useVideoPlayerStore.getState();
  store.attachDetail(session, "video");
  store.markManual();
  store.reportPlay();
}

async function waitForVideo(container: HTMLElement): Promise<HTMLVideoElement> {
  await waitFor(
    () => {
      expect(container.querySelector("video")).not.toBeNull();
    },
    { timeout: 20000 },
  );
  return container.querySelector("video") as HTMLVideoElement;
}

function makeEntry(id: string): Entry {
  return {
    id,
    feedId: "f1",
    title: "视频标题",
    url: "https://example.com/" + id,
    read: false,
    starred: false,
    muted: false,
    createdAt: "2026-01-01T00:00:00Z",
    updatedAt: "2026-01-01T00:00:00Z",
  };
}

beforeEach(() => {
  activeMiniRect = MINI_RECT;
  activeHostRect = HOST_RECT;
  resetVideoStageForTests();
  useVideoPlayerStore.getState().close();
  window.localStorage.clear();
  mocks.navigate.mockClear();
  HTMLMediaElement.prototype.play = vi.fn(() => Promise.resolve());
  HTMLMediaElement.prototype.pause = vi.fn();
});

afterEach(() => {
  resetVideoStageForTests();
  useVideoPlayerStore.getState().close();
  document.documentElement.removeAttribute("data-reduce-motion");
  delete (document.documentElement as { scrollIntoView?: unknown })
    .scrollIntoView;
  if (originalScrollIntoView) {
    HTMLElement.prototype.scrollIntoView = originalScrollIntoView;
    originalScrollIntoView = null;
  } else {
    delete (HTMLElement.prototype as { scrollIntoView?: unknown })
      .scrollIntoView;
  }
  vi.restoreAllMocks();
});

/** 详情播放器（真实 ArticleVideo，显式 entryId 走 detail 角色常驻舞台） */
function DetailPane({ entryId }: { entryId: string }) {
  return (
    <div data-testid="detail-pane">
      <ArticleVideo
        src="https://example.com/v.mp4"
        persist
        entryId={entryId}
      />
    </div>
  );
}

describe("无缝小窗（详情 ↔ 小窗复用同一媒体元素）", () => {
  it(
    "详情 → 小窗 → 详情：同一个 <video> 节点搬家，不重挂、不重设 src、不重新起播；关闭小窗才释放",
    async () => {
      const playSpy = HTMLMediaElement.prototype.play as ReturnType<typeof vi.fn>;
      const pauseSpy = HTMLMediaElement.prototype.pause as ReturnType<typeof vi.fn>;
      seedDetailSession(makeSession({ entryId: "e1", src: "/api/video/e1" }));

      const { container, rerender } = render(
        <VideoStageProvider>
          <DetailPane entryId="e1" />
          <MiniVideoPlayer />
        </VideoStageProvider>,
      );

      const video = await waitForVideo(container);
      const srcAttr = video.getAttribute("src");
      expect(srcAttr).toBeTruthy();
      expect(useVideoStageStore.getState().entries).toHaveLength(1);
      // 等播放器挂载期的自动逻辑跑完再记录基准
      const playCallsBefore = playSpy.mock.calls.length;

      // 离开详情：详情槽位卸载 + detachDetail → 小窗浮起
      act(() => {
        rerender(
          <VideoStageProvider>
            <MiniVideoPlayer />
          </VideoStageProvider>,
        );
        useVideoPlayerStore.getState().detachDetail();
      });

      await waitFor(() => {
        expect(screen.getByTestId("mini-video-player")).toBeTruthy();
      });
      const miniSurface = screen.getByTestId("mini-video-drag-surface");
      await waitFor(() => {
        expect(miniSurface.querySelector("video")).toBe(video);
      });
      // 全程只有这一个媒体元素，仍是同一个节点、同一份 src，没有重新请求 / 起播
      expect(container.querySelectorAll("video")).toHaveLength(1);
      expect(video.isConnected).toBe(true);
      expect(video.getAttribute("src")).toBe(srcAttr);
      expect(playSpy.mock.calls.length).toBe(playCallsBefore);

      // 小窗按钮直接控制共享的媒体元素
      Object.defineProperty(video, "paused", { configurable: true, get: () => false });
      fireEvent.click(screen.getByLabelText("video.mini_pause"));
      expect(pauseSpy.mock.calls.length).toBeGreaterThan(0);

      // 点回详情：新详情槽位挂载（同一 slotKey）→ 交回宿主，仍是同一个 <video>
      act(() => {
        rerender(
          <VideoStageProvider>
            <DetailPane entryId="e1" />
            <MiniVideoPlayer />
          </VideoStageProvider>,
        );
        useVideoPlayerStore.getState().attachDetail(
          makeSession({ entryId: "e1", src: "/api/video/e1" }),
          "video",
        );
      });

      await waitFor(() => {
        expect(
          screen.getByTestId("detail-pane").querySelector("video"),
        ).toBe(video);
      });
      expect(screen.queryByTestId("mini-video-player")).toBeNull();
      expect(container.querySelectorAll("video")).toHaveLength(1);
      expect(video.getAttribute("src")).toBe(srcAttr);
      // 恢复挂载没有重设 src 触发重新加载，也没有重新调用 play
      expect(playSpy.mock.calls.length).toBe(playCallsBefore);

      // 关闭小窗 / 会话：才释放共享实例
      act(() => {
        rerender(
          <VideoStageProvider>
            <MiniVideoPlayer />
          </VideoStageProvider>,
        );
        useVideoPlayerStore.getState().close();
      });
      await waitFor(() => {
        expect(container.querySelector("video")).toBeNull();
      });
      expect(useVideoStageStore.getState().entries).toHaveLength(0);
    },
    VIDEO_TEST_TIMEOUT,
  );

  it(
    "正文内嵌 ArticleVideo：宿主卸载后由小窗接管，宿主恢复后滑回且不重载",
    async () => {
      const playSpy = HTMLMediaElement.prototype.play as ReturnType<typeof vi.fn>;
      const host: EntryVideoHost = {
        entry: makeEntry("e2"),
        view: "article",
        detail: true,
      };

      const { container, rerender } = render(
        <VideoStageProvider>
          <EntryVideoContext.Provider value={host}>
            <ArticleVideo src="https://example.com/embed.mp4" />
          </EntryVideoContext.Provider>
          <MiniVideoPlayer />
        </VideoStageProvider>,
      );

      const video = await waitForVideo(container);
      const srcAttr = video.getAttribute("src");
      await waitFor(() => {
        expect(useVideoPlayerStore.getState().session?.entryId).toBe("e2");
      });
      act(() => {
        useVideoPlayerStore.getState().markManual();
        useVideoPlayerStore.getState().reportPlay();
      });
      const playCallsBefore = playSpy.mock.calls.length;

      // 宿主滚出 / 卸载：内嵌槽位消失 → detachEmbed → 浮起小窗
      act(() => {
        rerender(
          <VideoStageProvider>
            <MiniVideoPlayer />
          </VideoStageProvider>,
        );
      });
      await waitFor(() => {
        expect(useVideoPlayerStore.getState().floating).toBe(true);
      });
      const miniSurface = screen.getByTestId("mini-video-drag-surface");
      await waitFor(() => {
        expect(miniSurface.querySelector("video")).toBe(video);
      });
      expect(container.querySelectorAll("video")).toHaveLength(1);
      expect(playSpy.mock.calls.length).toBe(playCallsBefore);

      // 宿主重新挂载（同一条目、同一地址）：恢复 attachEmbed → 容器滑回宿主槽位
      act(() => {
        rerender(
          <VideoStageProvider>
            <EntryVideoContext.Provider value={host}>
              <ArticleVideo src="https://example.com/embed.mp4" />
            </EntryVideoContext.Provider>
            <MiniVideoPlayer />
          </VideoStageProvider>,
        );
      });
      await waitFor(() => {
        expect(useVideoPlayerStore.getState().floating).toBe(false);
      });
      await waitFor(() => {
        expect(getStageEntry("video:embed-detail:e2:https://example.com/embed.mp4")?.ownerKind).toBe(
          "host",
        );
      });
      expect(screen.queryByTestId("mini-video-player")).toBeNull();
      expect(container.querySelectorAll("video")).toHaveLength(1);
      expect(video.isConnected).toBe(true);
      expect(video.getAttribute("src")).toBe(srcAttr);
      expect(playSpy.mock.calls.length).toBe(playCallsBefore);
    },
    VIDEO_TEST_TIMEOUT,
  );
});

describe("舞台槽位的上下文保留", () => {
  function ContextProbe() {
    const host = useEntryVideoHost();
    const root = useVideoScrollRoot();
    return (
      <div data-testid="context-probe">
        {`${host?.entry.id ?? "none"}:${root ? "root" : "no-root"}`}
      </div>
    );
  }

  it("portal 搬到全局舞台后，条目宿主与列表滚动根 Context 不丢", () => {
    const scrollRoot = { getIntersectionRoot: () => null };
    render(
      <VideoStageProvider>
        <EntryVideoContext.Provider value={{ entry: makeEntry("probe-e1") }}>
          <VideoScrollRootContext.Provider value={scrollRoot}>
            <VideoStageSlot slotKey="probe" entryId="probe-e1">
              <ContextProbe />
            </VideoStageSlot>
          </VideoScrollRootContext.Provider>
        </EntryVideoContext.Provider>
      </VideoStageProvider>,
    );
    expect(screen.getByTestId("context-probe").textContent).toBe(
      "probe-e1:root",
    );
  });
});

/** 轻量播放器桩：用于精确断言 FLIP 参数（不拖入真实 Video.js）。 */
function StubPlayer() {
  const api = useVideoStageSlotApi();
  useEffect(() => {
    api?.setActive(true);
  }, [api]);
  return <video data-testid="stub-video" src="/api/video/stub" />;
}

type Rect = { left: number; top: number; width: number; height: number };
const HOST_RECT: Rect = { left: 100, top: 100, width: 640, height: 360 };
const MINI_RECT: Rect = { left: 700, top: 600, width: 320, height: 180 };
let activeMiniRect: Rect = MINI_RECT;
let activeHostRect: Rect = HOST_RECT;
let originalScrollIntoView: typeof HTMLElement.prototype.scrollIntoView | null = null;

function domRect(r: { left: number; top: number; width: number; height: number }): DOMRect {
  return {
    x: r.left,
    y: r.top,
    left: r.left,
    top: r.top,
    width: r.width,
    height: r.height,
    right: r.left + r.width,
    bottom: r.top + r.height,
    toJSON: () => ({}),
  } as DOMRect;
}

function installStageRects() {
  vi.spyOn(HTMLElement.prototype, "getBoundingClientRect").mockImplementation(
    function mockRect(this: HTMLElement) {
      const testId = this.getAttribute("data-testid");
      if (testId === "host-slot") return domRect(activeHostRect);
      if (this.getAttribute("data-slot") === "article-video") {
        return domRect(activeHostRect);
      }
      if (testId === "mini-video-drag-surface") return domRect(activeMiniRect);
      if (testId === "mini-video-card") {
        return domRect({
          left: activeMiniRect.left,
          top: activeMiniRect.top,
          width: activeMiniRect.width,
          height: activeMiniRect.height + 80,
        });
      }
      if (this.hasAttribute("data-video-stage-container")) {
        const parent = this.parentElement;
        const parentId = parent?.getAttribute("data-testid");
        if (parentId === "host-slot") return domRect(activeHostRect);
        if (parent?.getAttribute("data-slot") === "article-video") {
          return domRect(activeHostRect);
        }
        if (
          parentId === "mini-video-drag-surface" ||
          parent?.hasAttribute("data-video-stage-mini")
        ) {
          return domRect(activeMiniRect);
        }
      }
      return domRect({ left: 0, top: 0, width: 0, height: 0 });
    },
  );
}

function StubStageHarness({ showHost, entryId = "stub-e1" }: { showHost: boolean; entryId?: string }) {
  return (
    <VideoStageProvider>
      {showHost ? (
        <VideoStageSlot slotKey={`stub:${entryId}`} entryId={entryId} testId="host-slot">
          <StubPlayer />
        </VideoStageSlot>
      ) : null}
      <MiniVideoPlayer />
    </VideoStageProvider>
  );
}

describe("滑动过渡（FLIP transform）", () => {
  it("详情 → 小窗从正文位置滑到小窗卡位；小窗 → 详情从自定义小窗位置滑回正文", async () => {
    installStageRects();
    const animateSpy = vi
      .spyOn(Element.prototype, "animate")
      .mockReturnValue({ finished: Promise.resolve() } as unknown as Animation);
    seedDetailSession(makeSession({ entryId: "stub-e1", src: "/api/video/stub" }));

    const { container } = render(<StubStageHarness showHost />);
    const video = screen.getByTestId("stub-video");
    const hostSlot = screen.getByTestId("host-slot");
    expect(hostSlot.contains(video)).toBe(true);

    // 宿主槽位仍在场（正文内嵌滚出 / 详情仍在路由里）→ 浮起小窗，容器从宿主位置滑到小窗
    act(() => {
      useVideoPlayerStore.getState().floatEmbed("stub-e1");
    });

    await waitFor(() => expect(animateSpy).toHaveBeenCalledTimes(1));
    const miniSurface = screen.getByTestId("mini-video-drag-surface");
    const [toMiniFrames, toMiniOpts] = animateSpy.mock.calls[0] as [
      Keyframe[],
      KeyframeAnimationOptions,
    ];
    // 起点 = 正文槽位矩形，终点 = 小窗画面槽位矩形
    expect((toMiniFrames[0] as Keyframe).transform).toBe(
      `translate(${HOST_RECT.left - MINI_RECT.left}px, ${HOST_RECT.top - MINI_RECT.top}px) scale(${HOST_RECT.width / MINI_RECT.width}, ${HOST_RECT.height / MINI_RECT.height})`,
    );
    expect((toMiniFrames[1] as Keyframe).transform).toBe("translate(0px, 0px) scale(1, 1)");
    expect(toMiniOpts.duration).toBe(STAGE_FLIP_DURATION_MS);
    await waitFor(() => {
      expect(miniSurface.contains(video)).toBe(true);
      expect((video.parentElement as HTMLElement).style.position).toBe("");
    });
    // 同一实例
    expect(screen.getAllByTestId("stub-video")).toHaveLength(1);

    // 拖动小窗到自定义位置（不在默认右下角）：回滑起点要跟到拖动后的位置
    const CUSTOM_RECT: Rect = { left: 250, top: 420, width: 320, height: 180 };
    activeMiniRect = CUSTOM_RECT;
    fireEvent.pointerDown(miniSurface, {
      pointerId: 1,
      pointerType: "mouse",
      button: 0,
      clientX: 100,
      clientY: 100,
    });
    fireEvent.pointerMove(window, {
      pointerId: 1,
      pointerType: "mouse",
      button: 0,
      clientX: 40,
      clientY: 60,
    });
    fireEvent.pointerUp(window, {
      pointerId: 1,
      pointerType: "mouse",
      button: 0,
      clientX: 40,
      clientY: 60,
    });

    // 小窗点回详情（宿主槽位仍在场，直接让位交回宿主）
    act(() => {
      useVideoPlayerStore.getState().handBackToHost("stub-e1");
    });
    await waitFor(() => expect(animateSpy).toHaveBeenCalledTimes(2));
    const [backFrames, backOpts] = animateSpy.mock.calls[1] as [
      Keyframe[],
      KeyframeAnimationOptions,
    ];
    expect((backFrames[0] as Keyframe).transform).toBe(
      `translate(${CUSTOM_RECT.left - HOST_RECT.left}px, ${CUSTOM_RECT.top - HOST_RECT.top}px) scale(${CUSTOM_RECT.width / HOST_RECT.width}, ${CUSTOM_RECT.height / HOST_RECT.height})`,
    );
    expect(backOpts.duration).toBe(STAGE_FLIP_DURATION_MS);
    const hostSlotAfter = screen.getByTestId("host-slot");
    await waitFor(() => {
      expect(hostSlotAfter.contains(video)).toBe(true);
    });
    expect(screen.queryByTestId("mini-video-player")).toBeNull();
    expect(container.querySelectorAll("video")).toHaveLength(1);
  });

  it("窗口 resize / 默认停靠时同步小窗最新矩形，回滑 FLIP 起点跟随", async () => {
    installStageRects();
    const animateSpy = vi
      .spyOn(Element.prototype, "animate")
      .mockReturnValue({ finished: Promise.resolve() } as unknown as Animation);
    seedDetailSession(makeSession({ entryId: "stub-e1", src: "/api/video/stub" }));

    render(<StubStageHarness showHost />);
    const video = screen.getByTestId("stub-video");
    act(() => {
      useVideoPlayerStore.getState().floatEmbed("stub-e1");
    });
    const miniSurface = await screen.findByTestId("mini-video-drag-surface");
    await waitFor(() => expect(miniSurface.contains(video)).toBe(true));

    const RESIZED_MINI: Rect = { left: 520, top: 380, width: 300, height: 169 };
    activeMiniRect = RESIZED_MINI;
    act(() => {
      window.dispatchEvent(new Event("resize"));
    });
    await waitFor(() => {
      expect(getStageEntry("stub:stub-e1")?.lastRect?.left).toBe(
        RESIZED_MINI.left,
      );
    });

    act(() => {
      useVideoPlayerStore.getState().handBackToHost("stub-e1");
    });
    await waitFor(() => expect(animateSpy).toHaveBeenCalledTimes(2));
    const [backFrames] = animateSpy.mock.calls[1] as [
      Keyframe[],
      KeyframeAnimationOptions,
    ];
    expect((backFrames[0] as Keyframe).transform).toBe(
      `translate(${RESIZED_MINI.left - HOST_RECT.left}px, ${RESIZED_MINI.top - HOST_RECT.top}px) scale(${RESIZED_MINI.width / HOST_RECT.width}, ${RESIZED_MINI.height / HOST_RECT.height})`,
    );
  });

  it("开启 reduceMotion 时直接落位，不播放滑动动画", async () => {
    installStageRects();
    document.documentElement.setAttribute("data-reduce-motion", "true");
    const animateSpy = vi
      .spyOn(Element.prototype, "animate")
      .mockReturnValue({ finished: Promise.resolve() } as unknown as Animation);
    seedDetailSession(makeSession({ entryId: "stub-e1", src: "/api/video/stub" }));

    const { rerender } = render(<StubStageHarness showHost />);
    const video = screen.getByTestId("stub-video");

    act(() => {
      rerender(<StubStageHarness showHost={false} />);
      useVideoPlayerStore.getState().detachDetail();
    });

    const miniSurface = await screen.findByTestId("mini-video-drag-surface");
    await waitFor(() => {
      expect(miniSurface.contains(video)).toBe(true);
    });
    expect(animateSpy).not.toHaveBeenCalled();
  });
});


describe("P1-1 内嵌 ArticleVideo 飞行期间不误暂停共享 <video>", () => {
  it(
    "宿主卸载 → 小窗 FLIP 飞行中（真实延迟 animate）：pause 不被调用，落位后仍在播",
    async () => {
      installStageRects();
      const host: EntryVideoHost = {
        entry: makeEntry("e2"),
        view: "article",
        detail: true,
      };
      let resolveAnim: (() => void) | null = null;
      const finished = new Promise<void>((resolve) => {
        resolveAnim = resolve;
      });
      const animateSpy = vi
        .spyOn(Element.prototype, "animate")
        .mockReturnValue({ finished } as unknown as Animation);

      const { container, rerender } = render(
        <VideoStageProvider>
          <EntryVideoContext.Provider value={host}>
            <ArticleVideo src="https://example.com/embed.mp4" />
          </EntryVideoContext.Provider>
          <MiniVideoPlayer />
        </VideoStageProvider>,
      );

      const video = await waitForVideo(container);
      await waitFor(() => {
        expect(useVideoPlayerStore.getState().session?.entryId).toBe("e2");
      });
      let paused = false;
      Object.defineProperty(video, "paused", {
        configurable: true,
        get: () => paused,
      });
      const pauseSpy = vi.fn(() => {
        paused = true;
      });
      HTMLMediaElement.prototype.pause = pauseSpy;
      act(() => {
        useVideoPlayerStore.getState().markManual("e2");
        useVideoPlayerStore.getState().reportPlay("e2");
      });
      expect(video.paused).toBe(false);

      // 宿主卸载 → detachEmbed 浮起小窗；MiniVideoPlayer 认领常驻容器并启动 FLIP
      act(() => {
        rerender(
          <VideoStageProvider>
            <MiniVideoPlayer />
          </VideoStageProvider>,
        );
      });
      await waitFor(() => {
        expect(useVideoPlayerStore.getState().floating).toBe(true);
      });
      await waitFor(() => {
        expect(animateSpy).toHaveBeenCalledTimes(1);
      });
      const entry = getStageEntry(
        "video:embed-detail:e2:https://example.com/embed.mp4",
      );
      expect(entry?.ownerKind).toBe("mini");
      const flyingContainer = video.closest(
        "[data-video-stage-container]",
      ) as HTMLElement | null;
      expect(flyingContainer?.getAttribute("data-video-stage-flying")).toBe(
        "true",
      );
      // 飞行容器裁溢出，且飞行层隐藏来源药丸（样式见 index.css）
      expect(flyingContainer?.style.overflow).toBe("hidden");
      expect(
        document.querySelector("[data-video-stage-flight]")?.contains(video),
      ).toBe(true);

      // 飞行尚未结束（真实浏览器里 portal effect 已跑完）：不得暂停共享播放器
      await act(async () => {
        await Promise.resolve();
        await new Promise((resolve) => setTimeout(resolve, 0));
      });
      expect(pauseSpy).not.toHaveBeenCalled();
      expect(video.paused).toBe(false);
      expect(useVideoPlayerStore.getState().playing).toBe(true);

      // 落位小窗后依然不暂停、继续播放
      act(() => resolveAnim?.());
      const miniSurface = screen.getByTestId("mini-video-drag-surface");
      await waitFor(() => {
        expect(miniSurface.contains(video)).toBe(true);
      });
      await act(async () => {
        await Promise.resolve();
      });
      expect(pauseSpy).not.toHaveBeenCalled();
      expect(video.paused).toBe(false);
      expect(useVideoPlayerStore.getState().playing).toBe(true);
      expect(useVideoPlayerStore.getState().floating).toBe(true);
    },
    VIDEO_TEST_TIMEOUT,
  );
});

describe("P2-1 同条目多宿主槽位互不抢占 + GC 后重新认领", () => {
  it(
    "卡片内嵌与详情内嵌同时挂载各占一槽；详情卸载 / GC 后卡片仍保留容器与同一 <video>",
    async () => {
      const cardHost: EntryVideoHost = {
        entry: makeEntry("e2"),
        view: "article",
      };
      const detailHost: EntryVideoHost = {
        entry: makeEntry("e2"),
        view: "article",
        detail: true,
      };
      const renderDual = (showDetail: boolean) => (
        <VideoStageProvider>
          <EntryVideoContext.Provider value={cardHost}>
            <div data-testid="card-host">
              <ArticleVideo src="https://example.com/embed.mp4" />
            </div>
          </EntryVideoContext.Provider>
          {showDetail ? (
            <EntryVideoContext.Provider value={detailHost}>
              <div data-testid="detail-host">
                <ArticleVideo src="https://example.com/embed.mp4" />
              </div>
            </EntryVideoContext.Provider>
          ) : null}
          <MiniVideoPlayer />
        </VideoStageProvider>
      );

      const { container, rerender } = render(renderDual(true));
      const cardKey = "video:embed-card:e2:https://example.com/embed.mp4";
      const detailKey = "video:embed-detail:e2:https://example.com/embed.mp4";
      await waitFor(() => {
        expect(getStageEntry(cardKey)).toBeTruthy();
        expect(getStageEntry(detailKey)).toBeTruthy();
      });
      const cardEntry = getStageEntry(cardKey)!;
      const detailEntry = getStageEntry(detailKey)!;
      const cardSlot = screen.getByTestId("card-host").querySelector(
        '[data-video-stage-slot="host"]',
      ) as HTMLElement;
      const detailSlot = screen.getByTestId("detail-host").querySelector(
        '[data-video-stage-slot="host"]',
      ) as HTMLElement;
      await waitFor(() => {
        expect(cardEntry.container.querySelector("video")).toBeTruthy();
        expect(detailEntry.container.querySelector("video")).toBeTruthy();
      });
      const cardVideo = cardEntry.container.querySelector("video") as HTMLVideoElement;
      const detailVideo = detailEntry.container.querySelector("video") as HTMLVideoElement;
      expect(cardVideo).not.toBe(detailVideo);
      expect(cardSlot.contains(cardEntry.container)).toBe(true);
      expect(detailSlot.contains(detailEntry.container)).toBe(true);
      expect(container.querySelectorAll("video")).toHaveLength(2);

      // 关闭详情（卸载详情内嵌槽位）→ 其舞台条目可被 GC；卡片槽位不受影响
      act(() => {
        rerender(renderDual(false));
      });
      await waitFor(() => {
        expect(getStageEntry(detailKey)).toBeNull();
      });
      await act(async () => {
        await new Promise((resolve) => setTimeout(resolve, 20));
      });
      expect(getStageEntry(cardKey)).toBeTruthy();
      expect(getStageEntry(cardKey)?.ownerKind).toBe("host");
      expect(cardSlot.contains(cardEntry.container)).toBe(true);
      expect(cardEntry.container.querySelector("video")).toBe(cardVideo);
      expect(cardVideo.isConnected).toBe(true);
      expect(container.querySelectorAll("video")).toHaveLength(1);
    },
    VIDEO_TEST_TIMEOUT,
  );

  it("舞台条目被 GC 删除后，仍挂载的同 key 槽位会重新认领出容器与播放器", async () => {
    render(
      <VideoStageProvider>
        <VideoStageSlot slotKey="gc-slot" entryId="gc-e1" testId="gc-slot">
          <StubPlayer />
        </VideoStageSlot>
      </VideoStageProvider>,
    );
    const slot = screen.getByTestId("gc-slot");
    await waitFor(() => {
      expect(slot.querySelector("[data-video-stage-container] video")).toBeTruthy();
    });
    const firstContainer = slot.querySelector(
      "[data-video-stage-container]",
    ) as HTMLElement;

    act(() => {
      releaseHostSlot("gc-slot", slot);
    });
    await waitFor(() => {
      expect(getStageEntry("gc-slot")).toBeNull();
    });
    await waitFor(() => {
      const container = slot.querySelector(
        "[data-video-stage-container]",
      ) as HTMLElement | null;
      expect(container).toBeTruthy();
      expect(container).not.toBe(firstContainer);
      expect(container?.querySelector("video")).toBeTruthy();
    });
    expect(getStageEntry("gc-slot")).toBeTruthy();
  });
});

describe("P2-2 点小窗回屏外宿主：先滚动回视口再用最终 rect 做 FLIP", () => {
  it("宿主槽位在屏外时 scrollIntoView(block:center) 后交回，FLIP 终点是滚动后的矩形", async () => {
    installStageRects();
    const OFFSCREEN: Rect = { left: 100, top: 2000, width: 640, height: 360 };
    const IN_VIEW: Rect = { left: 100, top: 200, width: 640, height: 360 };
    activeHostRect = OFFSCREEN;
    Object.defineProperty(window, "innerHeight", {
      configurable: true,
      value: 800,
    });
    originalScrollIntoView = HTMLElement.prototype.scrollIntoView;
    const scrollSpy = vi.fn(function (this: HTMLElement) {
      if (this.getAttribute("data-testid") === "host-slot") {
        activeHostRect = IN_VIEW;
      }
    });
    Object.defineProperty(HTMLElement.prototype, "scrollIntoView", {
      configurable: true,
      writable: true,
      value: scrollSpy,
    });
    const animateSpy = vi
      .spyOn(Element.prototype, "animate")
      .mockReturnValue({ finished: Promise.resolve() } as unknown as Animation);
    seedDetailSession(makeSession({ entryId: "stub-e1", src: "/api/video/stub" }));

    render(<StubStageHarness showHost />);
    const video = screen.getByTestId("stub-video");
    const hostSlot = screen.getByTestId("host-slot");
    act(() => {
      useVideoPlayerStore.getState().floatEmbed("stub-e1");
    });
    const miniSurface = await screen.findByTestId("mini-video-drag-surface");
    await waitFor(() => expect(miniSurface.contains(video)).toBe(true));
    mocks.navigate.mockClear();

    // 点小窗画面回详情：宿主在屏外 → 先滚到视口中央，再 handBack
    fireEvent.click(miniSurface);
    expect(mocks.navigate).toHaveBeenCalledWith("/all/stub-e1?type=video");
    expect(scrollSpy).toHaveBeenCalledTimes(1);
    const [scrollOpts] = scrollSpy.mock.calls[0] as unknown as [
      ScrollIntoViewOptions,
    ];
    expect(scrollOpts).toMatchObject({
      block: "center",
      inline: "nearest",
      behavior: "smooth",
    });
    await waitFor(() => {
      expect(useVideoPlayerStore.getState().floating).toBe(false);
    });
    await waitFor(() => expect(animateSpy).toHaveBeenCalledTimes(2));
    const [backFrames] = animateSpy.mock.calls[1] as [
      Keyframe[],
      KeyframeAnimationOptions,
    ];
    // 起点 = 小窗当前位置；终点 = 滚动后的宿主槽位（不是屏外的旧 rect）
    expect((backFrames[0] as Keyframe).transform).toBe(
      `translate(${MINI_RECT.left - IN_VIEW.left}px, ${MINI_RECT.top - IN_VIEW.top}px) scale(${MINI_RECT.width / IN_VIEW.width}, ${MINI_RECT.height / IN_VIEW.height})`,
    );
    await waitFor(() => {
      expect(hostSlot.contains(video)).toBe(true);
    });
    expect(screen.queryByTestId("mini-video-player")).toBeNull();
  });

  it("reduceMotion 时滚动用 behavior:auto 并立即交回", async () => {
    installStageRects();
    const OFFSCREEN: Rect = { left: 100, top: 2000, width: 640, height: 360 };
    const IN_VIEW: Rect = { left: 100, top: 200, width: 640, height: 360 };
    activeHostRect = OFFSCREEN;
    document.documentElement.setAttribute("data-reduce-motion", "true");
    Object.defineProperty(window, "innerHeight", {
      configurable: true,
      value: 800,
    });
    originalScrollIntoView = HTMLElement.prototype.scrollIntoView;
    const scrollSpy = vi.fn(function (this: HTMLElement) {
      if (this.getAttribute("data-testid") === "host-slot") {
        activeHostRect = IN_VIEW;
      }
    });
    Object.defineProperty(HTMLElement.prototype, "scrollIntoView", {
      configurable: true,
      writable: true,
      value: scrollSpy,
    });
    const animateSpy = vi
      .spyOn(Element.prototype, "animate")
      .mockReturnValue({ finished: Promise.resolve() } as unknown as Animation);
    seedDetailSession(makeSession({ entryId: "stub-e1", src: "/api/video/stub" }));

    render(<StubStageHarness showHost />);
    act(() => {
      useVideoPlayerStore.getState().floatEmbed("stub-e1");
    });
    const miniSurface = await screen.findByTestId("mini-video-drag-surface");
    await waitFor(() =>
      expect(miniSurface.querySelector("video")).toBeTruthy(),
    );
    fireEvent.click(miniSurface);
    const [scrollOpts] = scrollSpy.mock.calls[0] as unknown as [
      ScrollIntoViewOptions,
    ];
    expect(scrollOpts.behavior).toBe("auto");
    expect(useVideoPlayerStore.getState().floating).toBe(false);
    expect(animateSpy).not.toHaveBeenCalled();
  });
});


describe("P2-A 同条目 card+detail 双实例单活跃 / 单出声仲裁", () => {
  function renderDualHosts(showCard = true, showDetail = true) {
    const entry = makeEntry("e2");
    const cardHost: EntryVideoHost = { entry, view: "social" };
    const detailHost: EntryVideoHost = { entry, view: "social", detail: true };
    return (
      <VideoStageProvider>
        {showCard ? (
          <EntryVideoContext.Provider value={cardHost}>
            <div data-testid="card-host">
              <ArticleVideo src="https://example.com/embed.mp4" />
            </div>
          </EntryVideoContext.Provider>
        ) : null}
        {showDetail ? (
          <EntryVideoContext.Provider value={detailHost}>
            <div data-testid="detail-host">
              <ArticleVideo src="https://example.com/embed.mp4" />
            </div>
          </EntryVideoContext.Provider>
        ) : null}
        <MiniVideoPlayer />
      </VideoStageProvider>
    );
  }

  function makeControllableVideo(video: HTMLVideoElement) {
    let paused = true;
    Object.defineProperty(video, "paused", {
      configurable: true,
      get: () => paused,
    });
    const pause = vi.fn(() => {
      paused = true;
    });
    Object.defineProperty(video, "pause", {
      configurable: true,
      value: pause,
    });
    return {
      setPaused: (value: boolean) => {
        paused = value;
      },
      isPaused: () => paused,
      pause,
    };
  }

  async function mountDual() {
    const { container, rerender } = render(renderDualHosts(true, true));
    const cardKey = "video:embed-card:e2:https://example.com/embed.mp4";
    const detailKey = "video:embed-detail:e2:https://example.com/embed.mp4";
    await waitFor(() => {
      expect(getStageEntry(cardKey)).toBeTruthy();
      expect(getStageEntry(detailKey)).toBeTruthy();
    });
    const cardEntry = getStageEntry(cardKey)!;
    const detailEntry = getStageEntry(detailKey)!;
    await waitFor(() => {
      expect(cardEntry.container.querySelector("video")).toBeTruthy();
      expect(detailEntry.container.querySelector("video")).toBeTruthy();
    });
    await waitFor(() => {
      expect(useVideoPlayerStore.getState().session?.entryId).toBe("e2");
    });
    const cardVideo = cardEntry.container.querySelector("video") as HTMLVideoElement;
    const detailVideo = detailEntry.container.querySelector("video") as HTMLVideoElement;
    const cardCtrl = makeControllableVideo(cardVideo);
    const detailCtrl = makeControllableVideo(detailVideo);
    return { container, rerender, cardKey, detailKey, cardEntry, detailEntry, cardVideo, detailVideo, cardCtrl, detailCtrl };
  }

  function userPlays(video: HTMLVideoElement, ctrl: ReturnType<typeof makeControllableVideo>) {
    act(() => {
      // 真实手势：点画面触发 onUserTakeover（本地暂停态），再触发媒体 play 事件
      fireEvent.pointerDown(video, { pointerType: "mouse" });
      ctrl.setPaused(false);
      video.dispatchEvent(new Event("play"));
    });
  }

  it(
    "① 只播卡片实例：pickMiniStageEntry 认领在播的卡片，暂停的详情实例不被认领也不被误暂停",
    async () => {
      const { cardKey, detailKey, cardVideo, detailVideo, cardCtrl, detailCtrl } =
        await mountDual();

      userPlays(cardVideo, cardCtrl);
      await waitFor(() => {
        expect(useVideoPlayerStore.getState().playing).toBe(true);
      });

      expect(getStageEntry(cardKey)?.active).toBe(true);
      expect(getStageEntry(detailKey)?.active).toBe(false);
      const picked = pickMiniStageEntry(
        "e2",
        useVideoStageStore.getState().entries,
      );
      expect(picked?.key).toBe(cardKey);
      expect(cardCtrl.isPaused()).toBe(false);
      expect(detailCtrl.isPaused()).toBe(true);
      expect(detailCtrl.pause).not.toHaveBeenCalled();
      expect(cardCtrl.pause).not.toHaveBeenCalled();
      expect(detailVideo.isConnected).toBe(true);
    },
    VIDEO_TEST_TIMEOUT,
  );

  it(
    "② 再点播详情实例：卡片实例被暂停、只剩详情在播，活跃实例切换为详情",
    async () => {
      const { cardKey, detailKey, cardVideo, detailVideo, cardCtrl, detailCtrl } =
        await mountDual();

      userPlays(cardVideo, cardCtrl);
      expect(useVideoPlayerStore.getState().playing).toBe(true);

      userPlays(detailVideo, detailCtrl);
      expect(cardCtrl.pause).toHaveBeenCalled();
      expect(cardCtrl.isPaused()).toBe(true);
      expect(detailCtrl.isPaused()).toBe(false);
      expect(detailCtrl.pause).not.toHaveBeenCalled();
      expect(getStageEntry(cardKey)?.active).toBe(false);
      expect(getStageEntry(detailKey)?.active).toBe(true);
      const picked = pickMiniStageEntry(
        "e2",
        useVideoStageStore.getState().entries,
      );
      expect(picked?.key).toBe(detailKey);
      expect(useVideoPlayerStore.getState().playing).toBe(true);
    },
    VIDEO_TEST_TIMEOUT,
  );

  it(
    "③ 卡片在播、详情暂停 → 卡片滚出浮起小窗：小窗里的 <video> 是卡片实例且 paused === false，详情不被认领也不被暂停",
    async () => {
      installStageRects();
      vi.spyOn(Element.prototype, "animate").mockReturnValue({
        finished: Promise.resolve(),
      } as unknown as Animation);
      const {
        rerender,
        cardKey,
        detailKey,
        cardEntry,
        detailEntry,
        cardVideo,
        detailVideo,
        cardCtrl,
        detailCtrl,
      } = await mountDual();

      userPlays(cardVideo, cardCtrl);
      await waitFor(() => {
        expect(useVideoPlayerStore.getState().playing).toBe(true);
      });

      // 列表卡片滚出 / 宿主卸载 → detachEmbed 浮起小窗；详情宿主仍挂载（暂停态）
      act(() => {
        rerender(renderDualHosts(false, true));
      });
      await waitFor(() => {
        expect(useVideoPlayerStore.getState().floating).toBe(true);
      });
      const miniSurface = await screen.findByTestId("mini-video-drag-surface");
      await waitFor(() => {
        expect(miniSurface.contains(cardVideo)).toBe(true);
      });

      expect(getStageEntry(cardKey)?.active).toBe(true);
      expect(getStageEntry(detailKey)?.active).toBe(false);
      expect(cardEntry.ownerKind).toBe("mini");
      expect(getStageEntry(detailKey)?.ownerKind).toBe("host");
      expect(detailEntry.container.contains(detailVideo)).toBe(true);
      expect(miniSurface.querySelector("video")).toBe(cardVideo);
      expect(cardVideo.paused).toBe(false);
      expect(cardCtrl.isPaused()).toBe(false);
      expect(cardCtrl.pause).not.toHaveBeenCalled();
      expect(detailCtrl.isPaused()).toBe(true);
      expect(detailCtrl.pause).not.toHaveBeenCalled();
      expect(detailEntry.container.querySelector("video")).toBe(detailVideo);
    },
    VIDEO_TEST_TIMEOUT,
  );
});
