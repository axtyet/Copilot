import { describe, expect, it } from "vitest";
import {
  isPodcastCompleted,
  pickAdjacentPodcastTrack,
  pickNextPodcastTrack,
  usePodcastPlayerStore,
  type PodcastTrack,
} from "./podcast-player-store";

describe("isPodcastCompleted", () => {
  it("未开始时不算听完", () => {
    expect(isPodcastCompleted(0, 1800)).toBe(false);
    expect(isPodcastCompleted(0, 0)).toBe(false);
  });

  it("距结尾不足 5 秒或超过 98% 算听完", () => {
    expect(isPodcastCompleted(1796, 1800)).toBe(true);
    expect(isPodcastCompleted(1765, 1800)).toBe(true);
    expect(isPodcastCompleted(1760, 1800)).toBe(false);
  });

  it("时长非法时不算听完", () => {
    expect(isPodcastCompleted(10, Number.NaN)).toBe(false);
    expect(isPodcastCompleted(10, -1)).toBe(false);
  });
});

function track(entryId: string): PodcastTrack {
  return {
    entryId,
    feedId: "feed-1",
    title: `Episode ${entryId}`,
    feedTitle: "Show",
    audioUrl: `/api/audio/${entryId}`,
    duration: 60,
  };
}

describe("pickNextPodcastTrack", () => {
  const context = [track("a"), track("b"), track("c")];

  it("关闭时不续播", () => {
    expect(
      pickNextPodcastTrack({
        mode: "off",
        currentId: "a",
        queue: [track("q")],
        contextTracks: context,
      }),
    ).toBeNull();
  });

  it("顺序模式取当前列表的下一集，最后一集不续播", () => {
    const next = pickNextPodcastTrack({
      mode: "sequential",
      currentId: "a",
      queue: [],
      contextTracks: context,
    });
    expect(next?.track.entryId).toBe("b");
    expect(next?.source).toBe("context");
    expect(
      pickNextPodcastTrack({
        mode: "sequential",
        currentId: "c",
        queue: [],
        contextTracks: context,
      }),
    ).toBeNull();
  });

  it("顺序模式当前集不在列表里时不瞎猜", () => {
    expect(
      pickNextPodcastTrack({
        mode: "sequential",
        currentId: "x",
        queue: [],
        contextTracks: context,
      }),
    ).toBeNull();
  });

  it("随机模式排除当前集，且优先挑没听完的", () => {
    const next = pickNextPodcastTrack({
      mode: "random",
      currentId: "a",
      queue: [],
      contextTracks: context,
      isCompleted: (item) => item.entryId === "b",
      random: () => 0,
    });
    expect(next?.track.entryId).toBe("c");
    const any = pickNextPodcastTrack({
      mode: "random",
      currentId: "a",
      queue: [track("q")],
      contextTracks: context,
      isCompleted: () => true,
      random: () => 0.99,
    });
    expect(any?.track.entryId).toBe("c");
  });

  it("队列模式按队列顺序取第一集并跳过当前集", () => {
    const next = pickNextPodcastTrack({
      mode: "queue",
      currentId: "a",
      queue: [track("a"), track("q1"), track("q2")],
      contextTracks: context,
    });
    expect(next?.track.entryId).toBe("q1");
    expect(next?.source).toBe("queue");
    expect(
      pickNextPodcastTrack({
        mode: "queue",
        currentId: "a",
        queue: [track("a")],
        contextTracks: context,
      }),
    ).toBeNull();
  });
});

describe("pickAdjacentPodcastTrack", () => {
  const context = [track("a"), track("b"), track("c")];

  it("按列表顺序取上一集 / 下一集，边界返回 null", () => {
    expect(
      pickAdjacentPodcastTrack({
        direction: -1,
        currentId: "b",
        contextTracks: context,
      })?.entryId,
    ).toBe("a");
    expect(
      pickAdjacentPodcastTrack({
        direction: 1,
        currentId: "b",
        contextTracks: context,
      })?.entryId,
    ).toBe("c");
    expect(
      pickAdjacentPodcastTrack({
        direction: -1,
        currentId: "a",
        contextTracks: context,
      }),
    ).toBeNull();
    expect(
      pickAdjacentPodcastTrack({
        direction: 1,
        currentId: "c",
        contextTracks: context,
      }),
    ).toBeNull();
  });

  it("当前集不在上下文或没有当前集时不瞎猜", () => {
    expect(
      pickAdjacentPodcastTrack({
        direction: 1,
        currentId: "x",
        contextTracks: context,
      }),
    ).toBeNull();
    expect(
      pickAdjacentPodcastTrack({
        direction: 1,
        currentId: null,
        contextTracks: context,
      }),
    ).toBeNull();
  });
});

