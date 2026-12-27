import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { forwardRef } from "react";
import { act, fireEvent, render, screen, waitFor } from "@testing-library/react";
import { MiniVideoPlayer } from "./MiniVideoPlayer";
import { MINI_VIDEO_LAYOUT_STORAGE_KEY } from "./mini-video-size";
import { useVideoPlayerStore, type VideoSession } from "@/stores/video-player-store";
import { useFeedJumpBackStore } from "@/stores/feed-jump-back-store";

const mocks = vi.hoisted(() => ({
  navigate: vi.fn(),
  location: "/all",
  createObjectURL: vi.fn(() => "blob:mock-mpd"),
  revokeObjectURL: vi.fn(),
  podcastTrack: null as unknown,
}));

vi.mock("wouter", () => ({
  useLocation: () => [mocks.location, mocks.navigate],
  useSearch: () => "",
}));

vi.mock("react-i18next", () => ({
  useTranslation: () => ({ t: (key: string) => key }),
}));

vi.mock("@/stores/podcast-player-store", () => ({
  usePodcastPlayerStore: (
    selector: (state: { track: unknown }) => unknown,
  ) => selector({ track: mocks.podcastTrack }),
}));

// DASH 组件打桩：转发 ref 到原生 <video>，避免把 dash.js 拖进单测。
vi.mock("@videojs/react/media/dash-video", () => ({
  DashVideo: forwardRef(function DashVideoStub(props, ref) {
    const setRef = (node: HTMLVideoElement | null) => {
      if (typeof ref === "function") ref(node);
      else if (ref) (ref as { current: HTMLVideoElement | null }).current = node;
    };
    return <video ref={setRef} data-testid="mini-dash-video" {...props} />;
  }),
}));

function setViewport(width: number, height: number) {
  Object.defineProperty(window, "innerWidth", {
    configurable: true,
    value: width,
  });
  Object.defineProperty(window, "innerHeight", {
    configurable: true,
    value: height,
  });
}

function seedFloatingSession(overrides: Partial<VideoSession> = {}) {
  useVideoPlayerStore.getState().close();
  useVideoPlayerStore.getState().attachDetail(makeSession(overrides), "video");
  useVideoPlayerStore.getState().markManual();
  useVideoPlayerStore.getState().reportPlay();
  useVideoPlayerStore.getState().reportTimeUpdate(20, 120);
  useVideoPlayerStore.getState().detachDetail();
}

function makeSession(overrides: Partial<VideoSession> = {}): VideoSession {
  return {
    entryId: "e1",
    feedId: "f1",
    title: "视频标题",
    feedTitle: "频道名",
    kind: "direct",
    src: "/api/video/e1",
    resumeAt: 20,
    ...overrides,
  };
}

function cardEl(): HTMLElement {
  return screen.getByTestId("mini-video-card");
}

function wrapperEl(): HTMLElement {
  return screen.getByTestId("mini-video-player");
}

/** jsdom 没有布局：给卡片一个随 width / placement 变化的真实感矩形，拖动 / 缩放据此计算。 */
function cardRectOf(card: HTMLElement): DOMRect {
  const wrapper = card.parentElement as HTMLElement;
  const width = parseFloat(card.style.width) || 280;
  const height = Math.round(width * (9 / 16)) + 80;
  const mobile = window.innerWidth < 768;
  const tabBar = mobile ? 72 : 0;
  const left = wrapper.style.left
    ? parseFloat(wrapper.style.left)
    : window.innerWidth - 8 - width;
  const top = wrapper.style.top
    ? parseFloat(wrapper.style.top)
    : window.innerHeight - tabBar - 8 - height;
  return {
    x: left,
    y: top,
    left,
    top,
    width,
    height,
    right: left + width,
    bottom: top + height,
    toJSON: () => ({}),
  } as DOMRect;
}

function cardRect(): DOMRect {
  return cardRectOf(cardEl());
}

