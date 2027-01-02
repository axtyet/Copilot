import { afterEach, beforeEach, describe, expect, it, vi } from "vitest";
import { StrictMode, useCallback, useEffect, useRef, useState } from "react";
import { act, render, cleanup } from "@testing-library/react";
import { useEmbeddedVideoHost } from "./use-embedded-video-host";
import {
  useVideoPlayerStore,
  type VideoSourceKind,
} from "@/stores/video-player-store";
import type { EntryVideoHost } from "@/components/ui/entry-video-context";
import { VideoScrollRootContext } from "@/components/ui/video-scroll-root-context";
import type { Entry } from "@/types/api";

vi.mock("@/api", () => ({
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

/** resolveDetach 的非浮起回收走 0ms 定时器，断言清空前先 flush。 */
async function flushPendingVideoClear(): Promise<void> {
  await act(async () => {
    await new Promise((resolve) => setTimeout(resolve, 0));
  });
}

function makeEntry(overrides: Partial<Entry> = {}): Entry {
  return {
    id: "e-host-1",
    feedId: "f1",
    title: "一条内嵌视频",
    url: "https://example.com/v.mp4",
    read: false,
    starred: false,
    muted: false,
    createdAt: "2026-01-01T00:00:00Z",
    updatedAt: "2026-01-01T00:00:00Z",
    ...overrides,
  };
}

function makeHost(overrides: Partial<EntryVideoHost> = {}): EntryVideoHost {
  return {
    entry: makeEntry(),
    feed: null,
    ...overrides,
  };
}

/** 假 IntersectionObserver：可手动触发「进入 / 离开视口」回调，并记录构造选项（root / threshold）。 */
function stubIntersectionObserver() {
  const records: {
    callback: IntersectionObserverCallback;
    options?: IntersectionObserverInit;
    targets: Element[];
  }[] = [];
  const roots: (HTMLElement | null)[] = [];

  class FakeIntersectionObserver {
    private record: (typeof records)[number];
    constructor(
      callback: IntersectionObserverCallback,
      options?: IntersectionObserverInit,
    ) {
      this.record = { callback, options, targets: [] };
      records.push(this.record);
      roots.push((options?.root as HTMLElement | null) ?? null);
    }
    observe(target: Element) {
      this.record.targets.push(target);
    }
    unobserve() {}
    disconnect() {}
  }

  vi.stubGlobal("IntersectionObserver", FakeIntersectionObserver);

  const fire = (
    predicate: (target: Element) => boolean,
    isIntersecting: boolean,
    ratio?: number,
  ) => {
    for (const record of records) {
      const entries = record.targets
        .filter(predicate)
        .map(
          (target) =>
            ({
              target,
              isIntersecting,
              intersectionRatio: ratio ?? (isIntersecting ? 1 : 0),
            }) as unknown as IntersectionObserverEntry,
        );
      if (entries.length > 0) {
        record.callback(entries, {} as IntersectionObserver);
      }
    }
  };

  return {
    trigger(isIntersecting: boolean, ratio?: number) {
      fire(() => true, isIntersecting, ratio);
    },
    /** 只触发指定目标的可见性（多宿主同屏时模拟只有其中一条滚入/滚出）。 */
    triggerTarget(target: Element, isIntersecting: boolean, ratio?: number) {
      fire((t) => t === target, isIntersecting, ratio);
    },
    lastRoot() {
      return roots[roots.length - 1] ?? null;
    },
    lastOptions() {
      return records[records.length - 1]?.options ?? {};
    },
    observedTargets() {
      return records.flatMap((record) => record.targets);
    },
  };
}

function Harness({
  host,
  kind = "direct",
  src = "/api/proxy/v.mp4",
  isMiniOwned,
  getVisibilityTarget,
}: {
  host: EntryVideoHost | null;
  kind?: VideoSourceKind;
  src?: string;
  isMiniOwned?: () => boolean;
  getVisibilityTarget?: () => HTMLElement | null;
}) {
  const containerRef = useRef<HTMLDivElement | null>(null);
  useEmbeddedVideoHost({
    host,
    kind,
    src,
    containerRef,
    isMiniOwned,
    getVisibilityTarget,
  });
  return (
    <div ref={containerRef}>
      <video src={src} />
    </div>
  );
}

/** 同视图两条内嵌视频：各自挂独立宿主 ref，验证会话互不顶掉。 */
/** 模拟舞台模式：播放器容器与宿主槽位是两个节点（浮起时容器会被搬进小窗，槽位留在原位）。 */
function StageLikeHarness({
  host,
  isMiniOwned,
}: {
  host: EntryVideoHost | null;
  isMiniOwned: () => boolean;
}) {
  const containerRef = useRef<HTMLDivElement | null>(null);
  const hostSlotRef = useRef<HTMLDivElement | null>(null);
  const getVisibilityTarget = useCallback(
    () => hostSlotRef.current,
    [],
  );
  useEmbeddedVideoHost({
    host,
    kind: "direct",
    src: "/api/v.mp4",
    containerRef,
    isMiniOwned,
    getVisibilityTarget,
  });
  return (
    <div>
      <div ref={hostSlotRef} data-testid="host-slot" />
      <div ref={containerRef}>
        <video src="/api/v.mp4" />
      </div>
    </div>
  );
}

function TwoHosts({
  aHost,
  bHost,
}: {
  aHost: EntryVideoHost | null;
  bHost: EntryVideoHost | null;
}) {
  const aRef = useRef<HTMLDivElement | null>(null);
  const bRef = useRef<HTMLDivElement | null>(null);
  useEmbeddedVideoHost({
    host: aHost,
    kind: "direct",
    src: "/api/a.mp4",
    containerRef: aRef,
  });
  useEmbeddedVideoHost({
    host: bHost,
    kind: "direct",
    src: "/api/b.mp4",
    containerRef: bRef,
  });
  return (
    <div>
      <div ref={aRef}>
        <video src="/api/a.mp4" />
      </div>
      <div ref={bRef}>
        <video src="/api/b.mp4" />
      </div>
    </div>
  );
}

/** StrictMode 包裹的宿主 harness：复现 dev 下挂载 effect → cleanup → 再挂载的双挂载链路。 */
function StrictModeHostHarness({ host }: { host: EntryVideoHost }) {
  const containerRef = useRef<HTMLDivElement | null>(null);
  useEmbeddedVideoHost({
    host,
    kind: "direct",
    src: "/api/v.mp4",
    containerRef,
  });
  return (
    <div ref={containerRef}>
      <video src="/api/v.mp4" />
    </div>
  );
}

/** 容器节点晚到：先渲染空节点，下一帧再挂上真实容器，验证 IO 出现后重挂。 */
function LateNodeHarness({ host }: { host: EntryVideoHost | null }) {
  const containerRef = useRef<HTMLDivElement | null>(null);
  const [show, setShow] = useState(false);
  useEmbeddedVideoHost({ host, kind: "direct", src: "/api/v.mp4", containerRef });
  useEffect(() => {
    const timer = setTimeout(() => setShow(true), 0);
    return () => clearTimeout(timer);
  }, []);
  return show ? (
    <div ref={containerRef}>
      <video src="/api/v.mp4" />
    </div>
  ) : (
    <div />
  );
}

describe("useEmbeddedVideoHost 内嵌视频小窗接入", () => {
  beforeEach(() => {
    useVideoPlayerStore.getState().close();
  });

  afterEach(() => {
    cleanup();
    vi.unstubAllGlobals();
    vi.restoreAllMocks();
  });

  it("无宿主上下文时不登记会话", () => {
    stubIntersectionObserver();
    render(<Harness host={null} />);
    expect(useVideoPlayerStore.getState().session).toBeNull();
  });

  it("宿主挂载时登记内嵌会话并按当前路由补返回地址", () => {
    stubIntersectionObserver();
    render(<Harness host={makeHost()} />);
    const state = useVideoPlayerStore.getState();
    expect(state.session?.entryId).toBe("e-host-1");
    expect(state.detailOpen).toBe(false);
    expect(state.floating).toBe(false);
    expect(state.session?.returnHref).toContain("/all/e-host-1");
  });

  it("未手动点播 / 未在播：滚出视口不升起小窗，会话保留", () => {
    const io = stubIntersectionObserver();
    render(<Harness host={makeHost()} />);

    // 自动续播上报在播，但没有 markManual
    useVideoPlayerStore.getState().reportPlay();
    act(() => io.trigger(false));

    const state = useVideoPlayerStore.getState();
    expect(state.floating).toBe(false);
    expect(state.session?.entryId).toBe("e-host-1");
  });

  it("手动点播且在播：滚出视口升起小窗并记录进度", () => {
    const io = stubIntersectionObserver();
    render(<Harness host={makeHost()} />);

    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportTimeUpdate(18.4, 120);
    act(() => io.trigger(false));

    const state = useVideoPlayerStore.getState();
    expect(state.floating).toBe(true);
    expect(state.session?.entryId).toBe("e-host-1");
    expect(state.session?.resumeAt).toBeCloseTo(18.4);
  });

  it("浮起后宿主滚回可见（≥50%）自动交回宿主，不到一半相交不交回", () => {
    const io = stubIntersectionObserver();
    render(<Harness host={makeHost()} />);
    expect(io.lastOptions().threshold).toEqual([0, 0.5]);

    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportTimeUpdate(18.4, 120);
    act(() => io.trigger(false));
    expect(useVideoPlayerStore.getState().floating).toBe(true);

    // 刚露头 / 不到一半可见：不能把小窗提前收回，否则会归位到半屏外
    act(() => io.trigger(true, 0.49));
    expect(useVideoPlayerStore.getState().floating).toBe(true);

    // 滚回一半以上：自动交回，会话与播放进度保留
    act(() => io.trigger(true, 0.5));
    const state = useVideoPlayerStore.getState();
    expect(state.floating).toBe(false);
    expect(state.session?.entryId).toBe("e-host-1");
    expect(state.session?.resumeAt).toBeCloseTo(18.4);

    // 归位后不来回打架；再次滚出仍能升起小窗
    act(() => io.trigger(true, 1));
    expect(useVideoPlayerStore.getState().floating).toBe(false);
    act(() => io.trigger(false));
    expect(useVideoPlayerStore.getState().floating).toBe(true);
  });

  it("舞台模式观察稳定的宿主槽位而非播放器容器；仅小窗持有槽位才自动交回", () => {
    const io = stubIntersectionObserver();
    let ownsMini = false;
    render(
      <StageLikeHarness host={makeHost()} isMiniOwned={() => ownsMini} />,
    );
    const hostSlot = document.querySelector('[data-testid="host-slot"]');
    const video = document.querySelector("video") as HTMLVideoElement;
    expect(hostSlot).not.toBeNull();
    // 观察目标是宿主槽位，不是会被搬进小窗的容器/视频节点
    expect(io.observedTargets()).toEqual([hostSlot]);

    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    act(() => io.trigger(false));
    expect(useVideoPlayerStore.getState().floating).toBe(true);

    // 宿主槽位回到可见，但小窗当前不由本槽位持有（同条目别的实例在放）→ 不抢回
    act(() => io.trigger(true, 1));
    expect(useVideoPlayerStore.getState().floating).toBe(true);

    // 切成本槽位持有小窗（舞台 ownerKind === "mini"）：滚回可见自动归位
    ownsMini = true;
    act(() => io.triggerTarget(hostSlot!, true, 1));
    expect(useVideoPlayerStore.getState().floating).toBe(false);
    expect(useVideoPlayerStore.getState().session?.entryId).toBe("e-host-1");
    // 播放器容器本身始终留在小窗侧，不参与自动归位触发
    act(() => io.triggerTarget(video, true, 1));
    expect(useVideoPlayerStore.getState().floating).toBe(false);
  });

  it("别的条目浮起时，本条目宿主可见不会把小窗交回", () => {
    const io = stubIntersectionObserver();
    const aHost = makeHost({ entry: makeEntry({ id: "host-a" }) });
    const bHost = makeHost({ entry: makeEntry({ id: "host-b" }) });
    const { rerender } = render(<TwoHosts aHost={aHost} bHost={null} />);
    act(() => {
      useVideoPlayerStore.getState().markManual("host-a");
      useVideoPlayerStore.getState().reportPlay("host-a");
    });
    rerender(<TwoHosts aHost={aHost} bHost={bHost} />);
    const hosts = io.observedTargets();
    expect(hosts).toHaveLength(2);

    act(() => io.triggerTarget(hosts[0]!, false));
    expect(useVideoPlayerStore.getState().floating).toBe(true);

    // 只有 B 的宿主可见：B 不是浮起会话，不得把 A 的小窗关掉
    act(() => io.triggerTarget(hosts[1]!, true, 1));
    expect(useVideoPlayerStore.getState().floating).toBe(true);
    expect(useVideoPlayerStore.getState().session?.entryId).toBe("host-a");

    // A 自己的宿主回到可见才交回
    act(() => io.triggerTarget(hosts[0]!, true, 1));
    expect(useVideoPlayerStore.getState().floating).toBe(false);
    expect(useVideoPlayerStore.getState().session?.entryId).toBe("host-a");
  });

  it("iframe 源即使手动在播：滚出视口也不接管", () => {
    const io = stubIntersectionObserver();
    render(<Harness host={makeHost()} kind="iframe" />);
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    act(() => io.trigger(false));

    expect(useVideoPlayerStore.getState().floating).toBe(false);
  });

  it("小窗接管本条目时暂停内嵌播放器，避免双声", () => {
    const io = stubIntersectionObserver();
    const pauseSpy = vi.spyOn(HTMLMediaElement.prototype, "pause");
    render(<Harness host={makeHost()} />);
    const video = document.querySelector("video") as HTMLVideoElement;
    Object.defineProperty(video, "paused", {
      configurable: true,
      get: () => false,
    });

    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    act(() => io.trigger(false));

    expect(useVideoPlayerStore.getState().floating).toBe(true);
    expect(pauseSpy).toHaveBeenCalled();
  });

  it("卸载符合口径的在播会话：升起小窗；卸载未手动点播的会话：清空", async () => {
    stubIntersectionObserver();
    const { unmount } = render(<Harness host={makeHost()} />);
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportTimeUpdate(10, 120);

    act(() => unmount());
    let state = useVideoPlayerStore.getState();
    expect(state.floating).toBe(true);

    // 未手动点播：卸载清空
    useVideoPlayerStore.getState().close();
    const second = render(<Harness host={makeHost()} />);
    useVideoPlayerStore.getState().reportPlay();
    act(() => second.unmount());
    await flushPendingVideoClear();
    state = useVideoPlayerStore.getState();
    expect(state.floating).toBe(false);
    expect(state.session).toBeNull();
  });

  it("同视图两条视频：B 挂载不顶 A；A 滚出后小窗跟 A 且暂停 A（不双声、不跟错条目）", () => {
    const io = stubIntersectionObserver();
    const pauseSpy = vi.spyOn(HTMLMediaElement.prototype, "pause");
    const aHost = makeHost({ entry: makeEntry({ id: "host-a" }) });
    const bHost = makeHost({ entry: makeEntry({ id: "host-b" }) });

    const { rerender, container } = render(
      <TwoHosts aHost={aHost} bHost={null} />,
    );
    const videoA = container.querySelector("video") as HTMLVideoElement;
    Object.defineProperty(videoA, "paused", {
      configurable: true,
      get: () => false,
    });

    // A 手动点播并在播
    act(() => {
      useVideoPlayerStore.getState().markManual("host-a");
      useVideoPlayerStore.getState().reportPlay("host-a");
    });

    // 挂载第二条视频 B：不得顶掉 A 的会话 / manual / playing
    rerender(<TwoHosts aHost={aHost} bHost={bHost} />);
    let state = useVideoPlayerStore.getState();
    expect(state.session?.entryId).toBe("host-a");
    expect(state.manual).toBe(true);
    expect(state.playing).toBe(true);
    expect(state.floating).toBe(false);

    // A 滚出可视范围：小窗接管 A，而不是 B
    act(() => io.trigger(false));
    state = useVideoPlayerStore.getState();
    expect(state.floating).toBe(true);
    expect(state.session?.entryId).toBe("host-a");
    // 小窗接管时暂停内嵌 A，避免双声
    expect(pauseSpy).toHaveBeenCalled();
  });

  it("被活跃会话挡住的条目滚出视口：本地在播 video 被兜底暂停（不屏外续播）", () => {
    const io = stubIntersectionObserver();
    const aHost = makeHost({ entry: makeEntry({ id: "host-a" }) });
    const bHost = makeHost({ entry: makeEntry({ id: "host-b" }) });
    const { container, rerender } = render(
      <TwoHosts aHost={aHost} bHost={null} />,
    );
    act(() => {
      useVideoPlayerStore.getState().markManual("host-a");
      useVideoPlayerStore.getState().reportPlay("host-a");
    });

    rerender(<TwoHosts aHost={aHost} bHost={bHost} />);
    // B 被活跃 A 挡住：会话归属 A，B 本地事件不写入 store
    expect(useVideoPlayerStore.getState().session?.entryId).toBe("host-a");

    const videos = container.querySelectorAll("video");
    expect(videos).toHaveLength(2);
    const bVideo = videos[1] as HTMLVideoElement;
    const pauseOnB = vi.spyOn(bVideo, "pause");
    // jsdom 默认 paused=true：模拟 B 本地起播后的在播态
    Object.defineProperty(bVideo, "paused", {
      configurable: true,
      get: () => false,
    });

    // B 本地起播（非归属，store 不在播计数不增加）
    act(() => bVideo.dispatchEvent(new Event("play")));
    expect(useVideoPlayerStore.getState().playing).toBe(true);

    // B 滚出视口：兜底暂停 B 本地 video
    act(() => io.trigger(false));
    expect(pauseOnB).toHaveBeenCalled();
  });

  it("同条目浮起小窗滚出视口：内嵌本地 video 被兜底暂停（不屏外续播）", () => {
    const io = stubIntersectionObserver();
    render(<Harness host={makeHost()} />);

    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportTimeUpdate(18.4, 120);
    act(() => io.trigger(false));
    expect(useVideoPlayerStore.getState().floating).toBe(true);

    // 同条目小窗浮起接管：模拟内嵌本地在播，再滚出视口也要兜底暂停内嵌
    const video = document.querySelector("video") as HTMLVideoElement;
    expect(video).not.toBeNull();
    const pauseOnVideo = vi.spyOn(video, "pause");
    Object.defineProperty(video, "paused", {
      configurable: true,
      get: () => false,
    });

    act(() => io.trigger(false));
    expect(pauseOnVideo).toHaveBeenCalled();
  });

  it.each([
    { view: "article" as const, label: "文章" },
    { view: "social" as const, label: "社交" },
  ])("StrictMode 双挂载（$label 宿主）：重挂期间保留 manual，离开详情可再次浮起", ({ view }) => {
    stubIntersectionObserver();
    useVideoPlayerStore.getState().close();
    const entry = makeEntry({ id: `e-strict-${view}` });
    const host: EntryVideoHost = { entry, feed: null, view, detail: true };
    const session = {
      entryId: entry.id,
      feedId: entry.feedId,
      title: entry.title ?? "",
      feedTitle: "",
      kind: "direct" as const,
      src: "/api/v.mp4",
      resumeAt: 0,
    };

    // 小窗接管态（手动点播在播）
    useVideoPlayerStore.getState().attachEmbed(session, view);
    useVideoPlayerStore.getState().markManual(entry.id);
    useVideoPlayerStore.getState().reportPlay(entry.id);
    useVideoPlayerStore.getState().reportTimeUpdate(15, 120, entry.id);
    useVideoPlayerStore.getState().detachEmbed(entry.id);
    expect(useVideoPlayerStore.getState().floating).toBe(true);

    // 点回详情宿主：StrictMode 挂载 → cleanup detachEmbed → 再挂载 attachEmbed
    const { unmount } = render(
      <StrictMode>
        <StrictModeHostHarness host={host} />
      </StrictMode>,
    );

    // 瞬态 detach 不能清掉 session / manual；重挂后仍归属本条、详情打开、不在浮起态
    const state = useVideoPlayerStore.getState();
    expect(state.session?.entryId).toBe(entry.id);
    expect(state.manual).toBe(true);
    expect(state.detailOpen).toBe(true);
    expect(state.floating).toBe(false);

    // 续播起播后离开详情：再次浮起小窗
    useVideoPlayerStore.getState().reportPlay(entry.id);
    act(() => unmount());
    expect(useVideoPlayerStore.getState().floating).toBe(true);
  });

  it("祖先被标 aria-hidden / inert：本条目可见且未浮起时不误暂停本地视频（装饰性隐藏兜底）", async () => {
    stubIntersectionObserver();
    render(<Harness host={makeHost()} />);

    const video = document.querySelector("video") as HTMLVideoElement;
    expect(video).not.toBeNull();
    const pauseOnVideo = vi.spyOn(video, "pause");
    Object.defineProperty(video, "paused", {
      configurable: true,
      get: () => false,
    });

    act(() => document.body.setAttribute("aria-hidden", "true"));
    // MutationObserver 回调异步投递，等一个微任务 / 定时器窗口
    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 0));
    });
    // 归属自身且未浮起：本地视频就是当前活跃实例，装饰性 aria-hidden 不得误暂停
    expect(pauseOnVideo).not.toHaveBeenCalled();

    act(() => document.body.removeAttribute("aria-hidden"));
  });

  it("祖先被标 aria-hidden / inert：被异条目活跃会话挡住（非归属）的本地 video 被兜底暂停", async () => {
    stubIntersectionObserver();
    const aHost = makeHost({ entry: makeEntry({ id: "host-a" }) });
    const bHost = makeHost({ entry: makeEntry({ id: "host-b" }) });
    const { container, rerender } = render(
      <TwoHosts aHost={aHost} bHost={null} />,
    );
    act(() => {
      useVideoPlayerStore.getState().markManual("host-a");
      useVideoPlayerStore.getState().reportPlay("host-a");
    });

    rerender(<TwoHosts aHost={aHost} bHost={bHost} />);
    expect(useVideoPlayerStore.getState().session?.entryId).toBe("host-a");

    const videos = container.querySelectorAll("video");
    expect(videos).toHaveLength(2);
    const bVideo = videos[1] as HTMLVideoElement;
    const pauseOnB = vi.spyOn(bVideo, "pause");
    Object.defineProperty(bVideo, "paused", {
      configurable: true,
      get: () => false,
    });

    act(() => document.body.setAttribute("aria-hidden", "true"));
    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 0));
    });
    expect(pauseOnB).toHaveBeenCalled();

    act(() => document.body.removeAttribute("aria-hidden"));
  });

  it("祖先被标 aria-hidden / inert：同条目小窗浮起接管时本地 video 被兜底暂停", async () => {
    stubIntersectionObserver();
    render(<Harness host={makeHost()} />);

    act(() => {
      useVideoPlayerStore.getState().markManual();
      useVideoPlayerStore.getState().reportPlay();
      useVideoPlayerStore.getState().reportTimeUpdate(18.4, 120);
      useVideoPlayerStore.getState().detachEmbed("e-host-1");
    });
    expect(useVideoPlayerStore.getState().floating).toBe(true);

    const video = document.querySelector("video") as HTMLVideoElement;
    expect(video).not.toBeNull();
    const pauseOnVideo = vi.spyOn(video, "pause");
    Object.defineProperty(video, "paused", {
      configurable: true,
      get: () => false,
    });

    act(() => document.body.setAttribute("aria-hidden", "true"));
    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 0));
    });
    expect(pauseOnVideo).toHaveBeenCalled();

    act(() => document.body.removeAttribute("aria-hidden"));
  });

  it("IntersectionObserver root 绑定最近可滚动祖先；找不到时回退视口（null）", () => {
    // 面板内滚动容器：祖先 overflow-y: auto，IO root 应为该容器
    const io = stubIntersectionObserver();
    const scrollable = document.createElement("div");
    scrollable.style.overflowY = "auto";
    document.body.appendChild(scrollable);
    render(<Harness host={makeHost()} />, { container: scrollable });
    expect(io.lastRoot()).toBe(scrollable);
    cleanup();
    scrollable.remove();

    // 无可滚动祖先：root 回退 null（视口）
    const io2 = stubIntersectionObserver();
    render(<Harness host={makeHost()} />);
    expect(io2.lastRoot()).toBeNull();
  });

  it("S1：A 空闲挂载后 B 挂载替换；点播 B 滚出 → 小窗跟 B、暂停 B 无双声", () => {
    const io = stubIntersectionObserver();
    const pauseSpy = vi.spyOn(HTMLMediaElement.prototype, "pause");
    const aHost = makeHost({ entry: makeEntry({ id: "host-a" }) });
    const bHost = makeHost({ entry: makeEntry({ id: "host-b" }) });
    const { rerender } = render(<TwoHosts aHost={aHost} bHost={null} />);
    // A 未点播、未在播：空闲会话
    expect(useVideoPlayerStore.getState().session?.entryId).toBe("host-a");

    // B 挂载：空闲 A 被替换
    rerender(<TwoHosts aHost={aHost} bHost={bHost} />);
    expect(useVideoPlayerStore.getState().session?.entryId).toBe("host-b");

    // 点播 B
    const videoB = document.querySelectorAll("video")[1] as HTMLVideoElement;
    Object.defineProperty(videoB, "paused", {
      configurable: true,
      get: () => false,
    });
    act(() => {
      useVideoPlayerStore.getState().markManual("host-b");
      useVideoPlayerStore.getState().reportPlay("host-b");
      useVideoPlayerStore.getState().reportTimeUpdate(12, 120, "host-b");
    });
    act(() => io.trigger(false));

    const state = useVideoPlayerStore.getState();
    expect(state.floating).toBe(true);
    expect(state.session?.entryId).toBe("host-b");
    expect(state.session?.resumeAt).toBeCloseTo(12);
    // 小窗接管时暂停内嵌 B，避免双声
    expect(pauseSpy).toHaveBeenCalled();
  });

  it("S2：A 活跃占用期间 B 不登记；A 会话释放后 B 补登记接管", () => {
    const io = stubIntersectionObserver();
    const aHost = makeHost({ entry: makeEntry({ id: "host-a" }) });
    const bHost = makeHost({ entry: makeEntry({ id: "host-b" }) });
    const { rerender } = render(<TwoHosts aHost={aHost} bHost={null} />);
    act(() => {
      useVideoPlayerStore.getState().markManual("host-a");
      useVideoPlayerStore.getState().reportPlay("host-a");
    });

    // B 挂载：活跃 A 顶不掉，B 未登记
    rerender(<TwoHosts aHost={aHost} bHost={bHost} />);
    expect(useVideoPlayerStore.getState().session?.entryId).toBe("host-a");

    // A 小窗关闭 / 会话清空 → B 的重试登记生效
    act(() => useVideoPlayerStore.getState().close());
    expect(useVideoPlayerStore.getState().session?.entryId).toBe("host-b");
    void io;
  });

  it("同批挂载 / 释放：被挡住的条目在会话释放后经微任务兜底补登记", async () => {
    stubIntersectionObserver();
    const aHost = makeHost({ entry: makeEntry({ id: "race-a" }) });
    const bHost = makeHost({ entry: makeEntry({ id: "race-b" }) });

    // A 活跃占用
    const { rerender } = render(<TwoHosts aHost={aHost} bHost={null} />);
    act(() => {
      useVideoPlayerStore.getState().markManual("race-a");
      useVideoPlayerStore.getState().reportPlay("race-a");
    });

    // B 挂载（同批 A 释放）：挂载当次仍被 A 挡住
    rerender(<TwoHosts aHost={aHost} bHost={bHost} />);
    expect(useVideoPlayerStore.getState().session?.entryId).toBe("race-a");

    // A 卸载释放会话：B 的订阅 / 微任务兜底重试登记生效
    act(() => useVideoPlayerStore.getState().close());
    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 10));
    });
    expect(useVideoPlayerStore.getState().session?.entryId).toBe("race-b");
  });

  it("N3：容器节点晚到时 IO 在节点出现后重挂观察", async () => {
    const io = stubIntersectionObserver();
    render(<LateNodeHarness host={makeHost()} />);
    // 节点尚未挂载：IO 未观察任何目标
    expect(io.observedTargets()).toHaveLength(0);

    await act(async () => {
      await new Promise((resolve) => setTimeout(resolve, 10));
    });
    expect(io.observedTargets()).toHaveLength(1);
  });

  it("N4：列表 Context 提供的滚动根优先于 walk-up 祖先兜底", () => {
    const io = stubIntersectionObserver();
    const scrollable = document.createElement("div");
    scrollable.style.overflowY = "auto";
    const providedRoot = document.createElement("div");
    scrollable.appendChild(providedRoot);
    document.body.appendChild(scrollable);

    render(
      <VideoScrollRootContext.Provider
        value={{ getIntersectionRoot: () => providedRoot }}
      >
        <Harness host={makeHost()} />
      </VideoScrollRootContext.Provider>,
      { container: scrollable },
    );
    // 真实滚动容器由 Context 给出，不走 walk-up 找到的 scrollable
    expect(io.lastRoot()).toBe(providedRoot);
    cleanup();
    scrollable.remove();
  });
});
