import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { cleanup, render } from "@testing-library/react";
import { GlobalVideoHotkeys } from "./useGlobalVideoHotkeys";
import { useVideoPlayerStore, type VideoSession } from "@/stores/video-player-store";

/**
 * 全局视频快捷键：任意焦点位置下 Space 切换播放 / 暂停，ArrowLeft/Right ±10s。
 * 候选 `<video>` 都是 jsdom 真实元素，paused / ended / currentTime / duration 与
 * play / pause 按用例打桩。
 */

function makeSession(overrides: Partial<VideoSession> = {}): VideoSession {
  return {
    entryId: "e1",
    feedId: "f1",
    title: "一个视频",
    feedTitle: "频道",
    kind: "direct",
    src: "/api/video/e1",
    resumeAt: 0,
    ...overrides,
  };
}

interface MountVideoParams {
  entryId?: string;
  preview?: boolean;
  mini?: boolean;
  paused?: boolean;
  ended?: boolean;
  currentTime?: number;
  duration?: number;
  /** 覆盖 getBoundingClientRect 返回的矩形（默认 0,0 处 160×90）。 */
  rect?: Partial<DOMRect>;
}

const mounted: HTMLVideoElement[] = [];
const rectOverrides = new WeakMap<HTMLVideoElement, Partial<DOMRect>>();

/** jsdom 不排版：给挂载的视频一个非零矩形，模拟真实可视尺寸。 */
function installRectMock(): void {
  vi.spyOn(HTMLElement.prototype, "getBoundingClientRect").mockImplementation(
    function mockRect(this: HTMLElement) {
      const isDialog = this.getAttribute?.("role") === "dialog";
      if (this instanceof HTMLVideoElement || isDialog) {
        const override = this instanceof HTMLVideoElement
          ? rectOverrides.get(this) ?? {}
          : {};
        const base = {
          x: 0,
          y: 0,
          left: 0,
          top: 0,
          width: 160,
          height: 90,
          right: 160,
          bottom: 90,
          ...override,
        };
        return {
          ...base,
          right: override.right ?? base.left + base.width,
          bottom: override.bottom ?? base.top + base.height,
          toJSON: () => ({}),
        } as DOMRect;
      }
      return {
        x: 0,
        y: 0,
        left: 0,
        top: 0,
        width: 0,
        height: 0,
        right: 0,
        bottom: 0,
        toJSON: () => ({}),
      } as DOMRect;
    },
  );
}

/** 派发一次 play 事件，模拟该视频此前播放过（被全局快捷键记录）。 */
function markPlayed(video: HTMLVideoElement): void {
  video.dispatchEvent(new Event("play", { bubbles: true }));
}

function mountVideo(params: MountVideoParams = {}): HTMLVideoElement {
  const video = document.createElement("video");
  Object.defineProperty(video, "paused", {
    configurable: true,
    value: params.paused ?? false,
  });
  Object.defineProperty(video, "ended", {
    configurable: true,
    value: params.ended ?? false,
  });
  Object.defineProperty(video, "currentTime", {
    configurable: true,
    writable: true,
    value: params.currentTime ?? 0,
  });
  Object.defineProperty(video, "duration", {
    configurable: true,
    value: params.duration ?? Number.NaN,
  });
  vi.spyOn(video, "play").mockResolvedValue(undefined);
  vi.spyOn(video, "pause").mockImplementation(() => undefined);
  if (params.rect) rectOverrides.set(video, params.rect);

  const wrapper = document.createElement("div");
  if (params.entryId) wrapper.dataset.entryId = params.entryId;
  if (params.mini) wrapper.dataset.testid = "mini-video-player";
  if (params.preview) video.dataset.testid = "video-card-preview";
  wrapper.appendChild(video);
  document.body.appendChild(wrapper);
  mounted.push(video);
  return video;
}

function press(key: string, init: KeyboardEventInit = {}): void {
  window.dispatchEvent(
    new KeyboardEvent("keydown", { key, bubbles: true, cancelable: true, ...init }),
  );
}