function installCardRectMock() {
  vi.spyOn(HTMLElement.prototype, "getBoundingClientRect").mockImplementation(
    function mockRect(this: HTMLElement) {
      if (this.dataset?.testid === "mini-video-card") return cardRectOf(this);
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

function pointer(
  target: Element | Window,
  type: "pointerdown" | "pointermove" | "pointerup" | "pointercancel",
  coords: { x: number; y: number },
  extra: { pointerId?: number; pointerType?: string; button?: number } = {},
) {
  const payload = {
    pointerId: extra.pointerId ?? 1,
    pointerType: extra.pointerType ?? "mouse",
    button: extra.button ?? 0,
    clientX: coords.x,
    clientY: coords.y,
  };
  if (type === "pointerdown") fireEvent.pointerDown(target, payload);
  else if (type === "pointermove") fireEvent.pointerMove(target, payload);
  else if (type === "pointerup") fireEvent.pointerUp(target, payload);
  else fireEvent.pointerCancel(target, payload);
}

function readStoredLayout() {
  const raw = window.localStorage.getItem(MINI_VIDEO_LAYOUT_STORAGE_KEY);
  return raw ? (JSON.parse(raw) as { width: number; position: { x: number; y: number } | null }) : null;
}

describe("MiniVideoPlayer", () => {
  beforeEach(() => {
    window.localStorage.clear();
    setViewport(1024, 768);
    mocks.navigate.mockClear();
    mocks.location = "/all";
    mocks.createObjectURL.mockClear();
    mocks.revokeObjectURL.mockClear();
    mocks.podcastTrack = null;
    useFeedJumpBackStore.setState({ jumpToFeed: null });
    HTMLMediaElement.prototype.play = vi.fn(() => Promise.resolve());
    HTMLMediaElement.prototype.pause = vi.fn();
    // jsdom 不实现 blob URL 工厂，补最小桩
    URL.createObjectURL = mocks.createObjectURL;
    URL.revokeObjectURL = mocks.revokeObjectURL;
  });

  afterEach(() => {
    vi.restoreAllMocks();
    setViewport(1024, 768);
  });

  it("未升起小窗时不渲染任何内容", () => {
    useVideoPlayerStore.getState().close();
    render(<MiniVideoPlayer />);
    expect(screen.queryByTestId("mini-video-player")).toBeNull();
  });

  it("小窗升起后渲染画面、标题与控制按钮，点标题按钮返回详情", () => {
    seedFloatingSession();
    render(<MiniVideoPlayer />);

    expect(screen.getByTestId("mini-video-player")).toBeTruthy();
    expect(screen.getByText("视频标题")).toBeTruthy();
    expect(screen.getByText("频道名")).toBeTruthy();

    const titleButton = screen
      .getByText("视频标题")
      .closest("button") as HTMLElement;
    expect(titleButton).toBeTruthy();
    fireEvent.click(titleButton);
    expect(mocks.navigate).toHaveBeenCalledWith("/all/e1?type=video");
  });

  it("会话携带返回地址时，点回优先导航到该来源路由（不一律跳视频视图）", () => {
    seedFloatingSession({ returnHref: "/favorites/fav9" });
    render(<MiniVideoPlayer />);

    const titleButton = screen
      .getByText("视频标题")
      .closest("button") as HTMLElement;
    fireEvent.click(titleButton);
    expect(mocks.navigate).toHaveBeenCalledWith("/favorites/fav9");
  });

  it("画面区轻点也返回详情", () => {
    seedFloatingSession();
    render(<MiniVideoPlayer />);
    const surface = screen.getByTestId("mini-video-drag-surface");
    fireEvent.click(surface);
    expect(mocks.navigate).toHaveBeenCalledWith("/all/e1?type=video");
  });

  it("不再有放大 / 缩小按钮；四角有对角缩放拖拽手柄，悬停 / 触屏显示，悬停画面显示可移动光标", () => {
    seedFloatingSession();
    render(<MiniVideoPlayer />);

    expect(screen.queryByLabelText("video.mini_shrink")).toBeNull();
    expect(screen.queryByLabelText("video.mini_enlarge")).toBeNull();

    const handles = screen.getAllByLabelText("video.mini_resize");
    expect(handles).toHaveLength(4);
    for (const corner of ["tl", "tr", "bl", "br"]) {
      const handle = screen.getByTestId(`mini-video-resize-${corner}`);
      expect(handle.className).toContain("group-hover:opacity-100");
      expect(handle.className).toContain("[@media(hover:none)]:opacity-100");
    }

    const surface = screen.getByTestId("mini-video-drag-surface");
    expect(surface.className).toContain("cursor-move");
    expect(surface.className).toContain("touch-none");
    expect(cardEl().style.width).toBe("280px");
    expect(cardEl().getAttribute("data-mini-width")).toBe("280");
    // 小窗内手势不触发列表下拉刷新
    expect(cardEl().hasAttribute("data-no-pull")).toBe(true);
  });

  it("四角缩放手柄图标按各自所在角的方向朝向（↖ ↗ ↙ ↘）", () => {
    seedFloatingSession();
    render(<MiniVideoPlayer />);

    const expected: Record<string, string> = {
      tl: "lucide-arrow-up-left",
      tr: "lucide-arrow-up-right",
      bl: "lucide-arrow-down-left",
      br: "lucide-arrow-down-right",
    };
    for (const [corner, iconClass] of Object.entries(expected)) {
      const handle = screen.getByTestId(`mini-video-resize-${corner}`);
      const svg = handle.querySelector("svg");
      expect(svg).toBeTruthy();
      const cls = svg?.getAttribute("class") ?? "";
      expect(cls).toContain(iconClass);
      expect(cls).not.toContain("move-diagonal");
    }
  });

  it("订阅源行：有 iconPath 时显示图标图片；点订阅源名称触发「前往订阅」且不误回详情", () => {
    const jump = vi.fn();
    useFeedJumpBackStore.setState({ jumpToFeed: jump });
    seedFloatingSession({ feedIconPath: "icons/f1.png" });
    render(<MiniVideoPlayer />);

    const feedButton = screen.getByTestId("mini-video-feed");
    expect(feedButton.getAttribute("title")).toBe("entry.view_feed");
    expect(feedButton.getAttribute("aria-label")).toBe("entry.view_feed");
    const img = feedButton.querySelector("img");
    expect(img).toBeTruthy();
    expect(img?.getAttribute("src")).toContain("/icons/icons/f1.png");
    expect(feedButton.textContent).toContain("频道名");

    fireEvent.click(feedButton);
    expect(jump).toHaveBeenCalledWith("f1");
    expect(mocks.navigate).not.toHaveBeenCalled();
  });

  it("订阅源行：没有 iconPath 时用 FeedIcon 兜底", () => {
    seedFloatingSession({ feedIconPath: undefined });
    render(<MiniVideoPlayer />);

    const feedButton = screen.getByTestId("mini-video-feed");
    expect(feedButton.querySelector("img")).toBeNull();
    expect(feedButton.querySelector("svg")).toBeTruthy();
    expect(feedButton.textContent).toContain("频道名");
  });

  it("订阅源行：只有 iconPath 没有 feedTitle 时 tooltip / aria-label 有兜底文案", () => {
    seedFloatingSession({ feedTitle: "", feedIconPath: "icons/f1.png" });
    render(<MiniVideoPlayer />);

    const feedButton = screen.getByTestId("mini-video-feed");
    expect(feedButton.querySelector("img")).toBeTruthy();
    expect(feedButton.getAttribute("title")).toBe("entry.view_feed_generic");
    expect(feedButton.getAttribute("aria-label")).toBe("entry.view_feed_generic");
  });

  it("已在目标路由时点小窗回详情不重复压历史", () => {
    mocks.location = "/favorites/fav9";
    seedFloatingSession({ returnHref: "/favorites/fav9" });
    render(<MiniVideoPlayer />);

    const titleButton = screen
      .getByText("视频标题")
      .closest("button") as HTMLElement;
    fireEvent.click(titleButton);
    expect(mocks.navigate).not.toHaveBeenCalled();
  });

  it("进度条显示当前 / 总时长，可键盘调整且不触发跳详情", () => {
    seedFloatingSession(); // currentTime=20, duration=120
    render(<MiniVideoPlayer />);

    expect(screen.getByTestId("mini-video-current-time").textContent).toBe("0:20");
    expect(screen.getByTestId("mini-video-total-time").textContent).toBe("2:00");

    const slider = screen.getByRole("slider", { name: "video.mini_progress" });
    fireEvent.pointerDown(slider);
    fireEvent.click(slider);
    fireEvent.keyDown(slider, { key: "ArrowRight" });

    const video = screen
      .getByTestId("mini-video-player")
      .querySelector("video") as HTMLVideoElement;
    expect(video.currentTime).toBeCloseTo(21, 0);
    expect(useVideoPlayerStore.getState().currentTime).toBeCloseTo(21, 0);
    expect(mocks.navigate).not.toHaveBeenCalled();
  });

  it("拖画面本体移动小窗并持久化位置；拖动后的 click 被吞掉不误回详情；再次轻点仍回详情", () => {
    seedFloatingSession();
    render(<MiniVideoPlayer />);
    installCardRectMock();

    const start = cardRect();
    const surface = screen.getByTestId("mini-video-drag-surface");
    pointer(surface, "pointerdown", { x: 100, y: 100 });
    pointer(window, "pointermove", { x: 40, y: 30 });
    expect(wrapperEl().getAttribute("data-mini-interacting")).toBe("drag");
    expect(wrapperEl().style.left).toBe(`${start.left - 60}px`);
    expect(wrapperEl().style.top).toBe(`${start.top - 70}px`);
    expect(surface.className).toContain("cursor-grabbing");

    pointer(window, "pointerup", { x: 40, y: 30 });
    expect(readStoredLayout()).toEqual({
      width: 280,
      position: { x: start.left - 60, y: start.top - 70 },
    });

    // 拖动结束后紧随的 click：不跳详情。
    fireEvent.click(surface);
    expect(mocks.navigate).not.toHaveBeenCalled();
    // 之后的正常轻点仍回详情。
    fireEvent.click(surface);
    expect(mocks.navigate).toHaveBeenCalledWith("/all/e1?type=video");
  });

  it("位移不足 5px 不算拖动：按轻点处理回详情且不写位置", () => {
    seedFloatingSession();
    render(<MiniVideoPlayer />);
    installCardRectMock();

    const surface = screen.getByTestId("mini-video-drag-surface");
    pointer(surface, "pointerdown", { x: 100, y: 100 });
    pointer(window, "pointermove", { x: 102, y: 102 });
    pointer(window, "pointerup", { x: 102, y: 102 });
    expect(wrapperEl().style.left).toBe("");
    expect(readStoredLayout()).toBeNull();
    fireEvent.click(surface);
    expect(mocks.navigate).toHaveBeenCalledWith("/all/e1?type=video");
  });

  it("拖动限制在视口内，移动端不越过底栏与播客条上缘", async () => {
    setViewport(390, 844);
    seedFloatingSession();
    const view = render(<MiniVideoPlayer />);
    installCardRectMock();

    const start = cardRect();
    // 默认移动端宽度 180（390px 视口手机档）
    expect(cardEl().style.width).toBe("180px");
    const surface = screen.getByTestId("mini-video-drag-surface");

    // 向左上拖很远：夹到视口内边距 8px。
    pointer(surface, "pointerdown", { x: 100, y: 100 });
    pointer(window, "pointermove", { x: -2000, y: -2000 });
    expect(wrapperEl().style.left).toBe("8px");
    expect(wrapperEl().style.top).toBe("8px");
    pointer(window, "pointerup", { x: -2000, y: -2000 });

    // 向右下拖很远：右缘留 8px、底边停在底栏上缘（844 - 72 - 8 = 764）之上。
    pointer(surface, "pointerdown", { x: 100, y: 100 });
    pointer(window, "pointermove", { x: 2000, y: 2000 });
    expect(wrapperEl().style.left).toBe(`${390 - 8 - start.width}px`);
    expect(wrapperEl().style.top).toBe(`${844 - 72 - 8 - start.height}px`);
    pointer(window, "pointerup", { x: 2000, y: 2000 });

    // 播客条在场：底部障碍改为播客条（回退 76px 高于底栏）。
    view.unmount();
    mocks.podcastTrack = { entryId: "p1", title: "播客" };
    // 重新挂载会读回刚才持久化的位置；先清掉固定位置，测默认拖动边界
    window.localStorage.clear();
    render(<MiniVideoPlayer />);
    installCardRectMock();
    const surface2 = screen.getByTestId("mini-video-drag-surface");
    pointer(surface2, "pointerdown", { x: 100, y: 100 });
    pointer(window, "pointermove", { x: 2000, y: 2000 });
    expect(wrapperEl().style.top).toBe(`${844 - 76 - 8 - start.height}px`);
    pointer(window, "pointerup", { x: 2000, y: 2000 });
    await waitFor(() => expect(readStoredLayout()).not.toBeNull());
  });

  it("触屏（pointerType=touch）也能拖动小窗，且不误触发回详情", () => {
    seedFloatingSession();
    render(<MiniVideoPlayer />);
    installCardRectMock();
    const start = cardRect();
    const surface = screen.getByTestId("mini-video-drag-surface");

    pointer(surface, "pointerdown", { x: 300, y: 500 }, { pointerType: "touch" });
    pointer(window, "pointermove", { x: 200, y: 400 }, { pointerType: "touch" });
    pointer(window, "pointerup", { x: 200, y: 400 }, { pointerType: "touch" });
    expect(wrapperEl().style.left).toBe(`${start.left - 100}px`);
    expect(wrapperEl().style.top).toBe(`${start.top - 100}px`);
    expect(readStoredLayout()?.position).toEqual({
      x: start.left - 100,
      y: start.top - 100,
    });
    fireEvent.click(surface);
    expect(mocks.navigate).not.toHaveBeenCalled();
  });

  it("拖左上角手柄缩放：右下角锚定不动，宽度 / 高度增长并持久化；受限幅约束", () => {
    seedFloatingSession();
    render(<MiniVideoPlayer />);
    installCardRectMock();
    const start = cardRect();
    const handle = screen.getByTestId("mini-video-resize-tl");

    pointer(handle, "pointerdown", { x: 700, y: 600 });
    pointer(window, "pointermove", { x: 660, y: 560 });
    expect(wrapperEl().getAttribute("data-mini-interacting")).toBe("resize");
    expect(cardEl().style.width).toBe("320px");
    // TL：右下锚定，right / bottom 不变。
    expect(wrapperEl().style.left).toBe(`${start.right - 320}px`);
    expect(wrapperEl().style.top).toBe(`${start.bottom - (320 * 9 / 16 + 80)}px`);
    pointer(window, "pointerup", { x: 660, y: 560 });

    const stored = readStoredLayout();
    expect(stored?.width).toBe(320);
    expect(stored?.position).toEqual({
      x: start.right - 320,
      y: Math.round(start.bottom - (320 * 9 / 16 + 80)),
    });

    // 继续往左上拖很多：宽度夹到上限 560。
    pointer(handle, "pointerdown", { x: 500, y: 500 });
    pointer(window, "pointermove", { x: -1000, y: -1000 });
    expect(cardEl().style.width).toBe("560px");
    pointer(window, "pointerup", { x: -1000, y: -1000 });

    // 往右下拖很多：宽度夹到下限 150。
    pointer(handle, "pointerdown", { x: 500, y: 500 });
    pointer(window, "pointermove", { x: 3000, y: 3000 });
    expect(cardEl().style.width).toBe("150px");
    pointer(window, "pointerup", { x: 3000, y: 3000 });
    expect(readStoredLayout()?.width).toBe(150);
  });

  it("触屏可拖右下角手柄缩放：左上角锚定，位移足够才生效", () => {
    seedFloatingSession();
    render(<MiniVideoPlayer />);
    installCardRectMock();
    // 先拖动到中间，留出左右空间
    const surface = screen.getByTestId("mini-video-drag-surface");
    pointer(surface, "pointerdown", { x: 500, y: 500 });
    pointer(window, "pointermove", { x: -300, y: -200 });
    pointer(window, "pointerup", { x: -300, y: -200 });
    // 关闭拖动后的 click 抑制窗口，避免干扰
    const beforeLeft = parseFloat(wrapperEl().style.left);
    const beforeTop = parseFloat(wrapperEl().style.top);

    const handle = screen.getByTestId("mini-video-resize-br");
    pointer(handle, "pointerdown", { x: 400, y: 400 }, { pointerType: "touch" });
    pointer(window, "pointermove", { x: 440, y: 400 }, { pointerType: "touch" });
    pointer(window, "pointerup", { x: 440, y: 400 }, { pointerType: "touch" });
    expect(cardEl().style.width).toBe("320px");
    // BR：左上锚定不动。
    expect(parseFloat(wrapperEl().style.left)).toBe(beforeLeft);
    expect(parseFloat(wrapperEl().style.top)).toBe(beforeTop);
  });

  it("重新挂载沿用持久化的宽度与位置；越界的旧位置会重新夹回视口", async () => {
    window.localStorage.setItem(
      MINI_VIDEO_LAYOUT_STORAGE_KEY,
      JSON.stringify({ width: 240, position: { x: 40, y: 50 } }),
    );
    seedFloatingSession();
    const first = render(<MiniVideoPlayer />);
    installCardRectMock();
    expect(cardEl().style.width).toBe("240px");
    expect(wrapperEl().style.left).toBe("40px");
    expect(wrapperEl().style.top).toBe("50px");
    first.unmount();

    window.localStorage.setItem(
      MINI_VIDEO_LAYOUT_STORAGE_KEY,
      JSON.stringify({ width: 240, position: { x: 5000, y: 5000 } }),
    );
    render(<MiniVideoPlayer />);
    installCardRectMock();
    await waitFor(() => {
      expect(parseFloat(wrapperEl().style.left)).toBe(1024 - 8 - 240);
      expect(parseFloat(wrapperEl().style.top)).toBe(768 - 8 - cardRect().height);
    });
  });

  it("拖手柄 / 点控制按钮都不触发回详情", () => {
    seedFloatingSession();
    render(<MiniVideoPlayer />);
    installCardRectMock();
    const handle = screen.getByTestId("mini-video-resize-br");
    fireEvent.click(handle);
    fireEvent.click(screen.getByLabelText("video.mini_close"));
    expect(mocks.navigate).not.toHaveBeenCalled();
  });

  it("点关闭按钮停止播放并清空会话，小窗卸载", () => {
    seedFloatingSession();
    const { unmount } = render(<MiniVideoPlayer />);

    expect(screen.getByTestId("mini-video-player")).toBeTruthy();
    fireEvent.click(screen.getByLabelText("video.mini_close"));

    expect(useVideoPlayerStore.getState().session).toBeNull();
    expect(screen.queryByTestId("mini-video-player")).toBeNull();
    unmount();
  });

  it("播放 / 暂停按钮触发媒体元素切换", () => {
    seedFloatingSession();
    render(<MiniVideoPlayer />);

    const toggle = screen.getByLabelText("video.mini_pause");
    fireEvent.click(toggle);
    expect(HTMLMediaElement.prototype.play).toHaveBeenCalled();
  });

  it("DASH 会话用桩 DashVideo 渲染并按 MPD 重建 blob URL，卸载时 revoke", async () => {
    seedFloatingSession({
      kind: "bili-dash",
      src: undefined,
      mpd: '<MPD><BaseURL>https://cdn.example.com/</BaseURL></MPD>',
    });
    const { unmount } = render(<MiniVideoPlayer />);

    await waitFor(() =>
      expect(screen.getByTestId("mini-dash-video")).toBeTruthy(),
    );
    expect(mocks.createObjectURL).toHaveBeenCalled();
    unmount();
    expect(mocks.revokeObjectURL).toHaveBeenCalled();
  });

  it("接管小窗时继承详情播放器的静音态与音量", async () => {
    seedFloatingSession();
    useVideoPlayerStore.getState().reportVolume(true, 0.3);
    render(<MiniVideoPlayer />);

    const video = screen
      .getByTestId("mini-video-player")
      .querySelector("video") as HTMLVideoElement;
    await waitFor(() => expect(video.muted).toBe(true));
    expect(video.volume).toBeCloseTo(0.3);
  });

  it("小窗自身 volumechange 把静音态 / 音量回写 store", () => {
    seedFloatingSession();
    render(<MiniVideoPlayer />);

    const video = screen
      .getByTestId("mini-video-player")
      .querySelector("video") as HTMLVideoElement;
    Object.defineProperty(video, "volume", { configurable: true, get: () => 0.5 });
    Object.defineProperty(video, "muted", { configurable: true, get: () => false });
    fireEvent(video, new Event("volumechange"));

    const state = useVideoPlayerStore.getState();
    expect(state.muted).toBe(false);
    expect(state.volume).toBeCloseTo(0.5);
  });
});


describe("MiniVideoPlayer P3-E 来源图标失败态随 iconPath 重置", () => {
  beforeEach(() => {
    window.localStorage.clear();
    setViewport(1024, 768);
    mocks.navigate.mockClear();
    mocks.location = "/all";
    HTMLMediaElement.prototype.play = vi.fn(() => Promise.resolve());
    HTMLMediaElement.prototype.pause = vi.fn();
  });
  afterEach(() => {
    vi.restoreAllMocks();
    setViewport(1024, 768);
  });

  it("图标加载失败兜底后切换 iconPath 会重新尝试新图标", () => {
    seedFloatingSession({ feedTitle: "频道名", feedIconPath: "icons/bad.png" });
    render(<MiniVideoPlayer />);
    const feedButton = screen.getByTestId("mini-video-feed");
    const firstImg = feedButton.querySelector("img") as HTMLImageElement;
    expect(firstImg).toBeTruthy();
    fireEvent.error(firstImg);
    expect(feedButton.querySelector("img")).toBeNull();
    expect(feedButton.querySelector("svg")).toBeTruthy();

    act(() => {
      useVideoPlayerStore
        .getState()
        .setFeedMeta("频道名", "icons/good.png", "e1");
    });
    const nextImg = feedButton.querySelector("img") as HTMLImageElement;
    expect(nextImg).toBeTruthy();
    expect(nextImg.getAttribute("src")).toContain("/icons/icons/good.png");
  });
});
