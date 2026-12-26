import { beforeEach, describe, expect, it, vi } from "vitest";
import { queryClient } from "@/lib/queryClient";
import {
  buildVideoSession,
  isMiniSupportedKind,
  shouldFloatOnDetach,
  useVideoPlayerStore,
  type VideoSession,
} from "./video-player-store";
import type { Entry, Feed } from "@/types/api";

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

describe("纯函数：源类型判定", () => {
  it("直链、B 站渐进式与 DASH 支持小窗；iframe 不支持", () => {
    expect(isMiniSupportedKind("direct")).toBe(true);
    expect(isMiniSupportedKind("bili-progressive")).toBe(true);
    expect(isMiniSupportedKind("bili-dash")).toBe(true);
    expect(isMiniSupportedKind("iframe")).toBe(false);
  });

  it("只有手动点播 + 正在播放 + 源类型支持才在离开时升起小窗", () => {
    expect(
      shouldFloatOnDetach({ manual: true, playing: true, kind: "direct" }),
    ).toBe(true);
    // 未经手动点播（如自动续播）：不升起
    expect(
      shouldFloatOnDetach({ manual: false, playing: true, kind: "direct" }),
    ).toBe(false);
    // 手动暂停后离开 → 不升起
    expect(
      shouldFloatOnDetach({ manual: true, playing: false, kind: "direct" }),
    ).toBe(false);
    // DASH 现在也支持跟随；iframe 即使手动在播也不接管
    expect(
      shouldFloatOnDetach({ manual: true, playing: true, kind: "bili-dash" }),
    ).toBe(true);
    expect(
      shouldFloatOnDetach({ manual: true, playing: true, kind: "iframe" }),
    ).toBe(false);
  });
});

