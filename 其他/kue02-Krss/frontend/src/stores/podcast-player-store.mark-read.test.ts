import { beforeEach, describe, expect, it, vi } from "vitest";
import { queryClient } from "@/lib/queryClient";

const apiMocks = vi.hoisted(() => ({
  updateEntryReadStatus: vi.fn().mockResolvedValue(undefined),
  savePodcastProgress: vi.fn().mockResolvedValue(undefined),
  getPodcastProgress: vi.fn().mockResolvedValue({ progress: {} }),
  markEntryReadComplete: vi.fn().mockResolvedValue(undefined),
}));

const settingsMock = vi.hoisted(() => ({
  getUISettings: vi.fn(() => ({ podcastMarkReadOnFinish: true })),
}));

vi.mock("@/api", () => ({
  updateEntryReadStatus: apiMocks.updateEntryReadStatus,
  savePodcastProgress: apiMocks.savePodcastProgress,
  getPodcastProgress: apiMocks.getPodcastProgress,
  markEntryReadComplete: apiMocks.markEntryReadComplete,
}));

vi.mock("@/hooks/useUISettings", () => ({
  getUISettings: settingsMock.getUISettings,
}));

class FakeAudio {
  static instances: FakeAudio[] = [];
  listeners = new Map<string, Set<() => void>>();
  preload = "";
  src = "";
  muted = false;
  volume = 1;
  playbackRate = 1;
  duration = 60;
  currentTime = 0;
  paused = true;
  ended = false;
  constructor() {
    FakeAudio.instances.push(this);
  }
  addEventListener(type: string, listener: () => void) {
    const set = this.listeners.get(type) ?? new Set();
    set.add(listener);
    this.listeners.set(type, set);
  }
  removeEventListener(type: string, listener: () => void) {
    this.listeners.get(type)?.delete(listener);
  }
  load() {}
  play() {
    this.paused = false;
    return Promise.resolve();
  }
  pause() {
    this.paused = true;
  }
  emit(type: string) {
    for (const listener of this.listeners.get(type) ?? []) listener();
  }
}

import {
  usePodcastPlayerStore,
  type PodcastTrack,
} from "./podcast-player-store";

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

describe("播客播完自动标已读", () => {
  beforeEach(() => {
    vi.stubGlobal("Audio", FakeAudio);
    localStorage.clear();
    apiMocks.updateEntryReadStatus.mockClear();
    settingsMock.getUISettings.mockReturnValue({ podcastMarkReadOnFinish: true });
    usePodcastPlayerStore.setState({
      track: track("ep-read"),
      autoPlayMode: "off",
      queue: [],
      contextTracks: [],
      playing: true,
    });
    usePodcastPlayerStore.getState().init();
  });

  it("默认开启：ended 时把当前集标为已读，并失效推荐计数缓存（issue #19）", () => {
    const invalidateSpy = vi.spyOn(queryClient, "invalidateQueries");
    FakeAudio.instances[0]!.emit("ended");
    expect(apiMocks.updateEntryReadStatus).toHaveBeenCalledWith("ep-read", true);
    expect(invalidateSpy).toHaveBeenCalledWith({ queryKey: ["unreadCounts"] });
    expect(invalidateSpy).toHaveBeenCalledWith({
      queryKey: ["entries", "count"],
    });
    invalidateSpy.mockRestore();
  });

  it("关闭设置：ended 时不标已读", () => {
    settingsMock.getUISettings.mockReturnValue({
      podcastMarkReadOnFinish: false,
    });
    usePodcastPlayerStore.setState({
      track: track("ep-keep-unread"),
      playing: true,
    });
    FakeAudio.instances[0]!.emit("ended");
    expect(apiMocks.updateEntryReadStatus).not.toHaveBeenCalled();
  });
});