describe("定位请求", () => {
  it("requestLocateCurrent 递增序号，供列表滚动定位", () => {
    usePodcastPlayerStore.setState({ locateRequestSeq: 0 });
    usePodcastPlayerStore.getState().requestLocateCurrent();
    expect(usePodcastPlayerStore.getState().locateRequestSeq).toBe(1);
    usePodcastPlayerStore.getState().requestLocateCurrent();
    expect(usePodcastPlayerStore.getState().locateRequestSeq).toBe(2);
  });
});

describe("播放队列操作", () => {
  it("上移 / 下移 / 移出 / 清空", () => {
    const state = usePodcastPlayerStore.getState();
    usePodcastPlayerStore.setState({
      queue: [track("a"), track("b"), track("c")],
    });
    state.moveQueueItem("b", -1);
    expect(usePodcastPlayerStore.getState().queue.map((q) => q.entryId)).toEqual([
      "b",
      "a",
      "c",
    ]);
    state.moveQueueItem("c", 1);
    expect(usePodcastPlayerStore.getState().queue.map((q) => q.entryId)).toEqual([
      "b",
      "a",
      "c",
    ]);
    state.moveQueueItem("b", 1);
    expect(usePodcastPlayerStore.getState().queue.map((q) => q.entryId)).toEqual([
      "a",
      "b",
      "c",
    ]);
    state.removeFromQueue("b");
    expect(usePodcastPlayerStore.getState().queue.map((q) => q.entryId)).toEqual([
      "a",
      "c",
    ]);
    state.clearQueue();
    expect(usePodcastPlayerStore.getState().queue).toEqual([]);
  });
});

describe("静音与音量", () => {
  it("toggleMute 切换并持久化", () => {
    localStorage.removeItem("krss.podcast.muted");
    usePodcastPlayerStore.setState({ muted: false, volume: 1 });
    usePodcastPlayerStore.getState().toggleMute();
    expect(usePodcastPlayerStore.getState().muted).toBe(true);
    expect(localStorage.getItem("krss.podcast.muted")).toBe("1");
    usePodcastPlayerStore.getState().toggleMute();
    expect(usePodcastPlayerStore.getState().muted).toBe(false);
    expect(localStorage.getItem("krss.podcast.muted")).toBeNull();
  });

  it("setVolume 手动设置并持久化，调大音量会取消静音", () => {
    localStorage.removeItem("krss.podcast.muted");
    localStorage.removeItem("krss.podcast.volume");
    usePodcastPlayerStore.setState({ muted: false, volume: 1 });
    usePodcastPlayerStore.getState().setVolume(0.35);
    expect(usePodcastPlayerStore.getState().volume).toBeCloseTo(0.35);
    expect(localStorage.getItem("krss.podcast.volume")).toBe("0.35");

    usePodcastPlayerStore.getState().toggleMute();
    expect(usePodcastPlayerStore.getState().muted).toBe(true);
    usePodcastPlayerStore.getState().setVolume(0.6);
    expect(usePodcastPlayerStore.getState().muted).toBe(false);
    expect(usePodcastPlayerStore.getState().volume).toBeCloseTo(0.6);
    expect(localStorage.getItem("krss.podcast.muted")).toBeNull();
  });

  it("音量为 0 时取消静音回到 100%", () => {
    localStorage.removeItem("krss.podcast.muted");
    localStorage.removeItem("krss.podcast.volume");
    usePodcastPlayerStore.setState({ muted: false, volume: 0 });
    usePodcastPlayerStore.getState().toggleMute();
    expect(usePodcastPlayerStore.getState().muted).toBe(true);
    usePodcastPlayerStore.getState().toggleMute();
    expect(usePodcastPlayerStore.getState().muted).toBe(false);
    expect(usePodcastPlayerStore.getState().volume).toBe(1);
    expect(localStorage.getItem("krss.podcast.volume")).toBeNull();
  });
});