function pressWithPrevented(key: string): void {
  const event = new KeyboardEvent("keydown", { key, bubbles: true, cancelable: true });
  Object.defineProperty(event, "defaultPrevented", { value: true });
  window.dispatchEvent(event);
}

describe("GlobalVideoHotkeys", () => {
  beforeEach(() => {
    useVideoPlayerStore.getState().close();
    installRectMock();
  });

  afterEach(() => {
    cleanup();
    vi.restoreAllMocks();
    for (const video of mounted) video.parentElement?.remove();
    mounted.length = 0;
    document
      .querySelectorAll('[aria-modal="true"], [role="dialog"]')
      .forEach((node) => node.remove());
  });

  it("Space 暂停正在播放的视频", () => {
    render(<GlobalVideoHotkeys />);
    const playing = mountVideo({ paused: false });

    press(" ");
    expect(playing.pause).toHaveBeenCalledTimes(1);
    expect(playing.play).not.toHaveBeenCalled();
  });

  it("Space 恢复之前播放过的暂停视频", () => {
    render(<GlobalVideoHotkeys />);
    const paused = mountVideo({ paused: true });
    markPlayed(paused);
    press(" ");
    expect(paused.play).toHaveBeenCalledTimes(1);
  });

  it("从未播放过的静止暂停视频不被启动", () => {
    render(<GlobalVideoHotkeys />);
    const idle = mountVideo({ paused: true });
    press(" ");
    press("ArrowRight");
    expect(idle.play).not.toHaveBeenCalled();
    expect(idle.currentTime).toBe(0);
  });

  it("播放结束的曾播放视频可 Space 恢复；未播放过的 ended 视频不被启动", () => {
    render(<GlobalVideoHotkeys />);
    const ended = mountVideo({ paused: true, ended: true, currentTime: 60, duration: 60 });
    markPlayed(ended);
    const idleEnded = mountVideo({ paused: true, ended: true });

    press(" ");
    expect(ended.play).toHaveBeenCalledTimes(1);
    expect(idleEnded.play).not.toHaveBeenCalled();
  });

  it("ArrowRight 快进 10 秒，ArrowLeft 快退 10 秒", () => {
    render(<GlobalVideoHotkeys />);
    const video = mountVideo({ currentTime: 20, duration: 60 });

    press("ArrowRight");
    expect(video.currentTime).toBe(30);
    press("ArrowRight");
    expect(video.currentTime).toBe(40);

    press("ArrowLeft");
    expect(video.currentTime).toBe(30);
  });

  it("快退夹紧到 0", () => {
    render(<GlobalVideoHotkeys />);
    const atStart = mountVideo({ currentTime: 0, duration: 60 });
    press("ArrowLeft");
    expect(atStart.currentTime).toBe(0);
  });

  it("快进夹紧到 duration", () => {
    render(<GlobalVideoHotkeys />);
    const nearEnd = mountVideo({ currentTime: 55, duration: 60 });
    press("ArrowRight");
    expect(nearEnd.currentTime).toBe(60);
  });

  it("duration 非有限值时不做上限夹紧", () => {
    render(<GlobalVideoHotkeys />);
    const video = mountVideo({ currentTime: 20, duration: Number.NaN });
    press("ArrowRight");
    expect(video.currentTime).toBe(30);
  });

  it("暂停后仍能 Space 恢复；记住的活跃视频优先于新挂起的暂停视频", () => {
    render(<GlobalVideoHotkeys />);
    const first = mountVideo({ paused: true });
    markPlayed(first);
    press(" ");
    expect(first.play).toHaveBeenCalledTimes(1);

    const second = mountVideo({ paused: true });
    markPlayed(second);
    press(" ");
    expect(first.play).toHaveBeenCalledTimes(2);
    expect(second.play).not.toHaveBeenCalled();
  });

  it("滚出视口的暂停视频不被控制；在播视频离屏仍受控", () => {
    render(<GlobalVideoHotkeys />);
    const offscreenPaused = mountVideo({
      paused: true,
      rect: { top: window.innerHeight + 100, bottom: window.innerHeight + 190 },
    });
    markPlayed(offscreenPaused);

    const offscreenPlaying = mountVideo({
      paused: false,
      rect: { top: -190, bottom: -100 },
    });

    press(" ");
    expect(offscreenPlaying.pause).toHaveBeenCalledTimes(1);
    expect(offscreenPaused.play).not.toHaveBeenCalled();
    expect(offscreenPaused.currentTime).toBe(0);
  });

  it("inert / aria-hidden 子树内的视频不作为候选", () => {
    render(<GlobalVideoHotkeys />);
    const hiddenInert = mountVideo({ paused: false });
    hiddenInert.parentElement?.setAttribute("inert", "");
    const hiddenAria = mountVideo({ paused: false });
    hiddenAria.parentElement?.setAttribute("aria-hidden", "true");

    press(" ");
    press("ArrowRight");
    expect(hiddenInert.pause).not.toHaveBeenCalled();
    expect(hiddenAria.pause).not.toHaveBeenCalled();
    expect(hiddenInert.currentTime).toBe(0);
    expect(hiddenAria.currentTime).toBe(0);
  });

  it("多个在播视频：非预览优先于悬停预览；在播优先于暂停", () => {
    render(<GlobalVideoHotkeys />);
    const preview = mountVideo({ preview: true, paused: false });
    const pausedOther = mountVideo({ paused: true });
    const main = mountVideo({ paused: false });

    press("ArrowRight");
    expect(main.currentTime).toBe(10);
    expect(preview.currentTime).toBe(0);
    expect(pausedOther.currentTime).toBe(0);
  });

  it("同在播时按最近开始播放的视频决胜", () => {
    render(<GlobalVideoHotkeys />);
    const first = mountVideo({ paused: false });
    const second = mountVideo({ paused: false });
    second.dispatchEvent(new Event("play", { bubbles: true }));

    press("ArrowRight");
    expect(second.currentTime).toBe(10);
    expect(first.currentTime).toBe(0);
  });

  it("多个在播视频：先控制的视频后续按键保持连续控制（remembered 优先于决胜规则）", () => {
    render(<GlobalVideoHotkeys />);
    const a = mountVideo({ paused: false });
    const b = mountVideo({ paused: false });
    markPlayed(a); // A 最近起播，第一次按键按规则选中 A

    press("ArrowRight");
    expect(a.currentTime).toBe(10);
    expect(b.currentTime).toBe(0);

    markPlayed(b); // B 更新为最近起播；remembered A 仍应保持连续控制
    press("ArrowRight");
    expect(a.currentTime).toBe(20);
    expect(b.currentTime).toBe(0);
  });

  it("焦点在输入框时不劫持", () => {
    render(<GlobalVideoHotkeys />);
    const video = mountVideo({ paused: true });
    const input = document.createElement("input");
    document.body.appendChild(input);
    input.dispatchEvent(
      new KeyboardEvent("keydown", { key: " ", bubbles: true, cancelable: true }),
    );
    expect(video.play).not.toHaveBeenCalled();
    input.remove();
  });

  it("带 Ctrl / Cmd / Alt 修饰键时放行", () => {
    render(<GlobalVideoHotkeys />);
    const video = mountVideo({ paused: true });
    press(" ", { ctrlKey: true });
    press(" ", { metaKey: true });
    press(" ", { altKey: true });
    expect(video.play).not.toHaveBeenCalled();
  });

  it("模态层打开时不劫持（保留灯箱左右切换）", () => {
    render(<GlobalVideoHotkeys />);
    const video = mountVideo({ paused: true });
    const modal = document.createElement("div");
    modal.setAttribute("aria-modal", "true");
    document.body.appendChild(modal);

    press("ArrowRight");
    press(" ");
    expect(video.play).not.toHaveBeenCalled();
    expect(video.pause).not.toHaveBeenCalled();
  });

  it("只有 role=dialog 的弹窗（无 aria-modal）打开时同样不劫持", () => {
    render(<GlobalVideoHotkeys />);
    const video = mountVideo({ paused: false });
    const dialog = document.createElement("div");
    dialog.setAttribute("role", "dialog");
    document.body.appendChild(dialog);

    press("ArrowRight");
    press(" ");
    expect(video.play).not.toHaveBeenCalled();
    expect(video.pause).not.toHaveBeenCalled();
  });

  it("事件已被默认处理（defaultPrevented）时放行", () => {
    render(<GlobalVideoHotkeys />);
    const video = mountVideo({ paused: true });
    pressWithPrevented(" ");
    expect(video.play).not.toHaveBeenCalled();
  });

  it("捕获阶段截住按键：容器自带 keydown 监听不会再收到（不双触发）", () => {
    render(<GlobalVideoHotkeys />);
    const video = mountVideo({ paused: true });
    markPlayed(video);
    const container = video.parentElement as HTMLElement;
    const containerKeyDown = vi.fn();
    container.addEventListener("keydown", containerKeyDown);

    press(" ");
    expect(containerKeyDown).not.toHaveBeenCalled();
    expect(video.play).toHaveBeenCalledTimes(1);
  });

  it("长按 Space 不重复触发切换", () => {
    render(<GlobalVideoHotkeys />);
    const video = mountVideo({ paused: false });
    press(" ", { repeat: true });
    expect(video.pause).not.toHaveBeenCalled();
  });

  it("归属当前会话的暂停视频，Space 恢复时补记手动点播", () => {
    render(<GlobalVideoHotkeys />);
    useVideoPlayerStore
      .getState()
      .attachDetail(makeSession({ entryId: "e1" }), "video");

    const owned = mountVideo({ entryId: "e1", paused: true });
    markPlayed(owned);
    press(" ");
    expect(owned.play).toHaveBeenCalledTimes(1);
    expect(useVideoPlayerStore.getState().manual).toBe(true);
  });

  it("其他条目的视频受控，但不补记手动点播", () => {
    render(<GlobalVideoHotkeys />);
    useVideoPlayerStore
      .getState()
      .attachDetail(makeSession({ entryId: "e1" }), "video");

    const other = mountVideo({ entryId: "e2", paused: true });
    markPlayed(other);
    press(" ");
    expect(other.play).toHaveBeenCalledTimes(1);
    expect(useVideoPlayerStore.getState().manual).toBe(false);
  });

  it("悬停预览受控，但不参与手动点播标记", () => {
    render(<GlobalVideoHotkeys />);
    useVideoPlayerStore
      .getState()
      .attachDetail(makeSession({ entryId: "e1" }), "video");

    const preview = mountVideo({ preview: true, entryId: "e1", paused: true });
    markPlayed(preview);
    press(" ");
    expect(preview.play).toHaveBeenCalledTimes(1);
    expect(useVideoPlayerStore.getState().manual).toBe(false);
  });

  it("小窗自有视频归属当前会话（data-testid=mini-video-player）", () => {
    render(<GlobalVideoHotkeys />);
    useVideoPlayerStore
      .getState()
      .attachDetail(makeSession({ entryId: "e1" }), "video");
    const mini = mountVideo({ mini: true, paused: true });
    markPlayed(mini);
    press(" ");
    expect(mini.play).toHaveBeenCalledTimes(1);
    expect(useVideoPlayerStore.getState().manual).toBe(true);
  });

  it("焦点在按钮上时 Space 仍由全局快捷键接管，按钮不触发点击（Enter 不拦截）", () => {
    render(<GlobalVideoHotkeys />);
    const video = mountVideo({ paused: false });
    const button = document.createElement("button");
    const onClick = vi.fn();
    button.addEventListener("click", onClick);
    document.body.appendChild(button);

    const event = new KeyboardEvent("keydown", {
      key: " ",
      bubbles: true,
      cancelable: true,
    });
    button.dispatchEvent(event);

    expect(video.pause).toHaveBeenCalledTimes(1);
    expect(event.defaultPrevented).toBe(true);
    expect(onClick).not.toHaveBeenCalled();
    button.remove();
  });
});