describe("视频小窗 store 状态机", () => {
  beforeEach(() => {
    useVideoPlayerStore.getState().close();
  });

  it("挂载新会话：详情打开、未升起小窗，返回续播位置 0", () => {
    const resumeAt = useVideoPlayerStore
      .getState()
      .attachDetail(makeSession(), "video");
    expect(resumeAt).toBe(0);
    const state = useVideoPlayerStore.getState();
    expect(state.detailOpen).toBe(true);
    expect(state.floating).toBe(false);
    expect(state.session?.entryId).toBe("e1");
  });

  it("手动点播后正在播放再离开：升起小窗并保留当前进度", () => {
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportTimeUpdate(12.5, 120);

    useVideoPlayerStore.getState().detachDetail();

    const state = useVideoPlayerStore.getState();
    expect(state.floating).toBe(true);
    expect(state.detailOpen).toBe(false);
    expect(state.session?.entryId).toBe("e1");
    expect(state.session?.resumeAt).toBeCloseTo(12.5);
    expect(state.currentTime).toBeCloseTo(12.5);
  });

  it("未经手动点播（自动续播）离开：不升起小窗并清空会话", () => {
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    // 自动续播上报在播，但没有 markManual
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportTimeUpdate(3, 120);

    useVideoPlayerStore.getState().detachDetail();

    const state = useVideoPlayerStore.getState();
    expect(state.floating).toBe(false);
    expect(state.session).toBeNull();
  });

  it("手动点播但已暂停再离开：不升起无播放的小窗", () => {
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportPause();

    useVideoPlayerStore.getState().detachDetail();

    expect(useVideoPlayerStore.getState().floating).toBe(false);
    expect(useVideoPlayerStore.getState().session).toBeNull();
  });

  it("iframe 源即使手动在播也不升起小窗；DASH 可以跟随", () => {
    // iframe：不升起
    useVideoPlayerStore.getState().close();
    useVideoPlayerStore
      .getState()
      .attachDetail(makeSession({ kind: "iframe" }), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().detachDetail();
    expect(useVideoPlayerStore.getState().floating).toBe(false);
    expect(useVideoPlayerStore.getState().session).toBeNull();

    // DASH：手动在播可以升起，并把 MPD 带到小窗会话
    useVideoPlayerStore.getState().close();
    useVideoPlayerStore
      .getState()
      .attachDetail(makeSession({ kind: "bili-dash", mpd: '<MPD/>' }), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().detachDetail();
    const dashState = useVideoPlayerStore.getState();
    expect(dashState.floating).toBe(true);
    expect(dashState.session?.mpd).toBe('<MPD/>');
  });

  it("手动点播后暂停、再手动播放：再次切走仍能升起小窗（手动标记不被暂停清掉）", () => {
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportTimeUpdate(4, 120);
    // 手动暂停
    useVideoPlayerStore.getState().reportPause();
    // 再点播放键恢复（无需重复 markManual，或用 pointerdown 再标一次也幂等）
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();

    useVideoPlayerStore.getState().detachDetail();

    const state = useVideoPlayerStore.getState();
    expect(state.floating).toBe(true);
    expect(state.session?.resumeAt).toBeCloseTo(4);
  });

  it("切清晰度自动续播不清手动标记：再次切走仍能升起小窗", () => {
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    // 切清晰度 reload：播放状态上报保持，manual 不被清
    useVideoPlayerStore.getState().reportPause();
    useVideoPlayerStore.getState().reportPlay();

    useVideoPlayerStore.getState().detachDetail();
    expect(useVideoPlayerStore.getState().floating).toBe(true);
  });

  it("小窗接管时打开另一条视频：旧会话被替换", () => {
    useVideoPlayerStore.getState().attachDetail(makeSession({ entryId: "e1" }), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().detachDetail();
    expect(useVideoPlayerStore.getState().floating).toBe(true);

    const resumeAt = useVideoPlayerStore
      .getState()
      .attachDetail(makeSession({ entryId: "e2" }), "video");
    expect(resumeAt).toBe(0);
    const state = useVideoPlayerStore.getState();
    expect(state.session?.entryId).toBe("e2");
    expect(state.floating).toBe(false);
    expect(state.detailOpen).toBe(true);
  });

  it("回到同一视频详情：小窗让位合并，返回记录的续播位置", () => {
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportTimeUpdate(20, 120);
    useVideoPlayerStore.getState().detachDetail();

    expect(useVideoPlayerStore.getState().floating).toBe(true);

    const resumeAt = useVideoPlayerStore
      .getState()
      .attachDetail(makeSession(), "video");
    expect(resumeAt).toBeCloseTo(20);
    const state = useVideoPlayerStore.getState();
    expect(state.floating).toBe(false);
    expect(state.detailOpen).toBe(true);
    // 合并瞬间不沿用旧 playing：自动续播被拦截也不误报在播
    expect(state.playing).toBe(false);
  });

  it("合并回详情后真实 onPlay 上报在播，再次切走仍能升起小窗", () => {
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportTimeUpdate(20, 120);
    useVideoPlayerStore.getState().detachDetail();
    expect(useVideoPlayerStore.getState().floating).toBe(true);

    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    // 详情播放器真实起播后才上报在播
    useVideoPlayerStore.getState().reportPlay();
    expect(useVideoPlayerStore.getState().playing).toBe(true);

    useVideoPlayerStore.getState().detachDetail();
    expect(useVideoPlayerStore.getState().floating).toBe(true);
  });

  it("reportVolume 记录静音态与音量；清空会话时复位为有声、满音量", () => {
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    useVideoPlayerStore.getState().reportVolume(true, 0.4);
    let state = useVideoPlayerStore.getState();
    expect(state.muted).toBe(true);
    expect(state.volume).toBeCloseTo(0.4);

    // 音量拖到 0（未静音）也如实保留，不能被归一成满音量。
    useVideoPlayerStore.getState().reportVolume(false, 0);
    state = useVideoPlayerStore.getState();
    expect(state.muted).toBe(false);
    expect(state.volume).toBe(0);

    useVideoPlayerStore.getState().close();
    state = useVideoPlayerStore.getState();
    expect(state.muted).toBe(false);
    expect(state.volume).toBe(1);
  });

  it("resumeFor 仅对同一正在接管的条目返回续播位置", () => {
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportTimeUpdate(15, 120);
    useVideoPlayerStore.getState().detachDetail();

    expect(useVideoPlayerStore.getState().resumeFor("e1")).toBeCloseTo(15);
    expect(useVideoPlayerStore.getState().resumeFor("e2")).toBeNull();

    // 合并回详情后不再提供续播位置
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    expect(useVideoPlayerStore.getState().resumeFor("e1")).toBeNull();
  });

  it("setSource / setDash / reportKind 回填媒体地址、MPD 与源类型", () => {
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    useVideoPlayerStore.getState().setSource("/api/video/e1?token=abc");
    expect(useVideoPlayerStore.getState().session?.src).toBe(
      "/api/video/e1?token=abc",
    );
    useVideoPlayerStore.getState().setDash("<MPD/>");
    expect(useVideoPlayerStore.getState().session?.mpd).toBe("<MPD/>");
    useVideoPlayerStore.getState().reportKind("bili-dash");
    expect(useVideoPlayerStore.getState().session?.kind).toBe("bili-dash");
  });

  it("详情内播完：保留会话、标记不在播；不重播直接离开则清空会话", () => {
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportTimeUpdate(20, 120);
    useVideoPlayerStore.getState().reportEnded();

    let state = useVideoPlayerStore.getState();
    // 会话保留（供重播后再次跟随），仅不在播
    expect(state.session?.entryId).toBe("e1");
    expect(state.floating).toBe(false);
    expect(state.playing).toBe(false);
    expect(state.duration).toBeCloseTo(120);

    // 不重播直接离开：playing=false → 不升起，清空会话
    useVideoPlayerStore.getState().detachDetail();
    state = useVideoPlayerStore.getState();
    expect(state.session).toBeNull();
    expect(state.floating).toBe(false);
  });

  it("详情内播完后重播并播放中，切走照常升起小窗，续播位置为重播位置", () => {
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportTimeUpdate(20, 120);
    useVideoPlayerStore.getState().reportEnded();

    // 重播：接管 + 起播，进度回到接近 0（不是停在 20s）
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().reportTimeUpdate(0.9, 120);

    useVideoPlayerStore.getState().detachDetail();

    const state = useVideoPlayerStore.getState();
    expect(state.floating).toBe(true);
    expect(state.session?.entryId).toBe("e1");
    expect(state.session?.resumeAt).toBeCloseTo(0.9, 1);
  });

  it("小窗内播完：关闭小窗并清理会话", () => {
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().detachDetail();
    expect(useVideoPlayerStore.getState().floating).toBe(true);

    useVideoPlayerStore.getState().reportEnded();

    const state = useVideoPlayerStore.getState();
    expect(state.session).toBeNull();
    expect(state.floating).toBe(false);
    expect(state.manual).toBe(false);
  });

  it("播完自动标已读后失效未读数与推荐计数缓存（issue #19）", () => {
    const invalidateSpy = vi.spyOn(queryClient, "invalidateQueries");
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    useVideoPlayerStore.getState().reportEnded();
    expect(invalidateSpy).toHaveBeenCalledWith({ queryKey: ["unreadCounts"] });
    expect(invalidateSpy).toHaveBeenCalledWith({
      queryKey: ["entries", "count"],
    });
    invalidateSpy.mockRestore();
    useVideoPlayerStore.getState().close();
  });

  it("close 清空会话并停止接管", () => {
    useVideoPlayerStore.getState().attachDetail(makeSession(), "video");
    useVideoPlayerStore.getState().markManual();
    useVideoPlayerStore.getState().reportPlay();
    useVideoPlayerStore.getState().detachDetail();
    useVideoPlayerStore.getState().close();

    const state = useVideoPlayerStore.getState();
    expect(state.session).toBeNull();
    expect(state.floating).toBe(false);
    expect(state.manual).toBe(false);
  });
});

function makeEntry(overrides: Partial<Entry> = {}): Entry {
  return {
    id: "e9",
    feedId: "f9",
    title: "  标题  ",
    url: "https://x.com/a.mp4",
    read: true,
    starred: false,
    muted: false,
    createdAt: "2026-01-01T00:00:00Z",
    updatedAt: "2026-01-01T00:00:00Z",
    ...overrides,
  };
}

function makeFeed(overrides: Partial<Feed> = {}): Feed {
  return {
    id: "f9",
    title: "  频道  ",
    url: "https://x.com",
    type: "video",
    createdAt: "2026-01-01T00:00:00Z",
    updatedAt: "2026-01-01T00:00:00Z",
    ...overrides,
  };
}

describe("buildVideoSession", () => {
  it("从 Entry / Feed 构造会话描述", () => {
    const entry = makeEntry();
    const feed = makeFeed();
    const session = buildVideoSession({
      entry,
      feed,
      kind: "direct",
      src: "/v/e9",
      poster: "/p.jpg",
    });
    expect(session).toMatchObject({
      entryId: "e9",
      feedId: "f9",
      title: "标题",
      feedTitle: "频道",
      kind: "direct",
      src: "/v/e9",
      poster: "/p.jpg",
      resumeAt: 0,
    });
  });
});
